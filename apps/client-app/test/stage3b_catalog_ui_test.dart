import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/offline_repository.dart';
import 'package:movie_client_app/data/repositories/review_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/core/title_card.dart';
import 'package:movie_client_app/ui/features/home/home_screen.dart';
import 'package:movie_client_app/ui/features/home/home_view_model.dart';
import 'package:movie_client_app/ui/features/library/library_screen.dart';
import 'package:movie_client_app/ui/features/search/search_screen.dart';
import 'package:movie_client_app/ui/features/search/search_view_model.dart';
import 'package:movie_client_app/ui/features/title_detail/title_detail_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-stage3b-test';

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

void main() {
  sqfliteFfiInit();

  group('Stage 3B-1 Domain Models', () {
    test(
      'CatalogSourceOption, TitleSummary, EpisodeItem, TitleDetail, and HomeRail parse & serialize new Stage 3B fields safely',
      () {
        final fullSource = CatalogSourceOption.fromJson({
          'key': 'dm_vn',
          'label': 'Phim Lẻ Việt · DM',
          'available': true,
          'family': 'dailymotion',
          'familyLabel': 'Dailymotion',
          'contentLanguage': 'vi',
          'playbackMode': 'embed',
          'posterAspect': 'landscape',
          'isFeatured': true,
          'parentSource': 'dailymotion',
        });
        expect(fullSource.family, 'dailymotion');
        expect(fullSource.familyLabel, 'Dailymotion');
        expect(fullSource.contentLanguage, 'vi');
        expect(fullSource.playbackMode, 'embed');
        expect(fullSource.posterAspect, 'landscape');
        expect(fullSource.isFeatured, isTrue);
        expect(fullSource.parentSource, 'dailymotion');
        expect(fullSource.isLandscapePoster, isTrue);

        final roundTripSource = CatalogSourceOption.fromJson(
          fullSource.toJson(),
        );
        expect(roundTripSource.family, 'dailymotion');
        expect(roundTripSource.isFeatured, isTrue);
        expect(roundTripSource.parentSource, 'dailymotion');

        final legacySource = CatalogSourceOption.fromJson({
          'key': 'phimapi',
          'label': 'KKPhim',
        });
        expect(legacySource.available, isTrue);
        expect(legacySource.isFeatured, isFalse);
        expect(legacySource.family, isNull);
        expect(legacySource.parentSource, isNull);

        final summary = TitleSummary.fromJson({
          'id': 's-1',
          'slug': 'yt:video-1',
          'type': 'movie',
          'title': 'Phim Ngắn 16:9',
          'genres': const [],
          'posterAspect': 'landscape',
          'playbackMode': 'embed',
        });
        expect(summary.posterAspect, 'landscape');
        expect(summary.playbackMode, 'embed');
        expect(summary.isLandscapePoster, isTrue);
        expect(summary.toJson()['posterAspect'], 'landscape');
        expect(summary.toJson()['playbackMode'], 'embed');

        final defaultEp = EpisodeItem.fromJson({
          'id': 'ep-default',
          'slug': 'tap-1',
          'episodeNumber': 1,
          'title': 'Tập 1',
          'durationSeconds': 1200,
        });
        expect(defaultEp.supportsDownload, isTrue);
        expect(defaultEp.streamType, isNull);

        final embedEp = EpisodeItem.fromJson({
          'id': 'ep-embed',
          'slug': 'embed-1',
          'episodeNumber': 1,
          'title': 'Full',
          'durationSeconds': 0,
          'streamType': 'embed',
        });
        expect(embedEp.streamType, 'embed');
        expect(embedEp.supportsDownload, isFalse);

        final explicitFalseEp = EpisodeItem.fromJson({
          'id': 'ep-no-dl',
          'slug': 'no-dl',
          'episodeNumber': 2,
          'title': 'Tập 2',
          'durationSeconds': 600,
          'streamType': 'hls',
          'supportsDownload': false,
        });
        expect(explicitFalseEp.supportsDownload, isFalse);

        final detail = TitleDetail.fromJson({
          'id': 'd-1',
          'slug': 'yt_muse_vn:anime-1',
          'type': 'movie',
          'title': 'Anime Bản Quyền',
          'genres': const [],
          'posterAspect': 'landscape',
          'playbackMode': 'embed',
          'seasons': const [],
          'episodes': [embedEp.toJson()],
        });
        expect(detail.posterAspect, 'landscape');
        expect(detail.playbackMode, 'embed');
        expect(detail.isLandscapePoster, isTrue);
        expect(detail.supportsDownload, isFalse);
        expect(detail.toJson()['posterAspect'], 'landscape');
        expect(detail.toJson()['playbackMode'], 'embed');
        expect(detail.toJson()['supportsDownload'], isFalse);

        final rail = HomeRail.fromJson({
          'key': 'dailymotion',
          'title': 'Phim chọn lọc · Dailymotion',
          'cardAspect': 'landscape',
          'items': [summary.toJson()],
        });
        expect(rail.cardAspect, 'landscape');
        expect(rail.isLandscapeRail, isTrue);
        expect(rail.toJson()['cardAspect'], 'landscape');
      },
    );
  });

  group('Stage 3B-1 TitleCard', () {
    testWidgets(
      'TitleCard omits redundant Full when quality exists, supports 16:9 landscape aspect, and frames landscape artwork inside portrait card',
      (tester) async {
        const landscapeWithFullAndHd = TitleSummary(
          id: 't-land-1',
          slug: 'dm:landscape-1',
          type: TitleType.movie,
          title: 'Phim Ngắn Landscape',
          posterUrl: 'https://cdn.example.com/thumb-16x9.jpg',
          posterAspect: 'landscape',
          episodeCurrent: 'Full',
          quality: 'HD',
          genres: [],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: Column(
                children: [
                  TitleCard(
                    title: landscapeWithFullAndHd,
                    onTap: () {},
                  ),
                ],
              ),
            ),
          ),
        );

        expect(find.text('HD'), findsOneWidget);
        expect(find.text('Full · HD'), findsNothing);
        expect(
          find.descendant(
            of: find.byType(TitleCard),
            matching: find.byType(FramedBackdropImage),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(TitleCard),
            matching: find.byType(ImageFiltered),
          ),
          findsOneWidget,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: TitleCard(
                title: landscapeWithFullAndHd,
                width: 240,
                aspectRatio: 16 / 9,
                onTap: () {},
              ),
            ),
          ),
        );

        final aspectWidget = tester.widget<AspectRatio>(
          find.descendant(
            of: find.byType(TitleCard),
            matching: find.byType(AspectRatio),
          ),
        );
        expect(aspectWidget.aspectRatio, closeTo(16 / 9, 0.001));
        expect(
          find.descendant(
            of: find.byType(TitleCard),
            matching: find.byType(FramedBackdropImage),
          ),
          findsNothing,
        );
      },
    );
  });

  group('Stage 3B-1 HomeScreen & SearchViewModel', () {
    testWidgets(
      'HomeScreen groups multi-family sources into 2-level picker, renders 16:9 rails, and routes bilibili/yt_muse_vn/archive See-All correctly',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 960);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final client = MockClient((request) async {
          if (request.url.path == '/v1/catalog/home') {
            return _jsonResponse({
              'featured': null,
              'rails': [
                {
                  'key': 'bilibili',
                  'title': 'Phim Bộ Trung Quốc · Bilibili',
                  'cardAspect': 'portrait',
                  'items': [
                    {
                      'id': 'm-bl-1',
                      'slug': 'bl:donghua-1',
                      'type': 'series',
                      'title': 'Hoạt Hình Bilibili',
                      'posterAspect': 'portrait',
                      'genres': const [],
                    },
                  ],
                },
                {
                  'key': 'yt_muse_vn',
                  'title': 'YouTube Bản Quyền',
                  'cardAspect': 'landscape',
                  'items': [
                    {
                      'id': 'm-yt-1',
                      'slug': 'yt_muse_vn:anime-1',
                      'type': 'series',
                      'title': 'Anime Bản Quyền 16:9',
                      'posterAspect': 'landscape',
                      'genres': const [],
                    },
                  ],
                },
                {
                  'key': 'archive',
                  'title': 'Kinh điển quốc tế',
                  'cardAspect': 'landscape',
                  'items': [
                    {
                      'id': 'm-ia-1',
                      'slug': 'ia:classic-1',
                      'type': 'movie',
                      'title': 'Phim Kinh Điển',
                      'posterAspect': 'landscape',
                      'genres': const [],
                    },
                  ],
                },
              ],
              'genres': const [],
              'countries': const [],
              'sources': [
                {
                  'key': 'phimapi',
                  'label': 'KKPhim',
                  'available': true,
                  'family': 'vi-cinema',
                  'familyLabel': 'Phim Việt & Quốc Tế',
                  'isFeatured': true,
                  'parentSource': null,
                },
                {
                  'key': 'dailymotion',
                  'label': 'Dailymotion',
                  'available': true,
                  'family': 'dailymotion',
                  'familyLabel': 'Dailymotion',
                  'posterAspect': 'landscape',
                  'isFeatured': true,
                  'parentSource': null,
                },
                {
                  'key': 'dm_vn',
                  'label': 'Phim Lẻ Việt · DM',
                  'available': true,
                  'family': 'dailymotion',
                  'familyLabel': 'Dailymotion',
                  'posterAspect': 'landscape',
                  'isFeatured': false,
                  'parentSource': 'dailymotion',
                },
                {
                  'key': 'bilibili',
                  'label': 'Bilibili',
                  'available': true,
                  'family': 'bilibili',
                  'familyLabel': 'Bilibili & Hoa Ngữ',
                  'isFeatured': true,
                  'parentSource': null,
                },
                {
                  'key': 'yt_muse_vn',
                  'label': 'Muse Việt Nam',
                  'available': true,
                  'family': 'youtube',
                  'familyLabel': 'YouTube Chính Thức',
                  'posterAspect': 'landscape',
                  'isFeatured': false,
                  'parentSource': 'youtube',
                },
              ],
            });
          }
          if (request.url.path == '/v1/catalog/latest') {
            return _jsonResponse({
              'items': const [],
              'total': 0,
              'page': 1,
              'limit': 16,
            });
          }
          return _jsonResponse({'message': 'Not found'}, 404);
        });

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
              builder: (_, _) => HomeScreen(
                catalogRepository: catalogRepo,
                authSession: authSession,
              ),
            ),
            GoRoute(
              path: '/search',
              builder: (_, state) => Scaffold(body: Text('route:${state.uri}')),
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

        final outerScrollable = find
            .descendant(
              of: find.byType(RefreshIndicator),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          find.text('Nguồn phim'),
          240,
          scrollable: outerScrollable,
        );
        await tester.pumpAndSettle();

        // Family pills visible; non-featured sub-source hidden under 'Tất cả'
        expect(
          find.widgetWithText(ChoiceChip, 'Phim Việt & Quốc Tế'),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(ChoiceChip, 'Dailymotion (2)'),
          findsOneWidget,
        );
        expect(find.widgetWithText(ChoiceChip, 'Phim Lẻ Việt · DM'), findsNothing);

        // Selecting Dailymotion family expands only Dailymotion's sources
        final dmFamilyChip = find.widgetWithText(ChoiceChip, 'Dailymotion (2)');
        await Scrollable.ensureVisible(
          tester.element(dmFamilyChip),
          alignment: 0.5,
        );
        await tester.pumpAndSettle();
        await tester.tap(dmFamilyChip);
        await tester.pumpAndSettle();
        expect(
          find.widgetWithText(ChoiceChip, 'Phim Lẻ Việt · DM'),
          findsOneWidget,
        );
        expect(find.widgetWithText(ChoiceChip, 'KKPhim'), findsNothing);

        // Scroll to Bilibili & YouTube & Archive rails and check See-All routes
        Future<void> checkRailSeeAll(String railTitle, String expectedRoute) async {
          final scrollable = find
              .descendant(
                of: find.byType(RefreshIndicator),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.scrollUntilVisible(
            find.text(railTitle),
            200,
            scrollable: scrollable,
          );
          await tester.pumpAndSettle();

          if (railTitle == 'YouTube Bản Quyền') {
            final card = tester.widget<TitleCard>(
              find.ancestor(
                of: find.text('Anime Bản Quyền 16:9'),
                matching: find.byType(TitleCard),
              ),
            );
            expect(card.aspectRatio, closeTo(16 / 9, 0.001));
          }

          final headerRow = find
              .ancestor(
                of: find.text(railTitle),
                matching: find.byType(Row),
              )
              .first;
          final seeAll = find.descendant(
            of: headerRow,
            matching: find.widgetWithText(TextButton, 'Xem tất cả'),
          );
          await Scrollable.ensureVisible(
            tester.element(seeAll),
            alignment: 0.5,
          );
          await tester.pumpAndSettle();
          await tester.tap(seeAll);
          await tester.pumpAndSettle();

          expect(find.text('route:$expectedRoute'), findsOneWidget);
          router.go('/');
          await tester.pumpAndSettle();
        }

        await checkRailSeeAll(
          'Phim Bộ Trung Quốc · Bilibili',
          '/search?source=bilibili',
        );
        await checkRailSeeAll(
          'YouTube Bản Quyền',
          '/search?source=yt_muse_vn',
        );
        await checkRailSeeAll(
          'Kinh điển quốc tế',
          '/search?category=archive',
        );
      },
    );

    test(
      'SearchViewModel filters available == true sources while keeping active selectedSource',
      () async {
        final client = MockClient((request) async {
          if (request.url.path == '/v1/catalog/home') {
            return _jsonResponse({
              'featured': null,
              'rails': const [],
              'genres': const [],
              'countries': const [],
              'sources': [
                {'key': 'phimapi', 'label': 'KKPhim', 'available': true},
                {'key': 'disabled_a', 'label': 'Offline A', 'available': false},
                {
                  'key': 'deep_linked',
                  'label': 'Deep Linked',
                  'available': false,
                },
              ],
            });
          }
          if (request.url.path == '/v1/search') {
            return _jsonResponse({
              'items': const [],
              'total': 0,
              'page': 1,
              'limit': 20,
            });
          }
          return _jsonResponse({'message': 'Not found'}, 404);
        });

        final vm = SearchViewModel(
          catalogRepository: CatalogRepository(
            apiClient: ApiClient(
              baseUrl: 'http://localhost:4000',
              httpClient: client,
            ),
          ),
        );
        addTearDown(vm.dispose);

        vm.initialize(initialSource: 'deep_linked');
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(vm.sources.map((s) => s.key), ['phimapi', 'deep_linked']);
        expect(
          SearchViewModel.categoryOptions.any((c) => c.key == 'archive'),
          isTrue,
        );
        expect(
          HomeViewModel.latestCategories.any((c) => c.key == 'archive'),
          isTrue,
        );
      },
    );

    testWidgets(
      'SearchScreen switches to 16:9 landscape grid for landscape sources and caps unified source matches',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 960);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final manySources = List<Map<String, dynamic>>.generate(18, (i) {
          final idx = i + 1;
          return {
            'key': 'yt_ch_$idx',
            'label': 'Kênh YouTube $idx',
            'available': true,
            'family': 'youtube',
            'familyLabel': 'YouTube Chính Thức',
            'posterAspect': 'landscape',
            'isFeatured': idx <= 2,
            'parentSource': idx == 1 ? null : 'youtube',
          };
        });

        final client = MockClient((request) async {
          if (request.url.path == '/v1/catalog/home') {
            return _jsonResponse({
              'featured': null,
              'rails': const [],
              'genres': const [],
              'countries': const [],
              'sources': manySources,
            });
          }
          if (request.url.path == '/v1/search' ||
              request.url.path == '/v1/catalog/latest') {
            return _jsonResponse({
              'items': [
                {
                  'id': 'yt-1',
                  'slug': 'yt_ch_1:video-1',
                  'type': 'movie',
                  'title': 'Video Landscape Grid',
                  'posterAspect': 'landscape',
                  'genres': const [],
                },
              ],
              'total': 1,
              'page': 1,
              'limit': 20,
            });
          }
          return _jsonResponse({'message': 'Not found'}, 404);
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: SearchScreen(
              catalogRepository: CatalogRepository(
                apiClient: ApiClient(
                  baseUrl: 'http://localhost:4000',
                  httpClient: client,
                ),
              ),
              initialSource: 'yt_ch_1',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final card = tester.widget<TitleCard>(find.byType(TitleCard).first);
        expect(card.aspectRatio, closeTo(16 / 9, 0.001));

        await tester.tap(find.widgetWithText(OutlinedButton, 'Bộ lọc'));
        await tester.pumpAndSettle();

        final unifiedField = find.ancestor(
          of: find.text('Tìm thể loại, nguồn phim, quốc gia, năm...'),
          matching: find.byType(TextField),
        );
        await tester.enterText(unifiedField, 'youtube');
        await tester.pumpAndSettle();

        expect(find.widgetWithText(ActionChip, '+6 nguồn khác'), findsOneWidget);
      },
    );
  });

  group('Stage 3B-1 LibraryScreen & TitleDetailScreen', () {
    testWidgets(
      'LibraryScreen hides 00:00 when durationSeconds <= 0 and frames portrait covers',
      (tester) async {
        final tempDir =
            Directory.systemTemp.createTempSync('stage3b_library_test_');
        late LocalOfflineDb localDb;
        await tester.runAsync(() async {
          localDb = LocalOfflineDb(
            databaseFactoryOverride: databaseFactoryFfi,
            databasePathOverride: p.join(tempDir.path, 'stage3b_library.db'),
          );
          await localDb.upsertWatchProgress(
            ContinueWatchingItem(
              episodeId: 'ep-zero-dur',
              titleId: 'title-zero-dur',
              titleSlug: 'dm:phim-khong-thoi-luong',
              episodeSlug: 'full',
              title: 'Phim Không Có Thời Lượng',
              episodeTitle: 'Full',
              posterUrl: 'https://cdn.example.com/poster.jpg',
              positionSeconds: 95,
              durationSeconds: 0,
              completed: false,
              updatedAt: DateTime.utc(2026, 12, 16, 10, 0),
            ),
          );
        });
        addTearDown(() async {
          await tester.runAsync(() => localDb.close());
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        final authSession = _TestAuthSession();
        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: MockClient((_) async => _jsonResponse(const [])),
        );
        final catalogRepo = CatalogRepository(
          apiClient: apiClient,
          localDb: localDb,
          authSession: authSession,
        );
        final offlineRepo = OfflineRepository(
          apiClient: apiClient,
          authSession: authSession,
          localDb: localDb,
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: LibraryScreen(
              catalogRepository: catalogRepo,
              offlineRepository: offlineRepo,
              authSession: authSession,
            ),
          ),
        );
        for (var i = 0;
            i < 60 &&
                find.text('Phim Không Có Thời Lượng').evaluate().isEmpty;
            i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }

        expect(find.text('Phim Không Có Thời Lượng'), findsOneWidget);
        expect(find.text('Full · 01:35'), findsOneWidget);
        expect(find.textContaining('00:00'), findsNothing);
        expect(find.byType(FramedBackdropImage), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'TitleDetailScreen eliminates Full / 1, duplicate Tập prefix, 00:00, hides download for embed titles, and adapts desktop poster to 16:9',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 1200);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final tempDir =
            Directory.systemTemp.createTempSync('stage3b_detail_test_');
        late LocalOfflineDb localDb;
        await tester.runAsync(() async {
          localDb = LocalOfflineDb(
            databaseFactoryOverride: databaseFactoryFfi,
            databasePathOverride: p.join(tempDir.path, 'stage3b_detail.db'),
          );
        });
        addTearDown(() async {
          await tester.runAsync(() => localDb.close());
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        final mockClient = MockClient((request) async {
          final path = Uri.decodeComponent(request.url.path);
          if (path == '/v1/catalog/titles/dm:phim-nhung') {
            return _jsonResponse({
              'id': 'td-embed-1',
              'slug': 'dm:phim-nhung',
              'type': 'movie',
              'title': 'Phim Nhúng Dailymotion',
              'posterUrl': 'https://cdn.example.com/thumb-16x9.jpg',
              'posterAspect': 'landscape',
              'playbackMode': 'embed',
              'episodeCurrent': 'Full',
              'episodeTotal': '1',
              'durationText': '98 phút',
              'supportsDownload': false,
              'genres': const [],
              'seasons': const [],
              'episodes': [
                {
                  'id': 'ep-embed-1',
                  'slug': 'dm:phim-nhung-full',
                  'episodeNumber': 1,
                  'title': 'Tập 1: Tập 01',
                  'durationSeconds': 0,
                  'isFreePreview': true,
                  'drmProtected': false,
                  'streamType': 'embed',
                  'supportsDownload': false,
                },
              ],
            });
          }
          if (path == '/v1/reviews/titles/dm:phim-nhung') {
            return _jsonResponse({
              'titleSlug': 'dm:phim-nhung',
              'userSummary': {
                'averageRating': 0,
                'totalReviews': 0,
                'distribution': {'5': 0, '4': 0, '3': 0, '2': 0, '1': 0},
              },
              'myReview': null,
              'externalRatings': const [],
              'reviews': const [],
              'total': 0,
            });
          }
          return _jsonResponse({'message': 'Not found'}, 404);
        });

        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: mockClient,
        );
        final authSession = _TestAuthSession();
        final catalogRepo = CatalogRepository(
          apiClient: apiClient,
          localDb: localDb,
        );
        final offlineRepo = OfflineRepository(
          apiClient: apiClient,
          authSession: authSession,
          localDb: localDb,
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        );
        final reviewRepo = ReviewRepository(
          apiClient: apiClient,
          authSession: authSession,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: TitleDetailScreen(
              slug: 'dm:phim-nhung',
              catalogRepository: catalogRepo,
              offlineRepository: offlineRepo,
              reviewRepository: reviewRepo,
              authSession: authSession,
            ),
          ),
        );

        for (var i = 0;
            i < 60 &&
                find.text('Phim Nhúng Dailymotion').evaluate().isEmpty;
            i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        expect(find.text('Phim Nhúng Dailymotion'), findsOneWidget);
        expect(find.text('Full / 1'), findsNothing);
        expect(find.text('Số tập'), findsNothing);
        expect(find.text('Full'), findsOneWidget);
        expect(find.text('Tập 1: Tập 01'), findsNothing);
        expect(find.text('Tập 1'), findsOneWidget);
        expect(find.textContaining('00:00'), findsNothing);
        expect(find.text('98 phút · Miễn phí'), findsOneWidget);
        expect(find.byIcon(Icons.download_outlined), findsNothing);
        expect(
          find.byIcon(Icons.download_for_offline_outlined),
          findsNothing,
        );

        final posterAspectWidget = tester.widget<AspectRatio>(
          find.byType(AspectRatio).first,
        );
        expect(posterAspectWidget.aspectRatio, closeTo(16 / 9, 0.001));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
