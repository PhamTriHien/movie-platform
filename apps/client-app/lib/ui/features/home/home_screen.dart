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
import '../../core/app_theme.dart';
import '../../core/fade_in_network_image.dart';
import '../../core/proxied_image_url.dart';
import '../../core/skeleton_box.dart';
import '../../core/title_card.dart';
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
    final heroHeight = _resolveHeroHeight(MediaQuery.sizeOf(context).width);
    final visible = _scrollController.offset < heroHeight;
    if (_heroVisible.value != visible) {
      _heroVisible.value = visible;
    }
  }

  @override
  void dispose() {
    widget.homeRetapSignal?.removeListener(_handleHomeRetap);
    _scrollController.removeListener(_onHomeScroll);
    _scrollController.dispose();
    _heroVisible.dispose();
    _viewModel.dispose();
    super.dispose();
  }

  String _resolveRailSeeAllRoute(String railKey) {
    switch (railKey) {
      case 'upcoming':
        return '/schedule?tab=upcoming';
      case 'theaters':
        return '/search?category=theaters';
      case 'vietnam':
        return '/search?category=vietnam';
      case 'international':
        return '/search?category=international';
      case 'movies':
        return '/search?type=movie';
      case 'series':
        return '/search?type=series';
      case 'animation':
        return '/search?category=animation';
      case 'tv-shows':
        return '/search?category=tv-shows';
      case 'archive':
        return '/search?category=archive';
      default:
        final hasMatchingSource =
            _viewModel.availableSources.any((src) => src.key == railKey);
        if (hasMatchingSource) {
          return '/search?source=${Uri.encodeQueryComponent(railKey)}';
        }
        final typeParam = _resolveRailTypeParam(railKey);
        if (typeParam != null) {
          return '/search?type=$typeParam';
        }
        if (railKey.isNotEmpty && railKey != 'latest') {
          return '/search?source=${Uri.encodeQueryComponent(railKey)}';
        }
        return '/search';
    }
  }

  String? _resolveRailTypeParam(String railKey) {
    final lower = railKey.toLowerCase();
    if (lower.contains('movie') ||
        lower.contains('phim-le') ||
        lower.contains('single')) {
      return 'movie';
    }
    if (lower.contains('series') || lower.contains('phim-bo')) {
      return 'series';
    }
    return null;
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
                      if (_viewModel.continueWatching.isNotEmpty)
                        SliverToBoxAdapter(
                          child: RepaintBoundary(
                            child: _ContinueWatchingSection(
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
                            builder: (context, _, _) => _SourceCategorySection(
                              sources: _viewModel.availableSources,
                              selectedSource: _viewModel.selectedLatestSource,
                              onSelectSource: _viewModel.selectLatestSource,
                              onSeeAll: () {
                                final source = _viewModel.selectedLatestSource;
                                if (source != null && source.isNotEmpty) {
                                  context.go(
                                    '/search?source=${Uri.encodeQueryComponent(source)}',
                                  );
                                } else {
                                  context.go('/search');
                                }
                              },
                            ),
                          ),
                        ),
                      ),
                      SliverToBoxAdapter(
                        child: RepaintBoundary(
                          child: ValueListenableBuilder<int>(
                            valueListenable: _viewModel.latestSectionVersion,
                            builder: (context, _, _) => _LatestHighlightSection(
                              sources: _viewModel.availableSources,
                              selectedCategory: _viewModel.selectedLatestCategory,
                              selectedSource: _viewModel.selectedLatestSource,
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
                                final source = _viewModel.selectedLatestSource;
                                if (source != null && source.isNotEmpty) {
                                  context.go(
                                    '/search?source=${Uri.encodeQueryComponent(source)}',
                                  );
                                } else if (_viewModel.selectedLatestCategory ==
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
                            return isLandscape ? 260.0 : 340.0;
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
                                onSeeAll: () => context.go(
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

              return AnimatedSwitcher(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 240),
                switchInCurve: Curves.easeOut,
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
                listenable: Listenable.merge([
                  _viewModel,
                  _viewModel.headerStateVersion,
                ]),
                builder: (context, _) => _FloatingHomeHeader(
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
    required this.onOpenSchedule,
    required this.onOpenNotifications,
    required this.onSearch,
    required this.onRefresh,
  });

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
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                AppTheme.background.withValues(alpha: 0.88),
                AppTheme.background.withValues(alpha: 0.45),
                Colors.transparent,
              ],
            ),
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
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: onTapBrand,
                        child: Row(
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

double _resolveHeroHeight(double width) {
  if (width >= 1000) return 440.0;
  if (width >= 720) return 360.0;
  return 300.0;
}

class _HeroCarousel extends StatefulWidget {
  const _HeroCarousel({
    required this.items,
    required this.isVisible,
    required this.isSaved,
    required this.onToggleSave,
    required this.onPlayNow,
    required this.onOpenDetail,
  });

  final List<TitleSummary> items;
  final ValueListenable<bool> isVisible;
  final bool Function(String titleId) isSaved;
  final ValueChanged<TitleSummary> onToggleSave;
  final ValueChanged<TitleSummary> onPlayNow;
  final ValueChanged<TitleSummary> onOpenDetail;

  @override
  State<_HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<_HeroCarousel> {
  final PageController _pageController = PageController();
  final ValueNotifier<bool> _hovered = ValueNotifier<bool>(false);
  Timer? _autoTimer;
  int _currentIndex = 0;

  @override
  void initState() {
    super.initState();
    widget.isVisible.addListener(_onVisibilityChanged);
    if (widget.isVisible.value) {
      _startAutoTimer();
    }
  }

  @override
  void didUpdateWidget(covariant _HeroCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isVisible != widget.isVisible) {
      oldWidget.isVisible.removeListener(_onVisibilityChanged);
      widget.isVisible.addListener(_onVisibilityChanged);
      _onVisibilityChanged();
    }
    if (_currentIndex >= widget.items.length) {
      _currentIndex = 0;
    }
  }

  void _onVisibilityChanged() {
    if (!mounted) return;
    if (widget.isVisible.value) {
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
    _autoTimer = Timer.periodic(const Duration(seconds: 7), (_) {
      if (!mounted ||
          !widget.isVisible.value ||
          _hovered.value ||
          widget.items.length <= 1) {
        return;
      }
      if (!_pageController.hasClients) return;
      final next = (_currentIndex + 1) % widget.items.length;
      _pageController.animateToPage(
        next,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _goToPage(int index) {
    if (!_pageController.hasClients || widget.items.isEmpty) return;
    final wrapped =
        ((index % widget.items.length) + widget.items.length) % widget.items.length;
    _pageController.animateToPage(
      wrapped,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void dispose() {
    widget.isVisible.removeListener(_onVisibilityChanged);
    _autoTimer?.cancel();
    _hovered.dispose();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final heroHeight = _resolveHeroHeight(width);
    final showArrows = width >= 720 && widget.items.length > 1;

    return MouseRegion(
      onEnter: (_) => _hovered.value = true,
      onExit: (_) => _hovered.value = false,
      child: SizedBox(
        height: heroHeight,
        width: double.infinity,
        child: Stack(
          children: [
            PageView.builder(
              controller: _pageController,
              itemCount: widget.items.length,
              onPageChanged: (index) {
                setState(() => _currentIndex = index);
              },
              itemBuilder: (context, index) {
                final title = widget.items[index];
                return _HeroSlide(
                  title: title,
                  isSaved: widget.isSaved(title.id),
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
                    builder: (context, isHovered, _) =>
                        TweenAnimationBuilder<double>(
                      tween: Tween<double>(end: isHovered ? 1.0 : 0.0),
                      duration: const Duration(milliseconds: 180),
                      builder: (context, t, _) {
                        return IconButton.filledTonal(
                          tooltip: 'Trước',
                          onPressed: () => _goToPage(_currentIndex - 1),
                          style: IconButton.styleFrom(
                            backgroundColor: Color.lerp(
                              Colors.black.withValues(alpha: 0.22),
                              Colors.black.withValues(alpha: 0.62),
                              t,
                            ),
                            foregroundColor: Color.lerp(
                              AppTheme.textPrimary.withValues(alpha: 0.55),
                              AppTheme.textPrimary,
                              t,
                            ),
                          ),
                          icon: const Icon(Icons.chevron_left),
                        );
                      },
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
                    builder: (context, isHovered, _) =>
                        TweenAnimationBuilder<double>(
                      tween: Tween<double>(end: isHovered ? 1.0 : 0.0),
                      duration: const Duration(milliseconds: 180),
                      builder: (context, t, _) {
                        return IconButton.filledTonal(
                          tooltip: 'Tiếp',
                          onPressed: () => _goToPage(_currentIndex + 1),
                          style: IconButton.styleFrom(
                            backgroundColor: Color.lerp(
                              Colors.black.withValues(alpha: 0.22),
                              Colors.black.withValues(alpha: 0.62),
                              t,
                            ),
                            foregroundColor: Color.lerp(
                              AppTheme.textPrimary.withValues(alpha: 0.55),
                              AppTheme.textPrimary,
                              t,
                            ),
                          ),
                          icon: const Icon(Icons.chevron_right),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ],
            if (widget.items.length > 1)
              Positioned(
                right: width >= 720 ? 28 : 16,
                bottom: 20,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < widget.items.length; i++)
                      GestureDetector(
                        onTap: () => _goToPage(i),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          margin: const EdgeInsets.symmetric(horizontal: 3),
                          width: i == _currentIndex ? 22 : 8,
                          height: 6,
                          decoration: BoxDecoration(
                            color: i == _currentIndex
                                ? AppTheme.primary
                                : Colors.white.withValues(alpha: 0.35),
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _HeroSlide extends StatelessWidget {
  const _HeroSlide({
    required this.title,
    required this.isSaved,
    required this.onToggleSave,
    required this.onPlayNow,
    required this.onOpenDetail,
  });

  final TitleSummary title;
  final bool isSaved;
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
        : math
            .max(safeWidth * dpr, heroHeight * dpr * (16 / 9))
            .round()
            .clamp(1280, 1920);
    final webMaxWidth = kIsWeb
        ? math.max(safeWidth * dpr, 1280.0).round().clamp(1280, 1920)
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

    return Stack(
      fit: StackFit.expand,
      children: [
        if (imageUrl != null)
          FadeInNetworkImage(
            url: imageUrl,
            fit: BoxFit.cover,
            cacheWidth: cacheWidth,
            filterQuality: FilterQuality.medium,
            errorBuilder: (_, _, _) =>
                const ColoredBox(color: AppTheme.surfaceElevated),
          )
        else
          const ColoredBox(color: AppTheme.surfaceElevated),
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
                      OutlinedButton.icon(
                        onPressed: onToggleSave,
                        icon: Icon(
                          isSaved ? Icons.bookmark : Icons.bookmark_border,
                          color: isSaved ? AppTheme.primary : null,
                        ),
                        label: Text(isSaved ? 'Đã lưu' : 'Lưu'),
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
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollBy(double delta) {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    final target = (_scrollController.offset + delta)
        .clamp(0.0, position.maxScrollExtent);
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 720;
    final int? cacheWidth = kIsWeb
        ? null
        : (240 * MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0))
            .round()
            .clamp(480, 960);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _RailHeader(
          title: 'Tiếp tục xem',
          showChevrons: isWide,
          onPrevious: () => _scrollBy(-440),
          onNext: () => _scrollBy(440),
        ),
        SizedBox(
          height: 204,
          child: ListView.builder(
            controller: _scrollController,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemExtent: 252,
            scrollCacheExtent: const ScrollCacheExtent.pixels(180),
            addAutomaticKeepAlives: false,
            addRepaintBoundaries: false,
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
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: AppTheme.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppTheme.borderSubtle),
                      ),
                      child: Material(
                        type: MaterialType.transparency,
                        child: InkWell(
                          onTap: () => widget.onTapItem(item),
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
                                      color:
                                          Colors.black.withValues(alpha: 0.25),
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
                                    Positioned(
                                      top: 6,
                                      right: 6,
                                      child: Tooltip(
                                        message:
                                            'Xóa khỏi danh sách tiếp tục xem',
                                        child: Material(
                                          color: Colors.black
                                              .withValues(alpha: 0.68),
                                          shape: const CircleBorder(),
                                          child: InkWell(
                                            customBorder: const CircleBorder(),
                                            onTap: () =>
                                                widget.onDismissItem(item),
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
                              LinearProgressIndicator(
                                value: item.progressRatio,
                                minHeight: 3,
                              ),
                              Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(10, 8, 10, 8),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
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
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

String _formatCatalogSourceLabel(CatalogSourceOption source) {
  final lowerKey = source.key.toLowerCase();
  final lowerLabel = source.label.toLowerCase();
  if (lowerKey.contains('movielens') ||
      lowerKey == 'international' ||
      lowerLabel.contains('movielens')) {
    return 'Kinh điển quốc tế';
  }
  return source.label.isNotEmpty ? source.label : source.key;
}

class _SourceCategorySection extends StatefulWidget {
  const _SourceCategorySection({
    required this.sources,
    required this.selectedSource,
    required this.onSelectSource,
    required this.onSeeAll,
  });

  final List<CatalogSourceOption> sources;
  final String? selectedSource;
  final ValueChanged<String?> onSelectSource;
  final VoidCallback onSeeAll;

  @override
  State<_SourceCategorySection> createState() => _SourceCategorySectionState();
}

class _SourceCategorySectionState extends State<_SourceCategorySection> {
  static const int _collapsedSubSourceLimit = 18;

  String? _selectedFamily;
  bool _expanded = false;
  final TextEditingController _filterController = TextEditingController();
  String _filterQuery = '';

  @override
  void dispose() {
    _filterController.dispose();
    super.dispose();
  }

  List<CatalogSourceOption> _rootOrFeaturedSources() {
    final featured = <CatalogSourceOption>[];
    final roots = <CatalogSourceOption>[];
    for (final src in widget.sources) {
      if (src.isFeatured) {
        featured.add(src);
      } else if (src.parentSource == null) {
        roots.add(src);
      }
    }
    final combined = <CatalogSourceOption>[...featured, ...roots];
    final base = combined.isNotEmpty ? combined : widget.sources;
    final activeKey = widget.selectedSource;
    if (activeKey != null && !base.any((s) => s.key == activeKey)) {
      final selectedMatch = widget.sources
          .cast<CatalogSourceOption?>()
          .firstWhere((s) => s?.key == activeKey, orElse: () => null);
      if (selectedMatch != null) {
        return [selectedMatch, ...base];
      }
    }
    return base;
  }

  List<CatalogSourceOption> _collapsedItems(List<CatalogSourceOption> pool) {
    final selectedIndex =
        pool.indexWhere((s) => s.key == widget.selectedSource);
    if (selectedIndex >= _collapsedSubSourceLimit) {
      return [
        pool[selectedIndex],
        ...pool.take(_collapsedSubSourceLimit - 1),
      ];
    }
    return pool.take(_collapsedSubSourceLimit).toList(growable: false);
  }

  List<CatalogSourceOption> _filteredItems(List<CatalogSourceOption> pool) {
    if (normalizeViText(_filterQuery).isEmpty) {
      return pool;
    }
    return pool
        .where(
          (src) => matchesViQuery(
            _filterQuery,
            [_formatCatalogSourceLabel(src), src.key],
          ),
        )
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.sources.isEmpty) {
      return const SizedBox.shrink();
    }

    final hasFamilyMetadata = widget.sources.any(
      (s) => s.family != null && s.family!.trim().isNotEmpty,
    );
    if (!hasFamilyMetadata) {
      return _CollapsibleChipSection<CatalogSourceOption>(
        title: 'Nguồn phim',
        items: widget.sources,
        collapsedLimit: 18,
        expandUnitLabel: 'nguồn',
        searchHint: 'Lọc ${widget.sources.length} nguồn phim...',
        emptyLabel: 'Không tìm thấy nguồn phù hợp',
        maxExpandedHeight: 260,
        onSeeAll: widget.onSeeAll,
        isSelected: (src) => src.key == widget.selectedSource,
        searchFieldsOf: (src) => [_formatCatalogSourceLabel(src), src.key],
        leadingChip: ChoiceChip(
          label: const Text('Tất cả'),
          selected: widget.selectedSource == null,
          onSelected: (_) => widget.onSelectSource(null),
        ),
        chipBuilder: (context, src) => ChoiceChip(
          label: Text(_formatCatalogSourceLabel(src)),
          selected: widget.selectedSource == src.key,
          onSelected: (_) => widget.onSelectSource(src.key),
        ),
      );
    }

    final groups = groupCatalogSourcesByFamily(widget.sources);
    final activeFamilyKey =
        groups.any((g) => g.family == _selectedFamily) ? _selectedFamily : null;
    final activeGroup = activeFamilyKey == null
        ? null
        : groups.firstWhere((g) => g.family == activeFamilyKey);

    final subPool = activeGroup != null
        ? activeGroup.sources
        : _rootOrFeaturedSources();
    final canCollapse = subPool.length > _collapsedSubSourceLimit;
    final visibleSubs = !canCollapse
        ? subPool
        : (_expanded ? _filteredItems(subPool) : _collapsedItems(subPool));

    final subChipsWrap = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final src in visibleSubs)
          ChoiceChip(
            label: Text(_formatCatalogSourceLabel(src)),
            selected: widget.selectedSource == src.key,
            onSelected: (_) => widget.onSelectSource(src.key),
          ),
        if (canCollapse && !_expanded)
          ActionChip(
            avatar: const Icon(Icons.expand_more, size: 16),
            label: Text('+${subPool.length - visibleSubs.length} nguồn'),
            onPressed: () => setState(() => _expanded = true),
          ),
        if (canCollapse && _expanded)
          ActionChip(
            avatar: const Icon(Icons.expand_less, size: 16),
            label: const Text('Thu gọn'),
            onPressed: () {
              _filterController.clear();
              setState(() {
                _filterQuery = '';
                _expanded = false;
              });
            },
          ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _RailHeader(
          title: 'Nguồn phim',
          showChevrons: false,
          onPrevious: () {},
          onNext: () {},
          onSeeAll: widget.onSeeAll,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                label: const Text('Tất cả'),
                selected:
                    activeFamilyKey == null && widget.selectedSource == null,
                onSelected: (_) {
                  _filterController.clear();
                  setState(() {
                    _selectedFamily = null;
                    _filterQuery = '';
                    _expanded = false;
                  });
                  widget.onSelectSource(null);
                },
              ),
              for (final group in groups)
                ChoiceChip(
                  label: Text(
                    group.sources.length > 1
                        ? '${group.label} (${group.sources.length})'
                        : group.label,
                  ),
                  selected: activeFamilyKey == group.family,
                  onSelected: (_) {
                    _filterController.clear();
                    setState(() {
                      _selectedFamily =
                          activeFamilyKey == group.family ? null : group.family;
                      _filterQuery = '';
                      _expanded = false;
                    });
                  },
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (canCollapse && _expanded) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 360),
                      child: TextField(
                        controller: _filterController,
                        onChanged: (v) => setState(() => _filterQuery = v),
                        decoration: InputDecoration(
                          isDense: true,
                          prefixIcon: const Icon(Icons.search, size: 18),
                          hintText: 'Lọc ${subPool.length} nguồn phim...',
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
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 220),
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          subChipsWrap,
                          if (visibleSubs.isEmpty)
                            const Padding(
                              padding: EdgeInsets.only(top: 10),
                              child: Text(
                                'Không tìm thấy nguồn phù hợp',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: AppTheme.textSecondary,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ] else
                  subChipsWrap,
              ],
            ),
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
        if (canCollapse && _expanded) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: TextField(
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
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: widget.maxExpandedHeight),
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
        ] else
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: chipsWrap,
          ),
      ],
    );
  }
}

class _LatestHighlightSection extends StatefulWidget {
  const _LatestHighlightSection({
    required this.sources,
    required this.selectedCategory,
    required this.selectedSource,
    required this.items,
    required this.isLoading,
    required this.errorMessage,
    required this.onSelectCategory,
    required this.onRetry,
    required this.onTapTitle,
    required this.onSeeAll,
  });

  final List<CatalogSourceOption> sources;
  final String selectedCategory;
  final String? selectedSource;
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
  final ScrollController _scrollController = ScrollController();

  @override
  void didUpdateWidget(covariant _LatestHighlightSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedCategory != widget.selectedCategory ||
        oldWidget.selectedSource != widget.selectedSource) {
      if (_scrollController.hasClients && _scrollController.offset != 0) {
        _scrollController.jumpTo(0);
      }
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollBy(double delta) {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    final target = (_scrollController.offset + delta)
        .clamp(0.0, position.maxScrollExtent);
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  String _resolveHeaderTitle() {
    final activeKey = widget.selectedSource;
    if (activeKey == null || activeKey.isEmpty) {
      return 'Phim mới nhất';
    }
    final match = widget.sources.cast<CatalogSourceOption?>().firstWhere(
          (src) => src?.key == activeKey,
          orElse: () => null,
        );
    final label =
        match != null ? _formatCatalogSourceLabel(match) : activeKey;
    return 'Phim mới nhất · $label';
  }

  bool _isLandscapeSelection() {
    final activeKey = widget.selectedSource;
    if (activeKey != null && activeKey.isNotEmpty) {
      final match = widget.sources.cast<CatalogSourceOption?>().firstWhere(
            (src) => src?.key == activeKey,
            orElse: () => null,
          );
      if (match?.posterAspect == 'landscape') {
        return true;
      }
    }
    return widget.selectedSource == null && widget.selectedCategory == 'archive';
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 720;
    final isLandscapeLoading = _isLandscapeSelection();
    final isLandscapeLoaded = isLandscapeLoading ||
        (widget.items.isNotEmpty &&
            widget.items.every((t) => t.isLandscapePoster));
    final Widget latestContent;
    if (widget.isLoading) {
      latestContent = SizedBox(
        key: const ValueKey('latest-loading'),
        height: isLandscapeLoading ? 204 : 284,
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
          'latest-items-${widget.selectedSource ?? widget.selectedCategory}',
        ),
        height: isLandscapeLoaded ? 204 : 284,
        child: ListView.builder(
          controller: _scrollController,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          scrollDirection: Axis.horizontal,
          itemExtent: isLandscapeLoaded ? 252 : 160,
          scrollCacheExtent: const ScrollCacheExtent.pixels(180),
          addAutomaticKeepAlives: false,
          addRepaintBoundaries: false,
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
          onSeeAll: widget.onSeeAll,
          onPrevious: () => _scrollBy(-480),
          onNext: () => _scrollBy(480),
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
                  selected: widget.selectedSource == null &&
                      widget.selectedCategory == cat.key,
                  onSelected: (_) => widget.onSelectCategory(cat.key),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 200),
          switchInCurve: Curves.easeOut,
          child: latestContent,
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
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollBy(double delta) {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    final target = (_scrollController.offset + delta)
        .clamp(0.0, position.maxScrollExtent);
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final isWide = MediaQuery.sizeOf(context).width >= 720;
    final cardWidth = widget.isLandscape ? 240.0 : 148.0;
    final cardAspect = widget.isLandscape ? 16 / 9 : 2 / 3;
    final listHeight = widget.isLandscape ? 204.0 : 284.0;
    final itemExtent = widget.isLandscape ? 252.0 : 160.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _RailHeader(
          title: widget.title,
          showChevrons: isWide,
          onSeeAll: widget.onSeeAll,
          seeAllLabel: widget.seeAllLabel,
          onPrevious: () => _scrollBy(-480),
          onNext: () => _scrollBy(480),
        ),
        SizedBox(
          height: listHeight,
          child: ListView.builder(
            controller: _scrollController,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemExtent: itemExtent,
            scrollCacheExtent: const ScrollCacheExtent.pixels(180),
            addAutomaticKeepAlives: false,
            addRepaintBoundaries: false,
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
    this.onSeeAll,
    this.seeAllLabel = 'Xem tất cả',
  });

  final String title;
  final bool showChevrons;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback? onSeeAll;
  final String seeAllLabel;

  @override
  Widget build(BuildContext context) {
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
              IconButton.outlined(
                tooltip: 'Cuộn sang trái',
                onPressed: onPrevious,
                visualDensity: VisualDensity.compact,
                style: IconButton.styleFrom(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  minimumSize: const Size(36, 36),
                  padding: EdgeInsets.zero,
                  side: const BorderSide(color: AppTheme.borderSubtle),
                  foregroundColor: AppTheme.textPrimary,
                ),
                icon: const Icon(Icons.chevron_left, size: 20),
              ),
              const SizedBox(width: 6),
              IconButton.outlined(
                tooltip: 'Cuộn sang phải',
                onPressed: onNext,
                visualDensity: VisualDensity.compact,
                style: IconButton.styleFrom(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  minimumSize: const Size(36, 36),
                  padding: EdgeInsets.zero,
                  side: const BorderSide(color: AppTheme.borderSubtle),
                  foregroundColor: AppTheme.textPrimary,
                ),
                icon: const Icon(Icons.chevron_right, size: 20),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
