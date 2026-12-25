import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/offline_repository.dart';
import 'package:movie_client_app/data/repositories/settings_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/data/services/secure_key_value_store.dart';
import 'package:movie_client_app/domain/models/app_settings.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _MemSecureStore implements SecureKeyValueStore {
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

class _FakeAuthSession extends ChangeNotifier implements AuthSessionPort {
  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => 'viewer@example.com';

  @override
  AuthSession? get currentSession => null;

  @override
  String? get currentUserId => 'user-1';

  @override
  String getDeviceName() => 'Test-PC';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-test-1';

  @override
  String getPlatformName() => 'windows';

  @override
  Future<String?> getValidAccessToken() async => 'token-123';

  @override
  Future<void> initialize() async {}

  @override
  bool get isSignedIn => true;

  @override
  bool get pendingPasswordRecovery => false;

  @override
  void clearPendingPasswordRecovery() {}

  @override
  Future<void> reloadFromStorage() async {}

  @override
  Future<void> resendConfirmationEmail(String email) async {}

  @override
  Future<Set<String>> fetchEnabledOAuthProviders({
    bool forceRefresh = false,
  }) async =>
      const {'google'};

  @override
  Future<AuthSession> signInWithPassword({
    required String email,
    required String password,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> signOut() async {}

  @override
  Future<void> deleteAccount() async {}

  @override
  Future<void> sendPasswordResetEmail(String email) async {}

  @override
  Future<void> updatePassword(String newPassword) async {}

  @override
  Future<Uri> startOAuthSignIn(String provider, {String? redirectTo}) =>
      throw UnimplementedError();

  @override
  Future<AuthSession> completeOAuthCallback(Uri callbackUri) =>
      throw UnimplementedError();

  @override
  Future<OAuthSignInResult> signInWithOAuthProvider(
    String provider, {
    Future<bool> Function(Uri uri)? openExternalUrl,
    void Function(Uri authorizeUri)? onAuthorizeUriReady,
  }) async =>
      const OAuthSignInResult(status: OAuthSignInStatus.cancelled);

  @override
  Future<void> cancelPendingOAuth() async {}

  @override
  Future<AuthSession?> signUp({
    required String email,
    required String password,
    String? displayName,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> updateApiBaseUrl(String url) async {}
}

void main() {
  sqfliteFfiInit();

  group('Domain models & AppSettings', () {
    test('AppSettings serializes and clamps invalid values safely', () {
      const defaults = AppSettings();
      expect(defaults.preferredServerLanguage, 'vietsub');
      expect(defaults.defaultQuality, 'auto');
      expect(defaults.autoPlayNext, isTrue);
      expect(defaults.subtitleFontSize, 22.0);
      expect(defaults.subtitleColorHex, 0xFFFFFFFF);
      expect(defaults.subtitleBgOpacity, 0.65);

      final modified = defaults.copyWith(
        preferredServerLanguage: 'thuyet-minh',
        defaultQuality: '1080p',
        autoPlayNext: false,
        subtitleFontSize: 28.0,
        subtitleColorHex: 0xFFEAB308,
        subtitleBgOpacity: 0.8,
      );
      final roundTrip = AppSettings.fromJson(modified.toJson());
      expect(roundTrip.preferredServerLanguage, 'thuyet-minh');
      expect(roundTrip.defaultQuality, '1080p');
      expect(roundTrip.autoPlayNext, isFalse);
      expect(roundTrip.subtitleFontSize, 28.0);
      expect(roundTrip.subtitleColorHex, 0xFFEAB308);
      expect(roundTrip.subtitleBgOpacity, 0.8);

      final sanitized = AppSettings.fromJson({
        'preferredServerLanguage': 'unknown',
        'defaultQuality': '8k',
        'subtitleFontSize': 99,
        'subtitleBgOpacity': -2,
      });
      expect(sanitized.preferredServerLanguage, 'vietsub');
      expect(sanitized.defaultQuality, 'auto');
      expect(sanitized.subtitleFontSize, 40.0);
      expect(sanitized.subtitleBgOpacity, 0.0);
    });

    test('RecommendationResponse and WatchlistEpisodeUpdate JSON roundtrip', () {
      final rec = RecommendationResponse.fromJson({
        'items': [
          {
            'id': 't-10',
            'slug': 'phim-de-xuat',
            'type': 'movie',
            'title': 'Phim Đề Xuất',
            'genres': [],
          },
        ],
        'reasonGenres': ['Hành động', 'Viễn tưởng'],
      });
      expect(rec.items, hasLength(1));
      expect(rec.items.single.slug, 'phim-de-xuat');
      expect(rec.reasonGenres, ['Hành động', 'Viễn tưởng']);
      expect(rec.toJson()['reasonGenres'], ['Hành động', 'Viễn tưởng']);

      final upd = WatchlistEpisodeUpdate.fromJson({
        'slug': 'dao-hai-tac',
        'latestEpisodeCurrent': 'Tập 1120',
        'hasNewEpisode': true,
      });
      expect(upd.slug, 'dao-hai-tac');
      expect(upd.latestEpisodeCurrent, 'Tập 1120');
      expect(upd.hasNewEpisode, isTrue);
      expect(upd.toJson()['hasNewEpisode'], isTrue);
    });
  });

  group('SQLite v3 migration & SettingsRepository', () {
    late Directory tempDir;
    late String dbPath;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('settings_db_test_');
      dbPath = p.join(tempDir.path, 'vault.db');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('migrates v2 DB to v3, persists settings, and clears watch history',
        () async {
      final v2Db = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 2,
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
          },
        ),
      );

      await v2Db.insert('local_search_history', {
        'query': 'phim kinh dị',
        'searched_at': DateTime.utc(2026, 5, 1).toIso8601String(),
      });
      await v2Db.insert('local_watch_progress', {
        'episode_id': 'ep-1',
        'title_id': 't-1',
        'title_slug': 'phim-1',
        'episode_slug': 'tap-1',
        'title_name': 'Phim 1',
        'episode_title': 'Tập 1',
        'poster_url': null,
        'position_seconds': 90,
        'duration_seconds': 1200,
        'completed': 0,
        'updated_at': DateTime.utc(2026, 5, 1).toIso8601String(),
      });
      await v2Db.close();

      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: dbPath,
      );
      addTearDown(db.close);

      final repo = SettingsRepository(localDb: db);
      await repo.load();
      expect(repo.current.preferredServerLanguage, 'vietsub');

      await repo.update(
        repo.current.copyWith(
          preferredServerLanguage: 'long-tieng',
          defaultQuality: '720p',
          autoPlayNext: false,
          subtitleFontSize: 26.0,
        ),
      );

      final reloadedRepo = SettingsRepository(localDb: db);
      await reloadedRepo.load();
      expect(reloadedRepo.current.preferredServerLanguage, 'long-tieng');
      expect(reloadedRepo.current.defaultQuality, '720p');
      expect(reloadedRepo.current.autoPlayNext, isFalse);
      expect(reloadedRepo.current.subtitleFontSize, 26.0);

      expect(await db.listContinueWatching(), hasLength(1));
      await repo.clearWatchHistory();
      expect(await db.listContinueWatching(), isEmpty);

      expect(await db.listSearchHistory(), ['phim kinh dị']);
      await repo.clearSearchHistory();
      expect(await db.listSearchHistory(), isEmpty);
    });
  });

  group('DesktopOfflineVault cancellation & OfflineRepository batch queue', () {
    late Directory tempDir;
    late SecretKey testKey;
    late DesktopOfflineVault vault;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('cancel_vault_test_');
      testKey = SecretKey(List<int>.generate(32, (i) => (i * 5 + 1) & 0xFF));
      vault = DesktopOfflineVault(
        secureStorage: _MemSecureStore(),
        secretKey: testKey,
        vaultRootProvider: () async => tempDir,
      );
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('downloadAndEncryptHls cleans partial dir and throws DownloadCancelledException',
        () async {
      final segBytes = Uint8List.fromList([1, 2, 3, 4]);
      final originServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      originServer.listen((request) async {
        final path = request.uri.path;
        if (path == '/stream/media.m3u8') {
          request.response
            ..statusCode = HttpStatus.ok
            ..write(
              '#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4.0,\nseg0.ts\n#EXTINF:4.0,\nseg1.ts\n#EXT-X-ENDLIST\n',
            );
        } else if (path == '/stream/seg0.ts' || path == '/stream/seg1.ts') {
          request.response
            ..statusCode = HttpStatus.ok
            ..add(segBytes);
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      try {
        var cancelNow = false;
        await expectLater(
          vault.downloadAndEncryptHls(
            episodeId: 'ep-cancel',
            manifestUrl:
                'http://127.0.0.1:${originServer.port}/stream/media.m3u8',
            onProgress: (completed, total) {
              if (completed >= 1) {
                cancelNow = true;
              }
            },
            isCancelled: () => cancelNow,
          ),
          throwsA(isA<DownloadCancelledException>()),
        );

        final epDir = Directory(p.join(tempDir.path, 'ep-cancel'));
        expect(await epDir.exists(), isFalse);
      } finally {
        await originServer.close(force: true);
      }
    });

    test('OfflineRepository enqueueBatchDownload tracks activeDownloads and supports cancellation',
        () async {
      final segBytes = Uint8List.fromList([10, 20, 30, 40]);
      final originServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      originServer.listen((request) async {
        final path = request.uri.path;
        if (path.endsWith('/media.m3u8')) {
          request.response
            ..statusCode = HttpStatus.ok
            ..write(
              '#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4.0,\nseg0.ts\n#EXT-X-ENDLIST\n',
            );
        } else if (path.endsWith('/seg0.ts')) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          request.response
            ..statusCode = HttpStatus.ok
            ..add(segBytes);
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(tempDir.path, 'queue_test.db'),
      );
      addTearDown(db.close);

      final mockApi = MockClient((request) async {
        if (request.url.path == '/v1/offline/authorize') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final epId = body['episodeId'] as String;
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'id': 'dl-$epId',
              'episodeId': epId,
              'deviceId': 'dev-1',
              'drmMode': 'desktop_aes256',
              'licenseExpiresAt':
                  DateTime.utc(2030, 1, 1).toIso8601String(),
              'status': 'active',
              'manifestUrl':
                  'http://127.0.0.1:${originServer.port}/$epId/media.m3u8',
              'createdAt': DateTime.utc(2026, 1, 1).toIso8601String(),
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('Not found', 404);
      });

      final repo = OfflineRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: mockApi,
        ),
        authSession: _FakeAuthSession(),
        localDb: db,
        desktopVault: vault,
        androidBridge: AndroidMedia3OfflineBridge(),
      );

      const title = TitleDetail(
        id: 't-1',
        slug: 'phim-bo',
        type: TitleType.series,
        title: 'Phim Bộ',
        genres: [],
        seasons: [],
        episodes: [
          EpisodeItem(
            id: 'ep-1',
            slug: 'tap-1',
            episodeNumber: 1,
            title: 'Tập 1',
            durationSeconds: 1200,
            isFreePreview: true,
            drmProtected: false,
          ),
          EpisodeItem(
            id: 'ep-2',
            slug: 'tap-2',
            episodeNumber: 2,
            title: 'Tập 2',
            durationSeconds: 1200,
            isFreePreview: true,
            drmProtected: false,
          ),
        ],
      );

      try {
        final seenSnapshots = <int>[];
        void listener() {
          seenSnapshots.add(repo.activeDownloads.value.length);
          if (repo.activeDownloads.value.containsKey('ep-2') &&
              !repo.activeDownloads.value['ep-2']!.isCancelling) {
            repo.cancelDownload('ep-2');
          }
        }

        repo.activeDownloads.addListener(listener);
        await repo.enqueueBatchDownload(
          title: title,
          episodes: title.episodes,
        );
        repo.activeDownloads.removeListener(listener);

        expect(seenSnapshots, isNotEmpty);
        expect(repo.activeDownloads.value, isEmpty);

        final saved = await db.listDownloads();
        expect(saved.map((r) => r.episodeId), ['ep-1']);
      } finally {
        await originServer.close(force: true);
      }
    });
  });
}
