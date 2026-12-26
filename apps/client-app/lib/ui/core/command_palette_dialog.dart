import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/repositories/catalog_repository.dart';
import '../../data/repositories/profile_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../domain/models/title_models.dart';
import '../../domain/models/viewer_profile.dart';
import '../app_router.dart';
import 'app_theme.dart';
import 'fade_in_network_image.dart';
import 'keyboard_shortcuts_dialog.dart';
import 'proxied_image_url.dart';
import 'tv_focus_utils.dart';
import 'user_error_formatter.dart';
import 'vi_text_matcher.dart';

Future<void> showCommandPaletteDialog({
  required BuildContext context,
  CatalogRepository? catalogRepository,
  ProfileRepository? profileRepository,
  SettingsRepository? settingsRepository,
  void Function(String route)? onNavigate,
  VoidCallback? onOpenShortcuts,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierColor: AppTheme.scrim,
    barrierLabel: 'Đóng bảng lệnh nhanh',
    useRootNavigator: true,
    transitionDuration: Duration.zero,
    pageBuilder: (dialogContext, _, _) {
      return _CommandPaletteDialog(
        hostContext: context,
        catalogRepository: catalogRepository,
        profileRepository: profileRepository ?? ProfileRepository.global,
        settingsRepository: settingsRepository,
        onNavigate: onNavigate,
        onOpenShortcuts: onOpenShortcuts,
      );
    },
  );
}

enum _PaletteSection {
  titles('Phim tìm thấy'),
  navigation('Điều hướng nhanh'),
  actions('Thao tác nhanh');

  const _PaletteSection(this.label);
  final String label;
}

class _PaletteEntry {
  const _PaletteEntry({
    required this.id,
    required this.section,
    required this.label,
    required this.onExecute,
    this.subtitle,
    this.icon,
    this.swatchColor,
    this.titleItem,
    this.keywords = const [],
  });

  final String id;
  final _PaletteSection section;
  final String label;
  final String? subtitle;
  final IconData? icon;
  final Color? swatchColor;
  final TitleSummary? titleItem;
  final List<String> keywords;
  final VoidCallback onExecute;
}

class _CommandPaletteDialog extends StatefulWidget {
  const _CommandPaletteDialog({
    required this.hostContext,
    this.catalogRepository,
    this.profileRepository,
    this.settingsRepository,
    this.onNavigate,
    this.onOpenShortcuts,
  });

  final BuildContext hostContext;
  final CatalogRepository? catalogRepository;
  final ProfileRepository? profileRepository;
  final SettingsRepository? settingsRepository;
  final void Function(String route)? onNavigate;
  final VoidCallback? onOpenShortcuts;

  @override
  State<_CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends State<_CommandPaletteDialog> {
  static const Duration _searchDebounce = Duration(milliseconds: 180);

  final TextEditingController _queryController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode(debugLabel: 'command-palette-search');
  final ScrollController _listScrollController = ScrollController();
  final Map<String, GlobalKey> _entryKeys = <String, GlobalKey>{};

  final TextEditingController _pinController = TextEditingController();
  final FocusNode _pinFocusNode = FocusNode(debugLabel: 'command-palette-pin');

  Timer? _debounceTimer;
  int _searchEpoch = 0;
  bool _isSearching = false;
  String? _searchError;
  List<TitleSummary> _titleResults = const [];
  int _selectedIndex = 0;

  bool _showingProfilePicker = false;
  ViewerProfile? _pendingPinProfile;
  bool _verifyingPin = false;
  bool _closing = false;
  String? _profileError;

  @override
  void initState() {
    super.initState();
    _queryController.addListener(_onQueryChanged);
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _queryController.removeListener(_onQueryChanged);
    _queryController.dispose();
    _searchFocusNode.dispose();
    _listScrollController.dispose();
    _pinController.dispose();
    _pinFocusNode.dispose();
    _entryKeys.clear();
    super.dispose();
  }

  bool get _isKidsMode => widget.profileRepository?.isKidsMode ?? false;

  void _onQueryChanged() {
    final raw = _queryController.text.trim();
    _debounceTimer?.cancel();
    if (raw.isEmpty) {
      _searchEpoch += 1;
      setState(() {
        _isSearching = false;
        _searchError = null;
        _titleResults = const [];
        _selectedIndex = 0;
      });
      return;
    }

    setState(() {
      _selectedIndex = 0;
      _searchError = null;
      if (widget.catalogRepository != null) {
        _isSearching = true;
      }
    });

    if (widget.catalogRepository == null) return;
    _debounceTimer = Timer(_searchDebounce, () => _runTitleSearch(raw));
  }

  Future<void> _runTitleSearch(String query) async {
    final repo = widget.catalogRepository;
    if (repo == null || !mounted) return;
    final epoch = ++_searchEpoch;
    final isKids = _isKidsMode;
    try {
      final response = await repo.searchTitles(
        query: query,
        isKids: isKids,
        limit: 8,
      );
      if (!mounted || epoch != _searchEpoch) return;
      final items = isKids
          ? response.items.where(isKidsSafeTitle).toList(growable: false)
          : response.items;
      setState(() {
        _isSearching = false;
        _searchError = null;
        _titleResults = items;
        _clampSelection();
      });
    } catch (e) {
      if (!mounted || epoch != _searchEpoch) return;
      setState(() {
        _isSearching = false;
        _searchError = formatUserError(e);
        _titleResults = const [];
        _clampSelection();
      });
    }
  }

  void _closePalette() {
    if (_closing || !mounted) return;
    _closing = true;
    Navigator.of(context).pop();
  }

  void _navigateAndClose(String route) {
    if (_closing) return;
    _closePalette();
    final customNavigate = widget.onNavigate;
    if (customNavigate != null) {
      customNavigate(route);
      return;
    }
    if (widget.hostContext.mounted) {
      navigateAppRoute(widget.hostContext, route);
    }
  }

  void _toggleOledTheme() {
    if (_closing) return;
    final repo = widget.settingsRepository;
    if (repo == null) return;
    final current = repo.current;
    final nextMode = current.themeSurfaceMode == 'oled' ? 'default' : 'oled';
    unawaited(repo.update(current.copyWith(themeSurfaceMode: nextMode)));
    _closePalette();
  }

  void _cycleAccentColor() {
    if (_closing) return;
    final repo = widget.settingsRepository;
    if (repo == null) return;
    final current = repo.current;
    final presets = AppTheme.accentPresets;
    final currentIndex = presets.indexWhere((p) => p.key == current.accentColorKey);
    final nextPreset = presets[(currentIndex + 1) % presets.length];
    unawaited(repo.update(current.copyWith(accentColorKey: nextPreset.key)));
    _closePalette();
  }

  void _openProfilePicker() {
    setState(() {
      _showingProfilePicker = true;
      _pendingPinProfile = null;
      _profileError = null;
    });
  }

  void _openKeyboardShortcuts() {
    if (_closing) return;
    _closePalette();
    final customOpenShortcuts = widget.onOpenShortcuts;
    if (customOpenShortcuts != null) {
      customOpenShortcuts();
      return;
    }
    if (widget.hostContext.mounted) {
      unawaited(showKeyboardShortcutsDialog(widget.hostContext));
    }
  }

  void _pruneEntryKeys(List<_PaletteEntry> entries) {
    final activeIds = <String>{for (final entry in entries) entry.id};
    _entryKeys.removeWhere((id, _) => !activeIds.contains(id));
  }

  bool _profileNeedsPin(ViewerProfile target) {
    final repo = widget.profileRepository;
    if (repo == null) return false;
    if (target.hasPin) return true;
    if (repo.activeProfile.isKids && !target.isKids && repo.hasKidsPin) {
      return true;
    }
    return false;
  }

  Future<void> _selectProfile(ViewerProfile target) async {
    final repo = widget.profileRepository;
    if (repo == null) return;
    if (repo.activeProfileId == target.id) {
      Navigator.of(context).pop();
      return;
    }
    if (_profileNeedsPin(target)) {
      _pinController.clear();
      setState(() {
        _pendingPinProfile = target;
        _profileError = null;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _pinFocusNode.requestFocus();
      });
      return;
    }
    try {
      await repo.switchProfile(target.id);
      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _profileError = formatUserError(e));
    }
  }

  Future<void> _submitProfilePin() async {
    final repo = widget.profileRepository;
    final target = _pendingPinProfile;
    if (repo == null || target == null || _verifyingPin) return;
    final pin = _pinController.text.trim();
    if (pin.length != 4) {
      setState(() => _profileError = 'Vui lòng nhập đủ 4 chữ số.');
      return;
    }
    setState(() {
      _verifyingPin = true;
      _profileError = null;
    });
    try {
      await repo.switchProfile(target.id, pin: pin);
      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _verifyingPin = false;
        _profileError = formatUserError(e);
      });
    }
  }

  List<_PaletteEntry> _buildEntries() {
    final query = _queryController.text.trim();
    final entries = <_PaletteEntry>[];

    if (query.isNotEmpty) {
      for (final item in _titleResults) {
        final period = item.formattedReleasePeriod;
        final typeLabel = item.type == TitleType.series ? 'Phim bộ' : 'Phim lẻ';
        final subParts = <String>[
          typeLabel,
          if (period != null && period.isNotEmpty) period,
          if (item.quality != null && item.quality!.trim().isNotEmpty)
            item.quality!.trim(),
        ];
        entries.add(
          _PaletteEntry(
            id: 'title:${item.slug}',
            section: _PaletteSection.titles,
            label: item.title,
            subtitle: subParts.join(' · '),
            titleItem: item,
            onExecute: () => _navigateAndClose(buildTitleRoute(item.slug)),
          ),
        );
      }
    }

    final navCandidates = <_PaletteEntry>[
      _PaletteEntry(
        id: 'nav:/',
        section: _PaletteSection.navigation,
        label: 'Trang chủ',
        subtitle: 'Khám phá phim nổi bật và đề xuất',
        icon: Icons.home_rounded,
        keywords: const ['home', 'kham pha', 'trang chu'],
        onExecute: () => _navigateAndClose('/'),
      ),
      _PaletteEntry(
        id: 'nav:/search',
        section: _PaletteSection.navigation,
        label: 'Tìm kiếm',
        subtitle: 'Lọc phim theo thể loại, quốc gia, năm',
        icon: Icons.search_rounded,
        keywords: const ['search', 'tim kiem', 'loc phim'],
        onExecute: () => _navigateAndClose('/search'),
      ),
      _PaletteEntry(
        id: 'nav:/shorts',
        section: _PaletteSection.navigation,
        label: 'Phim ngắn',
        subtitle: 'Xem nhanh các trích đoạn nổi bật',
        icon: Icons.play_circle_outline_rounded,
        keywords: const ['shorts', 'phim ngan', 'clip'],
        onExecute: () => _navigateAndClose('/shorts'),
      ),
      _PaletteEntry(
        id: 'nav:/schedule',
        section: _PaletteSection.navigation,
        label: 'Lịch chiếu',
        subtitle: 'Lịch phát sóng và phim sắp ra mắt',
        icon: Icons.calendar_month_rounded,
        keywords: const ['schedule', 'lich chieu', 'sap ra mat', 'cong chieu'],
        onExecute: () => _navigateAndClose('/schedule'),
      ),
      _PaletteEntry(
        id: 'nav:/library',
        section: _PaletteSection.navigation,
        label: 'Thư viện',
        subtitle: 'Tiếp tục xem, lịch sử, đã lưu và bộ sưu tập',
        icon: Icons.video_library_rounded,
        keywords: const ['library', 'thu vien', 'da luu', 'lich su'],
        onExecute: () => _navigateAndClose('/library'),
      ),
      if (!kIsWeb)
        _PaletteEntry(
          id: 'nav:/library?tab=downloads',
          section: _PaletteSection.navigation,
          label: 'Đã tải xuống',
          subtitle: 'Xem phim ngoại tuyến trên thiết bị',
          icon: Icons.download_done_rounded,
          keywords: const ['downloads', 'tai xuong', 'ngoai tuyen', 'offline'],
          onExecute: () => _navigateAndClose('/library?tab=downloads'),
        ),
      _PaletteEntry(
        id: 'nav:/account',
        section: _PaletteSection.navigation,
        label: 'Tài khoản',
        subtitle: 'Cài đặt ứng dụng, hồ sơ và đồng bộ',
        icon: Icons.person_rounded,
        keywords: const ['account', 'tai khoan', 'cai dat', 'settings'],
        onExecute: () => _navigateAndClose('/account'),
      ),
      _PaletteEntry(
        id: 'nav:/plans',
        section: _PaletteSection.navigation,
        label: 'Gói hội viên',
        subtitle: 'Nâng cấp gói xem phim không giới hạn',
        icon: Icons.workspace_premium_rounded,
        keywords: const ['plans', 'vip', 'goi hoi vien', 'goi cuoc'],
        onExecute: () => _navigateAndClose('/plans'),
      ),
      _PaletteEntry(
        id: 'nav:/notifications',
        section: _PaletteSection.navigation,
        label: 'Thông báo',
        subtitle: 'Cập nhật tập mới, phản hồi và tin hệ thống',
        icon: Icons.notifications_outlined,
        keywords: const ['notifications', 'thong bao', 'cap nhat', 'tin nhan'],
        onExecute: () => _navigateAndClose('/notifications'),
      ),
      _PaletteEntry(
        id: 'nav:/rewards',
        section: _PaletteSection.navigation,
        label: 'Nhận xu & Quà tặng',
        subtitle: 'Điểm danh, nhiệm vụ và đổi quà hội viên',
        icon: Icons.card_giftcard_rounded,
        keywords: const ['rewards', 'nhan xu', 'qua tang', 'doi thuong', 'xu'],
        onExecute: () => _navigateAndClose('/rewards'),
      ),
      _PaletteEntry(
        id: 'nav:/support',
        section: _PaletteSection.navigation,
        label: 'Hỗ trợ & Báo lỗi',
        subtitle: 'Gửi yêu cầu hỗ trợ hoặc báo sự cố phát phim',
        icon: Icons.support_agent_rounded,
        keywords: const ['support', 'ho tro', 'bao loi', 'tro giup', 'lien he'],
        onExecute: () => _navigateAndClose('/support'),
      ),
    ];

    for (final item in navCandidates) {
      if (query.isEmpty ||
          matchesViQuery(query, [item.label, item.subtitle ?? '', ...item.keywords])) {
        entries.add(item);
      }
    }

    final actionCandidates = <_PaletteEntry>[];
    final settingsRepo = widget.settingsRepository;
    if (settingsRepo != null) {
      final settings = settingsRepo.current;
      final isOled = settings.themeSurfaceMode == 'oled';
      final currentPreset =
          AppTheme.resolveAccentPreset(settings.accentColorKey);
      final currentIdx = AppTheme.accentPresets
          .indexWhere((p) => p.key == currentPreset.key);
      final nextPreset =
          AppTheme.accentPresets[(currentIdx + 1) % AppTheme.accentPresets.length];

      actionCandidates.add(
        _PaletteEntry(
          id: 'action:toggle-oled',
          section: _PaletteSection.actions,
          label: isOled ? 'Tắt nền OLED thuần đen' : 'Bật nền OLED thuần đen',
          subtitle: isOled
              ? 'Chuyển về nền tối tiêu chuẩn'
              : 'Nền đen tuyệt đối cho màn hình tương phản cao',
          icon: isOled ? Icons.dark_mode_outlined : Icons.contrast_rounded,
          keywords: const ['oled', 'nen den', 'theme', 'giao dien', 'toi'],
          onExecute: _toggleOledTheme,
        ),
      );
      actionCandidates.add(
        _PaletteEntry(
          id: 'action:cycle-accent',
          section: _PaletteSection.actions,
          label: 'Đổi màu nhấn kế tiếp (${nextPreset.label})',
          subtitle: 'Đang dùng: ${currentPreset.label}',
          icon: Icons.palette_outlined,
          swatchColor: nextPreset.primary,
          keywords: const ['mau nhan', 'accent', 'color', 'giao dien', 'mau'],
          onExecute: _cycleAccentColor,
        ),
      );
    }

    final profileRepo = widget.profileRepository;
    if (profileRepo != null && profileRepo.profiles.length > 1) {
      actionCandidates.add(
        _PaletteEntry(
          id: 'action:switch-profile',
          section: _PaletteSection.actions,
          label: 'Chuyển hồ sơ người xem',
          subtitle: 'Đang dùng: ${profileRepo.activeProfile.name}',
          icon: Icons.switch_account_rounded,
          keywords: const ['ho so', 'profile', 'nguoi xem', 'tre em', 'chuyen'],
          onExecute: _openProfilePicker,
        ),
      );
    }

    actionCandidates.add(
      _PaletteEntry(
        id: 'action:keyboard-shortcuts',
        section: _PaletteSection.actions,
        label: 'Xem bảng phím tắt',
        subtitle: 'Phím tắt điều hướng, trình phát và điều khiển TV',
        icon: Icons.keyboard_rounded,
        keywords: const ['phim tat', 'shortcuts', 'keyboard', 'ban phim'],
        onExecute: _openKeyboardShortcuts,
      ),
    );

    for (final item in actionCandidates) {
      if (query.isEmpty ||
          matchesViQuery(query, [item.label, item.subtitle ?? '', ...item.keywords])) {
        entries.add(item);
      }
    }

    return entries;
  }

  void _clampSelection([int? entryCount]) {
    final count = entryCount ?? _buildEntries().length;
    if (count == 0) {
      _selectedIndex = 0;
    } else if (_selectedIndex >= count) {
      _selectedIndex = count - 1;
    } else if (_selectedIndex < 0) {
      _selectedIndex = 0;
    }
  }

  void _moveSelection(int delta) {
    final entries = _buildEntries();
    if (entries.isEmpty) return;
    setState(() {
      _selectedIndex = (_selectedIndex + delta) % entries.length;
      if (_selectedIndex < 0) _selectedIndex += entries.length;
    });
    final selectedId = entries[_selectedIndex].id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _entryKeys[selectedId]?.currentContext;
      if (ctx != null && ctx.mounted) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.35,
          duration: Duration.zero,
        );
      }
    });
  }

  void _executeSelected() {
    if (_closing) return;
    final entries = _buildEntries();
    if (entries.isEmpty) return;
    final idx = _selectedIndex.clamp(0, entries.length - 1);
    entries[idx].onExecute();
  }

  void _handleEscape() {
    if (_closing) return;
    if (_pendingPinProfile != null) {
      setState(() {
        _pendingPinProfile = null;
        _profileError = null;
      });
      return;
    }
    if (_showingProfilePicker) {
      setState(() {
        _showingProfilePicker = false;
        _profileError = null;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocusNode.requestFocus();
      });
      return;
    }
    _closePalette();
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final mediaSize = MediaQuery.sizeOf(context);
    final topInset = mediaSize.height > 560 ? 64.0 : 20.0;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): _handleEscape,
        if (!_showingProfilePicker) ...{
          const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
              _moveSelection(1),
          const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
              _moveSelection(-1),
          const SingleActivator(LogicalKeyboardKey.enter): _executeSelected,
          const SingleActivator(LogicalKeyboardKey.numpadEnter):
              _executeSelected,
        },
      },
      child: FocusScope(
        autofocus: true,
        child: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, topInset, 16, 20),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 600,
                  maxHeight: 540,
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
                    child: _showingProfilePicker
                        ? _buildProfilePickerView(
                            context,
                            colors: colors,
                            colorScheme: colorScheme,
                            textTheme: textTheme,
                          )
                        : _buildCommandListView(
                            context,
                            colors: colors,
                            colorScheme: colorScheme,
                            textTheme: textTheme,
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

  Widget _buildCommandListView(
    BuildContext context, {
    required AppThemeColors colors,
    required ColorScheme colorScheme,
    required TextTheme textTheme,
  }) {
    final entries = _buildEntries();
    _pruneEntryKeys(entries);
    _clampSelection(entries.length);
    final hasQuery = _queryController.text.trim().isNotEmpty;

    final rows = <Widget>[];
    _PaletteSection? lastSection;
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      if (entry.section != lastSection) {
        lastSection = entry.section;
        rows.add(
          Padding(
            padding: EdgeInsets.fromLTRB(16, rows.isEmpty ? 10 : 14, 16, 6),
            child: Text(
              entry.section.label,
              style: textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w700,
                letterSpacing: 0.4,
              ),
            ),
          ),
        );
      }

      final key = _entryKeys.putIfAbsent(entry.id, () => GlobalKey());
      final isSelected = i == _selectedIndex;
      rows.add(
        _buildEntryTile(
          context,
          key: key,
          entry: entry,
          index: i,
          isSelected: isSelected,
          colors: colors,
          colorScheme: colorScheme,
          textTheme: textTheme,
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
          child: Row(
            children: [
              Icon(
                Icons.search_rounded,
                size: 22,
                color: colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TvTextFieldEscape(
                  controller: _queryController,
                  focusNode: _searchFocusNode,
                  onEscape: _handleEscape,
                  onArrowUp: () => _moveSelection(-1),
                  onArrowDown: () => _moveSelection(1),
                  builder: (context, focusNode) => TextField(
                    controller: _queryController,
                    focusNode: focusNode,
                    autofocus: true,
                    textInputAction: TextInputAction.go,
                    onSubmitted: (_) => _executeSelected(),
                    style: textTheme.bodyLarge,
                    decoration: const InputDecoration(
                      hintText: 'Tìm phim, mở trang hoặc đổi cài đặt...',
                      filled: false,
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(vertical: 8),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                  ),
                ),
              ),
              if (hasQuery)
                IconButton(
                  tooltip: 'Xóa từ khóa',
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  onPressed: () {
                    _queryController.clear();
                    _searchFocusNode.requestFocus();
                  },
                  icon: const Icon(Icons.close_rounded),
                ),
              const SizedBox(width: 4),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: _handleEscape,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: colors.surfaceElevated,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: colorScheme.outline),
                  ),
                  child: Text(
                    'ESC',
                    style: textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (_isSearching)
          LinearProgressIndicator(
            minHeight: 2,
            color: colorScheme.primary,
            backgroundColor: colors.surfaceElevated,
          )
        else
          Divider(height: 1, color: colorScheme.outline),
        Flexible(
          child: rows.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 32,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _searchError != null
                            ? Icons.cloud_off_rounded
                            : Icons.search_off_rounded,
                        size: 32,
                        color: textTheme.bodySmall?.color,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        _searchError ?? 'Không tìm thấy kết quả phù hợp.',
                        textAlign: TextAlign.center,
                        style: textTheme.bodyMedium?.copyWith(
                          color: textTheme.bodySmall?.color,
                        ),
                      ),
                    ],
                  ),
                )
              : ListView(
                  controller: _listScrollController,
                  padding: const EdgeInsets.only(bottom: 10),
                  shrinkWrap: true,
                  children: rows,
                ),
        ),
        Divider(height: 1, color: colorScheme.outline),
        Container(
          color: colors.surfaceElevated.withValues(alpha: 0.6),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              Text(
                '↑↓ Chọn  ·  Enter Mở  ·  Esc Đóng',
                style: textTheme.labelSmall,
              ),
              const Spacer(),
              if (_isKidsMode)
                Text(
                  'Chế độ Trẻ em',
                  style: textTheme.labelSmall?.copyWith(
                    color: colorScheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEntryTile(
    BuildContext context, {
    required GlobalKey key,
    required _PaletteEntry entry,
    required int index,
    required bool isSelected,
    required AppThemeColors colors,
    required ColorScheme colorScheme,
    required TextTheme textTheme,
  }) {
    final titleItem = entry.titleItem;
    return Padding(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          if (_selectedIndex != index) {
            setState(() => _selectedIndex = index);
          }
        },
        child: Material(
          color: isSelected
              ? colorScheme.primary.withValues(alpha: 0.16)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: entry.onExecute,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: isSelected
                      ? colorScheme.primary.withValues(alpha: 0.55)
                      : Colors.transparent,
                ),
              ),
              child: Row(
                children: [
                  if (titleItem != null)
                    _buildTitleThumbnail(titleItem, colors, textTheme)
                  else
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: isSelected
                            ? colorScheme.primary.withValues(alpha: 0.22)
                            : colors.surfaceElevated,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: colorScheme.outline),
                      ),
                      child: Icon(
                        entry.icon ?? Icons.bolt_rounded,
                        size: 18,
                        color: isSelected
                            ? colorScheme.primary
                            : colorScheme.onSurface.withValues(alpha: 0.8),
                      ),
                    ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: colorScheme.onSurface,
                          ),
                        ),
                        if (entry.subtitle != null &&
                            entry.subtitle!.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            entry.subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodySmall,
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (entry.swatchColor != null) ...[
                    const SizedBox(width: 8),
                    Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: entry.swatchColor,
                        shape: BoxShape.circle,
                        border: Border.all(color: colorScheme.outline),
                      ),
                    ),
                  ],
                  if (isSelected) ...[
                    const SizedBox(width: 8),
                    Icon(
                      Icons.keyboard_return_rounded,
                      size: 16,
                      color: colorScheme.primary,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTitleThumbnail(
    TitleSummary title,
    AppThemeColors colors,
    TextTheme textTheme,
  ) {
    final url = resolveDisplayImageUrl(
      title.posterUrl ?? title.backdropUrl,
      maxWidth: kIsWeb ? 96 : null,
      maxHeight: kIsWeb ? 144 : null,
      fit: kIsWeb ? 'cover' : null,
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        width: 34,
        height: 48,
        child: url != null
            ? FadeInNetworkImage(
                url: url,
                fit: BoxFit.cover,
                cacheWidth: kIsWeb ? null : 96,
                placeholderColor: colors.surfaceElevated,
                errorBuilder: (_, _, _) => ColoredBox(
                  color: colors.surfaceElevated,
                  child: Icon(
                    Icons.movie_outlined,
                    size: 18,
                    color: textTheme.bodySmall?.color,
                  ),
                ),
              )
            : ColoredBox(
                color: colors.surfaceElevated,
                child: Icon(
                  Icons.movie_outlined,
                  size: 18,
                  color: textTheme.bodySmall?.color,
                ),
              ),
      ),
    );
  }

  Widget _buildProfilePickerView(
    BuildContext context, {
    required AppThemeColors colors,
    required ColorScheme colorScheme,
    required TextTheme textTheme,
  }) {
    final repo = widget.profileRepository;
    final profiles = repo?.profiles ?? const <ViewerProfile>[];
    final pendingTarget = _pendingPinProfile;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 10, 12, 10),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Quay lại',
                onPressed: _handleEscape,
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  pendingTarget != null
                      ? 'Mở khóa hồ sơ ${pendingTarget.name}'
                      : 'Chuyển hồ sơ người xem',
                  style: textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Đóng',
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        ),
        Divider(height: 1, color: colorScheme.outline),
        if (pendingTarget != null)
          Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  pendingTarget.hasPin
                      ? 'Nhập mã PIN 4 chữ số để mở hồ sơ này'
                      : 'Nhập mã PIN phụ huynh để chuyển hồ sơ',
                  textAlign: TextAlign.center,
                  style: textTheme.bodySmall,
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: 200,
                  child: TvTextFieldEscape(
                    controller: _pinController,
                    focusNode: _pinFocusNode,
                    onEscape: _handleEscape,
                    builder: (context, focusNode) => TextField(
                      controller: _pinController,
                      focusNode: focusNode,
                      obscureText: true,
                      maxLength: 4,
                      autofocus: true,
                      textAlign: TextAlign.center,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Mã PIN',
                        counterText: '',
                      ),
                      onSubmitted: (_) => _submitProfilePin(),
                    ),
                  ),
                ),
                if (_profileError != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _profileError!,
                    textAlign: TextAlign.center,
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.error,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    TextButton(
                      onPressed: _verifyingPin ? null : _handleEscape,
                      child: const Text('Quay lại'),
                    ),
                    const SizedBox(width: 10),
                    FilledButton(
                      onPressed: _verifyingPin ? null : _submitProfilePin,
                      child: _verifyingPin
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Xác nhận'),
                    ),
                  ],
                ),
              ],
            ),
          )
        else
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              padding: const EdgeInsets.all(12),
              itemCount: profiles.length,
              separatorBuilder: (_, _) => const SizedBox(height: 6),
              itemBuilder: (context, index) {
                final profile = profiles[index];
                final isActive = repo?.activeProfileId == profile.id;
                return TvFocusable(
                  autofocus: index == 0,
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _selectProfile(profile),
                  builder: (context, isFocused, isHovered) {
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: isActive || isHovered
                            ? colors.surfaceElevated
                            : colors.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: isActive
                              ? colorScheme.primary.withValues(alpha: 0.7)
                              : colorScheme.outline,
                        ),
                      ),
                      child: Row(
                        children: [
                          CircleAvatar(
                            radius: 18,
                            backgroundColor: Color(profile.avatarColorHex),
                            child: Icon(
                              profile.isKids ? Icons.child_care : Icons.person,
                              size: 18,
                              color: Colors.black,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  profile.name,
                                  style: textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if (profile.isKids)
                                  Text(
                                    'Hồ sơ trẻ em',
                                    style: textTheme.bodySmall?.copyWith(
                                      color: colorScheme.primary,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (profile.hasPin)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: Icon(
                                Icons.lock_outline_rounded,
                                size: 16,
                                color: textTheme.bodySmall?.color,
                              ),
                            ),
                          if (isActive)
                            Icon(
                              Icons.check_circle_rounded,
                              size: 18,
                              color: colorScheme.primary,
                            ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        if (_profileError != null && pendingTarget == null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(
              _profileError!,
              textAlign: TextAlign.center,
              style: textTheme.bodySmall?.copyWith(color: colorScheme.error),
            ),
          ),
      ],
    );
  }
}
