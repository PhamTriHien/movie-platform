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
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../app_router.dart';
import '../../core/app_brand_logo.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/fade_in_network_image.dart';
import '../../core/proxied_image_url.dart';
import '../../core/skeleton_box.dart';
import '../../core/title_card.dart';
import '../../core/tv_focus_utils.dart';
import '../../core/user_error_formatter.dart';
import '../../core/vi_text_matcher.dart';
import 'home_view_model.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.catalogRepository,
    required this.authSession,
    this.profileRepository,
    this.commercialRepository,
    this.coinRepository,
    this.userSyncRepository,
    this.activityBus,
    this.homeRetapSignal,
  });

  final CatalogRepository catalogRepository;
  final AuthSessionPort authSession;
  final ProfileRepository? profileRepository;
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
  double _heroHeight = 440.0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onHomeScroll);
    widget.homeRetapSignal?.addListener(_handleHomeRetap);
    _viewModel = HomeViewModel(
      catalogRepository: widget.catalogRepository,
      authSession: widget.authSession,
      profileRepository: widget.profileRepository,
      commercialRepository: widget.commercialRepository,
      coinRepository: widget.coinRepository,
      userSyncRepository: widget.userSyncRepository,
      activityBus: widget.activityBus,
    )..load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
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
    _viewModel.dispose();
    super.dispose();
  }

  Future<void> _openSurpriseMeSheet() async {
    final result = await showAppAdaptiveSheet<({TitleSummary title, bool watchNow})>(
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
    if (mounted) {
      _viewModel.refreshContinueWatching();
    }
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
                              isSaved: _viewModel.isInWatchlist,
                              onToggleSave: _viewModel.toggleWatchlist,
                              onPlayNow: (title) async {
                                await context.push(buildWatchRoute(title.slug));
                                if (mounted) {
                                  _viewModel.refreshContinueWatching();
                                }
                              },
                              onOpenDetail: (title) async {
                                await context.push(buildTitleRoute(title.slug));
                                if (mounted) {
                                  _viewModel.refreshContinueWatching();
                                }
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
                                onTapItem: (item) async {
                                  await context.push(
                                    buildWatchRoute(
                                      item.titleSlug,
                                      episodeId: item.episodeId,
                                    ),
                                  );
                                  if (mounted) {
                                    _viewModel.refreshContinueWatching();
                                  }
                                },
                                onDismissItem: (item) =>
                                    _viewModel.dismissContinueWatching(
                                  item.episodeId,
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                      if (_viewModel.recommendedTitles.isNotEmpty)
                        SliverToBoxAdapter(
                          child: RepaintBoundary(
                            child: _TitleListRailSection(
                              title: _viewModel.recommendationReasonGenres.isNotEmpty
                                  ? 'Dành cho bạn · ${_viewModel.recommendationReasonGenres.take(2).join(', ')}'
                                  : 'Dành cho bạn',
                              items: _viewModel.recommendedTitles,
                              isLandscape: _viewModel
                                      .recommendedTitles.isNotEmpty &&
                                  _viewModel.recommendedTitles
                                      .every((t) => t.isLandscapePoster),
                              onTapTitle: (title) async {
                                await context.push(buildTitleRoute(title.slug));
                                if (mounted) {
                                  _viewModel.refreshContinueWatching();
                                }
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
                              selectedCategory: _viewModel.selectedLatestCategory,
                              items: _viewModel.latestTitles,
                              isLoading: _viewModel.isLoadingLatest,
                              errorMessage: _viewModel.latestErrorMessage,
                              onSelectCategory: _viewModel.selectLatestCategory,
                              onRetry: _viewModel.reloadLatestTitles,
                              onTapTitle: (title) async {
                                await context.push(buildTitleRoute(title.slug));
                                if (mounted) {
                                  _viewModel.refreshContinueWatching();
                                }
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
                        SliverVariedExtentList.builder(
                          itemExtentBuilder: (index, _) {
                            final rail = extraRails[index];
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
                          itemCount: extraRails.length,
                          itemBuilder: (context, index) {
                            final rail = extraRails[index];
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
                                onTapTitle: (title) async {
                                  await context.push(buildTitleRoute(title.slug));
                                  if (mounted) {
                                    _viewModel.refreshContinueWatching();
                                  }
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

class _FloatingHomeHeader extends StatelessWidget {
  const _FloatingHomeHeader({
    required this.headerScrolledListenable,
    required this.isKidsMode,
    required this.isSignedIn,
    this.isRefreshing = false,
    required this.unreadNotificationsCount,
    this.coinBalance,
    this.showRewardsPill = false,
    this.onTapRewards,
    this.onTapBrand,
    required this.onTapKidsBadge,
    required this.onOpenAccount,
    required this.onOpenSurpriseMe,
    required this.onOpenSchedule,
    required this.onOpenNotifications,
    required this.onSearch,
    required this.onRefresh,
  });

  final ValueListenable<bool> headerScrolledListenable;
  final bool isKidsMode;
  final bool isSignedIn;
  final bool isRefreshing;
  final int unreadNotificationsCount;
  final int? coinBalance;
  final bool showRewardsPill;
  final VoidCallback? onTapRewards;
  final VoidCallback? onTapBrand;
  final VoidCallback onTapKidsBadge;
  final VoidCallback onOpenAccount;
  final VoidCallback onOpenSurpriseMe;
  final VoidCallback onOpenSchedule;
  final VoidCallback onOpenNotifications;
  final VoidCallback onSearch;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 520;
    final buttonStyle = IconButton.styleFrom(
      backgroundColor: Colors.black.withValues(alpha: 0.42),
      foregroundColor: AppTheme.textPrimary,
      minimumSize: compact ? const Size(32, 32) : null,
      padding: compact ? const EdgeInsets.all(5) : null,
      tapTargetSize:
          compact ? MaterialTapTargetSize.shrinkWrap : MaterialTapTargetSize.padded,
    );

    return Stack(
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: headerScrolledListenable,
          builder: (context, scrolled, child) => AnimatedContainer(
            duration: AppMotion.duration(context, AppMotion.medium),
            curve: AppMotion.easeOut,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: scrolled
                    ? [
                        AppTheme.background.withValues(alpha: 0.92),
                        AppTheme.background.withValues(alpha: 0.92),
                        AppTheme.background.withValues(alpha: 0.92),
                      ]
                    : [
                        AppTheme.background.withValues(alpha: 0.88),
                        AppTheme.background.withValues(alpha: 0.45),
                        Colors.transparent,
                      ],
              ),
              border: Border(
                bottom: BorderSide(
                  color: scrolled ? AppTheme.borderSubtle : Colors.transparent,
                ),
              ),
            ),
            child: child,
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                compact ? 10 : 16,
                8,
                compact ? 10 : 12,
                12,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: TvFocusable(
                      borderRadius: BorderRadius.circular(10),
                      ensureVisible: false,
                      trackHover: false,
                      semanticLabel: 'Khám phá',
                      onTap: onTapBrand,
                      builder: (_, _, _) => Row(
                        children: [
                          const AppBrandLogo(size: 26, borderRadius: 7),
                          SizedBox(width: compact ? 6 : 8),
                          Expanded(
                            child: Text(
                              'Khám phá',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .titleLarge
                                  ?.copyWith(
                                    fontWeight: FontWeight.w800,
                                    color: AppTheme.textPrimary,
                                    fontSize: compact ? 17 : null,
                                  ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              if (isKidsMode && !compact) ...[
                const SizedBox(width: 10),
                ActionChip(
                  avatar: const Icon(
                    Icons.child_care,
                    size: 16,
                    color: AppTheme.onPrimary,
                  ),
                  label: const Text(
                    'Chế độ trẻ em',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.onPrimary,
                    ),
                  ),
                  backgroundColor: AppTheme.primary,
                  side: BorderSide.none,
                  onPressed: onTapKidsBadge,
                ),
                const SizedBox(width: 8),
              ],
              if (showRewardsPill && onTapRewards != null) ...[
                Material(
                  color: Colors.black.withValues(alpha: 0.48),
                  borderRadius: BorderRadius.circular(999),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: onTapRewards,
                    child: Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: compact ? 7 : 10,
                        vertical: compact ? 5 : 7,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: AppTheme.primary.withValues(alpha: 0.55),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.monetization_on_rounded,
                            size: 15,
                            color: AppTheme.primary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            coinBalance != null ? '$coinBalance Xu' : 'Nhận Xu',
                            style: TextStyle(
                              fontSize: compact ? 11 : 12.5,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.primary,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                SizedBox(width: compact ? 4 : 6),
              ],
              IconButton(
                tooltip: 'Xem ngẫu nhiên',
                onPressed: onOpenSurpriseMe,
                style: buttonStyle,
                icon: Icon(
                  Icons.casino_outlined,
                  size: compact ? 20 : 22,
                ),
              ),
              SizedBox(width: compact ? 4 : 6),
              IconButton(
                tooltip: 'Lịch chiếu & Sắp ra mắt',
                onPressed: onOpenSchedule,
                style: buttonStyle,
                icon: Icon(
                  Icons.calendar_month_outlined,
                  size: compact ? 20 : 22,
                ),
              ),
              SizedBox(width: compact ? 4 : 6),
              IconButton(
                tooltip: 'Thông báo',
                onPressed: onOpenNotifications,
                style: buttonStyle,
                icon: Badge(
                  isLabelVisible: unreadNotificationsCount > 0,
                  label: Text(
                    unreadNotificationsCount > 99
                        ? '99+'
                        : '$unreadNotificationsCount',
                  ),
                  child: Icon(
                    Icons.notifications_outlined,
                    size: compact ? 20 : 22,
                  ),
                ),
              ),
              SizedBox(width: compact ? 4 : 6),
              IconButton(
                tooltip: 'Tìm kiếm',
                onPressed: onSearch,
                style: buttonStyle,
                icon: Icon(Icons.search, size: compact ? 20 : 22),
              ),
              SizedBox(width: compact ? 4 : 6),
              IconButton(
                tooltip: isRefreshing ? 'Đang làm mới...' : 'Làm mới',
                onPressed: isRefreshing ? null : onRefresh,
                style: buttonStyle,
                icon: _SpinningRefreshIcon(
                  spinning: isRefreshing,
                  size: compact ? 20 : 22,
                ),
              ),
              SizedBox(width: compact ? 4 : 6),
              if (isSignedIn)
                IconButton(
                  tooltip: 'Tài khoản',
                  onPressed: onOpenAccount,
                  style: buttonStyle,
                  icon: Icon(
                    Icons.account_circle_outlined,
                    size: compact ? 20 : 22,
                  ),
                )
              else
                Material(
                  color: AppTheme.primary,
                  borderRadius: BorderRadius.circular(999),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: onOpenAccount,
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: compact ? 8 : 12,
                        vertical: compact ? 5 : 7,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.login_rounded,
                            size: 15,
                            color: AppTheme.onPrimary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'Đăng nhập',
                            style: TextStyle(
                              fontSize: compact ? 11 : 12.5,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.onPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
        ),
        if (isRefreshing)
          const Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: LinearProgressIndicator(
              minHeight: 2,
              color: AppTheme.primary,
              backgroundColor: Colors.transparent,
            ),
          ),
      ],
    );
  }
}

class _SpinningRefreshIcon extends StatefulWidget {
  const _SpinningRefreshIcon({
    required this.spinning,
    required this.size,
  });

  final bool spinning;
  final double size;

  @override
  State<_SpinningRefreshIcon> createState() => _SpinningRefreshIconState();
}

class _SpinningRefreshIconState extends State<_SpinningRefreshIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  );

  bool _disableAnimations = false;

  void _syncAnimation() {
    if (widget.spinning && !_disableAnimations) {
      if (!_controller.isAnimating) {
        _controller.repeat();
      }
    } else {
      if (_controller.isAnimating || _controller.value != 0) {
        _controller.stop();
        _controller.reset();
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disableAnimations = MediaQuery.disableAnimationsOf(context);
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant _SpinningRefreshIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.spinning != widget.spinning) {
      _syncAnimation();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RotationTransition(
      turns: _controller,
      child: Icon(Icons.refresh, size: widget.size),
    );
  }
}

class _HomeLoadingSkeleton extends StatelessWidget {
  const _HomeLoadingSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final heroHeight = width >= 1000
        ? 440.0
        : width >= 720
            ? 360.0
            : 300.0;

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
  final scaled = MediaQuery.textScalerOf(context).scale(14.0);
  return math.max(0.0, scaled - 14.0);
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

int _bucketHeroWidth(int px) {
  if (px <= 1280) return 1280;
  if (px <= 1600) return 1600;
  return 1920;
}

class _HeroCarousel extends StatefulWidget {
  const _HeroCarousel({
    required this.items,
    required this.isVisible,
    required this.scrollController,
    required this.watchlistVersion,
    required this.isSaved,
    required this.onToggleSave,
    required this.onPlayNow,
    required this.onOpenDetail,
  });

  final List<TitleSummary> items;
  final ValueListenable<bool> isVisible;
  final ScrollController scrollController;
  final ValueListenable<int> watchlistVersion;
  final bool Function(String titleId) isSaved;
  final ValueChanged<TitleSummary> onToggleSave;
  final ValueChanged<TitleSummary> onPlayNow;
  final ValueChanged<TitleSummary> onOpenDetail;

  @override
  State<_HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<_HeroCarousel> {
  static const Duration _autoSlideDuration = Duration(seconds: 7);

  late final PageController _pageController;
  final ValueNotifier<bool> _hovered = ValueNotifier<bool>(false);
  final ValueNotifier<int> _currentIndexNotifier = ValueNotifier<int>(0);
  Timer? _autoTimer;
  int _currentVirtualPage = 0;
  bool _hasFocus = false;
  bool _tickerEnabled = true;
  bool _initialPrecacheScheduled = false;

  int _realIndex(int virtualPage) {
    final len = widget.items.length;
    if (len == 0) return 0;
    return ((virtualPage % len) + len) % len;
  }

  @override
  void initState() {
    super.initState();
    _currentVirtualPage =
        widget.items.length > 1 ? widget.items.length * 1000 : 0;
    _pageController = PageController(initialPage: _currentVirtualPage);
    widget.isVisible.addListener(_syncAutoTimer);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _syncAutoTimer();
    if (!_initialPrecacheScheduled && widget.items.length > 1) {
      _initialPrecacheScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _precacheNextSlide(_currentIndexNotifier.value);
      });
    }
  }

  @override
  void didUpdateWidget(covariant _HeroCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isVisible != widget.isVisible) {
      oldWidget.isVisible.removeListener(_syncAutoTimer);
      widget.isVisible.addListener(_syncAutoTimer);
      _syncAutoTimer();
    }
    if (widget.items.isNotEmpty &&
        _currentIndexNotifier.value >= widget.items.length) {
      _currentIndexNotifier.value = 0;
    }
  }

  bool get _canAutoAdvance =>
      mounted &&
      _tickerEnabled &&
      widget.isVisible.value &&
      !_hovered.value &&
      !_hasFocus &&
      widget.items.length > 1;

  void _syncAutoTimer() {
    if (!mounted) return;
    if (_tickerEnabled && widget.isVisible.value && widget.items.length > 1) {
      if (_autoTimer == null || !_autoTimer!.isActive) {
        _startAutoTimer();
      }
    } else {
      _autoTimer?.cancel();
      _autoTimer = null;
    }
  }

  void _startAutoTimer() {
    _autoTimer?.cancel();
    _autoTimer = Timer.periodic(_autoSlideDuration, (_) {
      if (!_canAutoAdvance || !_pageController.hasClients) return;
      _stepPage(1);
    });
  }

  void _stepPage(int delta) {
    if (!_pageController.hasClients || widget.items.length <= 1) return;
    final currentPage = _pageController.page?.round() ?? _currentVirtualPage;
    _pageController.animateToPage(
      currentPage + delta,
      duration: AppMotion.duration(context, const Duration(milliseconds: 420)),
      curve: Curves.easeOutCubic,
    );
  }

  void _goToPage(int targetRealIndex) {
    if (!_pageController.hasClients || widget.items.length <= 1) return;
    final len = widget.items.length;
    final currentPage = _pageController.page?.round() ?? _currentVirtualPage;
    final currentReal = _realIndex(currentPage);
    final normalizedTarget = _realIndex(targetRealIndex);
    var delta = normalizedTarget - currentReal;
    if (delta > len ~/ 2) delta -= len;
    if (delta < -(len ~/ 2)) delta += len;
    if (delta == 0) return;
    _pageController.animateToPage(
      currentPage + delta,
      duration: AppMotion.duration(context, const Duration(milliseconds: 360)),
      curve: Curves.easeOutCubic,
    );
  }

  void _precacheNextSlide(int currentReal) {
    if (!mounted || widget.items.length <= 1) return;
    final nextIdx = (currentReal + 1) % widget.items.length;
    final nextTitle = widget.items[nextIdx];
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
    final width = MediaQuery.sizeOf(context).width;
    final safeWidth = width.isFinite && width > 0 ? width : 1280.0;
    final webMaxWidth = kIsWeb
        ? _bucketHeroWidth(math.max(safeWidth * dpr, 1280.0).round())
        : null;
    final nextUrl = resolveDisplayImageUrl(
      nextTitle.backdropUrl ?? nextTitle.posterUrl,
      maxWidth: webMaxWidth,
      fit: kIsWeb ? 'inside' : null,
    );
    if (nextUrl == null || nextUrl.isEmpty) return;
    final ImageProvider provider = kIsWeb
        ? NetworkImage(nextUrl)
        : ResizeImage.resizeIfNeeded(1280, null, NetworkImage(nextUrl));
    unawaited(precacheImage(provider, context, onError: (_, _) {}));
  }

  @override
  void dispose() {
    widget.isVisible.removeListener(_syncAutoTimer);
    _autoTimer?.cancel();
    _currentIndexNotifier.dispose();
    _hovered.dispose();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final heroHeight = _resolveHeroHeight(width);
    final showArrows = width >= 720 && widget.items.length > 1;
    final canLoop = widget.items.length > 1;

    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        _hasFocus = focused;
        _syncAutoTimer();
      },
      child: MouseRegion(
        onEnter: (_) {
          _hovered.value = true;
          _syncAutoTimer();
        },
        onExit: (_) {
          _hovered.value = false;
          _syncAutoTimer();
        },
        child: SizedBox(
          height: heroHeight,
          width: double.infinity,
          child: Stack(
            children: [
              PageView.builder(
                controller: _pageController,
                itemCount: canLoop ? null : widget.items.length,
                onPageChanged: (virtualIndex) {
                  _currentVirtualPage = virtualIndex;
                  final real = _realIndex(virtualIndex);
                  _currentIndexNotifier.value = real;
                  _precacheNextSlide(real);
                },
                itemBuilder: (context, index) {
                  final title = widget.items[_realIndex(index)];
                  return _HeroSlide(
                    title: title,
                    scrollController: widget.scrollController,
                    watchlistVersion: widget.watchlistVersion,
                    isSaved: () => widget.isSaved(title.id),
                    onToggleSave: () => widget.onToggleSave(title),
                    onPlayNow: () => widget.onPlayNow(title),
                    onOpenDetail: () => widget.onOpenDetail(title),
                  );
                },
              ),
              if (showArrows) ...[
                Positioned(
                  left: 12,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _hovered,
                      builder: (context, isHovered, _) => AnimatedOpacity(
                        opacity: isHovered ? 1.0 : 0.45,
                        duration: AppMotion.duration(context, AppMotion.fast),
                        curve: AppMotion.easeOut,
                        child: AnimatedContainer(
                          duration: AppMotion.duration(context, AppMotion.fast),
                          curve: AppMotion.easeOut,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.black.withValues(
                              alpha: isHovered ? 0.62 : 0.24,
                            ),
                          ),
                          child: IconButton(
                            tooltip: 'Trước',
                            onPressed: () => _stepPage(-1),
                            color: AppTheme.textPrimary,
                            icon: const Icon(Icons.chevron_left),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  right: 12,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _hovered,
                      builder: (context, isHovered, _) => AnimatedOpacity(
                        opacity: isHovered ? 1.0 : 0.45,
                        duration: AppMotion.duration(context, AppMotion.fast),
                        curve: AppMotion.easeOut,
                        child: AnimatedContainer(
                          duration: AppMotion.duration(context, AppMotion.fast),
                          curve: AppMotion.easeOut,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.black.withValues(
                              alpha: isHovered ? 0.62 : 0.24,
                            ),
                          ),
                          child: IconButton(
                            tooltip: 'Tiếp',
                            onPressed: () => _stepPage(1),
                            color: AppTheme.textPrimary,
                            icon: const Icon(Icons.chevron_right),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
              if (widget.items.length > 1)
                Positioned(
                  right: width >= 720 ? 28 : 16,
                  bottom: 20,
                  child: ValueListenableBuilder<int>(
                    valueListenable: _currentIndexNotifier,
                    builder: (context, currentIndex, _) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < widget.items.length; i++)
                          TvFocusable(
                            borderRadius: BorderRadius.circular(999),
                            focusBorderWidth: 2.0,
                            ensureVisible: false,
                            trackHover: false,
                            semanticLabel: 'Slide ${i + 1}',
                            onTap: () => _goToPage(i),
                            builder: (_, _, _) => Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 6,
                              ),
                              child: AnimatedContainer(
                                duration: AppMotion.duration(
                                  context,
                                  AppMotion.medium,
                                ),
                                curve: AppMotion.easeOut,
                                width: i == currentIndex ? 26 : 8,
                                height: 6,
                                clipBehavior: Clip.antiAlias,
                                decoration: BoxDecoration(
                                  color: i == currentIndex
                                      ? AppTheme.primary
                                      : Colors.white.withValues(alpha: 0.32),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HeroSlide extends StatelessWidget {
  const _HeroSlide({
    required this.title,
    required this.scrollController,
    required this.watchlistVersion,
    required this.isSaved,
    required this.onToggleSave,
    required this.onPlayNow,
    required this.onOpenDetail,
  });

  final TitleSummary title;
  final ScrollController scrollController;
  final ValueListenable<int> watchlistVersion;
  final bool Function() isSaved;
  final VoidCallback onToggleSave;
  final VoidCallback onPlayNow;
  final VoidCallback onOpenDetail;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final safeWidth = width.isFinite && width > 0 ? width : 1280.0;
    final heroHeight = _resolveHeroHeight(safeWidth);
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
    final int? cacheWidth = kIsWeb
        ? null
        : _bucketHeroWidth(
            math.max(safeWidth * dpr, heroHeight * dpr * (16 / 9)).round(),
          );
    final webMaxWidth = kIsWeb
        ? _bucketHeroWidth(math.max(safeWidth * dpr, 1280.0).round())
        : null;
    final imageUrl = resolveDisplayImageUrl(
      title.backdropUrl ?? title.posterUrl,
      maxWidth: webMaxWidth,
      fit: kIsWeb ? 'inside' : null,
    );
    final horizontalPad = width >= 720 ? 48.0 : 16.0;
    final period = title.formattedReleasePeriod;

    final metaLabels = <String>[
      title.type == TitleType.series ? 'Phim bộ' : 'Phim lẻ',
      if (period != null && period.isNotEmpty)
        period
      else if (title.releaseYear != null)
        '${title.releaseYear}',
      if (title.statusLabel != null && title.statusLabel!.trim().isNotEmpty)
        title.statusLabel!.trim(),
      if (title.durationText != null && title.durationText!.trim().isNotEmpty)
        title.durationText!.trim(),
      if (title.rating != null && title.rating! > 0)
        '★ ${title.rating!.toStringAsFixed(1)}',
      if (title.ageRating != null && title.ageRating!.isNotEmpty)
        title.ageRating!,
      ...title.genres.take(2).map((g) => g.name),
    ];

    final reducedMotion = AppMotion.isReduced(context);
    final Widget backdrop = imageUrl != null
        ? FadeInNetworkImage(
            url: imageUrl,
            fit: BoxFit.cover,
            cacheWidth: cacheWidth,
            filterQuality: kIsWeb ? FilterQuality.low : FilterQuality.medium,
            errorBuilder: (_, _, _) =>
                const ColoredBox(color: AppTheme.surfaceElevated),
          )
        : const ColoredBox(color: AppTheme.surfaceElevated);

    return Stack(
      fit: StackFit.expand,
      children: [
        ClipRect(
          child: RepaintBoundary(
            child: reducedMotion
                ? backdrop
                : AnimatedBuilder(
                    animation: scrollController,
                    child: backdrop,
                    builder: (_, child) {
                      final offset = scrollController.hasClients
                          ? scrollController.offset.clamp(0.0, heroHeight)
                          : 0.0;
                      return Transform.translate(
                        offset: Offset(0, offset * 0.18),
                        child: child,
                      );
                    },
                  ),
          ),
        ),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                stops: const [0.0, 0.58, 1.0],
                colors: [
                  AppTheme.background.withValues(alpha: 0.92),
                  AppTheme.background.withValues(alpha: 0.48),
                  Colors.transparent,
                ],
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0.0, 0.48, 1.0],
                colors: [
                  AppTheme.background.withValues(alpha: 0.2),
                  AppTheme.background.withValues(alpha: 0.48),
                  AppTheme.background,
                ],
              ),
            ),
          ),
        ),
        Positioned(
          left: horizontalPad,
          right: horizontalPad,
          bottom: 26,
          child: Align(
            alignment: Alignment.bottomLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final label in metaLabels)
                        _HeroMetaPill(label: label),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    title.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: AppTheme.textPrimary,
                          height: 1.15,
                        ),
                  ),
                  if (title.synopsis != null &&
                      title.synopsis!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      title.synopsis!,
                      maxLines: width >= 720 ? 3 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: AppTheme.textSecondary,
                            height: 1.4,
                          ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: onPlayNow,
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: const Text('Phát ngay'),
                      ),
                      OutlinedButton.icon(
                        onPressed: onOpenDetail,
                        icon: const Icon(Icons.info_outline),
                        label: const Text('Chi tiết'),
                      ),
                      ValueListenableBuilder<int>(
                        valueListenable: watchlistVersion,
                        builder: (context, _, _) {
                          final saved = isSaved();
                          return OutlinedButton.icon(
                            onPressed: onToggleSave,
                            icon: Icon(
                              saved ? Icons.bookmark : Icons.bookmark_border,
                              color: saved ? AppTheme.primary : null,
                            ),
                            label: Text(saved ? 'Đã lưu' : 'Lưu'),
                          );
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _HeroMetaPill extends StatelessWidget {
  const _HeroMetaPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.56),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppTheme.borderSubtle),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Text(
          label,
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: AppTheme.textPrimary,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

class _GenreCategorySection extends StatelessWidget {
  const _GenreCategorySection({
    required this.genres,
    required this.isKidsMode,
    required this.onSelectGenre,
  });

  final List<Genre> genres;
  final bool isKidsMode;
  final ValueChanged<Genre> onSelectGenre;

  @override
  Widget build(BuildContext context) {
    final safeGenres = isKidsMode
        ? genres.where(isKidsSafeGenre).toList(growable: false)
        : genres;
    if (safeGenres.isEmpty) {
      return const SizedBox.shrink();
    }

    return _CollapsibleChipSection<Genre>(
      title: 'Thể loại',
      items: safeGenres,
      collapsedLimit: 18,
      expandUnitLabel: 'thể loại',
      searchHint: 'Lọc ${safeGenres.length} thể loại...',
      emptyLabel: 'Không tìm thấy thể loại phù hợp',
      maxExpandedHeight: 220,
      searchFieldsOf: (genre) => [genre.name, genre.slug],
      chipBuilder: (context, genre) => ActionChip(
        label: Text(genre.name),
        onPressed: () => onSelectGenre(genre),
      ),
    );
  }
}

class _ContinueWatchingSection extends StatefulWidget {
  const _ContinueWatchingSection({
    required this.items,
    required this.onTapItem,
    required this.onDismissItem,
  });

  final List<ContinueWatchingItem> items;
  final ValueChanged<ContinueWatchingItem> onTapItem;
  final ValueChanged<ContinueWatchingItem> onDismissItem;

  @override
  State<_ContinueWatchingSection> createState() =>
      _ContinueWatchingSectionState();
}

class _ContinueWatchingSectionState extends State<_ContinueWatchingSection> {
  final _RailScrollState _railScroll = _RailScrollState();

  @override
  void initState() {
    super.initState();
    _railScroll.attach();
  }

  @override
  void didUpdateWidget(covariant _ContinueWatchingSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != widget.items.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _railScroll.update();
      });
    }
  }

  @override
  void dispose() {
    _railScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 720;
    final int? cacheWidth = kIsWeb
        ? null
        : (240 * MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0))
            .round()
            .clamp(280, 560);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _RailHeader(
          title: 'Tiếp tục xem',
          showChevrons: isWide,
          canScrollPrevListenable: _railScroll.canScrollPrev,
          canScrollNextListenable: _railScroll.canScrollNext,
          onPrevious: () => _railScroll.scrollBy(-440),
          onNext: () => _railScroll.scrollBy(440),
        ),
        SizedBox(
          height: 204,
          child: ListView.builder(
            controller: _railScroll.controller,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemExtent: 252,
            scrollCacheExtent: const ScrollCacheExtent.pixels(220),
            addAutomaticKeepAlives: false,
            addRepaintBoundaries: true,
            itemCount: widget.items.length,
            itemBuilder: (context, index) {
              final item = widget.items[index];
              final rawBackdrop = item.backdropUrl?.trim();
              final hasBackdrop =
                  rawBackdrop != null && rawBackdrop.isNotEmpty;
              final useCoverFit =
                  hasBackdrop || item.posterAspect == 'landscape';
              final rawArtwork = hasBackdrop ? rawBackdrop : item.posterUrl;
              final itemImageUrl = resolveDisplayImageUrl(
                rawArtwork,
                maxWidth: kIsWeb ? 520 : null,
                maxHeight: kIsWeb && useCoverFit ? 292 : null,
                fit: kIsWeb ? (useCoverFit ? 'cover' : 'inside') : null,
              );
              final int? portraitCacheHeight = kIsWeb
                  ? null
                  : (135 * MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0))
                      .round()
                      .clamp(180, 480);
              final epLabel = item.displayEpisodeTitle;
              final subtitleText = item.positionSeconds > 0
                  ? '$epLabel · ${formatDurationShort(item.positionSeconds)}'
                  : epLabel;
              return Padding(
                padding: const EdgeInsets.only(right: 12),
                child: SizedBox(
                  width: 240,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: TvFocusable(
                          borderRadius: BorderRadius.circular(12),
                          scaleOnFocus: 1.02,
                          ensureVisibleAlignment: 0.4,
                          trackHover: false,
                          semanticLabel: item.displayTitle,
                          onTap: () => widget.onTapItem(item),
                          builder: (_, _, _) => ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: AppTheme.surface,
                                borderRadius: BorderRadius.circular(12),
                                border:
                                    Border.all(color: AppTheme.borderSubtle),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  AspectRatio(
                                    aspectRatio: 16 / 9,
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        if (itemImageUrl != null && useCoverFit)
                                          FadeInNetworkImage(
                                            url: itemImageUrl,
                                            fit: BoxFit.cover,
                                            cacheWidth: cacheWidth,
                                            filterQuality: kIsWeb
                                                ? FilterQuality.low
                                                : FilterQuality.medium,
                                            errorBuilder: (_, _, _) =>
                                                const ColoredBox(
                                              color: AppTheme.surfaceElevated,
                                            ),
                                          )
                                        else if (itemImageUrl != null)
                                          FramedBackdropImage(
                                            url: itemImageUrl,
                                            cacheHeight: portraitCacheHeight,
                                            filterQuality: kIsWeb
                                                ? FilterQuality.low
                                                : FilterQuality.medium,
                                            errorBuilder: (_, _, _) =>
                                                const ColoredBox(
                                              color: AppTheme.surfaceElevated,
                                            ),
                                          )
                                        else
                                          const ColoredBox(
                                            color: AppTheme.surfaceElevated,
                                          ),
                                        ColoredBox(
                                          color: Colors.black
                                              .withValues(alpha: 0.25),
                                        ),
                                        Center(
                                          child: CircleAvatar(
                                            backgroundColor: Colors.black
                                                .withValues(alpha: 0.68),
                                            child: const Icon(
                                              Icons.play_arrow_rounded,
                                              color: AppTheme.primary,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  LinearProgressIndicator(
                                    value: item.progressRatio,
                                    minHeight: 3,
                                  ),
                                  Padding(
                                    padding:
                                        const EdgeInsets.fromLTRB(10, 8, 10, 8),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          item.displayTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                            color: AppTheme.textPrimary,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          subtitleText,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: AppTheme.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 6,
                        right: 6,
                        child: Tooltip(
                          message: 'Xóa khỏi danh sách tiếp tục xem',
                          child: TvFocusable(
                            borderRadius: BorderRadius.circular(999),
                            focusBorderWidth: 2.0,
                            ensureVisibleAlignment: 0.4,
                            trackHover: false,
                            semanticLabel: 'Xóa khỏi danh sách tiếp tục xem',
                            onTap: () => widget.onDismissItem(item),
                            builder: (_, _, _) => DecoratedBox(
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.68),
                                shape: BoxShape.circle,
                              ),
                              child: const Padding(
                                padding: EdgeInsets.all(4),
                                child: Icon(
                                  Icons.close,
                                  size: 15,
                                  color: AppTheme.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _CollapsibleChipSection<T> extends StatefulWidget {
  const _CollapsibleChipSection({
    required this.title,
    required this.items,
    required this.collapsedLimit,
    required this.expandUnitLabel,
    required this.searchHint,
    required this.emptyLabel,
    required this.maxExpandedHeight,
    required this.searchFieldsOf,
    required this.chipBuilder,
    this.isSelected,
    this.leadingChip,
    this.onSeeAll,
  });

  final String title;
  final List<T> items;
  final int collapsedLimit;
  final String expandUnitLabel;
  final String searchHint;
  final String emptyLabel;
  final double maxExpandedHeight;
  final Iterable<String> Function(T item) searchFieldsOf;
  final Widget Function(BuildContext context, T item) chipBuilder;
  final bool Function(T item)? isSelected;
  final Widget? leadingChip;
  final VoidCallback? onSeeAll;

  @override
  State<_CollapsibleChipSection<T>> createState() =>
      _CollapsibleChipSectionState<T>();
}

class _CollapsibleChipSectionState<T> extends State<_CollapsibleChipSection<T>> {
  bool _expanded = false;
  final TextEditingController _filterController = TextEditingController();
  String _filterQuery = '';

  @override
  void dispose() {
    _filterController.dispose();
    super.dispose();
  }

  List<T> _collapsedItems() {
    final selector = widget.isSelected;
    if (selector != null) {
      final selectedIndex = widget.items.indexWhere(selector);
      if (selectedIndex >= widget.collapsedLimit) {
        return [
          widget.items[selectedIndex],
          ...widget.items.take(widget.collapsedLimit - 1),
        ];
      }
    }
    return widget.items.take(widget.collapsedLimit).toList(growable: false);
  }

  List<T> _filteredItems() {
    if (normalizeViText(_filterQuery).isEmpty) {
      return widget.items;
    }
    return widget.items
        .where(
          (item) => matchesViQuery(_filterQuery, widget.searchFieldsOf(item)),
        )
        .toList(growable: false);
  }

  void _collapse() {
    _filterController.clear();
    setState(() {
      _filterQuery = '';
      _expanded = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final canCollapse = widget.items.length > widget.collapsedLimit;
    final visibleItems = !canCollapse
        ? widget.items
        : (_expanded ? _filteredItems() : _collapsedItems());

    final chipsWrap = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (widget.leadingChip != null) widget.leadingChip!,
        for (final item in visibleItems) widget.chipBuilder(context, item),
        if (canCollapse && !_expanded)
          ActionChip(
            avatar: const Icon(Icons.expand_more, size: 16),
            label: Text(
              '+${widget.items.length - visibleItems.length} ${widget.expandUnitLabel}',
            ),
            onPressed: () => setState(() => _expanded = true),
          ),
        if (canCollapse && _expanded)
          ActionChip(
            avatar: const Icon(Icons.expand_less, size: 16),
            label: const Text('Thu gọn'),
            onPressed: _collapse,
          ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _RailHeader(
          title: widget.title,
          showChevrons: false,
          onPrevious: () {},
          onNext: () {},
          onSeeAll: widget.onSeeAll,
        ),
        AnimatedSize(
          duration: AppMotion.duration(context, AppMotion.medium),
          curve: AppMotion.easeOut,
          alignment: Alignment.topLeft,
          child: (canCollapse && _expanded)
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 360),
                        child: TvTextFieldEscape(
                          controller: _filterController,
                          builder: (context, focusNode) => TextField(
                            focusNode: focusNode,
                            controller: _filterController,
                            onChanged: (v) => setState(() => _filterQuery = v),
                            decoration: InputDecoration(
                              isDense: true,
                              prefixIcon: const Icon(Icons.search, size: 18),
                              hintText: widget.searchHint,
                              suffixIcon: _filterQuery.isNotEmpty
                                  ? IconButton(
                                      icon: const Icon(Icons.close, size: 16),
                                      onPressed: () {
                                        _filterController.clear();
                                        setState(() => _filterQuery = '');
                                      },
                                    )
                                  : null,
                            ),
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: ConstrainedBox(
                        constraints:
                            BoxConstraints(maxHeight: widget.maxExpandedHeight),
                        child: SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              chipsWrap,
                              if (visibleItems.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 10),
                                  child: Text(
                                    widget.emptyLabel,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      color: AppTheme.textSecondary,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                )
              : Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: chipsWrap,
                ),
        ),
      ],
    );
  }
}

class _LatestHighlightSection extends StatefulWidget {
  const _LatestHighlightSection({
    required this.selectedCategory,
    required this.items,
    required this.isLoading,
    required this.errorMessage,
    required this.onSelectCategory,
    required this.onRetry,
    required this.onTapTitle,
    required this.onSeeAll,
  });

  final String selectedCategory;
  final List<TitleSummary> items;
  final bool isLoading;
  final String? errorMessage;
  final ValueChanged<String> onSelectCategory;
  final VoidCallback onRetry;
  final ValueChanged<TitleSummary> onTapTitle;
  final VoidCallback onSeeAll;

  @override
  State<_LatestHighlightSection> createState() =>
      _LatestHighlightSectionState();
}

class _LatestHighlightSectionState extends State<_LatestHighlightSection> {
  final _RailScrollState _railScroll = _RailScrollState();

  @override
  void initState() {
    super.initState();
    _railScroll.attach();
  }

  @override
  void didUpdateWidget(covariant _LatestHighlightSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedCategory != widget.selectedCategory) {
      if (_railScroll.controller.hasClients &&
          _railScroll.controller.offset != 0) {
        _railScroll.controller.jumpTo(0);
      }
    }
    if (oldWidget.items.length != widget.items.length ||
        oldWidget.isLoading != widget.isLoading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _railScroll.update();
      });
    }
  }

  @override
  void dispose() {
    _railScroll.dispose();
    super.dispose();
  }

  String _resolveHeaderTitle() {
    if (widget.selectedCategory == 'latest') {
      return 'Phim mới nhất';
    }
    final match = HomeViewModel.latestCategories
        .where((cat) => cat.key == widget.selectedCategory)
        .firstOrNull;
    final label = match?.label ?? widget.selectedCategory;
    return 'Phim mới nhất · $label';
  }

  bool _isLandscapeSelection() {
    return widget.selectedCategory == 'archive' ||
        widget.selectedCategory == 'ai' ||
        widget.selectedCategory == 'indie';
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 720;
    final isLandscapeLoading = _isLandscapeSelection();
    final isLandscapeLoaded = isLandscapeLoading ||
        (widget.items.isNotEmpty &&
            widget.items.every((t) => t.isLandscapePoster));
    final textExtra = _portraitTextScaleExtra(context);
    final Widget latestContent;
    if (widget.isLoading) {
      latestContent = SizedBox(
        key: const ValueKey('latest-loading'),
        height: (isLandscapeLoading ? 204.0 : 302.0) + textExtra,
        child: SkeletonPulseScope(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            itemExtent: isLandscapeLoading ? 252 : 160,
            addAutomaticKeepAlives: false,
            addRepaintBoundaries: false,
            itemCount: 8,
            itemBuilder: (_, _) => Padding(
              padding: const EdgeInsets.only(right: 12),
              child: TitleCardSkeleton(
                width: isLandscapeLoading ? 240 : 148,
                aspectRatio: isLandscapeLoading ? 16 / 9 : 2 / 3,
              ),
            ),
          ),
        ),
      );
    } else if (widget.errorMessage != null && widget.items.isEmpty) {
      latestContent = SizedBox(
        key: const ValueKey('latest-error'),
        width: double.infinity,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  const Icon(Icons.info_outline, color: AppTheme.textSecondary),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Chưa thể tải danh sách phim mới nhất.',
                      style: TextStyle(color: AppTheme.textSecondary),
                    ),
                  ),
                  TextButton(
                    onPressed: widget.onRetry,
                    child: const Text('Thử lại'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    } else if (widget.items.isEmpty) {
      latestContent = const SizedBox(
        key: ValueKey('latest-empty'),
        width: double.infinity,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            'Chưa có phim phù hợp trong mục này.',
            style: TextStyle(color: AppTheme.textSecondary),
          ),
        ),
      );
    } else {
      latestContent = SizedBox(
        key: ValueKey(
          'latest-items-${widget.selectedCategory}',
        ),
        height: (isLandscapeLoaded ? 204.0 : 302.0) + textExtra,
        child: ListView.builder(
          controller: _railScroll.controller,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          scrollDirection: Axis.horizontal,
          itemExtent: isLandscapeLoaded ? 252 : 160,
          scrollCacheExtent: const ScrollCacheExtent.pixels(220),
          addAutomaticKeepAlives: false,
          addRepaintBoundaries: true,
          itemCount: widget.items.length,
          itemBuilder: (context, index) {
            final title = widget.items[index];
            return Padding(
              padding: const EdgeInsets.only(right: 12),
              child: TitleCard(
                title: title,
                width: isLandscapeLoaded ? 240 : 148,
                aspectRatio: isLandscapeLoaded ? 16 / 9 : 2 / 3,
                onTap: () => widget.onTapTitle(title),
              ),
            );
          },
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _RailHeader(
          title: _resolveHeaderTitle(),
          showChevrons: isWide && !widget.isLoading && widget.items.isNotEmpty,
          canScrollPrevListenable: _railScroll.canScrollPrev,
          canScrollNextListenable: _railScroll.canScrollNext,
          onSeeAll: widget.onSeeAll,
          onPrevious: () => _railScroll.scrollBy(-480),
          onNext: () => _railScroll.scrollBy(480),
        ),
        SizedBox(
          height: 40,
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            children: [
              for (final cat in HomeViewModel.latestCategories) ...[
                ChoiceChip(
                  label: Text(cat.label),
                  selected: widget.selectedCategory == cat.key,
                  onSelected: (_) => widget.onSelectCategory(cat.key),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        AnimatedSize(
          duration: AppMotion.duration(context, AppMotion.medium),
          curve: AppMotion.easeOut,
          alignment: Alignment.topCenter,
          child: AppStateSwitcher(
            slideOffsetY: 0.0,
            child: latestContent,
          ),
        ),
      ],
    );
  }
}

class _TitleListRailSection extends StatefulWidget {
  const _TitleListRailSection({
    required this.title,
    required this.items,
    required this.onTapTitle,
    this.isLandscape = false,
    this.onSeeAll,
    this.seeAllLabel = 'Xem tất cả',
  });

  final String title;
  final List<TitleSummary> items;
  final ValueChanged<TitleSummary> onTapTitle;
  final bool isLandscape;
  final VoidCallback? onSeeAll;
  final String seeAllLabel;

  @override
  State<_TitleListRailSection> createState() => _TitleListRailSectionState();
}

class _TitleListRailSectionState extends State<_TitleListRailSection> {
  final _RailScrollState _railScroll = _RailScrollState();

  @override
  void initState() {
    super.initState();
    _railScroll.attach();
  }

  @override
  void didUpdateWidget(covariant _TitleListRailSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != widget.items.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _railScroll.update();
      });
    }
  }

  @override
  void dispose() {
    _railScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final isWide = MediaQuery.sizeOf(context).width >= 720;
    final cardWidth = widget.isLandscape ? 240.0 : 148.0;
    final cardAspect = widget.isLandscape ? 16 / 9 : 2 / 3;
    final listHeight =
        (widget.isLandscape ? 204.0 : 302.0) + _portraitTextScaleExtra(context);
    final itemExtent = widget.isLandscape ? 252.0 : 160.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _RailHeader(
          title: widget.title,
          showChevrons: isWide,
          canScrollPrevListenable: _railScroll.canScrollPrev,
          canScrollNextListenable: _railScroll.canScrollNext,
          onSeeAll: widget.onSeeAll,
          seeAllLabel: widget.seeAllLabel,
          onPrevious: () => _railScroll.scrollBy(-480),
          onNext: () => _railScroll.scrollBy(480),
        ),
        SizedBox(
          height: listHeight,
          child: ListView.builder(
            controller: _railScroll.controller,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemExtent: itemExtent,
            scrollCacheExtent: const ScrollCacheExtent.pixels(220),
            addAutomaticKeepAlives: false,
            addRepaintBoundaries: true,
            itemCount: widget.items.length,
            itemBuilder: (context, index) {
              final title = widget.items[index];
              return Padding(
                padding: const EdgeInsets.only(right: 12),
                child: TitleCard(
                  title: title,
                  width: cardWidth,
                  aspectRatio: cardAspect,
                  onTap: () => widget.onTapTitle(title),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _RailHeader extends StatelessWidget {
  const _RailHeader({
    required this.title,
    required this.showChevrons,
    required this.onPrevious,
    required this.onNext,
    this.canScrollPrevListenable,
    this.canScrollNextListenable,
    this.onSeeAll,
    this.seeAllLabel = 'Xem tất cả',
  });

  final String title;
  final bool showChevrons;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final ValueListenable<bool>? canScrollPrevListenable;
  final ValueListenable<bool>? canScrollNextListenable;
  final VoidCallback? onSeeAll;
  final String seeAllLabel;

  Widget _buildChevronButton({
    required BuildContext context,
    required String tooltip,
    required IconData icon,
    required VoidCallback onPressed,
    required ButtonStyle style,
    required ValueListenable<bool>? enabledListenable,
  }) {
    if (enabledListenable == null) {
      return IconButton.outlined(
        tooltip: tooltip,
        onPressed: onPressed,
        visualDensity: VisualDensity.compact,
        style: style,
        icon: Icon(icon, size: 20),
      );
    }
    return ValueListenableBuilder<bool>(
      valueListenable: enabledListenable,
      builder: (context, enabled, _) => AnimatedOpacity(
        opacity: enabled ? 1.0 : 0.35,
        duration: AppMotion.duration(context, AppMotion.fast),
        child: IconButton.outlined(
          tooltip: tooltip,
          onPressed: enabled ? onPressed : null,
          visualDensity: VisualDensity.compact,
          style: style,
          icon: Icon(icon, size: 20),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final railArrowStyle = IconButton.styleFrom(
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      minimumSize: const Size(36, 36),
      padding: EdgeInsets.zero,
      foregroundColor: AppTheme.textPrimary,
      disabledForegroundColor: AppTheme.textSecondary,
    ).copyWith(
      side: WidgetStateProperty.resolveWith<BorderSide?>((states) {
        if (states.contains(WidgetState.focused)) {
          return const BorderSide(color: AppTheme.primary, width: 2);
        }
        return const BorderSide(color: AppTheme.borderSubtle);
      }),
    );

    return SizedBox(
      height: 56,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Row(
          children: [
            Container(
              width: 3,
              height: 18,
              decoration: BoxDecoration(
                color: AppTheme.primary,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textPrimary,
                    ),
              ),
            ),
            if (onSeeAll != null) ...[
              TextButton(
                onPressed: onSeeAll,
                style: TextButton.styleFrom(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  minimumSize: const Size(0, 36),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                ),
                child: Text(seeAllLabel),
              ),
              const SizedBox(width: 4),
            ],
            if (showChevrons) ...[
              _buildChevronButton(
                context: context,
                tooltip: 'Cuộn sang trái',
                icon: Icons.chevron_left,
                onPressed: onPrevious,
                style: railArrowStyle,
                enabledListenable: canScrollPrevListenable,
              ),
              const SizedBox(width: 6),
              _buildChevronButton(
                context: context,
                tooltip: 'Cuộn sang phải',
                icon: Icons.chevron_right,
                onPressed: onNext,
                style: railArrowStyle,
                enabledListenable: canScrollNextListenable,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SurpriseMeSheet extends StatefulWidget {
  const _SurpriseMeSheet({
    required this.apiBaseUrl,
    required this.pickRandomTitle,
    required this.onSelectTitle,
  });

  final String apiBaseUrl;
  final Future<RandomTitleResponse> Function({
    String? mood,
    List<String> excludeSlugs,
  }) pickRandomTitle;
  final void Function(TitleSummary title, {required bool watchNow})
      onSelectTitle;

  @override
  State<_SurpriseMeSheet> createState() => _SurpriseMeSheetState();
}

class _SurpriseMeSheetState extends State<_SurpriseMeSheet> {
  static const List<({String? key, String label})> _moodOptions = [
    (key: null, label: 'Ngẫu nhiên'),
    (key: 'hanh-dong', label: 'Hành động'),
    (key: 'hai-huoc', label: 'Hài hước'),
    (key: 'lang-man', label: 'Lãng mạn'),
    (key: 'chua-lanh', label: 'Chữa lành'),
    (key: 'hack-nao', label: 'Hack não'),
    (key: 'gia-dinh', label: 'Gia đình'),
    (key: 'hoat-hinh', label: 'Hoạt hình'),
  ];

  String? _selectedMood;
  final List<String> _seenSlugs = <String>[];
  TitleSummary? _pickedTitle;
  bool _isLoading = true;
  String? _errorMessage;
  int _requestEpoch = 0;

  @override
  void initState() {
    super.initState();
    _pickNext();
  }

  Future<void> _pickNext({bool resetHistory = false}) async {
    final epoch = ++_requestEpoch;
    if (resetHistory) {
      _seenSlugs.clear();
    }
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      var res = await widget.pickRandomTitle(
        mood: _selectedMood,
        excludeSlugs: List<String>.unmodifiable(_seenSlugs),
      );
      if (!mounted || epoch != _requestEpoch) return;

      if (res.item == null && _seenSlugs.isNotEmpty) {
        final keepLast = _pickedTitle?.slug;
        _seenSlugs.clear();
        if (keepLast != null && keepLast.isNotEmpty) {
          _seenSlugs.add(keepLast);
        }
        res = await widget.pickRandomTitle(
          mood: _selectedMood,
          excludeSlugs: List<String>.unmodifiable(_seenSlugs),
        );
        if (!mounted || epoch != _requestEpoch) return;
      }

      final nextItem = res.item;
      if (nextItem != null && !_seenSlugs.contains(nextItem.slug)) {
        _seenSlugs.add(nextItem.slug);
        if (_seenSlugs.length > 40) {
          _seenSlugs.removeAt(0);
        }
      }
      setState(() {
        _pickedTitle = nextItem;
        _isLoading = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted || epoch != _requestEpoch) return;
      setState(() {
        _isLoading = false;
        _errorMessage = formatUserError(e);
      });
    }
  }

  void _selectMood(String? moodKey) {
    if (_selectedMood == moodKey && _pickedTitle != null && !_isLoading) {
      return;
    }
    setState(() => _selectedMood = moodKey);
    _pickNext(resetHistory: true);
  }

  Widget _buildPickedCard(BuildContext context, TitleSummary item) {
    final posterUrl = resolveDisplayImageUrl(
      item.posterUrl ?? item.backdropUrl,
      apiBaseUrl: widget.apiBaseUrl,
      maxWidth: kIsWeb ? 240 : null,
      maxHeight: kIsWeb ? 340 : null,
      fit: kIsWeb ? 'cover' : null,
    );
    final isLandscape = item.isLandscapePoster;
    final synopsis = item.synopsis?.trim();

    return Material(
      color: AppTheme.surfaceElevated,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => widget.onSelectTitle(item, watchNow: false),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppTheme.borderHighlight),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: isLandscape ? 132 : 96,
                  height: isLandscape ? 78 : 142,
                  child: posterUrl == null
                      ? const ColoredBox(
                          color: AppTheme.surface,
                          child: Icon(
                            Icons.movie_outlined,
                            color: AppTheme.textSecondary,
                          ),
                        )
                      : FadeInNetworkImage(
                          url: posterUrl,
                          fit: BoxFit.cover,
                          cacheWidth: kIsWeb ? null : 260,
                          filterQuality: FilterQuality.low,
                          errorBuilder: (_, _, _) => const ColoredBox(
                            color: AppTheme.surface,
                            child: Icon(
                              Icons.movie_outlined,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (item.releaseYear != null)
                          Text(
                            '${item.releaseYear}',
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        if (item.rating != null && item.rating! > 0)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.star_rounded,
                                size: 15,
                                color: AppTheme.primary,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                item.rating!.toStringAsFixed(1),
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.primary,
                                ),
                              ),
                            ],
                          ),
                        if (item.quality != null && item.quality!.isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.navIndicator,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              item.quality!,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.primary,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (item.genres.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        item.genres
                            .take(3)
                            .map((g) => g.name)
                            .where((n) => n.isNotEmpty)
                            .join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                    if (synopsis != null && synopsis.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        synopsis,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          height: 1.35,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final picked = _pickedTitle;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 22),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.casino_outlined,
                color: AppTheme.primary,
                size: 22,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Xem ngẫu nhiên',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
              ),
              IconButton(
                tooltip: 'Đóng',
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final mood in _moodOptions)
                ChoiceChip(
                  label: Text(mood.label),
                  selected: _selectedMood == mood.key,
                  onSelected: (_) => _selectMood(mood.key),
                ),
            ],
          ),
          const SizedBox(height: 16),
          if (_isLoading)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppTheme.surfaceElevated,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppTheme.borderSubtle),
              ),
              child: const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SkeletonBox(width: 96, height: 140),
                  SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SkeletonBox(width: 180, height: 18),
                        SizedBox(height: 10),
                        SkeletonBox(width: 110, height: 14),
                        SizedBox(height: 12),
                        SkeletonBox(width: double.infinity, height: 12),
                        SizedBox(height: 6),
                        SkeletonBox(width: 160, height: 12),
                      ],
                    ),
                  ),
                ],
              ),
            )
          else if (_errorMessage != null)
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: AppTheme.surfaceElevated,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppTheme.borderSubtle),
              ),
              child: Column(
                children: [
                  Text(
                    _errorMessage!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppTheme.textSecondary),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.tonal(
                    onPressed: _pickNext,
                    child: const Text('Thử lại'),
                  ),
                ],
              ),
            )
          else if (picked == null)
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: AppTheme.surfaceElevated,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppTheme.borderSubtle),
              ),
              child: const Text(
                'Không tìm thấy phim phù hợp. Hãy thử chọn tâm trạng khác.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppTheme.textSecondary),
              ),
            )
          else
            _buildPickedCard(context, picked),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _isLoading ? null : () => _pickNext(),
                  icon: const Icon(Icons.shuffle_rounded, size: 18),
                  label: const Text('Đổi phim khác'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: (_isLoading || picked == null)
                      ? null
                      : () => widget.onSelectTitle(picked, watchNow: true),
                  icon: const Icon(Icons.play_arrow_rounded, size: 20),
                  label: const Text('Xem ngay'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
