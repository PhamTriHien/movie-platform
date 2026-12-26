part of 'library_screen.dart';

extension _LibraryHistoryTab on _LibraryScreenState {
  void _handleDeleteSavedMoment(TimestampMoment moment) {
    final displayTitle = moment.titleName.trim().isNotEmpty
        ? moment.titleName.trim()
        : moment.titleSlug;
    _viewModel.stageDeleteTimestampMoment(moment);
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    final controller = messenger.showSnackBar(
      SnackBar(
        content: Text('Đã xóa khoảnh khắc "$displayTitle".'),
        duration: const Duration(seconds: 5),
        action: SnackBarAction(
          label: 'Hoàn tác',
          onPressed: () {
            _viewModel.undoDeleteTimestampMoment(moment.id);
          },
        ),
      ),
    );
    unawaited(
      controller.closed.then((reason) {
        if (reason != SnackBarClosedReason.action) {
          unawaited(_viewModel.commitDeleteTimestampMoment(moment.id));
        }
      }),
    );
  }

  Widget _buildSavedMomentsStrip() {
    final moments = _viewModel.filteredSavedMoments;
    if (moments.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final primary = scheme.primary;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.push_pin_outlined, size: 16, color: primary),
              const SizedBox(width: 6),
              Text(
                'Khoảnh khắc đã ghim',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(width: 6),
              Text(
                '(${moments.length})',
                style: AppTheme.tabularFigures.copyWith(
                  fontSize: 12,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 108,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: moments.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final moment = moments[index];
                return _buildSavedMomentCard(moment);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSavedMomentCard(TimestampMoment moment) {
    final scheme = Theme.of(context).colorScheme;
    final primary = scheme.primary;
    final displayTitle = moment.titleName.trim().isNotEmpty
        ? moment.titleName.trim()
        : moment.titleSlug;
    final timestampText = formatDurationShort(moment.positionSeconds);
    final episodeLabel = moment.episodeLabel?.trim();
    final note = moment.note?.trim();

    return SizedBox(
      width: 248,
      child: FocusTraversalGroup(
        child: Card(
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              TvFocusable(
                borderRadius: BorderRadius.circular(12),
                focusBorderColor: primary,
                ensureVisibleAlignment: 0.35,
                semanticLabel: '$displayTitle · $timestampText',
                onTap: () async {
                  await context.push(
                    buildWatchRoute(
                      moment.titleSlug,
                      episodeId: moment.episodeId,
                      resumeSeconds: moment.positionSeconds,
                    ),
                  );
                  if (mounted) _viewModel.load();
                },
                builder: (_, _, _) => Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(right: 28),
                        child: Text(
                          displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13.5,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: primary.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              timestampText,
                              style: AppTheme.tabularFigures.copyWith(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: primary,
                              ),
                            ),
                          ),
                          if (episodeLabel != null &&
                              episodeLabel.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                episodeLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (note != null && note.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Expanded(
                          child: Text(
                            note,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: scheme.onSurfaceVariant,
                              height: 1.25,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              Positioned(
                top: 2,
                right: 2,
                child: IconButton(
                  tooltip: 'Xóa khoảnh khắc',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  iconSize: 17,
                  onPressed: () => _handleDeleteSavedMoment(moment),
                  icon: Icon(
                    Icons.delete_outline,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildWatchHistoryTab() {
    final allItems = _viewModel.watchHistory;
    final items = _viewModel.filteredWatchHistory;
    final scheme = Theme.of(context).colorScheme;
    final colors = AppThemeColors.of(context);
    final primary = scheme.primary;
    final selectionMode = _viewModel.isSelectionMode;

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
                  if (allItems.isNotEmpty ||
                      _viewModel.savedMoments.isNotEmpty) ...[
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
                            hintText: 'Lọc lịch sử & khoảnh khắc theo tên phim...',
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
            _buildSavedMomentsStrip(),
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
                              final selected =
                                  _viewModel.isSelected(item.episodeId);
                              return FocusTraversalGroup(
                                child: GestureDetector(
                                  onLongPress: () => _enterSelectionOnLongPress(
                                    item.episodeId,
                                  ),
                                  child: Card(
                                    clipBehavior: Clip.antiAlias,
                                    color: selectionMode && selected
                                        ? Color.alphaBlend(
                                            primary.withValues(alpha: 0.1),
                                            colors.surface,
                                          )
                                        : null,
                                    shape: selectionMode
                                        ? RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(12),
                                            side: BorderSide(
                                              color: selected
                                                  ? primary
                                                  : scheme.outlineVariant,
                                              width: selected ? 2 : 1,
                                            ),
                                          )
                                        : null,
                                    child: Stack(
                                      children: [
                                        TvFocusable(
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          focusBorderColor: primary,
                                          ensureVisibleAlignment: 0.35,
                                          semanticLabel: item.displayTitle,
                                          onTap: () async {
                                            if (selectionMode) {
                                              _viewModel.toggleSelection(
                                                item.episodeId,
                                              );
                                              return;
                                            }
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
                                                    EdgeInsets.fromLTRB(
                                                  12,
                                                  12,
                                                  selectionMode ? 12 : 164,
                                                  12,
                                                ),
                                                child: Row(
                                                  children: [
                                                    if (selectionMode) ...[
                                                      Checkbox(
                                                        value: selected,
                                                        onChanged: (_) =>
                                                            _viewModel
                                                                .toggleSelection(
                                                          item.episodeId,
                                                        ),
                                                      ),
                                                      const SizedBox(width: 4),
                                                    ],
                                                    _buildProgressThumbnail(
                                                      item,
                                                    ),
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
                                                                    color: AppTheme
                                                                        .success,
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
                                      if (!selectionMode)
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
                                                        episodeId:
                                                            item.episodeId,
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
