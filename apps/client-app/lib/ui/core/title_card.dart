import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PointerEnterEvent;
import 'package:go_router/go_router.dart';

import '../../core/platform/platform_info.dart';
import '../../domain/models/title_models.dart';
import '../app_router.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'fade_in_network_image.dart';
import 'hover_preview_card.dart';
import 'proxied_image_url.dart';
import 'tv_focus_utils.dart';

int _bucketImageSize(int px) {
  if (px <= 240) return 240;
  if (px <= 320) return 320;
  if (px <= 480) return 480;
  return 640;
}

class FramedBackdropImage extends StatelessWidget {
  const FramedBackdropImage({
    super.key,
    required this.url,
    this.cacheWidth,
    this.cacheHeight,
    this.filterQuality = FilterQuality.low,
    required this.errorBuilder,
  });

  final String url;
  final int? cacheWidth;
  final int? cacheHeight;
  final FilterQuality filterQuality;
  final ImageErrorWidgetBuilder errorBuilder;

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            colors.surfaceElevated,
            colors.background,
          ],
        ),
      ),
      child: FadeInNetworkImage(
        url: url,
        fit: BoxFit.contain,
        cacheWidth: cacheWidth,
        cacheHeight: cacheHeight,
        filterQuality: filterQuality,
        errorBuilder: errorBuilder,
      ),
    );
  }
}

class TitleCard extends StatefulWidget {
  const TitleCard({
    super.key,
    required this.title,
    required this.onTap,
    this.width = 148,
    this.aspectRatio = 2 / 3,
    this.heroTag,
    this.enableHoverPreview = true,
  });

  final TitleSummary title;
  final VoidCallback onTap;
  final double width;
  final double aspectRatio;
  final String? heroTag;
  final bool enableHoverPreview;

  @override
  State<TitleCard> createState() => _TitleCardState();
}

class _TitleCardState extends State<TitleCard> {
  static const Duration _hoverPreviewDelay = Duration(milliseconds: 500);

  final ValueNotifier<bool> _hovered = ValueNotifier<bool>(false);
  final Object _previewOwner = Object();
  Timer? _hoverDwellTimer;

  void _cancelHoverPreview({bool dismissActive = false}) {
    _hoverDwellTimer?.cancel();
    _hoverDwellTimer = null;
    if (dismissActive) {
      HoverPreviewController.instance.dismiss(owner: _previewOwner);
    }
  }

  void _handleMouseEnter(PointerEnterEvent event) {
    _hovered.value = true;
    if (!widget.enableHoverPreview ||
        PlatformInfo.isAndroidTv ||
        event.kind != PointerDeviceKind.mouse) {
      return;
    }
    HoverPreviewController.instance.setCardHovering(_previewOwner, true);
    _hoverDwellTimer?.cancel();
    _hoverDwellTimer = Timer(_hoverPreviewDelay, _showHoverPreview);
  }

  void _handleMouseExit() {
    _hovered.value = false;
    _hoverDwellTimer?.cancel();
    _hoverDwellTimer = null;
    HoverPreviewController.instance.setCardHovering(_previewOwner, false);
  }

  void _showHoverPreview() {
    if (!mounted || !_hovered.value || !TickerMode.valuesOf(context).enabled) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    HoverPreviewController.instance.show(
      owner: _previewOwner,
      anchorContext: context,
      title: widget.title,
      onOpenDetail: _handleTap,
      onWatchNow: _handleWatchNow,
    );
  }

  void _handleTap() {
    _cancelHoverPreview(dismissActive: true);
    widget.onTap();
  }

  void _handleWatchNow() {
    _cancelHoverPreview(dismissActive: true);
    if (widget.title.isUpcoming) {
      widget.onTap();
      return;
    }
    if (GoRouter.maybeOf(context) != null) {
      navigateAppRoute(context, buildWatchRoute(widget.title.slug));
    } else {
      widget.onTap();
    }
  }

  @override
  void didUpdateWidget(covariant TitleCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title.slug != widget.title.slug ||
        !widget.enableHoverPreview) {
      _cancelHoverPreview(dismissActive: true);
    }
  }

  @override
  void deactivate() {
    _cancelHoverPreview(dismissActive: true);
    super.deactivate();
  }

  @override
  void dispose() {
    _cancelHoverPreview(dismissActive: true);
    _hovered.dispose();
    super.dispose();
  }

  String? _bottomBadgeText(TitleSummary title) {
    final ep = title.episodeCurrent?.trim();
    final quality = title.quality?.trim();
    final hasEp = ep != null && ep.isNotEmpty;
    final hasQuality = quality != null && quality.isNotEmpty;
    final omitFull = hasEp && hasQuality && ep.toLowerCase() == 'full';

    final parts = <String>[
      if (hasEp && !omitFull) ep,
      if (hasQuality) quality,
    ];
    if (parts.isEmpty) return null;
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.title;
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final primaryColor = colorScheme.primary;
    final onPrimaryColor = colorScheme.onPrimary;
    final onSurfaceColor = colorScheme.onSurface;
    final outlineColor = colorScheme.outline;

    final typeLabel = title.type == TitleType.series ? 'Phim bộ' : 'Phim lẻ';
    final bottomBadge = _bottomBadgeText(title);
    final period = title.formattedReleasePeriod;
    final rawDuration = title.durationText?.trim();
    final conciseDuration =
        rawDuration != null && rawDuration.isNotEmpty && rawDuration.length <= 24
            ? rawDuration
            : null;
    final subtitleParts = <String>[
      if (period != null && period.isNotEmpty) period,
      ?conciseDuration,
    ];
    final subtitleText = subtitleParts.join(' · ');

    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
    final hasExplicitWidth = widget.width.isFinite && widget.width > 0;

    Widget buildPosterImage(double resolvedWidth) {
      final isLandscapeCard = widget.aspectRatio >= 1.2;
      final useFramedLandscape =
          title.isLandscapePoster && widget.aspectRatio < 1.0;
      final targetW = _bucketImageSize((resolvedWidth * dpr).round());
      final targetH = _bucketImageSize(
        (resolvedWidth / widget.aspectRatio * dpr).round(),
      );
      final rawArtwork = (isLandscapeCard &&
              (title.posterUrl == null || title.posterUrl!.trim().isEmpty))
          ? title.backdropUrl
          : title.posterUrl;
      final posterUrl = resolveDisplayImageUrl(
        rawArtwork,
        maxWidth: kIsWeb ? targetW : null,
        maxHeight: kIsWeb && !useFramedLandscape ? targetH : null,
        fit: kIsWeb ? (useFramedLandscape ? 'inside' : 'cover') : null,
      );
      if (posterUrl == null) return const _PosterFallback();
      if (useFramedLandscape) {
        return FramedBackdropImage(
          url: posterUrl,
          cacheWidth: kIsWeb ? null : targetW,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, _, _) => const _PosterFallback(),
        );
      }
      return FadeInNetworkImage(
        url: posterUrl,
        fit: BoxFit.cover,
        cacheHeight: kIsWeb ? null : targetH,
        filterQuality: FilterQuality.low,
        errorBuilder: (_, _, _) => const _PosterFallback(),
      );
    }

    final posterOverlays = <Widget>[
      if (bottomBadge != null || title.isUpcoming)
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: bottomBadge != null && title.isUpcoming ? 72 : 54,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.transparent,
                  Colors.black.withValues(alpha: 0.86),
                ],
              ),
            ),
          ),
        ),
      if (title.rating != null && title.rating! > 0)
        Positioned(
          top: 8,
          left: 8,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: outlineColor),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: 7,
                vertical: 3,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.star_rounded,
                    size: 12,
                    color: primaryColor,
                  ),
                  const SizedBox(width: 2),
                  Text(
                    title.rating!.toStringAsFixed(1),
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: onSurfaceColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      Positioned(
        top: 8,
        right: 8,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: outlineColor),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 8,
              vertical: 3,
            ),
            child: Text(
              typeLabel,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: onSurfaceColor,
              ),
            ),
          ),
        ),
      ),
      if (bottomBadge != null || title.isUpcoming)
        Positioned(
          left: 8,
          right: 8,
          bottom: 8,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (title.isUpcoming)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: primaryColor,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    child: Text(
                      'Sắp chiếu',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: onPrimaryColor,
                      ),
                    ),
                  ),
                ),
              if (title.isUpcoming && bottomBadge != null)
                const SizedBox(height: 4),
              if (bottomBadge != null)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: outlineColor),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      bottomBadge,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: onSurfaceColor,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
    ];

    Widget buildPosterFrame(
      double resolvedWidth, {
      required bool isFocused,
    }) {
      final reduced = AppMotion.isReduced(context);
      final posterFrame = AspectRatio(
        aspectRatio: widget.aspectRatio,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ValueListenableBuilder<bool>(
                    valueListenable: _hovered,
                    builder: (context, isHovered, imageChild) {
                      return AnimatedScale(
                        scale: (isFocused || isHovered) ? 1.045 : 1.0,
                        duration: AppMotion.duration(context, AppMotion.medium),
                        curve: AppMotion.easeOut,
                        child: imageChild,
                      );
                    },
                    child: buildPosterImage(resolvedWidth),
                  ),
                  ...posterOverlays,
                ],
              ),
            ),
            Positioned.fill(
              child: ValueListenableBuilder<bool>(
                valueListenable: _hovered,
                builder: (context, isHovered, _) {
                  final isActive = isFocused || isHovered;
                  final decoration = BoxDecoration(
                    color: isActive
                        ? Colors.black.withValues(alpha: 0.14)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: isActive ? primaryColor : outlineColor,
                      width: isFocused ? 2.5 : 1.5,
                    ),
                    boxShadow: isFocused
                        ? [
                            BoxShadow(
                              color: primaryColor.withValues(alpha: 0.28),
                              blurRadius: 10,
                              spreadRadius: 0.5,
                            ),
                          ]
                        : null,
                  );
                  return IgnorePointer(
                    child: AnimatedContainer(
                      duration: AppMotion.duration(context, AppMotion.fast),
                      curve: AppMotion.easeOut,
                      decoration: decoration,
                      child: AnimatedSwitcher(
                        duration: AppMotion.duration(context, AppMotion.fast),
                        switchInCurve: AppMotion.easeOut,
                        switchOutCurve: Curves.easeOut,
                        transitionBuilder: (child, animation) {
                          if (reduced) return child;
                          return FadeTransition(
                            opacity: animation,
                            child: ScaleTransition(
                              scale: Tween<double>(begin: 0.86, end: 1.0)
                                  .animate(animation),
                              child: child,
                            ),
                          );
                        },
                        child: isActive
                            ? Center(
                                key: const ValueKey('play-on'),
                                child: Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.76),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: primaryColor,
                                      width: 1.5,
                                    ),
                                  ),
                                  child: Icon(
                                    title.isUpcoming
                                        ? Icons.info_outline_rounded
                                        : Icons.play_arrow_rounded,
                                    color: primaryColor,
                                    size: 28,
                                  ),
                                ),
                              )
                            : const SizedBox.shrink(key: ValueKey('play-off')),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      );
      final heroTag = widget.heroTag;
      if (heroTag != null && !reduced) {
        return Hero(tag: heroTag, child: posterFrame);
      }
      return posterFrame;
    }

    return RepaintBoundary(
      child: SizedBox(
        width: widget.width,
        child: MouseRegion(
          onEnter: _handleMouseEnter,
          onExit: (_) => _handleMouseExit(),
          child: TvFocusable(
            borderRadius: BorderRadius.circular(10),
            scaleOnFocus: 1.03,
            semanticLabel: title.title,
            showFocusRing: false,
            trackHover: false,
            onTap: _handleTap,
            builder: (context, isFocused, _) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (hasExplicitWidth)
                    buildPosterFrame(
                      widget.width,
                      isFocused: isFocused,
                    )
                  else
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final resolvedWidth = constraints.maxWidth.isFinite &&
                                constraints.maxWidth > 0
                            ? constraints.maxWidth
                            : 220.0;
                        return buildPosterFrame(
                          resolvedWidth,
                          isFocused: isFocused,
                        );
                      },
                    ),
                  const SizedBox(height: 8),
                  Text(
                    title.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: onSurfaceColor,
                      height: 1.25,
                    ),
                  ),
                  if (subtitleText.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitleText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall,
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _PosterFallback extends StatelessWidget {
  const _PosterFallback();

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    return ColoredBox(
      color: colors.surfaceElevated,
      child: Center(
        child: Icon(
          Icons.movie_outlined,
          size: 36,
          color: Theme.of(context).textTheme.bodySmall?.color,
        ),
      ),
    );
  }
}
