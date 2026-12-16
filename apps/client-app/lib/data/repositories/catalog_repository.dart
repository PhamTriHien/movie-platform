import 'dart:async';
import 'dart:convert';

import '../../domain/models/commercial_models.dart';
import '../../domain/models/title_models.dart';
import '../../domain/models/viewer_profile.dart';
import '../../domain/ports/auth_session_port.dart';
import '../services/api_client.dart';
import '../services/local_offline_db.dart';

class CatalogRepository {
  CatalogRepository({
    required this._apiClient,
    this._localDb,
    this._activeProfileIdProvider,
    this._authSession,
  });

  static const _homeCacheSettingKey = 'cached_home_catalog_v3';

  final ApiClient _apiClient;
  final LocalOfflineDb? _localDb;
  final String Function()? _activeProfileIdProvider;
  final AuthSessionPort? _authSession;
  HomeCatalogResponse? _memoryHomeCache;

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

  Future<HomeCatalogResponse> fetchHome({bool forceRefresh = false}) async {
    final json = await _apiClient.getJson(
      forceRefresh ? '/v1/catalog/home?refresh=1' : '/v1/catalog/home',
      authenticated: false,
    );
    final rawMap = json as Map<String, dynamic>;
    final parsed = HomeCatalogResponse.fromJson(rawMap);
    _memoryHomeCache = parsed;
    unawaited(_persistCachedHome(rawMap));
    return parsed;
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
        'preferredGenres': preferredGenres,
        'preferredCountries': preferredCountries,
        'excludeSlugs': excludeSlugs,
        'limit': limit,
      },
      authenticated: false,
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
      authenticated: false,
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

  Future<List<ContinueWatchingItem>> fetchContinueWatching({
    bool includeRemote = false,
  }) async {
    final profileId = _activeProfileId;
    final localItems = await _localDb?.listContinueWatching(
          profileId: profileId,
        ) ??
        const <ContinueWatchingItem>[];
    if (!includeRemote || !_isSignedIn) {
      return localItems;
    }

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
            (item) =>
                ContinueWatchingItem.fromJson(item as Map<String, dynamic>),
          )
          .toList(growable: false);
      await _localDb?.replaceProfileContinueWatching(profileId, allRemoteItems);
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
    final localItems = await _localDb?.listWatchHistory(
          limit: limit,
          profileId: profileId,
        ) ??
        const <ContinueWatchingItem>[];
    if (!includeRemote || !_isSignedIn) {
      return localItems;
    }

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
            (item) =>
                ContinueWatchingItem.fromJson(item as Map<String, dynamic>),
          )
          .toList(growable: false);
      await _localDb?.replaceProfileContinueWatching(profileId, remoteItems);
      return remoteItems.take(limit).toList(growable: false);
    } catch (_) {
      return localItems;
    }
  }

  Future<ContinueWatchingItem?> getLatestTitleProgress(String titleSlug) async {
    final profileId = _activeProfileId;
    if (_isSignedIn) {
      try {
        final json = await _apiClient.getJson(
          '/v1/activity/continue-watching',
          queryParameters: {
            'profileId': profileId,
            'includeCompleted': 'true',
          },
        );
        if (json is List) {
          final matching = json
              .whereType<Map>()
              .map(
                (raw) => ContinueWatchingItem.fromJson(
                  raw is Map<String, dynamic>
                      ? raw
                      : Map<String, dynamic>.from(raw),
                ),
              )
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
    if (_isSignedIn) {
      unawaited(_deleteRemoteWatchProgress(episodeId, profileId));
    }
  }

  Future<List<TitleSummary>> fetchWatchlist({
    bool includeRemote = false,
  }) async {
    final profileId = _activeProfileId;
    final localItems =
        await _localDb?.listWatchlist(profileId: profileId) ??
            const <TitleSummary>[];
    if (!includeRemote || !_isSignedIn) {
      return localItems;
    }

    try {
      final json = await _apiClient.getJson(
        '/v1/activity/watchlist',
        queryParameters: {'profileId': profileId},
      );
      final list = json as List<dynamic>;
      final remoteItems = list
          .map((item) => TitleSummary.fromJson(item as Map<String, dynamic>))
          .toList(growable: false);
      await _localDb?.replaceProfileWatchlist(profileId, remoteItems);
      return remoteItems;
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
    if (!syncRemote && !_isSignedIn) return true;
    try {
      return await addToWatchlist(
        title.id,
        titleSlug: title.slug,
        title: title.title,
        titleJson: title.toJson(),
        profileId: profileId,
      );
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
      try {
        final json = await _apiClient.getJson(
          '/v1/activity/search-history',
          queryParameters: {
            'profileId': profileId,
            'limit': '30',
          },
        );
        if (json is List) {
          final queries = <String>[];
          for (final item in json) {
            final q = item is Map
                ? (item['query'] ?? '').toString().trim()
                : (item?.toString().trim() ?? '');
            if (q.isNotEmpty) {
              queries.add(q);
            }
          }
          await _localDb?.replaceProfileSearchHistory(profileId, queries);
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
    if (_isSignedIn) {
      unawaited(_pushRemoteSearchQuery(normalized, profileId));
    }
  }

  Future<void> removeSearchQuery(String query) async {
    final normalized = query.trim();
    if (normalized.isEmpty) return;
    final profileId = _activeProfileId;
    await _localDb?.deleteSearchQuery(normalized, profileId: profileId);
    if (_isSignedIn) {
      unawaited(_deleteRemoteSearchQuery(normalized, profileId));
    }
  }

  Future<void> clearSearchHistory() async {
    final profileId = _activeProfileId;
    await _localDb?.clearSearchHistory(profileId: profileId);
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

  Future<void> _pushRemoteSearchQuery(String query, String profileId) async {
    try {
      await _apiClient.postJson(
        '/v1/activity/search-history',
        body: {
          'profileId': profileId,
          'query': query,
        },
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
