import 'package:flutter/widgets.dart';

import '../domain/models/playback_models.dart';
import '../domain/models/title_models.dart';

export '../domain/models/playback_models.dart' show PlaybackStats;
import 'player_engine_factory_io.dart'
    if (dart.library.js_interop) 'player_engine_factory_web.dart';

enum PlayerStatus {
  idle,
  loading,
  ready,
  playing,
  paused,
  buffering,
  completed,
  error,
}

class VideoQualityOption {
  const VideoQualityOption({
    required this.id,
    required this.label,
    this.height,
    this.bitrate,
  });

  final String id;
  final String label;
  final int? height;
  final int? bitrate;
}

class AudioTrackOption {
  const AudioTrackOption({
    required this.id,
    required this.label,
    this.language,
  });

  final String id;
  final String label;
  final String? language;
}

enum VideoFitMode {
  contain('Vừa khung', BoxFit.contain),
  cover('Lấp đầy', BoxFit.cover),
  fill('Kéo giãn', BoxFit.fill);

  const VideoFitMode(this.label, this.boxFit);

  final String label;
  final BoxFit boxFit;
}

class SubtitleStyleConfig {
  const SubtitleStyleConfig({
    this.fontSize = 22.0,
    this.colorHex = 0xFFFFFFFF,
    this.backgroundOpacity = 0.65,
    this.outlineEnabled = true,
    this.bottomOffset = 0.0,
    this.fontWeight = FontWeight.w600,
  });

  final double fontSize;
  final int colorHex;
  final double backgroundOpacity;
  final bool outlineEnabled;
  final double bottomOffset;
  final FontWeight fontWeight;

  SubtitleStyleConfig copyWith({
    double? fontSize,
    int? colorHex,
    double? backgroundOpacity,
    bool? outlineEnabled,
    double? bottomOffset,
    FontWeight? fontWeight,
  }) {
    return SubtitleStyleConfig(
      fontSize: fontSize ?? this.fontSize,
      colorHex: colorHex ?? this.colorHex,
      backgroundOpacity: backgroundOpacity ?? this.backgroundOpacity,
      outlineEnabled: outlineEnabled ?? this.outlineEnabled,
      bottomOffset: bottomOffset ?? this.bottomOffset,
      fontWeight: fontWeight ?? this.fontWeight,
    );
  }
}

class PlayerSnapshot {
  const PlayerSnapshot({
    this.status = PlayerStatus.idle,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.bufferedPosition = Duration.zero,
    this.playbackSpeed = 1.0,
    this.volume = 1.0,
    this.videoQualities = const [],
    this.selectedQualityId = 'auto',
    this.audioTracks = const [],
    this.selectedAudioTrackId,
    this.errorMessage,
  });

  final PlayerStatus status;
  final Duration position;
  final Duration duration;
  final Duration bufferedPosition;
  final double playbackSpeed;
  final double volume;
  final List<VideoQualityOption> videoQualities;
  final String selectedQualityId;
  final List<AudioTrackOption> audioTracks;
  final String? selectedAudioTrackId;
  final String? errorMessage;

  bool get isPlaying => status == PlayerStatus.playing;
  bool get isBuffering =>
      status == PlayerStatus.buffering || status == PlayerStatus.loading;

  PlayerSnapshot copyWith({
    PlayerStatus? status,
    Duration? position,
    Duration? duration,
    Duration? bufferedPosition,
    double? playbackSpeed,
    double? volume,
    List<VideoQualityOption>? videoQualities,
    String? selectedQualityId,
    List<AudioTrackOption>? audioTracks,
    String? selectedAudioTrackId,
    bool clearAudioTrack = false,
    String? errorMessage,
    bool clearError = false,
  }) {
    return PlayerSnapshot(
      status: status ?? this.status,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      bufferedPosition: bufferedPosition ?? this.bufferedPosition,
      playbackSpeed: playbackSpeed ?? this.playbackSpeed,
      volume: volume ?? this.volume,
      videoQualities: videoQualities ?? this.videoQualities,
      selectedQualityId: selectedQualityId ?? this.selectedQualityId,
      audioTracks: audioTracks ?? this.audioTracks,
      selectedAudioTrackId: clearAudioTrack
          ? null
          : (selectedAudioTrackId ?? this.selectedAudioTrackId),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

enum PlayerBufferProfile {
  standard('default'),
  shorts('shorts');

  const PlayerBufferProfile(this.wireValue);

  final String wireValue;

  static PlayerBufferProfile fromWireValue(String? raw) {
    return raw?.trim().toLowerCase() == 'shorts'
        ? PlayerBufferProfile.shorts
        : PlayerBufferProfile.standard;
  }
}

class PlayerMediaSource {
  const PlayerMediaSource({
    required this.uri,
    required this.streamType,
    this.headers = const {},
    this.drmLicenseUrl,
    this.drmToken,
    this.isOffline = false,
    this.offlineKeySetId,
    this.subtitles = const [],
    this.initialPosition = Duration.zero,
    this.bufferProfile = PlayerBufferProfile.standard,
    this.autoPlay = true,
    this.title,
    this.subtitle,
    this.artworkUrl,
  });

  final String uri;
  final String streamType;
  final Map<String, String> headers;
  final String? drmLicenseUrl;
  final String? drmToken;
  final bool isOffline;
  final String? offlineKeySetId;
  final List<SubtitleTrack> subtitles;
  final Duration initialPosition;
  final PlayerBufferProfile bufferProfile;
  final bool autoPlay;
  final String? title;
  final String? subtitle;
  final String? artworkUrl;

  PlayerMediaSource copyWith({
    String? uri,
    String? streamType,
    Map<String, String>? headers,
    String? drmLicenseUrl,
    String? drmToken,
    bool? isOffline,
    String? offlineKeySetId,
    List<SubtitleTrack>? subtitles,
    Duration? initialPosition,
    PlayerBufferProfile? bufferProfile,
    bool? autoPlay,
    String? title,
    String? subtitle,
    String? artworkUrl,
  }) {
    return PlayerMediaSource(
      uri: uri ?? this.uri,
      streamType: streamType ?? this.streamType,
      headers: headers ?? this.headers,
      drmLicenseUrl: drmLicenseUrl ?? this.drmLicenseUrl,
      drmToken: drmToken ?? this.drmToken,
      isOffline: isOffline ?? this.isOffline,
      offlineKeySetId: offlineKeySetId ?? this.offlineKeySetId,
      subtitles: subtitles ?? this.subtitles,
      initialPosition: initialPosition ?? this.initialPosition,
      bufferProfile: bufferProfile ?? this.bufferProfile,
      autoPlay: autoPlay ?? this.autoPlay,
      title: title ?? this.title,
      subtitle: subtitle ?? this.subtitle,
      artworkUrl: artworkUrl ?? this.artworkUrl,
    );
  }
}

abstract class AppPlayerEngine {
  Future<void> initialize();
  Future<void> load(PlayerMediaSource source);
  Future<void> play();
  Future<void> pause();
  Future<void> seekTo(Duration position);
  Future<void> setPlaybackSpeed(double speed);
  Future<void> setVolume(double volume);
  Future<void> setAudioEnhancement(String mode) async {}
  Future<void> selectSubtitle(SubtitleTrack? track);
  Future<void> addExternalSubtitle(SubtitleTrack track);
  Future<void> setSubtitleStyle(SubtitleStyleConfig style);
  Future<void> setSubtitleDelay(double delaySeconds);
  Future<void> selectVideoQuality(String qualityId);
  Future<void> selectAudioTrack(String trackId);
  Future<void> setFitMode(VideoFitMode mode);
  Future<void> setAspectRatioPreset(String preset) async {}
  Future<PlaybackStats?> getPlaybackStats() async => null;
  Future<void> stepFrame({required bool forward}) async {}
  Future<void> setPrimary(bool isPrimary) async {}
  Future<void> dispose();

  Stream<PlayerSnapshot> get snapshotStream;
  PlayerSnapshot get currentSnapshot;

  Widget buildVideoView({
    Key? key,
    BoxFit fit = BoxFit.contain,
    SubtitleStyleConfig? subtitleStyle,
  });
}

AppPlayerEngine createAppPlayerEngine() => createPlatformPlayerEngine();
