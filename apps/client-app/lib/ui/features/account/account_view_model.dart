import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/platform/platform_info.dart';
import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/billing_repository.dart';
import '../../../data/repositories/coin_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../data/services/platform_window_service.dart';
import '../../../domain/models/api_error.dart';
import '../../../domain/models/app_settings.dart';
import '../../../domain/models/auth_models.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../../domain/ports/window_control_port.dart';
import '../../core/user_error_formatter.dart';

typedef AppUpdateSnapshot = ({
  String currentVersion,
  String latestVersion,
  bool hasUpdate,
  String releaseUrl,
  String? releaseNotes,
});

class AccountViewModel extends ChangeNotifier {
  AccountViewModel({
    required this._authSession,
    required this._billingRepository,
    required this._settingsRepository,
    this._profileRepository,
    this.coinRepository,
    this.userSyncRepository,
    this.activityBus,
    this.windowControl,
    this._loadAppVersion,
    this._checkAppUpdate,
  }) {
    _lastEntitlementVersion = activityBus?.entitlementVersion ?? 0;
    _lastNotificationsVersion = activityBus?.notificationsVersion ?? 0;
    _lastSyncedMinimizeToTray = _settingsRepository.current.minimizeToTray;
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
  final WindowControlPort? windowControl;
  final Future<String> Function()? _loadAppVersion;
  final Future<AppUpdateSnapshot> Function()? _checkAppUpdate;
  int _lastEntitlementVersion = 0;
  int _lastNotificationsVersion = 0;
  bool _lastSyncedMinimizeToTray = false;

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
  bool isExportingBackup = false;
  bool isImportingBackup = false;
  Uri? pendingOAuthUri;
  String? pendingOAuthProvider;
  int _oauthAttemptId = 0;
  int _loadEpoch = 0;
  bool _oauthInFlight = false;
  bool _authActionInFlight = false;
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

  String? appVersion;
  bool isCheckingUpdate = false;
  bool hasCheckedForUpdate = false;
  AppUpdateSnapshot? latestUpdateInfo;
  String? updateErrorMessage;

  String _formatError(Object error) => formatUserError(error);

  void setInitialError(String? message) {
    if (message == null || message.trim().isEmpty) return;
    errorMessage = message.trim();
    notifyListeners();
  }

  Future<void> _syncMinimizeToTray(bool enabled) async {
    if (!PlatformInfo.isWindows && windowControl == null) return;
    final fallback = windowControl == null
        ? PlatformWindowService(registerCallbackHandler: false)
        : null;
    try {
      final control = windowControl ?? fallback!;
      await control.setMinimizeToTray(enabled);
    } catch (_) {
    } finally {
      fallback?.dispose();
    }
  }

  void _onSettingsChanged() {
    if (_disposed) return;
    final nextTray = _settingsRepository.current.minimizeToTray;
    if (nextTray != _lastSyncedMinimizeToTray) {
      _lastSyncedMinimizeToTray = nextTray;
      unawaited(_syncMinimizeToTray(nextTray));
    }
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

  Future<void> checkForUpdates() async {
    final checker = _checkAppUpdate;
    if (checker == null || isCheckingUpdate || _disposed) return;
    isCheckingUpdate = true;
    updateErrorMessage = null;
    notifyListeners();

    try {
      final result = await checker();
      if (_disposed) return;
      appVersion = result.currentVersion;
      latestUpdateInfo = result;
      hasCheckedForUpdate = true;
    } catch (e) {
      if (_disposed) return;
      updateErrorMessage = _formatError(e);
    } finally {
      if (!_disposed) {
        isCheckingUpdate = false;
        notifyListeners();
      }
    }
  }

  void _onAuthChanged() {
    if (_disposed) return;
    final nowSignedIn = _authSession.isSignedIn;
    if (nowSignedIn && !_wasSignedIn) {
      _wasSignedIn = true;
      if (_oauthInFlight || _authActionInFlight) {
        isOAuthPending = false;
        pendingOAuthUri = null;
        pendingOAuthProvider = null;
        notifyListeners();
        return;
      }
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
    final epoch = ++_loadEpoch;
    isLoading = true;
    if (!preserveError) {
      errorMessage = null;
    }
    final isSignedInNow = _authSession.isSignedIn;
    _wasSignedIn = isSignedInNow;
    notifyListeners();

    try {
      if (!isSignedInNow) {
        profile = null;
        devices = const [];
      }

      Future<void> loadVersionTask() async {
        if (appVersion == null && _loadAppVersion != null) {
          try {
            final version = await _loadAppVersion();
            if (!_disposed && epoch == _loadEpoch) appVersion = version;
          } catch (_) {}
        }
      }

      Future<void> loadProfilesTask() async {
        await _profileRepository?.load();
      }

      Future<void> loadFingerprintTask() async {
        final fp = await _authSession.getOrCreateDeviceFingerprint();
        if (!_disposed && epoch == _loadEpoch) currentFingerprint = fp;
      }

      Future<void> loadOAuthTask() async {
        final providers = await _authSession.fetchEnabledOAuthProviders();
        if (!_disposed && epoch == _loadEpoch) {
          enabledOAuthProviders = providers;
        }
      }

      Future<void> loadCoinTask() async {
        await refreshCoinBalance(notify: false);
      }

      final trayEnabled = _settingsRepository.current.minimizeToTray;
      _lastSyncedMinimizeToTray = trayEnabled;
      unawaited(_syncMinimizeToTray(trayEnabled));

      Future<void> loadProfileTask() async {
        final fetched = await _billingRepository.fetchProfile();
        if (!_disposed && epoch == _loadEpoch) profile = fetched;
      }

      Future<void> loadDevicesChainTask() async {
        await _billingRepository.registerCurrentDevice();
        if (_disposed || epoch != _loadEpoch) return;
        final listed = await _billingRepository.listDevices();
        if (!_disposed && epoch == _loadEpoch) devices = listed;
      }

      await Future.wait<void>([
        loadVersionTask(),
        loadProfilesTask(),
        loadFingerprintTask(),
        loadOAuthTask(),
        loadCoinTask(),
        if (isSignedInNow) ...[
          loadProfileTask(),
          loadDevicesChainTask(),
        ],
      ]);
    } catch (e) {
      if (!_disposed && epoch == _loadEpoch) {
        errorMessage = _formatError(e);
      }
    } finally {
      if (!_disposed && epoch == _loadEpoch) {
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
    final prevTray = _settingsRepository.current.minimizeToTray;
    _lastSyncedMinimizeToTray = next.minimizeToTray;
    await _settingsRepository.update(next);
    if (next.minimizeToTray != prevTray) {
      unawaited(_syncMinimizeToTray(next.minimizeToTray));
    }
  }

  Future<void> clearWatchHistory() async {
    await _settingsRepository.clearWatchHistory();
  }

  Future<void> clearSearchHistory() async {
    await _settingsRepository.clearSearchHistory();
  }

  Future<String> exportUserBackupJson() async {
    isExportingBackup = true;
    notifyListeners();
    try {
      return await _settingsRepository.exportUserBackupJson();
    } finally {
      if (!_disposed) {
        isExportingBackup = false;
        notifyListeners();
      }
    }
  }

  Future<int> importUserBackupJson(String rawJson) async {
    isImportingBackup = true;
    notifyListeners();
    try {
      final count = await _settingsRepository.importUserBackupJson(rawJson);
      if (!_disposed) {
        await _profileRepository?.load();
      }
      activityBus?.notifyWatchlistChanged();
      activityBus?.notifyWatchProgressChanged();
      return count;
    } finally {
      if (!_disposed) {
        isImportingBackup = false;
        notifyListeners();
      }
    }
  }

  Future<void> signIn({
    required String email,
    required String password,
  }) async {
    _authActionInFlight = true;
    isLoading = true;
    errorMessage = null;
    infoMessage = null;
    unconfirmedEmail = null;
    notifyListeners();

    try {
      await _authSession.signInWithPassword(email: email, password: password);
      if (_disposed) return;
      await userSyncRepository?.syncNow();
      if (_disposed) return;
      await load();
    } catch (e) {
      if (_disposed) return;
      errorMessage = _formatError(e);
      if (e is DomainApiException && e.code == 'EMAIL_NOT_CONFIRMED') {
        unconfirmedEmail = email.trim();
      }
      isLoading = false;
      notifyListeners();
    } finally {
      _authActionInFlight = false;
    }
  }

  Future<void> signUp({
    required String email,
    required String password,
    String? displayName,
  }) async {
    _authActionInFlight = true;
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
      if (_disposed) return;
      if (session == null) {
        unconfirmedEmail = email.trim();
        infoMessage =
            'Đăng ký thành công. Vui lòng kiểm tra email để xác nhận tài khoản.';
        isLoading = false;
        notifyListeners();
      } else {
        await userSyncRepository?.syncNow();
        if (_disposed) return;
        await load();
      }
    } catch (e) {
      if (_disposed) return;
      errorMessage = _formatError(e);
      isLoading = false;
      notifyListeners();
    } finally {
      _authActionInFlight = false;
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
    if (_disposed) return;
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
      final updated = await _billingRepository.updateProfile(
        displayName: displayName,
        avatarUrl: avatarUrl,
      );
      if (_disposed) return null;
      profile = updated;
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
      if (_disposed) return null;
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
      if (_disposed) return null;
      errorMessage = _formatError(e);
      notifyListeners();
      return null;
    }
  }

  void _clearPendingOAuthLocalState() {
    _oauthAttemptId++;
    _oauthInFlight = false;
    isOAuthPending = false;
    pendingOAuthUri = null;
    pendingOAuthProvider = null;
  }

  void _clearPendingOAuthAsync() {
    _clearPendingOAuthLocalState();
    unawaited(_authSession.cancelPendingOAuth());
  }

  Future<void> cancelPendingOAuth() async {
    _clearPendingOAuthLocalState();
    if (!_disposed) {
      notifyListeners();
    }
    await _authSession.cancelPendingOAuth();
  }

  Future<void> signInWithOAuthProvider(
    String provider, {
    Future<bool> Function(Uri uri)? openExternalUrl,
  }) async {
    if (_disposed || isLoading) return;
    _clearPendingOAuthLocalState();
    final attemptId = ++_oauthAttemptId;
    _oauthInFlight = true;
    errorMessage = null;
    infoMessage = null;
    notifyListeners();

    try {
      final result = await _authSession.signInWithOAuthProvider(
        provider,
        openExternalUrl: openExternalUrl,
        onAuthorizeUriReady: (authorizeUri) {
          if (_disposed || attemptId != _oauthAttemptId) return;
          isOAuthPending = true;
          pendingOAuthUri = authorizeUri;
          pendingOAuthProvider = provider;
          notifyListeners();
        },
      );
      if (_disposed || attemptId != _oauthAttemptId) return;

      switch (result.status) {
        case OAuthSignInStatus.completed:
          isOAuthPending = false;
          pendingOAuthUri = null;
          pendingOAuthProvider = null;
          isLoading = true;
          notifyListeners();
          await userSyncRepository?.syncNow();
          if (!_disposed) {
            await load();
          }
        case OAuthSignInStatus.cancelled:
          isOAuthPending = false;
          pendingOAuthUri = null;
          pendingOAuthProvider = null;
          notifyListeners();
        case OAuthSignInStatus.pendingExternalCallback:
          if (result.infoMessage != null && result.infoMessage!.isNotEmpty) {
            isOAuthPending = false;
            pendingOAuthUri = null;
            pendingOAuthProvider = null;
            infoMessage = result.infoMessage;
          }
          notifyListeners();
      }
    } catch (e) {
      if (_disposed || attemptId != _oauthAttemptId) return;
      _clearPendingOAuthAsync();
      isLoading = false;
      errorMessage = _formatError(e);
      notifyListeners();
    } finally {
      if (attemptId == _oauthAttemptId) {
        _oauthInFlight = false;
      }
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
    String? maxMaturity,
    String? pin,
    String? kidsPin,
  }) async {
    final repo = _profileRepository;
    if (repo == null) return 'Tính năng hồ sơ chưa sẵn sàng.';
    try {
      final effectiveIsKids = isKids ||
          (maxMaturity != null &&
              maxMaturity.trim().toLowerCase() == ViewerProfile.maturityKids);
      if (repo.activeProfile.isKids && !effectiveIsKids && repo.hasKidsPin) {
        final ok = await repo.verifyKidsPin(kidsPin ?? pin ?? '');
        if (!ok) {
          return 'Mã PIN phụ huynh không chính xác.';
        }
      }
      final created = await repo.createProfile(
        name: name,
        isKids: isKids,
        avatarColorHex: avatarColorHex,
        maxMaturity: maxMaturity,
        pin: pin,
      );
      await repo.switchProfile(
        created.id,
        pin: created.hasPin ? pin : (kidsPin ?? pin),
      );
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
    String? maxMaturity,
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
        maxMaturity: maxMaturity,
        pin: pin,
      );
      return null;
    } catch (e) {
      return _formatError(e);
    }
  }

  Future<String?> setViewerProfilePin(
    String profileId,
    String? pin, {
    String? currentPin,
  }) async {
    final repo = _profileRepository;
    if (repo == null) return 'Tính năng hồ sơ chưa sẵn sàng.';
    try {
      await repo.setProfilePin(profileId, pin, currentPin: currentPin);
      return null;
    } catch (e) {
      return _formatError(e);
    }
  }

  Future<String?> deleteViewerProfile(
    String profileId, {
    String? pin,
    String? kidsPin,
  }) async {
    final repo = _profileRepository;
    if (repo == null) return 'Tính năng hồ sơ chưa sẵn sàng.';
    try {
      await repo.deleteProfile(profileId, pin: pin, kidsPin: kidsPin);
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
    ++_loadEpoch;
    await _authSession.signOut();
    if (_disposed) return;
    isLoading = false;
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
    _authSession.removeListener(_onAuthChanged);
    _settingsRepository.removeListener(_onSettingsChanged);
    _profileRepository?.removeListener(_onProfilesChanged);
    coinRepository?.removeListener(_onCoinChanged);
    userSyncRepository?.removeListener(_onSyncChanged);
    activityBus?.removeListener(_onActivityBusChanged);
    super.dispose();
  }
}
