import { Queue, Worker } from 'bullmq';
import Redis from 'ioredis';
import { config } from './config.js';
import { closePool } from './db.js';
import { runExpireEntitlementsJob } from './jobs/expire-entitlements.job.js';
import { runFlushWatchProgressJob } from './jobs/flush-watch-progress.job.js';
import { runSyncCatalogJob } from './jobs/sync-catalog.job.js';

const QUEUE_NAME = 'movie-media-sync';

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

  const queue = new Queue(QUEUE_NAME, { connection: queueConnection });

  await queue.upsertJobScheduler(
    'sync-catalog-schedule',
    { every: 15 * 60 * 1000 },
    { name: 'sync-catalog', data: {} }
  );
  await queue.upsertJobScheduler(
    'flush-watch-progress-schedule',
    { every: 30 * 1000 },
    { name: 'flush-watch-progress', data: {} }
  );
  await queue.upsertJobScheduler(
    'expire-entitlements-schedule',
    { every: 5 * 60 * 1000 },
    { name: 'expire-entitlements', data: {} }
  );

  const worker = new Worker(
    QUEUE_NAME,
    async (job) => {
      switch (job.name) {
        case 'sync-catalog':
          return runSyncCatalogJob();
        case 'flush-watch-progress':
          return runFlushWatchProgressJob();
        case 'expire-entitlements':
          return runExpireEntitlementsJob();
        default:
          throw new Error(`Unknown job name: ${job.name}`);
      }
    },
    { connection: workerConnection }
  );

  worker.on('failed', (job, err) => {
    console.error(`Job ${job?.name || 'unknown'} failed:`, err.message);
  });

  console.log('Media-sync BullMQ worker started.');

  let shuttingDown = false;
  const shutdown = async (signal) => {
    if (shuttingDown) return;
    shuttingDown = true;
    console.log(`Received ${signal}, stopping media-sync worker...`);
    await Promise.allSettled([
      worker.close(),
      queue.close(),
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
