import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import test from 'node:test';
import { env } from '../../config/env.js';
import { getLiveTitleBySlug } from '../../integrations/video-provider/phimapi.live.js';
import { verifyHlsProxyToken } from '../playback/playback-token.service.js';
import {
  authorizeOfflineDownload,
  listOfflineDownloads,
  resolveOfflineStreamType,
  revokeOfflineDownload,
} from './offline.service.js';

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

test('offline service works in live preview mode without DB login', async () => {
  const originalFetch = globalThis.fetch;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalSecret = env.playbackSigningSecret;
  const originalBase = env.phimApiBaseUrl;

  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.test';

  globalThis.fetch = async (url) => {
    const pathname = new URL(url).pathname;
    if (pathname === '/phim/offline-live-film') {
      return jsonResponse({
        status: true,
        movie: {
          slug: 'offline-live-film',
          name: 'Offline Live Film',
          type: 'single',
          category: [],
          country: [],
        },
        episodes: [
          {
            server_name: 'Vietsub #1',
            server_data: [
              {
                slug: 'full',
                name: 'Full',
                link_m3u8: 'https://cdn.example.com/offline/master.m3u8',
              },
            ],
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const detail = await getLiveTitleBySlug('offline-live-film');
    const episodeId = detail.episodes[0].id;

    const authorized = await authorizeOfflineDownload({
      userId: null,
      episodeId,
      deviceFingerprint: 'win-device-001',
      platform: 'windows',
      drmMode: 'desktop_aes256',
    });

    assert.equal(authorized.episodeId, episodeId);
    assert.equal(authorized.status, 'active');
    assert.equal(authorized.drmMode, 'desktop_aes256');
    assert.equal(authorized.streamType, 'hls');
    assert.equal(authorized.drmLicenseUrl, null);
    assert.equal(authorized.drmToken, null);

    assert.equal(
      resolveOfflineStreamType({ provider_type: 'widevine_cenc', manifest_url: 'https://cdn.example.com/a.mpd' }),
      'dash'
    );
    assert.equal(
      resolveOfflineStreamType({
        provider_type: 'external_hls',
        manifest_url: 'https://archive.org/download/item/movie.mp4?token=1',
      }),
      'mp4'
    );
    assert.equal(
      resolveOfflineStreamType({
        provider_type: 'external_hls',
        manifest_url: 'https://cdn.example.com/master.m3u8',
      }),
      'hls'
    );

    const token = new URL(authorized.manifestUrl).searchParams.get('token');
    const claims = verifyHlsProxyToken(token, { secret: env.playbackSigningSecret });
    assert.equal(claims.url, 'https://cdn.example.com/offline/master.m3u8');

    await assert.rejects(
      () =>
        authorizeOfflineDownload({
          userId: null,
          episodeId: crypto.randomUUID(),
          deviceFingerprint: 'win-device-001',
          platform: 'windows',
          drmMode: 'desktop_aes256',
        }),
      { statusCode: 404 }
    );

    const downloads = await listOfflineDownloads(null);
    assert.deepEqual(downloads, []);

    const revoked = await revokeOfflineDownload({
      userId: null,
      downloadId: authorized.id,
    });
    assert.deepEqual(revoked, { revoked: true });
  } finally {
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.playbackSigningSecret = originalSecret;
    env.phimApiBaseUrl = originalBase;
  }
});

test('offline service enforces authentication in database mode', async () => {
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  env.hasDatabaseUrl = true;
  env.supabaseRestEnabled = false;

  try {
    await assert.rejects(
      () =>
        authorizeOfflineDownload({
          userId: null,
          episodeId: crypto.randomUUID(),
          deviceFingerprint: 'android-device-001',
          platform: 'android',
          drmMode: 'widevine_offline',
        }),
      { statusCode: 401 }
    );

    await assert.rejects(() => listOfflineDownloads(null), { statusCode: 401 });

    await assert.rejects(
      () =>
        revokeOfflineDownload({
          userId: null,
          downloadId: crypto.randomUUID(),
        }),
      { statusCode: 401 }
    );
  } finally {
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
  }
});
