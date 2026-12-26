import '../../ui/core/vi_text_matcher.dart';
import 'title_models.dart';

class ViewerProfile {
  ViewerProfile({
    required this.id,
    required this.name,
    required this.avatarColorHex,
    required this.isKids,
    required this.createdAt,
    DateTime? updatedAt,
    String? pinHash,
    String? maxMaturity,
  })  : updatedAt = (updatedAt ?? createdAt).toUtc(),
        pinHash = _normalizePinHash(pinHash),
        maxMaturity = normalizeMaturity(maxMaturity, isKids: isKids);

  static const String defaultProfileId = 'default';
  static const String maturityKids = 'kids';
  static const String maturityTeen = 'teen';
  static const String maturityAdult = 'adult';
  static const List<String> allowedMaturities = [
    maturityKids,
    maturityTeen,
    maturityAdult,
  ];

  final String id;
  final String name;
  final int avatarColorHex;
  final bool isKids;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? pinHash;
  final String maxMaturity;

  bool get hasPin => pinHash != null && pinHash!.isNotEmpty;

  static String? _normalizePinHash(String? raw) {
    final trimmed = raw?.trim();
    return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
  }

  static String normalizeMaturity(String? raw, {required bool isKids}) {
    final clean = raw?.trim().toLowerCase();
    if (isKids) return maturityKids;
    if (clean == maturityKids ||
        clean == maturityTeen ||
        clean == maturityAdult) {
      return clean!;
    }
    return maturityAdult;
  }

  ViewerProfile copyWith({
    String? name,
    int? avatarColorHex,
    bool? isKids,
    DateTime? updatedAt,
    String? pinHash,
    bool clearPinHash = false,
    String? maxMaturity,
  }) {
    final nextIsKids = isKids ?? this.isKids;
    final resolvedMaturity = maxMaturity ??
        (nextIsKids
            ? maturityKids
            : (this.isKids && !nextIsKids ? maturityAdult : this.maxMaturity));
    return ViewerProfile(
      id: id,
      name: name ?? this.name,
      avatarColorHex: avatarColorHex ?? this.avatarColorHex,
      isKids: nextIsKids,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      pinHash: clearPinHash ? null : (pinHash ?? this.pinHash),
      maxMaturity: resolvedMaturity,
    );
  }

  Map<String, Object?> toDbMap() => {
        'id': id,
        'name': name,
        'avatar_color_hex': avatarColorHex,
        'is_kids': isKids ? 1 : 0,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        'pin_hash': pinHash,
        'max_maturity': maxMaturity,
      };

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'avatarColorHex': avatarColorHex,
        'isKids': isKids,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'pinHash': pinHash,
        'maxMaturity': maxMaturity,
      };

  factory ViewerProfile.fromJson(Map<String, dynamic> json) {
    final created = DateTime.tryParse(
          (json['createdAt'] ?? json['created_at'])?.toString() ?? '',
        ) ??
        DateTime.now().toUtc();
    final updated = DateTime.tryParse(
          (json['updatedAt'] ?? json['updated_at'])?.toString() ?? '',
        ) ??
        created;
    final isKids =
        (json['isKids'] as bool?) ?? (json['is_kids'] as bool?) ?? false;
    final rawMaturity = (json['maxMaturity'] ?? json['max_maturity'])?.toString();
    final rawPinHash = (json['pinHash'] ?? json['pin_hash'])?.toString();
    return ViewerProfile(
      id: (json['profileId'] ?? json['id'])?.toString() ??
          ViewerProfile.defaultProfileId,
      name: json['name']?.toString() ?? 'Chính',
      avatarColorHex:
          ((json['avatarColorHex'] ?? json['avatar_color_hex']) as num?)
                  ?.toInt() ??
              0xFFEAB308,
      isKids: isKids || rawMaturity?.trim().toLowerCase() == maturityKids,
      createdAt: created,
      updatedAt: updated,
      pinHash: rawPinHash,
      maxMaturity: rawMaturity,
    );
  }

  factory ViewerProfile.fromDbMap(Map<String, Object?> map) {
    final created = DateTime.parse(map['created_at'] as String);
    final updatedRaw = map['updated_at']?.toString();
    final updated = (updatedRaw != null && updatedRaw.isNotEmpty)
        ? (DateTime.tryParse(updatedRaw) ?? created)
        : created;
    final isKids = ((map['is_kids'] as num?)?.toInt() ?? 0) != 0;
    final rawMaturity = map['max_maturity']?.toString();
    return ViewerProfile(
      id: map['id'] as String,
      name: map['name'] as String,
      avatarColorHex: (map['avatar_color_hex'] as num?)?.toInt() ?? 0xFFEAB308,
      isKids: isKids || rawMaturity?.trim().toLowerCase() == maturityKids,
      createdAt: created,
      updatedAt: updated,
      pinHash: map['pin_hash']?.toString(),
      maxMaturity: rawMaturity,
    );
  }
}

const Set<String> _kidsBlockedAgeRatings = {
  '16+',
  'T16',
  'C16',
  '18+',
  'T18',
  'C18',
  'NC-17',
  'R',
  'TV-MA',
  'TV-14',
};

final RegExp _kidsBlockedAgePattern = RegExp(
  r'^(?:16|18|t16|c16|t18|c18|nc-17|r|tv-ma|tv-14)(?:\b|\+|$)',
  caseSensitive: false,
);

const Set<String> _kidsBlockedTokens = {
  'kinh di',
  'horror',
  '18+',
  'tam ly 18',
  'phim 18',
  'adult',
  'erotic',
  'nguoi lon',
  'nhay cam',
  'hinh su',
  'crime',
  'chien tranh',
  'war',
  'giat gan',
  'thriller',
};

final RegExp _kidsBlockedTextPattern = RegExp(
  r'(?:\b(?:18\+|adult|erotic|porn|xxx|nsfw|gore|slasher)\b|phim\s*18|nguoi\s+lon)',
  caseSensitive: false,
);

const Set<String> _kidsPreferredTokens = {
  'hoat hinh',
  'animation',
  'anime',
  'gia dinh',
  'family',
  'thieu nhi',
  'tre em',
  'kids',
  'cartoon',
  'children',
  'hai huoc',
  'comedy',
  'phieu luu',
  'adventure',
  'am nhac',
  'music',
  'tai lieu',
  'documentary',
};

const Set<String> _kidsNoGenreAllowTokens = {
  'hoat hinh',
  'anime',
  'animation',
  'gia dinh',
  'family',
  'thieu nhi',
  'tre em',
  'kids',
  'cartoon',
  'children',
  'pixar',
  'disney',
  'doraemon',
  'pokemon',
};

String _normalizeToken(String raw) =>
    normalizeViText(raw).replaceAll('-', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

bool isKidsSafeGenre(Genre genre) {
  final slugNorm = _normalizeToken(genre.slug);
  final nameNorm = _normalizeToken(genre.name);
  for (final blocked in _kidsBlockedTokens) {
    if (slugNorm.contains(blocked) || nameNorm.contains(blocked)) {
      return false;
    }
  }
  return true;
}

bool isKidsSafeTitle(TitleSummary title) {
  final age = (title.ageRating ?? '').trim().toUpperCase();
  if (age.isNotEmpty &&
      (_kidsBlockedAgeRatings.contains(age) ||
          _kidsBlockedAgePattern.hasMatch(age))) {
    return false;
  }

  final rawTextNorm = _normalizeToken(
    '${title.title} ${title.originalTitle ?? ''} ${title.synopsis ?? ''}',
  );
  if (_kidsBlockedTextPattern.hasMatch(rawTextNorm) ||
      title.title.contains('18+') ||
      (title.originalTitle?.contains('18+') ?? false)) {
    return false;
  }

  var hasPreferred = false;
  for (final genre in title.genres) {
    if (!isKidsSafeGenre(genre)) {
      return false;
    }
    final slugNorm = _normalizeToken(genre.slug);
    final nameNorm = _normalizeToken(genre.name);
    for (final preferred in _kidsPreferredTokens) {
      if (slugNorm.contains(preferred) || nameNorm.contains(preferred)) {
        hasPreferred = true;
      }
    }
  }

  if (title.genres.isEmpty) {
    final indicatorText = _normalizeToken(
      '${title.title} ${title.originalTitle ?? ''} ${title.slug}',
    );
    for (final token in _kidsNoGenreAllowTokens) {
      if (indicatorText.contains(token)) {
        return true;
      }
    }
    return false;
  }

  if (hasPreferred) return true;

  if (age == 'P' || age == 'G' || age == 'PG' || age == 'K') {
    return true;
  }

  final normalizedTitle = _normalizeToken(
    '${title.title} ${title.originalTitle ?? ''} ${title.slug}',
  );
  for (final token in _kidsNoGenreAllowTokens) {
    if (normalizedTitle.contains(token)) {
      return true;
    }
  }

  return false;
}
