import 'dart:js_interop';

import 'package:web/web.dart' as web;

abstract final class PlatformInfo {
  static bool get isWeb => true;
  static bool get isAndroid => false;
  static bool get isIOS => false;
  static bool get isWindows => false;
  static bool get isMacOS => false;
  static bool get isLinux => false;
  static bool get isDesktop => false;
  static bool get isTouchDevice {
    final ua = web.window.navigator.userAgent.toLowerCase();
    return ua.contains('android') ||
        ua.contains('iphone') ||
        ua.contains('ipad');
  }

  static String get platformName => 'web';

  static String get deviceName {
    final ua = web.window.navigator.userAgent;
    if (ua.contains('Edg/')) return 'Microsoft Edge Web';
    if (ua.contains('Chrome/')) return 'Google Chrome Web';
    if (ua.contains('Firefox/')) return 'Mozilla Firefox Web';
    if (ua.contains('Safari/')) return 'Safari Web';
    return 'Web Browser';
  }

  static String defaultApiBaseUrl() {
    final loc = web.window.location;
    final host = loc.hostname.toLowerCase();
    if (host == 'localhost' || host == '127.0.0.1' || host.isEmpty) {
      return 'http://localhost:4000';
    }
    return '${loc.protocol}//${loc.hostname}:4000';
  }

  static bool isNetworkSocketError(Object error) => false;

  static bool localFileExistsSync(String path) => false;

  static String? get webOrigin {
    try {
      final origin = web.window.location.origin.trim();
      return origin.isEmpty ? null : origin;
    } catch (_) {
      return null;
    }
  }

  static Uri? get webCurrentUri {
    try {
      return Uri.tryParse(web.window.location.href);
    } catch (_) {
      return null;
    }
  }

  static void replaceWebPath(String path) {
    try {
      web.window.history.replaceState(null, '', path);
    } catch (_) {}
  }

  static void navigateWebSameTab(Uri uri) {
    web.window.location.assign(uri.toString());
  }

  static bool get isEmbeddedBrowser {
    final ua = web.window.navigator.userAgent;
    return ua.contains('Antigravity/') ||
        ua.contains('Electron/') ||
        ua.contains('; wv)');
  }

  static bool get isWebPopupWindow {
    try {
      return web.window.opener != null;
    } catch (_) {
      return false;
    }
  }

  static bool openWebPopup(Uri uri, {String name = 'movie_oauth_popup'}) {
    try {
      return web.window.open(
            uri.toString(),
            name,
            'popup=yes,width=520,height=680',
          ) !=
          null;
    } catch (_) {
      return false;
    }
  }

  static void closeWebWindowIfPopup() {
    try {
      if (web.window.opener != null) {
        web.window.close();
      }
    } catch (_) {}
  }

  static void Function() listenWebStorageChanges(void Function() onChanged) {
    final web.EventListener listener = ((web.Event _) => onChanged()).toJS;
    web.window.addEventListener('storage', listener);
    return () => web.window.removeEventListener('storage', listener);
  }
}
