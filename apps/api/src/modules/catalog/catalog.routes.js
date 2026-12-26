import { Router } from 'express';
import { HttpError } from '../../common/errors.js';
import { optionalAuth, requireAuth } from '../auth/supabase-auth.middleware.js';
import {
  getCatalogRecommendations,
  getCatalogSources,
  getHomeCatalog,
  getPersonFilmography,
  getRandomTitle,
  getReleaseSchedule,
  getSitemapEntries,
  getTitleBySlug,
  getTopRatedTitles,
  getUpcomingCatalog,
  getWatchlistUpdates,
  listLatestTitles,
  listTitles,
  parseKidsFlag,
  proxyRemoteImage,
  resolveEpisodeBySlug,
} from './catalog.service.js';
import {
  renderTrailerEmbedHtml,
  resolveTrailerEmbedUrl,
} from './trailer-embed.service.js';

export const catalogRouter = Router();

const PUBLIC_CATALOG_CACHE_CONTROL = 'public, max-age=30, stale-while-revalidate=120';
const HOME_REFRESH_COOLDOWN_MS = 30_000;
let lastHomeForceRefreshAtMs = 0;

function setPublicCatalogCache(res) {
  res.setHeader('Cache-Control', PUBLIC_CATALOG_CACHE_CONTROL);
}

function matchesIfNoneMatch(headerValue, etag) {
  if (!etag) {
    return false;
  }
  const raw = Array.isArray(headerValue) ? headerValue.join(',') : headerValue;
  if (typeof raw !== 'string' || !raw.trim()) {
    return false;
  }
  const normalizeTag = (tag) => tag.trim().replace(/^W\//, '');
  const target = normalizeTag(etag);
  return raw.split(',').some((token) => {
    const candidate = token.trim();
    return candidate === '*' || normalizeTag(candidate) === target;
  });
}

catalogRouter.get('/image-proxy', async (req, res) => {
  const rawUrl = typeof req.query.url === 'string' ? req.query.url : '';
  if (!rawUrl.trim()) {
    throw new HttpError(400, 'url query parameter is required');
  }

  const proxied = await proxyRemoteImage(rawUrl, {
    width: typeof req.query.w === 'string' ? req.query.w : undefined,
    height: typeof req.query.h === 'string' ? req.query.h : undefined,
    fit: typeof req.query.fit === 'string' ? req.query.fit : undefined,
    quality: typeof req.query.q === 'string' ? req.query.q : undefined,
  });
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');
  if (proxied.cacheControl) {
    res.setHeader('Cache-Control', proxied.cacheControl);
  }
  if (proxied.etag) {
    res.setHeader('ETag', proxied.etag);
    if (matchesIfNoneMatch(req.headers['if-none-match'], proxied.etag)) {
      return res.status(304).end();
    }
  }
  res.setHeader('Content-Type', proxied.contentType);
  return res.status(200).send(proxied.buffer);
});

catalogRouter.get('/trailer-embed', (req, res) => {
  const rawUrl = typeof req.query.url === 'string' ? req.query.url : '';
  if (!rawUrl.trim()) {
    throw new HttpError(400, 'url query parameter is required');
  }

  const embedUrl = resolveTrailerEmbedUrl(rawUrl);
  if (!embedUrl) {
    throw new HttpError(400, 'Unsupported trailer embed URL');
  }

  res.setHeader('Content-Type', 'text/html; charset=utf-8');
  res.setHeader('Cache-Control', 'public, max-age=300');
  res.setHeader('Referrer-Policy', 'strict-origin-when-cross-origin');
  res.setHeader(
    'Content-Security-Policy',
    "default-src 'none'; style-src 'unsafe-inline'; frame-src https://www.youtube-nocookie.com https://www.youtube.com https://player.vimeo.com https://geo.dailymotion.com https://www.dailymotion.com https:; frame-ancestors 'self';"
  );
  return res.status(200).send(renderTrailerEmbedHtml(embedUrl));
});

catalogRouter.get('/upcoming', async (req, res) => {
  const year =
    req.query.year !== undefined && String(req.query.year).trim() !== ''
      ? Number(String(req.query.year).trim())
      : undefined;
  const month =
    req.query.month !== undefined && String(req.query.month).trim() !== ''
      ? Number(String(req.query.month).trim())
      : undefined;
  const page = req.query.page !== undefined ? Number.parseInt(String(req.query.page), 10) : 1;
  const limit = req.query.limit !== undefined ? Number.parseInt(String(req.query.limit), 10) : 24;
  const kids = parseKidsFlag(req.query.kids);

  const data = await getUpcomingCatalog({ year, month, page, limit, kids });
  setPublicCatalogCache(res);
  res.json(data);
});

catalogRouter.get('/schedule', async (req, res) => {
  const kids = parseKidsFlag(req.query.kids);
  const data = await getReleaseSchedule({ kids });
  setPublicCatalogCache(res);
  res.json(data);
});

catalogRouter.get('/random', async (req, res) => {
  const mood = typeof req.query.mood === 'string' && req.query.mood.trim() ? req.query.mood.trim() : null;
  const type = typeof req.query.type === 'string' && req.query.type.trim() ? req.query.type.trim() : null;
  const genre = typeof req.query.genre === 'string' && req.query.genre.trim() ? req.query.genre.trim() : null;
  const country =
    typeof req.query.country === 'string' && req.query.country.trim() ? req.query.country.trim() : null;
  const kids = parseKidsFlag(req.query.kids);
  const excludeSlugs = req.query.excludeSlugs ?? [];

  const data = await getRandomTitle({ mood, type, genre, country, kids, excludeSlugs });
  res.setHeader('Cache-Control', 'no-store');
  res.json(data);
});

catalogRouter.get('/people/:name', async (req, res) => {
  const kids = parseKidsFlag(req.query.kids);
  const data = await getPersonFilmography(req.params.name, { kids });
  setPublicCatalogCache(res);
  res.json(data);
});

catalogRouter.get('/episodes/:episodeSlug', async (req, res) => {
  const titleSlug =
    typeof req.query.title === 'string' && req.query.title.trim() ? req.query.title.trim() : null;
  const payload = await resolveEpisodeBySlug({
    episodeSlug: req.params.episodeSlug,
    titleSlug,
  });
  setPublicCatalogCache(res);
  res.json(payload);
});

catalogRouter.get('/sources', requireAuth, async (req, res) => {
  if (req.user?.role !== 'admin') {
    throw new HttpError(403, 'Admin role required', 'Forbidden');
  }
  const sources = await getCatalogSources();
  res.json(sources);
});

catalogRouter.get('/top-rated', async (req, res) => {
  const page = req.query.page !== undefined ? Number.parseInt(String(req.query.page), 10) : 1;
  const limit = req.query.limit !== undefined ? Number.parseInt(String(req.query.limit), 10) : 24;
  const kids = parseKidsFlag(req.query.kids);

  const data = await getTopRatedTitles({ page, limit, kids });
  setPublicCatalogCache(res);
  res.json(data);
});

catalogRouter.post('/recommendations', optionalAuth, async (req, res) => {
  const body = req.body && typeof req.body === 'object' ? req.body : {};
  const preferredGenres = Array.isArray(body.preferredGenres) ? body.preferredGenres : [];
  const preferredCountries = Array.isArray(body.preferredCountries) ? body.preferredCountries : [];
  const excludeSlugs = Array.isArray(body.excludeSlugs) ? body.excludeSlugs : [];
  const profileId =
    typeof body.profileId === 'string' && body.profileId.trim() ? body.profileId.trim() : 'default';
  const limit = body.limit !== undefined ? Number.parseInt(String(body.limit), 10) : 16;
  const kids = parseKidsFlag(req.query.kids) || parseKidsFlag(body.kids);

  const data = await getCatalogRecommendations({
    userId: req.user?.id ?? null,
    accessToken: req.accessToken ?? null,
    profileId,
    preferredGenres,
    preferredCountries,
    excludeSlugs,
    limit,
    kids,
  });
  res.json(data);
});

catalogRouter.post('/watchlist-updates', optionalAuth, async (req, res) => {
  const body = req.body && typeof req.body === 'object' ? req.body : {};
  const items = Array.isArray(body.items) ? body.items : [];

  const data = await getWatchlistUpdates({ items });
  res.json(data);
});

catalogRouter.get('/latest', async (req, res) => {
  const source = typeof req.query.source === 'string' && req.query.source.trim() ? req.query.source.trim() : 'all';
  const category =
    typeof req.query.category === 'string' && req.query.category.trim() ? req.query.category.trim() : 'latest';
  const page = req.query.page !== undefined ? Number.parseInt(String(req.query.page), 10) : 1;
  const limit = req.query.limit !== undefined ? Number.parseInt(String(req.query.limit), 10) : 24;
  const kids = parseKidsFlag(req.query.kids);

  const data = await listLatestTitles({ source, category, page, limit, kids });
  setPublicCatalogCache(res);
  res.json(data);
});

catalogRouter.get('/home', optionalAuth, async (req, res) => {
  const refreshParam = typeof req.query.refresh === 'string' ? req.query.refresh.trim().toLowerCase() : '';
  const wantsRefresh = refreshParam === '1' || refreshParam === 'true';
  const kids = parseKidsFlag(req.query.kids);
  const isAdmin = req.user?.role === 'admin';
  let forceRefresh = false;
  if (wantsRefresh) {
    const now = Date.now();
    if (isAdmin || now - lastHomeForceRefreshAtMs >= HOME_REFRESH_COOLDOWN_MS) {
      forceRefresh = true;
      if (!isAdmin) {
        lastHomeForceRefreshAtMs = now;
      }
    }
  }
  const data = await getHomeCatalog({ forceRefresh, kids });
  if (!forceRefresh) {
    setPublicCatalogCache(res);
  }
  res.json(data);
});

catalogRouter.get('/titles', async (req, res) => {
  const type = typeof req.query.type === 'string' && req.query.type.trim() ? req.query.type.trim() : undefined;
  const genre = typeof req.query.genre === 'string' && req.query.genre.trim() ? req.query.genre.trim() : undefined;
  const country =
    typeof req.query.country === 'string' && req.query.country.trim() ? req.query.country.trim() : undefined;
  const year =
    req.query.year !== undefined && String(req.query.year).trim() !== ''
      ? Number.parseInt(String(req.query.year), 10)
      : undefined;
  const page = req.query.page !== undefined ? Number.parseInt(String(req.query.page), 10) : 1;
  const limit = req.query.limit !== undefined ? Number.parseInt(String(req.query.limit), 10) : 20;
  const kids = parseKidsFlag(req.query.kids);

  const data = await listTitles({ type, genre, country, year, page, limit, kids });
  setPublicCatalogCache(res);
  res.json(data);
});

catalogRouter.get('/titles/:slug', async (req, res) => {
  const kids = parseKidsFlag(req.query.kids);
  const data = await getTitleBySlug(req.params.slug, { kids });
  setPublicCatalogCache(res);
  res.json(data);
});

catalogRouter.get('/sitemap', async (_req, res) => {
  const entries = await getSitemapEntries();
  setPublicCatalogCache(res);
  res.json(entries);
});
