part of 'admin_screen.dart';

extension _AdminSourcesTab on _AdminScreenState {
  String _safeSourceLabel(CatalogSourceOption source) {
    final lowerKey = source.key.toLowerCase();
    final lowerLabel = source.label.toLowerCase();
    if (lowerKey.contains('movielens') ||
        lowerKey == 'international' ||
        lowerLabel.contains('movielens')) {
      return 'Kinh điển quốc tế';
    }
    return source.label.isNotEmpty ? source.label : source.key;
  }

  Future<void> _openCreateVoucherDialog() async {
    final codeCtrl = TextEditingController();
    final valueCtrl = TextEditingController(text: '20');
    var discountType = 'percent';
    final messenger = ScaffoldMessenger.of(context);
    try {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              return AlertDialog(
                title: const Text('Tạo mã ưu đãi'),
                content: SizedBox(
                  width: 380,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TvTextFieldEscape(
                        controller: codeCtrl,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: codeCtrl,
                          textCapitalization: TextCapitalization.characters,
                          decoration:
                              const InputDecoration(labelText: 'Mã ưu đãi'),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        children: [
                          ChoiceChip(
                            label: const Text('Theo phần trăm (%)'),
                            selected: discountType == 'percent',
                            onSelected: (_) =>
                                setDialogState(() => discountType = 'percent'),
                          ),
                          ChoiceChip(
                            label: const Text('Số tiền cố định'),
                            selected: discountType == 'fixed',
                            onSelected: (_) =>
                                setDialogState(() => discountType = 'fixed'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      TvTextFieldEscape(
                        controller: valueCtrl,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: valueCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: discountType == 'percent'
                                ? 'Giá trị (%)'
                                : 'Số tiền giảm (VNĐ)',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: const Text('Hủy'),
                  ),
                  FilledButton(
                    onPressed: () async {
                      final val = int.tryParse(valueCtrl.text.trim()) ?? 0;
                      final err = await _viewModel.createVoucher(
                        code: codeCtrl.text,
                        discountType: discountType,
                        discountValue: val,
                      );
                      if (!dialogContext.mounted) return;
                      if (err != null) {
                        messenger.showSnackBar(SnackBar(content: Text(err)));
                        return;
                      }
                      Navigator.of(dialogContext).pop();
                      messenger.showSnackBar(
                        const SnackBar(content: Text('Đã tạo mã ưu đãi mới.')),
                      );
                    },
                    child: const Text('Tạo mã'),
                  ),
                ],
              );
            },
          );
        },
      );
    } finally {
      codeCtrl.dispose();
      valueCtrl.dispose();
    }
  }

  Future<void> _openCreateAdCampaignDialog() async {
    final nameCtrl = TextEditingController();
    final mediaUrlCtrl = TextEditingController();
    final clickUrlCtrl = TextEditingController();
    final messenger = ScaffoldMessenger.of(context);
    try {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) {
          return AlertDialog(
            title: const Text('Tạo chiến dịch quảng cáo'),
            content: SizedBox(
              width: 400,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TvTextFieldEscape(
                    controller: nameCtrl,
                    builder: (context, focusNode) => TextField(
                      focusNode: focusNode,
                      controller: nameCtrl,
                      decoration:
                          const InputDecoration(labelText: 'Tên chiến dịch'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TvTextFieldEscape(
                    controller: mediaUrlCtrl,
                    builder: (context, focusNode) => TextField(
                      focusNode: focusNode,
                      controller: mediaUrlCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Liên kết nội dung quảng cáo',
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TvTextFieldEscape(
                    controller: clickUrlCtrl,
                    builder: (context, focusNode) => TextField(
                      focusNode: focusNode,
                      controller: clickUrlCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Liên kết đích khi nhấn (tùy chọn)',
                      ),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Hủy'),
              ),
              FilledButton(
                onPressed: () async {
                  final err = await _viewModel.createAdCampaign(
                    name: nameCtrl.text,
                    mediaUrl: mediaUrlCtrl.text,
                    clickUrl: clickUrlCtrl.text,
                  );
                  if (!dialogContext.mounted) return;
                  if (err != null) {
                    messenger.showSnackBar(SnackBar(content: Text(err)));
                    return;
                  }
                  Navigator.of(dialogContext).pop();
                  messenger.showSnackBar(
                    const SnackBar(
                      content: Text('Đã tạo chiến dịch quảng cáo.'),
                    ),
                  );
                },
                child: const Text('Tạo'),
              ),
            ],
          );
        },
      );
    } finally {
      nameCtrl.dispose();
      mediaUrlCtrl.dispose();
      clickUrlCtrl.dispose();
    }
  }

  Future<void> _openBroadcastNotificationDialog() async {
    final titleCtrl = TextEditingController();
    final bodyCtrl = TextEditingController();
    final messenger = ScaffoldMessenger.of(context);
    try {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) {
          return AlertDialog(
            title: const Text('Gửi thông báo toàn hệ thống'),
            content: SizedBox(
              width: 400,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TvTextFieldEscape(
                    controller: titleCtrl,
                    builder: (context, focusNode) => TextField(
                      focusNode: focusNode,
                      controller: titleCtrl,
                      decoration: const InputDecoration(labelText: 'Tiêu đề'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TvTextFieldEscape(
                    controller: bodyCtrl,
                    multiline: true,
                    builder: (context, focusNode) => TextField(
                      focusNode: focusNode,
                      controller: bodyCtrl,
                      minLines: 2,
                      maxLines: 4,
                      decoration: const InputDecoration(labelText: 'Nội dung'),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Hủy'),
              ),
              FilledButton(
                onPressed: () async {
                  final err = await _viewModel.broadcastNotification(
                    title: titleCtrl.text,
                    body: bodyCtrl.text,
                  );
                  if (!dialogContext.mounted) return;
                  if (err != null) {
                    messenger.showSnackBar(SnackBar(content: Text(err)));
                    return;
                  }
                  Navigator.of(dialogContext).pop();
                  messenger.showSnackBar(
                    const SnackBar(
                      content: Text('Đã phát thông báo thành công.'),
                    ),
                  );
                },
                child: const Text('Gửi'),
              ),
            ],
          );
        },
      );
    } finally {
      titleCtrl.dispose();
      bodyCtrl.dispose();
    }
  }

  Widget _buildSourcesAndDataTab() {
    final isLoadingTab = _viewModel.isTabLoading(AdminViewModel.tabSources) &&
        _viewModel.sources.isEmpty &&
        _viewModel.vouchers.isEmpty &&
        _viewModel.adCampaigns.isEmpty;

    if (isLoadingTab) {
      return const Center(child: CircularProgressIndicator());
    }

    final colorScheme = Theme.of(context).colorScheme;
    final primary = colorScheme.primary;
    final datasets = _viewModel.datasetsStatus;
    final filteredSources = _viewModel.sources
        .where(
          (source) => matchesViQuery(
            _sourceFilterQuery,
            [_safeSourceLabel(source), source.key],
          ),
        )
        .toList(growable: false);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: RefreshIndicator(
          onRefresh: () => _viewModel.refreshTab(AdminViewModel.tabSources),
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_viewModel.sourcesError != null) ...[
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Text(
                            _viewModel.sourcesError!,
                            style: TextStyle(color: colorScheme.error),
                          ),
                        ),
                      ],
                      Text(
                        'Nguồn danh mục phim (${_viewModel.sources.length})',
                        style: Theme.of(context)
                            .textTheme
                            .titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 10),
                      if (_viewModel.sources.isNotEmpty) ...[
                        ValueListenableBuilder<TextEditingValue>(
                          valueListenable: _sourceSearchController,
                          builder: (context, value, _) {
                            return TvTextFieldEscape(
                              controller: _sourceSearchController,
                              builder: (context, focusNode) => TextField(
                                focusNode: focusNode,
                                controller: _sourceSearchController,
                                onChanged: _onSourceSearchChanged,
                                decoration: InputDecoration(
                                  isDense: true,
                                  prefixIcon:
                                      const Icon(Icons.search, size: 18),
                                  hintText: 'Tìm nguồn phim...',
                                  suffixIcon: value.text.isNotEmpty
                                      ? IconButton(
                                          icon:
                                              const Icon(Icons.close, size: 16),
                                          onPressed: () {
                                            _sourceSearchDebounce?.cancel();
                                            _sourceSearchController.clear();
                                            _updateState(
                                              () => _sourceFilterQuery = '',
                                            );
                                          },
                                        )
                                      : null,
                                ),
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 10),
                      ],
                      if (_viewModel.sources.isNotEmpty &&
                          filteredSources.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 12),
                          child: Text(
                            'Không tìm thấy nguồn phù hợp',
                            style: TextStyle(color: AppTheme.textSecondary),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (filteredSources.isNotEmpty)
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverList.builder(
                    itemCount: filteredSources.length,
                    itemBuilder: (context, index) {
                      final source = filteredSources[index];
                      return Card(
                        margin: const EdgeInsets.only(bottom: 10),
                        child: ListTile(
                          leading: Icon(
                            source.available
                                ? Icons.check_circle
                                : Icons.pause_circle,
                            color: source.available
                                ? AppTheme.success
                                : AppTheme.textSecondary,
                          ),
                          title: Text(
                            _safeSourceLabel(source),
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            source.titleCount != null
                                ? '${source.titleCount} đầu phim · ${source.available ? 'Đang hoạt động' : 'Tạm tắt'}'
                                : (source.available
                                    ? 'Đang hoạt động'
                                    : 'Tạm tắt'),
                            style:
                                const TextStyle(color: AppTheme.textSecondary),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (datasets != null) ...[
                        const SizedBox(height: 18),
                        Text(
                          'Dữ liệu điểm xếp hạng',
                          style: Theme.of(context)
                              .textTheme
                              .titleMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 10),
                        Card(
                          margin: const EdgeInsets.only(bottom: 10),
                          child: ListTile(
                            leading: Icon(
                              datasets.imdb.loaded
                                  ? Icons.star_rounded
                                  : Icons.hourglass_empty,
                              color: datasets.imdb.loaded
                                  ? primary
                                  : AppTheme.textSecondary,
                            ),
                            title: const Text(
                              'Kho điểm quốc tế',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                            subtitle: Text(
                              datasets.imdb.loaded
                                  ? 'Đã nạp ${datasets.imdb.count} đầu phim'
                                  : (datasets.imdb.fileExists
                                      ? 'Sẵn sàng nạp khi khởi động'
                                      : 'Chưa đồng bộ dữ liệu'),
                              style: const TextStyle(
                                color: AppTheme.textSecondary,
                              ),
                            ),
                          ),
                        ),
                        Card(
                          child: ListTile(
                            leading: Icon(
                              datasets.community.loaded
                                  ? Icons.people_alt_outlined
                                  : Icons.hourglass_empty,
                              color: datasets.community.loaded
                                  ? primary
                                  : AppTheme.textSecondary,
                            ),
                            title: const Text(
                              'Kho đánh giá cộng đồng',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                            subtitle: Text(
                              datasets.community.loaded
                                  ? '${datasets.community.moviesCount} phim · ${datasets.community.ratingsCount} lượt chấm điểm'
                                  : (datasets.community.fileExists
                                      ? 'Sẵn sàng nạp khi khởi động'
                                      : 'Chưa đồng bộ dữ liệu'),
                              style: const TextStyle(
                                color: AppTheme.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ],
                      if (widget.billingRepository != null) ...[
                        const SizedBox(height: 22),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Mã ưu đãi (${_viewModel.vouchers.length})',
                                style: Theme.of(context)
                                    .textTheme
                                    .titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                            ),
                            FilledButton.tonalIcon(
                              onPressed: _openCreateVoucherDialog,
                              icon: const Icon(Icons.add, size: 18),
                              label: const Text('Tạo mã mới'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        for (final v in _viewModel.vouchers)
                          Card(
                            margin: const EdgeInsets.only(bottom: 8),
                            child: SwitchListTile(
                              title: Text(
                                '${v.code} · ${v.discountType == 'percent' ? 'Giảm ${v.discountValue}%' : 'Giảm ${formatCurrencyVnd(v.discountValue)}'}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              subtitle: Text(
                                'Đã dùng ${v.usedCount}${v.maxUses != null ? '/${v.maxUses}' : ''} lượt',
                                style: const TextStyle(
                                  color: AppTheme.textSecondary,
                                ),
                              ),
                              value: v.isActive,
                              onChanged: (next) =>
                                  _viewModel.toggleVoucher(v, next),
                            ),
                          ),
                      ],
                      if (widget.commercialRepository != null) ...[
                        const SizedBox(height: 22),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Chiến dịch quảng cáo (${_viewModel.adCampaigns.length})',
                                style: Theme.of(context)
                                    .textTheme
                                    .titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                            ),
                            FilledButton.tonalIcon(
                              onPressed: _openCreateAdCampaignDialog,
                              icon: const Icon(Icons.add, size: 18),
                              label: const Text('Tạo chiến dịch'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        for (final c in _viewModel.adCampaigns)
                          Card(
                            margin: const EdgeInsets.only(bottom: 8),
                            child: SwitchListTile(
                              title: Text(
                                c.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              subtitle: Text(
                                '${c.durationSeconds}s (bỏ qua sau ${c.skipAfterSeconds}s) · ${c.impressionsCount} hiển thị',
                                style: const TextStyle(
                                  color: AppTheme.textSecondary,
                                ),
                              ),
                              value: c.isActive,
                              onChanged: (next) =>
                                  _viewModel.toggleAdCampaign(c, next),
                            ),
                          ),
                        const SizedBox(height: 18),
                        FilledButton.icon(
                          onPressed: _openBroadcastNotificationDialog,
                          icon: const Icon(Icons.campaign_outlined),
                          label: const Text('Gửi thông báo toàn hệ thống'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
