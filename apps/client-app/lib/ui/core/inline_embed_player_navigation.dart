bool isAllowedInlineEmbedNavigationUri(
  Uri uri, {
  required bool isMainFrame,
  required bool isWindows,
  Uri? initialEmbedUri,
  Uri? directFallbackUri,
}) {
  final scheme = uri.scheme.toLowerCase();
  final pathLower = uri.path.toLowerCase();

  if (scheme == 'about' && pathLower == 'blank') {
    return true;
  }

  // On Windows (`webview_win_floating`), `isMainFrame == false` represents
  // `NewWindowRequested` (popup window hijacking). Prevent all popups.
  if (isWindows && !isMainFrame) {
    return false;
  }

  if (scheme != 'http' && scheme != 'https') {
    return false;
  }

  final host = uri.host.toLowerCase();
  if (host.isEmpty) {
    return false;
  }

  bool matchesTarget(Uri? target) {
    if (target == null) return false;
    return scheme == target.scheme.toLowerCase() &&
        host == target.host.toLowerCase() &&
        uri.port == target.port &&
        uri.path == target.path;
  }

  bool matchesSameHostHttps(Uri? target) {
    if (target == null || scheme != 'https') return false;
    return host == target.host.toLowerCase();
  }

  final isLocalEmbedFramePath = pathLower == '/v1/playback/embed-frame';
  final isAllowedLocalHost = host == 'localhost' ||
      host == '127.0.0.1' ||
      host == '10.0.2.2' ||
      (initialEmbedUri != null && host == initialEmbedUri.host.toLowerCase());

  if (isLocalEmbedFramePath && isAllowedLocalHost) {
    return true;
  }

  if (matchesTarget(initialEmbedUri) || matchesTarget(directFallbackUri)) {
    return true;
  }

  final isYouTubeWatchPage = (host == 'youtu.be' ||
      host == 'm.youtube.com' ||
      ((host == 'youtube.com' || host == 'www.youtube.com') &&
          pathLower.startsWith('/watch')));
  if (isYouTubeWatchPage) {
    return false;
  }

  if (!isMainFrame) {
    return scheme == 'https';
  }

  if (matchesSameHostHttps(initialEmbedUri) ||
      matchesSameHostHttps(directFallbackUri)) {
    return true;
  }

  return false;
}
