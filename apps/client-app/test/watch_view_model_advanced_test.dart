import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/commercial_repository.dart';
import 'package:movie_client_app/data/repositories/offline_repository.dart';
import 'package:movie_client_app/data/repositories/playback_repository.dart';
import 'package:movie_client_app/data/repositories/review_repository.dart';
import 'package:movie_client_app/data/repositories/settings_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/data/services/realtime_events_service.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/commercial_models.dart';
import 'package:movie_client_app/domain/models/offline_models.dart';
import 'package:movie_client_app/domain/models/playback_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/domain/ports/window_control_port.dart';
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/ai_dubbing_engine.dart';
import 'package:movie_client_app/player/ai_dubbing_models.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/player/app_player_engine.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/features/watch/watch_screen.dart';
import 'package:movie_client_app/ui/features/watch/watch_view_model.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakePlayerEngine implements AppPlayerEngine {
  final _controller = StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  final List<PlayerMediaSource> loadedSources = [];
  final List<String> qualitySelections = [];
  final List<VideoFitMode> fitModes = [];
  final List<SubtitleStyleConfig> subtitleStyles = [];
  final List<SubtitleTrack> externalSubtitles = [];
  final List<double> subtitleDelays = [];
  final List<double> volumeCalls = [];
  int pauseCalls = 0;
  int playCalls = 0;
  int captureFrameCalls = 0;
  Uint8List? fakeFrameBytes;
  bool disposed = false;

  void emitSnapshot(PlayerSnapshot next) {
    _snapshot = next;
    _controller.add(next);
  }

  @override
  Widget buildVideoView({
    Key? key,
    BoxFit fit = BoxFit.contain,
    SubtitleStyleConfig? subtitleStyle,
  }) =>
      const SizedBox.shrink();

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
    loadedSources.add(source);
    emitSnapshot(
      _snapshot.copyWith(
        status: PlayerStatus.playing,
        position: source.initialPosition,
        duration: const Duration(minutes: 20),
        videoQualities: const [
          VideoQualityOption(id: 'auto', label: 'Tự động'),
          VideoQualityOption(id: '1080', label: '1080p', height: 1080),
          VideoQualityOption(id: '720', label: '720p', height: 720),
        ],
        selectedQualityId: 'auto',
      ),
    );
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    emitSnapshot(_snapshot.copyWith(status: PlayerStatus.paused));
  }

  @override
  Future<void> play() async {
    playCalls++;
    emitSnapshot(_snapshot.copyWith(status: PlayerStatus.playing));
  }

  @override
  Future<void> seekTo(Duration position) async {
    emitSnapshot(_snapshot.copyWith(position: position));
  }

  @override
  Future<void> selectSubtitle(SubtitleTrack? track) async {}

  @override
  Future<void> addExternalSubtitle(SubtitleTrack track) async {
    externalSubtitles.add(track);
  }

  @override
  Future<void> setSubtitleStyle(SubtitleStyleConfig style) async {
    subtitleStyles.add(style);
  }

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
  Future<Uint8List?> captureFrame() async {
    captureFrameCalls++;
    return fakeFrameBytes;
  }

  @override
  Future<void> setSubtitleDelay(double delaySeconds) async {
    subtitleDelays.add(delaySeconds);
  }

  @override
  Future<void> selectVideoQuality(String qualityId) async {
    qualitySelections.add(qualityId);
    emitSnapshot(_snapshot.copyWith(selectedQualityId: qualityId));
  }

  @override
  Future<void> selectAudioTrack(String trackId) async {
    emitSnapshot(_snapshot.copyWith(selectedAudioTrackId: trackId));
  }

  @override
  Future<void> setFitMode(VideoFitMode mode) async {
    fitModes.add(mode);
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    emitSnapshot(_snapshot.copyWith(playbackSpeed: speed));
  }

  @override
  Future<void> setVolume(double volume) async {
    volumeCalls.add(volume);
    emitSnapshot(_snapshot.copyWith(volume: volume));
  }

  @override
  Stream<PlayerSnapshot> get snapshotStream => _controller.stream;
}

class _FakeAiDubbingEngine implements AiDubbingEngine {
  final List<String> playedUrls = [];
  final List<String> prefetchedUrls = [];
  final List<double> rates = [];
  final List<bool> preservePitches = [];
  final List<double> volumes = [];
  int primeCalls = 0;
  int pauseCalls = 0;
  int resumeCalls = 0;
  int stopCalls = 0;
  int releaseCalls = 0;
  int cancelPrefetchCalls = 0;
  bool disposed = false;
  Future<void> Function()? onPrimeHook;
  Future<void> Function()? onPlayUrlHook;
  VoidCallback? _onCompleted;
  VoidCallback? _onAutoplayBlocked;
  VoidCallback? _onError;

  void triggerCompleted() {
    final cb = _onCompleted;
    _onCompleted = null;
    _onError = null;
    cb?.call();
  }

  void triggerAutoplayBlocked() {
    _onAutoplayBlocked?.call();
  }

  void triggerError() {
    final errCb = _onError;
    final cb = _onCompleted;
    _onError = null;
    _onCompleted = null;
    errCb?.call();
    cb?.call();
  }

  @override
  Future<void> prime() async {
    primeCalls++;
    if (onPrimeHook != null) {await onPrimeHook!();}
  }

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
    if (onPlayUrlHook != null) {
      await onPlayUrlHook!();
    }
    if (shouldStartPlayback != null && !shouldStartPlayback()) {
      onCompleted?.call();
      return;
    }
    playedUrls.add(url);
    rates.add(rate);
    preservePitches.add(preservePitch);
    volumes.add(volume);
    _onCompleted = onCompleted;
    _onAutoplayBlocked = onAutoplayBlocked;
    _onError = onError;
    onPlaybackStarted?.call();
  }

  @override
  void prefetchUrl(String url) {
    prefetchedUrls.add(url);
  }

  @override
  void cancelPrefetches() {
    cancelPrefetchCalls++;
  }

  @override
  Future<void> setVolume(double volume) async {
    volumes.add(volume);
  }

  @override
  Future<void> setRate(double rate, {required bool preservePitch}) async {
    rates.add(rate);
    preservePitches.add(preservePitch);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
  }

  @override
  Future<void> resume() async {
    resumeCalls++;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    _onCompleted = null;
  }

  @override
  Future<void> releaseIdleResources() async {
    releaseCalls++;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    _onCompleted = null;
  }
}

class _FakeWindowControl implements WindowControlPort {
  final List<bool> alwaysOnTopCalls = [];
  final List<bool> fullscreenCalls = [];
  final List<double> brightnessCalls = [];
  final List<Map<String, Object?>> pipStateCalls = [];
  final List<Map<String, Object?>> mediaMetadataCalls = [];
  final List<Map<String, Object?>> mediaPositionCalls = [];
  final List<Map<String, Object?>> watchNextSyncCalls = [];
  final List<String> watchNextRemoveCalls = [];
  final StreamController<String> mediaCommandsController =
      StreamController<String>.broadcast();
  int pipCalls = 0;
  final ValueNotifier<bool> _isInPictureInPicture = ValueNotifier<bool>(false);

  @override
  ValueNotifier<bool> get isInPictureInPicture => _isInPictureInPicture;

  @override
  Stream<String> get mediaCommands => mediaCommandsController.stream;

  @override
  Future<bool> enterPictureInPicture({
    double? aspectWidth,
    double? aspectHeight,
    Rect? sourceRect,
    String? title,
    String? subtitle,
  }) async {
    pipCalls++;
    return true;
  }

  @override
  Future<void> setAlwaysOnTop(bool enabled) async {
    alwaysOnTopCalls.add(enabled);
  }

  @override
  Future<void> setFullscreen(bool enabled) async {
    fullscreenCalls.add(enabled);
  }

  @override
  Future<void> setKeepScreenOn(bool enabled) async {}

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
  }) async {
    pipStateCalls.add({
      'isPlaying': isPlaying,
      'autoEnterEnabled': autoEnterEnabled,
      'title': title,
      'subtitle': subtitle,
    });
    return true;
  }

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
  }) async {
    mediaMetadataCalls.add({
      'title': title,
      'subtitle': subtitle,
      'artworkUrl': artworkUrl,
      'isPlaying': isPlaying,
      'canGoNext': canGoNext,
      'canGoPrevious': canGoPrevious,
    });
    return true;
  }

  @override
  Future<void> updateMediaPositionState({
    required double durationSeconds,
    required double positionSeconds,
    double playbackRate = 1.0,
  }) async {
    mediaPositionCalls.add({
      'durationSeconds': durationSeconds,
      'positionSeconds': positionSeconds,
      'playbackRate': playbackRate,
    });
  }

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
  }) async {
    watchNextSyncCalls.add({
      'internalProviderId': internalProviderId,
      'title': title,
      'intentUri': intentUri,
      'posterArtUri': posterArtUri,
      'lastPlaybackPositionMillis': lastPlaybackPositionMillis,
      'durationMillis': durationMillis,
      'watchNextType': watchNextType,
      'contentType': contentType,
      'episodeTitle': episodeTitle,
      'seasonNumber': seasonNumber,
      'episodeNumber': episodeNumber,
      'posterAspectRatio': posterAspectRatio,
    });
    return true;
  }

  @override
  Future<bool> attachChildProcessToJob(int pid) async => false;

  @override
  Future<bool> removeWatchNextProgram(String internalProviderId) async {
    watchNextRemoveCalls.add(internalProviderId);
    return true;
  }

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
  Future<void> setScreenBrightness(double brightness) async {
    brightnessCalls.add(brightness);
  }
}

class _FakeAuthSession extends ChangeNotifier implements AuthSessionPort {
  _FakeAuthSession({
    this.token,
    this.signedIn = false,
    this.deviceFingerprint = 'test-fingerprint',
  });

  final String? token;
  final bool signedIn;
  final String deviceFingerprint;

  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => signedIn ? 'tester@example.com' : null;

  @override
  AuthSession? get currentSession => null;

  @override
  String? get currentUserId => signedIn ? 'user-1' : null;

  @override
  String getDeviceName() => 'Test-Device';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => deviceFingerprint;

  @override
  String getPlatformName() => 'windows';

  @override
  Future<String?> getValidAccessToken() async => token;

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

  group('WatchViewModel advanced features', () {
    late Directory tempDir;
    late LocalOfflineDb localDb;
    late _FakePlayerEngine fakeEngine;
    late _FakeWindowControl fakeWindow;
    late List<Map<String, dynamic>> sessionRequests;

    Future<WatchViewModel> createAndInitViewModel({
      bool withLocalDb = true,
    }) async {
      sessionRequests = [];
      http.Response jsonResponse(Object payload, [int status = 200]) {
        return http.Response.bytes(
          utf8.encode(jsonEncode(payload)),
          status,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      }

      final mockClient = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/titles/test-series') {
          return jsonResponse({
            'id': 'title-1',
            'slug': 'test-series',
            'type': 'series',
            'title': 'Phim Thử Nghiệm',
            'genres': [],
            'seasons': [],
            'episodes': [
              {
                'id': 'ep-1',
                'slug': 'tap-1',
                'episodeNumber': 1,
                'title': 'Mở đầu',
                'durationSeconds': 1200,
                'isFreePreview': true,
                'drmProtected': false,
              },
              {
                'id': 'ep-2',
                'slug': 'tap-2',
                'episodeNumber': 2,
                'title': 'Tiếp nối',
                'durationSeconds': 1200,
                'isFreePreview': true,
                'drmProtected': false,
              },
            ],
          });
        }

        if (path == '/v1/playback/session' && request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          sessionRequests.add(body);
          final epId = body['episodeId'] as String;
          final sourceId = (body['sourceId'] as String?) ?? 'src-vietsub';
          return jsonResponse({
            'sessionId': 'sess-$epId-$sourceId',
            'episodeId': epId,
            'streamType': 'hls',
            'manifestUrl': 'https://cdn.example.com/$epId/$sourceId/index.m3u8',
            'directManifestUrl':
                'https://cdn.example.com/$epId/$sourceId/index.m3u8',
            'maxResolution': '1080p',
            'resumePositionSeconds': 0,
            'subtitles': [],
            'expiresAt': '2030-01-01T00:00:00.000Z',
            'activeSourceId': sourceId,
            'sources': [
              {
                'id': 'src-vietsub',
                'label': 'Vietsub',
                'serverName': 'Server 1',
                'streamType': 'hls',
                'manifestUrl':
                    'https://cdn.example.com/$epId/src-vietsub/index.m3u8',
                'directManifestUrl':
                    'https://cdn.example.com/$epId/src-vietsub/index.m3u8',
                'isDefault': true,
              },
              {
                'id': 'src-tm',
                'label': 'Thuyết Minh',
                'serverName': 'Server 2',
                'streamType': 'hls',
                'manifestUrl':
                    'https://cdn.example.com/$epId/src-tm/index.m3u8',
                'directManifestUrl':
                    'https://cdn.example.com/$epId/src-tm/index.m3u8',
                'isDefault': false,
              },
            ],
          });
        }

        if (path.startsWith('/v1/playback/session/') &&
            request.method == 'DELETE') {
          return jsonResponse({'ok': true});
        }

        return jsonResponse({'message': 'Not found'}, 404);
      });

      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: mockClient,
      );
      final authSession = _FakeAuthSession();
      final dbToUse = withLocalDb ? localDb : null;
      final catalogRepo = CatalogRepository(
        apiClient: apiClient,
        localDb: dbToUse,
      );
      final playbackRepo = PlaybackRepository(
        apiClient: apiClient,
        authSession: authSession,
        localDb: dbToUse,
      );
      final offlineRepo = OfflineRepository(
        apiClient: apiClient,
        authSession: authSession,
        localDb: withLocalDb
            ? localDb
            : LocalOfflineDb(
                databaseFactoryOverride: databaseFactoryFfi,
                databasePathOverride: inMemoryDatabasePath,
              ),
        desktopVault: DesktopOfflineVault(),
        androidBridge: AndroidMedia3OfflineBridge(),
      );

      final vm = WatchViewModel(
        slug: 'test-series',
        catalogRepository: catalogRepo,
        playbackRepository: playbackRepo,
        offlineRepository: offlineRepo,
        authSession: authSession,
        windowControl: fakeWindow,
        playerEngine: fakeEngine,
      );
      await vm.initialize();
      return vm;
    }

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('watch_vm_test_');
      localDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(tempDir.path, 'watch_test.db'),
      );
      fakeEngine = _FakePlayerEngine();
      fakeWindow = _FakeWindowControl();
    });

    tearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await localDb.close();
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } on PathAccessException {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          try {
            await tempDir.delete(recursive: true);
          } on PathAccessException {
            // Best-effort cleanup on Windows SQLite handle release.
          }
        }
      }
    });

    testWidgets('auto-next 5s countdown advances episode and cancel aborts',
        (tester) async {
      final vm = await createAndInitViewModel(withLocalDb: false);

      expect(vm.currentEpisode?.id, 'ep-1');
      fakeEngine.emitSnapshot(
        fakeEngine.currentSnapshot.copyWith(status: PlayerStatus.completed),
      );
      await tester.pump();
      expect(vm.isAutoNextCountdownActive, isTrue);
      expect(vm.autoNextCountdownSeconds, 5);

      await tester.pump(const Duration(seconds: 2));
      expect(vm.autoNextCountdownSeconds, 3);

      vm.cancelAutoNext();
      expect(vm.isAutoNextCountdownActive, isFalse);

      await tester.pump(const Duration(seconds: 5));
      expect(vm.currentEpisode?.id, 'ep-1');

      fakeEngine.emitSnapshot(
        fakeEngine.currentSnapshot.copyWith(status: PlayerStatus.playing),
      );
      await tester.pump();
      fakeEngine.emitSnapshot(
        fakeEngine.currentSnapshot.copyWith(status: PlayerStatus.completed),
      );
      await tester.pump();
      expect(vm.autoNextCountdownSeconds, 5);

      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      expect(vm.currentEpisode?.id, 'ep-2');

      vm.dispose();
    });

    testWidgets('sleep timer pauses playback and endOfEpisode skips auto-next',
        (tester) async {
      final vm = await createAndInitViewModel(withLocalDb: false);

      vm.setSleepTimer(SleepTimerPreset.endOfEpisode);
      fakeEngine.emitSnapshot(
        fakeEngine.currentSnapshot.copyWith(status: PlayerStatus.completed),
      );
      await tester.pump();
      expect(vm.isAutoNextCountdownActive, isFalse);
      expect(vm.sleepTimerPreset, SleepTimerPreset.off);

      fakeEngine.emitSnapshot(
        fakeEngine.currentSnapshot.copyWith(status: PlayerStatus.playing),
      );
      vm.setSleepTimer(SleepTimerPreset.min15);
      expect(vm.sleepTimerRemaining, const Duration(minutes: 15));

      await tester.pump(const Duration(minutes: 15));
      expect(fakeEngine.pauseCalls, greaterThanOrEqualTo(1));
      expect(vm.sleepTimerPreset, SleepTimerPreset.off);
      expect(vm.sleepTimerRemaining, isNull);

      vm.dispose();
    });

    test('switchServer preserves current playback position', () async {
      final vm = await createAndInitViewModel();
      await vm.seekTo(const Duration(seconds: 425));

      await vm.switchServer('src-tm');
      expect(vm.selectedSourceId, 'src-tm');
      expect(vm.activeSession?.activeSourceId, 'src-tm');
      expect(sessionRequests.length, 1);
      expect(
        fakeEngine.loadedSources.last.initialPosition,
        const Duration(seconds: 425),
      );

      vm.dispose();
    });

    test('selectVideoQuality and cycleFitMode update engine and state',
        () async {
      final vm = await createAndInitViewModel();

      await vm.selectVideoQuality('720');
      expect(fakeEngine.qualitySelections, ['720']);
      expect(vm.selectedQualityId, '720');

      expect(vm.fitMode, VideoFitMode.contain);
      await vm.cycleFitMode();
      expect(vm.fitMode, VideoFitMode.cover);
      await vm.cycleFitMode();
      expect(vm.fitMode, VideoFitMode.fill);
      await vm.cycleFitMode();
      expect(vm.fitMode, VideoFitMode.contain);
      expect(fakeEngine.fitModes, [
        VideoFitMode.cover,
        VideoFitMode.fill,
        VideoFitMode.contain,
      ]);

      vm.dispose();
    });

    test('window controls toggle Always-on-Top, PiP, and restore on dispose',
        () async {
      final vm = await createAndInitViewModel();

      await vm.toggleAlwaysOnTop();
      expect(vm.isAlwaysOnTop, isTrue);
      expect(fakeWindow.alwaysOnTopCalls, [true]);

      final pipOk = await vm.enterPictureInPicture();
      expect(pipOk, isTrue);
      expect(fakeWindow.pipCalls, 1);

      if (!Platform.isAndroid) {
        await vm.toggleFullscreen();
        expect(vm.isFullscreen, isTrue);
        expect(fakeWindow.fullscreenCalls, [true]);
      }

      vm.dispose();
      expect(fakeWindow.alwaysOnTopCalls.last, isFalse);
      if (!Platform.isAndroid) {
        expect(fakeWindow.fullscreenCalls.last, isFalse);
      }
      expect(fakeEngine.disposed, isTrue);
    });

    test('adjustSubtitleDelay and resetSubtitleDelay clamp and update engine',
        () async {
      final vm = await createAndInitViewModel();

      expect(vm.subtitleDelaySeconds, 0.0);
      await vm.adjustSubtitleDelay(0.5);
      expect(vm.subtitleDelaySeconds, 0.5);
      await vm.adjustSubtitleDelay(-1.0);
      expect(vm.subtitleDelaySeconds, -0.5);
      await vm.adjustSubtitleDelay(-20.0);
      expect(vm.subtitleDelaySeconds, -10.0);
      await vm.resetSubtitleDelay();
      expect(vm.subtitleDelaySeconds, 0.0);
      expect(fakeEngine.subtitleDelays, [0.5, -0.5, -10.0, 0.0]);

      vm.dispose();
    });

    testWidgets(
        'WatchScreen full-viewport cinema layout opens slide-over Episodes and Settings panels cleanly',
        (tester) async {
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final mockClient = MockClient((request) async {
        if (request.url.path == '/v1/catalog/titles/test-series') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'id': 'title-1',
              'slug': 'test-series',
              'type': 'series',
              'title': 'Phim Điện Ảnh',
              'genres': [],
              'seasons': [],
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
                {
                  'id': 'ep-2',
                  'slug': 'tap-2',
                  'episodeNumber': 2,
                  'title': 'Tập 2',
                  'durationSeconds': 1200,
                  'isFreePreview': true,
                  'drmProtected': false,
                },
              ],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.url.path == '/v1/playback/session' &&
            request.method == 'POST') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'sessionId': 'sess-1',
              'episodeId': 'ep-1',
              'streamType': 'hls',
              'manifestUrl': 'https://cdn.example.com/ep-1/index.m3u8',
              'directManifestUrl': 'https://cdn.example.com/ep-1/index.m3u8',
              'maxResolution': '1080p',
              'resumePositionSeconds': 0,
              'subtitles': [],
              'expiresAt': '2030-01-01T00:00:00.000Z',
              'activeSourceId': 'src-1',
              'sources': [
                {
                  'id': 'src-1',
                  'label': 'Vietsub',
                  'serverName': 'Server 1',
                  'streamType': 'hls',
                  'manifestUrl': 'https://cdn.example.com/ep-1/index.m3u8',
                  'directManifestUrl':
                      'https://cdn.example.com/ep-1/index.m3u8',
                  'isDefault': true,
                },
              ],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.url.path.startsWith('/v1/playback/session/') &&
            request.method == 'DELETE') {
          return http.Response.bytes(utf8.encode('{"ok":true}'), 200);
        }
        if (request.url.path == '/v1/reviews/titles/test-series' &&
            request.method == 'GET') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'titleSlug': 'test-series',
              'userSummary': {
                'averageRating': 4.6,
                'totalReviews': 1,
                'distribution': {'5': 1, '4': 0, '3': 0, '2': 0, '1': 0},
              },
              'myReview': null,
              'externalRatings': [],
              'reviews': [
                {
                  'id': 'rev-1',
                  'titleSlug': 'test-series',
                  'authorName': 'Khán giả A',
                  'rating': 5,
                  'comment': 'Rất hấp dẫn.',
                  'origin': 'app',
                  'isMine': false,
                  'createdAt': '2026-11-27T01:00:00.000Z',
                  'updatedAt': '2026-11-27T01:00:00.000Z',
                },
              ],
              'total': 1,
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.url.path == '/v1/reviews/titles/test-series/comments' &&
            request.method == 'GET') {
          final epId = request.url.queryParameters['episodeId'];
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'titleSlug': 'test-series',
              'episodeId': epId,
              'summary': {
                'count': epId == null ? 2 : 1,
                'ratedCount': 1,
                'averageRating': 5,
              },
              'comments': [
                {
                  'id': 'cmt-ep1',
                  'titleSlug': 'test-series',
                  'episodeId': epId ?? 'ep-1',
                  'episodeNumber': 1,
                  'episodeTitle': 'Tập 1',
                  'authorName': 'Viewer 1',
                  'rating': 5,
                  'comment': 'Mở đầu cực mượt!',
                  'createdAt': '2026-11-27T01:00:00.000Z',
                  'updatedAt': '2026-11-27T01:00:00.000Z',
                  'isMine': false,
                },
              ],
              'page': 1,
              'limit': 15,
              'total': epId == null ? 2 : 1,
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('Not found', 404);
      });

      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: mockClient,
      );
      final authSession = _FakeAuthSession();
      final catalogRepo = CatalogRepository(apiClient: apiClient);
      final playbackRepo = PlaybackRepository(
        apiClient: apiClient,
        authSession: authSession,
      );
      final uiLocalDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: inMemoryDatabasePath,
      );
      final offlineRepo = OfflineRepository(
        apiClient: apiClient,
        authSession: authSession,
        localDb: uiLocalDb,
        desktopVault: DesktopOfflineVault(),
        androidBridge: AndroidMedia3OfflineBridge(),
      );
      final reviewRepo = ReviewRepository(
        apiClient: apiClient,
        authSession: authSession,
      );

      tester.view.physicalSize = const Size(1280, 720);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: WatchScreen(
            slug: 'test-series',
            catalogRepository: catalogRepo,
            playbackRepository: playbackRepo,
            offlineRepository: offlineRepo,
            reviewRepository: reviewRepo,
            authSession: authSession,
            windowControl: fakeWindow,
            playerEngineFactory: () => fakeEngine,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Phim Điện Ảnh'), findsAtLeastNWidgets(1));
      expect(find.text('Tập 1'), findsAtLeastNWidgets(1));
      expect(find.text('Tập 1/2'), findsOneWidget);
      expect(find.text('Chi tiết phim'), findsOneWidget);
      expect(find.text('Chọn tập'), findsOneWidget);
      expect(find.text('Danh sách tập'), findsNothing);

      await tester.tap(find.text('Tập 1/2'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Danh sách tập'), findsOneWidget);
      expect(find.text('Tập 2'), findsAtLeastNWidgets(1));

      // Tapping outside the slide-over panel closes it cleanly via the scrim.
      await tester.tapAt(const Offset(200, 300));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Danh sách tập'), findsNothing);

      // Opening Community slide-over panel directly inside player HUD.
      await tester.tap(find.byTooltip('Bình luận & Đánh giá'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Bình luận & Đánh giá'), findsOneWidget);
      expect(find.text('Mở đầu cực mượt!'), findsAtLeastNWidgets(1));

      await tester.tap(find.byTooltip('Đóng'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Bình luận & Đánh giá'), findsNothing);

      await tester.tap(find.byTooltip('Cài đặt phát'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Cài đặt phát'), findsOneWidget);
      expect(find.text('Tốc độ phát'), findsOneWidget);

      await tester.tap(find.byTooltip('Đóng'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Cài đặt phát'), findsNothing);

      tester.view.physicalSize = const Size(480, 800);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Phim Điện Ảnh'), findsAtLeastNWidgets(1));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await uiLocalDb.close();
    });

    test('WatchViewModel handles per-episode comments, all-episodes filter, and reviews', () async {
      final mockClient = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/titles/test-series') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'id': 'title-1',
              'slug': 'test-series',
              'type': 'series',
              'title': 'Phim Thử Nghiệm',
              'genres': [],
              'seasons': [],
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
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/playback/session' && request.method == 'POST') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'sessionId': 'sess-1',
              'episodeId': 'ep-1',
              'streamType': 'hls',
              'manifestUrl': 'https://cdn.example.com/ep-1/index.m3u8',
              'directManifestUrl': 'https://cdn.example.com/ep-1/index.m3u8',
              'maxResolution': '1080p',
              'resumePositionSeconds': 0,
              'subtitles': [],
              'expiresAt': '2030-01-01T00:00:00.000Z',
              'activeSourceId': 'src-1',
              'sources': [],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/reviews/titles/test-series' && request.method == 'GET') {
          final page = int.tryParse(request.url.queryParameters['page'] ?? '1') ?? 1;
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'titleSlug': 'test-series',
              'userSummary': {'averageRating': 4.5, 'totalReviews': 2, 'distribution': {'5': 1, '4': 1}},
              'myReview': null,
              'externalRatings': [],
              'reviews': [
                {
                  'id': 'rev-$page',
                  'titleSlug': 'test-series',
                  'authorName': 'User $page',
                  'rating': 5,
                  'comment': 'Page $page review',
                  'origin': 'app',
                  'isMine': false,
                  'createdAt': '2026-11-27T01:00:00.000Z',
                  'updatedAt': '2026-11-27T01:00:00.000Z',
                },
              ],
              'total': 2,
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/reviews/titles/test-series/comments' && request.method == 'GET') {
          final epId = request.url.queryParameters['episodeId'];
          final page = int.tryParse(request.url.queryParameters['page'] ?? '1') ?? 1;
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'titleSlug': 'test-series',
              'episodeId': epId,
              'summary': {'count': 2, 'ratedCount': 1, 'averageRating': 5},
              'comments': [
                {
                  'id': 'cmt-$page',
                  'titleSlug': 'test-series',
                  'episodeId': epId ?? 'ep-2',
                  'episodeNumber': epId == null ? 2 : 1,
                  'authorName': 'Viewer $page',
                  'rating': 5,
                  'comment': 'Comment page $page',
                  'createdAt': '2026-11-27T01:00:00.000Z',
                  'updatedAt': '2026-11-27T01:00:00.000Z',
                  'isMine': false,
                },
              ],
              'page': page,
              'limit': 15,
              'total': 2,
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/reviews/titles/test-series/comments' && request.method == 'POST') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'comment': {
                'id': 'cmt-created',
                'titleSlug': 'test-series',
                'episodeId': 'ep-1',
                'episodeNumber': 1,
                'authorName': 'Minh',
                'rating': 4,
                'comment': 'Tập 1 quá hay!',
                'createdAt': '2026-11-27T02:00:00.000Z',
                'updatedAt': '2026-11-27T02:00:00.000Z',
                'isMine': true,
              },
              'summary': {'count': 3, 'ratedCount': 2, 'averageRating': 4.5},
            })),
            201,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/reviews/titles/test-series/comments/cmt-created' && request.method == 'DELETE') {
          return http.Response.bytes(utf8.encode('{"deleted":true}'), 200);
        }
        return http.Response('Not found', 404);
      });

      final apiClient = ApiClient(baseUrl: 'http://localhost:4000', httpClient: mockClient);
      final authSession = _FakeAuthSession();
      final catalogRepo = CatalogRepository(apiClient: apiClient);
      final playbackRepo = PlaybackRepository(apiClient: apiClient, authSession: authSession);
      final offlineRepo = OfflineRepository(
        apiClient: apiClient,
        authSession: authSession,
        localDb: localDb,
        desktopVault: DesktopOfflineVault(),
        androidBridge: AndroidMedia3OfflineBridge(),
      );
      final reviewRepo = ReviewRepository(apiClient: apiClient, authSession: authSession);

      final vm = WatchViewModel(
        slug: 'test-series',
        catalogRepository: catalogRepo,
        playbackRepository: playbackRepo,
        offlineRepository: offlineRepo,
        reviewRepository: reviewRepo,
        authSession: authSession,
        windowControl: fakeWindow,
        playerEngine: fakeEngine,
      );

      await vm.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(vm.episodeCommentsResponse?.episodeId, 'ep-1');
      expect(vm.reviewsResponse?.hasMore, isTrue);

      await vm.loadMoreReviews();
      expect(vm.reviewsResponse?.reviews.map((r) => r.id), ['rev-1', 'rev-2']);

      await vm.setCommentsFilterOnlyCurrentEpisode(false);
      expect(vm.commentsOnlyCurrentEpisode, isFalse);
      expect(vm.episodeCommentsResponse?.episodeId, isNull);

      await vm.loadMoreEpisodeComments();
      expect(vm.episodeCommentsResponse?.comments.map((c) => c.id), ['cmt-1', 'cmt-2']);

      final created = await vm.submitEpisodeComment(
        authorName: 'Minh',
        rating: 4,
        comment: 'Tập 1 quá hay!',
      );
      expect(created, isTrue);
      expect(vm.episodeCommentsResponse?.comments.first.id, 'cmt-created');

      final removed = await vm.deleteEpisodeComment('cmt-created');
      expect(removed, isTrue);

      vm.dispose();
    });

    test('WatchViewModel skipIntro, rich comment reply/like/spoiler, telemetry, and broken stream report', () async {
      final recordedTelemetry = <Map<String, dynamic>>[];
      final recordedReports = <Map<String, dynamic>>[];

      final mockClient = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/titles/test-series') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'id': 'title-1',
              'slug': 'test-series',
              'type': 'series',
              'title': 'Phim Thử Nghiệm',
              'genres': [],
              'seasons': [],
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
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/playback/session' && request.method == 'POST') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'sessionId': 'sess-1',
              'episodeId': 'ep-1',
              'streamType': 'hls',
              'manifestUrl': 'https://cdn.example.com/ep-1/index.m3u8',
              'directManifestUrl': 'https://cdn.example.com/ep-1/index.m3u8',
              'maxResolution': '1080p',
              'resumePositionSeconds': 0,
              'subtitles': [],
              'skipMarkers': {
                'introStartSeconds': 10,
                'introEndSeconds': 95,
                'outroStartSeconds': 1100,
              },
              'expiresAt': '2030-01-01T00:00:00.000Z',
              'activeSourceId': 'src-1',
              'sources': [],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path.startsWith('/v1/playback/session/') &&
            request.method == 'DELETE') {
          return http.Response('{"ok":true}', 200);
        }
        if (path == '/v1/ads/schedule') {
          return http.Response('{"adFree":true,"slots":[]}', 200);
        }
        if (path == '/v1/telemetry/events' && request.method == 'POST') {
          recordedTelemetry.add(jsonDecode(request.body) as Map<String, dynamic>);
          return http.Response('{"accepted":true}', 202);
        }
        if (path == '/v1/reports' && request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          recordedReports.add(body);
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'id': 'rep-1',
              'reportType': body['reportType'],
              'status': 'open',
              'reason': body['reason'],
              'details': body['details'] ?? '',
              'createdAt': '2026-11-27T01:00:00.000Z',
              'updatedAt': '2026-11-27T01:00:00.000Z',
            })),
            201,
          );
        }
        if (path == '/v1/reviews/titles/test-series' && request.method == 'GET') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'titleSlug': 'test-series',
              'userSummary': {'averageRating': 5, 'totalReviews': 0, 'distribution': {}},
              'myReview': null,
              'externalRatings': [],
              'reviews': [],
              'total': 0,
            })),
            200,
          );
        }
        if (path == '/v1/reviews/titles/test-series/comments' && request.method == 'GET') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'titleSlug': 'test-series',
              'episodeId': 'ep-1',
              'summary': {'count': 1, 'ratedCount': 0},
              'comments': [
                {
                  'id': 'cmt-1',
                  'titleSlug': 'test-series',
                  'episodeId': 'ep-1',
                  'episodeNumber': 1,
                  'isSpoiler': true,
                  'likeCount': 2,
                  'isLikedByMe': false,
                  'authorName': 'An',
                  'comment': 'Spoiler nè',
                  'createdAt': '2026-11-27T01:00:00.000Z',
                  'updatedAt': '2026-11-27T01:00:00.000Z',
                  'isMine': false,
                  'replyCount': 0,
                  'replies': [],
                },
              ],
              'page': 1,
              'limit': 15,
              'total': 1,
            })),
            200,
          );
        }
        if (path == '/v1/reviews/titles/test-series/comments' && request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'comment': {
                'id': 'cmt-reply',
                'titleSlug': 'test-series',
                'episodeId': 'ep-1',
                'parentId': body['parentId'],
                'isSpoiler': body['isSpoiler'] ?? false,
                'likeCount': 0,
                'isLikedByMe': false,
                'authorName': body['authorName'],
                'comment': body['comment'],
                'createdAt': '2026-11-27T02:00:00.000Z',
                'updatedAt': '2026-11-27T02:00:00.000Z',
                'isMine': true,
              },
              'summary': {'count': 2, 'ratedCount': 0},
            })),
            201,
          );
        }
        if (path == '/v1/reviews/titles/test-series/comments/cmt-1/like' && request.method == 'POST') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'commentId': 'cmt-1',
              'liked': true,
              'likeCount': 3,
            })),
            200,
          );
        }
        return http.Response('Not found', 404);
      });

      final apiClient = ApiClient(baseUrl: 'http://localhost:4000', httpClient: mockClient);
      final authSession = _FakeAuthSession();
      final vm = WatchViewModel(
        slug: 'test-series',
        catalogRepository: CatalogRepository(apiClient: apiClient),
        playbackRepository: PlaybackRepository(apiClient: apiClient, authSession: authSession),
        offlineRepository: OfflineRepository(
          apiClient: apiClient,
          authSession: authSession,
          localDb: localDb,
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        ),
        reviewRepository: ReviewRepository(apiClient: apiClient, authSession: authSession),
        commercialRepository: CommercialRepository(apiClient: apiClient, authSession: authSession),
        authSession: authSession,
        windowControl: fakeWindow,
        playerEngine: fakeEngine,
      );

      await vm.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(recordedTelemetry.any((e) => e['eventType'] == 'startup'), isTrue);
      expect(vm.activeSession?.skipMarkers?.introEndSeconds, 95);

      await vm.seekTo(const Duration(seconds: 25));
      expect(vm.isInIntroWindow, isTrue);
      await vm.skipIntro();
      expect(vm.playerSnapshot.position.inSeconds, 95);
      expect(vm.isInIntroWindow, isFalse);

      vm.revealSpoilerComment('cmt-1');
      expect(vm.revealedSpoilerCommentIds.contains('cmt-1'), isTrue);

      await vm.toggleCommentLike('cmt-1');
      expect(vm.episodeCommentsResponse?.comments.first.likeCount, 3);
      expect(vm.episodeCommentsResponse?.comments.first.isLikedByMe, isTrue);

      vm.setReplyingTo(vm.episodeCommentsResponse!.comments.first);
      vm.setCommentIsSpoiler(true);
      final replyOk = await vm.submitEpisodeComment(
        authorName: 'Bình',
        comment: 'Chuẩn luôn!',
      );
      expect(replyOk, isTrue);
      expect(vm.replyingToComment, isNull);
      expect(vm.episodeCommentsResponse!.comments.first.replies.single.id, 'cmt-reply');

      final reportErr = await vm.reportBrokenStream(
        reason: 'Nguồn bị đứng hình',
        details: 'Đứng ở phút thứ 2',
      );
      expect(reportErr, isNull);
      expect(recordedReports.single['reportType'], 'broken_stream');

      vm.dispose();
    });

    test('WatchViewModel Vietsub auto-discovery, import/translate, and AI Vietnamese dubbing lifecycle', () async {
      final fakeDubEngine = _FakeAiDubbingEngine();
      var discoveredSubs = <Map<String, dynamic>>[];

      final mockClient = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/titles/test-series') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'id': 'title-1',
              'slug': 'test-series',
              'type': 'series',
              'title': 'Phim Thử Nghiệm',
              'genres': [],
              'seasons': [],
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
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/playback/session' && request.method == 'POST') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'sessionId': 'sess-1',
              'episodeId': 'ep-1',
              'streamType': 'hls',
              'manifestUrl': 'https://cdn.example.com/ep-1/index.m3u8',
              'directManifestUrl': 'https://cdn.example.com/ep-1/index.m3u8',
              'maxResolution': '1080p',
              'resumePositionSeconds': 0,
              'subtitles': [],
              'expiresAt': '2030-01-01T00:00:00.000Z',
              'activeSourceId': 'src-1',
              'sources': [],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/playback/subtitles/episode/ep-1' && request.method == 'GET') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'subtitles': discoveredSubs})),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/playback/subtitles/auto-generate' && request.method == 'POST') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'jobId': 'job-empty',
              'status': 'error',
              'language': 'und',
              'revision': 0,
              'cueCount': 0,
              'processedSeconds': 0,
              'durationSeconds': 0,
              'error': 'Không phát hiện được lời thoại rõ ràng trong luồng video.',
              'track': null,
              'cues': [],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/playback/subtitles/vietsub' && request.method == 'POST') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'track': {
                'id': 'sub-custom-vi',
                'languageCode': 'vi',
                'label': 'Tiếng Việt (Tùy chỉnh)',
                'format': 'vtt',
                'url': 'http://localhost:4000/v1/playback/subtitles/cached/11111111-1111-4111-8111-111111111111.vtt',
                'isDefault': true,
              },
              'cueCount': 2,
              'translated': true,
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/playback/ai-dub/cues' && request.method == 'POST') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'cues': [
                {
                  'index': 0,
                  'startSeconds': 1.0,
                  'endSeconds': 4.0,
                  'text': 'Xin chào thế giới',
                },
                {
                  'index': 1,
                  'startSeconds': 5.0,
                  'endSeconds': 8.0,
                  'text': 'Chúng ta bắt đầu',
                },
              ],
              'totalCues': 2,
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path.startsWith('/v1/playback/session/') && request.method == 'DELETE') {
          return http.Response('{"ok":true}', 200);
        }
        if (path == '/v1/ads/schedule') {
          return http.Response('{"adFree":true,"slots":[]}', 200);
        }
        if (path == '/v1/telemetry/events' && request.method == 'POST') {
          return http.Response('{"accepted":true}', 202);
        }
        if (path == '/v1/reviews/titles/test-series' && request.method == 'GET') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'titleSlug': 'test-series',
              'userSummary': {'averageRating': 5, 'totalReviews': 0, 'distribution': {}},
              'myReview': null,
              'externalRatings': [],
              'reviews': [],
              'total': 0,
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/reviews/titles/test-series/comments' && request.method == 'GET') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'titleSlug': 'test-series',
              'episodeId': 'ep-1',
              'summary': {'count': 0, 'ratedCount': 0},
              'comments': [],
              'page': 1,
              'limit': 15,
              'total': 0,
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('Not found', 404);
      });

      final apiClient = ApiClient(baseUrl: 'http://localhost:4000', httpClient: mockClient);
      final authSession = _FakeAuthSession();
      final vm = WatchViewModel(
        slug: 'test-series',
        catalogRepository: CatalogRepository(apiClient: apiClient),
        playbackRepository: PlaybackRepository(apiClient: apiClient, authSession: authSession),
        offlineRepository: OfflineRepository(
          apiClient: apiClient,
          authSession: authSession,
          localDb: localDb,
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        ),
        reviewRepository: ReviewRepository(apiClient: apiClient, authSession: authSession),
        commercialRepository: CommercialRepository(apiClient: apiClient, authSession: authSession),
        authSession: authSession,
        windowControl: fakeWindow,
        playerEngine: fakeEngine,
        aiDubbingEngine: fakeDubEngine,
      );

      await vm.initialize();
      await vm.setVolume(1.0);

      // 1. Toggling AI dubbing with zero subtitles when auto-generate fails transitions cleanly to error with no fake audio.
      await vm.toggleAiDubbing(true);
      expect(vm.aiDubState, AiDubState.error);
      expect(vm.aiDubError, isNotNull);
      expect(fakeDubEngine.playedUrls, isEmpty);
      await vm.toggleAiDubbing(false);

      // 2. Refresh auto Vietsub populates allSubtitles and selects the Vietnamese track.
      discoveredSubs = [
        {
          'id': 'sub-auto-vi',
          'languageCode': 'vi',
          'label': 'Tiếng Việt (AI Vietsub)',
          'format': 'vtt',
          'url': 'http://localhost:4000/v1/playback/subtitles/vtt?token=auto-vi',
          'isDefault': true,
        },
      ];
      await vm.refreshAutoVietsub();
      expect(vm.allSubtitles.any((s) => s.id == 'sub-auto-vi'), isTrue);
      expect(vm.selectedSubtitle?.id, 'sub-auto-vi');

      // Calling refreshAutoVietsub again with rotated token URL must not duplicate identical track.
      discoveredSubs = [
        {
          'id': 'sub-auto-vi',
          'languageCode': 'vi',
          'label': 'Tiếng Việt (AI Vietsub)',
          'format': 'vtt',
          'url': 'http://localhost:4000/v1/playback/subtitles/vtt?token=auto-vi-2',
          'isDefault': true,
        },
      ];
      await vm.refreshAutoVietsub();
      expect(
        vm.allSubtitles.where((s) => s.label == 'Tiếng Việt (AI Vietsub)').length,
        1,
      );

      // 3. Import & translate subtitle creates custom Vietsub track and activates it.
      final imported = await vm.importAndTranslateVietsub(
        content: '1\n00:00:01,000 --> 00:00:04,000\nHello world',
        label: 'Tiếng Việt (Tùy chỉnh)',
        translateToVi: true,
      );
      expect(imported.id, 'sub-custom-vi');
      expect(vm.selectedSubtitle?.id, 'sub-custom-vi');

      // 4. Enabling AI dubbing loads cues, speaks active cue, prefetches next, ducks & restores volume.
      await vm.toggleAiDubbing(true);
      expect(vm.aiDubState, AiDubState.active);
      expect(vm.aiDubCueCount, 2);

      fakeEngine.emitSnapshot(
        fakeEngine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(seconds: 2),
          volume: 1.0,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(fakeDubEngine.playedUrls.length, 1);
      expect(fakeDubEngine.playedUrls.single, contains('/v1/playback/ai-dub/tts'));
      expect(fakeDubEngine.playedUrls.single, contains('rate=1.00'));
      expect(fakeDubEngine.playedUrls.single, contains('maxDuration=3.45'));
      expect(fakeDubEngine.prefetchedUrls.length, greaterThanOrEqualTo(2));
      expect(fakeEngine.currentSnapshot.volume, closeTo(1.0 * vm.aiDubOriginalDuckRatio, 0.001));

      // Subsequent position update well past cue end while still speaking must NOT interrupt!
      final stopsWhileSpeaking = fakeDubEngine.stopCalls;
      fakeEngine.emitSnapshot(
        fakeEngine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 5600),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(fakeDubEngine.playedUrls.length, 1);
      expect(fakeDubEngine.stopCalls, stopsWhileSpeaking);
      expect(vm.aiDubActiveCueText, 'Xin chào thế giới');

      // Completing Cue 0 at 5.6s immediately chains Cue 1 without pumping volume, then unducks once Cue 1 finishes.
      fakeDubEngine.triggerCompleted();
      await Future<void>.delayed(Duration.zero);
      expect(fakeDubEngine.playedUrls.length, 2);
      expect(vm.aiDubActiveCueText, 'Chúng ta bắt đầu');
      expect(fakeEngine.currentSnapshot.volume, closeTo(1.0 * vm.aiDubOriginalDuckRatio, 0.001));

      fakeDubEngine.triggerCompleted();
      await Future<void>.delayed(Duration.zero);
      expect(fakeEngine.currentSnapshot.volume, closeTo(1.0, 0.001));
      expect(fakeDubEngine.resumeCalls, 0);

      // 5. Voice profile, volume, disable & dispose lifecycle.
      expect(AiDubVoiceProfile.values.length, 8);
      await vm.setAiDubVoice(AiDubVoiceProfile.male);
      expect(fakeDubEngine.rates.last, closeTo(1.0, 0.001));
      expect(fakeDubEngine.preservePitches.last, isTrue);

      await vm.setAiDubVolume(0.7);
      expect(fakeDubEngine.volumes.last, closeTo(0.7, 0.001));

      await vm.toggleAiDubbing(false);
      expect(vm.aiDubState, AiDubState.idle);
      expect(fakeDubEngine.stopCalls, greaterThanOrEqualTo(1));

      vm.dispose();
      expect(fakeDubEngine.disposed, isTrue);
    });

    test('WatchViewModel auto-generates Vietsub from audio and starts AI dubbing seamlessly when subtitles are absent', () async {
      final fakeDubEngine = _FakeAiDubbingEngine();
      var pollCount = 0;
      var autoGenPostCount = 0;
      final autoGenBodies = <Map<String, dynamic>>[];

      final mockClient = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/titles/test-series') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'id': 'title-cn',
              'slug': 'test-series',
              'type': 'series',
              'title': 'Phim Trung Không Phụ Đề',
              'genres': [],
              'seasons': [],
              'episodes': [
                {
                  'id': 'ep-cn-1',
                  'slug': 'tap-1',
                  'episodeNumber': 1,
                  'title': 'Tập 1',
                  'durationSeconds': 1200,
                  'isFreePreview': true,
                  'drmProtected': false,
                },
              ],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/playback/session' && request.method == 'POST') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'sessionId': 'sess-cn-1',
              'episodeId': 'ep-cn-1',
              'streamType': 'hls',
              'manifestUrl': 'https://cdn.example.com/cn-1/index.m3u8',
              'directManifestUrl': 'https://cdn.example.com/cn-1/index.m3u8',
              'maxResolution': '1080p',
              'resumePositionSeconds': 0,
              'subtitles': [],
              'expiresAt': '2030-01-01T00:00:00.000Z',
              'activeSourceId': 'src-1',
              'sources': [],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/playback/subtitles/episode/ep-cn-1' && request.method == 'GET') {
          return http.Response.bytes(
            utf8.encode('{"subtitles":[]}'),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/playback/subtitles/auto-generate' && request.method == 'POST') {
          autoGenPostCount += 1;
          final body = request.body.isNotEmpty
              ? jsonDecode(request.body) as Map<String, dynamic>
              : <String, dynamic>{};
          autoGenBodies.add(body);
          final reqStart = (body['startSeconds'] as num?)?.toInt() ?? 0;
          if (reqStart >= 500) {
            return http.Response.bytes(
              utf8.encode(jsonEncode({
                'jobId': 'job-asr-1',
                'status': 'ready',
                'language': 'zh',
                'revision': 2,
                'cueCount': 4,
                'processedSeconds': 165,
                'durationSeconds': 1200,
                'coveredRanges': [
                  [0, 120],
                  [600, 645],
                ],
                'error': null,
                'track': {
                  'id': 'sub-asr-1',
                  'languageCode': 'vi',
                  'label': 'Tiếng Việt (AI tự động)',
                  'format': 'vtt',
                  'url': 'http://localhost:4000/v1/playback/subtitles/cached/22222222-2222-4222-8222-222222222222.vtt?rev=2',
                  'isDefault': true,
                },
                'cues': [
                  {
                    'index': 0,
                    'startSeconds': 1.0,
                    'endSeconds': 5.0,
                    'text': 'Xin chào từ bộ phim Trung Quốc',
                  },
                  {
                    'index': 1,
                    'startSeconds': 5.5,
                    'endSeconds': 8.5,
                    'text': 'Câu thoại thứ hai',
                  },
                  {
                    'index': 2,
                    'startSeconds': 9.0,
                    'endSeconds': 12.0,
                    'text': 'Câu thoại thứ ba',
                  },
                  {
                    'index': 3,
                    'startSeconds': 600.0,
                    'endSeconds': 604.0,
                    'text': 'Phút thứ mười bắt đầu',
                  },
                ],
              })),
              200,
              headers: const {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'jobId': 'job-asr-1',
              'status': 'processing',
              'language': 'und',
              'revision': 0,
              'cueCount': 0,
              'processedSeconds': 0,
              'durationSeconds': 1200,
              'coveredRanges': [],
              'error': null,
              'track': null,
              'cues': [],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/playback/subtitles/auto-generate/job-asr-1' && request.method == 'GET') {
          pollCount += 1;
          if (pollCount >= 2) {
            return http.Response.bytes(
              utf8.encode(jsonEncode({
                'jobId': 'job-asr-1',
                'status': 'paused',
                'language': 'zh',
                'revision': 2,
                'cueCount': 4,
                'processedSeconds': 120,
                'durationSeconds': 1200,
                'coveredRanges': [
                  [0, 120],
                ],
                'error': null,
                'track': {
                  'id': 'sub-asr-1',
                  'languageCode': 'vi',
                  'label': 'Tiếng Việt (AI tự động)',
                  'format': 'vtt',
                  'url': 'http://localhost:4000/v1/playback/subtitles/cached/22222222-2222-4222-8222-222222222222.vtt?rev=2',
                  'isDefault': true,
                },
                'cues': [
                  {
                    'index': 0,
                    'startSeconds': 0.2,
                    'endSeconds': 0.8,
                    'text': 'Câu mở đầu thêm vào',
                  },
                  {
                    'index': 1,
                    'startSeconds': 1.0,
                    'endSeconds': 5.0,
                    'text': 'Xin chào từ bộ phim Trung Quốc',
                  },
                  {
                    'index': 2,
                    'startSeconds': 5.5,
                    'endSeconds': 8.5,
                    'text': 'Câu thoại thứ hai',
                  },
                  {
                    'index': 3,
                    'startSeconds': 9.0,
                    'endSeconds': 12.0,
                    'text': 'Câu thoại thứ ba',
                  },
                ],
              })),
              200,
              headers: const {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'jobId': 'job-asr-1',
              'status': 'ready',
              'language': 'zh',
              'revision': 1,
              'cueCount': 3,
              'processedSeconds': 120,
              'durationSeconds': 1200,
              'coveredRanges': [
                [0, 120],
              ],
              'error': null,
              'track': {
                'id': 'sub-asr-1',
                'languageCode': 'vi',
                'label': 'Tiếng Việt (AI tự động)',
                'format': 'vtt',
                'url': 'http://localhost:4000/v1/playback/subtitles/cached/22222222-2222-4222-8222-222222222222.vtt?rev=1',
                'isDefault': true,
              },
              'cues': [
                {
                  'index': 0,
                  'startSeconds': 1.0,
                  'endSeconds': 5.0,
                  'text': 'Xin chào từ bộ phim Trung Quốc',
                },
                {
                  'index': 1,
                  'startSeconds': 5.5,
                  'endSeconds': 8.5,
                  'text': 'Câu thoại thứ hai',
                },
                {
                  'index': 2,
                  'startSeconds': 9.0,
                  'endSeconds': 12.0,
                  'text': 'Câu thoại thứ ba',
                },
              ],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path.startsWith('/v1/playback/session/') && request.method == 'DELETE') {
          return http.Response('{"ok":true}', 200);
        }
        if (path == '/v1/ads/schedule') {
          return http.Response('{"adFree":true,"slots":[]}', 200);
        }
        if (path == '/v1/telemetry/events' && request.method == 'POST') {
          return http.Response('{"accepted":true}', 202);
        }
        if (path == '/v1/reviews/titles/test-series' && request.method == 'GET') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'titleSlug': 'test-series',
              'userSummary': {'averageRating': 5, 'totalReviews': 0, 'distribution': {}},
              'myReview': null,
              'externalRatings': [],
              'reviews': [],
              'total': 0,
            })),
            200,
          );
        }
        if (path == '/v1/reviews/titles/test-series/comments' && request.method == 'GET') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'titleSlug': 'test-series',
              'episodeId': 'ep-cn-1',
              'summary': {'count': 0, 'ratedCount': 0},
              'comments': [],
              'page': 1,
              'limit': 15,
              'total': 0,
            })),
            200,
          );
        }
        return http.Response('Not found', 404);
      });

      final apiClient = ApiClient(baseUrl: 'http://localhost:4000', httpClient: mockClient);
      final authSession = _FakeAuthSession();
      final vm = WatchViewModel(
        slug: 'test-series',
        catalogRepository: CatalogRepository(apiClient: apiClient),
        playbackRepository: PlaybackRepository(apiClient: apiClient, authSession: authSession),
        offlineRepository: OfflineRepository(
          apiClient: apiClient,
          authSession: authSession,
          localDb: localDb,
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        ),
        reviewRepository: ReviewRepository(apiClient: apiClient, authSession: authSession),
        commercialRepository: CommercialRepository(apiClient: apiClient, authSession: authSession),
        authSession: authSession,
        windowControl: fakeWindow,
        playerEngine: fakeEngine,
        aiDubbingEngine: fakeDubEngine,
      );

      await vm.initialize();
      await vm.setVolume(1.0);
      fakeEngine.emitSnapshot(
        fakeEngine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(seconds: 2),
          volume: 1.0,
        ),
      );

      await vm.toggleAiDubbing(true);
      expect(fakeDubEngine.primeCalls, greaterThanOrEqualTo(1));
      expect(autoGenPostCount, 1);
      expect(vm.aiDubState, AiDubState.loading);
      expect(vm.isGeneratingAiSubtitles, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 2700));
      expect(pollCount, greaterThanOrEqualTo(1));
      expect(vm.selectedSubtitle?.label, 'Tiếng Việt (AI tự động)');
      expect(vm.aiDubState, AiDubState.active);
      expect(vm.aiDubCueCount, 3);
      expect(vm.aiDubSpeechRate, closeTo(1.0, 0.001));
      expect(fakeDubEngine.playedUrls.length, 1);
      expect(fakeDubEngine.playedUrls.single, contains('/v1/playback/ai-dub/tts'));
      expect(fakeDubEngine.playedUrls.single, contains('voice=female'));
      expect(fakeDubEngine.playedUrls.single, contains('rate=1.00'));
      expect(fakeDubEngine.playedUrls.single, contains('maxDuration=4.35'));
      expect(fakeDubEngine.rates.single, closeTo(1.0, 0.001));
      expect(fakeDubEngine.prefetchedUrls.length, greaterThanOrEqualTo(3));
      expect(fakeDubEngine.prefetchedUrls.first, contains('maxDuration=4.35'));
      expect(fakeEngine.currentSnapshot.volume, closeTo(1.0 * vm.aiDubOriginalDuckRatio, 0.001));

      // Moving well past Cue 0 end while Cue 0 still speaks must NEVER cut it off mid-sentence
      final stopsBeforePlayback = fakeDubEngine.stopCalls;
      fakeEngine.emitSnapshot(
        fakeEngine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 5600),
        ),
      );
      fakeEngine.emitSnapshot(
        fakeEngine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 6500),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(fakeDubEngine.playedUrls.length, 1);
      expect(fakeDubEngine.stopCalls, stopsBeforePlayback);
      expect(vm.aiDubActiveCueText, 'Xin chào từ bộ phim Trung Quốc');

      // Second ASR revision shifting indices must NOT interrupt active cue 0
      await Future<void>.delayed(const Duration(milliseconds: 2600));
      expect(pollCount, greaterThanOrEqualTo(2));
      expect(vm.isGeneratingAiSubtitles, isFalse);
      expect(vm.aiDubCueCount, 4);
      expect(fakeDubEngine.playedUrls.length, 1);
      expect(fakeDubEngine.stopCalls, stopsBeforePlayback);
      expect(vm.aiDubActiveCueText, 'Xin chào từ bộ phim Trung Quốc');

      // Completing Cue 0 immediately chains Cue 1 without releasing audio ducking, at steady 1.0 rate
      fakeDubEngine.triggerCompleted();
      await Future<void>.delayed(Duration.zero);
      expect(fakeDubEngine.playedUrls.length, 2);
      expect(vm.aiDubActiveCueText, 'Câu thoại thứ hai');
      expect(fakeDubEngine.rates.last, closeTo(1.0, 0.001));
      expect(fakeEngine.currentSnapshot.volume, closeTo(1.0 * vm.aiDubOriginalDuckRatio, 0.001));

      // Adjusting speech rate updates rate cleanly & re-prefetches (debounced 220ms); 1.5x movie speed uses 2.25; 2.0x clamps at 2.50
      await vm.setAiDubSpeechRate(1.5);
      expect(vm.aiDubSpeechRate, closeTo(1.50, 0.001));
      expect(fakeDubEngine.rates.last, closeTo(1.50, 0.001));
      await Future<void>.delayed(const Duration(milliseconds: 280));
      expect(fakeDubEngine.prefetchedUrls.last, contains('rate=1.50'));

      await vm.setSpeed(1.5);
      expect(fakeDubEngine.rates.last, closeTo(2.25, 0.001));
      fakeDubEngine.triggerCompleted();
      await vm.setSpeed(2.0);
      fakeEngine.emitSnapshot(
        fakeEngine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 9500),
          playbackSpeed: 2.0,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(fakeDubEngine.playedUrls.length, 3);
      expect(fakeDubEngine.playedUrls.last, contains('rate=1.50'));
      expect(vm.aiDubActiveCueText, 'Câu thoại thứ ba');
      expect(fakeDubEngine.rates.last, closeTo(2.50, 0.001));
      expect(fakeDubEngine.stopCalls, stopsBeforePlayback);

      await vm.setAiDubVoice(AiDubVoiceProfile.male);
      await Future<void>.delayed(const Duration(milliseconds: 280));
      expect(fakeDubEngine.prefetchedUrls.last, contains('voice=male'));

      // Seeking to uncovered 600s cleanly stops & retargets ASR job to startSeconds=600
      final stopsBeforeSeek = fakeDubEngine.stopCalls;
      await vm.seekTo(const Duration(seconds: 600));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(fakeDubEngine.stopCalls, greaterThan(stopsBeforeSeek));
      expect(autoGenBodies.last['startSeconds'], 600);
      expect(vm.aiDubCueCount, 4);

      vm.dispose();
    });

    test('WatchViewModel prioritizes visible on-screen subtitle over stale ended cue when completing playback', () async {
      final fakeDubEngine = _FakeAiDubbingEngine();
      final mockClient = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/titles/test-series') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'id': 'title-sync',
              'slug': 'test-series',
              'type': 'series',
              'title': 'Phim Đồng Bộ Phụ Đề',
              'genres': [],
              'seasons': [],
              'episodes': [
                {
                  'id': 'ep-sync-1',
                  'slug': 'tap-1',
                  'episodeNumber': 1,
                  'title': 'Tập 1',
                  'durationSeconds': 1200,
                  'isFreePreview': true,
                  'drmProtected': false,
                },
              ],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/playback/session' && request.method == 'POST') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'sessionId': 'sess-sync-1',
              'episodeId': 'ep-sync-1',
              'streamType': 'hls',
              'manifestUrl': 'https://cdn.example.com/sync/index.m3u8',
              'directManifestUrl': 'https://cdn.example.com/sync/index.m3u8',
              'maxResolution': '1080p',
              'resumePositionSeconds': 0,
              'subtitles': [
                {
                  'id': 'sub-vi-sync',
                  'languageCode': 'vi',
                  'label': 'Tiếng Việt',
                  'format': 'vtt',
                  'url': 'http://localhost:4000/v1/playback/subtitles/cached/33333333-3333-4333-8333-333333333333.vtt',
                  'isDefault': true,
                },
              ],
              'expiresAt': '2030-01-01T00:00:00.000Z',
              'activeSourceId': 'src-1',
              'sources': [],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/v1/playback/ai-dub/cues' && request.method == 'POST') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'cues': [
                {'index': 0, 'startSeconds': 1.0, 'endSeconds': 4.0, 'text': 'Câu mở màn'},
                {'index': 1, 'startSeconds': 4.2, 'endSeconds': 5.0, 'text': 'Câu đã trôi qua'},
                {'index': 2, 'startSeconds': 6.0, 'endSeconds': 9.0, 'text': 'Câu đang hiển thị trên màn hình'},
              ],
              'totalCues': 3,
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path.startsWith('/v1/playback/session/') && request.method == 'DELETE') {
          return http.Response('{"ok":true}', 200);
        }
        if (path == '/v1/ads/schedule') {
          return http.Response('{"adFree":true,"slots":[]}', 200);
        }
        if (path == '/v1/telemetry/events' && request.method == 'POST') {
          return http.Response('{"accepted":true}', 202);
        }
        if (path == '/v1/reviews/titles/test-series' && request.method == 'GET') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'titleSlug': 'test-series',
              'userSummary': {'averageRating': 5, 'totalReviews': 0, 'distribution': {}},
              'myReview': null,
              'externalRatings': [],
              'reviews': [],
              'total': 0,
            })),
            200,
          );
        }
        if (path == '/v1/reviews/titles/test-series/comments' && request.method == 'GET') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'titleSlug': 'test-series',
              'episodeId': 'ep-sync-1',
              'summary': {'count': 0, 'ratedCount': 0},
              'comments': [],
              'page': 1,
              'limit': 15,
              'total': 0,
            })),
            200,
          );
        }
        return http.Response('Not found', 404);
      });

      final apiClient = ApiClient(baseUrl: 'http://localhost:4000', httpClient: mockClient);
      final authSession = _FakeAuthSession();
      final vm = WatchViewModel(
        slug: 'test-series',
        catalogRepository: CatalogRepository(apiClient: apiClient),
        playbackRepository: PlaybackRepository(apiClient: apiClient, authSession: authSession),
        offlineRepository: OfflineRepository(
          apiClient: apiClient,
          authSession: authSession,
          localDb: localDb,
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        ),
        reviewRepository: ReviewRepository(apiClient: apiClient, authSession: authSession),
        commercialRepository: CommercialRepository(apiClient: apiClient, authSession: authSession),
        authSession: authSession,
        windowControl: fakeWindow,
        playerEngine: fakeEngine,
        aiDubbingEngine: fakeDubEngine,
      );

      await vm.initialize();
      fakeEngine.emitSnapshot(
        fakeEngine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 1200),
          volume: 1.0,
        ),
      );
      await vm.toggleAiDubbing(true);
      await Future<void>.delayed(Duration.zero);
      expect(vm.aiDubActiveCueText, 'Câu mở màn');

      // Video advances smoothly past stale Cue 1 (4.2-5.0s) into Cue 2 (6.0-9.0s) while Cue 0 is finishing.
      fakeEngine.emitSnapshot(
        fakeEngine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 4200),
        ),
      );
      fakeEngine.emitSnapshot(
        fakeEngine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 6500),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(vm.aiDubActiveCueText, 'Câu mở màn');

      // Completing Cue 0 at t=6.5s MUST skip stale off-screen Cue 1 and immediately speak visible Cue 2!
      fakeDubEngine.triggerCompleted();
      await Future<void>.delayed(Duration.zero);
      expect(fakeDubEngine.playedUrls.length, 2);
      expect(vm.aiDubActiveCueText, 'Câu đang hiển thị trên màn hình');

      vm.dispose();
    });

    test('prepareForSwitchOut pauses, mutes, stops AI dubbing, and is a no-op after dispose',
        () async {
      final fakeDubEngine = _FakeAiDubbingEngine();
      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: MockClient((_) async => http.Response('Not found', 404)),
      );
      final authSession = _FakeAuthSession();
      final vm = WatchViewModel(
        slug: 'test-series',
        catalogRepository: CatalogRepository(apiClient: apiClient),
        playbackRepository: PlaybackRepository(
          apiClient: apiClient,
          authSession: authSession,
        ),
        offlineRepository: OfflineRepository(
          apiClient: apiClient,
          authSession: authSession,
          localDb: LocalOfflineDb(
            databaseFactoryOverride: databaseFactoryFfi,
            databasePathOverride: inMemoryDatabasePath,
          ),
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        ),
        authSession: authSession,
        windowControl: fakeWindow,
        playerEngine: fakeEngine,
        aiDubbingEngine: fakeDubEngine,
      );

      vm.prepareForSwitchOut();
      expect(fakeEngine.pauseCalls, 1);
      expect(fakeEngine.volumeCalls, [0.0]);
      expect(fakeEngine.currentSnapshot.volume, 0.0);
      expect(fakeDubEngine.stopCalls, 1);

      vm.dispose();
      vm.prepareForSwitchOut();
      expect(fakeEngine.pauseCalls, 1);
      expect(fakeEngine.volumeCalls, [0.0]);
      expect(fakeDubEngine.stopCalls, 1);
    });

    test('strips Authorization header on third-party CDN stream and auto-failovers on PlayerStatus.error',
        () async {
      final fakeDubEngine = _FakeAiDubbingEngine();
      http.Response jsonResponse(Object body, [int status = 200]) {
        return http.Response.bytes(
          utf8.encode(jsonEncode(body)),
          status,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      }
      final tokenAuth = _FakeAuthSession(token: 'secret-jwt-token');
      final mockClient = MockClient((request) async {
        final path = request.url.path;
        if (path.startsWith('/v1/catalog/titles/')) {
          return jsonResponse({
            'id': 'title-sec',
            'slug': 'sec-film',
            'type': 'series',
            'title': 'Phim Kiểm Tra Bảo Mật',
            'genres': [],
            'episodes': [
              {
                'id': 'ep-1',
                'slug': 'tap-1',
                'episodeNumber': 1,
                'title': 'Tập 1',
                'durationSeconds': 600,
                'isFreePreview': true,
                'drmProtected': false,
              },
            ],
          });
        }
        if (path == '/v1/playback/session' && request.method == 'POST') {
          return jsonResponse({
            'sessionId': 'sess-sec',
            'episodeId': 'ep-1',
            'streamType': 'hls',
            'manifestUrl': 'https://cdn.third-party.example/ep1/index.m3u8',
            'directManifestUrl':
                'https://cdn.third-party.example/ep1/index.m3u8',
            'maxResolution': '1080p',
            'resumePositionSeconds': 0,
            'subtitles': [],
            'expiresAt': '2030-01-01T00:00:00.000Z',
            'activeSourceId': 'src-cdn',
            'sources': [
              {
                'id': 'src-cdn',
                'label': 'Server 1',
                'serverName': 'Server 1',
                'streamType': 'hls',
                'manifestUrl': 'https://cdn.third-party.example/ep1/index.m3u8',
                'directManifestUrl':
                    'https://cdn.third-party.example/ep1/index.m3u8',
                'isDefault': true,
              },
              {
                'id': 'src-api',
                'label': 'Server 2',
                'serverName': 'Server 2',
                'streamType': 'hls',
                'manifestUrl':
                    'http://localhost:4000/v1/playback/hls-proxy?token=abc',
                'directManifestUrl':
                    'http://localhost:4000/v1/playback/hls-proxy?token=abc',
                'isDefault': false,
              },
            ],
          });
        }
        if (path.startsWith('/v1/playback/session/') &&
            request.method == 'DELETE') {
          return jsonResponse({'ok': true});
        }
        return jsonResponse({'message': 'Not found'}, 404);
      });

      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: mockClient,
      );
      final vm = WatchViewModel(
        slug: 'sec-film',
        catalogRepository: CatalogRepository(apiClient: apiClient),
        playbackRepository: PlaybackRepository(
          apiClient: apiClient,
          authSession: tokenAuth,
        ),
        offlineRepository: OfflineRepository(
          apiClient: apiClient,
          authSession: tokenAuth,
          localDb: LocalOfflineDb(
            databaseFactoryOverride: databaseFactoryFfi,
            databasePathOverride: inMemoryDatabasePath,
          ),
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        ),
        authSession: tokenAuth,
        windowControl: fakeWindow,
        playerEngine: fakeEngine,
        aiDubbingEngine: fakeDubEngine,
      );
      await vm.initialize();

      expect(fakeEngine.loadedSources.length, 1);
      expect(
        fakeEngine.loadedSources.first.headers.containsKey('Authorization'),
        isFalse,
      );

      fakeEngine.emitSnapshot(
        fakeEngine.currentSnapshot.copyWith(
          status: PlayerStatus.error,
          errorMessage: 'Stream failed',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(vm.selectedSourceId, 'src-api');
      expect(fakeEngine.loadedSources.length, 2);
      expect(
        fakeEngine.loadedSources.last.headers['Authorization'],
        'Bearer secret-jwt-token',
      );
      vm.dispose();
    });
  });

  group('WatchViewModel v1.0.32 Wave 3 fixes', () {
    http.Response jsonResponse(Object body, [int status = 200]) {
      return http.Response.bytes(
        utf8.encode(jsonEncode(body)),
        status,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );
    }

    Map<String, dynamic> twoEpisodeSeriesJson({
      String? backdropUrl,
      String? posterUrl = '/posters/series.jpg',
    }) =>
        {
          'id': 'title-w3',
          'slug': 'series-w3',
          'type': 'series',
          'title': 'Phim Bộ Wave 3',
          'posterUrl': posterUrl,
          'backdropUrl': ?backdropUrl,
          'genres': [],
          'episodes': [
            {
              'id': 'ep-1',
              'slug': 'tap-1',
              'episodeNumber': 1,
              'seasonNumber': 1,
              'title': 'Khởi đầu',
              'durationSeconds': 600,
              'isFreePreview': true,
              'drmProtected': false,
            },
            {
              'id': 'ep-2',
              'slug': 'tap-2',
              'episodeNumber': 2,
              'seasonNumber': 1,
              'title': 'Cao trào',
              'durationSeconds': 600,
              'isFreePreview': true,
              'drmProtected': false,
            },
          ],
        };

    Map<String, dynamic> sessionWithMarkersJson(String episodeId) => {
          'sessionId': 'sess-$episodeId',
          'episodeId': episodeId,
          'streamType': 'hls',
          'manifestUrl': 'http://localhost:4000/v1/playback/hls/$episodeId.m3u8',
          'directManifestUrl': 'https://cdn.example/$episodeId.m3u8',
          'maxResolution': '1080p',
          'resumePositionSeconds': 0,
          'subtitles': [],
          'skipMarkers': {
            'recapStartSeconds': 5,
            'recapEndSeconds': 20,
            'introStartSeconds': 30,
            'introEndSeconds': 90,
            'outroStartSeconds': 500,
          },
          'expiresAt': '2030-01-01T00:00:00.000Z',
        };

    test(
      'gates auto-skip during A-B loop & Watch Party guest, suppresses outro on manual seek or !autoNextEnabled, and saves forceCompleted + Smart Downloads on outro auto-advance',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('w3_autoskip_');
        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: p.join(tempDir.path, 'vault.db'),
        );
        addTearDown(() async {
          await localDb.close();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final mockClient = MockClient((request) async {
          if (request.url.path == '/v1/catalog/titles/series-w3') {
            return jsonResponse(twoEpisodeSeriesJson());
          }
          if (request.url.path == '/v1/playback/session' &&
              request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final epId = body['episodeId']?.toString() ?? 'ep-1';
            return jsonResponse(sessionWithMarkersJson(epId));
          }
          return jsonResponse({'ok': true});
        });

        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: mockClient,
        );
        final auth = _FakeAuthSession(signedIn: false);
        final window = _FakeWindowControl();
        final engine = _FakePlayerEngine();
        final settingsRepo = SettingsRepository(localDb: localDb);
        await settingsRepo.load();
        await settingsRepo.update(
          settingsRepo.current.copyWith(
            autoPlayNext: true,
            autoSkipRecap: true,
            autoSkipIntro: true,
            autoSkipOutro: true,
            bingeCountdownSeconds: 0,
            smartDownloadsEnabled: true,
          ),
        );
        final spyOffline = _SpyOfflineRepository(
          apiClient: apiClient,
          authSession: auth,
          localDb: localDb,
        );
        final vm = WatchViewModel(
          slug: 'series-w3',
          catalogRepository: CatalogRepository(apiClient: apiClient),
          playbackRepository: PlaybackRepository(
            apiClient: apiClient,
            authSession: auth,
            localDb: localDb,
          ),
          offlineRepository: spyOffline,
          authSession: auth,
          windowControl: window,
          playerEngine: engine,
          settingsRepository: settingsRepo,
        );
        addTearDown(() async {
          vm.dispose();
          await window.mediaCommandsController.close();
        });

        await vm.initialize();
        expect(vm.currentEpisode?.id, 'ep-1');

        // 1. A-B loop active blocks recap/intro/outro auto-skip
        vm.setAbLoopPointA(const Duration(seconds: 5));
        vm.setAbLoopPointB(const Duration(seconds: 120));
        engine.emitSnapshot(
          engine.currentSnapshot.copyWith(
            status: PlayerStatus.playing,
            position: const Duration(seconds: 10),
            duration: const Duration(seconds: 600),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(engine.currentSnapshot.position, const Duration(seconds: 10));
        engine.emitSnapshot(
          engine.currentSnapshot.copyWith(
            status: PlayerStatus.playing,
            position: const Duration(seconds: 40),
            duration: const Duration(seconds: 600),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(engine.currentSnapshot.position, const Duration(seconds: 40));
        vm.clearAbLoop();

        // 2. Watch Party synced guest blocks auto-skip & completion auto-next
        vm.watchPartyRoom = const WatchPartyRoom(
          code: 'ROOM01',
          titleSlug: 'series-w3',
          titleName: 'Phim Bộ Wave 3',
          episodeId: 'ep-1',
          episodeNumber: 1,
          hostName: 'Host',
          participantCount: 2,
          state: WatchPartyStateSnapshot(
            episodeId: 'ep-1',
            playing: true,
            positionSeconds: 10,
            playbackRate: 1.0,
          ),
          participants: [],
          messages: [],
        );
        vm.watchPartyIsHost = false;
        vm.watchPartySyncEnabled = true;
        engine.emitSnapshot(
          engine.currentSnapshot.copyWith(
            status: PlayerStatus.playing,
            position: const Duration(seconds: 510),
            duration: const Duration(seconds: 600),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(vm.currentEpisode?.id, 'ep-1');
        expect(vm.isAutoNextCountdownActive, isFalse);
        vm.watchPartyRoom = null;

        // 3. autoNextEnabled == false blocks autoSkipOutro
        vm.setAutoNextEnabled(false);
        engine.emitSnapshot(
          engine.currentSnapshot.copyWith(
            status: PlayerStatus.playing,
            position: const Duration(seconds: 515),
            duration: const Duration(seconds: 600),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(vm.currentEpisode?.id, 'ep-1');
        vm.setAutoNextEnabled(true);

        // 4. Manual seek into outro suppresses autoSkipOutro for current episode
        await vm.seekTo(const Duration(seconds: 505));
        engine.emitSnapshot(
          engine.currentSnapshot.copyWith(
            status: PlayerStatus.playing,
            position: const Duration(seconds: 520),
            duration: const Duration(seconds: 600),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(vm.currentEpisode?.id, 'ep-1');

        // 5. Fresh episode play into outro (<95% progress: 510/600 = 85%) auto-advances,
        // saves outgoing ep-1 with forceCompleted=true, and triggers Smart Downloads
        await vm.switchEpisode(vm.detail!.allEpisodes.first);
        expect(vm.currentEpisode?.id, 'ep-1');
        engine.emitSnapshot(
          engine.currentSnapshot.copyWith(
            status: PlayerStatus.playing,
            position: const Duration(seconds: 510),
            duration: const Duration(seconds: 600),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(vm.currentEpisode?.id, 'ep-2');
        expect(spyOffline.smartDownloadCalls, hasLength(1));
        expect(spyOffline.smartDownloadCalls.single.$1, 'ep-1');
        expect(spyOffline.smartDownloadCalls.single.$2, 'ep-2');
        final continueItems = await localDb.listContinueWatching();
        expect(continueItems.where((i) => i.episodeId == 'ep-1'), isEmpty);
      },
    );

    test(
      'handles remote volume 1.0 -> 0.01, passes commandId on ACK, and never ACKs without senderDeviceId or to self',
      () async {
        final ackPosts = <({String path, Map<String, dynamic> body})>[];
        final mockClient = MockClient((request) async {
          if (request.url.path == '/v1/catalog/titles/series-w3') {
            return jsonResponse(twoEpisodeSeriesJson());
          }
          if (request.url.path == '/v1/playback/session' &&
              request.method == 'POST') {
            return jsonResponse(sessionWithMarkersJson('ep-1'));
          }
          if (request.method == 'POST' &&
              request.url.path.endsWith('/remote-ack')) {
            ackPosts.add((
              path: request.url.path,
              body: jsonDecode(request.body) as Map<String, dynamic>,
            ));
            return jsonResponse({'ok': true, 'delivered': 1});
          }
          return jsonResponse({'ok': true});
        });

        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: mockClient,
        );
        final auth = _FakeAuthSession(
          token: 'jwt-w3',
          signedIn: true,
          deviceFingerprint: 'fp-self-player',
        );
        final realtime = RealtimeEventsService(
          authSession: auth,
          enableRealtimeEvents: false,
        );
        final window = _FakeWindowControl();
        final engine = _FakePlayerEngine();
        final vm = WatchViewModel(
          slug: 'series-w3',
          catalogRepository: CatalogRepository(apiClient: apiClient),
          playbackRepository: PlaybackRepository(
            apiClient: apiClient,
            authSession: auth,
          ),
          offlineRepository: OfflineRepository(
            apiClient: apiClient,
            authSession: auth,
            localDb: LocalOfflineDb(
              databaseFactoryOverride: databaseFactoryFfi,
              databasePathOverride: inMemoryDatabasePath,
            ),
            desktopVault: DesktopOfflineVault(),
            androidBridge: AndroidMedia3OfflineBridge(),
          ),
          authSession: auth,
          windowControl: window,
          playerEngine: engine,
          realtimeEventsService: realtime,
        );
        addTearDown(() async {
          vm.dispose();
          realtime.dispose();
          await window.mediaCommandsController.close();
        });

        await vm.initialize();

        // Remote volume 1.0 -> 0.01 (NOT 1.0!) and ACK carries commandId
        realtime.handleRawEvent(
          'remote_command',
          jsonEncode({
            'command': 'volume',
            'value': 1,
            'commandId': 'cmd-vol-42',
            'senderDeviceId': 'fp-phone-remote',
            'senderDeviceName': 'Phone',
          }),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(engine.volumeCalls.last, closeTo(0.01, 0.0001));
        expect(ackPosts, hasLength(1));
        expect(ackPosts.single.path, '/v1/devices/fp-phone-remote/remote-ack');
        expect(ackPosts.single.body['commandId'], 'cmd-vol-42');
        expect(ackPosts.single.body['volume'], 1.0);

        // Command without senderDeviceId or from self must NEVER send ACK
        realtime.handleRawEvent(
          'remote_command',
          jsonEncode({
            'command': 'pause',
            'commandId': 'cmd-no-sender',
          }),
        );
        realtime.handleRawEvent(
          'remote_command',
          jsonEncode({
            'command': 'play',
            'commandId': 'cmd-self-sender',
            'senderDeviceId': 'fp-self-player',
          }),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(ackPosts, hasLength(1));
      },
    );

    test(
      'dispose clears SMTC metadata/timeline, stop media command pauses & clears without flicker, and Audio-Only disables PiP autoEnter',
      () async {
        final mockClient = MockClient((request) async {
          if (request.url.path == '/v1/catalog/titles/series-w3') {
            return jsonResponse(twoEpisodeSeriesJson());
          }
          if (request.url.path == '/v1/playback/session' &&
              request.method == 'POST') {
            return jsonResponse(sessionWithMarkersJson('ep-1'));
          }
          return jsonResponse({'ok': true});
        });

        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: mockClient,
        );
        final auth = _FakeAuthSession();
        final window = _FakeWindowControl();
        final engine = _FakePlayerEngine();
        final vm = WatchViewModel(
          slug: 'series-w3',
          catalogRepository: CatalogRepository(apiClient: apiClient),
          playbackRepository: PlaybackRepository(
            apiClient: apiClient,
            authSession: auth,
          ),
          offlineRepository: OfflineRepository(
            apiClient: apiClient,
            authSession: auth,
            localDb: LocalOfflineDb(
              databaseFactoryOverride: databaseFactoryFfi,
              databasePathOverride: inMemoryDatabasePath,
            ),
            desktopVault: DesktopOfflineVault(),
            androidBridge: AndroidMedia3OfflineBridge(),
          ),
          authSession: auth,
          windowControl: window,
          playerEngine: engine,
        );
        addTearDown(() async {
          await window.mediaCommandsController.close();
        });

        await vm.initialize();
        expect(window.pipStateCalls.last['autoEnterEnabled'], isTrue);

        // Audio-Only disables PiP autoEnter immediately
        await vm.setAudioOnlyMode(true);
        expect(window.pipStateCalls.last['autoEnterEnabled'], isFalse);
        await vm.setAudioOnlyMode(false);
        expect(window.pipStateCalls.last['autoEnterEnabled'], isTrue);

        // 'stop' command pauses and clears metadata/timeline without re-populating on pause snapshot
        window.mediaMetadataCalls.clear();
        window.mediaPositionCalls.clear();
        window.mediaCommandsController.add('stop');
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(engine.pauseCalls, greaterThanOrEqualTo(1));
        expect(window.mediaMetadataCalls, hasLength(1));
        expect(window.mediaMetadataCalls.single['title'], '');
        expect(window.mediaMetadataCalls.single['isPlaying'], isFalse);
        expect(window.mediaPositionCalls.last['durationSeconds'], 0.0);
        expect(window.mediaPositionCalls.last['positionSeconds'], 0.0);

        // Resume then dispose -> clears OS media metadata & timeline on exit
        await engine.play();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        window.mediaMetadataCalls.clear();
        window.mediaPositionCalls.clear();
        vm.dispose();
        expect(window.mediaMetadataCalls.last['title'], '');
        expect(window.mediaMetadataCalls.last['isPlaying'], isFalse);
        expect(window.mediaPositionCalls.last['durationSeconds'], 0.0);
        expect(window.mediaPositionCalls.last['positionSeconds'], 0.0);
      },
    );

    test(
      'Watch Next promotes next episode on series completion (>=95%) with 2:3 posterAspectRatio fallback and offline Watch Next appends offlineId + accurate contentType',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('w3_watchnext_');
        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: p.join(tempDir.path, 'vault.db'),
        );
        addTearDown(() async {
          await localDb.close();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final mockClient = MockClient((request) async {
          if (request.url.path == '/v1/catalog/titles/series-w3') {
            return jsonResponse(
              twoEpisodeSeriesJson(
                backdropUrl: null,
                posterUrl: '/posters/portrait.jpg',
              ),
            );
          }
          if (request.url.path == '/v1/playback/session' &&
              request.method == 'POST') {
            return jsonResponse(sessionWithMarkersJson('ep-1'));
          }
          return jsonResponse({'ok': true});
        });

        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: mockClient,
        );
        final auth = _FakeAuthSession();
        final window = _FakeWindowControl();
        final engine = _FakePlayerEngine();
        final vm = WatchViewModel(
          slug: 'series-w3',
          catalogRepository: CatalogRepository(apiClient: apiClient),
          playbackRepository: PlaybackRepository(
            apiClient: apiClient,
            authSession: auth,
            localDb: localDb,
          ),
          offlineRepository: OfflineRepository(
            apiClient: apiClient,
            authSession: auth,
            localDb: localDb,
            desktopVault: DesktopOfflineVault(),
            androidBridge: AndroidMedia3OfflineBridge(),
          ),
          authSession: auth,
          windowControl: window,
          playerEngine: engine,
        );

        await vm.initialize();
        engine.emitSnapshot(
          engine.currentSnapshot.copyWith(
            status: PlayerStatus.playing,
            position: const Duration(seconds: 120),
            duration: const Duration(seconds: 600),
          ),
        );
        await Future<void>.delayed(Duration.zero);
        await vm.flushProgressBeforeExit();
        expect(window.watchNextSyncCalls, isNotEmpty);
        expect(window.watchNextSyncCalls.last['watchNextType'], 'continue');
        expect(window.watchNextSyncCalls.last['contentType'], 'tv_episode');
        expect(window.watchNextSyncCalls.last['posterAspectRatio'], '2:3');

        // >= 95% completion on series episode with next episode promotes ep-2 with type 'next'
        window.watchNextSyncCalls.clear();
        window.watchNextRemoveCalls.clear();
        engine.emitSnapshot(
          engine.currentSnapshot.copyWith(
            status: PlayerStatus.playing,
            position: const Duration(seconds: 580),
            duration: const Duration(seconds: 600),
          ),
        );
        await Future<void>.delayed(Duration.zero);
        await vm.flushProgressBeforeExit();
        expect(window.watchNextRemoveCalls, isEmpty);
        expect(window.watchNextSyncCalls, hasLength(1));
        final promoted = window.watchNextSyncCalls.single;
        expect(promoted['watchNextType'], 'next');
        expect(promoted['lastPlaybackPositionMillis'], 0);
        expect(promoted['contentType'], 'tv_episode');
        expect(promoted['posterAspectRatio'], '2:3');
        expect(promoted['intentUri'], contains('episodeId=ep-2'));
        vm.dispose();
        await window.mediaCommandsController.close();

        // Offline series episode -> Watch Next includes &offlineId= and contentType 'tv_episode'
        final manifestPath = p.join(tempDir.path, 'offline.m3u8');
        await File(manifestPath).writeAsString('#EXTM3U\n');
        await localDb.upsertDownload(
          LocalOfflineRecord(
            id: 'off-series-1',
            episodeId: 'ep-3',
            titleSlug: 'offline-anime',
            titleName: 'Offline Anime',
            episodeTitle: 'Tập 3',
            posterUrl: '/posters/anime.jpg',
            localManifestPath: manifestPath,
            drmMode: OfflineDrmMode.desktopAes256,
            licenseExpiresAt: DateTime.utc(2030, 1, 1),
            status: OfflineDownloadStatus.active,
            progressPercent: 100,
            createdAt: DateTime.utc(2026, 1, 1),
          ),
        );
        await localDb.upsertDownload(
          LocalOfflineRecord(
            id: 'off-movie-1',
            episodeId: 'movie-full',
            titleSlug: 'offline-movie',
            titleName: 'Offline Movie',
            episodeTitle: 'Full',
            posterUrl: '/posters/movie.jpg',
            localManifestPath: manifestPath,
            drmMode: OfflineDrmMode.desktopAes256,
            licenseExpiresAt: DateTime.utc(2030, 1, 1),
            status: OfflineDownloadStatus.active,
            progressPercent: 100,
            createdAt: DateTime.utc(2026, 1, 1),
          ),
        );

        final offWindow = _FakeWindowControl();
        final offEngine = _FakePlayerEngine();
        final offSeriesVm = WatchViewModel(
          slug: 'offline-anime',
          offlineId: 'off-series-1',
          catalogRepository: CatalogRepository(apiClient: apiClient),
          playbackRepository: PlaybackRepository(
            apiClient: apiClient,
            authSession: auth,
            localDb: localDb,
          ),
          offlineRepository: _SpyOfflineRepository(
            apiClient: apiClient,
            authSession: auth,
            localDb: localDb,
            preparedUri: manifestPath,
          ),
          authSession: auth,
          windowControl: offWindow,
          playerEngine: offEngine,
        );
        await offSeriesVm.initialize();
        offEngine.emitSnapshot(
          offEngine.currentSnapshot.copyWith(
            status: PlayerStatus.playing,
            position: const Duration(seconds: 90),
            duration: const Duration(seconds: 600),
          ),
        );
        await Future<void>.delayed(Duration.zero);
        await offSeriesVm.flushProgressBeforeExit();
        expect(offWindow.watchNextSyncCalls, isNotEmpty);
        final offSeriesCall = offWindow.watchNextSyncCalls.last;
        expect(offSeriesCall['intentUri'], contains('&offlineId=off-series-1'));
        expect(offSeriesCall['contentType'], 'tv_episode');
        expect(offSeriesCall['posterAspectRatio'], '2:3');
        offSeriesVm.dispose();

        offWindow.watchNextSyncCalls.clear();
        final offMovieEngine = _FakePlayerEngine();
        final offMovieVm = WatchViewModel(
          slug: 'offline-movie',
          offlineId: 'off-movie-1',
          catalogRepository: CatalogRepository(apiClient: apiClient),
          playbackRepository: PlaybackRepository(
            apiClient: apiClient,
            authSession: auth,
            localDb: localDb,
          ),
          offlineRepository: _SpyOfflineRepository(
            apiClient: apiClient,
            authSession: auth,
            localDb: localDb,
            preparedUri: manifestPath,
          ),
          authSession: auth,
          windowControl: offWindow,
          playerEngine: offMovieEngine,
        );
        await offMovieVm.initialize();
        offMovieEngine.emitSnapshot(
          offMovieEngine.currentSnapshot.copyWith(
            status: PlayerStatus.playing,
            position: const Duration(seconds: 90),
            duration: const Duration(seconds: 600),
          ),
        );
        await Future<void>.delayed(Duration.zero);
        await offMovieVm.flushProgressBeforeExit();
        expect(offWindow.watchNextSyncCalls, isNotEmpty);
        final offMovieCall = offWindow.watchNextSyncCalls.last;
        expect(offMovieCall['intentUri'], contains('&offlineId=off-movie-1'));
        expect(offMovieCall['contentType'], 'movie');
        offMovieVm.dispose();
        await offWindow.mediaCommandsController.close();
      },
    );

    test(
      'moments deleteMoment cleans up disk file via DB lookup, frozen positionSeconds is respected, and previewAiDubVoice resets cleanly on prime error',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('w3_moments_');
        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: p.join(tempDir.path, 'vault.db'),
        );
        addTearDown(() async {
          await localDb.close();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final mockClient = MockClient((request) async {
          if (request.url.path == '/v1/catalog/titles/series-w3') {
            return jsonResponse(twoEpisodeSeriesJson());
          }
          if (request.url.path == '/v1/playback/session' &&
              request.method == 'POST') {
            return jsonResponse(sessionWithMarkersJson('ep-1'));
          }
          return jsonResponse({'ok': true});
        });

        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: mockClient,
        );
        final auth = _FakeAuthSession();
        final window = _FakeWindowControl();
        final engine = _FakePlayerEngine();
        final dubEngine = _FakeAiDubbingEngine()
          ..onPrimeHook = () async {
            throw StateError('Audio device unavailable');
          };
        final playbackRepo = PlaybackRepository(
          apiClient: apiClient,
          authSession: auth,
          localDb: localDb,
        );
        final vm = WatchViewModel(
          slug: 'series-w3',
          catalogRepository: CatalogRepository(apiClient: apiClient),
          playbackRepository: playbackRepo,
          offlineRepository: OfflineRepository(
            apiClient: apiClient,
            authSession: auth,
            localDb: localDb,
            desktopVault: DesktopOfflineVault(),
            androidBridge: AndroidMedia3OfflineBridge(),
          ),
          authSession: auth,
          windowControl: window,
          playerEngine: engine,
          aiDubbingEngine: dubEngine,
        );
        addTearDown(() async {
          vm.dispose();
          await window.mediaCommandsController.close();
        });

        await vm.initialize();
        engine.emitSnapshot(
          engine.currentSnapshot.copyWith(position: const Duration(seconds: 99)),
        );

        // Frozen timestamp overrides moved player position
        final saved = await vm.captureAndSaveMoment(
          note: 'Cảnh đẹp',
          positionSeconds: 42,
        );
        expect(saved, isNotNull);
        expect(saved!.positionSeconds, 42);

        // Unloaded moment deleted via deleteMoment still removes thumbnail file from disk via DB lookup
        final orphanFile = File(p.join(tempDir.path, 'unloaded_moment.png'));
        await orphanFile.writeAsBytes(const [137, 80, 78, 71]);
        expect(await orphanFile.exists(), isTrue);
        await playbackRepo.saveTimestampMoment(
          TimestampMoment(
            id: 'm-unloaded',
            episodeId: 'ep-other',
            titleSlug: 'series-w3',
            titleName: 'Phim Bộ Wave 3',
            positionSeconds: 15,
            thumbnailPath: orphanFile.path,
            createdAt: DateTime.utc(2026, 1, 1),
          ),
        );
        await vm.momentsController.deleteMoment('m-unloaded');
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(await orphanFile.exists(), isFalse);

        // previewAiDubVoice resets isPreviewingAiDubVoice cleanly when prime() throws
        await vm.previewAiDubVoice();
        expect(vm.isPreviewingAiDubVoice, isFalse);
        expect(dubEngine.playedUrls, isEmpty);
      },
    );
  });
}

class _SpyOfflineRepository extends OfflineRepository {
  _SpyOfflineRepository({
    required super.apiClient,
    required super.authSession,
    required super.localDb,
    this.preparedUri,
  }) : super(
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        );

  final String? preparedUri;
  final List<(String, String?)> smartDownloadCalls = [];

  @override
  Future<bool> handleSmartDownloadOnCompleted({
    required String completedEpisodeId,
    EpisodeItem? nextEpisode,
    TitleDetail? titleDetail,
    String? subtitleUrl,
    String? subtitleLanguage,
    String? subtitleLabel,
  }) async {
    smartDownloadCalls.add((completedEpisodeId, nextEpisode?.id));
    return true;
  }

  @override
  Future<PreparedOfflinePlayback> prepareOfflinePlayback(
    LocalOfflineRecord record,
  ) async {
    if (preparedUri != null) {
      return PreparedOfflinePlayback(
        uri: preparedUri!,
        streamType: record.streamType,
      );
    }
    return super.prepareOfflinePlayback(record);
  }
}
