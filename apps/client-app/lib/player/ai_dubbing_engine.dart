import 'package:flutter/foundation.dart';

import 'ai_dubbing_engine_io.dart'
    if (dart.library.js_interop) 'ai_dubbing_engine_web.dart' as impl;

abstract class AiDubbingEngine {
  Future<void> prime();

  Future<void> playUrl(
    String url, {
    required double rate,
    required bool preservePitch,
    required double volume,
    VoidCallback? onCompleted,
    VoidCallback? onAutoplayBlocked,
    VoidCallback? onError,
    VoidCallback? onPlaybackStarted,
    bool Function()? shouldStartPlayback,
  });

  void prefetchUrl(String url);

  void cancelPrefetches();

  Future<void> setVolume(double volume);

  Future<void> setRate(double rate, {required bool preservePitch});

  Future<void> pause();

  Future<void> resume();

  Future<void> stop();

  Future<void> releaseIdleResources();

  Future<void> dispose();
}

AiDubbingEngine createAiDubbingEngine() => impl.createPlatformAiDubbingEngine();
