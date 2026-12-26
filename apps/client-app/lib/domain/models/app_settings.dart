class AppSettings {
  const AppSettings({
    this.preferredServerLanguage = 'vietsub',
    this.defaultQuality = 'auto',
    this.autoPlayNext = true,
    this.autoSkipIntro = false,
    this.autoSkipRecap = false,
    this.multiSpeakerDubbing = true,
    this.ambientCinemaGlow = true,
    this.audioEnhancementMode = 'normal',
    this.subtitleFontSize = 22.0,
    this.subtitleColorHex = 0xFFFFFFFF,
    this.subtitleBgOpacity = 0.65,
    this.subtitleOutlineEnabled = true,
    this.subtitleBottomOffset = 0.0,
    this.playbackSpeed = 1.0,
    this.volume = 1.0,
    this.isMuted = false,
    this.fitMode = 'contain',
    this.preferredAudioLanguage,
    this.subtitlesEnabled = true,
    this.preferredSubtitleLanguage,
    this.subtitleDelayMs = 0,
    this.aiDubVoice,
    this.themeSurfaceMode = 'default',
    this.accentColorKey = 'gold',
    this.downloadQuality = 'auto',
    this.downloadOnWifiOnly = false,
    this.smartDownloadsEnabled = false,
    this.shortsAutoAdvance = false,
    this.episodeSubtitleDelayMs = const <String, int>{},
  });

  static const List<String> allowedServerLanguages = [
    'vietsub',
    'thuyet-minh',
    'long-tieng',
  ];

  static const List<String> allowedQualities = [
    'auto',
    '1080p',
    '720p',
    '480p',
  ];

  static const List<String> allowedFitModes = [
    'contain',
    'cover',
    'fill',
  ];

  static const List<String> allowedAudioEnhancementModes = [
    'normal',
    'loudness',
    'night',
    'boost',
  ];

  static const List<String> allowedThemeSurfaceModes = [
    'default',
    'oled',
  ];

  static const List<String> allowedAccentColorKeys = [
    'gold',
    'crimson',
    'cyan',
    'emerald',
    'violet',
  ];

  static const int maxEpisodeSubtitleDelayEntries = 50;

  final String preferredServerLanguage;
  final String defaultQuality;
  final bool autoPlayNext;
  final bool autoSkipIntro;
  final bool autoSkipRecap;
  final bool multiSpeakerDubbing;
  final bool ambientCinemaGlow;
  final String audioEnhancementMode;
  final double subtitleFontSize;
  final int subtitleColorHex;
  final double subtitleBgOpacity;
  final bool subtitleOutlineEnabled;
  final double subtitleBottomOffset;
  final double playbackSpeed;
  final double volume;
  final bool isMuted;
  final String fitMode;
  final String? preferredAudioLanguage;
  final bool subtitlesEnabled;
  final String? preferredSubtitleLanguage;
  final int subtitleDelayMs;
  final String? aiDubVoice;
  final String themeSurfaceMode;
  final String accentColorKey;
  final String downloadQuality;
  final bool downloadOnWifiOnly;
  final bool smartDownloadsEnabled;
  final bool shortsAutoAdvance;
  final Map<String, int> episodeSubtitleDelayMs;

  static String? _normalizeOptionalString(Object? raw) {
    final value = raw?.toString().trim();
    return (value != null && value.isNotEmpty) ? value : null;
  }

  static Map<String, int> _sanitizeEpisodeSubtitleDelays(
    Map<Object?, Object?>? raw,
  ) {
    if (raw == null || raw.isEmpty) {
      return const <String, int>{};
    }
    final deduped = <String, int>{};
    for (final entry in raw.entries) {
      final key = entry.key?.toString().trim() ?? '';
      if (key.isEmpty) continue;
      final value = entry.value;
      final parsed = value is num
          ? value.toInt()
          : int.tryParse(value?.toString().trim() ?? '');
      if (parsed == null) continue;
      deduped.remove(key);
      deduped[key] = parsed.clamp(-10000, 10000);
    }
    if (deduped.isEmpty) {
      return const <String, int>{};
    }
    final entries = deduped.entries.toList(growable: false);
    final sliced = entries.length > maxEpisodeSubtitleDelayEntries
        ? entries.sublist(entries.length - maxEpisodeSubtitleDelayEntries)
        : entries;
    return Map<String, int>.unmodifiable(Map<String, int>.fromEntries(sliced));
  }

  static bool _intMapEquals(Map<String, int> a, Map<String, int> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }

  AppSettings copyWith({
    String? preferredServerLanguage,
    String? defaultQuality,
    bool? autoPlayNext,
    bool? autoSkipIntro,
    bool? autoSkipRecap,
    bool? multiSpeakerDubbing,
    bool? ambientCinemaGlow,
    String? audioEnhancementMode,
    double? subtitleFontSize,
    int? subtitleColorHex,
    double? subtitleBgOpacity,
    bool? subtitleOutlineEnabled,
    double? subtitleBottomOffset,
    double? playbackSpeed,
    double? volume,
    bool? isMuted,
    String? fitMode,
    String? preferredAudioLanguage,
    bool? subtitlesEnabled,
    String? preferredSubtitleLanguage,
    int? subtitleDelayMs,
    String? aiDubVoice,
    String? themeSurfaceMode,
    String? accentColorKey,
    String? downloadQuality,
    bool? downloadOnWifiOnly,
    bool? smartDownloadsEnabled,
    bool? shortsAutoAdvance,
    Map<String, int>? episodeSubtitleDelayMs,
  }) {
    return AppSettings(
      preferredServerLanguage:
          preferredServerLanguage ?? this.preferredServerLanguage,
      defaultQuality: defaultQuality ?? this.defaultQuality,
      autoPlayNext: autoPlayNext ?? this.autoPlayNext,
      autoSkipIntro: autoSkipIntro ?? this.autoSkipIntro,
      autoSkipRecap: autoSkipRecap ?? this.autoSkipRecap,
      multiSpeakerDubbing: multiSpeakerDubbing ?? this.multiSpeakerDubbing,
      ambientCinemaGlow: ambientCinemaGlow ?? this.ambientCinemaGlow,
      audioEnhancementMode:
          allowedAudioEnhancementModes.contains(audioEnhancementMode)
              ? audioEnhancementMode!
              : this.audioEnhancementMode,
      subtitleFontSize: subtitleFontSize ?? this.subtitleFontSize,
      subtitleColorHex: subtitleColorHex ?? this.subtitleColorHex,
      subtitleBgOpacity: subtitleBgOpacity ?? this.subtitleBgOpacity,
      subtitleOutlineEnabled:
          subtitleOutlineEnabled ?? this.subtitleOutlineEnabled,
      subtitleBottomOffset:
          (subtitleBottomOffset ?? this.subtitleBottomOffset)
              .clamp(0.0, 120.0)
              .toDouble(),
      playbackSpeed: (playbackSpeed ?? this.playbackSpeed).clamp(0.5, 2.0),
      volume: (volume ?? this.volume).clamp(0.0, 1.0),
      isMuted: isMuted ?? this.isMuted,
      fitMode: allowedFitModes.contains(fitMode) ? fitMode! : this.fitMode,
      preferredAudioLanguage:
          preferredAudioLanguage ?? this.preferredAudioLanguage,
      subtitlesEnabled: subtitlesEnabled ?? this.subtitlesEnabled,
      preferredSubtitleLanguage:
          preferredSubtitleLanguage ?? this.preferredSubtitleLanguage,
      subtitleDelayMs:
          (subtitleDelayMs ?? this.subtitleDelayMs).clamp(-10000, 10000),
      aiDubVoice: aiDubVoice ?? this.aiDubVoice,
      themeSurfaceMode: allowedThemeSurfaceModes.contains(themeSurfaceMode)
          ? themeSurfaceMode!
          : this.themeSurfaceMode,
      accentColorKey: allowedAccentColorKeys.contains(accentColorKey)
          ? accentColorKey!
          : this.accentColorKey,
      downloadQuality: allowedQualities.contains(downloadQuality)
          ? downloadQuality!
          : this.downloadQuality,
      downloadOnWifiOnly: downloadOnWifiOnly ?? this.downloadOnWifiOnly,
      smartDownloadsEnabled:
          smartDownloadsEnabled ?? this.smartDownloadsEnabled,
      shortsAutoAdvance: shortsAutoAdvance ?? this.shortsAutoAdvance,
      episodeSubtitleDelayMs: episodeSubtitleDelayMs != null
          ? _sanitizeEpisodeSubtitleDelays(episodeSubtitleDelayMs)
          : this.episodeSubtitleDelayMs,
    );
  }

  Map<String, dynamic> toJson() => {
        'preferredServerLanguage': preferredServerLanguage,
        'defaultQuality': defaultQuality,
        'autoPlayNext': autoPlayNext,
        'autoSkipIntro': autoSkipIntro,
        'autoSkipRecap': autoSkipRecap,
        'multiSpeakerDubbing': multiSpeakerDubbing,
        'ambientCinemaGlow': ambientCinemaGlow,
        'audioEnhancementMode': audioEnhancementMode,
        'subtitleFontSize': subtitleFontSize,
        'subtitleColorHex': subtitleColorHex,
        'subtitleBgOpacity': subtitleBgOpacity,
        'subtitleOutlineEnabled': subtitleOutlineEnabled,
        'subtitleBottomOffset': subtitleBottomOffset,
        'playbackSpeed': playbackSpeed,
        'volume': volume,
        'isMuted': isMuted,
        'fitMode': fitMode,
        if (preferredAudioLanguage != null &&
            preferredAudioLanguage!.isNotEmpty)
          'preferredAudioLanguage': preferredAudioLanguage,
        'subtitlesEnabled': subtitlesEnabled,
        if (preferredSubtitleLanguage != null &&
            preferredSubtitleLanguage!.isNotEmpty)
          'preferredSubtitleLanguage': preferredSubtitleLanguage,
        'subtitleDelayMs': subtitleDelayMs,
        if (aiDubVoice != null && aiDubVoice!.isNotEmpty)
          'aiDubVoice': aiDubVoice,
        'themeSurfaceMode': themeSurfaceMode,
        'accentColorKey': accentColorKey,
        'downloadQuality': downloadQuality,
        'downloadOnWifiOnly': downloadOnWifiOnly,
        'smartDownloadsEnabled': smartDownloadsEnabled,
        'shortsAutoAdvance': shortsAutoAdvance,
        'episodeSubtitleDelayMs': episodeSubtitleDelayMs,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final rawLang = json['preferredServerLanguage']?.toString();
    final rawQuality = json['defaultQuality']?.toString();
    final rawFitMode = json['fitMode']?.toString();
    final rawAudioMode = json['audioEnhancementMode']?.toString();
    final rawSurfaceMode = json['themeSurfaceMode']?.toString();
    final rawAccentKey = json['accentColorKey']?.toString();
    final rawDownloadQuality = json['downloadQuality']?.toString();
    final rawFontSize = (json['subtitleFontSize'] as num?)?.toDouble() ?? 22.0;
    final rawOpacity = (json['subtitleBgOpacity'] as num?)?.toDouble() ?? 0.65;
    final rawBottomOffset = (json['subtitleBottomOffset'] as num?)?.toDouble();
    final rawColor = (json['subtitleColorHex'] as num?)?.toInt() ?? 0xFFFFFFFF;
    final rawSpeed = (json['playbackSpeed'] as num?)?.toDouble();
    final rawVolume = (json['volume'] as num?)?.toDouble();
    final rawDelayMs = (json['subtitleDelayMs'] as num?)?.toInt() ?? 0;
    final rawEpisodeDelays = json['episodeSubtitleDelayMs'];

    return AppSettings(
      preferredServerLanguage: allowedServerLanguages.contains(rawLang)
          ? rawLang!
          : 'vietsub',
      defaultQuality:
          allowedQualities.contains(rawQuality) ? rawQuality! : 'auto',
      autoPlayNext: (json['autoPlayNext'] as bool?) ?? true,
      autoSkipIntro: (json['autoSkipIntro'] as bool?) ?? false,
      autoSkipRecap: (json['autoSkipRecap'] as bool?) ?? false,
      multiSpeakerDubbing: (json['multiSpeakerDubbing'] as bool?) ?? true,
      ambientCinemaGlow: (json['ambientCinemaGlow'] as bool?) ?? true,
      audioEnhancementMode: allowedAudioEnhancementModes.contains(rawAudioMode)
          ? rawAudioMode!
          : 'normal',
      subtitleFontSize: rawFontSize.clamp(12.0, 40.0),
      subtitleColorHex: rawColor,
      subtitleBgOpacity: rawOpacity.clamp(0.0, 1.0),
      subtitleOutlineEnabled: (json['subtitleOutlineEnabled'] as bool?) ?? true,
      subtitleBottomOffset:
          rawBottomOffset != null && rawBottomOffset.isFinite
              ? rawBottomOffset.clamp(0.0, 120.0).toDouble()
              : 0.0,
      playbackSpeed:
          rawSpeed != null && rawSpeed.isFinite ? rawSpeed.clamp(0.5, 2.0) : 1.0,
      volume: rawVolume != null && rawVolume.isFinite
          ? rawVolume.clamp(0.0, 1.0)
          : 1.0,
      isMuted: (json['isMuted'] as bool?) ?? false,
      fitMode: allowedFitModes.contains(rawFitMode) ? rawFitMode! : 'contain',
      preferredAudioLanguage:
          _normalizeOptionalString(json['preferredAudioLanguage']),
      subtitlesEnabled: (json['subtitlesEnabled'] as bool?) ?? true,
      preferredSubtitleLanguage:
          _normalizeOptionalString(json['preferredSubtitleLanguage']),
      subtitleDelayMs: rawDelayMs.clamp(-10000, 10000),
      aiDubVoice: _normalizeOptionalString(json['aiDubVoice']),
      themeSurfaceMode: allowedThemeSurfaceModes.contains(rawSurfaceMode)
          ? rawSurfaceMode!
          : 'default',
      accentColorKey: allowedAccentColorKeys.contains(rawAccentKey)
          ? rawAccentKey!
          : 'gold',
      downloadQuality: allowedQualities.contains(rawDownloadQuality)
          ? rawDownloadQuality!
          : 'auto',
      downloadOnWifiOnly: (json['downloadOnWifiOnly'] as bool?) ?? false,
      smartDownloadsEnabled: (json['smartDownloadsEnabled'] as bool?) ?? false,
      shortsAutoAdvance: (json['shortsAutoAdvance'] as bool?) ?? false,
      episodeSubtitleDelayMs: rawEpisodeDelays is Map
          ? _sanitizeEpisodeSubtitleDelays(rawEpisodeDelays)
          : const <String, int>{},
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AppSettings &&
        other.preferredServerLanguage == preferredServerLanguage &&
        other.defaultQuality == defaultQuality &&
        other.autoPlayNext == autoPlayNext &&
        other.autoSkipIntro == autoSkipIntro &&
        other.autoSkipRecap == autoSkipRecap &&
        other.multiSpeakerDubbing == multiSpeakerDubbing &&
        other.ambientCinemaGlow == ambientCinemaGlow &&
        other.audioEnhancementMode == audioEnhancementMode &&
        other.subtitleFontSize == subtitleFontSize &&
        other.subtitleColorHex == subtitleColorHex &&
        other.subtitleBgOpacity == subtitleBgOpacity &&
        other.subtitleOutlineEnabled == subtitleOutlineEnabled &&
        other.subtitleBottomOffset == subtitleBottomOffset &&
        other.playbackSpeed == playbackSpeed &&
        other.volume == volume &&
        other.isMuted == isMuted &&
        other.fitMode == fitMode &&
        other.preferredAudioLanguage == preferredAudioLanguage &&
        other.subtitlesEnabled == subtitlesEnabled &&
        other.preferredSubtitleLanguage == preferredSubtitleLanguage &&
        other.subtitleDelayMs == subtitleDelayMs &&
        other.aiDubVoice == aiDubVoice &&
        other.themeSurfaceMode == themeSurfaceMode &&
        other.accentColorKey == accentColorKey &&
        other.downloadQuality == downloadQuality &&
        other.downloadOnWifiOnly == downloadOnWifiOnly &&
        other.smartDownloadsEnabled == smartDownloadsEnabled &&
        other.shortsAutoAdvance == shortsAutoAdvance &&
        _intMapEquals(other.episodeSubtitleDelayMs, episodeSubtitleDelayMs);
  }

  @override
  int get hashCode => Object.hashAll([
        preferredServerLanguage,
        defaultQuality,
        autoPlayNext,
        autoSkipIntro,
        autoSkipRecap,
        multiSpeakerDubbing,
        ambientCinemaGlow,
        audioEnhancementMode,
        subtitleFontSize,
        subtitleColorHex,
        subtitleBgOpacity,
        subtitleOutlineEnabled,
        subtitleBottomOffset,
        playbackSpeed,
        volume,
        isMuted,
        fitMode,
        preferredAudioLanguage,
        subtitlesEnabled,
        preferredSubtitleLanguage,
        subtitleDelayMs,
        aiDubVoice,
        themeSurfaceMode,
        accentColorKey,
        downloadQuality,
        downloadOnWifiOnly,
        smartDownloadsEnabled,
        shortsAutoAdvance,
        Object.hashAllUnordered(
          episodeSubtitleDelayMs.entries
              .map((e) => Object.hash(e.key, e.value)),
        ),
      ]);
}
