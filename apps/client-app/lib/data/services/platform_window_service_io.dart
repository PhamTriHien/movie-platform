import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../domain/ports/window_control_port.dart';

class PlatformWindowService implements WindowControlPort {
  PlatformWindowService({
    MethodChannel? channel,
    this._registerCallbackHandler = true,
    @visibleForTesting bool? isWindowsOverride,
    @visibleForTesting bool? isAndroidOverride,
  })  : _channel = channel ?? _defaultChannel,
        _isWindows = isWindowsOverride ?? Platform.isWindows,
        _isAndroid = isAndroidOverride ?? Platform.isAndroid {
    if (_registerCallbackHandler) {
      _ensureHandlerRegistered();
    }
  }

  static const MethodChannel _defaultChannel = MethodChannel(
    'com.movieplatform/window_controls',
  );

  final MethodChannel _channel;
  final bool _registerCallbackHandler;
  final bool _isWindows;
  final bool _isAndroid;
  final ValueNotifier<bool> _isInPictureInPicture = ValueNotifier<bool>(false);
  final StreamController<String> _mediaCommandsController =
      StreamController<String>.broadcast();
  bool _handlerRegistered = false;
  bool _disposed = false;

  bool get _isDesktop =>
      _isWindows || (!_isAndroid && (Platform.isLinux || Platform.isMacOS));

  void _ensureHandlerRegistered() {
    if (!_registerCallbackHandler || _handlerRegistered || _disposed) return;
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
    if (!_isDesktop) return;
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
    if (!_isDesktop) return;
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
    if (!_isAndroid && !_isWindows) return false;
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
    if (!_isAndroid && !_isWindows) return false;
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
    if (!_isDesktop) {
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
    if (!_isAndroid && !_isWindows) return false;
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
    if (!_isAndroid && !_isDesktop) {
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
  }) async {
    if (!_isWindows) return;
    _ensureHandlerRegistered();
    final safeDuration = (durationSeconds.isFinite && durationSeconds > 0)
        ? durationSeconds
        : 0.0;
    final safePosition = safeDuration > 0 && positionSeconds.isFinite
        ? positionSeconds.clamp(0.0, safeDuration).toDouble()
        : 0.0;
    final safeRate =
        (playbackRate.isFinite && playbackRate >= 0) ? playbackRate : 1.0;
    try {
      await _channel.invokeMethod<void>('updateMediaPositionState', {
        'durationSeconds': safeDuration,
        'positionSeconds': safePosition,
        'playbackRate': safeRate,
      });
    } on MissingPluginException {
      // Ignore if native handler is unavailable.
    } on PlatformException {
      // Ignore native timeline update failures.
    }
  }

  @override
  Future<void> syncThemeColor(String hex) async {}

  @override
  Future<void> setScreenBrightness(double brightness) async {
    if (!_isAndroid || brightness.isNaN) return;
    _ensureHandlerRegistered();
    try {
      await _channel.invokeMethod<void>('setScreenBrightness', {
        'brightness': brightness < 0 ? -1.0 : brightness.clamp(0.0, 1.0),
      });
    } on MissingPluginException {
      // Ignore if native handler is unavailable.
    } on PlatformException {
      // Ignore native brightness update failures.
    }
  }

  @override
  Future<void> setKeepScreenOn(bool enabled) async {
    if (!_isAndroid && !_isWindows) return;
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

  @override
  Future<bool> setMinimizeToTray(bool enabled) async {
    if (!_isWindows) return false;
    _ensureHandlerRegistered();
    try {
      final applied = await _channel.invokeMethod<bool>('setMinimizeToTray', {
        'enabled': enabled,
      });
      return applied ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> syncWatchNextProgram({
    required String internalProviderId,
    required String title,
    required String intentUri,
    String? description,
    String? posterArtUri,
    int lastPlaybackPositionMillis = 0,
    int durationMillis = 0,
    String watchNextType = 'continue',
    String contentType = 'movie',
    String? episodeTitle,
    int? seasonNumber,
    int? episodeNumber,
    String posterAspectRatio = '16:9',
  }) async {
    if (!_isAndroid) return false;
    final cleanProviderId = internalProviderId.trim();
    final cleanTitle = title.trim();
    final cleanIntentUri = intentUri.trim();
    if (cleanProviderId.isEmpty ||
        cleanTitle.isEmpty ||
        cleanIntentUri.isEmpty) {
      return false;
    }
    _ensureHandlerRegistered();
    final cleanPosterAspectRatio = posterAspectRatio.trim();
    final args = <String, Object?>{
      'internalProviderId': cleanProviderId,
      'title': cleanTitle,
      'intentUri': cleanIntentUri,
      'lastPlaybackPositionMillis':
          lastPlaybackPositionMillis < 0 ? 0 : lastPlaybackPositionMillis,
      'durationMillis': durationMillis < 0 ? 0 : durationMillis,
      'watchNextType': watchNextType,
      'contentType': contentType,
      'posterAspectRatio':
          cleanPosterAspectRatio.isEmpty ? '16:9' : cleanPosterAspectRatio,
      'description': ?description,
      'posterArtUri': ?posterArtUri,
      'episodeTitle': ?episodeTitle,
      'seasonNumber': ?seasonNumber,
      'episodeNumber': ?episodeNumber,
    };
    try {
      final synced = await _channel.invokeMethod<bool>(
        'syncWatchNextProgram',
        args,
      );
      return synced ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> removeWatchNextProgram(String internalProviderId) async {
    if (!_isAndroid) return false;
    final cleanProviderId = internalProviderId.trim();
    if (cleanProviderId.isEmpty) return false;
    _ensureHandlerRegistered();
    try {
      final removed = await _channel.invokeMethod<bool>(
        'removeWatchNextProgram',
        {'internalProviderId': cleanProviderId},
      );
      return removed ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> shareText({
    required String text,
    String? subject,
  }) async {
    if (!_isAndroid) return false;
    final cleanText = text.trim();
    if (cleanText.isEmpty) return false;
    _ensureHandlerRegistered();
    final cleanSubject = subject?.trim();
    final args = <String, Object?>{
      'text': cleanText,
      if (cleanSubject != null && cleanSubject.isNotEmpty)
        'subject': cleanSubject,
    };
    try {
      final shared = await _channel.invokeMethod<bool>('shareText', args);
      return shared ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> saveJsonDocument({
    required String fileName,
    required String content,
  }) async {
    if (!_isAndroid) return false;
    _ensureHandlerRegistered();
    try {
      final saved = await _channel.invokeMethod<bool>('saveJsonDocument', {
        'fileName': fileName.trim(),
        'content': content,
      });
      return saved ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> attachChildProcessToJob(int pid) async {
    if (!_isWindows || pid <= 0) return false;
    _ensureHandlerRegistered();
    try {
      final attached = await _channel.invokeMethod<bool>(
        'attachChildProcessToJob',
        {'pid': pid},
      );
      return attached ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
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
