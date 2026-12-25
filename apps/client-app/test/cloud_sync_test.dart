import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/billing_repository.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/coin_repository.dart';
import 'package:movie_client_app/data/repositories/playback_repository.dart';
import 'package:movie_client_app/data/repositories/profile_repository.dart';
import 'package:movie_client_app/data/repositories/settings_repository.dart';
import 'package:movie_client_app/data/repositories/user_sync_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/google_play_billing_service.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/data/services/secure_key_value_store.dart';
import 'package:movie_client_app/domain/models/app_settings.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/features/account/account_screen.dart';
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
  _TestAuthSession({
    this.signedIn = true,
    this.userId = 'user-sync-1',
  });

  bool signedIn;
  String userId;
  String email = 'sync.user@example.com';

  void setSignedIn(bool next, {String? userId, String? email}) {
    signedIn = next;
    if (userId != null) this.userId = userId;
    if (email != null) this.email = email;
    notifyListeners();
  }

  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => signedIn ? email : null;

  @override
  AuthSession? get currentSession => null;

  @override
  String? get currentUserId => signedIn ? userId : null;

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
  String getDeviceName() => 'Sync-Test-PC';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-sync-test-001';

  @override
  String getPlatformName() => 'windows';

  @override
  Future<String?> getValidAccessToken() async =>
      signedIn ? 'jwt-sync-token' : null;

  @override
  Future<void> initialize() async {}

  @override
  bool get isSignedIn => signedIn;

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
  Future<void> deleteAccount() async {
    await signOut();
  }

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

http.Response _json(Object body, [int status = 200]) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  sqfliteFfiInit();

  late Directory tempDir;
  late String dbPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cloud_sync_test_');
    dbPath = p.join(tempDir.path, 'sync_vault.db');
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
          // Best-effort cleanup on Windows SQLite handles.
        }
      }
    }
  });

  group('UserSyncRepository bootstrap & hydration', () {
    test('skips sync cleanly when signed out', () async {
      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: dbPath,
      );
      addTearDown(db.close);

      var called = false;
      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: MockClient((_) async {
          called = true;
          return _json({});
        }),
      );
      final auth = _TestAuthSession(signedIn: false);
      final store = _InMemorySecureStore();
      final profileRepo = ProfileRepository(localDb: db, secureStore: store);
      final settingsRepo = SettingsRepository(localDb: db);
      final coinRepo = CoinRepository(apiClient: apiClient, authSession: auth);

      final syncRepo = UserSyncRepository(
        apiClient: apiClient,
        authSession: auth,
        localDb: db,
        secureStore: store,
        profileRepository: profileRepo,
        settingsRepository: settingsRepo,
        coinRepository: coinRepo,
      );

      await syncRepo.syncNow();
      expect(called, isFalse);
      expect(syncRepo.isSyncing, isFalse);
      expect(syncRepo.lastSyncError, isNull);
      expect(syncRepo.lastSyncedAt, isNull);
    });

    test('bootstrap uploads local state and hydrates cloud snapshot', () async {
      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: dbPath,
      );
      addTearDown(db.close);

      final store = _InMemorySecureStore();
      final auth = _TestAuthSession(signedIn: true);

      // Seed local guest data before login sync.
      await db.upsertWatchProgress(
        ContinueWatchingItem(
          episodeId: 'ep-local-1',
          titleId: 'title-local-1',
          titleSlug: 'phim-cuc-bo',
          episodeSlug: 'tap-1',
          title: 'Phim Cục Bộ',
          episodeTitle: 'Tập 1',
          posterUrl: 'https://cdn.example.com/local.jpg',
          positionSeconds: 180,
          durationSeconds: 1500,
          completed: false,
          updatedAt: DateTime.utc(2026, 11, 20),
        ),
      );
      await db.upsertWatchlist(
        const TitleSummary(
          id: 'title-local-1',
          slug: 'phim-cuc-bo',
          type: TitleType.movie,
          title: 'Phim Cục Bộ',
          genres: [],
        ),
      );
      await db.addSearchQuery('hành động');

      Map<String, dynamic>? capturedRequestBody;
      String? capturedFingerprintHeader;

      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        tokenProvider: auth.getValidAccessToken,
        httpClient: MockClient((request) async {
          if (request.url.path == '/v1/activity/sync/bootstrap' &&
              request.method == 'POST') {
            capturedFingerprintHeader = request.headers['x-device-fingerprint'];
            capturedRequestBody =
                jsonDecode(request.body) as Map<String, dynamic>;
            return _json({
              'syncedAt': '2026-11-28T11:15:00.000Z',
              'activeProfileId': 'kids-1',
              'profiles': [
                {
                  'id': 'default',
                  'name': 'Chính',
                  'avatarColorHex': 4293571336,
                  'isKids': false,
                  'createdAt': '2026-11-01T00:00:00.000Z',
                },
                {
                  'id': 'kids-1',
                  'name': 'Bé Na',
                  'avatarColorHex': 4281915384,
                  'isKids': true,
                  'createdAt': '2026-11-10T00:00:00.000Z',
                },
              ],
              'settings': {
                'preferredServerLanguage': 'thuyet-minh',
                'defaultQuality': '1080p',
                'autoPlayNext': false,
                'subtitleFontSize': 26.0,
                'subtitleColorHex': 4293571336,
                'subtitleBgOpacity': 0.8,
              },
              'hasKidsPin': true,
              'kidsPinHash': 'cloud-salt:cloud-hash',
              'watchProgress': [
                {
                  'profileId': 'kids-1',
                  'episodeId': 'ep-cloud-2',
                  'titleId': 'title-cloud-2',
                  'titleSlug': 'doraemon',
                  'episodeSlug': 'tap-2',
                  'title': 'Doraemon',
                  'episodeTitle': 'Tập 2',
                  'posterUrl': 'https://cdn.example.com/doraemon.jpg',
                  'positionSeconds': 420,
                  'durationSeconds': 1400,
                  'completed': false,
                  'updatedAt': '2026-11-28T10:00:00.000Z',
                },
              ],
              'watchlist': [
                {
                  'profileId': 'kids-1',
                  'id': 'title-cloud-2',
                  'slug': 'doraemon',
                  'type': 'series',
                  'title': 'Doraemon',
                  'genres': [
                    {'id': 'g-1', 'slug': 'hoat-hinh', 'name': 'Hoạt hình'},
                  ],
                },
              ],
              'searchHistoryByProfile': {
                'default': ['tìm mới nhất', 'hành động'],
                'kids-1': ['hoạt hình'],
              },
              'wallet': {
                'balance': 95,
                'lifetimeEarned': 120,
                'lifetimeSpent': 25,
                'streakDays': 4,
                'canCheckInToday': false,
                'unlockedEpisodeIds': ['ep-unlocked-9'],
              },
              'mergedCoins': 45,
              'mergedUnlocks': 1,
            });
          }
          return _json({'message': 'Not found'}, 404);
        }),
      );

      final profileRepo = ProfileRepository(
        localDb: db,
        secureStore: store,
        apiClient: apiClient,
        authSession: auth,
      );
      await profileRepo.load();

      final settingsRepo = SettingsRepository(
        localDb: db,
        activeProfileIdProvider: () => profileRepo.activeProfileId,
        apiClient: apiClient,
        authSession: auth,
      );
      await settingsRepo.load();

      final coinRepo = CoinRepository(apiClient: apiClient, authSession: auth);
      final syncRepo = UserSyncRepository(
        apiClient: apiClient,
        authSession: auth,
        localDb: db,
        secureStore: store,
        profileRepository: profileRepo,
        settingsRepository: settingsRepo,
        coinRepository: coinRepo,
      );

      await syncRepo.syncNow();

      expect(capturedFingerprintHeader, 'fp-sync-test-001');
      expect(capturedRequestBody?['deviceFingerprint'], 'fp-sync-test-001');
      expect((capturedRequestBody?['watchProgress'] as List).length, 1);
      expect((capturedRequestBody?['watchlist'] as List).length, 1);
      expect((capturedRequestBody?['searchHistory'] as List).length, 1);

      expect(syncRepo.isSyncing, isFalse);
      expect(syncRepo.lastSyncError, isNull);
      expect(syncRepo.lastMergedCoins, 45);
      expect(syncRepo.lastSyncedAt, DateTime.utc(2026, 11, 28, 11, 15));

      expect(profileRepo.activeProfileId, 'kids-1');
      expect(profileRepo.isKidsMode, isTrue);
      expect(profileRepo.hasKidsPin, isTrue);
      expect(await profileRepo.readKidsPinHash(), 'cloud-salt:cloud-hash');
      expect(profileRepo.profiles.map((p) => p.id), containsAll(['default', 'kids-1']));

      expect(settingsRepo.current.preferredServerLanguage, 'thuyet-minh');
      expect(settingsRepo.current.defaultQuality, '1080p');
      expect(settingsRepo.current.autoPlayNext, isFalse);

      expect(coinRepo.balance, 95);
      expect(coinRepo.currentWallet?.unlockedEpisodeIds, ['ep-unlocked-9']);

      final kidsProgress = await db.listContinueWatching(profileId: 'kids-1');
      expect(kidsProgress.map((e) => e.episodeId), ['ep-cloud-2']);

      final kidsWatchlist = await db.listWatchlist(profileId: 'kids-1');
      expect(kidsWatchlist.map((e) => e.slug), ['doraemon']);

      expect(
        await db.listSearchHistory(profileId: 'default'),
        ['tìm mới nhất', 'hành động'],
      );
      expect(await db.listSearchHistory(profileId: 'kids-1'), ['hoạt hình']);
    });

    test('captures error safely when server is unreachable', () async {
      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: dbPath,
      );
      addTearDown(db.close);

      final store = _InMemorySecureStore();
      final auth = _TestAuthSession(signedIn: true);
      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: MockClient((_) async => _json({'message': 'Server down'}, 503)),
      );
      final profileRepo = ProfileRepository(localDb: db, secureStore: store);
      final settingsRepo = SettingsRepository(localDb: db);
      final coinRepo = CoinRepository(apiClient: apiClient, authSession: auth);

      final syncRepo = UserSyncRepository(
        apiClient: apiClient,
        authSession: auth,
        localDb: db,
        secureStore: store,
        profileRepository: profileRepo,
        settingsRepository: settingsRepo,
        coinRepository: coinRepo,
      );

      await syncRepo.syncNow();
      expect(syncRepo.isSyncing, isFalse);
      expect(syncRepo.lastSyncError, isNotNull);
      expect(syncRepo.lastSyncedAt, isNull);
    });
  });

  group('Write-through cloud sync across repositories', () {
    test('Profile, Settings, Catalog, Playback, and Coin write-through endpoints',
        () async {
      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: dbPath,
      );
      addTearDown(db.close);

      final store = _InMemorySecureStore();
      final auth = _TestAuthSession(signedIn: true);
      final recordedCalls = <({String method, String path, Map<String, String> query, Map<String, dynamic>? body})>[];

      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        tokenProvider: auth.getValidAccessToken,
        httpClient: MockClient((request) async {
          Map<String, dynamic>? body;
          if (request.body.isNotEmpty) {
            body = jsonDecode(request.body) as Map<String, dynamic>;
          }
          recordedCalls.add((
            method: request.method,
            path: Uri.decodeComponent(request.url.path),
            query: request.url.queryParameters,
            body: body,
          ));

          if (request.url.path == '/v1/coins/merge-guest') {
            return _json({
              'mergedCoins': 30,
              'mergedUnlocks': 1,
              'wallet': {
                'balance': 80,
                'unlockedEpisodeIds': ['ophim:ep-4'],
              },
            });
          }
          if (request.url.path.startsWith('/v1/activity/watchlist/')) {
            return _json({'saved': true, 'removed': true});
          }
          return _json({'ok': true});
        }),
      );

      final profileRepo = ProfileRepository(
        localDb: db,
        secureStore: store,
        apiClient: apiClient,
        authSession: auth,
      );
      await profileRepo.load();

      final created = await profileRepo.createProfile(
        name: 'Gia đình',
        isKids: false,
      );
      await profileRepo.updateProfile(created, name: 'Cả nhà');
      await profileRepo.switchProfile(created.id);
      await profileRepo.setKidsPin('1234');
      await profileRepo.clearKidsPin('1234');
      await profileRepo.deleteProfile(created.id);

      final settingsRepo = SettingsRepository(
        localDb: db,
        activeProfileIdProvider: () => profileRepo.activeProfileId,
        apiClient: apiClient,
        authSession: auth,
      );
      await settingsRepo.load();
      await settingsRepo.update(
        const AppSettings(preferredServerLanguage: 'long-tieng'),
      );
      await settingsRepo.clearWatchHistory();
      await settingsRepo.clearSearchHistory();

      final catalogRepo = CatalogRepository(
        apiClient: apiClient,
        localDb: db,
        activeProfileIdProvider: () => profileRepo.activeProfileId,
        authSession: auth,
      );
      const summary = TitleSummary(
        id: 'ophim:123',
        slug: 'dao-hai-tac',
        type: TitleType.series,
        title: 'Đảo Hải Tặc',
        genres: [],
      );
      await catalogRepo.saveToWatchlist(summary, syncRemote: true);
      await catalogRepo.removeFromWatchlist(summary.id, syncRemote: true);
      await catalogRepo.recordSearchQuery('one piece');
      await catalogRepo.removeSearchQuery('one piece');
      await catalogRepo.removeLocalContinueWatching('ophim:ep-1');

      final playbackRepo = PlaybackRepository(
        apiClient: apiClient,
        authSession: auth,
        localDb: db,
        activeProfileIdProvider: () => profileRepo.activeProfileId,
      );
      await playbackRepo.saveWatchProgress(
        episodeId: 'ophim:ep-live-1',
        titleId: 'ophim:123',
        titleSlug: 'dao-hai-tac',
        episodeSlug: 'tap-1',
        title: 'Đảo Hải Tặc',
        episodeTitle: 'Tập 1',
        posterUrl: 'https://cdn.example.com/poster.jpg',
        positionSeconds: 250,
        durationSeconds: 1400,
        completed: false,
      );

      final coinRepo = CoinRepository(apiClient: apiClient, authSession: auth);
      await coinRepo.mergeGuestWallet();
      expect(coinRepo.balance, 80);

      // Flush background microtasks for unawaited write-through calls.
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(
        recordedCalls.any(
          (c) =>
              c.method == 'PUT' &&
              c.path == '/v1/activity/profiles/${created.id}' &&
              c.body?['name'] == 'Cả nhà',
        ),
        isTrue,
      );
      expect(
        recordedCalls.any(
          (c) =>
              c.method == 'DELETE' &&
              c.path == '/v1/activity/profiles/${created.id}',
        ),
        isTrue,
      );
      expect(
        recordedCalls.any(
          (c) =>
              c.method == 'PUT' &&
              c.path == '/v1/activity/settings' &&
              c.body?['settings'] != null,
        ),
        isTrue,
      );
      expect(
        recordedCalls.any(
          (c) =>
              c.method == 'DELETE' &&
              c.path == '/v1/activity/progress' &&
              c.query['profileId'] == 'default',
        ),
        isTrue,
      );
      expect(
        recordedCalls.any(
          (c) =>
              c.method == 'PUT' &&
              c.path == '/v1/activity/watchlist/${summary.id}' &&
              c.body?['titleSlug'] == 'dao-hai-tac' &&
              c.body?['title'] == 'Đảo Hải Tặc' &&
              c.body?['profileId'] == 'default',
        ),
        isTrue,
      );
      expect(
        recordedCalls.any(
          (c) =>
              c.method == 'POST' &&
              c.path == '/v1/activity/search-history' &&
              c.body?['query'] == 'one piece',
        ),
        isTrue,
      );
      expect(
        recordedCalls.any(
          (c) =>
              c.method == 'DELETE' &&
              c.path == '/v1/activity/search-history' &&
              c.query['query'] == 'one piece',
        ),
        isTrue,
      );
      expect(
        recordedCalls.any(
          (c) =>
              c.method == 'DELETE' &&
              c.path == '/v1/activity/progress/ophim:ep-1' &&
              c.query['profileId'] == 'default',
        ),
        isTrue,
      );
      expect(
        recordedCalls.any(
          (c) =>
              c.method == 'PUT' &&
              c.path == '/v1/activity/progress' &&
              c.body?['episodeId'] == 'ophim:ep-live-1' &&
              c.body?['titleSlug'] == 'dao-hai-tac' &&
              c.body?['completed'] == false,
        ),
        isTrue,
      );
      expect(
        recordedCalls.any(
          (c) =>
              c.method == 'POST' &&
              c.path == '/v1/coins/merge-guest' &&
              c.body?['deviceFingerprint'] == 'fp-sync-test-001',
        ),
        isTrue,
      );
    });
  });

  group('AccountScreen Cloud Sync UI', () {
    testWidgets('shows Vietnamese cloud sync card and triggers manual sync',
        (tester) async {
      late LocalOfflineDb db;
      late ProfileRepository profileRepo;
      late SettingsRepository settingsRepo;
      late CoinRepository coinRepo;
      late UserSyncRepository syncRepo;
      late BillingRepository billingRepo;
      final store = _InMemorySecureStore();
      final auth = _TestAuthSession(signedIn: true);
      var syncCalls = 0;

      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        tokenProvider: auth.getValidAccessToken,
        httpClient: MockClient((request) async {
          final path = request.url.path;
          if (path == '/v1/auth/me') {
            return _json({
              'id': 'user-sync-1',
              'email': 'sync.user@example.com',
              'displayName': 'Người Xem',
              'role': 'viewer',
            });
          }
          if (path == '/v1/devices/register') {
            return _json({
              'id': 'dev-1',
              'deviceFingerprint': 'fp-sync-test-001',
              'platform': 'windows',
              'deviceName': 'Sync-Test-PC',
              'lastActiveAt': '2026-11-28T11:00:00.000Z',
              'isRevoked': false,
            });
          }
          if (path == '/v1/devices') {
            return _json([]);
          }
          if (path == '/v1/coins/wallet') {
            return _json({'balance': 50});
          }
          if (path == '/v1/activity/sync/bootstrap') {
            syncCalls += 1;
            return _json({
              'syncedAt': '2026-11-28T11:30:00.000Z',
              'activeProfileId': 'default',
              'profiles': [],
              'mergedCoins': 25,
              'wallet': {'balance': 75},
            });
          }
          return _json({});
        }),
      );

      await tester.runAsync(() async {
        db = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: dbPath,
        );
        profileRepo = ProfileRepository(localDb: db, secureStore: store);
        await profileRepo.load();
        settingsRepo = SettingsRepository(localDb: db);
        await settingsRepo.load();
        coinRepo = CoinRepository(apiClient: apiClient, authSession: auth);
        syncRepo = UserSyncRepository(
          apiClient: apiClient,
          authSession: auth,
          localDb: db,
          secureStore: store,
          profileRepository: profileRepo,
          settingsRepository: settingsRepo,
          coinRepository: coinRepo,
        );
        billingRepo = BillingRepository(
          apiClient: apiClient,
          authSession: auth,
          googlePlayService: GooglePlayBillingService(),
        );
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: AccountScreen(
            authSession: auth,
            billingRepository: billingRepo,
            settingsRepository: settingsRepo,
            profileRepository: profileRepo,
            coinRepository: coinRepo,
            userSyncRepository: syncRepo,
          ),
        ),
      );
      for (var i = 0; i < 50 && coinRepo.balance == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }

      expect(find.text('Đồng bộ đám mây'), findsOneWidget);
      expect(find.text('Đồng bộ ngay'), findsOneWidget);

      await tester.ensureVisible(find.text('Đồng bộ ngay'));
      await tester.pump();
      await tester.tap(find.text('Đồng bộ ngay'));
      await tester.pump();
      for (var i = 0;
          i < 50 &&
              syncRepo.lastSyncedAt == null &&
              syncRepo.lastSyncError == null;
          i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }

      expect(syncRepo.lastSyncError, isNull);
      expect(syncCalls, 1);
      expect(
        find.text('Đã gộp +25 Xu từ thiết bị vào tài khoản'),
        findsOneWidget,
      );
      expect(find.text('75 Xu'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(() => db.close());
    });
  });

  group('Cloud Sync Web & Reconciliation fixes', () {
    test(
        'parses object-format searchHistoryByProfile, reconciles cloud deletions, and resets cache across accounts',
        () async {
      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: dbPath,
      );
      addTearDown(db.close);

      final store = _InMemorySecureStore();
      final auth = _TestAuthSession(signedIn: true, userId: 'user-a');

      // Seed stale local data for user-a (profile, watch progress, watchlist, search history).
      await db.upsertWatchProgress(
        ContinueWatchingItem(
          episodeId: 'ep-stale',
          titleId: 'title-stale',
          titleSlug: 'phim-cu',
          episodeSlug: 'tap-1',
          title: 'Phim Cũ',
          episodeTitle: 'Tập 1',
          positionSeconds: 100,
          durationSeconds: 1000,
          completed: false,
          updatedAt: DateTime.utc(2026, 11, 1),
        ),
      );
      await db.upsertWatchlist(
        const TitleSummary(
          id: 'title-stale',
          slug: 'phim-cu',
          type: TitleType.movie,
          title: 'Phim Cũ',
          genres: [],
        ),
      );
      await db.addSearchQuery('từ khóa cũ');

      var activeUser = 'user-a';
      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        tokenProvider: auth.getValidAccessToken,
        httpClient: MockClient((request) async {
          if (request.url.path == '/v1/activity/sync/bootstrap') {
            if (activeUser == 'user-a') {
              return _json({
                'syncedAt': '2026-11-28T12:00:00.000Z',
                'activeProfileId': 'default',
                'profiles': [
                  {
                    'id': 'default',
                    'name': 'Chính',
                    'avatarColorHex': 4293571336,
                    'isKids': false,
                    'createdAt': '2026-11-01T00:00:00.000Z',
                  },
                ],
                'settings': const AppSettings().toJson(),
                'kidsPinHash': null,
                'watchProgress': [],
                'watchlist': [],
                'searchHistoryByProfile': {
                  'default': [
                    {'query': 'conan', 'searchedAt': '2026-11-28T11:55:00.000Z'},
                    {'query': 'doraemon', 'searchedAt': '2026-11-28T11:50:00.000Z'},
                  ],
                },
                'wallet': {'balance': 10},
                'mergedCoins': 0,
              });
            }
            return _json({
              'syncedAt': '2026-11-28T12:10:00.000Z',
              'activeProfileId': 'default',
              'profiles': [
                {
                  'id': 'default',
                  'name': 'Chính',
                  'avatarColorHex': 4293571336,
                  'isKids': false,
                  'createdAt': '2026-11-01T00:00:00.000Z',
                },
              ],
              'settings': const AppSettings().toJson(),
              'kidsPinHash': null,
              'watchProgress': [],
              'watchlist': [],
              'searchHistoryByProfile': {
                'default': [
                  {'query': 'phim mới B', 'searchedAt': '2026-11-28T12:09:00.000Z'},
                ],
              },
              'wallet': {'balance': 50},
              'mergedCoins': 0,
            });
          }
          return _json({});
        }),
      );

      final profileRepo = ProfileRepository(
        localDb: db,
        secureStore: store,
        apiClient: apiClient,
        authSession: auth,
      );
      await profileRepo.load();
      final settingsRepo = SettingsRepository(
        localDb: db,
        activeProfileIdProvider: () => profileRepo.activeProfileId,
        apiClient: apiClient,
        authSession: auth,
      );
      await settingsRepo.load();
      final coinRepo = CoinRepository(apiClient: apiClient, authSession: auth);
      final syncRepo = UserSyncRepository(
        apiClient: apiClient,
        authSession: auth,
        localDb: db,
        secureStore: store,
        profileRepository: profileRepo,
        settingsRepository: settingsRepo,
        coinRepository: coinRepo,
      );

      await syncRepo.syncNow();
      expect(syncRepo.syncVersion, 1);
      expect(await db.listContinueWatching(profileId: 'default'), isEmpty);
      expect(await db.listWatchlist(profileId: 'default'), isEmpty);
      expect(
        await db.listSearchHistory(profileId: 'default'),
        ['conan', 'doraemon'],
      );

      // Switch to user-b -> should clear user-a local cache first and reconcile user-b snapshot.
      activeUser = 'user-b';
      auth.setSignedIn(true, userId: 'user-b', email: 'b@example.com');
      await syncRepo.syncNow();
      expect(syncRepo.syncVersion, 2);
      expect(coinRepo.balance, 50);
      expect(
        await db.listSearchHistory(profileId: 'default'),
        ['phim mới B'],
      );

      // Sign out -> clears local user sync data & wallet cache.
      await syncRepo.clearLocalUserDataOnSignOut();
      expect(syncRepo.syncVersion, 3);
      expect(coinRepo.balance, isNull);
      expect(await db.listSearchHistory(profileId: 'default'), isEmpty);
    });

    test('CatalogRepository.saveToWatchlist sends full TitleSummary payload and reconciles remote deletions',
        () async {
      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: dbPath,
      );
      addTearDown(db.close);

      final auth = _TestAuthSession(signedIn: true);
      Map<String, dynamic>? putWatchlistBody;
      var remoteWatchlist = <Map<String, dynamic>>[];

      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        tokenProvider: auth.getValidAccessToken,
        httpClient: MockClient((request) async {
          if (request.method == 'PUT' &&
              request.url.path.startsWith('/v1/activity/watchlist/')) {
            putWatchlistBody =
                jsonDecode(request.body) as Map<String, dynamic>;
            return _json({'saved': true});
          }
          if (request.method == 'GET' &&
              request.url.path == '/v1/activity/watchlist') {
            return _json(remoteWatchlist);
          }
          if (request.method == 'GET' &&
              request.url.path == '/v1/activity/search-history') {
            return _json([
              {'query': 'one piece', 'searchedAt': '2026-11-28T10:00:00.000Z'},
            ]);
          }
          return _json({});
        }),
      );

      final catalogRepo = CatalogRepository(
        apiClient: apiClient,
        localDb: db,
        authSession: auth,
      );

      const summary = TitleSummary(
        id: 't-100',
        slug: 'mai',
        type: TitleType.movie,
        title: 'Mai',
        posterUrl: 'https://cdn.example.com/mai.jpg',
        releaseYear: 2024,
        genres: [Genre(id: 'g1', slug: 'tam-ly', name: 'Tâm lý')],
      );

      await catalogRepo.saveToWatchlist(summary, syncRemote: true);
      expect(putWatchlistBody?['id'], 't-100');
      expect(putWatchlistBody?['slug'], 'mai');
      expect(putWatchlistBody?['posterUrl'], 'https://cdn.example.com/mai.jpg');
      expect(putWatchlistBody?['releaseYear'], 2024);

      // Remote deleted the item -> fetchWatchlist(includeRemote: true) reconciles local DB.
      remoteWatchlist = [];
      final fetched = await catalogRepo.fetchWatchlist(includeRemote: true);
      expect(fetched, isEmpty);
      expect(await db.listWatchlist(), isEmpty);

      final history = await catalogRepo.getSearchHistory();
      expect(history, ['one piece']);
    });
  });
}
