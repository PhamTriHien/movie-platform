part of 'title_detail_screen.dart';

class _BackdropBanner extends StatelessWidget {
  const _BackdropBanner({
    required this.imageUrl,
    this.apiBaseUrl,
    required this.height,
  });

  final String? imageUrl;
  final String? apiBaseUrl;
  final double height;

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
    final width = MediaQuery.sizeOf(context).width;
    final safeWidth = width.isFinite && width > 0 ? width : 1280.0;
    final rawTargetWidth = (safeWidth * dpr).round();
    final bucketedWidth = rawTargetWidth <= 1280
        ? 1280
        : (rawTargetWidth <= 1600 ? 1600 : 1920);
    final bucketedHeight = bucketedWidth <= 1280 ? 540 : 720;
    final resolvedUrl = resolveDisplayImageUrl(
      imageUrl,
      apiBaseUrl: apiBaseUrl,
      maxWidth: kIsWeb ? bucketedWidth : null,
      maxHeight: kIsWeb ? bucketedHeight : null,
      fit: kIsWeb ? 'inside' : null,
    );
    return RepaintBoundary(
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (resolvedUrl != null)
              FadeInNetworkImage(
                url: resolvedUrl,
                fit: BoxFit.cover,
                cacheWidth: kIsWeb ? null : bucketedWidth,
                filterQuality: kIsWeb ? FilterQuality.low : FilterQuality.medium,
                placeholderColor: themeColors.surfaceElevated,
                errorBuilder: (_, _, _) =>
                    ColoredBox(color: themeColors.surfaceElevated),
              )
            else
              ColoredBox(color: themeColors.surfaceElevated),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.0, 0.5, 1.0],
                    colors: [
                      themeColors.background.withValues(alpha: 0.25),
                      themeColors.background.withValues(alpha: 0.55),
                      themeColors.background,
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PosterCard extends StatelessWidget {
  const _PosterCard({
    required this.posterUrl,
    this.apiBaseUrl,
    this.aspectRatio = 2 / 3,
  });

  final String? posterUrl;
  final String? apiBaseUrl;
  final double aspectRatio;

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
    final isLandscape = aspectRatio >= 1.2;
    final logicalWidth = isLandscape ? 280.0 : 240.0;
    final rawW = (logicalWidth * dpr).round().clamp(240, 560);
    final bucketW = ((rawW + 79) ~/ 80 * 80).clamp(240, 560);
    final rawH = (logicalWidth / aspectRatio * dpr).round().clamp(240, 560);
    final bucketH = ((rawH + 79) ~/ 80 * 80).clamp(240, 560);
    final resolvedPoster = resolveDisplayImageUrl(
      posterUrl,
      apiBaseUrl: apiBaseUrl,
      maxWidth: kIsWeb ? bucketW : null,
      maxHeight: kIsWeb ? bucketH : null,
      fit: kIsWeb ? 'cover' : null,
    );
    return RepaintBoundary(
      child: AspectRatio(
        aspectRatio: aspectRatio,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: resolvedPoster != null
                  ? FadeInNetworkImage(
                      url: resolvedPoster,
                      fit: BoxFit.cover,
                      cacheWidth: kIsWeb ? null : (isLandscape ? bucketW : null),
                      cacheHeight: kIsWeb ? null : (isLandscape ? null : bucketH),
                      filterQuality:
                          kIsWeb ? FilterQuality.low : FilterQuality.medium,
                      placeholderColor: themeColors.surfaceElevated,
                      errorBuilder: (_, _, _) => ColoredBox(
                        color: themeColors.surfaceElevated,
                        child: const Center(
                          child: Icon(
                            Icons.movie_outlined,
                            size: 48,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ),
                    )
                  : ColoredBox(
                      color: themeColors.surfaceElevated,
                      child: const Center(
                        child: Icon(
                          Icons.movie_outlined,
                          size: 48,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.borderSubtle),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RelatedSeasonsBar extends StatelessWidget {
  const _RelatedSeasonsBar({
    required this.seasons,
    required this.currentSlug,
    required this.onSelectSeason,
  });

  final List<RelatedSeasonRef> seasons;
  final String currentSlug;
  final ValueChanged<String> onSelectSeason;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.layers_outlined,
              size: 18,
              color: colorScheme.primary,
            ),
            const SizedBox(width: 8),
            Text(
              'Các phần khác',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (var i = 0; i < seasons.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                ChoiceChip(
                  selected: seasons[i].slug == currentSlug,
                  label: Text(
                    seasons[i].releaseYear != null
                        ? 'Phần ${seasons[i].seasonNumber} (${seasons[i].releaseYear})'
                        : 'Phần ${seasons[i].seasonNumber}',
                  ),
                  tooltip: seasons[i].title,
                  onSelected: (_) {
                    if (seasons[i].slug != currentSlug) {
                      onSelectSeason(seasons[i].slug);
                    }
                  },
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
