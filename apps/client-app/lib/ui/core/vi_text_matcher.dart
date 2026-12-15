const Map<String, String> _viDiacritics = {
  'à': 'a',
  'á': 'a',
  'ạ': 'a',
  'ả': 'a',
  'ã': 'a',
  'â': 'a',
  'ầ': 'a',
  'ấ': 'a',
  'ậ': 'a',
  'ẩ': 'a',
  'ẫ': 'a',
  'ă': 'a',
  'ằ': 'a',
  'ắ': 'a',
  'ặ': 'a',
  'ẳ': 'a',
  'ẵ': 'a',
  'è': 'e',
  'é': 'e',
  'ẹ': 'e',
  'ẻ': 'e',
  'ẽ': 'e',
  'ê': 'e',
  'ề': 'e',
  'ế': 'e',
  'ệ': 'e',
  'ể': 'e',
  'ễ': 'e',
  'ì': 'i',
  'í': 'i',
  'ị': 'i',
  'ỉ': 'i',
  'ĩ': 'i',
  'ò': 'o',
  'ó': 'o',
  'ọ': 'o',
  'ỏ': 'o',
  'õ': 'o',
  'ô': 'o',
  'ồ': 'o',
  'ố': 'o',
  'ộ': 'o',
  'ổ': 'o',
  'ỗ': 'o',
  'ơ': 'o',
  'ờ': 'o',
  'ớ': 'o',
  'ợ': 'o',
  'ở': 'o',
  'ỡ': 'o',
  'ù': 'u',
  'ú': 'u',
  'ụ': 'u',
  'ủ': 'u',
  'ũ': 'u',
  'ư': 'u',
  'ừ': 'u',
  'ứ': 'u',
  'ự': 'u',
  'ử': 'u',
  'ữ': 'u',
  'ỳ': 'y',
  'ý': 'y',
  'ỵ': 'y',
  'ỷ': 'y',
  'ỹ': 'y',
  'đ': 'd',
};

final RegExp _combiningMarksPattern = RegExp(r'[\u0300-\u036f]');
final RegExp _viSeparatorPattern = RegExp(r'[-_·\s]+');

String normalizeViText(String input) {
  final lowered =
      input.trim().toLowerCase().replaceAll(_combiningMarksPattern, '');
  if (lowered.isEmpty) return '';

  final buf = StringBuffer();
  for (final code in lowered.runes) {
    final ch = String.fromCharCode(code);
    buf.write(_viDiacritics[ch] ?? ch);
  }
  return buf.toString().replaceAll(_viSeparatorPattern, ' ').trim();
}

bool matchesViQuery(String query, Iterable<String> fields) {
  final normQuery = normalizeViText(query);
  if (normQuery.isEmpty) return true;

  final tokens =
      normQuery.split(' ').where((t) => t.isNotEmpty).toList(growable: false);
  for (final field in fields) {
    final normField = normalizeViText(field);
    if (normField.isEmpty) continue;
    if (normField.contains(normQuery)) return true;
    if (tokens.length > 1 && tokens.every(normField.contains)) return true;
  }
  return false;
}
