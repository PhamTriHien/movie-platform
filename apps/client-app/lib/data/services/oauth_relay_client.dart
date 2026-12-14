import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/platform/platform_info.dart';
import 'api_client.dart';

class OAuthRelaySession {
  const OAuthRelaySession({
    required this.sessionId,
    required this.pollToken,
    required this.callbackUrl,
    required this.canOpenSystemBrowser,
  });

  factory OAuthRelaySession.fromJson(Map<String, dynamic> json) {
    final sessionId = json['sessionId']?.toString().trim() ?? '';
    final pollToken = json['pollToken']?.toString().trim() ?? '';
    final callbackUrl = json['callbackUrl']?.toString().trim() ?? '';
    if (sessionId.isEmpty || pollToken.isEmpty || callbackUrl.isEmpty) {
      throw const ApiException(
        statusCode: 500,
        message: 'Phản hồi phiên đăng nhập từ máy chủ không hợp lệ.',
      );
    }
    return OAuthRelaySession(
      sessionId: sessionId,
      pollToken: pollToken,
      callbackUrl: callbackUrl,
      canOpenSystemBrowser: json['canOpenSystemBrowser'] == true,
    );
  }

  final String sessionId;
  final String pollToken;
  final String callbackUrl;
  final bool canOpenSystemBrowser;
}

class OAuthRelayResult {
  const OAuthRelayResult({
    this.code,
    this.error,
    this.errorDescription,
    this.expired = false,
    this.cancelled = false,
  });

  final String? code;
  final String? error;
  final String? errorDescription;
  final bool expired;
  final bool cancelled;
}

class OAuthRelayClient {
  OAuthRelayClient({http.Client? httpClient})
      : _httpClient = httpClient ?? http.Client(),
        _ownsClient = httpClient == null;

  final http.Client _httpClient;
  final bool _ownsClient;

  static String _normalizeBaseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.endsWith('/')) {
      return trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  static String? _nonEmptyString(Object? value) {
    final text = value?.toString().trim();
    if (text == null || text.isEmpty) return null;
    return text;
  }

  Future<OAuthRelaySession> createSession(String apiBaseUrl) async {
    final base = _normalizeBaseUrl(apiBaseUrl);
    final uri = Uri.parse('$base/v1/auth/oauth/sessions');
    final response = await _sendWithNetworkMapping(
      () => _httpClient.post(
        uri,
        headers: const {'Accept': 'application/json'},
      ).timeout(const Duration(seconds: 8)),
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _parseError(response);
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const ApiException(
        statusCode: 500,
        message: 'Phản hồi phiên đăng nhập từ máy chủ không hợp lệ.',
      );
    }
    return OAuthRelaySession.fromJson(decoded);
  }

  Future<bool> openSystemBrowser(
    String apiBaseUrl,
    OAuthRelaySession session,
    Uri authorizeUri,
  ) async {
    final base = _normalizeBaseUrl(apiBaseUrl);
    final uri = Uri.parse(
      '$base/v1/auth/oauth/sessions/${Uri.encodeComponent(session.sessionId)}/open-browser',
    );
    try {
      final response = await _httpClient
          .post(
            uri,
            headers: {
              'X-OAuth-Relay-Token': session.pollToken,
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode({'authorizeUrl': authorizeUri.toString()}),
          )
          .timeout(const Duration(seconds: 8));
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  Future<OAuthRelayResult> waitForResult(
    String apiBaseUrl,
    OAuthRelaySession session, {
    required bool Function() isCancelled,
    Duration maxWait = const Duration(minutes: 4),
    Duration retryDelay = const Duration(milliseconds: 800),
  }) async {
    final base = _normalizeBaseUrl(apiBaseUrl);
    final uri = Uri.parse(
      '$base/v1/auth/oauth/sessions/${Uri.encodeComponent(session.sessionId)}',
    ).replace(queryParameters: const {'wait': '1'});

    final stopwatch = Stopwatch()..start();
    var consecutiveFailures = 0;
    const maxConsecutiveFailures = 5;

    while (!isCancelled() && stopwatch.elapsed < maxWait) {
      try {
        final response = await _sendWithNetworkMapping(
          () => _httpClient.get(
            uri,
            headers: {
              'X-OAuth-Relay-Token': session.pollToken,
              'Accept': 'application/json',
            },
          ).timeout(const Duration(seconds: 22)),
        );

        if (isCancelled()) {
          return const OAuthRelayResult(cancelled: true);
        }

        if (response.statusCode == 404 || response.statusCode == 410) {
          return const OAuthRelayResult(expired: true);
        }

        if (response.statusCode >= 200 && response.statusCode < 300) {
          consecutiveFailures = 0;
          final decoded = jsonDecode(response.body);
          if (decoded is! Map<String, dynamic>) {
            throw const FormatException('Invalid relay response payload');
          }
          final status = decoded['status']?.toString().trim().toLowerCase();
          if (status == 'ready') {
            return OAuthRelayResult(
              code: _nonEmptyString(decoded['code']),
              error: _nonEmptyString(decoded['error']),
              errorDescription: _nonEmptyString(
                decoded['errorDescription'] ?? decoded['error_description'],
              ),
            );
          }
          if (status == 'expired') {
            return const OAuthRelayResult(expired: true);
          }
          continue;
        }

        if (response.statusCode >= 500 || response.statusCode == 429) {
          consecutiveFailures++;
          if (consecutiveFailures >= maxConsecutiveFailures) {
            throw _parseError(response);
          }
          await Future<void>.delayed(retryDelay);
          continue;
        }

        throw _parseError(response);
      } on ApiException catch (e) {
        if (isCancelled()) {
          return const OAuthRelayResult(cancelled: true);
        }
        final isTransient =
            e.statusCode == 0 || e.statusCode == 408 || e.statusCode >= 500;
        if (!isTransient) {
          rethrow;
        }
        consecutiveFailures++;
        if (consecutiveFailures >= maxConsecutiveFailures) {
          rethrow;
        }
        await Future<void>.delayed(retryDelay);
      } on FormatException {
        if (isCancelled()) {
          return const OAuthRelayResult(cancelled: true);
        }
        consecutiveFailures++;
        if (consecutiveFailures >= maxConsecutiveFailures) {
          throw const ApiException(
            statusCode: 500,
            message: 'Phản hồi xác thực từ máy chủ không hợp lệ.',
          );
        }
        await Future<void>.delayed(retryDelay);
      }
    }

    if (isCancelled()) {
      return const OAuthRelayResult(cancelled: true);
    }
    return const OAuthRelayResult(expired: true);
  }

  Future<void> cancelSession(
    String apiBaseUrl,
    OAuthRelaySession session,
  ) async {
    final base = _normalizeBaseUrl(apiBaseUrl);
    final uri = Uri.parse(
      '$base/v1/auth/oauth/sessions/${Uri.encodeComponent(session.sessionId)}',
    );
    try {
      await _httpClient.delete(
        uri,
        headers: {'X-OAuth-Relay-Token': session.pollToken},
      ).timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  Future<http.Response> _sendWithNetworkMapping(
    Future<http.Response> Function() send,
  ) async {
    try {
      return await send();
    } on TimeoutException {
      throw const ApiException(
        statusCode: 408,
        message: 'Hết thời gian kết nối tới máy chủ.',
      );
    } on http.ClientException catch (e) {
      throw ApiException(
        statusCode: 0,
        message: 'Lỗi kết nối mạng (${e.message}).',
      );
    } catch (e) {
      if (PlatformInfo.isNetworkSocketError(e)) {
        throw ApiException(
          statusCode: 0,
          message: 'Không thể kết nối tới máy chủ ($e).',
        );
      }
      rethrow;
    }
  }

  ApiException _parseError(http.Response response) {
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) {
        final message = decoded['message']?.toString();
        final error = decoded['error']?.toString();
        final status =
            (decoded['statusCode'] as num?)?.toInt() ?? response.statusCode;
        final rawDetails = decoded['details'];
        final details = rawDetails is Map<String, dynamic>
            ? rawDetails
            : (rawDetails is Map ? Map<String, dynamic>.from(rawDetails) : null);
        final code = decoded['code']?.toString() ?? details?['code']?.toString();
        return ApiException(
          statusCode: status,
          message: (message != null && message.isNotEmpty)
              ? message
              : 'Yêu cầu thất bại (mã $status).',
          error: error,
          code: code,
          details: details,
        );
      }
    } catch (_) {}

    return ApiException(
      statusCode: response.statusCode,
      message: 'Yêu cầu thất bại (mã ${response.statusCode}).',
    );
  }

  void dispose() {
    if (_ownsClient) {
      _httpClient.close();
    }
  }
}
