import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import 'app_brand_logo.dart';
import 'app_theme.dart';

class AppShell extends StatelessWidget {
  const AppShell({
    super.key,
    this.navigationShell,
    this.location,
    this.child,
    this.onReselectHome,
  });

  final StatefulNavigationShell? navigationShell;
  final String? location;
  final Widget? child;
  final VoidCallback? onReselectHome;

  static const _destinations = <_NavDestination>[
    _NavDestination(
      path: '/',
      label: 'Khám phá',
      icon: Icons.home_outlined,
      selectedIcon: Icons.home,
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

  int _selectedIndex() {
    if (navigationShell != null) {
      return navigationShell!.currentIndex;
    }
    final loc = location ?? '/';
    if (loc == '/') return 0;
    if (loc.startsWith('/search')) return 1;
    if (loc.startsWith('/library') || loc.startsWith('/downloads')) {
      return 2;
    }
    if (loc.startsWith('/account') ||
        loc.startsWith('/plans') ||
        loc.startsWith('/rewards') ||
        loc.startsWith('/admin') ||
        loc.startsWith('/support')) {
      return 3;
    }
    return 0;
  }

  void _onSelect(BuildContext context, int index) {
    final shell = navigationShell;
    if (shell != null) {
      if (index == 0 && shell.currentIndex == 0) {
        onReselectHome?.call();
      }
      shell.goBranch(
        index,
        initialLocation: index == shell.currentIndex,
      );
      return;
    }
    if (index == 0 && (location ?? '/') == '/') {
      onReselectHome?.call();
      return;
    }
    context.go(_destinations[index].path);
  }

  @override
  Widget build(BuildContext context) {
    final selectedIndex = _selectedIndex();
    final isDesktop = MediaQuery.sizeOf(context).width >= 720;
    final bodyContent = navigationShell ?? child ?? const SizedBox.shrink();

    final scaffold = isDesktop
        ? Scaffold(
            body: SafeArea(
              top: false,
              bottom: false,
              child: Row(
                children: [
                  NavigationRail(
                    selectedIndex: selectedIndex,
                    onDestinationSelected: (index) => _onSelect(context, index),
                    labelType: NavigationRailLabelType.all,
                    leading: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Tooltip(
                        message: 'Trang chủ',
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => _onSelect(context, 0),
                            child: const AppBrandLogo(
                              size: 42,
                              borderRadius: 12,
                              showBorder: true,
                            ),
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
                  const VerticalDivider(width: 1),
                  Expanded(child: bodyContent),
                ],
              ),
            ),
          )
        : Scaffold(
            body: SafeArea(
              top: false,
              bottom: false,
              child: bodyContent,
            ),
            bottomNavigationBar: DecoratedBox(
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
          );

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () {
          if (navigationShell != null) {
            navigationShell!.goBranch(1);
          } else {
            context.go('/search');
          }
        },
      },
      child: scaffold,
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
