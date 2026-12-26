import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/coin_repository.dart';
import '../../../domain/models/coin_models.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/skeleton_box.dart';
import 'rewards_view_model.dart';

class RewardsScreen extends StatefulWidget {
  const RewardsScreen({
    super.key,
    required this.coinRepository,
    required this.authSession,
    this.activityBus,
  });

  final CoinRepository coinRepository;
  final AuthSessionPort authSession;
  final UserActivityBus? activityBus;

  @override
  State<RewardsScreen> createState() => _RewardsScreenState();
}

class _RewardsScreenState extends State<RewardsScreen> {
  late final RewardsViewModel _viewModel;

  @override
  void initState() {
    super.initState();
    _viewModel = RewardsViewModel(
      coinRepository: widget.coinRepository,
      authSession: widget.authSession,
      activityBus: widget.activityBus,
    )..load();
  }

  @override
  void dispose() {
    _viewModel.dispose();
    super.dispose();
  }

  Future<void> _handleCheckIn() async {
    final ok = await _viewModel.checkIn();
    if (!mounted) return;
    final msg = ok
        ? (_viewModel.successMessage ?? 'Điểm danh nhận Xu thành công!')
        : (_viewModel.actionErrorMessage ?? 'Không thể điểm danh lúc này.');
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _handleStartAd() async {
    final ok = await _viewModel.startRewardedAd();
    if (!mounted || ok) return;
    final err = _viewModel.actionErrorMessage;
    if (err != null && err.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(err)),
      );
    }
  }

  Future<void> _handleClaimAd() async {
    final ok = await _viewModel.claimRewardedAd();
    if (!mounted) return;
    final msg = ok
        ? (_viewModel.successMessage ?? 'Đã cộng Xu thưởng!')
        : (_viewModel.actionErrorMessage ?? 'Không thể nhận thưởng lúc này.');
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _handleRedeem(CoinRewardItem item) async {
    final res = await _viewModel.redeemReward(item);
    if (!mounted) return;

    if (res == null) {
      if (_viewModel.needsSignInForReward) {
        await showAppDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Cần đăng nhập tài khoản'),
            content: const Text(
              'Bạn cần đăng nhập để cộng ngày gói cao cấp vào tài khoản của mình. Số Xu trên thiết bị vẫn được giữ nguyên.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Để sau'),
              ),
              FilledButton(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  context.go('/account');
                },
                child: const Text('Đăng nhập ngay'),
              ),
            ],
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _viewModel.actionErrorMessage ?? 'Đổi thưởng chưa thành công.',
            ),
          ),
        );
      }
      return;
    }

    if (res.resultCode != null && res.resultCode!.startsWith('XU')) {
      final code = res.resultCode!;
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) {
          final themeColors = AppThemeColors.of(dialogContext);
          final primary = Theme.of(dialogContext).colorScheme.primary;
          return AlertDialog(
            title: const Text('Đổi mã ưu đãi thành công'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(res.resultSummary),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: themeColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: primary.withValues(alpha: 0.6),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: SelectableText(
                          code,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: primary,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Sao chép mã',
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: code));
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Đã sao chép mã $code.')),
                          );
                        },
                        icon: const Icon(Icons.copy, size: 18),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Đóng'),
              ),
              FilledButton(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  context.push('/plans');
                },
                child: const Text('Dùng ở Gói cước'),
              ),
            ],
          );
        },
      );
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _viewModel.successMessage ?? 'Đổi phần thưởng thành công!',
        ),
      ),
    );
  }

  Future<void> _openSponsorLink(String? url) async {
    if (url == null || url.trim().isEmpty) return;
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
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
        title: const Text('Nhiệm vụ & Đổi Xu'),
        actions: [
          TextButton.icon(
            onPressed: () => context.push('/plans'),
            icon: const Icon(Icons.workspace_premium_outlined, size: 18),
            label: const Text('Gói cước'),
          ),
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
          if (_viewModel.isLoading && _viewModel.wallet == null) {
            body = SkeletonPulseScope(
              key: const ValueKey('rewards-loading'),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 960),
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: const [
                      SkeletonBox(height: 150, borderRadius: 14),
                      SizedBox(height: 16),
                      SkeletonBox(height: 140, borderRadius: 14),
                      SizedBox(height: 16),
                      SkeletonBox(height: 220, borderRadius: 14),
                    ],
                  ),
                ),
              ),
            );
          } else if (_viewModel.errorMessage != null &&
              _viewModel.wallet == null) {
            body = Center(
              key: const ValueKey('rewards-error'),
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
            final wallet =
                _viewModel.wallet ?? const CoinWalletSummary(balance: 0);
            final policy = wallet.policy;
            final isWide = MediaQuery.sizeOf(context).width >= 820;
            final primary = Theme.of(context).colorScheme.primary;
            final textScale = MediaQuery.textScalerOf(context).scale(14.0) / 14.0;
            final rewardCardExtent =
                158.0 + math.max(0.0, textScale - 1.0) * 76.0;

            body = RefreshIndicator(
              key: const ValueKey('rewards-content'),
              onRefresh: _viewModel.load,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 980),
                child: CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _BalanceAndCheckInBanner(
                              wallet: wallet,
                              isSignedIn: _viewModel.isSignedIn,
                              isCheckingIn: _viewModel.isCheckingIn,
                              onCheckIn: _handleCheckIn,
                              onSignIn: () => context.go('/account'),
                            ),
                            if (_viewModel.lastRedeemResult?.resultCode != null &&
                                _viewModel.lastRedeemResult!.resultCode!
                                    .startsWith('XU')) ...[
                              const SizedBox(height: 14),
                              _VoucherHighlightCard(
                                code: _viewModel.lastRedeemResult!.resultCode!,
                                summary:
                                    _viewModel.lastRedeemResult!.resultSummary,
                                onCopy: () {
                                  final code =
                                      _viewModel.lastRedeemResult!.resultCode!;
                                  Clipboard.setData(ClipboardData(text: code));
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text('Đã sao chép mã $code.'),
                                    ),
                                  );
                                },
                                onGoPlans: () => context.push('/plans'),
                              ),
                            ],
                            const SizedBox(height: 16),
                            ValueListenableBuilder<int>(
                              valueListenable: _viewModel.adCountdownNotifier,
                              builder: (context, countdownSeconds, _) {
                                return _DailyRewardedAdCard(
                                  wallet: wallet,
                                  policy: policy,
                                  activeAd: _viewModel.activeAdSession,
                                  countdownSeconds: countdownSeconds,
                                  isStarting: _viewModel.isStartingAd,
                                  isClaiming: _viewModel.isClaimingAd,
                                  onStartAd: _handleStartAd,
                                  onClaimAd: _handleClaimAd,
                                  onCancelAd: _viewModel.cancelRewardedAd,
                                  onOpenSponsor: _openSponsorLink,
                                );
                              },
                            ),
                            const SizedBox(height: 20),
                            Text(
                              'Cửa hàng đổi quà',
                              style: Theme.of(context)
                                  .textTheme
                                  .titleLarge
                                  ?.copyWith(fontWeight: FontWeight.w800),
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              'Dùng Xu tích lũy để đổi ngày dùng gói Premium hoặc mã giảm giá.',
                              style: TextStyle(
                                color: AppTheme.textSecondary,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_viewModel.rewards.isEmpty)
                      const SliverPadding(
                        padding: EdgeInsets.symmetric(horizontal: 16),
                        sliver: SliverToBoxAdapter(
                          child: Card(
                            child: Padding(
                              padding: EdgeInsets.all(16),
                              child: Text(
                                'Hiện chưa có gói quà khả dụng.',
                                style: TextStyle(color: AppTheme.textSecondary),
                              ),
                            ),
                          ),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        sliver: SliverGrid(
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: isWide ? 2 : 1,
                            mainAxisSpacing: 12,
                            crossAxisSpacing: 12,
                            mainAxisExtent: rewardCardExtent,
                          ),
                          delegate: SliverChildBuilderDelegate(
                            (context, index) {
                              final item = _viewModel.rewards[index];
                              return _RewardCatalogCard(
                                item: item,
                                balance: wallet.balance,
                                isSignedIn: _viewModel.isSignedIn,
                                isRedeeming:
                                    _viewModel.redeemingCode == item.code,
                                onRedeem: () => _handleRedeem(item),
                              );
                            },
                            childCount: _viewModel.rewards.length,
                          ),
                        ),
                      ),
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (_viewModel.redemptions.isNotEmpty) ...[
                              const SizedBox(height: 22),
                              Text(
                                'Quà đã đổi gần đây',
                                style: Theme.of(context)
                                    .textTheme
                                    .titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                              const SizedBox(height: 10),
                              for (final r in _viewModel.redemptions.take(10))
                                Card(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  child: ListTile(
                                    dense: true,
                                    leading: Icon(
                                      Icons.card_giftcard,
                                      color: primary,
                                    ),
                                    title: Text(
                                      r.resultSummary.isNotEmpty
                                          ? r.resultSummary
                                          : r.rewardCode,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    subtitle: Text(
                                      '-${r.costCoins} Xu · ${_formatDateTime(r.createdAt)}',
                                      style: const TextStyle(
                                        color: AppTheme.textSecondary,
                                        fontSize: 12,
                                      ),
                                    ),
                                    trailing: r.resultCode != null &&
                                            r.resultCode!.startsWith('XU')
                                        ? OutlinedButton.icon(
                                            onPressed: () {
                                              Clipboard.setData(
                                                ClipboardData(
                                                  text: r.resultCode!,
                                                ),
                                              );
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                SnackBar(
                                                  content: Text(
                                                    'Đã sao chép mã ${r.resultCode!}.',
                                                  ),
                                                ),
                                              );
                                            },
                                            icon: const Icon(
                                              Icons.copy,
                                              size: 15,
                                            ),
                                            label: Text(r.resultCode!),
                                          )
                                        : null,
                                  ),
                                ),
                            ],
                            const SizedBox(height: 22),
                            Text(
                              'Lịch sử Xu gần đây',
                              style: Theme.of(context)
                                  .textTheme
                                  .titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 10),
                            if (wallet.transactions.isEmpty)
                              const Card(
                                child: Padding(
                                  padding: EdgeInsets.all(16),
                                  child: Text(
                                    'Chưa có giao dịch Xu nào. Điểm danh hoặc xem quảng cáo để nhận Xu đầu tiên!',
                                    style: TextStyle(
                                      color: AppTheme.textSecondary,
                                    ),
                                  ),
                                ),
                              )
                            else
                              for (final tx in wallet.transactions.take(15))
                                Card(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  child: ListTile(
                                    dense: true,
                                    leading: CircleAvatar(
                                      radius: 17,
                                      backgroundColor: tx.amount >= 0
                                          ? AppTheme.success
                                              .withValues(alpha: 0.16)
                                          : primary.withValues(alpha: 0.16),
                                      child: Icon(
                                        tx.amount >= 0
                                            ? Icons.add_circle_outline
                                            : Icons.remove_circle_outline,
                                        size: 18,
                                        color: tx.amount >= 0
                                            ? AppTheme.success
                                            : primary,
                                      ),
                                    ),
                                    title: Text(
                                      tx.description,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    subtitle: Text(
                                      '${_formatDateTime(tx.createdAt)} · Còn ${tx.balanceAfter} Xu',
                                      style: const TextStyle(
                                        color: AppTheme.textSecondary,
                                        fontSize: 12,
                                      ),
                                    ),
                                    trailing: Text(
                                      tx.amount >= 0
                                          ? '+${tx.amount} Xu'
                                          : '${tx.amount} Xu',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        color: tx.amount >= 0
                                            ? AppTheme.success
                                            : primary,
                                      ),
                                    ),
                                  ),
                                ),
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

          return AppStateSwitcher(child: body);
        },
      ),
    );
  }
}

String _formatDateTime(DateTime dt) {
  final local = dt.toLocal();
  final d = local.day.toString().padLeft(2, '0');
  final m = local.month.toString().padLeft(2, '0');
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  return '$d/$m/${local.year} $hh:$mm';
}

class _BalanceAndCheckInBanner extends StatelessWidget {
  const _BalanceAndCheckInBanner({
    required this.wallet,
    required this.isSignedIn,
    required this.isCheckingIn,
    required this.onCheckIn,
    required this.onSignIn,
  });

  final CoinWalletSummary wallet;
  final bool isSignedIn;
  final bool isCheckingIn;
  final VoidCallback onCheckIn;
  final VoidCallback onSignIn;

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            themeColors.surfaceElevated,
            primary.withValues(alpha: 0.14),
          ],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: primary.withValues(alpha: 0.45)),
      ),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 16,
            runSpacing: 12,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: primary.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: primary.withValues(alpha: 0.5),
                      ),
                    ),
                    child: Icon(
                      Icons.monetization_on_rounded,
                      color: primary,
                      size: 28,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Số dư Xu hiện tại',
                          style: TextStyle(
                            color: AppTheme.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                        Text(
                          '${wallet.balance} Xu',
                          style: Theme.of(context)
                              .textTheme
                              .headlineSmall
                              ?.copyWith(
                                fontWeight: FontWeight.w800,
                                color: primary,
                              ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              FilledButton.icon(
                onPressed:
                    (!wallet.canCheckInToday || isCheckingIn) ? null : onCheckIn,
                icon: Icon(
                  wallet.canCheckInToday
                      ? Icons.calendar_today_rounded
                      : Icons.check_circle_outline,
                  size: 18,
                ),
                label: Text(
                  isCheckingIn
                      ? 'Đang điểm danh...'
                      : wallet.canCheckInToday
                          ? 'Điểm danh nhận +${wallet.nextCheckInRewardCoins} Xu'
                          : 'Đã điểm danh hôm nay',
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              _StatPill(
                icon: Icons.local_fire_department_outlined,
                label: 'Chuỗi ${wallet.streakDays} ngày',
              ),
              _StatPill(
                icon: Icons.trending_up,
                label: 'Đã nhận: ${wallet.lifetimeEarned} Xu',
              ),
              _StatPill(
                icon: Icons.lock_open_outlined,
                label: 'Đã dùng: ${wallet.lifetimeSpent} Xu',
              ),
            ],
          ),
          if (!isSignedIn) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Đang lưu Xu theo thiết bị hiện tại. Đăng nhập để đổi ngày dùng gói Premium.',
                    style: TextStyle(
                      fontSize: 12,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: onSignIn,
                  child: const Text('Đăng nhập'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _StatPill extends StatelessWidget {
  const _StatPill({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: themeColors.surface.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppTheme.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: primary),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

class _VoucherHighlightCard extends StatelessWidget {
  const _VoucherHighlightCard({
    required this.code,
    required this.summary,
    required this.onCopy,
    required this.onGoPlans,
  });

  final String code;
  final String summary;
  final VoidCallback onCopy;
  final VoidCallback onGoPlans;

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    return Card(
      color: themeColors.surfaceElevated,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Wrap(
          spacing: 12,
          runSpacing: 10,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Mã giảm giá mới: $code',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: primary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  summary,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton.icon(
                  onPressed: onCopy,
                  icon: const Icon(Icons.copy, size: 16),
                  label: const Text('Sao chép'),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  onPressed: onGoPlans,
                  child: const Text('Dùng ngay'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DailyRewardedAdCard extends StatelessWidget {
  const _DailyRewardedAdCard({
    required this.wallet,
    required this.policy,
    required this.activeAd,
    required this.countdownSeconds,
    required this.isStarting,
    required this.isClaiming,
    required this.onStartAd,
    required this.onClaimAd,
    required this.onCancelAd,
    required this.onOpenSponsor,
  });

  final CoinWalletSummary wallet;
  final CoinPolicy policy;
  final AdRewardSession? activeAd;
  final int countdownSeconds;
  final bool isStarting;
  final bool isClaiming;
  final VoidCallback onStartAd;
  final VoidCallback onClaimAd;
  final VoidCallback onCancelAd;
  final ValueChanged<String?> onOpenSponsor;

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    final remaining = wallet.remainingAdRewardsToday;
    final startButton = FilledButton.tonalIcon(
      onPressed: (remaining <= 0 || isStarting) ? null : onStartAd,
      icon: const Icon(Icons.play_circle_outline, size: 18),
      label: Text(
        isStarting
            ? 'Đang mở...'
            : remaining <= 0
                ? 'Hết lượt hôm nay'
                : 'Xem quảng cáo (+${policy.adRewardCoins} Xu)',
      ),
    );

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isCompact = constraints.maxWidth < 460;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: primary.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        Icons.ondemand_video_rounded,
                        color: primary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Xem quảng cáo nhận +${policy.adRewardCoins} Xu',
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                          ),
                          Text(
                            'Còn $remaining/${wallet.dailyAdRewardLimit} lượt hôm nay · Xem tối thiểu ${policy.adRewardMinWatchSeconds} giây',
                            style: const TextStyle(
                              color: AppTheme.textSecondary,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (activeAd == null && !isCompact) ...[
                      const SizedBox(width: 12),
                      startButton,
                    ],
                  ],
                ),
                if (activeAd == null && isCompact) ...[
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: startButton,
                  ),
                ],
                if (activeAd != null) ...[
                  const SizedBox(height: 14),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: themeColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppTheme.borderSubtle),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.campaign_outlined,
                              color: primary,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                activeAd!.adSlot?.title ??
                                    'Nhà tài trợ đồng hành',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                            if (activeAd!.adSlot?.clickUrl != null &&
                                activeAd!.adSlot!.clickUrl!.isNotEmpty)
                              TextButton.icon(
                                onPressed: () =>
                                    onOpenSponsor(activeAd!.adSlot?.clickUrl),
                                icon: const Icon(Icons.open_in_new, size: 15),
                                label: const Text('Tìm hiểu'),
                              ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        LinearProgressIndicator(
                          value: activeAd!.minWatchSeconds > 0
                              ? ((activeAd!.minWatchSeconds -
                                          countdownSeconds) /
                                      activeAd!.minWatchSeconds)
                                  .clamp(0.0, 1.0)
                              : 1.0,
                        ),
                        const SizedBox(height: 10),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Text(
                                countdownSeconds > 0
                                    ? 'Vui lòng chờ ${countdownSeconds}s để nhận Xu'
                                    : 'Đã đủ thời gian! Bạn có thể nhận +${activeAd!.rewardCoins} Xu',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: countdownSeconds > 0
                                      ? AppTheme.textSecondary
                                      : AppTheme.success,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                TextButton(
                                  onPressed: isClaiming ? null : onCancelAd,
                                  child: const Text('Đóng'),
                                ),
                                const SizedBox(width: 6),
                                FilledButton(
                                  onPressed:
                                      (countdownSeconds > 0 || isClaiming)
                                          ? null
                                          : onClaimAd,
                                  child: Text(
                                    isClaiming
                                        ? 'Đang nhận...'
                                        : countdownSeconds > 0
                                            ? 'Chờ ${countdownSeconds}s'
                                            : 'Nhận +${activeAd!.rewardCoins} Xu',
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _RewardCatalogCard extends StatelessWidget {
  const _RewardCatalogCard({
    required this.item,
    required this.balance,
    required this.isSignedIn,
    required this.isRedeeming,
    required this.onRedeem,
  });

  final CoinRewardItem item;
  final int balance;
  final bool isSignedIn;
  final bool isRedeeming;
  final VoidCallback onRedeem;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final canAfford = balance >= item.costCoins;
    final isVip = item.rewardType == 'vip_days';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: primary.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    isVip
                        ? Icons.workspace_premium_rounded
                        : Icons.confirmation_number_outlined,
                    color: primary,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: primary.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${item.costCoins} Xu',
                    style: TextStyle(
                      color: primary,
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              child: Text(
                item.description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 12.5,
                  height: 1.35,
                ),
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: isVip && !isSignedIn
                      ? const Text(
                          'Cần đăng nhập',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppTheme.textSecondary,
                            fontSize: 11.5,
                          ),
                        )
                      : !canAfford
                          ? Text(
                              'Thiếu ${item.costCoins - balance} Xu',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AppTheme.textSecondary,
                                fontSize: 11.5,
                              ),
                            )
                          : const Text(
                              'Đủ Xu để đổi',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppTheme.success,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  onPressed: (canAfford && !isRedeeming) ? onRedeem : null,
                  child: Text(isRedeeming ? 'Đang đổi...' : 'Đổi ngay'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
