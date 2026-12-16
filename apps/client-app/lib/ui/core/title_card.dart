import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../domain/models/title_models.dart';
import 'app_theme.dart';
import 'proxied_image_url.dart';

class TitleCard extends StatefulWidget {
  const TitleCard({
    super.key,
    required this.title,
    required this.onTap,
    this.width = 148,
  });

  final TitleSummary title;
  final VoidCallback onTap;
  final double width;

  @override
  State<TitleCard> createState() => _TitleCardState();
}

class _TitleCardState extends State<TitleCard> {
  final ValueNotifier<bool> _hovered = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _hovered.dispose();
    super.dispose();
  }

  String? _bottomBadgeText(TitleSummary title) {
    final parts = <String>[
      if (title.episodeCurrent != null && title.episodeCurrent!.isNotEmpty)
        title.episodeCurrent!,
      if (title.quality != null && title.quality!.isNotEmpty) title.quality!,
    ];
    if (parts.isEmpty) return null;
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.title;
    final posterUrl = resolveDisplayImageUrl(title.posterUrl);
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
      if (posterUrl == null) return const _PosterFallback();
      final int? cacheHeight = kIsWeb
          ? null
          : (resolvedWidth * 1.5 * dpr).round().clamp(360, 1200);
      return Image.network(
        posterUrl,
        fit: BoxFit.cover,
        cacheHeight: cacheHeight,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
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
                border: Border.all(color: AppTheme.borderSubtle),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 7,
                  vertical: 3,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.star_rounded,
                      size: 12,
                      color: AppTheme.primary,
                    ),
                    const SizedBox(width: 2),
                    Text(
                      title.rating!.toStringAsFixed(1),
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textPrimary,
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
              border: Border.all(color: AppTheme.borderSubtle),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: 8,
                vertical: 3,
              ),
              child: Text(
                typeLabel,
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textPrimary,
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
                      color: AppTheme.primary,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(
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
                          color: AppTheme.onPrimary,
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
                      border: Border.all(color: AppTheme.borderSubtle),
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
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        IgnorePointer(
          child: Center(
            child: ValueListenableBuilder<bool>(
              valueListenable: _hovered,
              builder: (context, isHovered, _) {
                if (!isHovered) return const SizedBox.shrink();
                return Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.76),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: AppTheme.primary,
                      width: 1.5,
                    ),
                  ),
                  child: const Icon(
                    Icons.play_arrow_rounded,
                    color: AppTheme.primary,
                    size: 28,
                  ),
                );
              },
            ),
          ),
        ),
    ];

    Widget buildPosterFrame(double resolvedWidth) {
      final posterStack = Stack(
        fit: StackFit.expand,
        children: [
          buildPosterImage(resolvedWidth),
          ...posterOverlays,
        ],
      );

      return AspectRatio(
        aspectRatio: 2 / 3,
        child: ValueListenableBuilder<bool>(
          valueListenable: _hovered,
          child: posterStack,
          builder: (context, isHovered, child) {
            return Container(
              decoration: BoxDecoration(
                color: AppTheme.surfaceElevated,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: isHovered ? AppTheme.primary : AppTheme.borderSubtle,
                  width: 1.5,
                ),
                boxShadow: isHovered
                    ? [
                        BoxShadow(
                          color: AppTheme.primary.withValues(alpha: 0.16),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ]
                    : null,
              ),
              clipBehavior: Clip.antiAlias,
              child: child,
            );
          },
        ),
      );
    }

    return RepaintBoundary(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => _hovered.value = true,
        onExit: (_) => _hovered.value = false,
        child: SizedBox(
          width: widget.width,
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hasExplicitWidth)
                  buildPosterFrame(widget.width)
                else
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final resolvedWidth =
                          constraints.maxWidth.isFinite &&
                                  constraints.maxWidth > 0
                              ? constraints.maxWidth
                              : 220.0;
                      return buildPosterFrame(resolvedWidth);
                    },
                  ),
                const SizedBox(height: 8),
                Text(
                  title.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: AppTheme.textPrimary,
                        height: 1.25,
                      ),
                ),
                if (subtitleText.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitleText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: AppTheme.textSecondary,
                        ),
                  ),
                ],
              ],
            ),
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
    return const Center(
      child: Icon(
        Icons.movie_outlined,
        size: 36,
        color: AppTheme.textSecondary,
      ),
    );
  }
}
