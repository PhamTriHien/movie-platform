part of 'title_detail_screen.dart';

class _MetadataSection extends StatefulWidget {
  const _MetadataSection({
    required this.detail,
    required this.onSearchRoute,
    required this.onOpenPerson,
    this.showReminderButton = false,
    this.hasReminder = false,
    this.isUpdatingReminder = false,
    this.onToggleReminder,
  });

  final TitleDetail detail;
  final ValueChanged<String> onSearchRoute;
  final ValueChanged<String> onOpenPerson;
  final bool showReminderButton;
  final bool hasReminder;
  final bool isUpdatingReminder;
  final VoidCallback? onToggleReminder;

  @override
  State<_MetadataSection> createState() => _MetadataSectionState();
}

class _MetadataSectionState extends State<_MetadataSection> {
  bool _synopsisExpanded = false;

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final detail = widget.detail;
    final onSearchRoute = widget.onSearchRoute;

    final isSingleMovie =
        detail.type == TitleType.movie && detail.allEpisodes.length <= 1;
    final episodeProgress = _formatEpisodeProgressLabel(detail);

    final releasePeriod = detail.formattedReleasePeriod;
    final releaseDateFull = detail.formattedReleaseDateFull;
    final synopsis = detail.synopsis?.trim();
    final isLongSynopsis = synopsis != null && synopsis.length > 280;

    final countryDisplay = detail.countries.isNotEmpty
        ? detail.countries
            .map((c) => c.name.trim())
            .where((n) => n.isNotEmpty)
            .join(', ')
        : detail.countryName?.trim();

    final detailRows = <(String, String)>[
      if (detail.originalTitle != null &&
          detail.originalTitle!.trim().isNotEmpty)
        ('Tên gốc', detail.originalTitle!.trim()),
      if (detail.alternativeNames.any((n) => n.trim().isNotEmpty))
        (
          'Tên khác',
          detail.alternativeNames
              .map((n) => n.trim())
              .where((n) => n.isNotEmpty)
              .join(', '),
        ),
      if (detail.statusLabel != null && detail.statusLabel!.trim().isNotEmpty)
        ('Trạng thái', detail.statusLabel!.trim()),
      if (releaseDateFull != null && releaseDateFull.trim().isNotEmpty)
        ('Công chiếu / Phát hành', releaseDateFull.trim()),
      if (detail.durationText != null &&
          detail.durationText!.trim().isNotEmpty)
        ('Thời lượng', detail.durationText!.trim()),
      if (!isSingleMovie &&
          episodeProgress != null &&
          episodeProgress.trim().isNotEmpty)
        ('Số tập', episodeProgress.trim()),
      if (countryDisplay != null && countryDisplay.isNotEmpty)
        ('Quốc gia', countryDisplay),
      if (detail.lang != null && detail.lang!.trim().isNotEmpty)
        ('Ngôn ngữ', detail.lang!.trim()),
      if (detail.quality != null && detail.quality!.trim().isNotEmpty)
        ('Chất lượng', detail.quality!.trim()),
      if (detail.ageRating != null && detail.ageRating!.trim().isNotEmpty)
        ('Độ tuổi', detail.ageRating!.trim()),
      if (detail.awards != null && detail.awards!.trim().isNotEmpty)
        ('Giải thưởng', detail.awards!.trim()),
      if (detail.showtimes != null && detail.showtimes!.trim().isNotEmpty)
        ('Lịch chiếu', detail.showtimes!.trim()),
      if (detail.notify != null && detail.notify!.trim().isNotEmpty)
        ('Thông báo', detail.notify!.trim()),
    ];

    final ratingLabel = (detail.rating != null && detail.rating! > 0)
        ? (detail.voteCount != null && detail.voteCount! > 0
            ? '${detail.rating!.toStringAsFixed(1)} (${_formatVotesCompact(detail.voteCount!)})'
            : detail.rating!.toStringAsFixed(1))
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (detail.isUpcoming) ...[
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: themeColors.surfaceElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: colorScheme.primary.withValues(alpha: 0.55),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.event_available_rounded,
                  color: colorScheme.primary,
                  size: 24,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Phim sắp công chiếu',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          color: colorScheme.primary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'Công chiếu dự kiến: ${releaseDateFull ?? releasePeriod ?? 'Đang cập nhật lịch chiếu'}',
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      if (widget.showReminderButton &&
                          widget.onToggleReminder != null) ...[
                        const SizedBox(height: 10),
                        FilledButton.tonalIcon(
                          onPressed: widget.isUpdatingReminder
                              ? null
                              : widget.onToggleReminder,
                          icon: Icon(
                            widget.hasReminder
                                ? Icons.notifications_active
                                : Icons.notifications_none_outlined,
                            size: 18,
                          ),
                          label: Text(
                            widget.hasReminder
                                ? 'Đã bật nhắc lịch'
                                : 'Nhắc lịch công chiếu',
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
        Text(
          detail.title,
          style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w800,
                color: AppTheme.textPrimary,
              ),
        ),
        if (detail.originalTitle != null &&
            detail.originalTitle!.trim().isNotEmpty &&
            detail.originalTitle!.trim().toLowerCase() !=
                detail.title.trim().toLowerCase()) ...[
          const SizedBox(height: 4),
          Text(
            detail.originalTitle!,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: AppTheme.textSecondary,
                ),
          ),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (ratingLabel != null)
              Chip(
                avatar: Icon(
                  Icons.star_rounded,
                  size: 16,
                  color: colorScheme.primary,
                ),
                label: Text(ratingLabel),
              ),
            ActionChip(
              label: Text(
                detail.type == TitleType.series ? 'Phim bộ' : 'Phim lẻ',
              ),
              onPressed: () => onSearchRoute(
                '/search?type=${detail.type == TitleType.series ? 'series' : 'movie'}',
              ),
            ),
            if (detail.statusLabel != null &&
                detail.statusLabel!.trim().isNotEmpty)
              Chip(label: Text(detail.statusLabel!.trim())),
            if (detail.quality != null && detail.quality!.isNotEmpty)
              Chip(label: Text(detail.quality!)),
            if (detail.lang != null && detail.lang!.isNotEmpty)
              Chip(label: Text(detail.lang!)),
            if (detail.durationText != null &&
                detail.durationText!.trim().isNotEmpty)
              Chip(label: Text(detail.durationText!.trim())),
            if (episodeProgress != null && episodeProgress.isNotEmpty)
              Chip(label: Text(episodeProgress)),
            if (releasePeriod != null && releasePeriod.isNotEmpty)
              Chip(label: Text(releasePeriod)),
            if (detail.countries.isNotEmpty)
              for (final c in detail.countries)
                ActionChip(
                  label: Text(c.name),
                  onPressed: () => onSearchRoute(
                    '/search?country=${Uri.encodeQueryComponent(c.slug)}',
                  ),
                )
            else if (detail.countryName != null &&
                detail.countryName!.isNotEmpty)
              ActionChip(
                label: Text(detail.countryName!),
                onPressed: detail.countryCode != null &&
                        detail.countryCode!.isNotEmpty
                    ? () => onSearchRoute(
                          '/search?country=${Uri.encodeQueryComponent(detail.countryCode!)}',
                        )
                    : null,
              ),
            if (detail.ageRating != null && detail.ageRating!.isNotEmpty)
              Chip(label: Text(detail.ageRating!)),
            for (final genre in detail.genres)
              ActionChip(
                label: Text(genre.name),
                onPressed: () => onSearchRoute(
                  '/search?genre=${Uri.encodeQueryComponent(genre.slug)}',
                ),
              ),
          ],
        ),
        const SizedBox(height: 18),
        const Text(
          'Nội dung phim',
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontSize: 15,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        if (synopsis != null && synopsis.isNotEmpty) ...[
          AnimatedSize(
            duration: AppMotion.duration(context, AppMotion.medium),
            curve: AppMotion.easeOut,
            alignment: Alignment.topLeft,
            child: Text(
              synopsis,
              maxLines: (!isLongSynopsis || _synopsisExpanded) ? null : 4,
              overflow: (!isLongSynopsis || _synopsisExpanded)
                  ? TextOverflow.visible
                  : TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: AppTheme.textPrimary.withValues(alpha: 0.9),
                    height: 1.6,
                  ),
            ),
          ),
          if (isLongSynopsis)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () =>
                    setState(() => _synopsisExpanded = !_synopsisExpanded),
                child: Text(_synopsisExpanded ? 'Thu gọn' : 'Xem thêm'),
              ),
            ),
        ] else
          Text(
            'Nội dung mô tả phim đang được cập nhật.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: AppTheme.textSecondary,
                  height: 1.6,
                ),
          ),
        if (detailRows.isNotEmpty) ...[
          const SizedBox(height: 16),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: themeColors.surfaceElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Thông tin chi tiết',
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final isTwoCol = constraints.maxWidth >= 520;
                    final colWidth = isTwoCol
                        ? (constraints.maxWidth - 20) / 2
                        : constraints.maxWidth;
                    return Wrap(
                      spacing: 20,
                      runSpacing: 12,
                      children: [
                        for (final entry in detailRows)
                          SizedBox(
                            width: colWidth,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  entry.$1,
                                  style: const TextStyle(
                                    color: AppTheme.textSecondary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  entry.$2,
                                  style: const TextStyle(
                                    color: AppTheme.textPrimary,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ],
        if (detail.directors.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Text(
            'Đạo diễn',
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final director in detail.directors)
                ActionChip(
                  label: Text(director),
                  onPressed: () => widget.onOpenPerson(director),
                ),
            ],
          ),
        ],
        if (detail.writers.isNotEmpty) ...[
          const SizedBox(height: 12),
          const Text(
            'Biên kịch',
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final writer in detail.writers)
                ActionChip(
                  label: Text(writer),
                  onPressed: () => widget.onOpenPerson(writer),
                ),
            ],
          ),
        ],
        if (detail.actors.isNotEmpty) ...[
          const SizedBox(height: 12),
          const Text(
            'Diễn viên',
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final actor in detail.actors)
                ActionChip(
                  label: Text(actor),
                  onPressed: () => widget.onOpenPerson(actor),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

String? _formatEpisodeProgressLabel(TitleDetail detail) {
  final current = detail.episodeCurrent?.trim();
  final total = detail.episodeTotal?.trim();
  final isSingleMovie =
      detail.type == TitleType.movie && detail.allEpisodes.length <= 1;

  if (isSingleMovie) {
    if (current != null && current.isNotEmpty && current != '1') {
      return current;
    }
    return detail.allEpisodes.isNotEmpty ? 'Full' : null;
  }

  final hasCurrent = current != null && current.isNotEmpty;
  final hasTotal = total != null && total.isNotEmpty;
  if (hasCurrent && hasTotal) {
    if (current.contains('/')) {
      return current;
    }
    return '$current / $total';
  }
  if (hasCurrent) return current;
  if (hasTotal) return '$total tập';
  return null;
}

String _formatVotesCompact(int votes) {
  if (votes >= 1000000) {
    return '${(votes / 1000000).toStringAsFixed(1)}M';
  }
  if (votes >= 1000) {
    return '${(votes / 1000).toStringAsFixed(1)}K';
  }
  return '$votes';
}
