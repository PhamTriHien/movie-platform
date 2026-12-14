import 'package:flutter/foundation.dart';

import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/coin_repository.dart';
import '../../../data/repositories/commercial_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../../domain/ports/auth_session_port.dart';

class HomeViewModel extends ChangeNotifier {
  HomeViewModel({
    required this._catalogRepository,
    required this._authSession,
    this.profileRepository,
    this.commercialRepository,
    this.coinRepository,
    this.userSyncRepository,
  }) {
    _lastProfileId = profileRepository?.activeProfileId;
    _lastIsKids = profileRepository?.isKidsMode ?? false;
    _wasSignedIn = _authSession.isSignedIn;
    _lastSyncVersion = userSyncRepository?.syncVersion ?? 0;
    if (_lastIsKids) {
      selectedLatestCategory = 'animation';
    }
    _authSession.addListener(_onAuthChanged);
    profileRepository?.addListener(_onProfileChanged);
    coinRepository?.addListener(_onCoinChanged);
    userSyncRepository?.addListener(_onSyncChanged);
  }

  final CatalogRepository _catalogRepository;
  final AuthSessionPort _authSession;
  final ProfileRepository? profileRepository;
  final CommercialRepository? commercialRepository;
  final CoinRepository? coinRepository;
  final UserSyncRepository? userSyncRepository;
  String? _lastProfileId;
  bool _lastIsKids = false;
  bool _wasSignedIn = false;
  int _lastSyncVersion = 0;

  bool get isSignedIn => _authSession.isSignedIn;

  void _onAuthChanged() {
    if (_disposed) return;
    final nowSignedIn = _authSession.isSignedIn;
    if (nowSignedIn != _wasSignedIn) {
      _wasSignedIn = nowSignedIn;
      _loadUserActivity().then((_) {
        if (!_disposed) notifyListeners();
      });
      refreshCoinBalance();
    }
  }

  void _onSyncChanged() {
    if (_disposed) return;
    final repo = userSyncRepository;
    if (repo == null || repo.syncVersion == _lastSyncVersion) return;
    _lastSyncVersion = repo.syncVersion;
    _loadUserActivity().then((_) {
      if (!_disposed) notifyListeners();
    });
    refreshCoinBalance();
  }

  void _onCoinChanged() {
    if (_disposed) return;
    coinBalance = coinRepository?.balance;
    notifyListeners();
  }

  void _onProfileChanged() {
    if (_disposed) return;
    final nextProfileId = profileRepository?.activeProfileId;
    final nextIsKids = profileRepository?.isKidsMode ?? false;
    if (nextProfileId != _lastProfileId || nextIsKids != _lastIsKids) {
      _lastProfileId = nextProfileId;
      _lastIsKids = nextIsKids;
      if (nextIsKids) {
        selectedLatestCategory = 'animation';
        selectedLatestSource = null;
      } else if (selectedLatestCategory == 'animation') {
        selectedLatestCategory = 'latest';
      }
      load();
    } else {
      notifyListeners();
    }
  }

  bool get isKidsMode => profileRepository?.isKidsMode ?? false;
  ViewerProfile? get activeViewerProfile => profileRepository?.activeProfile;

  static const List<({String key, String label})> latestCategories = [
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

  bool isLoading = false;
  bool isLoadingLatest = false;
  String? errorMessage;
  String? latestErrorMessage;
  HomeCatalogResponse? catalog;
  List<ContinueWatchingItem> continueWatching = const [];
  List<TitleSummary> watchlist = const [];
  Set<String> watchlistIds = const {};
  List<TitleSummary> recommendedTitles = const [];
  List<String> recommendationReasonGenres = const [];
  String selectedLatestCategory = 'latest';
  String? selectedLatestSource;
  List<TitleSummary> latestTitles = const [];
  int unreadNotificationsCount = 0;
  int? coinBalance;
  bool _disposed = false;

  List<TitleSummary> get heroItems {
    final home = catalog;
    if (home == null) return const [];
    final items = <TitleSummary>[];
    final seen = <String>{};

    void addCandidate(TitleSummary item) {
      if (items.length >= 5) return;
      if (isKidsMode && !isKidsSafeTitle(item)) return;
      if (seen.add(item.slug)) {
        items.add(item);
      }
    }

    if (home.featured != null) {
      addCandidate(home.featured!);
    }
    for (final rail in home.rails) {
      for (final item in rail.items) {
        addCandidate(item);
        if (items.length >= 5) break;
      }
      if (items.length >= 5) break;
    }
    return items;
  }

  bool isInWatchlist(String titleId) => watchlistIds.contains(titleId);

  Future<void> load() async {
    isLoading = true;
    errorMessage = null;
    notifyListeners();

    try {
      final homeData = await _catalogRepository.fetchHome();
      if (_disposed) return;
      catalog = homeData;
      try {
        await commercialRepository?.syncReminderAlerts();
      } catch (_) {}
      await Future.wait([
        _loadUserActivity(),
        _loadLatestTitles(),
        refreshUnreadNotifications(),
        refreshCoinBalance(),
      ]);
      if (!_disposed) {
        await _loadRecommendations();
      }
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

  Future<void> toggleWatchlist(TitleSummary title) async {
    if (isInWatchlist(title.id)) {
      await _catalogRepository.removeFromWatchlist(
        title.id,
        syncRemote: _authSession.isSignedIn,
      );
      watchlist =
          watchlist.where((item) => item.id != title.id).toList(growable: false);
      watchlistIds = watchlist.map((item) => item.id).toSet();
    } else {
      await _catalogRepository.saveToWatchlist(
        title,
        syncRemote: _authSession.isSignedIn,
      );
      watchlist = [title, ...watchlist.where((item) => item.id != title.id)];
      watchlistIds = watchlist.map((item) => item.id).toSet();
    }
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> selectLatestCategory(String category) async {
    if (selectedLatestSource == null && selectedLatestCategory == category) {
      return;
    }
    selectedLatestCategory = category;
    selectedLatestSource = null;
    await _loadLatestTitles(notifyLoading: true);
  }

  Future<void> selectLatestSource(String? sourceKey) async {
    final normalized = sourceKey?.trim();
    final nextSource =
        (normalized == null || normalized.isEmpty) ? null : normalized;
    if (selectedLatestSource == nextSource) return;
    selectedLatestSource = nextSource;
    await _loadLatestTitles(notifyLoading: true);
  }

  Future<void> reloadLatestTitles() async {
    await _loadLatestTitles(notifyLoading: true);
  }

  Future<void> refreshContinueWatching() async {
    await _loadUserActivity();
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> refreshUnreadNotifications() async {
    final repo = commercialRepository;
    if (repo == null) return;
    try {
      final res = await repo.fetchNotifications(limit: 10);
      if (_disposed) return;
      unreadNotificationsCount = res.unreadCount;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> refreshCoinBalance() async {
    final repo = coinRepository;
    if (repo == null) return;
    try {
      final wallet = await repo.fetchWallet();
      if (_disposed) return;
      coinBalance = wallet.balance;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> dismissContinueWatching(String episodeId) async {
    await _catalogRepository.removeLocalContinueWatching(episodeId);
    continueWatching = continueWatching
        .where((item) => item.episodeId != episodeId)
        .toList(growable: false);
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> _loadLatestTitles({bool notifyLoading = false}) async {
    isLoadingLatest = true;
    latestErrorMessage = null;
    if (notifyLoading && !_disposed) {
      notifyListeners();
    }

    try {
      final PagedTitlesResponse response;
      if (selectedLatestSource == null && selectedLatestCategory == 'top-rated') {
        response = await _catalogRepository.fetchTopRatedTitles(
          page: 1,
          limit: 16,
        );
      } else {
        response = await _catalogRepository.fetchLatestTitles(
          category:
              selectedLatestSource == null ? selectedLatestCategory : null,
          source: selectedLatestSource,
          page: 1,
          limit: 16,
        );
      }
      if (_disposed) return;
      latestTitles = isKidsMode
          ? response.items.where(isKidsSafeTitle).toList(growable: false)
          : response.items;
    } catch (e) {
      if (_disposed) return;
      latestErrorMessage = e.toString();
    } finally {
      if (!_disposed) {
        isLoadingLatest = false;
        notifyListeners();
      }
    }
  }

  Future<void> _loadUserActivity() async {
    final includeRemote = _authSession.isSignedIn;
    try {
      final results = await Future.wait<dynamic>([
        _catalogRepository.fetchContinueWatching(includeRemote: includeRemote),
        _catalogRepository.fetchWatchlist(includeRemote: includeRemote),
      ]);
      if (_disposed) return;
      continueWatching = results[0] as List<ContinueWatchingItem>;
      watchlist = results[1] as List<TitleSummary>;
      watchlistIds = watchlist.map((t) => t.id).toSet();
    } catch (_) {
      continueWatching = const [];
      watchlist = const [];
      watchlistIds = const {};
    }
  }

  Future<void> _loadRecommendations() async {
    final genreCounts = <String, int>{};
    final countryCounts = <String, int>{};
    final excludeSlugs = <String>{};

    final catalogBySlug = <String, TitleSummary>{};
    final home = catalog;
    if (home != null) {
      if (home.featured != null) {
        catalogBySlug[home.featured!.slug] = home.featured!;
      }
      for (final rail in home.rails) {
        for (final item in rail.items) {
          catalogBySlug[item.slug] = item;
        }
      }
    }

    void collectSignals(TitleSummary title) {
      excludeSlugs.add(title.slug);
      for (final g in title.genres) {
        if (g.slug.isNotEmpty) {
          genreCounts[g.slug] = (genreCounts[g.slug] ?? 0) + 1;
        }
      }
      final country = title.countryCode?.trim();
      if (country != null && country.isNotEmpty) {
        countryCounts[country] = (countryCounts[country] ?? 0) + 1;
      }
    }

    for (final item in watchlist) {
      collectSignals(item);
    }
    for (final cw in continueWatching) {
      excludeSlugs.add(cw.titleSlug);
      final matched = catalogBySlug[cw.titleSlug];
      if (matched != null) {
        collectSignals(matched);
      }
    }

    if (genreCounts.isEmpty && countryCounts.isEmpty) {
      recommendedTitles = const [];
      recommendationReasonGenres = const [];
      return;
    }

    final topGenres = genreCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topCountries = countryCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    try {
      final response = await _catalogRepository.fetchRecommendations(
        preferredGenres: topGenres.take(4).map((e) => e.key).toList(),
        preferredCountries: topCountries.take(3).map((e) => e.key).toList(),
        excludeSlugs: excludeSlugs.take(40).toList(),
        limit: 16,
      );
      if (_disposed) return;
      recommendedTitles = isKidsMode
          ? response.items.where(isKidsSafeTitle).toList(growable: false)
          : response.items;
      recommendationReasonGenres = response.reasonGenres;
    } catch (_) {
      if (!_disposed) {
        recommendedTitles = const [];
        recommendationReasonGenres = const [];
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _authSession.removeListener(_onAuthChanged);
    profileRepository?.removeListener(_onProfileChanged);
    coinRepository?.removeListener(_onCoinChanged);
    userSyncRepository?.removeListener(_onSyncChanged);
    super.dispose();
  }
}
