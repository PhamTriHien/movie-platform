import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../../core/platform/platform_info.dart';
import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/billing_repository.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/coin_repository.dart';
import '../../../data/repositories/commercial_repository.dart';
import '../../../data/repositories/offline_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../data/repositories/review_repository.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../domain/models/offline_models.dart';
import '../../../domain/models/review_models.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../app_router.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/fade_in_network_image.dart';
import '../../core/payos_checkout_dialog.dart';
import '../../core/proxied_image_url.dart';
import '../../core/skeleton_box.dart';
import '../../core/title_card.dart';
import '../../core/trailer_player_dialog.dart';
import '../../core/tv_focus_utils.dart';
import '../../core/user_error_formatter.dart';
import 'title_detail_view_model.dart';

class TitleDetailScreen extends StatefulWidget {
  const TitleDetailScreen({
    super.key,
    required this.slug,
    required this.catalogRepository,
    required this.offlineRepository,
    required this.reviewRepository,
    required this.authSession,
    this.profileRepository,
    this.settingsRepository,
    this.billingRepository,
    this.commercialRepository,
    this.coinRepository,
    this.userSyncRepository,
    this.activityBus,
  });

  final String slug;
  final CatalogRepository catalogRepository;
  final OfflineRepository offlineRepository;
  final ReviewRepository reviewRepository;
  final AuthSessionPort authSession;
  final ProfileRepository? profileRepository;
  final SettingsRepository? settingsRepository;
  final BillingRepository? billingRepository;
  final CommercialRepository? commercialRepository;
  final CoinRepository? coinRepository;
  final UserSyncRepository? userSyncRepository;
  final UserActivityBus? activityBus;

  @override
  State<TitleDetailScreen> createState() => _TitleDetailScreenState();
}

class _TitleDetailScreenState extends State<TitleDetailScreen> {
  late TitleDetailViewModel _viewModel;
  final TextEditingController _episodeFilterController =
      TextEditingController();
  String _episodeFilter = '';
  int _selectedEpisodeRangeIndex = 0;
  bool _showAllFilteredEpisodes = false;
  static const int _episodeRangeSize = 24;

  @override
  void initState() {
    super.initState();
    _viewModel = _createViewModel()..load();
  }

  TitleDetailViewModel _createViewModel() {
    return TitleDetailViewModel(
      slug: widget.slug,
      catalogRepository: widget.catalogRepository,
      offlineRepository: widget.offlineRepository,
      profileRepository: widget.profileRepository,
      settingsRepository: widget.settingsRepository,
      reviewRepository: widget.reviewRepository,
      authSession: widget.authSession,
      billingRepository: widget.billingRepository,
      commercialRepository: widget.commercialRepository,
      coinRepository: widget.coinRepository,
      userSyncRepository: widget.userSyncRepository,
      activityBus: widget.activityBus,
    );
  }

  @override
  void didUpdateWidget(covariant TitleDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.slug != widget.slug) {
      _viewModel.dispose();
      _episodeFilterController.clear();
      _episodeFilter = '';
      _selectedEpisodeRangeIndex = 0;
      _showAllFilteredEpisodes = false;
      _viewModel = _createViewModel()..load();
    }
  }

  @override
  void dispose() {
    _episodeFilterController.dispose();
    _viewModel.dispose();
    super.dispose();
  }

  String _defaultAuthorName() {
    final email = widget.authSession.currentEmail?.trim();
    if (email != null && email.isNotEmpty) {
      final atIndex = email.indexOf('@');
      if (atIndex > 0) {
        return email.substring(0, atIndex);
      }
      return email;
    }
    return 'Khán giả';
  }

  Future<({String quality, int? maxHeight})?> _showDownloadQualityPicker() async {
    final settingsRepo = widget.settingsRepository;
    var selectedQuality = settingsRepo?.current.downloadQuality ??
        await widget.offlineRepository.getDefaultDownloadQuality();
    if (!const {'auto', '1080p', '720p', '480p'}.contains(selectedQuality)) {
      selectedQuality = 'auto';
    }
    var rememberDefault = false;
    if (!mounted) return null;

    const options = <({String key, String label, String subtitle})>[
      (key: 'auto', label: 'Tự động', subtitle: 'Tối ưu độ nét và dung lượng'),
      (key: '1080p', label: '1080p', subtitle: 'Full HD · Sắc nét'),
      (key: '720p', label: '720p', subtitle: 'HD · Cân bằng dung lượng'),
      (key: '480p', label: '480p', subtitle: 'Tiêu chuẩn · Tiết kiệm dung lượng'),
    ];

    final picked = await showAppAdaptiveSheet<String>(
      context: context,
      desktopWidth: 400,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.download_rounded,
                        color: AppTheme.primary,
                        size: 22,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Chất lượng tải xuống',
                          style: Theme.of(context)
                              .textTheme
                              .titleMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Đóng',
                        onPressed: () => Navigator.of(sheetContext).pop(),
                        icon: const Icon(Icons.close, size: 20),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  for (final opt in options)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Material(
                        color: selectedQuality == opt.key
                            ? AppTheme.navIndicator
                            : AppTheme.surfaceElevated,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(
                            color: selectedQuality == opt.key
                                ? AppTheme.primary
                                : AppTheme.borderSubtle,
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () => setSheetState(
                            () => selectedQuality = opt.key,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  selectedQuality == opt.key
                                      ? Icons.radio_button_checked
                                      : Icons.radio_button_off,
                                  color: selectedQuality == opt.key
                                      ? AppTheme.primary
                                      : AppTheme.textSecondary,
                                  size: 20,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        opt.label,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 14,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        opt.subtitle,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: AppTheme.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (settingsRepo != null)
                    CheckboxListTile(
                      value: rememberDefault,
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text(
                        'Ghi nhớ làm chất lượng mặc định',
                        style: TextStyle(fontSize: 13),
                      ),
                      onChanged: (value) => setSheetState(
                        () => rememberDefault = value == true,
                      ),
                    ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.of(sheetContext).pop(),
                          child: const Text('Hủy'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton(
                          onPressed: () =>
                              Navigator.of(sheetContext).pop(selectedQuality),
                          child: const Text('Tải xuống'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );

    if (picked == null) return null;
    if (rememberDefault && settingsRepo != null) {
      await settingsRepo.update(
        settingsRepo.current.copyWith(downloadQuality: picked),
      );
    }
    return (
      quality: picked,
      maxHeight: OfflineRepository.maxHeightForQuality(picked),
    );
  }

  Future<void> _handleDownload(EpisodeItem episode) async {
    final chosenQuality = await _showDownloadQualityPicker();
    if (chosenQuality == null || !mounted) return;
    final error = await _viewModel.downloadEpisode(
      episode,
      maxHeight: chosenQuality.maxHeight,
      useDefaultQualityIfNull: false,
    );
    if (!mounted) return;
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Tải xuống thất bại: $error')),
      );
    } else if (_viewModel.downloadedEpisodeIds.contains(episode.id)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đã thêm vào danh sách tải xuống.')),
      );
    }
  }

  Future<void> _handleBatchDownload(
    List<EpisodeItem> episodes, {
    bool isSingleMovie = false,
  }) async {
    final undownloaded = episodes
        .where(
          (ep) =>
              ep.supportsDownload &&
              !_viewModel.downloadedEpisodeIds.contains(ep.id),
        )
        .toList(growable: false);
    if (undownloaded.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Tất cả tập trong danh sách đã được tải.')),
      );
      return;
    }

    final selectedIds = <String>{
      for (final ep in undownloaded.take(10)) ep.id,
    };

    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Tải nhiều tập'),
              content: SizedBox(
                width: 420,
                height: 340,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Text(
                          'Đã chọn ${selectedIds.length}/${undownloaded.length} tập',
                          style: const TextStyle(color: AppTheme.textSecondary),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: () {
                            setDialogState(() {
                              if (selectedIds.length == undownloaded.length) {
                                selectedIds.clear();
                              } else {
                                selectedIds
                                  ..clear()
                                  ..addAll(undownloaded.map((e) => e.id));
                              }
                            });
                          },
                          child: Text(
                            selectedIds.length == undownloaded.length
                                ? 'Bỏ chọn tất cả'
                                : 'Chọn tất cả',
                          ),
                        ),
                      ],
                    ),
                    const Divider(),
                    Expanded(
                      child: ListView.builder(
                        itemCount: undownloaded.length,
                        itemBuilder: (context, index) {
                          final ep = undownloaded[index];
                          final checked = selectedIds.contains(ep.id);
                          return CheckboxListTile(
                            value: checked,
                            dense: true,
                            title: Text(
                              _formatEpisodeTileTitle(
                                ep,
                                isSingleMovie: isSingleMovie,
                              ),
                            ),
                            onChanged: (val) {
                              setDialogState(() {
                                if (val == true) {
                                  selectedIds.add(ep.id);
                                } else {
                                  selectedIds.remove(ep.id);
                                }
                              });
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: const Text('Hủy'),
                ),
                FilledButton(
                  onPressed: selectedIds.isEmpty
                      ? null
                      : () => Navigator.of(context).pop(true),
                  child: Text('Tải ${selectedIds.length} tập'),
                ),
              ],
            );
          },
        );
      },
    );

    if (confirmed != true || selectedIds.isEmpty || !mounted) return;

    final chosen = undownloaded
        .where((ep) => selectedIds.contains(ep.id))
        .toList(growable: false);

    final chosenQuality = await _showDownloadQualityPicker();
    if (chosenQuality == null || !mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Đang xếp hàng tải ${chosen.length} tập...')),
    );
    final error = await _viewModel.enqueueBatchDownload(
      chosen,
      maxHeight: chosenQuality.maxHeight,
      useDefaultQualityIfNull: false,
    );
    if (!mounted) return;
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error)),
      );
    }
  }

  Future<void> _handleShare(TitleDetail detail) async {
    final shareText = 'movieplatform://title/${detail.slug}';
    await Clipboard.setData(ClipboardData(text: shareText));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Đã sao chép liên kết phim.')),
    );
  }

  Future<void> _handleToggleWatchlist() async {
    try {
      await _viewModel.toggleWatchlist();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _viewModel.isInWatchlist
                ? 'Đã lưu vào danh sách theo dõi.'
                : 'Đã xóa khỏi danh sách theo dõi.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(formatUserError(e))),
      );
    }
  }

  Future<void> _openTrailer(String url) async {
    await showInlineTrailerDialog(
      context,
      trailerUrl: url,
      title: _viewModel.detail?.title ?? 'Trailer',
      apiBaseUrl: widget.authSession.apiBaseUrl,
    );
  }

  Future<void> _handleToggleReminder() async {
    final error = await _viewModel.toggleReminder();
    if (!mounted) return;
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error)),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _viewModel.hasReminder
              ? 'Đã bật nhắc lịch công chiếu.'
              : 'Đã tắt nhắc lịch.',
        ),
      ),
    );
  }

  Future<void> _handleRentTitle(TitleDetail detail) async {
    if (!widget.authSession.isSignedIn) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Vui lòng đăng nhập để thuê phim lẻ.')),
      );
      return;
    }

    final voucherController = TextEditingController();
    String? voucherCode;
    try {
      final confirmed = await showAppDialog<bool>(
        context: context,
        builder: (dialogContext) {
          final status = _viewModel.rentalStatus;
          return AlertDialog(
            title: Text('Thuê phim ${detail.title}'),
            content: SizedBox(
              width: 380,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Giá thuê: ${formatCurrencyVnd(status?.priceVnd ?? 29000)} · Hiệu lực ${status?.rentalHours ?? 72} giờ',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: voucherController,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(
                      labelText: 'Mã giảm giá (không bắt buộc)',
                      isDense: true,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Hủy'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Thanh toán VietQR'),
              ),
            ],
          );
        },
      );
      if (confirmed != true || !mounted) return;
      voucherCode = voucherController.text.trim();
    } finally {
      voucherController.dispose();
    }

    final error = await _viewModel.startRentalCheckout(
      voucherCode: voucherCode.isEmpty ? null : voucherCode,
    );
    if (!mounted) return;
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Không thể tạo đơn thuê: $error')),
      );
      return;
    }
    final checkout = _viewModel.latestRentalCheckout;
    if (checkout == null) return;

    final paid = await showAppDialog<bool>(
      context: context,
      builder: (context) => PayOsCheckoutDialog(
        title: 'Thuê phim ${detail.title}',
        checkout: checkout,
        onPollOrderStatus: _viewModel.fetchPayOsOrderStatus,
      ),
    );
    if (paid == true && mounted) {
      await _viewModel.refreshRentalStatus();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Thuê phim thành công! Chúc bạn xem vui.')),
      );
    }
  }

  Future<void> _openReportDialog(TitleDetail detail) async {
    final reasonController = TextEditingController();
    final detailsController = TextEditingController();
    var selectedType = 'broken_stream';
    var isSubmitting = false;
    final messenger = ScaffoldMessenger.of(context);

    try {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              return AlertDialog(
                title: Text('Báo cáo nội dung: ${detail.title}'),
                content: SizedBox(
                  width: 420,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          ChoiceChip(
                            label: const Text('Lỗi phát phim'),
                            selected: selectedType == 'broken_stream',
                            onSelected: (_) => setDialogState(
                              () => selectedType = 'broken_stream',
                            ),
                          ),
                          ChoiceChip(
                            label: const Text('Lỗi phụ đề'),
                            selected: selectedType == 'subtitle_issue',
                            onSelected: (_) => setDialogState(
                              () => selectedType = 'subtitle_issue',
                            ),
                          ),
                          ChoiceChip(
                            label: const Text('Bản quyền / DMCA'),
                            selected: selectedType == 'copyright_dmca',
                            onSelected: (_) => setDialogState(
                              () => selectedType = 'copyright_dmca',
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: reasonController,
                        decoration: const InputDecoration(
                          labelText: 'Lý do',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: detailsController,
                        minLines: 2,
                        maxLines: 4,
                        decoration: const InputDecoration(
                          labelText: 'Chi tiết thêm',
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: isSubmitting
                        ? null
                        : () => Navigator.of(dialogContext).pop(),
                    child: const Text('Hủy'),
                  ),
                  FilledButton(
                    onPressed: isSubmitting
                        ? null
                        : () async {
                            if (reasonController.text.trim().length < 2) {
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text('Vui lòng nhập lý do báo cáo.'),
                                ),
                              );
                              return;
                            }
                            setDialogState(() => isSubmitting = true);
                            final err = await _viewModel.submitContentReport(
                              reportType: selectedType,
                              reason: reasonController.text,
                              details: detailsController.text,
                            );
                            if (!dialogContext.mounted) return;
                            setDialogState(() => isSubmitting = false);
                            if (err != null) {
                              messenger.showSnackBar(SnackBar(content: Text(err)));
                              return;
                            }
                            Navigator.of(dialogContext).pop();
                            messenger.showSnackBar(
                              const SnackBar(
                                content: Text('Đã gửi báo cáo nội dung.'),
                              ),
                            );
                          },
                    child: Text(isSubmitting ? 'Đang gửi...' : 'Gửi báo cáo'),
                  ),
                ],
              );
            },
          );
        },
      );
    } finally {
      reasonController.dispose();
      detailsController.dispose();
    }
  }

  String _primaryButtonLabel(TitleDetail detail) {
    final progress = _viewModel.latestProgress;
    if (progress != null &&
        !progress.completed &&
        progress.positionSeconds >= 5) {
      final matched = detail.allEpisodes.cast<EpisodeItem?>().firstWhere(
            (e) => e?.id == progress.episodeId,
            orElse: () => null,
          );
      final epLabel = matched != null
          ? 'Tập ${matched.episodeNumber}'
          : progress.episodeTitle;
      return 'Tiếp tục · $epLabel (${formatDurationShort(progress.positionSeconds)})';
    }
    return 'Phát ngay';
  }

  String? _primaryTargetEpisodeId(
    TitleDetail detail,
    List<EpisodeItem> fallbackEpisodes,
  ) {
    final progress = _viewModel.latestProgress;
    if (progress != null &&
        !progress.completed &&
        progress.positionSeconds >= 5) {
      return progress.episodeId;
    }
    if (fallbackEpisodes.isNotEmpty) {
      return fallbackEpisodes.first.id;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ListenableBuilder(
        listenable: _viewModel,
        builder: (context, _) {
          final Widget body;
          if (_viewModel.isLoading && _viewModel.detail == null) {
            body = const _TitleDetailLoadingSkeleton(
              key: ValueKey('detail-loading'),
            );
          } else if (_viewModel.isBlockedByKidsMode) {
            body = Scaffold(
              key: const ValueKey('detail-kids-blocked'),
              appBar: AppBar(
                leading: !Navigator.of(context).canPop()
                    ? IconButton(
                        tooltip: 'Trang chủ',
                        onPressed: () => context.go('/'),
                        icon: const Icon(Icons.arrow_back),
                      )
                    : null,
                title: const Text('Chế độ trẻ em'),
              ),
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.child_care_rounded,
                        size: 52,
                        color: AppTheme.primary,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'Nội dung này không phù hợp với Chế độ trẻ em.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: () {
                          if (context.canPop()) {
                            context.pop();
                          } else {
                            context.go('/');
                          }
                        },
                        child: const Text('Quay lại'),
                      ),
                    ],
                  ),
                ),
              ),
            );
          } else if (_viewModel.errorMessage != null &&
              _viewModel.detail == null) {
            body = Scaffold(
              key: const ValueKey('detail-error'),
              appBar: AppBar(
                leading: !Navigator.of(context).canPop()
                    ? IconButton(
                        tooltip: 'Trang chủ',
                        onPressed: () => context.go('/'),
                        icon: const Icon(Icons.arrow_back),
                      )
                    : null,
                title: const Text('Chi tiết phim'),
              ),
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        size: 44,
                        color: AppTheme.textSecondary,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _viewModel.errorMessage!,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: _viewModel.load,
                        child: const Text('Thử lại'),
                      ),
                    ],
                  ),
                ),
              ),
            );
          } else if (_viewModel.detail == null) {
            body = const SizedBox.shrink(key: ValueKey('detail-empty'));
          } else {
            final detail = _viewModel.detail!;
            final seasons = detail.seasons;
            final episodesToShow = seasons.isNotEmpty
                ? seasons[_viewModel.selectedSeasonIndex].episodes
                : detail.allEpisodes;

            final primaryEpisodeId =
                _primaryTargetEpisodeId(detail, episodesToShow);
            final onPlayPrimary = primaryEpisodeId == null
                ? null
                : () async {
                    await context.push(
                      buildWatchRoute(detail.slug, episodeId: primaryEpisodeId),
                    );
                    if (mounted) {
                      _viewModel.refreshProgress();
                    }
                  };

            final isDesktop = MediaQuery.sizeOf(context).width >= 840;
            final backdropUrl = detail.backdropUrl ?? detail.posterUrl;
            final hasTrailer =
                detail.trailerUrl != null && detail.trailerUrl!.isNotEmpty;

            final actionButtons = <Widget>[
              if (onPlayPrimary != null) ...[
                FilledButton.icon(
                  onPressed: onPlayPrimary,
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: Text(_primaryButtonLabel(detail)),
                ),
                const SizedBox(height: 10),
              ],
              OutlinedButton.icon(
                onPressed: _handleToggleWatchlist,
                icon: Icon(
                  _viewModel.isInWatchlist
                      ? Icons.bookmark
                      : Icons.bookmark_border,
                  color: _viewModel.isInWatchlist ? AppTheme.primary : null,
                ),
                label: Text(
                  _viewModel.isInWatchlist
                      ? 'Đã lưu danh sách'
                      : 'Lưu danh sách',
                ),
              ),
              if (hasTrailer) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () => _openTrailer(detail.trailerUrl!),
                  icon: const Icon(Icons.ondemand_video),
                  label: const Text('Xem trailer'),
                ),
              ],
              if (widget.commercialRepository != null &&
                  _viewModel.supportsReminder) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed:
                      _viewModel.isUpdatingReminder ? null : _handleToggleReminder,
                  icon: Icon(
                    _viewModel.hasReminder
                        ? Icons.notifications_active
                        : Icons.notifications_none_outlined,
                    color: _viewModel.hasReminder ? AppTheme.primary : null,
                  ),
                  label: Text(
                    _viewModel.hasReminder
                        ? 'Đã bật nhắc lịch'
                        : 'Nhắc lịch công chiếu',
                  ),
                ),
              ],
              if (_viewModel.rentalStatus != null) ...[
                const SizedBox(height: 10),
                if (_viewModel.rentalStatus!.rented)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.navIndicator,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: AppTheme.primary.withValues(alpha: 0.5),
                      ),
                    ),
                    child: Text(
                      _viewModel.rentalStatus!.expiresAt != null
                          ? 'Đã thuê phim · Còn hạn đến ${_viewModel.rentalStatus!.expiresAt!.toLocal().toString().split('.').first}'
                          : 'Đã thuê phim (Đang hiệu lực)',
                      style: const TextStyle(
                        color: AppTheme.primary,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                  )
                else
                  FilledButton.tonalIcon(
                    onPressed: _viewModel.isRentingTitle
                        ? null
                        : () => _handleRentTitle(detail),
                    icon: const Icon(Icons.shopping_bag_outlined, size: 18),
                    label: Text(
                      'Thuê phim lẻ (${formatCurrencyVnd(_viewModel.rentalStatus!.priceVnd)} / ${_viewModel.rentalStatus!.rentalHours}h)',
                    ),
                  ),
              ],
              if (widget.commercialRepository != null) ...[
                const SizedBox(height: 10),
                TextButton.icon(
                  onPressed: () => _openReportDialog(detail),
                  icon: const Icon(Icons.flag_outlined, size: 18),
                  label: const Text('Báo cáo nội dung'),
                ),
              ],
            ];

            final episodesContent = ValueListenableBuilder<
                Map<String, ActiveDownloadTask>>(
              valueListenable: _viewModel.activeDownloads,
              builder: (context, activeMap, _) {
                final isSingleMovie = detail.type == TitleType.movie &&
                    episodesToShow.length <= 1;
                final downloadableEpisodes = episodesToShow
                    .where((e) => e.supportsDownload)
                    .toList(growable: false);
                return _EpisodesBlock(
                  seasons: seasons,
                  selectedSeasonIndex: _viewModel.selectedSeasonIndex,
                  episodes: episodesToShow,
                  isSingleMovie: isSingleMovie,
                  singleMovieDurationFallback:
                      _resolveSingleMovieDurationFallback(detail),
                  isUpcoming: detail.isUpcoming,
                  downloadedEpisodeIds: _viewModel.downloadedEpisodeIds,
                  activeDownloads: activeMap,
                  downloadProgressByEpisode: _viewModel.downloadProgressByEpisode,
                  activeProgressEpisodeId: _viewModel.latestProgress?.episodeId,
                  showFreeTierNotice: detail.type == TitleType.series &&
                      !_viewModel.hasUnlimitedEpisodesAccess &&
                      episodesToShow.any(
                        (e) => e.episodeNumber > _viewModel.freeEpisodeLimit,
                      ),
                  freeEpisodeLimit: _viewModel.freeEpisodeLimit,
                  unlockCostCoins: _viewModel.episodeUnlockCostCoins,
                  isEpisodeLocked: _viewModel.isEpisodeLocked,
                  isEpisodeUnlockedByCoins: _viewModel.isEpisodeUnlockedByCoins,
                  onOpenRewards: () async {
                    await context.push('/rewards');
                    if (mounted) {
                      _viewModel.refreshUnlocksAndPlan();
                    }
                  },
                  onOpenPlans: () async {
                    await context.push('/plans');
                    if (mounted) {
                      _viewModel.refreshUnlocksAndPlan();
                    }
                  },
                  rangeSize: _episodeRangeSize,
                  selectedRangeIndex: _selectedEpisodeRangeIndex,
                  filterQuery: _episodeFilter,
                  showAllFiltered: _showAllFilteredEpisodes,
                  filterController: _episodeFilterController,
                  onSelectRange: (idx) {
                    setState(() => _selectedEpisodeRangeIndex = idx);
                  },
                  onFilterChanged: (value) {
                    setState(() {
                      _episodeFilter = value;
                      _showAllFilteredEpisodes = false;
                    });
                  },
                  onToggleShowAllFiltered: () {
                    setState(
                      () => _showAllFilteredEpisodes =
                          !_showAllFilteredEpisodes,
                    );
                  },
                  onSelectSeason: (index) {
                    final hadLocalFilter = _selectedEpisodeRangeIndex != 0 ||
                        _episodeFilter.isNotEmpty ||
                        _showAllFilteredEpisodes;
                    _episodeFilterController.clear();
                    _selectedEpisodeRangeIndex = 0;
                    _episodeFilter = '';
                    _showAllFilteredEpisodes = false;
                    if (index != _viewModel.selectedSeasonIndex) {
                      _viewModel.selectSeason(index);
                    } else if (hadLocalFilter) {
                      setState(() {});
                    }
                  },
                  onWatchEpisode: (ep) async {
                    await context.push(
                      buildWatchRoute(detail.slug, episodeId: ep.id),
                    );
                    if (mounted) {
                      _viewModel.refreshProgress();
                    }
                  },
                  onDownloadEpisode: _handleDownload,
                  onCancelDownload: _viewModel.cancelDownload,
                  onBatchDownload: !PlatformInfo.isWeb &&
                          downloadableEpisodes.length > 1
                      ? () => _handleBatchDownload(
                            downloadableEpisodes,
                            isSingleMovie:
                                detail.type == TitleType.movie &&
                                    episodesToShow.length <= 1,
                          )
                      : null,
                );
              },
            );

            final relatedTitles = _viewModel.relatedTitles;
            final reviewsContent = _ReviewsSection(
              viewModel: _viewModel,
              defaultAuthorName: _defaultAuthorName(),
            );

            final allRelatedLandscape = relatedTitles.isNotEmpty &&
                relatedTitles.every((t) => t.isLandscapePoster);

            final reviewsSection = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.rate_review_outlined,
                      size: 20,
                      color: AppTheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Bình luận & Đánh giá (${_viewModel.reviewsResponse?.total ?? 0})',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                reviewsContent,
              ],
            );

            final relatedHeader = Row(
              children: [
                const Icon(
                  Icons.movie_filter_outlined,
                  size: 20,
                  color: AppTheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Phim tương tự & Đề xuất (${relatedTitles.length})',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
              ],
            );

            final relatedGridDelegate = allRelatedLandscape
                ? SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 280,
                    mainAxisSpacing: 16,
                    crossAxisSpacing: 16,
                    childAspectRatio:
                        MediaQuery.sizeOf(context).width < 520 ? 1.0 : 1.15,
                  )
                : const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 185,
                    mainAxisSpacing: 16,
                    crossAxisSpacing: 16,
                    childAspectRatio: 0.52,
                  );

            body = LayoutBuilder(
              key: const ValueKey('detail-content'),
              builder: (context, constraints) {
                final baseHorizontal = isDesktop ? 24.0 : 16.0;
                final contentSidePadding = baseHorizontal +
                    (constraints.maxWidth.isFinite &&
                            constraints.maxWidth > 1160
                        ? (constraints.maxWidth - 1160) / 2
                        : 0.0);

                return CustomScrollView(
                  slivers: [
                    SliverAppBar(
                      pinned: true,
                      expandedHeight: isDesktop ? 320 : 220,
                      backgroundColor: AppTheme.background,
                      surfaceTintColor: Colors.transparent,
                      leading: Padding(
                        padding: const EdgeInsets.all(8),
                        child: CircleAvatar(
                          backgroundColor: Colors.black.withValues(alpha: 0.52),
                          child: IconButton(
                            tooltip: 'Quay lại',
                            onPressed: () {
                              if (context.canPop()) {
                                context.pop();
                              } else {
                                context.go('/');
                              }
                            },
                            icon: const Icon(
                              Icons.arrow_back,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                        ),
                      ),
                      actions: [
                        Padding(
                          padding: const EdgeInsets.only(right: 12),
                          child: CircleAvatar(
                            backgroundColor:
                                Colors.black.withValues(alpha: 0.52),
                            child: IconButton(
                              tooltip: 'Chia sẻ',
                              onPressed: () => _handleShare(detail),
                              icon: const Icon(
                                Icons.share_outlined,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                          ),
                        ),
                      ],
                      flexibleSpace: FlexibleSpaceBar(
                        background: _BackdropBanner(
                          imageUrl: backdropUrl,
                          apiBaseUrl: widget.authSession.apiBaseUrl,
                          height: isDesktop ? 320 : 220,
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1160),
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              baseHorizontal,
                              8,
                              baseHorizontal,
                              isDesktop ? 32 : 28,
                            ),
                            child: isDesktop
                                ? Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          SizedBox(
                                            width: detail.isLandscapePoster
                                                ? 280
                                                : 240,
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                _PosterCard(
                                                  posterUrl: detail.posterUrl,
                                                  apiBaseUrl: widget
                                                      .authSession.apiBaseUrl,
                                                  aspectRatio:
                                                      detail.isLandscapePoster
                                                          ? 16 / 9
                                                          : 2 / 3,
                                                ),
                                                const SizedBox(height: 16),
                                                ...actionButtons,
                                              ],
                                            ),
                                          ),
                                          const SizedBox(width: 28),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                _MetadataSection(
                                                  detail: detail,
                                                  onSearchRoute: (route) =>
                                                      context.go(route),
                                                  onOpenPerson: (name) =>
                                                      context.push(
                                                    buildPersonRoute(name),
                                                  ),
                                                  showReminderButton: widget
                                                          .commercialRepository !=
                                                      null,
                                                  hasReminder:
                                                      _viewModel.hasReminder,
                                                  isUpdatingReminder: _viewModel
                                                      .isUpdatingReminder,
                                                  onToggleReminder:
                                                      _handleToggleReminder,
                                                ),
                                                if (detail.relatedSeasons
                                                        .length >=
                                                    2) ...[
                                                  const SizedBox(height: 20),
                                                  _RelatedSeasonsBar(
                                                    seasons:
                                                        detail.relatedSeasons,
                                                    currentSlug: detail.slug,
                                                    onSelectSeason: (slug) =>
                                                        context.push(
                                                      buildTitleRoute(slug),
                                                    ),
                                                  ),
                                                ],
                                                const SizedBox(height: 24),
                                                episodesContent,
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 32),
                                      const Divider(height: 1),
                                      const SizedBox(height: 24),
                                      reviewsSection,
                                    ],
                                  )
                                : Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      _MetadataSection(
                                        detail: detail,
                                        onSearchRoute: (route) =>
                                            context.go(route),
                                        onOpenPerson: (name) => context.push(
                                          buildPersonRoute(name),
                                        ),
                                        showReminderButton:
                                            widget.commercialRepository != null,
                                        hasReminder: _viewModel.hasReminder,
                                        isUpdatingReminder:
                                            _viewModel.isUpdatingReminder,
                                        onToggleReminder: _handleToggleReminder,
                                      ),
                                      const SizedBox(height: 16),
                                      ...actionButtons,
                                      if (detail.relatedSeasons.length >= 2) ...[
                                        const SizedBox(height: 20),
                                        _RelatedSeasonsBar(
                                          seasons: detail.relatedSeasons,
                                          currentSlug: detail.slug,
                                          onSelectSeason: (slug) =>
                                              context.push(
                                            buildTitleRoute(slug),
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: 24),
                                      episodesContent,
                                      const SizedBox(height: 28),
                                      const Divider(height: 1),
                                      const SizedBox(height: 20),
                                      reviewsSection,
                                    ],
                                  ),
                          ),
                        ),
                      ),
                    ),
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        contentSidePadding,
                        0,
                        contentSidePadding,
                        14,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Divider(height: 1),
                            SizedBox(height: isDesktop ? 24 : 20),
                            relatedHeader,
                          ],
                        ),
                      ),
                    ),
                    if (relatedTitles.isEmpty)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          contentSidePadding,
                          0,
                          contentSidePadding,
                          36,
                        ),
                        sliver: const SliverToBoxAdapter(
                          child: Card(
                            child: Padding(
                              padding: EdgeInsets.all(20),
                              child: Text(
                                'Chưa có phim tương tự được đề xuất.',
                                style: TextStyle(color: AppTheme.textSecondary),
                              ),
                            ),
                          ),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          contentSidePadding,
                          0,
                          contentSidePadding,
                          36,
                        ),
                        sliver: SliverGrid(
                          gridDelegate: relatedGridDelegate,
                          delegate: SliverChildBuilderDelegate(
                            (context, index) {
                              final item = relatedTitles[index];
                              return TitleCard(
                                title: item,
                                width: double.infinity,
                                aspectRatio:
                                    allRelatedLandscape ? 16 / 9 : 2 / 3,
                                onTap: () =>
                                    context.push(buildTitleRoute(item.slug)),
                              );
                            },
                            childCount: relatedTitles.length,
                            addAutomaticKeepAlives: false,
                          ),
                        ),
                      ),
                  ],
                );
              },
            );
          }

          return AppStateSwitcher(child: body);
        },
      ),
    );
  }
}

class _TitleDetailLoadingSkeleton extends StatelessWidget {
  const _TitleDetailLoadingSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final isDesktop = MediaQuery.sizeOf(context).width >= 840;

    return SkeletonPulseScope(
      child: Stack(
        children: [
          ListView(
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              SkeletonBox(
                width: double.infinity,
                height: isDesktop ? 320 : 220,
                borderRadius: 0,
              ),
              const SizedBox(height: 16),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1160),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: isDesktop ? 24 : 16,
                    ),
                    child: isDesktop
                        ? const Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 240,
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    AspectRatio(
                                      aspectRatio: 2 / 3,
                                      child: SkeletonBox(borderRadius: 12),
                                    ),
                                    SizedBox(height: 16),
                                    SkeletonBox(height: 44, borderRadius: 10),
                                    SizedBox(height: 10),
                                    SkeletonBox(height: 44, borderRadius: 10),
                                  ],
                                ),
                              ),
                              SizedBox(width: 28),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    SkeletonBox(
                                      width: 320,
                                      height: 28,
                                      borderRadius: 6,
                                    ),
                                    SizedBox(height: 12),
                                    SkeletonBox(
                                      width: double.infinity,
                                      height: 72,
                                      borderRadius: 8,
                                    ),
                                    SizedBox(height: 24),
                                    SkeletonBox(
                                      width: double.infinity,
                                      height: 64,
                                      borderRadius: 12,
                                    ),
                                    SizedBox(height: 10),
                                    SkeletonBox(
                                      width: double.infinity,
                                      height: 64,
                                      borderRadius: 12,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          )
                        : const Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SkeletonBox(
                                width: 220,
                                height: 26,
                                borderRadius: 6,
                              ),
                              SizedBox(height: 12),
                              SkeletonBox(
                                width: double.infinity,
                                height: 68,
                                borderRadius: 8,
                              ),
                              SizedBox(height: 16),
                              SkeletonBox(height: 44, borderRadius: 10),
                              SizedBox(height: 10),
                              SkeletonBox(height: 44, borderRadius: 10),
                              SizedBox(height: 24),
                              SkeletonBox(height: 64, borderRadius: 12),
                              SizedBox(height: 10),
                              SkeletonBox(height: 64, borderRadius: 12),
                            ],
                          ),
                  ),
                ),
              ),
            ],
          ),
          Positioned(
            top: 0,
            left: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: CircleAvatar(
                  backgroundColor: Colors.black.withValues(alpha: 0.52),
                  child: IconButton(
                    tooltip: 'Quay lại',
                    onPressed: () {
                      final router = GoRouter.maybeOf(context);
                      if (router != null) {
                        if (router.canPop()) {
                          router.pop();
                        } else {
                          router.go('/');
                        }
                      } else {
                        Navigator.of(context).maybePop();
                      }
                    },
                    icon: const Icon(
                      Icons.arrow_back,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BackdropBanner extends StatelessWidget {
  const _BackdropBanner({
    required this.imageUrl,
    this.apiBaseUrl,
    required this.height,
  });

  final String? imageUrl;
  final String? apiBaseUrl;
  final double height;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
    final width = MediaQuery.sizeOf(context).width;
    final safeWidth = width.isFinite && width > 0 ? width : 1280.0;
    final rawTargetWidth = (safeWidth * dpr).round();
    final bucketedWidth = rawTargetWidth <= 1280
        ? 1280
        : (rawTargetWidth <= 1600 ? 1600 : 1920);
    final bucketedHeight = bucketedWidth <= 1280 ? 540 : 720;
    final resolvedUrl = resolveDisplayImageUrl(
      imageUrl,
      apiBaseUrl: apiBaseUrl,
      maxWidth: kIsWeb ? bucketedWidth : null,
      maxHeight: kIsWeb ? bucketedHeight : null,
      fit: kIsWeb ? 'inside' : null,
    );
    return RepaintBoundary(
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (resolvedUrl != null)
              FadeInNetworkImage(
                url: resolvedUrl,
                fit: BoxFit.cover,
                cacheWidth: kIsWeb ? null : bucketedWidth,
                filterQuality: kIsWeb ? FilterQuality.low : FilterQuality.medium,
                errorBuilder: (_, _, _) =>
                    const ColoredBox(color: AppTheme.surfaceElevated),
              )
            else
              const ColoredBox(color: AppTheme.surfaceElevated),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.0, 0.5, 1.0],
                    colors: [
                      AppTheme.background.withValues(alpha: 0.25),
                      AppTheme.background.withValues(alpha: 0.55),
                      AppTheme.background,
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PosterCard extends StatelessWidget {
  const _PosterCard({
    required this.posterUrl,
    this.apiBaseUrl,
    this.aspectRatio = 2 / 3,
  });

  final String? posterUrl;
  final String? apiBaseUrl;
  final double aspectRatio;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
    final isLandscape = aspectRatio >= 1.2;
    final logicalWidth = isLandscape ? 280.0 : 240.0;
    final rawW = (logicalWidth * dpr).round().clamp(240, 560);
    final bucketW = ((rawW + 79) ~/ 80 * 80).clamp(240, 560);
    final rawH = (logicalWidth / aspectRatio * dpr).round().clamp(240, 560);
    final bucketH = ((rawH + 79) ~/ 80 * 80).clamp(240, 560);
    final resolvedPoster = resolveDisplayImageUrl(
      posterUrl,
      apiBaseUrl: apiBaseUrl,
      maxWidth: kIsWeb ? bucketW : null,
      maxHeight: kIsWeb ? bucketH : null,
      fit: kIsWeb ? 'cover' : null,
    );
    return RepaintBoundary(
      child: AspectRatio(
        aspectRatio: aspectRatio,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: resolvedPoster != null
                  ? FadeInNetworkImage(
                      url: resolvedPoster,
                      fit: BoxFit.cover,
                      cacheWidth: kIsWeb ? null : (isLandscape ? bucketW : null),
                      cacheHeight: kIsWeb ? null : (isLandscape ? null : bucketH),
                      filterQuality:
                          kIsWeb ? FilterQuality.low : FilterQuality.medium,
                      errorBuilder: (_, _, _) => const ColoredBox(
                        color: AppTheme.surfaceElevated,
                        child: Center(
                          child: Icon(
                            Icons.movie_outlined,
                            size: 48,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ),
                    )
                  : const ColoredBox(
                      color: AppTheme.surfaceElevated,
                      child: Center(
                        child: Icon(
                          Icons.movie_outlined,
                          size: 48,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.borderSubtle),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RelatedSeasonsBar extends StatelessWidget {
  const _RelatedSeasonsBar({
    required this.seasons,
    required this.currentSlug,
    required this.onSelectSeason,
  });

  final List<RelatedSeasonRef> seasons;
  final String currentSlug;
  final ValueChanged<String> onSelectSeason;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(
              Icons.layers_outlined,
              size: 18,
              color: AppTheme.primary,
            ),
            const SizedBox(width: 8),
            Text(
              'Các phần khác',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (var i = 0; i < seasons.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                ChoiceChip(
                  selected: seasons[i].slug == currentSlug,
                  label: Text(
                    seasons[i].releaseYear != null
                        ? 'Phần ${seasons[i].seasonNumber} (${seasons[i].releaseYear})'
                        : 'Phần ${seasons[i].seasonNumber}',
                  ),
                  tooltip: seasons[i].title,
                  onSelected: (_) {
                    if (seasons[i].slug != currentSlug) {
                      onSelectSeason(seasons[i].slug);
                    }
                  },
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _MetadataSection extends StatefulWidget {
  const _MetadataSection({
    required this.detail,
    required this.onSearchRoute,
    required this.onOpenPerson,
    this.showReminderButton = false,
    this.hasReminder = false,
    this.isUpdatingReminder = false,
    this.onToggleReminder,
  });

  final TitleDetail detail;
  final ValueChanged<String> onSearchRoute;
  final ValueChanged<String> onOpenPerson;
  final bool showReminderButton;
  final bool hasReminder;
  final bool isUpdatingReminder;
  final VoidCallback? onToggleReminder;

  @override
  State<_MetadataSection> createState() => _MetadataSectionState();
}

class _MetadataSectionState extends State<_MetadataSection> {
  bool _synopsisExpanded = false;

  @override
  Widget build(BuildContext context) {
    final detail = widget.detail;
    final onSearchRoute = widget.onSearchRoute;

    final isSingleMovie =
        detail.type == TitleType.movie && detail.allEpisodes.length <= 1;
    final episodeProgress = _formatEpisodeProgressLabel(detail);

    final releasePeriod = detail.formattedReleasePeriod;
    final releaseDateFull = detail.formattedReleaseDateFull;
    final synopsis = detail.synopsis?.trim();
    final isLongSynopsis = synopsis != null && synopsis.length > 280;

    final countryDisplay = detail.countries.isNotEmpty
        ? detail.countries
            .map((c) => c.name.trim())
            .where((n) => n.isNotEmpty)
            .join(', ')
        : detail.countryName?.trim();

    final detailRows = <(String, String)>[
      if (detail.originalTitle != null &&
          detail.originalTitle!.trim().isNotEmpty)
        ('Tên gốc', detail.originalTitle!.trim()),
      if (detail.alternativeNames.any((n) => n.trim().isNotEmpty))
        (
          'Tên khác',
          detail.alternativeNames
              .map((n) => n.trim())
              .where((n) => n.isNotEmpty)
              .join(', '),
        ),
      if (detail.statusLabel != null && detail.statusLabel!.trim().isNotEmpty)
        ('Trạng thái', detail.statusLabel!.trim()),
      if (releaseDateFull != null && releaseDateFull.trim().isNotEmpty)
        ('Công chiếu / Phát hành', releaseDateFull.trim()),
      if (detail.durationText != null &&
          detail.durationText!.trim().isNotEmpty)
        ('Thời lượng', detail.durationText!.trim()),
      if (!isSingleMovie &&
          episodeProgress != null &&
          episodeProgress.trim().isNotEmpty)
        ('Số tập', episodeProgress.trim()),
      if (countryDisplay != null && countryDisplay.isNotEmpty)
        ('Quốc gia', countryDisplay),
      if (detail.lang != null && detail.lang!.trim().isNotEmpty)
        ('Ngôn ngữ', detail.lang!.trim()),
      if (detail.quality != null && detail.quality!.trim().isNotEmpty)
        ('Chất lượng', detail.quality!.trim()),
      if (detail.ageRating != null && detail.ageRating!.trim().isNotEmpty)
        ('Độ tuổi', detail.ageRating!.trim()),
      if (detail.awards != null && detail.awards!.trim().isNotEmpty)
        ('Giải thưởng', detail.awards!.trim()),
      if (detail.showtimes != null && detail.showtimes!.trim().isNotEmpty)
        ('Lịch chiếu', detail.showtimes!.trim()),
      if (detail.notify != null && detail.notify!.trim().isNotEmpty)
        ('Thông báo', detail.notify!.trim()),
    ];

    final ratingLabel = (detail.rating != null && detail.rating! > 0)
        ? (detail.voteCount != null && detail.voteCount! > 0
            ? '${detail.rating!.toStringAsFixed(1)} (${_formatVotesCompact(detail.voteCount!)})'
            : detail.rating!.toStringAsFixed(1))
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (detail.isUpcoming) ...[
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppTheme.surfaceElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: AppTheme.primary.withValues(alpha: 0.55),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.event_available_rounded,
                  color: AppTheme.primary,
                  size: 24,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Phim sắp công chiếu',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          color: AppTheme.primary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'Công chiếu dự kiến: ${releaseDateFull ?? releasePeriod ?? 'Đang cập nhật lịch chiếu'}',
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      if (widget.showReminderButton &&
                          widget.onToggleReminder != null) ...[
                        const SizedBox(height: 10),
                        FilledButton.tonalIcon(
                          onPressed: widget.isUpdatingReminder
                              ? null
                              : widget.onToggleReminder,
                          icon: Icon(
                            widget.hasReminder
                                ? Icons.notifications_active
                                : Icons.notifications_none_outlined,
                            size: 18,
                          ),
                          label: Text(
                            widget.hasReminder
                                ? 'Đã bật nhắc lịch'
                                : 'Nhắc lịch công chiếu',
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
        Text(
          detail.title,
          style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w800,
                color: AppTheme.textPrimary,
              ),
        ),
        if (detail.originalTitle != null &&
            detail.originalTitle!.trim().isNotEmpty &&
            detail.originalTitle!.trim().toLowerCase() !=
                detail.title.trim().toLowerCase()) ...[
          const SizedBox(height: 4),
          Text(
            detail.originalTitle!,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: AppTheme.textSecondary,
                ),
          ),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (ratingLabel != null)
              Chip(
                avatar: const Icon(
                  Icons.star_rounded,
                  size: 16,
                  color: AppTheme.primary,
                ),
                label: Text(ratingLabel),
              ),
            ActionChip(
              label: Text(
                detail.type == TitleType.series ? 'Phim bộ' : 'Phim lẻ',
              ),
              onPressed: () => onSearchRoute(
                '/search?type=${detail.type == TitleType.series ? 'series' : 'movie'}',
              ),
            ),
            if (detail.statusLabel != null &&
                detail.statusLabel!.trim().isNotEmpty)
              Chip(label: Text(detail.statusLabel!.trim())),
            if (detail.quality != null && detail.quality!.isNotEmpty)
              Chip(label: Text(detail.quality!)),
            if (detail.lang != null && detail.lang!.isNotEmpty)
              Chip(label: Text(detail.lang!)),
            if (detail.durationText != null &&
                detail.durationText!.trim().isNotEmpty)
              Chip(label: Text(detail.durationText!.trim())),
            if (episodeProgress != null && episodeProgress.isNotEmpty)
              Chip(label: Text(episodeProgress)),
            if (releasePeriod != null && releasePeriod.isNotEmpty)
              Chip(label: Text(releasePeriod)),
            if (detail.countries.isNotEmpty)
              for (final c in detail.countries)
                ActionChip(
                  label: Text(c.name),
                  onPressed: () => onSearchRoute(
                    '/search?country=${Uri.encodeQueryComponent(c.slug)}',
                  ),
                )
            else if (detail.countryName != null &&
                detail.countryName!.isNotEmpty)
              ActionChip(
                label: Text(detail.countryName!),
                onPressed: detail.countryCode != null &&
                        detail.countryCode!.isNotEmpty
                    ? () => onSearchRoute(
                          '/search?country=${Uri.encodeQueryComponent(detail.countryCode!)}',
                        )
                    : null,
              ),
            if (detail.ageRating != null && detail.ageRating!.isNotEmpty)
              Chip(label: Text(detail.ageRating!)),
            for (final genre in detail.genres)
              ActionChip(
                label: Text(genre.name),
                onPressed: () => onSearchRoute(
                  '/search?genre=${Uri.encodeQueryComponent(genre.slug)}',
                ),
              ),
          ],
        ),
        const SizedBox(height: 18),
        const Text(
          'Nội dung phim',
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontSize: 15,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        if (synopsis != null && synopsis.isNotEmpty) ...[
          AnimatedSize(
            duration: AppMotion.duration(context, AppMotion.medium),
            curve: AppMotion.easeOut,
            alignment: Alignment.topLeft,
            child: Text(
              synopsis,
              maxLines: (!isLongSynopsis || _synopsisExpanded) ? null : 4,
              overflow: (!isLongSynopsis || _synopsisExpanded)
                  ? TextOverflow.visible
                  : TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: AppTheme.textPrimary.withValues(alpha: 0.9),
                    height: 1.6,
                  ),
            ),
          ),
          if (isLongSynopsis)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () =>
                    setState(() => _synopsisExpanded = !_synopsisExpanded),
                child: Text(_synopsisExpanded ? 'Thu gọn' : 'Xem thêm'),
              ),
            ),
        ] else
          Text(
            'Nội dung mô tả phim đang được cập nhật.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: AppTheme.textSecondary,
                  height: 1.6,
                ),
          ),
        if (detailRows.isNotEmpty) ...[
          const SizedBox(height: 16),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppTheme.surfaceElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Thông tin chi tiết',
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final isTwoCol = constraints.maxWidth >= 520;
                    final colWidth = isTwoCol
                        ? (constraints.maxWidth - 20) / 2
                        : constraints.maxWidth;
                    return Wrap(
                      spacing: 20,
                      runSpacing: 12,
                      children: [
                        for (final entry in detailRows)
                          SizedBox(
                            width: colWidth,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  entry.$1,
                                  style: const TextStyle(
                                    color: AppTheme.textSecondary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  entry.$2,
                                  style: const TextStyle(
                                    color: AppTheme.textPrimary,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ],
        if (detail.directors.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Text(
            'Đạo diễn',
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final director in detail.directors)
                ActionChip(
                  label: Text(director),
                  onPressed: () => widget.onOpenPerson(director),
                ),
            ],
          ),
        ],
        if (detail.writers.isNotEmpty) ...[
          const SizedBox(height: 12),
          const Text(
            'Biên kịch',
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final writer in detail.writers)
                ActionChip(
                  label: Text(writer),
                  onPressed: () => widget.onOpenPerson(writer),
                ),
            ],
          ),
        ],
        if (detail.actors.isNotEmpty) ...[
          const SizedBox(height: 12),
          const Text(
            'Diễn viên',
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final actor in detail.actors)
                ActionChip(
                  label: Text(actor),
                  onPressed: () => widget.onOpenPerson(actor),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _EpisodesBlock extends StatelessWidget {
  const _EpisodesBlock({
    required this.seasons,
    required this.selectedSeasonIndex,
    required this.episodes,
    this.isSingleMovie = false,
    this.singleMovieDurationFallback,
    this.isUpcoming = false,
    required this.downloadedEpisodeIds,
    required this.activeDownloads,
    required this.downloadProgressByEpisode,
    required this.activeProgressEpisodeId,
    this.showFreeTierNotice = false,
    this.freeEpisodeLimit = 3,
    this.unlockCostCoins = 20,
    this.isEpisodeLocked,
    this.isEpisodeUnlockedByCoins,
    this.onOpenRewards,
    this.onOpenPlans,
    required this.rangeSize,
    required this.selectedRangeIndex,
    required this.filterQuery,
    required this.showAllFiltered,
    required this.filterController,
    required this.onSelectRange,
    required this.onFilterChanged,
    required this.onToggleShowAllFiltered,
    required this.onSelectSeason,
    required this.onWatchEpisode,
    required this.onDownloadEpisode,
    required this.onCancelDownload,
    this.onBatchDownload,
  });

  final List<SeasonItem> seasons;
  final int selectedSeasonIndex;
  final List<EpisodeItem> episodes;
  final bool isSingleMovie;
  final String? singleMovieDurationFallback;
  final bool isUpcoming;
  final Set<String> downloadedEpisodeIds;
  final Map<String, ActiveDownloadTask> activeDownloads;
  final Map<String, double> downloadProgressByEpisode;
  final String? activeProgressEpisodeId;
  final bool showFreeTierNotice;
  final int freeEpisodeLimit;
  final int unlockCostCoins;
  final bool Function(EpisodeItem)? isEpisodeLocked;
  final bool Function(EpisodeItem)? isEpisodeUnlockedByCoins;
  final VoidCallback? onOpenRewards;
  final VoidCallback? onOpenPlans;
  static const int _filteredRenderLimit = 48;

  final int rangeSize;
  final int selectedRangeIndex;
  final String filterQuery;
  final bool showAllFiltered;
  final TextEditingController filterController;
  final ValueChanged<int> onSelectRange;
  final ValueChanged<String> onFilterChanged;
  final VoidCallback onToggleShowAllFiltered;
  final ValueChanged<int> onSelectSeason;
  final ValueChanged<EpisodeItem> onWatchEpisode;
  final ValueChanged<EpisodeItem> onDownloadEpisode;
  final ValueChanged<String> onCancelDownload;
  final VoidCallback? onBatchDownload;

  @override
  Widget build(BuildContext context) {
    final trimmedFilter = filterQuery.trim().toLowerCase();
    final filtered = trimmedFilter.isEmpty
        ? episodes
        : episodes
            .where(
              (ep) =>
                  '${ep.episodeNumber}'.contains(trimmedFilter) ||
                  ep.title.toLowerCase().contains(trimmedFilter),
            )
            .toList(growable: false);

    final useRanges = trimmedFilter.isEmpty && episodes.length > rangeSize;
    final rangeCount = useRanges ? (episodes.length / rangeSize).ceil() : 1;
    final safeRangeIndex =
        selectedRangeIndex.clamp(0, rangeCount > 0 ? rangeCount - 1 : 0);

    final hasOverflowingFilter =
        trimmedFilter.isNotEmpty && filtered.length > _filteredRenderLimit;
    final visibleEpisodes = useRanges
        ? filtered.sublist(
            safeRangeIndex * rangeSize,
            ((safeRangeIndex + 1) * rangeSize).clamp(0, filtered.length),
          )
        : (hasOverflowingFilter && !showAllFiltered
            ? filtered.sublist(0, _filteredRenderLimit)
            : filtered);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (seasons.length > 1) ...[
          DropdownButtonFormField<int>(
            initialValue: selectedSeasonIndex,
            decoration: const InputDecoration(labelText: 'Chọn mùa'),
            items: [
              for (var i = 0; i < seasons.length; i++)
                DropdownMenuItem(
                  value: i,
                  child: Text(
                    seasons[i].name ?? 'Mùa ${seasons[i].seasonNumber}',
                  ),
                ),
            ],
            onChanged: (value) {
              if (value != null) onSelectSeason(value);
            },
          ),
          const SizedBox(height: 16),
        ],
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Text(
              'Danh sách tập (${episodes.length})',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (onBatchDownload != null)
                  OutlinedButton.icon(
                    onPressed: onBatchDownload,
                    icon: const Icon(Icons.download_for_offline_outlined,
                        size: 18),
                    label: const Text('Tải nhiều tập'),
                  ),
                if (episodes.length > rangeSize) ...[
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 170,
                    child: TvTextFieldEscape(
                      controller: filterController,
                      builder: (context, focusNode) => TextField(
                        focusNode: focusNode,
                        controller: filterController,
                        onChanged: onFilterChanged,
                        decoration: const InputDecoration(
                          hintText: 'Tìm tập...',
                          isDense: true,
                          prefixIcon: Icon(Icons.search, size: 18),
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
        if (useRanges) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < rangeCount; i++)
                ChoiceChip(
                  label: Text(
                    '${i * rangeSize + 1}–${((i + 1) * rangeSize).clamp(0, episodes.length)}',
                  ),
                  selected: safeRangeIndex == i,
                  onSelected: (_) => onSelectRange(i),
                ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        if (showFreeTierNotice) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: AppTheme.surfaceElevated,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: AppTheme.primary.withValues(alpha: 0.4),
              ),
            ),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Miễn phí $freeEpisodeLimit tập đầu · Tập sau mở bằng $unlockCostCoins Xu hoặc xem quảng cáo',
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppTheme.textPrimary,
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (onOpenRewards != null)
                      TextButton(
                        onPressed: onOpenRewards,
                        child: const Text('Nhận Xu'),
                      ),
                    if (onOpenPlans != null)
                      TextButton(
                        onPressed: onOpenPlans,
                        child: const Text('Nâng cấp'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
        if (visibleEpisodes.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                isUpcoming
                    ? 'Phim sắp công chiếu — chưa mở tập phát trực tuyến. Bạn có thể xem trailer hoặc lưu danh sách theo dõi.'
                    : 'Hiện chưa có tập khả dụng.',
                style: const TextStyle(color: AppTheme.textSecondary),
              ),
            ),
          )
        else
          for (final episode in visibleEpisodes)
            _EpisodeTile(
              episode: episode,
              isSingleMovie: isSingleMovie,
              durationFallback:
                  isSingleMovie ? singleMovieDurationFallback : null,
              isDownloaded: downloadedEpisodeIds.contains(episode.id),
              isCurrentProgress: activeProgressEpisodeId == episode.id,
              isLocked: isEpisodeLocked?.call(episode) ?? false,
              isUnlockedByCoins: isEpisodeUnlockedByCoins?.call(episode) ?? false,
              unlockCostCoins: unlockCostCoins,
              activeTask: activeDownloads[episode.id],
              downloadProgress: downloadProgressByEpisode[episode.id] ??
                  activeDownloads[episode.id]?.progress,
              onWatch: () => onWatchEpisode(episode),
              onDownload: () => onDownloadEpisode(episode),
              onCancelDownload: () => onCancelDownload(episode.id),
            ),
        if (hasOverflowingFilter)
          Align(
            alignment: Alignment.center,
            child: TextButton(
              onPressed: onToggleShowAllFiltered,
              child: Text(showAllFiltered ? 'Thu gọn' : 'Xem thêm'),
            ),
          ),
      ],
    );
  }
}

class _EpisodeTile extends StatelessWidget {
  const _EpisodeTile({
    required this.episode,
    this.isSingleMovie = false,
    this.durationFallback,
    required this.isDownloaded,
    required this.isCurrentProgress,
    this.isLocked = false,
    this.isUnlockedByCoins = false,
    this.unlockCostCoins = 20,
    required this.activeTask,
    required this.downloadProgress,
    required this.onWatch,
    required this.onDownload,
    required this.onCancelDownload,
  });

  final EpisodeItem episode;
  final bool isSingleMovie;
  final String? durationFallback;
  final bool isDownloaded;
  final bool isCurrentProgress;
  final bool isLocked;
  final bool isUnlockedByCoins;
  final int unlockCostCoins;
  final ActiveDownloadTask? activeTask;
  final double? downloadProgress;
  final VoidCallback onWatch;
  final VoidCallback onDownload;
  final VoidCallback onCancelDownload;

  @override
  Widget build(BuildContext context) {
    final isDownloading = activeTask != null || downloadProgress != null;
    final tileTitle = _formatEpisodeTileTitle(
      episode,
      isSingleMovie: isSingleMovie,
    );
    final subtitleText = _formatEpisodeSubtitle(
      episode,
      fallbackDurationText: durationFallback,
    );

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      shape: isCurrentProgress
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: AppTheme.primary),
            )
          : null,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Expanded(
              child: TvFocusable(
                borderRadius: BorderRadius.circular(8),
                ensureVisibleAlignment: 0.35,
                semanticLabel: tileTitle,
                onTap: onWatch,
                builder: (_, _, _) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            tileTitle,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        if (isLocked) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.surfaceElevated,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: AppTheme.primary.withValues(alpha: 0.45),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.lock_outline,
                                  size: 12,
                                  color: AppTheme.primary,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '$unlockCostCoins Xu',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: AppTheme.primary,
                                    fontFeatures: [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ] else if (isUnlockedByCoins) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.green.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: const Text(
                              'Đã mở bằng Xu',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: Colors.greenAccent,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (subtitleText != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        subtitleText,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.textSecondary,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                    if (isDownloading) ...[
                      const SizedBox(height: 8),
                      LinearProgressIndicator(
                        value: (downloadProgress ?? 0) > 0
                            ? downloadProgress
                            : null,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (!PlatformInfo.isWeb &&
                (episode.supportsDownload || isDownloading)) ...[
              if (isDownloading)
                IconButton(
                  tooltip: 'Hủy tải',
                  onPressed: activeTask?.isCancelling == true
                      ? null
                      : onCancelDownload,
                  icon: const Icon(Icons.cancel_outlined, color: Colors.redAccent),
                )
              else
                IconButton(
                  tooltip: isDownloaded ? 'Đã tải ngoại tuyến' : 'Tải ngoại tuyến',
                  onPressed: onDownload,
                  icon: Icon(
                    isDownloaded ? Icons.download_done : Icons.download_outlined,
                    color: isDownloaded ? AppTheme.primary : null,
                  ),
                ),
            ],
            const SizedBox(width: 4),
            FilledButton.tonal(
              onPressed: onWatch,
              child: const Text('Xem'),
            ),
          ],
        ),
      ),
    );
  }
}

String? _resolveSingleMovieDurationFallback(TitleDetail detail) {
  final raw = detail.durationText?.trim();
  if (raw != null &&
      raw.isNotEmpty &&
      !RegExp(r'^(?:0{1,2}:0{2}(?::0{2})?|0+\s*(?:phút|m|min|s))$',
              caseSensitive: false)
          .hasMatch(raw)) {
    return raw;
  }
  final mins = detail.durationMinutes;
  if (mins != null && mins > 0) {
    return '$mins phút';
  }
  return null;
}

String? _formatEpisodeProgressLabel(TitleDetail detail) {
  final current = detail.episodeCurrent?.trim();
  final total = detail.episodeTotal?.trim();
  final isSingleMovie =
      detail.type == TitleType.movie && detail.allEpisodes.length <= 1;

  if (isSingleMovie) {
    if (current != null && current.isNotEmpty && current != '1') {
      return current;
    }
    return detail.allEpisodes.isNotEmpty ? 'Full' : null;
  }

  final hasCurrent = current != null && current.isNotEmpty;
  final hasTotal = total != null && total.isNotEmpty;
  if (hasCurrent && hasTotal) {
    if (current.contains('/')) {
      return current;
    }
    return '$current / $total';
  }
  if (hasCurrent) return current;
  if (hasTotal) return '$total tập';
  return null;
}

abstract final class _EpisodeTitlePatterns {
  static final RegExp numericOnly = RegExp(r'^0*(\d+)$');
  static final RegExp dupPrefix = RegExp(
    r'^Tập\s+0*(\d+)\s*[:|\-–—·/]+\s*Tập\s+0*\1(?:\s*[:|\-–—·/]+\s*(.*))?$',
    caseSensitive: false,
  );
  static final RegExp tapOnly = RegExp(
    r'^(?:Tập|EP\.?|Episode)\s*0*(\d+)$',
    caseSensitive: false,
  );
  static final RegExp tapWithRest = RegExp(
    r'^(?:Tập|EP\.?|Episode)\s*0*(\d+)\s*[:|\-–—·]?\s+(.+)$',
    caseSensitive: false,
  );
}

String _formatEpisodeTileTitle(
  EpisodeItem episode, {
  bool isSingleMovie = false,
}) {
  final raw = episode.title.trim();
  if (raw.isEmpty) {
    return isSingleMovie ? 'Full' : 'Tập ${episode.episodeNumber}';
  }
  if (raw.toLowerCase() == 'full') {
    return 'Full';
  }

  final numericOnly = _EpisodeTitlePatterns.numericOnly.firstMatch(raw);
  if (numericOnly != null) {
    final n = int.tryParse(numericOnly.group(1)!) ?? episode.episodeNumber;
    return 'Tập $n';
  }

  final dupPrefix = _EpisodeTitlePatterns.dupPrefix.firstMatch(raw);
  if (dupPrefix != null) {
    final n = int.tryParse(dupPrefix.group(1)!) ?? episode.episodeNumber;
    final rest = dupPrefix.group(2)?.trim();
    return (rest != null && rest.isNotEmpty) ? 'Tập $n: $rest' : 'Tập $n';
  }

  final tapOnly = _EpisodeTitlePatterns.tapOnly.firstMatch(raw);
  if (tapOnly != null) {
    final n = int.tryParse(tapOnly.group(1)!) ?? episode.episodeNumber;
    return 'Tập $n';
  }

  final tapWithRest = _EpisodeTitlePatterns.tapWithRest.firstMatch(raw);
  if (tapWithRest != null) {
    final n = int.tryParse(tapWithRest.group(1)!) ?? episode.episodeNumber;
    final rest = tapWithRest.group(2)!.trim();
    if (rest.toLowerCase() == 'full') {
      return 'Full';
    }
    return 'Tập $n: $rest';
  }

  if (isSingleMovie) {
    return raw;
  }
  return 'Tập ${episode.episodeNumber}: $raw';
}

String? _formatEpisodeSubtitle(
  EpisodeItem episode, {
  String? fallbackDurationText,
}) {
  final parts = <String>[];
  if (episode.durationSeconds > 0) {
    parts.add(formatDurationShort(episode.durationSeconds));
  } else if (fallbackDurationText != null &&
      fallbackDurationText.trim().isNotEmpty) {
    parts.add(fallbackDurationText.trim());
  }
  if (episode.isFreePreview) {
    parts.add('Miễn phí');
  }
  if (parts.isEmpty) return null;
  return parts.join(' · ');
}

String _sanitizeExternalRatingLabel(String raw) {
  final lower = raw.toLowerCase();
  if (lower.contains('movielens') || lower.contains('tsv')) {
    return 'Cộng đồng';
  }
  if (lower.contains('internet archive') || lower.contains('archive')) {
    return 'Kho kinh điển';
  }
  return raw;
}

String _formatVotesCompact(int votes) {
  if (votes >= 1000000) {
    return '${(votes / 1000000).toStringAsFixed(1)}M';
  }
  if (votes >= 1000) {
    return '${(votes / 1000).toStringAsFixed(1)}K';
  }
  return '$votes';
}

String _formatReviewDate(DateTime dt) {
  final local = dt.toLocal();
  final d = local.day.toString().padLeft(2, '0');
  final m = local.month.toString().padLeft(2, '0');
  return '$d/$m/${local.year}';
}

class _ReviewsSection extends StatefulWidget {
  const _ReviewsSection({
    required this.viewModel,
    required this.defaultAuthorName,
  });

  final TitleDetailViewModel viewModel;
  final String defaultAuthorName;

  @override
  State<_ReviewsSection> createState() => _ReviewsSectionState();
}

class _ReviewsSectionState extends State<_ReviewsSection> {
  final _authorController = TextEditingController();
  final _commentController = TextEditingController();
  int _selectedRating = 5;
  String? _syncedMyReviewKey;

  @override
  void initState() {
    super.initState();
    _authorController.text = widget.defaultAuthorName;
    _syncFromMyReview();
  }

  @override
  void didUpdateWidget(covariant _ReviewsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.viewModel != widget.viewModel) {
      _syncedMyReviewKey = null;
      _selectedRating = 5;
      _commentController.clear();
      _authorController.text = widget.defaultAuthorName;
    }
    _syncFromMyReview();
  }

  void _syncFromMyReview() {
    final myReview = widget.viewModel.reviewsResponse?.myReview;
    final nextKey = myReview == null
        ? 'none'
        : '${myReview.id}:${myReview.rating}:${myReview.authorName}:${myReview.comment}';
    if (_syncedMyReviewKey == nextKey) return;
    _syncedMyReviewKey = nextKey;

    if (myReview != null) {
      _selectedRating = myReview.rating.clamp(1, 5);
      _authorController.text = myReview.authorName;
      _commentController.text = myReview.comment;
    } else if (_authorController.text.trim().isEmpty) {
      _authorController.text = widget.defaultAuthorName;
    }
  }

  @override
  void dispose() {
    _authorController.dispose();
    _commentController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final comment = _commentController.text.trim();
    if (comment.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Vui lòng nhập nội dung nhận xét.')),
      );
      return;
    }

    final ok = await widget.viewModel.submitUserReview(
      rating: _selectedRating,
      comment: comment,
      authorName: _authorController.text,
    );
    if (!mounted) return;
    if (ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đã lưu đánh giá của bạn.')),
      );
    }
  }

  Future<void> _delete() async {
    final ok = await widget.viewModel.deleteUserReview();
    if (!mounted) return;
    if (ok) {
      _selectedRating = 5;
      _commentController.clear();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đã xóa đánh giá của bạn.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    _syncFromMyReview();
    final vm = widget.viewModel;
    final response = vm.reviewsResponse;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (vm.isLoadingReviews && response == null)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: CircularProgressIndicator()),
            ),
          )
        else if (vm.reviewsErrorMessage != null && response == null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  const Icon(
                    Icons.info_outline,
                    color: AppTheme.textSecondary,
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Không thể tải đánh giá lúc này.',
                      style: TextStyle(color: AppTheme.textSecondary),
                    ),
                  ),
                  TextButton(
                    onPressed: vm.loadReviews,
                    child: const Text('Thử lại'),
                  ),
                ],
              ),
            ),
          )
        else ...[
          if (response != null) ...[
            _RatingSummaryCard(summary: response.userSummary),
            if (response.externalRatings.isNotEmpty) ...[
              const SizedBox(height: 12),
              _ExternalRatingsCard(ratings: response.externalRatings),
            ],
            const SizedBox(height: 12),
          ],
          _ReviewComposerCard(
            selectedRating: _selectedRating,
            authorController: _authorController,
            commentController: _commentController,
            hasExistingReview: response?.myReview != null,
            isSubmitting: vm.isSubmittingReview,
            errorMessage: vm.reviewActionErrorMessage,
            onSelectRating: (star) => setState(() => _selectedRating = star),
            onSubmit: _submit,
            onDelete: response?.myReview != null ? _delete : null,
          ),
          const SizedBox(height: 14),
          if (response == null || response.reviews.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Chưa có bình luận nào. Hãy là người đầu tiên chia sẻ cảm nhận!',
                  style: TextStyle(color: AppTheme.textSecondary),
                ),
              ),
            )
          else ...[
            for (final review in response.reviews)
              _ReviewItemCard(review: review),
            if (response.hasMore) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: vm.isLoadingMoreReviews ? null : vm.loadMoreReviews,
                icon: vm.isLoadingMoreReviews
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.expand_more_rounded),
                label: Text(
                  vm.isLoadingMoreReviews
                      ? 'Đang tải thêm...'
                      : 'Xem thêm đánh giá (${response.reviews.length}/${response.total})',
                ),
              ),
            ],
          ],
        ],
      ],
    );
  }
}

class _RatingSummaryCard extends StatelessWidget {
  const _RatingSummaryCard({required this.summary});

  final UserRatingSummary summary;

  @override
  Widget build(BuildContext context) {
    final total = summary.totalReviews;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isCompact = constraints.maxWidth < 460;
            final scoreColumn = Column(
              crossAxisAlignment: isCompact
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.start,
              children: [
                Text(
                  summary.averageRating.toStringAsFixed(1),
                  style: Theme.of(context).textTheme.headlineLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: AppTheme.primary,
                      ),
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 1; i <= 5; i++)
                      Icon(
                        summary.averageRating >= i
                            ? Icons.star_rounded
                            : (summary.averageRating >= i - 0.5
                                ? Icons.star_half_rounded
                                : Icons.star_border_rounded),
                        size: 18,
                        color: AppTheme.primary,
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '$total đánh giá',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            );

            final barsColumn = Column(
              children: [
                for (var star = 5; star >= 1; star--) ...[
                  _DistributionBarRow(
                    star: star,
                    count: summary.distribution[star] ?? 0,
                    total: total,
                  ),
                  if (star > 1) const SizedBox(height: 6),
                ],
              ],
            );

            if (isCompact) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(child: scoreColumn),
                  const SizedBox(height: 14),
                  barsColumn,
                ],
              );
            }

            return Row(
              children: [
                SizedBox(width: 128, child: scoreColumn),
                const SizedBox(width: 16),
                Expanded(child: barsColumn),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _DistributionBarRow extends StatelessWidget {
  const _DistributionBarRow({
    required this.star,
    required this.count,
    required this.total,
  });

  final int star;
  final int count;
  final int total;

  @override
  Widget build(BuildContext context) {
    final ratio = total > 0 ? (count / total).clamp(0.0, 1.0) : 0.0;

    return Row(
      children: [
        SizedBox(
          width: 28,
          child: Text(
            '$star ★',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppTheme.textSecondary,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 7,
              backgroundColor: AppTheme.surfaceElevated,
              valueColor: const AlwaysStoppedAnimation<Color>(AppTheme.primary),
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 32,
          child: Text(
            '$count',
            textAlign: TextAlign.end,
            style: const TextStyle(
              fontSize: 12,
              color: AppTheme.textSecondary,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

class _ExternalRatingsCard extends StatelessWidget {
  const _ExternalRatingsCard({required this.ratings});

  final List<ExternalRatingScore> ratings;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Điểm từ cộng đồng quốc tế',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final ext in ratings)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.surfaceElevated,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppTheme.borderSubtle),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.star_rounded,
                              size: 16,
                              color: AppTheme.primary,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '${_sanitizeExternalRatingLabel(ext.label.isNotEmpty ? ext.label : ext.source)}: ${ext.rating.toStringAsFixed(1)}/${ext.scale}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                            if (ext.votes > 0) ...[
                              const SizedBox(width: 6),
                              Text(
                                '(${_formatVotesCompact(ext.votes)} lượt)',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppTheme.textSecondary,
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (ext.tags.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final tag in ext.tags.take(5))
                                DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: AppTheme.surface,
                                    borderRadius: BorderRadius.circular(999),
                                    border:
                                        Border.all(color: AppTheme.borderSubtle),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    child: Text(
                                      tag,
                                      style: const TextStyle(
                                        fontSize: 11,
                                        color: AppTheme.textSecondary,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ReviewComposerCard extends StatelessWidget {
  const _ReviewComposerCard({
    required this.selectedRating,
    required this.authorController,
    required this.commentController,
    required this.hasExistingReview,
    required this.isSubmitting,
    required this.errorMessage,
    required this.onSelectRating,
    required this.onSubmit,
    this.onDelete,
  });

  final int selectedRating;
  final TextEditingController authorController;
  final TextEditingController commentController;
  final bool hasExistingReview;
  final bool isSubmitting;
  final String? errorMessage;
  final ValueChanged<int> onSelectRating;
  final VoidCallback onSubmit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  hasExistingReview ? 'Đánh giá của bạn' : 'Viết đánh giá',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: AppTheme.textPrimary,
                  ),
                ),
                const Spacer(),
                for (var star = 1; star <= 5; star++)
                  IconButton(
                    tooltip: '$star sao',
                    visualDensity: VisualDensity.compact,
                    onPressed: isSubmitting ? null : () => onSelectRating(star),
                    icon: Icon(
                      star <= selectedRating
                          ? Icons.star_rounded
                          : Icons.star_border_rounded,
                      color: AppTheme.primary,
                      size: 24,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            TvTextFieldEscape(
              controller: authorController,
              builder: (context, focusNode) => TextField(
                focusNode: focusNode,
                controller: authorController,
                enabled: !isSubmitting,
                decoration: const InputDecoration(
                  labelText: 'Tên hiển thị',
                  hintText: 'Khán giả',
                ),
              ),
            ),
            const SizedBox(height: 10),
            TvTextFieldEscape(
              controller: commentController,
              multiline: true,
              builder: (context, focusNode) => TextField(
                focusNode: focusNode,
                controller: commentController,
                enabled: !isSubmitting,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Nhận xét',
                  hintText: 'Chia sẻ cảm nhận của bạn về bộ phim...',
                ),
              ),
            ),
            if (errorMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                errorMessage!,
                style: const TextStyle(
                  color: Colors.redAccent,
                  fontSize: 12,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              children: [
                if (onDelete != null)
                  OutlinedButton.icon(
                    onPressed: isSubmitting ? null : onDelete,
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('Xóa đánh giá'),
                  ),
                FilledButton(
                  onPressed: isSubmitting ? null : onSubmit,
                  child: isSubmitting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppTheme.onPrimary,
                          ),
                        )
                      : Text(
                          hasExistingReview
                              ? 'Cập nhật đánh giá'
                              : 'Gửi đánh giá',
                        ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ReviewItemCard extends StatelessWidget {
  const _ReviewItemCard({required this.review});

  final UserReviewItem review;

  @override
  Widget build(BuildContext context) {
    final originLabel = review.isMine
        ? 'Của bạn'
        : (review.origin == 'community' ? 'Cộng đồng' : 'Người dùng');

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: review.isMine
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: AppTheme.primary.withValues(alpha: 0.55)),
            )
          : null,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        review.authorName,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: review.isMine
                              ? AppTheme.navIndicator
                              : AppTheme.surfaceElevated,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: AppTheme.borderSubtle),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          child: Text(
                            originLabel,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: review.isMine
                                  ? AppTheme.primary
                                  : AppTheme.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Text(
                  _formatReviewDate(review.updatedAt),
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var star = 1; star <= 5; star++)
                  Icon(
                    star <= review.rating
                        ? Icons.star_rounded
                        : Icons.star_border_rounded,
                    size: 16,
                    color: AppTheme.primary,
                  ),
              ],
            ),
            if (review.comment.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                review.comment,
                style: TextStyle(
                  color: AppTheme.textPrimary.withValues(alpha: 0.92),
                  height: 1.45,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
