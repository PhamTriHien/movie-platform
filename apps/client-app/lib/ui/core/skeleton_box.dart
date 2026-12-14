import 'package:flutter/material.dart';

import 'app_theme.dart';

class SkeletonPulseScope extends StatefulWidget {
  const SkeletonPulseScope({
    super.key,
    required this.child,
  });

  final Widget child;

  @override
  State<SkeletonPulseScope> createState() => _SkeletonPulseScopeState();
}

class _SkeletonPulseScopeState extends State<SkeletonPulseScope>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
      lowerBound: 0.4,
      upperBound: 0.85,
      value: 0.6,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      if (_controller.isAnimating) {
        _controller.stop();
      }
      _controller.value = 0.6;
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _SkeletonPulseInherited(
      pulse: _controller,
      child: widget.child,
    );
  }
}

class _SkeletonPulseInherited extends InheritedWidget {
  const _SkeletonPulseInherited({
    required this.pulse,
    required super.child,
  });

  final Animation<double> pulse;

  static Animation<double>? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_SkeletonPulseInherited>()
        ?.pulse;
  }

  @override
  bool updateShouldNotify(covariant _SkeletonPulseInherited oldWidget) =>
      pulse != oldWidget.pulse;
}

class SkeletonBox extends StatefulWidget {
  const SkeletonBox({
    super.key,
    this.width,
    this.height,
    this.borderRadius = 8,
  });

  final double? width;
  final double? height;
  final double borderRadius;

  @override
  State<SkeletonBox> createState() => _SkeletonBoxState();
}

class _SkeletonBoxState extends State<SkeletonBox>
    with SingleTickerProviderStateMixin {
  AnimationController? _ownController;
  Animation<double>? _sharedPulse;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inherited = _SkeletonPulseInherited.maybeOf(context);
    if (inherited != null) {
      _sharedPulse = inherited;
      _ownController?.dispose();
      _ownController = null;
      return;
    }

    _sharedPulse = null;
    final ctrl = _ownController ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
      lowerBound: 0.4,
      upperBound: 0.85,
      value: 0.6,
    );
    if (MediaQuery.disableAnimationsOf(context)) {
      if (ctrl.isAnimating) {
        ctrl.stop();
      }
      ctrl.value = 0.6;
    } else if (!ctrl.isAnimating) {
      ctrl.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _ownController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _sharedPulse ?? _ownController!,
      child: Container(
        width: widget.width,
        height: widget.height,
        decoration: BoxDecoration(
          color: AppTheme.surfaceElevated,
          borderRadius: BorderRadius.circular(widget.borderRadius),
          border: Border.all(color: AppTheme.borderSubtle),
        ),
      ),
    );
  }
}

class TitleCardSkeleton extends StatelessWidget {
  const TitleCardSkeleton({
    super.key,
    this.width = 148,
  });

  final double width;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 2 / 3,
            child: SkeletonBox(borderRadius: 10),
          ),
          SizedBox(height: 8),
          FractionallySizedBox(
            widthFactor: 0.85,
            alignment: Alignment.centerLeft,
            child: SkeletonBox(height: 14, borderRadius: 4),
          ),
          SizedBox(height: 6),
          FractionallySizedBox(
            widthFactor: 0.45,
            alignment: Alignment.centerLeft,
            child: SkeletonBox(height: 12, borderRadius: 4),
          ),
        ],
      ),
    );
  }
}
