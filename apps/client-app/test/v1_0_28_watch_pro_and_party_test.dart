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
import 'package:movie_client_app/data/repositories/profile_repository.dart';
import 'package:movie_client_app/data/repositories/settings_repository.dart';
import 'package:movie_client_app/data/repositories/watch_party_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/data/services/secure_key_value_store.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/commercial_models.dart';
import 'package:movie_client_app/domain/models/playback_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/domain/ports/window_control_port.dart';
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/player/app_player_engine.dart';
import 'package:movie_client_app/ui/features/watch/watch_screen.dart';
import 'package:movie_client_app/ui/features/watch/watch_view_model.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _InMemorySecureStore implements SecureKeyValueStore {
  final Map<String, String> _store = {};

  @override
  Future<void> delete({required String key}) async => _store.remove(key);

  @override
  Future<String?> read({required String key}) async => _store[key];

  @override
  Future<void> write({required String key, required String? value}) async {
    if (value == null) {
      _store.remove(key);
    } else {
      _store[key] = value;
    }
  }
}

class _TestAuthSession extends ChangeNotifier implements AuthSessionPort {
  _TestAuthSession({
    this.apiBaseUrl = 'http://127.0.0.1:4000',
  });

  @override
  final String apiBaseUrl;

  @override
  AuthSession? get currentSession => null;

  @override
  bool get isSignedIn => true;

  @override
  bool get pendingPasswordRecovery => false;

  @override
  String? get currentUserId => 'user-pro-1';

  @override
  String? get currentEmail => 'viewer@example.com';

  @override
  Future<void> initialize() async {}

  @override
  Future<void> reloadFromStorage() async {}

  @override
  void clearPendingPasswordRecovery() {}

  @override
  Future<AuthSession> signInWithPassword({
    required String email,
    required String password,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<AuthSession?> signUp({
    required String email,
    required String password,
    String? displayName,
  }) async =>
      null;

  @override
  Future<void> resendConfirmationEmail(String email) async {}

  @override
  Future<void> signOut() async {}

  @override
  Future<void> deleteAccount() async {}

  @override
  Future<void> sendPasswordResetEmail(String email) async {}

  @override
  Future<void> updatePassword(String newPassword) async {}

  @override
  Future<Set<String>> fetchEnabledOAuthProviders({
    bool forceRefresh = false,
  }) async =>
      const {};

  @override
  Future<Uri> startOAuthSignIn(String provider, {String? redirectTo}) async =>
      Uri.parse(apiBaseUrl);

  @override
  Future<AuthSession> completeOAuthCallback(Uri callbackUri) async {
    throw UnimplementedError();
  }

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
  Future<String?> getValidAccessToken() async => 'test-bearer-token';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-pro-test';

  @override
  String getPlatformName() => 'windows';

  @override
  String getDeviceName() => 'Test PC';

  @override
  Future<void> updateApiBaseUrl(String baseUrl) async {}
}

class _FakeWindowControl implements WindowControlPort {
  final List<bool> fullscreenCalls = [];
  int pipCalls = 0;

  @override
  final ValueNotifier<bool> isInPictureInPicture = ValueNotifier<bool>(false);

  @override
  Stream<String> get mediaCommands => const Stream<String>.empty();

  @override
  Future<bool> enterPictureInPicture({
    double? aspectWidth,
    double? aspectHeight,
    Rect? sourceRect,
    String? title,
    String? subtitle,
  }) async {
    pipCalls += 1;
    return true;
  }

  @override
  Future<bool> exitPictureInPicture() async => false;

  @override
  Future<void> setAlwaysOnTop(bool enabled) async {}

  @override
  Future<void> setFullscreen(bool enabled) async {
    fullscreenCalls.add(enabled);
  }

  @override
  Future<void> setKeepScreenOn(bool enabled) async {}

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
      true;

  @override
  Future<void> setScreenBrightness(double brightness) async {}

  @override
  Future<bool> startWindowDrag() async => false;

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
      true;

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
}

class _ProFakePlayerEngine implements AppPlayerEngine {
  final _controller = StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  bool disposed = false;

  final List<Duration> seekTargets = [];
  final List<double> subtitleDelays = [];
  final List<String> aspectPresets = [];
  final List<bool> frameSteps = [];
  int pauseCount = 0;
  int playCount = 0;
  int statsQueryCount = 0;
  PlaybackStats mockStats = const PlaybackStats(
    width: 1920,
    height: 1080,
    videoCodec: 'h264',
    audioCodec: 'aac',
    bitrateBps: 4200000,
    bufferedAheadMs: 18500,
    droppedFrames: 2,
    fps: 23.976,
  );

  void emitSnapshot(PlayerSnapshot next) {
    _snapshot = next;
    if (!disposed && !_controller.isClosed) {
      _controller.add(next);
    }
  }

  @override
  PlayerSnapshot get currentSnapshot => _snapshot;

  @override
  Stream<PlayerSnapshot> get snapshotStream => _controller.stream;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> load(PlayerMediaSource source) async {
    emitSnapshot(
      _snapshot.copyWith(
        status: PlayerStatus.playing,
        position: source.initialPosition,
        duration: const Duration(minutes: 24),
        clearError: true,
      ),
    );
  }

  @override
  Future<void> play() async {
    playCount += 1;
    emitSnapshot(_snapshot.copyWith(status: PlayerStatus.playing));
  }

  @override
  Future<void> pause() async {
    pauseCount += 1;
    emitSnapshot(_snapshot.copyWith(status: PlayerStatus.paused));
  }

  @override
  Future<void> seekTo(Duration position) async {
    seekTargets.add(position);
    emitSnapshot(_snapshot.copyWith(position: position));
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    emitSnapshot(_snapshot.copyWith(playbackSpeed: speed));
  }

  @override
  Future<void> setVolume(double volume) async {
    emitSnapshot(_snapshot.copyWith(volume: volume));
  }

  @override
  Future<void> setAudioEnhancement(String mode) async {}

  @override
  Future<void> selectSubtitle(SubtitleTrack? track) async {}

  @override
  Future<void> addExternalSubtitle(SubtitleTrack track) async {}

  @override
  Future<void> setSubtitleStyle(SubtitleStyleConfig style) async {}

  @override
  Future<void> setSubtitleDelay(double delaySeconds) async {
    subtitleDelays.add(delaySeconds);
  }

  @override
  Future<void> selectVideoQuality(String qualityId) async {
    emitSnapshot(_snapshot.copyWith(selectedQualityId: qualityId));
  }

  @override
  Future<void> selectAudioTrack(String trackId) async {
    emitSnapshot(_snapshot.copyWith(selectedAudioTrackId: trackId));
  }

  @override
  Future<void> setFitMode(VideoFitMode mode) async {}

  @override
  Future<void> setAspectRatioPreset(String preset) async {
    aspectPresets.add(preset);
  }

  @override
  Future<PlaybackStats?> getPlaybackStats() async {
    statsQueryCount += 1;
    return mockStats;
  }

  @override
  Future<void> stepFrame({required bool forward}) async {
    frameSteps.add(forward);
    final next = _snapshot.position + Duration(milliseconds: forward ? 42 : -42);
    emitSnapshot(
      _snapshot.copyWith(
        status: PlayerStatus.paused,
        position: next < Duration.zero ? Duration.zero : next,
      ),
    );
  }

  @override
  Future<void> setPrimary(bool isPrimary) async {}

  @override
  Future<void> setVideoTrackDisabled(bool disabled) async {}

  @override
  Future<void> setEqualizerBands(List<double> gainsDb) async {}

  @override
  Future<Uint8List?> captureFrame() async => null;

  @override
  Widget buildVideoView({
    Key? key,
    BoxFit fit = BoxFit.contain,
    SubtitleStyleConfig? subtitleStyle,
  }) {
    return ColoredBox(key: key, color: Colors.black);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await _controller.close();
  }
}

http.Response _jsonResp(Object data, [int statusCode = 200]) {
  return http.Response(
    jsonEncode(data),
    statusCode,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

const String _viVttSample = '''WEBVTT

00:00:02.000 --> 00:00:05.000
Xin chào thế giới!

00:00:10.000 --> 00:00:14.000
Chúng ta sẽ đi tới kinh thành.
''';

const String _enVttSample = '''WEBVTT

00:00:02.000 --> 00:00:05.000
Hello world!

00:00:10.000 --> 00:00:14.000
We are heading to the capital.
''';

Map<String, dynamic> _sampleTitleDetailJson({
  String slug = 'test-series',
  String title = 'Phim Bộ Pro',
  String? ageRating = 'PG',
  List<Map<String, dynamic>>? genres,
}) {
  return {
    'id': 'title-$slug',
    'slug': slug,
    'type': 'series',
    'title': title,
    'ageRating': ageRating,
    'genres': genres ??
        [
          {'id': 'g-1', 'slug': 'hoat-hinh', 'name': 'Hoạt hình'},
        ],
    'seasons': [
      {
        'id': 'season-1',
        'seasonNumber': 1,
        'episodes': [
          {
            'id': 'ep-1',
            'slug': 'tap-1',
            'episodeNumber': 1,
            'title': 'Tập 1',
            'durationSeconds': 1440,
            'isFreePreview': true,
            'drmProtected': false,
          },
          {
            'id': 'ep-2',
            'slug': 'tap-2',
            'episodeNumber': 2,
            'title': 'Tập 2',
            'durationSeconds': 1440,
            'isFreePreview': true,
            'drmProtected': false,
          },
        ],
      },
    ],
    'episodes': const [],
  };
}

Map<String, dynamic> _sampleSessionJson(String episodeId, String baseUrl) {
  return {
    'sessionId': 'sess-$episodeId',
    'episodeId': episodeId,
    'streamType': 'hls',
    'manifestUrl': '$baseUrl/stream/$episodeId.m3u8',
    'directManifestUrl': '$baseUrl/stream/$episodeId.m3u8',
    'maxResolution': '1080p',
    'resumePositionSeconds': 0,
    'expiresAt':
        DateTime.now().toUtc().add(const Duration(hours: 1)).toIso8601String(),
    'subtitles': [
      {
        'id': 'sub-vi',
        'languageCode': 'vi',
        'label': 'Tiếng Việt',
        'format': 'vtt',
        'url': '$baseUrl/v1/playback/subtitles/cached/vi-$episodeId.vtt',
        'isDefault': true,
      },
      {
        'id': 'sub-en',
        'languageCode': 'en',
        'label': 'English',
        'format': 'vtt',
        'url': '$baseUrl/v1/playback/subtitles/vtt?token=en-tok-$episodeId',
        'isDefault': false,
      },
    ],
    'sources': [
      {
        'id': 'src-1',
        'label': 'Máy chủ 1 · Vietsub',
        'serverName': 'Vietsub',
        'streamType': 'hls',
        'manifestUrl': '$baseUrl/stream/$episodeId.m3u8',
        'directManifestUrl': '$baseUrl/stream/$episodeId.m3u8',
        'isDefault': true,
      },
    ],
  };
}

void main() {
  sqfliteFfiInit();

  Future<
      ({
        Directory tempDir,
        LocalOfflineDb localDb,
        SettingsRepository settingsRepo,
        ProfileRepository profileRepo,
      })> createLocalStorage(String prefix) async {
    final tempDir = await Directory.systemTemp.createTemp(prefix);
    final localDb = LocalOfflineDb(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: p.join(tempDir.path, 'watch_pro.db'),
    );
    final secureStore = _InMemorySecureStore();
    final settingsRepo = SettingsRepository(localDb: localDb);
    await settingsRepo.load();
    final profileRepo = ProfileRepository(
      localDb: localDb,
      secureStore: secureStore,
    );
    await profileRepo.load();
    return (
      tempDir: tempDir,
      localDb: localDb,
      settingsRepo: settingsRepo,
      profileRepo: profileRepo,
    );
  }

  test(
    'Dual subtitles sync with delay, transcript search jumps to cue, and per-episode delay never bleeds across episodes',
    () async {
      final storage = await createLocalStorage('watch_dual_sub_');
      addTearDown(() async {
        await storage.localDb.close();
        if (await storage.tempDir.exists()) {
          await storage.tempDir.delete(recursive: true);
        }
      });

      const baseUrl = 'http://127.0.0.1:4000';
      final mockHttp = MockClient((request) async {
        if (request.url.path == '/v1/catalog/titles/test-series') {
          return _jsonResp(_sampleTitleDetailJson());
        }
        if (request.url.path == '/v1/playback/session') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return _jsonResp(
            _sampleSessionJson(body['episodeId'] as String, baseUrl),
          );
        }
        if (request.url.path.contains('/subtitles/cached/vi-')) {
          return http.Response(
            _viVttSample,
            200,
            headers: const {'content-type': 'text/vtt; charset=utf-8'},
          );
        }
        if (request.url.path == '/v1/playback/subtitles/vtt') {
          return http.Response(
            _enVttSample,
            200,
            headers: const {'content-type': 'text/vtt; charset=utf-8'},
          );
        }
        return _jsonResp({});
      });

      final apiClient = ApiClient(baseUrl: baseUrl, httpClient: mockHttp);
      final auth = _TestAuthSession(apiBaseUrl: baseUrl);
      final engine = _ProFakePlayerEngine();
      final playbackRepo = PlaybackRepository(
        apiClient: apiClient,
        authSession: auth,
        localDb: storage.localDb,
        httpClient: mockHttp,
      );
      final vm = WatchViewModel(
        slug: 'test-series',
        catalogRepository: CatalogRepository(
          apiClient: apiClient,
          localDb: storage.localDb,
          authSession: auth,
        ),
        playbackRepository: playbackRepo,
        offlineRepository: OfflineRepository(
          apiClient: apiClient,
          authSession: auth,
          localDb: storage.localDb,
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        ),
        authSession: auth,
        windowControl: _FakeWindowControl(),
        playerEngine: engine,
        settingsRepository: storage.settingsRepo,
        profileRepository: storage.profileRepo,
      );
      addTearDown(vm.dispose);

      await vm.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Primary subtitle cues loaded and searchable (diacritic-insensitive)
      expect(vm.primarySubtitleCues.length, 2);
      final hits = vm.searchPrimarySubtitleCues('kinh thanh');
      expect(hits.length, 1);
      expect(hits.first.startSeconds, 10.0);
      await vm.jumpToSubtitleCue(hits.first);
      expect(engine.seekTargets.last, const Duration(seconds: 10));

      // Subtitle export URIs support both cacheId and signed token
      final viTrack = vm.allSubtitles.firstWhere((s) => s.id == 'sub-vi');
      final enTrack = vm.allSubtitles.firstWhere((s) => s.id == 'sub-en');
      final srtUri = vm.buildSubtitleExportUri(viTrack, format: 'srt');
      final vttUri = vm.buildSubtitleExportUri(enTrack, format: 'vtt');
      expect(srtUri?.path, '/v1/playback/subtitles/export');
      expect(srtUri?.queryParameters['cacheId'], 'vi-ep-1');
      expect(srtUri?.queryParameters['format'], 'srt');
      expect(vttUri?.queryParameters['token'], 'en-tok-ep-1');
      expect(vttUri?.queryParameters['format'], 'vtt');

      // Dual subtitles select secondary track & sync with position and delay
      await vm.selectSecondarySubtitle(enTrack);
      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(position: const Duration(seconds: 3)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(vm.secondarySubtitleTextNotifier.value, 'Hello world!');

      // Nudge delay +0.1s +0.1s +0.5s = +0.7s on ep-1
      await vm.adjustSubtitleDelay(0.1);
      await vm.adjustSubtitleDelay(0.1);
      await vm.adjustSubtitleDelay(0.5);
      expect(vm.subtitleDelaySeconds, closeTo(0.7, 0.001));
      // At 2.3s with +0.7s delay -> effective 1.6s -> before cue start (2.0s)
      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          position: const Duration(milliseconds: 2300),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(vm.secondarySubtitleTextNotifier.value, isNull);
      // At 3.0s with +0.7s delay -> effective 2.3s -> inside [2.0, 5.0]
      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          position: const Duration(milliseconds: 3000),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(vm.secondarySubtitleTextNotifier.value, 'Hello world!');

      // Wait for debounced settings save
      await Future<void>.delayed(const Duration(milliseconds: 420));
      expect(
        storage.settingsRepo.current.episodeSubtitleDelayMs['ep-1'],
        700,
      );

      // Switch to ep-2: delay MUST be 0.0 (no bleed from ep-1!)
      final ep2 = vm.detail!.allEpisodes[1];
      await vm.switchEpisode(ep2);
      expect(vm.subtitleDelaySeconds, 0.0);
      expect(vm.secondarySubtitle, isNull);
      expect(vm.secondarySubtitleTextNotifier.value, isNull);

      // Adjust ep-2 delay to -0.1s
      await vm.adjustSubtitleDelay(-0.1);
      expect(vm.subtitleDelaySeconds, closeTo(-0.1, 0.001));
      await Future<void>.delayed(const Duration(milliseconds: 420));
      expect(
        storage.settingsRepo.current.episodeSubtitleDelayMs['ep-2'],
        -100,
      );
      expect(
        storage.settingsRepo.current.episodeSubtitleDelayMs['ep-1'],
        700,
      );

      // Switch back to ep-1: restores +0.7s delay
      final ep1 = vm.detail!.allEpisodes[0];
      await vm.switchEpisode(ep1);
      expect(vm.subtitleDelaySeconds, closeTo(0.7, 0.001));
      expect(engine.subtitleDelays.last, closeTo(0.7, 0.001));
    },
  );

  test(
    'A-B loop seeks back, aspect ratio / frame step / stats overlay work, and skip markers + story bible persist live',
    () async {
      final storage = await createLocalStorage('watch_cinema_pro_');
      addTearDown(() async {
        await storage.localDb.close();
        if (await storage.tempDir.exists()) {
          await storage.tempDir.delete(recursive: true);
        }
      });

      const baseUrl = 'http://127.0.0.1:4000';
      Map<String, dynamic>? lastSkipMarkerPayload;
      List<Map<String, dynamic>> storedGlossary = [
        {'source': 'Naruto', 'target': 'Naruto', 'note': 'Nhân vật chính'},
      ];

      final mockHttp = MockClient((request) async {
        if (request.url.path == '/v1/catalog/titles/test-series') {
          return _jsonResp(_sampleTitleDetailJson());
        }
        if (request.url.path == '/v1/playback/session') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return _jsonResp(
            _sampleSessionJson(body['episodeId'] as String, baseUrl),
          );
        }
        if (request.url.path == '/v1/playback/skip-markers' &&
            request.method == 'POST') {
          lastSkipMarkerPayload =
              jsonDecode(request.body) as Map<String, dynamic>;
          return _jsonResp({
            'titleSlug': lastSkipMarkerPayload!['titleSlug'],
            'episodeNumber': lastSkipMarkerPayload!['episodeNumber'],
            'skipMarkers': {
              'introStartSeconds': lastSkipMarkerPayload!['introStartSeconds'],
              'introEndSeconds': lastSkipMarkerPayload!['introEndSeconds'],
              'outroStartSeconds': lastSkipMarkerPayload!['outroStartSeconds'],
              'source': 'community',
            },
          });
        }
        if (request.url.path == '/v1/playback/story-bible/test-series' &&
            request.method == 'GET') {
          return _jsonResp({
            'titleSlug': 'test-series',
            'entries': storedGlossary,
            'updatedAt': DateTime.now().toUtc().toIso8601String(),
          });
        }
        if (request.url.path == '/v1/playback/story-bible/test-series' &&
            request.method == 'PUT') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          storedGlossary = (body['entries'] as List<dynamic>)
              .map((e) => Map<String, dynamic>.from(e as Map))
              .toList();
          return _jsonResp({
            'titleSlug': 'test-series',
            'entries': storedGlossary,
            'updatedAt': DateTime.now().toUtc().toIso8601String(),
          });
        }
        return _jsonResp({});
      });

      final apiClient = ApiClient(baseUrl: baseUrl, httpClient: mockHttp);
      final auth = _TestAuthSession(apiBaseUrl: baseUrl);
      final engine = _ProFakePlayerEngine();
      final vm = WatchViewModel(
        slug: 'test-series',
        catalogRepository: CatalogRepository(
          apiClient: apiClient,
          localDb: storage.localDb,
          authSession: auth,
        ),
        playbackRepository: PlaybackRepository(
          apiClient: apiClient,
          authSession: auth,
          localDb: storage.localDb,
          httpClient: mockHttp,
        ),
        offlineRepository: OfflineRepository(
          apiClient: apiClient,
          authSession: auth,
          localDb: storage.localDb,
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        ),
        authSession: auth,
        windowControl: _FakeWindowControl(),
        playerEngine: engine,
        settingsRepository: storage.settingsRepo,
        profileRepository: storage.profileRepo,
      );
      addTearDown(vm.dispose);

      await vm.initialize();

      // A-B loop
      vm.setAbLoopPointA(const Duration(seconds: 10));
      vm.setAbLoopPointB(const Duration(seconds: 25));
      expect(vm.isAbLoopActive, isTrue);

      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(
          position: const Duration(milliseconds: 25200),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(engine.seekTargets.last, const Duration(seconds: 10));

      vm.clearAbLoop();
      expect(vm.isAbLoopActive, isFalse);

      // Aspect ratio preset & frame step
      await vm.setAspectRatioPreset('21:9');
      expect(vm.aspectRatioPreset, '21:9');
      expect(engine.aspectPresets.last, '21:9');

      await vm.stepFrame(forward: true);
      expect(engine.frameSteps, [true]);

      // Playback stats overlay polls & cancels cleanly
      vm.setStatsOverlayVisible(true);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(vm.playbackStatsNotifier.value?.resolutionLabel, '1920x1080');
      expect(vm.playbackStatsNotifier.value?.bitrateLabel, '4.20 Mbps');
      final queriesBeforeOff = engine.statsQueryCount;
      vm.setStatsOverlayVisible(false);
      expect(vm.playbackStatsNotifier.value, isNull);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(engine.statsQueryCount, queriesBeforeOff);

      // Skip markers submit activates shouldShowSkipIntro immediately
      expect(vm.shouldShowSkipIntro, isFalse);
      final markers = await vm.submitSkipMarkers(
        introStartSeconds: 5,
        introEndSeconds: 85,
        outroStartSeconds: 1200,
        applyToSeries: true,
      );
      expect(markers?.introEndSeconds, 85);
      expect(lastSkipMarkerPayload?['applyToSeries'], isTrue);

      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(position: const Duration(seconds: 30)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(vm.shouldShowSkipIntro, isTrue);

      await vm.skipIntro();
      expect(engine.seekTargets.last, const Duration(seconds: 85));

      // Story Bible load & save
      final initialEntries = await vm.loadStoryBible();
      expect(initialEntries.length, 1);
      expect(initialEntries.first.source, 'Naruto');

      final savedOk = await vm.saveStoryBible(const [
        StoryBibleEntry(source: 'Konoha', target: 'Làng Lá', note: 'Địa danh'),
        StoryBibleEntry(source: 'Hokage', target: 'Hỏa Ảnh'),
      ]);
      expect(savedOk, isTrue);
      expect(vm.storyBibleEntries.length, 2);
      expect(vm.storyBibleEntries.first.target, 'Làng Lá');
    },
  );

  test(
    'Watch Party 2.0 auto-joins initialPartyCode, compensates serverTimeMs drift, handles reactions, kick, and host transfer',
    () async {
      final storage = await createLocalStorage('watch_party_2_');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final guestReceivedFrames = <Map<String, dynamic>>[];
      final hostReceivedFrames = <Map<String, dynamic>>[];
      final guestSocketReady = Completer<WebSocket>();
      final hostSocketReady = Completer<WebSocket>();

      server.listen((request) async {
        if (request.uri.path == '/v1/watch-party/ws') {
          final role = request.uri.queryParameters['role'];
          final ws = await WebSocketTransformer.upgrade(request);
          if (role == 'host') {
            if (!hostSocketReady.isCompleted) hostSocketReady.complete(ws);
            ws.listen((raw) {
              hostReceivedFrames
                  .add(jsonDecode(raw.toString()) as Map<String, dynamic>);
            });
          } else {
            if (!guestSocketReady.isCompleted) guestSocketReady.complete(ws);
            ws.listen((raw) {
              guestReceivedFrames
                  .add(jsonDecode(raw.toString()) as Map<String, dynamic>);
            });
          }
        } else {
          request.response.statusCode = 404;
          await request.response.close();
        }
      });

      addTearDown(() async {
        await server.close(force: true);
        await storage.localDb.close();
        if (await storage.tempDir.exists()) {
          await storage.tempDir.delete(recursive: true);
        }
      });

      final baseUrl = 'http://127.0.0.1:${server.port}';
      final mockHttp = MockClient((request) async {
        if (request.url.path == '/v1/catalog/titles/test-series') {
          return _jsonResp(_sampleTitleDetailJson());
        }
        if (request.url.path == '/v1/playback/session') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return _jsonResp(
            _sampleSessionJson(body['episodeId'] as String, baseUrl),
          );
        }
        if (request.url.path == '/v1/watch-party/rooms' &&
            request.method == 'POST') {
          return _jsonResp({
            'code': 'PARTY2',
            'titleSlug': 'test-series',
            'titleName': 'Phim Bộ Pro',
            'episodeId': 'ep-1',
            'hostName': 'Host',
            'hostToken': 'host-secret-1',
            'participantCount': 2,
            'participants': [
              {
                'clientId': 'host-1',
                'displayName': 'Host',
                'isHost': true,
              },
              {
                'clientId': 'guest-1',
                'displayName': 'Guest',
                'isHost': false,
              },
            ],
            'state': {
              'episodeId': 'ep-1',
              'playing': false,
              'isPlaying': false,
              'positionSeconds': 0,
              'playbackRate': 1.0,
            },
            'messages': const [],
          });
        }
        if (request.url.path == '/v1/watch-party/rooms/PARTY2' &&
            request.method == 'GET') {
          return _jsonResp({
            'code': 'PARTY2',
            'titleSlug': 'test-series',
            'titleName': 'Phim Bộ Pro',
            'episodeId': 'ep-1',
            'hostName': 'Host',
            'participantCount': 2,
            'participants': [
              {
                'clientId': 'host-1',
                'displayName': 'Host',
                'isHost': true,
              },
              {
                'clientId': 'guest-1',
                'displayName': 'Guest',
                'isHost': false,
              },
            ],
            'state': {
              'episodeId': 'ep-1',
              'playing': false,
              'isPlaying': false,
              'positionSeconds': 0,
              'playbackRate': 1.0,
            },
            'messages': const [],
          });
        }
        return _jsonResp({});
      });

      final apiClient = ApiClient(baseUrl: baseUrl, httpClient: mockHttp);
      final auth = _TestAuthSession(apiBaseUrl: baseUrl);
      final catalogRepo = CatalogRepository(
        apiClient: apiClient,
        localDb: storage.localDb,
        authSession: auth,
      );
      final playbackRepo = PlaybackRepository(
        apiClient: apiClient,
        authSession: auth,
        localDb: storage.localDb,
        httpClient: mockHttp,
      );
      final offlineRepo = OfflineRepository(
        apiClient: apiClient,
        authSession: auth,
        localDb: storage.localDb,
        desktopVault: DesktopOfflineVault(),
        androidBridge: AndroidMedia3OfflineBridge(),
      );

      // Host VM tests transferHost + kickParticipant WS commands
      final hostEngine = _ProFakePlayerEngine();
      final hostPartyRepo = WatchPartyRepository(apiClient: apiClient);
      final hostVm = WatchViewModel(
        slug: 'test-series',
        catalogRepository: catalogRepo,
        playbackRepository: playbackRepo,
        offlineRepository: offlineRepo,
        authSession: auth,
        windowControl: _FakeWindowControl(),
        playerEngine: hostEngine,
        watchPartyRepository: hostPartyRepo,
      );
      addTearDown(hostVm.dispose);
      await hostVm.initialize();
      await hostVm.createWatchParty(hostName: 'Host');
      await hostSocketReady.future.timeout(const Duration(seconds: 3));

      hostVm.transferWatchPartyHost('guest-1');
      hostVm.kickWatchPartyParticipant('guest-2');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(
        hostReceivedFrames.any(
          (f) => f['type'] == 'transfer_host' && f['targetClientId'] == 'guest-1',
        ),
        isTrue,
      );
      expect(
        hostReceivedFrames.any(
          (f) =>
              f['type'] == 'kick_participant' && f['targetClientId'] == 'guest-2',
        ),
        isTrue,
      );

      // Guest VM with initialPartyCode auto-joins on init
      final guestEngine = _ProFakePlayerEngine();
      final guestPartyRepo = WatchPartyRepository(apiClient: apiClient);
      final repoReactions = <WatchPartyReaction>[];
      final reactionSub = guestPartyRepo.reactions.listen(repoReactions.add);
      addTearDown(reactionSub.cancel);

      final guestVm = WatchViewModel(
        slug: 'test-series',
        initialPartyCode: 'PARTY2',
        catalogRepository: catalogRepo,
        playbackRepository: playbackRepo,
        offlineRepository: offlineRepo,
        authSession: auth,
        windowControl: _FakeWindowControl(),
        playerEngine: guestEngine,
        watchPartyRepository: guestPartyRepo,
      );
      addTearDown(guestVm.dispose);

      await guestVm.initialize();
      final guestWs =
          await guestSocketReady.future.timeout(const Duration(seconds: 3));
      expect(guestVm.watchPartyRoom?.code, 'PARTY2');

      // Drift compensation: server stamped 3 seconds ago at position 40s -> projected ~43s
      final threeSecondsAgoMs = DateTime.now().millisecondsSinceEpoch - 3000;
      guestWs.add(jsonEncode({
        'type': 'state_sync',
        'serverTimeMs': threeSecondsAgoMs,
        'state': {
          'episodeId': 'ep-1',
          'playing': true,
          'isPlaying': true,
          'positionSeconds': 40.0,
          'playbackRate': 1.0,
          'serverTimeMs': threeSecondsAgoMs,
        },
      }));
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(guestEngine.seekTargets, isNotEmpty);
      expect(guestEngine.seekTargets.last.inMilliseconds, greaterThanOrEqualTo(42500));

      // Reaction send & receive
      guestVm.sendWatchPartyReaction('🔥');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(
        guestReceivedFrames.any(
          (f) => f['type'] == 'reaction' && f['emoji'] == '🔥',
        ),
        isTrue,
      );
      guestWs.add(jsonEncode({
        'type': 'reaction',
        'clientId': 'host-1',
        'displayName': 'Host',
        'emoji': '🔥',
        'serverTimeMs': DateTime.now().millisecondsSinceEpoch,
      }));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(repoReactions.map((r) => r.emoji), contains('🔥'));
      expect(
        guestVm.watchPartyReactionsNotifier.value.map((r) => r.emoji),
        contains('🔥'),
      );

      // Host promoted event promotes guest
      guestWs.add(jsonEncode({
        'type': 'host_promoted',
        'isHost': true,
        'hostToken': 'rotated-token-2',
      }));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(guestVm.watchPartyIsHost, isTrue);

      // Kicked event leaves room gracefully & sets notice
      guestWs.add(jsonEncode({
        'type': 'kicked',
        'reason': 'Chủ phòng đã mời bạn khỏi phòng xem chung.',
      }));
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(guestVm.watchPartyRoom, isNull);
      expect(guestVm.watchPartyIsHost, isFalse);
      expect(
        guestVm.watchPartyErrorMessage,
        'Chủ phòng đã mời bạn khỏi phòng xem chung.',
      );
    },
  );

  test('Kids Mode Guard blocks unsafe 18+ title on Kids profile', () async {
    final storage = await createLocalStorage('watch_kids_guard_');
    addTearDown(() async {
      await storage.localDb.close();
      if (await storage.tempDir.exists()) {
        await storage.tempDir.delete(recursive: true);
      }
    });

    final kidsProfile = await storage.profileRepo.createProfile(
      name: 'Bé Bin',
      isKids: true,
    );
    await storage.profileRepo.switchProfile(kidsProfile.id);

    var sessionRequested = false;
    const baseUrl = 'http://127.0.0.1:4000';
    final mockHttp = MockClient((request) async {
      if (request.url.path == '/v1/catalog/titles/horror-18') {
        return _jsonResp(
          _sampleTitleDetailJson(
            slug: 'horror-18',
            title: 'Phim Kinh Dị 18+',
            ageRating: '18+',
            genres: [
              {'id': 'g-h', 'slug': 'kinh-di', 'name': 'Kinh dị'},
            ],
          ),
        );
      }
      if (request.url.path == '/v1/playback/session') {
        sessionRequested = true;
        return _jsonResp(_sampleSessionJson('ep-1', baseUrl));
      }
      return _jsonResp({});
    });

    final apiClient = ApiClient(baseUrl: baseUrl, httpClient: mockHttp);
    final auth = _TestAuthSession(apiBaseUrl: baseUrl);
    final engine = _ProFakePlayerEngine();
    final vm = WatchViewModel(
      slug: 'horror-18',
      catalogRepository: CatalogRepository(
        apiClient: apiClient,
        localDb: storage.localDb,
        authSession: auth,
      ),
      playbackRepository: PlaybackRepository(
        apiClient: apiClient,
        authSession: auth,
        localDb: storage.localDb,
        httpClient: mockHttp,
      ),
      offlineRepository: OfflineRepository(
        apiClient: apiClient,
        authSession: auth,
        localDb: storage.localDb,
        desktopVault: DesktopOfflineVault(),
        androidBridge: AndroidMedia3OfflineBridge(),
      ),
      authSession: auth,
      windowControl: _FakeWindowControl(),
      playerEngine: engine,
      profileRepository: storage.profileRepo,
    );
    addTearDown(vm.dispose);

    await vm.initialize();

    expect(
      vm.kidsRestrictedMessage,
      'Nội dung này không phù hợp với Hồ sơ Trẻ em.',
    );
    expect(sessionRequested, isFalse);
    expect(engine.pauseCount, greaterThanOrEqualTo(1));
  });

  testWidgets(
    'WatchScreen keyboard shortcuts adjust delay by ±0.1s, step frames while paused, mark A-B loop, and render Pro overlays/panels',
    (tester) async {
      final storage = await tester.runAsync(
        () => createLocalStorage('watch_widget_keys_'),
      );
      addTearDown(() async {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 80));
          await storage!.localDb.close();
          if (await storage.tempDir.exists()) {
            await storage.tempDir.delete(recursive: true);
          }
        });
      });

      const baseUrl = 'http://127.0.0.1:4000';
      final mockHttp = MockClient((request) async {
        if (request.url.path == '/v1/catalog/titles/test-series') {
          return _jsonResp(_sampleTitleDetailJson());
        }
        if (request.url.path == '/v1/playback/session') {
          return _jsonResp(_sampleSessionJson('ep-1', baseUrl));
        }
        if (request.url.path.contains('/subtitles/cached/vi-')) {
          return http.Response(_viVttSample, 200);
        }
        return _jsonResp({});
      });

      final apiClient = ApiClient(baseUrl: baseUrl, httpClient: mockHttp);
      final auth = _TestAuthSession(apiBaseUrl: baseUrl);
      final engine = _ProFakePlayerEngine();

      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: WatchScreen(
            slug: 'test-series',
            catalogRepository: CatalogRepository(
              apiClient: apiClient,
              localDb: storage!.localDb,
              authSession: auth,
            ),
            playbackRepository: PlaybackRepository(
              apiClient: apiClient,
              authSession: auth,
              localDb: storage.localDb,
              httpClient: mockHttp,
            ),
            offlineRepository: OfflineRepository(
              apiClient: apiClient,
              authSession: auth,
              localDb: storage.localDb,
              desktopVault: DesktopOfflineVault(),
              androidBridge: AndroidMedia3OfflineBridge(),
            ),
            authSession: auth,
            windowControl: _FakeWindowControl(),
            playerEngineFactory: () => engine,
            settingsRepository: storage.settingsRepo,
            profileRepository: storage.profileRepo,
          ),
        ),
      );

      for (var i = 0;
          i < 60 && engine.currentSnapshot.status != PlayerStatus.playing;
          i += 1) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 50));

      // Press ] to nudge subtitle delay +0.1s
      await tester.sendKeyDownEvent(LogicalKeyboardKey.bracketRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.bracketRight);
      await tester.pump(const Duration(milliseconds: 50));
      expect(engine.subtitleDelays, contains(closeTo(0.1, 0.001)));

      // Pause then press . to step frame forward
      await engine.pause();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.period);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.period);
      await tester.pump(const Duration(milliseconds: 50));
      expect(engine.frameSteps, contains(true));

      // Mark A-B loop via I and O
      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(position: const Duration(seconds: 12)),
      );
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyI);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyI);
      await tester.pump();

      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(position: const Duration(seconds: 24)),
      );
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyO);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyO);
      await tester.pump();

      // Advance past point B to confirm loop seek-back
      engine.emitSnapshot(
        engine.currentSnapshot.copyWith(position: const Duration(seconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(engine.seekTargets, contains(const Duration(seconds: 12)));

      // Open Subtitles panel and verify Pro controls
      await tester.tap(find.byTooltip('Phụ đề'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Phụ đề phụ (Song ngữ)'), findsOneWidget);
      expect(find.text('Tìm lời thoại'), findsOneWidget);
      expect(find.text('Từ điển nhân vật'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.widgetWithText(OutlinedButton, '-0.1s'),
        160,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.widgetWithText(OutlinedButton, '-0.1s'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, '+0.1s'), findsOneWidget);

      // Open Settings panel and verify Pro controls + toggle Thông số phát
      await tester.tap(find.byTooltip('Đóng'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      await tester.tap(find.byTooltip('Cài đặt phát'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('21:9'), findsOneWidget);
      expect(find.text('Vòng lặp A-B'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Thông số phát'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Thông số phát'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Đánh dấu mốc Intro / Outro'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Đánh dấu mốc Intro / Outro'), findsOneWidget);

      // Cleanly unmount and flush sequential async DB writes before FakeAsync invariant check
      await tester.pumpWidget(const SizedBox.shrink());
      for (var i = 0; i < 4; i += 1) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
    },
  );

  testWidgets(
    'WatchScreen ignores Ctrl+C/Ctrl+F/Ctrl+P combos, opens shortcuts on Ctrl+/ and ?, and renders compact Audio-Only PiP',
    (tester) async {
      final storage = await tester.runAsync(
        () => createLocalStorage('watch_widget_w3_keys_'),
      );
      addTearDown(() async {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 80));
          await storage!.localDb.close();
          if (await storage.tempDir.exists()) {
            await storage.tempDir.delete(recursive: true);
          }
        });
      });

      const baseUrl = 'http://127.0.0.1:4000';
      final mockHttp = MockClient((request) async {
        if (request.url.path == '/v1/catalog/titles/test-series') {
          return _jsonResp(_sampleTitleDetailJson());
        }
        if (request.url.path == '/v1/playback/session') {
          return _jsonResp(_sampleSessionJson('ep-1', baseUrl));
        }
        if (request.url.path.contains('/subtitles/cached/vi-')) {
          return http.Response(_viVttSample, 200);
        }
        return _jsonResp({});
      });

      final apiClient = ApiClient(baseUrl: baseUrl, httpClient: mockHttp);
      final auth = _TestAuthSession(apiBaseUrl: baseUrl);
      final engine = _ProFakePlayerEngine();
      final windowControl = _FakeWindowControl();

      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: WatchScreen(
            slug: 'test-series',
            catalogRepository: CatalogRepository(
              apiClient: apiClient,
              localDb: storage!.localDb,
              authSession: auth,
            ),
            playbackRepository: PlaybackRepository(
              apiClient: apiClient,
              authSession: auth,
              localDb: storage.localDb,
              httpClient: mockHttp,
            ),
            offlineRepository: OfflineRepository(
              apiClient: apiClient,
              authSession: auth,
              localDb: storage.localDb,
              desktopVault: DesktopOfflineVault(),
              androidBridge: AndroidMedia3OfflineBridge(),
            ),
            authSession: auth,
            windowControl: windowControl,
            playerEngineFactory: () => engine,
            settingsRepository: storage.settingsRepo,
            profileRepository: storage.profileRepo,
          ),
        ),
      );

      for (var i = 0;
          i < 60 && engine.currentSnapshot.status != PlayerStatus.playing;
          i += 1) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 50));

      // Ctrl+F, Ctrl+C, Ctrl+P must NOT trigger WatchScreen single-letter shortcuts
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(milliseconds: 50));

      expect(windowControl.fullscreenCalls, isEmpty);
      expect(windowControl.pipCalls, 0);
      expect(find.text('Bình luận & Đánh giá'), findsNothing);

      // Ctrl+/ opens shortcuts dialog
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.slash);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.slash);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.text('Phím tắt trình phát'), findsOneWidget);

      // Close shortcuts dialog
      await tester.tap(find.text('Đóng'));
      await tester.pumpAndSettle();
      expect(find.text('Phím tắt trình phát'), findsNothing);

      // Shift+/ ('?') opens shortcuts dialog via full focus pipeline
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.slash);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.slash);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(find.text('Phím tắt trình phát'), findsOneWidget);

      await tester.tap(find.text('Đóng'));
      await tester.pumpAndSettle();
      expect(find.text('Phím tắt trình phát'), findsNothing);

      // Non-US keyboard '?' event (no slash key, no Shift modifier) also opens shortcuts dialog
      final watchFocus = tester.widget<Focus>(
        find
            .descendant(
              of: find.byType(WatchScreen),
              matching: find.byWidgetPredicate(
                (w) => w is Focus && w.autofocus && w.onKeyEvent != null,
              ),
            )
            .first,
      );
      final nonUsResult = watchFocus.onKeyEvent!(
        watchFocus.focusNode!,
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.minus,
          logicalKey: LogicalKeyboardKey.question,
          character: '?',
          timeStamp: Duration.zero,
        ),
      );
      expect(nonUsResult, KeyEventResult.handled);
      await tester.pumpAndSettle();
      expect(find.text('Phím tắt trình phát'), findsOneWidget);

      await tester.tap(find.text('Đóng'));
      await tester.pumpAndSettle();

      // Compact Audio-Only backdrop renders cleanly inside small PiP window without overflow
      await tester.tap(find.byTooltip('Cài đặt phát'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.scrollUntilVisible(
        find.text('Chế độ chỉ nghe âm thanh'),
        160,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('Chế độ chỉ nghe âm thanh'));
      await tester.pump(const Duration(milliseconds: 50));

      tester.view.physicalSize = const Size(240, 135);
      windowControl.isInPictureInPicture.value = true;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.headphones_rounded), findsOneWidget);

      windowControl.isInPictureInPicture.value = false;
      await tester.pumpWidget(const SizedBox.shrink());
      for (var i = 0; i < 4; i += 1) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
    },
  );
}
