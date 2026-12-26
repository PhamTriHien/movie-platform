import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../data/repositories/commercial_repository.dart';
import '../../../domain/models/commercial_models.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/skeleton_box.dart';
import '../../core/tv_focus_utils.dart';
import '../../core/user_error_formatter.dart';

class SupportScreen extends StatefulWidget {
  const SupportScreen({
    super.key,
    required this.commercialRepository,
    required this.authSession,
  });

  final CommercialRepository commercialRepository;
  final AuthSessionPort authSession;

  @override
  State<SupportScreen> createState() => _SupportScreenState();
}

class _SupportScreenState extends State<SupportScreen> {
  final _emailController = TextEditingController();
  final _titleSlugController = TextEditingController();
  final _reasonController = TextEditingController();
  final _detailsController = TextEditingController();

  static final RegExp _emailPattern = RegExp(
    r'^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$',
  );

  String _reportType = 'support';
  bool _isSubmitting = false;
  bool _isLoadingReports = false;
  String? _reportsError;
  String? _emailError;
  int _reportsEpoch = 0;
  List<ContentReportItem> _myReports = const [];

  @override
  void initState() {
    super.initState();
    _emailController.text = widget.authSession.currentEmail ?? '';
    if (widget.authSession.isSignedIn) {
      _loadMyReports();
    }
  }

  @override
  void dispose() {
    _emailController.dispose();
    _titleSlugController.dispose();
    _reasonController.dispose();
    _detailsController.dispose();
    super.dispose();
  }

  Future<void> _loadMyReports() async {
    final epoch = ++_reportsEpoch;
    setState(() {
      _isLoadingReports = true;
      _reportsError = null;
    });
    try {
      final items = await widget.commercialRepository.fetchMyReports();
      if (!mounted || epoch != _reportsEpoch) return;
      setState(() {
        _myReports = items;
        _reportsError = null;
      });
    } catch (e) {
      if (!mounted || epoch != _reportsEpoch) return;
      setState(() => _reportsError = formatUserError(e));
    } finally {
      if (mounted && epoch == _reportsEpoch) {
        setState(() => _isLoadingReports = false);
      }
    }
  }

  Future<void> _submitTicket() async {
    final email = _emailController.text.trim();
    final reason = _reasonController.text.trim();
    final details = _detailsController.text.trim();
    if (email.isNotEmpty && !_emailPattern.hasMatch(email)) {
      setState(() => _emailError = 'Email liên hệ không đúng định dạng.');
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Vui lòng nhập địa chỉ email hợp lệ.')),
      );
      return;
    }
    if (_emailError != null) {
      setState(() => _emailError = null);
    }
    if (reason.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Vui lòng nhập tiêu đề hoặc lý do.')),
      );
      return;
    }
    if (_reportType == 'copyright_dmca' && details.length < 10) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Yêu cầu bản quyền cần mô tả chi tiết và thông tin xác minh.',
          ),
        ),
      );
      return;
    }

    setState(() => _isSubmitting = true);
    try {
      await widget.commercialRepository.createReport(
        reportType: _reportType,
        titleSlug: _titleSlugController.text.trim(),
        reporterEmail: email,
        reason: reason,
        details: details,
      );
      if (!mounted) return;
      _titleSlugController.clear();
      _reasonController.clear();
      _detailsController.clear();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Đã gửi yêu cầu thành công. Chúng tôi sẽ phản hồi sớm.'),
        ),
      );
      if (widget.authSession.isSignedIn) {
        await _loadMyReports();
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Gửi thất bại: ${formatUserError(e)}')),
      );
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  String _statusLabel(String status) {
    switch (status.toLowerCase()) {
      case 'resolved':
        return 'Đã giải quyết';
      case 'dismissed':
      case 'closed':
        return 'Đã đóng';
      case 'in_review':
      case 'in_progress':
        return 'Đang xử lý';
      default:
        return 'Đang chờ';
    }
  }

  Color _statusColor(String status, ColorScheme colorScheme) {
    switch (status.toLowerCase()) {
      case 'resolved':
        return AppTheme.success;
      case 'dismissed':
      case 'closed':
        return AppTheme.textSecondary;
      case 'in_review':
      case 'in_progress':
        return const Color(0xFF38BDF8);
      default:
        return colorScheme.primary;
    }
  }

  String _reportTypeLabel(String reportType) {
    switch (reportType.toLowerCase()) {
      case 'copyright_dmca':
        return 'Bản quyền & DMCA';
      case 'subtitle_issue':
        return 'Lỗi nội dung / Phụ đề';
      case 'broken_stream':
        return 'Lỗi phát phim';
      case 'review':
        return 'Báo cáo bình luận';
      default:
        return 'Hỗ trợ';
    }
  }

  String _formatViDateTime(DateTime dt) {
    final local = dt.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    final dd = local.day.toString().padLeft(2, '0');
    final mo = local.month.toString().padLeft(2, '0');
    return '$hh:$mm · $dd/$mo/${local.year}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: !Navigator.of(context).canPop()
            ? IconButton(
                tooltip: 'Trang chủ',
                onPressed: () => context.go('/'),
                icon: const Icon(Icons.arrow_back),
              )
            : null,
        title: const Text('Hỗ trợ & Pháp lý'),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Gửi yêu cầu hỗ trợ / Báo cáo bản quyền',
                        style:
                            Theme.of(context).textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          ChoiceChip(
                            label: const Text('Hỗ trợ kỹ thuật / Tài khoản'),
                            selected: _reportType == 'support',
                            onSelected: (_) =>
                                setState(() => _reportType = 'support'),
                          ),
                          ChoiceChip(
                            label: const Text('Bản quyền & DMCA'),
                            selected: _reportType == 'copyright_dmca',
                            onSelected: (_) =>
                                setState(() => _reportType = 'copyright_dmca'),
                          ),
                          ChoiceChip(
                            label: const Text('Lỗi nội dung / Phụ đề'),
                            selected: _reportType == 'subtitle_issue',
                            onSelected: (_) =>
                                setState(() => _reportType = 'subtitle_issue'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      TvTextFieldEscape(
                        controller: _emailController,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: _emailController,
                          keyboardType: TextInputType.emailAddress,
                          onChanged: (value) {
                            if (_emailError == null) return;
                            final trimmed = value.trim();
                            if (trimmed.isEmpty ||
                                _emailPattern.hasMatch(trimmed)) {
                              setState(() => _emailError = null);
                            }
                          },
                          decoration: InputDecoration(
                            labelText: 'Email liên hệ',
                            errorText: _emailError,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TvTextFieldEscape(
                        controller: _titleSlugController,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: _titleSlugController,
                          decoration: const InputDecoration(
                            labelText: 'Mã hoặc tên phim liên quan (nếu có)',
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TvTextFieldEscape(
                        controller: _reasonController,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: _reasonController,
                          decoration: const InputDecoration(
                            labelText: 'Tiêu đề yêu cầu',
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TvTextFieldEscape(
                        controller: _detailsController,
                        multiline: true,
                        builder: (context, focusNode) => TextField(
                          focusNode: focusNode,
                          controller: _detailsController,
                          minLines: 3,
                          maxLines: 5,
                          decoration: InputDecoration(
                            labelText: 'Mô tả chi tiết',
                            hintText: _reportType == 'copyright_dmca'
                                ? 'Nêu rõ tác phẩm sở hữu, liên kết vi phạm và thông tin xác minh...'
                                : 'Mô tả vấn đề bạn đang gặp phải...',
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.icon(
                          onPressed: _isSubmitting ? null : _submitTicket,
                          icon: _isSubmitting
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.send_rounded, size: 18),
                          label: const Text('Gửi yêu cầu'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (widget.authSession.isSignedIn) ...[
                const SizedBox(height: 16),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Yêu cầu đã gửi (${_myReports.length})',
                                style: Theme.of(context)
                                    .textTheme
                                    .titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Làm mới',
                              onPressed:
                                  _isLoadingReports ? null : _loadMyReports,
                              icon: const Icon(Icons.refresh),
                            ),
                          ],
                        ),
                        AppStateSwitcher(
                          child: _isLoadingReports && _myReports.isEmpty
                              ? const SkeletonPulseScope(
                                  key: ValueKey('support-loading'),
                                  child: Padding(
                                    padding: EdgeInsets.symmetric(vertical: 8),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        SkeletonBox(
                                          height: 56,
                                          borderRadius: 10,
                                        ),
                                        SizedBox(height: 10),
                                        SkeletonBox(
                                          height: 56,
                                          borderRadius: 10,
                                        ),
                                        SizedBox(height: 10),
                                        SkeletonBox(
                                          height: 56,
                                          borderRadius: 10,
                                        ),
                                      ],
                                    ),
                                  ),
                                )
                              : _reportsError != null && _myReports.isEmpty
                                  ? _buildReportsErrorCard(context)
                                  : _myReports.isEmpty
                                      ? const Text(
                                          'Bạn chưa gửi yêu cầu hỗ trợ nào.',
                                          key: ValueKey('support-empty'),
                                          style: TextStyle(
                                            color: AppTheme.textSecondary,
                                          ),
                                        )
                                      : Column(
                                          key: const ValueKey('support-list'),
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (_reportsError != null) ...[
                                              _buildReportsErrorCard(context),
                                              const SizedBox(height: 10),
                                            ],
                                            for (var i = 0;
                                                i < _myReports.length;
                                                i++) ...[
                                              if (i > 0)
                                                const SizedBox(height: 10),
                                              _buildReportTile(
                                                context,
                                                _myReports[i],
                                              ),
                                            ],
                                          ],
                                        ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              const Card(
                child: Column(
                  children: [
                    ExpansionTile(
                      title: Text(
                        'Câu hỏi thường gặp',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      childrenPadding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                      children: [
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text('Thanh toán VietQR mất bao lâu để kích hoạt?'),
                          subtitle: Text(
                            'Gói cước hoặc phim thuê được kích hoạt tự động trong vài giây sau khi chuyển khoản thành công.',
                            style: TextStyle(color: AppTheme.textSecondary),
                          ),
                        ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text('Xem chung hoạt động như thế nào?'),
                          subtitle: Text(
                            'Tạo phòng ngay trong trình phát và chia sẻ mã phòng để bạn bè đồng bộ phát/tạm dừng và trò chuyện trực tiếp.',
                            style: TextStyle(color: AppTheme.textSecondary),
                          ),
                        ),
                      ],
                    ),
                    Divider(height: 1),
                    ExpansionTile(
                      title: Text(
                        'Điều khoản sử dụng & Bảo mật',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      childrenPadding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                      children: [
                        Text(
                          'Tài khoản và thông tin thanh toán của bạn được mã hóa và bảo vệ theo chuẩn an toàn dữ liệu. Nội dung tải ngoại tuyến chỉ dùng để xem cá nhân trên thiết bị đã đăng ký trong thời hạn gói cước.',
                          style: TextStyle(
                            color: AppTheme.textSecondary,
                            height: 1.45,
                          ),
                        ),
                      ],
                    ),
                    Divider(height: 1),
                    ExpansionTile(
                      title: Text(
                        'Chính sách Bản quyền & DMCA',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      childrenPadding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                      children: [
                        Text(
                          'Chúng tôi tôn trọng quyền sở hữu trí tuệ. Nếu bạn là chủ sở hữu bản quyền và phát hiện nội dung vi phạm, vui lòng gửi thông báo qua biểu mẫu Bản quyền & DMCA ở trên để bộ phận kiểm duyệt xử lý trong vòng 24 giờ.',
                          style: TextStyle(
                            color: AppTheme.textSecondary,
                            height: 1.45,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildReportsErrorCard(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('support-error'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colorScheme.error.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, color: colorScheme.error, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              _reportsError ?? 'Không thể tải danh sách yêu cầu hỗ trợ.',
              style: TextStyle(color: colorScheme.onSurface, fontSize: 13),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.tonal(
            onPressed: _isLoadingReports ? null : _loadMyReports,
            child: const Text('Thử lại'),
          ),
        ],
      ),
    );
  }

  Widget _buildReportTile(BuildContext context, ContentReportItem item) {
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final statusColor = _statusColor(item.status, colorScheme);
    final note = item.resolutionNote?.trim();

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colorScheme.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  item.reason,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: statusColor.withValues(alpha: 0.45)),
                ),
                child: Text(
                  _statusLabel(item.status),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: statusColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: colorScheme.outline),
                ),
                child: Text(
                  _reportTypeLabel(item.reportType),
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ),
              Text(
                _formatViDateTime(item.createdAt),
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppTheme.textSecondary,
                ),
              ),
            ],
          ),
          if (note != null && note.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Phản hồi: $note',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.35,
                color: colorScheme.onSurface.withValues(alpha: 0.85),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
