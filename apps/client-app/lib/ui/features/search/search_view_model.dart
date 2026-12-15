import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../../domain/ports/auth_session_port.dart';

class SearchViewModel extends ChangeNotifier {
  SearchViewModel({
    required this._catalogRepository,
    this.profileRepository,
    this.authSession,
    this.userSyncRepository,
  }) {
    _lastProfileId = profileRepository?.activeProfileId;
    _lastIsKids = profileRepository?.isKidsMode ?? false;
    _wasSignedIn = authSession?.isSignedIn ?? false;
    _lastSyncVersion = userSyncRepository?.syncVersion ?? 0;
    profileRepository?.addListener(_onProfileChanged);
    authSession?.addListener(_onAuthChanged);
    userSyncRepository?.addListener(_onSyncChanged);
  }

  final CatalogRepository _catalogRepository;
  final ProfileRepository? profileRepository;
  final AuthSessionPort? authSession;
  final UserSyncRepository? userSyncRepository;
  String? _lastProfileId;
  bool _lastIsKids = false;
  bool _wasSignedIn = false;
  int _lastSyncVersion = 0;

  bool get isKidsMode => profileRepository?.isKidsMode ?? false;

  void _onAuthChanged() {
    if (_disposed) return;
    final nowSignedIn = authSession?.isSignedIn ?? false;
    if (nowSignedIn != _wasSignedIn) {
      _wasSignedIn = nowSignedIn;
      _refreshSearchHistory();
    }
  }

  void _onSyncChanged() {
    if (_disposed) return;
    final repo = userSyncRepository;
    if (repo == null || repo.syncVersion == _lastSyncVersion) return;
    _lastSyncVersion = repo.syncVersion;
    _refreshSearchHistory();
  }

  Future<void> _refreshSearchHistory() async {
    try {
      final history = await _catalogRepository.getSearchHistory();
      if (_disposed) return;
      searchHistory = history;
      notifyListeners();
    } catch (_) {}
  }

  void _onProfileChanged() {
    if (_disposed) return;
    final nextProfileId = profileRepository?.activeProfileId;
    final nextIsKids = profileRepository?.isKidsMode ?? false;
    if (nextProfileId != _lastProfileId || nextIsKids != _lastIsKids) {
      _lastProfileId = nextProfileId;
      _lastIsKids = nextIsKids;
      if (nextIsKids && selectedGenre == null && selectedCategory == null) {
        selectedCategory = 'animation';
      } else if (!nextIsKids && selectedCategory == 'animation') {
        selectedCategory = null;
      }
      loadInitialFilters();
      search();
    }
  }

  static const List<({String key, String label})> categoryOptions = [
    (key: 'latest', label: 'Mới cập nhật'),
    (key: 'theaters', label: 'Chiếu rạp'),
    (key: 'vietnam', label: 'Phim Việt'),
    (key: 'international', label: 'Phim quốc tế'),
    (key: 'upcoming', label: 'Sắp chiếu'),
    (key: 'top-rated', label: 'Top đánh giá cao'),
    (key: 'movies', label: 'Phim lẻ'),
    (key: 'series', label: 'Phim bộ'),
    (key: 'animation', label: 'Hoạt hình'),
    (key: 'tv-shows', label: 'TV Shows'),
  ];

  static const List<({String key, String label})> sortOptions = [
    (key: 'latest', label: 'Mới nhất'),
    (key: 'rating', label: 'Đánh giá cao'),
    (key: 'year', label: 'Năm phát hành'),
  ];

  String query = '';
  String? selectedSource;
  String? selectedCategory;
  String? selectedType;
  String? selectedGenre;
  String? selectedCountry;
  int? selectedYear;
  String selectedSort = 'latest';
  bool isLoading = false;
  bool isLoadingMore = false;
  String? errorMessage;
  List<CatalogSourceOption> sources = const [];
  List<Genre> genres = const [];
  List<CountryOption> countries = const [];
  List<String> searchHistory = const [];
  List<TitleSummary> results = const [];
  int total = 0;
  int currentPage = 1;
  static const int pageSize = 20;
  Timer? _debounce;
  bool _disposed = false;

  bool get hasMore => results.length < total;

  int get activeFilterCount {
    var count = 0;
    if (selectedSource != null) count++;
    if (selectedCategory != null) count++;
    if (selectedType != null) count++;
    if (selectedGenre != null) count++;
    if (selectedCountry != null) count++;
    if (selectedYear != null) count++;
    if (selectedSort != 'latest') count++;
    return count;
  }

  bool get _shouldUseTopRatedEndpoint =>
      selectedCategory == 'top-rated' &&
      query.trim().isEmpty &&
      selectedSource == null &&
      selectedType == null &&
      selectedGenre == null &&
      selectedCountry == null &&
      selectedYear == null;

  bool get _shouldUseLatestEndpoint =>
      selectedCategory != null &&
      selectedCategory != 'top-rated' &&
      query.trim().isEmpty &&
      selectedType == null &&
      selectedGenre == null &&
      selectedCountry == null &&
      selectedYear == null &&
      selectedSort == 'latest';

  String? _normalizeParam(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed;
  }

  void initialize({
    String? initialQuery,
    String? initialSort,
    String? initialGenre,
    String? initialType,
    String? initialCountry,
    String? initialSource,
    String? initialCategory,
    int? initialYear,
  }) {
    query = initialQuery?.trim() ?? '';
    final normalizedSort = _normalizeParam(initialSort);
    if (normalizedSort != null &&
        sortOptions.any((s) => s.key == normalizedSort)) {
      selectedSort = normalizedSort;
    } else {
      selectedSort = 'latest';
    }
    selectedGenre = _normalizeParam(initialGenre);
    selectedType = _normalizeParam(initialType);
    selectedCountry = _normalizeParam(initialCountry);
    selectedSource = _normalizeParam(initialSource);
    selectedYear = (initialYear != null &&
            initialYear >= 1888 &&
            initialYear <= 2100)
        ? initialYear
        : null;
    selectedCategory = _normalizeParam(initialCategory) ??
        (isKidsMode && selectedGenre == null ? 'animation' : null);
    loadInitialFilters();
    search();
  }

  Future<void> loadInitialFilters() async {
    try {
      final homeFuture = _catalogRepository.fetchHome();
      final historyFuture = _catalogRepository.getSearchHistory();
      final home = await homeFuture;
      final history = await historyFuture;
      if (_disposed) return;
      genres = isKidsMode
          ? home.genres.where(isKidsSafeGenre).toList(growable: false)
          : home.genres;
      countries = home.countries;
      sources = home.sources;
      searchHistory = history;

      if (sources.isEmpty) {
        try {
          final fetchedSources = await _catalogRepository.fetchCatalogSources();
          if (!_disposed && fetchedSources.isNotEmpty) {
            sources = fetchedSources;
          }
        } catch (_) {}
      }

      notifyListeners();
    } catch (_) {
      try {
        final fallback = await Future.wait([
          _catalogRepository.getSearchHistory(),
          _catalogRepository.fetchCatalogSources().catchError(
                (_) => const <CatalogSourceOption>[],
              ),
        ]);
        if (_disposed) return;
        searchHistory = fallback[0] as List<String>;
        final fetchedSources = fallback[1] as List<CatalogSourceOption>;
        if (fetchedSources.isNotEmpty) {
          sources = fetchedSources;
        }
        notifyListeners();
      } catch (_) {}
    }
  }

  void onQueryChanged(String value) {
    query = value;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), search);
  }

  void setSort(String sortKey) {
    if (selectedSort == sortKey) return;
    selectedSort = sortKey;
    search();
  }

  void setSourceFilter(String? sourceKey) {
    final normalized = _normalizeParam(sourceKey);
    if (selectedSource == normalized) return;
    selectedSource = normalized;
    search();
  }

  void setCategoryFilter(String? categoryKey) {
    final normalized = _normalizeParam(categoryKey);
    if (selectedCategory == normalized) return;
    selectedCategory = normalized;
    search();
  }

  void setTypeFilter(String? type) {
    final normalized = _normalizeParam(type);
    if (selectedType == normalized) return;
    selectedType = normalized;
    search();
  }

  void setGenreFilter(String? genreSlug) {
    final normalized = _normalizeParam(genreSlug);
    selectedGenre = selectedGenre == normalized ? null : normalized;
    search();
  }

  void clearGenre() {
    if (selectedGenre == null) return;
    selectedGenre = null;
    search();
  }

  void setCountryFilter(String? countrySlug) {
    final normalized = _normalizeParam(countrySlug);
    if (selectedCountry == normalized) return;
    selectedCountry = normalized;
    search();
  }

  void setYearFilter(int? year) {
    if (selectedYear == year) return;
    selectedYear = year;
    search();
  }

  void clearAllFilters() {
    selectedSource = null;
    selectedCategory = null;
    selectedType = null;
    selectedGenre = null;
    selectedCountry = null;
    selectedYear = null;
    selectedSort = 'latest';
    search();
  }

  Future<void> selectHistoryQuery(String value) async {
    query = value;
    _debounce?.cancel();
    await search();
  }

  Future<void> removeHistoryQuery(String value) async {
    await _catalogRepository.removeSearchQuery(value);
    searchHistory = searchHistory
        .where((item) => item != value)
        .toList(growable: false);
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> clearHistory() async {
    await _catalogRepository.clearSearchHistory();
    searchHistory = const [];
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<PagedTitlesResponse> _fetchPage(int page) {
    if (_shouldUseTopRatedEndpoint) {
      return _catalogRepository.fetchTopRatedTitles(
        page: page,
        limit: pageSize,
      );
    }

    if (_shouldUseLatestEndpoint) {
      return _catalogRepository.fetchLatestTitles(
        source: selectedSource,
        category: selectedCategory,
        page: page,
        limit: pageSize,
      );
    }

    return _catalogRepository.searchTitles(
      query: query.trim(),
      source: selectedSource,
      category: selectedCategory,
      type: selectedType,
      genre: selectedGenre,
      country: selectedCountry,
      year: selectedYear,
      sort: selectedSort,
      page: page,
      limit: pageSize,
    );
  }

  Future<void> search() async {
    currentPage = 1;
    isLoading = true;
    errorMessage = null;
    notifyListeners();

    final trimmedQuery = query.trim();
    if (trimmedQuery.isNotEmpty) {
      try {
        await _catalogRepository.recordSearchQuery(trimmedQuery);
        final history = await _catalogRepository.getSearchHistory();
        if (!_disposed) {
          searchHistory = history;
        }
      } catch (_) {}
    }

    try {
      final response = await _fetchPage(1);
      if (_disposed) return;
      results = isKidsMode
          ? response.items.where(isKidsSafeTitle).toList(growable: false)
          : response.items;
      total = response.total;
      currentPage = response.page;
    } catch (e) {
      if (_disposed) return;
      errorMessage = e.toString();
    } finally {
      if (!_disposed) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadMore() async {
    if (isLoading || isLoadingMore || !hasMore) return;
    isLoadingMore = true;
    notifyListeners();

    final nextPage = currentPage + 1;
    try {
      final response = await _fetchPage(nextPage);
      if (_disposed) return;
      final incoming = isKidsMode
          ? response.items.where(isKidsSafeTitle).toList(growable: false)
          : response.items;
      results = [...results, ...incoming];
      total = response.total;
      currentPage = response.page;
    } catch (e) {
      if (_disposed) return;
      errorMessage = e.toString();
    } finally {
      if (!_disposed) {
        isLoadingMore = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    profileRepository?.removeListener(_onProfileChanged);
    authSession?.removeListener(_onAuthChanged);
    userSyncRepository?.removeListener(_onSyncChanged);
    _debounce?.cancel();
    super.dispose();
  }
}
