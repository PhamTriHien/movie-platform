part of 'admin_screen.dart';

extension _AdminReportsTab on _AdminScreenState {
  String _reportTypeLabel(String type) {
    switch (type) {
      case 'broken_stream':
        return 'Lỗi nguồn phát';
      case 'subtitle_issue':
        return 'Lỗi phụ đề';
      case 'comment_abuse':
        return 'Vi phạm bình luận';
      case 'review_abuse':
        return 'Vi phạm đánh giá';
      case 'copyright_dmca':
        return 'Bản quyền / DMCA';
      default:
        return 'Hỗ trợ';
    }
  }

  String _reportStatusLabel(String status) {
    switch (status) {
      case 'in_review':
        return 'Đang xem xét';
      case 'resolved':
        return 'Đã xử lý';
      case 'dismissed':
        return 'Đã đóng';
      default:
        return 'Đang chờ';
    }
  }

  Future<void> _openResolveReportDialog(ContentReportItem report) async {
    final noteController = TextEditingController(
      text: report.resolutionNote ?? '',
    );
    var nextStatus = report.status == 'open' ? 'resolved' : report.status;
    var deleteTarget = false;
    final canDeleteTarget = (report.reportType == 'comment_abuse' ||
            report.reportType == 'review_abuse') &&
        report.targetId != null;
    final messenger = ScaffoldMessenger.of(context);

    try {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              return AlertDialog(
                title: Text('Xử lý: ${_reportTypeLabel(report.reportType)}'),
                content: SizedBox(
                  width: 420,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        report.reason,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      if (report.details.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          report.details,
                          style: const TextStyle(
                            color: AppTheme.textSecondary,
                            fontSize: 13,
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final st in const [
                            ('in_review', 'Đang xem xét'),
                            ('resolved', 'Đã xử lý'),
                            ('dismissed', 'Từ chối / Đóng'),
                          ])
                            ChoiceChip(
                              label: Text(st.$2),
                              selected: nextStatus == st.$1,
                              onSelected: (_) =>
                                  setDialogState(() => nextStatus = st.$1),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      TvTextFieldEscape(
                        controller: noteController,
                        multiline: true,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: noteController,
                          minLines: 2,
                          maxLines: 3,
                          decoration: const InputDecoration(
                            labelText: 'Ghi chú xử lý gửi người báo cáo',
                          ),
                        ),
                      ),
                      if (canDeleteTarget) ...[
                        const SizedBox(height: 8),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          value: deleteTarget,
                          title: const Text('Gỡ bỏ nội dung vi phạm liên quan'),
                          onChanged: (v) => setDialogState(
                            () => deleteTarget = v ?? false,
                          ),
                        ),
                      ],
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
                      final err = await _viewModel.resolveReport(
                        reportId: report.id,
                        status: nextStatus,
                        resolutionNote: noteController.text,
                        deleteTarget: deleteTarget,
                      );
                      if (!dialogContext.mounted) return;
                      if (err != null) {
                        messenger.showSnackBar(SnackBar(content: Text(err)));
                        return;
                      }
                      Navigator.of(dialogContext).pop();
                      messenger.showSnackBar(
                        const SnackBar(
                          content: Text('Đã cập nhật xử lý báo cáo.'),
                        ),
                      );
                    },
                    child: const Text('Lưu kết quả'),
                  ),
                ],
              );
            },
          );
        },
      );
    } finally {
      noteController.dispose();
    }
  }

  Widget _buildReportsTab() {
    final primary = Theme.of(context).colorScheme.primary;
    final loadingReports = _viewModel.isLoadingReports ||
        _viewModel.isTabLoading(AdminViewModel.tabReports);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final opt in const [
                    (key: null, label: 'Tất cả'),
                    (key: 'open', label: 'Đang chờ'),
                    (key: 'in_review', label: 'Đang xem xét'),
                    (key: 'resolved', label: 'Đã xử lý'),
                    (key: 'dismissed', label: 'Đã đóng'),
                  ]) ...[
                    ChoiceChip(
                      label: Text(opt.label),
                      selected: _viewModel.reportFilterStatus == opt.key,
                      onSelected: (_) =>
                          _viewModel.setReportFilterStatus(opt.key),
                    ),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
            Expanded(
              child: loadingReports
                  ? const Center(child: CircularProgressIndicator())
                  : _viewModel.reports.isEmpty
                      ? const Center(
                          child: Text(
                            'Không có báo cáo nào trong mục này.',
                            style: TextStyle(color: AppTheme.textSecondary),
                          ),
                        )
                      : RefreshIndicator(
                          onRefresh: () =>
                              _viewModel.refreshTab(AdminViewModel.tabReports),
                          child: ListView.builder(
                            padding: const EdgeInsets.all(16),
                            itemCount: _viewModel.reports.length,
                            itemBuilder: (context, index) {
                              final r = _viewModel.reports[index];
                              return Card(
                                margin: const EdgeInsets.only(bottom: 10),
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Chip(
                                            visualDensity:
                                                VisualDensity.compact,
                                            label: Text(
                                              _reportTypeLabel(r.reportType),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Chip(
                                            visualDensity:
                                                VisualDensity.compact,
                                            label: Text(
                                              _reportStatusLabel(r.status),
                                            ),
                                          ),
                                          const Spacer(),
                                          FilledButton.tonal(
                                            onPressed: () =>
                                                _openResolveReportDialog(r),
                                            child: const Text('Xử lý'),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        r.reason,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      if (r.details.isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Text(
                                          r.details,
                                          style: const TextStyle(
                                            color: AppTheme.textSecondary,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ],
                                      if (r.titleSlug != null &&
                                          r.titleSlug!.isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Text(
                                          'Phim: ${r.titleSlug}',
                                          style: TextStyle(
                                            color: primary,
                                            fontSize: 12,
                                          ),
                                        ),
                                      ],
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
