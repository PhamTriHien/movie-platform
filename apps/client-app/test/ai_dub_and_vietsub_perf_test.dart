import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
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
import 'package:movie_client_app/main.dart' show configurePlatformImageCache;
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/ai_dubbing_engine.dart';
import 'package:movie_client_app/player/ai_dubbing_models.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/player/app_player_engine.dart';
import 'package:movie_client_app/ui/features/watch/watch_view_model.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _PerfPlayerEngine implements AppPlayerEngine {
  final _controller = StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  final List<SubtitleTrack> addedExternalSubtitles = [];
  final List<double> subtitleDelays = [];
  final List<double> volumeCalls = [];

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
  Future<void> selectAudioTrack(String trackId) async {}

  @override
  Future<void> selectSubtitle(SubtitleTrack? track) async {}

  @override
  Future<void> addExternalSubtitle(SubtitleTrack track) async {
    addedExternalSubtitles.add(track);
  }

  @override
  Future<void> selectVideoQuality(String qualityId) async {}

  @override
  Future<void> setFitMode(VideoFitMode mode) async {}

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    emitSnapshot(_snapshot.copyWith(playbackSpeed: speed));
  }

  @override
  Future<void> setSubtitleDelay(double delaySeconds) async {
    subtitleDelays.add(delaySeconds);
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
  Future<void> setVolume(double volume) async {
    volumeCalls.add(volume);
    emitSnapshot(_snapshot.copyWith(volume: volume));
  }

  @override
  Stream<PlayerSnapshot> get snapshotStream => _controller.stream;
}

class _PerfAiDubbingEngine implements AiDubbingEngine {
  final List<String> playedUrls = [];
  final List<String> prefetchedUrls = [];
  int cancelPrefetchCalls = 0;
  int stopCalls = 0;
  int releaseCalls = 0;

  VoidCallback? _activeCompleted;
  Completer<void>? _pendingFetchGate;
  bool holdNextFetch = false;
  int droppedByGateCount = 0;

  void releasePendingFetch() {
    final gate = _pendingFetchGate;
    _pendingFetchGate = null;
    if (gate != null && !gate.isCompleted) {
      gate.complete();
    }
  }

  void triggerCompleted() {
    final cb = _activeCompleted;
    _activeCompleted = null;
    cb?.call();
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
    if (holdNextFetch) {
      final gate = Completer<void>();
      _pendingFetchGate = gate;
      await gate.future;
    }
    if (shouldStartPlayback != null && !shouldStartPlayback()) {
      droppedByGateCount += 1;
      onCompleted?.call();
      return;
    }
    playedUrls.add(url);
    _activeCompleted = onCompleted;
    onPlaybackStarted?.call();
  }

  @override
  void prefetchUrl(String url) {
    prefetchedUrls.add(url);
  }

  @override
  void cancelPrefetches() {
    cancelPrefetchCalls += 1;
  }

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
    stopCalls += 1;
  }

  @override
  Future<void> releaseIdleResources() async {
    releaseCalls += 1;
  }

  @override
  Future<void> dispose() async {}
}

class _PerfWindowControl implements WindowControlPort {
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

class _PerfAuthSession extends ChangeNotifier implements AuthSessionPort {
  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => null;

  @override
  AuthSession? get currentSession => null;

  @override
  String? get currentUserId => null;

  @override
  String getDeviceName() => 'PerfTest';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-perf-1';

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

Map<String, dynamic> _titleJson() => {
      'id': 't-perf',
      'slug': 'perf-series',
      'type': 'series',
      'title': 'Phim Hiệu Năng',
      'originalTitle': 'Perf Original',
      'countryName': 'Trung Quốc',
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
    };

Map<String, dynamic> _sessionJson({
  required String episodeId,
  String sourceId = 'src-1',
  List<Map<String, dynamic>> subtitles = const [],
  Map<String, dynamic>? capabilities,
}) =>
    {
      'sessionId': 'sess-$episodeId-$sourceId',
      'episodeId': episodeId,
      'streamType': 'hls',
      'manifestUrl': 'https://cdn.example.com/$episodeId/$sourceId.m3u8',
      'directManifestUrl': 'https://cdn.example.com/$episodeId/$sourceId.m3u8',
      'maxResolution': '1080p',
      'resumePositionSeconds': 0,
      'subtitles': subtitles,
      'capabilities': ?capabilities,
      'expiresAt': '2030-01-01T00:00:00.000Z',
      'activeSourceId': sourceId,
      'sources': [
        {
          'id': 'src-1',
          'label': 'Máy chủ 1',
          'serverName': 'S1',
          'streamType': 'hls',
          'manifestUrl': 'https://cdn.example.com/$episodeId/src-1.m3u8',
          'directManifestUrl': 'https://cdn.example.com/$episodeId/src-1.m3u8',
          'isDefault': true,
        },
        {
          'id': 'src-2',
          'label': 'Máy chủ 2',
          'serverName': 'S2',
          'streamType': 'hls',
          'manifestUrl': 'https://cdn.example.com/$episodeId/src-2.m3u8',
          'directManifestUrl': 'https://cdn.example.com/$episodeId/src-2.m3u8',
          'isDefault': false,
        },
      ],
    };

void main() {
  sqfliteFfiInit();

  group('AI dubbing & Vietsub performance optimizations', () {
    late Directory tempDir;
    late LocalOfflineDb localDb;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('ai_dub_perf_');
      localDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(tempDir.path, 'offline.db'),
      );
    });

    tearDown(() async {
      await localDb.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    WatchViewModel buildVm({
      required MockClient client,
      required _PerfPlayerEngine engine,
      required _PerfAiDubbingEngine dubEngine,
    }) {
      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: client,
      );
      final authSession = _PerfAuthSession();
      return WatchViewModel(
        slug: 'perf-series',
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
        windowControl: _PerfWindowControl(),
        playerEngine: engine,
        aiDubbingEngine: dubEngine,
      );
    }

    test('PlaybackRepository._resolveSessionSubtitles preserves explicit capabilities', () async {
      final client = MockClient((request) async {
        if (request.url.path == '/v1/playback/session' &&
            request.method == 'POST') {
          return _json(
            _sessionJson(
              episodeId: 'ep-1',
              subtitles: [
                {
                  'id': 'sub-rel',
                  'languageCode': 'vi',
                  'label': 'Tiếng Việt',
                  'format': 'vtt',
                  'url': '/v1/playback/subtitles/cached/rel.vtt',
                  'isDefault': true,
                },
              ],
              capabilities: {
                'supportsNativeControls': false,
                'supportsSubtitles': false,
                'supportsAiDubbing': false,
                'supportsDownload': true,
                'supportsWatchParty': false,
                'supportsProgressTracking': false,
              },
            ),
          );
        }
        return _json({'message': 'Not found'}, 404);
      });

      final repo = PlaybackRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: client,
        ),
        authSession: _PerfAuthSession(),
        localDb: localDb,
      );

      final session = await repo.createSession('ep-1', titleSlug: 'perf-series');
      expect(
        session.subtitles.single.url,
        'http://localhost:4000/v1/playback/subtitles/cached/rel.vtt',
      );
      expect(session.capabilities.supportsNativeControls, isFalse);
      expect(session.capabilities.supportsSubtitles, isFalse);
      expect(session.capabilities.supportsAiDubbing, isFalse);
      expect(session.capabilities.supportsDownload, isTrue);
      expect(session.capabilities.supportsWatchParty, isFalse);
      expect(session.capabilities.supportsProgressTracking, isFalse);
    });

    test('ASR polling sends sinceRevision, skips reload on cuesUnchanged, and preserves subtitleDelaySeconds on same track', () async {
      final sinceRevisions = <String?>[];
      var pollCount = 0;

      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/titles/perf-series') {
          return _json(_titleJson());
        }
        if (path == '/v1/playback/session' && request.method == 'POST') {
          return _json(_sessionJson(episodeId: 'ep-1'));
        }
        if (path.startsWith('/v1/playback/subtitles/episode/')) {
          return _json({'subtitles': []});
        }
        if (path == '/v1/playback/subtitles/auto-generate' &&
            request.method == 'POST') {
          return _json({
            'jobId': 'job-rev-1',
            'status': 'ready',
            'language': 'zh',
            'revision': 1,
            'cueCount': 2,
            'processedSeconds': 30,
            'durationSeconds': 1200,
            'coveredRanges': [
              [0, 30],
            ],
            'track': {
              'id': 'sub-asr-rev',
              'languageCode': 'vi',
              'label': 'AI Vietsub',
              'format': 'vtt',
              'url': '/v1/playback/subtitles/cached/rev.vtt?rev=1',
              'isDefault': true,
            },
            'cues': [
              {'index': 0, 'startSeconds': 1.0, 'endSeconds': 3.0, 'text': 'Câu một'},
              {'index': 1, 'startSeconds': 4.0, 'endSeconds': 6.0, 'text': 'Câu hai'},
            ],
          });
        }
        if (path == '/v1/playback/subtitles/auto-generate/job-rev-1' &&
            request.method == 'GET') {
          pollCount += 1;
          sinceRevisions.add(request.url.queryParameters['sinceRevision']);
          if (pollCount == 1) {
            return _json({
              'jobId': 'job-rev-1',
              'status': 'ready',
              'language': 'zh',
              'revision': 1,
              'cueCount': 2,
              'processedSeconds': 60,
              'durationSeconds': 1200,
              'coveredRanges': [
                [0, 60],
              ],
              'cuesUnchanged': true,
            });
          }
          return _json({
            'jobId': 'job-rev-1',
            'status': 'completed',
            'language': 'zh',
            'revision': 2,
            'cueCount': 3,
            'processedSeconds': 1200,
            'durationSeconds': 1200,
            'coveredRanges': [
              [0, 1200],
            ],
            'track': {
              'id': 'sub-asr-rev',
              'languageCode': 'vi',
              'label': 'AI Vietsub',
              'format': 'vtt',
              'url': '/v1/playback/subtitles/cached/rev.vtt?rev=2',
              'isDefault': true,
            },
            'cues': [
              {'index': 0, 'startSeconds': 1.0, 'endSeconds': 3.0, 'text': 'Câu một'},
              {'index': 1, 'startSeconds': 4.0, 'endSeconds': 6.0, 'text': 'Câu hai'},
              {'index': 2, 'startSeconds': 7.0, 'endSeconds': 9.0, 'text': 'Câu ba'},
            ],
          });
        }
        if (path.startsWith('/v1/playback/session/') &&
            request.method == 'DELETE') {
          return _json({'ok': true});
        }
        return _json({'message': 'Not found'}, 404);
      });

      final engine = _PerfPlayerEngine();
      final dubEngine = _PerfAiDubbingEngine();
      final vm = buildVm(client: client, engine: engine, dubEngine: dubEngine);

      await vm.initialize();
      await vm.toggleAiDubbing(true);
      expect(vm.aiDubCueCount, 2);
      expect(engine.addedExternalSubtitles.length, 1);

      await vm.adjustSubtitleDelay(1.5);
      expect(vm.subtitleDelaySeconds, closeTo(1.5, 0.001));

      // Wait for poll 1 (cuesUnchanged: true, revision 1) at ~2500ms.
      await Future<void>.delayed(const Duration(milliseconds: 2800));
      expect(sinceRevisions.first, '1');
      expect(engine.addedExternalSubtitles.length, 1);
      expect(vm.aiDubCueCount, 2);
      expect(vm.subtitleDelaySeconds, closeTo(1.5, 0.001));

      // Wait for poll 2 (revision 2, same track id) at ~2500ms later.
      await Future<void>.delayed(const Duration(milliseconds: 2800));
      expect(pollCount, greaterThanOrEqualTo(2));
      expect(sinceRevisions[1], '1');
      expect(vm.isGeneratingAiSubtitles, isFalse);
      expect(vm.aiDubCueCount, 3);
      expect(engine.addedExternalSubtitles.length, 2);
      expect(vm.subtitleDelaySeconds, closeTo(1.5, 0.001));
      expect(engine.subtitleDelays.last, closeTo(1.5, 0.001));

      vm.dispose();
    });

    test('switchEpisode and switchServer cancel active backend ASR job', () async {
      final deletedJobIds = <String>[];
      var nextJobSeq = 0;

      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/titles/perf-series') {
          return _json(_titleJson());
        }
        if (path == '/v1/playback/session' && request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return _json(
            _sessionJson(
              episodeId: body['episodeId'] as String,
              sourceId: (body['sourceId'] as String?) ?? 'src-1',
            ),
          );
        }
        if (path.startsWith('/v1/playback/subtitles/episode/')) {
          return _json({'subtitles': []});
        }
        if (path == '/v1/playback/subtitles/auto-generate' &&
            request.method == 'POST') {
          nextJobSeq += 1;
          return _json({
            'jobId': 'job-cancel-$nextJobSeq',
            'status': 'processing',
            'language': 'und',
            'revision': 0,
            'cueCount': 0,
            'processedSeconds': 0,
            'durationSeconds': 1200,
          });
        }
        if (path.startsWith('/v1/playback/subtitles/auto-generate/') &&
            request.method == 'DELETE') {
          deletedJobIds.add(path.split('/').last);
          return _json({'ok': true});
        }
        if (path.startsWith('/v1/playback/session/') &&
            request.method == 'DELETE') {
          return _json({'ok': true});
        }
        return _json({'message': 'Not found'}, 404);
      });

      final engine = _PerfPlayerEngine();
      final dubEngine = _PerfAiDubbingEngine();
      final vm = buildVm(client: client, engine: engine, dubEngine: dubEngine);

      await vm.initialize();
      await vm.generateAutoVietsubFromAudio();
      expect(vm.isGeneratingAiSubtitles, isTrue);

      await vm.switchServer('src-2');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(deletedJobIds, contains('job-cancel-1'));

      await vm.generateAutoVietsubFromAudio();
      expect(vm.isGeneratingAiSubtitles, isTrue);

      final ep2 = vm.detail!.allEpisodes[1];
      await vm.switchEpisode(ep2);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(deletedJobIds, contains('job-cancel-2'));

      vm.dispose();
    });

    test('External Vietsub ngoài track sends translateToVi false and caches cues across quick AI Dub toggle', () async {
      final cueBodies = <Map<String, dynamic>>[];

      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/titles/perf-series') {
          return _json(_titleJson());
        }
        if (path == '/v1/playback/session' && request.method == 'POST') {
          return _json(_sessionJson(episodeId: 'ep-1'));
        }
        if (path.startsWith('/v1/playback/subtitles/episode/')) {
          return _json({'subtitles': []});
        }
        if (path == '/v1/playback/ai-dub/cues' && request.method == 'POST') {
          cueBodies.add(jsonDecode(request.body) as Map<String, dynamic>);
          return _json({
            'cues': [
              {'index': 0, 'startSeconds': 1.0, 'endSeconds': 3.0, 'text': 'Xin chào'},
              {'index': 1, 'startSeconds': 4.0, 'endSeconds': 6.0, 'text': 'Tạm biệt'},
            ],
            'totalCues': 2,
          });
        }
        if (path.startsWith('/v1/playback/session/') &&
            request.method == 'DELETE') {
          return _json({'ok': true});
        }
        return _json({'message': 'Not found'}, 404);
      });

      final engine = _PerfPlayerEngine();
      final dubEngine = _PerfAiDubbingEngine();
      final vm = buildVm(client: client, engine: engine, dubEngine: dubEngine);

      await vm.initialize();
      await vm.loadExternalSubtitle(
        pathOrUrl: 'https://cdn.example.com/external-sub.vtt',
        label: 'Vietsub ngoài',
      );
      await vm.toggleAiDubbing(true);

      expect(cueBodies.length, 1);
      expect(cueBodies.single['translateToVi'], isFalse);
      expect(cueBodies.single['progressive'], isTrue);
      expect(vm.aiDubCueCount, 2);

      await vm.toggleAiDubbing(false);
      await vm.toggleAiDubbing(true);
      expect(cueBodies.length, 1);
      expect(vm.aiDubState, AiDubState.active);
      expect(vm.aiDubCueCount, 2);

      vm.dispose();
    });

    test('Rapid setAiDubVoice and setAiDubSpeechRate cancel prefetches and debounce bursts', () async {
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/titles/perf-series') {
          return _json(_titleJson());
        }
        if (path == '/v1/playback/session' && request.method == 'POST') {
          return _json(
            _sessionJson(
              episodeId: 'ep-1',
              subtitles: [
                {
                  'id': 'sub-vi',
                  'languageCode': 'vi',
                  'label': 'Tiếng Việt',
                  'format': 'vtt',
                  'url': 'https://cdn.example.com/sub.vtt',
                  'isDefault': true,
                },
              ],
            ),
          );
        }
        if (path == '/v1/playback/ai-dub/cues' && request.method == 'POST') {
          return _json({
            'cues': [
              for (var i = 0; i < 8; i += 1)
                {
                  'index': i,
                  'startSeconds': (i * 3 + 1).toDouble(),
                  'endSeconds': (i * 3 + 3).toDouble(),
                  'text': 'Câu số $i',
                },
            ],
            'totalCues': 8,
          });
        }
        if (path.startsWith('/v1/playback/session/') &&
            request.method == 'DELETE') {
          return _json({'ok': true});
        }
        return _json({'message': 'Not found'}, 404);
      });

      final engine = _PerfPlayerEngine();
      final dubEngine = _PerfAiDubbingEngine();
      final vm = buildVm(client: client, engine: engine, dubEngine: dubEngine);

      await vm.initialize();
      await vm.toggleAiDubbing(true);

      // Initial prefetch lookahead must be capped at 4 cues.
      expect(dubEngine.prefetchedUrls.length, 4);

      dubEngine.prefetchedUrls.clear();
      final cancelsBefore = dubEngine.cancelPrefetchCalls;

      await vm.setAiDubVoice(AiDubVoiceProfile.male);
      await vm.setAiDubSpeechRate(1.25);
      await vm.setAiDubVoice(AiDubVoiceProfile.maleAction);
      await vm.setAiDubSpeechRate(1.5);

      expect(dubEngine.cancelPrefetchCalls, cancelsBefore + 4);
      expect(dubEngine.prefetchedUrls, isEmpty);

      await Future<void>.delayed(const Duration(milliseconds: 290));
      expect(dubEngine.prefetchedUrls.length, 4);
      for (final url in dubEngine.prefetchedUrls) {
        expect(url, contains('voice=male_action'));
        expect(url, contains('rate=1.65'));
      }

      vm.dispose();
    });

    MockClient buildSingleCueClient(List<Map<String, dynamic>> cues) {
      return MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/titles/perf-series') {
          return _json(_titleJson());
        }
        if (path == '/v1/playback/session' && request.method == 'POST') {
          return _json(
            _sessionJson(
              episodeId: 'ep-1',
              subtitles: [
                {
                  'id': 'sub-vi',
                  'languageCode': 'vi',
                  'label': 'Tiếng Việt',
                  'format': 'vtt',
                  'url': 'https://cdn.example.com/sub.vtt',
                  'isDefault': true,
                },
              ],
            ),
          );
        }
        if (path == '/v1/playback/ai-dub/cues' && request.method == 'POST') {
          return _json({'cues': cues, 'totalCues': cues.length});
        }
        if (path.startsWith('/v1/playback/session/') &&
            request.method == 'DELETE') {
          return _json({'ok': true});
        }
        return _json({'message': 'Not found'}, 404);
      });
    }

    test('Cue starting at 5.0s does not trigger at 4.85s and triggers at 4.97s', () async {
      final client = buildSingleCueClient([
        {
          'index': 0,
          'startSeconds': 5.0,
          'endSeconds': 7.0,
          'text': 'Bắt đầu đúng nhịp',
        },
      ]);
      final engine = _PerfPlayerEngine();
      final dubEngine = _PerfAiDubbingEngine();
      final vm = buildVm(client: client, engine: engine, dubEngine: dubEngine);

      await vm.initialize();
      await vm.toggleAiDubbing(true);

      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 4850),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(dubEngine.playedUrls, isEmpty);
      expect(vm.aiDubActiveCueText, isNull);

      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 4970),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(dubEngine.playedUrls.length, 1);
      expect(vm.aiDubActiveCueText, 'Bắt đầu đúng nhịp');

      vm.dispose();
    });

    test('Cue delayed past endSeconds + 1.25s during TTS fetch is dropped even in a silent gap', () async {
      final client = buildSingleCueClient([
        {
          'index': 0,
          'startSeconds': 5.0,
          'endSeconds': 7.0,
          'text': 'Câu duy nhất trước khoảng lặng',
        },
      ]);
      final engine = _PerfPlayerEngine();
      final dubEngine = _PerfAiDubbingEngine()..holdNextFetch = true;
      final vm = buildVm(client: client, engine: engine, dubEngine: dubEngine);

      await vm.initialize();
      await vm.setVolume(1.0);
      await vm.toggleAiDubbing(true);

      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 5000),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(dubEngine.playedUrls, isEmpty);

      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 8250),
        ),
      );
      dubEngine.releasePendingFetch();
      await Future<void>.delayed(Duration.zero);

      expect(dubEngine.droppedByGateCount, 1);
      expect(dubEngine.playedUrls, isEmpty);
      expect(vm.aiDubActiveCueText, isNull);
      expect(engine.currentSnapshot.volume, closeTo(1.0, 0.001));

      vm.dispose();
    });

    test('Pausing during TTS fetch does not permanently drop the cue when playback resumes', () async {
      final client = buildSingleCueClient([
        {
          'index': 0,
          'startSeconds': 5.0,
          'endSeconds': 7.0,
          'text': 'Tạm dừng khi đang tải',
        },
      ]);
      final engine = _PerfPlayerEngine();
      final dubEngine = _PerfAiDubbingEngine()..holdNextFetch = true;
      final vm = buildVm(client: client, engine: engine, dubEngine: dubEngine);

      await vm.initialize();
      await vm.toggleAiDubbing(true);

      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 5000),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          status: PlayerStatus.paused,
          position: const Duration(milliseconds: 5100),
        ),
      );
      dubEngine.releasePendingFetch();
      await Future<void>.delayed(Duration.zero);

      expect(dubEngine.droppedByGateCount, 1);
      expect(dubEngine.playedUrls, isEmpty);

      dubEngine.holdNextFetch = false;
      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 5200),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(dubEngine.playedUrls.length, 1);
      expect(vm.aiDubActiveCueText, 'Tạm dừng khi đang tải');

      vm.dispose();
    });

    test('Adjusting subtitleDelaySeconds backward resets spoken cursor when idle', () async {
      final client = buildSingleCueClient([
        {
          'index': 0,
          'startSeconds': 5.0,
          'endSeconds': 7.0,
          'text': 'Câu lặp sau chỉnh độ trễ',
        },
      ]);
      final engine = _PerfPlayerEngine();
      final dubEngine = _PerfAiDubbingEngine();
      final vm = buildVm(client: client, engine: engine, dubEngine: dubEngine);

      await vm.initialize();
      await vm.toggleAiDubbing(true);

      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 5000),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(dubEngine.playedUrls.length, 1);

      dubEngine.triggerCompleted();
      await Future<void>.delayed(Duration.zero);

      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 5500),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(dubEngine.playedUrls.length, 1);

      await vm.adjustSubtitleDelay(-1.0);
      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 5500),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(dubEngine.playedUrls.length, 2);

      dubEngine.triggerCompleted();
      await Future<void>.delayed(Duration.zero);
      await vm.resetSubtitleDelay();
      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(milliseconds: 5500),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(dubEngine.playedUrls.length, 3);

      vm.dispose();
    });

    test(
      'toggleAiDubbing(false) calls stop and releaseIdleResources and allows re-enable',
      () async {
        final client = buildSingleCueClient([
          {
            'index': 0,
            'startSeconds': 5.0,
            'endSeconds': 7.0,
            'text': 'Xin chào thế giới',
          },
        ]);
        final engine = _PerfPlayerEngine();
        final dubEngine = _PerfAiDubbingEngine();
        final vm = buildVm(client: client, engine: engine, dubEngine: dubEngine);

        await vm.initialize();
        await vm.toggleAiDubbing(true);

        engine.emitSnapshot(
          engine.currentSnapshot.copyWith(
            status: PlayerStatus.playing,
            position: const Duration(milliseconds: 5000),
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(dubEngine.playedUrls.length, 1);

        final stopCallsBefore = dubEngine.stopCalls;
        final releaseCallsBefore = dubEngine.releaseCalls;
        await vm.toggleAiDubbing(false);
        expect(vm.isAiDubbingEnabled, isFalse);
        expect(dubEngine.stopCalls, stopCallsBefore + 1);
        expect(dubEngine.releaseCalls, releaseCallsBefore + 1);

        await vm.toggleAiDubbing(true);
        expect(vm.isAiDubbingEnabled, isTrue);
        engine.emitSnapshot(
          engine.currentSnapshot.copyWith(
            status: PlayerStatus.playing,
            position: const Duration(milliseconds: 5100),
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(dubEngine.playedUrls.length, 2);

        vm.dispose();
      },
    );

    test(
      'New ASR jobId with lower revision after prior revision 13 applies track, activates dub, and speaks immediately',
      () async {
        var generateCalls = 0;
        final client = MockClient((request) async {
          final path = request.url.path;
          if (path == '/v1/catalog/titles/perf-series') {
            return _json(_titleJson());
          }
          if (path == '/v1/playback/session' && request.method == 'POST') {
            return _json(_sessionJson(episodeId: 'ep-1'));
          }
          if (path.startsWith('/v1/playback/subtitles/episode/')) {
            return _json({'subtitles': []});
          }
          if (path == '/v1/playback/subtitles/auto-generate' &&
              request.method == 'POST') {
            generateCalls += 1;
            if (generateCalls == 1) {
              return _json({
                'jobId': 'job-prior-13',
                'status': 'ready',
                'language': 'zh',
                'revision': 13,
                'cueCount': 1,
                'processedSeconds': 615,
                'durationSeconds': 1200,
                'coveredRanges': [
                  [600, 615],
                ],
                'track': {
                  'id': 'sub-asr-prior',
                  'languageCode': 'vi',
                  'label': 'AI Vietsub',
                  'format': 'vtt',
                  'url': '/v1/playback/subtitles/cached/prior.vtt?rev=13',
                  'isDefault': true,
                },
                'cues': [
                  {
                    'index': 0,
                    'startSeconds': 600.0,
                    'endSeconds': 602.0,
                    'text': 'Câu cũ ở phút thứ 10',
                  },
                ],
              });
            }
            return _json({
              'jobId': 'job-rehydrated-1',
              'status': 'completed',
              'language': 'zh',
              'revision': 1,
              'cueCount': 2,
              'processedSeconds': 1200,
              'durationSeconds': 1200,
              'coveredRanges': [
                [0, 1200],
              ],
              'track': {
                'id': 'sub-asr-rehydrated',
                'languageCode': 'vi',
                'label': 'AI Vietsub',
                'format': 'vtt',
                'url': '/v1/playback/subtitles/cached/rehydrated.vtt?rev=1',
                'isDefault': true,
              },
              'cues': [
                {
                  'index': 0,
                  'startSeconds': 5.0,
                  'endSeconds': 7.0,
                  'text': 'Câu tái nạp một',
                },
                {
                  'index': 1,
                  'startSeconds': 8.0,
                  'endSeconds': 10.0,
                  'text': 'Câu tái nạp hai',
                },
              ],
            });
          }
          if (path.startsWith('/v1/playback/session/') &&
              request.method == 'DELETE') {
            return _json({'ok': true});
          }
          return _json({'message': 'Not found'}, 404);
        });

        final engine = _PerfPlayerEngine();
        final dubEngine = _PerfAiDubbingEngine();
        final vm = buildVm(client: client, engine: engine, dubEngine: dubEngine);

        await vm.initialize();
        engine.emitSnapshot(
          engine.currentSnapshot.copyWith(
            status: PlayerStatus.playing,
            position: const Duration(seconds: 5),
          ),
        );

        await vm.generateAutoVietsubFromAudio(
          autoEnableDub: false,
          forceStartSeconds: 600,
        );
        expect(vm.selectedSubtitle?.id, 'sub-asr-prior');
        expect(vm.aiDubCueCount, 0);

        await vm.toggleAiDubbing(true);
        await Future<void>.delayed(Duration.zero);

        expect(generateCalls, 2);
        expect(vm.selectedSubtitle?.id, 'sub-asr-rehydrated');
        expect(vm.aiDubCueCount, 2);
        expect(vm.aiDubState, AiDubState.active);
        expect(vm.aiDubError, isNull);
        expect(vm.aiDubActiveCueText, 'Câu tái nạp một');
        expect(dubEngine.playedUrls.length, 1);

        vm.dispose();
      },
    );

    test(
      'toggleAiDubbing(true) with no selectedSubtitle activates when auto-generate completes with cues',
      () async {
        final client = MockClient((request) async {
          final path = request.url.path;
          if (path == '/v1/catalog/titles/perf-series') {
            return _json(_titleJson());
          }
          if (path == '/v1/playback/session' && request.method == 'POST') {
            return _json(_sessionJson(episodeId: 'ep-1'));
          }
          if (path.startsWith('/v1/playback/subtitles/episode/')) {
            return _json({'subtitles': []});
          }
          if (path == '/v1/playback/subtitles/auto-generate' &&
              request.method == 'POST') {
            return _json({
              'jobId': 'job-completed-direct',
              'status': 'completed',
              'language': 'zh',
              'revision': 1,
              'cueCount': 2,
              'processedSeconds': 1200,
              'durationSeconds': 1200,
              'coveredRanges': [
                [0, 1200],
              ],
              'track': {
                'id': 'sub-asr-completed',
                'languageCode': 'vi',
                'label': 'AI Vietsub',
                'format': 'vtt',
                'url': '/v1/playback/subtitles/cached/completed.vtt?rev=1',
                'isDefault': true,
              },
              'cues': [
                {
                  'index': 0,
                  'startSeconds': 1.0,
                  'endSeconds': 3.0,
                  'text': 'Lời thoại đầu tiên',
                },
                {
                  'index': 1,
                  'startSeconds': 4.0,
                  'endSeconds': 6.0,
                  'text': 'Lời thoại thứ hai',
                },
              ],
            });
          }
          if (path.startsWith('/v1/playback/session/') &&
              request.method == 'DELETE') {
            return _json({'ok': true});
          }
          return _json({'message': 'Not found'}, 404);
        });

        final engine = _PerfPlayerEngine();
        final dubEngine = _PerfAiDubbingEngine();
        final vm = buildVm(client: client, engine: engine, dubEngine: dubEngine);

        await vm.initialize();
        expect(vm.selectedSubtitle, isNull);

        await vm.toggleAiDubbing(true);

        expect(vm.aiDubState, AiDubState.active);
        expect(vm.aiDubError, isNull);
        expect(vm.aiDubCueCount, greaterThan(0));
        expect(vm.aiDubCueCount, 2);

        vm.dispose();
      },
    );

    test(
      'computeCueMaxDuration caps tight gaps and grants breathing room into silence',
      () async {
        for (final scenario in const [
          (nextStart: 3.2, expectedMaxDuration: 'maxDuration=2.05'),
          (nextStart: 5.5, expectedMaxDuration: 'maxDuration=2.45'),
        ]) {
          final client = MockClient((request) async {
            final path = request.url.path;
            if (path == '/v1/catalog/titles/perf-series') {
              return _json(_titleJson());
            }
            if (path == '/v1/playback/session' && request.method == 'POST') {
              return _json(_sessionJson(episodeId: 'ep-1'));
            }
            if (path.startsWith('/v1/playback/subtitles/episode/')) {
              return _json({'subtitles': []});
            }
            if (path == '/v1/playback/subtitles/auto-generate' &&
                request.method == 'POST') {
              return _json({
                'jobId': 'job-gap-${scenario.nextStart}',
                'status': 'completed',
                'language': 'zh',
                'revision': 1,
                'cueCount': 2,
                'processedSeconds': 1200,
                'durationSeconds': 1200,
                'coveredRanges': [
                  [0, 1200],
                ],
                'track': {
                  'id': 'sub-asr-gap-${scenario.nextStart}',
                  'languageCode': 'vi',
                  'label': 'AI Vietsub',
                  'format': 'vtt',
                  'url': '/v1/playback/subtitles/cached/gap.vtt?rev=1',
                  'isDefault': true,
                },
                'cues': [
                  {
                    'index': 0,
                    'startSeconds': 1.0,
                    'endSeconds': 3.0,
                    'text': 'Lời thoại thứ nhất',
                  },
                  {
                    'index': 1,
                    'startSeconds': scenario.nextStart,
                    'endSeconds': scenario.nextStart + 2.0,
                    'text': 'Lời thoại thứ hai',
                  },
                ],
              });
            }
            if (path.startsWith('/v1/playback/session/') &&
                request.method == 'DELETE') {
              return _json({'ok': true});
            }
            return _json({'message': 'Not found'}, 404);
          });

          final engine = _PerfPlayerEngine();
          final dubEngine = _PerfAiDubbingEngine();
          final vm = buildVm(
            client: client,
            engine: engine,
            dubEngine: dubEngine,
          );

          await vm.initialize();
          engine.emitSnapshot(
            engine.currentSnapshot.copyWith(
              status: PlayerStatus.playing,
              position: const Duration(milliseconds: 1500),
            ),
          );

          await vm.toggleAiDubbing(true);
          await Future<void>.delayed(Duration.zero);

          expect(dubEngine.playedUrls.length, 1);
          expect(
            dubEngine.playedUrls.single,
            contains(scenario.expectedMaxDuration),
          );
          expect(
            dubEngine.prefetchedUrls.first,
            contains(scenario.expectedMaxDuration),
          );

          vm.dispose();
        }
      },
    );
  });

  group('Image cache memory caps and pressure handling', () {
    test('configurePlatformImageCache applies platform-specific cache caps', () {
      final androidCache = ImageCache();
      configurePlatformImageCache(
        isAndroid: true,
        isAndroidTv: false,
        cache: androidCache,
      );
      expect(androidCache.maximumSize, 100);
      expect(androidCache.maximumSizeBytes, 48 << 20);

      final tvCache = ImageCache();
      configurePlatformImageCache(
        isAndroid: false,
        isAndroidTv: true,
        cache: tvCache,
      );
      expect(tvCache.maximumSize, 100);
      expect(tvCache.maximumSizeBytes, 48 << 20);

      final desktopCache = ImageCache();
      configurePlatformImageCache(
        isAndroid: false,
        isAndroidTv: false,
        cache: desktopCache,
      );
      expect(desktopCache.maximumSize, 160);
      expect(desktopCache.maximumSizeBytes, 80 << 20);
    });

    testWidgets(
      'handleMemoryPressure clears PaintingBinding imageCache',
      (tester) async {
        final cache = PaintingBinding.instance.imageCache;
        final pngBytes = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
        );
        final provider = MemoryImage(pngBytes);
        late final ImageStream stream;
        late final ImageStreamListener listener;
        await tester.runAsync(() async {
          final completer = Completer<void>();
          stream = provider.resolve(ImageConfiguration.empty);
          listener = ImageStreamListener(
            (_, _) {
              if (!completer.isCompleted) completer.complete();
            },
            onError: (error, stackTrace) {
              if (!completer.isCompleted) {
                completer.completeError(error, stackTrace);
              }
            },
          );
          stream.addListener(listener);
          await completer.future.timeout(const Duration(seconds: 5));
        });
        expect(cache.currentSize, greaterThan(0));

        tester.binding.handleMemoryPressure();
        expect(cache.currentSize, 0);
        expect(cache.currentSizeBytes, 0);

        stream.removeListener(listener);
      },
    );
  });
}
