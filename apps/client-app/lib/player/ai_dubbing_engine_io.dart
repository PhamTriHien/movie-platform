import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' as mk;

import '../core/platform/platform_info.dart';
import 'ai_dubbing_engine.dart';

class _IoCachedAudio {
  const _IoCachedAudio(this.filePath, this.appliedRate);

  final String filePath;
  final double appliedRate;
}

class IoAiDubbingEngine implements AiDubbingEngine {
  IoAiDubbingEngine({
    @visibleForTesting this._useAndroidNativeChannelOverride,
  });

  static const int _maxCachedFiles = 32;
  static const int _maxConcurrentPrefetches = 3;
  static const List<Duration> _retryDelays = <Duration>[
    Duration(milliseconds: 250),
    Duration(milliseconds: 600),
  ];
  static const MethodChannel _androidDubChannel = MethodChannel(
    'com.movieplatform/android_dub_audio',
  );
  static int _nextInstanceId = 1;
  static int? _activeAndroidChannelOwnerId;

  final int _instanceId = _nextInstanceId++;
  final bool? _useAndroidNativeChannelOverride;

  bool get _useAndroidNativeChannel =>
      _useAndroidNativeChannelOverride ?? PlatformInfo.isAndroid;

  bool get _ownsAndroidChannel => _activeAndroidChannelOwnerId == _instanceId;

  mk.Player? _player;
  StreamSubscription<bool>? _completedSub;
  StreamSubscription<String>? _errorSub;
  bool _androidChannelInitialized = false;
  bool _androidPausedMidCue = false;
  VoidCallback? _onCompleted;
  VoidCallback? _onError;
  VoidCallback? _onPlaybackStarted;
  io.HttpClient? _httpClient;
  io.Directory? _cacheDir;
  Future<io.Directory>? _cacheDirFuture;
  final Map<String, _IoCachedAudio> _fileCache = <String, _IoCachedAudio>{};
  final Map<String, Future<_IoCachedAudio?>> _inFlightPrefetch =
      <String, Future<_IoCachedAudio?>>{};
  final List<String> _prefetchQueue = <String>[];
  final Set<String> _queuedPrefetchUrls = <String>{};
  final Set<String> _activePrefetchUrls = <String>{};
  final Set<String> _promotedPrefetchUrls = <String>{};
  final Map<String, io.HttpClientRequest> _activePrefetchRequests =
      <String, io.HttpClientRequest>{};
  final Set<String> _pendingDeleteFilePaths = <String>{};
  String? _activePlayingFilePath;
  int _prefetchCancelEpoch = 0;
  int _fileSeq = 0;
  double _baseRate = 1.0;
  double _activeAppliedRate = 1.0;
  int _playToken = 0;
  int _activeToken = 0;
  bool _isPaused = false;
  bool _disposed = false;
  bool _unavailable = false;

  double _effectiveClientRate() =>
      (_baseRate / _activeAppliedRate).clamp(0.5, 2.5).toDouble();

  void _handlePlaybackCompleted() {
    if (_disposed || _activeToken == 0 || _activeToken != _playToken) {
      return;
    }
    _activeToken = 0;
    _androidPausedMidCue = false;
    final cb = _onCompleted;
    _onCompleted = null;
    _onError = null;
    _onPlaybackStarted = null;
    cb?.call();
  }

  void _ensureAndroidChannel() {
    if (_disposed) return;
    if (_androidChannelInitialized && _ownsAndroidChannel) return;
    _activeAndroidChannelOwnerId = _instanceId;
    _androidChannelInitialized = true;
    _androidDubChannel.setMethodCallHandler((MethodCall call) async {
      if (_disposed || !_ownsAndroidChannel || call.method != 'onPlaybackState') {
        return;
      }
      final args = call.arguments;
      if (args is! Map) return;
      final state = args['state']?.toString();
      if (_activeToken == 0 || _activeToken != _playToken) return;
      switch (state) {
        case 'playing':
          final startedCb = _onPlaybackStarted;
          _onPlaybackStarted = null;
          if (!_isPaused) {
            startedCb?.call();
          }
        case 'completed':
          _handlePlaybackCompleted();
        case 'error':
          final errorCb = _onError;
          _onError = null;
          errorCb?.call();
          _handlePlaybackCompleted();
      }
    });
  }

  void _applyPitchCorrection(mk.Player player, bool preservePitch) {
    try {
      (player.platform as dynamic).setProperty(
        'audio-pitch-correction',
        preservePitch ? 'yes' : 'no',
      );
    } catch (_) {}
  }

  mk.Player? _ensurePlayer() {
    if (_disposed || _unavailable || _useAndroidNativeChannel) return null;
    if (_player != null) return _player;
    try {
      try {
        mk.MediaKit.ensureInitialized();
      } catch (_) {}
      final player = mk.Player(
        configuration: const mk.PlayerConfiguration(
          title: 'AI Dubbing',
        ),
      );
      try {
        final platform = player.platform;
        if (platform is mk.NativePlayer) {
          unawaited(
            platform.setProperty('vid', 'no').catchError((_) {}),
          );
          unawaited(
            platform.setProperty('demuxer-max-bytes', '2MiB').catchError((_) {}),
          );
          unawaited(
            platform
                .setProperty('demuxer-max-back-bytes', '256KiB')
                .catchError((_) {}),
          );
          unawaited(
            platform.setProperty('audio-buffer', '0.05').catchError((_) {}),
          );
        }
      } catch (_) {}
      _completedSub = player.stream.completed.listen((completed) {
        if (completed) {
          _handlePlaybackCompleted();
        }
      });
      _errorSub = player.stream.error.listen((error) {
        if (error.isNotEmpty &&
            !_disposed &&
            _activeToken != 0 &&
            _activeToken == _playToken) {
          final errorCb = _onError;
          _onError = null;
          errorCb?.call();
          _handlePlaybackCompleted();
        }
      });
      _player = player;
      return player;
    } catch (_) {
      _unavailable = true;
      return null;
    }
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

  _IoCachedAudio? _touchCacheEntry(String url) {
    final existing = _fileCache.remove(url);
    if (existing != null) {
      _fileCache[url] = existing;
    }
    return existing;
  }

  Future<io.Directory> _ensureCacheDir() {
    final existing = _cacheDir;
    if (existing != null) return Future<io.Directory>.value(existing);
    final pending = _cacheDirFuture;
    if (pending != null) return pending;
    final created = io.Directory.systemTemp.createTemp('movie_ai_dub_').then((dir) {
      _cacheDir = dir;
      return dir;
    });
    _cacheDirFuture = created;
    return created;
  }

  Future<void> _deleteFileQuietly(String path) async {
    try {
      final f = io.File(path);
      if (await f.exists()) {
        await f.delete();
      }
    } catch (_) {}
  }

  void _flushPendingDeletes({String? keepPath}) {
    if (_pendingDeleteFilePaths.isEmpty) return;
    final targets = _pendingDeleteFilePaths
        .where((path) => path != keepPath)
        .toList(growable: false);
    for (final path in targets) {
      _pendingDeleteFilePaths.remove(path);
      unawaited(_deleteFileQuietly(path));
    }
  }

  void _promoteInFlightFetch(String url, {bool markPromoted = false}) {
    if (_queuedPrefetchUrls.remove(url)) {
      _prefetchQueue.remove(url);
    }
    _activePrefetchUrls.remove(url);
    _activePrefetchRequests.remove(url);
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
      if (_fileCache.containsKey(nextUrl) ||
          _inFlightPrefetch.containsKey(nextUrl)) {
        continue;
      }
      unawaited(_fetchAudioEntry(nextUrl, isPrefetch: true));
    }
  }

  bool _isTransientFetchError(Object error) {
    return error is io.SocketException ||
        error is io.HttpException ||
        error is io.HandshakeException ||
        error is TimeoutException;
  }

  Future<_IoCachedAudio?> _fetchAudioEntry(
    String url, {
    required bool isPrefetch,
  }) {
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
    final myCancelEpoch = _prefetchCancelEpoch;
    if (isPrefetch) {
      _activePrefetchUrls.add(url);
    }
    bool isCancelledPrefetch() =>
        isPrefetch &&
        !_promotedPrefetchUrls.contains(url) &&
        myCancelEpoch != _prefetchCancelEpoch;

    late final Future<_IoCachedAudio?> task;
    task = () async {
      io.HttpClientRequest? activeReq;
      try {
        final existing = _fileCache[url];
        if (existing != null) {
          if (await io.File(existing.filePath).exists()) {
            return _touchCacheEntry(url) ?? existing;
          }
          _fileCache.remove(url);
        }
        final fetchUrl = isPrefetch ? _withPrefetchPriority(url) : url;
        final uri = Uri.tryParse(fetchUrl);
        if (uri == null || !uri.hasScheme) return null;
        final client = _httpClient ??= (io.HttpClient()
          ..connectionTimeout = const Duration(seconds: 6));

        for (var attempt = 0; attempt <= _retryDelays.length; attempt += 1) {
          if (_disposed || isCancelledPrefetch()) {
            return null;
          }

          var shouldRetry = false;
          try {
            final req =
                await client.getUrl(uri).timeout(const Duration(seconds: 18));
            activeReq = req;
            if (_disposed || isCancelledPrefetch()) {
              try {
                req.abort();
              } catch (_) {}
              return null;
            }
            if (isPrefetch && !_promotedPrefetchUrls.contains(url)) {
              _activePrefetchRequests[url] = req;
            }
            final res = await req.close().timeout(const Duration(seconds: 18));
            if (_disposed || isCancelledPrefetch()) {
              unawaited(res.drain<void>().catchError((_) {}));
              return null;
            }
            final status = res.statusCode;
            if (status < 200 || status >= 300) {
              await res.drain<void>();
              if (_disposed || isCancelledPrefetch()) {
                return null;
              }
              if ((status == 429 || status == 408 || status >= 500) &&
                  attempt < _retryDelays.length) {
                shouldRetry = true;
              } else {
                return null;
              }
            } else {
              final rawRate = res.headers.value('x-tts-applied-rate');
              final parsedRate =
                  rawRate != null ? double.tryParse(rawRate.trim()) : null;
              final appliedRate = (parsedRate != null && parsedRate.isFinite)
                  ? parsedRate.clamp(0.5, 2.5).toDouble()
                  : 1.0;

              final bytes = await consolidateHttpClientResponseBytes(res)
                  .timeout(const Duration(seconds: 18));
              if (_disposed || bytes.isEmpty || isCancelledPrefetch()) {
                return null;
              }

              final dir = await _ensureCacheDir();
              if (_disposed || isCancelledPrefetch()) return null;
              _fileSeq += 1;
              final sep = io.Platform.pathSeparator;
              final outFile = io.File('${dir.path}${sep}cue_$_fileSeq.mp3');
              await outFile.writeAsBytes(bytes, flush: false);
              if (_disposed || isCancelledPrefetch()) {
                unawaited(_deleteFileQuietly(outFile.path));
                return null;
              }

              _fileCache.remove(url);
              if (_fileCache.length >= _maxCachedFiles) {
                final oldestKey = _fileCache.keys.first;
                final oldest = _fileCache.remove(oldestKey);
                if (oldest != null) {
                  if (oldest.filePath == _activePlayingFilePath) {
                    _pendingDeleteFilePaths.add(oldest.filePath);
                  } else {
                    unawaited(_deleteFileQuietly(oldest.filePath));
                  }
                }
              }
              final entry = _IoCachedAudio(outFile.path, appliedRate);
              _fileCache[url] = entry;
              return entry;
            }
          } catch (e) {
            if (_disposed || isCancelledPrefetch()) {
              return null;
            }
            if (attempt < _retryDelays.length && _isTransientFetchError(e)) {
              shouldRetry = true;
            } else {
              return null;
            }
          } finally {
            if (activeReq != null &&
                identical(_activePrefetchRequests[url], activeReq)) {
              _activePrefetchRequests.remove(url);
            }
            activeReq = null;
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
        if (activeReq != null &&
            identical(_activePrefetchRequests[url], activeReq)) {
          _activePrefetchRequests.remove(url);
        }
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
  Future<void> prime() async {}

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

    final useAndroidNative = _useAndroidNativeChannel;
    mk.Player? player;
    if (useAndroidNative) {
      _ensureAndroidChannel();
    } else {
      player = _ensurePlayer();
      if (player == null) {
        onError?.call();
        onCompleted?.call();
        return;
      }
    }

    final token = ++_playToken;
    _activeToken = 0;
    _androidPausedMidCue = false;
    _onCompleted = null;
    _onError = null;
    _onPlaybackStarted = null;
    _isPaused = false;
    _baseRate = rate.clamp(0.5, 2.5);

    final cached = await _fetchAudioEntry(url, isPrefetch: false);
    if (_disposed || token != _playToken) return;
    if (cached == null) {
      onError?.call();
      onCompleted?.call();
      return;
    }
    if (shouldStartPlayback != null && !shouldStartPlayback()) {
      onCompleted?.call();
      return;
    }

    _activeToken = token;
    _onCompleted = onCompleted;
    _onError = onError;
    _onPlaybackStarted = onPlaybackStarted;
    _activeAppliedRate = cached.appliedRate;

    if (useAndroidNative) {
      try {
        if (_disposed || token != _playToken) return;
        if (_isPaused) {
          _handlePlaybackCompleted();
          return;
        }
        _ensureAndroidChannel();
        _activePlayingFilePath = cached.filePath;
        _flushPendingDeletes(keepPath: cached.filePath);
        await _androidDubChannel.invokeMethod<void>('playFile', {
          'path': cached.filePath,
          'volume': volume.clamp(0.0, 1.0),
          'speed': _effectiveClientRate(),
        });
        if (_disposed || token != _playToken) {
          if (!_disposed && _activeToken == 0 && _ownsAndroidChannel) {
            try {
              await _androidDubChannel.invokeMethod<void>('stop');
            } catch (_) {}
          }
          return;
        }
        if (_isPaused) {
          if (_ownsAndroidChannel) {
            _androidPausedMidCue = true;
            try {
              final paused =
                  await _androidDubChannel.invokeMethod<bool>('pause');
              if (paused != true) {
                await _androidDubChannel.invokeMethod<void>('stop');
                _androidPausedMidCue = false;
              }
            } catch (_) {
              try {
                await _androidDubChannel.invokeMethod<void>('stop');
              } catch (_) {}
              _androidPausedMidCue = false;
            }
          }
          return;
        }
      } catch (_) {
        if (_disposed || token != _playToken) return;
        final errorCb = _onError;
        _onError = null;
        errorCb?.call();
        _handlePlaybackCompleted();
      }
      return;
    }

    final desktopPlayer = player!;
    final mediaTarget = Uri.file(cached.filePath).toString();
    try {
      await desktopPlayer.setVolume(volume.clamp(0.0, 1.0) * 100.0);
      await desktopPlayer.setRate(_effectiveClientRate());
      _applyPitchCorrection(desktopPlayer, preservePitch);
      if (_disposed || token != _playToken) return;
      if (_isPaused) {
        _handlePlaybackCompleted();
        return;
      }
      _activePlayingFilePath = cached.filePath;
      _flushPendingDeletes(keepPath: cached.filePath);
      await desktopPlayer.open(mk.Media(mediaTarget), play: !_isPaused);
      if (_disposed || token != _playToken) {
        if (!_disposed && _activeToken == 0) {
          try {
            await desktopPlayer.stop();
          } catch (_) {}
        }
        return;
      }
      if (_isPaused) {
        try {
          await desktopPlayer.pause();
        } catch (_) {}
        return;
      }
      final startedCb = _onPlaybackStarted;
      _onPlaybackStarted = null;
      startedCb?.call();
    } catch (_) {
      if (_disposed || token != _playToken) return;
      final errorCb = _onError;
      _onError = null;
      errorCb?.call();
      _handlePlaybackCompleted();
    }
  }

  @override
  void prefetchUrl(String url) {
    if (_disposed || url.trim().isEmpty) return;
    if (_fileCache.containsKey(url)) {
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
    final requests = _activePrefetchRequests.entries.toList(growable: false);
    _activePrefetchRequests.clear();
    for (final url in urls) {
      _inFlightPrefetch.remove(url);
    }
    for (final entry in requests) {
      try {
        entry.value.abort();
      } catch (_) {}
    }
  }

  @override
  Future<void> setVolume(double volume) async {
    final safe = volume.clamp(0.0, 1.0);
    if (_useAndroidNativeChannel) {
      if (!_ownsAndroidChannel) return;
      try {
        await _androidDubChannel.invokeMethod<void>('setVolume', {
          'volume': safe,
        });
      } catch (_) {}
      return;
    }
    await _player?.setVolume(safe * 100.0);
  }

  @override
  Future<void> setRate(double rate, {required bool preservePitch}) async {
    _baseRate = rate.clamp(0.5, 2.5);
    if (_useAndroidNativeChannel) {
      if (!_ownsAndroidChannel) return;
      try {
        await _androidDubChannel.invokeMethod<void>('setSpeed', {
          'speed': _effectiveClientRate(),
        });
      } catch (_) {}
      return;
    }
    final player = _player;
    if (player != null) {
      await player.setRate(_effectiveClientRate());
      _applyPitchCorrection(player, preservePitch);
    }
  }

  @override
  Future<void> pause() async {
    _isPaused = true;
    if (_useAndroidNativeChannel) {
      if (!_ownsAndroidChannel) return;
      if (_activeToken != 0 && _activeToken == _playToken) {
        _androidPausedMidCue = true;
      }
      try {
        final paused = await _androidDubChannel.invokeMethod<bool>('pause');
        if (paused == true) {
          return;
        }
      } catch (_) {}
      try {
        await _androidDubChannel.invokeMethod<void>('stop');
      } catch (_) {}
      return;
    }
    await _player?.pause();
  }

  @override
  Future<void> resume() async {
    _isPaused = false;
    if (_useAndroidNativeChannel) {
      if (!_ownsAndroidChannel) {
        _androidPausedMidCue = false;
        return;
      }
      if (_androidPausedMidCue &&
          _activeToken != 0 &&
          _activeToken == _playToken) {
        _androidPausedMidCue = false;
        try {
          final resumed = await _androidDubChannel.invokeMethod<bool>('resume');
          if (resumed == true) {
            return;
          }
        } catch (_) {}
        _handlePlaybackCompleted();
      } else {
        _androidPausedMidCue = false;
      }
      return;
    }
    await _player?.play();
  }

  @override
  Future<void> stop() async {
    _promotedPrefetchUrls.clear();
    cancelPrefetches();
    _isPaused = false;
    _androidPausedMidCue = false;
    _playToken += 1;
    _activeToken = 0;
    _onCompleted = null;
    _onError = null;
    _onPlaybackStarted = null;
    _activePlayingFilePath = null;
    if (_useAndroidNativeChannel) {
      if (_ownsAndroidChannel) {
        try {
          await _androidDubChannel.invokeMethod<void>('stop');
        } catch (_) {}
      }
    } else {
      await _player?.stop();
    }
    _flushPendingDeletes();
  }

  @override
  Future<void> releaseIdleResources() async {
    await stop();
    await _completedSub?.cancel();
    _completedSub = null;
    await _errorSub?.cancel();
    _errorSub = null;
    if (_useAndroidNativeChannel) {
      if (_ownsAndroidChannel) {
        if (_androidChannelInitialized) {
          _androidChannelInitialized = false;
          _androidDubChannel.setMethodCallHandler(null);
        }
        _activeAndroidChannelOwnerId = null;
        try {
          await _androidDubChannel.invokeMethod<void>('dispose');
        } catch (_) {}
      } else {
        _androidChannelInitialized = false;
      }
    } else {
      await _player?.dispose();
      _player = null;
    }
    _httpClient?.close(force: true);
    _httpClient = null;
    final cachedFiles = _fileCache.values.toList(growable: false);
    _fileCache.clear();
    for (final entry in cachedFiles) {
      await _deleteFileQuietly(entry.filePath);
    }
    _pendingDeleteFilePaths.clear();
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _promotedPrefetchUrls.clear();
    cancelPrefetches();
    _isPaused = false;
    _androidPausedMidCue = false;
    _activeToken = 0;
    _onCompleted = null;
    _onError = null;
    _onPlaybackStarted = null;
    _activePlayingFilePath = null;
    await _completedSub?.cancel();
    _completedSub = null;
    await _errorSub?.cancel();
    _errorSub = null;
    if (_useAndroidNativeChannel) {
      if (_ownsAndroidChannel) {
        if (_androidChannelInitialized) {
          _androidChannelInitialized = false;
          _androidDubChannel.setMethodCallHandler(null);
        }
        _activeAndroidChannelOwnerId = null;
        try {
          await _androidDubChannel.invokeMethod<void>('dispose');
        } catch (_) {}
      } else {
        _androidChannelInitialized = false;
      }
    } else {
      await _player?.dispose();
      _player = null;
    }
    _httpClient?.close(force: true);
    _httpClient = null;
    _fileCache.clear();
    _inFlightPrefetch.clear();
    _pendingDeleteFilePaths.clear();
    io.Directory? dir = _cacheDir;
    _cacheDir = null;
    final pendingDir = _cacheDirFuture;
    _cacheDirFuture = null;
    if (dir == null && pendingDir != null) {
      try {
        dir = await pendingDir;
      } catch (_) {}
    }
    if (dir != null) {
      try {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      } catch (_) {}
    }
  }
}

AiDubbingEngine createPlatformAiDubbingEngine() => IoAiDubbingEngine();
