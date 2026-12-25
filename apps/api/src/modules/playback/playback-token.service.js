import crypto from 'node:crypto';
import { HttpError } from '../../common/errors.js';
import { requirePlaybackSigningSecret } from '../../config/env.js';

function signToken(typ, claims, { secret, ttlSeconds }) {
  const signingSecret = secret ?? requirePlaybackSigningSecret();
  if (!signingSecret) {
    throw new HttpError(503, 'PLAYBACK_SIGNING_SECRET is not configured', 'Service Unavailable');
  }

  const nowSec = Math.floor(Date.now() / 1000);
  const payload = {
    ...claims,
    typ,
    iat: nowSec,
    exp: nowSec + ttlSeconds,
  };

  const payloadB64 = Buffer.from(JSON.stringify(payload), 'utf8').toString('base64url');
  const sigB64 = crypto.createHmac('sha256', signingSecret).update(payloadB64).digest('base64url');
  return `${payloadB64}.${sigB64}`;
}

function verifyToken(expectedType, token, { secret } = {}) {
  const signingSecret = secret ?? requirePlaybackSigningSecret();
  if (!signingSecret) {
    throw new HttpError(503, 'PLAYBACK_SIGNING_SECRET is not configured', 'Service Unavailable');
  }

  if (typeof token !== 'string' || !token.includes('.')) {
    throw new HttpError(401, 'Malformed playback token', 'Unauthorized');
  }

  const parts = token.split('.');
  if (parts.length !== 2 || !parts[0] || !parts[1]) {
    throw new HttpError(401, 'Malformed playback token', 'Unauthorized');
  }

  const [payloadB64, providedSigB64] = parts;
  const expectedSigB64 = crypto
    .createHmac('sha256', signingSecret)
    .update(payloadB64)
    .digest('base64url');

  const providedBuf = Buffer.from(providedSigB64, 'utf8');
  const expectedBuf = Buffer.from(expectedSigB64, 'utf8');
  if (providedBuf.length !== expectedBuf.length || !crypto.timingSafeEqual(providedBuf, expectedBuf)) {
    throw new HttpError(401, 'Invalid playback token signature', 'Unauthorized');
  }

  let payload;
  try {
    payload = JSON.parse(Buffer.from(payloadB64, 'base64url').toString('utf8'));
  } catch {
    throw new HttpError(401, 'Corrupted playback token payload', 'Unauthorized');
  }

  if (!payload || payload.typ !== expectedType) {
    throw new HttpError(401, 'Invalid playback token type', 'Unauthorized');
  }

  const nowSec = Math.floor(Date.now() / 1000);
  if (typeof payload.exp !== 'number' || payload.exp <= nowSec) {
    throw new HttpError(401, 'Playback token expired', 'Unauthorized');
  }

  return payload;
}

export const DEFAULT_HLS_TOKEN_TTL_SECONDS = 14400;
export const DEFAULT_EMBED_TOKEN_TTL_SECONDS = 3600;
export const DEFAULT_DRM_TOKEN_TTL_SECONDS = 1800;
export const DEFAULT_SUBTITLE_TOKEN_TTL_SECONDS = 7200;

function resolveEnvTtlSeconds(envVarName, fallbackSeconds) {
  const parsed = Number.parseInt(String(process.env[envVarName] || '').trim(), 10);
  return Number.isInteger(parsed) && parsed > 0 ? parsed : fallbackSeconds;
}

export function getHlsProxyTokenTtlSeconds() {
  return resolveEnvTtlSeconds('PLAYBACK_HLS_TOKEN_TTL_SECONDS', DEFAULT_HLS_TOKEN_TTL_SECONDS);
}

export function getEmbedFrameTokenTtlSeconds() {
  return resolveEnvTtlSeconds('PLAYBACK_EMBED_TOKEN_TTL_SECONDS', DEFAULT_EMBED_TOKEN_TTL_SECONDS);
}

export function getDrmTokenTtlSeconds() {
  return resolveEnvTtlSeconds('PLAYBACK_DRM_TOKEN_TTL_SECONDS', DEFAULT_DRM_TOKEN_TTL_SECONDS);
}

export function signHlsProxyToken(claims, options = {}) {
  const ttlSeconds = options.ttlSeconds ?? getHlsProxyTokenTtlSeconds();
  return signToken('hls', claims, { secret: options.secret, ttlSeconds });
}

export function verifyHlsProxyToken(token, options = {}) {
  return verifyToken('hls', token, options);
}

export function signDrmToken(claims, options = {}) {
  const ttlSeconds = options.ttlSeconds ?? getDrmTokenTtlSeconds();
  return signToken('drm', claims, { secret: options.secret, ttlSeconds });
}

export function verifyDrmToken(token, options = {}) {
  return verifyToken('drm', token, options);
}

export function signSubtitleProxyToken(claims, options = {}) {
  const ttlSeconds = options.ttlSeconds ?? DEFAULT_SUBTITLE_TOKEN_TTL_SECONDS;
  return signToken('subtitle-vtt', claims, { secret: options.secret, ttlSeconds });
}

export function verifySubtitleProxyToken(token, options = {}) {
  return verifyToken('subtitle-vtt', token, options);
}

export function signEmbedFrameToken(claims, options = {}) {
  const ttlSeconds = options.ttlSeconds ?? getEmbedFrameTokenTtlSeconds();
  return signToken('embed-frame', claims, { secret: options.secret, ttlSeconds });
}

export function verifyEmbedFrameToken(token, options = {}) {
  return verifyToken('embed-frame', token, options);
}
