import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../../core/platform/platform_info.dart';
import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/offline_repository.dart';
import '../../../data/repositories/playback_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../domain/models/offline_models.dart';
import '../../../domain/models/playback_models.dart';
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

part 'library_collections_tab.dart';
part 'library_continue_tab.dart';
part 'library_downloads_tab.dart';
part 'library_history_tab.dart';
part 'library_insights_card.dart';
part 'library_watchlist_tab.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.catalogRepository,
    required this.offlineRepository,
    required this.authSession,
    this.playbackRepository,
    this.profileRepository,
    this.userSyncRepository,
    this.activityBus,
    this.initialTab = 0,
  });

  final CatalogRepository catalogRepository;
  final OfflineRepository offlineRepository;
  final AuthSessionPort authSession;
  final PlaybackRepository? playbackRepository;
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
  int _activeTabIndex = 0;
  bool _insightsExpanded = false;

  bool get _showDownloadsTab => !PlatformInfo.isWeb;

  int get _tabCount => _showDownloadsTab ? 5 : 4;

  bool get _isHistoryTab => _activeTabIndex == 1;
  bool get _isWatchlistTab => _activeTabIndex == 2;
  bool get _isDownloadsTab => _showDownloadsTab && _activeTabIndex == 3;
  bool get _currentTabSupportsSelection =>
      _isHistoryTab || _isWatchlistTab || _isDownloadsTab;

  List<String> get _currentTabSelectableIds {
    if (_isHistoryTab) {
      return _viewModel.filteredWatchHistory
          .map((item) => item.episodeId)
          .toList(growable: false);
    }
    if (_isWatchlistTab) {
      return _viewModel.watchlist
          .map((item) => item.id)
          .toList(growable: false);
    }
    if (_isDownloadsTab) {
      final activeMap = widget.offlineRepository.activeDownloads.value;
      return _viewModel.downloads
          .where(
            (record) =>
                record.status != OfflineDownloadStatus.downloading &&
                !activeMap.containsKey(record.episodeId),
          )
          .map((record) => record.id)
          .toList(growable: false);
    }
    return const <String>[];
  }

  @override
  void initState() {
    super.initState();
    _activeTabIndex = widget.initialTab.clamp(0, _tabCount - 1);
    _tabController = TabController(
      length: _tabCount,
      vsync: this,
      initialIndex: _activeTabIndex,
    );
    _tabController.addListener(_onTabChanged);
    _viewModel = LibraryViewModel(
      catalogRepository: widget.catalogRepository,
      offlineRepository: widget.offlineRepository,
      authSession: widget.authSession,
      playbackRepository: widget.playbackRepository,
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
      final nextIndex = widget.initialTab.clamp(0, _tabCount - 1);
      if (nextIndex != _activeTabIndex) {
        _activeTabIndex = nextIndex;
        _viewModel.clearSelection();
      }
      _tabController.animateTo(nextIndex);
    }
  }

  void _onTabChanged() {
    final nextIndex = _tabController.index;
    if (nextIndex == _activeTabIndex) return;
    _activeTabIndex = nextIndex;
    _viewModel.clearSelection();
    if (mounted) {
      setState(() {});
    }
  }

  void _triggerSelectionHaptic() {
    if (PlatformInfo.isAndroid && !PlatformInfo.isAndroidTv) {
      HapticFeedback.selectionClick();
    }
  }

  void _enterSelectionOnLongPress(String id) {
    _triggerSelectionHaptic();
    _viewModel.enterSelectionMode(id);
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
    _tabController.removeListener(_onTabChanged);
    widget.offlineRepository.activeDownloads.removeListener(_onActiveChanged);
    _historySearchController.dispose();
    _tabController.dispose();
    _viewModel.dispose();
    super.dispose();
  }

  void _updateState(VoidCallback fn) {
    if (!mounted) return;
    setState(fn);
  }

  void _showMessage(String message) {
    if (!mounted || message.isEmpty) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _confirmClearAllWatchHistory() async {
    final confirmed = await showAppDialog<bool>(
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

  Future<void> _confirmBulkDelete() async {
    final count = _viewModel.selectedIds.length;
    if (count <= 0) return;
    final String title;
    final String content;
    final String confirmLabel;
    if (_isHistoryTab) {
      title = 'Xóa $count mục lịch sử?';
      content =
          'Các mục đã chọn sẽ bị xóa khỏi lịch sử xem của hồ sơ hiện tại.';
      confirmLabel = 'Xóa';
    } else if (_isWatchlistTab) {
      title = 'Bỏ lưu $count phim đã chọn?';
      content = 'Các phim đã chọn sẽ bị gỡ khỏi danh sách Đã lưu.';
      confirmLabel = 'Xóa';
    } else if (_isDownloadsTab) {
      title = 'Xóa $count bản tải đã chọn?';
      content =
          'Các tệp đã tải ngoại tuyến của những tập phim này sẽ bị xóa khỏi thiết bị.';
      confirmLabel = 'Xóa';
    } else {
      return;
    }

    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.danger,
              foregroundColor: Colors.white,
            ),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    if (_isHistoryTab) {
      final removed = await _viewModel.deleteSelectedWatchHistory();
      if (mounted && removed > 0) {
        _showMessage('Đã xóa $removed mục khỏi lịch sử xem.');
      }
    } else if (_isWatchlistTab) {
      final removed = await _viewModel.removeSelectedFromWatchlist();
      if (mounted && removed > 0) {
        _showMessage('Đã bỏ lưu $removed phim khỏi danh sách.');
      }
    } else if (_isDownloadsTab) {
      final removed = await _viewModel.deleteSelectedDownloads();
      if (mounted && removed > 0) {
        _showMessage('Đã xóa $removed bản tải xuống.');
      }
    }
  }

  Future<void> _showBulkAddToCollectionDialog() async {
    if (_viewModel.selectedIds.isEmpty) return;
    await showAppDialog<void>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: _viewModel,
        builder: (context, _) {
          final collections = _viewModel.collections;
          return AlertDialog(
            title: Text(
              'Thêm ${_viewModel.selectedIds.length} phim vào bộ sưu tập',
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
                          return ListTile(
                            leading: const Icon(
                              Icons.collections_bookmark_outlined,
                            ),
                            title: Text(
                              col.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text('${col.titleSlugs.length} phim'),
                            onTap: () async {
                              final added = await _viewModel
                                  .addSelectedWatchlistToCollection(col.id);
                              if (!dialogContext.mounted) return;
                              Navigator.of(dialogContext).pop();
                              if (!mounted) return;
                              _showMessage(
                                added > 0
                                    ? 'Đã thêm $added phim vào "${col.name}".'
                                    : 'Các phim đã chọn đã có trong "${col.name}".',
                              );
                            },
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
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Hủy'),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildBulkSelectionBar() {
    if (!_viewModel.isSelectionMode || !_currentTabSupportsSelection) {
      return const SizedBox.shrink();
    }
    final colors = AppThemeColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final selectableIds = _currentTabSelectableIds;
    final selectedCount = _viewModel.selectedIds.length;
    final allSelected = selectableIds.isNotEmpty &&
        selectableIds.every(_viewModel.isSelected);

    return Material(
      color: colors.surfaceElevated,
      elevation: 4,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: scheme.outlineVariant),
          ),
        ),
        child: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Đã chọn $selectedCount mục',
                      style: AppTheme.tabularFigures.copyWith(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        OutlinedButton(
                          onPressed: selectableIds.isEmpty || allSelected
                              ? null
                              : () => _viewModel.selectAll(selectableIds),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 36),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                            ),
                          ),
                          child: const Text('Chọn tất cả'),
                        ),
                        if (_isWatchlistTab)
                          FilledButton.tonalIcon(
                            onPressed: selectedCount == 0
                                ? null
                                : _showBulkAddToCollectionDialog,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 36),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                            ),
                            icon: const Icon(Icons.playlist_add, size: 18),
                            label: const Text('Thêm vào bộ sưu tập'),
                          ),
                        FilledButton.icon(
                          onPressed: selectedCount == 0
                              ? null
                              : _confirmBulkDelete,
                          style: FilledButton.styleFrom(
                            backgroundColor: AppTheme.danger,
                            foregroundColor: Colors.white,
                            minimumSize: const Size(0, 36),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                            ),
                          ),
                          icon: const Icon(Icons.delete_outline, size: 18),
                          label: const Text('Xóa'),
                        ),
                        TextButton(
                          onPressed: _viewModel.clearSelection,
                          style: TextButton.styleFrom(
                            minimumSize: const Size(0, 36),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                            ),
                          ),
                          child: const Text('Hủy'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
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

  Future<void> _handleRetryFailedDownload(LocalOfflineRecord record) async {
    final error = await _viewModel.retryFailedDownload(record);
    if (!mounted) return;
    if (error != null) {
      _showMessage(error);
    } else {
      _showMessage('Đã bắt đầu tải lại "${record.titleName}".');
    }
  }

  Future<void> _showCreateCollectionDialog() async {
    final nameController = TextEditingController();
    final createdName = await showAppDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Tạo bộ sưu tập mới'),
        content: TvTextFieldEscape(
          controller: nameController,
          builder: (context, focusNode) => TextField(
            focusNode: focusNode,
            controller: nameController,
            autofocus: true,
            decoration: const InputDecoration(
              hintText: 'Ví dụ: Phim cuối tuần, Yêu thích...',
            ),
            onSubmitted: (val) => Navigator.of(dialogContext).pop(val.trim()),
          ),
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
    final nextName = await showAppDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Đổi tên bộ sưu tập'),
        content: TvTextFieldEscape(
          controller: nameController,
          builder: (context, focusNode) => TextField(
            focusNode: focusNode,
            controller: nameController,
            autofocus: true,
            decoration: const InputDecoration(
              hintText: 'Nhập tên bộ sưu tập...',
            ),
            onSubmitted: (val) => Navigator.of(dialogContext).pop(val.trim()),
          ),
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
    final confirmed = await showAppDialog<bool>(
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
    await showAppDialog<void>(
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
    await showAppDialog<void>(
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

  Widget _buildProgressThumbnail(ContinueWatchingItem item) {
    final colors = AppThemeColors.of(context);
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
            ? ColoredBox(
                color: colors.surfaceElevated,
                child: const Icon(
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
                    errorBuilder: (_, _, _) => ColoredBox(
                      color: colors.surfaceElevated,
                    ),
                  )
                : FramedBackdropImage(
                    url: imageUrl,
                    cacheWidth: kIsWeb ? null : 240,
                    filterQuality: FilterQuality.low,
                    errorBuilder: (_, _, _) => ColoredBox(
                      color: colors.surfaceElevated,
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

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Thư viện'),
        actions: [
          ListenableBuilder(
            listenable: _viewModel,
            builder: (context, _) {
              if (!_currentTabSupportsSelection) {
                return const SizedBox.shrink();
              }
              if (_viewModel.isSelectionMode) {
                return TextButton(
                  onPressed: _viewModel.clearSelection,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  child: const Text('Hủy'),
                );
              }
              if (_currentTabSelectableIds.isEmpty) {
                return const SizedBox.shrink();
              }
              return TextButton.icon(
                onPressed: _viewModel.enterSelectionMode,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                icon: const Icon(Icons.checklist_rounded, size: 18),
                label: const Text('Chọn nhiều'),
              );
            },
          ),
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
          indicatorColor: primary,
          labelColor: primary,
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
              _viewModel.collections.isEmpty &&
              _viewModel.savedMoments.isEmpty) {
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
            final hasAnyData = _viewModel.watchHistory.isNotEmpty ||
                _viewModel.continueWatching.isNotEmpty ||
                _viewModel.watchlist.isNotEmpty ||
                _viewModel.collections.isNotEmpty;
            body = Column(
              key: const ValueKey('library-tabs'),
              children: [
                if (hasAnyData)
                  _LibraryInsightsCard(
                    insights: LibraryWatchInsights.compute(
                      watchHistory: _viewModel.watchHistory,
                      continueWatching: _viewModel.continueWatching,
                      watchlist: _viewModel.watchlist,
                      collections: _viewModel.collections,
                    ),
                    expanded: _insightsExpanded,
                    onToggleExpanded: () => setState(
                      () => _insightsExpanded = !_insightsExpanded,
                    ),
                  ),
                Expanded(
                  child: TabBarView(
                    controller: _tabController,
                    children: [
                      _buildContinueWatchingTab(),
                      _buildWatchHistoryTab(),
                      _buildWatchlistTab(),
                      if (_showDownloadsTab) _buildDownloadsTab(),
                      _buildCollectionsTab(),
                    ],
                  ),
                ),
                _buildBulkSelectionBar(),
              ],
            );
          }

          return AppStateSwitcher(child: body);
        },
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
