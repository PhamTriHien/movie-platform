import 'dart:io';

import 'package:flutter/services.dart';

import '../../domain/ports/window_control_port.dart';

class PlatformWindowService implements WindowControlPort {
  static const MethodChannel _channel = MethodChannel(
    'com.movieplatform/window_controls',
  );

  @override
  Future<void> setAlwaysOnTop(bool enabled) async {
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) return;
    try {
      await _channel.invokeMethod<void>('setAlwaysOnTop', {
        'enabled': enabled,
      });
    } on MissingPluginException {
      // Ignore on platforms without a registered native window handler.
    } on PlatformException {
      // Ignore native window errors to avoid breaking playback controls.
    }
  }

  @override
  Future<void> setFullscreen(bool enabled) async {
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) return;
    try {
      await _channel.invokeMethod<void>('setFullscreen', {
        'enabled': enabled,
      });
    } on MissingPluginException {
      // Ignore on platforms without a registered native window handler.
    } on PlatformException {
      // Ignore native window errors to avoid breaking playback controls.
    }
  }

  @override
  Future<bool> enterPictureInPicture() async {
    if (!Platform.isAndroid && !Platform.isWindows) return false;
    try {
      final entered = await _channel.invokeMethod<bool>(
        'enterPictureInPicture',
      );
      return entered ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> setScreenBrightness(double brightness) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('setScreenBrightness', {
        'brightness': brightness.clamp(0.0, 1.0),
      });
    } on MissingPluginException {
      // Ignore if native handler is unavailable.
    } on PlatformException {
      // Ignore native brightness update failures.
    }
  }

  @override
  Future<void> setKeepScreenOn(bool enabled) async {
    if (!Platform.isAndroid && !Platform.isWindows) return;
    try {
      await _channel.invokeMethod<void>('setKeepScreenOn', {
        'enabled': enabled,
      });
    } on MissingPluginException {
      // Ignore if native handler is unavailable.
    } on PlatformException {
      // Ignore native keep-awake failures.
    }
  }
}
