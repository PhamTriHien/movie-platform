import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/config/app_config.dart';
import '../../domain/models/auth_models.dart';
import '../../domain/ports/auth_session_port.dart';
import '../services/api_client.dart';
import '../services/auth_service.dart';
import '../services/secure_key_value_store.dart';

class AuthRepository extends ChangeNotifier implements AuthSessionPort {
  AuthRepository({
    required this._authService,
    required this._secureStore,
    String? defaultApiBaseUrl,
    this._apiClient,
    this._httpClient,
  }) : _apiBaseUrl = _normalizeUrl(
          defaultApiBaseUrl ?? AppConfig.defaultApiBaseUrl,
        ) {
    _authService.addListener(notifyListeners);
  }

  static const String _keyApiBaseUrlOverride = 'api_base_url_override_v1';

  final AuthService _authService;
  final SecureKeyValueStore _secureStore;
  final ApiClient? _apiClient;
  final http.Client? _httpClient;
  String _apiBaseUrl;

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
    final client = _apiClient ??
        ApiClient(
          baseUrlProvider: () => _apiBaseUrl,
          tokenProvider: getValidAccessToken,
          httpClient: _httpClient,
        );
    await client.deleteJson(
      '/v1/auth/me',
      body: const {'confirm': true},
    );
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
    _authService.removeListener(notifyListeners);
    super.dispose();
  }
}
