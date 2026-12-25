import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import '../../domain/ports/window_control_port.dart';

class PlatformWindowService implements WindowControlPort {
  @override
  Future<void> setAlwaysOnTop(bool enabled) async {}

  @override
  Future<void> setFullscreen(bool enabled) async {
    try {
      final doc = web.document;
      if (enabled) {
        if (doc.fullscreenElement == null) {
          doc.documentElement?.requestFullscreen();
        }
      } else {
        if (doc.fullscreenElement != null) {
          doc.exitFullscreen();
        }
      }
    } catch (_) {
      // Ignore fullscreen rejection if user gesture policy blocks it.
    }
  }

  @override
  Future<bool> enterPictureInPicture() async {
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
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> setScreenBrightness(double brightness) async {}

  @override
  Future<void> setKeepScreenOn(bool enabled) async {}
}
