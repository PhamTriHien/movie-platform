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

part 'admin_analytics_tab.dart';
part 'admin_diagnostics_tab.dart';
part 'admin_reports_tab.dart';
part 'admin_reviews_tab.dart';
part 'admin_sources_tab.dart';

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

class _AdminScreenState extends State<AdminScreen>
    with SingleTickerProviderStateMixin {
  late final AdminViewModel _viewModel;
  late final TabController _tabController;
  final TextEditingController _sourceSearchController = TextEditingController();
  Timer? _sourceSearchDebounce;
  String _sourceFilterQuery = '';
  int _activeTabIndex = AdminViewModel.tabReviews;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 5, vsync: this)
      ..addListener(_handleTabChanged);
    _viewModel = AdminViewModel(
      reviewRepository: widget.reviewRepository,
      catalogRepository: widget.catalogRepository,
      authSession: widget.authSession,
      commercialRepository: widget.commercialRepository,
      billingRepository: widget.billingRepository,
    )..load(activeTabIndex: AdminViewModel.tabReviews);
  }

  void _handleTabChanged() {
    final nextIndex = _tabController.index;
    if (nextIndex == _activeTabIndex) return;
    _activeTabIndex = nextIndex;
    _viewModel.ensureTabLoaded(nextIndex);
  }

  void _onSourceSearchChanged(String value) {
    _sourceSearchDebounce?.cancel();
    _sourceSearchDebounce = Timer(const Duration(milliseconds: 180), () {
      if (!mounted) return;
      setState(() => _sourceFilterQuery = value);
    });
  }

  void _updateState(VoidCallback fn) {
    if (!mounted) return;
    setState(fn);
  }

  @override
  void dispose() {
    _tabController.removeListener(_handleTabChanged);
    _tabController.dispose();
    _sourceSearchDebounce?.cancel();
    _sourceSearchController.dispose();
    _viewModel.dispose();
    super.dispose();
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
        title: const Text('Quản trị & Kiểm duyệt'),
        actions: [
          IconButton(
            tooltip: 'Làm mới',
            onPressed: () => _viewModel.refreshTab(_tabController.index),
            icon: const Icon(Icons.refresh),
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          isScrollable: true,
          tabs: const [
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
          if (_viewModel.isLoading &&
              _viewModel.reviews.isEmpty &&
              !_viewModel.isTabLoaded(AdminViewModel.tabReviews)) {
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
                      onPressed: () =>
                          _viewModel.refreshTab(_tabController.index),
                      child: const Text('Thử lại'),
                    ),
                  ],
                ),
              ),
            );
          } else {
            body = TabBarView(
              key: const ValueKey('admin-tabs'),
              controller: _tabController,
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
    final colors = AppThemeColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    return Container(
      width: 210,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surface,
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
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: primary,
            ),
          ),
        ],
      ),
    );
  }
}
