import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/commercial_repository.dart';
import '../../../domain/models/commercial_models.dart';
import '../../app_router.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/skeleton_box.dart';
import '../../core/user_error_formatter.dart';

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({
    super.key,
    required this.commercialRepository,
    this.activityBus,
  });

  final CommercialRepository commercialRepository;
  final UserActivityBus? activityBus;

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  bool _isLoading = true;
  bool _isMarkingAll = false;
  String? _errorMessage;
  List<AppNotificationItem> _items = const [];
  int _unreadCount = 0;
  int _lastNotificationsVersion = 0;

  @override
  void initState() {
    super.initState();
    _lastNotificationsVersion = widget.activityBus?.notificationsVersion ?? 0;
    widget.activityBus?.addListener(_onActivityBusChanged);
    _load();
  }

  @override
  void didUpdateWidget(covariant NotificationsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activityBus != widget.activityBus) {
      oldWidget.activityBus?.removeListener(_onActivityBusChanged);
      _lastNotificationsVersion = widget.activityBus?.notificationsVersion ?? 0;
      widget.activityBus?.addListener(_onActivityBusChanged);
    }
  }

  @override
  void dispose() {
    widget.activityBus?.removeListener(_onActivityBusChanged);
    super.dispose();
  }

  void _onActivityBusChanged() {
    final bus = widget.activityBus;
    if (!mounted || bus == null) return;
    if (bus.notificationsVersion != _lastNotificationsVersion) {
      _lastNotificationsVersion = bus.notificationsVersion;
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      final res = await widget.commercialRepository.fetchNotifications();
      if (!mounted) return;
      setState(() {
        _items = res.items;
        _unreadCount = res.unreadCount;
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

  Future<void> _markAllRead() async {
    if (_isMarkingAll || _unreadCount == 0) return;
    setState(() => _isMarkingAll = true);
    try {
      await widget.commercialRepository.markAllNotificationsRead();
      if (!mounted) return;
      setState(() {
        _items = _items
            .map((e) => e.copyWith(isRead: true))
            .toList(growable: false);
        _unreadCount = 0;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(formatUserError(e))),
      );
    } finally {
      if (mounted) {
        setState(() => _isMarkingAll = false);
      }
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
    if (!item.isRead) {
      setState(() {
        _items = _items
            .map((e) => e.id == item.id ? e.copyWith(isRead: true) : e)
            .toList(growable: false);
        _unreadCount = _items.where((e) => !e.isRead).length;
      });
      try {
        await widget.commercialRepository.markNotificationRead(item.id);
      } catch (_) {}
    }

    if (!mounted) return;
    final route = _resolveAppRoute(item.actionUrl);
    if (route != null) {
      navigateAppRoute(context, route);
    }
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

    return Center(
      key: const ValueKey('notifications-list'),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: _items.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final item = _items[index];
              final colors = AppThemeColors.of(context);
              return Semantics(
                container: true,
                child: AnimatedContainer(
                  duration: AppMotion.duration(context, AppMotion.medium),
                  curve: AppMotion.easeOut,
                  decoration: BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: item.isRead
                          ? AppTheme.borderSubtle
                          : colors.primary.withValues(alpha: 0.55),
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
                            : colors.primary.withValues(alpha: 0.16),
                        child: Icon(
                          _categoryIcon(item.category),
                          color: item.isRead
                              ? AppTheme.textSecondary
                              : colors.primary,
                        ),
                      ),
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
                              margin: const EdgeInsets.only(left: 8),
                              decoration: BoxDecoration(
                                color: colors.primary,
                                shape: BoxShape.circle,
                              ),
                            ),
                        ],
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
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
                                  color: item.category == 'comment_reply'
                                      ? colors.primary.withValues(alpha: 0.16)
                                      : colors.surfaceElevated,
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: item.category == 'comment_reply'
                                        ? colors.primary.withValues(alpha: 0.45)
                                        : AppTheme.borderSubtle,
                                  ),
                                ),
                                child: Text(
                                  _categoryLabel(item.category),
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: item.category == 'comment_reply'
                                        ? colors.primary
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
            },
          ),
        ),
      ),
    );
  }
}
