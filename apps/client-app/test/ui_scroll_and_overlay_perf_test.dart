import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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
import 'package:movie_client_app/player/ai_dubbing_engine.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/player/app_player_engine.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/core/fade_in_network_image.dart';
import 'package:movie_client_app/ui/core/title_card.dart';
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
  }) async =>
      false;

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
}
