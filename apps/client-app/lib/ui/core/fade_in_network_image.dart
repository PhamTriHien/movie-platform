import 'package:flutter/material.dart';

import 'app_theme.dart';

class FadeInNetworkImage extends StatelessWidget {
  const FadeInNetworkImage({
    super.key,
    required this.url,
    this.fit = BoxFit.cover,
    this.cacheWidth,
    this.cacheHeight,
    this.filterQuality = FilterQuality.medium,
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
  Widget build(BuildContext context) {
    return Image.network(
      url,
      fit: fit,
      cacheWidth: cacheWidth,
      cacheHeight: cacheHeight,
      filterQuality: filterQuality,
      gaplessPlayback: gaplessPlayback,
      errorBuilder: errorBuilder,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded) {
          return child;
        }
        if (MediaQuery.disableAnimationsOf(context)) {
          return frame == null ? ColoredBox(color: placeholderColor) : child;
        }
        return Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(child: ColoredBox(color: placeholderColor)),
            AnimatedOpacity(
              opacity: frame == null ? 0.0 : 1.0,
              duration: fadeDuration,
              curve: Curves.easeOut,
              child: child,
            ),
          ],
        );
      },
    );
  }
}
