part of 'library_screen.dart';

extension _LibraryDownloadsTab on _LibraryScreenState {
  String _formatStorageBytes(int bytes) {
    if (bytes <= 0) return '0 MB';
    const kb = 1024;
    const mb = kb * 1024;
    const gb = mb * 1024;
    if (bytes >= gb) {
      return '${(bytes / gb).toStringAsFixed(2)} GB';
    }
    if (bytes >= mb) {
      return '${(bytes / mb).toStringAsFixed(1)} MB';
    }
    if (bytes >= kb) {
      return '${(bytes / kb).toStringAsFixed(0)} KB';
    }
    return '$bytes B';
  }

  String _statusLabel(LocalOfflineRecord record) {
    if (record.status == OfflineDownloadStatus.downloading) {
      return record.progressPercent > 0
          ? 'Đang tải... ${record.progressPercent}%'
          : 'Đang tải...';
    }
    if (record.status == OfflineDownloadStatus.failed) {
      return 'Tải thất bại';
    }
    if (record.status == OfflineDownloadStatus.revoked) return 'Đã thu hồi';
    if (record.status == OfflineDownloadStatus.expired || !record.isPlayable) {
      return 'Hết hạn giấy phép';
    }
    final remaining =
        record.licenseExpiresAt.toUtc().difference(DateTime.now().toUtc());
    if (remaining.inDays > 0) {
      return 'Còn ${remaining.inDays} ngày';
    }
    if (remaining.inHours > 0) {
      return 'Còn ${remaining.inHours} giờ';
    }
    return 'Sắp hết hạn';
  }

  Widget _buildDownloadsSummaryCard(int completedCount) {
    final primary = Theme.of(context).colorScheme.primary;
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 12,
        ),
        child: Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.folder_outlined,
                  color: primary,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Text(
                  '$completedCount tập đã tải · ${_formatStorageBytes(_viewModel.totalStorageBytes)}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            OutlinedButton.icon(
              onPressed: _viewModel.isPurgingExpired
                  ? null
                  : _handlePurgeExpiredDownloads,
              icon: _viewModel.isPurgingExpired
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.cleaning_services_outlined, size: 16),
              label: const Text('Dọn bản hết hạn'),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildActiveDownloadsSection(
    BuildContext context,
    List<ActiveDownloadTask> activeTasks,
  ) {
    final primary = Theme.of(context).colorScheme.primary;
    return [
      Text(
        'Đang tải xuống (${activeTasks.length})',
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: primary,
            ),
      ),
      const SizedBox(height: 10),
      for (final task in activeTasks)
        Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            task.titleName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            task.isCancelling
                                ? '${task.episodeTitle} · Đang hủy...'
                                : task.isPaused
                                    ? '${task.episodeTitle} · Đã tạm dừng (${(task.progress * 100).round()}%)'
                                    : '${task.episodeTitle} · Đang tải... ${(task.progress * 100).round()}%',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppTheme.textSecondary,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: task.isPaused ? 'Tiếp tục' : 'Tạm dừng',
                      onPressed: task.isCancelling
                          ? null
                          : () {
                              if (task.isPaused) {
                                _viewModel.resumeDownload(task.episodeId);
                              } else {
                                _viewModel.pauseDownload(task.episodeId);
                              }
                            },
                      icon: Icon(
                        task.isPaused
                            ? Icons.play_arrow_rounded
                            : Icons.pause_rounded,
                      ),
                    ),
                    TextButton.icon(
                      onPressed: task.isCancelling
                          ? null
                          : () => _viewModel.cancelDownload(task.episodeId),
                      icon: const Icon(Icons.close, size: 16),
                      label: const Text('Hủy'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: task.progress > 0 ? task.progress : null,
                ),
              ],
            ),
          ),
        ),
    ];
  }

  Widget _buildDownloadRecordCard(LocalOfflineRecord record) {
    final colors = AppThemeColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final primary = scheme.primary;
    final isDownloading = record.status == OfflineDownloadStatus.downloading;
    final isFailed = record.status == OfflineDownloadStatus.failed;
    final isRetrying = _viewModel.isRetryingDownload(record.id);
    final selectionMode = _viewModel.isSelectionMode && !isDownloading;
    final selected = _viewModel.isSelected(record.id);

    final posterUrl = resolveDisplayImageUrl(
      record.posterUrl,
      apiBaseUrl: widget.authSession.apiBaseUrl,
      maxWidth: kIsWeb ? 160 : null,
      maxHeight: kIsWeb ? 240 : null,
      fit: kIsWeb ? 'cover' : null,
    );

    final double? downloadingProgress =
        record.progressPercent > 0 ? (record.progressPercent / 100.0).clamp(0.0, 1.0) : null;

    final ShapeBorder? cardShape;
    if (selectionMode) {
      cardShape = RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: selected ? primary : scheme.outlineVariant,
          width: selected ? 2 : 1,
        ),
      );
    } else if (isFailed) {
      cardShape = RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppTheme.danger.withValues(alpha: 0.5)),
      );
    } else {
      cardShape = null;
    }

    return GestureDetector(
      onLongPress: isDownloading
          ? null
          : () => _enterSelectionOnLongPress(record.id),
      onTap: selectionMode
          ? () => _viewModel.toggleSelection(record.id)
          : null,
      child: Card(
        margin: const EdgeInsets.only(bottom: 12),
        color: selectionMode && selected
            ? Color.alphaBlend(
                primary.withValues(alpha: 0.1),
                colors.surface,
              )
            : null,
        shape: cardShape,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (selectionMode) ...[
                    Checkbox(
                      value: selected,
                      onChanged: (_) => _viewModel.toggleSelection(record.id),
                    ),
                    const SizedBox(width: 4),
                  ],
                  Container(
                  width: 56,
                  height: 80,
                  decoration: BoxDecoration(
                    color: colors.surfaceElevated,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppTheme.borderSubtle),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: posterUrl == null
                      ? const Icon(
                          Icons.movie_outlined,
                          color: AppTheme.textSecondary,
                        )
                      : FadeInNetworkImage(
                          url: posterUrl,
                          fit: BoxFit.cover,
                          cacheWidth: kIsWeb ? null : 160,
                          filterQuality: FilterQuality.low,
                          gaplessPlayback: true,
                          errorBuilder: (_, _, _) => const Icon(
                            Icons.movie_outlined,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        record.titleName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        record.episodeTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 6),
                      if (isFailed)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.danger.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: AppTheme.danger.withValues(alpha: 0.6),
                            ),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.error_outline_rounded,
                                size: 13,
                                color: AppTheme.danger,
                              ),
                              SizedBox(width: 4),
                              Text(
                                'Tải thất bại',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.danger,
                                ),
                              ),
                            ],
                          ),
                        )
                      else if (isDownloading)
                        Text(
                          _statusLabel(record),
                          style: AppTheme.tabularFigures.copyWith(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: primary,
                          ),
                        )
                      else
                        Text(
                          _statusLabel(record),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: record.isPlayable
                                ? primary
                                : AppTheme.danger,
                          ),
                        ),
                    ],
                  ),
                ),
                if (!selectionMode) ...[
                  const SizedBox(width: 8),
                  if (isFailed)
                    FilledButton.tonalIcon(
                      onPressed: isRetrying
                          ? null
                          : () => _handleRetryFailedDownload(record),
                      icon: isRetrying
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh_rounded, size: 18),
                      label: Text(isRetrying ? 'Đang tải...' : 'Tải lại'),
                    )
                  else if (isDownloading)
                    TextButton.icon(
                      onPressed: _viewModel.isCancellingDownload(record.id)
                          ? null
                          : () async {
                              await _viewModel.cancelDownload(
                                record.episodeId,
                                record: record,
                              );
                            },
                      icon: const Icon(Icons.close, size: 16),
                      label: const Text('Hủy'),
                    )
                  else
                    FilledButton.tonalIcon(
                      onPressed: record.isPlayable
                          ? () => context.push(
                                buildWatchRoute(
                                  record.titleSlug,
                                  offlineId: record.id,
                                ),
                              )
                          : null,
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('Phát'),
                    ),
                  if (!isDownloading) ...[
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: 'Xóa bản tải',
                      onPressed: () => _viewModel.removeDownload(record),
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ],
                ],
              ],
            ),
            if (isDownloading) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: downloadingProgress,
                minHeight: 4,
              ),
            ],
          ],
        ),
      ),
    ),
    );
  }

  Widget _buildPendingQueueBanner() {
    final pending = _viewModel.pendingDownloadQueue;
    if (pending.isEmpty) return const SizedBox.shrink();
    final primary = Theme.of(context).colorScheme.primary;
    final first = pending.first;
    final detailLabel = pending.length == 1
        ? '${first.titleName} · ${first.episodeTitle}'
        : '${first.titleName} · ${first.episodeTitle} và ${pending.length - 1} tập khác';

    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: primary.withValues(alpha: 0.45)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.download_for_offline_rounded,
                  color: primary,
                  size: 22,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Còn ${pending.length} tập chưa hoàn tất tải xuống',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        detailLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: _viewModel.isResumingPendingQueue
                      ? null
                      : _handleResumePendingQueue,
                  icon: _viewModel.isResumingPendingQueue
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.play_arrow_rounded, size: 18),
                  label: Text(
                    _viewModel.isResumingPendingQueue
                        ? 'Đang tiếp tục...'
                        : 'Tiếp tục tải',
                  ),
                ),
                TextButton.icon(
                  onPressed: _viewModel.isResumingPendingQueue
                      ? null
                      : _handleClearPendingQueue,
                  icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                  label: const Text('Xóa hàng đợi'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDownloadsTab() {
    final items = _viewModel.downloads;
    final playableCount = items.where((d) => d.isPlayable).length;
    final hasPendingQueue = _viewModel.pendingDownloadQueue.isNotEmpty;

    return ValueListenableBuilder<Map<String, ActiveDownloadTask>>(
      valueListenable: _viewModel.activeDownloads,
      builder: (context, activeMap, _) {
        final activeTasks = activeMap.values.toList(growable: false);
        final visibleRecords = items
            .where(
              (record) => !(record.status == OfflineDownloadStatus.downloading &&
                  activeMap.containsKey(record.episodeId)),
            )
            .toList(growable: false);

        if (visibleRecords.isEmpty && activeTasks.isEmpty && !hasPendingQueue) {
          return const _LibraryEmptyState(
            icon: Icons.download_for_offline_outlined,
            message: 'Chưa có phim nào được tải xuống trên thiết bị này.',
          );
        }

        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: RefreshIndicator(
              onRefresh: () => _viewModel.load(force: true),
              child: CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.all(16),
                    sliver: SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildDownloadsSummaryCard(playableCount),
                          if (hasPendingQueue) ...[
                            const SizedBox(height: 14),
                            _buildPendingQueueBanner(),
                          ],
                          if (activeTasks.isNotEmpty) ...[
                            const SizedBox(height: 18),
                            ..._buildActiveDownloadsSection(
                              context,
                              activeTasks,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (visibleRecords.isNotEmpty)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      sliver: SliverList.builder(
                        itemCount: visibleRecords.length,
                        itemBuilder: (context, index) =>
                            _buildDownloadRecordCard(visibleRecords[index]),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
