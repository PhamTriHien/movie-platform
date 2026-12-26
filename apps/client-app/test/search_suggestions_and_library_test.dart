import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/commercial_repository.dart';
import 'package:movie_client_app/data/repositories/offline_repository.dart';
import 'package:movie_client_app/data/repositories/playback_repository.dart';
import 'package:movie_client_app/data/repositories/review_repository.dart';
import 'package:movie_client_app/data/repositories/shorts_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/offline_models.dart';
import 'package:movie_client_app/domain/models/playback_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/player/app_player_engine.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/features/home/home_view_model.dart';
import 'package:movie_client_app/ui/features/library/library_screen.dart';
import 'package:movie_client_app/ui/features/library/library_view_model.dart';
import 'package:movie_client_app/ui/features/search/search_screen.dart';
import 'package:movie_client_app/ui/features/search/search_view_model.dart';
import 'package:movie_client_app/ui/features/shorts/shorts_screen.dart';
import 'package:movie_client_app/ui/features/shorts/shorts_view_model.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestAuthSession extends ChangeNotifier implements AuthSessionPort {
  _TestAuthSession({this.signedIn = false});

  final bool signedIn;

  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => signedIn ? 'viewer@example.com' : null;

  @override
  AuthSession? get currentSession => signedIn
      ? AuthSession(
          accessToken: 'token-abc',
          refreshToken: 'refresh-abc',
          expiresAt: DateTime(2030, 1, 1),
          userId: 'user-w2c',
          email: 'viewer@example.com',
        )
      : null;

  @override
  String? get currentUserId => signedIn ? 'user-w2c' : null;

  @override
  String getDeviceName() => 'Test-W2C';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-w2c-test';

  @override
  String getPlatformName() => 'windows';

  @override
  Future<String?> getValidAccessToken() async => signedIn ? 'token-abc' : null;

  @override
  Future<void> initialize() async {}

  @override
  bool get isSignedIn => signedIn;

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
      const {};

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
  }) =>
      throw UnimplementedError();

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

class _SpeedTrackingPlayerEngine implements AppPlayerEngine {
  final _controller = StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  final List<double> playbackSpeeds = [];
  final List<PlayerMediaSource> loadedSources = [];

  @override
  Widget buildVideoView({
    Key? key,
    BoxFit fit = BoxFit.contain,
    SubtitleStyleConfig? subtitleStyle,
  }) =>
      SizedBox.expand(key: key ?? const ValueKey('w2c-video'));

  @override
  PlayerSnapshot get currentSnapshot => _snapshot;

  @override
  Future<void> dispose() async {
    await _controller.close();
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<void> load(PlayerMediaSource source) async {
    loadedSources.add(source);
    _snapshot = _snapshot.copyWith(
      status: source.autoPlay ? PlayerStatus.playing : PlayerStatus.ready,
      duration: const Duration(seconds: 60),
    );
    if (!_controller.isClosed) _controller.add(_snapshot);
  }

  @override
  Future<void> pause() async {
    _snapshot = _snapshot.copyWith(status: PlayerStatus.paused);
    if (!_controller.isClosed) _controller.add(_snapshot);
  }

  @override
  Future<void> play() async {
    _snapshot = _snapshot.copyWith(status: PlayerStatus.playing);
    if (!_controller.isClosed) _controller.add(_snapshot);
  }

  @override
  Future<void> seekTo(Duration position) async {}

  @override
  Future<void> selectSubtitle(SubtitleTrack? track) async {}

  @override
  Future<void> addExternalSubtitle(SubtitleTrack track) async {}

  @override
  Future<void> setSubtitleStyle(SubtitleStyleConfig style) async {}

  @override
  Future<void> setSubtitleDelay(double delaySeconds) async {}

  @override
  Future<void> selectVideoQuality(String qualityId) async {}

  @override
  Future<void> selectAudioTrack(String trackId) async {}

  @override
  Future<void> setFitMode(VideoFitMode mode) async {}

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    playbackSpeeds.add(speed);
  }

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setAudioEnhancement(String mode) async {}

  @override
  Future<void> setAspectRatioPreset(String preset) async {}

  @override
  Future<PlaybackStats?> getPlaybackStats() async => null;

  @override
  Future<void> stepFrame({required bool forward}) async {}

  @override
  Future<void> setPrimary(bool isPrimary) async {}

  @override
  Future<void> setVideoTrackDisabled(bool disabled) async {}

  @override
  Future<void> setEqualizerBands(List<double> gainsDb) async {}

  @override
  Future<Uint8List?> captureFrame() async => null;

  @override
  Stream<PlayerSnapshot> get snapshotStream => _controller.stream;
}

http.Response _json(Object payload, [int status = 200]) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    status,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('AppTheme bundled font', () {
    test('configures BeVietnamPro across ThemeData and textTheme', () {
      final theme = AppTheme.dark();
      expect(AppTheme.fontFamily, 'BeVietnamPro');
      expect(theme.textTheme.bodyMedium?.fontFamily, 'BeVietnamPro');
      expect(theme.textTheme.headlineMedium?.fontFamily, 'BeVietnamPro');
    });
  });

  group('Search suggestions, trending & didYouMean', () {
    test(
      'SearchViewModel loads cached trending, debounces typeahead suggestions, populates didYouMean, and clears suggestions on select',
      () async {
        final suggestionQueries = <String>[];
        final searchedQueries = <String>[];

        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: MockClient((request) async {
            if (request.url.path == '/v1/catalog/home') {
              return _json({
                'featured': null,
                'rails': const [],
                'genres': const [],
                'countries': const [],
                'sources': const [],
              });
            }
            if (request.url.path == '/v1/search/suggestions') {
              final q = request.url.queryParameters['q'] ?? '';
              suggestionQueries.add(q);
              if (q.isEmpty) {
                return _json({
                  'suggestions': const [],
                  'trending': ['Người Nhện', 'Đào Phở và Piano'],
                  'didYouMean': null,
                });
              }
              if (q == 'nguo nhen') {
                return _json({
                  'suggestions': ['Người Nhện: Không Còn Nhà'],
                  'trending': ['Người Nhện', 'Đào Phở và Piano'],
                  'didYouMean': 'Người Nhện: Không Còn Nhà',
                });
              }
              return _json({
                'suggestions': const [],
                'trending': const [],
                'didYouMean': null,
              });
            }
            if (request.url.path == '/v1/search') {
              final q = request.url.queryParameters['q'] ?? '';
              searchedQueries.add(q);
              return _json({
                'items': const [],
                'total': 0,
                'page': 1,
                'limit': 20,
              });
            }
            return _json({'message': 'Not found'}, 404);
          }),
        );

        final vm = SearchViewModel(
          catalogRepository: CatalogRepository(apiClient: apiClient),
        );
        addTearDown(vm.dispose);

        await vm.loadInitialFilters();
        expect(vm.trending, ['Người Nhện', 'Đào Phở và Piano']);
        expect(suggestionQueries, ['']);

        // Calling loadInitialFilters again uses cached trending.
        await vm.loadInitialFilters();
        expect(suggestionQueries, ['']);

        vm.onQueryChanged('nguo nhen');
        await Future<void>.delayed(const Duration(milliseconds: 230));
        expect(vm.suggestions, ['Người Nhện: Không Còn Nhà']);
        expect(vm.didYouMean, 'Người Nhện: Không Còn Nhà');

        await vm.selectSuggestion('Người Nhện: Không Còn Nhà');
        expect(vm.suggestions, isEmpty);
        expect(vm.didYouMean, isNull);
        expect(vm.query, 'Người Nhện: Không Còn Nhà');
        expect(searchedQueries.last, 'Người Nhện: Không Còn Nhà');
      },
    );

    testWidgets(
      'SearchScreen renders Tìm kiếm phổ biến chips, typeahead rows, and clickable didYouMean banner',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 900);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final searchedQueries = <String>[];
        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: MockClient((request) async {
            if (request.url.path == '/v1/catalog/home') {
              return _json({
                'featured': null,
                'rails': const [],
                'genres': const [],
                'countries': const [],
                'sources': const [],
              });
            }
            if (request.url.path == '/v1/search/suggestions') {
              final q = request.url.queryParameters['q'] ?? '';
              if (q.isEmpty) {
                return _json({
                  'suggestions': const [],
                  'trending': ['Conan', 'One Piece'],
                  'didYouMean': null,
                });
              }
              return _json({
                'suggestions': ['Thám Tử Lừng Danh Conan'],
                'trending': ['Conan', 'One Piece'],
                'didYouMean': 'Thám Tử Lừng Danh Conan',
              });
            }
            if (request.url.path == '/v1/search') {
              final q = request.url.queryParameters['q'] ?? '';
              searchedQueries.add(q);
              return _json({
                'items': const [],
                'total': 0,
                'page': 1,
                'limit': 20,
              });
            }
            return _json({'message': 'Not found'}, 404);
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: SearchScreen(
              catalogRepository: CatalogRepository(apiClient: apiClient),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Tìm kiếm phổ biến'), findsOneWidget);
        expect(find.widgetWithText(ActionChip, 'Conan'), findsOneWidget);

        await tester.enterText(find.byType(TextField).first, 'conna');
        await tester.pump(const Duration(milliseconds: 420));
        await tester.pumpAndSettle();

        expect(find.text('Thám Tử Lừng Danh Conan'), findsWidgets);
        expect(find.textContaining('Có phải bạn muốn tìm:'), findsOneWidget);

        await tester.tap(find.textContaining('Có phải bạn muốn tìm:').first);
        await tester.pumpAndSettle();
        expect(searchedQueries.last, 'Thám Tử Lừng Danh Conan');
      },
    );
  });

  group('LibraryViewModel collections, history controls & expired downloads purge', () {
    test(
      'supports full collection CRUD, watch history search/pause/clear, and expired download purge',
      () async {
        final tempDir =
            await Directory.systemTemp.createTemp('w2c_library_vm_test_');
        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: p.join(tempDir.path, 'library_w2c.db'),
        );
        addTearDown(() async {
          await localDb.close();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        await localDb.upsertWatchlist(
          const TitleSummary(
            id: 't-1',
            slug: 'mai-2026',
            type: TitleType.movie,
            title: 'Mai',
            genres: [],
          ),
        );
        await localDb.upsertWatchProgress(
          ContinueWatchingItem(
            episodeId: 'ep-done',
            titleId: 't-1',
            titleSlug: 'mai-2026',
            episodeSlug: 'full',
            title: 'Phim Đã Xem Xong',
            episodeTitle: 'Full',
            positionSeconds: 5800,
            durationSeconds: 6000,
            completed: true,
            updatedAt: DateTime.utc(2026, 12, 20, 12, 0),
          ),
        );
        await localDb.upsertWatchProgress(
          ContinueWatchingItem(
            episodeId: 'ep-wip',
            titleId: 't-2',
            titleSlug: 'dao-hai-tac',
            episodeSlug: 'tap-1',
            title: 'Đảo Hải Tặc',
            episodeTitle: 'Tập 1',
            positionSeconds: 120,
            durationSeconds: 1400,
            completed: false,
            updatedAt: DateTime.utc(2026, 12, 19, 12, 0),
          ),
        );

        await localDb.upsertDownload(
          LocalOfflineRecord(
            id: 'dl-expired',
            episodeId: 'ep-exp',
            titleSlug: 'phim-het-han',
            titleName: 'Phim Hết Hạn',
            episodeTitle: 'Tập 1',
            localManifestPath: 'local/exp.m3u8',
            drmMode: OfflineDrmMode.desktopAes256,
            licenseExpiresAt: DateTime.utc(2020, 1, 1),
            status: OfflineDownloadStatus.expired,
            progressPercent: 100,
            streamType: 'hls',
            createdAt: DateTime.utc(2020, 1, 1),
          ),
        );
        await localDb.upsertDownload(
          LocalOfflineRecord(
            id: 'dl-active',
            episodeId: 'ep-ok',
            titleSlug: 'phim-con-han',
            titleName: 'Phim Còn Hạn',
            episodeTitle: 'Tập 1',
            localManifestPath: 'local/ok.m3u8',
            drmMode: OfflineDrmMode.desktopAes256,
            licenseExpiresAt: DateTime.utc(2030, 1, 1),
            status: OfflineDownloadStatus.active,
            progressPercent: 100,
            streamType: 'hls',
            createdAt: DateTime.utc(2026, 12, 1),
          ),
        );

        final auth = _TestAuthSession(signedIn: false);
        addTearDown(auth.dispose);

        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: MockClient((_) async => _json(const [])),
        );
        final catalogRepo = CatalogRepository(
          apiClient: apiClient,
          localDb: localDb,
          authSession: auth,
        );
        final offlineRepo = OfflineRepository(
          apiClient: apiClient,
          authSession: auth,
          localDb: localDb,
          desktopVault: DesktopOfflineVault(
            vaultRootProvider: () async => tempDir,
          ),
          androidBridge: AndroidMedia3OfflineBridge(),
        );
        addTearDown(offlineRepo.dispose);

        final vm = LibraryViewModel(
          catalogRepository: catalogRepo,
          offlineRepository: offlineRepo,
          authSession: auth,
        );
        addTearDown(vm.dispose);

        await vm.load();
        expect(vm.watchHistory, hasLength(2));
        expect(vm.downloads, hasLength(2));
        expect(vm.isWatchHistoryPaused, isFalse);

        // History diacritic-insensitive search filter.
        vm.setHistorySearchQuery('phim da xem');
        expect(vm.filteredWatchHistory.map((e) => e.episodeId), ['ep-done']);
        vm.setHistorySearchQuery('');
        expect(vm.filteredWatchHistory, hasLength(2));

        // Pause watch history and verify persistence.
        await vm.setWatchHistoryPaused(true);
        expect(vm.isWatchHistoryPaused, isTrue);
        expect(await localDb.isWatchHistoryPaused(), isTrue);

        // Clear all watch history.
        await vm.clearAllWatchHistory();
        expect(vm.watchHistory, isEmpty);
        expect(vm.continueWatching, isEmpty);

        // Collections CRUD + title management.
        final col = await vm.createCollection('Cuối tuần');
        expect(col, isNotNull);
        expect(vm.collections, hasLength(1));

        await vm.renameCollection(col!.id, 'Phim Cuối Tuần');
        expect(vm.collections.single.name, 'Phim Cuối Tuần');

        await vm.addTitleToCollection(col.id, 'mai-2026');
        expect(vm.collections.single.titleSlugs, ['mai-2026']);
        expect(vm.titlesInCollection(vm.collections.single), hasLength(1));

        await vm.removeTitleFromCollection(col.id, 'mai-2026');
        expect(vm.collections.single.titleSlugs, isEmpty);

        await vm.deleteCollection(col.id);
        expect(vm.collections, isEmpty);

        // Purge expired downloads.
        final purged = await vm.purgeExpiredDownloads();
        expect(purged, 1);
        expect(vm.downloads.map((d) => d.id), ['dl-active']);
      },
    );

    testWidgets(
      'LibraryScreen exposes Bộ sưu tập tab and watch history controls cleanly',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 900);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final tempDir =
            Directory.systemTemp.createTempSync('w2c_library_ui_test_');
        late LocalOfflineDb localDb;
        await tester.runAsync(() async {
          localDb = LocalOfflineDb(
            databaseFactoryOverride: databaseFactoryFfi,
            databasePathOverride: p.join(tempDir.path, 'library_ui.db'),
          );
          await localDb.listCollections();
        });
        addTearDown(() async {
          await tester.runAsync(() => localDb.close());
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        final auth = _TestAuthSession(signedIn: false);
        addTearDown(auth.dispose);

        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: MockClient((_) async => _json(const [])),
        );
        final catalogRepo = CatalogRepository(
          apiClient: apiClient,
          localDb: localDb,
          authSession: auth,
        );
        final offlineRepo = OfflineRepository(
          apiClient: apiClient,
          authSession: auth,
          localDb: localDb,
          desktopVault: DesktopOfflineVault(
            vaultRootProvider: () async => tempDir,
          ),
          androidBridge: AndroidMedia3OfflineBridge(),
        );
        addTearDown(offlineRepo.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: LibraryScreen(
              catalogRepository: catalogRepo,
              offlineRepository: offlineRepo,
              authSession: auth,
            ),
          ),
        );
        for (var i = 0;
            i < 60 &&
                find.byKey(const ValueKey('library-tabs')).evaluate().isEmpty;
            i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('Bộ sưu tập'), findsOneWidget);
        await tester.tap(find.text('Lịch sử đã xem'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('Tạm dừng lưu lịch sử'), findsOneWidget);

        await tester.tap(find.text('Bộ sưu tập'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('Tạo bộ sưu tập'), findsWidgets);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });

  group('HomeViewModel history-aware recommendations & periodic sync', () {
    test(
      'sends completed watchHistory slugs as excludeSlugs and runs periodic foreground sync safely',
      () async {
        final tempDir =
            await Directory.systemTemp.createTemp('w2c_home_sync_test_');
        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: p.join(tempDir.path, 'home_sync.db'),
        );
        addTearDown(() async {
          await localDb.close();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        await localDb.upsertWatchProgress(
          ContinueWatchingItem(
            episodeId: 'ep-history-1',
            titleId: 'title-hist-1',
            titleSlug: 'phim-lich-su-da-xong',
            episodeSlug: 'full',
            title: 'Phim Lịch Sử Đã Xong',
            episodeTitle: 'Full',
            positionSeconds: 3600,
            durationSeconds: 3600,
            completed: true,
            updatedAt: DateTime.utc(2026, 12, 20),
          ),
        );

        Map<String, dynamic>? lastRecPayload;
        var notificationFetchCount = 0;

        final auth = _TestAuthSession(signedIn: false);
        addTearDown(auth.dispose);

        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: MockClient((request) async {
            if (request.url.path == '/v1/catalog/home') {
              return _json({
                'featured': null,
                'rails': const [],
                'genres': const [],
                'countries': const [],
                'sources': const [],
              });
            }
            if (request.url.path == '/v1/catalog/latest') {
              return _json({'items': const [], 'total': 0, 'page': 1, 'limit': 16});
            }
            if (request.url.path == '/v1/catalog/recommendations') {
              lastRecPayload =
                  jsonDecode(request.body) as Map<String, dynamic>;
              return _json({
                'items': const [],
                'reasonGenres': const ['hanh-dong'],
              });
            }
            if (request.url.path == '/v1/notifications') {
              notificationFetchCount += 1;
              return _json({
                'items': const [],
                'unreadCount': notificationFetchCount,
              });
            }
            return _json({});
          }),
        );

        final vm = HomeViewModel(
          catalogRepository: CatalogRepository(
            apiClient: apiClient,
            localDb: localDb,
            authSession: auth,
          ),
          authSession: auth,
          commercialRepository: CommercialRepository(
            apiClient: apiClient,
            authSession: auth,
          ),
          periodicSyncInterval: const Duration(milliseconds: 60),
        );

        await vm.load();
        expect(lastRecPayload, isNotNull);
        expect(
          lastRecPayload!['excludeSlugs'],
          contains('phim-lich-su-da-xong'),
        );

        final countAfterLoad = notificationFetchCount;
        await Future<void>.delayed(const Duration(milliseconds: 140));
        expect(notificationFetchCount, greaterThan(countAfterLoad));

        vm.dispose();
        final countAfterDispose = notificationFetchCount;
        await Future<void>.delayed(const Duration(milliseconds: 140));
        expect(notificationFetchCount, countAfterDispose);
      },
    );
  });

  group('Shorts hold-to-2x, prewarmed clips, share & clean mode', () {
    test(
      'plays prewarmed clips directly with zero /stream roundtrip and toggles 2x speed cleanly',
      () async {
        final auth = _TestAuthSession(signedIn: false);
        addTearDown(auth.dispose);

        var streamCalls = 0;
        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: MockClient((request) async {
            if (request.url.path == '/v1/shorts/feed') {
              return _json({
                'tab': 'clips',
                'page': 1,
                'limit': 12,
                'hasMore': false,
                'items': [
                  {
                    'shortId': 'clip-prewarmed-1',
                    'titleId': 't-clip-1',
                    'titleSlug': 'clip-hay-1',
                    'episodeId': 'ep-clip-1',
                    'episodeNumber': 1,
                    'episodeTotal': 1,
                    'tab': 'clips',
                    'title': 'Clip Đã Prewarm',
                    'isVertical': false,
                    'durationSeconds': 45,
                    'streamUrl': 'https://cdn.example.com/prewarmed.m3u8',
                    'streamType': 'hls',
                  },
                ],
              });
            }
            if (request.url.path.endsWith('/stream')) {
              streamCalls += 1;
            }
            return _json({});
          }),
        );

        final engine = _SpeedTrackingPlayerEngine();
        final vm = ShortsViewModel(
          shortsRepository: ShortsRepository(
            apiClient: apiClient,
            authSession: auth,
          ),
          catalogRepository: CatalogRepository(apiClient: apiClient),
          playbackRepository: PlaybackRepository(
            apiClient: apiClient,
            authSession: auth,
          ),
          reviewRepository: ReviewRepository(
            apiClient: apiClient,
            authSession: auth,
          ),
          authSession: auth,
          playerEngineFactory: () => engine,
          pageLoadDebounce: Duration.zero,
          isWebOverride: false,
          enableStandbyEngineOverride: false,
        );
        addTearDown(vm.dispose);

        await vm.setTabActive(true);
        await vm.switchTab('clips');
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(streamCalls, 0);
        expect(
          engine.loadedSources.last.uri,
          'https://cdn.example.com/prewarmed.m3u8',
        );
        expect(vm.seenShortIds, contains('clip-prewarmed-1'));

        await vm.setSpeedBoost(true);
        expect(vm.isSpeedBoostActive, isTrue);
        expect(engine.playbackSpeeds.last, 2.0);

        await vm.setSpeedBoost(false);
        expect(vm.isSpeedBoostActive, isFalse);
        expect(engine.playbackSpeeds.last, 1.0);
      },
    );

    testWidgets(
      'ShortsScreen supports Share clipboard copy and Clean Mode toggle',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 720);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        String? copiedText;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              final args = call.arguments as Map<dynamic, dynamic>?;
              copiedText = args?['text']?.toString();
            }
            return null;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
        });

        final auth = _TestAuthSession(signedIn: false);
        addTearDown(auth.dispose);

        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: MockClient((request) async {
            if (request.url.path == '/v1/shorts/feed') {
              return _json({
                'tab': 'drama',
                'page': 1,
                'limit': 12,
                'hasMore': false,
                'items': [
                  {
                    'shortId': 'short-ui-1',
                    'titleId': 't-short-ui-1',
                    'titleSlug': 'phim-ngan-hay',
                    'episodeId': 'ep-short-ui-1',
                    'episodeNumber': 1,
                    'episodeTotal': 1,
                    'tab': 'drama',
                    'title': 'Phim Ngắn Chia Sẻ',
                    'isVertical': true,
                    'durationSeconds': 60,
                    'streamUrl': 'https://cdn.example.com/short.m3u8',
                    'streamType': 'hls',
                  },
                ],
              });
            }
            return _json({});
          }),
        );

        final activeSignal = ValueNotifier<bool>(true);
        addTearDown(activeSignal.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: ShortsScreen(
                shortsRepository: ShortsRepository(
                  apiClient: apiClient,
                  authSession: auth,
                ),
                catalogRepository: CatalogRepository(apiClient: apiClient),
                playbackRepository: PlaybackRepository(
                  apiClient: apiClient,
                  authSession: auth,
                ),
                reviewRepository: ReviewRepository(
                  apiClient: apiClient,
                  authSession: auth,
                ),
                authSession: auth,
                playerEngineFactory: _SpeedTrackingPlayerEngine.new,
                isTabActiveListenable: activeSignal,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('shorts-feed')), findsOneWidget);
        expect(find.text('Phim Ngắn Chia Sẻ'), findsOneWidget);

        await tester.tap(find.byIcon(Icons.share_rounded));
        await tester.pumpAndSettle();
        expect(copiedText, contains('/title/phim-ngan-hay'));
        expect(find.text('Đã sao chép liên kết'), findsOneWidget);

        await tester.tap(find.byIcon(Icons.visibility_off_outlined));
        await tester.pumpAndSettle();
        expect(find.text('Phim Ngắn Chia Sẻ'), findsNothing);
        expect(find.byIcon(Icons.visibility_rounded), findsOneWidget);

        await tester.tap(find.byIcon(Icons.visibility_rounded));
        await tester.pumpAndSettle();
        expect(find.text('Phim Ngắn Chia Sẻ'), findsOneWidget);
      },
    );
  });

  group('LibraryViewModel saved moments filtering & snapshot cleanup', () {
    test(
      'filters saved moments with history search query and removes PNG snapshot file on delete',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('lib_moments_');
        final db = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: p.join(tempDir.path, 'vault.db'),
        );
        addTearDown(() async {
          await db.close();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final thumbFile = File(p.join(tempDir.path, 'moment_a.png'));
        await thumbFile.writeAsBytes(const <int>[137, 80, 78, 71, 13, 10, 26, 10]);
        expect(await thumbFile.exists(), isTrue);

        final auth = _TestAuthSession(signedIn: false);
        addTearDown(auth.dispose);
        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: MockClient((_) async => _json({})),
        );
        final playbackRepo = PlaybackRepository(
          apiClient: apiClient,
          authSession: auth,
          localDb: db,
        );
        final catalogRepo = CatalogRepository(
          apiClient: apiClient,
          localDb: db,
          authSession: auth,
        );
        final offlineRepo = OfflineRepository(
          apiClient: apiClient,
          authSession: auth,
          localDb: db,
          desktopVault: DesktopOfflineVault(
            vaultRootProvider: () async => tempDir,
          ),
          androidBridge: AndroidMedia3OfflineBridge(),
        );

        await playbackRepo.saveTimestampMoment(
          TimestampMoment(
            id: 'mom-a',
            episodeId: 'ep-1',
            titleSlug: 'dao-hai-tac',
            titleName: 'Đảo Hải Tặc',
            episodeLabel: 'Tập 10',
            positionSeconds: 120,
            note: 'Cảnh chiến đấu đỉnh cao',
            thumbnailPath: thumbFile.path,
            createdAt: DateTime.utc(2026, 12, 26, 10, 0),
          ),
        );
        await playbackRepo.saveTimestampMoment(
          TimestampMoment(
            id: 'mom-b',
            episodeId: 'ep-2',
            titleSlug: 'tham-tu-lung-danh',
            titleName: 'Thám Tử Lừng Danh',
            episodeLabel: 'Tập 5',
            positionSeconds: 300,
            note: 'Phá án bất ngờ',
            createdAt: DateTime.utc(2026, 12, 26, 11, 0),
          ),
        );

        final vm = LibraryViewModel(
          catalogRepository: catalogRepo,
          offlineRepository: offlineRepo,
          authSession: auth,
          playbackRepository: playbackRepo,
        );
        addTearDown(vm.dispose);

        await vm.load(force: true);
        expect(vm.savedMoments, hasLength(2));

        vm.setHistorySearchQuery('hai tac');
        expect(vm.filteredSavedMoments, hasLength(1));
        expect(vm.filteredSavedMoments.single.id, 'mom-a');

        await vm.deleteTimestampMoment('mom-a');
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(vm.savedMoments, hasLength(1));
        expect(vm.savedMoments.single.id, 'mom-b');
        expect(await thumbFile.exists(), isFalse);
      },
    );
  });
}
