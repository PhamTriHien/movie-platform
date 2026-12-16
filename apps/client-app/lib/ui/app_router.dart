import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/app_dependencies.dart';
import 'core/app_shell.dart';
import 'core/app_transitions.dart';
import 'features/account/account_screen.dart';
import 'features/admin/admin_screen.dart';
import 'features/home/home_screen.dart';
import 'features/library/library_screen.dart';
import 'features/notifications/notifications_screen.dart';
import 'features/plans/plans_screen.dart';
import 'features/rewards/rewards_screen.dart';
import 'features/schedule/schedule_screen.dart';
import 'features/search/search_screen.dart';
import 'features/support/support_screen.dart';
import 'features/title_detail/title_detail_screen.dart';
import 'features/watch/watch_screen.dart';

String buildTitleRoute(String slug) => '/title/${Uri.encodeComponent(slug)}';

String buildWatchRoute(
  String slug, {
  String? episodeId,
  String? offlineId,
}) {
  final base = '/watch/${Uri.encodeComponent(slug)}';
  final params = <String, String>{
    if (episodeId != null && episodeId.isNotEmpty) 'episodeId': episodeId,
    if (offlineId != null && offlineId.isNotEmpty) 'offlineId': offlineId,
  };
  if (params.isEmpty) return base;
  return Uri(path: base, queryParameters: params).toString();
}

String? normalizeDeepLinkUri(Uri uri) {
  if (uri.scheme.toLowerCase() == 'movieplatform') {
    final segments = <String>[
      if (uri.host.isNotEmpty) uri.host,
      ...uri.pathSegments.where((s) => s.isNotEmpty),
    ];

    if (segments.length >= 2 && segments[0] == 'auth' && segments[1] == 'callback') {
      return '/account';
    }

    if (segments.length >= 2 && segments[0] == 'title') {
      final targetPath = buildTitleRoute(segments[1]);
      return uri.hasQuery ? '$targetPath?${uri.query}' : targetPath;
    }

    if (segments.length >= 2 && segments[0] == 'watch') {
      final targetPath = buildWatchRoute(segments[1]);
      return uri.hasQuery ? '$targetPath?${uri.query}' : targetPath;
    }

    if (segments.length == 1 &&
        const {
          'plans',
          'rewards',
          'library',
          'search',
          'account',
          'downloads',
          'admin',
          'schedule',
          'notifications',
          'support',
        }.contains(segments[0])) {
      final targetPath = '/${segments[0]}';
      return uri.hasQuery ? '$targetPath?${uri.query}' : targetPath;
    }

    return '/';
  }

  final rawPath = uri.path;
  final cleanPath =
      rawPath.length > 1 ? rawPath.replaceFirst(RegExp(r'/+$'), '') : rawPath;
  if (cleanPath == '/auth/callback') {
    return '/account';
  }
  if (cleanPath == '/' &&
      (uri.queryParameters.containsKey('code') ||
          uri.queryParameters.containsKey('error') ||
          uri.queryParameters.containsKey('error_description'))) {
    return '/account';
  }
  const staticAliases = <String, String>{
    '/goi-cuoc': '/plans',
    '/doi-thuong': '/rewards',
    '/lich-chieu': '/schedule',
    '/sap-chieu': '/schedule?tab=upcoming',
    '/phim-sap-chieu': '/schedule?tab=upcoming',
    '/ho-tro': '/support',
    '/tai-khoan': '/account',
    '/tim-kiem': '/search',
    '/login': '/account',
    '/dang-nhap': '/account',
  };
  final directTarget = staticAliases[cleanPath];
  if (directTarget != null) {
    if (!uri.hasQuery) return directTarget;
    final sep = directTarget.contains('?') ? '&' : '?';
    return '$directTarget$sep${uri.query}';
  }

  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segments.length >= 2 && segments[0] == 'phim') {
    final targetPath = buildTitleRoute(segments[1]);
    return uri.hasQuery ? '$targetPath?${uri.query}' : targetPath;
  }
  if (segments.length >= 2 && segments[0] == 'xem') {
    final targetPath = buildWatchRoute(segments[1]);
    return uri.hasQuery ? '$targetPath?${uri.query}' : targetPath;
  }

  if (cleanPath != rawPath) {
    return uri.hasQuery ? '$cleanPath?${uri.query}' : cleanPath;
  }

  return null;
}

String _resolveShellLocation(BuildContext context, GoRouterState state) {
  final matches =
      GoRouter.maybeOf(context)?.routerDelegate.currentConfiguration.matches;
  if (matches != null && matches.isNotEmpty) {
    RouteMatchBase tail = matches.last;
    while (tail is ShellRouteMatch && tail.matches.isNotEmpty) {
      tail = tail.matches.last;
    }
    if (tail is ImperativeRouteMatch) {
      return tail.matches.uri.path;
    }
  }
  return state.uri.path;
}

GoRouter createAppRouter(
  AppDependencies deps, {
  String? initialLocation,
}) {
  GoRouter.optionURLReflectsImperativeAPIs = true;
  final rootNavigatorKey = GlobalKey<NavigatorState>();
  final shellNavigatorKey = GlobalKey<NavigatorState>();
  final homeRetapSignal = ValueNotifier<int>(0);

  return GoRouter(
    navigatorKey: rootNavigatorKey,
    initialLocation: initialLocation ?? '/',
    overridePlatformDefaultLocation: initialLocation != null,
    redirect: (context, state) => normalizeDeepLinkUri(state.uri),
    routes: [
      ShellRoute(
        navigatorKey: shellNavigatorKey,
        builder: (context, state, child) {
          return AppShell(
            location: _resolveShellLocation(context, state),
            onReselectHome: () => homeRetapSignal.value++,
            child: child,
          );
        },
        routes: [
          GoRoute(
            path: '/',
            pageBuilder: (context, state) => buildShellTabPage(
              key: state.pageKey,
              child: HomeScreen(
                catalogRepository: deps.catalogRepository,
                authSession: deps.authRepository,
                profileRepository: deps.profileRepository,
                commercialRepository: deps.commercialRepository,
                coinRepository: deps.coinRepository,
                userSyncRepository: deps.userSyncRepository,
                homeRetapSignal: homeRetapSignal,
              ),
            ),
          ),
          GoRoute(
            path: '/schedule',
            pageBuilder: (context, state) => buildShellTabPage(
              key: state.pageKey,
              child: ScheduleScreen(
                catalogRepository: deps.catalogRepository,
                initialTab: state.uri.queryParameters['tab'],
              ),
            ),
          ),
          GoRoute(
            path: '/notifications',
            pageBuilder: (context, state) => buildShellTabPage(
              key: state.pageKey,
              child: NotificationsScreen(
                commercialRepository: deps.commercialRepository,
              ),
            ),
          ),
          GoRoute(
            path: '/support',
            pageBuilder: (context, state) => buildShellTabPage(
              key: state.pageKey,
              child: SupportScreen(
                commercialRepository: deps.commercialRepository,
                authSession: deps.authRepository,
              ),
            ),
          ),
          GoRoute(
            path: '/search',
            pageBuilder: (context, state) => buildShellTabPage(
              key: state.pageKey,
              child: SearchScreen(
                catalogRepository: deps.catalogRepository,
                profileRepository: deps.profileRepository,
                authSession: deps.authRepository,
                userSyncRepository: deps.userSyncRepository,
                initialQuery: state.uri.queryParameters['q'],
                initialSort: state.uri.queryParameters['sort'],
                initialGenre: state.uri.queryParameters['genre'],
                initialType: state.uri.queryParameters['type'],
                initialCountry: state.uri.queryParameters['country'],
                initialSource: state.uri.queryParameters['source'],
                initialCategory: state.uri.queryParameters['category'],
                initialYear: int.tryParse(state.uri.queryParameters['year'] ?? ''),
              ),
            ),
          ),
          GoRoute(
            path: '/library',
            pageBuilder: (context, state) {
              final tab =
                  int.tryParse(state.uri.queryParameters['tab'] ?? '0') ?? 0;
              return buildShellTabPage(
                key: state.pageKey,
                child: LibraryScreen(
                  initialTab: tab,
                  catalogRepository: deps.catalogRepository,
                  offlineRepository: deps.offlineRepository,
                  authSession: deps.authRepository,
                  profileRepository: deps.profileRepository,
                  userSyncRepository: deps.userSyncRepository,
                ),
              );
            },
          ),
          GoRoute(
            path: '/downloads',
            pageBuilder: (context, state) => buildShellTabPage(
              key: state.pageKey,
              child: LibraryScreen(
                initialTab: 3,
                catalogRepository: deps.catalogRepository,
                offlineRepository: deps.offlineRepository,
                authSession: deps.authRepository,
                profileRepository: deps.profileRepository,
                userSyncRepository: deps.userSyncRepository,
              ),
            ),
          ),
          GoRoute(
            path: '/plans',
            pageBuilder: (context, state) => buildShellTabPage(
              key: state.pageKey,
              child: PlansScreen(
                billingRepository: deps.billingRepository,
                authSession: deps.authRepository,
                commercialRepository: deps.commercialRepository,
                userSyncRepository: deps.userSyncRepository,
                initialPaymentStatus: state.uri.queryParameters['status'],
              ),
            ),
          ),
          GoRoute(
            path: '/rewards',
            pageBuilder: (context, state) => buildShellTabPage(
              key: state.pageKey,
              child: RewardsScreen(
                coinRepository: deps.coinRepository,
                authSession: deps.authRepository,
              ),
            ),
          ),
          GoRoute(
            path: '/account',
            pageBuilder: (context, state) => buildShellTabPage(
              key: state.pageKey,
              child: AccountScreen(
                authSession: deps.authRepository,
                billingRepository: deps.billingRepository,
                settingsRepository: deps.settingsRepository,
                profileRepository: deps.profileRepository,
                coinRepository: deps.coinRepository,
                userSyncRepository: deps.userSyncRepository,
                consumePendingAuthError: deps.consumePendingAuthError,
              ),
            ),
          ),
          GoRoute(
            path: '/admin',
            pageBuilder: (context, state) => buildShellTabPage(
              key: state.pageKey,
              child: AdminScreen(
                reviewRepository: deps.reviewRepository,
                catalogRepository: deps.catalogRepository,
                authSession: deps.authRepository,
                commercialRepository: deps.commercialRepository,
                billingRepository: deps.billingRepository,
              ),
            ),
          ),
        ],
      ),
      GoRoute(
        path: '/title/:slug',
        parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (context, state) {
          final slug = state.pathParameters['slug']!;
          return buildDetailTransitionPage(
            key: state.pageKey,
            child: TitleDetailScreen(
              slug: slug,
              catalogRepository: deps.catalogRepository,
              offlineRepository: deps.offlineRepository,
              reviewRepository: deps.reviewRepository,
              authSession: deps.authRepository,
              billingRepository: deps.billingRepository,
              commercialRepository: deps.commercialRepository,
              coinRepository: deps.coinRepository,
              userSyncRepository: deps.userSyncRepository,
            ),
          );
        },
      ),
      GoRoute(
        path: '/watch/:slug',
        parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (context, state) {
          final slug = state.pathParameters['slug']!;
          return buildCinemaPlayerTransitionPage(
            key: state.pageKey,
            child: WatchScreen(
              slug: slug,
              episodeId: state.uri.queryParameters['episodeId'],
              offlineId: state.uri.queryParameters['offlineId'],
              catalogRepository: deps.catalogRepository,
              playbackRepository: deps.playbackRepository,
              offlineRepository: deps.offlineRepository,
              authSession: deps.authRepository,
              windowControl: deps.windowControl,
              playerEngineFactory: deps.playerEngineFactory,
              settingsRepository: deps.settingsRepository,
              reviewRepository: deps.reviewRepository,
              commercialRepository: deps.commercialRepository,
              watchPartyRepository: deps.watchPartyRepository,
              coinRepository: deps.coinRepository,
            ),
          );
        },
      ),
    ],
  );
}
