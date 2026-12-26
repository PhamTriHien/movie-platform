import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../app_router.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/skeleton_box.dart';
import '../../core/title_card.dart';
import '../../core/user_error_formatter.dart';

enum _PersonRoleTab {
  all,
  directed,
  written,
  acted,
}

class PersonDetailScreen extends StatefulWidget {
  const PersonDetailScreen({
    super.key,
    required this.personName,
    required this.catalogRepository,
    this.profileRepository,
  });

  final String personName;
  final CatalogRepository catalogRepository;
  final ProfileRepository? profileRepository;

  @override
  State<PersonDetailScreen> createState() => _PersonDetailScreenState();
}

class _PersonDetailScreenState extends State<PersonDetailScreen> {
  PersonFilmography? _filmography;
  bool _isLoading = true;
  String? _errorMessage;
  _PersonRoleTab _selectedTab = _PersonRoleTab.all;
  int _loadEpoch = 0;
  bool _disposed = false;
  bool _lastIsKids = false;

  bool get _isKidsMode => widget.profileRepository?.isKidsMode ?? false;

  @override
  void initState() {
    super.initState();
    _lastIsKids = _isKidsMode;
    widget.profileRepository?.addListener(_onProfileChanged);
    _load();
  }

  @override
  void didUpdateWidget(covariant PersonDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profileRepository != widget.profileRepository) {
      oldWidget.profileRepository?.removeListener(_onProfileChanged);
      widget.profileRepository?.addListener(_onProfileChanged);
      _lastIsKids = _isKidsMode;
    }
    if (oldWidget.personName != widget.personName) {
      _selectedTab = _PersonRoleTab.all;
      _load();
    }
  }

  void _onProfileChanged() {
    if (_disposed) return;
    final nextIsKids = _isKidsMode;
    if (nextIsKids != _lastIsKids) {
      _lastIsKids = nextIsKids;
      _load();
    }
  }

  PersonFilmography _applyKidsFilter(PersonFilmography raw) {
    if (!_isKidsMode) return raw;
    final directed = raw.directed.where(isKidsSafeTitle).toList(growable: false);
    final written = raw.written.where(isKidsSafeTitle).toList(growable: false);
    final acted = raw.acted.where(isKidsSafeTitle).toList(growable: false);
    final items = raw.items.where(isKidsSafeTitle).toList(growable: false);
    final roles = <String>[
      if (directed.isNotEmpty) 'director',
      if (written.isNotEmpty) 'writer',
      if (acted.isNotEmpty) 'actor',
    ];
    return PersonFilmography(
      name: raw.name,
      roles: roles,
      totalTitles: items.length,
      directed: directed,
      written: written,
      acted: acted,
      items: items,
    );
  }

  Future<void> _load() async {
    final epoch = ++_loadEpoch;
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final fetched = await widget.catalogRepository.fetchPersonFilmography(
        widget.personName,
        isKids: _isKidsMode,
      );
      if (_disposed || epoch != _loadEpoch) return;
      final filtered = _applyKidsFilter(fetched);
      setState(() {
        _filmography = filtered;
        _isLoading = false;
        _errorMessage = null;
        if (_titlesForTab(_selectedTab, filtered).isEmpty) {
          _selectedTab = _PersonRoleTab.all;
        }
      });
    } catch (e) {
      if (_disposed || epoch != _loadEpoch) return;
      setState(() {
        _isLoading = false;
        _errorMessage = formatUserError(e);
      });
    }
  }

  List<TitleSummary> _titlesForTab(
    _PersonRoleTab tab,
    PersonFilmography data,
  ) {
    switch (tab) {
      case _PersonRoleTab.all:
        return data.items;
      case _PersonRoleTab.directed:
        return data.directed;
      case _PersonRoleTab.written:
        return data.written;
      case _PersonRoleTab.acted:
        return data.acted;
    }
  }

  String _roleLabel(String role) {
    switch (role.trim().toLowerCase()) {
      case 'director':
        return 'Đạo diễn';
      case 'writer':
        return 'Biên kịch';
      case 'actor':
        return 'Diễn viên';
      default:
        return role;
    }
  }

  String _initials(String name) {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList(growable: false);
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return '${parts.first.substring(0, 1)}${parts.last.substring(0, 1)}'
        .toUpperCase();
  }

  @override
  void dispose() {
    _disposed = true;
    widget.profileRepository?.removeListener(_onProfileChanged);
    super.dispose();
  }

  Widget _buildLoadingSkeleton() {
    return SkeletonPulseScope(
      key: const ValueKey('person-loading'),
      child: CustomScrollView(
        slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const SkeletonBox(
                      width: 60,
                      height: 60,
                      borderRadius: 30,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: const [
                          SkeletonBox(width: 200, height: 22),
                          SizedBox(height: 8),
                          SkeletonBox(width: 130, height: 14),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  children: const [
                    SkeletonBox(
                      width: 84,
                      height: 32,
                      borderRadius: 999,
                    ),
                    SizedBox(width: 8),
                    SkeletonBox(
                      width: 96,
                      height: 32,
                      borderRadius: 999,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
          sliver: SliverGrid(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 180,
              mainAxisSpacing: 16,
              crossAxisSpacing: 16,
              childAspectRatio: 0.54,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, _) => const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: SkeletonBox(width: double.infinity, height: double.infinity)),
                  SizedBox(height: 8),
                  SkeletonBox(width: 120, height: 14),
                  SizedBox(height: 4),
                  SkeletonBox(width: 72, height: 12),
                ],
              ),
              childCount: 8,
            ),
          ),
        ),
      ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final displayName = (_filmography?.name.isNotEmpty == true)
        ? _filmography!.name
        : widget.personName;

    final Widget body;
    if (_isLoading && _filmography == null) {
      body = _buildLoadingSkeleton();
    } else if (_errorMessage != null && _filmography == null) {
      body = Center(
        key: const ValueKey('person-error'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.error_outline,
                size: 44,
                color: AppTheme.textSecondary,
              ),
              const SizedBox(height: 12),
              Text(
                _errorMessage!,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _load,
                child: const Text('Thử lại'),
              ),
            ],
          ),
        ),
      );
    } else if (_filmography == null || _filmography!.items.isEmpty) {
      body = Center(
        key: const ValueKey('person-empty'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.person_search_outlined,
                size: 52,
                color: AppTheme.textSecondary,
              ),
              const SizedBox(height: 12),
              Text(
                'Chưa tìm thấy tác phẩm nào của "$displayName".',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppTheme.textSecondary),
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: () => context.go(
                  '/search?q=${Uri.encodeQueryComponent(displayName)}',
                ),
                icon: const Icon(Icons.search, size: 18),
                label: const Text('Tìm trong danh mục'),
              ),
            ],
          ),
        ),
      );
    } else {
      final data = _filmography!;
      final activeItems = _titlesForTab(_selectedTab, data);
      final allLandscape = activeItems.isNotEmpty &&
          activeItems.every((item) => item.isLandscapePoster);
      final width = MediaQuery.sizeOf(context).width;
      final isDesktop = width >= 840;
      final horizontalPad = isDesktop ? 24.0 : 16.0;

      final tabs = <({_PersonRoleTab tab, String label, int count})>[
        (tab: _PersonRoleTab.all, label: 'Tất cả', count: data.items.length),
        if (data.directed.isNotEmpty)
          (
            tab: _PersonRoleTab.directed,
            label: 'Đạo diễn',
            count: data.directed.length,
          ),
        if (data.written.isNotEmpty)
          (
            tab: _PersonRoleTab.written,
            label: 'Biên kịch',
            count: data.written.length,
          ),
        if (data.acted.isNotEmpty)
          (
            tab: _PersonRoleTab.acted,
            label: 'Diễn viên',
            count: data.acted.length,
          ),
      ];

      final gridDelegate = allLandscape
          ? SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 280,
              mainAxisSpacing: 16,
              crossAxisSpacing: 16,
              childAspectRatio: width < 520 ? 1.0 : 1.15,
            )
          : const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 185,
              mainAxisSpacing: 16,
              crossAxisSpacing: 16,
              childAspectRatio: 0.54,
            );

      final colors = AppThemeColors.of(context);
      final colorScheme = Theme.of(context).colorScheme;
      body = LayoutBuilder(
        key: const ValueKey('person-content'),
        builder: (context, constraints) {
          final sidePad = horizontalPad +
              (constraints.maxWidth.isFinite && constraints.maxWidth > 1160
                  ? (constraints.maxWidth - 1160) / 2
                  : 0.0);
          return RefreshIndicator(
            onRefresh: _load,
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(sidePad, 16, sidePad, 14),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            CircleAvatar(
                              radius: 28,
                              backgroundColor:
                                  colorScheme.primary.withValues(alpha: 0.16),
                              foregroundColor: colorScheme.primary,
                              child: Text(
                                _initials(displayName),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 18,
                                ),
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    displayName,
                                    style: Theme.of(context)
                                        .textTheme
                                        .headlineSmall
                                        ?.copyWith(fontWeight: FontWeight.w800),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '${data.totalTitles} tác phẩm',
                                    style: const TextStyle(
                                      color: AppTheme.textSecondary,
                                      fontSize: 13,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        if (data.roles.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              for (final role in data.roles)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colors.surfaceElevated,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: colorScheme.outline,
                                    ),
                                  ),
                                  child: Text(
                                    _roleLabel(role),
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: colorScheme.onSurface,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 16),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (var i = 0; i < tabs.length; i++) ...[
                                if (i > 0) const SizedBox(width: 8),
                                ChoiceChip(
                                  label: Text(
                                    '${tabs[i].label} (${tabs[i].count})',
                                  ),
                                  selected: _selectedTab == tabs[i].tab,
                                  onSelected: (_) {
                                    setState(() => _selectedTab = tabs[i].tab);
                                  },
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(sidePad, 4, sidePad, 32),
                  sliver: SliverGrid(
                    gridDelegate: gridDelegate,
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final item = activeItems[index];
                        return TitleCard(
                          title: item,
                          width: double.infinity,
                          aspectRatio: allLandscape ? 16 / 9 : 2 / 3,
                          onTap: () => context.push(buildTitleRoute(item.slug)),
                        );
                      },
                      childCount: activeItems.length,
                      addAutomaticKeepAlives: false,
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      );
    }

    return Scaffold(
      appBar: AppBar(
        leading: !Navigator.of(context).canPop()
            ? IconButton(
                tooltip: 'Trang chủ',
                onPressed: () => context.go('/'),
                icon: const Icon(Icons.arrow_back),
              )
            : null,
        title: Text(displayName),
      ),
      body: AppStateSwitcher(child: body),
    );
  }
}
