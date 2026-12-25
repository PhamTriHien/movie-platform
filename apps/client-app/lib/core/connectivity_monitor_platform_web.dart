import 'dart:js_interop';

import 'package:web/web.dart' as web;

bool readInitialBrowserOffline() {
  try {
    return !web.window.navigator.onLine;
  } catch (_) {
    return false;
  }
}

void Function() listenBrowserConnectivity(
  void Function(bool isOffline) onChanged,
) {
  final web.EventListener onOnline = ((web.Event _) {
    onChanged(false);
  }).toJS;
  final web.EventListener onOffline = ((web.Event _) {
    onChanged(true);
  }).toJS;
  try {
    web.window.addEventListener('online', onOnline);
    web.window.addEventListener('offline', onOffline);
  } catch (_) {
    return () {};
  }
  return () {
    try {
      web.window.removeEventListener('online', onOnline);
      web.window.removeEventListener('offline', onOffline);
    } catch (_) {}
  };
}
