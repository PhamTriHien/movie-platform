import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import '../domain/models/title_models.dart';
import 'app_player_engine.dart';

@JS('Hls')
external JSFunction? get _hlsConstructor;

@JS('Hls.isSupported')
external bool _hlsIsSupported();

@JS('__movieEnsureHlsLoaded')
external JSFunction? get _ensureHlsLoadedFn;

class WebVideoPlayerEngine implements AppPlayerEngine {
  static int _viewSeq = 0;
  static const Set<String> _forbiddenBrowserHeaders = <String>{
    'accept-charset',
    'accept-encoding',
    'access-control-request-headers',
    'access-control-request-method',
    'connection',
    'content-length',
    'cookie',
    'cookie2',
    'date',
    'dnt',
    'expect',
    'host',
    'keep-alive',
    'origin',
    'referer',
    'set-cookie',
    'te',
    'trailer',
    'transfer-encoding',
    'upgrade',
    'user-agent',
    'via',
  };

  static bool _isForbiddenBrowserHeader(String name) {
    final lower = name.trim().toLowerCase();
    return lower.isEmpty ||
        _forbiddenBrowserHeaders.contains(lower) ||
        lower.startsWith('proxy-') ||
        lower.startsWith('sec-');
  }

  final StreamController<PlayerSnapshot> _snapshotController =
      StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  bool _disposed = false;

  final int _instanceId = ++_viewSeq;
  String get _containerId => 'mp-web-player-container-$_instanceId';
  String get _cueStyleElementId => 'mp-web-cue-style-$_instanceId';

  String? _viewType;
  web.HTMLDivElement? _container;
  web.HTMLVideoElement? _videoElement;
  web.HTMLIFrameElement? _iframeElement;
  JSObject? _hlsInstance;
  final Map<String, int> _qualityLevelIndexById = {};
  final Map<String, int> _audioTrackIndexById = {};
  final List<void Function()> _listenerCleanups = [];
  final Map<web.HTMLTrackElement, VoidCallback> _trackLoadCleanups = {};
  Timer? _positionTicker;
  Timer? _recoveryResetTimer;
  int _loadEpoch = 0;
  bool _recoveredNetworkOnce = false;
  int _mediaRecoverAttempts = 0;
  int _lastMediaRecoverAtMs = 0;
  final Map<int, int> _fragSkipCounts = <int, int>{};
  bool _seekedInitial = false;
  Duration _pendingInitialPosition = Duration.zero;
  bool _autoPlay = true;
  BoxFit _fitMode = BoxFit.contain;
  String _aspectRatioPreset = 'default';
  SubtitleTrack? _activeSubtitleTrack;
  bool _subtitlesExplicitlyDisabled = false;
  double _subtitleDelaySeconds = 0.0;
  double _subtitleBottomOffset = 0.0;
  final Map<String, List<(double, double)>> _originalCueTimesByTrackUrl = {};
  static const List<double> _eqFrequenciesHz = [
    60.0,
    230.0,
    910.0,
    3600.0,
    14000.0,
  ];
  bool _videoTrackDisabled = false;
  bool _hlsAudioOnlyApplied = false;
  int _savedHlsAutoLevelCapping = -1;
  String? _savedQualityIdBeforeAudioOnly;
  String _audioEnhancementMode = 'normal';
  List<double> _equalizerGainsDb = const [0.0, 0.0, 0.0, 0.0, 0.0];
  web.AudioContext? _audioContext;
  web.HTMLVideoElement? _audioGraphVideo;
  web.MediaElementAudioSourceNode? _mediaSourceNode;
  List<web.BiquadFilterNode> _eqFilterNodes = const [];
  web.DynamicsCompressorNode? _compressorNode;
  web.GainNode? _gainNode;
  bool _audioGraphFailed = false;

  bool get _hasActiveEqualizer =>
      _equalizerGainsDb.any((gain) => gain.abs() >= 0.05);

  void _emit(PlayerSnapshot next) {
    _snapshot = next;
    if (!_disposed && !_snapshotController.isClosed) {
      _snapshotController.add(next);
    }
  }

  @override
  PlayerSnapshot get currentSnapshot => _snapshot;

  @override
  Stream<PlayerSnapshot> get snapshotStream => _snapshotController.stream;

  @override
  Future<void> initialize() async {
    if (_disposed || _container != null) return;
    final viewType = 'movie-web-player-$_instanceId';
    _viewType = viewType;

    final container = web.document.createElement('div') as web.HTMLDivElement
      ..id = _containerId
      ..style.width = '100%'
      ..style.height = '100%'
      ..style.position = 'relative'
      ..style.display = 'flex'
      ..style.alignItems = 'center'
      ..style.justifyContent = 'center'
      ..style.backgroundColor = '#000000'
      ..style.overflow = 'hidden'
      ..style.pointerEvents = 'none';
    _container = container;

    ui_web.platformViewRegistry.registerViewFactory(
      viewType,
      (int viewId) =>
          _container ??
          (web.document.createElement('div') as web.HTMLDivElement),
    );
  }

  Future<bool> _ensureHlsScriptLoaded() async {
    if (_hlsConstructor != null) return true;
    final loader = _ensureHlsLoadedFn;
    if (loader == null) return _hlsConstructor != null;
    try {
      final promise = loader.callAsFunction();
      if (promise != null && promise.isA<JSPromise>()) {
        final loaded = await (promise as JSPromise<JSAny?>).toDart;
        if (loaded != null && loaded.isA<JSBoolean>()) {
          return (loaded as JSBoolean).toDart && _hlsConstructor != null;
        }
      }
    } catch (_) {
      return _hlsConstructor != null;
    }
    return _hlsConstructor != null;
  }

  void _cancelRecoveryResetTimer() {
    _recoveryResetTimer?.cancel();
    _recoveryResetTimer = null;
  }

  void _scheduleRecoveryBudgetReset() {
    if (_disposed ||
        (!_recoveredNetworkOnce && _mediaRecoverAttempts == 0) ||
        _recoveryResetTimer != null) {
      return;
    }
    _recoveryResetTimer = Timer(const Duration(seconds: 15), () {
      _recoveryResetTimer = null;
      if (_disposed) return;
      final video = _videoElement;
      if (video == null || video.paused || video.ended) return;
      _recoveredNetworkOnce = false;
      _mediaRecoverAttempts = 0;
      _lastMediaRecoverAtMs = 0;
    });
  }

  void _startPositionTicker(web.HTMLVideoElement video) {
    _positionTicker?.cancel();
    _positionTicker = Timer.periodic(const Duration(milliseconds: 60), (_) {
      if (_disposed || _videoElement != video || video.paused || video.ended) {
        return;
      }
      _scheduleRecoveryBudgetReset();
      final posSec = video.currentTime;
      if (!posSec.isFinite || posSec < 0) return;
      final nextMs = (posSec * 1000).round();
      if ((nextMs - _snapshot.position.inMilliseconds).abs() < 35) {
        return;
      }
      final durSec = video.duration;
      _emit(
        _snapshot.copyWith(
          position: Duration(milliseconds: nextMs),
          duration: durSec.isFinite && durSec > 0
              ? Duration(milliseconds: (durSec * 1000).round())
              : _snapshot.duration,
        ),
      );
    });
  }

  void _stopPositionTicker() {
    _positionTicker?.cancel();
    _positionTicker = null;
  }

  void _detachMediaSourceNode() {
    try {
      _mediaSourceNode?.disconnect();
    } catch (_) {}
    _mediaSourceNode = null;
    _audioGraphVideo = null;
  }

  void _teardownAudioGraph() {
    _detachMediaSourceNode();
    for (final filter in _eqFilterNodes) {
      try {
        filter.disconnect();
      } catch (_) {}
    }
    try {
      _compressorNode?.disconnect();
    } catch (_) {}
    try {
      _gainNode?.disconnect();
    } catch (_) {}
    final ctx = _audioContext;
    _eqFilterNodes = const [];
    _compressorNode = null;
    _gainNode = null;
    _audioContext = null;
    if (ctx != null) {
      try {
        unawaited(ctx.close().toDart.catchError((_) => null));
      } catch (_) {}
    }
  }

  bool _ensurePersistentAudioGraph() {
    final existing = _audioContext;
    if (existing != null) {
      if (existing.state != 'closed' &&
          _eqFilterNodes.isNotEmpty &&
          _compressorNode != null &&
          _gainNode != null) {
        return true;
      }
      _teardownAudioGraph();
    }
    try {
      final ctx = web.AudioContext();
      final filters = <web.BiquadFilterNode>[];
      for (var i = 0; i < _eqFrequenciesHz.length; i += 1) {
        final filter = ctx.createBiquadFilter()..type = 'peaking';
        filter.frequency.value = _eqFrequenciesHz[i];
        filter.Q.value = 1.2;
        filter.gain.value = 0.0;
        if (filters.isNotEmpty) {
          filters.last.connect(filter);
        }
        filters.add(filter);
      }
      final compressor = ctx.createDynamicsCompressor();
      final gain = ctx.createGain();
      if (filters.isNotEmpty) {
        filters.last.connect(compressor);
      }
      compressor.connect(gain);
      gain.connect(ctx.destination);
      _audioContext = ctx;
      _eqFilterNodes = filters;
      _compressorNode = compressor;
      _gainNode = gain;
      return true;
    } catch (_) {
      _teardownAudioGraph();
      _audioGraphFailed = true;
      return false;
    }
  }

  void _applyWebAudioEnhancement() {
    final video = _videoElement;
    if (video == null || _disposed || _audioGraphFailed) return;
    if (_audioEnhancementMode == 'normal' &&
        !_hasActiveEqualizer &&
        _audioGraphVideo != video) {
      return;
    }
    if (!_ensurePersistentAudioGraph()) return;

    final ctx = _audioContext!;
    if (_audioGraphVideo != video || _mediaSourceNode == null) {
      _detachMediaSourceNode();
      final web.MediaElementAudioSourceNode source;
      try {
        source = ctx.createMediaElementSource(video);
      } catch (_) {
        _audioGraphFailed = true;
        return;
      }
      _mediaSourceNode = source;
      _audioGraphVideo = video;
      try {
        final web.AudioNode inputNode =
            _eqFilterNodes.isNotEmpty ? _eqFilterNodes.first : _compressorNode!;
        source.connect(inputNode);
      } catch (_) {
        try {
          source.connect(ctx.destination);
        } catch (_) {}
      }
    }

    try {
      final compressor = _compressorNode!;
      final gain = _gainNode!;
      final now = ctx.currentTime;
      for (var i = 0; i < _eqFilterNodes.length; i += 1) {
        final targetGain =
            i < _equalizerGainsDb.length ? _equalizerGainsDb[i] : 0.0;
        _eqFilterNodes[i].gain.setValueAtTime(targetGain, now);
      }
      switch (_audioEnhancementMode) {
        case 'loudness':
          compressor.threshold.setValueAtTime(-24.0, now);
          compressor.knee.setValueAtTime(24.0, now);
          compressor.ratio.setValueAtTime(4.0, now);
          compressor.attack.setValueAtTime(0.005, now);
          compressor.release.setValueAtTime(0.25, now);
          gain.gain.setValueAtTime(1.25, now);
        case 'night':
          compressor.threshold.setValueAtTime(-36.0, now);
          compressor.knee.setValueAtTime(30.0, now);
          compressor.ratio.setValueAtTime(10.0, now);
          compressor.attack.setValueAtTime(0.003, now);
          compressor.release.setValueAtTime(0.2, now);
          gain.gain.setValueAtTime(1.35, now);
        case 'boost':
          compressor.threshold.setValueAtTime(-12.0, now);
          compressor.knee.setValueAtTime(12.0, now);
          compressor.ratio.setValueAtTime(6.0, now);
          compressor.attack.setValueAtTime(0.003, now);
          compressor.release.setValueAtTime(0.15, now);
          gain.gain.setValueAtTime(1.5, now);
        case 'normal':
        default:
          compressor.threshold.setValueAtTime(0.0, now);
          compressor.knee.setValueAtTime(0.0, now);
          compressor.ratio.setValueAtTime(1.0, now);
          gain.gain.setValueAtTime(1.0, now);
      }
    } catch (_) {}

    if (ctx.state == 'suspended') {
      try {
        unawaited(ctx.resume().toDart.catchError((_) => null));
      } catch (_) {}
    }
  }

  void _clearMediaElements() {
    _stopPositionTicker();
    _cancelRecoveryResetTimer();
    _detachMediaSourceNode();
    _audioGraphFailed = false;
    _hlsAudioOnlyApplied = false;
    _savedHlsAutoLevelCapping = -1;
    _savedQualityIdBeforeAudioOnly = null;
    for (final cleanup in _listenerCleanups) {
      cleanup();
    }
    _listenerCleanups.clear();
    for (final cleanup in _trackLoadCleanups.values) {
      cleanup();
    }
    _trackLoadCleanups.clear();
    _qualityLevelIndexById.clear();
    _audioTrackIndexById.clear();
    _originalCueTimesByTrackUrl.clear();
    _recoveredNetworkOnce = false;
    _mediaRecoverAttempts = 0;
    _lastMediaRecoverAtMs = 0;
    _fragSkipCounts.clear();
    _seekedInitial = false;

    final hls = _hlsInstance;
    _hlsInstance = null;
    if (hls != null) {
      try {
        hls.callMethod('destroy'.toJS);
      } catch (_) {}
    }

    final video = _videoElement;
    _videoElement = null;
    if (video != null) {
      try {
        video.pause();
        video.removeAttribute('src');
        video.load();
      } catch (_) {}
      video.remove();
    }

    final iframe = _iframeElement;
    _iframeElement = null;
    if (iframe != null) {
      iframe.remove();
    }
  }

  String _mapFitToCss(BoxFit fit) {
    switch (fit) {
      case BoxFit.cover:
        return 'cover';
      case BoxFit.fill:
        return 'fill';
      default:
        return 'contain';
    }
  }

  String _formatQualityLabel(int height, int? width) {
    if ((width != null && width >= 3800) || height >= 2160) {
      return '2160p (4K)';
    }
    if ((width != null && width >= 1900) || height >= 1080) {
      return '1080p (Full HD)';
    }
    if ((width != null && width >= 1200) || height >= 720) {
      return '720p (HD)';
    }
    return '${height}p';
  }

  int _effectiveHeight(int height, int? width) {
    if (width != null && width >= 3800 && height < 2160) return 2160;
    if (width != null && width >= 1900 && height < 1080) return 1080;
    if (width != null && width >= 1200 && height < 720) return 720;
    return height;
  }

  void _syncHlsLevels(JSObject hls) {
    try {
      final levelsAny = hls.getProperty('levels'.toJS);
      if (levelsAny == null || !levelsAny.isA<JSArray>()) return;
      final levels = levelsAny as JSArray;
      final options = <VideoQualityOption>[
        const VideoQualityOption(id: 'auto', label: 'Tự động'),
      ];
      _qualityLevelIndexById.clear();

      for (var i = 0; i < levels.length; i += 1) {
        final raw = levels[i];
        if (raw == null || !raw.isA<JSObject>()) continue;
        final lvl = raw as JSObject;
        final rawHeight = (lvl.getProperty('height'.toJS) as JSNumber?)?.toDartInt ?? 0;
        final rawWidth = (lvl.getProperty('width'.toJS) as JSNumber?)?.toDartInt;
        final bitrate = (lvl.getProperty('bitrate'.toJS) as JSNumber?)?.toDartInt;
        if (rawHeight <= 0) continue;

        final normalizedH = _effectiveHeight(rawHeight, rawWidth);
        final id = '$normalizedH';
        if (!_qualityLevelIndexById.containsKey(id)) {
          _qualityLevelIndexById[id] = i;
          options.add(
            VideoQualityOption(
              id: id,
              label: _formatQualityLabel(rawHeight, rawWidth),
              height: normalizedH,
              bitrate: bitrate,
            ),
          );
        }
      }

      if (options.length > 1) {
        final autoOpt = options.first;
        final sorted = options.sublist(1)
          ..sort((a, b) => (b.height ?? 0).compareTo(a.height ?? 0));
        _emit(
          _snapshot.copyWith(
            videoQualities: [autoOpt, ...sorted],
          ),
        );
      }
    } catch (_) {}
  }

  void _syncHlsAudioTracks(JSObject hls) {
    try {
      final rawTracks = hls.getProperty('audioTracks'.toJS);
      if (rawTracks == null || !rawTracks.isA<JSArray>()) return;
      final tracks = rawTracks as JSArray;
      final options = <AudioTrackOption>[];
      _audioTrackIndexById.clear();

      final activeIndex =
          (hls.getProperty('audioTrack'.toJS) as JSNumber?)?.toDartInt;
      String? activeId;

      for (var i = 0; i < tracks.length; i += 1) {
        final raw = tracks[i];
        if (raw == null || !raw.isA<JSObject>()) continue;
        final trackObj = raw as JSObject;
        final rawId = trackObj.getProperty('id'.toJS);
        final id = rawId != null && rawId.isA<JSNumber>()
            ? '${(rawId as JSNumber).toDartInt}'
            : (rawId != null && rawId.isA<JSString>()
                ? (rawId as JSString).toDart.trim()
                : '$i');
        final safeId = id.isEmpty ? '$i' : id;
        final name =
            (trackObj.getProperty('name'.toJS) as JSString?)?.toDart.trim();
        final lang =
            (trackObj.getProperty('lang'.toJS) as JSString?)?.toDart.trim();
        final label = (name != null && name.isNotEmpty)
            ? name
            : (lang != null && lang.isNotEmpty
                ? lang.toUpperCase()
                : 'Âm thanh ${options.length + 1}');
        _audioTrackIndexById[safeId] = i;
        options.add(
          AudioTrackOption(
            id: safeId,
            label: label,
            language: (lang != null && lang.isNotEmpty) ? lang : null,
          ),
        );
        if (activeIndex != null && activeIndex == i) {
          activeId = safeId;
        }
      }

      _emit(
        _snapshot.copyWith(
          audioTracks: options,
          selectedAudioTrackId:
              activeId ?? (options.isNotEmpty ? options.first.id : null),
          clearAudioTrack: options.isEmpty,
        ),
      );
    } catch (_) {}
  }

  void _attachVideoDomListeners(web.HTMLVideoElement video) {
    void on(String eventName, void Function(web.Event) handler) {
      final jsFn = handler.toJS;
      video.addEventListener(eventName, jsFn);
      _listenerCleanups.add(() => video.removeEventListener(eventName, jsFn));
    }

    on('loadedmetadata', (_) {
      if (_disposed) return;
      final durSec = video.duration;
      final dur = durSec.isFinite && durSec > 0
          ? Duration(milliseconds: (durSec * 1000).round())
          : Duration.zero;
      if (!_seekedInitial && _pendingInitialPosition > Duration.zero) {
        _seekedInitial = true;
        final targetSec = _pendingInitialPosition.inMilliseconds / 1000.0;
        if (durSec.isFinite && durSec > targetSec) {
          video.currentTime = targetSec;
        }
      }
      _syncActiveSubtitleSelection();
      _emit(
        _snapshot.copyWith(
          duration: dur,
          status: video.paused ? PlayerStatus.ready : PlayerStatus.playing,
          clearError: true,
        ),
      );
      if (_autoPlay) {
        unawaited(video.play().toDart.catchError((_) => null));
      }
    });

    on('canplay', (_) {
      if (_disposed) return;
      if (_snapshot.status == PlayerStatus.loading ||
          _snapshot.status == PlayerStatus.buffering) {
        _emit(
          _snapshot.copyWith(
            status: video.paused ? PlayerStatus.ready : PlayerStatus.playing,
            clearError: true,
          ),
        );
      }
      if (_autoPlay && video.paused && !video.ended) {
        unawaited(video.play().toDart.catchError((_) => null));
      }
    });

    on('playing', (_) {
      if (_disposed) return;
      if (_audioEnhancementMode != 'normal' || _hasActiveEqualizer) {
        _applyWebAudioEnhancement();
      } else if (_audioContext != null && _audioContext!.state == 'suspended') {
        try {
          unawaited(_audioContext!.resume().toDart.catchError((_) => null));
        } catch (_) {}
      }
      _scheduleRecoveryBudgetReset();
      _emit(_snapshot.copyWith(status: PlayerStatus.playing, clearError: true));
      _startPositionTicker(video);
    });

    on('pause', (_) {
      if (_disposed) return;
      _stopPositionTicker();
      _cancelRecoveryResetTimer();
      if (!video.ended) {
        _emit(_snapshot.copyWith(status: PlayerStatus.paused));
      }
    });

    on('waiting', (_) {
      if (_disposed) return;
      _stopPositionTicker();
      _cancelRecoveryResetTimer();
      _emit(_snapshot.copyWith(status: PlayerStatus.buffering));
    });

    on('ended', (_) {
      if (_disposed) return;
      _stopPositionTicker();
      _cancelRecoveryResetTimer();
      _emit(_snapshot.copyWith(status: PlayerStatus.completed));
    });

    on('timeupdate', (_) {
      if (_disposed) return;
      if (!video.paused && !video.ended) {
        _scheduleRecoveryBudgetReset();
      }
      final posSec = video.currentTime;
      final durSec = video.duration;
      Duration buffered = _snapshot.bufferedPosition;
      try {
        final ranges = video.buffered;
        if (ranges.length > 0 && posSec.isFinite && posSec >= 0) {
          double? matchedEnd;
          for (var i = 0; i < ranges.length; i += 1) {
            final start = ranges.start(i);
            final end = ranges.end(i);
            if (posSec >= start - 0.1 && posSec <= end + 0.1) {
              matchedEnd = end;
              break;
            }
          }
          if (matchedEnd == null) {
            for (var i = 0; i < ranges.length; i += 1) {
              final start = ranges.start(i);
              final end = ranges.end(i);
              if (start >= posSec && start <= posSec + 0.5) {
                matchedEnd = end;
                break;
              }
            }
          }
          if (matchedEnd != null && matchedEnd.isFinite) {
            buffered = Duration(milliseconds: (matchedEnd * 1000).round());
          } else {
            buffered = Duration(milliseconds: (posSec * 1000).round());
          }
        }
      } catch (_) {}

      _emit(
        _snapshot.copyWith(
          position: posSec.isFinite && posSec >= 0
              ? Duration(milliseconds: (posSec * 1000).round())
              : Duration.zero,
          duration: durSec.isFinite && durSec > 0
              ? Duration(milliseconds: (durSec * 1000).round())
              : _snapshot.duration,
          bufferedPosition: buffered,
        ),
      );
    });

    on('error', (_) {
      if (_disposed) return;
      _stopPositionTicker();
      _cancelRecoveryResetTimer();
      _emit(
        _snapshot.copyWith(
          status: PlayerStatus.error,
          errorMessage:
              'Không thể tải luồng phát video từ máy chủ hiện tại. Vui lòng thử nguồn khác.',
        ),
      );
    });
  }

  @override
  Future<void> load(PlayerMediaSource source) async {
    await initialize();
    if (_disposed) return;

    final loadEpoch = ++_loadEpoch;
    _clearMediaElements();
    _autoPlay = source.autoPlay;
    _pendingInitialPosition = source.initialPosition;
    _subtitleDelaySeconds = 0.0;
    _subtitlesExplicitlyDisabled = false;
    _activeSubtitleTrack = source.subtitles.cast<SubtitleTrack?>().firstWhere(
          (s) => s?.isDefault ?? false,
          orElse: () => null,
        );
    _emit(
      _snapshot.copyWith(
        status: PlayerStatus.loading,
        position: source.initialPosition,
        duration: Duration.zero,
        bufferedPosition: Duration.zero,
        videoQualities: const [
          VideoQualityOption(id: 'auto', label: 'Tự động'),
        ],
        selectedQualityId: 'auto',
        audioTracks: const [],
        clearAudioTrack: true,
        clearError: true,
      ),
    );

    final container = _container!;
    final streamType = source.streamType.toLowerCase();

    if (streamType == 'embed') {
      final iframe = web.document.createElement('iframe') as web.HTMLIFrameElement
        ..src = source.uri
        ..style.width = '100%'
        ..style.height = '100%'
        ..style.border = 'none'
        ..style.pointerEvents = 'auto'
        ..allowFullscreen = true;
      _iframeElement = iframe;
      container.appendChild(iframe);
      _emit(_snapshot.copyWith(status: PlayerStatus.ready, clearError: true));
      return;
    }

    if (streamType != 'mp4') {
      await _ensureHlsScriptLoaded();
      if (_disposed || loadEpoch != _loadEpoch) return;
    }

    final video = web.document.createElement('video') as web.HTMLVideoElement
      ..style.width = '100%'
      ..style.height = '100%'
      ..style.objectFit = _mapFitToCss(_fitMode)
      ..style.pointerEvents = 'none'
      ..controls = false
      ..autoplay = source.autoPlay
      ..playsInline = true
      ..preload = 'auto'
      ..crossOrigin = 'anonymous';
    video.playbackRate = _snapshot.playbackSpeed;
    video.volume = _snapshot.volume;
    video.muted = !source.autoPlay || _snapshot.volume <= 0;

    for (final sub in source.subtitles) {
      if (sub.url.trim().isEmpty) continue;
      final trackEl = _createTrackElement(video, sub, isDefault: sub.isDefault);
      video.appendChild(trackEl);
      if (sub.isDefault) {
        trackEl.track.mode = 'showing';
      }
    }

    _videoElement = video;
    _applyVideoTrackDisabled();
    _applyWebAspectRatioPreset();
    _attachVideoDomListeners(video);
    container.appendChild(video);

    final bool shouldUseHlsJs = streamType != 'mp4' &&
        _hlsConstructor != null &&
        _hlsIsSupported();

    if (shouldUseHlsJs) {
      final isShortsProfile = source.bufferProfile == PlayerBufferProfile.shorts;
      final configMap = isShortsProfile
          ? <String, Object?>{
              'enableWorker': true,
              'lowLatencyMode': false,
              'nudgeMaxRetry': 10,
              'maxBufferHole': 1.0,
              'manifestLoadingMaxRetry': 4,
              'fragLoadingMaxRetry': 4,
              'startFragPrefetch': true,
              'backBufferLength': 0,
              'maxBufferLength': source.autoPlay ? 8 : 4,
              'maxMaxBufferLength': source.autoPlay ? 16 : 6,
              'maxBufferSize': (source.autoPlay ? 8 : 4) * 1000 * 1000,
              'abrEwmaDefaultEstimate': 2500000,
            }
          : <String, Object?>{
              'enableWorker': true,
              'lowLatencyMode': false,
              'nudgeMaxRetry': 10,
              'maxBufferHole': 1.0,
              'manifestLoadingMaxRetry': 4,
              'fragLoadingMaxRetry': 4,
              'backBufferLength': 30,
              'maxBufferLength': 30,
              'maxMaxBufferLength': 60,
              'maxBufferSize': 30 * 1000 * 1000,
            };
      final config = configMap.jsify() as JSObject;
      if (source.headers.isNotEmpty) {
        final safeHeaders = <String, String>{};
        source.headers.forEach((key, value) {
          final trimmedKey = key.trim();
          if (!_isForbiddenBrowserHeader(trimmedKey)) {
            safeHeaders[trimmedKey] = value;
          }
        });
        if (safeHeaders.isNotEmpty) {
          void xhrSetup(JSObject xhr, JSAny? _) {
            safeHeaders.forEach((key, value) {
              try {
                xhr.callMethod('setRequestHeader'.toJS, key.toJS, value.toJS);
              } catch (_) {}
            });
          }
          config.setProperty('xhrSetup'.toJS, xhrSetup.toJS);
        }
      }
      final hls = _hlsConstructor!.callAsConstructor<JSObject>(config);
      _hlsInstance = hls;

      final eventsObj = _hlsConstructor!.getProperty('Events'.toJS) as JSObject?;
      final manifestEvent =
          (eventsObj?.getProperty('MANIFEST_PARSED'.toJS) as JSString?)?.toDart ??
              'hlsManifestParsed';
      final audioTracksUpdatedEvent =
          (eventsObj?.getProperty('AUDIO_TRACKS_UPDATED'.toJS) as JSString?)
                  ?.toDart ??
              'hlsAudioTracksUpdated';
      final audioTrackSwitchedEvent =
          (eventsObj?.getProperty('AUDIO_TRACK_SWITCHED'.toJS) as JSString?)
                  ?.toDart ??
              'hlsAudioTrackSwitched';
      final errorEvent =
          (eventsObj?.getProperty('ERROR'.toJS) as JSString?)?.toDart ??
              'hlsError';

      void onManifestParsed(JSAny? _, JSAny? _) {
        if (_disposed) return;
        _syncHlsLevels(hls);
        _syncHlsAudioTracks(hls);
        if (_videoTrackDisabled) {
          _applyHlsAudioOnlyMode();
        }
        _syncActiveSubtitleSelection();
        if (_autoPlay) {
          unawaited(video.play().toDart.catchError((_) => null));
        } else if (_snapshot.status == PlayerStatus.loading ||
            _snapshot.status == PlayerStatus.buffering) {
          _emit(
            _snapshot.copyWith(
              status: PlayerStatus.ready,
              clearError: true,
            ),
          );
        }
      }

      void onAudioTracksUpdated(JSAny? _, JSAny? _) {
        if (_disposed) return;
        _syncHlsAudioTracks(hls);
      }

      void onHlsError(JSAny? _, JSAny? rawData) {
        if (_disposed || rawData == null || !rawData.isA<JSObject>()) return;
        final data = rawData as JSObject;
        final isFatal = (data.getProperty('fatal'.toJS) as JSBoolean?)?.toDart ?? false;
        final errType = (data.getProperty('type'.toJS) as JSString?)?.toDart ?? '';
        final details = (data.getProperty('details'.toJS) as JSString?)?.toDart ?? '';

        final rawFrag = data.getProperty('frag'.toJS);
        int? fragSn;
        double? fragEnd;
        if (rawFrag != null && rawFrag.isA<JSObject>()) {
          final frag = rawFrag as JSObject;
          final rawSn = frag.getProperty('sn'.toJS);
          if (rawSn != null && rawSn.isA<JSNumber>()) {
            fragSn = (rawSn as JSNumber).toDartInt;
          }
          final rawEnd = frag.getProperty('end'.toJS);
          if (rawEnd != null && rawEnd.isA<JSNumber>()) {
            final endValue = (rawEnd as JSNumber).toDartDouble;
            if (endValue.isFinite) {
              fragEnd = endValue;
            }
          }
        }

        if (details == 'fragParsingError' && fragSn != null && fragEnd != null) {
          final nextCount = (_fragSkipCounts[fragSn] ?? 0) + 1;
          _fragSkipCounts[fragSn] = nextCount;
          if ((nextCount >= 2 || isFatal) && nextCount <= 3) {
            final skipTarget = fragEnd + 0.25;
            final durSec = video.duration;
            if (skipTarget.isFinite &&
                (!durSec.isFinite || durSec <= 0 || skipTarget < durSec)) {
              if (video.currentTime < fragEnd + 0.2) {
                video.currentTime = skipTarget;
              }
              hls.callMethod('startLoad'.toJS, skipTarget.toJS);
              return;
            }
          }
        }

        if (!isFatal) return;

        if (errType == 'networkError' && !_recoveredNetworkOnce) {
          _cancelRecoveryResetTimer();
          _recoveredNetworkOnce = true;
          hls.callMethod('startLoad'.toJS);
          return;
        }
        if (errType == 'mediaError') {
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          if (_mediaRecoverAttempts < 2 &&
              (nowMs - _lastMediaRecoverAtMs >= 2500 ||
                  _lastMediaRecoverAtMs == 0)) {
            _cancelRecoveryResetTimer();
            _mediaRecoverAttempts += 1;
            _lastMediaRecoverAtMs = nowMs;
            if (_mediaRecoverAttempts == 2) {
              hls.callMethod('swapAudioCodec'.toJS);
            }
            hls.callMethod('recoverMediaError'.toJS);
            return;
          }
        }

        _emit(
          _snapshot.copyWith(
            status: PlayerStatus.error,
            errorMessage:
                'Không thể tải luồng phát video từ máy chủ hiện tại. Vui lòng đổi nguồn hoặc thử lại.',
          ),
        );
      }

      hls.callMethod('on'.toJS, manifestEvent.toJS, onManifestParsed.toJS);
      hls.callMethod(
        'on'.toJS,
        audioTracksUpdatedEvent.toJS,
        onAudioTracksUpdated.toJS,
      );
      hls.callMethod(
        'on'.toJS,
        audioTrackSwitchedEvent.toJS,
        onAudioTracksUpdated.toJS,
      );
      hls.callMethod('on'.toJS, errorEvent.toJS, onHlsError.toJS);
      hls.callMethod('attachMedia'.toJS, video);
      hls.callMethod('loadSource'.toJS, source.uri.toJS);
      return;
    }

    video.src = source.uri;
    if (_autoPlay) {
      unawaited(video.play().toDart.catchError((_) => null));
    }
  }

  @override
  Future<void> play() async {
    _autoPlay = true;
    if (_audioContext != null && _audioContext!.state == 'suspended') {
      try {
        unawaited(_audioContext!.resume().toDart.catchError((_) => null));
      } catch (_) {}
    }
    final video = _videoElement;
    if (video != null) {
      if (_snapshot.volume > 0) {
        video.muted = false;
        video.volume = _snapshot.volume.clamp(0.0, 1.0);
      }
      await video.play().toDart.catchError((_) => null);
    }
  }

  @override
  Future<void> pause() async {
    _autoPlay = false;
    _videoElement?.pause();
  }

  @override
  Future<void> seekTo(Duration position) async {
    final video = _videoElement;
    if (video == null) return;
    final clamped = position < Duration.zero ? Duration.zero : position;
    video.currentTime = clamped.inMilliseconds / 1000.0;
    _emit(_snapshot.copyWith(position: clamped));
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    final safe = speed.clamp(0.25, 3.0);
    _videoElement?.playbackRate = safe;
    _emit(_snapshot.copyWith(playbackSpeed: safe));
  }

  @override
  Future<void> setVolume(double volume) async {
    final safe = volume.clamp(0.0, 1.0);
    final video = _videoElement;
    if (video != null) {
      video.volume = safe;
      video.muted = safe <= 0.0;
    }
    _emit(_snapshot.copyWith(volume: safe));
  }

  @override
  Future<void> setAudioEnhancement(String mode) async {
    final normalized = mode.trim().toLowerCase();
    _audioEnhancementMode = switch (normalized) {
      'loudness' || 'night' || 'boost' => normalized,
      _ => 'normal',
    };
    _applyWebAudioEnhancement();
  }

  void _applyVideoTrackDisabled() {
    final video = _videoElement;
    if (video == null) return;
    if (_videoTrackDisabled) {
      video.style.visibility = 'hidden';
      video.style.opacity = '0';
    } else {
      video.style.visibility = 'visible';
      video.style.opacity = '1';
    }
  }

  int? _findAudioOnlyHlsLevelIndex(JSObject hls) {
    try {
      final levelsAny = hls.getProperty('levels'.toJS);
      if (levelsAny == null || !levelsAny.isA<JSArray>()) return null;
      final levels = levelsAny as JSArray;
      if (levels.length == 0) return null;

      int? bestAudioOnlyIdx;
      int? bestAudioOnlyBitrate;
      int? lowestVideoIdx;
      int? lowestVideoBitrate;
      int? lowestVideoHeight;

      for (var i = 0; i < levels.length; i += 1) {
        final raw = levels[i];
        if (raw == null || !raw.isA<JSObject>()) continue;
        final lvl = raw as JSObject;
        final height =
            (lvl.getProperty('height'.toJS) as JSNumber?)?.toDartInt ?? 0;
        final width =
            (lvl.getProperty('width'.toJS) as JSNumber?)?.toDartInt ?? 0;
        final bitrate =
            (lvl.getProperty('bitrate'.toJS) as JSNumber?)?.toDartInt ?? 0;
        final videoCodec =
            (lvl.getProperty('videoCodec'.toJS) as JSString?)?.toDart.trim();
        final hasVideoCodec = videoCodec != null && videoCodec.isNotEmpty;

        if (height <= 0 && width <= 0 && !hasVideoCodec) {
          final isBetterAudio = bestAudioOnlyIdx == null ||
              (bitrate > 0 &&
                  (bestAudioOnlyBitrate == null ||
                      bestAudioOnlyBitrate <= 0 ||
                      bitrate < bestAudioOnlyBitrate));
          if (isBetterAudio) {
            bestAudioOnlyIdx = i;
            bestAudioOnlyBitrate = bitrate;
          }
          continue;
        }

        final isBetterFallback = lowestVideoIdx == null ||
            (bitrate > 0 && lowestVideoBitrate != null && lowestVideoBitrate > 0
                ? bitrate < lowestVideoBitrate
                : (height > 0 &&
                        lowestVideoHeight != null &&
                        lowestVideoHeight > 0
                    ? height < lowestVideoHeight
                    : (bitrate > 0 &&
                        (lowestVideoBitrate == null ||
                            lowestVideoBitrate <= 0))));
        if (isBetterFallback) {
          lowestVideoIdx = i;
          lowestVideoBitrate = bitrate;
          lowestVideoHeight = height;
        }
      }

      return bestAudioOnlyIdx ?? lowestVideoIdx;
    } catch (_) {
      return null;
    }
  }

  void _applyHlsAudioOnlyMode() {
    final hls = _hlsInstance;
    if (hls == null || _disposed || !_videoTrackDisabled) return;
    final targetIdx = _findAudioOnlyHlsLevelIndex(hls);
    if (targetIdx == null) return;
    try {
      if (!_hlsAudioOnlyApplied) {
        _savedHlsAutoLevelCapping =
            (hls.getProperty('autoLevelCapping'.toJS) as JSNumber?)?.toDartInt ??
                -1;
        _savedQualityIdBeforeAudioOnly ??= _snapshot.selectedQualityId;
      }
      hls.setProperty('autoLevelCapping'.toJS, targetIdx.toJS);
      hls.setProperty('nextLevel'.toJS, targetIdx.toJS);
      _hlsAudioOnlyApplied = true;
    } catch (_) {}
  }

  void _restoreHlsFromAudioOnlyMode() {
    final hls = _hlsInstance;
    final wasApplied = _hlsAudioOnlyApplied;
    final savedCapping = _savedHlsAutoLevelCapping;
    final savedQualityId = _savedQualityIdBeforeAudioOnly;
    _hlsAudioOnlyApplied = false;
    _savedHlsAutoLevelCapping = -1;
    _savedQualityIdBeforeAudioOnly = null;
    if (hls == null) return;
    if (!wasApplied) {
      if (savedQualityId != null) {
        try {
          final restoreLevel = savedQualityId == 'auto'
              ? -1
              : (_qualityLevelIndexById[savedQualityId] ?? -1);
          hls.setProperty('currentLevel'.toJS, restoreLevel.toJS);
        } catch (_) {}
      }
      return;
    }
    try {
      hls.setProperty('autoLevelCapping'.toJS, savedCapping.toJS);
      final targetQuality = savedQualityId ?? _snapshot.selectedQualityId;
      final restoreLevel = targetQuality == 'auto'
          ? -1
          : (_qualityLevelIndexById[targetQuality] ?? -1);
      hls.setProperty('nextLevel'.toJS, restoreLevel.toJS);
      hls.setProperty('currentLevel'.toJS, restoreLevel.toJS);
    } catch (_) {}
  }

  @override
  Future<void> setVideoTrackDisabled(bool disabled) async {
    _videoTrackDisabled = disabled;
    _applyVideoTrackDisabled();
    if (disabled) {
      _applyHlsAudioOnlyMode();
    } else {
      _restoreHlsFromAudioOnlyMode();
    }
  }

  @override
  Future<void> setEqualizerBands(List<double> gainsDb) async {
    _equalizerGainsDb = List<double>.generate(
      _eqFrequenciesHz.length,
      (i) {
        if (i >= gainsDb.length) return 0.0;
        final v = gainsDb[i];
        return v.isFinite ? v.clamp(-12.0, 12.0).toDouble() : 0.0;
      },
      growable: false,
    );
    _applyWebAudioEnhancement();
  }

  @override
  Future<Uint8List?> captureFrame() async {
    final video = _videoElement;
    if (video == null || _disposed || _videoTrackDisabled) return null;
    try {
      final rawW = video.videoWidth;
      final rawH = video.videoHeight;
      if (rawW <= 0 || rawH <= 0) return null;
      const maxDimension = 1920;
      var targetW = rawW;
      var targetH = rawH;
      if (targetW > maxDimension || targetH > maxDimension) {
        final scale = maxDimension / (targetW > targetH ? targetW : targetH);
        targetW = (targetW * scale).round().clamp(1, maxDimension);
        targetH = (targetH * scale).round().clamp(1, maxDimension);
      }
      final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement
        ..width = targetW
        ..height = targetH;
      final rawCtx = canvas.getContext('2d');
      if (rawCtx == null) return null;
      final ctx = rawCtx as web.CanvasRenderingContext2D;
      ctx.drawImage(video, 0, 0, targetW, targetH);
      final dataUrl = canvas.toDataURL('image/png');
      final commaIdx = dataUrl.indexOf(',');
      if (commaIdx < 0 || commaIdx + 1 >= dataUrl.length) return null;
      final bytes = base64Decode(dataUrl.substring(commaIdx + 1));
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  web.HTMLTrackElement _createTrackElement(
    web.HTMLVideoElement video,
    SubtitleTrack sub, {
    required bool isDefault,
  }) {
    final trimmedUrl = sub.url.trim();
    final el = web.document.createElement('track') as web.HTMLTrackElement
      ..kind = 'subtitles'
      ..label = sub.label
      ..srclang = sub.languageCode
      ..src = trimmedUrl
      ..default_ = isDefault;
    el.setAttribute('data-sub-id', sub.id);
    el.setAttribute('data-sub-url', trimmedUrl);

    void onTrackLoad(web.Event _) {
      if (_disposed || _videoElement != video) return;
      _applyDelayToTrackElement(el);
    }

    final loadJs = onTrackLoad.toJS;
    el.addEventListener('load', loadJs);
    _trackLoadCleanups[el] = () => el.removeEventListener('load', loadJs);
    return el;
  }

  void _disableAllTextTracks(web.HTMLVideoElement video) {
    final trackEls = video.querySelectorAll('track');
    for (var i = 0; i < trackEls.length; i += 1) {
      final node = trackEls.item(i);
      if (node == null) continue;
      (node as web.HTMLTrackElement).track.mode = 'disabled';
    }
    final list = video.textTracks;
    for (var i = 0; i < list.length; i += 1) {
      list[i].mode = 'disabled';
    }
  }

  void _syncActiveSubtitleSelection() {
    final video = _videoElement;
    if (video == null) return;
    if (_subtitlesExplicitlyDisabled) {
      _disableAllTextTracks(video);
      return;
    }
    final active = _activeSubtitleTrack;
    if (active != null) {
      unawaited(selectSubtitle(active));
      return;
    }
    final trackEls = video.querySelectorAll('track');
    for (var i = 0; i < trackEls.length; i += 1) {
      final node = trackEls.item(i);
      if (node == null) continue;
      final trackEl = node as web.HTMLTrackElement;
      if (trackEl.default_) {
        trackEl.track.mode = 'showing';
        _applyDelayToTrackElement(trackEl);
      }
    }
  }

  void _applyDelayToTrackElement(web.HTMLTrackElement el) {
    final url = el.getAttribute('data-sub-url') ?? el.src;
    if (url.isEmpty) return;
    final cues = el.track.cues;
    if (cues == null || cues.length == 0) return;

    var originals = _originalCueTimesByTrackUrl[url];
    if (originals == null || originals.length != cues.length) {
      originals = <(double, double)>[
        for (var i = 0; i < cues.length; i += 1)
          (cues[i].startTime, cues[i].endTime),
      ];
      _originalCueTimesByTrackUrl[url] = originals;
    }

    final delay = _subtitleDelaySeconds;
    final lineOffset = -1 - (_subtitleBottomOffset / 24.0).round();
    for (var i = 0; i < cues.length; i += 1) {
      final (origStart, origEnd) = originals[i];
      final shiftedStart = (origStart + delay).clamp(0.0, double.infinity);
      final shiftedEnd = (origEnd + delay).clamp(shiftedStart, double.infinity);
      final cue = cues[i];
      if (delay >= 0) {
        cue.endTime = shiftedEnd;
        cue.startTime = shiftedStart;
      } else {
        cue.startTime = shiftedStart;
        cue.endTime = shiftedEnd;
      }
      try {
        if (_subtitleBottomOffset > 0.5) {
          (cue as JSObject).setProperty('line'.toJS, lineOffset.toJS);
        } else {
          (cue as JSObject).setProperty('line'.toJS, 'auto'.toJS);
        }
      } catch (_) {}
    }
  }

  @override
  Future<void> selectSubtitle(SubtitleTrack? track) async {
    _activeSubtitleTrack = track;
    _subtitlesExplicitlyDisabled = track == null;
    final video = _videoElement;
    if (video == null) return;

    _disableAllTextTracks(video);
    if (track == null) return;

    final trimmedUrl = track.url.trim();
    var matched = false;
    final trackEls = video.querySelectorAll('track');
    for (var i = 0; i < trackEls.length; i += 1) {
      final node = trackEls.item(i);
      if (node == null) continue;
      final trackEl = node as web.HTMLTrackElement;
      final subId = trackEl.getAttribute('data-sub-id') ?? '';
      final subUrl = trackEl.getAttribute('data-sub-url') ?? trackEl.src;
      final isMatch = (subId.isNotEmpty && subId == track.id) ||
          (trimmedUrl.isNotEmpty && subUrl == trimmedUrl) ||
          (subId.isEmpty && trackEl.label == track.label);
      if (isMatch) {
        trackEl.track.mode = 'showing';
        _applyDelayToTrackElement(trackEl);
        matched = true;
        break;
      }
    }

    if (!matched) {
      final list = video.textTracks;
      for (var i = 0; i < list.length; i += 1) {
        final tt = list[i];
        if (tt.label == track.label) {
          tt.mode = 'showing';
          matched = true;
          break;
        }
      }
    }

    if (!matched && trimmedUrl.isNotEmpty) {
      await addExternalSubtitle(track);
    }
  }

  @override
  Future<void> addExternalSubtitle(SubtitleTrack track) async {
    final trimmedUrl = track.url.trim();
    if (trimmedUrl.isEmpty) return;
    _activeSubtitleTrack = track;
    _subtitlesExplicitlyDisabled = false;
    final video = _videoElement;
    if (video == null) return;

    final existingNodes = video.querySelectorAll('track');
    for (var i = 0; i < existingNodes.length; i += 1) {
      final node = existingNodes.item(i);
      if (node == null) continue;
      final trackEl = node as web.HTMLTrackElement;
      final subId = trackEl.getAttribute('data-sub-id') ?? '';
      final subUrl = trackEl.getAttribute('data-sub-url') ?? trackEl.src;
      if ((subId.isNotEmpty && subId == track.id) ||
          trackEl.label == track.label) {
        if (subUrl == trimmedUrl) {
          await selectSubtitle(track);
          return;
        }
        trackEl.track.mode = 'disabled';
        _trackLoadCleanups.remove(trackEl)?.call();
        _originalCueTimesByTrackUrl.remove(subUrl);
        trackEl.remove();
      }
    }

    _disableAllTextTracks(video);
    final el = _createTrackElement(video, track, isDefault: true);
    video.appendChild(el);
    el.track.mode = 'showing';
    _applyDelayToTrackElement(el);
  }

  @override
  Future<void> setSubtitleStyle(SubtitleStyleConfig style) async {
    if (_disposed) return;
    _subtitleBottomOffset = style.bottomOffset.clamp(0.0, 120.0).toDouble();
    final fontSizePx = style.fontSize.clamp(12.0, 48.0).round();
    final rgbHex = (style.colorHex & 0x00FFFFFF)
        .toRadixString(16)
        .padLeft(6, '0')
        .toUpperCase();
    final bgRgb = style.backgroundColorHex & 0x00FFFFFF;
    final bgR = (bgRgb >> 16) & 0xFF;
    final bgG = (bgRgb >> 8) & 0xFF;
    final bgB = bgRgb & 0xFF;
    final opacity = style.backgroundOpacity.clamp(0.0, 1.0).toStringAsFixed(2);
    final weight = style.fontWeight.value;
    final fontFamilyCss = switch (style.fontFamily.trim().toLowerCase()) {
      'serif' => 'Georgia, serif',
      'rounded' => 'ui-rounded, sans-serif',
      'mono' => 'monospace',
      _ => 'BeVietnamPro, sans-serif',
    };
    final normalizedEdge = style.edgeStyle.trim().toLowerCase();
    final effectiveEdge = (!style.outlineEnabled && normalizedEdge == 'outline')
        ? 'none'
        : switch (normalizedEdge) {
            'none' || 'shadow' || 'outline' || 'raised' => normalizedEdge,
            _ => style.outlineEnabled ? 'outline' : 'none',
          };
    final (textShadow, webkitStroke) = switch (effectiveEdge) {
      'none' => ('none', '0 transparent'),
      'shadow' => ('2px 2px 4px rgba(0, 0, 0, 0.9)', '0 transparent'),
      'raised' => (
        '-1px -1px 0 rgba(255, 255, 255, 0.45), 1px 2px 3px rgba(0, 0, 0, 0.9)',
        '0 transparent',
      ),
      _ => (
        '-1px -1px 0 #000, 1px -1px 0 #000, -1px 1px 0 #000, 1px 1px 0 #000, 0 2px 4px rgba(0, 0, 0, 0.85)',
        '0.6px #000',
      ),
    };
    final css = '''
#$_containerId video::cue {
  font-family: $fontFamilyCss;
  font-size: ${fontSizePx}px;
  font-weight: $weight;
  color: #$rgbHex;
  background-color: rgba($bgR, $bgG, $bgB, $opacity);
  text-shadow: $textShadow;
  -webkit-text-stroke: $webkitStroke;
}
''';
    try {
      var styleEl = web.document.getElementById(_cueStyleElementId)
          as web.HTMLStyleElement?;
      if (styleEl == null) {
        styleEl = web.document.createElement('style') as web.HTMLStyleElement
          ..id = _cueStyleElementId;
        web.document.head?.appendChild(styleEl);
      }
      styleEl.textContent = css;
    } catch (_) {}

    final video = _videoElement;
    if (video != null) {
      final trackEls = video.querySelectorAll('track');
      for (var i = 0; i < trackEls.length; i += 1) {
        final node = trackEls.item(i);
        if (node == null) continue;
        _applyDelayToTrackElement(node as web.HTMLTrackElement);
      }
    }
  }

  @override
  Future<void> setSubtitleDelay(double delaySeconds) async {
    _subtitleDelaySeconds = delaySeconds.clamp(-10.0, 10.0).toDouble();
    final video = _videoElement;
    if (video == null) return;
    final trackEls = video.querySelectorAll('track');
    for (var i = 0; i < trackEls.length; i += 1) {
      final node = trackEls.item(i);
      if (node == null) continue;
      _applyDelayToTrackElement(node as web.HTMLTrackElement);
    }
  }

  @override
  Future<void> selectVideoQuality(String qualityId) async {
    if (_videoTrackDisabled) {
      _savedQualityIdBeforeAudioOnly = qualityId;
      _emit(_snapshot.copyWith(selectedQualityId: qualityId));
      return;
    }
    final hls = _hlsInstance;
    if (hls != null) {
      if (qualityId == 'auto') {
        hls.setProperty('currentLevel'.toJS, (-1).toJS);
      } else {
        final idx = _qualityLevelIndexById[qualityId];
        if (idx != null) {
          hls.setProperty('currentLevel'.toJS, idx.toJS);
        }
      }
    }
    _emit(_snapshot.copyWith(selectedQualityId: qualityId));
  }

  @override
  Future<void> selectAudioTrack(String trackId) async {
    final hls = _hlsInstance;
    final idx = _audioTrackIndexById[trackId];
    if (hls != null && idx != null) {
      hls.setProperty('audioTrack'.toJS, idx.toJS);
    }
    _emit(_snapshot.copyWith(selectedAudioTrackId: trackId));
  }

  @override
  Future<void> setFitMode(VideoFitMode mode) async {
    _fitMode = mode.boxFit;
    if (_aspectRatioPreset == 'default') {
      _videoElement?.style.objectFit = _mapFitToCss(mode.boxFit);
    }
  }

  void _applyWebAspectRatioPreset() {
    final video = _videoElement;
    if (video == null) return;
    switch (_aspectRatioPreset) {
      case '16:9':
        video.style.width = '100%';
        video.style.height = '100%';
        video.style.aspectRatio = '16 / 9';
        video.style.objectFit = 'fill';
      case '4:3':
        video.style.width = '100%';
        video.style.height = '100%';
        video.style.aspectRatio = '4 / 3';
        video.style.objectFit = 'fill';
      case '21:9':
        video.style.width = '100%';
        video.style.height = '100%';
        video.style.aspectRatio = '21 / 9';
        video.style.objectFit = 'fill';
      case 'zoom':
        video.style.width = '100%';
        video.style.height = '100%';
        video.style.aspectRatio = '';
        video.style.objectFit = 'cover';
      case 'default':
      default:
        video.style.width = '100%';
        video.style.height = '100%';
        video.style.aspectRatio = '';
        video.style.objectFit = _mapFitToCss(_fitMode);
    }
  }

  @override
  Future<void> setAspectRatioPreset(String preset) async {
    final normalized = preset.trim().toLowerCase();
    _aspectRatioPreset = switch (normalized) {
      '16:9' || '4:3' || '21:9' || 'zoom' => normalized,
      _ => 'default',
    };
    _applyWebAspectRatioPreset();
  }

  @override
  Future<PlaybackStats?> getPlaybackStats() async {
    final video = _videoElement;
    if (video == null || _disposed) return null;

    final width = video.videoWidth;
    final height = video.videoHeight;
    var bufferedAheadMs = 0;
    try {
      final currentTime = video.currentTime;
      final ranges = video.buffered;
      for (var i = 0; i < ranges.length; i += 1) {
        final start = ranges.start(i);
        final end = ranges.end(i);
        if (currentTime >= start - 0.1 && currentTime <= end + 0.1) {
          bufferedAheadMs = ((end - currentTime) * 1000).round().clamp(0, 1 << 30);
          break;
        }
      }
      if (bufferedAheadMs == 0 && ranges.length > 0) {
        final end = ranges.end(ranges.length - 1);
        if (end.isFinite && currentTime.isFinite && end > currentTime) {
          bufferedAheadMs = ((end - currentTime) * 1000).round().clamp(0, 1 << 30);
        }
      }
    } catch (_) {}

    var droppedFrames = 0;
    try {
      final rawQuality =
          (video as JSObject).callMethod('getVideoPlaybackQuality'.toJS);
      if (rawQuality != null && rawQuality.isA<JSObject>()) {
        final qualityObj = rawQuality as JSObject;
        droppedFrames =
            (qualityObj.getProperty('droppedVideoFrames'.toJS) as JSNumber?)
                    ?.toDartInt ??
                0;
      }
    } catch (_) {}

    String? videoCodec;
    String? audioCodec;
    var bitrateBps = 0;
    var fps = 0.0;
    final hls = _hlsInstance;
    if (hls != null) {
      try {
        final currentLevel =
            (hls.getProperty('currentLevel'.toJS) as JSNumber?)?.toDartInt ?? -1;
        final loadLevel =
            (hls.getProperty('loadLevel'.toJS) as JSNumber?)?.toDartInt ?? -1;
        final levelIdx = currentLevel >= 0 ? currentLevel : loadLevel;
        final levelsAny = hls.getProperty('levels'.toJS);
        if (levelIdx >= 0 && levelsAny != null && levelsAny.isA<JSArray>()) {
          final levels = levelsAny as JSArray;
          if (levelIdx < levels.length) {
            final rawLvl = levels[levelIdx];
            if (rawLvl != null && rawLvl.isA<JSObject>()) {
              final lvl = rawLvl as JSObject;
              bitrateBps =
                  (lvl.getProperty('bitrate'.toJS) as JSNumber?)?.toDartInt ?? 0;
              videoCodec =
                  (lvl.getProperty('videoCodec'.toJS) as JSString?)?.toDart;
              audioCodec =
                  (lvl.getProperty('audioCodec'.toJS) as JSString?)?.toDart;
              final frameRate =
                  (lvl.getProperty('frameRate'.toJS) as JSNumber?)
                      ?.toDartDouble;
              if (frameRate != null && frameRate.isFinite && frameRate > 0) {
                fps = frameRate;
              }
            }
          }
        }
      } catch (_) {}
    }

    return PlaybackStats(
      width: width,
      height: height,
      videoCodec: videoCodec,
      audioCodec: audioCodec,
      bitrateBps: bitrateBps,
      bufferedAheadMs: bufferedAheadMs,
      droppedFrames: droppedFrames,
      fps: fps,
    );
  }

  @override
  Future<void> stepFrame({required bool forward}) async {
    final video = _videoElement;
    if (video == null || _disposed) return;
    if (!video.paused) {
      _autoPlay = false;
      video.pause();
    }
    final current = video.currentTime.isFinite ? video.currentTime : 0.0;
    final step = forward ? (1.0 / 24.0) : -(1.0 / 24.0);
    final dur = video.duration;
    final maxSec = (dur.isFinite && dur > 0) ? dur : double.infinity;
    final nextSec = (current + step).clamp(0.0, maxSec).toDouble();
    video.currentTime = nextSec;
    _emit(
      _snapshot.copyWith(
        position: Duration(milliseconds: (nextSec * 1000).round()),
      ),
    );
  }

  double? _aspectRatioValueForPreset() => switch (_aspectRatioPreset) {
        '16:9' => 16 / 9,
        '4:3' => 4 / 3,
        '21:9' => 21 / 9,
        _ => null,
      };

  @override
  Widget buildVideoView({
    Key? key,
    BoxFit fit = BoxFit.contain,
    SubtitleStyleConfig? subtitleStyle,
  }) {
    if (_aspectRatioPreset == 'default') {
      final cssFit = _mapFitToCss(fit);
      if (_videoElement != null && _videoElement!.style.objectFit != cssFit) {
        _videoElement!.style.objectFit = cssFit;
      }
    }
    if (_viewType == null) {
      return const SizedBox.expand();
    }
    final view = HtmlElementView(
      key: key,
      viewType: _viewType!,
    );
    final ratio = _aspectRatioValueForPreset();
    if (ratio != null) {
      return Center(
        child: AspectRatio(
          aspectRatio: ratio,
          child: view,
        ),
      );
    }
    return view;
  }

  @override
  Future<void> setPrimary(bool isPrimary) async {}

  @override
  Future<void> dispose() async {
    _disposed = true;
    _loadEpoch += 1;
    _stopPositionTicker();
    _cancelRecoveryResetTimer();
    _clearMediaElements();
    _teardownAudioGraph();
    try {
      web.document.getElementById(_cueStyleElementId)?.remove();
    } catch (_) {}
    _container = null;
    await _snapshotController.close();
  }
}
