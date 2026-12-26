import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/commercial_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../domain/models/title_models.dart';
import '../../app_router.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/skeleton_box.dart';
import '../../core/title_card.dart';
import 'schedule_view_model.dart';

class ScheduleScreen extends StatefulWidget {
  const ScheduleScreen({
    super.key,
    required this.catalogRepository,
    this.profileRepository,
    this.commercialRepository,
    this.activityBus,
    this.initialTab,
  });

  final CatalogRepository catalogRepository;
  final ProfileRepository? profileRepository;
  final CommercialRepository? commercialRepository;
  final UserActivityBus? activityBus;
  final String? initialTab;

  @override
  State<ScheduleScreen> createState() => _ScheduleScreenState();
}

class _ScheduleScreenState extends State<ScheduleScreen> {
  late ScheduleViewModel _viewModel;

  @override
  void initState() {
    super.initState();
    _viewModel = _createViewModel();
    _viewModel.load();
  }

  ScheduleViewModel _createViewModel() {
    return ScheduleViewModel(
      catalogRepository: widget.catalogRepository,
      profileRepository: widget.profileRepository,
      commercialRepository: widget.commercialRepository,
      activityBus: widget.activityBus,
      initialTab: widget.initialTab,
    );
  }

  @override
  void didUpdateWidget(covariant ScheduleScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.catalogRepository != widget.catalogRepository ||
        oldWidget.profileRepository != widget.profileRepository ||
        oldWidget.commercialRepository != widget.commercialRepository ||
        oldWidget.activityBus != widget.activityBus) {
      _viewModel.dispose();
      _viewModel = _createViewModel();
      _viewModel.load();
      return;
    }
    if (oldWidget.initialTab != widget.initialTab && widget.initialTab != null) {
      _viewModel.applyInitialTab(widget.initialTab);
    }
  }

  @override
  void dispose() {
    _viewModel.dispose();
    super.dispose();
  }

  Future<void> _handleToggleReminder(TitleSummary item) async {
    final result = await _viewModel.toggleReminder(item);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    if (result.error != null) {
      messenger.showSnackBar(SnackBar(content: Text(result.error!)));
      return;
    }
    if (result.isReminded == true) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Đã bật nhắc lịch công chiếu cho "${item.title}".'),
        ),
      );
    } else if (result.isReminded == false) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Đã tắt nhắc lịch công chiếu cho "${item.title}".'),
        ),
      );
    }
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
            onPressed: _viewModel.load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: _viewModel,
        builder: (context, _) => _buildBody(context),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final Widget body;
    if (_viewModel.isLoading && _viewModel.schedule == null) {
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
    } else if (_viewModel.errorMessage != null && _viewModel.schedule == null) {
      body = Center(
        key: const ValueKey('schedule-error'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.calendar_today_outlined,
                size: 46,
                color: textTheme.bodySmall?.color,
              ),
              const SizedBox(height: 12),
              Text(_viewModel.errorMessage!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _viewModel.load,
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
                      label: Text(
                        'Sắp ra mắt · Công chiếu (${_viewModel.upcomingTotal})',
                      ),
                    ),
                  ],
                  selected: {_viewModel.selectedMode},
                  onSelectionChanged: (selection) {
                    _viewModel.selectMode(selection.first);
                  },
                ),
              ),
              Expanded(
                child: _viewModel.selectedMode == 0
                    ? _buildBroadcastSchedule()
                    : _buildUpcomingSchedule(context),
              ),
            ],
          ),
        ),
      );
    }

    return AppStateSwitcher(child: body);
  }

  Widget _buildBroadcastSchedule() {
    final days = _viewModel.filteredDays;
    if (days.isEmpty) {
      return const _ScheduleEmptyState(
        icon: Icons.event_busy_outlined,
        title: 'Chưa có lịch phát sóng',
        message: 'Chưa có lịch phát sóng tuần này.',
      );
    }

    final safeIndex = _viewModel.selectedDayIndex.clamp(0, days.length - 1);
    final activeDay = days[safeIndex];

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
                selected: index == safeIndex,
                onSelected: (_) => _viewModel.selectDayIndex(index),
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
                  onRefresh: _viewModel.load,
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

  Widget _buildUpcomingSchedule(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    final years = _viewModel.availableYears;
    final selectedYear = _viewModel.selectedYear;
    final selectedMonthKey = _viewModel.selectedMonthKey;
    final months = _viewModel.availableMonths
        .where((opt) => selectedYear == null || opt.year == selectedYear)
        .toList(growable: false);

    final visibleGroups = _viewModel.upcomingGroups.where((group) {
      if (selectedYear != null && group.year != selectedYear) return false;
      if (selectedMonthKey != null && group.key != selectedMonthKey) {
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
                  selected: selectedYear == null,
                  onSelected: (_) => _viewModel.selectYear(null),
                ),
                const SizedBox(width: 8),
                for (final year in years) ...[
                  ChoiceChip(
                    label: Text('$year'),
                    selected: selectedYear == year,
                    onSelected: (_) => _viewModel.selectYear(year),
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
                  selected: selectedMonthKey == null,
                  onSelected: (_) => _viewModel.selectMonthKey(null),
                ),
                const SizedBox(width: 8),
                for (final opt in months) ...[
                  ChoiceChip(
                    label: Text('${opt.label} (${opt.count})'),
                    selected: selectedMonthKey == opt.key,
                    onSelected: (_) => _viewModel.selectMonthKey(opt.key),
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
        const Divider(height: 1),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _viewModel.load,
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
                                Icon(
                                  Icons.calendar_month_rounded,
                                  size: 18,
                                  color: colorScheme.primary,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    visibleGroups[i].label,
                                    style: textTheme.titleMedium?.copyWith(
                                      fontWeight: FontWeight.w700,
                                      color: colorScheme.onSurface,
                                    ),
                                  ),
                                ),
                                DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: colors.surfaceElevated,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: colorScheme.outline,
                                    ),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    child: Text(
                                      '${visibleGroups[i].items.length} phim',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: textTheme.bodySmall?.color,
                                        fontFeatures: const [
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
                              childAspectRatio: 0.44,
                            ),
                            delegate: SliverChildBuilderDelegate(
                              (context, itemIndex) {
                                final item = visibleGroups[i].items[itemIndex];
                                return _UpcomingScheduleCard(
                                  item: item,
                                  hasReminder:
                                      _viewModel.hasReminder(item.slug),
                                  isUpdatingReminder:
                                      _viewModel.isUpdatingReminder(item.slug),
                                  onTap: () =>
                                      context.push(buildTitleRoute(item.slug)),
                                  onToggleReminder: () =>
                                      _handleToggleReminder(item),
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

class _UpcomingScheduleCard extends StatelessWidget {
  const _UpcomingScheduleCard({
    required this.item,
    required this.hasReminder,
    required this.isUpdatingReminder,
    required this.onTap,
    required this.onToggleReminder,
  });

  final TitleSummary item;
  final bool hasReminder;
  final bool isUpdatingReminder;
  final VoidCallback onTap;
  final VoidCallback onToggleReminder;

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: TitleCard(
            title: item,
            width: double.infinity,
            onTap: onTap,
          ),
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 32,
          child: Semantics(
            button: true,
            toggled: hasReminder,
            label: hasReminder
                ? 'Tắt nhắc lịch công chiếu ${item.title}'
                : 'Bật nhắc lịch công chiếu ${item.title}',
            child: OutlinedButton.icon(
              onPressed: isUpdatingReminder ? null : onToggleReminder,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                backgroundColor: hasReminder
                    ? colorScheme.primary.withValues(alpha: 0.16)
                    : colors.surfaceElevated,
                foregroundColor:
                    hasReminder ? colorScheme.primary : colorScheme.onSurface,
                side: BorderSide(
                  color: hasReminder
                      ? colorScheme.primary.withValues(alpha: 0.7)
                      : colorScheme.outline,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              icon: isUpdatingReminder
                  ? SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colorScheme.primary,
                      ),
                    )
                  : Icon(
                      hasReminder
                          ? Icons.notifications_active_rounded
                          : Icons.notifications_none_rounded,
                      size: 16,
                    ),
              label: Text(
                hasReminder ? 'Đã nhắc lịch' : 'Nhắc công chiếu',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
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
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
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
                color: colors.surfaceElevated,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: colorScheme.outline),
              ),
              child: Icon(icon, size: 28, color: colorScheme.primary),
            ),
            const SizedBox(height: 14),
            Text(
              title,
              textAlign: TextAlign.center,
              style: textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
                color: colorScheme.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
