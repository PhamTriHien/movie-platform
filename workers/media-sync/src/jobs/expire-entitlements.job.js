import { config } from '../config.js';
import { query } from '../db.js';

export async function runExpireEntitlementsJob() {
  if (!config.databaseUrl) {
    console.log('Skipping entitlement expiration: DATABASE_URL is not configured.');
    return { expiredSubscriptions: 0, expiredDownloads: 0, purgedLeases: 0 };
  }

  const [subsResult, downloadsResult, leasesResult] = await Promise.all([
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
  ]);

  const summary = {
    expiredSubscriptions: subsResult.rowCount ?? 0,
    expiredDownloads: downloadsResult.rowCount ?? 0,
    purgedLeases: leasesResult.rowCount ?? 0,
  };

  console.log(
    `Entitlement maintenance complete: ${summary.expiredSubscriptions} subscriptions expired, ${summary.expiredDownloads} downloads expired, ${summary.purgedLeases} leases purged.`
  );

  return summary;
}
