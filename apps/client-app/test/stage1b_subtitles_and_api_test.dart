import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/core/platform/platform_info.dart';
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
import 'package:movie_client_app/player/ai_dubbing_models.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/player/app_player_engine.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/features/watch/watch_screen.dart';
import 'package:movie_client_app/ui/features/watch/watch_view_model.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestPlayerEngine implements AppPlayerEngine {
  final _controller = StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  final List<SubtitleTrack> externalSubtitles = [];
  final List<double> subtitleDelays = [];
  final List<double> volumeChanges = [];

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
  Future<void> addExternalSubtitle(SubtitleTrack track) async {
    externalSubtitles.add(track);
  }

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
  Future<void> setSubtitleDelay(double delaySeconds) async {
    subtitleDelays.add(delaySeconds);
  }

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
    volumeChanges.add(volume);
    emitSnapshot(_snapshot.copyWith(volume: volume));
  }

  @override
  Stream<PlayerSnapshot> get snapshotStream => _controller.stream;
}

class _TestAiDubbingEngine implements AiDubbingEngine {
  final List<String> playedUrls = [];
  VoidCallback? _onCompleted;
  VoidCallback? _onError;

  void triggerError() {
    final errCb = _onError;
    final compCb = _onCompleted;
    _onError = null;
    _onCompleted = null;
    errCb?.call();
    compCb?.call();
  }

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
  }) async {
    if (shouldStartPlayback != null && !shouldStartPlayback()) {
      onCompleted?.call();
      return;
    }
    playedUrls.add(url);
    _onCompleted = onCompleted;
    _onError = onError;
    onPlaybackStarted?.call();
  }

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
    _onCompleted = null;
    _onError = null;
  }

  @override
  Future<void> releaseIdleResources() async {}

  @override
  Future<void> dispose() async {
    _onCompleted = null;
    _onError = null;
  }
}

class _TestWindowControl implements WindowControlPort {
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

class _TestAuthSession extends ChangeNotifier implements AuthSessionPort {
  @override
  String get apiBaseUrl => 'http://10.0.2.2:4000';

  @override
  String? get currentEmail => 'viewer@example.com';

  @override
  AuthSession? get currentSession => null;

  @override
  String? get currentUserId => 'user-1';

  @override
  String getDeviceName() => 'Android Emulator';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-stage1b';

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

  group('ApiClient & PlaybackRepository Stage 1B', () {
    test('resolveApiUrl normalizes loopback and relative API URLs while keeping external URLs', () {
      final client = ApiClient(
        baseUrl: 'http://10.0.2.2:4000/',
        httpClient: MockClient((_) async => _json({})),
      );

      expect(
        client.resolveApiUrl('http://localhost:4000/v1/playback/subtitles/vtt?token=abc'),
        'http://10.0.2.2:4000/v1/playback/subtitles/vtt?token=abc',
      );
      expect(
        client.resolveApiUrl('http://127.0.0.1:4000/v1/playback/subtitles/cached/1.vtt?rev=2'),
        'http://10.0.2.2:4000/v1/playback/subtitles/cached/1.vtt?rev=2',
      );
      expect(
        client.resolveApiUrl('/v1/playback/subtitles/vtt?token=xyz'),
        'http://10.0.2.2:4000/v1/playback/subtitles/vtt?token=xyz',
      );
      expect(
        client.resolveApiUrl('https://cdn.example.com/subs/vi.vtt?sig=1'),
        'https://cdn.example.com/subs/vi.vtt?sig=1',
      );
      expect(
        client.resolveApiUrl('http://localhost:3000/watch/film'),
        'http://localhost:3000/watch/film',
      );
      expect(
        client.resolveApiUrl('/storage/emulated/0/Download/movie.srt'),
        '/storage/emulated/0/Download/movie.srt',
      );
    });

    test('getJson respects custom per-request timeout override', () async {
      final slowClient = MockClient((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 120));
        return _json({'ok': true});
      });
      final apiClient = ApiClient(
        baseUrl: 'http://10.0.2.2:4000',
        httpClient: slowClient,
        timeout: const Duration(seconds: 10),
      );

      await expectLater(
        () => apiClient.getJson(
          '/v1/ping',
          timeout: const Duration(milliseconds: 25),
        ),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 408),
        ),
      );
    });

    test('PlaybackRepository resolves subtitle URLs and forwards titleSlug, context, and cancel DELETE', () async {
      final capturedRequests = <Map<String, dynamic>>[];
      final mockClient = MockClient((request) async {
        final decodedBody = request.body.isNotEmpty
            ? jsonDecode(request.body) as Map<String, dynamic>
            : null;
        capturedRequests.add({
          'method': request.method,
          'path': request.url.path,
          'query': request.url.queryParameters,
          'body': decodedBody,
        });

        if (request.url.path == '/v1/playback/session') {
          return _json({
            'sessionId': 'sess-1',
            'episodeId': 'ep-1',
            'streamType': 'hls',
            'manifestUrl': 'https://cdn.example.com/master.m3u8',
            'directManifestUrl': 'https://cdn.example.com/master.m3u8',
            'maxResolution': '1080p',
            'resumePositionSeconds': 0,
            'subtitles': [
              {
                'id': 'sub-1',
                'languageCode': 'vi',
                'label': 'Tiếng Việt',
                'format': 'vtt',
                'url': 'http://localhost:4000/v1/playback/subtitles/vtt?token=t1',
                'isDefault': true,
              },
            ],
            'expiresAt': '2030-01-01T00:00:00.000Z',
          });
        }
        if (request.url.path == '/v1/playback/subtitles/episode/ep-1') {
          return _json({
            'subtitles': [
              {
                'id': 'sub-2',
                'languageCode': 'vi',
                'label': 'Vietsub',
                'format': 'vtt',
                'url': '/v1/playback/subtitles/cached/abc.vtt',
                'isDefault': true,
              },
            ],
          });
        }
        if (request.url.path == '/v1/playback/subtitles/vietsub') {
          return _json({
            'track': {
              'id': 'sub-3',
              'languageCode': 'vi',
              'label': 'Custom',
              'format': 'vtt',
              'url': 'http://127.0.0.1:4000/v1/playback/subtitles/cached/custom.vtt',
              'isDefault': true,
            },
          });
        }
        if (request.url.path == '/v1/playback/ai-dub/cues') {
          return _json({'cues': []});
        }
        if (request.url.path == '/v1/playback/subtitles/auto-generate' &&
            request.method == 'POST') {
          return _json({
            'jobId': 'job-99',
            'status': 'ready',
            'language': 'zh',
            'revision': 1,
            'cueCount': 1,
            'processedSeconds': 10,
            'durationSeconds': 120,
            'track': {
              'id': 'sub-asr',
              'languageCode': 'vi',
              'label': 'AI Vietsub',
              'format': 'vtt',
              'url': 'http://localhost:4000/v1/playback/subtitles/cached/asr.vtt?rev=1',
              'isDefault': true,
            },
            'cues': [],
          });
        }
        if (request.url.path == '/v1/playback/subtitles/auto-generate/job-99' &&
            request.method == 'DELETE') {
          return _json({'ok': true});
        }
        return _json({'message': 'Not found'}, 404);
      });

      final apiClient = ApiClient(
        baseUrl: 'http://10.0.2.2:4000',
        httpClient: mockClient,
      );
      final repo = PlaybackRepository(
        apiClient: apiClient,
        authSession: _TestAuthSession(),
      );

      final session = await repo.createSession('ep-1', titleSlug: 'my-slug');
      expect(
        session.subtitles.single.url,
        'http://10.0.2.2:4000/v1/playback/subtitles/vtt?token=t1',
      );
      expect(capturedRequests.last['body']['titleSlug'], 'my-slug');

      final subs = await repo.fetchEpisodeSubtitles('ep-1', titleSlug: 'my-slug');
      expect(subs.single.url, 'http://10.0.2.2:4000/v1/playback/subtitles/cached/abc.vtt');
      expect(capturedRequests.last['query']['titleSlug'], 'my-slug');

      final vietsub = await repo.createVietsubTrack(
        content: '1\n00:00:01,000 --> 00:00:02,000\nHi',
        translateToVi: true,
        context: {'title': 'Phim Test'},
      );
      expect(
        vietsub.url,
        'http://10.0.2.2:4000/v1/playback/subtitles/cached/custom.vtt',
      );
      expect(capturedRequests.last['body']['context']['title'], 'Phim Test');

      await repo.fetchAiDubCues(
        vttText: 'WEBVTT\n\n00:01.000 --> 00:02.000\nXin chao',
        context: {'title': 'Phim Test'},
      );
      expect(capturedRequests.last['body']['context']['title'], 'Phim Test');

      final asrSnap = await repo.startAutoGenerateVietsub(
        episodeId: 'ep-1',
        titleSlug: 'my-slug',
      );
      expect(
        asrSnap.track?.url,
        'http://10.0.2.2:4000/v1/playback/subtitles/cached/asr.vtt?rev=1',
      );
      expect(capturedRequests.last['body']['titleSlug'], 'my-slug');

      await repo.cancelAutoGenerateVietsub('job-99');
      expect(capturedRequests.last['method'], 'DELETE');
      expect(
        capturedRequests.last['path'],
        '/v1/playback/subtitles/auto-generate/job-99',
      );
    });
  });

  group('PlatformInfo.readLocalFileText', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('platform_read_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('reads UTF-8 (with BOM), Latin1 fallback, file:// URIs, and enforces 3MB limit', () async {
      final utf8File = File(p.join(tempDir.path, 'utf8.srt'));
      await utf8File.writeAsBytes([
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('1\n00:00:01,000 --> 00:00:03,000\nXin chào'),
      ]);
      expect(
        await PlatformInfo.readLocalFileText(utf8File.path),
        '1\n00:00:01,000 --> 00:00:03,000\nXin chào',
      );
      expect(
        await PlatformInfo.readLocalFileText(Uri.file(utf8File.path).toString()),
        '1\n00:00:01,000 --> 00:00:03,000\nXin chào',
      );

      final latin1File = File(p.join(tempDir.path, 'latin1.srt'));
      await latin1File.writeAsBytes(latin1.encode('Caf\u00e9 noir'));
      expect(await PlatformInfo.readLocalFileText(latin1File.path), 'Café noir');

      expect(
        await PlatformInfo.readLocalFileText(p.join(tempDir.path, 'missing.srt')),
        isNull,
      );

      final oversizeFile = File(p.join(tempDir.path, 'oversize.srt'));
      await oversizeFile.writeAsBytes(
        List<int>.filled(3 * 1024 * 1024 + 1, 0x41),
      );
      expect(await PlatformInfo.readLocalFileText(oversizeFile.path), isNull);
    });
  });

  group('WatchViewModel & WatchScreen Stage 1B workflows', () {
    late Directory tempDir;
    late LocalOfflineDb localDb;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('watch_stage1b_test_');
      localDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(tempDir.path, 'watch_stage1b.db'),
      );
    });

    tearDown(() async {
      await localDb.close();
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } on PathAccessException {
          // Best-effort cleanup on Windows SQLite handle release.
        }
      }
    });

    test('ASR polling tolerates up to 5 transient errors, stops immediately on 404/422, and supports cancel', () async {
      var pollAttempts = 0;
      var statusCodeOnPoll = 502;
      var cancelCalled = false;

      final mockClient = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/titles/test-series') {
          return _json({
            'id': 't-1',
            'slug': 'test-series',
            'type': 'series',
            'title': 'Phim Test',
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
          });
        }
        if (path == '/v1/playback/session' && request.method == 'POST') {
          return _json({
            'sessionId': 'sess-1',
            'episodeId': 'ep-1',
            'streamType': 'hls',
            'manifestUrl': 'https://cdn.example.com/master.m3u8',
            'directManifestUrl': 'https://cdn.example.com/master.m3u8',
            'maxResolution': '1080p',
            'resumePositionSeconds': 0,
            'subtitles': [],
            'expiresAt': '2030-01-01T00:00:00.000Z',
          });
        }
        if (path == '/v1/playback/subtitles/auto-generate' &&
            request.method == 'POST') {
          return _json({
            'jobId': 'job-poll-1',
            'status': 'processing',
            'language': 'und',
            'revision': 0,
            'cueCount': 0,
            'processedSeconds': 0,
            'durationSeconds': 600,
          });
        }
        if (path == '/v1/playback/subtitles/auto-generate/job-poll-1' &&
            request.method == 'GET') {
          pollAttempts += 1;
          if (statusCodeOnPoll == 404) {
            return _json({'message': 'Job missing'}, 404);
          }
          if (pollAttempts <= 5) {
            return _json({'message': 'Gateway timeout'}, 502);
          }
          return _json({
            'jobId': 'job-poll-1',
            'status': 'completed',
            'language': 'zh',
            'revision': 1,
            'cueCount': 1,
            'processedSeconds': 600,
            'durationSeconds': 600,
            'track': {
              'id': 'sub-asr-1',
              'languageCode': 'vi',
              'label': 'AI Vietsub',
              'format': 'vtt',
              'url': '/v1/playback/subtitles/cached/done.vtt?rev=1',
              'isDefault': true,
            },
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
        if (path == '/v1/playback/subtitles/auto-generate/job-poll-1' &&
            request.method == 'DELETE') {
          cancelCalled = true;
          return _json({'ok': true});
        }
        return _json({'message': 'Not found'}, 404);
      });

      final apiClient = ApiClient(
        baseUrl: 'http://10.0.2.2:4000',
        httpClient: mockClient,
      );
      final authSession = _TestAuthSession();
      final engine = _TestPlayerEngine();
      final vm = WatchViewModel(
        slug: 'test-series',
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
      );

      await vm.initialize();
      await vm.generateAutoVietsubFromAudio();
      expect(vm.isGeneratingAiSubtitles, isTrue);

      // 5 consecutive 502s must NOT kill the polling job; 6th poll succeeds.
      await Future<void>.delayed(const Duration(milliseconds: 15500));
      expect(pollAttempts, 6);
      expect(vm.isGeneratingAiSubtitles, isFalse);
      expect(
        vm.selectedSubtitle?.url,
        'http://10.0.2.2:4000/v1/playback/subtitles/cached/done.vtt?rev=1',
      );
      expect(engine.subtitleDelays.last, 0.0);

      // Now test immediate stop on 404 and cancelAutoVietsub.
      pollAttempts = 0;
      statusCodeOnPoll = 404;
      await vm.generateAutoVietsubFromAudio(forceStartSeconds: 30);
      await Future<void>.delayed(const Duration(milliseconds: 2800));
      expect(pollAttempts, 1);
      expect(vm.isGeneratingAiSubtitles, isFalse);

      // Test explicit cancelAutoVietsub sends DELETE.
      statusCodeOnPoll = 502;
      pollAttempts = 0;
      await vm.generateAutoVietsubFromAudio(forceStartSeconds: 60);
      expect(vm.isGeneratingAiSubtitles, isTrue);
      await vm.cancelAutoVietsub();
      expect(vm.isGeneratingAiSubtitles, isFalse);
      expect(cancelCalled, isTrue);

      vm.dispose();
    });

    test('switchServer preserves external subtitles and initializes AI dubbing; local import sends content & vttText; TTS errors surface and restore volume', () async {
      final vietsubBodies = <Map<String, dynamic>>[];
      final cueBodies = <Map<String, dynamic>>[];
      final localSrt = File(p.join(tempDir.path, 'local_test.srt'));
      await localSrt.writeAsString('1\n00:00:01,000 --> 00:00:04,000\nXin chào');

      final mockClient = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/titles/test-series') {
          return _json({
            'id': 't-1',
            'slug': 'test-series',
            'type': 'series',
            'title': 'Phim Test',
            'originalTitle': 'Test Original',
            'genres': [
              {'id': 'g-1', 'slug': 'hanh-dong', 'name': 'Hành Động'},
            ],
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
          });
        }
        if (path == '/v1/playback/session' && request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final sourceId = (body['sourceId'] as String?) ?? 'src-1';
          return _json({
            'sessionId': 'sess-$sourceId',
            'episodeId': 'ep-1',
            'streamType': 'hls',
            'manifestUrl': 'https://cdn.example.com/$sourceId.m3u8',
            'directManifestUrl': 'https://cdn.example.com/$sourceId.m3u8',
            'maxResolution': '1080p',
            'resumePositionSeconds': 0,
            'subtitles': [],
            'expiresAt': '2030-01-01T00:00:00.000Z',
            'activeSourceId': sourceId,
            'sources': [
              {
                'id': 'src-1',
                'label': 'Server 1',
                'serverName': 'S1',
                'streamType': 'hls',
                'manifestUrl': 'https://cdn.example.com/src-1.m3u8',
                'directManifestUrl': 'https://cdn.example.com/src-1.m3u8',
                'isDefault': true,
              },
              {
                'id': 'src-2',
                'label': 'Server 2',
                'serverName': 'S2',
                'streamType': 'hls',
                'manifestUrl': 'https://cdn.example.com/src-2.m3u8',
                'directManifestUrl': 'https://cdn.example.com/src-2.m3u8',
                'isDefault': false,
              },
            ],
          });
        }
        if (path == '/v1/playback/subtitles/vietsub' && request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          vietsubBodies.add(body);
          return _json({
            'track': {
              'id': 'sub-local-vi',
              'languageCode': 'vi',
              'label': 'Local Vietsub',
              'format': 'vtt',
              'url': '/v1/playback/subtitles/cached/local-vi.vtt',
              'isDefault': true,
            },
          });
        }
        if (path == '/v1/playback/ai-dub/cues' && request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          cueBodies.add(body);
          return _json({
            'cues': [
              {'index': 0, 'startSeconds': 1.0, 'endSeconds': 3.0, 'text': 'Một'},
              {'index': 1, 'startSeconds': 4.0, 'endSeconds': 6.0, 'text': 'Hai'},
              {'index': 2, 'startSeconds': 7.0, 'endSeconds': 9.0, 'text': 'Ba'},
            ],
          });
        }
        if (path.startsWith('/v1/playback/session/') &&
            request.method == 'DELETE') {
          return _json({'ok': true});
        }
        return _json({'message': 'Not found'}, 404);
      });

      final apiClient = ApiClient(
        baseUrl: 'http://10.0.2.2:4000',
        httpClient: mockClient,
      );
      final authSession = _TestAuthSession();
      final engine = _TestPlayerEngine();
      final dubEngine = _TestAiDubbingEngine();
      final vm = WatchViewModel(
        slug: 'test-series',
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

      // Sync _userTargetVolume from playerSnapshot when not ducked.
      engine.emitSnapshot(engine.currentSnapshot.copyWith(volume: 0.6));
      await Future<void>.delayed(Duration.zero);
      expect(vm.volume, closeTo(0.6, 0.001));

      // Local file import via importAndTranslateVietsub(localFilePath: ...) sends content.
      await vm.importAndTranslateVietsub(
        localFilePath: localSrt.path,
        label: 'Local Vietsub',
        translateToVi: false,
      );
      expect(vietsubBodies.last['content'], contains('Xin chào'));
      expect(vietsubBodies.last['url'], isNull);
      expect(vietsubBodies.last['translateToVi'], isFalse);
      expect(vietsubBodies.last['context']['title'], 'Phim Test');
      expect(engine.subtitleDelays.last, 0.0);

      // switchServer preserves external subtitle and re-attaches it to engine.
      final extCallsBefore = engine.externalSubtitles.length;
      await vm.toggleAiDubbing(true);
      await vm.switchServer('src-2');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(vm.selectedSubtitle?.id, 'sub-local-vi');
      expect(engine.externalSubtitles.length, greaterThan(extCallsBefore));
      expect(vm.aiDubState, AiDubState.active);

      // Local file loaded via loadExternalSubtitle uses vttText fallback for AI dub cues.
      await vm.loadExternalSubtitle(pathOrUrl: localSrt.path, label: 'Raw Local');
      await vm.toggleAiDubbing(true);
      expect(cueBodies.last['vttText'], contains('Xin chào'));
      expect(cueBodies.last['vttUrl'], isNull);

      // 3 consecutive TTS clip errors transition to AiDubState.error and restore volume to 0.6.
      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 1200),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(engine.currentSnapshot.volume, closeTo(0.6 * vm.aiDubOriginalDuckRatio, 0.001));
      dubEngine.triggerError();
      await Future<void>.delayed(Duration.zero);

      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 4200),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      dubEngine.triggerError();
      await Future<void>.delayed(Duration.zero);

      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 7200),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      dubEngine.triggerError();
      await Future<void>.delayed(Duration.zero);

      expect(vm.aiDubState, AiDubState.error);
      expect(vm.aiDubError, isNotNull);
      expect(engine.currentSnapshot.volume, closeTo(0.6, 0.001));

      vm.dispose();
    });

    testWidgets('WatchScreen subtitle panel cancels ASR job and dialog reads local subtitle file', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final localSrt = File(p.join(tempDir.path, 'dialog_local.srt'));
      localSrt.writeAsStringSync('1\n00:00:01,000 --> 00:00:03,000\nHello dialog');
      var deleteCalled = false;
      String? uploadedContent;

      final mockClient = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/titles/test-series') {
          return _json({
            'id': 't-1',
            'slug': 'test-series',
            'type': 'series',
            'title': 'Phim Giao Diện',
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
          });
        }
        if (path == '/v1/playback/session' && request.method == 'POST') {
          return _json({
            'sessionId': 'sess-ui',
            'episodeId': 'ep-1',
            'streamType': 'hls',
            'manifestUrl': 'https://cdn.example.com/ui.m3u8',
            'directManifestUrl': 'https://cdn.example.com/ui.m3u8',
            'maxResolution': '1080p',
            'resumePositionSeconds': 0,
            'subtitles': [],
            'expiresAt': '2030-01-01T00:00:00.000Z',
          });
        }
        if (path == '/v1/playback/subtitles/auto-generate' &&
            request.method == 'POST') {
          return _json({
            'jobId': 'job-ui-1',
            'status': 'processing',
            'language': 'und',
            'revision': 0,
            'cueCount': 0,
            'processedSeconds': 0,
            'durationSeconds': 600,
          });
        }
        if (path == '/v1/playback/subtitles/auto-generate/job-ui-1' &&
            request.method == 'DELETE') {
          deleteCalled = true;
          return _json({'ok': true});
        }
        if (path == '/v1/playback/subtitles/vietsub' && request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          uploadedContent = body['content']?.toString();
          return _json({
            'track': {
              'id': 'sub-dialog-1',
              'languageCode': 'vi',
              'label': 'Vietsub ngoài',
              'format': 'vtt',
              'url': '/v1/playback/subtitles/cached/dialog.vtt',
              'isDefault': true,
            },
          });
        }
        if (path.startsWith('/v1/playback/session/') &&
            request.method == 'DELETE') {
          return _json({'ok': true});
        }
        return _json({'message': 'Not found'}, 404);
      });

      final apiClient = ApiClient(
        baseUrl: 'http://10.0.2.2:4000',
        httpClient: mockClient,
      );
      final authSession = _TestAuthSession();
      final engine = _TestPlayerEngine();
      final uiLocalDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: inMemoryDatabasePath,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: WatchScreen(
            slug: 'test-series',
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
            authSession: authSession,
            windowControl: _TestWindowControl(),
            playerEngineFactory: () => engine,
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.byTooltip('Phụ đề'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      await tester.tap(find.text('Tạo Vietsub AI từ âm thanh'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Hủy tạo Vietsub AI'), findsOneWidget);

      await tester.tap(find.text('Hủy tạo Vietsub AI'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(deleteCalled, isTrue);

      await tester.tap(find.text('Nạp / dịch phụ đề'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      await tester.enterText(
        find.widgetWithText(TextField, 'Liên kết tệp phụ đề (.srt / .vtt)'),
        localSrt.path,
      );
      await tester.tap(find.text('Nạp phụ đề'));
      await tester.pump();
      for (var i = 0; i < 6 && uploadedContent == null; i += 1) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(uploadedContent, contains('Hello dialog'));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(() => uiLocalDb.close());
    });
  });
}
