class AppSettings {
  const AppSettings({
    this.preferredServerLanguage = 'vietsub',
    this.defaultQuality = 'auto',
    this.autoPlayNext = true,
    this.autoSkipIntro = false,
    this.autoSkipRecap = false,
    this.autoSkipOutro = false,
    this.bingeCountdownSeconds = 5,
    this.multiSpeakerDubbing = true,
    this.ambientCinemaGlow = true,
    this.audioEnhancementMode = 'normal',
    this.audioEqGainsDb = defaultAudioEqGainsDb,
    this.subtitleFontSize = 22.0,
    this.subtitleColorHex = 0xFFFFFFFF,
    this.subtitleBgOpacity = 0.65,
    this.subtitleOutlineEnabled = true,
    this.subtitleBottomOffset = 0.0,
    this.subtitleFontFamily = 'sans',
    this.subtitleEdgeStyle = 'outline',
    this.subtitleBackgroundColorHex = 0x000000,
    this.secondarySubtitleScale = 0.85,
    this.secondarySubtitleColorHex = 0xFFE2E8F0,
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
    this.minimizeToTray = false,
    this.tasteGenres = const <String>[],
    this.tastePickerDismissed = false,
    this.quietHoursStartHour,
    this.quietHoursEndHour,
    this.mutedNotificationTypes = const <String>[],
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

  static const List<int> allowedBingeCountdownSeconds = [0, 3, 5, 10];

  static const List<String> allowedSubtitleFontFamilies = [
    'sans',
    'serif',
    'rounded',
    'mono',
  ];

  static const List<String> allowedSubtitleEdgeStyles = [
    'none',
    'shadow',
    'outline',
    'raised',
  ];

  static const int audioEqBandCount = 5;
  static const List<double> defaultAudioEqGainsDb = <double>[0, 0, 0, 0, 0];

  static const int maxEpisodeSubtitleDelayEntries = 50;

  final String preferredServerLanguage;
  final String defaultQuality;
  final bool autoPlayNext;
  final bool autoSkipIntro;
  final bool autoSkipRecap;
  final bool autoSkipOutro;
  final int bingeCountdownSeconds;
  final bool multiSpeakerDubbing;
  final bool ambientCinemaGlow;
  final String audioEnhancementMode;
  final List<double> audioEqGainsDb;
  final double subtitleFontSize;
  final int subtitleColorHex;
  final double subtitleBgOpacity;
  final bool subtitleOutlineEnabled;
  final double subtitleBottomOffset;
  final String subtitleFontFamily;
  final String subtitleEdgeStyle;
  final int subtitleBackgroundColorHex;
  final double secondarySubtitleScale;
  final int secondarySubtitleColorHex;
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
  final bool minimizeToTray;
  final List<String> tasteGenres;
  final bool tastePickerDismissed;
  final int? quietHoursStartHour;
  final int? quietHoursEndHour;
  final List<String> mutedNotificationTypes;
  final Map<String, int> episodeSubtitleDelayMs;

  bool isInQuietHours([DateTime? now]) {
    final start = quietHoursStartHour;
    final end = quietHoursEndHour;
    if (start == null || end == null) return false;
    final normalizedStart = start.clamp(0, 23);
    final normalizedEnd = end.clamp(0, 23);
    if (normalizedStart == normalizedEnd) return false;
    final hour = (now ?? DateTime.now()).hour;
    if (normalizedStart < normalizedEnd) {
      return hour >= normalizedStart && hour < normalizedEnd;
    }
    return hour >= normalizedStart || hour < normalizedEnd;
  }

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

  static int _normalizeBingeCountdownSeconds(int? raw, {int fallback = 5}) {
    if (raw == null) return fallback;
    if (allowedBingeCountdownSeconds.contains(raw)) return raw;
    var best = allowedBingeCountdownSeconds.first;
    var bestDiff = (raw - best).abs();
    for (final candidate in allowedBingeCountdownSeconds.skip(1)) {
      final diff = (raw - candidate).abs();
      if (diff <= bestDiff) {
        best = candidate;
        bestDiff = diff;
      }
    }
    return best;
  }

  static List<double> _sanitizeAudioEqGains(Object? raw) {
    if (raw is! List || raw.isEmpty) {
      return defaultAudioEqGainsDb;
    }
    final bands = List<double>.filled(audioEqBandCount, 0.0);
    for (var i = 0; i < audioEqBandCount; i++) {
      if (i >= raw.length) break;
      final item = raw[i];
      final parsed = item is num
          ? item.toDouble()
          : double.tryParse(item?.toString().trim() ?? '');
      if (parsed != null && parsed.isFinite) {
        bands[i] = parsed.clamp(-12.0, 12.0).toDouble();
      }
    }
    return List<double>.unmodifiable(bands);
  }

  static List<String> _sanitizeStringList(Object? raw) {
    if (raw is! List || raw.isEmpty) {
      return const <String>[];
    }
    final deduped = <String>[];
    for (final entry in raw) {
      final value = entry?.toString().trim() ?? '';
      if (value.isNotEmpty && !deduped.contains(value)) {
        deduped.add(value);
      }
    }
    if (deduped.isEmpty) {
      return const <String>[];
    }
    return List<String>.unmodifiable(deduped);
  }

  static int? _normalizeQuietHour(Object? raw) {
    if (raw == null) return null;
    final parsed = raw is num
        ? raw.toInt()
        : int.tryParse(raw.toString().trim());
    if (parsed == null) return null;
    return parsed.clamp(0, 23);
  }

  static bool _doubleListEquals(List<double> a, List<double> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _stringListEquals(List<String> a, List<String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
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
    bool? autoSkipOutro,
    int? bingeCountdownSeconds,
    bool? multiSpeakerDubbing,
    bool? ambientCinemaGlow,
    String? audioEnhancementMode,
    List<double>? audioEqGainsDb,
    double? subtitleFontSize,
    int? subtitleColorHex,
    double? subtitleBgOpacity,
    bool? subtitleOutlineEnabled,
    double? subtitleBottomOffset,
    String? subtitleFontFamily,
    String? subtitleEdgeStyle,
    int? subtitleBackgroundColorHex,
    double? secondarySubtitleScale,
    int? secondarySubtitleColorHex,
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
    bool? minimizeToTray,
    List<String>? tasteGenres,
    bool? tastePickerDismissed,
    int? quietHoursStartHour,
    int? quietHoursEndHour,
    bool clearQuietHours = false,
    List<String>? mutedNotificationTypes,
    Map<String, int>? episodeSubtitleDelayMs,
  }) {
    return AppSettings(
      preferredServerLanguage:
          preferredServerLanguage ?? this.preferredServerLanguage,
      defaultQuality: defaultQuality ?? this.defaultQuality,
      autoPlayNext: autoPlayNext ?? this.autoPlayNext,
      autoSkipIntro: autoSkipIntro ?? this.autoSkipIntro,
      autoSkipRecap: autoSkipRecap ?? this.autoSkipRecap,
      autoSkipOutro: autoSkipOutro ?? this.autoSkipOutro,
      bingeCountdownSeconds: bingeCountdownSeconds != null
          ? _normalizeBingeCountdownSeconds(bingeCountdownSeconds)
          : this.bingeCountdownSeconds,
      multiSpeakerDubbing: multiSpeakerDubbing ?? this.multiSpeakerDubbing,
      ambientCinemaGlow: ambientCinemaGlow ?? this.ambientCinemaGlow,
      audioEnhancementMode:
          allowedAudioEnhancementModes.contains(audioEnhancementMode)
              ? audioEnhancementMode!
              : this.audioEnhancementMode,
      audioEqGainsDb: audioEqGainsDb != null
          ? _sanitizeAudioEqGains(audioEqGainsDb)
          : this.audioEqGainsDb,
      subtitleFontSize: subtitleFontSize ?? this.subtitleFontSize,
      subtitleColorHex: subtitleColorHex ?? this.subtitleColorHex,
      subtitleBgOpacity: subtitleBgOpacity ?? this.subtitleBgOpacity,
      subtitleOutlineEnabled:
          subtitleOutlineEnabled ?? this.subtitleOutlineEnabled,
      subtitleBottomOffset:
          (subtitleBottomOffset ?? this.subtitleBottomOffset)
              .clamp(0.0, 120.0)
              .toDouble(),
      subtitleFontFamily:
          allowedSubtitleFontFamilies.contains(subtitleFontFamily)
              ? subtitleFontFamily!
              : this.subtitleFontFamily,
      subtitleEdgeStyle: allowedSubtitleEdgeStyles.contains(subtitleEdgeStyle)
          ? subtitleEdgeStyle!
          : this.subtitleEdgeStyle,
      subtitleBackgroundColorHex:
          subtitleBackgroundColorHex ?? this.subtitleBackgroundColorHex,
      secondarySubtitleScale:
          (secondarySubtitleScale ?? this.secondarySubtitleScale)
              .clamp(0.5, 1.5)
              .toDouble(),
      secondarySubtitleColorHex:
          secondarySubtitleColorHex ?? this.secondarySubtitleColorHex,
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
      minimizeToTray: minimizeToTray ?? this.minimizeToTray,
      tasteGenres: tasteGenres != null
          ? _sanitizeStringList(tasteGenres)
          : this.tasteGenres,
      tastePickerDismissed:
          tastePickerDismissed ?? this.tastePickerDismissed,
      quietHoursStartHour: clearQuietHours
          ? null
          : (quietHoursStartHour != null
              ? quietHoursStartHour.clamp(0, 23)
              : this.quietHoursStartHour),
      quietHoursEndHour: clearQuietHours
          ? null
          : (quietHoursEndHour != null
              ? quietHoursEndHour.clamp(0, 23)
              : this.quietHoursEndHour),
      mutedNotificationTypes: mutedNotificationTypes != null
          ? _sanitizeStringList(mutedNotificationTypes)
          : this.mutedNotificationTypes,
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
        'autoSkipOutro': autoSkipOutro,
        'bingeCountdownSeconds': bingeCountdownSeconds,
        'multiSpeakerDubbing': multiSpeakerDubbing,
        'ambientCinemaGlow': ambientCinemaGlow,
        'audioEnhancementMode': audioEnhancementMode,
        'audioEqGainsDb': audioEqGainsDb,
        'subtitleFontSize': subtitleFontSize,
        'subtitleColorHex': subtitleColorHex,
        'subtitleBgOpacity': subtitleBgOpacity,
        'subtitleOutlineEnabled': subtitleOutlineEnabled,
        'subtitleBottomOffset': subtitleBottomOffset,
        'subtitleFontFamily': subtitleFontFamily,
        'subtitleEdgeStyle': subtitleEdgeStyle,
        'subtitleBackgroundColorHex': subtitleBackgroundColorHex,
        'secondarySubtitleScale': secondarySubtitleScale,
        'secondarySubtitleColorHex': secondarySubtitleColorHex,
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
        'minimizeToTray': minimizeToTray,
        'tasteGenres': tasteGenres,
        'tastePickerDismissed': tastePickerDismissed,
        if (quietHoursStartHour != null)
          'quietHoursStartHour': quietHoursStartHour,
        if (quietHoursEndHour != null) 'quietHoursEndHour': quietHoursEndHour,
        'mutedNotificationTypes': mutedNotificationTypes,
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
    final rawSubtitleFontFamily = json['subtitleFontFamily']?.toString();
    final rawSubtitleEdgeStyle = json['subtitleEdgeStyle']?.toString();
    final rawBingeCountdown = (json['bingeCountdownSeconds'] as num?)?.toInt();
    final rawFontSize = (json['subtitleFontSize'] as num?)?.toDouble() ?? 22.0;
    final rawOpacity = (json['subtitleBgOpacity'] as num?)?.toDouble() ?? 0.65;
    final rawBottomOffset = (json['subtitleBottomOffset'] as num?)?.toDouble();
    final rawColor = (json['subtitleColorHex'] as num?)?.toInt() ?? 0xFFFFFFFF;
    final rawBgColor =
        (json['subtitleBackgroundColorHex'] as num?)?.toInt() ?? 0x000000;
    final rawSecondaryScale =
        (json['secondarySubtitleScale'] as num?)?.toDouble();
    final rawSecondaryColor =
        (json['secondarySubtitleColorHex'] as num?)?.toInt() ?? 0xFFE2E8F0;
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
      autoSkipOutro: (json['autoSkipOutro'] as bool?) ?? false,
      bingeCountdownSeconds:
          _normalizeBingeCountdownSeconds(rawBingeCountdown),
      multiSpeakerDubbing: (json['multiSpeakerDubbing'] as bool?) ?? true,
      ambientCinemaGlow: (json['ambientCinemaGlow'] as bool?) ?? true,
      audioEnhancementMode: allowedAudioEnhancementModes.contains(rawAudioMode)
          ? rawAudioMode!
          : 'normal',
      audioEqGainsDb: _sanitizeAudioEqGains(json['audioEqGainsDb']),
      subtitleFontSize: rawFontSize.clamp(12.0, 40.0),
      subtitleColorHex: rawColor,
      subtitleBgOpacity: rawOpacity.clamp(0.0, 1.0),
      subtitleOutlineEnabled: (json['subtitleOutlineEnabled'] as bool?) ?? true,
      subtitleBottomOffset:
          rawBottomOffset != null && rawBottomOffset.isFinite
              ? rawBottomOffset.clamp(0.0, 120.0).toDouble()
              : 0.0,
      subtitleFontFamily:
          allowedSubtitleFontFamilies.contains(rawSubtitleFontFamily)
              ? rawSubtitleFontFamily!
              : 'sans',
      subtitleEdgeStyle:
          allowedSubtitleEdgeStyles.contains(rawSubtitleEdgeStyle)
              ? rawSubtitleEdgeStyle!
              : 'outline',
      subtitleBackgroundColorHex: rawBgColor,
      secondarySubtitleScale:
          rawSecondaryScale != null && rawSecondaryScale.isFinite
              ? rawSecondaryScale.clamp(0.5, 1.5).toDouble()
              : 0.85,
      secondarySubtitleColorHex: rawSecondaryColor,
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
      minimizeToTray: (json['minimizeToTray'] as bool?) ?? false,
      tasteGenres: _sanitizeStringList(json['tasteGenres']),
      tastePickerDismissed: (json['tastePickerDismissed'] as bool?) ?? false,
      quietHoursStartHour: _normalizeQuietHour(json['quietHoursStartHour']),
      quietHoursEndHour: _normalizeQuietHour(json['quietHoursEndHour']),
      mutedNotificationTypes:
          _sanitizeStringList(json['mutedNotificationTypes']),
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
        other.autoSkipOutro == autoSkipOutro &&
        other.bingeCountdownSeconds == bingeCountdownSeconds &&
        other.multiSpeakerDubbing == multiSpeakerDubbing &&
        other.ambientCinemaGlow == ambientCinemaGlow &&
        other.audioEnhancementMode == audioEnhancementMode &&
        _doubleListEquals(other.audioEqGainsDb, audioEqGainsDb) &&
        other.subtitleFontSize == subtitleFontSize &&
        other.subtitleColorHex == subtitleColorHex &&
        other.subtitleBgOpacity == subtitleBgOpacity &&
        other.subtitleOutlineEnabled == subtitleOutlineEnabled &&
        other.subtitleBottomOffset == subtitleBottomOffset &&
        other.subtitleFontFamily == subtitleFontFamily &&
        other.subtitleEdgeStyle == subtitleEdgeStyle &&
        other.subtitleBackgroundColorHex == subtitleBackgroundColorHex &&
        other.secondarySubtitleScale == secondarySubtitleScale &&
        other.secondarySubtitleColorHex == secondarySubtitleColorHex &&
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
        other.minimizeToTray == minimizeToTray &&
        _stringListEquals(other.tasteGenres, tasteGenres) &&
        other.tastePickerDismissed == tastePickerDismissed &&
        other.quietHoursStartHour == quietHoursStartHour &&
        other.quietHoursEndHour == quietHoursEndHour &&
        _stringListEquals(
          other.mutedNotificationTypes,
          mutedNotificationTypes,
        ) &&
        _intMapEquals(other.episodeSubtitleDelayMs, episodeSubtitleDelayMs);
  }

  @override
  int get hashCode => Object.hashAll([
        preferredServerLanguage,
        defaultQuality,
        autoPlayNext,
        autoSkipIntro,
        autoSkipRecap,
        autoSkipOutro,
        bingeCountdownSeconds,
        multiSpeakerDubbing,
        ambientCinemaGlow,
        audioEnhancementMode,
        Object.hashAll(audioEqGainsDb),
        subtitleFontSize,
        subtitleColorHex,
        subtitleBgOpacity,
        subtitleOutlineEnabled,
        subtitleBottomOffset,
        subtitleFontFamily,
        subtitleEdgeStyle,
        subtitleBackgroundColorHex,
        secondarySubtitleScale,
        secondarySubtitleColorHex,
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
        minimizeToTray,
        Object.hashAll(tasteGenres),
        tastePickerDismissed,
        quietHoursStartHour,
        quietHoursEndHour,
        Object.hashAll(mutedNotificationTypes),
        Object.hashAllUnordered(
          episodeSubtitleDelayMs.entries
              .map((e) => Object.hash(e.key, e.value)),
        ),
      ]);
}
