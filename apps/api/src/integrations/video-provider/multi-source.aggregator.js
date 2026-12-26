import { clearTitleTranslationCache } from '../metadata/title-translation.service.js';
import { clearMetadataEnrichmentCache } from '../metadata/metadata-enrichment.service.js';
import { clearAcFunCache } from './acfun.live.js';
import { clearBilibiliCache } from './bilibili.live.js';
import { clearK20Cache } from './k20-anime.live.js';
import { clearNasaCache } from './nasa.live.js';
import { clearOdyseeCache } from './odysee.live.js';
import { clearVimeoCache } from './vimeo.live.js';
import { clearWikimediaCache } from './wikimedia.live.js';
import { clearYouTubeCache } from './youtube.live.js';
import { clearAggregatorStateCaches } from './aggregator.state.js';
import { resetHomeCatalogState } from './aggregator.home.js';
import { clearSearchAggregatorCache } from './aggregator.search.js';
import { resetProviderCircuit, resetProviderHealthForTests } from './provider-utils.js';

export {
  flushEpisodeSlugIndex,
  canonicalTitleSlug,
  buildUpcomingGroups,
  enrichItemsWithDatasetRatings,
  hasEpisodeProgressed,
  getCachedTitleMeta,
  mergeAndDeduplicateItems,
  scoreTitleRelevance,
  getCachedSearchSuggestionsPool,
} from './aggregator.state.js';
export {
  shouldSkipProvider,
  getProviderEffectiveTimeoutMs,
  getProviderPriorityScore,
  getProviderHealthSummary,
  resetProviderCircuit,
  resetProviderHealthForTests,
} from './provider-utils.js';
export {
  matchesSourceFilter,
  matchesCategoryFilter,
  getCatalogSourcesStatus,
} from './aggregator.sources.js';
export {
  getAggregatedHomeCatalog,
  warmUpHomeCatalog,
  getAggregatedUpcomingCatalog,
  getAggregatedTopRatedTitles,
  getAggregatedLatestTitles,
} from './aggregator.home.js';
export {
  indexTitleDetail,
  getAggregatedTitleBySlug,
  checkWatchlistEpisodeUpdates,
  resolveAnyLiveEpisodeById,
  resolveAnyLiveEpisodeByIdAsync,
} from './aggregator.detail.js';
export { searchAggregatedTitles, getPersonalizedRecommendations } from './aggregator.search.js';

export function clearAggregatorCache() {
  clearAggregatorStateCaches();
  resetHomeCatalogState();
  clearSearchAggregatorCache();
  resetProviderHealthForTests();
  clearTitleTranslationCache();
  clearMetadataEnrichmentCache();
  clearOdyseeCache();
  clearVimeoCache();
  clearNasaCache();
  clearWikimediaCache();
  clearAcFunCache();
  clearBilibiliCache();
  clearK20Cache();
  clearYouTubeCache();
}
