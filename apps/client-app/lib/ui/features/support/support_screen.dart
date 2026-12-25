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

  String _reportType = 'support';
  bool _isSubmitting = false;
  bool _isLoadingReports = false;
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
    setState(() => _isLoadingReports = true);
    try {
      final items = await widget.commercialRepository.fetchMyReports();
      if (!mounted) return;
      setState(() => _myReports = items);
    } catch (_) {
    } finally {
      if (mounted) {
        setState(() => _isLoadingReports = false);
      }
    }
  }

  Future<void> _submitTicket() async {
    final reason = _reasonController.text.trim();
    final details = _detailsController.text.trim();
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
        reporterEmail: _emailController.text.trim(),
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
    switch (status) {
      case 'resolved':
        return 'Đã xử lý';
      case 'dismissed':
        return 'Đã đóng';
      case 'in_review':
        return 'Đang xem xét';
      default:
        return 'Đang chờ';
    }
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
                          decoration: const InputDecoration(
                            labelText: 'Email liên hệ',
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
                                        for (final item in _myReports)
                                          ListTile(
                                            contentPadding: EdgeInsets.zero,
                                            title: Text(
                                              item.reason,
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            subtitle: Text(
                                              item.resolutionNote != null &&
                                                      item.resolutionNote!
                                                          .isNotEmpty
                                                  ? '${_statusLabel(item.status)} · ${item.resolutionNote}'
                                                  : _statusLabel(item.status),
                                              style: const TextStyle(
                                                color: AppTheme.textSecondary,
                                                fontSize: 13,
                                              ),
                                            ),
                                          ),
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
}
