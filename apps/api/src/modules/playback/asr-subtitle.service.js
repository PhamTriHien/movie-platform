import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';
import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import {
  getCachedTitleMeta,
  resolveAnyLiveEpisodeById,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { deterministicUuid } from '../../integrations/video-provider/provider-utils.js';
import {
  serializeWebVttCues,
  storeCustomVtt,
  translateTextsToVietnamese,
} from './subtitle.service.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ASR_SCRIPT_PATH = path.resolve(__dirname, '../../../scripts/asr_transcribe.py');

const MAX_CONCURRENT_WORKERS = 2;
const MAX_STORED_JOBS = 120;
const IDLE_POLL_TIMEOUT_MS = 120 * 1000;
const FIRST_WINDOW_SECONDS = 16;
const SUBSEQUENT_WINDOW_SECONDS = 45;

const jobsById = new Map();
const jobsByKey = new Map();
let customWorkerFactory = null;
let exitHookRegistered = false;

function registerExitCleanup() {
  if (exitHookRegistered) return;
  exitHookRegistered = true;
  process.once('exit', () => {
    for (const job of jobsById.values()) {
      terminateJobProcess(job);
    }
  });
}

function terminateJobProcess(job) {
  if (job?.idleTimer) {
    clearTimeout(job.idleTimer);
    job.idleTimer = null;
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
  const maxDur = Number(env.asrMaxDurationSeconds || 5400);
  const effectiveDur = maxDur > 0 ? Math.min(dur, maxDur) : dur;
  return totalCoveredSeconds(job.coveredRanges) >= Math.max(0, effectiveDur - 10);
}

function markJobInterruptedStatus(job, idleErrorMessage) {
  if (isJobFullyCovered(job) && job.cues.length > 0) {
    job.status = 'completed';
    job.error = null;
  } else if (job.cues.length > 0 || job.coveredRanges.length > 0) {
    job.status = 'paused';
    job.error = null;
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
  if (!job.process || job.status === 'completed' || job.status === 'error' || job.status === 'paused') {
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
    if (job.process && (job.status === 'processing' || job.status === 'ready')) {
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
  if (victim) {
    victim.cancelledByCapacity = true;
    markJobInterruptedStatus(victim, 'Tiến trình tạo phụ đề nhường tài nguyên cho yêu cầu mới hơn.');
    terminateJobProcess(victim);
  }
}

function resolveEpisodeStream({ episodeId, sourceId }) {
  const liveEpisode = resolveAnyLiveEpisodeById(episodeId);
  if (!liveEpisode) {
    throw new HttpError(404, 'Episode not found');
  }

  const rawSources =
    Array.isArray(liveEpisode.sources) && liveEpisode.sources.length > 0
      ? liveEpisode.sources
      : [
          {
            id: episodeId,
            streamType: liveEpisode.streamType || 'hls',
            manifestUrl: liveEpisode.manifestUrl,
            isDefault: true,
          },
        ];

  const cleanSourceId =
    typeof sourceId === 'string' && sourceId.trim() ? sourceId.trim() : null;
  let picked = cleanSourceId
    ? rawSources.find((src) => src.id === cleanSourceId)
    : null;
  if (!picked || String(picked.streamType || '').toLowerCase() === 'embed') {
    picked =
      rawSources.find((src) => {
        const t = String(src.streamType || '').toLowerCase();
        return (t === 'hls' || t === 'mp4') && typeof src.manifestUrl === 'string' && src.manifestUrl.trim();
      }) || picked || rawSources[0];
  }

  const streamType = String(picked?.streamType || liveEpisode.streamType || '').toLowerCase();
  const streamUrl = String(picked?.manifestUrl || liveEpisode.manifestUrl || '').trim();

  if (streamType === 'embed' || !streamUrl) {
    throw new HttpError(
      422,
      'Nguồn phát hiện tại là trình phát nhúng, không thể trích xuất âm thanh trực tiếp.',
      'Unprocessable Entity'
    );
  }

  const cachedMeta = liveEpisode.titleSlug ? getCachedTitleMeta(liveEpisode.titleSlug) : null;
  const filmContext = {
    title: liveEpisode.titleName || cachedMeta?.title || '',
    originalTitle: cachedMeta?.originalTitle || '',
    synopsis: liveEpisode.synopsis || cachedMeta?.synopsis || '',
    countryName: cachedMeta?.countryName || '',
    genres: Array.isArray(cachedMeta?.genres) ? cachedMeta.genres : [],
    titleSlug: liveEpisode.titleSlug || '',
  };

  return {
    streamUrl,
    streamType: streamType === 'mp4' ? 'mp4' : 'hls',
    headers: liveEpisode.headers || {},
    durationSeconds: Number(liveEpisode.durationSeconds || 0),
    filmContext,
  };
}

function mergeSortedCues(existingCues, incomingCues) {
  const combined = [...existingCues, ...incomingCues]
    .filter((cue) => cue && typeof cue.text === 'string' && cue.text.trim())
    .sort((a, b) => a.startSeconds - b.startSeconds);

  const deduped = [];
  for (const cue of combined) {
    const cleanText = cue.text.replace(/\s+/g, ' ').trim();
    const normText = cleanText.toLowerCase();
    const prev = deduped[deduped.length - 1];
    if (
      prev &&
      prev.text.toLowerCase() === normText &&
      Number(cue.startSeconds) <= prev.endSeconds + 1.0
    ) {
      const prevDur = prev.endSeconds - prev.startSeconds;
      const cueDur = Number(cue.endSeconds) - Number(cue.startSeconds);
      if (prevDur > cueDur + 5.0 && cueDur >= 0.4) {
        prev.startSeconds = Number(cue.startSeconds);
        prev.endSeconds = Number(cue.endSeconds);
      } else {
        prev.endSeconds = Math.max(prev.endSeconds, Number(cue.endSeconds));
      }
      continue;
    }
    deduped.push({
      index: deduped.length,
      startSeconds: Number(cue.startSeconds),
      endSeconds: Number(cue.endSeconds),
      text: cleanText,
    });
  }

  return deduped;
}

function formatJobSnapshot(job) {
  const base = String(job.apiPublicUrl || 'http://localhost:4000').replace(/\/+$/, '');
  const hasCues = job.cues.length > 0;
  return {
    jobId: job.jobId,
    status: job.status,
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
          label: 'Tiếng Việt (AI tự động)',
          format: 'vtt',
          url: `${base}/v1/playback/subtitles/cached/${job.cacheId}.vtt?rev=${job.revision}`,
          isDefault: true,
        }
      : null,
    cues: job.cues,
  };
}

function spawnDefaultWorker() {
  const pythonBin = env.asrPythonBin || 'python';
  return spawn(pythonBin, [ASR_SCRIPT_PATH], {
    stdio: ['pipe', 'pipe', 'pipe'],
    windowsHide: true,
  });
}

function wireJobWorker(job, configPayload) {
  registerExitCleanup();
  const workerSeq = (job.workerSeq || 0) + 1;
  job.workerSeq = workerSeq;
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

  const enqueue = (fn) => {
    job.queue = job.queue.then(fn).catch((err) => {
      if (workerSeq !== job.workerSeq) return;
      if (job.status === 'processing' && job.cues.length === 0) {
        job.status = 'error';
        job.error = err?.message || 'Lỗi xử lý phụ đề AI';
      }
      terminateJobProcess(job);
    });
  };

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

      enqueue(async () => {
        if (workerSeq !== job.workerSeq || job.cancelledByCapacity || job.cancelledByIdle) return;

        if (event.type === 'batch') {
          if (typeof event.language === 'string' && event.language.trim() && event.language !== 'und') {
            job.language = event.language.trim();
          }
          if (Number(event.duration) > 0) {
            job.durationSeconds = Number(event.duration);
          }
          const prevCoveredRanges = job.coveredRanges;
          if (Number.isFinite(Number(event.windowStart)) && Number.isFinite(Number(event.windowEnd))) {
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

          if (rawSegs.length > 0) {
            const rawTexts = rawSegs.map((seg) => seg.text.trim());
            let finalTexts = rawTexts;
            if (job.language !== 'vi') {
              const translationContext = {
                ...(job.filmContext || {}),
                sourceLanguage: job.language,
                previousLines: job.previousTranslatedLines || [],
              };
              for (let attempt = 0; attempt < 2; attempt += 1) {
                try {
                  finalTexts = await translateTextsToVietnamese(rawTexts, translationContext);
                  break;
                } catch {
                  if (attempt === 0) {
                    await new Promise((resolve) => setTimeout(resolve, 400));
                  } else {
                    finalTexts = rawTexts;
                  }
                }
              }
              job.previousTranslatedLines = finalTexts.slice(-4);
            }

            const translatedCues = rawSegs.map((seg, idx) => ({
              startSeconds: Number(seg.start),
              endSeconds: Number(seg.end),
              text: (finalTexts[idx] || seg.text).trim(),
            }));

            job.cues = mergeSortedCues(job.cues, translatedCues);
            const vtt = serializeWebVttCues(job.cues);
            storeCustomVtt(job.cacheId, vtt);
            job.revision += 1;
            if (job.status === 'processing') {
              job.status = 'ready';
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
          if (job.cues.length > 0) {
            job.status = 'completed';
            job.error = null;
          } else {
            job.status = 'error';
            job.error = 'Không phát hiện được lời thoại rõ ràng trong luồng video.';
          }
          terminateJobProcess(job);
        } else if (event.type === 'error') {
          markJobInterruptedStatus(
            job,
            String(event.message || 'Không thể nhận diện âm thanh video').slice(0, 240)
          );
          terminateJobProcess(job);
        }
      });
    });
  }

  proc.on('error', (err) => {
    enqueue(async () => {
      if (workerSeq !== job.workerSeq) return;
      markJobInterruptedStatus(
        job,
        `Không thể khởi chạy bộ nhận diện giọng nói: ${err?.message || 'spawn error'}`.slice(0, 240)
      );
      terminateJobProcess(job);
    });
  });

  proc.on('close', (code) => {
    enqueue(async () => {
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
        markJobInterruptedStatus(
          job,
          `Không thể tạo phụ đề AI từ âm thanh (${detail})`.slice(0, 240)
        );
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

export async function startAutoSubtitleJob({
  episodeId,
  sourceId = null,
  startSeconds = 0,
  apiPublicUrl = env.apiPublicUrl || 'http://localhost:4000',
} = {}) {
  if (!episodeId || typeof episodeId !== 'string') {
    throw new HttpError(400, 'episodeId is required');
  }

  const resolved = resolveEpisodeStream({ episodeId: episodeId.trim(), sourceId });
  await assertSafeExternalUrl(resolved.streamUrl);

  const safeStart = Math.max(0, Number(startSeconds) || 0);
  const jobKey = `${episodeId.trim()}::${resolved.streamUrl}`;
  const existing = jobsByKey.get(jobKey);

  if (existing && existing.status !== 'error') {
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
      await existing.queue;
      return formatJobSnapshot(existing);
    }

    // Retarget existing paused or uncovered job from safeStart while keeping prior cues/ranges
    terminateJobProcess(existing);
    await existing.queue;
    ensureWorkerSlot();
    existing.apiPublicUrl = apiPublicUrl || existing.apiPublicUrl;
    existing.status = existing.cues.length > 0 ? 'ready' : 'processing';
    existing.activeCursorSeconds = safeStart;
    existing.lastPolledAtMs = Date.now();
    existing.cancelledByIdle = false;
    existing.cancelledByCapacity = false;
    existing.error = null;

    const retargetConfig = {
      streamUrl: resolved.streamUrl,
      streamType: resolved.streamType,
      headers: resolved.headers,
      startSeconds: safeStart,
      skipRanges: existing.coveredRanges,
      titleHint: existing.filmContext?.title || '',
      model: env.asrWhisperModel || 'small',
      firstWindowSeconds: FIRST_WINDOW_SECONDS,
      windowSeconds: SUBSEQUENT_WINDOW_SECONDS,
      maxDurationSeconds: Number(env.asrMaxDurationSeconds || 5400),
    };
    wireJobWorker(existing, retargetConfig);

    await new Promise((resolve) => {
      const t = setTimeout(resolve, 120);
      t.unref?.();
    });
    await existing.queue;
    return formatJobSnapshot(existing);
  }

  ensureWorkerSlot();
  evictOldestJobsIfNeeded();

  const jobId = crypto.randomUUID();
  const cacheId = crypto.randomUUID();
  const job = {
    jobId,
    jobKey,
    episodeId: episodeId.trim(),
    cacheId,
    trackId: deterministicUuid(`asr-sub:${cacheId}`),
    apiPublicUrl: apiPublicUrl || env.apiPublicUrl || 'http://localhost:4000',
    status: 'processing',
    language: 'und',
    revision: 0,
    processedSeconds: 0,
    durationSeconds: resolved.durationSeconds,
    filmContext: resolved.filmContext || {},
    previousTranslatedLines: [],
    activeCursorSeconds: safeStart,
    coveredRanges: [],
    error: null,
    cues: [],
    lastPolledAtMs: Date.now(),
    idleTimer: null,
    process: null,
    queue: Promise.resolve(),
    cancelledByIdle: false,
    cancelledByCapacity: false,
  };

  jobsById.set(jobId, job);
  jobsByKey.set(jobKey, job);

  const configPayload = {
    streamUrl: resolved.streamUrl,
    streamType: resolved.streamType,
    headers: resolved.headers,
    startSeconds: safeStart,
    skipRanges: [],
    titleHint: job.filmContext?.title || '',
    model: env.asrWhisperModel || 'small',
    firstWindowSeconds: FIRST_WINDOW_SECONDS,
    windowSeconds: SUBSEQUENT_WINDOW_SECONDS,
    maxDurationSeconds: Number(env.asrMaxDurationSeconds || 5400),
  };

  wireJobWorker(job, configPayload);

  await new Promise((resolve) => {
    const t = setTimeout(resolve, 120);
    t.unref?.();
  });
  await job.queue;

  return formatJobSnapshot(job);
}

export async function getAutoSubtitleJobStatus(jobId) {
  const cleanId = String(jobId || '').trim();
  const job = jobsById.get(cleanId);
  if (!job) {
    throw new HttpError(404, 'Subtitle generation job not found');
  }
  job.lastPolledAtMs = Date.now();
  resetJobIdleTimer(job);
  await job.queue;
  return formatJobSnapshot(job);
}

export function clearAsrSubtitleJobs() {
  for (const job of jobsById.values()) {
    terminateJobProcess(job);
  }
  jobsById.clear();
  jobsByKey.clear();
}

export function _setAsrWorkerFactoryForTests(factory) {
  customWorkerFactory = typeof factory === 'function' ? factory : null;
}
