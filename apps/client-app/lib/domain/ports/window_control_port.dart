import 'package:flutter/foundation.dart';

abstract class WindowControlPort {
  ValueListenable<bool> get isInPictureInPicture;
  Stream<String> get mediaCommands;
  Future<void> setAlwaysOnTop(bool enabled);
  Future<void> setFullscreen(bool enabled);
  Future<bool> enterPictureInPicture();
  Future<bool> exitPictureInPicture();
  Future<bool> startWindowDrag();
  Future<bool> setPipPlaybackState({
    required bool isPlaying,
    bool autoEnterEnabled = false,
  });
  Future<bool> updateMediaMetadata({
    required String title,
    String? subtitle,
    String? artworkUrl,
    required bool isPlaying,
    bool canGoNext = false,
    bool canGoPrevious = false,
  });
  Future<void> setScreenBrightness(double brightness);
  Future<void> setKeepScreenOn(bool enabled);
}
