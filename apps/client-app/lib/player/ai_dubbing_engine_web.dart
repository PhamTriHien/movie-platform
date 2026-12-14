import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

import 'ai_dubbing_engine.dart';

extension _HtmlMediaPitchExt on web.HTMLMediaElement {
  @JS('preservesPitch')
  external set preservesPitchFlag(bool value);
}

class _CachedWebAudio {
  const _CachedWebAudio(this.blobUrl, this.appliedRate);

  final String blobUrl;
  final double appliedRate;
}

class WebAiDubbingEngine implements AiDubbingEngine {
  static const int _maxCachedBlobs = 24;

  web.HTMLAudioElement? _audio;
  final Map<String, _CachedWebAudio> _blobUrlCache = <String, _CachedWebAudio>{};
  final Map<String, Future<_CachedWebAudio?>> _inFlightPrefetch =
      <String, Future<_CachedWebAudio?>>{};
  VoidCallback? _onCompleted;
  VoidCallback? _onAutoplayBlocked;
  VoidCallback? _cleanupListeners;
  double _targetRate = 1.0;
  double _activeAppliedRate = 1.0;
  bool _targetPreservePitch = true;
  int _playToken = 0;
  int _activeAudioToken = 0;
  bool _disposed = false;

  double _effectiveClientRate() =>
      (_targetRate / _activeAppliedRate).clamp(0.5, 2.5).toDouble();

  void _completeActiveAudio() {
    if (_disposed || _activeAudioToken == 0 || _activeAudioToken != _playToken) {
      return;
    }
    _activeAudioToken = 0;
    final cb = _onCompleted;
    _onCompleted = null;
    _onAutoplayBlocked = null;
    cb?.call();
  }

  web.HTMLAudioElement _ensureAudio() {
    var el = _audio;
    if (el != null) {
      return el;
    }
    el = web.document.createElement('audio') as web.HTMLAudioElement
      ..crossOrigin = 'anonymous'
      ..preload = 'auto';

    void handleLoadedMetadata(web.Event _) {
      final element = _audio;
      if (_disposed ||
          element == null ||
          _activeAudioToken == 0 ||
          _activeAudioToken != _playToken) {
        return;
      }
      final effective = _effectiveClientRate();
      element.defaultPlaybackRate = effective;
      element.playbackRate = effective;
      element.preservesPitchFlag = _targetPreservePitch;
    }

    void handleEnded(web.Event _) {
      if ((_audio?.src ?? '').isEmpty) return;
      _completeActiveAudio();
    }

    void handleError(web.Event _) {
      if ((_audio?.src ?? '').isEmpty) return;
      _completeActiveAudio();
    }

    final metaJs = handleLoadedMetadata.toJS;
    final endedJs = handleEnded.toJS;
    final errorJs = handleError.toJS;
    el.addEventListener('loadedmetadata', metaJs);
    el.addEventListener('ended', endedJs);
    el.addEventListener('error', errorJs);
    _cleanupListeners = () {
      el?.removeEventListener('loadedmetadata', metaJs);
      el?.removeEventListener('ended', endedJs);
      el?.removeEventListener('error', errorJs);
    };
    _audio = el;
    return el;
  }

  Future<_CachedWebAudio?> _fetchAudioEntry(String url) {
    final existing = _blobUrlCache[url];
    if (existing != null) {
      return Future<_CachedWebAudio?>.value(existing);
    }
    final inFlight = _inFlightPrefetch[url];
    if (inFlight != null) {
      return inFlight;
    }
    final task = () async {
      try {
        final response = await web.window.fetch(url.toJS).toDart;
        if (!response.ok) return null;
        final rawRate = response.headers.get('x-tts-applied-rate');
        final parsedRate = rawRate != null ? double.tryParse(rawRate.trim()) : null;
        final appliedRate = (parsedRate != null && parsedRate.isFinite)
            ? parsedRate.clamp(0.5, 2.5).toDouble()
            : 1.0;
        final blob = await response.blob().toDart;
        if (_disposed) return null;
        final objectUrl = web.URL.createObjectURL(blob);
        if (_blobUrlCache.length >= _maxCachedBlobs) {
          final oldestKey = _blobUrlCache.keys.first;
          final oldestEntry = _blobUrlCache.remove(oldestKey);
          if (oldestEntry != null) {
            try {
              web.URL.revokeObjectURL(oldestEntry.blobUrl);
            } catch (_) {}
          }
        }
        final entry = _CachedWebAudio(objectUrl, appliedRate);
        _blobUrlCache[url] = entry;
        return entry;
      } catch (_) {
        return null;
      } finally {
        _inFlightPrefetch.remove(url);
      }
    }();
    _inFlightPrefetch[url] = task;
    return task;
  }

  @override
  Future<void> prime() async {
    if (_disposed) return;
    try {
      final el = _ensureAudio();
      if (el.src.isNotEmpty) return;
      _activeAudioToken = 0;
      _onCompleted = null;
      _onAutoplayBlocked = null;
      el.muted = true;
      el.src =
          'data:audio/wav;base64,UklGRiQAAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQAAAAA=';
      await el.play().toDart.catchError((_) => null);
      el.pause();
      el.muted = false;
      el.removeAttribute('src');
    } catch (_) {}
  }

  @override
  Future<void> playUrl(
    String url, {
    required double rate,
    required bool preservePitch,
    required double volume,
    VoidCallback? onCompleted,
    VoidCallback? onAutoplayBlocked,
  }) async {
    if (_disposed || url.trim().isEmpty) return;
    final token = ++_playToken;
    _activeAudioToken = 0;
    _targetRate = rate.clamp(0.5, 2.5);
    _targetPreservePitch = preservePitch;

    final fetched = await _fetchAudioEntry(url);
    if (_disposed || token != _playToken) return;

    final resolvedSrc = fetched?.blobUrl ?? url;
    _activeAppliedRate = fetched?.appliedRate ?? 1.0;
    final effective = _effectiveClientRate();

    _activeAudioToken = token;
    _onCompleted = onCompleted;
    _onAutoplayBlocked = onAutoplayBlocked;

    final el = _ensureAudio();
    try {
      el.pause();
      el.muted = false;
      el.volume = volume.clamp(0.0, 1.0);
      el.defaultPlaybackRate = effective;
      el.src = resolvedSrc;
      el.currentTime = 0;
      el.playbackRate = effective;
      el.preservesPitchFlag = preservePitch;
      await el.play().toDart;
      if (!_disposed && token == _playToken) {
        el.playbackRate = _effectiveClientRate();
        el.preservesPitchFlag = preservePitch;
      }
    } catch (err) {
      if (_disposed || token != _playToken) return;
      final msg = err.toString().toLowerCase();
      if (msg.contains('notallowed') || msg.contains('gesture')) {
        _activeAudioToken = 0;
        final blockedCb = _onAutoplayBlocked;
        _onCompleted = null;
        _onAutoplayBlocked = null;
        blockedCb?.call();
      } else {
        _completeActiveAudio();
      }
    }
  }

  @override
  void prefetchUrl(String url) {
    if (_disposed || url.trim().isEmpty) return;
    if (_blobUrlCache.containsKey(url) || _inFlightPrefetch.containsKey(url)) {
      return;
    }
    unawaited(_fetchAudioEntry(url));
  }

  @override
  Future<void> setVolume(double volume) async {
    final el = _audio;
    if (el != null) {
      el.volume = volume.clamp(0.0, 1.0);
    }
  }

  @override
  Future<void> setRate(double rate, {required bool preservePitch}) async {
    _targetRate = rate.clamp(0.5, 2.5);
    _targetPreservePitch = preservePitch;
    final effective = _effectiveClientRate();
    final el = _audio;
    if (el != null) {
      el.defaultPlaybackRate = effective;
      el.playbackRate = effective;
      el.preservesPitchFlag = preservePitch;
    }
  }

  @override
  Future<void> pause() async {
    _audio?.pause();
  }

  @override
  Future<void> resume() async {
    final el = _audio;
    if (el == null || _disposed) return;
    if (el.src.isNotEmpty && el.paused && !el.ended) {
      final effective = _effectiveClientRate();
      el.defaultPlaybackRate = effective;
      el.playbackRate = effective;
      el.preservesPitchFlag = _targetPreservePitch;
      unawaited(el.play().toDart.catchError((_) => null));
    }
  }

  @override
  Future<void> stop() async {
    _playToken += 1;
    _activeAudioToken = 0;
    _onCompleted = null;
    _onAutoplayBlocked = null;
    final el = _audio;
    if (el != null) {
      el.pause();
      el.removeAttribute('src');
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _onCompleted = null;
    _onAutoplayBlocked = null;
    await stop();
    _cleanupListeners?.call();
    _cleanupListeners = null;
    _audio = null;
    for (final entry in _blobUrlCache.values) {
      try {
        web.URL.revokeObjectURL(entry.blobUrl);
      } catch (_) {}
    }
    _blobUrlCache.clear();
    _inFlightPrefetch.clear();
  }
}

AiDubbingEngine createPlatformAiDubbingEngine() => WebAiDubbingEngine();
