import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { getCdnHealthSummary } from './cdn-health.service.js';
import { proxyHlsRequest } from './hls-proxy.service.js';
import {
  createDbPlaybackSession,
  proxyWidevineLicenseRequest,
} from './playback-db.js';
import {
  clearLiveLeasesForUser,
  getPlaybackHealthDiagnostics,
  listActivePlaybackSessions,
  releaseLiveLeasesForDevice,
  releasePlaybackSession,
  renewPlaybackSession,
} from './playback-lease.js';
import {
  buildPlaybackCapabilities,
  createLivePlaybackSession,
  getLiveEpisodeSubtitles,
  normalizeLivePlaybackSources,
  prewarmEpisodePlayback,
  serveSignedEmbedFrame,
} from './playback-live.js';

export {
  buildPlaybackCapabilities,
  clearLiveLeasesForUser,
  getCdnHealthSummary,
  getLiveEpisodeSubtitles,
  getPlaybackHealthDiagnostics,
  listActivePlaybackSessions,
  normalizeLivePlaybackSources,
  prewarmEpisodePlayback,
  proxyHlsRequest,
  proxyWidevineLicenseRequest,
  releaseLiveLeasesForDevice,
  releasePlaybackSession,
  renewPlaybackSession,
  serveSignedEmbedFrame,
};

const VALID_PLATFORMS = new Set([
  'android',
  'ios',
  'windows',
  'macos',
  'linux',
  'desktop',
  'web',
  'tv',
  'android_tv',
]);

export async function createPlaybackSession({
  user,
  episodeId,
  deviceFingerprint,
  platform,
  deviceName,
  sourceId,
  profileId = 'default',
  accessToken = null,
  titleSlug = null,
  context = null,
  preferredLanguage = null,
  forceTakeover = false,
  apiPublicUrl = env.apiPublicUrl,
}) {
  if (!episodeId || typeof episodeId !== 'string') {
    throw new HttpError(400, 'episodeId is required');
  }
  if (!deviceFingerprint || typeof deviceFingerprint !== 'string' || deviceFingerprint.trim().length < 4) {
    throw new HttpError(400, 'deviceFingerprint must be at least 4 characters');
  }
  if (!VALID_PLATFORMS.has(platform)) {
    throw new HttpError(400, 'Invalid platform');
  }

  const trimmedFingerprint = deviceFingerprint.trim();
  const resolvedApiPublicUrl = apiPublicUrl || env.apiPublicUrl;

  if (!env.hasDatabaseUrl) {
    return createLivePlaybackSession({
      user,
      episodeId,
      sourceId,
      platform,
      deviceFingerprint: trimmedFingerprint,
      deviceName,
      profileId,
      accessToken,
      titleSlug,
      context,
      preferredLanguage,
      forceTakeover: Boolean(forceTakeover),
      apiPublicUrl: resolvedApiPublicUrl,
    });
  }

  return createDbPlaybackSession({
    user,
    episodeId,
    deviceFingerprint: trimmedFingerprint,
    platform,
    deviceName,
    sourceId,
    profileId,
    accessToken,
    context,
    preferredLanguage,
    forceTakeover: Boolean(forceTakeover),
    apiPublicUrl: resolvedApiPublicUrl,
  });
}
