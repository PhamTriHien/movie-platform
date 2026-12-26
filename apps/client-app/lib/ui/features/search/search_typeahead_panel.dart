part of 'search_screen.dart';

class _TypeaheadDropdown extends StatelessWidget {
  const _TypeaheadDropdown({
    required this.viewModel,
    required this.firstSuggestionFocusNode,
    required this.onSelectTerm,
  });

  final SearchViewModel viewModel;
  final FocusNode firstSuggestionFocusNode;
  final ValueChanged<String> onSelectTerm;

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;

    return ValueListenableBuilder<List<String>>(
      valueListenable: viewModel.suggestionsNotifier,
      builder: (context, suggestions, _) {
        if (suggestions.isEmpty || viewModel.query.trim().isEmpty) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: themeColors.surfaceElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.borderHighlight),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < suggestions.length; i++) ...[
                    if (i > 0)
                      const Divider(height: 1, color: AppTheme.borderSubtle),
                    TvFocusable(
                      focusNode: i == 0 ? firstSuggestionFocusNode : null,
                      borderRadius: BorderRadius.circular(8),
                      focusBorderWidth: 2.0,
                      focusBorderColor: colorScheme.primary,
                      scaleOnPress: 1.0,
                      semanticLabel: suggestions[i],
                      onTap: () => onSelectTerm(suggestions[i]),
                      builder: (context, isFocused, isHovered) => ColoredBox(
                        color: isFocused
                            ? colorScheme.primary.withValues(alpha: 0.14)
                            : (isHovered
                                ? Colors.white.withValues(alpha: 0.06)
                                : Colors.transparent),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 11,
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.search,
                                size: 18,
                                color: AppTheme.textSecondary,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  suggestions[i],
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 14,
                                    color: AppTheme.textPrimary,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              const Icon(
                                Icons.north_west_rounded,
                                size: 16,
                                color: AppTheme.textSecondary,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _TrendingSection extends StatelessWidget {
  const _TrendingSection({
    required this.viewModel,
    required this.onSelectTerm,
  });

  final SearchViewModel viewModel;
  final ValueChanged<String> onSelectTerm;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return ListenableBuilder(
      listenable: Listenable.merge([
        viewModel.suggestionsNotifier,
        viewModel,
      ]),
      builder: (context, _) {
        final trending = viewModel.trending;
        if (viewModel.query.trim().isNotEmpty ||
            viewModel.suggestions.isNotEmpty ||
            trending.isEmpty) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Tìm kiếm phổ biến',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final term in trending)
                    ActionChip(
                      avatar: Icon(
                        Icons.trending_up_rounded,
                        size: 16,
                        color: colorScheme.primary,
                      ),
                      label: Text(term),
                      onPressed: () => onSelectTerm(term),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DidYouMeanBanner extends StatelessWidget {
  const _DidYouMeanBanner({
    required this.viewModel,
    required this.onSelectTerm,
  });

  final SearchViewModel viewModel;
  final ValueChanged<String> onSelectTerm;

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;

    return ListenableBuilder(
      listenable: Listenable.merge([
        viewModel.didYouMeanNotifier,
        viewModel,
      ]),
      builder: (context, _) {
        final suggestion = viewModel.didYouMean;
        final query = viewModel.query.trim();
        if (viewModel.isLoading ||
            suggestion == null ||
            query.isEmpty ||
            viewModel.results.length >= 3 ||
            suggestion.toLowerCase() == query.toLowerCase()) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(top: 10),
          child: TvFocusable(
            borderRadius: BorderRadius.circular(10),
            focusBorderColor: colorScheme.primary,
            semanticLabel: 'Có phải bạn muốn tìm $suggestion',
            onTap: () => onSelectTerm(suggestion),
            builder: (context, isFocused, isHovered) => DecoratedBox(
              decoration: BoxDecoration(
                color: isHovered
                    ? themeColors.surfaceElevated.withValues(alpha: 0.9)
                    : themeColors.surfaceElevated,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: colorScheme.primary.withValues(
                    alpha: isHovered || isFocused ? 0.8 : 0.45,
                  ),
                ),
              ),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  children: [
                    Icon(
                      Icons.search_rounded,
                      size: 18,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text.rich(
                        TextSpan(
                          text: 'Có phải bạn muốn tìm: ',
                          style: const TextStyle(
                            fontSize: 13,
                            color: AppTheme.textSecondary,
                          ),
                          children: [
                            TextSpan(
                              text: suggestion,
                              style: TextStyle(
                                color: colorScheme.primary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const TextSpan(text: '?'),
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
      },
    );
  }
}
