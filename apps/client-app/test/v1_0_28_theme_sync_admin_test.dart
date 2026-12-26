import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/core/user_activity_bus.dart';
import 'package:movie_client_app/data/repositories/billing_repository.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/coin_repository.dart';
import 'package:movie_client_app/data/repositories/commercial_repository.dart';
import 'package:movie_client_app/data/repositories/profile_repository.dart';
import 'package:movie_client_app/data/repositories/review_repository.dart';
import 'package:movie_client_app/data/repositories/settings_repository.dart';
import 'package:movie_client_app/data/repositories/user_sync_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/app_update_service.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/data/services/pwa_install_service.dart';
import 'package:movie_client_app/data/services/realtime_events_service.dart';
import 'package:movie_client_app/data/services/secure_key_value_store.dart';
import 'package:movie_client_app/domain/models/app_settings.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/models/user_collection.dart';
import 'package:movie_client_app/domain/models/viewer_profile.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/ui/core/app_shell.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/features/account/account_screen.dart';
import 'package:movie_client_app/ui/features/account/account_view_model.dart';
import 'package:movie_client_app/ui/features/admin/admin_screen.dart';
import 'package:movie_client_app/ui/features/admin/admin_view_model.dart';
import 'package:movie_client_app/ui/features/notifications/notifications_screen.dart';
import 'package:movie_client_app/ui/features/schedule/schedule_screen.dart';
import 'package:movie_client_app/ui/features/schedule/schedule_view_model.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _MemSecureStore implements SecureKeyValueStore {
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
  _TestAuthSession({
    String baseUrl = 'http://localhost:4000',
    this._signedIn = true,
    this._accessToken = 'jwt-token-1',
  }) : _apiBaseUrl = baseUrl;

  String _apiBaseUrl;
  bool _signedIn;
  String _accessToken;
  static const String _userId = 'user-1';

  void setSignedIn(bool next) {
    _signedIn = next;
    notifyListeners();
  }

  void setBaseUrl(String next) {
    _apiBaseUrl = next;
    notifyListeners();
  }

  void setAccessToken(String next) {
    _accessToken = next;
  }

  @override
  String get apiBaseUrl => _apiBaseUrl;

  @override
  String? get currentEmail => _signedIn ? 'admin@example.com' : null;

  @override
  AuthSession? get currentSession => _signedIn
      ? AuthSession(
          accessToken: _accessToken,
          refreshToken: 'refresh-1',
          expiresAt: DateTime.utc(2030, 1, 1),
          userId: _userId,
          email: 'admin@example.com',
        )
      : null;

  @override
  String? get currentUserId => _signedIn ? _userId : null;

  @override
  String getDeviceName() => 'Test-PC';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-v1-0-28';

  @override
  String getPlatformName() => 'windows';

  @override
  Future<String?> getValidAccessToken() async =>
      _signedIn ? _accessToken : null;

  @override
  Future<void> initialize() async {}

  @override
  bool get isSignedIn => _signedIn;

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
  Future<void> signOut() async => setSignedIn(false);

  @override
  Future<void> deleteAccount() async => setSignedIn(false);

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
  Future<void> updateApiBaseUrl(String url) async {
    _apiBaseUrl = url;
    notifyListeners();
  }
}

void main() {
  sqfliteFfiInit();

  group('AppSettings v1.0.28 fields & AppTheme OLED/Accent', () {
    test('AppSettings serializes 7 new fields, supports equality, and caps episode delays to 50',
        () {
      const defaults = AppSettings();
      expect(defaults.themeSurfaceMode, 'default');
      expect(defaults.accentColorKey, 'gold');
      expect(defaults.downloadQuality, 'auto');
      expect(defaults.downloadOnWifiOnly, isFalse);
      expect(defaults.smartDownloadsEnabled, isFalse);
      expect(defaults.shortsAutoAdvance, isFalse);
      expect(defaults.episodeSubtitleDelayMs, isEmpty);

      final oversizeDelays = <String, int>{
        for (var i = 1; i <= 65; i++) 'ep-$i': i * 100,
      };
      final updated = defaults.copyWith(
        themeSurfaceMode: 'oled',
        accentColorKey: 'cyan',
        downloadQuality: '720p',
        downloadOnWifiOnly: true,
        smartDownloadsEnabled: true,
        shortsAutoAdvance: true,
        episodeSubtitleDelayMs: oversizeDelays,
      );

      expect(updated.episodeSubtitleDelayMs.length, 50);
      expect(updated.episodeSubtitleDelayMs.containsKey('ep-1'), isFalse);
      expect(updated.episodeSubtitleDelayMs.containsKey('ep-15'), isFalse);
      expect(updated.episodeSubtitleDelayMs['ep-16'], 1600);
      expect(updated.episodeSubtitleDelayMs['ep-65'], 6500);

      final roundTrip = AppSettings.fromJson(updated.toJson());
      expect(roundTrip, equals(updated));
      expect(roundTrip.hashCode, equals(updated.hashCode));
      expect(roundTrip.themeSurfaceMode, 'oled');
      expect(roundTrip.accentColorKey, 'cyan');
      expect(roundTrip.downloadQuality, '720p');
      expect(roundTrip.downloadOnWifiOnly, isTrue);
      expect(roundTrip.smartDownloadsEnabled, isTrue);
      expect(roundTrip.shortsAutoAdvance, isTrue);

      final fallback = AppSettings.fromJson({
        'themeSurfaceMode': 'unknown',
        'accentColorKey': 'neon',
        'downloadQuality': '8k',
      });
      expect(fallback.themeSurfaceMode, 'default');
      expect(fallback.accentColorKey, 'gold');
      expect(fallback.downloadQuality, 'auto');
    });

    test('AppTheme.dark applies OLED surface and cyan accent via ThemeExtension',
        () {
      final defaultTheme = AppTheme.dark();
      final defaultExt = defaultTheme.extension<AppThemeColors>()!;
      expect(defaultTheme.scaffoldBackgroundColor, AppTheme.background);
      expect(defaultExt.background, const Color(0xFF0B0D14));
      expect(defaultExt.surface, const Color(0xFF131724));
      expect(defaultExt.surfaceElevated, const Color(0xFF1B2133));
      expect(defaultExt.primary, const Color(0xFFEAB308));

      final oledCyan = AppTheme.dark(
        surfaceMode: 'oled',
        accentColorKey: 'cyan',
      );
      final oledExt = oledCyan.extension<AppThemeColors>()!;
      expect(oledCyan.scaffoldBackgroundColor, const Color(0xFF000000));
      expect(oledExt.background, const Color(0xFF000000));
      expect(oledExt.surface, const Color(0xFF0A0A0D));
      expect(oledExt.surfaceElevated, const Color(0xFF141419));
      expect(oledExt.primary, const Color(0xFF06B6D4));
      expect(oledCyan.colorScheme.primary, const Color(0xFF06B6D4));

      expect(
        AppTheme.dark(accentColorKey: 'crimson').colorScheme.primary,
        const Color(0xFFE50914),
      );
      expect(
        AppTheme.dark(accentColorKey: 'emerald').colorScheme.primary,
        const Color(0xFF10B981),
      );
      expect(
        AppTheme.dark(accentColorKey: 'violet').colorScheme.primary,
        const Color(0xFF8B5CF6),
      );
    });
  });

  group('ApiClient ETag & 304 conditional GET cache', () {
    test('sends If-None-Match, returns cached body on 304, scopes by auth, and caps LRU at 60',
        () async {
      final receivedIfNoneMatch = <String?>[];
      var currentToken = 'token-user-a';

      final mockClient = MockClient((request) async {
        receivedIfNoneMatch.add(request.headers['If-None-Match']);
        if (request.url.path == '/v1/catalog/home') {
          if (request.headers['If-None-Match'] == '"etag-home-a"' &&
              request.headers['Authorization'] == 'Bearer token-user-a') {
            return http.Response('', 304);
          }
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'featured': request.headers['Authorization'] ?? 'guest',
              'items': [1, 2, 3],
            })),
            200,
            headers: const {
              'content-type': 'application/json; charset=utf-8',
              'etag': '"etag-home-a"',
            },
          );
        }

        if (request.url.path.startsWith('/v1/item/')) {
          final id = request.url.pathSegments.last;
          return http.Response.bytes(
            utf8.encode(jsonEncode({'id': id})),
            200,
            headers: {
              'content-type': 'application/json; charset=utf-8',
              'etag': '"etag-$id"',
            },
          );
        }
        return http.Response('Not Found', 404);
      });

      final api = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: mockClient,
        tokenProvider: () async => currentToken,
      );

      final first = await api.getJson('/v1/catalog/home') as Map<String, dynamic>;
      expect(first['featured'], 'Bearer token-user-a');
      expect(receivedIfNoneMatch.last, isNull);

      // Mutate returned map to verify cached copy is protected.
      first['featured'] = 'mutated';

      final second = await api.getJson('/v1/catalog/home') as Map<String, dynamic>;
      expect(receivedIfNoneMatch.last, '"etag-home-a"');
      expect(second['featured'], 'Bearer token-user-a');

      // Different token must not reuse user A's cached ETag.
      currentToken = 'token-user-b';
      final third = await api.getJson('/v1/catalog/home') as Map<String, dynamic>;
      expect(receivedIfNoneMatch.last, isNull);
      expect(third['featured'], 'Bearer token-user-b');

      // Fill beyond 60 entries to verify bounded LRU eviction.
      for (var i = 0; i < 70; i++) {
        await api.getJson('/v1/item/$i', authenticated: false);
      }
      expect(api.etagCacheSize, lessThanOrEqualTo(ApiClient.maxEtagCacheEntries));
      expect(api.etagCacheSize, 60);
    });
  });

  group('ViewerProfile fail-closed Kids filter & Per-Profile PIN', () {
    late Directory tempDir;
    late LocalOfflineDb db;
    late _MemSecureStore store;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('v1_0_28_profile_test_');
      db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(tempDir.path, 'vault.db'),
      );
      store = _MemSecureStore();
    });

    tearDown(() async {
      await db.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('isKidsSafeTitle fails closed on untagged/empty genres, mature ratings, and mature genres',
        () {
      const untaggedMovie = TitleSummary(
        id: 'u-1',
        slug: 'bi-mat-dem-khuya',
        type: TitleType.movie,
        title: 'Bí Mật Đêm Khuya',
        genres: [],
      );
      expect(isKidsSafeTitle(untaggedMovie), isFalse);

      const untaggedAnimation = TitleSummary(
        id: 'u-2',
        slug: 'hoat-hinh-doraemon',
        type: TitleType.movie,
        title: 'Hoạt Hình Doraemon: Hành Tinh Xanh',
        genres: [],
      );
      expect(isKidsSafeTitle(untaggedAnimation), isTrue);

      for (final rating in const [
        '16+',
        'T16',
        'C16',
        '18+',
        'T18',
        'C18',
        'NC-17',
        'R',
        'TV-MA',
        'TV-14',
      ]) {
        final rated = TitleSummary(
          id: 'r-$rating',
          slug: 'rated-$rating',
          type: TitleType.movie,
          title: 'Phim Gia Đình',
          ageRating: rating,
          genres: const [Genre(id: 'g', slug: 'gia-dinh', name: 'Gia Đình')],
        );
        expect(isKidsSafeTitle(rated), isFalse, reason: 'Must block $rating');
      }

      for (final slug in const [
        'kinh-di',
        'horror',
        '18+',
        'adult',
        'erotic',
        'phim-18',
        'crime',
        'hinh-su',
        'thriller',
        'giat-gan',
      ]) {
        final blocked = TitleSummary(
          id: 'g-$slug',
          slug: 'movie-$slug',
          type: TitleType.movie,
          title: 'Phim Bất Kỳ',
          genres: [Genre(id: 'g', slug: slug, name: slug)],
        );
        expect(isKidsSafeTitle(blocked), isFalse, reason: 'Must block genre $slug');
      }

      const safeKids = TitleSummary(
        id: 'k-1',
        slug: 'cuoc-phieu-luu',
        type: TitleType.movie,
        title: 'Cuộc Phiêu Lưu Mùa Hè',
        genres: [Genre(id: 'g-1', slug: 'gia-dinh', name: 'Gia Đình')],
      );
      expect(isKidsSafeTitle(safeKids), isTrue);
    });

    test('ProfileRepository persists per-profile PIN & maturity in SQLite and enforces PIN on switch',
        () async {
      final repo = ProfileRepository(localDb: db, secureStore: store);
      await repo.load();

      final teen = await repo.createProfile(
        name: 'Minh',
        isKids: false,
        maxMaturity: ViewerProfile.maturityTeen,
        pin: '1357',
      );
      expect(teen.maxMaturity, ViewerProfile.maturityTeen);
      expect(teen.hasPin, isTrue);

      await expectLater(
        repo.switchProfile(teen.id, pin: '0000'),
        throwsStateError,
      );
      expect(repo.activeProfileId, ViewerProfile.defaultProfileId);

      await repo.switchProfile(teen.id, pin: '1357');
      expect(repo.activeProfileId, teen.id);

      // Reload from SQLite to prove pin_hash & max_maturity persist across restarts.
      final reloaded = ProfileRepository(localDb: db, secureStore: store);
      await reloaded.load();
      final persistedTeen = reloaded.findProfileById(teen.id)!;
      expect(persistedTeen.maxMaturity, ViewerProfile.maturityTeen);
      expect(persistedTeen.hasPin, isTrue);
      expect(await reloaded.verifyProfilePin(teen.id, '1357'), isTrue);
      expect(await reloaded.verifyProfilePin(teen.id, '9999'), isFalse);

      // Remove PIN and verify switch without PIN works.
      await reloaded.setProfilePin(teen.id, null, currentPin: '1357');
      expect(reloaded.isProfilePinLocked(teen.id), isFalse);
      await reloaded.switchProfile(ViewerProfile.defaultProfileId);
      await reloaded.switchProfile(teen.id);
      expect(reloaded.activeProfileId, teen.id);
    });

    test('UserSyncRepository syncs collections CRUD and bootstrap watchHistoryPausedByProfile',
        () async {
      final capturedRequests = <({String method, String path, Map<String, dynamic>? body})>[];
      final auth = _TestAuthSession(signedIn: true);

      final mockClient = MockClient((request) async {
        final decodedBody = request.body.isNotEmpty
            ? jsonDecode(request.body) as Map<String, dynamic>
            : null;
        capturedRequests.add((
          method: request.method,
          path: request.url.path,
          body: decodedBody,
        ));

        if (request.url.path.startsWith('/v1/activity/collections/')) {
          return http.Response(jsonEncode({'ok': true}), 200);
        }

        if (request.url.path == '/v1/activity/sync/bootstrap') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'syncedAt': '2026-12-26T08:00:00.000Z',
              'activeProfileId': 'default',
              'profiles': [
                {
                  'profileId': 'default',
                  'name': 'Chính',
                  'avatarColorHex': 0xFFEAB308,
                  'isKids': false,
                  'maxMaturity': 'adult',
                  'createdAt': '1970-01-01T00:00:00.000Z',
                  'updatedAt': '2026-12-26T08:00:00.000Z',
                },
              ],
              'settings': const AppSettings(themeSurfaceMode: 'oled').toJson(),
              'watchHistoryPausedByProfile': {'default': true},
              'watchProgress': [],
              'watchlist': [],
              'collections': [
                {
                  'id': 'col-cloud-1',
                  'profileId': 'default',
                  'name': 'Phim Cuối Tuần',
                  'titleSlugs': ['phim-a', 'phim-b'],
                  'createdAt': '2026-12-25T10:00:00.000Z',
                  'updatedAt': '2026-12-26T07:59:00.000Z',
                },
              ],
              'searchHistoryByProfile': {'default': []},
              'tombstones': [],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }

        return http.Response('Not Found', 404);
      });

      final api = ApiClient(baseUrl: 'http://localhost:4000', httpClient: mockClient);
      final profileRepo = ProfileRepository(localDb: db, secureStore: store);
      await profileRepo.load();
      final settingsRepo = SettingsRepository(localDb: db);
      await settingsRepo.load();
      final coinRepo = CoinRepository(apiClient: api, authSession: auth);
      final syncRepo = UserSyncRepository(
        apiClient: api,
        authSession: auth,
        localDb: db,
        secureStore: store,
        profileRepository: profileRepo,
        settingsRepository: settingsRepo,
        coinRepository: coinRepo,
      );

      final localCol = UserCollection(
        id: 'col-local-1',
        name: 'Yêu Thích',
        titleSlugs: const ['dao-hai-tac'],
        createdAt: DateTime.utc(2026, 12, 24),
        updatedAt: DateTime.utc(2026, 12, 24),
      );
      await db.upsertCollection(localCol);
      await syncRepo.syncCollectionUpsert(localCol);
      await syncRepo.syncCollectionDelete('col-old');

      expect(
        capturedRequests.any(
          (r) =>
              r.method == 'PUT' &&
              r.path == '/v1/activity/collections/col-local-1' &&
              r.body?['name'] == 'Yêu Thích',
        ),
        isTrue,
      );
      expect(
        capturedRequests.any(
          (r) =>
              r.method == 'DELETE' &&
              r.path == '/v1/activity/collections/col-old',
        ),
        isTrue,
      );

      await syncRepo.syncNow();

      final bootstrapReq = capturedRequests.firstWhere(
        (r) => r.path == '/v1/activity/sync/bootstrap',
      );
      expect(bootstrapReq.body?['collections'], isA<List>());
      expect(bootstrapReq.body?['watchHistoryPausedByProfile'], isA<Map>());

      expect(await db.isWatchHistoryPaused(profileId: 'default'), isTrue);
      final mergedCols = await db.listCollections(profileId: 'default');
      expect(mergedCols.any((c) => c.id == 'col-cloud-1'), isTrue);
      expect(settingsRepo.current.themeSurfaceMode, 'oled');
    });
  });

  group('AdminViewModel Diagnostics & Reset + Realtime SSE & UI Polish', () {
    test('AdminViewModel fetches diagnostics and executes circuit/cache resets',
        () async {
      final calls = <String>[];
      var resetApplied = false;

      final mockClient = MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        if (request.url.path == '/v1/admin/diagnostics') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'status': resetApplied ? 'ok' : 'degraded',
              'uptimeSeconds': 3725,
              'memory': {'rssMb': 128.4, 'heapUsedMb': 64.2},
              'checks': {
                'database': {'configured': true, 'ok': true},
                'redis': {'configured': false, 'ok': false},
              },
              'providers': resetApplied
                  ? []
                  : [
                      {
                        'providerKey': 'suoni',
                        'state': 'open',
                        'failures': 3,
                        'successes': 1,
                        'emaLatencyMs': 1150,
                      },
                      {
                        'providerKey': 'phimapi',
                        'state': 'closed',
                        'failures': 0,
                        'successes': 20,
                        'emaLatencyMs': 240,
                      },
                    ],
              'httpMetrics': {
                'requests': 120,
                'errors4xx': 2,
                'errors5xx': 1,
                'errorRate': 0.025,
                'avgMs': 45.2,
                'p95Ms': 140,
              },
              'hlsPrewarm': {
                'playlists': resetApplied ? 0 : 4,
                'segments': resetApplied ? 0 : 12,
                'segmentBytes': resetApplied ? 0 : 6291456,
              },
              'sse': {'activeUsers': 2, 'activeConnections': 3},
              'activePlaybackLeases': 1,
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.url.path == '/v1/admin/reset-circuits' &&
            request.method == 'POST') {
          final body = request.body.isNotEmpty
              ? jsonDecode(request.body) as Map<String, dynamic>
              : const <String, dynamic>{};
          resetApplied = true;
          return http.Response(
            jsonEncode({'ok': true, 'providerKey': body['providerKey'] ?? 'all'}),
            200,
          );
        }
        if (request.url.path == '/v1/admin/reset-cache' &&
            request.method == 'POST') {
          resetApplied = true;
          return http.Response(
            jsonEncode({
              'ok': true,
              'cleared': ['aggregator', 'hlsPrewarm'],
            }),
            200,
          );
        }
        return http.Response('Not Found', 404);
      });

      final auth = _TestAuthSession();
      final api = ApiClient(baseUrl: 'http://localhost:4000', httpClient: mockClient);
      final commercial = CommercialRepository(apiClient: api, authSession: auth);
      final vm = AdminViewModel(
        reviewRepository: ReviewRepository(apiClient: api, authSession: auth),
        catalogRepository: CatalogRepository(apiClient: api),
        authSession: auth,
        commercialRepository: commercial,
      );
      addTearDown(vm.dispose);

      await vm.loadDiagnostics();
      expect(vm.diagnostics, isNotNull);
      expect(vm.diagnostics!.status, 'degraded');
      expect(vm.diagnostics!.httpMetrics.p95Ms, 140);
      expect(vm.diagnostics!.sse.activeConnections, 3);
      expect(vm.diagnostics!.hlsPrewarm.playlists, 4);
      expect(vm.diagnostics!.providers, hasLength(2));
      expect(vm.diagnostics!.providers.first.providerKey, 'suoni');
      expect(vm.diagnostics!.providers.first.state, 'open');

      final circuitErr = await vm.resetCircuits(providerKey: 'suoni');
      expect(circuitErr, isNull);
      expect(vm.diagnostics!.status, 'ok');
      expect(vm.diagnostics!.providers, isEmpty);

      final cacheErr = await vm.resetCache();
      expect(cacheErr, isNull);
      expect(vm.diagnostics!.hlsPrewarm.playlists, 0);
      expect(calls, contains('POST /v1/admin/reset-circuits'));
      expect(calls, contains('POST /v1/admin/reset-cache'));
    });

    test('RealtimeEventsService streams SSE frames over IO and notifies sync/notifications',
        () async {
      String? seenQueryToken;
      String? seenAuthHeader;
      String? seenAcceptHeader;

      final sseClient = MockClient.streaming((request, _) async {
        seenQueryToken = request.url.queryParameters['access_token'];
        seenAuthHeader = request.headers['Authorization'];
        seenAcceptHeader = request.headers['Accept'];
        final ssePayload = [
          'event: connected\ndata: {"ok":true}\n\n',
          ': ping\n\n',
          'event: notification\ndata: {"id":"n-1","category":"comment_reply","title":"Trả lời mới","body":"Bạn có phản hồi mới","actionUrl":"/title/test"}\n\n',
          'event: sync_invalidated\ndata: {"scope":"collections"}\n\n',
        ].join();
        return http.StreamedResponse(
          Stream<List<int>>.value(utf8.encode(ssePayload)),
          200,
          headers: const {'content-type': 'text/event-stream; charset=utf-8'},
        );
      });

      final auth = _TestAuthSession(
        baseUrl: 'http://localhost:4000',
        accessToken: 'sse-jwt-999',
      );
      final bus = UserActivityBus();
      var syncTriggered = false;
      final service = RealtimeEventsService(
        authSession: auth,
        activityBus: bus,
        onSyncInvalidated: () async {
          syncTriggered = true;
        },
        enableRealtimeEvents: true,
        httpClientFactory: () => sseClient,
      );
      addTearDown(() async {
        await service.dispose();
        bus.dispose();
      });

      final received = <RealtimeEvent>[];
      final sub = service.events.listen(received.add);
      addTearDown(sub.cancel);

      service.start();
      await Future<void>.delayed(const Duration(milliseconds: 600));

      expect(seenQueryToken, isNull);
      expect(seenAuthHeader, 'Bearer sse-jwt-999');
      expect(seenAcceptHeader, 'text/event-stream');
      expect(received.any((e) => e.type == 'connected'), isTrue);
      expect(
        received.any(
          (e) =>
              e.type == 'notification' && e.data['title'] == 'Trả lời mới',
        ),
        isTrue,
      );
      expect(bus.notificationsVersion, greaterThan(0));
      expect(syncTriggered, isTrue);
    });

    testWidgets('AppShell live toast, Notifications comment_reply badge, Schedule Kids filter, and Account OLED/PWA UI',
        (tester) async {
      final auth = _TestAuthSession(signedIn: false);
      final realtime = RealtimeEventsService(
        authSession: auth,
        enableRealtimeEvents: false,
      );
      addTearDown(realtime.dispose);

      // 1. AppShell live toast on realtime notification event
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(surfaceMode: 'oled', accentColorKey: 'cyan'),
          home: AppShell(
            location: '/',
            realtimeEventsService: realtime,
            child: const Center(child: Text('Home Body')),
          ),
        ),
      );
      realtime.emitEventForTesting(
        RealtimeEvent(
          type: 'notification',
          data: const {
            'id': 'toast-1',
            'category': 'comment_reply',
            'title': 'Bình luận mới',
            'body': 'Minh đã phản hồi bình luận của bạn',
            'actionUrl': '/notifications',
          },
          receivedAt: DateTime.now().toUtc(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Bình luận mới'), findsOneWidget);
      expect(find.text('Minh đã phản hồi bình luận của bạn'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Bình luận mới'), findsNothing);

      // 2. NotificationsScreen comment_reply badge
      final mockClient = MockClient((request) async {
        if (request.url.path == '/v1/notifications') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'unreadCount': 1,
              'items': [
                {
                  'id': 'notif-reply-1',
                  'category': 'comment_reply',
                  'title': 'Có phản hồi bình luận',
                  'body': 'Lan vừa trả lời bạn',
                  'isRead': false,
                  'createdAt': DateTime.now().toUtc().toIso8601String(),
                },
              ],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.url.path == '/v1/catalog/schedule') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'days': [
                {
                  'date': '2026-12-28',
                  'dayLabel': 'Thứ 2',
                  'items': [
                    {
                      'id': 'safe-1',
                      'slug': 'doraemon-tap-moi',
                      'type': 'series',
                      'title': 'Doraemon Tập Mới',
                      'genres': [
                        {'id': 'g1', 'slug': 'hoat-hinh', 'name': 'Hoạt Hình'},
                      ],
                    },
                    {
                      'id': 'adult-1',
                      'slug': 'sat-nhan-dem-khuya',
                      'type': 'series',
                      'title': 'Sát Nhân Đêm Khuya',
                      'ageRating': '18+',
                      'genres': [
                        {'id': 'g2', 'slug': 'kinh-di', 'name': 'Kinh Dị'},
                      ],
                    },
                  ],
                },
              ],
              'upcomingTotal': 0,
              'upcomingGroups': [],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.url.path == '/v1/catalog/upcoming') {
          return http.Response(
            jsonEncode({'total': 0, 'groups': [], 'availableYears': [], 'availableMonths': []}),
            200,
          );
        }
        return http.Response('Not Found', 404);
      });

      final api = ApiClient(baseUrl: 'http://localhost:4000', httpClient: mockClient);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: NotificationsScreen(
            commercialRepository: CommercialRepository(
              apiClient: api,
              authSession: auth,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Phản hồi bình luận'), findsOneWidget);
      expect(find.text('Có phản hồi bình luận'), findsOneWidget);

      // 3. ScheduleScreen Kids Mode filter
      late Directory tempDir;
      late LocalOfflineDb db;
      late ProfileRepository profileRepo;
      late SettingsRepository settingsRepo;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('sched_kids_test_');
        db = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: p.join(tempDir.path, 'vault.db'),
        );
        final store = _MemSecureStore();
        profileRepo = ProfileRepository(localDb: db, secureStore: store);
        await profileRepo.load();
        final kids = await profileRepo.createProfile(name: 'Bé Na', isKids: true);
        await profileRepo.switchProfile(kids.id);
        settingsRepo = SettingsRepository(localDb: db);
        await settingsRepo.load();
      });

      addTearDown(() async {
        await db.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: ScheduleScreen(
            catalogRepository: CatalogRepository(apiClient: api),
            profileRepository: profileRepo,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Doraemon Tập Mới'), findsOneWidget);
      expect(find.text('Sát Nhân Đêm Khuya'), findsNothing);

      // 4. AccountScreen Giao diện, Tải ngoại tuyến & PWA Install CTA
      final pwaNotifier = ValueNotifier<bool>(true);
      var pwaTriggered = false;
      final pwaService = PwaInstallService(
        canInstallOverride: pwaNotifier,
        triggerInstallOverride: () async {
          pwaTriggered = true;
          pwaNotifier.value = false;
          return 'accepted';
        },
      );
      addTearDown(() {
        pwaService.dispose();
        pwaNotifier.dispose();
      });

      final updateService = AppUpdateService(
        currentVersionProvider: () async => '1.0.28',
      );
      addTearDown(updateService.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: AccountScreen(
            authSession: auth,
            billingRepository: BillingRepository(apiClient: api, authSession: auth),
            settingsRepository: settingsRepo,
            appUpdateService: updateService,
            pwaInstallService: pwaService,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      final listFinder = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('Giao diện'),
        250,
        scrollable: listFinder,
      );
      expect(find.text('Nền đen OLED'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Tải ngoại tuyến'),
        250,
        scrollable: listFinder,
      );
      expect(find.text('Chỉ tải qua Wi-Fi'), findsOneWidget);
      expect(find.text('Tải thông minh (tự tải tập kế tiếp)'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Cài ứng dụng'),
        250,
        scrollable: listFinder,
      );
      expect(find.text('Cài ứng dụng'), findsOneWidget);
      await tester.tap(find.text('Cài ứng dụng'));
      await tester.pump();
      expect(pwaTriggered, isTrue);

      // 5. AdminScreen 5th Diagnostics tab renders provider circuit table & actions
      final adminAuth = _TestAuthSession(signedIn: true);
      final adminMockClient = MockClient((request) async {
        if (request.url.path == '/v1/reviews/admin/recent') {
          return http.Response(jsonEncode({'total': 0, 'reviews': []}), 200);
        }
        if (request.url.path == '/v1/catalog/sources') {
          return http.Response(jsonEncode({'sources': []}), 200);
        }
        if (request.url.path == '/v1/admin/diagnostics') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'status': 'degraded',
              'uptimeSeconds': 900,
              'memory': {'rssMb': 112.5, 'heapUsedMb': 54.0},
              'checks': {
                'database': {'configured': true, 'ok': true},
              },
              'providers': [
                {
                  'providerKey': 'suoni',
                  'state': 'open',
                  'failures': 4,
                  'successes': 2,
                  'emaLatencyMs': 980,
                },
              ],
              'httpMetrics': {
                'requests': 42,
                'errors4xx': 1,
                'errors5xx': 0,
                'errorRate': 0.0238,
                'avgMs': 35.0,
                'p95Ms': 110,
              },
              'hlsPrewarm': {
                'playlists': 2,
                'segments': 8,
                'segmentBytes': 4194304,
              },
              'sse': {'activeUsers': 1, 'activeConnections': 1},
              'activePlaybackLeases': 1,
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response(jsonEncode({'items': [], 'total': 0}), 200);
      });
      final adminApi = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: adminMockClient,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: AdminScreen(
            reviewRepository:
                ReviewRepository(apiClient: adminApi, authSession: adminAuth),
            catalogRepository: CatalogRepository(apiClient: adminApi),
            authSession: adminAuth,
            commercialRepository: CommercialRepository(
              apiClient: adminApi,
              authSession: adminAuth,
            ),
            billingRepository:
                BillingRepository(apiClient: adminApi, authSession: adminAuth),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Chẩn đoán hệ thống'), findsOneWidget);
      await tester.ensureVisible(find.text('Chẩn đoán hệ thống'));
      await tester.pump();
      await tester.tap(find.text('Chẩn đoán hệ thống'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Xóa cache tổng hợp'), findsOneWidget);
      expect(find.text('Đặt lại mạch nguồn'), findsWidgets);
      final diagList = find
          .descendant(
            of: find.byType(RefreshIndicator),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('suoni'),
        200,
        scrollable: diagList,
      );
      expect(find.text('suoni'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    test('AdminDiagnosticsSnapshot parses per-route httpRouteMetrics in single fetchAdminDiagnostics call',
        () async {
      var requestCount = 0;
      final mockClient = MockClient((request) async {
        requestCount += 1;
        if (request.url.path == '/v1/admin/diagnostics') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'status': 'ok',
              'uptimeSeconds': 900,
              'memory': {'rssMb': 90.0, 'heapUsedMb': 42.0},
              'checks': const {},
              'providers': const [],
              'httpMetrics': {
                'requests': 200,
                'errors4xx': 3,
                'errors5xx': 1,
                'errorRate': 0.02,
                'avgMs': 38.5,
                'p95Ms': 180,
                'routes': [
                  {
                    'route': 'GET /v1/catalog/home',
                    'count': 120,
                    'errorCount': 0,
                    'avgMs': 24.2,
                    'p95Ms': 65,
                  },
                  {
                    'route': 'POST /v1/playback/session',
                    'count': 80,
                    'errorCount': 4,
                    'avgMs': 61.8,
                    'p95Ms': 210,
                  },
                ],
              },
              'hlsPrewarm': const {},
              'sse': const {},
              'activePlaybackLeases': 2,
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('Not Found', 404);
      });

      final auth = _TestAuthSession();
      final api =
          ApiClient(baseUrl: 'http://localhost:4000', httpClient: mockClient);
      final commercial = CommercialRepository(apiClient: api, authSession: auth);

      final snapshot = await commercial.fetchAdminDiagnostics();
      expect(requestCount, 1);
      expect(snapshot.httpRouteMetrics, hasLength(2));
      expect(snapshot.httpRouteMetrics[0].route, 'GET /v1/catalog/home');
      expect(snapshot.httpRouteMetrics[0].p95Ms, 65);
      expect(snapshot.httpRouteMetrics[1].route, 'POST /v1/playback/session');
      expect(snapshot.httpRouteMetrics[1].errorCount, 4);
      expect(snapshot.httpRouteMetrics[1].p95Ms, 210);

      // Also verify http.routes payload shape is supported directly.
      final fromHttpBlock = AdminDiagnosticsSnapshot.fromJson({
        'status': 'ok',
        'uptimeSeconds': 10,
        'http': {
          'requests': 10,
          'p95Ms': 95,
          'routes': [
            {
              'route': 'GET /v1/search',
              'count': 10,
              'errorCount': 0,
              'avgMs': 19.0,
              'p95Ms': 95,
            },
          ],
        },
      });
      expect(fromHttpBlock.httpMetrics.p95Ms, 95);
      expect(fromHttpBlock.httpRouteMetrics, hasLength(1));
      expect(fromHttpBlock.httpRouteMetrics.single.route, 'GET /v1/search');
    });

    test('AccountViewModel verifies Kids PIN before createProfile so wrong PIN leaves no orphan profile',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('acct_kids_pin_');
      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(tempDir.path, 'vault.db'),
      );
      addTearDown(() async {
        await db.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final store = _MemSecureStore();
      final profileRepo = ProfileRepository(localDb: db, secureStore: store);
      await profileRepo.load();
      await profileRepo.setKidsPin('1234');
      final kidsProfile = await profileRepo.createProfile(
        name: 'Bé Na',
        isKids: true,
      );
      await profileRepo.switchProfile(kidsProfile.id);
      expect(profileRepo.activeProfile.isKids, isTrue);

      final settingsRepo = SettingsRepository(localDb: db);
      await settingsRepo.load();
      final auth = _TestAuthSession(signedIn: false);
      final api = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      final vm = AccountViewModel(
        authSession: auth,
        billingRepository: BillingRepository(apiClient: api, authSession: auth),
        settingsRepository: settingsRepo,
        profileRepository: profileRepo,
      );
      addTearDown(vm.dispose);

      final countBefore = profileRepo.profiles.length;
      final wrongPinErr = await vm.createViewerProfile(
        name: 'Hồ Sơ Người Lớn',
        isKids: false,
        avatarColorHex: 0xFFEAB308,
        pin: '9999',
      );
      expect(wrongPinErr, isNotNull);
      expect(profileRepo.profiles.length, countBefore);
      expect(profileRepo.activeProfile.id, kidsProfile.id);

      final okErr = await vm.createViewerProfile(
        name: 'Hồ Sơ Người Lớn',
        isKids: false,
        avatarColorHex: 0xFFEAB308,
        kidsPin: '1234',
      );
      expect(okErr, isNull);
      expect(profileRepo.profiles.length, countBefore + 1);
      expect(profileRepo.activeProfile.name, 'Hồ Sơ Người Lớn');
      expect(profileRepo.activeProfile.isKids, isFalse);
    });

    test('ScheduleViewModel passes isKids: true to both fetchReleaseSchedule and fetchUpcomingCatalog',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('sched_vm_kids_');
      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(tempDir.path, 'vault.db'),
      );
      addTearDown(() async {
        await db.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final profileRepo = ProfileRepository(
        localDb: db,
        secureStore: _MemSecureStore(),
      );
      await profileRepo.load();
      final kids = await profileRepo.createProfile(name: 'Bé Bi', isKids: true);
      await profileRepo.switchProfile(kids.id);

      final requestedUris = <Uri>[];
      final mockClient = MockClient((request) async {
        requestedUris.add(request.url);
        if (request.url.path == '/v1/catalog/schedule') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'days': const [],
              'upcomingTotal': 0,
              'upcomingGroups': const [],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.url.path == '/v1/catalog/upcoming') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'total': 1,
              'groups': [
                {
                  'key': '2027-01',
                  'year': 2027,
                  'month': 1,
                  'label': 'Tháng 1/2027',
                  'count': 1,
                  'items': [
                    {
                      'id': 'kids-up-1',
                      'slug': 'doraemon-movie-2027',
                      'type': 'movie',
                      'title': 'Doraemon Movie 2027',
                      'genres': [
                        {'id': 'g1', 'slug': 'hoat-hinh', 'name': 'Hoạt Hình'},
                      ],
                    },
                  ],
                },
              ],
              'availableYears': [2027],
              'availableMonths': [
                {
                  'key': '2027-01',
                  'year': 2027,
                  'month': 1,
                  'label': 'Tháng 1/2027',
                  'count': 1,
                },
              ],
            })),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('Not Found', 404);
      });

      final api = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: mockClient,
      );
      final vm = ScheduleViewModel(
        catalogRepository: CatalogRepository(apiClient: api),
        profileRepository: profileRepo,
      );
      addTearDown(vm.dispose);

      await vm.load();

      final scheduleReq = requestedUris.firstWhere(
        (u) => u.path == '/v1/catalog/schedule',
      );
      final upcomingReq = requestedUris.firstWhere(
        (u) => u.path == '/v1/catalog/upcoming',
      );
      expect(scheduleReq.queryParameters['kids'], '1');
      expect(upcomingReq.queryParameters['kids'], '1');
      expect(vm.upcomingTotal, 1);
      expect(vm.upcomingGroups.single.items.single.slug, 'doraemon-movie-2027');
    });
  });
}
