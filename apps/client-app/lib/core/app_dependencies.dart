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
import '../data/repositories/shorts_repository.dart';
import '../data/repositories/user_sync_repository.dart';
import '../data/repositories/watch_party_repository.dart';
import '../data/services/api_client.dart';
import '../data/services/app_update_service.dart';
import '../data/services/auth_service.dart';
import '../data/services/deep_link_service.dart';
import '../data/services/google_play_billing_service.dart';
import '../data/services/local_offline_db.dart';
import '../data/services/platform_window_service.dart';
import '../data/services/pwa_install_service.dart';
import '../data/services/realtime_events_service.dart';
import '../data/services/secure_key_value_store.dart';
import '../domain/ports/auth_session_port.dart';
import '../domain/ports/window_control_port.dart';
import '../offline/desktop_offline_vault.dart';
import '../player/android_media3_offline_bridge.dart';
import '../player/app_player_engine.dart';
import 'bootstrap/platform_bootstrap.dart';
import 'connectivity_monitor.dart';
import 'user_activity_bus.dart';

class AppDependencies {
  AppDependencies._({
    required this.authRepository,
    required this.localDb,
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
    required this.shortsRepository,
    required this.deepLinkService,
    required this.windowControl,
    required this.playerEngineFactory,
    required this.activityBus,
    required this.connectivityMonitor,
    required this.appUpdateService,
    required this.realtimeEventsService,
    required this.pwaInstallService,
  });

  factory AppDependencies.create({
    bool enableRealtimeEvents = true,
  }) {
    final activityBus = UserActivityBus();
    final secureStore = createPlatformSecureStore();
    final authService = AuthService(secureStorage: secureStore);
    final authRepository = AuthRepository(
      authService: authService,
      secureStore: secureStore,
    );
    final apiClient = ApiClient(
      baseUrlProvider: () => authRepository.apiBaseUrl,
      tokenProvider: authRepository.getValidAccessToken,
      onLocalConnectionRefused: (baseUrl) =>
          ensureLocalApiServerRunning(apiBaseUrl: baseUrl),
    );
    authRepository.attachApiClient(apiClient);
    final localOfflineDb = LocalOfflineDb();
    final profileRepository = ProfileRepository(
      localDb: localOfflineDb,
      secureStore: secureStore,
      apiClient: apiClient,
      authSession: authRepository,
    );
    ProfileRepository.registerGlobal(profileRepository);
    final desktopOfflineVault = DesktopOfflineVault(secureStorage: secureStore);
    final androidOfflineBridge = AndroidMedia3OfflineBridge();
    final windowControl = PlatformWindowService();
    final deepLinkService = DeepLinkService();
    final googlePlayService = GooglePlayBillingService();
    final connectivityMonitor = ConnectivityMonitor(
      apiBaseUrlProvider: () => authRepository.apiBaseUrl,
    );
    ConnectivityMonitor.registerGlobal(connectivityMonitor);
    final appUpdateService = AppUpdateService();
    AppUpdateService.registerShared(appUpdateService);
    final pwaInstallService = PwaInstallService();
    PwaInstallService.registerShared(pwaInstallService);
    final settingsRepository = SettingsRepository(
      localDb: localOfflineDb,
      activeProfileIdProvider: () => profileRepository.activeProfileId,
      apiClient: apiClient,
      authSession: authRepository,
      activityBus: activityBus,
    );
    final coinRepository = CoinRepository(
      apiClient: apiClient,
      authSession: authRepository,
      activityBus: activityBus,
    );
    final userSyncRepository = UserSyncRepository(
      apiClient: apiClient,
      authSession: authRepository,
      localDb: localOfflineDb,
      secureStore: secureStore,
      profileRepository: profileRepository,
      settingsRepository: settingsRepository,
      coinRepository: coinRepository,
      activityBus: activityBus,
    );
    settingsRepository.attachOnBackupImported(
      () => userSyncRepository.syncNow(forceResync: true),
    );
    final realtimeEventsService = RealtimeEventsService(
      authSession: authRepository,
      activityBus: activityBus,
      onSyncInvalidated: () => userSyncRepository.syncNow(forceResync: true),
      enableRealtimeEvents: enableRealtimeEvents,
      deviceIdProvider: authRepository.getOrCreateDeviceFingerprint,
      deviceNameProvider: authRepository.getDeviceName,
      platformProvider: authRepository.getPlatformName,
    );
    RealtimeEventsService.registerGlobal(realtimeEventsService);

    return AppDependencies._(
      authRepository: authRepository,
      localDb: localOfflineDb,
      catalogRepository: CatalogRepository(
        apiClient: apiClient,
        localDb: localOfflineDb,
        activeProfileIdProvider: () => profileRepository.activeProfileId,
        authSession: authRepository,
        userSyncRepository: userSyncRepository,
        activityBus: activityBus,
      ),
      playbackRepository: PlaybackRepository(
        apiClient: apiClient,
        authSession: authRepository,
        localDb: localOfflineDb,
        activeProfileIdProvider: () => profileRepository.activeProfileId,
        activityBus: activityBus,
      ),
      billingRepository: BillingRepository(
        apiClient: apiClient,
        authSession: authRepository,
        googlePlayService: googlePlayService,
        activityBus: activityBus,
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
        activityBus: activityBus,
      ),
      watchPartyRepository: WatchPartyRepository(apiClient: apiClient),
      shortsRepository: ShortsRepository(
        apiClient: apiClient,
        authSession: authRepository,
      ),
      deepLinkService: deepLinkService,
      windowControl: windowControl,
      playerEngineFactory: createAppPlayerEngine,
      activityBus: activityBus,
      connectivityMonitor: connectivityMonitor,
      appUpdateService: appUpdateService,
      realtimeEventsService: realtimeEventsService,
      pwaInstallService: pwaInstallService,
    );
  }

  final AuthSessionPort authRepository;
  final LocalOfflineStore localDb;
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
  final ShortsRepository shortsRepository;
  final DeepLinkService deepLinkService;
  final WindowControlPort windowControl;
  final AppPlayerEngine Function() playerEngineFactory;
  final UserActivityBus activityBus;
  final ConnectivityMonitor connectivityMonitor;
  final AppUpdateService appUpdateService;
  final RealtimeEventsService realtimeEventsService;
  final PwaInstallService pwaInstallService;

  bool _autoSyncBound = false;
  bool _wasSignedIn = false;
  String? _lastUserId;
  DateTime? _lastSyncTriggerAt;
  String? pendingAuthError;

  String? _normalizedUserId(String? userId) {
    final trimmed = userId?.trim();
    return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
  }

  String? consumePendingAuthError() {
    final err = pendingAuthError;
    pendingAuthError = null;
    return err;
  }

  void startAutoSync() {
    if (!_autoSyncBound) {
      _autoSyncBound = true;
      _wasSignedIn = authRepository.isSignedIn;
      _lastUserId = _normalizedUserId(authRepository.currentUserId);
      authRepository.addListener(_handleAuthChanged);
      billingRepository.startGooglePlayPurchaseListener(
        onSubscriptionUpdated: (_) {
          unawaited(syncIfSignedIn(minInterval: Duration.zero));
        },
      );
    }
    realtimeEventsService.start();
    if (authRepository.isSignedIn) {
      _lastSyncTriggerAt = DateTime.now();
      unawaited(userSyncRepository.syncNow());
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

  Future<void> handleExternalAuthStorageChange() async {
    await authRepository.reloadFromStorage();
  }

  Future<void> handleExternalDbStorageChange() async {
    await profileRepository.load();
    await settingsRepository.load();
    activityBus.notifyAllSynced();
  }

  Future<void> handleExternalStorageChange() async {
    await handleExternalAuthStorageChange();
  }

  Future<void> _switchAccountAndSync(
    String expectedUserId, {
    required bool clearPreviousUser,
  }) async {
    if (clearPreviousUser) {
      await userSyncRepository.clearLocalUserDataOnSignOut();
    }
    if (!authRepository.isSignedIn ||
        _normalizedUserId(authRepository.currentUserId) != expectedUserId) {
      return;
    }
    _lastSyncTriggerAt = DateTime.now();
    await userSyncRepository.syncNow();
  }

  void _handleAuthChanged() {
    final nowSignedIn = authRepository.isSignedIn;
    final currentUserId = _normalizedUserId(authRepository.currentUserId);
    if (nowSignedIn && !_wasSignedIn) {
      _wasSignedIn = true;
      _lastUserId = currentUserId;
      pendingAuthError = null;
      _lastSyncTriggerAt = DateTime.now();
      unawaited(userSyncRepository.syncNow());
      return;
    }
    if (nowSignedIn &&
        _wasSignedIn &&
        currentUserId != null &&
        currentUserId != _lastUserId) {
      final previousUserId = _lastUserId;
      _lastUserId = currentUserId;
      pendingAuthError = null;
      _lastSyncTriggerAt = DateTime.now();
      unawaited(
        _switchAccountAndSync(
          currentUserId,
          clearPreviousUser: previousUserId != null,
        ),
      );
      return;
    }
    if (!nowSignedIn && _wasSignedIn) {
      _wasSignedIn = false;
      _lastUserId = null;
      _lastSyncTriggerAt = null;
      unawaited(userSyncRepository.clearLocalUserDataOnSignOut());
      return;
    }
    _wasSignedIn = nowSignedIn;
    _lastUserId = nowSignedIn ? currentUserId : null;
  }

  Future<void> dispose() async {
    if (_autoSyncBound) {
      authRepository.removeListener(_handleAuthChanged);
      _autoSyncBound = false;
    }
    ProfileRepository.clearGlobal(profileRepository);
    await realtimeEventsService.dispose();
    pwaInstallService.dispose();
    await watchPartyRepository.dispose();
    playbackRepository.dispose();
    await billingRepository.dispose();
    await deepLinkService.dispose();
    offlineRepository.dispose();
    connectivityMonitor.dispose();
    appUpdateService.dispose();
    if (windowControl is PlatformWindowService) {
      (windowControl as PlatformWindowService).dispose();
    }
    activityBus.dispose();
  }
}
