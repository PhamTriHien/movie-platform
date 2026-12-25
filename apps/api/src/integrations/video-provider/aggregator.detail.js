import { localizeTitleDetail } from '../metadata/title-translation.service.js';
import { HttpError } from '../../common/errors.js';
import { enrichTitleDetailMetadata } from '../metadata/metadata-enrichment.service.js';
import { getAcFunTitleBySlug, resolveAcFunEpisodeById } from './acfun.live.js';
import { getAiFilmTitleBySlug, resolveAiFilmEpisodeById } from './ai-films.live.js';
import { getBilibiliTitleBySlug, resolveBilibiliEpisodeById } from './bilibili.live.js';
import { getDailymotionTitleBySlug, resolveDailymotionEpisodeById } from './dailymotion.live.js';
import { getArchiveTitleBySlug, resolveArchiveEpisodeById } from './internet-archive.live.js';
import { getMacCmsTitleBySlug, isMacCmsSlug, resolveMacCmsEpisodeById } from './maccms.live.js';
import { getK20TitleBySlug, resolveK20EpisodeById } from './k20-anime.live.js';
import { getNasaTitleBySlug, resolveNasaEpisodeById } from './nasa.live.js';
import { getNguonCTitleBySlug, resolveNguonCEpisodeById } from './nguonc.live.js';
import { getOdyseeTitleBySlug, resolveOdyseeEpisodeById } from './odysee.live.js';
import { getOPhimTitleBySlug, resolveOPhimEpisodeById } from './ophim.live.js';
import { getPeerTubeTitleBySlug, resolvePeerTubeEpisodeById } from './peertube.live.js';
import { getLiveTitleBySlug, resolveLiveEpisodeById } from './phimapi.live.js';
import { countryMatchesFilter } from './taxonomy.js';
import {
  derivePosterAspect,
  normalizeTitleDetail,
  normalizeTitleSummary,
} from './source-normalizer.js';
import { getVimeoTitleBySlug, resolveVimeoEpisodeById } from './vimeo.live.js';
import { getVsmovTitleBySlug, resolveVsmovEpisodeById } from './vsmov.live.js';
import { getWikimediaTitleBySlug, resolveWikimediaEpisodeById } from './wikimedia.live.js';
import { getYouTubeTitleBySlug, resolveYouTubeEpisodeById } from './youtube.live.js';
import {
  indexTitleSummary,
  recordEpisodeSlugMapping,
  aggregatedEpisodeIndex,
  scheduleEpisodeSlugIndexFlush,
  canonicalTitleSlug,
  rawSlugKey,
  searchableTitleCatalog,
  homeCache,
  parseModifiedTime,
  WATCHLIST_UPDATE_MAX_ITEMS,
  mapWithConcurrency,
  WATCHLIST_UPDATE_CONCURRENCY,
  hasEpisodeProgressed,
  episodeRehydrateInFlight,
  ensureEpisodeSlugIndexLoaded,
  persistedEpisodeSlugIndex,
} from './aggregator.state.js';
import { SOURCE_META_BY_KEY } from './aggregator.sources.js';
import { getCachedHomeRails } from './aggregator.home.js';

export function indexTitleDetail(detail) {
  if (!detail || !detail.slug) {
    return;
  }
  indexTitleSummary(detail);
  const cleanSlug = String(detail.slug).trim();
  const titleName = typeof detail.title === 'string' ? detail.title.trim() : '';
  const posterUrl = detail.posterUrl || detail.backdropUrl || null;
  const allEpisodes = [
    ...(Array.isArray(detail.episodes) ? detail.episodes : []),
    ...(Array.isArray(detail.seasons)
      ? detail.seasons.flatMap((s) => (Array.isArray(s?.episodes) ? s.episodes : []))
      : []),
  ];

  let updatedSlugIndex = false;
  for (const ep of allEpisodes) {
    const epId = typeof ep?.id === 'string' ? ep.id.trim() : '';
    if (!epId) continue;
    if (recordEpisodeSlugMapping(epId, cleanSlug)) {
      updatedSlugIndex = true;
    }
    const existing = resolveAnyLiveEpisodeById(epId);
    const nextTitleName = titleName || existing?.titleName || '';
    const nextEpTitle =
      typeof ep.title === 'string' && ep.title.trim()
        ? ep.title.trim()
        : existing?.episodeTitle || ep.episodeTitle || '';
    const nextPoster = posterUrl || existing?.posterUrl || ep.posterUrl || null;
    if (existing) {
      if (
        existing.titleName !== nextTitleName ||
        existing.episodeTitle !== nextEpTitle ||
        existing.posterUrl !== nextPoster
      ) {
        aggregatedEpisodeIndex.set(epId, {
          ...existing,
          titleName: nextTitleName,
          episodeTitle: nextEpTitle,
          posterUrl: nextPoster,
        });
      }
    } else if (
      (Array.isArray(ep.sources) && ep.sources.length > 0) ||
      typeof ep.hlsUrl === 'string' ||
      typeof ep.mp4Url === 'string' ||
      typeof ep.manifestUrl === 'string' ||
      typeof ep.resolveLiveStream === 'function'
    ) {
      aggregatedEpisodeIndex.set(epId, {
        ...ep,
        episodeId: ep.episodeId || epId,
        titleId: detail.id || ep.titleId || null,
        titleSlug: cleanSlug,
        titleName: nextTitleName,
        titleType: detail.type || ep.titleType || 'movie',
        episodeSlug: ep.slug || ep.episodeSlug || '',
        episodeTitle: nextEpTitle,
        posterUrl: nextPoster,
      });
    }
  }

  if (updatedSlugIndex) {
    scheduleEpisodeSlugIndexFlush();
  }
}

function mergeSecondaryWithPhimApi(
  secondaryDetail,
  phimApiDetail,
  resolveSecondaryEpisodeFn = resolveNguonCEpisodeById
) {
  if (!phimApiDetail) {
    return secondaryDetail;
  }

  const isNguonCPoster =
    typeof secondaryDetail.posterUrl === 'string' &&
    /img\.nguonc\.com/i.test(secondaryDetail.posterUrl);
  const bestPosterUrl =
    (!secondaryDetail.posterUrl || isNguonCPoster) && phimApiDetail.posterUrl
      ? phimApiDetail.posterUrl
      : secondaryDetail.posterUrl || phimApiDetail.posterUrl || null;
  const hasDistinctSecondaryBackdrop =
    Boolean(secondaryDetail.backdropUrl) &&
    secondaryDetail.backdropUrl !== secondaryDetail.posterUrl;
  const bestBackdropUrl = hasDistinctSecondaryBackdrop
    ? secondaryDetail.backdropUrl
    : phimApiDetail.backdropUrl || secondaryDetail.backdropUrl || null;

  const hasPhimEpisodes = Array.isArray(phimApiDetail.episodes) && phimApiDetail.episodes.length > 0;
  let mergedEpisodes = secondaryDetail.episodes || [];
  let seasons = secondaryDetail.seasons;

  if (hasPhimEpisodes) {
    const phimEpByNumber = new Map();
    for (const ep of phimApiDetail.episodes) {
      phimEpByNumber.set(ep.episodeNumber, ep);
    }

    mergedEpisodes = (secondaryDetail.episodes || []).map((secondaryEp) => {
      const existingRecord = resolveSecondaryEpisodeFn(secondaryEp.id);
      const matchingPhimEp = phimEpByNumber.get(secondaryEp.episodeNumber);
      const phimRecord = matchingPhimEp ? resolveLiveEpisodeById(matchingPhimEp.id) : null;

      if (!existingRecord || !phimRecord || !Array.isArray(phimRecord.sources) || phimRecord.sources.length === 0) {
        return secondaryEp;
      }

      const kkSources = phimRecord.sources.map((src) => ({
        ...src,
        label: `KKPhim • ${src.serverName}`,
        serverName: `KKPhim • ${src.serverName}`,
        streamType: 'hls',
        isDefault: false,
      }));

      const combinedSources = [...kkSources, ...(existingRecord.sources || [])].map((src, idx) => ({
        ...src,
        isDefault: idx === 0,
      }));

      aggregatedEpisodeIndex.set(secondaryEp.id, {
        ...existingRecord,
        titleName: secondaryDetail.title || phimApiDetail.title || existingRecord.titleName || '',
        episodeTitle: secondaryEp.title || existingRecord.episodeTitle || '',
        posterUrl: bestPosterUrl || existingRecord.posterUrl || null,
        manifestUrl: combinedSources[0].manifestUrl,
        streamType: combinedSources[0].streamType,
        sources: combinedSources,
      });

      return {
        ...secondaryEp,
        availableServers: combinedSources.map((s) => s.serverName),
      };
    });

    seasons =
      secondaryDetail.type === 'series' && mergedEpisodes.length > 0
        ? (secondaryDetail.seasons || []).map((season) => ({
            ...season,
            episodes: mergedEpisodes,
          }))
        : secondaryDetail.seasons;
  }

  return {
    ...secondaryDetail,
    posterUrl: bestPosterUrl,
    backdropUrl: bestBackdropUrl,
    synopsis: secondaryDetail.synopsis || phimApiDetail.synopsis || null,
    durationText: secondaryDetail.durationText || phimApiDetail.durationText || null,
    durationMinutes: secondaryDetail.durationMinutes ?? phimApiDetail.durationMinutes ?? null,
    showtimes: secondaryDetail.showtimes || phimApiDetail.showtimes || null,
    notify: secondaryDetail.notify || phimApiDetail.notify || null,
    trailerUrl: secondaryDetail.trailerUrl || phimApiDetail.trailerUrl || null,
    actors:
      Array.isArray(secondaryDetail.actors) && secondaryDetail.actors.length > 0
        ? secondaryDetail.actors
        : phimApiDetail.actors || [],
    directors:
      Array.isArray(secondaryDetail.directors) && secondaryDetail.directors.length > 0
        ? secondaryDetail.directors
        : phimApiDetail.directors || [],
    countries:
      Array.isArray(secondaryDetail.countries) && secondaryDetail.countries.length > 0
        ? secondaryDetail.countries
        : phimApiDetail.countries || [],
    status: secondaryDetail.status || phimApiDetail.status || null,
    statusLabel: secondaryDetail.statusLabel || phimApiDetail.statusLabel || null,
    isUpcoming: Boolean(secondaryDetail.isUpcoming || phimApiDetail.isUpcoming),
    releaseDate: secondaryDetail.releaseDate || phimApiDetail.releaseDate || null,
    releaseMonth: secondaryDetail.releaseMonth ?? phimApiDetail.releaseMonth ?? null,
    releaseYear: secondaryDetail.releaseYear ?? phimApiDetail.releaseYear ?? null,
    releaseLabel: secondaryDetail.releaseLabel || phimApiDetail.releaseLabel || null,
    alternativeNames:
      Array.isArray(secondaryDetail.alternativeNames) && secondaryDetail.alternativeNames.length > 0
        ? secondaryDetail.alternativeNames
        : phimApiDetail.alternativeNames || [],
    imdbId: secondaryDetail.imdbId || phimApiDetail.imdbId || null,
    tmdbId: secondaryDetail.tmdbId || phimApiDetail.tmdbId || null,
    rating: secondaryDetail.rating ?? phimApiDetail.rating ?? null,
    voteCount: secondaryDetail.voteCount ?? phimApiDetail.voteCount ?? null,
    seoMeta: {
      ...secondaryDetail.seoMeta,
      imdbId: secondaryDetail.imdbId || phimApiDetail.imdbId || null,
      tmdbId: secondaryDetail.tmdbId || phimApiDetail.tmdbId || null,
    },
    seasons,
    episodes: mergedEpisodes,
  };
}

function populateRelatedTitlesFallback(detail) {
  if (!detail || (Array.isArray(detail.relatedTitles) && detail.relatedTitles.length > 0)) {
    return detail;
  }
  const detailSlugKey = canonicalTitleSlug(detail.slug);
  const detailRawKey = rawSlugKey(detail.slug);
  const detailSource = typeof detail.source === 'string' ? detail.source.trim().toLowerCase() : '';
  const detailFamily = SOURCE_META_BY_KEY.get(detailSource)?.family || detailSource;
  const detailAspect = derivePosterAspect(detail);
  const detailGenreSlugs = new Set(
    Array.isArray(detail.genres) ? detail.genres.map((g) => g?.slug).filter(Boolean) : []
  );

  const pool = new Map();
  const collectCandidate = (item) => {
    if (!item || typeof item !== 'object' || !item.slug) return;
    if (canonicalTitleSlug(item.slug) === detailSlugKey) return;
    if (detailRawKey && rawSlugKey(item.slug) === detailRawKey) return;
    if (!pool.has(item.slug)) {
      pool.set(item.slug, item);
    }
  };

  for (const item of searchableTitleCatalog.values()) {
    collectCandidate(item);
  }
  const cachedHomeRails = getCachedHomeRails();
  if (Array.isArray(cachedHomeRails)) {
    for (const rail of cachedHomeRails) {
      if (Array.isArray(rail?.items)) {
        for (const item of rail.items) {
          collectCandidate(item);
        }
      }
    }
  }
  const cachedTopRated = homeCache.get('aggregated:top-rated:v1');
  if (Array.isArray(cachedTopRated)) {
    for (const item of cachedTopRated) {
      collectCandidate(item);
    }
  }

  if (pool.size === 0) {
    return detail;
  }

  const ranked = [];
  for (const candidate of pool.values()) {
    const candSource = typeof candidate.source === 'string' ? candidate.source.trim().toLowerCase() : '';
    const candFamily = SOURCE_META_BY_KEY.get(candSource)?.family || candSource;
    let genreOverlap = 0;
    if (detailGenreSlugs.size > 0 && Array.isArray(candidate.genres)) {
      for (const g of candidate.genres) {
        if (g?.slug && detailGenreSlugs.has(g.slug)) {
          genreOverlap += 1;
        }
      }
    }
    const sameSource = Boolean(detailSource && candSource && candSource === detailSource);
    const sameFamily = Boolean(detailFamily && candFamily && candFamily === detailFamily);
    const sameAspect = derivePosterAspect(candidate) === detailAspect;
    const sameType = Boolean(detail.type && candidate.type && candidate.type === detail.type);

    let score = 0;
    if (sameSource) score += 6;
    else if (sameFamily) score += 4;
    if (genreOverlap > 0) score += Math.min(genreOverlap, 3) * 3;
    if (sameAspect) score += 2;
    if (sameType) score += 1;
    if (
      detail.countryCode &&
      candidate.countryCode &&
      countryMatchesFilter(candidate.countryCode, detail.countryCode)
    ) {
      score += 1;
    }
    ranked.push({ candidate, score });
  }

  ranked.sort((a, b) => {
    if (b.score !== a.score) return b.score - a.score;
    return parseModifiedTime(b.candidate.modifiedAt) - parseModifiedTime(a.candidate.modifiedAt);
  });

  return {
    ...detail,
    relatedTitles: ranked.slice(0, 12).map((entry) => normalizeTitleSummary(entry.candidate)),
  };
}

async function finalizeTitleDetail(rawDetail) {
  const enriched = await enrichTitleDetailMetadata(rawDetail);
  const withRelated = populateRelatedTitlesFallback(enriched);
  const normalized = normalizeTitleDetail(withRelated, {
    resolveEpisode: resolveAnyLiveEpisodeById,
  });
  const localized = await localizeTitleDetail(normalized);
  indexTitleDetail(localized);
  return localized;
}

export async function getAggregatedTitleBySlug(slug) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const cleanSlug = slug.trim();

  for (const [pattern, loadDetail] of [
    [/^ia:/i, getArchiveTitleBySlug],
    [/^pt:/i, getPeerTubeTitleBySlug],
    [/^dm:/i, getDailymotionTitleBySlug],
    [/^ai:/i, getAiFilmTitleBySlug],
    [/^od:/i, getOdyseeTitleBySlug],
    [/^vm:/i, getVimeoTitleBySlug],
    [/^ns:/i, getNasaTitleBySlug],
    [/^wm:/i, getWikimediaTitleBySlug],
    [/^ac:/i, getAcFunTitleBySlug],
    [/^bl:/i, getBilibiliTitleBySlug],
    [/^k20:/i, getK20TitleBySlug],
    [/^yt:/i, getYouTubeTitleBySlug],
  ]) {
    if (pattern.test(cleanSlug)) {
      return finalizeTitleDetail(await loadDetail(cleanSlug));
    }
  }

  if (isMacCmsSlug(cleanSlug)) {
    return finalizeTitleDetail(await getMacCmsTitleBySlug(cleanSlug));
  }

  if (/^nc:/i.test(cleanSlug)) {
    const rawSlug = cleanSlug.replace(/^nc:/i, '').trim();
    const [ncRes, phimRes] = await Promise.allSettled([
      getNguonCTitleBySlug(cleanSlug),
      getLiveTitleBySlug(rawSlug),
    ]);

    if (ncRes.status !== 'fulfilled') {
      if (phimRes.status === 'fulfilled') {
        return finalizeTitleDetail(phimRes.value);
      }
      throw ncRes.reason;
    }

    const merged = mergeSecondaryWithPhimApi(
      ncRes.value,
      phimRes.status === 'fulfilled' ? phimRes.value : null,
      resolveNguonCEpisodeById
    );
    return finalizeTitleDetail(merged);
  }

  if (/^vs:/i.test(cleanSlug)) {
    const rawSlug = cleanSlug.replace(/^vs:/i, '').trim();
    const [vsRes, phimRes] = await Promise.allSettled([
      getVsmovTitleBySlug(cleanSlug),
      getLiveTitleBySlug(rawSlug),
    ]);

    if (vsRes.status !== 'fulfilled') {
      if (phimRes.status === 'fulfilled') {
        return finalizeTitleDetail(phimRes.value);
      }
      throw vsRes.reason;
    }

    const merged = mergeSecondaryWithPhimApi(
      vsRes.value,
      phimRes.status === 'fulfilled' ? phimRes.value : null,
      resolveVsmovEpisodeById
    );
    return finalizeTitleDetail(merged);
  }

  try {
    let phimDetail = await getLiveTitleBySlug(cleanSlug);
    if (!phimDetail.synopsis) {
      try {
        const ncFallback = await getNguonCTitleBySlug(cleanSlug, { prefixSlug: false });
        if (ncFallback) {
          phimDetail = {
            ...phimDetail,
            synopsis: phimDetail.synopsis || ncFallback.synopsis || null,
            actors:
              Array.isArray(phimDetail.actors) && phimDetail.actors.length > 0
                ? phimDetail.actors
                : ncFallback.actors || [],
            directors:
              Array.isArray(phimDetail.directors) && phimDetail.directors.length > 0
                ? phimDetail.directors
                : ncFallback.directors || [],
          };
        }
      } catch {
        // Non-fatal NguonC synopsis fallback
      }
    }
    return await finalizeTitleDetail(phimDetail);
  } catch (err) {
    if (err instanceof HttpError && err.statusCode === 400) {
      throw err;
    }
  }

  try {
    return await finalizeTitleDetail(await getNguonCTitleBySlug(cleanSlug, { prefixSlug: false }));
  } catch {
    // Fallback to VSMov / optional OPhim mirror
  }

  try {
    return await finalizeTitleDetail(await getVsmovTitleBySlug(cleanSlug, { prefixSlug: false }));
  } catch {
    // Fallback to optional OPhim mirror
  }

  const ophimDetail = await getOPhimTitleBySlug(cleanSlug);
  if (ophimDetail) {
    return finalizeTitleDetail(ophimDetail);
  }

  throw new HttpError(404, 'Title not found');
}

function buildCachedEpisodeCurrentLookup() {
  const lookup = new Map();
  const cachedHome = homeCache.get('aggregated:home:v1');
  if (cachedHome && Array.isArray(cachedHome.rails)) {
    for (const rail of cachedHome.rails) {
      for (const item of rail?.items || []) {
        if (item?.slug && typeof item.episodeCurrent === 'string' && item.episodeCurrent.trim()) {
          lookup.set(rawSlugKey(item.slug), item.episodeCurrent.trim());
        }
      }
    }
  }

  const cachedTopRated = homeCache.get('aggregated:top-rated:v1');
  if (Array.isArray(cachedTopRated)) {
    for (const item of cachedTopRated) {
      if (item?.slug && typeof item.episodeCurrent === 'string' && item.episodeCurrent.trim()) {
        lookup.set(rawSlugKey(item.slug), item.episodeCurrent.trim());
      }
    }
  }

  return lookup;
}

export async function checkWatchlistEpisodeUpdates(entries) {
  if (!Array.isArray(entries) || entries.length === 0) {
    return { updates: [] };
  }

  const sanitized = [];
  for (const entry of entries) {
    if (!entry || typeof entry !== 'object') continue;
    const slug = typeof entry.slug === 'string' ? entry.slug.trim() : '';
    if (!slug) continue;
    const knownEpisodeCurrent =
      typeof entry.knownEpisodeCurrent === 'string' && entry.knownEpisodeCurrent.trim()
        ? entry.knownEpisodeCurrent.trim()
        : null;
    sanitized.push({ slug, knownEpisodeCurrent });
    if (sanitized.length >= WATCHLIST_UPDATE_MAX_ITEMS) break;
  }

  if (sanitized.length === 0) {
    return { updates: [] };
  }

  const cachedLookup = buildCachedEpisodeCurrentLookup();

  const updates = await mapWithConcurrency(
    sanitized,
    WATCHLIST_UPDATE_CONCURRENCY,
    async (entry) => {
      const cachedEp = cachedLookup.get(rawSlugKey(entry.slug)) ?? null;
      if (cachedEp) {
        return {
          slug: entry.slug,
          latestEpisodeCurrent: cachedEp,
          hasNewEpisode: hasEpisodeProgressed(entry.knownEpisodeCurrent, cachedEp),
        };
      }

      try {
        const detail = await getAggregatedTitleBySlug(entry.slug);
        let latestEpisodeCurrent =
          detail?.seoMeta?.episodeCurrent ?? detail?.episodeCurrent ?? null;
        if (!latestEpisodeCurrent && Array.isArray(detail?.episodes) && detail.episodes.length > 0) {
          const lastEp = detail.episodes[detail.episodes.length - 1];
          latestEpisodeCurrent =
            detail.type === 'series' && lastEp?.episodeNumber
              ? `Tập ${lastEp.episodeNumber}`
              : 'Full';
        }
        return {
          slug: entry.slug,
          latestEpisodeCurrent: latestEpisodeCurrent ?? null,
          hasNewEpisode: hasEpisodeProgressed(entry.knownEpisodeCurrent, latestEpisodeCurrent),
        };
      } catch {
        return {
          slug: entry.slug,
          latestEpisodeCurrent: null,
          hasNewEpisode: false,
        };
      }
    }
  );

  return { updates };
}

export function resolveAnyLiveEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return (
    aggregatedEpisodeIndex.get(episodeId) ||
    resolveLiveEpisodeById(episodeId) ||
    resolveNguonCEpisodeById(episodeId) ||
    resolveVsmovEpisodeById(episodeId) ||
    resolveArchiveEpisodeById(episodeId) ||
    resolvePeerTubeEpisodeById(episodeId) ||
    resolveDailymotionEpisodeById(episodeId) ||
    resolveOdyseeEpisodeById(episodeId) ||
    resolveVimeoEpisodeById(episodeId) ||
    resolveNasaEpisodeById(episodeId) ||
    resolveWikimediaEpisodeById(episodeId) ||
    resolveAcFunEpisodeById(episodeId) ||
    resolveBilibiliEpisodeById(episodeId) ||
    resolveK20EpisodeById(episodeId) ||
    resolveYouTubeEpisodeById(episodeId) ||
    resolveAiFilmEpisodeById(episodeId) ||
    resolveMacCmsEpisodeById(episodeId) ||
    resolveOPhimEpisodeById(episodeId) ||
    null
  );
}

async function rehydrateTitleBySlugDeduped(slug) {
  let inflight = episodeRehydrateInFlight.get(slug);
  if (!inflight) {
    inflight = Promise.resolve()
      .then(() => getAggregatedTitleBySlug(slug))
      .catch(() => null)
      .finally(() => {
        if (episodeRehydrateInFlight.get(slug) === inflight) {
          episodeRehydrateInFlight.delete(slug);
        }
      });
    episodeRehydrateInFlight.set(slug, inflight);
  }
  await inflight;
}

export async function resolveAnyLiveEpisodeByIdAsync(episodeId, { titleSlug } = {}) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  const cleanId = episodeId.trim();
  if (!cleanId) {
    return null;
  }
  const immediate = resolveAnyLiveEpisodeById(cleanId);
  if (immediate) {
    return immediate;
  }

  await ensureEpisodeSlugIndexLoaded();
  const explicitSlug = typeof titleSlug === 'string' && titleSlug.trim() ? titleSlug.trim() : null;
  const persistedSlug = persistedEpisodeSlugIndex.get(cleanId) || null;
  const targetSlug = explicitSlug || persistedSlug;
  if (!targetSlug) {
    return null;
  }

  await rehydrateTitleBySlugDeduped(targetSlug);
  const rehydrated = resolveAnyLiveEpisodeById(cleanId);
  if (rehydrated) {
    return rehydrated;
  }

  if (explicitSlug && persistedSlug && persistedSlug !== explicitSlug) {
    await rehydrateTitleBySlugDeduped(persistedSlug);
    return resolveAnyLiveEpisodeById(cleanId);
  }

  return null;
}
