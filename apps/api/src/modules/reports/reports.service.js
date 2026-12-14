import crypto from 'node:crypto';
import path from 'node:path';
import { validateAndSanitizeUserText } from '../../common/content-moderation.js';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest } from '../../database/supabase-rest.js';
import { createNotification } from '../notifications/notifications.service.js';
import { deleteEpisodeComment, deleteTitleReview } from '../reviews/reviews.service.js';

const VALID_REPORT_TYPES = new Set([
  'broken_stream',
  'subtitle_issue',
  'comment_abuse',
  'review_abuse',
  'copyright_dmca',
  'support',
]);

const VALID_STATUSES = new Set(['open', 'in_review', 'resolved', 'dismissed']);

const reportsStore = createJsonStore(
  () => path.join(env.dataDir, 'content-reports.json'),
  () => ({ reports: [], auditLogs: [] })
);

function mapReportRow(row) {
  return {
    id: row.id,
    reportType: row.report_type,
    status: row.status,
    titleSlug: row.title_slug ?? null,
    episodeId: row.episode_id ?? null,
    targetId: row.target_id ?? null,
    reporterUserId: row.reporter_user_id ?? null,
    reporterEmail: row.reporter_email ?? null,
    deviceFingerprint: row.device_fingerprint ?? null,
    reason: row.reason,
    details: row.details || '',
    resolutionNote: row.resolution_note ?? null,
    resolvedBy: row.resolved_by ?? null,
    createdAt: row.created_at instanceof Date ? row.created_at.toISOString() : row.created_at,
    updatedAt: row.updated_at instanceof Date ? row.updated_at.toISOString() : row.updated_at,
  };
}

export async function writeAdminAuditLog({
  adminUserId,
  action,
  entityType,
  entityId = null,
  metadata = {},
}) {
  if (!adminUserId || !action || !entityType) return null;

  const entry = {
    id: crypto.randomUUID(),
    adminUserId,
    action: String(action).slice(0, 80),
    entityType: String(entityType).slice(0, 60),
    entityId: entityId ? String(entityId).slice(0, 120) : null,
    metadata: metadata && typeof metadata === 'object' ? metadata : {},
    createdAt: new Date().toISOString(),
  };

  if (env.hasDatabaseUrl) {
    await query(
      `INSERT INTO movie.admin_audit_logs (id, admin_user_id, action, entity_type, entity_id, metadata, created_at)
       VALUES ($1, $2, $3, $4, $5, $6::jsonb, $7)`,
      [
        entry.id,
        entry.adminUserId,
        entry.action,
        entry.entityType,
        entry.entityId,
        JSON.stringify(entry.metadata),
        entry.createdAt,
      ]
    );
    return entry;
  }

  await reportsStore.mutate((state) => {
    if (!Array.isArray(state.auditLogs)) state.auditLogs = [];
    state.auditLogs.unshift(entry);
    if (state.auditLogs.length > 500) state.auditLogs.length = 500;
    return entry;
  });
  return entry;
}

export async function listAdminAuditLogs({ limit = 40 } = {}) {
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 40;

  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT id, admin_user_id, action, entity_type, entity_id, metadata, created_at
       FROM movie.admin_audit_logs
       ORDER BY created_at DESC
       LIMIT $1`,
      [safeLimit]
    );
    return res.rows.map((row) => ({
      id: row.id,
      adminUserId: row.admin_user_id,
      action: row.action,
      entityType: row.entity_type,
      entityId: row.entity_id ?? null,
      metadata: row.metadata || {},
      createdAt: row.created_at instanceof Date ? row.created_at.toISOString() : row.created_at,
    }));
  }

  const state = await reportsStore.read();
  return (Array.isArray(state.auditLogs) ? state.auditLogs : []).slice(0, safeLimit);
}

export async function createContentReport({
  reportType,
  titleSlug = null,
  episodeId = null,
  targetId = null,
  reporterUserId = null,
  reporterEmail = null,
  deviceFingerprint = null,
  reason,
  details = '',
  accessToken = null,
}) {
  const cleanType = typeof reportType === 'string' ? reportType.trim() : '';
  if (!VALID_REPORT_TYPES.has(cleanType)) {
    throw new HttpError(400, 'Invalid reportType');
  }

  const cleanReason = validateAndSanitizeUserText(reason, {
    fieldName: 'reason',
    minLength: 2,
    maxLength: 200,
  });
  const cleanDetails = validateAndSanitizeUserText(details, {
    fieldName: 'details',
    minLength: 0,
    maxLength: 2000,
    allowEmpty: true,
  });

  if (cleanType === 'copyright_dmca' && (!cleanDetails || cleanDetails.length < 10)) {
    throw new HttpError(400, 'DMCA notice requires detailed description and contact verification');
  }

  const nowIso = new Date().toISOString();
  const record = {
    id: crypto.randomUUID(),
    reportType: cleanType,
    status: 'open',
    titleSlug: typeof titleSlug === 'string' && titleSlug.trim() ? titleSlug.trim().slice(0, 160) : null,
    episodeId: typeof episodeId === 'string' && episodeId.trim() ? episodeId.trim().slice(0, 160) : null,
    targetId: typeof targetId === 'string' && targetId.trim() ? targetId.trim().slice(0, 160) : null,
    reporterUserId: reporterUserId ?? null,
    reporterEmail:
      typeof reporterEmail === 'string' && reporterEmail.trim()
        ? reporterEmail.trim().slice(0, 160)
        : null,
    deviceFingerprint:
      reporterUserId || !deviceFingerprint ? null : String(deviceFingerprint).trim().slice(0, 160),
    reason: cleanReason,
    details: cleanDetails,
    resolutionNote: null,
    resolvedBy: null,
    createdAt: nowIso,
    updatedAt: nowIso,
  };

  if (isSupabaseRestEnabled() && accessToken && record.reporterUserId) {
    const rows = await supabaseRestRequest('content_reports', {
      method: 'POST',
      body: {
        id: record.id,
        report_type: record.reportType,
        status: 'open',
        title_slug: record.titleSlug,
        episode_id: record.episodeId,
        target_id: record.targetId,
        reporter_user_id: record.reporterUserId,
        reporter_email: record.reporterEmail,
        device_fingerprint: null,
        reason: record.reason,
        details: record.details,
      },
      accessToken,
      prefer: 'return=representation',
    });
    const row = Array.isArray(rows) ? rows[0] : rows;
    return mapReportRow(row);
  }

  if (env.hasDatabaseUrl) {
    const res = await query(
      `INSERT INTO movie.content_reports (
         id, report_type, status, title_slug, episode_id, target_id,
         reporter_user_id, reporter_email, device_fingerprint, reason, details, created_at, updated_at
       )
       VALUES ($1, $2, 'open', $3, $4, $5, $6, $7, $8, $9, $10, $11, $11)
       RETURNING *`,
      [
        record.id,
        record.reportType,
        record.titleSlug,
        record.episodeId,
        record.targetId,
        record.reporterUserId,
        record.reporterEmail,
        record.deviceFingerprint,
        record.reason,
        record.details,
        record.createdAt,
      ]
    );
    return mapReportRow(res.rows[0]);
  }

  await reportsStore.mutate((state) => {
    if (!Array.isArray(state.reports)) state.reports = [];
    state.reports.unshift(record);
    return record;
  });

  return record;
}

export async function listMyReports({ userId, accessToken = null }) {
  if (isSupabaseRestEnabled() && accessToken && userId) {
    const rows = await supabaseRestRequest('content_reports', {
      method: 'GET',
      query: {
        reporter_user_id: `eq.${userId}`,
        order: 'created_at.desc',
        limit: '50',
      },
      accessToken,
    });
    return (Array.isArray(rows) ? rows : []).map(mapReportRow);
  }

  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT *
       FROM movie.content_reports
       WHERE reporter_user_id = $1
       ORDER BY created_at DESC
       LIMIT 50`,
      [userId]
    );
    return res.rows.map(mapReportRow);
  }

  const state = await reportsStore.read();
  return (Array.isArray(state.reports) ? state.reports : [])
    .filter((item) => item.reporterUserId === userId)
    .slice(0, 50);
}

export async function listAdminReports({ status = null, reportType = null, page = 1, limit = 30 } = {}) {
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 30;
  const offset = (safePage - 1) * safeLimit;
  const filterStatus = status && VALID_STATUSES.has(status) ? status : null;
  const filterType = reportType && VALID_REPORT_TYPES.has(reportType) ? reportType : null;

  if (env.hasDatabaseUrl) {
    const conditions = [];
    const params = [];
    if (filterStatus) {
      params.push(filterStatus);
      conditions.push(`status = $${params.length}`);
    }
    if (filterType) {
      params.push(filterType);
      conditions.push(`report_type = $${params.length}`);
    }
    const whereClause = conditions.length > 0 ? `WHERE ${conditions.join(' AND ')}` : '';
    const countRes = await query(
      `SELECT count(*)::int AS total FROM movie.content_reports ${whereClause}`,
      params
    );
    params.push(safeLimit, offset);
    const rowsRes = await query(
      `SELECT *
       FROM movie.content_reports
       ${whereClause}
       ORDER BY created_at DESC
       LIMIT $${params.length - 1} OFFSET $${params.length}`,
      params
    );
    return {
      items: rowsRes.rows.map(mapReportRow),
      total: countRes.rows[0]?.total ?? 0,
      page: safePage,
      limit: safeLimit,
    };
  }

  const state = await reportsStore.read();
  const list = Array.isArray(state.reports) ? state.reports : [];
  const filtered = list.filter(
    (item) => (!filterStatus || item.status === filterStatus) && (!filterType || item.reportType === filterType)
  );
  return {
    items: filtered.slice(offset, offset + safeLimit),
    total: filtered.length,
    page: safePage,
    limit: safeLimit,
  };
}

export async function countOpenReports() {
  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT count(*)::int AS total FROM movie.content_reports WHERE status IN ('open', 'in_review')`
    );
    return res.rows[0]?.total ?? 0;
  }
  const state = await reportsStore.read();
  const list = Array.isArray(state.reports) ? state.reports : [];
  return list.filter((item) => item.status === 'open' || item.status === 'in_review').length;
}

export async function resolveAdminReport({
  reportId,
  adminUserId,
  status,
  resolutionNote = null,
  deleteTarget = false,
}) {
  const cleanStatus = typeof status === 'string' ? status.trim() : '';
  if (!VALID_STATUSES.has(cleanStatus)) {
    throw new HttpError(400, 'Invalid report status');
  }
  const cleanNote =
    typeof resolutionNote === 'string' && resolutionNote.trim()
      ? resolutionNote.trim().slice(0, 500)
      : null;

  let updated;
  if (env.hasDatabaseUrl) {
    const res = await query(
      `UPDATE movie.content_reports
       SET status = $2,
           resolution_note = COALESCE($3, resolution_note),
           resolved_by = $4,
           updated_at = now()
       WHERE id = $1
       RETURNING *`,
      [reportId, cleanStatus, cleanNote, adminUserId]
    );
    if (res.rowCount === 0) {
      throw new HttpError(404, 'Report not found');
    }
    updated = mapReportRow(res.rows[0]);
  } else {
    updated = await reportsStore.mutate((state) => {
      const list = Array.isArray(state.reports) ? state.reports : [];
      const idx = list.findIndex((item) => item.id === reportId);
      if (idx === -1) {
        throw new HttpError(404, 'Report not found');
      }
      list[idx].status = cleanStatus;
      if (cleanNote !== null) {
        list[idx].resolutionNote = cleanNote;
      }
      list[idx].resolvedBy = adminUserId;
      list[idx].updatedAt = new Date().toISOString();
      return { ...list[idx] };
    });
  }

  let deletedTarget = false;
  if (deleteTarget && updated.titleSlug && updated.targetId) {
    try {
      if (updated.reportType === 'comment_abuse') {
        await deleteEpisodeComment({
          slug: updated.titleSlug,
          commentId: updated.targetId,
          isAdmin: true,
        });
        deletedTarget = true;
      } else if (updated.reportType === 'review_abuse') {
        await deleteTitleReview({
          slug: updated.titleSlug,
          reviewId: updated.targetId,
          isAdmin: true,
        });
        deletedTarget = true;
      }
    } catch (_) {
      deletedTarget = false;
    }
  }

  await writeAdminAuditLog({
    adminUserId,
    action: `report_${cleanStatus}`,
    entityType: 'content_report',
    entityId: updated.id,
    metadata: {
      reportType: updated.reportType,
      deletedTarget,
      titleSlug: updated.titleSlug,
    },
  });

  if (updated.reporterUserId || updated.deviceFingerprint) {
    await createNotification({
      userId: updated.reporterUserId,
      deviceFingerprint: updated.deviceFingerprint,
      category: 'support',
      title: 'Cập nhật xử lý phản hồi',
      body:
        cleanNote ||
        `Yêu cầu "${updated.reason}" đã được cập nhật trạng thái: ${cleanStatus === 'resolved' ? 'Đã xử lý' : cleanStatus === 'dismissed' ? 'Đã đóng' : 'Đang xem xét'}.`,
      actionUrl: updated.titleSlug ? `/phim/${updated.titleSlug}` : '/ho-tro',
    }).catch(() => {});
  }

  return {
    report: updated,
    deletedTarget,
  };
}
