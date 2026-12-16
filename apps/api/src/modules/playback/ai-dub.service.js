import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';
import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import { createTtlCache } from '../../integrations/video-provider/provider-utils.js';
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
const TTS_TIMEOUT_MS = 7000;
const MAX_TTS_TEXT_LENGTH = 500;
const MAX_TTS_INPUT_LENGTH = 1000;
const MAX_DUB_CUES = 6000;
const TTS_CHUNK_MAX_CHARS = 180;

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
    speedBias: 1.1,
  },
};

const ttsAudioCache = createTtlCache(500);
const inFlightTts = new Map();
let neuralWorkerProc = null;
const pendingNeuralRequests = new Map();
let customNeuralSynthesizer = null;
let exitHookRegistered = false;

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
    entry.reject(new Error(reason));
    pendingNeuralRequests.delete(reqId);
  }
}

export function shutdownNeuralTtsWorker() {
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
  const proc = spawn(pythonBin, [EDGE_TTS_WORKER_PATH], {
    stdio: ['pipe', 'pipe', 'pipe'],
    windowsHide: true,
    env: {
      ...process.env,
      TTS_MODEL_DIR: path.join(env.dataDir, 'tts-models'),
    },
  });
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

  if (proc.stderr) {
    proc.stderr.resume();
    proc.stderr.on('data', () => {});
  }

  proc.on('error', (err) => {
    if (neuralWorkerProc === proc) {
      neuralWorkerProc = null;
    }
    rejectAllPendingNeural(err?.message || 'Neural TTS worker error');
  });

  proc.on('close', (code) => {
    if (neuralWorkerProc === proc) {
      neuralWorkerProc = null;
    }
    rejectAllPendingNeural(`Neural TTS worker exited (${code ?? 'unknown'})`);
  });

  return proc;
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
}) {
  if (customNeuralSynthesizer) {
    const custom = await customNeuralSynthesizer({
      text,
      modelKey,
      speakerId,
      rate,
      maxDuration,
      noiseScale,
      noiseW,
      edgeVoice,
    });
    if (Buffer.isBuffer(custom)) {
      return { buffer: custom, engine: 'piper-neural', appliedRate: null, fitRate: null };
    }
    return custom;
  }
  const proc = ensureNeuralTtsWorker();
  const reqId = crypto.randomUUID();
  const timeoutMs = Math.max(2000, Number(env.ttsNeuralTimeoutMs || 18000) || 18000);
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pendingNeuralRequests.delete(reqId);
      reject(new Error('Neural TTS worker timeout'));
    }, timeoutMs);
    timer.unref?.();

    pendingNeuralRequests.set(reqId, { resolve, reject, timer });
    try {
      proc.stdin.write(
        `${JSON.stringify({
          id: reqId,
          text,
          modelKey,
          speakerId,
          rate,
          maxDuration,
          noiseScale,
          noiseW,
          edgeVoice,
        })}\n`
      );
    } catch (err) {
      clearTimeout(timer);
      pendingNeuralRequests.delete(reqId);
      reject(err);
    }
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

async function fetchTtsChunkAudio(chunk, lang = 'vi') {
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
      try {
        const response = await fetch(url, {
          headers: {
            'user-agent': TTS_USER_AGENT,
            accept: 'audio/mpeg, audio/*;q=0.9, */*;q=0.1',
          },
          signal: AbortSignal.timeout(TTS_TIMEOUT_MS),
        });
        if (!response.ok) {
          lastStatus = response.status;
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
          continue;
        }
        const arrayBuf = await response.arrayBuffer();
        if (arrayBuf.byteLength > 0) {
          return Buffer.from(arrayBuf);
        }
      } catch {
        sawRetryable = true;
      }
    }
    if (!sawRetryable || round === 1) {
      break;
    }
    await new Promise((resolve) => {
      const t = setTimeout(resolve, maxRetryDelayMs);
      t.unref?.();
    });
  }

  throw new HttpError(502, `Vietnamese AI speech service unavailable (${lastStatus})`, 'Bad Gateway');
}

export async function synthesizeVietnameseSpeech(
  rawText,
  { lang = 'vi', voice = 'female', rate = 1.0, maxDuration = null } = {}
) {
  const rawClean = cleanSpeechText(rawText);
  if (!rawClean) {
    throw new HttpError(400, 'text query parameter is required');
  }
  if (rawClean.length > MAX_TTS_INPUT_LENGTH) {
    throw new HttpError(400, `text exceeds ${MAX_TTS_INPUT_LENGTH} characters`);
  }
  const clean = truncateSpeechCue(rawClean, MAX_TTS_TEXT_LENGTH);

  const safeLang = /^[a-z]{2}(?:-[A-Z]{2})?$/i.test(String(lang || '')) ? String(lang) : 'vi';
  const voiceProfile = resolveAiDubVoice(voice);
  const numericRate = normalizeRate(rate);
  const normalizedMaxDur = normalizeMaxDuration(maxDuration);
  const ssmlRate = formatSsmlRate(numericRate);
  const maxDurKey = normalizedMaxDur !== null ? normalizedMaxDur.toFixed(2) : 'auto';
  const cacheKey = crypto
    .createHash('sha1')
    .update(`${safeLang}:${voiceProfile.id}:${ssmlRate}:${maxDurKey}:${clean}`)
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

  if (inFlightTts.has(cacheKey)) {
    const result = await inFlightTts.get(cacheKey);
    return { ...result, contentType: 'audio/mpeg' };
  }

  const task = (async () => {
    const canTryNeural =
      safeLang.toLowerCase().startsWith('vi') &&
      (Boolean(customNeuralSynthesizer) || env.ttsNeuralEnabled);

    if (canTryNeural) {
      try {
        const neuralResult = await synthesizeViaWorker({
          text: clean,
          modelKey: voiceProfile.modelKey,
          speakerId: voiceProfile.speakerId,
          rate: numericRate,
          maxDuration: normalizedMaxDur,
          noiseScale: voiceProfile.noiseScale,
          noiseW: voiceProfile.noiseW,
          edgeVoice: voiceProfile.edgeVoice,
        });
        const neuralBuffer = neuralResult?.buffer;
        if (Buffer.isBuffer(neuralBuffer) && neuralBuffer.byteLength > 0) {
          const appliedRate = neuralResult.appliedRate ?? numericRate;
          const entry = {
            buffer: neuralBuffer,
            engine: neuralResult.engine || 'piper-neural',
            appliedRate,
            fitRate: neuralResult.fitRate ?? appliedRate,
            voiceId: voiceProfile.id,
          };
          ttsAudioCache.set(cacheKey, entry, TTS_CACHE_TTL_MS);
          return entry;
        }
      } catch {
        // Fall through cleanly to Google Translate TTS chunks
      }
    }

    const chunks = splitTtsChunks(clean, TTS_CHUNK_MAX_CHARS);
    const buffers = [];
    for (const chunk of chunks) {
      buffers.push(await fetchTtsChunkAudio(chunk, safeLang));
    }
    const merged = Buffer.concat(buffers);
    const entry = {
      buffer: merged,
      engine: 'google-fallback',
      appliedRate: 1.0,
      fitRate: 1.0,
      voiceId: voiceProfile.id,
    };
    ttsAudioCache.set(cacheKey, entry, TTS_CACHE_TTL_MS);
    return entry;
  })().finally(() => {
    inFlightTts.delete(cacheKey);
  });

  inFlightTts.set(cacheKey, task);
  const entry = await task;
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

  const validated = await assertSafeExternalUrl(trimmedUrl);
  const response = await fetch(validated.toString(), {
    headers: { 'user-agent': TTS_USER_AGENT },
    signal: AbortSignal.timeout(TTS_TIMEOUT_MS),
  });
  if (!response.ok) {
    throw new HttpError(502, `Subtitle upstream returned HTTP ${response.status}`, 'Bad Gateway');
  }
  return srtToWebVtt(await response.text());
}

export async function loadAiDubCues({
  vttUrl,
  vttText,
  translateToVi = false,
  context = null,
} = {}) {
  const rawVtt = await resolveCueSourceVtt({ vttUrl, vttText });
  const cues = parseWebVttCues(rawVtt);
  if (cues.length === 0) {
    return { cues: [], totalCues: 0 };
  }

  if (!translateToVi) {
    return { cues, totalCues: cues.length };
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
  return { cues: out, totalCues: out.length };
}

export function clearAiDubCaches() {
  ttsAudioCache.clear();
  inFlightTts.clear();
}

export function _setNeuralTtsSynthesizerForTests(fn) {
  customNeuralSynthesizer = typeof fn === 'function' ? fn : null;
}
