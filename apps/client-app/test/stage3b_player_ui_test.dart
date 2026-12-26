import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/offline_repository.dart';
import 'package:movie_client_app/data/repositories/playback_repository.dart';
import 'package:movie_client_app/data/repositories/review_repository.dart';
import 'package:movie_client_app/data/repositories/watch_party_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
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
import 'package:movie_client_app/ui/core/inline_embed_player.dart';
import 'package:movie_client_app/ui/features/watch/watch_screen.dart';
import 'package:movie_client_app/ui/features/watch/watch_view_model.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestPlayerEngine implements AppPlayerEngine {
  final _controller = StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  final List<PlayerMediaSource> loadedSources = [];
  int playCalls = 0;
  int pauseCalls = 0;
  int seekCalls = 0;
  int volumeCalls = 0;
  bool disposed = false;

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
      const SizedBox(key: ValueKey('native-video-view'));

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
        duration: const Duration(minutes: 25),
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
    seekCalls++;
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
    volumeCalls++;
    emitSnapshot(_snapshot.copyWith(volume: volume));
  }

  @override
  Stream<PlayerSnapshot> get snapshotStream => _controller.stream;
}

class _TestAiDubbingEngine implements AiDubbingEngine {
  int stopCalls = 0;

  @override
  Future<void> prime() async {}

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
  }) async {}

  @override
  void prefetchUrl(String url) {}

  @override
  void cancelPrefetches() {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setRate(double rate, {required bool preservePitch}) async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  @override
  Future<void> releaseIdleResources() async {}

  @override
  Future<void> dispose() async {}
}

class _TestWindowControl implements WindowControlPort {
  final List<bool> fullscreenCalls = [];
  final List<bool> alwaysOnTopCalls = [];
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
  Future<void> setScreenBrightness(double brightness) async {}
}

class _TestAuthSession extends ChangeNotifier implements AuthSessionPort {
  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => 'viewer@example.com';

  @override
  AuthSession? get currentSession => null;

  @override
  String? get currentUserId => 'user-3b';

  @override
  String getDeviceName() => 'Windows Test';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-stage3b';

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
  Future<void> updateApiBaseUrl(String url) async {}
}

http.Response _json(Object payload, [int status = 200]) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    status,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  sqfliteFfiInit();

  group('PlaybackCapabilities & PlaybackSession model (Stage 3B-2)', () {
    test('PlaybackCapabilities.fromJson parses explicit values and derives safe fallbacks', () {
      final explicit = PlaybackCapabilities.fromJson(
        const {
          'supportsNativeControls': false,
          'supportsSubtitles': false,
          'supportsAiDubbing': false,
          'supportsDownload': true,
          'supportsWatchParty': false,
          'supportsProgressTracking': false,
        },
        isEmbed: true,
        hasDownloadableSource: true,
      );
      expect(explicit.supportsNativeControls, isFalse);
      expect(explicit.supportsSubtitles, isFalse);
      expect(explicit.supportsAiDubbing, isFalse);
      expect(explicit.supportsDownload, isTrue);
      expect(explicit.supportsWatchParty, isFalse);
      expect(explicit.supportsProgressTracking, isFalse);

      final embedFallback = PlaybackCapabilities.fromJson(
        null,
        isEmbed: true,
        hasDownloadableSource: false,
      );
      expect(embedFallback.supportsNativeControls, isFalse);
      expect(embedFallback.supportsSubtitles, isFalse);
      expect(embedFallback.supportsAiDubbing, isFalse);
      expect(embedFallback.supportsDownload, isFalse);
      expect(embedFallback.supportsWatchParty, isFalse);
      expect(embedFallback.supportsProgressTracking, isFalse);

      final drmFallback = PlaybackCapabilities.fromJson(
        null,
        isEmbed: false,
        hasDownloadableSource: true,
        hasDrm: true,
      );
      expect(drmFallback.supportsNativeControls, isTrue);
      expect(drmFallback.supportsDownload, isFalse);

      final offline = PlaybackCapabilities.offlineLocal();
      expect(offline.supportsNativeControls, isTrue);
      expect(offline.supportsSubtitles, isTrue);
      expect(offline.supportsAiDubbing, isTrue);
      expect(offline.supportsDownload, isFalse);
      expect(offline.supportsWatchParty, isFalse);
      expect(offline.supportsProgressTracking, isTrue);

      final webNative = PlaybackCapabilities.fallback(isEmbed: false, isWeb: true);
      expect(webNative.supportsNativeControls, isTrue);
      expect(webNative.supportsDownload, isFalse);
      expect(webNative.supportsWatchParty, isTrue);
    });

    test('PlaybackSource.isEmbed and PlaybackSession capabilities round-trip & omit fallback', () {
      const embedSrc = PlaybackSource(
        id: 's1',
        label: 'Dự phòng',
        serverName: 'Server Embed',
        streamType: 'EMBED',
        manifestUrl: 'http://localhost:4000/v1/playback/embed-frame?token=t1',
        directManifestUrl: 'https://player.example.com/embed/1',
      );
      const hlsSrc = PlaybackSource(
        id: 's2',
        label: 'Nhanh',
        serverName: 'Server 1',
        streamType: 'hls',
        manifestUrl: 'https://cdn.example.com/master.m3u8',
        directManifestUrl: 'https://cdn.example.com/master.m3u8',
      );
      expect(embedSrc.isEmbed, isTrue);
      expect(hlsSrc.isEmbed, isFalse);

      final explicitSession = PlaybackSession.fromJson({
        'sessionId': 'sess-embed',
        'episodeId': 'ep-1',
        'streamType': 'embed',
        'manifestUrl': '/v1/playback/embed-frame?token=abc',
        'directManifestUrl': 'https://player.example.com/embed/1',
        'maxResolution': '1080p',
        'resumePositionSeconds': 0,
        'subtitles': const [],
        'expiresAt': '2030-01-01T00:00:00.000Z',
        'capabilities': {
          'supportsNativeControls': false,
          'supportsSubtitles': false,
          'supportsAiDubbing': false,
          'supportsDownload': true,
          'supportsWatchParty': false,
          'supportsProgressTracking': false,
        },
      });
      expect(explicitSession.capabilities.supportsNativeControls, isFalse);
      expect(explicitSession.capabilities.supportsDownload, isTrue);
      expect(
        explicitSession.toJson()['capabilities'],
        {
          'supportsNativeControls': false,
          'supportsSubtitles': false,
          'supportsAiDubbing': false,
          'supportsDownload': true,
          'supportsWatchParty': false,
          'supportsProgressTracking': false,
        },
      );

      final legacyEmbedSession = PlaybackSession.fromJson({
        'sessionId': 'sess-legacy-embed',
        'episodeId': 'ep-1',
        'streamType': 'embed',
        'manifestUrl': 'https://player.example.com/embed/1',
        'directManifestUrl': 'https://player.example.com/embed/1',
        'maxResolution': '720p',
        'resumePositionSeconds': 0,
        'subtitles': const [],
        'expiresAt': '2030-01-01T00:00:00.000Z',
      });
      expect(legacyEmbedSession.capabilities.supportsNativeControls, isFalse);
      expect(legacyEmbedSession.capabilities.supportsSubtitles, isFalse);
      expect(legacyEmbedSession.capabilities.supportsWatchParty, isFalse);
    });
  });

  group('InlineEmbedPlayer navigation security & fallback', () {
    test('isAllowedInlineEmbedNavigationUri restricts unsafe schemes and popups', () {
      final initial = Uri.parse(
        'http://localhost:4000/v1/playback/embed-frame?token=signed',
      );
      final fallback = Uri.parse('https://player.example.com/embed/99');

      expect(
        isAllowedInlineEmbedNavigationUri(
          Uri.parse('about:blank'),
          isMainFrame: true,
          isWindows: true,
          initialEmbedUri: initial,
          directFallbackUri: fallback,
        ),
        isTrue,
      );
      expect(
        isAllowedInlineEmbedNavigationUri(
          initial,
          isMainFrame: true,
          isWindows: true,
          initialEmbedUri: initial,
          directFallbackUri: fallback,
        ),
        isTrue,
      );
      expect(
        isAllowedInlineEmbedNavigationUri(
          Uri.parse('http://10.0.2.2:4000/v1/playback/embed-frame?token=abc'),
          isMainFrame: true,
          isWindows: false,
          initialEmbedUri: initial,
          directFallbackUri: fallback,
        ),
        isTrue,
      );
      expect(
        isAllowedInlineEmbedNavigationUri(
          fallback,
          isMainFrame: true,
          isWindows: true,
          initialEmbedUri: initial,
          directFallbackUri: fallback,
        ),
        isTrue,
      );
      expect(
        isAllowedInlineEmbedNavigationUri(
          Uri.parse('https://cdn-embed.example.net/player/123'),
          isMainFrame: false,
          isWindows: false,
          initialEmbedUri: initial,
          directFallbackUri: fallback,
        ),
        isTrue,
      );

      // Windows NewWindowRequested (`isMainFrame == false`) must always be blocked.
      expect(
        isAllowedInlineEmbedNavigationUri(
          Uri.parse('https://ads.example.com/popup'),
          isMainFrame: false,
          isWindows: true,
          initialEmbedUri: initial,
          directFallbackUri: fallback,
        ),
        isFalse,
      );
      // Top-level hijack to unrelated origin must be blocked.
      expect(
        isAllowedInlineEmbedNavigationUri(
          Uri.parse('https://ads.example.com/landing'),
          isMainFrame: true,
          isWindows: true,
          initialEmbedUri: initial,
          directFallbackUri: fallback,
        ),
        isFalse,
      );
      // Unsafe schemes & YouTube watch-page redirects must be blocked.
      expect(
        isAllowedInlineEmbedNavigationUri(
          Uri.parse('javascript:alert(1)'),
          isMainFrame: true,
          isWindows: false,
          initialEmbedUri: initial,
        ),
        isFalse,
      );
      expect(
        isAllowedInlineEmbedNavigationUri(
          Uri.parse('intent://open-app'),
          isMainFrame: false,
          isWindows: false,
          initialEmbedUri: initial,
        ),
        isFalse,
      );
      expect(
        isAllowedInlineEmbedNavigationUri(
          Uri.parse('https://www.youtube.com/watch?v=dQw4w9WgXcQ'),
          isMainFrame: false,
          isWindows: false,
          initialEmbedUri: initial,
        ),
        isFalse,
      );
    });

    testWidgets('InlineEmbedPlayer shows clean fallback card when WebViewPlatform is unavailable', (tester) async {
      var opened = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: InlineEmbedPlayer(
              embedUrl: 'http://localhost:4000/v1/playback/embed-frame?token=abc',
              onOpenExternal: () => opened = true,
            ),
          ),
        ),
      );

      expect(
        find.text('Thiết bị này chưa hỗ trợ phát trực tiếp video này.'),
        findsOneWidget,
      );
      expect(find.text('Mở trình duyệt'), findsOneWidget);

      await tester.tap(find.text('Mở trình duyệt'));
      expect(opened, isTrue);
    });
  });

  group('WatchViewModel & WatchScreen unified capabilities (Stage 3B-2)', () {
    late Directory tempDir;
    late LocalOfflineDb localDb;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('stage3b_watch_');
      localDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(tempDir.path, 'stage3b.db'),
      );
    });

    tearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await localDb.close();
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } on PathAccessException {
          // Best-effort cleanup on Windows SQLite handle release.
        }
      }
    });

    test('WatchViewModel switches cleanly between native and embed, gates subtitles/dub/heartbeat, and exposes offlineLocal', () async {
      var subtitleSearchCalls = 0;
      var heartbeatCalls = 0;
      final mockClient = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/titles/mixed-series') {
          return _json({
            'id': 't-mix',
            'slug': 'mixed-series',
            'type': 'series',
            'title': 'Phim Đa Nguồn',
            'genres': const [],
            'seasons': const [],
            'episodes': [
              {
                'id': 'ep-1',
                'slug': 'tap-1',
                'episodeNumber': 1,
                'title': 'Khởi đầu',
                'durationSeconds': 1200,
                'isFreePreview': true,
                'drmProtected': false,
              },
            ],
          });
        }
        if (path == '/v1/playback/session' && request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final sourceId = (body['sourceId'] as String?) ?? 'src-native';
          final isEmbed = sourceId == 'src-embed';
          return _json({
            'sessionId': 'sess-$sourceId',
            'episodeId': 'ep-1',
            'streamType': isEmbed ? 'embed' : 'hls',
            'manifestUrl': isEmbed
                ? '/v1/playback/embed-frame?token=signed-tok'
                : 'https://cdn.example.com/ep1/master.m3u8',
            'directManifestUrl': isEmbed
                ? 'https://player.example.com/embed/ep1'
                : 'https://cdn.example.com/ep1/master.m3u8',
            'maxResolution': '1080p',
            'resumePositionSeconds': 0,
            'subtitles': isEmbed
                ? const []
                : [
                    {
                      'id': 'sub-vi',
                      'languageCode': 'vi',
                      'label': 'Tiếng Việt',
                      'format': 'vtt',
                      'url': 'https://cdn.example.com/sub.vtt',
                      'isDefault': true,
                    },
                  ],
            'capabilities': {
              'supportsNativeControls': !isEmbed,
              'supportsSubtitles': !isEmbed,
              'supportsAiDubbing': !isEmbed,
              'supportsDownload': true,
              'supportsWatchParty': !isEmbed,
              'supportsProgressTracking': !isEmbed,
            },
            'expiresAt': '2030-01-01T00:00:00.000Z',
            'activeSourceId': sourceId,
            'sources': [
              {
                'id': 'src-native',
                'label': 'Máy chủ chính',
                'serverName': 'Server 1',
                'streamType': 'hls',
                'manifestUrl': 'https://cdn.example.com/ep1/master.m3u8',
                'directManifestUrl': 'https://cdn.example.com/ep1/master.m3u8',
                'isDefault': true,
              },
              {
                'id': 'src-embed',
                'label': 'Máy chủ dự phòng',
                'serverName': 'Server 2',
                'streamType': 'embed',
                'manifestUrl': '/v1/playback/embed-frame?token=signed-tok',
                'directManifestUrl': 'https://player.example.com/embed/ep1',
                'isDefault': false,
              },
            ],
          });
        }
        if (path == '/v1/playback/ai-dub/cues' && request.method == 'POST') {
          return _json({
            'cues': [
              {
                'index': 0,
                'startSeconds': 1.0,
                'endSeconds': 3.0,
                'text': 'Xin chào',
              },
            ],
          });
        }
        if (path.startsWith('/v1/playback/subtitles/episode/')) {
          subtitleSearchCalls++;
          return _json({'subtitles': const []});
        }
        if (path == '/v1/playback/heartbeat') {
          heartbeatCalls++;
          return _json({'ok': true, 'expiresAt': '2030-01-01T00:00:00.000Z'});
        }
        if (path.startsWith('/v1/playback/session/') &&
            request.method == 'DELETE') {
          return _json({'ok': true});
        }
        return _json({'message': 'Not found'}, 404);
      });

      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: mockClient,
      );
      final authSession = _TestAuthSession();
      final engine = _TestPlayerEngine();
      final dubEngine = _TestAiDubbingEngine();

      final vm = WatchViewModel(
        slug: 'mixed-series',
        catalogRepository: CatalogRepository(apiClient: apiClient),
        playbackRepository: PlaybackRepository(
          apiClient: apiClient,
          authSession: authSession,
          localDb: localDb,
        ),
        offlineRepository: OfflineRepository(
          apiClient: apiClient,
          authSession: authSession,
          localDb: localDb,
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        ),
        authSession: authSession,
        windowControl: _TestWindowControl(),
        playerEngine: engine,
        aiDubbingEngine: dubEngine,
      );

      await vm.initialize();
      expect(vm.capabilities.supportsNativeControls, isTrue);
      expect(vm.capabilities.supportsSubtitles, isTrue);
      expect(vm.capabilities.supportsAiDubbing, isTrue);
      expect(vm.capabilities.supportsWatchParty, isTrue);
      expect(vm.capabilities.supportsProgressTracking, isTrue);

      await vm.toggleAiDubbing(true);
      expect(vm.isAiDubbingEnabled, isTrue);
      expect(vm.aiDubState, AiDubState.active);

      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(seconds: 25),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(vm.isInIntroWindow, isTrue);

      final stopBeforeSwitch = dubEngine.stopCalls;
      await vm.switchServer('src-embed');

      expect(vm.capabilities.supportsNativeControls, isFalse);
      expect(vm.capabilities.supportsSubtitles, isFalse);
      expect(vm.capabilities.supportsAiDubbing, isFalse);
      expect(vm.capabilities.supportsWatchParty, isFalse);
      expect(vm.capabilities.supportsProgressTracking, isFalse);
      expect(
        vm.activeEmbedUrl,
        'http://localhost:4000/v1/playback/embed-frame?token=signed-tok',
      );
      expect(
        vm.activeDirectEmbedFallbackUrl,
        'https://player.example.com/embed/ep1',
      );
      expect(vm.isAiDubbingEnabled, isFalse);
      expect(vm.aiDubState, AiDubState.idle);
      expect(dubEngine.stopCalls, greaterThan(stopBeforeSwitch));
      expect(vm.isHudPinned, isFalse);
      expect(vm.isInIntroWindow, isFalse);
      expect(vm.isInOutroWindow, isFalse);
      expect(subtitleSearchCalls, 0);
      expect(heartbeatCalls, 0);

      vm.dispose();

      // Verify offlineLocal capabilities when initialized with an offlineId.
      final offlinePlaylist = File(p.join(tempDir.path, 'playlist.m3u8'));
      await offlinePlaylist.writeAsString('#EXTM3U\n');
      await localDb.upsertDownload(
        LocalOfflineRecord(
          id: 'dl-3b',
          episodeId: 'ep-offline',
          titleSlug: 'offline-film',
          titleName: 'Phim Ngoại Tuyến',
          episodeTitle: 'Tập 1',
          localManifestPath: offlinePlaylist.path,
          drmMode: OfflineDrmMode.desktopAes256,
          licenseExpiresAt: DateTime.utc(2030, 1, 1),
          status: OfflineDownloadStatus.active,
          progressPercent: 100,
          streamType: 'hls',
          createdAt: DateTime.utc(2026, 12, 1),
        ),
      );

      final offlineEngine = _TestPlayerEngine();
      final offlineVm = WatchViewModel(
        slug: 'offline-film',
        offlineId: 'dl-3b',
        catalogRepository: CatalogRepository(apiClient: apiClient),
        playbackRepository: PlaybackRepository(
          apiClient: apiClient,
          authSession: authSession,
          localDb: localDb,
        ),
        offlineRepository: OfflineRepository(
          apiClient: apiClient,
          authSession: authSession,
          localDb: localDb,
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        ),
        authSession: authSession,
        windowControl: _TestWindowControl(),
        playerEngine: offlineEngine,
        aiDubbingEngine: _TestAiDubbingEngine(),
      );

      await offlineVm.initialize();
      expect(offlineVm.offlineRecord, isNotNull);
      expect(offlineVm.capabilities.supportsNativeControls, isTrue);
      expect(offlineVm.capabilities.supportsSubtitles, isTrue);
      expect(offlineVm.capabilities.supportsAiDubbing, isTrue);
      expect(offlineVm.capabilities.supportsDownload, isFalse);
      expect(offlineVm.capabilities.supportsWatchParty, isFalse);
      expect(offlineVm.capabilities.supportsProgressTracking, isTrue);
      offlineVm.dispose();
    });

    testWidgets(
      'WatchScreen embed mode renders 48px docked controls outside WebView, gates shortcuts & unsupported actions, and switches cleanly to native',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 720);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final mockClient = MockClient((request) async {
          final path = request.url.path;
          if (path == '/v1/catalog/titles/embed-series') {
            return _json({
              'id': 't-embed',
              'slug': 'embed-series',
              'type': 'series',
              'title': 'Phim Nhúng Thử Nghiệm',
              'genres': const [],
              'seasons': const [],
              'episodes': [
                {
                  'id': 'ep-1',
                  'slug': 'tap-1',
                  'episodeNumber': 1,
                  'title': 'Khởi đầu',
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
            final epId = body['episodeId'] as String;
            final sourceId = (body['sourceId'] as String?) ?? 'src-embed';
            final isEmbed = sourceId == 'src-embed';
            return _json({
              'sessionId': 'sess-$epId-$sourceId',
              'episodeId': epId,
              'streamType': isEmbed ? 'embed' : 'hls',
              'manifestUrl': isEmbed
                  ? 'http://localhost:4000/v1/playback/embed-frame?token=tok-$epId'
                  : 'https://cdn.example.com/$epId/master.m3u8',
              'directManifestUrl': isEmbed
                  ? 'https://player.example.com/embed/$epId'
                  : 'https://cdn.example.com/$epId/master.m3u8',
              'maxResolution': '1080p',
              'resumePositionSeconds': 0,
              'subtitles': const [],
              'capabilities': {
                'supportsNativeControls': !isEmbed,
                'supportsSubtitles': !isEmbed,
                'supportsAiDubbing': !isEmbed,
                'supportsDownload': !isEmbed,
                'supportsWatchParty': !isEmbed,
                'supportsProgressTracking': !isEmbed,
              },
              'expiresAt': '2030-01-01T00:00:00.000Z',
              'activeSourceId': sourceId,
              'sources': [
                {
                  'id': 'src-embed',
                  'label': 'Máy chủ nhúng',
                  'serverName': 'Embed 1',
                  'streamType': 'embed',
                  'manifestUrl':
                      'http://localhost:4000/v1/playback/embed-frame?token=tok-$epId',
                  'directManifestUrl': 'https://player.example.com/embed/$epId',
                  'isDefault': true,
                },
                {
                  'id': 'src-hls',
                  'label': 'Máy chủ trực tiếp',
                  'serverName': 'Native 1',
                  'streamType': 'hls',
                  'manifestUrl': 'https://cdn.example.com/$epId/master.m3u8',
                  'directManifestUrl':
                      'https://cdn.example.com/$epId/master.m3u8',
                  'isDefault': false,
                },
              ],
            });
          }
          if (path.startsWith('/v1/playback/session/') &&
              request.method == 'DELETE') {
            return _json({'ok': true});
          }
          if (path == '/v1/reviews/titles/embed-series') {
            return _json({
              'titleSlug': 'embed-series',
              'userSummary': {
                'averageRating': 4.8,
                'totalReviews': 0,
                'distribution': const {},
              },
              'myReview': null,
              'externalRatings': const [],
              'reviews': const [],
              'total': 0,
            });
          }
          if (path == '/v1/reviews/titles/embed-series/comments') {
            return _json({
              'titleSlug': 'embed-series',
              'episodeId': 'ep-1',
              'summary': {'count': 1, 'ratedCount': 0},
              'comments': [
                {
                  'id': 'cmt-1',
                  'titleSlug': 'embed-series',
                  'episodeId': 'ep-1',
                  'episodeNumber': 1,
                  'authorName': 'Khán giả',
                  'comment': 'Rất ổn định!',
                  'createdAt': '2026-12-01T00:00:00.000Z',
                  'updatedAt': '2026-12-01T00:00:00.000Z',
                  'isMine': false,
                },
              ],
              'page': 1,
              'limit': 15,
              'total': 1,
            });
          }
          return _json({'message': 'Not found'}, 404);
        });

        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: mockClient,
        );
        final authSession = _TestAuthSession();
        final engine = _TestPlayerEngine();
        final windowControl = _TestWindowControl();
        final uiLocalDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: inMemoryDatabasePath,
        );
        final watchPartyRepo = WatchPartyRepository(apiClient: apiClient);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: WatchScreen(
              slug: 'embed-series',
              catalogRepository: CatalogRepository(apiClient: apiClient),
              playbackRepository: PlaybackRepository(
                apiClient: apiClient,
                authSession: authSession,
                localDb: uiLocalDb,
              ),
              offlineRepository: OfflineRepository(
                apiClient: apiClient,
                authSession: authSession,
                localDb: uiLocalDb,
                desktopVault: DesktopOfflineVault(),
                androidBridge: AndroidMedia3OfflineBridge(),
              ),
              reviewRepository: ReviewRepository(
                apiClient: apiClient,
                authSession: authSession,
              ),
              watchPartyRepository: watchPartyRepo,
              authSession: authSession,
              windowControl: windowControl,
              playerEngineFactory: () => engine,
            ),
          ),
        );

        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump(const Duration(milliseconds: 80));

        // Docked top bar + InlineEmbedPlayer rendered cleanly outside each other.
        expect(find.byType(InlineEmbedPlayer), findsOneWidget);
        expect(find.byTooltip('Quay lại'), findsOneWidget);
        expect(find.byTooltip('Đổi máy chủ phát'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byTooltip('Đổi máy chủ phát'),
            matching: find.text('Máy chủ 1'),
          ),
          findsOneWidget,
        );
        expect(find.byTooltip('Danh sách tập'), findsOneWidget);
        expect(find.byTooltip('Tập tiếp theo'), findsOneWidget);
        expect(find.byTooltip('Bình luận & Đánh giá'), findsOneWidget);
        expect(find.byTooltip('Mở ngoài trình duyệt'), findsNothing);
        expect(find.text('Mở nguồn gốc'), findsNothing);
        expect(find.byTooltip('Toàn màn hình'), findsOneWidget);

        // Verify docked top bar does not overlap InlineEmbedPlayer vertical bounds.
        final embedTop = tester.getTopLeft(find.byType(InlineEmbedPlayer)).dy;
        expect(embedTop, greaterThanOrEqualTo(48.0));

        // Unsupported capabilities are hidden in both docked bar & Watch Hub!
        expect(find.text('Xem chung'), findsNothing);
        expect(find.text('Tải tập này'), findsNothing);
        expect(find.byTooltip('Phụ đề'), findsNothing);
        expect(find.byTooltip('Lồng tiếng AI'), findsNothing);
        expect(find.text('Phụ đề'), findsNothing);
        expect(find.text('Lồng tiếng AI'), findsNothing);

        // Zero forbidden technical jargon in UI.
        for (final jargon in const [
          'HLS',
          'MP4',
          'MacCMS',
          'WebView2',
          'iframe',
          'SQLite',
        ]) {
          expect(find.textContaining(jargon), findsNothing);
        }

        // Keyboard shortcuts: playback keys ignored in embed mode; E/C/F/Esc remain active!
        final pausesBeforeKeys = engine.pauseCalls;
        final playsBeforeKeys = engine.playCalls;
        final seeksBeforeKeys = engine.seekCalls;
        final volumeBeforeKeys = engine.volumeCalls;
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
        await tester.pump();
        expect(engine.pauseCalls, pausesBeforeKeys);
        expect(engine.playCalls, playsBeforeKeys);
        expect(engine.seekCalls, seeksBeforeKeys);
        expect(engine.volumeCalls, volumeBeforeKeys);

        await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Danh sách tập'), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Danh sách tập'), findsNothing);

        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Bình luận & Đánh giá'), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Bình luận & Đánh giá'), findsNothing);

        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.pump();
        expect(windowControl.fullscreenCalls.last, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(windowControl.fullscreenCalls.last, isFalse);

        // Switch from embed server to native server via docked Server Switcher!
        await tester.tap(find.byTooltip('Đổi máy chủ phát'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Máy chủ 2').last);
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump(const Duration(milliseconds: 80));

        expect(find.byType(InlineEmbedPlayer), findsNothing);
        expect(find.byKey(const ValueKey('native-video-view')), findsOneWidget);
        expect(find.byTooltip('Phụ đề'), findsOneWidget);
        expect(find.byTooltip('Lồng tiếng AI'), findsOneWidget);
        expect(find.byTooltip('Xem chung'), findsOneWidget);
        expect(find.text('Tải tập này'), findsOneWidget);

        // Narrow phone width in embed mode must not overflow.
        await tester.tap(find.byTooltip('Máy chủ phát'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Máy chủ 1').last);
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump(const Duration(milliseconds: 80));

        tester.view.physicalSize = const Size(400, 800);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(InlineEmbedPlayer), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.runAsync(() => uiLocalDb.close());
      },
    );

    test(
      'formatPlaybackServerDisplayLabel masks raw provider names defensively',
      () {
        PlaybackSource make(String label, String serverName) => PlaybackSource(
              id: 's-1',
              label: label,
              serverName: serverName,
              streamType: 'hls',
              manifestUrl: 'https://cdn.example.com/a.m3u8',
              directManifestUrl: 'https://cdn.example.com/a.m3u8',
            );

        expect(
          formatPlaybackServerDisplayLabel(make('KKPhim', 'VIP #1'), 0),
          'Máy chủ 1',
        );
        expect(
          formatPlaybackServerDisplayLabel(
            make('SuoNi 4K', 'Thuyet Minh'),
            1,
          ),
          'Máy chủ 2 · Thuyết minh',
        );
        expect(
          formatPlaybackServerDisplayLabel(
            make('Bilibili Vietsub', 'BL'),
            2,
          ),
          'Máy chủ 3 · Vietsub',
        );
        expect(
          formatPlaybackServerDisplayLabel(
            make('Máy chủ 1 · Lồng tiếng', 'NguonC'),
            0,
          ),
          'Máy chủ 1 · Lồng tiếng',
        );
      },
    );
  });
}
