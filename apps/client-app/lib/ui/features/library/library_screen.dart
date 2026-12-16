import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/platform/platform_info.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/offline_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../domain/models/offline_models.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../app_router.dart';
import '../../core/app_theme.dart';
import '../../core/proxied_image_url.dart';
import '../../core/skeleton_box.dart';
import '../../core/title_card.dart';
import 'library_view_model.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.catalogRepository,
    required this.offlineRepository,
    required this.authSession,
    this.profileRepository,
    this.userSyncRepository,
    this.initialTab = 0,
  });

  final CatalogRepository catalogRepository;
  final OfflineRepository offlineRepository;
  final AuthSessionPort authSession;
  final ProfileRepository? profileRepository;
  final UserSyncRepository? userSyncRepository;
  final int initialTab;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen>
    with SingleTickerProviderStateMixin {
  late final LibraryViewModel _viewModel;
  late final TabController _tabController;
  int _lastActiveCount = 0;

  bool get _showDownloadsTab => !PlatformInfo.isWeb;

  int get _tabCount => _showDownloadsTab ? 4 : 3;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: _tabCount,
      vsync: this,
      initialIndex: widget.initialTab.clamp(0, _tabCount - 1),
    );
    _viewModel = LibraryViewModel(
      catalogRepository: widget.catalogRepository,
      offlineRepository: widget.offlineRepository,
      authSession: widget.authSession,
      profileRepository: widget.profileRepository,
      userSyncRepository: widget.userSyncRepository,
    )..load();
    _lastActiveCount = widget.offlineRepository.activeDownloads.value.length;
    widget.offlineRepository.activeDownloads.addListener(_onActiveChanged);
  }

  @override
  void didUpdateWidget(covariant LibraryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialTab != oldWidget.initialTab) {
      _tabController.animateTo(widget.initialTab.clamp(0, _tabCount - 1));
    }
  }

  void _onActiveChanged() {
    final currentCount = widget.offlineRepository.activeDownloads.value.length;
    if (currentCount < _lastActiveCount) {
      _viewModel.refreshDownloads();
    }
    _lastActiveCount = currentCount;
  }

  @override
  void dispose() {
    widget.offlineRepository.activeDownloads.removeListener(_onActiveChanged);
    _tabController.dispose();
    _viewModel.dispose();
    super.dispose();
  }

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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Thư viện'),
        actions: [
          IconButton(
            tooltip: 'Làm mới',
            onPressed: _viewModel.load,
            icon: const Icon(Icons.refresh),
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          indicatorColor: AppTheme.primary,
          labelColor: AppTheme.primary,
          unselectedLabelColor: AppTheme.textSecondary,
          tabs: [
            const Tab(text: 'Tiếp tục xem'),
            const Tab(text: 'Lịch sử đã xem'),
            const Tab(text: 'Đã lưu'),
            if (_showDownloadsTab) const Tab(text: 'Tải xuống'),
          ],
        ),
      ),
      body: ListenableBuilder(
        listenable: _viewModel,
        builder: (context, _) {
          if (_viewModel.isLoading &&
              _viewModel.continueWatching.isEmpty &&
              _viewModel.watchHistory.isEmpty &&
              _viewModel.watchlist.isEmpty &&
              _viewModel.downloads.isEmpty) {
            return SkeletonPulseScope(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 960),
                  child: ListView.separated(
                    padding: const EdgeInsets.all(16),
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: 4,
                    separatorBuilder: (_, _) => const SizedBox(height: 12),
                    itemBuilder: (_, _) => const SkeletonBox(
                      height: 92,
                      borderRadius: 12,
                    ),
                  ),
                ),
              ),
            );
          }

          return TabBarView(
            controller: _tabController,
            children: [
              _buildContinueWatchingTab(),
              _buildWatchHistoryTab(),
              _buildWatchlistTab(),
              if (_showDownloadsTab) _buildDownloadsTab(),
            ],
          );
        },
      ),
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

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: RefreshIndicator(
          onRefresh: _viewModel.load,
          child: ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (context, index) {
              final item = items[index];
              return Card(
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () async {
                    await context.push(
                      buildWatchRoute(
                        item.titleSlug,
                        episodeId: item.episodeId,
                      ),
                    );
                    if (mounted) _viewModel.load();
                  },
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: SizedBox(
                                width: 96,
                                height: 56,
                                child: () {
                                  final posterUrl = resolveDisplayImageUrl(
                                    item.posterUrl,
                                    apiBaseUrl: widget.authSession.apiBaseUrl,
                                  );
                                  if (posterUrl == null) {
                                    return const ColoredBox(
                                      color: AppTheme.surfaceElevated,
                                      child: Icon(
                                        Icons.movie_outlined,
                                        color: AppTheme.textSecondary,
                                      ),
                                    );
                                  }
                                  return Image.network(
                                    posterUrl,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) =>
                                        const ColoredBox(
                                      color: AppTheme.surfaceElevated,
                                    ),
                                  );
                                }(),
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 15,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '${item.episodeTitle} · ${formatDurationShort(item.positionSeconds)} / ${formatDurationShort(item.durationSeconds)}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: AppTheme.textSecondary,
                                      fontSize: 13,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: 'Xóa khỏi tiếp tục xem',
                              onPressed: () => _viewModel
                                  .dismissContinueWatching(item.episodeId),
                              icon: const Icon(Icons.close),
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
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildWatchHistoryTab() {
    final items = _viewModel.watchHistory;
    if (items.isEmpty) {
      return _LibraryEmptyState(
        icon: Icons.history,
        message: 'Chưa có lịch sử xem phim.',
        actionLabel: 'Khám phá ngay',
        onAction: () => context.go('/'),
      );
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: RefreshIndicator(
          onRefresh: _viewModel.load,
          child: ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (context, index) {
              final item = items[index];
              final posterUrl = resolveDisplayImageUrl(
                item.posterUrl,
                apiBaseUrl: widget.authSession.apiBaseUrl,
              );
              return Card(
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () async {
                    await context.push(
                      buildWatchRoute(
                        item.titleSlug,
                        episodeId: item.episodeId,
                      ),
                    );
                    if (mounted) _viewModel.load();
                  },
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: SizedBox(
                                width: 96,
                                height: 56,
                                child: posterUrl != null
                                    ? Image.network(
                                        posterUrl,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, _, _) =>
                                            const ColoredBox(
                                          color: AppTheme.surfaceElevated,
                                        ),
                                      )
                                    : const ColoredBox(
                                        color: AppTheme.surfaceElevated,
                                        child: Icon(
                                          Icons.movie_outlined,
                                          color: AppTheme.textSecondary,
                                        ),
                                      ),
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          item.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 15,
                                          ),
                                        ),
                                      ),
                                      if (item.completed) ...[
                                        const SizedBox(width: 8),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.green
                                                .withValues(alpha: 0.18),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                          child: const Text(
                                            'Đã xem xong',
                                            style: TextStyle(
                                              color: Colors.greenAccent,
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    item.completed
                                        ? '${item.episodeTitle} · ${formatDurationShort(item.durationSeconds)}'
                                        : '${item.episodeTitle} · ${formatDurationShort(item.positionSeconds)} / ${formatDurationShort(item.durationSeconds)}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: AppTheme.textSecondary,
                                      fontSize: 13,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton.tonal(
                              onPressed: () async {
                                await context.push(
                                  buildWatchRoute(
                                    item.titleSlug,
                                    episodeId: item.episodeId,
                                  ),
                                );
                                if (mounted) _viewModel.load();
                              },
                              child: Text(item.completed ? 'Xem lại' : 'Tiếp tục'),
                            ),
                            IconButton(
                              tooltip: 'Xóa khỏi lịch sử',
                              onPressed: () => _viewModel
                                  .removeFromWatchHistory(item.episodeId),
                              icon: const Icon(Icons.delete_outline),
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
              );
            },
          ),
        ),
      ),
    );
  }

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

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1100),
        child: RefreshIndicator(
          onRefresh: _viewModel.load,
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

              return Stack(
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
                          color: AppTheme.primary,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          child: Text(
                            'Tập mới',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              color: AppTheme.onPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    bottom: 42,
                    right: 4,
                    child: Material(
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
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildDownloadsTab() {
    return ValueListenableBuilder<Map<String, ActiveDownloadTask>>(
      valueListenable: _viewModel.activeDownloads,
      builder: (context, activeMap, _) {
        final activeTasks = activeMap.values.toList(growable: false);
        final items = _viewModel.downloads;

        if (activeTasks.isEmpty && items.isEmpty) {
          return const _LibraryEmptyState(
            icon: Icons.download_for_offline_outlined,
            message: 'Chưa có phim nào được tải xuống trên thiết bị này.',
          );
        }

        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: RefreshIndicator(
              onRefresh: _viewModel.load,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.folder_outlined,
                            color: AppTheme.primary,
                            size: 20,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              '${items.length} tập đã tải',
                              style:
                                  const TextStyle(fontWeight: FontWeight.w600),
                            ),
                          ),
                          Text(
                            'Dung lượng: ${_formatStorageBytes(_viewModel.totalStorageBytes)}',
                            style: const TextStyle(
                              color: AppTheme.textSecondary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (activeTasks.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    Text(
                      'Đang tải xuống (${activeTasks.length})',
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: AppTheme.primary,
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
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          task.titleName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          task.isCancelling
                                              ? '${task.episodeTitle} · Đang hủy...'
                                              : task.isPaused
                                                  ? '${task.episodeTitle} · Đã tạm dừng (${(task.progress * 100).round()}%)'
                                                  : '${task.episodeTitle} · ${(task.progress * 100).round()}%',
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: AppTheme.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    tooltip:
                                        task.isPaused ? 'Tiếp tục' : 'Tạm dừng',
                                    onPressed: task.isCancelling
                                        ? null
                                        : () {
                                            if (task.isPaused) {
                                              _viewModel.resumeDownload(
                                                task.episodeId,
                                              );
                                            } else {
                                              _viewModel.pauseDownload(
                                                task.episodeId,
                                              );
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
                                        : () => _viewModel
                                            .cancelDownload(task.episodeId),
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
                  ],
                  if (items.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    for (final record in items)
                      Card(
                        margin: const EdgeInsets.only(bottom: 12),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              Container(
                                width: 56,
                                height: 80,
                                decoration: BoxDecoration(
                                  color: AppTheme.surfaceElevated,
                                  borderRadius: BorderRadius.circular(8),
                                  border:
                                      Border.all(color: AppTheme.borderSubtle),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: () {
                                  final posterUrl = resolveDisplayImageUrl(
                                    record.posterUrl,
                                    apiBaseUrl: widget.authSession.apiBaseUrl,
                                  );
                                  if (posterUrl == null) {
                                    return const Icon(
                                      Icons.movie_outlined,
                                      color: AppTheme.textSecondary,
                                    );
                                  }
                                  return Image.network(
                                    posterUrl,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) => const Icon(
                                      Icons.movie_outlined,
                                      color: AppTheme.textSecondary,
                                    ),
                                  );
                                }(),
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
                                    Text(
                                      _statusLabel(record),
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: record.isPlayable
                                            ? AppTheme.primary
                                            : Colors.redAccent,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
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
                              const SizedBox(width: 4),
                              IconButton(
                                tooltip: 'Xóa bản tải',
                                onPressed: () =>
                                    _viewModel.removeDownload(record),
                                icon: const Icon(Icons.delete_outline),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _LibraryEmptyState extends StatelessWidget {
  const _LibraryEmptyState({
    required this.icon,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 52, color: AppTheme.textSecondary),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppTheme.textSecondary),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 16),
              FilledButton(
                onPressed: onAction,
                child: Text(actionLabel!),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
