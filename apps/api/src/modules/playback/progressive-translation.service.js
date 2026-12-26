import crypto from 'node:crypto';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { VI_DIACRITIC_RE } from '../../integrations/metadata/title-translation.service.js';
import { deterministicUuid } from '../../integrations/video-provider/provider-utils.js';
import {
  applyUserGlossaryToStoryBible,
  loadUserStoryBibleGlossary,
} from './story-bible-store.service.js';
import { createEpisodeStoryBible } from './subtitle-context-translator.js';
import {
  MAX_TRANSLATE_CUES,
  buildProgressiveWindowOrder,
  compactSubtitleContext,
  loadSubtitleCuesFromInput,
  serializeWebVttCues,
  storeCustomVtt,
  translateTextsToVietnamese,
} from './subtitle.service.js';

export const MAX_STORED_JOBS = 120;
export const IDLE_POLL_TIMEOUT_MS = 120 * 1000;
const PROGRESSIVE_SYNC_THRESHOLD = 80;
const PROGRESSIVE_CHUNK_SIZE = 90;

const DEFAULT_ASR_ERROR_VI =
  'Không thể khởi chạy bộ nhận diện lời thoại tự động lúc này. Vui lòng thử lại sau.';
export const ASR_STAGE_LABELS = Object.freeze({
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

export const jobsById = new Map();
export const jobsByKey = new Map();

let jobTerminatorFn = () => {};
let diskCachePersistFn = () => {};

export function registerJobLifecycleHooks({ onTerminate, onPersist } = {}) {
  if (typeof onTerminate === 'function') {
    jobTerminatorFn = onTerminate;
  }
  if (typeof onPersist === 'function') {
    diskCachePersistFn = onPersist;
  }
}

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

export function resolveJobStage(job) {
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

export function copyOptionalSpeakerMeta(target, source) {
  if (typeof source?.speaker === 'string' && source.speaker.trim()) {
    target.speaker = source.speaker.trim();
  }
  if (typeof source?.speakerName === 'string' && source.speakerName.trim()) {
    target.speakerName = source.speakerName.trim();
  }
  if (typeof source?.gender === 'string' && source.gender.trim()) {
    target.gender = source.gender.trim();
  }
  if (typeof source?.pitchBand === 'string' && source.pitchBand.trim()) {
    target.pitchBand = source.pitchBand.trim();
  }
  if (typeof source?.suggestedVoice === 'string' && source.suggestedVoice.trim()) {
    target.suggestedVoice = source.suggestedVoice.trim();
  }
  return target;
}

export function stripInternalCueFields(cues) {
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

export function mergeRanges(ranges, startSec, endSec) {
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

export function isTimeCovered(ranges, sec) {
  if (!Array.isArray(ranges) || ranges.length === 0) return false;
  const t = Number(sec) || 0;
  return ranges.some(([s, e]) => t >= s - 0.5 && t <= e + 0.5);
}

export function totalCoveredSeconds(ranges) {
  if (!Array.isArray(ranges) || ranges.length === 0) return 0;
  return ranges.reduce((sum, [s, e]) => sum + Math.max(0, e - s), 0);
}

export function isJobFullyCovered(job) {
  const dur = Number(job?.durationSeconds || 0);
  if (dur <= 0) return false;
  const parsedMax = Number(env.asrMaxDurationSeconds);
  const maxDur = Number.isFinite(parsedMax) && parsedMax > 0 ? parsedMax : 21600;
  const effectiveDur = maxDur > 0 ? Math.min(dur, maxDur) : dur;
  return totalCoveredSeconds(job.coveredRanges) >= Math.max(0, effectiveDur - 10);
}

export function markJobInterruptedStatus(job, idleErrorMessage) {
  if (isJobFullyCovered(job) && job.cues.length > 0) {
    job.status = 'completed';
    job.stage = 'completed';
    job.error = null;
    void diskCachePersistFn(job);
  } else if (job.cues.length > 0 || job.coveredRanges.length > 0) {
    job.status = 'paused';
    job.error = null;
    if (job.cues.length > 0) {
      void diskCachePersistFn(job);
    }
  } else {
    job.status = 'error';
    job.error = idleErrorMessage;
  }
}

export function resetJobIdleTimer(job) {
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
      jobTerminatorFn(job);
    }
  }, IDLE_POLL_TIMEOUT_MS);
  job.idleTimer.unref?.();
}

export function evictOldestJobsIfNeeded() {
  while (jobsById.size >= MAX_STORED_JOBS) {
    const oldestKey = jobsById.keys().next().value;
    if (!oldestKey) break;
    const old = jobsById.get(oldestKey);
    if (old) {
      jobTerminatorFn(old);
      jobsByKey.delete(old.jobKey);
    }
    jobsById.delete(oldestKey);
  }
}

export function formatJobSnapshot(job, { sinceRevision = null } = {}) {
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
    _userGlossaryApplied: true,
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
              _userGlossaryApplied: true,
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
  const { sourceText, cues } = await loadSubtitleCuesFromInput({ url, content });
  const mergedCtx = compactSubtitleContext({
    ...(titleSlug ? { titleSlug } : {}),
    ...(context && typeof context === 'object' ? context : {}),
  });
  const sourceCacheKey = crypto
    .createHash('sha1')
    .update(
      typeof url === 'string' && url.trim()
        ? `vietsub:url:${url.trim()}`
        : `vietsub:txt:${sourceText}`
    )
    .digest('hex')
    .slice(0, 24);
  return startProgressiveTranslationJob({
    cues,
    context: mergedCtx || {},
    label,
    apiPublicUrl,
    startSeconds,
    sourceCacheKey,
    ownerKey,
  });
}
