import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/offline_repository.dart';
import 'package:movie_client_app/data/repositories/playback_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/domain/ports/window_control_port.dart';
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/player/app_player_engine.dart';
import 'package:movie_client_app/core/connectivity_monitor.dart';
import 'package:movie_client_app/core/platform/platform_info.dart';
import 'package:movie_client_app/data/services/realtime_events_service.dart';
import 'package:movie_client_app/ui/core/app_shell.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/core/title_card.dart';
import 'package:movie_client_app/ui/core/tv_focus_utils.dart';
import 'package:movie_client_app/ui/features/search/search_screen.dart';
import 'package:movie_client_app/ui/features/watch/watch_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _RemoteTestPlayerEngine implements AppPlayerEngine {
  final _controller = StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  int playCalls = 0;
  int pauseCalls = 0;
  final List<Duration> seeks = [];
  bool disposed = false;

  void _emit(PlayerSnapshot next) {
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
      const SizedBox(key: ValueKey('remote-video-view'));

  @override
  PlayerSnapshot get currentSnapshot => _snapshot;

  @override
  Future<void> dispose() async {
    disposed = true;
    await _controller.close();
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<void> load(PlayerMediaSource source) async {
    _emit(
      _snapshot.copyWith(
        status: PlayerStatus.playing,
        position: const Duration(seconds: 60),
        duration: const Duration(minutes: 20),
      ),
    );
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    _emit(_snapshot.copyWith(status: PlayerStatus.paused));
  }

  @override
  Future<void> play() async {
    playCalls++;
    _emit(_snapshot.copyWith(status: PlayerStatus.playing));
  }

  @override
  Future<void> seekTo(Duration position) async {
    seeks.add(position);
    _emit(_snapshot.copyWith(position: position));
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
    _emit(_snapshot.copyWith(volume: volume));
  }

  @override
  Stream<PlayerSnapshot> get snapshotStream => _controller.stream;
}

class _RemoteTestWindowControl implements WindowControlPort {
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

class _RemoteTestAuthSession extends ChangeNotifier implements AuthSessionPort {
  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => null;

  @override
  AuthSession? get currentSession => null;

  @override
  String? get currentUserId => null;

  @override
  String getDeviceName() => 'AndroidBox-Test';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-android-box-test';

  @override
  String getPlatformName() => 'android';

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

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Android Box / TV Remote shared widgets', () {
    testWidgets(
      'TitleCard accepts D-Pad focus with gold border/play overlay and activates on Select, Enter, and Space',
      (tester) async {
        var tapCount = 0;
        final focusNode = FocusNode();
        addTearDown(focusNode.dispose);

        const sample = TitleSummary(
          id: 'tv-card-1',
          slug: 'remote-focus-movie',
          title: 'Phim Điều Khiển TV',
          type: TitleType.movie,
          releaseYear: 2026,
          genres: [],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: Center(
                child: TitleCard(
                  title: sample,
                  onTap: () => tapCount++,
                ),
              ),
            ),
          ),
        );

        final focusable = tester.widget<TvFocusable>(find.byType(TvFocusable));
        expect(focusable.onTap, isNotNull);

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
        final focusedBoxes = tester.widgetList<DecoratedBox>(
          find.descendant(
            of: find.byType(TitleCard),
            matching: find.byType(DecoratedBox),
          ),
        );
        expect(
          focusedBoxes.any((box) {
            final dec = box.decoration;
            return dec is BoxDecoration &&
                dec.boxShadow != null &&
                dec.border is Border &&
                (dec.border! as Border).top.color == AppTheme.primary &&
                (dec.border! as Border).top.width == 2.5;
          }),
          isTrue,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pump();
        expect(tapCount, 1);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(tapCount, 2);

        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(tapCount, 3);
      },
    );

    testWidgets(
      'AppShell crosses D-Pad Right from NavigationRail to content and Left back to NavigationRail, while excluding offstage branch focus',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final contentBtnNode = FocusNode(debugLabel: 'content-btn');
        addTearDown(contentBtnNode.dispose);
        final offstageBtnNode = FocusNode(debugLabel: 'offstage-btn');
        addTearDown(offstageBtnNode.dispose);

        final router = GoRouter(
          initialLocation: '/',
          routes: [
            StatefulShellRoute(
              navigatorContainerBuilder: (context, navigationShell, children) {
                return IndexedStack(
                  index: navigationShell.currentIndex,
                  children: [
                    for (var i = 0; i < children.length; i++)
                      ExcludeFocus(
                        excluding: i != navigationShell.currentIndex,
                        child: TickerMode(
                          enabled: i == navigationShell.currentIndex,
                          child: children[i],
                        ),
                      ),
                  ],
                );
              },
              builder: (context, _, navigationShell) => AppShell(
                navigationShell: navigationShell,
              ),
              branches: [
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/',
                      builder: (_, _) => Scaffold(
                        body: Center(
                          child: FilledButton(
                            focusNode: contentBtnNode,
                            onPressed: () {},
                            child: const Text('CONTENT_ACTION'),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/search',
                      builder: (_, _) => Scaffold(
                        body: Center(
                          child: FilledButton(
                            focusNode: offstageBtnNode,
                            onPressed: () {},
                            child: const Text('OFFSTAGE_ACTION'),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          MaterialApp.router(
            theme: AppTheme.dark(),
            routerConfig: router,
          ),
        );
        await tester.pumpAndSettle();

        contentBtnNode.requestFocus();
        await tester.pump();
        expect(contentBtnNode.hasPrimaryFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(contentBtnNode.hasPrimaryFocus, isFalse);
        expect(offstageBtnNode.hasPrimaryFocus, isFalse);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(contentBtnNode.hasPrimaryFocus, isTrue);
        expect(offstageBtnNode.hasPrimaryFocus, isFalse);
      },
    );

    testWidgets(
      'TvTextFieldEscape escapes ArrowUp/ArrowDown, edge ArrowLeft/ArrowRight, and Escape while keeping mid-text arrows',
      (tester) async {
        final aboveNode = FocusNode(debugLabel: 'above');
        final belowNode = FocusNode(debugLabel: 'below');
        final leftNode = FocusNode(debugLabel: 'left');
        final rightNode = FocusNode(debugLabel: 'right');
        final textNode = FocusNode(debugLabel: 'field');
        final controller = TextEditingController(text: 'abc');
        addTearDown(() {
          aboveNode.dispose();
          belowNode.dispose();
          leftNode.dispose();
          rightNode.dispose();
          textNode.dispose();
          controller.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ElevatedButton(
                    focusNode: aboveNode,
                    onPressed: () {},
                    child: const Text('ABOVE'),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      ElevatedButton(
                        focusNode: leftNode,
                        onPressed: () {},
                        child: const Text('LEFT'),
                      ),
                      SizedBox(
                        width: 220,
                        child: TvTextFieldEscape(
                          controller: controller,
                          focusNode: textNode,
                          builder: (context, focusNode) => TextField(
                            focusNode: focusNode,
                            controller: controller,
                          ),
                        ),
                      ),
                      ElevatedButton(
                        focusNode: rightNode,
                        onPressed: () {},
                        child: const Text('RIGHT'),
                      ),
                    ],
                  ),
                  ElevatedButton(
                    focusNode: belowNode,
                    onPressed: () {},
                    child: const Text('BELOW'),
                  ),
                ],
              ),
            ),
          ),
        );

        textNode.requestFocus();
        await tester.pump();
        controller.selection = const TextSelection.collapsed(offset: 1);
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(textNode.hasPrimaryFocus, isTrue);

        controller.selection = const TextSelection.collapsed(offset: 0);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(leftNode.hasPrimaryFocus, isTrue);

        // Return right from leftNode to textNode naturally (clears directional history),
        // then move caret to end and escape right to rightNode.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(textNode.hasPrimaryFocus, isTrue);
        controller.selection = const TextSelection.collapsed(offset: 3);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(rightNode.hasPrimaryFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(textNode.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(belowNode.hasPrimaryFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(textNode.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(aboveNode.hasPrimaryFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(textNode.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(textNode.hasPrimaryFocus, isFalse);

        textNode.requestFocus();
        await tester.pump();
        final goBackResult = textNode.onKeyEvent?.call(
          textNode,
          const KeyDownEvent(
            physicalKey: PhysicalKeyboardKey.browserBack,
            logicalKey: LogicalKeyboardKey.goBack,
            timeStamp: Duration.zero,
          ),
        );
        await tester.pump();
        expect(goBackResult, KeyEventResult.handled);
        expect(textNode.hasPrimaryFocus, isFalse);
      },
    );

    testWidgets(
      'TvFriendlySlider escapes vertically on ArrowUp/ArrowDown while preserving slider horizontal focus',
      (tester) async {
        final topBtn = FocusNode(debugLabel: 'top');
        final bottomBtn = FocusNode(debugLabel: 'bottom');
        final sliderNode = FocusNode(debugLabel: 'slider');
        addTearDown(() {
          topBtn.dispose();
          bottomBtn.dispose();
          sliderNode.dispose();
        });

        var value = 0.5;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: StatefulBuilder(
              builder: (context, setState) => Scaffold(
                body: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    ElevatedButton(
                      focusNode: topBtn,
                      onPressed: () {},
                      child: const Text('TOP'),
                    ),
                    TvFriendlySlider(
                      focusNode: sliderNode,
                      builder: (context, focusNode) => Slider(
                        focusNode: focusNode,
                        value: value,
                        onChanged: (next) => setState(() => value = next),
                      ),
                    ),
                    ElevatedButton(
                      focusNode: bottomBtn,
                      onPressed: () {},
                      child: const Text('BOTTOM'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        sliderNode.requestFocus();
        await tester.pump();
        expect(sliderNode.hasPrimaryFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(bottomBtn.hasPrimaryFocus, isTrue);

        // Navigate back up naturally: bottomBtn -> slider -> topBtn.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(sliderNode.hasPrimaryFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(topBtn.hasPrimaryFocus, isTrue);
      },
    );
  });

  group('WatchScreen Android Box remote control & exit safety', () {
    testWidgets(
      'WatchScreen supports media keys, non-HUD D-Pad seek/play, passes arrows through when HUD is visible, and deduplicates exit flush/pop',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final auth = _RemoteTestAuthSession();
        addTearDown(auth.dispose);

        var progressFlushCount = 0;
        final apiClient = ApiClient(
          baseUrlProvider: () => auth.apiBaseUrl,
          tokenProvider: auth.getValidAccessToken,
          httpClient: MockClient((request) async {
            if (request.url.path == '/v1/catalog/titles/tv-demo') {
                return http.Response.bytes(
                  utf8.encode(
                    jsonEncode({
                      'id': 't-tv-1',
                      'slug': 'tv-demo',
                      'title': 'TV Remote Demo',
                      'type': 'series',
                      'releaseYear': 2026,
                      'genres': const [],
                      'seasons': const [],
                      'episodes': [
                        {
                          'id': 'ep-1',
                          'slug': 'tap-1',
                          'episodeNumber': 1,
                          'title': 'Tập 1',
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
                    'sessionId': 'sess-tv-1',
                    'episodeId': 'ep-1',
                    'streamType': 'hls',
                    'manifestUrl': 'https://example.com/demo.m3u8',
                    'directManifestUrl': 'https://example.com/demo.m3u8',
                    'maxResolution': '1080p',
                    'resumePositionSeconds': 60,
                    'subtitles': const [],
                    'capabilities': {
                      'supportsNativeControls': true,
                      'supportsSubtitles': true,
                      'supportsAiDubbing': false,
                      'supportsDownload': false,
                      'supportsWatchParty': false,
                      'supportsProgressTracking': true,
                    },
                    'expiresAt': '2030-01-01T00:00:00.000Z',
                    'activeSourceId': 'src-1',
                    'sources': [
                      {
                        'id': 'src-1',
                        'label': 'Máy chủ trực tiếp',
                        'serverName': 'Native 1',
                        'streamType': 'hls',
                        'manifestUrl': 'https://example.com/demo.m3u8',
                        'directManifestUrl': 'https://example.com/demo.m3u8',
                        'isDefault': true,
                      },
                    ],
                  }),
                ),
                200,
                headers: const {'content-type': 'application/json; charset=utf-8'},
              );
            }
            if (request.url.path.startsWith('/v1/playback/session/') &&
                request.method == 'DELETE') {
              return http.Response(
                jsonEncode({'ok': true}),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'},
              );
            }
            if (request.url.path.contains('/v1/activity/progress')) {
              progressFlushCount++;
              return http.Response('{}', 200);
            }
            return http.Response('{}', 200);
          }),
        );
        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: inMemoryDatabasePath,
        );

        final catalogRepo = CatalogRepository(
          apiClient: apiClient,
          activeProfileIdProvider: () => 'default',
        );
        final playbackRepo = PlaybackRepository(
          apiClient: apiClient,
          authSession: auth,
          activeProfileIdProvider: () => 'default',
        );
        final offlineRepo = OfflineRepository(
          apiClient: apiClient,
          authSession: auth,
          localDb: localDb,
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        );

        final engine = _RemoteTestPlayerEngine();
        final router = GoRouter(
          initialLocation: '/watch/tv-demo',
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Scaffold(
                body: Center(child: Text('HOME_AFTER_WATCH')),
              ),
            ),
            GoRoute(
              path: '/watch/:slug',
              builder: (_, state) => WatchScreen(
                slug: state.pathParameters['slug']!,
                catalogRepository: catalogRepo,
                playbackRepository: playbackRepo,
                offlineRepository: offlineRepo,
                authSession: auth,
                windowControl: _RemoteTestWindowControl(),
                playerEngineFactory: () => engine,
              ),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          MaterialApp.router(
            theme: AppTheme.dark(),
            routerConfig: router,
          ),
        );
        await tester.pump();
        for (var i = 0; i < 20 && !engine.currentSnapshot.isPlaying; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(
          engine.currentSnapshot.isPlaying,
          isTrue,
          reason:
              'texts=${tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).whereType<String>().toList()}',
        );

        // Hardware media keys work even while controls are visible in windowed mode.
        await tester.sendKeyEvent(LogicalKeyboardKey.mediaFastForward);
        await tester.pump();
        expect(engine.seeks.isNotEmpty, isTrue);
        expect(engine.seeks.last, const Duration(seconds: 70));

        await tester.sendKeyEvent(LogicalKeyboardKey.mediaRewind);
        await tester.pump();
        expect(engine.seeks.last, const Duration(seconds: 60));

        final playBeforeMedia = engine.playCalls;
        final pauseBeforeMedia = engine.pauseCalls;
        await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
        await tester.pump();
        expect(engine.playCalls + engine.pauseCalls, playBeforeMedia + pauseBeforeMedia + 1);

        // Enter fullscreen, ensure video is playing, and wait for controls to auto-hide.
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.pump();
        if (!engine.currentSnapshot.isPlaying) {
          await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
          await tester.pump();
        }
        await tester.pump(const Duration(seconds: 5));

        final hiddenExcludeNodes = tester.widgetList<ExcludeFocus>(
          find.byType(ExcludeFocus),
        );
        expect(hiddenExcludeNodes.any((w) => w.excluding), isTrue);

        // In fullscreen with HUD hidden, holding ArrowRight keeps seeking on repeats.
        final seekCountBefore = engine.seeks.length;
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(engine.seeks.length, seekCountBefore + 1);

        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(engine.seeks.length, seekCountBefore + 2);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();

        // Let HUD auto-hide again, then confirm Select toggles play/pause.
        await tester.pump(const Duration(seconds: 5));
        final playPauseBefore = engine.playCalls + engine.pauseCalls;
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pump();
        expect(engine.playCalls + engine.pauseCalls, playPauseBefore + 1);

        // While paused, HUD is visible/pinned; ArrowRight must NOT be stolen to seek video.
        final seeksWhileHudOpen = engine.seeks.length;
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(engine.seeks.length, seeksWhileHudOpen);

        // Rapid double back closes fullscreen, then exits WatchScreen once without double-popping.
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.binding.handlePopRoute();
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('HOME_AFTER_WATCH'), findsOneWidget);
        expect(progressFlushCount, lessThanOrEqualTo(1));
      },
    );
  });

  group('Wave 3 TV Search escape, modal guard & overscan', () {
    testWidgets(
      'SearchScreen D-Pad Left at cursor 0 escapes to NavigationRail and highlights rail focus',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final auth = _RemoteTestAuthSession();
        addTearDown(auth.dispose);

        final apiClient = ApiClient(
          baseUrlProvider: () => auth.apiBaseUrl,
          tokenProvider: auth.getValidAccessToken,
          httpClient: MockClient((request) async {
            return http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'items': const [],
                  'total': 0,
                  'genres': const [],
                  'countries': const [],
                  'trending': const [],
                }),
              ),
              200,
              headers: const {'content-type': 'application/json; charset=utf-8'},
            );
          }),
        );
        final catalogRepo = CatalogRepository(
          apiClient: apiClient,
          activeProfileIdProvider: () => 'default',
        );

        final router = GoRouter(
          initialLocation: '/search',
          routes: [
            StatefulShellRoute(
              navigatorContainerBuilder: (context, navigationShell, children) {
                return IndexedStack(
                  index: navigationShell.currentIndex,
                  children: children,
                );
              },
              builder: (context, _, navigationShell) => AppShell(
                navigationShell: navigationShell,
              ),
              branches: [
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/',
                      builder: (_, _) => const Scaffold(
                        body: Center(child: Text('HOME_TAB')),
                      ),
                    ),
                  ],
                ),
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/shorts',
                      builder: (_, _) => const Scaffold(
                        body: Center(child: Text('SHORTS_TAB')),
                      ),
                    ),
                  ],
                ),
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/search',
                      builder: (_, _) => SearchScreen(
                        catalogRepository: catalogRepo,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          MaterialApp.router(
            theme: AppTheme.dark(),
            routerConfig: router,
          ),
        );
        await tester.pumpAndSettle();

        final textFieldFinder = find.byType(TextField);
        expect(textFieldFinder, findsOneWidget);
        await tester.enterText(textFieldFinder, 'abc');
        await tester.pump();

        final editable = tester.widget<TextField>(textFieldFinder);
        final controller = editable.controller!;
        final textFocusNode = editable.focusNode!;
        expect(textFocusNode.hasPrimaryFocus, isTrue);

        controller.selection = const TextSelection.collapsed(offset: 1);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(textFocusNode.hasPrimaryFocus, isTrue);

        controller.selection = const TextSelection.collapsed(offset: 0);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(textFocusNode.hasPrimaryFocus, isFalse);

        final focusedContext = FocusManager.instance.primaryFocus?.context;
        expect(focusedContext, isNotNull);
        expect(
          focusedContext!.findAncestorWidgetOfExactType<NavigationRail>(),
          isNotNull,
        );
      },
    );

    testWidgets(
      'GlobalOverlayHost blocks Ctrl+K / ? over open modal dialogs and shares open guard with Shortcuts dialog',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final monitor = ConnectivityMonitor(
          apiBaseUrlProvider: () => 'http://localhost:4000',
        );
        addTearDown(monitor.dispose);

        late BuildContext pageContext;
        final router = GoRouter(
          initialLocation: '/',
          routes: [
            GoRoute(
              path: '/',
              builder: (context, _) {
                pageContext = context;
                return const Scaffold(
                  body: Center(child: Text('ROOT_HOME')),
                );
              },
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          MaterialApp.router(
            theme: AppTheme.dark(),
            routerConfig: router,
            builder: (context, child) => GlobalOverlayHost(
              router: router,
              connectivityMonitor: monitor,
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        unawaited(
          showDialog<void>(
            context: pageContext,
            builder: (_) => const AlertDialog(title: Text('BLOCKING_MODAL')),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('BLOCKING_MODAL'), findsOneWidget);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(
          find.text('Tìm phim, mở trang hoặc đổi cài đặt...'),
          findsNothing,
        );

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.slash);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.text('Bảng phím tắt'), findsNothing);

        Navigator.of(pageContext, rootNavigator: true).pop();
        await tester.pumpAndSettle();
        expect(find.text('BLOCKING_MODAL'), findsNothing);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(
          find.text('Tìm phim, mở trang hoặc đổi cài đặt...'),
          findsOneWidget,
        );

        await tester.enterText(find.byType(TextField), 'phim tat');
        await tester.pumpAndSettle();
        expect(find.text('Xem bảng phím tắt'), findsOneWidget);

        await tester.tap(find.text('Xem bảng phím tắt'));
        await tester.pumpAndSettle();
        expect(find.text('Bảng phím tắt'), findsWidgets);
        expect(find.text('Lưu danh sách'), findsOneWidget);
        expect(find.text('Tắt / bật tiếng'), findsOneWidget);
        expect(find.text('Danh sách tập'), findsOneWidget);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(
          find.text('Tìm phim, mở trang hoặc đổi cài đặt...'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'GlobalOverlayHost wraps offline banner and realtime notification toast in TvOverscanGuard on Android TV',
      (tester) async {
        PlatformInfo.setAndroidTv(true);
        addTearDown(() => PlatformInfo.setAndroidTv(false));

        final monitor = ConnectivityMonitor(
          apiBaseUrlProvider: () => 'http://localhost:4000',
        );
        addTearDown(monitor.dispose);
        final auth = _RemoteTestAuthSession();
        addTearDown(auth.dispose);
        final realtime = RealtimeEventsService(authSession: auth);
        addTearDown(realtime.dispose);

        final router = GoRouter(
          initialLocation: '/',
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Scaffold(
                body: Center(child: Text('TV_HOME')),
              ),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          MaterialApp.router(
            theme: AppTheme.dark(),
            routerConfig: router,
            builder: (context, child) => GlobalOverlayHost(
              router: router,
              connectivityMonitor: monitor,
              realtimeEventsService: realtime,
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        monitor.reportNetworkOffline();
        await tester.pump();
        expect(find.text('Không có kết nối mạng'), findsOneWidget);
        expect(
          find.ancestor(
            of: find.text('Không có kết nối mạng'),
            matching: find.byType(TvOverscanGuard),
          ),
          findsOneWidget,
        );
      },
    );
  });
}
