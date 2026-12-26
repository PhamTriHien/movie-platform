import fs from 'node:fs';
import fsp from 'node:fs/promises';
import path from 'node:path';
import readline from 'node:readline';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import zlib from 'node:zlib';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import { createTtlCache } from '../video-provider/provider-utils.js';
import { readZipEntries } from './zip-reader.js';

const IMDB_FILE_NAME = 'imdb.title.ratings.tsv.gz';
const MOVIELENS_ZIP_NAME = 'ml-latest-small.zip';
const MOVIELENS_INDEX_NAME = 'movielens-index.json';
const PACK_MULTIPLIER = 1_000_000_000;
const CINEMETA_TTL_MS = 60 * 60 * 1000;
const DOWNLOAD_TIMEOUT_MS = 120000;

let imdbMap = new Map();
let imdbLoaded = false;
let imdbLoading = false;

let movielensIndex = {
  moviesCount: 0,
  ratingsCount: 0,
  byImdb: Object.create(null),
  byTmdb: Object.create(null),
};
let movielensLoaded = false;
let movielensLoading = false;
let warmUpPromise = null;

const cinemetaCache = createTtlCache(500);
const DATASET_EXISTS_CACHE_TTL_MS = 30_000;

let datasetExistsCache = {
  dir: '',
  imdbExists: false,
  movielensExists: false,
  checkedAtMs: 0,
  inFlight: null,
};

async function fileExistsAsync(filePath) {
  try {
    await fsp.access(filePath);
    return true;
  } catch {
    return false;
  }
}

function updateDatasetExistsCache(dir, patch) {
  if (datasetExistsCache.dir !== dir) {
    datasetExistsCache = {
      dir,
      imdbExists: false,
      movielensExists: false,
      checkedAtMs: Date.now(),
      inFlight: null,
      ...patch,
    };
    return;
  }
  Object.assign(datasetExistsCache, patch, { checkedAtMs: Date.now() });
}

function refreshDatasetExistsCacheAsync() {
  const dir = getDatasetsDir();
  if (datasetExistsCache.inFlight && datasetExistsCache.dir === dir) {
    return datasetExistsCache.inFlight;
  }
  const imdbPath = getImdbFilePath();
  const mlZipPath = getMovieLensZipPath();
  const mlIndexPath = getMovieLensIndexPath();
  const run = Promise.all([
    fileExistsAsync(imdbPath),
    fileExistsAsync(mlZipPath),
    fileExistsAsync(mlIndexPath),
  ])
    .then(([imdbExists, zipExists, indexExists]) => {
      if (getDatasetsDir() === dir) {
        updateDatasetExistsCache(dir, {
          imdbExists,
          movielensExists: zipExists || indexExists,
        });
      }
    })
    .catch(() => {})
    .finally(() => {
      if (datasetExistsCache.inFlight === run) {
        datasetExistsCache.inFlight = null;
      }
    });
  datasetExistsCache.dir = dir;
  datasetExistsCache.inFlight = run;
  return run;
}

function getDatasetsDir() {
  return path.join(env.dataDir, 'datasets');
}

function getImdbFilePath() {
  return path.join(getDatasetsDir(), IMDB_FILE_NAME);
}

function getMovieLensZipPath() {
  return path.join(getDatasetsDir(), MOVIELENS_ZIP_NAME);
}

function getMovieLensIndexPath() {
  return path.join(getDatasetsDir(), MOVIELENS_INDEX_NAME);
}

function normalizeImdbId(raw) {
  if (typeof raw !== 'string') {
    return null;
  }
  const trimmed = raw.trim().toLowerCase();
  return /^tt\d+$/.test(trimmed) ? trimmed : null;
}

function formatNumericImdbId(rawNumeric) {
  const digits = String(rawNumeric ?? '').replace(/\D/g, '');
  if (!digits) {
    return null;
  }
  return `tt${digits.padStart(7, '0')}`;
}

function parseCsvLine(line) {
  const fields = [];
  let current = '';
  let inQuotes = false;

  for (let i = 0; i < line.length; i += 1) {
    const ch = line[i];
    if (ch === '"') {
      if (inQuotes && line[i + 1] === '"') {
        current += '"';
        i += 1;
      } else {
        inQuotes = !inQuotes;
      }
    } else if (ch === ',' && !inQuotes) {
      fields.push(current);
      current = '';
    } else {
      current += ch;
    }
  }
  fields.push(current);
  return fields;
}

async function downloadFileAtomically(url, destPath) {
  await assertSafeExternalUrl(url);
  await fsp.mkdir(path.dirname(destPath), { recursive: true });

  const response = await fetch(url, {
    signal: AbortSignal.timeout(DOWNLOAD_TIMEOUT_MS),
  });
  if (!response.ok || !response.body) {
    throw new Error(`Failed to download ${url}: HTTP ${response.status}`);
  }

  const tempPath = `${destPath}.${process.pid}.${Date.now()}.tmp`;
  try {
    const nodeStream = Readable.fromWeb(response.body);
    const writeStream = fs.createWriteStream(tempPath);
    await pipeline(nodeStream, writeStream);
    await fsp.rename(tempPath, destPath);
  } catch (err) {
    await fsp.rm(tempPath, { force: true }).catch(() => {});
    throw err;
  }
}

export async function loadImdbDatasetFromFile(filePath = getImdbFilePath()) {
  const exists = await fileExistsAsync(filePath);
  if (filePath === getImdbFilePath()) {
    updateDatasetExistsCache(getDatasetsDir(), { imdbExists: exists });
  }
  if (!exists) {
    return 0;
  }

  imdbLoading = true;
  const nextMap = new Map();

  try {
    const readStream = fs.createReadStream(filePath);
    const gunzip = zlib.createGunzip();
    const rl = readline.createInterface({
      input: readStream.pipe(gunzip),
      crlfDelay: Infinity,
    });

    let isHeader = true;
    for await (const line of rl) {
      if (isHeader) {
        isHeader = false;
        continue;
      }
      if (!line) {
        continue;
      }
      const tab1 = line.indexOf('\t');
      if (tab1 <= 0) continue;
      const tab2 = line.indexOf('\t', tab1 + 1);
      if (tab2 <= tab1) continue;

      const tconst = line.slice(0, tab1).trim().toLowerCase();
      const ratingFloat = Number.parseFloat(line.slice(tab1 + 1, tab2));
      const votes = Number.parseInt(line.slice(tab2 + 1), 10);

      if (!tconst.startsWith('tt') || !Number.isFinite(ratingFloat) || !Number.isInteger(votes) || votes <= 0) {
        continue;
      }

      const ratingTenths = Math.round(ratingFloat * 10);
      nextMap.set(tconst, ratingTenths * PACK_MULTIPLIER + votes);
    }

    imdbMap = nextMap;
    imdbLoaded = true;
    return imdbMap.size;
  } finally {
    imdbLoading = false;
  }
}

export async function buildMovieLensIndexFromZip(
  zipPath = getMovieLensZipPath(),
  indexPath = getMovieLensIndexPath()
) {
  if (!(await fileExistsAsync(zipPath))) {
    return null;
  }

  movielensLoading = true;
  try {
    const entries = await readZipEntries(zipPath, ['links.csv', 'ratings.csv', 'tags.csv']);
    const linksBuf = entries.get('links.csv');
    const ratingsBuf = entries.get('ratings.csv');
    const tagsBuf = entries.get('tags.csv');

    if (!linksBuf || !ratingsBuf) {
      throw new Error('MovieLens ZIP is missing required links.csv or ratings.csv');
    }

    const movieLinks = new Map();
    const linksLines = linksBuf.toString('utf8').split(/\r?\n/);
    for (let i = 1; i < linksLines.length; i += 1) {
      const line = linksLines[i];
      if (!line) continue;
      const [movieId, rawImdb, rawTmdb] = parseCsvLine(line);
      if (!movieId) continue;
      const imdbId = formatNumericImdbId(rawImdb);
      const tmdbId = rawTmdb ? rawTmdb.trim() || null : null;
      if (imdbId || tmdbId) {
        movieLinks.set(movieId.trim(), { imdbId, tmdbId });
      }
    }

    const ratingAcc = new Map();
    let totalRatingsCount = 0;
    const ratingsLines = ratingsBuf.toString('utf8').split(/\r?\n/);
    for (let i = 1; i < ratingsLines.length; i += 1) {
      const line = ratingsLines[i];
      if (!line) continue;
      const [, movieIdRaw, ratingRaw] = parseCsvLine(line);
      const movieId = movieIdRaw?.trim();
      const ratingVal = Number.parseFloat(ratingRaw);
      if (!movieId || !Number.isFinite(ratingVal)) continue;

      let acc = ratingAcc.get(movieId);
      if (!acc) {
        acc = { sum: 0, count: 0, histogram: [0, 0, 0, 0, 0] };
        ratingAcc.set(movieId, acc);
      }
      acc.sum += ratingVal;
      acc.count += 1;
      const bucket = Math.min(5, Math.max(1, Math.round(ratingVal))) - 1;
      acc.histogram[bucket] += 1;
      totalRatingsCount += 1;
    }

    const tagCountsByMovie = new Map();
    if (tagsBuf) {
      const tagsLines = tagsBuf.toString('utf8').split(/\r?\n/);
      for (let i = 1; i < tagsLines.length; i += 1) {
        const line = tagsLines[i];
        if (!line) continue;
        const [, movieIdRaw, tagRaw] = parseCsvLine(line);
        const movieId = movieIdRaw?.trim();
        const tag = tagRaw?.trim().toLowerCase();
        if (!movieId || !tag) continue;

        let movieTags = tagCountsByMovie.get(movieId);
        if (!movieTags) {
          movieTags = new Map();
          tagCountsByMovie.set(movieId, movieTags);
        }
        movieTags.set(tag, (movieTags.get(tag) || 0) + 1);
      }
    }

    const byImdb = Object.create(null);
    const byTmdb = Object.create(null);
    let moviesCount = 0;

    for (const [movieId, acc] of ratingAcc.entries()) {
      const link = movieLinks.get(movieId);
      if (!link || acc.count === 0) continue;

      const movieTags = tagCountsByMovie.get(movieId);
      const topTags = movieTags
        ? Array.from(movieTags.entries())
            .sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))
            .slice(0, 6)
            .map(([tag]) => tag)
        : [];

      const record = {
        rating: Number((acc.sum / acc.count).toFixed(2)),
        votes: acc.count,
        histogram: {
          1: acc.histogram[0],
          2: acc.histogram[1],
          3: acc.histogram[2],
          4: acc.histogram[3],
          5: acc.histogram[4],
        },
        tags: topTags,
      };

      if (link.imdbId) {
        byImdb[link.imdbId] = record;
      }
      if (link.tmdbId) {
        byTmdb[link.tmdbId] = record;
      }
      moviesCount += 1;
    }

    const indexPayload = {
      moviesCount,
      ratingsCount: totalRatingsCount,
      byImdb,
      byTmdb,
    };

    await fsp.mkdir(path.dirname(indexPath), { recursive: true });
    const tempPath = `${indexPath}.${process.pid}.${Date.now()}.tmp`;
    await fsp.writeFile(tempPath, JSON.stringify(indexPayload), 'utf8');
    await fsp.rename(tempPath, indexPath);

    movielensIndex = indexPayload;
    movielensLoaded = true;
    if (indexPath === getMovieLensIndexPath() || zipPath === getMovieLensZipPath()) {
      updateDatasetExistsCache(getDatasetsDir(), { movielensExists: true });
    }
    return indexPayload;
  } finally {
    movielensLoading = false;
  }
}

export async function loadMovieLensIndexFromDisk(
  indexPath = getMovieLensIndexPath(),
  zipPath = getMovieLensZipPath()
) {
  if (await fileExistsAsync(indexPath)) {
    movielensLoading = true;
    try {
      const raw = await fsp.readFile(indexPath, 'utf8');
      const parsed = JSON.parse(raw);
      movielensIndex = {
        moviesCount: Number(parsed?.moviesCount) || 0,
        ratingsCount: Number(parsed?.ratingsCount) || 0,
        byImdb: parsed?.byImdb && typeof parsed.byImdb === 'object' ? parsed.byImdb : Object.create(null),
        byTmdb: parsed?.byTmdb && typeof parsed.byTmdb === 'object' ? parsed.byTmdb : Object.create(null),
      };
      movielensLoaded = true;
      if (indexPath === getMovieLensIndexPath()) {
        updateDatasetExistsCache(getDatasetsDir(), { movielensExists: true });
      }
      return movielensIndex;
    } finally {
      movielensLoading = false;
    }
  }

  if (await fileExistsAsync(zipPath)) {
    return buildMovieLensIndexFromZip(zipPath, indexPath);
  }

  return null;
}

export function lookupImdbRating(imdbId) {
  const normalized = normalizeImdbId(imdbId);
  if (!normalized || !imdbLoaded) {
    return null;
  }
  const packed = imdbMap.get(normalized);
  if (packed === undefined) {
    return null;
  }
  const ratingTenths = Math.floor(packed / PACK_MULTIPLIER);
  const votes = packed % PACK_MULTIPLIER;
  return {
    imdbId: normalized,
    rating: Number((ratingTenths / 10).toFixed(1)),
    votes,
  };
}

export function lookupMovieLensRating({ imdbId, tmdbId } = {}) {
  if (!movielensLoaded) {
    return null;
  }
  const cleanImdb = normalizeImdbId(imdbId);
  const cleanTmdb = tmdbId !== null && tmdbId !== undefined ? String(tmdbId).trim() : '';

  const entry =
    (cleanImdb && movielensIndex.byImdb[cleanImdb]) ||
    (cleanTmdb && movielensIndex.byTmdb[cleanTmdb]) ||
    null;

  if (!entry) {
    return null;
  }

  return {
    rating: Number(entry.rating),
    scale: 5,
    votes: Number(entry.votes),
    histogram: entry.histogram || {},
    tags: Array.isArray(entry.tags) ? entry.tags : [],
  };
}

export async function lookupCinemetaRating(imdbId) {
  const normalized = normalizeImdbId(imdbId);
  if (!normalized || !env.cinemetaBaseUrl) {
    return null;
  }

  const cached = cinemetaCache.get(normalized);
  if (cached !== null) {
    return cached === false ? null : cached;
  }

  for (const mediaType of ['movie', 'series']) {
    try {
      const url = `${env.cinemetaBaseUrl}/meta/${mediaType}/${encodeURIComponent(normalized)}.json`;
      await assertSafeExternalUrl(url);
      const response = await fetch(url, {
        headers: { accept: 'application/json' },
        signal: AbortSignal.timeout(5000),
      });
      if (!response.ok) {
        continue;
      }
      const payload = await response.json();
      const rawScore = payload?.meta?.imdbRating;
      const parsed = Number.parseFloat(String(rawScore ?? ''));
      if (Number.isFinite(parsed) && parsed > 0) {
        const result = {
          imdbId: normalized,
          rating: Number(parsed.toFixed(1)),
          votes: null,
        };
        cinemetaCache.set(normalized, result, CINEMETA_TTL_MS);
        return result;
      }
    } catch {
      // Non-fatal Cinemeta lookup failure
    }
  }

  cinemetaCache.set(normalized, false, CINEMETA_TTL_MS);
  return null;
}

export async function syncAllRatingsDatasets({ forceRefresh = false } = {}) {
  const imdbPath = getImdbFilePath();
  const mlZipPath = getMovieLensZipPath();
  const mlIndexPath = getMovieLensIndexPath();

  if (forceRefresh || !(await fileExistsAsync(imdbPath))) {
    await downloadFileAtomically(env.imdbRatingsDatasetUrl, imdbPath);
  }
  if (forceRefresh || !(await fileExistsAsync(mlZipPath))) {
    await downloadFileAtomically(env.movielensDatasetUrl, mlZipPath);
  }

  const imdbCount = await loadImdbDatasetFromFile(imdbPath);
  const mlIndex = await buildMovieLensIndexFromZip(mlZipPath, mlIndexPath);
  await refreshDatasetExistsCacheAsync();

  return {
    imdbCount,
    movielensMoviesCount: mlIndex?.moviesCount ?? 0,
    movielensRatingsCount: mlIndex?.ratingsCount ?? 0,
  };
}

export function warmUpRatingsDatasets() {
  if (warmUpPromise) {
    return warmUpPromise;
  }

  warmUpPromise = (async () => {
    try {
      const imdbPath = getImdbFilePath();
      const mlIndexPath = getMovieLensIndexPath();
      const mlZipPath = getMovieLensZipPath();

      const [hasImdb, hasMlIndex, hasMlZip] = await Promise.all([
        fileExistsAsync(imdbPath),
        fileExistsAsync(mlIndexPath),
        fileExistsAsync(mlZipPath),
      ]);
      updateDatasetExistsCache(getDatasetsDir(), {
        imdbExists: hasImdb,
        movielensExists: hasMlIndex || hasMlZip,
      });

      if (hasImdb) {
        await loadImdbDatasetFromFile(imdbPath);
      }
      if (hasMlIndex || hasMlZip) {
        await loadMovieLensIndexFromDisk(mlIndexPath, mlZipPath);
      }

      if (env.nodeEnv === 'test') {
        return;
      }

      if (!imdbLoaded || !movielensLoaded) {
        await syncAllRatingsDatasets({ forceRefresh: false });
      }
    } catch (err) {
      console.warn('Ratings datasets warm-up skipped/failed:', err.message);
    }
  })();

  return warmUpPromise;
}

export function getRatingsDatasetsStats() {
  const dir = getDatasetsDir();
  const now = Date.now();
  const cacheValid =
    datasetExistsCache.dir === dir &&
    datasetExistsCache.checkedAtMs > 0 &&
    now - datasetExistsCache.checkedAtMs < DATASET_EXISTS_CACHE_TTL_MS;
  if (!cacheValid) {
    void refreshDatasetExistsCacheAsync();
  }
  const sameDir = datasetExistsCache.dir === dir;
  return {
    imdb: {
      loaded: imdbLoaded,
      loading: imdbLoading,
      count: imdbMap.size,
      fileExists: imdbLoaded || (sameDir && datasetExistsCache.imdbExists),
    },
    movielens: {
      loaded: movielensLoaded,
      loading: movielensLoading,
      moviesCount: movielensIndex.moviesCount,
      ratingsCount: movielensIndex.ratingsCount,
      fileExists: movielensLoaded || (sameDir && datasetExistsCache.movielensExists),
    },
  };
}

export function resetRatingsDatasetsForTests() {
  imdbMap = new Map();
  imdbLoaded = false;
  imdbLoading = false;
  movielensIndex = {
    moviesCount: 0,
    ratingsCount: 0,
    byImdb: Object.create(null),
    byTmdb: Object.create(null),
  };
  movielensLoaded = false;
  movielensLoading = false;
  warmUpPromise = null;
  datasetExistsCache = {
    dir: '',
    imdbExists: false,
    movielensExists: false,
    checkedAtMs: 0,
    inFlight: null,
  };
  cinemetaCache.clear();
}
