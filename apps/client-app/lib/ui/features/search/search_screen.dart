import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:go_router/go_router.dart';

import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../data/services/voice_search_service.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../app_router.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/skeleton_box.dart';
import '../../core/title_card.dart';
import '../../core/tv_focus_utils.dart';
import '../../core/vi_text_matcher.dart';
import 'search_view_model.dart';

class SearchScreen extends StatefulWidget {
  const SearchScreen({
    super.key,
    required this.catalogRepository,
    this.profileRepository,
    this.authSession,
    this.userSyncRepository,
    this.activityBus,
    this.voiceSearchService,
    this.routeTriggerEpoch = 0,
    this.initialQuery,
    this.initialSort,
    this.initialGenre,
    this.initialType,
    this.initialCountry,
    this.initialCategory,
    this.initialYear,
  });

  final CatalogRepository catalogRepository;
  final ProfileRepository? profileRepository;
  final AuthSessionPort? authSession;
  final UserSyncRepository? userSyncRepository;
  final UserActivityBus? activityBus;
  final VoiceSearchService? voiceSearchService;
  final int routeTriggerEpoch;
  final String? initialQuery;
  final String? initialSort;
  final String? initialGenre;
  final String? initialType;
  final String? initialCountry;
  final String? initialCategory;
  final int? initialYear;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen>
    with SingleTickerProviderStateMixin {
  late final SearchViewModel _viewModel;
  late final VoiceSearchService _voiceSearchService;
  late final AnimationController _voicePulseController;
  final _controller = TextEditingController();
  final _searchFocusNode = FocusNode();
  final _scrollController = ScrollController();
  final ValueNotifier<bool> _sortFocusedNotifier = ValueNotifier<bool>(false);
  bool _isVoiceSearchAvailable = false;
  bool _isListeningVoice = false;

  List<int> get _yearOptions {
    final currentYear = DateTime.now().year;
    final count = (currentYear - 1920 + 1).clamp(1, 300);
    return List<int>.generate(count, (i) => currentYear - i);
  }

  @override
  void initState() {
    super.initState();
    _voiceSearchService = widget.voiceSearchService ?? VoiceSearchService();
    _voicePulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    if (widget.initialQuery != null && widget.initialQuery!.trim().isNotEmpty) {
      _controller.text = widget.initialQuery!.trim();
    }
    _viewModel = SearchViewModel(
      catalogRepository: widget.catalogRepository,
      profileRepository: widget.profileRepository,
      authSession: widget.authSession,
      userSyncRepository: widget.userSyncRepository,
      activityBus: widget.activityBus,
    )..initialize(
        initialQuery: widget.initialQuery,
        initialSort: widget.initialSort,
        initialGenre: widget.initialGenre,
        initialType: widget.initialType,
        initialCountry: widget.initialCountry,
        initialCategory: widget.initialCategory,
        initialYear: widget.initialYear,
      );
    _scrollController.addListener(_onScroll);
    _probeVoiceSearchAvailability();
  }

  Future<void> _probeVoiceSearchAvailability() async {
    final available = await _voiceSearchService.isAvailable();
    if (!mounted) return;
    if (available != _isVoiceSearchAvailable) {
      setState(() => _isVoiceSearchAvailable = available);
    }
  }

  Future<void> _toggleVoiceSearch() async {
    if (_isListeningVoice) {
      _voiceSearchService.cancel();
      _voicePulseController.stop();
      _voicePulseController.reset();
      if (mounted) {
        setState(() => _isListeningVoice = false);
      }
      return;
    }
    setState(() => _isListeningVoice = true);
    if (!AppMotion.isReduced(context)) {
      _voicePulseController.repeat(reverse: true);
    }
    try {
      final transcript = await _voiceSearchService.listenOnce();
      if (!mounted) return;
      if (transcript != null && transcript.trim().isNotEmpty) {
        _applySearchTerm(transcript);
      }
    } finally {
      _voicePulseController.stop();
      _voicePulseController.reset();
      if (mounted) {
        setState(() => _isListeningVoice = false);
      }
    }
  }

  @override
  void didUpdateWidget(covariant SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.routeTriggerEpoch != oldWidget.routeTriggerEpoch ||
        widget.initialQuery != oldWidget.initialQuery ||
        widget.initialSort != oldWidget.initialSort ||
        widget.initialGenre != oldWidget.initialGenre ||
        widget.initialType != oldWidget.initialType ||
        widget.initialCountry != oldWidget.initialCountry ||
        widget.initialCategory != oldWidget.initialCategory ||
        widget.initialYear != oldWidget.initialYear) {
      _controller.text = widget.initialQuery?.trim() ?? '';
      _viewModel.initialize(
        initialQuery: widget.initialQuery,
        initialSort: widget.initialSort,
        initialGenre: widget.initialGenre,
        initialType: widget.initialType,
        initialCountry: widget.initialCountry,
        initialCategory: widget.initialCategory,
        initialYear: widget.initialYear,
      );
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 320) {
      _viewModel.loadMore();
    }
  }

  void _applySearchTerm(String term) {
    final trimmed = term.trim();
    _controller.value = TextEditingValue(
      text: trimmed,
      selection: TextSelection.collapsed(offset: trimmed.length),
    );
    _viewModel.selectSuggestion(trimmed);
    _searchFocusNode.unfocus();
  }

  Widget _buildTypeaheadDropdown() {
    final suggestions = _viewModel.suggestions;
    if (suggestions.isEmpty || _viewModel.query.trim().isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Material(
        color: AppTheme.surfaceElevated,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: AppTheme.borderHighlight),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < suggestions.length; i++) ...[
              if (i > 0)
                const Divider(height: 1, color: AppTheme.borderSubtle),
              InkWell(
                onTap: () => _applySearchTerm(suggestions[i]),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 11,
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.search,
                        size: 18,
                        color: AppTheme.textSecondary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          suggestions[i],
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Icon(
                        Icons.north_west_rounded,
                        size: 16,
                        color: AppTheme.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTrendingSection() {
    final trending = _viewModel.trending;
    if (_viewModel.query.trim().isNotEmpty ||
        _viewModel.suggestions.isNotEmpty ||
        trending.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Tìm kiếm phổ biến',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppTheme.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final term in trending)
                ActionChip(
                  avatar: const Icon(
                    Icons.trending_up_rounded,
                    size: 16,
                    color: AppTheme.primary,
                  ),
                  label: Text(term),
                  onPressed: () => _applySearchTerm(term),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDidYouMeanBanner() {
    final suggestion = _viewModel.didYouMean;
    final query = _viewModel.query.trim();
    if (_viewModel.isLoading ||
        suggestion == null ||
        query.isEmpty ||
        _viewModel.results.length >= 3 ||
        suggestion.toLowerCase() == query.toLowerCase()) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Material(
        color: AppTheme.surfaceElevated,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: AppTheme.primary.withValues(alpha: 0.45)),
        ),
        child: InkWell(
          onTap: () => _applySearchTerm(suggestion),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                const Icon(
                  Icons.search_rounded,
                  size: 18,
                  color: AppTheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      text: 'Có phải bạn muốn tìm: ',
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppTheme.textSecondary,
                      ),
                      children: [
                        TextSpan(
                          text: suggestion,
                          style: const TextStyle(
                            color: AppTheme.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const TextSpan(text: '?'),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _voiceSearchService.cancel();
    _voicePulseController.dispose();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchFocusNode.dispose();
    _controller.dispose();
    _sortFocusedNotifier.dispose();
    _viewModel.dispose();
    super.dispose();
  }

  Future<void> _openFilterSheet() async {
    await showAppAdaptiveSheet<void>(
      context: context,
      desktopWidth: 440,
      builder: (sheetContext) {
        final isDesktop = MediaQuery.sizeOf(sheetContext).width >= 720;
        if (isDesktop) {
          return _AdvancedFilterSheet(
            scrollController: null,
            viewModel: _viewModel,
            yearOptions: _yearOptions,
            onSelectHistoryTerm: (term) {
              _controller.text = term;
              _viewModel.selectHistoryQuery(term);
            },
          );
        }
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.78,
          minChildSize: 0.45,
          maxChildSize: 0.92,
          builder: (context, scrollController) {
            return _AdvancedFilterSheet(
              scrollController: scrollController,
              viewModel: _viewModel,
              yearOptions: _yearOptions,
              onSelectHistoryTerm: (term) {
                _controller.text = term;
                _viewModel.selectHistoryQuery(term);
              },
            );
          },
        );
      },
    );
  }

  List<Widget> _buildActiveFilterChips() {
    final chips = <Widget>[];

    if (_viewModel.selectedCategory != null) {
      final match = SearchViewModel.categoryOptions
          .where((c) => c.key == _viewModel.selectedCategory)
          .firstOrNull;
      chips.add(
        InputChip(
          label: Text(match?.label ?? _viewModel.selectedCategory!),
          onDeleted: () => _viewModel.setCategoryFilter(null),
        ),
      );
    }

    if (_viewModel.selectedType != null) {
      chips.add(
        InputChip(
          label: Text(
            _viewModel.selectedType == 'series' ? 'Phim bộ' : 'Phim lẻ',
          ),
          onDeleted: () => _viewModel.setTypeFilter(null),
        ),
      );
    }

    if (_viewModel.selectedGenre != null) {
      final match = _viewModel.genres.cast<Genre?>().firstWhere(
            (g) => g?.slug == _viewModel.selectedGenre,
            orElse: () => null,
          );
      chips.add(
        InputChip(
          label: Text(match?.name ?? _viewModel.selectedGenre!),
          onDeleted: _viewModel.clearGenre,
        ),
      );
    }

    if (_viewModel.selectedCountry != null) {
      final match = _viewModel.countries.cast<CountryOption?>().firstWhere(
            (c) => c?.slug == _viewModel.selectedCountry,
            orElse: () => null,
          );
      chips.add(
        InputChip(
          label: Text(match?.name ?? _viewModel.selectedCountry!),
          onDeleted: () => _viewModel.setCountryFilter(null),
        ),
      );
    }

    if (_viewModel.selectedYear != null) {
      chips.add(
        InputChip(
          label: Text('Năm ${_viewModel.selectedYear}'),
          onDeleted: () => _viewModel.setYearFilter(null),
        ),
      );
    }

    return chips;
  }

  bool _isLandscapeGrid({required bool includeResults}) {
    if (_viewModel.selectedCategory == 'archive' ||
        _viewModel.selectedCategory == 'ai' ||
        _viewModel.selectedCategory == 'indie') {
      return true;
    }
    if (!includeResults) return false;
    final items = _viewModel.results;
    return items.isNotEmpty && items.every((t) => t.isLandscapePoster);
  }

  SliverGridDelegateWithMaxCrossAxisExtent _buildGridDelegate(
    BuildContext context, {
    required bool isLandscape,
  }) {
    if (isLandscape) {
      final width = MediaQuery.sizeOf(context).width;
      return SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 280,
        mainAxisSpacing: 16,
        crossAxisSpacing: 16,
        childAspectRatio: width < 520 ? 1.0 : 1.15,
      );
    }
    return const SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 180,
      mainAxisSpacing: 16,
      crossAxisSpacing: 16,
      childAspectRatio: 0.56,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Tìm kiếm')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: ListenableBuilder(
              listenable: _viewModel,
              builder: (context, _) {
                final filterCount = _viewModel.activeFilterCount;
                final activeChips = _buildActiveFilterChips();

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: ValueListenableBuilder<TextEditingValue>(
                            valueListenable: _controller,
                            builder: (context, value, _) {
                              return TvTextFieldEscape(
                                controller: _controller,
                                focusNode: _searchFocusNode,
                                builder: (context, focusNode) => TextField(
                                  focusNode: focusNode,
                                  controller: _controller,
                                  onChanged: _viewModel.onQueryChanged,
                                  onSubmitted: (_) {
                                    _viewModel.submitSearch();
                                    FocusScope.of(context).focusInDirection(
                                      TraversalDirection.down,
                                    );
                                  },
                                  decoration: InputDecoration(
                                    hintText:
                                        'Nhập tên phim, diễn viên hoặc từ khóa...',
                                    prefixIcon: const Icon(Icons.search),
                                    suffixIcon: (value.text.isNotEmpty ||
                                            _isVoiceSearchAvailable)
                                        ? Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              if (value.text.isNotEmpty)
                                                IconButton(
                                                  tooltip: 'Xóa',
                                                  onPressed: () {
                                                    _controller.clear();
                                                    _viewModel
                                                        .onQueryChanged('');
                                                  },
                                                  icon: const Icon(Icons.clear),
                                                ),
                                              if (_isVoiceSearchAvailable)
                                                AnimatedBuilder(
                                                  animation:
                                                      _voicePulseController,
                                                  builder: (context, _) {
                                                    final pulse =
                                                        _isListeningVoice
                                                            ? 1.0 +
                                                                (_voicePulseController
                                                                        .value *
                                                                    0.18)
                                                            : 1.0;
                                                    return Transform.scale(
                                                      scale: pulse,
                                                      child: IconButton(
                                                        tooltip: _isListeningVoice
                                                            ? 'Đang nghe...'
                                                            : 'Tìm kiếm bằng giọng nói',
                                                        onPressed:
                                                            _toggleVoiceSearch,
                                                        icon: Icon(
                                                          _isListeningVoice
                                                              ? Icons.mic_rounded
                                                              : Icons
                                                                  .mic_none_rounded,
                                                          color: _isListeningVoice
                                                              ? AppTheme.primary
                                                              : null,
                                                        ),
                                                      ),
                                                    );
                                                  },
                                                ),
                                            ],
                                          )
                                        : null,
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                        const SizedBox(width: 10),
                        OutlinedButton.icon(
                          onPressed: _openFilterSheet,
                          icon: Badge(
                            isLabelVisible: filterCount > 0,
                            label: Text('$filterCount'),
                            backgroundColor: AppTheme.primary,
                            textColor: AppTheme.onPrimary,
                            child: const Icon(Icons.tune, size: 18),
                          ),
                          label: const Text('Bộ lọc'),
                        ),
                        const SizedBox(width: 8),
                        Focus(
                          canRequestFocus: false,
                          skipTraversal: true,
                          onFocusChange: (focused) {
                            if (_sortFocusedNotifier.value != focused) {
                              _sortFocusedNotifier.value = focused;
                            }
                          },
                          child: ValueListenableBuilder<bool>(
                            valueListenable: _sortFocusedNotifier,
                            builder: (context, sortFocused, child) =>
                                DecoratedBox(
                              position: DecorationPosition.foreground,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: sortFocused
                                      ? AppTheme.primary
                                      : AppTheme.borderSubtle,
                                  width: sortFocused ? 2.2 : 1,
                                ),
                              ),
                              child: child,
                            ),
                            child: Material(
                              color: AppTheme.surfaceElevated,
                              borderRadius: BorderRadius.circular(10),
                              clipBehavior: Clip.antiAlias,
                              child: PopupMenuButton<String>(
                                tooltip: 'Sắp xếp',
                                initialValue: _viewModel.selectedSort,
                                onSelected: _viewModel.setSort,
                                itemBuilder: (context) => [
                                  for (final opt in SearchViewModel.sortOptions)
                                    PopupMenuItem(
                                      value: opt.key,
                                      child: Row(
                                        children: [
                                          if (opt.key ==
                                              _viewModel.selectedSort)
                                            const Icon(
                                              Icons.check,
                                              size: 16,
                                              color: AppTheme.primary,
                                            )
                                          else
                                            const SizedBox(width: 16),
                                          const SizedBox(width: 8),
                                          Text(opt.label),
                                        ],
                                      ),
                                    ),
                                ],
                                child: SizedBox(
                                  height: 44,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(Icons.sort, size: 18),
                                        const SizedBox(width: 6),
                                        Text(
                                          SearchViewModel.sortOptions
                                              .firstWhere(
                                                (s) =>
                                                    s.key ==
                                                    _viewModel.selectedSort,
                                              )
                                              .label,
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    _buildTypeaheadDropdown(),
                    if (activeChips.isNotEmpty ||
                        _viewModel.selectedSort != 'latest') ...[
                      const SizedBox(height: 10),
                      SizedBox(
                        height: 36,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          children: [
                            for (final chip in activeChips) ...[
                              chip,
                              const SizedBox(width: 8),
                            ],
                            TextButton.icon(
                              onPressed: _viewModel.clearAllFilters,
                              icon: const Icon(Icons.clear_all, size: 16),
                              label: const Text('Xóa lọc'),
                            ),
                          ],
                        ),
                      ),
                    ],
                    _buildTrendingSection(),
                    _buildDidYouMeanBanner(),
                  ],
                );
              },
            ),
          ),
          Expanded(
            child: ListenableBuilder(
              listenable: _viewModel,
              builder: (context, _) {
                final Widget stateChild;
                if (_viewModel.isLoading) {
                  final isLandscapeLoading =
                      _isLandscapeGrid(includeResults: false);
                  stateChild = SkeletonPulseScope(
                    key: const ValueKey('search-loading'),
                    child: GridView.builder(
                      padding: const EdgeInsets.all(16),
                      physics: const NeverScrollableScrollPhysics(),
                      gridDelegate: _buildGridDelegate(
                        context,
                        isLandscape: isLandscapeLoading,
                      ),
                      itemCount: 12,
                      itemBuilder: (_, _) => TitleCardSkeleton(
                        width: double.infinity,
                        aspectRatio: isLandscapeLoading ? 16 / 9 : 2 / 3,
                      ),
                    ),
                  );
                } else if (_viewModel.errorMessage != null &&
                    _viewModel.results.isEmpty) {
                  stateChild = Center(
                    key: const ValueKey('search-error'),
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.cloud_off,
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
                            onPressed: _viewModel.search,
                            child: const Text('Thử lại'),
                          ),
                        ],
                      ),
                    ),
                  );
                } else if (_viewModel.results.isEmpty) {
                  stateChild = const Center(
                    key: ValueKey('search-empty'),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.search_off,
                          size: 48,
                          color: AppTheme.textSecondary,
                        ),
                        SizedBox(height: 12),
                        Text(
                          'Không tìm thấy phim phù hợp.',
                          style: TextStyle(color: AppTheme.textSecondary),
                        ),
                      ],
                    ),
                  );
                } else {
                  stateChild = CustomScrollView(
                    key: const ValueKey('search-results'),
                    controller: _scrollController,
                    scrollCacheExtent: const ScrollCacheExtent.pixels(320),
                    slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                        sliver: SliverToBoxAdapter(
                          child: Text(
                            'Tìm thấy ${_viewModel.total} kết quả',
                            style: const TextStyle(
                              fontSize: 13,
                              color: AppTheme.textSecondary,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                        sliver: () {
                          final isLandscape =
                              _isLandscapeGrid(includeResults: true);
                          return SliverGrid(
                            gridDelegate: _buildGridDelegate(
                              context,
                              isLandscape: isLandscape,
                            ),
                            delegate: SliverChildBuilderDelegate(
                              (context, index) {
                                final item = _viewModel.results[index];
                                return TitleCard(
                                  title: item,
                                  width: double.infinity,
                                  aspectRatio: isLandscape ? 16 / 9 : 2 / 3,
                                  onTap: () {
                                    _viewModel.recordHistoryForCurrentQuery();
                                    context.push(buildTitleRoute(item.slug));
                                  },
                                );
                              },
                              childCount: _viewModel.results.length,
                              addAutomaticKeepAlives: false,
                            ),
                          );
                        }(),
                      ),
                      if (_viewModel.hasMore)
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                          sliver: SliverToBoxAdapter(
                            child: Center(
                              child: _viewModel.isLoadingMore
                                  ? const Padding(
                                      padding: EdgeInsets.all(12),
                                      child: CircularProgressIndicator(),
                                    )
                                  : OutlinedButton(
                                      onPressed: _viewModel.loadMore,
                                      child: const Text('Tải thêm'),
                                    ),
                            ),
                          ),
                        ),
                    ],
                  );
                }

                return AppStateSwitcher(child: stateChild);
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _AdvancedFilterSheet extends StatefulWidget {
  const _AdvancedFilterSheet({
    required this.scrollController,
    required this.viewModel,
    required this.yearOptions,
    required this.onSelectHistoryTerm,
  });

  final ScrollController? scrollController;
  final SearchViewModel viewModel;
  final List<int> yearOptions;
  final ValueChanged<String> onSelectHistoryTerm;

  @override
  State<_AdvancedFilterSheet> createState() => _AdvancedFilterSheetState();
}

class _AdvancedFilterSheetState extends State<_AdvancedFilterSheet> {
  static const List<({String key, String label})> _typeOptions = [
    (key: 'movie', label: 'Phim lẻ'),
    (key: 'series', label: 'Phim bộ'),
  ];

  final TextEditingController _searchController = TextEditingController();
  String _unifiedQuery = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<Widget> _buildUnifiedSection(String title, List<Widget> chips) {
    if (chips.isEmpty) return const [];
    return [
      const SizedBox(height: 18),
      _FilterSectionTitle(title),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: chips,
      ),
    ];
  }

  List<Widget> _buildUnifiedMatches(
    SearchViewModel viewModel,
    List<Genre> safeGenres,
    List<({String key, String label})> safeCategories,
  ) {
    final matchingGenres = safeGenres
        .where((g) => matchesViQuery(_unifiedQuery, [g.name, g.slug]))
        .toList(growable: false);
    final matchingCountries = viewModel.countries
        .where((c) => matchesViQuery(_unifiedQuery, [c.name, c.slug]))
        .toList(growable: false);
    final matchingCategories = safeCategories
        .where((c) => matchesViQuery(_unifiedQuery, [c.label, c.key]))
        .toList(growable: false);
    final matchingTypes = _typeOptions
        .where((t) => matchesViQuery(_unifiedQuery, [t.label, t.key]))
        .toList(growable: false);
    final matchingYears = widget.yearOptions
        .where((y) => matchesViQuery(_unifiedQuery, ['$y']))
        .take(16)
        .toList(growable: false);

    final sections = <Widget>[
      ..._buildUnifiedSection('Thể loại', [
        for (final genre in matchingGenres)
          ChoiceChip(
            label: Text(genre.name),
            selected: viewModel.selectedGenre == genre.slug,
            onSelected: (_) => viewModel.setGenreFilter(genre.slug),
          ),
      ]),
      ..._buildUnifiedSection('Quốc gia', [
        for (final country in matchingCountries)
          ChoiceChip(
            label: Text(country.name),
            selected: viewModel.selectedCountry == country.slug,
            onSelected: (_) => viewModel.setCountryFilter(
              viewModel.selectedCountry == country.slug ? null : country.slug,
            ),
          ),
      ]),
      ..._buildUnifiedSection('Danh mục', [
        for (final cat in matchingCategories)
          ChoiceChip(
            label: Text(cat.label),
            selected: viewModel.selectedCategory == cat.key,
            onSelected: (_) => viewModel.setCategoryFilter(
              viewModel.selectedCategory == cat.key ? null : cat.key,
            ),
          ),
      ]),
      ..._buildUnifiedSection('Định dạng', [
        for (final type in matchingTypes)
          ChoiceChip(
            label: Text(type.label),
            selected: viewModel.selectedType == type.key,
            onSelected: (_) => viewModel.setTypeFilter(
              viewModel.selectedType == type.key ? null : type.key,
            ),
          ),
      ]),
      ..._buildUnifiedSection('Năm phát hành', [
        for (final year in matchingYears)
          ChoiceChip(
            label: Text('$year'),
            selected: viewModel.selectedYear == year,
            onSelected: (_) => viewModel.setYearFilter(
              viewModel.selectedYear == year ? null : year,
            ),
          ),
      ]),
    ];

    if (sections.isEmpty) {
      return const [
        Padding(
          padding: EdgeInsets.symmetric(vertical: 28),
          child: Center(
            child: Text(
              'Không tìm thấy mục lọc phù hợp',
              style: TextStyle(color: AppTheme.textSecondary),
            ),
          ),
        ),
      ];
    }
    return sections;
  }

  @override
  Widget build(BuildContext context) {
    final viewModel = widget.viewModel;
    final hasUnifiedQuery = normalizeViText(_unifiedQuery).isNotEmpty;

    return ListenableBuilder(
      listenable: viewModel,
      builder: (context, _) {
        final safeGenres = viewModel.isKidsMode
            ? viewModel.genres.where(isKidsSafeGenre).toList(growable: false)
            : viewModel.genres;
        final safeCategories = viewModel.isKidsMode
            ? SearchViewModel.categoryOptions
                .where((c) => c.key != 'archive')
                .toList(growable: false)
            : SearchViewModel.categoryOptions;
        final selectedYear = viewModel.selectedYear;
        final dropdownYears = selectedYear != null &&
                !widget.yearOptions.contains(selectedYear)
            ? [selectedYear, ...widget.yearOptions]
            : widget.yearOptions;

        return ListView(
          key: const ValueKey('search-filter-list'),
          controller: widget.scrollController,
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Bộ lọc nâng cao',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                if (viewModel.activeFilterCount > 0)
                  TextButton(
                    onPressed: viewModel.clearAllFilters,
                    child: const Text('Xóa lọc'),
                  ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TvTextFieldEscape(
              controller: _searchController,
              builder: (context, focusNode) => TextField(
                focusNode: focusNode,
                controller: _searchController,
                onChanged: (value) => setState(() => _unifiedQuery = value),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search),
                  hintText: 'Tìm thể loại, danh mục, quốc gia, năm...',
                  suffixIcon: _unifiedQuery.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _unifiedQuery = '');
                          },
                        )
                      : null,
                ),
              ),
            ),
            if (hasUnifiedQuery)
              ..._buildUnifiedMatches(viewModel, safeGenres, safeCategories)
            else ...[
              ValueListenableBuilder<List<String>>(
                valueListenable: viewModel.searchHistoryNotifier,
                builder: (context, history, _) {
                  if (history.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          const Text(
                            'Tìm kiếm gần đây',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                          const Spacer(),
                          TextButton(
                            onPressed: viewModel.clearHistory,
                            child: const Text('Xóa lịch sử'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final term in history)
                            InputChip(
                              label: Text(term),
                              onPressed: () {
                                widget.onSelectHistoryTerm(term);
                                Navigator.of(context).pop();
                              },
                              onDeleted: () =>
                                  viewModel.removeHistoryQuery(term),
                            ),
                        ],
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 18),
              const _FilterSectionTitle('Danh mục'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('Tất cả danh mục'),
                    selected: viewModel.selectedCategory == null,
                    onSelected: (_) => viewModel.setCategoryFilter(null),
                  ),
                  for (final cat in safeCategories)
                    ChoiceChip(
                      label: Text(cat.label),
                      selected: viewModel.selectedCategory == cat.key,
                      onSelected: (_) => viewModel.setCategoryFilter(cat.key),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              const _FilterSectionTitle('Định dạng'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('Tất cả'),
                    selected: viewModel.selectedType == null,
                    onSelected: (_) => viewModel.setTypeFilter(null),
                  ),
                  for (final type in _typeOptions)
                    ChoiceChip(
                      label: Text(type.label),
                      selected: viewModel.selectedType == type.key,
                      onSelected: (_) => viewModel.setTypeFilter(type.key),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              const _FilterSectionTitle('Năm phát hành'),
              const SizedBox(height: 10),
              DropdownButtonFormField<int?>(
                key: ValueKey('year-${viewModel.selectedYear}'),
                initialValue: viewModel.selectedYear,
                isDense: true,
                decoration: const InputDecoration(
                  labelText: 'Năm phát hành',
                ),
                items: [
                  const DropdownMenuItem<int?>(
                    value: null,
                    child: Text('Mọi năm'),
                  ),
                  for (final year in dropdownYears)
                    DropdownMenuItem<int?>(
                      value: year,
                      child: Text('$year'),
                    ),
                ],
                onChanged: viewModel.setYearFilter,
              ),
              if (viewModel.countries.isNotEmpty) ...[
                const SizedBox(height: 18),
                const _FilterSectionTitle('Quốc gia'),
                const SizedBox(height: 8),
                _FilterableChoiceChips<CountryOption>(
                  items: viewModel.countries,
                  collapsedLimit: 12,
                  allLabel: 'Mọi quốc gia',
                  expandUnitLabel: 'quốc gia',
                  searchHint: 'Lọc quốc gia...',
                  emptyLabel: 'Không tìm thấy quốc gia phù hợp',
                  maxExpandedHeight: 200,
                  hasSelection: viewModel.selectedCountry != null,
                  isSelected: (c) => c.slug == viewModel.selectedCountry,
                  labelOf: (c) => c.name,
                  searchFieldsOf: (c) => [c.name, c.slug],
                  onSelect: (c) => viewModel.setCountryFilter(
                    c == null || c.slug == viewModel.selectedCountry
                        ? null
                        : c.slug,
                  ),
                ),
              ],
              if (safeGenres.isNotEmpty) ...[
                const SizedBox(height: 18),
                const _FilterSectionTitle('Thể loại'),
                const SizedBox(height: 8),
                _FilterableChoiceChips<Genre>(
                  items: safeGenres,
                  collapsedLimit: 18,
                  allLabel: 'Mọi thể loại',
                  expandUnitLabel: 'thể loại',
                  searchHint: 'Lọc thể loại...',
                  emptyLabel: 'Không tìm thấy thể loại phù hợp',
                  maxExpandedHeight: 220,
                  hasSelection: viewModel.selectedGenre != null,
                  isSelected: (g) => g.slug == viewModel.selectedGenre,
                  labelOf: (g) => g.name,
                  searchFieldsOf: (g) => [g.name, g.slug],
                  onSelect: (g) => g == null
                      ? viewModel.clearGenre()
                      : viewModel.setGenreFilter(g.slug),
                ),
              ],
            ],
            const SizedBox(height: 24),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Áp dụng'),
            ),
          ],
        );
      },
    );
  }
}

class _FilterableChoiceChips<T> extends StatefulWidget {
  const _FilterableChoiceChips({
    required this.items,
    required this.collapsedLimit,
    required this.allLabel,
    required this.expandUnitLabel,
    required this.searchHint,
    required this.emptyLabel,
    required this.maxExpandedHeight,
    required this.hasSelection,
    required this.isSelected,
    required this.labelOf,
    required this.searchFieldsOf,
    required this.onSelect,
    this.isEnabled,
  });

  final List<T> items;
  final int collapsedLimit;
  final String allLabel;
  final String expandUnitLabel;
  final String searchHint;
  final String emptyLabel;
  final double maxExpandedHeight;
  final bool hasSelection;
  final bool Function(T item) isSelected;
  final bool Function(T item)? isEnabled;
  final String Function(T item) labelOf;
  final Iterable<String> Function(T item) searchFieldsOf;
  final ValueChanged<T?> onSelect;

  @override
  State<_FilterableChoiceChips<T>> createState() =>
      _FilterableChoiceChipsState<T>();
}

class _FilterableChoiceChipsState<T> extends State<_FilterableChoiceChips<T>> {
  bool _expanded = false;
  final TextEditingController _filterController = TextEditingController();
  String _filterQuery = '';

  @override
  void dispose() {
    _filterController.dispose();
    super.dispose();
  }

  List<T> _collapsedItems() {
    final selectedIndex = widget.items.indexWhere(widget.isSelected);
    if (selectedIndex >= widget.collapsedLimit) {
      return [
        widget.items[selectedIndex],
        ...widget.items.take(widget.collapsedLimit - 1),
      ];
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
        ChoiceChip(
          label: Text(widget.allLabel),
          selected: !widget.hasSelection,
          onSelected: (_) => widget.onSelect(null),
        ),
        for (final item in visibleItems)
          ChoiceChip(
            label: Text(widget.labelOf(item)),
            selected: widget.isSelected(item),
            onSelected: (widget.isEnabled?.call(item) ?? true)
                ? (_) => widget.onSelect(item)
                : null,
          ),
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

    final Widget content = (!canCollapse || !_expanded)
        ? chipsWrap
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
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
              ConstrainedBox(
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
            ],
          );

    return AnimatedSize(
      duration: AppMotion.duration(context, AppMotion.medium),
      curve: AppMotion.easeOut,
      alignment: Alignment.topLeft,
      child: content,
    );
  }
}

class _FilterSectionTitle extends StatelessWidget {
  const _FilterSectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: AppTheme.textSecondary,
      ),
    );
  }
}
