import 'package:flutter/foundation.dart';

import '../../core/config/app_config.dart';

String? resolveDisplayImageUrl(
  String? rawUrl, {
  String? apiBaseUrl,
  bool isWeb = kIsWeb,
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

  return '$base/v1/catalog/image-proxy?url=${Uri.encodeQueryComponent(trimmed)}';
}
