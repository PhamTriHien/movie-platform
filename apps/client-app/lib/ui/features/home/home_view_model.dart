import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/coin_repository.dart';
import '../../../data/repositories/commercial_repository.dart';
import '../../../data/repositories/playback_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../core/user_error_formatter.dart';

class HomeViewModel extends ChangeNotifier {
  HomeViewModel({
    required this._catalogRepository,
    required this._authSession,
    this.playbackRepository,
    this.profileRepository,
    this._settingsRepository,
    this.commercialRepository,
    this.coinRepository,
    this.userSyncRepository,
    this.activityBus,
    this.periodicSyncInterval = const Duration(minutes: 5),
  }) {
    _lastProfileId = profileRepository?.activeProfileId;
    _lastIsKids = profileRepository?.isKidsMode ?? false;
    _wasSignedIn = _authSession.isSignedIn;
    _lastSyncVersion = userSyncRepository?.syncVersion ?? 0;
    _lastProgressVersion = activityBus?.watchProgressVersion ?? 0;
    _lastWatchlistVersion = activityBus?.watchlistVersion ?? 0;
    _lastEntitlementVersion = activityBus?.entitlementVersion ?? 0;
    _lastNotificationsVersion = activityBus?.notificationsVersion ?? 0;
    _lastTasteGenres = _settingsRepository?.current.tasteGenres ?? const [];
    _lastTastePickerDismissed =
        _settingsRepository?.current.tastePickerDismissed ?? false;
    if (_lastIsKids) {
      selectedLatestCategory = 'animation';
    }
    _authSession.addListener(_onAuthChanged);
    profileRepository?.addListener(_onProfileChanged);
    _settingsRepository?.addListener(_onSettingsChanged);
    coinRepository?.addListener(_onCoinChanged);
    userSyncRepository?.addListener(_onSyncChanged);
    activityBus?.addListener(_onActivityBusChanged);
    _startPeriodicSync();
  }

  final CatalogRepository _catalogRepository;
  final AuthSessionPort _authSession;
  final PlaybackRepository? playbackRepository;
  final ProfileRepository? profileRepository;
  SettingsRepository? _settingsRepository;
  final CommercialRepository? commercialRepository;
  final CoinRepository? coinRepository;
  final UserSyncRepository? userSyncRepository;
  final UserActivityBus? activityBus;
  final Duration periodicSyncInterval;
  Timer? _periodicSyncTimer;
  bool _isPeriodicSyncRunning = false;
  String? _lastProfileId;
  bool _lastIsKids = false;
  bool _wasSignedIn = false;
  int _lastSyncVersion = 0;
  int _lastProgressVersion = 0;
  int _lastWatchlistVersion = 0;
  int _lastEntitlementVersion = 0;
  int _lastNotificationsVersion = 0;
  List<String> _lastTasteGenres = const [];
  bool _lastTastePickerDismissed = false;
  bool _hasLoadedInitialActivity = false;

  void attachSettingsRepository(SettingsRepository? repo) {
    if (_disposed || identical(_settingsRepository, repo)) return;
    _settingsRepository?.removeListener(_onSettingsChanged);
    _settingsRepository = repo;
    _lastTasteGenres = repo?.current.tasteGenres ?? const [];
    _lastTastePickerDismissed = repo?.current.tastePickerDismissed ?? false;
    _settingsRepository?.addListener(_onSettingsChanged);
    if (_lastTasteGenres.isNotEmpty &&
        recommendedTitles.isEmpty &&
        catalog != null) {
      unawaited(_reloadRecommendationsAndNotify());
    } else {
      notifyListeners();
    }
  }

  void _onSettingsChanged() {
    if (_disposed) return;
    final repo = _settingsRepository;
    if (repo == null) return;
    final nextGenres = repo.current.tasteGenres;
    final nextDismissed = repo.current.tastePickerDismissed;
    final genresChanged = !listEquals(nextGenres, _lastTasteGenres);
    final dismissedChanged = nextDismissed != _lastTastePickerDismissed;
    if (!genresChanged && !dismissedChanged) return;
    _lastTasteGenres = nextGenres;
    _lastTastePickerDismissed = nextDismissed;
    if (genresChanged) {
      unawaited(_reloadRecommendationsAndNotify());
    } else {
      notifyListeners();
    }
  }

  Future<void> _reloadRecommendationsAndNotify() async {
    await _loadRecommendations();
    if (!_disposed) {
      notifyListeners();
    }
  }

  final Map<String, Timer> _pendingDismissTimers = {};
  final Map<String, ({ContinueWatchingItem item, int index})>
      _pendingDismissItems = {};
  final Map<String, String?> _heroTrailerUrlCache = {};

  void _onActivityBusChanged() {
    if (_disposed) return;
    final bus = activityBus;
    if (bus == null) return;
    final progressChanged = bus.watchProgressVersion != _lastProgressVersion;
    final watchlistChanged = bus.watchlistVersion != _lastWatchlistVersion;
    final entitlementChanged = bus.entitlementVersion != _lastEntitlementVersion;
    final notificationsChanged =
        bus.notificationsVersion != _lastNotificationsVersion;

    _lastProgressVersion = bus.watchProgressVersion;
    _lastWatchlistVersion = bus.watchlistVersion;
    _lastEntitlementVersion = bus.entitlementVersion;
    _lastNotificationsVersion = bus.notificationsVersion;

    if (progressChanged || watchlistChanged) {
      _refreshActivityAndRecommendations();
    }
    if (entitlementChanged) {
      final wallet = coinRepository?.currentWallet;
      if (wallet != null) {
        if (coinBalance != wallet.balance) {
          coinBalance = wallet.balance;
          _notifyHeaderState();
        }
      } else if (_authSession.isSignedIn) {
        refreshCoinBalance();
      }
    }
    if (notificationsChanged) {
      refreshUnreadNotifications();
    }
  }

  Future<void> _refreshActivityAndRecommendations() async {
    await _loadUserActivity();
    if (_disposed) return;
    _notifyContinueWatching();
    _notifyWatchlist();
    await _loadRecommendations();
    if (!_disposed) {
      notifyListeners();
    }
  }

  bool get isSignedIn => _authSession.isSignedIn;

  final ValueNotifier<int> headerStateVersion = ValueNotifier<int>(0);
  final ValueNotifier<int> latestSectionVersion = ValueNotifier<int>(0);
  final ValueNotifier<int> watchlistVersion = ValueNotifier<int>(0);
  final ValueNotifier<int> continueWatchingVersion = ValueNotifier<int>(0);

  void _notifyHeaderState() {
    if (_disposed) return;
    headerStateVersion.value++;
  }

  void _notifyLatestSection() {
    if (_disposed) return;
    latestSectionVersion.value++;
  }

  void _notifyWatchlist() {
    if (_disposed) return;
    watchlistVersion.value++;
  }

  void _notifyContinueWatching() {
    if (_disposed) return;
    continueWatchingVersion.value++;
  }

  void _onAuthChanged() {
    if (_disposed) return;
    final nowSignedIn = _authSession.isSignedIn;
    if (nowSignedIn != _wasSignedIn) {
      _wasSignedIn = nowSignedIn;
      _notifyHeaderState();
      final prevContinueIds = continueWatching
          .map((item) => item.episodeId)
          .toList(growable: false);
      final prevWatchlistIds = watchlistIds;
      _loadUserActivity().then((_) {
        if (_disposed) return;
        final nextContinueIds = continueWatching
            .map((item) => item.episodeId)
            .toList(growable: false);
        final continueChanged = !listEquals(prevContinueIds, nextContinueIds);
        final watchlistChanged = !setEquals(prevWatchlistIds, watchlistIds);
        if (continueChanged) {
          _notifyContinueWatching();
        }
        if (watchlistChanged) {
          _notifyWatchlist();
        }
        if (continueChanged || watchlistChanged) {
          notifyListeners();
        }
      });
      refreshCoinBalance();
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
      _lastEntitlementVersion = bus.entitlementVersion;
      _lastNotificationsVersion = bus.notificationsVersion;
    }
    _loadUserActivity().then((_) {
      if (_disposed) return;
      _notifyContinueWatching();
      _notifyWatchlist();
      notifyListeners();
    });
    final wallet = coinRepository?.currentWallet;
    if (wallet != null) {
      if (coinBalance != wallet.balance) {
        coinBalance = wallet.balance;
        _notifyHeaderState();
      }
    } else if (_authSession.isSignedIn) {
      refreshCoinBalance();
    }
  }

  void _onCoinChanged() {
    if (_disposed) return;
    final next = coinRepository?.balance;
    if (next == coinBalance) return;
    coinBalance = next;
    _notifyHeaderState();
  }

  void _onProfileChanged() {
    if (_disposed) return;
    final nextProfileId = profileRepository?.activeProfileId;
    final nextIsKids = profileRepository?.isKidsMode ?? false;
    if (nextProfileId != _lastProfileId || nextIsKids != _lastIsKids) {
      _lastProfileId = nextProfileId;
      _lastIsKids = nextIsKids;
      _heroTrailerUrlCache.clear();
      if (nextIsKids) {
        selectedLatestCategory = 'animation';
      } else if (selectedLatestCategory == 'animation') {
        selectedLatestCategory = 'latest';
      }
      _rebuildDerivedCatalog();
      load(forceRefresh: true);
    } else {
      _notifyHeaderState();
    }
  }

  bool get isKidsMode => profileRepository?.isKidsMode ?? false;
  ViewerProfile? get activeViewerProfile => profileRepository?.activeProfile;

  static const List<({String key, String label})> latestCategories = [
    (key: 'latest', label: 'Mới cập nhật'),
    (key: 'theaters', label: 'Chiếu rạp'),
    (key: 'vietnam', label: 'Phim Việt'),
    (key: 'international', label: 'Phim quốc tế'),
    (key: 'ultra-hd', label: 'Phim 4K'),
    (key: 'china', label: 'Phim Trung Quốc'),
    (key: 'asia', label: 'Châu Á'),
    (key: 'ai', label: 'Phim AI'),
    (key: 'indie', label: 'Độc lập & Phim ngắn'),
    (key: 'upcoming', label: 'Sắp chiếu'),
    (key: 'top-rated', label: 'Top đánh giá cao'),
    (key: 'movies', label: 'Phim lẻ'),
    (key: 'series', label: 'Phim bộ'),
    (key: 'animation', label: 'Hoạt hình'),
    (key: 'tv-shows', label: 'TV Shows'),
    (key: 'archive', label: 'Kinh điển'),
  ];

  static const List<({String key, String label})> moodFilterOptions = [
    (key: 'all', label: 'Tất cả'),
    (key: 'light', label: 'Giải trí nhẹ'),
    (key: 'intense', label: 'Kịch tính'),
    (key: 'family', label: 'Gia đình'),
    (key: 'weekend', label: 'Cày cuối tuần'),
    (key: 'animation', label: 'Hoạt hình'),
  ];

  bool isLoading = false;
  bool isRefreshing = false;
  bool isLoadingLatest = false;
  bool isSavingTasteGenres = false;
  bool _isEditingTasteGenres = false;
  String? errorMessage;
  String? latestErrorMessage;
  HomeCatalogResponse? catalog;
  List<TitleSummary> _cachedHeroItems = const [];
  List<HomeRail> _cachedExtraRails = const [];
  List<HomeRail> _cachedVisibleExtraRails = const [];
  List<ContinueWatchingItem> continueWatching = const [];
  List<ContinueWatchingItem> watchHistory = const [];
  List<TitleSummary> watchlist = const [];
  Set<String> watchlistIds = const {};
  List<TitleSummary> recommendedTitles = const [];
  List<String> recommendationReasonGenres = const [];
  String selectedLatestCategory = 'latest';
  String selectedMoodFilter = 'all';
  List<TitleSummary> latestTitles = const [];
  int unreadNotificationsCount = 0;
  int? coinBalance;
  int _latestRequestEpoch = 0;
  int _loadEpoch = 0;
  int _activityEpoch = 0;
  int _recommendationsEpoch = 0;
  bool _disposed = false;

  List<TitleSummary> get heroItems => _cachedHeroItems;
  List<HomeRail> get extraRails => _cachedExtraRails;
  List<HomeRail> get visibleExtraRails => _cachedVisibleExtraRails;

  bool get canEditTasteGenres => _settingsRepository != null;
  List<String> get currentTasteGenres =>
      _settingsRepository?.current.tasteGenres ?? const <String>[];
  bool get isEditingTasteGenres => _isEditingTasteGenres;

  bool get shouldShowTastePicker {
    final repo = _settingsRepository;
    if (repo == null) return false;
    if (_isEditingTasteGenres) return true;
    if (!_hasLoadedInitialActivity) return false;
    final settings = repo.current;
    return watchHistory.isEmpty &&
        continueWatching.isEmpty &&
        settings.tasteGenres.isEmpty &&
        !settings.tastePickerDismissed;
  }

  void openTasteEditor() {
    if (_settingsRepository == null || _disposed || _isEditingTasteGenres) {
      return;
    }
    _isEditingTasteGenres = true;
    notifyListeners();
  }

  void selectMoodFilter(String moodKey) {
    if (selectedMoodFilter == moodKey) return;
    selectedMoodFilter = moodKey;
    _rebuildVisibleRails();
    notifyListeners();
  }

  Future<void> saveTasteGenres(List<String> genres) async {
    final repo = _settingsRepository;
    if (repo == null || _disposed) return;
    final cleaned = genres
        .map((g) => g.trim().toLowerCase())
        .where((g) => g.isNotEmpty)
        .take(3)
        .toList(growable: false);
    if (cleaned.isEmpty) return;

    isSavingTasteGenres = true;
    notifyListeners();
    try {
      _isEditingTasteGenres = false;
      _lastTasteGenres = cleaned;
      _lastTastePickerDismissed = false;
      await repo.update(
        repo.current.copyWith(
          tasteGenres: cleaned,
          tastePickerDismissed: false,
        ),
      );
      if (_disposed) return;
      await _loadRecommendations();
    } finally {
      if (!_disposed) {
        isSavingTasteGenres = false;
        notifyListeners();
      }
    }
  }

  Future<void> dismissTastePicker() async {
    final repo = _settingsRepository;
    if (repo == null || _disposed) return;
    final wasEditing = _isEditingTasteGenres;
    _isEditingTasteGenres = false;
    if (repo.current.tasteGenres.isEmpty && !repo.current.tastePickerDismissed) {
      _lastTastePickerDismissed = true;
      await repo.update(
        repo.current.copyWith(tastePickerDismissed: true),
      );
    } else if (wasEditing && !_disposed) {
      notifyListeners();
      return;
    }
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _rebuildDerivedCatalog() {
    final home = catalog;
    if (home == null) {
      _cachedHeroItems = const [];
      _cachedExtraRails = const [];
      _cachedVisibleExtraRails = const [];
      return;
    }

    final kids = isKidsMode;
    final items = <TitleSummary>[];
    final seen = <String>{};

    void addCandidate(TitleSummary item) {
      if (items.length >= 5) return;
      if (kids && !isKidsSafeTitle(item)) return;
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
    _cachedHeroItems = List<TitleSummary>.unmodifiable(items);

    _cachedExtraRails = List<HomeRail>.unmodifiable(
      home.rails
          .where((rail) => rail.key != 'latest')
          .map(
            (rail) => kids
                ? HomeRail(
                    key: rail.key,
                    title: rail.title,
                    cardAspect: rail.cardAspect,
                    items: rail.items
                        .where(isKidsSafeTitle)
                        .toList(growable: false),
                  )
                : rail,
          )
          .where((rail) => rail.items.isNotEmpty),
    );
    _rebuildVisibleRails();
  }

  void _rebuildVisibleRails() {
    if (selectedMoodFilter == 'all') {
      _cachedVisibleExtraRails = _cachedExtraRails;
      return;
    }
    final filtered = <HomeRail>[];
    for (final rail in _cachedExtraRails) {
      final matchedItems = rail.items
          .where((item) => _matchesMood(item, rail.key, selectedMoodFilter))
          .toList(growable: false);
      if (matchedItems.isNotEmpty) {
        filtered.add(
          HomeRail(
            key: rail.key,
            title: rail.title,
            cardAspect: rail.cardAspect,
            items: matchedItems,
          ),
        );
      }
    }
    _cachedVisibleExtraRails = List<HomeRail>.unmodifiable(filtered);
  }

  static const Set<String> _lightMoodGenres = {
    'hai-huoc',
    'comedy',
    'tinh-cam',
    'lang-man',
    'romance',
    'am-nhac',
    'music',
    'hoc-duong',
    'doi-thuong',
    'gia-dinh',
    'family',
    'tv-shows',
  };

  static const Set<String> _intenseMoodGenres = {
    'hanh-dong',
    'action',
    'hinh-su',
    'crime',
    'giat-gan',
    'thriller',
    'kinh-di',
    'horror',
    'bi-an',
    'mystery',
    'chien-tranh',
    'war',
    'vo-thuat',
    'vien-tuong',
    'sci-fi',
    'khoa-hoc',
    'tam-ly',
    'phieu-luu',
    'adventure',
  };

  static const Set<String> _familyMoodGenres = {
    'gia-dinh',
    'family',
    'hoat-hinh',
    'animation',
    'anime',
    'tre-em',
    'kids',
    'hai-huoc',
    'comedy',
    'phieu-luu',
    'adventure',
    'am-nhac',
    'tai-lieu',
    'co-tich',
  };

  static const Set<String> _animationMoodGenres = {
    'hoat-hinh',
    'animation',
    'anime',
  };

  static bool _matchesMood(TitleSummary item, String railKey, String moodKey) {
    final slugs = item.genres
        .map((g) => g.slug.trim().toLowerCase())
        .where((s) => s.isNotEmpty)
        .toSet();
    final key = railKey.trim().toLowerCase();

    switch (moodKey) {
      case 'light':
        return slugs.any(_lightMoodGenres.contains) ||
            key == 'tv-shows' ||
            key == 'indie';
      case 'intense':
        return slugs.any(_intenseMoodGenres.contains) ||
            key == 'theaters' ||
            key == 'ultra-hd';
      case 'family':
        final age = item.ageRating?.trim().toLowerCase() ?? '';
        if (slugs.contains('kinh-di') ||
            slugs.contains('horror') ||
            age.contains('18')) {
          return false;
        }
        return slugs.any(_familyMoodGenres.contains) || key == 'animation';
      case 'weekend':
        return item.type == TitleType.series ||
            (item.rating != null && item.rating! >= 7.5) ||
            key == 'series' ||
            key == 'china' ||
            key == 'asia';
      case 'animation':
        return slugs.any(_animationMoodGenres.contains) || key == 'animation';
      default:
        return true;
    }
  }

  bool isInWatchlist(String titleId) => watchlistIds.contains(titleId);

  Future<void> _syncRemindersQuietly() async {
    try {
      await commercialRepository?.syncReminderAlerts();
    } catch (_) {}
  }

  Future<void> load({bool forceRefresh = false}) async {
    if (isRefreshing && !forceRefresh) return;
    final requestEpoch = ++_loadEpoch;
    errorMessage = null;
    if (catalog == null) {
      final cached = await _catalogRepository.readCachedHome(
        isKids: isKidsMode,
      );
      if (_disposed || requestEpoch != _loadEpoch) return;
      if (cached != null) {
        catalog = cached;
        _rebuildDerivedCatalog();
        isLoading = false;
        isRefreshing = true;
        _notifyHeaderState();
        notifyListeners();
      } else {
        isLoading = true;
        _notifyHeaderState();
        notifyListeners();
      }
    } else {
      isRefreshing = true;
      _notifyHeaderState();
    }

    try {
      final shouldCheckHomeLatest = selectedLatestCategory == 'latest';
      final homeFuture = _catalogRepository.fetchHome(
        forceRefresh: forceRefresh,
        isKids: isKidsMode,
      );
      final activityFuture = _loadUserActivity().then((_) {
        if (!_disposed && requestEpoch == _loadEpoch) {
          _notifyContinueWatching();
          _notifyWatchlist();
        }
      });
      final remindersFuture = _syncRemindersQuietly();
      final notificationsFuture =
          refreshUnreadNotifications(notify: false).then((_) {
        if (!_disposed && requestEpoch == _loadEpoch) {
          _notifyHeaderState();
        }
      });
      final coinFuture = refreshCoinBalance(notify: false).then((_) {
        if (!_disposed && requestEpoch == _loadEpoch) {
          _notifyHeaderState();
        }
      });
      Future<void>? latestFuture;
      if (!shouldCheckHomeLatest) {
        latestFuture = _loadLatestTitles(
          notifyLoading: false,
          notifyOnComplete: false,
        );
      }

      final homeData = await homeFuture;
      if (_disposed || requestEpoch != _loadEpoch) return;
      catalog = homeData;
      errorMessage = null;
      isLoading = false;
      _rebuildDerivedCatalog();
      notifyListeners();

      if (shouldCheckHomeLatest) {
        final homeLatestRail = homeData.rails
            .where((rail) => rail.key == 'latest' && rail.items.isNotEmpty)
            .firstOrNull;
        if (homeLatestRail != null) {
          latestTitles = isKidsMode
              ? homeLatestRail.items
                  .where(isKidsSafeTitle)
                  .toList(growable: false)
              : homeLatestRail.items;
          isLoadingLatest = false;
          latestErrorMessage = null;
          _notifyLatestSection();
        } else {
          latestFuture = _loadLatestTitles(
            notifyLoading: false,
            notifyOnComplete: false,
          );
        }
      }

      await Future.wait([
        ?latestFuture,
        activityFuture,
        remindersFuture,
        notificationsFuture,
        coinFuture,
      ]);
      if (!_disposed && requestEpoch == _loadEpoch) {
        _notifyLatestSection();
        await _loadRecommendations();
      }
    } catch (e) {
      if (_disposed || requestEpoch != _loadEpoch) return;
      if (catalog == null) {
        errorMessage = formatUserError(e);
      }
    } finally {
      if (!_disposed && requestEpoch == _loadEpoch) {
        isRefreshing = false;
        isLoading = false;
        _notifyHeaderState();
        notifyListeners();
      }
    }
  }

  Future<String?> resolveHeroTrailerUrl(String slug) async {
    if (_heroTrailerUrlCache.containsKey(slug)) {
      return _heroTrailerUrlCache[slug];
    }
    try {
      final detail = await _catalogRepository.fetchTitleDetail(
        slug,
        isKids: isKidsMode,
      );
      if (_disposed) return null;
      final rawUrl = detail.trailerUrl?.trim();
      final resolved = (rawUrl != null && rawUrl.isNotEmpty) ? rawUrl : null;
      _heroTrailerUrlCache[slug] = resolved;
      return resolved;
    } catch (_) {
      return null;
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
      _notifyWatchlist();
    }
  }

  Future<void> selectLatestCategory(String category) async {
    if (selectedLatestCategory == category) {
      return;
    }
    selectedLatestCategory = category;
    await _loadLatestTitles(notifyLoading: true);
  }

  Future<void> reloadLatestTitles() async {
    await _loadLatestTitles(notifyLoading: true);
  }

  Future<void> refreshContinueWatching() async {
    await _loadUserActivity();
    if (!_disposed) {
      _notifyContinueWatching();
      notifyListeners();
    }
  }

  Future<void> refreshUnreadNotifications({bool notify = true}) async {
    final repo = commercialRepository;
    if (repo == null) return;
    try {
      final res = await repo.fetchNotifications(limit: 10);
      if (_disposed) return;
      unreadNotificationsCount = res.unreadCount;
      if (notify) {
        _notifyHeaderState();
      }
    } catch (_) {}
  }

  Future<void> refreshCoinBalance({bool notify = true}) async {
    final repo = coinRepository;
    if (repo == null) return;
    try {
      final wallet = await repo.fetchWallet();
      if (_disposed) return;
      final changed = coinBalance != wallet.balance;
      coinBalance = wallet.balance;
      if (notify && changed) {
        _notifyHeaderState();
      }
    } catch (_) {}
  }

  Future<RandomTitleResponse> pickRandomTitle({
    String? mood,
    List<String> excludeSlugs = const [],
  }) {
    return _catalogRepository.fetchRandomTitle(
      mood: mood,
      isKids: isKidsMode,
      excludeSlugs: excludeSlugs,
    );
  }

  Future<void> dismissContinueWatching(String episodeId) async {
    _pendingDismissTimers.remove(episodeId)?.cancel();
    _pendingDismissItems.remove(episodeId);
    await _catalogRepository.removeLocalContinueWatching(episodeId);
    continueWatching = continueWatching
        .where((item) => item.episodeId != episodeId)
        .toList(growable: false);
    if (!_disposed) {
      _notifyContinueWatching();
    }
  }

  void scheduleDismissContinueWatching(
    ContinueWatchingItem item, {
    Duration delay = const Duration(seconds: 4),
  }) {
    final index = continueWatching.indexWhere(
      (entry) => entry.episodeId == item.episodeId,
    );
    if (index < 0) return;
    _pendingDismissTimers.remove(item.episodeId)?.cancel();
    _pendingDismissItems[item.episodeId] = (item: item, index: index);
    continueWatching = continueWatching
        .where((entry) => entry.episodeId != item.episodeId)
        .toList(growable: false);
    if (!_disposed) {
      _notifyContinueWatching();
    }
    _pendingDismissTimers[item.episodeId] = Timer(delay, () {
      unawaited(_commitPendingDismiss(item.episodeId));
    });
  }

  void undoDismissContinueWatching(String episodeId) {
    _pendingDismissTimers.remove(episodeId)?.cancel();
    final pending = _pendingDismissItems.remove(episodeId);
    if (pending == null || _disposed) return;
    if (continueWatching.any((entry) => entry.episodeId == episodeId)) {
      return;
    }
    final updated = List<ContinueWatchingItem>.from(continueWatching);
    final targetIndex = pending.index.clamp(0, updated.length);
    updated.insert(targetIndex, pending.item);
    continueWatching = List<ContinueWatchingItem>.unmodifiable(updated);
    _notifyContinueWatching();
  }

  Future<void> _commitPendingDismiss(String episodeId) async {
    _pendingDismissTimers.remove(episodeId)?.cancel();
    final pending = _pendingDismissItems.remove(episodeId);
    if (pending == null) return;
    await _catalogRepository.removeLocalContinueWatching(episodeId);
  }

  Future<void> markEpisodeCompleted(ContinueWatchingItem item) async {
    _pendingDismissTimers.remove(item.episodeId)?.cancel();
    _pendingDismissItems.remove(item.episodeId);
    final effectiveDuration = item.durationSeconds > 0
        ? item.durationSeconds
        : (item.positionSeconds > 0 ? item.positionSeconds : 1);
    final completedItem = item.copyWith(
      positionSeconds: effectiveDuration,
      durationSeconds: effectiveDuration,
      completed: true,
      updatedAt: DateTime.now().toUtc(),
    );
    continueWatching = continueWatching
        .where((entry) => entry.episodeId != item.episodeId)
        .toList(growable: false);
    watchHistory = [
      completedItem,
      ...watchHistory.where((entry) => entry.episodeId != item.episodeId),
    ];
    if (!_disposed) {
      _notifyContinueWatching();
    }

    final playback = playbackRepository;
    if (playback != null) {
      await playback.saveLocalWatchProgress(completedItem);
      if (_authSession.isSignedIn) {
        try {
          await playback.saveWatchProgress(
            episodeId: completedItem.episodeId,
            positionSeconds: completedItem.positionSeconds,
            durationSeconds: completedItem.durationSeconds,
            profileId: profileRepository?.activeProfileId,
            titleId: completedItem.titleId,
            titleSlug: completedItem.titleSlug,
            episodeSlug: completedItem.episodeSlug,
            title: completedItem.title,
            episodeTitle: completedItem.episodeTitle,
            posterUrl: completedItem.posterUrl,
            backdropUrl: completedItem.backdropUrl,
            posterAspect: completedItem.posterAspect,
            completed: true,
          );
        } catch (_) {}
      }
    } else {
      await _catalogRepository.removeLocalContinueWatching(item.episodeId);
    }
  }

  Future<void> _loadLatestTitles({
    bool notifyLoading = false,
    bool notifyOnComplete = true,
  }) async {
    final requestEpoch = ++_latestRequestEpoch;
    isLoadingLatest = true;
    latestErrorMessage = null;
    if (notifyLoading && !_disposed) {
      _notifyLatestSection();
    }

    try {
      final PagedTitlesResponse response;
      if (selectedLatestCategory == 'top-rated') {
        response = await _catalogRepository.fetchTopRatedTitles(
          isKids: isKidsMode,
          page: 1,
          limit: 16,
        );
      } else {
        response = await _catalogRepository.fetchLatestTitles(
          category: selectedLatestCategory,
          isKids: isKidsMode,
          page: 1,
          limit: 16,
        );
      }
      if (_disposed || requestEpoch != _latestRequestEpoch) return;
      latestTitles = isKidsMode
          ? response.items.where(isKidsSafeTitle).toList(growable: false)
          : response.items;
    } catch (e) {
      if (_disposed || requestEpoch != _latestRequestEpoch) return;
      latestErrorMessage = formatUserError(e);
    } finally {
      if (!_disposed && requestEpoch == _latestRequestEpoch) {
        isLoadingLatest = false;
        if (notifyOnComplete) {
          _notifyLatestSection();
        }
      }
    }
  }

  void _startPeriodicSync() {
    _periodicSyncTimer?.cancel();
    if (periodicSyncInterval <= Duration.zero) return;
    _periodicSyncTimer = Timer.periodic(periodicSyncInterval, (_) {
      unawaited(_runPeriodicForegroundSync());
    });
  }

  Future<void> _runPeriodicForegroundSync() async {
    if (_disposed || _isPeriodicSyncRunning) return;
    _isPeriodicSyncRunning = true;
    try {
      if (_authSession.isSignedIn) {
        final prevContinueIds = continueWatching
            .map((item) => item.episodeId)
            .toList(growable: false);
        final prevWatchlistIds = watchlistIds;
        await _loadUserActivity();
        if (_disposed) return;
        final nextContinueIds = continueWatching
            .map((item) => item.episodeId)
            .toList(growable: false);
        if (!listEquals(prevContinueIds, nextContinueIds)) {
          _notifyContinueWatching();
        }
        if (!setEquals(prevWatchlistIds, watchlistIds)) {
          _notifyWatchlist();
        }
      }
      await refreshUnreadNotifications(notify: true);
    } catch (_) {
    } finally {
      _isPeriodicSyncRunning = false;
    }
  }

  Future<void> _loadUserActivity() async {
    final epoch = ++_activityEpoch;
    final includeRemote = _authSession.isSignedIn;
    try {
      final results = await Future.wait<dynamic>([
        _catalogRepository.fetchContinueWatching(includeRemote: includeRemote),
        _catalogRepository.fetchWatchlist(includeRemote: includeRemote),
        _catalogRepository.fetchWatchHistory(
          includeRemote: false,
          limit: 60,
        ),
      ]);
      if (_disposed || epoch != _activityEpoch) return;
      final fetchedContinue = results[0] as List<ContinueWatchingItem>;
      continueWatching = _pendingDismissItems.isEmpty
          ? fetchedContinue
          : fetchedContinue
              .where((item) => !_pendingDismissItems.containsKey(item.episodeId))
              .toList(growable: false);
      watchlist = results[1] as List<TitleSummary>;
      watchlistIds = watchlist.map((t) => t.id).toSet();
      final history = results[2] as List<ContinueWatchingItem>;
      watchHistory = history.isNotEmpty ? history : continueWatching;
    } catch (_) {
    } finally {
      if (!_disposed && epoch == _activityEpoch) {
        _hasLoadedInitialActivity = true;
      }
    }
  }

  Future<void> _loadRecommendations() async {
    final epoch = ++_recommendationsEpoch;
    final genreCounts = <String, int>{};
    final countryCounts = <String, int>{};
    final excludeSlugs = <String>{};
    final collectedSignalSlugs = <String>{};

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
    for (final item in latestTitles) {
      catalogBySlug.putIfAbsent(item.slug, () => item);
    }
    for (final item in watchlist) {
      catalogBySlug.putIfAbsent(item.slug, () => item);
    }

    void collectSignals(TitleSummary title) {
      excludeSlugs.add(title.slug);
      if (!collectedSignalSlugs.add(title.slug)) return;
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
      if (cw.titleSlug.isNotEmpty) {
        excludeSlugs.add(cw.titleSlug);
      }
      final matched = catalogBySlug[cw.titleSlug];
      if (matched != null) {
        collectSignals(matched);
      }
    }
    for (final historyItem in watchHistory) {
      if (historyItem.titleSlug.isNotEmpty) {
        excludeSlugs.add(historyItem.titleSlug);
      }
      final matched = catalogBySlug[historyItem.titleSlug];
      if (matched != null) {
        collectSignals(matched);
      }
    }

    final tasteGenres =
        _settingsRepository?.current.tasteGenres ?? const <String>[];
    for (final rawSlug in tasteGenres) {
      final slug = rawSlug.trim().toLowerCase();
      if (slug.isEmpty) continue;
      if (isKidsMode &&
          !isKidsSafeGenre(Genre(id: slug, slug: slug, name: slug))) {
        continue;
      }
      genreCounts[slug] = (genreCounts[slug] ?? 0) + 2;
    }

    if (genreCounts.isEmpty &&
        countryCounts.isEmpty &&
        excludeSlugs.isEmpty &&
        !_authSession.isSignedIn) {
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
        isKids: isKidsMode,
        limit: 16,
      );
      if (_disposed || epoch != _recommendationsEpoch) return;
      recommendedTitles = isKidsMode
          ? response.items.where(isKidsSafeTitle).toList(growable: false)
          : response.items;
      recommendationReasonGenres = response.reasonGenres.isNotEmpty
          ? response.reasonGenres
          : tasteGenres.take(2).toList(growable: false);
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    _periodicSyncTimer?.cancel();
    _periodicSyncTimer = null;
    for (final timer in _pendingDismissTimers.values) {
      timer.cancel();
    }
    _pendingDismissTimers.clear();
    if (_pendingDismissItems.isNotEmpty) {
      final pendingIds = _pendingDismissItems.keys.toList(growable: false);
      _pendingDismissItems.clear();
      for (final episodeId in pendingIds) {
        unawaited(_catalogRepository.removeLocalContinueWatching(episodeId));
      }
    }
    _authSession.removeListener(_onAuthChanged);
    profileRepository?.removeListener(_onProfileChanged);
    _settingsRepository?.removeListener(_onSettingsChanged);
    coinRepository?.removeListener(_onCoinChanged);
    userSyncRepository?.removeListener(_onSyncChanged);
    activityBus?.removeListener(_onActivityBusChanged);
    headerStateVersion.dispose();
    latestSectionVersion.dispose();
    watchlistVersion.dispose();
    continueWatchingVersion.dispose();
    super.dispose();
  }
}
