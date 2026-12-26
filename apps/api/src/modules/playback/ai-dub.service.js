import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import fsp from 'node:fs/promises';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';
import { HttpError } from '../../common/errors.js';
import { fetchWithSafeRedirects, readBufferWithLimit } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import { createTtlCache } from '../../integrations/video-provider/provider-utils.js';
import { startProgressiveTranslationJob } from './asr-subtitle.service.js';
import { verifySubtitleProxyToken } from './playback-token.service.js';
import { loadUserStoryBibleGlossary } from './story-bible-store.service.js';
import { decodeSubtitleBuffer } from './subtitle-vtt.util.js';
import {
  getCachedCustomVtt,
  parseWebVttCues,
  serveSignedSubtitleVtt,
  srtToWebVtt,
  translateTextsToVietnamese,
} from './subtitle.service.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const EDGE_TTS_WORKER_PATH = path.resolve(__dirname, '../../../scripts/neural_tts_worker.py');

const TTS_CACHE_TTL_MS = 6 * 60 * 60 * 1000;
const FALLBACK_TTS_CACHE_TTL_MS = 5 * 60 * 1000;
const MAX_TTS_DISK_FILES = 3000;
const TTS_PRUNE_WRITE_INTERVAL = 50;
const TTS_PRUNE_MIN_INTERVAL_MS = 60 * 1000;
const MAX_NEURAL_IN_FLIGHT = 4;
const MAX_NEURAL_QUEUE = 16;
const GOOGLE_TTS_COOLDOWN_MS = 30 * 1000;
const TTS_TIMEOUT_MS = 7000;
const MAX_TTS_TEXT_LENGTH = 500;
const MAX_TTS_INPUT_LENGTH = 1000;
const MAX_DUB_CUES = 6000;
const MAX_DUB_VTT_BYTES = 2 * 1024 * 1024;
const TTS_CHUNK_MAX_CHARS = 180;
const PROGRESSIVE_DUB_THRESHOLD = 80;
const FOREIGN_SCRIPT_RE = /[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af]/;
const LATIN_OR_VI_RE = /[a-zA-Z\u00c0-\u024f\u1e00-\u1eff]/;
const FEMALE_NOTE_RE =
  /(?<![\p{L}\p{N}_])(?:female|woman|girl|mother|sister|queen|princess|wife|lady|nữ|cô\s+nương|công\s+chúa|tiểu\s+thư|phu\s+nhân|hoàng\s+hậu|mẫu\s+hậu|tỷ|muội|mẹ|chị|bà|vợ)(?![\p{L}\p{N}_])/iu;
const MALE_NOTE_RE =
  /(?<![\p{L}\p{N}_])(?:male|man|boy|father|brother|king|prince|emperor|general|master|husband|nam|công\s+tử|thiếu\s+gia|sư\s+phụ|tướng\s+quân|hoàng\s+đế|vương\s+gia|huynh|đệ|cha|bố|anh|ông|chồng)(?![\p{L}\p{N}_])/iu;

const TTS_USER_AGENT =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

export const AI_DUB_VOICES = {
  female: {
    id: 'female',
    label: 'Nữ Truyền Cảm',
    modelKey: 'cake_v3',
    speakerId: 0,
    noiseScale: 0.667,
    noiseW: 0.8,
    edgeVoice: 'vi-VN-HoaiMyNeural',
    edgePitch: '+0Hz',
    speedBias: 1.0,
  },
  male: {
    id: 'male',
    label: 'Nam Trầm Ấm',
    modelKey: 'diemdam',
    speakerId: null,
    noiseScale: 0.62,
    noiseW: 0.78,
    edgeVoice: 'vi-VN-NamMinhNeural',
    edgePitch: '-6Hz',
    speedBias: 1.0,
  },
  female_gentle: {
    id: 'female_gentle',
    label: 'Nữ Dịu Dàng',
    modelKey: 'cake_v3',
    speakerId: 3,
    noiseScale: 0.58,
    noiseW: 0.75,
    edgeVoice: 'vi-VN-HoaiMyNeural',
    edgePitch: '-3Hz',
    speedBias: 0.96,
  },
  male_narrator: {
    id: 'male_narrator',
    label: 'Nam Thuyết Minh',
    modelKey: 'tramvang',
    speakerId: null,
    noiseScale: 0.64,
    noiseW: 0.8,
    edgeVoice: 'vi-VN-NamMinhNeural',
    edgePitch: '-8Hz',
    speedBias: 1.04,
  },
  female_story: {
    id: 'female_story',
    label: 'Nữ Kể Chuyện',
    modelKey: 'cake_v3',
    speakerId: 4,
    noiseScale: 0.65,
    noiseW: 0.82,
    edgeVoice: 'vi-VN-HoaiMyNeural',
    edgePitch: '+3Hz',
    speedBias: 0.97,
  },
  male_youth: {
    id: 'male_youth',
    label: 'Nam Trẻ Trung',
    modelKey: 'cake_v3',
    speakerId: 2,
    noiseScale: 0.68,
    noiseW: 0.82,
    edgeVoice: 'vi-VN-NamMinhNeural',
    edgePitch: '+5Hz',
    speedBias: 1.04,
  },
  narrator: {
    id: 'narrator',
    label: 'Nữ Review Nhanh',
    modelKey: 'cake_v3',
    speakerId: 1,
    noiseScale: 0.62,
    noiseW: 0.76,
    edgeVoice: 'vi-VN-HoaiMyNeural',
    edgePitch: '+6Hz',
    speedBias: 1.12,
  },
  male_action: {
    id: 'male_action',
    label: 'Nam Kịch Tính',
    modelKey: 'thanhnien',
    speakerId: null,
    noiseScale: 0.72,
    noiseW: 0.85,
    edgeVoice: 'vi-VN-NamMinhNeural',
    edgePitch: '-2Hz',
    speedBias: 1.1,
  },
};

const ttsAudioCache = createTtlCache(2000);
const inFlightTts = new Map();
let neuralWorkerProc = null;
let neuralWorkerIdleTimer = null;
const pendingNeuralRequests = new Map();
const neuralWaitQueue = [];
let activeNeuralCount = 0;
let customNeuralSynthesizer = null;
let customNeuralWorkerSpawner = null;
let exitHookRegistered = false;
let googleTtsCooldownUntilMs = 0;
let googleTts429Streak = 0;
let diskCachePruneRunning = false;
let ttsDiskWritesSincePrune = 0;
let lastTtsDiskPruneAtMs = 0;

function createAbortError(message = 'TTS request aborted') {
  const err = new Error(message);
  err.name = 'AbortError';
  return err;
}

function shouldUseTtsDiskCache() {
  return process.env.NODE_ENV !== 'test' && customNeuralSynthesizer === null;
}

function getTtsDiskPaths(cacheKey) {
  const dir = path.join(env.dataDir, 'tts-cache');
  return {
    dir,
    mp3Path: path.join(dir, `${cacheKey}.mp3`),
    metaPath: path.join(dir, `${cacheKey}.json`),
  };
}

async function readTtsDiskCache(cacheKey) {
  if (!shouldUseTtsDiskCache()) {
    return null;
  }
  const { mp3Path, metaPath } = getTtsDiskPaths(cacheKey);
  try {
    const [buffer, rawMeta] = await Promise.all([
      fsp.readFile(mp3Path),
      fsp.readFile(metaPath, 'utf8'),
    ]);
    if (!buffer || buffer.byteLength === 0) {
      return null;
    }
    const meta = JSON.parse(rawMeta);
    if (meta?.engine === 'google-fallback') {
      return null;
    }
    const now = new Date();
    void fsp.utimes(mp3Path, now, now).catch(() => {});
    return {
      buffer,
      engine: typeof meta?.engine === 'string' && meta.engine ? meta.engine : 'piper-neural',
      appliedRate: Number.isFinite(Number(meta?.appliedRate)) ? Number(meta.appliedRate) : 1.0,
      fitRate: Number.isFinite(Number(meta?.fitRate)) ? Number(meta.fitRate) : 1.0,
      voiceId: typeof meta?.voiceId === 'string' && meta.voiceId ? meta.voiceId : 'female',
    };
  } catch {
    return null;
  }
}

function shouldRunThrottledTtsPrune() {
  const now = Date.now();
  if (lastTtsDiskPruneAtMs === 0) {
    lastTtsDiskPruneAtMs = now;
  }
  ttsDiskWritesSincePrune += 1;
  if (
    ttsDiskWritesSincePrune >= TTS_PRUNE_WRITE_INTERVAL ||
    now - lastTtsDiskPruneAtMs >= TTS_PRUNE_MIN_INTERVAL_MS
  ) {
    ttsDiskWritesSincePrune = 0;
    lastTtsDiskPruneAtMs = now;
    return true;
  }
  return false;
}

async function pruneTtsDiskCacheIfNeeded(dir) {
  if (diskCachePruneRunning || !shouldUseTtsDiskCache()) {
    return;
  }
  diskCachePruneRunning = true;
  try {
    const entries = await fsp.readdir(dir);
    const mp3Names = entries.filter((name) => name.endsWith('.mp3'));
    if (mp3Names.length <= MAX_TTS_DISK_FILES) {
      return;
    }
    const stats = await Promise.all(
      mp3Names.map(async (name) => {
        const full = path.join(dir, name);
        try {
          const st = await fsp.stat(full);
          return { name, mtimeMs: st.mtimeMs };
        } catch {
          return null;
        }
      })
    );
    const valid = stats.filter(Boolean).sort((a, b) => a.mtimeMs - b.mtimeMs);
    const removeCount = valid.length - MAX_TTS_DISK_FILES;
    for (let i = 0; i < removeCount; i += 1) {
      const baseName = valid[i].name.slice(0, -4);
      await Promise.allSettled([
        fsp.unlink(path.join(dir, `${baseName}.mp3`)),
        fsp.unlink(path.join(dir, `${baseName}.json`)),
      ]);
    }
  } catch {
    // Non-fatal background cache pruning failure
  } finally {
    diskCachePruneRunning = false;
  }
}

async function writeTtsDiskCache(cacheKey, entry) {
  if (
    !shouldUseTtsDiskCache() ||
    !Buffer.isBuffer(entry?.buffer) ||
    entry.buffer.byteLength === 0 ||
    entry.engine === 'google-fallback'
  ) {
    return;
  }
  const { dir, mp3Path, metaPath } = getTtsDiskPaths(cacheKey);
  try {
    await fsp.mkdir(dir, { recursive: true });
    const suffix = `${process.pid}.${Date.now()}.${crypto.randomUUID()}.tmp`;
    const tmpMp3 = `${mp3Path}.${suffix}`;
    const tmpMeta = `${metaPath}.${suffix}`;
    await Promise.all([
      fsp.writeFile(tmpMp3, entry.buffer),
      fsp.writeFile(
        tmpMeta,
        JSON.stringify({
          engine: entry.engine,
          appliedRate: entry.appliedRate,
          fitRate: entry.fitRate,
          voiceId: entry.voiceId,
          updatedAt: Date.now(),
        }),
        'utf8'
      ),
    ]);
    await Promise.all([fsp.rename(tmpMp3, mp3Path), fsp.rename(tmpMeta, metaPath)]);
    if (shouldRunThrottledTtsPrune()) {
      setImmediate(() => {
        void pruneTtsDiskCacheIfNeeded(dir);
      });
    }
  } catch {
    // Non-fatal cache write failure
  }
}

function sendWorkerControl(proc, payload) {
  if (proc && !proc.killed && proc.stdin?.writable) {
    try {
      proc.stdin.write(`${JSON.stringify(payload)}\n`);
    } catch {}
  }
}

export function resolveAiDubVoice(voiceId) {
  const clean = String(voiceId || '').trim().toLowerCase();
  return AI_DUB_VOICES[clean] || AI_DUB_VOICES.female;
}

export function formatSsmlRate(rate) {
  const num = Number(rate);
  const clamped = Number.isFinite(num) ? Math.min(2.25, Math.max(0.75, num)) : 1.0;
  const pct = Math.round((clamped - 1.0) * 100);
  return pct >= 0 ? `+${pct}%` : `${pct}%`;
}

function normalizeRate(rate) {
  const num = Number(rate);
  return Number.isFinite(num) ? Math.min(2.25, Math.max(0.75, num)) : 1.0;
}

function normalizeMaxDuration(raw) {
  if (raw === null || raw === undefined || raw === '') return null;
  const num = Number(raw);
  if (!Number.isFinite(num) || num <= 0) return null;
  const clamped = Math.min(30.0, Math.max(0.35, num));
  return Math.round(clamped * 20) / 20;
}

function registerWorkerExitHook() {
  if (exitHookRegistered) return;
  exitHookRegistered = true;
  process.once('beforeExit', () => {
    shutdownNeuralTtsWorker();
  });
  process.once('exit', () => {
    shutdownNeuralTtsWorker();
  });
}

function rejectAllPendingNeural(reason) {
  for (const [reqId, entry] of pendingNeuralRequests.entries()) {
    clearTimeout(entry.timer);
    entry.cleanupAbort?.();
    entry.reject(new Error(reason));
    pendingNeuralRequests.delete(reqId);
  }
  while (neuralWaitQueue.length > 0) {
    const queued = neuralWaitQueue.shift();
    queued.cleanupAbort?.();
    queued.reject(new Error(reason));
  }
}

function clearNeuralWorkerIdleTimer() {
  if (neuralWorkerIdleTimer) {
    clearTimeout(neuralWorkerIdleTimer);
    neuralWorkerIdleTimer = null;
  }
}

function scheduleNeuralWorkerIdleShutdown() {
  clearNeuralWorkerIdleTimer();
  const idleMs = Number(env.ttsWorkerIdleTimeoutMs ?? 240000);
  if (
    !Number.isFinite(idleMs) ||
    idleMs <= 0 ||
    !neuralWorkerProc ||
    activeNeuralCount > 0 ||
    neuralWaitQueue.length > 0 ||
    pendingNeuralRequests.size > 0
  ) {
    return;
  }
  neuralWorkerIdleTimer = setTimeout(() => {
    neuralWorkerIdleTimer = null;
    if (
      activeNeuralCount === 0 &&
      neuralWaitQueue.length === 0 &&
      pendingNeuralRequests.size === 0 &&
      neuralWorkerProc
    ) {
      shutdownNeuralTtsWorker();
    }
  }, idleMs);
  neuralWorkerIdleTimer.unref?.();
}

export function shutdownNeuralTtsWorker() {
  clearNeuralWorkerIdleTimer();
  const proc = neuralWorkerProc;
  neuralWorkerProc = null;
  rejectAllPendingNeural('Neural TTS worker shutdown');
  if (proc && !proc.killed) {
    try {
      proc.kill();
    } catch {}
  }
}

function ensureNeuralTtsWorker() {
  if (neuralWorkerProc && !neuralWorkerProc.killed && neuralWorkerProc.stdin?.writable) {
    return neuralWorkerProc;
  }
  registerWorkerExitHook();
  const pythonBin = env.asrPythonBin || 'python';
  const proc = customNeuralWorkerSpawner
    ? customNeuralWorkerSpawner(pythonBin, EDGE_TTS_WORKER_PATH)
    : spawn(pythonBin, [EDGE_TTS_WORKER_PATH], {
        stdio: ['pipe', 'pipe', 'pipe'],
        windowsHide: true,
        env: {
          ...process.env,
          TTS_MODEL_DIR: path.join(env.dataDir, 'tts-models'),
        },
      });
  proc.stdin?.on('error', () => {});
  neuralWorkerProc = proc;

  if (proc.stdout) {
    const rl = readline.createInterface({ input: proc.stdout, crlfDelay: Infinity });
    rl.on('line', (line) => {
      const trimmed = String(line || '').trim();
      if (!trimmed || !trimmed.startsWith('{')) return;
      let msg;
      try {
        msg = JSON.parse(trimmed);
      } catch {
        return;
      }
      const reqId = typeof msg.id === 'string' ? msg.id : '';
      const entry = pendingNeuralRequests.get(reqId);
      if (!entry) return;
      clearTimeout(entry.timer);
      entry.cleanupAbort?.();
      pendingNeuralRequests.delete(reqId);
      if (msg.ok && typeof msg.audioBase64 === 'string' && msg.audioBase64.length > 0) {
        const parsedRate = Number(msg.appliedRate);
        const parsedFit = Number(msg.fitRate);
        entry.resolve({
          buffer: Buffer.from(msg.audioBase64, 'base64'),
          engine: typeof msg.engine === 'string' && msg.engine ? msg.engine : 'piper-neural',
          appliedRate: Number.isFinite(parsedRate) ? parsedRate : null,
          fitRate: Number.isFinite(parsedFit) ? parsedFit : null,
        });
      } else {
        entry.reject(new Error(msg.error || 'Neural TTS returned empty audio'));
      }
    });
  }

  let stderrBuffer = '';
  const maxStderrChars = 2048;
  if (proc.stderr) {
    proc.stderr.resume();
    proc.stderr.on('data', (chunk) => {
      if (stderrBuffer.length >= maxStderrChars) return;
      stderrBuffer += String(chunk || '').slice(0, maxStderrChars - stderrBuffer.length);
    });
  }

  proc.on('error', (err) => {
    if (neuralWorkerProc === proc) {
      clearNeuralWorkerIdleTimer();
      neuralWorkerProc = null;
    }
    const detail = stderrBuffer.trim();
    console.error('[ai-dub-worker] error:', err?.message || 'unknown', detail ? `| ${detail}` : '');
    rejectAllPendingNeural(err?.message || 'Neural TTS worker error');
  });

  proc.on('close', (code) => {
    if (neuralWorkerProc === proc) {
      clearNeuralWorkerIdleTimer();
      neuralWorkerProc = null;
    }
    if (!proc.killed && code !== 0 && code !== null) {
      const detail = stderrBuffer.trim();
      console.error(`[ai-dub-worker] exited (${code})`, detail ? `| ${detail}` : '');
    }
    rejectAllPendingNeural(`Neural TTS worker exited (${code ?? 'unknown'})`);
  });

  sendWorkerControl(proc, { type: 'warmup', modelKey: 'cake_v3' });
  scheduleNeuralWorkerIdleShutdown();
  return proc;
}

function dispatchNeuralRequest(params, signal) {
  if (signal?.aborted) {
    return Promise.reject(createAbortError());
  }
  if (customNeuralSynthesizer) {
    return new Promise((resolve, reject) => {
      let settled = false;
      const onAbort = () => {
        if (settled) return;
        settled = true;
        reject(createAbortError());
      };
      if (signal) {
        signal.addEventListener('abort', onAbort, { once: true });
      }
      Promise.resolve()
        .then(() =>
          customNeuralSynthesizer({
            text: params.text,
            modelKey: params.modelKey,
            speakerId: params.speakerId,
            rate: params.rate,
            maxDuration: params.maxDuration,
            noiseScale: params.noiseScale,
            noiseW: params.noiseW,
            edgeVoice: params.edgeVoice,
            edgePitch: params.edgePitch,
          })
        )
        .then(
          (custom) => {
            if (settled) return;
            settled = true;
            signal?.removeEventListener('abort', onAbort);
            if (Buffer.isBuffer(custom)) {
              resolve({ buffer: custom, engine: 'piper-neural', appliedRate: null, fitRate: null });
            } else {
              resolve(custom);
            }
          },
          (err) => {
            if (settled) return;
            settled = true;
            signal?.removeEventListener('abort', onAbort);
            reject(err);
          }
        );
    });
  }

  clearNeuralWorkerIdleTimer();
  const proc = ensureNeuralTtsWorker();
  const reqId = crypto.randomUUID();
  const timeoutMs = Math.max(2000, Number(env.ttsNeuralTimeoutMs || 18000) || 18000);
  return new Promise((resolve, reject) => {
    const cleanupAbort = () => {
      if (signal) {
        signal.removeEventListener('abort', onAbort);
      }
    };
    const onAbort = () => {
      if (!pendingNeuralRequests.has(reqId)) return;
      clearTimeout(timer);
      pendingNeuralRequests.delete(reqId);
      sendWorkerControl(proc, { type: 'cancel', id: reqId });
      reject(createAbortError());
    };
    const timer = setTimeout(() => {
      cleanupAbort();
      pendingNeuralRequests.delete(reqId);
      sendWorkerControl(proc, { type: 'cancel', id: reqId });
      reject(new Error('Neural TTS worker timeout'));
    }, timeoutMs);

    if (signal) {
      signal.addEventListener('abort', onAbort, { once: true });
    }

    pendingNeuralRequests.set(reqId, { resolve, reject, timer, cleanupAbort });
    try {
      proc.stdin.write(
        `${JSON.stringify({
          id: reqId,
          text: params.text,
          modelKey: params.modelKey,
          speakerId: params.speakerId,
          rate: params.rate,
          maxDuration: params.maxDuration,
          noiseScale: params.noiseScale,
          noiseW: params.noiseW,
          edgeVoice: params.edgeVoice,
          edgePitch: params.edgePitch,
        })}\n`
      );
    } catch (err) {
      clearTimeout(timer);
      cleanupAbort();
      pendingNeuralRequests.delete(reqId);
      reject(err);
    }
  });
}

function drainNeuralQueue() {
  while (activeNeuralCount < MAX_NEURAL_IN_FLIGHT && neuralWaitQueue.length > 0) {
    let pickIdx = neuralWaitQueue.findIndex((item) => item.priority === 'high');
    if (pickIdx < 0) {
      pickIdx = 0;
    }
    const next = neuralWaitQueue.splice(pickIdx, 1)[0];
    if (!next) continue;
    next.cleanupAbort?.();
    if (next.flight && next.flight.queueItem === next) {
      next.flight.queueItem = null;
    }
    if (next.signal?.aborted) {
      next.reject(createAbortError());
      continue;
    }
    activeNeuralCount += 1;
    dispatchNeuralRequest(next.params, next.signal)
      .then(next.resolve, next.reject)
      .finally(() => {
        activeNeuralCount -= 1;
        drainNeuralQueue();
        if (activeNeuralCount === 0 && neuralWaitQueue.length === 0) {
          scheduleNeuralWorkerIdleShutdown();
        }
      });
  }
}

async function synthesizeViaWorker({
  text,
  modelKey,
  speakerId,
  rate,
  maxDuration,
  noiseScale,
  noiseW,
  edgeVoice,
  edgePitch,
  priority = 'high',
  signal = null,
  flight = null,
}) {
  if (signal?.aborted) {
    throw createAbortError();
  }
  const params = {
    text,
    modelKey,
    speakerId,
    rate,
    maxDuration,
    noiseScale,
    noiseW,
    edgeVoice,
    edgePitch,
  };
  if (activeNeuralCount < MAX_NEURAL_IN_FLIGHT && neuralWaitQueue.length === 0) {
    activeNeuralCount += 1;
    try {
      return await dispatchNeuralRequest(params, signal);
    } finally {
      activeNeuralCount -= 1;
      drainNeuralQueue();
      if (activeNeuralCount === 0 && neuralWaitQueue.length === 0) {
        scheduleNeuralWorkerIdleShutdown();
      }
    }
  }

  const normalizedPriority = priority === 'low' ? 'low' : 'high';
  if (neuralWaitQueue.length >= MAX_NEURAL_QUEUE) {
    if (normalizedPriority === 'low') {
      throw new HttpError(503, 'TTS prefetch dropped', 'Service Unavailable');
    }
    const evictIdx = neuralWaitQueue.findIndex((item) => item.priority === 'low');
    if (evictIdx < 0) {
      throw new HttpError(503, 'TTS queue full', 'Service Unavailable');
    }
    const evicted = neuralWaitQueue.splice(evictIdx, 1)[0];
    evicted.cleanupAbort?.();
    if (evicted.flight && evicted.flight.queueItem === evicted) {
      evicted.flight.queueItem = null;
    }
    evicted.reject(new HttpError(503, 'TTS prefetch dropped', 'Service Unavailable'));
  }

  return new Promise((resolve, reject) => {
    const item = {
      priority: normalizedPriority,
      params,
      signal,
      flight,
      resolve,
      reject,
      cleanupAbort: null,
    };
    const onAbort = () => {
      const idx = neuralWaitQueue.indexOf(item);
      if (idx >= 0) {
        neuralWaitQueue.splice(idx, 1);
      }
      item.cleanupAbort?.();
      if (flight && flight.queueItem === item) {
        flight.queueItem = null;
      }
      reject(createAbortError());
    };
    item.cleanupAbort = () => {
      if (signal) {
        signal.removeEventListener('abort', onAbort);
      }
    };
    if (signal) {
      signal.addEventListener('abort', onAbort, { once: true });
    }
    if (flight) {
      flight.queueItem = item;
    }
    neuralWaitQueue.push(item);
    drainNeuralQueue();
  });
}

export function cleanSpeechText(rawText) {
  if (typeof rawText !== 'string') {
    return '';
  }
  const stripped = rawText
    .replace(/<[^>]+>/g, ' ')
    .replace(/\[[^\]]{1,40}\]/g, ' ')
    .replace(/\((?:music|applause|laughter|sighs?|groans?)\)/gi, ' ')
    .replace(/\s+/g, ' ')
    .trim();
  if (stripped) {
    return stripped;
  }
  return rawText.replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ').trim();
}

export function splitTtsChunks(text, maxLen = TTS_CHUNK_MAX_CHARS) {
  const clean = cleanSpeechText(text);
  if (!clean) {
    return [];
  }
  if (clean.length <= maxLen) {
    return [clean];
  }

  const chunks = [];
  let remaining = clean;
  while (remaining.length > maxLen) {
    const window = remaining.slice(0, maxLen + 1);
    let splitAt = -1;
    for (const sep of ['. ', '! ', '? ', '; ', ', ', ' ']) {
      const idx = window.lastIndexOf(sep);
      if (idx >= Math.floor(maxLen * 0.4)) {
        splitAt = idx + (sep === ' ' ? 0 : 1);
        break;
      }
    }
    if (splitAt <= 0) {
      splitAt = maxLen;
    }
    const piece = remaining.slice(0, splitAt).trim();
    if (piece) {
      chunks.push(piece);
    }
    remaining = remaining.slice(splitAt).trim();
  }
  if (remaining) {
    chunks.push(remaining);
  }
  return chunks;
}

function truncateSpeechCue(text, maxLen = MAX_TTS_TEXT_LENGTH) {
  if (text.length <= maxLen) {
    return text;
  }
  const window = text.slice(0, maxLen + 1);
  for (const sep of ['. ', '! ', '? ', '; ', ', ', ' ']) {
    const idx = window.lastIndexOf(sep);
    if (idx >= Math.floor(maxLen * 0.4)) {
      return text.slice(0, idx + (sep === ' ' ? 0 : 1)).trim();
    }
  }
  return text.slice(0, maxLen).trim();
}

async function fetchTtsChunkAudio(chunk, lang = 'vi', signal = null) {
  if (signal?.aborted) {
    throw createAbortError();
  }
  if (Date.now() < googleTtsCooldownUntilMs) {
    throw new HttpError(502, 'Vietnamese AI speech service temporarily rate-limited', 'Bad Gateway');
  }
  const encoded = encodeURIComponent(chunk);
  const endpoints = [
    `https://translate.google.com/translate_tts?ie=UTF-8&tl=${encodeURIComponent(lang)}&client=tw-ob&q=${encoded}`,
    `https://translate.googleapis.com/translate_tts?ie=UTF-8&tl=${encodeURIComponent(lang)}&client=gtx&q=${encoded}`,
  ];

  let lastStatus = 502;
  for (let round = 0; round < 2; round += 1) {
    let sawRetryable = false;
    let maxRetryDelayMs = 300;
    for (const url of endpoints) {
      if (signal?.aborted) {
        throw createAbortError();
      }
      if (Date.now() < googleTtsCooldownUntilMs) {
        throw new HttpError(502, 'Vietnamese AI speech service temporarily rate-limited', 'Bad Gateway');
      }
      try {
        const fetchSignal =
          signal && typeof AbortSignal.any === 'function'
            ? AbortSignal.any([AbortSignal.timeout(TTS_TIMEOUT_MS), signal])
            : AbortSignal.timeout(TTS_TIMEOUT_MS);
        const response = await fetch(url, {
          headers: {
            'user-agent': TTS_USER_AGENT,
            accept: 'audio/mpeg, audio/*;q=0.9, */*;q=0.1',
          },
          signal: fetchSignal,
        });
        if (!response.ok) {
          response.body?.cancel?.().catch(() => {});
          lastStatus = response.status;
          if (response.status === 429) {
            googleTts429Streak += 1;
            if (googleTts429Streak >= 2) {
              googleTtsCooldownUntilMs = Date.now() + GOOGLE_TTS_COOLDOWN_MS;
            }
          }
          if (response.status === 429 || response.status === 503) {
            sawRetryable = true;
            const ra = Number(response.headers.get('retry-after'));
            if (Number.isFinite(ra) && ra >= 0) {
              maxRetryDelayMs = Math.min(1500, Math.max(100, Math.round(ra * 1000)));
            }
          }
          continue;
        }
        const ct = (response.headers.get('content-type') || '').toLowerCase();
        if (!ct.includes('audio/') && !ct.includes('mpeg') && !ct.includes('octet-stream')) {
          response.body?.cancel?.().catch(() => {});
          continue;
        }
        const arrayBuf = await response.arrayBuffer();
        if (arrayBuf.byteLength > 0) {
          googleTts429Streak = 0;
          googleTtsCooldownUntilMs = 0;
          return Buffer.from(arrayBuf);
        }
      } catch (err) {
        if (signal?.aborted || err?.name === 'AbortError') {
          throw createAbortError();
        }
        sawRetryable = true;
      }
    }
    if (!sawRetryable || round === 1 || Date.now() < googleTtsCooldownUntilMs) {
      break;
    }
    await new Promise((resolve, reject) => {
      const t = setTimeout(() => {
        signal?.removeEventListener('abort', onAbort);
        resolve();
      }, maxRetryDelayMs);
      const onAbort = () => {
        clearTimeout(t);
        reject(createAbortError());
      };
      signal?.addEventListener('abort', onAbort, { once: true });
    });
  }

  throw new HttpError(502, `Vietnamese AI speech service unavailable (${lastStatus})`, 'Bad Gateway');
}

function waitForTtsFlight(flight, signal) {
  if (signal?.aborted) {
    return Promise.reject(createAbortError());
  }
  const waiterToken = {};
  flight.waiters.add(waiterToken);
  return new Promise((resolve, reject) => {
    let done = false;
    const cleanup = () => {
      if (signal) {
        signal.removeEventListener('abort', onAbort);
      }
      flight.waiters.delete(waiterToken);
    };
    const onAbort = () => {
      if (done) return;
      done = true;
      cleanup();
      if (flight.waiters.size === 0 && !flight.settled) {
        flight.controller.abort();
      }
      reject(createAbortError());
    };
    if (signal) {
      signal.addEventListener('abort', onAbort, { once: true });
    }
    flight.promise.then(
      (value) => {
        if (done) return;
        done = true;
        cleanup();
        resolve(value);
      },
      (err) => {
        if (done) return;
        done = true;
        cleanup();
        reject(err);
      }
    );
  });
}

export async function synthesizeVietnameseSpeech(
  rawText,
  { lang = 'vi', voice = 'female', rate = 1.0, maxDuration = null, priority = 'high', signal = null } = {}
) {
  if (signal?.aborted) {
    throw createAbortError();
  }
  const rawClean = cleanSpeechText(rawText);
  if (!rawClean) {
    throw new HttpError(400, 'text query parameter is required');
  }
  if (rawClean.length > MAX_TTS_INPUT_LENGTH) {
    throw new HttpError(400, `text exceeds ${MAX_TTS_INPUT_LENGTH} characters`);
  }
  const clean = truncateSpeechCue(rawClean, MAX_TTS_TEXT_LENGTH);

  const safeLang = /^[a-z]{2}(?:-[A-Z]{2})?$/i.test(String(lang || '')) ? String(lang) : 'vi';
  let speechText = clean;
  if (
    safeLang.toLowerCase().startsWith('vi') &&
    FOREIGN_SCRIPT_RE.test(clean) &&
    !LATIN_OR_VI_RE.test(clean)
  ) {
    try {
      const translated = await translateTextsToVietnamese([clean], { sourceLanguage: 'auto' });
      const candidate = truncateSpeechCue(cleanSpeechText(translated?.[0] || ''), MAX_TTS_TEXT_LENGTH);
      if (candidate && candidate !== clean) {
        speechText = candidate;
      }
    } catch {
      // Keep original text when upstream translation is unreachable
    }
    if (signal?.aborted) {
      throw createAbortError();
    }
  }

  const voiceProfile = resolveAiDubVoice(voice);
  const requestedRate = normalizeRate(rate);
  const speedBias = Number.isFinite(Number(voiceProfile.speedBias))
    ? Number(voiceProfile.speedBias)
    : 1.0;
  const effectiveRate = Math.round(normalizeRate(requestedRate * speedBias) * 1000) / 1000;
  const normalizedMaxDur = normalizeMaxDuration(maxDuration);
  const rateKey = effectiveRate.toFixed(3);
  const maxDurKey = normalizedMaxDur !== null ? normalizedMaxDur.toFixed(2) : 'auto';
  const normalizedPriority = priority === 'low' ? 'low' : 'high';
  const cacheKey = crypto
    .createHash('sha1')
    .update(`p2:${safeLang}:${voiceProfile.id}:${rateKey}:${maxDurKey}:${speechText}`)
    .digest('hex');

  const cached = ttsAudioCache.get(cacheKey);
  if (cached) {
    return {
      buffer: cached.buffer,
      contentType: 'audio/mpeg',
      engine: cached.engine,
      appliedRate: cached.appliedRate,
      fitRate: cached.fitRate,
      voiceId: cached.voiceId,
    };
  }

  const diskHit = await readTtsDiskCache(cacheKey);
  if (signal?.aborted) {
    throw createAbortError();
  }
  if (diskHit) {
    ttsAudioCache.set(cacheKey, diskHit, TTS_CACHE_TTL_MS);
    return { ...diskHit, contentType: 'audio/mpeg' };
  }

  let flight = inFlightTts.get(cacheKey);
  if (flight) {
    if (normalizedPriority === 'high' && flight.queueItem && flight.queueItem.priority === 'low') {
      flight.queueItem.priority = 'high';
    }
    const result = await waitForTtsFlight(flight, signal);
    return { ...result, contentType: 'audio/mpeg' };
  }

  const controller = new AbortController();
  flight = {
    promise: null,
    waiters: new Set(),
    controller,
    queueItem: null,
    settled: false,
  };
  inFlightTts.set(cacheKey, flight);

  flight.promise = (async () => {
    const canTryNeural =
      safeLang.toLowerCase().startsWith('vi') &&
      (Boolean(customNeuralSynthesizer) || env.ttsNeuralEnabled);

    if (canTryNeural) {
      try {
        const neuralResult = await synthesizeViaWorker({
          text: speechText,
          modelKey: voiceProfile.modelKey,
          speakerId: voiceProfile.speakerId,
          rate: effectiveRate,
          maxDuration: normalizedMaxDur,
          noiseScale: voiceProfile.noiseScale,
          noiseW: voiceProfile.noiseW,
          edgeVoice: voiceProfile.edgeVoice,
          edgePitch: voiceProfile.edgePitch || '+0Hz',
          priority: normalizedPriority,
          signal: controller.signal,
          flight,
        });
        const neuralBuffer = neuralResult?.buffer;
        if (Buffer.isBuffer(neuralBuffer) && neuralBuffer.byteLength > 0) {
          const appliedRate = neuralResult.appliedRate ?? effectiveRate;
          const entry = {
            buffer: neuralBuffer,
            engine: neuralResult.engine || 'piper-neural',
            appliedRate,
            fitRate: neuralResult.fitRate ?? appliedRate,
            voiceId: voiceProfile.id,
          };
          ttsAudioCache.set(cacheKey, entry, TTS_CACHE_TTL_MS);
          void writeTtsDiskCache(cacheKey, entry);
          return entry;
        }
      } catch (err) {
        if (controller.signal.aborted || err?.name === 'AbortError' || err?.statusCode === 503) {
          throw err;
        }
        // Fall through cleanly to Google Translate TTS chunks
      }
    }

    const chunks = splitTtsChunks(speechText, TTS_CHUNK_MAX_CHARS);
    const buffers = [];
    for (const chunk of chunks) {
      buffers.push(await fetchTtsChunkAudio(chunk, safeLang, controller.signal));
    }
    const merged = Buffer.concat(buffers);
    const entry = {
      buffer: merged,
      engine: 'google-fallback',
      appliedRate: 1.0,
      fitRate: 1.0,
      voiceId: voiceProfile.id,
    };
    ttsAudioCache.set(cacheKey, entry, FALLBACK_TTS_CACHE_TTL_MS);
    return entry;
  })().finally(() => {
    flight.settled = true;
    if (inFlightTts.get(cacheKey) === flight) {
      inFlightTts.delete(cacheKey);
    }
  });

  const entry = await waitForTtsFlight(flight, signal);
  return { ...entry, contentType: 'audio/mpeg' };
}

async function resolveCueSourceVtt({ vttUrl, vttText }) {
  if (typeof vttText === 'string' && vttText.trim()) {
    return srtToWebVtt(vttText);
  }
  if (typeof vttUrl !== 'string' || !vttUrl.trim()) {
    throw new HttpError(400, 'vttUrl or vttText is required');
  }

  const trimmedUrl = vttUrl.trim();
  let parsed;
  try {
    parsed = trimmedUrl.startsWith('/') ? new URL(trimmedUrl, 'http://localhost') : new URL(trimmedUrl);
  } catch {
    throw new HttpError(400, 'Invalid subtitle URL');
  }

  if (parsed.pathname.endsWith('/v1/playback/subtitles/vtt')) {
    const token = parsed.searchParams.get('token');
    if (!token) {
      throw new HttpError(400, 'Missing subtitle token');
    }
    return serveSignedSubtitleVtt(token);
  }

  const cachedMatch = parsed.pathname.match(/\/v1\/playback\/subtitles\/cached\/([0-9a-f-]+)\.vtt$/i);
  if (cachedMatch) {
    return getCachedCustomVtt(cachedMatch[1]);
  }

  const { response } = await fetchWithSafeRedirects(trimmedUrl, {
    headers: { 'user-agent': TTS_USER_AGENT },
    maxRedirects: 3,
    timeoutMs: TTS_TIMEOUT_MS,
  });
  if (!response.ok) {
    response.body?.cancel?.().catch(() => {});
    throw new HttpError(502, `Subtitle upstream returned HTTP ${response.status}`, 'Bad Gateway');
  }
  const rawBuf = await readBufferWithLimit(response, MAX_DUB_VTT_BYTES);
  const decoded = decodeSubtitleBuffer(rawBuf, response.headers?.get?.('content-type') || '');
  return srtToWebVtt(decoded);
}

function inferGenderFromStoryBible(speakerName, storyBibleEntries = []) {
  const lowerSpk = String(speakerName || '').trim().toLowerCase();
  if (!lowerSpk || !Array.isArray(storyBibleEntries) || storyBibleEntries.length === 0) {
    return 'unknown';
  }
  for (const entry of storyBibleEntries) {
    const src = String(entry?.source || '').trim().toLowerCase();
    const tgt = String(entry?.target || '').trim().toLowerCase();
    const note = String(entry?.note || '').trim();
    if (!note) continue;
    if (lowerSpk === src || lowerSpk === tgt || (tgt && lowerSpk.includes(tgt))) {
      if (FEMALE_NOTE_RE.test(note)) return 'female';
      if (MALE_NOTE_RE.test(note)) return 'male';
    }
  }
  return 'unknown';
}

function formatSpeakerDisplayName(speakerId) {
  const clean = String(speakerId || '').trim();
  if (!clean) return '';
  const numMatch = clean.match(/^spk_(\d+)$/i);
  if (numMatch) {
    return `Nhân vật ${numMatch[1]}`;
  }
  return clean;
}

function getVoicePoolForProfile(gender, pitchBand) {
  if (gender === 'male') {
    if (pitchBand === 'deep') {
      return ['male', 'male_narrator', 'male_action', 'male_youth'];
    }
    if (pitchBand === 'high') {
      return ['male_youth', 'male_action', 'male', 'male_narrator'];
    }
    return ['male_youth', 'male', 'male_narrator', 'male_action'];
  }
  if (gender === 'female') {
    if (pitchBand === 'high') {
      return ['female', 'narrator', 'female_story', 'female_gentle'];
    }
    if (pitchBand === 'deep') {
      return ['female_gentle', 'female_story', 'female', 'narrator'];
    }
    return ['female', 'female_gentle', 'female_story', 'narrator'];
  }
  if (pitchBand === 'deep') {
    return ['male', 'male_narrator', 'female_gentle', 'male_action', 'female', 'male_youth', 'female_story', 'narrator'];
  }
  if (pitchBand === 'high') {
    return ['female', 'female_gentle', 'male_youth', 'narrator', 'female_story', 'male', 'male_action', 'male_narrator'];
  }
  return ['female', 'male', 'female_gentle', 'male_youth', 'female_story', 'male_narrator', 'narrator', 'male_action'];
}

export function assignMultiSpeakerVoices(cues, options = {}) {
  if (!Array.isArray(cues) || cues.length === 0) {
    return Array.isArray(cues) ? cues : [];
  }
  const hasAnySpeakerMeta = cues.some(
    (cue) =>
      (typeof cue?.speaker === 'string' && cue.speaker.trim()) ||
      (typeof cue?.gender === 'string' && cue.gender.trim()) ||
      (typeof cue?.pitchBand === 'string' && cue.pitchBand.trim())
  );
  if (!hasAnySpeakerMeta) {
    return cues;
  }

  const storyBibleEntries = Array.isArray(options?.storyBibleEntries)
    ? options.storyBibleEntries
    : [];

  const speakerStats = new Map();
  let anonIdx = 0;

  for (const cue of cues) {
    const rawSpeaker = typeof cue?.speaker === 'string' ? cue.speaker.trim() : '';
    const rawGender = typeof cue?.gender === 'string' ? cue.gender.trim().toLowerCase() : '';
    const rawPitch = typeof cue?.pitchBand === 'string' ? cue.pitchBand.trim().toLowerCase() : '';
    if (!rawSpeaker && !rawGender && !rawPitch) {
      continue;
    }
    const key = rawSpeaker ? rawSpeaker.toLowerCase() : `__anon_${rawGender || 'u'}_${rawPitch || 'm'}`;
    if (!speakerStats.has(key)) {
      anonIdx += 1;
      const canonicalSpeaker = rawSpeaker || `spk_${anonIdx}`;
      speakerStats.set(key, {
        speaker: canonicalSpeaker,
        speakerName: formatSpeakerDisplayName(canonicalSpeaker),
        genderCounts: { male: 0, female: 0, unknown: 0 },
        pitchCounts: { deep: 0, mid: 0, high: 0 },
      });
    }
    const rec = speakerStats.get(key);
    if (rawGender === 'male' || rawGender === 'female') {
      rec.genderCounts[rawGender] += 1;
    } else {
      rec.genderCounts.unknown += 1;
    }
    if (rawPitch === 'deep' || rawPitch === 'mid' || rawPitch === 'high') {
      rec.pitchCounts[rawPitch] += 1;
    }
  }

  const usedVoices = new Set();
  const assignments = new Map();
  let poolCursor = 0;

  for (const [key, rec] of speakerStats.entries()) {
    let resolvedGender = 'unknown';
    if (rec.genderCounts.male > rec.genderCounts.female && rec.genderCounts.male > 0) {
      resolvedGender = 'male';
    } else if (rec.genderCounts.female > rec.genderCounts.male && rec.genderCounts.female > 0) {
      resolvedGender = 'female';
    } else {
      resolvedGender = inferGenderFromStoryBible(rec.speaker, storyBibleEntries);
    }

    let dominantPitch = 'mid';
    if (rec.pitchCounts.deep >= rec.pitchCounts.mid && rec.pitchCounts.deep > rec.pitchCounts.high && rec.pitchCounts.deep > 0) {
      dominantPitch = 'deep';
    } else if (rec.pitchCounts.high > rec.pitchCounts.mid && rec.pitchCounts.high >= rec.pitchCounts.deep && rec.pitchCounts.high > 0) {
      dominantPitch = 'high';
    }

    if (resolvedGender === 'unknown') {
      if (dominantPitch === 'deep' && rec.pitchCounts.deep > 0) {
        resolvedGender = 'male';
      } else if (dominantPitch === 'high' && rec.pitchCounts.high > 0) {
        resolvedGender = 'female';
      }
    }

    const pool = getVoicePoolForProfile(resolvedGender, dominantPitch);
    let chosenVoice = pool.find((voiceId) => !usedVoices.has(voiceId));
    if (!chosenVoice) {
      chosenVoice = pool[poolCursor % pool.length];
    }
    usedVoices.add(chosenVoice);
    poolCursor += 1;

    assignments.set(key, {
      speaker: rec.speaker,
      speakerName: rec.speakerName,
      gender: resolvedGender,
      suggestedVoice: chosenVoice,
    });
  }

  return cues.map((cue) => {
    const rawSpeaker = typeof cue?.speaker === 'string' ? cue.speaker.trim() : '';
    const rawGender = typeof cue?.gender === 'string' ? cue.gender.trim().toLowerCase() : '';
    const rawPitch = typeof cue?.pitchBand === 'string' ? cue.pitchBand.trim().toLowerCase() : '';
    if (!rawSpeaker && !rawGender && !rawPitch) {
      return cue;
    }
    const key = rawSpeaker ? rawSpeaker.toLowerCase() : `__anon_${rawGender || 'u'}_${rawPitch || 'm'}`;
    const assigned = assignments.get(key);
    if (!assigned) {
      return cue;
    }
    return {
      ...cue,
      speaker: assigned.speaker,
      speakerName: assigned.speakerName,
      gender: assigned.gender,
      suggestedVoice: assigned.suggestedVoice,
    };
  });
}

export function warmupVoices(voiceIds = []) {
  if (!Array.isArray(voiceIds) || voiceIds.length === 0) {
    return [];
  }
  if (!env.ttsNeuralEnabled || customNeuralSynthesizer !== null) {
    return [];
  }
  const isTestRunner =
    process.env.NODE_ENV === 'test' ||
    process.execArgv.includes('--test') ||
    Boolean(process.env.NODE_TEST_CONTEXT);
  if (isTestRunner && customNeuralWorkerSpawner === null && !neuralWorkerProc) {
    return [];
  }

  const modelKeys = [];
  const seen = new Set();
  for (const voiceId of voiceIds) {
    const profile = resolveAiDubVoice(voiceId);
    const key = profile?.modelKey;
    if (key && !seen.has(key)) {
      seen.add(key);
      modelKeys.push(key);
    }
  }
  if (modelKeys.length === 0) {
    return [];
  }

  try {
    const proc = ensureNeuralTtsWorker();
    for (const modelKey of modelKeys) {
      if (modelKey === 'cake_v3') continue;
      sendWorkerControl(proc, { type: 'warmup', modelKey });
    }
  } catch {
    return [];
  }
  return modelKeys;
}

function scheduleMultiSpeakerVoiceWarmup(routedCues) {
  if (!Array.isArray(routedCues) || routedCues.length === 0) {
    return;
  }
  const assignedVoices = new Set();
  for (const cue of routedCues) {
    if (typeof cue?.suggestedVoice === 'string' && cue.suggestedVoice.trim()) {
      assignedVoices.add(cue.suggestedVoice.trim());
    }
  }
  if (assignedVoices.size === 0) {
    return;
  }
  const voiceList = Array.from(assignedVoices);
  setImmediate(() => {
    try {
      warmupVoices(voiceList);
    } catch {
      // Non-fatal background voice pre-warming
    }
  });
}

export async function loadAiDubCues({
  vttUrl,
  vttText,
  translateToVi = false,
  context = null,
  progressive = false,
  startSeconds = 0,
  apiPublicUrl = 'http://localhost:4000',
  ownerKey = null,
} = {}) {
  let alreadyTranslated = false;
  if (translateToVi && typeof vttUrl === 'string' && vttUrl.trim()) {
    try {
      const trimmed = vttUrl.trim();
      const parsed = trimmed.startsWith('/') ? new URL(trimmed, 'http://localhost') : new URL(trimmed);
      if (parsed.pathname.endsWith('/v1/playback/subtitles/vtt')) {
        const token = parsed.searchParams.get('token');
        if (token && verifySubtitleProxyToken(token)?.translateTo === 'vi') {
          alreadyTranslated = true;
        }
      }
    } catch {
      // Surface URL or token errors via resolveCueSourceVtt
    }
  }

  const rawVtt = await resolveCueSourceVtt({ vttUrl, vttText });
  const cues = parseWebVttCues(rawVtt);
  if (cues.length === 0) {
    return { cues: [], totalCues: 0 };
  }

  const titleSlug =
    typeof context?.titleSlug === 'string' && context.titleSlug.trim() ? context.titleSlug.trim() : '';
  const storyBibleEntries = titleSlug
    ? (await loadUserStoryBibleGlossary(titleSlug).catch(() => null))?.entries || []
    : [];

  if (!translateToVi || alreadyTranslated) {
    const routed = assignMultiSpeakerVoices(cues, { storyBibleEntries });
    scheduleMultiSpeakerVoiceWarmup(routed);
    return { cues: routed, totalCues: routed.length };
  }

  if (progressive && cues.length > PROGRESSIVE_DUB_THRESHOLD) {
    const preRoutedCues = assignMultiSpeakerVoices(cues, { storyBibleEntries });
    const sourceCacheKey = crypto
      .createHash('sha1')
      .update(
        typeof vttUrl === 'string' && vttUrl.trim()
          ? `aidub:url:${vttUrl.trim()}`
          : `aidub:txt:${rawVtt}`
      )
      .digest('hex')
      .slice(0, 24);
    const res = await startProgressiveTranslationJob({
      cues: preRoutedCues,
      context: context && typeof context === 'object' ? context : {},
      apiPublicUrl,
      startSeconds,
      sourceCacheKey,
      ownerKey,
    });
    const routed = assignMultiSpeakerVoices(res.cues, { storyBibleEntries });
    scheduleMultiSpeakerVoiceWarmup(routed);
    return {
      cues: routed,
      totalCues: res.cueCount,
      track: res.track,
      progressiveJob: res.progressiveJob,
    };
  }

  const capped = cues.slice(0, MAX_DUB_CUES);
  const translated = await translateTextsToVietnamese(
    capped.map((cue) => cue.text),
    context && typeof context === 'object' ? context : {}
  );
  const out = capped.map((cue, idx) => ({
    ...cue,
    text: translated[idx] || cue.text,
  }));
  const routed = assignMultiSpeakerVoices(out, { storyBibleEntries });
  scheduleMultiSpeakerVoiceWarmup(routed);
  return { cues: routed, totalCues: routed.length };
}

export function clearAiDubCaches() {
  ttsAudioCache.clear();
  inFlightTts.clear();
  googleTtsCooldownUntilMs = 0;
  googleTts429Streak = 0;
  ttsDiskWritesSincePrune = 0;
  lastTtsDiskPruneAtMs = 0;
}

export function _setNeuralTtsSynthesizerForTests(fn) {
  customNeuralSynthesizer = typeof fn === 'function' ? fn : null;
}

export function _setNeuralWorkerSpawnerForTests(fn) {
  customNeuralWorkerSpawner = typeof fn === 'function' ? fn : null;
  shutdownNeuralTtsWorker();
}
