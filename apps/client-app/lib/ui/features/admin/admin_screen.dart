import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../data/repositories/billing_repository.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/commercial_repository.dart';
import '../../../data/repositories/review_repository.dart';
import '../../../domain/models/commercial_models.dart';
import '../../../domain/models/review_models.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../app_router.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/skeleton_box.dart';
import '../../core/tv_focus_utils.dart';
import '../../core/vi_text_matcher.dart';
import 'admin_view_model.dart';

class AdminScreen extends StatefulWidget {
  const AdminScreen({
    super.key,
    required this.reviewRepository,
    required this.catalogRepository,
    required this.authSession,
    this.commercialRepository,
    this.billingRepository,
  });

  final ReviewRepository reviewRepository;
  final CatalogRepository catalogRepository;
  final AuthSessionPort authSession;
  final CommercialRepository? commercialRepository;
  final BillingRepository? billingRepository;

  @override
  State<AdminScreen> createState() => _AdminScreenState();
}

class _AdminScreenState extends State<AdminScreen> {
  late final AdminViewModel _viewModel;
  final TextEditingController _sourceSearchController = TextEditingController();
  Timer? _sourceSearchDebounce;
  String _sourceFilterQuery = '';

  @override
  void initState() {
    super.initState();
    _viewModel = AdminViewModel(
      reviewRepository: widget.reviewRepository,
      catalogRepository: widget.catalogRepository,
      authSession: widget.authSession,
      commercialRepository: widget.commercialRepository,
      billingRepository: widget.billingRepository,
    )..load();
  }

  void _onSourceSearchChanged(String value) {
    _sourceSearchDebounce?.cancel();
    _sourceSearchDebounce = Timer(const Duration(milliseconds: 180), () {
      if (!mounted) return;
      setState(() => _sourceFilterQuery = value);
    });
  }

  @override
  void dispose() {
    _sourceSearchDebounce?.cancel();
    _sourceSearchController.dispose();
    _viewModel.dispose();
    super.dispose();
  }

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

  Future<void> _confirmDeleteReview(UserReviewItem review) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Xóa đánh giá'),
          content: Text(
            'Xóa bình luận của "${review.authorName}" trên phim "${review.titleSlug}"?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
              child: const Text('Xóa'),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !mounted) return;
    final error = await _viewModel.deleteReview(review);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          error ?? 'Đã xóa đánh giá thành công.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 5,
      child: Scaffold(
        appBar: AppBar(
          leading: !Navigator.of(context).canPop()
              ? IconButton(
                  tooltip: 'Trang chủ',
                  onPressed: () => context.go('/'),
                  icon: const Icon(Icons.arrow_back),
                )
              : null,
          title: const Text('Quản trị & Kiểm duyệt'),
          actions: [
            IconButton(
              tooltip: 'Làm mới',
              onPressed: _viewModel.load,
              icon: const Icon(Icons.refresh),
            ),
          ],
          bottom: const TabBar(
            isScrollable: true,
            tabs: [
              Tab(text: 'Kiểm duyệt đánh giá'),
              Tab(text: 'Báo cáo & DMCA'),
              Tab(text: 'Phân tích & QoE'),
              Tab(text: 'Nguồn phim & Ưu đãi'),
              Tab(text: 'Chẩn đoán hệ thống'),
            ],
          ),
        ),
        body: ListenableBuilder(
          listenable: _viewModel,
          builder: (context, _) {
            final Widget body;
            if (_viewModel.isLoading && _viewModel.reviews.isEmpty) {
              body = SkeletonPulseScope(
                key: const ValueKey('admin-loading'),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 960),
                    child: ListView.separated(
                      padding: const EdgeInsets.all(16),
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: 4,
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                      itemBuilder: (_, _) => const SkeletonBox(
                        height: 96,
                        borderRadius: 12,
                      ),
                    ),
                  ),
                ),
              );
            } else if (_viewModel.errorMessage != null &&
                _viewModel.reviews.isEmpty &&
                _viewModel.sources.isEmpty) {
              body = Center(
                key: const ValueKey('admin-error'),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.admin_panel_settings_outlined,
                        size: 48,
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
              );
            } else {
              body = TabBarView(
                key: const ValueKey('admin-tabs'),
                children: [
                  _buildReviewsTab(),
                  _buildReportsTab(),
                  _buildAnalyticsTab(),
                  _buildSourcesAndDataTab(),
                  _buildDiagnosticsTab(),
                ],
              );
            }

            return AppStateSwitcher(child: body);
          },
        ),
      ),
    );
  }

  Widget _buildReviewsTab() {
    if (_viewModel.reviews.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.rate_review_outlined,
                size: 46,
                color: AppTheme.textSecondary,
              ),
              const SizedBox(height: 12),
              Text(
                _viewModel.errorMessage ?? 'Chưa có đánh giá người dùng nào.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppTheme.textSecondary),
              ),
            ],
          ),
        ),
      );
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount:
              _viewModel.reviews.length + (_viewModel.hasMoreReviews ? 2 : 1),
          itemBuilder: (context, index) {
            if (index == 0) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  'Tổng cộng ${_viewModel.totalReviews} đánh giá từ người dùng',
                  style: const TextStyle(
                    color: AppTheme.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              );
            }

            final reviewIndex = index - 1;
            if (reviewIndex >= _viewModel.reviews.length) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Center(
                  child: _viewModel.isLoadingMoreReviews
                      ? const CircularProgressIndicator()
                      : OutlinedButton(
                          onPressed: _viewModel.loadMoreReviews,
                          child: const Text('Tải thêm đánh giá'),
                        ),
                ),
              );
            }

            final review = _viewModel.reviews[reviewIndex];
            final isDeleting = _viewModel.isDeletingReview(review.id);

            return Card(
              margin: const EdgeInsets.only(bottom: 10),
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
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: AppTheme.navIndicator,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  '★ ${review.rating}/5',
                                  style: const TextStyle(
                                    color: AppTheme.primary,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                              InkWell(
                                borderRadius: BorderRadius.circular(6),
                                onTap: () => context.push(
                                  buildTitleRoute(review.titleSlug),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 2,
                                  ),
                                  child: Text(
                                    review.titleSlug,
                                    style: const TextStyle(
                                      color: AppTheme.primary,
                                      decoration: TextDecoration.underline,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Xóa đánh giá',
                          onPressed: isDeleting
                              ? null
                              : () => _confirmDeleteReview(review),
                          icon: isDeleting
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(
                                  Icons.delete_outline,
                                  color: Colors.redAccent,
                                ),
                        ),
                      ],
                    ),
                    if (review.comment.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        review.comment,
                        style: const TextStyle(height: 1.4),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Text(
                      'Cập nhật: ${review.updatedAt.toLocal().toString().split('.').first}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildSourcesAndDataTab() {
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
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Nguồn danh mục phim (${_viewModel.sources.length})',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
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
                                prefixIcon: const Icon(Icons.search, size: 18),
                                hintText: 'Tìm nguồn phim...',
                                suffixIcon: value.text.isNotEmpty
                                    ? IconButton(
                                        icon: const Icon(Icons.close, size: 16),
                                        onPressed: () {
                                          _sourceSearchDebounce?.cancel();
                                          _sourceSearchController.clear();
                                          setState(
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
                              ? Colors.greenAccent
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
                          style: const TextStyle(color: AppTheme.textSecondary),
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
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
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
                                ? AppTheme.primary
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
                            style:
                                const TextStyle(color: AppTheme.textSecondary),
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
                                ? AppTheme.primary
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
                            style:
                                const TextStyle(color: AppTheme.textSecondary),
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
                              style:
                                  const TextStyle(fontWeight: FontWeight.w700),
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
                              style:
                                  const TextStyle(fontWeight: FontWeight.w700),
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
    );
  }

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
                      TextField(
                        controller: noteController,
                        minLines: 2,
                        maxLines: 3,
                        decoration: const InputDecoration(
                          labelText: 'Ghi chú xử lý gửi người báo cáo',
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
                        const SnackBar(content: Text('Đã cập nhật xử lý báo cáo.')),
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
              child: _viewModel.isLoadingReports
                  ? const Center(child: CircularProgressIndicator())
                  : _viewModel.reports.isEmpty
                      ? const Center(
                          child: Text(
                            'Không có báo cáo nào trong mục này.',
                            style: TextStyle(color: AppTheme.textSecondary),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.all(16),
                          itemCount: _viewModel.reports.length,
                          itemBuilder: (context, index) {
                            final r = _viewModel.reports[index];
                            return Card(
                              margin: const EdgeInsets.only(bottom: 10),
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Chip(
                                          visualDensity: VisualDensity.compact,
                                          label: Text(
                                            _reportTypeLabel(r.reportType),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Chip(
                                          visualDensity: VisualDensity.compact,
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
                                        style: const TextStyle(
                                          color: AppTheme.primary,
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
          ],
        ),
      ),
    );
  }

  Widget _buildAnalyticsTab() {
    final summary = _viewModel.telemetrySummary;
    final logs = _viewModel.auditLogs;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (summary != null) ...[
              Text(
                'Tổng quan chất lượng phát & vận hành (${summary.windowDays} ngày)',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  _AdminMetricTile(
                    label: 'Lượt bắt đầu xem',
                    value: '${summary.startupCount}',
                  ),
                  _AdminMetricTile(
                    label: 'Thời gian khởi phát TB',
                    value: summary.avgStartupMs != null
                        ? '${summary.avgStartupMs} ms'
                        : '-',
                  ),
                  _AdminMetricTile(
                    label: 'Tỷ lệ lỗi phát',
                    value: '${summary.errorRatePercent}%',
                  ),
                  _AdminMetricTile(
                    label: 'Lượt giật / đệm lại',
                    value: '${summary.rebufferCount}',
                  ),
                  _AdminMetricTile(
                    label: 'Hoàn tất xem',
                    value: '${summary.completeCount}',
                  ),
                  _AdminMetricTile(
                    label: 'Phòng xem chung',
                    value:
                        '${summary.activeWatchPartyRooms} (${summary.watchPartyParticipants} người)',
                  ),
                  _AdminMetricTile(
                    label: 'Báo cáo đang mở',
                    value: '${summary.openReportsCount}',
                  ),
                  _AdminMetricTile(
                    label: 'Mã ưu đãi / Phim thuê',
                    value:
                        '${summary.activeVouchersCount} / ${summary.activeRentalsCount}',
                  ),
                ],
              ),
              if (summary.bySource.isNotEmpty) ...[
                const SizedBox(height: 20),
                Text(
                  'Độ ổn định theo nguồn phát',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 8),
                for (final src in summary.bySource)
                  Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      dense: true,
                      title: Text(
                        src.source,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(
                        'Khởi phát: ${src.starts} · Giật/đệm: ${src.rebuffers} · Lỗi: ${src.errors}',
                        style: const TextStyle(color: AppTheme.textSecondary),
                      ),
                    ),
                  ),
              ],
            ] else
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'Chưa có dữ liệu phân tích chất lượng phát.',
                  style: TextStyle(color: AppTheme.textSecondary),
                ),
              ),
            const SizedBox(height: 20),
            Text(
              'Nhật ký thao tác quản trị (${logs.length})',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 8),
            if (logs.isEmpty)
              const Text(
                'Chưa có nhật ký quản trị.',
                style: TextStyle(color: AppTheme.textSecondary),
              )
            else
              for (final log in logs)
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    dense: true,
                    title: Text(
                      '${log.action} · ${log.entityType}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      '${log.createdAt.toLocal().toString().split('.').first}'
                      '${log.entityId != null ? ' · Mã ${log.entityId}' : ''}',
                      style: const TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
          ],
        ),
      ),
    );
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
                      TextField(
                        controller: codeCtrl,
                        textCapitalization: TextCapitalization.characters,
                        decoration: const InputDecoration(labelText: 'Mã ưu đãi'),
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
                      TextField(
                        controller: valueCtrl,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: discountType == 'percent'
                              ? 'Giá trị (%)'
                              : 'Số tiền giảm (VNĐ)',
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
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: 'Tên chiến dịch'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: mediaUrlCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Liên kết nội dung quảng cáo',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: clickUrlCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Liên kết đích khi nhấn (tùy chọn)',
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
                    const SnackBar(content: Text('Đã tạo chiến dịch quảng cáo.')),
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
                  TextField(
                    controller: titleCtrl,
                    decoration: const InputDecoration(labelText: 'Tiêu đề'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: bodyCtrl,
                    minLines: 2,
                    maxLines: 4,
                    decoration: const InputDecoration(labelText: 'Nội dung'),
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
                    const SnackBar(content: Text('Đã phát thông báo thành công.')),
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

  String _formatUptime(int totalSeconds) {
    if (totalSeconds <= 0) return '0s';
    final days = totalSeconds ~/ 86400;
    final hours = (totalSeconds % 86400) ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    if (days > 0) return '${days}d ${hours}h ${minutes}m';
    if (hours > 0) return '${hours}h ${minutes}m ${seconds}s';
    if (minutes > 0) return '${minutes}m ${seconds}s';
    return '${seconds}s';
  }

  String _formatBytesMb(int bytes) {
    final mb = bytes / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }

  Color _circuitStateColor(String state) {
    switch (state.toLowerCase()) {
      case 'open':
        return AppTheme.danger;
      case 'half-open':
        return AppTheme.accent;
      default:
        return AppTheme.success;
    }
  }

  Future<void> _handleResetCircuits({String? providerKey}) async {
    final err = await _viewModel.resetCircuits(providerKey: providerKey);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          err ??
              (providerKey == null
                  ? 'Đã đặt lại toàn bộ mạch nguồn.'
                  : 'Đã đặt lại mạch nguồn "$providerKey".'),
        ),
      ),
    );
  }

  Future<void> _handleResetCache() async {
    final err = await _viewModel.resetCache();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(err ?? 'Đã xóa cache tổng hợp và HLS prewarm.'),
      ),
    );
  }

  Widget _buildDiagnosticsTab() {
    final diag = _viewModel.diagnostics;
    final colors = AppThemeColors.of(context);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1040),
        child: RefreshIndicator(
          onRefresh: _viewModel.loadDiagnostics,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Trạng thái hệ thống',
                        style:
                            Theme.of(context).textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                      ),
                      if (diag != null) ...[
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: (diag.status == 'ok'
                                    ? AppTheme.success
                                    : AppTheme.danger)
                                .withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: diag.status == 'ok'
                                  ? AppTheme.success
                                  : AppTheme.danger,
                            ),
                          ),
                          child: Text(
                            diag.status.toUpperCase(),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: diag.status == 'ok'
                                  ? AppTheme.success
                                  : AppTheme.danger,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _viewModel.isLoadingDiagnostics
                            ? null
                            : _viewModel.loadDiagnostics,
                        icon: _viewModel.isLoadingDiagnostics
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.refresh, size: 18),
                        label: const Text('Tải lại'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _viewModel.isResettingAllCircuits
                            ? null
                            : () => _handleResetCircuits(),
                        icon: _viewModel.isResettingAllCircuits
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.restart_alt, size: 18),
                        label: const Text('Đặt lại mạch nguồn'),
                      ),
                      FilledButton.icon(
                        onPressed: _viewModel.isResettingCache
                            ? null
                            : _handleResetCache,
                        icon: _viewModel.isResettingCache
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.cleaning_services_outlined,
                                size: 18),
                        label: const Text('Xóa cache tổng hợp'),
                      ),
                    ],
                  ),
                ],
              ),
              if (_viewModel.diagnosticsError != null) ...[
                const SizedBox(height: 12),
                Text(
                  _viewModel.diagnosticsError!,
                  style: const TextStyle(color: AppTheme.danger),
                ),
              ],
              if (diag == null) ...[
                const SizedBox(height: 24),
                Center(
                  child: _viewModel.isLoadingDiagnostics
                      ? const CircularProgressIndicator()
                      : const Text(
                          'Chưa có dữ liệu chẩn đoán hệ thống.',
                          style: TextStyle(color: AppTheme.textSecondary),
                        ),
                ),
              ] else ...[
                const SizedBox(height: 14),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    _AdminMetricTile(
                      label: 'Trạng thái máy chủ',
                      value: diag.status.toUpperCase(),
                    ),
                    _AdminMetricTile(
                      label: 'Uptime',
                      value: _formatUptime(diag.uptimeSeconds),
                    ),
                    _AdminMetricTile(
                      label: 'Bộ nhớ (RSS / Heap)',
                      value:
                          '${diag.rssMb.toStringAsFixed(1)} / ${diag.heapUsedMb.toStringAsFixed(1)} MB',
                    ),
                    _AdminMetricTile(
                      label: 'HTTP p95 / Avg',
                      value:
                          '${diag.httpMetrics.p95Ms} ms / ${diag.httpMetrics.avgMs.toStringAsFixed(1)} ms',
                    ),
                    _AdminMetricTile(
                      label: 'HTTP Requests / Lỗi',
                      value:
                          '${diag.httpMetrics.requests} (${(diag.httpMetrics.errorRate * 100).toStringAsFixed(2)}%)',
                    ),
                    _AdminMetricTile(
                      label: 'SSE Active (Conn / Users)',
                      value:
                          '${diag.sse.activeConnections} / ${diag.sse.activeUsers}',
                    ),
                    _AdminMetricTile(
                      label: 'HLS Prewarm Cache',
                      value:
                          '${diag.hlsPrewarm.playlists} PL · ${diag.hlsPrewarm.segments} seg (${_formatBytesMb(diag.hlsPrewarm.segmentBytes)})',
                    ),
                    _AdminMetricTile(
                      label: 'Playback Leases',
                      value: '${diag.activePlaybackLeases}',
                    ),
                  ],
                ),
                if (diag.checks.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  Text(
                    'Kết nối dịch vụ hạ tầng',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final entry in diag.checks.entries)
                        Chip(
                          avatar: Icon(
                            entry.value.ok
                                ? Icons.check_circle_outline
                                : (entry.value.configured
                                    ? Icons.error_outline
                                    : Icons.remove_circle_outline),
                            size: 16,
                            color: entry.value.ok
                                ? AppTheme.success
                                : (entry.value.configured
                                    ? AppTheme.danger
                                    : AppTheme.textSecondary),
                          ),
                          label: Text(
                            entry.value.latencyMs != null
                                ? '${entry.key} (${entry.value.latencyMs}ms)'
                                : entry.key,
                          ),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 20),
                Text(
                  'Sức khỏe mạch nguồn phát (${diag.providers.length})',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 10),
                if (diag.providers.isEmpty)
                  Card(
                    color: colors.surface,
                    child: const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text(
                        'Chưa ghi nhận lưu lượng mạch nguồn phát.',
                        style: TextStyle(color: AppTheme.textSecondary),
                      ),
                    ),
                  )
                else
                  Card(
                    color: colors.surface,
                    clipBehavior: Clip.antiAlias,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        headingRowColor: WidgetStatePropertyAll(
                          colors.surfaceElevated,
                        ),
                        columns: const [
                          DataColumn(label: Text('Nguồn')),
                          DataColumn(label: Text('Trạng thái')),
                          DataColumn(label: Text('EMA Latency')),
                          DataColumn(label: Text('Thành công'), numeric: true),
                          DataColumn(label: Text('Lỗi'), numeric: true),
                          DataColumn(label: Text('Thao tác')),
                        ],
                        rows: [
                          for (final provider in diag.providers)
                            DataRow(
                              cells: [
                                DataCell(
                                  Text(
                                    provider.providerKey,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                DataCell(
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: _circuitStateColor(provider.state)
                                          .withValues(alpha: 0.16),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color:
                                            _circuitStateColor(provider.state),
                                      ),
                                    ),
                                    child: Text(
                                      provider.state,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color:
                                            _circuitStateColor(provider.state),
                                      ),
                                    ),
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    provider.emaLatencyMs != null
                                        ? '${provider.emaLatencyMs} ms'
                                        : '-',
                                    style: AppTheme.tabularFigures,
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    '${provider.successes}',
                                    style: AppTheme.tabularFigures,
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    '${provider.failures}',
                                    style: AppTheme.tabularFigures.copyWith(
                                      color: provider.failures > 0
                                          ? AppTheme.danger
                                          : AppTheme.textPrimary,
                                    ),
                                  ),
                                ),
                                DataCell(
                                  TextButton.icon(
                                    onPressed: _viewModel.isResettingCircuit(
                                            provider.providerKey)
                                        ? null
                                        : () => _handleResetCircuits(
                                              providerKey: provider.providerKey,
                                            ),
                                    icon: _viewModel.isResettingCircuit(
                                            provider.providerKey)
                                        ? const SizedBox(
                                            width: 14,
                                            height: 14,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Icon(
                                            Icons.restart_alt,
                                            size: 16,
                                          ),
                                    label: const Text('Đặt lại mạch nguồn'),
                                  ),
                                ),
                              ],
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
  }
}

class _AdminMetricTile extends StatelessWidget {
  const _AdminMetricTile({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 210,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              color: AppTheme.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            value,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: AppTheme.primary,
            ),
          ),
        ],
      ),
    );
  }
}
