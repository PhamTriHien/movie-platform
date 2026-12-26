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

  Map<String, Object?> _buildOptionalPipArgs({
    double? aspectWidth,
    double? aspectHeight,
    Rect? sourceRect,
    String? title,
    String? subtitle,
  }) {
    final args = <String, Object?>{};
    if (aspectWidth != null && aspectWidth.isFinite && aspectWidth > 0) {
      args['aspectWidth'] = aspectWidth;
    }
    if (aspectHeight != null && aspectHeight.isFinite && aspectHeight > 0) {
      args['aspectHeight'] = aspectHeight;
    }
    if (sourceRect != null &&
        !sourceRect.isEmpty &&
        sourceRect.left.isFinite &&
        sourceRect.top.isFinite &&
        sourceRect.right.isFinite &&
        sourceRect.bottom.isFinite) {
      args['sourceRect'] = <String, int>{
        'left': sourceRect.left.round(),
        'top': sourceRect.top.round(),
        'right': sourceRect.right.round(),
        'bottom': sourceRect.bottom.round(),
      };
    }
    if (title != null) {
      args['title'] = title;
    }
    if (subtitle != null) {
      args['subtitle'] = subtitle;
    }
    return args;
  }

  @override
  Future<bool> enterPictureInPicture({
    double? aspectWidth,
    double? aspectHeight,
    Rect? sourceRect,
    String? title,
    String? subtitle,
  }) async {
    if (!Platform.isAndroid && !Platform.isWindows) return false;
    _ensureHandlerRegistered();
    try {
      final args = _buildOptionalPipArgs(
        aspectWidth: aspectWidth,
        aspectHeight: aspectHeight,
        sourceRect: sourceRect,
        title: title,
        subtitle: subtitle,
      );
      final entered = args.isEmpty
          ? await _channel.invokeMethod<bool>('enterPictureInPicture')
          : await _channel.invokeMethod<bool>('enterPictureInPicture', args);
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
    double? aspectWidth,
    double? aspectHeight,
    Rect? sourceRect,
    String? title,
    String? subtitle,
  }) async {
    if (!Platform.isAndroid && !Platform.isWindows) return false;
    _ensureHandlerRegistered();
    try {
      final args = <String, Object?>{
        'isPlaying': isPlaying,
        'autoEnterEnabled': autoEnterEnabled,
        ..._buildOptionalPipArgs(
          aspectWidth: aspectWidth,
          aspectHeight: aspectHeight,
          sourceRect: sourceRect,
          title: title,
          subtitle: subtitle,
        ),
      };
      final updated = await _channel.invokeMethod<bool>(
        'setPipPlaybackState',
        args,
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
    String? artist,
    String? album,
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
          'artist': artist,
          'album': album,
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
  Future<void> updateMediaPositionState({
    required double durationSeconds,
    required double positionSeconds,
    double playbackRate = 1.0,
  }) async {}

  @override
  Future<void> syncThemeColor(String hex) async {}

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
