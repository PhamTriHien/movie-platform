part of 'library_screen.dart';

extension _LibraryWatchlistTab on _LibraryScreenState {
  Widget _buildWatchlistTab() {
    final items = _viewModel.watchlist;
    if (items.isEmpty) {
      return _LibraryEmptyState(
        icon: Icons.bookmark_border,
        message: 'Chưa có phim nào được lưu trong danh sách của bạn.',
        actionLabel: 'Tìm phim ngay',
        onAction: () => context.go('/search'),
      );
    }

    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1100),
        child: RefreshIndicator(
          onRefresh: () => _viewModel.load(force: true),
          child: GridView.builder(
            padding: const EdgeInsets.all(16),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 180,
              mainAxisSpacing: 16,
              crossAxisSpacing: 16,
              childAspectRatio: 0.54,
            ),
            itemCount: items.length,
            itemBuilder: (context, index) {
              final title = items[index];
              final update = _viewModel.updatesBySlug[title.slug];
              final hasNew = update?.hasNewEpisode ?? false;

              return FocusTraversalGroup(
                child: Stack(
                  children: [
                    TitleCard(
                      title: title,
                      width: double.infinity,
                      onTap: () async {
                        await context.push(buildTitleRoute(title.slug));
                        if (mounted) _viewModel.load();
                      },
                    ),
                    if (hasNew)
                      Positioned(
                        top: 38,
                        left: 8,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            child: Text(
                              'Tập mới',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: scheme.onPrimary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    Positioned(
                      bottom: 42,
                      right: 4,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Material(
                            color: Colors.black.withValues(alpha: 0.72),
                            shape: const CircleBorder(),
                            child: IconButton(
                              tooltip: 'Thêm vào bộ sưu tập',
                              visualDensity: VisualDensity.compact,
                              iconSize: 16,
                              onPressed: () =>
                                  _showAssignTitleToCollectionDialog(title),
                              icon: const Icon(
                                Icons.playlist_add,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Material(
                            color: Colors.black.withValues(alpha: 0.72),
                            shape: const CircleBorder(),
                            child: IconButton(
                              tooltip: 'Bỏ lưu',
                              visualDensity: VisualDensity.compact,
                              iconSize: 16,
                              onPressed: () =>
                                  _viewModel.removeFromWatchlist(title.id),
                              icon: const Icon(
                                Icons.bookmark_remove_outlined,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
