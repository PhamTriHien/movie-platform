import { clearSsrfDnsCache } from '../../common/ssrf.js';
import {
  _setAutoSyncVadRunnerForTests,
  autoSyncSubtitles,
  clearDiscoveryCaches,
  discoverImdbIdFromCinemeta,
  estimateSubtitleShiftFromOnsets,
  fetchSubdlCandidates,
  resolveSubtitlesForEpisode,
} from './subtitle-discovery.js';
import {
  clearProxyCaches,
  createCustomVietsubTrack,
  fetchExternalSubtitleText,
  getCachedCustomVtt,
  loadSubtitleCuesFromInput,
  serveSignedSubtitleVtt,
  storeCustomVtt,
} from './subtitle-proxy.js';
import {
  MAX_TRANSLATE_CUES,
  buildProgressiveWindowOrder,
  clearTranslateCaches,
  compactSubtitleContext,
  flushLineDiskCache,
  translateTextsToVietnamese,
  translateTextsWithMeta,
} from './subtitle-translate.js';
import {
  assToWebVtt,
  convertWebVttToSrt,
  formatVttTimestamp,
  parseVttTimestampToSeconds,
  parseWebVttCues,
  parseXTimestampMapOffset,
  serializeWebVttCues,
  shiftWebVttCues,
  shiftWebVttText,
  srtToWebVtt,
} from './subtitle-vtt.util.js';

export {
  MAX_TRANSLATE_CUES,
  _setAutoSyncVadRunnerForTests,
  assToWebVtt,
  autoSyncSubtitles,
  buildProgressiveWindowOrder,
  compactSubtitleContext,
  convertWebVttToSrt,
  createCustomVietsubTrack,
  discoverImdbIdFromCinemeta,
  estimateSubtitleShiftFromOnsets,
  fetchExternalSubtitleText,
  fetchSubdlCandidates,
  flushLineDiskCache,
  formatVttTimestamp,
  getCachedCustomVtt,
  loadSubtitleCuesFromInput,
  parseVttTimestampToSeconds,
  parseWebVttCues,
  parseXTimestampMapOffset,
  resolveSubtitlesForEpisode,
  serializeWebVttCues,
  serveSignedSubtitleVtt,
  shiftWebVttCues,
  shiftWebVttText,
  srtToWebVtt,
  storeCustomVtt,
  translateTextsToVietnamese,
  translateTextsWithMeta,
};

export function clearSubtitleCaches() {
  clearDiscoveryCaches();
  clearProxyCaches();
  clearTranslateCaches();
  clearSsrfDnsCache();
}
