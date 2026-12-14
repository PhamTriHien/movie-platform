import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../domain/models/app_settings.dart';
import '../../domain/models/coin_models.dart';
import '../../domain/models/title_models.dart';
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
  });

  static const keyLastSyncedUserId = 'cloud_sync_last_user_id_v1';

  final ApiClient _apiClient;
  final AuthSessionPort _authSession;
  final LocalOfflineDb _localDb;
  final SecureKeyValueStore _secureStore;
  final ProfileRepository _profileRepository;
  final SettingsRepository _settingsRepository;
  final CoinRepository _coinRepository;

  bool isSyncing = false;
  DateTime? lastSyncedAt;
  String? lastSyncError;
  int lastMergedCoins = 0;
  int syncVersion = 0;

  Future<void>? _inFlightSync;

  Future<void> syncNow() {
    if (!_authSession.isSignedIn) {
      return Future<void>.value();
    }
    final active = _inFlightSync;
    if (active != null) {
      return active;
    }
    final future = _performSync().whenComplete(() {
      _inFlightSync = null;
    });
    _inFlightSync = future;
    return future;
  }

  Future<void> _performSync() async {
    isSyncing = true;
    lastSyncError = null;
    notifyListeners();

    try {
      final currentUserId = _authSession.currentUserId?.trim();
      final lastUserId =
          (await _localDb.getSetting(keyLastSyncedUserId))?.trim();
      if (lastUserId != null &&
          lastUserId.isNotEmpty &&
          currentUserId != null &&
          currentUserId.isNotEmpty &&
          lastUserId != currentUserId) {
        await _localDb.clearUserSyncData();
        await _secureStore.delete(key: ProfileRepository.keyKidsPinHash);
        await _profileRepository.load();
        await _settingsRepository.load();
      }

      final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
      final localProfiles = await _localDb.listViewerProfiles();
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
      final searchHistoryPayload = <Map<String, dynamic>>[];
      final nowUtc = DateTime.now().toUtc();

      for (final profile in localProfiles) {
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

        final watchlistItems =
            await _localDb.listWatchlist(profileId: profile.id);
        for (final item in watchlistItems) {
          watchlistPayload.add({
            ...item.toJson(),
            'profileId': profile.id,
          });
        }

        final queries = await _localDb.listSearchHistory(
          limit: 50,
          profileId: profile.id,
        );
        for (var i = 0; i < queries.length; i++) {
          final query = queries[i].trim();
          if (query.isEmpty) continue;
          searchHistoryPayload.add({
            'profileId': profile.id,
            'query': query,
            'searchedAt':
                nowUtc.subtract(Duration(milliseconds: i)).toIso8601String(),
          });
        }
      }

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
          if (settingsUpdatedAt != null && settingsUpdatedAt.isNotEmpty)
            'settingsUpdatedAt': settingsUpdatedAt,
          if (kidsPinHash != null && kidsPinHash.isNotEmpty)
            'kidsPinHash': kidsPinHash,
          'watchProgress': watchProgressPayload,
          'watchlist': watchlistPayload,
          'searchHistory': searchHistoryPayload,
        },
      );

      final responseMap = _asStringMap(rawResponse);
      if (responseMap == null) {
        throw const FormatException('Phản hồi đồng bộ không hợp lệ.');
      }

      await _applyCloudSnapshot(responseMap, currentUserId: currentUserId);
    } catch (e) {
      lastSyncError = e.toString();
    } finally {
      isSyncing = false;
      notifyListeners();
    }
  }

  Future<void> clearLocalUserDataOnSignOut() async {
    await _localDb.clearUserSyncData();
    await _localDb.setSetting(keyLastSyncedUserId, '');
    await _secureStore.delete(key: ProfileRepository.keyKidsPinHash);
    lastSyncedAt = null;
    lastSyncError = null;
    lastMergedCoins = 0;
    _coinRepository.clearWalletCache();
    await _profileRepository.load();
    await _settingsRepository.load();
    syncVersion += 1;
    notifyListeners();
  }

  Future<void> _applyCloudSnapshot(
    Map<String, dynamic> data, {
    String? currentUserId,
  }) async {
    final cloudProfiles = <ViewerProfile>[];
    final rawProfiles = data['profiles'];
    if (rawProfiles is List) {
      for (final entry in rawProfiles) {
        final map = _asStringMap(entry);
        if (map == null) continue;
        final id = map['id']?.toString().trim() ?? '';
        if (id.isEmpty) continue;
        cloudProfiles.add(ViewerProfile.fromJson(map));
      }
      await _localDb.replaceViewerProfiles(cloudProfiles);
    }

    final cloudActiveProfileId = data['activeProfileId']?.toString().trim();
    if (cloudActiveProfileId != null && cloudActiveProfileId.isNotEmpty) {
      await _localDb.setSetting(
        ProfileRepository.keyActiveProfileId,
        cloudActiveProfileId,
      );
    }

    final rawSettings = _asStringMap(data['settings']);
    if (rawSettings != null && rawSettings.isNotEmpty) {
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

    if (data.containsKey('kidsPinHash') || data['hasKidsPin'] == false) {
      await _profileRepository.applyCloudPinHash(
        data['kidsPinHash']?.toString(),
      );
    }

    final knownProfileIds = <String>{
      ViewerProfile.defaultProfileId,
      for (final p in cloudProfiles) p.id,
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
        await _localDb.replaceProfileContinueWatching(entry.key, entry.value);
      }
    }

    final rawWatchlist = data['watchlist'];
    if (rawWatchlist is List) {
      final watchlistByProfile = <String, List<TitleSummary>>{
        for (final pid in knownProfileIds) pid: <TitleSummary>[],
      };
      for (final entry in rawWatchlist) {
        final map = _asStringMap(entry);
        if (map == null) continue;
        final title = _parseTitleSummary(map);
        if (title == null) continue;
        final profileId = _resolveProfileId(map['profileId']);
        watchlistByProfile
            .putIfAbsent(profileId, () => <TitleSummary>[])
            .add(title);
      }
      for (final entry in watchlistByProfile.entries) {
        await _localDb.replaceProfileWatchlist(entry.key, entry.value);
      }
    }

    final rawSearchHistory = _asStringMap(data['searchHistoryByProfile']);
    if (rawSearchHistory != null) {
      final queriesByProfile = <String, List<String>>{
        for (final pid in knownProfileIds) pid: <String>[],
      };
      for (final entry in rawSearchHistory.entries) {
        final profileId = _resolveProfileId(entry.key);
        final rawQueries = entry.value;
        if (rawQueries is! List) continue;
        final list = queriesByProfile.putIfAbsent(profileId, () => <String>[]);
        for (final rawQuery in rawQueries) {
          final query = rawQuery is Map
              ? (rawQuery['query'] ?? '').toString().trim()
              : (rawQuery?.toString().trim() ?? '');
          if (query.isNotEmpty) {
            list.add(query);
          }
        }
      }
      for (final entry in queriesByProfile.entries) {
        await _localDb.replaceProfileSearchHistory(entry.key, entry.value);
      }
    }

    await _profileRepository.load();
    await _settingsRepository.load();

    final rawWallet = _asStringMap(data['wallet']);
    if (rawWallet != null) {
      _coinRepository.applySyncedWallet(CoinWalletSummary.fromJson(rawWallet));
    }

    if (currentUserId != null && currentUserId.isNotEmpty) {
      await _localDb.setSetting(keyLastSyncedUserId, currentUserId);
    }

    lastMergedCoins = (data['mergedCoins'] as num?)?.toInt() ?? 0;
    lastSyncedAt =
        DateTime.tryParse(data['syncedAt']?.toString() ?? '') ??
            DateTime.now().toUtc();
    syncVersion += 1;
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
