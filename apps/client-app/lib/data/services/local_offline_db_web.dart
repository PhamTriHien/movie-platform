import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../../domain/models/app_settings.dart';
import '../../domain/models/offline_models.dart';
import '../../domain/models/playback_models.dart';
import '../../domain/models/sync_models.dart';
import '../../domain/models/title_models.dart';
import '../../domain/models/user_collection.dart';
import '../../domain/models/viewer_profile.dart';
import 'local_offline_store.dart';

class LocalOfflineDb implements LocalOfflineStore {
  LocalOfflineDb({
    Object? databaseFactoryOverride,
    String? databasePathOverride,
  });

  static const _idbName = 'movie_platform_offline_db';
  static const _idbVersion = 1;
  static const _idbStoreName = 'kv';
  static const _prefix = 'movie_platform_db_v1_';
  static const _legacyAltPrefix = 'mp_local_db_';
  static const String _syncDirtyEntitiesKey = 'sync_dirty_entities_v1';

  final Map<String, String> _cache = <String, String>{};
  final List<String> _cachedKeyOrder = <String>[];
  web.IDBDatabase? _idb;
  Future<void>? _initFuture;
  int _initGeneration = 0;
  bool _initialized = false;
  bool _closed = false;
  bool _useLocalStorageFallback = false;

  Future<void> init() => _ensureInitialized();

  Future<void> _ensureInitialized() {
    if (_closed) {
      return Future<void>.error(
        StateError('LocalOfflineDb has already been closed'),
      );
    }
    if (_initialized) {
      return Future<void>.value();
    }
    final generation = _initGeneration;
    return _initFuture ??= _initializeStore(generation);
  }

  Future<void> _initializeStore(int generation) async {
    web.IDBDatabase? openedDb;
    try {
      final db = await _openIndexedDb();
      openedDb = db;
      if (_closed || generation != _initGeneration) {
        if (db != null) {
          try {
            db.close();
          } catch (_) {}
        }
        return;
      }
      if (db != null) {
        _idb = db;
        await _loadAllFromIdb(db);
        if (_closed || generation != _initGeneration) {
          try {
            db.close();
          } catch (_) {}
          if (identical(_idb, db)) {
            _idb = null;
          }
          return;
        }
        await _migrateFromLocalStorage(db);
        if (_closed || generation != _initGeneration) {
          try {
            db.close();
          } catch (_) {}
          if (identical(_idb, db)) {
            _idb = null;
          }
          return;
        }
      } else {
        _useLocalStorageFallback = true;
        _hydrateFromLocalStorage();
      }
    } catch (_) {
      if (_closed || generation != _initGeneration) {
        if (openedDb != null) {
          try {
            openedDb.close();
          } catch (_) {}
        }
        return;
      }
      _useLocalStorageFallback = true;
      _hydrateFromLocalStorage();
    } finally {
      if (!_closed && generation == _initGeneration) {
        _initialized = true;
      }
    }
  }

  Future<web.IDBDatabase?> _openIndexedDb() async {
    try {
      final factory = web.window.indexedDB;
      final openReq = factory.open(_idbName, _idbVersion);
      final completer = Completer<web.IDBDatabase?>();

      openReq.onupgradeneeded = ((web.Event _) {
        try {
          final db = openReq.result as web.IDBDatabase;
          if (!db.objectStoreNames.contains(_idbStoreName)) {
            db.createObjectStore(_idbStoreName);
          }
        } catch (_) {}
      }).toJS;

      openReq.onsuccess = ((web.Event _) {
        final result = openReq.result;
        final db = result != null && !result.isUndefinedOrNull
            ? result as web.IDBDatabase
            : null;
        if (_closed || completer.isCompleted) {
          if (db != null) {
            try {
              db.close();
            } catch (_) {}
          }
          return;
        }
        completer.complete(db);
      }).toJS;

      openReq.onerror = ((web.Event _) {
        if (!completer.isCompleted) {
          completer.complete(null);
        }
      }).toJS;

      openReq.onblocked = ((web.Event _) {
        if (!completer.isCompleted) {
          completer.complete(null);
        }
      }).toJS;

      return await completer.future.timeout(
        const Duration(seconds: 4),
        onTimeout: () => null,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadAllFromIdb(web.IDBDatabase db) async {
    final completer = Completer<void>();
    try {
      final tx = db.transaction(_idbStoreName.toJS, 'readonly');
      final store = tx.objectStore(_idbStoreName);
      final cursorReq = store.openCursor();

      cursorReq.onsuccess = ((web.Event _) {
        try {
          final rawResult = cursorReq.result;
          if (rawResult == null || rawResult.isUndefinedOrNull) {
            if (!completer.isCompleted) completer.complete();
            return;
          }
          final cursor = rawResult as web.IDBCursorWithValue;
          final rawKey = cursor.key;
          final rawVal = cursor.value;
          if (rawKey != null &&
              !rawKey.isUndefinedOrNull &&
              rawVal != null &&
              !rawVal.isUndefinedOrNull) {
            final key = (rawKey as JSString).toDart;
            final value = (rawVal as JSString).toDart;
            _cache[key] = value;
            if (_isCacheKey(key)) {
              _touchCachedKey(key);
            }
          }
          cursor.continue_();
        } catch (_) {
          if (!completer.isCompleted) completer.complete();
        }
      }).toJS;

      cursorReq.onerror = ((web.Event _) {
        if (!completer.isCompleted) completer.complete();
      }).toJS;

      tx.onabort = ((web.Event _) {
        if (!completer.isCompleted) completer.complete();
      }).toJS;
    } catch (_) {
      if (!completer.isCompleted) completer.complete();
    }
    await completer.future.timeout(
      const Duration(seconds: 4),
      onTimeout: () {},
    );
  }

  Future<void> _migrateFromLocalStorage(web.IDBDatabase db) async {
    try {
      final storage = web.window.localStorage;
      final length = storage.length;
      final toMigrate = <String, String>{};
      final rawKeysToRemove = <String>[];

      for (var i = 0; i < length; i++) {
        final rawKey = storage.key(i);
        if (rawKey == null || rawKey.isEmpty) continue;
        String? logicalKey;
        var isAltLegacy = false;
        if (rawKey.startsWith(_prefix)) {
          logicalKey = rawKey.substring(_prefix.length);
        } else if (rawKey.startsWith(_legacyAltPrefix)) {
          logicalKey = rawKey.substring(_legacyAltPrefix.length);
          isAltLegacy = true;
        }
        if (logicalKey == null || logicalKey.isEmpty) continue;
        if (logicalKey == 'rev') continue;

        final value = storage.getItem(rawKey);
        if (value != null && !_cache.containsKey(logicalKey)) {
          _cache[logicalKey] = value;
          toMigrate[logicalKey] = value;
          if (_isCacheKey(logicalKey)) {
            _touchCachedKey(logicalKey);
          }
        }
        if (_isCacheKey(logicalKey) || isAltLegacy) {
          rawKeysToRemove.add(rawKey);
        }
      }

      if (toMigrate.isNotEmpty) {
        final migrated = await _putBatchIdb(db, toMigrate);
        if (!migrated) {
          return;
        }
      }

      for (final rawKey in rawKeysToRemove) {
        try {
          storage.removeItem(rawKey);
        } catch (_) {}
      }
    } catch (_) {
      // Ignore restricted localStorage access during migration.
    }
  }

  void _hydrateFromLocalStorage() {
    try {
      final storage = web.window.localStorage;
      final length = storage.length;
      for (var i = 0; i < length; i++) {
        final rawKey = storage.key(i);
        if (rawKey == null || rawKey.isEmpty) continue;
        String? logicalKey;
        if (rawKey.startsWith(_prefix)) {
          logicalKey = rawKey.substring(_prefix.length);
        } else if (rawKey.startsWith(_legacyAltPrefix)) {
          logicalKey = rawKey.substring(_legacyAltPrefix.length);
        }
        if (logicalKey == null || logicalKey.isEmpty || logicalKey == 'rev') {
          continue;
        }
        final value = storage.getItem(rawKey);
        if (value != null) {
          _cache[logicalKey] = value;
          if (_isCacheKey(logicalKey)) {
            _touchCachedKey(logicalKey);
          }
        }
      }
    } catch (_) {}
  }

  Future<bool> _putBatchIdb(
    web.IDBDatabase db,
    Map<String, String> entries,
  ) async {
    final completer = Completer<bool>();
    try {
      final tx = db.transaction(_idbStoreName.toJS, 'readwrite');
      final store = tx.objectStore(_idbStoreName);
      for (final entry in entries.entries) {
        store.put(entry.value.toJS, entry.key.toJS);
      }
      tx.oncomplete = ((web.Event _) {
        if (!completer.isCompleted) completer.complete(true);
      }).toJS;
      tx.onerror = ((web.Event _) {
        if (!completer.isCompleted) completer.complete(false);
      }).toJS;
      tx.onabort = ((web.Event _) {
        if (!completer.isCompleted) completer.complete(false);
      }).toJS;
    } catch (_) {
      if (!completer.isCompleted) completer.complete(false);
    }
    return completer.future.timeout(
      const Duration(seconds: 4),
      onTimeout: () => false,
    );
  }

  Future<bool> _putIdb(String key, String value) async {
    final db = _idb;
    if (db == null) return false;
    return _putBatchIdb(db, {key: value});
  }

  bool _isCacheKey(String key) =>
      key.startsWith('setting_cached_') || key.startsWith('cached_');

  void _touchCachedKey(String key) {
    _cachedKeyOrder.remove(key);
    _cachedKeyOrder.add(key);
  }

  bool _isQuotaExceededError(Object error) {
    final text = error.toString().toLowerCase();
    return text.contains('quota') ||
        text.contains('ns_error_dom_quota_reached') ||
        text.contains('exceeded');
  }

  List<String> _collectEvictableLocalStorageCacheKeys({String? excludeKey}) {
    final ordered = <String>[];
    final seen = <String>{};
    for (final k in _cachedKeyOrder) {
      if (k == excludeKey) continue;
      if (seen.add(k)) {
        ordered.add('$_prefix$k');
      }
    }
    try {
      final storage = web.window.localStorage;
      for (var i = 0; i < storage.length; i++) {
        final rawKey = storage.key(i);
        if (rawKey == null) continue;
        final matchesPrefix = rawKey.startsWith('$_prefix' 'setting_cached_') ||
            rawKey.startsWith('$_prefix' 'cached_') ||
            rawKey.startsWith('$_legacyAltPrefix' 'cached_');
        if (!matchesPrefix) continue;
        if (excludeKey != null && rawKey == '$_prefix$excludeKey') continue;
        if (seen.add(rawKey)) {
          ordered.add(rawKey);
        }
      }
    } catch (_) {}
    return ordered;
  }

  void _writeLocalStorageWithEviction(String key, String value) {
    final fullKey = '$_prefix$key';
    try {
      web.window.localStorage.setItem(fullKey, value);
      return;
    } catch (error) {
      if (!_isQuotaExceededError(error)) {
        return;
      }
    }

    final candidates = _collectEvictableLocalStorageCacheKeys(excludeKey: key);
    for (final candidateRawKey in candidates) {
      try {
        web.window.localStorage.removeItem(candidateRawKey);
        if (candidateRawKey.startsWith(_prefix)) {
          final logical = candidateRawKey.substring(_prefix.length);
          _cachedKeyOrder.remove(logical);
          _cache.remove(logical);
        }
      } catch (_) {}

      try {
        web.window.localStorage.setItem(fullKey, value);
        return;
      } catch (retryError) {
        if (!_isQuotaExceededError(retryError)) {
          return;
        }
      }
    }
  }

  String? _getRaw(String key) {
    final cached = _cache[key];
    if (cached != null) return cached;
    if (_useLocalStorageFallback) {
      try {
        final fromStorage = web.window.localStorage.getItem('$_prefix$key');
        if (fromStorage != null) {
          _cache[key] = fromStorage;
        }
        return fromStorage;
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  Future<void> _setRawAsync(String key, String value) async {
    _cache[key] = value;
    if (_isCacheKey(key)) {
      _touchCachedKey(key);
    }
    if (!_useLocalStorageFallback && _idb != null) {
      final stored = await _putIdb(key, value);
      if (stored) {
        if (!_isCacheKey(key)) {
          try {
            web.window.localStorage.setItem(
              '$_prefix' 'rev',
              DateTime.now().millisecondsSinceEpoch.toString(),
            );
          } catch (_) {}
        }
        return;
      }
      _useLocalStorageFallback = true;
    }
    _writeLocalStorageWithEviction(key, value);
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

  Future<void> _writeListAsync(
    String key,
    List<Map<String, dynamic>> list,
  ) async {
    await _setRawAsync(key, jsonEncode(list));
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

  Future<void> _writeMapAsync(String key, Map<String, dynamic> map) async {
    await _setRawAsync(key, jsonEncode(map));
  }

  static const String _collectionTombstoneType = 'collection';

  String _watchHistoryPausedKey(String profileId) =>
      'watch_history_paused_$profileId';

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

  Future<void> _writeDirtyMap(Map<String, String> dirtyMap) async {
    final settings = _readMap('settings');
    if (dirtyMap.isEmpty) {
      settings.remove(_syncDirtyEntitiesKey);
    } else {
      settings[_syncDirtyEntitiesKey] = jsonEncode(dirtyMap);
    }
    await _writeMapAsync('settings', settings);
  }

  Future<void> _markDirty(
    String entityType,
    String profileId,
    String entityId,
  ) async {
    final dirtyMap = _readDirtyMap();
    dirtyMap[_dirtyEntityKey(entityType, profileId, entityId)] =
        DateTime.now().toUtc().toIso8601String();
    await _writeDirtyMap(dirtyMap);
  }

  Future<void> _removeDirtyEntities({
    required String entityType,
    required String profileId,
    Iterable<String>? entityIds,
  }) async {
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
      await _writeDirtyMap(dirtyMap);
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

  @override
  Future<void> markSyncEntityClean(
    String entityType, {
    required String profileId,
    required String entityId,
    DateTime? upTo,
  }) async {
    await _ensureInitialized();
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
    await _writeDirtyMap(dirtyMap);
  }

  @override
  Future<void> clearSyncDirtyBefore(DateTime cutoff) async {
    await _ensureInitialized();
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
      await _writeDirtyMap(dirtyMap);
    }
  }

  @override
  Future<void> upsertDownload(LocalOfflineRecord record) async {
    throw UnsupportedError('Tải ngoại tuyến chỉ hỗ trợ trên Windows và Android.');
  }

  @override
  Future<List<LocalOfflineRecord>> listDownloads() async => const [];

  @override
  Future<LocalOfflineRecord?> getById(String id) async => null;

  @override
  Future<LocalOfflineRecord?> getByEpisodeId(String episodeId) async => null;

  @override
  Future<void> updateStatus({
    required String id,
    required OfflineDownloadStatus status,
    int? progressPercent,
  }) async {}

  @override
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
    await _writeListAsync('sync_tombstones', rows);
  }

  Future<void> _deleteTombstone({
    required String entityType,
    required String profileId,
    required String entityId,
  }) async {
    final rows = _readList('sync_tombstones');
    final before = rows.length;
    rows.removeWhere(
      (r) =>
          r['entity_type'] == entityType &&
          r['profile_id'] == profileId &&
          r['entity_id'] == entityId,
    );
    if (rows.length != before) {
      await _writeListAsync('sync_tombstones', rows);
    }
  }

  @override
  Future<List<SyncTombstone>> listSyncTombstones() async {
    await _ensureInitialized();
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

  @override
  Future<bool> isWatchHistoryPaused({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
    final map = _readMap('settings');
    final raw = map[_watchHistoryPausedKey(profileId)]?.toString();
    return raw == '1' || raw == 'true';
  }

  @override
  Future<void> setWatchHistoryPaused(
    bool paused, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
    final map = _readMap('settings');
    map[_watchHistoryPausedKey(profileId)] = paused ? '1' : '0';
    await _writeMapAsync('settings', map);
  }

  @override
  Future<void> clearAllWatchHistory({
    String profileId = ViewerProfile.defaultProfileId,
  }) =>
      clearAllWatchProgress(profileId: profileId);

  @override
  Future<List<UserCollection>> listCollections({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
    final rows = _readList('user_collections')
        .where((r) => r['profile_id'] == profileId)
        .toList();
    rows.sort(
      (a, b) => (b['updatedAt']?.toString() ?? b['updated_at']?.toString() ?? '')
          .compareTo(
        a['updatedAt']?.toString() ?? a['updated_at']?.toString() ?? '',
      ),
    );
    return rows.map(UserCollection.fromJson).toList(growable: false);
  }

  @override
  Future<UserCollection> upsertCollection(
    UserCollection collection, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
    final rows = _readList('user_collections');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['id'] == collection.id,
    );
    rows.add({
      'profile_id': profileId,
      ...collection.toJson(),
    });
    await _writeListAsync('user_collections', rows);
    await _deleteTombstone(
      entityType: _collectionTombstoneType,
      profileId: profileId,
      entityId: collection.id,
    );
    await _markDirty(
      _collectionTombstoneType,
      profileId,
      collection.id,
    );
    return collection;
  }

  @override
  Future<void> deleteCollection(
    String id, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
    final rows = _readList('user_collections');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['id'] == id,
    );
    await _writeListAsync('user_collections', rows);
    await _upsertTombstone(
      SyncTombstone(
        entityType: _collectionTombstoneType,
        profileId: profileId,
        entityId: id,
        deletedAt: DateTime.now().toUtc(),
      ),
    );
    await _removeDirtyEntities(
      entityType: _collectionTombstoneType,
      profileId: profileId,
      entityIds: [id],
    );
  }

  @override
  Future<void> mergeProfileCollections(
    String profileId,
    List<UserCollection> remoteItems, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  }) async {
    await _ensureInitialized();
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    for (final t in tombstones) {
      if (t.entityType == _collectionTombstoneType &&
          t.profileId == profileId &&
          t.entityId.isNotEmpty) {
        await _upsertTombstone(t);
      }
    }

    final deletedById = <String, DateTime>{};
    for (final row in _readList('sync_tombstones')) {
      if (row['entity_type'] != _collectionTombstoneType ||
          row['profile_id'] != profileId) {
        continue;
      }
      final eid = row['entity_id']?.toString() ?? '';
      if (eid.isEmpty) continue;
      deletedById[eid] =
          DateTime.tryParse(row['deleted_at']?.toString() ?? '')?.toUtc() ??
              epochZero;
    }

    final allRows = _readList('user_collections');
    final otherRows =
        allRows.where((r) => r['profile_id'] != profileId).toList();
    final localById = <String, UserCollection>{};
    for (final row in allRows) {
      if (row['profile_id'] != profileId) continue;
      final col = UserCollection.fromJson(row);
      if (col.id.isEmpty) continue;
      localById[col.id] = col;
    }

    for (final entry in localById.entries.toList()) {
      final deletedAt = deletedById[entry.key];
      if (deletedAt != null) {
        if (!entry.value.updatedAt.toUtc().isAfter(deletedAt)) {
          localById.remove(entry.key);
        } else {
          await _deleteTombstone(
            entityType: _collectionTombstoneType,
            profileId: profileId,
            entityId: entry.key,
          );
        }
      }
    }

    final dirtyIds = _dirtyTimestampsForProfile(
      _collectionTombstoneType,
      profileId,
    );
    final merged = <String, UserCollection>{};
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
      if (remote.id.isEmpty) continue;
      final remoteUpdated = remote.updatedAt.toUtc();
      final deletedAt = deletedById[remote.id];
      if (deletedAt != null && !remoteUpdated.isAfter(deletedAt)) {
        continue;
      }
      if (deletedAt != null && remoteUpdated.isAfter(deletedAt)) {
        await _deleteTombstone(
          entityType: _collectionTombstoneType,
          profileId: profileId,
          entityId: remote.id,
        );
      }
      final local = localById[remote.id];
      if (local == null) {
        merged[remote.id] = remote;
      } else if (local.updatedAt.toUtc().isAfter(remoteUpdated)) {
        merged[remote.id] = local;
      } else if (remoteUpdated.isAfter(local.updatedAt.toUtc())) {
        merged[remote.id] = remote;
      } else if (!local.updatedAt.toUtc().isBefore(syncStartedAt.toUtc())) {
        merged[remote.id] = local;
      } else {
        merged[remote.id] = remote;
      }
    }

    for (final col in merged.values) {
      otherRows.add({
        'profile_id': profileId,
        ...col.toJson(),
      });
    }
    await _writeListAsync('user_collections', otherRows);
  }

  @override
  Future<void> upsertWatchProgress(
    ContinueWatchingItem item, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
    if (await isWatchHistoryPaused(profileId: profileId)) {
      return;
    }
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
    await _writeListAsync('watch_progress', rows);
    await _deleteTombstone(
      entityType: SyncTombstone.typeWatchProgress,
      profileId: profileId,
      entityId: item.episodeId,
    );
    await _markDirty(SyncTombstone.typeWatchProgress, profileId, item.episodeId);
  }

  @override
  Future<List<ContinueWatchingItem>> listContinueWatching({
    int limit = 20,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
    final rows = _readList('watch_progress')
        .where((r) => r['profile_id'] == profileId && r['completed'] != true)
        .toList();
    rows.sort((a, b) =>
        (b['updated_at']?.toString() ?? '').compareTo(a['updated_at']?.toString() ?? ''));
    return rows.take(limit).map(_mapProgress).toList(growable: false);
  }

  @override
  Future<List<ContinueWatchingItem>> listWatchHistory({
    int limit = 60,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
    final rows = _readList('watch_progress')
        .where((r) => r['profile_id'] == profileId)
        .toList();
    rows.sort((a, b) =>
        (b['updated_at']?.toString() ?? '').compareTo(a['updated_at']?.toString() ?? ''));
    return rows.take(limit).map(_mapProgress).toList(growable: false);
  }

  @override
  Future<ContinueWatchingItem?> getWatchProgressByEpisode(
    String episodeId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
    for (final row in _readList('watch_progress')) {
      if (row['profile_id'] == profileId && row['episode_id'] == episodeId) {
        return _mapProgress(row);
      }
    }
    return null;
  }

  @override
  Future<ContinueWatchingItem?> getLatestWatchProgressByTitle(
    String titleSlug, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
    final rows = _readList('watch_progress')
        .where((r) => r['profile_id'] == profileId && r['title_slug'] == titleSlug)
        .toList();
    if (rows.isEmpty) return null;
    rows.sort((a, b) =>
        (b['updated_at']?.toString() ?? '').compareTo(a['updated_at']?.toString() ?? ''));
    return _mapProgress(rows.first);
  }

  @override
  Future<void> deleteWatchProgress(
    String episodeId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
    final rows = _readList('watch_progress');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['episode_id'] == episodeId,
    );
    await _writeListAsync('watch_progress', rows);
    await _upsertTombstone(
      SyncTombstone(
        entityType: SyncTombstone.typeWatchProgress,
        profileId: profileId,
        entityId: episodeId,
        deletedAt: DateTime.now().toUtc(),
      ),
    );
    await _removeDirtyEntities(
      entityType: SyncTombstone.typeWatchProgress,
      profileId: profileId,
      entityIds: [episodeId],
    );
  }

  @override
  Future<void> upsertWatchlist(
    TitleSummary title, {
    String profileId = ViewerProfile.defaultProfileId,
    DateTime? savedAt,
  }) async {
    await _ensureInitialized();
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
    await _writeListAsync('watchlist', rows);
    await _deleteTombstone(
      entityType: SyncTombstone.typeWatchlist,
      profileId: profileId,
      entityId: title.id,
    );
    await _markDirty(SyncTombstone.typeWatchlist, profileId, title.id);
  }

  @override
  Future<void> removeWatchlist(
    String titleId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
    final rows = _readList('watchlist');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['title_id'] == titleId,
    );
    await _writeListAsync('watchlist', rows);
    await _upsertTombstone(
      SyncTombstone(
        entityType: SyncTombstone.typeWatchlist,
        profileId: profileId,
        entityId: titleId,
        deletedAt: DateTime.now().toUtc(),
      ),
    );
    await _removeDirtyEntities(
      entityType: SyncTombstone.typeWatchlist,
      profileId: profileId,
      entityIds: [titleId],
    );
  }

  @override
  Future<List<TimestampedWatchlistItem>> listWatchlistWithTimestamps({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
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

  @override
  Future<List<TitleSummary>> listWatchlist({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final items = await listWatchlistWithTimestamps(profileId: profileId);
    return items.map((e) => e.title).toList(growable: false);
  }

  @override
  Future<bool> isInWatchlist(
    String titleId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
    return _readList('watchlist').any(
      (r) => r['profile_id'] == profileId && r['title_id'] == titleId,
    );
  }

  @override
  Future<void> addSearchQuery(
    String query, {
    String profileId = ViewerProfile.defaultProfileId,
    DateTime? searchedAt,
  }) async {
    await _ensureInitialized();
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
    await _writeListAsync('search_history', rows);
    await _deleteTombstone(
      entityType: SyncTombstone.typeSearchHistory,
      profileId: profileId,
      entityId: normalized,
    );
    await _markDirty(SyncTombstone.typeSearchHistory, profileId, normalized);
  }

  @override
  Future<List<TimestampedSearchHistoryItem>> listSearchHistoryWithTimestamps({
    int limit = 12,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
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

  @override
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

  @override
  Future<void> deleteSearchQuery(
    String query, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
    final normalized = query.trim();
    if (normalized.isEmpty) return;
    final rows = _readList('search_history');
    rows.removeWhere(
      (r) => r['profile_id'] == profileId && r['query'] == normalized,
    );
    await _writeListAsync('search_history', rows);
    await _upsertTombstone(
      SyncTombstone(
        entityType: SyncTombstone.typeSearchHistory,
        profileId: profileId,
        entityId: normalized,
        deletedAt: DateTime.now().toUtc(),
      ),
    );
    await _removeDirtyEntities(
      entityType: SyncTombstone.typeSearchHistory,
      profileId: profileId,
      entityIds: [normalized],
    );
  }

  @override
  Future<void> clearSearchHistory({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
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
    await _writeListAsync('search_history', rows);
    await _removeDirtyEntities(
      entityType: SyncTombstone.typeSearchHistory,
      profileId: profileId,
    );
  }

  @override
  Future<void> clearAllWatchProgress({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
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
    await _writeListAsync('watch_progress', rows);
    final shortRows = _readList('shorts_watch_history')
      ..removeWhere((r) => _rowProfileId(r) == _normalizeProfileId(profileId));
    await _writeListAsync('shorts_watch_history', shortRows);
    await _removeDirtyEntities(
      entityType: SyncTombstone.typeWatchProgress,
      profileId: profileId,
    );
  }

  @override
  Future<void> clearUserSyncData() async {
    await _ensureInitialized();
    await _writeListAsync('watch_progress', const []);
    await _writeListAsync('watchlist', const []);
    await _writeListAsync('search_history', const []);
    await _writeListAsync('user_collections', const []);
    await _writeListAsync('timestamp_moments', const []);
    await _writeListAsync('shorts_watch_history', const []);
    await _writeListAsync('viewer_profiles', const []);
    await _writeListAsync('sync_tombstones', const []);
    final settings = _readMap('settings');
    settings.remove('app_settings_v1');
    settings.remove('active_viewer_profile_id_v1');
    settings.remove('settings_updated_at_v1');
    settings.remove('cloud_sync_last_synced_at_v1');
    settings.remove(_syncDirtyEntitiesKey);
    settings.removeWhere((key, _) => key.startsWith('watch_history_paused_'));
    await _writeMapAsync('settings', settings);
  }

  @override
  Future<void> replaceViewerProfiles(List<ViewerProfile> profiles) async {
    await _ensureInitialized();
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
    await _writeListAsync(
      'viewer_profiles',
      nextProfiles
          .map((p) => Map<String, dynamic>.from(p.toDbMap()))
          .toList(growable: false),
    );
  }

  @override
  Future<void> mergeViewerProfiles(
    List<ViewerProfile> remoteProfiles, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  }) async {
    await _ensureInitialized();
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
          await _writeListAsync(
            'watch_progress',
            _readList('watch_progress')
              ..removeWhere((r) => r['profile_id'] == entry.key),
          );
          await _writeListAsync(
            'watchlist',
            _readList('watchlist')
              ..removeWhere((r) => r['profile_id'] == entry.key),
          );
          await _writeListAsync(
            'search_history',
            _readList('search_history')
              ..removeWhere((r) => r['profile_id'] == entry.key),
          );
          await _writeListAsync(
            'user_collections',
            _readList('user_collections')
              ..removeWhere((r) => r['profile_id'] == entry.key),
          );
        } else {
          await _deleteTombstone(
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
        await _deleteTombstone(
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

    await _writeListAsync(
      'viewer_profiles',
      merged.values
          .map((p) => Map<String, dynamic>.from(p.toDbMap()))
          .toList(growable: false),
    );
  }

  @override
  Future<void> replaceProfileContinueWatching(
    String profileId,
    List<ContinueWatchingItem> items,
  ) async {
    await _ensureInitialized();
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
    await _writeListAsync('watch_progress', rows);
  }

  @override
  Future<void> mergeProfileContinueWatching(
    String profileId,
    List<ContinueWatchingItem> remoteItems, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  }) async {
    await _ensureInitialized();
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
          await _deleteTombstone(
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
        await _deleteTombstone(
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
    await _writeListAsync('watch_progress', otherRows);
  }

  @override
  Future<void> replaceProfileWatchlist(
    String profileId,
    List<TitleSummary> items,
  ) async {
    await _ensureInitialized();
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
    await _writeListAsync('watchlist', rows);
  }

  @override
  Future<void> mergeProfileWatchlist(
    String profileId,
    List<TimestampedWatchlistItem> remoteItems, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  }) async {
    await _ensureInitialized();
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
          await _deleteTombstone(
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
        await _deleteTombstone(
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
    await _writeListAsync('watchlist', otherRows);
  }

  @override
  Future<void> replaceProfileSearchHistory(
    String profileId,
    List<String> queries,
  ) async {
    await _ensureInitialized();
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
    await _writeListAsync('search_history', rows);
  }

  @override
  Future<void> mergeProfileSearchHistory(
    String profileId,
    List<TimestampedSearchHistoryItem> remoteItems, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  }) async {
    await _ensureInitialized();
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
          await _deleteTombstone(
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
        await _deleteTombstone(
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
    await _writeListAsync('search_history', otherRows);
  }

  @override
  Future<List<ViewerProfile>> listViewerProfiles() async {
    await _ensureInitialized();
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
      await _writeListAsync(
        'viewer_profiles',
        [Map<String, dynamic>.from(profile.toDbMap())],
      );
      return [profile];
    }
    return raw.map(ViewerProfile.fromDbMap).toList(growable: false);
  }

  @override
  Future<void> upsertViewerProfile(ViewerProfile profile) async {
    await _ensureInitialized();
    final rows = _readList('viewer_profiles');
    rows.removeWhere((r) => r['id'] == profile.id);
    rows.add(Map<String, dynamic>.from(profile.toDbMap()));
    await _writeListAsync('viewer_profiles', rows);
    await _deleteTombstone(
      entityType: SyncTombstone.typeViewerProfile,
      profileId: ViewerProfile.defaultProfileId,
      entityId: profile.id,
    );
  }

  @override
  Future<void> deleteViewerProfile(String profileId) async {
    await _ensureInitialized();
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
    await _writeListAsync('viewer_profiles', profiles);

    final progress = _readList('watch_progress')
      ..removeWhere((r) => r['profile_id'] == profileId);
    await _writeListAsync('watch_progress', progress);

    final watchlist = _readList('watchlist')
      ..removeWhere((r) => r['profile_id'] == profileId);
    await _writeListAsync('watchlist', watchlist);

    final history = _readList('search_history')
      ..removeWhere((r) => r['profile_id'] == profileId);
    await _writeListAsync('search_history', history);

    final collections = _readList('user_collections')
      ..removeWhere((r) => r['profile_id'] == profileId);
    await _writeListAsync('user_collections', collections);

    final moments = _readList('timestamp_moments')
      ..removeWhere((r) => _rowProfileId(r) == _normalizeProfileId(profileId));
    await _writeListAsync('timestamp_moments', moments);

    final shorts = _readList('shorts_watch_history')
      ..removeWhere((r) => _rowProfileId(r) == _normalizeProfileId(profileId));
    await _writeListAsync('shorts_watch_history', shorts);

    final settings = _readMap('settings');
    if (settings.remove(_watchHistoryPausedKey(profileId)) != null) {
      await _writeMapAsync('settings', settings);
    }

    await _removeDirtyEntities(
      entityType: SyncTombstone.typeWatchProgress,
      profileId: profileId,
    );
    await _removeDirtyEntities(
      entityType: _collectionTombstoneType,
      profileId: profileId,
    );
    await _removeDirtyEntities(
      entityType: SyncTombstone.typeWatchlist,
      profileId: profileId,
    );
    await _removeDirtyEntities(
      entityType: SyncTombstone.typeSearchHistory,
      profileId: profileId,
    );
  }

  @override
  Future<String?> getSetting(String key) async {
    await _ensureInitialized();
    if (key.startsWith('cached_')) {
      final direct = _getRaw('setting_$key');
      if (direct != null) {
        return direct;
      }
    }
    final map = _readMap('settings');
    return map[key]?.toString();
  }

  @override
  Future<void> setSetting(String key, String value) async {
    await _ensureInitialized();
    if (key.startsWith('cached_')) {
      await _setRawAsync('setting_$key', value);
      return;
    }
    final map = _readMap('settings');
    map[key] = value;
    await _writeMapAsync('settings', map);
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

  @override
  Future<Map<String, dynamic>> exportBackupPayload() async {
    await _ensureInitialized();
    final settingsRaw = await getSetting('app_settings_v1');
    var settingsMap = <String, dynamic>{};
    if (settingsRaw != null && settingsRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(settingsRaw);
        if (decoded is Map<String, dynamic>) {
          settingsMap = decoded;
        } else if (decoded is Map) {
          settingsMap = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }

    final watchlistRows = _readList('watchlist');
    watchlistRows.sort(
      (a, b) => (b['saved_at']?.toString() ?? '')
          .compareTo(a['saved_at']?.toString() ?? ''),
    );
    final watchlist = <Map<String, dynamic>>[];
    for (final row in watchlistRows) {
      final rawPayload = row['payload_json'];
      Map<String, dynamic>? payloadMap;
      if (rawPayload is Map<String, dynamic>) {
        payloadMap = Map<String, dynamic>.from(rawPayload);
      } else if (rawPayload is Map) {
        payloadMap = Map<String, dynamic>.from(rawPayload);
      }
      if (payloadMap == null) continue;
      payloadMap['savedAt'] = row['saved_at']?.toString();
      payloadMap['profileId'] =
          row['profile_id']?.toString() ?? ViewerProfile.defaultProfileId;
      watchlist.add(payloadMap);
    }

    final collectionRows = _readList('user_collections');
    collectionRows.sort(
      (a, b) => (b['updatedAt']?.toString() ?? b['updated_at']?.toString() ?? '')
          .compareTo(
        a['updatedAt']?.toString() ?? a['updated_at']?.toString() ?? '',
      ),
    );
    final collections = collectionRows.map((row) {
      final col = UserCollection.fromJson(row);
      return <String, dynamic>{
        ...col.toJson(),
        'profileId':
            row['profile_id']?.toString() ?? ViewerProfile.defaultProfileId,
      };
    }).where((c) => (c['id']?.toString() ?? '').isNotEmpty).toList(growable: false);

    final progressRows = _readList('watch_progress');
    progressRows.sort(
      (a, b) => (b['updated_at']?.toString() ?? '')
          .compareTo(a['updated_at']?.toString() ?? ''),
    );
    final watchHistory = progressRows.map((row) {
      final item = _mapProgress(row);
      return <String, dynamic>{
        ...item.toJson(),
        'profileId':
            row['profile_id']?.toString() ?? ViewerProfile.defaultProfileId,
      };
    }).toList(growable: false);

    final momentRows = _readList('timestamp_moments');
    momentRows.sort(
      (a, b) => (b['created_at']?.toString() ?? b['createdAt']?.toString() ?? '')
          .compareTo(
        a['created_at']?.toString() ?? a['createdAt']?.toString() ?? '',
      ),
    );
    final timestampMoments = momentRows.map((row) {
      final moment = TimestampMoment.fromMap(row);
      final map = moment.toJson()..remove('thumbnailPath');
      map['profileId'] = _rowProfileId(row);
      return map;
    }).toList(growable: false);

    final shortRows = _readList('shorts_watch_history');
    shortRows.sort(
      (a, b) => (b['watched_at']?.toString() ?? b['watchedAt']?.toString() ?? '')
          .compareTo(
        a['watched_at']?.toString() ?? a['watchedAt']?.toString() ?? '',
      ),
    );
    final shortsWatchHistory = shortRows.map((row) {
      final entry = ShortWatchHistoryEntry.fromMap(row);
      return <String, dynamic>{
        ...entry.toJson(),
        'profileId': _rowProfileId(row),
      };
    }).toList(growable: false);

    return <String, dynamic>{
      'version': 2,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'settings': settingsMap,
      'watchlist': watchlist,
      'collections': collections,
      'watchHistory': watchHistory,
      'timestampMoments': timestampMoments,
      'shortsWatchHistory': shortsWatchHistory,
    };
  }

  @override
  Future<int> importBackupPayload(Map<String, dynamic> payload) async {
    final rawVersion = payload['version'];
    final version = rawVersion is int
        ? rawVersion
        : (rawVersion is num && rawVersion == rawVersion.toInt()
            ? rawVersion.toInt()
            : null);
    if (version != 1 && version != 2) {
      throw const FormatException(
        'Phiên bản bản sao lưu không hợp lệ hoặc không được hỗ trợ.',
      );
    }

    final rawSettings = payload['settings'];
    if (rawSettings != null && rawSettings is! Map) {
      throw const FormatException(
        'Dữ liệu cài đặt trong bản sao lưu không hợp lệ.',
      );
    }
    final rawWatchlist = payload['watchlist'];
    if (rawWatchlist != null && rawWatchlist is! List) {
      throw const FormatException('Dữ liệu danh sách xem sau không hợp lệ.');
    }
    final rawCollections = payload['collections'];
    if (rawCollections != null && rawCollections is! List) {
      throw const FormatException('Dữ liệu bộ sưu tập không hợp lệ.');
    }
    final rawWatchHistory = payload['watchHistory'];
    if (rawWatchHistory != null && rawWatchHistory is! List) {
      throw const FormatException('Dữ liệu lịch sử xem không hợp lệ.');
    }
    final rawTimestampMoments = payload['timestampMoments'];
    if (rawTimestampMoments != null && rawTimestampMoments is! List) {
      throw const FormatException('Dữ liệu khoảnh khắc đã lưu không hợp lệ.');
    }
    final rawShortsWatchHistory = payload['shortsWatchHistory'];
    if (rawShortsWatchHistory != null && rawShortsWatchHistory is! List) {
      throw const FormatException('Dữ liệu lịch sử Shorts không hợp lệ.');
    }

    await _ensureInitialized();
    var importedCount = 0;
    final nowUtc = DateTime.now().toUtc();

    if (rawSettings is Map && rawSettings.isNotEmpty) {
      final incomingSettings = Map<String, dynamic>.from(rawSettings);
      final settingsStore = _readMap('settings');
      final mergedSettings = <String, dynamic>{};
      final rawExisting = settingsStore['app_settings_v1']?.toString();
      if (rawExisting != null && rawExisting.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawExisting);
          if (decoded is Map) {
            mergedSettings.addAll(Map<String, dynamic>.from(decoded));
          }
        } catch (_) {}
      }
      mergedSettings.addAll(incomingSettings);
      final sanitizedSettings = AppSettings.fromJson(mergedSettings).toJson();
      settingsStore['app_settings_v1'] = jsonEncode(sanitizedSettings);
      settingsStore['settings_updated_at_v1'] = nowUtc.toIso8601String();
      await _writeMapAsync('settings', settingsStore);
      importedCount += 1;
    }

    if (rawWatchlist is List && rawWatchlist.isNotEmpty) {
      final rows = _readList('watchlist');
      var changed = false;
      for (final entry in rawWatchlist) {
        if (entry is! Map) continue;
        final map = Map<String, dynamic>.from(entry);
        final profileRaw =
            (map['profileId'] ?? map['profile_id'])?.toString().trim();
        final profileId = (profileRaw != null && profileRaw.isNotEmpty)
            ? profileRaw
            : ViewerProfile.defaultProfileId;
        final rawTitle = map['title'] is Map
            ? Map<String, dynamic>.from(map['title'] as Map)
            : map;
        TitleSummary title;
        try {
          title = TitleSummary.fromJson(rawTitle);
        } catch (_) {
          continue;
        }
        if (title.id.trim().isEmpty ||
            title.slug.trim().isEmpty ||
            title.title.trim().isEmpty) {
          continue;
        }
        final savedAt = DateTime.tryParse(
              (map['savedAt'] ?? map['saved_at'])?.toString() ?? '',
            )?.toUtc() ??
            nowUtc;
        final idx = rows.indexWhere(
          (r) => r['profile_id'] == profileId && r['title_id'] == title.id,
        );
        if (idx >= 0) {
          final existingSaved = DateTime.tryParse(
            rows[idx]['saved_at']?.toString() ?? '',
          )?.toUtc();
          if (existingSaved != null && existingSaved.isAfter(savedAt)) {
            continue;
          }
          rows.removeAt(idx);
        }
        rows.insert(0, {
          'profile_id': profileId,
          'title_id': title.id,
          'slug': title.slug,
          'payload_json': title.toJson(),
          'saved_at': savedAt.toIso8601String(),
        });
        changed = true;
        await _deleteTombstone(
          entityType: SyncTombstone.typeWatchlist,
          profileId: profileId,
          entityId: title.id,
        );
        await _markDirty(SyncTombstone.typeWatchlist, profileId, title.id);
        importedCount += 1;
      }
      if (changed) {
        await _writeListAsync('watchlist', rows);
      }
    }

    if (rawCollections is List && rawCollections.isNotEmpty) {
      final rows = _readList('user_collections');
      var changed = false;
      for (final entry in rawCollections) {
        if (entry is! Map) continue;
        final map = Map<String, dynamic>.from(entry);
        final profileRaw =
            (map['profileId'] ?? map['profile_id'])?.toString().trim();
        final profileId = (profileRaw != null && profileRaw.isNotEmpty)
            ? profileRaw
            : ViewerProfile.defaultProfileId;
        final incoming = UserCollection.fromJson(map);
        if (incoming.id.trim().isEmpty || incoming.name.trim().isEmpty) {
          continue;
        }
        var mergedCol = incoming;
        final idx = rows.indexWhere(
          (r) => r['profile_id'] == profileId && r['id'] == incoming.id,
        );
        if (idx >= 0) {
          final existing = UserCollection.fromJson(rows[idx]);
          final unionSlugs = <String>[...existing.titleSlugs];
          for (final s in incoming.titleSlugs) {
            if (!unionSlugs.contains(s)) {
              unionSlugs.add(s);
            }
          }
          if (existing.updatedAt.toUtc().isAfter(incoming.updatedAt.toUtc())) {
            mergedCol = existing.copyWith(titleSlugs: unionSlugs);
          } else {
            mergedCol = incoming.copyWith(titleSlugs: unionSlugs);
          }
          rows.removeAt(idx);
        }
        rows.add({
          'profile_id': profileId,
          ...mergedCol.toJson(),
        });
        changed = true;
        await _deleteTombstone(
          entityType: _collectionTombstoneType,
          profileId: profileId,
          entityId: mergedCol.id,
        );
        await _markDirty(_collectionTombstoneType, profileId, mergedCol.id);
        importedCount += 1;
      }
      if (changed) {
        await _writeListAsync('user_collections', rows);
      }
    }

    if (rawWatchHistory is List && rawWatchHistory.isNotEmpty) {
      final rows = _readList('watch_progress');
      var changed = false;
      for (final entry in rawWatchHistory) {
        if (entry is! Map) continue;
        final map = Map<String, dynamic>.from(entry);
        if (map['completed'] is num) {
          map['completed'] = (map['completed'] as num) != 0;
        }
        final profileRaw =
            (map['profileId'] ?? map['profile_id'])?.toString().trim();
        final profileId = (profileRaw != null && profileRaw.isNotEmpty)
            ? profileRaw
            : ViewerProfile.defaultProfileId;
        ContinueWatchingItem incoming;
        try {
          incoming = ContinueWatchingItem.fromJson(map);
        } catch (_) {
          continue;
        }
        if (incoming.episodeId.trim().isEmpty ||
            incoming.titleSlug.trim().isEmpty) {
          continue;
        }
        var mergedItem = incoming;
        final idx = rows.indexWhere(
          (r) =>
              r['profile_id'] == profileId &&
              r['episode_id'] == incoming.episodeId,
        );
        if (idx >= 0) {
          final existing = _mapProgress(rows[idx]);
          final preferExisting = existing.updatedAt
                  .toUtc()
                  .isAfter(incoming.updatedAt.toUtc()) ||
              (!incoming.updatedAt
                      .toUtc()
                      .isAfter(existing.updatedAt.toUtc()) &&
                  existing.positionSeconds > incoming.positionSeconds);
          final winner = preferExisting ? existing : incoming;
          final other = preferExisting ? incoming : existing;
          final bestDuration = winner.durationSeconds >= other.durationSeconds
              ? winner.durationSeconds
              : other.durationSeconds;
          mergedItem = winner.copyWith(
            title: winner.title.trim().isNotEmpty ? winner.title : other.title,
            episodeTitle: winner.episodeTitle.trim().isNotEmpty
                ? winner.episodeTitle
                : other.episodeTitle,
            posterUrl: winner.posterUrl ?? other.posterUrl,
            backdropUrl: winner.backdropUrl ?? other.backdropUrl,
            posterAspect: winner.posterAspect ?? other.posterAspect,
            durationSeconds: bestDuration,
          );
          rows.removeAt(idx);
        }
        rows.add({
          'profile_id': profileId,
          'episode_id': mergedItem.episodeId,
          'title_id': mergedItem.titleId,
          'title_slug': mergedItem.titleSlug,
          'episode_slug': mergedItem.episodeSlug,
          'title_name': mergedItem.title,
          'episode_title': mergedItem.episodeTitle,
          'poster_url': mergedItem.posterUrl,
          'backdrop_url': mergedItem.backdropUrl,
          'poster_aspect': mergedItem.posterAspect,
          'position_seconds': mergedItem.positionSeconds,
          'duration_seconds': mergedItem.durationSeconds,
          'completed': mergedItem.completed,
          'updated_at': mergedItem.updatedAt.toUtc().toIso8601String(),
        });
        changed = true;
        await _deleteTombstone(
          entityType: SyncTombstone.typeWatchProgress,
          profileId: profileId,
          entityId: mergedItem.episodeId,
        );
        await _markDirty(
          SyncTombstone.typeWatchProgress,
          profileId,
          mergedItem.episodeId,
        );
        importedCount += 1;
      }
      if (changed) {
        await _writeListAsync('watch_progress', rows);
      }
    }

    if (rawTimestampMoments is List && rawTimestampMoments.isNotEmpty) {
      final rows = _readList('timestamp_moments');
      var changed = false;
      for (final entry in rawTimestampMoments) {
        if (entry is! Map) continue;
        final map = Map<String, dynamic>.from(entry);
        map.remove('thumbnailPath');
        map.remove('thumbnail_path');
        final profileId = _normalizeProfileId(
          (map['profileId'] ?? map['profile_id'])?.toString(),
        );
        final incoming = TimestampMoment.fromJson(map);
        if (incoming.id.isEmpty || incoming.episodeId.isEmpty) continue;
        final idx = rows.indexWhere(
          (r) => (r['id']?.toString() ?? '') == incoming.id,
        );
        if (idx >= 0) {
          final existingCreated = DateTime.tryParse(
            (rows[idx]['created_at'] ?? rows[idx]['createdAt'])?.toString() ??
                '',
          )?.toUtc();
          if (existingCreated != null &&
              existingCreated.isAfter(incoming.createdAt.toUtc())) {
            continue;
          }
          rows.removeAt(idx);
        }
        rows.add({
          ...incoming.toMap(),
          'profile_id': profileId,
          'thumbnail_path': null,
        });
        changed = true;
        importedCount += 1;
      }
      if (changed) {
        await _writeListAsync('timestamp_moments', rows);
      }
    }

    if (rawShortsWatchHistory is List && rawShortsWatchHistory.isNotEmpty) {
      var rows = _readList('shorts_watch_history');
      final affectedProfiles = <String>{};
      var changed = false;
      for (final entry in rawShortsWatchHistory) {
        if (entry is! Map) continue;
        final map = Map<String, dynamic>.from(entry);
        final profileId = _normalizeProfileId(
          (map['profileId'] ?? map['profile_id'])?.toString(),
        );
        final incoming = ShortWatchHistoryEntry.fromJson(map);
        if (incoming.shortId.isEmpty) continue;
        final idx = rows.indexWhere(
          (r) =>
              _rowProfileId(r) == profileId &&
              (r['short_id']?.toString() ?? r['shortId']?.toString() ?? '') ==
                  incoming.shortId,
        );
        if (idx >= 0) {
          final existingWatched = DateTime.tryParse(
            (rows[idx]['watched_at'] ?? rows[idx]['watchedAt'])?.toString() ??
                '',
          )?.toUtc();
          if (existingWatched != null &&
              existingWatched.isAfter(incoming.watchedAt.toUtc())) {
            continue;
          }
          rows.removeAt(idx);
        }
        rows.add({
          ...incoming.toMap(),
          'profile_id': profileId,
        });
        affectedProfiles.add(profileId);
        changed = true;
        importedCount += 1;
      }
      if (changed) {
        for (final profileId in affectedProfiles) {
          rows = _capShortWatchHistoryForProfile(rows, profileId);
        }
        await _writeListAsync('shorts_watch_history', rows);
      }
    }

    return importedCount;
  }

  String _normalizeProfileId(String? profileId) {
    final trimmed = profileId?.trim();
    return (trimmed != null && trimmed.isNotEmpty)
        ? trimmed
        : ViewerProfile.defaultProfileId;
  }

  String _rowProfileId(Map<String, dynamic> row) {
    return _normalizeProfileId(
      (row['profile_id'] ?? row['profileId'])?.toString(),
    );
  }

  List<Map<String, dynamic>> _capShortWatchHistoryForProfile(
    List<Map<String, dynamic>> rows,
    String profileId,
  ) {
    final profileRows = <Map<String, dynamic>>[];
    final otherRows = <Map<String, dynamic>>[];
    for (final row in rows) {
      if (_rowProfileId(row) == profileId) {
        profileRows.add(row);
      } else {
        otherRows.add(row);
      }
    }
    if (profileRows.length <= LocalOfflineStore.maxShortWatchHistoryPerProfile) {
      return rows;
    }
    profileRows.sort((a, b) {
      final wa = (a['watched_at'] ?? a['watchedAt'])?.toString() ?? '';
      final wb = (b['watched_at'] ?? b['watchedAt'])?.toString() ?? '';
      final cmp = wb.compareTo(wa);
      if (cmp != 0) return cmp;
      final sa = (a['short_id'] ?? a['shortId'])?.toString() ?? '';
      final sb = (b['short_id'] ?? b['shortId'])?.toString() ?? '';
      return sb.compareTo(sa);
    });
    return <Map<String, dynamic>>[
      ...otherRows,
      ...profileRows.take(LocalOfflineStore.maxShortWatchHistoryPerProfile),
    ];
  }

  @override
  Future<List<TimestampMoment>> listTimestampMoments({
    String? episodeId,
    String? titleSlug,
    int limit = 100,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    if (limit <= 0) return const [];
    await _ensureInitialized();
    final resolvedProfileId = _normalizeProfileId(profileId);
    final cleanEpisodeId = episodeId?.trim();
    final cleanTitleSlug = titleSlug?.trim();
    final items = _readList('timestamp_moments')
        .where((r) => _rowProfileId(r) == resolvedProfileId)
        .map(TimestampMoment.fromMap)
        .where((m) {
      if (cleanEpisodeId != null &&
          cleanEpisodeId.isNotEmpty &&
          m.episodeId != cleanEpisodeId) {
        return false;
      }
      if (cleanTitleSlug != null &&
          cleanTitleSlug.isNotEmpty &&
          m.titleSlug != cleanTitleSlug) {
        return false;
      }
      return true;
    }).toList();
    if (cleanEpisodeId != null && cleanEpisodeId.isNotEmpty) {
      items.sort((a, b) {
        final posCmp = a.positionSeconds.compareTo(b.positionSeconds);
        if (posCmp != 0) return posCmp;
        return b.createdAt.compareTo(a.createdAt);
      });
    } else {
      items.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    }
    return items.take(limit).toList(growable: false);
  }

  @override
  Future<void> upsertTimestampMoment(
    TimestampMoment moment, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    if (moment.id.trim().isEmpty || moment.episodeId.trim().isEmpty) return;
    await _ensureInitialized();
    final resolvedProfileId = _normalizeProfileId(profileId);
    final rows = _readList('timestamp_moments');
    rows.removeWhere((r) => (r['id']?.toString() ?? '') == moment.id);
    rows.add({
      ...moment.toMap(),
      'profile_id': resolvedProfileId,
    });
    await _writeListAsync('timestamp_moments', rows);
  }

  @override
  Future<void> deleteTimestampMoment(
    String id, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final cleanId = id.trim();
    if (cleanId.isEmpty) return;
    await _ensureInitialized();
    final resolvedProfileId = _normalizeProfileId(profileId);
    final rows = _readList('timestamp_moments');
    rows.removeWhere(
      (r) =>
          (r['id']?.toString() ?? '') == cleanId &&
          _rowProfileId(r) == resolvedProfileId,
    );
    await _writeListAsync('timestamp_moments', rows);
  }

  @override
  Future<String?> getTimestampMomentThumbnailPath(
    String id, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final cleanId = id.trim();
    if (cleanId.isEmpty) return null;
    await _ensureInitialized();
    final resolvedProfileId = _normalizeProfileId(profileId);
    for (final row in _readList('timestamp_moments')) {
      if ((row['id']?.toString() ?? '') == cleanId &&
          _rowProfileId(row) == resolvedProfileId) {
        final raw =
            (row['thumbnail_path'] ?? row['thumbnailPath'])?.toString().trim();
        return (raw != null && raw.isNotEmpty) ? raw : null;
      }
    }
    return null;
  }

  @override
  Future<List<String>> listMomentThumbnailPaths({
    String? profileId,
  }) async {
    await _ensureInitialized();
    final cleanProfile = profileId?.trim();
    final paths = <String>{};
    for (final row in _readList('timestamp_moments')) {
      if (cleanProfile != null &&
          cleanProfile.isNotEmpty &&
          _rowProfileId(row) != cleanProfile) {
        continue;
      }
      final raw =
          (row['thumbnail_path'] ?? row['thumbnailPath'])?.toString().trim();
      if (raw != null && raw.isNotEmpty) {
        paths.add(raw);
      }
    }
    return paths.toList(growable: false);
  }

  @override
  Future<void> deleteMomentThumbnailFiles(Iterable<String> paths) async {}

  @override
  Future<List<ShortWatchHistoryEntry>> listShortWatchHistory({
    int limit = 60,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    if (limit <= 0) return const [];
    await _ensureInitialized();
    final resolvedProfileId = _normalizeProfileId(profileId);
    final items = _readList('shorts_watch_history')
        .where((r) => _rowProfileId(r) == resolvedProfileId)
        .map(ShortWatchHistoryEntry.fromMap)
        .toList();
    items.sort((a, b) => b.watchedAt.compareTo(a.watchedAt));
    return items.take(limit).toList(growable: false);
  }

  @override
  Future<void> upsertShortWatchHistory(
    ShortWatchHistoryEntry entry, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    if (entry.shortId.trim().isEmpty) return;
    await _ensureInitialized();
    final resolvedProfileId = _normalizeProfileId(profileId);
    final rows = _readList('shorts_watch_history');
    rows.removeWhere(
      (r) =>
          _rowProfileId(r) == resolvedProfileId &&
          (r['short_id']?.toString() ?? r['shortId']?.toString() ?? '') ==
              entry.shortId,
    );
    rows.add({
      ...entry.toMap(),
      'profile_id': resolvedProfileId,
    });
    final capped = _capShortWatchHistoryForProfile(rows, resolvedProfileId);
    await _writeListAsync('shorts_watch_history', capped);
  }

  @override
  Future<void> clearShortWatchHistory({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    await _ensureInitialized();
    final resolvedProfileId = _normalizeProfileId(profileId);
    final rows = _readList('shorts_watch_history')
      ..removeWhere((r) => _rowProfileId(r) == resolvedProfileId);
    await _writeListAsync('shorts_watch_history', rows);
  }

  @override
  Future<void> close() async {
    _closed = true;
    _initGeneration += 1;
    final pending = _initFuture;
    _initFuture = null;
    _initialized = false;
    final existing = _idb;
    _idb = null;
    if (existing != null) {
      try {
        existing.close();
      } catch (_) {}
    }
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
    }
    final lateDb = _idb;
    _idb = null;
    if (lateDb != null) {
      try {
        lateDb.close();
      } catch (_) {}
    }
  }
}
