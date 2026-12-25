import 'package:flutter/material.dart';

import 'app_theme.dart';

class FadeInNetworkImage extends StatefulWidget {
  const FadeInNetworkImage({
    super.key,
    required this.url,
    this.fit = BoxFit.cover,
    this.cacheWidth,
    this.cacheHeight,
    this.filterQuality = FilterQuality.low,
    this.gaplessPlayback = true,
    this.errorBuilder,
    this.placeholderColor = AppTheme.surfaceElevated,
    this.fadeDuration = const Duration(milliseconds: 220),
  });

  final String url;
  final BoxFit fit;
  final int? cacheWidth;
  final int? cacheHeight;
  final FilterQuality filterQuality;
  final bool gaplessPlayback;
  final ImageErrorWidgetBuilder? errorBuilder;
  final Color placeholderColor;
  final Duration fadeDuration;

  @override
  State<FadeInNetworkImage> createState() => _FadeInNetworkImageState();
}

class _FadeInNetworkImageState extends State<FadeInNetworkImage>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  bool _fadeCompleted = false;
  bool _fadeStarted = false;
  bool _attachScheduled = false;

  @override
  void didUpdateWidget(covariant FadeInNetworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _disposeController();
      _fadeCompleted = false;
      _fadeStarted = false;
      _attachScheduled = false;
    } else if (oldWidget.fadeDuration != widget.fadeDuration) {
      _controller?.duration = widget.fadeDuration;
    }
  }

  @override
  void dispose() {
    _disposeController();
    super.dispose();
  }

  void _disposeController() {
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      controller.removeStatusListener(_handleStatus);
      controller.dispose();
    }
  }

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _disposeController();
      if (mounted && !_fadeCompleted) {
        setState(() => _fadeCompleted = true);
      }
    }
  }

  void _ensureController() {
    _controller ??= AnimationController(
      vsync: this,
      duration: widget.fadeDuration,
      value: 0.0,
    )..addStatusListener(_handleStatus);
  }

  void _scheduleRebuildForController() {
    if (_attachScheduled) return;
    _attachScheduled = true;
    final target = _controller;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _attachScheduled = false;
      if (!mounted || _fadeCompleted || !identical(_controller, target)) return;
      setState(() {});
    });
  }

  void _scheduleFadeIn() {
    if (_fadeStarted) return;
    _fadeStarted = true;
    final target = _controller;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _fadeCompleted || !identical(_controller, target)) return;
      target?.forward(from: 0.0);
    });
  }

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return Image.network(
      widget.url,
      fit: widget.fit,
      cacheWidth: widget.cacheWidth,
      cacheHeight: widget.cacheHeight,
      filterQuality: widget.filterQuality,
      gaplessPlayback: widget.gaplessPlayback,
      opacity: disableAnimations || _fadeCompleted ? null : _controller,
      errorBuilder: widget.errorBuilder,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded || _fadeCompleted || disableAnimations) {
          return frame == null && !wasSynchronouslyLoaded
              ? ColoredBox(color: widget.placeholderColor)
              : child;
        }
        if (frame == null) {
          if (_controller == null) {
            _ensureController();
            _scheduleRebuildForController();
          }
          return ColoredBox(color: widget.placeholderColor);
        }
        if (_controller == null) {
          _ensureController();
          _scheduleRebuildForController();
          _scheduleFadeIn();
          return ColoredBox(color: widget.placeholderColor);
        }
        _scheduleFadeIn();
        return ColoredBox(
          color: widget.placeholderColor,
          child: child,
        );
      },
    );
  }
}
