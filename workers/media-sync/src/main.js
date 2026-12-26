import { Queue, Worker } from 'bullmq';
import Redis from 'ioredis';
import { config } from './config.js';
import { closePool } from './db.js';
import { runCheckEpisodeDropsJob } from './jobs/check-episode-drops.job.js';
import { runExpireEntitlementsJob } from './jobs/expire-entitlements.job.js';
import { runFlushWatchProgressJob } from './jobs/flush-watch-progress.job.js';
import { runSyncCatalogJob } from './jobs/sync-catalog.job.js';

const QUEUE_NAME = 'movie-media-sync';
const JOB_RETENTION_OPTS = {
  removeOnComplete: { count: 100, age: 3600 },
  removeOnFail: { count: 500, age: 86400 },
};

async function runSyncOnce() {
  try {
    await runSyncCatalogJob();
  } finally {
    await closePool();
  }
}

async function runMaintainOnce() {
  try {
    await runFlushWatchProgressJob();
    await runExpireEntitlementsJob();
  } finally {
    await closePool();
  }
}

async function startWorker() {
  if (!config.redisUrl) {
    throw new Error('REDIS_URL is required to run BullMQ worker mode');
  }

  const queueConnection = new Redis(config.redisUrl, {
    maxRetriesPerRequest: null,
  });
  const workerConnection = new Redis(config.redisUrl, {
    maxRetriesPerRequest: null,
  });
  const sharedJobRedis = new Redis(config.redisUrl, {
    maxRetriesPerRequest: 2,
  });
  sharedJobRedis.on('error', (err) => {
    console.error('Shared job Redis error:', err?.message || err);
  });

  const queue = new Queue(QUEUE_NAME, {
    connection: queueConnection,
    defaultJobOptions: JOB_RETENTION_OPTS,
  });

  await queue.upsertJobScheduler(
    'sync-catalog-schedule',
    { every: 15 * 60 * 1000 },
    { name: 'sync-catalog', data: {}, opts: JOB_RETENTION_OPTS }
  );
  await queue.upsertJobScheduler(
    'flush-watch-progress-schedule',
    { every: 30 * 1000 },
    { name: 'flush-watch-progress', data: {}, opts: JOB_RETENTION_OPTS }
  );
  await queue.upsertJobScheduler(
    'expire-entitlements-schedule',
    { every: 5 * 60 * 1000 },
    { name: 'expire-entitlements', data: {}, opts: JOB_RETENTION_OPTS }
  );
  await queue.upsertJobScheduler(
    'check-episode-drops-schedule',
    { every: 45 * 60 * 1000 },
    { name: 'check-episode-drops', data: {}, opts: JOB_RETENTION_OPTS }
  );

  const worker = new Worker(
    QUEUE_NAME,
    async (job) => {
      switch (job.name) {
        case 'sync-catalog':
          return runSyncCatalogJob();
        case 'flush-watch-progress':
          return runFlushWatchProgressJob({ redisClient: sharedJobRedis });
        case 'expire-entitlements':
          return runExpireEntitlementsJob();
        case 'check-episode-drops':
          return runCheckEpisodeDropsJob({ redisClient: sharedJobRedis });
        default:
          throw new Error(`Unknown job name: ${job.name}`);
      }
    },
    {
      connection: workerConnection,
      ...JOB_RETENTION_OPTS,
    }
  );

  worker.on('failed', (job, err) => {
    console.error(`Job ${job?.name || 'unknown'} failed:`, err.message);
  });
  worker.on('error', (err) => {
    console.error('Media-sync BullMQ worker error:', err?.message || err);
  });

  console.log('Media-sync BullMQ worker started.');

  let shuttingDown = false;
  const shutdown = async (signal) => {
    if (shuttingDown) return;
    shuttingDown = true;
    console.log(`Received ${signal}, stopping media-sync worker...`);
    await worker.close().catch((err) => {
      console.error('Error closing BullMQ worker:', err?.message || err);
    });
    await queue.close().catch((err) => {
      console.error('Error closing BullMQ queue:', err?.message || err);
    });
    await Promise.allSettled([
      sharedJobRedis.quit(),
      queueConnection.quit(),
      workerConnection.quit(),
      closePool(),
    ]);
    process.exit(0);
  };

  process.on('SIGINT', () => shutdown('SIGINT'));
  process.on('SIGTERM', () => shutdown('SIGTERM'));
}

const command = process.argv[2] || 'worker';

if (command === 'sync') {
  await runSyncOnce();
} else if (command === 'maintain') {
  await runMaintainOnce();
} else if (command === 'worker') {
  await startWorker();
} else {
  console.error(`Unknown worker command: ${command}`);
  process.exit(1);
}
