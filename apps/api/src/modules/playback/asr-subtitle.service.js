import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';
import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { sanitizeUpstreamHeaders } from '../../integrations/video-provider/external-hls.provider.js';
import {
  getCachedTitleMeta,
  resolveAnyLiveEpisodeByIdAsync,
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

function formatJobSnapshot(job, { sinceRevision = null } = {}) {
  const base = String(job.apiPublicUrl || 'http://localhost:4000').replace(/\/+$/, '');
  const hasCues = job.cues.length > 0;
  const parsedSince =
    sinceRevision !== null && sinceRevision !== undefined && sinceRevision !== ''
      ? Number(sinceRevision)
      : null;
  const cuesUnchanged =
    Number.isFinite(parsedSince) && parsedSince >= 0 && parsedSince >= job.revision;

  const snapshot = {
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
  };

  if (cuesUnchanged) {
    snapshot.cuesUnchanged = true;
  } else {
    snapshot.cues = job.cues;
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

async function settleBriefly(queuePromise, maxWaitMs = 250) {
  let timer = null;
  await Promise.race([
    queuePromise,
    new Promise((resolve) => {
      timer = setTimeout(resolve, maxWaitMs);
      timer.unref?.();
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
    model: env.asrWhisperModel || 'base',
    device: env.asrDevice || 'auto',
    computeType: env.asrComputeType || 'int8',
    beamSize: Math.max(1, Number(env.asrBeamSize || 1) || 1),
    lockedLanguage: job.language && job.language !== 'und' ? job.language : null,
    firstWindowSeconds: FIRST_WINDOW_SECONDS,
    windowSeconds: SUBSEQUENT_WINDOW_SECONDS,
    maxDurationSeconds: Number(env.asrMaxDurationSeconds || 5400),
  };
}

export async function startAutoSubtitleJob({
  episodeId,
  sourceId = null,
  startSeconds = 0,
  apiPublicUrl = env.apiPublicUrl || 'http://localhost:4000',
  titleSlug = null,
  context = null,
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
  const jobKey = `${episodeId.trim()}::${resolved.streamUrl}`;
  const existing = jobsByKey.get(jobKey);

  if (existing && existing.status !== 'error') {
    existing.filmContext = { ...existing.filmContext, ...resolved.filmContext };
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

    // Retarget existing paused or uncovered job from safeStart while keeping prior cues/ranges
    terminateJobProcess(existing);
    await settleBriefly(existing.queue, 250);
    ensureWorkerSlot();
    existing.apiPublicUrl = apiPublicUrl || existing.apiPublicUrl;
    existing.status = existing.cues.length > 0 ? 'ready' : 'processing';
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
    wireJobWorker(existing, retargetConfig);

    await new Promise((resolve) => {
      const t = setTimeout(resolve, 120);
      t.unref?.();
    });
    await settleBriefly(existing.queue, 250);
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
    cancelledByClient: false,
  };

  jobsById.set(jobId, job);
  jobsByKey.set(jobKey, job);

  const configPayload = buildWorkerConfig({
    resolved,
    job,
    safeStart,
    skipRanges: [],
  });

  wireJobWorker(job, configPayload);

  await new Promise((resolve) => {
    const t = setTimeout(resolve, 120);
    t.unref?.();
  });
  await settleBriefly(job.queue, 250);

  return formatJobSnapshot(job);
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

export function cancelAutoSubtitleJob(jobId) {
  const cleanId = String(jobId || '').trim();
  const job = jobsById.get(cleanId);
  if (!job) {
    return { cancelled: false };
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
  for (const job of jobsById.values()) {
    terminateJobProcess(job);
  }
  jobsById.clear();
  jobsByKey.clear();
}

export function _setAsrWorkerFactoryForTests(factory) {
  customWorkerFactory = typeof factory === 'function' ? factory : null;
}
