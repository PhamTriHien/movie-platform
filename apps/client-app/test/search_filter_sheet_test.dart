import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/profile_repository.dart';
import 'package:movie_client_app/data/repositories/review_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/models/viewer_profile.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/core/vi_text_matcher.dart';
import 'package:movie_client_app/ui/features/admin/admin_screen.dart';
import 'package:movie_client_app/ui/features/home/home_screen.dart';
import 'package:movie_client_app/ui/features/search/search_screen.dart';
import 'package:movie_client_app/ui/features/search/search_view_model.dart';

class _TestAuthSession extends ChangeNotifier implements AuthSessionPort {
  _TestAuthSession({this.signedIn = false});

  final bool signedIn;

  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => signedIn ? 'admin@example.com' : null;

  @override
  AuthSession? get currentSession => signedIn
      ? AuthSession(
          accessToken: 'token-filter-test',
          refreshToken: 'refresh-filter-test',
          expiresAt: DateTime(2030, 1, 1),
          userId: 'user-filter-1',
          email: 'admin@example.com',
        )
      : null;

  @override
  String? get currentUserId => signedIn ? 'user-filter-1' : null;

  @override
  String getDeviceName() => 'Test-PC';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-search-filter-test';

  @override
  String getPlatformName() => 'windows';

  @override
  Future<String?> getValidAccessToken() async =>
      signedIn ? 'token-filter-test' : null;

  @override
  Future<void> initialize() async {}

  @override
  bool get isSignedIn => signedIn;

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
  Future<void> updateApiBaseUrl(String url) async {}
}

class _FakeKidsProfileRepository extends ChangeNotifier
    implements ProfileRepository {
  _FakeKidsProfileRepository(this._kidsMode);

  final bool _kidsMode;

  @override
  bool get isKidsMode => _kidsMode;

  @override
  String get activeProfileId => _kidsMode ? 'kids-1' : ViewerProfile.defaultProfileId;

  @override
  ViewerProfile get activeProfile => ViewerProfile(
        id: activeProfileId,
        name: _kidsMode ? 'Bé' : 'Chính',
        avatarColorHex: 0xFFEAB308,
        isKids: _kidsMode,
        createdAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      );

  @override
  bool get hasKidsPin => false;

  @override
  List<ViewerProfile> get profiles => [activeProfile];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ProfileRepository _makeKidsProfileRepo() => _FakeKidsProfileRepository(true);

http.Response _jsonResponse(Object payload, [int status = 200]) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    status,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

List<Map<String, dynamic>> _buildTestSources() {
  return [
    for (var i = 1; i <= 21; i++)
      {
        'key': 'src$i',
        'label': 'Nguồn Số ${i.toString().padLeft(2, '0')}',
        'available': true,
      },
    {
      'key': 'nasa',
      'label': 'NASA Archive',
      'available': true,
    },
  ];
}

List<Map<String, dynamic>> _buildTestGenres() {
  return [
    for (var i = 1; i <= 19; i++)
      {
        'id': 'g-$i',
        'slug': 'the-loai-$i',
        'name': 'Thể Loại ${i.toString().padLeft(2, '0')}',
      },
    {'id': 'g-kd', 'slug': 'kinh-di', 'name': 'Kinh Dị'},
    {'id': 'g-te', 'slug': 'tre-em', 'name': 'Trẻ Em'},
    {'id': 'g-th', 'slug': 'tien-hiep', 'name': 'Tiên Hiệp'},
  ];
}

List<Map<String, dynamic>> _buildTestCountries() {
  return [
    for (var i = 1; i <= 17; i++)
      {
        'id': 'c-$i',
        'slug': 'quoc-gia-$i',
        'name': 'Quốc Gia ${i.toString().padLeft(2, '0')}',
      },
    {'id': 'c-kr', 'slug': 'han-quoc', 'name': 'Hàn Quốc'},
  ];
}

MockClient _buildSearchMockClient({
  required List<Map<String, String>> searchRequests,
}) {
  final sources = _buildTestSources();
  final genres = _buildTestGenres();
  final countries = _buildTestCountries();

  return MockClient((request) async {
    if (request.url.path == '/v1/catalog/home') {
      return _jsonResponse({
        'featured': null,
        'rails': const [],
        'genres': genres,
        'countries': countries,
        'sources': sources,
      });
    }
    if (request.url.path == '/v1/search') {
      searchRequests.add(Map<String, String>.from(request.url.queryParameters));
      return _jsonResponse({
        'items': const [],
        'total': 0,
        'page': 1,
        'limit': 20,
      });
    }
    return _jsonResponse({'message': 'Not found'}, 404);
  });
}

void main() {
  group('vi_text_matcher & Kids genre filtering', () {
    test('normalizeViText strips diacritics, separators, and collapses whitespace', () {
      expect(normalizeViText('  Kiếm   Hiệp  '), 'kiem hiep');
      expect(normalizeViText('ĐẤT_RỪNG-PHƯƠNG·NAM'), 'dat rung phuong nam');
      expect(normalizeViText('Phim Lẻ Việt · DM'), 'phim le viet dm');
      expect(normalizeViText('Tiên Hiệp'), 'tien hiep');
      expect(normalizeViText('   ---   '), '');
    });

    test('matchesViQuery supports diacritic-insensitive and multi-token matching', () {
      expect(matchesViQuery('', ['Bất Kỳ']), isTrue);
      expect(matchesViQuery('tien hiep', ['Tiên Hiệp', 'tien-hiep']), isTrue);
      expect(
        matchesViQuery('phim viet', ['Phim Lẻ Việt · DM', 'dailymotion']),
        isTrue,
      );
      expect(matchesViQuery('nasa', ['NASA Archive', 'nasa']), isTrue);
      expect(matchesViQuery('han quoc', ['Nhật Bản', 'nhat-ban']), isFalse);
    });

    test('isKidsSafeGenre and isKidsSafeTitle permit Trẻ Em and block 18+/horror', () {
      const kidsGenre = Genre(id: 'g-te', slug: 'tre-em', name: 'Trẻ Em');
      const horrorGenre = Genre(id: 'g-kd', slug: 'kinh-di', name: 'Kinh Dị');
      const adultGenre = Genre(id: 'g-18', slug: 'tam-ly-18', name: 'Tâm Lý 18+');

      expect(isKidsSafeGenre(kidsGenre), isTrue);
      expect(isKidsSafeGenre(horrorGenre), isFalse);
      expect(isKidsSafeGenre(adultGenre), isFalse);

      const kidsShow = TitleSummary(
        id: 't-te',
        slug: 'chuong-trinh-tre-em',
        type: TitleType.series,
        title: 'Khám Phá Khoa Học',
        genres: [kidsGenre],
      );
      expect(isKidsSafeTitle(kidsShow), isTrue);
    });
  });

  group('SearchViewModel & Router year wiring', () {
    test('SearchViewModel.initialize validates initialYear and sends year param', () async {
      final searchRequests = <Map<String, String>>[];
      final client = _buildSearchMockClient(searchRequests: searchRequests);
      final vm = SearchViewModel(
        catalogRepository: CatalogRepository(
          apiClient: ApiClient(
            baseUrl: 'http://localhost:4000',
            httpClient: client,
          ),
        ),
      );
      addTearDown(vm.dispose);

      vm.initialize(initialYear: 1941);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(vm.selectedYear, 1941);
      expect(searchRequests.last['year'], '1941');

      vm.initialize(initialYear: 1800);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(vm.selectedYear, isNull);
    });

    testWidgets('/search?year=1941 wires initialYear to SearchScreen', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 960);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final searchRequests = <Map<String, String>>[];
      final client = _buildSearchMockClient(searchRequests: searchRequests);
      final catalogRepo = CatalogRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: client,
        ),
      );

      final router = GoRouter(
        initialLocation: '/search?year=1941',
        routes: [
          GoRoute(
            path: '/search',
            builder: (context, state) => SearchScreen(
              catalogRepository: catalogRepo,
              initialYear:
                  int.tryParse(state.uri.queryParameters['year'] ?? ''),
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

      expect(find.widgetWithText(InputChip, 'Năm 1941'), findsOneWidget);
      expect(searchRequests.any((q) => q['year'] == '1941'), isTrue);
    });
  });

  group('Search _AdvancedFilterSheet', () {
    testWidgets(
      'unified search filters genres, countries, sources, and years while keeping controller alive; per-section expand/filter works',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 960);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final searchRequests = <Map<String, String>>[];
        final client = _buildSearchMockClient(searchRequests: searchRequests);
        final catalogRepo = CatalogRepository(
          apiClient: ApiClient(
            baseUrl: 'http://localhost:4000',
            httpClient: client,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: SearchScreen(catalogRepository: catalogRepo),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.widgetWithText(OutlinedButton, 'Bộ lọc'));
        await tester.pumpAndSettle();

        expect(find.text('Bộ lọc nâng cao'), findsOneWidget);
        expect(find.text('Nguồn phim'), findsNothing);
        expect(find.widgetWithText(ChoiceChip, 'NASA Archive'), findsNothing);
        final unifiedHint =
            find.text('Tìm thể loại, danh mục, quốc gia, năm...');
        expect(unifiedHint, findsOneWidget);
        final unifiedField = find.ancestor(
          of: unifiedHint,
          matching: find.byType(TextField),
        );

        await tester.enterText(unifiedField, 'tien hiep');
        await tester.pumpAndSettle();
        final tienHiepChip = find.widgetWithText(ChoiceChip, 'Tiên Hiệp');
        expect(tienHiepChip, findsOneWidget);
        await tester.tap(tienHiepChip);
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(unifiedField).controller?.text,
          'tien hiep',
        );
        expect(
          tester
              .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Tiên Hiệp'))
              .selected,
          isTrue,
        );
        expect(searchRequests.last['genre'], 'tien-hiep');

        await tester.enterText(unifiedField, 'han quoc');
        await tester.pumpAndSettle();
        final hanQuocChip = find.widgetWithText(ChoiceChip, 'Hàn Quốc');
        expect(hanQuocChip, findsOneWidget);
        await tester.tap(hanQuocChip);
        await tester.pumpAndSettle();
        expect(searchRequests.last['country'], 'han-quoc');

        await tester.enterText(unifiedField, 'phim ai');
        await tester.pumpAndSettle();
        final aiCategoryChip = find.widgetWithText(ChoiceChip, 'Phim AI');
        expect(aiCategoryChip, findsOneWidget);
        await tester.tap(aiCategoryChip);
        await tester.pumpAndSettle();
        expect(searchRequests.last['category'], 'ai');
        expect(searchRequests.last.containsKey('source'), isFalse);

        await tester.enterText(unifiedField, 'nasa');
        await tester.pumpAndSettle();
        expect(find.widgetWithText(ChoiceChip, 'NASA Archive'), findsNothing);
        expect(find.text('Không tìm thấy mục lọc phù hợp'), findsOneWidget);

        await tester.enterText(unifiedField, '1941');
        await tester.pumpAndSettle();
        final yearChip = find.widgetWithText(ChoiceChip, '1941');
        expect(yearChip, findsOneWidget);
        await tester.tap(yearChip);
        await tester.pumpAndSettle();
        expect(searchRequests.last['year'], '1941');

        await tester.enterText(unifiedField, 'khong ton tai xyz');
        await tester.pumpAndSettle();
        expect(find.text('Không tìm thấy mục lọc phù hợp'), findsOneWidget);

        final clearUnified = find.descendant(
          of: unifiedField,
          matching: find.byIcon(Icons.close),
        );
        await tester.tap(clearUnified);
        await tester.pumpAndSettle();

        expect(find.text('Nguồn phim'), findsNothing);
        expect(find.widgetWithText(ChoiceChip, 'NASA Archive'), findsNothing);
        expect(find.widgetWithText(ChoiceChip, 'Phim AI'), findsOneWidget);

        final sheetScrollable = find.descendant(
          of: find.byKey(const ValueKey('search-filter-list')),
          matching: find.byType(Scrollable),
        ).first;

        final yearDropdownFinder = find.descendant(
          of: find.byType(DropdownButtonFormField<int?>),
          matching: find.byType(DropdownButton<int?>),
        );
        await tester.scrollUntilVisible(
          yearDropdownFinder,
          200,
          scrollable: sheetScrollable,
        );
        await tester.pumpAndSettle();
        final yearDropdown =
            tester.widget<DropdownButton<int?>>(yearDropdownFinder);
        final yearValues = yearDropdown.items?.map((e) => e.value).toList();
        expect(yearValues, containsAll([DateTime.now().year, 1920]));

        final expandCountries = find.widgetWithText(ActionChip, '+6 quốc gia');
        await tester.scrollUntilVisible(
          expandCountries,
          200,
          scrollable: sheetScrollable,
        );
        await tester.pumpAndSettle();
        expect(find.widgetWithText(ChoiceChip, 'Hàn Quốc'), findsOneWidget);
        expect(
          tester
              .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Hàn Quốc'))
              .selected,
          isTrue,
        );
        await tester.tap(expandCountries);
        await tester.pumpAndSettle();

        final countryField = find.ancestor(
          of: find.text('Lọc quốc gia...'),
          matching: find.byType(TextField),
        );
        await tester.enterText(countryField, 'han quoc');
        await tester.pumpAndSettle();
        expect(find.widgetWithText(ChoiceChip, 'Hàn Quốc'), findsOneWidget);
        expect(find.widgetWithText(ChoiceChip, 'Quốc Gia 01'), findsNothing);

        final collapseCountry = find.widgetWithText(ActionChip, 'Thu gọn').first;
        await Scrollable.ensureVisible(
          tester.element(collapseCountry),
          alignment: 0.5,
        );
        await tester.tap(collapseCountry);
        await tester.pumpAndSettle();

        final expandGenres = find.widgetWithText(ActionChip, '+4 thể loại');
        await tester.scrollUntilVisible(
          expandGenres,
          200,
          scrollable: sheetScrollable,
        );
        await tester.pumpAndSettle();
        expect(find.widgetWithText(ChoiceChip, 'Tiên Hiệp'), findsOneWidget);
        expect(
          tester
              .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Tiên Hiệp'))
              .selected,
          isTrue,
        );
        await tester.tap(expandGenres);
        await tester.pumpAndSettle();

        final genreField = find.ancestor(
          of: find.text('Lọc thể loại...'),
          matching: find.byType(TextField),
        );
        await tester.enterText(genreField, 'tien hiep');
        await tester.pumpAndSettle();
        expect(find.widgetWithText(ChoiceChip, 'Tiên Hiệp'), findsOneWidget);
        expect(find.widgetWithText(ChoiceChip, 'Thể Loại 01'), findsNothing);

        final applyBtn = find.widgetWithText(FilledButton, 'Áp dụng');
        await tester.scrollUntilVisible(
          applyBtn,
          200,
          scrollable: sheetScrollable,
        );
        await tester.pumpAndSettle();
        await tester.tap(applyBtn);
        await tester.pumpAndSettle();

        expect(find.widgetWithText(InputChip, 'Phim AI'), findsOneWidget);
        expect(find.widgetWithText(InputChip, 'NASA Archive'), findsNothing);
        expect(find.widgetWithText(InputChip, 'Hàn Quốc'), findsOneWidget);
        expect(find.widgetWithText(InputChip, 'Tiên Hiệp'), findsOneWidget);
        expect(find.widgetWithText(InputChip, 'Năm 1941'), findsOneWidget);
      },
    );

    testWidgets(
      'Kids Mode hides blocked genres like Kinh Dị while keeping Trẻ Em in filter sheet',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 960);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final client = _buildSearchMockClient(searchRequests: []);
        final catalogRepo = CatalogRepository(
          apiClient: ApiClient(
            baseUrl: 'http://localhost:4000',
            httpClient: client,
          ),
        );
        final kidsProfileRepo = _makeKidsProfileRepo();
        addTearDown(kidsProfileRepo.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: SearchScreen(
              catalogRepository: catalogRepo,
              profileRepository: kidsProfileRepo,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.widgetWithText(OutlinedButton, 'Bộ lọc'));
        await tester.pumpAndSettle();

        final unifiedField = find.ancestor(
          of: find.text('Tìm thể loại, danh mục, quốc gia, năm...'),
          matching: find.byType(TextField),
        );

        await tester.enterText(unifiedField, 'kinh di');
        await tester.pumpAndSettle();
        expect(find.widgetWithText(ChoiceChip, 'Kinh Dị'), findsNothing);
        expect(find.text('Không tìm thấy mục lọc phù hợp'), findsOneWidget);

        await tester.enterText(unifiedField, 'tre em');
        await tester.pumpAndSettle();
        expect(find.widgetWithText(ChoiceChip, 'Trẻ Em'), findsOneWidget);
      },
    );

    testWidgets(
      'HomeScreen hides blocked genres like Kinh Dị in Kids Mode while keeping Trẻ Em',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 960);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final client = _buildSearchMockClient(searchRequests: []);
        final catalogRepo = CatalogRepository(
          apiClient: ApiClient(
            baseUrl: 'http://localhost:4000',
            httpClient: client,
          ),
        );
        final kidsProfileRepo = _makeKidsProfileRepo();
        addTearDown(kidsProfileRepo.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: HomeScreen(
              catalogRepository: catalogRepo,
              authSession: _TestAuthSession(),
              profileRepository: kidsProfileRepo,
            ),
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

        await tester.tap(find.widgetWithText(ActionChip, '+3 thể loại'));
        await tester.pumpAndSettle();

        expect(find.widgetWithText(ActionChip, 'Trẻ Em'), findsOneWidget);
        expect(find.widgetWithText(ActionChip, 'Kinh Dị'), findsNothing);
      },
    );
  });

  group('AdminScreen sources search', () {
    testWidgets(
      'AdminScreen filters sources tab diacritic-insensitively',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 960);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final auth = _TestAuthSession(signedIn: true);
        final client = MockClient((request) async {
          switch (request.url.path) {
            case '/v1/reviews/admin/recent':
              return _jsonResponse({'reviews': const [], 'total': 0});
            case '/v1/catalog/sources':
              return _jsonResponse({
                'sources': const [
                  {'key': 'phimapi', 'label': 'KKPhim', 'available': true},
                  {
                    'key': 'dm-vn',
                    'label': 'Phim Lẻ Việt · DM',
                    'available': true,
                  },
                ],
              });
            default:
              return _jsonResponse({'message': 'Not found'}, 404);
          }
        });

        final api = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: client,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: AdminScreen(
              reviewRepository: ReviewRepository(
                apiClient: api,
                authSession: auth,
              ),
              catalogRepository: CatalogRepository(apiClient: api),
              authSession: auth,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Nguồn phim & Ưu đãi'));
        await tester.pumpAndSettle();

        expect(find.text('KKPhim'), findsOneWidget);
        expect(find.text('Phim Lẻ Việt · DM'), findsOneWidget);

        final searchField = find.ancestor(
          of: find.text('Tìm nguồn phim...'),
          matching: find.byType(TextField),
        );
        await tester.enterText(searchField, 'phim viet');
        await tester.pumpAndSettle();

        expect(find.text('Phim Lẻ Việt · DM'), findsOneWidget);
        expect(find.text('KKPhim'), findsNothing);
      },
    );
  });
}
