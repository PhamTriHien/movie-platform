import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../core/connectivity_monitor.dart';
import '../../core/platform/platform_info.dart';
import 'app_brand_logo.dart';
import 'app_theme.dart';
import 'tv_focus_utils.dart';

class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    this.navigationShell,
    this.location,
    this.child,
    this.onReselectHome,
    this.connectivityMonitor,
  });

  final StatefulNavigationShell? navigationShell;
  final String? location;
  final Widget? child;
  final VoidCallback? onReselectHome;
  final ConnectivityMonitor? connectivityMonitor;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  final FocusScopeNode _navFocusScopeNode = FocusScopeNode();
  final FocusScopeNode _contentFocusScopeNode = FocusScopeNode();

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
  void dispose() {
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
    final shell = widget.navigationShell;
    if (shell != null) {
      shell.goBranch(2);
    } else {
      context.go('/search');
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

  Widget _buildOfflineBanner(ConnectivityMonitor monitor) {
    return ValueListenableBuilder<bool>(
      valueListenable: monitor.isOffline,
      builder: (context, offline, _) {
        if (!offline) {
          return const SizedBox.shrink();
        }
        return Material(
          color: AppTheme.surfaceElevated,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: const BoxDecoration(
              border: Border(
                bottom: BorderSide(color: AppTheme.borderSubtle),
              ),
            ),
            child: SafeArea(
              bottom: false,
              child: Row(
                children: [
                  const Icon(
                    Icons.wifi_off_rounded,
                    size: 18,
                    color: AppTheme.primary,
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Không có kết nối mạng',
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _openDownloads,
                    style: TextButton.styleFrom(
                      foregroundColor: AppTheme.primary,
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
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final selectedIndex = _selectedIndex();
    final isDesktop = MediaQuery.sizeOf(context).width >= 720;
    final isTv = PlatformInfo.isAndroidTv;
    final connectivityMonitor =
        widget.connectivityMonitor ?? ConnectivityMonitor.global;
    final bodyContent = Column(
      children: [
        _buildOfflineBanner(connectivityMonitor),
        Expanded(
          child: _wrapDirectionalScope(
            node: _contentFocusScopeNode,
            escapeDirection:
                isDesktop ? TraversalDirection.left : TraversalDirection.down,
            targetNode: _navFocusScopeNode,
            child:
                widget.navigationShell ?? widget.child ?? const SizedBox.shrink(),
          ),
        ),
      ],
    );

    final scaffold = isDesktop
        ? Scaffold(
            body: SafeArea(
              top: false,
              bottom: false,
              child: Padding(
                padding: isTv
                    ? const EdgeInsets.symmetric(horizontal: 20, vertical: 12)
                    : EdgeInsets.zero,
                child: Row(
                  children: [
                    _wrapDirectionalScope(
                      node: _navFocusScopeNode,
                      escapeDirection: TraversalDirection.right,
                      targetNode: _contentFocusScopeNode,
                      child: NavigationRail(
                        minWidth: isTv ? 96 : null,
                        selectedIconTheme:
                            isTv ? const IconThemeData(color: AppTheme.primary, size: 28) : null,
                        unselectedIconTheme:
                            isTv ? const IconThemeData(color: AppTheme.textSecondary, size: 26) : null,
                        selectedLabelTextStyle: isTv
                            ? const TextStyle(
                                color: AppTheme.primary,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                              )
                            : null,
                        unselectedLabelTextStyle: isTv
                            ? const TextStyle(
                                color: AppTheme.textSecondary,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              )
                            : null,
                        selectedIndex: selectedIndex,
                        onDestinationSelected: (index) =>
                            _onSelect(context, index),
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
                                icon: Icon(d.icon),
                                selectedIcon: Icon(d.selectedIcon),
                                label: Text(d.label),
                              ),
                            )
                            .toList(growable: false),
                      ),
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(child: bodyContent),
                  ],
                ),
              ),
            ),
          )
        : Scaffold(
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
                decoration: const BoxDecoration(
                  border: Border(top: BorderSide(color: AppTheme.borderSubtle)),
                ),
                child: NavigationBar(
                  selectedIndex: selectedIndex,
                  onDestinationSelected: (index) => _onSelect(context, index),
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
          );

    return PopScope(
      canPop: selectedIndex == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && selectedIndex != 0) {
          _onSelect(context, 0);
        }
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyK, control: true):
              _openSearch,
          const SingleActivator(LogicalKeyboardKey.find): _openSearch,
        },
        child: scaffold,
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
