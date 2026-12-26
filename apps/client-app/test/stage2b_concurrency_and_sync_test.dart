import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/core/user_activity_bus.dart';
import 'package:movie_client_app/data/repositories/auth_repository.dart';
import 'package:movie_client_app/data/repositories/billing_repository.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/coin_repository.dart';
import 'package:movie_client_app/data/repositories/offline_repository.dart';
import 'package:movie_client_app/data/repositories/playback_repository.dart';
import 'package:movie_client_app/data/repositories/profile_repository.dart';
import 'package:movie_client_app/data/repositories/review_repository.dart';
import 'package:movie_client_app/data/repositories/settings_repository.dart';
import 'package:movie_client_app/data/repositories/user_sync_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/auth_service.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/data/services/secure_key_value_store_interface.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/models/viewer_profile.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/domain/ports/window_control_port.dart';
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/player/ai_dubbing_engine.dart';
import 'package:movie_client_app/player/app_player_engine.dart';
import 'package:movie_client_app/ui/features/account/account_view_model.dart';
import 'package:movie_client_app/ui/features/home/home_view_model.dart';
import 'package:movie_client_app/ui/features/search/search_view_model.dart';
import 'package:movie_client_app/ui/features/title_detail/title_detail_view_model.dart';
import 'package:movie_client_app/ui/features/watch/watch_view_model.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _InMemorySecureStore implements SecureKeyValueStore {
  final Map<String, String> data = <String, String>{};

  @override
  Future<void> delete({required String key}) async {
    data.remove(key);
  }

  @override
  Future<String?> read({required String key}) async => data[key];

  @override
  Future<void> write({required String key, required String? value}) async {
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
  }
}

class _FakeAuthSession extends ChangeNotifier implements AuthSessionPort {
  bool signedIn = true;
  String? userId = 'u-1';
  String? email = 'user@example.com';

  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  AuthSession? get currentSession => signedIn
      ? AuthSession(
          accessToken: 'jwt-token',
          refreshToken: 'refresh-token',
          expiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
          userId: userId ?? '',
          email: email,
        )
      : null;

  @override
  String? get currentEmail => signedIn ? email : null;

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
  Future<void> deleteAccount() async {}

  @override
  Future<Set<String>> fetchEnabledOAuthProviders({bool forceRefresh = false}) async =>
      const {'google'};

  @override
  String getDeviceName() => 'TestDevice';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-stage2b-test';

  @override
  String getPlatformName() => 'windows';

  @override
  Future<String?> getValidAccessToken() async =>
      signedIn ? 'jwt-token' : null;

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

class _FakePlayerEngine implements AppPlayerEngine {
  final _controller = StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  final List<PlayerMediaSource> loadedSources = <PlayerMediaSource>[];

  void emitSnapshot(PlayerSnapshot next) {
    _snapshot = next;
    if (!_controller.isClosed) {
      _controller.add(next);
    }
  }

  @override
  Future<void> addExternalSubtitle(SubtitleTrack track) async {}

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
        duration: const Duration(minutes: 40),
      ),
    );
  }

  @override
  Future<void> pause() async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> seekTo(Duration position) async {}

  @override
  Future<void> selectAudioTrack(String trackId) async {}

  @override
  Future<void> selectSubtitle(SubtitleTrack? track) async {}

  @override
  Future<void> selectVideoQuality(String qualityId) async {}

  @override
  Future<void> setFitMode(VideoFitMode mode) async {}

  @override
  Future<void> setPlaybackSpeed(double speed) async {}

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
  Stream<PlayerSnapshot> get snapshotStream => _controller.stream;
}

class _NoopAiDubbingEngine implements AiDubbingEngine {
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
  }) async {}

  @override
  void prefetchUrl(String url) {}

  @override
  void cancelPrefetches() {}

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

Map<String, dynamic> _titleDetailJson({
  required String slug,
  String type = 'series',
  List<Map<String, dynamic>>? episodes,
}) {
  return {
    'id': 'title-$slug',
    'slug': slug,
    'type': type,
    'title': 'Phim $slug',
    'backdropUrl': 'https://cdn.example.com/backdrop-$slug.jpg',
    'posterUrl': 'https://cdn.example.com/poster-$slug.jpg',
    'genres': [
      {'id': 'g-1', 'slug': 'hanh-dong', 'name': 'Hanh dong'},
    ],
    'seasons': [
      {
        'id': 's-1',
        'seasonNumber': 1,
        'episodes': episodes ??
            [
              {
                'id': 'ep-1',
                'slug': 'tap-1',
                'episodeNumber': 1,
                'title': 'Tap 1',
                'durationSeconds': 1800,
                'isFreePreview': true,
                'drmProtected': false,
              },
              {
                'id': 'ep-2',
                'slug': 'tap-2',
                'episodeNumber': 2,
                'title': 'Tap 2',
                'durationSeconds': 1800,
                'isFreePreview': true,
                'drmProtected': false,
              },
            ],
      },
    ],
    'episodes': const [],
  };
}

http.Response _utf8JsonResponse(Object body, [int statusCode = 200]) {
  return http.Response(
    jsonEncode(body),
    statusCode,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  sqfliteFfiInit();

  test('UserActivityBus increments monotonic domain counters and notifyAllSynced', () {
    final bus = UserActivityBus();
    var notifications = 0;
    bus.addListener(() => notifications += 1);

    bus.notifyWatchProgressChanged();
    bus.notifyWatchlistChanged();
    bus.notifySearchHistoryChanged();
    bus.notifyEntitlementChanged();
    bus.notifyNotificationsChanged();

    expect(bus.watchProgressVersion, 1);
    expect(bus.watchlistVersion, 1);
    expect(bus.searchHistoryVersion, 1);
    expect(bus.entitlementVersion, 1);
    expect(bus.notificationsVersion, 1);
    expect(notifications, 5);

    bus.notifyAllSynced();
    expect(bus.watchProgressVersion, 2);
    expect(bus.watchlistVersion, 2);
    expect(bus.searchHistoryVersion, 2);
    expect(bus.entitlementVersion, 2);
    expect(bus.notificationsVersion, 2);
    expect(notifications, 6);
    bus.dispose();
  });

  group('AuthService atomic session & cross-tab recovery', () {
    test('migrates legacy 5 keys once into auth_session_v1 and cleans legacy keys', () async {
      final store = _InMemorySecureStore();
      final futureExpiry =
          DateTime.now().toUtc().add(const Duration(hours: 2)).toIso8601String();
      store.data['auth_access_token'] = 'legacy-jwt';
      store.data['auth_refresh_token'] = 'legacy-refresh';
      store.data['auth_expires_at'] = futureExpiry;
      store.data['auth_user_id'] = 'user-legacy';
      store.data['auth_user_email'] = 'legacy@example.com';

      final service = AuthService(
        secureStorage: store,
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      await service.initialize();

      expect(service.isSignedIn, isTrue);
      expect(service.currentSession?.accessToken, 'legacy-jwt');
      expect(service.currentEmail, 'legacy@example.com');
      expect(store.data.containsKey('auth_session_v1'), isTrue);
      expect(store.data.containsKey('auth_access_token'), isFalse);
      expect(store.data.containsKey('auth_refresh_token'), isFalse);
      expect(store.data.containsKey('auth_expires_at'), isFalse);
      expect(store.data.containsKey('auth_user_id'), isFalse);
      expect(store.data.containsKey('auth_user_email'), isFalse);
    });

    test('adopts newer valid session on 400 refresh_token_already_used without clearing', () async {
      final store = _InMemorySecureStore();
      final expiredAt =
          DateTime.now().toUtc().subtract(const Duration(minutes: 5)).toIso8601String();
      store.data['auth_session_v1'] = jsonEncode({
        'accessToken': 'old-expired-jwt',
        'refreshToken': 'old-refresh',
        'expiresAt': expiredAt,
        'userId': 'u-99',
        'email': null,
      });

      final service = AuthService(
        secureStorage: store,
        httpClient: MockClient((request) async {
          if (request.url.path.endsWith('/auth/v1/token')) {
            final validExpires =
                DateTime.now().toUtc().add(const Duration(hours: 1)).toIso8601String();
            store.data['auth_session_v1'] = jsonEncode({
              'accessToken': 'rotated-jwt-from-tab-b',
              'refreshToken': 'rotated-refresh-from-tab-b',
              'expiresAt': validExpires,
              'userId': 'u-99',
              'email': 'tabb@example.com',
            });
            return http.Response(
              jsonEncode({
                'error_code': 'refresh_token_already_used',
                'msg': 'Invalid Refresh Token: Already Used',
              }),
              400,
            );
          }
          return http.Response('{}', 200);
        }),
      );

      await service.initialize();
      expect(service.isSignedIn, isTrue);
      expect(service.currentSession?.accessToken, 'rotated-jwt-from-tab-b');
      expect(service.currentSession?.refreshToken, 'rotated-refresh-from-tab-b');
    });
  });

  group('LocalOfflineDb v6 migration, tombstones & non-destructive merge', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('stage2b_db_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } on PathAccessException {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          try {
            await tempDir.delete(recursive: true);
          } on PathAccessException {
            // Windows SQLite WAL handle cleanup fallback.
          }
        }
      }
    });

    test('upgrades v5 DB to v6 preserving data, tombstones, and non-destructive merge', () async {
      final dbPath = p.join(tempDir.path, 'stage2b_v5.db');
      final v5 = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 5,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE offline_downloads (
                id TEXT PRIMARY KEY, episode_id TEXT NOT NULL, title_slug TEXT NOT NULL,
                title_name TEXT NOT NULL, episode_title TEXT NOT NULL, poster_url TEXT,
                local_manifest_path TEXT NOT NULL, drm_mode TEXT NOT NULL,
                license_expires_at TEXT NOT NULL, status TEXT NOT NULL,
                progress_percent INTEGER NOT NULL DEFAULT 0, stream_type TEXT NOT NULL DEFAULT 'hls',
                drm_license_url TEXT, drm_token TEXT, offline_key_set_id TEXT, created_at TEXT NOT NULL
              )
            ''');
            await db.execute('''
              CREATE TABLE viewer_profiles (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, avatar_color_hex INTEGER NOT NULL,
                is_kids INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL
              )
            ''');
            await db.insert('viewer_profiles', {
              'id': 'default',
              'name': 'Chính',
              'avatar_color_hex': 0xFFEAB308,
              'is_kids': 0,
              'created_at': '2026-01-01T00:00:00.000Z',
            });
            await db.execute('''
              CREATE TABLE local_watch_progress (
                profile_id TEXT NOT NULL DEFAULT 'default', episode_id TEXT NOT NULL,
                title_id TEXT NOT NULL, title_slug TEXT NOT NULL, episode_slug TEXT NOT NULL,
                title_name TEXT NOT NULL, episode_title TEXT NOT NULL, poster_url TEXT,
                position_seconds INTEGER NOT NULL, duration_seconds INTEGER NOT NULL,
                completed INTEGER NOT NULL DEFAULT 0, updated_at TEXT NOT NULL,
                PRIMARY KEY (profile_id, episode_id)
              )
            ''');
            await db.insert('local_watch_progress', {
              'profile_id': 'default',
              'episode_id': 'ep-v5',
              'title_id': 't-v5',
              'title_slug': 'phim-v5',
              'episode_slug': 'tap-1',
              'title_name': 'Phim V5',
              'episode_title': 'Tập 1',
              'poster_url': 'https://cdn/p.jpg',
              'position_seconds': 120,
              'duration_seconds': 1000,
              'completed': 0,
              'updated_at': '2026-01-02T00:00:00.000Z',
            });
            await db.execute('''
              CREATE TABLE local_watchlist (
                profile_id TEXT NOT NULL DEFAULT 'default', title_id TEXT NOT NULL,
                slug TEXT NOT NULL, payload_json TEXT NOT NULL, saved_at TEXT NOT NULL,
                PRIMARY KEY (profile_id, title_id)
              )
            ''');
            await db.execute('''
              CREATE TABLE local_search_history (
                profile_id TEXT NOT NULL DEFAULT 'default', query TEXT NOT NULL,
                searched_at TEXT NOT NULL, PRIMARY KEY (profile_id, query)
              )
            ''');
            await db.execute(
              'CREATE TABLE app_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
            );
          },
        ),
      );
      await v5.close();

      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: dbPath,
      );

      final profiles = await db.listViewerProfiles();
      expect(profiles.single.updatedAt, DateTime.parse('2026-01-01T00:00:00.000Z'));

      final v5Progress = await db.getWatchProgressByEpisode('ep-v5');
      expect(v5Progress, isNotNull);
      expect(v5Progress!.positionSeconds, 120);

      await db.upsertWatchProgress(
        ContinueWatchingItem(
          episodeId: 'ep-v6',
          titleId: 't-v6',
          titleSlug: 'phim-v6',
          episodeSlug: 'tap-1',
          title: 'Phim V6',
          episodeTitle: 'Tập 1',
          posterUrl: 'https://cdn/p6.jpg',
          backdropUrl: 'https://cdn/b6.jpg',
          posterAspect: 'landscape',
          positionSeconds: 300,
          durationSeconds: 1000,
          completed: false,
          updatedAt: DateTime.now().toUtc(),
        ),
      );
      final v6Progress = await db.getWatchProgressByEpisode('ep-v6');
      expect(v6Progress?.backdropUrl, 'https://cdn/b6.jpg');
      expect(v6Progress?.posterAspect, 'landscape');

      final offlineTitle = TitleSummary(
        id: 't-offline',
        slug: 'phim-offline',
        type: TitleType.movie,
        title: 'Phim Offline',
        genres: const [],
      );
      await db.upsertWatchlist(offlineTitle);
      await db.addSearchQuery('kiem hiep');

      final catalogRepo = CatalogRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: MockClient((request) async {
            if (request.url.path == '/v1/activity/watchlist') {
              return http.Response(
                jsonEncode([
                  {
                    'id': 't-remote',
                    'slug': 'phim-remote',
                    'type': 'movie',
                    'title': 'Phim Remote',
                    'genres': [],
                    'savedAt': '2026-02-01T00:00:00.000Z',
                  },
                ]),
                200,
              );
            }
            return http.Response('[]', 200);
          }),
        ),
        localDb: db,
        authSession: _FakeAuthSession(),
      );

      final mergedWatchlist = await catalogRepo.fetchWatchlist(includeRemote: true);
      expect(
        mergedWatchlist.map((e) => e.id),
        containsAll(['t-offline', 't-remote']),
      );

      await db.removeWatchlist('t-remote');
      final tombstones = await db.listSyncTombstones();
      expect(tombstones.any((t) => t.entityId == 't-remote'), isTrue);

      await db.clearUserSyncData();
      expect(await db.listSyncTombstones(), isEmpty);
      await db.close();
    });
  });

  group('UserSyncRepository sign-out race & tombstones', () {
    late Directory tempDir;
    late LocalOfflineDb db;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('stage2b_sync_race_');
      db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(tempDir.path, 'sync.db'),
      );
    });

    tearDown(() async {
      await db.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('sign-out during in-flight sync discards stale cloud snapshot', () async {
      final syncResponseCompleter = Completer<http.Response>();
      final bootstrapRequested = Completer<void>();
      final secureStore = _InMemorySecureStore();
      final auth = _FakeAuthSession();
      final bus = UserActivityBus();
      Map<String, dynamic>? capturedRequestBody;

      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: MockClient((request) async {
          if (request.url.path == '/v1/activity/sync/bootstrap') {
            capturedRequestBody =
                jsonDecode(request.body) as Map<String, dynamic>;
            if (!bootstrapRequested.isCompleted) {
              bootstrapRequested.complete();
            }
            return syncResponseCompleter.future;
          }
          return http.Response('{}', 200);
        }),
      );

      final profileRepo = ProfileRepository(
        localDb: db,
        secureStore: secureStore,
        apiClient: apiClient,
        authSession: auth,
      );
      final settingsRepo = SettingsRepository(
        localDb: db,
        activeProfileIdProvider: () => profileRepo.activeProfileId,
        apiClient: apiClient,
        authSession: auth,
        activityBus: bus,
      );
      final coinRepo = CoinRepository(
        apiClient: apiClient,
        authSession: auth,
        activityBus: bus,
      );
      final syncRepo = UserSyncRepository(
        apiClient: apiClient,
        authSession: auth,
        localDb: db,
        secureStore: secureStore,
        profileRepository: profileRepo,
        settingsRepository: settingsRepo,
        coinRepository: coinRepo,
        activityBus: bus,
      );

      await db.deleteWatchProgress('ep-deleted-offline');
      await settingsRepo.clearSearchHistory();

      final inFlightSync = syncRepo.syncNow();
      await bootstrapRequested.future;
      expect(capturedRequestBody, isNotNull);
      expect(
        (capturedRequestBody!['tombstones'] as List).isNotEmpty,
        isTrue,
      );

      auth.signedIn = false;
      await syncRepo.clearLocalUserDataOnSignOut();

      syncResponseCompleter.complete(
        http.Response(
          jsonEncode({
            'syncedAt': DateTime.now().toUtc().toIso8601String(),
            'activeProfileId': 'default',
            'profiles': [
              ViewerProfile(
                id: 'default',
                name: 'Stale Cloud',
                avatarColorHex: 0xFFEAB308,
                isKids: false,
                createdAt: DateTime.now().toUtc(),
              ).toJson(),
            ],
            'watchProgress': [
              {
                'profileId': 'default',
                'episodeId': 'ep-stale',
                'titleId': 't-1',
                'titleSlug': 'stale-movie',
                'episodeSlug': 'tap-1',
                'title': 'Stale Movie',
                'episodeTitle': 'Tap 1',
                'positionSeconds': 50,
                'durationSeconds': 500,
                'completed': false,
                'updatedAt': DateTime.now().toUtc().toIso8601String(),
              },
            ],
          }),
          200,
        ),
      );

      await inFlightSync;
      expect(syncRepo.lastSyncedAt, isNull);
      expect(await db.listContinueWatching(), isEmpty);
      expect(profileRepo.activeProfile.name, isNot('Stale Cloud'));
      bus.dispose();
    });
  });

  group('TitleDetailViewModel, SearchViewModel & WatchViewModel concurrency', () {
    test('TitleDetailViewModel respects unlockedEpisodeNumbers, clears on sign-out, and isolates submit vs loadMore', () async {
      final auth = _FakeAuthSession();
      final loadMoreCompleter = Completer<http.Response>();
      var reviewsPageCalls = 0;

      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: MockClient((request) async {
          final path = request.url.path;
          if (path == '/v1/catalog/titles/my-series') {
            return _utf8JsonResponse(
              _titleDetailJson(
                slug: 'my-series',
                episodes: [
                  for (var i = 1; i <= 5; i++)
                    {
                      'id': 'ep-$i',
                      'slug': 'tap-$i',
                      'episodeNumber': i,
                      'title': 'Tập $i',
                      'durationSeconds': 1800,
                      'isFreePreview': i <= 3,
                      'drmProtected': false,
                    },
                ],
              ),
            );
          }
          if (path == '/v1/coins/unlocks/my-series') {
            return _utf8JsonResponse({
              'titleSlug': 'my-series',
              'freeEpisodeLimit': 3,
              'unlockCostCoins': 20,
              'unlockedEpisodeIds': <String>[],
              'unlockedEpisodeNumbers': [5],
            });
          }
          if (path == '/v1/reviews/titles/my-series' && request.method == 'GET') {
            reviewsPageCalls++;
            final page = int.tryParse(request.url.queryParameters['page'] ?? '1') ?? 1;
            if (page == 1) {
              return _utf8JsonResponse({
                'titleSlug': 'my-series',
                'userSummary': {
                  'averageRating': 4.5,
                  'totalReviews': 25,
                  'distribution': {'5': 20, '4': 5},
                },
                'externalRatings': [],
                'reviews': [
                  {
                    'id': 'r-1',
                    'authorName': 'Khán giả 1',
                    'rating': 5,
                    'comment': 'Hay',
                    'origin': 'user',
                    'isMine': false,
                    'createdAt': '2026-01-01T00:00:00.000Z',
                  },
                ],
                'total': 25,
              });
            }
            return loadMoreCompleter.future;
          }
          if (path == '/v1/reviews/titles/my-series' && request.method == 'POST') {
            return _utf8JsonResponse({
              'review': {
                'id': 'r-mine',
                'authorName': 'Tôi',
                'rating': 5,
                'comment': 'Quá tuyệt',
                'origin': 'user',
                'isMine': true,
                'createdAt': '2026-02-01T00:00:00.000Z',
              },
              'userSummary': {
                'averageRating': 4.8,
                'totalReviews': 26,
                'distribution': {'5': 21, '4': 5},
              },
            });
          }
          if (path.startsWith('/v1/billing/rentals/')) {
            return _utf8JsonResponse({
              'titleSlug': 'my-series',
              'rented': false,
              'priceVnd': 29000,
              'rentalHours': 72,
            });
          }
          if (path == '/v1/billing/subscription') {
            return _utf8JsonResponse({
              'active': false,
              'plan': {
                'code': 'free',
                'name': 'Miễn phí',
                'priceVnd': 0,
                'durationDays': 30,
                'maxResolution': '720p',
              },
            });
          }
          return _utf8JsonResponse(const []);
        }),
      );

      final detailTempDir =
          await Directory.systemTemp.createTemp('stage2b_title_detail_');
      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(detailTempDir.path, 'title_detail.db'),
      );
      addTearDown(() async {
        await db.close();
        if (await detailTempDir.exists()) {
          await detailTempDir.delete(recursive: true);
        }
      });
      final coinRepo = CoinRepository(apiClient: apiClient, authSession: auth);
      final vm = TitleDetailViewModel(
        slug: 'my-series',
        catalogRepository: CatalogRepository(apiClient: apiClient, authSession: auth),
        offlineRepository: OfflineRepository(
          apiClient: apiClient,
          authSession: auth,
          localDb: db,
          desktopVault: DesktopOfflineVault(secureStorage: _InMemorySecureStore()),
          androidBridge: AndroidMedia3OfflineBridge(),
        ),
        authSession: auth,
        reviewRepository: ReviewRepository(apiClient: apiClient, authSession: auth),
        coinRepository: coinRepo,
      );

      await vm.load();
      final ep4 = EpisodeItem(
        id: 'ep-4',
        slug: 'tap-4',
        episodeNumber: 4,
        title: 'Tập 4',
        durationSeconds: 1800,
        isFreePreview: false,
        drmProtected: false,
      );
      final ep5Canonical = EpisodeItem(
        id: 'renamed-ep-5',
        slug: 'tap-5',
        episodeNumber: 5,
        title: 'Tập 5',
        durationSeconds: 1800,
        isFreePreview: false,
        drmProtected: false,
      );

      expect(vm.isEpisodeLocked(ep4), isTrue);
      expect(vm.isEpisodeLocked(ep5Canonical), isFalse);
      expect(vm.isEpisodeUnlockedByCoins(ep5Canonical), isTrue);

      coinRepo.clearWalletCache();
      expect(vm.isEpisodeLocked(ep5Canonical), isTrue);

      final loadMoreFuture = vm.loadMoreReviews();
      await pumpEventQueue();
      expect(reviewsPageCalls, 2);

      final submitted = await vm.submitUserReview(
        rating: 5,
        comment: 'Quá tuyệt',
        authorName: 'Tôi',
      );
      expect(submitted, isTrue);
      expect(vm.reviewsResponse?.myReview?.id, 'r-mine');

      loadMoreCompleter.complete(
        http.Response(
          jsonEncode({
            'titleSlug': 'my-series',
            'userSummary': {
              'averageRating': 4.5,
              'totalReviews': 25,
              'distribution': {'5': 20},
            },
            'externalRatings': [],
            'reviews': [
              {
                'id': 'r-stale-page2',
                'authorName': 'Page2',
                'rating': 4,
                'comment': 'Old',
                'origin': 'user',
                'isMine': false,
                'createdAt': '2026-01-01T00:00:00.000Z',
              },
            ],
            'total': 25,
          }),
          200,
        ),
      );
      await loadMoreFuture;
      expect(vm.reviewsResponse?.myReview?.id, 'r-mine');
      expect(
        vm.reviewsResponse?.reviews.any((r) => r.id == 'r-stale-page2'),
        isFalse,
      );

      vm.dispose();
    });

    test('SearchViewModel cancels pending debounce on filter change and stops Kids Mode pagination at total', () async {
      final queriedTerms = <String>[];
      final slowCompleter = Completer<http.Response>();
      final slowStarted = Completer<void>();

      final kidsDir = await Directory.systemTemp.createTemp('stage2b_search_kids_');
      final kidsDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(kidsDir.path, 'search_kids.db'),
      );
      await kidsDb.upsertViewerProfile(
        ViewerProfile(
          id: 'kids-prof',
          name: 'Kids',
          avatarColorHex: 0xFF22C55E,
          isKids: true,
          createdAt: DateTime.now().toUtc(),
          updatedAt: DateTime.now().toUtc(),
        ),
      );
      await kidsDb.setSetting(ProfileRepository.keyActiveProfileId, 'kids-prof');

      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: MockClient((request) async {
          if (request.url.path == '/v1/search') {
            final q = request.url.queryParameters['q'] ?? '';
            final sort = request.url.queryParameters['sort'] ?? 'latest';
            final genre = request.url.queryParameters['genre'];
            queriedTerms.add('$q|${genre ?? ''}');
            if (q == 'slow' && sort != 'rating') {
              if (!slowStarted.isCompleted) {
                slowStarted.complete();
              }
              return slowCompleter.future;
            }
            if (q == 'adult-only') {
              return _utf8JsonResponse({
                'items': [
                  {
                    'id': 'adult-1',
                    'slug': 'adult-movie',
                    'type': 'movie',
                    'title': 'Adult Movie',
                    'ageRating': '18+',
                    'genres': [
                      {'id': 'g-1', 'slug': 'hanh-dong', 'name': 'Hành động'},
                    ],
                  },
                ],
                'total': 1,
                'page': 1,
                'limit': 20,
              });
            }
            return _utf8JsonResponse({
              'items': [
                {
                  'id': 'kids-1',
                  'slug': 'doraemon',
                  'type': 'series',
                  'title': 'Doraemon',
                  'genres': [
                    {'id': 'g-anim', 'slug': 'hoat-hinh', 'name': 'Hoạt hình'},
                  ],
                },
              ],
              'total': 1,
              'page': 1,
              'limit': 20,
            });
          }
          return _utf8JsonResponse(
            const {'rails': [], 'genres': [], 'countries': [], 'sources': []},
          );
        }),
      );

      final kidsProfileRepo = ProfileRepository(
        localDb: kidsDb,
        secureStore: _InMemorySecureStore(),
      );
      await kidsProfileRepo.load();

      final vm = SearchViewModel(
        catalogRepository: CatalogRepository(apiClient: apiClient),
        profileRepository: kidsProfileRepo,
      );

      vm.onQueryChanged('debounced-old');
      expect(queriedTerms, isEmpty);
      vm.query = 'kids';
      vm.setGenreFilter('hoat-hinh');
      await Future<void>.delayed(const Duration(milliseconds: 420));

      expect(queriedTerms, equals(['kids|hoat-hinh']));
      expect(vm.results.single.id, 'kids-1');
      expect(vm.hasMore, isFalse);

      vm.query = 'adult-only';
      await vm.search();
      expect(vm.results, isEmpty);
      expect(vm.total, 1);
      expect(vm.hasMore, isFalse);

      vm.query = 'slow';
      final slowSearch = vm.search();
      await slowStarted.future;

      vm.setSort('rating');
      await pumpEventQueue();
      expect(vm.results.single.id, 'kids-1');

      slowCompleter.complete(
        http.Response(
          jsonEncode({
            'items': [
              {
                'id': 'stale-slow',
                'slug': 'stale',
                'type': 'movie',
                'title': 'Stale',
                'genres': [],
              },
            ],
            'total': 1,
            'page': 1,
            'limit': 20,
          }),
          200,
        ),
      );
      await slowSearch;
      expect(vm.results.single.id, 'kids-1');

      vm.dispose();
      await kidsDb.close();
      if (await kidsDir.exists()) {
        await kidsDir.delete(recursive: true);
      }
    });

    test('WatchViewModel releases superseded createSession and flushes progress before exit', () async {
      final auth = _FakeAuthSession();
      final bus = UserActivityBus();
      final ep1SessionCompleter = Completer<http.Response>();
      final ep1SessionRequested = Completer<void>();
      final releasedSessions = <String>[];
      final savedRemoteEpisodes = <String>[];

      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: MockClient((request) async {
          final path = request.url.path;
          if (path == '/v1/catalog/titles/race-series') {
            return http.Response(
              jsonEncode(_titleDetailJson(slug: 'race-series')),
              200,
            );
          }
          if (path == '/v1/playback/session' && request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final epId = body['episodeId'] as String;
            if (epId == 'ep-1') {
              if (!ep1SessionRequested.isCompleted) {
                ep1SessionRequested.complete();
              }
              return ep1SessionCompleter.future;
            }
            return http.Response(
              jsonEncode({
                'sessionId': 'sess-$epId',
                'episodeId': epId,
                'streamType': 'hls',
                'manifestUrl': 'https://cdn.example.com/$epId.m3u8',
                'directManifestUrl': 'https://cdn.example.com/$epId.m3u8',
                'maxResolution': '1080p',
                'resumePositionSeconds': 0,
                'subtitles': [],
                'expiresAt': DateTime.now()
                    .toUtc()
                    .add(const Duration(hours: 1))
                    .toIso8601String(),
              }),
              200,
            );
          }
          if (path.startsWith('/v1/playback/session/') && request.method == 'DELETE') {
            releasedSessions.add(path.split('/').last);
            return http.Response('{}', 200);
          }
          if (path == '/v1/activity/progress' && request.method == 'PUT') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            savedRemoteEpisodes.add(body['episodeId'] as String);
            return http.Response('{}', 200);
          }
          if (path == '/v1/ads/schedule') {
            return http.Response('{"enabled":false,"slots":[]}', 200);
          }
          return http.Response('[]', 200);
        }),
      );

      final watchTempDir =
          await Directory.systemTemp.createTemp('stage2b_watch_vm_');
      final watchDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(watchTempDir.path, 'watch.db'),
      );
      addTearDown(() async {
        await pumpEventQueue();
        await watchDb.close();
        try {
          if (await watchTempDir.exists()) {
            await watchTempDir.delete(recursive: true);
          }
        } catch (_) {}
      });

      final fakePlayer = _FakePlayerEngine();
      final vm = WatchViewModel(
        slug: 'race-series',
        initialEpisodeId: 'ep-1',
        catalogRepository: CatalogRepository(apiClient: apiClient, authSession: auth),
        playbackRepository: PlaybackRepository(
          apiClient: apiClient,
          authSession: auth,
          activityBus: bus,
        ),
        offlineRepository: OfflineRepository(
          apiClient: apiClient,
          authSession: auth,
          localDb: watchDb,
          desktopVault: DesktopOfflineVault(secureStorage: _InMemorySecureStore()),
          androidBridge: AndroidMedia3OfflineBridge(),
        ),
        authSession: auth,
        windowControl: _FakeWindowControl(),
        playerEngine: fakePlayer,
        aiDubbingEngine: _NoopAiDubbingEngine(),
        activityBus: bus,
      );

      final initFuture = vm.initialize();
      await ep1SessionRequested.future;

      const ep2 = EpisodeItem(
        id: 'ep-2',
        slug: 'tap-2',
        episodeNumber: 2,
        title: 'Tập 2',
        durationSeconds: 1800,
        isFreePreview: true,
        drmProtected: false,
      );
      await vm.switchEpisode(ep2);
      expect(vm.currentEpisode?.id, 'ep-2');
      expect(vm.activeSession?.sessionId, 'sess-ep-2');

      ep1SessionCompleter.complete(
        http.Response(
          jsonEncode({
            'sessionId': 'sess-ep-1',
            'episodeId': 'ep-1',
            'streamType': 'hls',
            'manifestUrl': 'https://cdn.example.com/ep-1.m3u8',
            'directManifestUrl': 'https://cdn.example.com/ep-1.m3u8',
            'maxResolution': '1080p',
            'resumePositionSeconds': 0,
            'subtitles': [],
            'expiresAt': DateTime.now()
                .toUtc()
                .add(const Duration(hours: 1))
                .toIso8601String(),
          }),
          200,
        ),
      );
      await initFuture;
      await pumpEventQueue();

      expect(releasedSessions, contains('sess-ep-1'));
      expect(vm.currentEpisode?.id, 'ep-2');
      expect(vm.activeSession?.sessionId, 'sess-ep-2');

      fakePlayer.emitSnapshot(
        fakePlayer.currentSnapshot.copyWith(
          status: PlayerStatus.playing,
          position: const Duration(seconds: 75),
          duration: const Duration(minutes: 30),
        ),
      );
      await pumpEventQueue();
      final beforeVersion = bus.watchProgressVersion;
      await vm.flushProgressBeforeExit();

      expect(savedRemoteEpisodes, contains('ep-2'));
      expect(savedRemoteEpisodes, isNot(contains('ep-1')));
      expect(bus.watchProgressVersion, greaterThan(beforeVersion));

      vm.dispose();
      bus.dispose();
    });

    test('CoinRepository.fetchWallet does not loop UserActivityBus across mounted HomeViewModel and AccountViewModel', () async {
      final tempDir = await Directory.systemTemp.createTemp('wallet_bus_loop_');
      final dbPath = p.join(tempDir.path, 'wallet_loop.db');
      final localDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: dbPath,
      );
      addTearDown(() async {
        await localDb.close();
        if (await tempDir.exists()) {
          try {
            await tempDir.delete(recursive: true);
          } on PathAccessException {
            // Windows SQLite WAL handle cleanup fallback.
          }
        }
      });

      var walletFetchCount = 0;
      final store = _InMemorySecureStore();
      final authService = AuthService(
        secureStorage: store,
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      final authRepo = AuthRepository(
        authService: authService,
        secureStore: store,
        defaultApiBaseUrl: 'http://localhost:4000',
      );
      final bus = UserActivityBus();
      final client = MockClient((request) async {
        if (request.url.path == '/v1/coins/wallet') {
          walletFetchCount += 1;
          return http.Response(
            jsonEncode({
              'balance': 100,
              'lifetimeEarned': 100,
              'lifetimeSpent': 0,
              'streakDays': 1,
              'canCheckInToday': false,
              'nextCheckInRewardCoins': 10,
              'dailyAdRewardsUsed': 0,
              'dailyAdRewardsLimit': 5,
              'unlockedEpisodeIds': <String>[],
              'transactions': <dynamic>[],
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });
      final apiClient = ApiClient(baseUrl: 'http://localhost:4000', httpClient: client);
      final coinRepo = CoinRepository(
        apiClient: apiClient,
        authSession: authRepo,
        activityBus: bus,
      );
      final settingsRepo = SettingsRepository(
        localDb: localDb,
        activeProfileIdProvider: () => 'default',
        apiClient: apiClient,
        authSession: authRepo,
      );
      final catalogRepo = CatalogRepository(
        apiClient: apiClient,
        localDb: localDb,
        activeProfileIdProvider: () => 'default',
        authSession: authRepo,
      );
      final billingRepo = BillingRepository(
        apiClient: apiClient,
        authSession: authRepo,
        googlePlayService: null,
        activityBus: bus,
      );

      final homeVm = HomeViewModel(
        catalogRepository: catalogRepo,
        authSession: authRepo,
        coinRepository: coinRepo,
        activityBus: bus,
      );
      final accountVm = AccountViewModel(
        authSession: authRepo,
        billingRepository: billingRepo,
        settingsRepository: settingsRepo,
        coinRepository: coinRepo,
        activityBus: bus,
      );

      await Future.wait([
        homeVm.refreshCoinBalance(),
        accountVm.refreshCoinBalance(),
      ]);
      await pumpEventQueue();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(walletFetchCount, 1);
      expect(bus.entitlementVersion, 0);
      expect(homeVm.coinBalance, 100);
      expect(accountVm.coinBalance, 100);

      homeVm.dispose();
      accountVm.dispose();
      coinRepo.dispose();
      bus.dispose();
      await billingRepo.dispose();
    });

    test('ContinueWatchingItem display helpers normalize legacy raw Chinese tokens and empty titles', () {
      final item1 = ContinueWatchingItem(
        episodeId: 'ep-1',
        titleId: 't-1',
        titleSlug: 'ai:cn~wujin~177785',
        episodeSlug: 'full',
        title: 'Tôi nuôi một công chúa bằng cách làm nông',
        episodeTitle: '全集',
        positionSeconds: 120,
        durationSeconds: 300,
        completed: false,
        updatedAt: DateTime.utc(2026, 12, 16),
      );
      final item2 = ContinueWatchingItem(
        episodeId: 'ep-2',
        titleId: 't-2',
        titleSlug: 'nguoi-dep-ngu-quen',
        episodeSlug: 'ep-4',
        title: '',
        episodeTitle: 'HD国语',
        positionSeconds: 13,
        durationSeconds: 1200,
        completed: false,
        updatedAt: DateTime.utc(2026, 12, 16),
      );

      expect(item1.displayTitle, 'Tôi nuôi một công chúa bằng cách làm nông');
      expect(item1.displayEpisodeTitle, 'Full');
      expect(item2.displayTitle, 'Nguoi Dep Ngu Quen');
      expect(item2.displayEpisodeTitle, 'HD · Tiếng Trung');
    });
  });
}
