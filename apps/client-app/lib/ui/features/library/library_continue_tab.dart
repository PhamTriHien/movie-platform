part of 'library_screen.dart';

extension _LibraryContinueTab on _LibraryScreenState {
  void _handleDismissContinueWatching(ContinueWatchingItem item) {
    _viewModel.stageDismissContinueWatching(item);
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    final controller = messenger.showSnackBar(
      SnackBar(
        content: Text('Đã ẩn "${item.displayTitle}" khỏi Tiếp tục xem.'),
        duration: const Duration(seconds: 5),
        action: SnackBarAction(
          label: 'Hoàn tác',
          onPressed: () {
            _viewModel.undoDismissContinueWatching(item.episodeId);
          },
        ),
      ),
    );
    unawaited(
      controller.closed.then((reason) {
        if (reason != SnackBarClosedReason.action) {
          unawaited(_viewModel.commitDismissContinueWatching(item.episodeId));
        }
      }),
    );
  }

  Future<void> _handleMarkContinueWatchingCompleted(
    ContinueWatchingItem item,
  ) async {
    final err = await _viewModel.markContinueWatchingCompleted(item);
    if (!mounted) return;
    _showMessage(
      err ?? 'Đã đánh dấu "${item.displayTitle}" là đã xem xong.',
    );
  }

  Widget _buildContinueWatchingTab() {
    final items = _viewModel.continueWatching;
    if (items.isEmpty) {
      return _LibraryEmptyState(
        icon: Icons.play_circle_outline,
        message: 'Bạn chưa xem dở bộ phim nào.',
        actionLabel: 'Khám phá ngay',
        onAction: () => context.go('/'),
      );
    }

    final primary = Theme.of(context).colorScheme.primary;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: RefreshIndicator(
          onRefresh: () => _viewModel.load(force: true),
          child: ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (context, index) {
              final item = items[index];
              return FocusTraversalGroup(
                child: Card(
                  clipBehavior: Clip.antiAlias,
                  child: Stack(
                    children: [
                      TvFocusable(
                        borderRadius: BorderRadius.circular(12),
                        focusBorderColor: primary,
                        ensureVisibleAlignment: 0.35,
                        semanticLabel: item.displayTitle,
                        onTap: () async {
                          await context.push(
                            buildWatchRoute(
                              item.titleSlug,
                              episodeId: item.episodeId,
                            ),
                          );
                          if (mounted) _viewModel.load();
                        },
                        builder: (_, _, _) => Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(
                                12,
                                12,
                                100,
                                12,
                              ),
                              child: Row(
                                children: [
                                  _buildProgressThumbnail(item),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          item.displayTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 15,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          _formatContinueSubtitle(item),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: AppTheme.textSecondary,
                                            fontSize: 13,
                                            fontFeatures: [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            LinearProgressIndicator(
                              value: item.progressRatio,
                              minHeight: 3,
                            ),
                          ],
                        ),
                      ),
                      Positioned(
                        right: 8,
                        top: 0,
                        bottom: 3,
                        child: Center(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Đánh dấu đã xem xong',
                                onPressed: () =>
                                    _handleMarkContinueWatchingCompleted(item),
                                icon: const Icon(
                                  Icons.check_circle_outline_rounded,
                                ),
                              ),
                              IconButton(
                                tooltip: 'Xóa khỏi tiếp tục xem',
                                onPressed: () =>
                                    _handleDismissContinueWatching(item),
                                icon: const Icon(Icons.close),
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
    );
  }
}
