import 'package:flutter/material.dart';

import 'app_theme.dart';

class AppMotion {
  const AppMotion._();

  static const Curve easeOut = Cubic(0.22, 1.0, 0.36, 1.0);
  static const Curve easeInOut = Cubic(0.65, 0.0, 0.35, 1.0);
  static const Curve drawer = Cubic(0.32, 0.72, 0.0, 1.0);
  static const Curve springBack = Cubic(0.34, 1.56, 0.64, 1.0);

  static const Duration instant = Duration(milliseconds: 110);
  static const Duration fast = Duration(milliseconds: 160);
  static const Duration medium = Duration(milliseconds: 220);
  static const Duration emphasis = Duration(milliseconds: 260);

  static bool isReduced(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context);

  static Duration duration(BuildContext context, Duration base) =>
      isReduced(context) ? Duration.zero : base;
}

class AppStateSwitcher extends StatelessWidget {
  const AppStateSwitcher({
    super.key,
    required this.child,
    this.duration = AppMotion.medium,
    this.slideOffsetY = 0.012,
    this.layoutBuilder = AnimatedSwitcher.defaultLayoutBuilder,
  });

  final Widget child;
  final Duration duration;
  final double slideOffsetY;
  final AnimatedSwitcherLayoutBuilder layoutBuilder;

  @override
  Widget build(BuildContext context) {
    final reduced = AppMotion.isReduced(context);
    return AnimatedSwitcher(
      duration: reduced ? Duration.zero : duration,
      switchInCurve: AppMotion.easeOut,
      switchOutCurve: Curves.easeOut,
      layoutBuilder: layoutBuilder,
      transitionBuilder: (child, animation) {
        if (reduced) return child;
        final fade = FadeTransition(opacity: animation, child: child);
        if (slideOffsetY <= 0) return fade;
        return AnimatedBuilder(
          animation: animation,
          child: fade,
          builder: (_, innerChild) {
            final isEntering = animation.status != AnimationStatus.reverse &&
                animation.status != AnimationStatus.completed;
            return FractionalTranslation(
              translation: isEntering
                  ? Offset(0, slideOffsetY * (1.0 - animation.value))
                  : Offset.zero,
              child: innerChild,
            );
          },
        );
      },
      child: child,
    );
  }
}

final Animatable<double> _dialogFadeTween = CurveTween(curve: AppMotion.easeOut);
final Animatable<double> _dialogScaleTween = Tween<double>(
  begin: 0.94,
  end: 1.0,
).chain(CurveTween(curve: AppMotion.easeOut));

final Animatable<double> _drawerFadeTween = CurveTween(curve: AppMotion.drawer);
final Animatable<Offset> _drawerSlideTween = Tween<Offset>(
  begin: const Offset(1.0, 0.0),
  end: Offset.zero,
).chain(CurveTween(curve: AppMotion.drawer));

Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color barrierColor = AppTheme.scrim,
  String? barrierLabel,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
}) {
  final reduced = AppMotion.isReduced(context);
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierColor: barrierColor,
    barrierLabel:
        barrierLabel ?? MaterialLocalizations.of(context).modalBarrierDismissLabel,
    useRootNavigator: useRootNavigator,
    routeSettings: routeSettings,
    transitionDuration: reduced ? Duration.zero : AppMotion.medium,
    pageBuilder: (dialogContext, _, _) => builder(dialogContext),
    transitionBuilder: (_, animation, _, child) {
      if (reduced) return child;
      return FadeTransition(
        opacity: animation.drive(_dialogFadeTween),
        child: ScaleTransition(
          scale: animation.drive(_dialogScaleTween),
          child: child,
        ),
      );
    },
  );
}

Future<T?> showAppAdaptiveSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  double desktopWidth = 420,
  String? barrierLabel,
}) {
  final reduced = AppMotion.isReduced(context);
  final screenWidth = MediaQuery.sizeOf(context).width;
  if (screenWidth >= 720) {
    final resolvedWidth = desktopWidth.clamp(0.0, screenWidth);
    return showGeneralDialog<T>(
      context: context,
      barrierDismissible: true,
      barrierColor: AppTheme.scrim,
      barrierLabel: barrierLabel ??
          MaterialLocalizations.of(context).modalBarrierDismissLabel,
      transitionDuration: reduced ? Duration.zero : AppMotion.medium,
      pageBuilder: (sheetContext, _, _) => Align(
        alignment: Alignment.centerRight,
        child: SizedBox(
          width: resolvedWidth,
          height: double.infinity,
          child: Material(
            color: AppThemeColors.of(sheetContext).surface,
            borderRadius: const BorderRadius.horizontal(left: Radius.circular(18)),
            clipBehavior: Clip.antiAlias,
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: const BoxDecoration(
                border: Border(
                  left: BorderSide(color: AppTheme.borderHighlight),
                ),
              ),
              child: SafeArea(
                left: false,
                child: builder(sheetContext),
              ),
            ),
          ),
        ),
      ),
      transitionBuilder: (_, animation, _, child) {
        if (reduced) return child;
        return FadeTransition(
          opacity: animation.drive(_drawerFadeTween),
          child: SlideTransition(
            position: animation.drive(_drawerSlideTween),
            child: child,
          ),
        );
      },
    );
  }

  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: AppThemeColors.of(context).surface,
    barrierColor: AppTheme.scrim,
    sheetAnimationStyle: reduced ? AnimationStyle.noAnimation : null,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      side: BorderSide(color: AppTheme.borderHighlight),
    ),
    builder: (sheetContext) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 10, bottom: 6),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Color(0x40FFFFFF),
              borderRadius: BorderRadius.all(Radius.circular(999)),
            ),
            child: SizedBox(width: 36, height: 4),
          ),
        ),
        Flexible(child: builder(sheetContext)),
      ],
    ),
  );
}
