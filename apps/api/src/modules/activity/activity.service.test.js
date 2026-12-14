import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  isSupabaseRestEnabled,
  supabaseRestRequest,
  supabaseRpc,
} from '../../database/supabase-rest.js';
import {
  completeAdReward,
  mergeGuestWalletToUser,
  performDailyCheckIn,
  startAdReward,
  unlockEpisodeWithCoins,
} from '../coins/coins.service.js';
import {
  addSearchHistory,
  addToWatchlist,
  clearSearchHistory,
  clearWatchProgress,
  deleteViewerProfile,
  deleteWatchProgress,
  getUserAppSettings,
  getWatchProgressByEpisode,
  listContinueWatching,
  listSearchHistory,
  listViewerProfiles,
  listWatchlist,
  removeFromWatchlist,
  syncUserBootstrap,
  updateUserAppSettings,
  upsertViewerProfile,
  upsertWatchProgress,
} from './activity.service.js';

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

test('supabase-rest helper builds PostgREST headers and maps RPC/HTTP error codes cleanly', async () => {
  const originalFetch = globalThis.fetch;
  const originalHasDb = env.hasDatabaseUrl;
  const originalRest = env.supabaseRestEnabled;
  const originalUrl = env.supabaseUrl;
  const originalKey = env.supabasePublishableKey;

  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = true;
  env.supabaseUrl = 'https://cloud.supabase.test';
  env.supabasePublishableKey = 'sb_publishable_key';

  try {
    assert.equal(isSupabaseRestEnabled(), true);

    globalThis.fetch = async (url, init) => {
      assert.equal(url, 'https://cloud.supabase.test/rest/v1/viewer_profiles?user_id=eq.u1&order=created_at.asc');
      assert.equal(init.method, 'GET');
      assert.equal(init.headers.apikey, 'sb_publishable_key');
      assert.equal(init.headers.Authorization, 'Bearer user-jwt');
      assert.equal(init.headers['Accept-Profile'], 'movie');
      assert.equal(init.headers['Content-Profile'], 'movie');
      return jsonResponse([{ profile_id: 'default', name: 'Mặc định' }]);
    };

    const rows = await supabaseRestRequest('viewer_profiles', {
      query: { user_id: 'eq.u1', order: 'created_at.asc' },
      accessToken: 'user-jwt',
    });
    assert.equal(rows.length, 1);

    globalThis.fetch = async (url, init) => {
      assert.equal(url, 'https://cloud.supabase.test/rest/v1/rpc/rpc_coin_checkin');
      assert.equal(init.method, 'POST');
      assert.equal(init.headers.Authorization, 'Bearer sb_publishable_key');
      return jsonResponse({ message: 'ALREADY_CHECKED_IN' }, 400);
    };
    await assert.rejects(
      () => supabaseRpc('rpc_coin_checkin', { p_device_fp: 'dev-1234' }),
      (err) => err instanceof HttpError && err.statusCode === 409 && err.details?.code === 'ALREADY_CHECKED_IN'
    );

    globalThis.fetch = async () => jsonResponse({ message: 'AD_WATCH_TOO_SHORT' }, 400);
    await assert.rejects(
      () => supabaseRpc('rpc_coin_complete_ad_reward', {}),
      (err) => err instanceof HttpError && err.statusCode === 400 && err.details?.code === 'AD_WATCH_TOO_SHORT'
    );

    globalThis.fetch = async () => jsonResponse({ message: 'INSUFFICIENT_COINS:100:20' }, 400);
    await assert.rejects(
      () => supabaseRpc('rpc_coin_redeem_reward', { p_reward_code: 'vip_1_day' }),
      (err) =>
        err instanceof HttpError &&
        err.statusCode === 402 &&
        err.details?.code === 'INSUFFICIENT_COINS' &&
        err.details?.requiredCoins === 100 &&
        err.details?.currentBalance === 20
    );

    globalThis.fetch = async () => jsonResponse({ message: 'AUTH_REQUIRED_FOR_VIP' }, 400);
    await assert.rejects(
      () => supabaseRpc('rpc_coin_redeem_reward', { p_reward_code: 'vip_1_day' }),
      (err) => err instanceof HttpError && err.statusCode === 401
    );

    globalThis.fetch = async () => jsonResponse({ code: 'PGRST106', message: 'Invalid schema movie' }, 406);
    await assert.rejects(
      () => supabaseRestRequest('plans'),
      (err) => err instanceof HttpError && err.statusCode === 503
    );
  } finally {
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalRest;
    env.supabaseUrl = originalUrl;
    env.supabasePublishableKey = originalKey;
  }
});

test('mergeGuestWalletToUser transfers guest coins and deduplicates episode unlocks cleanly', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'merge-guest-coins-'));
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalRest = env.supabaseRestEnabled;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;

  try {
    const fp = 'guest-device-9999';
    const userId = 'user-merge-01';

    await performDailyCheckIn({ deviceFingerprint: fp });
    const ad1 = await startAdReward({ deviceFingerprint: fp, minWatchSecondsOverride: 1 });
    await new Promise((r) => setTimeout(r, 30));
    await completeAdReward({ deviceFingerprint: fp, tokenId: ad1.tokenId });

    const ad2 = await startAdReward({ deviceFingerprint: fp, minWatchSecondsOverride: 1 });
    await new Promise((r) => setTimeout(r, 30));
    await completeAdReward({ deviceFingerprint: fp, tokenId: ad2.tokenId });

    await unlockEpisodeWithCoins({
      deviceFingerprint: fp,
      titleSlug: 'phim-dai-tap',
      episodeId: 'ep-4',
      episodeNumber: 4,
    });

    await performDailyCheckIn({ userId });
    const userAd = await startAdReward({ userId, minWatchSecondsOverride: 1 });
    await new Promise((r) => setTimeout(r, 30));
    await completeAdReward({ userId, tokenId: userAd.tokenId });
    await unlockEpisodeWithCoins({
      userId,
      titleSlug: 'phim-dai-tap',
      episodeId: 'ep-4',
      episodeNumber: 4,
    });
    await unlockEpisodeWithCoins({
      deviceFingerprint: fp,
      titleSlug: 'phim-dai-tap',
      episodeId: 'ep-5',
      episodeNumber: 5,
    });

    const mergeResult = await mergeGuestWalletToUser({ userId, deviceFingerprint: fp });
    assert.equal(mergeResult.mergedCoins, 10);
    assert.equal(mergeResult.mergedUnlocks, 1);
    assert.equal(mergeResult.wallet.balance, 20);

    const repeatMerge = await mergeGuestWalletToUser({ userId, deviceFingerprint: fp });
    assert.equal(repeatMerge.mergedCoins, 0);
    assert.equal(repeatMerge.mergedUnlocks, 0);
    assert.equal(repeatMerge.wallet.balance, 20);
  } finally {
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalRest;
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test('syncUserBootstrap merges profiles, settings, progress, watchlist, searchHistory, and guest wallet without data loss', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'activity-sync-bootstrap-'));
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalRest = env.supabaseRestEnabled;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;

  try {
    const userId = 'user-sync-01';
    const fp = 'sync-device-abc';

    await performDailyCheckIn({ deviceFingerprint: fp });

    await upsertViewerProfile({
      userId,
      profileId: 'cloud-kid',
      name: 'Bé Na',
      avatarColorHex: 4280391411,
      isKids: true,
      updatedAt: '2026-10-01T10:00:00.000Z',
    });
    await updateUserAppSettings({
      userId,
      settings: { autoplayNext: true, language: 'vi' },
      activeProfileId: 'cloud-kid',
      kidsPinHash: 'cloud-pin-hash',
      updatedAt: '2026-10-01T10:00:00.000Z',
    });
    await upsertWatchProgress({
      userId,
      profileId: 'default',
      episodeId: 'ep-cloud-newer',
      titleId: 'title-1',
      titleSlug: 'phim-1',
      title: 'Phim 1',
      episodeTitle: 'Tập 1',
      positionSeconds: 500,
      durationSeconds: 1000,
      updatedAt: '2026-10-10T10:00:00.000Z',
    });
    await upsertWatchProgress({
      userId,
      profileId: 'default',
      episodeId: 'ep-local-newer',
      titleId: 'title-2',
      titleSlug: 'phim-2',
      title: 'Phim 2',
      episodeTitle: 'Tập 2',
      positionSeconds: 120,
      durationSeconds: 1000,
      updatedAt: '2026-10-01T10:00:00.000Z',
    });
    await addToWatchlist({
      userId,
      profileId: 'default',
      titleId: 'cloud-title',
      titleSlug: 'cloud-title',
      title: { id: 'cloud-title', slug: 'cloud-title', title: 'Cloud Movie' },
      savedAt: '2026-10-05T10:00:00.000Z',
    });
    await addSearchHistory({
      userId,
      profileId: 'default',
      queryText: 'hành động',
      searchedAt: '2026-10-05T10:00:00.000Z',
    });

    const synced = await syncUserBootstrap({
      userId,
      deviceFingerprint: fp,
      activeProfileId: 'local-profile',
      profiles: [
        {
          profileId: 'local-profile',
          name: 'Minh',
          avatarColorHex: 4293571336,
          isKids: false,
          updatedAt: '2026-10-12T10:00:00.000Z',
        },
        {
          profileId: 'cloud-kid',
          name: 'Tên cũ',
          isKids: true,
          updatedAt: '2026-09-01T10:00:00.000Z',
        },
      ],
      settings: { preferredQuality: '1080p', autoplayNext: false },
      settingsUpdatedAt: '2026-10-12T10:00:00.000Z',
      watchProgress: [
        {
          profileId: 'default',
          episodeId: 'ep-cloud-newer',
          titleId: 'title-1',
          titleSlug: 'phim-1',
          positionSeconds: 50,
          durationSeconds: 1000,
          updatedAt: '2026-10-01T10:00:00.000Z',
        },
        {
          profileId: 'default',
          episodeId: 'ep-local-newer',
          titleId: 'title-2',
          titleSlug: 'phim-2',
          positionSeconds: 720,
          durationSeconds: 1000,
          updatedAt: '2026-10-12T10:00:00.000Z',
        },
        {
          profileId: 'local-profile',
          episodeId: 'ep-only-local',
          titleId: 'title-3',
          titleSlug: 'phim-3',
          positionSeconds: 90,
          durationSeconds: 900,
          updatedAt: '2026-10-12T10:00:00.000Z',
        },
      ],
      watchlist: [
        {
          profileId: 'default',
          titleId: 'local-title',
          titleSlug: 'local-title',
          title: { id: 'local-title', slug: 'local-title', title: 'Local Movie' },
          savedAt: '2026-10-12T10:00:00.000Z',
        },
      ],
      searchHistory: [
        {
          profileId: 'default',
          query: 'anime 2026',
          searchedAt: '2026-10-12T10:00:00.000Z',
        },
      ],
    });

    assert.ok(synced.syncedAt);
    assert.equal(synced.activeProfileId, 'local-profile');
    assert.equal(synced.hasKidsPin, true);
    assert.equal(synced.kidsPinHash, 'cloud-pin-hash');
    assert.equal(synced.settings.language, 'vi');
    assert.equal(synced.settings.preferredQuality, '1080p');
    assert.equal(synced.settings.autoplayNext, false);

    const kidProfile = synced.profiles.find((p) => p.profileId === 'cloud-kid');
    assert.equal(kidProfile.name, 'Bé Na');
    assert.ok(synced.profiles.some((p) => p.profileId === 'local-profile'));

    const epCloud = synced.watchProgress.find((p) => p.episodeId === 'ep-cloud-newer');
    const epLocal = synced.watchProgress.find((p) => p.episodeId === 'ep-local-newer');
    assert.equal(epCloud.positionSeconds, 500);
    assert.equal(epLocal.positionSeconds, 720);
    assert.ok(synced.watchProgress.some((p) => p.episodeId === 'ep-only-local'));

    assert.equal(synced.watchlist.length, 2);
    assert.equal(synced.searchHistoryByProfile.default.length, 2);
    assert.equal(synced.mergedCoins, 10);
    assert.equal(synced.wallet.balance, 10);

    await assert.rejects(
      () => deleteViewerProfile({ userId, profileId: 'default' }),
      (err) => err instanceof HttpError && err.statusCode === 400
    );

    const deletedProfile = await deleteViewerProfile({ userId, profileId: 'local-profile' });
    assert.deepEqual(deletedProfile, { deleted: true });

    await deleteWatchProgress({ userId, profileId: 'default', episodeId: 'ep-cloud-newer' });
    const afterSingleDel = await listContinueWatching({ userId, profileId: 'default' });
    assert.equal(afterSingleDel.some((item) => item.episodeId === 'ep-cloud-newer'), false);

    await clearWatchProgress({ userId, profileId: 'default' });
    assert.deepEqual(await listContinueWatching({ userId, profileId: 'default' }), []);

    await removeFromWatchlist({ userId, profileId: 'default', titleId: 'local-title' });
    assert.equal((await listWatchlist({ userId, profileId: 'default' })).length, 1);

    await clearSearchHistory({ userId, profileId: 'default', queryText: 'anime 2026' });
    assert.equal((await listSearchHistory({ userId, profileId: 'default' })).length, 1);

    await clearSearchHistory({ userId, profileId: 'default' });
    assert.deepEqual(await listSearchHistory({ userId, profileId: 'default' }), []);

    const profilesLeft = await listViewerProfiles({ userId });
    assert.equal(profilesLeft.some((p) => p.profileId === 'local-profile'), false);

    const settingsRead = await getUserAppSettings({ userId });
    assert.equal(settingsRead.hasKidsPin, true);
  } finally {
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalRest;
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test('addToWatchlist preserves string and object titles and getWatchProgressByEpisode returns saved progress', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'activity-watchlist-ep-'));
  const originalFetch = globalThis.fetch;
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalRest = env.supabaseRestEnabled;
  const originalUrl = env.supabaseUrl;
  const originalKey = env.supabasePublishableKey;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;

  try {
    const userId = 'user-wl-01';

    await addToWatchlist({
      userId,
      profileId: 'default',
      titleId: 'obj-movie-1',
      titleSlug: 'obj-movie-1',
      title: {
        id: 'obj-movie-1',
        slug: 'obj-movie-1',
        type: 'series',
        title: 'Object Series Title',
        posterUrl: 'https://cdn.example.com/obj.jpg',
      },
    });

    await addToWatchlist({
      userId,
      profileId: 'default',
      titleId: 'str-movie-2',
      titleSlug: 'str-movie-2',
      title: 'String Movie Title',
      type: 'series',
      posterUrl: 'https://cdn.example.com/str.jpg',
    });

    await addToWatchlist({
      userId,
      profileId: 'default',
      titleId: 'str-movie-3',
      titleSlug: 'str-movie-3',
      title: 'Default Type Movie',
    });

    const items = await listWatchlist({ userId, profileId: 'default' });
    const objItem = items.find((i) => i.id === 'obj-movie-1');
    const strItem = items.find((i) => i.id === 'str-movie-2');
    const defItem = items.find((i) => i.id === 'str-movie-3');

    assert.equal(objItem.title, 'Object Series Title');
    assert.equal(objItem.type, 'series');
    assert.equal(objItem.posterUrl, 'https://cdn.example.com/obj.jpg');

    assert.equal(strItem.title, 'String Movie Title');
    assert.equal(strItem.type, 'series');
    assert.equal(strItem.posterUrl, 'https://cdn.example.com/str.jpg');

    assert.equal(defItem.title, 'Default Type Movie');
    assert.equal(defItem.type, 'movie');

    await upsertWatchProgress({
      userId,
      profileId: 'kids-1',
      episodeId: 'ep-abc-1',
      titleId: 'title-abc',
      titleSlug: 'title-abc',
      title: 'Kids Show',
      episodeTitle: 'Tập 1',
      positionSeconds: 325,
      durationSeconds: 1200,
    });

    const foundLocal = await getWatchProgressByEpisode({
      userId,
      profileId: 'kids-1',
      episodeId: 'ep-abc-1',
    });
    assert.equal(foundLocal?.positionSeconds, 325);
    assert.equal(foundLocal?.profileId, 'kids-1');

    const wrongProfile = await getWatchProgressByEpisode({
      userId,
      profileId: 'default',
      episodeId: 'ep-abc-1',
    });
    assert.equal(wrongProfile, null);

    env.supabaseRestEnabled = true;
    env.supabaseUrl = 'https://cloud.supabase.test';
    env.supabasePublishableKey = 'sb_publishable_key';

    globalThis.fetch = async (url, init) => {
      const parsed = new URL(url);
      assert.equal(parsed.pathname, '/rest/v1/live_watch_progress');
      assert.equal(parsed.searchParams.get('user_id'), `eq.${userId}`);
      assert.equal(parsed.searchParams.get('profile_id'), 'eq.kids-1');
      assert.equal(parsed.searchParams.get('episode_id'), 'eq.ep-cloud-1');
      assert.equal(parsed.searchParams.get('limit'), '1');
      assert.equal(init.headers.Authorization, 'Bearer cloud-jwt');
      return jsonResponse([
        {
          episode_id: 'ep-cloud-1',
          title_id: 'title-cloud',
          title_slug: 'title-cloud',
          episode_slug: 'tap-1',
          title_name: 'Cloud Title',
          episode_title: 'Tập 1',
          position_seconds: 440,
          duration_seconds: 1000,
          completed: false,
          updated_at: '2026-10-15T12:00:00.000Z',
          profile_id: 'kids-1',
        },
      ]);
    };

    const foundCloud = await getWatchProgressByEpisode({
      userId,
      profileId: 'kids-1',
      episodeId: 'ep-cloud-1',
      accessToken: 'cloud-jwt',
    });
    assert.equal(foundCloud?.episodeId, 'ep-cloud-1');
    assert.equal(foundCloud?.positionSeconds, 440);
  } finally {
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalRest;
    env.supabaseUrl = originalUrl;
    env.supabasePublishableKey = originalKey;
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});
