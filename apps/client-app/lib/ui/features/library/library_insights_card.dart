part of 'library_screen.dart';

class LibraryWatchInsights {
  const LibraryWatchInsights({
    required this.totalWatchedSeconds,
    required this.completedCount,
    required this.totalWatchedItems,
    required this.completionRatePercent,
    required this.viewingStreakDays,
    required this.activeDaysLast7,
    required this.dailyCountsLast7,
    required this.movieWatchlistCount,
    required this.seriesWatchlistCount,
    required this.collectionsCount,
  });

  final int totalWatchedSeconds;
  final int completedCount;
  final int totalWatchedItems;
  final int completionRatePercent;
  final int viewingStreakDays;
  final int activeDaysLast7;
  final List<({String label, int count, bool isToday})> dailyCountsLast7;
  final int movieWatchlistCount;
  final int seriesWatchlistCount;
  final int collectionsCount;

  static LibraryWatchInsights compute({
    required List<ContinueWatchingItem> watchHistory,
    required List<ContinueWatchingItem> continueWatching,
    required List<TitleSummary> watchlist,
    required List<UserCollection> collections,
    DateTime? now,
  }) {
    final byEpisode = <String, ContinueWatchingItem>{};
    for (final item in continueWatching) {
      byEpisode[item.episodeId] = item;
    }
    for (final item in watchHistory) {
      final existing = byEpisode[item.episodeId];
      if (existing == null ||
          item.completed ||
          item.updatedAt.isAfter(existing.updatedAt)) {
        byEpisode[item.episodeId] = item;
      }
    }

    var totalWatchedSeconds = 0;
    var completedCount = 0;
    final activeDates = <DateTime>{};
    final countByDate = <DateTime, int>{};

    for (final item in byEpisode.values) {
      if (item.completed) {
        completedCount += 1;
        totalWatchedSeconds += item.durationSeconds > 0
            ? item.durationSeconds
            : item.positionSeconds.clamp(0, 86400 * 30);
      } else {
        totalWatchedSeconds += item.positionSeconds.clamp(0, 86400 * 30);
      }
      final local = item.updatedAt.toLocal();
      final dayKey = DateTime(local.year, local.month, local.day);
      activeDates.add(dayKey);
      countByDate[dayKey] = (countByDate[dayKey] ?? 0) + 1;
    }

    final totalWatchedItems = byEpisode.length;
    final completionRatePercent = totalWatchedItems == 0
        ? 0
        : ((completedCount / totalWatchedItems) * 100).round().clamp(0, 100);

    final reference = (now ?? DateTime.now()).toLocal();
    final today = DateTime(reference.year, reference.month, reference.day);

    var streak = 0;
    var cursor = activeDates.contains(today)
        ? today
        : today.subtract(const Duration(days: 1));
    while (activeDates.contains(cursor)) {
      streak += 1;
      cursor = cursor.subtract(const Duration(days: 1));
    }

    const weekdayLabels = ['T2', 'T3', 'T4', 'T5', 'T6', 'T7', 'CN'];
    var activeLast7 = 0;
    final dailyLast7 = <({String label, int count, bool isToday})>[];
    for (var offset = 6; offset >= 0; offset--) {
      final day = today.subtract(Duration(days: offset));
      final count = countByDate[day] ?? 0;
      if (count > 0) activeLast7 += 1;
      dailyLast7.add((
        label: weekdayLabels[day.weekday - 1],
        count: count,
        isToday: offset == 0,
      ));
    }

    var movieCount = 0;
    var seriesCount = 0;
    for (final title in watchlist) {
      if (title.type == TitleType.series) {
        seriesCount += 1;
      } else {
        movieCount += 1;
      }
    }

    return LibraryWatchInsights(
      totalWatchedSeconds: totalWatchedSeconds,
      completedCount: completedCount,
      totalWatchedItems: totalWatchedItems,
      completionRatePercent: completionRatePercent,
      viewingStreakDays: streak,
      activeDaysLast7: activeLast7,
      dailyCountsLast7: dailyLast7,
      movieWatchlistCount: movieCount,
      seriesWatchlistCount: seriesCount,
      collectionsCount: collections.length,
    );
  }

  String get formattedWatchTime {
    if (totalWatchedSeconds < 60) {
      return totalWatchedSeconds <= 0 ? '0 phút' : '1 phút';
    }
    final totalMinutes = totalWatchedSeconds ~/ 60;
    final hours = totalMinutes ~/ 60;
    final minutes = totalMinutes % 60;
    if (hours <= 0) return '$minutes phút';
    if (minutes == 0) return '$hours giờ';
    return '${hours}g ${minutes}p';
  }
}

class _LibraryInsightsCard extends StatelessWidget {
  const _LibraryInsightsCard({
    required this.insights,
    required this.expanded,
    required this.onToggleExpanded,
  });

  final LibraryWatchInsights insights;
  final bool expanded;
  final VoidCallback onToggleExpanded;

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final primary = scheme.primary;
    final maxDaily = insights.dailyCountsLast7.fold<int>(
      1,
      (best, entry) => entry.count > best ? entry.count : best,
    );

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
          child: Card(
            color: colors.surface,
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TvFocusable(
                  borderRadius: BorderRadius.circular(12),
                  focusBorderColor: primary,
                  ensureVisible: false,
                  semanticLabel: 'Thống kê xem cá nhân',
                  onTap: onToggleExpanded,
                  builder: (_, _, _) => Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: primary.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            Icons.insights_rounded,
                            color: primary,
                            size: 18,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Thống kê xem cá nhân',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${insights.formattedWatchTime} · '
                                '${insights.completedCount} hoàn thành (${insights.completionRatePercent}%) · '
                                'Chuỗi ${insights.viewingStreakDays} ngày',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTheme.tabularFigures.copyWith(
                                  color: scheme.onSurfaceVariant,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(
                          expanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          color: scheme.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
                AnimatedCrossFade(
                  duration: AppMotion.duration(context, AppMotion.fast),
                  crossFadeState: expanded
                      ? CrossFadeState.showSecond
                      : CrossFadeState.showFirst,
                  firstChild: const SizedBox.shrink(),
                  secondChild: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Divider(height: 16),
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            _InsightStatTile(
                              label: 'Tổng thời gian xem',
                              value: insights.formattedWatchTime,
                              accent: primary,
                              surface: colors.surfaceElevated,
                            ),
                            _InsightStatTile(
                              label: 'Hoàn thành',
                              value:
                                  '${insights.completedCount}/${insights.totalWatchedItems} (${insights.completionRatePercent}%)',
                              accent: primary,
                              surface: colors.surfaceElevated,
                            ),
                            _InsightStatTile(
                              label: 'Chuỗi ngày xem',
                              value:
                                  '${insights.viewingStreakDays} ngày · ${insights.activeDaysLast7}/7 ngày qua',
                              accent: primary,
                              surface: colors.surfaceElevated,
                            ),
                            _InsightStatTile(
                              label: 'Phân bổ đã lưu',
                              value:
                                  '${insights.movieWatchlistCount} phim lẻ · ${insights.seriesWatchlistCount} phim bộ · ${insights.collectionsCount} bộ sưu tập',
                              accent: primary,
                              surface: colors.surfaceElevated,
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: colors.surfaceElevated,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: scheme.outlineVariant),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Hoạt động 7 ngày gần đây',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 10),
                              SizedBox(
                                height: 72,
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    for (final day in insights.dailyCountsLast7)
                                      Expanded(
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 4,
                                          ),
                                          child: Tooltip(
                                            message: day.isToday
                                                ? 'Hôm nay (${day.label}): ${day.count} lượt xem'
                                                : '${day.label}: ${day.count} lượt xem',
                                            child: Column(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.end,
                                              children: [
                                                if (day.count > 0) ...[
                                                  Text(
                                                    '${day.count}',
                                                    maxLines: 1,
                                                    style: AppTheme
                                                        .tabularFigures
                                                        .copyWith(
                                                      fontSize: 10,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: day.isToday
                                                          ? primary
                                                          : scheme
                                                              .onSurfaceVariant,
                                                    ),
                                                  ),
                                                  const SizedBox(height: 2),
                                                ],
                                                Container(
                                                  height: day.count == 0
                                                      ? 4
                                                      : (6 +
                                                              (day.count /
                                                                      maxDaily) *
                                                                  24)
                                                          .clamp(6.0, 30.0),
                                                  decoration: BoxDecoration(
                                                    color: day.count > 0
                                                        ? primary.withValues(
                                                            alpha: day.isToday
                                                                ? 1.0
                                                                : 0.7,
                                                          )
                                                        : scheme.outlineVariant
                                                            .withValues(
                                                            alpha: 0.45,
                                                          ),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                      4,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(height: 6),
                                                Text(
                                                  day.label,
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: day.isToday
                                                        ? FontWeight.w700
                                                        : FontWeight.w500,
                                                    color: day.isToday
                                                        ? primary
                                                        : scheme
                                                            .onSurfaceVariant,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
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
        ),
      ),
    );
  }
}

class _InsightStatTile extends StatelessWidget {
  const _InsightStatTile({
    required this.label,
    required this.value,
    required this.accent,
    required this.surface,
  });

  final String label;
  final String value;
  final Color accent;
  final Color surface;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(minWidth: 180),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: AppTheme.tabularFigures.copyWith(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: accent,
            ),
          ),
        ],
      ),
    );
  }
}
