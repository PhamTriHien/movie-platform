class AppSettings {
  const AppSettings({
    this.preferredServerLanguage = 'vietsub',
    this.defaultQuality = 'auto',
    this.autoPlayNext = true,
    this.subtitleFontSize = 22.0,
    this.subtitleColorHex = 0xFFFFFFFF,
    this.subtitleBgOpacity = 0.65,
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

  final String preferredServerLanguage;
  final String defaultQuality;
  final bool autoPlayNext;
  final double subtitleFontSize;
  final int subtitleColorHex;
  final double subtitleBgOpacity;

  AppSettings copyWith({
    String? preferredServerLanguage,
    String? defaultQuality,
    bool? autoPlayNext,
    double? subtitleFontSize,
    int? subtitleColorHex,
    double? subtitleBgOpacity,
  }) {
    return AppSettings(
      preferredServerLanguage:
          preferredServerLanguage ?? this.preferredServerLanguage,
      defaultQuality: defaultQuality ?? this.defaultQuality,
      autoPlayNext: autoPlayNext ?? this.autoPlayNext,
      subtitleFontSize: subtitleFontSize ?? this.subtitleFontSize,
      subtitleColorHex: subtitleColorHex ?? this.subtitleColorHex,
      subtitleBgOpacity: subtitleBgOpacity ?? this.subtitleBgOpacity,
    );
  }

  Map<String, dynamic> toJson() => {
        'preferredServerLanguage': preferredServerLanguage,
        'defaultQuality': defaultQuality,
        'autoPlayNext': autoPlayNext,
        'subtitleFontSize': subtitleFontSize,
        'subtitleColorHex': subtitleColorHex,
        'subtitleBgOpacity': subtitleBgOpacity,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final rawLang = json['preferredServerLanguage']?.toString();
    final rawQuality = json['defaultQuality']?.toString();
    final rawFontSize = (json['subtitleFontSize'] as num?)?.toDouble() ?? 22.0;
    final rawOpacity = (json['subtitleBgOpacity'] as num?)?.toDouble() ?? 0.65;
    final rawColor = (json['subtitleColorHex'] as num?)?.toInt() ?? 0xFFFFFFFF;

    return AppSettings(
      preferredServerLanguage: allowedServerLanguages.contains(rawLang)
          ? rawLang!
          : 'vietsub',
      defaultQuality:
          allowedQualities.contains(rawQuality) ? rawQuality! : 'auto',
      autoPlayNext: (json['autoPlayNext'] as bool?) ?? true,
      subtitleFontSize: rawFontSize.clamp(12.0, 40.0),
      subtitleColorHex: rawColor,
      subtitleBgOpacity: rawOpacity.clamp(0.0, 1.0),
    );
  }
}
