import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../core/user_activity_bus.dart';
import '../../domain/models/app_settings.dart';
import '../../domain/models/coin_models.dart';
import '../../domain/models/sync_models.dart';
import '../../domain/models/title_models.dart';
import '../../domain/models/user_collection.dart';
import '../../domain/models/viewer_profile.dart';
import '../../domain/ports/auth_session_port.dart';
import '../services/api_client.dart';
import '../services/local_offline_db.dart';
import '../services/secure_key_value_store.dart';
import 'coin_repository.dart';
import 'profile_repository.dart';
import 'settings_repository.dart';

class UserSyncRepository extends ChangeNotifier {
  UserSyncRepository({
    required this._apiClient,
    required this._authSession,
    required this._localDb,
    required this._secureStore,
    required this._profileRepository,
    required this._settingsRepository,
    required this._coinRepository,
    this.activityBus,
    this.onClearLocalArtifacts,
  });

  static const keyLastSyncedUserId = 'cloud_sync_last_user_id_v1';
  static const keyLastSyncedAt = 'cloud_sync_last_synced_at_v1';

  final ApiClient _apiClient;
  final AuthSessionPort _authSession;
  final LocalOfflineDb _localDb;
  final SecureKeyValueStore _secureStore;
  final ProfileRepository _profileRepository;
  final SettingsRepository _settingsRepository;
  final CoinRepository _coinRepository;
  final UserActivityBus? activityBus;
  final Future<void> Function()? onClearLocalArtifacts;

  bool isSyncing = false;
  DateTime? lastSyncedAt;
  String? lastSyncError;
  int lastMergedCoins = 0;
  int syncVersion = 0;

  int _syncEpoch = 0;
  bool _pendingResync = false;
  Future<void>? _inFlightSync;
  Future<void>? _inFlightClear;

  Future<void>? get inFlightSync => _inFlightSync;

  Future<void> syncCollectionUpsert(
    UserCollection collection, {
    String? profileId,
  }) async {
    if (!_authSession.isSignedIn) return;
    final resolvedProfileId =
        (profileId != null && profileId.trim().isNotEmpty)
            ? profileId.trim()
            : _profileRepository.activeProfileId;
    try {
      await _apiClient.putJson(
        '/v1/activity/collections/${Uri.encodeComponent(collection.id)}',
        body: {
          'profileId': resolvedProfileId,
          'name': collection.name,
          'titleSlugs': collection.titleSlugs,
          'createdAt': collection.createdAt.toUtc().toIso8601String(),
          'updatedAt': collection.updatedAt.toUtc().toIso8601String(),
        },
      );
    } catch (_) {
      // Non-fatal while offline; next bootstrap sync reconciles LWW state.
    }
  }

  Future<void> syncCollectionDelete(
    String collectionId, {
    String? profileId,
  }) async {
    if (!_authSession.isSignedIn) return;
    final cleanId = collectionId.trim();
    if (cleanId.isEmpty) return;
    final resolvedProfileId =
        (profileId != null && profileId.trim().isNotEmpty)
            ? profileId.trim()
            : _profileRepository.activeProfileId;
    try {
      await _apiClient.deleteJson(
        '/v1/activity/collections/${Uri.encodeComponent(cleanId)}',
        queryParameters: {'profileId': resolvedProfileId},
      );
    } catch (_) {
      // Non-fatal while offline; tombstone reconciles on next bootstrap sync.
    }
  }

  Future<void> syncNow({bool forceResync = false}) {
    if (!_authSession.isSignedIn) {
      return Future<void>.value();
    }
    final active = _inFlightSync;
    if (active != null) {
      if (forceResync) {
        _pendingResync = true;
      }
      return active;
    }
    final future = _runSyncLoop().whenComplete(() {
      _inFlightSync = null;
    });
    _inFlightSync = future;
    return future;
  }

  Future<void> _runSyncLoop() async {
    do {
      _pendingResync = false;
      final clearInFlight = _inFlightClear;
      if (clearInFlight != null) {
        await clearInFlight;
      }
      if (!_authSession.isSignedIn) {
        break;
      }
      final epochBefore = _syncEpoch;
      await _performSync(epochBefore);
      if (epochBefore != _syncEpoch) {
        break;
      }
    } while (_pendingResync && _authSession.isSignedIn);
  }

  Future<void> _performSync(int epoch) async {
    if (epoch != _syncEpoch || !_authSession.isSignedIn) return;
    final expectedUserId = _authSession.currentUserId?.trim();
    if (expectedUserId == null || expectedUserId.isEmpty) return;

    isSyncing = true;
    lastSyncError = null;
    notifyListeners();

    try {
      final lastUserId =
          (await _localDb.getSetting(keyLastSyncedUserId))?.trim();
      if (epoch != _syncEpoch ||
          !_authSession.isSignedIn ||
          _authSession.currentUserId?.trim() != expectedUserId) {
        return;
      }
      if (lastUserId != null &&
          lastUserId.isNotEmpty &&
          lastUserId != expectedUserId) {
        final staleThumbs = await _localDb.listMomentThumbnailPaths();
        await _localDb.clearUserSyncData();
        await _localDb.deleteMomentThumbnailFiles(staleThumbs);
        if (onClearLocalArtifacts != null) {
          try {
            await onClearLocalArtifacts!();
          } catch (_) {}
        }
        await _secureStore.delete(key: ProfileRepository.keyKidsPinHash);
        await _secureStore.delete(key: keyLastSyncedAt);
        await _profileRepository.load();
        await _settingsRepository.load();
      }

      final syncStartedAt = DateTime.now().toUtc();
      final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
      final localProfiles = await _localDb.listViewerProfiles();
      final localTombstones = await _localDb.listSyncTombstones();
      final activeProfileId =
          await _localDb.getSetting(ProfileRepository.keyActiveProfileId) ??
              _profileRepository.activeProfileId;

      final rawSettings =
          await _localDb.getSetting(SettingsRepository.settingsKey);
      final settingsUpdatedAt =
          await _localDb.getSetting(SettingsRepository.settingsUpdatedAtKey);
      Map<String, dynamic> settingsJson = _settingsRepository.current.toJson();
      if (rawSettings != null && rawSettings.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawSettings);
          if (decoded is Map<String, dynamic>) {
            settingsJson = AppSettings.fromJson(decoded).toJson();
          } else if (decoded is Map) {
            settingsJson =
                AppSettings.fromJson(Map<String, dynamic>.from(decoded))
                    .toJson();
          }
        } catch (_) {}
      }

      final kidsPinHash =
          await _secureStore.read(key: ProfileRepository.keyKidsPinHash);

      final watchProgressPayload = <Map<String, dynamic>>[];
      final watchlistPayload = <Map<String, dynamic>>[];
      final collectionsPayload = <Map<String, dynamic>>[];
      final searchHistoryPayload = <Map<String, dynamic>>[];
      final watchHistoryPausedByProfile = <String, bool>{};

      for (final profile in localProfiles) {
        watchHistoryPausedByProfile[profile.id] =
            await _localDb.isWatchHistoryPaused(profileId: profile.id);

        final progressItems = await _localDb.listWatchHistory(
          limit: 100,
          profileId: profile.id,
        );
        for (final item in progressItems) {
          watchProgressPayload.add({
            ...item.toJson(),
            'profileId': profile.id,
          });
        }

        final watchlistItems = await _localDb.listWatchlistWithTimestamps(
          profileId: profile.id,
        );
        for (final entry in watchlistItems) {
          watchlistPayload.add({
            ...entry.title.toJson(),
            'profileId': profile.id,
            'savedAt': entry.savedAt.toUtc().toIso8601String(),
          });
        }

        final localCollections = await _localDb.listCollections(
          profileId: profile.id,
        );
        for (final col in localCollections) {
          collectionsPayload.add({
            ...col.toJson(),
            'profileId': profile.id,
          });
        }

        final queries = await _localDb.listSearchHistoryWithTimestamps(
          limit: 200,
          profileId: profile.id,
        );
        for (final entry in queries) {
          final query = entry.query.trim();
          if (query.isEmpty) continue;
          searchHistoryPayload.add({
            'profileId': profile.id,
            'query': query,
            'searchedAt': entry.searchedAt.toUtc().toIso8601String(),
          });
        }
      }

      if (epoch != _syncEpoch ||
          !_authSession.isSignedIn ||
          _authSession.currentUserId?.trim() != expectedUserId) {
        return;
      }

      final hasSettingsTimestamp =
          settingsUpdatedAt != null && settingsUpdatedAt.isNotEmpty;
      final rawResponse = await _apiClient.postJson(
        '/v1/activity/sync/bootstrap',
        headers: {'x-device-fingerprint': fingerprint},
        body: {
          'deviceFingerprint': fingerprint,
          'activeProfileId': activeProfileId,
          'profiles': localProfiles
              .map((p) => p.toJson())
              .toList(growable: false),
          'settings': settingsJson,
          if (hasSettingsTimestamp) 'settingsUpdatedAt': settingsUpdatedAt,
          if (kidsPinHash != null && kidsPinHash.isNotEmpty)
            'kidsPinHash': kidsPinHash
          else if (hasSettingsTimestamp)
            'kidsPinHash': null,
          'watchHistoryPausedByProfile': watchHistoryPausedByProfile,
          'watchProgress': watchProgressPayload,
          'watchlist': watchlistPayload,
          'collections': collectionsPayload,
          'searchHistory': searchHistoryPayload,
          if (localTombstones.isNotEmpty)
            'tombstones': localTombstones
                .map((t) => t.toJson())
                .toList(growable: false),
        },
      );

      if (epoch != _syncEpoch ||
          !_authSession.isSignedIn ||
          _authSession.currentUserId?.trim() != expectedUserId) {
        return;
      }

      final responseMap = _asStringMap(rawResponse);
      if (responseMap == null) {
        throw const FormatException('Phản hồi đồng bộ không hợp lệ.');
      }

      await _applyCloudSnapshot(
        responseMap,
        currentUserId: expectedUserId,
        syncStartedAt: syncStartedAt,
        epoch: epoch,
      );
    } catch (e) {
      if (epoch == _syncEpoch) {
        lastSyncError = e.toString();
      }
    } finally {
      isSyncing = false;
      notifyListeners();
    }
  }

  Future<int> importUserBackupJson(String rawJson) async {
    final importedCount = await _settingsRepository.importUserBackupJson(
      rawJson,
      syncToCloud: false,
    );
    await _profileRepository.load();
    activityBus?.notifyAllSynced();
    if (_authSession.isSignedIn) {
      unawaited(syncNow(forceResync: true));
    }
    return importedCount;
  }

  Future<void> clearLocalUserDataOnSignOut() {
    _syncEpoch += 1;
    _pendingResync = false;
    final activeClear = _inFlightClear;
    if (activeClear != null) {
      return activeClear;
    }
    final clearFuture = _performClearLocalUserData().whenComplete(() {
      _inFlightClear = null;
    });
    _inFlightClear = clearFuture;
    return clearFuture;
  }

  Future<void> _performClearLocalUserData() async {
    final thumbPaths = await _localDb.listMomentThumbnailPaths();
    await _localDb.clearUserSyncData();
    await _localDb.deleteMomentThumbnailFiles(thumbPaths);
    if (onClearLocalArtifacts != null) {
      try {
        await onClearLocalArtifacts!();
      } catch (_) {}
    }
    await _localDb.setSetting(keyLastSyncedUserId, '');
    await _secureStore.delete(key: ProfileRepository.keyKidsPinHash);
    await _secureStore.delete(key: keyLastSyncedAt);
    lastSyncedAt = null;
    lastSyncError = null;
    lastMergedCoins = 0;
    _coinRepository.clearWalletCache();
    await _profileRepository.load();
    await _settingsRepository.load();
    syncVersion += 1;
    notifyListeners();
    activityBus?.notifyAllSynced();
  }

  Future<void> _applyCloudSnapshot(
    Map<String, dynamic> data, {
    required String currentUserId,
    required DateTime syncStartedAt,
    required int epoch,
  }) async {
    if (epoch != _syncEpoch ||
        !_authSession.isSignedIn ||
        _authSession.currentUserId?.trim() != currentUserId) {
      return;
    }

    await _localDb.clearSyncDirtyBefore(syncStartedAt);

    final cloudTombstones = <SyncTombstone>[];
    final rawTombstones = data['tombstones'];
    if (rawTombstones is List) {
      for (final entry in rawTombstones) {
        final map = _asStringMap(entry);
        if (map == null) continue;
        final tombstone = SyncTombstone.fromJson(map);
        if (tombstone.entityType.isNotEmpty &&
            tombstone.entityId.isNotEmpty) {
          cloudTombstones.add(tombstone);
        }
      }
    }

    final cloudProfiles = <ViewerProfile>[];
    final rawProfiles = data['profiles'];
    if (rawProfiles is List) {
      for (final entry in rawProfiles) {
        final map = _asStringMap(entry);
        if (map == null) continue;
        final id = (map['id'] ?? map['profileId'])?.toString().trim() ?? '';
        if (id.isEmpty) continue;
        cloudProfiles.add(ViewerProfile.fromJson(map));
      }
      await _localDb.mergeViewerProfiles(
        cloudProfiles,
        syncStartedAt: syncStartedAt,
        tombstones: cloudTombstones,
        pruneMissingBeforeSync: true,
      );
    }

    if (epoch != _syncEpoch) return;

    final localSettingsUpdatedRaw =
        await _localDb.getSetting(SettingsRepository.settingsUpdatedAtKey);
    final localSettingsUpdatedAt = localSettingsUpdatedRaw != null
        ? DateTime.tryParse(localSettingsUpdatedRaw)?.toUtc()
        : null;
    final hasConcurrentLocalSettingsEdit = localSettingsUpdatedAt != null &&
        !localSettingsUpdatedAt.isBefore(syncStartedAt);

    final cloudActiveProfileId = data['activeProfileId']?.toString().trim();
    if (!hasConcurrentLocalSettingsEdit &&
        cloudActiveProfileId != null &&
        cloudActiveProfileId.isNotEmpty) {
      await _localDb.setSetting(
        ProfileRepository.keyActiveProfileId,
        cloudActiveProfileId,
      );
    }

    final rawSettings = _asStringMap(data['settings']);
    if (!hasConcurrentLocalSettingsEdit &&
        rawSettings != null &&
        rawSettings.isNotEmpty) {
      final sanitized = AppSettings.fromJson(rawSettings);
      await _localDb.setSetting(
        SettingsRepository.settingsKey,
        jsonEncode(sanitized.toJson()),
      );
      final syncedSettingsAt = data['settingsUpdatedAt']?.toString().trim() ??
          data['syncedAt']?.toString().trim() ??
          DateTime.now().toUtc().toIso8601String();
      await _localDb.setSetting(
        SettingsRepository.settingsUpdatedAtKey,
        syncedSettingsAt,
      );
    }

    if (!hasConcurrentLocalSettingsEdit &&
        (data.containsKey('kidsPinHash') || data['hasKidsPin'] == false)) {
      await _profileRepository.applyCloudPinHash(
        data['kidsPinHash']?.toString(),
      );
    }

    final rawPausedMap = _asStringMap(data['watchHistoryPausedByProfile']);
    if (!hasConcurrentLocalSettingsEdit && rawPausedMap != null) {
      for (final entry in rawPausedMap.entries) {
        final pid = _resolveProfileId(entry.key);
        final paused = entry.value == true ||
            entry.value == 1 ||
            entry.value?.toString() == 'true';
        await _localDb.setWatchHistoryPaused(paused, profileId: pid);
      }
    }

    final mergedProfiles = await _localDb.listViewerProfiles();
    final knownProfileIds = <String>{
      ViewerProfile.defaultProfileId,
      for (final p in mergedProfiles) p.id,
      if (cloudActiveProfileId != null && cloudActiveProfileId.isNotEmpty)
        cloudActiveProfileId,
    };

    final rawProgress = data['watchProgress'];
    if (rawProgress is List) {
      final progressByProfile = <String, List<ContinueWatchingItem>>{
        for (final pid in knownProfileIds) pid: <ContinueWatchingItem>[],
      };
      for (final entry in rawProgress) {
        final map = _asStringMap(entry);
        if (map == null) continue;
        final item = _parseContinueWatchingItem(map);
        if (item == null) continue;
        final profileId = _resolveProfileId(map['profileId']);
        progressByProfile
            .putIfAbsent(profileId, () => <ContinueWatchingItem>[])
            .add(item);
      }
      for (final entry in progressByProfile.entries) {
        if (epoch != _syncEpoch) return;
        await _localDb.mergeProfileContinueWatching(
          entry.key,
          entry.value,
          syncStartedAt: syncStartedAt,
          tombstones: cloudTombstones,
          pruneMissingBeforeSync: true,
        );
      }
    }

    final rawWatchlist = data['watchlist'];
    if (rawWatchlist is List) {
      final watchlistByProfile = <String, List<TimestampedWatchlistItem>>{
        for (final pid in knownProfileIds) pid: <TimestampedWatchlistItem>[],
      };
      var untimestampedIndex = 0;
      for (final entry in rawWatchlist) {
        final map = _asStringMap(entry);
        if (map == null) continue;
        final title = _parseTitleSummary(map);
        if (title == null) continue;
        final parsedSavedAt = DateTime.tryParse(
          (map['savedAt'] ?? map['saved_at'])?.toString() ?? '',
        )?.toUtc();
        final savedAt = parsedSavedAt ??
            syncStartedAt.subtract(
              Duration(milliseconds: (++untimestampedIndex)),
            );
        final profileId = _resolveProfileId(map['profileId']);
        watchlistByProfile
            .putIfAbsent(profileId, () => <TimestampedWatchlistItem>[])
            .add(
              TimestampedWatchlistItem(
                title: title,
                savedAt: savedAt,
                hasExplicitTimestamp: parsedSavedAt != null,
              ),
            );
      }
      for (final entry in watchlistByProfile.entries) {
        if (epoch != _syncEpoch) return;
        await _localDb.mergeProfileWatchlist(
          entry.key,
          entry.value,
          syncStartedAt: syncStartedAt,
          tombstones: cloudTombstones,
          pruneMissingBeforeSync: true,
        );
      }
    }

    final rawCollections = data['collections'];
    if (rawCollections is List) {
      final collectionsByProfile = <String, List<UserCollection>>{
        for (final pid in knownProfileIds) pid: <UserCollection>[],
      };
      for (final entry in rawCollections) {
        final map = _asStringMap(entry);
        if (map == null) continue;
        if (map['deletedAt'] != null || map['deleted_at'] != null) continue;
        final col = UserCollection.fromJson(map);
        if (col.id.isEmpty) continue;
        final profileId = _resolveProfileId(map['profileId'] ?? map['profile_id']);
        collectionsByProfile
            .putIfAbsent(profileId, () => <UserCollection>[])
            .add(col);
      }
      for (final entry in collectionsByProfile.entries) {
        if (epoch != _syncEpoch) return;
        await _localDb.mergeProfileCollections(
          entry.key,
          entry.value,
          syncStartedAt: syncStartedAt,
          tombstones: cloudTombstones,
          pruneMissingBeforeSync: true,
        );
      }
    }

    final rawSearchHistory = _asStringMap(data['searchHistoryByProfile']);
    if (rawSearchHistory != null) {
      final queriesByProfile = <String, List<TimestampedSearchHistoryItem>>{
        for (final pid in knownProfileIds)
          pid: <TimestampedSearchHistoryItem>[],
      };
      for (final entry in rawSearchHistory.entries) {
        final profileId = _resolveProfileId(entry.key);
        final rawQueries = entry.value;
        if (rawQueries is! List) continue;
        final list = queriesByProfile.putIfAbsent(
          profileId,
          () => <TimestampedSearchHistoryItem>[],
        );
        var untimestampedIndex = 0;
        for (final rawQuery in rawQueries) {
          if (rawQuery is Map) {
            final query = (rawQuery['query'] ?? '').toString().trim();
            if (query.isEmpty) continue;
            final parsedSearchedAt = DateTime.tryParse(
              (rawQuery['searchedAt'] ?? rawQuery['searched_at'])?.toString() ??
                  '',
            )?.toUtc();
            final searchedAt = parsedSearchedAt ??
                syncStartedAt.subtract(
                  Duration(milliseconds: (++untimestampedIndex)),
                );
            list.add(
              TimestampedSearchHistoryItem(
                query: query,
                searchedAt: searchedAt,
                hasExplicitTimestamp: parsedSearchedAt != null,
              ),
            );
          } else {
            final query = rawQuery?.toString().trim() ?? '';
            if (query.isEmpty) continue;
            list.add(
              TimestampedSearchHistoryItem(
                query: query,
                searchedAt: syncStartedAt.subtract(
                  Duration(milliseconds: (++untimestampedIndex)),
                ),
                hasExplicitTimestamp: false,
              ),
            );
          }
        }
      }
      for (final entry in queriesByProfile.entries) {
        if (epoch != _syncEpoch) return;
        await _localDb.mergeProfileSearchHistory(
          entry.key,
          entry.value,
          syncStartedAt: syncStartedAt,
          tombstones: cloudTombstones,
          pruneMissingBeforeSync: true,
        );
      }
    }

    if (epoch != _syncEpoch) return;

    await _profileRepository.load();
    await _settingsRepository.load();

    if (epoch != _syncEpoch) return;

    final rawWallet = _asStringMap(data['wallet']);
    if (rawWallet != null) {
      _coinRepository.applySyncedWallet(CoinWalletSummary.fromJson(rawWallet));
    }

    if (currentUserId.isNotEmpty) {
      await _localDb.setSetting(keyLastSyncedUserId, currentUserId);
    }

    lastMergedCoins = (data['mergedCoins'] as num?)?.toInt() ?? 0;
    lastSyncedAt =
        DateTime.tryParse(data['syncedAt']?.toString() ?? '')?.toUtc() ??
            DateTime.now().toUtc();
    await _secureStore.write(
      key: keyLastSyncedAt,
      value: lastSyncedAt!.toIso8601String(),
    );
    syncVersion += 1;
    activityBus?.notifyAllSynced();
  }

  String _resolveProfileId(Object? raw) {
    final value = raw?.toString().trim();
    if (value == null || value.isEmpty) {
      return ViewerProfile.defaultProfileId;
    }
    return value;
  }

  Map<String, dynamic>? _asStringMap(Object? raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return null;
  }

  ContinueWatchingItem? _parseContinueWatchingItem(Map<String, dynamic> map) {
    final episodeId = (map['episodeId'] ?? '').toString().trim();
    if (episodeId.isEmpty) return null;
    final normalized = <String, dynamic>{
      ...map,
      'episodeId': episodeId,
      'titleId': (map['titleId'] ?? '').toString(),
      'titleSlug': (map['titleSlug'] ?? '').toString(),
      'episodeSlug': (map['episodeSlug'] ?? episodeId).toString(),
      'title': (map['title'] ?? '').toString(),
      'episodeTitle': (map['episodeTitle'] ?? '').toString(),
      'positionSeconds': (map['positionSeconds'] as num?)?.toInt() ?? 0,
      'durationSeconds': (map['durationSeconds'] as num?)?.toInt() ?? 0,
      'completed': map['completed'] == true || map['completed'] == 1,
      'updatedAt': map['updatedAt']?.toString() ??
          DateTime.now().toUtc().toIso8601String(),
    };
    try {
      return ContinueWatchingItem.fromJson(normalized);
    } catch (_) {
      return null;
    }
  }

  TitleSummary? _parseTitleSummary(Map<String, dynamic> map) {
    final id = (map['id'] ?? map['titleId'] ?? '').toString().trim();
    final slug = (map['slug'] ?? map['titleSlug'] ?? '').toString().trim();
    final title = (map['title'] ?? '').toString().trim();
    if (id.isEmpty || slug.isEmpty || title.isEmpty) return null;
    final normalized = <String, dynamic>{
      ...map,
      'id': id,
      'slug': slug,
      'type': (map['type'] ?? 'movie').toString(),
      'title': title,
    };
    try {
      return TitleSummary.fromJson(normalized);
    } catch (_) {
      return null;
    }
  }
}
