import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

import '../../domain/ports/window_control_port.dart';

class PlatformWindowService implements WindowControlPort {
  PlatformWindowService({this._registerCallbackHandler = true}) {
    if (_registerCallbackHandler) {
      _registerBrowserListeners();
    }
  }

  final bool _registerCallbackHandler;
  final ValueNotifier<bool> _isInPictureInPicture = ValueNotifier<bool>(false);
  final StreamController<String> _mediaCommandsController =
      StreamController<String>.broadcast();
  web.WakeLockSentinel? _wakeLockSentinel;
  bool _keepScreenOn = false;
  bool _wakeLockRequestInFlight = false;
  bool _mediaSessionBound = false;
  bool _disposed = false;

  web.EventListener? _enterPipListener;
  web.EventListener? _leavePipListener;
  web.EventListener? _visibilityListener;

  void _registerBrowserListeners() {
    try {
      _enterPipListener = ((web.Event _) {
        if (!_disposed && !_isInPictureInPicture.value) {
          _isInPictureInPicture.value = true;
        }
      }).toJS;
      _leavePipListener = ((web.Event _) {
        if (!_disposed && _isInPictureInPicture.value) {
          _isInPictureInPicture.value = false;
        }
      }).toJS;
      _visibilityListener = ((web.Event _) {
        if (_disposed || !_keepScreenOn) return;
        if (web.document.visibilityState == 'visible') {
          unawaited(_acquireWakeLock());
        }
      }).toJS;

      web.document.addEventListener(
        'enterpictureinpicture',
        _enterPipListener,
        true.toJS,
      );
      web.document.addEventListener(
        'leavepictureinpicture',
        _leavePipListener,
        true.toJS,
      );
      web.document.addEventListener('visibilitychange', _visibilityListener);
    } catch (_) {
      // Ignore listener failures in restricted browser environments.
    }
  }

  void _emitMediaCommand(String command) {
    if (_disposed || _mediaCommandsController.isClosed) return;
    _mediaCommandsController.add(command);
  }

  void _ensureMediaSessionHandlers() {
    if (!_registerCallbackHandler || _mediaSessionBound || _disposed) return;
    try {
      final navObj = web.window.navigator as JSObject;
      if (!navObj.hasProperty('mediaSession'.toJS).toDart) return;
      final session = web.window.navigator.mediaSession;
      final actions = <String, String>{
        'play': 'play',
        'pause': 'pause',
        'stop': 'stop',
        'seekbackward': 'seekBackward',
        'seekforward': 'seekForward',
      };
      for (final entry in actions.entries) {
        try {
          session.setActionHandler(
            entry.key,
            ((JSAny? _) => _emitMediaCommand(entry.value)).toJS,
          );
        } catch (_) {}
      }
      try {
        session.setActionHandler(
          'seekto',
          ((JSAny? details) {
            if (details == null || details.isUndefinedOrNull) return;
            try {
              if (!details.isA<JSObject>()) return;
              final detailsObj = details as JSObject;
              final rawSeekTime =
                  detailsObj.getProperty<JSAny?>('seekTime'.toJS);
              if (rawSeekTime == null || rawSeekTime.isUndefinedOrNull) return;
              if (!rawSeekTime.isA<JSNumber>()) return;
              final seekTime = (rawSeekTime as JSNumber).toDartDouble;
              if (!seekTime.isFinite || seekTime < 0) return;
              _emitMediaCommand('seek:${seekTime.toStringAsFixed(3)}');
            } catch (_) {}
          }).toJS,
        );
      } catch (_) {}
      _mediaSessionBound = true;
    } catch (_) {}
  }

  @override
  ValueListenable<bool> get isInPictureInPicture => _isInPictureInPicture;

  @override
  Stream<String> get mediaCommands => _mediaCommandsController.stream;

  @override
  Future<void> setAlwaysOnTop(bool enabled) async {}

  @override
  Future<void> setFullscreen(bool enabled) async {
    try {
      final doc = web.document;
      if (enabled) {
        if (doc.fullscreenElement == null) {
          final promise = doc.documentElement?.requestFullscreen();
          if (promise != null) {
            await promise.toDart.catchError((_) => null);
          }
        }
      } else {
        if (doc.fullscreenElement != null) {
          await doc.exitFullscreen().toDart.catchError((_) => null);
        }
      }
    } catch (_) {
      // Ignore fullscreen rejection if user gesture policy blocks it.
    }
  }

  @override
  Future<bool> enterPictureInPicture({
    double? aspectWidth,
    double? aspectHeight,
    Rect? sourceRect,
    String? title,
    String? subtitle,
  }) async {
    try {
      final video = web.document.querySelector('video');
      if (video == null) return false;
      final videoObj = video as JSObject;
      if (!videoObj.hasProperty('requestPictureInPicture'.toJS).toDart) {
        return false;
      }
      final promise =
          videoObj.callMethod<JSPromise>('requestPictureInPicture'.toJS);
      await promise.toDart;
      if (!_disposed) {
        _isInPictureInPicture.value = true;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> exitPictureInPicture() async {
    try {
      final docObj = web.document as JSObject;
      final pipElement = docObj.getProperty<JSAny?>('pictureInPictureElement'.toJS);
      if (pipElement == null || pipElement.isUndefinedOrNull) {
        if (!_disposed) {
          _isInPictureInPicture.value = false;
        }
        return false;
      }
      if (!docObj.hasProperty('exitPictureInPicture'.toJS).toDart) {
        return false;
      }
      final promise = docObj.callMethod<JSPromise>('exitPictureInPicture'.toJS);
      await promise.toDart;
      if (!_disposed) {
        _isInPictureInPicture.value = false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> startWindowDrag() async => false;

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
    try {
      final navObj = web.window.navigator as JSObject;
      if (!navObj.hasProperty('mediaSession'.toJS).toDart) return false;
      web.window.navigator.mediaSession.playbackState =
          isPlaying ? 'playing' : 'paused';
      return true;
    } catch (_) {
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
    try {
      final navObj = web.window.navigator as JSObject;
      if (!navObj.hasProperty('mediaSession'.toJS).toDart) return false;
      final session = web.window.navigator.mediaSession;
      final cleanTitle = title.trim();
      if (cleanTitle.isEmpty) {
        session.metadata = null;
        session.playbackState = 'none';
        try {
          session.setActionHandler('nexttrack', null);
        } catch (_) {}
        try {
          session.setActionHandler('previoustrack', null);
        } catch (_) {}
        return true;
      }
      _ensureMediaSessionHandlers();
      final trimmedArtwork = artworkUrl?.trim();
      final artwork = (trimmedArtwork != null && trimmedArtwork.isNotEmpty)
          ? <web.MediaImage>[web.MediaImage(src: trimmedArtwork)].toJS
          : <web.MediaImage>[].toJS;
      final resolvedArtist = (artist?.trim().isNotEmpty == true)
          ? artist!.trim()
          : (subtitle?.trim() ?? '');
      final resolvedAlbum = album?.trim() ?? '';
      session.metadata = web.MediaMetadata(
        web.MediaMetadataInit(
          title: cleanTitle,
          artist: resolvedArtist,
          album: resolvedAlbum,
          artwork: artwork,
        ),
      );
      session.playbackState = isPlaying ? 'playing' : 'paused';
      try {
        session.setActionHandler(
          'nexttrack',
          canGoNext ? ((JSAny? _) => _emitMediaCommand('next')).toJS : null,
        );
      } catch (_) {}
      try {
        session.setActionHandler(
          'previoustrack',
          canGoPrevious
              ? ((JSAny? _) => _emitMediaCommand('previous')).toJS
              : null,
        );
      } catch (_) {}
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> updateMediaPositionState({
    required double durationSeconds,
    required double positionSeconds,
    double playbackRate = 1.0,
  }) async {
    if (_disposed) return;
    if (!durationSeconds.isFinite || durationSeconds <= 0) return;
    try {
      final navObj = web.window.navigator as JSObject;
      if (!navObj.hasProperty('mediaSession'.toJS).toDart) return;
      final session = web.window.navigator.mediaSession;
      final sessionObj = session as JSObject;
      if (!sessionObj.hasProperty('setPositionState'.toJS).toDart) return;
      final safeRate =
          (playbackRate.isFinite && playbackRate > 0) ? playbackRate : 1.0;
      final safePos = positionSeconds.isFinite
          ? positionSeconds.clamp(0.0, durationSeconds).toDouble()
          : 0.0;
      session.setPositionState(
        web.MediaPositionState(
          duration: durationSeconds,
          playbackRate: safeRate,
          position: safePos,
        ),
      );
    } catch (_) {}
  }

  @override
  Future<void> syncThemeColor(String hex) async {
    if (_disposed) return;
    final trimmed = hex.trim();
    if (trimmed.isEmpty) return;
    try {
      final win = web.window as JSObject;
      if (!win.has('__movieSetThemeColor')) return;
      win.callMethod<JSAny?>('__movieSetThemeColor'.toJS, trimmed.toJS);
    } catch (_) {}
  }

  @override
  Future<void> setScreenBrightness(double brightness) async {}

  Future<void> _acquireWakeLock() async {
    if (_disposed || !_keepScreenOn || _wakeLockRequestInFlight) return;
    final current = _wakeLockSentinel;
    if (current != null && !current.released) return;
    _wakeLockRequestInFlight = true;
    try {
      final navObj = web.window.navigator as JSObject;
      if (!navObj.hasProperty('wakeLock'.toJS).toDart) return;
      final sentinel =
          await web.window.navigator.wakeLock.request('screen').toDart;
      if (_disposed || !_keepScreenOn) {
        try {
          await sentinel.release().toDart;
        } catch (_) {}
        return;
      }
      _wakeLockSentinel = sentinel;
      sentinel.onrelease = ((web.Event _) {
        if (identical(_wakeLockSentinel, sentinel)) {
          _wakeLockSentinel = null;
        }
      }).toJS;
    } catch (_) {
      // Ignore if Screen Wake Lock API is unsupported or denied by browser policy.
    } finally {
      _wakeLockRequestInFlight = false;
    }
  }

  Future<void> _releaseWakeLock() async {
    final sentinel = _wakeLockSentinel;
    _wakeLockSentinel = null;
    if (sentinel == null) return;
    try {
      if (!sentinel.released) {
        await sentinel.release().toDart;
      }
    } catch (_) {}
  }

  @override
  Future<void> setKeepScreenOn(bool enabled) async {
    if (_disposed) return;
    _keepScreenOn = enabled;
    if (enabled) {
      await _acquireWakeLock();
    } else {
      await _releaseWakeLock();
    }
  }

  @override
  Future<bool> setMinimizeToTray(bool enabled) async => false;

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
  }) async =>
      false;

  @override
  Future<bool> removeWatchNextProgram(String internalProviderId) async => false;

  @override
  Future<bool> shareText({
    required String text,
    String? subject,
  }) async {
    final cleanText = text.trim();
    if (cleanText.isEmpty) return false;
    try {
      final navObj = web.window.navigator as JSObject;
      if (!navObj.hasProperty('share'.toJS).toDart) return false;
      final shareProp = navObj.getProperty<JSAny?>('share'.toJS);
      if (shareProp == null || !shareProp.isA<JSFunction>()) return false;
      final cleanSubject = subject?.trim();
      final data = (cleanSubject != null && cleanSubject.isNotEmpty)
          ? web.ShareData(text: cleanText, title: cleanSubject)
          : web.ShareData(text: cleanText);
      if (navObj.hasProperty('canShare'.toJS).toDart) {
        final canShareProp = navObj.getProperty<JSAny?>('canShare'.toJS);
        if (canShareProp != null && canShareProp.isA<JSFunction>()) {
          try {
            if (!web.window.navigator.canShare(data)) {
              return false;
            }
          } catch (_) {}
        }
      }
      await web.window.navigator.share(data).toDart;
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> saveJsonDocument({
    required String fileName,
    required String content,
  }) async =>
      false;

  @override
  Future<bool> attachChildProcessToJob(int pid) async => false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _keepScreenOn = false;
    unawaited(_releaseWakeLock());
    try {
      if (_enterPipListener != null) {
        web.document.removeEventListener(
          'enterpictureinpicture',
          _enterPipListener,
          true.toJS,
        );
      }
      if (_leavePipListener != null) {
        web.document.removeEventListener(
          'leavepictureinpicture',
          _leavePipListener,
          true.toJS,
        );
      }
      if (_visibilityListener != null) {
        web.document.removeEventListener(
          'visibilitychange',
          _visibilityListener,
        );
      }
    } catch (_) {}
    _isInPictureInPicture.dispose();
    unawaited(_mediaCommandsController.close());
  }
}
