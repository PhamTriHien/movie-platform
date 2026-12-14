import 'package:flutter/material.dart';

import 'app_theme.dart';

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
    return FadeTransition(
      opacity: _controller,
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
