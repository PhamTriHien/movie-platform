import 'title_models.dart';

class DrmConfig {
  const DrmConfig({
    required this.scheme,
    required this.licenseUrl,
    required this.drmToken,
  });

  final String scheme;
  final String licenseUrl;
  final String drmToken;

  factory DrmConfig.fromJson(Map<String, dynamic> json) {
    return DrmConfig(
      scheme: json['scheme'] as String,
      licenseUrl: json['licenseUrl'] as String,
      drmToken: json['drmToken'] as String,
    );
  }

  Map<String, dynamic> toJson() => {
        'scheme': scheme,
        'licenseUrl': licenseUrl,
        'drmToken': drmToken,
      };
}

class PlaybackSource {
  const PlaybackSource({
    required this.id,
    required this.label,
    required this.serverName,
    required this.streamType,
    required this.manifestUrl,
    required this.directManifestUrl,
    this.isDefault = false,
  });

  final String id;
  final String label;
  final String serverName;
  final String streamType;
  final String manifestUrl;
  final String directManifestUrl;
  final bool isDefault;

  factory PlaybackSource.fromJson(Map<String, dynamic> json) {
    final manifest = json['manifestUrl'] as String? ?? '';
    return PlaybackSource(
      id: json['id']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      serverName: json['serverName']?.toString() ?? '',
      streamType: json['streamType']?.toString() ?? 'hls',
      manifestUrl: manifest,
      directManifestUrl: json['directManifestUrl'] as String? ?? manifest,
      isDefault: (json['isDefault'] as bool?) ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'serverName': serverName,
        'streamType': streamType,
        'manifestUrl': manifestUrl,
        'directManifestUrl': directManifestUrl,
        'isDefault': isDefault,
      };
}

class SkipMarkers {
  const SkipMarkers({
    this.introStartSeconds,
    this.introEndSeconds,
    this.outroStartSeconds,
  });

  final int? introStartSeconds;
  final int? introEndSeconds;
  final int? outroStartSeconds;

  factory SkipMarkers.fromJson(Map<String, dynamic> json) {
    return SkipMarkers(
      introStartSeconds: (json['introStartSeconds'] as num?)?.toInt(),
      introEndSeconds: (json['introEndSeconds'] as num?)?.toInt(),
      outroStartSeconds: (json['outroStartSeconds'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() => {
        if (introStartSeconds != null) 'introStartSeconds': introStartSeconds,
        if (introEndSeconds != null) 'introEndSeconds': introEndSeconds,
        if (outroStartSeconds != null) 'outroStartSeconds': outroStartSeconds,
      };
}

class PlaybackEntitlement {
  const PlaybackEntitlement({
    this.planCode = 'free',
    this.planName = 'Miễn phí',
    this.isPremium = false,
    this.hasRental = false,
    this.maxResolution = '720p',
    this.freeEpisodeLimit = 3,
    this.unlockedByCoins = false,
  });

  final String planCode;
  final String planName;
  final bool isPremium;
  final bool hasRental;
  final String maxResolution;
  final int freeEpisodeLimit;
  final bool unlockedByCoins;

  int get maxAllowedResolutionHeight =>
      PlaybackSession.parseResolutionHeight(maxResolution);

  factory PlaybackEntitlement.fromJson(
    Map<String, dynamic> json, {
    String fallbackMaxResolution = '720p',
  }) {
    return PlaybackEntitlement(
      planCode: json['planCode']?.toString() ?? 'free',
      planName: json['planName']?.toString() ?? 'Miễn phí',
      isPremium: (json['isPremium'] as bool?) ?? false,
      hasRental: (json['hasRental'] as bool?) ?? false,
      maxResolution: json['maxResolution']?.toString() ?? fallbackMaxResolution,
      freeEpisodeLimit: (json['freeEpisodeLimit'] as num?)?.toInt() ?? 3,
      unlockedByCoins: (json['unlockedByCoins'] as bool?) ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        'planCode': planCode,
        'planName': planName,
        'isPremium': isPremium,
        'hasRental': hasRental,
        'maxResolution': maxResolution,
        'freeEpisodeLimit': freeEpisodeLimit,
        'unlockedByCoins': unlockedByCoins,
      };
}

class PlaybackSession {
  const PlaybackSession({
    required this.sessionId,
    required this.episodeId,
    required this.streamType,
    required this.manifestUrl,
    required this.directManifestUrl,
    required this.maxResolution,
    required this.resumePositionSeconds,
    required this.subtitles,
    required this.expiresAt,
    this.drm,
    this.activeSourceId,
    this.sources = const [],
    this.skipMarkers,
    this.entitlement = const PlaybackEntitlement(),
  });

  final String sessionId;
  final String episodeId;
  final String streamType;
  final String manifestUrl;
  final String directManifestUrl;
  final String maxResolution;
  final int resumePositionSeconds;
  final DrmConfig? drm;
  final List<SubtitleTrack> subtitles;
  final DateTime expiresAt;
  final String? activeSourceId;
  final List<PlaybackSource> sources;
  final SkipMarkers? skipMarkers;
  final PlaybackEntitlement entitlement;

  static int parseResolutionHeight(String resolution) {
    switch (resolution.trim().toLowerCase()) {
      case '480p':
        return 480;
      case '720p':
        return 720;
      case '1080p':
        return 1080;
      case '2160p':
      case '4k':
        return 2160;
      default:
        final match = RegExp(r'(\d{3,4})').firstMatch(resolution);
        return match != null ? (int.tryParse(match.group(1)!) ?? 720) : 720;
    }
  }

  int get maxAllowedResolutionHeight {
    final effective = entitlement.maxResolution.isNotEmpty
        ? entitlement.maxResolution
        : maxResolution;
    return parseResolutionHeight(effective);
  }

  factory PlaybackSession.fromJson(Map<String, dynamic> json) {
    final rawDrm = json['drm'] as Map<String, dynamic>?;
    final rawSubtitles = (json['subtitles'] as List<dynamic>?) ?? const [];
    final rawSources = (json['sources'] as List<dynamic>?) ?? const [];
    final rawSkipMarkers = json['skipMarkers'] as Map<String, dynamic>?;
    final resolvedMaxResolution = json['maxResolution']?.toString() ?? '720p';
    final rawEntitlement = json['entitlement'];
    final parsedEntitlement = rawEntitlement is Map<String, dynamic>
        ? PlaybackEntitlement.fromJson(
            rawEntitlement,
            fallbackMaxResolution: resolvedMaxResolution,
          )
        : (rawEntitlement is Map
            ? PlaybackEntitlement.fromJson(
                Map<String, dynamic>.from(rawEntitlement),
                fallbackMaxResolution: resolvedMaxResolution,
              )
            : PlaybackEntitlement(maxResolution: resolvedMaxResolution));

    return PlaybackSession(
      sessionId: json['sessionId'] as String,
      episodeId: json['episodeId'] as String,
      streamType: json['streamType'] as String,
      manifestUrl: json['manifestUrl'] as String,
      directManifestUrl: json['directManifestUrl'] as String,
      maxResolution: resolvedMaxResolution,
      resumePositionSeconds: (json['resumePositionSeconds'] as num).toInt(),
      drm: rawDrm != null ? DrmConfig.fromJson(rawDrm) : null,
      subtitles: rawSubtitles
          .map((item) => SubtitleTrack.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      expiresAt: DateTime.parse(json['expiresAt'] as String),
      activeSourceId: json['activeSourceId'] as String?,
      sources: rawSources
          .map((item) => PlaybackSource.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      skipMarkers:
          rawSkipMarkers != null ? SkipMarkers.fromJson(rawSkipMarkers) : null,
      entitlement: parsedEntitlement,
    );
  }

  Map<String, dynamic> toJson() => {
        'sessionId': sessionId,
        'episodeId': episodeId,
        'streamType': streamType,
        'manifestUrl': manifestUrl,
        'directManifestUrl': directManifestUrl,
        'maxResolution': maxResolution,
        'resumePositionSeconds': resumePositionSeconds,
        'drm': drm?.toJson(),
        'subtitles': subtitles.map((s) => s.toJson()).toList(growable: false),
        'expiresAt': expiresAt.toIso8601String(),
        if (activeSourceId != null) 'activeSourceId': activeSourceId,
        if (sources.isNotEmpty)
          'sources': sources.map((s) => s.toJson()).toList(growable: false),
        if (skipMarkers != null) 'skipMarkers': skipMarkers!.toJson(),
        'entitlement': entitlement.toJson(),
      };
}

class CreatePlaybackSessionRequest {
  const CreatePlaybackSessionRequest({
    required this.episodeId,
    required this.deviceFingerprint,
    required this.platform,
    this.deviceName,
    this.sourceId,
    this.profileId,
  });

  final String episodeId;
  final String deviceFingerprint;
  final String platform;
  final String? deviceName;
  final String? sourceId;
  final String? profileId;

  Map<String, dynamic> toJson() => {
        'episodeId': episodeId,
        'deviceFingerprint': deviceFingerprint,
        'platform': platform,
        if (deviceName != null && deviceName!.isNotEmpty)
          'deviceName': deviceName,
        if (sourceId != null && sourceId!.isNotEmpty) 'sourceId': sourceId,
        if (profileId != null && profileId!.isNotEmpty) 'profileId': profileId,
      };
}

class PlaybackHeartbeatResponse {
  const PlaybackHeartbeatResponse({
    required this.ok,
    required this.expiresAt,
  });

  final bool ok;
  final DateTime expiresAt;

  factory PlaybackHeartbeatResponse.fromJson(Map<String, dynamic> json) {
    return PlaybackHeartbeatResponse(
      ok: (json['ok'] as bool?) ?? false,
      expiresAt: DateTime.parse(json['expiresAt'] as String),
    );
  }
}
