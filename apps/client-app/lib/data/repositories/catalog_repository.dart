import 'dart:async';
import 'dart:convert';

import '../../core/user_activity_bus.dart';
import '../../domain/models/commercial_models.dart';
import '../../domain/models/sync_models.dart';
import '../../domain/models/title_models.dart';
import '../../domain/models/user_collection.dart';
import '../../domain/models/viewer_profile.dart';
import '../../domain/ports/auth_session_port.dart';
import '../services/api_client.dart';
import '../services/local_offline_db.dart';
import 'user_sync_repository.dart';

class SearchSuggestionsResponse {
  const SearchSuggestionsResponse({
    this.suggestions = const [],
    this.trending = const [],
    this.didYouMean,
  });

  final List<String> suggestions;
  final List<String> trending;
  final String? didYouMean;

  factory SearchSuggestionsResponse.fromJson(Map<String, dynamic> json) {
    List<String> parseStrings(Object? raw) {
      if (raw is! List) return const [];
      final out = <String>[];
      final seen = <String>{};
      for (final item in raw) {
        final text = item?.toString().trim() ?? '';
        if (text.isNotEmpty && seen.add(text)) {
          out.add(text);
        }
      }
      return List<String>.unmodifiable(out);
    }

    final rawDidYouMean = json['didYouMean']?.toString().trim();
    return SearchSuggestionsResponse(
      suggestions: parseStrings(json['suggestions']),
      trending: parseStrings(json['trending']),
      didYouMean: (rawDidYouMean != null && rawDidYouMean.isNotEmpty)
          ? rawDidYouMean
          : null,
    );
  }
}

class CatalogRepository {
  CatalogRepository({
    required this._apiClient,
    this._localDb,
    this._activeProfileIdProvider,
    this._authSession,
    this.userSyncRepository,
    this.activityBus,
  });

  static const _homeCacheSettingKey = 'cached_home_catalog_v5';
  static const Duration _homeMemoryCacheTtl = Duration(seconds: 30);

  final ApiClient _apiClient;
  final LocalOfflineDb? _localDb;
  final String Function()? _activeProfileIdProvider;
  final AuthSessionPort? _authSession;
  final UserSyncRepository? userSyncRepository;
  final UserActivityBus? activityBus;
  HomeCatalogResponse? _memoryHomeCache;
  DateTime? _memoryHomeCacheFetchedAt;

  bool get _isMemoryHomeCacheFresh {
    final fetchedAt = _memoryHomeCacheFetchedAt;
    if (_memoryHomeCache == null || fetchedAt == null) return false;
    return DateTime.now().difference(fetchedAt) < _homeMemoryCacheTtl;
  }

  bool get _isSignedIn => _authSession?.isSignedIn ?? false;

  String get _activeProfileId =>
      _activeProfileIdProvider?.call() ?? ViewerProfile.defaultProfileId;

  Future<HomeCatalogResponse?> readCachedHome() async {
    if (_memoryHomeCache != null) {
      return _memoryHomeCache;
    }
    final localDb = _localDb;
    if (localDb == null) return null;
    try {
      final raw = await localDb.getSetting(_homeCacheSettingKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final parsed = HomeCatalogResponse.fromJson(decoded);
        _memoryHomeCache = parsed;
        return parsed;
      }
      if (decoded is Map) {
        final parsed = HomeCatalogResponse.fromJson(
          Map<String, dynamic>.from(decoded),
        );
        _memoryHomeCache = parsed;
        return parsed;
      }
    } catch (_) {}
    return null;
  }

  Future<void> _persistCachedHome(Map<String, dynamic> rawJson) async {
    final localDb = _localDb;
    if (localDb == null) return;
    try {
      final rawRails = rawJson['rails'];
      final slimmedRails = rawRails is List
          ? rawRails.take(10).toList(growable: false)
          : const <dynamic>[];
      final slimmed = <String, dynamic>{
        if (rawJson['featured'] != null) 'featured': rawJson['featured'],
        'rails': slimmedRails,
        if (rawJson['genres'] != null) 'genres': rawJson['genres'],
        if (rawJson['countries'] != null) 'countries': rawJson['countries'],
        if (rawJson['sources'] != null) 'sources': rawJson['sources'],
      };
      await localDb.setSetting(_homeCacheSettingKey, jsonEncode(slimmed));
    } catch (_) {}
  }

  Future<HomeCatalogResponse> getCachedOrFetchHome() async {
    if (_isMemoryHomeCacheFresh) {
      return _memoryHomeCache!;
    }
    final cached = await readCachedHome();
    if (cached != null) {
      return cached;
    }
    return fetchHome();
  }

  Future<HomeCatalogResponse> fetchHome({bool forceRefresh = false}) async {
    if (!forceRefresh && _isMemoryHomeCacheFresh) {
      return _memoryHomeCache!;
    }
    final json = await _apiClient.getJson(
      forceRefresh ? '/v1/catalog/home?refresh=1' : '/v1/catalog/home',
      authenticated: false,
    );
    final rawMap = json as Map<String, dynamic>;
    final parsed = HomeCatalogResponse.fromJson(rawMap);
    _memoryHomeCache = parsed;
    _memoryHomeCacheFetchedAt = DateTime.now();
    unawaited(_persistCachedHome(rawMap));
    return parsed;
  }

  Future<void> prewarmEpisode({
    required String episodeId,
    String? sourceId,
  }) async {
    final normalized = episodeId.trim();
    if (normalized.isEmpty) return;
    try {
      await _apiClient.postJson(
        '/v1/playback/prewarm',
        body: {
          'episodeId': normalized,
          if (sourceId != null && sourceId.trim().isNotEmpty)
            'sourceId': sourceId.trim(),
        },
        authenticated: _isSignedIn,
      );
    } catch (_) {}
  }

  Future<PagedTitlesResponse> listTitles({
    String? type,
    String? genre,
    String? country,
    int? year,
    int page = 1,
    int limit = 20,
  }) async {
    final query = <String, String>{
      'page': '$page',
      'limit': '$limit',
      if (type != null && type.isNotEmpty) 'type': type,
      if (genre != null && genre.isNotEmpty) 'genre': genre,
      if (country != null && country.isNotEmpty) 'country': country,
      if (year != null) 'year': '$year',
    };
    final json = await _apiClient.getJson(
      '/v1/catalog/titles',
      queryParameters: query,
      authenticated: false,
    );
    return PagedTitlesResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<TitleDetail> fetchTitleDetail(String slug) async {
    final json = await _apiClient.getJson(
      '/v1/catalog/titles/${Uri.encodeComponent(slug)}',
      authenticated: false,
    );
    return TitleDetail.fromJson(json as Map<String, dynamic>);
  }

  Future<PagedTitlesResponse> searchTitles({
    String? query,
    String? source,
    String? category,
    String? type,
    String? genre,
    String? country,
    int? year,
    String? sort,
    int page = 1,
    int limit = 20,
  }) async {
    final params = <String, String>{
      'page': '$page',
      'limit': '$limit',
      if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
      if (source != null && source.isNotEmpty) 'source': source,
      if (category != null && category.isNotEmpty) 'category': category,
      if (type != null && type.isNotEmpty) 'type': type,
      if (genre != null && genre.isNotEmpty) 'genre': genre,
      if (country != null && country.isNotEmpty) 'country': country,
      if (year != null) 'year': '$year',
      if (sort != null && sort.isNotEmpty) 'sort': sort,
    };
    final json = await _apiClient.getJson(
      '/v1/search',
      queryParameters: params,
      authenticated: false,
    );
    return PagedTitlesResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<SearchSuggestionsResponse> fetchSearchSuggestions(
    String query, {
    int limit = 8,
  }) async {
    final safeLimit = limit.clamp(1, 20);
    final trimmed = query.trim();
    try {
      final json = await _apiClient.getJson(
        '/v1/search/suggestions',
        queryParameters: {
          if (trimmed.isNotEmpty) 'q': trimmed,
          'limit': '$safeLimit',
        },
        authenticated: false,
      );
      if (json is Map<String, dynamic>) {
        return SearchSuggestionsResponse.fromJson(json);
      }
      if (json is Map) {
        return SearchSuggestionsResponse.fromJson(
          Map<String, dynamic>.from(json),
        );
      }
    } catch (_) {}
    return const SearchSuggestionsResponse();
  }

  Future<PagedTitlesResponse> fetchTopRatedTitles({
    int page = 1,
    int limit = 24,
  }) async {
    final json = await _apiClient.getJson(
      '/v1/catalog/top-rated',
      queryParameters: {
        'page': '$page',
        'limit': '$limit',
      },
      authenticated: false,
    );
    return PagedTitlesResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<RecommendationResponse> fetchRecommendations({
    required List<String> preferredGenres,
    required List<String> preferredCountries,
    required List<String> excludeSlugs,
    int limit = 16,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/catalog/recommendations',
      body: {
        'profileId': _activeProfileId,
        'preferredGenres': preferredGenres,
        'preferredCountries': preferredCountries,
        'excludeSlugs': excludeSlugs,
        'limit': limit,
      },
      authenticated: _isSignedIn,
    );
    return RecommendationResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<List<WatchlistEpisodeUpdate>> checkWatchlistUpdates(
    List<TitleSummary> watchlist,
  ) async {
    if (watchlist.isEmpty) return const [];
    final json = await _apiClient.postJson(
      '/v1/catalog/watchlist-updates',
      body: {
        'items': watchlist
            .map((t) => {
                  'slug': t.slug,
                  if (t.episodeCurrent != null)
                    'episodeCurrent': t.episodeCurrent,
                })
            .toList(growable: false),
      },
      authenticated: false,
    );
    final rawList = json is List
        ? json
        : (json is Map<String, dynamic>
            ? (json['items'] as List<dynamic>? ?? const [])
            : const []);
    return rawList
        .map(
          (item) =>
              WatchlistEpisodeUpdate.fromJson(item as Map<String, dynamic>),
        )
        .toList(growable: false);
  }

  Future<PagedTitlesResponse> fetchLatestTitles({
    String? source,
    String? category,
    int page = 1,
    int limit = 24,
  }) async {
    final params = <String, String>{
      'page': '$page',
      'limit': '$limit',
      if (source != null && source.isNotEmpty) 'source': source,
      if (category != null && category.isNotEmpty) 'category': category,
    };
    final json = await _apiClient.getJson(
      '/v1/catalog/latest',
      queryParameters: params,
      authenticated: false,
    );
    return PagedTitlesResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<List<CatalogSourceOption>> fetchCatalogSources() async {
    final json = await _apiClient.getJson(
      '/v1/catalog/sources',
      authenticated: true,
    );
    final rawList = json is List
        ? json
        : (json is Map<String, dynamic>
            ? ((json['sources'] ?? json['items']) as List<dynamic>? ?? const [])
            : const []);
    return rawList
        .map((item) => CatalogSourceOption.fromJson(item as Map<String, dynamic>))
        .toList(growable: false);
  }

  Future<ReleaseScheduleResponse> fetchReleaseSchedule() async {
    final json = await _apiClient.getJson(
      '/v1/catalog/schedule',
      authenticated: false,
    );
    return ReleaseScheduleResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<UpcomingCatalogResponse> fetchUpcomingCatalog({
    int? year,
    int? month,
    int page = 1,
    int limit = 60,
  }) async {
    final params = <String, String>{
      'page': '$page',
      'limit': '$limit',
      if (year != null) 'year': '$year',
      if (month != null) 'month': '$month',
    };
    final json = await _apiClient.getJson(
      '/v1/catalog/upcoming',
      queryParameters: params,
      authenticated: false,
    );
    return UpcomingCatalogResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<void> _awaitInFlightSyncIfNeeded() async {
    final sync = userSyncRepository?.inFlightSync;
    if (sync != null) {
      try {
        await sync;
      } catch (_) {}
    }
  }

  ContinueWatchingItem _normalizeContinueWatchingItem(ContinueWatchingItem item) {
    final reachedEnd = item.durationSeconds > 0 &&
        item.positionSeconds >= item.durationSeconds * 0.95;
    if (reachedEnd && !item.completed) {
      return item.copyWith(completed: true);
    }
    return item;
  }

  Future<List<ContinueWatchingItem>> fetchContinueWatching({
    bool includeRemote = false,
  }) async {
    final profileId = _activeProfileId;
    if (!includeRemote || !_isSignedIn) {
      return await _localDb?.listContinueWatching(profileId: profileId) ??
          const <ContinueWatchingItem>[];
    }

    await _awaitInFlightSyncIfNeeded();
    final localItems = await _localDb?.listContinueWatching(
          profileId: profileId,
        ) ??
        const <ContinueWatchingItem>[];
    final requestStartedAt = DateTime.now().toUtc();

    try {
      final json = await _apiClient.getJson(
        '/v1/activity/continue-watching',
        queryParameters: {
          'profileId': profileId,
          'includeCompleted': 'true',
        },
      );
      final list = json as List<dynamic>;
      final allRemoteItems = list
          .map(
            (item) => _normalizeContinueWatchingItem(
              ContinueWatchingItem.fromJson(item as Map<String, dynamic>),
            ),
          )
          .toList(growable: false);
      if (_localDb != null) {
        await _localDb.mergeProfileContinueWatching(
          profileId,
          allRemoteItems,
          syncStartedAt: requestStartedAt,
          pruneMissingBeforeSync: true,
        );
        return await _localDb.listContinueWatching(profileId: profileId);
      }
      return allRemoteItems
          .where((item) => !item.completed)
          .toList(growable: false);
    } catch (_) {
      return localItems;
    }
  }

  Future<List<ContinueWatchingItem>> fetchWatchHistory({
    bool includeRemote = false,
    int limit = 60,
  }) async {
    final profileId = _activeProfileId;
    if (!includeRemote || !_isSignedIn) {
      return await _localDb?.listWatchHistory(
            limit: limit,
            profileId: profileId,
          ) ??
          const <ContinueWatchingItem>[];
    }

    await _awaitInFlightSyncIfNeeded();
    final localItems = await _localDb?.listWatchHistory(
          limit: limit,
          profileId: profileId,
        ) ??
        const <ContinueWatchingItem>[];
    final requestStartedAt = DateTime.now().toUtc();

    try {
      final json = await _apiClient.getJson(
        '/v1/activity/continue-watching',
        queryParameters: {
          'profileId': profileId,
          'includeCompleted': 'true',
        },
      );
      final list = json as List<dynamic>;
      final remoteItems = list
          .map(
            (item) => _normalizeContinueWatchingItem(
              ContinueWatchingItem.fromJson(item as Map<String, dynamic>),
            ),
          )
          .toList(growable: false);
      if (_localDb != null) {
        await _localDb.mergeProfileContinueWatching(
          profileId,
          remoteItems,
          syncStartedAt: requestStartedAt,
          pruneMissingBeforeSync: true,
        );
        return await _localDb.listWatchHistory(limit: limit, profileId: profileId);
      }
      return remoteItems.take(limit).toList(growable: false);
    } catch (_) {
      return localItems;
    }
  }

  Future<ContinueWatchingItem?> getLatestTitleProgress(String titleSlug) async {
    final profileId = _activeProfileId;
    if (_isSignedIn) {
      await _awaitInFlightSyncIfNeeded();
      final requestStartedAt = DateTime.now().toUtc();
      try {
        final json = await _apiClient.getJson(
          '/v1/activity/continue-watching',
          queryParameters: {
            'profileId': profileId,
            'includeCompleted': 'true',
          },
        );
        if (json is List) {
          final remoteItems = json
              .whereType<Map>()
              .map(
                (raw) => _normalizeContinueWatchingItem(
                  ContinueWatchingItem.fromJson(
                    raw is Map<String, dynamic>
                        ? raw
                        : Map<String, dynamic>.from(raw),
                  ),
                ),
              )
              .toList(growable: false);
          if (_localDb != null) {
            await _localDb.mergeProfileContinueWatching(
              profileId,
              remoteItems,
              syncStartedAt: requestStartedAt,
              pruneMissingBeforeSync: true,
            );
            return await _localDb.getLatestWatchProgressByTitle(
              titleSlug,
              profileId: profileId,
            );
          }
          final matching = remoteItems
              .where((item) => item.titleSlug == titleSlug)
              .toList(growable: false)
            ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
          return matching.isNotEmpty ? matching.first : null;
        }
      } catch (_) {}
    }
    return _localDb?.getLatestWatchProgressByTitle(
      titleSlug,
      profileId: profileId,
    );
  }

  Future<void> removeLocalContinueWatching(String episodeId) async {
    final profileId = _activeProfileId;
    await _localDb?.deleteWatchProgress(
      episodeId,
      profileId: profileId,
    );
    activityBus?.notifyWatchProgressChanged();
    if (_isSignedIn) {
      unawaited(_deleteRemoteWatchProgress(episodeId, profileId));
    }
  }

  Future<bool> isWatchHistoryPaused() async {
    return await _localDb?.isWatchHistoryPaused(profileId: _activeProfileId) ??
        false;
  }

  Future<void> setWatchHistoryPaused(bool paused) async {
    await _localDb?.setWatchHistoryPaused(
      paused,
      profileId: _activeProfileId,
    );
  }

  Future<void> clearAllWatchHistory() async {
    await _localDb?.clearAllWatchHistory(profileId: _activeProfileId);
    activityBus?.notifyWatchProgressChanged();
  }

  Future<List<UserCollection>> listCollections() async {
    return await _localDb?.listCollections(profileId: _activeProfileId) ??
        const <UserCollection>[];
  }

  Future<UserCollection> upsertCollection(UserCollection collection) async {
    final localDb = _localDb;
    if (localDb == null) return collection;
    return localDb.upsertCollection(collection, profileId: _activeProfileId);
  }

  Future<void> deleteCollection(String id) async {
    await _localDb?.deleteCollection(id, profileId: _activeProfileId);
  }

  Future<List<TitleSummary>> fetchWatchlist({
    bool includeRemote = false,
  }) async {
    final profileId = _activeProfileId;
    if (!includeRemote || !_isSignedIn) {
      return await _localDb?.listWatchlist(profileId: profileId) ??
          const <TitleSummary>[];
    }

    await _awaitInFlightSyncIfNeeded();
    final localItems =
        await _localDb?.listWatchlist(profileId: profileId) ??
            const <TitleSummary>[];
    final requestStartedAt = DateTime.now().toUtc();

    try {
      final json = await _apiClient.getJson(
        '/v1/activity/watchlist',
        queryParameters: {'profileId': profileId},
      );
      final list = json as List<dynamic>;
      final timestamped = <TimestampedWatchlistItem>[];
      final fallbackTitles = <TitleSummary>[];
      var untimestampedIndex = 0;
      for (final raw in list) {
        if (raw is! Map) continue;
        final map = raw is Map<String, dynamic>
            ? raw
            : Map<String, dynamic>.from(raw);
        final title = TitleSummary.fromJson(map);
        fallbackTitles.add(title);
        final parsedSavedAt = DateTime.tryParse(
          (map['savedAt'] ?? map['saved_at'])?.toString() ?? '',
        )?.toUtc();
        final savedAt = parsedSavedAt ??
            requestStartedAt.subtract(
              Duration(milliseconds: (++untimestampedIndex)),
            );
        timestamped.add(
          TimestampedWatchlistItem(
            title: title,
            savedAt: savedAt,
            hasExplicitTimestamp: parsedSavedAt != null,
          ),
        );
      }
      if (_localDb != null) {
        await _localDb.mergeProfileWatchlist(
          profileId,
          timestamped,
          syncStartedAt: requestStartedAt,
          pruneMissingBeforeSync: true,
        );
        return await _localDb.listWatchlist(profileId: profileId);
      }
      return fallbackTitles;
    } catch (_) {
      return localItems;
    }
  }

  Future<bool> saveToWatchlist(
    TitleSummary title, {
    bool syncRemote = false,
  }) async {
    final profileId = _activeProfileId;
    await _localDb?.upsertWatchlist(title, profileId: profileId);
    final pushedAt = DateTime.now().toUtc();
    activityBus?.notifyWatchlistChanged();
    if (!syncRemote && !_isSignedIn) return true;
    try {
      final saved = await addToWatchlist(
        title.id,
        titleSlug: title.slug,
        title: title.title,
        titleJson: title.toJson(),
        profileId: profileId,
      );
      await _localDb?.markSyncEntityClean(
        SyncTombstone.typeWatchlist,
        profileId: profileId,
        entityId: title.id,
        upTo: pushedAt,
      );
      return saved;
    } catch (_) {
      return true;
    }
  }

  Future<bool> addToWatchlist(
    String titleId, {
    String? titleSlug,
    String? title,
    Map<String, dynamic>? titleJson,
    String? profileId,
  }) async {
    final json = await _apiClient.putJson(
      '/v1/activity/watchlist/${Uri.encodeComponent(titleId)}',
      body: {
        ...?titleJson,
        'profileId': profileId ?? _activeProfileId,
        'titleId': titleId,
        if (titleSlug != null && titleSlug.isNotEmpty) 'titleSlug': titleSlug,
        if (title != null && title.isNotEmpty) 'title': title,
      },
    );
    return (json as Map<String, dynamic>)['saved'] as bool? ?? true;
  }

  Future<bool> removeFromWatchlist(
    String titleId, {
    bool syncRemote = false,
  }) async {
    final profileId = _activeProfileId;
    await _localDb?.removeWatchlist(titleId, profileId: profileId);
    activityBus?.notifyWatchlistChanged();
    if (!syncRemote && !_isSignedIn) return true;
    try {
      final json = await _apiClient.deleteJson(
        '/v1/activity/watchlist/${Uri.encodeComponent(titleId)}',
        queryParameters: {'profileId': profileId},
      );
      return (json as Map<String, dynamic>)['removed'] as bool? ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<bool> isTitleInLocalWatchlist(String titleId) async {
    return await _localDb?.isInWatchlist(titleId, profileId: _activeProfileId) ??
        false;
  }

  Future<List<String>> getSearchHistory() async {
    final profileId = _activeProfileId;
    if (_isSignedIn) {
      await _awaitInFlightSyncIfNeeded();
      final requestStartedAt = DateTime.now().toUtc();
      try {
        final json = await _apiClient.getJson(
          '/v1/activity/search-history',
          queryParameters: {
            'profileId': profileId,
            'limit': '30',
          },
        );
        if (json is List) {
          final timestamped = <TimestampedSearchHistoryItem>[];
          final queries = <String>[];
          var untimestampedIndex = 0;
          for (final item in json) {
            if (item is Map) {
              final q = (item['query'] ?? '').toString().trim();
              if (q.isEmpty) continue;
              final parsedSearchedAt = DateTime.tryParse(
                (item['searchedAt'] ?? item['searched_at'])?.toString() ?? '',
              )?.toUtc();
              final searchedAt = parsedSearchedAt ??
                  requestStartedAt.subtract(
                    Duration(milliseconds: (++untimestampedIndex)),
                  );
              queries.add(q);
              timestamped.add(
                TimestampedSearchHistoryItem(
                  query: q,
                  searchedAt: searchedAt,
                  hasExplicitTimestamp: parsedSearchedAt != null,
                ),
              );
            } else {
              final q = item?.toString().trim() ?? '';
              if (q.isEmpty) continue;
              queries.add(q);
              timestamped.add(
                TimestampedSearchHistoryItem(
                  query: q,
                  searchedAt: requestStartedAt.subtract(
                    Duration(milliseconds: (++untimestampedIndex)),
                  ),
                  hasExplicitTimestamp: false,
                ),
              );
            }
          }
          if (_localDb != null) {
            await _localDb.mergeProfileSearchHistory(
              profileId,
              timestamped,
              syncStartedAt: requestStartedAt,
              pruneMissingBeforeSync: true,
            );
            return await _localDb.listSearchHistory(profileId: profileId);
          }
          return queries;
        }
      } catch (_) {}
    }
    return await _localDb?.listSearchHistory(profileId: profileId) ??
        const <String>[];
  }

  Future<void> recordSearchQuery(String query) async {
    final normalized = query.trim();
    if (normalized.isEmpty) return;
    final profileId = _activeProfileId;
    await _localDb?.addSearchQuery(normalized, profileId: profileId);
    final pushedAt = DateTime.now().toUtc();
    activityBus?.notifySearchHistoryChanged();
    if (_isSignedIn) {
      unawaited(_pushRemoteSearchQuery(normalized, profileId, pushedAt));
    }
  }

  Future<void> removeSearchQuery(String query) async {
    final normalized = query.trim();
    if (normalized.isEmpty) return;
    final profileId = _activeProfileId;
    await _localDb?.deleteSearchQuery(normalized, profileId: profileId);
    activityBus?.notifySearchHistoryChanged();
    if (_isSignedIn) {
      unawaited(_deleteRemoteSearchQuery(normalized, profileId));
    }
  }

  Future<void> clearSearchHistory() async {
    final profileId = _activeProfileId;
    await _localDb?.clearSearchHistory(profileId: profileId);
    activityBus?.notifySearchHistoryChanged();
    if (_isSignedIn) {
      unawaited(_clearRemoteSearchHistory(profileId));
    }
  }

  Future<void> _deleteRemoteWatchProgress(
    String episodeId,
    String profileId,
  ) async {
    try {
      await _apiClient.deleteJson(
        '/v1/activity/progress/${Uri.encodeComponent(episodeId)}',
        queryParameters: {'profileId': profileId},
      );
    } catch (_) {}
  }

  Future<void> _pushRemoteSearchQuery(
    String query,
    String profileId,
    DateTime pushedAt,
  ) async {
    try {
      await _apiClient.postJson(
        '/v1/activity/search-history',
        body: {
          'profileId': profileId,
          'query': query,
        },
      );
      await _localDb?.markSyncEntityClean(
        SyncTombstone.typeSearchHistory,
        profileId: profileId,
        entityId: query,
        upTo: pushedAt,
      );
    } catch (_) {}
  }

  Future<void> _deleteRemoteSearchQuery(String query, String profileId) async {
    try {
      await _apiClient.deleteJson(
        '/v1/activity/search-history',
        queryParameters: {
          'profileId': profileId,
          'query': query,
        },
      );
    } catch (_) {}
  }

  Future<void> _clearRemoteSearchHistory(String profileId) async {
    try {
      await _apiClient.deleteJson(
        '/v1/activity/search-history',
        queryParameters: {'profileId': profileId},
      );
    } catch (_) {}
  }
}
