import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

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
import '../../../data/services/platform_window_service.dart';
import '../../../domain/models/offline_models.dart';
import '../../../domain/models/review_models.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../../domain/ports/window_control_port.dart';
import '../../app_router.dart';
import '../../core/app_motion.dart';
import '../../core/app_shell.dart';
import '../../core/app_theme.dart';
import '../../core/fade_in_network_image.dart';
import '../../core/payos_checkout_dialog.dart';
import '../../core/proxied_image_url.dart';
import '../../core/skeleton_box.dart';
import '../../core/title_card.dart';
import '../../core/trailer_player_dialog.dart';
import '../../core/tv_focus_utils.dart';
import '../../core/user_error_formatter.dart';
import 'title_detail_view_model.dart';

part 'title_detail_dialogs.dart';
part 'title_detail_episodes.dart';
part 'title_detail_hero.dart';
part 'title_detail_metadata.dart';
part 'title_detail_reviews.dart';

class TitleDetailScreen extends StatefulWidget {
  const TitleDetailScreen({
    super.key,
    required this.slug,
    required this.catalogRepository,
    required this.offlineRepository,
    required this.reviewRepository,
    required this.authSession,
    this.profileRepository,
    this.settingsRepository,
    this.billingRepository,
    this.commercialRepository,
    this.coinRepository,
    this.userSyncRepository,
    this.activityBus,
    this.windowControl,
  });

  final String slug;
  final CatalogRepository catalogRepository;
  final OfflineRepository offlineRepository;
  final ReviewRepository reviewRepository;
  final AuthSessionPort authSession;
  final ProfileRepository? profileRepository;
  final SettingsRepository? settingsRepository;
  final BillingRepository? billingRepository;
  final CommercialRepository? commercialRepository;
  final CoinRepository? coinRepository;
  final UserSyncRepository? userSyncRepository;
  final UserActivityBus? activityBus;
  final WindowControlPort? windowControl;

  @override
  State<TitleDetailScreen> createState() => _TitleDetailScreenState();
}

class _TitleDetailScreenState extends State<TitleDetailScreen> {
  late TitleDetailViewModel _viewModel;
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<bool> _showCollapsedTitle = ValueNotifier<bool>(false);
  final TextEditingController _episodeFilterController =
      TextEditingController();
  double _expandedHeroHeight = 220.0;
  double _topPadding = 0.0;
  String _episodeFilter = '';
  int _selectedEpisodeRangeIndex = 0;
  bool _showAllFilteredEpisodes = false;
  static const int _episodeRangeSize = 24;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onDetailScroll);
    _viewModel = _createViewModel()..load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextHeroHeight =
        MediaQuery.sizeOf(context).width >= 840 ? 320.0 : 220.0;
    final nextTopPadding = MediaQuery.paddingOf(context).top;
    if (_expandedHeroHeight != nextHeroHeight ||
        _topPadding != nextTopPadding) {
      _expandedHeroHeight = nextHeroHeight;
      _topPadding = nextTopPadding;
      _syncCollapsedTitle();
    }
  }

  void _onDetailScroll() {
    _syncCollapsedTitle();
  }

  void _syncCollapsedTitle() {
    if (!mounted || !_scrollController.hasClients) return;
    final threshold =
        (_expandedHeroHeight + _topPadding - kToolbarHeight - 24.0)
            .clamp(0.0, double.infinity);
    final shouldShow = _scrollController.offset >= threshold;
    if (_showCollapsedTitle.value != shouldShow) {
      _showCollapsedTitle.value = shouldShow;
    }
  }

  String _formatViDateTime(DateTime dt) {
    final local = dt.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    final dd = local.day.toString().padLeft(2, '0');
    final mo = local.month.toString().padLeft(2, '0');
    return '$hh:$mm · $dd/$mo/${local.year}';
  }

  TitleDetailViewModel _createViewModel() {
    return TitleDetailViewModel(
      slug: widget.slug,
      catalogRepository: widget.catalogRepository,
      offlineRepository: widget.offlineRepository,
      profileRepository: widget.profileRepository,
      settingsRepository: widget.settingsRepository,
      reviewRepository: widget.reviewRepository,
      authSession: widget.authSession,
      billingRepository: widget.billingRepository,
      commercialRepository: widget.commercialRepository,
      coinRepository: widget.coinRepository,
      userSyncRepository: widget.userSyncRepository,
      activityBus: widget.activityBus,
    );
  }

  @override
  void didUpdateWidget(covariant TitleDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.slug != widget.slug) {
      _viewModel.dispose();
      _episodeFilterController.clear();
      _episodeFilter = '';
      _selectedEpisodeRangeIndex = 0;
      _showAllFilteredEpisodes = false;
      _showCollapsedTitle.value = false;
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
      _viewModel = _createViewModel()..load();
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onDetailScroll);
    _scrollController.dispose();
    _showCollapsedTitle.dispose();
    _episodeFilterController.dispose();
    _viewModel.dispose();
    super.dispose();
  }

  String _defaultAuthorName() {
    final email = widget.authSession.currentEmail?.trim();
    if (email != null && email.isNotEmpty) {
      final atIndex = email.indexOf('@');
      if (atIndex > 0) {
        return email.substring(0, atIndex);
      }
      return email;
    }
    return 'Khán giả';
  }

  String _primaryButtonLabel(TitleDetail detail) {
    final progress = _viewModel.latestProgress;
    if (progress != null &&
        !progress.completed &&
        progress.positionSeconds >= 5) {
      final matched = detail.allEpisodes.cast<EpisodeItem?>().firstWhere(
            (e) => e?.id == progress.episodeId,
            orElse: () => null,
          );
      final epLabel = matched != null
          ? 'Tập ${matched.episodeNumber}'
          : progress.episodeTitle;
      return 'Tiếp tục · $epLabel (${formatDurationShort(progress.positionSeconds)})';
    }
    return 'Phát ngay';
  }

  String? _primaryTargetEpisodeId(
    TitleDetail detail,
    List<EpisodeItem> fallbackEpisodes,
  ) {
    final progress = _viewModel.latestProgress;
    if (progress != null &&
        !progress.completed &&
        progress.positionSeconds >= 5) {
      return progress.episodeId;
    }
    if (fallbackEpisodes.isNotEmpty) {
      return fallbackEpisodes.first.id;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      body: ListenableBuilder(
        listenable: _viewModel,
        builder: (context, _) {
          final Widget body;
          if (_viewModel.isLoading && _viewModel.detail == null) {
            body = const _TitleDetailLoadingSkeleton(
              key: ValueKey('detail-loading'),
            );
          } else if (_viewModel.isBlockedByKidsMode) {
            body = Scaffold(
              key: const ValueKey('detail-kids-blocked'),
              appBar: AppBar(
                leading: !Navigator.of(context).canPop()
                    ? IconButton(
                        tooltip: 'Trang chủ',
                        onPressed: () => context.go('/'),
                        icon: const Icon(Icons.arrow_back),
                      )
                    : null,
                title: const Text('Chế độ trẻ em'),
              ),
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.child_care_rounded,
                        size: 52,
                        color: colorScheme.primary,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'Nội dung này không phù hợp với Chế độ trẻ em.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: () {
                          if (context.canPop()) {
                            context.pop();
                          } else {
                            context.go('/');
                          }
                        },
                        child: const Text('Quay lại'),
                      ),
                    ],
                  ),
                ),
              ),
            );
          } else if (_viewModel.errorMessage != null &&
              _viewModel.detail == null) {
            body = Scaffold(
              key: const ValueKey('detail-error'),
              appBar: AppBar(
                leading: !Navigator.of(context).canPop()
                    ? IconButton(
                        tooltip: 'Trang chủ',
                        onPressed: () => context.go('/'),
                        icon: const Icon(Icons.arrow_back),
                      )
                    : null,
                title: const Text('Chi tiết phim'),
              ),
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        size: 44,
                        color: AppTheme.textSecondary,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _viewModel.errorMessage!,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: _viewModel.load,
                        child: const Text('Thử lại'),
                      ),
                    ],
                  ),
                ),
              ),
            );
          } else if (_viewModel.detail == null) {
            body = const SizedBox.shrink(key: ValueKey('detail-empty'));
          } else {
            final detail = _viewModel.detail!;
            final seasons = detail.seasons;
            final episodesToShow = seasons.isNotEmpty
                ? seasons[_viewModel.selectedSeasonIndex].episodes
                : detail.allEpisodes;

            final primaryEpisodeId =
                _primaryTargetEpisodeId(detail, episodesToShow);
            final onPlayPrimary = primaryEpisodeId == null
                ? null
                : () async {
                    await context.push(
                      buildWatchRoute(detail.slug, episodeId: primaryEpisodeId),
                    );
                    if (mounted) {
                      _viewModel.refreshProgress();
                    }
                  };

            final isDesktop = MediaQuery.sizeOf(context).width >= 840;
            final backdropUrl = detail.backdropUrl ?? detail.posterUrl;
            final hasTrailer =
                detail.trailerUrl != null && detail.trailerUrl!.isNotEmpty;

            final actionButtons = <Widget>[
              if (onPlayPrimary != null) ...[
                FilledButton.icon(
                  onPressed: onPlayPrimary,
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: Text(_primaryButtonLabel(detail)),
                ),
                const SizedBox(height: 10),
              ],
              OutlinedButton.icon(
                onPressed: _handleToggleWatchlist,
                icon: Icon(
                  _viewModel.isInWatchlist
                      ? Icons.bookmark
                      : Icons.bookmark_border,
                  color: _viewModel.isInWatchlist ? colorScheme.primary : null,
                ),
                label: Text(
                  _viewModel.isInWatchlist
                      ? 'Đã lưu danh sách'
                      : 'Lưu danh sách',
                ),
              ),
              if (hasTrailer) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () => _openTrailer(detail.trailerUrl!),
                  icon: const Icon(Icons.ondemand_video),
                  label: const Text('Xem trailer'),
                ),
              ],
              if (widget.commercialRepository != null &&
                  _viewModel.supportsReminder) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _viewModel.isUpdatingReminder
                      ? null
                      : _handleToggleReminder,
                  icon: Icon(
                    _viewModel.hasReminder
                        ? Icons.notifications_active
                        : Icons.notifications_none_outlined,
                    color: _viewModel.hasReminder ? colorScheme.primary : null,
                  ),
                  label: Text(
                    _viewModel.hasReminder
                        ? 'Đã bật nhắc lịch'
                        : 'Nhắc lịch công chiếu',
                  ),
                ),
              ],
              if (_viewModel.rentalStatus != null) ...[
                const SizedBox(height: 10),
                if (_viewModel.rentalStatus!.rented)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.primary.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: colorScheme.primary.withValues(alpha: 0.5),
                      ),
                    ),
                    child: Text(
                      _viewModel.rentalStatus!.expiresAt != null
                          ? 'Đã thuê phim · Còn hạn đến ${_formatViDateTime(_viewModel.rentalStatus!.expiresAt!)}'
                          : 'Đã thuê phim (Đang hiệu lực)',
                      style: TextStyle(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                  )
                else
                  FilledButton.tonalIcon(
                    onPressed: _viewModel.isRentingTitle
                        ? null
                        : () => _handleRentTitle(detail),
                    icon: const Icon(Icons.shopping_bag_outlined, size: 18),
                    label: Text(
                      'Thuê phim lẻ (${formatCurrencyVnd(_viewModel.rentalStatus!.priceVnd)} / ${_viewModel.rentalStatus!.rentalHours}h)',
                    ),
                  ),
              ],
              if (widget.commercialRepository != null) ...[
                const SizedBox(height: 10),
                TextButton.icon(
                  onPressed: () => _openReportDialog(detail),
                  icon: const Icon(Icons.flag_outlined, size: 18),
                  label: const Text('Báo cáo nội dung'),
                ),
              ],
            ];

            final episodesContent = ValueListenableBuilder<
                Map<String, ActiveDownloadTask>>(
              valueListenable: _viewModel.activeDownloads,
              builder: (context, activeMap, _) {
                final isSingleMovie = detail.type == TitleType.movie &&
                    episodesToShow.length <= 1;
                final downloadableEpisodes = episodesToShow
                    .where((e) => e.supportsDownload)
                    .toList(growable: false);
                return _EpisodesBlock(
                  seasons: seasons,
                  selectedSeasonIndex: _viewModel.selectedSeasonIndex,
                  episodes: episodesToShow,
                  isSingleMovie: isSingleMovie,
                  singleMovieDurationFallback:
                      _resolveSingleMovieDurationFallback(detail),
                  isUpcoming: detail.isUpcoming,
                  downloadedEpisodeIds: _viewModel.downloadedEpisodeIds,
                  activeDownloads: activeMap,
                  downloadProgressByEpisode:
                      _viewModel.downloadProgressByEpisode,
                  activeProgressEpisodeId: _viewModel.latestProgress?.episodeId,
                  showFreeTierNotice: detail.type == TitleType.series &&
                      !_viewModel.hasUnlimitedEpisodesAccess &&
                      episodesToShow.any(
                        (e) => e.episodeNumber > _viewModel.freeEpisodeLimit,
                      ),
                  freeEpisodeLimit: _viewModel.freeEpisodeLimit,
                  unlockCostCoins: _viewModel.episodeUnlockCostCoins,
                  isEpisodeLocked: _viewModel.isEpisodeLocked,
                  isEpisodeUnlockedByCoins: _viewModel.isEpisodeUnlockedByCoins,
                  onOpenRewards: () async {
                    await context.push('/rewards');
                    if (mounted) {
                      _viewModel.refreshUnlocksAndPlan();
                    }
                  },
                  onOpenPlans: () async {
                    await context.push('/plans');
                    if (mounted) {
                      _viewModel.refreshUnlocksAndPlan();
                    }
                  },
                  rangeSize: _episodeRangeSize,
                  selectedRangeIndex: _selectedEpisodeRangeIndex,
                  filterQuery: _episodeFilter,
                  showAllFiltered: _showAllFilteredEpisodes,
                  filterController: _episodeFilterController,
                  onSelectRange: (idx) {
                    setState(() => _selectedEpisodeRangeIndex = idx);
                  },
                  onFilterChanged: (value) {
                    setState(() {
                      _episodeFilter = value;
                      _showAllFilteredEpisodes = false;
                    });
                  },
                  onToggleShowAllFiltered: () {
                    setState(
                      () => _showAllFilteredEpisodes =
                          !_showAllFilteredEpisodes,
                    );
                  },
                  onSelectSeason: (index) {
                    final hadLocalFilter = _selectedEpisodeRangeIndex != 0 ||
                        _episodeFilter.isNotEmpty ||
                        _showAllFilteredEpisodes;
                    _episodeFilterController.clear();
                    _selectedEpisodeRangeIndex = 0;
                    _episodeFilter = '';
                    _showAllFilteredEpisodes = false;
                    if (index != _viewModel.selectedSeasonIndex) {
                      _viewModel.selectSeason(index);
                    } else if (hadLocalFilter) {
                      setState(() {});
                    }
                  },
                  onWatchEpisode: (ep) async {
                    await context.push(
                      buildWatchRoute(detail.slug, episodeId: ep.id),
                    );
                    if (mounted) {
                      _viewModel.refreshProgress();
                    }
                  },
                  onDownloadEpisode: _handleDownload,
                  onCancelDownload: _viewModel.cancelDownload,
                  onBatchDownload:
                      !PlatformInfo.isWeb && downloadableEpisodes.length > 1
                          ? () => _handleBatchDownload(
                                downloadableEpisodes,
                                isSingleMovie: detail.type == TitleType.movie &&
                                    episodesToShow.length <= 1,
                              )
                          : null,
                );
              },
            );

            final relatedTitles = _viewModel.relatedTitles;
            final reviewsContent = _ReviewsSection(
              viewModel: _viewModel,
              defaultAuthorName: _defaultAuthorName(),
            );

            final allRelatedLandscape = relatedTitles.isNotEmpty &&
                relatedTitles.every((t) => t.isLandscapePoster);

            final reviewsSection = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.rate_review_outlined,
                      size: 20,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Bình luận & Đánh giá (${_viewModel.reviewsResponse?.total ?? 0})',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                reviewsContent,
              ],
            );

            final relatedHeader = Row(
              children: [
                Icon(
                  Icons.movie_filter_outlined,
                  size: 20,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Phim tương tự & Đề xuất (${relatedTitles.length})',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
              ],
            );

            final relatedGridDelegate = allRelatedLandscape
                ? SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 280,
                    mainAxisSpacing: 16,
                    crossAxisSpacing: 16,
                    childAspectRatio:
                        MediaQuery.sizeOf(context).width < 520 ? 1.0 : 1.15,
                  )
                : const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 185,
                    mainAxisSpacing: 16,
                    crossAxisSpacing: 16,
                    childAspectRatio: 0.52,
                  );

            body = LayoutBuilder(
              key: const ValueKey('detail-content'),
              builder: (context, constraints) {
                final baseHorizontal = isDesktop ? 24.0 : 16.0;
                final contentSidePadding = baseHorizontal +
                    (constraints.maxWidth.isFinite &&
                            constraints.maxWidth > 1160
                        ? (constraints.maxWidth - 1160) / 2
                        : 0.0);

                return CustomScrollView(
                  controller: _scrollController,
                  slivers: [
                    SliverAppBar(
                      pinned: true,
                      expandedHeight: isDesktop ? 320 : 220,
                      backgroundColor: themeColors.background,
                      surfaceTintColor: Colors.transparent,
                      title: ValueListenableBuilder<bool>(
                        valueListenable: _showCollapsedTitle,
                        builder: (context, showTitle, _) => AnimatedSwitcher(
                          duration: AppMotion.duration(context, AppMotion.fast),
                          child: showTitle
                              ? Align(
                                  key: ValueKey('collapsed-${detail.slug}'),
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    detail.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(
                                          fontWeight: FontWeight.w700,
                                          color: AppTheme.textPrimary,
                                        ),
                                  ),
                                )
                              : const SizedBox.shrink(
                                  key: ValueKey('collapsed-empty'),
                                ),
                        ),
                      ),
                      leading: Padding(
                        padding: const EdgeInsets.all(8),
                        child: CircleAvatar(
                          backgroundColor: Colors.black.withValues(alpha: 0.52),
                          child: IconButton(
                            tooltip: 'Quay lại',
                            onPressed: () {
                              if (context.canPop()) {
                                context.pop();
                              } else {
                                context.go('/');
                              }
                            },
                            icon: const Icon(
                              Icons.arrow_back,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                        ),
                      ),
                      actions: [
                        Padding(
                          padding: const EdgeInsets.only(right: 12),
                          child: CircleAvatar(
                            backgroundColor:
                                Colors.black.withValues(alpha: 0.52),
                            child: IconButton(
                              tooltip: 'Chia sẻ',
                              onPressed: () => _handleShare(detail),
                              icon: const Icon(
                                Icons.share_outlined,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                          ),
                        ),
                      ],
                      flexibleSpace: FlexibleSpaceBar(
                        background: _BackdropBanner(
                          imageUrl: backdropUrl,
                          apiBaseUrl: widget.authSession.apiBaseUrl,
                          height: isDesktop ? 320 : 220,
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1160),
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              baseHorizontal,
                              8,
                              baseHorizontal,
                              isDesktop ? 32 : 28,
                            ),
                            child: isDesktop
                                ? Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          SizedBox(
                                            width: detail.isLandscapePoster
                                                ? 280
                                                : 240,
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                _PosterCard(
                                                  posterUrl: detail.posterUrl,
                                                  apiBaseUrl: widget
                                                      .authSession.apiBaseUrl,
                                                  aspectRatio:
                                                      detail.isLandscapePoster
                                                          ? 16 / 9
                                                          : 2 / 3,
                                                ),
                                                const SizedBox(height: 16),
                                                ...actionButtons,
                                              ],
                                            ),
                                          ),
                                          const SizedBox(width: 28),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                _MetadataSection(
                                                  detail: detail,
                                                  onSearchRoute: (route) =>
                                                      context.go(route),
                                                  onOpenPerson: (name) =>
                                                      context.push(
                                                    buildPersonRoute(name),
                                                  ),
                                                  showReminderButton: widget
                                                          .commercialRepository !=
                                                      null,
                                                  hasReminder:
                                                      _viewModel.hasReminder,
                                                  isUpdatingReminder: _viewModel
                                                      .isUpdatingReminder,
                                                  onToggleReminder:
                                                      _handleToggleReminder,
                                                ),
                                                if (detail.relatedSeasons
                                                        .length >=
                                                    2) ...[
                                                  const SizedBox(height: 20),
                                                  _RelatedSeasonsBar(
                                                    seasons:
                                                        detail.relatedSeasons,
                                                    currentSlug: detail.slug,
                                                    onSelectSeason: (slug) =>
                                                        context.push(
                                                      buildTitleRoute(slug),
                                                    ),
                                                  ),
                                                ],
                                                const SizedBox(height: 24),
                                                episodesContent,
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 32),
                                      const Divider(height: 1),
                                      const SizedBox(height: 24),
                                      reviewsSection,
                                    ],
                                  )
                                : Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      _MetadataSection(
                                        detail: detail,
                                        onSearchRoute: (route) =>
                                            context.go(route),
                                        onOpenPerson: (name) => context.push(
                                          buildPersonRoute(name),
                                        ),
                                        showReminderButton:
                                            widget.commercialRepository != null,
                                        hasReminder: _viewModel.hasReminder,
                                        isUpdatingReminder:
                                            _viewModel.isUpdatingReminder,
                                        onToggleReminder: _handleToggleReminder,
                                      ),
                                      const SizedBox(height: 16),
                                      ...actionButtons,
                                      if (detail.relatedSeasons.length >= 2) ...[
                                        const SizedBox(height: 20),
                                        _RelatedSeasonsBar(
                                          seasons: detail.relatedSeasons,
                                          currentSlug: detail.slug,
                                          onSelectSeason: (slug) =>
                                              context.push(
                                            buildTitleRoute(slug),
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: 24),
                                      episodesContent,
                                      const SizedBox(height: 28),
                                      const Divider(height: 1),
                                      const SizedBox(height: 20),
                                      reviewsSection,
                                    ],
                                  ),
                          ),
                        ),
                      ),
                    ),
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        contentSidePadding,
                        0,
                        contentSidePadding,
                        14,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Divider(height: 1),
                            SizedBox(height: isDesktop ? 24 : 20),
                            relatedHeader,
                          ],
                        ),
                      ),
                    ),
                    if (relatedTitles.isEmpty)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          contentSidePadding,
                          0,
                          contentSidePadding,
                          36,
                        ),
                        sliver: const SliverToBoxAdapter(
                          child: Card(
                            child: Padding(
                              padding: EdgeInsets.all(20),
                              child: Text(
                                'Chưa có phim tương tự được đề xuất.',
                                style: TextStyle(color: AppTheme.textSecondary),
                              ),
                            ),
                          ),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          contentSidePadding,
                          0,
                          contentSidePadding,
                          36,
                        ),
                        sliver: SliverGrid(
                          gridDelegate: relatedGridDelegate,
                          delegate: SliverChildBuilderDelegate(
                            (context, index) {
                              final item = relatedTitles[index];
                              return TitleCard(
                                title: item,
                                width: double.infinity,
                                aspectRatio:
                                    allRelatedLandscape ? 16 / 9 : 2 / 3,
                                onTap: () =>
                                    context.push(buildTitleRoute(item.slug)),
                              );
                            },
                            childCount: relatedTitles.length,
                            addAutomaticKeepAlives: false,
                          ),
                        ),
                      ),
                  ],
                );
              },
            );
          }

          return AppStateSwitcher(child: body);
        },
      ),
    );
  }
}

class _TitleDetailLoadingSkeleton extends StatelessWidget {
  const _TitleDetailLoadingSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final isDesktop = MediaQuery.sizeOf(context).width >= 840;

    return SkeletonPulseScope(
      child: Stack(
        children: [
          ListView(
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              SkeletonBox(
                width: double.infinity,
                height: isDesktop ? 320 : 220,
                borderRadius: 0,
              ),
              const SizedBox(height: 16),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1160),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: isDesktop ? 24 : 16,
                    ),
                    child: isDesktop
                        ? const Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 240,
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    AspectRatio(
                                      aspectRatio: 2 / 3,
                                      child: SkeletonBox(borderRadius: 12),
                                    ),
                                    SizedBox(height: 16),
                                    SkeletonBox(height: 44, borderRadius: 10),
                                    SizedBox(height: 10),
                                    SkeletonBox(height: 44, borderRadius: 10),
                                  ],
                                ),
                              ),
                              SizedBox(width: 28),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    SkeletonBox(
                                      width: 320,
                                      height: 28,
                                      borderRadius: 6,
                                    ),
                                    SizedBox(height: 12),
                                    SkeletonBox(
                                      width: double.infinity,
                                      height: 72,
                                      borderRadius: 8,
                                    ),
                                    SizedBox(height: 24),
                                    SkeletonBox(
                                      width: double.infinity,
                                      height: 64,
                                      borderRadius: 12,
                                    ),
                                    SizedBox(height: 10),
                                    SkeletonBox(
                                      width: double.infinity,
                                      height: 64,
                                      borderRadius: 12,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          )
                        : const Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SkeletonBox(
                                width: 220,
                                height: 26,
                                borderRadius: 6,
                              ),
                              SizedBox(height: 12),
                              SkeletonBox(
                                width: double.infinity,
                                height: 68,
                                borderRadius: 8,
                              ),
                              SizedBox(height: 16),
                              SkeletonBox(height: 44, borderRadius: 10),
                              SizedBox(height: 10),
                              SkeletonBox(height: 44, borderRadius: 10),
                              SizedBox(height: 24),
                              SkeletonBox(height: 64, borderRadius: 12),
                              SizedBox(height: 10),
                              SkeletonBox(height: 64, borderRadius: 12),
                            ],
                          ),
                  ),
                ),
              ),
            ],
          ),
          Positioned(
            top: 0,
            left: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: CircleAvatar(
                  backgroundColor: Colors.black.withValues(alpha: 0.52),
                  child: IconButton(
                    tooltip: 'Quay lại',
                    onPressed: () {
                      final router = GoRouter.maybeOf(context);
                      if (router != null) {
                        if (router.canPop()) {
                          router.pop();
                        } else {
                          router.go('/');
                        }
                      } else {
                        Navigator.of(context).maybePop();
                      }
                    },
                    icon: const Icon(
                      Icons.arrow_back,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
