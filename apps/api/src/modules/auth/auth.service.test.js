import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { exportJWK, generateKeyPair, SignJWT } from 'jose';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  deleteOwnAccountData,
  getLocalProfileOverride,
  updateUserProfile,
} from './auth.service.js';
import {
  invalidateUserProfileCache,
  verifyAndLoadUser,
} from './supabase-auth.middleware.js';
import {
  isDeviceRevoked,
  listUserDevices,
  MAX_ACTIVE_DEVICES,
  registerUserDevice,
  revokeUserDevice,
} from './devices.service.js';
import {
  listNotifications,
  listTitleReminders,
  upsertTitleReminder,
} from '../notifications/notifications.service.js';
import {
  listViewerProfiles,
  listWatchlist,
  upsertWatchProgress,
  upsertViewerProfile,
  addToWatchlist,
} from '../activity/activity.service.js';

test('auth.service persists local profile overrides and validates profile fields', async () => {
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'auth-profile-test-'));
  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;

  try {
    const baseUser = {
      id: '11111111-1111-1111-1111-111111111111',
      email: 'viewer@example.com',
      displayName: 'Initial Name',
      avatarUrl: null,
      role: 'viewer',
    };

    await assert.rejects(
      () => updateUserProfile({ user: baseUser, displayName: '   ' }),
      (err) => err instanceof HttpError && err.statusCode === 400
    );

    await assert.rejects(
      () => updateUserProfile({ user: baseUser, displayName: 'x'.repeat(61) }),
      (err) => err instanceof HttpError && err.statusCode === 400
    );

    await assert.rejects(
      () => updateUserProfile({ user: baseUser, avatarUrl: 'ftp://example.com/avatar.png' }),
      (err) => err instanceof HttpError && err.statusCode === 400
    );

    const updated = await updateUserProfile({
      user: baseUser,
      displayName: 'Nguyen Van A',
      avatarUrl: 'https://cdn.example.com/avatars/a.png',
    });

    assert.deepEqual(updated, {
      id: baseUser.id,
      email: baseUser.email,
      displayName: 'Nguyen Van A',
      avatarUrl: 'https://cdn.example.com/avatars/a.png',
      role: 'viewer',
    });

    const override = await getLocalProfileOverride(baseUser.id);
    assert.equal(override.displayName, 'Nguyen Van A');
    assert.equal(override.avatarUrl, 'https://cdn.example.com/avatars/a.png');

    const clearedAvatar = await updateUserProfile({
      user: updated,
      avatarUrl: '',
    });
    assert.equal(clearedAvatar.displayName, 'Nguyen Van A');
    assert.equal(clearedAvatar.avatarUrl, null);

    const clearedName = await updateUserProfile({
      user: clearedAvatar,
      displayName: null,
    });
    assert.equal(clearedName.displayName, null);
  } finally {
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('devices.service persists, lists, and revokes devices with ownership checks when DATABASE_URL is unset', async () => {
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'devices-test-'));
  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;

  const userA = '11111111-1111-1111-1111-111111111111';
  const userB = '22222222-2222-2222-2222-222222222222';

  try {
    const device1 = await registerUserDevice({
      userId: userA,
      deviceFingerprint: 'win-desktop-01',
      platform: 'windows',
      deviceName: 'Windows PC',
    });
    assert.equal(device1.platform, 'windows');
    assert.equal(device1.revokedAt, null);

    const refreshed = await registerUserDevice({
      userId: userA,
      deviceFingerprint: 'win-desktop-01',
      platform: 'windows',
      deviceName: 'Windows Workstation',
    });
    assert.equal(refreshed.id, device1.id);
    assert.equal(refreshed.deviceName, 'Windows Workstation');

    await registerUserDevice({
      userId: userB,
      deviceFingerprint: 'android-phone-01',
      platform: 'android',
      deviceName: 'Pixel',
    });

    const userAList = await listUserDevices(userA);
    assert.equal(userAList.length, 1);
    assert.equal(userAList[0].id, device1.id);

    await assert.rejects(
      () => revokeUserDevice({ userId: userA, deviceId: 'not-a-uuid' }),
      (err) => err instanceof HttpError && err.statusCode === 400
    );

    await assert.rejects(
      () => revokeUserDevice({ userId: userB, deviceId: device1.id }),
      (err) => err instanceof HttpError && err.statusCode === 404
    );

    await assert.rejects(
      () => revokeUserDevice({ userId: userA, deviceId: crypto.randomUUID() }),
      (err) => err instanceof HttpError && err.statusCode === 404
    );

    const revoked = await revokeUserDevice({ userId: userA, deviceId: device1.id });
    assert.deepEqual(revoked, { revoked: true });

    const afterRevoke = await listUserDevices(userA);
    assert.ok(afterRevoke[0].revokedAt !== null);
    assert.equal(await isDeviceRevoked({ userId: userA, deviceFingerprint: 'win-desktop-01' }), true);

    await assert.rejects(
      () =>
        registerUserDevice({
          userId: userA,
          deviceFingerprint: 'win-desktop-01',
          platform: 'windows',
          deviceName: 'Re-register Attempt',
        }),
      (err) => err instanceof HttpError && err.statusCode === 403
    );

    const registeredIds = [];
    for (let i = 1; i <= MAX_ACTIVE_DEVICES; i += 1) {
      const dev = await registerUserDevice({
        userId: userA,
        deviceFingerprint: `active-dev-${i}`,
        platform: 'android',
        deviceName: `Phone ${i}`,
      });
      registeredIds.push(dev.id);
    }

    await assert.rejects(
      () =>
        registerUserDevice({
          userId: userA,
          deviceFingerprint: 'active-dev-11',
          platform: 'android',
          deviceName: 'Phone 11',
        }),
      (err) => err instanceof HttpError && err.statusCode === 429
    );

    await revokeUserDevice({ userId: userA, deviceId: registeredIds[0] });
    const replacement = await registerUserDevice({
      userId: userA,
      deviceFingerprint: 'active-dev-11',
      platform: 'android',
      deviceName: 'Phone 11',
    });
    assert.equal(replacement.deviceFingerprint, 'active-dev-11');
  } finally {
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('updateUserProfile calls rpc_upsert_own_profile and verifyAndLoadUser prioritizes display_name cleanly', async () => {
  const originalFetch = globalThis.fetch;
  const originalHasDb = env.hasDatabaseUrl;
  const originalRest = env.supabaseRestEnabled;
  const originalUrl = env.supabaseUrl;
  const originalKey = env.supabasePublishableKey;
  const originalAud = env.supabaseJwtAud;

  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = true;
  env.supabaseUrl = 'https://cloud-auth.supabase.test';
  env.supabasePublishableKey = 'sb_publishable_key';
  env.supabaseJwtAud = 'authenticated';

  try {
    let rpcPayload = null;
    globalThis.fetch = async (url, init) => {
      assert.equal(url, 'https://cloud-auth.supabase.test/rest/v1/rpc/rpc_upsert_own_profile');
      assert.equal(init.method, 'POST');
      assert.equal(init.headers.Authorization, 'Bearer admin-jwt');
      rpcPayload = JSON.parse(init.body);
      return new Response(
        JSON.stringify({
          id: 'admin-user-1',
          display_name: rpcPayload.p_display_name,
          avatar_url: rpcPayload.p_avatar_url,
          role: 'admin',
        }),
        { status: 200, headers: { 'content-type': 'application/json' } }
      );
    };

    const updatedAdmin = await updateUserProfile({
      user: {
        id: 'admin-user-1',
        email: 'admin@example.com',
        displayName: 'Old Admin',
        avatarUrl: null,
        role: 'admin',
      },
      displayName: 'New Admin Name',
      avatarUrl: 'https://cdn.example.com/admin.png',
      accessToken: 'admin-jwt',
    });

    assert.deepEqual(rpcPayload, {
      p_display_name: 'New Admin Name',
      p_avatar_url: 'https://cdn.example.com/admin.png',
    });
    assert.equal(updatedAdmin.displayName, 'New Admin Name');
    assert.equal(updatedAdmin.role, 'admin');

    const { publicKey, privateKey } = await generateKeyPair('ES256');
    const jwk = await exportJWK(publicKey);
    jwk.kid = 'test-key-1';
    jwk.alg = 'ES256';
    jwk.use = 'sig';

    const jwtWithDisplayName = await new SignJWT({
      email: 'viewer@example.com',
      user_metadata: {
        display_name: 'Signed Display Name',
        full_name: 'Fallback Full Name',
        name: 'Fallback Name',
      },
      app_metadata: { role: 'viewer' },
    })
      .setProtectedHeader({ alg: 'ES256', kid: 'test-key-1' })
      .setSubject('user-meta-1')
      .setIssuer('https://cloud-auth.supabase.test/auth/v1')
      .setAudience('authenticated')
      .setExpirationTime('10m')
      .sign(privateKey);

    let rpcUpsertBody = null;
    globalThis.fetch = async (url, init) => {
      const parsed = new URL(url);
      if (parsed.pathname === '/auth/v1/.well-known/jwks.json') {
        return new Response(JSON.stringify({ keys: [jwk] }), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        });
      }
      if (parsed.pathname === '/rest/v1/profiles') {
        return new Response(JSON.stringify([]), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        });
      }
      if (parsed.pathname === '/rest/v1/rpc/rpc_upsert_own_profile') {
        rpcUpsertBody = JSON.parse(init.body);
        return new Response(
          JSON.stringify({
            id: 'user-meta-1',
            display_name: rpcUpsertBody.p_display_name,
            avatar_url: rpcUpsertBody.p_avatar_url,
            role: 'viewer',
          }),
          { status: 200, headers: { 'content-type': 'application/json' } }
        );
      }
      return new Response('{}', { status: 404 });
    };

    const loadedFirstLogin = await verifyAndLoadUser(jwtWithDisplayName);
    assert.equal(rpcUpsertBody.p_display_name, 'Signed Display Name');
    assert.equal(loadedFirstLogin.displayName, 'Signed Display Name');

    globalThis.fetch = async (url) => {
      const parsed = new URL(url);
      if (parsed.pathname === '/auth/v1/.well-known/jwks.json') {
        return new Response(JSON.stringify({ keys: [jwk] }), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        });
      }
      if (parsed.pathname === '/rest/v1/profiles') {
        return new Response(
          JSON.stringify([
            {
              id: 'user-meta-1',
              display_name: 'DB Saved Name',
              avatar_url: 'https://cdn.example.com/db.png',
              role: 'admin',
            },
          ]),
          { status: 200, headers: { 'content-type': 'application/json' } }
        );
      }
      return new Response('{}', { status: 404 });
    };

    invalidateUserProfileCache('user-meta-1');
    const loadedExisting = await verifyAndLoadUser(jwtWithDisplayName);
    assert.equal(loadedExisting.displayName, 'DB Saved Name');
    assert.equal(loadedExisting.avatarUrl, 'https://cdn.example.com/db.png');
    assert.equal(loadedExisting.role, 'admin');
  } finally {
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalRest;
    env.supabaseUrl = originalUrl;
    env.supabasePublishableKey = originalKey;
    env.supabaseJwtAud = originalAud;
  }
});

test('deleteOwnAccountData purges user data across local stores and Supabase REST', async () => {
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'auth-delete-account-'));
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalRest = env.supabaseRestEnabled;
  const originalUrl = env.supabaseUrl;
  const originalKey = env.supabasePublishableKey;
  const originalFetch = globalThis.fetch;

  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;

  try {
    const user = {
      id: '33333333-3333-3333-3333-333333333333',
      email: 'delete-me@example.com',
      displayName: 'Delete Me',
      avatarUrl: 'https://cdn.example.com/u.png',
      role: 'viewer',
    };

    await updateUserProfile({
      user,
      displayName: 'Saved Profile',
      avatarUrl: 'https://cdn.example.com/u.png',
    });
    await registerUserDevice({
      userId: user.id,
      deviceFingerprint: 'delete-dev-1',
      platform: 'web',
      deviceName: 'Chrome',
    });
    await upsertViewerProfile({
      userId: user.id,
      profileId: 'kids',
      name: 'Kids',
    });
    await upsertWatchProgress({
      userId: user.id,
      episodeId: 'ep-del-1',
      positionSeconds: 100,
      durationSeconds: 500,
    });
    await addToWatchlist({
      userId: user.id,
      titleId: 'title-del-1',
      titleSlug: 'title-del-1',
      title: 'Title Del',
    });
    await upsertTitleReminder({
      userId: user.id,
      titleSlug: 'upcoming-del',
      titleName: 'Upcoming Del',
      releaseDate: '2025-01-01',
    });

    const localResult = await deleteOwnAccountData({ user });
    assert.deepEqual(localResult, { deleted: true });

    const override = await getLocalProfileOverride(user.id);
    assert.equal(override.displayName, null);
    assert.equal(override.avatarUrl, null);
    assert.deepEqual(await listUserDevices(user.id), []);
    assert.deepEqual((await listTitleReminders({ userId: user.id })).items, []);
    assert.deepEqual((await listNotifications({ userId: user.id })).items, []);
    assert.deepEqual(await listWatchlist({ userId: user.id }), []);
    const profilesAfter = await listViewerProfiles({ userId: user.id });
    assert.equal(profilesAfter.some((p) => p.profileId === 'kids'), false);

    env.supabaseRestEnabled = true;
    env.supabaseUrl = 'https://cloud-del.supabase.test';
    env.supabasePublishableKey = 'sb_publishable_key';

    const calledEndpoints = [];
    globalThis.fetch = async (url, init) => {
      const parsed = new URL(url);
      calledEndpoints.push(`${init.method}:${parsed.pathname}`);
      return new Response(JSON.stringify({ id: user.id, display_name: null, avatar_url: null, role: 'viewer' }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      });
    };

    const restResult = await deleteOwnAccountData({ user, accessToken: 'del-jwt' });
    assert.deepEqual(restResult, { deleted: true });
    for (const table of [
      'viewer_profiles',
      'user_app_settings',
      'user_search_history',
      'live_watch_progress',
      'live_watchlist',
      'title_reminders',
      'user_notifications',
      'user_devices',
    ]) {
      assert.ok(calledEndpoints.includes(`DELETE:/rest/v1/${table}`), `Missing DELETE for ${table}`);
    }
    assert.ok(calledEndpoints.includes('POST:/rest/v1/rpc/rpc_upsert_own_profile'));
  } finally {
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalRest;
    env.supabaseUrl = originalUrl;
    env.supabasePublishableKey = originalKey;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});
