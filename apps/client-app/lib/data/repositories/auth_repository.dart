import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/config/app_config.dart';
import '../../core/platform/platform_info.dart';
import '../../domain/models/auth_models.dart';
import '../../domain/ports/auth_session_port.dart';
import '../services/api_client.dart';
import '../services/auth_service.dart';
import '../services/oauth_loopback_listener.dart';
import '../services/oauth_relay_client.dart';
import '../services/secure_key_value_store.dart';

class AuthRepository extends ChangeNotifier implements AuthSessionPort {
  AuthRepository({
    required this._authService,
    required this._secureStore,
    String? defaultApiBaseUrl,
    this._apiClient,
    this._httpClient,
    OAuthRelayClient? oauthRelayClient,
  })  : _apiBaseUrl = _normalizeUrl(
          defaultApiBaseUrl ?? AppConfig.defaultApiBaseUrl,
        ),
        _relayClient = oauthRelayClient ?? OAuthRelayClient(httpClient: _httpClient),
        _ownsRelayClient = oauthRelayClient == null {
    _authService.addListener(notifyListeners);
  }

  static const String _keyApiBaseUrlOverride = 'api_base_url_override_v1';

  final AuthService _authService;
  final SecureKeyValueStore _secureStore;
  ApiClient? _apiClient;
  final http.Client? _httpClient;

  void attachApiClient(ApiClient client) {
    _apiClient = client;
  }
  final OAuthRelayClient _relayClient;
  final bool _ownsRelayClient;
  String _apiBaseUrl;
  int _oauthAttemptId = 0;
  OAuthRelaySession? _activeRelaySession;
  OAuthLoopbackListener? _activeLoopbackListener;
  bool _disposed = false;

  static String _normalizeUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.endsWith('/')) {
      return trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  @override
  AuthSession? get currentSession => _authService.currentSession;

  @override
  bool get isSignedIn => _authService.isSignedIn;

  @override
  String? get currentEmail => _authService.currentEmail;

  @override
  String? get currentUserId => _authService.currentUserId;

  @override
  String get apiBaseUrl => _apiBaseUrl;

  @override
  bool get pendingPasswordRecovery => _authService.pendingPasswordRecovery;

  @override
  void clearPendingPasswordRecovery() =>
      _authService.clearPendingPasswordRecovery();

  @override
  Future<void> initialize() async {
    final customUrl = await _secureStore.read(key: _keyApiBaseUrlOverride);
    if (customUrl != null && customUrl.trim().isNotEmpty) {
      final parsed = Uri.tryParse(customUrl.trim());
      if (parsed != null &&
          (parsed.scheme == 'http' || parsed.scheme == 'https') &&
          parsed.host.isNotEmpty) {
        _apiBaseUrl = _normalizeUrl(customUrl);
      }
    }
    await _authService.initialize();
  }

  @override
  Future<void> reloadFromStorage() => _authService.reloadFromStorage();

  @override
  Future<String> getOrCreateDeviceFingerprint() =>
      _authService.getOrCreateDeviceFingerprint();

  @override
  String getPlatformName() => _authService.getPlatformName();

  @override
  String getDeviceName() => _authService.getDeviceName();

  @override
  Future<String?> getValidAccessToken() => _authService.getValidAccessToken();

  @override
  Future<AuthSession> signInWithPassword({
    required String email,
    required String password,
  }) =>
      _authService.signInWithPassword(email: email, password: password);

  @override
  Future<AuthSession?> signUp({
    required String email,
    required String password,
    String? displayName,
  }) =>
      _authService.signUp(
        email: email,
        password: password,
        displayName: displayName,
      );

  @override
  Future<void> resendConfirmationEmail(String email) =>
      _authService.resendConfirmationEmail(email);

  @override
  Future<void> signOut() => _authService.signOut();

  @override
  Future<void> deleteAccount() async {
    final attached = _apiClient;
    http.Client? tempHttpClient;
    try {
      final client = attached ??
          ApiClient(
            baseUrlProvider: () => _apiBaseUrl,
            tokenProvider: getValidAccessToken,
            httpClient: _httpClient ?? (tempHttpClient = http.Client()),
          );
      await client.deleteJson(
        '/v1/auth/me',
        body: const {'confirm': true},
      );
    } finally {
      tempHttpClient?.close();
    }
    await signOut();
  }

  @override
  Future<void> sendPasswordResetEmail(String email) =>
      _authService.sendPasswordResetEmail(email);

  @override
  Future<void> updatePassword(String newPassword) =>
      _authService.updatePassword(newPassword);

  @override
  Future<Set<String>> fetchEnabledOAuthProviders({bool forceRefresh = false}) =>
      _authService.fetchEnabledOAuthProviders(forceRefresh: forceRefresh);

  @override
  Future<Uri> startOAuthSignIn(String provider, {String? redirectTo}) =>
      _authService.buildOAuthAuthorizeUri(provider, redirectTo: redirectTo);

  @override
  Future<AuthSession> completeOAuthCallback(Uri callbackUri) =>
      _authService.completeOAuthCallback(callbackUri);

  ({OAuthLoopbackListener? listener, OAuthRelaySession? relaySession})
      _detachPendingOAuthState() {
    _oauthAttemptId++;
    final listener = _activeLoopbackListener;
    final relaySession = _activeRelaySession;
    _activeLoopbackListener = null;
    _activeRelaySession = null;
    return (listener: listener, relaySession: relaySession);
  }

  @override
  Future<void> cancelPendingOAuth() async {
    final detached = _detachPendingOAuthState();
    if (detached.listener != null) {
      await detached.listener!.cancel();
    }
    if (detached.relaySession != null) {
      unawaited(
        _relayClient.cancelSession(_apiBaseUrl, detached.relaySession!),
      );
    }
  }

  @override
  Future<OAuthSignInResult> signInWithOAuthProvider(
    String provider, {
    Future<bool> Function(Uri uri)? openExternalUrl,
    void Function(Uri authorizeUri)? onAuthorizeUriReady,
  }) async {
    final previous = _detachPendingOAuthState();
    final attemptId = ++_oauthAttemptId;

    if (previous.listener != null) {
      await previous.listener!.cancel();
    }
    if (previous.relaySession != null) {
      unawaited(
        _relayClient.cancelSession(_apiBaseUrl, previous.relaySession!),
      );
    }
    if (_disposed || attemptId != _oauthAttemptId) {
      return const OAuthSignInResult(status: OAuthSignInStatus.cancelled);
    }

    if (PlatformInfo.isWeb && PlatformInfo.isEmbeddedBrowser) {
      return _signInViaRelay(
        provider,
        attemptId,
        onAuthorizeUriReady: onAuthorizeUriReady,
      );
    }
    if (PlatformInfo.isWeb) {
      return _signInViaWebPopupOrRedirect(
        provider,
        attemptId,
        onAuthorizeUriReady: onAuthorizeUriReady,
      );
    }
    if (PlatformInfo.isDesktop) {
      return _signInViaDesktopLoopback(
        provider,
        attemptId,
        openExternalUrl: openExternalUrl,
        onAuthorizeUriReady: onAuthorizeUriReady,
      );
    }
    return _signInViaMobileBrowser(
      provider,
      attemptId,
      openExternalUrl: openExternalUrl,
    );
  }

  Future<OAuthSignInResult> _signInViaRelay(
    String provider,
    int attemptId, {
    void Function(Uri authorizeUri)? onAuthorizeUriReady,
  }) async {
    OAuthRelaySession? relay;
    try {
      relay = await _relayClient.createSession(_apiBaseUrl);
    } catch (_) {
      relay = null;
    }
    if (_disposed || attemptId != _oauthAttemptId) {
      if (relay != null) {
        unawaited(_relayClient.cancelSession(_apiBaseUrl, relay));
      }
      return const OAuthSignInResult(status: OAuthSignInStatus.cancelled);
    }

    if (relay == null) {
      final authorizeUri = await startOAuthSignIn(provider);
      if (_disposed || attemptId != _oauthAttemptId) {
        return const OAuthSignInResult(status: OAuthSignInStatus.cancelled);
      }
      PlatformInfo.navigateWebSameTab(authorizeUri);
      return OAuthSignInResult(
        status: OAuthSignInStatus.pendingExternalCallback,
        authorizeUri: authorizeUri,
      );
    }

    final authorizeUri = await startOAuthSignIn(
      provider,
      redirectTo: relay.callbackUrl,
    );
    if (_disposed || attemptId != _oauthAttemptId) {
      unawaited(_relayClient.cancelSession(_apiBaseUrl, relay));
      return const OAuthSignInResult(status: OAuthSignInStatus.cancelled);
    }

    _activeRelaySession = relay;
    onAuthorizeUriReady?.call(authorizeUri);

    if (relay.canOpenSystemBrowser) {
      await _relayClient.openSystemBrowser(_apiBaseUrl, relay, authorizeUri);
      if (_disposed || attemptId != _oauthAttemptId) {
        return const OAuthSignInResult(status: OAuthSignInStatus.cancelled);
      }
    }

    final result = await _relayClient.waitForResult(
      _apiBaseUrl,
      relay,
      isCancelled: () => _disposed || attemptId != _oauthAttemptId,
    );
    if (_disposed || attemptId != _oauthAttemptId) {
      return const OAuthSignInResult(status: OAuthSignInStatus.cancelled);
    }

    _activeRelaySession = null;

    if (result.cancelled) {
      return const OAuthSignInResult(status: OAuthSignInStatus.cancelled);
    }
    if (result.expired) {
      throw const FormatException(
        'Phiên đăng nhập đã hết hạn. Vui lòng thử lại.',
      );
    }

    final hasError = (result.error?.trim().isNotEmpty ?? false) ||
        (result.errorDescription?.trim().isNotEmpty ?? false);
    if (hasError) {
      await completeOAuthCallback(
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
      return const OAuthSignInResult(status: OAuthSignInStatus.cancelled);
    }

    final code = result.code?.trim();
    if (code != null && code.isNotEmpty) {
      final session = await completeOAuthCallback(
        Uri(path: '/auth/callback', queryParameters: {'code': code}),
      );
      return OAuthSignInResult(
        status: OAuthSignInStatus.completed,
        session: session,
      );
    }

    throw const FormatException(
      'Phiên đăng nhập đã hết hạn. Vui lòng thử lại.',
    );
  }

  Future<OAuthSignInResult> _signInViaWebPopupOrRedirect(
    String provider,
    int attemptId, {
    void Function(Uri authorizeUri)? onAuthorizeUriReady,
  }) async {
    final authorizeUri = await startOAuthSignIn(provider);
    if (_disposed || attemptId != _oauthAttemptId) {
      return const OAuthSignInResult(status: OAuthSignInStatus.cancelled);
    }

    final opened = PlatformInfo.openWebPopup(authorizeUri);
    if (opened) {
      onAuthorizeUriReady?.call(authorizeUri);
      return OAuthSignInResult(
        status: OAuthSignInStatus.pendingExternalCallback,
        authorizeUri: authorizeUri,
      );
    }

    PlatformInfo.navigateWebSameTab(authorizeUri);
    return OAuthSignInResult(
      status: OAuthSignInStatus.pendingExternalCallback,
      authorizeUri: authorizeUri,
    );
  }

  Future<OAuthSignInResult> _signInViaDesktopLoopback(
    String provider,
    int attemptId, {
    Future<bool> Function(Uri uri)? openExternalUrl,
    void Function(Uri authorizeUri)? onAuthorizeUriReady,
  }) async {
    final listener = await OAuthLoopbackListener.start();
    if (_disposed || attemptId != _oauthAttemptId) {
      await listener.cancel();
      return const OAuthSignInResult(status: OAuthSignInStatus.cancelled);
    }
    _activeLoopbackListener = listener;

    final authorizeUri = await startOAuthSignIn(
      provider,
      redirectTo: listener.callbackUri.toString(),
    );
    if (_disposed || attemptId != _oauthAttemptId) {
      _activeLoopbackListener = null;
      await listener.cancel();
      return const OAuthSignInResult(status: OAuthSignInStatus.cancelled);
    }

    onAuthorizeUriReady?.call(authorizeUri);

    final launched =
        await (openExternalUrl?.call(authorizeUri) ?? Future<bool>.value(false));
    if (_disposed || attemptId != _oauthAttemptId) {
      return const OAuthSignInResult(status: OAuthSignInStatus.cancelled);
    }

    if (!launched) {
      _activeLoopbackListener = null;
      await listener.cancel();
      throw const FormatException('Không thể mở trình duyệt để đăng nhập.');
    }

    final callbackUri = await listener.waitForCallback();
    if (_disposed || attemptId != _oauthAttemptId) {
      return const OAuthSignInResult(status: OAuthSignInStatus.cancelled);
    }

    _activeLoopbackListener = null;
    if (callbackUri == null) {
      throw const FormatException(
        'Hết thời gian chờ đăng nhập. Vui lòng thử lại.',
      );
    }

    final session = await completeOAuthCallback(callbackUri);
    return OAuthSignInResult(
      status: OAuthSignInStatus.completed,
      session: session,
    );
  }

  Future<OAuthSignInResult> _signInViaMobileBrowser(
    String provider,
    int attemptId, {
    Future<bool> Function(Uri uri)? openExternalUrl,
  }) async {
    final authorizeUri = await startOAuthSignIn(provider);
    if (_disposed || attemptId != _oauthAttemptId) {
      return const OAuthSignInResult(status: OAuthSignInStatus.cancelled);
    }

    final launched =
        await (openExternalUrl?.call(authorizeUri) ?? Future<bool>.value(false));
    if (_disposed || attemptId != _oauthAttemptId) {
      return const OAuthSignInResult(status: OAuthSignInStatus.cancelled);
    }

    if (!launched) {
      throw const FormatException('Không thể mở trình duyệt để đăng nhập.');
    }

    return OAuthSignInResult(
      status: OAuthSignInStatus.pendingExternalCallback,
      authorizeUri: authorizeUri,
      infoMessage: 'Đã mở trình duyệt để xác thực tài khoản.',
    );
  }

  @override
  Future<void> updateApiBaseUrl(String url) async {
    final normalized = _normalizeUrl(url);
    if (normalized.isEmpty) {
      await _secureStore.delete(key: _keyApiBaseUrlOverride);
      _apiBaseUrl = _normalizeUrl(AppConfig.defaultApiBaseUrl);
      notifyListeners();
      return;
    }

    final parsed = Uri.tryParse(normalized);
    if (parsed == null ||
        !(parsed.scheme == 'http' || parsed.scheme == 'https') ||
        parsed.host.isEmpty) {
      throw const FormatException(
        'Địa chỉ máy chủ phải bắt đầu bằng http:// hoặc https://',
      );
    }

    await _secureStore.write(key: _keyApiBaseUrlOverride, value: normalized);
    _apiBaseUrl = normalized;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    final detached = _detachPendingOAuthState();
    if (detached.listener != null) {
      unawaited(detached.listener!.cancel());
    }
    if (detached.relaySession != null) {
      unawaited(
        _relayClient.cancelSession(_apiBaseUrl, detached.relaySession!),
      );
    }
    if (_ownsRelayClient) {
      _relayClient.dispose();
    }
    _authService.removeListener(notifyListeners);
    super.dispose();
  }
}
