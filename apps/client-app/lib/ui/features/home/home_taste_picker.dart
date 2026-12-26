import 'package:flutter/material.dart';

import '../../../domain/models/title_models.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../core/app_theme.dart';

class HomeTasteGenreOption {
  const HomeTasteGenreOption({
    required this.slug,
    required this.label,
  });

  final String slug;
  final String label;
}

class HomeTastePicker extends StatefulWidget {
  const HomeTastePicker({
    super.key,
    required this.onSaveGenres,
    required this.onDismiss,
    this.initialGenres = const <String>[],
    this.isKidsMode = false,
    this.isSaving = false,
  });

  static const int maxSelection = 3;

  static const List<HomeTasteGenreOption> options = [
    HomeTasteGenreOption(slug: 'hanh-dong', label: 'Hành động'),
    HomeTasteGenreOption(slug: 'tinh-cam', label: 'Tình cảm'),
    HomeTasteGenreOption(slug: 'hai-huoc', label: 'Hài hước'),
    HomeTasteGenreOption(slug: 'vien-tuong', label: 'Viễn tưởng'),
    HomeTasteGenreOption(slug: 'kinh-di', label: 'Kinh dị'),
    HomeTasteGenreOption(slug: 'hoat-hinh', label: 'Hoạt hình'),
    HomeTasteGenreOption(slug: 'co-trang', label: 'Cổ trang'),
    HomeTasteGenreOption(slug: 'tam-ly', label: 'Tâm lý'),
    HomeTasteGenreOption(slug: 'phieu-luu', label: 'Phiêu lưu'),
    HomeTasteGenreOption(slug: 'tai-lieu', label: 'Tài liệu'),
  ];

  static String labelForSlug(String raw) {
    final normalized = raw.trim().toLowerCase();
    for (final option in options) {
      if (option.slug == normalized) {
        return option.label;
      }
    }
    return raw;
  }

  final ValueChanged<List<String>> onSaveGenres;
  final VoidCallback onDismiss;
  final List<String> initialGenres;
  final bool isKidsMode;
  final bool isSaving;

  @override
  State<HomeTastePicker> createState() => _HomeTastePickerState();
}

class _HomeTastePickerState extends State<HomeTastePicker> {
  final List<String> _selectedSlugs = <String>[];

  @override
  void initState() {
    super.initState();
    _seedInitialSelection();
  }

  @override
  void didUpdateWidget(covariant HomeTastePicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isKidsMode != widget.isKidsMode ||
        oldWidget.initialGenres != widget.initialGenres) {
      _seedInitialSelection();
    }
  }

  void _seedInitialSelection() {
    final availableSlugs = _availableOptions.map((o) => o.slug).toSet();
    final seeded = widget.initialGenres
        .map((g) => g.trim().toLowerCase())
        .where(availableSlugs.contains)
        .toSet()
        .take(HomeTastePicker.maxSelection);
    _selectedSlugs
      ..clear()
      ..addAll(seeded);
  }

  List<HomeTasteGenreOption> get _availableOptions {
    if (!widget.isKidsMode) return HomeTastePicker.options;
    return HomeTastePicker.options
        .where(
          (option) => isKidsSafeGenre(
            Genre(id: option.slug, slug: option.slug, name: option.label),
          ),
        )
        .toList(growable: false);
  }

  void _toggleSlug(String slug) {
    if (widget.isSaving) return;
    setState(() {
      if (_selectedSlugs.contains(slug)) {
        _selectedSlugs.remove(slug);
      } else if (_selectedSlugs.length < HomeTastePicker.maxSelection) {
        _selectedSlugs.add(slug);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final available = _availableOptions;
    final selectedCount = _selectedSlugs.length;
    final reachedLimit = selectedCount >= HomeTastePicker.maxSelection;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Container(
        decoration: BoxDecoration(
          color: colors.surfaceElevated,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: colorScheme.primary.withValues(alpha: 0.38),
          ),
        ),
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.auto_awesome_rounded,
                  size: 18,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Chọn gu phim yêu thích',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                IconButton(
                  tooltip: 'Ẩn gợi ý',
                  visualDensity: VisualDensity.compact,
                  onPressed: widget.isSaving ? null : widget.onDismiss,
                  icon: const Icon(Icons.close, size: 18),
                ),
              ],
            ),
            const Text(
              'Chọn tối đa 3 thể loại yêu thích để cá nhân hóa mục Dành cho bạn.',
              style: TextStyle(
                fontSize: 12.5,
                color: AppTheme.textSecondary,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final option in available)
                  FilterChip(
                    label: Text(option.label),
                    selected: _selectedSlugs.contains(option.slug),
                    onSelected: (widget.isSaving ||
                            (reachedLimit &&
                                !_selectedSlugs.contains(option.slug)))
                        ? null
                        : (_) => _toggleSlug(option.slug),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Text(
                  'Đã chọn $selectedCount/${HomeTastePicker.maxSelection}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: selectedCount == HomeTastePicker.maxSelection
                        ? colorScheme.primary
                        : AppTheme.textSecondary,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: widget.isSaving ? null : widget.onDismiss,
                  child: const Text('Để sau'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: (selectedCount == 0 || widget.isSaving)
                      ? null
                      : () => widget.onSaveGenres(
                            List<String>.unmodifiable(_selectedSlugs),
                          ),
                  child: widget.isSaving
                      ? SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: colorScheme.onPrimary,
                          ),
                        )
                      : const Text('Lưu gu phim'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
