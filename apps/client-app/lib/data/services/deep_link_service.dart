import 'dart:async';

import 'package:flutter/services.dart';

class DeepLinkService {
  DeepLinkService({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(_channelName) {
    _channel.setMethodCallHandler(_handleMethodCall);
  }

  static const String _channelName = 'com.movieplatform/deep_links';

  final MethodChannel _channel;
  final _uriController = StreamController<Uri>.broadcast();
  bool _disposed = false;

  Stream<Uri> get uriStream => _uriController.stream;

  Future<Uri?> getInitialUri() async {
    try {
      final raw = await _channel.invokeMethod<String>('getInitialLink');
      if (raw == null || raw.trim().isEmpty) return null;
      return Uri.tryParse(raw.trim());
    } catch (_) {
      return null;
    }
  }

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    if (_disposed) return null;
    if (call.method == 'onDeepLink') {
      final raw = call.arguments as String?;
      if (raw != null && raw.trim().isNotEmpty) {
        final parsed = Uri.tryParse(raw.trim());
        if (parsed != null) {
          _uriController.add(parsed);
        }
      }
    }
    return null;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _channel.setMethodCallHandler(null);
    await _uriController.close();
  }
}
