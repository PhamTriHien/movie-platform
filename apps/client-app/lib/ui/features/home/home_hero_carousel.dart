part of 'home_screen.dart';

int _bucketHeroWidth(int px) {
  if (px <= 1280) return 1280;
  if (px <= 1600) return 1600;
  return 1920;
}

int? _resolveHeroCacheWidth(BuildContext context) {
  if (kIsWeb) return null;
  final width = MediaQuery.sizeOf(context).width;
  final safeWidth = width.isFinite && width > 0 ? width : 1280.0;
  final heroHeight = _resolveHeroHeight(safeWidth);
  final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
  return _bucketHeroWidth(
    math.max(safeWidth * dpr, heroHeight * dpr * (16 / 9)).round(),
  );
}

int? _resolveHeroWebMaxWidth(BuildContext context) {
  if (!kIsWeb) return null;
  final width = MediaQuery.sizeOf(context).width;
  final safeWidth = width.isFinite && width > 0 ? width : 1280.0;
  final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
  return _bucketHeroWidth(math.max(safeWidth * dpr, 1280.0).round());
}

class _HeroCarousel extends StatefulWidget {
  const _HeroCarousel({
    required this.items,
    required this.isVisible,
    required this.scrollController,
    required this.watchlistVersion,
    required this.loadingTrailerSlug,
    required this.isSaved,
    required this.onToggleSave,
    required this.onPlayNow,
    required this.onOpenTrailer,
    required this.onOpenDetail,
  });

  final List<TitleSummary> items;
  final ValueListenable<bool> isVisible;
  final ScrollController scrollController;
  final ValueListenable<int> watchlistVersion;
  final ValueListenable<String?> loadingTrailerSlug;
  final bool Function(String titleId) isSaved;
  final ValueChanged<TitleSummary> onToggleSave;
  final ValueChanged<TitleSummary> onPlayNow;
  final ValueChanged<TitleSummary> onOpenTrailer;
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
  bool _disableAnimations = false;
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
    _disableAnimations = MediaQuery.disableAnimationsOf(context);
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
      !_disableAnimations &&
      !MediaQuery.disableAnimationsOf(context) &&
      widget.isVisible.value &&
      !_hovered.value &&
      !_hasFocus &&
      widget.items.length > 1;

  void _syncAutoTimer() {
    if (!mounted) return;
    if (_tickerEnabled &&
        !_disableAnimations &&
        widget.isVisible.value &&
        widget.items.length > 1) {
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
    final cacheWidth = _resolveHeroCacheWidth(context);
    final webMaxWidth = _resolveHeroWebMaxWidth(context);
    final nextUrl = resolveDisplayImageUrl(
      nextTitle.backdropUrl ?? nextTitle.posterUrl,
      maxWidth: webMaxWidth,
      fit: kIsWeb ? 'inside' : null,
    );
    if (nextUrl == null || nextUrl.isEmpty) return;
    final ImageProvider provider = cacheWidth == null
        ? NetworkImage(nextUrl)
        : ResizeImage.resizeIfNeeded(cacheWidth, null, NetworkImage(nextUrl));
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
    final colorScheme = Theme.of(context).colorScheme;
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
                    loadingTrailerSlug: widget.loadingTrailerSlug,
                    isSaved: () => widget.isSaved(title.id),
                    onToggleSave: () => widget.onToggleSave(title),
                    onPlayNow: () => widget.onPlayNow(title),
                    onOpenTrailer: () => widget.onOpenTrailer(title),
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
                            focusBorderColor: colorScheme.primary,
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
                                      ? colorScheme.primary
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
    required this.loadingTrailerSlug,
    required this.isSaved,
    required this.onToggleSave,
    required this.onPlayNow,
    required this.onOpenTrailer,
    required this.onOpenDetail,
  });

  final TitleSummary title;
  final ScrollController scrollController;
  final ValueListenable<int> watchlistVersion;
  final ValueListenable<String?> loadingTrailerSlug;
  final bool Function() isSaved;
  final VoidCallback onToggleSave;
  final VoidCallback onPlayNow;
  final VoidCallback onOpenTrailer;
  final VoidCallback onOpenDetail;

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final safeWidth = width.isFinite && width > 0 ? width : 1280.0;
    final heroHeight = _resolveHeroHeight(safeWidth);
    final cacheWidth = _resolveHeroCacheWidth(context);
    final webMaxWidth = _resolveHeroWebMaxWidth(context);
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
            placeholderColor: themeColors.surfaceElevated,
            errorBuilder: (_, _, _) =>
                ColoredBox(color: themeColors.surfaceElevated),
          )
        : ColoredBox(color: themeColors.surfaceElevated);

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
                  themeColors.background.withValues(alpha: 0.92),
                  themeColors.background.withValues(alpha: 0.48),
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
                  themeColors.background.withValues(alpha: 0.2),
                  themeColors.background.withValues(alpha: 0.48),
                  themeColors.background,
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
                        onPressed: title.isUpcoming ? onOpenDetail : onPlayNow,
                        icon: Icon(
                          title.isUpcoming
                              ? Icons.info_outline_rounded
                              : Icons.play_arrow_rounded,
                        ),
                        label: Text(
                          title.isUpcoming ? 'Xem chi tiết' : 'Phát ngay',
                        ),
                      ),
                      ValueListenableBuilder<String?>(
                        valueListenable: loadingTrailerSlug,
                        builder: (context, loadingSlug, _) {
                          final isLoadingTrailer = loadingSlug == title.slug;
                          return OutlinedButton.icon(
                            onPressed: isLoadingTrailer ? null : onOpenTrailer,
                            icon: isLoadingTrailer
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.ondemand_video),
                            label: const Text('Trailer'),
                          );
                        },
                      ),
                      if (!title.isUpcoming)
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
                              color: saved ? colorScheme.primary : null,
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
