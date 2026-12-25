import '../../core/platform/platform_info.dart';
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

  bool get isEmbed => streamType.toLowerCase() == 'embed';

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

class PlaybackCapabilities {
  const PlaybackCapabilities({
    required this.supportsNativeControls,
    required this.supportsSubtitles,
    required this.supportsAiDubbing,
    required this.supportsDownload,
    required this.supportsWatchParty,
    required this.supportsProgressTracking,
  });

  final bool supportsNativeControls;
  final bool supportsSubtitles;
  final bool supportsAiDubbing;
  final bool supportsDownload;
  final bool supportsWatchParty;
  final bool supportsProgressTracking;

  factory PlaybackCapabilities.offlineLocal() {
    return const PlaybackCapabilities(
      supportsNativeControls: true,
      supportsSubtitles: true,
      supportsAiDubbing: true,
      supportsDownload: false,
      supportsWatchParty: false,
      supportsProgressTracking: true,
    );
  }

  factory PlaybackCapabilities.fallback({
    required bool isEmbed,
    required bool isWeb,
  }) {
    return PlaybackCapabilities(
      supportsNativeControls: !isEmbed,
      supportsSubtitles: !isEmbed,
      supportsAiDubbing: !isEmbed,
      supportsDownload: !isEmbed && !isWeb,
      supportsWatchParty: !isEmbed,
      supportsProgressTracking: !isEmbed,
    );
  }

  factory PlaybackCapabilities.fromJson(
    Map<String, dynamic>? json, {
    required bool isEmbed,
    required bool hasDownloadableSource,
    bool hasDrm = false,
    bool isWeb = false,
  }) {
    final defaultNative = !isEmbed;
    final defaultDownload = !isWeb && hasDownloadableSource && !hasDrm;
    if (json == null) {
      return PlaybackCapabilities(
        supportsNativeControls: defaultNative,
        supportsSubtitles: defaultNative,
        supportsAiDubbing: defaultNative,
        supportsDownload: defaultDownload,
        supportsWatchParty: defaultNative,
        supportsProgressTracking: defaultNative,
      );
    }
    return PlaybackCapabilities(
      supportsNativeControls:
          (json['supportsNativeControls'] as bool?) ?? defaultNative,
      supportsSubtitles: (json['supportsSubtitles'] as bool?) ?? defaultNative,
      supportsAiDubbing: (json['supportsAiDubbing'] as bool?) ?? defaultNative,
      supportsDownload: (json['supportsDownload'] as bool?) ?? defaultDownload,
      supportsWatchParty:
          (json['supportsWatchParty'] as bool?) ?? defaultNative,
      supportsProgressTracking:
          (json['supportsProgressTracking'] as bool?) ?? defaultNative,
    );
  }

  Map<String, dynamic> toJson() => {
        'supportsNativeControls': supportsNativeControls,
        'supportsSubtitles': supportsSubtitles,
        'supportsAiDubbing': supportsAiDubbing,
        'supportsDownload': supportsDownload,
        'supportsWatchParty': supportsWatchParty,
        'supportsProgressTracking': supportsProgressTracking,
      };
}

class PlaybackSession {
  PlaybackSession({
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
    PlaybackCapabilities? capabilities,
  }) : capabilities = capabilities ??
            PlaybackCapabilities.fromJson(
              null,
              isEmbed: streamType.toLowerCase() == 'embed',
              hasDownloadableSource: sources.isNotEmpty
                  ? sources.any((s) => !s.isEmbed)
                  : streamType.toLowerCase() != 'embed',
              hasDrm: drm != null,
              isWeb: PlatformInfo.isWeb,
            );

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
  final PlaybackCapabilities capabilities;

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

    final parsedDrm = rawDrm != null ? DrmConfig.fromJson(rawDrm) : null;
    final parsedSources = rawSources
        .map((item) => PlaybackSource.fromJson(item as Map<String, dynamic>))
        .toList(growable: false);
    final streamType = json['streamType'] as String;
    final activeSourceId = json['activeSourceId'] as String?;
    final activeSource = activeSourceId != null
        ? parsedSources.cast<PlaybackSource?>().firstWhere(
              (s) => s?.id == activeSourceId,
              orElse: () => null,
            )
        : (parsedSources.isNotEmpty ? parsedSources.first : null);
    final effectiveIsEmbed =
        activeSource?.isEmbed ?? (streamType.toLowerCase() == 'embed');
    final hasDownloadableSource = parsedSources.isNotEmpty
        ? parsedSources.any((s) => !s.isEmbed)
        : !effectiveIsEmbed;
    final rawCapabilities = json['capabilities'];
    final Map<String, dynamic>? capabilitiesMap =
        rawCapabilities is Map<String, dynamic>
            ? rawCapabilities
            : (rawCapabilities is Map
                ? Map<String, dynamic>.from(rawCapabilities)
                : null);
    final parsedCapabilities = PlaybackCapabilities.fromJson(
      capabilitiesMap,
      isEmbed: effectiveIsEmbed,
      hasDownloadableSource: hasDownloadableSource,
      hasDrm: parsedDrm != null,
      isWeb: PlatformInfo.isWeb,
    );

    return PlaybackSession(
      sessionId: json['sessionId'] as String,
      episodeId: json['episodeId'] as String,
      streamType: streamType,
      manifestUrl: json['manifestUrl'] as String,
      directManifestUrl: json['directManifestUrl'] as String,
      maxResolution: resolvedMaxResolution,
      resumePositionSeconds: (json['resumePositionSeconds'] as num).toInt(),
      drm: parsedDrm,
      subtitles: rawSubtitles
          .map((item) => SubtitleTrack.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      expiresAt: DateTime.parse(json['expiresAt'] as String),
      activeSourceId: activeSourceId,
      sources: parsedSources,
      skipMarkers:
          rawSkipMarkers != null ? SkipMarkers.fromJson(rawSkipMarkers) : null,
      entitlement: parsedEntitlement,
      capabilities: parsedCapabilities,
    );
  }

  PlaybackSession copyWith({
    String? manifestUrl,
    String? directManifestUrl,
    DrmConfig? drm,
    DateTime? expiresAt,
    List<PlaybackSource>? sources,
  }) {
    return PlaybackSession(
      sessionId: sessionId,
      episodeId: episodeId,
      streamType: streamType,
      manifestUrl: manifestUrl ?? this.manifestUrl,
      directManifestUrl: directManifestUrl ?? this.directManifestUrl,
      maxResolution: maxResolution,
      resumePositionSeconds: resumePositionSeconds,
      drm: drm ?? this.drm,
      subtitles: subtitles,
      expiresAt: expiresAt ?? this.expiresAt,
      activeSourceId: activeSourceId,
      sources: sources ?? this.sources,
      skipMarkers: skipMarkers,
      entitlement: entitlement,
      capabilities: capabilities,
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
        'capabilities': capabilities.toJson(),
      };
}

class ActivePlaybackSession {
  const ActivePlaybackSession({
    required this.sessionId,
    this.deviceId,
    required this.deviceName,
    required this.platform,
    this.episodeId,
    this.titleSlug = '',
    this.title = '',
    this.episodeTitle = '',
    this.startedAt,
    this.expiresAt,
  });

  final String sessionId;
  final String? deviceId;
  final String deviceName;
  final String platform;
  final String? episodeId;
  final String titleSlug;
  final String title;
  final String episodeTitle;
  final DateTime? startedAt;
  final DateTime? expiresAt;

  factory ActivePlaybackSession.fromJson(Map<String, dynamic> json) {
    DateTime? parseDate(Object? raw) {
      if (raw is String && raw.trim().isNotEmpty) {
        return DateTime.tryParse(raw.trim());
      }
      return null;
    }

    return ActivePlaybackSession(
      sessionId: json['sessionId']?.toString() ?? '',
      deviceId: json['deviceId']?.toString(),
      deviceName: json['deviceName']?.toString() ?? 'Thiết bị khác',
      platform: json['platform']?.toString() ?? '',
      episodeId: json['episodeId']?.toString(),
      titleSlug: json['titleSlug']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      episodeTitle: json['episodeTitle']?.toString() ?? '',
      startedAt: parseDate(json['startedAt']),
      expiresAt: parseDate(json['expiresAt']),
    );
  }
}

class RefreshedPlaybackTokens {
  const RefreshedPlaybackTokens({
    this.streamUrl,
    this.embedUrl,
    this.drmLicenseToken,
    this.expiresAt,
  });

  final String? streamUrl;
  final String? embedUrl;
  final String? drmLicenseToken;
  final DateTime? expiresAt;

  bool get isEmpty =>
      (streamUrl == null || streamUrl!.isEmpty) &&
      (embedUrl == null || embedUrl!.isEmpty) &&
      (drmLicenseToken == null || drmLicenseToken!.isEmpty);

  factory RefreshedPlaybackTokens.fromJson(Map<String, dynamic> json) {
    String? nonEmpty(Object? raw) {
      final value = raw?.toString().trim();
      return (value != null && value.isNotEmpty) ? value : null;
    }

    final rawExpires = nonEmpty(json['expiresAt']);
    return RefreshedPlaybackTokens(
      streamUrl: nonEmpty(json['streamUrl']),
      embedUrl: nonEmpty(json['embedUrl']),
      drmLicenseToken: nonEmpty(json['drmLicenseToken']),
      expiresAt: rawExpires != null ? DateTime.tryParse(rawExpires) : null,
    );
  }
}

class CreatePlaybackSessionRequest {
  const CreatePlaybackSessionRequest({
    required this.episodeId,
    required this.deviceFingerprint,
    required this.platform,
    this.deviceName,
    this.sourceId,
    this.profileId,
    this.titleSlug,
    this.forceTakeover = false,
  });

  final String episodeId;
  final String deviceFingerprint;
  final String platform;
  final String? deviceName;
  final String? sourceId;
  final String? profileId;
  final String? titleSlug;
  final bool forceTakeover;

  Map<String, dynamic> toJson() => {
        'episodeId': episodeId,
        'deviceFingerprint': deviceFingerprint,
        'platform': platform,
        if (deviceName != null && deviceName!.isNotEmpty)
          'deviceName': deviceName,
        if (sourceId != null && sourceId!.isNotEmpty) 'sourceId': sourceId,
        if (profileId != null && profileId!.isNotEmpty) 'profileId': profileId,
        if (titleSlug != null && titleSlug!.trim().isNotEmpty)
          'titleSlug': titleSlug!.trim(),
        if (forceTakeover) 'forceTakeover': true,
      };
}

class PlaybackHeartbeatResponse {
  const PlaybackHeartbeatResponse({
    required this.ok,
    required this.expiresAt,
    this.refreshedTokens,
  });

  final bool ok;
  final DateTime expiresAt;
  final RefreshedPlaybackTokens? refreshedTokens;

  factory PlaybackHeartbeatResponse.fromJson(Map<String, dynamic> json) {
    final rawTokens = json['refreshedTokens'];
    final tokens = rawTokens is Map<String, dynamic>
        ? RefreshedPlaybackTokens.fromJson(rawTokens)
        : (rawTokens is Map
            ? RefreshedPlaybackTokens.fromJson(
                Map<String, dynamic>.from(rawTokens),
              )
            : null);
    return PlaybackHeartbeatResponse(
      ok: (json['ok'] as bool?) ?? false,
      expiresAt: DateTime.parse(json['expiresAt'] as String),
      refreshedTokens: (tokens != null && !tokens.isEmpty) ? tokens : null,
    );
  }
}
