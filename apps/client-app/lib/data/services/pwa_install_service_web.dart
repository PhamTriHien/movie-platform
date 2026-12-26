import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

class PlatformPwaInstallAdapter {
  PlatformPwaInstallAdapter() : _canInstall = ValueNotifier<bool>(_readCanInstall()) {
    _onInstallable = ((web.Event _) {
      if (_disposed) return;
      _canInstall.value = _readCanInstall();
    }).toJS;
    _onAppInstalled = ((web.Event _) {
      if (_disposed) return;
      _canInstall.value = false;
    }).toJS;
    try {
      web.window.addEventListener('mp-pwa-installable', _onInstallable);
      web.window.addEventListener('appinstalled', _onAppInstalled);
    } catch (_) {}
  }

  final ValueNotifier<bool> _canInstall;
  late final web.EventListener _onInstallable;
  late final web.EventListener _onAppInstalled;
  bool _disposed = false;

  ValueListenable<bool> get canInstall => _canInstall;

  static bool _readCanInstall() {
    try {
      final win = web.window as JSObject;
      if (!win.has('__mpCanInstallPwa')) return false;
      final res = win.callMethod<JSAny?>('__mpCanInstallPwa'.toJS);
      if (res == null) return false;
      return (res as JSBoolean).toDart;
    } catch (_) {
      return false;
    }
  }

  Future<String> triggerInstall() async {
    if (_disposed) return 'unavailable';
    try {
      final win = web.window as JSObject;
      if (!win.has('__mpTriggerPwaInstall')) {
        _canInstall.value = false;
        return 'unavailable';
      }
      final raw = win.callMethod<JSAny?>('__mpTriggerPwaInstall'.toJS);
      if (raw == null) {
        _canInstall.value = _readCanInstall();
        return 'unavailable';
      }
      final resolved = await (raw as JSPromise<JSAny?>).toDart;
      final outcome = resolved?.dartify()?.toString() ?? 'unavailable';
      if (!_disposed) {
        _canInstall.value = outcome == 'accepted' ? false : _readCanInstall();
      }
      return outcome;
    } catch (_) {
      if (!_disposed) {
        _canInstall.value = false;
      }
      return 'unavailable';
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    try {
      web.window.removeEventListener('mp-pwa-installable', _onInstallable);
      web.window.removeEventListener('appinstalled', _onAppInstalled);
    } catch (_) {}
    _canInstall.dispose();
  }
}
