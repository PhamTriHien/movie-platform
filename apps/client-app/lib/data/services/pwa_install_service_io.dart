import 'package:flutter/foundation.dart';

class PlatformPwaInstallAdapter {
  final ValueNotifier<bool> _canInstall = ValueNotifier<bool>(false);

  ValueListenable<bool> get canInstall => _canInstall;

  Future<String> triggerInstall() async => 'unavailable';

  void dispose() {
    _canInstall.dispose();
  }
}
