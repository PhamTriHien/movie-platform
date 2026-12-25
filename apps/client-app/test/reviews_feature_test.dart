import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/offline_repository.dart';
import 'package:movie_client_app/data/repositories/review_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/review_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/ui/features/title_detail/title_detail_view_model.dart';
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
  String getDeviceName() => 'Test-Device';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'device-fp-123';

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

  group('Reviews & Multi-Source Domain Models', () {
    test('parses TitleReviewsResponse with userSummary, myReview, and externalRatings', () {
      final json = {
        'titleSlug': 'dao-pho-va-piano',
        'userSummary': {
          'averageRating': 4.5,
          'totalReviews': 12,
          'distribution': {
            '5': 8,
            '4': 2,
            '3': 2,
            '2': 0,
            '1': 0,
          },
        },
        'myReview': {
          'id': 'rev-mine',
          'titleSlug': 'dao-pho-va-piano',
          'authorName': 'Minh Anh',
          'rating': 5,
          'comment': 'Rất cảm động.',
          'origin': 'app',
          'isMine': true,
          'createdAt': '2026-03-01T10:00:00.000Z',
          'updatedAt': '2026-03-01T10:05:00.000Z',
        },
        'externalRatings': [
          {
            'source': 'imdb',
            'label': 'IMDb',
            'rating': 8.2,
            'scale': 10,
            'votes': 15400,
            'tags': ['lịch sử', 'chiến tranh', 'chính kịch'],
          },
        ],
        'reviews': [
          {
            'id': 'rev-mine',
            'titleSlug': 'dao-pho-va-piano',
            'authorName': 'Minh Anh',
            'rating': 5,
            'comment': 'Rất cảm động.',
            'origin': 'app',
            'isMine': true,
            'createdAt': '2026-03-01T10:00:00.000Z',
            'updatedAt': '2026-03-01T10:05:00.000Z',
          },
          {
            'id': 'rev-comm-1',
            'titleSlug': 'dao-pho-va-piano',
            'authorName': 'Thành Nam',
            'rating': 4,
            'comment': 'Bối cảnh chân thực.',
            'origin': 'community',
            'isMine': false,
            'createdAt': '2026-02-28T08:00:00.000Z',
            'updatedAt': '2026-02-28T08:00:00.000Z',
          },
        ],
        'total': 12,
      };

      final parsed = TitleReviewsResponse.fromJson(json);

      expect(parsed.titleSlug, 'dao-pho-va-piano');
      expect(parsed.userSummary.averageRating, 4.5);
      expect(parsed.userSummary.totalReviews, 12);
      expect(parsed.userSummary.distribution[5], 8);
      expect(parsed.userSummary.distribution[4], 2);
      expect(parsed.myReview, isNotNull);
      expect(parsed.myReview!.isMine, isTrue);
      expect(parsed.externalRatings.single.source, 'imdb');
      expect(parsed.externalRatings.single.votes, 15400);
      expect(parsed.externalRatings.single.tags, contains('lịch sử'));
      expect(parsed.reviews, hasLength(2));
      expect(parsed.reviews.last.origin, 'community');
      expect(parsed.total, 12);
    });

    test('parses CatalogSourceOption, TitleSummary metadata, and HomeCatalogResponse.sources', () {
      final home = HomeCatalogResponse.fromJson({
        'featured': {
          'id': 't-1',
          'slug': 'inception',
          'type': 'movie',
          'title': 'Inception',
          'genres': [],
          'source': 'kkphim',
          'sourceLabel': 'KKPhim',
          'imdbId': 'tt1375666',
          'tmdbId': 27205,
          'voteCount': 34000,
          'modifiedAt': '2026-05-01T12:00:00.000Z',
        },
        'rails': [],
        'genres': [],
        'sources': [
          {
            'key': 'kkphim',
            'label': 'KKPhim',
            'available': true,
            'titleCount': 12000,
          },
          {
            'key': 'nguonc',
            'label': 'Nguồn C',
            'available': true,
            'titleCount': 8500,
          },
        ],
      });

      expect(home.featured?.source, 'kkphim');
      expect(home.featured?.sourceLabel, 'KKPhim');
      expect(home.featured?.imdbId, 'tt1375666');
      expect(home.featured?.tmdbId, '27205');
      expect(home.featured?.voteCount, 34000);
      expect(home.featured?.modifiedAt, '2026-05-01T12:00:00.000Z');
      expect(home.sources, hasLength(2));
      expect(home.sources.first.key, 'kkphim');
      expect(home.sources.first.titleCount, 12000);
    });
  });

  group('ReviewRepository HTTP behavior', () {
    test('fetchTitleReviews, submitReview, and deleteReview attach fingerprint and parse responses', () async {
      final capturedRequests = <http.Request>[];
      final mockClient = MockClient((request) async {
        capturedRequests.add(request);
        if (request.method == 'GET' &&
            request.url.path == '/v1/reviews/titles/test-film') {
          return _jsonResponse({
            'titleSlug': 'test-film',
            'userSummary': {
              'averageRating': 4.0,
              'totalReviews': 1,
              'distribution': {'5': 0, '4': 1, '3': 0, '2': 0, '1': 0},
            },
            'myReview': null,
            'externalRatings': [],
            'reviews': [
              {
                'id': 'rev-1',
                'titleSlug': 'test-film',
                'authorName': 'Lan',
                'rating': 4,
                'comment': 'Hay',
                'origin': 'app',
                'isMine': false,
                'createdAt': '2026-05-01T10:00:00.000Z',
                'updatedAt': '2026-05-01T10:00:00.000Z',
              },
            ],
            'total': 1,
          });
        }

        if (request.method == 'POST' &&
            request.url.path == '/v1/reviews/titles/test-film') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return _jsonResponse({
            'review': {
              'id': 'rev-2',
              'titleSlug': 'test-film',
              'authorName': body['authorName'],
              'rating': body['rating'],
              'comment': body['comment'],
              'origin': 'app',
              'isMine': true,
              'createdAt': '2026-05-02T10:00:00.000Z',
              'updatedAt': '2026-05-02T10:00:00.000Z',
            },
            'userSummary': {
              'averageRating': 4.5,
              'totalReviews': 2,
              'distribution': {'5': 1, '4': 1, '3': 0, '2': 0, '1': 0},
            },
          });
        }

        if (request.method == 'DELETE' &&
            request.url.path == '/v1/reviews/titles/test-film/rev-2') {
          return _jsonResponse({
            'deleted': true,
            'userSummary': {
              'averageRating': 4.0,
              'totalReviews': 1,
              'distribution': {'5': 0, '4': 1, '3': 0, '2': 0, '1': 0},
            },
          });
        }

        return _jsonResponse({'message': 'Not found'}, 404);
      });

      final repo = ReviewRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: mockClient,
        ),
        authSession: _TestAuthSession(),
      );

      final fetched = await repo.fetchTitleReviews('test-film');
      expect(fetched.reviews, hasLength(1));
      expect(capturedRequests[0].headers['x-device-fingerprint'], 'device-fp-123');
      expect(capturedRequests[0].url.queryParameters['deviceFingerprint'], 'device-fp-123');

      final submitted = await repo.submitReview(
        slug: 'test-film',
        titleId: 'title-1',
        rating: 5,
        comment: 'Tuyệt vời!',
        authorName: 'Hùng',
      );
      expect(submitted.review.id, 'rev-2');
      expect(submitted.review.isMine, isTrue);
      expect(submitted.userSummary.averageRating, 4.5);
      final postBody = jsonDecode(capturedRequests[1].body) as Map<String, dynamic>;
      expect(postBody['deviceFingerprint'], 'device-fp-123');
      expect(postBody['rating'], 5);
      expect(capturedRequests[1].headers['x-device-fingerprint'], 'device-fp-123');

      final afterDeleteSummary = await repo.deleteReview(
        slug: 'test-film',
        reviewId: 'rev-2',
      );
      expect(afterDeleteSummary, isNotNull);
      expect(afterDeleteSummary!.totalReviews, 1);
      expect(capturedRequests[2].headers['x-device-fingerprint'], 'device-fp-123');
      expect(capturedRequests[2].url.queryParameters['deviceFingerprint'], 'device-fp-123');
    });

    test('fetchAdminRecentReviews and fetchDatasetsStatus parse admin payloads',
        () async {
      final mockClient = MockClient((request) async {
        if (request.url.path == '/v1/reviews/datasets/status') {
          return _jsonResponse({
            'imdb': {
              'loaded': true,
              'loading': false,
              'count': 1736576,
              'fileExists': true,
            },
            'movielens': {
              'loaded': true,
              'loading': false,
              'moviesCount': 9724,
              'ratingsCount': 100836,
              'fileExists': true,
            },
          });
        }
        if (request.url.path == '/v1/reviews/admin/recent') {
          return _jsonResponse({
            'reviews': [
              {
                'id': 'rev-admin-1',
                'titleSlug': 'mai',
                'authorName': 'Hải',
                'rating': 5,
                'comment': 'Hay xuất sắc',
                'origin': 'app',
                'isMine': false,
                'createdAt': '2026-11-01T10:00:00.000Z',
                'updatedAt': '2026-11-01T10:00:00.000Z',
              },
            ],
            'total': 1,
          });
        }
        return _jsonResponse({'message': 'Not found'}, 404);
      });

      final repo = ReviewRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: mockClient,
        ),
        authSession: _TestAuthSession(),
      );

      final stats = await repo.fetchDatasetsStatus();
      expect(stats.imdb.loaded, isTrue);
      expect(stats.imdb.count, 1736576);
      expect(stats.community.moviesCount, 9724);
      expect(stats.community.ratingsCount, 100836);

      final recent = await repo.fetchAdminRecentReviews(page: 1, limit: 10);
      expect(recent.total, 1);
      expect(recent.reviews.single.id, 'rev-admin-1');
      expect(recent.reviews.single.titleSlug, 'mai');
    });
  });

  group('TitleDetailViewModel review state updates', () {
    late Directory tempDir;
    late LocalOfflineDb localDb;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('title_detail_vm_test_');
      localDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(tempDir.path, 'detail_test.db'),
      );
    });

    tearDown(() async {
      await localDb.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('load, submitUserReview, and deleteUserReview update ViewModel state cleanly', () async {
      var failSubmit = false;

      final mockClient = MockClient((request) async {
        if (request.url.path == '/v1/catalog/titles/mai') {
          return _jsonResponse({
            'id': 'title-mai',
            'slug': 'mai',
            'type': 'movie',
            'title': 'Mai',
            'genres': [],
            'seasons': [],
            'episodes': [],
          });
        }

        if (request.method == 'GET' &&
            request.url.path == '/v1/reviews/titles/mai') {
          return _jsonResponse({
            'titleSlug': 'mai',
            'userSummary': {
              'averageRating': 4.0,
              'totalReviews': 1,
              'distribution': {'5': 0, '4': 1, '3': 0, '2': 0, '1': 0},
            },
            'myReview': null,
            'externalRatings': [
              {
                'source': 'imdb',
                'label': 'IMDb',
                'rating': 7.9,
                'scale': 10,
                'votes': 3200,
                'tags': ['tình cảm'],
              },
            ],
            'reviews': [
              {
                'id': 'rev-other',
                'titleSlug': 'mai',
                'authorName': 'Ngọc',
                'rating': 4,
                'comment': 'Đáng xem.',
                'origin': 'community',
                'isMine': false,
                'createdAt': '2026-04-10T10:00:00.000Z',
                'updatedAt': '2026-04-10T10:00:00.000Z',
              },
            ],
            'total': 1,
          });
        }

        if (request.method == 'POST' &&
            request.url.path == '/v1/reviews/titles/mai') {
          if (failSubmit) {
            return _jsonResponse({'message': 'Lỗi máy chủ đánh giá'}, 500);
          }
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return _jsonResponse({
            'review': {
              'id': 'rev-mine',
              'titleSlug': 'mai',
              'authorName': body['authorName'],
              'rating': body['rating'],
              'comment': body['comment'],
              'origin': 'app',
              'isMine': true,
              'createdAt': '2026-05-01T10:00:00.000Z',
              'updatedAt': '2026-05-01T10:00:00.000Z',
            },
            'userSummary': {
              'averageRating': 4.5,
              'totalReviews': 2,
              'distribution': {'5': 1, '4': 1, '3': 0, '2': 0, '1': 0},
            },
          });
        }

        if (request.method == 'DELETE' &&
            request.url.path == '/v1/reviews/titles/mai/rev-mine') {
          return _jsonResponse({
            'deleted': true,
            'userSummary': {
              'averageRating': 4.0,
              'totalReviews': 1,
              'distribution': {'5': 0, '4': 1, '3': 0, '2': 0, '1': 0},
            },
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

      final vm = TitleDetailViewModel(
        slug: 'mai',
        catalogRepository: catalogRepo,
        offlineRepository: offlineRepo,
        reviewRepository: reviewRepo,
        authSession: authSession,
      );

      await vm.load();
      expect(vm.detail?.title, 'Mai');
      expect(vm.reviewsResponse, isNotNull);
      expect(vm.reviewsResponse!.reviews, hasLength(1));
      expect(vm.reviewsResponse!.myReview, isNull);

      failSubmit = true;
      final failed = await vm.submitUserReview(
        rating: 5,
        comment: 'Rất hay',
        authorName: 'Minh',
      );
      expect(failed, isFalse);
      expect(vm.errorMessage, isNotNull);

      failSubmit = false;
      final submitted = await vm.submitUserReview(
        rating: 5,
        comment: 'Rất hay',
        authorName: 'Minh',
      );
      expect(submitted, isTrue);
      expect(vm.errorMessage, isNull);
      expect(vm.reviewsResponse!.myReview?.id, 'rev-mine');
      expect(vm.reviewsResponse!.userSummary.averageRating, 4.5);
      expect(vm.reviewsResponse!.userSummary.totalReviews, 2);
      expect(vm.reviewsResponse!.reviews, hasLength(2));
      expect(vm.reviewsResponse!.reviews.first.id, 'rev-mine');

      final deleted = await vm.deleteUserReview();
      expect(deleted, isTrue);
      expect(vm.reviewsResponse!.myReview, isNull);
      expect(vm.reviewsResponse!.userSummary.totalReviews, 1);
      expect(vm.reviewsResponse!.reviews, hasLength(1));
      expect(vm.reviewsResponse!.reviews.single.id, 'rev-other');

      vm.dispose();
    });

    test('TitleDetailViewModel loadMoreReviews and ReviewRepository episode comments work end-to-end', () async {
      final requestedUrls = <String>[];
      final mockClient = MockClient((request) async {
        requestedUrls.add('${request.method} ${request.url}');
        if (request.url.path == '/v1/catalog/titles/mai') {
          return _jsonResponse({
            'id': 'title-mai',
            'slug': 'mai',
            'type': 'movie',
            'title': 'Mai',
            'genres': [],
            'seasons': [],
            'episodes': [],
          });
        }
        if (request.url.path == '/v1/reviews/titles/mai' &&
            request.method == 'GET') {
          final page = int.tryParse(request.url.queryParameters['page'] ?? '1') ?? 1;
          return _jsonResponse({
            'titleSlug': 'mai',
            'userSummary': {
              'averageRating': 4.5,
              'totalReviews': 2,
              'distribution': {'5': 1, '4': 1, '3': 0, '2': 0, '1': 0},
            },
            'myReview': null,
            'externalRatings': [],
            'reviews': page == 1
                ? [
                    {
                      'id': 'rev-1',
                      'titleSlug': 'mai',
                      'authorName': 'Trang 1',
                      'rating': 5,
                      'comment': 'Hay',
                      'origin': 'app',
                      'isMine': false,
                      'createdAt': '2026-11-27T01:00:00.000Z',
                      'updatedAt': '2026-11-27T01:00:00.000Z',
                    },
                  ]
                : [
                    {
                      'id': 'rev-2',
                      'titleSlug': 'mai',
                      'authorName': 'Trang 2',
                      'rating': 4,
                      'comment': 'Ổn áp',
                      'origin': 'app',
                      'isMine': false,
                      'createdAt': '2026-11-27T00:00:00.000Z',
                      'updatedAt': '2026-11-27T00:00:00.000Z',
                    },
                  ],
            'total': 2,
          });
        }
        if (request.url.path == '/v1/reviews/titles/mai/comments' &&
            request.method == 'GET') {
          final epId = request.url.queryParameters['episodeId'];
          return _jsonResponse({
            'titleSlug': 'mai',
            'episodeId': epId,
            'summary': {
              'count': epId == null ? 2 : 1,
              'ratedCount': 1,
              'averageRating': 5,
            },
            'comments': [
              {
                'id': 'cmt-1',
                'titleSlug': 'mai',
                'episodeId': epId ?? 'ep-1',
                'episodeNumber': 1,
                'episodeTitle': 'Tập 1',
                'authorName': 'Bình An',
                'rating': 5,
                'comment': 'Tập đầu xuất sắc.',
                'createdAt': '2026-11-27T01:00:00.000Z',
                'updatedAt': '2026-11-27T01:00:00.000Z',
                'isMine': true,
              },
            ],
            'page': 1,
            'limit': 20,
            'total': epId == null ? 2 : 1,
          });
        }
        if (request.url.path == '/v1/reviews/titles/mai/comments' &&
            request.method == 'POST') {
          return _jsonResponse({
            'comment': {
              'id': 'cmt-new',
              'titleSlug': 'mai',
              'episodeId': 'ep-1',
              'episodeNumber': 1,
              'episodeTitle': 'Tập 1',
              'authorName': 'Khán giả',
              'rating': 4,
              'comment': 'Rất cảm động',
              'createdAt': '2026-11-27T02:00:00.000Z',
              'updatedAt': '2026-11-27T02:00:00.000Z',
              'isMine': true,
            },
            'summary': {'count': 2, 'ratedCount': 2, 'averageRating': 4.5},
          }, 201);
        }
        if (request.url.path == '/v1/reviews/titles/mai/comments/cmt-new' &&
            request.method == 'DELETE') {
          return _jsonResponse({'deleted': true});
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

      final vm = TitleDetailViewModel(
        slug: 'mai',
        catalogRepository: catalogRepo,
        offlineRepository: offlineRepo,
        reviewRepository: reviewRepo,
        authSession: authSession,
      );

      await vm.load();
      expect(vm.reviewsResponse?.hasMore, isTrue);
      await vm.loadMoreReviews();
      expect(vm.reviewsResponse?.reviews.map((r) => r.id), ['rev-1', 'rev-2']);
      expect(vm.reviewsResponse?.hasMore, isFalse);

      final singleEp = await reviewRepo.fetchEpisodeComments('mai', episodeId: 'ep-1');
      expect(singleEp.episodeId, 'ep-1');
      expect(singleEp.total, 1);

      final allEps = await reviewRepo.fetchEpisodeComments('mai');
      expect(allEps.episodeId, isNull);
      expect(allEps.hasMore, isTrue);

      final created = await reviewRepo.createEpisodeComment(
        slug: 'mai',
        episodeId: 'ep-1',
        episodeNumber: 1,
        authorName: 'Khán giả',
        rating: 4,
        comment: 'Rất cảm động',
      );
      expect(created.comment.id, 'cmt-new');
      expect(created.summary.averageRating, 4.5);

      final deleted = await reviewRepo.deleteEpisodeComment(
        slug: 'mai',
        commentId: 'cmt-new',
      );
      expect(deleted, isTrue);
      vm.dispose();
    });

    test('parses nested replies, spoiler flag, and comment likes', () async {
      final parsed = EpisodeCommentsResponse.fromJson({
        'titleSlug': 'mai',
        'episodeId': 'ep-1',
        'summary': {'count': 2, 'ratedCount': 1, 'averageRating': 5.0},
        'comments': [
          {
            'id': 'cmt-parent',
            'titleSlug': 'mai',
            'episodeId': 'ep-1',
            'episodeNumber': 1,
            'isSpoiler': true,
            'likeCount': 3,
            'isLikedByMe': true,
            'authorName': 'An',
            'rating': 5,
            'comment': 'Cú twist cuối tập rất bất ngờ!',
            'createdAt': '2026-11-27T01:00:00.000Z',
            'updatedAt': '2026-11-27T01:00:00.000Z',
            'isMine': false,
            'replyCount': 1,
            'replies': [
              {
                'id': 'cmt-reply-1',
                'titleSlug': 'mai',
                'episodeId': 'ep-1',
                'parentId': 'cmt-parent',
                'isSpoiler': false,
                'likeCount': 1,
                'isLikedByMe': false,
                'authorName': 'Bình',
                'comment': 'Đồng ý luôn!',
                'createdAt': '2026-11-27T01:05:00.000Z',
                'updatedAt': '2026-11-27T01:05:00.000Z',
                'isMine': true,
              },
            ],
          },
        ],
        'page': 1,
        'limit': 20,
        'total': 1,
      });

      final parent = parsed.comments.single;
      expect(parent.isSpoiler, isTrue);
      expect(parent.likeCount, 3);
      expect(parent.isLikedByMe, isTrue);
      expect(parent.replyCount, 1);
      expect(parent.replies.single.parentId, 'cmt-parent');
      expect(parent.replies.single.authorName, 'Bình');

      final capturedBodies = <Map<String, dynamic>>[];
      final mockClient = MockClient((request) async {
        if (request.url.path == '/v1/reviews/titles/mai/comments' &&
            request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          capturedBodies.add(body);
          return _jsonResponse({
            'comment': {
              'id': 'cmt-rep',
              'titleSlug': 'mai',
              'episodeId': 'ep-1',
              'parentId': body['parentId'],
              'isSpoiler': body['isSpoiler'] ?? false,
              'likeCount': 0,
              'isLikedByMe': false,
              'authorName': body['authorName'],
              'comment': body['comment'],
              'createdAt': '2026-11-27T02:00:00.000Z',
              'updatedAt': '2026-11-27T02:00:00.000Z',
              'isMine': true,
            },
            'summary': {'count': 3, 'ratedCount': 1, 'averageRating': 5.0},
          }, 201);
        }
        if (request.url.path ==
                '/v1/reviews/titles/mai/comments/cmt-parent/like' &&
            request.method == 'POST') {
          return _jsonResponse({
            'commentId': 'cmt-parent',
            'liked': true,
            'likeCount': 4,
          });
        }
        return _jsonResponse({'message': 'Not found'}, 404);
      });

      final repo = ReviewRepository(
        apiClient: ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: mockClient,
        ),
        authSession: _TestAuthSession(),
      );

      final replyRes = await repo.createEpisodeComment(
        slug: 'mai',
        episodeId: 'ep-1',
        parentId: 'cmt-parent',
        isSpoiler: true,
        authorName: 'Lan',
        comment: 'Trả lời có spoiler',
      );
      expect(replyRes.comment.parentId, 'cmt-parent');
      expect(replyRes.comment.isSpoiler, isTrue);
      expect(capturedBodies.single['parentId'], 'cmt-parent');
      expect(capturedBodies.single['isSpoiler'], isTrue);

      final likeRes = await repo.toggleEpisodeCommentLike(
        slug: 'mai',
        commentId: 'cmt-parent',
      );
      expect(likeRes.commentId, 'cmt-parent');
      expect(likeRes.liked, isTrue);
      expect(likeRes.likeCount, 4);
    });
  });
}
