import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:media_kit_video/media_kit_video.dart' as mkv;

import '../domain/models/title_models.dart';
import 'app_player_engine.dart';

class DesktopMpvPlayerEngine implements AppPlayerEngine {
  static bool _mediaKitInitialized = false;
  static const List<int> _eqFrequenciesHz = [60, 230, 910, 3600, 14000];
  static const Duration _eqApplyMinInterval = Duration(milliseconds: 90);

  mk.Player? _player;
  mkv.VideoController? _videoController;
  Future<void>? _initFuture;
  final _snapshotController = StreamController<PlayerSnapshot>.broadcast();
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  PlayerSnapshot _snapshot = const PlayerSnapshot();
  List<mk.VideoTrack> _videoTracks = const [];
  List<mk.AudioTrack> _audioTracks = const [];
  VideoFitMode _fitMode = VideoFitMode.contain;
  String _aspectRatioPreset = 'default';
  SubtitleStyleConfig _subtitleStyle = const SubtitleStyleConfig();
  double _subtitleDelaySeconds = 0.0;
  String _audioEnhancementMode = 'normal';
  List<double> _equalizerGainsDb = const [0.0, 0.0, 0.0, 0.0, 0.0];
  Timer? _eqDebounceTimer;
  DateTime? _lastEqAppliedAt;
  bool _videoTrackDisabled = false;
  String? _pendingVideoQualityId;
  bool _disposed = false;

  bool get _hasActiveEqualizer =>
      _equalizerGainsDb.any((g) => g.abs() >= 0.05);
  int _loadEpoch = 0;
  int _pendingInitialSeekEpoch = 0;
  bool _loadOpenCompleted = false;
  Duration? _pendingInitialSeek;
  SubtitleTrack? _pendingSubtitleTrack;
  int _subtitleOpSeq = 0;
  String? _activeExternalSubUrl;
  PlayerBufferProfile _activeBufferProfile = PlayerBufferProfile.standard;

  @override
  PlayerSnapshot get currentSnapshot => _snapshot;

  @override
  Stream<PlayerSnapshot> get snapshotStream => _snapshotController.stream;

  @override
  Future<void> initialize() {
    if (_disposed || _player != null) return Future<void>.value();
    final existing = _initFuture;
    if (existing != null) return existing;
    final future = _initializeInternal();
    _initFuture = future;
    return future.whenComplete(() {
      if (identical(_initFuture, future)) {
        _initFuture = null;
      }
    });
  }

  Future<void> _initializeInternal() async {
    if (_disposed || _player != null) return;
    if (!_mediaKitInitialized) {
      mk.MediaKit.ensureInitialized();
      _mediaKitInitialized = true;
    }

    final player = mk.Player();
    try {
      final platform = player.platform;
      if (platform is mk.NativePlayer) {
        await platform.setProperty('audio-pitch-correction', 'yes');
        await platform.setProperty('audio-channels', 'stereo');
        await platform.setProperty('audio-buffer', '0.2');
        await platform.setProperty('demuxer-max-bytes', '32MiB');
        await platform.setProperty('demuxer-max-back-bytes', '12MiB');
        await platform.setProperty('cache-secs', '30');
      }
      if (_disposed) {
        await player.dispose();
        return;
      }
      final controller = mkv.VideoController(player);
      _player = player;
      _videoController = controller;
    } catch (_) {
      await player.dispose();
      rethrow;
    }

    if (_audioEnhancementMode != 'normal' || _hasActiveEqualizer) {
      _lastEqAppliedAt = DateTime.now();
      await _applyAudioFilterChain();
    }
    if (_videoTrackDisabled) {
      await _applyVideoTrackDisabled();
    }
    if (_subtitleStyle != const SubtitleStyleConfig()) {
      await _applyMpvSubtitleStyle();
    }
    if (_aspectRatioPreset != 'default') {
      await _applyAspectRatioPreset();
    }

    _subscriptions.addAll([
      player.stream.playing.listen((playing) {
        if (playing) {
          _emit(_snapshot.copyWith(status: PlayerStatus.playing, clearError: true));
          _activatePendingSubtitle();
        } else if (_snapshot.status == PlayerStatus.playing) {
          _emit(_snapshot.copyWith(status: PlayerStatus.paused));
        }
      }),
      player.stream.buffering.listen((buffering) {
        if (buffering) {
          _emit(_snapshot.copyWith(status: PlayerStatus.buffering));
        } else if (player.state.playing) {
          _emit(_snapshot.copyWith(status: PlayerStatus.playing));
        } else if (_snapshot.status == PlayerStatus.buffering ||
            _snapshot.status == PlayerStatus.loading) {
          _emit(_snapshot.copyWith(status: PlayerStatus.ready));
        }
      }),
      player.stream.completed.listen((completed) {
        if (completed) {
          _emit(_snapshot.copyWith(status: PlayerStatus.completed));
        }
      }),
      player.stream.position.listen((position) {
        _emit(_snapshot.copyWith(position: position));
      }),
      player.stream.duration.listen((duration) {
        _emit(_snapshot.copyWith(duration: duration));
        if (duration > Duration.zero) {
          _activatePendingSubtitle();
        }
        final initialSeek = _pendingInitialSeek;
        if (_loadOpenCompleted &&
            initialSeek != null &&
            _pendingInitialSeekEpoch == _loadEpoch &&
            initialSeek > Duration.zero &&
            duration > Duration.zero) {
          _pendingInitialSeek = null;
          _pendingInitialSeekEpoch = 0;
          if (player.state.position <
              initialSeek - const Duration(seconds: 2)) {
            player.seek(initialSeek);
          }
        }
      }),
      player.stream.buffer.listen((buffered) {
        _emit(_snapshot.copyWith(bufferedPosition: buffered));
      }),
      player.stream.rate.listen((rate) {
        _emit(_snapshot.copyWith(playbackSpeed: rate));
      }),
      player.stream.volume.listen((vol) {
        _emit(_snapshot.copyWith(volume: (vol / 100.0).clamp(0.0, 1.0)));
      }),
      player.stream.tracks.listen((tracks) {
        _onTracksChanged(tracks);
      }),
      player.stream.track.listen((track) {
        _onActiveTrackChanged(track);
      }),
      player.stream.error.listen((error) {
        if (error.isNotEmpty) {
          _emit(_snapshot.copyWith(
            status: PlayerStatus.error,
            errorMessage: error,
          ));
        }
      }),
    ]);
  }

  void _onTracksChanged(mk.Tracks tracks) {
    final valid = tracks.video
        .where(
          (t) =>
              t.id != 'no' &&
              t.id != 'auto' &&
              t.h != null &&
              t.h! > 0,
        )
        .toList(growable: false);

    final bestByHeight = <int, mk.VideoTrack>{};
    for (final track in valid) {
      final h = track.h!;
      final existing = bestByHeight[h];
      if (existing == null ||
          (track.bitrate ?? 0) > (existing.bitrate ?? 0)) {
        bestByHeight[h] = track;
      }
    }

    final sortedTracks = bestByHeight.values.toList(growable: false)
      ..sort((a, b) => (b.h ?? 0).compareTo(a.h ?? 0));
    _videoTracks = sortedTracks;

    final options = <VideoQualityOption>[
      const VideoQualityOption(id: 'auto', label: 'Tự động'),
      for (final t in sortedTracks)
        VideoQualityOption(
          id: t.id,
          label: '${t.h}p',
          height: t.h,
          bitrate: t.bitrate,
        ),
    ];

    final activeStillExists =
        options.any((opt) => opt.id == _snapshot.selectedQualityId);

    final validAudio = tracks.audio
        .where((t) => t.id != 'no' && t.id != 'auto')
        .toList(growable: false);
    final seenAudioIds = <String>{};
    final uniqueAudio = <mk.AudioTrack>[];
    for (final t in validAudio) {
      if (seenAudioIds.add(t.id)) {
        uniqueAudio.add(t);
      }
    }
    _audioTracks = uniqueAudio;

    final audioOptions = <AudioTrackOption>[
      for (var i = 0; i < uniqueAudio.length; i += 1)
        AudioTrackOption(
          id: uniqueAudio[i].id,
          label: _formatAudioTrackLabel(uniqueAudio[i], i),
          language: uniqueAudio[i].language,
        ),
    ];

    final activeAudioId = _player?.state.track.audio.id;
    final resolvedAudioId = audioOptions.any(
      (a) => a.id == _snapshot.selectedAudioTrackId,
    )
        ? _snapshot.selectedAudioTrackId
        : (audioOptions.any((a) => a.id == activeAudioId)
            ? activeAudioId
            : (audioOptions.isNotEmpty ? audioOptions.first.id : null));

    _emit(
      _snapshot.copyWith(
        videoQualities: options,
        selectedQualityId:
            activeStillExists ? _snapshot.selectedQualityId : 'auto',
        audioTracks: audioOptions,
        selectedAudioTrackId: resolvedAudioId,
        clearAudioTrack: audioOptions.isEmpty,
      ),
    );
  }

  String _formatAudioTrackLabel(mk.AudioTrack track, int index) {
    final title = track.title?.trim();
    final lang = track.language?.trim();
    if (title != null && title.isNotEmpty && lang != null && lang.isNotEmpty) {
      return '$title (${lang.toUpperCase()})';
    }
    if (title != null && title.isNotEmpty) {
      return title;
    }
    if (lang != null && lang.isNotEmpty) {
      return lang.toUpperCase();
    }
    return 'Âm thanh ${index + 1}';
  }

  void _onActiveTrackChanged(mk.Track track) {
    final activeId = track.video.id;
    final hasOption =
        _snapshot.videoQualities.any((opt) => opt.id == activeId);
    final nextId = _videoTrackDisabled
        ? (_pendingVideoQualityId ?? _snapshot.selectedQualityId)
        : (hasOption ? activeId : 'auto');

    final activeAudioId = track.audio.id;
    final hasAudioOption =
        _snapshot.audioTracks.any((opt) => opt.id == activeAudioId);
    final nextAudioId =
        hasAudioOption ? activeAudioId : _snapshot.selectedAudioTrackId;

    if (nextId != _snapshot.selectedQualityId ||
        nextAudioId != _snapshot.selectedAudioTrackId) {
      _emit(
        _snapshot.copyWith(
          selectedQualityId: nextId,
          selectedAudioTrackId: nextAudioId,
        ),
      );
    }
  }

  @override
  Future<void> load(PlayerMediaSource source) async {
    await initialize();
    if (_disposed) return;
    final player = _player;
    if (player == null) return;

    _videoTracks = const [];
    _audioTracks = const [];
    _pendingVideoQualityId = null;
    _emit(_snapshot.copyWith(
      status: PlayerStatus.loading,
      position: Duration.zero,
      duration: Duration.zero,
      videoQualities: const [],
      selectedQualityId: 'auto',
      audioTracks: const [],
      clearAudioTrack: true,
      clearError: true,
    ));

    final loadEpoch = ++_loadEpoch;
    _loadOpenCompleted = false;
    _pendingInitialSeek = null;
    _pendingInitialSeekEpoch = 0;
    _subtitleOpSeq += 1;
    _activeExternalSubUrl = null;
    _pendingSubtitleTrack = source.subtitles.cast<SubtitleTrack?>().firstWhere(
          (s) => s?.isDefault ?? false,
          orElse: () => null,
        );
    _subtitleDelaySeconds = 0.0;
    if (player.platform is mk.NativePlayer) {
      final platform = player.platform as mk.NativePlayer;
      await platform.setProperty('sub-delay', '0');
      if (_disposed || loadEpoch != _loadEpoch) return;
      if (source.bufferProfile != _activeBufferProfile) {
        if (source.bufferProfile == PlayerBufferProfile.shorts) {
          await platform.setProperty('demuxer-max-bytes', '8MiB');
          await platform.setProperty('demuxer-max-back-bytes', '1MiB');
          await platform.setProperty('cache-secs', '10');
        } else {
          await platform.setProperty('demuxer-max-bytes', '32MiB');
          await platform.setProperty('demuxer-max-back-bytes', '12MiB');
          await platform.setProperty('cache-secs', '30');
        }
        if (_disposed || loadEpoch != _loadEpoch) return;
        _activeBufferProfile = source.bufferProfile;
      }
    }

    if (_videoTrackDisabled) {
      await _applyVideoTrackDisabled();
      if (_disposed || loadEpoch != _loadEpoch) return;
    }

    if (source.bufferProfile == PlayerBufferProfile.shorts &&
        !source.autoPlay) {
      await player.setVolume(0);
      if (_disposed || loadEpoch != _loadEpoch) return;
    }

    final initialSeek = source.initialPosition > Duration.zero
        ? source.initialPosition
        : null;
    await player.open(
      mk.Media(
        source.uri,
        httpHeaders: source.headers.isEmpty ? null : source.headers,
        start: initialSeek,
      ),
      play: source.autoPlay,
    );
    if (_disposed || loadEpoch != _loadEpoch) return;
    if (_videoTrackDisabled) {
      await _applyVideoTrackDisabled();
      if (_disposed || loadEpoch != _loadEpoch) return;
    }
    _loadOpenCompleted = true;
    if (initialSeek != null) {
      _pendingInitialSeek = initialSeek;
      _pendingInitialSeekEpoch = loadEpoch;
    }
  }

  @override
  Future<void> play() async {
    await _player?.play();
  }

  @override
  Future<void> pause() async {
    await _player?.pause();
  }

  @override
  Future<void> seekTo(Duration position) async {
    _pendingInitialSeek = null;
    _pendingInitialSeekEpoch = 0;
    await _player?.seek(position);
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    await _player?.setRate(speed);
  }

  @override
  Future<void> setVolume(double volume) async {
    final normalized = volume.clamp(0.0, 1.0);
    await _player?.setVolume(normalized * 100.0);
    _emit(_snapshot.copyWith(volume: normalized));
  }

  @override
  Future<void> setAudioEnhancement(String mode) async {
    final normalized = mode.trim().toLowerCase();
    _audioEnhancementMode = switch (normalized) {
      'loudness' || 'night' || 'boost' => normalized,
      _ => 'normal',
    };
    _eqDebounceTimer?.cancel();
    _eqDebounceTimer = null;
    _lastEqAppliedAt = DateTime.now();
    await _applyAudioFilterChain();
  }

  @override
  Future<void> setVideoTrackDisabled(bool disabled) async {
    _videoTrackDisabled = disabled;
    if (disabled) {
      await _applyVideoTrackDisabled();
      return;
    }
    final pendingQuality = _pendingVideoQualityId;
    _pendingVideoQualityId = null;
    final player = _player;
    if (player == null || _disposed) return;
    if (pendingQuality != null && pendingQuality != 'auto') {
      final match = _videoTracks.cast<mk.VideoTrack?>().firstWhere(
            (t) => t?.id == pendingQuality,
            orElse: () => null,
          );
      if (match != null) {
        await player.setVideoTrack(match);
        _emit(_snapshot.copyWith(selectedQualityId: match.id));
        return;
      }
    }
    await _applyVideoTrackDisabled();
    if (_disposed || _videoTrackDisabled) return;
    await player.setVideoTrack(mk.VideoTrack.auto());
    _emit(_snapshot.copyWith(selectedQualityId: 'auto'));
  }

  Future<void> _applyVideoTrackDisabled() async {
    final player = _player;
    if (player == null || _disposed) return;
    final platform = player.platform;
    if (platform is! mk.NativePlayer) return;
    try {
      await platform.setProperty('vid', _videoTrackDisabled ? 'no' : 'auto');
    } catch (_) {}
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
    if (_disposed || _player == null) return;

    final isResetToFlat = !_hasActiveEqualizer;
    final now = DateTime.now();
    final lastApplied = _lastEqAppliedAt;
    final canApplyImmediately = isResetToFlat ||
        (_eqDebounceTimer == null &&
            (lastApplied == null ||
                now.difference(lastApplied) >= _eqApplyMinInterval));
    if (canApplyImmediately) {
      _eqDebounceTimer?.cancel();
      _eqDebounceTimer = null;
      _lastEqAppliedAt = now;
      await _applyAudioFilterChain();
      return;
    }

    _eqDebounceTimer?.cancel();
    _eqDebounceTimer = Timer(_eqApplyMinInterval, () {
      _eqDebounceTimer = null;
      if (_disposed) return;
      _lastEqAppliedAt = DateTime.now();
      unawaited(_applyAudioFilterChain());
    });
  }

  Future<void> _applyAudioFilterChain() async {
    final player = _player;
    if (player == null || _disposed) return;
    final platform = player.platform;
    if (platform is! mk.NativePlayer) return;
    final filters = <String>[];
    switch (_audioEnhancementMode) {
      case 'loudness':
        filters.add('loudnorm=I=-16:TP=-1.5:LRA=11');
      case 'night':
        filters.add('dynaudnorm=f=150:g=15');
      case 'boost':
        filters.add('volume=6dB');
      case 'normal':
      default:
        break;
    }
    for (var i = 0; i < _eqFrequenciesHz.length; i += 1) {
      final gain = i < _equalizerGainsDb.length ? _equalizerGainsDb[i] : 0.0;
      if (gain.abs() >= 0.05) {
        filters.add(
          'equalizer=f=${_eqFrequenciesHz[i]}:t=q:w=1.2:g=${gain.toStringAsFixed(1)}',
        );
      }
    }
    try {
      await platform.setProperty('af', filters.join(','));
    } catch (_) {}
  }

  @override
  Future<Uint8List?> captureFrame() async {
    final player = _player;
    if (player == null || _disposed) return null;
    try {
      return await player.screenshot(format: 'image/png');
    } catch (_) {
      return null;
    }
  }

  String _normalizeSubtitleUri(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return trimmed;
    if (trimmed.startsWith('http://') ||
        trimmed.startsWith('https://') ||
        trimmed.startsWith('file://')) {
      return trimmed;
    }
    return Uri.file(trimmed).toString();
  }

  void _activatePendingSubtitle() {
    final pendingSub = _pendingSubtitleTrack;
    if (pendingSub == null || _disposed) return;
    _pendingSubtitleTrack = null;
    unawaited(selectSubtitle(pendingSub));
  }

  bool _hasRevisionQuery(String url) {
    final uri = Uri.tryParse(url);
    return uri != null && uri.queryParameters.containsKey('rev');
  }

  @override
  Future<void> selectSubtitle(SubtitleTrack? track) async {
    final player = _player;
    if (player == null) return;
    _pendingSubtitleTrack = null;
    final seq = ++_subtitleOpSeq;

    if (track == null) {
      _activeExternalSubUrl = null;
      await player.setSubtitleTrack(mk.SubtitleTrack.no());
      return;
    }

    final normalizedUrl = _normalizeSubtitleUri(track.url);
    if (_activeExternalSubUrl != null &&
        (_hasRevisionQuery(normalizedUrl) ||
            _activeExternalSubUrl != normalizedUrl)) {
      await player.setSubtitleTrack(mk.SubtitleTrack.no());
      if (_disposed || seq != _subtitleOpSeq) return;
    }

    _activeExternalSubUrl = normalizedUrl;
    await player.setSubtitleTrack(
      mk.SubtitleTrack.uri(
        normalizedUrl,
        title: track.label,
        language: track.languageCode,
      ),
    );
  }

  @override
  Future<void> addExternalSubtitle(SubtitleTrack track) async {
    await selectSubtitle(track);
  }

  String _resolveEffectiveEdgeStyle(SubtitleStyleConfig style) {
    final normalized = style.edgeStyle.trim().toLowerCase();
    if (!style.outlineEnabled && normalized == 'outline') {
      return 'none';
    }
    return switch (normalized) {
      'none' || 'shadow' || 'outline' || 'raised' => normalized,
      _ => style.outlineEnabled ? 'outline' : 'none',
    };
  }

  Future<void> _applyMpvSubtitleStyle() async {
    final player = _player;
    if (player == null || _disposed) return;
    final platform = player.platform;
    if (platform is! mk.NativePlayer) return;
    final style = _subtitleStyle;
    final subFont = switch (style.fontFamily.trim().toLowerCase()) {
      'serif' => 'Georgia',
      'rounded' => 'Arial Rounded MT Bold',
      'mono' => 'monospace',
      _ => 'sans-serif',
    };
    final effectiveEdge = _resolveEffectiveEdgeStyle(style);
    final (borderSize, shadowOffset) = switch (effectiveEdge) {
      'none' => ('0', '0'),
      'shadow' => ('0', '2.5'),
      'raised' => ('1.5', '2.0'),
      _ => ('3.0', '1.0'),
    };
    final alphaHex = (style.backgroundOpacity.clamp(0.0, 1.0) * 255.0)
        .round()
        .clamp(0, 255)
        .toRadixString(16)
        .padLeft(2, '0')
        .toUpperCase();
    final rgbHex = (style.backgroundColorHex & 0x00FFFFFF)
        .toRadixString(16)
        .padLeft(6, '0')
        .toUpperCase();
    try {
      await platform.setProperty('sub-font', subFont);
      await platform.setProperty('sub-border-size', borderSize);
      await platform.setProperty('sub-shadow-offset', shadowOffset);
      await platform.setProperty('sub-back-color', '#$alphaHex$rgbHex');
    } catch (_) {}
  }

  @override
  Future<void> setSubtitleStyle(SubtitleStyleConfig style) async {
    _subtitleStyle = style;
    await _applyMpvSubtitleStyle();
  }

  @override
  Future<void> setSubtitleDelay(double delaySeconds) async {
    final clamped = delaySeconds.clamp(-10.0, 10.0).toDouble();
    _subtitleDelaySeconds = clamped;
    final platform = _player?.platform;
    if (platform is mk.NativePlayer) {
      await platform.setProperty(
        'sub-delay',
        _subtitleDelaySeconds.toStringAsFixed(2),
      );
    }
  }

  @override
  Future<void> selectVideoQuality(String qualityId) async {
    if (_videoTrackDisabled) {
      _pendingVideoQualityId = qualityId;
      _emit(_snapshot.copyWith(selectedQualityId: qualityId));
      return;
    }
    final player = _player;
    if (player == null) return;

    if (qualityId == 'auto') {
      _pendingVideoQualityId = null;
      await player.setVideoTrack(mk.VideoTrack.auto());
      _emit(_snapshot.copyWith(selectedQualityId: 'auto'));
      return;
    }

    final match = _videoTracks.cast<mk.VideoTrack?>().firstWhere(
          (t) => t?.id == qualityId,
          orElse: () => null,
        );
    if (match == null) return;
    _pendingVideoQualityId = null;
    await player.setVideoTrack(match);
    _emit(_snapshot.copyWith(selectedQualityId: match.id));
  }

  @override
  Future<void> selectAudioTrack(String trackId) async {
    final player = _player;
    if (player == null) return;
    final match = _audioTracks.cast<mk.AudioTrack?>().firstWhere(
          (t) => t?.id == trackId,
          orElse: () => null,
        );
    if (match == null) return;
    await player.setAudioTrack(match);
    _emit(_snapshot.copyWith(selectedAudioTrackId: match.id));
  }

  @override
  Future<void> setFitMode(VideoFitMode mode) async {
    _fitMode = mode;
  }

  Future<void> _applyAspectRatioPreset() async {
    final player = _player;
    if (player == null || _disposed) return;
    final platform = player.platform;
    if (platform is! mk.NativePlayer) return;
    try {
      switch (_aspectRatioPreset) {
        case '16:9':
        case '4:3':
        case '21:9':
          await platform.setProperty('panscan', '0.0');
          await platform.setProperty('video-aspect-override', _aspectRatioPreset);
        case 'zoom':
          await platform.setProperty('video-aspect-override', '-1');
          await platform.setProperty('panscan', '1.0');
        case 'default':
        default:
          await platform.setProperty('panscan', '0.0');
          await platform.setProperty('video-aspect-override', '-1');
      }
    } catch (_) {}
  }

  @override
  Future<void> setAspectRatioPreset(String preset) async {
    final normalized = preset.trim().toLowerCase();
    _aspectRatioPreset = switch (normalized) {
      '16:9' || '4:3' || '21:9' || 'zoom' => normalized,
      _ => 'default',
    };
    if (_aspectRatioPreset == 'zoom') {
      _fitMode = VideoFitMode.cover;
    } else if (_aspectRatioPreset == 'default') {
      _fitMode = VideoFitMode.contain;
    }
    await _applyAspectRatioPreset();
  }

  Future<String?> _readMpvProperty(mk.NativePlayer platform, String key) async {
    try {
      final raw = await platform.getProperty(key);
      final trimmed = raw.trim();
      return trimmed.isNotEmpty ? trimmed : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<PlaybackStats?> getPlaybackStats() async {
    final player = _player;
    if (player == null || _disposed) return null;
    final platform = player.platform;
    if (platform is! mk.NativePlayer) return null;
    final values = await Future.wait<String?>([
      _readMpvProperty(platform, 'width'),
      _readMpvProperty(platform, 'height'),
      _readMpvProperty(platform, 'video-codec'),
      _readMpvProperty(platform, 'audio-codec'),
      _readMpvProperty(platform, 'video-bitrate'),
      _readMpvProperty(platform, 'audio-bitrate'),
      _readMpvProperty(platform, 'demuxer-cache-duration'),
      _readMpvProperty(platform, 'frame-drop-count'),
      _readMpvProperty(platform, 'estimated-vf-fps'),
      _readMpvProperty(platform, 'container-fps'),
    ]);
    int parseInt(String? s) => double.tryParse(s ?? '')?.round() ?? 0;
    double parseDouble(String? s) => double.tryParse(s ?? '') ?? 0.0;

    final width = parseInt(values[0]);
    final height = parseInt(values[1]);
    final videoBitrate = parseInt(values[4]);
    final audioBitrate = parseInt(values[5]);
    final cacheSeconds = parseDouble(values[6]);
    final droppedFrames = parseInt(values[7]);
    final vfFps = parseDouble(values[8]);
    final containerFps = parseDouble(values[9]);

    return PlaybackStats(
      width: width > 0 ? width : 0,
      height: height > 0 ? height : 0,
      videoCodec: values[2],
      audioCodec: values[3],
      bitrateBps: (videoBitrate > 0 ? videoBitrate : 0) +
          (audioBitrate > 0 ? audioBitrate : 0),
      bufferedAheadMs: cacheSeconds > 0 ? (cacheSeconds * 1000).round() : 0,
      droppedFrames: droppedFrames > 0 ? droppedFrames : 0,
      fps: vfFps > 0 ? vfFps : (containerFps > 0 ? containerFps : 0.0),
    );
  }

  @override
  Future<void> stepFrame({required bool forward}) async {
    final player = _player;
    if (player == null || _disposed) return;
    final platform = player.platform;
    if (platform is mk.NativePlayer) {
      try {
        await platform.command([forward ? 'frame-step' : 'frame-back-step']);
        return;
      } catch (_) {}
    }
    if (_snapshot.isPlaying) {
      await player.pause();
    }
    final nextMs = (_snapshot.position.inMilliseconds + (forward ? 42 : -42))
        .clamp(
          0,
          _snapshot.duration > Duration.zero
              ? _snapshot.duration.inMilliseconds
              : 1 << 30,
        );
    await player.seek(Duration(milliseconds: nextMs));
  }

  @override
  Widget buildVideoView({
    Key? key,
    BoxFit fit = BoxFit.contain,
    SubtitleStyleConfig? subtitleStyle,
  }) {
    final controller = _videoController;
    final player = _player;
    if (controller == null || player == null) {
      return const ColoredBox(color: Colors.black);
    }
    final activeStyle = subtitleStyle ?? _subtitleStyle;
    final effectiveFit = _aspectRatioPreset == 'zoom'
        ? BoxFit.cover
        : (fit != BoxFit.contain ? fit : _fitMode.boxFit);
    return Stack(
      fit: StackFit.expand,
      children: [
        mkv.Video(
          key: key,
          controller: controller,
          fit: effectiveFit,
          controls: mkv.NoVideoControls,
          fill: Colors.black,
          subtitleViewConfiguration: const mkv.SubtitleViewConfiguration(
            visible: false,
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: _MpvSubtitleOverlay(
              player: player,
              style: activeStyle,
            ),
          ),
        ),
      ],
    );
  }

  @override
  Future<void> setPrimary(bool isPrimary) async {}

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _loadEpoch += 1;
    _loadOpenCompleted = false;
    _pendingInitialSeek = null;
    _pendingInitialSeekEpoch = 0;
    _subtitleOpSeq += 1;
    _pendingSubtitleTrack = null;
    _pendingVideoQualityId = null;
    _eqDebounceTimer?.cancel();
    _eqDebounceTimer = null;
    final pendingInit = _initFuture;
    _initFuture = null;
    if (pendingInit != null) {
      try {
        await pendingInit;
      } catch (_) {}
    }
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();
    await _player?.dispose();
    _player = null;
    _videoController = null;
    await _snapshotController.close();
  }

  void _emit(PlayerSnapshot next) {
    if (_disposed) return;
    _snapshot = next;
    _snapshotController.add(next);
  }
}

class _MpvSubtitleOverlay extends StatelessWidget {
  const _MpvSubtitleOverlay({
    required this.player,
    required this.style,
  });

  final mk.Player player;
  final SubtitleStyleConfig style;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<String>>(
      stream: player.stream.subtitle,
      initialData: player.state.subtitle,
      builder: (context, snapshot) {
        final rawLines = snapshot.data ?? const <String>[];
        final text = rawLines
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty)
            .join('\n');
        if (text.isEmpty) {
          return const SizedBox.shrink();
        }
        final bottomPadding = 24.0 + style.bottomOffset.clamp(0.0, 120.0);
        final bgOpacity = style.backgroundOpacity.clamp(0.0, 1.0);
        final bgBaseColor = Color(0xFF000000 | (style.backgroundColorHex & 0x00FFFFFF));
        final (fontFamily, fontFallback) = switch (style.fontFamily.trim().toLowerCase()) {
          'serif' => ('Georgia', const <String>['Times New Roman', 'serif']),
          'rounded' => ('BeVietnamPro', const <String>['ui-rounded', 'Segoe UI', 'sans-serif']),
          'mono' => ('Consolas', const <String>['Courier New', 'monospace']),
          _ => ('BeVietnamPro', const <String>['sans-serif']),
        };
        final normalizedEdge = style.edgeStyle.trim().toLowerCase();
        final effectiveEdge = (!style.outlineEnabled && normalizedEdge == 'outline')
            ? 'none'
            : switch (normalizedEdge) {
                'none' || 'shadow' || 'outline' || 'raised' => normalizedEdge,
                _ => style.outlineEnabled ? 'outline' : 'none',
              };
        final baseStyle = TextStyle(
          height: 1.38,
          fontSize: style.fontSize.clamp(12.0, 48.0),
          fontWeight: style.fontWeight,
          fontFamily: fontFamily,
          fontFamilyFallback: fontFallback,
        );

        final Widget textWidget = switch (effectiveEdge) {
          'none' => Text(
              text,
              textAlign: TextAlign.center,
              style: baseStyle.copyWith(
                color: Color(style.colorHex),
              ),
            ),
          'shadow' => Text(
              text,
              textAlign: TextAlign.center,
              style: baseStyle.copyWith(
                color: Color(style.colorHex),
                shadows: const [
                  Shadow(
                    color: Color(0xE6000000),
                    offset: Offset(1.5, 2.0),
                    blurRadius: 4.0,
                  ),
                ],
              ),
            ),
          'raised' => Text(
              text,
              textAlign: TextAlign.center,
              style: baseStyle.copyWith(
                color: Color(style.colorHex),
                shadows: const [
                  Shadow(
                    color: Color(0x73FFFFFF),
                    offset: Offset(-0.8, -0.8),
                    blurRadius: 0.5,
                  ),
                  Shadow(
                    color: Color(0xE6000000),
                    offset: Offset(1.5, 2.0),
                    blurRadius: 2.5,
                  ),
                ],
              ),
            ),
          _ => Stack(
              alignment: Alignment.center,
              children: [
                Text(
                  text,
                  textAlign: TextAlign.center,
                  style: baseStyle.copyWith(
                    foreground: Paint()
                      ..style = PaintingStyle.stroke
                      ..strokeWidth = 3.2
                      ..strokeJoin = StrokeJoin.round
                      ..color = const Color(0xEB000000),
                  ),
                ),
                Text(
                  text,
                  textAlign: TextAlign.center,
                  style: baseStyle.copyWith(
                    color: Color(style.colorHex),
                    shadows: const [
                      Shadow(
                        color: Color(0xCC000000),
                        offset: Offset(0, 1.5),
                        blurRadius: 3.5,
                      ),
                    ],
                  ),
                ),
              ],
            ),
        };

        return Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: EdgeInsets.fromLTRB(24, 12, 24, bottomPadding),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: bgOpacity > 0.005
                    ? bgBaseColor.withValues(alpha: bgOpacity)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Padding(
                padding: bgOpacity > 0.005
                    ? const EdgeInsets.symmetric(horizontal: 10, vertical: 4)
                    : EdgeInsets.zero,
                child: textWidget,
              ),
            ),
          ),
        );
      },
    );
  }
}
