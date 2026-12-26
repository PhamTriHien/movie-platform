part of 'title_detail_screen.dart';

extension _TitleDetailDialogs on _TitleDetailScreenState {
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
            final themeColors = AppThemeColors.of(context);
            final colorScheme = Theme.of(context).colorScheme;
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.download_rounded,
                        color: colorScheme.primary,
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
                      child: TvFocusable(
                        borderRadius: BorderRadius.circular(12),
                        focusBorderColor: colorScheme.primary,
                        semanticLabel: opt.label,
                        onTap: () => setSheetState(
                          () => selectedQuality = opt.key,
                        ),
                        builder: (_, _, isHovered) => DecoratedBox(
                          decoration: BoxDecoration(
                            color: selectedQuality == opt.key
                                ? colorScheme.primary.withValues(alpha: 0.16)
                                : (isHovered
                                    ? themeColors.surfaceElevated
                                        .withValues(alpha: 0.9)
                                    : themeColors.surfaceElevated),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: selectedQuality == opt.key
                                  ? colorScheme.primary
                                  : AppTheme.borderSubtle,
                            ),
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
                                      ? colorScheme.primary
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
    final shareUrl = kIsWeb
        ? '${Uri.base.origin}${buildTitleRoute(detail.slug)}'
        : 'movieplatform://title/${Uri.encodeComponent(detail.slug)}';
    final shareBody = '${detail.title}\n$shareUrl';

    final host = context.findAncestorWidgetOfExactType<GlobalOverlayHost>();
    final injectedWindowControl =
        widget.windowControl ?? host?.dependencies?.windowControl;
    if (widget.windowControl != null || (!kIsWeb && PlatformInfo.isAndroid)) {
      var sharedNatively = false;
      try {
        if (injectedWindowControl != null) {
          sharedNatively = await injectedWindowControl.shareText(
            text: shareBody,
            subject: detail.title,
          );
        } else {
          final fallbackService = PlatformWindowService(
            registerCallbackHandler: false,
          );
          try {
            sharedNatively = await fallbackService.shareText(
              text: shareBody,
              subject: detail.title,
            );
          } finally {
            fallbackService.dispose();
          }
        }
      } catch (_) {
        sharedNatively = false;
      }
      if (sharedNatively) return;
    }

    await Clipboard.setData(ClipboardData(text: shareUrl));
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
                  TvTextFieldEscape(
                    controller: voucherController,
                    builder: (context, focusNode) => TextField(
                      focusNode: focusNode,
                      controller: voucherController,
                      textCapitalization: TextCapitalization.characters,
                      decoration: const InputDecoration(
                        labelText: 'Mã giảm giá (không bắt buộc)',
                        isDense: true,
                      ),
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
                      TvTextFieldEscape(
                        controller: reasonController,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: reasonController,
                          decoration: const InputDecoration(
                            labelText: 'Lý do',
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TvTextFieldEscape(
                        controller: detailsController,
                        multiline: true,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: detailsController,
                          minLines: 2,
                          maxLines: 4,
                          decoration: const InputDecoration(
                            labelText: 'Chi tiết thêm',
                          ),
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
                              messenger
                                  .showSnackBar(SnackBar(content: Text(err)));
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
}
