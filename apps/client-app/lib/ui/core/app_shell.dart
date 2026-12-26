import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_dependencies.dart';
import '../../core/connectivity_monitor.dart';
import '../../core/platform/platform_info.dart';
import '../../data/repositories/catalog_repository.dart';
import '../../data/repositories/playback_repository.dart';
import '../../data/repositories/profile_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/services/pwa_install_service.dart';
import '../../data/services/realtime_events_service.dart';
import '../../domain/models/app_settings.dart';
import '../../domain/models/playback_models.dart';
import '../app_router.dart';
import 'app_brand_logo.dart';
import 'app_haptics.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'command_palette_dialog.dart';
import 'hover_preview_card.dart';
import 'keyboard_shortcuts_dialog.dart';
import 'tv_focus_utils.dart';

class _GlobalOverlayHostScope extends InheritedWidget {
  const _GlobalOverlayHostScope({
    required super.child,
  });

  @override
  bool updateShouldNotify(_GlobalOverlayHostScope oldWidget) => false;
}

class GlobalOverlayHost extends StatefulWidget {
  const GlobalOverlayHost({
    super.key,
    required this.router,
    required this.child,
    this.dependencies,
    this.connectivityMonitor,
    this.realtimeEventsService,
    this.pwaInstallService,
    this.catalogRepository,
    this.profileRepository,
    this.settingsRepository,
  });

  final GoRouter router;
  final Widget child;
  final AppDependencies? dependencies;
  final ConnectivityMonitor? connectivityMonitor;
  final RealtimeEventsService? realtimeEventsService;
  final PwaInstallService? pwaInstallService;
  final CatalogRepository? catalogRepository;
  final ProfileRepository? profileRepository;
  final SettingsRepository? settingsRepository;

  static bool isMountedAbove(BuildContext context) {
    return context
            .getElementForInheritedWidgetOfExactType<_GlobalOverlayHostScope>() !=
        null;
  }

  @override
  State<GlobalOverlayHost> createState() => _GlobalOverlayHostState();
}

class _GlobalOverlayHostState extends State<GlobalOverlayHost> {
  StreamSubscription<RealtimeEvent>? _realtimeSub;
  StreamSubscription<PlaybackHandoffEvent>? _handoffSub;
  Timer? _toastDismissTimer;
  Timer? _handoffDismissTimer;
  _RealtimeToastData? _activeToast;
  PlaybackHandoffEvent? _activeHandoff;
  bool _pwaUpdateBannerDismissed = false;
  bool _isCommandPaletteOpen = false;
  bool _isKeyboardShortcutsOpen = false;
  bool _isWatchRoute = false;

  ConnectivityMonitor get _connectivityMonitor =>
      widget.connectivityMonitor ??
      widget.dependencies?.connectivityMonitor ??
      ConnectivityMonitor.global;

  RealtimeEventsService? get _realtimeEventsService =>
      widget.realtimeEventsService ??
      widget.dependencies?.realtimeEventsService ??
      RealtimeEventsService.global;

  PwaInstallService get _pwaInstallService =>
      widget.pwaInstallService ??
      widget.dependencies?.pwaInstallService ??
      PwaInstallService.shared;

  CatalogRepository? get _catalogRepository =>
      widget.catalogRepository ?? widget.dependencies?.catalogRepository;

  ProfileRepository? get _profileRepository =>
      widget.profileRepository ?? widget.dependencies?.profileRepository;

  SettingsRepository? get _settingsRepository =>
      widget.settingsRepository ?? widget.dependencies?.settingsRepository;

  static bool _isWatchPath(String path) {
    final clean =
        path.length > 1 ? path.replaceFirst(RegExp(r'/+$'), '') : path;
    return clean == '/watch' || clean.startsWith('/watch/');
  }

  @override
  void initState() {
    super.initState();
    _isWatchRoute = _readIsWatchRoute();
    widget.router.routerDelegate.addListener(_handleRouterChanged);
    _bindRealtimeEvents();
  }

  @override
  void didUpdateWidget(covariant GlobalOverlayHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.router != widget.router) {
      oldWidget.router.routerDelegate.removeListener(_handleRouterChanged);
      widget.router.routerDelegate.addListener(_handleRouterChanged);
      _isWatchRoute = _readIsWatchRoute();
    }
    final oldService = oldWidget.realtimeEventsService ??
        oldWidget.dependencies?.realtimeEventsService;
    final nextService = widget.realtimeEventsService ??
        widget.dependencies?.realtimeEventsService;
    if (oldService != nextService) {
      _unbindRealtimeEvents();
      _bindRealtimeEvents();
    }
    final oldPwa =
        oldWidget.pwaInstallService ?? oldWidget.dependencies?.pwaInstallService;
    final nextPwa =
        widget.pwaInstallService ?? widget.dependencies?.pwaInstallService;
    if (oldPwa != nextPwa) {
      _pwaUpdateBannerDismissed = false;
    }
  }

  bool _readIsWatchRoute() {
    final path = widget.router.routerDelegate.currentConfiguration.uri.path;
    return _isWatchPath(path);
  }

  void _handleRouterChanged() {
    HoverPreviewController.instance.dismiss();
    final nextIsWatch = _readIsWatchRoute();
    if (nextIsWatch != _isWatchRoute && mounted) {
      setState(() => _isWatchRoute = nextIsWatch);
    }
  }

  void _bindRealtimeEvents() {
    final service = _realtimeEventsService;
    if (service == null) return;
    _realtimeSub = service.events.listen(_handleRealtimeEvent);
    _handoffSub = service.handoffEvents.listen(_handleHandoffEvent);
  }

  void _unbindRealtimeEvents() {
    _realtimeSub?.cancel();
    _realtimeSub = null;
    _handoffSub?.cancel();
    _handoffSub = null;
  }

  void _handleRealtimeEvent(RealtimeEvent event) {
    if (!mounted || event.type != 'notification') return;
    if (_shouldSuppressNotificationToast(event, _settingsRepository?.current)) {
      return;
    }
    final toast = _parseRealtimeToast(event);
    if (toast == null) return;

    _toastDismissTimer?.cancel();
    setState(() => _activeToast = toast);
    _toastDismissTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted) return;
      setState(() => _activeToast = null);
    });
  }

  void _handleHandoffEvent(PlaybackHandoffEvent event) {
    if (!mounted || event.titleSlug.trim().isEmpty) return;
    _handoffDismissTimer?.cancel();
    setState(() => _activeHandoff = event);
    _handoffDismissTimer = Timer(const Duration(seconds: 20), () {
      if (!mounted) return;
      setState(() => _activeHandoff = null);
    });
  }

  void _dismissToast() {
    _toastDismissTimer?.cancel();
    _toastDismissTimer = null;
    if (_activeToast != null && mounted) {
      setState(() => _activeToast = null);
    }
  }

  void _dismissHandoff() {
    _handoffDismissTimer?.cancel();
    _handoffDismissTimer = null;
    if (_activeHandoff != null && mounted) {
      setState(() => _activeHandoff = null);
    }
  }

  void _navigateToRoute(String route) {
    if (isShellBranchPath(route)) {
      widget.router.go(route);
    } else {
      widget.router.push(route);
    }
  }

  void _openDownloads() {
    widget.router.go('/library?tab=3');
  }

  void _openSearch() {
    if (_isCommandPaletteOpen ||
        _isKeyboardShortcutsOpen ||
        _isWatchRoute ||
        !mounted) {
      return;
    }
    final rootNavigator = widget.router.routerDelegate.navigatorKey.currentState;
    if (_hasActiveModalOverlay(rootNavigator?.overlay?.context, rootNavigator)) {
      return;
    }
    widget.router.go('/search');
  }

  void _openHandoff(PlaybackHandoffEvent event) {
    _dismissHandoff();
    final resumeSeconds = event.positionSeconds.round();
    final route = buildWatchRoute(
      event.titleSlug,
      episodeId: event.episodeId,
      sourceId: event.sourceId,
      resumeSeconds: resumeSeconds > 0 ? resumeSeconds : null,
    );
    if (_isWatchRoute) {
      widget.router.pushReplacement(route);
    } else {
      _navigateToRoute(route);
    }
  }

  void _openToastDestination(_RealtimeToastData toast) {
    _dismissToast();
    _navigateToRoute(_resolveToastDestination(toast.actionUrl));
  }

  Future<void> _openCommandPalette() async {
    if (_isCommandPaletteOpen ||
        _isKeyboardShortcutsOpen ||
        _isWatchRoute ||
        !mounted) {
      return;
    }
    final rootNavigator = widget.router.routerDelegate.navigatorKey.currentState;
    final dialogContext = rootNavigator?.overlay?.context;
    if (dialogContext == null || !dialogContext.mounted) return;
    if (_hasActiveModalOverlay(dialogContext, rootNavigator)) return;
    HoverPreviewController.instance.dismiss();
    var openShortcutsAfterClose = false;
    _isCommandPaletteOpen = true;
    try {
      await showCommandPaletteDialog(
        context: dialogContext,
        catalogRepository: _catalogRepository,
        profileRepository: _profileRepository,
        settingsRepository: _settingsRepository,
        onNavigate: _navigateToRoute,
        onOpenShortcuts: () {
          openShortcutsAfterClose = true;
        },
      );
    } finally {
      _isCommandPaletteOpen = false;
    }
    if (openShortcutsAfterClose && mounted) {
      await _openKeyboardShortcuts(skipModalOverlayCheck: true);
    }
  }

  Future<void> _openKeyboardShortcuts({
    bool skipModalOverlayCheck = false,
  }) async {
    if (_isKeyboardShortcutsOpen ||
        _isCommandPaletteOpen ||
        _isWatchRoute ||
        !mounted) {
      return;
    }
    final rootNavigator = widget.router.routerDelegate.navigatorKey.currentState;
    final dialogContext = rootNavigator?.overlay?.context;
    if (dialogContext == null || !dialogContext.mounted) return;
    if (!skipModalOverlayCheck &&
        _hasActiveModalOverlay(dialogContext, rootNavigator)) {
      return;
    }
    HoverPreviewController.instance.dismiss();
    _isKeyboardShortcutsOpen = true;
    try {
      await showKeyboardShortcutsDialog(dialogContext);
    } finally {
      _isKeyboardShortcutsOpen = false;
    }
  }

  @override
  void dispose() {
    widget.router.routerDelegate.removeListener(_handleRouterChanged);
    _toastDismissTimer?.cancel();
    _handoffDismissTimer?.cancel();
    _unbindRealtimeEvents();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isWatchRoute = _isWatchRoute;
    final content = Stack(
      fit: StackFit.expand,
      children: [
        Column(
          children: [
            if (!isWatchRoute) ...[
              _buildOfflineBannerWidget(
                context,
                monitor: _connectivityMonitor,
                onOpenDownloads: _openDownloads,
              ),
              _buildPwaUpdateBannerWidget(
                context,
                pwaService: _pwaInstallService,
                dismissed: _pwaUpdateBannerDismissed,
                onDismiss: () {
                  setState(() => _pwaUpdateBannerDismissed = true);
                },
              ),
            ],
            Expanded(child: widget.child),
          ],
        ),
        _buildRealtimeOverlayStack(
          context,
          toast: isWatchRoute ? null : _activeToast,
          handoff: _activeHandoff,
          onDismissToast: _dismissToast,
          onOpenToast: _openToastDestination,
          onDismissHandoff: _dismissHandoff,
          onOpenHandoff: _openHandoff,
        ),
      ],
    );

    return _GlobalOverlayHostScope(
      child: CallbackShortcuts(
        bindings: isWatchRoute
            ? const <ShortcutActivator, VoidCallback>{}
            : <ShortcutActivator, VoidCallback>{
                const SingleActivator(LogicalKeyboardKey.keyK, control: true):
                    _openCommandPalette,
                const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
                    _openCommandPalette,
                const SingleActivator(LogicalKeyboardKey.slash, control: true):
                    _openKeyboardShortcuts,
                const SingleActivator(LogicalKeyboardKey.slash, meta: true):
                    _openKeyboardShortcuts,
                const QuestionMarkShortcutActivator(): _openKeyboardShortcuts,
                const SingleActivator(LogicalKeyboardKey.find): _openSearch,
              },
        child: content,
      ),
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    this.navigationShell,
    this.location,
    this.child,
    this.onReselectHome,
    this.connectivityMonitor,
    this.realtimeEventsService,
    this.pwaInstallService,
    this.catalogRepository,
    this.profileRepository,
    this.settingsRepository,
    this.playbackRepository,
  });

  final StatefulNavigationShell? navigationShell;
  final String? location;
  final Widget? child;
  final VoidCallback? onReselectHome;
  final ConnectivityMonitor? connectivityMonitor;
  final RealtimeEventsService? realtimeEventsService;
  final PwaInstallService? pwaInstallService;
  final CatalogRepository? catalogRepository;
  final ProfileRepository? profileRepository;
  final SettingsRepository? settingsRepository;
  final PlaybackRepository? playbackRepository;

  @override
  State<AppShell> createState() => _AppShellState();
}

bool _hasActivePopupRoute(NavigatorState? navigator) {
  if (navigator == null || !navigator.mounted) return false;
  Route<dynamic>? topRoute;
  navigator.popUntil((route) {
    topRoute = route;
    return true;
  });
  final route = topRoute;
  return route is PopupRoute && route.isActive;
}

bool _hasActiveModalOverlay(
  BuildContext? hostContext,
  NavigatorState? rootNavigator,
) {
  if (_hasActivePopupRoute(rootNavigator)) return true;
  final focusContext = FocusManager.instance.primaryFocus?.context;
  if (focusContext != null && focusContext.mounted) {
    final focusedRoute = ModalRoute.of(focusContext);
    if (focusedRoute is PopupRoute && focusedRoute.isActive) return true;
    final focusNavigator = Navigator.maybeOf(focusContext);
    if (focusNavigator != null &&
        focusNavigator != rootNavigator &&
        _hasActivePopupRoute(focusNavigator)) {
      return true;
    }
  }
  if (hostContext != null && hostContext.mounted) {
    final currentRoute = ModalRoute.of(hostContext);
    if (currentRoute != null && !currentRoute.isCurrent) {
      return true;
    }
  }
  return false;
}

class _RealtimeToastData {
  const _RealtimeToastData({
    required this.id,
    required this.title,
    required this.body,
    required this.category,
    this.actionUrl,
  });

  final String id;
  final String title;
  final String body;
  final String category;
  final String? actionUrl;
}

bool _shouldSuppressNotificationToast(
  RealtimeEvent event,
  AppSettings? settings,
) {
  if (settings == null) return false;
  if (settings.isInQuietHours()) return true;
  if (settings.mutedNotificationTypes.isEmpty) return false;
  final muted = settings.mutedNotificationTypes
      .map((entry) => entry.trim().toLowerCase())
      .where((entry) => entry.isNotEmpty)
      .toSet();
  if (muted.isEmpty) return false;
  final candidates = <Object?>[
    event.data['notificationType'],
    event.data['notification_type'],
    event.data['category'],
    event.data['type'],
  ];
  for (final candidate in candidates) {
    final normalized = candidate?.toString().trim().toLowerCase();
    if (normalized != null &&
        normalized.isNotEmpty &&
        muted.contains(normalized)) {
      return true;
    }
  }
  return false;
}

_RealtimeToastData? _parseRealtimeToast(RealtimeEvent event) {
  final title = (event.data['title'] ?? '').toString().trim();
  final body = (event.data['body'] ?? '').toString().trim();
  if (title.isEmpty && body.isEmpty) return null;
  final category = (event.data['category'] ?? 'system').toString().trim();
  final actionUrl =
      (event.data['actionUrl'] ?? event.data['action_url'])?.toString().trim();
  final id = (event.data['id'] ?? event.receivedAt.microsecondsSinceEpoch)
      .toString();
  return _RealtimeToastData(
    id: id,
    title: title.isNotEmpty ? title : 'Thông báo mới',
    body: body,
    category: category,
    actionUrl: (actionUrl != null && actionUrl.isNotEmpty) ? actionUrl : null,
  );
}

String _resolveToastDestination(String? actionUrl) {
  final raw = actionUrl?.trim();
  String? resolved;
  if (raw != null && raw.isNotEmpty) {
    final parsed = Uri.tryParse(raw);
    if (parsed != null) {
      resolved = normalizeDeepLinkUri(parsed);
    }
    if (resolved == null && raw.startsWith('/')) {
      resolved = raw;
    }
  }
  return resolved ?? '/notifications';
}

IconData _toastCategoryIcon(String category) {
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
      return Icons.notifications_active_outlined;
  }
}

Widget _buildOfflineBannerWidget(
  BuildContext context, {
  required ConnectivityMonitor monitor,
  required VoidCallback onOpenDownloads,
}) {
  final colors = AppThemeColors.of(context);
  final colorScheme = Theme.of(context).colorScheme;
  return ValueListenableBuilder<bool>(
    valueListenable: monitor.isOffline,
    builder: (context, offline, _) {
      if (!offline) {
        return const SizedBox.shrink();
      }
      return TvOverscanGuard(
        padding: EdgeInsets.fromLTRB(
          TvOverscanGuard.defaultPadding.left,
          TvOverscanGuard.defaultPadding.top,
          TvOverscanGuard.defaultPadding.right,
          0,
        ),
        child: Semantics(
          liveRegion: true,
          label: 'Không có kết nối mạng',
          child: Material(
            color: colors.surfaceElevated,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: colorScheme.outline),
                ),
              ),
              child: SafeArea(
                bottom: false,
                child: Row(
                  children: [
                    Icon(
                      Icons.wifi_off_rounded,
                      size: 18,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Không có kết nối mạng',
                        style: TextStyle(
                          color: colorScheme.onSurface,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (!kIsWeb)
                      TextButton(
                        onPressed: onOpenDownloads,
                        style: TextButton.styleFrom(
                          foregroundColor: colorScheme.primary,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text(
                          'Mở mục Tải xuống',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

Widget _buildPwaUpdateBannerWidget(
  BuildContext context, {
  required PwaInstallService pwaService,
  required bool dismissed,
  required VoidCallback onDismiss,
}) {
  final colors = AppThemeColors.of(context);
  final colorScheme = Theme.of(context).colorScheme;
  final hasOverlay = Overlay.maybeOf(context) != null;
  return ValueListenableBuilder<bool>(
    valueListenable: pwaService.updateAvailableListenable,
    builder: (context, updateAvailable, _) {
      if (!updateAvailable || dismissed) {
        return const SizedBox.shrink();
      }
      return TvOverscanGuard(
        padding: EdgeInsets.fromLTRB(
          TvOverscanGuard.defaultPadding.left,
          TvOverscanGuard.defaultPadding.top,
          TvOverscanGuard.defaultPadding.right,
          0,
        ),
        child: Semantics(
          liveRegion: true,
          label: 'Phiên bản mới đã sẵn sàng',
          child: Material(
            color: colors.surfaceElevated,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: colorScheme.primary.withValues(alpha: 0.35),
                  ),
                ),
              ),
              child: SafeArea(
                bottom: false,
                child: Row(
                  children: [
                    Icon(
                      Icons.system_update_rounded,
                      size: 18,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Phiên bản mới đã sẵn sàng',
                        style: TextStyle(
                          color: colorScheme.onSurface,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        pwaService.applyAppUpdate();
                      },
                      style: TextButton.styleFrom(
                        foregroundColor: colorScheme.primary,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text(
                        'Tải lại',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: hasOverlay ? 'Đóng' : null,
                      visualDensity: VisualDensity.compact,
                      iconSize: 16,
                      onPressed: onDismiss,
                      icon: Icon(
                        Icons.close_rounded,
                        semanticLabel: 'Đóng',
                        color: Theme.of(context).textTheme.bodySmall?.color,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

Widget _buildRealtimeOverlayStack(
  BuildContext context, {
  required _RealtimeToastData? toast,
  required PlaybackHandoffEvent? handoff,
  required VoidCallback onDismissToast,
  required ValueChanged<_RealtimeToastData> onOpenToast,
  required VoidCallback onDismissHandoff,
  required ValueChanged<PlaybackHandoffEvent> onOpenHandoff,
}) {
  final colors = AppThemeColors.of(context);
  final colorScheme = Theme.of(context).colorScheme;
  final textTheme = Theme.of(context).textTheme;
  final reduced = AppMotion.isReduced(context);
  final hasOverlay = Overlay.maybeOf(context) != null;
  final switchDuration =
      reduced ? Duration.zero : const Duration(milliseconds: 220);

  Widget buildTransition(Widget child, Animation<double> animation) {
    if (reduced) return child;
    return FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, -0.18),
          end: Offset.zero,
        ).animate(animation),
        child: child,
      ),
    );
  }

  return Positioned(
    top: 12,
    right: 16,
    left: 16,
    child: SafeArea(
      bottom: false,
      child: Align(
        alignment: Alignment.topRight,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            AnimatedSwitcher(
              duration: switchDuration,
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: buildTransition,
              child: toast == null
                  ? const SizedBox.shrink(key: ValueKey('no-realtime-toast'))
                  : TvOverscanGuard(
                      key: ValueKey('realtime-toast-${toast.id}'),
                      backgroundColor: Colors.transparent,
                      padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
                      child: Semantics(
                      liveRegion: true,
                      label: toast.body.isNotEmpty
                          ? '${toast.title}. ${toast.body}'
                          : toast.title,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 380),
                        child: Material(
                          color: colors.surfaceElevated,
                          elevation: 10,
                          shadowColor: Colors.black.withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(14),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => onOpenToast(toast),
                            child: Container(
                              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: colorScheme.primary
                                      .withValues(alpha: 0.55),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 34,
                                    height: 34,
                                    decoration: BoxDecoration(
                                      color: colorScheme.primary
                                          .withValues(alpha: 0.16),
                                      shape: BoxShape.circle,
                                    ),
                                    child: Icon(
                                      _toastCategoryIcon(toast.category),
                                      size: 18,
                                      color: colorScheme.primary,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          toast.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: colorScheme.onSurface,
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        if (toast.body.isNotEmpty) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            toast.body,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: textTheme.bodySmall
                                                ?.copyWith(height: 1.3),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: hasOverlay ? 'Đóng' : null,
                                    visualDensity: VisualDensity.compact,
                                    iconSize: 18,
                                    onPressed: onDismissToast,
                                    icon: Icon(
                                      Icons.close_rounded,
                                      semanticLabel: 'Đóng',
                                      color: textTheme.bodySmall?.color,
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
            if (toast != null && handoff != null) const SizedBox(height: 8),
            AnimatedSwitcher(
              duration: switchDuration,
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: buildTransition,
              child: handoff == null
                  ? const SizedBox.shrink(key: ValueKey('no-handoff-toast'))
                  : TvOverscanGuard(
                      key: ValueKey(
                        'handoff-toast-${handoff.handoffId.isNotEmpty ? handoff.handoffId : handoff.titleSlug}',
                      ),
                      backgroundColor: Colors.transparent,
                      padding: EdgeInsets.fromLTRB(
                        24,
                        toast == null ? 12 : 0,
                        24,
                        0,
                      ),
                      child: _buildHandoffPromptCardWidget(
                        event: handoff,
                        colors: colors,
                        colorScheme: colorScheme,
                        textTheme: textTheme,
                        hasOverlay: hasOverlay,
                        onDismiss: onDismissHandoff,
                        onOpen: () => onOpenHandoff(handoff),
                      ),
                    ),
            ),
          ],
        ),
      ),
    ),
  );
}

Widget _buildHandoffPromptCardWidget({
  required PlaybackHandoffEvent event,
  required AppThemeColors colors,
  required ColorScheme colorScheme,
  required TextTheme textTheme,
  required bool hasOverlay,
  required VoidCallback onDismiss,
  required VoidCallback onOpen,
}) {
  final titleDisplay = (event.titleName?.trim().isNotEmpty == true)
      ? event.titleName!.trim()
      : event.titleSlug;
  final senderDisplay = (event.senderDeviceName?.trim().isNotEmpty == true)
      ? event.senderDeviceName!.trim()
      : 'thiết bị khác';
  final timeDisplay = formatDurationShort(event.positionSeconds.round());
  final headline = 'Tiếp tục xem $titleDisplay';
  final subtitle = 'Từ $senderDisplay • $timeDisplay';

  return Semantics(
    key: ValueKey(
      'handoff-toast-${event.handoffId.isNotEmpty ? event.handoffId : event.titleSlug}',
    ),
    liveRegion: true,
    label: '$headline. $subtitle',
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 400),
      child: Material(
        color: colors.surfaceElevated,
        elevation: 12,
        shadowColor: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: colorScheme.primary.withValues(alpha: 0.65),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: colorScheme.primary.withValues(alpha: 0.16),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.devices_rounded,
                      size: 18,
                      color: colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          headline,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colorScheme.onSurface,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodySmall?.copyWith(height: 1.3),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: hasOverlay ? 'Đóng' : null,
                    visualDensity: VisualDensity.compact,
                    iconSize: 18,
                    onPressed: onDismiss,
                    icon: Icon(
                      Icons.close_rounded,
                      semanticLabel: 'Đóng',
                      color: textTheme.bodySmall?.color,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  FilledButton.icon(
                    onPressed: onOpen,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 34),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 6,
                      ),
                      textStyle: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    icon: const Icon(Icons.play_arrow_rounded, size: 17),
                    label: const Text('Xem ngay'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _AppShellState extends State<AppShell> {
  final FocusScopeNode _navFocusScopeNode = FocusScopeNode();
  final FocusScopeNode _contentFocusScopeNode = FocusScopeNode();

  StreamSubscription<RealtimeEvent>? _realtimeSub;
  StreamSubscription<PlaybackHandoffEvent>? _handoffSub;
  Timer? _toastDismissTimer;
  Timer? _handoffDismissTimer;
  _RealtimeToastData? _activeToast;
  PlaybackHandoffEvent? _activeHandoff;
  bool _pwaUpdateBannerDismissed = false;
  bool _isCommandPaletteOpen = false;
  bool _isKeyboardShortcutsOpen = false;
  bool _delegatedToRootOverlay = false;

  static const _destinations = <_NavDestination>[
    _NavDestination(
      path: '/',
      label: 'Khám phá',
      icon: Icons.home_outlined,
      selectedIcon: Icons.home,
    ),
    _NavDestination(
      path: '/shorts',
      label: 'Shorts',
      icon: Icons.play_circle_outline_rounded,
      selectedIcon: Icons.play_circle_rounded,
    ),
    _NavDestination(
      path: '/search',
      label: 'Tìm kiếm',
      icon: Icons.search_outlined,
      selectedIcon: Icons.search,
    ),
    _NavDestination(
      path: '/library',
      label: 'Thư viện',
      icon: Icons.video_library_outlined,
      selectedIcon: Icons.video_library,
    ),
    _NavDestination(
      path: '/account',
      label: 'Tài khoản',
      icon: Icons.person_outline,
      selectedIcon: Icons.person,
    ),
  ];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final delegated = GlobalOverlayHost.isMountedAbove(context);
    if (delegated != _delegatedToRootOverlay) {
      _delegatedToRootOverlay = delegated;
      if (delegated) {
        _unbindRealtimeEvents();
        _toastDismissTimer?.cancel();
        _handoffDismissTimer?.cancel();
        _activeToast = null;
        _activeHandoff = null;
      } else {
        _bindRealtimeEvents();
      }
    } else if (!delegated && _realtimeSub == null && _handoffSub == null) {
      _bindRealtimeEvents();
    }
  }

  @override
  void didUpdateWidget(covariant AppShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_delegatedToRootOverlay &&
        oldWidget.realtimeEventsService != widget.realtimeEventsService) {
      _unbindRealtimeEvents();
      _bindRealtimeEvents();
    }
    if (oldWidget.pwaInstallService != widget.pwaInstallService) {
      _pwaUpdateBannerDismissed = false;
    }
  }

  void _bindRealtimeEvents() {
    final service =
        widget.realtimeEventsService ?? RealtimeEventsService.global;
    if (service == null) return;
    _realtimeSub = service.events.listen(_handleRealtimeEvent);
    _handoffSub = service.handoffEvents.listen(_handleHandoffEvent);
  }

  void _unbindRealtimeEvents() {
    _realtimeSub?.cancel();
    _realtimeSub = null;
    _handoffSub?.cancel();
    _handoffSub = null;
  }

  void _handleRealtimeEvent(RealtimeEvent event) {
    if (!mounted || _delegatedToRootOverlay || event.type != 'notification') {
      return;
    }
    if (_shouldSuppressNotificationToast(
      event,
      widget.settingsRepository?.current,
    )) {
      return;
    }
    final toast = _parseRealtimeToast(event);
    if (toast == null) return;

    _toastDismissTimer?.cancel();
    setState(() => _activeToast = toast);
    _toastDismissTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted) return;
      setState(() => _activeToast = null);
    });
  }

  void _handleHandoffEvent(PlaybackHandoffEvent event) {
    if (!mounted ||
        _delegatedToRootOverlay ||
        event.titleSlug.trim().isEmpty) {
      return;
    }
    _handoffDismissTimer?.cancel();
    setState(() => _activeHandoff = event);
    _handoffDismissTimer = Timer(const Duration(seconds: 20), () {
      if (!mounted) return;
      setState(() => _activeHandoff = null);
    });
  }

  void _dismissToast() {
    _toastDismissTimer?.cancel();
    _toastDismissTimer = null;
    if (_activeToast != null && mounted) {
      setState(() => _activeToast = null);
    }
  }

  void _dismissHandoff() {
    _handoffDismissTimer?.cancel();
    _handoffDismissTimer = null;
    if (_activeHandoff != null && mounted) {
      setState(() => _activeHandoff = null);
    }
  }

  void _openHandoff(PlaybackHandoffEvent event) {
    _dismissHandoff();
    final resumeSeconds = event.positionSeconds.round();
    final route = buildWatchRoute(
      event.titleSlug,
      episodeId: event.episodeId,
      sourceId: event.sourceId,
      resumeSeconds: resumeSeconds > 0 ? resumeSeconds : null,
    );
    navigateAppRoute(context, route);
  }

  void _openToastDestination(_RealtimeToastData toast) {
    _dismissToast();
    navigateAppRoute(context, _resolveToastDestination(toast.actionUrl));
  }

  @override
  void dispose() {
    _toastDismissTimer?.cancel();
    _handoffDismissTimer?.cancel();
    _unbindRealtimeEvents();
    _navFocusScopeNode.dispose();
    _contentFocusScopeNode.dispose();
    super.dispose();
  }

  int _selectedIndex() {
    if (widget.navigationShell != null) {
      return widget.navigationShell!.currentIndex;
    }
    final loc = widget.location ?? '/';
    if (loc == '/') return 0;
    if (loc.startsWith('/shorts')) return 1;
    if (loc.startsWith('/search')) return 2;
    if (loc.startsWith('/library') || loc.startsWith('/downloads')) {
      return 3;
    }
    if (loc.startsWith('/account') ||
        loc.startsWith('/plans') ||
        loc.startsWith('/rewards') ||
        loc.startsWith('/admin') ||
        loc.startsWith('/support')) {
      return 4;
    }
    return 0;
  }

  void _onSelect(BuildContext context, int index) {
    HoverPreviewController.instance.dismiss();
    final shell = widget.navigationShell;
    if (shell != null) {
      if (index == 0 && shell.currentIndex == 0) {
        widget.onReselectHome?.call();
      }
      shell.goBranch(
        index,
        initialLocation: index == shell.currentIndex,
      );
      return;
    }
    if (index == 0 && (widget.location ?? '/') == '/') {
      widget.onReselectHome?.call();
      return;
    }
    context.go(_destinations[index].path);
  }

  void _openSearch() {
    if (_isCommandPaletteOpen || _isKeyboardShortcutsOpen || !mounted) return;
    final rootNavigator = Navigator.maybeOf(context, rootNavigator: true);
    if (_hasActiveModalOverlay(context, rootNavigator)) return;
    final shell = widget.navigationShell;
    if (shell != null) {
      shell.goBranch(2);
    } else {
      context.go('/search');
    }
  }

  Future<void> _openCommandPalette() async {
    if (_isCommandPaletteOpen || _isKeyboardShortcutsOpen || !mounted) return;
    final rootNavigator = Navigator.maybeOf(context, rootNavigator: true);
    if (_hasActiveModalOverlay(context, rootNavigator)) return;
    HoverPreviewController.instance.dismiss();
    var openShortcutsAfterClose = false;
    _isCommandPaletteOpen = true;
    try {
      await showCommandPaletteDialog(
        context: context,
        catalogRepository: widget.catalogRepository,
        profileRepository: widget.profileRepository,
        settingsRepository: widget.settingsRepository,
        onOpenShortcuts: () {
          openShortcutsAfterClose = true;
        },
      );
    } finally {
      _isCommandPaletteOpen = false;
    }
    if (openShortcutsAfterClose && mounted) {
      await _openKeyboardShortcuts(skipModalOverlayCheck: true);
    }
  }

  Future<void> _openKeyboardShortcuts({
    bool skipModalOverlayCheck = false,
  }) async {
    if (_isKeyboardShortcutsOpen || _isCommandPaletteOpen || !mounted) return;
    final rootNavigator = Navigator.maybeOf(context, rootNavigator: true);
    if (!skipModalOverlayCheck &&
        _hasActiveModalOverlay(context, rootNavigator)) {
      return;
    }
    HoverPreviewController.instance.dismiss();
    _isKeyboardShortcutsOpen = true;
    try {
      await showKeyboardShortcutsDialog(context);
    } finally {
      _isKeyboardShortcutsOpen = false;
    }
  }

  void _focusScopeTarget(FocusScopeNode targetNode) {
    if (targetNode.focusedChild != null) {
      targetNode.requestFocus();
      return;
    }
    final descendants = targetNode.traversalDescendants.toList(growable: false);
    if (descendants.isNotEmpty) {
      descendants.first.requestFocus();
    } else {
      targetNode.requestFocus();
    }
  }

  Widget _wrapDirectionalScope({
    required FocusScopeNode node,
    required TraversalDirection escapeDirection,
    required FocusScopeNode targetNode,
    required Widget child,
  }) {
    return FocusTraversalGroup(
      child: Actions(
        actions: <Type, Action<Intent>>{
          DirectionalFocusIntent: CallbackAction<DirectionalFocusIntent>(
            onInvoke: (intent) {
              final moved =
                  FocusManager.instance.primaryFocus?.focusInDirection(
                        intent.direction,
                      ) ??
                      false;
              if (!moved && intent.direction == escapeDirection) {
                _focusScopeTarget(targetNode);
                return true;
              }
              return moved;
            },
          ),
        },
        child: FocusScope(
          node: node,
          child: child,
        ),
      ),
    );
  }

  void _openDownloads() {
    context.go('/library?tab=3');
  }

  @override
  Widget build(BuildContext context) {
    final selectedIndex = _selectedIndex();
    final isDesktop = MediaQuery.sizeOf(context).width >= 720;
    final isTv = PlatformInfo.isAndroidTv;
    final colorScheme = Theme.of(context).colorScheme;
    final secondaryTextColor =
        Theme.of(context).textTheme.bodySmall?.color ??
            colorScheme.onSurface.withValues(alpha: 0.65);
    final delegated = _delegatedToRootOverlay;
    final connectivityMonitor =
        widget.connectivityMonitor ?? ConnectivityMonitor.global;
    final pwaService = widget.pwaInstallService ?? PwaInstallService.shared;

    final contentChild = _wrapDirectionalScope(
      node: _contentFocusScopeNode,
      escapeDirection:
          isDesktop ? TraversalDirection.left : TraversalDirection.down,
      targetNode: _navFocusScopeNode,
      child: widget.navigationShell ?? widget.child ?? const SizedBox.shrink(),
    );

    final bodyContent = delegated
        ? contentChild
        : Column(
            children: [
              _buildOfflineBannerWidget(
                context,
                monitor: connectivityMonitor,
                onOpenDownloads: _openDownloads,
              ),
              _buildPwaUpdateBannerWidget(
                context,
                pwaService: pwaService,
                dismissed: _pwaUpdateBannerDismissed,
                onDismiss: () {
                  setState(() => _pwaUpdateBannerDismissed = true);
                },
              ),
              Expanded(child: contentChild),
            ],
          );

    final scaffold = isDesktop
        ? Scaffold(
            body: SafeArea(
              top: false,
              bottom: false,
              child: Padding(
                padding: isTv ? TvOverscanGuard.defaultPadding : EdgeInsets.zero,
                child: Row(
                  children: [
                    _wrapDirectionalScope(
                      node: _navFocusScopeNode,
                      escapeDirection: TraversalDirection.right,
                      targetNode: _contentFocusScopeNode,
                      child: Theme(
                        data: Theme.of(context).copyWith(
                          focusColor: colorScheme.primary.withValues(alpha: 0.30),
                          hoverColor: colorScheme.primary.withValues(alpha: 0.14),
                        ),
                        child: NavigationRail(
                          minWidth: isTv ? 96 : null,
                          selectedIconTheme: isTv
                              ? IconThemeData(
                                  color: colorScheme.primary,
                                  size: 28,
                                )
                              : null,
                          unselectedIconTheme: isTv
                              ? IconThemeData(
                                  color: secondaryTextColor,
                                  size: 26,
                                )
                              : null,
                          selectedLabelTextStyle: isTv
                              ? TextStyle(
                                  color: colorScheme.primary,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                )
                              : null,
                          unselectedLabelTextStyle: isTv
                              ? TextStyle(
                                  color: secondaryTextColor,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                )
                              : null,
                          selectedIndex: selectedIndex,
                          onDestinationSelected: (index) {
                            if (index != selectedIndex) {
                              AppHaptics.selection();
                            }
                            _onSelect(context, index);
                          },
                          labelType: NavigationRailLabelType.all,
                          leading: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            child: Tooltip(
                              message: 'Trang chủ',
                              child: TvFocusable(
                                borderRadius: BorderRadius.circular(12),
                                ensureVisible: false,
                                scaleOnHover: 1.05,
                                trackHover: true,
                                semanticLabel: 'Trang chủ',
                                onTap: () => _onSelect(context, 0),
                                builder: (_, _, _) => const AppBrandLogo(
                                  size: 42,
                                  borderRadius: 12,
                                  showBorder: true,
                                ),
                              ),
                            ),
                          ),
                          destinations: _destinations
                              .map(
                                (d) => NavigationRailDestination(
                                  icon: _RailFocusIcon(
                                    icon: d.icon,
                                    isTv: isTv,
                                  ),
                                  selectedIcon: _RailFocusIcon(
                                    icon: d.selectedIcon,
                                    isTv: isTv,
                                  ),
                                  label: Text(d.label),
                                ),
                              )
                              .toList(growable: false),
                        ),
                      ),
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(child: bodyContent),
                  ],
                ),
              ),
            ),
          )
        : TvOverscanGuard(
            enabled: isTv,
            child: Scaffold(
              body: SafeArea(
                top: false,
                bottom: false,
                child: bodyContent,
              ),
              bottomNavigationBar: _wrapDirectionalScope(
                node: _navFocusScopeNode,
                escapeDirection: TraversalDirection.up,
                targetNode: _contentFocusScopeNode,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: colorScheme.outline)),
                  ),
                  child: NavigationBar(
                    selectedIndex: selectedIndex,
                    onDestinationSelected: (index) {
                      if (index != selectedIndex) {
                        AppHaptics.selection();
                      }
                      _onSelect(context, index);
                    },
                  destinations: _destinations
                      .map(
                        (d) => NavigationDestination(
                          icon: Icon(d.icon),
                          selectedIcon: Icon(d.selectedIcon),
                          label: d.label,
                        ),
                      )
                      .toList(growable: false),
                  ),
                ),
              ),
            ),
          );

    final shellBody = delegated
        ? scaffold
        : CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.keyK, control: true):
                  _openCommandPalette,
              const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
                  _openCommandPalette,
              const SingleActivator(LogicalKeyboardKey.slash, control: true):
                  _openKeyboardShortcuts,
              const SingleActivator(LogicalKeyboardKey.slash, meta: true):
                  _openKeyboardShortcuts,
              const QuestionMarkShortcutActivator(): _openKeyboardShortcuts,
              const SingleActivator(LogicalKeyboardKey.find): _openSearch,
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                scaffold,
                _buildRealtimeOverlayStack(
                  context,
                  toast: _activeToast,
                  handoff: _activeHandoff,
                  onDismissToast: _dismissToast,
                  onOpenToast: _openToastDestination,
                  onDismissHandoff: _dismissHandoff,
                  onOpenHandoff: _openHandoff,
                ),
              ],
            ),
          );

    return PopScope(
      canPop: selectedIndex == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && selectedIndex != 0) {
          _onSelect(context, 0);
        }
      },
      child: shellBody,
    );
  }
}

class _RailFocusIcon extends StatelessWidget {
  const _RailFocusIcon({
    required this.icon,
    required this.isTv,
  });

  final IconData icon;
  final bool isTv;

  @override
  Widget build(BuildContext context) {
    final hasFocus = Focus.maybeOf(context)?.hasFocus ?? false;
    if (!hasFocus) return Icon(icon);
    final colorScheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: colorScheme.primary,
          width: isTv ? 2.0 : 1.6,
        ),
        color: colorScheme.primary.withValues(alpha: 0.16),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
        child: Icon(icon, color: colorScheme.primary),
      ),
    );
  }
}

class _NavDestination {
  const _NavDestination({
    required this.path,
    required this.label,
    required this.icon,
    required this.selectedIcon,
  });

  final String path;
  final String label;
  final IconData icon;
  final IconData selectedIcon;
}
