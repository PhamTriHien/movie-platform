part of 'library_screen.dart';

extension _LibraryCollectionsTab on _LibraryScreenState {
  Widget _buildCollectionsTab() {
    final collections = _viewModel.collections;
    final selectedCollection = _selectedCollectionId == null
        ? null
        : collections.where((c) => c.id == _selectedCollectionId).firstOrNull;

    if (selectedCollection != null) {
      return _buildCollectionDetailView(selectedCollection);
    }

    final primary = Theme.of(context).colorScheme.primary;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Bộ sưu tập (${collections.length})',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: _showCreateCollectionDialog,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Tạo bộ sưu tập'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: collections.isEmpty
                  ? _LibraryEmptyState(
                      icon: Icons.collections_bookmark_outlined,
                      message:
                          'Chưa có bộ sưu tập nào. Hãy tạo danh sách để phân loại phim yêu thích.',
                      actionLabel: 'Tạo bộ sưu tập',
                      onAction: _showCreateCollectionDialog,
                    )
                  : RefreshIndicator(
                      onRefresh: () => _viewModel.load(force: true),
                      child: ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: collections.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 12),
                        itemBuilder: (context, index) {
                          final col = collections[index];
                          return FocusTraversalGroup(
                            child: Card(
                              clipBehavior: Clip.antiAlias,
                              child: Stack(
                                children: [
                                  TvFocusable(
                                    borderRadius: BorderRadius.circular(12),
                                    focusBorderColor: primary,
                                    ensureVisibleAlignment: 0.35,
                                    semanticLabel: col.name,
                                    onTap: () => _updateState(
                                      () => _selectedCollectionId = col.id,
                                    ),
                                    builder: (_, _, _) => Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        14,
                                        12,
                                        56,
                                        12,
                                      ),
                                      child: Row(
                                        children: [
                                          Container(
                                            width: 44,
                                            height: 44,
                                            decoration: BoxDecoration(
                                              color: primary.withValues(
                                                alpha: 0.16,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                            alignment: Alignment.center,
                                            child: Icon(
                                              Icons
                                                  .collections_bookmark_rounded,
                                              color: primary,
                                              size: 22,
                                            ),
                                          ),
                                          const SizedBox(width: 14),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  col.name,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                    fontWeight: FontWeight.w700,
                                                    fontSize: 15,
                                                  ),
                                                ),
                                                const SizedBox(height: 2),
                                                Text(
                                                  '${col.titleSlugs.length} phim',
                                                  style: const TextStyle(
                                                    fontSize: 13,
                                                    color:
                                                        AppTheme.textSecondary,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  Positioned(
                                    right: 6,
                                    top: 0,
                                    bottom: 0,
                                    child: Center(
                                      child: PopupMenuButton<String>(
                                        tooltip: 'Tùy chọn',
                                        onSelected: (action) {
                                          if (action == 'rename') {
                                            _showRenameCollectionDialog(col);
                                          } else if (action == 'delete') {
                                            _confirmDeleteCollection(col);
                                          }
                                        },
                                        itemBuilder: (_) => const [
                                          PopupMenuItem(
                                            value: 'rename',
                                            child: Text('Đổi tên'),
                                          ),
                                          PopupMenuItem(
                                            value: 'delete',
                                            child: Text('Xóa'),
                                          ),
                                        ],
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
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCollectionDetailView(UserCollection collection) {
    final primary = Theme.of(context).colorScheme.primary;
    final watchlistBySlug = {
      for (final title in _viewModel.watchlist) title.slug: title,
    };
    final slugs = _viewModel.isKidsMode
        ? collection.titleSlugs
            .where(watchlistBySlug.containsKey)
            .toList(growable: false)
        : collection.titleSlugs;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1100),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 10, 16, 6),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Quay lại',
                    onPressed: () =>
                        _updateState(() => _selectedCollectionId = null),
                    icon: const Icon(Icons.arrow_back),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          collection.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        Text(
                          '${slugs.length} phim',
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _showPickWatchlistTitlesDialog(collection),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Thêm phim'),
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'Tùy chọn',
                    onSelected: (action) {
                      if (action == 'rename') {
                        _showRenameCollectionDialog(collection);
                      } else if (action == 'delete') {
                        _confirmDeleteCollection(collection);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'rename', child: Text('Đổi tên')),
                      PopupMenuItem(value: 'delete', child: Text('Xóa')),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: slugs.isEmpty
                  ? _LibraryEmptyState(
                      icon: Icons.movie_filter_outlined,
                      message: 'Chưa có phim nào trong bộ sưu tập này.',
                      actionLabel: 'Thêm phim đã lưu',
                      onAction: () =>
                          _showPickWatchlistTitlesDialog(collection),
                    )
                  : GridView.builder(
                      padding: const EdgeInsets.all(16),
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 180,
                        mainAxisSpacing: 16,
                        crossAxisSpacing: 16,
                        childAspectRatio: 0.54,
                      ),
                      itemCount: slugs.length,
                      itemBuilder: (context, index) {
                        final slug = slugs[index];
                        final matched = watchlistBySlug[slug];
                        if (matched != null) {
                          return FocusTraversalGroup(
                            child: Stack(
                              children: [
                                TitleCard(
                                  title: matched,
                                  width: double.infinity,
                                  onTap: () async {
                                    await context.push(buildTitleRoute(slug));
                                    if (mounted) _viewModel.load();
                                  },
                                ),
                                Positioned(
                                  bottom: 42,
                                  right: 4,
                                  child: Material(
                                    color: Colors.black.withValues(alpha: 0.72),
                                    shape: const CircleBorder(),
                                    child: IconButton(
                                      tooltip: 'Gỡ khỏi bộ sưu tập',
                                      visualDensity: VisualDensity.compact,
                                      iconSize: 16,
                                      onPressed: () =>
                                          _viewModel.removeTitleFromCollection(
                                        collection.id,
                                        slug,
                                      ),
                                      icon: const Icon(
                                        Icons.close,
                                        color: AppTheme.textPrimary,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }
                        return FocusTraversalGroup(
                          child: Card(
                            clipBehavior: Clip.antiAlias,
                            child: Column(
                              children: [
                                Expanded(
                                  child: TvFocusable(
                                    borderRadius: const BorderRadius.vertical(
                                      top: Radius.circular(12),
                                    ),
                                    focusBorderColor: primary,
                                    semanticLabel: slug,
                                    onTap: () =>
                                        context.push(buildTitleRoute(slug)),
                                    builder: (_, _, _) => Padding(
                                      padding: const EdgeInsets.all(12),
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          const Icon(
                                            Icons.movie_outlined,
                                            size: 36,
                                            color: AppTheme.textSecondary,
                                          ),
                                          const SizedBox(height: 10),
                                          Text(
                                            slug,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            textAlign: TextAlign.center,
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
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 6),
                                  child: TextButton(
                                    onPressed: () =>
                                        _viewModel.removeTitleFromCollection(
                                      collection.id,
                                      slug,
                                    ),
                                    child: const Text('Gỡ'),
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
        ),
      ),
    );
  }
}
