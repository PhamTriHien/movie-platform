import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../../core/platform/platform_info.dart';

import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/billing_repository.dart';
import '../../../data/repositories/commercial_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../domain/models/billing_models.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../app_router.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/payos_checkout_dialog.dart';
import '../../core/skeleton_box.dart';
import '../../core/tv_focus_utils.dart';
import 'plans_view_model.dart';

class PlansScreen extends StatefulWidget {
  const PlansScreen({
    super.key,
    required this.billingRepository,
    required this.authSession,
    this.commercialRepository,
    this.userSyncRepository,
    this.activityBus,
    this.initialPaymentStatus,
  });

  final BillingRepository billingRepository;
  final AuthSessionPort authSession;
  final CommercialRepository? commercialRepository;
  final UserSyncRepository? userSyncRepository;
  final UserActivityBus? activityBus;
  final String? initialPaymentStatus;

  @override
  State<PlansScreen> createState() => _PlansScreenState();
}

class _PlansScreenState extends State<PlansScreen> {
  late final PlansViewModel _viewModel;
  final _voucherController = TextEditingController();
  final _referralCodeController = TextEditingController();
  String? _selectedVoucherPlanCode;
  String? _paymentReturnBanner;
  bool _paymentReturnSuccess = true;

  @override
  void initState() {
    super.initState();
    _viewModel = PlansViewModel(
      billingRepository: widget.billingRepository,
      authSession: widget.authSession,
      commercialRepository: widget.commercialRepository,
      userSyncRepository: widget.userSyncRepository,
      activityBus: widget.activityBus,
    )..load();
    _applyPaymentReturnStatus(widget.initialPaymentStatus, triggerReload: false);
  }

  @override
  void didUpdateWidget(covariant PlansScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialPaymentStatus != oldWidget.initialPaymentStatus) {
      _applyPaymentReturnStatus(
        widget.initialPaymentStatus,
        triggerReload: true,
      );
    }
  }

  void _applyPaymentReturnStatus(
    String? rawStatus, {
    required bool triggerReload,
  }) {
    final normalized = rawStatus?.trim().toLowerCase();
    if (normalized == null || normalized.isEmpty) return;

    if (normalized == 'success' || normalized == 'paid') {
      _paymentReturnSuccess = true;
      _paymentReturnBanner =
          'Thanh toán đã được ghi nhận! Trạng thái gói của bạn đang được cập nhật.';
      if (triggerReload) {
        _viewModel.load();
      }
      widget.userSyncRepository?.syncNow();
    } else if (normalized == 'cancel' || normalized == 'cancelled') {
      _paymentReturnSuccess = false;
      _paymentReturnBanner = 'Giao dịch thanh toán đã bị hủy.';
    }
  }

  @override
  void dispose() {
    _voucherController.dispose();
    _referralCodeController.dispose();
    _viewModel.dispose();
    super.dispose();
  }

  PlanItem? _resolveVoucherTargetPlan() {
    final paidPlans =
        _viewModel.plans.where((p) => p.priceVnd > 0).toList(growable: false);
    if (paidPlans.isEmpty) return null;
    if (_selectedVoucherPlanCode != null) {
      for (final p in paidPlans) {
        if (p.code == _selectedVoucherPlanCode) return p;
      }
    }
    return paidPlans.first;
  }

  Future<void> _applyVoucher() async {
    final targetPlan = _resolveVoucherTargetPlan();
    if (targetPlan == null) return;
    await _viewModel.validateVoucherForPlan(
      plan: targetPlan,
      voucherCode: _voucherController.text,
    );
  }

  Future<void> _cancelSubscription() async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Hủy gia hạn gói'),
        content: const Text(
          'Quyền lợi gói hiện tại vẫn được giữ đến hết chu kỳ thanh toán. Bạn chắc chắn muốn tắt tự động gia hạn?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Giữ gói'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            child: const Text('Xác nhận hủy'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final err = await _viewModel.cancelSubscription();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(err ?? 'Đã tắt tự động gia hạn gói thành công.'),
      ),
    );
  }

  Future<void> _checkout(PlanItem plan) async {
    if (!widget.authSession.isSignedIn) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Vui lòng đăng nhập trước khi đăng ký gói.'),
        ),
      );
      return;
    }

    final voucherCode = _viewModel.voucherPreviewPlanCode == plan.code
        ? _viewModel.voucherPreview?.code
        : (_voucherController.text.trim().isNotEmpty
            ? _voucherController.text.trim()
            : null);

    final error = await _viewModel.startPayOsCheckout(
      plan.code,
      voucherCode: voucherCode,
    );
    if (!mounted) return;
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Tạo giao dịch thất bại: $error')),
      );
      return;
    }

    final checkout = _viewModel.latestCheckout;
    if (checkout == null) return;

    final paid = await showAppDialog<bool>(
      context: context,
      builder: (context) {
        return PayOsCheckoutDialog(
          title: 'Thanh toán gói ${plan.name}',
          checkout: checkout,
          onPollOrderStatus: _viewModel.fetchPayOsOrderStatus,
        );
      },
    );

    if (paid == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Thanh toán thành công! Đã kích hoạt gói ${plan.name}.'),
        ),
      );
      await _viewModel.load();
    }
  }

  Future<void> _checkoutGooglePlay(PlanItem plan) async {
    if (!widget.authSession.isSignedIn) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Vui lòng đăng nhập trước khi đăng ký gói.'),
        ),
      );
      return;
    }

    final error = await _viewModel.startGooglePlayPurchase(plan);
    if (!mounted) return;
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Thanh toán Google Play thất bại: $error')),
      );
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Thanh toán thành công! Đã kích hoạt gói ${plan.name}.'),
      ),
    );
    await _viewModel.load();
  }

  Future<void> _restoreGooglePlayPurchases() async {
    if (!widget.authSession.isSignedIn) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Vui lòng đăng nhập trước khi khôi phục gói đã mua.'),
        ),
      );
      return;
    }

    final error = await _viewModel.restoreGooglePlayPurchases();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          error ??
              _viewModel.restoreMessage ??
              'Đã đồng bộ gói đăng ký Google Play.',
        ),
      ),
    );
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
        title: const Text('Gói cước'),
        actions: [
          IconButton(
            tooltip: 'Làm mới',
            onPressed: _viewModel.load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: _viewModel,
        builder: (context, _) {
          final Widget body;
          if (_viewModel.isLoading && _viewModel.plans.isEmpty) {
            body = SkeletonPulseScope(
              key: const ValueKey('plans-loading'),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 960),
                  child: ListView.separated(
                    padding: const EdgeInsets.all(16),
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: 3,
                    separatorBuilder: (_, _) => const SizedBox(height: 14),
                    itemBuilder: (_, _) => const SkeletonBox(
                      height: 170,
                      borderRadius: 12,
                    ),
                  ),
                ),
              ),
            );
          } else if (_viewModel.errorMessage != null &&
              _viewModel.plans.isEmpty) {
            body = Center(
              key: const ValueKey('plans-error'),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.cloud_off,
                      size: 44,
                      color: AppTheme.textSecondary,
                    ),
                    const SizedBox(height: 12),
                    Text(_viewModel.errorMessage!, textAlign: TextAlign.center),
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
            final isWideDesktop = MediaQuery.sizeOf(context).width >= 900;
            final colorScheme = Theme.of(context).colorScheme;

            body = Center(
              key: const ValueKey('plans-content'),
              child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: isWideDesktop ? 1140 : 960),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (_paymentReturnBanner != null) ...[
                    Card(
                      color: (_paymentReturnSuccess
                              ? AppTheme.success
                              : colorScheme.primary)
                          .withValues(alpha: 0.14),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          children: [
                            Icon(
                              _paymentReturnSuccess
                                  ? Icons.check_circle_outline
                                  : Icons.info_outline,
                              color: _paymentReturnSuccess
                                  ? AppTheme.success
                                  : colorScheme.primary,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                _paymentReturnBanner!,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Đóng thông báo',
                              onPressed: () => setState(
                                () => _paymentReturnBanner = null,
                              ),
                              icon: const Icon(Icons.close, size: 18),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (_viewModel.subscription != null) ...[
                    _CurrentSubscriptionCard(
                      status: _viewModel.subscription!,
                      isCanceling: _viewModel.isCancelingSubscription,
                      onCancelSubscription: _cancelSubscription,
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (PlatformInfo.isAndroid &&
                      _viewModel.isGooglePlayAvailable) ...[
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        onPressed: _viewModel.isRestoringPurchases
                            ? null
                            : _restoreGooglePlayPurchases,
                        icon: const Icon(Icons.restore, size: 18),
                        label: Text(
                          _viewModel.isRestoringPurchases
                              ? 'Đang khôi phục...'
                              : 'Khôi phục gói đã mua',
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (_viewModel.plans.any((p) => p.priceVnd > 0)) ...[
                    _VoucherBoxCard(
                      paidPlans: _viewModel.plans
                          .where((p) => p.priceVnd > 0)
                          .toList(growable: false),
                      selectedPlanCode: _resolveVoucherTargetPlan()?.code,
                      controller: _voucherController,
                      isValidating: _viewModel.isValidatingVoucher,
                      preview: _viewModel.voucherPreview,
                      errorMessage: _viewModel.voucherErrorMessage,
                      onPlanChanged: (code) {
                        setState(() => _selectedVoucherPlanCode = code);
                        if (_voucherController.text.trim().isNotEmpty) {
                          _applyVoucher();
                        }
                      },
                      onApply: _applyVoucher,
                      onClear: () {
                        _voucherController.clear();
                        _viewModel.clearVoucher();
                      },
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (isWideDesktop && _viewModel.plans.length >= 2)
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < _viewModel.plans.length; i++) ...[
                            if (i > 0) const SizedBox(width: 14),
                            Expanded(
                              child: _PlanCard(
                                plan: _viewModel.plans[i],
                                isActivePlan:
                                    _viewModel.subscription?.active == true &&
                                        _viewModel.subscription?.plan.code ==
                                            _viewModel.plans[i].code,
                                isBusy: _viewModel.isCheckingOut,
                                showGooglePlay: PlatformInfo.isAndroid &&
                                    _viewModel.isGooglePlayAvailable &&
                                    (_viewModel.plans[i].googlePlayProductId
                                            ?.isNotEmpty ??
                                        false),
                                onSubscribe: () =>
                                    _checkout(_viewModel.plans[i]),
                                onGooglePlaySubscribe: () =>
                                    _checkoutGooglePlay(_viewModel.plans[i]),
                                fillHeight: true,
                              ),
                            ),
                          ],
                        ],
                      ),
                    )
                  else
                    for (final plan in _viewModel.plans)
                      _PlanCard(
                        plan: plan,
                        isActivePlan: _viewModel.subscription?.active == true &&
                            _viewModel.subscription?.plan.code == plan.code,
                        isBusy: _viewModel.isCheckingOut,
                        showGooglePlay: PlatformInfo.isAndroid &&
                            _viewModel.isGooglePlayAvailable &&
                            (plan.googlePlayProductId?.isNotEmpty ?? false),
                        onSubscribe: () => _checkout(plan),
                        onGooglePlaySubscribe: () => _checkoutGooglePlay(plan),
                      ),
                  if (widget.authSession.isSignedIn) ...[
                    const SizedBox(height: 20),
                    _ReferralCard(
                      summary: _viewModel.referralSummary,
                      codeController: _referralCodeController,
                      isRedeeming: _viewModel.isRedeemingReferral,
                      errorMessage: _viewModel.referralErrorMessage,
                      successMessage: _viewModel.referralSuccessMessage,
                      onRedeem: () async {
                        final ok = await _viewModel.redeemReferralCode(
                          _referralCodeController.text,
                        );
                        if (ok && mounted) {
                          _referralCodeController.clear();
                        }
                      },
                    ),
                  ],
                  const SizedBox(height: 16),
                  _CoinRewardsShortcutBanner(
                    onOpenRewards: () => context.push('/rewards'),
                  ),
                  const SizedBox(height: 18),
                  const _PlanComparisonTable(),
                  if (widget.authSession.isSignedIn &&
                      _viewModel.myRentals.isNotEmpty) ...[
                    const SizedBox(height: 22),
                    _MyRentalsSection(
                      rentals: _viewModel.myRentals,
                      onOpenTitle: (slug) => context.push(buildTitleRoute(slug)),
                    ),
                  ],
                  if (widget.authSession.isSignedIn &&
                      _viewModel.transactions.isNotEmpty) ...[
                    const SizedBox(height: 24),
                    _TransactionHistorySection(
                      transactions: _viewModel.transactions,
                    ),
                  ],
                ],
              ),
            ),
            );
          }

          return AppStateSwitcher(child: body);
        },
      ),
    );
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

class _CurrentSubscriptionCard extends StatelessWidget {
  const _CurrentSubscriptionCard({
    required this.status,
    this.isCanceling = false,
    this.onCancelSubscription,
  });

  final SubscriptionStatus status;
  final bool isCanceling;
  final VoidCallback? onCancelSubscription;

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final canCancel = status.active &&
        status.plan.priceVnd > 0 &&
        status.status != 'canceled' &&
        onCancelSubscription != null;

    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: status.active
              ? colorScheme.primary.withValues(alpha: 0.55)
              : colorScheme.outline,
        ),
      ),
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: colorScheme.primary.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              Icons.workspace_premium,
              color: colorScheme.primary,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Gói hiện tại: ${status.plan.name}',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 4),
                Text(
                  status.status == 'canceled'
                      ? 'Trạng thái: Đã tắt tự động gia hạn'
                      : status.active
                          ? 'Trạng thái: Đang hoạt động'
                          : 'Trạng thái: Chưa kích hoạt',
                  style: const TextStyle(color: AppTheme.textSecondary),
                ),
                if (status.currentPeriodEnd != null)
                  Text(
                    'Hết hạn: ${_formatViDateTime(status.currentPeriodEnd!)}',
                    style: const TextStyle(color: AppTheme.textSecondary),
                  ),
              ],
            ),
          ),
          if (canCancel)
            OutlinedButton(
              onPressed: isCanceling ? null : onCancelSubscription,
              child: Text(isCanceling ? 'Đang xử lý...' : 'Hủy gia hạn gói'),
            ),
        ],
      ),
    );
  }
}

class _VoucherBoxCard extends StatelessWidget {
  const _VoucherBoxCard({
    required this.paidPlans,
    required this.selectedPlanCode,
    required this.controller,
    required this.isValidating,
    required this.preview,
    required this.errorMessage,
    required this.onPlanChanged,
    required this.onApply,
    required this.onClear,
  });

  final List<PlanItem> paidPlans;
  final String? selectedPlanCode;
  final TextEditingController controller;
  final bool isValidating;
  final VoucherValidationResult? preview;
  final String? errorMessage;
  final ValueChanged<String> onPlanChanged;
  final VoidCallback onApply;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Mã ưu đãi / Voucher',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (paidPlans.length > 1)
                  SizedBox(
                    width: 210,
                    child: DropdownButtonFormField<String>(
                      key: ValueKey<String?>(selectedPlanCode),
                      initialValue: selectedPlanCode,
                      isDense: true,
                      decoration: const InputDecoration(
                        labelText: 'Áp dụng cho gói',
                      ),
                      items: [
                        for (final p in paidPlans)
                          DropdownMenuItem(
                            value: p.code,
                            child: Text(p.name),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) onPlanChanged(v);
                      },
                    ),
                  ),
                SizedBox(
                  width: 220,
                  child: TvTextFieldEscape(
                    controller: controller,
                    builder: (context, focusNode) => TextField(
                      focusNode: focusNode,
                      controller: controller,
                      textCapitalization: TextCapitalization.characters,
                      decoration: const InputDecoration(
                        labelText: 'Nhập mã giảm giá',
                        isDense: true,
                      ),
                    ),
                  ),
                ),
                FilledButton.tonal(
                  onPressed: isValidating ? null : onApply,
                  child: Text(isValidating ? 'Đang kiểm tra...' : 'Áp dụng'),
                ),
                if (preview != null)
                  TextButton(
                    onPressed: onClear,
                    child: const Text('Xóa mã'),
                  ),
              ],
            ),
            if (preview != null) ...[
              const SizedBox(height: 8),
              Text(
                'Mã ${preview!.code} hợp lệ: giảm ${formatCurrencyVnd(preview!.discountVnd)} · Còn ${formatCurrencyVnd(preview!.finalAmountVnd)}',
                style: const TextStyle(
                  color: AppTheme.success,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ],
            if (errorMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                errorMessage!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 13,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ReferralCard extends StatelessWidget {
  const _ReferralCard({
    required this.summary,
    required this.codeController,
    required this.isRedeeming,
    required this.errorMessage,
    required this.successMessage,
    required this.onRedeem,
  });

  final ReferralSummary? summary;
  final TextEditingController codeController;
  final bool isRedeeming;
  final String? errorMessage;
  final String? successMessage;
  final VoidCallback onRedeem;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.card_giftcard, color: colorScheme.primary),
                const SizedBox(width: 8),
                Text(
                  'Giới thiệu bạn bè',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (summary != null) ...[
              Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'Mã của bạn: ${summary!.code}',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: colorScheme.primary,
                      fontSize: 15,
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: summary!.code));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Đã sao chép mã giới thiệu.'),
                        ),
                      );
                    },
                    icon: const Icon(Icons.copy, size: 16),
                    label: const Text('Sao chép mã'),
                  ),
                  Text(
                    'Tặng ${summary!.rewardDays} ngày VIP · Đã dùng ${summary!.usesCount} lượt',
                    style: const TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            Wrap(
              spacing: 10,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 240,
                  child: TvTextFieldEscape(
                    controller: codeController,
                    builder: (context, focusNode) => TextField(
                      focusNode: focusNode,
                      controller: codeController,
                      textCapitalization: TextCapitalization.characters,
                      decoration: const InputDecoration(
                        labelText: 'Nhập mã từ bạn bè',
                        isDense: true,
                      ),
                    ),
                  ),
                ),
                FilledButton(
                  onPressed: isRedeeming ? null : onRedeem,
                  child: Text(isRedeeming ? 'Đang áp dụng...' : 'Nhận thưởng'),
                ),
              ],
            ),
            if (successMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                successMessage!,
                style: const TextStyle(
                  color: AppTheme.success,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            if (errorMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                errorMessage!,
                style: TextStyle(color: colorScheme.error, fontSize: 13),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MyRentalsSection extends StatelessWidget {
  const _MyRentalsSection({
    required this.rentals,
    required this.onOpenTitle,
  });

  final List<TitleRentalItem> rentals;
  final ValueChanged<String> onOpenTitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Phim đã thuê (${rentals.length})',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
        ),
        const SizedBox(height: 10),
        for (final r in rentals)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              dense: true,
              onTap: () => onOpenTitle(r.titleSlug),
              title: Text(
                r.displayTitle,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                r.expiresAt != null
                    ? 'Hiệu lực đến ${_formatViDateTime(r.expiresAt!)}'
                    : 'Thời hạn ${r.rentalHours} giờ',
                style: const TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 12,
                ),
              ),
              trailing: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    formatCurrencyVnd(r.amountVnd),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  Text(
                    r.isActiveNow ? 'Đang xem' : 'Chờ / Hết hạn',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: r.isActiveNow
                          ? AppTheme.success
                          : AppTheme.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _PlanCard extends StatelessWidget {
  const _PlanCard({
    required this.plan,
    required this.isActivePlan,
    required this.isBusy,
    required this.onSubscribe,
    this.showGooglePlay = false,
    this.onGooglePlaySubscribe,
    this.fillHeight = false,
  });

  final PlanItem plan;
  final bool isActivePlan;
  final bool isBusy;
  final VoidCallback onSubscribe;
  final bool showGooglePlay;
  final VoidCallback? onGooglePlaySubscribe;
  final bool fillHeight;

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      margin: fillHeight ? EdgeInsets.zero : const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isActivePlan
              ? colorScheme.primary.withValues(alpha: 0.65)
              : colorScheme.outline,
          width: isActivePlan ? 1.5 : 1.0,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 6,
              children: [
                Text(
                  plan.name,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                Text(
                  plan.priceVnd == 0
                      ? 'Miễn phí'
                      : '${formatCurrencyVnd(plan.priceVnd)} / ${plan.billingCycleDays} ngày',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w800,
                      ),
                ),
              ],
            ),
            if (plan.description != null && plan.description!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                plan.description!,
                style: const TextStyle(color: AppTheme.textSecondary),
              ),
            ],
            const SizedBox(height: 14),
            _PlanFeatureRow(
              text: 'Độ phân giải tối đa: ${plan.maxResolution}',
            ),
            const SizedBox(height: 6),
            _PlanFeatureRow(
              text: 'Thiết bị xem đồng thời: ${plan.maxConcurrentStreams}',
            ),
            const SizedBox(height: 6),
            _PlanFeatureRow(
              text: plan.allowOfflineDownload
                  ? 'Tải ngoại tuyến: Tối đa ${plan.maxOfflineDownloads} tập'
                  : 'Tải ngoại tuyến: Không hỗ trợ',
              enabled: plan.allowOfflineDownload,
            ),
            const SizedBox(height: 6),
            _PlanFeatureRow(
              text: plan.priceVnd == 0
                  ? 'Phim bộ: Miễn phí 3 tập đầu · mở tập sau bằng Xu/Quảng cáo'
                  : 'Phim bộ: Mở khóa toàn bộ tập phim',
            ),
            if (plan.code.contains('premium')) ...[
              const SizedBox(height: 6),
              const _PlanFeatureRow(text: 'Trải nghiệm: Không quảng cáo'),
            ],
            if (fillHeight) const Spacer(),
            if (plan.priceVnd > 0) ...[
              const SizedBox(height: 16),
              if (showGooglePlay && onGooglePlaySubscribe != null)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton(
                      onPressed: (isActivePlan || isBusy) ? null : onSubscribe,
                      child: Text(
                        isActivePlan ? 'Đang sử dụng' : 'Thanh toán VietQR',
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed:
                          (isActivePlan || isBusy) ? null : onGooglePlaySubscribe,
                      icon: const Icon(Icons.shop_outlined, size: 18),
                      label: const Text('Google Play'),
                    ),
                  ],
                )
              else
                SizedBox(
                  width: fillHeight ? double.infinity : null,
                  child: FilledButton(
                    onPressed: (isActivePlan || isBusy) ? null : onSubscribe,
                    child: Text(
                      isActivePlan ? 'Đang sử dụng' : 'Thanh toán VietQR',
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PlanFeatureRow extends StatelessWidget {
  const _PlanFeatureRow({
    required this.text,
    this.enabled = true,
  });

  final String text;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(
          enabled ? Icons.check_circle_outline : Icons.remove_circle_outline,
          size: 16,
          color: enabled ? colorScheme.primary : AppTheme.textSecondary,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: enabled ? colorScheme.onSurface : AppTheme.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}

class _CoinRewardsShortcutBanner extends StatelessWidget {
  const _CoinRewardsShortcutBanner({required this.onOpenRewards});

  final VoidCallback onOpenRewards;

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colorScheme.primary.withValues(alpha: 0.45)),
      ),
      padding: const EdgeInsets.all(14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= 600;
          final info = Row(
            children: [
              Icon(Icons.monetization_on_rounded, color: colorScheme.primary),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Chưa muốn thanh toán ngay?',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      'Điểm danh hoặc xem quảng cáo ngắn để tích Xu đổi ngày dùng Premium.',
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
          final button = FilledButton.tonalIcon(
            onPressed: onOpenRewards,
            icon: const Icon(Icons.redeem_outlined, size: 18),
            label: const Text('Tích xu đổi ngày Premium miễn phí'),
          );

          if (isWide) {
            return Row(
              children: [
                Expanded(child: info),
                const SizedBox(width: 12),
                button,
              ],
            );
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              info,
              const SizedBox(height: 10),
              Align(alignment: Alignment.centerLeft, child: button),
            ],
          );
        },
      ),
    );
  }
}

class _PlanComparisonTable extends StatelessWidget {
  const _PlanComparisonTable();

  @override
  Widget build(BuildContext context) {
    const rows = [
      (
        feature: 'Độ phân giải tối đa',
        free: '720p',
        standard: '1080p',
        premium: '2160p 4K',
      ),
      (
        feature: 'Tập phim bộ',
        free: '3 tập đầu\n(mở tiếp bằng Xu/QC)',
        standard: 'Toàn bộ tập',
        premium: 'Toàn bộ tập',
      ),
      (
        feature: 'Quảng cáo',
        free: 'Có quảng cáo',
        standard: 'Giảm quảng cáo',
        premium: 'Không quảng cáo',
      ),
      (
        feature: 'Thiết bị đồng thời',
        free: '1 thiết bị',
        standard: '2 thiết bị',
        premium: '4 thiết bị',
      ),
      (
        feature: 'Tải ngoại tuyến',
        free: 'Không hỗ trợ',
        standard: '5 tải ngoại tuyến',
        premium: '20 tải ngoại tuyến',
      ),
    ];

    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'So sánh quyền lợi các gói',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
            ),
            const SizedBox(height: 12),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 640),
                child: Table(
                  columnWidths: const {
                    0: FlexColumnWidth(1.5),
                    1: FlexColumnWidth(1.2),
                    2: FlexColumnWidth(1.2),
                    3: FlexColumnWidth(1.3),
                  },
                  border: TableBorder(
                    horizontalInside: BorderSide(color: colorScheme.outline),
                  ),
                  children: [
                    TableRow(
                      decoration: BoxDecoration(
                        color: colors.surfaceElevated,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      children: [
                        const Padding(
                          padding: EdgeInsets.all(10),
                          child: Text(
                            'Quyền lợi',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        const Padding(
                          padding: EdgeInsets.all(10),
                          child: Text(
                            'Miễn phí',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        const Padding(
                          padding: EdgeInsets.all(10),
                          child: Text(
                            'Tiêu chuẩn',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(10),
                          child: Text(
                            'Premium Tháng/Năm',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              color: colorScheme.primary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    for (final row in rows)
                      TableRow(
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(10),
                            child: Text(
                              row.feature,
                              style: const TextStyle(
                                color: AppTheme.textSecondary,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.all(10),
                            child: Text(
                              row.free,
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.all(10),
                            child: Text(
                              row.standard,
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.all(10),
                            child: Text(
                              row.premium,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: colorScheme.primary,
                              ),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TransactionHistorySection extends StatelessWidget {
  const _TransactionHistorySection({required this.transactions});

  final List<PaymentTransactionItem> transactions;

  String _statusLabel(String status) {
    switch (status.toLowerCase()) {
      case 'paid':
        return 'Đã thanh toán';
      case 'failed':
        return 'Thất bại';
      case 'cancelled':
        return 'Đã hủy';
      case 'expired':
        return 'Hết hạn';
      default:
        return 'Đang chờ';
    }
  }

  Color _statusColor(String status, ColorScheme colorScheme) {
    switch (status.toLowerCase()) {
      case 'paid':
        return AppTheme.success;
      case 'failed':
      case 'cancelled':
      case 'expired':
        return colorScheme.error;
      default:
        return colorScheme.primary;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Lịch sử giao dịch',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
        ),
        const SizedBox(height: 10),
        for (final tx in transactions)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              dense: true,
              title: Text(
                tx.planName ??
                    (tx.planCode != null
                        ? 'Gói ${tx.planCode}'
                        : 'Đơn hàng #${tx.orderCode ?? tx.id}'),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                '${_formatViDateTime(tx.createdAt)}'
                '${tx.orderCode != null ? ' · Mã ${tx.orderCode}' : ''}',
                style: const TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 12,
                ),
              ),
              trailing: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    formatCurrencyVnd(tx.amountVnd),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  Text(
                    _statusLabel(tx.status),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: _statusColor(tx.status, colorScheme),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
