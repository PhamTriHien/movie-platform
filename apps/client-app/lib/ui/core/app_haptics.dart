import 'dart:async';

import 'package:flutter/services.dart';

import '../../core/platform/platform_info.dart';

abstract final class AppHaptics {
  static bool get _isEnabled =>
      PlatformInfo.isAndroid && !PlatformInfo.isAndroidTv;

  static void selection() {
    if (!_isEnabled) return;
    unawaited(HapticFeedback.selectionClick());
  }

  static void lightImpact() {
    if (!_isEnabled) return;
    unawaited(HapticFeedback.lightImpact());
  }

  static void mediumImpact() {
    if (!_isEnabled) return;
    unawaited(HapticFeedback.mediumImpact());
  }
}
