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
  static const int _maxCachedBlobs = 32;
  static const int _maxConcurrentPrefetches = 2;
  static const List<Duration> _retryDelays = <Duration>[
    Duration(milliseconds: 250),
    Duration(milliseconds: 600),
  ];

  web.HTMLAudioElement? _audio;
  final Map<String, _CachedWebAudio> _blobUrlCache = <String, _CachedWebAudio>{};
  final Map<String, Future<_CachedWebAudio?>> _inFlightPrefetch =
      <String, Future<_CachedWebAudio?>>{};
  final List<String> _prefetchQueue = <String>[];
  final Set<String> _queuedPrefetchUrls = <String>{};
  final Set<String> _activePrefetchUrls = <String>{};
  final Set<String> _promotedPrefetchUrls = <String>{};
  final Map<String, web.AbortController> _activePrefetchControllers =
      <String, web.AbortController>{};
  final List<String> _deferredRevokeUrls = <String>[];
  int _prefetchCancelEpoch = 0;
  VoidCallback? _onCompleted;
  VoidCallback? _onAutoplayBlocked;
  VoidCallback? _onError;
  VoidCallback? _cleanupListeners;
  double _targetRate = 1.0;
  double _activeAppliedRate = 1.0;
  bool _targetPreservePitch = true;
  int _playToken = 0;
  int _activeAudioToken = 0;
  bool _isPaused = false;
  bool _disposed = false;

  double _effectiveClientRate() =>
      (_targetRate / _activeAppliedRate).clamp(0.5, 2.5).toDouble();

  void _flushDeferredRevokes({String? keepUrl}) {
    if (_deferredRevokeUrls.isEmpty) return;
    final remaining = <String>[];
    for (final url in _deferredRevokeUrls) {
      if (keepUrl != null && url == keepUrl) {
        remaining.add(url);
        continue;
      }
      try {
        web.URL.revokeObjectURL(url);
      } catch (_) {}
    }
    _deferredRevokeUrls
      ..clear()
      ..addAll(remaining);
  }

  void _completeActiveAudio({bool isError = false}) {
    _flushDeferredRevokes();
    if (_disposed || _activeAudioToken == 0 || _activeAudioToken != _playToken) {
      return;
    }
    _activeAudioToken = 0;
    final errCb = isError ? _onError : null;
    final cb = _onCompleted;
    _onCompleted = null;
    _onAutoplayBlocked = null;
    _onError = null;
    errCb?.call();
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
      _completeActiveAudio(isError: true);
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

  String _withPrefetchPriority(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) return url;
    if (uri.queryParameters.containsKey('priority')) return url;
    return uri.replace(
      queryParameters: <String, String>{
        ...uri.queryParameters,
        'priority': 'prefetch',
      },
    ).toString();
  }

  _CachedWebAudio? _touchCacheEntry(String url) {
    final existing = _blobUrlCache.remove(url);
    if (existing != null) {
      _blobUrlCache[url] = existing;
    }
    return existing;
  }

  void _promoteInFlightFetch(String url, {bool markPromoted = false}) {
    if (_queuedPrefetchUrls.remove(url)) {
      _prefetchQueue.remove(url);
    }
    _activePrefetchUrls.remove(url);
    _activePrefetchControllers.remove(url);
    if (markPromoted) {
      _promotedPrefetchUrls.add(url);
    }
  }

  void _pumpPrefetchQueue() {
    while (!_disposed &&
        _activePrefetchUrls.length < _maxConcurrentPrefetches &&
        _prefetchQueue.isNotEmpty) {
      final nextUrl = _prefetchQueue.removeAt(0);
      _queuedPrefetchUrls.remove(nextUrl);
      if (_blobUrlCache.containsKey(nextUrl) ||
          _inFlightPrefetch.containsKey(nextUrl)) {
        continue;
      }
      unawaited(_fetchAudioEntry(nextUrl, isPrefetch: true));
    }
  }

  Future<_CachedWebAudio?> _fetchAudioEntry(
    String url, {
    required bool isPrefetch,
  }) {
    final existing = _touchCacheEntry(url);
    if (existing != null) {
      return Future<_CachedWebAudio?>.value(existing);
    }
    final inFlight = _inFlightPrefetch[url];
    if (inFlight != null) {
      if (!isPrefetch) {
        _promoteInFlightFetch(url, markPromoted: true);
      }
      return inFlight;
    }
    if (!isPrefetch) {
      _promoteInFlightFetch(url);
    }
    final fetchUrl = isPrefetch ? _withPrefetchPriority(url) : url;
    final myCancelEpoch = _prefetchCancelEpoch;
    if (isPrefetch) {
      _activePrefetchUrls.add(url);
    }
    bool isCancelledPrefetch() =>
        isPrefetch &&
        !_promotedPrefetchUrls.contains(url) &&
        myCancelEpoch != _prefetchCancelEpoch;

    late final Future<_CachedWebAudio?> task;
    task = () async {
      try {
        for (var attempt = 0; attempt <= _retryDelays.length; attempt += 1) {
          if (_disposed || isCancelledPrefetch()) return null;

          final attemptController = web.AbortController();
          var timedOut = false;
          if (isPrefetch && !_promotedPrefetchUrls.contains(url)) {
            _activePrefetchControllers[url] = attemptController;
          }
          final timeoutTimer = Timer(const Duration(seconds: 15), () {
            timedOut = true;
            try {
              attemptController.abort();
            } catch (_) {}
          });

          var shouldRetry = false;
          try {
            final response = await web.window
                .fetch(
                  fetchUrl.toJS,
                  web.RequestInit(signal: attemptController.signal),
                )
                .toDart;
            if (_disposed || isCancelledPrefetch()) {
              return null;
            }
            if (!response.ok) {
              final status = response.status;
              if ((status == 429 || status == 408 || status >= 500) &&
                  attempt < _retryDelays.length) {
                shouldRetry = true;
              } else {
                return null;
              }
            } else {
              final rawRate = response.headers.get('x-tts-applied-rate');
              final parsedRate =
                  rawRate != null ? double.tryParse(rawRate.trim()) : null;
              final appliedRate = (parsedRate != null && parsedRate.isFinite)
                  ? parsedRate.clamp(0.5, 2.5).toDouble()
                  : 1.0;
              final blob = await response.blob().toDart;
              if (_disposed || isCancelledPrefetch()) {
                return null;
              }
              final objectUrl = web.URL.createObjectURL(blob);
              _blobUrlCache.remove(url);
              if (_blobUrlCache.length >= _maxCachedBlobs) {
                final oldestKey = _blobUrlCache.keys.first;
                final oldestEntry = _blobUrlCache.remove(oldestKey);
                if (oldestEntry != null) {
                  if (_audio?.src != oldestEntry.blobUrl) {
                    try {
                      web.URL.revokeObjectURL(oldestEntry.blobUrl);
                    } catch (_) {}
                  } else {
                    _deferredRevokeUrls.add(oldestEntry.blobUrl);
                  }
                }
              }
              final entry = _CachedWebAudio(objectUrl, appliedRate);
              _blobUrlCache[url] = entry;
              return entry;
            }
          } catch (_) {
            if (_disposed || isCancelledPrefetch()) {
              return null;
            }
            if (attempt < _retryDelays.length &&
                (timedOut || !attemptController.signal.aborted)) {
              shouldRetry = true;
            } else {
              return null;
            }
          } finally {
            timeoutTimer.cancel();
            if (identical(_activePrefetchControllers[url], attemptController)) {
              _activePrefetchControllers.remove(url);
            }
          }

          if (shouldRetry) {
            if (_disposed || isCancelledPrefetch()) return null;
            await Future<void>.delayed(_retryDelays[attempt]);
            if (_disposed || isCancelledPrefetch()) return null;
          }
        }
        return null;
      } catch (_) {
        return null;
      } finally {
        if (isPrefetch && myCancelEpoch == _prefetchCancelEpoch) {
          _activePrefetchUrls.remove(url);
        }
        if (identical(_inFlightPrefetch[url], task)) {
          _inFlightPrefetch.remove(url);
          _promotedPrefetchUrls.remove(url);
        }
        if (isPrefetch) {
          _pumpPrefetchQueue();
        }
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
      final primeToken = _playToken;
      await el.play().toDart.catchError((_) => null);
      if (_disposed || _playToken != primeToken || _activeAudioToken != 0) {
        return;
      }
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
    VoidCallback? onError,
    VoidCallback? onPlaybackStarted,
    bool Function()? shouldStartPlayback,
  }) async {
    if (_disposed || url.trim().isEmpty) {
      if (!_disposed) {
        onCompleted?.call();
      }
      return;
    }
    final token = ++_playToken;
    _activeAudioToken = 0;
    _onCompleted = null;
    _onAutoplayBlocked = null;
    _onError = null;
    _isPaused = false;
    _targetRate = rate.clamp(0.5, 2.5);
    _targetPreservePitch = preservePitch;

    final fetched = await _fetchAudioEntry(url, isPrefetch: false);
    if (_disposed || token != _playToken) return;
    if (fetched == null) {
      onError?.call();
      onCompleted?.call();
      return;
    }
    if (shouldStartPlayback != null && !shouldStartPlayback()) {
      onCompleted?.call();
      return;
    }

    final resolvedSrc = fetched.blobUrl;
    _activeAppliedRate = fetched.appliedRate;
    final effective = _effectiveClientRate();

    _activeAudioToken = token;
    _onCompleted = onCompleted;
    _onAutoplayBlocked = onAutoplayBlocked;
    _onError = onError;

    final el = _ensureAudio();
    try {
      el.pause();
      el.muted = false;
      el.volume = volume.clamp(0.0, 1.0);
      el.defaultPlaybackRate = effective;
      el.src = resolvedSrc;
      _flushDeferredRevokes(keepUrl: resolvedSrc);
      el.currentTime = 0;
      el.playbackRate = effective;
      el.preservesPitchFlag = preservePitch;
      if (_isPaused) {
        _completeActiveAudio();
        return;
      }
      await el.play().toDart;
      if (!_disposed && token == _playToken) {
        if (_isPaused) {
          el.pause();
        } else {
          onPlaybackStarted?.call();
          el.playbackRate = _effectiveClientRate();
          el.preservesPitchFlag = preservePitch;
        }
      }
    } catch (err) {
      if (_disposed || token != _playToken) return;
      final msg = err.toString().toLowerCase();
      if (msg.contains('notallowed') || msg.contains('gesture')) {
        _activeAudioToken = 0;
        final blockedCb = _onAutoplayBlocked;
        _onCompleted = null;
        _onAutoplayBlocked = null;
        _onError = null;
        blockedCb?.call();
      } else {
        _completeActiveAudio(isError: true);
      }
    }
  }

  @override
  void prefetchUrl(String url) {
    if (_disposed || url.trim().isEmpty) return;
    if (_blobUrlCache.containsKey(url)) {
      _touchCacheEntry(url);
      return;
    }
    if (_inFlightPrefetch.containsKey(url) ||
        _queuedPrefetchUrls.contains(url)) {
      return;
    }
    _queuedPrefetchUrls.add(url);
    _prefetchQueue.add(url);
    _pumpPrefetchQueue();
  }

  @override
  void cancelPrefetches() {
    _prefetchCancelEpoch += 1;
    _prefetchQueue.clear();
    _queuedPrefetchUrls.clear();
    final urls = _activePrefetchUrls.toList(growable: false);
    _activePrefetchUrls.clear();
    for (final url in urls) {
      _inFlightPrefetch.remove(url);
    }
    if (_activePrefetchControllers.isEmpty) return;
    final entries = _activePrefetchControllers.entries.toList(growable: false);
    _activePrefetchControllers.clear();
    for (final entry in entries) {
      _inFlightPrefetch.remove(entry.key);
      try {
        entry.value.abort();
      } catch (_) {}
    }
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
    _isPaused = true;
    _audio?.pause();
  }

  @override
  Future<void> resume() async {
    _isPaused = false;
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
    _promotedPrefetchUrls.clear();
    cancelPrefetches();
    _isPaused = false;
    _playToken += 1;
    _activeAudioToken = 0;
    _onCompleted = null;
    _onAutoplayBlocked = null;
    _onError = null;
    final el = _audio;
    if (el != null) {
      el.pause();
      el.removeAttribute('src');
    }
    _flushDeferredRevokes();
  }

  @override
  Future<void> releaseIdleResources() async {
    await stop();
    final entries = _blobUrlCache.values.toList(growable: false);
    _blobUrlCache.clear();
    for (final entry in entries) {
      try {
        web.URL.revokeObjectURL(entry.blobUrl);
      } catch (_) {}
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _onCompleted = null;
    _onAutoplayBlocked = null;
    _onError = null;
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
