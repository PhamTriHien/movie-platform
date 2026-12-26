import 'package:flutter/foundation.dart';

import 'pwa_install_service_io.dart'
    if (dart.library.js_interop) 'pwa_install_service_web.dart';

class PwaInstallService {
  PwaInstallService({
    ValueListenable<bool>? canInstallOverride,
    Future<String> Function()? triggerInstallOverride,
  })  : _adapter =
            canInstallOverride == null && triggerInstallOverride == null
                ? PlatformPwaInstallAdapter()
                : null,
        _canInstallOverride = canInstallOverride,
        _triggerInstallOverride = triggerInstallOverride;

  static PwaInstallService? _shared;
  static PwaInstallService get shared => _shared ??= PwaInstallService();

  static void registerShared(PwaInstallService service) {
    _shared = service;
  }

  static void clearShared(PwaInstallService service) {
    if (identical(_shared, service)) {
      _shared = null;
    }
  }

  final PlatformPwaInstallAdapter? _adapter;
  final ValueListenable<bool>? _canInstallOverride;
  final Future<String> Function()? _triggerInstallOverride;
  bool _disposed = false;

  ValueListenable<bool> get canInstall =>
      _canInstallOverride ?? _adapter!.canInstall;

  Future<String> triggerInstall() async {
    if (_disposed) return 'unavailable';
    if (_triggerInstallOverride != null) {
      return _triggerInstallOverride();
    }
    return _adapter?.triggerInstall() ?? 'unavailable';
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    clearShared(this);
    _adapter?.dispose();
  }
}
