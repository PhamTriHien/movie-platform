class AppSettings {
  const AppSettings({
    this.preferredServerLanguage = 'vietsub',
    this.defaultQuality = 'auto',
    this.autoPlayNext = true,
    this.autoSkipIntro = false,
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

  final String preferredServerLanguage;
  final String defaultQuality;
  final bool autoPlayNext;
  final bool autoSkipIntro;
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

  static String? _normalizeOptionalString(Object? raw) {
    final value = raw?.toString().trim();
    return (value != null && value.isNotEmpty) ? value : null;
  }

  AppSettings copyWith({
    String? preferredServerLanguage,
    String? defaultQuality,
    bool? autoPlayNext,
    bool? autoSkipIntro,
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
  }) {
    return AppSettings(
      preferredServerLanguage:
          preferredServerLanguage ?? this.preferredServerLanguage,
      defaultQuality: defaultQuality ?? this.defaultQuality,
      autoPlayNext: autoPlayNext ?? this.autoPlayNext,
      autoSkipIntro: autoSkipIntro ?? this.autoSkipIntro,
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
    );
  }

  Map<String, dynamic> toJson() => {
        'preferredServerLanguage': preferredServerLanguage,
        'defaultQuality': defaultQuality,
        'autoPlayNext': autoPlayNext,
        'autoSkipIntro': autoSkipIntro,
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
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final rawLang = json['preferredServerLanguage']?.toString();
    final rawQuality = json['defaultQuality']?.toString();
    final rawFitMode = json['fitMode']?.toString();
    final rawAudioMode = json['audioEnhancementMode']?.toString();
    final rawFontSize = (json['subtitleFontSize'] as num?)?.toDouble() ?? 22.0;
    final rawOpacity = (json['subtitleBgOpacity'] as num?)?.toDouble() ?? 0.65;
    final rawBottomOffset = (json['subtitleBottomOffset'] as num?)?.toDouble();
    final rawColor = (json['subtitleColorHex'] as num?)?.toInt() ?? 0xFFFFFFFF;
    final rawSpeed = (json['playbackSpeed'] as num?)?.toDouble();
    final rawVolume = (json['volume'] as num?)?.toDouble();
    final rawDelayMs = (json['subtitleDelayMs'] as num?)?.toInt() ?? 0;

    return AppSettings(
      preferredServerLanguage: allowedServerLanguages.contains(rawLang)
          ? rawLang!
          : 'vietsub',
      defaultQuality:
          allowedQualities.contains(rawQuality) ? rawQuality! : 'auto',
      autoPlayNext: (json['autoPlayNext'] as bool?) ?? true,
      autoSkipIntro: (json['autoSkipIntro'] as bool?) ?? false,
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
    );
  }
}
