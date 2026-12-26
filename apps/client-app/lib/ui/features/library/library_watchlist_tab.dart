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
    final selectionMode = _viewModel.isSelectionMode;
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
              final selected = _viewModel.isSelected(title.id);

              return FocusTraversalGroup(
                child: GestureDetector(
                  onLongPress: () => _enterSelectionOnLongPress(title.id),
                  child: Stack(
                    children: [
                      TitleCard(
                        title: title,
                        width: double.infinity,
                        enableHoverPreview: !selectionMode,
                        onTap: () async {
                          if (selectionMode) {
                            _viewModel.toggleSelection(title.id);
                            return;
                          }
                          await context.push(buildTitleRoute(title.slug));
                          if (mounted) _viewModel.load();
                        },
                      ),
                      if (selectionMode)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: AnimatedContainer(
                              duration: AppMotion.duration(
                                context,
                                AppMotion.fast,
                              ),
                              decoration: BoxDecoration(
                                color: selected
                                    ? scheme.primary.withValues(alpha: 0.16)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(10),
                                border: selected
                                    ? Border.all(
                                        color: scheme.primary,
                                        width: 2.5,
                                      )
                                    : null,
                              ),
                            ),
                          ),
                        ),
                      if (selectionMode)
                        Positioned(
                          top: 6,
                          left: 6,
                          child: GestureDetector(
                            onTap: () => _viewModel.toggleSelection(title.id),
                            child: Container(
                              width: 26,
                              height: 26,
                              decoration: BoxDecoration(
                                color: selected
                                    ? scheme.primary
                                    : Colors.black.withValues(alpha: 0.72),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: selected
                                      ? scheme.primary
                                      : Colors.white.withValues(alpha: 0.85),
                                  width: 1.5,
                                ),
                              ),
                              child: Icon(
                                selected
                                    ? Icons.check_rounded
                                    : Icons.circle_outlined,
                                size: 16,
                                color: selected
                                    ? scheme.onPrimary
                                    : Colors.transparent,
                              ),
                            ),
                          ),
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
                      if (!selectionMode)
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
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
