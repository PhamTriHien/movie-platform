import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import '../../domain/models/offline_models.dart';
import '../../domain/models/title_models.dart';
import '../../domain/models/viewer_profile.dart';

class LocalOfflineDb {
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
  static const _dbFileName = 'movie_offline_vault.db';

  final DatabaseFactory? _databaseFactory;
  final String? _databasePathOverride;
  Database? _database;

  Future<Database> _getDb() async {
    if (_database != null && _database!.isOpen) {
      return _database!;
    }

    final dbPath = _databasePathOverride ?? await _resolveDefaultDbPath();
    final factory = _databaseFactory ?? databaseFactory;

    _database = await factory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 5,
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
              created_at TEXT NOT NULL
            )
          ''');
          await db.execute(
            'CREATE INDEX idx_offline_episode_id ON $_tableName(episode_id)',
          );
          await _createV5UserTables(db);
          await _createV3Tables(db);
          await _createV5ProfilesTable(db);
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
        },
      ),
    );
    return _database!;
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
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_profilesTable (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        avatar_color_hex INTEGER NOT NULL,
        is_kids INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL
      )
    ''');
    await db.insert(
      _profilesTable,
      {
        'id': ViewerProfile.defaultProfileId,
        'name': 'Chính',
        'avatar_color_hex': 0xFFEAB308,
        'is_kids': 0,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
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

  Future<void> upsertDownload(LocalOfflineRecord record) async {
    final db = await _getDb();
    await db.insert(
      _tableName,
      record.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<LocalOfflineRecord>> listDownloads() async {
    final db = await _getDb();
    final rows = await db.query(
      _tableName,
      orderBy: 'created_at DESC',
    );
    return rows.map(LocalOfflineRecord.fromDbMap).toList(growable: false);
  }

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

  Future<void> deleteDownload(String id) async {
    final db = await _getDb();
    await db.delete(
      _tableName,
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> upsertWatchProgress(
    ContinueWatchingItem item, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    await db.insert(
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
        'position_seconds': item.positionSeconds,
        'duration_seconds': item.durationSeconds,
        'completed': item.completed ? 1 : 0,
        'updated_at': item.updatedAt.toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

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

  Future<void> deleteWatchProgress(
    String episodeId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    await db.delete(
      _watchProgressTable,
      where: 'profile_id = ? AND episode_id = ?',
      whereArgs: [profileId, episodeId],
    );
  }

  Future<void> upsertWatchlist(
    TitleSummary title, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    await db.insert(
      _watchlistTable,
      {
        'profile_id': profileId,
        'title_id': title.id,
        'slug': title.slug,
        'payload_json': jsonEncode(title.toJson()),
        'saved_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> removeWatchlist(
    String titleId, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    await db.delete(
      _watchlistTable,
      where: 'profile_id = ? AND title_id = ?',
      whereArgs: [profileId, titleId],
    );
  }

  Future<List<TitleSummary>> listWatchlist({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    final rows = await db.query(
      _watchlistTable,
      where: 'profile_id = ?',
      whereArgs: [profileId],
      orderBy: 'saved_at DESC',
    );
    final result = <TitleSummary>[];
    for (final row in rows) {
      final rawJson = row['payload_json'] as String?;
      if (rawJson == null || rawJson.isEmpty) continue;
      try {
        final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
        result.add(TitleSummary.fromJson(decoded));
      } catch (_) {}
    }
    return result;
  }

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

  Future<void> addSearchQuery(
    String query, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final normalized = query.trim();
    if (normalized.isEmpty) return;
    final db = await _getDb();
    await db.insert(
      _searchHistoryTable,
      {
        'profile_id': profileId,
        'query': normalized,
        'searched_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<String>> listSearchHistory({
    int limit = 12,
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    final rows = await db.query(
      _searchHistoryTable,
      columns: ['query'],
      where: 'profile_id = ?',
      whereArgs: [profileId],
      orderBy: 'searched_at DESC',
      limit: limit,
    );
    return rows
        .map((row) => row['query'] as String)
        .toList(growable: false);
  }

  Future<void> deleteSearchQuery(
    String query, {
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final normalized = query.trim();
    if (normalized.isEmpty) return;
    final db = await _getDb();
    await db.delete(
      _searchHistoryTable,
      where: 'profile_id = ? AND query = ?',
      whereArgs: [profileId, normalized],
    );
  }

  Future<void> clearSearchHistory({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    await db.delete(
      _searchHistoryTable,
      where: 'profile_id = ?',
      whereArgs: [profileId],
    );
  }

  Future<void> clearAllWatchProgress({
    String profileId = ViewerProfile.defaultProfileId,
  }) async {
    final db = await _getDb();
    await db.delete(
      _watchProgressTable,
      where: 'profile_id = ?',
      whereArgs: [profileId],
    );
  }

  Future<List<ViewerProfile>> listViewerProfiles() async {
    final db = await _getDb();
    final rows = await db.query(
      _profilesTable,
      orderBy: 'created_at ASC',
    );
    if (rows.isEmpty) {
      final fallback = ViewerProfile(
        id: ViewerProfile.defaultProfileId,
        name: 'Chính',
        avatarColorHex: 0xFFEAB308,
        isKids: false,
        createdAt: DateTime.now().toUtc(),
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

  Future<void> clearUserSyncData() async {
    final db = await _getDb();
    await db.transaction((txn) async {
      await txn.delete(_watchProgressTable);
      await txn.delete(_watchlistTable);
      await txn.delete(_searchHistoryTable);
      await txn.delete(_profilesTable);
      await txn.delete(
        _settingsTable,
        where: 'key IN (?, ?, ?)',
        whereArgs: const [
          'app_settings_v1',
          'active_viewer_profile_id_v1',
          'settings_updated_at_v1',
        ],
      );
    });
  }

  Future<void> replaceViewerProfiles(List<ViewerProfile> profiles) async {
    final db = await _getDb();
    final nextProfiles = profiles.isNotEmpty
        ? profiles
        : [
            ViewerProfile(
              id: ViewerProfile.defaultProfileId,
              name: 'Chính',
              avatarColorHex: 0xFFEAB308,
              isKids: false,
              createdAt: DateTime.now().toUtc(),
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

  Future<void> upsertViewerProfile(ViewerProfile profile) async {
    final db = await _getDb();
    await db.insert(
      _profilesTable,
      profile.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteViewerProfile(String profileId) async {
    if (profileId == ViewerProfile.defaultProfileId) {
      throw StateError('Không thể xóa hồ sơ mặc định.');
    }
    final db = await _getDb();
    await db.transaction((txn) async {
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
    });
  }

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
      positionSeconds: (row['position_seconds'] as num).toInt(),
      durationSeconds: (row['duration_seconds'] as num).toInt(),
      completed: ((row['completed'] as num?)?.toInt() ?? 0) != 0,
      updatedAt: DateTime.parse(row['updated_at'] as String),
    );
  }

  Future<void> close() async {
    if (_database != null && _database!.isOpen) {
      await _database!.close();
    }
    _database = null;
  }
}
