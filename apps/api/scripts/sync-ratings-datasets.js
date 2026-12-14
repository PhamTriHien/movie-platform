import { getRatingsDatasetsStats, syncAllRatingsDatasets } from '../src/integrations/ratings/ratings-dataset.service.js';

async function main() {
  const forceRefresh = process.argv.includes('--refresh');
  const stats = await syncAllRatingsDatasets({ forceRefresh });
  console.log(JSON.stringify({ ok: true, ...stats, status: getRatingsDatasetsStats() }, null, 2));
}

main().catch((err) => {
  console.error('Failed to sync ratings datasets:', err);
  process.exit(1);
});
