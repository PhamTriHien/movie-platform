import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import fsp from 'node:fs/promises';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';
import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { VI_DIACRITIC_RE } from '../../integrations/metadata/title-translation.service.js';
import { sanitizeUpstreamHeaders } from '../../integrations/video-provider/external-hls.provider.js';
import {
  getCachedTitleMeta,
  resolveAnyLiveEpisodeByIdAsync,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { deterministicUuid } from '../../integrations/video-provider/provider-utils.js';
import {
  buildProgressiveWindowOrder,
  compactSubtitleContext,
  loadSubtitleCuesFromInput,
  MAX_TRANSLATE_CUES,
  serializeWebVttCues,
  storeCustomVtt,
  translateTextsToVietnamese,
  translateTextsWithMeta,
} from './subtitle.service.js';
import {
  applyUserGlossaryToStoryBible,
  loadUserStoryBibleGlossary,
} from './story-bible-store.service.js';
import {
  createEpisodeStoryBible,
  mergeStoryBibleGlossary,
} from './subtitle-context-translator.js';
import { resolveShortEpisodeById } from '../shorts/shorts.service.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ASR_SCRIPT_PATH = path.resolve(__dirname, '../../../scripts/asr_transcribe.py');

const ASR_CACHE_VERSION = 2;
const ASR_CACHE_MAX_FILES = 500;
const ASR_PARTIAL_CACHE_FLUSH_CUES = 25;
const MAX_CONCURRENT_WORKERS = 2;
const WORKER_RECLAIM_IDLE_MS = 20_000;
const MAX_STORED_JOBS = 120;
const IDLE_POLL_TIMEOUT_MS = 120 * 1000;
const FIRST_WINDOW_SECONDS = 8;
const SUBSEQUENT_WINDOW_SECONDS = 30;
const PROGRESSIVE_SYNC_THRESHOLD = 80;
const PROGRESSIVE_CHUNK_SIZE = 90;
const MAX_PENDING_RETRY_PER_BATCH = 24;
const FOREIGN_SCRIPT_RE = /[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af]/;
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

const DEFAULT_ASR_ERROR_VI =
  'Không thể khởi chạy bộ nhận diện lời thoại tự động lúc này. Vui lòng thử lại sau.';
const ASR_STAGE_LABELS = Object.freeze({
  loading_model: 'Đang chuẩn bị bộ nhận diện lời thoại...',
  model_ready: 'Đã sẵn sàng phân tích âm thanh...',
  fetching_audio: 'Đang tải âm thanh của tập phim...',
  transcribing: 'Đang nhận diện lời thoại...',
  translating: 'Đang dịch phụ đề sang tiếng Việt...',
  completed: 'Đã hoàn tất phụ đề tiếng Việt',
});

const MEMORY_ASR_ERROR_RE =
  /memoryerror|out\s*of\s*memory|outofmemory|\boom\b|cannot\s+allocate\s+memory|bad_alloc/i;
const PERMISSION_ASR_ERROR_RE =
  /permissionerror|\beacces\b|\beperm\b|access\s+is\s+denied|winerror\s*5\b/i;
const SSL_ASR_ERROR_RE =
  /sslcertverificationerror|certificate_verify_failed|unable_to_verify|\bssl\b|\btls\b|\bcert_/i;
const NO_AUDIO_ASR_ERROR_RE = /no\s+audio\s+stream|no\s+playable\s+segments/i;
const TECHNICAL_ASR_ERROR_RE =
  /cublas|cudnn|cudart|\.dll\b|\.so(?:\.\d+)?\b|\.dylib\b|traceback|runtimeerror|valueerror|typeerror|keyerror|attributeerror|oserror|importerror|modulenotfounderror|cuda\b|onnx|ctranslate|whisper|python|ffmpeg|libav|averror|exit\s+\d+|\benoent\b|spawn\b|winerror|errno|file\s+"[^"]+",\s+line\s+\d+|[A-Z][a-z]+Error\b/i;
const STREAM_ASR_ERROR_RE =
  /timeout|timed\s*out|econnreset|enotfound|etimedout|\b403\b|\b404\b|\b429\b|\b5\d\d\b|http\s+\d+|invalid\s+data|connection|network|stream|playlist|m3u8|unreachable|broken\s+pipe/i;
const UNSAFE_UI_TOKEN_RE =
  /[\\/{}[\]<>_=|]|\.[a-z0-9]{2,4}\b|[A-Z][a-z]+Error\b|\b(?:cuda|cudnn|cublas|dll|ssl|tls|http|https|python|whisper|onnx|ctranslate|ffmpeg|libav|hls|m3u8|mp4|mkv|api|json|stdin|stdout|stderr|worker|oom|pid|errno|winerror|traceback|exception|runtime|memory|permission|socket)\b/i;
const SAFE_VI_USER_MESSAGE_RE =
  /^(?:Không|Luồng|Phiên|Hệ thống|Tiến trình|Nguồn phát|Đã dừng|Tập phim|Phụ đề|Âm thanh|Vui lòng)\b/u;

export function sanitizeAsrErrorMessage(raw) {
  const rawStr = String(raw || '').trim();
  if (!rawStr) {
    return DEFAULT_ASR_ERROR_VI;
  }
  if (process.env.NODE_ENV !== 'test') {
    console.error('[asr-worker]', rawStr);
  }
  if (MEMORY_ASR_ERROR_RE.test(rawStr)) {
    return 'Hệ thống tạm thời thiếu bộ nhớ để nhận diện lời thoại. Vui lòng thử lại sau.';
  }
  if (PERMISSION_ASR_ERROR_RE.test(rawStr)) {
    return 'Hệ thống không đủ quyền truy cập tài nguyên xử lý âm thanh. Vui lòng thử lại sau.';
  }
  if (SSL_ASR_ERROR_RE.test(rawStr)) {
    return 'Không thể kết nối an toàn tới nguồn phát để trích xuất âm thanh.';
  }
  if (NO_AUDIO_ASR_ERROR_RE.test(rawStr)) {
    return 'Không tìm thấy luồng âm thanh hợp lệ trong video này.';
  }
  if (TECHNICAL_ASR_ERROR_RE.test(rawStr)) {
    return DEFAULT_ASR_ERROR_VI;
  }
  if (STREAM_ASR_ERROR_RE.test(rawStr)) {
    return 'Luồng video tạm thời không phản hồi khi trích xuất âm thanh.';
  }
  if (
    VI_DIACRITIC_RE.test(rawStr) &&
    SAFE_VI_USER_MESSAGE_RE.test(rawStr) &&
    !UNSAFE_UI_TOKEN_RE.test(rawStr)
  ) {
    return rawStr.slice(0, 240);
  }
  return DEFAULT_ASR_ERROR_VI;
}

function resolveJobStage(job) {
  if (job?.status === 'completed') {
    return 'completed';
  }
  const raw = typeof job?.stage === 'string' ? job.stage.trim() : '';
  if (raw && Object.prototype.hasOwnProperty.call(ASR_STAGE_LABELS, raw)) {
    return raw;
  }
  if (job?.isExternalTranslation) {
    return 'translating';
  }
  return 'loading_model';
}

function normalizeStreamUrlForCache(rawUrl) {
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

function getAsrCacheFilePath(episodeId, streamUrl) {
  const key = `${String(episodeId || '').trim()}::${normalizeStreamUrlForCache(streamUrl)}`;
  const hash = crypto.createHash('sha1').update(key).digest('hex');
  return path.join(env.dataDir, 'asr-cache', `${hash}.json`);
}

function shouldUseAsrDiskCache() {
  return process.env.NODE_ENV !== 'test' && customWorkerFactory === null;
}

async function readAsrDiskCache(episodeId, streamUrl) {
  if (!shouldUseAsrDiskCache()) {
    return null;
  }
  try {
    const filePath = getAsrCacheFilePath(episodeId, streamUrl);
    const raw = await fsp.readFile(filePath, 'utf8');
    const parsed = JSON.parse(raw);
    if (
      !parsed ||
      parsed.version !== ASR_CACHE_VERSION ||
      !Array.isArray(parsed.cues) ||
      parsed.cues.length === 0
    ) {
      return null;
    }
    return parsed;
  } catch {
    return null;
  }
}

function needsVietnameseTranslation(text) {
  const clean = String(text || '').trim();
  if (!clean) return false;
  return FOREIGN_SCRIPT_RE.test(clean) && !VI_DIACRITIC_RE.test(clean);
}

function copyOptionalSpeakerMeta(target, source) {
  if (typeof source?.speaker === 'string' && source.speaker.trim()) {
    target.speaker = source.speaker.trim();
  }
  if (typeof source?.gender === 'string' && source.gender.trim()) {
    target.gender = source.gender.trim();
  }
  if (typeof source?.pitchBand === 'string' && source.pitchBand.trim()) {
    target.pitchBand = source.pitchBand.trim();
  }
  return target;
}

function stripInternalCueFields(cues) {
  return cues.map((cue) => {
    const clean = {
      index: cue.index,
      startSeconds: cue.startSeconds,
      endSeconds: cue.endSeconds,
      text: cue.text,
    };
    return copyOptionalSpeakerMeta(clean, cue);
  });
}

function collectPendingCueIndices(cues, limit = MAX_PENDING_RETRY_PER_BATCH) {
  const indices = [];
  for (let i = 0; i < cues.length && indices.length < limit; i += 1) {
    const cue = cues[i];
    if (cue && (cue.pendingTranslation === true || needsVietnameseTranslation(cue.text))) {
      indices.push(i);
    }
  }
  return indices;
}

function updateJobTranslationEngine(job, batchEngine) {
  if (!batchEngine || batchEngine === 'unknown' || batchEngine === 'none') return;
  if (!job.translationEngine || job.translationEngine === 'unknown') {
    job.translationEngine = batchEngine;
  } else if (job.translationEngine !== batchEngine) {
    job.translationEngine = 'mixed';
  }
}

async function translateWithRetry(texts, translationContext) {
  for (let attempt = 0; attempt < 2; attempt += 1) {
    try {
      const result = await translateTextsWithMeta(texts, translationContext);
      return {
        texts: result.lines,
        succeeded: true,
        engine: result.engine || 'unknown',
      };
    } catch {
      if (attempt === 0) {
        await new Promise((resolve) => setTimeout(resolve, 400));
      }
    }
  }
  return { texts, succeeded: false, engine: 'unknown' };
}

async function pruneAsrDiskCache(cacheDir) {
  try {
    const entries = await fsp.readdir(cacheDir, { withFileTypes: true });
    const jsonFiles = [];
    for (const entry of entries) {
      if (!entry.isFile() || !entry.name.endsWith('.json')) {
        continue;
      }
      const fullPath = path.join(cacheDir, entry.name);
      try {
        const stat = await fsp.stat(fullPath);
        jsonFiles.push({ fullPath, mtimeMs: stat.mtimeMs });
      } catch {}
    }
    if (jsonFiles.length <= ASR_CACHE_MAX_FILES) {
      return;
    }
    jsonFiles.sort((a, b) => a.mtimeMs - b.mtimeMs);
    const excess = jsonFiles.length - ASR_CACHE_MAX_FILES;
    for (let i = 0; i < excess; i += 1) {
      await fsp.unlink(jsonFiles[i].fullPath).catch(() => {});
    }
  } catch {}
}

function collectPersistableCues(cues) {
  if (!Array.isArray(cues) || cues.length === 0) {
    return [];
  }
  const valid = [];
  for (const cue of cues) {
    if (!cue || cue.pendingTranslation === true) {
      continue;
    }
    const text = typeof cue.text === 'string' ? cue.text.trim() : '';
    if (!text) {
      continue;
    }
    valid.push(
      copyOptionalSpeakerMeta(
        {
          index: valid.length,
          startSeconds: Number(cue.startSeconds || 0),
          endSeconds: Number(cue.endSeconds || 0),
          text,
        },
        cue
      )
    );
  }
  return valid;
}

async function writeAsrDiskCache(job) {
  if (
    !shouldUseAsrDiskCache() ||
    !job ||
    job.isExternalTranslation ||
    !job.episodeId ||
    !job.streamUrl ||
    !Array.isArray(job.cues) ||
    job.cues.length === 0
  ) {
    return;
  }
  const persistableCues = collectPersistableCues(job.cues);
  if (persistableCues.length === 0) {
    return;
  }
  try {
    const filePath = getAsrCacheFilePath(job.episodeId, job.streamUrl);
    const cacheDir = path.dirname(filePath);
    await fsp.mkdir(cacheDir, { recursive: true });
    const tempPath = `${filePath}.${process.pid}.${Date.now()}.${crypto.randomUUID()}.tmp`;
    const payload = {
      version: ASR_CACHE_VERSION,
      model: job.asrModel || env.asrWhisperModel || 'auto',
      translationEngine: job.translationEngine || 'unknown',
      glossary: job.storyBible?.glossary || {},
      language: job.language || 'und',
      durationSeconds: job.durationSeconds || 0,
      processedSeconds: job.processedSeconds || 0,
      coveredRanges: job.coveredRanges || [],
      cues: persistableCues,
      updatedAt: Date.now(),
    };
    await fsp.writeFile(tempPath, JSON.stringify(payload), 'utf8');
    await fsp.rename(tempPath, filePath);
    job.lastDiskPersistedCueCount = persistableCues.length;
    void pruneAsrDiskCache(cacheDir);
  } catch {
    // Non-fatal cache write failure
  }
}

const jobsById = new Map();
const jobsByKey = new Map();
let customWorkerFactory = null;
let customPersistentWorkerSpawner = null;
let persistentWorkerProc = null;
let persistentWorkerActiveJob = null;
let persistentWorkerStderrLines = [];
let exitHookRegistered = false;

function registerExitCleanup() {
  if (exitHookRegistered) return;
  exitHookRegistered = true;
  process.once('exit', () => {
    shutdownAsrWorker();
    for (const job of jobsById.values()) {
      terminateJobProcess(job);
    }
  });
}

function sendPersistentCommand(proc, payload) {
  if (!proc || proc.killed || !proc.stdin?.writable) {
    return false;
  }
  try {
    proc.stdin.write(`${JSON.stringify(payload)}\n`);
    return true;
  } catch {
    return false;
  }
}

export function shutdownAsrWorker() {
  const activeJob = persistentWorkerActiveJob;
  persistentWorkerActiveJob = null;
  if (activeJob) {
    activeJob.usingPersistentWorker = false;
    if (activeJob.idleTimer) {
      clearTimeout(activeJob.idleTimer);
      activeJob.idleTimer = null;
    }
  }
  const proc = persistentWorkerProc;
  persistentWorkerProc = null;
  persistentWorkerStderrLines = [];
  if (proc && !proc.killed) {
    try {
      proc.kill();
    } catch {}
  }
}

function terminateJobProcess(job, { sendCancel = true } = {}) {
  if (job?.idleTimer) {
    clearTimeout(job.idleTimer);
    job.idleTimer = null;
  }
  if (job?.usingPersistentWorker) {
    job.usingPersistentWorker = false;
    if (persistentWorkerActiveJob === job) {
      persistentWorkerActiveJob = null;
      if (sendCancel && persistentWorkerProc) {
        sendPersistentCommand(persistentWorkerProc, { type: 'cancel', jobId: job.jobId });
      }
    }
  }
  const proc = job?.process;
  if (proc && !proc.killed) {
    try {
      proc.kill();
    } catch {}
  }
  if (job) {
    job.process = null;
  }
}

function mergeRanges(ranges, startSec, endSec) {
  const s = Number(startSec);
  const e = Number(endSec);
  if (!Number.isFinite(s) || !Number.isFinite(e) || e <= s) return ranges;
  const next = [...ranges, [Math.max(0, s), e]].sort((a, b) => a[0] - b[0]);
  const merged = [];
  for (const [cs, ce] of next) {
    const prev = merged[merged.length - 1];
    if (prev && cs <= prev[1] + 1.0) {
      prev[1] = Math.max(prev[1], ce);
    } else {
      merged.push([cs, ce]);
    }
  }
  return merged;
}

function isTimeCovered(ranges, sec) {
  if (!Array.isArray(ranges) || ranges.length === 0) return false;
  const t = Number(sec) || 0;
  return ranges.some(([s, e]) => t >= s - 0.5 && t <= e + 0.5);
}

function totalCoveredSeconds(ranges) {
  if (!Array.isArray(ranges) || ranges.length === 0) return 0;
  return ranges.reduce((sum, [s, e]) => sum + Math.max(0, e - s), 0);
}

function isJobFullyCovered(job) {
  const dur = Number(job?.durationSeconds || 0);
  if (dur <= 0) return false;
  const parsedMax = Number(env.asrMaxDurationSeconds);
  const maxDur = Number.isFinite(parsedMax) && parsedMax > 0 ? parsedMax : 21600;
  const effectiveDur = maxDur > 0 ? Math.min(dur, maxDur) : dur;
  return totalCoveredSeconds(job.coveredRanges) >= Math.max(0, effectiveDur - 10);
}

function markJobInterruptedStatus(job, idleErrorMessage) {
  if (isJobFullyCovered(job) && job.cues.length > 0) {
    job.status = 'completed';
    job.stage = 'completed';
    job.error = null;
    void writeAsrDiskCache(job);
  } else if (job.cues.length > 0 || job.coveredRanges.length > 0) {
    job.status = 'paused';
    job.error = null;
    if (job.cues.length > 0) {
      void writeAsrDiskCache(job);
    }
  } else {
    job.status = 'error';
    job.error = idleErrorMessage;
  }
}

function resetJobIdleTimer(job) {
  if (job.idleTimer) {
    clearTimeout(job.idleTimer);
    job.idleTimer = null;
  }
  if (
    (!job.process && !job.usingPersistentWorker && !job.isExternalTranslation) ||
    job.status === 'completed' ||
    job.status === 'error' ||
    job.status === 'paused'
  ) {
    return;
  }
  job.idleTimer = setTimeout(() => {
    if (job.status === 'processing' || job.status === 'ready') {
      job.cancelledByIdle = true;
      markJobInterruptedStatus(job, 'Phiên tạo phụ đề tạm dừng do không còn hoạt động.');
      terminateJobProcess(job);
    }
  }, IDLE_POLL_TIMEOUT_MS);
  job.idleTimer.unref?.();
}

function evictOldestJobsIfNeeded() {
  while (jobsById.size >= MAX_STORED_JOBS) {
    const oldestKey = jobsById.keys().next().value;
    if (!oldestKey) break;
    const old = jobsById.get(oldestKey);
    if (old) {
      terminateJobProcess(old);
      jobsByKey.delete(old.jobKey);
    }
    jobsById.delete(oldestKey);
  }
}

function activeRunningJobs() {
  const running = [];
  for (const job of jobsById.values()) {
    if (
      (job.process || job.usingPersistentWorker) &&
      (job.status === 'processing' || job.status === 'ready')
    ) {
      running.push(job);
    }
  }
  return running;
}

function ensureWorkerSlot() {
  const running = activeRunningJobs();
  if (running.length < MAX_CONCURRENT_WORKERS) {
    return;
  }
  running.sort((a, b) => a.lastPolledAtMs - b.lastPolledAtMs);
  const victim = running[0];
  if (victim && Date.now() - (victim.lastPolledAtMs || 0) >= WORKER_RECLAIM_IDLE_MS) {
    victim.cancelledByCapacity = true;
    markJobInterruptedStatus(victim, 'Tiến trình tạo phụ đề nhường tài nguyên cho yêu cầu mới hơn.');
    terminateJobProcess(victim);
    return;
  }
  throw new HttpError(
    429,
    'Hệ thống đang bận xử lý phụ đề AI khác, vui lòng thử lại sau ít phút.',
    'Too Many Requests'
  );
}

function normalizeAsrPlayableSources(resolvedEpisode, episodeId, streamPatch = null) {
  const hasPlayableSources =
    Array.isArray(resolvedEpisode.sources) &&
    resolvedEpisode.sources.some(
      (src) => typeof src?.manifestUrl === 'string' && src.manifestUrl.trim()
    );
  const patchProvidedPlaySources = Boolean(
    streamPatch &&
      typeof streamPatch === 'object' &&
      !Array.isArray(streamPatch.sources) &&
      (Array.isArray(streamPatch.playSources) ||
        streamPatch.hlsUrl ||
        streamPatch.mp4Url ||
        streamPatch.embedUrl)
  );

  if (hasPlayableSources && !patchProvidedPlaySources) {
    return resolvedEpisode.sources.filter(
      (src) => typeof src?.manifestUrl === 'string' && src.manifestUrl.trim()
    );
  }

  if (Array.isArray(resolvedEpisode.playSources) && resolvedEpisode.playSources.length > 0) {
    const converted = [];
    for (let idx = 0; idx < resolvedEpisode.playSources.length; idx += 1) {
      const ps = resolvedEpisode.playSources[idx];
      if (!ps || typeof ps !== 'object') continue;
      let streamType = ps.streamType || null;
      let manifestUrl = typeof ps.manifestUrl === 'string' ? ps.manifestUrl.trim() : '';
      if (!manifestUrl) {
        if (typeof ps.hlsUrl === 'string' && ps.hlsUrl.trim()) {
          streamType = 'hls';
          manifestUrl = ps.hlsUrl.trim();
        } else if (typeof ps.mp4Url === 'string' && ps.mp4Url.trim()) {
          streamType = 'mp4';
          manifestUrl = ps.mp4Url.trim();
        } else if (typeof ps.embedUrl === 'string' && ps.embedUrl.trim()) {
          streamType = 'embed';
          manifestUrl = ps.embedUrl.trim();
        }
      }
      if (!manifestUrl) continue;
      converted.push({
        id: ps.id || `${episodeId}:src:${idx}`,
        streamType: streamType || 'hls',
        manifestUrl,
        headers: ps.headers || null,
      });
    }
    if (converted.length > 0) {
      return converted;
    }
  }

  const directSources = [];
  if (typeof resolvedEpisode.hlsUrl === 'string' && resolvedEpisode.hlsUrl.trim()) {
    directSources.push({
      id: `${episodeId}:hls`,
      streamType: 'hls',
      manifestUrl: resolvedEpisode.hlsUrl.trim(),
    });
  }
  if (typeof resolvedEpisode.mp4Url === 'string' && resolvedEpisode.mp4Url.trim()) {
    directSources.push({
      id: `${episodeId}:mp4`,
      streamType: 'mp4',
      manifestUrl: resolvedEpisode.mp4Url.trim(),
    });
  }
  if (typeof resolvedEpisode.embedUrl === 'string' && resolvedEpisode.embedUrl.trim()) {
    directSources.push({
      id: `${episodeId}:embed`,
      streamType: 'embed',
      manifestUrl: resolvedEpisode.embedUrl.trim(),
    });
  }
  if (directSources.length > 0) {
    return directSources;
  }

  return [
    {
      id: episodeId,
      streamType: resolvedEpisode.streamType || 'hls',
      manifestUrl: resolvedEpisode.manifestUrl,
    },
  ];
}

function buildFilmContext(baseContext = {}, cachedMeta = null, episode = null, fallbackSlug = '') {
  const ctx = baseContext && typeof baseContext === 'object' ? baseContext : {};
  const genres = Array.isArray(ctx.genres)
    ? ctx.genres
    : Array.isArray(cachedMeta?.genres)
      ? cachedMeta.genres
      : [];
  return {
    title: ctx.title || episode?.titleName || cachedMeta?.title || '',
    originalTitle: ctx.originalTitle || cachedMeta?.originalTitle || '',
    synopsis: ctx.synopsis || episode?.synopsis || cachedMeta?.synopsis || '',
    countryName: ctx.countryName || cachedMeta?.countryName || '',
    sourceLanguage: ctx.sourceLanguage || cachedMeta?.sourceLanguage || '',
    genres,
    titleSlug: episode?.titleSlug || fallbackSlug || '',
  };
}

async function resolveEpisodeStream({ episodeId, sourceId, titleSlug = null, context = null }) {
  const shortEpisode = resolveShortEpisodeById(episodeId);
  if (shortEpisode?.manifestUrl) {
    const effectiveSlug =
      shortEpisode.titleSlug || (typeof titleSlug === 'string' ? titleSlug.trim() : '');
    const cachedMeta = effectiveSlug ? getCachedTitleMeta(effectiveSlug) : null;
    return {
      streamUrl: String(shortEpisode.manifestUrl).trim(),
      streamType: shortEpisode.streamType === 'mp4' ? 'mp4' : 'hls',
      headers: sanitizeUpstreamHeaders(shortEpisode.headers),
      durationSeconds: Number(shortEpisode.durationSeconds || 0),
      filmContext: buildFilmContext(context, cachedMeta, shortEpisode, effectiveSlug),
    };
  }

  const liveEpisode = await resolveAnyLiveEpisodeByIdAsync(episodeId, { titleSlug });

  if (liveEpisode) {
    let resolvedEpisode = liveEpisode;
    let streamPatch = null;
    if (typeof liveEpisode.resolveLiveStream === 'function') {
      streamPatch = await liveEpisode.resolveLiveStream();
      resolvedEpisode = {
        ...liveEpisode,
        ...(streamPatch && typeof streamPatch === 'object' ? streamPatch : {}),
      };
    }

    const rawSources = normalizeAsrPlayableSources(resolvedEpisode, episodeId, streamPatch);
    const cleanSourceId =
      typeof sourceId === 'string' && sourceId.trim() ? sourceId.trim() : null;
    let picked = cleanSourceId
      ? rawSources.find((src) => src.id === cleanSourceId)
      : null;
    if (!picked || String(picked.streamType || '').toLowerCase() === 'embed') {
      picked =
        rawSources.find((src) => {
          const t = String(src.streamType || '').toLowerCase();
          return (
            (t === 'hls' || t === 'mp4') &&
            typeof src.manifestUrl === 'string' &&
            src.manifestUrl.trim()
          );
        }) ||
        picked ||
        rawSources[0];
    }

    const streamType = String(picked?.streamType || resolvedEpisode.streamType || '').toLowerCase();
    const streamUrl = String(picked?.manifestUrl || resolvedEpisode.manifestUrl || '').trim();

    if (streamType === 'embed' || !streamUrl) {
      throw new HttpError(
        422,
        'Nguồn phát hiện tại là trình phát nhúng, không thể trích xuất âm thanh trực tiếp.',
        'Unprocessable Entity'
      );
    }

    const effectiveSlug =
      resolvedEpisode.titleSlug || (typeof titleSlug === 'string' ? titleSlug.trim() : '');
    const cachedMeta = effectiveSlug ? getCachedTitleMeta(effectiveSlug) : null;
    const headers = sanitizeUpstreamHeaders({
      ...(resolvedEpisode.headers && typeof resolvedEpisode.headers === 'object'
        ? resolvedEpisode.headers
        : {}),
      ...(picked?.headers && typeof picked.headers === 'object' ? picked.headers : {}),
    });

    return {
      streamUrl,
      streamType: streamType === 'mp4' ? 'mp4' : 'hls',
      headers,
      durationSeconds: Number(resolvedEpisode.durationSeconds || 0),
      filmContext: buildFilmContext(context, cachedMeta, resolvedEpisode, effectiveSlug),
    };
  }

  if (env.hasDatabaseUrl) {
    const epResult = await query(
      `SELECT e.id, e.duration_seconds, t.slug AS title_slug, t.title, t.original_title, t.synopsis
       FROM movie.episodes e
       JOIN movie.titles t ON t.id = e.title_id
       WHERE e.id = $1 AND e.status = 'published' AND t.status = 'published'`,
      [episodeId]
    );
    const dbEp = epResult.rows[0];
    if (!dbEp) {
      throw new HttpError(404, 'Episode not found');
    }

    const assetResult = await query(
      `SELECT id, provider_type, manifest_url, drm_protected, headers_json
       FROM movie.media_assets
       WHERE episode_id = $1 AND status = 'ready'
       ORDER BY created_at DESC`,
      [episodeId]
    );
    const cleanSourceId =
      typeof sourceId === 'string' && sourceId.trim() ? sourceId.trim() : null;
    const usableAssets = assetResult.rows.filter(
      (row) =>
        !row.drm_protected &&
        row.provider_type !== 'widevine_cenc' &&
        row.provider_type !== 'embed' &&
        typeof row.manifest_url === 'string' &&
        row.manifest_url.trim()
    );
    const picked =
      (cleanSourceId && usableAssets.find((row) => row.id === cleanSourceId)) || usableAssets[0];
    if (!picked) {
      throw new HttpError(
        422,
        'Nguồn phát hiện tại không hỗ trợ trích xuất âm thanh trực tiếp.',
        'Unprocessable Entity'
      );
    }

    const streamUrl = picked.manifest_url.trim();
    const isMp4 =
      picked.provider_type === 'mp4' || streamUrl.split('?')[0].toLowerCase().endsWith('.mp4');
    return {
      streamUrl,
      streamType: isMp4 ? 'mp4' : 'hls',
      headers: sanitizeUpstreamHeaders(picked.headers_json),
      durationSeconds: Number(dbEp.duration_seconds || 0),
      filmContext: buildFilmContext(
        context,
        {
          title: dbEp.title,
          originalTitle: dbEp.original_title,
          synopsis: dbEp.synopsis,
        },
        { titleSlug: dbEp.title_slug },
        dbEp.title_slug
      ),
    };
  }

  throw new HttpError(404, 'Episode not found');
}

function mergeSortedCues(existingCues, incomingCues) {
  const combined = [...existingCues, ...incomingCues]
    .filter((cue) => cue && typeof cue.text === 'string' && cue.text.trim())
    .sort((a, b) => a.startSeconds - b.startSeconds);

  const deduped = [];
  for (const cue of combined) {
    const cleanText = cue.text.replace(/\s+/g, ' ').trim();
    const normText = cleanText.toLowerCase();
    const cueStart = Number(cue.startSeconds);
    const cueEnd = Number(cue.endSeconds);
    const prev = deduped[deduped.length - 1];
    if (
      prev &&
      prev.pendingTranslation &&
      !cue.pendingTranslation &&
      Math.abs(cueStart - prev.startSeconds) <= 0.1 &&
      Math.abs(cueEnd - prev.endSeconds) <= 0.1
    ) {
      prev.startSeconds = cueStart;
      prev.endSeconds = cueEnd;
      prev.text = cleanText;
      copyOptionalSpeakerMeta(prev, cue);
      delete prev.pendingTranslation;
      continue;
    }
    if (
      prev &&
      prev.text.toLowerCase() === normText &&
      cueStart <= prev.endSeconds + 1.0
    ) {
      const prevDur = prev.endSeconds - prev.startSeconds;
      const cueDur = cueEnd - cueStart;
      if (prevDur > cueDur + 5.0 && cueDur >= 0.4) {
        prev.startSeconds = cueStart;
        prev.endSeconds = cueEnd;
      } else {
        prev.endSeconds = Math.max(prev.endSeconds, cueEnd);
      }
      if (!prev.speaker && cue.speaker) {
        copyOptionalSpeakerMeta(prev, cue);
      }
      if (prev.pendingTranslation && cue.pendingTranslation) {
        prev.pendingTranslation = true;
      } else {
        delete prev.pendingTranslation;
      }
      continue;
    }
    const nextCue = copyOptionalSpeakerMeta(
      {
        index: deduped.length,
        startSeconds: cueStart,
        endSeconds: cueEnd,
        text: cleanText,
      },
      cue
    );
    if (cue.pendingTranslation) {
      nextCue.pendingTranslation = true;
    }
    deduped.push(nextCue);
  }

  return deduped;
}

function formatJobSnapshot(job, { sinceRevision = null } = {}) {
  const base = String(job.apiPublicUrl || 'http://localhost:4000').replace(/\/+$/, '');
  const hasCues = job.cues.length > 0;
  const parsedSince =
    sinceRevision !== null && sinceRevision !== undefined && sinceRevision !== ''
      ? Number(sinceRevision)
      : null;
  const cuesUnchanged =
    Number.isFinite(parsedSince) && parsedSince >= 0 && parsedSince >= job.revision;
  const stage = resolveJobStage(job);
  const stageLabel = ASR_STAGE_LABELS[stage] || ASR_STAGE_LABELS.loading_model;

  const snapshot = {
    jobId: job.jobId,
    status: job.status,
    stage,
    stageLabel,
    language: job.language || 'und',
    revision: job.revision,
    cueCount: job.cues.length,
    processedSeconds: Math.round(job.processedSeconds || 0),
    durationSeconds: Math.round(job.durationSeconds || 0),
    coveredRanges: job.coveredRanges,
    error: job.error || null,
    track: hasCues
      ? {
          id: job.trackId,
          languageCode: 'vi',
          label: job.trackLabel || 'Tiếng Việt (AI tự động)',
          format: 'vtt',
          url: `${base}/v1/playback/subtitles/cached/${job.cacheId}.vtt?rev=${job.revision}`,
          isDefault: true,
        }
      : null,
  };

  if (cuesUnchanged) {
    snapshot.cuesUnchanged = true;
  } else {
    snapshot.cues = stripInternalCueFields(job.cues);
  }
  return snapshot;
}

function spawnDefaultWorker() {
  const pythonBin = env.asrPythonBin || 'python';
  return spawn(pythonBin, [ASR_SCRIPT_PATH], {
    stdio: ['pipe', 'pipe', 'pipe'],
    windowsHide: true,
  });
}

function enqueueJobAction(job, workerSeq, fn) {
  job.queue = job.queue.then(fn).catch((err) => {
    if (workerSeq !== job.workerSeq) return;
    if (job.status === 'processing' && job.cues.length === 0) {
      job.status = 'error';
      job.error = sanitizeAsrErrorMessage(err?.message);
    }
    terminateJobProcess(job);
  });
}

async function handleJobWorkerEvent(job, event, workerSeq) {
  if (
    workerSeq !== job.workerSeq ||
    job.cancelledByCapacity ||
    job.cancelledByIdle ||
    job.cancelledByClient
  ) {
    return;
  }

  if (event.type === 'status') {
    if (typeof event.stage === 'string' && event.stage.trim()) {
      job.stage = event.stage.trim();
    }
    if (
      (job.stage === 'model_ready' || job.stage === 'loading_model') &&
      typeof event.model === 'string' &&
      event.model.trim()
    ) {
      job.asrModel = event.model.trim();
    }
    return;
  }

  if (event.type === 'batch') {
    if (typeof event.language === 'string' && event.language.trim() && event.language !== 'und') {
      job.language = event.language.trim();
    }
    if (Number(event.duration) > 0) {
      job.durationSeconds = Number(event.duration);
    }
    if (Number.isFinite(Number(event.windowEnd))) {
      job.activeCursorSeconds = Number(event.windowEnd);
    }
    const prevCoveredRanges = job.coveredRanges;
    if (
      !event.failedWindow &&
      Number.isFinite(Number(event.windowStart)) &&
      Number.isFinite(Number(event.windowEnd))
    ) {
      job.coveredRanges = mergeRanges(job.coveredRanges, event.windowStart, event.windowEnd);
      job.processedSeconds = totalCoveredSeconds(job.coveredRanges);
    } else if (Number(event.processedSeconds) >= 0) {
      job.processedSeconds = Number(event.processedSeconds);
    }

    const rawSegs = Array.isArray(event.segments)
      ? event.segments.filter((seg) => {
          if (
            !seg ||
            typeof seg.text !== 'string' ||
            !seg.text.trim() ||
            !Number.isFinite(Number(seg.start)) ||
            !Number.isFinite(Number(seg.end)) ||
            Number(seg.end) <= Number(seg.start)
          ) {
            return false;
          }
          if (prevCoveredRanges.length > 0) {
            const mid = (Number(seg.start) + Number(seg.end)) * 0.5;
            if (isTimeCovered(prevCoveredRanges, mid)) {
              return false;
            }
          }
          return true;
        })
      : [];

    const pendingIndices =
      job.language !== 'vi'
        ? collectPendingCueIndices(job.cues, MAX_PENDING_RETRY_PER_BATCH)
        : [];

    if (rawSegs.length > 0 || pendingIndices.length > 0) {
      const rawTexts = rawSegs.map((seg) => seg.text.trim());
      let finalNewTexts = rawTexts;
      let translationSucceeded = job.language === 'vi';
      let pendingUpdated = false;
      const nextCues = pendingIndices.length > 0 ? [...job.cues] : job.cues;

      if (job.language !== 'vi') {
        job.stage = 'translating';
        const pendingTexts = pendingIndices.map((idx) => job.cues[idx].text);
        const combinedInputs = [...pendingTexts, ...rawTexts];
        const combinedSpeakers = [
          ...pendingIndices.map((idx) =>
            job.cues[idx]?.speaker || job.cues[idx]?.gender
              ? { speaker: job.cues[idx].speaker, gender: job.cues[idx].gender }
              : null
          ),
          ...rawSegs.map((seg) =>
            seg?.speaker || seg?.gender
              ? { speaker: seg.speaker, gender: seg.gender }
              : null
          ),
        ];
        const hasSpeakerHints = combinedSpeakers.some(Boolean);
        const translationContext = {
          ...(job.filmContext || {}),
          sourceLanguage: job.language,
          previousLines: job.previousTranslatedLines || [],
          storyBible: job.storyBible,
          ...(hasSpeakerHints ? { speakers: combinedSpeakers } : {}),
        };
        const translatedResult = await translateWithRetry(combinedInputs, translationContext);
        translationSucceeded = translatedResult.succeeded;
        if (translationSucceeded) {
          updateJobTranslationEngine(job, translatedResult.engine);
        }

        for (let pos = 0; pos < pendingIndices.length; pos += 1) {
          const cueIdx = pendingIndices[pos];
          const existingCue = nextCues[cueIdx];
          const resolved = String(translatedResult.texts[pos] || '').trim();
          const stillNeeds = needsVietnameseTranslation(resolved || existingCue.text);
          if (resolved && resolved !== existingCue.text && !stillNeeds) {
            nextCues[cueIdx] = copyOptionalSpeakerMeta(
              {
                index: existingCue.index,
                startSeconds: existingCue.startSeconds,
                endSeconds: existingCue.endSeconds,
                text: resolved,
              },
              existingCue
            );
            pendingUpdated = true;
          } else if (translationSucceeded && !stillNeeds) {
            nextCues[cueIdx] = copyOptionalSpeakerMeta(
              {
                index: existingCue.index,
                startSeconds: existingCue.startSeconds,
                endSeconds: existingCue.endSeconds,
                text: existingCue.text,
              },
              existingCue
            );
          }
        }

        if (rawTexts.length > 0) {
          finalNewTexts = translatedResult.texts.slice(pendingIndices.length);
          if (translationSucceeded) {
            job.previousTranslatedLines = finalNewTexts.slice(-4);
          }
        }
      }

      if (rawSegs.length > 0) {
        const translatedCues = rawSegs.map((seg, idx) => {
          const resolvedText = (finalNewTexts[idx] || seg.text).trim();
          const pendingTranslation =
            job.language !== 'vi' &&
            (!translationSucceeded || needsVietnameseTranslation(resolvedText));
          const cue = copyOptionalSpeakerMeta(
            {
              startSeconds: Number(seg.start),
              endSeconds: Number(seg.end),
              text: resolvedText,
            },
            seg
          );
          if (pendingTranslation) {
            cue.pendingTranslation = true;
          }
          return cue;
        });
        job.cues = mergeSortedCues(nextCues, translatedCues);
      } else if (pendingUpdated) {
        job.cues = nextCues;
      }

      if (rawSegs.length > 0 || pendingUpdated) {
        const vtt = serializeWebVttCues(job.cues);
        storeCustomVtt(job.cacheId, vtt);
        job.revision += 1;
        if (job.status === 'processing') {
          job.status = 'ready';
        }
        const validCount = collectPersistableCues(job.cues).length;
        if (validCount - (job.lastDiskPersistedCueCount || 0) >= ASR_PARTIAL_CACHE_FLUSH_CUES) {
          job.lastDiskPersistedCueCount = validCount;
          void writeAsrDiskCache(job);
        }
      }
    }
  } else if (event.type === 'done') {
    if (typeof event.language === 'string' && event.language.trim() && event.language !== 'und') {
      job.language = event.language.trim();
    }
    if (Number(event.duration) > 0) {
      job.durationSeconds = Number(event.duration);
    }
    if (job.coveredRanges.length > 0) {
      job.processedSeconds = totalCoveredSeconds(job.coveredRanges);
    } else if (Number(event.processedSeconds) >= 0) {
      job.processedSeconds = Number(event.processedSeconds);
    }
    if (job.language !== 'vi' && job.cues.length > 0) {
      const remainingIndices = collectPendingCueIndices(job.cues, job.cues.length);
      if (remainingIndices.length > 0) {
        job.stage = 'translating';
        const translationContext = {
          ...(job.filmContext || {}),
          sourceLanguage: job.language,
          previousLines: job.previousTranslatedLines || [],
          storyBible: job.storyBible,
        };
        const nextCues = [...job.cues];
        let flushedAny = false;
        for (let offset = 0; offset < remainingIndices.length; offset += MAX_PENDING_RETRY_PER_BATCH) {
          if (job.cancelledByCapacity || job.cancelledByIdle || job.cancelledByClient) {
            break;
          }
          const chunkIndices = remainingIndices.slice(offset, offset + MAX_PENDING_RETRY_PER_BATCH);
          const chunkTexts = chunkIndices.map((idx) => nextCues[idx].text);
          const chunkResult = await translateWithRetry(chunkTexts, translationContext);
          if (chunkResult.succeeded) {
            updateJobTranslationEngine(job, chunkResult.engine);
          }
          for (let pos = 0; pos < chunkIndices.length; pos += 1) {
            const cueIdx = chunkIndices[pos];
            const existingCue = nextCues[cueIdx];
            const resolved = String(chunkResult.texts[pos] || '').trim();
            const stillNeeds = needsVietnameseTranslation(resolved || existingCue.text);
            if (resolved && resolved !== existingCue.text && !stillNeeds) {
              nextCues[cueIdx] = copyOptionalSpeakerMeta(
                {
                  index: existingCue.index,
                  startSeconds: existingCue.startSeconds,
                  endSeconds: existingCue.endSeconds,
                  text: resolved,
                },
                existingCue
              );
              flushedAny = true;
            } else if (chunkResult.succeeded && !stillNeeds) {
              nextCues[cueIdx] = copyOptionalSpeakerMeta(
                {
                  index: existingCue.index,
                  startSeconds: existingCue.startSeconds,
                  endSeconds: existingCue.endSeconds,
                  text: existingCue.text,
                },
                existingCue
              );
            }
          }
          if (!chunkResult.succeeded) {
            break;
          }
        }
        if (flushedAny) {
          job.cues = nextCues;
          storeCustomVtt(job.cacheId, serializeWebVttCues(job.cues));
          job.revision += 1;
        }
      }
    }
    if (job.cues.length > 0) {
      job.status = 'completed';
      job.stage = 'completed';
      job.error = null;
      void writeAsrDiskCache(job);
    } else {
      job.status = 'error';
      job.error = 'Không phát hiện được lời thoại rõ ràng trong luồng video.';
    }
    terminateJobProcess(job, { sendCancel: false });
  } else if (event.type === 'error') {
    markJobInterruptedStatus(
      job,
      sanitizeAsrErrorMessage(event.message || 'Không thể nhận diện âm thanh video')
    );
    terminateJobProcess(job, { sendCancel: false });
  }
}

function ensurePersistentAsrWorker() {
  if (persistentWorkerProc && !persistentWorkerProc.killed && persistentWorkerProc.stdin?.writable) {
    return persistentWorkerProc;
  }
  registerExitCleanup();
  const pythonBin = env.asrPythonBin || 'python';
  const proc = customPersistentWorkerSpawner
    ? customPersistentWorkerSpawner(pythonBin, ASR_SCRIPT_PATH)
    : spawn(pythonBin, [ASR_SCRIPT_PATH, '--worker'], {
        stdio: ['pipe', 'pipe', 'pipe'],
        windowsHide: true,
      });
  persistentWorkerProc = proc;
  persistentWorkerStderrLines = [];

  if (proc.stderr) {
    const errRl = readline.createInterface({ input: proc.stderr, crlfDelay: Infinity });
    errRl.on('line', (line) => {
      if (persistentWorkerProc !== proc) return;
      const clean = String(line || '').trim();
      if (clean) {
        persistentWorkerStderrLines.push(clean);
        if (persistentWorkerStderrLines.length > 8) {
          persistentWorkerStderrLines.shift();
        }
      }
    });
  }

  if (proc.stdout) {
    const outRl = readline.createInterface({ input: proc.stdout, crlfDelay: Infinity });
    outRl.on('line', (line) => {
      if (persistentWorkerProc !== proc) return;
      const trimmed = String(line || '').trim();
      if (!trimmed || !trimmed.startsWith('{')) return;
      let event;
      try {
        event = JSON.parse(trimmed);
      } catch {
        return;
      }
      if (event.type === 'pong' || (event.type === 'status' && event.stage === 'model_unloaded')) {
        return;
      }
      const targetJob =
        (typeof event.jobId === 'string' && event.jobId ? jobsById.get(event.jobId) : null) ||
        persistentWorkerActiveJob;
      if (!targetJob || !targetJob.usingPersistentWorker) {
        return;
      }
      if (event.runId !== undefined && event.runId !== null && String(event.runId) !== String(targetJob.workerSeq)) {
        return;
      }
      const seq = targetJob.workerSeq;
      enqueueJobAction(targetJob, seq, () => handleJobWorkerEvent(targetJob, event, seq));
    });
  }

  const handleWorkerExit = (detailMessage) => {
    const wasCurrent = persistentWorkerProc === proc;
    if (wasCurrent) {
      persistentWorkerProc = null;
    }
    const activeJob = persistentWorkerActiveJob;
    if (wasCurrent) {
      persistentWorkerActiveJob = null;
    }
    if (activeJob && activeJob.usingPersistentWorker) {
      activeJob.usingPersistentWorker = false;
      const seq = activeJob.workerSeq;
      enqueueJobAction(activeJob, seq, async () => {
        if (seq !== activeJob.workerSeq) return;
        if (activeJob.idleTimer) {
          clearTimeout(activeJob.idleTimer);
          activeJob.idleTimer = null;
        }
        if (activeJob.status === 'processing' || activeJob.status === 'ready') {
          markJobInterruptedStatus(activeJob, sanitizeAsrErrorMessage(detailMessage));
        }
      });
    }
  };

  proc.on('error', (err) => {
    handleWorkerExit(err?.message || 'spawn error');
  });

  proc.on('close', (code) => {
    const detail =
      persistentWorkerStderrLines.length > 0
        ? persistentWorkerStderrLines[persistentWorkerStderrLines.length - 1]
        : `exit ${code}`;
    handleWorkerExit(detail);
  });

  return proc;
}

function wireOneShotJobWorker(job, configPayload) {
  registerExitCleanup();
  const workerSeq = (job.workerSeq || 0) + 1;
  job.workerSeq = workerSeq;
  job.usingPersistentWorker = false;
  const proc = (customWorkerFactory || spawnDefaultWorker)(configPayload);
  job.process = proc;
  resetJobIdleTimer(job);

  const stderrLines = [];
  if (proc.stderr) {
    const errRl = readline.createInterface({ input: proc.stderr, crlfDelay: Infinity });
    errRl.on('line', (line) => {
      const clean = String(line || '').trim();
      if (clean) {
        stderrLines.push(clean);
        if (stderrLines.length > 8) stderrLines.shift();
      }
    });
  }

  if (proc.stdout) {
    const outRl = readline.createInterface({ input: proc.stdout, crlfDelay: Infinity });
    outRl.on('line', (line) => {
      const trimmed = String(line || '').trim();
      if (!trimmed || !trimmed.startsWith('{')) return;
      let event;
      try {
        event = JSON.parse(trimmed);
      } catch {
        return;
      }
      enqueueJobAction(job, workerSeq, () => handleJobWorkerEvent(job, event, workerSeq));
    });
  }

  proc.on('error', (err) => {
    enqueueJobAction(job, workerSeq, async () => {
      if (workerSeq !== job.workerSeq) return;
      markJobInterruptedStatus(job, sanitizeAsrErrorMessage(err?.message || 'spawn error'));
      terminateJobProcess(job);
    });
  });

  proc.on('close', (code) => {
    enqueueJobAction(job, workerSeq, async () => {
      if (workerSeq !== job.workerSeq) return;
      if (job.process === proc) {
        job.process = null;
      }
      if (job.idleTimer) {
        clearTimeout(job.idleTimer);
        job.idleTimer = null;
      }
      if (job.status === 'processing' || job.status === 'ready') {
        const detail = stderrLines.length > 0 ? stderrLines[stderrLines.length - 1] : `exit ${code}`;
        markJobInterruptedStatus(job, sanitizeAsrErrorMessage(detail));
      }
    });
  });

  if (proc.stdin) {
    try {
      proc.stdin.write(`${JSON.stringify(configPayload)}\n`);
      proc.stdin.end();
    } catch {}
  }
}

function wireJobWorker(job, configPayload, { isRetarget = false, startSeconds = 0 } = {}) {
  if (customWorkerFactory !== null) {
    wireOneShotJobWorker(job, configPayload);
    return;
  }

  const canUsePersistent =
    persistentWorkerActiveJob === null || persistentWorkerActiveJob === job;
  if (canUsePersistent) {
    try {
      const proc = ensurePersistentAsrWorker();
      const workerSeq = (job.workerSeq || 0) + 1;
      job.workerSeq = workerSeq;
      job.usingPersistentWorker = true;
      job.process = null;
      persistentWorkerActiveJob = job;
      resetJobIdleTimer(job);

      const cmd = isRetarget
        ? {
            type: 'retarget',
            jobId: job.jobId,
            runId: String(workerSeq),
            startAtSeconds: Math.max(0, Number(startSeconds) || 0),
            skipRanges: configPayload.skipRanges,
            lockedLanguage: configPayload.lockedLanguage,
            glossaryTerms: configPayload.glossaryTerms,
            config: configPayload,
          }
        : {
            type: 'start',
            jobId: job.jobId,
            runId: String(workerSeq),
            config: configPayload,
          };

      if (sendPersistentCommand(proc, cmd)) {
        return;
      }
    } catch {
      // Fall back cleanly to one-shot spawn below
    }
    job.usingPersistentWorker = false;
    if (persistentWorkerActiveJob === job) {
      persistentWorkerActiveJob = null;
    }
  }

  wireOneShotJobWorker(job, configPayload);
}

async function settleBriefly(queuePromise, maxWaitMs = 250) {
  let timer = null;
  await Promise.race([
    queuePromise,
    new Promise((resolve) => {
      timer = setTimeout(resolve, maxWaitMs);
    }),
  ]).finally(() => {
    if (timer) {
      clearTimeout(timer);
    }
  });
}

function buildWorkerConfig({ resolved, job, safeStart, skipRanges }) {
  return {
    streamUrl: resolved.streamUrl,
    streamType: resolved.streamType,
    headers: resolved.headers,
    startSeconds: safeStart,
    skipRanges,
    titleHint: job.filmContext?.originalTitle || job.filmContext?.title || '',
    sourceLanguageHint: job.filmContext?.sourceLanguage || '',
    model: env.asrWhisperModel || 'auto',
    device: env.asrDevice || 'auto',
    computeType: env.asrComputeType || 'int8',
    beamSize: Math.max(0, Number(env.asrBeamSize || 0) || 0),
    glossaryTerms: Object.keys(job.storyBible?.glossary || {}).slice(0, 12),
    lockedLanguage: job.language && job.language !== 'und' ? job.language : null,
    firstWindowSeconds: FIRST_WINDOW_SECONDS,
    windowSeconds: SUBSEQUENT_WINDOW_SECONDS,
    maxDurationSeconds: Number(env.asrMaxDurationSeconds || 21600),
  };
}

export async function startAutoSubtitleJob({
  episodeId,
  sourceId = null,
  startSeconds = 0,
  apiPublicUrl = env.apiPublicUrl || 'http://localhost:4000',
  titleSlug = null,
  context = null,
  ownerKey = null,
} = {}) {
  if (!episodeId || typeof episodeId !== 'string') {
    throw new HttpError(400, 'episodeId is required');
  }

  const resolved = await resolveEpisodeStream({
    episodeId: episodeId.trim(),
    sourceId,
    titleSlug,
    context,
  });
  await assertSafeExternalUrl(resolved.streamUrl);

  const safeStart = Math.max(0, Number(startSeconds) || 0);
  const effectiveTitleSlug =
    resolved.filmContext?.titleSlug || (typeof titleSlug === 'string' ? titleSlug.trim() : '');
  const userGlossary = effectiveTitleSlug
    ? await loadUserStoryBibleGlossary(effectiveTitleSlug)
    : null;
  const jobKey = `${episodeId.trim()}::${normalizeStreamUrlForCache(resolved.streamUrl)}`;
  const existing = jobsByKey.get(jobKey);

  if (existing && existing.status !== 'error') {
    existing.filmContext = { ...existing.filmContext, ...resolved.filmContext };
    if (userGlossary?.entries?.length > 0) {
      applyUserGlossaryToStoryBible(existing.storyBible, userGlossary);
    }
    const canReuseCompleted =
      existing.status === 'completed' &&
      (existing.coveredRanges.length === 0 ||
        isTimeCovered(existing.coveredRanges, safeStart) ||
        (existing.durationSeconds > 0 && safeStart >= existing.durationSeconds));
    const canReuseActive =
      (existing.status === 'processing' || existing.status === 'ready') &&
      (isTimeCovered(existing.coveredRanges, safeStart) ||
        Math.abs(safeStart - (existing.activeCursorSeconds || 0)) <= 90);

    if (canReuseCompleted || canReuseActive) {
      existing.lastPolledAtMs = Date.now();
      existing.apiPublicUrl = apiPublicUrl || existing.apiPublicUrl;
      resetJobIdleTimer(existing);
      await settleBriefly(existing.queue, 250);
      return formatJobSnapshot(existing);
    }

    if (existing.cues.length > 0) {
      void writeAsrDiskCache(existing);
    }

    const canRetargetInPlace =
      customWorkerFactory === null &&
      existing.usingPersistentWorker &&
      persistentWorkerActiveJob === existing &&
      persistentWorkerProc &&
      !persistentWorkerProc.killed &&
      persistentWorkerProc.stdin?.writable;

    if (!canRetargetInPlace) {
      terminateJobProcess(existing);
      await settleBriefly(existing.queue, 250);
      ensureWorkerSlot();
    }

    existing.apiPublicUrl = apiPublicUrl || existing.apiPublicUrl;
    existing.status = existing.cues.length > 0 ? 'ready' : 'processing';
    existing.stage = canRetargetInPlace ? 'fetching_audio' : 'loading_model';
    existing.activeCursorSeconds = safeStart;
    existing.lastPolledAtMs = Date.now();
    existing.cancelledByIdle = false;
    existing.cancelledByCapacity = false;
    existing.cancelledByClient = false;
    existing.error = null;

    const retargetConfig = buildWorkerConfig({
      resolved,
      job: existing,
      safeStart,
      skipRanges: existing.coveredRanges,
    });
    wireJobWorker(existing, retargetConfig, {
      isRetarget: true,
      startSeconds: safeStart,
    });

    await new Promise((resolve) => {
      setTimeout(resolve, 120);
    });
    await settleBriefly(existing.queue, 250);
    return formatJobSnapshot(existing);
  }

  const diskHit = await readAsrDiskCache(episodeId.trim(), resolved.streamUrl);
  if (diskHit) {
    evictOldestJobsIfNeeded();
    const jobId = crypto.randomUUID();
    const cacheId = crypto.randomUUID();
    const hydratedCues = diskHit.cues.map((cue, idx) =>
      copyOptionalSpeakerMeta(
        {
          index: idx,
          startSeconds: Number(cue.startSeconds || 0),
          endSeconds: Number(cue.endSeconds || 0),
          text: String(cue.text || ''),
        },
        cue
      )
    );
    storeCustomVtt(cacheId, serializeWebVttCues(hydratedCues));
    const hydratedStoryBible = createEpisodeStoryBible();
    if (diskHit.glossary && typeof diskHit.glossary === 'object') {
      mergeStoryBibleGlossary(hydratedStoryBible, diskHit.glossary);
    }
    if (userGlossary?.entries?.length > 0) {
      applyUserGlossaryToStoryBible(hydratedStoryBible, userGlossary);
    }
    const hydratedJob = {
      jobId,
      jobKey,
      ownerKey: ownerKey || null,
      episodeId: episodeId.trim(),
      streamUrl: resolved.streamUrl,
      cacheId,
      trackId: deterministicUuid(`asr-sub:${cacheId}`),
      trackLabel: 'Tiếng Việt (AI tự động)',
      apiPublicUrl: apiPublicUrl || env.apiPublicUrl || 'http://localhost:4000',
      status: 'completed',
      stage: 'completed',
      language: diskHit.language || 'und',
      revision: 1,
      processedSeconds: Number(diskHit.processedSeconds || 0),
      durationSeconds: Number(diskHit.durationSeconds || resolved.durationSeconds || 0),
      filmContext: resolved.filmContext || {},
      previousTranslatedLines: [],
      storyBible: hydratedStoryBible,
      translationEngine: diskHit.translationEngine || 'unknown',
      asrModel: diskHit.model || env.asrWhisperModel || 'auto',
      activeCursorSeconds: safeStart,
      coveredRanges: Array.isArray(diskHit.coveredRanges) ? diskHit.coveredRanges : [],
      error: null,
      cues: hydratedCues,
      lastDiskPersistedCueCount: hydratedCues.length,
      lastPolledAtMs: Date.now(),
      idleTimer: null,
      process: null,
      usingPersistentWorker: false,
      queue: Promise.resolve(),
      cancelledByIdle: false,
      cancelledByCapacity: false,
      cancelledByClient: false,
      isExternalTranslation: false,
    };
    jobsById.set(jobId, hydratedJob);
    jobsByKey.set(jobKey, hydratedJob);
    const needsMoreCoverage =
      hydratedJob.coveredRanges.length > 0 &&
      !isTimeCovered(hydratedJob.coveredRanges, safeStart) &&
      (hydratedJob.durationSeconds <= 0 || safeStart < hydratedJob.durationSeconds - 2);
    if (needsMoreCoverage) {
      ensureWorkerSlot();
      hydratedJob.status = hydratedJob.cues.length > 0 ? 'ready' : 'processing';
      hydratedJob.stage = 'loading_model';
      const retargetConfig = buildWorkerConfig({
        resolved,
        job: hydratedJob,
        safeStart,
        skipRanges: hydratedJob.coveredRanges,
      });
      wireJobWorker(hydratedJob, retargetConfig, {
        isRetarget: true,
        startSeconds: safeStart,
      });
      await new Promise((resolve) => {
        setTimeout(resolve, 120);
      });
      await settleBriefly(hydratedJob.queue, 250);
    }
    return formatJobSnapshot(hydratedJob);
  }

  ensureWorkerSlot();
  evictOldestJobsIfNeeded();

  const jobId = crypto.randomUUID();
  const cacheId = crypto.randomUUID();
  const initialStoryBible = createEpisodeStoryBible();
  if (userGlossary?.entries?.length > 0) {
    applyUserGlossaryToStoryBible(initialStoryBible, userGlossary);
  }
  const job = {
    jobId,
    jobKey,
    ownerKey: ownerKey || null,
    episodeId: episodeId.trim(),
    streamUrl: resolved.streamUrl,
    cacheId,
    trackId: deterministicUuid(`asr-sub:${cacheId}`),
    trackLabel: 'Tiếng Việt (AI tự động)',
    apiPublicUrl: apiPublicUrl || env.apiPublicUrl || 'http://localhost:4000',
    status: 'processing',
    stage: 'loading_model',
    language: 'und',
    revision: 0,
    processedSeconds: 0,
    durationSeconds: resolved.durationSeconds,
    filmContext: resolved.filmContext || {},
    previousTranslatedLines: [],
    storyBible: initialStoryBible,
    translationEngine: 'unknown',
    asrModel: env.asrWhisperModel || 'auto',
    activeCursorSeconds: safeStart,
    coveredRanges: [],
    error: null,
    cues: [],
    lastDiskPersistedCueCount: 0,
    lastPolledAtMs: Date.now(),
    idleTimer: null,
    process: null,
    usingPersistentWorker: false,
    queue: Promise.resolve(),
    cancelledByIdle: false,
    cancelledByCapacity: false,
    cancelledByClient: false,
    isExternalTranslation: false,
  };

  jobsById.set(jobId, job);
  jobsByKey.set(jobKey, job);

  const configPayload = buildWorkerConfig({
    resolved,
    job,
    safeStart,
    skipRanges: [],
  });

  wireJobWorker(job, configPayload, {
    isRetarget: false,
    startSeconds: safeStart,
  });

  await new Promise((resolve) => {
    setTimeout(resolve, 120);
  });
  await settleBriefly(job.queue, 250);

  return formatJobSnapshot(job);
}

function mergeWindowCoverage(ranges, allCues, indices) {
  if (!Array.isArray(indices) || indices.length === 0) {
    return ranges;
  }
  let nextRanges = ranges;
  let segStart = Number(allCues[indices[0]]?.startSeconds || 0);
  let segEnd = Number(allCues[indices[0]]?.endSeconds || segStart);
  for (let pos = 1; pos < indices.length; pos += 1) {
    const cue = allCues[indices[pos]];
    const cs = Number(cue?.startSeconds || 0);
    const ce = Number(cue?.endSeconds || cs);
    if (indices[pos] === indices[pos - 1] + 1 && cs <= segEnd + 30) {
      segEnd = Math.max(segEnd, ce);
    } else {
      nextRanges = mergeRanges(nextRanges, segStart, segEnd);
      segStart = cs;
      segEnd = ce;
    }
  }
  return mergeRanges(nextRanges, segStart, segEnd);
}

export async function startProgressiveTranslationJob({
  cues,
  context = {},
  label = 'Tiếng Việt (AI Vietsub)',
  apiPublicUrl = env.apiPublicUrl || 'http://localhost:4000',
  startSeconds = 0,
  sourceCacheKey = null,
  ownerKey = null,
} = {}) {
  if (!Array.isArray(cues) || cues.length === 0) {
    throw new HttpError(422, 'No valid subtitle cues found');
  }

  const compactCtx = compactSubtitleContext(context) || {};
  const cleanLabel =
    typeof label === 'string' && label.trim()
      ? label.trim().slice(0, 64)
      : 'Tiếng Việt (AI Vietsub)';
  const base = String(apiPublicUrl || env.apiPublicUrl || 'http://localhost:4000').replace(
    /\/+$/,
    ''
  );

  const storyBible = createEpisodeStoryBible();
  const effectiveTitleSlug =
    compactCtx.titleSlug || (typeof context?.titleSlug === 'string' ? context.titleSlug.trim() : '');
  const userGlossary = effectiveTitleSlug
    ? await loadUserStoryBibleGlossary(effectiveTitleSlug)
    : null;
  if (userGlossary?.entries?.length > 0) {
    applyUserGlossaryToStoryBible(storyBible, userGlossary);
  }

  if (cues.length <= PROGRESSIVE_SYNC_THRESHOLD) {
    const translatedTexts = await translateTextsToVietnamese(
      cues.map((cue) => cue.text),
      { ...compactCtx, storyBible, _userGlossaryApplied: true }
    );
    const translatedCues = cues.map((cue, idx) => ({
      ...cue,
      index: idx,
      text: translatedTexts[idx] || cue.text,
    }));
    const cacheId = crypto.randomUUID();
    storeCustomVtt(cacheId, serializeWebVttCues(translatedCues));
    return {
      track: {
        id: deterministicUuid(`custom-sub:${cacheId}`),
        languageCode: 'vi',
        label: cleanLabel,
        format: 'vtt',
        url: `${base}/v1/playback/subtitles/cached/${cacheId}.vtt`,
        isDefault: true,
      },
      cues: translatedCues,
      cueCount: translatedCues.length,
      translated: true,
      progressiveJob: null,
    };
  }

  const glossarySuffix = userGlossary?.versionHash ? `:g=${userGlossary.versionHash}` : '';
  const jobKey = sourceCacheKey ? `prog:${sourceCacheKey}${glossarySuffix}` : null;
  if (jobKey) {
    const existing = jobsByKey.get(jobKey);
    if (existing && (existing.status === 'ready' || existing.status === 'completed')) {
      existing.lastPolledAtMs = Date.now();
      existing.apiPublicUrl = base;
      resetJobIdleTimer(existing);
      const snapshot = formatJobSnapshot(existing);
      return {
        track: snapshot.track,
        cues: existing.cues,
        cueCount: existing.cues.length,
        translated: true,
        progressiveJob: snapshot,
      };
    }
  }

  const headCues = cues.slice(0, MAX_TRANSLATE_CUES).map((cue, idx) =>
    copyOptionalSpeakerMeta(
      {
        index: idx,
        startSeconds: Number(cue.startSeconds || 0),
        endSeconds: Number(cue.endSeconds || 0),
        text: String(cue.text || ''),
      },
      cue
    )
  );
  const tailCues = cues.slice(MAX_TRANSLATE_CUES).map((cue, idx) =>
    copyOptionalSpeakerMeta(
      {
        index: headCues.length + idx,
        startSeconds: Number(cue.startSeconds || 0),
        endSeconds: Number(cue.endSeconds || 0),
        text: String(cue.text || ''),
      },
      cue
    )
  );

  const windows = buildProgressiveWindowOrder(headCues, startSeconds, PROGRESSIVE_CHUNK_SIZE);
  const priorityIndices = windows[0] || [];
  const remainingWindows = windows.slice(1);

  const priorityTexts = priorityIndices.map((idx) => headCues[idx].text);
  const translatedPriority = await translateTextsToVietnamese(priorityTexts, {
    ...compactCtx,
    storyBible,
  });

  const workingCues = [...headCues.map((c) => ({ ...c })), ...tailCues];
  for (let pos = 0; pos < priorityIndices.length; pos += 1) {
    const cueIdx = priorityIndices[pos];
    const nextText = String(translatedPriority[pos] || '').trim();
    if (nextText) {
      workingCues[cueIdx].text = nextText;
    }
  }

  const initialCovered = mergeWindowCoverage([], headCues, priorityIndices);
  evictOldestJobsIfNeeded();

  const jobId = crypto.randomUUID();
  const cacheId = crypto.randomUUID();
  const resolvedJobKey = jobKey || `prog:${jobId}`;
  storeCustomVtt(cacheId, serializeWebVttCues(workingCues));

  const job = {
    jobId,
    jobKey: resolvedJobKey,
    ownerKey: ownerKey || null,
    episodeId: null,
    streamUrl: null,
    cacheId,
    trackId: deterministicUuid(`prog-sub:${cacheId}`),
    trackLabel: cleanLabel,
    apiPublicUrl: base,
    status: remainingWindows.length > 0 ? 'ready' : 'completed',
    stage: remainingWindows.length > 0 ? 'translating' : 'completed',
    language: 'vi',
    revision: 1,
    processedSeconds: totalCoveredSeconds(initialCovered),
    durationSeconds: workingCues[workingCues.length - 1]?.endSeconds || 0,
    filmContext: compactCtx,
    previousTranslatedLines: translatedPriority.slice(-4),
    storyBible,
    activeCursorSeconds: Math.max(0, Number(startSeconds) || 0),
    coveredRanges: initialCovered,
    error: null,
    cues: workingCues,
    lastPolledAtMs: Date.now(),
    idleTimer: null,
    process: null,
    usingPersistentWorker: false,
    queue: Promise.resolve(),
    cancelledByIdle: false,
    cancelledByCapacity: false,
    cancelledByClient: false,
    isExternalTranslation: true,
  };

  jobsById.set(jobId, job);
  jobsByKey.set(resolvedJobKey, job);

  if (remainingWindows.length > 0) {
    resetJobIdleTimer(job);
    const runRemaining = async () => {
      try {
        let previousLines = translatedPriority.slice(-4);
        for (const chunkIndices of remainingWindows) {
          if (job.cancelledByClient || job.cancelledByIdle || job.cancelledByCapacity) {
            break;
          }
          const chunkTexts = chunkIndices.map((idx) => headCues[idx].text);
          let translatedChunk = chunkTexts;
          try {
            translatedChunk = await translateTextsToVietnamese(chunkTexts, {
              ...compactCtx,
              previousLines,
              storyBible,
            });
            previousLines = translatedChunk.slice(-4);
          } catch {
            // Preserve source lines for failed chunk so remaining subtitle finishes
          }
          if (job.cancelledByClient || job.cancelledByIdle || job.cancelledByCapacity) {
            break;
          }
          const nextCues = [...job.cues];
          for (let pos = 0; pos < chunkIndices.length; pos += 1) {
            const cueIdx = chunkIndices[pos];
            const nextText = String(translatedChunk[pos] || '').trim();
            nextCues[cueIdx] = {
              ...nextCues[cueIdx],
              text: nextText || headCues[cueIdx].text,
            };
          }
          job.cues = nextCues;
          job.coveredRanges = mergeWindowCoverage(job.coveredRanges, headCues, chunkIndices);
          job.processedSeconds = totalCoveredSeconds(job.coveredRanges);
          storeCustomVtt(job.cacheId, serializeWebVttCues(job.cues));
          job.revision += 1;
          await new Promise((resolve) => setImmediate(resolve));
        }
        if (!job.cancelledByClient && !job.cancelledByIdle && !job.cancelledByCapacity) {
          job.status = 'completed';
          job.stage = 'completed';
          job.error = null;
          if (job.idleTimer) {
            clearTimeout(job.idleTimer);
            job.idleTimer = null;
          }
        }
      } catch (err) {
        if (!job.cancelledByClient && !job.cancelledByIdle && !job.cancelledByCapacity) {
          markJobInterruptedStatus(job, sanitizeAsrErrorMessage(err?.message));
        }
      }
    };
    setImmediate(() => {
      job.queue = runRemaining();
    });
  }

  const snapshot = formatJobSnapshot(job);
  return {
    track: snapshot.track,
    cues: job.cues,
    cueCount: job.cues.length,
    translated: true,
    progressiveJob: snapshot,
  };
}

export async function startProgressiveVietsubFromInput({
  url,
  content,
  label,
  apiPublicUrl = env.apiPublicUrl || 'http://localhost:4000',
  titleSlug = null,
  context = null,
  startSeconds = 0,
  ownerKey = null,
} = {}) {
  const { cues } = await loadSubtitleCuesFromInput({ url, content });
  const mergedCtx = compactSubtitleContext({
    ...(titleSlug ? { titleSlug } : {}),
    ...(context && typeof context === 'object' ? context : {}),
  });
  return startProgressiveTranslationJob({
    cues,
    context: mergedCtx || {},
    label,
    apiPublicUrl,
    startSeconds,
    ownerKey,
  });
}

export async function getAutoSubtitleJobStatus(jobId, { sinceRevision = null } = {}) {
  const cleanId = String(jobId || '').trim();
  const job = jobsById.get(cleanId);
  if (!job) {
    throw new HttpError(404, 'Subtitle generation job not found');
  }
  job.lastPolledAtMs = Date.now();
  resetJobIdleTimer(job);
  return formatJobSnapshot(job, { sinceRevision });
}

export function cancelAutoSubtitleJob(jobId, { ownerKey = null } = {}) {
  const cleanId = String(jobId || '').trim();
  const job = jobsById.get(cleanId);
  if (!job) {
    return { cancelled: false };
  }
  if (ownerKey && job.ownerKey && job.ownerKey !== ownerKey) {
    throw new HttpError(403, 'Bạn không có quyền dừng tiến trình phụ đề này.', 'Forbidden');
  }
  if (job.status === 'processing' || job.status === 'ready') {
    job.cancelledByClient = true;
    markJobInterruptedStatus(job, 'Đã dừng tạo phụ đề AI theo yêu cầu.');
  }
  terminateJobProcess(job);
  return {
    cancelled: true,
    jobId: job.jobId,
    status: job.status,
    cueCount: job.cues.length,
  };
}

export function clearAsrSubtitleJobs() {
  shutdownAsrWorker();
  for (const job of jobsById.values()) {
    terminateJobProcess(job, { sendCancel: false });
  }
  jobsById.clear();
  jobsByKey.clear();
}

export function _setAsrWorkerFactoryForTests(factory) {
  customWorkerFactory = typeof factory === 'function' ? factory : null;
}

export function _setPersistentAsrWorkerSpawnerForTests(spawner) {
  customPersistentWorkerSpawner = typeof spawner === 'function' ? spawner : null;
  shutdownAsrWorker();
}
