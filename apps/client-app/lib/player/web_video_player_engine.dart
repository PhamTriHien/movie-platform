import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import '../domain/models/title_models.dart';
import 'app_player_engine.dart';

@JS('Hls')
external JSFunction? get _hlsConstructor;

@JS('Hls.isSupported')
external bool _hlsIsSupported();

class WebVideoPlayerEngine implements AppPlayerEngine {
  static int _viewSeq = 0;

  final StreamController<PlayerSnapshot> _snapshotController =
      StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  bool _disposed = false;

  String? _viewType;
  web.HTMLDivElement? _container;
  web.HTMLVideoElement? _videoElement;
  web.HTMLIFrameElement? _iframeElement;
  JSObject? _hlsInstance;
  final Map<String, int> _qualityLevelIndexById = {};
  final Map<String, int> _audioTrackIndexById = {};
  final List<void Function()> _listenerCleanups = [];
  Timer? _positionTicker;
  bool _recoveredNetworkOnce = false;
  bool _recoveredMediaOnce = false;
  bool _seekedInitial = false;
  Duration _pendingInitialPosition = Duration.zero;
  BoxFit _fitMode = BoxFit.contain;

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
    if (_container != null) return;
    _viewSeq += 1;
    final viewType = 'movie-web-player-$_viewSeq';
    _viewType = viewType;

    final container = web.document.createElement('div') as web.HTMLDivElement
      ..style.width = '100%'
      ..style.height = '100%'
      ..style.position = 'relative'
      ..style.backgroundColor = '#000000'
      ..style.overflow = 'hidden'
      ..style.pointerEvents = 'none';
    _container = container;

    ui_web.platformViewRegistry.registerViewFactory(
      viewType,
      (int viewId) => container,
    );
  }

  void _startPositionTicker(web.HTMLVideoElement video) {
    _positionTicker?.cancel();
    _positionTicker = Timer.periodic(const Duration(milliseconds: 60), (_) {
      if (_disposed || _videoElement != video || video.paused || video.ended) {
        return;
      }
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

  void _clearMediaElements() {
    _stopPositionTicker();
    for (final cleanup in _listenerCleanups) {
      cleanup();
    }
    _listenerCleanups.clear();
    _qualityLevelIndexById.clear();
    _audioTrackIndexById.clear();
    _recoveredNetworkOnce = false;
    _recoveredMediaOnce = false;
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
      final list = video.textTracks;
      for (var i = 0; i < list.length; i += 1) {
        final tt = list[i];
        if (tt.mode == 'showing') {
          tt.mode = 'showing';
        }
      }
      _emit(
        _snapshot.copyWith(
          duration: dur,
          status: video.paused ? PlayerStatus.ready : PlayerStatus.playing,
          clearError: true,
        ),
      );
      unawaited(video.play().toDart.catchError((_) => null));
    });

    on('playing', (_) {
      if (_disposed) return;
      _emit(_snapshot.copyWith(status: PlayerStatus.playing, clearError: true));
      _startPositionTicker(video);
    });

    on('pause', (_) {
      if (_disposed) return;
      _stopPositionTicker();
      if (!video.ended) {
        _emit(_snapshot.copyWith(status: PlayerStatus.paused));
      }
    });

    on('waiting', (_) {
      if (_disposed) return;
      _stopPositionTicker();
      _emit(_snapshot.copyWith(status: PlayerStatus.buffering));
    });

    on('ended', (_) {
      if (_disposed) return;
      _stopPositionTicker();
      _emit(_snapshot.copyWith(status: PlayerStatus.completed));
    });

    on('timeupdate', (_) {
      if (_disposed) return;
      final posSec = video.currentTime;
      final durSec = video.duration;
      Duration buffered = _snapshot.bufferedPosition;
      try {
        final ranges = video.buffered;
        if (ranges.length > 0) {
          final endSec = ranges.end(ranges.length - 1);
          if (endSec.isFinite) {
            buffered = Duration(milliseconds: (endSec * 1000).round());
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

    _clearMediaElements();
    _pendingInitialPosition = source.initialPosition;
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

    final video = web.document.createElement('video') as web.HTMLVideoElement
      ..style.width = '100%'
      ..style.height = '100%'
      ..style.objectFit = _mapFitToCss(_fitMode)
      ..style.pointerEvents = 'none'
      ..controls = false
      ..autoplay = true
      ..playsInline = true
      ..preload = 'auto'
      ..crossOrigin = 'anonymous';
    video.playbackRate = _snapshot.playbackSpeed;
    video.volume = _snapshot.volume;
    video.muted = _snapshot.volume <= 0;

    for (final sub in source.subtitles) {
      if (sub.url.trim().isEmpty) continue;
      final track = web.document.createElement('track') as web.HTMLTrackElement
        ..kind = 'subtitles'
        ..label = sub.label
        ..srclang = sub.languageCode
        ..src = sub.url
        ..default_ = sub.isDefault;
      video.appendChild(track);
    }

    _videoElement = video;
    _attachVideoDomListeners(video);
    container.appendChild(video);

    final bool shouldUseHlsJs = streamType != 'mp4' &&
        _hlsConstructor != null &&
        _hlsIsSupported();

    if (shouldUseHlsJs) {
      final config = <String, Object?>{
        'enableWorker': true,
        'lowLatencyMode': false,
      }.jsify();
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
        unawaited(video.play().toDart.catchError((_) => null));
      }

      void onAudioTracksUpdated(JSAny? _, JSAny? _) {
        if (_disposed) return;
        _syncHlsAudioTracks(hls);
      }

      void onHlsError(JSAny? _, JSAny? rawData) {
        if (_disposed || rawData == null || !rawData.isA<JSObject>()) return;
        final data = rawData as JSObject;
        final isFatal = (data.getProperty('fatal'.toJS) as JSBoolean?)?.toDart ?? false;
        if (!isFatal) return;

        final errType = (data.getProperty('type'.toJS) as JSString?)?.toDart ?? '';
        if (errType == 'networkError' && !_recoveredNetworkOnce) {
          _recoveredNetworkOnce = true;
          hls.callMethod('startLoad'.toJS);
          return;
        }
        if (errType == 'mediaError' && !_recoveredMediaOnce) {
          _recoveredMediaOnce = true;
          hls.callMethod('recoverMediaError'.toJS);
          return;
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
    unawaited(video.play().toDart.catchError((_) => null));
  }

  @override
  Future<void> play() async {
    final video = _videoElement;
    if (video != null) {
      await video.play().toDart.catchError((_) => null);
    }
  }

  @override
  Future<void> pause() async {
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
  Future<void> selectSubtitle(SubtitleTrack? track) async {
    final video = _videoElement;
    if (video == null) return;
    final list = video.textTracks;
    if (track == null) {
      for (var i = 0; i < list.length; i += 1) {
        list[i].mode = 'disabled';
      }
      return;
    }

    var matched = false;
    for (var i = 0; i < list.length; i += 1) {
      final tt = list[i];
      if (tt.label == track.label) {
        tt.mode = 'showing';
        matched = true;
      } else {
        tt.mode = 'disabled';
      }
    }
    if (!matched && track.url.trim().isNotEmpty) {
      await addExternalSubtitle(track);
    }
  }

  @override
  Future<void> addExternalSubtitle(SubtitleTrack track) async {
    final video = _videoElement;
    final trimmedUrl = track.url.trim();
    if (video == null || trimmedUrl.isEmpty) return;
    final existingNodes = video.querySelectorAll('track');
    for (var i = 0; i < existingNodes.length; i += 1) {
      final node = existingNodes.item(i);
      if (node == null) continue;
      final trackEl = node as web.HTMLTrackElement;
      if (trackEl.label == track.label) {
        if (trackEl.src == trimmedUrl) {
          await selectSubtitle(track);
          return;
        }
        trackEl.remove();
      }
    }
    final el = web.document.createElement('track') as web.HTMLTrackElement
      ..kind = 'subtitles'
      ..label = track.label
      ..srclang = track.languageCode
      ..src = trimmedUrl
      ..default_ = true;
    video.appendChild(el);
    await selectSubtitle(track);
  }

  @override
  Future<void> setSubtitleStyle(SubtitleStyleConfig style) async {
    final fontSizePx = style.fontSize.clamp(12.0, 48.0).round();
    final rgbHex = (style.colorHex & 0x00FFFFFF)
        .toRadixString(16)
        .padLeft(6, '0')
        .toUpperCase();
    final opacity = style.backgroundOpacity.clamp(0.0, 1.0).toStringAsFixed(2);
    final css = '''
video::cue {
  font-size: ${fontSizePx}px;
  color: #$rgbHex;
  background-color: rgba(0, 0, 0, $opacity);
}
''';
    try {
      var styleEl =
          web.document.getElementById('mp-web-cue-style') as web.HTMLStyleElement?;
      if (styleEl == null) {
        styleEl = web.document.createElement('style') as web.HTMLStyleElement
          ..id = 'mp-web-cue-style';
        web.document.head?.appendChild(styleEl);
      }
      styleEl.textContent = css;
    } catch (_) {}
  }

  @override
  Future<void> setSubtitleDelay(double delaySeconds) async {}

  @override
  Future<void> selectVideoQuality(String qualityId) async {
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
    _videoElement?.style.objectFit = _mapFitToCss(mode.boxFit);
  }

  @override
  Widget buildVideoView({
    Key? key,
    BoxFit fit = BoxFit.contain,
    SubtitleStyleConfig? subtitleStyle,
  }) {
    final cssFit = _mapFitToCss(fit);
    if (_videoElement != null && _videoElement!.style.objectFit != cssFit) {
      _videoElement!.style.objectFit = cssFit;
    }
    if (_viewType == null) {
      return const SizedBox.expand();
    }
    return HtmlElementView(
      key: key,
      viewType: _viewType!,
    );
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _stopPositionTicker();
    _clearMediaElements();
    _container = null;
    await _snapshotController.close();
  }
}
