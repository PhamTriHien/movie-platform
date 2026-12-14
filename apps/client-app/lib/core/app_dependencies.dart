import 'dart:async';

import '../data/repositories/auth_repository.dart';
import '../data/repositories/billing_repository.dart';
import '../data/repositories/catalog_repository.dart';
import '../data/repositories/coin_repository.dart';
import '../data/repositories/commercial_repository.dart';
import '../data/repositories/offline_repository.dart';
import '../data/repositories/playback_repository.dart';
import '../data/repositories/profile_repository.dart';
import '../data/repositories/review_repository.dart';
import '../data/repositories/settings_repository.dart';
import '../data/repositories/user_sync_repository.dart';
import '../data/repositories/watch_party_repository.dart';
import '../data/services/api_client.dart';
import '../data/services/auth_service.dart';
import '../data/services/deep_link_service.dart';
import '../data/services/google_play_billing_service.dart';
import '../data/services/local_offline_db.dart';
import '../data/services/platform_window_service.dart';
import '../data/services/secure_key_value_store.dart';
import '../domain/ports/auth_session_port.dart';
import '../domain/ports/window_control_port.dart';
import '../offline/desktop_offline_vault.dart';
import '../player/android_media3_offline_bridge.dart';
import '../player/app_player_engine.dart';

class AppDependencies {
  AppDependencies._({
    required this.authRepository,
    required this.catalogRepository,
    required this.playbackRepository,
    required this.billingRepository,
    required this.coinRepository,
    required this.offlineRepository,
    required this.reviewRepository,
    required this.settingsRepository,
    required this.profileRepository,
    required this.userSyncRepository,
    required this.commercialRepository,
    required this.watchPartyRepository,
    required this.deepLinkService,
    required this.windowControl,
    required this.playerEngineFactory,
  });

  factory AppDependencies.create() {
    final secureStore = createPlatformSecureStore();
    final authService = AuthService(secureStorage: secureStore);
    final authRepository = AuthRepository(
      authService: authService,
      secureStore: secureStore,
    );
    final apiClient = ApiClient(
      baseUrlProvider: () => authRepository.apiBaseUrl,
      tokenProvider: authRepository.getValidAccessToken,
    );
    final localOfflineDb = LocalOfflineDb();
    final profileRepository = ProfileRepository(
      localDb: localOfflineDb,
      secureStore: secureStore,
      apiClient: apiClient,
      authSession: authRepository,
    );
    final desktopOfflineVault = DesktopOfflineVault(secureStorage: secureStore);
    final androidOfflineBridge = AndroidMedia3OfflineBridge();
    final windowControl = PlatformWindowService();
    final deepLinkService = DeepLinkService();
    final googlePlayService = GooglePlayBillingService();
    final settingsRepository = SettingsRepository(
      localDb: localOfflineDb,
      activeProfileIdProvider: () => profileRepository.activeProfileId,
      apiClient: apiClient,
      authSession: authRepository,
    );
    final coinRepository = CoinRepository(
      apiClient: apiClient,
      authSession: authRepository,
    );
    final userSyncRepository = UserSyncRepository(
      apiClient: apiClient,
      authSession: authRepository,
      localDb: localOfflineDb,
      secureStore: secureStore,
      profileRepository: profileRepository,
      settingsRepository: settingsRepository,
      coinRepository: coinRepository,
    );

    return AppDependencies._(
      authRepository: authRepository,
      catalogRepository: CatalogRepository(
        apiClient: apiClient,
        localDb: localOfflineDb,
        activeProfileIdProvider: () => profileRepository.activeProfileId,
        authSession: authRepository,
      ),
      playbackRepository: PlaybackRepository(
        apiClient: apiClient,
        authSession: authRepository,
        localDb: localOfflineDb,
        activeProfileIdProvider: () => profileRepository.activeProfileId,
      ),
      billingRepository: BillingRepository(
        apiClient: apiClient,
        authSession: authRepository,
        googlePlayService: googlePlayService,
      ),
      coinRepository: coinRepository,
      offlineRepository: OfflineRepository(
        apiClient: apiClient,
        authSession: authRepository,
        localDb: localOfflineDb,
        desktopVault: desktopOfflineVault,
        androidBridge: androidOfflineBridge,
      ),
      reviewRepository: ReviewRepository(
        apiClient: apiClient,
        authSession: authRepository,
      ),
      settingsRepository: settingsRepository,
      profileRepository: profileRepository,
      userSyncRepository: userSyncRepository,
      commercialRepository: CommercialRepository(
        apiClient: apiClient,
        authSession: authRepository,
      ),
      watchPartyRepository: WatchPartyRepository(apiClient: apiClient),
      deepLinkService: deepLinkService,
      windowControl: windowControl,
      playerEngineFactory: createAppPlayerEngine,
    );
  }

  final AuthSessionPort authRepository;
  final CatalogRepository catalogRepository;
  final PlaybackRepository playbackRepository;
  final BillingRepository billingRepository;
  final CoinRepository coinRepository;
  final OfflineRepository offlineRepository;
  final ReviewRepository reviewRepository;
  final SettingsRepository settingsRepository;
  final ProfileRepository profileRepository;
  final UserSyncRepository userSyncRepository;
  final CommercialRepository commercialRepository;
  final WatchPartyRepository watchPartyRepository;
  final DeepLinkService deepLinkService;
  final WindowControlPort windowControl;
  final AppPlayerEngine Function() playerEngineFactory;

  bool _autoSyncBound = false;
  bool _wasSignedIn = false;
  DateTime? _lastSyncTriggerAt;
  Timer? _deferredSyncTimer;
  String? pendingAuthError;

  String? consumePendingAuthError() {
    final err = pendingAuthError;
    pendingAuthError = null;
    return err;
  }

  void startAutoSync({bool deferInitialSync = false}) {
    if (!_autoSyncBound) {
      _autoSyncBound = true;
      _wasSignedIn = authRepository.isSignedIn;
      authRepository.addListener(_handleAuthChanged);
      billingRepository.startGooglePlayPurchaseListener(
        onSubscriptionUpdated: (_) {
          unawaited(syncIfSignedIn(minInterval: Duration.zero));
        },
      );
    }
    if (authRepository.isSignedIn) {
      if (deferInitialSync) {
        _deferredSyncTimer?.cancel();
        _deferredSyncTimer = Timer(const Duration(milliseconds: 600), () {
          _deferredSyncTimer = null;
          if (!authRepository.isSignedIn) return;
          _lastSyncTriggerAt = DateTime.now();
          unawaited(userSyncRepository.syncNow());
        });
      } else {
        _lastSyncTriggerAt = DateTime.now();
        unawaited(userSyncRepository.syncNow());
      }
    }
  }

  Future<void> syncIfSignedIn({
    Duration minInterval = const Duration(seconds: 15),
  }) async {
    if (!authRepository.isSignedIn) return;
    final now = DateTime.now();
    if (_lastSyncTriggerAt != null &&
        now.difference(_lastSyncTriggerAt!) < minInterval) {
      return;
    }
    _lastSyncTriggerAt = now;
    await userSyncRepository.syncNow();
  }

  Future<void> handleExternalStorageChange() async {
    await authRepository.reloadFromStorage();
    if (authRepository.isSignedIn) {
      await syncIfSignedIn(minInterval: const Duration(seconds: 5));
    } else if (userSyncRepository.lastSyncedAt != null) {
      await userSyncRepository.clearLocalUserDataOnSignOut();
    }
  }

  void _handleAuthChanged() {
    final nowSignedIn = authRepository.isSignedIn;
    if (nowSignedIn && !_wasSignedIn) {
      _wasSignedIn = true;
      pendingAuthError = null;
      _lastSyncTriggerAt = DateTime.now();
      unawaited(userSyncRepository.syncNow());
      return;
    }
    if (!nowSignedIn && _wasSignedIn) {
      _wasSignedIn = false;
      _lastSyncTriggerAt = null;
      unawaited(userSyncRepository.clearLocalUserDataOnSignOut());
      return;
    }
    _wasSignedIn = nowSignedIn;
  }

  Future<void> dispose() async {
    _deferredSyncTimer?.cancel();
    _deferredSyncTimer = null;
    if (_autoSyncBound) {
      authRepository.removeListener(_handleAuthChanged);
      _autoSyncBound = false;
    }
    await watchPartyRepository.disconnect();
    await billingRepository.dispose();
    await deepLinkService.dispose();
  }
}
