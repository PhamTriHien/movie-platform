import 'package:flutter/material.dart';

import 'app_theme.dart';

class FadeInNetworkImage extends StatelessWidget {
  const FadeInNetworkImage({
    super.key,
    required this.url,
    this.fit = BoxFit.cover,
    this.cacheWidth,
    this.cacheHeight,
    this.filterQuality = FilterQuality.low,
    this.gaplessPlayback = true,
    this.errorBuilder,
    this.placeholderColor,
    this.fadeDuration = const Duration(milliseconds: 220),
  });

  final String url;
  final BoxFit fit;
  final int? cacheWidth;
  final int? cacheHeight;
  final FilterQuality filterQuality;
  final bool gaplessPlayback;
  final ImageErrorWidgetBuilder? errorBuilder;
  final Color? placeholderColor;
  final Duration fadeDuration;

  @override
  Widget build(BuildContext context) {
    final resolvedPlaceholder =
        placeholderColor ?? AppThemeColors.of(context).surface;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return Image.network(
      url,
      fit: fit,
      cacheWidth: cacheWidth,
      cacheHeight: cacheHeight,
      filterQuality: filterQuality,
      gaplessPlayback: gaplessPlayback,
      errorBuilder: errorBuilder,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded || disableAnimations) {
          return frame == null && !wasSynchronouslyLoaded
              ? ColoredBox(color: resolvedPlaceholder)
              : child;
        }
        return ColoredBox(
          color: resolvedPlaceholder,
          child: AnimatedOpacity(
            opacity: frame == null ? 0.0 : 1.0,
            duration: fadeDuration,
            curve: Curves.easeOut,
            child: child,
          ),
        );
      },
    );
  }
}
