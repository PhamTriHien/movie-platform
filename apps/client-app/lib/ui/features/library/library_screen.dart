import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/platform/platform_info.dart';
import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/offline_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../domain/models/offline_models.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/models/user_collection.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../app_router.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/fade_in_network_image.dart';
import '../../core/proxied_image_url.dart';
import '../../core/skeleton_box.dart';
import '../../core/title_card.dart';
import '../../core/tv_focus_utils.dart';
import 'library_view_model.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.catalogRepository,
    required this.offlineRepository,
    required this.authSession,
    this.profileRepository,
    this.userSyncRepository,
    this.activityBus,
    this.initialTab = 0,
  });

  final CatalogRepository catalogRepository;
  final OfflineRepository offlineRepository;
  final AuthSessionPort authSession;
  final ProfileRepository? profileRepository;
  final UserSyncRepository? userSyncRepository;
  final UserActivityBus? activityBus;
  final int initialTab;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen>
    with SingleTickerProviderStateMixin {
  late final LibraryViewModel _viewModel;
  late final TabController _tabController;
  final TextEditingController _historySearchController =
      TextEditingController();
  String? _selectedCollectionId;
  int _lastActiveCount = 0;

  bool get _showDownloadsTab => !PlatformInfo.isWeb;

  int get _tabCount => _showDownloadsTab ? 5 : 4;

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
      activityBus: widget.activityBus,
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
    _historySearchController.dispose();
    _tabController.dispose();
    _viewModel.dispose();
    super.dispose();
  }

  void _showMessage(String message) {
    if (!mounted || message.isEmpty) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _confirmClearAllWatchHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Xóa toàn bộ lịch sử xem?'),
        content: const Text(
          'Toàn bộ lịch sử và tiến trình xem trên hồ sơ hiện tại sẽ bị xóa.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Xóa tất cả'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _viewModel.clearAllWatchHistory();
    _historySearchController.clear();
    _viewModel.setHistorySearchQuery('');
    _showMessage('Đã xóa toàn bộ lịch sử xem.');
  }

  Future<void> _handlePurgeExpiredDownloads() async {
    final removed = await _viewModel.purgeExpiredDownloads();
    if (!mounted) return;
    if (removed > 0) {
      _showMessage('Đã dọn $removed bản tải hết hạn.');
    } else {
      _showMessage('Không có bản tải hết hạn nào cần dọn.');
    }
  }

  Future<void> _handleResumePendingQueue() async {
    final result = await _viewModel.resumePendingDownloadQueue();
    if (!mounted) return;
    if (result.error != null) {
      _showMessage(result.error!);
    } else if (result.resumed > 0) {
      _showMessage('Đã tiếp tục tải ${result.resumed} tập phim.');
    } else {
      _showMessage('Hàng đợi tải đã được cập nhật.');
    }
  }

  Future<void> _handleClearPendingQueue() async {
    await _viewModel.clearPendingDownloadQueue();
    if (!mounted) return;
    _showMessage('Đã xóa hàng đợi tải chưa hoàn tất.');
  }

  Future<void> _showCreateCollectionDialog() async {
    final nameController = TextEditingController();
    final createdName = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Tạo bộ sưu tập mới'),
        content: TextField(
          controller: nameController,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'Ví dụ: Phim cuối tuần, Yêu thích...',
          ),
          onSubmitted: (val) => Navigator.of(dialogContext).pop(val.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(nameController.text.trim()),
            child: const Text('Tạo'),
          ),
        ],
      ),
    );
    nameController.dispose();
    if (createdName == null || createdName.isEmpty || !mounted) return;
    final created = await _viewModel.createCollection(createdName);
    if (created != null) {
      _showMessage('Đã tạo bộ sưu tập "${created.name}".');
    }
  }

  Future<void> _showRenameCollectionDialog(UserCollection collection) async {
    final nameController = TextEditingController(text: collection.name);
    final nextName = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Đổi tên bộ sưu tập'),
        content: TextField(
          controller: nameController,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'Nhập tên bộ sưu tập...',
          ),
          onSubmitted: (val) => Navigator.of(dialogContext).pop(val.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(nameController.text.trim()),
            child: const Text('Lưu'),
          ),
        ],
      ),
    );
    nameController.dispose();
    if (nextName == null || nextName.isEmpty || !mounted) return;
    await _viewModel.renameCollection(collection.id, nextName);
    _showMessage('Đã đổi tên bộ sưu tập.');
  }

  Future<void> _confirmDeleteCollection(UserCollection collection) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Xóa bộ sưu tập?'),
        content: Text('Xóa bộ sưu tập "${collection.name}"?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Xóa'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _viewModel.deleteCollection(collection.id);
    if (_selectedCollectionId == collection.id && mounted) {
      setState(() => _selectedCollectionId = null);
    }
    _showMessage('Đã xóa bộ sưu tập "${collection.name}".');
  }

  Future<void> _showAssignTitleToCollectionDialog(TitleSummary title) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: _viewModel,
        builder: (context, _) {
          final collections = _viewModel.collections;
          return AlertDialog(
            title: Text(
              'Lưu "${title.title}" vào bộ sưu tập',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            content: SizedBox(
              width: 380,
              child: collections.isEmpty
                  ? const Text(
                      'Bạn chưa có bộ sưu tập nào. Hãy tạo bộ sưu tập mới để phân loại phim.',
                      style: TextStyle(color: AppTheme.textSecondary),
                    )
                  : ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 320),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: collections.length,
                        itemBuilder: (context, index) {
                          final col = collections[index];
                          final included = col.titleSlugs.contains(title.slug);
                          return CheckboxListTile(
                            value: included,
                            title: Text(
                              col.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text('${col.titleSlugs.length} phim'),
                            onChanged: (_) => _viewModel.toggleTitleInCollection(
                              col.id,
                              title.slug,
                            ),
                          );
                        },
                      ),
                    ),
            ),
            actions: [
              TextButton.icon(
                onPressed: _showCreateCollectionDialog,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Tạo mới'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Xong'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showPickWatchlistTitlesDialog(UserCollection collection) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: _viewModel,
        builder: (context, _) {
          final latest = _viewModel.collections
                  .where((c) => c.id == collection.id)
                  .firstOrNull ??
              collection;
          final savedTitles = _viewModel.watchlist;
          return AlertDialog(
            title: Text('Thêm phim vào "${latest.name}"'),
            content: SizedBox(
              width: 420,
              child: savedTitles.isEmpty
                  ? const Text(
                      'Danh sách Đã lưu hiện đang trống. Hãy lưu phim trước rồi thêm vào bộ sưu tập.',
                      style: TextStyle(color: AppTheme.textSecondary),
                    )
                  : ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 360),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: savedTitles.length,
                        itemBuilder: (context, index) {
                          final item = savedTitles[index];
                          final included =
                              latest.titleSlugs.contains(item.slug);
                          return CheckboxListTile(
                            value: included,
                            title: Text(
                              item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: item.releaseYear != null
                                ? Text('${item.releaseYear}')
                                : null,
                            onChanged: (_) => _viewModel.toggleTitleInCollection(
                              latest.id,
                              item.slug,
                            ),
                          );
                        },
                      ),
                    ),
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Xong'),
              ),
            ],
          );
        },
      ),
    );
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
            onPressed: () => _viewModel.load(force: true),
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
            const Tab(text: 'Bộ sưu tập'),
          ],
        ),
      ),
      body: ListenableBuilder(
        listenable: _viewModel,
        builder: (context, _) {
          final Widget body;
          if (_viewModel.isLoading &&
              _viewModel.continueWatching.isEmpty &&
              _viewModel.watchHistory.isEmpty &&
              _viewModel.watchlist.isEmpty &&
              _viewModel.downloads.isEmpty &&
              _viewModel.collections.isEmpty) {
            body = SkeletonPulseScope(
              key: const ValueKey('library-loading'),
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
          } else {
            body = TabBarView(
              key: const ValueKey('library-tabs'),
              controller: _tabController,
              children: [
                _buildContinueWatchingTab(),
                _buildWatchHistoryTab(),
                _buildWatchlistTab(),
                if (_showDownloadsTab) _buildDownloadsTab(),
                _buildCollectionsTab(),
              ],
            );
          }

          return AppStateSwitcher(child: body);
        },
      ),
    );
  }

  Widget _buildProgressThumbnail(ContinueWatchingItem item) {
    final rawBackdrop = item.backdropUrl?.trim();
    final hasBackdrop = rawBackdrop != null && rawBackdrop.isNotEmpty;
    final useCoverFit = hasBackdrop || item.posterAspect == 'landscape';
    final rawArtwork = hasBackdrop ? rawBackdrop : item.posterUrl;
    final imageUrl = resolveDisplayImageUrl(
      rawArtwork,
      apiBaseUrl: widget.authSession.apiBaseUrl,
      maxWidth: kIsWeb ? 240 : null,
      maxHeight: kIsWeb ? 140 : null,
      fit: kIsWeb ? (useCoverFit ? 'cover' : 'inside') : null,
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 96,
        height: 54,
        child: imageUrl == null
            ? const ColoredBox(
                color: AppTheme.surfaceElevated,
                child: Icon(
                  Icons.movie_outlined,
                  color: AppTheme.textSecondary,
                ),
              )
            : useCoverFit
                ? FadeInNetworkImage(
                    url: imageUrl,
                    fit: BoxFit.cover,
                    cacheWidth: kIsWeb ? null : 240,
                    filterQuality: FilterQuality.low,
                    errorBuilder: (_, _, _) => const ColoredBox(
                      color: AppTheme.surfaceElevated,
                    ),
                  )
                : FramedBackdropImage(
                    url: imageUrl,
                    cacheWidth: kIsWeb ? null : 240,
                    filterQuality: FilterQuality.low,
                    errorBuilder: (_, _, _) => const ColoredBox(
                      color: AppTheme.surfaceElevated,
                    ),
                  ),
      ),
    );
  }

  String _formatContinueSubtitle(ContinueWatchingItem item) {
    final parts = <String>[item.displayEpisodeTitle];
    if (item.positionSeconds > 0 && item.durationSeconds > 0) {
      parts.add(
        '${formatDurationShort(item.positionSeconds)} / ${formatDurationShort(item.durationSeconds)}',
      );
    } else if (item.positionSeconds > 0) {
      parts.add(formatDurationShort(item.positionSeconds));
    } else if (item.durationSeconds > 0) {
      parts.add(formatDurationShort(item.durationSeconds));
    }
    return parts.join(' · ');
  }

  String _formatHistorySubtitle(ContinueWatchingItem item) {
    if (item.completed) {
      return item.durationSeconds > 0
          ? '${item.displayEpisodeTitle} · ${formatDurationShort(item.durationSeconds)}'
          : item.displayEpisodeTitle;
    }
    return _formatContinueSubtitle(item);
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
          onRefresh: () => _viewModel.load(force: true),
          child: ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (context, index) {
              final item = items[index];
              return Card(
                clipBehavior: Clip.antiAlias,
                child: TvFocusable(
                  borderRadius: BorderRadius.circular(12),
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
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            _buildProgressThumbnail(item),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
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
    final allItems = _viewModel.watchHistory;
    final items = _viewModel.filteredWatchHistory;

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
                      builder: (context, value, _) => TextField(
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
                              return Card(
                                clipBehavior: Clip.antiAlias,
                                child: TvFocusable(
                                  borderRadius: BorderRadius.circular(12),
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
                                        padding: const EdgeInsets.all(12),
                                        child: Row(
                                          children: [
                                            _buildProgressThumbnail(item),
                                            const SizedBox(width: 14),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Row(
                                                    children: [
                                                      Expanded(
                                                        child: Text(
                                                          item.displayTitle,
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style:
                                                              const TextStyle(
                                                            fontWeight:
                                                                FontWeight.w700,
                                                            fontSize: 15,
                                                          ),
                                                        ),
                                                      ),
                                                      if (item.completed) ...[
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
                                                            color: Colors.green
                                                                .withValues(
                                                              alpha: 0.18,
                                                            ),
                                                            borderRadius:
                                                                BorderRadius
                                                                    .circular(
                                                              999,
                                                            ),
                                                          ),
                                                          child: const Text(
                                                            'Đã xem xong',
                                                            style: TextStyle(
                                                              color: Colors
                                                                  .greenAccent,
                                                              fontSize: 11,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w700,
                                                            ),
                                                          ),
                                                        ),
                                                      ],
                                                    ],
                                                  ),
                                                  const SizedBox(height: 4),
                                                  Text(
                                                    _formatHistorySubtitle(
                                                      item,
                                                    ),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: const TextStyle(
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
          ],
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

  Widget _buildDownloadsSummaryCard(int completedCount) {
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
                const Icon(
                  Icons.folder_outlined,
                  color: AppTheme.primary,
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
    return [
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
                                    : '${task.episodeTitle} · ${(task.progress * 100).round()}%',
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

  Widget _buildCompletedDownloadCard(LocalOfflineRecord record) {
    final posterUrl = resolveDisplayImageUrl(
      record.posterUrl,
      apiBaseUrl: widget.authSession.apiBaseUrl,
      maxWidth: kIsWeb ? 160 : null,
      maxHeight: kIsWeb ? 240 : null,
      fit: kIsWeb ? 'cover' : null,
    );

    return Card(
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
              onPressed: () => _viewModel.removeDownload(record),
              icon: const Icon(Icons.delete_outline),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPendingQueueBanner() {
    final pending = _viewModel.pendingDownloadQueue;
    if (pending.isEmpty) return const SizedBox.shrink();
    final first = pending.first;
    final detailLabel = pending.length == 1
        ? '${first.titleName} · ${first.episodeTitle}'
        : '${first.titleName} · ${first.episodeTitle} và ${pending.length - 1} tập khác';

    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppTheme.primary.withValues(alpha: 0.45)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.download_for_offline_rounded,
                  color: AppTheme.primary,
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
    final hasPendingQueue = _viewModel.pendingDownloadQueue.isNotEmpty;
    if (items.isEmpty) {
      return ValueListenableBuilder<Map<String, ActiveDownloadTask>>(
        valueListenable: _viewModel.activeDownloads,
        builder: (context, activeMap, _) {
          final activeTasks = activeMap.values.toList(growable: false);
          if (activeTasks.isEmpty && !hasPendingQueue) {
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
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    _buildDownloadsSummaryCard(items.length),
                    if (hasPendingQueue) ...[
                      const SizedBox(height: 14),
                      _buildPendingQueueBanner(),
                    ],
                    if (activeTasks.isNotEmpty) ...[
                      const SizedBox(height: 18),
                      ..._buildActiveDownloadsSection(context, activeTasks),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      );
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: RefreshIndicator(
          onRefresh: () => _viewModel.load(force: true),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _buildDownloadsSummaryCard(items.length),
              if (hasPendingQueue) ...[
                const SizedBox(height: 14),
                _buildPendingQueueBanner(),
              ],
              ValueListenableBuilder<Map<String, ActiveDownloadTask>>(
                valueListenable: _viewModel.activeDownloads,
                builder: (context, activeMap, _) {
                  final activeTasks = activeMap.values.toList(growable: false);
                  if (activeTasks.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 18),
                      ..._buildActiveDownloadsSection(context, activeTasks),
                    ],
                  );
                },
              ),
              const SizedBox(height: 16),
              for (final record in items) _buildCompletedDownloadCard(record),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCollectionsTab() {
    final collections = _viewModel.collections;
    final selectedCollection = _selectedCollectionId == null
        ? null
        : collections.where((c) => c.id == _selectedCollectionId).firstOrNull;

    if (selectedCollection != null) {
      return _buildCollectionDetailView(selectedCollection);
    }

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
                          return Card(
                            clipBehavior: Clip.antiAlias,
                            child: TvFocusable(
                              borderRadius: BorderRadius.circular(12),
                              ensureVisibleAlignment: 0.35,
                              semanticLabel: col.name,
                              onTap: () => setState(
                                () => _selectedCollectionId = col.id,
                              ),
                              builder: (_, _, _) => Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 12,
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 44,
                                      height: 44,
                                      decoration: BoxDecoration(
                                        color: AppTheme.navIndicator,
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      alignment: Alignment.center,
                                      child: const Icon(
                                        Icons.collections_bookmark_rounded,
                                        color: AppTheme.primary,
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
                                            overflow: TextOverflow.ellipsis,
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
                                              color: AppTheme.textSecondary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    PopupMenuButton<String>(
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

  Widget _buildCollectionDetailView(UserCollection collection) {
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
                        setState(() => _selectedCollectionId = null),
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
                          return Stack(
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
                          );
                        }
                        return Card(
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => context.push(buildTitleRoute(slug)),
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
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
                                  const SizedBox(height: 8),
                                  TextButton(
                                    onPressed: () =>
                                        _viewModel.removeTitleFromCollection(
                                      collection.id,
                                      slug,
                                    ),
                                    child: const Text('Gỡ'),
                                  ),
                                ],
                              ),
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
