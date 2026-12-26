import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { closeAllSseConnections, subscribeUserEvents } from '../../common/events.bus.js';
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
  WATCH_COMPLETION_RATIO,
  addSearchHistory,
  addToWatchlist,
  clearSearchHistory,
  clearWatchProgress,
  deleteUserCollection,
  deleteViewerProfile,
  deleteWatchProgress,
  getUserAppSettings,
  getWatchProgressByEpisode,
  listContinueWatching,
  listSearchHistory,
  listUserCollections,
  listViewerProfiles,
  listWatchlist,
  removeFromWatchlist,
  syncUserBootstrap,
  updateUserAppSettings,
  upsertUserCollection,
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

test('upsertWatchProgress enforces LWW updated_at, preserves metadata, and uses WATCH_COMPLETION_RATIO 0.95', async () => {
  assert.equal(WATCH_COMPLETION_RATIO, 0.95);
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'movie-activity-lww-'));
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalRest = env.supabaseRestEnabled;
  const originalUrl = env.supabaseUrl;
  const originalKey = env.supabasePublishableKey;
  const originalFetch = globalThis.fetch;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;

  try {
    const userId = 'user-lww-1';
    const initial = await upsertWatchProgress({
      userId,
      profileId: 'default',
      episodeId: 'ep-lww-1',
      titleId: 'title-lww',
      titleSlug: 'lww-film',
      episodeSlug: 'tap-1',
      title: 'Conan Movie 28',
      episodeTitle: 'Tập 1',
      posterUrl: 'https://cdn.example.com/conan-28.jpg',
      backdropUrl: 'https://cdn.example.com/conan-28-bg.jpg',
      posterAspect: 'portrait',
      positionSeconds: 600,
      durationSeconds: 1000,
      updatedAt: '2026-12-10T10:00:00.000Z',
    });
    assert.equal(initial.saved, true);
    assert.equal(initial.item.completed, false);

    const completedBeat = await upsertWatchProgress({
      userId,
      profileId: 'default',
      episodeId: 'ep-lww-1',
      titleId: 'title-lww',
      titleSlug: 'lww-film',
      episodeSlug: '',
      title: '',
      episodeTitle: '',
      posterUrl: null,
      positionSeconds: 950,
      durationSeconds: 0,
      updatedAt: '2026-12-10T10:05:00.000Z',
    });
    assert.equal(completedBeat.saved, true);
    assert.equal(completedBeat.item.completed, true);
    assert.equal(completedBeat.item.positionSeconds, 950);
    assert.equal(completedBeat.item.durationSeconds, 1000);
    assert.equal(completedBeat.item.title, 'Conan Movie 28');
    assert.equal(completedBeat.item.episodeTitle, 'Tập 1');
    assert.equal(completedBeat.item.episodeSlug, 'tap-1');
    assert.equal(completedBeat.item.posterUrl, 'https://cdn.example.com/conan-28.jpg');
    assert.equal(completedBeat.item.backdropUrl, 'https://cdn.example.com/conan-28-bg.jpg');

    const rewound = await upsertWatchProgress({
      userId,
      profileId: 'default',
      episodeId: 'ep-lww-1',
      titleId: 'title-lww',
      titleSlug: 'lww-film',
      positionSeconds: 949,
      durationSeconds: 1000,
      updatedAt: '2026-12-10T10:06:00.000Z',
    });
    assert.equal(rewound.saved, true);
    assert.equal(rewound.item.completed, false);
    assert.equal(rewound.item.positionSeconds, 949);

    const staleWrite = await upsertWatchProgress({
      userId,
      profileId: 'default',
      episodeId: 'ep-lww-1',
      titleId: 'title-lww',
      titleSlug: 'lww-film',
      positionSeconds: 120,
      durationSeconds: 1000,
      updatedAt: '2026-12-10T09:00:00.000Z',
    });
    assert.equal(staleWrite.saved, false);
    assert.equal(staleWrite.stale, true);
    assert.equal(staleWrite.item.positionSeconds, 949);
    assert.equal(staleWrite.item.updatedAt, '2026-12-10T10:06:00.000Z');

    env.supabaseRestEnabled = true;
    env.supabaseUrl = 'https://lww-rest.supabase.test';
    env.supabasePublishableKey = 'sb_publishable_key';

    const writeCalls = [];
    let cloudRow = {
      user_id: userId,
      profile_id: 'default',
      episode_id: 'ep-cloud-lww',
      title_id: 'title-cloud',
      title_slug: 'cloud-film',
      episode_slug: 'tap-3',
      title_name: 'Cloud Movie',
      episode_title: 'Tập 3',
      poster_url: 'https://cdn.example.com/cloud.jpg',
      position_seconds: 500,
      duration_seconds: 1200,
      completed: false,
      updated_at: '2026-12-10T10:05:00.000Z',
    };

    globalThis.fetch = async (url, init) => {
      const parsed = new URL(url);
      if (parsed.pathname === '/rest/v1/rpc/rpc_upsert_watch_progress') {
        return jsonResponse({ message: 'function not found' }, 404);
      }
      if (parsed.pathname === '/rest/v1/live_watch_progress' && init.method === 'GET') {
        return jsonResponse([cloudRow]);
      }
      if (
        parsed.pathname === '/rest/v1/live_watch_progress' &&
        (init.method === 'POST' || init.method === 'PATCH')
      ) {
        const body = JSON.parse(init.body);
        writeCalls.push(body);
        cloudRow = { ...cloudRow, ...body };
        return jsonResponse([cloudRow]);
      }
      throw new Error(`Unexpected request: ${init.method} ${parsed.pathname}`);
    };

    const staleCloudRes = await upsertWatchProgress({
      userId,
      profileId: 'default',
      episodeId: 'ep-cloud-lww',
      titleId: 'title-cloud',
      titleSlug: 'cloud-film',
      positionSeconds: 80,
      durationSeconds: 1200,
      updatedAt: '2026-12-10T09:00:00.000Z',
      accessToken: 'rest-jwt',
    });
    assert.equal(writeCalls.length, 0);
    assert.equal(staleCloudRes.saved, false);
    assert.equal(staleCloudRes.stale, true);
    assert.equal(staleCloudRes.item.positionSeconds, 500);

    const newerBlankRes = await upsertWatchProgress({
      userId,
      profileId: 'default',
      episodeId: 'ep-cloud-lww',
      titleId: 'title-cloud',
      titleSlug: 'cloud-film',
      title: '',
      episodeTitle: '',
      posterUrl: null,
      positionSeconds: 1140,
      durationSeconds: 0,
      updatedAt: '2026-12-10T10:10:00.000Z',
      accessToken: 'rest-jwt',
    });
    assert.equal(writeCalls.length, 1);
    assert.equal(writeCalls[0].title_name, 'Cloud Movie');
    assert.equal(writeCalls[0].episode_title, 'Tập 3');
    assert.equal(writeCalls[0].poster_url, 'https://cdn.example.com/cloud.jpg');
    assert.equal(writeCalls[0].duration_seconds, 1200);
    assert.equal(writeCalls[0].completed, true);
    assert.equal(newerBlankRes.saved, true);
    assert.equal(newerBlankRes.item.completed, true);
    assert.equal(newerBlankRes.item.posterUrl, 'https://cdn.example.com/cloud.jpg');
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

test('syncUserBootstrap honors activeProfileId switch back to default and syncs tombstones', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'movie-activity-tombstones-'));
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalRest = env.supabaseRestEnabled;
  const originalUrl = env.supabaseUrl;
  const originalKey = env.supabasePublishableKey;
  const originalFetch = globalThis.fetch;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;

  try {
    const userId = 'user-tomb-1';

    await upsertViewerProfile({ userId, profileId: 'kids-1', name: 'Kids' });
    await upsertWatchProgress({
      userId,
      profileId: 'default',
      episodeId: 'ep-del-1',
      titleId: 'title-del-1',
      titleSlug: 'del-film-1',
      title: 'Deleted Movie',
      positionSeconds: 100,
      durationSeconds: 1000,
      updatedAt: '2026-12-10T08:00:00.000Z',
    });
    await addToWatchlist({
      userId,
      profileId: 'default',
      titleId: 'del-wl-1',
      titleSlug: 'del-wl-1',
      title: 'Deleted Watchlist Film',
    });

    await deleteWatchProgress({ userId, profileId: 'default', episodeId: 'ep-del-1' });
    await removeFromWatchlist({ userId, profileId: 'default', titleId: 'del-wl-1' });
    await deleteViewerProfile({ userId, profileId: 'kids-1' });
    await updateUserAppSettings({
      userId,
      activeProfileId: 'default',
      updatedAt: '2026-12-15T12:00:00.000Z',
    });

    const localAfterDeletes = await listContinueWatching({ userId, profileId: 'default' });
    assert.equal(localAfterDeletes.length, 0);

    env.supabaseRestEnabled = true;
    env.supabaseUrl = 'https://tomb-rest.supabase.test';
    env.supabasePublishableKey = 'sb_publishable_key';

    const restDeletes = [];
    const restPosts = [];
    let cloudProfiles = [
      {
        profile_id: 'default',
        name: 'Mặc định',
        avatar_color_hex: 0xe50914,
        is_kids: false,
        updated_at: '2026-12-01T00:00:00.000Z',
      },
      {
        profile_id: 'kids-1',
        name: 'Kids',
        avatar_color_hex: 0xe50914,
        is_kids: false,
        updated_at: '2026-12-01T00:00:00.000Z',
      },
    ];
    let cloudWatchlist = [
      {
        profile_id: 'default',
        title_id: 'del-wl-1',
        title_slug: 'del-wl-1',
        title_json: { title: 'Deleted Watchlist Film', slug: 'del-wl-1', type: 'movie' },
        saved_at: '2026-12-01T00:00:00.000Z',
      },
    ];
    let cloudProgress = [
      {
        profile_id: 'default',
        episode_id: 'ep-del-1',
        title_id: 'title-del-1',
        title_slug: 'del-film-1',
        title_name: 'Deleted Movie',
        position_seconds: 100,
        duration_seconds: 1000,
        completed: false,
        updated_at: '2026-12-01T00:00:00.000Z',
      },
    ];
    let cloudSettings = {
      settings_json: { theme: 'dark' },
      active_profile_id: 'kids-1',
      kids_pin_hash: null,
      updated_at: '2026-12-01T00:00:00.000Z',
    };
    const cloudTombstones = [
      {
        entity_type: 'watch_progress',
        profile_id: 'default',
        entity_id: 'ep-killed-by-cloud',
        deleted_at: '2026-12-16T00:00:00.000Z',
      },
    ];

    globalThis.fetch = async (url, init) => {
      const parsed = new URL(url);
      const pathname = parsed.pathname;
      const method = init.method || 'GET';

      if (pathname === '/rest/v1/rpc/rpc_sync_bootstrap_merge') {
        return jsonResponse({ message: 'rpc unavailable' }, 404);
      }

      if (method === 'GET') {
        if (pathname === '/rest/v1/viewer_profiles') {
          return jsonResponse(cloudProfiles);
        }
        if (pathname === '/rest/v1/user_app_settings') {
          return jsonResponse([cloudSettings]);
        }
        if (pathname === '/rest/v1/live_watchlist') {
          return jsonResponse(cloudWatchlist);
        }
        if (pathname === '/rest/v1/live_watch_progress') {
          return jsonResponse(cloudProgress);
        }
        if (pathname === '/rest/v1/user_search_history') {
          return jsonResponse([]);
        }
        if (pathname === '/rest/v1/sync_tombstones') {
          return jsonResponse(cloudTombstones);
        }
      }

      if (method === 'DELETE') {
        const qs = parsed.searchParams.toString();
        restDeletes.push(`${pathname}?${qs}`);
        if (pathname === '/rest/v1/live_watch_progress') {
          const epFilter = parsed.searchParams.get('episode_id') || '';
          const targetId = epFilter.replace(/^eq\./, '');
          cloudProgress = cloudProgress.filter((p) => p.episode_id !== targetId);
        } else if (pathname === '/rest/v1/live_watchlist') {
          cloudWatchlist = [];
        } else if (pathname === '/rest/v1/viewer_profiles') {
          const pidFilter = parsed.searchParams.get('profile_id') || '';
          const targetId = pidFilter.replace(/^eq\./, '');
          cloudProfiles = cloudProfiles.filter((p) => p.profile_id !== targetId);
        }
        return jsonResponse([]);
      }

      if (method === 'POST') {
        const body = JSON.parse(init.body);
        restPosts.push({ pathname, body });
        if (pathname === '/rest/v1/user_app_settings') {
          cloudSettings = {
            ...cloudSettings,
            ...body,
          };
          return jsonResponse([cloudSettings]);
        }
        if (pathname === '/rest/v1/sync_tombstones') {
          for (const row of Array.isArray(body) ? body : [body]) {
            cloudTombstones.push(row);
          }
          return jsonResponse(Array.isArray(body) ? body : [body]);
        }
        return jsonResponse(Array.isArray(body) ? body : [body]);
      }

      return jsonResponse([]);
    };

    const bootstrapRes = await syncUserBootstrap({
      userId,
      accessToken: 'tomb-jwt',
      activeProfileId: 'default',
      settings: { theme: 'dark' },
      settingsUpdatedAt: '2026-12-15T12:00:00.000Z',
      watchProgress: [
        {
          profileId: 'default',
          episodeId: 'ep-killed-by-cloud',
          titleId: 't-cloud-del',
          titleSlug: 'cloud-del',
          title: 'Should Be Killed',
          positionSeconds: 200,
          durationSeconds: 1000,
          updatedAt: '2026-12-10T00:00:00.000Z',
        },
      ],
      tombstones: [
        {
          entityType: 'watch_progress',
          profileId: 'default',
          entityId: 'ep-del-1',
          deletedAt: '2026-12-15T10:00:00.000Z',
        },
        {
          entityType: 'watchlist',
          profileId: 'default',
          entityId: 'del-wl-1',
          deletedAt: '2026-12-15T10:00:00.000Z',
        },
        {
          entityType: 'viewer_profile',
          profileId: 'kids-1',
          entityId: 'kids-1',
          deletedAt: '2026-12-15T10:00:00.000Z',
        },
      ],
    });

    assert.equal(bootstrapRes.activeProfileId, 'default');
    assert.ok(
      !bootstrapRes.watchProgress.some(
        (p) => p.episodeId === 'ep-del-1' || p.episodeId === 'ep-killed-by-cloud'
      )
    );
    assert.ok(!bootstrapRes.watchlist.some((w) => w.slug === 'del-wl-1' || w.id === 'del-wl-1'));
    assert.ok(!bootstrapRes.profiles.some((p) => p.profileId === 'kids-1'));
    assert.ok(restDeletes.some((d) => d.includes('/rest/v1/live_watch_progress') && d.includes('ep-del-1')));
    assert.ok(restDeletes.some((d) => d.includes('/rest/v1/live_watchlist') && d.includes('del-wl-1')));
    assert.ok(restDeletes.some((d) => d.includes('/rest/v1/viewer_profiles') && d.includes('kids-1')));
    assert.ok(Array.isArray(bootstrapRes.tombstones));
    assert.ok(bootstrapRes.tombstones.some((t) => t.entityId === 'ep-del-1'));
    assert.ok(bootstrapRes.tombstones.some((t) => t.entityId === 'ep-killed-by-cloud'));
    assert.ok(restPosts.some((p) => p.pathname === '/rest/v1/sync_tombstones'));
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

test('listContinueWatching normalizes raw Chinese episodeTitle and recovers blank title from slug', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'activity-norm-cw-'));
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalRest = env.supabaseRestEnabled;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;

  try {
    const userId = 'norm-cw-user';
    await upsertWatchProgress({
      userId,
      profileId: 'default',
      episodeId: 'ep-cn-1',
      titleSlug: 'ai:cn~wujin~177785',
      title: 'Tôi nuôi một công chúa bằng cách làm nông',
      episodeTitle: '全集',
      positionSeconds: 2856,
      durationSeconds: 3600,
    });
    await upsertWatchProgress({
      userId,
      profileId: 'default',
      episodeId: 'ep-cn-2',
      titleSlug: 'co-tich-mua-dong',
      episodeSlug: 'ep-3',
      title: '',
      episodeTitle: 'HD国语',
      positionSeconds: 13,
      durationSeconds: 1200,
    });

    const items = await listContinueWatching({ userId, profileId: 'default' });
    const item1 = items.find((i) => i.episodeId === 'ep-cn-1');
    const item2 = items.find((i) => i.episodeId === 'ep-cn-2');

    assert.equal(item1.episodeTitle, 'Full');
    assert.equal(item2.title, 'Co Tich Mua Dong');
    assert.equal(item2.episodeTitle, 'Tập 3 (Tiếng Trung)');
  } finally {
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalRest;
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test('activity.service syncs UserCollections CRUD, LWW + tombstones, watchHistoryPausedByProfile, per-profile pinHash/maxMaturity, and SSE sync_invalidated events', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'activity-collections-sync-'));
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalRest = env.supabaseRestEnabled;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;

  const userId = 'user-collections-1';
  const sseChunks = [];
  const sseEmitter = new EventEmitter();
  const mockSseRes = {
    headersSent: false,
    writableEnded: false,
    destroyed: false,
    setHeader() {},
    flushHeaders() {
      this.headersSent = true;
    },
    write(chunk) {
      sseChunks.push(String(chunk));
      return true;
    },
    end() {
      this.writableEnded = true;
      sseEmitter.emit('close');
    },
    on(evt, fn) {
      sseEmitter.on(evt, fn);
    },
    off(evt, fn) {
      sseEmitter.off(evt, fn);
    },
  };
  const unsubscribe = subscribeUserEvents(userId, mockSseRes);

  try {
    const kidsProfile = await upsertViewerProfile({
      userId,
      profileId: 'kids-a',
      name: 'Bé Bi',
      isKids: true,
      pinHash: 'sha256:kids-pin-1',
      updatedAt: '2026-12-20T10:00:00.000Z',
    });
    assert.equal(kidsProfile.maxMaturity, 'kids');
    assert.equal(kidsProfile.pinHash, 'sha256:kids-pin-1');

    const adultDefault = await upsertViewerProfile({
      userId,
      profileId: 'adult-a',
      name: 'Người lớn',
      isKids: false,
      updatedAt: '2026-12-20T10:00:00.000Z',
    });
    assert.equal(adultDefault.maxMaturity, 'adult');
    assert.equal(adultDefault.pinHash, null);

    const teenProfile = await upsertViewerProfile({
      userId,
      profileId: 'teen-a',
      name: 'Minh',
      isKids: false,
      maxMaturity: 'teen',
      pinHash: 'sha256:teen-pin-2',
      updatedAt: '2026-12-20T10:00:00.000Z',
    });
    assert.equal(teenProfile.maxMaturity, 'teen');
    assert.equal(teenProfile.pinHash, 'sha256:teen-pin-2');

    await assert.rejects(
      () =>
        upsertViewerProfile({
          userId,
          profileId: 'bad-mat',
          name: 'Bad',
          maxMaturity: 'invalid-tier',
        }),
      (err) => err instanceof HttpError && err.statusCode === 400
    );

    const createdCol = await upsertUserCollection({
      userId,
      profileId: 'default',
      collectionId: 'col-weekend',
      name: 'Phim Cuối Tuần',
      titleSlugs: ['phim-1', 'phim-2', 'phim-1'],
      updatedAt: '2026-12-20T10:00:00.000Z',
    });
    assert.deepEqual(createdCol.titleSlugs, ['phim-1', 'phim-2']);
    assert.equal(createdCol.deletedAt, null);

    const staleWrite = await upsertUserCollection({
      userId,
      profileId: 'default',
      collectionId: 'col-weekend',
      name: 'Old Name',
      titleSlugs: ['phim-old'],
      updatedAt: '2026-12-19T08:00:00.000Z',
    });
    assert.equal(staleWrite.name, 'Phim Cuối Tuần');

    await upsertUserCollection({
      userId,
      profileId: 'default',
      collectionId: 'col-to-delete',
      name: 'Sắp Xóa',
      titleSlugs: ['phim-x'],
      updatedAt: '2026-12-20T10:00:00.000Z',
    });

    const bootstrap = await syncUserBootstrap({
      userId,
      activeProfileId: 'teen-a',
      settings: { theme: 'dark' },
      settingsUpdatedAt: '2026-12-21T12:00:00.000Z',
      watchHistoryPausedByProfile: {
        default: true,
        'teen-a': false,
        'ghost-deleted-profile': true,
      },
      profiles: [
        {
          profileId: 'default',
          name: 'Mặc định',
          isKids: false,
          updatedAt: '2026-12-21T10:00:00.000Z',
        },
        {
          profileId: 'teen-a',
          name: 'Minh Updated',
          isKids: false,
          pinHash: 'sha256:teen-pin-new',
          maxMaturity: 'teen',
          updatedAt: '2026-12-21T11:00:00.000Z',
        },
      ],
      collections: [
        {
          id: 'col-weekend',
          profileId: 'default',
          name: 'Phim Cuối Tuần VIP',
          titleSlugs: ['phim-1', 'phim-2', 'phim-3'],
          createdAt: '2026-12-20T10:00:00.000Z',
          updatedAt: '2026-12-21T11:00:00.000Z',
          deletedAt: null,
        },
        {
          id: 'col-to-delete',
          profileId: 'default',
          name: 'Sắp Xóa',
          titleSlugs: ['phim-x'],
          createdAt: '2026-12-20T10:00:00.000Z',
          updatedAt: '2026-12-21T11:30:00.000Z',
          deletedAt: '2026-12-21T11:30:00.000Z',
        },
      ],
    });

    assert.deepEqual(bootstrap.watchHistoryPausedByProfile, {
      default: true,
      'teen-a': false,
    });
    assert.equal(bootstrap.collections.length, 1);
    assert.equal(bootstrap.collections[0].id, 'col-weekend');
    assert.equal(bootstrap.collections[0].name, 'Phim Cuối Tuần VIP');
    assert.deepEqual(bootstrap.collections[0].titleSlugs, ['phim-1', 'phim-2', 'phim-3']);

    const profilesAfter = await listViewerProfiles({ userId });
    const teenAfter = profilesAfter.find((p) => p.profileId === 'teen-a');
    assert.equal(teenAfter.name, 'Minh Updated');
    assert.equal(teenAfter.pinHash, 'sha256:teen-pin-new');
    assert.equal(teenAfter.maxMaturity, 'teen');

    const afterStaleResurrect = await syncUserBootstrap({
      userId,
      collections: [
        {
          id: 'col-to-delete',
          profileId: 'default',
          name: 'Zombie',
          titleSlugs: ['phim-x'],
          updatedAt: '2026-12-20T12:00:00.000Z',
        },
      ],
    });
    assert.equal(afterStaleResurrect.collections.some((c) => c.id === 'col-to-delete'), false);

    await deleteUserCollection({ userId, profileId: 'default', collectionId: 'col-weekend' });
    const remainingCols = await listUserCollections({ userId, profileId: 'default' });
    assert.equal(remainingCols.length, 0);

    await new Promise((resolve) => setTimeout(resolve, 25));
    const sseText = sseChunks.join('');
    assert.match(sseText, /event: sync_invalidated/);
    assert.match(sseText, /"scope":"profiles"/);
    assert.match(sseText, /"scope":"collections"/);
    assert.match(sseText, /"scope":"bootstrap"/);
  } finally {
    unsubscribe();
    closeAllSseConnections();
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalRest;
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test('updateUserAppSettings and syncUserBootstrap preserve explicit null clears without resurrecting stale cloud values', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'activity-settings-null-'));
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalRest = env.supabaseRestEnabled;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;

  try {
    const userId = 'user-null-settings-1';

    await updateUserAppSettings({
      userId,
      settings: {
        language: 'vi',
        quietHoursStartHour: 22,
        quietHoursEndHour: 7,
      },
      updatedAt: '2026-12-20T10:00:00.000Z',
    });

    // Clearing quiet hours explicitly with null keeps them null in storage
    const cleared = await updateUserAppSettings({
      userId,
      settings: {
        quietHoursStartHour: null,
        quietHoursEndHour: null,
      },
      updatedAt: '2026-12-20T11:00:00.000Z',
    });
    assert.equal(cleared.settings.language, 'vi');
    assert.equal(cleared.settings.quietHoursStartHour, null);
    assert.equal(cleared.settings.quietHoursEndHour, null);

    // Older device still carrying stale 22..7 syncs later -> cloud null wins and does not resurrect
    const olderSync = await syncUserBootstrap({
      userId,
      settings: {
        quietHoursStartHour: 22,
        quietHoursEndHour: 7,
        preferredQuality: '1080p',
      },
      settingsUpdatedAt: '2026-12-20T09:00:00.000Z',
    });
    assert.equal(olderSync.settings.quietHoursStartHour, null);
    assert.equal(olderSync.settings.quietHoursEndHour, null);
    assert.equal(olderSync.settings.preferredQuality, '1080p');

    // Re-enabling then clearing via syncUserBootstrap with newer timestamp clears cloud values
    await updateUserAppSettings({
      userId,
      settings: { quietHoursStartHour: 23, quietHoursEndHour: 6 },
      updatedAt: '2026-12-20T12:00:00.000Z',
    });
    const newerClearSync = await syncUserBootstrap({
      userId,
      settings: { quietHoursStartHour: null, quietHoursEndHour: null },
      settingsUpdatedAt: '2026-12-20T13:00:00.000Z',
    });
    assert.equal(newerClearSync.settings.quietHoursStartHour, null);
    assert.equal(newerClearSync.settings.quietHoursEndHour, null);

    const stored = await getUserAppSettings({ userId });
    assert.equal(stored.settings.quietHoursStartHour, null);
    assert.equal(stored.settings.quietHoursEndHour, null);
  } finally {
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalRest;
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});
