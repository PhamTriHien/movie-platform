import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/platform/platform_info.dart';
import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/commercial_repository.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../../data/services/web_push_service.dart';
import '../../../domain/models/app_settings.dart';
import '../../../domain/models/commercial_models.dart';
import '../../app_router.dart';
import '../../core/app_motion.dart';
import '../../core/app_shell.dart';
import '../../core/app_theme.dart';
import '../../core/skeleton_box.dart';
import '../../core/user_error_formatter.dart';

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({
    super.key,
    required this.commercialRepository,
    this.activityBus,
    this.settingsRepository,
    this.webPushService,
  });

  final CommercialRepository commercialRepository;
  final UserActivityBus? activityBus;
  final SettingsRepository? settingsRepository;
  final WebPushService? webPushService;

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  static const List<({String key, String label})> _filterOptions = [
    (key: 'all', label: 'Tất cả'),
    (key: 'unread', label: 'Chưa đọc'),
    (key: 'episode_update', label: 'Tập mới'),
    (key: 'watch_party', label: 'Xem chung'),
    (key: 'comment_reply', label: 'Phản hồi'),
    (key: 'billing', label: 'Gói cước'),
    (key: 'support', label: 'Hỗ trợ'),
    (key: 'system', label: 'Hệ thống'),
  ];

  static const List<({String key, String label})> _mutableCategories = [
    (key: 'episode_update', label: 'Tập mới'),
    (key: 'watch_party', label: 'Xem chung'),
    (key: 'comment_reply', label: 'Phản hồi bình luận'),
    (key: 'billing', label: 'Gói cước'),
    (key: 'support', label: 'Hỗ trợ'),
    (key: 'system', label: 'Hệ thống'),
  ];

  bool _isLoading = true;
  bool _isMarkingAll = false;
  String? _errorMessage;
  List<AppNotificationItem> _items = const [];
  int _unreadCount = 0;
  int _lastNotificationsVersion = 0;
  int _loadEpoch = 0;
  bool _suppressActivityReload = false;
  String _selectedFilter = 'all';
  SettingsRepository? _resolvedSettingsRepo;
  AppSettings _fallbackSettings = const AppSettings();

  @override
  void initState() {
    super.initState();
    _lastNotificationsVersion = widget.activityBus?.notificationsVersion ?? 0;
    widget.activityBus?.addListener(_onActivityBusChanged);
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncSettingsRepository();
  }

  @override
  void didUpdateWidget(covariant NotificationsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activityBus != widget.activityBus) {
      oldWidget.activityBus?.removeListener(_onActivityBusChanged);
      _lastNotificationsVersion = widget.activityBus?.notificationsVersion ?? 0;
      widget.activityBus?.addListener(_onActivityBusChanged);
    }
    if (oldWidget.settingsRepository != widget.settingsRepository) {
      _syncSettingsRepository();
    }
  }

  void _syncSettingsRepository() {
    final host = context.findAncestorWidgetOfExactType<GlobalOverlayHost>();
    final nextRepo = widget.settingsRepository ??
        host?.settingsRepository ??
        host?.dependencies?.settingsRepository;
    if (nextRepo != _resolvedSettingsRepo) {
      _resolvedSettingsRepo?.removeListener(_onSettingsChanged);
      _resolvedSettingsRepo = nextRepo;
      _resolvedSettingsRepo?.addListener(_onSettingsChanged);
    }
  }

  @override
  void dispose() {
    widget.activityBus?.removeListener(_onActivityBusChanged);
    _resolvedSettingsRepo?.removeListener(_onSettingsChanged);
    super.dispose();
  }

  void _onSettingsChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _onActivityBusChanged() {
    final bus = widget.activityBus;
    if (!mounted || bus == null) return;
    if (bus.notificationsVersion != _lastNotificationsVersion) {
      _lastNotificationsVersion = bus.notificationsVersion;
      if (_suppressActivityReload) return;
      _load();
    }
  }

  void _notifyNotificationsBusIfNeeded(int? beforeVersion) {
    final bus = widget.activityBus;
    if (bus == null) return;
    if (bus.notificationsVersion == beforeVersion) {
      bus.notifyNotificationsChanged();
    }
    _lastNotificationsVersion = bus.notificationsVersion;
  }

  AppSettings get _currentSettings =>
      _resolvedSettingsRepo?.current ?? _fallbackSettings;

  Future<void> _persistSettings(AppSettings next) async {
    final repo = _resolvedSettingsRepo;
    if (repo != null) {
      await repo.update(next);
    } else if (mounted) {
      setState(() => _fallbackSettings = next);
    }
  }

  List<AppNotificationItem> get _filteredItems {
    if (_selectedFilter == 'all') return _items;
    if (_selectedFilter == 'unread') {
      return _items.where((e) => !e.isRead).toList(growable: false);
    }
    return _items
        .where((e) => e.category == _selectedFilter)
        .toList(growable: false);
  }

  Future<void> _load() async {
    final epoch = ++_loadEpoch;
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      final res = await widget.commercialRepository.fetchNotifications();
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _items = res.items;
        _unreadCount = res.unreadCount;
      });
    } catch (e) {
      if (!mounted || epoch != _loadEpoch) return;
      setState(() => _errorMessage = formatUserError(e));
    } finally {
      if (mounted && epoch == _loadEpoch) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _markAllRead() async {
    if (_isMarkingAll || _unreadCount == 0) return;
    setState(() => _isMarkingAll = true);
    final beforeVersion = widget.activityBus?.notificationsVersion;
    _suppressActivityReload = true;
    try {
      await widget.commercialRepository.markAllNotificationsRead();
      if (!mounted) return;
      setState(() {
        _items = _items
            .map((e) => e.copyWith(isRead: true))
            .toList(growable: false);
        _unreadCount = 0;
      });
      _notifyNotificationsBusIfNeeded(beforeVersion);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(formatUserError(e))),
      );
    } finally {
      _suppressActivityReload = false;
      if (mounted) {
        setState(() => _isMarkingAll = false);
      }
    }
  }

  Future<void> _markItemRead(AppNotificationItem item) async {
    if (item.isRead) return;
    final previousItems = _items;
    setState(() {
      _items = _items
          .map((e) => e.id == item.id ? e.copyWith(isRead: true) : e)
          .toList(growable: false);
      _unreadCount = _items.where((e) => !e.isRead).length;
    });
    final beforeVersion = widget.activityBus?.notificationsVersion;
    _suppressActivityReload = true;
    try {
      await widget.commercialRepository.markNotificationRead(item.id);
      _notifyNotificationsBusIfNeeded(beforeVersion);
    } catch (e) {
      if (mounted) {
        setState(() {
          _items = _items.any((e) => e.id == item.id)
              ? _items
                  .map((e) => e.id == item.id ? e.copyWith(isRead: false) : e)
                  .toList(growable: false)
              : previousItems;
          _unreadCount = _items.where((e) => !e.isRead).length;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(formatUserError(e))),
        );
      }
    } finally {
      _suppressActivityReload = false;
    }
  }

  String? _resolveAppRoute(String? rawUrl) {
    final trimmed = rawUrl?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri != null) {
      final normalized = normalizeDeepLinkUri(uri);
      if (normalized != null) return normalized;
    }
    if (trimmed.startsWith('/')) return trimmed;
    return null;
  }

  Future<void> _onTapItem(AppNotificationItem item) async {
    await _markItemRead(item);
    if (!mounted) return;
    final route = _resolveAppRoute(item.actionUrl);
    if (route != null) {
      navigateAppRoute(context, route);
    }
  }

  Future<void> _openNotificationSettingsSheet() async {
    await showAppAdaptiveSheet<void>(
      context: context,
      desktopWidth: 440,
      builder: (sheetContext) {
        return _NotificationSettingsSheet(
          commercialRepository: widget.commercialRepository,
          webPushService: widget.webPushService ?? const WebPushService(),
          settingsRepository: _resolvedSettingsRepo,
          readCurrentSettings: () => _currentSettings,
          persistSettings: _persistSettings,
          mutableCategories: _mutableCategories,
          onClose: () => Navigator.of(sheetContext).pop(),
        );
      },
    );
  }

  IconData _categoryIcon(String category) {
    switch (category) {
      case 'billing':
        return Icons.workspace_premium_outlined;
      case 'episode_update':
        return Icons.new_releases_outlined;
      case 'comment_reply':
        return Icons.forum_outlined;
      case 'watch_party':
        return Icons.groups_outlined;
      case 'support':
        return Icons.support_agent_outlined;
      default:
        return Icons.campaign_outlined;
    }
  }

  String _categoryLabel(String category) {
    switch (category) {
      case 'billing':
        return 'Gói cước';
      case 'episode_update':
        return 'Tập mới';
      case 'comment_reply':
        return 'Phản hồi bình luận';
      case 'watch_party':
        return 'Xem chung';
      case 'support':
        return 'Hỗ trợ';
      default:
        return 'Hệ thống';
    }
  }

  String _formatDate(DateTime dt) {
    final local = dt.toLocal();
    final diff = DateTime.now().difference(local);
    if (diff.inMinutes < 1) return 'Vừa xong';
    if (diff.inHours < 1) return '${diff.inMinutes} phút trước';
    if (diff.inDays < 1) return '${diff.inHours} giờ trước';
    final d = local.day.toString().padLeft(2, '0');
    final m = local.month.toString().padLeft(2, '0');
    return '$d/$m/${local.year}';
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
        title: Text(
          _unreadCount > 0 ? 'Thông báo ($_unreadCount)' : 'Thông báo',
        ),
        actions: [
          if (_unreadCount > 0)
            TextButton.icon(
              onPressed: _isMarkingAll ? null : _markAllRead,
              icon: const Icon(Icons.done_all, size: 18),
              label: const Text('Đọc tất cả'),
            ),
          IconButton(
            tooltip: 'Cài đặt thông báo',
            onPressed: _openNotificationSettingsSheet,
            icon: const Icon(Icons.tune_rounded),
          ),
          IconButton(
            tooltip: 'Làm mới',
            onPressed: _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: AppStateSwitcher(child: _buildBody()),
    );
  }

  Widget _buildBody() {
    if (_isLoading && _items.isEmpty) {
      return SkeletonPulseScope(
        key: const ValueKey('notifications-loading'),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView.separated(
              padding: const EdgeInsets.all(16),
              physics: const NeverScrollableScrollPhysics(),
              itemCount: 4,
              separatorBuilder: (_, _) => const SizedBox(height: 12),
              itemBuilder: (_, _) => const SkeletonBox(
                height: 84,
                borderRadius: 12,
              ),
            ),
          ),
        ),
      );
    }

    if (_errorMessage != null && _items.isEmpty) {
      return Center(
        key: const ValueKey('notifications-error'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.notifications_off_outlined,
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
    }

    if (_items.isEmpty) {
      return const Center(
        key: ValueKey('notifications-empty'),
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.notifications_none_rounded,
                size: 52,
                color: AppTheme.textSecondary,
              ),
              SizedBox(height: 12),
              Text(
                'Bạn chưa có thông báo nào.',
                style: TextStyle(color: AppTheme.textSecondary),
              ),
            ],
          ),
        ),
      );
    }

    final visibleItems = _filteredItems;
    return Center(
      key: const ValueKey('notifications-list'),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Column(
          children: [
            SizedBox(
              height: 48,
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                scrollDirection: Axis.horizontal,
                itemCount: _filterOptions.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final option = _filterOptions[index];
                  return ChoiceChip(
                    label: Text(option.label),
                    selected: _selectedFilter == option.key,
                    onSelected: (_) {
                      setState(() => _selectedFilter = option.key);
                    },
                  );
                },
              ),
            ),
            Expanded(
              child: visibleItems.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.notifications_none_rounded,
                              size: 44,
                              color: AppTheme.textSecondary,
                            ),
                            const SizedBox(height: 10),
                            const Text(
                              'Không có thông báo trong mục này.',
                              style: TextStyle(color: AppTheme.textSecondary),
                            ),
                            const SizedBox(height: 12),
                            TextButton(
                              onPressed: () =>
                                  setState(() => _selectedFilter = 'all'),
                              child: const Text('Xem tất cả'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
                        itemCount: visibleItems.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final item = visibleItems[index];
                          final colors = AppThemeColors.of(context);
                          final colorScheme = Theme.of(context).colorScheme;
                          final hasDeepLink = item.actionUrl != null &&
                              item.actionUrl!.trim().isNotEmpty;

                          final card = Semantics(
                            container: true,
                            child: AnimatedContainer(
                              duration: AppMotion.duration(
                                context,
                                AppMotion.medium,
                              ),
                              curve: AppMotion.easeOut,
                              decoration: BoxDecoration(
                                color: colors.surface,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: item.isRead
                                      ? colorScheme.outline
                                      : colorScheme.primary
                                          .withValues(alpha: 0.55),
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Material(
                                type: MaterialType.transparency,
                                child: ListTile(
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 8,
                                  ),
                                  onTap: () => _onTapItem(item),
                                  leading: CircleAvatar(
                                    backgroundColor: item.isRead
                                        ? colors.surfaceElevated
                                        : colorScheme.primary
                                            .withValues(alpha: 0.16),
                                    child: Icon(
                                      _categoryIcon(item.category),
                                      color: item.isRead
                                          ? AppTheme.textSecondary
                                          : colorScheme.primary,
                                    ),
                                  ),
                                  trailing: hasDeepLink
                                      ? Icon(
                                          Icons.chevron_right_rounded,
                                          color: item.isRead
                                              ? AppTheme.textSecondary
                                              : colorScheme.primary,
                                        )
                                      : null,
                                  title: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          item.title,
                                          style: TextStyle(
                                            fontWeight: item.isRead
                                                ? FontWeight.w600
                                                : FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      if (!item.isRead)
                                        Container(
                                          width: 8,
                                          height: 8,
                                          margin:
                                              const EdgeInsets.only(left: 8),
                                          decoration: BoxDecoration(
                                            color: colorScheme.primary,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                    ],
                                  ),
                                  subtitle: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const SizedBox(height: 4),
                                      Text(
                                        item.body,
                                        style: const TextStyle(
                                          color: AppTheme.textSecondary,
                                          height: 1.35,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Row(
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: item.category ==
                                                      'comment_reply'
                                                  ? colorScheme.primary
                                                      .withValues(alpha: 0.16)
                                                  : colors.surfaceElevated,
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                              border: Border.all(
                                                color: item.category ==
                                                        'comment_reply'
                                                    ? colorScheme.primary
                                                        .withValues(alpha: 0.45)
                                                    : colorScheme.outline,
                                              ),
                                            ),
                                            child: Text(
                                              _categoryLabel(item.category),
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                                color: item.category ==
                                                        'comment_reply'
                                                    ? colorScheme.primary
                                                    : AppTheme.textSecondary,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Text(
                                            _formatDate(item.createdAt),
                                            style: const TextStyle(
                                              fontSize: 11,
                                              color: AppTheme.textSecondary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );

                          if (item.isRead) {
                            return card;
                          }
                          return Dismissible(
                            key: ValueKey('notif-${item.id}'),
                            direction: DismissDirection.endToStart,
                            confirmDismiss: (_) async {
                              await _markItemRead(item);
                              return false;
                            },
                            background: Container(
                              alignment: Alignment.centerRight,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20,
                              ),
                              decoration: BoxDecoration(
                                color: colorScheme.primary
                                    .withValues(alpha: 0.18),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: colorScheme.primary
                                      .withValues(alpha: 0.45),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.mark_email_read_outlined,
                                    size: 18,
                                    color: colorScheme.primary,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    'Đã đọc',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color: colorScheme.primary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            child: card,
                          );
                        },
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NotificationSettingsSheet extends StatefulWidget {
  const _NotificationSettingsSheet({
    required this.commercialRepository,
    required this.webPushService,
    required this.settingsRepository,
    required this.readCurrentSettings,
    required this.persistSettings,
    required this.mutableCategories,
    required this.onClose,
  });

  final CommercialRepository commercialRepository;
  final WebPushService webPushService;
  final SettingsRepository? settingsRepository;
  final AppSettings Function() readCurrentSettings;
  final Future<void> Function(AppSettings next) persistSettings;
  final List<({String key, String label})> mutableCategories;
  final VoidCallback onClose;

  @override
  State<_NotificationSettingsSheet> createState() =>
      _NotificationSettingsSheetState();
}

class _NotificationSettingsSheetState
    extends State<_NotificationSettingsSheet> {
  bool _pushConfigEnabled = false;
  String? _pushPublicKey;
  String _pushPermission = 'default';
  WebPushSubscriptionData? _pushSubscription;
  bool _isUpdatingPush = false;
  String? _pushError;
  bool _showQuietHoursAdjustedHelper = false;

  @override
  void initState() {
    super.initState();
    widget.settingsRepository?.addListener(_handleExternalSettingsChanged);
    if (widget.webPushService.isSupported) {
      _loadWebPushState();
    }
  }

  @override
  void dispose() {
    widget.settingsRepository?.removeListener(_handleExternalSettingsChanged);
    super.dispose();
  }

  void _handleExternalSettingsChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  String _formatHour(int hour) =>
      '${hour.clamp(0, 23).toString().padLeft(2, '0')}:00';

  Future<void> _loadWebPushState() async {
    try {
      final config = await widget.commercialRepository.fetchPushConfig();
      if (!mounted) return;
      final permission = await widget.webPushService.getPermissionState();
      if (!mounted) return;
      final subscription = permission == 'granted'
          ? await widget.webPushService.getCurrentSubscription()
          : null;
      if (!mounted) return;
      setState(() {
        _pushConfigEnabled = config.enabled;
        _pushPublicKey = config.publicKey;
        _pushPermission = permission;
        _pushSubscription = subscription;
      });
    } catch (_) {}
  }

  Future<void> _toggleWebPush(bool enabled) async {
    final publicKey = _pushPublicKey?.trim();
    if (_isUpdatingPush || publicKey == null || publicKey.isEmpty) return;
    setState(() {
      _isUpdatingPush = true;
      _pushError = null;
    });
    try {
      if (enabled) {
        final sub = await widget.webPushService.subscribe(publicKey);
        final permission = await widget.webPushService.getPermissionState();
        if (!mounted) return;
        if (sub == null) {
          setState(() {
            _pushPermission = permission;
            _pushSubscription = null;
            if (permission != 'denied') {
              _pushError = 'Không thể bật thông báo đẩy trên trình duyệt này.';
            }
          });
          return;
        }
        try {
          await widget.commercialRepository.savePushSubscription(
            endpoint: sub.endpoint,
            p256dh: sub.p256dh,
            auth: sub.auth,
            deviceLabel: PlatformInfo.deviceName,
          );
        } catch (e) {
          try {
            await widget.webPushService.unsubscribe();
          } catch (_) {}
          if (!mounted) return;
          setState(() {
            _pushPermission = permission;
            _pushSubscription = null;
            _pushError = formatUserError(e);
          });
          return;
        }
        if (!mounted) return;
        setState(() {
          _pushPermission = 'granted';
          _pushSubscription = sub;
        });
      } else {
        final previousEndpoint = _pushSubscription?.endpoint;
        final unsubscribedEndpoint = await widget.webPushService.unsubscribe();
        final endpointToDelete =
            (unsubscribedEndpoint != null && unsubscribedEndpoint.isNotEmpty)
                ? unsubscribedEndpoint
                : previousEndpoint;
        if (endpointToDelete != null && endpointToDelete.isNotEmpty) {
          await widget.commercialRepository
              .deletePushSubscription(endpointToDelete);
        }
        final permission = await widget.webPushService.getPermissionState();
        if (!mounted) return;
        setState(() {
          _pushPermission = permission;
          _pushSubscription = null;
        });
      }
    } catch (e) {
      final currentSub = await widget.webPushService.getCurrentSubscription();
      final permission = await widget.webPushService.getPermissionState();
      if (!mounted) return;
      setState(() {
        _pushPermission = permission;
        _pushSubscription = currentSub;
        _pushError = formatUserError(e);
      });
    } finally {
      if (mounted) {
        setState(() => _isUpdatingPush = false);
      }
    }
  }

  Future<void> _applySettings(AppSettings next) async {
    await widget.persistSettings(next);
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final settings = widget.readCurrentSettings();
    final quietEnabled = settings.quietHoursStartHour != null &&
        settings.quietHoursEndHour != null;
    final startHour = settings.quietHoursStartHour ?? 22;
    final endHour = settings.quietHoursEndHour ?? 7;
    final hasSameQuietHour = quietEnabled && startHour == endHour;
    final inQuietNow = settings.isInQuietHours();
    final showWebPushCard = widget.webPushService.isSupported &&
        _pushConfigEnabled &&
        _pushPublicKey != null &&
        _pushPublicKey!.isNotEmpty;
    final isPushDenied = _pushPermission == 'denied';
    final isPushActive = !isPushDenied &&
        _pushPermission == 'granted' &&
        _pushSubscription != null;
    final pushStatusText = isPushDenied
        ? 'Trình duyệt đang chặn thông báo — hãy bật lại trong cài đặt trang web'
        : isPushActive
            ? 'Đang bật trên trình duyệt này'
            : 'Chưa bật';

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.tune_rounded,
                color: colorScheme.primary,
                size: 22,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Cài đặt thông báo',
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
              IconButton(
                tooltip: 'Đóng',
                onPressed: widget.onClose,
                icon: const Icon(Icons.close, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (showWebPushCard) ...[
            Material(
              color: colors.surfaceElevated,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: colorScheme.outline),
              ),
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Thông báo đẩy trình duyệt',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      pushStatusText,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    value: isPushActive,
                    onChanged: (_isUpdatingPush || isPushDenied)
                        ? null
                        : _toggleWebPush,
                  ),
                  if (_pushError != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      _pushError!,
                      style: TextStyle(
                        fontSize: 12,
                        color: colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          Material(
            color: colors.surfaceElevated,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: colorScheme.outline),
            ),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Text(
                        'Giờ yên tĩnh',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      if (inQuietNow)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color:
                                colorScheme.primary.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            'Đang bật',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: colorScheme.primary,
                            ),
                          ),
                        ),
                    ],
                  ),
                  subtitle: Text(
                    !quietEnabled
                        ? 'Tạm ẩn thông báo trong khung giờ nghỉ ngơi'
                        : hasSameQuietHour
                            ? 'Giờ bắt đầu và kết thúc cần khác nhau'
                            : 'Tạm ẩn thông báo từ ${_formatHour(startHour)} đến ${_formatHour(endHour)}',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: hasSameQuietHour
                          ? colorScheme.error
                          : AppTheme.textSecondary,
                    ),
                  ),
                  value: quietEnabled,
                  onChanged: (enabled) {
                    _showQuietHoursAdjustedHelper = false;
                    if (enabled) {
                      final safeEnd = endHour == startHour
                          ? (startHour + 1) % 24
                          : endHour;
                      _applySettings(
                        settings.copyWith(
                          quietHoursStartHour: startHour,
                          quietHoursEndHour: safeEnd,
                        ),
                      );
                    } else {
                      _applySettings(
                        settings.copyWith(clearQuietHours: true),
                      );
                    }
                  },
                ),
                if (quietEnabled) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          key: ValueKey<String>('quiet-hours-start-$startHour'),
                          initialValue: startHour,
                          isDense: true,
                          decoration: const InputDecoration(
                            labelText: 'Bắt đầu',
                          ),
                          items: [
                            for (var h = 0; h < 24; h++)
                              DropdownMenuItem(
                                value: h,
                                child: Text(_formatHour(h)),
                              ),
                          ],
                          onChanged: (value) {
                            if (value == null) return;
                            final adjusted = value == endHour;
                            final nextEnd =
                                adjusted ? (value + 1) % 24 : endHour;
                            _showQuietHoursAdjustedHelper = adjusted;
                            _applySettings(
                              settings.copyWith(
                                quietHoursStartHour: value,
                                quietHoursEndHour: nextEnd,
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          key: ValueKey<String>('quiet-hours-end-$endHour'),
                          initialValue: endHour,
                          isDense: true,
                          decoration: const InputDecoration(
                            labelText: 'Kết thúc',
                          ),
                          items: [
                            for (var h = 0; h < 24; h++)
                              DropdownMenuItem(
                                value: h,
                                child: Text(_formatHour(h)),
                              ),
                          ],
                          onChanged: (value) {
                            if (value == null) return;
                            final adjusted = value == startHour;
                            final nextEnd =
                                adjusted ? (startHour + 1) % 24 : value;
                            _showQuietHoursAdjustedHelper = adjusted;
                            _applySettings(
                              settings.copyWith(
                                quietHoursStartHour: startHour,
                                quietHoursEndHour: nextEnd,
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                  if (_showQuietHoursAdjustedHelper || hasSameQuietHour) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Giờ bắt đầu và kết thúc cần khác nhau',
                      style: TextStyle(
                        fontSize: 12,
                        color: hasSameQuietHour
                            ? colorScheme.error
                            : AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ],
              ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Nhận thông báo theo nhóm',
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
          ),
          const SizedBox(height: 8),
          Material(
            color: colors.surfaceElevated,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: colorScheme.outline),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < widget.mutableCategories.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  Builder(
                    builder: (context) {
                      final cat = widget.mutableCategories[i];
                      final isMuted = settings.mutedNotificationTypes
                          .contains(cat.key);
                      return SwitchListTile(
                        dense: true,
                        title: Text(
                          cat.label,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          isMuted
                              ? 'Đã tắt nhóm này'
                              : 'Đang nhận thông báo',
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                        value: !isMuted,
                        onChanged: (enabled) {
                          final next = List<String>.from(
                            settings.mutedNotificationTypes,
                          );
                          if (enabled) {
                            next.remove(cat.key);
                          } else {
                            if (!next.contains(cat.key)) {
                              next.add(cat.key);
                            }
                          }
                          _applySettings(
                            settings.copyWith(
                              mutedNotificationTypes: next,
                            ),
                          );
                        },
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
