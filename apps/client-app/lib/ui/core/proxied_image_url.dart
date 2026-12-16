import 'package:flutter/foundation.dart';

import '../../core/config/app_config.dart';

const Set<String> _validImageProxyFits = {
  'cover',
  'contain',
  'fill',
  'inside',
  'outside',
};

String? resolveDisplayImageUrl(
  String? rawUrl, {
  String? apiBaseUrl,
  bool isWeb = kIsWeb,
  int? maxWidth,
  int? maxHeight,
  String? fit,
  int? quality,
}) {
  final trimmed = rawUrl?.trim();
  if (trimmed == null || trimmed.isEmpty) {
    return null;
  }

  final parsed = Uri.tryParse(trimmed);
  final scheme = parsed?.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    return null;
  }

  if (!isWeb) {
    return trimmed;
  }

  final base = (apiBaseUrl ?? AppConfig.defaultApiBaseUrl)
      .trim()
      .replaceAll(RegExp(r'/+$'), '');
  if (base.isEmpty || trimmed.startsWith('$base/')) {
    return trimmed;
  }

  final buffer = StringBuffer(
    '$base/v1/catalog/image-proxy?url=${Uri.encodeQueryComponent(trimmed)}',
  );
  if (maxWidth != null && maxWidth > 0) {
    buffer.write('&w=$maxWidth');
  }
  if (maxHeight != null && maxHeight > 0) {
    buffer.write('&h=$maxHeight');
  }
  final normalizedFit = fit?.trim().toLowerCase();
  if (normalizedFit != null && _validImageProxyFits.contains(normalizedFit)) {
    buffer.write('&fit=$normalizedFit');
  }
  if (quality != null && quality > 0 && quality <= 100) {
    buffer.write('&q=$quality');
  }
  return buffer.toString();
}
