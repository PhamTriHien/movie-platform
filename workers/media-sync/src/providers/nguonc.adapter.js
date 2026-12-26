const DEFAULT_TIMEOUT_MS = 10000;

function toArray(value) {
  if (Array.isArray(value)) {
    return value;
  }
  if (value && typeof value === 'object') {
    return Object.values(value);
  }
  return [];
}

function stripHtml(text) {
  if (typeof text !== 'string') {
    return null;
  }
  const cleaned = text.replace(/<[^>]*>/g, ' ').replace(/\s+/g, ' ').trim();
  return cleaned || null;
}

function slugifyVi(text) {
  return String(text || '')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/đ/g, 'd')
    .replace(/Đ/g, 'D')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '');
}

function inferAudioLanguage(serverName) {
  const normalized = String(serverName || '').toLowerCase();
  if (/vietsub|thuyết minh|thuyet minh|lồng tiếng|long tieng/.test(normalized)) {
    return 'vi';
  }
  return 'en';
}

function inferMaxResolution(quality) {
  const normalized = String(quality || '').toUpperCase();
  if (normalized.includes('4K') || normalized.includes('2160')) return '2160p';
  if (normalized.includes('FHD') || normalized.includes('1080')) return '1080p';
  if (normalized.includes('HD') || normalized.includes('720')) return '720p';
  if (normalized.includes('SD') || normalized.includes('480')) return '480p';
  return '1080p';
}

function parseDurationSeconds(rawTime) {
  if (typeof rawTime !== 'string') {
    return 0;
  }
  const match = rawTime.match(/(\d+)/);
  if (!match) {
    return 0;
  }
  const minutes = Number.parseInt(match[1], 10);
  return Number.isInteger(minutes) && minutes > 0 ? minutes * 60 : 0;
}

function parseReleaseYear(rawYear) {
  const parsed = Number.parseInt(String(rawYear ?? ''), 10);
  if (Number.isInteger(parsed) && parsed >= 1888 && parsed <= 2100) {
    return parsed;
  }
  return null;
}

function normalizeEpisodeKey(rawSlug, rawName, fallbackNumber) {
  const slugCandidate = String(rawSlug || '').trim().toLowerCase();
  const nameCandidate = String(rawName || '').trim().toLowerCase();
  const combined = slugCandidate || nameCandidate;

  if (combined === 'full' || combined === 'tap-full' || combined === 'tập full') {
    return { key: 'full', episodeNumber: 1 };
  }

  const slugDigits = slugCandidate.match(/(\d+)/);
  if (slugDigits) {
    const num = Math.max(1, Number.parseInt(slugDigits[1], 10));
    return { key: `ep-${num}`, episodeNumber: num };
  }

  const nameDigits = nameCandidate.match(/(\d+)/);
  if (nameDigits) {
    const num = Math.max(1, Number.parseInt(nameDigits[1], 10));
    return { key: `ep-${num}`, episodeNumber: num };
  }

  const safeSlug = slugCandidate.replace(/[^a-z0-9-]+/g, '-').replace(/^-+|-+$/g, '');
  return {
    key: safeSlug || `ep-${fallbackNumber}`,
    episodeNumber: fallbackNumber,
  };
}

function isValidHttpUrl(value) {
  if (typeof value !== 'string') {
    return false;
  }
  const trimmed = value.trim();
  if (!/^https?:\/\//i.test(trimmed)) {
    return false;
  }
  try {
    const parsed = new URL(trimmed);
    return parsed.protocol === 'http:' || parsed.protocol === 'https:';
  } catch {
    return false;
  }
}

export function normalizeNguonCDetail(rawDetail) {
  const movie = rawDetail?.movie || rawDetail?.film;
  if (!movie || !movie.slug || !movie.name) {
    return null;
  }

  const titleSlug = String(movie.slug).trim();
  const durationSeconds = parseDurationSeconds(movie.time);
  const maxResolution = inferMaxResolution(movie.quality);

  const genreMap = new Map();
  let countryCode = null;
  let countryName = null;
  let formatName = '';

  for (const groupEntry of toArray(movie.category)) {
    if (!groupEntry || typeof groupEntry !== 'object') {
      continue;
    }
    const groupName = String(groupEntry.group?.name || '').toLowerCase();
    const list = toArray(groupEntry.list);

    if (groupName.includes('định dạng')) {
      formatName = String(list[0]?.name || '').toLowerCase();
    } else if (groupName.includes('quốc gia')) {
      const first = list[0];
      if (first?.name) {
        countryName = String(first.name).trim();
        countryCode = String(first.slug || slugifyVi(countryName)).trim() || null;
      }
    } else if (groupName.includes('thể loại')) {
      for (const item of list) {
        const name = String(item?.name || '').trim();
        const slug = String(item?.slug || slugifyVi(name)).trim();
        if (name && slug && !genreMap.has(slug)) {
          genreMap.set(slug, { slug, name });
        }
      }
    }
  }

  const type = formatName.includes('phim lẻ') || movie.tmdb?.type === 'movie' ? 'movie' : 'series';
  const posterCandidates = [movie.thumb_url_webp, movie.thumb_url, movie.poster_url_webp, movie.poster_url];
  const backdropCandidates = [movie.poster_url_webp, movie.poster_url, movie.thumb_url_webp, movie.thumb_url];
  const posterUrl = posterCandidates.find((u) => isValidHttpUrl(u))?.trim() || null;
  const backdropUrl = backdropCandidates.find((u) => isValidHttpUrl(u))?.trim() || posterUrl;

  const episodeMap = new Map();
  let fallbackCounter = 0;

  for (const serverGroup of toArray(movie.episodes)) {
    if (!serverGroup || typeof serverGroup !== 'object') {
      continue;
    }
    const serverName = String(serverGroup.server_name || 'Default').trim() || 'Default';
    const audioLanguage = inferAudioLanguage(serverName);

    for (const item of toArray(serverGroup.items)) {
      if (!item || !isValidHttpUrl(item.m3u8)) {
        continue;
      }
      fallbackCounter += 1;
      const manifestUrl = item.m3u8.trim();
      const { key, episodeNumber } = normalizeEpisodeKey(item.slug, item.name, fallbackCounter);
      const episodeSlug = `nc-${titleSlug}-${key}`;

      if (!episodeMap.has(key)) {
        episodeMap.set(key, {
          slug: episodeSlug,
          episodeKey: key,
          seasonNumber: 1,
          episodeNumber,
          title: String(item.name || `Tập ${episodeNumber}`).trim(),
          synopsis: null,
          durationSeconds,
          stillUrl: backdropUrl,
          isFreePreview: episodeNumber === 1,
          mediaAssets: [],
        });
      }

      const episode = episodeMap.get(key);
      const alreadyExists = episode.mediaAssets.some(
        (asset) => asset.providerName === serverName && asset.manifestUrl === manifestUrl
      );
      if (!alreadyExists) {
        episode.mediaAssets.push({
          providerType: 'external_hls',
          providerName: serverName,
          providerAssetId: `nc:${titleSlug}:${key}:${serverName}`,
          manifestUrl,
          drmProtected: false,
          drmLicenseUrl: null,
          drmKeyId: null,
          maxResolution,
          audioLanguage,
          headers: {},
        });
      }
    }
  }

  const episodes = Array.from(episodeMap.values()).sort((a, b) => a.episodeNumber - b.episodeNumber);

  return {
    slug: `nc-${titleSlug}`,
    type,
    title: String(movie.name).trim(),
    originalTitle: movie.original_name ? String(movie.original_name).trim() : null,
    synopsis: stripHtml(movie.description),
    releaseYear: parseReleaseYear(movie.year),
    countryCode,
    ageRating: null,
    posterUrl,
    backdropUrl,
    seoMeta: {
      source: 'nguonc',
      countryName,
      tmdbId: movie.tmdb?.id ?? null,
      imdbId: movie.imdb?.id ?? null,
      quality: movie.quality ?? null,
      lang: movie.language ?? null,
      episodeCurrent:
        typeof movie.current_episode === 'string' && movie.current_episode.trim()
          ? movie.current_episode.trim()
          : null,
    },
    externalSource: 'nguonc',
    externalId: String(movie.id || titleSlug),
    genres: Array.from(genreMap.values()),
    episodes,
  };
}

async function fetchJson(url) {
  const response = await fetch(url, {
    headers: { accept: 'application/json' },
    signal: AbortSignal.timeout(DEFAULT_TIMEOUT_MS),
  });
  if (!response.ok) {
    response.body?.cancel?.().catch(() => {});
    throw new Error(`NguonC request failed (${response.status}) for ${url}`);
  }
  return response.json();
}

async function mapWithConcurrency(items, concurrency, mapper) {
  const results = new Array(items.length);
  let cursor = 0;

  async function worker() {
    while (cursor < items.length) {
      const idx = cursor;
      cursor += 1;
      results[idx] = await mapper(items[idx], idx);
    }
  }

  const workerCount = Math.min(Math.max(1, concurrency), items.length);
  await Promise.all(Array.from({ length: workerCount }, () => worker()));
  return results;
}

export async function fetchNguonCTitles({
  baseUrl = 'https://phim.nguonc.com',
  pages = 1,
  maxTitlesPerPage = 20,
} = {}) {
  const cleanBase = String(baseUrl || 'https://phim.nguonc.com').trim().replace(/\/+$/, '');
  const safePages = Math.max(1, Number.parseInt(String(pages), 10) || 1);
  const safeLimit = Math.max(1, Number.parseInt(String(maxTitlesPerPage), 10) || 20);

  const slugs = [];
  const seenSlugs = new Set();

  for (let page = 1; page <= safePages; page += 1) {
    const listPayload = await fetchJson(`${cleanBase}/api/films/phim-moi-cap-nhat?page=${page}`);
    const items = Array.isArray(listPayload?.items) ? listPayload.items : [];

    for (const item of items.slice(0, safeLimit)) {
      if (item?.slug && !seenSlugs.has(item.slug)) {
        seenSlugs.add(item.slug);
        slugs.push(String(item.slug).trim());
      }
    }
  }

  if (slugs.length === 0) {
    return [];
  }

  const normalized = await mapWithConcurrency(slugs, 4, async (slug) => {
    try {
      const detail = await fetchJson(`${cleanBase}/api/film/${encodeURIComponent(slug)}`);
      return normalizeNguonCDetail(detail);
    } catch {
      return null;
    }
  });

  return normalized.filter(Boolean);
}
