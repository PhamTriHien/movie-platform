import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../app_router.dart';
import '../../core/app_theme.dart';
import '../../core/skeleton_box.dart';
import '../../core/title_card.dart';
import 'search_view_model.dart';

class SearchScreen extends StatefulWidget {
  const SearchScreen({
    super.key,
    required this.catalogRepository,
    this.profileRepository,
    this.authSession,
    this.userSyncRepository,
    this.initialQuery,
    this.initialSort,
    this.initialGenre,
    this.initialType,
    this.initialCountry,
    this.initialSource,
    this.initialCategory,
  });

  final CatalogRepository catalogRepository;
  final ProfileRepository? profileRepository;
  final AuthSessionPort? authSession;
  final UserSyncRepository? userSyncRepository;
  final String? initialQuery;
  final String? initialSort;
  final String? initialGenre;
  final String? initialType;
  final String? initialCountry;
  final String? initialSource;
  final String? initialCategory;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  late final SearchViewModel _viewModel;
  final _controller = TextEditingController();
  final _scrollController = ScrollController();

  List<int> get _yearOptions {
    final currentYear = DateTime.now().year;
    return List<int>.generate(15, (i) => currentYear - i);
  }

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery != null && widget.initialQuery!.trim().isNotEmpty) {
      _controller.text = widget.initialQuery!.trim();
    }
    _viewModel = SearchViewModel(
      catalogRepository: widget.catalogRepository,
      profileRepository: widget.profileRepository,
      authSession: widget.authSession,
      userSyncRepository: widget.userSyncRepository,
    )..initialize(
        initialQuery: widget.initialQuery,
        initialSort: widget.initialSort,
        initialGenre: widget.initialGenre,
        initialType: widget.initialType,
        initialCountry: widget.initialCountry,
        initialSource: widget.initialSource,
        initialCategory: widget.initialCategory,
      );
    _scrollController.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(covariant SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialQuery != oldWidget.initialQuery ||
        widget.initialSort != oldWidget.initialSort ||
        widget.initialGenre != oldWidget.initialGenre ||
        widget.initialType != oldWidget.initialType ||
        widget.initialCountry != oldWidget.initialCountry ||
        widget.initialSource != oldWidget.initialSource ||
        widget.initialCategory != oldWidget.initialCategory) {
      _controller.text = widget.initialQuery?.trim() ?? '';
      _viewModel.initialize(
        initialQuery: widget.initialQuery,
        initialSort: widget.initialSort,
        initialGenre: widget.initialGenre,
        initialType: widget.initialType,
        initialCountry: widget.initialCountry,
        initialSource: widget.initialSource,
        initialCategory: widget.initialCategory,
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

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _controller.dispose();
    _viewModel.dispose();
    super.dispose();
  }

  Future<void> _openFilterSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (context) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.78,
          minChildSize: 0.45,
          maxChildSize: 0.92,
          builder: (context, scrollController) {
            return ListenableBuilder(
              listenable: _viewModel,
              builder: (context, _) {
                final hasCountryInList = _viewModel.selectedCountry != null &&
                    _viewModel.countries.any(
                      (c) => c.slug == _viewModel.selectedCountry,
                    );

                return ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: AppTheme.borderSubtle,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Text(
                          'Bộ lọc nâng cao',
                          style:
                              Theme.of(context).textTheme.titleLarge?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                        ),
                        const Spacer(),
                        if (_viewModel.activeFilterCount > 0)
                          TextButton(
                            onPressed: _viewModel.clearAllFilters,
                            child: const Text('Xóa lọc'),
                          ),
                        IconButton(
                          onPressed: () => Navigator.of(context).pop(),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                    if (_viewModel.searchHistory.isNotEmpty) ...[
                      const SizedBox(height: 12),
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
                            onPressed: _viewModel.clearHistory,
                            child: const Text('Xóa lịch sử'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final term in _viewModel.searchHistory)
                            InputChip(
                              label: Text(term),
                              onPressed: () {
                                _controller.text = term;
                                _viewModel.selectHistoryQuery(term);
                                Navigator.of(context).pop();
                              },
                              onDeleted: () =>
                                  _viewModel.removeHistoryQuery(term),
                            ),
                        ],
                      ),
                    ],
                    if (_viewModel.sources.isNotEmpty) ...[
                      const SizedBox(height: 18),
                      const _FilterSectionTitle('Nguồn phim'),
                      const SizedBox(height: 8),
                      _FilterableSourceChips(
                        sources: _viewModel.sources,
                        selectedSource: _viewModel.selectedSource,
                        onSelectSource: _viewModel.setSourceFilter,
                      ),
                    ],
                    const SizedBox(height: 18),
                    const _FilterSectionTitle('Danh mục'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        ChoiceChip(
                          label: const Text('Tất cả danh mục'),
                          selected: _viewModel.selectedCategory == null,
                          onSelected: (_) =>
                              _viewModel.setCategoryFilter(null),
                        ),
                        for (final cat in SearchViewModel.categoryOptions)
                          ChoiceChip(
                            label: Text(cat.label),
                            selected: _viewModel.selectedCategory == cat.key,
                            onSelected: (_) =>
                                _viewModel.setCategoryFilter(cat.key),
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
                          selected: _viewModel.selectedType == null,
                          onSelected: (_) => _viewModel.setTypeFilter(null),
                        ),
                        ChoiceChip(
                          label: const Text('Phim lẻ'),
                          selected: _viewModel.selectedType == 'movie',
                          onSelected: (_) => _viewModel.setTypeFilter('movie'),
                        ),
                        ChoiceChip(
                          label: const Text('Phim bộ'),
                          selected: _viewModel.selectedType == 'series',
                          onSelected: (_) => _viewModel.setTypeFilter('series'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    const _FilterSectionTitle('Năm & Quốc gia'),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<int?>(
                            initialValue: _viewModel.selectedYear,
                            isDense: true,
                            decoration: const InputDecoration(
                              labelText: 'Năm phát hành',
                            ),
                            items: [
                              const DropdownMenuItem<int?>(
                                value: null,
                                child: Text('Mọi năm'),
                              ),
                              for (final year in _yearOptions)
                                DropdownMenuItem<int?>(
                                  value: year,
                                  child: Text('$year'),
                                ),
                            ],
                            onChanged: _viewModel.setYearFilter,
                          ),
                        ),
                        if (_viewModel.countries.isNotEmpty) ...[
                          const SizedBox(width: 12),
                          Expanded(
                            child: DropdownButtonFormField<String?>(
                              initialValue: hasCountryInList
                                  ? _viewModel.selectedCountry
                                  : null,
                              isDense: true,
                              decoration: const InputDecoration(
                                labelText: 'Quốc gia',
                              ),
                              items: [
                                const DropdownMenuItem<String?>(
                                  value: null,
                                  child: Text('Mọi quốc gia'),
                                ),
                                for (final c in _viewModel.countries)
                                  DropdownMenuItem<String?>(
                                    value: c.slug,
                                    child: Text(c.name),
                                  ),
                              ],
                              onChanged: _viewModel.setCountryFilter,
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (_viewModel.genres.isNotEmpty) ...[
                      const SizedBox(height: 18),
                      const _FilterSectionTitle('Thể loại'),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          ChoiceChip(
                            label: const Text('Mọi thể loại'),
                            selected: _viewModel.selectedGenre == null,
                            onSelected: (_) => _viewModel.clearGenre(),
                          ),
                          for (final genre in _viewModel.genres)
                            ChoiceChip(
                              label: Text(genre.name),
                              selected: _viewModel.selectedGenre == genre.slug,
                              onSelected: (_) =>
                                  _viewModel.setGenreFilter(genre.slug),
                            ),
                        ],
                      ),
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
          },
        );
      },
    );
  }

  List<Widget> _buildActiveFilterChips() {
    final chips = <Widget>[];

    if (_viewModel.selectedSource != null) {
      final match = _viewModel.sources.cast<CatalogSourceOption?>().firstWhere(
            (s) => s?.key == _viewModel.selectedSource,
            orElse: () => null,
          );
      final label = match != null
          ? _safeSourceLabel(match)
          : _viewModel.selectedSource!;
      chips.add(
        InputChip(
          label: Text(label),
          onDeleted: () => _viewModel.setSourceFilter(null),
        ),
      );
    }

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
                              return TextField(
                                controller: _controller,
                                onChanged: _viewModel.onQueryChanged,
                                onSubmitted: (_) => _viewModel.search(),
                                decoration: InputDecoration(
                                  hintText:
                                      'Nhập tên phim, diễn viên hoặc từ khóa...',
                                  prefixIcon: const Icon(Icons.search),
                                  suffixIcon: value.text.isNotEmpty
                                      ? IconButton(
                                          onPressed: () {
                                            _controller.clear();
                                            _viewModel.onQueryChanged('');
                                          },
                                          icon: const Icon(Icons.clear),
                                        )
                                      : null,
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
                        PopupMenuButton<String>(
                          tooltip: 'Sắp xếp',
                          initialValue: _viewModel.selectedSort,
                          onSelected: _viewModel.setSort,
                          itemBuilder: (context) => [
                            for (final opt in SearchViewModel.sortOptions)
                              PopupMenuItem(
                                value: opt.key,
                                child: Row(
                                  children: [
                                    if (opt.key == _viewModel.selectedSort)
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
                          child: Container(
                            height: 44,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            decoration: BoxDecoration(
                              color: AppTheme.surfaceElevated,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: AppTheme.borderSubtle),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.sort, size: 18),
                                const SizedBox(width: 6),
                                Text(
                                  SearchViewModel.sortOptions
                                      .firstWhere(
                                        (s) => s.key == _viewModel.selectedSort,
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
          ),
          Expanded(
            child: ListenableBuilder(
              listenable: _viewModel,
              builder: (context, _) {
                if (_viewModel.isLoading) {
                  return GridView.builder(
                    padding: const EdgeInsets.all(16),
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 180,
                      mainAxisSpacing: 16,
                      crossAxisSpacing: 16,
                      childAspectRatio: 0.56,
                    ),
                    itemCount: 12,
                    itemBuilder: (_, _) =>
                        const TitleCardSkeleton(width: double.infinity),
                  );
                }

                if (_viewModel.errorMessage != null &&
                    _viewModel.results.isEmpty) {
                  return Center(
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
                }

                if (_viewModel.results.isEmpty) {
                  return const Center(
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
                }

                return CustomScrollView(
                  controller: _scrollController,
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
                      sliver: SliverGrid(
                        gridDelegate:
                            const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 180,
                          mainAxisSpacing: 16,
                          crossAxisSpacing: 16,
                          childAspectRatio: 0.56,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          (context, index) {
                            final item = _viewModel.results[index];
                            return TitleCard(
                              title: item,
                              width: double.infinity,
                              onTap: () => context.push(buildTitleRoute(item.slug)),
                            );
                          },
                          childCount: _viewModel.results.length,
                        ),
                      ),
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
              },
            ),
          ),
        ],
      ),
    );
  }
}

String _safeSourceLabel(CatalogSourceOption source) {
  final lowerKey = source.key.toLowerCase();
  final lowerLabel = source.label.toLowerCase();
  if (lowerKey.contains('movielens') ||
      lowerKey == 'international' ||
      lowerLabel.contains('movielens')) {
    return 'Kinh điển quốc tế';
  }
  return source.label.isNotEmpty ? source.label : source.key;
}

class _FilterableSourceChips extends StatefulWidget {
  const _FilterableSourceChips({
    required this.sources,
    required this.selectedSource,
    required this.onSelectSource,
  });

  final List<CatalogSourceOption> sources;
  final String? selectedSource;
  final ValueChanged<String?> onSelectSource;

  @override
  State<_FilterableSourceChips> createState() => _FilterableSourceChipsState();
}

class _FilterableSourceChipsState extends State<_FilterableSourceChips> {
  static const int _collapsedLimit = 18;

  bool _expanded = false;
  final TextEditingController _filterController = TextEditingController();
  String _filterQuery = '';

  @override
  void dispose() {
    _filterController.dispose();
    super.dispose();
  }

  List<CatalogSourceOption> _collapsedSources() {
    final selectedKey = widget.selectedSource;
    if (selectedKey != null) {
      final selectedIndex = widget.sources.indexWhere(
        (src) => src.key == selectedKey,
      );
      if (selectedIndex >= _collapsedLimit) {
        return [
          widget.sources[selectedIndex],
          ...widget.sources.take(_collapsedLimit - 1),
        ];
      }
    }
    return widget.sources.take(_collapsedLimit).toList(growable: false);
  }

  List<CatalogSourceOption> _filteredSources() {
    final query = _filterQuery.trim().toLowerCase();
    if (query.isEmpty) {
      return widget.sources;
    }
    return widget.sources
        .where((src) {
          final label = _safeSourceLabel(src).toLowerCase();
          return label.contains(query) || src.key.toLowerCase().contains(query);
        })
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
    final canCollapse = widget.sources.length > _collapsedLimit;
    final visibleSources = !canCollapse
        ? widget.sources
        : (_expanded ? _filteredSources() : _collapsedSources());

    final chipsWrap = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        ChoiceChip(
          label: const Text('Tất cả nguồn'),
          selected: widget.selectedSource == null,
          onSelected: (_) => widget.onSelectSource(null),
        ),
        for (final src in visibleSources)
          ChoiceChip(
            label: Text(_safeSourceLabel(src)),
            selected: widget.selectedSource == src.key,
            onSelected: src.available
                ? (_) => widget.onSelectSource(src.key)
                : null,
          ),
        if (canCollapse && !_expanded)
          ActionChip(
            avatar: const Icon(Icons.expand_more, size: 16),
            label: Text('+${widget.sources.length - visibleSources.length} nguồn'),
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

    if (!canCollapse || !_expanded) {
      return chipsWrap;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: TextField(
            controller: _filterController,
            onChanged: (v) => setState(() => _filterQuery = v),
            decoration: InputDecoration(
              isDense: true,
              prefixIcon: const Icon(Icons.search, size: 18),
              hintText: 'Lọc nguồn phim...',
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
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 240),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                chipsWrap,
                if (visibleSources.isEmpty)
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
      ],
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
