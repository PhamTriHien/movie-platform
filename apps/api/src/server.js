import { createApp } from './app.js';
import { closeRedis } from './cache/redis.js';
import { env } from './config/env.js';
import { closePool } from './database/db.js';
import { flushTitleTranslationCache } from './integrations/metadata/title-translation.service.js';
import { warmUpRatingsDatasets } from './integrations/ratings/ratings-dataset.service.js';
import { warmUpHomeCatalog } from './integrations/video-provider/multi-source.aggregator.js';
import { shutdownNeuralTtsWorker } from './modules/playback/ai-dub.service.js';
import { clearAsrSubtitleJobs } from './modules/playback/asr-subtitle.service.js';
import { attachWatchPartyWebSocketServer } from './modules/watch-party/watch-party.ws.js';

const app = createApp();
const server = app.listen(env.port, () => {
  console.log(`Movie Platform API listening on port ${env.port}`);
  void warmUpRatingsDatasets();
  void warmUpHomeCatalog();
});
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
  console.log(`Received ${signal}, shutting down API server...`);
  clearInterval(homeWarmTimer);

  server.close(async () => {
    try {
      watchPartyWs.close();
      shutdownNeuralTtsWorker();
      clearAsrSubtitleJobs();
      await Promise.allSettled([flushTitleTranslationCache(), closePool(), closeRedis()]);
    } finally {
      process.exit(0);
    }
  });

  setTimeout(() => {
    process.exit(1);
  }, 10000).unref();
}

process.on('SIGINT', () => shutdown('SIGINT'));
process.on('SIGTERM', () => shutdown('SIGTERM'));
