import 'dart:convert';
import 'dart:io' show File;

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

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
    DatabaseFactory? databaseFactoryOverride,
    this._databasePathOverride,
  }) : _databaseFactory = databaseFactoryOverride;

  static const _tableName = 'offline_downloads';
  static const _watchProgressTable = 'local_watch_progress';
  static const _watchlistTable = 'local_watchlist';
  static const _searchHistoryTable = 'local_search_history';
  static const _settingsTable = 'app_settings';
  static const _profilesTable = 'viewer_profiles';
  static const _collectionsTable = 'user_collections';
  static const _timestampMomentsTable = 'timestamp_moments';
  static const _shortsWatchHistoryTable = 'shorts_watch_history';
  static const _dbFileName = 'movie_offline_vault.db';

  final DatabaseFactory? _databaseFactory;
  final String? _databasePathOverride;
  Database? _database;
  Future<Database>? _openFuture;
  int _openGeneration = 0;
  bool _closed = false;

  bool get _isInMemory => _databasePathOverride == inMemoryDatabasePath;

  Future<Database> _getDb() {
    if (_closed) {
      return Future<Database>.error(
        StateError('LocalOfflineDb has already been closed'),
      );
    }
    final existing = _database;
    if (existing != null && existing.isOpen) {
      return Future<Database>.value(existing);
    }
    final inFlight = _openFuture;
    if (inFlight != null) {
      return inFlight;
    }
    final generation = _openGeneration;
    late final Future<Database> future;
    future = _openDatabaseInternal().then((db) async {
      if (_closed || generation != _openGeneration) {
        if (!_isInMemory) {
          try {
            await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE);');
          } catch (_) {}
        }
        try {
          await db.close();
        } catch (_) {}
        return db;
      }
      _database = db;
      return db;
    }).whenComplete(() {
      if (identical(_openFuture, future)) {
        _openFuture = null;
      }
    });
    _openFuture = future;
    return future;
  }

  Future<Database> _openDatabaseInternal() async {
    final dbPath = _databasePathOverride ?? await _resolveDefaultDbPath();
    final factory = _databaseFactory ?? databaseFactory;
    final isInMemory = dbPath == inMemoryDatabasePath;

    return factory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 11,
        singleInstance: !isInMemory,
        onConfigure: isInMemory
            ? null
            : (db) async {
                await db.rawQuery('PRAGMA journal_mode = WAL;');
                await db.rawQuery('PRAGMA busy_timeout = 5000;');
              },
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE $_tableName (
              id TEXT PRIMARY KEY,
              episode_id TEXT NOT NULL,
              title_slug TEXT NOT NULL,
              title_name TEXT NOT NULL,
              episode_title TEXT NOT NULL,
              poster_url TEXT,
              local_manifest_path TEXT NOT NULL,
              drm_mode TEXT NOT NULL,
              license_expires_at TEXT NOT NULL,
              status TEXT NOT NULL,
              progress_percent INTEGER NOT NULL DEFAULT 0,
              stream_type TEXT NOT NULL DEFAULT 'hls',
              drm_license_url TEXT,
              drm_token TEXT,
              offline_key_set_id TEXT,
              local_subtitle_path TEXT,
              subtitle_language TEXT,
              subtitle_label TEXT,
              created_at TEXT NOT NULL
            )
          ''');
          await db.execute(
            'CREATE INDEX idx_offline_episode_id ON $_tableName(episode_id)',
          );
          await _createV5UserTables(db);
          await _createV3Tables(db);
          await _createV5ProfilesTable(db);
          await _createV6TombstonesTable(db);
          await _createV7CollectionsTable(db);
          await _createV11MomentsAndShortsTables(db);
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) {
            await _createV2Tables(db);
          }
          if (oldVersion < 3) {
            await _createV3Tables(db);
          }
          if (oldVersion < 4) {
            await db.execute(
              "ALTER TABLE $_tableName ADD COLUMN stream_type TEXT NOT NULL DEFAULT 'hls'",
            );
          }
          if (oldVersion < 5) {
            await _migrateToV5(db);
          }
          if (oldVersion < 6) {
            await _migrateToV6(db);
          }
          if (oldVersion < 7) {
            await _createV7CollectionsTable(db);
          }
          if (oldVersion < 8) {
            await _migrateToV8(db);
          }
          if (oldVersion < 9) {
            await _migrateToV9(db);
          }
          if (oldVersion < 10) {
            await _migrateToV10(db);
          }
          if (oldVersion < 11) {
            await _migrateToV11(db);
          }
        },
      ),
    );
  }

  static const String _syncTombstonesTable = 'sync_tombstones';
  static const String _syncDirtyEntitiesKey = 'sync_dirty_entities_v1';
  static const String _collectionTombstoneType = 'collection';

  String _dirtyEntityKey(
    String entityType,
    String profileId,
    String entityId,
  ) {
    return jsonEncode([entityType, profileId, entityId]);
  }

  Future<Map<String, String>> _readDirtyMapExecutor(
    DatabaseExecutor executor,
  ) async {
    final rows = await executor.query(
      _settingsTable,
      columns: ['value'],
      where: 'key = ?',
      whereArgs: const [_syncDirtyEntitiesKey],
      limit: 1,
    );
    if (rows.isEmpty) return <String, String>{};
    final raw = rows.first['value']?.toString();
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

  Future<void> _writeDirtyMapExecutor(
    DatabaseExecutor executor,
    Map<String, String> dirtyMap,
  ) async {
    if (dirtyMap.isEmpty) {
      await executor.delete(
        _settingsTable,
        where: 'key = ?',
        whereArgs: const [_syncDirtyEntitiesKey],
      );
      return;
    }
    await executor.insert(
      _settingsTable,
      {'key': _syncDirtyEntitiesKey, 'value': jsonEncode(dirtyMap)},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> _markDirtyExecutor(
    DatabaseExecutor executor,
    String entityType,
    String profileId,
    String entityId,
  ) async {
    final dirtyMap = await _readDirtyMapExecutor(executor);
    dirtyMap[_dirtyEntityKey(entityType, profileId, entityId)] =
        DateTime.now().toUtc().toIso8601String();
    await _writeDirtyMapExecutor(executor, dirtyMap);
  }

  Future<void> _removeDirtyEntitiesExecutor(
    DatabaseExecutor executor, {
    required String entityType,
    required String profileId,
    Iterable<String>? entityIds,
  }) async {
    final dirtyMap = await _readDirtyMapExecutor(executor);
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
      await _writeDirtyMapExecutor(executor, dirtyMap);
    }
  }

  Map<String, DateTime> _dirtyTimestampsForProfile(
    Map<String, String> dirtyMap,
    String entityType,
    String profileId,
  ) {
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
    final db = await _getDb();
    await db.transaction((txn) async {
      final dirtyMap = await _readDirtyMapExecutor(txn);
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
      await _writeDirtyMapExecutor(txn, dirtyMap);
    });
  }

  @override
  Future<void> clearSyncDirtyBefore(DateTime cutoff) async {
    final db = await _getDb();
    final cutoffUtc = cutoff.toUtc();
    await db.transaction((txn) async {
      final dirtyMap = await _readDirtyMapExecutor(txn);
      if (dirtyMap.isEmpty) return;
      var changed = false;
      for (final entry in dirtyMap.entries.toList()) {
        final dirtyTs = DateTime.tryParse(entry.value)?.toUtc();
        if (dirtyTs == null || dirtyTs.isBefore(cutoffUtc)) {
          dirtyMap.remove(entry.key);
          changed = true;
        }
      }
      if (changed) {
        await _writeDirtyMapExecutor(txn, dirtyMap);
      }
    });
  }

  Future<void> _createV5UserTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_watchProgressTable (
        profile_id TEXT NOT NULL DEFAULT 'default',
        episode_id TEXT NOT NULL,
        title_id TEXT NOT NULL,
        title_slug TEXT NOT NULL,
        episode_slug TEXT NOT NULL,
        title_name TEXT NOT NULL,
        episode_title TEXT NOT NULL,
        poster_url TEXT,
        backdrop_url TEXT,
        poster_aspect TEXT,
        position_seconds INTEGER NOT NULL,
        duration_seconds INTEGER NOT NULL,
        completed INTEGER NOT NULL DEFAULT 0,
        updated_at TEXT NOT NULL,
        PRIMARY KEY (profile_id, episode_id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_watch_progress_profile_slug_updated '
      'ON $_watchProgressTable(profile_id, title_slug, updated_at DESC)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_watchlistTable (
        profile_id TEXT NOT NULL DEFAULT 'default',
        title_id TEXT NOT NULL,
        slug TEXT NOT NULL,
        payload_json TEXT NOT NULL,
        saved_at TEXT NOT NULL,
        PRIMARY KEY (profile_id, title_id)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_searchHistoryTable (
        profile_id TEXT NOT NULL DEFAULT 'default',
        query TEXT NOT NULL,
        searched_at TEXT NOT NULL,
        PRIMARY KEY (profile_id, query)
      )
    ''');
  }

  Future<void> _createV5ProfilesTable(Database db) async {
    final epochIso =
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true).toIso8601String();
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_profilesTable (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        avatar_color_hex INTEGER NOT NULL,
        is_kids INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT,
        pin_hash TEXT,
        max_maturity TEXT NOT NULL DEFAULT 'adult'
      )
    ''');
    await db.insert(
      _profilesTable,
      {
        'id': ViewerProfile.defaultProfileId,
        'name': 'Chính',
        'avatar_color_hex': 0xFFEAB308,
        'is_kids': 0,
        'created_at': epochIso,
        'updated_at': epochIso,
        'pin_hash': null,
        'max_maturity': ViewerProfile.maturityAdult,
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<void> _createV6TombstonesTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_syncTombstonesTable (
        entity_type TEXT NOT NULL,
        profile_id TEXT NOT NULL DEFAULT 'default',
        entity_id TEXT NOT NULL,
        deleted_at TEXT NOT NULL,
        PRIMARY KEY (entity_type, profile_id, entity_id)
      )
    ''');
  }

  Future<void> _createV7CollectionsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_collectionsTable (
        profile_id TEXT NOT NULL DEFAULT 'default',
        id TEXT NOT NULL,
        name TEXT NOT NULL,
        title_slugs_json TEXT NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        PRIMARY KEY (profile_id, id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_user_collections_profile_updated '
      'ON $_collectionsTable(profile_id, updated_at DESC)',
    );
  }

  Future<void> _migrateToV8(Database db) async {
    final profileColumns = await _getTableColumns(db, _profilesTable);
    if (!profileColumns.contains('pin_hash')) {
      await db.execute(
        'ALTER TABLE $_profilesTable ADD COLUMN pin_hash TEXT',
      );
    }
    if (!profileColumns.contains('max_maturity')) {
      await db.execute(
        "ALTER TABLE $_profilesTable ADD COLUMN max_maturity TEXT NOT NULL DEFAULT 'adult'",
      );
      await db.execute(
        "UPDATE $_profilesTable SET max_maturity = 'kids' WHERE is_kids != 0",
      );
    }
  }

  Future<void> _migrateToV9(Database db) async {
    final downloadColumns = await _getTableColumns(db, _tableName);
    if (!downloadColumns.contains('local_subtitle_path')) {
      await db.execute(
        'ALTER TABLE $_tableName ADD COLUMN local_subtitle_path TEXT',
      );
    }
    if (!downloadColumns.contains('subtitle_language')) {
      await db.execute(
        'ALTER TABLE $_tableName ADD COLUMN subtitle_language TEXT',
      );
    }
    if (!downloadColumns.contains('subtitle_label')) {
      await db.execute(
        'ALTER TABLE $_tableName ADD COLUMN subtitle_label TEXT',
      );
    }
  }

  Future<void> _migrateToV10(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_timestampMomentsTable (
        id TEXT PRIMARY KEY,
        episode_id TEXT NOT NULL,
        title_slug TEXT NOT NULL,
        title_name TEXT NOT NULL,
        episode_title TEXT,
        position_seconds INTEGER NOT NULL,
        note TEXT,
        thumbnail_path TEXT,
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_timestamp_moments_episode_id '
      'ON $_timestampMomentsTable(episode_id)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_shortsWatchHistoryTable (
        short_id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        poster_url TEXT,
        position_seconds INTEGER NOT NULL DEFAULT 0,
        duration_seconds INTEGER NOT NULL DEFAULT 0,
        watched_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_shorts_watch_history_watched_at '
      'ON $_shortsWatchHistoryTable(watched_at DESC)',
    );
  }

  Future<void> _createV11MomentsAndShortsTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_timestampMomentsTable (
        id TEXT PRIMARY KEY,
        profile_id TEXT NOT NULL DEFAULT 'default',
        episode_id TEXT NOT NULL,
        title_slug TEXT NOT NULL,
        title_name TEXT NOT NULL,
        episode_title TEXT,
        position_seconds INTEGER NOT NULL,
        note TEXT,
        thumbnail_path TEXT,
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_timestamp_moments_episode_id '
      'ON $_timestampMomentsTable(episode_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_timestamp_moments_profile_title '
      'ON $_timestampMomentsTable(profile_id, title_slug, created_at DESC)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_shortsWatchHistoryTable (
        profile_id TEXT NOT NULL DEFAULT 'default',
        short_id TEXT NOT NULL,
        title TEXT NOT NULL,
        poster_url TEXT,
        position_seconds INTEGER NOT NULL DEFAULT 0,
        duration_seconds INTEGER NOT NULL DEFAULT 0,
        watched_at TEXT NOT NULL,
        PRIMARY KEY (profile_id, short_id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_shorts_watch_history_watched_at '
      'ON $_shortsWatchHistoryTable(watched_at DESC)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_shorts_watch_history_profile_watched '
      'ON $_shortsWatchHistoryTable(profile_id, watched_at DESC)',
    );
  }

  Future<void> _migrateToV11(Database db) async {
    final momentCols = await _getTableColumns(db, _timestampMomentsTable);
    if (momentCols.isEmpty) {
      await _createV11MomentsAndShortsTables(db);
      return;
    }
    if (!momentCols.contains('profile_id')) {
      await db.execute(
        "ALTER TABLE $_timestampMomentsTable ADD COLUMN profile_id TEXT NOT NULL DEFAULT 'default'",
      );
    }
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_timestamp_moments_profile_title '
      'ON $_timestampMomentsTable(profile_id, title_slug, created_at DESC)',
    );

    final shortCols = await _getTableColumns(db, _shortsWatchHistoryTable);
    if (shortCols.isEmpty) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $_shortsWatchHistoryTable (
          profile_id TEXT NOT NULL DEFAULT 'default',
          short_id TEXT NOT NULL,
          title TEXT NOT NULL,
          poster_url TEXT,
          position_seconds INTEGER NOT NULL DEFAULT 0,
          duration_seconds INTEGER NOT NULL DEFAULT 0,
          watched_at TEXT NOT NULL,
          PRIMARY KEY (profile_id, short_id)
        )
      ''');
    } else if (!shortCols.contains('profile_id')) {
      await db.execute('''
        CREATE TABLE ${_shortsWatchHistoryTable}_v11 (
          profile_id TEXT NOT NULL DEFAULT 'default',
          short_id TEXT NOT NULL,
          title TEXT NOT NULL,
          poster_url TEXT,
          position_seconds INTEGER NOT NULL DEFAULT 0,
          duration_seconds INTEGER NOT NULL DEFAULT 0,
          watched_at TEXT NOT NULL,
          PRIMARY KEY (profile_id, short_id)
        )
      ''');
      await db.execute('''
        INSERT OR IGNORE INTO ${_shortsWatchHistoryTable}_v11 (
          profile_id, short_id, title, poster_url,
          position_seconds, duration_seconds, watched_at
        )
        SELECT
          'default', short_id, title, poster_url,
          position_seconds, duration_seconds, watched_at
        FROM $_shortsWatchHistoryTable
      ''');
      await db.execute('DROP TABLE $_shortsWatchHistoryTable');
      await db.execute(
        'ALTER TABLE ${_shortsWatchHistoryTable}_v11 RENAME TO $_shortsWatchHistoryTable',
      );
    }
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_shorts_watch_history_watched_at '
      'ON $_shortsWatchHistoryTable(watched_at DESC)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_shorts_watch_history_profile_watched '
      'ON $_shortsWatchHistoryTable(profile_id, watched_at DESC)',
    );
  }

  Future<Set<String>> _getTableColumns(Database db, String tableName) async {
    final info = await db.rawQuery('PRAGMA table_info($tableName)');
    return info
        .map((row) => row['name']?.toString().toLowerCase() ?? '')
        .where((name) => name.isNotEmpty)
        .toSet();
  }

  Future<void> _migrateToV6(Database db) async {
    final profileColumns = await _getTableColumns(db, _profilesTable);
    if (!profileColumns.contains('updated_at')) {
      await db.execute(
        'ALTER TABLE $_profilesTable ADD COLUMN updated_at TEXT',
      );
    }
    await db.execute(
      'UPDATE $_profilesTable SET updated_at = created_at WHERE updated_at IS NULL',
    );

    final progressColumns = await _getTableColumns(db, _watchProgressTable);
    if (!progressColumns.contains('backdrop_url')) {
      await db.execute(
        'ALTER TABLE $_watchProgressTable ADD COLUMN backdrop_url TEXT',
      );
    }
    if (!progressColumns.contains('poster_aspect')) {
      await db.execute(
        'ALTER TABLE $_watchProgressTable ADD COLUMN poster_aspect TEXT',
      );
    }

    await _createV6TombstonesTable(db);
  }

  Future<void> _migrateToV5(Database db) async {
    await _createV5ProfilesTable(db);
    await db.transaction((txn) async {
      await txn.execute('''
        CREATE TABLE ${_watchProgressTable}_v5 (
          profile_id TEXT NOT NULL DEFAULT 'default',
          episode_id TEXT NOT NULL,
          title_id TEXT NOT NULL,
          title_slug TEXT NOT NULL,
          episode_slug TEXT NOT NULL,
          title_name TEXT NOT NULL,
          episode_title TEXT NOT NULL,
          poster_url TEXT,
          position_seconds INTEGER NOT NULL,
          duration_seconds INTEGER NOT NULL,
          completed INTEGER NOT NULL DEFAULT 0,
          updated_at TEXT NOT NULL,
          PRIMARY KEY (profile_id, episode_id)
        )
      ''');
      await txn.execute('''
        INSERT OR IGNORE INTO ${_watchProgressTable}_v5 (
          profile_id, episode_id, title_id, title_slug, episode_slug,
          title_name, episode_title, poster_url, position_seconds,
          duration_seconds, completed, updated_at
        )
        SELECT
          'default', episode_id, title_id, title_slug, episode_slug,
          title_name, episode_title, poster_url, position_seconds,
          duration_seconds, completed, updated_at
        FROM $_watchProgressTable
      ''');
      await txn.execute('DROP TABLE $_watchProgressTable');
      await txn.execute(
        'ALTER TABLE ${_watchProgressTable}_v5 RENAME TO $_watchProgressTable',
      );
      await txn.execute(
        'CREATE INDEX IF NOT EXISTS idx_local_watch_progress_profile_slug_updated '
        'ON $_watchProgressTable(profile_id, title_slug, updated_at DESC)',
      );

      await txn.execute('''
        CREATE TABLE ${_watchlistTable}_v5 (
          profile_id TEXT NOT NULL DEFAULT 'default',
          title_id TEXT NOT NULL,
          slug TEXT NOT NULL,
          payload_json TEXT NOT NULL,
          saved_at TEXT NOT NULL,
          PRIMARY KEY (profile_id, title_id)
        )
      ''');
      await txn.execute('''
        INSERT OR IGNORE INTO ${_watchlistTable}_v5 (
          profile_id, title_id, slug, payload_json, saved_at
        )
        SELECT 'default', title_id, slug, payload_json, saved_at
        FROM $_watchlistTable
      ''');
      await txn.execute('DROP TABLE $_watchlistTable');
      await txn.execute(
        'ALTER TABLE ${_watchlistTable}_v5 RENAME TO $_watchlistTable',
      );

      await txn.execute('''
        CREATE TABLE ${_searchHistoryTable}_v5 (
          profile_id TEXT NOT NULL DEFAULT 'default',
          query TEXT NOT NULL,
          searched_at TEXT NOT NULL,
          PRIMARY KEY (profile_id, query)
        )
      ''');
      await txn.execute('''
        INSERT OR IGNORE INTO ${_searchHistoryTable}_v5 (
          profile_id, query, searched_at
        )
        SELECT 'default', query, searched_at
        FROM $_searchHistoryTable
      ''');
      await txn.execute('DROP TABLE $_searchHistoryTable');
      await txn.execute(
        'ALTER TABLE ${_searchHistoryTable}_v5 RENAME TO $_searchHistoryTable',
      );
    });
  }

  Future<void> _createV2Tables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_watchProgressTable (
        episode_id TEXT PRIMARY KEY,
        title_id TEXT NOT NULL,
        title_slug TEXT NOT NULL,
        episode_slug TEXT NOT NULL,
        title_name TEXT NOT NULL,
        episode_title TEXT NOT NULL,
        poster_url TEXT,
        position_seconds INTEGER NOT NULL,
        duration_seconds INTEGER NOT NULL,
        completed INTEGER NOT NULL DEFAULT 0,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_watch_progress_title_slug_updated '
      'ON $_watchProgressTable(title_slug, updated_at DESC)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_watchlistTable (
        title_id TEXT PRIMARY KEY,
        slug TEXT NOT NULL,
        payload_json TEXT NOT NULL,
        saved_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_searchHistoryTable (
        query TEXT PRIMARY KEY,
        searched_at TEXT NOT NULL
      )
    ''');
  }

  Future<void> _createV3Tables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_settingsTable (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  Future<String> _resolveDefaultDbPath() async {
    final supportDir = await getApplicationSupportDirectory();
    return p.join(supportDir.path, _dbFileName);
  }

  @override
  Future<void> upsertDownload(LocalOfflineRecord record) async {
    final db = await _getDb();
    await db.insert(
      _tableName,
      record.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<List<LocalOfflineRecord>> listDownloads() async {
    final db = await _getDb();
    final rows = await db.query(
      _tableName,
      orderBy: 'created_at DESC',
    );
    return rows.map(LocalOfflineRecord.fromDbMap).toList(growable: false);
  }

  @override
  Future<LocalOfflineRecord?> getById(String id) async {
    final db = await _getDb();
    final rows = await db.query(
      _tableName,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return LocalOfflineRecord.fromDbMap(rows.first);
  }

  @override
  Future<LocalOfflineRecord?> getByEpisodeId(String episodeId) async {
    final db = await _getDb();
    final rows = await db.query(
      _tableName,
      where: 'episode_id = ?',
      whereArgs: [episodeId],
      orderBy: 'created_at DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return LocalOfflineRecord.fromDbMap(rows.first);
  }

  @override
  Future<void> updateStatus({
    required String id,
    required OfflineDownloadStatus status,
    int? progressPercent,
  }) async {
    final db = await _getDb();
    await db.update(
      _tableName,
      {
        'status': status.value,
        'progress_percent': ?progressPercent,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  @override
  Future<void> deleteDownload(String id) async {
    final db = await _getDb();
    await db.delete(
      _tableName,
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> _upsertTombstoneExecutor(
    DatabaseExecutor executor,
    SyncTombstone tombstone,
  ) async {
    final rows = await executor.query(
      _syncTombstonesTable,
      columns: ['deleted_at'],
      where: 'entity_type = ? AND profile_id = ? AND entity_id = ?',
      whereArgs: [tombstone.entityType, tombstone.profileId, tombstone.entityId],
      limit: 1,
    );
    if (rows.isNotEmpty) {
      final existingDeleted = DateTime.tryParse(
        rows.first['deleted_at']?.toString() ?? '',
      )?.toUtc();
      if (existingDeleted != null &&
          existingDeleted.isAfter(tombstone.deletedAt.toUtc())) {
        return;
      }
    }
    await executor.insert(
      _syncTombstonesTable,
      {
        'entity_type': tombstone.entityType,
        'profile_id': tombstone.profileId,
        'entity_id': tombstone.entityId,
        'deleted_at': tombstone.deletedAt.toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> _deleteTombstoneExecutor(
    DatabaseExecutor executor, {
    required String entityType,
    required String profileId,
    required String entityId,
  }) async {
    await executor.delete(
      _syncTombstonesTable,
      where: 'entity_type = ? AND profile_id = ? AND entity_id = ?',
      whereArgs: [entityType, profileId, entityId],
    );
  }

  String _watchHistoryPausedKey(String profileId) =>
      'watch_history_paused_$profileId';

  Future<bool> _isWatchHistoryPausedExecutor(
    DatabaseExecutor executor,
    String profileId,
  ) async {
    final rows = await executor.query(
      _settingsTable,
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [_watchHistoryPausedKey(profileId)],
      limit: 1,
    );
    if (rows.isEmpty) return false;
    final raw = rows.first['value']?.toString();
    return raw == '1' || raw == 'true';
  }

  @override
  Future<bool> isWatchHistoryPaused({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    return _isWatchHistoryPausedExecutor(db, profileId);
  }

  @override
  Future<void> setWatchHistoryPaused(
    bool paused, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    await db.insert(
      _settingsTable,
      {
        'key': _watchHistoryPausedKey(profileId),
        'value': paused ? '1' : '0',
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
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
    final db = await _getDb();
    final rows = await db.query(
      _collectionsTable,
      where: 'profile_id = ?',
      whereArgs: [profileId],
      orderBy: 'updated_at DESC',
    );
    return rows.map((row) {
      List<String> slugs = const [];
      final rawSlugs = row['title_slugs_json']?.toString();
      if (rawSlugs != null && rawSlugs.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawSlugs);
          if (decoded is List) {
            slugs = decoded
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty)
                .toList(growable: false);
          }
        } catch (_) {}
      }
      final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final created =
          DateTime.tryParse(row['created_at']?.toString() ?? '')?.toUtc() ??
              epochZero;
      final updated =
          DateTime.tryParse(row['updated_at']?.toString() ?? '')?.toUtc() ??
              created;
      return UserCollection(
        id: row['id']?.toString() ?? '',
        name: row['name']?.toString() ?? '',
        titleSlugs: slugs,
        createdAt: created,
        updatedAt: updated,
      );
    }).toList(growable: false);
  }

  @override
  Future<UserCollection> upsertCollection(
    UserCollection collection, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    await db.transaction((txn) async {
      await txn.insert(
        _collectionsTable,
        {
          'profile_id': profileId,
          'id': collection.id,
          'name': collection.name,
          'title_slugs_json': jsonEncode(collection.titleSlugs),
          'created_at': collection.createdAt.toUtc().toIso8601String(),
          'updated_at': collection.updatedAt.toUtc().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await _deleteTombstoneExecutor(
        txn,
        entityType: _collectionTombstoneType,
        profileId: profileId,
        entityId: collection.id,
      );
      await _markDirtyExecutor(
        txn,
        _collectionTombstoneType,
        profileId,
        collection.id,
      );
    });
    return collection;
  }

  @override
  Future<void> deleteCollection(
    String id, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    await db.transaction((txn) async {
      await txn.delete(
        _collectionsTable,
        where: 'profile_id = ? AND id = ?',
        whereArgs: [profileId, id],
      );
      await _upsertTombstoneExecutor(
        txn,
        SyncTombstone(
          entityType: _collectionTombstoneType,
          profileId: profileId,
          entityId: id,
          deletedAt: DateTime.now().toUtc(),
        ),
      );
      await _removeDirtyEntitiesExecutor(
        txn,
        entityType: _collectionTombstoneType,
        profileId: profileId,
        entityIds: [id],
      );
    });
  }

  @override
  Future<void> mergeProfileCollections(
    String profileId,
    List<UserCollection> remoteItems, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  }) async {
    final db = await _getDb();
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    await db.transaction((txn) async {
      for (final t in tombstones) {
        if (t.entityType == _collectionTombstoneType &&
            t.profileId == profileId &&
            t.entityId.isNotEmpty) {
          await _upsertTombstoneExecutor(txn, t);
        }
      }

      final tombRows = await txn.query(
        _syncTombstonesTable,
        where: 'entity_type = ? AND profile_id = ?',
        whereArgs: [_collectionTombstoneType, profileId],
      );
      final deletedById = <String, DateTime>{
        for (final row in tombRows)
          if (row['entity_id'] != null)
            row['entity_id'] as String:
                DateTime.tryParse(row['deleted_at']?.toString() ?? '')?.toUtc() ??
                    epochZero,
      };

      final existingRows = await txn.query(
        _collectionsTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      final localById = <String, UserCollection>{};
      for (final row in existingRows) {
        final id = row['id']?.toString() ?? '';
        if (id.isEmpty) continue;
        List<String> slugs = const [];
        final rawSlugs = row['title_slugs_json']?.toString();
        if (rawSlugs != null && rawSlugs.isNotEmpty) {
          try {
            final decoded = jsonDecode(rawSlugs);
            if (decoded is List) {
              slugs = decoded
                  .map((e) => e.toString().trim())
                  .where((e) => e.isNotEmpty)
                  .toList(growable: false);
            }
          } catch (_) {}
        }
        final created =
            DateTime.tryParse(row['created_at']?.toString() ?? '')?.toUtc() ??
                epochZero;
        final updated =
            DateTime.tryParse(row['updated_at']?.toString() ?? '')?.toUtc() ??
                created;
        localById[id] = UserCollection(
          id: id,
          name: row['name']?.toString() ?? '',
          titleSlugs: slugs,
          createdAt: created,
          updatedAt: updated,
        );
      }

      final staleTombstones = <String>{};
      for (final entry in localById.entries.toList()) {
        final deletedAt = deletedById[entry.key];
        if (deletedAt != null) {
          if (!entry.value.updatedAt.toUtc().isAfter(deletedAt)) {
            localById.remove(entry.key);
          } else {
            staleTombstones.add(entry.key);
          }
        }
      }

      final dirtyMap = await _readDirtyMapExecutor(txn);
      final dirtyIds = _dirtyTimestampsForProfile(
        dirtyMap,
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
          staleTombstones.add(remote.id);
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

      for (final entityId in staleTombstones) {
        await _deleteTombstoneExecutor(
          txn,
          entityType: _collectionTombstoneType,
          profileId: profileId,
          entityId: entityId,
        );
      }

      await txn.delete(
        _collectionsTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      for (final col in merged.values) {
        await txn.insert(
          _collectionsTable,
          {
            'profile_id': profileId,
            'id': col.id,
            'name': col.name,
            'title_slugs_json': jsonEncode(col.titleSlugs),
            'created_at': col.createdAt.toUtc().toIso8601String(),
            'updated_at': col.updatedAt.toUtc().toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  @override
  Future<void> upsertWatchProgress(
    ContinueWatchingItem item, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    await db.transaction((txn) async {
      if (await _isWatchHistoryPausedExecutor(txn, profileId)) {
        return;
      }
      await txn.insert(
        _watchProgressTable,
        {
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
          'completed': item.completed ? 1 : 0,
          'updated_at': item.updatedAt.toUtc().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await _deleteTombstoneExecutor(
        txn,
        entityType: SyncTombstone.typeWatchProgress,
        profileId: profileId,
        entityId: item.episodeId,
      );
      await _markDirtyExecutor(
        txn,
        SyncTombstone.typeWatchProgress,
        profileId,
        item.episodeId,
      );
    });
  }

  @override
  Future<List<ContinueWatchingItem>> listContinueWatching({
    int limit = 20,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    final rows = await db.query(
      _watchProgressTable,
      where: 'profile_id = ? AND completed = 0',
      whereArgs: [profileId],
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return rows.map(_mapWatchProgressRow).toList(growable: false);
  }

  @override
  Future<List<ContinueWatchingItem>> listWatchHistory({
    int limit = 60,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    final rows = await db.query(
      _watchProgressTable,
      where: 'profile_id = ?',
      whereArgs: [profileId],
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return rows.map(_mapWatchProgressRow).toList(growable: false);
  }

  @override
  Future<ContinueWatchingItem?> getWatchProgressByEpisode(
    String episodeId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    final rows = await db.query(
      _watchProgressTable,
      where: 'profile_id = ? AND episode_id = ?',
      whereArgs: [profileId, episodeId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return _mapWatchProgressRow(rows.first);
  }

  @override
  Future<ContinueWatchingItem?> getLatestWatchProgressByTitle(
    String titleSlug, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    final rows = await db.query(
      _watchProgressTable,
      where: 'profile_id = ? AND title_slug = ?',
      whereArgs: [profileId, titleSlug],
      orderBy: 'updated_at DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return _mapWatchProgressRow(rows.first);
  }

  @override
  Future<void> deleteWatchProgress(
    String episodeId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    await db.transaction((txn) async {
      await txn.delete(
        _watchProgressTable,
        where: 'profile_id = ? AND episode_id = ?',
        whereArgs: [profileId, episodeId],
      );
      await _upsertTombstoneExecutor(
        txn,
        SyncTombstone(
          entityType: SyncTombstone.typeWatchProgress,
          profileId: profileId,
          entityId: episodeId,
          deletedAt: DateTime.now().toUtc(),
        ),
      );
      await _removeDirtyEntitiesExecutor(
        txn,
        entityType: SyncTombstone.typeWatchProgress,
        profileId: profileId,
        entityIds: [episodeId],
      );
    });
  }

  @override
  Future<void> upsertWatchlist(
    TitleSummary title, {
    String profileId = ViewerProfile.defaultProfileId,
    DateTime? savedAt,
  }) async {
    final db = await _getDb();
    await db.transaction((txn) async {
      await txn.insert(
        _watchlistTable,
        {
          'profile_id': profileId,
          'title_id': title.id,
          'slug': title.slug,
          'payload_json': jsonEncode(title.toJson()),
          'saved_at': (savedAt ?? DateTime.now().toUtc()).toUtc().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await _deleteTombstoneExecutor(
        txn,
        entityType: SyncTombstone.typeWatchlist,
        profileId: profileId,
        entityId: title.id,
      );
      await _markDirtyExecutor(
        txn,
        SyncTombstone.typeWatchlist,
        profileId,
        title.id,
      );
    });
  }

  @override
  Future<void> removeWatchlist(
    String titleId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    await db.transaction((txn) async {
      await txn.delete(
        _watchlistTable,
        where: 'profile_id = ? AND title_id = ?',
        whereArgs: [profileId, titleId],
      );
      await _upsertTombstoneExecutor(
        txn,
        SyncTombstone(
          entityType: SyncTombstone.typeWatchlist,
          profileId: profileId,
          entityId: titleId,
          deletedAt: DateTime.now().toUtc(),
        ),
      );
      await _removeDirtyEntitiesExecutor(
        txn,
        entityType: SyncTombstone.typeWatchlist,
        profileId: profileId,
        entityIds: [titleId],
      );
    });
  }

  @override
  Future<List<TimestampedWatchlistItem>> listWatchlistWithTimestamps({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    final rows = await db.query(
      _watchlistTable,
      where: 'profile_id = ?',
      whereArgs: [profileId],
      orderBy: 'saved_at DESC',
    );
    final result = <TimestampedWatchlistItem>[];
    for (final row in rows) {
      final rawJson = row['payload_json'] as String?;
      if (rawJson == null || rawJson.isEmpty) continue;
      try {
        final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
        final savedAt =
            DateTime.tryParse(row['saved_at']?.toString() ?? '')?.toUtc() ??
                DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
        result.add(
          TimestampedWatchlistItem(
            title: TitleSummary.fromJson(decoded),
            savedAt: savedAt,
          ),
        );
      } catch (_) {}
    }
    return result;
  }

  @override
  Future<List<TitleSummary>> listWatchlist({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final items = await listWatchlistWithTimestamps(profileId: profileId);
    return items.map((item) => item.title).toList(growable: false);
  }

  @override
  Future<bool> isInWatchlist(
    String titleId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    final rows = await db.query(
      _watchlistTable,
      columns: ['title_id'],
      where: 'profile_id = ? AND title_id = ?',
      whereArgs: [profileId, titleId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  @override
  Future<void> addSearchQuery(
    String query, {
    String profileId = ViewerProfile.defaultProfileId,
    DateTime? searchedAt,
  }) async {
    final normalized = query.trim();
    if (normalized.isEmpty) return;
    final db = await _getDb();
    await db.transaction((txn) async {
      await txn.insert(
        _searchHistoryTable,
        {
          'profile_id': profileId,
          'query': normalized,
          'searched_at':
              (searchedAt ?? DateTime.now().toUtc()).toUtc().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await _deleteTombstoneExecutor(
        txn,
        entityType: SyncTombstone.typeSearchHistory,
        profileId: profileId,
        entityId: normalized,
      );
      await _markDirtyExecutor(
        txn,
        SyncTombstone.typeSearchHistory,
        profileId,
        normalized,
      );
    });
  }

  @override
  Future<List<TimestampedSearchHistoryItem>> listSearchHistoryWithTimestamps({
    int limit = 12,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    final rows = await db.query(
      _searchHistoryTable,
      columns: ['query', 'searched_at'],
      where: 'profile_id = ?',
      whereArgs: [profileId],
      orderBy: 'searched_at DESC',
      limit: limit,
    );
    return rows.map((row) {
      return TimestampedSearchHistoryItem(
        query: row['query'] as String,
        searchedAt:
            DateTime.tryParse(row['searched_at']?.toString() ?? '')?.toUtc() ??
                DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      );
    }).toList(growable: false);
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
    return items.map((item) => item.query).toList(growable: false);
  }

  @override
  Future<void> deleteSearchQuery(
    String query, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final normalized = query.trim();
    if (normalized.isEmpty) return;
    final db = await _getDb();
    await db.transaction((txn) async {
      await txn.delete(
        _searchHistoryTable,
        where: 'profile_id = ? AND query = ?',
        whereArgs: [profileId, normalized],
      );
      await _upsertTombstoneExecutor(
        txn,
        SyncTombstone(
          entityType: SyncTombstone.typeSearchHistory,
          profileId: profileId,
          entityId: normalized,
          deletedAt: DateTime.now().toUtc(),
        ),
      );
      await _removeDirtyEntitiesExecutor(
        txn,
        entityType: SyncTombstone.typeSearchHistory,
        profileId: profileId,
        entityIds: [normalized],
      );
    });
  }

  @override
  Future<void> clearSearchHistory({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    final deletedAt = DateTime.now().toUtc();
    await db.transaction((txn) async {
      final rows = await txn.query(
        _searchHistoryTable,
        columns: ['query'],
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      for (final row in rows) {
        final queryText = row['query']?.toString().trim() ?? '';
        if (queryText.isEmpty) continue;
        await _upsertTombstoneExecutor(
          txn,
          SyncTombstone(
            entityType: SyncTombstone.typeSearchHistory,
            profileId: profileId,
            entityId: queryText,
            deletedAt: deletedAt,
          ),
        );
      }
      await txn.delete(
        _searchHistoryTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      await _removeDirtyEntitiesExecutor(
        txn,
        entityType: SyncTombstone.typeSearchHistory,
        profileId: profileId,
      );
    });
  }

  @override
  Future<void> clearAllWatchProgress({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    final deletedAt = DateTime.now().toUtc();
    await db.transaction((txn) async {
      final rows = await txn.query(
        _watchProgressTable,
        columns: ['episode_id'],
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      for (final row in rows) {
        final episodeId = row['episode_id']?.toString().trim() ?? '';
        if (episodeId.isEmpty) continue;
        await _upsertTombstoneExecutor(
          txn,
          SyncTombstone(
            entityType: SyncTombstone.typeWatchProgress,
            profileId: profileId,
            entityId: episodeId,
            deletedAt: deletedAt,
          ),
        );
      }
      await txn.delete(
        _watchProgressTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      await txn.delete(
        _shortsWatchHistoryTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      await _removeDirtyEntitiesExecutor(
        txn,
        entityType: SyncTombstone.typeWatchProgress,
        profileId: profileId,
      );
    });
  }

  @override
  Future<List<SyncTombstone>> listSyncTombstones() async {
    final db = await _getDb();
    final rows = await db.query(
      _syncTombstonesTable,
      orderBy: 'deleted_at DESC',
    );
    return rows.map((row) {
      return SyncTombstone(
        entityType: row['entity_type']?.toString() ?? '',
        profileId:
            row['profile_id']?.toString() ?? ViewerProfile.defaultProfileId,
        entityId: row['entity_id']?.toString() ?? '',
        deletedAt:
            DateTime.tryParse(row['deleted_at']?.toString() ?? '')?.toUtc() ??
                DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      );
    }).toList(growable: false);
  }

  @override
  Future<List<ViewerProfile>> listViewerProfiles() async {
    final db = await _getDb();
    final rows = await db.query(
      _profilesTable,
      orderBy: 'created_at ASC',
    );
    if (rows.isEmpty) {
      final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final fallback = ViewerProfile(
        id: ViewerProfile.defaultProfileId,
        name: 'Chính',
        avatarColorHex: 0xFFEAB308,
        isKids: false,
        createdAt: epochZero,
        updatedAt: epochZero,
      );
      await db.insert(
        _profilesTable,
        fallback.toDbMap(),
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      return [fallback];
    }
    return rows.map(ViewerProfile.fromDbMap).toList(growable: false);
  }

  @override
  Future<void> clearUserSyncData() async {
    final db = await _getDb();
    await db.transaction((txn) async {
      await txn.delete(_watchProgressTable);
      await txn.delete(_watchlistTable);
      await txn.delete(_searchHistoryTable);
      await txn.delete(_collectionsTable);
      await txn.delete(_timestampMomentsTable);
      await txn.delete(_shortsWatchHistoryTable);
      await txn.delete(_profilesTable);
      await txn.delete(_syncTombstonesTable);
      await txn.delete(
        _settingsTable,
        where: 'key IN (?, ?, ?, ?, ?) OR key LIKE ?',
        whereArgs: const [
          'app_settings_v1',
          'active_viewer_profile_id_v1',
          'settings_updated_at_v1',
          'cloud_sync_last_synced_at_v1',
          _syncDirtyEntitiesKey,
          'watch_history_paused_%',
        ],
      );
    });
  }

  @override
  Future<void> replaceViewerProfiles(List<ViewerProfile> profiles) async {
    final db = await _getDb();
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
    await db.transaction((txn) async {
      await txn.delete(_profilesTable);
      for (final profile in nextProfiles) {
        await txn.insert(
          _profilesTable,
          profile.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  @override
  Future<void> mergeViewerProfiles(
    List<ViewerProfile> remoteProfiles, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  }) async {
    final db = await _getDb();
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    await db.transaction((txn) async {
      for (final t in tombstones) {
        if (t.entityType == SyncTombstone.typeViewerProfile &&
            t.entityId.isNotEmpty &&
            t.entityId != ViewerProfile.defaultProfileId) {
          await _upsertTombstoneExecutor(txn, t);
        }
      }

      final tombRows = await txn.query(
        _syncTombstonesTable,
        where: 'entity_type = ?',
        whereArgs: const [SyncTombstone.typeViewerProfile],
      );
      final deletedByProfileId = <String, DateTime>{
        for (final row in tombRows)
          if (row['entity_id'] != null)
            row['entity_id'] as String:
                DateTime.tryParse(row['deleted_at']?.toString() ?? '')?.toUtc() ??
                    epochZero,
      };

      final existingRows = await txn.query(_profilesTable);
      final localById = <String, ViewerProfile>{
        for (final row in existingRows)
          ViewerProfile.fromDbMap(row).id: ViewerProfile.fromDbMap(row),
      };

      final staleTombstones = <String>{};
      for (final entry in localById.entries.toList()) {
        if (entry.key == ViewerProfile.defaultProfileId) continue;
        final deletedAt = deletedByProfileId[entry.key];
        if (deletedAt != null) {
          if (!entry.value.updatedAt.isAfter(deletedAt)) {
            localById.remove(entry.key);
            await txn.delete(_watchProgressTable, where: 'profile_id = ?', whereArgs: [entry.key]);
            await txn.delete(_watchlistTable, where: 'profile_id = ?', whereArgs: [entry.key]);
            await txn.delete(_searchHistoryTable, where: 'profile_id = ?', whereArgs: [entry.key]);
          } else {
            staleTombstones.add(entry.key);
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
          staleTombstones.add(remote.id);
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
        merged[ViewerProfile.defaultProfileId] = localById[ViewerProfile.defaultProfileId] ??
            ViewerProfile(
              id: ViewerProfile.defaultProfileId,
              name: 'Chính',
              avatarColorHex: 0xFFEAB308,
              isKids: false,
              createdAt: epochZero,
              updatedAt: epochZero,
            );
      }

      for (final entityId in staleTombstones) {
        await _deleteTombstoneExecutor(
          txn,
          entityType: SyncTombstone.typeViewerProfile,
          profileId: ViewerProfile.defaultProfileId,
          entityId: entityId,
        );
      }

      await txn.delete(_profilesTable);
      for (final profile in merged.values) {
        await txn.insert(
          _profilesTable,
          profile.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  @override
  Future<void> replaceProfileContinueWatching(
    String profileId,
    List<ContinueWatchingItem> items,
  ) async {
    final db = await _getDb();
    await db.transaction((txn) async {
      await txn.delete(
        _watchProgressTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      for (final item in items) {
        await txn.insert(
          _watchProgressTable,
          {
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
            'completed': item.completed ? 1 : 0,
            'updated_at': item.updatedAt.toUtc().toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  @override
  Future<void> mergeProfileContinueWatching(
    String profileId,
    List<ContinueWatchingItem> remoteItems, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  }) async {
    final db = await _getDb();
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    await db.transaction((txn) async {
      for (final t in tombstones) {
        if (t.entityType == SyncTombstone.typeWatchProgress &&
            t.profileId == profileId &&
            t.entityId.isNotEmpty) {
          await _upsertTombstoneExecutor(txn, t);
        }
      }

      final tombRows = await txn.query(
        _syncTombstonesTable,
        where: 'entity_type = ? AND profile_id = ?',
        whereArgs: [SyncTombstone.typeWatchProgress, profileId],
      );
      final deletedByEpisodeId = <String, DateTime>{
        for (final row in tombRows)
          if (row['entity_id'] != null)
            row['entity_id'] as String:
                DateTime.tryParse(row['deleted_at']?.toString() ?? '')?.toUtc() ??
                    epochZero,
      };

      final existingRows = await txn.query(
        _watchProgressTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      final localById = <String, ContinueWatchingItem>{
        for (final row in existingRows)
          _mapWatchProgressRow(row).episodeId: _mapWatchProgressRow(row),
      };

      final staleTombstones = <String>{};
      for (final entry in localById.entries.toList()) {
        final deletedAt = deletedByEpisodeId[entry.key];
        if (deletedAt != null) {
          if (!entry.value.updatedAt.toUtc().isAfter(deletedAt)) {
            localById.remove(entry.key);
          } else {
            staleTombstones.add(entry.key);
          }
        }
      }

      final dirtyMap = await _readDirtyMapExecutor(txn);
      final dirtyIds = _dirtyTimestampsForProfile(
        dirtyMap,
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
          staleTombstones.add(remote.episodeId);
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

      for (final entityId in staleTombstones) {
        await _deleteTombstoneExecutor(
          txn,
          entityType: SyncTombstone.typeWatchProgress,
          profileId: profileId,
          entityId: entityId,
        );
      }

      await txn.delete(
        _watchProgressTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      for (final item in merged.values) {
        await txn.insert(
          _watchProgressTable,
          {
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
            'completed': item.completed ? 1 : 0,
            'updated_at': item.updatedAt.toUtc().toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  @override
  Future<void> replaceProfileWatchlist(
    String profileId,
    List<TitleSummary> items,
  ) async {
    final db = await _getDb();
    final nowUtc = DateTime.now().toUtc();
    await db.transaction((txn) async {
      await txn.delete(
        _watchlistTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      for (var i = 0; i < items.length; i++) {
        final title = items[i];
        await txn.insert(
          _watchlistTable,
          {
            'profile_id': profileId,
            'title_id': title.id,
            'slug': title.slug,
            'payload_json': jsonEncode(title.toJson()),
            'saved_at': nowUtc.subtract(Duration(milliseconds: i)).toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  @override
  Future<void> mergeProfileWatchlist(
    String profileId,
    List<TimestampedWatchlistItem> remoteItems, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  }) async {
    final db = await _getDb();
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    await db.transaction((txn) async {
      for (final t in tombstones) {
        if (t.entityType == SyncTombstone.typeWatchlist &&
            t.profileId == profileId &&
            t.entityId.isNotEmpty) {
          await _upsertTombstoneExecutor(txn, t);
        }
      }

      final tombRows = await txn.query(
        _syncTombstonesTable,
        where: 'entity_type = ? AND profile_id = ?',
        whereArgs: [SyncTombstone.typeWatchlist, profileId],
      );
      final deletedByTitleId = <String, DateTime>{
        for (final row in tombRows)
          if (row['entity_id'] != null)
            row['entity_id'] as String:
                DateTime.tryParse(row['deleted_at']?.toString() ?? '')?.toUtc() ??
                    epochZero,
      };

      final existingRows = await txn.query(
        _watchlistTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      final localById = <String, TimestampedWatchlistItem>{};
      for (final row in existingRows) {
        final rawJson = row['payload_json'] as String?;
        if (rawJson == null || rawJson.isEmpty) continue;
        try {
          final title = TitleSummary.fromJson(
            jsonDecode(rawJson) as Map<String, dynamic>,
          );
          final savedAt =
              DateTime.tryParse(row['saved_at']?.toString() ?? '')?.toUtc() ??
                  epochZero;
          localById[title.id] = TimestampedWatchlistItem(
            title: title,
            savedAt: savedAt,
          );
        } catch (_) {}
      }

      final staleTombstones = <String>{};
      for (final entry in localById.entries.toList()) {
        final deletedAt = deletedByTitleId[entry.key];
        if (deletedAt != null) {
          if (!entry.value.savedAt.toUtc().isAfter(deletedAt)) {
            localById.remove(entry.key);
          } else {
            staleTombstones.add(entry.key);
          }
        }
      }

      final dirtyMap = await _readDirtyMapExecutor(txn);
      final dirtyIds = _dirtyTimestampsForProfile(
        dirtyMap,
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
          staleTombstones.add(remote.title.id);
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

      for (final entityId in staleTombstones) {
        await _deleteTombstoneExecutor(
          txn,
          entityType: SyncTombstone.typeWatchlist,
          profileId: profileId,
          entityId: entityId,
        );
      }

      await txn.delete(
        _watchlistTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      for (final item in merged.values) {
        await txn.insert(
          _watchlistTable,
          {
            'profile_id': profileId,
            'title_id': item.title.id,
            'slug': item.title.slug,
            'payload_json': jsonEncode(item.title.toJson()),
            'saved_at': item.savedAt.toUtc().toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  @override
  Future<void> replaceProfileSearchHistory(
    String profileId,
    List<String> queries,
  ) async {
    final db = await _getDb();
    final nowUtc = DateTime.now().toUtc();
    await db.transaction((txn) async {
      await txn.delete(
        _searchHistoryTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      final seen = <String>{};
      var orderIndex = 0;
      for (final raw in queries) {
        final normalized = raw.trim();
        if (normalized.isEmpty || !seen.add(normalized)) continue;
        await txn.insert(
          _searchHistoryTable,
          {
            'profile_id': profileId,
            'query': normalized,
            'searched_at': nowUtc
                .subtract(Duration(milliseconds: orderIndex))
                .toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        orderIndex++;
      }
    });
  }

  @override
  Future<void> mergeProfileSearchHistory(
    String profileId,
    List<TimestampedSearchHistoryItem> remoteItems, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  }) async {
    final db = await _getDb();
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    await db.transaction((txn) async {
      for (final t in tombstones) {
        if (t.entityType == SyncTombstone.typeSearchHistory &&
            t.profileId == profileId &&
            t.entityId.isNotEmpty) {
          await _upsertTombstoneExecutor(txn, t);
        }
      }

      final tombRows = await txn.query(
        _syncTombstonesTable,
        where: 'entity_type = ? AND profile_id = ?',
        whereArgs: [SyncTombstone.typeSearchHistory, profileId],
      );
      final deletedByQuery = <String, DateTime>{
        for (final row in tombRows)
          if (row['entity_id'] != null)
            row['entity_id'] as String:
                DateTime.tryParse(row['deleted_at']?.toString() ?? '')?.toUtc() ??
                    epochZero,
      };

      final existingRows = await txn.query(
        _searchHistoryTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      final localByQuery = <String, TimestampedSearchHistoryItem>{};
      for (final row in existingRows) {
        final queryText = (row['query']?.toString() ?? '').trim();
        if (queryText.isEmpty) continue;
        final searchedAt =
            DateTime.tryParse(row['searched_at']?.toString() ?? '')?.toUtc() ??
                epochZero;
        localByQuery[queryText] = TimestampedSearchHistoryItem(
          query: queryText,
          searchedAt: searchedAt,
        );
      }

      final staleTombstones = <String>{};
      for (final entry in localByQuery.entries.toList()) {
        final deletedAt = deletedByQuery[entry.key];
        if (deletedAt != null) {
          if (!entry.value.searchedAt.toUtc().isAfter(deletedAt)) {
            localByQuery.remove(entry.key);
          } else {
            staleTombstones.add(entry.key);
          }
        }
      }

      final dirtyMap = await _readDirtyMapExecutor(txn);
      final dirtyIds = _dirtyTimestampsForProfile(
        dirtyMap,
        SyncTombstone.typeSearchHistory,
        profileId,
      );
      final merged = <String, TimestampedSearchHistoryItem>{};
      if (!pruneMissingBeforeSync) {
        merged.addAll(localByQuery);
      } else {
        for (final entry in localByQuery.entries) {
          if (!entry.value.searchedAt
                  .toUtc()
                  .isBefore(syncStartedAt.toUtc()) ||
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
          staleTombstones.add(q);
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

      for (final entityId in staleTombstones) {
        await _deleteTombstoneExecutor(
          txn,
          entityType: SyncTombstone.typeSearchHistory,
          profileId: profileId,
          entityId: entityId,
        );
      }

      await txn.delete(
        _searchHistoryTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      for (final item in merged.values) {
        await txn.insert(
          _searchHistoryTable,
          {
            'profile_id': profileId,
            'query': item.query,
            'searched_at': item.searchedAt.toUtc().toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  @override
  Future<void> upsertViewerProfile(ViewerProfile profile) async {
    final db = await _getDb();
    await db.transaction((txn) async {
      await txn.insert(
        _profilesTable,
        profile.toDbMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await _deleteTombstoneExecutor(
        txn,
        entityType: SyncTombstone.typeViewerProfile,
        profileId: ViewerProfile.defaultProfileId,
        entityId: profile.id,
      );
    });
  }

  @override
  Future<void> deleteViewerProfile(String profileId) async {
    if (profileId == ViewerProfile.defaultProfileId) {
      throw StateError('Không thể xóa hồ sơ mặc định.');
    }
    final db = await _getDb();
    await db.transaction((txn) async {
      await _upsertTombstoneExecutor(
        txn,
        SyncTombstone(
          entityType: SyncTombstone.typeViewerProfile,
          profileId: ViewerProfile.defaultProfileId,
          entityId: profileId,
          deletedAt: DateTime.now().toUtc(),
        ),
      );
      await txn.delete(
        _profilesTable,
        where: 'id = ?',
        whereArgs: [profileId],
      );
      await txn.delete(
        _watchProgressTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      await txn.delete(
        _watchlistTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      await txn.delete(
        _searchHistoryTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      await txn.delete(
        _collectionsTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      await txn.delete(
        _timestampMomentsTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      await txn.delete(
        _shortsWatchHistoryTable,
        where: 'profile_id = ?',
        whereArgs: [profileId],
      );
      await txn.delete(
        _settingsTable,
        where: 'key = ?',
        whereArgs: [_watchHistoryPausedKey(profileId)],
      );
      await _removeDirtyEntitiesExecutor(
        txn,
        entityType: SyncTombstone.typeWatchProgress,
        profileId: profileId,
      );
      await _removeDirtyEntitiesExecutor(
        txn,
        entityType: SyncTombstone.typeWatchlist,
        profileId: profileId,
      );
      await _removeDirtyEntitiesExecutor(
        txn,
        entityType: SyncTombstone.typeSearchHistory,
        profileId: profileId,
      );
      await _removeDirtyEntitiesExecutor(
        txn,
        entityType: _collectionTombstoneType,
        profileId: profileId,
      );
    });
  }

  @override
  Future<String?> getSetting(String key) async {
    final db = await _getDb();
    final rows = await db.query(
      _settingsTable,
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['value'] as String?;
  }

  @override
  Future<void> setSetting(String key, String value) async {
    final db = await _getDb();
    await db.insert(
      _settingsTable,
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  ContinueWatchingItem _mapWatchProgressRow(Map<String, Object?> row) {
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
      completed: ((row['completed'] as num?)?.toInt() ?? 0) != 0,
      updatedAt: DateTime.parse(row['updated_at'] as String),
    );
  }

  @override
  Future<Map<String, dynamic>> exportBackupPayload() async {
    final db = await _getDb();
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

    final watchlistRows = await db.query(
      _watchlistTable,
      orderBy: 'saved_at DESC',
    );
    final watchlist = <Map<String, dynamic>>[];
    for (final row in watchlistRows) {
      final rawJson = row['payload_json']?.toString();
      if (rawJson == null || rawJson.isEmpty) continue;
      try {
        final decoded = jsonDecode(rawJson);
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          map['savedAt'] = row['saved_at']?.toString();
          map['profileId'] =
              row['profile_id']?.toString() ?? ViewerProfile.defaultProfileId;
          watchlist.add(map);
        }
      } catch (_) {}
    }

    final collectionRows = await db.query(
      _collectionsTable,
      orderBy: 'updated_at DESC',
    );
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final collections = <Map<String, dynamic>>[];
    for (final row in collectionRows) {
      final id = row['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      List<String> slugs = const [];
      final rawSlugs = row['title_slugs_json']?.toString();
      if (rawSlugs != null && rawSlugs.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawSlugs);
          if (decoded is List) {
            slugs = decoded
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty)
                .toList(growable: false);
          }
        } catch (_) {}
      }
      final created =
          DateTime.tryParse(row['created_at']?.toString() ?? '')?.toUtc() ??
              epochZero;
      final updated =
          DateTime.tryParse(row['updated_at']?.toString() ?? '')?.toUtc() ??
              created;
      final col = UserCollection(
        id: id,
        name: row['name']?.toString() ?? '',
        titleSlugs: slugs,
        createdAt: created,
        updatedAt: updated,
      );
      collections.add(<String, dynamic>{
        ...col.toJson(),
        'profileId':
            row['profile_id']?.toString() ?? ViewerProfile.defaultProfileId,
      });
    }

    final historyRows = await db.query(
      _watchProgressTable,
      orderBy: 'updated_at DESC',
    );
    final watchHistory = historyRows.map((row) {
      final item = _mapWatchProgressRow(row);
      return <String, dynamic>{
        ...item.toJson(),
        'profileId':
            row['profile_id']?.toString() ?? ViewerProfile.defaultProfileId,
      };
    }).toList(growable: false);

    final momentRows = await db.query(
      _timestampMomentsTable,
      orderBy: 'created_at DESC',
    );
    final timestampMoments = momentRows.map((row) {
      final moment = TimestampMoment.fromMap(row);
      final map = moment.toJson()..remove('thumbnailPath');
      map['profileId'] =
          row['profile_id']?.toString() ?? ViewerProfile.defaultProfileId;
      return map;
    }).toList(growable: false);

    final shortRows = await db.query(
      _shortsWatchHistoryTable,
      orderBy: 'watched_at DESC',
    );
    final shortsWatchHistory = shortRows.map((row) {
      final entry = ShortWatchHistoryEntry.fromMap(row);
      return <String, dynamic>{
        ...entry.toJson(),
        'profileId':
            row['profile_id']?.toString() ?? ViewerProfile.defaultProfileId,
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

    final db = await _getDb();
    var importedCount = 0;
    final nowUtc = DateTime.now().toUtc();

    await db.transaction((txn) async {
      if (rawSettings is Map && rawSettings.isNotEmpty) {
        final incomingSettings = Map<String, dynamic>.from(rawSettings);
        final existingRows = await txn.query(
          _settingsTable,
          columns: ['value'],
          where: 'key = ?',
          whereArgs: const ['app_settings_v1'],
          limit: 1,
        );
        final mergedSettings = <String, dynamic>{};
        if (existingRows.isNotEmpty) {
          final rawExisting = existingRows.first['value']?.toString();
          if (rawExisting != null && rawExisting.isNotEmpty) {
            try {
              final decoded = jsonDecode(rawExisting);
              if (decoded is Map) {
                mergedSettings.addAll(Map<String, dynamic>.from(decoded));
              }
            } catch (_) {}
          }
        }
        mergedSettings.addAll(incomingSettings);
        final sanitizedSettings = AppSettings.fromJson(mergedSettings).toJson();
        await txn.insert(
          _settingsTable,
          {'key': 'app_settings_v1', 'value': jsonEncode(sanitizedSettings)},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await txn.insert(
          _settingsTable,
          {
            'key': 'settings_updated_at_v1',
            'value': nowUtc.toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        importedCount += 1;
      }

      if (rawWatchlist is List) {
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
          final existingRows = await txn.query(
            _watchlistTable,
            columns: ['saved_at'],
            where: 'profile_id = ? AND title_id = ?',
            whereArgs: [profileId, title.id],
            limit: 1,
          );
          if (existingRows.isNotEmpty) {
            final existingSaved = DateTime.tryParse(
              existingRows.first['saved_at']?.toString() ?? '',
            )?.toUtc();
            if (existingSaved != null && existingSaved.isAfter(savedAt)) {
              continue;
            }
          }
          await txn.insert(
            _watchlistTable,
            {
              'profile_id': profileId,
              'title_id': title.id,
              'slug': title.slug,
              'payload_json': jsonEncode(title.toJson()),
              'saved_at': savedAt.toIso8601String(),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          await _deleteTombstoneExecutor(
            txn,
            entityType: SyncTombstone.typeWatchlist,
            profileId: profileId,
            entityId: title.id,
          );
          await _markDirtyExecutor(
            txn,
            SyncTombstone.typeWatchlist,
            profileId,
            title.id,
          );
          importedCount += 1;
        }
      }

      if (rawCollections is List) {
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
          final existingRows = await txn.query(
            _collectionsTable,
            where: 'profile_id = ? AND id = ?',
            whereArgs: [profileId, incoming.id],
            limit: 1,
          );
          if (existingRows.isNotEmpty) {
            final row = existingRows.first;
            final existingSlugs = <String>[];
            final rawSlugs = row['title_slugs_json']?.toString();
            if (rawSlugs != null && rawSlugs.isNotEmpty) {
              try {
                final decoded = jsonDecode(rawSlugs);
                if (decoded is List) {
                  for (final s in decoded) {
                    final trimmed = s.toString().trim();
                    if (trimmed.isNotEmpty && !existingSlugs.contains(trimmed)) {
                      existingSlugs.add(trimmed);
                    }
                  }
                }
              } catch (_) {}
            }
            final existingUpdated = DateTime.tryParse(
              row['updated_at']?.toString() ?? '',
            )?.toUtc();
            final unionSlugs = <String>[...existingSlugs];
            for (final s in incoming.titleSlugs) {
              if (!unionSlugs.contains(s)) {
                unionSlugs.add(s);
              }
            }
            if (existingUpdated != null &&
                existingUpdated.isAfter(incoming.updatedAt.toUtc())) {
              mergedCol = UserCollection(
                id: incoming.id,
                name: row['name']?.toString() ?? incoming.name,
                titleSlugs: unionSlugs,
                createdAt: DateTime.tryParse(
                      row['created_at']?.toString() ?? '',
                    )?.toUtc() ??
                    incoming.createdAt,
                updatedAt: existingUpdated,
              );
            } else {
              mergedCol = incoming.copyWith(titleSlugs: unionSlugs);
            }
          }
          await txn.insert(
            _collectionsTable,
            {
              'profile_id': profileId,
              'id': mergedCol.id,
              'name': mergedCol.name,
              'title_slugs_json': jsonEncode(mergedCol.titleSlugs),
              'created_at': mergedCol.createdAt.toUtc().toIso8601String(),
              'updated_at': mergedCol.updatedAt.toUtc().toIso8601String(),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          await _deleteTombstoneExecutor(
            txn,
            entityType: _collectionTombstoneType,
            profileId: profileId,
            entityId: mergedCol.id,
          );
          await _markDirtyExecutor(
            txn,
            _collectionTombstoneType,
            profileId,
            mergedCol.id,
          );
          importedCount += 1;
        }
      }

      if (rawWatchHistory is List) {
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
          final existingRows = await txn.query(
            _watchProgressTable,
            where: 'profile_id = ? AND episode_id = ?',
            whereArgs: [profileId, incoming.episodeId],
            limit: 1,
          );
          if (existingRows.isNotEmpty) {
            final existing = _mapWatchProgressRow(existingRows.first);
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
              title:
                  winner.title.trim().isNotEmpty ? winner.title : other.title,
              episodeTitle: winner.episodeTitle.trim().isNotEmpty
                  ? winner.episodeTitle
                  : other.episodeTitle,
              posterUrl: winner.posterUrl ?? other.posterUrl,
              backdropUrl: winner.backdropUrl ?? other.backdropUrl,
              posterAspect: winner.posterAspect ?? other.posterAspect,
              durationSeconds: bestDuration,
            );
          }
          await txn.insert(
            _watchProgressTable,
            {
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
              'completed': mergedItem.completed ? 1 : 0,
              'updated_at': mergedItem.updatedAt.toUtc().toIso8601String(),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          await _deleteTombstoneExecutor(
            txn,
            entityType: SyncTombstone.typeWatchProgress,
            profileId: profileId,
            entityId: mergedItem.episodeId,
          );
          await _markDirtyExecutor(
            txn,
            SyncTombstone.typeWatchProgress,
            profileId,
            mergedItem.episodeId,
          );
          importedCount += 1;
        }
      }

      if (rawTimestampMoments is List) {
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
          String? preservedThumb;
          final existingRows = await txn.query(
            _timestampMomentsTable,
            columns: ['profile_id', 'created_at', 'thumbnail_path'],
            where: 'id = ?',
            whereArgs: [incoming.id],
            limit: 1,
          );
          if (existingRows.isNotEmpty) {
            final existingRow = existingRows.first;
            final existingCreated = DateTime.tryParse(
              existingRow['created_at']?.toString() ?? '',
            )?.toUtc();
            if (existingCreated != null &&
                existingCreated.isAfter(incoming.createdAt.toUtc())) {
              continue;
            }
            if (existingRow['profile_id']?.toString() == profileId) {
              final existingThumb =
                  existingRow['thumbnail_path']?.toString().trim();
              if (existingThumb != null && existingThumb.isNotEmpty) {
                preservedThumb = existingThumb;
              }
            }
          }
          await txn.insert(
            _timestampMomentsTable,
            {
              ...incoming.toMap(),
              'profile_id': profileId,
              'thumbnail_path': preservedThumb,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          importedCount += 1;
        }
      }

      if (rawShortsWatchHistory is List) {
        final affectedProfiles = <String>{};
        for (final entry in rawShortsWatchHistory) {
          if (entry is! Map) continue;
          final map = Map<String, dynamic>.from(entry);
          final profileId = _normalizeProfileId(
            (map['profileId'] ?? map['profile_id'])?.toString(),
          );
          final incoming = ShortWatchHistoryEntry.fromJson(map);
          if (incoming.shortId.isEmpty) continue;
          final existingRows = await txn.query(
            _shortsWatchHistoryTable,
            columns: ['watched_at'],
            where: 'profile_id = ? AND short_id = ?',
            whereArgs: [profileId, incoming.shortId],
            limit: 1,
          );
          if (existingRows.isNotEmpty) {
            final existingWatched = DateTime.tryParse(
              existingRows.first['watched_at']?.toString() ?? '',
            )?.toUtc();
            if (existingWatched != null &&
                existingWatched.isAfter(incoming.watchedAt.toUtc())) {
              continue;
            }
          }
          await txn.insert(
            _shortsWatchHistoryTable,
            {
              ...incoming.toMap(),
              'profile_id': profileId,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          affectedProfiles.add(profileId);
          importedCount += 1;
        }
        for (final profileId in affectedProfiles) {
          await _pruneShortWatchHistoryExecutor(txn, profileId);
        }
      }
    });

    return importedCount;
  }

  String _normalizeProfileId(String? profileId) {
    final trimmed = profileId?.trim();
    return (trimmed != null && trimmed.isNotEmpty)
        ? trimmed
        : ViewerProfile.defaultProfileId;
  }

  Future<void> _pruneShortWatchHistoryExecutor(
    DatabaseExecutor executor,
    String profileId,
  ) async {
    await executor.rawDelete(
      '''
      DELETE FROM $_shortsWatchHistoryTable
      WHERE profile_id = ?
        AND short_id NOT IN (
          SELECT short_id FROM $_shortsWatchHistoryTable
          WHERE profile_id = ?
          ORDER BY watched_at DESC, short_id DESC
          LIMIT ?
        )
      ''',
      [profileId, profileId, LocalOfflineStore.maxShortWatchHistoryPerProfile],
    );
  }

  @override
  Future<List<TimestampMoment>> listTimestampMoments({
    String? episodeId,
    String? titleSlug,
    int limit = 100,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    if (limit <= 0) return const [];
    final db = await _getDb();
    final resolvedProfileId = _normalizeProfileId(profileId);
    final cleanEpisodeId = episodeId?.trim();
    final cleanTitleSlug = titleSlug?.trim();
    final whereParts = <String>['profile_id = ?'];
    final whereArgs = <Object?>[resolvedProfileId];
    if (cleanEpisodeId != null && cleanEpisodeId.isNotEmpty) {
      whereParts.add('episode_id = ?');
      whereArgs.add(cleanEpisodeId);
    }
    if (cleanTitleSlug != null && cleanTitleSlug.isNotEmpty) {
      whereParts.add('title_slug = ?');
      whereArgs.add(cleanTitleSlug);
    }
    final orderBy = (cleanEpisodeId != null && cleanEpisodeId.isNotEmpty)
        ? 'position_seconds ASC, created_at DESC'
        : 'created_at DESC';
    final rows = await db.query(
      _timestampMomentsTable,
      where: whereParts.join(' AND '),
      whereArgs: whereArgs,
      orderBy: orderBy,
      limit: limit,
    );
    return rows.map(TimestampMoment.fromMap).toList(growable: false);
  }

  @override
  Future<void> upsertTimestampMoment(
    TimestampMoment moment, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    if (moment.id.trim().isEmpty || moment.episodeId.trim().isEmpty) return;
    final db = await _getDb();
    final resolvedProfileId = _normalizeProfileId(profileId);
    await db.insert(
      _timestampMomentsTable,
      {
        ...moment.toMap(),
        'profile_id': resolvedProfileId,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<void> deleteTimestampMoment(
    String id, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final cleanId = id.trim();
    if (cleanId.isEmpty) return;
    final db = await _getDb();
    final resolvedProfileId = _normalizeProfileId(profileId);
    await db.delete(
      _timestampMomentsTable,
      where: 'id = ? AND profile_id = ?',
      whereArgs: [cleanId, resolvedProfileId],
    );
  }

  @override
  Future<String?> getTimestampMomentThumbnailPath(
    String id, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final cleanId = id.trim();
    if (cleanId.isEmpty) return null;
    final db = await _getDb();
    final resolvedProfileId = _normalizeProfileId(profileId);
    final rows = await db.query(
      _timestampMomentsTable,
      columns: ['thumbnail_path'],
      where: 'id = ? AND profile_id = ?',
      whereArgs: [cleanId, resolvedProfileId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final raw = rows.first['thumbnail_path']?.toString().trim();
    return (raw != null && raw.isNotEmpty) ? raw : null;
  }

  @override
  Future<List<String>> listMomentThumbnailPaths({
    String? profileId,
  }) async {
    final db = await _getDb();
    final cleanProfile = profileId?.trim();
    final rows = await db.query(
      _timestampMomentsTable,
      columns: ['thumbnail_path'],
      where: (cleanProfile != null && cleanProfile.isNotEmpty)
          ? 'profile_id = ? AND thumbnail_path IS NOT NULL'
          : 'thumbnail_path IS NOT NULL',
      whereArgs: (cleanProfile != null && cleanProfile.isNotEmpty)
          ? [cleanProfile]
          : null,
    );
    final paths = <String>{};
    for (final row in rows) {
      final raw = row['thumbnail_path']?.toString().trim();
      if (raw != null && raw.isNotEmpty) {
        paths.add(raw);
      }
    }
    return paths.toList(growable: false);
  }

  @override
  Future<void> deleteMomentThumbnailFiles(Iterable<String> paths) async {
    for (final raw in paths) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      try {
        final file = File(trimmed);
        if (await file.exists()) {
          await file.delete();
        }
      } catch (_) {}
    }
  }

  @override
  Future<List<ShortWatchHistoryEntry>> listShortWatchHistory({
    int limit = 60,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    if (limit <= 0) return const [];
    final db = await _getDb();
    final resolvedProfileId = _normalizeProfileId(profileId);
    final rows = await db.query(
      _shortsWatchHistoryTable,
      where: 'profile_id = ?',
      whereArgs: [resolvedProfileId],
      orderBy: 'watched_at DESC',
      limit: limit,
    );
    return rows.map(ShortWatchHistoryEntry.fromMap).toList(growable: false);
  }

  @override
  Future<void> upsertShortWatchHistory(
    ShortWatchHistoryEntry entry, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    if (entry.shortId.trim().isEmpty) return;
    final db = await _getDb();
    final resolvedProfileId = _normalizeProfileId(profileId);
    await db.transaction((txn) async {
      await txn.insert(
        _shortsWatchHistoryTable,
        {
          ...entry.toMap(),
          'profile_id': resolvedProfileId,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await _pruneShortWatchHistoryExecutor(txn, resolvedProfileId);
    });
  }

  @override
  Future<void> clearShortWatchHistory({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    final resolvedProfileId = _normalizeProfileId(profileId);
    await db.delete(
      _shortsWatchHistoryTable,
      where: 'profile_id = ?',
      whereArgs: [resolvedProfileId],
    );
  }

  @override
  Future<void> close() async {
    _closed = true;
    _openGeneration += 1;
    final pending = _openFuture;
    _openFuture = null;
    if (!_isInMemory && pending != null) {
      try {
        await pending;
      } catch (_) {}
    }
    final db = _database;
    _database = null;
    if (db != null && db.isOpen) {
      if (!_isInMemory) {
        try {
          await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE);');
        } catch (_) {}
      }
      await db.close();
    }
  }
}
