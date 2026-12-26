import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import fsp from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import { sanitizeUpstreamHeaders } from '../../integrations/video-provider/external-hls.provider.js';
import { verifyHlsProxyToken } from './playback-token.service.js';
import { formatVttTimestamp } from './subtitle-vtt.util.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const TRICKPLAY_SCRIPT_PATH = path.resolve(__dirname, '../../../scripts/trickplay_worker.py');

export const MAX_CONCURRENT_TRICKPLAY_JOBS = 2;
export const MAX_TRICKPLAY_CACHE_EPISODES = 50;
export const MAX_TRICKPLAY_CACHE_BYTES = 250 * 1024 * 1024;
const MAX_QUEUED_TRICKPLAY_JOBS = 16;
const MAX_ERROR_JOBS = 64;
const MAX_TRACKED_JOBS = 200;
const ERROR_JOB_TTL_MS = 10 * 60 * 1000;
const WORKER_TIMEOUT_MS = 180 * 1000;
const CACHE_ID_RE = /^[0-9a-f]{40}$/;
const SHEET_FILENAME_RE = /^sheet-(\d{1,2})\.webp$/;
const VOLATILE_STREAM_PARAMS = new Set([
  'token',
  'sign',
  'exp',
  'expires',
  'sig',
  'auth_key',
  'wssecret',
  'wstime',
]);

const jobsByCacheId = new Map();
const activeTrickplayProcs = new Set();
const jobQueue = [];
let activeWorkers = 0;
let customSpawner = null;
let pruneRunning = false;

function getCacheRoot() {
  return path.join(env.dataDir, 'trickplay-cache');
}

export function normalizeTrickplayStreamUrl(rawUrl) {
  try {
    const parsed = new URL(String(rawUrl || '').trim());
    parsed.hash = '';
    const kept = [];
    for (const [k, v] of parsed.searchParams.entries()) {
      if (!VOLATILE_STREAM_PARAMS.has(k.toLowerCase())) {
        kept.push([k, v]);
      }
    }
    kept.sort((a, b) => a[0].localeCompare(b[0]) || a[1].localeCompare(b[1]));
    parsed.search = '';
    for (const [k, v] of kept) {
      parsed.searchParams.append(k, v);
    }
    return parsed.toString();
  } catch {
    return String(rawUrl || '').trim();
  }
}

export function computeTrickplayCacheId(episodeId, streamUrl) {
  const cleanEp = String(episodeId || '').trim();
  const normUrl = normalizeTrickplayStreamUrl(streamUrl);
  return crypto.createHash('sha1').update(`${cleanEp}::${normUrl}`).digest('hex');
}

export function validateTrickplayCacheId(rawCacheId) {
  const clean = typeof rawCacheId === 'string' ? rawCacheId.trim().toLowerCase() : '';
  if (!CACHE_ID_RE.test(clean)) {
    throw new HttpError(400, 'Invalid trickplay cacheId');
  }
  return clean;
}

export function validateTrickplaySheetIndex(rawIndex) {
  const clean = String(rawIndex ?? '').trim();
  if (!/^\d{1,2}$/.test(clean)) {
    throw new HttpError(400, 'Invalid trickplay sheet index');
  }
  return Number.parseInt(clean, 10);
}

export function formatStoryboardVtt(
  tiles,
  { tileWidth = 160, tileHeight = 90, cols = 10, rows = 10 } = {}
) {
  if (!Array.isArray(tiles) || tiles.length === 0) {
    return 'WEBVTT\n\n';
  }
  const safeCols = Math.max(1, Number(cols) || 10);
  const safeRows = Math.max(1, Number(rows) || 10);
  const safeW = Math.max(1, Number(tileWidth) || 160);
  const safeH = Math.max(1, Number(tileHeight) || 90);
  const perSheet = safeCols * safeRows;

  const blocks = [];
  for (let idx = 0; idx < tiles.length; idx += 1) {
    const tile = tiles[idx];
    const startSec = Math.max(0, Number(tile?.startSeconds ?? tile?.start ?? 0) || 0);
    const endSec = Math.max(
      startSec + 0.5,
      Number(tile?.endSeconds ?? tile?.end ?? startSec + 10) || startSec + 10
    );
    const sheetIdx = Math.floor(idx / perSheet);
    const localIdx = idx % perSheet;
    const col = localIdx % safeCols;
    const row = Math.floor(localIdx / safeCols);
    const x = col * safeW;
    const y = row * safeH;
    blocks.push(
      `${formatVttTimestamp(startSec)} --> ${formatVttTimestamp(endSec)}\n` +
        `sheet-${sheetIdx}.webp#xywh=${x},${y},${safeW},${safeH}`
    );
  }
  return `WEBVTT\n\n${blocks.join('\n\n')}\n`;
}

function buildTrickplayUrl(cacheId, apiPublicUrl) {
  const base = String(apiPublicUrl || env.apiPublicUrl || 'http://localhost:4000').replace(
    /\/+$/,
    ''
  );
  return `${base}/v1/playback/trickplay/${cacheId}/storyboard.vtt`;
}

function buildTrickplayStatusUrl(cacheId, apiPublicUrl) {
  const base = String(apiPublicUrl || env.apiPublicUrl || 'http://localhost:4000').replace(
    /\/+$/,
    ''
  );
  return `${base}/v1/playback/trickplay/${cacheId}/status`;
}

function unwrapSignedHlsProxyUrl(rawUrl, fallbackHeaders = null) {
  const trimmed = typeof rawUrl === 'string' ? rawUrl.trim() : '';
  if (!trimmed) {
    return { streamUrl: '', headers: fallbackHeaders };
  }
  let parsed = null;
  try {
    parsed = trimmed.startsWith('/')
      ? new URL(trimmed, 'http://localhost')
      : new URL(trimmed);
  } catch {
    return { streamUrl: trimmed, headers: fallbackHeaders };
  }
  if (!parsed.pathname.endsWith('/v1/playback/hls-proxy') || !parsed.searchParams.has('token')) {
    return { streamUrl: trimmed, headers: fallbackHeaders };
  }
  const token = parsed.searchParams.get('token') || '';
  const claims = verifyHlsProxyToken(token);
  if (!claims?.url || typeof claims.url !== 'string') {
    throw new HttpError(401, 'Playback token missing target URL', 'Unauthorized');
  }
  const mergedHeaders = {
    ...(fallbackHeaders && typeof fallbackHeaders === 'object' ? fallbackHeaders : {}),
    ...(claims.headers && typeof claims.headers === 'object' ? claims.headers : {}),
  };
  return {
    streamUrl: claims.url.trim(),
    headers: Object.keys(mergedHeaders).length > 0 ? mergedHeaders : null,
  };
}

async function readDiskMeta(cacheId) {
  const dir = path.join(getCacheRoot(), cacheId);
  const vttPath = path.join(dir, 'storyboard.vtt');
  const metaPath = path.join(dir, 'meta.json');
  try {
    await fsp.access(vttPath, fsp.constants.R_OK);
  } catch {
    return null;
  }
  try {
    const raw = await fsp.readFile(metaPath, 'utf8');
    const parsed = JSON.parse(raw);
    return {
      sheetCount: Number(parsed?.sheetCount || 0),
      tileCount: Number(parsed?.tileCount || 0),
    };
  } catch {
    return { sheetCount: 1, tileCount: 0 };
  }
}

function pruneTrackedJobs(nowMs = Date.now()) {
  const errorKeys = [];
  for (const [key, job] of jobsByCacheId.entries()) {
    if (job.status === 'error') {
      if (job.updatedAtMs && nowMs - job.updatedAtMs > ERROR_JOB_TTL_MS) {
        jobsByCacheId.delete(key);
      } else {
        errorKeys.push(key);
      }
    }
  }
  if (errorKeys.length > MAX_ERROR_JOBS) {
    const overflow = errorKeys.length - MAX_ERROR_JOBS;
    for (let i = 0; i < overflow; i += 1) {
      jobsByCacheId.delete(errorKeys[i]);
    }
  }
  if (jobsByCacheId.size > MAX_TRACKED_JOBS) {
    for (const [key, job] of jobsByCacheId.entries()) {
      if (jobsByCacheId.size <= MAX_TRACKED_JOBS) break;
      if (job.status !== 'processing' && job.status !== 'queued') {
        jobsByCacheId.delete(key);
      }
    }
  }
}

export function getCachedTrickplayUrl({
  episodeId,
  streamUrl,
  apiPublicUrl = env.apiPublicUrl,
} = {}) {
  if (!episodeId || !streamUrl || typeof episodeId !== 'string' || typeof streamUrl !== 'string') {
    return null;
  }
  const cacheId = computeTrickplayCacheId(episodeId, streamUrl);
  const existing = jobsByCacheId.get(cacheId);
  if (existing?.status === 'ready') {
    return buildTrickplayUrl(cacheId, apiPublicUrl);
  }
  return null;
}

export async function getCachedTrickplayUrlAsync({
  episodeId,
  streamUrl,
  apiPublicUrl = env.apiPublicUrl,
} = {}) {
  if (!episodeId || !streamUrl || typeof episodeId !== 'string' || typeof streamUrl !== 'string') {
    return null;
  }
  const cacheId = computeTrickplayCacheId(episodeId, streamUrl);
  const existing = jobsByCacheId.get(cacheId);
  if (existing?.status === 'ready') {
    return buildTrickplayUrl(cacheId, apiPublicUrl);
  }
  if (existing && (existing.status === 'processing' || existing.status === 'queued')) {
    return null;
  }
  const vttPath = path.join(getCacheRoot(), cacheId, 'storyboard.vtt');
  try {
    await fsp.access(vttPath);
    const meta = await readDiskMeta(cacheId);
    jobsByCacheId.set(cacheId, {
      cacheId,
      episodeId,
      streamUrl,
      status: 'ready',
      sheetCount: meta?.sheetCount || 1,
      tileCount: meta?.tileCount || 0,
      apiPublicUrl,
      error: null,
      updatedAtMs: Date.now(),
    });
    pruneTrackedJobs();
    return buildTrickplayUrl(cacheId, apiPublicUrl);
  } catch {
    return null;
  }
}

async function computeDirectoryBytes(dirPath) {
  let total = 0;
  try {
    const entries = await fsp.readdir(dirPath, { withFileTypes: true });
    for (const entry of entries) {
      if (!entry.isFile()) continue;
      try {
        const st = await fsp.stat(path.join(dirPath, entry.name));
        total += st.size;
      } catch {}
    }
  } catch {}
  return total;
}

export async function pruneTrickplayDiskCache({
  maxEpisodes = MAX_TRICKPLAY_CACHE_EPISODES,
  maxBytes = MAX_TRICKPLAY_CACHE_BYTES,
} = {}) {
  if (pruneRunning) {
    return { evicted: 0 };
  }
  pruneRunning = true;
  try {
    const root = getCacheRoot();
    let entries;
    try {
      entries = await fsp.readdir(root, { withFileTypes: true });
    } catch {
      return { evicted: 0 };
    }

    const dirs = [];
    for (const entry of entries) {
      if (!entry.isDirectory() || !CACHE_ID_RE.test(entry.name)) {
        continue;
      }
      const fullDir = path.join(root, entry.name);
      try {
        const st = await fsp.stat(fullDir);
        const bytes = await computeDirectoryBytes(fullDir);
        dirs.push({ name: entry.name, fullDir, mtimeMs: st.mtimeMs, bytes });
      } catch {}
    }

    dirs.sort((a, b) => a.mtimeMs - b.mtimeMs);
    let totalBytes = dirs.reduce((sum, item) => sum + item.bytes, 0);
    let remaining = dirs.length;
    let evicted = 0;

    for (const item of dirs) {
      if (remaining <= maxEpisodes && totalBytes <= maxBytes) {
        break;
      }
      const activeJob = jobsByCacheId.get(item.name);
      if (activeJob && (activeJob.status === 'processing' || activeJob.status === 'queued')) {
        continue;
      }
      await fsp.rm(item.fullDir, { recursive: true, force: true }).catch(() => {});
      jobsByCacheId.delete(item.name);
      totalBytes = Math.max(0, totalBytes - item.bytes);
      remaining -= 1;
      evicted += 1;
    }

    return { evicted };
  } finally {
    pruneRunning = false;
  }
}

function formatJobResponse(job, apiPublicUrl) {
  const resolvedPublicUrl = apiPublicUrl || job.apiPublicUrl;
  return {
    cacheId: job.cacheId,
    status: job.status,
    trickplayUrl:
      job.status === 'error' ? null : buildTrickplayUrl(job.cacheId, resolvedPublicUrl),
    statusUrl: buildTrickplayStatusUrl(job.cacheId, resolvedPublicUrl),
    sheetCount: job.sheetCount || 0,
    tileCount: job.tileCount || 0,
    ...(job.error ? { error: job.error } : {}),
  };
}

function spawnTrickplayWorker(job) {
  const args = [
    TRICKPLAY_SCRIPT_PATH,
    '--stream-url',
    job.streamUrl,
    '--output-dir',
    job.outputDir,
    '--interval',
    String(job.intervalSeconds),
    '--tile-width',
    '160',
    '--tile-height',
    '90',
    '--cols',
    '10',
    '--rows',
    '10',
    '--max-tiles',
    '180',
  ];
  if (job.headers && Object.keys(job.headers).length > 0) {
    args.push('--headers-json', JSON.stringify(job.headers));
  }

  const pythonBin = env.asrPythonBin || 'python';
  if (customSpawner) {
    return customSpawner(pythonBin, args, job);
  }
  return spawn(pythonBin, args, {
    stdio: ['ignore', 'pipe', 'pipe'],
    windowsHide: true,
  });
}

function runTrickplayJob(job) {
  activeWorkers += 1;
  job.status = 'processing';
  job.error = null;

  let settled = false;
  let stdoutBuf = '';
  let stderrBuf = '';
  let timeoutId = null;

  const finish = async (ok, parsed = null, errMsg = null) => {
    if (settled) return;
    settled = true;
    if (timeoutId) {
      clearTimeout(timeoutId);
      timeoutId = null;
    }
    if (job.process) {
      activeTrickplayProcs.delete(job.process);
      job.process = null;
    }
    if (ok) {
      job.status = 'ready';
      job.sheetCount = Number(parsed?.sheetCount || 0);
      job.tileCount = Number(parsed?.tileCount || 0);
      job.error = null;
      job.updatedAtMs = Date.now();
      pruneTrackedJobs();
      void pruneTrickplayDiskCache().catch(() => {});
    } else {
      job.status = 'error';
      job.error = errMsg || 'Trickplay generation failed';
      job.updatedAtMs = Date.now();
      pruneTrackedJobs();
    }
    activeWorkers = Math.max(0, activeWorkers - 1);
    drainTrickplayQueue();
  };

  let proc;
  try {
    proc = spawnTrickplayWorker(job);
    job.process = proc;
    activeTrickplayProcs.add(proc);
  } catch (err) {
    void finish(false, null, err?.message || 'Failed to spawn trickplay worker');
    return;
  }

  timeoutId = setTimeout(() => {
    try {
      proc.kill?.();
    } catch {}
    void finish(false, null, 'Trickplay generation timed out');
  }, WORKER_TIMEOUT_MS);
  timeoutId.unref?.();

  if (proc.stdout) {
    proc.stdout.setEncoding?.('utf8');
    proc.stdout.on('data', (chunk) => {
      if (stdoutBuf.length < 16384) {
        stdoutBuf += String(chunk || '');
      }
    });
  }
  if (proc.stderr) {
    proc.stderr.resume?.();
    proc.stderr.on('data', (chunk) => {
      if (stderrBuf.length < 2048) {
        stderrBuf += String(chunk || '');
      }
    });
  }

  proc.on('error', (err) => {
    activeTrickplayProcs.delete(proc);
    void finish(false, null, err?.message || 'Trickplay worker error');
  });

  proc.on('close', (code) => {
    activeTrickplayProcs.delete(proc);
    let parsed = null;
    const lines = stdoutBuf
      .split(/\r?\n/)
      .map((line) => line.trim())
      .filter(Boolean);
    for (let i = lines.length - 1; i >= 0; i -= 1) {
      if (lines[i].startsWith('{')) {
        try {
          parsed = JSON.parse(lines[i]);
          break;
        } catch {}
      }
    }
    if (code === 0 && parsed?.ok) {
      void finish(true, parsed);
      return;
    }
    const errMsg = parsed?.error || stderrBuf.trim() || `Trickplay worker exited (${code ?? 'unknown'})`;
    void finish(false, null, errMsg);
  });
}

function drainTrickplayQueue() {
  while (activeWorkers < MAX_CONCURRENT_TRICKPLAY_JOBS && jobQueue.length > 0) {
    const nextJob = jobQueue.shift();
    if (!nextJob || nextJob.status !== 'queued') {
      continue;
    }
    runTrickplayJob(nextJob);
  }
}

export async function startTrickplayJob({
  episodeId,
  streamUrl,
  headers = null,
  intervalSeconds = 10,
  apiPublicUrl = env.apiPublicUrl,
} = {}) {
  const cleanEp = typeof episodeId === 'string' ? episodeId.trim() : '';
  const cleanUrl = typeof streamUrl === 'string' ? streamUrl.trim() : '';
  if (!cleanEp) {
    throw new HttpError(400, 'episodeId is required');
  }
  if (!cleanUrl) {
    throw new HttpError(400, 'streamUrl is required');
  }

  const unwrapped = unwrapSignedHlsProxyUrl(cleanUrl, headers);
  const effectiveStreamUrl = unwrapped.streamUrl;
  const effectiveHeaders = unwrapped.headers;
  await assertSafeExternalUrl(effectiveStreamUrl);

  const parsedInterval = Number(intervalSeconds);
  const safeInterval = Number.isFinite(parsedInterval)
    ? Math.max(2, Math.min(60, Math.round(parsedInterval)))
    : 10;
  const cacheId = computeTrickplayCacheId(cleanEp, effectiveStreamUrl);
  const resolvedApiPublicUrl = apiPublicUrl || env.apiPublicUrl;

  const diskHit = await readDiskMeta(cacheId);
  if (diskHit) {
    const cachedJob = {
      cacheId,
      episodeId: cleanEp,
      streamUrl: effectiveStreamUrl,
      status: 'ready',
      sheetCount: diskHit.sheetCount,
      tileCount: diskHit.tileCount,
      apiPublicUrl: resolvedApiPublicUrl,
      error: null,
    };
    cachedJob.updatedAtMs = Date.now();
    jobsByCacheId.set(cacheId, cachedJob);
    pruneTrackedJobs();
    return formatJobResponse(cachedJob, resolvedApiPublicUrl);
  }

  const existing = jobsByCacheId.get(cacheId);
  if (existing) {
    if (existing.status === 'ready') {
      jobsByCacheId.delete(cacheId);
    } else if (existing.status === 'processing' || existing.status === 'queued') {
      return formatJobResponse(existing, resolvedApiPublicUrl);
    }
  }

  if (activeWorkers >= MAX_CONCURRENT_TRICKPLAY_JOBS && jobQueue.length >= MAX_QUEUED_TRICKPLAY_JOBS) {
    throw new HttpError(
      429,
      'Trickplay generation queue is full, please retry shortly',
      'Too Many Requests'
    );
  }

  const outputDir = path.join(getCacheRoot(), cacheId);
  const job = {
    cacheId,
    episodeId: cleanEp,
    streamUrl: effectiveStreamUrl,
    headers: sanitizeUpstreamHeaders(effectiveHeaders),
    intervalSeconds: safeInterval,
    outputDir,
    apiPublicUrl: resolvedApiPublicUrl,
    status: 'queued',
    sheetCount: 0,
    tileCount: 0,
    error: null,
    process: null,
    updatedAtMs: Date.now(),
  };
  jobsByCacheId.set(cacheId, job);
  pruneTrackedJobs();
  jobQueue.push(job);
  drainTrickplayQueue();

  return formatJobResponse(job, resolvedApiPublicUrl);
}

export async function getTrickplayStatus(cacheId, { apiPublicUrl = env.apiPublicUrl } = {}) {
  const safeId = validateTrickplayCacheId(cacheId);
  const existing = jobsByCacheId.get(safeId);
  if (existing) {
    if (existing.status === 'ready') {
      const diskHit = await readDiskMeta(safeId);
      if (!diskHit) {
        jobsByCacheId.delete(safeId);
        throw new HttpError(404, 'Trickplay storyboard not found');
      }
    }
    return formatJobResponse(existing, apiPublicUrl);
  }
  const diskHit = await readDiskMeta(safeId);
  if (diskHit) {
    return {
      cacheId: safeId,
      status: 'ready',
      trickplayUrl: buildTrickplayUrl(safeId, apiPublicUrl),
      statusUrl: buildTrickplayStatusUrl(safeId, apiPublicUrl),
      sheetCount: diskHit.sheetCount,
      tileCount: diskHit.tileCount,
    };
  }
  throw new HttpError(404, 'Trickplay storyboard not found');
}

export async function resolveTrickplayAsset(cacheId, filename) {
  const safeId = validateTrickplayCacheId(cacheId);
  const cleanName = typeof filename === 'string' ? filename.trim() : '';
  const isVtt = cleanName === 'storyboard.vtt';
  const sheetMatch = !isVtt ? cleanName.match(SHEET_FILENAME_RE) : null;
  if (!isVtt && !sheetMatch) {
    throw new HttpError(400, 'Invalid trickplay asset filename');
  }

  const rootResolved = path.resolve(getCacheRoot());
  const episodeDir = path.resolve(rootResolved, safeId);
  const filePath = path.resolve(episodeDir, cleanName);
  if (!filePath.startsWith(`${rootResolved}${path.sep}`) || !filePath.startsWith(`${episodeDir}${path.sep}`)) {
    throw new HttpError(400, 'Invalid trickplay asset path');
  }

  try {
    const buffer = await fsp.readFile(filePath);
    const now = new Date();
    void fsp.utimes(episodeDir, now, now).catch(() => {});
    return {
      buffer,
      contentType: isVtt ? 'text/vtt; charset=utf-8' : 'image/webp',
    };
  } catch (err) {
    if (err?.code === 'ENOENT') {
      throw new HttpError(404, 'Trickplay asset not found');
    }
    throw err;
  }
}

export function _setTrickplayWorkerSpawnerForTests(spawner) {
  customSpawner = typeof spawner === 'function' ? spawner : null;
}

export function shutdownTrickplayWorkers() {
  jobQueue.length = 0;
  for (const proc of Array.from(activeTrickplayProcs)) {
    activeTrickplayProcs.delete(proc);
    try {
      proc.kill?.('SIGTERM');
    } catch {
      try {
        proc.kill?.();
      } catch {}
    }
  }
  for (const job of jobsByCacheId.values()) {
    if (job.process) {
      const proc = job.process;
      job.process = null;
      activeTrickplayProcs.delete(proc);
      try {
        proc.kill?.('SIGTERM');
      } catch {
        try {
          proc.kill?.();
        } catch {}
      }
    }
    if (job.status === 'queued' || job.status === 'processing') {
      job.status = 'error';
      job.error = 'Trickplay worker shutdown';
    }
  }
  activeWorkers = 0;
}

export function clearTrickplayJobsForTests() {
  shutdownTrickplayWorkers();
  jobsByCacheId.clear();
}
