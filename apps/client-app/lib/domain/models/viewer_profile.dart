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
  }) : updatedAt = (updatedAt ?? createdAt).toUtc();

  static const String defaultProfileId = 'default';

  final String id;
  final String name;
  final int avatarColorHex;
  final bool isKids;
  final DateTime createdAt;
  final DateTime updatedAt;

  ViewerProfile copyWith({
    String? name,
    int? avatarColorHex,
    bool? isKids,
    DateTime? updatedAt,
  }) {
    return ViewerProfile(
      id: id,
      name: name ?? this.name,
      avatarColorHex: avatarColorHex ?? this.avatarColorHex,
      isKids: isKids ?? this.isKids,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object?> toDbMap() => {
        'id': id,
        'name': name,
        'avatar_color_hex': avatarColorHex,
        'is_kids': isKids ? 1 : 0,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'avatarColorHex': avatarColorHex,
        'isKids': isKids,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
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
    return ViewerProfile(
      id: (json['profileId'] ?? json['id'])?.toString() ??
          ViewerProfile.defaultProfileId,
      name: json['name']?.toString() ?? 'Chính',
      avatarColorHex:
          ((json['avatarColorHex'] ?? json['avatar_color_hex']) as num?)
                  ?.toInt() ??
              0xFFEAB308,
      isKids:
          (json['isKids'] as bool?) ?? (json['is_kids'] as bool?) ?? false,
      createdAt: created,
      updatedAt: updated,
    );
  }

  factory ViewerProfile.fromDbMap(Map<String, Object?> map) {
    final created = DateTime.parse(map['created_at'] as String);
    final updatedRaw = map['updated_at']?.toString();
    final updated = (updatedRaw != null && updatedRaw.isNotEmpty)
        ? (DateTime.tryParse(updatedRaw) ?? created)
        : created;
    return ViewerProfile(
      id: map['id'] as String,
      name: map['name'] as String,
      avatarColorHex: (map['avatar_color_hex'] as num?)?.toInt() ?? 0xFFEAB308,
      isKids: ((map['is_kids'] as num?)?.toInt() ?? 0) != 0,
      createdAt: created,
      updatedAt: updated,
    );
  }
}

const Set<String> _kidsBlockedTokens = {
  'kinh di',
  'horror',
  '18+',
  'tam ly 18',
  'hinh su',
  'crime',
  'chien tranh',
  'war',
  'giat gan',
  'thriller',
};

const Set<String> _kidsPreferredTokens = {
  'hoat hinh',
  'animation',
  'gia dinh',
  'family',
  'thieu nhi',
  'tre em',
  'kids',
  'hai huoc',
  'comedy',
  'phieu luu',
  'adventure',
  'am nhac',
  'music',
  'tai lieu',
  'documentary',
};

String _normalizeToken(String raw) => normalizeViText(raw);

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
  if (age == '18+' || age == 'T18' || age == 'NC-17' || age == 'R' || age == 'C18') {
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

  if (hasPreferred) return true;

  if (age == 'P' || age == 'G' || age == 'PG' || age == 'K') {
    return true;
  }

  // Allow animation titles detected via title/genres even if ageRating is omitted.
  final normalizedTitle = _normalizeToken(title.title);
  if (normalizedTitle.contains('hoat hinh') || normalizedTitle.contains('anime')) {
    return true;
  }

  return title.genres.isEmpty;
}
