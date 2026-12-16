import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../../core/config/app_config.dart';
import '../../core/platform/platform_info.dart';
import '../../domain/models/auth_models.dart';
import 'api_client.dart';
import 'secure_key_value_store.dart';

class AuthService extends ChangeNotifier {
  AuthService({
    SecureKeyValueStore? secureStorage,
    http.Client? httpClient,
  })  : _storage = secureStorage ?? createPlatformSecureStore(),
        _httpClient = httpClient ?? http.Client();

  static const _keyAuthSession = 'auth_session_v1';
  static const _keyAccessToken = 'auth_access_token';
  static const _keyRefreshToken = 'auth_refresh_token';
  static const _keyExpiresAt = 'auth_expires_at';
  static const _keyUserId = 'auth_user_id';
  static const _keyUserEmail = 'auth_user_email';
  static const _keyDeviceFingerprint = 'device_fingerprint_v1';
  static const _keyPkceVerifier = 'auth_pkce_verifier';

  final SecureKeyValueStore _storage;
  final http.Client _httpClient;
  final Uuid _uuid = const Uuid();

  AuthSession? _session;
  String? _deviceFingerprint;
  bool _initialized = false;
  bool _pendingPasswordRecovery = false;
  Set<String>? _cachedOAuthProviders;
  Future<AuthSession>? _inFlightRefresh;

  AuthSession? get currentSession => _session;
  bool get isSignedIn => _session != null && _session!.accessToken.isNotEmpty;
  String? get currentEmail => _session?.email;
  String? get currentUserId => _session?.userId;
  bool get pendingPasswordRecovery => _pendingPasswordRecovery;

  void clearPendingPasswordRecovery() {
    if (_pendingPasswordRecovery) {
      _pendingPasswordRecovery = false;
      notifyListeners();
    }
  }

  String _resolveAuthRedirectUri() {
    final origin = PlatformInfo.webOrigin;
    if (PlatformInfo.isWeb && origin != null && origin.isNotEmpty) {
      return '$origin/auth/callback';
    }
    return 'movieplatform://auth/callback';
  }

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    final results = await Future.wait<dynamic>([
      _readSessionFromStorage(),
      _storage.read(key: _keyDeviceFingerprint),
    ]);
    final stored = results[0]
        as ({AuthSession? session, bool migratedFromLegacy});
    _deviceFingerprint = results[1] as String?;
    _session = stored.session;

    if (_session != null && _session!.isExpired) {
      if (_session!.refreshToken.isNotEmpty && AppConfig.isSupabaseConfigured) {
        try {
          await _refreshSession(_session!.refreshToken, notify: false);
        } on ApiException catch (e) {
          if (e.statusCode == 400 || e.statusCode == 401 || e.statusCode == 403) {
            await _clearLocalSession(notify: false);
          }
        } catch (_) {}
      } else {
        await _clearLocalSession(notify: false);
      }
    } else if (_session != null && stored.migratedFromLegacy) {
      await _persistSession(_session!, notify: false);
    }
    notifyListeners();
  }

  Future<void> reloadFromStorage() async {
    final prevSignedIn = isSignedIn;
    final prevUserId = _session?.userId;
    final prevToken = _session?.accessToken;
    final prevRefreshToken = _session?.refreshToken;

    final stored = await _readSessionFromStorage();
    _session = stored.session;

    if (_session != null && _session!.isExpired) {
      if (_session!.refreshToken.isNotEmpty && AppConfig.isSupabaseConfigured) {
        try {
          await _refreshSession(_session!.refreshToken, notify: false);
        } on ApiException catch (e) {
          if (e.statusCode == 400 || e.statusCode == 401 || e.statusCode == 403) {
            await _clearLocalSession(notify: false);
          }
        } catch (_) {}
      } else {
        await _clearLocalSession(notify: false);
      }
    } else if (_session != null && stored.migratedFromLegacy) {
      await _persistSession(_session!, notify: false);
    }

    final changed = prevSignedIn != isSignedIn ||
        prevUserId != _session?.userId ||
        prevToken != _session?.accessToken ||
        prevRefreshToken != _session?.refreshToken;
    if (changed) {
      notifyListeners();
    }
  }

  Future<String> getOrCreateDeviceFingerprint() async {
    if (_deviceFingerprint != null && _deviceFingerprint!.isNotEmpty) {
      return _deviceFingerprint!;
    }
    final stored = await _storage.read(key: _keyDeviceFingerprint);
    if (stored != null && stored.isNotEmpty) {
      _deviceFingerprint = stored;
      return stored;
    }
    final generated = _uuid.v4();
    await _storage.write(key: _keyDeviceFingerprint, value: generated);
    _deviceFingerprint = generated;
    return generated;
  }

  String getPlatformName() => PlatformInfo.platformName;

  String getDeviceName() => PlatformInfo.deviceName;

  Future<String?> getValidAccessToken() async {
    if (!_initialized) {
      await initialize();
    }
    final current = _session;
    if (current == null) return null;

    if (!current.isExpired) {
      return current.accessToken;
    }

    if (current.refreshToken.isEmpty || !AppConfig.isSupabaseConfigured) {
      await _clearLocalSession(notify: true);
      return null;
    }

    try {
      final refreshed = await _refreshSession(current.refreshToken);
      return refreshed.accessToken;
    } on ApiException catch (e) {
      if (e.statusCode == 400 || e.statusCode == 401 || e.statusCode == 403) {
        await _clearLocalSession(notify: true);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<AuthSession> signInWithPassword({
    required String email,
    required String password,
  }) async {
    _ensureSupabaseConfigured();
    final uri = Uri.parse('${AppConfig.supabaseUrl}/auth/v1/token')
        .replace(queryParameters: const {'grant_type': 'password'});

    final response = await _postAuth(
      uri: uri,
      payload: {
        'email': email.trim(),
        'password': password,
      },
    );

    final session = AuthSession.fromSupabaseJson(response);
    await _persistSession(session);
    return session;
  }

  Future<AuthSession?> signUp({
    required String email,
    required String password,
    String? displayName,
  }) async {
    _ensureSupabaseConfigured();
    final uri = Uri.parse('${AppConfig.supabaseUrl}/auth/v1/signup').replace(
      queryParameters: {'redirect_to': _resolveAuthRedirectUri()},
    );

    final response = await _postAuth(
      uri: uri,
      payload: {
        'email': email.trim(),
        'password': password,
        if (displayName != null && displayName.trim().isNotEmpty)
          'data': {'display_name': displayName.trim()},
      },
    );

    if (response.containsKey('access_token') &&
        response['access_token'] is String) {
      final session = AuthSession.fromSupabaseJson(response);
      await _persistSession(session);
      return session;
    }
    return null;
  }

  Future<void> resendConfirmationEmail(String email) async {
    _ensureSupabaseConfigured();
    final trimmed = email.trim();
    if (trimmed.isEmpty) {
      throw const ApiException(
        statusCode: 400,
        message: 'Vui lòng nhập địa chỉ email.',
      );
    }
    final uri = Uri.parse('${AppConfig.supabaseUrl}/auth/v1/resend');
    await _sendAuthRequest(
      method: 'POST',
      uri: uri,
      payload: {
        'type': 'signup',
        'email': trimmed,
        'options': {'email_redirect_to': _resolveAuthRedirectUri()},
      },
    );
  }

  Future<void> signOut() async {
    final token = _session?.accessToken;
    if (token != null && token.isNotEmpty && AppConfig.isSupabaseConfigured) {
      try {
        final uri = Uri.parse('${AppConfig.supabaseUrl}/auth/v1/logout');
        await _httpClient
            .post(
              uri,
              headers: {
                'apikey': AppConfig.supabasePublishableKey,
                'Authorization': 'Bearer $token',
              },
            )
            .timeout(const Duration(seconds: 10));
      } catch (_) {
        // Always clear local session even if remote revoke fails offline.
      }
    }

    _pendingPasswordRecovery = false;
    await _clearLocalSession(notify: true);
  }

  Future<void> sendPasswordResetEmail(String email) async {
    _ensureSupabaseConfigured();
    final trimmed = email.trim();
    if (trimmed.isEmpty) {
      throw const ApiException(
        statusCode: 400,
        message: 'Vui lòng nhập địa chỉ email.',
      );
    }
    final uri = Uri.parse('${AppConfig.supabaseUrl}/auth/v1/recover').replace(
      queryParameters: {'redirect_to': _resolveAuthRedirectUri()},
    );
    await _sendAuthRequest(
      method: 'POST',
      uri: uri,
      payload: {'email': trimmed},
    );
  }

  Future<void> updatePassword(String newPassword) async {
    _ensureSupabaseConfigured();
    if (newPassword.length < 6) {
      throw const ApiException(
        statusCode: 400,
        message: 'Mật khẩu mới phải có ít nhất 6 ký tự.',
      );
    }
    final token = await getValidAccessToken();
    if (token == null || token.isEmpty) {
      throw const ApiException(
        statusCode: 401,
        message: 'Vui lòng đăng nhập lại trước khi đổi mật khẩu.',
      );
    }
    final uri = Uri.parse('${AppConfig.supabaseUrl}/auth/v1/user');
    await _sendAuthRequest(
      method: 'PUT',
      uri: uri,
      bearerToken: token,
      payload: {'password': newPassword},
    );
  }

  Future<Set<String>> fetchEnabledOAuthProviders({
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh && _cachedOAuthProviders != null) {
      return _cachedOAuthProviders!;
    }
    if (!AppConfig.isSupabaseConfigured) {
      return const {'google'};
    }
    try {
      final uri = Uri.parse('${AppConfig.supabaseUrl}/auth/v1/settings');
      final response = await _httpClient
          .get(
            uri,
            headers: {
              'apikey': AppConfig.supabasePublishableKey,
              'Accept': 'application/json',
            },
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode >= 200 &&
          response.statusCode < 300 &&
          response.body.isNotEmpty) {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) {
          final external = decoded['external'];
          if (external is Map) {
            final enabled = <String>{};
            for (final provider in const ['google', 'github']) {
              if (external[provider] == true) {
                enabled.add(provider);
              }
            }
            _cachedOAuthProviders = Set<String>.unmodifiable(enabled);
            return _cachedOAuthProviders!;
          }
        }
      }
    } catch (_) {}
    return const {'google'};
  }

  Future<Uri> buildOAuthAuthorizeUri(
    String provider, {
    String? redirectTo,
  }) async {
    _ensureSupabaseConfigured();
    final normalized = provider.trim().toLowerCase();
    if (normalized != 'google' && normalized != 'github') {
      throw ArgumentError.value(provider, 'provider', 'Unsupported OAuth provider');
    }

    final resolvedRedirect =
        (redirectTo != null && redirectTo.trim().isNotEmpty)
            ? redirectTo.trim()
            : _resolveAuthRedirectUri();

    final random = Random.secure();
    final verifierBytes = List<int>.generate(32, (_) => random.nextInt(256));
    final verifier = base64UrlEncode(verifierBytes).replaceAll('=', '');
    final digest = await Sha256().hash(utf8.encode(verifier));
    final challenge = base64UrlEncode(digest.bytes).replaceAll('=', '');

    await _storage.write(key: _keyPkceVerifier, value: verifier);

    return Uri.parse('${AppConfig.supabaseUrl}/auth/v1/authorize').replace(
      queryParameters: {
        'provider': normalized,
        'redirect_to': resolvedRedirect,
        'code_challenge': challenge,
        'code_challenge_method': 's256',
        if (normalized == 'google') 'prompt': 'select_account',
      },
    );
  }

  Future<AuthSession> completeOAuthCallback(Uri callbackUri) async {
    _ensureSupabaseConfigured();
    final params = <String, String>{
      if (callbackUri.fragment.isNotEmpty)
        ...Uri.splitQueryString(callbackUri.fragment),
      ...callbackUri.queryParameters,
    };

    final errorDesc = params['error_description'] ?? params['error'];
    if (errorDesc != null && errorDesc.trim().isNotEmpty) {
      await _storage.delete(key: _keyPkceVerifier);
      final localized = _localizeAuthError(
        errorDesc.trim(),
        400,
        errorCode: params['error']?.trim(),
      );
      throw ApiException(
        statusCode: 400,
        message: localized.message,
        code: localized.code,
      );
    }

    final isRecovery = params['type']?.trim().toLowerCase() == 'recovery';

    final authCode = params['code']?.trim();
    if (authCode != null && authCode.isNotEmpty) {
      final verifier = await _storage.read(key: _keyPkceVerifier);
      if (verifier == null || verifier.isEmpty) {
        throw const ApiException(
          statusCode: 400,
          message: 'Phiên đăng nhập đã hết hạn, vui lòng thử lại.',
        );
      }

      final tokenUri = Uri.parse('${AppConfig.supabaseUrl}/auth/v1/token')
          .replace(queryParameters: const {'grant_type': 'pkce'});
      final Map<String, dynamic> response;
      try {
        response = await _postAuth(
          uri: tokenUri,
          payload: {
            'auth_code': authCode,
            'code_verifier': verifier,
          },
        );
      } on ApiException catch (e) {
        if (e.statusCode == 400 || e.statusCode == 404) {
          await _storage.delete(key: _keyPkceVerifier);
        }
        rethrow;
      }
      await _storage.delete(key: _keyPkceVerifier);
      final session = AuthSession.fromSupabaseJson(response);
      if (isRecovery) {
        _pendingPasswordRecovery = true;
      }
      await _persistSession(session);
      return session;
    }

    final accessToken = params['access_token']?.trim();
    if (accessToken != null && accessToken.isNotEmpty) {
      final userJson = await _fetchSupabaseUser(accessToken);
      final expiresIn = int.tryParse(params['expires_in'] ?? '') ?? 3600;
      final session = AuthSession(
        accessToken: accessToken,
        refreshToken: params['refresh_token'] ?? '',
        expiresAt: DateTime.now().toUtc().add(Duration(seconds: expiresIn)),
        userId: userJson['id']?.toString() ?? '',
        email: userJson['email']?.toString(),
      );
      await _storage.delete(key: _keyPkceVerifier);
      if (isRecovery) {
        _pendingPasswordRecovery = true;
      }
      await _persistSession(session);
      return session;
    }

    throw const ApiException(
      statusCode: 400,
      message: 'Liên kết xác thực không chứa thông tin đăng nhập.',
    );
  }

  Future<Map<String, dynamic>> _fetchSupabaseUser(String accessToken) async {
    final uri = Uri.parse('${AppConfig.supabaseUrl}/auth/v1/user');
    late http.Response response;
    try {
      response = await _httpClient
          .get(
            uri,
            headers: {
              'apikey': AppConfig.supabasePublishableKey,
              'Authorization': 'Bearer $accessToken',
              'Accept': 'application/json',
            },
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw const ApiException(
        statusCode: 408,
        message: 'Hết thời gian kết nối dịch vụ xác thực.',
      );
    } on http.ClientException catch (e) {
      throw ApiException(
        statusCode: 0,
        message: 'Lỗi kết nối dịch vụ xác thực (${e.message}).',
      );
    } catch (e) {
      if (PlatformInfo.isNetworkSocketError(e)) {
        throw ApiException(
          statusCode: 0,
          message: 'Không thể kết nối dịch vụ xác thực ($e).',
        );
      }
      rethrow;
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      final decoded = response.body.isNotEmpty
          ? jsonDecode(response.body)
          : const <String, dynamic>{};
      return decoded is Map<String, dynamic>
          ? decoded
          : const <String, dynamic>{};
    }

    throw ApiException(
      statusCode: response.statusCode,
      message: 'Không thể xác minh tài khoản (mã ${response.statusCode}).',
    );
  }

  Future<AuthSession> _refreshSession(
    String refreshToken, {
    bool notify = true,
  }) {
    final active = _inFlightRefresh;
    if (active != null) {
      return active;
    }
    final future = _performRefreshSession(
      refreshToken,
      notify: notify,
    ).whenComplete(() {
      _inFlightRefresh = null;
    });
    _inFlightRefresh = future;
    return future;
  }

  Future<AuthSession> _performRefreshSession(
    String refreshToken, {
    bool notify = true,
  }) async {
    _ensureSupabaseConfigured();
    return PlatformInfo.runWithAuthRefreshLock(() async {
      final stored = await _readSessionFromStorage();
      final candidate = stored.session;
      if (candidate != null &&
          !candidate.isExpired &&
          candidate.refreshToken.isNotEmpty &&
          candidate.refreshToken != refreshToken) {
        _session = candidate;
        if (stored.migratedFromLegacy) {
          await _persistSession(candidate, notify: false);
        }
        if (notify) {
          notifyListeners();
        }
        return candidate;
      }

      final activeRefreshToken =
          (candidate != null && candidate.refreshToken.isNotEmpty)
              ? candidate.refreshToken
              : refreshToken;

      final uri = Uri.parse('${AppConfig.supabaseUrl}/auth/v1/token')
          .replace(queryParameters: const {'grant_type': 'refresh_token'});

      try {
        final response = await _postAuth(
          uri: uri,
          payload: {'refresh_token': activeRefreshToken},
        );
        final session = AuthSession.fromSupabaseJson(response);
        await _persistSession(session, notify: notify);
        return session;
      } on ApiException catch (e) {
        if (e.statusCode == 400 && _isRefreshAlreadyUsedError(e)) {
          final afterRace = (await _readSessionFromStorage()).session;
          if (afterRace != null &&
              !afterRace.isExpired &&
              afterRace.refreshToken.isNotEmpty &&
              afterRace.refreshToken != activeRefreshToken) {
            _session = afterRace;
            if (notify) {
              notifyListeners();
            }
            return afterRace;
          }
        }
        rethrow;
      }
    });
  }

  bool _isRefreshAlreadyUsedError(ApiException error) {
    final raw = (error.error?.toString() ?? '').toLowerCase();
    return raw.contains('refresh_token_already_used') ||
        raw.contains('already used') ||
        error.code == 'SESSION_EXPIRED';
  }

  Future<Map<String, dynamic>> _postAuth({
    required Uri uri,
    required Map<String, dynamic> payload,
  }) {
    return _sendAuthRequest(method: 'POST', uri: uri, payload: payload);
  }

  Future<Map<String, dynamic>> _sendAuthRequest({
    required String method,
    required Uri uri,
    required Map<String, dynamic> payload,
    String? bearerToken,
  }) async {
    final headers = <String, String>{
      'apikey': AppConfig.supabasePublishableKey,
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (bearerToken != null && bearerToken.isNotEmpty)
        'Authorization': 'Bearer $bearerToken',
    };
    final encodedBody = jsonEncode(payload);

    late http.Response response;
    try {
      if (method == 'PUT') {
        response = await _httpClient
            .put(uri, headers: headers, body: encodedBody)
            .timeout(const Duration(seconds: 20));
      } else {
        response = await _httpClient
            .post(uri, headers: headers, body: encodedBody)
            .timeout(const Duration(seconds: 20));
      }
    } on TimeoutException {
      throw const ApiException(
        statusCode: 408,
        message: 'Hết thời gian kết nối dịch vụ xác thực.',
      );
    } on http.ClientException catch (e) {
      throw ApiException(
        statusCode: 0,
        message: 'Lỗi kết nối dịch vụ xác thực (${e.message}).',
      );
    } catch (e) {
      if (PlatformInfo.isNetworkSocketError(e)) {
        throw ApiException(
          statusCode: 0,
          message: 'Không thể kết nối dịch vụ xác thực ($e).',
        );
      }
      rethrow;
    }

    final decoded = response.body.isNotEmpty
        ? jsonDecode(response.body)
        : const <String, dynamic>{};

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return decoded is Map<String, dynamic>
          ? decoded
          : const <String, dynamic>{};
    }

    String rawMessage = '';
    String? rawErrorCode;
    if (decoded is Map<String, dynamic>) {
      rawMessage = decoded['msg']?.toString() ??
          decoded['error_description']?.toString() ??
          decoded['message']?.toString() ??
          decoded['error']?.toString() ??
          '';
      rawErrorCode = decoded['error_code']?.toString();
    }

    final localized = _localizeAuthError(
      rawMessage,
      response.statusCode,
      errorCode: rawErrorCode,
    );
    throw ApiException(
      statusCode: response.statusCode,
      message: localized.message,
      code: localized.code,
      error: rawMessage.isEmpty ? null : rawMessage,
    );
  }

  ({String message, String? code}) _localizeAuthError(
    String raw,
    int statusCode, {
    String? errorCode,
  }) {
    final lower = raw.toLowerCase();
    final lowerCode = (errorCode ?? '').toLowerCase();

    if (lower.contains('email not confirmed') ||
        lowerCode == 'email_not_confirmed') {
      return (
        message:
            'Email chưa được xác nhận. Vui lòng kiểm tra hộp thư (kể cả Spam) hoặc nhấn gửi lại email xác nhận.',
        code: 'EMAIL_NOT_CONFIRMED',
      );
    }
    if (lower.contains('invalid login credentials') ||
        lowerCode == 'invalid_credentials') {
      return (
        message: 'Email hoặc mật khẩu không chính xác.',
        code: 'INVALID_CREDENTIALS',
      );
    }
    if (lower.contains('user already registered') ||
        lower.contains('already been registered') ||
        lowerCode == 'user_already_exists') {
      return (
        message:
            'Email này đã được đăng ký. Vui lòng đăng nhập hoặc đặt lại mật khẩu.',
        code: 'USER_ALREADY_EXISTS',
      );
    }
    if (lower.contains('password should be at least') ||
        lowerCode == 'weak_password') {
      return (
        message: 'Mật khẩu phải có ít nhất 6 ký tự.',
        code: 'WEAK_PASSWORD',
      );
    }
    if (lower.contains('unable to validate email address') ||
        lower.contains('invalid format') ||
        lowerCode == 'validation_failed') {
      return (
        message: 'Địa chỉ email không hợp lệ.',
        code: 'INVALID_EMAIL',
      );
    }
    if (lower.contains('email rate limit exceeded') ||
        lower.contains('over_email_send_rate_limit') ||
        lowerCode == 'over_email_send_rate_limit') {
      return (
        message: 'Bạn thao tác quá nhanh. Vui lòng đợi ít phút rồi thử lại.',
        code: 'RATE_LIMITED',
      );
    }
    if (lower.contains('unsupported provider')) {
      return (
        message: 'Phương thức đăng nhập này hiện chưa được kích hoạt.',
        code: 'UNSUPPORTED_PROVIDER',
      );
    }
    if (lower.contains('token has expired') ||
        lower.contains('otp_expired') ||
        lowerCode == 'otp_expired') {
      return (
        message: 'Liên kết xác thực đã hết hạn hoặc không hợp lệ.',
        code: 'OTP_EXPIRED',
      );
    }
    if (lower.contains('flow_state_not_found') ||
        lower.contains('bad_oauth_state') ||
        lower.contains('state has already been used') ||
        lower.contains('invalid flow state') ||
        lowerCode == 'flow_state_not_found' ||
        lowerCode == 'bad_oauth_state') {
      return (
        message:
            'Phiên đăng nhập đã hết hạn hoặc đã được sử dụng. Vui lòng thử đăng nhập lại.',
        code: 'OAUTH_STATE_EXPIRED',
      );
    }
    if (lower.contains('invalid refresh token') ||
        lower.contains('refresh token not found') ||
        lowerCode == 'refresh_token_not_found' ||
        lowerCode == 'refresh_token_already_used') {
      return (
        message: 'Phiên đăng nhập đã hết hạn. Vui lòng đăng nhập lại.',
        code: 'SESSION_EXPIRED',
      );
    }

    final trimmed = raw.trim();
    final hasVietnamese = RegExp(r'[^\x00-\x7F]').hasMatch(trimmed);
    return (
      message: hasVietnamese && trimmed.isNotEmpty
          ? trimmed
          : 'Yêu cầu xác thực thất bại (mã $statusCode).',
      code: errorCode,
    );
  }

  Future<({AuthSession? session, bool migratedFromLegacy})>
      _readSessionFromStorage() async {
    final atomicRaw = await _storage.read(key: _keyAuthSession);
    if (atomicRaw != null && atomicRaw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(atomicRaw);
        if (decoded is Map<String, dynamic>) {
          final accessToken = decoded['accessToken']?.toString() ?? '';
          final expiresAtRaw = decoded['expiresAt']?.toString() ?? '';
          final expiresAt = DateTime.tryParse(expiresAtRaw);
          if (accessToken.isNotEmpty && expiresAt != null) {
            final rawEmail = decoded['email']?.toString().trim();
            return (
              session: AuthSession(
                accessToken: accessToken,
                refreshToken: decoded['refreshToken']?.toString() ?? '',
                expiresAt: expiresAt,
                userId: decoded['userId']?.toString() ?? '',
                email: (rawEmail != null && rawEmail.isNotEmpty)
                    ? rawEmail
                    : null,
              ),
              migratedFromLegacy: false,
            );
          }
        }
      } catch (_) {}
    }

    final values = await Future.wait<String?>([
      _storage.read(key: _keyAccessToken),
      _storage.read(key: _keyRefreshToken),
      _storage.read(key: _keyExpiresAt),
      _storage.read(key: _keyUserId),
      _storage.read(key: _keyUserEmail),
    ]);
    final accessToken = values[0];
    final refreshToken = values[1];
    final expiresAtRaw = values[2];
    final userId = values[3];
    final email = values[4];
    if (accessToken != null &&
        accessToken.isNotEmpty &&
        expiresAtRaw != null) {
      final expiresAt = DateTime.tryParse(expiresAtRaw);
      if (expiresAt != null) {
        final cleanEmail = email?.trim();
        return (
          session: AuthSession(
            accessToken: accessToken,
            refreshToken: refreshToken ?? '',
            expiresAt: expiresAt,
            userId: userId ?? '',
            email: (cleanEmail != null && cleanEmail.isNotEmpty)
                ? cleanEmail
                : null,
          ),
          migratedFromLegacy: true,
        );
      }
    }
    return (session: null, migratedFromLegacy: false);
  }

  Future<void> _deleteLegacyAuthKeys() {
    return Future.wait([
      _storage.delete(key: _keyAccessToken),
      _storage.delete(key: _keyRefreshToken),
      _storage.delete(key: _keyExpiresAt),
      _storage.delete(key: _keyUserId),
      _storage.delete(key: _keyUserEmail),
    ]);
  }

  Future<void> _clearLocalSession({required bool notify}) async {
    await Future.wait([
      _storage.delete(key: _keyAuthSession),
      _deleteLegacyAuthKeys(),
    ]);
    _session = null;
    if (notify) {
      notifyListeners();
    }
  }

  Future<void> _persistSession(
    AuthSession session, {
    bool notify = true,
  }) async {
    _session = session;
    final cleanEmail = session.email?.trim();
    final encoded = jsonEncode({
      'accessToken': session.accessToken,
      'refreshToken': session.refreshToken,
      'expiresAt': session.expiresAt.toUtc().toIso8601String(),
      'userId': session.userId,
      'email': (cleanEmail != null && cleanEmail.isNotEmpty) ? cleanEmail : null,
      'updatedAtMs': DateTime.now().toUtc().millisecondsSinceEpoch,
    });
    await Future.wait([
      _storage.write(key: _keyAuthSession, value: encoded),
      _deleteLegacyAuthKeys(),
    ]);
    if (notify) {
      notifyListeners();
    }
  }

  void _ensureSupabaseConfigured() {
    if (!AppConfig.isSupabaseConfigured) {
      throw const ApiException(
        statusCode: 500,
        message:
            'Chưa cấu hình SUPABASE_URL hoặc SUPABASE_PUBLISHABLE_KEY trong biến môi trường build.',
      );
    }
  }
}
