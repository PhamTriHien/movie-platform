part of 'title_detail_screen.dart';

class _EpisodesBlock extends StatelessWidget {
  const _EpisodesBlock({
    required this.seasons,
    required this.selectedSeasonIndex,
    required this.episodes,
    this.isSingleMovie = false,
    this.singleMovieDurationFallback,
    this.isUpcoming = false,
    required this.downloadedEpisodeIds,
    required this.activeDownloads,
    required this.downloadProgressByEpisode,
    required this.activeProgressEpisodeId,
    this.showFreeTierNotice = false,
    this.freeEpisodeLimit = 3,
    this.unlockCostCoins = 20,
    this.isEpisodeLocked,
    this.isEpisodeUnlockedByCoins,
    this.onOpenRewards,
    this.onOpenPlans,
    required this.rangeSize,
    required this.selectedRangeIndex,
    required this.filterQuery,
    required this.showAllFiltered,
    required this.filterController,
    required this.onSelectRange,
    required this.onFilterChanged,
    required this.onToggleShowAllFiltered,
    required this.onSelectSeason,
    required this.onWatchEpisode,
    required this.onDownloadEpisode,
    required this.onCancelDownload,
    this.onBatchDownload,
  });

  final List<SeasonItem> seasons;
  final int selectedSeasonIndex;
  final List<EpisodeItem> episodes;
  final bool isSingleMovie;
  final String? singleMovieDurationFallback;
  final bool isUpcoming;
  final Set<String> downloadedEpisodeIds;
  final Map<String, ActiveDownloadTask> activeDownloads;
  final Map<String, double> downloadProgressByEpisode;
  final String? activeProgressEpisodeId;
  final bool showFreeTierNotice;
  final int freeEpisodeLimit;
  final int unlockCostCoins;
  final bool Function(EpisodeItem)? isEpisodeLocked;
  final bool Function(EpisodeItem)? isEpisodeUnlockedByCoins;
  final VoidCallback? onOpenRewards;
  final VoidCallback? onOpenPlans;
  static const int _filteredRenderLimit = 48;

  final int rangeSize;
  final int selectedRangeIndex;
  final String filterQuery;
  final bool showAllFiltered;
  final TextEditingController filterController;
  final ValueChanged<int> onSelectRange;
  final ValueChanged<String> onFilterChanged;
  final VoidCallback onToggleShowAllFiltered;
  final ValueChanged<int> onSelectSeason;
  final ValueChanged<EpisodeItem> onWatchEpisode;
  final ValueChanged<EpisodeItem> onDownloadEpisode;
  final ValueChanged<String> onCancelDownload;
  final VoidCallback? onBatchDownload;

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final trimmedFilter = filterQuery.trim().toLowerCase();
    final filtered = trimmedFilter.isEmpty
        ? episodes
        : episodes
            .where(
              (ep) =>
                  '${ep.episodeNumber}'.contains(trimmedFilter) ||
                  ep.title.toLowerCase().contains(trimmedFilter),
            )
            .toList(growable: false);

    final useRanges = trimmedFilter.isEmpty && episodes.length > rangeSize;
    final rangeCount = useRanges ? (episodes.length / rangeSize).ceil() : 1;
    final safeRangeIndex =
        selectedRangeIndex.clamp(0, rangeCount > 0 ? rangeCount - 1 : 0);

    final hasOverflowingFilter =
        trimmedFilter.isNotEmpty && filtered.length > _filteredRenderLimit;
    final visibleEpisodes = useRanges
        ? filtered.sublist(
            safeRangeIndex * rangeSize,
            ((safeRangeIndex + 1) * rangeSize).clamp(0, filtered.length),
          )
        : (hasOverflowingFilter && !showAllFiltered
            ? filtered.sublist(0, _filteredRenderLimit)
            : filtered);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (seasons.length > 1) ...[
          DropdownButtonFormField<int>(
            key: ValueKey<int>(selectedSeasonIndex),
            initialValue: selectedSeasonIndex,
            decoration: const InputDecoration(labelText: 'Chọn mùa'),
            items: [
              for (var i = 0; i < seasons.length; i++)
                DropdownMenuItem(
                  value: i,
                  child: Text(
                    seasons[i].name ?? 'Mùa ${seasons[i].seasonNumber}',
                  ),
                ),
            ],
            onChanged: (value) {
              if (value != null) onSelectSeason(value);
            },
          ),
          const SizedBox(height: 16),
        ],
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Text(
              'Danh sách tập (${episodes.length})',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (onBatchDownload != null)
                  OutlinedButton.icon(
                    onPressed: onBatchDownload,
                    icon: const Icon(
                      Icons.download_for_offline_outlined,
                      size: 18,
                    ),
                    label: const Text('Tải nhiều tập'),
                  ),
                if (episodes.length > rangeSize) ...[
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 170,
                    child: TvTextFieldEscape(
                      controller: filterController,
                      builder: (context, focusNode) => TextField(
                        focusNode: focusNode,
                        controller: filterController,
                        onChanged: onFilterChanged,
                        decoration: const InputDecoration(
                          hintText: 'Tìm tập...',
                          isDense: true,
                          prefixIcon: Icon(Icons.search, size: 18),
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
        if (useRanges) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < rangeCount; i++)
                ChoiceChip(
                  label: Text(
                    '${i * rangeSize + 1}–${((i + 1) * rangeSize).clamp(0, episodes.length)}',
                  ),
                  selected: safeRangeIndex == i,
                  onSelected: (_) => onSelectRange(i),
                ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        if (showFreeTierNotice) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: themeColors.surfaceElevated,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: colorScheme.primary.withValues(alpha: 0.4),
              ),
            ),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Miễn phí $freeEpisodeLimit tập đầu · Tập sau mở bằng $unlockCostCoins Xu hoặc xem quảng cáo',
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppTheme.textPrimary,
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (onOpenRewards != null)
                      TextButton(
                        onPressed: onOpenRewards,
                        child: const Text('Nhận Xu'),
                      ),
                    if (onOpenPlans != null)
                      TextButton(
                        onPressed: onOpenPlans,
                        child: const Text('Nâng cấp'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
        if (visibleEpisodes.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                isUpcoming
                    ? 'Phim sắp công chiếu — chưa mở tập phát trực tuyến. Bạn có thể xem trailer hoặc lưu danh sách theo dõi.'
                    : 'Hiện chưa có tập khả dụng.',
                style: const TextStyle(color: AppTheme.textSecondary),
              ),
            ),
          )
        else if (showAllFiltered &&
            visibleEpisodes.length > _filteredRenderLimit)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 560),
            child: ListView.builder(
              primary: false,
              itemCount: visibleEpisodes.length,
              itemBuilder: (context, index) => _buildEpisodeTile(
                visibleEpisodes[index],
              ),
            ),
          )
        else
          for (final episode in visibleEpisodes) _buildEpisodeTile(episode),
        if (hasOverflowingFilter)
          Align(
            alignment: Alignment.center,
            child: TextButton(
              onPressed: onToggleShowAllFiltered,
              child: Text(showAllFiltered ? 'Thu gọn' : 'Xem thêm'),
            ),
          ),
      ],
    );
  }

  Widget _buildEpisodeTile(EpisodeItem episode) {
    return _EpisodeTile(
      episode: episode,
      isSingleMovie: isSingleMovie,
      durationFallback: isSingleMovie ? singleMovieDurationFallback : null,
      isDownloaded: downloadedEpisodeIds.contains(episode.id),
      isCurrentProgress: activeProgressEpisodeId == episode.id,
      isLocked: isEpisodeLocked?.call(episode) ?? false,
      isUnlockedByCoins: isEpisodeUnlockedByCoins?.call(episode) ?? false,
      unlockCostCoins: unlockCostCoins,
      activeTask: activeDownloads[episode.id],
      downloadProgress: downloadProgressByEpisode[episode.id] ??
          activeDownloads[episode.id]?.progress,
      onWatch: () => onWatchEpisode(episode),
      onDownload: () => onDownloadEpisode(episode),
      onCancelDownload: () => onCancelDownload(episode.id),
    );
  }
}

class _EpisodeTile extends StatelessWidget {
  const _EpisodeTile({
    required this.episode,
    this.isSingleMovie = false,
    this.durationFallback,
    required this.isDownloaded,
    required this.isCurrentProgress,
    this.isLocked = false,
    this.isUnlockedByCoins = false,
    this.unlockCostCoins = 20,
    required this.activeTask,
    required this.downloadProgress,
    required this.onWatch,
    required this.onDownload,
    required this.onCancelDownload,
  });

  final EpisodeItem episode;
  final bool isSingleMovie;
  final String? durationFallback;
  final bool isDownloaded;
  final bool isCurrentProgress;
  final bool isLocked;
  final bool isUnlockedByCoins;
  final int unlockCostCoins;
  final ActiveDownloadTask? activeTask;
  final double? downloadProgress;
  final VoidCallback onWatch;
  final VoidCallback onDownload;
  final VoidCallback onCancelDownload;

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final isDownloading = activeTask != null || downloadProgress != null;
    final tileTitle = _formatEpisodeTileTitle(
      episode,
      isSingleMovie: isSingleMovie,
    );
    final subtitleText = _formatEpisodeSubtitle(
      episode,
      fallbackDurationText: durationFallback,
    );

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      shape: isCurrentProgress
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: colorScheme.primary),
            )
          : null,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Expanded(
              child: TvFocusable(
                borderRadius: BorderRadius.circular(8),
                focusBorderColor: colorScheme.primary,
                ensureVisibleAlignment: 0.35,
                semanticLabel: tileTitle,
                onTap: onWatch,
                builder: (_, _, _) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            tileTitle,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        if (isLocked) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: themeColors.surfaceElevated,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color:
                                    colorScheme.primary.withValues(alpha: 0.45),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.lock_outline,
                                  size: 12,
                                  color: colorScheme.primary,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '$unlockCostCoins Xu',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: colorScheme.primary,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ] else if (isUnlockedByCoins) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.success.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: const Text(
                              'Đã mở bằng Xu',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.success,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (subtitleText != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        subtitleText,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.textSecondary,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                    if (isDownloading) ...[
                      const SizedBox(height: 8),
                      LinearProgressIndicator(
                        value: (downloadProgress ?? 0) > 0
                            ? downloadProgress
                            : null,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (!PlatformInfo.isWeb &&
                (episode.supportsDownload || isDownloading)) ...[
              if (isDownloading)
                IconButton(
                  tooltip: 'Hủy tải',
                  onPressed: activeTask?.isCancelling == true
                      ? null
                      : onCancelDownload,
                  icon: Icon(
                    Icons.cancel_outlined,
                    color: colorScheme.error,
                  ),
                )
              else
                IconButton(
                  tooltip:
                      isDownloaded ? 'Đã tải ngoại tuyến' : 'Tải ngoại tuyến',
                  onPressed: onDownload,
                  icon: Icon(
                    isDownloaded
                        ? Icons.download_done
                        : Icons.download_outlined,
                    color: isDownloaded ? colorScheme.primary : null,
                  ),
                ),
            ],
            const SizedBox(width: 4),
            FilledButton.tonal(
              onPressed: onWatch,
              child: const Text('Xem'),
            ),
          ],
        ),
      ),
    );
  }
}

String? _resolveSingleMovieDurationFallback(TitleDetail detail) {
  final raw = detail.durationText?.trim();
  if (raw != null &&
      raw.isNotEmpty &&
      !RegExp(
        r'^(?:0{1,2}:0{2}(?::0{2})?|0+\s*(?:phút|m|min|s))$',
        caseSensitive: false,
      ).hasMatch(raw)) {
    return raw;
  }
  final mins = detail.durationMinutes;
  if (mins != null && mins > 0) {
    return '$mins phút';
  }
  return null;
}

abstract final class _EpisodeTitlePatterns {
  static final RegExp numericOnly = RegExp(r'^0*(\d+)$');
  static final RegExp dupPrefix = RegExp(
    r'^Tập\s+0*(\d+)\s*[:|\-–—·/]+\s*Tập\s+0*\1(?:\s*[:|\-–—·/]+\s*(.*))?$',
    caseSensitive: false,
  );
  static final RegExp tapOnly = RegExp(
    r'^(?:Tập|EP\.?|Episode)\s*0*(\d+)$',
    caseSensitive: false,
  );
  static final RegExp tapWithRest = RegExp(
    r'^(?:Tập|EP\.?|Episode)\s*0*(\d+)\s*[:|\-–—·]?\s+(.+)$',
    caseSensitive: false,
  );
}

String _formatEpisodeTileTitle(
  EpisodeItem episode, {
  bool isSingleMovie = false,
}) {
  final raw = episode.title.trim();
  if (raw.isEmpty) {
    return isSingleMovie ? 'Full' : 'Tập ${episode.episodeNumber}';
  }
  if (raw.toLowerCase() == 'full') {
    return 'Full';
  }

  final numericOnly = _EpisodeTitlePatterns.numericOnly.firstMatch(raw);
  if (numericOnly != null) {
    final n = int.tryParse(numericOnly.group(1)!) ?? episode.episodeNumber;
    return 'Tập $n';
  }

  final dupPrefix = _EpisodeTitlePatterns.dupPrefix.firstMatch(raw);
  if (dupPrefix != null) {
    final n = int.tryParse(dupPrefix.group(1)!) ?? episode.episodeNumber;
    final rest = dupPrefix.group(2)?.trim();
    return (rest != null && rest.isNotEmpty) ? 'Tập $n: $rest' : 'Tập $n';
  }

  final tapOnly = _EpisodeTitlePatterns.tapOnly.firstMatch(raw);
  if (tapOnly != null) {
    final n = int.tryParse(tapOnly.group(1)!) ?? episode.episodeNumber;
    return 'Tập $n';
  }

  final tapWithRest = _EpisodeTitlePatterns.tapWithRest.firstMatch(raw);
  if (tapWithRest != null) {
    final n = int.tryParse(tapWithRest.group(1)!) ?? episode.episodeNumber;
    final rest = tapWithRest.group(2)!.trim();
    if (rest.toLowerCase() == 'full') {
      return 'Full';
    }
    return 'Tập $n: $rest';
  }

  if (isSingleMovie) {
    return raw;
  }
  return 'Tập ${episode.episodeNumber}: $raw';
}

String? _formatEpisodeSubtitle(
  EpisodeItem episode, {
  String? fallbackDurationText,
}) {
  final parts = <String>[];
  if (episode.durationSeconds > 0) {
    parts.add(formatDurationShort(episode.durationSeconds));
  } else if (fallbackDurationText != null &&
      fallbackDurationText.trim().isNotEmpty) {
    parts.add(fallbackDurationText.trim());
  }
  if (episode.isFreePreview) {
    parts.add('Miễn phí');
  }
  if (parts.isEmpty) return null;
  return parts.join(' · ');
}
