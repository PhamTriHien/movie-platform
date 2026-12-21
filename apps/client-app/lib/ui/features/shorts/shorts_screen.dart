import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/playback_repository.dart';
import '../../../data/repositories/review_repository.dart';
import '../../../data/repositories/shorts_repository.dart';
import '../../../domain/models/short_models.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../../player/app_player_engine.dart';
import '../../app_router.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/fade_in_network_image.dart';
import '../../core/proxied_image_url.dart';
import '../../core/tv_focus_utils.dart';
import 'shorts_action_rail.dart';
import 'shorts_sheets.dart';
import 'shorts_view_model.dart';

class ShortsScreen extends StatefulWidget {
  const ShortsScreen({
    super.key,
    required this.shortsRepository,
    required this.catalogRepository,
    required this.playbackRepository,
    required this.reviewRepository,
    required this.authSession,
    required this.playerEngineFactory,
    this.isTabActiveListenable,
    this.activityBus,
    this.viewModelOverride,
  });

  final ShortsRepository shortsRepository;
  final CatalogRepository catalogRepository;
  final PlaybackRepository playbackRepository;
  final ReviewRepository reviewRepository;
  final AuthSessionPort authSession;
  final AppPlayerEngine Function() playerEngineFactory;
  final ValueListenable<bool>? isTabActiveListenable;
  final UserActivityBus? activityBus;
  final ShortsViewModel? viewModelOverride;

  @override
  State<ShortsScreen> createState() => _ShortsScreenState();
}

class _ShortsScreenState extends State<ShortsScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const int _maxPrecachedPosters = 60;

  late final ShortsViewModel _viewModel;
  late final bool _ownsViewModel;
  late final PageController _pageController;
  final FocusNode _stageFocusNode = FocusNode(debugLabel: 'shorts-stage');
  final FocusNode _railFirstFocusNode = FocusNode(debugLabel: 'shorts-rail-0');
  final FocusScopeNode _railScopeNode = FocusScopeNode(debugLabel: 'shorts-rail');
  final LinkedHashSet<String> _precachedPosters = LinkedHashSet<String>();
  int _lastPrecacheIndex = -1;
  int _lastPrecacheItemCount = -1;

  late final AnimationController _heartAnimController;
  Offset? _doubleTapPosition;
  bool _synopsisExpanded = false;
  int _lastExpandedItemIndex = -1;
  DateTime? _lastWheelScrollAt;
  bool _isLifecycleActive = true;
  bool _sheetOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pageController = PageController();
    _heartAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 580),
    );
    if (widget.viewModelOverride != null) {
      _viewModel = widget.viewModelOverride!;
      _ownsViewModel = false;
    } else {
      _viewModel = ShortsViewModel(
        shortsRepository: widget.shortsRepository,
        catalogRepository: widget.catalogRepository,
        playbackRepository: widget.playbackRepository,
        reviewRepository: widget.reviewRepository,
        authSession: widget.authSession,
        playerEngineFactory: widget.playerEngineFactory,
        activityBus: widget.activityBus,
      );
      _ownsViewModel = true;
    }
    widget.isTabActiveListenable?.addListener(_syncActivation);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _syncActivation();
      }
    });
  }

  @override
  void didUpdateWidget(covariant ShortsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isTabActiveListenable != widget.isTabActiveListenable) {
      oldWidget.isTabActiveListenable?.removeListener(_syncActivation);
      widget.isTabActiveListenable?.addListener(_syncActivation);
      _syncActivation();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (_isLifecycleActive != active) {
      _isLifecycleActive = active;
      _syncActivation();
    }
  }

  void _syncActivation() {
    final tabActive = widget.isTabActiveListenable?.value ?? true;
    final effectiveActive = tabActive && _isLifecycleActive;
    unawaited(_viewModel.setTabActive(effectiveActive));
    if (effectiveActive && !_sheetOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _sheetOpen) return;
        final primary = FocusManager.instance.primaryFocus;
        if (primary == null ||
            primary == FocusManager.instance.rootScope ||
            (!_stageFocusNode.hasFocus && !_railScopeNode.hasFocus)) {
          _stageFocusNode.requestFocus();
        }
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.isTabActiveListenable?.removeListener(_syncActivation);
    _pageController.dispose();
    _stageFocusNode.dispose();
    _railFirstFocusNode.dispose();
    _railScopeNode.dispose();
    _heartAnimController.dispose();
    if (_ownsViewModel) {
      _viewModel.dispose();
    }
    super.dispose();
  }

  void _goToPage(int targetIndex) {
    if (!_pageController.hasClients) return;
    if (targetIndex < 0 || targetIndex >= _viewModel.items.length) return;
    unawaited(
      _pageController.animateToPage(
        targetIndex,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || _sheetOpen) return;
    final dy = event.scrollDelta.dy;
    if (dy.abs() < 12) return;
    final now = DateTime.now();
    if (_lastWheelScrollAt != null &&
        now.difference(_lastWheelScrollAt!) <
            const Duration(milliseconds: 280)) {
      return;
    }
    _lastWheelScrollAt = now;
    if (dy > 0) {
      _goToPage(_viewModel.currentIndex + 1);
    } else {
      _goToPage(_viewModel.currentIndex - 1);
    }
  }

  KeyEventResult _handleStageKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || _sheetOpen) return KeyEventResult.ignored;
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.channelDown ||
        key == LogicalKeyboardKey.pageDown) {
      if (_viewModel.currentIndex + 1 < _viewModel.items.length) {
        _goToPage(_viewModel.currentIndex + 1);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.channelUp ||
        key == LogicalKeyboardKey.pageUp) {
      if (_viewModel.currentIndex > 0) {
        _goToPage(_viewModel.currentIndex - 1);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.mediaPlayPause) {
      _viewModel.togglePlayPause();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      unawaited(_viewModel.toggleMute());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (_viewModel.currentItem != null) {
        _railFirstFocusNode.requestFocus();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _handleRailKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _stageFocusNode.requestFocus();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyM) {
      unawaited(_viewModel.toggleMute());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _showToast(String message) {
    if (!mounted || message.isEmpty) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Future<void> _handleSwitchTab(String tab) async {
    if (_viewModel.activeTab == tab && _viewModel.items.isNotEmpty) return;
    _synopsisExpanded = false;
    await _viewModel.switchTab(tab);
    if (_pageController.hasClients) {
      _pageController.jumpToPage(0);
    }
  }

  Future<void> _handleToggleLike({bool onlyLike = false}) async {
    final err = await _viewModel.toggleLike(onlyLikeIfNotLiked: onlyLike);
    if (err != null) {
      _showToast(err);
    }
  }

  Future<void> _handleToggleBookmark() async {
    final msg = await _viewModel.toggleBookmark();
    _showToast(msg);
  }

  Future<void> _handleOpenEpisodes(ShortVideoItem item) async {
    if (_sheetOpen) return;
    _sheetOpen = true;
    try {
      await showShortsEpisodesSheet(
        context: context,
        viewModel: _viewModel,
        item: item,
        onOpenDetail: () =>
            navigateAppRoute(context, buildTitleRoute(item.titleSlug)),
      );
    } finally {
      _sheetOpen = false;
      if (mounted && (widget.isTabActiveListenable?.value ?? true)) {
        _stageFocusNode.requestFocus();
      }
    }
  }

  Future<void> _handleOpenComments(ShortVideoItem item) async {
    if (_sheetOpen) return;
    _sheetOpen = true;
    try {
      await showShortsCommentsSheet(
        context: context,
        viewModel: _viewModel,
        item: item,
      );
    } finally {
      _sheetOpen = false;
      if (mounted && (widget.isTabActiveListenable?.value ?? true)) {
        _stageFocusNode.requestFocus();
      }
    }
  }

  void _handleDoubleTap(TapDownDetails details) {
    _doubleTapPosition = details.localPosition;
    _heartAnimController.forward(from: 0.0);
    unawaited(_handleToggleLike(onlyLike: true));
  }

  String _resolvePosterUrl(String rawUrl, {int? maxWidth}) {
    return resolveDisplayImageUrl(
          rawUrl,
          apiBaseUrl: widget.authSession.apiBaseUrl,
          maxWidth: maxWidth,
        ) ??
        '';
  }

  void _scheduleNeighborPosterPrecache(ShortsViewModel vm) {
    if (vm.items.isEmpty) return;
    if (_lastPrecacheIndex == vm.currentIndex &&
        _lastPrecacheItemCount == vm.items.length) {
      return;
    }
    _lastPrecacheIndex = vm.currentIndex;
    _lastPrecacheItemCount = vm.items.length;

    final urls = <String>[];
    for (var offset = 1; offset <= 2; offset += 1) {
      final nextIdx = vm.currentIndex + offset;
      if (nextIdx >= vm.items.length) break;
      final rawUrl = vm.items[nextIdx].displayPosterUrl;
      if (rawUrl.isEmpty) continue;
      final resolved = _resolvePosterUrl(rawUrl, maxWidth: 720);
      if (resolved.isEmpty || _precachedPosters.contains(resolved)) continue;
      urls.add(resolved);
    }
    if (urls.isEmpty) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final url in urls) {
        if (!_precachedPosters.add(url)) continue;
        while (_precachedPosters.length > _maxPrecachedPosters) {
          _precachedPosters.remove(_precachedPosters.first);
        }
        unawaited(
          precacheImage(
            NetworkImage(url),
            context,
            onError: (_, _) {},
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AppTheme.background,
      child: ListenableBuilder(
        listenable: _viewModel,
        builder: (context, _) {
          final vm = _viewModel;
          if (_lastExpandedItemIndex != vm.currentIndex) {
            _lastExpandedItemIndex = vm.currentIndex;
            _synopsisExpanded = false;
          }
          _scheduleNeighborPosterPrecache(vm);

          return LayoutBuilder(
            builder: (context, constraints) {
              final isWide = constraints.maxWidth >= 720;
              return Listener(
                onPointerSignal: _handlePointerSignal,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (isWide && (vm.currentItem?.displayPosterUrl.isNotEmpty ?? false))
                      Positioned.fill(
                        child: Opacity(
                          opacity: 0.16,
                          child: AnimatedSwitcher(
                            duration: AppMotion.duration(
                              context,
                              const Duration(milliseconds: 280),
                            ),
                            switchInCurve: AppMotion.easeOut,
                            switchOutCurve: Curves.easeOut,
                            layoutBuilder: (currentChild, previousChildren) =>
                                Stack(
                              fit: StackFit.expand,
                              children: [
                                ...previousChildren,
                                ?currentChild,
                              ],
                            ),
                            child: FadeInNetworkImage(
                              key: ValueKey(vm.currentItem!.displayPosterUrl),
                              url: _resolvePosterUrl(
                                vm.currentItem!.displayPosterUrl,
                                maxWidth: 480,
                              ),
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) =>
                                  const ColoredBox(color: AppTheme.background),
                            ),
                          ),
                        ),
                      ),
                    AppStateSwitcher(
                      slideOffsetY: 0.0,
                      child: _buildMainBody(vm, constraints, isWide),
                    ),
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: SafeArea(
                        bottom: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                          child: _TopShortsBar(
                            activeTab: vm.activeTab,
                            isLoading: vm.isLoading,
                            onSelectTab: _handleSwitchTab,
                            onRefresh: () => unawaited(vm.refreshFeed()),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildMainBody(
    ShortsViewModel vm,
    BoxConstraints constraints,
    bool isWide,
  ) {
    if (vm.isLoading && vm.items.isEmpty) {
      return Center(
        key: ValueKey('shorts-loading-${vm.activeTab}'),
        child: const CircularProgressIndicator(color: AppTheme.primary),
      );
    }

    if (vm.errorMessage != null && vm.items.isEmpty) {
      return Center(
        key: ValueKey('shorts-error-${vm.activeTab}'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.video_collection_outlined,
                size: 48,
                color: AppTheme.textSecondary,
              ),
              const SizedBox(height: 12),
              Text(
                vm.errorMessage!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 15,
                  color: AppTheme.textPrimary,
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => unawaited(vm.loadFeed(refresh: true)),
                child: const Text('Thử lại'),
              ),
            ],
          ),
        ),
      );
    }

    if (vm.items.isEmpty) {
      return Center(
        key: ValueKey('shorts-empty-${vm.activeTab}'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.play_circle_outline_rounded,
                size: 48,
                color: AppTheme.textSecondary,
              ),
              const SizedBox(height: 12),
              const Text(
                'Chưa có video ngắn nào trong mục này.',
                style: TextStyle(color: AppTheme.textSecondary),
              ),
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: () => unawaited(vm.refreshFeed()),
                child: const Text('Tải lại'),
              ),
            ],
          ),
        ),
      );
    }

    return PageView.builder(
      key: const ValueKey('shorts-feed'),
      controller: _pageController,
      scrollDirection: Axis.vertical,
      allowImplicitScrolling: true,
      itemCount: vm.items.length,
      onPageChanged: vm.onPageChanged,
      itemBuilder: (context, index) {
        final item = vm.items[index];
        final isActivePage = index == vm.currentIndex;
        final pageEngine = vm.engineForIndex(index);
        final pageSlotId = vm.engineSlotIdForIndex(index);

        if (!isWide) {
          return _buildMobilePage(
            vm,
            item,
            isActivePage,
            pageEngine,
            pageSlotId,
          );
        }
        return _buildDesktopPage(
          vm,
          item,
          constraints,
          isActivePage,
          pageEngine,
          pageSlotId,
        );
      },
    );
  }

  Widget _buildMobilePage(
    ShortsViewModel vm,
    ShortVideoItem item,
    bool isActivePage,
    AppPlayerEngine? pageEngine,
    int? pageSlotId,
  ) {
    final mediaFit = item.isVertical ? BoxFit.cover : BoxFit.contain;
    return Stack(
      fit: StackFit.expand,
      children: [
        _buildStageInteractiveLayer(
          vm: vm,
          item: item,
          mediaFit: mediaFit,
          isActivePage: isActivePage,
          pageEngine: pageEngine,
          pageSlotId: pageSlotId,
        ),
        _buildBottomScrim(),
        Positioned(
          right: 12,
          bottom: 34,
          child: SafeArea(
            top: false,
            child: _buildActionRail(vm, item, isActivePage),
          ),
        ),
        Positioned(
          left: 14,
          right: 76,
          bottom: 20,
          child: SafeArea(
            top: false,
            child: _buildMetadataColumn(vm, item, isActivePage),
          ),
        ),
        if (isActivePage)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: _ShortsProgressBar(viewModel: vm),
          ),
      ],
    );
  }

  Widget _buildDesktopPage(
    ShortsViewModel vm,
    ShortVideoItem item,
    BoxConstraints constraints,
    bool isActivePage,
    AppPlayerEngine? pageEngine,
    int? pageSlotId,
  ) {
    final isLandscapeClip = vm.activeTab == 'clips' || !item.isVertical;
    final maxStageHeight = (constraints.maxHeight - 88).clamp(320.0, 960.0);
    final availableWidth = (constraints.maxWidth - 130).clamp(320.0, 1280.0);

    final double frameWidth;
    final double frameHeight;
    if (isLandscapeClip) {
      final candidateW = availableWidth.clamp(360.0, 960.0);
      final candidateH = candidateW / (16 / 9);
      if (candidateH <= maxStageHeight) {
        frameWidth = candidateW;
        frameHeight = candidateH;
      } else {
        frameHeight = maxStageHeight;
        frameWidth = frameHeight * (16 / 9);
      }
    } else {
      final candidateH = maxStageHeight;
      final candidateW = (candidateH * (9 / 16)).clamp(320.0, 480.0);
      frameWidth = candidateW.clamp(320.0, availableWidth);
      frameHeight = (frameWidth / (9 / 16)).clamp(320.0, maxStageHeight);
    }

    final mediaFit = isLandscapeClip ? BoxFit.contain : BoxFit.cover;

    return Center(
      child: Padding(
        padding: const EdgeInsets.only(top: 56, bottom: 20),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Container(
              width: frameWidth,
              height: frameHeight,
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: AppTheme.borderSubtle),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x66000000),
                    blurRadius: 32,
                    offset: Offset(0, 12),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _buildStageInteractiveLayer(
                    vm: vm,
                    item: item,
                    mediaFit: mediaFit,
                    isActivePage: isActivePage,
                    pageEngine: pageEngine,
                    pageSlotId: pageSlotId,
                  ),
                  _buildBottomScrim(),
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 18,
                    child: _buildMetadataColumn(vm, item, isActivePage),
                  ),
                  if (isActivePage)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: _ShortsProgressBar(viewModel: vm),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 14),
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _buildActionRail(vm, item, isActivePage),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStageInteractiveLayer({
    required ShortsViewModel vm,
    required ShortVideoItem item,
    required BoxFit mediaFit,
    required bool isActivePage,
    required AppPlayerEngine? pageEngine,
    required int? pageSlotId,
  }) {
    final posterUrl = _resolvePosterUrl(item.displayPosterUrl, maxWidth: 720);
    return Focus(
      focusNode: isActivePage ? _stageFocusNode : null,
      autofocus: isActivePage && (widget.isTabActiveListenable?.value ?? true),
      canRequestFocus: isActivePage,
      onKeyEvent: isActivePage ? _handleStageKeyEvent : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: isActivePage ? vm.togglePlayPause : null,
        onDoubleTapDown: isActivePage ? _handleDoubleTap : null,
        onDoubleTap: isActivePage ? () {} : null,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Colors.black),
            if (posterUrl.isNotEmpty)
              FadeInNetworkImage(
                url: posterUrl,
                fit: mediaFit,
                errorBuilder: (_, _, _) =>
                    const ColoredBox(color: AppTheme.surfaceElevated),
              ),
            if (pageEngine != null && pageSlotId != null)
              IgnorePointer(
                ignoring: !isActivePage,
                child: pageEngine.buildVideoView(
                  key: ValueKey<String>('shorts-slot-$pageSlotId'),
                  fit: mediaFit,
                ),
              ),
            if (isActivePage)
              ValueListenableBuilder<PlayerSnapshot>(
                valueListenable: vm.playbackSnapshotNotifier,
                builder: (context, snapshot, _) {
                  if (vm.itemErrorMessage != null) {
                    return ColoredBox(
                      color: Colors.black54,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                vm.itemErrorMessage!,
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: Colors.white),
                              ),
                              const SizedBox(height: 12),
                              FilledButton(
                                onPressed: () => unawaited(vm.retryCurrentItem()),
                                child: const Text('Thử lại'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }
                  if (snapshot.isBuffering && !vm.isUserPaused) {
                    return const Center(
                      child: SizedBox(
                        width: 34,
                        height: 34,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.8,
                          color: AppTheme.primary,
                        ),
                      ),
                    );
                  }
                  return const SizedBox.shrink();
                },
              ),
            if (isActivePage)
              AnimatedSwitcher(
                duration: AppMotion.duration(
                  context,
                  const Duration(milliseconds: 170),
                ),
                switchInCurve: AppMotion.easeOut,
                switchOutCurve: Curves.easeOut,
                transitionBuilder: (child, animation) {
                  if (AppMotion.isReduced(context)) return child;
                  return FadeTransition(
                    opacity: animation,
                    child: ScaleTransition(
                      scale: Tween<double>(begin: 0.85, end: 1.0)
                          .animate(animation),
                      child: child,
                    ),
                  );
                },
                child: vm.showPlayPauseFeedback
                    ? Center(
                        key: ValueKey('pp-${vm.isUserPaused ? 'pause' : 'play'}'),
                        child: Container(
                          width: 68,
                          height: 68,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.black.withValues(alpha: 0.56),
                          ),
                          child: Icon(
                            vm.isUserPaused
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            size: 38,
                            color: Colors.white,
                          ),
                        ),
                      )
                    : const SizedBox.shrink(key: ValueKey('pp-off')),
              ),
            if (isActivePage &&
                (vm.isAutoplayMutedFallback || (vm.isMuted && vm.aiAutoplayBlocked)))
              Positioned(
                top: 72,
                left: 0,
                right: 0,
                child: Center(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => unawaited(vm.unmuteFromFallback()),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: AppTheme.primary.withValues(alpha: 0.75),
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.volume_up_rounded,
                            size: 16,
                            color: AppTheme.primary,
                          ),
                          SizedBox(width: 6),
                          Text(
                            'Chạm để bật tiếng',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            if (isActivePage)
              AnimatedBuilder(
                animation: _heartAnimController,
                builder: (context, _) {
                  final t = _heartAnimController.value;
                  if (t <= 0 || t >= 1 || _doubleTapPosition == null) {
                    return const SizedBox.shrink();
                  }
                  final scale = t < 0.35
                      ? 0.6 + (t / 0.35) * 0.65
                      : 1.25 - ((t - 0.35) / 0.65) * 0.15;
                  final opacity = t < 0.7 ? 1.0 : (1.0 - (t - 0.7) / 0.3);
                  return Positioned(
                    left: _doubleTapPosition!.dx - 44,
                    top: _doubleTapPosition!.dy - 44,
                    child: IgnorePointer(
                      child: Opacity(
                        opacity: opacity.clamp(0.0, 1.0),
                        child: Transform.scale(
                          scale: scale,
                          child: const Icon(
                            Icons.favorite_rounded,
                            size: 88,
                            color: Color(0xFFEF4444),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomScrim() {
    return const Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      height: 220,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0x00000000),
                Color(0x99000000),
                Color(0xD9000000),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildActionRail(
    ShortsViewModel vm,
    ShortVideoItem item,
    bool isActivePage,
  ) {
    final rail = ShortsActionRail(
      item: item,
      isSaved: isActivePage ? vm.isSavedCurrent : false,
      isMuted: vm.isMuted,
      isAiEnabled: isActivePage ? vm.isAiEnabled : false,
      isAiLoading: isActivePage ? vm.isAiLoading : false,
      firstFocusNode: isActivePage ? _railFirstFocusNode : null,
      onToggleLike: () => unawaited(_handleToggleLike()),
      onOpenComments: () => unawaited(_handleOpenComments(item)),
      onToggleBookmark: () => unawaited(_handleToggleBookmark()),
      onOpenEpisodes: () => unawaited(_handleOpenEpisodes(item)),
      onToggleAi: () => unawaited(vm.toggleAiSubtitlesAndDubbing()),
      onToggleMute: () => unawaited(vm.toggleMute()),
    );
    if (!isActivePage) return rail;
    return FocusScope(
      node: _railScopeNode,
      onKeyEvent: _handleRailKeyEvent,
      child: rail,
    );
  }

  Widget _buildMetadataColumn(
    ShortsViewModel vm,
    ShortVideoItem item,
    bool isActivePage,
  ) {
    final synopsis = item.synopsis?.trim() ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isActivePage)
          ValueListenableBuilder<String?>(
            valueListenable: vm.activeSubtitleNotifier,
            builder: (context, subtitle, _) {
              if (subtitle == null || subtitle.isEmpty) {
                return const SizedBox.shrink();
              }
              return Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                    color: Colors.white,
                  ),
                ),
              );
            },
          ),
        Text(
          item.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w800,
            color: Colors.white,
            shadows: [
              Shadow(color: Color(0xAA000000), blurRadius: 8),
            ],
          ),
        ),
        if (item.hasMultipleEpisodes) ...[
          const SizedBox(height: 6),
          InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: () => unawaited(_handleOpenEpisodes(item)),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppTheme.navIndicator,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: AppTheme.primary.withValues(alpha: 0.65),
                ),
              ),
              child: Text(
                item.episodeTotal > 1
                    ? '${item.episodeLabel}/${item.episodeTotal}'
                    : item.episodeLabel,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.primary,
                ),
              ),
            ),
          ),
        ],
        if (synopsis.isNotEmpty) ...[
          const SizedBox(height: 8),
          GestureDetector(
            onTap: () => setState(() => _synopsisExpanded = !_synopsisExpanded),
            child: AnimatedSize(
              duration: AppMotion.duration(context, AppMotion.medium),
              curve: AppMotion.easeOut,
              alignment: Alignment.topLeft,
              child: Text(
                synopsis,
                maxLines: _synopsisExpanded ? 6 : 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.38,
                  color: Colors.white.withValues(alpha: 0.9),
                ),
              ),
            ),
          ),
        ],
        if (item.hasMultipleEpisodes) ...[
          const SizedBox(height: 10),
          TvFocusable(
            borderRadius: BorderRadius.circular(999),
            ensureVisible: false,
            semanticLabel: 'Xem trọn bộ',
            onTap: () =>
                navigateAppRoute(context, buildTitleRoute(item.titleSlug)),
            builder: (_, _, isHovered) => Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: isHovered ? 0.24 : 0.16),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.25),
                ),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Xem trọn bộ',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                  SizedBox(width: 4),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 16,
                    color: Colors.white,
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _TopShortsBar extends StatelessWidget {
  const _TopShortsBar({
    required this.activeTab,
    required this.isLoading,
    required this.onSelectTab,
    required this.onRefresh,
  });

  final String activeTab;
  final bool isLoading;
  final ValueChanged<String> onSelectTab;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.56),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _TabPill(
                label: 'Phim ngắn',
                selected: activeTab == 'drama',
                onTap: () => onSelectTab('drama'),
              ),
              _TabPill(
                label: 'Clip & Phim',
                selected: activeTab == 'clips',
                onTap: () => onSelectTab('clips'),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        TvFocusable(
          borderRadius: BorderRadius.circular(999),
          ensureVisible: false,
          semanticLabel: 'Làm mới',
          onTap: isLoading ? null : onRefresh,
          builder: (_, _, isHovered) => AnimatedContainer(
            duration: AppMotion.duration(context, AppMotion.fast),
            curve: AppMotion.easeOut,
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.black.withValues(alpha: isHovered ? 0.72 : 0.52),
              border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
            ),
            alignment: Alignment.center,
            child: AnimatedRotation(
              turns: isLoading ? 1.0 : 0.0,
              duration: AppMotion.duration(
                context,
                const Duration(milliseconds: 420),
              ),
              curve: AppMotion.easeOut,
              child: const Icon(
                Icons.refresh_rounded,
                size: 18,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _TabPill extends StatelessWidget {
  const _TabPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      borderRadius: BorderRadius.circular(999),
      ensureVisible: false,
      onTap: onTap,
      builder: (_, _, _) => AnimatedContainer(
        duration: AppMotion.duration(context, const Duration(milliseconds: 200)),
        curve: AppMotion.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? AppTheme.primary : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: AnimatedDefaultTextStyle(
          duration: AppMotion.duration(
            context,
            const Duration(milliseconds: 200),
          ),
          curve: AppMotion.easeOut,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: selected ? AppTheme.onPrimary : Colors.white,
          ),
          child: Text(label),
        ),
      ),
    );
  }
}

class _ShortsProgressBar extends StatelessWidget {
  const _ShortsProgressBar({required this.viewModel});

  final ShortsViewModel viewModel;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<PlayerSnapshot>(
      valueListenable: viewModel.playbackSnapshotNotifier,
      builder: (context, snapshot, _) {
        final totalMs = snapshot.duration.inMilliseconds;
        final posMs = snapshot.position.inMilliseconds;
        final ratio = totalMs > 0 ? (posMs / totalMs).clamp(0.0, 1.0) : 0.0;
        final bufferedRatio = totalMs > 0
            ? (snapshot.bufferedPosition.inMilliseconds / totalMs)
                .clamp(0.0, 1.0)
            : 0.0;

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (details) {
            final box = context.findRenderObject() as RenderBox?;
            if (box == null || box.size.width <= 0) return;
            unawaited(
              viewModel.seekToFraction(details.localPosition.dx / box.size.width),
            );
          },
          child: SizedBox(
            height: 14,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Container(
                height: 3,
                color: Colors.white.withValues(alpha: 0.2),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: bufferedRatio,
                      child: ColoredBox(
                        color: Colors.white.withValues(alpha: 0.35),
                      ),
                    ),
                    FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: ratio,
                      child: const ColoredBox(color: AppTheme.primary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
