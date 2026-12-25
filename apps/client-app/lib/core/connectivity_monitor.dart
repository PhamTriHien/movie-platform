import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'connectivity_monitor_platform_io.dart'
    if (dart.library.js_interop) 'connectivity_monitor_platform_web.dart';

class ConnectivityMonitor extends ChangeNotifier {
  ConnectivityMonitor({
    this._apiBaseUrlProvider,
    http.Client? httpClient,
    bool? initialOffline,
  })  : _httpClient = httpClient,
        _ownsHttpClient = httpClient == null,
        _isOffline = ValueNotifier<bool>(
          initialOffline ?? readInitialBrowserOffline(),
        ) {
    _stopBrowserListener = listenBrowserConnectivity(_setOffline);
  }

  static ConnectivityMonitor? _global;

  static ConnectivityMonitor get global => _global ??= ConnectivityMonitor();

  static void registerGlobal(ConnectivityMonitor monitor) {
    _global = monitor;
  }

  static void clearGlobal(ConnectivityMonitor monitor) {
    if (identical(_global, monitor)) {
      _global = null;
    }
  }

  final String Function()? _apiBaseUrlProvider;
  http.Client? _httpClient;
  final bool _ownsHttpClient;
  final ValueNotifier<bool> _isOffline;
  void Function()? _stopBrowserListener;
  bool _disposed = false;

  ValueListenable<bool> get isOffline => _isOffline;

  void _setOffline(bool offline) {
    if (_disposed || _isOffline.value == offline) return;
    _isOffline.value = offline;
    notifyListeners();
  }

  void reportNetworkOffline() => _setOffline(true);

  void reportNetworkOnline() => _setOffline(false);

  Future<bool> checkReachability({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (_disposed) return !_isOffline.value;

    if (readInitialBrowserOffline()) {
      _setOffline(true);
      return false;
    }

    final rawBase = _apiBaseUrlProvider?.call().trim() ?? '';
    if (rawBase.isEmpty) {
      _setOffline(false);
      return true;
    }

    final normalizedBase = rawBase.endsWith('/')
        ? rawBase.substring(0, rawBase.length - 1)
        : rawBase;
    final healthUrl = normalizedBase.endsWith('/v1/health')
        ? normalizedBase
        : '$normalizedBase/v1/health';
    final uri = Uri.tryParse(healthUrl);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      return !_isOffline.value;
    }

    final client = _httpClient ??= http.Client();
    try {
      final response = await client
          .get(uri, headers: const {'Accept': 'application/json'})
          .timeout(timeout);
      final reachable = response.statusCode >= 200 && response.statusCode < 500;
      _setOffline(!reachable);
      return reachable;
    } catch (_) {
      _setOffline(true);
      return false;
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    clearGlobal(this);
    _stopBrowserListener?.call();
    _stopBrowserListener = null;
    if (_ownsHttpClient) {
      _httpClient?.close();
    }
    _httpClient = null;
    _isOffline.dispose();
    super.dispose();
  }
}
