import '../../domain/models/offline_models.dart';
import '../../domain/models/playback_models.dart';
import '../../domain/models/sync_models.dart';
import '../../domain/models/title_models.dart';
import '../../domain/models/user_collection.dart';
import '../../domain/models/viewer_profile.dart';

abstract class LocalOfflineStore {
  static const int maxShortWatchHistoryPerProfile = 100;

  Future<void> upsertDownload(LocalOfflineRecord record);

  Future<List<LocalOfflineRecord>> listDownloads();

  Future<LocalOfflineRecord?> getById(String id);

  Future<LocalOfflineRecord?> getByEpisodeId(String episodeId);

  Future<void> updateStatus({
    required String id,
    required OfflineDownloadStatus status,
    int? progressPercent,
  });

  Future<void> deleteDownload(String id);

  Future<void> markSyncEntityClean(
    String entityType, {
    required String profileId,
    required String entityId,
    DateTime? upTo,
  });

  Future<void> clearSyncDirtyBefore(DateTime cutoff);

  Future<bool> isWatchHistoryPaused({
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<void> setWatchHistoryPaused(
    bool paused, {
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<void> clearAllWatchHistory({
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<List<UserCollection>> listCollections({
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<UserCollection> upsertCollection(
    UserCollection collection, {
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<void> deleteCollection(
    String id, {
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<void> mergeProfileCollections(
    String profileId,
    List<UserCollection> remoteItems, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  });

  Future<void> upsertWatchProgress(
    ContinueWatchingItem item, {
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<List<ContinueWatchingItem>> listContinueWatching({
    int limit = 20,
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<List<ContinueWatchingItem>> listWatchHistory({
    int limit = 60,
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<ContinueWatchingItem?> getWatchProgressByEpisode(
    String episodeId, {
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<ContinueWatchingItem?> getLatestWatchProgressByTitle(
    String titleSlug, {
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<void> deleteWatchProgress(
    String episodeId, {
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<void> upsertWatchlist(
    TitleSummary title, {
    String profileId = ViewerProfile.defaultProfileId,
    DateTime? savedAt,
  });

  Future<void> removeWatchlist(
    String titleId, {
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<List<TimestampedWatchlistItem>> listWatchlistWithTimestamps({
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<List<TitleSummary>> listWatchlist({
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<bool> isInWatchlist(
    String titleId, {
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<void> addSearchQuery(
    String query, {
    String profileId = ViewerProfile.defaultProfileId,
    DateTime? searchedAt,
  });

  Future<List<TimestampedSearchHistoryItem>> listSearchHistoryWithTimestamps({
    int limit = 12,
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<List<String>> listSearchHistory({
    int limit = 12,
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<void> deleteSearchQuery(
    String query, {
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<void> clearSearchHistory({
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<void> clearAllWatchProgress({
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<List<SyncTombstone>> listSyncTombstones();

  Future<List<ViewerProfile>> listViewerProfiles();

  Future<void> clearUserSyncData();

  Future<void> replaceViewerProfiles(List<ViewerProfile> profiles);

  Future<void> mergeViewerProfiles(
    List<ViewerProfile> remoteProfiles, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  });

  Future<void> replaceProfileContinueWatching(
    String profileId,
    List<ContinueWatchingItem> items,
  );

  Future<void> mergeProfileContinueWatching(
    String profileId,
    List<ContinueWatchingItem> remoteItems, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  });

  Future<void> replaceProfileWatchlist(
    String profileId,
    List<TitleSummary> items,
  );

  Future<void> mergeProfileWatchlist(
    String profileId,
    List<TimestampedWatchlistItem> remoteItems, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  });

  Future<void> replaceProfileSearchHistory(
    String profileId,
    List<String> queries,
  );

  Future<void> mergeProfileSearchHistory(
    String profileId,
    List<TimestampedSearchHistoryItem> remoteItems, {
    required DateTime syncStartedAt,
    List<SyncTombstone> tombstones = const [],
    bool pruneMissingBeforeSync = false,
  });

  Future<void> upsertViewerProfile(ViewerProfile profile);

  Future<void> deleteViewerProfile(String profileId);

  Future<String?> getSetting(String key);

  Future<void> setSetting(String key, String value);

  Future<Map<String, dynamic>> exportBackupPayload();

  Future<int> importBackupPayload(Map<String, dynamic> payload);

  Future<List<TimestampMoment>> listTimestampMoments({
    String? episodeId,
    String? titleSlug,
    int limit = 100,
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<void> upsertTimestampMoment(
    TimestampMoment moment, {
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<void> deleteTimestampMoment(
    String id, {
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<String?> getTimestampMomentThumbnailPath(
    String id, {
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<List<String>> listMomentThumbnailPaths({
    String? profileId,
  });

  Future<void> deleteMomentThumbnailFiles(Iterable<String> paths);

  Future<List<ShortWatchHistoryEntry>> listShortWatchHistory({
    int limit = 60,
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<void> upsertShortWatchHistory(
    ShortWatchHistoryEntry entry, {
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<void> clearShortWatchHistory({
    String profileId = ViewerProfile.defaultProfileId,
  });

  Future<void> close();
}
