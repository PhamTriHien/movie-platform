import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../domain/models/title_models.dart';
import 'app_player_engine.dart';

class AndroidMedia3PlayerEngine implements AppPlayerEngine {
  static const MethodChannel _methodChannel = MethodChannel(
    'com.movieplatform/media3_player',
  );
  static const EventChannel _eventChannel = EventChannel(
    'com.movieplatform/media3_player_events',
  );
  static const String _viewType = 'com.movieplatform/media3_player_view';

  final _snapshotController = StreamController<PlayerSnapshot>.broadcast();
  StreamSubscription<dynamic>? _eventSubscription;
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  bool _disposed = false;

  @override
  PlayerSnapshot get currentSnapshot => _snapshot;

  @override
  Stream<PlayerSnapshot> get snapshotStream => _snapshotController.stream;

  @override
  Future<void> initialize() async {
    _eventSubscription ??= _eventChannel.receiveBroadcastStream().listen(
      _onNativeEvent,
      onError: (Object error) {
        _emit(_snapshot.copyWith(
          status: PlayerStatus.error,
          errorMessage: error.toString(),
        ));
      },
    );
  }

  @override
  Future<void> load(PlayerMediaSource source) async {
    await initialize();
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

    await _methodChannel.invokeMethod<void>('load', {
      'uri': source.uri,
      'streamType': source.streamType,
      'headers': source.headers,
      'drmLicenseUrl': source.drmLicenseUrl,
      'drmToken': source.drmToken,
      'isOffline': source.isOffline,
      'offlineKeySetId': source.offlineKeySetId,
      'initialPositionMs': source.initialPosition.inMilliseconds,
      'subtitles': source.subtitles.map((s) => s.toJson()).toList(growable: false),
      'title': source.title,
      'subtitle': source.subtitle,
      'artworkUrl': source.artworkUrl,
    });
  }

  @override
  Future<void> play() async {
    await _methodChannel.invokeMethod<void>('play');
  }

  @override
  Future<void> pause() async {
    await _methodChannel.invokeMethod<void>('pause');
  }

  @override
  Future<void> seekTo(Duration position) async {
    await _methodChannel.invokeMethod<void>('seekTo', {
      'positionMs': position.inMilliseconds,
    });
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    await _methodChannel.invokeMethod<void>('setSpeed', {
      'speed': speed,
    });
    _emit(_snapshot.copyWith(playbackSpeed: speed));
  }

  @override
  Future<void> setVolume(double volume) async {
    final normalized = volume.clamp(0.0, 1.0);
    await _methodChannel.invokeMethod<void>('setVolume', {
      'volume': normalized,
    });
    _emit(_snapshot.copyWith(volume: normalized));
  }

  @override
  Future<void> setAudioEnhancement(String mode) async {
    final normalized = mode.trim().toLowerCase();
    final safeMode = switch (normalized) {
      'loudness' || 'night' || 'boost' => normalized,
      _ => 'normal',
    };
    await _methodChannel.invokeMethod<void>('setAudioEnhancement', {
      'mode': safeMode,
      'boostPercent': safeMode == 'boost' ? 150 : 100,
    });
  }

  @override
  Future<void> selectSubtitle(SubtitleTrack? track) async {
    await _methodChannel.invokeMethod<void>('selectSubtitle', {
      'id': track?.id,
      'url': track?.url,
      'languageCode': track?.languageCode,
      'label': track?.label,
      'format': track?.format,
    });
  }

  @override
  Future<void> addExternalSubtitle(SubtitleTrack track) async {
    await _methodChannel.invokeMethod<void>('addExternalSubtitle', {
      'id': track.id,
      'languageCode': track.languageCode,
      'label': track.label,
      'format': track.format,
      'url': track.url,
    });
  }

  @override
  Future<void> setSubtitleStyle(SubtitleStyleConfig style) async {
    await _methodChannel.invokeMethod<void>('setSubtitleStyle', {
      'fontSize': style.fontSize,
      'colorHex': style.colorHex,
      'backgroundOpacity': style.backgroundOpacity,
      'outlineEnabled': style.outlineEnabled,
      'bottomOffset': style.bottomOffset,
    });
  }

  @override
  Future<void> setSubtitleDelay(double delaySeconds) async {
    final delayMs = (delaySeconds.clamp(-10.0, 10.0) * 1000).round();
    await _methodChannel.invokeMethod<void>('setSubtitleDelay', {
      'delayMs': delayMs,
    });
  }

  @override
  Future<void> selectVideoQuality(String qualityId) async {
    final maxHeight = qualityId == 'auto' ? null : int.tryParse(qualityId);
    await _methodChannel.invokeMethod<void>('selectVideoQuality', {
      'maxHeight': maxHeight,
    });
    _emit(
      _snapshot.copyWith(
        selectedQualityId: maxHeight == null ? 'auto' : '$maxHeight',
      ),
    );
  }

  @override
  Future<void> selectAudioTrack(String trackId) async {
    await _methodChannel.invokeMethod<void>('selectAudioTrack', {
      'trackId': trackId,
    });
    _emit(_snapshot.copyWith(selectedAudioTrackId: trackId));
  }

  @override
  Future<void> setFitMode(VideoFitMode mode) async {
    await _methodChannel.invokeMethod<void>('setResizeMode', {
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
    await _methodChannel.invokeMethod<void>('setAspectRatioPreset', {
      'preset': safePreset,
    });
  }

  @override
  Future<PlaybackStats?> getPlaybackStats() async {
    if (_disposed) return null;
    try {
      final raw = await _methodChannel
          .invokeMethod<Map<Object?, Object?>>('getPlaybackStats');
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
        creationParamsCodec: const StandardMessageCodec(),
      ),
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _eventSubscription?.cancel();
    _eventSubscription = null;
    try {
      await _methodChannel.invokeMethod<void>('dispose');
    } catch (_) {
      // Ignore if native view already detached.
    }
    await _snapshotController.close();
  }

  void _onNativeEvent(dynamic rawEvent) {
    if (rawEvent is! Map) return;
    final event = Map<String, dynamic>.from(rawEvent);

    final statusName = event['status'] as String?;
    final positionMs = (event['positionMs'] as num?)?.toInt();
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

    _emit(_snapshot.copyWith(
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
    ));
  }

  void _emit(PlayerSnapshot next) {
    if (_disposed) return;
    _snapshot = next;
    _snapshotController.add(next);
  }
}
