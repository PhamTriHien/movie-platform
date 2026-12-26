import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../../core/platform/platform_info.dart';
import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/billing_repository.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/coin_repository.dart';
import '../../../data/repositories/commercial_repository.dart';
import '../../../data/repositories/offline_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/review_repository.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../domain/models/api_error.dart';
import '../../../domain/models/billing_models.dart';
import '../../../domain/models/offline_models.dart';
import '../../../domain/models/offline_vault_models.dart';
import '../../../domain/models/review_models.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../core/user_error_formatter.dart';

class TitleDetailViewModel extends ChangeNotifier {
  TitleDetailViewModel({
    required this.slug,
    required this._catalogRepository,
    required this._offlineRepository,
    required this._authSession,
    this.profileRepository,
    this.settingsRepository,
    this.reviewRepository,
    this.billingRepository,
    this.commercialRepository,
    this.coinRepository,
    this.userSyncRepository,
    this.activityBus,
  }) {
    _wasSignedIn = _authSession.isSignedIn;
    _lastIsKids = profileRepository?.isKidsMode ?? false;
    _lastSyncVersion = userSyncRepository?.syncVersion ?? 0;
    _lastProgressVersion = activityBus?.watchProgressVersion ?? 0;
    _lastWatchlistVersion = activityBus?.watchlistVersion ?? 0;
    _lastEntitlementVersion = activityBus?.entitlementVersion ?? 0;
    _authSession.addListener(_onAuthChanged);
    profileRepository?.addListener(_onProfileChanged);
    coinRepository?.addListener(_onCoinChanged);
    userSyncRepository?.addListener(_onSyncChanged);
    activityBus?.addListener(_onActivityBusChanged);
  }

  final String slug;
  final CatalogRepository _catalogRepository;
  final OfflineRepository _offlineRepository;
  final AuthSessionPort _authSession;
  final ProfileRepository? profileRepository;
  final SettingsRepository? settingsRepository;
  final ReviewRepository? reviewRepository;
  final BillingRepository? billingRepository;
  final CommercialRepository? commercialRepository;
  final CoinRepository? coinRepository;
  final UserSyncRepository? userSyncRepository;
  final UserActivityBus? activityBus;
  bool _wasSignedIn = false;
  bool _lastIsKids = false;

  bool get isKidsMode => profileRepository?.isKidsMode ?? false;

  void _onProfileChanged() {
    if (_disposed) return;
    final nextIsKids = isKidsMode;
    if (nextIsKids != _lastIsKids) {
      _lastIsKids = nextIsKids;
      load();
    }
  }

  int _lastSyncVersion = 0;
  int _lastProgressVersion = 0;
  int _lastWatchlistVersion = 0;
  int _lastEntitlementVersion = 0;

  void _onActivityBusChanged() {
    if (_disposed) return;
    final bus = activityBus;
    if (bus == null) return;
    final progressChanged = bus.watchProgressVersion != _lastProgressVersion;
    final watchlistChanged = bus.watchlistVersion != _lastWatchlistVersion;
    final entitlementChanged = bus.entitlementVersion != _lastEntitlementVersion;

    _lastProgressVersion = bus.watchProgressVersion;
    _lastWatchlistVersion = bus.watchlistVersion;
    _lastEntitlementVersion = bus.entitlementVersion;

    if (progressChanged || watchlistChanged || entitlementChanged) {
      _refreshSyncedTitleState();
    }
  }

  void _onCoinChanged() {
    if (_disposed) return;
    final wallet = coinRepository?.currentWallet;
    if (wallet == null) {
      unlockedEpisodeIds.clear();
      unlockedEpisodeNumbers.clear();
      notifyListeners();
      return;
    }
    if (wallet.unlockedEpisodeIds.isNotEmpty) {
      unlockedEpisodeIds.addAll(wallet.unlockedEpisodeIds);
      notifyListeners();
    }
  }

  void _onAuthChanged() {
    if (_disposed) return;
    final nowSignedIn = _authSession.isSignedIn;
    if (nowSignedIn != _wasSignedIn) {
      _wasSignedIn = nowSignedIn;
      _refreshSyncedTitleState();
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
    }
    _refreshSyncedTitleState();
  }

  Future<void> _refreshSyncedTitleState() async {
    final epoch = ++_syncStateEpoch;
    final fetched = detail;
    await Future.wait([
      if (fetched != null)
        () async {
          try {
            final nextProgress =
                await _catalogRepository.getLatestTitleProgress(slug);
            if (_disposed || epoch != _syncStateEpoch) return;
            latestProgress = nextProgress;
          } catch (_) {}
        }(),
      if (fetched != null)
        () async {
          try {
            final localSaved =
                await _catalogRepository.isTitleInLocalWatchlist(fetched.id);
            if (_disposed || epoch != _syncStateEpoch) return;
            isInWatchlist = localSaved;
            if (_authSession.isSignedIn) {
              final watchlist =
                  await _catalogRepository.fetchWatchlist(includeRemote: true);
              if (_disposed || epoch != _syncStateEpoch) return;
              isInWatchlist = watchlist.any((item) => item.id == fetched.id);
            }
          } catch (_) {}
        }(),
      refreshRentalStatus(notify: false),
      refreshUnlocksAndPlan(notify: false),
      refreshReminderStatus(notify: false),
    ]);
    if (!_disposed && epoch == _syncStateEpoch) {
      notifyListeners();
    }
  }

  bool isLoading = false;
  bool isLoadingReviews = false;
  bool isLoadingMoreReviews = false;
  bool isSubmittingReview = false;
  bool isInWatchlist = false;
  bool isBlockedByKidsMode = false;
  String? errorMessage;
  String? reviewsErrorMessage;
  String? reviewActionErrorMessage;
  TitleDetail? detail;
  List<TitleSummary> fallbackRelatedTitles = const [];
  TitleReviewsResponse? reviewsResponse;
  ContinueWatchingItem? latestProgress;
  int selectedSeasonIndex = 0;
  int _reviewsPage = 1;
  static const int _reviewsPageSize = 20;

  List<TitleSummary> get relatedTitles {
    final direct = detail?.relatedTitles ?? const [];
    final raw = direct.isNotEmpty ? direct : fallbackRelatedTitles;
    if (!isKidsMode) return raw;
    return raw.where(isKidsSafeTitle).toList(growable: false);
  }

  final Map<String, double> downloadProgressByEpisode = {};
  final Set<String> downloadedEpisodeIds = {};
  bool isBatchDownloading = false;
  TitleRentalStatus? rentalStatus;
  bool isRentingTitle = false;
  PayOsCheckoutResponse? latestRentalCheckout;
  final Set<String> unlockedEpisodeIds = {};
  final Set<int> unlockedEpisodeNumbers = {};
  int freeEpisodeLimit = 3;
  int episodeUnlockCostCoins = 20;
  bool hasPaidSubscription = false;
  bool hasReminder = false;
  bool isUpdatingReminder = false;
  int _loadEpoch = 0;
  int _reviewsEpoch = 0;
  int _syncStateEpoch = 0;

  bool get supportsReminder {
    final d = detail;
    if (d == null) return false;
    return d.isUpcoming ||
        (d.type == TitleType.series && d.status == 'ongoing');
  }

  bool get hasUnlimitedEpisodesAccess =>
      hasPaidSubscription || (rentalStatus?.rented ?? false);

  bool _hasCoinUnlock(EpisodeItem ep) =>
      unlockedEpisodeIds.contains(ep.id) ||
      unlockedEpisodeNumbers.contains(ep.episodeNumber);

  bool isEpisodeLocked(EpisodeItem ep) {
    if (detail?.type != TitleType.series) return false;
    if (hasUnlimitedEpisodesAccess) return false;
    if (ep.isFreePreview || ep.episodeNumber <= freeEpisodeLimit) return false;
    return !_hasCoinUnlock(ep);
  }

  bool isEpisodeUnlockedByCoins(EpisodeItem ep) {
    if (detail?.type != TitleType.series) return false;
    if (hasUnlimitedEpisodesAccess) return false;
    if (ep.isFreePreview || ep.episodeNumber <= freeEpisodeLimit) return false;
    return _hasCoinUnlock(ep);
  }

  ValueListenable<Map<String, ActiveDownloadTask>> get activeDownloads =>
      _offlineRepository.activeDownloads;

  bool _disposed = false;

  Future<void> load() async {
    final epoch = ++_loadEpoch;
    isLoading = true;
    isBlockedByKidsMode = false;
    errorMessage = null;
    notifyListeners();

    try {
      final kids = isKidsMode;
      final fetched = await _catalogRepository.fetchTitleDetail(
        slug,
        isKids: kids,
      );
      if (_disposed || epoch != _loadEpoch) return;
      if (kids && !isKidsSafeTitle(fetched)) {
        detail = null;
        isBlockedByKidsMode = true;
        isLoading = false;
        notifyListeners();
        return;
      }

      detail = fetched;
      isLoading = false;
      if (!fetched.isUpcoming) {
        final episodes = fetched.allEpisodes;
        if (episodes.isNotEmpty) {
          unawaited(
            _catalogRepository.prewarmEpisode(episodeId: episodes.first.id),
          );
        }
      }
      notifyListeners();

      void notifyIfCurrent() {
        if (!_disposed && epoch == _loadEpoch) {
          notifyListeners();
        }
      }

      await Future.wait([
        () async {
          try {
            final localDownloads =
                await _offlineRepository.syncAndListDownloads();
            if (_disposed || epoch != _loadEpoch) return;
            downloadedEpisodeIds
              ..clear()
              ..addAll(localDownloads.map((d) => d.episodeId));
            if (downloadedEpisodeIds.isNotEmpty) {
              notifyIfCurrent();
            }
          } catch (_) {}
        }(),
        () async {
          try {
            final nextProgress =
                await _catalogRepository.getLatestTitleProgress(slug);
            if (_disposed || epoch != _loadEpoch) return;
            if (latestProgress != nextProgress) {
              latestProgress = nextProgress;
              notifyIfCurrent();
            }
          } catch (_) {}
        }(),
        () async {
          try {
            final localSaved =
                await _catalogRepository.isTitleInLocalWatchlist(fetched.id);
            if (_disposed || epoch != _loadEpoch) return;
            if (isInWatchlist != localSaved) {
              isInWatchlist = localSaved;
              notifyIfCurrent();
            }
            if (_authSession.isSignedIn) {
              final watchlist =
                  await _catalogRepository.fetchWatchlist(includeRemote: true);
              if (_disposed || epoch != _loadEpoch) return;
              final nextSaved =
                  watchlist.any((item) => item.id == fetched.id);
              if (isInWatchlist != nextSaved) {
                isInWatchlist = nextSaved;
                notifyIfCurrent();
              }
            }
          } catch (_) {}
        }(),
        _loadReviewsInternal(notifyLoading: false),
        () async {
          await _loadFallbackRecommendations(fetched, epoch);
          if (fallbackRelatedTitles.isNotEmpty) {
            notifyIfCurrent();
          }
        }(),
        () async {
          await refreshRentalStatus(notify: false);
          if (rentalStatus != null) {
            notifyIfCurrent();
          }
        }(),
        () async {
          await refreshUnlocksAndPlan(notify: false);
          notifyIfCurrent();
        }(),
        () async {
          await refreshReminderStatus(notify: false);
          notifyIfCurrent();
        }(),
      ]);
    } catch (e) {
      if (_disposed || epoch != _loadEpoch) return;
      if (isKidsMode && e is DomainApiException && e.statusCode == 403) {
        detail = null;
        isBlockedByKidsMode = true;
      } else {
        errorMessage = formatUserError(e);
      }
    } finally {
      if (!_disposed && epoch == _loadEpoch) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> _loadFallbackRecommendations(
    TitleDetail fetched,
    int epoch,
  ) async {
    if (epoch != _loadEpoch || _disposed) return;
    if (fetched.relatedTitles.isNotEmpty) {
      fallbackRelatedTitles = const [];
      return;
    }
    try {
      final rec = await _catalogRepository.fetchRecommendations(
        preferredGenres:
            fetched.genres.map((g) => g.slug).toList(growable: false),
        preferredCountries:
            fetched.countries.map((c) => c.slug).toList(growable: false),
        excludeSlugs: [fetched.slug],
        isKids: isKidsMode,
        limit: 12,
      );
      if (epoch != _loadEpoch || _disposed) return;
      fallbackRelatedTitles = isKidsMode
          ? rec.items.where(isKidsSafeTitle).toList(growable: false)
          : rec.items;
    } catch (_) {
      // Non-fatal fallback recommendation failure
    }
  }

  Future<void> loadReviews() async {
    await _loadReviewsInternal(notifyLoading: true);
  }

  Future<void> _loadReviewsInternal({required bool notifyLoading}) async {
    final repo = reviewRepository;
    if (repo == null) return;

    final epoch = ++_reviewsEpoch;
    isLoadingReviews = true;
    isLoadingMoreReviews = false;
    reviewsErrorMessage = null;
    if (notifyLoading && !_disposed) {
      notifyListeners();
    }

    try {
      _reviewsPage = 1;
      final fetchedReviews = await repo.fetchTitleReviews(
        slug,
        page: 1,
        limit: _reviewsPageSize,
      );
      if (_disposed || epoch != _reviewsEpoch) return;
      reviewsResponse = fetchedReviews;
    } catch (e) {
      if (_disposed || epoch != _reviewsEpoch) return;
      reviewsErrorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _reviewsEpoch) {
        isLoadingReviews = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadMoreReviews() async {
    final repo = reviewRepository;
    final current = reviewsResponse;
    if (repo == null ||
        current == null ||
        isLoadingMoreReviews ||
        isSubmittingReview ||
        !current.hasMore) {
      return;
    }

    final epoch = _reviewsEpoch;
    isLoadingMoreReviews = true;
    notifyListeners();

    try {
      final nextPage = _reviewsPage + 1;
      final fetched = await repo.fetchTitleReviews(
        slug,
        page: nextPage,
        limit: _reviewsPageSize,
      );
      if (_disposed || epoch != _reviewsEpoch || isSubmittingReview) return;
      final existingIds = current.reviews.map((item) => item.id).toSet();
      final merged = <UserReviewItem>[
        ...current.reviews,
        for (final item in fetched.reviews)
          if (!existingIds.contains(item.id)) item,
      ];
      _reviewsPage = nextPage;
      reviewsResponse = fetched.copyWith(reviews: merged);
    } catch (e) {
      if (_disposed || epoch != _reviewsEpoch) return;
      reviewActionErrorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _reviewsEpoch) {
        isLoadingMoreReviews = false;
        notifyListeners();
      }
    }
  }

  Future<bool> submitUserReview({
    required int rating,
    required String comment,
    required String authorName,
  }) async {
    final repo = reviewRepository;
    if (repo == null) return false;

    final epoch = ++_reviewsEpoch;
    isLoadingMoreReviews = false;
    isSubmittingReview = true;
    reviewActionErrorMessage = null;
    errorMessage = null;
    notifyListeners();

    try {
      final trimmedName = authorName.trim();
      final resolvedName = trimmedName.isEmpty ? 'Khán giả' : trimmedName;
      final result = await repo.submitReview(
        slug: slug,
        titleId: detail?.id,
        rating: rating,
        comment: comment.trim(),
        authorName: resolvedName,
      );
      if (_disposed || epoch != _reviewsEpoch) return true;

      final current = reviewsResponse;
      final existingReviews = current?.reviews ?? const <UserReviewItem>[];
      final existingIndex = existingReviews.indexWhere(
        (item) => item.id == result.review.id || item.isMine,
      );

      final updatedReviews = <UserReviewItem>[
        result.review,
        for (var i = 0; i < existingReviews.length; i++)
          if (i != existingIndex) existingReviews[i],
      ];

      final nextTotal = existingIndex >= 0
          ? math.max(
              current?.total ?? updatedReviews.length,
              updatedReviews.length,
            )
          : math.max((current?.total ?? 0) + 1, result.userSummary.totalReviews);

      reviewsResponse = TitleReviewsResponse(
        titleSlug:
            current?.titleSlug.isNotEmpty == true ? current!.titleSlug : slug,
        userSummary: result.userSummary,
        myReview: result.review,
        externalRatings: current?.externalRatings ?? const [],
        reviews: updatedReviews,
        total: nextTotal,
      );
      return true;
    } catch (e) {
      if (_disposed || epoch != _reviewsEpoch) return false;
      final msg = formatUserError(e);
      reviewActionErrorMessage = msg;
      errorMessage = msg;
      return false;
    } finally {
      if (!_disposed && epoch == _reviewsEpoch) {
        isSubmittingReview = false;
        notifyListeners();
      }
    }
  }

  Future<bool> deleteUserReview() async {
    final repo = reviewRepository;
    final current = reviewsResponse;
    final myReview = current?.myReview;
    if (repo == null || current == null || myReview == null) return false;

    final epoch = ++_reviewsEpoch;
    isLoadingMoreReviews = false;
    isSubmittingReview = true;
    reviewActionErrorMessage = null;
    errorMessage = null;
    notifyListeners();

    try {
      final nextSummary = await repo.deleteReview(
        slug: slug,
        reviewId: myReview.id,
      );
      if (_disposed || epoch != _reviewsEpoch) return true;

      final remainingReviews = current.reviews
          .where((item) => item.id != myReview.id && !item.isMine)
          .toList(growable: false);

      final resolvedSummary = nextSummary ??
          _recomputeSummaryWithout(current.userSummary, myReview.rating);

      reviewsResponse = current.copyWith(
        userSummary: resolvedSummary,
        clearMyReview: true,
        reviews: remainingReviews,
        total: math.max(0, current.total - 1),
      );
      return true;
    } catch (e) {
      if (_disposed || epoch != _reviewsEpoch) return false;
      final msg = formatUserError(e);
      reviewActionErrorMessage = msg;
      errorMessage = msg;
      return false;
    } finally {
      if (!_disposed && epoch == _reviewsEpoch) {
        isSubmittingReview = false;
        notifyListeners();
      }
    }
  }

  UserRatingSummary _recomputeSummaryWithout(
    UserRatingSummary previous,
    int removedRating,
  ) {
    final nextDist = Map<int, int>.from(previous.distribution);
    if (removedRating >= 1 && removedRating <= 5) {
      nextDist[removedRating] = math.max(0, (nextDist[removedRating] ?? 0) - 1);
    }
    final nextTotal = math.max(0, previous.totalReviews - 1);
    if (nextTotal == 0) {
      return UserRatingSummary(
        averageRating: 0.0,
        totalReviews: 0,
        distribution: nextDist,
      );
    }
    final previousSum = previous.averageRating * previous.totalReviews;
    final nextAverage = math.max(0.0, (previousSum - removedRating) / nextTotal);
    return UserRatingSummary(
      averageRating: nextAverage,
      totalReviews: nextTotal,
      distribution: nextDist,
    );
  }

  Future<void> refreshProgress() async {
    latestProgress = await _catalogRepository.getLatestTitleProgress(slug);
    await refreshUnlocksAndPlan(notify: false);
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> refreshUnlocksAndPlan({bool notify = true}) async {
    final futures = <Future<void>>[];
    final coinRepo = coinRepository;
    if (coinRepo != null) {
      futures.add(() async {
        try {
          final status = await coinRepo.fetchTitleUnlocks(slug);
          if (_disposed) return;
          freeEpisodeLimit = status.freeEpisodeLimit;
          episodeUnlockCostCoins = status.unlockCostCoins;
          unlockedEpisodeIds
            ..clear()
            ..addAll(status.unlockedEpisodeIds);
          unlockedEpisodeNumbers
            ..clear()
            ..addAll(status.unlockedEpisodeNumbers);
        } catch (_) {}
      }());
    }
    final billingRepo = billingRepository;
    if (_authSession.isSignedIn && billingRepo != null) {
      futures.add(() async {
        try {
          final sub = await billingRepo.fetchSubscriptionStatus();
          if (_disposed) return;
          hasPaidSubscription = sub.active && sub.plan.priceVnd > 0;
        } catch (_) {}
      }());
    } else {
      hasPaidSubscription = false;
    }
    if (futures.isNotEmpty) {
      await Future.wait(futures);
      if (notify && !_disposed) {
        notifyListeners();
      }
    }
  }

  void selectSeason(int index) {
    if (selectedSeasonIndex == index) return;
    selectedSeasonIndex = index;
    notifyListeners();
  }

  Future<void> toggleWatchlist() async {
    final current = detail;
    if (current == null) return;

    if (isInWatchlist) {
      await _catalogRepository.removeFromWatchlist(
        current.id,
        syncRemote: _authSession.isSignedIn,
      );
      isInWatchlist = false;
    } else {
      await _catalogRepository.saveToWatchlist(
        current,
        syncRemote: _authSession.isSignedIn,
      );
      isInWatchlist = true;
    }
    if (!_disposed) {
      notifyListeners();
    }
  }

  static const int _downloadProgressThrottleMs = 150;

  Future<String?> downloadEpisode(
    EpisodeItem episode, {
    int? maxHeight,
    bool useDefaultQualityIfNull = true,
  }) async {
    final current = detail;
    if (current == null) return null;
    if (!episode.supportsDownload) {
      return 'Nguồn phát hiện tại không hỗ trợ tải ngoại tuyến.';
    }

    final progressWatch = Stopwatch()..start();
    var hasEmittedProgress = false;
    downloadProgressByEpisode[episode.id] = 0.0;
    notifyListeners();

    try {
      await _offlineRepository.authorizeAndDownload(
        title: current,
        episode: episode,
        maxHeight: maxHeight,
        useDefaultQualityIfNull: useDefaultQualityIfNull,
        onProgress: (completed, total) {
          if (total > 0 && !_disposed) {
            final ratio = (completed / total).clamp(0.0, 1.0);
            final isBoundary =
                !hasEmittedProgress || ratio == 0.0 || ratio >= 1.0;
            if (!isBoundary &&
                progressWatch.elapsedMilliseconds <
                    _downloadProgressThrottleMs) {
              return;
            }
            hasEmittedProgress = true;
            progressWatch.reset();
            downloadProgressByEpisode[episode.id] = ratio;
            notifyListeners();
          }
        },
      );
      downloadedEpisodeIds.add(episode.id);
      return null;
    } on DownloadCancelledException {
      return null;
    } catch (e) {
      return formatUserError(e);
    } finally {
      downloadProgressByEpisode.remove(episode.id);
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  Future<String?> enqueueBatchDownload(
    List<EpisodeItem> episodes, {
    int? maxHeight,
    bool useDefaultQualityIfNull = true,
  }) async {
    final current = detail;
    final downloadable =
        episodes.where((e) => e.supportsDownload).toList(growable: false);
    if (current == null || downloadable.isEmpty) return null;

    isBatchDownloading = true;
    notifyListeners();

    try {
      await _offlineRepository.enqueueBatchDownload(
        title: current,
        episodes: downloadable,
        maxHeight: maxHeight,
        useDefaultQualityIfNull: useDefaultQualityIfNull,
      );
      final localDownloads = await _offlineRepository.syncAndListDownloads();
      if (_disposed) return null;
      downloadedEpisodeIds
        ..clear()
        ..addAll(localDownloads.map((d) => d.episodeId));
      return null;
    } on OfflineWifiOnlyException catch (e) {
      return e.message;
    } catch (e) {
      return formatUserError(e);
    } finally {
      if (!_disposed) {
        isBatchDownloading = false;
        notifyListeners();
      }
    }
  }

  void cancelDownload(String episodeId) {
    _offlineRepository.cancelDownload(episodeId);
  }

  Future<void> refreshRentalStatus({bool notify = true}) async {
    final repo = billingRepository;
    if (repo == null) return;
    try {
      final fetched = await repo.fetchTitleRental(slug);
      if (_disposed) return;
      rentalStatus = fetched;
      if (notify) {
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> refreshReminderStatus({bool notify = true}) async {
    final repo = commercialRepository;
    if (repo == null) return;
    try {
      final reminders = await repo.fetchReminders();
      if (_disposed) return;
      hasReminder = reminders.any((item) => item.titleSlug == slug);
      if (notify) {
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<String?> toggleReminder() async {
    final repo = commercialRepository;
    if (repo == null) return 'Tính năng nhắc lịch chưa khả dụng.';
    final fetched = detail;
    if (fetched == null) return 'Chưa tải xong thông tin phim.';

    isUpdatingReminder = true;
    notifyListeners();

    try {
      if (hasReminder) {
        await repo.removeReminder(slug);
        if (!_disposed) {
          hasReminder = false;
        }
      } else {
        await repo.setReminder(
          titleSlug: slug,
          titleName: fetched.title,
          posterUrl: fetched.posterUrl,
          releaseDate: fetched.releaseDate,
          releaseLabel:
              fetched.formattedReleaseDateFull ?? fetched.formattedReleasePeriod,
          reminderType:
              fetched.isUpcoming ? 'upcoming_premiere' : 'new_episode',
        );
        if (!_disposed) {
          hasReminder = true;
        }
      }
      return null;
    } catch (e) {
      return formatUserError(e);
    } finally {
      if (!_disposed) {
        isUpdatingReminder = false;
        notifyListeners();
      }
    }
  }

  Future<String?> startRentalCheckout({String? voucherCode}) async {
    final repo = billingRepository;
    if (repo == null) return 'Tính năng thuê phim chưa khả dụng.';
    isRentingTitle = true;
    notifyListeners();

    try {
      final redirectBase = PlatformInfo.isWeb
          ? '${PlatformInfo.webOrigin}/plans'
          : 'movieplatform://plans';
      final res = await repo.createRentalCheckout(
        slug: slug,
        voucherCode: voucherCode,
        returnUrl: '$redirectBase?status=success',
        cancelUrl: '$redirectBase?status=cancelled',
      );
      if (_disposed) return null;
      latestRentalCheckout = res.toPayOsCheckout();
      return null;
    } catch (e) {
      return formatUserError(e);
    } finally {
      if (!_disposed) {
        isRentingTitle = false;
        notifyListeners();
      }
    }
  }

  Future<PayOsOrderStatus?> fetchPayOsOrderStatus(int orderCode) async {
    final repo = billingRepository;
    if (repo == null) return null;
    try {
      return await repo.fetchPayOsOrderStatus(orderCode);
    } catch (_) {
      return null;
    }
  }

  Future<String?> submitContentReport({
    required String reportType,
    required String reason,
    String details = '',
  }) async {
    final repo = commercialRepository;
    if (repo == null) return 'Tính năng báo cáo chưa khả dụng.';
    try {
      await repo.createReport(
        reportType: reportType,
        titleSlug: slug,
        reason: reason,
        details: details,
      );
      return null;
    } catch (e) {
      return formatUserError(e);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _authSession.removeListener(_onAuthChanged);
    profileRepository?.removeListener(_onProfileChanged);
    coinRepository?.removeListener(_onCoinChanged);
    userSyncRepository?.removeListener(_onSyncChanged);
    activityBus?.removeListener(_onActivityBusChanged);
    super.dispose();
  }
}
