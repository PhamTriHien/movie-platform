part of 'home_screen.dart';

class _SurpriseMeSheet extends StatefulWidget {
  const _SurpriseMeSheet({
    required this.apiBaseUrl,
    required this.pickRandomTitle,
    required this.onSelectTitle,
  });

  final String apiBaseUrl;
  final Future<RandomTitleResponse> Function({
    String? mood,
    List<String> excludeSlugs,
  }) pickRandomTitle;
  final void Function(TitleSummary title, {required bool watchNow})
      onSelectTitle;

  @override
  State<_SurpriseMeSheet> createState() => _SurpriseMeSheetState();
}

class _SurpriseMeSheetState extends State<_SurpriseMeSheet> {
  static const List<({String? key, String label})> _moodOptions = [
    (key: null, label: 'Ngẫu nhiên'),
    (key: 'hanh-dong', label: 'Hành động'),
    (key: 'hai-huoc', label: 'Hài hước'),
    (key: 'lang-man', label: 'Lãng mạn'),
    (key: 'chua-lanh', label: 'Chữa lành'),
    (key: 'hack-nao', label: 'Hack não'),
    (key: 'gia-dinh', label: 'Gia đình'),
    (key: 'hoat-hinh', label: 'Hoạt hình'),
  ];

  String? _selectedMood;
  final List<String> _seenSlugs = <String>[];
  TitleSummary? _pickedTitle;
  bool _isLoading = true;
  String? _errorMessage;
  int _requestEpoch = 0;

  @override
  void initState() {
    super.initState();
    _pickNext();
  }

  Future<void> _pickNext({bool resetHistory = false}) async {
    final epoch = ++_requestEpoch;
    if (resetHistory) {
      _seenSlugs.clear();
    }
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      var res = await widget.pickRandomTitle(
        mood: _selectedMood,
        excludeSlugs: List<String>.unmodifiable(_seenSlugs),
      );
      if (!mounted || epoch != _requestEpoch) return;

      if (res.item == null && _seenSlugs.isNotEmpty) {
        final keepLast = _pickedTitle?.slug;
        _seenSlugs.clear();
        if (keepLast != null && keepLast.isNotEmpty) {
          _seenSlugs.add(keepLast);
        }
        res = await widget.pickRandomTitle(
          mood: _selectedMood,
          excludeSlugs: List<String>.unmodifiable(_seenSlugs),
        );
        if (!mounted || epoch != _requestEpoch) return;
      }

      final nextItem = res.item;
      if (nextItem != null && !_seenSlugs.contains(nextItem.slug)) {
        _seenSlugs.add(nextItem.slug);
        if (_seenSlugs.length > 40) {
          _seenSlugs.removeAt(0);
        }
      }
      setState(() {
        _pickedTitle = nextItem;
        _isLoading = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted || epoch != _requestEpoch) return;
      setState(() {
        _isLoading = false;
        _errorMessage = formatUserError(e);
      });
    }
  }

  void _selectMood(String? moodKey) {
    if (_selectedMood == moodKey && _pickedTitle != null && !_isLoading) {
      return;
    }
    setState(() => _selectedMood = moodKey);
    _pickNext(resetHistory: true);
  }

  Widget _buildPickedCard(BuildContext context, TitleSummary item) {
    final themeColors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final posterUrl = resolveDisplayImageUrl(
      item.posterUrl ?? item.backdropUrl,
      apiBaseUrl: widget.apiBaseUrl,
      maxWidth: kIsWeb ? 240 : null,
      maxHeight: kIsWeb ? 340 : null,
      fit: kIsWeb ? 'cover' : null,
    );
    final isLandscape = item.isLandscapePoster;
    final synopsis = item.synopsis?.trim();

    return TvFocusable(
      borderRadius: BorderRadius.circular(14),
      focusBorderColor: colorScheme.primary,
      semanticLabel: item.title,
      onTap: () => widget.onSelectTitle(item, watchNow: false),
      builder: (_, _, isHovered) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: themeColors.surfaceElevated,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isHovered
                ? colorScheme.primary.withValues(alpha: 0.6)
                : AppTheme.borderHighlight,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: isLandscape ? 132 : 96,
                height: isLandscape ? 78 : 142,
                child: posterUrl == null
                    ? ColoredBox(
                        color: themeColors.surface,
                        child: const Icon(
                          Icons.movie_outlined,
                          color: AppTheme.textSecondary,
                        ),
                      )
                    : FadeInNetworkImage(
                        url: posterUrl,
                        fit: BoxFit.cover,
                        cacheWidth: kIsWeb ? null : 260,
                        filterQuality: FilterQuality.low,
                        placeholderColor: themeColors.surface,
                        errorBuilder: (_, _, _) => ColoredBox(
                          color: themeColors.surface,
                          child: const Icon(
                            Icons.movie_outlined,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ),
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
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (item.releaseYear != null)
                        Text(
                          '${item.releaseYear}',
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      if (item.rating != null && item.rating! > 0)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.star_rounded,
                              size: 15,
                              color: colorScheme.primary,
                            ),
                            const SizedBox(width: 2),
                            Text(
                              item.rating!.toStringAsFixed(1),
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: colorScheme.primary,
                              ),
                            ),
                          ],
                        ),
                      if (item.quality != null && item.quality!.isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: colorScheme.primary.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            item.quality!,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: colorScheme.primary,
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (item.genres.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      item.genres
                          .take(3)
                          .map((g) => g.name)
                          .where((n) => n.isNotEmpty)
                          .join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                  if (synopsis != null && synopsis.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      synopsis,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        height: 1.35,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final picked = _pickedTitle;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 22),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.casino_outlined,
                color: colorScheme.primary,
                size: 22,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Xem ngẫu nhiên',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
              ),
              IconButton(
                tooltip: 'Đóng',
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final mood in _moodOptions)
                ChoiceChip(
                  label: Text(mood.label),
                  selected: _selectedMood == mood.key,
                  onSelected: (_) => _selectMood(mood.key),
                ),
            ],
          ),
          const SizedBox(height: 16),
          if (_isLoading)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: themeColors.surfaceElevated,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppTheme.borderSubtle),
              ),
              child: const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SkeletonBox(width: 96, height: 140),
                  SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SkeletonBox(width: 180, height: 18),
                        SizedBox(height: 10),
                        SkeletonBox(width: 110, height: 14),
                        SizedBox(height: 12),
                        SkeletonBox(width: double.infinity, height: 12),
                        SizedBox(height: 6),
                        SkeletonBox(width: 160, height: 12),
                      ],
                    ),
                  ),
                ],
              ),
            )
          else if (_errorMessage != null)
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: themeColors.surfaceElevated,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppTheme.borderSubtle),
              ),
              child: Column(
                children: [
                  Text(
                    _errorMessage!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppTheme.textSecondary),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.tonal(
                    onPressed: _pickNext,
                    child: const Text('Thử lại'),
                  ),
                ],
              ),
            )
          else if (picked == null)
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: themeColors.surfaceElevated,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppTheme.borderSubtle),
              ),
              child: const Text(
                'Không tìm thấy phim phù hợp. Hãy thử chọn tâm trạng khác.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppTheme.textSecondary),
              ),
            )
          else
            _buildPickedCard(context, picked),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _isLoading ? null : () => _pickNext(),
                  icon: const Icon(Icons.shuffle_rounded, size: 18),
                  label: const Text('Đổi phim khác'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: (_isLoading || picked == null)
                      ? null
                      : () => widget.onSelectTitle(picked, watchNow: true),
                  icon: const Icon(Icons.play_arrow_rounded, size: 20),
                  label: const Text('Xem ngay'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
