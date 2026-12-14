import crypto from 'node:crypto';
import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest, supabaseRpc } from '../../database/supabase-rest.js';
import { getUserSubscriptionStatus, hasActiveTitleRental } from '../billing/billing.service.js';
import { writeAdminAuditLog } from '../reports/reports.service.js';

const VALID_PLACEMENTS = new Set(['pre_roll', 'mid_roll']);
const VALID_IMPRESSION_EVENTS = new Set(['impression', 'q25', 'q50', 'q75', 'complete', 'skip', 'click']);
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const adsStore = createJsonStore(
  () => path.join(env.dataDir, 'ads-campaigns.json'),
  () => ({ campaigns: [], impressions: [] })
);

function mapCampaignRow(row) {
  return {
    id: row.id,
    name: row.name,
    placement: row.placement,
    mediaUrl: row.media_url,
    clickUrl: row.click_url ?? null,
    durationSeconds: Number(row.duration_seconds),
    skipAfterSeconds: Number(row.skip_after_seconds),
    vastTagUrl: row.vast_tag_url ?? null,
    isActive: Boolean(row.is_active),
    impressionsCount: Number(row.impressions_count || 0),
    completionsCount: Number(row.completions_count || 0),
    createdAt: row.created_at instanceof Date ? row.created_at.toISOString() : row.created_at,
  };
}

function parseVastDurationToSeconds(rawDuration) {
  const parts = String(rawDuration || '').trim().split(':').map(Number);
  if (parts.length !== 3 || parts.some((n) => !Number.isFinite(n))) return 15;
  return Math.max(5, Math.round(parts[0] * 3600 + parts[1] * 60 + parts[2]));
}

async function resolveVastMediaSlot(vastUrl, campaign) {
  try {
    const validatedUrl = await assertSafeExternalUrl(vastUrl);
    const res = await fetch(validatedUrl.toString(), {
      method: 'GET',
      signal: AbortSignal.timeout(3500),
    });
    if (!res.ok) return null;
    const xml = await res.text();
    const mediaMatch = xml.match(/<MediaFile[^>]*>(?:<!\[CDATA\[)?(https?:\/\/[^\]<\s]+)(?:\]\]>)?<\/MediaFile>/i);
    if (!mediaMatch?.[1]) return null;
    const clickMatch = xml.match(/<ClickThrough[^>]*>(?:<!\[CDATA\[)?(https?:\/\/[^\]<\s]+)(?:\]\]>)?<\/ClickThrough>/i);
    const durMatch = xml.match(/<Duration>([^<]+)<\/Duration>/i);
    return {
      campaignId: campaign?.id || 'vast-env',
      placement: campaign?.placement || 'pre_roll',
      title: campaign?.name || 'Quảng cáo',
      mediaUrl: mediaMatch[1].trim(),
      clickUrl: clickMatch?.[1]?.trim() || campaign?.clickUrl || null,
      durationSeconds: durMatch?.[1] ? parseVastDurationToSeconds(durMatch[1]) : campaign?.durationSeconds || 15,
      skipAfterSeconds: campaign?.skipAfterSeconds ?? 5,
    };
  } catch {
    return null;
  }
}

export async function getAdSchedule({
  user = null,
  titleSlug = null,
  episodeId = null,
  accessToken = null,
} = {}) {
  if (user?.id) {
    try {
      const sub = await getUserSubscriptionStatus(user.id, { accessToken });
      if (sub.active && sub.plan?.priceVnd > 0) {
        return { adFree: true, reason: 'active_subscription', slots: [] };
      }
      if (titleSlug) {
        const rented = await hasActiveTitleRental(user.id, titleSlug, { accessToken });
        if (rented) {
          return { adFree: true, reason: 'active_rental', slots: [] };
        }
      }
    } catch {
      // Keep ad resolution resilient if subscription lookup temporarily fails.
    }
  }

  let activeCampaigns = [];
  if (isSupabaseRestEnabled()) {
    const rows = await supabaseRestRequest('ad_campaigns', {
      method: 'GET',
      query: {
        is_active: 'eq.true',
        order: 'updated_at.desc',
        limit: '10',
      },
    });
    activeCampaigns = (Array.isArray(rows) ? rows : []).map(mapCampaignRow);
  } else if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT *
       FROM movie.ad_campaigns
       WHERE is_active = true
       ORDER BY updated_at DESC
       LIMIT 10`
    );
    activeCampaigns = res.rows.map(mapCampaignRow);
  } else {
    const state = await adsStore.read();
    activeCampaigns = (Array.isArray(state.campaigns) ? state.campaigns : []).filter((c) => c.isActive);
  }

  const slots = [];
  for (const camp of activeCampaigns) {
    if (camp.vastTagUrl) {
      const resolved = await resolveVastMediaSlot(camp.vastTagUrl, camp);
      if (resolved) {
        slots.push(resolved);
        continue;
      }
    }
    if (camp.mediaUrl) {
      slots.push({
        campaignId: camp.id,
        placement: camp.placement,
        title: camp.name,
        mediaUrl: camp.mediaUrl,
        clickUrl: camp.clickUrl ?? null,
        durationSeconds: camp.durationSeconds,
        skipAfterSeconds: camp.skipAfterSeconds,
      });
    }
  }

  if (slots.length === 0 && env.vastTagUrl) {
    const resolvedEnv = await resolveVastMediaSlot(env.vastTagUrl, null);
    if (resolvedEnv) {
      slots.push(resolvedEnv);
    }
  }

  return {
    adFree: slots.length === 0,
    episodeId: episodeId || null,
    slots,
  };
}

export async function recordAdImpression({ campaignId, eventType, episodeId = null, platform = null }) {
  const cleanType = typeof eventType === 'string' ? eventType.trim() : '';
  if (!VALID_IMPRESSION_EVENTS.has(cleanType)) {
    throw new HttpError(400, 'Invalid ad eventType');
  }
  if (!campaignId || typeof campaignId !== 'string') {
    throw new HttpError(400, 'campaignId is required');
  }

  if (campaignId === 'vast-env') {
    return { recorded: true };
  }

  if (isSupabaseRestEnabled()) {
    if (UUID_RE.test(campaignId)) {
      await supabaseRpc('rpc_record_ad_impression', {
        p_campaign_id: campaignId,
        p_event_type: cleanType,
        p_episode_id: episodeId ?? null,
        p_platform: platform || 'unknown',
      });
    }
    return { recorded: true };
  }

  if (env.hasDatabaseUrl) {
    await query(
      `INSERT INTO movie.ad_impressions (campaign_id, event_type, episode_id, platform)
       VALUES ($1, $2, $3, $4)`,
      [campaignId, cleanType, episodeId, platform]
    );
    if (cleanType === 'impression') {
      await query(
        `UPDATE movie.ad_campaigns SET impressions_count = impressions_count + 1 WHERE id = $1`,
        [campaignId]
      );
    } else if (cleanType === 'complete') {
      await query(
        `UPDATE movie.ad_campaigns SET completions_count = completions_count + 1 WHERE id = $1`,
        [campaignId]
      );
    }
    return { recorded: true };
  }

  return adsStore.mutate((state) => {
    if (!Array.isArray(state.campaigns)) state.campaigns = [];
    if (!Array.isArray(state.impressions)) state.impressions = [];
    const camp = state.campaigns.find((c) => c.id === campaignId);
    if (camp) {
      if (cleanType === 'impression') camp.impressionsCount = (camp.impressionsCount || 0) + 1;
      if (cleanType === 'complete') camp.completionsCount = (camp.completionsCount || 0) + 1;
    }
    state.impressions.push({
      id: crypto.randomUUID(),
      campaignId,
      eventType: cleanType,
      episodeId,
      platform,
      createdAt: new Date().toISOString(),
    });
    if (state.impressions.length > 2000) {
      state.impressions = state.impressions.slice(-2000);
    }
    return { recorded: true };
  });
}

export async function listAdminAdCampaigns() {
  if (isSupabaseRestEnabled()) {
    const rows = await supabaseRestRequest('ad_campaigns', {
      method: 'GET',
      query: {
        order: 'created_at.desc',
        limit: '50',
      },
    });
    return (Array.isArray(rows) ? rows : []).map(mapCampaignRow);
  }
  if (env.hasDatabaseUrl) {
    const res = await query(`SELECT * FROM movie.ad_campaigns ORDER BY created_at DESC LIMIT 50`);
    return res.rows.map(mapCampaignRow);
  }
  const state = await adsStore.read();
  return Array.isArray(state.campaigns) ? state.campaigns : [];
}

export async function createAdminAdCampaign({
  adminUserId,
  name,
  placement = 'pre_roll',
  mediaUrl,
  clickUrl = null,
  durationSeconds = 15,
  skipAfterSeconds = 5,
  vastTagUrl = null,
}) {
  const cleanName = typeof name === 'string' ? name.trim() : '';
  const cleanPlacement = VALID_PLACEMENTS.has(placement) ? placement : 'pre_roll';
  const cleanMedia = typeof mediaUrl === 'string' ? mediaUrl.trim() : '';
  const dur = Number.parseInt(String(durationSeconds), 10);
  const skip = Number.parseInt(String(skipAfterSeconds), 10);

  if (!cleanName || (!cleanMedia && !vastTagUrl)) {
    throw new HttpError(400, 'Campaign name and mediaUrl (or vastTagUrl) are required');
  }
  if (!Number.isInteger(dur) || dur < 1 || dur > 300) {
    throw new HttpError(400, 'durationSeconds must be between 1 and 300');
  }

  let created;
  if (env.hasDatabaseUrl) {
    const res = await query(
      `INSERT INTO movie.ad_campaigns (
         name, placement, media_url, click_url, duration_seconds, skip_after_seconds, vast_tag_url, is_active
       )
       VALUES ($1, $2, $3, $4, $5, $6, $7, true)
       RETURNING *`,
      [
        cleanName.slice(0, 120),
        cleanPlacement,
        cleanMedia || '',
        clickUrl ? String(clickUrl).trim() : null,
        dur,
        Number.isInteger(skip) && skip >= 0 ? skip : 5,
        vastTagUrl ? String(vastTagUrl).trim() : null,
      ]
    );
    created = mapCampaignRow(res.rows[0]);
  } else {
    created = await adsStore.mutate((state) => {
      if (!Array.isArray(state.campaigns)) state.campaigns = [];
      const item = {
        id: crypto.randomUUID(),
        name: cleanName.slice(0, 120),
        placement: cleanPlacement,
        mediaUrl: cleanMedia || '',
        clickUrl: clickUrl ? String(clickUrl).trim() : null,
        durationSeconds: dur,
        skipAfterSeconds: Number.isInteger(skip) && skip >= 0 ? skip : 5,
        vastTagUrl: vastTagUrl ? String(vastTagUrl).trim() : null,
        isActive: true,
        impressionsCount: 0,
        completionsCount: 0,
        createdAt: new Date().toISOString(),
      };
      state.campaigns.unshift(item);
      return item;
    });
  }

  await writeAdminAuditLog({
    adminUserId,
    action: 'ad_campaign_create',
    entityType: 'ad_campaign',
    entityId: created.id,
    metadata: { name: created.name, placement: created.placement },
  });
  return created;
}

export async function updateAdminAdCampaign({ adminUserId, campaignId, isActive }) {
  let updated;
  if (env.hasDatabaseUrl) {
    const res = await query(
      `UPDATE movie.ad_campaigns
       SET is_active = $2, updated_at = now()
       WHERE id = $1
       RETURNING *`,
      [campaignId, Boolean(isActive)]
    );
    if (res.rowCount === 0) {
      throw new HttpError(404, 'Campaign not found');
    }
    updated = mapCampaignRow(res.rows[0]);
  } else {
    updated = await adsStore.mutate((state) => {
      const list = Array.isArray(state.campaigns) ? state.campaigns : [];
      const camp = list.find((c) => c.id === campaignId);
      if (!camp) {
        throw new HttpError(404, 'Campaign not found');
      }
      camp.isActive = Boolean(isActive);
      return { ...camp };
    });
  }

  await writeAdminAuditLog({
    adminUserId,
    action: 'ad_campaign_toggle',
    entityType: 'ad_campaign',
    entityId: campaignId,
    metadata: { isActive: updated.isActive },
  });
  return updated;
}
