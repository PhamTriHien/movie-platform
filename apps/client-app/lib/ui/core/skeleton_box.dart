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
      duration: const Duration(milliseconds: 1350),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      if (_controller.isAnimating) {
        _controller.stop();
      }
      _controller.value = 0.0;
    } else if (!_controller.isAnimating) {
      _controller.repeat();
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

class _ShimmerSlideTransform extends GradientTransform {
  const _ShimmerSlideTransform(this.slidePercent);

  final double slidePercent;

  @override
  Matrix4? transform(Rect bounds, {TextDirection? textDirection}) {
    return Matrix4.translationValues(bounds.width * slidePercent, 0.0, 0.0);
  }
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

class _SkeletonShimmerPainter extends CustomPainter {
  _SkeletonShimmerPainter({
    required this.radius,
    required this.pulse,
    required this.baseColor,
    required this.highlightColor,
    required this.borderColor,
  }) : super(repaint: pulse);

  final double radius;
  final Animation<double>? pulse;
  final Color baseColor;
  final Color highlightColor;
  final Color borderColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(radius));

    final activePulse = pulse;
    final fillPaint = Paint();
    if (activePulse == null) {
      fillPaint.color = baseColor;
    } else {
      final slide = -1.5 + 3.0 * activePulse.value;
      fillPaint.shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        stops: const [0.15, 0.5, 0.85],
        colors: [
          baseColor,
          highlightColor,
          baseColor,
        ],
        transform: _ShimmerSlideTransform(slide),
      ).createShader(rect);
    }
    canvas.drawRRect(rrect, fillPaint);

    final borderRect = rect.deflate(0.5);
    final borderRRect = RRect.fromRectAndRadius(
      borderRect,
      Radius.circular((radius - 0.5).clamp(0.0, double.infinity)),
    );
    final borderPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = borderColor;
    canvas.drawRRect(borderRRect, borderPaint);
  }

  @override
  bool shouldRepaint(covariant _SkeletonShimmerPainter oldDelegate) =>
      oldDelegate.radius != radius ||
      oldDelegate.pulse != pulse ||
      oldDelegate.baseColor != baseColor ||
      oldDelegate.highlightColor != highlightColor ||
      oldDelegate.borderColor != borderColor;
}

class _SkeletonBoxState extends State<SkeletonBox>
    with SingleTickerProviderStateMixin {
  AnimationController? _ownController;
  Animation<double>? _sharedPulse;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final inherited = _SkeletonPulseInherited.maybeOf(context);
    if (inherited != null) {
      _sharedPulse = inherited;
      _ownController?.dispose();
      _ownController = null;
      return;
    }

    _sharedPulse = null;
    if (disableAnimations) {
      _ownController?.stop();
      return;
    }

    final ctrl = _ownController ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1350),
    );
    if (!ctrl.isAnimating) {
      ctrl.repeat();
    }
  }

  @override
  void dispose() {
    _ownController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final pulse = disableAnimations ? null : (_sharedPulse ?? _ownController);
    final colors = AppThemeColors.of(context);
    final baseColor = colors.surfaceElevated;
    final highlightColor =
        Color.lerp(baseColor, Colors.white, 0.08) ?? baseColor;
    final borderColor = Theme.of(context).colorScheme.outline;
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: CustomPaint(
        painter: _SkeletonShimmerPainter(
          radius: widget.borderRadius,
          pulse: pulse,
          baseColor: baseColor,
          highlightColor: highlightColor,
          borderColor: borderColor,
        ),
      ),
    );
  }
}

class TitleCardSkeleton extends StatelessWidget {
  const TitleCardSkeleton({
    super.key,
    this.width = 148,
    this.aspectRatio = 2 / 3,
  });

  final double width;
  final double aspectRatio;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: aspectRatio,
            child: const SkeletonBox(borderRadius: 10),
          ),
          const SizedBox(height: 8),
          const FractionallySizedBox(
            widthFactor: 0.85,
            alignment: Alignment.centerLeft,
            child: SkeletonBox(height: 14, borderRadius: 4),
          ),
          const SizedBox(height: 6),
          const FractionallySizedBox(
            widthFactor: 0.45,
            alignment: Alignment.centerLeft,
            child: SkeletonBox(height: 12, borderRadius: 4),
          ),
        ],
      ),
    );
  }
}
