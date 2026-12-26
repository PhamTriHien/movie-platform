import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/offline_repository.dart';
import 'package:movie_client_app/data/repositories/profile_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/data/services/secure_key_value_store.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/offline_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/ui/features/title_detail/title_detail_view_model.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _MemSecureStore implements SecureKeyValueStore {
  final Map<String, String> _values = {};

  @override
  Future<void> delete({required String key}) async => _values.remove(key);

  @override
  Future<String?> read({required String key}) async => _values[key];

  @override
  Future<void> write({required String key, required String? value}) async {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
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
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-v1-0-28';

  @override
  String getPlatformName() => 'windows';

  @override
  Future<String?> getValidAccessToken() async => 'token-v1-0-28';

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

http.Response _jsonResponse(Object payload, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    statusCode,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  sqfliteFfiInit();

  group('Discovery models & CatalogRepository', () {
    test(
      'checkWatchlistEpisodeUpdates sends knownEpisodeCurrent + episodeCurrent and parses updates',
      () async {
        Map<String, dynamic>? capturedBody;
        final mockClient = MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/v1/catalog/watchlist-updates');
          capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
          return _jsonResponse({
            'updates': [
              {
                'slug': 'dao-hai-tac',
                'latestEpisodeCurrent': 'Tập 1125',
                'hasNewEpisode': true,
              },
            ],
          });
        });

        final repo = CatalogRepository(
          apiClient: ApiClient(
            baseUrl: 'http://localhost:4000',
            httpClient: mockClient,
          ),
        );

        final updates = await repo.checkWatchlistEpisodeUpdates(const [
          TitleSummary(
            id: 't-1',
            slug: 'dao-hai-tac',
            type: TitleType.series,
            title: 'Đảo Hải Tặc',
            genres: [],
            episodeCurrent: 'Tập 1120',
          ),
        ]);

        expect(capturedBody, isNotNull);
        final sentItems = capturedBody!['items'] as List<dynamic>;
        expect(sentItems, hasLength(1));
        final first = sentItems.first as Map<String, dynamic>;
        expect(first['slug'], 'dao-hai-tac');
        expect(first['knownEpisodeCurrent'], 'Tập 1120');
        expect(first['episodeCurrent'], 'Tập 1120');

        expect(updates, hasLength(1));
        expect(updates.first.slug, 'dao-hai-tac');
        expect(updates.first.latestEpisodeCurrent, 'Tập 1125');
        expect(updates.first.hasNewEpisode, isTrue);
      },
    );

    test('fetchRandomTitle sends mood, kids=1, and excludeSlugs and parses response',
        () async {
      Uri? capturedUri;
      final mockClient = MockClient((request) async {
        capturedUri = request.url;
        return _jsonResponse({
          'item': {
            'id': 't-99',
            'slug': 'chu-meo-may',
            'type': 'movie',
            'title': 'Chú Mèo Máy',
            'releaseYear': 2025,
            'rating': 8.9,
            'genres': [
              {'id': 'g-1', 'slug': 'hoat-hinh', 'name': 'Hoạt hình'},
            ],
          },
          'mood': 'hoat-hinh',
          'totalCandidates': 14,
        });
      });

      final repo = CatalogRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: mockClient,
        ),
      );

      final result = await repo.fetchRandomTitle(
        mood: 'hoat-hinh',
        isKids: true,
        excludeSlugs: const ['seen-1', 'seen-2'],
      );

      expect(capturedUri?.path, '/v1/catalog/random');
      expect(capturedUri?.queryParameters['mood'], 'hoat-hinh');
      expect(capturedUri?.queryParameters['kids'], '1');
      expect(capturedUri?.queryParameters['excludeSlugs'], 'seen-1,seen-2');

      expect(result.mood, 'hoat-hinh');
      expect(result.totalCandidates, 14);
      expect(result.item?.slug, 'chu-meo-may');
      expect(result.item?.title, 'Chú Mèo Máy');
    });

    test('fetchPersonFilmography encodes name, forwards kids=1, and parses credits',
        () async {
      Uri? capturedUri;
      final mockClient = MockClient((request) async {
        capturedUri = request.url;
        return _jsonResponse({
          'name': 'Christopher Nolan',
          'roles': ['director', 'writer'],
          'totalTitles': 2,
          'directed': [
            {
              'id': 't-1',
              'slug': 'inception',
              'type': 'movie',
              'title': 'Inception',
              'genres': [],
            },
          ],
          'written': [
            {
              'id': 't-2',
              'slug': 'interstellar',
              'type': 'movie',
              'title': 'Interstellar',
              'genres': [],
            },
          ],
          'acted': [],
          'items': [
            {
              'id': 't-1',
              'slug': 'inception',
              'type': 'movie',
              'title': 'Inception',
              'genres': [],
            },
            {
              'id': 't-2',
              'slug': 'interstellar',
              'type': 'movie',
              'title': 'Interstellar',
              'genres': [],
            },
          ],
        });
      });

      final repo = CatalogRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: mockClient,
        ),
      );

      final filmography = await repo.fetchPersonFilmography(
        'Christopher Nolan',
        isKids: true,
      );

      expect(capturedUri?.path, '/v1/catalog/people/Christopher%20Nolan');
      expect(capturedUri?.queryParameters['kids'], '1');
      expect(filmography.name, 'Christopher Nolan');
      expect(filmography.roles, ['director', 'writer']);
      expect(filmography.totalTitles, 2);
      expect(filmography.directed.map((t) => t.slug), ['inception']);
      expect(filmography.written.map((t) => t.slug), ['interstellar']);
      expect(filmography.acted, isEmpty);
      expect(filmography.items, hasLength(2));
    });

    test('TitleDetail parses and serializes relatedSeasons cleanly', () {
      final detail = TitleDetail.fromJson({
        'id': 't-s1',
        'slug': 'attack-on-titan-phan-1',
        'type': 'series',
        'title': 'Attack on Titan Phần 1',
        'genres': [],
        'seasons': [],
        'episodes': [],
        'relatedSeasons': [
          {
            'slug': 'attack-on-titan-phan-1',
            'title': 'Attack on Titan Phần 1',
            'seasonNumber': 1,
            'releaseYear': 2013,
            'posterUrl': 'https://cdn.example/s1.jpg',
          },
          {
            'slug': 'attack-on-titan-phan-2',
            'title': 'Attack on Titan Phần 2',
            'seasonNumber': 2,
            'releaseYear': 2017,
            'posterUrl': 'https://cdn.example/s2.jpg',
          },
        ],
      });

      expect(detail.relatedSeasons, hasLength(2));
      expect(detail.relatedSeasons[0].seasonNumber, 1);
      expect(detail.relatedSeasons[1].slug, 'attack-on-titan-phan-2');
      expect(detail.relatedSeasons[1].releaseYear, 2017);

      final roundTripped = TitleDetail.fromJson(detail.toJson());
      expect(roundTripped.relatedSeasons, hasLength(2));
      expect(roundTripped.relatedSeasons[1].title, 'Attack on Titan Phần 2');
    });

    test('CatalogRepository forwards kids=1 across catalog and search endpoints',
        () async {
      final seenUris = <Uri>[];
      final mockClient = MockClient((request) async {
        seenUris.add(request.url);
        if (request.url.path == '/v1/catalog/home') {
          return _jsonResponse({'featured': null, 'rails': [], 'genres': []});
        }
        if (request.url.path == '/v1/catalog/titles' ||
            request.url.path == '/v1/search') {
          return _jsonResponse({
            'items': [],
            'total': 0,
            'page': 1,
            'limit': 20,
          });
        }
        if (request.url.path.startsWith('/v1/catalog/titles/')) {
          return _jsonResponse({
            'id': 't-1',
            'slug': 'kids-movie',
            'type': 'movie',
            'title': 'Phim Thiếu Nhi',
            'genres': [
              {'id': 'g-1', 'slug': 'hoat-hinh', 'name': 'Hoạt hình'},
            ],
            'seasons': [],
            'episodes': [],
          });
        }
        if (request.url.path == '/v1/catalog/recommendations') {
          return _jsonResponse({'items': [], 'reasonGenres': []});
        }
        if (request.url.path == '/v1/search/suggestions') {
          return _jsonResponse({'suggestions': [], 'trending': []});
        }
        return _jsonResponse({}, statusCode: 404);
      });

      final repo = CatalogRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: mockClient,
        ),
      );

      await repo.fetchHome(isKids: true);
      await repo.fetchTitles(isKids: true);
      await repo.fetchTitleDetail('kids-movie', isKids: true);
      await repo.fetchRecommendations(
        preferredGenres: const ['hoat-hinh'],
        preferredCountries: const [],
        excludeSlugs: const [],
        isKids: true,
      );
      await repo.searchTitles(query: 'doraemon', isKids: true);
      await repo.fetchSearchSuggestions('dora', isKids: true);

      expect(seenUris, hasLength(6));
      for (final uri in seenUris) {
        expect(uri.queryParameters['kids'], '1', reason: 'Missing kids=1 on $uri');
      }
    });
  });

  group('DesktopOfflineVault maxHeight HLS variant selection', () {
    late Directory tempDir;
    late DesktopOfflineVault vault;
    late HttpServer originServer;
    final requestedMediaPlaylists = <String>[];

    setUp(() async {
      requestedMediaPlaylists.clear();
      tempDir = await Directory.systemTemp.createTemp('vault_quality_test_');
      vault = DesktopOfflineVault(
        secureStorage: _MemSecureStore(),
        secretKey: SecretKey(List<int>.generate(32, (i) => (i * 11 + 5) & 0xFF)),
        vaultRootProvider: () async => tempDir,
      );

      final segBytes = Uint8List.fromList([0x47, 0x40, 0x00, 0x10, 9, 8, 7, 6]);
      originServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      originServer.listen((request) async {
        final path = request.uri.path;
        if (path == '/stream/master.m3u8') {
          request.response
            ..statusCode = HttpStatus.ok
            ..write(
              '#EXTM3U\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=854x480\n'
              'v480.m3u8\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=2200000,RESOLUTION=1280x720\n'
              'v720.m3u8\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080\n'
              'v1080.m3u8\n',
            );
        } else if (path == '/stream/v480.m3u8' ||
            path == '/stream/v720.m3u8' ||
            path == '/stream/v1080.m3u8') {
          requestedMediaPlaylists.add(path);
          request.response
            ..statusCode = HttpStatus.ok
            ..write(
              '#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4.0,\nseg0.ts\n#EXT-X-ENDLIST\n',
            );
        } else if (path == '/stream/seg0.ts') {
          request.response
            ..statusCode = HttpStatus.ok
            ..add(segBytes);
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });
    });

    tearDown(() async {
      await originServer.close(force: true);
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('selects 480p, 720p, 1080p, lowest fallback when capped below min, and highest for auto',
        () async {
      final masterUrl = 'http://127.0.0.1:${originServer.port}/stream/master.m3u8';

      await vault.downloadAndEncryptHls(
        episodeId: 'ep-480',
        manifestUrl: masterUrl,
        maxHeight: 480,
      );
      expect(requestedMediaPlaylists.last, '/stream/v480.m3u8');

      await vault.downloadAndEncryptHls(
        episodeId: 'ep-720',
        manifestUrl: masterUrl,
        maxHeight: 720,
      );
      expect(requestedMediaPlaylists.last, '/stream/v720.m3u8');

      await vault.downloadAndEncryptHls(
        episodeId: 'ep-1080',
        manifestUrl: masterUrl,
        maxHeight: 1080,
      );
      expect(requestedMediaPlaylists.last, '/stream/v1080.m3u8');

      await vault.downloadAndEncryptHls(
        episodeId: 'ep-360-fallback',
        manifestUrl: masterUrl,
        maxHeight: 360,
      );
      expect(requestedMediaPlaylists.last, '/stream/v480.m3u8');

      await vault.downloadAndEncryptHls(
        episodeId: 'ep-auto',
        manifestUrl: masterUrl,
      );
      expect(requestedMediaPlaylists.last, '/stream/v1080.m3u8');
    });
  });

  group('OfflineRepository Smart Downloads, Wi-Fi guard & Kids TitleDetailViewModel', () {
    late Directory tempDir;
    late LocalOfflineDb db;
    late DesktopOfflineVault vault;
    late HttpServer originServer;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('offline_smart_test_');
      db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(tempDir.path, 'offline_smart.db'),
      );
      vault = DesktopOfflineVault(
        secureStorage: _MemSecureStore(),
        secretKey: SecretKey(List<int>.generate(32, (i) => (i * 13 + 7) & 0xFF)),
        vaultRootProvider: () async => tempDir,
      );

      final segBytes = Uint8List.fromList([0x47, 0x40, 0x00, 0x10, 1, 2, 3, 4]);
      originServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      originServer.listen((request) async {
        final path = request.uri.path;
        if (path.endsWith('/media.m3u8')) {
          request.response
            ..statusCode = HttpStatus.ok
            ..write(
              '#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4.0,\nseg0.ts\n#EXT-X-ENDLIST\n',
            );
        } else if (path.endsWith('/seg0.ts')) {
          request.response
            ..statusCode = HttpStatus.ok
            ..add(segBytes);
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });
    });

    tearDown(() async {
      await db.close();
      await originServer.close(force: true);
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'handleSmartDownloadOnCompleted deletes completed episode, enforces Wi-Fi-only guard, and downloads next episode',
      () async {
        var isUnmetered = true;
        final revokedIds = <String>[];
        final authorizedEpisodeIds = <String>[];

        final mockApi = MockClient((request) async {
          if (request.url.path == '/v1/offline/authorize') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final epId = body['episodeId'] as String;
            authorizedEpisodeIds.add(epId);
            return _jsonResponse({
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
            });
          }
          if (request.url.path.startsWith('/v1/offline/revoke/')) {
            revokedIds.add(request.url.pathSegments.last);
            return _jsonResponse({'revoked': true});
          }
          return _jsonResponse({}, statusCode: 404);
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
          isUnmeteredNetworkCheck: () async => isUnmetered,
        );
        addTearDown(repo.dispose);

        const ep1 = EpisodeItem(
          id: 'ep-1',
          slug: 'tap-1',
          episodeNumber: 1,
          title: 'Tập 1',
          durationSeconds: 1200,
          isFreePreview: true,
          drmProtected: false,
        );
        const ep2 = EpisodeItem(
          id: 'ep-2',
          slug: 'tap-2',
          episodeNumber: 2,
          title: 'Tập 2',
          durationSeconds: 1200,
          isFreePreview: true,
          drmProtected: false,
        );
        const ep3 = EpisodeItem(
          id: 'ep-3',
          slug: 'tap-3',
          episodeNumber: 3,
          title: 'Tập 3',
          durationSeconds: 1200,
          isFreePreview: true,
          drmProtected: false,
        );
        const title = TitleDetail(
          id: 't-series',
          slug: 'phim-bo-smart',
          type: TitleType.series,
          title: 'Phim Bộ Smart',
          genres: [],
          seasons: [],
          episodes: [ep1, ep2, ep3],
        );

        await repo.authorizeAndDownload(title: title, episode: ep1);
        expect((await db.listDownloads()).map((d) => d.episodeId), ['ep-1']);

        // Smart download on unmetered network removes ep-1 and downloads ep-2.
        final acted = await repo.handleSmartDownloadOnCompleted(
          completedEpisodeId: 'ep-1',
          nextEpisode: ep2,
          titleDetail: title,
        );
        expect(acted, isTrue);
        expect(revokedIds, contains('dl-ep-1'));
        expect((await db.listDownloads()).map((d) => d.episodeId), ['ep-2']);

        // Enable Wi-Fi-only on metered network: direct download throws friendly message.
        await db.setSetting(
          'app_settings_v1',
          jsonEncode({
            'downloadOnWifiOnly': true,
            'downloadQuality': '720p',
            'smartDownloadsEnabled': true,
          }),
        );
        isUnmetered = false;

        await expectLater(
          repo.authorizeAndDownload(title: title, episode: ep3),
          throwsA(
            isA<OfflineWifiOnlyException>().having(
              (e) => e.message,
              'message',
              'Đang bật chế độ Chỉ tải qua Wi-Fi. Hãy kết nối Wi-Fi để tải xuống.',
            ),
          ),
        );

        // Smart download on metered network removes ep-2 but skips downloading ep-3.
        await repo.handleSmartDownloadOnCompleted(
          completedEpisodeId: 'ep-2',
          nextEpisode: ep3,
          titleDetail: title,
        );
        expect(await db.listDownloads(), isEmpty);
        expect(authorizedEpisodeIds, isNot(contains('ep-3')));

        // Pending download queue recovery resumes queued items cleanly once back on Wi-Fi.
        isUnmetered = true;
        await db.setSetting(
          'pending_download_queue_v1',
          jsonEncode([
            PendingDownloadQueueEntry(
              episodeId: 'ep-3',
              titleSlug: title.slug,
              titleName: title.title,
              episodeTitle: ep3.title,
              maxHeight: 720,
              queuedAt: DateTime.utc(2026, 6, 1),
            ).toJson(),
          ]),
        );
        expect(await repo.listPendingDownloadQueue(), hasLength(1));
        final resumedCount = await repo.resumePendingDownloadQueue();
        expect(resumedCount, 1);
        expect(await repo.listPendingDownloadQueue(), isEmpty);
        expect((await db.listDownloads()).map((d) => d.episodeId), ['ep-3']);
      },
    );

    test('TitleDetailViewModel blocks adult/horror title in Kids Mode', () async {
      final profileRepo = ProfileRepository(
        localDb: db,
        secureStore: _MemSecureStore(),
      );
      await profileRepo.load();
      final kidsProfile = await profileRepo.createProfile(
        name: 'Bé',
        isKids: true,
        avatarColorHex: 0xFF22C55E,
      );
      await profileRepo.switchProfile(kidsProfile.id);

      final mockApi = MockClient((request) async {
        if (request.url.path == '/v1/catalog/titles/phim-kinh-di') {
          return _jsonResponse({
            'id': 't-horror',
            'slug': 'phim-kinh-di',
            'type': 'movie',
            'title': 'Phim Kinh Dị 18+',
            'ageRating': '18+',
            'genres': [
              {'id': 'g-h', 'slug': 'kinh-di', 'name': 'Kinh dị'},
            ],
            'seasons': [],
            'episodes': [],
          });
        }
        return _jsonResponse({}, statusCode: 404);
      });

      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: mockApi,
      );
      final catalogRepo = CatalogRepository(apiClient: apiClient);
      final offlineRepo = OfflineRepository(
        apiClient: apiClient,
        authSession: _FakeAuthSession(),
        localDb: db,
        desktopVault: vault,
        androidBridge: AndroidMedia3OfflineBridge(),
      );
      addTearDown(offlineRepo.dispose);

      final vm = TitleDetailViewModel(
        slug: 'phim-kinh-di',
        catalogRepository: catalogRepo,
        offlineRepository: offlineRepo,
        authSession: _FakeAuthSession(),
        profileRepository: profileRepo,
      );
      addTearDown(vm.dispose);

      await vm.load();
      expect(vm.isBlockedByKidsMode, isTrue);
      expect(vm.detail, isNull);
    });

    test(
      'Android authorizeAndDownload persists downloading row before native enqueue, deletes row on enqueue failure, and keeps Vietsub on smart/resumed downloads & prunes desktop orphans',
      () async {
        final subServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => subServer.close(force: true));
        subServer.listen((request) async {
          if (request.uri.path == '/subs/ep2.srt') {
            request.response
              ..statusCode = HttpStatus.ok
              ..write('1\n00:00:01,000 --> 00:00:04,000\nVietsub Tập 2\n');
          } else if (request.uri.path == '/subs/ep3.vtt') {
            request.response
              ..statusCode = HttpStatus.ok
              ..write('WEBVTT\n\n00:00:01.000 --> 00:00:04.000\nVietsub Tập 3\n');
          } else {
            request.response.statusCode = HttpStatus.notFound;
          }
          await request.response.close();
        });

        final mockApi = MockClient((request) async {
          if (request.url.path == '/v1/offline/authorize') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final epId = body['episodeId'] as String;
            return _jsonResponse({
              'id': 'dl-$epId',
              'episodeId': epId,
              'deviceId': 'dev-1',
              'drmMode': body['drmMode'] ?? 'desktop_aes256',
              'licenseExpiresAt': DateTime.utc(2030, 1, 1).toIso8601String(),
              'status': 'active',
              'manifestUrl':
                  'http://127.0.0.1:${originServer.port}/$epId/media.m3u8',
              'createdAt': DateTime.utc(2026, 1, 1).toIso8601String(),
            });
          }
          if (request.url.path == '/v1/playback/subtitles/episode/ep-2') {
            return _jsonResponse({
              'subtitles': [
                {
                  'id': 'sub-en',
                  'languageCode': 'en',
                  'label': 'English',
                  'format': 'vtt',
                  'url': 'http://127.0.0.1:${subServer.port}/subs/ep2.srt',
                  'isDefault': false,
                },
                {
                  'id': 'sub-vi',
                  'languageCode': 'vi',
                  'label': 'Tiếng Việt',
                  'format': 'srt',
                  'url': 'http://127.0.0.1:${subServer.port}/subs/ep2.srt',
                  'isDefault': true,
                },
              ],
            });
          }
          if (request.url.path == '/v1/playback/subtitles/episode/ep-3') {
            return _jsonResponse({
              'subtitles': [
                {
                  'id': 'sub-vi-3',
                  'languageCode': 'vi',
                  'label': 'Tiếng Việt',
                  'format': 'vtt',
                  'url': 'http://127.0.0.1:${subServer.port}/subs/ep3.vtt',
                  'isDefault': true,
                },
              ],
            });
          }
          if (request.url.path == '/v1/offline/downloads') {
            return _jsonResponse(const <dynamic>[]);
          }
          return _jsonResponse({}, statusCode: 404);
        });

        LocalOfflineRecord? rowDuringEnqueue;
        var shouldFailEnqueue = false;
        final fakeBridge = _TestAndroidOfflineBridge(
          onEnqueue: (id) async {
            rowDuringEnqueue = await db.getById(id);
            if (shouldFailEnqueue) {
              throw StateError('native enqueue failed');
            }
            return AndroidMedia3OfflineDownloadResult(
              id: id,
              localManifestPath: 'https://cdn.example/$id.m3u8',
              status: 'queued',
              progressPercent: 0,
            );
          },
        );
        addTearDown(fakeBridge.dispose);

        final androidRepo = OfflineRepository(
          apiClient: ApiClient(
            baseUrl: 'http://localhost:4000',
            httpClient: mockApi,
          ),
          authSession: _FakeAuthSession(),
          localDb: db,
          desktopVault: vault,
          androidBridge: fakeBridge,
          isUnmeteredNetworkCheck: () async => true,
          isAndroidOverride: true,
        );
        addTearDown(androidRepo.dispose);

        const ep1 = EpisodeItem(
          id: 'ep-1',
          slug: 'tap-1',
          episodeNumber: 1,
          title: 'Tập 1',
          durationSeconds: 1200,
          isFreePreview: true,
          drmProtected: false,
        );
        const ep2 = EpisodeItem(
          id: 'ep-2',
          slug: 'tap-2',
          episodeNumber: 2,
          title: 'Tập 2',
          durationSeconds: 1200,
          isFreePreview: true,
          drmProtected: false,
        );
        const ep3 = EpisodeItem(
          id: 'ep-3',
          slug: 'tap-3',
          episodeNumber: 3,
          title: 'Tập 3',
          durationSeconds: 1200,
          isFreePreview: true,
          drmProtected: false,
        );
        const title = TitleDetail(
          id: 't-sub',
          slug: 'phim-vietsub',
          type: TitleType.series,
          title: 'Phim Vietsub',
          genres: [],
          seasons: [],
          episodes: [ep1, ep2, ep3],
        );

        // 1. Pre-enqueue SQLite row exists BEFORE native enqueue returns; failure cleans it up.
        shouldFailEnqueue = true;
        await expectLater(
          androidRepo.authorizeAndDownload(title: title, episode: ep1),
          throwsStateError,
        );
        expect(rowDuringEnqueue, isNotNull);
        expect(rowDuringEnqueue!.status, OfflineDownloadStatus.downloading);
        expect(rowDuringEnqueue!.progressPercent, 0);
        expect(await db.getById('dl-ep-1'), isNull);

        // 2. Successful Android enqueue retains pre-persisted row and attaches detected .srt subtitle.
        shouldFailEnqueue = false;
        rowDuringEnqueue = null;
        final savedAndroid = await androidRepo.authorizeAndDownload(
          title: title,
          episode: ep2,
          subtitleUrl: 'http://127.0.0.1:${subServer.port}/subs/ep2.srt',
          subtitleLanguage: 'vi',
          subtitleLabel: 'Tiếng Việt',
        );
        expect(rowDuringEnqueue, isNotNull);
        expect(rowDuringEnqueue!.status, OfflineDownloadStatus.downloading);
        expect(savedAndroid.localSubtitlePath, endsWith('subtitle_vi.srt'));
        expect(savedAndroid.subtitleLanguage, 'vi');
        await db.deleteDownload(savedAndroid.id);

        // 3. Desktop smart download & resumePendingDownloadQueue automatically download Vietsub subtitles,
        //    and syncAndListDownloads prunes orphan vault directories.
        final desktopRepo = OfflineRepository(
          apiClient: ApiClient(
            baseUrl: 'http://localhost:4000',
            httpClient: mockApi,
          ),
          authSession: _FakeAuthSession(),
          localDb: db,
          desktopVault: vault,
          androidBridge: AndroidMedia3OfflineBridge(),
          isUnmeteredNetworkCheck: () async => true,
          isAndroidOverride: false,
        );
        addTearDown(desktopRepo.dispose);

        await desktopRepo.handleSmartDownloadOnCompleted(
          completedEpisodeId: 'ep-1',
          nextEpisode: ep2,
          titleDetail: title,
        );
        final smartRec = await db.getByEpisodeId('ep-2');
        expect(smartRec, isNotNull);
        expect(smartRec!.localSubtitlePath, endsWith('subtitle_vi.srt'));
        expect(smartRec.subtitleLanguage, 'vi');
        expect(smartRec.subtitleLabel, 'Tiếng Việt');

        await db.setSetting(
          'pending_download_queue_v1',
          jsonEncode([
            PendingDownloadQueueEntry(
              episodeId: 'ep-3',
              titleSlug: title.slug,
              titleName: title.title,
              episodeTitle: ep3.title,
              queuedAt: DateTime.utc(2026, 6, 1),
            ).toJson(),
          ]),
        );
        final resumed = await desktopRepo.resumePendingDownloadQueue();
        expect(resumed, 1);
        final resumedRec = await db.getByEpisodeId('ep-3');
        expect(resumedRec, isNotNull);
        expect(resumedRec!.localSubtitlePath, endsWith('subtitle_vi.vtt'));
        expect(resumedRec.subtitleLanguage, 'vi');

        final orphanDir = Directory(p.join(tempDir.path, 'ep-crashed-orphan'));
        await orphanDir.create(recursive: true);
        await File(p.join(orphanDir.path, 'seg_00000.enc')).writeAsBytes([1, 2]);
        await desktopRepo.syncAndListDownloads();
        expect(await orphanDir.exists(), isFalse);
        expect(await Directory(p.join(tempDir.path, 'ep-2')).exists(), isTrue);
        expect(await Directory(p.join(tempDir.path, 'ep-3')).exists(), isTrue);
      },
    );
  });
}

class _TestAndroidOfflineBridge extends AndroidMedia3OfflineBridge {
  _TestAndroidOfflineBridge({required this.onEnqueue});

  final Future<AndroidMedia3OfflineDownloadResult> Function(String id)
      onEnqueue;
  final StreamController<AndroidMedia3OfflineProgressEvent> _controller =
      StreamController<AndroidMedia3OfflineProgressEvent>.broadcast();

  @override
  Stream<AndroidMedia3OfflineProgressEvent> get progressStream =>
      _controller.stream;

  @override
  Future<AndroidMedia3OfflineDownloadResult> enqueueDownload({
    required String id,
    required String manifestUrl,
    required String title,
    String streamType = 'hls',
    String? drmLicenseUrl,
    String? drmToken,
    int? maxHeight,
  }) =>
      onEnqueue(id);

  @override
  Future<bool> setWifiOnly(bool enabled) async => enabled;

  @override
  Future<void> removeDownload(String id) async {}

  @override
  Future<List<AndroidMedia3OfflineDownloadResult>> listDownloads() async =>
      const [];

  void dispose() {
    _controller.close();
  }
}
