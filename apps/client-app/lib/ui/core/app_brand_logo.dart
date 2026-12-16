import 'package:flutter/material.dart';

import 'app_theme.dart';

class AppBrandLogo extends StatelessWidget {
  const AppBrandLogo({
    super.key,
    this.size = 40,
    this.borderRadius = 10,
    this.showBorder = false,
  });

  final double size;
  final double borderRadius;
  final bool showBorder;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(borderRadius);
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
    final cacheWidth = (size * dpr).round().clamp(48, 160);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: radius,
        border: showBorder
            ? Border.all(color: AppTheme.primary.withValues(alpha: 0.4))
            : null,
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Image.asset(
          'assets/images/app_logo.png',
          width: size,
          height: size,
          cacheWidth: cacheWidth,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
          semanticLabel: 'Rạp Phim Trực Tuyến',
          errorBuilder: (context, error, stackTrace) {
            return Container(
              color: AppTheme.navIndicator,
              alignment: Alignment.center,
              child: Icon(
                Icons.movie_filter,
                size: size * 0.56,
                color: AppTheme.primary,
              ),
            );
          },
        ),
      ),
    );
  }
}
