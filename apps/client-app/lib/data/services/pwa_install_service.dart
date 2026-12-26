import 'package:flutter/foundation.dart';

import 'pwa_install_service_io.dart'
    if (dart.library.js_interop) 'pwa_install_service_web.dart';

class PwaInstallService {
  PwaInstallService({
    ValueListenable<bool>? canInstallOverride,
    Future<String> Function()? triggerInstallOverride,
    ValueListenable<bool>? updateAvailableOverride,
    bool Function()? applyAppUpdateOverride,
  })  : _adapter = canInstallOverride == null &&
                triggerInstallOverride == null &&
                updateAvailableOverride == null &&
                applyAppUpdateOverride == null
            ? PlatformPwaInstallAdapter()
            : null,
        _canInstallOverride = canInstallOverride,
        _triggerInstallOverride = triggerInstallOverride,
        _updateAvailableOverride = updateAvailableOverride,
        _applyAppUpdateOverride = applyAppUpdateOverride;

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
  final ValueListenable<bool>? _updateAvailableOverride;
  final bool Function()? _applyAppUpdateOverride;
  final ValueNotifier<bool> _fallbackCanInstall = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _fallbackUpdateAvailable =
      ValueNotifier<bool>(false);
  bool _disposed = false;

  ValueListenable<bool> get canInstall =>
      _canInstallOverride ?? _adapter?.canInstall ?? _fallbackCanInstall;

  ValueListenable<bool> get updateAvailableListenable =>
      _updateAvailableOverride ??
      _adapter?.updateAvailableListenable ??
      _fallbackUpdateAvailable;

  Future<String> triggerInstall() async {
    if (_disposed) return 'unavailable';
    if (_triggerInstallOverride != null) {
      return _triggerInstallOverride();
    }
    return _adapter?.triggerInstall() ?? 'unavailable';
  }

  bool applyAppUpdate() {
    if (_disposed) return false;
    if (_applyAppUpdateOverride != null) {
      return _applyAppUpdateOverride();
    }
    return _adapter?.applyAppUpdate() ?? false;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    clearShared(this);
    _adapter?.dispose();
    _fallbackCanInstall.dispose();
    _fallbackUpdateAvailable.dispose();
  }
}
