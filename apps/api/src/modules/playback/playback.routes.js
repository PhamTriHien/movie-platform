import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { Router } from 'express';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { optionalAuth, requireAuth } from '../auth/supabase-auth.middleware.js';
import { loadAiDubCues, synthesizeVietnameseSpeech } from './ai-dub.service.js';
import {
  cancelAutoSubtitleJob,
  getAutoSubtitleJobStatus,
  startAutoSubtitleJob,
  startProgressiveVietsubFromInput,
} from './asr-subtitle.service.js';
import {
  createPlaybackSession,
  getLiveEpisodeSubtitles,
  listActivePlaybackSessions,
  prewarmEpisodePlayback,
  proxyHlsRequest,
  proxyWidevineLicenseRequest,
  releasePlaybackSession,
  renewPlaybackSession,
  serveSignedEmbedFrame,
} from './playback.service.js';
import {
  getSkipMarkers,
  normalizeSkipMarkerEpisodeNumber,
  normalizeSkipMarkerSlug,
  submitSkipMarkers,
} from './skip-markers.service.js';
import {
  getStoryBibleGlossary,
  saveStoryBibleGlossary,
} from './story-bible-store.service.js';
import {
  autoSyncSubtitles,
  convertWebVttToSrt,
  createCustomVietsubTrack,
  getCachedCustomVtt,
  serveSignedSubtitleVtt,
  shiftWebVttText,
} from './subtitle.service.js';
import {
  getTrickplayStatus,
  resolveTrickplayAsset,
  startTrickplayJob,
  validateTrickplayCacheId,
  validateTrickplaySheetIndex,
} from './trickplay.service.js';

export const playbackRouter = Router();

export function resolveRequestPublicUrl(req) {
  if (env.hasExplicitApiPublicUrl) {
    return env.apiPublicUrl;
  }
  if (!req) {
    return env.apiPublicUrl;
  }
  const rawProto =
    typeof req.get === 'function'
      ? req.get('x-forwarded-proto')
      : req.headers?.['x-forwarded-proto'];
  const protoCandidate = String(rawProto || req.protocol || 'http')
    .split(',')[0]
    .trim()
    .toLowerCase();
  const proto = protoCandidate === 'https' || protoCandidate === 'http' ? protoCandidate : 'http';

  const rawHost = typeof req.get === 'function' ? req.get('host') : req.headers?.host;
  const cleanHost = typeof rawHost === 'string' ? rawHost.trim() : '';
  if (!cleanHost || /[\s/\\@?#]/.test(cleanHost)) {
    return env.apiPublicUrl;
  }

  try {
    const parsed = new URL(`${proto}://${cleanHost}`);
    if (
      (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') ||
      !parsed.hostname ||
      parsed.username ||
      parsed.password ||
      parsed.pathname !== '/' ||
      parsed.search ||
      parsed.hash
    ) {
      return env.apiPublicUrl;
    }
    return parsed.origin;
  } catch {
    return env.apiPublicUrl;
  }
}

function resolveSubtitleJobOwnerKey(req) {
  return req.user?.id || req.ip || 'anon';
}

function parseSubtitleContextFromQuery(query = {}) {
  if (!query || typeof query !== 'object') return null;
  let base = {};
  if (typeof query.context === 'string' && query.context.trim()) {
    try {
      const parsed = JSON.parse(query.context);
      if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
        base = { ...parsed };
      }
    } catch {
      // Ignore malformed JSON query parameter
    }
  }
  for (const field of ['title', 'originalTitle', 'sourceLanguage', 'countryName', 'imdbId', 'titleSlug']) {
    if (typeof query[field] === 'string' && query[field].trim()) {
      base[field] = query[field].trim();
    }
  }
  if (typeof query.releaseYear === 'string' && /^\d{4}$/.test(query.releaseYear.trim())) {
    base.releaseYear = Number.parseInt(query.releaseYear.trim(), 10);
  }
  if (typeof query.genres === 'string' && query.genres.trim()) {
    base.genres = query.genres
      .split(',')
      .map((g) => g.trim())
      .filter(Boolean);
  }
  return Object.keys(base).length > 0 ? base : null;
}

playbackRouter.post('/session', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const payload = await createPlaybackSession({
    user: req.user,
    episodeId: body.episodeId,
    deviceFingerprint: body.deviceFingerprint,
    platform: body.platform,
    deviceName: body.deviceName,
    sourceId: body.sourceId,
    profileId: body.profileId ?? 'default',
    accessToken: req.accessToken ?? null,
    titleSlug: body.titleSlug ?? null,
    context: body.context ?? null,
    preferredLanguage: body.preferredLanguage ?? null,
    forceTakeover: Boolean(body.forceTakeover),
    apiPublicUrl: resolveRequestPublicUrl(req),
  });
  res.json(payload);
});

playbackRouter.post('/prewarm', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await prewarmEpisodePlayback({
    episodeId: body.episodeId,
    sourceId: body.sourceId ?? null,
    titleSlug: body.titleSlug ?? null,
    preferredLanguage: body.preferredLanguage ?? null,
  });
  res.status(202).json(result);
});

playbackRouter.post('/heartbeat', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await renewPlaybackSession({
    user: req.user,
    sessionId: body.sessionId,
    positionSeconds: body.positionSeconds,
    durationSeconds: body.durationSeconds,
    isPlaying: typeof body.isPlaying === 'boolean' ? body.isPlaying : undefined,
    accessToken: req.accessToken ?? null,
    apiPublicUrl: resolveRequestPublicUrl(req),
  });
  res.json(result);
});

playbackRouter.get('/sessions', requireAuth, async (req, res) => {
  const sessions = await listActivePlaybackSessions({ user: req.user });
  res.json({ sessions, activeCount: sessions.length });
});

playbackRouter.delete('/sessions/:sessionId', requireAuth, async (req, res) => {
  const result = await releasePlaybackSession({
    user: req.user,
    sessionId: req.params.sessionId,
  });
  res.json(result);
});

playbackRouter.delete('/session/:sessionId', optionalAuth, async (req, res) => {
  const result = await releasePlaybackSession({
    user: req.user,
    sessionId: req.params.sessionId,
  });
  res.json(result);
});

playbackRouter.head('/hls-proxy', async (req, res) => {
  const token = typeof req.query.token === 'string' ? req.query.token : '';
  if (!token) {
    throw new HttpError(400, 'Missing token query parameter');
  }

  const abortController = new AbortController();
  const abortOnClose = () => {
    if (!res.writableEnded) {
      abortController.abort();
    }
  };
  res.on('close', abortOnClose);

  try {
    const proxied = await proxyHlsRequest({
      token,
      rangeHeader: req.get('range') || null,
      method: 'HEAD',
      stream: false,
      signal: abortController.signal,
      apiPublicUrl: resolveRequestPublicUrl(req),
    });
    res.setHeader('Access-Control-Allow-Origin', '*');
    res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');
    res.setHeader('Access-Control-Expose-Headers', 'Content-Length, Content-Range, Accept-Ranges');
    res.setHeader('Content-Type', proxied.contentType);
    if (proxied.contentLength) {
      res.setHeader('Content-Length', proxied.contentLength);
    }
    if (proxied.cacheControl) {
      res.setHeader('Cache-Control', proxied.cacheControl);
    }
    if (proxied.contentRange) {
      res.setHeader('Content-Range', proxied.contentRange);
    }
    if (proxied.acceptRanges) {
      res.setHeader('Accept-Ranges', proxied.acceptRanges);
    }
    return res.status(proxied.status || 200).end();
  } finally {
    res.off?.('close', abortOnClose);
  }
});

playbackRouter.get('/hls-proxy', async (req, res) => {
  const token = typeof req.query.token === 'string' ? req.query.token : '';
  if (!token) {
    throw new HttpError(400, 'Missing token query parameter');
  }

  const abortController = new AbortController();
  const abortOnClose = () => {
    if (!res.writableEnded) {
      abortController.abort();
    }
  };
  res.on('close', abortOnClose);

  try {
    const proxied = await proxyHlsRequest({
      token,
      rangeHeader: req.get('range') || null,
      stream: true,
      signal: abortController.signal,
      apiPublicUrl: resolveRequestPublicUrl(req),
    });
    if (res.writableEnded || abortController.signal.aborted) {
      proxied.stream?.cancel?.().catch(() => {});
      return undefined;
    }
    res.setHeader('Access-Control-Allow-Origin', '*');
    res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');
    res.setHeader('Access-Control-Expose-Headers', 'Content-Length, Content-Range, Accept-Ranges');
    res.setHeader('Content-Type', proxied.contentType);
    if (proxied.contentLength) {
      res.setHeader('Content-Length', proxied.contentLength);
    }
    if (proxied.cacheControl) {
      res.setHeader('Cache-Control', proxied.cacheControl);
    }
    if (proxied.contentRange) {
      res.setHeader('Content-Range', proxied.contentRange);
    }
    if (proxied.acceptRanges) {
      res.setHeader('Accept-Ranges', proxied.acceptRanges);
    }

    if (proxied.stream) {
      res.status(proxied.status || 200);
      const nodeStream = Readable.fromWeb(proxied.stream);
      const destroyOnClose = () => {
        if (!nodeStream.destroyed) {
          nodeStream.destroy();
        }
      };
      res.on('close', destroyOnClose);
      try {
        await pipeline(nodeStream, res);
      } catch (err) {
        if (
          !abortController.signal.aborted &&
          err?.code !== 'ERR_STREAM_PREMATURE_CLOSE' &&
          err?.code !== 'ERR_STREAM_DESTROYED' &&
          err?.name !== 'AbortError'
        ) {
          if (!res.headersSent) {
            res.status(502).end();
          } else if (!res.writableEnded) {
            res.end();
          }
        }
      } finally {
        res.off?.('close', destroyOnClose);
        if (!nodeStream.destroyed) {
          nodeStream.destroy();
        }
      }
      return undefined;
    }

    return res.status(proxied.status || 200).send(proxied.body);
  } finally {
    res.off?.('close', abortOnClose);
  }
});

export async function drmLicenseHandler(req, res) {
  const drmToken = req.get('x-drm-token');
  const challengeBuffer = Buffer.isBuffer(req.body) ? req.body : Buffer.alloc(0);
  const { buffer, contentType } = await proxyWidevineLicenseRequest({
    drmToken,
    challengeBuffer,
  });

  res.setHeader('Content-Type', contentType || 'application/octet-stream');
  res.setHeader('Cache-Control', 'no-store');
  return res.status(200).send(buffer);
}

playbackRouter.post('/drm/license', drmLicenseHandler);

playbackRouter.get('/embed-frame', (req, res) => {
  const token = typeof req.query.token === 'string' ? req.query.token : '';
  if (!token) {
    throw new HttpError(400, 'Missing token query parameter');
  }

  const html = serveSignedEmbedFrame(token);
  const frameAncestors = env.corsOrigins.includes('*')
    ? '*'
    : ["'self'", ...env.corsOrigins].join(' ');
  res.removeHeader('X-Frame-Options');
  res.setHeader('Content-Type', 'text/html; charset=utf-8');
  res.setHeader('Cache-Control', 'no-store');
  res.setHeader('Referrer-Policy', 'strict-origin-when-cross-origin');
  res.setHeader(
    'Content-Security-Policy',
    `default-src 'none'; style-src 'unsafe-inline'; frame-src https: http:; frame-ancestors ${frameAncestors};`
  );
  return res.status(200).send(html);
});

function parseSubtitleShiftQuery(rawShift) {
  if (rawShift === undefined || rawShift === null || rawShift === '') {
    return undefined;
  }
  const parsed = Number(rawShift);
  if (!Number.isFinite(parsed)) {
    throw new HttpError(400, 'shift must be a finite number between -30 and 30');
  }
  const clamped = Math.max(-30, Math.min(30, parsed));
  return Math.round(clamped * 1000) / 1000;
}

playbackRouter.get('/subtitles/vtt', async (req, res) => {
  const token = typeof req.query.token === 'string' ? req.query.token : '';
  if (!token) {
    throw new HttpError(400, 'Missing token query parameter');
  }

  const shiftSeconds = parseSubtitleShiftQuery(req.query.shift);
  const vtt = await serveSignedSubtitleVtt(token, { shiftSeconds });
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');
  res.setHeader('Content-Type', 'text/vtt; charset=utf-8');
  res.setHeader('Cache-Control', 'public, max-age=1800');
  return res.status(200).send(vtt);
});

function sanitizeExportFilename(rawFilename) {
  const stripped = String(rawFilename || '')
    .replace(/\.(?:srt|vtt)$/i, '')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/[đĐ]/g, (ch) => (ch === 'Đ' ? 'D' : 'd'))
    .replace(/[^A-Za-z0-9._-]+/g, '-')
    .replace(/^[._-]+|[._-]+$/g, '')
    .slice(0, 80);
  return stripped || 'subtitle';
}

playbackRouter.get('/subtitles/export', async (req, res) => {
  const cacheId = typeof req.query.cacheId === 'string' ? req.query.cacheId.trim() : '';
  const token = typeof req.query.token === 'string' ? req.query.token.trim() : '';
  if (!cacheId && !token) {
    throw new HttpError(400, 'Missing cacheId or token query parameter');
  }
  const rawFormat =
    typeof req.query.format === 'string' && req.query.format.trim()
      ? req.query.format.trim().toLowerCase()
      : 'srt';
  if (rawFormat !== 'srt' && rawFormat !== 'vtt') {
    throw new HttpError(400, 'format must be srt or vtt');
  }

  const shiftSeconds = parseSubtitleShiftQuery(req.query.shift);
  let vtt = cacheId
    ? getCachedCustomVtt(cacheId)
    : await serveSignedSubtitleVtt(token, { shiftSeconds });
  if (cacheId && shiftSeconds) {
    vtt = shiftWebVttText(vtt, shiftSeconds);
  }
  const output = rawFormat === 'srt' ? convertWebVttToSrt(vtt) : vtt;
  const safeFilename = sanitizeExportFilename(req.query.filename);
  const contentType =
    rawFormat === 'srt'
      ? 'application/x-subrip; charset=utf-8'
      : 'text/vtt; charset=utf-8';

  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');
  res.setHeader('Access-Control-Expose-Headers', 'Content-Disposition');
  res.setHeader('Content-Type', contentType);
  res.setHeader('Content-Disposition', `attachment; filename="${safeFilename}.${rawFormat}"`);
  res.setHeader('Cache-Control', 'no-store');
  return res.status(200).send(output);
});

playbackRouter.post('/subtitles/auto-sync', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await autoSyncSubtitles({
    streamUrl: body.streamUrl ?? null,
    episodeId: body.episodeId ?? null,
    sourceId: body.sourceId ?? null,
    titleSlug: body.titleSlug ?? null,
    vttText: body.vttText ?? null,
    vttUrl: body.vttUrl ?? null,
    cueTimestamps: body.cueTimestamps ?? null,
    speechIntervals: body.speechIntervals ?? null,
    headers: body.headers ?? null,
  });
  return res.json(result);
});

playbackRouter.get('/subtitles/cached/:cacheId.vtt', (req, res) => {
  const vtt = getCachedCustomVtt(req.params.cacheId);
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');
  res.setHeader('Content-Type', 'text/vtt; charset=utf-8');
  res.setHeader(
    'Cache-Control',
    typeof req.query.rev === 'string' && req.query.rev.trim() ? 'no-cache' : 'public, max-age=1800'
  );
  return res.status(200).send(vtt);
});

playbackRouter.get('/skip-markers/:titleSlug', async (req, res) => {
  const titleSlug = normalizeSkipMarkerSlug(req.params.titleSlug);
  const episodeNumber = normalizeSkipMarkerEpisodeNumber(req.query.episodeNumber);
  const skipMarkers = await getSkipMarkers({ titleSlug, episodeNumber });
  return res.json({ titleSlug, episodeNumber, skipMarkers });
});

playbackRouter.post('/skip-markers', requireAuth, async (req, res) => {
  const body = req.body || {};
  const result = await submitSkipMarkers({
    user: req.user,
    titleSlug: body.titleSlug,
    episodeNumber: body.episodeNumber,
    introStartSeconds: body.introStartSeconds,
    introEndSeconds: body.introEndSeconds,
    recapStartSeconds: body.recapStartSeconds,
    recapEndSeconds: body.recapEndSeconds,
    outroStartSeconds: body.outroStartSeconds,
    applyToSeries: Boolean(body.applyToSeries),
  });
  return res.json(result);
});

playbackRouter.post('/trickplay/generate', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await startTrickplayJob({
    episodeId: body.episodeId,
    streamUrl: body.streamUrl,
    headers: body.headers ?? null,
    intervalSeconds: body.intervalSeconds,
    apiPublicUrl: resolveRequestPublicUrl(req),
  });
  return res.json(result);
});

playbackRouter.get('/trickplay/:cacheId/status', optionalAuth, async (req, res) => {
  const cacheId = validateTrickplayCacheId(req.params.cacheId);
  const result = await getTrickplayStatus(cacheId, {
    apiPublicUrl: resolveRequestPublicUrl(req),
  });
  res.setHeader('Cache-Control', 'no-store');
  return res.json(result);
});

playbackRouter.get('/trickplay/:cacheId/storyboard.vtt', async (req, res) => {
  const { buffer, contentType } = await resolveTrickplayAsset(
    req.params.cacheId,
    'storyboard.vtt'
  );
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');
  res.setHeader('Content-Type', contentType);
  res.setHeader('Cache-Control', 'public, max-age=86400');
  return res.status(200).send(buffer);
});

playbackRouter.get('/trickplay/:cacheId/sheet-:index.webp', async (req, res) => {
  const safeIdx = validateTrickplaySheetIndex(req.params.index);
  const { buffer, contentType } = await resolveTrickplayAsset(
    req.params.cacheId,
    `sheet-${safeIdx}.webp`
  );
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');
  res.setHeader('Content-Type', contentType);
  res.setHeader('Cache-Control', 'public, max-age=86400');
  return res.status(200).send(buffer);
});

playbackRouter.get('/story-bible/:titleSlug', optionalAuth, async (req, res) => {
  const result = await getStoryBibleGlossary(req.params.titleSlug);
  return res.json(result);
});

playbackRouter.put('/story-bible/:titleSlug', requireAuth, async (req, res) => {
  const role = String(req.user?.role || '').trim().toLowerCase();
  if (role !== 'admin' && role !== 'moderator' && req.user?.isAdmin !== true) {
    throw new HttpError(
      403,
      'Admin or moderator role required to modify global Story Bible glossary',
      'Forbidden'
    );
  }
  const body = req.body || {};
  const result = await saveStoryBibleGlossary({
    titleSlug: req.params.titleSlug,
    entries: body.entries,
    userId: req.user.id,
  });
  return res.json(result);
});

playbackRouter.get('/subtitles/episode/:episodeId', async (req, res) => {
  const titleSlug =
    typeof req.query.titleSlug === 'string' && req.query.titleSlug.trim()
      ? req.query.titleSlug.trim()
      : null;
  const context = parseSubtitleContextFromQuery(req.query);
  const subtitles = await getLiveEpisodeSubtitles(req.params.episodeId, {
    apiPublicUrl: resolveRequestPublicUrl(req),
    titleSlug,
    context,
  });
  return res.json({ subtitles });
});

playbackRouter.post('/subtitles/vietsub', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const apiPublicUrl = resolveRequestPublicUrl(req);
  const translateToVi = body.translateToVi !== false;
  if (body.progressive && translateToVi) {
    const result = await startProgressiveVietsubFromInput({
      url: body.url,
      content: body.content,
      label: body.label,
      apiPublicUrl,
      titleSlug: body.titleSlug ?? null,
      context: body.context ?? null,
      startSeconds: Number(body.startSeconds) || 0,
      ownerKey: resolveSubtitleJobOwnerKey(req),
    });
    return res.json(result);
  }
  const result = await createCustomVietsubTrack({
    url: body.url,
    content: body.content,
    label: body.label,
    translateToVi,
    apiPublicUrl,
    titleSlug: body.titleSlug ?? null,
    context: body.context ?? null,
  });
  return res.json(result);
});

playbackRouter.post('/subtitles/auto-generate', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await startAutoSubtitleJob({
    episodeId: body.episodeId,
    sourceId: body.sourceId ?? null,
    startSeconds: body.startSeconds ?? 0,
    apiPublicUrl: resolveRequestPublicUrl(req),
    titleSlug: body.titleSlug ?? null,
    context: body.context ?? null,
    ownerKey: resolveSubtitleJobOwnerKey(req),
  });
  return res.json(result);
});

playbackRouter.get('/subtitles/auto-generate/:jobId', async (req, res) => {
  const sinceRevision =
    req.query.sinceRevision !== undefined ? req.query.sinceRevision : undefined;
  const result = await getAutoSubtitleJobStatus(req.params.jobId, { sinceRevision });
  return res.json(result);
});

playbackRouter.delete('/subtitles/auto-generate/:jobId', optionalAuth, async (req, res) => {
  const ownerKey = resolveSubtitleJobOwnerKey(req);
  const result = cancelAutoSubtitleJob(req.params.jobId, { ownerKey });
  return res.json(result);
});

playbackRouter.get('/ai-dub/tts', async (req, res) => {
  const text = typeof req.query.text === 'string' ? req.query.text : '';
  const lang = typeof req.query.lang === 'string' ? req.query.lang : 'vi';
  const voice = typeof req.query.voice === 'string' ? req.query.voice : 'female';
  const rate = req.query.rate !== undefined ? Number(req.query.rate) : 1.0;
  const maxDuration = req.query.maxDuration !== undefined ? Number(req.query.maxDuration) : null;
  const priority = req.query.priority === 'prefetch' ? 'low' : 'high';
  const ac = new AbortController();
  const onClose = () => {
    if (!res.writableEnded) {
      ac.abort();
    }
  };
  res.on('close', onClose);
  try {
    const { buffer, contentType, engine, appliedRate, fitRate, voiceId } =
      await synthesizeVietnameseSpeech(text, {
        lang,
        voice,
        rate,
        maxDuration,
        priority,
        signal: ac.signal,
      });
    if (res.writableEnded || ac.signal.aborted) {
      return undefined;
    }
    res.setHeader('Access-Control-Allow-Origin', '*');
    res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');
    res.setHeader(
      'Access-Control-Expose-Headers',
      'X-TTS-Engine, X-TTS-Applied-Rate, X-TTS-Fit-Rate, X-TTS-Voice'
    );
    res.setHeader('X-TTS-Engine', engine || 'piper-neural');
    res.setHeader('X-TTS-Applied-Rate', String(appliedRate ?? 1.0));
    res.setHeader('X-TTS-Fit-Rate', String(fitRate ?? appliedRate ?? 1.0));
    res.setHeader('X-TTS-Voice', voiceId || 'female');
    res.setHeader('Content-Type', contentType);
    res.setHeader('Cache-Control', 'public, max-age=86400');
    return res.status(200).send(buffer);
  } catch (err) {
    if (ac.signal.aborted || err?.name === 'AbortError' || res.writableEnded) {
      return undefined;
    }
    throw err;
  } finally {
    res.off?.('close', onClose);
  }
});

playbackRouter.post('/ai-dub/cues', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await loadAiDubCues({
    vttUrl: body.vttUrl,
    vttText: body.vttText,
    translateToVi: Boolean(body.translateToVi),
    context: body.context ?? null,
    progressive: Boolean(body.progressive),
    startSeconds: Number(body.startSeconds) || 0,
    apiPublicUrl: resolveRequestPublicUrl(req),
    ownerKey: resolveSubtitleJobOwnerKey(req),
  });
  return res.json(result);
});
