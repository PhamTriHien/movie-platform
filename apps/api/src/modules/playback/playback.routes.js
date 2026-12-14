import { Readable } from 'node:stream';
import { Router } from 'express';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { optionalAuth } from '../auth/supabase-auth.middleware.js';
import { loadAiDubCues, synthesizeVietnameseSpeech } from './ai-dub.service.js';
import {
  getAutoSubtitleJobStatus,
  startAutoSubtitleJob,
} from './asr-subtitle.service.js';
import {
  createPlaybackSession,
  getLiveEpisodeSubtitles,
  proxyHlsRequest,
  proxyWidevineLicenseRequest,
  releasePlaybackSession,
  renewPlaybackSession,
} from './playback.service.js';
import {
  createCustomVietsubTrack,
  getCachedCustomVtt,
  serveSignedSubtitleVtt,
} from './subtitle.service.js';

export const playbackRouter = Router();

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
  });
  res.json(payload);
});

playbackRouter.post('/heartbeat', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await renewPlaybackSession({
    user: req.user,
    sessionId: body.sessionId,
    positionSeconds: body.positionSeconds,
    durationSeconds: body.durationSeconds,
    accessToken: req.accessToken ?? null,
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

  const proxied = await proxyHlsRequest({
    token,
    rangeHeader: req.get('range') || null,
    stream: true,
    signal: abortController.signal,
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

  if (proxied.stream) {
    res.status(proxied.status || 200);
    const nodeStream = Readable.fromWeb(proxied.stream);
    nodeStream.on('error', () => {
      if (!res.headersSent) {
        res.status(502).end();
      } else {
        res.end();
      }
    });
    res.on('close', () => {
      nodeStream.destroy();
    });
    nodeStream.pipe(res);
    return;
  }

  return res.status(proxied.status || 200).send(proxied.body);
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

playbackRouter.get('/subtitles/vtt', async (req, res) => {
  const token = typeof req.query.token === 'string' ? req.query.token : '';
  if (!token) {
    throw new HttpError(400, 'Missing token query parameter');
  }

  const vtt = await serveSignedSubtitleVtt(token);
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');
  res.setHeader('Content-Type', 'text/vtt; charset=utf-8');
  res.setHeader('Cache-Control', 'public, max-age=1800');
  return res.status(200).send(vtt);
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

playbackRouter.get('/subtitles/episode/:episodeId', async (req, res) => {
  const subtitles = await getLiveEpisodeSubtitles(req.params.episodeId);
  return res.json({ subtitles });
});

playbackRouter.post('/subtitles/vietsub', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await createCustomVietsubTrack({
    url: body.url,
    content: body.content,
    label: body.label,
    translateToVi: body.translateToVi !== false,
    apiPublicUrl: env.apiPublicUrl,
  });
  return res.json(result);
});

playbackRouter.post('/subtitles/auto-generate', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await startAutoSubtitleJob({
    episodeId: body.episodeId,
    sourceId: body.sourceId ?? null,
    startSeconds: body.startSeconds ?? 0,
    apiPublicUrl: env.apiPublicUrl,
  });
  return res.json(result);
});

playbackRouter.get('/subtitles/auto-generate/:jobId', async (req, res) => {
  const result = await getAutoSubtitleJobStatus(req.params.jobId);
  return res.json(result);
});

playbackRouter.get('/ai-dub/tts', async (req, res) => {
  const text = typeof req.query.text === 'string' ? req.query.text : '';
  const lang = typeof req.query.lang === 'string' ? req.query.lang : 'vi';
  const voice = typeof req.query.voice === 'string' ? req.query.voice : 'female';
  const rate = req.query.rate !== undefined ? Number(req.query.rate) : 1.0;
  const maxDuration = req.query.maxDuration !== undefined ? Number(req.query.maxDuration) : null;
  const { buffer, contentType, engine, appliedRate, fitRate, voiceId } =
    await synthesizeVietnameseSpeech(text, { lang, voice, rate, maxDuration });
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
});

playbackRouter.post('/ai-dub/cues', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await loadAiDubCues({
    vttUrl: body.vttUrl,
    vttText: body.vttText,
    translateToVi: Boolean(body.translateToVi),
  });
  return res.json(result);
});
