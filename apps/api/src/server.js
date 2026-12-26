import { createApp } from './app.js';
import { closeRedis } from './cache/redis.js';
import { closeAllSseConnections } from './common/events.bus.js';
import { flushAllJsonStores } from './common/json-store.js';
import { logger } from './common/logger.js';
import { env } from './config/env.js';
import { closePool } from './database/db.js';
import { flushTitleTranslationCache } from './integrations/metadata/title-translation.service.js';
import { warmUpRatingsDatasets } from './integrations/ratings/ratings-dataset.service.js';
import * as aggregatorState from './integrations/video-provider/aggregator.state.js';
import { warmUpHomeCatalog } from './integrations/video-provider/multi-source.aggregator.js';
import { shutdownNeuralTtsWorker } from './modules/playback/ai-dub.service.js';
import { clearAsrSubtitleJobs, shutdownAsrWorker } from './modules/playback/asr-subtitle.service.js';
import * as subtitleService from './modules/playback/subtitle.service.js';
import { shutdownTrickplayWorkers } from './modules/playback/trickplay.service.js';
import { attachWatchPartyWebSocketServer } from './modules/watch-party/watch-party.ws.js';

const SHUTDOWN_FLUSH_TIMEOUT_MS = 5000;
const SHUTDOWN_FORCE_EXIT_MS = 10000;

function withBoundedTimeout(promise, timeoutMs) {
  let timer = null;
  return Promise.race([
    promise,
    new Promise((resolve) => {
      timer = setTimeout(resolve, timeoutMs);
    }),
  ]).finally(() => {
    if (timer) {
      clearTimeout(timer);
    }
  });
}

const app = createApp();
const server = app.listen(env.port, () => {
  logger.info('api_server_listening', { port: env.port, nodeEnv: env.nodeEnv });
  void warmUpRatingsDatasets();
  void warmUpHomeCatalog();
});
server.keepAliveTimeout = 65_000;
server.headersTimeout = 66_000;
server.requestTimeout = 120_000;

const homeWarmTimer = setInterval(() => {
  void warmUpHomeCatalog({ forceRefresh: true });
}, 4 * 60 * 1000);
homeWarmTimer.unref();
const watchPartyWs = attachWatchPartyWebSocketServer(server);

let shuttingDown = false;

async function shutdown(signal) {
  if (shuttingDown) {
    return;
  }
  shuttingDown = true;
  logger.info('api_server_shutdown_start', { signal });

  setTimeout(() => {
    logger.error('api_server_shutdown_forced', { signal });
    process.exit(1);
  }, SHUTDOWN_FORCE_EXIT_MS).unref();

  clearInterval(homeWarmTimer);
  try {
    await withBoundedTimeout(Promise.resolve(closeAllSseConnections()), SHUTDOWN_FLUSH_TIMEOUT_MS);
  } catch {
    // Ignore SSE cleanup errors during shutdown
  }
  watchPartyWs.close();

  server.close(async () => {
    try {
      shutdownNeuralTtsWorker();
      shutdownAsrWorker();
      clearAsrSubtitleJobs();
      shutdownTrickplayWorkers();

      const flushTasks = [
        flushAllJsonStores(),
        flushTitleTranslationCache(),
        typeof aggregatorState.flushEpisodeSlugIndex === 'function'
          ? aggregatorState.flushEpisodeSlugIndex()
          : Promise.resolve(),
        typeof subtitleService.flushLineDiskCache === 'function'
          ? subtitleService.flushLineDiskCache()
          : Promise.resolve(),
      ];
      await withBoundedTimeout(Promise.allSettled(flushTasks), SHUTDOWN_FLUSH_TIMEOUT_MS);
      await withBoundedTimeout(Promise.allSettled([closePool(), closeRedis()]), SHUTDOWN_FLUSH_TIMEOUT_MS);
    } finally {
      process.exit(0);
    }
  });
  server.closeIdleConnections?.();
}

process.on('SIGINT', () => shutdown('SIGINT'));
process.on('SIGTERM', () => shutdown('SIGTERM'));
