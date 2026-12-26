import { config } from '../config.js';
import { query, withTransaction } from '../db.js';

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

async function txQueryIgnoreMissingTable(client, savepointName, sql, params = []) {
  await client.query(`SAVEPOINT ${savepointName}`);
  try {
    const result = await client.query(sql, params);
    await client.query(`RELEASE SAVEPOINT ${savepointName}`);
    return result;
  } catch (err) {
    await client.query(`ROLLBACK TO SAVEPOINT ${savepointName}`).catch(() => {});
    if (isUndefinedTableError(err)) {
      return { rowCount: 0, rows: [] };
    }
    throw err;
  }
}

async function expireStalePendingCheckouts() {
  return withTransaction(async (client) => {
    const pendingTxResult = await txQueryIgnoreMissingTable(
      client,
      'sp_expire_pending_tx',
      `UPDATE movie.payment_transactions
       SET status = 'canceled', updated_at = now()
       WHERE status = 'pending'
         AND created_at <= now() - interval '1 hour'
       RETURNING id, order_code`
    );

    const pendingRentalResult = await txQueryIgnoreMissingTable(
      client,
      'sp_expire_pending_rentals',
      `UPDATE movie.title_rentals
       SET status = 'canceled', updated_at = now()
       WHERE status = 'pending'
         AND expires_at IS NULL
         AND created_at <= now() - interval '1 hour'
       RETURNING id, order_code`
    );

    const expiredPendingTransactions = pendingTxResult.rowCount ?? 0;
    const expiredPendingRentals = pendingRentalResult.rowCount ?? 0;
    const expiredRows = [
      ...(Array.isArray(pendingTxResult.rows) ? pendingTxResult.rows : []),
      ...(Array.isArray(pendingRentalResult.rows) ? pendingRentalResult.rows : []),
    ];

    if (expiredPendingTransactions === 0 && expiredPendingRentals === 0 && expiredRows.length === 0) {
      return {
        expiredPendingTransactions: 0,
        expiredPendingRentals: 0,
        releasedVouchers: 0,
      };
    }

    const expiredOrderCodes = expiredRows
      .map((row) => row?.order_code)
      .filter((code) => code !== null && code !== undefined && String(code).trim() !== '');

    let releasedVouchers = 0;

    if (expiredOrderCodes.length > 0) {
      const releaseRes = await txQueryIgnoreMissingTable(
        client,
        'sp_release_vouchers',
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
        const directReleaseRes = await txQueryIgnoreMissingTable(
          client,
          'sp_release_vouchers_direct',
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

    return {
      expiredPendingTransactions,
      expiredPendingRentals,
      releasedVouchers,
    };
  });
}

export async function runExpireEntitlementsJob() {
  if (!config.databaseUrl) {
    console.log('Skipping entitlement expiration: DATABASE_URL is not configured.');
    return {
      expiredSubscriptions: 0,
      expiredDownloads: 0,
      purgedLeases: 0,
      expiredRentals: 0,
      expiredPendingRentals: 0,
      expiredAdRewardTokens: 0,
      expiredPendingTransactions: 0,
      releasedVouchers: 0,
    };
  }

  const [subsResult, downloadsResult, leasesResult, rentalsResult, adTokensResult, pendingSummary] =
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
      expireStalePendingCheckouts(),
    ]);

  const summary = {
    expiredSubscriptions: subsResult.rowCount ?? 0,
    expiredDownloads: downloadsResult.rowCount ?? 0,
    purgedLeases: leasesResult.rowCount ?? 0,
    expiredRentals: rentalsResult.rowCount ?? 0,
    expiredPendingRentals: pendingSummary.expiredPendingRentals,
    expiredAdRewardTokens: adTokensResult.rowCount ?? 0,
    expiredPendingTransactions: pendingSummary.expiredPendingTransactions,
    releasedVouchers: pendingSummary.releasedVouchers,
  };

  console.log(
    `Entitlement maintenance complete: ${summary.expiredSubscriptions} subscriptions expired, ${summary.expiredDownloads} downloads expired, ${summary.purgedLeases} leases purged, ${summary.expiredRentals} rentals expired, ${summary.expiredPendingRentals} stale pending rentals canceled, ${summary.expiredAdRewardTokens} ad reward tokens expired, ${summary.expiredPendingTransactions} stale pending transactions canceled (${summary.releasedVouchers} vouchers released).`
  );

  return summary;
}
