import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../domain/ports/window_control_port.dart';

class PlatformWindowService implements WindowControlPort {
  PlatformWindowService({MethodChannel? channel})
      : _channel = channel ?? _defaultChannel {
    _ensureHandlerRegistered();
  }

  static const MethodChannel _defaultChannel = MethodChannel(
    'com.movieplatform/window_controls',
  );

  final MethodChannel _channel;
  final ValueNotifier<bool> _isInPictureInPicture = ValueNotifier<bool>(false);
  final StreamController<String> _mediaCommandsController =
      StreamController<String>.broadcast();
  bool _handlerRegistered = false;
  bool _disposed = false;

  void _ensureHandlerRegistered() {
    if (_handlerRegistered || _disposed) return;
    try {
      _channel.setMethodCallHandler(_handleNativeCall);
      _handlerRegistered = true;
    } catch (_) {
      // Ignore if ServicesBinding has not been initialized yet in pure unit tests.
    }
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (_disposed) return null;
    switch (call.method) {
      case 'onPictureInPictureModeChanged':
        final args = call.arguments;
        bool? inPip;
        if (args is bool) {
          inPip = args;
        } else if (args is Map) {
          final raw = args['isInPictureInPicture'] ??
              args['inPip'] ??
              args['enabled'];
          if (raw is bool) {
            inPip = raw;
          }
        }
        if (inPip != null && _isInPictureInPicture.value != inPip) {
          _isInPictureInPicture.value = inPip;
        }
        return null;
      case 'onMediaCommand':
        final args = call.arguments;
        String? command;
        if (args is String) {
          command = args.trim();
        } else if (args is Map) {
          command = args['command']?.toString().trim();
        }
        if (command != null &&
            command.isNotEmpty &&
            !_mediaCommandsController.isClosed) {
          _mediaCommandsController.add(command);
        }
        return null;
      default:
        return null;
    }
  }

  @override
  ValueListenable<bool> get isInPictureInPicture => _isInPictureInPicture;

  @override
  Stream<String> get mediaCommands => _mediaCommandsController.stream;

  @override
  Future<void> setAlwaysOnTop(bool enabled) async {
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) return;
    _ensureHandlerRegistered();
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
    _ensureHandlerRegistered();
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
    _ensureHandlerRegistered();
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
  Future<bool> exitPictureInPicture() async {
    if (!Platform.isAndroid && !Platform.isWindows) return false;
    _ensureHandlerRegistered();
    try {
      final exited = await _channel.invokeMethod<bool>(
        'exitPictureInPicture',
      );
      return exited ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> startWindowDrag() async {
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) {
      return false;
    }
    _ensureHandlerRegistered();
    try {
      final started = await _channel.invokeMethod<bool>('startWindowDrag');
      return started ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> setPipPlaybackState({
    required bool isPlaying,
    bool autoEnterEnabled = false,
  }) async {
    if (!Platform.isAndroid && !Platform.isWindows) return false;
    _ensureHandlerRegistered();
    try {
      final updated = await _channel.invokeMethod<bool>(
        'setPipPlaybackState',
        {
          'isPlaying': isPlaying,
          'autoEnterEnabled': autoEnterEnabled,
        },
      );
      return updated ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> updateMediaMetadata({
    required String title,
    String? subtitle,
    String? artworkUrl,
    required bool isPlaying,
    bool canGoNext = false,
    bool canGoPrevious = false,
  }) async {
    if (!Platform.isAndroid &&
        !Platform.isWindows &&
        !Platform.isLinux &&
        !Platform.isMacOS) {
      return false;
    }
    _ensureHandlerRegistered();
    try {
      final updated = await _channel.invokeMethod<bool>(
        'updateMediaMetadata',
        {
          'title': title,
          'subtitle': subtitle,
          'artworkUrl': artworkUrl,
          'isPlaying': isPlaying,
          'canGoNext': canGoNext,
          'canGoPrevious': canGoPrevious,
        },
      );
      return updated ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> setScreenBrightness(double brightness) async {
    if (!Platform.isAndroid) return;
    _ensureHandlerRegistered();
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
    _ensureHandlerRegistered();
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

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_handlerRegistered) {
      try {
        _channel.setMethodCallHandler(null);
      } catch (_) {}
      _handlerRegistered = false;
    }
    _isInPictureInPicture.dispose();
    unawaited(_mediaCommandsController.close());
  }
}
