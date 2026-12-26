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
import 'settings_repository.dart';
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
  static const _kidsHomeCacheSettingKey = 'cached_home_catalog_kids_v5';
  static const Duration _homeMemoryCacheTtl = Duration(seconds: 30);

  final ApiClient _apiClient;
  final LocalOfflineDb? _localDb;
  final String Function()? _activeProfileIdProvider;
  final AuthSessionPort? _authSession;
  final UserSyncRepository? userSyncRepository;
  final UserActivityBus? activityBus;
  HomeCatalogResponse? _memoryHomeCache;
  DateTime? _memoryHomeCacheFetchedAt;
  bool _memoryHomeCacheIsKids = false;

  bool _isMemoryHomeCacheFreshFor(bool isKids) {
    final fetchedAt = _memoryHomeCacheFetchedAt;
    if (_memoryHomeCache == null ||
        fetchedAt == null ||
        _memoryHomeCacheIsKids != isKids) {
      return false;
    }
    return DateTime.now().difference(fetchedAt) < _homeMemoryCacheTtl;
  }

  bool get _isSignedIn => _authSession?.isSignedIn ?? false;

  String get _activeProfileId =>
      _activeProfileIdProvider?.call() ?? ViewerProfile.defaultProfileId;

  Future<HomeCatalogResponse?> readCachedHome({bool isKids = false}) async {
    if (_memoryHomeCache != null && _memoryHomeCacheIsKids == isKids) {
      return _memoryHomeCache;
    }
    final localDb = _localDb;
    if (localDb == null) return null;
    try {
      final key = isKids ? _kidsHomeCacheSettingKey : _homeCacheSettingKey;
      final raw = await localDb.getSetting(key);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final parsed = HomeCatalogResponse.fromJson(decoded);
        _memoryHomeCache = parsed;
        _memoryHomeCacheIsKids = isKids;
        return parsed;
      }
      if (decoded is Map) {
        final parsed = HomeCatalogResponse.fromJson(
          Map<String, dynamic>.from(decoded),
        );
        _memoryHomeCache = parsed;
        _memoryHomeCacheIsKids = isKids;
        return parsed;
      }
    } catch (_) {}
    return null;
  }

  Future<void> _persistCachedHome(
    Map<String, dynamic> rawJson, {
    required bool isKids,
  }) async {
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
      final key = isKids ? _kidsHomeCacheSettingKey : _homeCacheSettingKey;
      await localDb.setSetting(key, jsonEncode(slimmed));
    } catch (_) {}
  }

  Future<HomeCatalogResponse> getCachedOrFetchHome({bool isKids = false}) async {
    if (_isMemoryHomeCacheFreshFor(isKids)) {
      return _memoryHomeCache!;
    }
    final cached = await readCachedHome(isKids: isKids);
    if (cached != null) {
      return cached;
    }
    return fetchHome(isKids: isKids);
  }

  Future<HomeCatalogResponse> fetchHome({
    bool forceRefresh = false,
    bool isKids = false,
  }) async {
    if (!forceRefresh && _isMemoryHomeCacheFreshFor(isKids)) {
      return _memoryHomeCache!;
    }
    final params = <String, String>{
      if (forceRefresh) 'refresh': '1',
      if (isKids) 'kids': '1',
    };
    final json = await _apiClient.getJson(
      '/v1/catalog/home',
      queryParameters: params.isEmpty ? null : params,
      authenticated: false,
    );
    final rawMap = json as Map<String, dynamic>;
    final parsed = HomeCatalogResponse.fromJson(rawMap);
    _memoryHomeCache = parsed;
    _memoryHomeCacheIsKids = isKids;
    _memoryHomeCacheFetchedAt = DateTime.now();
    unawaited(_persistCachedHome(rawMap, isKids: isKids));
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
    bool isKids = false,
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
      if (isKids) 'kids': '1',
    };
    final json = await _apiClient.getJson(
      '/v1/catalog/titles',
      queryParameters: query,
      authenticated: false,
    );
    return PagedTitlesResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<PagedTitlesResponse> fetchTitles({
    String? type,
    String? genre,
    String? country,
    int? year,
    bool isKids = false,
    int page = 1,
    int limit = 20,
  }) =>
      listTitles(
        type: type,
        genre: genre,
        country: country,
        year: year,
        isKids: isKids,
        page: page,
        limit: limit,
      );

  Future<TitleDetail> fetchTitleDetail(
    String slug, {
    bool isKids = false,
  }) async {
    final json = await _apiClient.getJson(
      '/v1/catalog/titles/${Uri.encodeComponent(slug)}',
      queryParameters: isKids ? const {'kids': '1'} : null,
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
    bool isKids = false,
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
      if (isKids) 'kids': '1',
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
    bool isKids = false,
  }) async {
    final safeLimit = limit.clamp(1, 20);
    final trimmed = query.trim();
    try {
      final json = await _apiClient.getJson(
        '/v1/search/suggestions',
        queryParameters: {
          if (trimmed.isNotEmpty) 'q': trimmed,
          'limit': '$safeLimit',
          if (isKids) 'kids': '1',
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
    bool isKids = false,
    int page = 1,
    int limit = 24,
  }) async {
    final json = await _apiClient.getJson(
      '/v1/catalog/top-rated',
      queryParameters: {
        'page': '$page',
        'limit': '$limit',
        if (isKids) 'kids': '1',
      },
      authenticated: false,
    );
    return PagedTitlesResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<RecommendationResponse> fetchRecommendations({
    required List<String> preferredGenres,
    required List<String> preferredCountries,
    required List<String> excludeSlugs,
    bool isKids = false,
    int limit = 16,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/catalog/recommendations',
      queryParameters: isKids ? const {'kids': '1'} : null,
      body: {
        'profileId': _activeProfileId,
        'preferredGenres': preferredGenres,
        'preferredCountries': preferredCountries,
        'excludeSlugs': excludeSlugs,
        'limit': limit,
        if (isKids) 'kids': true,
      },
      authenticated: _isSignedIn,
    );
    return RecommendationResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<RandomTitleResponse> fetchRandomTitle({
    String? mood,
    String? type,
    String? genre,
    String? country,
    bool isKids = false,
    List<String> excludeSlugs = const [],
  }) async {
    final cleanedExcludes = excludeSlugs
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final params = <String, String>{
      if (mood != null && mood.trim().isNotEmpty) 'mood': mood.trim(),
      if (type != null && type.trim().isNotEmpty) 'type': type.trim(),
      if (genre != null && genre.trim().isNotEmpty) 'genre': genre.trim(),
      if (country != null && country.trim().isNotEmpty)
        'country': country.trim(),
      if (isKids) 'kids': '1',
      if (cleanedExcludes.isNotEmpty)
        'excludeSlugs': cleanedExcludes.join(','),
    };
    final json = await _apiClient.getJson(
      '/v1/catalog/random',
      queryParameters: params.isEmpty ? null : params,
      authenticated: false,
    );
    return RandomTitleResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<PersonFilmography> fetchPersonFilmography(
    String name, {
    bool isKids = false,
  }) async {
    final trimmed = name.trim();
    final json = await _apiClient.getJson(
      '/v1/catalog/people/${Uri.encodeComponent(trimmed)}',
      queryParameters: isKids ? const {'kids': '1'} : null,
      authenticated: false,
    );
    return PersonFilmography.fromJson(json as Map<String, dynamic>);
  }

  Future<List<WatchlistEpisodeUpdate>> checkWatchlistEpisodeUpdates(
    List<TitleSummary> watchlist,
  ) =>
      checkWatchlistUpdates(watchlist);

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
                  if (t.episodeCurrent != null) ...{
                    'knownEpisodeCurrent': t.episodeCurrent,
                    'episodeCurrent': t.episodeCurrent,
                  },
                })
            .toList(growable: false),
      },
      authenticated: false,
    );
    final rawList = json is List
        ? json
        : (json is Map<String, dynamic>
            ? ((json['updates'] ?? json['items']) as List<dynamic>? ?? const [])
            : const []);
    return rawList
        .whereType<Map>()
        .map(
          (item) => WatchlistEpisodeUpdate.fromJson(
            item is Map<String, dynamic>
                ? item
                : Map<String, dynamic>.from(item),
          ),
        )
        .toList(growable: false);
  }

  Future<PagedTitlesResponse> fetchLatestTitles({
    String? source,
    String? category,
    bool isKids = false,
    int page = 1,
    int limit = 24,
  }) async {
    final params = <String, String>{
      'page': '$page',
      'limit': '$limit',
      if (source != null && source.isNotEmpty) 'source': source,
      if (category != null && category.isNotEmpty) 'category': category,
      if (isKids) 'kids': '1',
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

  Future<ReleaseScheduleResponse> fetchReleaseSchedule({
    bool isKids = false,
  }) async {
    final json = await _apiClient.getJson(
      '/v1/catalog/schedule',
      queryParameters: isKids ? const {'kids': '1'} : null,
      authenticated: false,
    );
    return ReleaseScheduleResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<UpcomingCatalogResponse> fetchUpcomingCatalog({
    int? year,
    int? month,
    bool isKids = false,
    int page = 1,
    int limit = 60,
  }) async {
    final params = <String, String>{
      'page': '$page',
      'limit': '$limit',
      if (year != null) 'year': '$year',
      if (month != null) 'month': '$month',
      if (isKids) 'kids': '1',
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
    final localDb = _localDb;
    final profileId = _activeProfileId;
    if (localDb != null) {
      await localDb.setWatchHistoryPaused(
        paused,
        profileId: profileId,
      );
      await localDb.setSetting(
        SettingsRepository.settingsUpdatedAtKey,
        DateTime.now().toUtc().toIso8601String(),
      );
    }
    if (_isSignedIn) {
      final pausedByProfile = <String, bool>{profileId: paused};
      if (localDb != null) {
        try {
          final profiles = await localDb.listViewerProfiles();
          for (final profile in profiles) {
            if (profile.id == profileId) continue;
            pausedByProfile[profile.id] =
                await localDb.isWatchHistoryPaused(profileId: profile.id);
          }
        } catch (_) {}
      }
      unawaited(_syncRemoteWatchHistoryPaused(pausedByProfile));
    }
  }

  Future<void> _syncRemoteWatchHistoryPaused(
    Map<String, bool> watchHistoryPausedByProfile,
  ) async {
    try {
      await _apiClient.putJson(
        '/v1/activity/settings',
        body: {
          'watchHistoryPausedByProfile': watchHistoryPausedByProfile,
        },
      );
    } catch (_) {}
  }

  Future<void> clearAllWatchHistory() async {
    final profileId = _activeProfileId;
    await _localDb?.clearAllWatchHistory(profileId: profileId);
    activityBus?.notifyWatchProgressChanged();
    if (_isSignedIn) {
      await _clearRemoteWatchHistory(profileId);
    }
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

  Future<void> _clearRemoteWatchHistory(String profileId) async {
    try {
      await _apiClient.deleteJson(
        '/v1/activity/progress',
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
