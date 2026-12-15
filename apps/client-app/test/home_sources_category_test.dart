import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/features/home/home_screen.dart';
import 'package:movie_client_app/ui/features/home/home_view_model.dart';
import 'package:movie_client_app/ui/features/search/search_view_model.dart';

class _TestAuthSession extends ChangeNotifier implements AuthSessionPort {
  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => 'viewer@example.com';

  @override
  AuthSession? get currentSession => null;

  @override
  String? get currentUserId => null;

  @override
  String getDeviceName() => 'Test-PC';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-home-sources-test';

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
      const {'google'};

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
  Future<AuthSession?> signUp({
    required String email,
    required String password,
    String? displayName,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> updateApiBaseUrl(String url) async {}
}

http.Response _jsonResponse(Object payload, [int status = 200]) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    status,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

Map<String, dynamic> _movieJson({
  required String id,
  required String slug,
  required String title,
  String source = 'phimapi',
  String sourceLabel = 'KKPhim',
}) {
  return <String, dynamic>{
    'id': id,
    'slug': slug,
    'type': 'movie',
    'title': title,
    'genres': const [
      {'id': 'g-1', 'slug': 'hanh-dong', 'name': 'Hành Động'},
    ],
    'releaseYear': 2026,
    'source': source,
    'sourceLabel': sourceLabel,
  };
}

MockClient _buildCatalogMockClient({
  required List<Map<String, dynamic>> sources,
  required List<Map<String, String>> latestRequests,
  List<Map<String, dynamic>> genres = const [
    {'id': 'g-1', 'slug': 'hanh-dong', 'name': 'Hành Động'},
  ],
  List<Map<String, dynamic>> rails = const [],
  Map<String, ({String title, String sourceLabel})> latestBySource = const {},
  Map<String, String> latestByCategory = const {},
}) {
  return MockClient((request) async {
    if (request.url.path == '/v1/catalog/home') {
      return _jsonResponse({
        'featured': _movieJson(
          id: 'm-hero',
          slug: 'phim-noi-bat',
          title: 'Phim Nổi Bật',
        ),
        'rails': rails,
        'genres': genres,
        'countries': const [],
        'sources': sources,
      });
    }

    if (request.url.path == '/v1/catalog/latest') {
      final queryParams = Map<String, String>.from(request.url.queryParameters);
      latestRequests.add(queryParams);
      final source = queryParams['source'];
      if (source != null && latestBySource.containsKey(source)) {
        final match = latestBySource[source]!;
        return _jsonResponse({
          'items': [
            _movieJson(
              id: 'm-src-$source',
              slug: '$source:phim-test',
              title: match.title,
              source: source,
              sourceLabel: match.sourceLabel,
            ),
          ],
          'total': 1,
          'page': 1,
          'limit': 16,
        });
      }

      final category = queryParams['category'];
      if (category != null && latestByCategory.containsKey(category)) {
        return _jsonResponse({
          'items': [
            _movieJson(
              id: 'm-cat-$category',
              slug: 'phim-$category',
              title: latestByCategory[category]!,
            ),
          ],
          'total': 1,
          'page': 1,
          'limit': 16,
        });
      }

      return _jsonResponse({
        'items': [
          _movieJson(
            id: 'm-all',
            slug: 'phim-tong-hop',
            title: 'Phim Tổng Hợp Mới',
          ),
        ],
        'total': 1,
        'page': 1,
        'limit': 16,
      });
    }

    return _jsonResponse({'message': 'Not found'}, 404);
  });
}

Future<Finder> _pumpHomeAndScrollToSection(
  WidgetTester tester,
  CatalogRepository catalogRepo, {
  String targetText = 'Phim mới nhất',
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(1280, 960);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);

  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.dark(),
      home: HomeScreen(
        catalogRepository: catalogRepo,
        authSession: _TestAuthSession(),
      ),
    ),
  );
  await tester.pumpAndSettle();

  final outerScrollable = find.descendant(
    of: find.byType(RefreshIndicator),
    matching: find.byType(Scrollable),
  ).first;
  await tester.scrollUntilVisible(
    find.text(targetText),
    250,
    scrollable: outerScrollable,
  );
  await tester.pumpAndSettle();
  return outerScrollable;
}

void main() {
  testWidgets(
    'HomeScreen renders Nguồn phim category with all 6 sources and filters live latest titles',
    (tester) async {
      final latestRequests = <Map<String, String>>[];
      final client = _buildCatalogMockClient(
        latestRequests: latestRequests,
        sources: const [
          {'key': 'phimapi', 'label': 'KKPhim', 'available': true},
          {'key': 'nguonc', 'label': 'Nguồn C', 'available': true},
          {'key': 'vsmov', 'label': 'Phim4K', 'available': true},
          {
            'key': 'archive',
            'label': 'Kinh điển quốc tế',
            'available': true,
          },
          {'key': 'peertube', 'label': 'PeerTube', 'available': true},
          {'key': 'dailymotion', 'label': 'Dailymotion', 'available': true},
          {'key': 'ai', 'label': 'Phim AI', 'available': true},
        ],
        latestBySource: const {
          'phimapi': (title: 'Phim Độc Quyền KKPhim', sourceLabel: 'KKPhim'),
          'nguonc': (title: 'Phim Từ Nguồn C', sourceLabel: 'Nguồn C'),
          'ai': (title: 'Neon AI Short Film', sourceLabel: 'Phim AI'),
        },
      );

      final catalogRepo = CatalogRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: client,
        ),
      );
      await _pumpHomeAndScrollToSection(tester, catalogRepo);

      expect(find.text('Nguồn phim'), findsOneWidget);
      expect(find.text('Tất cả'), findsOneWidget);
      expect(find.text('KKPhim'), findsWidgets);
      expect(find.text('Nguồn C'), findsOneWidget);
      expect(find.text('Phim4K'), findsOneWidget);
      expect(find.text('Kinh điển quốc tế'), findsOneWidget);
      expect(find.text('PeerTube'), findsOneWidget);
      expect(find.text('Dailymotion'), findsOneWidget);
      expect(find.text('Phim AI'), findsOneWidget);
      expect(find.text('Phim mới nhất'), findsOneWidget);
      expect(find.text('Phim Tổng Hợp Mới'), findsOneWidget);

      await tester.tap(find.widgetWithText(ChoiceChip, 'KKPhim'));
      await tester.pumpAndSettle();

      expect(
        latestRequests.any((q) => q['source'] == 'phimapi'),
        isTrue,
      );
      expect(find.text('Phim mới nhất · KKPhim'), findsOneWidget);
      expect(find.text('Phim Độc Quyền KKPhim'), findsOneWidget);

      await tester.tap(find.widgetWithText(ChoiceChip, 'Nguồn C'));
      await tester.pumpAndSettle();

      expect(
        latestRequests.any((q) => q['source'] == 'nguonc'),
        isTrue,
      );
      expect(find.text('Phim mới nhất · Nguồn C'), findsOneWidget);
      expect(find.text('Phim Từ Nguồn C'), findsOneWidget);

      await tester.tap(find.widgetWithText(ChoiceChip, 'Phim AI'));
      await tester.pumpAndSettle();

      expect(
        latestRequests.any((q) => q['source'] == 'ai'),
        isTrue,
      );
      expect(find.text('Phim mới nhất · Phim AI'), findsOneWidget);
      expect(find.text('Neon AI Short Film'), findsOneWidget);

      await tester.tap(find.widgetWithText(ChoiceChip, 'Tất cả'));
      await tester.pumpAndSettle();

      expect(find.text('Phim mới nhất'), findsOneWidget);
      expect(find.text('Phim Tổng Hợp Mới'), findsOneWidget);
      expect(latestRequests.last.containsKey('source'), isFalse);
    },
  );

  testWidgets(
    'HomeScreen renders Phim Việt, Phim quốc tế, Chiếu rạp and new 4K/Cinema source chips with expected /v1/catalog/latest params',
    (tester) async {
      final latestRequests = <Map<String, String>>[];
      final client = _buildCatalogMockClient(
        latestRequests: latestRequests,
        sources: const [
          {'key': 'phimapi', 'label': 'KKPhim', 'available': true},
          {'key': 'nguonc', 'label': 'Nguồn C', 'available': true},
          {'key': 'vsmov', 'label': 'Phim4K', 'available': true},
          {'key': 'suoni', 'label': 'SuoNi 4K', 'available': true},
          {'key': 'zuid', 'label': 'ZuiDa 4K', 'available': true},
          {'key': 'rycj', 'label': 'RuYi Cinema', 'available': true},
          {'key': 'sdzy', 'label': 'ShanDian 4K', 'available': true},
          {'key': 'ai', 'label': 'Phim AI', 'available': true},
        ],
        latestByCategory: const {
          'theaters': 'Phim Chiếu Rạp Đặc Sắc',
          'vietnam': 'Phim Việt Nam Mới',
          'international': 'Phim Quốc Tế Tuyển Chọn',
        },
        latestBySource: const {
          'suoni': (title: 'SuoNi 4K Feature', sourceLabel: 'SuoNi 4K'),
          'zuid': (title: 'ZuiDa 4K Feature', sourceLabel: 'ZuiDa 4K'),
          'rycj': (title: 'RuYi Cinema Feature', sourceLabel: 'RuYi Cinema'),
          'sdzy': (title: 'ShanDian 4K Feature', sourceLabel: 'ShanDian 4K'),
          'ai': (title: 'Neon AI Short Film', sourceLabel: 'Phim AI'),
        },
      );

      final catalogRepo = CatalogRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: client,
        ),
      );
      await _pumpHomeAndScrollToSection(tester, catalogRepo);

      const categoryCases = [
        (label: 'Chiếu rạp', key: 'theaters', title: 'Phim Chiếu Rạp Đặc Sắc'),
        (label: 'Phim Việt', key: 'vietnam', title: 'Phim Việt Nam Mới'),
        (
          label: 'Phim quốc tế',
          key: 'international',
          title: 'Phim Quốc Tế Tuyển Chọn',
        ),
      ];

      for (final item in categoryCases) {
        final chip = find.widgetWithText(ChoiceChip, item.label);
        expect(chip, findsOneWidget);
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pumpAndSettle();

        expect(latestRequests.last['category'], item.key);
        expect(latestRequests.last.containsKey('source'), isFalse);
        expect(find.text('Phim mới nhất'), findsOneWidget);
        expect(find.text(item.title), findsOneWidget);
      }

      const sourceCases = [
        (label: 'SuoNi 4K', key: 'suoni', title: 'SuoNi 4K Feature'),
        (label: 'ZuiDa 4K', key: 'zuid', title: 'ZuiDa 4K Feature'),
        (label: 'RuYi Cinema', key: 'rycj', title: 'RuYi Cinema Feature'),
        (label: 'ShanDian 4K', key: 'sdzy', title: 'ShanDian 4K Feature'),
        (label: 'Phim AI', key: 'ai', title: 'Neon AI Short Film'),
      ];

      for (final item in sourceCases) {
        final chip = find.widgetWithText(ChoiceChip, item.label);
        expect(chip, findsOneWidget);
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pumpAndSettle();

        expect(latestRequests.last['source'], item.key);
        expect(latestRequests.last.containsKey('category'), isFalse);
        expect(find.text('Phim mới nhất · ${item.label}'), findsOneWidget);
        expect(find.text(item.title), findsOneWidget);
      }
    },
  );

  testWidgets(
    'HomeScreen routes Xem tất cả for vietnam, international, and 4K/Cinema rails',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 960);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      const railCases = [
        (
          key: 'vietnam',
          title: 'Phim Việt chọn lọc',
          expectedRoute: '/search?category=vietnam',
        ),
        (
          key: 'international',
          title: 'Phim quốc tế nổi bật',
          expectedRoute: '/search?category=international',
        ),
        (
          key: 'suoni',
          title: 'SuoNi 4K chọn lọc',
          expectedRoute: '/search?source=suoni',
        ),
        (
          key: 'zuid',
          title: 'ZuiDa 4K chọn lọc',
          expectedRoute: '/search?source=zuid',
        ),
        (
          key: 'sdzy',
          title: 'ShanDian 4K chọn lọc',
          expectedRoute: '/search?source=sdzy',
        ),
        (
          key: 'rycj',
          title: 'RuYi Cinema chọn lọc',
          expectedRoute: '/search?source=rycj',
        ),
      ];

      final client = _buildCatalogMockClient(
        latestRequests: <Map<String, String>>[],
        sources: const [],
        rails: [
          for (final rail in railCases)
            {
              'key': rail.key,
              'title': rail.title,
              'items': [
                _movieJson(
                  id: 'm-${rail.key}',
                  slug: '${rail.key}-sample',
                  title: 'Sample ${rail.key}',
                ),
              ],
            },
        ],
      );

      final catalogRepo = CatalogRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: client,
        ),
      );
      final authSession = _TestAuthSession();

      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => HomeScreen(
              catalogRepository: catalogRepo,
              authSession: authSession,
            ),
          ),
          GoRoute(
            path: '/search',
            builder: (context, state) => Scaffold(
              body: Text('route:${state.uri}'),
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

      for (final rail in railCases) {
        final outerScrollable = find.descendant(
          of: find.byType(RefreshIndicator),
          matching: find.byType(Scrollable),
        ).first;
        await tester.scrollUntilVisible(
          find.text(rail.title),
          180,
          scrollable: outerScrollable,
        );
        await tester.pumpAndSettle();

        final headerRow = find.ancestor(
          of: find.text(rail.title),
          matching: find.byType(Row),
        ).first;
        final seeAllButton = find.descendant(
          of: headerRow,
          matching: find.widgetWithText(TextButton, 'Xem tất cả'),
        );
        await Scrollable.ensureVisible(
          tester.element(seeAllButton),
          alignment: 0.5,
        );
        await tester.pumpAndSettle();
        await tester.tap(seeAllButton);
        await tester.pumpAndSettle();

        expect(find.text('route:${rail.expectedRoute}'), findsOneWidget);

        router.go('/');
        await tester.pumpAndSettle();
      }
    },
  );

  test(
    'HomeViewModel and SearchViewModel expose vietnam and international categories right after theaters',
    () {
      const expectedPrefix = [
        (key: 'latest', label: 'Mới cập nhật'),
        (key: 'theaters', label: 'Chiếu rạp'),
        (key: 'vietnam', label: 'Phim Việt'),
        (key: 'international', label: 'Phim quốc tế'),
      ];

      expect(
        HomeViewModel.latestCategories.take(expectedPrefix.length).toList(),
        expectedPrefix,
      );
      expect(
        SearchViewModel.categoryOptions.take(expectedPrefix.length).toList(),
        expectedPrefix,
      );
    },
  );

  testWidgets(
    'HomeScreen renders all 8 newly added source chips and filters /v1/catalog/latest',
    (tester) async {
      final latestRequests = <Map<String, String>>[];
      const newSources = [
        (key: 'niuniu', label: 'NiuNiu 4K'),
        (key: 'wujin', label: 'WuJin Netflix'),
        (key: 'bfzy', label: 'BaoFeng'),
        (key: 'lzi', label: 'LiangZi'),
        (key: 'dytt', label: 'DYTT Cinema'),
        (key: 'modu', label: 'MoDu Anime'),
        (key: 'yzzy', label: 'YouZhi HD'),
        (key: 'hongniu', label: 'HongNiu HD'),
      ];

      final client = _buildCatalogMockClient(
        latestRequests: latestRequests,
        sources: [
          {'key': 'phimapi', 'label': 'KKPhim', 'available': true},
          for (final src in newSources)
            {'key': src.key, 'label': src.label, 'available': true},
        ],
        rails: const [],
        latestBySource: {
          for (final src in newSources)
            src.key: (title: '${src.label} Latest', sourceLabel: src.label),
        },
      );

      final catalogRepo = CatalogRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: client,
        ),
      );
      await _pumpHomeAndScrollToSection(tester, catalogRepo);

      for (final src in newSources) {
        final chip = find.widgetWithText(ChoiceChip, src.label);
        expect(chip, findsOneWidget);
        await Scrollable.ensureVisible(
          tester.element(chip),
          alignment: 0.5,
        );
        await tester.pumpAndSettle();
        await tester.tap(chip);
        await tester.pumpAndSettle();

        expect(latestRequests.last['source'], src.key);
        expect(find.text('Phim mới nhất · ${src.label}'), findsOneWidget);
        expect(find.text('${src.label} Latest'), findsOneWidget);
      }
    },
  );

  testWidgets(
    'HomeScreen routes Xem tất cả for all 8 newly added source rails',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 960);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      const railCases = [
        (
          key: 'niuniu',
          title: 'Phim 4K · NiuNiu',
          expectedRoute: '/search?source=niuniu',
        ),
        (
          key: 'wujin',
          title: 'Netflix & Quốc tế · WuJin',
          expectedRoute: '/search?source=wujin',
        ),
        (
          key: 'bfzy',
          title: 'Điện ảnh · BaoFeng',
          expectedRoute: '/search?source=bfzy',
        ),
        (
          key: 'lzi',
          title: 'Phim chọn lọc · LiangZi',
          expectedRoute: '/search?source=lzi',
        ),
        (
          key: 'dytt',
          title: 'Phim rạp · DYTT',
          expectedRoute: '/search?source=dytt',
        ),
        (
          key: 'modu',
          title: 'Anime & Phim · MoDu',
          expectedRoute: '/search?source=modu',
        ),
        (
          key: 'yzzy',
          title: 'Phim Full HD · YouZhi',
          expectedRoute: '/search?source=yzzy',
        ),
        (
          key: 'hongniu',
          title: 'Phim bộ & Lẻ · HongNiu',
          expectedRoute: '/search?source=hongniu',
        ),
      ];

      final client = _buildCatalogMockClient(
        latestRequests: <Map<String, String>>[],
        sources: const [],
        rails: [
          for (final rail in railCases)
            {
              'key': rail.key,
              'title': rail.title,
              'items': [
                _movieJson(
                  id: 'm-${rail.key}',
                  slug: '${rail.key}-sample',
                  title: 'Sample ${rail.key}',
                  source: rail.key,
                ),
              ],
            },
        ],
      );

      final catalogRepo = CatalogRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: client,
        ),
      );
      final authSession = _TestAuthSession();

      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => HomeScreen(
              catalogRepository: catalogRepo,
              authSession: authSession,
            ),
          ),
          GoRoute(
            path: '/search',
            builder: (context, state) => Scaffold(
              body: Text('route:${state.uri}'),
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

      for (final rail in railCases) {
        final outerScrollable = find.descendant(
          of: find.byType(RefreshIndicator),
          matching: find.byType(Scrollable),
        ).first;
        await tester.scrollUntilVisible(
          find.text(rail.title),
          180,
          scrollable: outerScrollable,
        );
        await tester.pumpAndSettle();

        final headerRow = find.ancestor(
          of: find.text(rail.title),
          matching: find.byType(Row),
        ).first;
        final seeAllButton = find.descendant(
          of: headerRow,
          matching: find.widgetWithText(TextButton, 'Xem tất cả'),
        );
        await Scrollable.ensureVisible(
          tester.element(seeAllButton),
          alignment: 0.5,
        );
        await tester.pumpAndSettle();
        await tester.tap(seeAllButton);
        await tester.pumpAndSettle();

        expect(find.text('route:${rail.expectedRoute}'), findsOneWidget);

        router.go('/');
        await tester.pumpAndSettle();
      }
    },
  );

  test(
    'HomeViewModel.load paints home catalog progressively before delayed latest request finishes',
    () async {
      final latestCompleter = Completer<http.Response>();
      final mockHttp = MockClient((request) async {
        if (request.url.path == '/v1/catalog/home') {
          return _jsonResponse({
            'featured': _movieJson(
              id: 'm-feat',
              slug: 'feat-1',
              title: 'Phim Tiêu Điểm',
            ),
            'rails': [
              {
                'key': 'theaters',
                'title': 'Phim chiếu rạp',
                'items': [
                  _movieJson(
                    id: 'm-rail-1',
                    slug: 'rail-1',
                    title: 'Phim Rạp 1',
                  ),
                ],
              },
            ],
            'genres': const [],
            'countries': const [],
            'sources': const [
              {'key': 'phimapi', 'label': 'KKPhim', 'available': true},
            ],
          });
        }
        if (request.url.path == '/v1/catalog/latest') {
          return latestCompleter.future;
        }
        return _jsonResponse({'message': 'Not found'}, 404);
      });

      final vm = HomeViewModel(
        catalogRepository: CatalogRepository(
          apiClient: ApiClient(
            baseUrl: 'http://localhost:4000',
            httpClient: mockHttp,
          ),
        ),
        authSession: _TestAuthSession(),
      );
      addTearDown(vm.dispose);

      var notifications = 0;
      vm.addListener(() {
        notifications += 1;
      });

      final loadFuture = vm.load();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(vm.catalog, isNotNull);
      expect(vm.isLoading, isFalse);
      expect(vm.heroItems, isNotEmpty);
      expect(vm.extraRails.length, 1);
      expect(vm.latestTitles, isEmpty);
      expect(notifications, greaterThanOrEqualTo(2));

      latestCompleter.complete(
        _jsonResponse({
          'items': [
            _movieJson(
              id: 'm-late-1',
              slug: 'late-1',
              title: 'Phim Mới Nhất 1',
            ),
          ],
          'total': 1,
          'page': 1,
          'limit': 16,
        }),
      );

      await loadFuture;
      expect(vm.latestTitles.length, 1);
      expect(vm.isLoading, isFalse);
    },
  );

  testWidgets(
    'HomeScreen collapses >18 sources, supports inline filtering, and keeps selected source visible when collapsed',
    (tester) async {
      final latestRequests = <Map<String, String>>[];
      final sources = List<Map<String, dynamic>>.generate(25, (index) {
        final number = index + 1;
        return {
          'key': 'src$number',
          'label': 'Nguồn Số ${number.toString().padLeft(2, '0')}',
          'available': true,
        };
      });

      final client = _buildCatalogMockClient(
        latestRequests: latestRequests,
        sources: sources,
        latestBySource: const {
          'src25': (title: 'Phim Riêng Nguồn 25', sourceLabel: 'Nguồn Số 25'),
        },
      );

      final catalogRepo = CatalogRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: client,
        ),
      );
      await _pumpHomeAndScrollToSection(tester, catalogRepo);

      expect(find.widgetWithText(ChoiceChip, 'Tất cả'), findsOneWidget);
      for (var i = 1; i <= 18; i++) {
        expect(
          find.widgetWithText(
            ChoiceChip,
            'Nguồn Số ${i.toString().padLeft(2, '0')}',
          ),
          findsOneWidget,
        );
      }
      expect(find.widgetWithText(ActionChip, '+7 nguồn'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, 'Nguồn Số 25'), findsNothing);

      final expandChip = find.widgetWithText(ActionChip, '+7 nguồn');
      await Scrollable.ensureVisible(
        tester.element(expandChip),
        alignment: 0.5,
      );
      await tester.tap(expandChip);
      await tester.pumpAndSettle();

      expect(find.widgetWithText(ActionChip, 'Thu gọn'), findsOneWidget);
      final filterHint = find.text('Lọc 25 nguồn phim...');
      expect(filterHint, findsOneWidget);
      final filterField = find.ancestor(
        of: filterHint,
        matching: find.byType(TextField),
      );
      expect(filterField, findsOneWidget);

      await Scrollable.ensureVisible(
        tester.element(filterField),
        alignment: 0.3,
      );
      await tester.enterText(filterField, 'Nguồn Số 25');
      await tester.pumpAndSettle();

      final chip25 = find.widgetWithText(ChoiceChip, 'Nguồn Số 25');
      expect(chip25, findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, 'Nguồn Số 01'), findsNothing);

      await Scrollable.ensureVisible(
        tester.element(chip25),
        alignment: 0.5,
      );
      await tester.tap(chip25);
      await tester.pumpAndSettle();

      expect(latestRequests.last['source'], 'src25');
      expect(find.text('Phim mới nhất · Nguồn Số 25'), findsOneWidget);
      expect(find.text('Phim Riêng Nguồn 25'), findsOneWidget);

      final collapseChip = find.widgetWithText(ActionChip, 'Thu gọn');
      await Scrollable.ensureVisible(
        tester.element(collapseChip),
        alignment: 0.5,
      );
      await tester.tap(collapseChip);
      await tester.pumpAndSettle();

      expect(find.widgetWithText(ActionChip, 'Thu gọn'), findsNothing);
      expect(find.text('Lọc 25 nguồn phim...'), findsNothing);
      expect(find.widgetWithText(ActionChip, '+7 nguồn'), findsOneWidget);
      final collapsedChip25 = find.widgetWithText(ChoiceChip, 'Nguồn Số 25');
      expect(collapsedChip25, findsOneWidget);
      expect(tester.widget<ChoiceChip>(collapsedChip25).selected, isTrue);
      expect(find.widgetWithText(ChoiceChip, 'Nguồn Số 01'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, 'Nguồn Số 18'), findsNothing);
    },
  );

  testWidgets(
    'HomeScreen collapses >18 genres, filters diacritic-insensitively, navigates on tap, and collapses cleanly',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 960);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final genres = List<Map<String, dynamic>>.generate(44, (index) {
        if (index == 0) {
          return {'id': 'g-1', 'slug': 'hanh-dong', 'name': 'Hành Động'};
        }
        if (index == 25) {
          return {'id': 'g-26', 'slug': 'kiem-hiep', 'name': 'Kiếm Hiệp'};
        }
        final number = index + 1;
        return {
          'id': 'g-$number',
          'slug': 'the-loai-$number',
          'name': 'Thể Loại ${number.toString().padLeft(2, '0')}',
        };
      });

      final client = _buildCatalogMockClient(
        latestRequests: <Map<String, String>>[],
        genres: genres,
        sources: const [
          {'key': 'phimapi', 'label': 'KKPhim', 'available': true},
        ],
      );
      final catalogRepo = CatalogRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: client,
        ),
      );
      final authSession = _TestAuthSession();

      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => HomeScreen(
              catalogRepository: catalogRepo,
              authSession: authSession,
            ),
          ),
          GoRoute(
            path: '/search',
            builder: (context, state) => Scaffold(
              body: Text('route:${state.uri}'),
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

      final outerScrollable = find.descendant(
        of: find.byType(RefreshIndicator),
        matching: find.byType(Scrollable),
      ).first;
      await tester.scrollUntilVisible(
        find.text('Thể loại'),
        220,
        scrollable: outerScrollable,
      );
      await tester.pumpAndSettle();

      expect(find.text('Thể loại'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, 'Hành Động'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, 'Thể Loại 18'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, '+26 thể loại'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, 'Kiếm Hiệp'), findsNothing);

      final expandChip = find.widgetWithText(ActionChip, '+26 thể loại');
      await Scrollable.ensureVisible(
        tester.element(expandChip),
        alignment: 0.5,
      );
      await tester.tap(expandChip);
      await tester.pumpAndSettle();

      expect(find.widgetWithText(ActionChip, 'Thu gọn'), findsOneWidget);
      final filterHint = find.text('Lọc 44 thể loại...');
      expect(filterHint, findsOneWidget);
      final filterField = find.ancestor(
        of: filterHint,
        matching: find.byType(TextField),
      );

      await tester.enterText(filterField, 'kiem hiep');
      await tester.pumpAndSettle();

      expect(find.widgetWithText(ActionChip, 'Kiếm Hiệp'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, 'Hành Động'), findsNothing);

      final collapseChip = find.widgetWithText(ActionChip, 'Thu gọn');
      await Scrollable.ensureVisible(
        tester.element(collapseChip),
        alignment: 0.5,
      );
      await tester.tap(collapseChip);
      await tester.pumpAndSettle();

      expect(find.widgetWithText(ActionChip, 'Thu gọn'), findsNothing);
      expect(find.text('Lọc 44 thể loại...'), findsNothing);
      expect(find.widgetWithText(ActionChip, '+26 thể loại'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, 'Kiếm Hiệp'), findsNothing);

      await tester.tap(find.widgetWithText(ActionChip, '+26 thể loại'));
      await tester.pumpAndSettle();
      final expandedField = find.ancestor(
        of: find.text('Lọc 44 thể loại...'),
        matching: find.byType(TextField),
      );
      await tester.enterText(expandedField, 'kiem hiep');
      await tester.pumpAndSettle();

      final kiemHiepChip = find.widgetWithText(ActionChip, 'Kiếm Hiệp');
      await Scrollable.ensureVisible(
        tester.element(kiemHiepChip),
        alignment: 0.5,
      );
      await tester.tap(kiemHiepChip);
      await tester.pumpAndSettle();

      expect(find.text('route:/search?genre=kiem-hiep'), findsOneWidget);
    },
  );

  testWidgets(
    'HomeScreen _SourceCategorySection filters Vietnamese sources diacritic-insensitively',
    (tester) async {
      final sources = <Map<String, dynamic>>[
        for (var i = 1; i <= 18; i++)
          {
            'key': 'src$i',
            'label': 'Nguồn Số ${i.toString().padLeft(2, '0')}',
            'available': true,
          },
        {
          'key': 'dm-vn',
          'label': 'Phim Lẻ Việt · DM',
          'available': true,
        },
        {
          'key': 'archive',
          'label': 'Kinh điển quốc tế',
          'available': true,
        },
      ];

      final client = _buildCatalogMockClient(
        latestRequests: <Map<String, String>>[],
        sources: sources,
      );
      final catalogRepo = CatalogRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: client,
        ),
      );
      await _pumpHomeAndScrollToSection(tester, catalogRepo);

      final expandChip = find.widgetWithText(ActionChip, '+2 nguồn');
      await Scrollable.ensureVisible(
        tester.element(expandChip),
        alignment: 0.5,
      );
      await tester.tap(expandChip);
      await tester.pumpAndSettle();

      final filterField = find.ancestor(
        of: find.text('Lọc 20 nguồn phim...'),
        matching: find.byType(TextField),
      );
      await Scrollable.ensureVisible(
        tester.element(filterField),
        alignment: 0.3,
      );

      await tester.enterText(filterField, 'phim viet');
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(ChoiceChip, 'Phim Lẻ Việt · DM'),
        findsOneWidget,
      );
      expect(find.widgetWithText(ChoiceChip, 'Nguồn Số 01'), findsNothing);

      await tester.enterText(filterField, 'kinh dien');
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(ChoiceChip, 'Kinh điển quốc tế'),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(ChoiceChip, 'Phim Lẻ Việt · DM'),
        findsNothing,
      );
    },
  );
}
