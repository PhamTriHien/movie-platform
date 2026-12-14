import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:movie_client_app/data/repositories/profile_repository.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/data/services/secure_key_value_store.dart';
import 'package:movie_client_app/domain/models/offline_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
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
  });
}
