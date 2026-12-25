import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/commercial_repository.dart';
import 'package:movie_client_app/data/repositories/offline_repository.dart';
import 'package:movie_client_app/data/repositories/review_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/ui/app_router.dart';
import 'package:movie_client_app/ui/core/app_shell.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/features/notifications/notifications_screen.dart';
import 'package:movie_client_app/ui/features/search/search_screen.dart';
import 'package:movie_client_app/ui/features/title_detail/title_detail_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _NavTestAuthSession extends ChangeNotifier implements AuthSessionPort {
  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => 'viewer@example.com';

  @override
  AuthSession? get currentSession => null;

  @override
  String? get currentUserId => 'user-nav';

  @override
  String getDeviceName() => 'Test-Nav';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-nav-test';

  @override
  String getPlatformName() => 'windows';

  @override
  Future<String?> getValidAccessToken() async => null;

  @override
  Future<void> initialize() async {}

  @override
  bool get isSignedIn => false;

  @override
  bool get pendingPasswordRecovery => false;

  @override
  void clearPendingPasswordRecovery() {}

  @override
  Future<void> reloadFromStorage() async {}

  @override
  Future<void> resendConfirmationEmail(String email) async {}

  @override
  Future<Set<String>> fetchEnabledOAuthProviders({
    bool forceRefresh = false,
  }) async =>
      const {};

  @override
  Future<AuthSession> signInWithPassword({
    required String email,
    required String password,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> signOut() async {}

  @override
  Future<void> deleteAccount() async {}

  @override
  Future<void> sendPasswordResetEmail(String email) async {}

  @override
  Future<void> updatePassword(String newPassword) async {}

  @override
  Future<Uri> startOAuthSignIn(String provider, {String? redirectTo}) =>
      throw UnimplementedError();

  @override
  Future<AuthSession> completeOAuthCallback(Uri callbackUri) =>
      throw UnimplementedError();

  @override
  Future<OAuthSignInResult> signInWithOAuthProvider(
    String provider, {
    Future<bool> Function(Uri uri)? openExternalUrl,
    void Function(Uri authorizeUri)? onAuthorizeUriReady,
  }) async =>
      const OAuthSignInResult(status: OAuthSignInStatus.cancelled);

  @override
  Future<void> cancelPendingOAuth() async {}

  @override
  Future<AuthSession?> signUp({
    required String email,
    required String password,
    String? displayName,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> updateApiBaseUrl(String baseUrl) async {}
}

class _CountingTabProbe extends StatefulWidget {
  const _CountingTabProbe({
    required this.label,
    required this.onInit,
    required this.onDispose,
    this.child,
  });

  final String label;
  final VoidCallback onInit;
  final VoidCallback onDispose;
  final Widget? child;

  @override
  State<_CountingTabProbe> createState() => _CountingTabProbeState();
}

class _CountingTabProbeState extends State<_CountingTabProbe> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(child: widget.child ?? Text(widget.label)),
    );
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Shell branch route classification & back-stack helpers', () {
    test('isShellBranchPath distinguishes shell tabs from pushed routes', () {
      expect(isShellBranchPath(''), isTrue);
      expect(isShellBranchPath('/'), isTrue);
      expect(isShellBranchPath('/shorts'), isTrue);
      expect(isShellBranchPath('/search'), isTrue);
      expect(isShellBranchPath('/search?genre=action'), isTrue);
      expect(isShellBranchPath('/library/'), isTrue);
      expect(isShellBranchPath('/account'), isTrue);

      expect(isShellBranchPath('/plans'), isFalse);
      expect(isShellBranchPath('/plans?status=success'), isFalse);
      expect(isShellBranchPath('/rewards'), isFalse);
      expect(isShellBranchPath('/schedule?tab=upcoming'), isFalse);
      expect(isShellBranchPath('/notifications'), isFalse);
      expect(isShellBranchPath('/support'), isFalse);
      expect(isShellBranchPath('/admin'), isFalse);
      expect(isShellBranchPath('/title/abc'), isFalse);
      expect(isShellBranchPath('/watch/abc'), isFalse);
    });

    testWidgets(
      'navigateAppRoute pushes non-shell routes over StatefulShellRoute without disposing Home and pops back cleanly',
      (tester) async {
        final rootKey = GlobalKey<NavigatorState>();
        var homeInits = 0;
        var homeDisposes = 0;

        final router = GoRouter(
          navigatorKey: rootKey,
          initialLocation: '/',
          routes: [
            StatefulShellRoute(
              navigatorContainerBuilder: (context, navigationShell, children) {
                return IndexedStack(
                  index: navigationShell.currentIndex,
                  children: [
                    for (var i = 0; i < children.length; i++)
                      ExcludeFocus(
                        excluding: i != navigationShell.currentIndex,
                        child: TickerMode(
                          enabled: i == navigationShell.currentIndex,
                          child: children[i],
                        ),
                      ),
                  ],
                );
              },
              builder: (context, state, navigationShell) => AppShell(
                navigationShell: navigationShell,
              ),
              branches: [
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/',
                      builder: (context, _) => _CountingTabProbe(
                        label: 'HOME_TAB',
                        onInit: () => homeInits++,
                        onDispose: () => homeDisposes++,
                        child: FilledButton(
                          onPressed: () =>
                              navigateAppRoute(context, '/schedule?tab=upcoming'),
                          child: const Text('OPEN_SCHEDULE'),
                        ),
                      ),
                    ),
                  ],
                ),
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/account',
                      builder: (context, _) => _CountingTabProbe(
                        label: 'ACCOUNT_TAB',
                        onInit: () {},
                        onDispose: () {},
                        child: FilledButton(
                          onPressed: () => navigateAppRoute(context, '/plans'),
                          child: const Text('OPEN_PLANS'),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            GoRoute(
              path: '/schedule',
              parentNavigatorKey: rootKey,
              builder: (context, _) => Scaffold(
                body: FilledButton(
                  onPressed: () => context.pop(),
                  child: const Text('SCHEDULE_BACK'),
                ),
              ),
            ),
            GoRoute(
              path: '/plans',
              parentNavigatorKey: rootKey,
              builder: (context, _) => Scaffold(
                body: FilledButton(
                  onPressed: () => context.pop(),
                  child: const Text('PLANS_BACK'),
                ),
              ),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          MaterialApp.router(
            theme: AppTheme.dark(),
            routerConfig: router,
          ),
        );
        await tester.pumpAndSettle();

        expect(homeInits, 1);
        expect(homeDisposes, 0);

        await tester.tap(find.text('OPEN_SCHEDULE'));
        await tester.pumpAndSettle();
        expect(find.text('SCHEDULE_BACK'), findsOneWidget);
        expect(homeDisposes, 0);

        await tester.tap(find.text('SCHEDULE_BACK'));
        await tester.pumpAndSettle();
        expect(find.text('OPEN_SCHEDULE'), findsOneWidget);
        expect(homeInits, 1);
        expect(homeDisposes, 0);

        router.go('/account');
        await tester.pumpAndSettle();
        await tester.tap(find.text('OPEN_PLANS'));
        await tester.pumpAndSettle();
        expect(find.text('PLANS_BACK'), findsOneWidget);

        await tester.tap(find.text('PLANS_BACK'));
        await tester.pumpAndSettle();
        expect(find.text('OPEN_PLANS'), findsOneWidget);
        expect(homeDisposes, 0);
      },
    );

    testWidgets(
      'AppShell PopScope returns from non-Home tab back to Home instead of exiting',
      (tester) async {
        final router = GoRouter(
          initialLocation: '/',
          routes: [
            StatefulShellRoute.indexedStack(
              builder: (context, state, navigationShell) => AppShell(
                navigationShell: navigationShell,
              ),
              branches: [
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/',
                      builder: (_, _) => const Scaffold(
                        body: Center(child: Text('HOME_PAGE')),
                      ),
                    ),
                  ],
                ),
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/shorts',
                      builder: (_, _) => const Scaffold(
                        body: Center(child: Text('SHORTS_PAGE')),
                      ),
                    ),
                  ],
                ),
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/search',
                      builder: (_, _) => const Scaffold(
                        body: Center(child: Text('SEARCH_PAGE')),
                      ),
                    ),
                  ],
                ),
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/library',
                      builder: (_, _) => const Scaffold(
                        body: Center(child: Text('LIBRARY_PAGE')),
                      ),
                    ),
                  ],
                ),
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/account',
                      builder: (_, _) => const Scaffold(
                        body: Center(child: Text('ACCOUNT_PAGE')),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          MaterialApp.router(
            theme: AppTheme.dark(),
            routerConfig: router,
          ),
        );
        await tester.pumpAndSettle();

        router.go('/shorts');
        await tester.pumpAndSettle();
        expect(find.text('SHORTS_PAGE'), findsOneWidget);

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('HOME_PAGE'), findsOneWidget);

        router.go('/account');
        await tester.pumpAndSettle();
        expect(find.text('ACCOUNT_PAGE'), findsOneWidget);

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('HOME_PAGE'), findsOneWidget);
      },
    );

    testWidgets(
      'NotificationsScreen routes shell branch targets with go() without Duplicate GlobalKey crash',
      (tester) async {
        final auth = _NavTestAuthSession();
        addTearDown(auth.dispose);

        final apiClient = ApiClient(
          baseUrlProvider: () => auth.apiBaseUrl,
          tokenProvider: auth.getValidAccessToken,
          httpClient: MockClient((request) async {
            if (request.url.path == '/v1/notifications') {
              return http.Response(
                jsonEncode({
                  'items': [
                    {
                      'id': 'notif-1',
                      'title': 'Về trang tìm kiếm',
                      'body': 'Khám phá phim mới',
                      'category': 'announcement',
                      'actionUrl': '/search?genre=hanh-dong',
                      'isRead': true,
                      'createdAt': '2026-12-20T00:00:00Z',
                    },
                  ],
                  'unreadCount': 0,
                }),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'},
              );
            }
            return http.Response('{}', 200);
          }),
        );
        final commercialRepo = CommercialRepository(
          apiClient: apiClient,
          authSession: auth,
        );

        final rootKey = GlobalKey<NavigatorState>();
        final router = GoRouter(
          navigatorKey: rootKey,
          initialLocation: '/notifications',
          routes: [
            StatefulShellRoute.indexedStack(
              builder: (context, _, navigationShell) => AppShell(
                navigationShell: navigationShell,
              ),
              branches: [
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/',
                      builder: (_, _) => const Text('HOME_DEST'),
                    ),
                  ],
                ),
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/search',
                      builder: (_, state) => Text(
                        'SEARCH_DEST:${state.uri.queryParameters['genre']}',
                      ),
                    ),
                  ],
                ),
              ],
            ),
            GoRoute(
              path: '/notifications',
              parentNavigatorKey: rootKey,
              builder: (_, _) => NotificationsScreen(
                commercialRepository: commercialRepo,
              ),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          MaterialApp.router(
            theme: AppTheme.dark(),
            routerConfig: router,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Về trang tìm kiếm'), findsOneWidget);
        await tester.tap(find.text('Về trang tìm kiếm'));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('SEARCH_DEST:hanh-dong'), findsOneWidget);
      },
    );

    testWidgets(
      'TitleDetailScreen error state shows Back-to-Home button when cannot pop',
      (tester) async {
        final auth = _NavTestAuthSession();
        addTearDown(auth.dispose);

        final apiClient = ApiClient(
          baseUrlProvider: () => auth.apiBaseUrl,
          tokenProvider: auth.getValidAccessToken,
          httpClient: MockClient((request) async {
            return http.Response(
              jsonEncode({'error': 'Không tìm thấy phim'}),
              404,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }),
        );

        final localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: inMemoryDatabasePath,
        );

        final catalogRepo = CatalogRepository(
          apiClient: apiClient,
          activeProfileIdProvider: () => 'default',
        );
        final offlineRepo = OfflineRepository(
          apiClient: apiClient,
          authSession: auth,
          localDb: localDb,
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        );
        final reviewRepo = ReviewRepository(
          apiClient: apiClient,
          authSession: auth,
        );

        final router = GoRouter(
          initialLocation: '/title/missing-movie',
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Scaffold(
                body: Center(child: Text('HOME_LANDING')),
              ),
            ),
            GoRoute(
              path: '/title/:slug',
              builder: (_, state) => TitleDetailScreen(
                slug: state.pathParameters['slug']!,
                catalogRepository: catalogRepo,
                offlineRepository: offlineRepo,
                reviewRepository: reviewRepo,
                authSession: auth,
              ),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          MaterialApp.router(
            theme: AppTheme.dark(),
            routerConfig: router,
          ),
        );
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pumpAndSettle();

        final backBtn = find.byTooltip('Trang chủ');
        expect(backBtn, findsOneWidget);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
        expect(find.text('HOME_LANDING'), findsOneWidget);
      },
    );

    testWidgets(
      'SearchScreen preserves typed query and filters when popping back from detail route',
      (tester) async {
        final auth = _NavTestAuthSession();
        addTearDown(auth.dispose);

        final apiClient = ApiClient(
          baseUrlProvider: () => auth.apiBaseUrl,
          tokenProvider: auth.getValidAccessToken,
          httpClient: MockClient((request) async {
            if (request.url.path == '/v1/catalog/filters') {
              return http.Response(
                jsonEncode({
                  'genres': [
                    {'id': 'g1', 'slug': 'action', 'name': 'Hành động'},
                  ],
                  'countries': [],
                }),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'},
              );
            }
            return http.Response(
              jsonEncode({'items': [], 'page': 1, 'totalPages': 1, 'total': 0}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }),
        );

        final catalogRepo = CatalogRepository(
          apiClient: apiClient,
          activeProfileIdProvider: () => 'default',
        );

        String? lastTriggeredSearchUri;
        var searchRouteEpoch = 0;

        final rootKey = GlobalKey<NavigatorState>();
        final router = GoRouter(
          navigatorKey: rootKey,
          initialLocation: '/search?genre=action',
          redirect: (_, state) {
            if (state.uri.path == '/search') {
              final currentUri = state.uri.toString();
              if (state.uri.queryParameters.isEmpty) {
                lastTriggeredSearchUri = null;
              } else if (currentUri != lastTriggeredSearchUri) {
                searchRouteEpoch += 1;
                lastTriggeredSearchUri = currentUri;
              }
            }
            return null;
          },
          routes: [
            StatefulShellRoute.indexedStack(
              builder: (context, _, navigationShell) => AppShell(
                navigationShell: navigationShell,
              ),
              branches: [
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/search',
                      builder: (context, state) => SearchScreen(
                        catalogRepository: catalogRepo,
                        routeTriggerEpoch: searchRouteEpoch,
                        initialGenre: state.uri.queryParameters['genre'],
                      ),
                    ),
                  ],
                ),
              ],
            ),
            GoRoute(
              path: '/title/demo',
              parentNavigatorKey: rootKey,
              builder: (context, _) => Scaffold(
                body: FilledButton(
                  onPressed: () => context.pop(),
                  child: const Text('BACK_FROM_DETAIL'),
                ),
              ),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          MaterialApp.router(
            theme: AppTheme.dark(),
            routerConfig: router,
          ),
        );
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pumpAndSettle();

        final input = find.byType(TextField).first;
        await tester.enterText(input, 'batman');
        await tester.pump();
        expect(find.text('batman'), findsOneWidget);

        unawaited(router.push('/title/demo'));
        await tester.pumpAndSettle();
        expect(find.text('BACK_FROM_DETAIL'), findsOneWidget);

        await tester.tap(find.text('BACK_FROM_DETAIL'));
        await tester.pumpAndSettle();

        final field = tester.widget<TextField>(find.byType(TextField).first);
        expect(field.controller?.text, 'batman');
        expect(searchRouteEpoch, 1);
      },
    );

    testWidgets(
      'Unknown route renders Vietnamese error page with Về Trang chủ button',
      (tester) async {
        final router = GoRouter(
          initialLocation: '/khong-ton-tai',
          errorBuilder: (context, state) => Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Không tìm thấy trang'),
                  Text(state.uri.path),
                  FilledButton(
                    onPressed: () => context.go('/'),
                    child: const Text('Về Trang chủ'),
                  ),
                ],
              ),
            ),
          ),
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Text('HOME_OK'),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          MaterialApp.router(
            theme: AppTheme.dark(),
            routerConfig: router,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Không tìm thấy trang'), findsOneWidget);
        expect(find.text('/khong-ton-tai'), findsOneWidget);
        await tester.tap(find.text('Về Trang chủ'));
        await tester.pumpAndSettle();
        expect(find.text('HOME_OK'), findsOneWidget);
      },
    );
  });
}
