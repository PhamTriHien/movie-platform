enum TrailerMediaKind {
  directVideo,
  embed,
}

class ResolvedTrailerSource {
  const ResolvedTrailerSource({
    required this.kind,
    required this.playableUrl,
    required this.streamType,
  });

  final TrailerMediaKind kind;
  final String playableUrl;
  final String streamType;
}

final RegExp _youtubeIdPattern = RegExp(r'^[A-Za-z0-9_-]{6,20}$');
final RegExp _vimeoNumericIdPattern = RegExp(r'^[0-9]{4,16}$');
final RegExp _dailymotionIdPattern = RegExp(r'^[A-Za-z0-9]{4,24}$');

String? extractYouTubeVideoId(String url) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return null;

  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme) return null;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return null;

  final host = uri.host.toLowerCase();

  if (host == 'youtu.be' || host.endsWith('.youtu.be')) {
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isNotEmpty && _youtubeIdPattern.hasMatch(segments.first)) {
      return segments.first;
    }
    return null;
  }

  if (host == 'youtube.com' ||
      host.endsWith('.youtube.com') ||
      host == 'youtube-nocookie.com' ||
      host.endsWith('.youtube-nocookie.com')) {
    final v = uri.queryParameters['v']?.trim();
    if (v != null && _youtubeIdPattern.hasMatch(v)) {
      return v;
    }

    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.length >= 2 &&
        const {'embed', 'shorts', 'live', 'v'}.contains(segments[0]) &&
        _youtubeIdPattern.hasMatch(segments[1])) {
      return segments[1];
    }
  }

  return null;
}

String? _extractVimeoVideoId(Uri uri) {
  final host = uri.host.toLowerCase();
  if (host != 'vimeo.com' && host != 'www.vimeo.com') {
    return null;
  }
  for (final segment in uri.pathSegments) {
    final candidate = segment.trim();
    if (_vimeoNumericIdPattern.hasMatch(candidate)) {
      return candidate;
    }
  }
  return null;
}

String? _extractDailymotionVideoId(Uri uri) {
  final host = uri.host.toLowerCase();
  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();

  if (host == 'dai.ly' || host == 'www.dai.ly') {
    if (segments.isEmpty) return null;
    final rawId = segments.first.split('_').first.trim();
    return _dailymotionIdPattern.hasMatch(rawId) ? rawId : null;
  }

  if ((host == 'dailymotion.com' || host.endsWith('.dailymotion.com')) &&
      segments.length >= 2 &&
      segments[0] == 'video') {
    final rawId = segments[1].split('_').first.trim();
    return _dailymotionIdPattern.hasMatch(rawId) ? rawId : null;
  }

  return null;
}

String? resolveTrailerEmbedUrl(String rawUrl) {
  final ytId = extractYouTubeVideoId(rawUrl);
  if (ytId != null) {
    return 'https://www.youtube-nocookie.com/embed/$ytId?autoplay=1&rel=0&playsinline=1&modestbranding=1';
  }

  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.host.isEmpty) return null;

  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'http' || scheme == 'https') {
    final vimeoId = _extractVimeoVideoId(uri);
    if (vimeoId != null) {
      return 'https://player.vimeo.com/video/$vimeoId?autoplay=1&dnt=1';
    }

    final dmId = _extractDailymotionVideoId(uri);
    if (dmId != null) {
      return 'https://geo.dailymotion.com/player.html?video=$dmId';
    }
  }

  if (scheme != 'https') {
    return null;
  }

  final host = uri.host.toLowerCase();
  final path = uri.path.toLowerCase();
  if (host == 'player.vimeo.com' ||
      host == 'geo.dailymotion.com' ||
      ((host == 'dailymotion.com' || host.endsWith('.dailymotion.com')) &&
          path.contains('/embed')) ||
      path.contains('/embed')) {
    return uri.toString();
  }

  return null;
}

ResolvedTrailerSource? resolveTrailerMediaSource(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) return null;

  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.host.isEmpty) return null;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return null;

  final lowerPath = uri.path.toLowerCase();
  const directExtensions = <String>['.m3u8', '.mp4', '.webm', '.mkv', '.mov'];
  for (final ext in directExtensions) {
    if (lowerPath.endsWith(ext)) {
      return ResolvedTrailerSource(
        kind: TrailerMediaKind.directVideo,
        playableUrl: trimmed,
        streamType: ext == '.m3u8' ? 'hls' : 'mp4',
      );
    }
  }

  final embedUrl = resolveTrailerEmbedUrl(trimmed);
  if (embedUrl != null) {
    return ResolvedTrailerSource(
      kind: TrailerMediaKind.embed,
      playableUrl: embedUrl,
      streamType: 'embed',
    );
  }

  return null;
}

Uri? buildTrailerEmbedPageUri({
  required String trailerUrl,
  String? apiBaseUrl,
}) {
  final trimmedTrailer = trailerUrl.trim();
  final trimmedBase = apiBaseUrl?.trim() ?? '';
  if (trimmedTrailer.isEmpty || trimmedBase.isEmpty) {
    return null;
  }

  final parsedBase = Uri.tryParse(trimmedBase);
  if (parsedBase == null || parsedBase.host.isEmpty) {
    return null;
  }
  final scheme = parsedBase.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    return null;
  }

  final normalizedBase = trimmedBase.endsWith('/')
      ? trimmedBase.substring(0, trimmedBase.length - 1)
      : trimmedBase;
  final endpointUri = Uri.tryParse('$normalizedBase/v1/catalog/trailer-embed');
  if (endpointUri == null) return null;

  return endpointUri.replace(
    queryParameters: <String, String>{
      'url': trimmedTrailer,
    },
  );
}

bool isAllowedTrailerNavigationUri(
  Uri uri, {
  Uri? initialEmbedPageUri,
  Uri? embedTargetUri,
}) {
  final scheme = uri.scheme.toLowerCase();
  final pathLower = uri.path.toLowerCase();

  if (scheme == 'about' && pathLower == 'blank') {
    return true;
  }

  if (initialEmbedPageUri != null &&
      scheme == initialEmbedPageUri.scheme.toLowerCase() &&
      uri.host.toLowerCase() == initialEmbedPageUri.host.toLowerCase() &&
      uri.port == initialEmbedPageUri.port &&
      uri.path == initialEmbedPageUri.path) {
    return true;
  }

  if (scheme != 'https') {
    return false;
  }

  final host = uri.host.toLowerCase();
  if ((host == 'youtube-nocookie.com' ||
          host == 'www.youtube-nocookie.com' ||
          host == 'youtube.com' ||
          host == 'www.youtube.com') &&
      pathLower.startsWith('/embed/')) {
    return true;
  }

  if (host == 'player.vimeo.com' && pathLower.startsWith('/video/')) {
    return true;
  }

  if (host == 'geo.dailymotion.com') {
    return true;
  }

  if ((host == 'dailymotion.com' || host == 'www.dailymotion.com') &&
      (pathLower.startsWith('/embed/') || pathLower.startsWith('/player.html'))) {
    return true;
  }

  if (embedTargetUri != null &&
      host == embedTargetUri.host.toLowerCase() &&
      uri.path == embedTargetUri.path) {
    return true;
  }

  return false;
}

String _escapeHtmlAttr(String value) {
  return value
      .replaceAll('&', '&amp;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
}

String buildInlineTrailerEmbedHtml(String embedUrl) {
  final safeSrc = _escapeHtmlAttr(embedUrl);
  return '''<!DOCTYPE html>
<html lang="vi">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0">
  <meta name="referrer" content="strict-origin-when-cross-origin">
  <style>
    html, body {
      margin: 0;
      padding: 0;
      width: 100vw;
      height: 100vh;
      overflow: hidden;
      background: #000000;
    }
    iframe {
      width: 100%;
      height: 100%;
      border: 0;
      display: block;
    }
  </style>
</head>
<body>
  <iframe
    src="$safeSrc"
    allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share; fullscreen"
    allowfullscreen
    referrerpolicy="strict-origin-when-cross-origin"
  ></iframe>
</body>
</html>''';
}
