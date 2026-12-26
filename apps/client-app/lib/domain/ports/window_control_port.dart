import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart';

abstract class WindowControlPort {
  ValueListenable<bool> get isInPictureInPicture;
  Stream<String> get mediaCommands;
  Future<void> setAlwaysOnTop(bool enabled);
  Future<void> setFullscreen(bool enabled);
  Future<bool> enterPictureInPicture({
    double? aspectWidth,
    double? aspectHeight,
    Rect? sourceRect,
    String? title,
    String? subtitle,
  });
  Future<bool> exitPictureInPicture();
  Future<bool> startWindowDrag();
  Future<bool> setPipPlaybackState({
    required bool isPlaying,
    bool autoEnterEnabled = false,
    double? aspectWidth,
    double? aspectHeight,
    Rect? sourceRect,
    String? title,
    String? subtitle,
  });
  Future<bool> updateMediaMetadata({
    required String title,
    String? subtitle,
    String? artist,
    String? album,
    String? artworkUrl,
    required bool isPlaying,
    bool canGoNext = false,
    bool canGoPrevious = false,
  });
  Future<void> updateMediaPositionState({
    required double durationSeconds,
    required double positionSeconds,
    double playbackRate = 1.0,
  });
  Future<void> syncThemeColor(String hex);
  Future<void> setScreenBrightness(double brightness);
  Future<void> setKeepScreenOn(bool enabled);
  Future<bool> setMinimizeToTray(bool enabled);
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
  });
  Future<bool> removeWatchNextProgram(String internalProviderId);
  Future<bool> shareText({
    required String text,
    String? subject,
  });
  Future<bool> saveJsonDocument({
    required String fileName,
    required String content,
  });
  Future<bool> attachChildProcessToJob(int pid);
}
