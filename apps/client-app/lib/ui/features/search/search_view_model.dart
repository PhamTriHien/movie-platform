import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../core/user_error_formatter.dart';

class SearchViewModel extends ChangeNotifier {
  SearchViewModel({
    required this._catalogRepository,
    this.profileRepository,
    this.authSession,
    this.userSyncRepository,
    this.activityBus,
  }) {
    _lastProfileId = profileRepository?.activeProfileId;
    _lastIsKids = profileRepository?.isKidsMode ?? false;
    _wasSignedIn = authSession?.isSignedIn ?? false;
    _lastSyncVersion = userSyncRepository?.syncVersion ?? 0;
    _lastSearchHistoryVersion = activityBus?.searchHistoryVersion ?? 0;
    profileRepository?.addListener(_onProfileChanged);
    authSession?.addListener(_onAuthChanged);
    userSyncRepository?.addListener(_onSyncChanged);
    activityBus?.addListener(_onActivityBusChanged);
  }

  final CatalogRepository _catalogRepository;
  final ProfileRepository? profileRepository;
  final AuthSessionPort? authSession;
  final UserSyncRepository? userSyncRepository;
  final UserActivityBus? activityBus;
  String? _lastProfileId;
  bool _lastIsKids = false;
  bool _wasSignedIn = false;
  int _lastSyncVersion = 0;
  int _lastSearchHistoryVersion = 0;

  void _onActivityBusChanged() {
    if (_disposed) return;
    final bus = activityBus;
    if (bus == null || bus.searchHistoryVersion == _lastSearchHistoryVersion) {
      return;
    }
    _lastSearchHistoryVersion = bus.searchHistoryVersion;
    _refreshSearchHistory();
  }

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
      searchHistoryNotifier.value = history;
    } catch (_) {}
  }

  void _onProfileChanged() {
    if (_disposed) return;
    final nextProfileId = profileRepository?.activeProfileId;
    final nextIsKids = profileRepository?.isKidsMode ?? false;
    if (nextProfileId != _lastProfileId || nextIsKids != _lastIsKids) {
      _debounce?.cancel();
      _suggestionDebounce?.cancel();
      final kidsChanged = nextIsKids != _lastIsKids;
      _lastProfileId = nextProfileId;
      _lastIsKids = nextIsKids;
      if (kidsChanged) {
        _trendingLoaded = false;
      }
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
    (key: 'ultra-hd', label: 'Phim 4K'),
    (key: 'china', label: 'Phim Trung Quốc'),
    (key: 'asia', label: 'Điện ảnh Châu Á'),
    (key: 'ai', label: 'Phim AI'),
    (key: 'indie', label: 'Độc lập & Phim ngắn'),
    (key: 'upcoming', label: 'Sắp chiếu'),
    (key: 'top-rated', label: 'Top đánh giá cao'),
    (key: 'movies', label: 'Phim lẻ'),
    (key: 'series', label: 'Phim bộ'),
    (key: 'animation', label: 'Hoạt hình'),
    (key: 'tv-shows', label: 'TV Shows'),
    (key: 'archive', label: 'Kinh điển quốc tế'),
  ];

  static const List<({String key, String label})> sortOptions = [
    (key: 'latest', label: 'Mới nhất'),
    (key: 'rating', label: 'Đánh giá cao'),
    (key: 'year', label: 'Năm phát hành'),
  ];

  String query = '';
  String? selectedCategory;
  String? selectedType;
  String? selectedGenre;
  String? selectedCountry;
  int? selectedYear;
  String selectedSort = 'latest';
  bool isLoading = false;
  bool isLoadingMore = false;
  String? errorMessage;
  List<Genre> genres = const [];
  List<CountryOption> countries = const [];
  final ValueNotifier<List<String>> searchHistoryNotifier =
      ValueNotifier<List<String>>(const []);
  final ValueNotifier<List<String>> suggestionsNotifier =
      ValueNotifier<List<String>>(const []);
  final ValueNotifier<String?> didYouMeanNotifier =
      ValueNotifier<String?>(null);

  List<String> get searchHistory => searchHistoryNotifier.value;
  List<String> get suggestions => suggestionsNotifier.value;
  String? get didYouMean => didYouMeanNotifier.value;

  List<String> trending = const [];
  List<TitleSummary> results = const [];
  int total = 0;
  int currentPage = 1;
  static const int pageSize = 20;
  static const Duration _suggestionDebounceDelay = Duration(milliseconds: 180);
  static const Duration _loadMoreErrorCooldown = Duration(seconds: 3);
  Timer? _debounce;
  Timer? _suggestionDebounce;
  bool _disposed = false;
  bool _trendingLoaded = false;
  String? _lastSuggestedQuery;
  int _searchEpoch = 0;
  int _filtersEpoch = 0;
  int _suggestionEpoch = 0;
  int _serverLoadedCount = 0;
  bool _hasMoreServerPages = false;
  DateTime? _loadMoreErrorCooldownUntil;

  void _setSuggestions(List<String> next) {
    if (_disposed) return;
    if (listEquals(suggestionsNotifier.value, next)) return;
    suggestionsNotifier.value =
        next.isEmpty ? const [] : List<String>.unmodifiable(next);
  }

  void _setDidYouMean(String? next) {
    if (_disposed) return;
    if (didYouMeanNotifier.value == next) return;
    didYouMeanNotifier.value = next;
  }

  bool get hasMore => _hasMoreServerPages;

  int get activeFilterCount {
    var count = 0;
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
    String? initialCategory,
    int? initialYear,
  }) {
    _debounce?.cancel();
    _suggestionDebounce?.cancel();
    _setSuggestions(const []);
    _setDidYouMean(null);
    _lastSuggestedQuery = null;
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
    final epoch = ++_filtersEpoch;
    final shouldFetchTrending = !_trendingLoaded;
    final trendingFuture = shouldFetchTrending
        ? _catalogRepository.fetchSearchSuggestions(
            '',
            limit: 8,
            isKids: isKidsMode,
          )
        : Future<SearchSuggestionsResponse?>.value(null);
    try {
      final homeFuture = _catalogRepository.getCachedOrFetchHome(
        isKids: isKidsMode,
      );
      final historyFuture = _catalogRepository.getSearchHistory();
      final home = await homeFuture;
      final history = await historyFuture;
      final suggestionsRes = await trendingFuture;
      if (_disposed || epoch != _filtersEpoch) return;
      genres = isKidsMode
          ? home.genres.where(isKidsSafeGenre).toList(growable: false)
          : home.genres;
      countries = home.countries;
      searchHistoryNotifier.value = history;
      if (shouldFetchTrending && suggestionsRes != null) {
        trending = suggestionsRes.trending;
        _trendingLoaded = true;
      }
      notifyListeners();
    } catch (_) {
      try {
        final history = await _catalogRepository.getSearchHistory();
        final suggestionsRes = await trendingFuture;
        if (_disposed || epoch != _filtersEpoch) return;
        searchHistoryNotifier.value = history;
        if (shouldFetchTrending && suggestionsRes != null) {
          trending = suggestionsRes.trending;
          _trendingLoaded = true;
          notifyListeners();
        }
      } catch (_) {}
    }
  }

  void onQueryChanged(String value) {
    query = value;
    _debounce?.cancel();
    _suggestionDebounce?.cancel();
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      _suggestionEpoch += 1;
      _lastSuggestedQuery = null;
      _setSuggestions(const []);
      _setDidYouMean(null);
    } else {
      _suggestionDebounce = Timer(
        _suggestionDebounceDelay,
        () => unawaited(_fetchSuggestionsForQuery(trimmed)),
      );
    }
    _debounce = Timer(const Duration(milliseconds: 350), search);
  }

  Future<void> _fetchSuggestionsForQuery(
    String trimmedQuery, {
    bool updateDropdown = true,
  }) async {
    if (_disposed || trimmedQuery.isEmpty || query.trim() != trimmedQuery) {
      return;
    }
    final epoch = ++_suggestionEpoch;
    final response = await _catalogRepository.fetchSearchSuggestions(
      trimmedQuery,
      limit: 8,
      isKids: isKidsMode,
    );
    if (_disposed || epoch != _suggestionEpoch || query.trim() != trimmedQuery) {
      return;
    }
    _lastSuggestedQuery = trimmedQuery;
    if (updateDropdown) {
      _setSuggestions(response.suggestions);
    }
    _setDidYouMean(response.didYouMean);
    if (trending.isEmpty && response.trending.isNotEmpty) {
      trending = response.trending;
      _trendingLoaded = true;
      notifyListeners();
    }
  }

  void clearSuggestions() {
    _suggestionDebounce?.cancel();
    _suggestionEpoch += 1;
    _setSuggestions(const []);
  }

  void setSort(String sortKey) {
    if (selectedSort == sortKey) return;
    _debounce?.cancel();
    selectedSort = sortKey;
    search();
  }

  void setCategoryFilter(String? categoryKey) {
    final normalized = _normalizeParam(categoryKey);
    if (selectedCategory == normalized) return;
    _debounce?.cancel();
    selectedCategory = normalized;
    search();
  }

  void setTypeFilter(String? type) {
    final normalized = _normalizeParam(type);
    if (selectedType == normalized) return;
    _debounce?.cancel();
    selectedType = normalized;
    search();
  }

  void setGenreFilter(String? genreSlug) {
    final normalized = _normalizeParam(genreSlug);
    _debounce?.cancel();
    selectedGenre = selectedGenre == normalized ? null : normalized;
    search();
  }

  void clearGenre() {
    if (selectedGenre == null) return;
    _debounce?.cancel();
    selectedGenre = null;
    search();
  }

  void setCountryFilter(String? countrySlug) {
    final normalized = _normalizeParam(countrySlug);
    if (selectedCountry == normalized) return;
    _debounce?.cancel();
    selectedCountry = normalized;
    search();
  }

  void setYearFilter(int? year) {
    if (selectedYear == year) return;
    _debounce?.cancel();
    selectedYear = year;
    search();
  }

  void clearAllFilters() {
    _debounce?.cancel();
    selectedCategory = null;
    selectedType = null;
    selectedGenre = null;
    selectedCountry = null;
    selectedYear = null;
    selectedSort = 'latest';
    search();
  }

  Future<void> submitSearch() {
    clearSuggestions();
    return search(recordHistory: true);
  }

  Future<void> selectSuggestion(String value) async {
    final trimmed = value.trim();
    query = trimmed;
    _debounce?.cancel();
    _suggestionDebounce?.cancel();
    _suggestionEpoch += 1;
    _setSuggestions(const []);
    _setDidYouMean(null);
    _lastSuggestedQuery = trimmed;
    await search(recordHistory: true);
  }

  void recordHistoryForCurrentQuery() {
    clearSuggestions();
    final trimmed = query.trim();
    if (trimmed.isNotEmpty) {
      unawaited(_recordSearchHistoryNonBlocking(trimmed));
    }
  }

  Future<void> selectHistoryQuery(String value) async {
    await selectSuggestion(value);
  }

  Future<void> removeHistoryQuery(String value) async {
    await _catalogRepository.removeSearchQuery(value);
    if (_disposed) return;
    searchHistoryNotifier.value = searchHistoryNotifier.value
        .where((item) => item != value)
        .toList(growable: false);
  }

  Future<void> clearHistory() async {
    await _catalogRepository.clearSearchHistory();
    if (_disposed) return;
    searchHistoryNotifier.value = const [];
  }

  Future<PagedTitlesResponse> _fetchPage(int page) {
    if (_shouldUseTopRatedEndpoint) {
      return _catalogRepository.fetchTopRatedTitles(
        isKids: isKidsMode,
        page: page,
        limit: pageSize,
      );
    }

    if (_shouldUseLatestEndpoint) {
      return _catalogRepository.fetchLatestTitles(
        category: selectedCategory,
        isKids: isKidsMode,
        page: page,
        limit: pageSize,
      );
    }

    return _catalogRepository.searchTitles(
      query: query.trim(),
      category: selectedCategory,
      type: selectedType,
      genre: selectedGenre,
      country: selectedCountry,
      year: selectedYear,
      sort: selectedSort,
      isKids: isKidsMode,
      page: page,
      limit: pageSize,
    );
  }

  Future<void> _recordSearchHistoryNonBlocking(String trimmedQuery) async {
    try {
      await _catalogRepository.recordSearchQuery(trimmedQuery);
      final history = await _catalogRepository.getSearchHistory();
      if (!_disposed) {
        searchHistoryNotifier.value = history;
      }
    } catch (_) {}
  }

  Future<void> search({bool recordHistory = false}) async {
    _debounce?.cancel();
    _loadMoreErrorCooldownUntil = null;
    final epoch = ++_searchEpoch;
    currentPage = 1;
    isLoading = true;
    isLoadingMore = false;
    errorMessage = null;
    notifyListeners();

    final trimmedQuery = query.trim();
    if (trimmedQuery.isEmpty) {
      _suggestionDebounce?.cancel();
      _setSuggestions(const []);
      _setDidYouMean(null);
      _lastSuggestedQuery = null;
    } else if (recordHistory) {
      _suggestionDebounce?.cancel();
      _setSuggestions(const []);
    }
    if (recordHistory && trimmedQuery.isNotEmpty) {
      unawaited(_recordSearchHistoryNonBlocking(trimmedQuery));
    }

    try {
      final response = await _fetchPage(1);
      if (_disposed || epoch != _searchEpoch) return;
      results = isKidsMode
          ? response.items.where(isKidsSafeTitle).toList(growable: false)
          : response.items;
      total = response.total;
      currentPage = response.page;
      _serverLoadedCount = response.items.length;
      _hasMoreServerPages =
          response.items.isNotEmpty && _serverLoadedCount < response.total;
      if (trimmedQuery.isNotEmpty &&
          results.length < 3 &&
          didYouMean == null &&
          _lastSuggestedQuery != trimmedQuery) {
        unawaited(
          _fetchSuggestionsForQuery(
            trimmedQuery,
            updateDropdown: !recordHistory,
          ),
        );
      }
    } catch (e) {
      if (_disposed || epoch != _searchEpoch) return;
      errorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _searchEpoch) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadMore() async {
    if (isLoading || isLoadingMore || !hasMore) return;
    final cooldown = _loadMoreErrorCooldownUntil;
    if (cooldown != null && DateTime.now().isBefore(cooldown)) return;
    final epoch = _searchEpoch;
    isLoadingMore = true;
    notifyListeners();

    final nextPage = currentPage + 1;
    try {
      final response = await _fetchPage(nextPage);
      if (_disposed || epoch != _searchEpoch) return;
      _loadMoreErrorCooldownUntil = null;
      final incoming = isKidsMode
          ? response.items.where(isKidsSafeTitle).toList(growable: false)
          : response.items;
      results = [...results, ...incoming];
      total = response.total;
      currentPage = response.page;
      _serverLoadedCount += response.items.length;
      _hasMoreServerPages =
          response.items.isNotEmpty && _serverLoadedCount < response.total;
    } catch (e) {
      if (_disposed || epoch != _searchEpoch) return;
      _loadMoreErrorCooldownUntil =
          DateTime.now().add(_loadMoreErrorCooldown);
      errorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _searchEpoch) {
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
    activityBus?.removeListener(_onActivityBusChanged);
    _debounce?.cancel();
    _suggestionDebounce?.cancel();
    searchHistoryNotifier.dispose();
    suggestionsNotifier.dispose();
    didYouMeanNotifier.dispose();
    super.dispose();
  }
}
