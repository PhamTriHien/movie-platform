import { config } from '../config.js';
import { query } from '../db.js';

function isUndefinedTableError(err) {
  return err?.code === '42P01';
}

async function queryIgnoreMissingTable(sql, params = []) {
  try {
    return await query(sql, params);
  } catch (err) {
    if (isUndefinedTableError(err)) {
      return { rowCount: 0, rows: [] };
    }
    throw err;
  }
}

async function expireStalePendingTransactions() {
  let pendingTxResult;
  try {
    pendingTxResult = await query(
      `UPDATE movie.payment_transactions
       SET status = 'expired', updated_at = now()
       WHERE status = 'pending'
         AND created_at <= now() - interval '1 hour'
       RETURNING id, order_code`
    );
  } catch (err) {
    if (isUndefinedTableError(err)) {
      return { expiredPendingTransactions: 0, releasedVouchers: 0 };
    }
    if (err?.code === '23514') {
      pendingTxResult = await query(
        `UPDATE movie.payment_transactions
         SET status = 'canceled', updated_at = now()
         WHERE status = 'pending'
           AND created_at <= now() - interval '1 hour'
         RETURNING id, order_code`
      );
    } else {
      throw err;
    }
  }

  const expiredPendingTransactions = pendingTxResult.rowCount ?? 0;
  const expiredRows = Array.isArray(pendingTxResult.rows) ? pendingTxResult.rows : [];
  if (expiredPendingTransactions === 0 && expiredRows.length === 0) {
    return { expiredPendingTransactions: 0, releasedVouchers: 0 };
  }

  const expiredOrderCodes = expiredRows
    .map((row) => row?.order_code)
    .filter((code) => code !== null && code !== undefined && String(code).trim() !== '');

  let releasedVouchers = 0;

  if (expiredOrderCodes.length > 0) {
    const releaseRes = await queryIgnoreMissingTable(
      `WITH released AS (
         DELETE FROM movie.voucher_redemptions
         WHERE order_code = ANY($1::bigint[])
         RETURNING voucher_id
       ),
       counts AS (
         SELECT voucher_id, COUNT(*)::int AS release_count
         FROM released
         GROUP BY voucher_id
       )
       UPDATE movie.vouchers v
       SET used_count = GREATEST(v.used_count - c.release_count, 0),
           updated_at = now()
       FROM counts c
       WHERE v.id = c.voucher_id
       RETURNING c.release_count`,
      [expiredOrderCodes]
    );
    const releaseRows = Array.isArray(releaseRes.rows) ? releaseRes.rows : [];
    releasedVouchers =
      releaseRows.length > 0
        ? releaseRows.reduce((sum, row) => sum + (Number(row?.release_count) || 0), 0)
        : releaseRes.rowCount ?? 0;
  }

  if (releasedVouchers === 0) {
    const directVoucherIds = expiredRows
      .map(
        (row) =>
          row?.voucher_id ||
          row?.metadata?.voucherId ||
          row?.metadata?.voucher_id ||
          null
      )
      .filter((id) => typeof id === 'string' && id.trim().length > 0);
    if (directVoucherIds.length > 0) {
      const directReleaseRes = await queryIgnoreMissingTable(
        `WITH counts AS (
           SELECT voucher_id, COUNT(*)::int AS release_count
           FROM UNNEST($1::uuid[]) AS t(voucher_id)
           GROUP BY voucher_id
         )
         UPDATE movie.vouchers v
         SET used_count = GREATEST(v.used_count - c.release_count, 0),
             updated_at = now()
         FROM counts c
         WHERE v.id = c.voucher_id
         RETURNING c.release_count`,
        [directVoucherIds]
      );
      const releaseRows = Array.isArray(directReleaseRes.rows) ? directReleaseRes.rows : [];
      releasedVouchers =
        releaseRows.length > 0
          ? releaseRows.reduce((sum, row) => sum + (Number(row?.release_count) || 0), 0)
          : directReleaseRes.rowCount ?? 0;
    }
  }

  return { expiredPendingTransactions, releasedVouchers };
}

export async function runExpireEntitlementsJob() {
  if (!config.databaseUrl) {
    console.log('Skipping entitlement expiration: DATABASE_URL is not configured.');
    return {
      expiredSubscriptions: 0,
      expiredDownloads: 0,
      purgedLeases: 0,
      expiredRentals: 0,
      expiredAdRewardTokens: 0,
      expiredPendingTransactions: 0,
      releasedVouchers: 0,
    };
  }

  const [subsResult, downloadsResult, leasesResult, rentalsResult, adTokensResult, pendingTxSummary] =
    await Promise.all([
      query(
        `UPDATE movie.user_subscriptions
         SET status = 'expired'
         WHERE status IN ('active', 'grace_period')
           AND current_period_end <= now()`
      ),
      query(
        `UPDATE movie.offline_downloads
         SET status = 'expired'
         WHERE status = 'active'
           AND license_expires_at <= now()`
      ),
      query(
        `DELETE FROM movie.playback_leases
         WHERE expires_at <= now()`
      ),
      queryIgnoreMissingTable(
        `UPDATE movie.title_rentals
         SET status = 'expired', updated_at = now()
         WHERE status = 'active'
           AND expires_at <= now()`
      ),
      queryIgnoreMissingTable(
        `UPDATE movie.ad_reward_tokens
         SET status = 'expired'
         WHERE status = 'issued'
           AND expires_at <= now()`
      ),
      expireStalePendingTransactions(),
    ]);

  const summary = {
    expiredSubscriptions: subsResult.rowCount ?? 0,
    expiredDownloads: downloadsResult.rowCount ?? 0,
    purgedLeases: leasesResult.rowCount ?? 0,
    expiredRentals: rentalsResult.rowCount ?? 0,
    expiredAdRewardTokens: adTokensResult.rowCount ?? 0,
    expiredPendingTransactions: pendingTxSummary.expiredPendingTransactions,
    releasedVouchers: pendingTxSummary.releasedVouchers,
  };

  console.log(
    `Entitlement maintenance complete: ${summary.expiredSubscriptions} subscriptions expired, ${summary.expiredDownloads} downloads expired, ${summary.purgedLeases} leases purged, ${summary.expiredRentals} rentals expired, ${summary.expiredAdRewardTokens} ad reward tokens expired, ${summary.expiredPendingTransactions} stale pending transactions closed (${summary.releasedVouchers} vouchers released).`
  );

  return summary;
}
