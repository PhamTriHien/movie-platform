part of 'home_screen.dart';

class _FloatingHomeHeader extends StatelessWidget {
  const _FloatingHomeHeader({
    required this.headerScrolledListenable,
    required this.isKidsMode,
    required this.isSignedIn,
    this.isRefreshing = false,
    required this.unreadNotificationsCount,
    this.coinBalance,
    this.showRewardsPill = false,
    this.onTapRewards,
    this.onTapBrand,
    required this.onTapKidsBadge,
    required this.onOpenAccount,
    required this.onOpenSurpriseMe,
    required this.onOpenSchedule,
    required this.onOpenNotifications,
    required this.onSearch,
    required this.onRefresh,
  });

  final ValueListenable<bool> headerScrolledListenable;
  final bool isKidsMode;
  final bool isSignedIn;
  final bool isRefreshing;
  final int unreadNotificationsCount;
  final int? coinBalance;
  final bool showRewardsPill;
  final VoidCallback? onTapRewards;
  final VoidCallback? onTapBrand;
  final VoidCallback onTapKidsBadge;
  final VoidCallback onOpenAccount;
  final VoidCallback onOpenSurpriseMe;
  final VoidCallback onOpenSchedule;
  final VoidCallback onOpenNotifications;
  final VoidCallback onSearch;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 520;
    final buttonStyle = IconButton.styleFrom(
      backgroundColor: Colors.black.withValues(alpha: 0.42),
      foregroundColor: AppTheme.textPrimary,
      minimumSize: compact ? const Size(32, 32) : null,
      padding: compact ? const EdgeInsets.all(5) : null,
      tapTargetSize:
          compact ? MaterialTapTargetSize.shrinkWrap : MaterialTapTargetSize.padded,
    );

    return Stack(
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: headerScrolledListenable,
          builder: (context, scrolled, child) => AnimatedContainer(
            duration: AppMotion.duration(context, AppMotion.medium),
            curve: AppMotion.easeOut,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: scrolled
                    ? [
                        themeColors.background.withValues(alpha: 0.92),
                        themeColors.background.withValues(alpha: 0.92),
                        themeColors.background.withValues(alpha: 0.92),
                      ]
                    : [
                        themeColors.background.withValues(alpha: 0.88),
                        themeColors.background.withValues(alpha: 0.45),
                        Colors.transparent,
                      ],
              ),
              border: Border(
                bottom: BorderSide(
                  color: scrolled ? AppTheme.borderSubtle : Colors.transparent,
                ),
              ),
            ),
            child: child,
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                compact ? 10 : 16,
                8,
                compact ? 10 : 12,
                12,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: TvFocusable(
                      borderRadius: BorderRadius.circular(10),
                      focusBorderColor: colorScheme.primary,
                      ensureVisible: false,
                      trackHover: false,
                      semanticLabel: 'Khám phá',
                      onTap: onTapBrand,
                      builder: (_, _, _) => Row(
                        children: [
                          const AppBrandLogo(size: 26, borderRadius: 7),
                          SizedBox(width: compact ? 6 : 8),
                          Expanded(
                            child: Text(
                              'Khám phá',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .titleLarge
                                  ?.copyWith(
                                    fontWeight: FontWeight.w800,
                                    color: AppTheme.textPrimary,
                                    fontSize: compact ? 17 : null,
                                  ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (isKidsMode && !compact) ...[
                    const SizedBox(width: 10),
                    ActionChip(
                      avatar: Icon(
                        Icons.child_care,
                        size: 16,
                        color: colorScheme.onPrimary,
                      ),
                      label: Text(
                        'Chế độ trẻ em',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: colorScheme.onPrimary,
                        ),
                      ),
                      backgroundColor: colorScheme.primary,
                      side: BorderSide.none,
                      onPressed: onTapKidsBadge,
                    ),
                    const SizedBox(width: 8),
                  ] else if (isKidsMode && compact) ...[
                    const SizedBox(width: 6),
                    Tooltip(
                      message: 'Chế độ trẻ em',
                      child: TvFocusable(
                        borderRadius: BorderRadius.circular(999),
                        focusBorderColor: Colors.white,
                        ensureVisible: false,
                        semanticLabel: 'Chế độ trẻ em',
                        onTap: onTapKidsBadge,
                        builder: (context, isFocused, isHovered) => Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: width >= 400 ? 7 : 5,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: isHovered
                                ? colorScheme.primary.withValues(alpha: 0.9)
                                : colorScheme.primary,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.child_care,
                                size: 14,
                                color: colorScheme.onPrimary,
                              ),
                              if (width >= 400) ...[
                                const SizedBox(width: 3),
                                Text(
                                  'Trẻ em',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    color: colorScheme.onPrimary,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                  if (showRewardsPill && onTapRewards != null) ...[
                    TvFocusable(
                      borderRadius: BorderRadius.circular(999),
                      focusBorderColor: colorScheme.primary,
                      ensureVisible: false,
                      semanticLabel:
                          coinBalance != null ? '$coinBalance Xu' : 'Nhận Xu',
                      onTap: onTapRewards,
                      builder: (context, isFocused, isHovered) => Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: compact ? 7 : 10,
                          vertical: compact ? 5 : 7,
                        ),
                        decoration: BoxDecoration(
                          color: isHovered
                              ? Colors.black.withValues(alpha: 0.64)
                              : Colors.black.withValues(alpha: 0.48),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: colorScheme.primary.withValues(
                              alpha: isHovered || isFocused ? 0.85 : 0.55,
                            ),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.monetization_on_rounded,
                              size: 15,
                              color: colorScheme.primary,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              coinBalance != null ? '$coinBalance Xu' : 'Nhận Xu',
                              style: TextStyle(
                                fontSize: compact ? 11 : 12.5,
                                fontWeight: FontWeight.w700,
                                color: colorScheme.primary,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(width: compact ? 4 : 6),
                  ],
                  IconButton(
                    tooltip: 'Xem ngẫu nhiên',
                    onPressed: onOpenSurpriseMe,
                    style: buttonStyle,
                    icon: Icon(
                      Icons.casino_outlined,
                      size: compact ? 20 : 22,
                    ),
                  ),
                  SizedBox(width: compact ? 4 : 6),
                  IconButton(
                    tooltip: 'Lịch chiếu & Sắp ra mắt',
                    onPressed: onOpenSchedule,
                    style: buttonStyle,
                    icon: Icon(
                      Icons.calendar_month_outlined,
                      size: compact ? 20 : 22,
                    ),
                  ),
                  SizedBox(width: compact ? 4 : 6),
                  IconButton(
                    tooltip: 'Thông báo',
                    onPressed: onOpenNotifications,
                    style: buttonStyle,
                    icon: Badge(
                      isLabelVisible: unreadNotificationsCount > 0,
                      label: Text(
                        unreadNotificationsCount > 99
                            ? '99+'
                            : '$unreadNotificationsCount',
                      ),
                      child: Icon(
                        Icons.notifications_outlined,
                        size: compact ? 20 : 22,
                      ),
                    ),
                  ),
                  SizedBox(width: compact ? 4 : 6),
                  IconButton(
                    tooltip: 'Tìm kiếm',
                    onPressed: onSearch,
                    style: buttonStyle,
                    icon: Icon(Icons.search, size: compact ? 20 : 22),
                  ),
                  SizedBox(width: compact ? 4 : 6),
                  IconButton(
                    tooltip: isRefreshing ? 'Đang làm mới...' : 'Làm mới',
                    onPressed: isRefreshing ? null : onRefresh,
                    style: buttonStyle,
                    icon: _SpinningRefreshIcon(
                      spinning: isRefreshing,
                      size: compact ? 20 : 22,
                    ),
                  ),
                  SizedBox(width: compact ? 4 : 6),
                  if (isSignedIn)
                    IconButton(
                      tooltip: 'Tài khoản',
                      onPressed: onOpenAccount,
                      style: buttonStyle,
                      icon: Icon(
                        Icons.account_circle_outlined,
                        size: compact ? 20 : 22,
                      ),
                    )
                  else
                    TvFocusable(
                      borderRadius: BorderRadius.circular(999),
                      focusBorderColor: Colors.white,
                      ensureVisible: false,
                      semanticLabel: 'Đăng nhập',
                      onTap: onOpenAccount,
                      builder: (context, isFocused, isHovered) => DecoratedBox(
                        decoration: BoxDecoration(
                          color: isHovered
                              ? colorScheme.primary.withValues(alpha: 0.9)
                              : colorScheme.primary,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 8 : 12,
                            vertical: compact ? 5 : 7,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.login_rounded,
                                size: 15,
                                color: colorScheme.onPrimary,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                'Đăng nhập',
                                style: TextStyle(
                                  fontSize: compact ? 11 : 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: colorScheme.onPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (isRefreshing)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: LinearProgressIndicator(
              minHeight: 2,
              color: colorScheme.primary,
              backgroundColor: Colors.transparent,
            ),
          ),
      ],
    );
  }
}

class _SpinningRefreshIcon extends StatefulWidget {
  const _SpinningRefreshIcon({
    required this.spinning,
    required this.size,
  });

  final bool spinning;
  final double size;

  @override
  State<_SpinningRefreshIcon> createState() => _SpinningRefreshIconState();
}

class _SpinningRefreshIconState extends State<_SpinningRefreshIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  );

  bool _disableAnimations = false;

  void _syncAnimation() {
    if (widget.spinning && !_disableAnimations) {
      if (!_controller.isAnimating) {
        _controller.repeat();
      }
    } else {
      if (_controller.isAnimating || _controller.value != 0) {
        _controller.stop();
        _controller.reset();
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disableAnimations = MediaQuery.disableAnimationsOf(context);
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant _SpinningRefreshIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.spinning != widget.spinning) {
      _syncAnimation();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RotationTransition(
      turns: _controller,
      child: Icon(Icons.refresh, size: widget.size),
    );
  }
}
