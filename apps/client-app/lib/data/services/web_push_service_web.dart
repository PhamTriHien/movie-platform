import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

class WebPushSubscriptionData {
  const WebPushSubscriptionData({
    required this.endpoint,
    required this.p256dh,
    required this.auth,
  });

  final String endpoint;
  final String p256dh;
  final String auth;

  Map<String, Object?> toJson() => {
        'endpoint': endpoint,
        'keys': {
          'p256dh': p256dh,
          'auth': auth,
        },
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WebPushSubscriptionData &&
          endpoint == other.endpoint &&
          p256dh == other.p256dh &&
          auth == other.auth;

  @override
  int get hashCode => Object.hash(endpoint, p256dh, auth);
}

class WebPushService {
  const WebPushService();

  static const Duration _serviceWorkerReadyTimeout = Duration(seconds: 10);

  bool get isSupported {
    try {
      final win = web.window as JSObject;
      final nav = web.window.navigator as JSObject;
      final notifProp = win.hasProperty('Notification'.toJS).toDart
          ? win.getProperty<JSAny?>('Notification'.toJS)
          : null;
      final pushProp = win.hasProperty('PushManager'.toJS).toDart
          ? win.getProperty<JSAny?>('PushManager'.toJS)
          : null;
      final swProp = nav.hasProperty('serviceWorker'.toJS).toDart
          ? nav.getProperty<JSAny?>('serviceWorker'.toJS)
          : null;
      return notifProp != null &&
          !notifProp.isUndefinedOrNull &&
          pushProp != null &&
          !pushProp.isUndefinedOrNull &&
          swProp != null &&
          !swProp.isUndefinedOrNull;
    } catch (_) {
      return false;
    }
  }

  Future<String> getPermissionState() async {
    if (!isSupported) return 'unsupported';
    try {
      final raw = web.Notification.permission.trim().toLowerCase();
      if (raw == 'granted' || raw == 'denied' || raw == 'default') {
        return raw;
      }
      return 'default';
    } catch (_) {
      return 'unsupported';
    }
  }

  Future<WebPushSubscriptionData?> getCurrentSubscription() async {
    if (!isSupported) return null;
    try {
      final registration = await _readyRegistration();
      if (registration == null) return null;
      final subscription =
          await registration.pushManager.getSubscription().toDart;
      return _extractSubscriptionData(subscription);
    } catch (_) {
      return null;
    }
  }

  Future<WebPushSubscriptionData?> subscribe(
    String vapidPublicKeyBase64Url,
  ) async {
    if (!isSupported) return null;
    final appServerKeyBytes = _decodeBase64Url(vapidPublicKeyBase64Url);
    if (appServerKeyBytes == null || appServerKeyBytes.isEmpty) return null;
    try {
      var permission = await getPermissionState();
      if (permission == 'denied' || permission == 'unsupported') {
        return null;
      }
      if (permission != 'granted') {
        permission = (await web.Notification.requestPermission().toDart)
            .toDart
            .trim()
            .toLowerCase();
        if (permission != 'granted') {
          return null;
        }
      }
      final registration = await _readyRegistration();
      if (registration == null) return null;
      final existing = await registration.pushManager.getSubscription().toDart;
      if (existing != null) {
        final existingKeyBytes =
            existing.options.applicationServerKey?.toDart.asUint8List();
        if (existingKeyBytes != null &&
            _bytesEqual(existingKeyBytes, appServerKeyBytes)) {
          final existingData = _extractSubscriptionData(existing);
          if (existingData != null) {
            return existingData;
          }
        }
        try {
          await existing.unsubscribe().toDart;
        } catch (_) {}
      }
      final subscription = await registration.pushManager
          .subscribe(
            web.PushSubscriptionOptionsInit(
              userVisibleOnly: true,
              applicationServerKey: appServerKeyBytes.toJS,
            ),
          )
          .toDart;
      return _extractSubscriptionData(subscription);
    } catch (_) {
      return null;
    }
  }

  Future<String?> unsubscribe() async {
    if (!isSupported) return null;
    try {
      final registration = await _readyRegistration();
      if (registration == null) return null;
      final subscription =
          await registration.pushManager.getSubscription().toDart;
      if (subscription == null) return null;
      final endpoint = subscription.endpoint.trim();
      await subscription.unsubscribe().toDart;
      return endpoint.isEmpty ? null : endpoint;
    } catch (_) {
      return null;
    }
  }

  Future<web.ServiceWorkerRegistration?> _readyRegistration() async {
    try {
      final registration = await web.window.navigator.serviceWorker.ready.toDart
          .timeout(_serviceWorkerReadyTimeout);
      final regObj = registration as JSObject;
      if (!regObj.hasProperty('pushManager'.toJS).toDart) return null;
      return registration;
    } catch (_) {
      return null;
    }
  }

  WebPushSubscriptionData? _extractSubscriptionData(
    web.PushSubscription? subscription,
  ) {
    if (subscription == null) return null;
    final endpoint = subscription.endpoint.trim();
    if (endpoint.isEmpty) return null;
    final p256dhBuf = subscription.getKey('p256dh');
    final authBuf = subscription.getKey('auth');
    if (p256dhBuf == null || authBuf == null) return null;
    final p256dhBytes = p256dhBuf.toDart.asUint8List();
    final authBytes = authBuf.toDart.asUint8List();
    if (p256dhBytes.isEmpty || authBytes.isEmpty) return null;
    return WebPushSubscriptionData(
      endpoint: endpoint,
      p256dh: _encodeBase64UrlNoPad(p256dhBytes),
      auth: _encodeBase64UrlNoPad(authBytes),
    );
  }

  Uint8List? _decodeBase64Url(String input) {
    final clean = input.trim();
    if (clean.isEmpty) return null;
    try {
      final normalized = base64Url.normalize(clean);
      final decoded = base64Url.decode(normalized);
      return decoded.isEmpty ? null : decoded;
    } catch (_) {
      return null;
    }
  }

  String _encodeBase64UrlNoPad(Uint8List bytes) =>
      base64UrlEncode(bytes).replaceAll('=', '');

  bool _bytesEqual(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i += 1) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
