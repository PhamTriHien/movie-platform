import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math';

import 'package:web/web.dart' as web;

abstract final class PlatformInfo {
  static bool get isAndroidTv => false;
  static void setAndroidTv(bool value) {}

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

  static Future<String?> readLocalFileText(String path) async => null;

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

  static void Function() listenWebStorageChanges(
    void Function(String? key) onChanged,
  ) {
    final web.EventListener listener = ((web.Event event) {
      final storageEvent = event as web.StorageEvent;
      onChanged(storageEvent.key);
    }).toJS;
    web.window.addEventListener('storage', listener);
    return () => web.window.removeEventListener('storage', listener);
  }

  static const _authRefreshLockKey = 'movie_platform_kv_auth_refresh_lock_v1';
  static const _authRefreshLockTtlMs = 8000;

  static Future<T> runWithAuthRefreshLock<T>(
    Future<T> Function() action,
  ) async {
    var actionEntered = false;
    try {
      final navigatorObj = web.window.navigator as JSObject;
      final locksObj = navigatorObj['locks'];
      if (locksObj != null && (locksObj as JSObject).has('request')) {
        late T result;
        Object? error;
        StackTrace? stackTrace;
        var completed = false;
        final promise = web.window.navigator.locks.request(
          _authRefreshLockKey,
          ((JSAny? _) {
            return () async {
              actionEntered = true;
              try {
                result = await action();
                completed = true;
              } catch (e, st) {
                error = e;
                stackTrace = st;
              }
              return null;
            }().toJS;
          }).toJS,
        );
        await promise.toDart;
        if (error != null) {
          Error.throwWithStackTrace(error!, stackTrace!);
        }
        if (completed) {
          return result;
        }
      }
    } catch (e, st) {
      if (actionEntered) {
        Error.throwWithStackTrace(e, st);
      }
    }

    return _runWithLocalStorageLeaseLock(action);
  }

  static Future<T> _runWithLocalStorageLeaseLock<T>(
    Future<T> Function() action,
  ) async {
    final owner =
        '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 30)}';
    final deadlineMs =
        DateTime.now().millisecondsSinceEpoch + _authRefreshLockTtlMs + 500;
    var acquired = false;

    while (true) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      try {
        final raw = web.window.localStorage.getItem(_authRefreshLockKey);
        var lockBusy = false;
        if (raw != null && raw.isNotEmpty) {
          final parsed = jsonDecode(raw);
          if (parsed is Map<String, dynamic>) {
            final expiresAtMs = (parsed['expiresAtMs'] as num?)?.toInt() ?? 0;
            final holder = parsed['owner']?.toString() ?? '';
            if (expiresAtMs > nowMs && holder.isNotEmpty && holder != owner) {
              lockBusy = true;
            }
          }
        }
        if (!lockBusy || nowMs >= deadlineMs) {
          web.window.localStorage.setItem(
            _authRefreshLockKey,
            jsonEncode({
              'owner': owner,
              'expiresAtMs': nowMs + _authRefreshLockTtlMs,
            }),
          );
          final verifyRaw = web.window.localStorage.getItem(_authRefreshLockKey);
          if (verifyRaw != null) {
            final verified = jsonDecode(verifyRaw);
            if (verified is Map<String, dynamic> &&
                verified['owner']?.toString() == owner) {
              acquired = true;
              break;
            }
          }
        }
      } catch (_) {
        break;
      }
      if (nowMs >= deadlineMs) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }

    try {
      return await action();
    } finally {
      if (acquired) {
        try {
          final raw = web.window.localStorage.getItem(_authRefreshLockKey);
          if (raw != null) {
            final parsed = jsonDecode(raw);
            if (parsed is Map<String, dynamic> &&
                parsed['owner']?.toString() == owner) {
              web.window.localStorage.removeItem(_authRefreshLockKey);
            }
          }
        } catch (_) {}
      }
    }
  }
}
