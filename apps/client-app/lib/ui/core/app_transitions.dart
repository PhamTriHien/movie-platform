import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'app_motion.dart';

class _SecondaryDepthRecede extends StatelessWidget {
  const _SecondaryDepthRecede({
    required this.secondaryAnimation,
    required this.child,
  });

  final Animation<double> secondaryAnimation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: secondaryAnimation,
      child: child,
      builder: (context, innerChild) {
        final raw = secondaryAnimation.value;
        final t = raw <= 0.001
            ? 0.0
            : AppMotion.easeOut.transform(raw.clamp(0.0, 1.0));
        return Stack(
          fit: StackFit.passthrough,
          children: [
            Transform.scale(
              scale: 1.0 - (0.018 * t),
              child: innerChild,
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(
                  color: t == 0.0
                      ? Colors.transparent
                      : Colors.black.withValues(alpha: 0.24 * t),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class AppFadeSlidePageTransitionsBuilder extends PageTransitionsBuilder {
  const AppFadeSlidePageTransitionsBuilder({this.allowSnapshotting = false});

  final bool allowSnapshotting;

  static final Animatable<double> _fadeTween = Tween<double>(
    begin: 0.0,
    end: 1.0,
  ).chain(CurveTween(curve: AppMotion.easeOut));

  static final Animatable<Offset> _slideTween = Tween<Offset>(
    begin: const Offset(0, 0.02),
    end: Offset.zero,
  ).chain(CurveTween(curve: AppMotion.easeOut));

  @override
  Duration get transitionDuration => AppMotion.medium;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (AppMotion.isReduced(context)) {
      return child;
    }
    return _SecondaryDepthRecede(
      secondaryAnimation: secondaryAnimation,
      child: FadeTransition(
        opacity: animation.drive(_fadeTween),
        child: SlideTransition(
          position: animation.drive(_slideTween),
          child: child,
        ),
      ),
    );
  }
}

final Animatable<double> _shellFadeTween = Tween<double>(
  begin: 0.0,
  end: 1.0,
).chain(CurveTween(curve: AppMotion.easeOut));

final Animatable<Offset> _shellSlideTween = Tween<Offset>(
  begin: const Offset(0, 0.015),
  end: Offset.zero,
).chain(CurveTween(curve: AppMotion.easeOut));

final Animatable<double> _detailFadeTween = Tween<double>(
  begin: 0.0,
  end: 1.0,
).chain(CurveTween(curve: AppMotion.easeOut));

final Animatable<double> _detailScaleTween = Tween<double>(
  begin: 0.975,
  end: 1.0,
).chain(CurveTween(curve: AppMotion.easeOut));

final Animatable<Offset> _detailSlideTween = Tween<Offset>(
  begin: const Offset(0, 0.025),
  end: Offset.zero,
).chain(CurveTween(curve: AppMotion.easeOut));

final Animatable<double> _cinemaFadeTween = Tween<double>(
  begin: 0.0,
  end: 1.0,
).chain(CurveTween(curve: AppMotion.easeOut));

final Animatable<double> _cinemaScaleTween = Tween<double>(
  begin: 0.985,
  end: 1.0,
).chain(CurveTween(curve: AppMotion.easeOut));

CustomTransitionPage<void> buildShellTabPage({
  required LocalKey key,
  required Widget child,
}) {
  return CustomTransitionPage<void>(
    key: key,
    child: child,
    transitionDuration: const Duration(milliseconds: 200),
    reverseTransitionDuration: AppMotion.fast,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      if (AppMotion.isReduced(context)) {
        return child;
      }
      return _SecondaryDepthRecede(
        secondaryAnimation: secondaryAnimation,
        child: FadeTransition(
          opacity: animation.drive(_shellFadeTween),
          child: SlideTransition(
            position: animation.drive(_shellSlideTween),
            child: child,
          ),
        ),
      );
    },
  );
}

CustomTransitionPage<void> buildDetailTransitionPage({
  required LocalKey key,
  required Widget child,
}) {
  return CustomTransitionPage<void>(
    key: key,
    child: child,
    transitionDuration: AppMotion.emphasis,
    reverseTransitionDuration: const Duration(milliseconds: 200),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      if (AppMotion.isReduced(context)) {
        return child;
      }
      return _SecondaryDepthRecede(
        secondaryAnimation: secondaryAnimation,
        child: FadeTransition(
          opacity: animation.drive(_detailFadeTween),
          child: SlideTransition(
            position: animation.drive(_detailSlideTween),
            child: ScaleTransition(
              scale: animation.drive(_detailScaleTween),
              child: child,
            ),
          ),
        ),
      );
    },
  );
}

CustomTransitionPage<void> buildCinemaPlayerTransitionPage({
  required LocalKey key,
  required Widget child,
}) {
  return CustomTransitionPage<void>(
    key: key,
    child: child,
    transitionDuration: const Duration(milliseconds: 240),
    reverseTransitionDuration: const Duration(milliseconds: 180),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      if (AppMotion.isReduced(context)) {
        return child;
      }
      return _SecondaryDepthRecede(
        secondaryAnimation: secondaryAnimation,
        child: FadeTransition(
          opacity: animation.drive(_cinemaFadeTween),
          child: ColoredBox(
            color: Colors.black,
            child: ScaleTransition(
              scale: animation.drive(_cinemaScaleTween),
              child: child,
            ),
          ),
        ),
      );
    },
  );
}
