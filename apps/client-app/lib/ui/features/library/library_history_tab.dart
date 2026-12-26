part of 'library_screen.dart';

extension _LibraryHistoryTab on _LibraryScreenState {
  Widget _buildWatchHistoryTab() {
    final allItems = _viewModel.watchHistory;
    final items = _viewModel.filteredWatchHistory;
    final primary = Theme.of(context).colorScheme.primary;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (allItems.isNotEmpty) ...[
                    ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _historySearchController,
                      builder: (context, value, _) => TvTextFieldEscape(
                        controller: _historySearchController,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: _historySearchController,
                          onChanged: _viewModel.setHistorySearchQuery,
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: 'Lọc lịch sử theo tên phim...',
                            prefixIcon: const Icon(Icons.search, size: 18),
                            suffixIcon: value.text.isNotEmpty
                                ? IconButton(
                                    tooltip: 'Xóa từ khóa',
                                    onPressed: () {
                                      _historySearchController.clear();
                                      _viewModel.setHistorySearchQuery('');
                                    },
                                    icon: const Icon(Icons.clear, size: 18),
                                  )
                                : null,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Switch.adaptive(
                            value: _viewModel.isWatchHistoryPaused,
                            onChanged: _viewModel.setWatchHistoryPaused,
                          ),
                          const SizedBox(width: 6),
                          const Text(
                            'Tạm dừng lưu lịch sử',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      if (allItems.isNotEmpty)
                        TextButton.icon(
                          onPressed: _confirmClearAllWatchHistory,
                          icon: const Icon(
                            Icons.delete_sweep_outlined,
                            size: 18,
                            color: AppTheme.danger,
                          ),
                          label: const Text(
                            'Xóa tất cả',
                            style: TextStyle(color: AppTheme.danger),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: allItems.isEmpty
                  ? _LibraryEmptyState(
                      icon: Icons.history,
                      message: 'Chưa có lịch sử xem phim.',
                      actionLabel: 'Khám phá ngay',
                      onAction: () => context.go('/'),
                    )
                  : items.isEmpty
                      ? const _LibraryEmptyState(
                          icon: Icons.search_off,
                          message: 'Không tìm thấy phim phù hợp trong lịch sử.',
                        )
                      : RefreshIndicator(
                          onRefresh: () => _viewModel.load(force: true),
                          child: ListView.separated(
                            padding: const EdgeInsets.all(16),
                            itemCount: items.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 12),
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
                                              padding:
                                                  const EdgeInsets.fromLTRB(
                                                12,
                                                12,
                                                164,
                                                12,
                                              ),
                                              child: Row(
                                                children: [
                                                  _buildProgressThumbnail(item),
                                                  const SizedBox(width: 14),
                                                  Expanded(
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        Row(
                                                          children: [
                                                            Expanded(
                                                              child: Text(
                                                                item.displayTitle,
                                                                maxLines: 1,
                                                                overflow:
                                                                    TextOverflow
                                                                        .ellipsis,
                                                                style:
                                                                    const TextStyle(
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w700,
                                                                  fontSize: 15,
                                                                ),
                                                              ),
                                                            ),
                                                            if (item
                                                                .completed) ...[
                                                              const SizedBox(
                                                                width: 8,
                                                              ),
                                                              Container(
                                                                padding:
                                                                    const EdgeInsets
                                                                        .symmetric(
                                                                  horizontal: 8,
                                                                  vertical: 3,
                                                                ),
                                                                decoration:
                                                                    BoxDecoration(
                                                                  color: AppTheme
                                                                      .success
                                                                      .withValues(
                                                                    alpha: 0.18,
                                                                  ),
                                                                  borderRadius:
                                                                      BorderRadius
                                                                          .circular(
                                                                    999,
                                                                  ),
                                                                ),
                                                                child:
                                                                    const Text(
                                                                  'Đã xem xong',
                                                                  style:
                                                                      TextStyle(
                                                                    color: Colors
                                                                        .greenAccent,
                                                                    fontSize:
                                                                        11,
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .w700,
                                                                  ),
                                                                ),
                                                              ),
                                                            ],
                                                          ],
                                                        ),
                                                        const SizedBox(
                                                          height: 4,
                                                        ),
                                                        Text(
                                                          _formatHistorySubtitle(
                                                            item,
                                                          ),
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style:
                                                              const TextStyle(
                                                            color: AppTheme
                                                                .textSecondary,
                                                            fontSize: 13,
                                                            fontFeatures: [
                                                              FontFeature
                                                                  .tabularFigures(),
                                                            ],
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            if (!item.completed)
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
                                        bottom: item.completed ? 0 : 3,
                                        child: Center(
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              FilledButton.tonal(
                                                onPressed: () async {
                                                  await context.push(
                                                    buildWatchRoute(
                                                      item.titleSlug,
                                                      episodeId: item.episodeId,
                                                    ),
                                                  );
                                                  if (mounted) {
                                                    _viewModel.load();
                                                  }
                                                },
                                                child: Text(
                                                  item.completed
                                                      ? 'Xem lại'
                                                      : 'Tiếp tục',
                                                ),
                                              ),
                                              IconButton(
                                                tooltip: 'Xóa khỏi lịch sử',
                                                onPressed: () => _viewModel
                                                    .removeFromWatchHistory(
                                                  item.episodeId,
                                                ),
                                                icon: const Icon(
                                                  Icons.delete_outline,
                                                ),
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
}
