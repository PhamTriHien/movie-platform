import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  formatReleaseLabel,
  isHttpsUrl,
  normalizeSynopsis,
  parseIsoReleaseDate,
  toArray,
} from './provider-utils.js';
import { toCanonicalGenreObjects } from './taxonomy.js';

const LIST_CACHE_TTL_MS = 5 * 60 * 1000;
const DETAIL_CACHE_TTL_MS = 5 * 60 * 1000;
const HOST_RE = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$/i;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const responseCache = createTtlCache(800);
const episodeIndex = createBoundedMap(2500);

export const PEERTUBE_INSTANCE_SOURCES = [
  { key: 'pt_peervideo', host: 'peervideo.ru', label: 'PeerVideo Cinema', mode: 'films' },
  { key: 'pt_blender', host: 'video.blender.org', label: 'Blender Studio', mode: 'all', genres: ['hoat-hinh', 'phim-ngan'] },
  { key: 'pt_trailers', host: 'trailers.ddigest.com', label: 'Cinema Trailers', mode: 'all', genres: ['phim-ngan'] },
  { key: 'pt_draculo', host: 'videos.draculo.net', label: 'Theater Draculo', mode: 'all', genres: ['kinh-di'] },
  { key: 'pt_fedimovie', host: 'fedimovie.com', label: 'FediMovie', mode: 'films' },
  { key: 'pt_fedivideo', host: 'fedi.video', label: 'Fedi Cinema', mode: 'films' },
  { key: 'pt_ojamajo', host: 'player.ojamajo.moe', label: 'MahoTV Anime', mode: 'films', genres: ['hoat-hinh'] },
  { key: 'pt_blind', host: 'peertube.blindskeleton.one', label: 'Blind Skeleton', mode: 'all' },
  { key: 'pt_po0', host: 'po0.online', label: 'PO0 Cinema', mode: 'films' },
  { key: 'pt_bass', host: 'v.basspistol.org', label: 'Basspistol Cinema', mode: 'films' },
  { key: 'pt_omnia', host: 'video.omniatv.com', label: 'OmniaTV Films', mode: 'films' },
  { key: 'pt_fediverse', host: 'fediverse.tv', label: 'Fediverse TV', mode: 'films' },
  { key: 'pt_blurt', host: 'blurt.media', label: 'Blurt Films', mode: 'films' },
  { key: 'pt_kockatoo', host: 'tube.kockatoo.org', label: 'Kockatoo Cinema', mode: 'films' },
  { key: 'pt_tchncs', host: 'tube.tchncs.de', label: 'Tchncs Films', mode: 'films' },
  { key: 'pt_dsmouse', host: 'peertube.dsmouse.net', label: 'DSMouse Cinema', mode: 'films' },
  { key: 'pt_gamer', host: 'video.gamerstavern.online', label: 'Gamers Tavern', mode: 'films', genres: ['hoat-hinh'] },
  { key: 'pt_neon', host: 'neon.cybre.stream', label: 'Neon Cybrestream', mode: 'films' },
  { key: 'pt_floof', host: 'flooftube.net', label: 'FloofTube', mode: 'films' },
  { key: 'pt_anarchy', host: 'anarchy.tube', label: 'Anarchy Films', mode: 'films' },
  { key: 'pt_tilera', host: 'peertube.local.tilera.xyz', label: 'Tilera Films', mode: 'films' },
  { key: 'pt_slat', host: 'peertube.slat.org', label: 'SLAT Taiwan', mode: 'films' },
  { key: 'pt_xxiv', host: 'xxivproduction.video', label: 'XXIV Production', mode: 'films' },
  { key: 'pt_solar', host: 'solarsystem.video', label: 'SolarSystem Doc', mode: 'all', genres: ['vu-tru-khoa-hoc', 'tai-lieu'] },
  { key: 'pt_fs1', host: 'mediathek.fs1.tv', label: 'FS1 TV Cinema', mode: 'all' },
  { key: 'pt_kpop', host: 'k-pop.22x22.ru', label: 'K-Pop & MV', mode: 'all', genres: ['am-nhac'] },
  { key: 'pt_zombie', host: 'tv.santic-zombie.ru', label: 'ZombieTV Indie', mode: 'all', genres: ['kinh-di'] },
  { key: 'pt_world', host: 'peertube.world', label: 'PeerTube World', mode: 'all' },
  { key: 'pt_dngr', host: 'peertube.dngr.us', label: 'DangerTube Archive', mode: 'all' },
  { key: 'pt_freedif', host: 'vid.freedif.org', label: 'FreeDif Cinema', mode: 'all' },
  { key: 'pt_diode', host: 'diode.zone', label: 'DiodeZone Films', mode: 'films' },
  { key: 'pt_oplay', host: 'oplay.radiomercure.fr', label: 'OPlay Cinema', mode: 'films' },
  { key: 'pt_arthack', host: 'tube.arthack.nz', label: 'ArtHack Retro', mode: 'all' },
  { key: 'pt_filmfreedom', host: 'tv.filmfreedom.net', label: 'FilmFreedom Indie Cinema', mode: 'films' },
  { key: 'pt_kinowolnosc', host: 'kinowolnosc.pl', label: 'KinoWolność Điện Ảnh Ba Lan', mode: 'films' },
  { key: 'pt_spectra', host: 'spectra.video', label: 'Spectra Indie Creators', mode: 'films' },
  { key: 'pt_watch', host: 'peertube.watch', label: 'PeerTube Watch Cinema', mode: 'films' },
  { key: 'pt_fairtube', host: 'fair.tube', label: 'FairTube Open Culture', mode: 'films', genres: ['tai-lieu'] },
  { key: 'pt_tilvids', host: 'tilvids.com', label: 'TILvids Edutainment & Film', mode: 'films', genres: ['tai-lieu'] },
  { key: 'pt_uno', host: 'peertube.uno', label: 'PeerTube Italia Cinema', mode: 'films' },
  { key: 'pt_tedomum', host: 'video.tedomum.net', label: 'TeDomum Phim & Tài Liệu Pháp', mode: 'films', genres: ['tai-lieu'] },
  { key: 'pt_trom', host: 'videos.trom.tf', label: 'TROM Tài Liệu Khoa Học', mode: 'films', genres: ['tai-lieu', 'vu-tru-khoa-hoc'] },
  { key: 'pt_indymotion', host: 'indymotion.fr', label: 'IndyMotion Cinema Pháp', mode: 'films', genres: ['phim-doc-lap'] },
  { key: 'pt_domainepublic', host: 'videos.domainepublic.net', label: 'DomainePublic Cinema Pháp', mode: 'films', genres: ['kinh-dien'] },
  { key: 'pt_anartist', host: 'video.anartist.org', label: 'Anartist Creative Cinema', mode: 'films', genres: ['phim-doc-lap'] },
  { key: 'pt_rankett', host: 'rankett.net', label: 'Rankett Music & Visuals', mode: 'films', genres: ['am-nhac'] },
  { key: 'pt_scanlines', host: 'videos.scanlines.xyz', label: 'Scanlines Nghệ Thuật DIY', mode: 'films', genres: ['phim-doc-lap', 'phim-ngan'] },
  { key: 'pt_khberlin', host: 'tube.kh-berlin.de', label: 'KH Berlin Điện Ảnh Sinh Viên', mode: 'films', genres: ['phim-ngan', 'phim-doc-lap'] },
  { key: 'pt_futuretic', host: 'tube.futuretic.fr', label: 'Futuretic Nghệ Thuật Số', mode: 'all', genres: ['phim-ngan', 'phim-doc-lap'] },
  { key: 'pt_liberta', host: 'video.liberta.vip', label: 'Liberta Classic & Animation', mode: 'films', genres: ['kinh-dien', 'hoat-hinh'] },
  { key: 'pt_be', host: 'peertube.be', label: 'PeerTube Belgium Cinema', mode: 'films' },
  { key: 'pt_cemea', host: 'videos.cemea.org', label: 'CEMEA Giáo Dục & Hoạt Hình', mode: 'films', genres: ['hoat-hinh', 'tai-lieu'] },
  { key: 'pt_kolektiva', host: 'kolektiva.media', label: 'Kolektiva Phim Tài Liệu', mode: 'films', genres: ['tai-lieu'] },
  { key: 'pt_snipesearch', host: 'snipesearch.video', label: 'SnipeSearch Sci-Fi & Cult', mode: 'films', genres: ['khoa-hoc-vien-tuong', 'kinh-dien'] },
  { key: 'pt_tv', host: 'peertube.tv', label: 'PeerTube TV Hub', mode: 'films' },
];

const PEERTUBE_INSTANCE_MAP = new Map(PEERTUBE_INSTANCE_SOURCES.map((src) => [src.key, src]));
export const PEERTUBE_INSTANCE_SOURCE_KEYS = PEERTUBE_INSTANCE_SOURCES.map((src) => src.key);

export function isPeerTubeInstanceSource(sourceKey) {
  return typeof sourceKey === 'string' && PEERTUBE_INSTANCE_MAP.has(sourceKey.trim().toLowerCase());
}

function getSearchBaseUrl() {
  if (!env.peerTubeSearchBaseUrl) {
    throw new HttpError(503, 'PEERTUBE_SEARCH_URL is not configured', 'Service Unavailable');
  }
  return env.peerTubeSearchBaseUrl;
}

function parsePeerTubeSlug(slug) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const clean = slug.trim().replace(/^pt:/i, '');
  const sepIdx = clean.indexOf('~');
  if (sepIdx <= 0 || sepIdx >= clean.length - 1) {
    throw new HttpError(400, 'Invalid PeerTube title slug');
  }
  const host = clean.slice(0, sepIdx).trim().toLowerCase();
  const uuid = clean.slice(sepIdx + 1).trim().toLowerCase();
  if (!HOST_RE.test(host) || !UUID_RE.test(uuid)) {
    throw new HttpError(400, 'Invalid PeerTube title slug');
  }
  return { host, uuid };
}

function resolvePeerTubeMediaUrl(raw, host = '') {
  if (typeof raw !== 'string') {
    return null;
  }
  const trimmed = raw.trim();
  if (!trimmed) {
    return null;
  }
  if (isHttpsUrl(trimmed)) {
    return trimmed;
  }
  if (trimmed.startsWith('/') && host) {
    return `https://${host}${trimmed}`;
  }
  return null;
}

function resolveImage(primary, fallback, host = '') {
  return (
    resolvePeerTubeMediaUrl(primary, host) ||
    resolvePeerTubeMediaUrl(fallback, host) ||
    null
  );
}

function resolutionHeight(file) {
  const idVal = Number(file?.resolution?.id);
  if (Number.isFinite(idVal) && idVal > 0) {
    return idVal;
  }
  const labelMatch = String(file?.resolution?.label || '').match(/(\d+)/);
  return labelMatch ? Number.parseInt(labelMatch[1], 10) : 0;
}

function resolutionStringFromHeight(height) {
  if (height >= 2160) return '2160p';
  if (height >= 1080) return '1080p';
  if (height >= 720) return '720p';
  if (height > 0 && height < 720) return '480p';
  return '1080p';
}

function pickBestMp4File(files) {
  const candidates = files.filter((file) => {
    const fileUrl = file?.fileDownloadUrl || file?.fileUrl;
    if (!isHttpsUrl(fileUrl)) {
      return false;
    }
    return /\.mp4(?:$|\?)/i.test(fileUrl) || /mp4/i.test(String(file?.mimeType || ''));
  });
  if (candidates.length === 0) {
    return null;
  }

  candidates.sort((a, b) => {
    const ha = resolutionHeight(a);
    const hb = resolutionHeight(b);
    const aCap = ha <= 1080 ? 0 : 1;
    const bCap = hb <= 1080 ? 0 : 1;
    if (aCap !== bCap) {
      return aCap - bCap;
    }
    if (hb !== ha) {
      return hb - ha;
    }
    return (Number(b.size) || 0) - (Number(a.size) || 0);
  });

  return candidates[0];
}

function mapSummaryItem(item, { source = 'peertube', sourceLabel = 'PeerTube', fallbackHost = '', extraGenres = [] } = {}) {
  const host = String(item.account?.host || fallbackHost || '').trim().toLowerCase();
  const uuid = String(item.uuid || '').trim().toLowerCase();
  const slug = `pt:${host}~${uuid}`;
  const title = String(item.name || uuid).trim();
  const parsedDate = parseIsoReleaseDate(item.publishedAt);
  const releaseYear = parsedDate?.releaseYear ?? null;
  const releaseMonth = parsedDate?.releaseMonth ?? null;
  const releaseDate = parsedDate?.releaseDate ?? null;
  const durationSeconds = Math.max(0, Math.round(Number(item.duration) || 0));
  const durationMinutes = durationSeconds > 0 ? Math.max(1, Math.round(durationSeconds / 60)) : null;
  const durationText = durationMinutes ? `${durationMinutes} phút` : null;
  const imageHost = String(fallbackHost || host || '').trim().toLowerCase();
  const posterUrl =
    resolveImage(item.thumbnailUrl, item.previewUrl, imageHost) ||
    resolveImage(item.thumbnailPath, item.previewPath, imageHost);
  const backdropUrl =
    resolveImage(item.previewUrl, item.thumbnailUrl, imageHost) ||
    resolveImage(item.previewPath, item.thumbnailPath, imageHost) ||
    posterUrl;

  return {
    id: deterministicUuid(`peertube:title:${host}:${uuid}`),
    slug,
    type: 'movie',
    title,
    originalTitle: null,
    synopsis: normalizeSynopsis(item.description),
    releaseYear,
    releaseDate,
    releaseMonth,
    releaseLabel: formatReleaseLabel({ releaseYear, releaseMonth }),
    durationText,
    durationMinutes,
    status: 'completed',
    statusLabel: 'Hoàn tất',
    isUpcoming: false,
    isTheatrical: false,
    countryCode: null,
    countryName: 'Quốc tế',
    ageRating: null,
    posterUrl,
    backdropUrl,
    quality: 'HD',
    lang: typeof item.language?.label === 'string' ? item.language.label.trim() || null : null,
    episodeCurrent: 'Full',
    rating: null,
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt: typeof item.publishedAt === 'string' ? item.publishedAt.trim() || null : null,
    source,
    sourceLabel,
    drmProtected: false,
    genres: toCanonicalGenreObjects(['phim-doc-lap', ...(Array.isArray(extraGenres) ? extraGenres : [])]),
  };
}

export async function getPeerTubeFilms({ q = '', page = 1, limit = 24 } = {}) {
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 24;
  const keyword = typeof q === 'string' ? q.trim() : '';
  const offset = (safePage - 1) * safeLimit;

  const params = new URLSearchParams({
    count: String(safeLimit),
    start: String(offset),
    categoryOneOf: '2',
    nsfw: 'false',
    sort: '-views',
    durationMin: keyword ? '600' : '1800',
  });
  if (keyword) {
    params.set('search', keyword);
  }

  const url = `${getSearchBaseUrl()}/api/v1/search/videos?${params.toString()}`;
  const payload = await fetchSafeJson(url, {
    cache: responseCache,
    cacheKey: `pt:search:${params.toString()}`,
    ttlMs: LIST_CACHE_TTL_MS,
    providerLabel: 'PeerTube',
  });

  const rawItems = Array.isArray(payload?.data) ? payload.data : [];
  const validItems = rawItems
    .filter(
      (item) =>
        typeof item?.uuid === 'string' &&
        UUID_RE.test(item.uuid.trim()) &&
        typeof item?.account?.host === 'string' &&
        HOST_RE.test(item.account.host.trim())
    )
    .map((item) => mapSummaryItem(item));

  const total = Number(payload?.total) || validItems.length;
  return {
    items: validItems.slice(0, safeLimit),
    total,
    page: safePage,
    limit: safeLimit,
  };
}

export async function getPeerTubeInstanceFilms({ sourceKey, q = '', page = 1, limit = 24 } = {}) {
  const cleanKey = typeof sourceKey === 'string' ? sourceKey.trim().toLowerCase() : '';
  const cfg = PEERTUBE_INSTANCE_MAP.get(cleanKey);
  if (!cfg) {
    throw new HttpError(400, `Unsupported PeerTube source: ${sourceKey}`);
  }
  getSearchBaseUrl();

  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 24;
  const keyword = typeof q === 'string' ? q.trim() : '';
  const offset = (safePage - 1) * safeLimit;

  const params = new URLSearchParams({
    count: String(safeLimit),
    start: String(offset),
    nsfw: 'false',
    sort: '-views',
  });
  if (cfg.mode === 'films') {
    params.set('categoryOneOf', '2');
  }
  if (keyword) {
    params.set('search', keyword);
  }

  const url = `https://${cfg.host}/api/v1/videos?${params.toString()}`;
  const payload = await fetchSafeJson(url, {
    cache: responseCache,
    cacheKey: `pt:inst:${cfg.key}:${params.toString()}`,
    ttlMs: LIST_CACHE_TTL_MS,
    providerLabel: cfg.label,
  });

  const rawItems = Array.isArray(payload?.data) ? payload.data : [];
  const validItems = rawItems
    .filter((item) => {
      if (typeof item?.uuid !== 'string' || !UUID_RE.test(item.uuid.trim())) {
        return false;
      }
      if (item.nsfw === true) {
        return false;
      }
      const itemHost = typeof item?.account?.host === 'string' ? item.account.host.trim() : '';
      return HOST_RE.test(itemHost || cfg.host);
    })
    .map((item) =>
      mapSummaryItem(item, {
        source: cfg.key,
        sourceLabel: cfg.label,
        fallbackHost: cfg.host,
        extraGenres: cfg.genres,
      })
    );

  const total = Number(payload?.total) || validItems.length;
  return {
    items: validItems.slice(0, safeLimit),
    total,
    page: safePage,
    limit: safeLimit,
  };
}

export async function getPeerTubeTitleBySlug(slug) {
  const { host, uuid } = parsePeerTubeSlug(slug);
  const fullSlug = `pt:${host}~${uuid}`;
  const detailUrl = `https://${host}/api/v1/videos/${uuid}`;

  const payload = await fetchSafeJson(detailUrl, {
    cache: responseCache,
    cacheKey: `pt:video:${host}:${uuid}`,
    ttlMs: DETAIL_CACHE_TTL_MS,
    providerLabel: 'PeerTube',
  });

  if (!payload || !payload.uuid) {
    throw new HttpError(404, 'Title not found on PeerTube');
  }

  const sources = [];
  const hlsPlaylistUrl = toArray(payload.streamingPlaylists)
    .map((pl) => pl?.playlistUrl)
    .find((u) => isHttpsUrl(u));
  if (hlsPlaylistUrl) {
    sources.push({
      id: deterministicUuid(`peertube:source:${host}:${uuid}:hls`),
      serverName: 'PeerTube HLS',
      label: 'PeerTube HLS',
      manifestUrl: hlsPlaylistUrl.trim(),
      streamType: 'hls',
      isDefault: false,
    });
  }

  const allFiles = [
    ...toArray(payload.files),
    ...toArray(payload.streamingPlaylists?.[0]?.files),
  ];
  const bestMp4 = pickBestMp4File(allFiles);
  if (bestMp4) {
    const mp4Url = (bestMp4.fileDownloadUrl || bestMp4.fileUrl).trim();
    sources.push({
      id: deterministicUuid(`peertube:source:${host}:${uuid}:mp4`),
      serverName: 'PeerTube MP4',
      label: 'PeerTube MP4',
      manifestUrl: mp4Url,
      streamType: 'mp4',
      isDefault: false,
    });
  }

  if (typeof payload.embedPath === 'string' && payload.embedPath.trim().startsWith('/')) {
    sources.push({
      id: deterministicUuid(`peertube:source:${host}:${uuid}:embed`),
      serverName: 'PeerTube Embed',
      label: 'PeerTube Embed',
      manifestUrl: `https://${host}${payload.embedPath.trim()}`,
      streamType: 'embed',
      isDefault: false,
    });
  }

  if (sources.length === 0) {
    throw new HttpError(404, 'No playable stream found on PeerTube');
  }

  sources[0].isDefault = true;

  const highestHeight = allFiles.reduce(
    (max, file) => Math.max(max, resolutionHeight(file)),
    0
  );
  const maxResolution = highestHeight > 0 ? resolutionStringFromHeight(highestHeight) : '1080p';

  const parsedDate = parseIsoReleaseDate(payload.publishedAt);
  const releaseYear = parsedDate?.releaseYear ?? null;
  const releaseMonth = parsedDate?.releaseMonth ?? null;
  const releaseDate = parsedDate?.releaseDate ?? null;
  const durationSeconds = Math.max(0, Math.round(Number(payload.duration) || 0));
  const durationMinutes = durationSeconds > 0 ? Math.max(1, Math.round(durationSeconds / 60)) : null;
  const durationText = durationMinutes ? `${durationMinutes} phút` : null;

  const thumbUrl = resolveImage(payload.thumbnailPath, payload.thumbnailUrl, host);
  const previewUrl = resolveImage(payload.previewPath, payload.previewUrl, host) || thumbUrl;
  const posterUrl = thumbUrl || previewUrl;
  const backdropUrl = previewUrl || posterUrl;

  const creatorName =
    String(payload.channel?.displayName || payload.account?.displayName || payload.account?.name || '').trim() ||
    null;

  const titleId = deterministicUuid(`peertube:title:${host}:${uuid}`);
  const episodeId = deterministicUuid(`peertube:episode:${host}:${uuid}:full`);
  const defaultSource = sources[0];

  episodeIndex.set(episodeId, {
    episodeId,
    titleId,
    titleSlug: fullSlug,
    titleType: 'movie',
    episodeSlug: `${fullSlug}-full`,
    episodeNumber: 1,
    manifestUrl: defaultSource.manifestUrl,
    sources,
    streamType: defaultSource.streamType,
    durationSeconds,
    isFreePreview: true,
    maxResolution,
    headers: {},
  });

  const title = String(payload.name || uuid).trim();
  const synopsis = normalizeSynopsis(payload.description);

  return {
    id: titleId,
    slug: fullSlug,
    type: 'movie',
    title,
    originalTitle: null,
    synopsis,
    releaseYear,
    releaseDate,
    releaseMonth,
    releaseLabel: formatReleaseLabel({ releaseYear, releaseMonth }),
    durationText,
    durationMinutes,
    status: 'completed',
    statusLabel: 'Hoàn tất',
    isUpcoming: false,
    isTheatrical: false,
    countryCode: null,
    countryName: 'Quốc tế',
    ageRating: null,
    posterUrl,
    backdropUrl,
    quality: maxResolution === '1080p' || maxResolution === '2160p' ? 'FHD' : 'HD',
    lang: typeof payload.language?.label === 'string' ? payload.language.label.trim() || null : null,
    episodeCurrent: 'Full',
    rating: null,
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt: typeof payload.publishedAt === 'string' ? payload.publishedAt.trim() || null : null,
    source: 'peertube',
    sourceLabel: 'PeerTube',
    drmProtected: false,
    genres: toCanonicalGenreObjects(['phim-doc-lap']),
    trailerUrl: null,
    actors: [],
    directors: creatorName ? [creatorName] : [],
    countries: [{ id: deterministicUuid('country:quoc-te'), slug: 'quoc-te', name: 'Quốc tế' }],
    episodeTotal: '1',
    showtimes: null,
    notify: null,
    alternativeNames: [],
    awards: null,
    writers: [],
    viewCount: Number.isInteger(payload.views) ? payload.views : null,
    relatedTitles: [],
    seoMeta: {
      source: 'peertube',
      host,
      uuid,
      status: 'completed',
      statusLabel: 'Hoàn tất',
      isUpcoming: false,
      durationText,
    },
    seasons: [],
    episodes: [
      {
        id: episodeId,
        slug: `${fullSlug}-full`,
        seasonNumber: null,
        episodeNumber: 1,
        title,
        synopsis,
        durationSeconds,
        stillUrl: backdropUrl,
        isFreePreview: true,
        drmProtected: false,
        availableServers: sources.map((s) => s.serverName),
      },
    ],
  };
}

export function resolvePeerTubeEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return episodeIndex.get(episodeId) || null;
}

export function clearPeerTubeCache() {
  responseCache.clear();
  episodeIndex.clear();
}
