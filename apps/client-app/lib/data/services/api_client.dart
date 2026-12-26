import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/config/app_config.dart';
import '../../core/platform/platform_info.dart';
import '../../domain/models/api_error.dart';

class ApiException implements DomainApiException {
  const ApiException({
    required this.statusCode,
    required this.message,
    this.error,
    this.code,
    this.details,
  });

  @override
  final int statusCode;
  @override
  final String message;
  @override
  final String? error;
  @override
  final String? code;
  @override
  final Map<String, dynamic>? details;

  @override
  bool get isUnauthorized => statusCode == 401;
  @override
  bool get isPaymentRequired => statusCode == 402;

  @override
  String toString() => 'ApiException($statusCode): $message';
}

class _EtagCacheEntry {
  const _EtagCacheEntry({
    required this.etag,
    required this.decodedBody,
  });

  final String etag;
  final dynamic decodedBody;
}

typedef AccessTokenProvider = Future<String?> Function();

class ApiClient {
  ApiClient({
    String? baseUrl,
    this._baseUrlProvider,
    http.Client? httpClient,
    this._tokenProvider,
    this._onLocalConnectionRefused,
    this._timeout = const Duration(seconds: 20),
  })  : _staticBaseUrl = baseUrl != null ? _normalizeBaseUrl(baseUrl) : null,
        _httpClient = httpClient ?? http.Client();

  static const int maxEtagCacheEntries = 60;

  final String? _staticBaseUrl;
  final String Function()? _baseUrlProvider;
  final http.Client _httpClient;
  final AccessTokenProvider? _tokenProvider;
  final Future<bool> Function(String apiBaseUrl)? _onLocalConnectionRefused;
  final Duration _timeout;
  final LinkedHashMap<String, _EtagCacheEntry> _etagCache =
      LinkedHashMap<String, _EtagCacheEntry>();

  int get etagCacheSize => _etagCache.length;

  void clearEtagCache() {
    _etagCache.clear();
  }

  String get currentBaseUrl {
    if (_staticBaseUrl != null) return _staticBaseUrl;
    if (_baseUrlProvider != null) {
      return _normalizeBaseUrl(_baseUrlProvider());
    }
    return _normalizeBaseUrl(AppConfig.defaultApiBaseUrl);
  }

  static String _normalizeBaseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.endsWith('/')) {
      return trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  static String _hashTokenScope(String? token) {
    if (token == null || token.isEmpty) {
      return 'guest';
    }
    var hash = 0x811c9dc5;
    for (final unit in token.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return 'auth:${token.length}:${hash.toRadixString(16).padLeft(8, '0')}';
  }

  static dynamic _cloneJsonValue(dynamic value) {
    if (value is Map) {
      return <String, dynamic>{
        for (final entry in value.entries)
          entry.key.toString(): _cloneJsonValue(entry.value),
      };
    }
    if (value is List) {
      return value.map(_cloneJsonValue).toList(growable: true);
    }
    return value;
  }

  _EtagCacheEntry? _peekEtagCache(String key) => _etagCache[key];

  void _touchEtagCache(String key, _EtagCacheEntry entry) {
    _etagCache.remove(key);
    _etagCache[key] = entry;
    while (_etagCache.length > maxEtagCacheEntries) {
      _etagCache.remove(_etagCache.keys.first);
    }
  }

  String resolveApiUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return trimmed;

    if (trimmed.startsWith('/v1/') ||
        trimmed == '/v1' ||
        trimmed.startsWith('/v1?')) {
      return '$currentBaseUrl$trimmed';
    }

    final parsed = Uri.tryParse(trimmed);
    if (parsed == null || !parsed.hasScheme || parsed.userInfo.isNotEmpty) {
      return trimmed;
    }

    final scheme = parsed.scheme.toLowerCase();
    final host = parsed.host.toLowerCase();
    final isLoopback4000 = (scheme == 'http' || scheme == 'https') &&
        (host == 'localhost' || host == '127.0.0.1') &&
        parsed.port == 4000;
    if (!isLoopback4000) {
      return trimmed;
    }

    final suffix = trimmed.substring(parsed.origin.length);
    if (suffix.isEmpty) {
      return currentBaseUrl;
    }
    if (suffix.startsWith('/') ||
        suffix.startsWith('?') ||
        suffix.startsWith('#')) {
      return '$currentBaseUrl$suffix';
    }
    return '$currentBaseUrl/$suffix';
  }

  Uri buildUri(String path, [Map<String, String>? queryParameters]) {
    final normalizedPath = path.startsWith('/') ? path : '/$path';
    final uri = Uri.parse('$currentBaseUrl$normalizedPath');
    if (queryParameters == null || queryParameters.isEmpty) {
      return uri;
    }
    return uri.replace(queryParameters: queryParameters);
  }

  Future<dynamic> getJson(
    String path, {
    Map<String, String>? queryParameters,
    Map<String, String>? headers,
    bool authenticated = true,
    Duration? timeout,
  }) async {
    return _sendJson(
      method: 'GET',
      path: path,
      queryParameters: queryParameters,
      headers: headers,
      authenticated: authenticated,
      timeout: timeout,
    );
  }

  Future<dynamic> postJson(
    String path, {
    Object? body,
    Map<String, String>? queryParameters,
    Map<String, String>? headers,
    bool authenticated = true,
    Duration? timeout,
  }) async {
    return _sendJson(
      method: 'POST',
      path: path,
      body: body,
      queryParameters: queryParameters,
      headers: headers,
      authenticated: authenticated,
      timeout: timeout,
    );
  }

  Future<dynamic> putJson(
    String path, {
    Object? body,
    Map<String, String>? queryParameters,
    Map<String, String>? headers,
    bool authenticated = true,
    Duration? timeout,
  }) async {
    return _sendJson(
      method: 'PUT',
      path: path,
      body: body,
      queryParameters: queryParameters,
      headers: headers,
      authenticated: authenticated,
      timeout: timeout,
    );
  }

  Future<dynamic> patchJson(
    String path, {
    Object? body,
    Map<String, String>? queryParameters,
    Map<String, String>? headers,
    bool authenticated = true,
    Duration? timeout,
  }) async {
    return _sendJson(
      method: 'PATCH',
      path: path,
      body: body,
      queryParameters: queryParameters,
      headers: headers,
      authenticated: authenticated,
      timeout: timeout,
    );
  }

  Future<dynamic> deleteJson(
    String path, {
    Object? body,
    Map<String, String>? queryParameters,
    Map<String, String>? headers,
    bool authenticated = true,
    Duration? timeout,
  }) async {
    return _sendJson(
      method: 'DELETE',
      path: path,
      body: body,
      queryParameters: queryParameters,
      headers: headers,
      authenticated: authenticated,
      timeout: timeout,
    );
  }

  Future<bool> _tryRecoverLocalConnection(bool allowRecovery) async {
    final handler = _onLocalConnectionRefused;
    if (!allowRecovery || handler == null) {
      return false;
    }
    try {
      return await handler(currentBaseUrl);
    } catch (_) {
      return false;
    }
  }

  Future<dynamic> _sendJson({
    required String method,
    required String path,
    Map<String, String>? queryParameters,
    Map<String, String>? headers,
    Object? body,
    required bool authenticated,
    Duration? timeout,
    bool allowRecovery = true,
  }) async {
    final effectiveTimeout = timeout ?? _timeout;
    final uri = buildUri(path, queryParameters);
    final requestHeaders = <String, String>{
      'Accept': 'application/json',
      if (body != null) 'Content-Type': 'application/json',
      ...?headers,
    };

    String? resolvedToken;
    if (authenticated && _tokenProvider != null) {
      final token = await _tokenProvider();
      if (token != null && token.isNotEmpty) {
        resolvedToken = token;
        requestHeaders['Authorization'] = 'Bearer $token';
      }
    }

    String? cacheKey;
    _EtagCacheEntry? cachedEntry;
    if (method == 'GET') {
      final authHeader = requestHeaders.entries
          .where((e) => e.key.toLowerCase() == 'authorization')
          .map((e) => e.value)
          .firstOrNull;
      final scopeToken = resolvedToken ??
          (authHeader != null && authHeader.toLowerCase().startsWith('bearer ')
              ? authHeader.substring(7).trim()
              : null);
      cacheKey = '${_hashTokenScope(scopeToken)}|${uri.toString()}';
      cachedEntry = _peekEtagCache(cacheKey);
      final hasExplicitIfNoneMatch = requestHeaders.keys
          .any((k) => k.toLowerCase() == 'if-none-match');
      if (cachedEntry != null && !hasExplicitIfNoneMatch) {
        requestHeaders['If-None-Match'] = cachedEntry.etag;
      }
    }

    late http.Response response;
    try {
      final encodedBody = body != null ? jsonEncode(body) : null;
      switch (method) {
        case 'GET':
          response = await _httpClient
              .get(uri, headers: requestHeaders)
              .timeout(effectiveTimeout);
        case 'POST':
          response = await _httpClient
              .post(uri, headers: requestHeaders, body: encodedBody)
              .timeout(effectiveTimeout);
        case 'PUT':
          response = await _httpClient
              .put(uri, headers: requestHeaders, body: encodedBody)
              .timeout(effectiveTimeout);
        case 'PATCH':
          response = await _httpClient
              .patch(uri, headers: requestHeaders, body: encodedBody)
              .timeout(effectiveTimeout);
        case 'DELETE':
          response = await _httpClient
              .delete(uri, headers: requestHeaders, body: encodedBody)
              .timeout(effectiveTimeout);
        default:
          throw ApiException(
            statusCode: 0,
            message: 'Phương thức HTTP không được hỗ trợ: $method',
          );
      }
    } on TimeoutException {
      throw const ApiException(
        statusCode: 408,
        message: 'Hết thời gian kết nối tới máy chủ.',
      );
    } on http.ClientException catch (e) {
      if (await _tryRecoverLocalConnection(allowRecovery)) {
        return _sendJson(
          method: method,
          path: path,
          queryParameters: queryParameters,
          headers: headers,
          body: body,
          authenticated: authenticated,
          timeout: timeout,
          allowRecovery: false,
        );
      }
      throw ApiException(
        statusCode: 0,
        message: 'Lỗi kết nối mạng (${e.message}).',
      );
    } catch (e) {
      if (PlatformInfo.isNetworkSocketError(e)) {
        if (await _tryRecoverLocalConnection(allowRecovery)) {
          return _sendJson(
            method: method,
            path: path,
            queryParameters: queryParameters,
            headers: headers,
            body: body,
            authenticated: authenticated,
            timeout: timeout,
            allowRecovery: false,
          );
        }
        throw ApiException(
          statusCode: 0,
          message: 'Không thể kết nối tới máy chủ ($e).',
        );
      }
      rethrow;
    }

    if (method == 'GET' &&
        response.statusCode == 304 &&
        cacheKey != null &&
        cachedEntry != null) {
      _touchEtagCache(cacheKey, cachedEntry);
      return _cloneJsonValue(cachedEntry.decodedBody);
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (response.body.isEmpty) {
        return null;
      }
      final decoded = jsonDecode(response.body);
      if (method == 'GET' && response.statusCode == 200 && cacheKey != null) {
        final etag = response.headers['etag']?.trim();
        if (etag != null && etag.isNotEmpty) {
          _touchEtagCache(
            cacheKey,
            _EtagCacheEntry(
              etag: etag,
              decodedBody: _cloneJsonValue(decoded),
            ),
          );
        }
      }
      return decoded;
    }

    throw _parseError(response);
  }

  ApiException _parseError(http.Response response) {
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) {
        final message = decoded['message']?.toString();
        final error = decoded['error']?.toString();
        final status = (decoded['statusCode'] as num?)?.toInt() ?? response.statusCode;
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
    } catch (_) {
      // Fallback to HTTP status below if body is not JSON.
    }

    return ApiException(
      statusCode: response.statusCode,
      message: 'Yêu cầu thất bại (mã ${response.statusCode}).',
    );
  }
}
