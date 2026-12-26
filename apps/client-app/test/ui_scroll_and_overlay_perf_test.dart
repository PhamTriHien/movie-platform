import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/commercial_repository.dart';
import 'package:movie_client_app/data/repositories/offline_repository.dart';
import 'package:movie_client_app/data/repositories/playback_repository.dart';
import 'package:movie_client_app/data/repositories/settings_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/data/services/web_push_service.dart';
import 'package:movie_client_app/domain/models/app_settings.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/domain/ports/window_control_port.dart';
import 'package:movie_client_app/main.dart' show isWebOAuthCallbackUri;
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/ai_dubbing_engine.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/player/app_player_engine.dart';
import 'package:movie_client_app/ui/app_router.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/core/fade_in_network_image.dart';
import 'package:movie_client_app/ui/core/title_card.dart';
import 'package:movie_client_app/ui/features/notifications/notifications_screen.dart';
import 'package:movie_client_app/ui/features/watch/watch_screen.dart';
import 'package:movie_client_app/ui/features/watch/watch_view_model.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _PerfTestPlayerEngine implements AppPlayerEngine {
  final _controller = StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _snapshot = const PlayerSnapshot();

  void emitSnapshot(PlayerSnapshot next) {
    _snapshot = next;
    if (!_controller.isClosed) {
      _controller.add(next);
    }
  }

  @override
  Widget buildVideoView({
    Key? key,
    BoxFit fit = BoxFit.contain,
    SubtitleStyleConfig? subtitleStyle,
  }) =>
      const ColoredBox(color: Colors.black);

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
    emitSnapshot(
      _snapshot.copyWith(
        status: PlayerStatus.playing,
        position: source.initialPosition,
        duration: const Duration(minutes: 20),
      ),
    );
  }

  @override
  Future<void> pause() async {
    emitSnapshot(_snapshot.copyWith(status: PlayerStatus.paused));
  }

  @override
  Future<void> play() async {
    emitSnapshot(_snapshot.copyWith(status: PlayerStatus.playing));
  }

  @override
  Future<void> seekTo(Duration position) async {
    emitSnapshot(_snapshot.copyWith(position: position));
  }

  @override
  Future<void> selectSubtitle(SubtitleTrack? track) async {}

  @override
  Future<void> addExternalSubtitle(SubtitleTrack track) async {}

  @override
  Future<void> setSubtitleStyle(SubtitleStyleConfig style) async {}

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
  Future<void> setSubtitleDelay(double delaySeconds) async {}

  @override
  Future<void> selectVideoQuality(String qualityId) async {}

  @override
  Future<void> selectAudioTrack(String trackId) async {}

  @override
  Future<void> setFitMode(VideoFitMode mode) async {}

  @override
  Future<void> setPlaybackSpeed(double speed) async {}

  @override
  Future<void> setVolume(double volume) async {
    emitSnapshot(_snapshot.copyWith(volume: volume));
  }

  @override
  Stream<PlayerSnapshot> get snapshotStream => _controller.stream;
}

class _PerfTestAiDubbingEngine implements AiDubbingEngine {
  @override
  void cancelPrefetches() {}

  @override
  Future<void> dispose() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> playUrl(
    String url, {
    required double rate,
    required bool preservePitch,
    required double volume,
    VoidCallback? onCompleted,
    VoidCallback? onAutoplayBlocked,
    VoidCallback? onError,
    VoidCallback? onPlaybackStarted,
    bool Function()? shouldStartPlayback,
  }) async {
    onPlaybackStarted?.call();
  }

  @override
  void prefetchUrl(String url) {}

  @override
  Future<void> prime() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> setRate(double rate, {required bool preservePitch}) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> releaseIdleResources() async {}
}

class _PerfTestWindowControl implements WindowControlPort {
  final ValueNotifier<bool> _isInPictureInPicture = ValueNotifier<bool>(false);

  @override
  ValueNotifier<bool> get isInPictureInPicture => _isInPictureInPicture;

  @override
  Stream<String> get mediaCommands => const Stream<String>.empty();

  @override
  Future<bool> enterPictureInPicture({
    double? aspectWidth,
    double? aspectHeight,
    Rect? sourceRect,
    String? title,
    String? subtitle,
  }) async =>
      false;

  @override
  Future<bool> exitPictureInPicture() async => false;

  @override
  Future<bool> startWindowDrag() async => false;

  @override
  Future<bool> setPipPlaybackState({
    required bool isPlaying,
    bool autoEnterEnabled = false,
    double? aspectWidth,
    double? aspectHeight,
    Rect? sourceRect,
    String? title,
    String? subtitle,
  }) async =>
      false;

  @override
  Future<bool> updateMediaMetadata({
    required String title,
    String? subtitle,
    String? artist,
    String? album,
    String? artworkUrl,
    required bool isPlaying,
    bool canGoNext = false,
    bool canGoPrevious = false,
  }) async =>
      false;

  @override
  Future<void> updateMediaPositionState({
    required double durationSeconds,
    required double positionSeconds,
    double playbackRate = 1.0,
  }) async {}

  @override
  Future<void> syncThemeColor(String hex) async {}

  @override
  Future<bool> setMinimizeToTray(bool enabled) async => false;

  @override
  Future<bool> syncWatchNextProgram({
    required String internalProviderId,
    required String title,
    required String intentUri,
    String? description,
    String? posterArtUri,
    int lastPlaybackPositionMillis = 0,
    int durationMillis = 0,
    String watchNextType = 'continue',
    String contentType = 'movie',
    String? episodeTitle,
    int? seasonNumber,
    int? episodeNumber,
    String posterAspectRatio = '16:9',
  }) async =>
      false;

  @override
  Future<bool> attachChildProcessToJob(int pid) async => false;

  @override
  Future<bool> removeWatchNextProgram(String internalProviderId) async => false;

  @override
  Future<bool> shareText({required String text, String? subject}) async =>
      false;

  @override
  Future<bool> saveJsonDocument({
    required String fileName,
    required String content,
  }) async =>
      false;

  @override
  Future<void> setAlwaysOnTop(bool enabled) async {}

  @override
  Future<void> setFullscreen(bool enabled) async {}

  @override
  Future<void> setKeepScreenOn(bool enabled) async {}

  @override
  Future<void> setScreenBrightness(double brightness) async {}
}

class _PerfTestAuthSession extends ChangeNotifier implements AuthSessionPort {
  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => null;

  @override
  AuthSession? get currentSession => null;

  @override
  String? get currentUserId => null;

  @override
  String getDeviceName() => 'Perf-Test';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-perf-test';

  @override
  String getPlatformName() => 'windows';

  @override
  Future<String?> getValidAccessToken() async => null;

  @override
  Future<void> initialize() async {}

  @override
  bool get isSignedIn => false;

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
  Future<void> updateApiBaseUrl(String baseUrl) async {}
}

ApiClient _buildWatchMockApi(AuthSessionPort auth) {
  return ApiClient(
    baseUrlProvider: () => auth.apiBaseUrl,
    tokenProvider: auth.getValidAccessToken,
    httpClient: MockClient((request) async {
      if (request.url.path == '/v1/catalog/titles/perf-demo') {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'id': 't-perf-1',
              'slug': 'perf-demo',
              'title': 'Kiểm Tra UI & Panel',
              'type': 'series',
              'releaseYear': 2026,
              'synopsis': 'Mô tả dài để tạo nội dung cuộn trang xem phim.',
              'genres': const [],
              'seasons': const [],
              'episodes': [
                for (var i = 1; i <= 20; i += 1)
                  {
                    'id': 'ep-$i',
                    'slug': 'tap-$i',
                    'episodeNumber': i,
                    'title': 'Tập $i',
                    'durationSeconds': 1200,
                    'isFreePreview': true,
                    'drmProtected': false,
                  },
              ],
            }),
          ),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (request.url.path == '/v1/playback/session' &&
          request.method == 'POST') {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'sessionId': 'sess-perf-1',
              'episodeId': 'ep-1',
              'streamType': 'hls',
              'manifestUrl': 'https://example.com/perf.m3u8',
              'directManifestUrl': 'https://example.com/perf.m3u8',
              'maxResolution': '1080p',
              'resumePositionSeconds': 30,
              'expiresAt': '2030-01-01T00:00:00.000Z',
              'activeSourceId': 'src-1',
              'sources': [
                {
                  'id': 'src-1',
                  'serverName': 'Máy chủ 1',
                  'streamType': 'hls',
                  'manifestUrl': 'https://example.com/perf.m3u8',
                  'directManifestUrl': 'https://example.com/perf.m3u8',
                  'isDefault': true,
                },
              ],
              'subtitles': const [],
              'capabilities': {
                'supportsNativeControls': true,
                'supportsSubtitles': true,
                'supportsAiDubbing': true,
                'supportsDownload': false,
                'supportsWatchParty': false,
                'supportsProgressTracking': false,
              },
            }),
          ),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      }
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'items': const [],
            'comments': const [],
            'reviews': const [],
            'subtitles': const [],
          }),
        ),
        200,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );
    }),
  );
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  testWidgets(
    'FramedBackdropImage renders zero ImageFiltered blur and one FadeInNetworkImage',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: SizedBox(
              width: 148,
              height: 222,
              child: FramedBackdropImage(
                url: 'https://cdn.example.com/landscape.jpg',
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );

      expect(find.byType(ImageFiltered), findsNothing);
      expect(find.byType(FadeInNetworkImage), findsOneWidget);
    },
  );

  test(
    'WatchViewModel position-only ticks update playbackSnapshotNotifier without root notifyListeners',
    () async {
      final auth = _PerfTestAuthSession();
      final api = _buildWatchMockApi(auth);
      final player = _PerfTestPlayerEngine();
      final localDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: inMemoryDatabasePath,
      );
      final vm = WatchViewModel(
        slug: 'perf-demo',
        catalogRepository: CatalogRepository(apiClient: api, authSession: auth),
        playbackRepository: PlaybackRepository(apiClient: api, authSession: auth),
        offlineRepository: OfflineRepository(
          apiClient: api,
          authSession: auth,
          localDb: localDb,
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        ),
        playerEngine: player,
        windowControl: _PerfTestWindowControl(),
        authSession: auth,
        aiDubbingEngine: _PerfTestAiDubbingEngine(),
      );
      addTearDown(vm.dispose);
      addTearDown(auth.dispose);

      await vm.initialize();
      player.emitSnapshot(
        const PlayerSnapshot(
          status: PlayerStatus.playing,
          position: Duration(seconds: 10),
          bufferedPosition: Duration(seconds: 25),
          duration: Duration(minutes: 20),
          volume: 1.0,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      var rootNotifies = 0;
      var snapshotNotifies = 0;
      vm.addListener(() => rootNotifies += 1);
      vm.playbackSnapshotNotifier.addListener(() => snapshotNotifies += 1);

      for (var s = 11; s <= 15; s += 1) {
        player.emitSnapshot(
          PlayerSnapshot(
            status: PlayerStatus.playing,
            position: Duration(seconds: s),
            bufferedPosition: Duration(seconds: s + 15),
            duration: const Duration(minutes: 20),
            volume: 1.0,
          ),
        );
      }
      await Future<void>.delayed(Duration.zero);

      expect(snapshotNotifies, 5);
      expect(rootNotifies, 0);
      expect(
        vm.playbackSnapshotNotifier.value.position,
        const Duration(seconds: 15),
      );
    },
  );

  testWidgets(
    'Windowed WatchScreen side panel stays unclipped at top of viewport after scrolling down',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final auth = _PerfTestAuthSession();
      final api = _buildWatchMockApi(auth);
      final player = _PerfTestPlayerEngine();
      final localDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: inMemoryDatabasePath,
      );
      addTearDown(auth.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: WatchScreen(
            slug: 'perf-demo',
            catalogRepository: CatalogRepository(apiClient: api, authSession: auth),
            playbackRepository: PlaybackRepository(apiClient: api, authSession: auth),
            offlineRepository: OfflineRepository(
              apiClient: api,
              authSession: auth,
              localDb: localDb,
              desktopVault: DesktopOfflineVault(),
              androidBridge: AndroidMedia3OfflineBridge(),
            ),
            playerEngineFactory: () => player,
            windowControl: _PerfTestWindowControl(),
            authSession: auth,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 250));

      final scrollFinder = find.byType(SingleChildScrollView).first;
      await tester.drag(scrollFinder, const Offset(0, -300));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final dubToggleBtn = find.text('Lồng tiếng AI');
      expect(dubToggleBtn, findsOneWidget);
      await tester.tap(dubToggleBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      final headerFinder = find.descendant(
        of: find.byType(SafeArea),
        matching: find.text('Lồng tiếng AI'),
      );
      final switchTitleFinder = find.text('Bật lồng tiếng AI tiếng Việt');
      expect(headerFinder, findsOneWidget);
      expect(switchTitleFinder, findsOneWidget);

      final headerRect = tester.getRect(headerFinder);
      final switchRect = tester.getRect(switchTitleFinder);
      expect(headerRect.top, greaterThanOrEqualTo(0));
      expect(switchRect.top, greaterThanOrEqualTo(headerRect.bottom));
      expect(find.byType(BackdropFilter), findsNothing);
    },
  );

  group('Wave 3 deep links, Web OAuth guard & NotificationsScreen 2.0', () {
    test(
      'normalizeDeepLinkUri handles web+movieplatform://, /open?url=..., https://..., Web /downloads & OAuth path guard',
      () {
        expect(
          normalizeDeepLinkUri(Uri.parse('web+movieplatform://title/mai')),
          '/title/mai',
        );
        expect(
          normalizeDeepLinkUri(
            Uri.parse('web+movieplatform://watch/mai?episodeId=ep-2'),
          ),
          '/watch/mai?episodeId=ep-2',
        );
        expect(
          normalizeDeepLinkUri(Uri.parse('web+movieplatform://party/abc123')),
          '/party/ABC123',
        );

        expect(
          normalizeDeepLinkUri(
            Uri.parse('/open?url=web%2Bmovieplatform%3A%2F%2Ftitle%2Fmai'),
          ),
          '/title/mai',
        );
        expect(
          normalizeDeepLinkUri(
            Uri.parse(
              '/open?url=https%3A%2F%2Fapp.movie.vn%2Fwatch%2Fmai%3FepisodeId%3Dep-1',
            ),
          ),
          '/watch/mai?episodeId=ep-1',
        );
        expect(
          normalizeDeepLinkUri(
            Uri.parse('/open?url=https%3A%2F%2Fapp.movie.vn%2Fparty%2Fabc123'),
          ),
          '/party/ABC123',
        );
        expect(
          normalizeDeepLinkUri(
            Uri.parse('/open?url=https%3A%2F%2Fapp.movie.vn%2Fhandoff%2Fh-9'),
          ),
          '/handoff/h-9',
        );
        expect(
          normalizeDeepLinkUri(
            Uri.parse('/open?url=https%3A%2F%2Fexample.com%2Farticle%2F1'),
          ),
          '/search?q=https%3A%2F%2Fexample.com%2Farticle%2F1',
        );

        expect(
          normalizeDeepLinkUri(
            Uri.parse('https://app.movie.vn/title/dao-hai-tac'),
          ),
          '/title/dao-hai-tac',
        );
        expect(
          normalizeDeepLinkUri(
            Uri.parse('https://app.movie.vn/watch/mai?episodeId=ep-3'),
          ),
          '/watch/mai?episodeId=ep-3',
        );
        expect(
          normalizeDeepLinkUri(
            Uri.parse('https://app.movie.vn/party?code=abc123'),
          ),
          '/party/ABC123',
        );
        expect(
          normalizeDeepLinkUri(
            Uri.parse('https://app.movie.vn/handoff/h-42'),
          ),
          '/handoff/h-42',
        );
        expect(
          normalizeDeepLinkUri(Uri.parse('https://example.com/unrelated/page')),
          isNull,
        );

        expect(
          normalizeDeepLinkUri(Uri.parse('/downloads'), isWeb: true),
          '/library?tab=0',
        );
        expect(
          normalizeDeepLinkUri(Uri.parse('/downloads'), isWeb: false),
          '/library?tab=3',
        );
        expect(
          normalizeDeepLinkUri(
            Uri.parse('web+movieplatform://downloads'),
            isWeb: true,
          ),
          '/library?tab=0',
        );

        expect(
          resolveSearchInitialQuery({
            'q': '   ',
            'title': 'Mai 2026',
            'url': 'https://example.com',
          }),
          'Mai 2026',
        );
        expect(
          resolveSearchInitialQuery({
            'q': '',
            'title': '',
            'url': 'https://example.com/review',
          }),
          'https://example.com/review',
        );

        expect(
          isWebOAuthCallbackUri(
            Uri.parse('https://app.movie.vn/party?code=ABC123'),
          ),
          isFalse,
        );
        expect(
          isWebOAuthCallbackUri(
            Uri.parse('https://app.movie.vn/?code=oauth-code'),
          ),
          isTrue,
        );
        expect(
          isWebOAuthCallbackUri(
            Uri.parse('https://app.movie.vn/auth/callback?code=oauth-code'),
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'NotificationsScreen supports system filter, optimistic read revert on error, intuitive mute switch, Quiet Hours validation & Web Push toggle',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final auth = _PerfTestAuthSession();
        addTearDown(auth.dispose);

        var savedPushCount = 0;
        var deletedPushCount = 0;
        final apiClient = ApiClient(
          baseUrlProvider: () => auth.apiBaseUrl,
          tokenProvider: auth.getValidAccessToken,
          httpClient: MockClient((request) async {
            if (request.url.path == '/v1/notifications' &&
                request.method == 'GET') {
              return http.Response.bytes(
                utf8.encode(
                  jsonEncode({
                    'items': [
                      {
                        'id': 'notif-sys',
                        'title': 'Bảo trì hệ thống',
                        'body': 'Hệ thống sẽ nâng cấp lúc 02:00.',
                        'category': 'system',
                        'isRead': false,
                        'createdAt': '2026-12-26T10:00:00.000Z',
                      },
                      {
                        'id': 'notif-ep',
                        'title': 'Có tập mới',
                        'body': 'Tập 10 đã phát hành.',
                        'category': 'episode_update',
                        'isRead': false,
                        'createdAt': '2026-12-26T09:00:00.000Z',
                      },
                    ],
                    'unreadCount': 2,
                  }),
                ),
                200,
                headers: const {
                  'content-type': 'application/json; charset=utf-8',
                },
              );
            }
            if (request.url.path == '/v1/notifications/notif-sys/read' &&
                request.method == 'PATCH') {
              return http.Response.bytes(
                utf8.encode(jsonEncode({'message': 'Không thể cập nhật trạng thái đọc'})),
                500,
                headers: const {
                  'content-type': 'application/json; charset=utf-8',
                },
              );
            }
            if (request.url.path == '/v1/notifications/push-config' &&
                request.method == 'GET') {
              return http.Response.bytes(
                utf8.encode(
                  jsonEncode({
                    'enabled': true,
                    'publicKey': 'BEl-test-vapid-public-key',
                  }),
                ),
                200,
                headers: const {
                  'content-type': 'application/json; charset=utf-8',
                },
              );
            }
            if (request.url.path == '/v1/notifications/push-subscription' &&
                request.method == 'POST') {
              savedPushCount += 1;
              return http.Response('{}', 200);
            }
            if (request.url.path == '/v1/notifications/push-subscription' &&
                request.method == 'DELETE') {
              deletedPushCount += 1;
              return http.Response('{}', 200);
            }
            return http.Response('{}', 200);
          }),
        );
        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: inMemoryDatabasePath,
        );
        final settingsRepo = _InMemorySettingsRepository(localDb: localDb);
        addTearDown(settingsRepo.dispose);
        final commercialRepo = CommercialRepository(
          apiClient: apiClient,
          authSession: auth,
        );
        final pushService = _FakeWebPushService();

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: NotificationsScreen(
              commercialRepository: commercialRepo,
              settingsRepository: settingsRepo,
              webPushService: pushService,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Thông báo (2)'), findsOneWidget);
        await tester.drag(find.byType(ListView).first, const Offset(-400, 0));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(ChoiceChip, 'Hệ thống'), findsOneWidget);

        await tester.tap(find.widgetWithText(ChoiceChip, 'Hệ thống'));
        await tester.pumpAndSettle();
        expect(find.text('Bảo trì hệ thống'), findsOneWidget);
        expect(find.text('Có tập mới'), findsNothing);

        await tester.tap(find.text('Bảo trì hệ thống'));
        await tester.pumpAndSettle();
        expect(find.text('Thông báo (2)'), findsOneWidget);
        expect(find.byType(SnackBar), findsOneWidget);

        await tester.tap(find.byIcon(Icons.tune_rounded));
        await tester.pumpAndSettle();

        expect(find.text('Thông báo đẩy trình duyệt'), findsOneWidget);
        expect(find.text('Chưa bật'), findsOneWidget);
        expect(find.text('Nhận thông báo theo nhóm'), findsOneWidget);

        await tester.tap(find.widgetWithText(SwitchListTile, 'Thông báo đẩy trình duyệt'));
        await tester.pumpAndSettle();
        expect(savedPushCount, 1);
        expect(find.text('Đang bật trên trình duyệt này'), findsOneWidget);

        await tester.tap(find.widgetWithText(SwitchListTile, 'Thông báo đẩy trình duyệt'));
        await tester.pumpAndSettle();
        expect(deletedPushCount, 1);
        expect(find.text('Chưa bật'), findsOneWidget);

        final sysSwitchFinder = find.widgetWithText(SwitchListTile, 'Hệ thống');
        expect(tester.widget<SwitchListTile>(sysSwitchFinder).value, isTrue);
        await tester.ensureVisible(sysSwitchFinder);
        await tester.tap(sysSwitchFinder);
        await tester.pumpAndSettle();
        expect(settingsRepo.current.mutedNotificationTypes, contains('system'));
        expect(tester.widget<SwitchListTile>(sysSwitchFinder).value, isFalse);
        expect(find.text('Đã tắt nhóm này'), findsOneWidget);

        await tester.tap(sysSwitchFinder);
        await tester.pumpAndSettle();
        expect(settingsRepo.current.mutedNotificationTypes, isNot(contains('system')));
        expect(tester.widget<SwitchListTile>(sysSwitchFinder).value, isTrue);

        final quietSwitchFinder = find.widgetWithText(SwitchListTile, 'Giờ yên tĩnh');
        await tester.ensureVisible(quietSwitchFinder);
        await tester.tap(quietSwitchFinder);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<String>('quiet-hours-start-22')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('quiet-hours-end-7')), findsOneWidget);

        await settingsRepo.update(
          settingsRepo.current.copyWith(
            quietHoursStartHour: 7,
            quietHoursEndHour: 8,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('quiet-hours-start-7')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('quiet-hours-end-8')),
          findsOneWidget,
        );

        final startDropdown =
            find.byKey(const ValueKey<String>('quiet-hours-start-7'));
        await tester.ensureVisible(startDropdown);
        await tester.tap(startDropdown);
        await tester.pumpAndSettle();
        await tester.tap(find.text('08:00').last);
        await tester.pumpAndSettle();
        expect(settingsRepo.current.quietHoursStartHour, 8);
        expect(settingsRepo.current.quietHoursEndHour, 9);
        expect(
          find.text('Giờ bắt đầu và kết thúc cần khác nhau'),
          findsOneWidget,
        );
      },
    );
  });
}

class _InMemorySettingsRepository extends SettingsRepository {
  _InMemorySettingsRepository({required super.localDb});

  AppSettings _state = const AppSettings();

  @override
  AppSettings get current => _state;

  @override
  Future<void> load() async {
    notifyListeners();
  }

  @override
  Future<void> update(AppSettings next) async {
    _state = next;
    notifyListeners();
  }
}

class _FakeWebPushService extends WebPushService {
  String _permission = 'default';
  WebPushSubscriptionData? _subscription;

  @override
  bool get isSupported => true;

  @override
  Future<String> getPermissionState() async => _permission;

  @override
  Future<WebPushSubscriptionData?> getCurrentSubscription() async =>
      _subscription;

  @override
  Future<WebPushSubscriptionData?> subscribe(String vapidPublicKeyBase64Url) async {
    _permission = 'granted';
    _subscription = const WebPushSubscriptionData(
      endpoint: 'https://push.example.org/sub/wave3',
      p256dh: 'p256dh-wave3',
      auth: 'auth-wave3',
    );
    return _subscription;
  }

  @override
  Future<String?> unsubscribe() async {
    final prev = _subscription?.endpoint;
    _subscription = null;
    return prev;
  }
}
