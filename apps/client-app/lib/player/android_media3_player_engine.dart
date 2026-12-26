import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../domain/models/title_models.dart';
import 'app_player_engine.dart';

class AndroidMedia3PlayerEngine implements AppPlayerEngine {
  AndroidMedia3PlayerEngine({
    String bufferProfile = 'default',
    this._isPrimary = true,
  }) : _bufferProfile =
            PlayerBufferProfile.fromWireValue(bufferProfile).wireValue;

  static const String _viewType = 'com.movieplatform/media3_player_view';
  static const String _methodChannelPrefix = 'com.movieplatform/media3_player_';
  static const String _eventChannelPrefix =
      'com.movieplatform/media3_player_events_';

  final _snapshotController = StreamController<PlayerSnapshot>.broadcast();
  int? _viewId;
  MethodChannel? _methodChannel;
  EventChannel? _eventChannel;
  StreamSubscription<dynamic>? _eventSubscription;
  Future<void>? _pendingFlush;
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  String _bufferProfile;
  bool _isPrimary;
  bool _disposed = false;

  PlayerMediaSource? _pendingLoad;
  bool? _pendingPlayAfterLoad;
  Duration? _pendingSeekAfterLoad;
  double? _pendingVolume;
  double? _pendingSpeed;
  String? _pendingAudioEnhancementMode;
  bool? _pendingVideoTrackDisabled;
  List<double>? _pendingEqGainsDb;
  bool _hasPendingSelectSubtitle = false;
  SubtitleTrack? _pendingSelectSubtitle;
  bool _pendingSelectSubtitleResetDelay = false;
  SubtitleTrack? _pendingExternalSubtitle;
  bool _pendingExternalSubtitleResetDelay = false;
  SubtitleStyleConfig? _pendingSubtitleStyle;
  double? _pendingSubtitleDelaySeconds;
  String? _pendingVideoQualityId;
  String? _pendingAudioTrackId;
  VideoFitMode? _pendingFitMode;
  String? _pendingAspectRatioPreset;
  bool? _pendingSetPrimary;

  PlayerMediaSource? _lastLoadedSource;
  double? _lastVolume;
  double? _lastPlaybackSpeed;
  bool _hasLastSubtitleSelection = false;
  SubtitleTrack? _lastSubtitleTrack;
  bool _lastSubtitleWasExternal = false;
  int? _lastSubtitleDelayMs;
  SubtitleStyleConfig? _lastSubtitleStyle;
  String? _lastAudioEnhancement;
  bool? _lastVideoTrackDisabled;
  List<double>? _lastEqGainsDb;
  String? _lastAspectRatioPreset;
  VideoFitMode? _lastFitMode;
  bool _aspectPresetAppliedLast = false;
  String? _lastVideoQualityId;
  String? _lastAudioTrackId;
  bool _lastDesiredPlaying = false;
  bool _hasReceivedNativePosition = false;

  bool get _hasCachedState =>
      _lastLoadedSource != null ||
      _lastSubtitleStyle != null ||
      _lastAudioEnhancement != null ||
      _lastVideoTrackDisabled != null ||
      _lastEqGainsDb != null ||
      _lastAspectRatioPreset != null ||
      _lastFitMode != null ||
      _lastVolume != null ||
      _lastPlaybackSpeed != null;

  bool get _hasPendingCommands =>
      _pendingLoad != null ||
      _pendingPlayAfterLoad != null ||
      _pendingSeekAfterLoad != null ||
      _pendingVolume != null ||
      _pendingSpeed != null ||
      _pendingAudioEnhancementMode != null ||
      _pendingVideoTrackDisabled != null ||
      _pendingEqGainsDb != null ||
      _hasPendingSelectSubtitle ||
      _pendingExternalSubtitle != null ||
      _pendingSubtitleStyle != null ||
      _pendingSubtitleDelaySeconds != null ||
      _pendingVideoQualityId != null ||
      _pendingAudioTrackId != null ||
      _pendingFitMode != null ||
      _pendingAspectRatioPreset != null ||
      _pendingSetPrimary != null;

  @override
  PlayerSnapshot get currentSnapshot => _snapshot;

  @override
  Stream<PlayerSnapshot> get snapshotStream => _snapshotController.stream;

  int? get boundViewId => _viewId;

  @visibleForTesting
  Future<void> flushForTesting() => _pendingFlush ?? Future<void>.value();

  @override
  Future<void> initialize() async {
    final eventChannel = _eventChannel;
    final viewId = _viewId;
    if (eventChannel != null && viewId != null && _eventSubscription == null) {
      await _bindEventStream(eventChannel, viewId);
    }
  }

  @visibleForTesting
  void onPlatformViewCreated(int viewId) {
    if (_disposed) return;
    if (_viewId == viewId && _methodChannel != null) return;

    final hadPreviousView = _viewId != null;
    final shouldRehydrate =
        hadPreviousView && !_hasPendingCommands && _hasCachedState;

    _viewId = viewId;
    final methodChannel = MethodChannel('$_methodChannelPrefix$viewId');
    final eventChannel = EventChannel('$_eventChannelPrefix$viewId');
    _methodChannel = methodChannel;
    _eventChannel = eventChannel;

    unawaited(_bindEventStream(eventChannel, viewId));
    final flushFuture = shouldRehydrate
        ? _rehydrateView(methodChannel, viewId)
        : _flushPendingCommands(methodChannel, viewId);
    _pendingFlush = flushFuture;
    unawaited(
      flushFuture.whenComplete(() {
        if (identical(_pendingFlush, flushFuture)) {
          _pendingFlush = null;
        }
      }),
    );
  }

  Future<void> _bindEventStream(
    EventChannel eventChannel,
    int expectedViewId,
  ) async {
    final prevSub = _eventSubscription;
    _eventSubscription = null;
    if (prevSub != null) {
      await prevSub.cancel();
    }
    if (_disposed || _viewId != expectedViewId) return;
    _eventSubscription = eventChannel.receiveBroadcastStream().listen(
      _onNativeEvent,
      onError: (Object error) {
        _emit(
          _snapshot.copyWith(
            status: PlayerStatus.error,
            errorMessage: error.toString(),
          ),
        );
      },
    );
  }

  Future<MethodChannel?> _readyChannel() async {
    while (true) {
      final pendingFlush = _pendingFlush;
      if (pendingFlush == null) break;
      try {
        await pendingFlush;
      } catch (_) {}
      if (_disposed) return null;
      if (identical(_pendingFlush, pendingFlush)) break;
    }
    if (_disposed) return null;
    return _methodChannel;
  }

  Future<void> _flushPendingCommands(
    MethodChannel channel,
    int expectedViewId,
  ) async {
    final pendingSetPrimary = _pendingSetPrimary;
    final pendingSubtitleStyle = _pendingSubtitleStyle;
    final pendingAudioEnhancementMode = _pendingAudioEnhancementMode;
    final pendingVideoTrackDisabled = _pendingVideoTrackDisabled;
    final pendingEqGainsDb = _pendingEqGainsDb;
    final pendingAspectRatioPreset = _pendingAspectRatioPreset;
    final pendingFitMode = _pendingFitMode;
    final pendingVolume = _pendingVolume;
    final pendingSpeed = _pendingSpeed;
    final pendingLoad = _pendingLoad;
    final pendingPlayAfterLoad = _pendingPlayAfterLoad;
    final pendingSeekAfterLoad = _pendingSeekAfterLoad;
    final pendingExternalSubtitle = _pendingExternalSubtitle;
    final pendingExternalSubtitleResetDelay =
        _pendingExternalSubtitleResetDelay;
    final hasPendingSelectSubtitle = _hasPendingSelectSubtitle;
    final pendingSelectSubtitle = _pendingSelectSubtitle;
    final pendingSelectSubtitleResetDelay = _pendingSelectSubtitleResetDelay;
    final pendingSubtitleDelaySeconds = _pendingSubtitleDelaySeconds;
    final pendingVideoQualityId = _pendingVideoQualityId;
    final pendingAudioTrackId = _pendingAudioTrackId;

    _clearPendingQueue();

    bool stale() => _disposed || _viewId != expectedViewId;

    if (pendingSetPrimary != null) {
      if (stale()) return;
      await channel.invokeMethod<void>('setPrimary', {
        'isPrimary': pendingSetPrimary,
      });
    }
    if (pendingSubtitleStyle != null) {
      if (stale()) return;
      await _invokeSubtitleStyle(channel, pendingSubtitleStyle);
    }
    if (pendingAudioEnhancementMode != null) {
      if (stale()) return;
      await _invokeAudioEnhancement(channel, pendingAudioEnhancementMode);
    }
    if (pendingVideoTrackDisabled != null) {
      if (stale()) return;
      await _invokeVideoTrackDisabled(channel, pendingVideoTrackDisabled);
    }
    if (pendingEqGainsDb != null) {
      if (stale()) return;
      await _invokeEqualizerBands(channel, pendingEqGainsDb);
    }
    if (pendingAspectRatioPreset != null) {
      if (stale()) return;
      await _invokeAspectRatioPreset(channel, pendingAspectRatioPreset);
    }
    if (pendingFitMode != null) {
      if (stale()) return;
      await channel.invokeMethod<void>('setResizeMode', {
        'mode': pendingFitMode.name,
      });
    }
    if (pendingVolume != null) {
      if (stale()) return;
      await channel.invokeMethod<void>('setVolume', {
        'volume': pendingVolume,
      });
    }
    if (pendingSpeed != null) {
      if (stale()) return;
      await channel.invokeMethod<void>('setSpeed', {
        'speed': pendingSpeed,
      });
    }
    if (pendingLoad != null) {
      if (stale()) return;
      await _invokeLoad(
        channel,
        pendingLoad,
        autoPlayOverride: pendingPlayAfterLoad,
      );
    } else if (pendingPlayAfterLoad != null) {
      if (stale()) return;
      await channel.invokeMethod<void>(pendingPlayAfterLoad ? 'play' : 'pause');
    }
    if (pendingSeekAfterLoad != null) {
      if (stale()) return;
      await channel.invokeMethod<void>('seekTo', {
        'positionMs': pendingSeekAfterLoad.inMilliseconds,
      });
    }
    if (pendingExternalSubtitle != null) {
      if (stale()) return;
      await _invokeAddExternalSubtitle(
        channel,
        pendingExternalSubtitle,
        resetDelay: pendingExternalSubtitleResetDelay,
      );
    }
    if (hasPendingSelectSubtitle) {
      if (stale()) return;
      await _invokeSelectSubtitle(
        channel,
        pendingSelectSubtitle,
        resetDelay: pendingSelectSubtitleResetDelay,
      );
    }
    if (pendingSubtitleDelaySeconds != null) {
      if (stale()) return;
      await _invokeSubtitleDelay(channel, pendingSubtitleDelaySeconds);
    }
    if (pendingVideoQualityId != null) {
      if (stale()) return;
      await _invokeSelectVideoQuality(channel, pendingVideoQualityId);
    }
    if (pendingAudioTrackId != null) {
      if (stale()) return;
      await channel.invokeMethod<void>('selectAudioTrack', {
        'trackId': pendingAudioTrackId,
      });
    }
  }

  Future<void> _safeRehydrateStep(
    int expectedViewId,
    Future<void> Function() action,
  ) async {
    if (_disposed || _viewId != expectedViewId) return;
    try {
      await action();
    } catch (_) {}
  }

  Future<void> _rehydrateView(
    MethodChannel channel,
    int expectedViewId,
  ) async {
    bool stale() => _disposed || _viewId != expectedViewId;

    final subtitleStyle = _lastSubtitleStyle;
    if (subtitleStyle != null) {
      await _safeRehydrateStep(
        expectedViewId,
        () => _invokeSubtitleStyle(channel, subtitleStyle),
      );
    }
    final audioEnhancement = _lastAudioEnhancement;
    if (audioEnhancement != null) {
      await _safeRehydrateStep(
        expectedViewId,
        () => _invokeAudioEnhancement(channel, audioEnhancement),
      );
    }
    final videoTrackDisabled = _lastVideoTrackDisabled;
    if (videoTrackDisabled != null) {
      await _safeRehydrateStep(
        expectedViewId,
        () => _invokeVideoTrackDisabled(channel, videoTrackDisabled),
      );
    }
    final eqGainsDb = _lastEqGainsDb;
    if (eqGainsDb != null) {
      await _safeRehydrateStep(
        expectedViewId,
        () => _invokeEqualizerBands(channel, eqGainsDb),
      );
    }
    if (_aspectPresetAppliedLast) {
      final fitMode = _lastFitMode;
      if (fitMode != null) {
        await _safeRehydrateStep(
          expectedViewId,
          () => channel.invokeMethod<void>('setResizeMode', {
            'mode': fitMode.name,
          }),
        );
      }
      final aspectPreset = _lastAspectRatioPreset;
      if (aspectPreset != null) {
        await _safeRehydrateStep(
          expectedViewId,
          () => _invokeAspectRatioPreset(channel, aspectPreset),
        );
      }
    } else {
      final aspectPreset = _lastAspectRatioPreset;
      if (aspectPreset != null) {
        await _safeRehydrateStep(
          expectedViewId,
          () => _invokeAspectRatioPreset(channel, aspectPreset),
        );
      }
      final fitMode = _lastFitMode;
      if (fitMode != null) {
        await _safeRehydrateStep(
          expectedViewId,
          () => channel.invokeMethod<void>('setResizeMode', {
            'mode': fitMode.name,
          }),
        );
      }
    }
    final volume = _lastVolume;
    if (volume != null) {
      await _safeRehydrateStep(
        expectedViewId,
        () => channel.invokeMethod<void>('setVolume', {
          'volume': volume,
        }),
      );
    }
    final playbackSpeed = _lastPlaybackSpeed;
    if (playbackSpeed != null) {
      await _safeRehydrateStep(
        expectedViewId,
        () => channel.invokeMethod<void>('setSpeed', {
          'speed': playbackSpeed,
        }),
      );
    }

    final source = _lastLoadedSource;
    if (source == null || stale()) return;
    final resumePosition = _hasReceivedNativePosition ||
            _snapshot.position > Duration.zero
        ? _snapshot.position
        : source.initialPosition;
    final rehydratedSource = source.copyWith(
      initialPosition: resumePosition,
      autoPlay: _lastDesiredPlaying,
    );
    await _safeRehydrateStep(
      expectedViewId,
      () => _invokeLoad(channel, rehydratedSource),
    );

    if (_hasLastSubtitleSelection) {
      final subtitleTrack = _lastSubtitleTrack;
      if (_lastSubtitleWasExternal && subtitleTrack != null) {
        await _safeRehydrateStep(
          expectedViewId,
          () => _invokeAddExternalSubtitle(
            channel,
            subtitleTrack,
            resetDelay: false,
          ),
        );
      } else {
        await _safeRehydrateStep(
          expectedViewId,
          () => _invokeSelectSubtitle(
            channel,
            subtitleTrack,
            resetDelay: false,
          ),
        );
      }
    }
    final delayMs = _lastSubtitleDelayMs;
    if (delayMs != null && delayMs != 0) {
      await _safeRehydrateStep(
        expectedViewId,
        () => _invokeSubtitleDelay(channel, delayMs / 1000.0),
      );
    }
    final videoQualityId = _lastVideoQualityId;
    if (videoQualityId != null && videoQualityId != 'auto') {
      await _safeRehydrateStep(
        expectedViewId,
        () => _invokeSelectVideoQuality(channel, videoQualityId),
      );
    }
    final audioTrackId = _lastAudioTrackId;
    if (audioTrackId != null) {
      await _safeRehydrateStep(
        expectedViewId,
        () => channel.invokeMethod<void>('selectAudioTrack', {
          'trackId': audioTrackId,
        }),
      );
    }
  }

  void _clearPendingQueue() {
    _pendingLoad = null;
    _pendingPlayAfterLoad = null;
    _pendingSeekAfterLoad = null;
    _pendingVolume = null;
    _pendingSpeed = null;
    _pendingAudioEnhancementMode = null;
    _pendingVideoTrackDisabled = null;
    _pendingEqGainsDb = null;
    _hasPendingSelectSubtitle = false;
    _pendingSelectSubtitle = null;
    _pendingSelectSubtitleResetDelay = false;
    _pendingExternalSubtitle = null;
    _pendingExternalSubtitleResetDelay = false;
    _pendingSubtitleStyle = null;
    _pendingSubtitleDelaySeconds = null;
    _pendingVideoQualityId = null;
    _pendingAudioTrackId = null;
    _pendingFitMode = null;
    _pendingAspectRatioPreset = null;
    _pendingSetPrimary = null;
  }

  Future<void> _invokeLoad(
    MethodChannel channel,
    PlayerMediaSource source, {
    bool? autoPlayOverride,
  }) async {
    await channel.invokeMethod<void>('load', {
      'uri': source.uri,
      'streamType': source.streamType,
      'headers': source.headers,
      'drmLicenseUrl': source.drmLicenseUrl,
      'drmToken': source.drmToken,
      'isOffline': source.isOffline,
      'offlineKeySetId': source.offlineKeySetId,
      'initialPositionMs': source.initialPosition.inMilliseconds,
      'subtitles':
          source.subtitles.map((s) => s.toJson()).toList(growable: false),
      'title': source.title,
      'subtitle': source.subtitle,
      'artworkUrl': source.artworkUrl,
      'autoPlay': autoPlayOverride ?? source.autoPlay,
      'bufferProfile': source.bufferProfile.wireValue,
    });
  }

  Future<void> _invokeAudioEnhancement(
    MethodChannel channel,
    String safeMode,
  ) async {
    await channel.invokeMethod<void>('setAudioEnhancement', {
      'mode': safeMode,
      'boostPercent': safeMode == 'boost' ? 150 : 100,
    });
  }

  Future<void> _invokeVideoTrackDisabled(
    MethodChannel channel,
    bool disabled,
  ) async {
    await channel.invokeMethod<bool>('setVideoTrackDisabled', {
      'disabled': disabled,
    });
  }

  List<double> _normalizeEqGains(List<double> gainsDb) {
    if (gainsDb.isEmpty) return const <double>[];
    return List<double>.unmodifiable(
      gainsDb.map(
        (v) => v.isFinite ? v.clamp(-12.0, 12.0).toDouble() : 0.0,
      ),
    );
  }

  Future<void> _invokeEqualizerBands(
    MethodChannel channel,
    List<double> gainsDb,
  ) async {
    await channel.invokeMethod<bool>('setEqualizerBands', {
      'gainsDb': gainsDb,
    });
  }

  Future<void> _invokeSelectSubtitle(
    MethodChannel channel,
    SubtitleTrack? track, {
    bool resetDelay = false,
  }) async {
    await channel.invokeMethod<void>('selectSubtitle', {
      'id': track?.id,
      'url': track?.url,
      'languageCode': track?.languageCode,
      'label': track?.label,
      'format': track?.format,
      'resetDelay': resetDelay,
    });
  }

  Future<void> _invokeAddExternalSubtitle(
    MethodChannel channel,
    SubtitleTrack track, {
    bool resetDelay = false,
  }) async {
    await channel.invokeMethod<void>('addExternalSubtitle', {
      'id': track.id,
      'languageCode': track.languageCode,
      'label': track.label,
      'format': track.format,
      'url': track.url,
      'resetDelay': resetDelay,
    });
  }

  Future<void> _invokeSubtitleStyle(
    MethodChannel channel,
    SubtitleStyleConfig style,
  ) async {
    final safeFontSize = style.fontSize.isFinite
        ? style.fontSize.clamp(12.0, 48.0).toDouble()
        : 22.0;
    final safeOpacity = style.backgroundOpacity.isFinite
        ? style.backgroundOpacity.clamp(0.0, 1.0).toDouble()
        : 0.65;
    final safeBottomOffset = style.bottomOffset.isFinite
        ? style.bottomOffset.clamp(0.0, 120.0).toDouble()
        : 0.0;
    final alpha = (safeOpacity * 255.0).round().clamp(0, 255);
    final rgb = style.backgroundColorHex & 0x00FFFFFF;
    final combinedArgb = alpha == 0 ? 0 : ((alpha << 24) | rgb);
    final normalizedEdge = style.edgeStyle.trim().toLowerCase();
    final effectiveEdgeType =
        (!style.outlineEnabled && normalizedEdge == 'outline')
            ? 'none'
            : switch (normalizedEdge) {
                'none' || 'shadow' || 'outline' || 'raised' => normalizedEdge,
                _ => style.outlineEnabled ? 'outline' : 'none',
              };
    final normalizedFont = style.fontFamily.trim().toLowerCase();
    final effectiveFontFamily = switch (normalizedFont) {
      'sans' || 'serif' || 'rounded' || 'mono' => normalizedFont,
      _ => 'sans',
    };
    await channel.invokeMethod<void>('setSubtitleStyle', {
      'fontSize': safeFontSize,
      'colorHex': style.colorHex,
      'backgroundOpacity': safeOpacity,
      'outlineEnabled': style.outlineEnabled,
      'bottomOffset': safeBottomOffset,
      'fontFamily': effectiveFontFamily,
      'edgeType': effectiveEdgeType,
      'backgroundColor': combinedArgb,
    });
  }

  Future<void> _invokeSubtitleDelay(
    MethodChannel channel,
    double delaySeconds,
  ) async {
    final delayMs = (delaySeconds.clamp(-10.0, 10.0) * 1000).round();
    await channel.invokeMethod<void>('setSubtitleDelay', {
      'delayMs': delayMs,
    });
  }

  Future<void> _invokeSelectVideoQuality(
    MethodChannel channel,
    String qualityId,
  ) async {
    final maxHeight = qualityId == 'auto' ? null : int.tryParse(qualityId);
    await channel.invokeMethod<void>('selectVideoQuality', {
      'maxHeight': maxHeight,
    });
  }

  Future<void> _invokeAspectRatioPreset(
    MethodChannel channel,
    String safePreset,
  ) async {
    await channel.invokeMethod<void>('setAspectRatioPreset', {
      'preset': safePreset,
    });
  }

  @override
  Future<void> load(PlayerMediaSource source) async {
    if (_disposed) return;
    await initialize();
    _bufferProfile = source.bufferProfile.wireValue;
    _lastLoadedSource = source;
    _lastDesiredPlaying = source.autoPlay;
    _hasLastSubtitleSelection = false;
    _lastSubtitleTrack = null;
    _lastSubtitleWasExternal = false;
    _lastSubtitleDelayMs = 0;
    _lastVideoQualityId = null;
    _lastAudioTrackId = null;
    _hasReceivedNativePosition = false;
    _emit(
      _snapshot.copyWith(
        status: PlayerStatus.loading,
        position: Duration.zero,
        duration: Duration.zero,
        videoQualities: const [],
        selectedQualityId: 'auto',
        audioTracks: const [],
        clearAudioTrack: true,
        clearError: true,
      ),
    );

    final channel = await _readyChannel();
    if (channel == null) {
      if (_disposed) return;
      _pendingLoad = source;
      _pendingPlayAfterLoad = null;
      _pendingSeekAfterLoad = null;
      _hasPendingSelectSubtitle = false;
      _pendingSelectSubtitle = null;
      _pendingSelectSubtitleResetDelay = false;
      _pendingExternalSubtitle = null;
      _pendingExternalSubtitleResetDelay = false;
      _pendingSubtitleDelaySeconds = null;
      _pendingVideoQualityId = null;
      _pendingAudioTrackId = null;
      return;
    }
    await _invokeLoad(channel, source);
  }

  @override
  Future<void> play() async {
    if (!_disposed) _lastDesiredPlaying = true;
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) _pendingPlayAfterLoad = true;
      return;
    }
    await channel.invokeMethod<void>('play');
  }

  @override
  Future<void> pause() async {
    if (!_disposed) _lastDesiredPlaying = false;
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) _pendingPlayAfterLoad = false;
      return;
    }
    await channel.invokeMethod<void>('pause');
  }

  @override
  Future<void> seekTo(Duration position) async {
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) _pendingSeekAfterLoad = position;
      return;
    }
    await channel.invokeMethod<void>('seekTo', {
      'positionMs': position.inMilliseconds,
    });
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    if (!_disposed) _lastPlaybackSpeed = speed;
    _emit(_snapshot.copyWith(playbackSpeed: speed));
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) _pendingSpeed = speed;
      return;
    }
    await channel.invokeMethod<void>('setSpeed', {
      'speed': speed,
    });
  }

  @override
  Future<void> setVolume(double volume) async {
    final normalized = volume.clamp(0.0, 1.0);
    if (!_disposed) _lastVolume = normalized;
    _emit(_snapshot.copyWith(volume: normalized));
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) _pendingVolume = normalized;
      return;
    }
    await channel.invokeMethod<void>('setVolume', {
      'volume': normalized,
    });
  }

  @override
  Future<void> setPrimary(bool isPrimary) async {
    _isPrimary = isPrimary;
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) _pendingSetPrimary = isPrimary;
      return;
    }
    await channel.invokeMethod<void>('setPrimary', {
      'isPrimary': isPrimary,
    });
  }

  @override
  Future<void> setAudioEnhancement(String mode) async {
    final normalized = mode.trim().toLowerCase();
    final safeMode = switch (normalized) {
      'loudness' || 'night' || 'boost' => normalized,
      _ => 'normal',
    };
    if (!_disposed) _lastAudioEnhancement = safeMode;
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) _pendingAudioEnhancementMode = safeMode;
      return;
    }
    await _invokeAudioEnhancement(channel, safeMode);
  }

  @override
  Future<void> setVideoTrackDisabled(bool disabled) async {
    if (!_disposed) _lastVideoTrackDisabled = disabled;
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) _pendingVideoTrackDisabled = disabled;
      return;
    }
    await _invokeVideoTrackDisabled(channel, disabled);
  }

  @override
  Future<void> setEqualizerBands(List<double> gainsDb) async {
    final normalized = _normalizeEqGains(gainsDb);
    if (!_disposed) _lastEqGainsDb = normalized;
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) _pendingEqGainsDb = normalized;
      return;
    }
    await _invokeEqualizerBands(channel, normalized);
  }

  @override
  Future<Uint8List?> captureFrame() async {
    if (_disposed || _lastVideoTrackDisabled == true) return null;
    try {
      final channel = await _readyChannel();
      if (channel == null || _disposed || _lastVideoTrackDisabled == true) {
        return null;
      }
      final bytes = await channel.invokeMethod<Uint8List>('captureFrame');
      if (_disposed || bytes == null || bytes.isEmpty) return null;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> selectSubtitle(
    SubtitleTrack? track, {
    bool resetDelay = false,
  }) async {
    if (!_disposed) {
      _hasLastSubtitleSelection = true;
      _lastSubtitleTrack = track;
      _lastSubtitleWasExternal = false;
      if (resetDelay) {
        _lastSubtitleDelayMs = 0;
      }
    }
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) {
        _hasPendingSelectSubtitle = true;
        _pendingSelectSubtitle = track;
        _pendingSelectSubtitleResetDelay = resetDelay;
      }
      return;
    }
    await _invokeSelectSubtitle(channel, track, resetDelay: resetDelay);
  }

  @override
  Future<void> addExternalSubtitle(
    SubtitleTrack track, {
    bool resetDelay = false,
  }) async {
    if (!_disposed) {
      _hasLastSubtitleSelection = true;
      _lastSubtitleTrack = track;
      _lastSubtitleWasExternal = true;
      if (resetDelay) {
        _lastSubtitleDelayMs = 0;
      }
    }
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) {
        _pendingExternalSubtitle = track;
        _pendingExternalSubtitleResetDelay = resetDelay;
      }
      return;
    }
    await _invokeAddExternalSubtitle(channel, track, resetDelay: resetDelay);
  }

  @override
  Future<void> setSubtitleStyle(SubtitleStyleConfig style) async {
    if (!_disposed) _lastSubtitleStyle = style;
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) _pendingSubtitleStyle = style;
      return;
    }
    await _invokeSubtitleStyle(channel, style);
  }

  @override
  Future<void> setSubtitleDelay(double delaySeconds) async {
    if (!_disposed) {
      _lastSubtitleDelayMs = (delaySeconds.clamp(-10.0, 10.0) * 1000).round();
    }
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) _pendingSubtitleDelaySeconds = delaySeconds;
      return;
    }
    await _invokeSubtitleDelay(channel, delaySeconds);
  }

  @override
  Future<void> selectVideoQuality(String qualityId) async {
    final maxHeight = qualityId == 'auto' ? null : int.tryParse(qualityId);
    final resolvedId = maxHeight == null ? 'auto' : '$maxHeight';
    if (!_disposed) _lastVideoQualityId = resolvedId;
    _emit(_snapshot.copyWith(selectedQualityId: resolvedId));
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) _pendingVideoQualityId = resolvedId;
      return;
    }
    await _invokeSelectVideoQuality(channel, resolvedId);
  }

  @override
  Future<void> selectAudioTrack(String trackId) async {
    if (!_disposed) _lastAudioTrackId = trackId;
    _emit(_snapshot.copyWith(selectedAudioTrackId: trackId));
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) _pendingAudioTrackId = trackId;
      return;
    }
    await channel.invokeMethod<void>('selectAudioTrack', {
      'trackId': trackId,
    });
  }

  @override
  Future<void> setFitMode(VideoFitMode mode) async {
    if (!_disposed) {
      _lastFitMode = mode;
      _aspectPresetAppliedLast = false;
    }
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) _pendingFitMode = mode;
      return;
    }
    await channel.invokeMethod<void>('setResizeMode', {
      'mode': mode.name,
    });
  }

  @override
  Future<void> setAspectRatioPreset(String preset) async {
    final normalized = preset.trim().toLowerCase();
    final safePreset = switch (normalized) {
      '16:9' || '4:3' || '21:9' || 'zoom' => normalized,
      _ => 'default',
    };
    if (!_disposed) {
      _lastAspectRatioPreset = safePreset;
      _aspectPresetAppliedLast = true;
    }
    final channel = await _readyChannel();
    if (channel == null) {
      if (!_disposed) _pendingAspectRatioPreset = safePreset;
      return;
    }
    await _invokeAspectRatioPreset(channel, safePreset);
  }

  @override
  Future<PlaybackStats?> getPlaybackStats() async {
    if (_disposed) return null;
    final channel = await _readyChannel();
    if (channel == null) return null;
    try {
      final raw =
          await channel.invokeMethod<Map<Object?, Object?>>('getPlaybackStats');
      if (raw == null) return null;
      return PlaybackStats.fromJson(Map<String, dynamic>.from(raw));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> stepFrame({required bool forward}) async {
    if (_disposed) return;
    if (_snapshot.isPlaying) {
      await pause();
    }
    final maxMs = _snapshot.duration > Duration.zero
        ? _snapshot.duration.inMilliseconds
        : 1 << 30;
    final targetMs = (_snapshot.position.inMilliseconds + (forward ? 42 : -42))
        .clamp(0, maxMs);
    await seekTo(Duration(milliseconds: targetMs));
  }

  @override
  Widget buildVideoView({
    Key? key,
    BoxFit fit = BoxFit.contain,
    SubtitleStyleConfig? subtitleStyle,
  }) {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return const ColoredBox(color: Colors.black);
    }
    return ExcludeFocus(
      child: AndroidView(
        key: key,
        viewType: _viewType,
        creationParams: <String, Object>{
          'bufferProfile': _bufferProfile,
          'isPrimary': _isPrimary,
        },
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: onPlatformViewCreated,
      ),
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _clearPendingQueue();
    _lastLoadedSource = null;
    _lastVolume = null;
    _lastPlaybackSpeed = null;
    _lastSubtitleTrack = null;
    _hasLastSubtitleSelection = false;
    _lastSubtitleDelayMs = null;
    _lastSubtitleStyle = null;
    _lastAudioEnhancement = null;
    _lastVideoTrackDisabled = null;
    _lastEqGainsDb = null;
    _lastAspectRatioPreset = null;
    _lastFitMode = null;
    _lastVideoQualityId = null;
    _lastAudioTrackId = null;
    await _eventSubscription?.cancel();
    _eventSubscription = null;
    final channel = _methodChannel;
    _methodChannel = null;
    _eventChannel = null;
    _viewId = null;
    if (channel != null) {
      try {
        await channel.invokeMethod<void>('dispose');
      } catch (_) {}
    }
    await _snapshotController.close();
  }

  void _onNativeEvent(dynamic rawEvent) {
    if (rawEvent is! Map) return;
    final event = Map<String, dynamic>.from(rawEvent);

    final statusName = event['status'] as String?;
    final positionMs = (event['positionMs'] as num?)?.toInt();
    if (positionMs != null) {
      _hasReceivedNativePosition = true;
    }
    final durationMs = (event['durationMs'] as num?)?.toInt();
    final bufferedMs = (event['bufferedMs'] as num?)?.toInt();
    final speed = (event['speed'] as num?)?.toDouble();
    final volume = (event['volume'] as num?)?.toDouble();
    final errorMessage = event['errorMessage'] as String?;
    final rawQualities = event['videoQualities'] as List<dynamic>?;
    final selectedQualityId = event['selectedQualityId'] as String?;
    final rawAudioTracks = event['audioTracks'] as List<dynamic>?;
    final selectedAudioTrackId = event['selectedAudioTrackId'] as String?;

    List<VideoQualityOption>? parsedQualities;
    if (rawQualities != null) {
      parsedQualities = rawQualities
          .whereType<Map>()
          .map((item) {
            final map = Map<String, dynamic>.from(item);
            return VideoQualityOption(
              id: map['id']?.toString() ?? 'auto',
              label: map['label']?.toString() ?? 'Tự động',
              height: (map['height'] as num?)?.toInt(),
              bitrate: (map['bitrate'] as num?)?.toInt(),
            );
          })
          .toList(growable: false);
    }

    List<AudioTrackOption>? parsedAudioTracks;
    if (rawAudioTracks != null) {
      parsedAudioTracks = rawAudioTracks
          .whereType<Map>()
          .map((item) {
            final map = Map<String, dynamic>.from(item);
            return AudioTrackOption(
              id: map['id']?.toString() ?? '',
              label: map['label']?.toString() ?? 'Âm thanh',
              language: map['language']?.toString(),
            );
          })
          .where((track) => track.id.isNotEmpty)
          .toList(growable: false);
    }

    final mappedStatus = switch (statusName) {
      'loading' => PlayerStatus.loading,
      'ready' => PlayerStatus.ready,
      'playing' => PlayerStatus.playing,
      'paused' => PlayerStatus.paused,
      'buffering' => PlayerStatus.buffering,
      'completed' => PlayerStatus.completed,
      'error' => PlayerStatus.error,
      _ => _snapshot.status,
    };

    _emit(
      _snapshot.copyWith(
        status: mappedStatus,
        position: positionMs != null
            ? Duration(milliseconds: positionMs)
            : _snapshot.position,
        duration: durationMs != null
            ? Duration(milliseconds: durationMs)
            : _snapshot.duration,
        bufferedPosition: bufferedMs != null
            ? Duration(milliseconds: bufferedMs)
            : _snapshot.bufferedPosition,
        playbackSpeed: speed ?? _snapshot.playbackSpeed,
        volume: volume ?? _snapshot.volume,
        videoQualities: parsedQualities ?? _snapshot.videoQualities,
        selectedQualityId: selectedQualityId ?? _snapshot.selectedQualityId,
        audioTracks: parsedAudioTracks ?? _snapshot.audioTracks,
        selectedAudioTrackId:
            selectedAudioTrackId ?? _snapshot.selectedAudioTrackId,
        errorMessage: errorMessage,
        clearError: mappedStatus != PlayerStatus.error,
      ),
    );
  }

  void _emit(PlayerSnapshot next) {
    if (_disposed) return;
    _snapshot = next;
    _snapshotController.add(next);
  }
}
