import 'title_models.dart';

class ViewerProfile {
  const ViewerProfile({
    required this.id,
    required this.name,
    required this.avatarColorHex,
    required this.isKids,
    required this.createdAt,
  });

  static const String defaultProfileId = 'default';

  final String id;
  final String name;
  final int avatarColorHex;
  final bool isKids;
  final DateTime createdAt;

  ViewerProfile copyWith({
    String? name,
    int? avatarColorHex,
    bool? isKids,
  }) {
    return ViewerProfile(
      id: id,
      name: name ?? this.name,
      avatarColorHex: avatarColorHex ?? this.avatarColorHex,
      isKids: isKids ?? this.isKids,
      createdAt: createdAt,
    );
  }

  Map<String, Object?> toDbMap() => {
        'id': id,
        'name': name,
        'avatar_color_hex': avatarColorHex,
        'is_kids': isKids ? 1 : 0,
        'created_at': createdAt.toUtc().toIso8601String(),
      };

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'avatarColorHex': avatarColorHex,
        'isKids': isKids,
        'createdAt': createdAt.toUtc().toIso8601String(),
      };

  factory ViewerProfile.fromJson(Map<String, dynamic> json) {
    return ViewerProfile(
      id: json['id']?.toString() ?? ViewerProfile.defaultProfileId,
      name: json['name']?.toString() ?? 'Chính',
      avatarColorHex: (json['avatarColorHex'] as num?)?.toInt() ?? 0xFFEAB308,
      isKids: (json['isKids'] as bool?) ?? false,
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.now().toUtc(),
    );
  }

  factory ViewerProfile.fromDbMap(Map<String, Object?> map) {
    return ViewerProfile(
      id: map['id'] as String,
      name: map['name'] as String,
      avatarColorHex: (map['avatar_color_hex'] as num?)?.toInt() ?? 0xFFEAB308,
      isKids: ((map['is_kids'] as num?)?.toInt() ?? 0) != 0,
      createdAt: DateTime.parse(map['created_at'] as String),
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

String _normalizeToken(String raw) {
  const replacements = {
    'à': 'a', 'á': 'a', 'ạ': 'a', 'ả': 'a', 'ã': 'a',
    'â': 'a', 'ầ': 'a', 'ấ': 'a', 'ậ': 'a', 'ẩ': 'a', 'ẫ': 'a',
    'ă': 'a', 'ằ': 'a', 'ắ': 'a', 'ặ': 'a', 'ẳ': 'a', 'ẵ': 'a',
    'è': 'e', 'é': 'e', 'ẹ': 'e', 'ẻ': 'e', 'ẽ': 'e',
    'ê': 'e', 'ề': 'e', 'ế': 'e', 'ệ': 'e', 'ể': 'e', 'ễ': 'e',
    'ì': 'i', 'í': 'i', 'ị': 'i', 'ỉ': 'i', 'ĩ': 'i',
    'ò': 'o', 'ó': 'o', 'ọ': 'o', 'ỏ': 'o', 'õ': 'o',
    'ô': 'o', 'ồ': 'o', 'ố': 'o', 'ộ': 'o', 'ổ': 'o', 'ỗ': 'o',
    'ơ': 'o', 'ờ': 'o', 'ớ': 'o', 'ợ': 'o', 'ở': 'o', 'ỡ': 'o',
    'ù': 'u', 'ú': 'u', 'ụ': 'u', 'ủ': 'u', 'ũ': 'u',
    'ư': 'u', 'ừ': 'u', 'ứ': 'u', 'ự': 'u', 'ử': 'u', 'ữ': 'u',
    'ỳ': 'y', 'ý': 'y', 'ỵ': 'y', 'ỷ': 'y', 'ỹ': 'y',
    'đ': 'd',
  };
  final lower = raw.trim().toLowerCase().replaceAll('-', ' ');
  final buf = StringBuffer();
  for (final code in lower.runes) {
    final ch = String.fromCharCode(code);
    buf.write(replacements[ch] ?? ch);
  }
  return buf.toString();
}

bool isKidsSafeTitle(TitleSummary title) {
  final age = (title.ageRating ?? '').trim().toUpperCase();
  if (age == '18+' || age == 'T18' || age == 'NC-17' || age == 'R' || age == 'C18') {
    return false;
  }

  var hasPreferred = false;
  for (final genre in title.genres) {
    final slugNorm = _normalizeToken(genre.slug);
    final nameNorm = _normalizeToken(genre.name);
    for (final blocked in _kidsBlockedTokens) {
      if (slugNorm.contains(blocked) || nameNorm.contains(blocked)) {
        return false;
      }
    }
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
