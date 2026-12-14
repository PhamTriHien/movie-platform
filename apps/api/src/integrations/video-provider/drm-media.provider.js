import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { sanitizeUpstreamHeaders } from './external-hls.provider.js';

export function normalizeDrmMediaAsset(asset) {
  if (!asset || !asset.manifest_url) {
    throw new HttpError(404, 'No playable DRM media asset found');
  }
  return {
    id: asset.id,
    providerType: asset.provider_type,
    providerName: asset.provider_name,
    manifestUrl: asset.manifest_url,
    drmProtected: Boolean(asset.drm_protected),
    drmLicenseUrl: asset.drm_license_url || null,
    drmKeyId: asset.drm_key_id || null,
    maxResolution: asset.max_resolution || '1080p',
    audioLanguage: asset.audio_language || 'vi',
    headers: sanitizeUpstreamHeaders(asset.headers_json),
  };
}

export async function forwardWidevineLicenseRequest({ licenseUrl, challengeBuffer, headers = {} }) {
  if (!Buffer.isBuffer(challengeBuffer) || challengeBuffer.length === 0) {
    throw new HttpError(400, 'Widevine license challenge payload is required');
  }

  const safeHeaders = sanitizeUpstreamHeaders(headers);
  const validatedUrl = await assertSafeExternalUrl(licenseUrl);

  const response = await fetch(validatedUrl, {
    method: 'POST',
    headers: {
      ...safeHeaders,
      'content-type': 'application/octet-stream',
    },
    body: challengeBuffer,
    redirect: 'manual',
  });

  if (!response.ok) {
    throw new HttpError(502, `Widevine license server returned HTTP ${response.status}`, 'Bad Gateway');
  }

  const arrayBuffer = await response.arrayBuffer();
  return {
    buffer: Buffer.from(arrayBuffer),
    contentType: response.headers.get('content-type') || 'application/octet-stream',
  };
}
