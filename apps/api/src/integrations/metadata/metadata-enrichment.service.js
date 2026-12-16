import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import {
  createTtlCache,
  extractDateFromVietnameseText,
  formatReleaseLabel,
  isValidHttpUrl,
  normalizeImdbId,
  normalizeSynopsis,
  normalizeTmdbId,
  parseDurationMinutes,
  parseIsoReleaseDate,
  parseReleaseYear,
  toArray,
} from '../video-provider/provider-utils.js';

const CINEMETA_TTL_MS = 6 * 60 * 60 * 1000;
const WIKIDATA_TTL_MS = 12 * 60 * 60 * 1000;
const NEGATIVE_TTL_MS = 30 * 60 * 1000;
const CINEMETA_TIMEOUT_MS = 5000;
const WIKIDATA_TIMEOUT_MS = 7000;
const WIKIDATA_CHUNK_SIZE = 40;
const CINEMETA_CONCURRENCY = 6;

const cinemetaCache = createTtlCache(500);
const wikidataCache = createTtlCache(1000);

function cleanStringList(rawList) {
  const seen = new Set();
  const out = [];
  for (const entry of toArray(rawList)) {
    const val = typeof entry === 'string' ? entry.trim() : String(entry ?? '').trim();
    if (!val || seen.has(val)) {
      continue;
    }
    seen.add(val);
    out.push(val);
  }
  return out;
}

function cleanOptionalText(raw) {
  if (typeof raw !== 'string') {
    return null;
  }
  const trimmed = raw.trim();
  return trimmed || null;
}

function normalizeMetahubPosterUrl(rawUrl) {
  if (!isValidHttpUrl(rawUrl)) {
    return null;
  }
  return rawUrl.trim().replace(/\/poster\/small\//i, '/poster/large/');
}

export function isLowResBackdropUrl(backdropUrl, posterUrl) {
  const cleanBackdrop = typeof backdropUrl === 'string' ? backdropUrl.trim() : '';
  if (!cleanBackdrop) {
    return true;
  }
  const cleanPoster = typeof posterUrl === 'string' ? posterUrl.trim() : '';
  if (cleanPoster && cleanBackdrop === cleanPoster) {
    return true;
  }
  return /phimimg\.com\/uploads\/movies\/\d+\/.*-thumb.*\.webp/i.test(cleanBackdrop);
}

function isLowResPosterUrl(posterUrl) {
  const cleanPoster = typeof posterUrl === 'string' ? posterUrl.trim() : '';
  if (!cleanPoster) {
    return true;
  }
  return (
    /img\.nguonc\.com\//i.test(cleanPoster) ||
    /phimimg\.com\/uploads\/movies\/\d+\/.*-poster.*\.webp/i.test(cleanPoster)
  );
}

function isEarlierReleaseDate(candidate, existing) {
  if (!existing) return true;
  if (candidate.releaseYear !== existing.releaseYear) {
    return candidate.releaseYear < existing.releaseYear;
  }
  if (candidate.releaseMonth !== existing.releaseMonth) {
    return candidate.releaseMonth < existing.releaseMonth;
  }
  if (candidate.releaseDay !== null && existing.releaseDay !== null) {
    return candidate.releaseDay < existing.releaseDay;
  }
  return candidate.releaseDay !== null && existing.releaseDay === null;
}

async function mapWithConcurrency(items, concurrency, mapper) {
  if (items.length === 0) {
    return [];
  }
  const results = new Array(items.length);
  let nextIndex = 0;
  const workerCount = Math.min(concurrency, items.length);

  await Promise.all(
    Array.from({ length: workerCount }, async () => {
      while (nextIndex < items.length) {
        const currentIndex = nextIndex;
        nextIndex += 1;
        results[currentIndex] = await mapper(items[currentIndex], currentIndex);
      }
    })
  );

  return results;
}

export async function fetchCinemetaMetadata(imdbId, mediaTypeHint) {
  const normalized = normalizeImdbId(imdbId);
  if (!normalized || !env.cinemetaBaseUrl) {
    return null;
  }

  const cacheKey = `cinemeta:${normalized}`;
  const cached = cinemetaCache.get(cacheKey);
  if (cached === false) {
    return null;
  }
  if (cached) {
    return cached;
  }

  const order = mediaTypeHint === 'series' ? ['series', 'movie'] : ['movie', 'series'];

  try {
    for (const mediaType of order) {
      const url = `${env.cinemetaBaseUrl}/meta/${mediaType}/${encodeURIComponent(normalized)}.json`;
      const validatedUrl = await assertSafeExternalUrl(url);
      const response = await fetch(validatedUrl.toString(), {
        headers: { accept: 'application/json' },
        signal: AbortSignal.timeout(CINEMETA_TIMEOUT_MS),
      });

      if (!response.ok) {
        continue;
      }

      const payload = await response.json();
      const meta = payload?.meta;
      if (!meta || typeof meta !== 'object') {
        continue;
      }

      const parsedDate = parseIsoReleaseDate(meta.released);
      const fallbackYear = parseReleaseYear(meta.releaseInfo ?? meta.year);
      const releaseYear = parsedDate?.releaseYear ?? fallbackYear ?? null;
      const releaseMonth = parsedDate?.releaseMonth ?? null;
      const releaseDay = parsedDate?.releaseDay ?? null;
      const releaseDate = parsedDate?.releaseDate ?? null;

      const durationMinutes = parseDurationMinutes(meta.runtime);
      const durationText = durationMinutes ? `${durationMinutes} phút` : null;

      const parsedRating = Number.parseFloat(String(meta.imdbRating ?? ''));
      const imdbRating =
        Number.isFinite(parsedRating) && parsedRating > 0 && parsedRating <= 10
          ? Number(parsedRating.toFixed(1))
          : null;

      const normalizedMeta = {
        description: normalizeSynopsis(meta.description),
        releaseDate,
        releaseYear,
        releaseMonth,
        releaseDay,
        durationText,
        durationMinutes,
        awards: cleanOptionalText(meta.awards),
        directors: cleanStringList(meta.director ?? meta.directors),
        actors: cleanStringList(meta.cast ?? meta.actors),
        writers: cleanStringList(meta.writer ?? meta.writers),
        ageRating: cleanOptionalText(meta.ageRating ?? meta.certification),
        imdbRating,
        background: isValidHttpUrl(meta.background) ? meta.background.trim() : null,
        poster: normalizeMetahubPosterUrl(meta.poster),
      };

      cinemetaCache.set(cacheKey, normalizedMeta, CINEMETA_TTL_MS);
      return normalizedMeta;
    }

    cinemetaCache.set(cacheKey, false, NEGATIVE_TTL_MS);
    return null;
  } catch {
    return null;
  }
}

function chunkArray(values, size) {
  const chunks = [];
  for (let i = 0; i < values.length; i += size) {
    chunks.push(values.slice(i, i + size));
  }
  return chunks;
}

function parseWikidataBindingDate(binding) {
  const rawDate = binding?.date?.value;
  const precision = Number.parseInt(String(binding?.precision?.value ?? ''), 10);
  if (typeof rawDate !== 'string' || !Number.isInteger(precision) || precision < 10) {
    return null;
  }
  const cleanDate = rawDate.trim().replace(/^\+/, '');
  const parsed = parseIsoReleaseDate(cleanDate);
  if (!parsed) {
    return null;
  }
  if (precision === 10) {
    const mm = String(parsed.releaseMonth).padStart(2, '0');
    return {
      releaseDate: `${parsed.releaseYear}-${mm}`,
      releaseYear: parsed.releaseYear,
      releaseMonth: parsed.releaseMonth,
      releaseDay: null,
    };
  }
  return parsed;
}

async function queryWikidataChunk({ ids, variableName, propertyId, cachePrefix, targetMap }) {
  if (ids.length === 0 || !env.wikidataSparqlUrl) {
    return;
  }

  const valuesClause = ids.map((id) => `"${id.replace(/["\\]/g, '')}"`).join(' ');
  const sparql = [
    `SELECT ?${variableName} ?date ?precision WHERE {`,
    `  VALUES ?${variableName} { ${valuesClause} }`,
    `  ?item wdt:${propertyId} ?${variableName} ; p:P577 ?stmt .`,
    `  ?stmt psv:P577 ?val .`,
    `  ?val wikibase:timeValue ?date ; wikibase:timePrecision ?precision .`,
    `  FILTER(?precision >= 10)`,
    `}`,
  ].join('\n');

  const url = `${env.wikidataSparqlUrl}?format=json&query=${encodeURIComponent(sparql)}`;
  try {
    const validatedUrl = await assertSafeExternalUrl(url);
    const response = await fetch(validatedUrl.toString(), {
      headers: {
        accept: 'application/sparql-results+json',
        'User-Agent': 'MoviePlatformCatalog/1.0',
      },
      signal: AbortSignal.timeout(WIKIDATA_TIMEOUT_MS),
    });

    if (!response.ok) {
      return;
    }

    const payload = await response.json();
    const bindings = Array.isArray(payload?.results?.bindings) ? payload.results.bindings : [];
    const bestById = new Map();

    for (const binding of bindings) {
      const rawId = binding?.[variableName]?.value;
      const id = typeof rawId === 'string' ? rawId.trim() : '';
      if (!id) {
        continue;
      }
      const normalizedId = variableName === 'imdb' ? id.toLowerCase() : id;
      const parsedDate = parseWikidataBindingDate(binding);
      if (!parsedDate) {
        continue;
      }
      const prev = bestById.get(normalizedId);
      if (isEarlierReleaseDate(parsedDate, prev)) {
        bestById.set(normalizedId, parsedDate);
      }
    }

    for (const id of ids) {
      const matched = bestById.get(id);
      if (matched) {
        wikidataCache.set(`${cachePrefix}:${id}`, matched, WIKIDATA_TTL_MS);
        targetMap.set(id, matched);
      } else {
        wikidataCache.set(`${cachePrefix}:${id}`, false, NEGATIVE_TTL_MS);
      }
    }
  } catch {
    // Non-fatal external enrichment error
  }
}

export async function fetchWikidataReleaseDatesBatch(items) {
  const byImdb = new Map();
  const byTmdbMovie = new Map();
  const byTmdbTv = new Map();

  if (!env.wikidataSparqlUrl || !Array.isArray(items) || items.length === 0) {
    return { byImdb, byTmdbMovie, byTmdbTv };
  }

  const uncachedImdb = new Set();
  const uncachedTmdbMovie = new Set();
  const uncachedTmdbTv = new Set();

  for (const item of items) {
    if (!item || typeof item !== 'object') {
      continue;
    }

    const imdbId = normalizeImdbId(item.imdbId);
    if (imdbId) {
      const cached = wikidataCache.get(`imdb:${imdbId}`);
      if (cached && cached !== false) {
        byImdb.set(imdbId, cached);
      } else if (cached === null) {
        uncachedImdb.add(imdbId);
      }
    }

    const tmdbId = normalizeTmdbId(item.tmdbId);
    if (tmdbId && /^\d+$/.test(tmdbId)) {
      const isSeries = item.type === 'series';
      const prefix = isSeries ? 'tmdb:tv' : 'tmdb:movie';
      const targetMap = isSeries ? byTmdbTv : byTmdbMovie;
      const uncachedSet = isSeries ? uncachedTmdbTv : uncachedTmdbMovie;

      const cached = wikidataCache.get(`${prefix}:${tmdbId}`);
      if (cached && cached !== false) {
        targetMap.set(tmdbId, cached);
      } else if (cached === null) {
        uncachedSet.add(tmdbId);
      }
    }
  }

  const chunkTasks = [
    ...chunkArray(Array.from(uncachedImdb), WIKIDATA_CHUNK_SIZE).map((chunk) => ({
      ids: chunk,
      variableName: 'imdb',
      propertyId: 'P345',
      cachePrefix: 'imdb',
      targetMap: byImdb,
    })),
    ...chunkArray(Array.from(uncachedTmdbMovie), WIKIDATA_CHUNK_SIZE).map((chunk) => ({
      ids: chunk,
      variableName: 'tmdb',
      propertyId: 'P4947',
      cachePrefix: 'tmdb:movie',
      targetMap: byTmdbMovie,
    })),
    ...chunkArray(Array.from(uncachedTmdbTv), WIKIDATA_CHUNK_SIZE).map((chunk) => ({
      ids: chunk,
      variableName: 'tmdb',
      propertyId: 'P4983',
      cachePrefix: 'tmdb:tv',
      targetMap: byTmdbTv,
    })),
  ];

  await mapWithConcurrency(chunkTasks, 3, (task) => queryWikidataChunk(task));

  return { byImdb, byTmdbMovie, byTmdbTv };
}

function applyReleaseDate(item, parsedDate) {
  if (!parsedDate) {
    return item;
  }
  const releaseYear = parsedDate.releaseYear ?? item.releaseYear ?? null;
  const releaseMonth = parsedDate.releaseMonth ?? item.releaseMonth ?? null;
  const releaseDate = parsedDate.releaseDate ?? item.releaseDate ?? null;
  return {
    ...item,
    releaseDate,
    releaseMonth,
    releaseYear,
    releaseLabel: formatReleaseLabel({ releaseYear, releaseMonth }),
  };
}

export async function enrichItemsWithReleaseDates(
  items,
  { includeCinemetaFallback = false, cinemetaLimit = 24 } = {}
) {
  if (!Array.isArray(items) || items.length === 0) {
    return [];
  }

  const cloned = items.map((item) => {
    if (!item || typeof item !== 'object') {
      return item;
    }
    const releaseYear = item.releaseYear ?? null;
    const releaseMonth = item.releaseMonth ?? null;
    const releaseDate = item.releaseDate ?? null;
    return {
      ...item,
      releaseDate,
      releaseMonth,
      releaseYear,
      releaseLabel: item.releaseLabel ?? formatReleaseLabel({ releaseYear, releaseMonth }),
    };
  });

  const wikidata = await fetchWikidataReleaseDatesBatch(cloned);

  for (let i = 0; i < cloned.length; i += 1) {
    const item = cloned[i];
    if (!item || typeof item !== 'object' || item.releaseMonth) {
      continue;
    }
    const imdbId = normalizeImdbId(item.imdbId);
    const tmdbId = normalizeTmdbId(item.tmdbId);
    const fromImdb = imdbId ? wikidata.byImdb.get(imdbId) : null;
    const fromTmdb = tmdbId
      ? (item.type === 'series' ? wikidata.byTmdbTv.get(tmdbId) : wikidata.byTmdbMovie.get(tmdbId))
      : null;
    const matched = fromImdb || fromTmdb || null;
    if (matched) {
      cloned[i] = applyReleaseDate(item, matched);
    }
  }

  if (includeCinemetaFallback) {
    const candidates = [];
    for (let i = 0; i < cloned.length; i += 1) {
      const item = cloned[i];
      if (item && typeof item === 'object' && !item.releaseMonth && normalizeImdbId(item.imdbId)) {
        candidates.push({ index: i, imdbId: item.imdbId, type: item.type });
        if (candidates.length >= cinemetaLimit) {
          break;
        }
      }
    }

    await mapWithConcurrency(candidates, CINEMETA_CONCURRENCY, async ({ index, imdbId, type }) => {
      const meta = await fetchCinemetaMetadata(imdbId, type);
      if (!meta) {
        return;
      }
      let updated = cloned[index];
      if (meta.releaseMonth) {
        updated = applyReleaseDate(updated, meta);
      } else if (!updated.releaseYear && meta.releaseYear) {
        updated = {
          ...updated,
          releaseYear: meta.releaseYear,
          releaseLabel: formatReleaseLabel({ releaseYear: meta.releaseYear, releaseMonth: updated.releaseMonth }),
        };
      }
      if (!normalizeSynopsis(updated.synopsis) && meta.description) {
        updated = { ...updated, synopsis: meta.description };
      }
      if (!updated.durationText && meta.durationText) {
        updated = { ...updated, durationText: meta.durationText };
      }
      if (!updated.durationMinutes && meta.durationMinutes) {
        updated = { ...updated, durationMinutes: meta.durationMinutes };
      }
      cloned[index] = updated;
    });
  }

  return cloned;
}

export async function enrichTitleDetailMetadata(detail) {
  if (!detail || typeof detail !== 'object') {
    return detail;
  }

  let enriched = { ...detail };

  if (!enriched.releaseMonth) {
    const fromText =
      extractDateFromVietnameseText(enriched.showtimes) ||
      extractDateFromVietnameseText(enriched.notify);
    if (fromText) {
      enriched = applyReleaseDate(enriched, fromText);
    }
  }

  const hasSynopsis = normalizeSynopsis(enriched.synopsis) !== null;
  const needsCinemeta =
    Boolean(normalizeImdbId(enriched.imdbId)) &&
    (!hasSynopsis ||
      !enriched.releaseMonth ||
      !enriched.durationText ||
      !enriched.ageRating ||
      !enriched.awards ||
      !Array.isArray(enriched.writers) ||
      enriched.writers.length === 0 ||
      !Array.isArray(enriched.directors) ||
      enriched.directors.length === 0 ||
      !Array.isArray(enriched.actors) ||
      enriched.actors.length === 0 ||
      isLowResBackdropUrl(enriched.backdropUrl, enriched.posterUrl) ||
      isLowResPosterUrl(enriched.posterUrl));

  if (needsCinemeta) {
    const meta = await fetchCinemetaMetadata(enriched.imdbId, enriched.type);
    if (meta) {
      if (meta.background && isLowResBackdropUrl(enriched.backdropUrl, enriched.posterUrl)) {
        enriched.backdropUrl = meta.background;
      }
      if (meta.poster && isLowResPosterUrl(enriched.posterUrl)) {
        enriched.posterUrl = meta.poster;
      }
      if (!hasSynopsis && meta.description) {
        enriched.synopsis = meta.description;
      }
      if (!enriched.releaseMonth && meta.releaseMonth) {
        enriched = applyReleaseDate(enriched, meta);
      } else if (!enriched.releaseYear && meta.releaseYear) {
        enriched.releaseYear = meta.releaseYear;
      }
      if (!enriched.durationText && meta.durationText) {
        enriched.durationText = meta.durationText;
      }
      if (!enriched.durationMinutes && meta.durationMinutes) {
        enriched.durationMinutes = meta.durationMinutes;
      }
      if (!enriched.ageRating && meta.ageRating) {
        enriched.ageRating = meta.ageRating;
      }
      if (!enriched.awards && meta.awards) {
        enriched.awards = meta.awards;
      }
      if ((!Array.isArray(enriched.writers) || enriched.writers.length === 0) && meta.writers.length > 0) {
        enriched.writers = meta.writers;
      }
      if ((!Array.isArray(enriched.directors) || enriched.directors.length === 0) && meta.directors.length > 0) {
        enriched.directors = meta.directors;
      }
      if ((!Array.isArray(enriched.actors) || enriched.actors.length === 0) && meta.actors.length > 0) {
        enriched.actors = meta.actors;
      }
    }
  }

  if (!enriched.releaseMonth && (normalizeImdbId(enriched.imdbId) || normalizeTmdbId(enriched.tmdbId))) {
    const wd = await fetchWikidataReleaseDatesBatch([enriched]);
    const imdbId = normalizeImdbId(enriched.imdbId);
    const tmdbId = normalizeTmdbId(enriched.tmdbId);
    const matched =
      (imdbId ? wd.byImdb.get(imdbId) : null) ||
      (tmdbId ? (enriched.type === 'series' ? wd.byTmdbTv.get(tmdbId) : wd.byTmdbMovie.get(tmdbId)) : null);
    if (matched) {
      enriched = applyReleaseDate(enriched, matched);
    }
  }

  enriched.releaseDate = enriched.releaseDate ?? null;
  enriched.releaseMonth = enriched.releaseMonth ?? null;
  enriched.releaseYear = enriched.releaseYear ?? null;
  enriched.releaseLabel = formatReleaseLabel({
    releaseYear: enriched.releaseYear,
    releaseMonth: enriched.releaseMonth,
  });

  return enriched;
}

export function clearMetadataEnrichmentCache() {
  cinemetaCache.clear();
  wikidataCache.clear();
}
