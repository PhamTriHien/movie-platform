const YOUTUBE_ID_PATTERN = /^[A-Za-z0-9_-]{6,20}$/;
const NUMERIC_ID_PATTERN = /^[0-9]{4,16}$/;
const DAILYMOTION_ID_PATTERN = /^[A-Za-z0-9]{4,24}$/;

export function extractYouTubeVideoId(rawUrl) {
  if (typeof rawUrl !== 'string') return null;
  const trimmed = rawUrl.trim();
  if (!trimmed) return null;

  let uri;
  try {
    uri = new URL(trimmed);
  } catch {
    return null;
  }

  if (uri.protocol !== 'http:' && uri.protocol !== 'https:') {
    return null;
  }

  const host = uri.hostname.toLowerCase();
  const segments = uri.pathname.split('/').filter(Boolean);

  if (host === 'youtu.be' || host.endsWith('.youtu.be')) {
    const candidate = segments[0]?.trim() ?? '';
    return YOUTUBE_ID_PATTERN.test(candidate) ? candidate : null;
  }

  if (
    host === 'youtube.com' ||
    host.endsWith('.youtube.com') ||
    host === 'youtube-nocookie.com' ||
    host.endsWith('.youtube-nocookie.com')
  ) {
    const queryId = uri.searchParams.get('v')?.trim() ?? '';
    if (YOUTUBE_ID_PATTERN.test(queryId)) {
      return queryId;
    }

    if (
      segments.length >= 2 &&
      (segments[0] === 'embed' ||
        segments[0] === 'shorts' ||
        segments[0] === 'live' ||
        segments[0] === 'v') &&
      YOUTUBE_ID_PATTERN.test(segments[1])
    ) {
      return segments[1];
    }
  }

  return null;
}

function extractVimeoVideoId(uri) {
  const host = uri.hostname.toLowerCase();
  if (host !== 'vimeo.com' && host !== 'www.vimeo.com') {
    return null;
  }
  const segments = uri.pathname.split('/').filter(Boolean);
  for (const segment of segments) {
    if (NUMERIC_ID_PATTERN.test(segment)) {
      return segment;
    }
  }
  return null;
}

function extractDailymotionVideoId(uri) {
  const host = uri.hostname.toLowerCase();
  const segments = uri.pathname.split('/').filter(Boolean);

  if (host === 'dai.ly' || host === 'www.dai.ly') {
    const rawId = segments[0]?.split('_')[0]?.trim() ?? '';
    return DAILYMOTION_ID_PATTERN.test(rawId) ? rawId : null;
  }

  if (
    (host === 'dailymotion.com' || host.endsWith('.dailymotion.com')) &&
    segments.length >= 2 &&
    segments[0] === 'video'
  ) {
    const rawId = segments[1]?.split('_')[0]?.trim() ?? '';
    return DAILYMOTION_ID_PATTERN.test(rawId) ? rawId : null;
  }

  return null;
}

export function resolveTrailerEmbedUrl(rawUrl) {
  const ytId = extractYouTubeVideoId(rawUrl);
  if (ytId) {
    return `https://www.youtube-nocookie.com/embed/${ytId}?autoplay=1&rel=0&playsinline=1&modestbranding=1`;
  }

  if (typeof rawUrl !== 'string') return null;
  const trimmed = rawUrl.trim();
  if (!trimmed) return null;

  let uri;
  try {
    uri = new URL(trimmed);
  } catch {
    return null;
  }

  const host = uri.hostname.toLowerCase();
  if (!host) return null;

  if (uri.protocol === 'http:' || uri.protocol === 'https:') {
    const vimeoId = extractVimeoVideoId(uri);
    if (vimeoId) {
      return `https://player.vimeo.com/video/${vimeoId}?autoplay=1&dnt=1`;
    }

    const dmId = extractDailymotionVideoId(uri);
    if (dmId) {
      return `https://geo.dailymotion.com/player.html?video=${dmId}`;
    }
  }

  if (uri.protocol !== 'https:') {
    return null;
  }

  const pathname = uri.pathname.toLowerCase();
  if (
    host === 'player.vimeo.com' ||
    host === 'geo.dailymotion.com' ||
    ((host === 'dailymotion.com' || host.endsWith('.dailymotion.com')) &&
      pathname.includes('/embed')) ||
    pathname.includes('/embed')
  ) {
    return uri.toString();
  }

  return null;
}

function escapeHtmlAttr(value) {
  return String(value)
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');
}

export function renderEmbedFrameHtml(embedUrl, { title = 'Phát video' } = {}) {
  const safeSrc = escapeHtmlAttr(embedUrl);
  const safeTitle = escapeHtmlAttr(title || 'Phát video');
  return `<!DOCTYPE html>
<html lang="vi">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0">
  <meta name="referrer" content="strict-origin-when-cross-origin">
  <title>${safeTitle}</title>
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
    src="${safeSrc}"
    allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share; fullscreen"
    allowfullscreen
    referrerpolicy="strict-origin-when-cross-origin"
  ></iframe>
</body>
</html>`;
}

export function renderTrailerEmbedHtml(embedUrl) {
  return renderEmbedFrameHtml(embedUrl, { title: 'Trailer' });
}
