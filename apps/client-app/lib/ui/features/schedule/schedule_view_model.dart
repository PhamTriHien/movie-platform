import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/commercial_repository.dart';
import '../../../data/repositories/profile_repository.dart';
import '../../../domain/models/commercial_models.dart';
import '../../../domain/models/title_models.dart';
import '../../../domain/models/viewer_profile.dart';
import '../../core/user_error_formatter.dart';

class ScheduleViewModel extends ChangeNotifier {
  ScheduleViewModel({
    required this.catalogRepository,
    this.profileRepository,
    this.commercialRepository,
    this.activityBus,
    String? initialTab,
  }) : _selectedMode = initialTab == 'upcoming' ? 1 : 0 {
    _bindListeners();
  }

  final CatalogRepository catalogRepository;
  final ProfileRepository? profileRepository;
  final CommercialRepository? commercialRepository;
  final UserActivityBus? activityBus;

  bool _isLoading = true;
  String? _errorMessage;
  ReleaseScheduleResponse? _schedule;
  UpcomingCatalogResponse? _upcomingFallback;
  int _selectedDayIndex = 0;
  int _selectedMode;
  int? _selectedYear;
  String? _selectedMonthKey;

  final Set<String> _remindedSlugs = <String>{};
  final Set<String> _updatingReminderSlugs = <String>{};

  ProfileRepository? _boundProfileRepository;
  bool _lastKidsMode = false;
  int _lastNotificationsVersion = 0;
  int _loadEpoch = 0;
  int _suppressNotificationRefreshDepth = 0;
  bool _disposed = false;

  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;
  ReleaseScheduleResponse? get schedule => _schedule;
  int get selectedDayIndex => _selectedDayIndex;
  int get selectedMode => _selectedMode;
  int? get selectedYear => _selectedYear;
  String? get selectedMonthKey => _selectedMonthKey;
  bool get supportsReminders => commercialRepository != null;

  ProfileRepository? get _effectiveProfileRepository =>
      profileRepository ?? ProfileRepository.global;

  bool get isKidsMode => _effectiveProfileRepository?.isKidsMode ?? false;

  bool hasReminder(String titleSlug) => _remindedSlugs.contains(titleSlug);

  bool isUpdatingReminder(String titleSlug) =>
      _updatingReminderSlugs.contains(titleSlug);

  void _bindListeners() {
    final profileRepo = _effectiveProfileRepository;
    _boundProfileRepository = profileRepo;
    _lastKidsMode = profileRepo?.isKidsMode ?? false;
    profileRepo?.addListener(_onProfileChanged);

    final bus = activityBus;
    if (bus != null) {
      _lastNotificationsVersion = bus.notificationsVersion;
      bus.addListener(_onActivityBusChanged);
    }
  }

  void _onProfileChanged() {
    if (_disposed) return;
    final nextKidsMode = isKidsMode;
    if (nextKidsMode != _lastKidsMode) {
      _lastKidsMode = nextKidsMode;
      _selectedDayIndex = 0;
      _selectedYear = null;
      _selectedMonthKey = null;
      notifyListeners();
      unawaited(load());
    }
  }

  void _onActivityBusChanged() {
    if (_disposed) return;
    final bus = activityBus;
    if (bus == null) return;
    if (bus.notificationsVersion != _lastNotificationsVersion) {
      _lastNotificationsVersion = bus.notificationsVersion;
      if (_suppressNotificationRefreshDepth == 0) {
        unawaited(refreshReminders());
      }
    }
  }

  void applyInitialTab(String? initialTab) {
    if (initialTab == null) return;
    final nextMode = initialTab == 'upcoming' ? 1 : 0;
    if (nextMode != _selectedMode) {
      _selectedMode = nextMode;
      notifyListeners();
    }
  }

  void selectMode(int mode) {
    if (_selectedMode == mode) return;
    _selectedMode = mode;
    notifyListeners();
  }

  void selectDayIndex(int index) {
    if (_selectedDayIndex == index) return;
    _selectedDayIndex = index;
    notifyListeners();
  }

  void selectYear(int? year) {
    if (_selectedYear == year) return;
    _selectedYear = year;
    if (year == null) {
      _selectedMonthKey = null;
    } else {
      final validMonth = availableMonths.any(
        (m) => m.year == year && m.key == _selectedMonthKey,
      );
      if (!validMonth) {
        _selectedMonthKey = null;
      }
    }
    notifyListeners();
  }

  void selectMonthKey(String? key) {
    if (_selectedMonthKey == key) return;
    _selectedMonthKey = key;
    notifyListeners();
  }

  Future<void> load() async {
    final epoch = ++_loadEpoch;
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    final remindersFuture = _fetchRemindedSlugsQuietly();
    final kids = isKidsMode;
    try {
      final res = await catalogRepository.fetchReleaseSchedule(isKids: kids);
      if (_disposed || epoch != _loadEpoch) return;
      UpcomingCatalogResponse? fallback;
      if (res.upcomingGroups.isEmpty) {
        try {
          fallback = await catalogRepository.fetchUpcomingCatalog(
            limit: 60,
            isKids: kids,
          );
        } catch (_) {}
      }
      final fetchedReminders = await remindersFuture;
      if (_disposed || epoch != _loadEpoch) return;
      _schedule = res;
      _upcomingFallback = fallback;
      if (fetchedReminders != null) {
        _remindedSlugs
          ..clear()
          ..addAll(fetchedReminders);
      }
      if (_selectedDayIndex >= res.days.length) {
        _selectedDayIndex = 0;
      }
    } catch (e) {
      if (_disposed || epoch != _loadEpoch) return;
      _errorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _loadEpoch) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<Set<String>?> _fetchRemindedSlugsQuietly() async {
    final repo = commercialRepository;
    if (repo == null) return null;
    try {
      final items = await repo.fetchReminders();
      return items
          .map((item) => item.titleSlug.trim())
          .where((slug) => slug.isNotEmpty)
          .toSet();
    } catch (_) {
      return null;
    }
  }

  Future<void> refreshReminders() async {
    final fetched = await _fetchRemindedSlugsQuietly();
    if (_disposed || fetched == null) return;
    _remindedSlugs
      ..clear()
      ..addAll(fetched);
    notifyListeners();
  }

  Future<({bool? isReminded, String? error})> toggleReminder(
    TitleSummary item,
  ) async {
    final repo = commercialRepository;
    if (repo == null) {
      return (isReminded: null, error: 'Tính năng nhắc lịch chưa khả dụng.');
    }
    final slug = item.slug.trim();
    if (slug.isEmpty || _updatingReminderSlugs.contains(slug)) {
      return (isReminded: null, error: null);
    }

    final currentlyReminded = _remindedSlugs.contains(slug);
    _updatingReminderSlugs.add(slug);
    _suppressNotificationRefreshDepth += 1;
    notifyListeners();

    try {
      if (currentlyReminded) {
        await repo.removeReminder(slug);
        if (!_disposed) {
          _remindedSlugs.remove(slug);
        }
        activityBus?.notifyNotificationsChanged();
        return (isReminded: false, error: null);
      } else {
        await repo.setReminder(
          titleSlug: slug,
          titleName: item.title,
          posterUrl: item.posterUrl,
          releaseDate: item.releaseDate,
          releaseLabel: item.formattedReleasePeriod,
          reminderType: 'upcoming_premiere',
        );
        if (!_disposed) {
          _remindedSlugs.add(slug);
        }
        activityBus?.notifyNotificationsChanged();
        return (isReminded: true, error: null);
      }
    } catch (e) {
      return (isReminded: null, error: formatUserError(e));
    } finally {
      _suppressNotificationRefreshDepth -= 1;
      final bus = activityBus;
      if (bus != null) {
        _lastNotificationsVersion = bus.notificationsVersion;
      }
      _updatingReminderSlugs.remove(slug);
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  List<ScheduleDayGroup> get filteredDays {
    final rawDays = _schedule?.days ?? const <ScheduleDayGroup>[];
    if (!isKidsMode) return rawDays;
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

  List<UpcomingMonthGroup> get upcomingGroups {
    final scheduleGroups = _schedule?.upcomingGroups ?? const [];
    final rawGroups = scheduleGroups.isNotEmpty
        ? scheduleGroups
        : (_upcomingFallback?.groups ?? const <UpcomingMonthGroup>[]);
    if (!isKidsMode) return rawGroups;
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

  int get upcomingTotal {
    if (isKidsMode) {
      return upcomingGroups.fold<int>(0, (sum, g) => sum + g.items.length);
    }
    final scheduleGroups = _schedule?.upcomingGroups ?? const [];
    if (scheduleGroups.isNotEmpty) return _schedule!.upcomingTotal;
    return _upcomingFallback?.total ?? 0;
  }

  List<int> get availableYears {
    if (isKidsMode) {
      final derived = upcomingGroups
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
    final derived = upcomingGroups
        .map((g) => g.year)
        .where((y) => y > 0)
        .toSet()
        .toList()
      ..sort();
    return derived;
  }

  List<UpcomingMonthOption> get availableMonths {
    if (isKidsMode) {
      return upcomingGroups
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
  void dispose() {
    _disposed = true;
    _boundProfileRepository?.removeListener(_onProfileChanged);
    _boundProfileRepository = null;
    activityBus?.removeListener(_onActivityBusChanged);
    super.dispose();
  }
}
