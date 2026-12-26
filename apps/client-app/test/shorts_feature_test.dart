import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/playback_repository.dart';
import 'package:movie_client_app/data/repositories/review_repository.dart';
import 'package:movie_client_app/data/repositories/shorts_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/short_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/player/ai_dubbing_engine.dart';
import 'package:movie_client_app/player/app_player_engine.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/features/shorts/shorts_screen.dart';
import 'package:movie_client_app/ui/features/shorts/shorts_view_model.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestAuthSession extends ChangeNotifier implements AuthSessionPort {
  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => 'tester@example.com';

  @override
  AuthSession? get currentSession => null;

  @override
  String? get currentUserId => 'user-shorts';

  @override
  String getDeviceName() => 'ShortsTestDevice';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-shorts-test';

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

class _FakePlayerEngine implements AppPlayerEngine {
  final _controller = StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  final List<PlayerMediaSource> loadedSources = [];
  final List<double> volumeChanges = [];
  int playCalls = 0;
  int pauseCalls = 0;
  int initializeCalls = 0;
  bool disposed = false;

  void emit(PlayerSnapshot next) {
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
      SizedBox.expand(key: key ?? const ValueKey('shorts-fake-video'));

  @override
  PlayerSnapshot get currentSnapshot => _snapshot;

  @override
  Future<void> dispose() async {
    disposed = true;
    await _controller.close();
  }

  @override
  Future<void> initialize() async {
    initializeCalls += 1;
  }

  @override
  Future<void> load(PlayerMediaSource source) async {
    loadedSources.add(source);
    emit(
      _snapshot.copyWith(
        status: source.autoPlay ? PlayerStatus.playing : PlayerStatus.ready,
        position: Duration.zero,
        duration: const Duration(seconds: 90),
      ),
    );
  }

  @override
  Future<void> pause() async {
    pauseCalls += 1;
    emit(_snapshot.copyWith(status: PlayerStatus.paused));
  }

  @override
  Future<void> play() async {
    playCalls += 1;
    emit(_snapshot.copyWith(status: PlayerStatus.playing));
  }

  @override
  Future<void> seekTo(Duration position) async {
    emit(_snapshot.copyWith(position: position));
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
    volumeChanges.add(volume);
    emit(_snapshot.copyWith(volume: volume));
  }

  @override
  Stream<PlayerSnapshot> get snapshotStream => _controller.stream;
}

class _FakeAiDubbingEngine implements AiDubbingEngine {
  int primeCalls = 0;
  int stopCalls = 0;
  int releaseCalls = 0;
  int disposeCalls = 0;
  final List<String> playedUrls = [];
  final List<String> prefetchedUrls = [];
  VoidCallback? lastOnPlaybackStarted;
  VoidCallback? lastOnCompleted;

  @override
  Future<void> prime() async {
    primeCalls += 1;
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
    if (shouldStartPlayback != null && !shouldStartPlayback()) {
      onCompleted?.call();
      return;
    }
    playedUrls.add(url);
    lastOnPlaybackStarted = onPlaybackStarted;
    lastOnCompleted = onCompleted;
    onPlaybackStarted?.call();
  }

  @override
  void prefetchUrl(String url) {
    prefetchedUrls.add(url);
  }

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
    stopCalls += 1;
  }

  @override
  Future<void> releaseIdleResources() async {
    releaseCalls += 1;
  }

  @override
  Future<void> dispose() async {
    disposeCalls += 1;
  }
}

http.Response _jsonResponse(Object body, {int status = 200}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

Map<String, dynamic> _sampleShortJson({
  required String shortId,
  String titleSlug = 'phim-ngan-1',
  String episodeId = 'ep-1',
  int episodeNumber = 1,
  int episodeTotal = 10,
  String tab = 'drama',
  String title = 'Tổng Tài Bí Ẩn',
  String? streamUrl = 'https://cdn.example.com/s1.m3u8',
  bool isVertical = true,
  bool supportsAiSubtitles = true,
  int likeCount = 12,
  bool likedByMe = false,
  String? nextEpisodeShortId,
}) {
  return {
    'shortId': shortId,
    'titleId': 'title-$titleSlug',
    'titleSlug': titleSlug,
    'episodeId': episodeId,
    'episodeNumber': episodeNumber,
    'episodeTotal': episodeTotal,
    'episodeLabel':
        episodeTotal > 1 ? 'Tập $episodeNumber/$episodeTotal' : 'Tập $episodeNumber',
    'tab': tab,
    'title': title,
    'originalTitle': 'Secret CEO',
    'synopsis': 'Một câu chuyện tình yêu đầy kịch tính.',
    'posterUrl': 'https://cdn.example.com/$shortId.jpg',
    'backdropUrl': 'https://cdn.example.com/$shortId-bg.jpg',
    'aspectRatio': isVertical ? 0.5625 : 1.7778,
    'isVertical': isVertical,
    'durationSeconds': 90,
    'streamUrl': streamUrl,
    'streamType': 'hls',
    'headers': {'Referer': 'https://cdn.example.com/'},
    'supportsAiSubtitles': supportsAiSubtitles,
    'likeCount': likeCount,
    'likedByMe': likedByMe,
    'nextEpisodeShortId': nextEpisodeShortId,
  };
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Short models JSON parsing', () {
    test('ShortVideoItem and ShortsFeedResponse parse valid and optional fields', () {
      final feed = ShortsFeedResponse.fromJson({
        'tab': 'drama',
        'page': 1,
        'limit': 12,
        'hasMore': true,
        'items': [
          _sampleShortJson(
            shortId: 'short:a/1',
            likeCount: 1500,
            likedByMe: true,
            nextEpisodeShortId: 'short:a/2',
          ),
          {
            'shortId': 'short-2',
            'titleId': 't2',
            'titleSlug': 'clip-2',
            'episodeId': 'ep-2',
            'tab': 'clips',
            'title': 'Cảnh hành động',
            'isVertical': false,
            'streamType': 'mp4',
          },
        ],
      });

      expect(feed.tab, 'drama');
      expect(feed.hasMore, isTrue);
      expect(feed.items, hasLength(2));

      final first = feed.items.first;
      expect(first.shortId, 'short:a/1');
      expect(first.hasMultipleEpisodes, isTrue);
      expect(first.likedByMe, isTrue);
      expect(first.likeCount, 1500);
      expect(first.nextEpisodeShortId, 'short:a/2');
      expect(first.headers['Referer'], 'https://cdn.example.com/');

      final second = feed.items[1];
      expect(second.tab, 'clips');
      expect(second.isVertical, isFalse);
      expect(second.streamType, 'mp4');
      expect(second.aspectRatio, closeTo(16 / 9, 0.001));
    });
  });

  group('ShortsViewModel', () {
    test(
      'uses single player with shorts buffer profile, prefetches next stream, pauses on tab deactivate, handles optimistic like rollback, episode switch, and AI cleanup on swipe',
      () async {
        final auth = _TestAuthSession();
        addTearDown(auth.dispose);

        var failLike = false;
        final requestedPaths = <String>[];
        final cancelledJobIds = <String>[];
        var playbackSessionCalled = false;

        final apiClient = ApiClient(
          baseUrlProvider: () => auth.apiBaseUrl,
          tokenProvider: auth.getValidAccessToken,
          httpClient: MockClient((request) async {
            requestedPaths.add('${request.method} ${request.url.path}');
            if (request.url.path == '/v1/playback/session') {
              playbackSessionCalled = true;
              return _jsonResponse({}, status: 500);
            }
            if (request.url.path == '/v1/shorts/feed') {
              return _jsonResponse({
                'tab': request.url.queryParameters['tab'] ?? 'drama',
                'page': 1,
                'limit': 12,
                'hasMore': false,
                'items': [
                  _sampleShortJson(
                    shortId: 's1',
                    episodeId: 'ep-1',
                    episodeNumber: 1,
                    episodeTotal: 3,
                    nextEpisodeShortId: 's1-ep2',
                  ),
                  _sampleShortJson(
                    shortId: 's2',
                    titleSlug: 'phim-ngan-2',
                    episodeId: 'ep-20',
                    title: 'Ánh Sáng Thành Phố',
                    streamUrl: null,
                  ),
                ],
              });
            }
            if (request.url.path == '/v1/shorts/s2/stream') {
              return _jsonResponse({
                'shortId': 's2',
                'episodeId': 'ep-20',
                'titleSlug': 'phim-ngan-2',
                'episodeNumber': 1,
                'episodeTotal': 1,
                'episodeLabel': 'Tập 1',
                'streamUrl': 'https://cdn.example.com/s2.m3u8',
                'streamType': 'hls',
                'headers': const {},
                'durationSeconds': 75,
                'aspectRatio': 0.5625,
                'isVertical': true,
                'nextEpisodeShortId': null,
              });
            }
            if (request.url.path == '/v1/shorts/s1/like') {
              if (failLike) {
                return _jsonResponse({'message': 'error'}, status: 500);
              }
              return _jsonResponse({
                'shortId': 's1',
                'liked': true,
                'likeCount': 13,
              });
            }
            if (request.url.path == '/v1/shorts/s1/episodes') {
              return _jsonResponse({
                'titleSlug': 'phim-ngan-1',
                'title': 'Tổng Tài Bí Ẩn',
                'episodeTotal': 3,
                'episodes': [
                  {
                    'shortId': 's1',
                    'episodeId': 'ep-1',
                    'episodeNumber': 1,
                    'label': 'Tập 1',
                    'streamUrl': 'https://cdn.example.com/s1.m3u8',
                    'streamType': 'hls',
                  },
                  {
                    'shortId': 's1-ep2',
                    'episodeId': 'ep-2',
                    'episodeNumber': 2,
                    'label': 'Tập 2',
                    'streamUrl': 'https://cdn.example.com/s1-ep2.m3u8',
                    'streamType': 'hls',
                  },
                ],
              });
            }
            if (request.url.path == '/v1/playback/subtitles/auto-generate' &&
                request.method == 'POST') {
              return _jsonResponse({
                'jobId': 'job-ai-1',
                'status': 'processing',
                'language': 'vi',
                'revision': 1,
                'cueCount': 1,
                'processedSeconds': 10,
                'durationSeconds': 90,
                'cues': [
                  {
                    'index': 0,
                    'startSeconds': 0.0,
                    'endSeconds': 5.0,
                    'text': 'Xin chào bạn!',
                  },
                ],
              });
            }
            if (request.url.path.startsWith('/v1/playback/subtitles/auto-generate/') &&
                request.method == 'DELETE') {
              cancelledJobIds.add(request.url.pathSegments.last);
              return _jsonResponse({'ok': true});
            }
            return _jsonResponse({});
          }),
        );

        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: inMemoryDatabasePath,
        );
        final shortsRepo = ShortsRepository(
          apiClient: apiClient,
          authSession: auth,
        );
        final catalogRepo = CatalogRepository(
          apiClient: apiClient,
          localDb: localDb,
          activeProfileIdProvider: () => 'default',
          authSession: auth,
        );
        final playbackRepo = PlaybackRepository(
          apiClient: apiClient,
          authSession: auth,
          activeProfileIdProvider: () => 'default',
        );
        final reviewRepo = ReviewRepository(
          apiClient: apiClient,
          authSession: auth,
        );

        var createdEngines = 0;
        late _FakePlayerEngine fakeEngine;
        final fakeDub = _FakeAiDubbingEngine();

        final vm = ShortsViewModel(
          shortsRepository: shortsRepo,
          catalogRepository: catalogRepo,
          playbackRepository: playbackRepo,
          reviewRepository: reviewRepo,
          authSession: auth,
          playerEngineFactory: () {
            createdEngines += 1;
            fakeEngine = _FakePlayerEngine();
            return fakeEngine;
          },
          aiDubbingEngineFactory: () => fakeDub,
          pageLoadDebounce: Duration.zero,
          isWebOverride: false,
          enableStandbyEngineOverride: false,
        );
        addTearDown(vm.dispose);

        await vm.setTabActive(true);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(createdEngines, 1);
        expect(fakeEngine.loadedSources, hasLength(1));
        expect(fakeEngine.loadedSources.first.uri, 'https://cdn.example.com/s1.m3u8');
        expect(fakeEngine.loadedSources.first.bufferProfile, PlayerBufferProfile.shorts);
        expect(requestedPaths, contains('GET /v1/shorts/s2/stream'));
        expect(playbackSessionCalled, isFalse);

        // Optimistic like succeeds and then rolls back on failure.
        final likeOk = await vm.toggleLike();
        expect(likeOk, isNull);
        expect(vm.currentItem?.likedByMe, isTrue);
        expect(vm.currentItem?.likeCount, 13);

        failLike = true;
        final likeErr = await vm.toggleLike();
        expect(likeErr, isNotNull);
        expect(vm.currentItem?.likedByMe, isTrue);
        expect(vm.currentItem?.likeCount, 13);

        // AI Vietsub & dubbing starts, ducks volume, and displays cue.
        await vm.toggleAiSubtitlesAndDubbing();
        expect(vm.isAiEnabled, isTrue);
        expect(vm.activeSubtitleNotifier.value, 'Xin chào bạn!');
        expect(fakeDub.playedUrls, hasLength(1));
        expect(fakeEngine.volumeChanges.last, closeTo(0.2, 0.001));

        // Non-interruption invariant: subsequent position update during cue keeps same dub.
        fakeEngine.emit(
          fakeEngine.currentSnapshot.copyWith(
            position: const Duration(seconds: 2),
          ),
        );
        expect(fakeDub.playedUrls, hasLength(1));

        // Episode switch swaps active item and stops AI cleanly.
        final epRes = await vm.loadEpisodesForCurrent();
        expect(epRes?.episodes, hasLength(2));
        await vm.selectEpisode(epRes!.episodes[1]);
        expect(vm.currentItem?.episodeId, 'ep-2');
        expect(fakeEngine.loadedSources.last.uri, 'https://cdn.example.com/s1-ep2.m3u8');
        expect(cancelledJobIds, contains('job-ai-1'));
        expect(fakeDub.releaseCalls, greaterThanOrEqualTo(1));
        expect(vm.isAiEnabled, isFalse);

        // Swiping to item 1 uses prefetched cached stream with zero extra engine.
        vm.onPageChanged(1);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(createdEngines, 1);
        expect(fakeEngine.loadedSources.last.uri, 'https://cdn.example.com/s2.m3u8');

        // Leaving Shorts tab immediately pauses player and keeps single engine.
        final pausesBefore = fakeEngine.pauseCalls;
        await vm.setTabActive(false);
        expect(fakeEngine.pauseCalls, greaterThan(pausesBefore));
        expect(createdEngines, 1);
      },
    );

    test(
      'uses 2-slot standby preload for 0ms promotion, prewarms upcoming IDs, recycles slots across swipes, and disposes standby on deactivate',
      () async {
        final auth = _TestAuthSession();
        addTearDown(auth.dispose);

        final prewarmBatches = <List<String>>[];
        final apiClient = ApiClient(
          baseUrlProvider: () => auth.apiBaseUrl,
          tokenProvider: auth.getValidAccessToken,
          httpClient: MockClient((request) async {
            if (request.url.path == '/v1/shorts/feed') {
              return _jsonResponse({
                'tab': 'drama',
                'page': 1,
                'limit': 12,
                'hasMore': false,
                'items': [
                  _sampleShortJson(
                    shortId: 's1',
                    episodeId: 'ep-1',
                    streamUrl: 'https://cdn.example.com/s1.m3u8',
                    nextEpisodeShortId: 's1-ep2',
                  ),
                  _sampleShortJson(
                    shortId: 's2',
                    episodeId: 'ep-2',
                    streamUrl: 'https://cdn.example.com/s2.m3u8',
                  ),
                  _sampleShortJson(
                    shortId: 's3',
                    episodeId: 'ep-3',
                    streamUrl: 'https://cdn.example.com/s3.m3u8',
                  ),
                  _sampleShortJson(
                    shortId: 's4',
                    episodeId: 'ep-4',
                    streamUrl: 'https://cdn.example.com/s4.m3u8',
                  ),
                ],
              });
            }
            if (request.url.path == '/v1/shorts/prewarm' &&
                request.method == 'POST') {
              final decoded =
                  jsonDecode(request.body) as Map<String, dynamic>;
              final ids = (decoded['shortIds'] as List<dynamic>)
                  .map((e) => e.toString())
                  .toList(growable: false);
              prewarmBatches.add(ids);
              return _jsonResponse({'ok': true});
            }
            return _jsonResponse({});
          }),
        );

        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: inMemoryDatabasePath,
        );
        final shortsRepo = ShortsRepository(
          apiClient: apiClient,
          authSession: auth,
        );
        final catalogRepo = CatalogRepository(
          apiClient: apiClient,
          localDb: localDb,
          activeProfileIdProvider: () => 'default',
          authSession: auth,
        );
        final playbackRepo = PlaybackRepository(
          apiClient: apiClient,
          authSession: auth,
          activeProfileIdProvider: () => 'default',
        );
        final reviewRepo = ReviewRepository(
          apiClient: apiClient,
          authSession: auth,
        );

        final engines = <_FakePlayerEngine>[];
        final vm = ShortsViewModel(
          shortsRepository: shortsRepo,
          catalogRepository: catalogRepo,
          playbackRepository: playbackRepo,
          reviewRepository: reviewRepo,
          authSession: auth,
          playerEngineFactory: () {
            final engine = _FakePlayerEngine();
            engines.add(engine);
            return engine;
          },
          aiDubbingEngineFactory: _FakeAiDubbingEngine.new,
          pageLoadDebounce: const Duration(milliseconds: 120),
          isWebOverride: false,
          enableStandbyEngineOverride: true,
        );
        addTearDown(vm.dispose);

        await vm.setTabActive(true);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(engines, hasLength(2));
        expect(engines[0].loadedSources, hasLength(1));
        expect(engines[0].loadedSources.first.uri, 'https://cdn.example.com/s1.m3u8');
        expect(engines[0].loadedSources.first.autoPlay, isTrue);
        expect(engines[0].loadedSources.first.bufferProfile, PlayerBufferProfile.shorts);

        expect(engines[1].loadedSources, hasLength(1));
        expect(engines[1].loadedSources.first.uri, 'https://cdn.example.com/s2.m3u8');
        expect(engines[1].loadedSources.first.autoPlay, isFalse);
        expect(engines[1].loadedSources.first.bufferProfile, PlayerBufferProfile.shorts);
        expect(engines[1].playCalls, 0);
        expect(vm.standbyLoadedIndex, 1);
        expect(vm.engineSlotIdForIndex(0), 0);
        expect(vm.engineSlotIdForIndex(1), 1);

        expect(prewarmBatches, isNotEmpty);
        expect(prewarmBatches.first, containsAll(['s2', 's3', 's1-ep2']));

        // Swipe to index 1: instant 0ms promotion bypasses 120ms debounce and avoids re-calling load().
        vm.onPageChanged(1);
        expect(identical(vm.playerEngine, engines[1]), isTrue);
        expect(vm.activeLoadedIndex, 1);
        expect(vm.engineSlotIdForIndex(1), 1);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(engines[1].playCalls, 1);
        expect(engines[1].loadedSources, hasLength(1));
        expect(engines, hasLength(2));
        expect(engines[0].loadedSources, hasLength(2));
        expect(engines[0].loadedSources.last.uri, 'https://cdn.example.com/s3.m3u8');
        expect(engines[0].loadedSources.last.autoPlay, isFalse);
        expect(vm.standbyLoadedIndex, 2);

        // Swipe to index 2: promotes recycled slot 0 and recycles slot 1 for s4.
        vm.onPageChanged(2);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(engines, hasLength(2));
        expect(identical(vm.playerEngine, engines[0]), isTrue);
        expect(engines[0].playCalls, 1);
        expect(engines[0].loadedSources, hasLength(2));
        expect(engines[1].loadedSources, hasLength(2));
        expect(engines[1].loadedSources.last.uri, 'https://cdn.example.com/s4.m3u8');
        expect(engines[1].loadedSources.last.autoPlay, isFalse);
        expect(vm.standbyLoadedIndex, 3);

        // Swipe to index 3 (last item): promotes slot 1, clears standby, strictly <= 2 engines total.
        vm.onPageChanged(3);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(engines, hasLength(2));
        expect(identical(vm.playerEngine, engines[1]), isTrue);
        expect(engines[1].playCalls, 2);
        expect(engines[1].loadedSources, hasLength(2));
        expect(vm.standbyLoadedIndex, isNull);

        // Deactivating tab disposes standby and pauses active engine.
        final activeEngine = engines[1];
        final standbyEngine = engines[0];
        final pausesBefore = activeEngine.pauseCalls;
        await vm.setTabActive(false);
        expect(activeEngine.pauseCalls, greaterThan(pausesBefore));
        expect(standbyEngine.disposed, isTrue);
        expect(vm.standbyLoadedIndex, isNull);
      },
    );
  });

  group('ShortsScreen widget interactions', () {
    testWidgets(
      'supports tab switch, D-Pad vertical navigation, episodes sheet, and comments sheet',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final auth = _TestAuthSession();
        addTearDown(auth.dispose);

        final apiClient = ApiClient(
          baseUrlProvider: () => auth.apiBaseUrl,
          tokenProvider: auth.getValidAccessToken,
          httpClient: MockClient((request) async {
            if (request.url.path == '/v1/shorts/feed') {
              final tab = request.url.queryParameters['tab'] ?? 'drama';
              if (tab == 'clips') {
                return _jsonResponse({
                  'tab': 'clips',
                  'page': 1,
                  'limit': 12,
                  'hasMore': false,
                  'items': [
                    _sampleShortJson(
                      shortId: 'clip-1',
                      titleSlug: 'clip-hay',
                      episodeId: 'clip-ep-1',
                      episodeTotal: 1,
                      tab: 'clips',
                      title: 'Clip Hành Động Đỉnh Cao',
                      isVertical: false,
                    ),
                  ],
                });
              }
              return _jsonResponse({
                'tab': 'drama',
                'page': 1,
                'limit': 12,
                'hasMore': false,
                'items': [
                  _sampleShortJson(
                    shortId: 'd1',
                    title: 'Phim Ngắn Tập 1',
                    episodeTotal: 12,
                  ),
                  _sampleShortJson(
                    shortId: 'd2',
                    titleSlug: 'phim-ngan-2',
                    episodeId: 'ep-2',
                    title: 'Phim Ngắn Thứ Hai',
                    episodeTotal: 8,
                  ),
                ],
              });
            }
            if (request.url.path == '/v1/shorts/d1/episodes') {
              return _jsonResponse({
                'titleSlug': 'phim-ngan-1',
                'title': 'Phim Ngắn Tập 1',
                'episodeTotal': 12,
                'episodes': [
                  {
                    'shortId': 'd1',
                    'episodeId': 'ep-1',
                    'episodeNumber': 1,
                    'label': 'Tập 1',
                    'streamUrl': 'https://cdn.example.com/d1.m3u8',
                    'streamType': 'hls',
                  },
                  {
                    'shortId': 'd1-e2',
                    'episodeId': 'ep-1b',
                    'episodeNumber': 2,
                    'label': 'Tập 2',
                    'streamUrl': 'https://cdn.example.com/d1-e2.m3u8',
                    'streamType': 'hls',
                  },
                ],
              });
            }
            if (request.url.path.endsWith('/comments')) {
              return _jsonResponse({
                'titleSlug': 'phim-ngan-1',
                'episodeId': 'ep-1',
                'summary': {'count': 1, 'ratedCount': 0},
                'comments': [
                  {
                    'id': 'c1',
                    'titleSlug': 'phim-ngan-1',
                    'episodeId': 'ep-1',
                    'authorName': 'Minh Anh',
                    'comment': 'Rất cuốn hút!',
                    'likeCount': 3,
                    'isLikedByMe': false,
                    'createdAt': '2026-12-20T00:00:00Z',
                    'updatedAt': '2026-12-20T00:00:00Z',
                  },
                ],
                'page': 1,
                'limit': 30,
                'total': 1,
              });
            }
            return _jsonResponse({});
          }),
        );

        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: inMemoryDatabasePath,
        );
        final shortsRepo = ShortsRepository(
          apiClient: apiClient,
          authSession: auth,
        );
        final catalogRepo = CatalogRepository(
          apiClient: apiClient,
          localDb: localDb,
          activeProfileIdProvider: () => 'default',
          authSession: auth,
        );
        final playbackRepo = PlaybackRepository(
          apiClient: apiClient,
          authSession: auth,
          activeProfileIdProvider: () => 'default',
        );
        final reviewRepo = ReviewRepository(
          apiClient: apiClient,
          authSession: auth,
        );

        final activeSignal = ValueNotifier<bool>(true);
        addTearDown(activeSignal.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: ShortsScreen(
                shortsRepository: shortsRepo,
                catalogRepository: catalogRepo,
                playbackRepository: playbackRepo,
                reviewRepository: reviewRepo,
                authSession: auth,
                playerEngineFactory: () => _FakePlayerEngine(),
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

        expect(find.text('Phim Ngắn Tập 1'), findsOneWidget);

        // Open Episodes sheet.
        await tester.tap(find.bySemanticsLabel('Danh sách tập'));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.text('Danh sách tập (12)'), findsOneWidget);
        expect(find.text('Mở trang chi tiết'), findsOneWidget);
        await tester.tap(find.byTooltip('Đóng'));
        await tester.pumpAndSettle();

        // Open Comments sheet.
        await tester.tap(find.byIcon(Icons.chat_bubble_rounded));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.text('Rất cuốn hút!'), findsOneWidget);
        await tester.tap(find.byTooltip('Đóng'));
        await tester.pumpAndSettle();

        // D-Pad ArrowDown navigates to second Short, ArrowUp returns to first.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(find.text('Phim Ngắn Thứ Hai'), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(find.text('Phim Ngắn Tập 1'), findsOneWidget);

        // Switch tab to Clip & Phim.
        await tester.tap(find.text('Clip & Phim'));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.text('Clip Hành Động Đỉnh Cao'), findsOneWidget);
      },
    );
  });
}
