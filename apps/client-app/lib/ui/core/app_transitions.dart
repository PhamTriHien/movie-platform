import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

class AppFadeSlidePageTransitionsBuilder extends PageTransitionsBuilder {
  const AppFadeSlidePageTransitionsBuilder({this.allowSnapshotting = false});

  final bool allowSnapshotting;

  static final Animatable<double> _fadeTween = Tween<double>(
    begin: 0.0,
    end: 1.0,
  ).chain(CurveTween(curve: Curves.easeOutCubic));

  static final Animatable<Offset> _slideTween = Tween<Offset>(
    begin: const Offset(0, 0.02),
    end: Offset.zero,
  ).chain(CurveTween(curve: Curves.easeOutCubic));

  @override
  Duration get transitionDuration => const Duration(milliseconds: 220);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return child;
    }
    return FadeTransition(
      opacity: animation.drive(_fadeTween),
      child: SlideTransition(
        position: animation.drive(_slideTween),
        child: child,
      ),
    );
  }
}

final Animatable<double> _shellFadeTween = Tween<double>(
  begin: 0.0,
  end: 1.0,
).chain(CurveTween(curve: Curves.easeOutCubic));

final Animatable<Offset> _shellSlideTween = Tween<Offset>(
  begin: const Offset(0, 0.015),
  end: Offset.zero,
).chain(CurveTween(curve: Curves.easeOutCubic));

final Animatable<double> _detailFadeTween = Tween<double>(
  begin: 0.0,
  end: 1.0,
).chain(CurveTween(curve: Curves.easeOutCubic));

final Animatable<double> _detailScaleTween = Tween<double>(
  begin: 0.975,
  end: 1.0,
).chain(CurveTween(curve: Curves.easeOutCubic));

final Animatable<Offset> _detailSlideTween = Tween<Offset>(
  begin: const Offset(0, 0.025),
  end: Offset.zero,
).chain(CurveTween(curve: Curves.easeOutCubic));

final Animatable<double> _cinemaFadeTween = Tween<double>(
  begin: 0.0,
  end: 1.0,
).chain(CurveTween(curve: Curves.easeOutCubic));

final Animatable<double> _cinemaScaleTween = Tween<double>(
  begin: 0.985,
  end: 1.0,
).chain(CurveTween(curve: Curves.easeOutCubic));

CustomTransitionPage<void> buildShellTabPage({
  required LocalKey key,
  required Widget child,
}) {
  return CustomTransitionPage<void>(
    key: key,
    child: child,
    transitionDuration: const Duration(milliseconds: 200),
    reverseTransitionDuration: const Duration(milliseconds: 160),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      if (MediaQuery.disableAnimationsOf(context)) {
        return child;
      }
      return FadeTransition(
        opacity: animation.drive(_shellFadeTween),
        child: SlideTransition(
          position: animation.drive(_shellSlideTween),
          child: child,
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
    transitionDuration: const Duration(milliseconds: 260),
    reverseTransitionDuration: const Duration(milliseconds: 200),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      if (MediaQuery.disableAnimationsOf(context)) {
        return child;
      }
      return FadeTransition(
        opacity: animation.drive(_detailFadeTween),
        child: SlideTransition(
          position: animation.drive(_detailSlideTween),
          child: ScaleTransition(
            scale: animation.drive(_detailScaleTween),
            child: child,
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
      if (MediaQuery.disableAnimationsOf(context)) {
        return child;
      }
      return FadeTransition(
        opacity: animation.drive(_cinemaFadeTween),
        child: ColoredBox(
          color: Colors.black,
          child: ScaleTransition(
            scale: animation.drive(_cinemaScaleTween),
            child: child,
          ),
        ),
      );
    },
  );
}
