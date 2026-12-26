import 'package:flutter/foundation.dart';

class PlatformPwaInstallAdapter {
  final ValueNotifier<bool> _canInstall = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _updateAvailable = ValueNotifier<bool>(false);

  ValueListenable<bool> get canInstall => _canInstall;

  ValueListenable<bool> get updateAvailableListenable => _updateAvailable;

  Future<String> triggerInstall() async => 'unavailable';

  bool applyAppUpdate() => false;

  void dispose() {
    _canInstall.dispose();
    _updateAvailable.dispose();
  }
}
