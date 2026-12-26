import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/playback_repository.dart';
import 'package:movie_client_app/data/repositories/profile_repository.dart';
import 'package:movie_client_app/data/repositories/review_repository.dart';
import 'package:movie_client_app/data/repositories/settings_repository.dart';
import 'package:movie_client_app/data/repositories/shorts_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/data/services/secure_key_value_store_interface.dart';
import 'package:movie_client_app/domain/models/app_settings.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/player/ai_dubbing_engine.dart';
import 'package:movie_client_app/player/ai_dubbing_models.dart';
import 'package:movie_client_app/player/app_player_engine.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/features/shorts/shorts_screen.dart';
import 'package:movie_client_app/ui/features/shorts/shorts_view_model.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _InMemorySecureStore implements SecureKeyValueStore {
  final Map<String, String> _data = <String, String>{};

  @override
  Future<void> delete({required String key}) async {
    _data.remove(key);
  }

  @override
  Future<String?> read({required String key}) async => _data[key];

  @override
  Future<void> write({required String key, required String? value}) async {
    if (value == null) {
      _data.remove(key);
    } else {
      _data[key] = value;
    }
  }
}

class _TestAuthSession extends ChangeNotifier implements AuthSessionPort {
  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => 'protester@example.com';

  @override
  AuthSession? get currentSession => null;

  @override
  String? get currentUserId => 'user-shorts-pro';

  @override
  String getDeviceName() => 'ShortsProTestDevice';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-shorts-pro';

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

class _TrackingPlayerEngine extends AppPlayerEngine {
  final _controller = StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  final List<PlayerMediaSource> loadedSources = [];
  final List<double> speedChanges = [];
  final List<double> volumeChanges = [];
  final List<Duration> seekPositions = [];
  int playCalls = 0;
  int pauseCalls = 0;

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
      SizedBox.expand(key: key ?? const ValueKey('shorts-pro-fake-video'));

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
    seekPositions.add(position);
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
  Future<void> setSubtitleDelay(double delaySeconds) async {}

  @override
  Future<void> selectVideoQuality(String qualityId) async {}

  @override
  Future<void> selectAudioTrack(String trackId) async {}

  @override
  Future<void> setFitMode(VideoFitMode mode) async {}

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    speedChanges.add(speed);
    emit(_snapshot.copyWith(playbackSpeed: speed));
  }

  @override
  Future<void> setVolume(double volume) async {
    volumeChanges.add(volume);
    emit(_snapshot.copyWith(volume: volume));
  }

  @override
  Stream<PlayerSnapshot> get snapshotStream => _controller.stream;
}

class _TrackingAiDubbingEngine implements AiDubbingEngine {
  int primeCalls = 0;
  int stopCalls = 0;
  final List<String> playedUrls = [];
  final List<String> prefetchedUrls = [];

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
  Future<void> releaseIdleResources() async {}

  @override
  Future<void> dispose() async {}
}

http.Response _jsonResponse(Object body, {int status = 200}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

Map<String, dynamic> _shortJson({
  required String shortId,
  String titleSlug = 'phim-ngan-pro',
  String episodeId = 'ep-pro-1',
  int episodeNumber = 1,
  int episodeTotal = 1,
  String tab = 'drama',
  String title = 'Phim Ngắn Pro',
  String streamUrl = 'https://cdn.example.com/pro.m3u8',
  bool supportsAiSubtitles = true,
  int likeCount = 10,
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
    'synopsis': 'Nội dung tóm tắt hấp dẫn.',
    'posterUrl': 'https://cdn.example.com/$shortId.jpg',
    'aspectRatio': 0.5625,
    'isVertical': true,
    'durationSeconds': 90,
    'streamUrl': streamUrl,
    'streamType': 'hls',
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

  group('Shorts Pro Repository & ViewModel', () {
    test('ShortsRepository.fetchFeed(isKids: true) passes kids=1 and ViewModel enforces active Kids profile', () async {
      final auth = _TestAuthSession();
      addTearDown(auth.dispose);

      final capturedFeedQueries = <Map<String, String>>[];
      final apiClient = ApiClient(
        baseUrlProvider: () => auth.apiBaseUrl,
        tokenProvider: auth.getValidAccessToken,
        httpClient: MockClient((request) async {
          if (request.url.path == '/v1/shorts/feed') {
            capturedFeedQueries.add(request.url.queryParameters);
            return _jsonResponse({
              'tab': request.url.queryParameters['tab'] ?? 'drama',
              'page': 1,
              'limit': 12,
              'hasMore': false,
              'items': [
                _shortJson(shortId: 'kids-short-1', title: 'Hoạt Hình Vui'),
              ],
            });
          }
          return _jsonResponse({});
        }),
      );

      final shortsRepo = ShortsRepository(
        apiClient: apiClient,
        authSession: auth,
      );

      await shortsRepo.fetchFeed(tab: 'drama', isKids: false);
      expect(capturedFeedQueries.last.containsKey('kids'), isFalse);

      await shortsRepo.fetchFeed(tab: 'drama', isKids: true);
      expect(capturedFeedQueries.last['kids'], '1');

      final localDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: inMemoryDatabasePath,
      );
      final profileRepo = ProfileRepository(
        localDb: localDb,
        secureStore: _InMemorySecureStore(),
      );
      await profileRepo.load();
      final kidsProfile = await profileRepo.createProfile(
        name: 'Bé Na',
        isKids: true,
      );
      await profileRepo.switchProfile(kidsProfile.id);

      final vm = ShortsViewModel(
        shortsRepository: shortsRepo,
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
        playerEngineFactory: _TrackingPlayerEngine.new,
        profileRepository: profileRepo,
        pageLoadDebounce: Duration.zero,
        isWebOverride: false,
        enableStandbyEngineOverride: false,
      );
      addTearDown(vm.dispose);

      await vm.setTabActive(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(capturedFeedQueries.last['kids'], '1');
    });

    test('Auto-advance persists in AppSettings and triggers onAutoAdvanceToNextShort on completion', () async {
      final auth = _TestAuthSession();
      addTearDown(auth.dispose);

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
                _shortJson(shortId: 's1', episodeTotal: 1),
                _shortJson(shortId: 's2', titleSlug: 'slug-2', episodeId: 'ep-2'),
              ],
            });
          }
          return _jsonResponse({});
        }),
      );

      final localDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: inMemoryDatabasePath,
      );
      final settingsRepo = SettingsRepository(localDb: localDb);
      await settingsRepo.update(const AppSettings(shortsAutoAdvance: true));

      late _TrackingPlayerEngine engine;
      final vm = ShortsViewModel(
        shortsRepository: ShortsRepository(apiClient: apiClient, authSession: auth),
        catalogRepository: CatalogRepository(apiClient: apiClient),
        playbackRepository: PlaybackRepository(apiClient: apiClient, authSession: auth),
        reviewRepository: ReviewRepository(apiClient: apiClient, authSession: auth),
        authSession: auth,
        playerEngineFactory: () => engine = _TrackingPlayerEngine(),
        settingsRepository: settingsRepo,
        pageLoadDebounce: Duration.zero,
        isWebOverride: false,
        enableStandbyEngineOverride: false,
      );
      addTearDown(vm.dispose);

      expect(vm.autoAdvanceEnabled, isTrue);

      var autoAdvanceCalls = 0;
      vm.onAutoAdvanceToNextShort = () => autoAdvanceCalls += 1;

      await vm.setTabActive(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      await vm.onVideoCompleted();
      expect(autoAdvanceCalls, 1);

      await vm.toggleAutoAdvance();
      expect(vm.autoAdvanceEnabled, isFalse);
      expect(settingsRepo.current.shortsAutoAdvance, isFalse);

      await vm.onVideoCompleted();
      expect(autoAdvanceCalls, 1);
      expect(engine.seekPositions, contains(Duration.zero));
    });

    test('Persistent playbackSpeed applies across swipes and hold-to-2x restores playbackSpeed', () async {
      final auth = _TestAuthSession();
      addTearDown(auth.dispose);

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
                _shortJson(shortId: 's1'),
                _shortJson(shortId: 's2', titleSlug: 'slug-2', episodeId: 'ep-2'),
              ],
            });
          }
          return _jsonResponse({});
        }),
      );

      late _TrackingPlayerEngine engine;
      final vm = ShortsViewModel(
        shortsRepository: ShortsRepository(apiClient: apiClient, authSession: auth),
        catalogRepository: CatalogRepository(apiClient: apiClient),
        playbackRepository: PlaybackRepository(apiClient: apiClient, authSession: auth),
        reviewRepository: ReviewRepository(apiClient: apiClient, authSession: auth),
        authSession: auth,
        playerEngineFactory: () => engine = _TrackingPlayerEngine(),
        pageLoadDebounce: Duration.zero,
        isWebOverride: false,
        enableStandbyEngineOverride: false,
      );
      addTearDown(vm.dispose);

      await vm.setTabActive(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      await vm.setPlaybackSpeed(1.25);
      expect(vm.playbackSpeed, 1.25);
      expect(engine.speedChanges.last, 1.25);

      await vm.setSpeedBoost(true);
      expect(vm.isSpeedBoostActive, isTrue);
      expect(engine.speedChanges.last, 2.0);

      await vm.setSpeedBoost(false);
      expect(vm.isSpeedBoostActive, isFalse);
      expect(engine.speedChanges.last, 1.25);

      vm.onPageChanged(1);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(engine.speedChanges.last, 1.25);
    });

    test('Vietsub sub_only skips TTS, reads aiDubVoice from AppSettings, and reuses existing Vietnamese subtitle track before ASR', () async {
      final auth = _TestAuthSession();
      addTearDown(auth.dispose);

      var autoGenerateCalls = 0;
      var fetchSubtitlesCalls = 0;
      var fetchCuesCalls = 0;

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
                _shortJson(shortId: 's-sub', episodeId: 'ep-existing-vi'),
              ],
            });
          }
          if (request.url.path == '/v1/playback/subtitles/episode/ep-existing-vi') {
            fetchSubtitlesCalls += 1;
            return _jsonResponse({
              'subtitles': [
                {
                  'id': 'sub-vi-1',
                  'languageCode': 'vi',
                  'label': 'Tiếng Việt (Vietsub)',
                  'format': 'vtt',
                  'url': 'https://cdn.example.com/vi.vtt',
                  'isDefault': true,
                },
              ],
            });
          }
          if (request.url.path == '/v1/playback/ai-dub/cues' &&
              request.method == 'POST') {
            fetchCuesCalls += 1;
            return _jsonResponse({
              'cues': [
                {
                  'index': 0,
                  'startSeconds': 0.0,
                  'endSeconds': 6.0,
                  'text': 'Phụ đề tiếng Việt có sẵn!',
                },
              ],
            });
          }
          if (request.url.path == '/v1/playback/subtitles/auto-generate') {
            autoGenerateCalls += 1;
            return _jsonResponse({}, status: 500);
          }
          return _jsonResponse({});
        }),
      );

      final localDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: inMemoryDatabasePath,
      );
      final settingsRepo = SettingsRepository(localDb: localDb);
      await settingsRepo.update(
        const AppSettings(aiDubVoice: 'male_narrator'),
      );

      late _TrackingPlayerEngine engine;
      final fakeDub = _TrackingAiDubbingEngine();
      final vm = ShortsViewModel(
        shortsRepository: ShortsRepository(apiClient: apiClient, authSession: auth),
        catalogRepository: CatalogRepository(apiClient: apiClient),
        playbackRepository: PlaybackRepository(apiClient: apiClient, authSession: auth),
        reviewRepository: ReviewRepository(apiClient: apiClient, authSession: auth),
        authSession: auth,
        playerEngineFactory: () => engine = _TrackingPlayerEngine(),
        aiDubbingEngineFactory: () => fakeDub,
        settingsRepository: settingsRepo,
        pageLoadDebounce: Duration.zero,
        isWebOverride: false,
        enableStandbyEngineOverride: false,
      );
      addTearDown(vm.dispose);

      expect(vm.aiVoice, AiDubVoiceProfile.maleNarrator);

      await vm.setTabActive(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      await vm.setVietsubMode(ShortsViewModel.vietsubModeSubOnly);
      expect(fetchSubtitlesCalls, 1);
      expect(fetchCuesCalls, 1);
      expect(autoGenerateCalls, 0);
      expect(vm.vietsubMode, ShortsViewModel.vietsubModeSubOnly);
      expect(vm.activeSubtitleNotifier.value, 'Phụ đề tiếng Việt có sẵn!');
      expect(fakeDub.primeCalls, 0);
      expect(fakeDub.playedUrls, isEmpty);
      expect(engine.volumeChanges.last, 1.0);

      await vm.setVietsubMode(ShortsViewModel.vietsubModeSubAndDub);
      expect(vm.vietsubMode, ShortsViewModel.vietsubModeSubAndDub);
      expect(fakeDub.playedUrls, hasLength(1));
      expect(fakeDub.playedUrls.first, contains('voice=male_narrator'));
      expect(engine.volumeChanges.last, closeTo(0.2, 0.001));
    });
  });

  group('ShortsScreen Pro Widget Interactions', () {
    testWidgets(
      'renders vm.aiError pill with retry, handles L and H keyboard shortcuts, ignores typing in comments, supports threaded replies + spoiler reveal, and hands off resume position to full Watch route',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final auth = _TestAuthSession();
        addTearDown(auth.dispose);

        var failAsr = true;
        var likeRequests = 0;
        Map<String, dynamic>? postedCommentBody;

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
                  _shortJson(
                    shortId: 'short-pro-1',
                    titleSlug: 'phim-pro-full',
                    episodeId: 'ep-full-1',
                    episodeTotal: 1,
                    title: 'Phim Pro Toàn Tập',
                    likeCount: 5,
                    likedByMe: false,
                  ),
                ],
              });
            }
            if (request.url.path == '/v1/shorts/short-pro-1/like') {
              likeRequests += 1;
              return _jsonResponse({
                'shortId': 'short-pro-1',
                'liked': likeRequests.isOdd,
                'likeCount': likeRequests.isOdd ? 6 : 5,
              });
            }
            if (request.url.path == '/v1/playback/subtitles/episode/ep-full-1') {
              return _jsonResponse({'subtitles': const []});
            }
            if (request.url.path == '/v1/playback/subtitles/auto-generate' &&
                request.method == 'POST') {
              if (failAsr) {
                return _jsonResponse({'message': 'ASR unavailable'}, status: 503);
              }
              return _jsonResponse({
                'jobId': 'job-pro-ok',
                'status': 'completed',
                'language': 'vi',
                'revision': 1,
                'cueCount': 1,
                'processedSeconds': 90,
                'durationSeconds': 90,
                'cues': [
                  {
                    'index': 0,
                    'startSeconds': 0.0,
                    'endSeconds': 8.0,
                    'text': 'Đã khôi phục phụ đề!',
                  },
                ],
              });
            }
            if (request.url.path.endsWith('/comments') && request.method == 'GET') {
              return _jsonResponse({
                'titleSlug': 'phim-pro-full',
                'episodeId': 'ep-full-1',
                'summary': {'count': 2, 'ratedCount': 0},
                'comments': [
                  {
                    'id': 'c-parent',
                    'titleSlug': 'phim-pro-full',
                    'episodeId': 'ep-full-1',
                    'authorName': 'Lan Anh',
                    'comment': 'Tập này kịch tính quá!',
                    'isSpoiler': false,
                    'likeCount': 4,
                    'isLikedByMe': false,
                    'createdAt': '2026-12-20T00:00:00Z',
                    'updatedAt': '2026-12-20T00:00:00Z',
                    'replyCount': 1,
                    'replies': [
                      {
                        'id': 'c-reply-1',
                        'titleSlug': 'phim-pro-full',
                        'episodeId': 'ep-full-1',
                        'parentId': 'c-parent',
                        'authorName': 'Hoàng Nam',
                        'comment': 'Chuẩn luôn bạn ơi!',
                        'isSpoiler': false,
                        'likeCount': 1,
                        'isLikedByMe': false,
                        'createdAt': '2026-12-20T00:05:00Z',
                        'updatedAt': '2026-12-20T00:05:00Z',
                      },
                    ],
                  },
                  {
                    'id': 'c-spoiler',
                    'titleSlug': 'phim-pro-full',
                    'episodeId': 'ep-full-1',
                    'authorName': 'Tuấn Kiệt',
                    'comment': 'Bí mật cuối phim là trùm cuối chính là chú ruột!',
                    'isSpoiler': true,
                    'likeCount': 2,
                    'isLikedByMe': false,
                    'createdAt': '2026-12-20T00:10:00Z',
                    'updatedAt': '2026-12-20T00:10:00Z',
                  },
                ],
                'page': 1,
                'limit': 30,
                'total': 2,
              });
            }
            if (request.url.path.endsWith('/comments') && request.method == 'POST') {
              postedCommentBody =
                  jsonDecode(request.body) as Map<String, dynamic>;
              return _jsonResponse({
                'comment': {
                  'id': 'c-reply-new',
                  'titleSlug': 'phim-pro-full',
                  'episodeId': 'ep-full-1',
                  'parentId': postedCommentBody?['parentId'],
                  'authorName': 'protester',
                  'comment': postedCommentBody?['comment'],
                  'isSpoiler': postedCommentBody?['isSpoiler'] == true,
                  'likeCount': 0,
                  'isLikedByMe': false,
                  'createdAt': '2026-12-26T00:00:00Z',
                  'updatedAt': '2026-12-26T00:00:00Z',
                },
                'summary': {'count': 3, 'ratedCount': 0},
              });
            }
            return _jsonResponse({});
          }),
        );

        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: inMemoryDatabasePath,
        );
        final shortsRepo = ShortsRepository(apiClient: apiClient, authSession: auth);
        final catalogRepo = CatalogRepository(
          apiClient: apiClient,
          localDb: localDb,
          activeProfileIdProvider: () => 'default',
          authSession: auth,
        );
        final playbackRepo = PlaybackRepository(
          apiClient: apiClient,
          authSession: auth,
          localDb: localDb,
          activeProfileIdProvider: () => 'default',
        );
        final reviewRepo = ReviewRepository(apiClient: apiClient, authSession: auth);
        final settingsRepo = SettingsRepository(localDb: localDb);

        late _TrackingPlayerEngine engine;
        final activeSignal = ValueNotifier<bool>(true);
        addTearDown(activeSignal.dispose);

        String? navigatedWatchUri;
        final router = GoRouter(
          initialLocation: '/shorts',
          routes: [
            GoRoute(
              path: '/shorts',
              builder: (_, _) => Scaffold(
                body: ShortsScreen(
                  shortsRepository: shortsRepo,
                  catalogRepository: catalogRepo,
                  playbackRepository: playbackRepo,
                  reviewRepository: reviewRepo,
                  authSession: auth,
                  playerEngineFactory: () => engine = _TrackingPlayerEngine(),
                  settingsRepository: settingsRepo,
                  isTabActiveListenable: activeSignal,
                ),
              ),
            ),
            GoRoute(
              path: '/watch/:slug',
              builder: (_, state) {
                navigatedWatchUri = state.uri.toString();
                return Scaffold(
                  body: Center(child: Text('Watch ${state.uri}')),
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
          ),
        );
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('shorts-feed')), findsOneWidget);
        expect(find.text('Phim Pro Toàn Tập'), findsOneWidget);

        // Keyboard L toggles Like.
        await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pumpAndSettle();
        expect(likeRequests, 1);
        expect(find.text('6'), findsOneWidget);

        // Keyboard H toggles Clean Mode on and off.
        await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
        await tester.pumpAndSettle();
        expect(find.text('Phim Pro Toàn Tập'), findsNothing);

        await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
        await tester.pumpAndSettle();
        expect(find.text('Phim Pro Toàn Tập'), findsOneWidget);

        // Trigger AI via keyboard V -> fails -> amber error pill renders with "Thử lại".
        await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('Không thể khởi tạo phụ đề và lồng tiếng lúc này.'),
          findsOneWidget,
        );
        expect(find.text('Thử lại'), findsOneWidget);

        // Tap "Thử lại" after recovery -> clears error and shows subtitle.
        failAsr = false;
        await tester.tap(find.text('Thử lại'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('Không thể khởi tạo phụ đề và lồng tiếng lúc này.'),
          findsNothing,
        );
        expect(find.text('Đã khôi phục phụ đề!'), findsOneWidget);

        // Open Comments via keyboard C -> verify threaded replies + spoiler masking.
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pumpAndSettle();

        expect(find.text('Tập này kịch tính quá!'), findsOneWidget);
        expect(find.text('Chuẩn luôn bạn ơi!'), findsOneWidget);
        expect(
          find.text('Bí mật cuối phim là trùm cuối chính là chú ruột!'),
          findsNothing,
        );
        expect(find.text('Nội dung tiết lộ — Chạm để xem'), findsOneWidget);

        // Tap spoiler mask to reveal text.
        await tester.tap(find.text('Nội dung tiết lộ — Chạm để xem'));
        await tester.pumpAndSettle();
        expect(
          find.text('Bí mật cuối phim là trùm cuối chính là chú ruột!'),
          findsOneWidget,
        );

        // Tap "Trả lời" on parent comment -> indicator bar opens -> send spoiler reply.
        await tester.tap(find.text('Trả lời').first);
        await tester.pumpAndSettle();
        expect(find.text('Đang trả lời Lan Anh'), findsOneWidget);

        // Pressing L/H while typing in comment field must NOT toggle like or clean mode.
        final likesBeforeTyping = likeRequests;
        await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
        await tester.pumpAndSettle();
        expect(likeRequests, likesBeforeTyping);

        await tester.tap(find.text('Chứa tiết lộ nội dung (Spoiler)'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'Trả lời có tiết lộ!');
        await tester.tap(find.byTooltip('Gửi bình luận'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pumpAndSettle();

        expect(postedCommentBody?['parentId'], 'c-parent');
        expect(postedCommentBody?['isSpoiler'], isTrue);
        expect(postedCommentBody?['comment'], 'Trả lời có tiết lộ!');
        expect(find.text('Đang trả lời Lan Anh'), findsNothing);
        expect(find.text('Nội dung tiết lộ — Chạm để xem'), findsOneWidget);

        await tester.tap(find.byTooltip('Đóng'));
        await tester.pumpAndSettle();

        // Advance playback position to 42s and tap "Xem bản đầy đủ" -> saves local progress & opens full Watch route.
        engine.emit(
          engine.currentSnapshot.copyWith(
            position: const Duration(seconds: 42),
            duration: const Duration(seconds: 90),
          ),
        );
        await tester.pump();
        expect(find.text('Xem bản đầy đủ'), findsOneWidget);
        await tester.tap(find.text('Xem bản đầy đủ'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pumpAndSettle();

        expect(navigatedWatchUri, '/watch/phim-pro-full?episodeId=ep-full-1');
        final savedResume = await tester.runAsync(
          () => playbackRepo.getLocalResumeSeconds('ep-full-1'),
        );
        expect(savedResume, 42);
      },
    );

    testWidgets(
      'supports Speed selector sheet, Auto-Advance toggle, and Shorts AI options sheet',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 760);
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
              return _jsonResponse({
                'tab': 'drama',
                'page': 1,
                'limit': 12,
                'hasMore': false,
                'items': [
                  _shortJson(shortId: 's-opt-1', episodeId: 'ep-opt-1'),
                ],
              });
            }
            if (request.url.path == '/v1/playback/subtitles/episode/ep-opt-1') {
              return _jsonResponse({
                'subtitles': [
                  {
                    'id': 'sub-vi-opt',
                    'languageCode': 'vi',
                    'label': 'Tiếng Việt',
                    'format': 'vtt',
                    'url': 'https://cdn.example.com/opt-vi.vtt',
                    'isDefault': true,
                  },
                ],
              });
            }
            if (request.url.path == '/v1/playback/ai-dub/cues') {
              return _jsonResponse({
                'cues': [
                  {
                    'index': 0,
                    'startSeconds': 0.0,
                    'endSeconds': 5.0,
                    'text': 'Phụ đề chỉ hiển thị',
                  },
                ],
              });
            }
            return _jsonResponse({});
          }),
        );

        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: inMemoryDatabasePath,
        );
        final settingsRepo = SettingsRepository(localDb: localDb);
        late _TrackingPlayerEngine engine;
        final activeSignal = ValueNotifier<bool>(true);
        addTearDown(activeSignal.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: ShortsScreen(
                shortsRepository: ShortsRepository(apiClient: apiClient, authSession: auth),
                catalogRepository: CatalogRepository(apiClient: apiClient),
                playbackRepository: PlaybackRepository(apiClient: apiClient, authSession: auth),
                reviewRepository: ReviewRepository(apiClient: apiClient, authSession: auth),
                authSession: auth,
                playerEngineFactory: () => engine = _TrackingPlayerEngine(),
                settingsRepository: settingsRepo,
                isTabActiveListenable: activeSignal,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pumpAndSettle();

        // Open Speed selector sheet and choose 1.5x.
        await tester.tap(find.text('Tốc độ'));
        await tester.pumpAndSettle();
        expect(find.text('Tốc độ phát'), findsOneWidget);
        await tester.tap(find.text('1.5x'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
        expect(engine.speedChanges.last, 1.5);
        expect(find.text('1.5x'), findsOneWidget);

        // Toggle Auto-Advance on action rail.
        await tester.tap(find.text('Tự chuyển'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
        expect(settingsRepo.current.shortsAutoAdvance, isTrue);

        // Open Shorts AI options sheet via corner tune button and choose Chỉ phụ đề + Nam Trầm Ấm.
        await tester.tap(find.byTooltip('Tùy chọn phụ đề'));
        await tester.pumpAndSettle();
        expect(find.text('Phụ đề & Lồng tiếng'), findsOneWidget);
        await tester.tap(find.text('Chỉ phụ đề'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Nam Trầm Ấm'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
        expect(settingsRepo.current.aiDubVoice, 'male');

        await tester.tap(find.byTooltip('Đóng'));
        await tester.pumpAndSettle();
        expect(find.text('Phụ đề chỉ hiển thị'), findsOneWidget);
      },
    );
  });
}
