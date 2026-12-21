import 'package:flutter/material.dart';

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

Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color barrierColor = const Color(0x99000000),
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
      final curved = CurvedAnimation(
        parent: animation,
        curve: AppMotion.easeOut,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );
}
