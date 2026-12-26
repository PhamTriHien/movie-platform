import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/auth_repository.dart';
import 'package:movie_client_app/data/repositories/billing_repository.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/coin_repository.dart';
import 'package:movie_client_app/data/repositories/commercial_repository.dart';
import 'package:movie_client_app/data/repositories/offline_repository.dart';
import 'package:movie_client_app/data/repositories/playback_repository.dart';
import 'package:movie_client_app/data/repositories/profile_repository.dart';
import 'package:movie_client_app/data/repositories/review_repository.dart';
import 'package:movie_client_app/data/repositories/settings_repository.dart';
import 'package:movie_client_app/data/repositories/user_sync_repository.dart';
import 'package:movie_client_app/data/repositories/watch_party_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/auth_service.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/data/services/realtime_events_service.dart';
import 'package:movie_client_app/data/services/secure_key_value_store.dart';
import 'package:movie_client_app/domain/models/app_settings.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/playback_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/domain/ports/window_control_port.dart';
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/player/app_player_engine.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/core/proxied_image_url.dart';
import 'package:movie_client_app/ui/core/trailer_url_helper.dart';
import 'package:movie_client_app/ui/features/account/account_view_model.dart';
import 'package:movie_client_app/ui/features/library/library_screen.dart';
import 'package:movie_client_app/ui/features/library/library_view_model.dart';
import 'package:movie_client_app/ui/features/plans/plans_screen.dart';
import 'package:movie_client_app/ui/features/search/search_view_model.dart';
import 'package:movie_client_app/ui/features/title_detail/title_detail_screen.dart';
import 'package:movie_client_app/ui/features/title_detail/title_detail_view_model.dart';
import 'package:movie_client_app/ui/features/watch/watch_view_model.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _InMemorySecureStore implements SecureKeyValueStore {
  final Map<String, String> _data = {};

  @override
  Future<void> delete({required String key}) async => _data.remove(key);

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
  _TestAuthSession({this.signedIn = false});

  bool signedIn;
  final String userId = 'user-1';
  bool deleteAccountCalled = false;
  bool signOutCalled = false;

  @override
  String get apiBaseUrl => 'https://api.example.com';

  @override
  String? get currentEmail => signedIn ? 'user@example.com' : null;

  @override
  AuthSession? get currentSession => signedIn
      ? AuthSession(
          accessToken: 'jwt-hardening-token',
          refreshToken: 'refresh-hardening',
          expiresAt: DateTime(2030, 1, 1),
          userId: userId,
          email: 'user@example.com',
        )
      : null;

  @override
  String? get currentUserId => signedIn ? userId : null;

  @override
  bool get isSignedIn => signedIn;

  @override
  bool get pendingPasswordRecovery => false;

  @override
  void clearPendingPasswordRecovery() {}

  @override
  Future<AuthSession> completeOAuthCallback(Uri callbackUri) =>
      throw UnimplementedError();

  @override
  Future<void> deleteAccount() async {
    deleteAccountCalled = true;
    await signOut();
  }

  @override
  Future<Set<String>> fetchEnabledOAuthProviders({
    bool forceRefresh = false,
  }) async =>
      const {'google'};

  @override
  String getDeviceName() => 'Hardening-PC';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-hardening-01';

  @override
  String getPlatformName() => 'windows';

  @override
  Future<String?> getValidAccessToken() async =>
      signedIn ? 'jwt-hardening-token' : null;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> reloadFromStorage() async {}

  @override
  Future<void> resendConfirmationEmail(String email) async {}

  @override
  Future<void> sendPasswordResetEmail(String email) async {}

  @override
  Future<AuthSession> signInWithPassword({
    required String email,
    required String password,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> signOut() async {
    signOutCalled = true;
    signedIn = false;
    notifyListeners();
  }

  @override
  Future<AuthSession?> signUp({
    required String email,
    required String password,
    String? displayName,
  }) =>
      throw UnimplementedError();

  @override
  Future<Uri> startOAuthSignIn(String provider, {String? redirectTo}) =>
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
  Future<void> updateApiBaseUrl(String url) async {}

  @override
  Future<void> updatePassword(String newPassword) async {}
}

class _FakePlayerEngine implements AppPlayerEngine {
  final _controller = StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  final List<String> audioSelections = [];
  final List<double> speedUpdates = [];
  final List<Duration> seekTargets = [];
  final List<PlayerMediaSource> loadedSources = [];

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
    loadedSources.add(source);
    emitSnapshot(
      _snapshot.copyWith(
        status: PlayerStatus.playing,
        position: source.initialPosition,
        duration: const Duration(minutes: 20),
        audioTracks: const [
          AudioTrackOption(id: 'vi', label: 'Tiếng Việt', language: 'vi'),
          AudioTrackOption(id: 'en', label: 'English', language: 'en'),
        ],
        selectedAudioTrackId: 'vi',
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
    seekTargets.add(position);
    emitSnapshot(_snapshot.copyWith(position: position));
  }

  @override
  Future<void> selectAudioTrack(String trackId) async {
    audioSelections.add(trackId);
    emitSnapshot(_snapshot.copyWith(selectedAudioTrackId: trackId));
  }

  @override
  Future<void> selectSubtitle(SubtitleTrack? track) async {}

  @override
  Future<void> addExternalSubtitle(SubtitleTrack track) async {}

  @override
  Future<void> setFitMode(VideoFitMode mode) async {}

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    speedUpdates.add(speed);
    emitSnapshot(_snapshot.copyWith(playbackSpeed: speed));
  }

  @override
  Future<void> setSubtitleDelay(double delaySeconds) async {}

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
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> selectVideoQuality(String qualityId) async {}

  @override
  Stream<PlayerSnapshot> get snapshotStream => _controller.stream;
}

class _FakeWindowControl implements WindowControlPort {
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
      true;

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

  @override
  Future<bool> attachChildProcessToJob(int pid) async => false;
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

  test('resolveDisplayImageUrl handles web proxy, native direct, and invalid URLs', () {
    expect(resolveDisplayImageUrl(null, isWeb: true), isNull);
    expect(resolveDisplayImageUrl('   ', isWeb: true), isNull);
    expect(resolveDisplayImageUrl('/posters/a.jpg', isWeb: true), isNull);
    expect(
      resolveDisplayImageUrl('ftp://cdn.example.com/a.jpg', isWeb: true),
      isNull,
    );

    const externalUrl = 'https://img.example.com/posters/film.jpg?w=400';
    expect(
      resolveDisplayImageUrl(
        externalUrl,
        apiBaseUrl: 'https://api.example.com/',
        isWeb: false,
      ),
      externalUrl,
    );
    expect(
      resolveDisplayImageUrl(
        externalUrl,
        apiBaseUrl: 'https://api.example.com/',
        isWeb: true,
      ),
      'https://api.example.com/v1/catalog/image-proxy?url=${Uri.encodeQueryComponent(externalUrl)}',
    );

    const alreadyProxied =
        'https://api.example.com/v1/catalog/image-proxy?url=abc';
    expect(
      resolveDisplayImageUrl(
        alreadyProxied,
        apiBaseUrl: 'https://api.example.com',
        isWeb: true,
      ),
      alreadyProxied,
    );
  });

  test('extractYouTubeVideoId and resolveTrailerEmbedUrl parse YouTube variants', () {
    expect(
      extractYouTubeVideoId('https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=5s'),
      'dQw4w9WgXcQ',
    );
    expect(
      extractYouTubeVideoId('https://youtu.be/dQw4w9WgXcQ?si=abc'),
      'dQw4w9WgXcQ',
    );
    expect(
      extractYouTubeVideoId('https://www.youtube.com/shorts/abcDEF_123'),
      'abcDEF_123',
    );
    expect(extractYouTubeVideoId('https://example.com/video.mp4'), isNull);
    expect(
      resolveTrailerEmbedUrl('https://youtu.be/dQw4w9WgXcQ'),
      'https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ?autoplay=1&rel=0&playsinline=1&modestbranding=1',
    );
  });

  test('SearchViewModel preserves selectedCategory when combined with year and sort', () async {
    final searchRequests = <Map<String, String>>[];
    final client = MockClient((request) async {
      if (request.url.path == '/v1/catalog/home') {
        return _json({
          'featured': null,
          'rails': const [],
          'genres': const [],
          'countries': const [],
          'sources': const [],
        });
      }
      if (request.url.path == '/v1/search') {
        searchRequests.add(request.url.queryParameters);
        return _json({
          'items': const [],
          'total': 0,
          'page': 1,
          'limit': 20,
        });
      }
      return _json({'message': 'Not found'}, 404);
    });

    final apiClient = ApiClient(
      baseUrl: 'http://localhost:4000',
      httpClient: client,
    );
    final vm = SearchViewModel(
      catalogRepository: CatalogRepository(apiClient: apiClient),
    );
    addTearDown(vm.dispose);

    vm.setCategoryFilter('theaters');
    vm.setYearFilter(2026);
    vm.setSort('rating');
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(searchRequests, isNotEmpty);
    final last = searchRequests.last;
    expect(last['category'], 'theaters');
    expect(last['year'], '2026');
    expect(last['sort'], 'rating');
  });

  testWidgets('LibraryScreen and LibraryViewModel display watch history including completed items', (tester) async {
    late Directory tempDir;
    late LocalOfflineDb localDb;
    late CatalogRepository catalogRepo;
    late OfflineRepository offlineRepo;
    late _TestAuthSession authSession;

    await tester.runAsync(() async {
      tempDir = await Directory.systemTemp.createTemp('lib_history_test_');
      localDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(tempDir.path, 'library_history.db'),
      );

      await localDb.upsertWatchProgress(
        ContinueWatchingItem(
          episodeId: 'ep-done',
          titleId: 'title-done',
          titleSlug: 'phim-da-xem',
          episodeSlug: 'full',
          title: 'Phim Đã Xem Xong',
          episodeTitle: 'Full',
          positionSeconds: 5900,
          durationSeconds: 6000,
          completed: true,
          updatedAt: DateTime.utc(2026, 4, 2, 12, 0),
        ),
      );
      await localDb.upsertWatchProgress(
        ContinueWatchingItem(
          episodeId: 'ep-wip',
          titleId: 'title-wip',
          titleSlug: 'phim-dang-xem',
          episodeSlug: 'tap-1',
          title: 'Phim Đang Xem',
          episodeTitle: 'Tập 1',
          positionSeconds: 300,
          durationSeconds: 1800,
          completed: false,
          updatedAt: DateTime.utc(2026, 4, 1, 12, 0),
        ),
      );

      authSession = _TestAuthSession(signedIn: false);
      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: MockClient((_) async => _json(const [])),
      );
      catalogRepo = CatalogRepository(
        apiClient: apiClient,
        localDb: localDb,
        authSession: authSession,
      );
      offlineRepo = OfflineRepository(
        apiClient: apiClient,
        authSession: authSession,
        localDb: localDb,
        desktopVault: DesktopOfflineVault(),
        androidBridge: AndroidMedia3OfflineBridge(),
      );

      final vm = LibraryViewModel(
        catalogRepository: catalogRepo,
        offlineRepository: offlineRepo,
        authSession: authSession,
      );
      await vm.load();
      expect(vm.continueWatching.map((e) => e.episodeId), ['ep-wip']);
      expect(vm.watchHistory.map((e) => e.episodeId), ['ep-done', 'ep-wip']);
      vm.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: LibraryScreen(
          catalogRepository: catalogRepo,
          offlineRepository: offlineRepo,
          authSession: authSession,
        ),
      ),
    );
    for (var i = 0; i < 60 && find.text('Phim Đang Xem').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }

    expect(find.text('Lịch sử đã xem'), findsOneWidget);
    await tester.tap(find.text('Lịch sử đã xem'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text('Phim Đã Xem Xong'), findsOneWidget);
    expect(find.text('Đã xem xong'), findsOneWidget);
    expect(find.text('Xem lại'), findsOneWidget);
    expect(find.text('Phim Đang Xem'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(() async {
      await localDb.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });
  });

  testWidgets('TitleDetailViewModel and TitleDetailScreen toggle upcoming reminder', (tester) async {
    late Directory tempDir;
    late LocalOfflineDb localDb;
    late CatalogRepository catalogRepo;
    late OfflineRepository offlineRepo;
    late ReviewRepository reviewRepo;
    late CommercialRepository commercialRepo;
    late _TestAuthSession authSession;
    late TitleDetailViewModel vm;
    final methodCalls = <String>[];
    var reminderSaved = false;

    await tester.runAsync(() async {
      tempDir = await Directory.systemTemp.createTemp('reminder_test_');
      localDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(tempDir.path, 'reminder.db'),
      );

      final mockClient = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/titles/anh-trang-moi') {
          return _json({
            'id': 'title-upcoming-1',
            'slug': 'anh-trang-moi',
            'type': 'movie',
            'title': 'Ánh Trăng Mới',
            'status': 'upcoming',
            'statusLabel': 'Sắp chiếu',
            'isUpcoming': true,
            'releaseDate': '2026-08-21',
            'releaseLabel': 'Tháng 08/2026',
            'trailerUrl': 'https://youtu.be/dQw4w9WgXcQ',
            'genres': const [],
            'seasons': const [],
            'episodes': const [],
          });
        }
        if (path == '/v1/reviews/anh-trang-moi') {
          return _json({
            'titleSlug': 'anh-trang-moi',
            'userSummary': {
              'averageRating': 0,
              'totalReviews': 0,
              'distribution': {'5': 0, '4': 0, '3': 0, '2': 0, '1': 0},
            },
            'myReview': null,
            'externalRatings': const [],
            'reviews': const [],
            'total': 0,
          });
        }
        if (path == '/v1/notifications/reminders') {
          return _json({
            'items': reminderSaved
                ? [
                    {
                      'id': 'rem-1',
                      'titleSlug': 'anh-trang-moi',
                      'titleName': 'Ánh Trăng Mới',
                      'reminderType': 'upcoming_premiere',
                      'createdAt': '2026-04-01T00:00:00.000Z',
                    }
                  ]
                : const [],
          });
        }
        if (path == '/v1/notifications/reminders/anh-trang-moi') {
          methodCalls.add(request.method);
          if (request.method == 'PUT') {
            reminderSaved = true;
            return _json({
              'id': 'rem-1',
              'titleSlug': 'anh-trang-moi',
              'titleName': 'Ánh Trăng Mới',
              'reminderType': 'upcoming_premiere',
              'createdAt': '2026-04-01T00:00:00.000Z',
            });
          }
          if (request.method == 'DELETE') {
            reminderSaved = false;
            return _json({'deleted': true});
          }
        }
        return _json({'message': 'Not found'}, 404);
      });

      authSession = _TestAuthSession(signedIn: false);
      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: mockClient,
      );
      catalogRepo = CatalogRepository(
        apiClient: apiClient,
        localDb: localDb,
        authSession: authSession,
      );
      offlineRepo = OfflineRepository(
        apiClient: apiClient,
        authSession: authSession,
        localDb: localDb,
        desktopVault: DesktopOfflineVault(),
        androidBridge: AndroidMedia3OfflineBridge(),
      );
      reviewRepo = ReviewRepository(
        apiClient: apiClient,
        authSession: authSession,
      );
      commercialRepo = CommercialRepository(
        apiClient: apiClient,
        authSession: authSession,
      );

      vm = TitleDetailViewModel(
        slug: 'anh-trang-moi',
        catalogRepository: catalogRepo,
        offlineRepository: offlineRepo,
        authSession: authSession,
        reviewRepository: reviewRepo,
        commercialRepository: commercialRepo,
      );
      await vm.load();
      expect(vm.supportsReminder, isTrue);
      expect(vm.hasReminder, isFalse);

      expect(await vm.toggleReminder(), isNull);
      expect(vm.hasReminder, isTrue);
      expect(methodCalls, ['PUT']);
      vm.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: TitleDetailScreen(
          slug: 'anh-trang-moi',
          catalogRepository: catalogRepo,
          offlineRepository: offlineRepo,
          reviewRepository: reviewRepo,
          authSession: authSession,
          commercialRepository: commercialRepo,
        ),
      ),
    );
    for (var i = 0;
        i < 60 && find.text('Đã bật nhắc lịch').evaluate().isEmpty;
        i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }

    expect(find.text('Đã bật nhắc lịch'), findsAtLeastNWidgets(1));
    await tester.tap(find.text('Đã bật nhắc lịch').first);
    await tester.pump();
    for (var i = 0;
        i < 40 && find.text('Nhắc lịch công chiếu').evaluate().isEmpty;
        i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }

    expect(find.text('Nhắc lịch công chiếu'), findsAtLeastNWidgets(1));
    expect(methodCalls, ['PUT', 'DELETE']);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(() async {
      await localDb.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });
  });

  test('WatchViewModel handles Skip Outro, audio track selection, and Watch Party remote sync', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final capturedUriCompleter = Completer<Uri>();
    final guestSocketCompleter = Completer<WebSocket>();
    var connectionCount = 0;

    final serverSub = server.listen((HttpRequest request) async {
      if (!WebSocketTransformer.isUpgradeRequest(request)) {
        request.response.statusCode = 404;
        await request.response.close();
        return;
      }
      connectionCount++;
      if (!capturedUriCompleter.isCompleted && connectionCount == 1) {
        capturedUriCompleter.complete(request.uri);
      }
      final ws = await WebSocketTransformer.upgrade(request);
      if (connectionCount == 1) {
        ws.add(jsonEncode({
          'type': 'room_snapshot',
          'selfIsHost': true,
          'room': {
            'code': 'ROOM99',
            'titleSlug': 'test-series',
            'titleName': 'Phim Bộ Test',
            'hostName': 'Host',
            'hostToken': 'secret-host-tok',
            'state': {
              'episodeId': 'ep-1',
              'playing': true,
              'positionSeconds': 0,
              'playbackRate': 1.0,
            },
            'participants': const [],
            'messages': const [],
          },
        }));
      } else if (!guestSocketCompleter.isCompleted) {
        guestSocketCompleter.complete(ws);
        ws.add(jsonEncode({
          'type': 'room_snapshot',
          'selfIsHost': false,
          'room': {
            'code': 'ROOM99',
            'titleSlug': 'test-series',
            'titleName': 'Phim Bộ Test',
            'hostName': 'Host',
            'state': {
              'episodeId': 'ep-1',
              'playing': true,
              'positionSeconds': 0,
              'playbackRate': 1.0,
            },
            'participants': const [],
            'messages': const [],
          },
        }));
      }
    });

    final tempDir = await Directory.systemTemp.createTemp('watch_hardening_');
    final localDb = LocalOfflineDb(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: p.join(tempDir.path, 'watch.db'),
    );
    final hostEngine = _FakePlayerEngine();
    final guestEngine = _FakePlayerEngine();

    addTearDown(() async {
      await serverSub.cancel();
      await server.close(force: true);
      await localDb.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final mockClient = MockClient((request) async {
      final path = request.url.path;
      if (path == '/v1/catalog/titles/test-series') {
        return _json({
          'id': 'title-1',
          'slug': 'test-series',
          'type': 'series',
          'title': 'Phim Bộ Test',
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
        });
      }
      if (path == '/v1/playback/session' && request.method == 'POST') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final epId = body['episodeId'] as String;
        return _json({
          'sessionId': 'sess-$epId',
          'episodeId': epId,
          'streamType': 'hls',
          'manifestUrl': 'https://cdn.example.com/$epId/index.m3u8',
          'directManifestUrl': 'https://cdn.example.com/$epId/index.m3u8',
          'maxResolution': '1080p',
          'resumePositionSeconds': 0,
          'subtitles': const [],
          'skipMarkers': {
            'introStartSeconds': 5,
            'introEndSeconds': 90,
            'outroStartSeconds': 1100,
          },
          'expiresAt': '2030-01-01T00:00:00.000Z',
          'activeSourceId': 'src-main',
          'sources': [
            {
              'id': 'src-main',
              'label': 'Chính',
              'serverName': 'S1',
              'streamType': 'hls',
              'manifestUrl': 'https://cdn.example.com/$epId/index.m3u8',
              'directManifestUrl': 'https://cdn.example.com/$epId/index.m3u8',
              'isDefault': true,
            },
          ],
        });
      }
      if (path.startsWith('/v1/playback/session/') &&
          request.method == 'DELETE') {
        return _json({'ok': true});
      }
      if (path == '/v1/watch-party/rooms' && request.method == 'POST') {
        return _json({
          'code': 'ROOM99',
          'titleSlug': 'test-series',
          'titleName': 'Phim Bộ Test',
          'hostName': 'Host',
          'hostToken': 'secret-host-tok',
          'state': {
            'episodeId': 'ep-1',
            'playing': true,
            'positionSeconds': 0,
            'playbackRate': 1.0,
          },
          'participants': const [],
          'messages': const [],
        });
      }
      if (path == '/v1/watch-party/rooms/ROOM99' && request.method == 'GET') {
        return _json({
          'code': 'ROOM99',
          'titleSlug': 'test-series',
          'titleName': 'Phim Bộ Test',
          'hostName': 'Host',
          'state': {
            'episodeId': 'ep-1',
            'playing': true,
            'positionSeconds': 0,
            'playbackRate': 1.0,
          },
          'participants': const [],
          'messages': const [],
        });
      }
      return _json({'message': 'Not found'}, 404);
    });

    final baseUrl = 'http://127.0.0.1:${server.port}';
    final apiClient = ApiClient(baseUrl: baseUrl, httpClient: mockClient);
    final authSession = _TestAuthSession(signedIn: true);
    final catalogRepo = CatalogRepository(
      apiClient: apiClient,
      localDb: localDb,
      authSession: authSession,
    );
    final playbackRepo = PlaybackRepository(
      apiClient: apiClient,
      authSession: authSession,
      localDb: localDb,
    );
    final offlineRepo = OfflineRepository(
      apiClient: apiClient,
      authSession: authSession,
      localDb: localDb,
      desktopVault: DesktopOfflineVault(),
      androidBridge: AndroidMedia3OfflineBridge(),
    );

    final hostPartyRepo = WatchPartyRepository(apiClient: apiClient);
    final hostVm = WatchViewModel(
      slug: 'test-series',
      catalogRepository: catalogRepo,
      playbackRepository: playbackRepo,
      offlineRepository: offlineRepo,
      authSession: authSession,
      windowControl: _FakeWindowControl(),
      playerEngine: hostEngine,
      watchPartyRepository: hostPartyRepo,
    );
    await hostVm.initialize();

    expect(hostVm.isInOutroWindow, isFalse);
    hostEngine.emitSnapshot(
      hostEngine.currentSnapshot.copyWith(position: const Duration(seconds: 1105)),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(hostVm.isInOutroWindow, isTrue);

    await hostVm.selectAudioTrack('en');
    expect(hostEngine.audioSelections, ['en']);
    expect(hostVm.selectedAudioTrackId, 'en');

    await hostVm.createWatchParty(hostName: 'Host');
    final hostWsUri = await capturedUriCompleter.future.timeout(
      const Duration(seconds: 3),
    );
    expect(hostWsUri.queryParameters['role'], 'host');
    expect(hostWsUri.queryParameters['hostToken'], 'secret-host-tok');

    final guestPartyRepo = WatchPartyRepository(apiClient: apiClient);
    final guestVm = WatchViewModel(
      slug: 'test-series',
      catalogRepository: catalogRepo,
      playbackRepository: playbackRepo,
      offlineRepository: offlineRepo,
      authSession: authSession,
      windowControl: _FakeWindowControl(),
      playerEngine: guestEngine,
      watchPartyRepository: guestPartyRepo,
    );
    await guestVm.initialize();
    await guestVm.joinWatchParty(code: 'ROOM99', guestName: 'Guest');

    final guestWs = await guestSocketCompleter.future.timeout(
      const Duration(seconds: 3),
    );
    guestWs.add(jsonEncode({
      'type': 'state_sync',
      'state': {
        'episodeId': 'ep-2',
        'playing': true,
        'positionSeconds': 45,
        'playbackRate': 1.5,
      },
    }));

    for (var i = 0; i < 30 && guestVm.currentEpisode?.id != 'ep-2'; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(guestVm.currentEpisode?.id, 'ep-2');
    expect(guestEngine.speedUpdates, contains(1.5));
    expect(guestEngine.seekTargets, contains(const Duration(seconds: 45)));

    hostVm.dispose();
    guestVm.dispose();
  });

  test('AccountViewModel and AuthRepository handle profile edit and account deletion', () async {
    final tempDir = await Directory.systemTemp.createTemp('account_hardening_');
    final localDb = LocalOfflineDb(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: p.join(tempDir.path, 'account.db'),
    );
    addTearDown(() async {
      await localDb.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final deletePayloads = <Map<String, dynamic>>[];
    final secureStore = _InMemorySecureStore();
    final mockClient = MockClient((request) async {
      if (request.url.path == '/v1/auth/me' && request.method == 'DELETE') {
        deletePayloads.add(jsonDecode(request.body) as Map<String, dynamic>);
        return _json({'deleted': true});
      }
      return _json({});
    });

    final authService = AuthService(
      secureStorage: secureStore,
      httpClient: mockClient,
    );
    final apiClient = ApiClient(
      baseUrl: 'http://localhost:4000',
      httpClient: mockClient,
    );
    final authRepo = AuthRepository(
      authService: authService,
      secureStore: secureStore,
      defaultApiBaseUrl: 'http://localhost:4000',
      apiClient: apiClient,
    );
    await authRepo.deleteAccount();
    expect(deletePayloads, [
      {'confirm': true},
    ]);

    final authSession = _TestAuthSession(signedIn: true);
    final profileRepo = ProfileRepository(
      localDb: localDb,
      secureStore: secureStore,
      apiClient: apiClient,
      authSession: authSession,
    );
    await profileRepo.load();
    final settingsRepo = SettingsRepository(
      localDb: localDb,
      apiClient: apiClient,
      authSession: authSession,
    );
    await settingsRepo.load();
    final coinRepo = CoinRepository(
      apiClient: apiClient,
      authSession: authSession,
    );
    final userSyncRepo = UserSyncRepository(
      apiClient: apiClient,
      authSession: authSession,
      localDb: localDb,
      secureStore: secureStore,
      profileRepository: profileRepo,
      settingsRepository: settingsRepo,
      coinRepository: coinRepo,
    );
    final billingRepo = BillingRepository(
      apiClient: apiClient,
      authSession: authSession,
    );

    final accountVm = AccountViewModel(
      authSession: authSession,
      billingRepository: billingRepo,
      settingsRepository: settingsRepo,
      profileRepository: profileRepo,
      coinRepository: coinRepo,
      userSyncRepository: userSyncRepo,
    );

    final createdErr = await accountVm.createViewerProfile(
      name: 'Gia đình',
      isKids: false,
      avatarColorHex: 0xFFEAB308,
    );
    expect(createdErr, isNull);
    final createdProfile = profileRepo.activeProfile;
    expect(createdProfile.name, 'Gia đình');

    final updateErr = await accountVm.updateViewerProfile(
      createdProfile,
      name: 'Bé Na',
      isKids: true,
      avatarColorHex: 0xFF38BDF8,
    );
    expect(updateErr, isNull);
    expect(profileRepo.activeProfile.name, 'Bé Na');
    expect(profileRepo.activeProfile.isKids, isTrue);
    expect(profileRepo.activeProfile.avatarColorHex, 0xFF38BDF8);

    final deleteErr = await accountVm.deleteAccount();
    expect(deleteErr, isNull);
    expect(authSession.deleteAccountCalled, isTrue);
    expect(authSession.signOutCalled, isTrue);
    expect(authSession.isSignedIn, isFalse);

    accountVm.dispose();
    billingRepo.dispose();
  });

  testWidgets('PlansScreen renders confirmation banner on PayOS return status', (tester) async {
    final mockClient = MockClient((request) async {
      if (request.url.path == '/v1/billing/plans') {
        return _json([
          {
            'id': 'plan-free',
            'code': 'free',
            'name': 'Miễn phí',
            'priceVnd': 0,
            'billingCycleDays': 30,
            'maxConcurrentStreams': 1,
            'maxResolution': '720p',
            'allowOfflineDownload': false,
            'maxOfflineDownloads': 0,
          },
        ]);
      }
      return _json({});
    });
    final authSession = _TestAuthSession(signedIn: false);
    final apiClient = ApiClient(
      baseUrl: 'http://localhost:4000',
      httpClient: mockClient,
    );
    final billingRepo = BillingRepository(
      apiClient: apiClient,
      authSession: authSession,
    );
    addTearDown(billingRepo.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: PlansScreen(
          billingRepository: billingRepo,
          authSession: authSession,
          initialPaymentStatus: 'success',
        ),
      ),
    );
    for (var i = 0;
        i < 40 &&
            find
                .text(
                  'Thanh toán đã được ghi nhận! Trạng thái gói của bạn đang được cập nhật.',
                )
                .evaluate()
                .isEmpty;
        i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }

    expect(
      find.text(
        'Thanh toán đã được ghi nhận! Trạng thái gói của bạn đang được cập nhật.',
      ),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('AppSettings.toJson explicitly preserves null keys for quiet hours and optional tracks', () {
    const configured = AppSettings(
      quietHoursStartHour: 22,
      quietHoursEndHour: 7,
      preferredAudioLanguage: 'vi',
      preferredSubtitleLanguage: 'en',
      aiDubVoice: 'tram_am',
    );
    final cleared = configured.copyWith(clearQuietHours: true);
    final clearedJson = cleared.toJson();
    expect(clearedJson.containsKey('quietHoursStartHour'), isTrue);
    expect(clearedJson['quietHoursStartHour'], isNull);
    expect(clearedJson.containsKey('quietHoursEndHour'), isTrue);
    expect(clearedJson['quietHoursEndHour'], isNull);

    final defaultsJson = const AppSettings().toJson();
    for (final key in const [
      'quietHoursStartHour',
      'quietHoursEndHour',
      'preferredAudioLanguage',
      'preferredSubtitleLanguage',
      'aiDubVoice',
    ]) {
      expect(defaultsJson.containsKey(key), isTrue);
      expect(defaultsJson[key], isNull);
    }
  });

  test('Wave 2 repositories: remote commandId, profile moments, watchHistoryPaused sync, backup sync, push APIs & AuthRepository ApiClient reuse', () async {
    final tempDir = await Directory.systemTemp.createTemp('wave2_repo_hardening_');
    final localDb = LocalOfflineDb(
      databaseFactoryOverride: databaseFactoryFfi,
      databasePathOverride: p.join(tempDir.path, 'wave2.db'),
    );
    addTearDown(() async {
      await localDb.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final capturedRequests = <({String method, String path, String? query, Map<String, dynamic>? body})>[];
    final mockClient = MockClient((request) async {
      Map<String, dynamic>? body;
      if (request.body.trim().isNotEmpty) {
        final decoded = jsonDecode(request.body);
        if (decoded is Map) body = Map<String, dynamic>.from(decoded);
      }
      capturedRequests.add((
        method: request.method,
        path: request.url.path,
        query: request.url.query.isEmpty ? null : request.url.query,
        body: body,
      ));
      if (request.url.path.endsWith('/remote-command')) {
        return _json({
          'commandId': 'cmd-uuid-99',
          'deviceId': 'tv-1',
          'command': 'pause',
          'delivered': 1,
        });
      }
      if (request.url.path == '/v1/notifications/push-config') {
        return _json({
          'enabled': true,
          'publicKey': 'BEl-test-vapid-key',
          'subject': 'mailto:ops@movie.local',
        });
      }
      if (request.url.path == '/v1/activity/sync/bootstrap') {
        return _json({
          'syncedAt': '2026-12-26T20:00:00.000Z',
          'profiles': const [],
          'watchProgress': const [],
          'watchlist': const [],
          'collections': const [],
        });
      }
      return _json({'ok': true});
    });

    final apiClient = ApiClient(
      baseUrl: 'https://api.example.com',
      httpClient: mockClient,
    );
    final authSession = _TestAuthSession(signedIn: true);
    final secureStore = _InMemorySecureStore();

    // 1. RemoteControlCommand & PlaybackRepository commandId + active profile moments
    final parsedCmd = RemoteControlCommand.fromJson({
      'commandId': 'cmd-from-sse',
      'command': 'seek',
      'value': 120,
    });
    expect(parsedCmd.commandId, 'cmd-from-sse');
    expect(parsedCmd.toJson()['commandId'], 'cmd-from-sse');

    var activeProfile = 'default';
    final playbackRepo = PlaybackRepository(
      apiClient: apiClient,
      authSession: authSession,
      localDb: localDb,
      activeProfileIdProvider: () => activeProfile,
    );
    addTearDown(playbackRepo.dispose);
    final remoteRes = await playbackRepo.sendRemoteCommand(
      deviceId: 'tv-1',
      command: 'pause',
    );
    expect(remoteRes.delivered, 1);
    expect(remoteRes.commandId, 'cmd-uuid-99');

    final thumbFile = File(p.join(tempDir.path, 'moment_signout.png'));
    await thumbFile.writeAsBytes(const [137, 80, 78, 71]);
    await playbackRepo.saveTimestampMoment(
      TimestampMoment(
        id: 'm-default',
        episodeId: 'ep-1',
        titleSlug: 'film-1',
        titleName: 'Film 1',
        positionSeconds: 45,
        thumbnailPath: thumbFile.path,
        createdAt: DateTime.utc(2026, 12, 26, 15, 0),
      ),
    );
    activeProfile = 'kids';
    expect(await playbackRepo.listTimestampMoments(), isEmpty);
    activeProfile = 'default';
    expect(
      await playbackRepo.getTimestampMomentThumbnailPath('m-default'),
      thumbFile.path,
    );

    // 2. CatalogRepository.setWatchHistoryPaused updates settingsUpdatedAtKey & pushes PUT /v1/activity/settings
    final catalogRepo = CatalogRepository(
      apiClient: apiClient,
      localDb: localDb,
      activeProfileIdProvider: () => 'default',
      authSession: authSession,
    );
    await catalogRepo.setWatchHistoryPaused(true);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(
      await localDb.getSetting(SettingsRepository.settingsUpdatedAtKey),
      isNotNull,
    );
    final pausedPut = capturedRequests.firstWhere(
      (r) => r.method == 'PUT' && r.path == '/v1/activity/settings',
    );
    expect(
      (pausedPut.body?['watchHistoryPausedByProfile'] as Map)['default'],
      isTrue,
    );

    // 3. CommercialRepository Web Push APIs
    final commercialRepo = CommercialRepository(
      apiClient: apiClient,
      authSession: authSession,
    );
    final pushCfg = await commercialRepo.fetchPushConfig();
    expect(pushCfg.enabled, isTrue);
    expect(pushCfg.publicKey, 'BEl-test-vapid-key');
    expect(pushCfg.subject, 'mailto:ops@movie.local');
    await commercialRepo.savePushSubscription(
      endpoint: 'https://push.example.org/sub/1',
      p256dh: 'p256dh-key',
      auth: 'auth-secret',
      userAgent: 'TestUA/1.0',
    );
    final pushPost = capturedRequests.firstWhere(
      (r) => r.method == 'POST' && r.path == '/v1/notifications/push-subscription',
    );
    expect(pushPost.body?['endpoint'], 'https://push.example.org/sub/1');
    expect((pushPost.body?['keys'] as Map)['p256dh'], 'p256dh-key');
    await commercialRepo.deletePushSubscription('https://push.example.org/sub/1');
    expect(
      capturedRequests.any(
        (r) =>
            r.method == 'DELETE' &&
            r.path == '/v1/notifications/push-subscription',
      ),
      isTrue,
    );

    // 4. UserSyncRepository importUserBackupJson triggers cloud sync & signOut cleans PNG artifacts
    final profileRepo = ProfileRepository(
      localDb: localDb,
      secureStore: secureStore,
      apiClient: apiClient,
      authSession: authSession,
    );
    await profileRepo.load();
    final settingsRepo = SettingsRepository(
      localDb: localDb,
      apiClient: apiClient,
      authSession: authSession,
    );
    await settingsRepo.load();
    final coinRepo = CoinRepository(
      apiClient: apiClient,
      authSession: authSession,
    );
    var clearArtifactsCallbackCalled = false;
    final userSyncRepo = UserSyncRepository(
      apiClient: apiClient,
      authSession: authSession,
      localDb: localDb,
      secureStore: secureStore,
      profileRepository: profileRepo,
      settingsRepository: settingsRepo,
      coinRepository: coinRepo,
      onClearLocalArtifacts: () async {
        clearArtifactsCallbackCalled = true;
      },
    );
    settingsRepo.attachOnBackupImported(
      () => userSyncRepo.syncNow(forceResync: true),
    );

    await userSyncRepo.importUserBackupJson(
      jsonEncode({
        'version': 2,
        'settings': {'playbackSpeed': 1.75},
      }),
    );
    await userSyncRepo.inFlightSync;
    expect(
      capturedRequests.any(
        (r) => r.method == 'POST' && r.path == '/v1/activity/sync/bootstrap',
      ),
      isTrue,
    );

    await userSyncRepo.clearLocalUserDataOnSignOut();
    expect(clearArtifactsCallbackCalled, isTrue);
    expect(await thumbFile.exists(), isFalse);
    expect(await localDb.listTimestampMoments(), isEmpty);

    // 5. AuthRepository.attachApiClient reuses shared ApiClient
    final authService = AuthService(secureStorage: secureStore, httpClient: mockClient);
    final authRepo = AuthRepository(
      authService: authService,
      secureStore: secureStore,
      defaultApiBaseUrl: 'https://api.example.com',
    );
    addTearDown(authRepo.dispose);
    authRepo.attachApiClient(apiClient);
    await authRepo.deleteAccount();
    expect(
      capturedRequests.any((r) => r.method == 'DELETE' && r.path == '/v1/auth/me'),
      isTrue,
    );
  });

  test('RealtimeEventsService avoids access_token URL fallback, guards dead connections, and aborts in-flight connects', () async {
    // 1. IO fallback when /v1/events/ticket fails: uses Authorization header, NEVER ?access_token=
    final ioRequests = <http.BaseRequest>[];
    var failFirstStream = true;
    final ioClient = MockClient.streaming((request, _) async {
      if (request.url.path == '/v1/events/ticket') {
        return http.StreamedResponse(const Stream<List<int>>.empty(), 404);
      }
      if (request.url.path == '/v1/events/stream') {
        ioRequests.add(request);
        if (failFirstStream) {
          failFirstStream = false;
          return http.StreamedResponse(const Stream<List<int>>.empty(), 500);
        }
        final controller = StreamController<List<int>>();
        controller.add(utf8.encode('event: connected\ndata: {"ok":true}\n\n'));
        return http.StreamedResponse(
          controller.stream,
          200,
          headers: const {'content-type': 'text/event-stream'},
        );
      }
      return http.StreamedResponse(const Stream<List<int>>.empty(), 404);
    });

    final authSession = _TestAuthSession(signedIn: true);
    final ioService = RealtimeEventsService(
      authSession: authSession,
      enableRealtimeEvents: true,
      httpClientFactory: () => ioClient,
      isWebOverride: false,
    );
    addTearDown(ioService.dispose);

    ioService.start();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(ioRequests, hasLength(1));
    expect(ioRequests.first.url.queryParameters.containsKey('access_token'), isFalse);
    expect(ioRequests.first.headers['Authorization'], 'Bearer jwt-hardening-token');
    expect(ioService.isConnected, isFalse);

    // Dead-connection guard: auth listener notification MUST trigger reconnect instead of being blocked by dead _connection
    authSession.notifyListeners();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(ioRequests.length, greaterThanOrEqualTo(2));
    expect(ioService.isConnected, isTrue);

    // 2. Web mode when /v1/events/ticket fails: NEVER opens /v1/events/stream with JWT query param
    var webStreamOpened = false;
    var webTicketAttempts = 0;
    final webClient = MockClient.streaming((request, _) async {
      if (request.url.path == '/v1/events/ticket') {
        webTicketAttempts += 1;
        return http.StreamedResponse(const Stream<List<int>>.empty(), 503);
      }
      if (request.url.path == '/v1/events/stream') {
        webStreamOpened = true;
      }
      return http.StreamedResponse(const Stream<List<int>>.empty(), 404);
    });
    final webService = RealtimeEventsService(
      authSession: authSession,
      enableRealtimeEvents: true,
      httpClientFactory: () => webClient,
      isWebOverride: true,
    );
    addTearDown(webService.dispose);

    webService.start();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(webTicketAttempts, greaterThanOrEqualTo(1));
    expect(webStreamOpened, isFalse);

    // 3. In-flight client.send(request) abort closes client immediately when stop() is called
    var abortClosed = false;
    final hangingCompleter = Completer<http.StreamedResponse>();
    final abortClient = _AbortableMockHttpClient(
      onSend: (request) {
        if (request.url.path == '/v1/events/ticket') {
          return Future.value(
            http.StreamedResponse(
              Stream<List<int>>.value(
                utf8.encode(jsonEncode({'ticket': 'hang-ticket'})),
              ),
              200,
            ),
          );
        }
        return hangingCompleter.future;
      },
      onClose: () {
        abortClosed = true;
        if (!hangingCompleter.isCompleted) {
          hangingCompleter.completeError(StateError('aborted'));
        }
      },
    );
    final abortService = RealtimeEventsService(
      authSession: authSession,
      enableRealtimeEvents: true,
      httpClientFactory: () => abortClient,
      isWebOverride: false,
    );
    addTearDown(abortService.dispose);
    abortService.start();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    await abortService.stop();
    expect(abortClosed, isTrue);
  });
}

class _AbortableMockHttpClient extends http.BaseClient {
  _AbortableMockHttpClient({
    required this.onSend,
    required this.onClose,
  });

  final Future<http.StreamedResponse> Function(http.BaseRequest request) onSend;
  final VoidCallback onClose;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => onSend(request);

  @override
  void close() {
    onClose();
    super.close();
  }
}
