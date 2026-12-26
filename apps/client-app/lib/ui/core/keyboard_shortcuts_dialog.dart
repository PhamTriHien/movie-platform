import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_motion.dart';
import 'app_theme.dart';

class QuestionMarkShortcutActivator extends ShortcutActivator {
  const QuestionMarkShortcutActivator({this.ignoreWhenEditingText = true});

  final bool ignoreWhenEditingText;

  static bool isEditableTextFocused() {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    if (focusContext.widget is EditableText) return true;
    return focusContext.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) {
    if (event is! KeyDownEvent) return false;
    if (state.isControlPressed || state.isMetaPressed || state.isAltPressed) {
      return false;
    }
    if (ignoreWhenEditingText && isEditableTextFocused()) {
      return false;
    }
    if (event.logicalKey == LogicalKeyboardKey.question) {
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.slash && state.isShiftPressed) {
      return true;
    }
    return event.character == '?';
  }

  @override
  Iterable<LogicalKeyboardKey>? get triggers => null;

  @override
  String debugDescribeKeys() => '?';
}

Future<void> showKeyboardShortcutsDialog(BuildContext context) {
  return showAppDialog<void>(
    context: context,
    barrierLabel: 'Đóng bảng phím tắt',
    builder: (_) => const _KeyboardShortcutsDialog(),
  );
}

class _ShortcutItem {
  const _ShortcutItem({
    required this.keys,
    required this.description,
  });

  final List<String> keys;
  final String description;
}

class _ShortcutSection {
  const _ShortcutSection({
    required this.title,
    required this.icon,
    required this.items,
  });

  final String title;
  final IconData icon;
  final List<_ShortcutItem> items;
}

const _navigationSection = _ShortcutSection(
  title: 'Điều hướng nhanh',
  icon: Icons.explore_outlined,
  items: [
    _ShortcutItem(keys: ['Ctrl+K', 'Cmd+K'], description: 'Bảng lệnh nhanh'),
    _ShortcutItem(keys: ['?', 'Ctrl+/'], description: 'Bảng phím tắt'),
    _ShortcutItem(
      keys: ['Esc'],
      description: 'Đóng hộp thoại / Thoát toàn màn hình',
    ),
  ],
);

const _playerSection = _ShortcutSection(
  title: 'Trình phát phim',
  icon: Icons.movie_outlined,
  items: [
    _ShortcutItem(keys: ['Space', 'K'], description: 'Phát / Tạm dừng'),
    _ShortcutItem(keys: ['← / →', 'J / L'], description: 'Tua 10s'),
    _ShortcutItem(keys: ['↑ / ↓'], description: 'Âm lượng'),
    _ShortcutItem(keys: ['M'], description: 'Tắt tiếng'),
    _ShortcutItem(keys: ['F'], description: 'Toàn màn hình'),
    _ShortcutItem(keys: ['P'], description: 'Hình trong hình'),
    _ShortcutItem(keys: ['I / O'], description: 'Vòng lặp A-B'),
    _ShortcutItem(keys: [', / .'], description: 'Từng khung hình'),
    _ShortcutItem(keys: ['[ / ]'], description: 'Lệch phụ đề'),
  ],
);

const _shortsSection = _ShortcutSection(
  title: 'Phim ngắn (Shorts)',
  icon: Icons.play_circle_outline_rounded,
  items: [
    _ShortcutItem(keys: ['↑ / ↓'], description: 'Chuyển video'),
    _ShortcutItem(keys: ['← / →'], description: 'Tua 5s'),
    _ShortcutItem(keys: ['M'], description: 'Tắt / bật tiếng'),
    _ShortcutItem(keys: ['L'], description: 'Thích'),
    _ShortcutItem(keys: ['C'], description: 'Bình luận'),
    _ShortcutItem(keys: ['S', 'B'], description: 'Lưu danh sách'),
    _ShortcutItem(keys: ['E'], description: 'Danh sách tập'),
    _ShortcutItem(keys: ['V'], description: 'Vietsub AI'),
    _ShortcutItem(keys: ['H'], description: 'Ẩn giao diện'),
  ],
);

const _tvRemoteSection = _ShortcutSection(
  title: 'Android TV Remote',
  icon: Icons.settings_remote_rounded,
  items: [
    _ShortcutItem(keys: ['D-Pad'], description: 'Di chuyển / Tua xem trước'),
    _ShortcutItem(keys: ['OK / Enter'], description: 'Chọn / Phát'),
    _ShortcutItem(keys: ['Back'], description: 'Quay lại / Thoát chế độ sạch'),
  ],
);

class _KeyboardShortcutsDialog extends StatelessWidget {
  const _KeyboardShortcutsDialog();

  void _close(BuildContext context) {
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () => _close(context),
        const SingleActivator(LogicalKeyboardKey.slash, control: true): () =>
            _close(context),
        const SingleActivator(LogicalKeyboardKey.slash, meta: true): () =>
            _close(context),
        const QuestionMarkShortcutActivator(ignoreWhenEditingText: false): () =>
            _close(context),
      },
      child: FocusScope(
        autofocus: true,
        child: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 740,
                  maxHeight: 620,
                ),
                child: Material(
                  color: colors.surface,
                  elevation: 20,
                  shadowColor: Colors.black.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(16),
                  clipBehavior: Clip.antiAlias,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: colorScheme.primary.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 14, 12, 12),
                          child: Row(
                            children: [
                              Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: colorScheme.primary
                                      .withValues(alpha: 0.16),
                                  borderRadius: BorderRadius.circular(9),
                                ),
                                child: Icon(
                                  Icons.keyboard_rounded,
                                  size: 20,
                                  color: colorScheme.primary,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  'Bảng phím tắt',
                                  style: textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              InkWell(
                                borderRadius: BorderRadius.circular(6),
                                onTap: () => _close(context),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colors.surfaceElevated,
                                    borderRadius: BorderRadius.circular(6),
                                    border:
                                        Border.all(color: colorScheme.outline),
                                  ),
                                  child: Text(
                                    'ESC',
                                    style: textTheme.labelSmall?.copyWith(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              IconButton(
                                tooltip: 'Đóng',
                                visualDensity: VisualDensity.compact,
                                onPressed: () => _close(context),
                                icon: const Icon(Icons.close_rounded),
                              ),
                            ],
                          ),
                        ),
                        Divider(height: 1, color: colorScheme.outline),
                        Flexible(
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final useTwoColumns = constraints.maxWidth >= 560;
                              return SingleChildScrollView(
                                padding: const EdgeInsets.all(18),
                                child: useTwoColumns
                                    ? Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                _buildSectionCard(
                                                  _navigationSection,
                                                  colors: colors,
                                                  colorScheme: colorScheme,
                                                  textTheme: textTheme,
                                                ),
                                                const SizedBox(height: 14),
                                                _buildSectionCard(
                                                  _shortsSection,
                                                  colors: colors,
                                                  colorScheme: colorScheme,
                                                  textTheme: textTheme,
                                                ),
                                              ],
                                            ),
                                          ),
                                          const SizedBox(width: 14),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                _buildSectionCard(
                                                  _playerSection,
                                                  colors: colors,
                                                  colorScheme: colorScheme,
                                                  textTheme: textTheme,
                                                ),
                                                const SizedBox(height: 14),
                                                _buildSectionCard(
                                                  _tvRemoteSection,
                                                  colors: colors,
                                                  colorScheme: colorScheme,
                                                  textTheme: textTheme,
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      )
                                    : Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          _buildSectionCard(
                                            _navigationSection,
                                            colors: colors,
                                            colorScheme: colorScheme,
                                            textTheme: textTheme,
                                          ),
                                          const SizedBox(height: 12),
                                          _buildSectionCard(
                                            _playerSection,
                                            colors: colors,
                                            colorScheme: colorScheme,
                                            textTheme: textTheme,
                                          ),
                                          const SizedBox(height: 12),
                                          _buildSectionCard(
                                            _shortsSection,
                                            colors: colors,
                                            colorScheme: colorScheme,
                                            textTheme: textTheme,
                                          ),
                                          const SizedBox(height: 12),
                                          _buildSectionCard(
                                            _tvRemoteSection,
                                            colors: colors,
                                            colorScheme: colorScheme,
                                            textTheme: textTheme,
                                          ),
                                        ],
                                      ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSectionCard(
    _ShortcutSection section, {
    required AppThemeColors colors,
    required ColorScheme colorScheme,
    required TextTheme textTheme,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      decoration: BoxDecoration(
        color: colors.surfaceElevated.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colorScheme.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(section.icon, size: 16, color: colorScheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  section.title,
                  style: textTheme.labelLarge?.copyWith(
                    color: colorScheme.onSurface,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < section.items.length; i++) ...[
            if (i > 0)
              Divider(
                height: 12,
                color: colorScheme.outline.withValues(alpha: 0.55),
              ),
            _buildShortcutRow(
              section.items[i],
              colors: colors,
              colorScheme: colorScheme,
              textTheme: textTheme,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildShortcutRow(
    _ShortcutItem item, {
    required AppThemeColors colors,
    required ColorScheme colorScheme,
    required TextTheme textTheme,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Text(
            item.description,
            style: textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurface.withValues(alpha: 0.9),
              height: 1.25,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Wrap(
          spacing: 5,
          runSpacing: 4,
          alignment: WrapAlignment.end,
          children: [
            for (final keyLabel in item.keys)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: colorScheme.outline),
                ),
                child: Text(
                  keyLabel,
                  style: textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurface,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.2,
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
