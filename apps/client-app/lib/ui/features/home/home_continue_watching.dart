part of 'home_screen.dart';

enum _ContinueWatchingAction {
  markCompleted,
  openDetail,
}

class _ContinueWatchingSection extends StatefulWidget {
  const _ContinueWatchingSection({
    required this.items,
    required this.onTapItem,
    required this.onDismissItem,
    required this.onMarkCompleted,
    required this.onOpenDetail,
  });

  final List<ContinueWatchingItem> items;
  final ValueChanged<ContinueWatchingItem> onTapItem;
  final ValueChanged<ContinueWatchingItem> onDismissItem;
  final ValueChanged<ContinueWatchingItem> onMarkCompleted;
  final ValueChanged<ContinueWatchingItem> onOpenDetail;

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
    final themeColors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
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
                          focusBorderColor: colorScheme.primary,
                          scaleOnFocus: 1.02,
                          ensureVisibleAlignment: 0.4,
                          trackHover: false,
                          semanticLabel: item.displayTitle,
                          onTap: () => widget.onTapItem(item),
                          builder: (_, _, _) => ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: themeColors.surface,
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
                                            placeholderColor:
                                                themeColors.surfaceElevated,
                                            errorBuilder: (_, _, _) =>
                                                ColoredBox(
                                              color: themeColors.surfaceElevated,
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
                                                ColoredBox(
                                              color: themeColors.surfaceElevated,
                                            ),
                                          )
                                        else
                                          ColoredBox(
                                            color: themeColors.surfaceElevated,
                                          ),
                                        ColoredBox(
                                          color: Colors.black
                                              .withValues(alpha: 0.25),
                                        ),
                                        Center(
                                          child: CircleAvatar(
                                            backgroundColor: Colors.black
                                                .withValues(alpha: 0.68),
                                            child: Icon(
                                              Icons.play_arrow_rounded,
                                              color: colorScheme.primary,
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
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            PopupMenuButton<_ContinueWatchingAction>(
                              tooltip: 'Tùy chọn nhanh',
                              padding: EdgeInsets.zero,
                              onSelected: (action) {
                                switch (action) {
                                  case _ContinueWatchingAction.markCompleted:
                                    widget.onMarkCompleted(item);
                                  case _ContinueWatchingAction.openDetail:
                                    widget.onOpenDetail(item);
                                }
                              },
                              itemBuilder: (context) => const [
                                PopupMenuItem<_ContinueWatchingAction>(
                                  value: _ContinueWatchingAction.markCompleted,
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.check_circle_outline_rounded,
                                        size: 18,
                                      ),
                                      SizedBox(width: 8),
                                      Text('Đánh dấu đã xem xong'),
                                    ],
                                  ),
                                ),
                                PopupMenuItem<_ContinueWatchingAction>(
                                  value: _ContinueWatchingAction.openDetail,
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.info_outline_rounded,
                                        size: 18,
                                      ),
                                      SizedBox(width: 8),
                                      Text('Xem chi tiết'),
                                    ],
                                  ),
                                ),
                              ],
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.68),
                                  shape: BoxShape.circle,
                                ),
                                child: const Padding(
                                  padding: EdgeInsets.all(4),
                                  child: Icon(
                                    Icons.more_vert_rounded,
                                    size: 15,
                                    color: AppTheme.textPrimary,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Tooltip(
                              message: 'Xóa khỏi danh sách tiếp tục xem',
                              child: TvFocusable(
                                borderRadius: BorderRadius.circular(999),
                                focusBorderWidth: 2.0,
                                focusBorderColor: colorScheme.primary,
                                ensureVisibleAlignment: 0.4,
                                trackHover: false,
                                semanticLabel:
                                    'Xóa khỏi danh sách tiếp tục xem',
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
                          ],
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
