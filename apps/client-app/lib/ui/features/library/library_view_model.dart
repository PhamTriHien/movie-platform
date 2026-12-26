import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/offline_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../domain/models/offline_models.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/models/user_collection.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../core/user_error_formatter.dart';
import '../../core/vi_text_matcher.dart';

class LibraryViewModel extends ChangeNotifier {
  LibraryViewModel({
    required this._catalogRepository,
    required this._offlineRepository,
    required this._authSession,
    this.profileRepository,
    this.userSyncRepository,
    this.activityBus,
  }) {
    _wasSignedIn = _authSession.isSignedIn;
    _lastProfileId = profileRepository?.activeProfileId;
    _lastIsKids = profileRepository?.isKidsMode ?? false;
    _lastSyncVersion = userSyncRepository?.syncVersion ?? 0;
    _lastProgressVersion = activityBus?.watchProgressVersion ?? 0;
    _lastWatchlistVersion = activityBus?.watchlistVersion ?? 0;
    _authSession.addListener(_onAuthChanged);
    profileRepository?.addListener(_onProfileChanged);
    userSyncRepository?.addListener(_onSyncChanged);
    activityBus?.addListener(_onActivityBusChanged);
  }

  final CatalogRepository _catalogRepository;
  final OfflineRepository _offlineRepository;
  final AuthSessionPort _authSession;
  final ProfileRepository? profileRepository;
  final UserSyncRepository? userSyncRepository;
  final UserActivityBus? activityBus;
  int _lastProgressVersion = 0;
  int _lastWatchlistVersion = 0;
  bool _wasSignedIn = false;
  String? _lastProfileId;
  bool _lastIsKids = false;
  int _lastSyncVersion = 0;

  bool get isKidsMode => profileRepository?.isKidsMode ?? false;

  void _onActivityBusChanged() {
    if (_disposed) return;
    final bus = activityBus;
    if (bus == null) return;
    final progressChanged = bus.watchProgressVersion != _lastProgressVersion;
    final watchlistChanged = bus.watchlistVersion != _lastWatchlistVersion;
    _lastProgressVersion = bus.watchProgressVersion;
    _lastWatchlistVersion = bus.watchlistVersion;
    if (progressChanged || watchlistChanged) {
      load();
    }
  }

  void _onAuthChanged() {
    if (_disposed) return;
    final nowSignedIn = _authSession.isSignedIn;
    if (nowSignedIn != _wasSignedIn) {
      _wasSignedIn = nowSignedIn;
      load(force: true);
    }
  }

  void _onProfileChanged() {
    if (_disposed) return;
    final nextProfileId = profileRepository?.activeProfileId;
    final nextIsKids = profileRepository?.isKidsMode ?? false;
    if (nextProfileId != _lastProfileId || nextIsKids != _lastIsKids) {
      _lastProfileId = nextProfileId;
      _lastIsKids = nextIsKids;
      load(force: true);
    }
  }

  void _onSyncChanged() {
    if (_disposed) return;
    final repo = userSyncRepository;
    if (repo == null || repo.syncVersion == _lastSyncVersion) return;
    _lastSyncVersion = repo.syncVersion;
    final bus = activityBus;
    if (bus != null) {
      _lastProgressVersion = bus.watchProgressVersion;
      _lastWatchlistVersion = bus.watchlistVersion;
    }
    load();
  }

  static const Duration _loadCooldown = Duration(milliseconds: 400);

  bool isLoading = false;
  String? errorMessage;
  List<ContinueWatchingItem> continueWatching = const [];
  List<ContinueWatchingItem> watchHistory = const [];
  List<TitleSummary> watchlist = const [];
  List<UserCollection> collections = const [];
  Map<String, WatchlistEpisodeUpdate> updatesBySlug = const {};
  List<LocalOfflineRecord> downloads = const [];
  List<PendingDownloadQueueEntry> pendingDownloadQueue = const [];
  int totalStorageBytes = 0;
  String historySearchQuery = '';
  bool isWatchHistoryPaused = false;
  bool isPurgingExpired = false;
  bool isResumingPendingQueue = false;
  bool _disposed = false;
  int _loadEpoch = 0;
  DateTime? _lastLoadStartedAt;
  DateTime? _lastLoadCompletedAt;

  ValueListenable<Map<String, ActiveDownloadTask>> get activeDownloads =>
      _offlineRepository.activeDownloads;

  List<ContinueWatchingItem> get filteredWatchHistory {
    final query = historySearchQuery.trim();
    if (query.isEmpty) return watchHistory;
    return watchHistory
        .where(
          (item) => matchesViQuery(
            query,
            [item.displayTitle, item.displayEpisodeTitle, item.titleSlug],
          ),
        )
        .toList(growable: false);
  }

  int get expiredDownloadsCount => downloads
      .where(
        (d) =>
            d.status == OfflineDownloadStatus.expired ||
            d.status == OfflineDownloadStatus.revoked ||
            !d.isPlayable,
      )
      .length;

  List<TitleSummary> titlesInCollection(UserCollection collection) {
    if (collection.titleSlugs.isEmpty || watchlist.isEmpty) return const [];
    final bySlug = {for (final title in watchlist) title.slug: title};
    return [
      for (final slug in collection.titleSlugs)
        if (bySlug[slug] != null) bySlug[slug]!,
    ];
  }

  Future<void> load({bool force = false}) async {
    final now = DateTime.now();
    if (!force) {
      if (isLoading &&
          _lastLoadStartedAt != null &&
          now.difference(_lastLoadStartedAt!) < _loadCooldown) {
        return;
      }
      if (!isLoading &&
          _lastLoadCompletedAt != null &&
          now.difference(_lastLoadCompletedAt!) < _loadCooldown) {
        return;
      }
    }
    final epoch = ++_loadEpoch;
    _lastLoadStartedAt = now;
    isLoading = true;
    errorMessage = null;
    notifyListeners();

    try {
      final includeRemote = _authSession.isSignedIn;
      final results = await Future.wait<dynamic>([
        _catalogRepository.fetchContinueWatching(includeRemote: includeRemote),
        _catalogRepository.fetchWatchHistory(includeRemote: includeRemote),
        _catalogRepository.fetchWatchlist(includeRemote: includeRemote),
        _offlineRepository.syncAndListDownloads(),
        _offlineRepository.getTotalDownloadedBytes(),
        _catalogRepository.listCollections(),
        _catalogRepository.isWatchHistoryPaused(),
        _offlineRepository.listPendingDownloadQueue(),
      ]);
      if (_disposed || epoch != _loadEpoch) return;

      final rawContinue = results[0] as List<ContinueWatchingItem>;
      final rawHistory = results[1] as List<ContinueWatchingItem>;
      final rawWatchlist = results[2] as List<TitleSummary>;
      final rawDownloads = results[3] as List<LocalOfflineRecord>;
      final rawPending = results[7] as List<PendingDownloadQueueEntry>;

      if (isKidsMode) {
        final unsafeSlugs = <String>{
          for (final title in rawWatchlist)
            if (!isKidsSafeTitle(title)) title.slug,
        };
        watchlist = rawWatchlist.where(isKidsSafeTitle).toList(growable: false);
        continueWatching = rawContinue
            .where((item) => !unsafeSlugs.contains(item.titleSlug))
            .toList(growable: false);
        watchHistory = rawHistory
            .where((item) => !unsafeSlugs.contains(item.titleSlug))
            .toList(growable: false);
        downloads = rawDownloads
            .where((item) => !unsafeSlugs.contains(item.titleSlug))
            .toList(growable: false);
      } else {
        continueWatching = rawContinue;
        watchHistory = rawHistory;
        watchlist = rawWatchlist;
        downloads = rawDownloads;
      }
      totalStorageBytes = results[4] as int;
      collections = results[5] as List<UserCollection>;
      isWatchHistoryPaused = results[6] as bool;
      pendingDownloadQueue = _filterRecoverablePendingQueue(rawPending, downloads);

      final seriesWatchlist = watchlist
          .where((item) => item.type == TitleType.series)
          .toList(growable: false);
      if (seriesWatchlist.isNotEmpty) {
        try {
          final updates =
              await _catalogRepository.checkWatchlistUpdates(seriesWatchlist);
          if (!_disposed && epoch == _loadEpoch) {
            updatesBySlug = {for (final u in updates) u.slug: u};
          }
        } catch (_) {}
      } else {
        updatesBySlug = const {};
      }
    } catch (e) {
      if (_disposed || epoch != _loadEpoch) return;
      errorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _loadEpoch) {
        _lastLoadCompletedAt = DateTime.now();
        isLoading = false;
        notifyListeners();
      }
    }
  }

  List<PendingDownloadQueueEntry> _filterRecoverablePendingQueue(
    List<PendingDownloadQueueEntry> rawPending,
    List<LocalOfflineRecord> currentDownloads,
  ) {
    if (rawPending.isEmpty) return const [];
    final activeEpisodeIds = _offlineRepository.activeDownloads.value.keys;
    final completedEpisodeIds = currentDownloads
        .where((r) => r.status == OfflineDownloadStatus.active)
        .map((r) => r.episodeId)
        .toSet();
    return rawPending
        .where(
          (entry) =>
              !completedEpisodeIds.contains(entry.episodeId) &&
              !activeEpisodeIds.contains(entry.episodeId),
        )
        .toList(growable: false);
  }

  Future<void> refreshDownloads() async {
    try {
      final results = await Future.wait<dynamic>([
        _offlineRepository.syncAndListDownloads(),
        _offlineRepository.getTotalDownloadedBytes(),
        _offlineRepository.listPendingDownloadQueue(),
      ]);
      if (_disposed) return;
      downloads = results[0] as List<LocalOfflineRecord>;
      totalStorageBytes = results[1] as int;
      pendingDownloadQueue = _filterRecoverablePendingQueue(
        results[2] as List<PendingDownloadQueueEntry>,
        downloads,
      );
      notifyListeners();
    } catch (_) {}
  }

  Future<({int resumed, String? error})> resumePendingDownloadQueue() async {
    if (isResumingPendingQueue) return (resumed: 0, error: null);
    isResumingPendingQueue = true;
    notifyListeners();
    try {
      final resumed = await _offlineRepository.resumePendingDownloadQueue();
      if (!_disposed) {
        await refreshDownloads();
      }
      return (resumed: resumed, error: null);
    } on OfflineWifiOnlyException catch (e) {
      return (resumed: 0, error: e.message);
    } catch (e) {
      return (resumed: 0, error: formatUserError(e));
    } finally {
      if (!_disposed) {
        isResumingPendingQueue = false;
        notifyListeners();
      }
    }
  }

  Future<void> clearPendingDownloadQueue() async {
    await _offlineRepository.clearPendingDownloadQueue();
    if (_disposed) return;
    pendingDownloadQueue = const [];
    notifyListeners();
  }

  Future<int> purgeExpiredDownloads() async {
    if (isPurgingExpired) return 0;
    isPurgingExpired = true;
    notifyListeners();
    try {
      final removed = await _offlineRepository.purgeExpiredDownloads();
      if (_disposed) return removed;
      await refreshDownloads();
      return removed;
    } finally {
      if (!_disposed) {
        isPurgingExpired = false;
        notifyListeners();
      }
    }
  }

  void setHistorySearchQuery(String query) {
    if (historySearchQuery == query) return;
    historySearchQuery = query;
    notifyListeners();
  }

  Future<void> setWatchHistoryPaused(bool paused) async {
    if (isWatchHistoryPaused == paused) return;
    await _catalogRepository.setWatchHistoryPaused(paused);
    if (_disposed) return;
    isWatchHistoryPaused = paused;
    notifyListeners();
  }

  Future<void> clearAllWatchHistory() async {
    await _catalogRepository.clearAllWatchHistory();
    if (_disposed) return;
    continueWatching = const [];
    watchHistory = const [];
    notifyListeners();
  }

  Future<UserCollection?> createCollection(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return null;
    final now = DateTime.now().toUtc();
    final created = UserCollection(
      id: 'col-${now.microsecondsSinceEpoch}',
      name: trimmed,
      titleSlugs: const [],
      createdAt: now,
      updatedAt: now,
    );
    final saved = await _catalogRepository.upsertCollection(created);
    _syncCollectionUpsert(saved);
    if (_disposed) return saved;
    collections = [
      saved,
      ...collections.where((c) => c.id != saved.id),
    ];
    notifyListeners();
    return saved;
  }

  void _syncCollectionUpsert(UserCollection collection) {
    final syncRepo = userSyncRepository;
    if (syncRepo == null) return;
    unawaited(
      syncRepo.syncCollectionUpsert(
        collection,
        profileId: profileRepository?.activeProfileId,
      ),
    );
  }

  Future<UserCollection?> renameCollection(String id, String nextName) async {
    final trimmed = nextName.trim();
    if (trimmed.isEmpty) return null;
    final existing = collections.where((c) => c.id == id).firstOrNull;
    if (existing == null) return null;
    final updated = existing.copyWith(
      name: trimmed,
      updatedAt: DateTime.now().toUtc(),
    );
    final saved = await _catalogRepository.upsertCollection(updated);
    _syncCollectionUpsert(saved);
    if (_disposed) return saved;
    collections = [
      saved,
      ...collections.where((c) => c.id != saved.id),
    ];
    notifyListeners();
    return saved;
  }

  Future<void> deleteCollection(String id) async {
    await _catalogRepository.deleteCollection(id);
    final syncRepo = userSyncRepository;
    if (syncRepo != null) {
      unawaited(
        syncRepo.syncCollectionDelete(
          id,
          profileId: profileRepository?.activeProfileId,
        ),
      );
    }
    if (_disposed) return;
    collections = collections.where((c) => c.id != id).toList(growable: false);
    notifyListeners();
  }

  Future<void> addTitleToCollection(
    String collectionId,
    String titleSlug,
  ) async {
    final slug = titleSlug.trim();
    if (slug.isEmpty) return;
    final existing = collections.where((c) => c.id == collectionId).firstOrNull;
    if (existing == null || existing.titleSlugs.contains(slug)) return;
    final updated = existing.copyWith(
      titleSlugs: [...existing.titleSlugs, slug],
      updatedAt: DateTime.now().toUtc(),
    );
    final saved = await _catalogRepository.upsertCollection(updated);
    _syncCollectionUpsert(saved);
    if (_disposed) return;
    collections = collections
        .map((c) => c.id == saved.id ? saved : c)
        .toList(growable: false);
    notifyListeners();
  }

  Future<void> removeTitleFromCollection(
    String collectionId,
    String titleSlug,
  ) async {
    final slug = titleSlug.trim();
    final existing = collections.where((c) => c.id == collectionId).firstOrNull;
    if (existing == null || !existing.titleSlugs.contains(slug)) return;
    final updated = existing.copyWith(
      titleSlugs: existing.titleSlugs
          .where((item) => item != slug)
          .toList(growable: false),
      updatedAt: DateTime.now().toUtc(),
    );
    final saved = await _catalogRepository.upsertCollection(updated);
    _syncCollectionUpsert(saved);
    if (_disposed) return;
    collections = collections
        .map((c) => c.id == saved.id ? saved : c)
        .toList(growable: false);
    notifyListeners();
  }

  Future<void> toggleTitleInCollection(
    String collectionId,
    String titleSlug,
  ) async {
    final existing = collections.where((c) => c.id == collectionId).firstOrNull;
    if (existing == null) return;
    if (existing.titleSlugs.contains(titleSlug.trim())) {
      await removeTitleFromCollection(collectionId, titleSlug);
    } else {
      await addTitleToCollection(collectionId, titleSlug);
    }
  }

  Future<void> dismissContinueWatching(String episodeId) async {
    await _catalogRepository.removeLocalContinueWatching(episodeId);
    continueWatching = continueWatching
        .where((item) => item.episodeId != episodeId)
        .toList(growable: false);
    watchHistory = watchHistory
        .where((item) => item.episodeId != episodeId)
        .toList(growable: false);
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> removeFromWatchHistory(String episodeId) {
    return dismissContinueWatching(episodeId);
  }

  Future<void> removeFromWatchlist(String titleId) async {
    await _catalogRepository.removeFromWatchlist(
      titleId,
      syncRemote: _authSession.isSignedIn,
    );
    watchlist =
        watchlist.where((item) => item.id != titleId).toList(growable: false);
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> removeDownload(LocalOfflineRecord record) async {
    await _offlineRepository.removeDownload(record);
    await refreshDownloads();
  }

  void cancelDownload(String episodeId) {
    _offlineRepository.cancelDownload(episodeId);
  }

  Future<void> pauseDownload(String episodeId) {
    return _offlineRepository.pauseDownload(episodeId);
  }

  Future<void> resumeDownload(String episodeId) {
    return _offlineRepository.resumeDownload(episodeId);
  }

  @override
  void dispose() {
    _disposed = true;
    _authSession.removeListener(_onAuthChanged);
    profileRepository?.removeListener(_onProfileChanged);
    userSyncRepository?.removeListener(_onSyncChanged);
    activityBus?.removeListener(_onActivityBusChanged);
    super.dispose();
  }
}
