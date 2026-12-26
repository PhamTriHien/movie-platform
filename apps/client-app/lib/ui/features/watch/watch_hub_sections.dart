part of 'watch_screen.dart';

extension _WatchHubSections on _WatchScreenState {
  Widget _buildWatchHubTitleCard(TitleDetail detail) {
    final currentEp = _viewModel.currentEpisode;
    final capabilities = _viewModel.capabilities;
    final avgRating = _viewModel.reviewsResponse?.userSummary.averageRating ??
        detail.rating;
    final synopsis = detail.synopsis?.trim() ?? '';
    final canExpandSynopsis = synopsis.length > 180;
    final colors = AppThemeColors.of(context);
    final sources = _viewModel.availableSources;

    return RepaintBoundary(
      child: Container(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppTheme.borderSubtle),
        ),
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      detail.title,
                      style: const TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w800,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    if (detail.originalTitle != null &&
                        detail.originalTitle!.trim().isNotEmpty &&
                        detail.originalTitle!.trim().toLowerCase() !=
                            detail.title.trim().toLowerCase()) ...[
                      const SizedBox(height: 3),
                      Text(
                        detail.originalTitle!,
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (avgRating != null && avgRating > 0) ...[
                const SizedBox(width: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.navIndicator,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: AppTheme.primary.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.star_rounded,
                        size: 16,
                        color: AppTheme.primary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        avgRating.toStringAsFixed(1),
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: AppTheme.primary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (currentEp != null)
                _MetaBadge('Đang phát: Tập ${currentEp.episodeNumber}'),
              if (detail.releaseYear != null)
                _MetaBadge('${detail.releaseYear}'),
              if (detail.quality != null && detail.quality!.isNotEmpty)
                _MetaBadge(detail.quality!),
              if (detail.ageRating != null && detail.ageRating!.isNotEmpty)
                _MetaBadge(detail.ageRating!),
              for (final genre in detail.genres.take(4))
                _MetaBadge(genre.name),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _viewModel.isTogglingWatchlist
                    ? null
                    : _viewModel.toggleWatchlist,
                icon: Icon(
                  _viewModel.isInWatchlist
                      ? Icons.bookmark_rounded
                      : Icons.bookmark_add_outlined,
                  size: 18,
                  color: _viewModel.isInWatchlist ? AppTheme.primary : null,
                ),
                label: Text(_viewModel.isInWatchlist ? 'Đã lưu' : 'Lưu phim'),
              ),
              if (capabilities.supportsDownload && currentEp != null)
                ValueListenableBuilder<double?>(
                  valueListenable:
                      _viewModel.currentEpisodeDownloadProgressNotifier,
                  builder: (context, progress, _) => OutlinedButton.icon(
                    onPressed: _viewModel.isDownloadingCurrentEpisode ||
                            _viewModel.isCurrentEpisodeDownloaded
                        ? null
                        : _handleDownloadCurrentEpisode,
                    icon: _viewModel.isDownloadingCurrentEpisode
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            _viewModel.isCurrentEpisodeDownloaded
                                ? Icons.download_done_rounded
                                : Icons.download_rounded,
                            size: 18,
                            color: _viewModel.isCurrentEpisodeDownloaded
                                ? colors.primary
                                : null,
                          ),
                    label: Text(
                      _viewModel.isDownloadingCurrentEpisode
                          ? 'Đang tải ${((progress ?? 0) * 100).round()}%'
                          : _viewModel.isCurrentEpisodeDownloaded
                              ? 'Đã tải tập này'
                              : 'Tải tập này',
                    ),
                  ),
                ),
              OutlinedButton.icon(
                onPressed: _copyShareLink,
                icon: const Icon(Icons.share_outlined, size: 18),
                label: const Text('Chia sẻ'),
              ),
              if (widget.watchPartyRepository != null &&
                  capabilities.supportsWatchParty)
                OutlinedButton.icon(
                  onPressed: () => _togglePanel(_WatchOverlayPanel.watchParty),
                  icon: const Icon(Icons.groups_outlined, size: 18),
                  label: Text(
                    _viewModel.watchPartyRoom != null
                        ? 'Xem chung (${_viewModel.watchPartyParticipants.length})'
                        : 'Xem chung',
                  ),
                ),
              if (capabilities.supportsSubtitles)
                OutlinedButton.icon(
                  onPressed: () => _togglePanel(_WatchOverlayPanel.subtitles),
                  icon: const Icon(Icons.subtitles_outlined, size: 18),
                  label: Text(
                    _viewModel.selectedSubtitle != null
                        ? 'Phụ đề · Bật'
                        : 'Phụ đề',
                  ),
                ),
              if (capabilities.supportsAiDubbing)
                OutlinedButton.icon(
                  onPressed: () => _togglePanel(_WatchOverlayPanel.aiDub),
                  icon: const Icon(Icons.record_voice_over_outlined, size: 18),
                  label: Text(
                    _viewModel.aiDubState == AiDubState.error &&
                            _viewModel.aiDubError != null
                        ? 'Lồng tiếng AI · Lỗi'
                        : _viewModel.isAiDubbingEnabled
                            ? 'Lồng tiếng AI · Bật'
                            : 'Lồng tiếng AI',
                  ),
                ),
              if (widget.commercialRepository != null)
                OutlinedButton.icon(
                  onPressed: _openBrokenStreamReportDialog,
                  icon: const Icon(Icons.report_problem_outlined, size: 18),
                  label: const Text('Báo lỗi'),
                ),
              TextButton.icon(
                onPressed: () => context.push(buildTitleRoute(detail.slug)),
                icon: const Icon(Icons.info_outline_rounded, size: 18),
                label: const Text('Chi tiết phim'),
              ),
            ],
          ),
          if (sources.length > 1) ...[
            const SizedBox(height: 14),
            const _PanelSectionLabel('Máy chủ phát'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < sources.length; i++)
                  ChoiceChip(
                    label: Text(
                      formatPlaybackServerDisplayLabel(sources[i], i),
                    ),
                    selected: sources[i].id == _viewModel.selectedSourceId,
                    onSelected: (_) => _viewModel.switchServer(sources[i].id),
                  ),
              ],
            ),
          ],
          if (synopsis.isNotEmpty) ...[
            const SizedBox(height: 14),
            AnimatedSize(
              duration: AppMotion.duration(context, AppMotion.medium),
              curve: AppMotion.easeOut,
              alignment: Alignment.topLeft,
              child: Text(
                synopsis,
                maxLines: _synopsisExpanded ? null : 3,
                overflow: _synopsisExpanded
                    ? TextOverflow.visible
                    : TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13.5,
                  height: 1.5,
                  color: AppTheme.textSecondary,
                ),
              ),
            ),
            if (canExpandSynopsis)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () =>
                      _setViewState(() => _synopsisExpanded = !_synopsisExpanded),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.only(top: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(_synopsisExpanded ? 'Thu gọn' : 'Xem thêm'),
                ),
              ),
          ],
        ],
      ),
    ),
    );
  }

  Widget _buildWatchHubEpisodesCard(TitleDetail detail) {
    final episodes = detail.allEpisodes;
    final currentEp = _viewModel.currentEpisode;
    final trimmedFilter = _episodeFilter.trim().toLowerCase();
    final filtered = trimmedFilter.isEmpty
        ? episodes
        : episodes
            .where(
              (ep) =>
                  '${ep.episodeNumber}'.contains(trimmedFilter) ||
                  ep.title.toLowerCase().contains(trimmedFilter),
            )
            .toList(growable: false);

    final useRanges =
        trimmedFilter.isEmpty && episodes.length > _WatchScreenState._episodeRangeSize;
    final rangeCount =
        useRanges ? (episodes.length / _WatchScreenState._episodeRangeSize).ceil() : 1;
    final safeRangeIndex =
        _selectedEpisodeRangeIndex.clamp(0, rangeCount > 0 ? rangeCount - 1 : 0);

    final rangeSlice = useRanges
        ? filtered.sublist(
            safeRangeIndex * _WatchScreenState._episodeRangeSize,
            ((safeRangeIndex + 1) * _WatchScreenState._episodeRangeSize).clamp(0, filtered.length),
          )
        : filtered;

    const previewLimit = 24;
    final filterOverCap =
        trimmedFilter.isNotEmpty && filtered.length > _WatchScreenState._episodeRangeSize;
    final visibleEpisodes = filterOverCap
        ? (_episodesFilterExpanded
            ? filtered
            : filtered.take(_WatchScreenState._episodeRangeSize).toList(growable: false))
        : ((!_episodesHubExpanded && rangeSlice.length > previewLimit)
            ? rangeSlice.take(previewLimit).toList(growable: false)
            : rangeSlice);

    final colors = AppThemeColors.of(context);
    return RepaintBoundary(
      child: Container(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppTheme.borderSubtle),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Chọn tập',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
              if (currentEp != null)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppTheme.navIndicator,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${currentEp.episodeNumber}/${episodes.length}',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.primary,
                    ),
                  ),
                ),
            ],
          ),
          if (episodes.length > 12) ...[
            const SizedBox(height: 12),
            TextField(
              onChanged: (value) => _setViewState(() {
                _episodeFilter = value;
                _episodesFilterExpanded = false;
              }),
              decoration: const InputDecoration(
                hintText: 'Tìm nhanh số tập...',
                isDense: true,
                prefixIcon: Icon(Icons.search, size: 18),
                contentPadding:
                    EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
            ),
          ],
          if (useRanges) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var i = 0; i < rangeCount; i++)
                  ChoiceChip(
                    label: Text(
                      '${i * _WatchScreenState._episodeRangeSize + 1}–${((i + 1) * _WatchScreenState._episodeRangeSize).clamp(0, episodes.length)}',
                    ),
                    selected: safeRangeIndex == i,
                    onSelected: (_) =>
                        _setViewState(() => _selectedEpisodeRangeIndex = i),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              const spacing = 8.0;
              final columns = constraints.maxWidth >= 340 ? 4 : 3;
              final tileWidth =
                  ((constraints.maxWidth - spacing * (columns - 1)) / columns)
                      .clamp(56.0, 120.0);

              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  for (final ep in visibleEpisodes)
                    _EpisodeTileButton(
                      width: tileWidth,
                      episodeNumber: ep.episodeNumber,
                      selected: ep.id == currentEp?.id,
                      isLocked: _viewModel.isEpisodeLockedInList(ep),
                      isUnlockedByCoins:
                          _viewModel.isEpisodeUnlockedByCoins(ep),
                      onTap: () => _viewModel.switchEpisode(ep),
                    ),
                ],
              );
            },
          ),
          if (filterOverCap) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => _setViewState(
                () => _episodesFilterExpanded = !_episodesFilterExpanded,
              ),
              icon: Icon(
                _episodesFilterExpanded
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
              ),
              label: Text(
                _episodesFilterExpanded
                    ? 'Thu gọn danh sách tập'
                    : 'Xem thêm (${filtered.length - _WatchScreenState._episodeRangeSize} tập)',
              ),
            ),
          ] else if (rangeSlice.length > previewLimit) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () =>
                  _setViewState(() => _episodesHubExpanded = !_episodesHubExpanded),
              icon: Icon(
                _episodesHubExpanded
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
              ),
              label: Text(
                _episodesHubExpanded
                    ? 'Thu gọn danh sách tập'
                    : 'Xem toàn bộ ${rangeSlice.length} tập',
              ),
            ),
          ],
        ],
      ),
    ),
    );
  }

  Widget _buildRelatedTitlesCard(TitleDetail detail) {
    if (detail.relatedTitles.isEmpty) return const SizedBox.shrink();

    final colors = AppThemeColors.of(context);
    return RepaintBoundary(
      child: Container(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppTheme.borderSubtle),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Phim tương tự',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: AppTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 12),
            for (final item in detail.relatedTitles.take(6))
              TvFocusable(
                trackHover: false,
                borderRadius: BorderRadius.circular(10),
                onTap: () => context.push(buildTitleRoute(item.slug)),
              builder: (context, isFocused, isHovered) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        width: 52,
                        height: 74,
                        child: () {
                          final posterUrl = resolveDisplayImageUrl(
                            item.posterUrl,
                            apiBaseUrl: widget.authSession.apiBaseUrl,
                            maxWidth: kIsWeb ? 160 : null,
                            maxHeight: kIsWeb ? 240 : null,
                            fit: kIsWeb ? 'cover' : null,
                          );
                          return posterUrl != null
                              ? FadeInNetworkImage(
                                  url: posterUrl,
                                  fit: BoxFit.cover,
                                  cacheHeight: kIsWeb ? null : 240,
                                  filterQuality: FilterQuality.low,
                                  errorBuilder: (_, _, _) => const ColoredBox(
                                    color: AppTheme.surfaceElevated,
                                    child: Icon(
                                      Icons.movie_outlined,
                                      color: AppTheme.textSecondary,
                                    ),
                                  ),
                                )
                              : const ColoredBox(
                                  color: AppTheme.surfaceElevated,
                                  child: Icon(
                                    Icons.movie_outlined,
                                    color: AppTheme.textSecondary,
                                  ),
                                );
                        }(),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            [
                              if (item.releaseYear != null) '${item.releaseYear}',
                              if (item.quality != null &&
                                  item.quality!.isNotEmpty)
                                item.quality!,
                              if (item.episodeCurrent != null &&
                                  item.episodeCurrent!.isNotEmpty)
                                item.episodeCurrent!,
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
    );
  }

  Widget _buildWatchHubLoadingSkeleton(bool isWide) {
    const titleSkeleton = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SkeletonBox(width: 280, height: 26, borderRadius: 6),
        SizedBox(height: 12),
        SkeletonBox(width: double.infinity, height: 84, borderRadius: 12),
        SizedBox(height: 16),
        SkeletonBox(width: double.infinity, height: 140, borderRadius: 12),
      ],
    );
    const sideSkeleton = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SkeletonBox(height: 180, borderRadius: 12),
        SizedBox(height: 16),
        SkeletonBox(height: 140, borderRadius: 12),
      ],
    );

    return SkeletonPulseScope(
      child: isWide
          ? const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 7, child: titleSkeleton),
                SizedBox(width: 22),
                SizedBox(width: 390, child: sideSkeleton),
              ],
            )
          : titleSkeleton,
    );
  }

  Widget _buildWindowedWatchHub(BuildContext context, Size screenSize) {
    final colors = AppThemeColors.of(context);
    final playerHeight =
        math.min(screenSize.height * 0.72, screenSize.width * 9 / 16).clamp(
              240.0,
              680.0,
            );
    final detail = _viewModel.detail;
    final isWide = screenSize.width >= 1000;
    final horizontalPadding = screenSize.width >= 900 ? 24.0 : 14.0;
    final showAmbientGlow = _viewModel.ambientCinemaGlow &&
        !_viewModel.isOledSurface &&
        !AppMotion.isReduced(context);
    final glowArtworkUrl = showAmbientGlow
        ? resolveDisplayImageUrl(
            detail?.backdropUrl ?? detail?.posterUrl,
            apiBaseUrl: widget.authSession.apiBaseUrl,
            maxWidth: kIsWeb ? 160 : null,
            fit: kIsWeb ? 'inside' : null,
          )
        : null;

    return SingleChildScrollView(
      controller: _hubScrollController,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              if (showAmbientGlow)
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  bottom: -64,
                  child: IgnorePointer(
                    child: RepaintBoundary(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (glowArtworkUrl != null)
                            Opacity(
                              opacity: 0.22,
                              child: FadeInNetworkImage(
                                url: glowArtworkUrl,
                                fit: BoxFit.cover,
                                cacheWidth: kIsWeb ? null : 96,
                                filterQuality: FilterQuality.low,
                                errorBuilder: (_, _, _) =>
                                    const SizedBox.shrink(),
                              ),
                            ),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: RadialGradient(
                                center: const Alignment(0.0, 0.35),
                                radius: 1.05,
                                colors: [
                                  colors.primary.withValues(alpha: 0.14),
                                  colors.background.withValues(alpha: 0.72),
                                  colors.background,
                                ],
                                stops: const [0.0, 0.58, 1.0],
                              ),
                            ),
                          ),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.transparent,
                                  colors.background.withValues(alpha: 0.5),
                                  colors.background,
                                ],
                                stops: const [0.45, 0.82, 1.0],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              SizedBox(
                width: double.infinity,
                height: playerHeight,
                child: _buildPlayerCanvas(
                  context,
                  Size(screenSize.width, playerHeight),
                ),
              ),
            ],
          ),
          if (detail != null)
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1420),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPadding,
                    18,
                    horizontalPadding,
                    32,
                  ),
                  child: isWide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 7,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _buildWatchHubTitleCard(detail),
                                  const SizedBox(height: 18),
                                  RepaintBoundary(
                                    child: WatchCommunitySection(
                                      viewModel: _viewModel,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 22),
                            SizedBox(
                              width: 390,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (detail.allEpisodes.isNotEmpty) ...[
                                    _buildWatchHubEpisodesCard(detail),
                                    const SizedBox(height: 18),
                                  ],
                                  _buildRelatedTitlesCard(detail),
                                ],
                              ),
                            ),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildWatchHubTitleCard(detail),
                            if (detail.allEpisodes.isNotEmpty) ...[
                              const SizedBox(height: 16),
                              _buildWatchHubEpisodesCard(detail),
                            ],
                            const SizedBox(height: 16),
                            RepaintBoundary(
                              child: WatchCommunitySection(
                                viewModel: _viewModel,
                              ),
                            ),
                            if (detail.relatedTitles.isNotEmpty) ...[
                              const SizedBox(height: 16),
                              _buildRelatedTitlesCard(detail),
                            ],
                          ],
                        ),
                ),
              ),
            )
          else if (_viewModel.isLoading)
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1420),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPadding,
                    18,
                    horizontalPadding,
                    32,
                  ),
                  child: _buildWatchHubLoadingSkeleton(isWide),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _MetaBadge extends StatelessWidget {
  const _MetaBadge(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: AppThemeColors.of(context).surfaceElevated,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppTheme.borderSubtle),
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: AppTheme.textSecondary,
        ),
      ),
    );
  }
}

class _EpisodeTileButton extends StatelessWidget {
  const _EpisodeTileButton({
    required this.width,
    required this.episodeNumber,
    required this.selected,
    this.isLocked = false,
    this.isUnlockedByCoins = false,
    required this.onTap,
  });

  final double width;
  final int episodeNumber;
  final bool selected;
  final bool isLocked;
  final bool isUnlockedByCoins;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    return SizedBox(
      width: width,
      height: 40,
      child: Material(
        color: selected
            ? colors.primary.withValues(alpha: 0.18)
            : colors.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected ? colors.primary : AppTheme.borderSubtle,
                width: selected ? 1.4 : 1.0,
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (selected) ...[
                  Icon(
                    Icons.play_arrow_rounded,
                    size: 15,
                    color: colors.primary,
                  ),
                  const SizedBox(width: 2),
                ] else if (isLocked) ...[
                  Icon(
                    Icons.lock_outline,
                    size: 13,
                    color: colors.primary,
                  ),
                  const SizedBox(width: 3),
                ] else if (isUnlockedByCoins) ...[
                  const Icon(
                    Icons.check_circle_outline,
                    size: 13,
                    color: Colors.greenAccent,
                  ),
                  const SizedBox(width: 3),
                ],
                Flexible(
                  child: Text(
                    'Tập $episodeNumber',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                      color: selected ? colors.primary : AppTheme.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EpisodeUnlockGateOverlay extends StatelessWidget {
  const _EpisodeUnlockGateOverlay({
    required this.details,
    required this.currentBalance,
    required this.isUnlockingWithCoins,
    required this.isStartingAd,
    required this.isClaimingAd,
    required this.activeAdSession,
    required this.adCountdownSeconds,
    this.errorMessage,
    required this.hasMultipleEpisodes,
    required this.onUnlockWithCoins,
    required this.onStartRewardAd,
    required this.onCompleteRewardAd,
    required this.onCancelRewardAd,
    required this.onOpenPlans,
    required this.onOpenEpisodes,
  });

  final LockedEpisodeDetails details;
  final int currentBalance;
  final bool isUnlockingWithCoins;
  final bool isStartingAd;
  final bool isClaimingAd;
  final AdRewardSession? activeAdSession;
  final int adCountdownSeconds;
  final String? errorMessage;
  final bool hasMultipleEpisodes;
  final VoidCallback onUnlockWithCoins;
  final VoidCallback onStartRewardAd;
  final VoidCallback onCompleteRewardAd;
  final VoidCallback onCancelRewardAd;
  final VoidCallback onOpenPlans;
  final VoidCallback onOpenEpisodes;

  @override
  Widget build(BuildContext context) {
    final canAffordCoins = currentBalance >= details.requiredCoins;

    return Container(
      color: Colors.black.withValues(alpha: 0.9),
      padding: const EdgeInsets.fromLTRB(20, 62, 20, 20),
      child: Center(
        child: SingleChildScrollView(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Card(
              color: AppTheme.surface,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: AppTheme.navIndicator,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(
                        Icons.lock_outline_rounded,
                        color: AppTheme.primary,
                        size: 26,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Mở khóa Tập ${details.episodeNumber}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Miễn phí ${details.freeEpisodeLimit} tập đầu. Mở khóa tập này bằng ${details.requiredCoins} Xu (hiện có $currentBalance Xu) hoặc xem quảng cáo ngắn.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppTheme.textSecondary,
                        height: 1.4,
                      ),
                    ),
                    if (errorMessage != null && errorMessage!.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        errorMessage!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.redAccent,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                    if (activeAdSession != null) ...[
                      const SizedBox(height: 14),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppTheme.surfaceElevated,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: AppTheme.borderSubtle),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              activeAdSession!.adSlot?.title ??
                                  'Nhà tài trợ đồng hành',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 13.5,
                              ),
                            ),
                            const SizedBox(height: 8),
                            LinearProgressIndicator(
                              value: activeAdSession!.minWatchSeconds > 0
                                  ? ((activeAdSession!.minWatchSeconds -
                                              adCountdownSeconds) /
                                          activeAdSession!.minWatchSeconds)
                                      .clamp(0.0, 1.0)
                                  : 1.0,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              adCountdownSeconds > 0
                                  ? 'Vui lòng xem thêm ${adCountdownSeconds}s để mở khóa'
                                  : 'Đã hoàn tất! Nhấn nhận +${activeAdSession!.rewardCoins} Xu để phát ngay',
                              style: TextStyle(
                                fontSize: 12,
                                color: adCountdownSeconds > 0
                                    ? AppTheme.textSecondary
                                    : Colors.greenAccent,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                TextButton(
                                  onPressed:
                                      isClaimingAd ? null : onCancelRewardAd,
                                  child: const Text('Hủy'),
                                ),
                                const SizedBox(width: 8),
                                FilledButton(
                                  onPressed:
                                      (adCountdownSeconds > 0 || isClaimingAd)
                                          ? null
                                          : onCompleteRewardAd,
                                  child: Text(
                                    isClaimingAd
                                        ? 'Đang mở...'
                                        : adCountdownSeconds > 0
                                            ? 'Chờ ${adCountdownSeconds}s'
                                            : 'Nhận +${activeAdSession!.rewardCoins} Xu & Mở tập',
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ] else ...[
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: (!canAffordCoins || isUnlockingWithCoins)
                              ? null
                              : onUnlockWithCoins,
                          icon: const Icon(Icons.monetization_on_outlined),
                          label: Text(
                            isUnlockingWithCoins
                                ? 'Đang mở khóa...'
                                : 'Mở khóa bằng ${details.requiredCoins} Xu',
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: isStartingAd ? null : onStartRewardAd,
                          icon: const Icon(Icons.ondemand_video_outlined),
                          label: Text(
                            isStartingAd
                                ? 'Đang chuẩn bị quảng cáo...'
                                : 'Xem quảng cáo nhận +${details.adRewardCoins} Xu (${details.adMinWatchSeconds}s)',
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 10,
                        runSpacing: 6,
                        alignment: WrapAlignment.center,
                        children: [
                          TextButton.icon(
                            onPressed: onOpenPlans,
                            icon: const Icon(
                              Icons.workspace_premium_outlined,
                              size: 18,
                            ),
                            label: const Text('Đăng ký Premium'),
                          ),
                          if (hasMultipleEpisodes)
                            TextButton(
                              onPressed: onOpenEpisodes,
                              child: const Text('Chọn tập khác'),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PanelSectionLabel extends StatelessWidget {
  const _PanelSectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: AppTheme.textPrimary,
      ),
    );
  }
}
