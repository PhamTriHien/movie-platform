part of 'home_screen.dart';

class _MoodQuickFilterBar extends StatelessWidget {
  const _MoodQuickFilterBar({
    required this.selectedMood,
    required this.hasMatches,
    required this.onSelectMood,
  });

  final String selectedMood;
  final bool hasMatches;
  final ValueChanged<String> onSelectMood;

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Row(
              children: [
                Icon(
                  Icons.mood_rounded,
                  size: 18,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  'Lọc theo tâm trạng',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 40,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: HomeViewModel.moodFilterOptions.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final mood = HomeViewModel.moodFilterOptions[index];
                return ChoiceChip(
                  label: Text(mood.label),
                  selected: selectedMood == mood.key,
                  onSelected: (_) => onSelectMood(mood.key),
                );
              },
            ),
          ),
          if (!hasMatches && selectedMood != 'all')
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: colors.surfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colorScheme.outline),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.movie_filter_outlined,
                      size: 20,
                      color: AppTheme.textSecondary,
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Chưa có danh mục phù hợp với tâm trạng này.',
                        style: TextStyle(
                          fontSize: 13,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => onSelectMood('all'),
                      child: const Text('Xem tất cả'),
                    ),
                  ],
                ),
              ),
            ),
        ],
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
    final colorScheme = Theme.of(context).colorScheme;
    final railArrowStyle = IconButton.styleFrom(
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      minimumSize: const Size(36, 36),
      padding: EdgeInsets.zero,
      foregroundColor: AppTheme.textPrimary,
      disabledForegroundColor: AppTheme.textSecondary,
    ).copyWith(
      side: WidgetStateProperty.resolveWith<BorderSide?>((states) {
        if (states.contains(WidgetState.focused)) {
          return BorderSide(color: colorScheme.primary, width: 2);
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
                color: colorScheme.primary,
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
