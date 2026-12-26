import { getJson } from '../../cache/redis.js';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
export { proxyRemoteImage } from '../../integrations/media-proxy/image-proxy.service.js';
import {
  getAggregatedHomeCatalog,
  getAggregatedLatestTitles,
  getAggregatedTitleBySlug,
  getAggregatedTopRatedTitles,
  getAggregatedUpcomingCatalog,
  getCatalogSourcesStatus,
  resolveAnyLiveEpisodeById,
  resolveAnyLiveEpisodeByIdAsync,
  searchAggregatedTitles,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { getLiveSitemapEntries } from '../../integrations/video-provider/phimapi.live.js';
import {
  sanitizePublicHomeCatalog,
  sanitizePublicTitleDetail,
  sanitizePublicTitleSummary,
} from '../../integrations/video-provider/source-normalizer.js';
import {
  HOME_CACHE_KEY,
  TITLE_SUMMARY_SELECT,
  cacheCatalogCreditsFromDetail,
  clearCatalogCreditsCache,
  collectCachedSiblingSeasons,
  getSitemapEntriesFromPostgres,
  getTitleBySlugFromPostgres,
  getTopRatedTitlesFromPostgres,
  getUpcomingCatalogFromPostgres,
  listTitlesFromPostgres,
  loadHomeCatalogFromPostgres,
  mapTitleSummaryRow,
  sanitizeRelatedSeasonsList,
} from './catalog-db.js';
import {
  buildPostgresKidsSafeSqlCondition,
  filterHomeCatalogForKids,
  isBlockedKidsGenre,
  isKidsSafeTitle,
  parseKidsFlag,
} from './catalog-kids.js';
import {
  buildReleaseSchedulePayload,
  getCatalogRecommendations,
  getPersonFilmography,
  getRandomTitle,
  getWatchlistUpdates,
} from './catalog-recommendations.js';

export {
  buildPostgresKidsSafeSqlCondition,
  clearCatalogCreditsCache,
  getCatalogRecommendations,
  getPersonFilmography,
  getRandomTitle,
  getWatchlistUpdates,
  isBlockedKidsGenre,
  isKidsSafeTitle,
  mapTitleSummaryRow,
  parseKidsFlag,
};

let homeDbInFlight = null;

export async function getCatalogSources() {
  return getCatalogSourcesStatus();
}

export async function getTopRatedTitles({ page = 1, limit = 24, kids = false } = {}) {
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;
  const kidsMode = parseKidsFlag(kids);

  if (!env.hasDatabaseUrl) {
    const fetchLimit = kidsMode ? Math.min(safeLimit * 3, 100) : safeLimit;
    const res = await getAggregatedTopRatedTitles({ page: safePage, limit: fetchLimit });
    const rawItems = Array.isArray(res?.items) ? res.items.map(sanitizePublicTitleSummary) : [];
    const filtered = kidsMode ? rawItems.filter(isKidsSafeTitle).slice(0, safeLimit) : rawItems;
    return {
      ...res,
      items: filtered,
      ...(kidsMode ? { total: filtered.length, limit: safeLimit } : {}),
    };
  }

  return getTopRatedTitlesFromPostgres({ safePage, safeLimit, kidsMode });
}

export async function listLatestTitles({
  source = 'all',
  category = 'latest',
  page = 1,
  limit = 24,
  kids = false,
} = {}) {
  const kidsMode = parseKidsFlag(kids);
  if (category === 'top-rated') {
    return getTopRatedTitles({ page, limit, kids: kidsMode });
  }

  if (
    !env.hasDatabaseUrl ||
    (source && source !== 'all') ||
    category === 'theaters' ||
    category === 'vietnam' ||
    category === 'international' ||
    category === 'upcoming' ||
    category === 'archive' ||
    category === 'ultra-hd' ||
    category === 'china' ||
    category === 'asia' ||
    category === 'ai' ||
    category === 'indie'
  ) {
    const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;
    const fetchLimit = kidsMode ? Math.min(safeLimit * 3, 100) : safeLimit;
    const res = await getAggregatedLatestTitles({ source, category, page, limit: fetchLimit });
    const rawItems = Array.isArray(res?.items) ? res.items.map(sanitizePublicTitleSummary) : [];
    const items = kidsMode ? rawItems.filter(isKidsSafeTitle).slice(0, safeLimit) : rawItems;
    return {
      ...res,
      items,
      ...(kidsMode ? { total: items.length, limit: safeLimit } : {}),
    };
  }

  const mappedType = category === 'movies' ? 'movie' : category === 'series' ? 'series' : undefined;
  return listTitles({ type: mappedType, page, limit, kids: kidsMode });
}

export async function getHomeCatalog({ forceRefresh = false, kids = false } = {}) {
  const kidsMode = parseKidsFlag(kids);

  if (!env.hasDatabaseUrl) {
    const home = sanitizePublicHomeCatalog(await getAggregatedHomeCatalog({ forceRefresh }));
    return kidsMode ? filterHomeCatalogForKids(home) : home;
  }

  if (!forceRefresh) {
    try {
      const cached = await getJson(HOME_CACHE_KEY);
      if (cached) {
        const sanitized = sanitizePublicHomeCatalog(cached);
        return kidsMode ? filterHomeCatalogForKids(sanitized) : sanitized;
      }
    } catch {
      // Proceed directly to PostgreSQL when Redis cache is unavailable
    }
  }

  let payload;
  if (!forceRefresh && homeDbInFlight) {
    payload = await homeDbInFlight;
  } else {
    const inflight = loadHomeCatalogFromPostgres().finally(() => {
      if (homeDbInFlight === inflight) {
        homeDbInFlight = null;
      }
    });
    homeDbInFlight = inflight;
    payload = await inflight;
  }

  return kidsMode ? filterHomeCatalogForKids(payload) : payload;
}

export async function listTitles({ type, genre, country, year, page = 1, limit = 20, kids = false }) {
  let parsedYear;
  if (year !== undefined) {
    if (!Number.isInteger(year) || year < 1888 || year > 2100) {
      throw new HttpError(400, 'Invalid year filter');
    }
    parsedYear = year;
  }

  const kidsMode = parseKidsFlag(kids);
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 20;

  if (kidsMode && genre && isBlockedKidsGenre(genre)) {
    return { items: [], total: 0, page: safePage, limit: safeLimit };
  }

  if (!env.hasDatabaseUrl) {
    const fetchLimit = kidsMode ? Math.min(safeLimit * 3, 100) : safeLimit;
    const res = await searchAggregatedTitles({
      type,
      genre,
      country,
      year: parsedYear,
      page: safePage,
      limit: fetchLimit,
    });
    const rawItems = Array.isArray(res?.items) ? res.items.map(sanitizePublicTitleSummary) : [];
    const items = kidsMode ? rawItems.filter(isKidsSafeTitle).slice(0, safeLimit) : rawItems;
    return {
      ...res,
      items,
      ...(kidsMode ? { total: items.length, limit: safeLimit } : {}),
    };
  }

  return listTitlesFromPostgres({
    type,
    genre,
    country,
    parsedYear,
    safePage,
    safeLimit,
    kidsMode,
  });
}

export async function getTitleBySlug(slug, { kids = false } = {}) {
  const kidsMode = parseKidsFlag(kids);

  if (!env.hasDatabaseUrl) {
    const rawDetail = await getAggregatedTitleBySlug(slug);
    const detail = sanitizePublicTitleDetail(rawDetail);
    cacheCatalogCreditsFromDetail(detail);
    if (kidsMode && !isKidsSafeTitle(detail)) {
      throw new HttpError(403, 'Nội dung không phù hợp với chế độ Trẻ em', 'KidsModeRestricted');
    }
    const forwardedSeasons = Array.isArray(rawDetail?.relatedSeasons)
      ? sanitizeRelatedSeasonsList(rawDetail.relatedSeasons, { kids: kidsMode, currentSlug: detail.slug })
      : collectCachedSiblingSeasons(detail, { kids: kidsMode });
    const relatedTitles = Array.isArray(detail.relatedTitles)
      ? kidsMode
        ? detail.relatedTitles.filter(isKidsSafeTitle)
        : detail.relatedTitles
      : detail.relatedTitles;
    return {
      ...detail,
      ...(relatedTitles !== undefined ? { relatedTitles } : {}),
      relatedSeasons: forwardedSeasons,
    };
  }

  return getTitleBySlugFromPostgres(slug, { kidsMode });
}

export async function getSitemapEntries() {
  if (!env.hasDatabaseUrl) {
    return getLiveSitemapEntries();
  }
  return getSitemapEntriesFromPostgres();
}

const EP_SUFFIX_RE = /-(?:ep-\d+|tap-\d+|tap-full|full)$/i;

function collectDetailEpisodes(detail) {
  return [
    ...(Array.isArray(detail?.episodes) ? detail.episodes : []),
    ...(Array.isArray(detail?.seasons)
      ? detail.seasons.flatMap((s) => (Array.isArray(s?.episodes) ? s.episodes : []))
      : []),
  ];
}

export async function resolveEpisodeBySlug({ episodeSlug, titleSlug = null } = {}) {
  const cleanEp = typeof episodeSlug === 'string' ? episodeSlug.trim() : '';
  if (!cleanEp) {
    throw new HttpError(400, 'episodeSlug is required');
  }

  const normalizedTitle =
    typeof titleSlug === 'string' && titleSlug.trim() ? titleSlug.trim() : null;

  if (normalizedTitle) {
    const titleDetail = await getTitleBySlug(normalizedTitle);
    const episode = collectDetailEpisodes(titleDetail).find(
      (ep) => ep.slug === cleanEp || ep.id === cleanEp
    );
    if (!episode) {
      throw new HttpError(404, 'Episode not found');
    }
    return { titleDetail, episode };
  }

  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT t.slug AS title_slug, e.id AS episode_id
       FROM movie.episodes e
       JOIN movie.titles t ON t.id = e.title_id
       WHERE (e.slug = $1 OR e.id::text = $1)
         AND e.status = 'published'
         AND t.status = 'published'
       LIMIT 1`,
      [cleanEp]
    );
    const match = res.rows[0];
    if (!match) {
      throw new HttpError(404, 'Episode not found');
    }
    const titleDetail = await getTitleBySlug(match.title_slug);
    const allEps = collectDetailEpisodes(titleDetail);
    const episode = allEps.find((ep) => ep.id === match.episode_id) || allEps[0];
    if (!episode) {
      throw new HttpError(404, 'Episode not found');
    }
    return { titleDetail, episode };
  }

  const liveMatch =
    resolveAnyLiveEpisodeById(cleanEp) || (await resolveAnyLiveEpisodeByIdAsync(cleanEp));
  if (liveMatch?.titleSlug) {
    try {
      const detail = await getTitleBySlug(liveMatch.titleSlug);
      const match = collectDetailEpisodes(detail).find(
        (ep) =>
          ep.id === (liveMatch.episodeId || liveMatch.id) ||
          ep.slug === cleanEp ||
          ep.id === cleanEp
      );
      if (match) {
        return { titleDetail: detail, episode: match };
      }
    } catch {
      // Fall through to suffix inference and home catalog scan.
    }
  }

  const inferredSlug = cleanEp.replace(EP_SUFFIX_RE, '');
  if (inferredSlug && inferredSlug !== cleanEp) {
    try {
      const detail = await getTitleBySlug(inferredSlug);
      const match = collectDetailEpisodes(detail).find(
        (ep) => ep.slug === cleanEp || ep.id === cleanEp
      );
      if (match) {
        return { titleDetail: detail, episode: match };
      }
    } catch {
      // Fall through to home catalog scan.
    }
  }

  const home = await getHomeCatalog();
  const candidates = [];
  const seen = new Set();
  for (const item of [
    ...(home.featured ? [home.featured] : []),
    ...((home.rails || []).flatMap((r) => r.items || [])),
  ]) {
    if (item?.slug && !seen.has(item.slug)) {
      seen.add(item.slug);
      candidates.push(item.slug);
    }
  }

  for (const slugCandidate of candidates.slice(0, 12)) {
    try {
      const detail = await getTitleBySlug(slugCandidate);
      const match = collectDetailEpisodes(detail).find(
        (ep) => ep.slug === cleanEp || ep.id === cleanEp
      );
      if (match) {
        return { titleDetail: detail, episode: match };
      }
    } catch {
      // Skip candidate error and continue search.
    }
  }

  throw new HttpError(404, 'Episode not found');
}

export async function getUpcomingCatalog({ year, month, page = 1, limit = 24, kids = false } = {}) {
  if (year !== undefined && (!Number.isInteger(year) || year < 1888 || year > 2100)) {
    throw new HttpError(400, 'Invalid year filter');
  }
  if (month !== undefined && (!Number.isInteger(month) || month < 1 || month > 12)) {
    throw new HttpError(400, 'Invalid month filter');
  }

  const kidsMode = parseKidsFlag(kids);
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;

  if (!env.hasDatabaseUrl) {
    const res = await getAggregatedUpcomingCatalog({
      year,
      month,
      page: safePage,
      limit: kidsMode ? Math.min(safeLimit * 3, 100) : safeLimit,
    });
    const rawItems = Array.isArray(res?.items) ? res.items.map(sanitizePublicTitleSummary) : [];
    const rawGroups = Array.isArray(res?.groups)
      ? res.groups.map((group) => ({
          ...group,
          items: Array.isArray(group?.items) ? group.items.map(sanitizePublicTitleSummary) : [],
        }))
      : [];
    if (!kidsMode) {
      return { ...res, items: rawItems, groups: rawGroups };
    }
    const kidsGroups = rawGroups
      .map((group) => ({
        ...group,
        items: group.items.filter(isKidsSafeTitle),
      }))
      .filter((group) => group.items.length > 0);
    const kidsItems = rawItems.filter(isKidsSafeTitle).slice(0, safeLimit);
    return {
      ...res,
      items: kidsItems,
      total: kidsGroups.reduce((acc, g) => acc + g.items.length, 0) || kidsItems.length,
      limit: safeLimit,
      groups: kidsGroups,
    };
  }

  return getUpcomingCatalogFromPostgres({ year, month, safePage, safeLimit, kidsMode });
}

export async function getReleaseSchedule({ kids = false } = {}) {
  const kidsMode = parseKidsFlag(kids);
  let poolItems = [];
  const upcomingPromise = getUpcomingCatalog({ page: 1, limit: 60, kids: kidsMode }).catch(() => ({
    groups: [],
    total: 0,
    availableYears: [],
    availableMonths: [],
  }));

  if (env.hasDatabaseUrl) {
    const kidsClause = kidsMode ? ` AND ${buildPostgresKidsSafeSqlCondition('t')}` : '';
    const [res, upcomingData] = await Promise.all([
      query(
        `${TITLE_SUMMARY_SELECT}
         FROM movie.titles t
         WHERE t.status = 'published' AND t.type = 'series'${kidsClause}
         ORDER BY t.updated_at DESC
         LIMIT 42`
      ),
      upcomingPromise,
    ]);
    poolItems = res.rows.map(mapTitleSummaryRow).filter((item) => !kidsMode || isKidsSafeTitle(item));
    return buildReleaseSchedulePayload(poolItems, upcomingData, { kids: kidsMode });
  }

  const [seriesPage, animPage, upcomingData] = await Promise.all([
    listLatestTitles({ category: 'series', page: 1, limit: 24, kids: kidsMode }).catch(() => ({ items: [] })),
    listLatestTitles({ category: 'animation', page: 1, limit: 18, kids: kidsMode }).catch(() => ({ items: [] })),
    upcomingPromise,
  ]);
  const seen = new Set();
  for (const item of [...(seriesPage.items || []), ...(animPage.items || [])]) {
    if (item?.slug && !seen.has(item.slug) && (!kidsMode || isKidsSafeTitle(item))) {
      seen.add(item.slug);
      poolItems.push(item);
    }
  }

  return buildReleaseSchedulePayload(poolItems, upcomingData, { kids: kidsMode });
}
