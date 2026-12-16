import 'dart:convert';

import 'package:web/web.dart' as web;

import '../../domain/models/offline_models.dart';
import '../../domain/models/sync_models.dart';
import '../../domain/models/title_models.dart';
import '../../domain/models/viewer_profile.dart';

class LocalOfflineDb {
  LocalOfflineDb({
    Object? databaseFactoryOverride,
    String? databasePathOverride,
  });

  static const _prefix = 'movie_platform_db_v1_';
  static const String _syncDirtyEntitiesKey = 'sync_dirty_entities_v1';

  String _dirtyEntityKey(
    String entityType,
    String profileId,
    String entityId,
  ) {
    return jsonEncode([entityType, profileId, entityId]);
  }

  Map<String, String> _readDirtyMap() {
    final raw = _readMap('settings')[_syncDirtyEntitiesKey]?.toString();
    if (raw == null || raw.isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map(
          (key, value) => MapEntry(key.toString(), value?.toString() ?? ''),
        )..removeWhere((k, v) => k.isEmpty || v.isEmpty);
      }
    } catch (_) {}
    return <String, String>{};
  }

  void _writeDirtyMap(Map<String, String> dirtyMap) {
    final settings = _readMap('settings');
    if (dirtyMap.isEmpty) {
      settings.remove(_syncDirtyEntitiesKey);
    } else {
      settings[_syncDirtyEntitiesKey] = jsonEncode(dirtyMap);
    }
    _writeMap('settings', settings);
  }

  void _markDirty(
    String entityType,
    String profileId,
    String entityId,
  ) {
    final dirtyMap = _readDirtyMap();
    dirtyMap[_dirtyEntityKey(entityType, profileId, entityId)] =
        DateTime.now().toUtc().toIso8601String();
    _writeDirtyMap(dirtyMap);
  }

  void _removeDirtyEntities({
    required String entityType,
    required String profileId,
    Iterable<String>? entityIds,
  }) {
    final dirtyMap = _readDirtyMap();
    if (dirtyMap.isEmpty) return;
    final targetIds = entityIds?.toSet();
    var changed = false;
    for (final key in dirtyMap.keys.toList()) {
      try {
        final decoded = jsonDecode(key);
        if (decoded is List &&
            decoded.length == 3 &&
            decoded[0] == entityType &&
            decoded[1] == profileId) {
          final eid = decoded[2]?.toString() ?? '';
          if (targetIds == null || targetIds.contains(eid)) {
            dirtyMap.remove(key);
            changed = true;
          }
        }
      } catch (_) {}
    }
    if (changed) {
      _writeDirtyMap(dirtyMap);
    }
  }

  Map<String, DateTime> _dirtyTimestampsForProfile(
    String entityType,
    String profileId,
  ) {
    final dirtyMap = _readDirtyMap();
    final result = <String, DateTime>{};
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    for (final entry in dirtyMap.entries) {
      try {
        final decoded = jsonDecode(entry.key);
        if (decoded is List &&
            decoded.length == 3 &&
            decoded[0] == entityType &&
            decoded[1] == profileId) {
          final eid = decoded[2]?.toString() ?? '';
          if (eid.isNotEmpty) {
            result[eid] =
                DateTime.tryParse(entry.value)?.toUtc() ?? epochZero;
          }
        }
      } catch (_) {}
    }
    return result;
  }

  Future<void> markSyncEntityClean(
    String entityType, {
    required String profileId,
    required String entityId,
    DateTime? upTo,
  }) async {
    final dirtyMap = _readDirtyMap();
    final key = _dirtyEntityKey(entityType, profileId, entityId);
    final rawTs = dirtyMap[key];
    if (rawTs == null) return;
    if (upTo != null) {
      final dirtyTs = DateTime.tryParse(rawTs)?.toUtc();
      if (dirtyTs != null && dirtyTs.isAfter(upTo.toUtc())) {
        return;
      }
    }
    dirtyMap.remove(key);
    _writeDirtyMap(dirtyMap);
  }

  Future<void> clearSyncDirtyBefore(DateTime cutoff) async {
    final dirtyMap = _readDirtyMap();
    if (dirtyMap.isEmpty) return;
    final cutoffUtc = cutoff.toUtc();
    var changed = false;
    for (final entry in dirtyMap.entries.toList()) {
      final dirtyTs = DateTime.tryParse(entry.value)?.toUtc();
      if (dirtyTs == null || dirtyTs.isBefore(cutoffUtc)) {
        dirtyMap.remove(entry.key);
        changed = true;
      }
    }
    if (changed) {
      _writeDirtyMap(dirtyMap);
    }
  }

  String? _getRaw(String key) {
    try {
      return web.window.localStorage.getItem('$_prefix$key');
    } catch (_) {
      return null;
    }
  }

  void _setRaw(String key, String value) {
    try {
      web.window.localStorage.setItem('$_prefix$key', value);
    } catch (_) {}
  }

  List<Map<String, dynamic>> _readList(String key) {
    final raw = _getRaw(key);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (_) {}
    return [];
  }

  void _writeList(String key, List<Map<String, dynamic>> list) {
    _setRaw(key, jsonEncode(list));
  }

  Map<String, dynamic> _readMap(String key) {
    final raw = _getRaw(key);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return {};
  }

  void _writeMap(String key, Map<String, dynamic> map) {
    _setRaw(key, jsonEncode(map));
  }

  Future<void> upsertDownload(LocalOfflineRecord record) async {
    throw UnsupportedError('Tải ngoại tuyến chỉ hỗ trợ trên Windows và Android.');
  }

  Future<List<LocalOfflineRecord>> listDownloads() async => const [];

  Future<LocalOfflineRecord?> getById(String id) async => null;

  Future<LocalOfflineRecord?> getByEpisodeId(String episodeId) async => null;

  Future<void> updateStatus({
    required String id,
    required OfflineDownloadStatus status,
    int? progressPercent,
  }) async {}

  Future<void> deleteDownload(String id) async {}

  Future<void> _upsertTombstone(SyncTombstone tombstone) async {
    final rows = _readList('sync_tombstones');
    final idx = rows.indexWhere(
      (r) =>
          r['entity_type'] == tombstone.entityType &&
          r['profile_id'] == tombstone.profileId &&
          r['entity_id'] == tombstone.entityId,
    );
    if (idx >= 0) {
      final existingDeleted = DateTime.tryParse(
        rows[idx]['deleted_at']?.toString() ?? '',
      )?.toUtc();
      if (existingDeleted != null &&
          existingDeleted.isAfter(tombstone.deletedAt.toUtc())) {
        return;
      }
      rows[idx] = {
        'entity_type': tombstone.entityType,
        'profile_id': tombstone.profileId,
        'entity_id': tombstone.entityId,
        'deleted_at': tombstone.deletedAt.toUtc().toIso8601String(),
      };
    } else {
      rows.add({
        'entity_type': tombstone.entityType,
        'profile_id': tombstone.profileId,
        'entity_id': tombstone.entityId,
        'deleted_at': tombstone.deletedAt.toUtc().toIso8601String(),
      });
    }
    _writeList('sync_tombstones', rows);
  }

  void _deleteTombstone({
    required String entityType,
    required String profileId,
    required String entityId,
  }) {
    final rows = _readList('sync_tombstones');
    rows.removeWhere(
      (r) =>
          r['entity_type'] == entityType &&
          r['profile_id'] == profileId &&
          r['entity_id'] == entityId,
    );
    _writeList('sync_tombstones', rows);
  }

  Future<List<SyncTombstone>> listSyncTombstones() async {
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final rows = _readList('sync_tombstones');
    rows.sort(
      (a, b) => (b['deleted_at']?.toString() ?? '')
          .compareTo(a['deleted_at']?.toString() ?? ''),
    );
    return rows
        .map(
          (row) => SyncTombstone(
            entityType: row['entity_type']?.toString() ?? '',
            profileId:
                row['profile_id']?.toString() ?? ViewerProfile.defaultProfileId,
            entityId: row['entity_id']?.toString() ?? '',
            deletedAt: DateTime.tryParse(row['deleted_at']?.toString() ?? '')
                    ?.toUtc() ??
                epochZero,
          ),
        )
        .toList(growable: false);
  }

  Future<void> upsertWatchProgress(
    ContinueWatchingItem item, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('watch_progress');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['episode_id'] == item.episodeId,
    );
    rows.add({
      'profile_id': profileId,
      'episode_id': item.episodeId,
      'title_id': item.titleId,
      'title_slug': item.titleSlug,
      'episode_slug': item.episodeSlug,
      'title_name': item.title,
      'episode_title': item.episodeTitle,
      'poster_url': item.posterUrl,
      'backdrop_url': item.backdropUrl,
      'poster_aspect': item.posterAspect,
      'position_seconds': item.positionSeconds,
      'duration_seconds': item.durationSeconds,
      'completed': item.completed,
      'updated_at': item.updatedAt.toUtc().toIso8601String(),
    });
    _writeList('watch_progress', rows);
    _deleteTombstone(
      entityType: SyncTombstone.typeWatchProgress,
      profileId: profileId,
      entityId: item.episodeId,
    );
    _markDirty(SyncTombstone.typeWatchProgress, profileId, item.episodeId);
  }

  Future<List<ContinueWatchingItem>> listContinueWatching({
    int limit = 20,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('watch_progress')
        .where((r) => r['profile_id'] == profileId && r['completed'] != true)
        .toList();
    rows.sort((a, b) =>
        (b['updated_at']?.toString() ?? '').compareTo(a['updated_at']?.toString() ?? ''));
    return rows.take(limit).map(_mapProgress).toList(growable: false);
  }

  Future<List<ContinueWatchingItem>> listWatchHistory({
    int limit = 60,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('watch_progress')
        .where((r) => r['profile_id'] == profileId)
        .toList();
    rows.sort((a, b) =>
        (b['updated_at']?.toString() ?? '').compareTo(a['updated_at']?.toString() ?? ''));
    return rows.take(limit).map(_mapProgress).toList(growable: false);
  }

  Future<ContinueWatchingItem?> getWatchProgressByEpisode(
    String episodeId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    for (final row in _readList('watch_progress')) {
      if (row['profile_id'] == profileId && row['episode_id'] == episodeId) {
        return _mapProgress(row);
      }
    }
    return null;
  }

  Future<ContinueWatchingItem?> getLatestWatchProgressByTitle(
    String titleSlug, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('watch_progress')
        .where((r) => r['profile_id'] == profileId && r['title_slug'] == titleSlug)
        .toList();
    if (rows.isEmpty) return null;
    rows.sort((a, b) =>
        (b['updated_at']?.toString() ?? '').compareTo(a['updated_at']?.toString() ?? ''));
    return _mapProgress(rows.first);
  }

  Future<void> deleteWatchProgress(
    String episodeId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('watch_progress');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['episode_id'] == episodeId,
    );
    _writeList('watch_progress', rows);
    await _upsertTombstone(
      SyncTombstone(
        entityType: SyncTombstone.typeWatchProgress,
        profileId: profileId,
        entityId: episodeId,
        deletedAt: DateTime.now().toUtc(),
      ),
    );
    _removeDirtyEntities(
      entityType: SyncTombstone.typeWatchProgress,
      profileId: profileId,
      entityIds: [episodeId],
    );
  }

  Future<void> upsertWatchlist(
    TitleSummary title, {
    String profileId = ViewerProfile.defaultProfileId,
    DateTime? savedAt,
  }) async {
    final rows = _readList('watchlist');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['title_id'] == title.id,
    );
    rows.insert(0, {
      'profile_id': profileId,
      'title_id': title.id,
      'slug': title.slug,
      'payload_json': title.toJson(),
      'saved_at': (savedAt ?? DateTime.now().toUtc()).toUtc().toIso8601String(),
    });
    _writeList('watchlist', rows);
    _deleteTombstone(
      entityType: SyncTombstone.typeWatchlist,
      profileId: profileId,
      entityId: title.id,
    );
    _markDirty(SyncTombstone.typeWatchlist, profileId, title.id);
  }

  Future<void> removeWatchlist(
    String titleId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final rows = _readList('watchlist');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['title_id'] == titleId,
    );
    _writeList('watchlist', rows);
    await _upsertTombstone(
      SyncTombstone(
        entityType: SyncTombstone.typeWatchlist,
        profileId: profileId,
        entityId: titleId,
        deletedAt: DateTime.now().toUtc(),
      ),
    );
    _removeDirtyEntities(
      entityType: SyncTombstone.typeWatchlist,
      profileId: profileId,
      entityIds: [titleId],
    );
  }

  Future<List<TimestampedWatchlistItem>> listWatchlistWithTimestamps({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final rows = _readList('watchlist')
        .where((r) => r['profile_id'] == profileId)
        .toList();
    rows.sort((a, b) =>
        (b['saved_at']?.toString() ?? '').compareTo(a['saved_at']?.toString() ?? ''));
    final result = <TimestampedWatchlistItem>[];
    for (final row in rows) {
      final rawPayload = row['payload_json'];
      Map<String, dynamic>? map;
      if (rawPayload is Map<String, dynamic>) {
        map = rawPayload;
      } else if (rawPayload is Map) {
        map = Map<String, dynamic>.from(rawPayload);
      }
      if (map == null) continue;
      final savedAt =
          DateTime.tryParse(row['saved_at']?.toString() ?? '')?.toUtc() ??
              epochZero;
      result.add(
        TimestampedWatchlistItem(
          title: TitleSummary.fromJson(map),
          savedAt: savedAt,
        ),
      );
    }
    return result;
  }

  Future<List<TitleSummary>> listWatchlist({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final items = await listWatchlistWithTimestamps(profileId: profileId);
    return items.map((e) => e.title).toList(growable: false);
  }

  Future<bool> isInWatchlist(
    String titleId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    return _readList('watchlist').any(
      (r) => r['profile_id'] == profileId && r['title_id'] == titleId,
    );
  }

  Future<void> addSearchQuery(
    String query, {
    String profileId = ViewerProfile.defaultProfileId,
    DateTime? searchedAt,
  }) async {
    final normalized = query.trim();
    if (normalized.isEmpty) return;
    final rows = _readList('search_history');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['query'] == normalized,
    );
    rows.insert(0, {
      'profile_id': profileId,
      'query': normalized,
      'searched_at':
          (searchedAt ?? DateTime.now().toUtc()).toUtc().toIso8601String(),
    });
    _writeList('search_history', rows);
    _deleteTombstone(
      entityType: SyncTombstone.typeSearchHistory,
      profileId: profileId,
      entityId: normalized,
    );
    _markDirty(SyncTombstone.typeSearchHistory, profileId, normalized);
  }

  Future<List<TimestampedSearchHistoryItem>> listSearchHistoryWithTimestamps({
    int limit = 12,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final rows = _readList('search_history')
        .where((r) => r['profile_id'] == profileId)
        .toList();
    rows.sort((a, b) => (b['searched_at']?.toString() ?? '')
        .compareTo(a['searched_at']?.toString() ?? ''));
    return rows
        .take(limit)
        .map(
          (r) => TimestampedSearchHistoryItem(
            query: r['query']?.toString() ?? '',
            searchedAt:
                DateTime.tryParse(r['searched_at']?.toString() ?? '')?.toUtc() ??
                    epochZero,
          ),
        )
        .where((e) => e.query.isNotEmpty)
        .toList(growable: false);
  }

  Future<List<String>> listSearchHistory({
    int limit = 12,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final items = await listSearchHistoryWithTimestamps(
      limit: limit,
      profileId: profileId,
    );
    return items.map((e) => e.query).toList(growable: false);
  }

  Future<void> deleteSearchQuery(
    String query, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final normalized = query.trim();
    if (normalized.isEmpty) return;
    final rows = _readList('search_history');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['query'] == normalized,
    );
    _writeList('search_history', rows);
    await _upsertTombstone(
      SyncTombstone(
        entityType: SyncTombstone.typeSearchHistory,
        profileId: profileId,
        entityId: normalized,
        deletedAt: DateTime.now().toUtc(),
      ),
    );
    _removeDirtyEntities(
      entityType: SyncTombstone.typeSearchHistory,
      profileId: profileId,
      entityIds: [normalized],
    );
  }

  Future<void> clearSearchHistory({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final deletedAt = DateTime.now().toUtc();
    final rows = _readList('search_history');
    for (final row in rows) {
      if (row['profile_id'] != profileId) continue;
      final q = row['query']?.toString().trim() ?? '';
      if (q.isEmpty) continue;
      await _upsertTombstone(
        SyncTombstone(
          entityType: SyncTombstone.typeSearchHistory,
          profileId: profileId,
          entityId: q,
          deletedAt: deletedAt,
        ),
      );
    }
    rows.removeWhere((r) => r['profile_id'] == profileId);
    _writeList('search_history', rows);
    _removeDirtyEntities(
      entityType: SyncTombstone.typeSearchHistory,
      profileId: profileId,
    );
  }

  Future<void> clearAllWatchProgress({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final deletedAt = DateTime.now().toUtc();
    final rows = _readList('watch_progress');
    for (final row in rows) {
      if (row['profile_id'] != profileId) continue;
      final epId = row['episode_id']?.toString().trim() ?? '';
      if (epId.isEmpty) continue;
      await _upsertTombstone(
        SyncTombstone(
          entityType: SyncTombstone.typeWatchProgress,
          profileId: profileId,
          entityId: epId,
          deletedAt: deletedAt,
        ),
      );
    }
    rows.removeWhere((r) => r['profile_id'] == profileId);
    _writeList('watch_progress', rows);
    _removeDirtyEntities(
      entityType: SyncTombstone.typeWatchProgress,
      profileId: profileId,
    );
  }

  Future<void> clearUserSyncData() async {
    _writeList('watch_progress', const []);
    _writeList('watchlist', const []);
    _writeList('search_history', const []);
    _writeList('viewer_profiles', const []);
    _writeList('sync_tombstones', const []);
    final settings = _readMap('settings');
    settings.remove('app_settings_v1');
    settings.remove('active_viewer_profile_id_v1');
    settings.remove('settings_updated_at_v1');
    settings.remove('cloud_sync_last_synced_at_v1');
    settings.remove(_syncDirtyEntitiesKey);
    _writeMap('settings', settings);
  }

  Future<void> replaceViewerProfiles(List<ViewerProfile> profiles) async {
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final nextProfiles = profiles.isNotEmpty
        ? profiles
        : [
            ViewerProfile(
              id: ViewerProfile.defaultProfileId,
              name: 'Chính',
              avatarColorHex: 0xFFEAB308,
              isKids: false,
              createdAt: epochZero,
              updatedAt: epochZero,
            ),
          ];
    _writeList(
      'viewer_profiles',
      nextProfiles
          .map((p) => Map<String, dynamic>.from(p.toDbMap()))
          .toList(growable: false),
    );
  }

  Future<void> mergeViewerProfiles(
    List<ViewerProfile> remoteProfiles, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  }) async {
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    for (final t in tombstones) {
      if (t.entityType == SyncTombstone.typeViewerProfile &&
          t.entityId.isNotEmpty &&
          t.entityId != ViewerProfile.defaultProfileId) {
        await _upsertTombstone(t);
      }
    }

    final deletedByProfileId = <String, DateTime>{};
    for (final row in _readList('sync_tombstones')) {
      if (row['entity_type'] != SyncTombstone.typeViewerProfile) continue;
      final eid = row['entity_id']?.toString() ?? '';
      if (eid.isEmpty) continue;
      deletedByProfileId[eid] =
          DateTime.tryParse(row['deleted_at']?.toString() ?? '')?.toUtc() ??
              epochZero;
    }

    final localById = <String, ViewerProfile>{
      for (final row in _readList('viewer_profiles'))
        ViewerProfile.fromDbMap(row).id: ViewerProfile.fromDbMap(row),
    };

    for (final entry in localById.entries.toList()) {
      if (entry.key == ViewerProfile.defaultProfileId) continue;
      final deletedAt = deletedByProfileId[entry.key];
      if (deletedAt != null) {
        if (!entry.value.updatedAt.isAfter(deletedAt)) {
          localById.remove(entry.key);
          _writeList(
            'watch_progress',
            _readList('watch_progress')
              ..removeWhere((r) => r['profile_id'] == entry.key),
          );
          _writeList(
            'watchlist',
            _readList('watchlist')
              ..removeWhere((r) => r['profile_id'] == entry.key),
          );
          _writeList(
            'search_history',
            _readList('search_history')
              ..removeWhere((r) => r['profile_id'] == entry.key),
          );
        } else {
          _deleteTombstone(
            entityType: SyncTombstone.typeViewerProfile,
            profileId: ViewerProfile.defaultProfileId,
            entityId: entry.key,
          );
        }
      }
    }

    final merged = <String, ViewerProfile>{};
    if (!pruneMissingBeforeSync) {
      merged.addAll(localById);
    } else {
      for (final entry in localById.entries) {
        if (entry.key == ViewerProfile.defaultProfileId ||
            !entry.value.updatedAt.isBefore(syncStartedAt.toUtc())) {
          merged[entry.key] = entry.value;
        }
      }
    }

    for (final remote in remoteProfiles) {
      final deletedAt = remote.id == ViewerProfile.defaultProfileId
          ? null
          : deletedByProfileId[remote.id];
      if (deletedAt != null && !remote.updatedAt.isAfter(deletedAt)) {
        continue;
      }
      if (deletedAt != null && remote.updatedAt.isAfter(deletedAt)) {
        _deleteTombstone(
          entityType: SyncTombstone.typeViewerProfile,
          profileId: ViewerProfile.defaultProfileId,
          entityId: remote.id,
        );
      }
      final local = localById[remote.id];
      if (local == null) {
        merged[remote.id] = remote;
      } else if (local.updatedAt.isAfter(remote.updatedAt)) {
        merged[remote.id] = local;
      } else if (remote.updatedAt.isAfter(local.updatedAt)) {
        merged[remote.id] = remote;
      } else if (!local.updatedAt.isBefore(syncStartedAt.toUtc())) {
        merged[remote.id] = local;
      } else {
        merged[remote.id] = remote;
      }
    }

    if (!merged.containsKey(ViewerProfile.defaultProfileId)) {
      merged[ViewerProfile.defaultProfileId] =
          localById[ViewerProfile.defaultProfileId] ??
              ViewerProfile(
                id: ViewerProfile.defaultProfileId,
                name: 'Chính',
                avatarColorHex: 0xFFEAB308,
                isKids: false,
                createdAt: epochZero,
                updatedAt: epochZero,
              );
    }

    _writeList(
      'viewer_profiles',
      merged.values
          .map((p) => Map<String, dynamic>.from(p.toDbMap()))
          .toList(growable: false),
    );
  }

  Future<void> replaceProfileContinueWatching(
    String profileId,
    List<ContinueWatchingItem> items,
  ) async {
    final rows = _readList('watch_progress')
      ..removeWhere((r) => r['profile_id'] == profileId);
    for (final item in items) {
      rows.add({
        'profile_id': profileId,
        'episode_id': item.episodeId,
        'title_id': item.titleId,
        'title_slug': item.titleSlug,
        'episode_slug': item.episodeSlug,
        'title_name': item.title,
        'episode_title': item.episodeTitle,
        'poster_url': item.posterUrl,
        'backdrop_url': item.backdropUrl,
        'poster_aspect': item.posterAspect,
        'position_seconds': item.positionSeconds,
        'duration_seconds': item.durationSeconds,
        'completed': item.completed,
        'updated_at': item.updatedAt.toUtc().toIso8601String(),
      });
    }
    _writeList('watch_progress', rows);
  }

  Future<void> mergeProfileContinueWatching(
    String profileId,
    List<ContinueWatchingItem> remoteItems, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  }) async {
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    for (final t in tombstones) {
      if (t.entityType == SyncTombstone.typeWatchProgress &&
          t.profileId == profileId &&
          t.entityId.isNotEmpty) {
        await _upsertTombstone(t);
      }
    }

    final deletedByEpisodeId = <String, DateTime>{};
    for (final row in _readList('sync_tombstones')) {
      if (row['entity_type'] != SyncTombstone.typeWatchProgress ||
          row['profile_id'] != profileId) {
        continue;
      }
      final eid = row['entity_id']?.toString() ?? '';
      if (eid.isEmpty) continue;
      deletedByEpisodeId[eid] =
          DateTime.tryParse(row['deleted_at']?.toString() ?? '')?.toUtc() ??
              epochZero;
    }

    final allRows = _readList('watch_progress');
    final otherRows =
        allRows.where((r) => r['profile_id'] != profileId).toList();
    final localById = <String, ContinueWatchingItem>{
      for (final row in allRows)
        if (row['profile_id'] == profileId)
          _mapProgress(row).episodeId: _mapProgress(row),
    };

    for (final entry in localById.entries.toList()) {
      final deletedAt = deletedByEpisodeId[entry.key];
      if (deletedAt != null) {
        if (!entry.value.updatedAt.toUtc().isAfter(deletedAt)) {
          localById.remove(entry.key);
        } else {
          _deleteTombstone(
            entityType: SyncTombstone.typeWatchProgress,
            profileId: profileId,
            entityId: entry.key,
          );
        }
      }
    }

    final dirtyIds = _dirtyTimestampsForProfile(
      SyncTombstone.typeWatchProgress,
      profileId,
    );
    final merged = <String, ContinueWatchingItem>{};
    if (!pruneMissingBeforeSync) {
      merged.addAll(localById);
    } else {
      for (final entry in localById.entries) {
        if (!entry.value.updatedAt.toUtc().isBefore(syncStartedAt.toUtc()) ||
            dirtyIds.containsKey(entry.key)) {
          merged[entry.key] = entry.value;
        }
      }
    }

    for (final remote in remoteItems) {
      final remoteUpdated = remote.updatedAt.toUtc();
      final deletedAt = deletedByEpisodeId[remote.episodeId];
      if (deletedAt != null && !remoteUpdated.isAfter(deletedAt)) {
        continue;
      }
      if (deletedAt != null && remoteUpdated.isAfter(deletedAt)) {
        _deleteTombstone(
          entityType: SyncTombstone.typeWatchProgress,
          profileId: profileId,
          entityId: remote.episodeId,
        );
      }
      final local = localById[remote.episodeId];
      if (local == null) {
        merged[remote.episodeId] = remote;
        continue;
      }
      final localUpdated = local.updatedAt.toUtc();
      final preferLocal = localUpdated.isAfter(remoteUpdated) ||
          (!remoteUpdated.isAfter(localUpdated) &&
              (!localUpdated.isBefore(syncStartedAt.toUtc()) ||
                  local.positionSeconds >= remote.positionSeconds));
      final winner = preferLocal ? local : remote;
      final other = preferLocal ? remote : local;
      merged[remote.episodeId] = winner.copyWith(
        posterUrl: winner.posterUrl ?? other.posterUrl,
        backdropUrl: winner.backdropUrl ?? other.backdropUrl,
        posterAspect: winner.posterAspect ?? other.posterAspect,
      );
    }

    for (final item in merged.values) {
      otherRows.add({
        'profile_id': profileId,
        'episode_id': item.episodeId,
        'title_id': item.titleId,
        'title_slug': item.titleSlug,
        'episode_slug': item.episodeSlug,
        'title_name': item.title,
        'episode_title': item.episodeTitle,
        'poster_url': item.posterUrl,
        'backdrop_url': item.backdropUrl,
        'poster_aspect': item.posterAspect,
        'position_seconds': item.positionSeconds,
        'duration_seconds': item.durationSeconds,
        'completed': item.completed,
        'updated_at': item.updatedAt.toUtc().toIso8601String(),
      });
    }
    _writeList('watch_progress', otherRows);
  }

  Future<void> replaceProfileWatchlist(
    String profileId,
    List<TitleSummary> items,
  ) async {
    final rows = _readList('watchlist')
      ..removeWhere((r) => r['profile_id'] == profileId);
    final nowUtc = DateTime.now().toUtc();
    for (var i = 0; i < items.length; i++) {
      final title = items[i];
      rows.add({
        'profile_id': profileId,
        'title_id': title.id,
        'slug': title.slug,
        'payload_json': title.toJson(),
        'saved_at': nowUtc.subtract(Duration(milliseconds: i)).toIso8601String(),
      });
    }
    _writeList('watchlist', rows);
  }

  Future<void> mergeProfileWatchlist(
    String profileId,
    List<TimestampedWatchlistItem> remoteItems, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  }) async {
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    for (final t in tombstones) {
      if (t.entityType == SyncTombstone.typeWatchlist &&
          t.profileId == profileId &&
          t.entityId.isNotEmpty) {
        await _upsertTombstone(t);
      }
    }

    final deletedByTitleId = <String, DateTime>{};
    for (final row in _readList('sync_tombstones')) {
      if (row['entity_type'] != SyncTombstone.typeWatchlist ||
          row['profile_id'] != profileId) {
        continue;
      }
      final eid = row['entity_id']?.toString() ?? '';
      if (eid.isEmpty) continue;
      deletedByTitleId[eid] =
          DateTime.tryParse(row['deleted_at']?.toString() ?? '')?.toUtc() ??
              epochZero;
    }

    final allRows = _readList('watchlist');
    final otherRows =
        allRows.where((r) => r['profile_id'] != profileId).toList();
    final localById = <String, TimestampedWatchlistItem>{};
    for (final row in allRows) {
      if (row['profile_id'] != profileId) continue;
      final rawPayload = row['payload_json'];
      Map<String, dynamic>? map;
      if (rawPayload is Map<String, dynamic>) {
        map = rawPayload;
      } else if (rawPayload is Map) {
        map = Map<String, dynamic>.from(rawPayload);
      }
      if (map == null) continue;
      final title = TitleSummary.fromJson(map);
      final savedAt =
          DateTime.tryParse(row['saved_at']?.toString() ?? '')?.toUtc() ??
              epochZero;
      localById[title.id] = TimestampedWatchlistItem(
        title: title,
        savedAt: savedAt,
      );
    }

    for (final entry in localById.entries.toList()) {
      final deletedAt = deletedByTitleId[entry.key];
      if (deletedAt != null) {
        if (!entry.value.savedAt.toUtc().isAfter(deletedAt)) {
          localById.remove(entry.key);
        } else {
          _deleteTombstone(
            entityType: SyncTombstone.typeWatchlist,
            profileId: profileId,
            entityId: entry.key,
          );
        }
      }
    }

    final dirtyIds = _dirtyTimestampsForProfile(
      SyncTombstone.typeWatchlist,
      profileId,
    );
    final merged = <String, TimestampedWatchlistItem>{};
    if (!pruneMissingBeforeSync) {
      merged.addAll(localById);
    } else {
      for (final entry in localById.entries) {
        if (!entry.value.savedAt.toUtc().isBefore(syncStartedAt.toUtc()) ||
            dirtyIds.containsKey(entry.key)) {
          merged[entry.key] = entry.value;
        }
      }
    }

    for (final remote in remoteItems) {
      final remoteSaved = remote.savedAt.toUtc();
      final deletedAt = deletedByTitleId[remote.title.id];
      if (deletedAt != null && !remoteSaved.isAfter(deletedAt)) {
        continue;
      }
      if (deletedAt != null && remoteSaved.isAfter(deletedAt)) {
        _deleteTombstone(
          entityType: SyncTombstone.typeWatchlist,
          profileId: profileId,
          entityId: remote.title.id,
        );
      }
      final local = localById[remote.title.id];
      if (local == null) {
        merged[remote.title.id] = remote;
      } else if (!remote.hasExplicitTimestamp) {
        merged[remote.title.id] =
            !local.savedAt.toUtc().isBefore(syncStartedAt.toUtc())
                ? local
                : remote;
      } else if (local.savedAt.toUtc().isAfter(remoteSaved)) {
        merged[remote.title.id] = local;
      } else if (remoteSaved.isAfter(local.savedAt.toUtc())) {
        merged[remote.title.id] = remote;
      } else if (!local.savedAt.toUtc().isBefore(syncStartedAt.toUtc())) {
        merged[remote.title.id] = local;
      } else {
        merged[remote.title.id] = remote;
      }
    }

    for (final item in merged.values) {
      otherRows.add({
        'profile_id': profileId,
        'title_id': item.title.id,
        'slug': item.title.slug,
        'payload_json': item.title.toJson(),
        'saved_at': item.savedAt.toUtc().toIso8601String(),
      });
    }
    _writeList('watchlist', otherRows);
  }

  Future<void> replaceProfileSearchHistory(
    String profileId,
    List<String> queries,
  ) async {
    final rows = _readList('search_history')
      ..removeWhere((r) => r['profile_id'] == profileId);
    final nowUtc = DateTime.now().toUtc();
    final seen = <String>{};
    var orderIndex = 0;
    for (final raw in queries) {
      final normalized = raw.trim();
      if (normalized.isEmpty || !seen.add(normalized)) continue;
      rows.add({
        'profile_id': profileId,
        'query': normalized,
        'searched_at': nowUtc
            .subtract(Duration(milliseconds: orderIndex))
            .toIso8601String(),
      });
      orderIndex++;
    }
    _writeList('search_history', rows);
  }

  Future<void> mergeProfileSearchHistory(
    String profileId,
    List<TimestampedSearchHistoryItem> remoteItems, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  }) async {
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    for (final t in tombstones) {
      if (t.entityType == SyncTombstone.typeSearchHistory &&
          t.profileId == profileId &&
          t.entityId.isNotEmpty) {
        await _upsertTombstone(t);
      }
    }

    final deletedByQuery = <String, DateTime>{};
    for (final row in _readList('sync_tombstones')) {
      if (row['entity_type'] != SyncTombstone.typeSearchHistory ||
          row['profile_id'] != profileId) {
        continue;
      }
      final eid = row['entity_id']?.toString() ?? '';
      if (eid.isEmpty) continue;
      deletedByQuery[eid] =
          DateTime.tryParse(row['deleted_at']?.toString() ?? '')?.toUtc() ??
              epochZero;
    }

    final allRows = _readList('search_history');
    final otherRows =
        allRows.where((r) => r['profile_id'] != profileId).toList();
    final localByQuery = <String, TimestampedSearchHistoryItem>{};
    for (final row in allRows) {
      if (row['profile_id'] != profileId) continue;
      final q = (row['query']?.toString() ?? '').trim();
      if (q.isEmpty) continue;
      final searchedAt =
          DateTime.tryParse(row['searched_at']?.toString() ?? '')?.toUtc() ??
              epochZero;
      localByQuery[q] = TimestampedSearchHistoryItem(
        query: q,
        searchedAt: searchedAt,
      );
    }

    for (final entry in localByQuery.entries.toList()) {
      final deletedAt = deletedByQuery[entry.key];
      if (deletedAt != null) {
        if (!entry.value.searchedAt.toUtc().isAfter(deletedAt)) {
          localByQuery.remove(entry.key);
        } else {
          _deleteTombstone(
            entityType: SyncTombstone.typeSearchHistory,
            profileId: profileId,
            entityId: entry.key,
          );
        }
      }
    }

    final dirtyIds = _dirtyTimestampsForProfile(
      SyncTombstone.typeSearchHistory,
      profileId,
    );
    final merged = <String, TimestampedSearchHistoryItem>{};
    if (!pruneMissingBeforeSync) {
      merged.addAll(localByQuery);
    } else {
      for (final entry in localByQuery.entries) {
        if (!entry.value.searchedAt.toUtc().isBefore(syncStartedAt.toUtc()) ||
            dirtyIds.containsKey(entry.key)) {
          merged[entry.key] = entry.value;
        }
      }
    }

    for (final remote in remoteItems) {
      final q = remote.query.trim();
      if (q.isEmpty) continue;
      final remoteSearched = remote.searchedAt.toUtc();
      final deletedAt = deletedByQuery[q];
      if (deletedAt != null && !remoteSearched.isAfter(deletedAt)) {
        continue;
      }
      if (deletedAt != null && remoteSearched.isAfter(deletedAt)) {
        _deleteTombstone(
          entityType: SyncTombstone.typeSearchHistory,
          profileId: profileId,
          entityId: q,
        );
      }
      final local = localByQuery[q];
      if (local == null) {
        merged[q] = TimestampedSearchHistoryItem(
          query: q,
          searchedAt: remoteSearched,
          hasExplicitTimestamp: remote.hasExplicitTimestamp,
        );
      } else if (!remote.hasExplicitTimestamp) {
        merged[q] = !local.searchedAt.toUtc().isBefore(syncStartedAt.toUtc())
            ? local
            : TimestampedSearchHistoryItem(
                query: q,
                searchedAt: remoteSearched,
                hasExplicitTimestamp: false,
              );
      } else if (local.searchedAt.toUtc().isAfter(remoteSearched)) {
        merged[q] = local;
      } else if (remoteSearched.isAfter(local.searchedAt.toUtc())) {
        merged[q] = TimestampedSearchHistoryItem(
          query: q,
          searchedAt: remoteSearched,
        );
      } else {
        merged[q] = !local.searchedAt.toUtc().isBefore(syncStartedAt.toUtc())
            ? local
            : TimestampedSearchHistoryItem(
                query: q,
                searchedAt: remoteSearched,
              );
      }
    }

    for (final item in merged.values) {
      otherRows.add({
        'profile_id': profileId,
        'query': item.query,
        'searched_at': item.searchedAt.toUtc().toIso8601String(),
      });
    }
    _writeList('search_history', otherRows);
  }

  Future<List<ViewerProfile>> listViewerProfiles() async {
    final raw = _readList('viewer_profiles');
    if (raw.isEmpty) {
      final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final profile = ViewerProfile(
        id: ViewerProfile.defaultProfileId,
        name: 'Chính',
        avatarColorHex: 0xFFEAB308,
        isKids: false,
        createdAt: epochZero,
        updatedAt: epochZero,
      );
      _writeList('viewer_profiles', [Map<String, dynamic>.from(profile.toDbMap())]);
      return [profile];
    }
    return raw.map(ViewerProfile.fromDbMap).toList(growable: false);
  }

  Future<void> upsertViewerProfile(ViewerProfile profile) async {
    final rows = _readList('viewer_profiles');
    rows.removeWhere((r) => r['id'] == profile.id);
    rows.add(Map<String, dynamic>.from(profile.toDbMap()));
    _writeList('viewer_profiles', rows);
    _deleteTombstone(
      entityType: SyncTombstone.typeViewerProfile,
      profileId: ViewerProfile.defaultProfileId,
      entityId: profile.id,
    );
  }

  Future<void> deleteViewerProfile(String profileId) async {
    if (profileId == ViewerProfile.defaultProfileId) {
      throw StateError('Không thể xóa hồ sơ mặc định.');
    }
    await _upsertTombstone(
      SyncTombstone(
        entityType: SyncTombstone.typeViewerProfile,
        profileId: ViewerProfile.defaultProfileId,
        entityId: profileId,
        deletedAt: DateTime.now().toUtc(),
      ),
    );
    final profiles = _readList('viewer_profiles')
      ..removeWhere((r) => r['id'] == profileId);
    _writeList('viewer_profiles', profiles);

    final progress = _readList('watch_progress')
      ..removeWhere((r) => r['profile_id'] == profileId);
    _writeList('watch_progress', progress);

    final watchlist = _readList('watchlist')
      ..removeWhere((r) => r['profile_id'] == profileId);
    _writeList('watchlist', watchlist);

    final history = _readList('search_history')
      ..removeWhere((r) => r['profile_id'] == profileId);
    _writeList('search_history', history);

    _removeDirtyEntities(
      entityType: SyncTombstone.typeWatchProgress,
      profileId: profileId,
    );
    _removeDirtyEntities(
      entityType: SyncTombstone.typeWatchlist,
      profileId: profileId,
    );
    _removeDirtyEntities(
      entityType: SyncTombstone.typeSearchHistory,
      profileId: profileId,
    );
  }

  Future<String?> getSetting(String key) async {
    if (key.startsWith('cached_')) {
      final direct = _getRaw('setting_$key');
      if (direct != null) {
        return direct;
      }
    }
    final map = _readMap('settings');
    return map[key]?.toString();
  }

  Future<void> setSetting(String key, String value) async {
    if (key.startsWith('cached_')) {
      _setRaw('setting_$key', value);
      return;
    }
    final map = _readMap('settings');
    map[key] = value;
    _writeMap('settings', map);
  }

  ContinueWatchingItem _mapProgress(Map<String, dynamic> row) {
    return ContinueWatchingItem(
      episodeId: row['episode_id'] as String,
      titleId: row['title_id'] as String,
      titleSlug: row['title_slug'] as String,
      episodeSlug: row['episode_slug'] as String,
      title: row['title_name'] as String,
      episodeTitle: row['episode_title'] as String,
      posterUrl: row['poster_url'] as String?,
      backdropUrl: row['backdrop_url'] as String?,
      posterAspect: row['poster_aspect'] as String?,
      positionSeconds: (row['position_seconds'] as num).toInt(),
      durationSeconds: (row['duration_seconds'] as num).toInt(),
      completed: row['completed'] == true || row['completed'] == 1,
      updatedAt: DateTime.parse(row['updated_at'] as String),
    );
  }

  Future<void> close() async {}
}
