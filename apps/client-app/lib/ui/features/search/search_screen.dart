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

part 'search_filter_sheet.dart';
part 'search_typeahead_panel.dart';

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
  final _firstSuggestionFocusNode = FocusNode();
  final _resultsFocusNode = FocusNode(
    canRequestFocus: false,
    skipTraversal: true,
  );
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

  bool _moveFocusDownFromSearch() {
    if (_viewModel.suggestions.isNotEmpty &&
        _viewModel.query.trim().isNotEmpty &&
        _firstSuggestionFocusNode.canRequestFocus) {
      _firstSuggestionFocusNode.requestFocus();
      return true;
    }
    final firstResult = _resultsFocusNode.traversalDescendants
        .where((node) => node.canRequestFocus && !node.skipTraversal)
        .firstOrNull;
    if (firstResult != null) {
      firstResult.requestFocus();
      return true;
    }
    return FocusScope.of(context).focusInDirection(TraversalDirection.down);
  }

  @override
  void dispose() {
    _voiceSearchService.cancel();
    _voicePulseController.dispose();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchFocusNode.dispose();
    _firstSuggestionFocusNode.dispose();
    _resultsFocusNode.dispose();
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
    final themeColors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Tìm kiếm')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListenableBuilder(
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
                                  return Actions(
                                    actions: <Type, Action<Intent>>{
                                      DirectionalFocusIntent:
                                          CallbackAction<DirectionalFocusIntent>(
                                        onInvoke: (intent) {
                                          if (intent.direction ==
                                              TraversalDirection.down) {
                                            return _moveFocusDownFromSearch();
                                          }
                                          return FocusScope.of(context)
                                              .focusInDirection(
                                            intent.direction,
                                          );
                                        },
                                      ),
                                    },
                                    child: TvTextFieldEscape(
                                      controller: _controller,
                                      focusNode: _searchFocusNode,
                                      builder: (context, focusNode) => TextField(
                                        focusNode: focusNode,
                                        controller: _controller,
                                        onChanged: _viewModel.onQueryChanged,
                                        onSubmitted: (_) {
                                          _viewModel.submitSearch();
                                          _moveFocusDownFromSearch();
                                        },
                                        decoration: InputDecoration(
                                          hintText:
                                              'Nhập tên phim, diễn viên hoặc từ khóa...',
                                          prefixIcon: const Icon(Icons.search),
                                          suffixIcon: (value.text.isNotEmpty ||
                                                  _isVoiceSearchAvailable)
                                              ? Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    if (value.text.isNotEmpty)
                                                      IconButton(
                                                        tooltip: 'Xóa',
                                                        onPressed: () {
                                                          _controller.clear();
                                                          _viewModel
                                                              .onQueryChanged(
                                                            '',
                                                          );
                                                        },
                                                        icon: const Icon(
                                                          Icons.clear,
                                                        ),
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
                                                          return Transform
                                                              .scale(
                                                            scale: pulse,
                                                            child: IconButton(
                                                              tooltip:
                                                                  _isListeningVoice
                                                                      ? 'Đang nghe...'
                                                                      : 'Tìm kiếm bằng giọng nói',
                                                              onPressed:
                                                                  _toggleVoiceSearch,
                                                              icon: Icon(
                                                                _isListeningVoice
                                                                    ? Icons
                                                                        .mic_rounded
                                                                    : Icons
                                                                        .mic_none_rounded,
                                                                color: _isListeningVoice
                                                                    ? colorScheme
                                                                        .primary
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
                                backgroundColor: colorScheme.primary,
                                textColor: colorScheme.onPrimary,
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
                                          ? colorScheme.primary
                                          : AppTheme.borderSubtle,
                                      width: sortFocused ? 2.2 : 1,
                                    ),
                                  ),
                                  child: child,
                                ),
                                child: Material(
                                  color: themeColors.surfaceElevated,
                                  borderRadius: BorderRadius.circular(10),
                                  clipBehavior: Clip.antiAlias,
                                  child: PopupMenuButton<String>(
                                    tooltip: 'Sắp xếp',
                                    initialValue: _viewModel.selectedSort,
                                    onSelected: _viewModel.setSort,
                                    itemBuilder: (context) => [
                                      for (final opt
                                          in SearchViewModel.sortOptions)
                                        PopupMenuItem(
                                          value: opt.key,
                                          child: Row(
                                            children: [
                                              if (opt.key ==
                                                  _viewModel.selectedSort)
                                                Icon(
                                                  Icons.check,
                                                  size: 16,
                                                  color: colorScheme.primary,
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
                      ],
                    );
                  },
                ),
                _TypeaheadDropdown(
                  viewModel: _viewModel,
                  firstSuggestionFocusNode: _firstSuggestionFocusNode,
                  onSelectTerm: _applySearchTerm,
                ),
                _TrendingSection(
                  viewModel: _viewModel,
                  onSelectTerm: _applySearchTerm,
                ),
                _DidYouMeanBanner(
                  viewModel: _viewModel,
                  onSelectTerm: _applySearchTerm,
                ),
              ],
            ),
          ),
          Expanded(
            child: Focus(
              focusNode: _resultsFocusNode,
              canRequestFocus: false,
              skipTraversal: true,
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
          ),
        ],
      ),
    );
  }
}
