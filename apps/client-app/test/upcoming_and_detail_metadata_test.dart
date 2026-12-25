import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/offline_repository.dart';
import 'package:movie_client_app/data/repositories/review_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/commercial_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/ui/app_router.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/core/title_card.dart';
import 'package:movie_client_app/ui/features/schedule/schedule_screen.dart';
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
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-upcoming-test';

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

http.Response _jsonResponse(Object payload, [int status = 200]) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    status,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  sqfliteFfiInit();

  group('Upcoming & Detailed Metadata Domain Models', () {
    test('TitleSummary formattedReleasePeriod & JSON serialization', () {
      final monthYear = TitleSummary.fromJson({
        'id': 'u-1',
        'slug': 'du-an-mat',
        'type': 'movie',
        'title': 'Dự Án Mật',
        'genres': const [],
        'releaseYear': 2026,
        'releaseMonth': 5,
        'releaseDate': '2026-05-14',
        'durationText': '103 phút',
        'durationMinutes': 103,
        'status': 'upcoming',
        'statusLabel': 'Sắp chiếu',
        'isUpcoming': true,
        'isTheatrical': true,
      });

      expect(monthYear.formattedReleasePeriod, 'Tháng 05/2026');
      expect(monthYear.isUpcoming, isTrue);
      expect(monthYear.isTheatrical, isTrue);
      expect(monthYear.durationText, '103 phút');
      expect(monthYear.durationMinutes, 103);
      expect(monthYear.statusLabel, 'Sắp chiếu');
      expect(monthYear.toJson()['releaseMonth'], 5);
      expect(monthYear.toJson()['isUpcoming'], isTrue);

      const explicitLabel = TitleSummary(
        id: 'u-2',
        slug: 'cuoi-nam',
        type: TitleType.movie,
        title: 'Cuối Năm',
        genres: [],
        releaseYear: 2026,
        releaseMonth: 12,
        releaseLabel: 'Giáng sinh 2026',
        isUpcoming: true,
      );
      expect(explicitLabel.formattedReleasePeriod, 'Giáng sinh 2026');

      const yearOnlyUpcoming = TitleSummary(
        id: 'u-3',
        slug: 'nam-sau',
        type: TitleType.series,
        title: 'Năm Sau',
        genres: [],
        releaseYear: 2027,
        isUpcoming: true,
      );
      expect(yearOnlyUpcoming.formattedReleasePeriod, 'Năm 2027');

      const releasedYearOnly = TitleSummary(
        id: 'r-1',
        slug: 'phim-cu',
        type: TitleType.movie,
        title: 'Phim Cũ',
        genres: [],
        releaseYear: 2024,
      );
      expect(releasedYearOnly.formattedReleasePeriod, '2024');
    });

    test('TitleDetail formattedReleaseDateFull & extended metadata serialization', () {
      final detail = TitleDetail.fromJson({
        'id': 'td-1',
        'slug': 'hanh-tinh-cat-3',
        'type': 'movie',
        'title': 'Hành Tinh Cát 3',
        'originalTitle': 'Dune: Part Three',
        'synopsis': 'Nội dung chi tiết phần 3.',
        'releaseYear': 2026,
        'releaseMonth': 12,
        'releaseDate': '2026-12-18',
        'durationText': '165 phút',
        'status': 'upcoming',
        'statusLabel': 'Sắp công chiếu',
        'isUpcoming': true,
        'genres': const [],
        'seasons': const [],
        'episodes': const [],
        'showtimes': '20:00 Thứ 6 hàng tuần',
        'notify': 'Nhận thông báo khi mở suất chiếu',
        'alternativeNames': ['Dune 3', 'Xứ Cát 3'],
        'awards': 'Đề cử Oscar Kỹ xảo xuất sắc',
        'writers': ['Denis Villeneuve', 'Jon Spaihts'],
        'viewCount': 9800,
      });

      expect(
        detail.formattedReleaseDateFull,
        '18/12/2026 (Tháng 12/2026)',
      );
      expect(detail.showtimes, '20:00 Thứ 6 hàng tuần');
      expect(detail.notify, 'Nhận thông báo khi mở suất chiếu');
      expect(detail.alternativeNames, ['Dune 3', 'Xứ Cát 3']);
      expect(detail.awards, 'Đề cử Oscar Kỹ xảo xuất sắc');
      expect(detail.writers, ['Denis Villeneuve', 'Jon Spaihts']);
      expect(detail.viewCount, 9800);
      expect(detail.toJson()['awards'], 'Đề cử Oscar Kỹ xảo xuất sắc');
      expect(detail.toJson()['writers'], ['Denis Villeneuve', 'Jon Spaihts']);

      const monthOnlyDetail = TitleDetail(
        id: 'td-2',
        slug: 'thang-bay',
        type: TitleType.movie,
        title: 'Tháng Bảy',
        genres: [],
        seasons: [],
        episodes: [],
        releaseDate: '2026-07',
      );
      expect(monthOnlyDetail.formattedReleaseDateFull, 'Tháng 07/2026');
    });

    test('UpcomingCatalogResponse & ReleaseScheduleResponse deserialize Month/Year groups', () {
      final upcoming = UpcomingCatalogResponse.fromJson({
        'items': [
          {
            'id': 'u-1',
            'slug': 'cong-chieu-1',
            'type': 'movie',
            'title': 'Công Chiếu 1',
            'genres': const [],
            'releaseYear': 2026,
            'releaseMonth': 5,
            'isUpcoming': true,
          },
        ],
        'total': 2,
        'page': 1,
        'limit': 60,
        'availableYears': [2025, 2026],
        'availableMonths': [
          {
            'key': '2026-05',
            'year': 2026,
            'month': 5,
            'label': 'Tháng 05/2026',
            'count': 1,
          },
        ],
        'groups': [
          {
            'key': '2026-05',
            'year': 2026,
            'month': 5,
            'label': 'Tháng 05/2026',
            'count': 1,
            'items': [
              {
                'id': 'u-1',
                'slug': 'cong-chieu-1',
                'type': 'movie',
                'title': 'Công Chiếu 1',
                'genres': const [],
                'releaseYear': 2026,
                'releaseMonth': 5,
                'isUpcoming': true,
              },
            ],
          },
        ],
      });

      expect(upcoming.total, 2);
      expect(upcoming.availableYears, [2025, 2026]);
      expect(upcoming.availableMonths.single.label, 'Tháng 05/2026');
      expect(upcoming.groups.single.items.single.title, 'Công Chiếu 1');

      final schedule = ReleaseScheduleResponse.fromJson({
        'generatedAt': '2026-11-28T00:00:00.000Z',
        'days': const [],
        'upcomingGroups': [
          {
            'key': '2026-05',
            'year': 2026,
            'month': 5,
            'label': 'Tháng 05/2026',
            'count': 2,
            'items': const [],
          },
        ],
        'availableYears': [2026],
        'availableMonths': [
          {
            'key': '2026-05',
            'year': 2026,
            'month': 5,
            'label': 'Tháng 05/2026',
            'count': 2,
          },
        ],
      });

      expect(schedule.upcomingTotal, 2);
      expect(schedule.upcomingGroups.single.key, '2026-05');
      expect(schedule.availableYears, [2026]);
      expect(schedule.availableMonths.single.count, 2);
    });

    test('Router normalizes /sap-chieu and /phim-sap-chieu aliases', () {
      expect(
        normalizeDeepLinkUri(Uri.parse('/sap-chieu')),
        '/schedule?tab=upcoming',
      );
      expect(
        normalizeDeepLinkUri(Uri.parse('/phim-sap-chieu')),
        '/schedule?tab=upcoming',
      );
      expect(
        normalizeDeepLinkUri(Uri.parse('/sap-chieu?year=2026')),
        '/schedule?tab=upcoming&year=2026',
      );
    });
  });

  group('Upcoming & TitleDetail Widget Tests', () {
    testWidgets('TitleCard renders Sắp chiếu badge and Tháng 05/2026 period',
        (tester) async {
      const upcomingTitle = TitleSummary(
        id: 'u-card-1',
        slug: 'phim-sap-chieu-1',
        type: TitleType.movie,
        title: 'Bình Minh Rực Rỡ',
        releaseYear: 2026,
        releaseMonth: 5,
        durationText: '103 phút',
        isUpcoming: true,
        rating: 8.4,
        genres: [],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: TitleCard(
              title: upcomingTitle,
              onTap: () {},
            ),
          ),
        ),
      );

      expect(find.text('Sắp chiếu'), findsOneWidget);
      expect(find.text('Tháng 05/2026 · 103 phút'), findsOneWidget);
      expect(find.text('8.4'), findsOneWidget);
      expect(find.text('Phim lẻ'), findsOneWidget);
    });

    testWidgets(
        'ScheduleScreen(initialTab: upcoming) displays Month/Year groups and filters by year and month',
        (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1000, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final mockClient = MockClient((request) async {
        if (request.url.path == '/v1/catalog/schedule') {
          return _jsonResponse({
            'generatedAt': '2026-11-28T00:00:00.000Z',
            'days': const [],
            'upcomingTotal': 2,
            'availableYears': [2025, 2026],
            'availableMonths': [
              {
                'key': '2026-05',
                'year': 2026,
                'month': 5,
                'label': 'Tháng 05/2026',
                'count': 1,
              },
              {
                'key': '2025-unknown',
                'year': 2025,
                'month': null,
                'label': 'Năm 2025 · Chưa rõ tháng',
                'count': 1,
              },
            ],
            'upcomingGroups': [
              {
                'key': '2026-05',
                'year': 2026,
                'month': 5,
                'label': 'Tháng 05/2026',
                'count': 1,
                'items': [
                  {
                    'id': 'u-2026',
                    'slug': 'phim-thang-5-2026',
                    'type': 'movie',
                    'title': 'Hành Trình Tháng Năm',
                    'releaseYear': 2026,
                    'releaseMonth': 5,
                    'isUpcoming': true,
                    'genres': const [],
                  },
                ],
              },
              {
                'key': '2025-unknown',
                'year': 2025,
                'month': null,
                'label': 'Năm 2025 · Chưa rõ tháng',
                'count': 1,
                'items': [
                  {
                    'id': 'u-2025',
                    'slug': 'phim-2025-chua-ro-thang',
                    'type': 'series',
                    'title': 'Bí Ẩn Mùa Đông',
                    'releaseYear': 2025,
                    'isUpcoming': true,
                    'genres': const [],
                  },
                ],
              },
            ],
          });
        }
        return _jsonResponse({'message': 'Not found'}, 404);
      });

      final catalogRepo = CatalogRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: mockClient,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: ScheduleScreen(
            catalogRepository: catalogRepo,
            initialTab: 'upcoming',
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Lịch chiếu & Sắp ra mắt'), findsOneWidget);
      expect(find.text('Sắp ra mắt · Công chiếu (2)'), findsOneWidget);
      expect(find.text('Tháng 05/2026'), findsNWidgets(2));
      expect(find.text('Năm 2025 · Chưa rõ tháng'), findsOneWidget);
      expect(find.text('Hành Trình Tháng Năm'), findsOneWidget);
      expect(find.text('Bí Ẩn Mùa Đông'), findsOneWidget);

      await tester.tap(find.widgetWithText(ChoiceChip, '2026'));
      await tester.pumpAndSettle();

      expect(find.text('Hành Trình Tháng Năm'), findsOneWidget);
      expect(find.text('Bí Ẩn Mùa Đông'), findsNothing);

      await tester.tap(find.widgetWithText(ChoiceChip, 'Tất cả năm'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(ChoiceChip, 'Năm 2025 · Chưa rõ tháng (1)'),
      );
      await tester.pumpAndSettle();

      expect(find.text('Hành Trình Tháng Năm'), findsNothing);
      expect(find.text('Bí Ẩn Mùa Đông'), findsOneWidget);
    });

    testWidgets(
        'TitleDetailScreen renders upcoming banner, expandable synopsis, Thông tin chi tiết, and writers',
        (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1100, 1200);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final tempDir =
          Directory.systemTemp.createTempSync('title_detail_meta_test_');
      late LocalOfflineDb localDb;
      await tester.runAsync(() async {
        localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: p.join(tempDir.path, 'detail_meta.db'),
        );
      });
      addTearDown(() async {
        await tester.runAsync(() => localDb.close());
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final longSynopsis =
          'Đây là phần mô tả rất dài về bộ phim khoa học viễn tưởng sắp công chiếu. ' *
              8;

      final mockClient = MockClient((request) async {
        if (request.url.path == '/v1/catalog/titles/anh-trang-moi') {
          return _jsonResponse({
            'id': 'td-upcoming-1',
            'slug': 'anh-trang-moi',
            'type': 'movie',
            'title': 'Ánh Trăng Mới',
            'originalTitle': 'New Moonlight',
            'synopsis': longSynopsis,
            'releaseYear': 2026,
            'releaseMonth': 8,
            'releaseDate': '2026-08-21',
            'durationText': '128 phút',
            'status': 'upcoming',
            'statusLabel': 'Sắp chiếu rạp',
            'isUpcoming': true,
            'rating': 8.7,
            'voteCount': 1420,
            'quality': '4K',
            'lang': 'Vietsub',
            'ageRating': 'T13',
            'countryName': 'Việt Nam',
            'awards': 'Giải Khán giả bình chọn',
            'showtimes': 'Khởi chiếu toàn quốc 21/08',
            'notify': 'Bật nhắc lịch phát hành',
            'alternativeNames': ['Trăng Rằm', 'Moonlight VN'],
            'directors': ['Nguyễn Quang Dũng'],
            'writers': ['Trần Hữu Tấn'],
            'actors': ['Ngô Thanh Vân'],
            'genres': [
              {'id': 'g-1', 'slug': 'vien-tuong', 'name': 'Viễn tưởng'},
            ],
            'seasons': const [],
            'episodes': const [],
          });
        }
        if (request.url.path == '/v1/reviews/titles/anh-trang-moi') {
          return _jsonResponse({
            'titleSlug': 'anh-trang-moi',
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
            slug: 'anh-trang-moi',
            catalogRepository: catalogRepo,
            offlineRepository: offlineRepo,
            reviewRepository: reviewRepo,
            authSession: authSession,
          ),
        ),
      );
      for (var i = 0;
          i < 50 && find.text('Phim sắp công chiếu').evaluate().isEmpty;
          i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }

      expect(find.text('Phim sắp công chiếu'), findsOneWidget);
      expect(
        find.text('Công chiếu dự kiến: 21/08/2026 (Tháng 08/2026)'),
        findsOneWidget,
      );
      expect(find.text('8.7 (1.4K)'), findsOneWidget);
      expect(find.text('Nội dung phim'), findsOneWidget);
      expect(find.text('Xem thêm'), findsOneWidget);

      await tester.tap(find.text('Xem thêm'));
      await tester.pumpAndSettle();
      expect(find.text('Thu gọn'), findsOneWidget);

      expect(find.text('Thông tin chi tiết'), findsOneWidget);
      expect(find.text('Công chiếu / Phát hành'), findsOneWidget);
      expect(find.text('21/08/2026 (Tháng 08/2026)'), findsOneWidget);
      expect(find.text('Thời lượng'), findsOneWidget);
      expect(find.text('128 phút'), findsNWidgets(2));
      expect(find.text('Giải thưởng'), findsOneWidget);
      expect(find.text('Giải Khán giả bình chọn'), findsOneWidget);
      expect(find.text('Biên kịch'), findsOneWidget);
      expect(find.text('Trần Hữu Tấn'), findsOneWidget);
      expect(
        find.text(
          'Phim sắp công chiếu — chưa mở tập phát trực tuyến. Bạn có thể xem trailer hoặc lưu danh sách theo dõi.',
        ),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets(
        'TitleDetailScreen renders comments and POST recommendations directly below episodes without tabs',
        (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 1400);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final tempDir =
          Directory.systemTemp.createTempSync('title_detail_sections_test_');
      late LocalOfflineDb localDb;
      await tester.runAsync(() async {
        localDb = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: p.join(tempDir.path, 'detail_sections.db'),
        );
      });
      addTearDown(() async {
        await tester.runAsync(() => localDb.close());
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      var recommendationMethod = '';
      Map<String, dynamic>? recommendationBody;

      final mockClient = MockClient((request) async {
        final path = Uri.decodeComponent(request.url.path);
        if (path == '/v1/catalog/titles/vs:phim-4k-test') {
          return _jsonResponse({
            'id': 'td-vs-1',
            'slug': 'vs:phim-4k-test',
            'type': 'movie',
            'title': 'Phim 4K Thử Nghiệm',
            'originalTitle': 'Test 4K Film',
            'synopsis': 'Mô tả phim 4K.',
            'releaseYear': 2026,
            'status': 'completed',
            'statusLabel': 'Hoàn tất',
            'genres': [
              {'id': 'g-1', 'slug': 'hanh-dong', 'name': 'Hành Động'},
            ],
            'countries': [
              {'id': 'c-1', 'slug': 'han-quoc', 'name': 'Hàn Quốc'},
            ],
            'relatedTitles': const [],
            'seasons': const [],
            'episodes': [
              {
                'id': 'ep-vs-1',
                'slug': 'vs:phim-4k-test-full',
                'episodeNumber': 1,
                'title': 'Full',
                'durationSeconds': 5400,
                'isFreePreview': true,
                'availableServers': ['Vietsub #1'],
              },
            ],
          });
        }
        if (path == '/v1/reviews/titles/vs:phim-4k-test') {
          return _jsonResponse({
            'titleSlug': 'vs:phim-4k-test',
            'userSummary': {
              'averageRating': 4.5,
              'totalReviews': 1,
              'distribution': {'5': 1, '4': 0, '3': 0, '2': 0, '1': 0},
            },
            'myReview': null,
            'externalRatings': const [],
            'reviews': [
              {
                'id': 'rev-1',
                'titleSlug': 'vs:phim-4k-test',
                'authorName': 'Khán giả A',
                'rating': 5,
                'comment': 'Phim rất cuốn!',
                'origin': 'app',
                'createdAt': '2026-12-13T10:00:00.000Z',
              },
            ],
            'total': 1,
          });
        }
        if (path == '/v1/catalog/recommendations') {
          recommendationMethod = request.method;
          recommendationBody =
              jsonDecode(request.body) as Map<String, dynamic>;
          return _jsonResponse({
            'items': [
              {
                'id': 'rec-1',
                'slug': 'phim-de-xuat-tuong-tu',
                'type': 'movie',
                'title': 'Phim Đề Xuất Tương Tự',
                'releaseYear': 2026,
              },
            ],
            'reasonGenres': ['hanh-dong'],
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
            slug: 'vs:phim-4k-test',
            catalogRepository: catalogRepo,
            offlineRepository: offlineRepo,
            reviewRepository: reviewRepo,
            authSession: authSession,
          ),
        ),
      );

      for (var i = 0;
          i < 60 && find.text('Phim Đề Xuất Tương Tự').evaluate().isEmpty;
          i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }

      expect(find.byType(SegmentedButton<int>), findsNothing);
      expect(recommendationMethod, 'POST');
      expect(recommendationBody?['preferredGenres'], ['hanh-dong']);
      expect(recommendationBody?['preferredCountries'], ['han-quoc']);
      expect(recommendationBody?['excludeSlugs'], ['vs:phim-4k-test']);

      expect(find.text('Danh sách tập (1)'), findsOneWidget);
      expect(find.text('Bình luận & Đánh giá (1)'), findsOneWidget);
      expect(find.text('Phim rất cuốn!'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Phim tương tự & Đề xuất (1)'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Phim tương tự & Đề xuất (1)'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Phim Đề Xuất Tương Tự'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Phim Đề Xuất Tương Tự'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
