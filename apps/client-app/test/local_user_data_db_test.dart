import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:movie_client_app/data/repositories/profile_repository.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/data/services/secure_key_value_store.dart';
import 'package:movie_client_app/domain/models/app_settings.dart';
import 'package:movie_client_app/domain/models/offline_models.dart';
import 'package:movie_client_app/domain/models/playback_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/models/user_collection.dart';
import 'package:movie_client_app/domain/models/viewer_profile.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _InMemoryProfilePinStore implements SecureKeyValueStore {
  final Map<String, String> _data = {};

  @override
  Future<void> delete({required String key}) async => _data.remove(key);

  @override
  Future<String?> read({required String key}) async => _data[key];

  @override
  Future<void> write({required String key, required String? value}) async {
    if (value == null) {
      _data.remove(key);
    } else {
      _data[key] = value;
    }
  }
}

void main() {
  sqfliteFfiInit();

  group('LocalOfflineDb v2', () {
    late Directory tempDir;
    late String dbPath;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('local_user_data_db_');
      dbPath = p.join(tempDir.path, 'vault.db');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('migrates v1 database to v2 preserving existing offline downloads',
        () async {
      final v1Db = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE offline_downloads (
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
                drm_license_url TEXT,
                drm_token TEXT,
                offline_key_set_id TEXT,
                created_at TEXT NOT NULL
              )
            ''');
          },
        ),
      );

      await v1Db.insert('offline_downloads', {
        'id': 'dl-1',
        'episode_id': 'ep-1',
        'title_slug': 'phim-1',
        'title_name': 'Phim 1',
        'episode_title': 'Tập 1',
        'poster_url': null,
        'local_manifest_path': '/tmp/playlist.m3u8',
        'drm_mode': 'desktop_aes256',
        'license_expires_at': DateTime.utc(2030, 1, 1).toIso8601String(),
        'status': 'active',
        'progress_percent': 100,
        'drm_license_url': null,
        'drm_token': null,
        'offline_key_set_id': null,
        'created_at': DateTime.utc(2026, 1, 1).toIso8601String(),
      });
      await v1Db.close();

      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: dbPath,
      );
      addTearDown(db.close);

      final downloads = await db.listDownloads();
      expect(downloads, hasLength(1));
      expect(downloads.single.id, 'dl-1');

      await db.addSearchQuery('hành động');
      expect(await db.listSearchHistory(), ['hành động']);
    });

    test('CRUD for local_watch_progress', () async {
      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: dbPath,
      );
      addTearDown(db.close);

      final older = ContinueWatchingItem(
        episodeId: 'ep-1',
        titleId: 'title-1',
        titleSlug: 'phim-bo',
        episodeSlug: 'tap-1',
        title: 'Phim Bộ',
        episodeTitle: 'Tập 1',
        posterUrl: 'https://cdn.example.com/p1.jpg',
        positionSeconds: 120,
        durationSeconds: 1200,
        completed: false,
        updatedAt: DateTime.utc(2026, 5, 1, 10, 0),
      );
      final newer = ContinueWatchingItem(
        episodeId: 'ep-2',
        titleId: 'title-1',
        titleSlug: 'phim-bo',
        episodeSlug: 'tap-2',
        title: 'Phim Bộ',
        episodeTitle: 'Tập 2',
        posterUrl: 'https://cdn.example.com/p1.jpg',
        positionSeconds: 300,
        durationSeconds: 1200,
        completed: false,
        updatedAt: DateTime.utc(2026, 5, 2, 10, 0),
      );
      final completed = ContinueWatchingItem(
        episodeId: 'ep-3',
        titleId: 'title-2',
        titleSlug: 'phim-le',
        episodeSlug: 'full',
        title: 'Phim Lẻ',
        episodeTitle: 'Full',
        positionSeconds: 5000,
        durationSeconds: 5000,
        completed: true,
        updatedAt: DateTime.utc(2026, 5, 3, 10, 0),
      );

      await db.upsertWatchProgress(older);
      await db.upsertWatchProgress(newer);
      await db.upsertWatchProgress(completed);

      final continueList = await db.listContinueWatching();
      expect(continueList.map((e) => e.episodeId), ['ep-2', 'ep-1']);

      final byEp = await db.getWatchProgressByEpisode('ep-1');
      expect(byEp, isNotNull);
      expect(byEp!.positionSeconds, 120);

      final latestByTitle = await db.getLatestWatchProgressByTitle('phim-bo');
      expect(latestByTitle?.episodeId, 'ep-2');

      await db.deleteWatchProgress('ep-2');
      final afterDelete = await db.listContinueWatching();
      expect(afterDelete.map((e) => e.episodeId), ['ep-1']);
    });

    test('CRUD for local_watchlist', () async {
      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: dbPath,
      );
      addTearDown(db.close);

      const t1 = TitleSummary(
        id: 't-1',
        slug: 'dao-hai-tac',
        type: TitleType.series,
        title: 'Đảo Hải Tặc',
        releaseYear: 1999,
        rating: 8.9,
        genres: [Genre(id: 'g1', slug: 'phieu-luu', name: 'Phiêu lưu')],
      );
      const t2 = TitleSummary(
        id: 't-2',
        slug: 'mai',
        type: TitleType.movie,
        title: 'Mai',
        releaseYear: 2024,
        genres: [],
      );

      await db.upsertWatchlist(t1);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await db.upsertWatchlist(t2);

      expect(await db.isInWatchlist('t-1'), isTrue);
      expect(await db.isInWatchlist('missing'), isFalse);

      final list = await db.listWatchlist();
      expect(list.map((e) => e.id), ['t-2', 't-1']);
      expect(list.last.rating, 8.9);

      await db.removeWatchlist('t-2');
      expect(await db.isInWatchlist('t-2'), isFalse);
      expect((await db.listWatchlist()).map((e) => e.id), ['t-1']);
    });

    test('CRUD for local_search_history', () async {
      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: dbPath,
      );
      addTearDown(db.close);

      await db.addSearchQuery('  ');
      await db.addSearchQuery('phim hài');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await db.addSearchQuery('hành động');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await db.addSearchQuery('phim hài');

      expect(await db.listSearchHistory(), ['phim hài', 'hành động']);
      expect(await db.listSearchHistory(limit: 1), ['phim hài']);

      await db.deleteSearchQuery('phim hài');
      expect(await db.listSearchHistory(), ['hành động']);

      await db.clearSearchHistory();
      expect(await db.listSearchHistory(), isEmpty);
    });

    test('migrates v3 database to v4 adding stream_type column', () async {
      final v3Db = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 3,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE offline_downloads (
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
                drm_license_url TEXT,
                drm_token TEXT,
                offline_key_set_id TEXT,
                created_at TEXT NOT NULL
              )
            ''');
            await db.execute('''
              CREATE TABLE local_watch_progress (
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
            await db.execute('''
              CREATE TABLE local_watchlist (
                title_id TEXT PRIMARY KEY,
                slug TEXT NOT NULL,
                payload_json TEXT NOT NULL,
                saved_at TEXT NOT NULL
              )
            ''');
            await db.execute('''
              CREATE TABLE local_search_history (
                query TEXT PRIMARY KEY,
                searched_at TEXT NOT NULL
              )
            ''');
            await db.execute('''
              CREATE TABLE app_settings (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
              )
            ''');
          },
        ),
      );

      await v3Db.insert('offline_downloads', {
        'id': 'dl-v3',
        'episode_id': 'ep-v3',
        'title_slug': 'phim-v3',
        'title_name': 'Phim V3',
        'episode_title': 'Tập 1',
        'poster_url': null,
        'local_manifest_path': '/tmp/playlist.m3u8',
        'drm_mode': 'desktop_aes256',
        'license_expires_at': DateTime.utc(2030, 1, 1).toIso8601String(),
        'status': 'active',
        'progress_percent': 100,
        'drm_license_url': null,
        'drm_token': null,
        'offline_key_set_id': null,
        'created_at': DateTime.utc(2026, 2, 1).toIso8601String(),
      });
      await v3Db.close();

      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: dbPath,
      );
      addTearDown(db.close);

      final items = await db.listDownloads();
      expect(items, hasLength(1));
      expect(items.single.id, 'dl-v3');
      expect(items.single.streamType, 'hls');

      await db.upsertDownload(
        LocalOfflineRecord(
          id: 'dl-v4-dash',
          episodeId: 'ep-v4',
          titleSlug: 'phim-v4',
          titleName: 'Phim V4',
          episodeTitle: 'Tập 2',
          localManifestPath: 'https://cdn.example.com/stream.mpd',
          drmMode: OfflineDrmMode.widevineOffline,
          licenseExpiresAt: DateTime.utc(2030, 1, 1),
          status: OfflineDownloadStatus.active,
          progressPercent: 100,
          streamType: 'dash',
          createdAt: DateTime.utc(2026, 3, 1),
        ),
      );

      final dashRecord = await db.getById('dl-v4-dash');
      expect(dashRecord, isNotNull);
      expect(dashRecord!.streamType, 'dash');
    });

    test(
        'migrates v4 to v5, isolates data per viewer profile, enforces Kids PIN, and filters kids-safe titles',
        () async {
      final v4Db = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 4,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE offline_downloads (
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
            await db.execute('''
              CREATE TABLE local_watch_progress (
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
            await db.execute('''
              CREATE TABLE local_watchlist (
                title_id TEXT PRIMARY KEY,
                slug TEXT NOT NULL,
                payload_json TEXT NOT NULL,
                saved_at TEXT NOT NULL
              )
            ''');
            await db.execute('''
              CREATE TABLE local_search_history (
                query TEXT PRIMARY KEY,
                searched_at TEXT NOT NULL
              )
            ''');
            await db.execute('''
              CREATE TABLE app_settings (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
              )
            ''');
          },
        ),
      );
      await v4Db.insert('local_search_history', {
        'query': 'phim cũ v4',
        'searched_at': DateTime.utc(2026, 6, 1).toIso8601String(),
      });
      await v4Db.close();

      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: dbPath,
      );
      addTearDown(db.close);

      final profileRepo = ProfileRepository(
        localDb: db,
        secureStore: _InMemoryProfilePinStore(),
      );
      await profileRepo.load();

      expect(profileRepo.profiles.single.id, ViewerProfile.defaultProfileId);
      expect(await db.listSearchHistory(), ['phim cũ v4']);

      final kidsProfile = await profileRepo.createProfile(
        name: 'Bé Na',
        isKids: true,
        avatarColorHex: 0xFF38BDF8,
      );
      await profileRepo.setKidsPin('2468');
      await profileRepo.switchProfile(kidsProfile.id);
      expect(profileRepo.isKidsMode, isTrue);

      await db.addSearchQuery('hoạt hình doraemon', profileId: kidsProfile.id);
      expect(
        await db.listSearchHistory(profileId: kidsProfile.id),
        ['hoạt hình doraemon'],
      );
      expect(
        await db.listSearchHistory(profileId: ViewerProfile.defaultProfileId),
        ['phim cũ v4'],
      );

      await expectLater(
        profileRepo.switchProfile(ViewerProfile.defaultProfileId, pin: '0000'),
        throwsStateError,
      );
      await profileRepo.switchProfile(
        ViewerProfile.defaultProfileId,
        pin: '2468',
      );
      expect(profileRepo.isKidsMode, isFalse);

      const kidsMovie = TitleSummary(
        id: 'k-1',
        slug: 'doraemon',
        type: TitleType.movie,
        title: 'Doraemon',
        genres: [Genre(id: 'g-1', slug: 'hoat-hinh', name: 'Hoạt Hình')],
      );
      const horrorMovie = TitleSummary(
        id: 'h-1',
        slug: 'am-anh-kinh-hoang',
        type: TitleType.movie,
        title: 'Ám Ảnh Kinh Hoàng',
        ageRating: '18+',
        genres: [Genre(id: 'g-2', slug: 'kinh-di', name: 'Kinh Dị')],
      );
      expect(isKidsSafeTitle(kidsMovie), isTrue);
      expect(isKidsSafeTitle(horrorMovie), isFalse);
    });

    test(
      'enables SQLite WAL + busy_timeout, serializes concurrent startup opens, and migrates v8 to v9 with subtitle columns',
      () async {
        final v8Db = await databaseFactoryFfi.openDatabase(
          dbPath,
          options: OpenDatabaseOptions(
            version: 8,
            onCreate: (db, version) async {
              await db.execute('''
                CREATE TABLE offline_downloads (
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
              await db.execute('''
                CREATE TABLE app_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)
              ''');
              await db.execute('''
                CREATE TABLE viewer_profiles (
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
              await db.execute('''
                CREATE TABLE local_watch_progress (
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
              await db.execute('''
                CREATE TABLE local_watchlist (
                  profile_id TEXT NOT NULL DEFAULT 'default',
                  title_id TEXT NOT NULL,
                  slug TEXT NOT NULL,
                  payload_json TEXT NOT NULL,
                  saved_at TEXT NOT NULL,
                  PRIMARY KEY (profile_id, title_id)
                )
              ''');
              await db.execute('''
                CREATE TABLE local_search_history (
                  profile_id TEXT NOT NULL DEFAULT 'default',
                  query TEXT NOT NULL,
                  searched_at TEXT NOT NULL,
                  PRIMARY KEY (profile_id, query)
                )
              ''');
              await db.execute('''
                CREATE TABLE sync_tombstones (
                  entity_type TEXT NOT NULL,
                  profile_id TEXT NOT NULL DEFAULT 'default',
                  entity_id TEXT NOT NULL,
                  deleted_at TEXT NOT NULL,
                  PRIMARY KEY (entity_type, profile_id, entity_id)
                )
              ''');
              await db.execute('''
                CREATE TABLE user_collections (
                  profile_id TEXT NOT NULL DEFAULT 'default',
                  id TEXT NOT NULL,
                  name TEXT NOT NULL,
                  title_slugs_json TEXT NOT NULL,
                  created_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL,
                  PRIMARY KEY (profile_id, id)
                )
              ''');
            },
          ),
        );
        await v8Db.close();

        final LocalOfflineStore store = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: dbPath,
        );
        addTearDown(store.close);

        await Future.wait([
          store.listDownloads(),
          store.listWatchlist(),
          store.listCollections(),
          store.getSetting('app_settings_v1'),
        ]);

        await store.upsertDownload(
          LocalOfflineRecord(
            id: 'dl-v9',
            episodeId: 'ep-v9',
            titleSlug: 'phim-v9',
            titleName: 'Phim V9',
            episodeTitle: 'Tập 1',
            localManifestPath: '/vault/ep-v9/playlist.m3u8',
            drmMode: OfflineDrmMode.desktopAes256,
            licenseExpiresAt: DateTime.utc(2030, 1, 1),
            status: OfflineDownloadStatus.active,
            progressPercent: 100,
            localSubtitlePath: '/vault/ep-v9/subtitle_vi.vtt',
            subtitleLanguage: 'vi',
            subtitleLabel: 'Tiếng Việt',
            createdAt: DateTime.utc(2026, 6, 1),
          ),
        );

        final saved = await store.getById('dl-v9');
        expect(saved, isNotNull);
        expect(saved!.localSubtitlePath, '/vault/ep-v9/subtitle_vi.vtt');
        expect(saved.subtitleLanguage, 'vi');
        expect(saved.subtitleLabel, 'Tiếng Việt');

        await store.close();
        final rawDb = await databaseFactoryFfi.openDatabase(dbPath);
        addTearDown(rawDb.close);
        final journalRows = await rawDb.rawQuery('PRAGMA journal_mode;');
        expect(
          journalRows.first.values.first.toString().toLowerCase(),
          'wal',
        );
      },
    );

    test(
      'exportBackupPayload and importBackupPayload validate schema and merge data cleanly',
      () async {
        final sourceDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: p.join(tempDir.path, 'backup_source.db'),
        );
        addTearDown(sourceDb.close);

        await sourceDb.setSetting(
          'app_settings_v1',
          '{"themeMode":"oled","playbackSpeed":1.25}',
        );
        await sourceDb.upsertWatchlist(
          const TitleSummary(
            id: 't-bak-1',
            slug: 'phim-sao-luu',
            type: TitleType.movie,
            title: 'Phim Sao Lưu',
            genres: [],
          ),
          savedAt: DateTime.utc(2026, 7, 1, 12, 0),
        );
        await sourceDb.upsertCollection(
          UserCollection(
            id: 'col-bak-1',
            name: 'Yêu thích',
            titleSlugs: const ['phim-sao-luu', 'phim-khac'],
            createdAt: DateTime.utc(2026, 7, 1, 10, 0),
            updatedAt: DateTime.utc(2026, 7, 2, 10, 0),
          ),
        );
        await sourceDb.upsertWatchProgress(
          ContinueWatchingItem(
            episodeId: 'ep-bak-1',
            titleId: 't-bak-1',
            titleSlug: 'phim-sao-luu',
            episodeSlug: 'full',
            title: 'Phim Sao Lưu',
            episodeTitle: 'Full',
            positionSeconds: 900,
            durationSeconds: 3600,
            completed: false,
            updatedAt: DateTime.utc(2026, 7, 3, 8, 0),
          ),
        );

        final payload = await sourceDb.exportBackupPayload();
        expect(payload['version'], 2);
        expect(payload['exportedAt'], isA<String>());
        expect((payload['settings'] as Map)['themeMode'], 'oled');
        expect(payload['watchlist'], hasLength(1));
        expect(payload['collections'], hasLength(1));
        expect(payload['watchHistory'], hasLength(1));

        final targetDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: p.join(tempDir.path, 'backup_target.db'),
        );
        addTearDown(targetDb.close);

        await targetDb.upsertCollection(
          UserCollection(
            id: 'col-bak-1',
            name: 'Cũ',
            titleSlugs: const ['phim-cu'],
            createdAt: DateTime.utc(2026, 6, 1),
            updatedAt: DateTime.utc(2026, 6, 2),
          ),
        );

        await expectLater(
          targetDb.importBackupPayload({'version': 99}),
          throwsFormatException,
        );
        await expectLater(
          targetDb.importBackupPayload({'version': 1, 'watchlist': 'invalid'}),
          throwsFormatException,
        );

        final importedCount = await targetDb.importBackupPayload(payload);
        expect(importedCount, 4);

        final restoredWatchlist = await targetDb.listWatchlist();
        expect(restoredWatchlist.map((t) => t.id), ['t-bak-1']);

        final restoredCollections = await targetDb.listCollections();
        expect(restoredCollections, hasLength(1));
        expect(restoredCollections.first.name, 'Yêu thích');
        expect(
          restoredCollections.first.titleSlugs,
          containsAll(['phim-cu', 'phim-sao-luu', 'phim-khac']),
        );

        final restoredHistory = await targetDb.listWatchHistory();
        expect(restoredHistory, hasLength(1));
        expect(restoredHistory.first.positionSeconds, 900);
        expect(restoredHistory.first.durationSeconds, 3600);
      },
    );

    test(
      'migrates v9 database to v10 with timestamp_moments and shorts_watch_history and supports CRUD',
      () async {
        final v9Db = await databaseFactoryFfi.openDatabase(
          dbPath,
          options: OpenDatabaseOptions(
            version: 9,
            onCreate: (db, version) async {
              await db.execute('''
                CREATE TABLE offline_downloads (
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
              await db.execute('''
                CREATE TABLE app_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)
              ''');
              await db.execute('''
                CREATE TABLE viewer_profiles (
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
              await db.execute('''
                CREATE TABLE local_watch_progress (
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
              await db.execute('''
                CREATE TABLE local_watchlist (
                  profile_id TEXT NOT NULL DEFAULT 'default',
                  title_id TEXT NOT NULL,
                  slug TEXT NOT NULL,
                  payload_json TEXT NOT NULL,
                  saved_at TEXT NOT NULL,
                  PRIMARY KEY (profile_id, title_id)
                )
              ''');
              await db.execute('''
                CREATE TABLE local_search_history (
                  profile_id TEXT NOT NULL DEFAULT 'default',
                  query TEXT NOT NULL,
                  searched_at TEXT NOT NULL,
                  PRIMARY KEY (profile_id, query)
                )
              ''');
              await db.execute('''
                CREATE TABLE sync_tombstones (
                  entity_type TEXT NOT NULL,
                  profile_id TEXT NOT NULL DEFAULT 'default',
                  entity_id TEXT NOT NULL,
                  deleted_at TEXT NOT NULL,
                  PRIMARY KEY (entity_type, profile_id, entity_id)
                )
              ''');
              await db.execute('''
                CREATE TABLE user_collections (
                  profile_id TEXT NOT NULL DEFAULT 'default',
                  id TEXT NOT NULL,
                  name TEXT NOT NULL,
                  title_slugs_json TEXT NOT NULL,
                  created_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL,
                  PRIMARY KEY (profile_id, id)
                )
              ''');
            },
          ),
        );
        await v9Db.insert('app_settings', {
          'key': 'pre_v10_marker',
          'value': 'preserved',
        });
        await v9Db.close();

        final LocalOfflineStore store = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: dbPath,
        );
        addTearDown(store.close);

        expect(await store.getSetting('pre_v10_marker'), 'preserved');

        final mLate = TimestampMoment(
          id: 'mom-2',
          episodeId: 'ep-100',
          titleSlug: 'one-piece',
          titleName: 'One Piece',
          episodeLabel: 'Tập 100',
          positionSeconds: 920,
          note: 'Đoạn cao trào',
          thumbnailPath: '/cache/thumbs/mom-2.jpg',
          createdAt: DateTime.utc(2026, 12, 26, 10, 5),
        );
        final mEarly = TimestampMoment(
          id: 'mom-1',
          episodeId: 'ep-100',
          titleSlug: 'one-piece',
          titleName: 'One Piece',
          episodeLabel: 'Tập 100',
          positionSeconds: 180,
          note: 'Mở màn',
          createdAt: DateTime.utc(2026, 12, 26, 10, 1),
        );
        final mOther = TimestampMoment(
          id: 'mom-3',
          episodeId: 'ep-200',
          titleSlug: 'naruto',
          titleName: 'Naruto',
          episodeLabel: 'Tập 1',
          positionSeconds: 45,
          createdAt: DateTime.utc(2026, 12, 26, 10, 10),
        );

        await store.upsertTimestampMoment(mLate);
        await store.upsertTimestampMoment(mEarly);
        await store.upsertTimestampMoment(mOther);

        final epMoments = await store.listTimestampMoments(episodeId: 'ep-100');
        expect(epMoments.map((m) => m.id), ['mom-1', 'mom-2']);
        expect(epMoments.last.thumbnailPath, '/cache/thumbs/mom-2.jpg');

        final titleMoments =
            await store.listTimestampMoments(titleSlug: 'one-piece');
        expect(titleMoments.map((m) => m.id), ['mom-2', 'mom-1']);

        final allMoments = await store.listTimestampMoments();
        expect(allMoments.map((m) => m.id), ['mom-3', 'mom-2', 'mom-1']);

        await store.upsertTimestampMoment(
          mEarly.copyWith(note: 'Mở màn cập nhật', positionSeconds: 200),
        );
        final updatedEpMoments =
            await store.listTimestampMoments(episodeId: 'ep-100');
        expect(updatedEpMoments.first.note, 'Mở màn cập nhật');
        expect(updatedEpMoments.first.positionSeconds, 200);

        await store.deleteTimestampMoment('mom-1');
        expect(
          (await store.listTimestampMoments(episodeId: 'ep-100'))
              .map((m) => m.id),
          ['mom-2'],
        );

        final short1 = ShortWatchHistoryEntry(
          shortId: 'sh-1',
          title: 'Trailer 1',
          posterUrl: 'https://cdn.example/sh1.jpg',
          watchedAt: DateTime.utc(2026, 12, 26, 9, 0),
          positionSeconds: 15,
          durationSeconds: 45,
        );
        final short2 = ShortWatchHistoryEntry(
          shortId: 'sh-2',
          title: 'Trailer 2',
          watchedAt: DateTime.utc(2026, 12, 26, 9, 5),
          positionSeconds: 30,
          durationSeconds: 30,
        );
        await store.upsertShortWatchHistory(short1);
        await store.upsertShortWatchHistory(short2);

        final shorts = await store.listShortWatchHistory();
        expect(shorts.map((s) => s.shortId), ['sh-2', 'sh-1']);
        expect(shorts.last.posterUrl, 'https://cdn.example/sh1.jpg');

        await store.upsertShortWatchHistory(
          ShortWatchHistoryEntry(
            shortId: 'sh-1',
            title: 'Trailer 1',
            posterUrl: 'https://cdn.example/sh1.jpg',
            watchedAt: DateTime.utc(2026, 12, 26, 9, 10),
            positionSeconds: 40,
            durationSeconds: 45,
          ),
        );
        final refreshedShorts = await store.listShortWatchHistory(limit: 1);
        expect(refreshedShorts, hasLength(1));
        expect(refreshedShorts.single.shortId, 'sh-1');
        expect(refreshedShorts.single.positionSeconds, 40);

        await store.clearShortWatchHistory();
        expect(await store.listShortWatchHistory(), isEmpty);

        await store.close();
        final rawDb = await databaseFactoryFfi.openDatabase(dbPath);
        addTearDown(rawDb.close);
        final idxRows = await rawDb.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'idx_timestamp_moments_episode_id'",
        );
        expect(idxRows, hasLength(1));
      },
    );

    test(
      'in-memory v10 LocalOfflineDb works cleanly for moments and shorts history',
      () async {
        final memDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: inMemoryDatabasePath,
        );
        addTearDown(memDb.close);

        await memDb.upsertTimestampMoment(
          TimestampMoment(
            id: 'mem-m-1',
            episodeId: 'ep-mem',
            titleSlug: 'mem-title',
            titleName: 'Memory Title',
            positionSeconds: 42,
            createdAt: DateTime.utc(2026, 12, 26, 12, 0),
          ),
        );
        await memDb.upsertShortWatchHistory(
          ShortWatchHistoryEntry(
            shortId: 'mem-sh-1',
            title: 'Short Mem',
            watchedAt: DateTime.utc(2026, 12, 26, 12, 1),
            positionSeconds: 12,
            durationSeconds: 60,
          ),
        );

        expect(await memDb.listTimestampMoments(episodeId: 'ep-mem'), hasLength(1));
        expect(await memDb.listShortWatchHistory(), hasLength(1));
      },
    );

    test(
      'migrates v10 to v11 with profile_id isolation, 100-row shorts cap, privacy cleanup, and Backup v2/v1 compatibility',
      () async {
        final v10Db = await databaseFactoryFfi.openDatabase(
          dbPath,
          options: OpenDatabaseOptions(
            version: 10,
            onCreate: (db, version) async {
              await db.execute('''
                CREATE TABLE offline_downloads (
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
                'CREATE TABLE app_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
              );
              await db.execute('''
                CREATE TABLE viewer_profiles (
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
              await db.execute('''
                CREATE TABLE local_watch_progress (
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
              await db.execute('''
                CREATE TABLE local_watchlist (
                  profile_id TEXT NOT NULL DEFAULT 'default',
                  title_id TEXT NOT NULL,
                  slug TEXT NOT NULL,
                  payload_json TEXT NOT NULL,
                  saved_at TEXT NOT NULL,
                  PRIMARY KEY (profile_id, title_id)
                )
              ''');
              await db.execute('''
                CREATE TABLE local_search_history (
                  profile_id TEXT NOT NULL DEFAULT 'default',
                  query TEXT NOT NULL,
                  searched_at TEXT NOT NULL,
                  PRIMARY KEY (profile_id, query)
                )
              ''');
              await db.execute('''
                CREATE TABLE sync_tombstones (
                  entity_type TEXT NOT NULL,
                  profile_id TEXT NOT NULL DEFAULT 'default',
                  entity_id TEXT NOT NULL,
                  deleted_at TEXT NOT NULL,
                  PRIMARY KEY (entity_type, profile_id, entity_id)
                )
              ''');
              await db.execute('''
                CREATE TABLE user_collections (
                  profile_id TEXT NOT NULL DEFAULT 'default',
                  id TEXT NOT NULL,
                  name TEXT NOT NULL,
                  title_slugs_json TEXT NOT NULL,
                  created_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL,
                  PRIMARY KEY (profile_id, id)
                )
              ''');
              await db.execute('''
                CREATE TABLE timestamp_moments (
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
              await db.execute('''
                CREATE TABLE shorts_watch_history (
                  short_id TEXT PRIMARY KEY,
                  title TEXT NOT NULL,
                  poster_url TEXT,
                  position_seconds INTEGER NOT NULL DEFAULT 0,
                  duration_seconds INTEGER NOT NULL DEFAULT 0,
                  watched_at TEXT NOT NULL
                )
              ''');
            },
          ),
        );
        await v10Db.insert('timestamp_moments', {
          'id': 'legacy-mom',
          'episode_id': 'ep-legacy',
          'title_slug': 'legacy-film',
          'title_name': 'Legacy Film',
          'position_seconds': 55,
          'thumbnail_path': '/local/legacy.png',
          'created_at': '2026-12-26T08:00:00.000Z',
        });
        await v10Db.insert('shorts_watch_history', {
          'short_id': 'shared-short',
          'title': 'Legacy Short',
          'position_seconds': 10,
          'duration_seconds': 30,
          'watched_at': '2026-12-26T08:01:00.000Z',
        });
        await v10Db.close();

        final db = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: dbPath,
        );
        addTearDown(db.close);

        final defaultMoments = await db.listTimestampMoments();
        expect(defaultMoments.map((m) => m.id), ['legacy-mom']);
        expect(
          await db.getTimestampMomentThumbnailPath('legacy-mom'),
          '/local/legacy.png',
        );

        await db.upsertTimestampMoment(
          TimestampMoment(
            id: 'kids-mom',
            episodeId: 'ep-kids',
            titleSlug: 'doraemon',
            titleName: 'Doraemon',
            positionSeconds: 90,
            thumbnailPath: '/local/kids.png',
            createdAt: DateTime.utc(2026, 12, 26, 9, 0),
          ),
          profileId: 'kids',
        );
        expect(
          (await db.listTimestampMoments()).map((m) => m.id),
          ['legacy-mom'],
        );
        expect(
          (await db.listTimestampMoments(profileId: 'kids')).map((m) => m.id),
          ['kids-mom'],
        );
        await db.deleteTimestampMoment('kids-mom', profileId: 'default');
        expect(await db.listTimestampMoments(profileId: 'kids'), hasLength(1));

        await db.upsertShortWatchHistory(
          ShortWatchHistoryEntry(
            shortId: 'shared-short',
            title: 'Kids Short',
            watchedAt: DateTime.utc(2026, 12, 26, 9, 10),
            positionSeconds: 20,
            durationSeconds: 30,
          ),
          profileId: 'kids',
        );
        expect(
          (await db.listShortWatchHistory()).single.title,
          'Legacy Short',
        );
        expect(
          (await db.listShortWatchHistory(profileId: 'kids')).single.title,
          'Kids Short',
        );

        // Verify 100-row cap per profile without evicting other profiles
        for (var i = 0; i < 110; i++) {
          await db.upsertShortWatchHistory(
            ShortWatchHistoryEntry(
              shortId: 'cap-short-${i.toString().padLeft(3, '0')}',
              title: 'Short $i',
              watchedAt: DateTime.utc(2026, 12, 26, 10).add(Duration(seconds: i)),
            ),
          );
        }
        final cappedDefault = await db.listShortWatchHistory(limit: 200);
        expect(cappedDefault, hasLength(100));
        expect(cappedDefault.first.shortId, 'cap-short-109');
        expect(cappedDefault.last.shortId, 'cap-short-010');
        expect(await db.listShortWatchHistory(profileId: 'kids'), hasLength(1));

        // Backup v2 export omits thumbnailPath & preserves moments + shorts
        await db.setSetting(
          'app_settings_v1',
          jsonEncode(
            const AppSettings(
              playbackSpeed: 1.5,
              quietHoursStartHour: null,
              quietHoursEndHour: null,
            ).toJson(),
          ),
        );
        final backupV2 = await db.exportBackupPayload();
        expect(backupV2['version'], 2);
        final exportedMoments = backupV2['timestampMoments'] as List;
        expect(exportedMoments, hasLength(2));
        for (final entry in exportedMoments) {
          expect((entry as Map).containsKey('thumbnailPath'), isFalse);
        }
        expect(backupV2['shortsWatchHistory'], hasLength(101));

        // Backup import sanitizes settings (preserving explicit null quiet hours) & restores v2 + v1
        final restoredDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: p.join(tempDir.path, 'restored_v11.db'),
        );
        addTearDown(restoredDb.close);
        await restoredDb.setSetting(
          'app_settings_v1',
          jsonEncode(
            const AppSettings(
              quietHoursStartHour: 22,
              quietHoursEndHour: 7,
            ).toJson(),
          ),
        );
        await restoredDb.importBackupPayload({
          ...backupV2,
          'settings': {
            ...(backupV2['settings'] as Map<String, dynamic>),
            'quietHoursStartHour': null,
            'quietHoursEndHour': null,
            'unknownMaliciousKey': 'drop-me',
          },
        });
        final restoredSettingsRaw = await restoredDb.getSetting('app_settings_v1');
        final restoredSettingsMap =
            jsonDecode(restoredSettingsRaw!) as Map<String, dynamic>;
        expect(restoredSettingsMap.containsKey('unknownMaliciousKey'), isFalse);
        expect(restoredSettingsMap.containsKey('quietHoursStartHour'), isTrue);
        expect(restoredSettingsMap['quietHoursStartHour'], isNull);
        expect(restoredSettingsMap['quietHoursEndHour'], isNull);
        expect(restoredSettingsMap['playbackSpeed'], 1.5);
        expect(
          (await restoredDb.listTimestampMoments(profileId: 'kids')).single.thumbnailPath,
          isNull,
        );
        expect(await restoredDb.listShortWatchHistory(limit: 200), hasLength(100));
        expect(await restoredDb.listShortWatchHistory(profileId: 'kids'), hasLength(1));

        // v1 backup remains accepted
        final v1Imported = await restoredDb.importBackupPayload({
          'version': 1,
          'settings': {'playbackSpeed': 1.25},
        });
        expect(v1Imported, 1);

        // clearAllWatchHistory clears shorts for that profile only
        await db.clearAllWatchHistory(profileId: 'default');
        expect(await db.listShortWatchHistory(profileId: 'default'), isEmpty);
        expect(await db.listShortWatchHistory(profileId: 'kids'), hasLength(1));

        // clearUserSyncData clears BOTH timestamp_moments and shorts_watch_history
        await db.clearUserSyncData();
        expect(await db.listTimestampMoments(profileId: 'default'), isEmpty);
        expect(await db.listTimestampMoments(profileId: 'kids'), isEmpty);
        expect(await db.listShortWatchHistory(profileId: 'kids'), isEmpty);

        await db.close();
        final rawDb = await databaseFactoryFfi.openDatabase(dbPath);
        addTearDown(rawDb.close);
        final idxRows = await rawDb.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'index' AND name IN ('idx_timestamp_moments_profile_title', 'idx_shorts_watch_history_profile_watched')",
        );
        expect(idxRows, hasLength(2));
      },
    );

    test(
      'ProfileRepository enforces currentPin on PIN change/clear and profile PIN + cleanup on deleteProfile',
      () async {
        final db = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: dbPath,
        );
        addTearDown(db.close);
        final pinStore = _InMemoryProfilePinStore();
        final repo = ProfileRepository(localDb: db, secureStore: pinStore);
        await repo.load();

        final lockedProfile = await repo.createProfile(
          name: 'Riêng tư',
          isKids: false,
          pin: '1234',
        );
        final kidsProfile = await repo.createProfile(
          name: 'Thiếu nhi',
          isKids: true,
        );
        final unlockedAdult = await repo.createProfile(
          name: 'Khách',
          isKids: false,
        );
        await repo.setKidsPin('9999');

        // Changing or clearing existing PIN MUST require matching currentPin
        await expectLater(
          repo.setProfilePin(lockedProfile.id, '5678'),
          throwsStateError,
        );
        await expectLater(
          repo.setProfilePin(lockedProfile.id, '5678', currentPin: '0000'),
          throwsStateError,
        );
        await expectLater(
          repo.setProfilePin(lockedProfile.id, null),
          throwsStateError,
        );
        await expectLater(
          repo.setProfilePin(lockedProfile.id, '', currentPin: '0000'),
          throwsStateError,
        );

        // Changing with valid currentPin succeeds
        await repo.setProfilePin(lockedProfile.id, '5678', currentPin: '1234');
        expect(await repo.verifyProfilePin(lockedProfile.id, '5678'), isTrue);

        // From Kids profile, modifying PIN of un-PINned adult profile requires Kids PIN
        await repo.switchProfile(kidsProfile.id);
        await expectLater(
          repo.setProfilePin(unlockedAdult.id, '2468'),
          throwsStateError,
        );
        await repo.setProfilePin(
          unlockedAdult.id,
          '2468',
          currentPin: '9999',
        );
        expect(await repo.verifyProfilePin(unlockedAdult.id, '2468'), isTrue);
        await repo.switchProfile(ViewerProfile.defaultProfileId, pin: '9999');

        // Seed moments (with real temp PNG) and shorts on lockedProfile
        final thumbFile = File(p.join(tempDir.path, 'locked_moment.png'));
        await thumbFile.writeAsBytes(const [137, 80, 78, 71]);
        await db.upsertTimestampMoment(
          TimestampMoment(
            id: 'locked-m-1',
            episodeId: 'ep-1',
            titleSlug: 'secret-movie',
            titleName: 'Secret Movie',
            positionSeconds: 100,
            thumbnailPath: thumbFile.path,
            createdAt: DateTime.utc(2026, 12, 26, 12, 0),
          ),
          profileId: lockedProfile.id,
        );
        await db.upsertShortWatchHistory(
          ShortWatchHistoryEntry(
            shortId: 'locked-sh-1',
            title: 'Locked Short',
            watchedAt: DateTime.utc(2026, 12, 26, 12, 1),
          ),
          profileId: lockedProfile.id,
        );

        // deleteProfile requires matching PIN when target.hasPin
        await expectLater(
          repo.deleteProfile(lockedProfile.id),
          throwsStateError,
        );
        await expectLater(
          repo.deleteProfile(lockedProfile.id, pin: '0000'),
          throwsStateError,
        );
        await repo.deleteProfile(lockedProfile.id, pin: '5678');

        expect(repo.findProfileById(lockedProfile.id), isNull);
        expect(
          await db.listTimestampMoments(profileId: lockedProfile.id),
          isEmpty,
        );
        expect(
          await db.listShortWatchHistory(profileId: lockedProfile.id),
          isEmpty,
        );
        expect(await thumbFile.exists(), isFalse);
      },
    );
  });
}
