import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:go_router/go_router.dart';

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
import '../../app_router.dart';
import '../../core/app_brand_logo.dart';
import '../../core/app_motion.dart';
import '../../core/app_shell.dart';
import '../../core/app_theme.dart';
import '../../core/fade_in_network_image.dart';
import '../../core/proxied_image_url.dart';
import '../../core/skeleton_box.dart';
import '../../core/title_card.dart';
import '../../core/trailer_player_dialog.dart';
import '../../core/tv_focus_utils.dart';
import '../../core/user_error_formatter.dart';
import '../../core/vi_text_matcher.dart';
import 'home_taste_picker.dart';
import 'home_view_model.dart';

part 'home_continue_watching.dart';
part 'home_floating_header.dart';
part 'home_hero_carousel.dart';
part 'home_rails.dart';
part 'home_surprise_me_sheet.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.catalogRepository,
    required this.authSession,
    this.playbackRepository,
    this.profileRepository,
    this.settingsRepository,
    this.commercialRepository,
    this.coinRepository,
    this.userSyncRepository,
    this.activityBus,
    this.homeRetapSignal,
  });

  final CatalogRepository catalogRepository;
  final AuthSessionPort authSession;
  final PlaybackRepository? playbackRepository;
  final ProfileRepository? profileRepository;
  final SettingsRepository? settingsRepository;
  final CommercialRepository? commercialRepository;
  final CoinRepository? coinRepository;
  final UserSyncRepository? userSyncRepository;
  final UserActivityBus? activityBus;
  final ValueListenable<int>? homeRetapSignal;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final HomeViewModel _viewModel;
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<bool> _heroVisible = ValueNotifier<bool>(true);
  final ValueNotifier<bool> _headerScrolled = ValueNotifier<bool>(false);
  final ValueNotifier<String?> _loadingTrailerSlug = ValueNotifier<String?>(null);
  double _heroHeight = 440.0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onHomeScroll);
    widget.homeRetapSignal?.addListener(_handleHomeRetap);
    _viewModel = HomeViewModel(
      catalogRepository: widget.catalogRepository,
      authSession: widget.authSession,
      playbackRepository: widget.playbackRepository,
      profileRepository: widget.profileRepository,
      settingsRepository: widget.settingsRepository,
      commercialRepository: widget.commercialRepository,
      coinRepository: widget.coinRepository,
      userSyncRepository: widget.userSyncRepository,
      activityBus: widget.activityBus,
    )..load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final host = context.findAncestorWidgetOfExactType<GlobalOverlayHost>();
    final resolvedSettings = widget.settingsRepository ??
        host?.settingsRepository ??
        host?.dependencies?.settingsRepository;
    _viewModel.attachSettingsRepository(resolvedSettings);
    final nextHeroHeight = _resolveHeroHeight(MediaQuery.sizeOf(context).width);
    if (_heroHeight != nextHeroHeight) {
      _heroHeight = nextHeroHeight;
      if (_scrollController.hasClients) {
        final visible = _scrollController.offset < _heroHeight;
        if (_heroVisible.value != visible) {
          _heroVisible.value = visible;
        }
      }
    }
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.homeRetapSignal != widget.homeRetapSignal) {
      oldWidget.homeRetapSignal?.removeListener(_handleHomeRetap);
      widget.homeRetapSignal?.addListener(_handleHomeRetap);
    }
    if (oldWidget.settingsRepository != widget.settingsRepository) {
      final host = context.findAncestorWidgetOfExactType<GlobalOverlayHost>();
      _viewModel.attachSettingsRepository(
        widget.settingsRepository ??
            host?.settingsRepository ??
            host?.dependencies?.settingsRepository,
      );
    }
  }

  void _handleHomeRetap() {
    if (!mounted) return;
    if (_scrollController.hasClients && _scrollController.offset > 8) {
      if (MediaQuery.disableAnimationsOf(context)) {
        _scrollController.jumpTo(0);
      } else {
        _scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 360),
          curve: Curves.easeOutCubic,
        );
      }
    } else {
      _viewModel.load(forceRefresh: true);
    }
  }

  void _onHomeScroll() {
    if (!mounted || !_scrollController.hasClients) return;
    final visible = _scrollController.offset < _heroHeight;
    if (_heroVisible.value != visible) {
      _heroVisible.value = visible;
    }
    final scrolled = _scrollController.offset > 36;
    if (_headerScrolled.value != scrolled) {
      _headerScrolled.value = scrolled;
    }
  }

  @override
  void dispose() {
    widget.homeRetapSignal?.removeListener(_handleHomeRetap);
    _scrollController.removeListener(_onHomeScroll);
    _scrollController.dispose();
    _heroVisible.dispose();
    _headerScrolled.dispose();
    _loadingTrailerSlug.dispose();
    _viewModel.dispose();
    super.dispose();
  }

  Future<void> _handleOpenHeroTrailer(TitleSummary title) async {
    if (!mounted || _loadingTrailerSlug.value == title.slug) return;
    if (title is TitleDetail &&
        title.trailerUrl != null &&
        title.trailerUrl!.trim().isNotEmpty) {
      await showInlineTrailerDialog(
        context,
        trailerUrl: title.trailerUrl!.trim(),
        title: title.title,
        apiBaseUrl: widget.authSession.apiBaseUrl,
      );
      return;
    }

    _loadingTrailerSlug.value = title.slug;
    try {
      final trailerUrl = await _viewModel.resolveHeroTrailerUrl(title.slug);
      if (!mounted) return;
      if (trailerUrl != null && trailerUrl.isNotEmpty) {
        await showInlineTrailerDialog(
          context,
          trailerUrl: trailerUrl,
          title: title.title,
          apiBaseUrl: widget.authSession.apiBaseUrl,
        );
      } else {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Phim này chưa có trailer'),
            ),
          );
      }
    } finally {
      if (mounted && _loadingTrailerSlug.value == title.slug) {
        _loadingTrailerSlug.value = null;
      }
    }
  }

  void _handleDismissContinueWatching(ContinueWatchingItem item) {
    _viewModel.scheduleDismissContinueWatching(item);
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 4),
          content: Text('Đã xóa "${item.displayTitle}" khỏi Tiếp tục xem.'),
          action: SnackBarAction(
            label: 'Hoàn tác',
            onPressed: () =>
                _viewModel.undoDismissContinueWatching(item.episodeId),
          ),
        ),
      );
  }

  Future<void> _handleMarkContinueWatchingCompleted(
    ContinueWatchingItem item,
  ) async {
    await _viewModel.markEpisodeCompleted(item);
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('Đã đánh dấu "${item.displayTitle}" đã xem xong.'),
        ),
      );
  }

  Future<void> _openSurpriseMeSheet() async {
    final result =
        await showAppAdaptiveSheet<({TitleSummary title, bool watchNow})>(
      context: context,
      desktopWidth: 440,
      builder: (sheetContext) => _SurpriseMeSheet(
        apiBaseUrl: widget.authSession.apiBaseUrl,
        pickRandomTitle: _viewModel.pickRandomTitle,
        onSelectTitle: (title, {required bool watchNow}) {
          Navigator.of(sheetContext).pop((title: title, watchNow: watchNow));
        },
      ),
    );
    if (result == null || !mounted) return;
    final route = result.watchNow && !result.title.isUpcoming
        ? buildWatchRoute(result.title.slug)
        : buildTitleRoute(result.title.slug);
    await context.push(route);
  }

  String _resolveRailSeeAllRoute(String railKey) {
    switch (railKey) {
      case 'upcoming':
        return '/schedule?tab=upcoming';
      case 'movies':
        return '/search?type=movie';
      case 'series':
        return '/search?type=series';
      case 'theaters':
      case 'vietnam':
      case 'international':
      case 'ultra-hd':
      case 'china':
      case 'asia':
      case 'animation':
      case 'tv-shows':
      case 'ai':
      case 'indie':
      case 'archive':
        return '/search?category=$railKey';
      default:
        return '/search';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          ListenableBuilder(
            listenable: _viewModel,
            builder: (context, _) {
              final Widget body;
              if (_viewModel.isLoading && _viewModel.catalog == null) {
                body = const _HomeLoadingSkeleton(
                  key: ValueKey('home-loading'),
                );
              } else if (_viewModel.errorMessage != null &&
                  _viewModel.catalog == null) {
                body = Center(
                  key: const ValueKey('home-error'),
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.cloud_off,
                          size: 48,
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
                );
              } else if (_viewModel.catalog == null) {
                body = const SizedBox.shrink(key: ValueKey('home-empty'));
              } else {
                final catalog = _viewModel.catalog!;
                final heroItems = _viewModel.heroItems;
                final extraRails = _viewModel.extraRails;
                final visibleExtraRails = _viewModel.visibleExtraRails;

                body = RefreshIndicator(
                  key: const ValueKey('home-content'),
                  onRefresh: () => _viewModel.load(forceRefresh: true),
                  child: CustomScrollView(
                    controller: _scrollController,
                    scrollCacheExtent: const ScrollCacheExtent.pixels(360),
                    slivers: [
                      if (heroItems.isNotEmpty)
                        SliverToBoxAdapter(
                          child: RepaintBoundary(
                            child: _HeroCarousel(
                              items: heroItems,
                              isVisible: _heroVisible,
                              scrollController: _scrollController,
                              watchlistVersion: _viewModel.watchlistVersion,
                              loadingTrailerSlug: _loadingTrailerSlug,
                              isSaved: _viewModel.isInWatchlist,
                              onToggleSave: _viewModel.toggleWatchlist,
                              onPlayNow: (title) {
                                context.push(
                                  title.isUpcoming
                                      ? buildTitleRoute(title.slug)
                                      : buildWatchRoute(title.slug),
                                );
                              },
                              onOpenTrailer: _handleOpenHeroTrailer,
                              onOpenDetail: (title) {
                                context.push(buildTitleRoute(title.slug));
                              },
                            ),
                          ),
                        )
                      else
                        const SliverToBoxAdapter(child: SizedBox(height: 76)),
                      SliverToBoxAdapter(
                        child: RepaintBoundary(
                          child: ValueListenableBuilder<int>(
                            valueListenable: _viewModel.continueWatchingVersion,
                            builder: (context, _, _) {
                              if (_viewModel.continueWatching.isEmpty) {
                                return const SizedBox.shrink();
                              }
                              return _ContinueWatchingSection(
                                items: _viewModel.continueWatching,
                                onTapItem: (item) {
                                  context.push(
                                    buildWatchRoute(
                                      item.titleSlug,
                                      episodeId: item.episodeId,
                                    ),
                                  );
                                },
                                onDismissItem: _handleDismissContinueWatching,
                                onMarkCompleted:
                                    _handleMarkContinueWatchingCompleted,
                                onOpenDetail: (item) {
                                  context.push(buildTitleRoute(item.titleSlug));
                                },
                              );
                            },
                          ),
                        ),
                      ),
                      if (_viewModel.shouldShowTastePicker)
                        SliverToBoxAdapter(
                          child: RepaintBoundary(
                            child: HomeTastePicker(
                              initialGenres: _viewModel.currentTasteGenres,
                              isKidsMode: _viewModel.isKidsMode,
                              isSaving: _viewModel.isSavingTasteGenres,
                              onSaveGenres: _viewModel.saveTasteGenres,
                              onDismiss: _viewModel.dismissTastePicker,
                            ),
                          ),
                        ),
                      if (_viewModel.recommendedTitles.isNotEmpty)
                        SliverToBoxAdapter(
                          child: RepaintBoundary(
                            child: _TitleListRailSection(
                              title: _viewModel
                                      .recommendationReasonGenres.isNotEmpty
                                  ? 'Dành cho bạn · ${_viewModel.recommendationReasonGenres.take(2).map(HomeTastePicker.labelForSlug).join(', ')}'
                                  : 'Dành cho bạn',
                              items: _viewModel.recommendedTitles,
                              isLandscape: _viewModel
                                      .recommendedTitles.isNotEmpty &&
                                  _viewModel.recommendedTitles
                                      .every((t) => t.isLandscapePoster),
                              seeAllLabel: 'Chỉnh sửa gu phim',
                              onSeeAll: _viewModel.canEditTasteGenres
                                  ? _viewModel.openTasteEditor
                                  : null,
                              onTapTitle: (title) {
                                context.push(buildTitleRoute(title.slug));
                              },
                            ),
                          ),
                        ),
                      if (catalog.genres.isNotEmpty)
                        SliverToBoxAdapter(
                          child: RepaintBoundary(
                            child: _GenreCategorySection(
                              genres: catalog.genres,
                              isKidsMode: _viewModel.isKidsMode,
                              onSelectGenre: (genre) {
                                context.go(
                                  '/search?genre=${Uri.encodeQueryComponent(genre.slug)}',
                                );
                              },
                            ),
                          ),
                        ),
                      SliverToBoxAdapter(
                        child: RepaintBoundary(
                          child: ValueListenableBuilder<int>(
                            valueListenable: _viewModel.latestSectionVersion,
                            builder: (context, _, _) => _LatestHighlightSection(
                              selectedCategory:
                                  _viewModel.selectedLatestCategory,
                              items: _viewModel.latestTitles,
                              isLoading: _viewModel.isLoadingLatest,
                              errorMessage: _viewModel.latestErrorMessage,
                              onSelectCategory: _viewModel.selectLatestCategory,
                              onRetry: _viewModel.reloadLatestTitles,
                              onTapTitle: (title) {
                                context.push(buildTitleRoute(title.slug));
                              },
                              onSeeAll: () {
                                if (_viewModel.selectedLatestCategory ==
                                    'top-rated') {
                                  context.go(
                                    '/search?category=top-rated&sort=rating',
                                  );
                                } else {
                                  context.go(
                                    '/search?category=${Uri.encodeQueryComponent(_viewModel.selectedLatestCategory)}',
                                  );
                                }
                              },
                            ),
                          ),
                        ),
                      ),
                      if (extraRails.isNotEmpty)
                        SliverToBoxAdapter(
                          child: RepaintBoundary(
                            child: _MoodQuickFilterBar(
                              selectedMood: _viewModel.selectedMoodFilter,
                              hasMatches: visibleExtraRails.isNotEmpty,
                              onSelectMood: _viewModel.selectMoodFilter,
                            ),
                          ),
                        ),
                      if (visibleExtraRails.isNotEmpty)
                        SliverVariedExtentList.builder(
                          itemExtentBuilder: (index, _) {
                            final rail = visibleExtraRails[index];
                            final isLandscape = rail.isLandscapeRail ||
                                (rail.cardAspect == null &&
                                    rail.items.isNotEmpty &&
                                    rail.items
                                        .every((t) => t.isLandscapePoster));
                            final textExtra = _portraitTextScaleExtra(context);
                            return isLandscape
                                ? (260.0 + textExtra)
                                : (358.0 + textExtra);
                          },
                          addAutomaticKeepAlives: false,
                          addRepaintBoundaries: false,
                          itemCount: visibleExtraRails.length,
                          itemBuilder: (context, index) {
                            final rail = visibleExtraRails[index];
                            final isLandscape = rail.isLandscapeRail ||
                                (rail.cardAspect == null &&
                                    rail.items.isNotEmpty &&
                                    rail.items
                                        .every((t) => t.isLandscapePoster));
                            return RepaintBoundary(
                              key: ValueKey('rail-${rail.key}'),
                              child: _TitleListRailSection(
                                title: rail.title,
                                items: rail.items,
                                isLandscape: isLandscape,
                                seeAllLabel: rail.key == 'upcoming'
                                    ? 'Xem lịch công chiếu'
                                    : 'Xem tất cả',
                                onTapTitle: (title) {
                                  context.push(buildTitleRoute(title.slug));
                                },
                                onSeeAll: () => navigateAppRoute(
                                  context,
                                  _resolveRailSeeAllRoute(rail.key),
                                ),
                              ),
                            );
                          },
                        ),
                      const SliverPadding(padding: EdgeInsets.only(bottom: 36)),
                    ],
                  ),
                );
              }

              return AppStateSwitcher(
                slideOffsetY: 0.0,
                child: body,
              );
            },
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: RepaintBoundary(
              child: ListenableBuilder(
                listenable: _viewModel.headerStateVersion,
                builder: (context, _) => _FloatingHomeHeader(
                  headerScrolledListenable: _headerScrolled,
                  isKidsMode: _viewModel.isKidsMode,
                  isSignedIn: _viewModel.isSignedIn,
                  isRefreshing: _viewModel.isRefreshing,
                  unreadNotificationsCount: _viewModel.unreadNotificationsCount,
                  coinBalance: _viewModel.coinBalance,
                  showRewardsPill: widget.coinRepository != null,
                  onTapRewards: () async {
                    await context.push('/rewards');
                    if (mounted) {
                      _viewModel.refreshCoinBalance();
                    }
                  },
                  onTapBrand: _handleHomeRetap,
                  onTapKidsBadge: () => context.go('/account'),
                  onOpenAccount: () => context.go('/account'),
                  onOpenSurpriseMe: _openSurpriseMeSheet,
                  onOpenSchedule: () => context.push('/schedule'),
                  onOpenNotifications: () async {
                    await context.push('/notifications');
                    if (mounted) {
                      _viewModel.refreshUnreadNotifications();
                    }
                  },
                  onSearch: () => context.go('/search'),
                  onRefresh: () => _viewModel.load(forceRefresh: true),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HomeLoadingSkeleton extends StatelessWidget {
  const _HomeLoadingSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final heroHeight = _resolveHeroHeight(width);

    return SkeletonPulseScope(
      child: ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          SkeletonBox(
            width: double.infinity,
            height: heroHeight,
            borderRadius: 0,
          ),
          const SizedBox(height: 20),
          for (var r = 0; r < 2; r++) ...[
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: SkeletonBox(width: 180, height: 18, borderRadius: 6),
              ),
            ),
            SizedBox(
              height: 280,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                scrollDirection: Axis.horizontal,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: 8,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (_, _) => const TitleCardSkeleton(),
              ),
            ),
            const SizedBox(height: 16),
          ],
        ],
      ),
    );
  }
}

double _portraitTextScaleExtra(BuildContext context) {
  final scaler = MediaQuery.textScalerOf(context);
  final titleExtra = math.max(0.0, scaler.scale(14.0) - 14.0) * 1.25 * 2;
  final subtitleExtra = math.max(0.0, scaler.scale(12.0) - 12.0) * 1.35;
  return titleExtra + subtitleExtra;
}

class _RailScrollState {
  final ScrollController controller = ScrollController();
  final ValueNotifier<bool> canScrollPrev = ValueNotifier<bool>(false);
  final ValueNotifier<bool> canScrollNext = ValueNotifier<bool>(false);

  void attach() {
    controller.addListener(update);
    WidgetsBinding.instance.addPostFrameCallback((_) => update());
  }

  void update() {
    if (!controller.hasClients) return;
    final pos = controller.position;
    if (!pos.hasContentDimensions) return;
    final prev = pos.pixels > 1.0;
    final next = pos.pixels < pos.maxScrollExtent - 1.0;
    if (canScrollPrev.value != prev) canScrollPrev.value = prev;
    if (canScrollNext.value != next) canScrollNext.value = next;
  }

  void scrollBy(double delta) {
    if (!controller.hasClients) return;
    final pos = controller.position;
    final target = (controller.offset + delta).clamp(0.0, pos.maxScrollExtent);
    controller.animateTo(
      target,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  void dispose() {
    controller.removeListener(update);
    controller.dispose();
    canScrollPrev.dispose();
    canScrollNext.dispose();
  }
}

double _resolveHeroHeight(double width) {
  if (width >= 1000) return 440.0;
  if (width >= 720) return 360.0;
  return 300.0;
}
