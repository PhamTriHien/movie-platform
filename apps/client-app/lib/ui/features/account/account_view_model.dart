import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/platform/platform_info.dart';
import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/billing_repository.dart';
import '../../../data/repositories/coin_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../data/services/oauth_loopback_listener.dart';
import '../../../data/services/oauth_relay_client.dart';
import '../../../domain/models/api_error.dart';
import '../../../domain/models/app_settings.dart';
import '../../../domain/models/auth_models.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../../domain/ports/auth_session_port.dart';

class AccountViewModel extends ChangeNotifier {
  AccountViewModel({
    required this._authSession,
    required this._billingRepository,
    required this._settingsRepository,
    this._profileRepository,
    this.coinRepository,
    this.userSyncRepository,
    this.activityBus,
    OAuthRelayClient? oauthRelayClient,
  })  : _relayClient = oauthRelayClient ?? OAuthRelayClient(),
        _ownsRelayClient = oauthRelayClient == null {
    _lastEntitlementVersion = activityBus?.entitlementVersion ?? 0;
    _lastNotificationsVersion = activityBus?.notificationsVersion ?? 0;
    _authSession.addListener(_onAuthChanged);
    _settingsRepository.addListener(_onSettingsChanged);
    _profileRepository?.addListener(_onProfilesChanged);
    coinRepository?.addListener(_onCoinChanged);
    userSyncRepository?.addListener(_onSyncChanged);
    activityBus?.addListener(_onActivityBusChanged);
  }

  final AuthSessionPort _authSession;
  final BillingRepository _billingRepository;
  final SettingsRepository _settingsRepository;
  final ProfileRepository? _profileRepository;
  final CoinRepository? coinRepository;
  final UserSyncRepository? userSyncRepository;
  final UserActivityBus? activityBus;
  final OAuthRelayClient _relayClient;
  final bool _ownsRelayClient;
  int _lastEntitlementVersion = 0;
  int _lastNotificationsVersion = 0;

  void _onActivityBusChanged() {
    if (_disposed) return;
    final bus = activityBus;
    if (bus == null) return;
    final entitlementChanged = bus.entitlementVersion != _lastEntitlementVersion;
    final notificationsChanged =
        bus.notificationsVersion != _lastNotificationsVersion;
    _lastEntitlementVersion = bus.entitlementVersion;
    _lastNotificationsVersion = bus.notificationsVersion;
    if (!entitlementChanged && !notificationsChanged) {
      return;
    }
    final wallet = coinRepository?.currentWallet;
    if (wallet != null && coinBalance != wallet.balance) {
      coinBalance = wallet.balance;
      notifyListeners();
    }
    if (_authSession.isSignedIn) {
      if (!isLoading) {
        load(preserveError: true);
      }
    } else if (wallet == null) {
      refreshCoinBalance(notify: true);
    }
  }

  bool isLoading = false;
  bool isOAuthPending = false;
  Uri? pendingOAuthUri;
  String? pendingOAuthProvider;
  int _oauthAttemptId = 0;
  OAuthRelaySession? _activeRelaySession;
  OAuthLoopbackListener? _activeLoopbackListener;
  bool _disposed = false;
  bool _wasSignedIn = false;
  String? errorMessage;
  String? infoMessage;
  String? unconfirmedEmail;
  Set<String> enabledOAuthProviders = const {'google'};
  UserProfile? profile;
  List<UserDevice> devices = const [];
  String? currentFingerprint;
  int? coinBalance;

  String _formatError(Object error) {
    if (error is DomainApiException) {
      return error.message;
    }
    return error.toString();
  }

  void setInitialError(String? message) {
    if (message == null || message.trim().isEmpty) return;
    errorMessage = message.trim();
    notifyListeners();
  }

  void _onSettingsChanged() {
    if (_disposed) return;
    notifyListeners();
  }

  void _onCoinChanged() {
    if (_disposed) return;
    coinBalance = coinRepository?.balance;
    notifyListeners();
  }

  void _onSyncChanged() {
    if (_disposed) return;
    final bus = activityBus;
    if (bus != null) {
      _lastEntitlementVersion = bus.entitlementVersion;
      _lastNotificationsVersion = bus.notificationsVersion;
    }
    coinBalance = coinRepository?.balance ?? coinBalance;
    notifyListeners();
  }

  bool get isSignedIn => _authSession.isSignedIn;
  bool get isAdmin => profile?.role.toLowerCase() == 'admin';
  bool get pendingPasswordRecovery => _authSession.pendingPasswordRecovery;
  void clearPendingPasswordRecovery() =>
      _authSession.clearPendingPasswordRecovery();
  String? get currentEmail => _authSession.currentEmail;
  String get apiBaseUrl => _authSession.apiBaseUrl;
  AppSettings get settings => _settingsRepository.current;
  List<ViewerProfile> get viewerProfiles =>
      _profileRepository?.profiles ?? const [];
  ViewerProfile? get activeViewerProfile => _profileRepository?.activeProfile;
  bool get hasKidsPin => _profileRepository?.hasKidsPin ?? false;
  bool get isSyncing => userSyncRepository?.isSyncing ?? false;
  DateTime? get lastSyncedAt => userSyncRepository?.lastSyncedAt;
  String? get lastSyncError => userSyncRepository?.lastSyncError;
  int get lastMergedCoins => userSyncRepository?.lastMergedCoins ?? 0;

  Future<void> syncNow() async {
    final repo = userSyncRepository;
    if (repo == null) return;
    await repo.syncNow();
  }

  void _onAuthChanged() {
    if (_disposed) return;
    final nowSignedIn = _authSession.isSignedIn;
    if (nowSignedIn && !_wasSignedIn) {
      _wasSignedIn = true;
      _clearPendingOAuthAsync();
      load();
      return;
    }
    _wasSignedIn = nowSignedIn;
    notifyListeners();
  }

  void _onProfilesChanged() {
    if (_disposed) return;
    notifyListeners();
  }

  Future<void> load({bool preserveError = false}) async {
    isLoading = true;
    if (!preserveError) {
      errorMessage = null;
    }
    _wasSignedIn = _authSession.isSignedIn;
    notifyListeners();

    try {
      await _profileRepository?.load();
      currentFingerprint = await _authSession.getOrCreateDeviceFingerprint();
      enabledOAuthProviders =
          await _authSession.fetchEnabledOAuthProviders();
      await refreshCoinBalance(notify: false);
      if (_authSession.isSignedIn) {
        profile = await _billingRepository.fetchProfile();
        await _billingRepository.registerCurrentDevice();
        devices = await _billingRepository.listDevices();
      } else {
        profile = null;
        devices = const [];
      }
    } catch (e) {
      errorMessage = _formatError(e);
    } finally {
      if (!_disposed) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> refreshCoinBalance({bool notify = true}) async {
    final repo = coinRepository;
    if (repo == null) return;
    try {
      final wallet = await repo.fetchWallet();
      if (_disposed) return;
      coinBalance = wallet.balance;
      if (notify) {
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> updateSettings(AppSettings next) async {
    await _settingsRepository.update(next);
    notifyListeners();
  }

  Future<void> clearWatchHistory() async {
    await _settingsRepository.clearWatchHistory();
  }

  Future<void> clearSearchHistory() async {
    await _settingsRepository.clearSearchHistory();
  }

  Future<void> signIn({
    required String email,
    required String password,
  }) async {
    isLoading = true;
    errorMessage = null;
    infoMessage = null;
    unconfirmedEmail = null;
    notifyListeners();

    try {
      await _authSession.signInWithPassword(email: email, password: password);
      await userSyncRepository?.syncNow();
      await load();
    } catch (e) {
      errorMessage = _formatError(e);
      if (e is DomainApiException && e.code == 'EMAIL_NOT_CONFIRMED') {
        unconfirmedEmail = email.trim();
      }
      isLoading = false;
      notifyListeners();
    }
  }

  Future<void> signUp({
    required String email,
    required String password,
    String? displayName,
  }) async {
    isLoading = true;
    errorMessage = null;
    infoMessage = null;
    unconfirmedEmail = null;
    notifyListeners();

    try {
      final session = await _authSession.signUp(
        email: email,
        password: password,
        displayName: displayName,
      );
      if (session == null) {
        unconfirmedEmail = email.trim();
        infoMessage =
            'Đăng ký thành công. Vui lòng kiểm tra email để xác nhận tài khoản.';
        isLoading = false;
        notifyListeners();
      } else {
        await userSyncRepository?.syncNow();
        await load();
      }
    } catch (e) {
      errorMessage = _formatError(e);
      isLoading = false;
      notifyListeners();
    }
  }

  Future<void> resendConfirmationEmail([String? email]) async {
    final target = (email ?? unconfirmedEmail ?? '').trim();
    if (target.isEmpty) return;

    isLoading = true;
    errorMessage = null;
    infoMessage = null;
    notifyListeners();

    try {
      await _authSession.resendConfirmationEmail(target);
      infoMessage =
          'Đã gửi lại email xác nhận tới $target. Vui lòng kiểm tra hộp thư (kể cả Spam).';
    } catch (e) {
      errorMessage = _formatError(e);
    } finally {
      if (!_disposed) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> revokeDevice(String deviceId) async {
    await _billingRepository.revokeDevice(deviceId);
    await load();
  }

  Future<String?> sendPasswordResetEmail(String email) async {
    try {
      await _authSession.sendPasswordResetEmail(email);
      return null;
    } catch (e) {
      return _formatError(e);
    }
  }

  Future<String?> updateProfile({
    String? displayName,
    String? avatarUrl,
  }) async {
    try {
      profile = await _billingRepository.updateProfile(
        displayName: displayName,
        avatarUrl: avatarUrl,
      );
      notifyListeners();
      return null;
    } catch (e) {
      return _formatError(e);
    }
  }

  Future<String?> changePassword(String newPassword) async {
    try {
      await _authSession.updatePassword(newPassword);
      return null;
    } catch (e) {
      return _formatError(e);
    }
  }

  Future<String?> updateApiBaseUrl(String rawUrl) async {
    try {
      await _authSession.updateApiBaseUrl(rawUrl);
      notifyListeners();
      return null;
    } catch (e) {
      return _formatError(e);
    }
  }

  Future<Uri?> prepareOAuthSignIn(String provider) async {
    errorMessage = null;
    infoMessage = null;
    notifyListeners();
    try {
      return await _authSession.startOAuthSignIn(provider);
    } catch (e) {
      errorMessage = _formatError(e);
      notifyListeners();
      return null;
    }
  }

  ({OAuthLoopbackListener? listener, OAuthRelaySession? relaySession})
      _detachPendingOAuthState() {
    _oauthAttemptId++;
    final listener = _activeLoopbackListener;
    final relaySession = _activeRelaySession;
    _activeLoopbackListener = null;
    _activeRelaySession = null;
    isOAuthPending = false;
    pendingOAuthUri = null;
    pendingOAuthProvider = null;
    return (listener: listener, relaySession: relaySession);
  }

  void _clearPendingOAuthAsync() {
    final detached = _detachPendingOAuthState();
    if (detached.listener != null) {
      unawaited(detached.listener!.cancel());
    }
    if (detached.relaySession != null) {
      unawaited(_relayClient.cancelSession(apiBaseUrl, detached.relaySession!));
    }
  }

  Future<void> cancelPendingOAuth() async {
    final detached = _detachPendingOAuthState();
    if (!_disposed) {
      notifyListeners();
    }
    if (detached.listener != null) {
      await detached.listener!.cancel();
    }
    if (detached.relaySession != null) {
      unawaited(_relayClient.cancelSession(apiBaseUrl, detached.relaySession!));
    }
  }

  Future<void> signInWithOAuthProvider(
    String provider, {
    Future<bool> Function(Uri uri)? openExternalUrl,
  }) async {
    if (_disposed || isLoading) return;
    final previous = _detachPendingOAuthState();
    final attemptId = ++_oauthAttemptId;
    errorMessage = null;
    infoMessage = null;
    notifyListeners();

    if (previous.listener != null) {
      await previous.listener!.cancel();
    }
    if (previous.relaySession != null) {
      unawaited(_relayClient.cancelSession(apiBaseUrl, previous.relaySession!));
    }
    if (_disposed || attemptId != _oauthAttemptId) return;

    try {
      if (PlatformInfo.isWeb && PlatformInfo.isEmbeddedBrowser) {
        await _signInViaRelay(provider, attemptId);
      } else if (PlatformInfo.isWeb) {
        await _signInViaWebPopupOrRedirect(provider, attemptId);
      } else if (PlatformInfo.isDesktop) {
        await _signInViaDesktopLoopback(
          provider,
          attemptId,
          openExternalUrl: openExternalUrl,
        );
      } else {
        await _signInViaMobileBrowser(
          provider,
          attemptId,
          openExternalUrl: openExternalUrl,
        );
      }
    } catch (e) {
      if (_disposed || attemptId != _oauthAttemptId) return;
      _clearPendingOAuthAsync();
      isLoading = false;
      errorMessage = _formatError(e);
      notifyListeners();
    }
  }

  Future<void> _signInViaRelay(String provider, int attemptId) async {
    OAuthRelaySession? relay;
    try {
      relay = await _relayClient.createSession(apiBaseUrl);
    } catch (_) {
      relay = null;
    }
    if (_disposed || attemptId != _oauthAttemptId) {
      if (relay != null) {
        unawaited(_relayClient.cancelSession(apiBaseUrl, relay));
      }
      return;
    }

    if (relay == null) {
      final authorizeUri = await _authSession.startOAuthSignIn(provider);
      if (_disposed || attemptId != _oauthAttemptId) return;
      PlatformInfo.navigateWebSameTab(authorizeUri);
      return;
    }

    final authorizeUri = await _authSession.startOAuthSignIn(
      provider,
      redirectTo: relay.callbackUrl,
    );
    if (_disposed || attemptId != _oauthAttemptId) {
      unawaited(_relayClient.cancelSession(apiBaseUrl, relay));
      return;
    }

    _activeRelaySession = relay;
    isOAuthPending = true;
    pendingOAuthUri = authorizeUri;
    pendingOAuthProvider = provider;
    notifyListeners();

    if (relay.canOpenSystemBrowser) {
      await _relayClient.openSystemBrowser(apiBaseUrl, relay, authorizeUri);
      if (_disposed || attemptId != _oauthAttemptId) return;
    }

    final result = await _relayClient.waitForResult(
      apiBaseUrl,
      relay,
      isCancelled: () => _disposed || attemptId != _oauthAttemptId,
    );
    if (_disposed || attemptId != _oauthAttemptId) return;

    _activeRelaySession = null;
    isOAuthPending = false;
    pendingOAuthUri = null;
    pendingOAuthProvider = null;

    if (result.cancelled) {
      notifyListeners();
      return;
    }
    if (result.expired) {
      errorMessage = 'Phiên đăng nhập đã hết hạn. Vui lòng thử lại.';
      notifyListeners();
      return;
    }

    final hasError = (result.error?.trim().isNotEmpty ?? false) ||
        (result.errorDescription?.trim().isNotEmpty ?? false);
    if (hasError) {
      await _authSession.completeOAuthCallback(
        Uri(
          path: '/auth/callback',
          queryParameters: {
            if (result.error != null && result.error!.trim().isNotEmpty)
              'error': result.error!.trim(),
            if (result.errorDescription != null &&
                result.errorDescription!.trim().isNotEmpty)
              'error_description': result.errorDescription!.trim(),
          },
        ),
      );
      return;
    }

    final code = result.code?.trim();
    if (code != null && code.isNotEmpty) {
      await _completeOAuthAndSync(
        Uri(path: '/auth/callback', queryParameters: {'code': code}),
      );
      return;
    }

    errorMessage = 'Phiên đăng nhập đã hết hạn. Vui lòng thử lại.';
    notifyListeners();
  }

  Future<void> _signInViaWebPopupOrRedirect(
    String provider,
    int attemptId,
  ) async {
    final authorizeUri = await _authSession.startOAuthSignIn(provider);
    if (_disposed || attemptId != _oauthAttemptId) return;

    final opened = PlatformInfo.openWebPopup(authorizeUri);
    if (opened) {
      isOAuthPending = true;
      pendingOAuthUri = authorizeUri;
      pendingOAuthProvider = provider;
      notifyListeners();
      return;
    }

    PlatformInfo.navigateWebSameTab(authorizeUri);
  }

  Future<void> _signInViaDesktopLoopback(
    String provider,
    int attemptId, {
    Future<bool> Function(Uri uri)? openExternalUrl,
  }) async {
    final listener = await OAuthLoopbackListener.start();
    if (_disposed || attemptId != _oauthAttemptId) {
      await listener.cancel();
      return;
    }
    _activeLoopbackListener = listener;

    final authorizeUri = await _authSession.startOAuthSignIn(
      provider,
      redirectTo: listener.callbackUri.toString(),
    );
    if (_disposed || attemptId != _oauthAttemptId) {
      await listener.cancel();
      return;
    }

    isOAuthPending = true;
    pendingOAuthUri = authorizeUri;
    pendingOAuthProvider = provider;
    notifyListeners();

    final launched =
        await (openExternalUrl?.call(authorizeUri) ?? Future<bool>.value(false));
    if (_disposed || attemptId != _oauthAttemptId) return;

    if (!launched) {
      _activeLoopbackListener = null;
      isOAuthPending = false;
      pendingOAuthUri = null;
      pendingOAuthProvider = null;
      await listener.cancel();
      if (_disposed || attemptId != _oauthAttemptId) return;
      errorMessage = 'Không thể mở trình duyệt để đăng nhập.';
      notifyListeners();
      return;
    }

    final callbackUri = await listener.waitForCallback();
    if (_disposed || attemptId != _oauthAttemptId) return;

    _activeLoopbackListener = null;
    isOAuthPending = false;
    pendingOAuthUri = null;
    pendingOAuthProvider = null;

    if (callbackUri == null) {
      errorMessage = 'Hết thời gian chờ đăng nhập. Vui lòng thử lại.';
      notifyListeners();
      return;
    }

    await _completeOAuthAndSync(callbackUri);
  }

  Future<void> _signInViaMobileBrowser(
    String provider,
    int attemptId, {
    Future<bool> Function(Uri uri)? openExternalUrl,
  }) async {
    final authorizeUri = await _authSession.startOAuthSignIn(provider);
    if (_disposed || attemptId != _oauthAttemptId) return;

    final launched =
        await (openExternalUrl?.call(authorizeUri) ?? Future<bool>.value(false));
    if (_disposed || attemptId != _oauthAttemptId) return;

    if (launched) {
      infoMessage = 'Đã mở trình duyệt để xác thực tài khoản.';
    } else {
      errorMessage = 'Không thể mở trình duyệt để đăng nhập.';
    }
    notifyListeners();
  }

  Future<void> _completeOAuthAndSync(Uri callbackUri) async {
    isLoading = true;
    notifyListeners();
    await _authSession.completeOAuthCallback(callbackUri);
    await userSyncRepository?.syncNow();
    if (!_disposed) {
      await load();
    }
  }

  Future<String?> switchViewerProfile(String profileId, {String? pin}) async {
    final repo = _profileRepository;
    if (repo == null) return 'Tính năng hồ sơ chưa sẵn sàng.';
    try {
      await repo.switchProfile(profileId, pin: pin);
      return null;
    } catch (e) {
      return _formatError(e);
    }
  }

  Future<String?> createViewerProfile({
    required String name,
    required bool isKids,
    required int avatarColorHex,
  }) async {
    final repo = _profileRepository;
    if (repo == null) return 'Tính năng hồ sơ chưa sẵn sàng.';
    try {
      final created = await repo.createProfile(
        name: name,
        isKids: isKids,
        avatarColorHex: avatarColorHex,
      );
      await repo.switchProfile(created.id);
      return null;
    } catch (e) {
      return _formatError(e);
    }
  }

  Future<String?> updateViewerProfile(
    ViewerProfile target, {
    required String name,
    required bool isKids,
    required int avatarColorHex,
    String? pin,
  }) async {
    final repo = _profileRepository;
    if (repo == null) return 'Tính năng hồ sơ chưa sẵn sàng.';
    try {
      await repo.updateProfile(
        target,
        name: name,
        isKids: isKids,
        avatarColorHex: avatarColorHex,
        pin: pin,
      );
      return null;
    } catch (e) {
      return _formatError(e);
    }
  }

  Future<String?> deleteViewerProfile(String profileId, {String? pin}) async {
    final repo = _profileRepository;
    if (repo == null) return 'Tính năng hồ sơ chưa sẵn sàng.';
    try {
      await repo.deleteProfile(profileId, pin: pin);
      return null;
    } catch (e) {
      return _formatError(e);
    }
  }

  Future<String?> setKidsPin(String pin) async {
    final repo = _profileRepository;
    if (repo == null) return 'Tính năng hồ sơ chưa sẵn sàng.';
    try {
      await repo.setKidsPin(pin);
      return null;
    } catch (e) {
      return _formatError(e);
    }
  }

  Future<String?> clearKidsPin(String currentPin) async {
    final repo = _profileRepository;
    if (repo == null) return 'Tính năng hồ sơ chưa sẵn sàng.';
    try {
      await repo.clearKidsPin(currentPin);
      return null;
    } catch (e) {
      return _formatError(e);
    }
  }

  Future<void> signOut() async {
    await _authSession.signOut();
    _wasSignedIn = false;
    unconfirmedEmail = null;
    errorMessage = null;
    infoMessage = null;
    profile = null;
    devices = const [];
    notifyListeners();
  }

  Future<String?> deleteAccount() async {
    isLoading = true;
    errorMessage = null;
    infoMessage = null;
    notifyListeners();
    try {
      await _authSession.deleteAccount();
      await userSyncRepository?.clearLocalUserDataOnSignOut();
      if (_disposed) return null;
      _wasSignedIn = false;
      unconfirmedEmail = null;
      profile = null;
      devices = const [];
      coinBalance = null;
      infoMessage = 'Tài khoản và dữ liệu cá nhân đã được xóa.';
      return null;
    } catch (e) {
      if (_disposed) return _formatError(e);
      errorMessage = _formatError(e);
      return errorMessage;
    } finally {
      if (!_disposed) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _clearPendingOAuthAsync();
    if (_ownsRelayClient) {
      _relayClient.dispose();
    }
    _authSession.removeListener(_onAuthChanged);
    _settingsRepository.removeListener(_onSettingsChanged);
    _profileRepository?.removeListener(_onProfilesChanged);
    coinRepository?.removeListener(_onCoinChanged);
    userSyncRepository?.removeListener(_onSyncChanged);
    activityBus?.removeListener(_onActivityBusChanged);
    super.dispose();
  }
}
