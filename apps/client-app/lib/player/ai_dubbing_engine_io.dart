import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' as mk;

import 'ai_dubbing_engine.dart';

class _IoCachedAudio {
  const _IoCachedAudio(this.filePath, this.appliedRate);

  final String filePath;
  final double appliedRate;
}

class IoAiDubbingEngine implements AiDubbingEngine {
  static const int _maxCachedFiles = 24;

  mk.Player? _player;
  StreamSubscription<bool>? _completedSub;
  VoidCallback? _onCompleted;
  io.HttpClient? _httpClient;
  io.Directory? _cacheDir;
  final Map<String, _IoCachedAudio> _fileCache = <String, _IoCachedAudio>{};
  final Map<String, Future<_IoCachedAudio?>> _inFlightPrefetch =
      <String, Future<_IoCachedAudio?>>{};
  int _fileSeq = 0;
  double _baseRate = 1.0;
  double _activeAppliedRate = 1.0;
  int _playToken = 0;
  int _activeToken = 0;
  bool _disposed = false;
  bool _unavailable = false;

  double _effectiveClientRate() =>
      (_baseRate / _activeAppliedRate).clamp(0.5, 2.5).toDouble();

  mk.Player? _ensurePlayer() {
    if (_disposed || _unavailable) return null;
    if (_player != null) return _player;
    try {
      final player = mk.Player(
        configuration: const mk.PlayerConfiguration(
          title: 'AI Dubbing',
        ),
      );
      _completedSub = player.stream.completed.listen((completed) {
        if (completed &&
            !_disposed &&
            _activeToken != 0 &&
            _activeToken == _playToken) {
          _activeToken = 0;
          final cb = _onCompleted;
          _onCompleted = null;
          cb?.call();
        }
      });
      _player = player;
      return player;
    } catch (_) {
      _unavailable = true;
      return null;
    }
  }

  Future<_IoCachedAudio?> _fetchAudioEntry(String url) {
    final existing = _fileCache[url];
    if (existing != null && io.File(existing.filePath).existsSync()) {
      return Future<_IoCachedAudio?>.value(existing);
    }
    final inFlight = _inFlightPrefetch[url];
    if (inFlight != null) {
      return inFlight;
    }
    final task = () async {
      try {
        final uri = Uri.tryParse(url);
        if (uri == null || !uri.hasScheme) return null;
        final client = _httpClient ??= (io.HttpClient()
          ..connectionTimeout = const Duration(seconds: 6));
        final req = await client.getUrl(uri);
        final res = await req.close().timeout(const Duration(seconds: 9));
        if (res.statusCode < 200 || res.statusCode >= 300) {
          await res.drain<void>();
          return null;
        }
        final rawRate = res.headers.value('x-tts-applied-rate');
        final parsedRate = rawRate != null ? double.tryParse(rawRate.trim()) : null;
        final appliedRate = (parsedRate != null && parsedRate.isFinite)
            ? parsedRate.clamp(0.5, 2.5).toDouble()
            : 1.0;

        final bytes = await consolidateHttpClientResponseBytes(res);
        if (_disposed || bytes.isEmpty) return null;

        final dir = _cacheDir ??= io.Directory.systemTemp.createTempSync('movie_ai_dub_');
        _fileSeq += 1;
        final sep = io.Platform.pathSeparator;
        final outFile = io.File('${dir.path}${sep}cue_$_fileSeq.mp3');
        await outFile.writeAsBytes(bytes, flush: true);

        if (_fileCache.length >= _maxCachedFiles) {
          final oldestKey = _fileCache.keys.first;
          final oldest = _fileCache.remove(oldestKey);
          if (oldest != null) {
            try {
              final f = io.File(oldest.filePath);
              if (f.existsSync()) f.deleteSync();
            } catch (_) {}
          }
        }
        final entry = _IoCachedAudio(outFile.path, appliedRate);
        _fileCache[url] = entry;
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
  Future<void> prime() async {}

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
    final player = _ensurePlayer();
    if (player == null) {
      onCompleted?.call();
      return;
    }
    final token = ++_playToken;
    _baseRate = rate.clamp(0.5, 2.5);

    final cached = await _fetchAudioEntry(url);
    if (_disposed || token != _playToken) return;

    _activeToken = token;
    _onCompleted = onCompleted;
    _activeAppliedRate = cached?.appliedRate ?? 1.0;
    final mediaTarget = cached != null ? Uri.file(cached.filePath).toString() : url;

    await player.setVolume(volume.clamp(0.0, 1.0) * 100.0);
    await player.setRate(_effectiveClientRate());
    if (_disposed || token != _playToken) return;
    await player.open(mk.Media(mediaTarget), play: true);
  }

  @override
  void prefetchUrl(String url) {
    if (_disposed || url.trim().isEmpty) return;
    if (_fileCache.containsKey(url) || _inFlightPrefetch.containsKey(url)) {
      return;
    }
    unawaited(_fetchAudioEntry(url));
  }

  @override
  Future<void> setVolume(double volume) async {
    await _player?.setVolume(volume.clamp(0.0, 1.0) * 100.0);
  }

  @override
  Future<void> setRate(double rate, {required bool preservePitch}) async {
    _baseRate = rate.clamp(0.5, 2.5);
    await _player?.setRate(_effectiveClientRate());
  }

  @override
  Future<void> pause() async {
    await _player?.pause();
  }

  @override
  Future<void> resume() async {
    await _player?.play();
  }

  @override
  Future<void> stop() async {
    _playToken += 1;
    _activeToken = 0;
    _onCompleted = null;
    await _player?.stop();
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _activeToken = 0;
    _onCompleted = null;
    await _completedSub?.cancel();
    _completedSub = null;
    await _player?.dispose();
    _player = null;
    _httpClient?.close(force: true);
    _httpClient = null;
    _fileCache.clear();
    _inFlightPrefetch.clear();
    final dir = _cacheDir;
    _cacheDir = null;
    if (dir != null) {
      try {
        if (dir.existsSync()) {
          dir.deleteSync(recursive: true);
        }
      } catch (_) {}
    }
  }
}

AiDubbingEngine createPlatformAiDubbingEngine() => IoAiDubbingEngine();
