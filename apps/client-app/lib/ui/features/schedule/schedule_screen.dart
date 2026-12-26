import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../domain/models/commercial_models.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../app_router.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/skeleton_box.dart';
import '../../core/title_card.dart';
import '../../core/user_error_formatter.dart';

class ScheduleScreen extends StatefulWidget {
  const ScheduleScreen({
    super.key,
    required this.catalogRepository,
    this.profileRepository,
    this.initialTab,
  });

  final CatalogRepository catalogRepository;
  final ProfileRepository? profileRepository;
  final String? initialTab;

  @override
  State<ScheduleScreen> createState() => _ScheduleScreenState();
}

class _ScheduleScreenState extends State<ScheduleScreen> {
  bool _isLoading = true;
  String? _errorMessage;
  ReleaseScheduleResponse? _schedule;
  UpcomingCatalogResponse? _upcomingFallback;
  int _selectedDayIndex = 0;
  int _selectedMode = 0;
  int? _selectedYear;
  String? _selectedMonthKey;

  ProfileRepository? _boundProfileRepository;
  bool _lastKidsMode = false;

  ProfileRepository? get _effectiveProfileRepository =>
      widget.profileRepository ?? ProfileRepository.global;

  bool get _isKidsMode => _effectiveProfileRepository?.isKidsMode ?? false;

  @override
  void initState() {
    super.initState();
    _selectedMode = widget.initialTab == 'upcoming' ? 1 : 0;
    _bindProfileRepository();
    _load();
  }

  @override
  void didUpdateWidget(covariant ScheduleScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profileRepository != widget.profileRepository) {
      _unbindProfileRepository();
      _bindProfileRepository();
    }
    if (oldWidget.initialTab != widget.initialTab && widget.initialTab != null) {
      setState(() {
        _selectedMode = widget.initialTab == 'upcoming' ? 1 : 0;
      });
    }
  }

  void _bindProfileRepository() {
    final repo = _effectiveProfileRepository;
    _boundProfileRepository = repo;
    _lastKidsMode = repo?.isKidsMode ?? false;
    repo?.addListener(_onProfileChanged);
  }

  void _unbindProfileRepository() {
    _boundProfileRepository?.removeListener(_onProfileChanged);
    _boundProfileRepository = null;
  }

  void _onProfileChanged() {
    if (!mounted) return;
    final nextKidsMode = _isKidsMode;
    if (nextKidsMode != _lastKidsMode) {
      _lastKidsMode = nextKidsMode;
      setState(() {
        _selectedDayIndex = 0;
        _selectedYear = null;
        _selectedMonthKey = null;
      });
    }
  }

  @override
  void dispose() {
    _unbindProfileRepository();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      final res = await widget.catalogRepository.fetchReleaseSchedule();
      UpcomingCatalogResponse? fallback;
      if (res.upcomingGroups.isEmpty) {
        try {
          fallback =
              await widget.catalogRepository.fetchUpcomingCatalog(limit: 60);
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        _schedule = res;
        _upcomingFallback = fallback;
        if (_selectedDayIndex >= res.days.length) {
          _selectedDayIndex = 0;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = formatUserError(e));
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  List<ScheduleDayGroup> get _filteredDays {
    final rawDays = _schedule?.days ?? const <ScheduleDayGroup>[];
    if (!_isKidsMode) return rawDays;
    return rawDays
        .map(
          (day) => ScheduleDayGroup(
            date: day.date,
            dayLabel: day.dayLabel,
            items: day.items.where(isKidsSafeTitle).toList(growable: false),
          ),
        )
        .toList(growable: false);
  }

  List<UpcomingMonthGroup> get _upcomingGroups {
    final scheduleGroups = _schedule?.upcomingGroups ?? const [];
    final rawGroups = scheduleGroups.isNotEmpty
        ? scheduleGroups
        : (_upcomingFallback?.groups ?? const <UpcomingMonthGroup>[]);
    if (!_isKidsMode) return rawGroups;
    return rawGroups
        .map((group) {
          final filteredItems =
              group.items.where(isKidsSafeTitle).toList(growable: false);
          return UpcomingMonthGroup(
            key: group.key,
            year: group.year,
            month: group.month,
            label: group.label,
            count: filteredItems.length,
            items: filteredItems,
          );
        })
        .where((group) => group.items.isNotEmpty)
        .toList(growable: false);
  }

  int get _upcomingTotal {
    if (_isKidsMode) {
      return _upcomingGroups.fold<int>(0, (sum, g) => sum + g.items.length);
    }
    final scheduleGroups = _schedule?.upcomingGroups ?? const [];
    if (scheduleGroups.isNotEmpty) return _schedule!.upcomingTotal;
    return _upcomingFallback?.total ?? 0;
  }

  List<int> get _availableYears {
    if (_isKidsMode) {
      final derived = _upcomingGroups
          .map((g) => g.year)
          .where((y) => y > 0)
          .toSet()
          .toList()
        ..sort();
      return derived;
    }
    final scheduleYears = _schedule?.availableYears ?? const [];
    if (scheduleYears.isNotEmpty) return scheduleYears;
    final fallbackYears = _upcomingFallback?.availableYears ?? const [];
    if (fallbackYears.isNotEmpty) return fallbackYears;
    final derived = _upcomingGroups
        .map((g) => g.year)
        .where((y) => y > 0)
        .toSet()
        .toList()
      ..sort();
    return derived;
  }

  List<UpcomingMonthOption> get _availableMonths {
    if (_isKidsMode) {
      return _upcomingGroups
          .map(
            (g) => UpcomingMonthOption(
              key: g.key,
              year: g.year,
              month: g.month,
              label: g.label,
              count: g.items.length,
            ),
          )
          .toList(growable: false);
    }
    final scheduleMonths = _schedule?.availableMonths ?? const [];
    if (scheduleMonths.isNotEmpty) return scheduleMonths;
    return _upcomingFallback?.availableMonths ?? const [];
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: !Navigator.of(context).canPop()
            ? IconButton(
                tooltip: 'Trang chủ',
                onPressed: () => context.go('/'),
                icon: const Icon(Icons.arrow_back),
              )
            : null,
        title: const Text('Lịch chiếu & Sắp ra mắt'),
        actions: [
          IconButton(
            tooltip: 'Làm mới',
            onPressed: _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    final Widget body;
    if (_isLoading && _schedule == null) {
      body = SkeletonPulseScope(
        key: const ValueKey('schedule-loading'),
        child: GridView.builder(
          padding: const EdgeInsets.all(16),
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 180,
            mainAxisSpacing: 16,
            crossAxisSpacing: 16,
            childAspectRatio: 0.56,
          ),
          itemCount: 8,
          itemBuilder: (_, _) => const TitleCardSkeleton(width: double.infinity),
        ),
      );
    } else if (_errorMessage != null && _schedule == null) {
      body = Center(
        key: const ValueKey('schedule-error'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.calendar_today_outlined,
                size: 46,
                color: AppTheme.textSecondary,
              ),
              const SizedBox(height: 12),
              Text(_errorMessage!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _load,
                child: const Text('Thử lại'),
              ),
            ],
          ),
        ),
      );
    } else {
      body = Center(
        key: const ValueKey('schedule-content'),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1180),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: [
                    const ButtonSegment<int>(
                      value: 0,
                      icon: Icon(Icons.view_week_outlined, size: 18),
                      label: Text('Lịch phát sóng'),
                    ),
                    ButtonSegment<int>(
                      value: 1,
                      icon: const Icon(Icons.upcoming_outlined, size: 18),
                      label: Text('Sắp ra mắt · Công chiếu ($_upcomingTotal)'),
                    ),
                  ],
                  selected: {_selectedMode},
                  onSelectionChanged: (selection) {
                    setState(() => _selectedMode = selection.first);
                  },
                ),
              ),
              Expanded(
                child: _selectedMode == 0
                    ? _buildBroadcastSchedule()
                    : _buildUpcomingSchedule(),
              ),
            ],
          ),
        ),
      );
    }

    return AppStateSwitcher(child: body);
  }

  Widget _buildBroadcastSchedule() {
    final days = _filteredDays;
    if (days.isEmpty) {
      return const _ScheduleEmptyState(
        icon: Icons.event_busy_outlined,
        title: 'Chưa có lịch phát sóng',
        message: 'Chưa có lịch phát sóng tuần này.',
      );
    }

    final activeDay = days[_selectedDayIndex.clamp(0, days.length - 1)];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 58,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 10,
            ),
            scrollDirection: Axis.horizontal,
            itemCount: days.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (context, index) {
              final day = days[index];
              return ChoiceChip(
                label: Text('${day.dayLabel} (${day.items.length})'),
                selected: index == _selectedDayIndex,
                onSelected: (_) {
                  setState(() => _selectedDayIndex = index);
                },
              );
            },
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: activeDay.items.isEmpty
              ? const _ScheduleEmptyState(
                  icon: Icons.calendar_today_outlined,
                  title: 'Không có tập mới',
                  message: 'Chưa có tập mới trong ngày này.',
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: GridView.builder(
                    padding: const EdgeInsets.all(16),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 185,
                      mainAxisSpacing: 16,
                      crossAxisSpacing: 16,
                      childAspectRatio: 0.56,
                    ),
                    itemCount: activeDay.items.length,
                    itemBuilder: (context, index) {
                      final item = activeDay.items[index];
                      return TitleCard(
                        title: item,
                        width: double.infinity,
                        onTap: () => context.push(buildTitleRoute(item.slug)),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildUpcomingSchedule() {
    final years = _availableYears;
    final months = _availableMonths
        .where((opt) => _selectedYear == null || opt.year == _selectedYear)
        .toList(growable: false);

    final visibleGroups = _upcomingGroups.where((group) {
      if (_selectedYear != null && group.year != _selectedYear) return false;
      if (_selectedMonthKey != null && group.key != _selectedMonthKey) {
        return false;
      }
      return group.items.isNotEmpty;
    }).toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (years.isNotEmpty)
          SizedBox(
            height: 50,
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              scrollDirection: Axis.horizontal,
              children: [
                ChoiceChip(
                  label: const Text('Tất cả năm'),
                  selected: _selectedYear == null,
                  onSelected: (_) {
                    setState(() {
                      _selectedYear = null;
                      _selectedMonthKey = null;
                    });
                  },
                ),
                const SizedBox(width: 8),
                for (final year in years) ...[
                  ChoiceChip(
                    label: Text('$year'),
                    selected: _selectedYear == year,
                    onSelected: (_) {
                      setState(() {
                        _selectedYear = year;
                        final validMonth = months.any(
                          (m) => m.year == year && m.key == _selectedMonthKey,
                        );
                        if (!validMonth) {
                          _selectedMonthKey = null;
                        }
                      });
                    },
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
        if (months.isNotEmpty)
          SizedBox(
            height: 48,
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              scrollDirection: Axis.horizontal,
              children: [
                ChoiceChip(
                  label: const Text('Tất cả tháng'),
                  selected: _selectedMonthKey == null,
                  onSelected: (_) {
                    setState(() => _selectedMonthKey = null);
                  },
                ),
                const SizedBox(width: 8),
                for (final opt in months) ...[
                  ChoiceChip(
                    label: Text('${opt.label} (${opt.count})'),
                    selected: _selectedMonthKey == opt.key,
                    onSelected: (_) {
                      setState(() => _selectedMonthKey = opt.key);
                    },
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
        const Divider(height: 1),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: visibleGroups.isEmpty
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: const [
                      SizedBox(height: 64),
                      _ScheduleEmptyState(
                        icon: Icons.upcoming_outlined,
                        title: 'Không có phim phù hợp',
                        message: 'Chưa có phim sắp ra mắt phù hợp bộ lọc.',
                      ),
                    ],
                  )
                : CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      for (var i = 0; i < visibleGroups.length; i++) ...[
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            16,
                            i == 0 ? 16 : 24,
                            16,
                            12,
                          ),
                          sliver: SliverToBoxAdapter(
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.calendar_month_rounded,
                                  size: 18,
                                  color: AppTheme.primary,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    visibleGroups[i].label,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(
                                          fontWeight: FontWeight.w700,
                                          color: AppTheme.textPrimary,
                                        ),
                                  ),
                                ),
                                DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: AppTheme.surfaceElevated,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: AppTheme.borderSubtle,
                                    ),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    child: Text(
                                      '${visibleGroups[i].items.length} phim',
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: AppTheme.textSecondary,
                                        fontFeatures: [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            16,
                            0,
                            16,
                            i == visibleGroups.length - 1 ? 16 : 0,
                          ),
                          sliver: SliverGrid(
                            gridDelegate:
                                const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 185,
                              mainAxisSpacing: 16,
                              crossAxisSpacing: 16,
                              childAspectRatio: 0.52,
                            ),
                            delegate: SliverChildBuilderDelegate(
                              (context, itemIndex) {
                                final item = visibleGroups[i].items[itemIndex];
                                return TitleCard(
                                  title: item,
                                  width: double.infinity,
                                  onTap: () =>
                                      context.push(buildTitleRoute(item.slug)),
                                );
                              },
                              childCount: visibleGroups[i].items.length,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}

class _ScheduleEmptyState extends StatelessWidget {
  const _ScheduleEmptyState({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: AppTheme.surfaceElevated,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppTheme.borderSubtle),
              ),
              child: Icon(icon, size: 28, color: AppTheme.primary),
            ),
            const SizedBox(height: 14),
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                  ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppTheme.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
