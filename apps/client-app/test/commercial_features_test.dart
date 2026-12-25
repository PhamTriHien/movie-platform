import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/billing_repository.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/commercial_repository.dart';
import 'package:movie_client_app/data/repositories/review_repository.dart';
import 'package:movie_client_app/data/repositories/watch_party_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/billing_models.dart';
import 'package:movie_client_app/domain/models/commercial_models.dart';
import 'package:movie_client_app/domain/models/playback_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/features/admin/admin_screen.dart';
import 'package:movie_client_app/ui/features/notifications/notifications_screen.dart';
import 'package:movie_client_app/ui/features/plans/plans_screen.dart';
import 'package:movie_client_app/ui/features/schedule/schedule_screen.dart';
import 'package:movie_client_app/ui/features/support/support_screen.dart';

class _SignedInTestAuth extends ChangeNotifier implements AuthSessionPort {
  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => 'admin@example.com';

  @override
  AuthSession? get currentSession => AuthSession(
        accessToken: 'token-123',
        refreshToken: 'refresh-123',
        expiresAt: DateTime(2030, 1, 1),
        userId: 'user-1',
        email: 'admin@example.com',
      );

  @override
  String? get currentUserId => 'user-1';

  @override
  String getDeviceName() => 'Test-PC';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-commercial-test';

  @override
  String getPlatformName() => 'windows';

  @override
  Future<String?> getValidAccessToken() async => 'token-123';

  @override
  Future<void> initialize() async {}

  @override
  bool get isSignedIn => true;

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

http.Response _json(Object payload, [int status = 200]) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    status,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  group('Commercial Domain Models', () {
    test('parses billing, playback SkipMarkers, and commercial models', () {
      final voucherPreview = VoucherValidationResult.fromJson({
        'valid': true,
        'voucherId': 'v-1',
        'code': 'VIP50',
        'discountType': 'percent',
        'discountValue': 50,
        'originalAmountVnd': 49000,
        'discountVnd': 20000,
        'finalAmountVnd': 29000,
      });
      expect(voucherPreview.valid, isTrue);
      expect(voucherPreview.finalAmountVnd, 29000);

      final rental = TitleRentalStatus.fromJson({
        'titleSlug': 'mai',
        'rented': true,
        'status': 'active',
        'expiresAt': '2030-01-01T00:00:00.000Z',
        'priceVnd': 29000,
        'rentalHours': 72,
      });
      expect(rental.rented, isTrue);
      expect(rental.rentalHours, 72);

      final markers = SkipMarkers.fromJson({
        'introStartSeconds': 5,
        'introEndSeconds': 90,
        'outroStartSeconds': 2400,
      });
      expect(markers.introEndSeconds, 90);

      final schedule = ReleaseScheduleResponse.fromJson({
        'generatedAt': '2026-11-27T00:00:00.000Z',
        'days': [
          {
            'date': '2026-11-27',
            'dayLabel': 'Hôm nay (27/11)',
            'items': [
              {
                'id': 't-1',
                'slug': 'dao-hai-tac',
                'type': 'series',
                'title': 'Đảo Hải Tặc',
                'genres': [],
              },
            ],
          },
        ],
      });
      expect(schedule.days.single.items.single.title, 'Đảo Hải Tặc');

      final room = WatchPartyRoom.fromJson({
        'code': 'ABC123',
        'titleSlug': 'mai',
        'titleName': 'Mai',
        'episodeId': 'ep-1',
        'episodeNumber': 1,
        'hostName': 'Hùng',
        'participantCount': 1,
        'participants': [
          {'id': 'c-1', 'name': 'Hùng', 'isHost': true},
        ],
        'state': {
          'playing': true,
          'positionSeconds': 42.5,
          'playbackRate': 1.0,
          'episodeId': 'ep-1',
        },
        'messages': [
          {
            'id': 'm-1',
            'senderName': 'Hùng',
            'text': 'Chào mọi người',
            'createdAt': '2026-11-27T00:00:00.000Z',
          },
        ],
      });
      expect(room.code, 'ABC123');
      expect(room.participants.single.isHost, isTrue);
      expect(room.messages.single.text, 'Chào mọi người');

      final telemetry = TelemetryAdminSummary.fromJson({
        'windowDays': 7,
        'totalEvents': 100,
        'startupCount': 40,
        'avgStartupMs': 350,
        'rebufferCount': 2,
        'errorCount': 1,
        'completeCount': 20,
        'errorRatePercent': 2.5,
        'paywallViews': 15,
        'checkoutStarts': 4,
        'openReportsCount': 3,
        'activeWatchPartyRooms': 2,
        'watchPartyParticipants': 5,
        'activeVouchersCount': 2,
        'activeRentalsCount': 1,
        'bySource': [
          {'source': 'Server 1', 'starts': 40, 'errors': 1, 'rebuffers': 2},
        ],
      });
      expect(telemetry.avgStartupMs, 350);
      expect(telemetry.bySource.single.source, 'Server 1');
    });
  });

  group('Commercial Repositories', () {
    test('BillingRepository, CatalogRepository, CommercialRepository, WatchPartyRepository contracts', () async {
      final mockClient = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/billing/vouchers/validate') {
          return _json({
            'valid': true,
            'code': 'SALE20',
            'discountType': 'percent',
            'discountValue': 20,
            'originalAmountVnd': 50000,
            'discountVnd': 10000,
            'finalAmountVnd': 40000,
          });
        }
        if (path == '/v1/billing/checkout/payos') {
          return _json({
            'transactionId': 'tx-1',
            'orderCode': 123456,
            'amountVnd': 40000,
            'discountVnd': 10000,
            'voucherCode': 'SALE20',
            'checkoutUrl': 'https://payos.test/123456',
          });
        }
        if (path == '/v1/billing/subscriptions/cancel') {
          return _json({
            'active': true,
            'status': 'canceled',
            'plan': {
              'id': 'p-1',
              'code': 'standard_monthly',
              'name': 'Tiêu chuẩn',
              'priceVnd': 49000,
              'billingCycleDays': 30,
              'maxConcurrentStreams': 2,
              'maxResolution': '1080p',
              'allowOfflineDownload': true,
              'maxOfflineDownloads': 5,
            },
          });
        }
        if (path == '/v1/billing/rentals') {
          return _json({
            'items': [
              {
                'id': 'r-1',
                'titleSlug': 'mai',
                'amountVnd': 29000,
                'rentalHours': 72,
                'status': 'active',
              },
            ],
          });
        }
        if (path == '/v1/billing/rentals/mai') {
          return _json({
            'titleSlug': 'mai',
            'rented': false,
            'priceVnd': 29000,
            'rentalHours': 72,
          });
        }
        if (path == '/v1/billing/rentals/mai/checkout') {
          return _json({
            'transactionId': 'rtx-1',
            'orderCode': 999111,
            'amountVnd': 29000,
            'rentalHours': 72,
            'discountVnd': 0,
            'checkoutUrl': 'https://payos.test/999111',
          });
        }
        if (path == '/v1/billing/referral') {
          return _json({'code': 'CINE1234', 'rewardDays': 7, 'usesCount': 2});
        }
        if (path == '/v1/billing/referral/redeem') {
          return _json({'redeemed': true, 'rewardDays': 7});
        }
        if (path == '/v1/catalog/schedule') {
          return _json({
            'generatedAt': '2026-11-27T00:00:00.000Z',
            'days': [
              {'date': '2026-11-27', 'dayLabel': 'Hôm nay', 'items': []},
            ],
          });
        }
        if (path == '/v1/notifications' && request.method == 'GET') {
          return _json({
            'items': [
              {
                'id': 'n-1',
                'category': 'system',
                'title': 'Chào mừng',
                'body': 'Phim mới đã lên sóng.',
                'isRead': false,
                'createdAt': '2026-11-27T00:00:00.000Z',
              },
            ],
            'unreadCount': 1,
          });
        }
        if (path == '/v1/notifications/n-1/read' ||
            path == '/v1/notifications/read-all') {
          return _json({'updated': true});
        }
        if (path == '/v1/ads/schedule') {
          return _json({
            'adFree': false,
            'slots': [
              {
                'campaignId': 'ad-1',
                'placement': 'pre_roll',
                'title': 'Ưu đãi mùa lễ',
                'mediaUrl': 'https://cdn.test/ad.mp4',
                'durationSeconds': 15,
                'skipAfterSeconds': 5,
              },
            ],
          });
        }
        if (path == '/v1/watch-party/rooms' && request.method == 'POST') {
          return _json({
            'code': 'XYZ789',
            'titleSlug': 'mai',
            'titleName': 'Mai',
            'episodeId': 'ep-1',
            'hostName': 'Minh',
            'participantCount': 0,
            'participants': [],
            'state': {
              'playing': false,
              'positionSeconds': 0,
              'playbackRate': 1,
              'episodeId': 'ep-1',
            },
            'messages': [],
          }, 201);
        }
        return _json({'message': 'Not found'}, 404);
      });

      final apiClient = ApiClient(
        baseUrl: 'https://api.example.com',
        httpClient: mockClient,
      );
      final auth = _SignedInTestAuth();
      final billing = BillingRepository(apiClient: apiClient, authSession: auth);
      final catalog = CatalogRepository(apiClient: apiClient);
      final commercial = CommercialRepository(apiClient: apiClient, authSession: auth);
      final watchParty = WatchPartyRepository(apiClient: apiClient);

      final v = await billing.validateVoucher(planCode: 'std', voucherCode: 'sale20');
      expect(v.finalAmountVnd, 40000);
      final co = await billing.createPayOsCheckout(planCode: 'std', voucherCode: 'SALE20');
      expect(co.discountVnd, 10000);
      final sub = await billing.cancelSubscription();
      expect(sub.status, 'canceled');
      expect((await billing.fetchMyRentals()).single.titleSlug, 'mai');
      expect((await billing.fetchTitleRental('mai')).priceVnd, 29000);
      expect((await billing.createRentalCheckout(slug: 'mai')).rentalHours, 72);
      expect((await billing.fetchReferral()).code, 'CINE1234');
      expect((await billing.redeemReferral('CINE9999')).redeemed, isTrue);

      final schedule = await catalog.fetchReleaseSchedule();
      expect(schedule.days.single.dayLabel, 'Hôm nay');

      final notifs = await commercial.fetchNotifications();
      expect(notifs.unreadCount, 1);
      await commercial.markNotificationRead('n-1');
      await commercial.markAllNotificationsRead();
      final ads = await commercial.fetchAdSchedule(titleSlug: 'mai', episodeId: 'ep-1');
      expect(ads.slots.single.title, 'Ưu đãi mùa lễ');

      final room = await watchParty.createRoom(
        titleSlug: 'mai',
        titleName: 'Mai',
        episodeId: 'ep-1',
        hostName: 'Minh',
      );
      expect(room.code, 'XYZ789');
      final wsUri = watchParty.buildWebSocketUri(
        code: 'XYZ789',
        name: 'Minh',
        isHost: true,
      );
      expect(wsUri.scheme, 'wss');
      expect(wsUri.path, '/v1/watch-party/ws');
    });
  });

  group('Commercial Screens Widget Tests', () {
    testWidgets('ScheduleScreen, NotificationsScreen, SupportScreen, PlansScreen, and 4-tab AdminScreen render cleanly',
        (tester) async {
      final mockClient = MockClient((request) async {
        final path = request.url.path;
        if (path == '/v1/catalog/schedule') {
          return _json({
            'generatedAt': '2026-11-27T00:00:00.000Z',
            'days': [
              {
                'date': '2026-11-27',
                'dayLabel': 'Hôm nay (27/11)',
                'items': [
                  {
                    'id': 't-1',
                    'slug': 'dao-hai-tac',
                    'type': 'series',
                    'title': 'Đảo Hải Tặc',
                    'genres': [],
                  },
                ],
              },
            ],
          });
        }
        if (path == '/v1/notifications') {
          return _json({
            'items': [
              {
                'id': 'n-1',
                'category': 'system',
                'title': 'Thông báo thử nghiệm',
                'body': 'Nội dung thông báo.',
                'isRead': false,
                'createdAt': '2026-11-27T00:00:00.000Z',
              },
            ],
            'unreadCount': 1,
          });
        }
        if (path == '/v1/reports/mine') {
          return _json({'items': []});
        }
        if (path == '/v1/billing/plans') {
          return _json([
            {
              'id': 'p-vip',
              'code': 'vip_monthly',
              'name': 'VIP Tháng',
              'priceVnd': 69000,
              'billingCycleDays': 30,
              'maxConcurrentStreams': 2,
              'maxResolution': '1080p',
              'allowOfflineDownload': true,
              'maxOfflineDownloads': 10,
            },
          ]);
        }
        if (path == '/v1/billing/subscription') {
          return _json({
            'active': true,
            'status': 'active',
            'plan': {
              'id': 'p-vip',
              'code': 'vip_monthly',
              'name': 'VIP Tháng',
              'priceVnd': 69000,
              'billingCycleDays': 30,
              'maxConcurrentStreams': 2,
              'maxResolution': '1080p',
              'allowOfflineDownload': true,
              'maxOfflineDownloads': 10,
            },
          });
        }
        if (path == '/v1/billing/transactions') {
          return _json([]);
        }
        if (path == '/v1/billing/rentals') {
          return _json({'items': []});
        }
        if (path == '/v1/billing/referral') {
          return _json({'code': 'CINEVIP7', 'rewardDays': 7, 'usesCount': 1});
        }
        if (path == '/v1/reviews/admin/recent') {
          return _json({'reviews': [], 'total': 0});
        }
        if (path == '/v1/catalog/sources') {
          return _json([]);
        }
        if (path == '/v1/reviews/datasets/status') {
          return _json({
            'imdb': {'loaded': true, 'loading': false, 'count': 100, 'fileExists': true},
            'movielens': {'loaded': true, 'loading': false, 'moviesCount': 50, 'ratingsCount': 200, 'fileExists': true},
          });
        }
        if (path == '/v1/reports/admin') {
          return _json({'items': [], 'total': 0, 'page': 1, 'limit': 40});
        }
        if (path == '/v1/telemetry/admin/summary') {
          return _json({
            'windowDays': 7,
            'totalEvents': 10,
            'startupCount': 5,
            'avgStartupMs': 240,
            'rebufferCount': 0,
            'errorCount': 0,
            'completeCount': 3,
            'errorRatePercent': 0,
            'paywallViews': 2,
            'checkoutStarts': 1,
            'openReportsCount': 0,
            'activeWatchPartyRooms': 1,
            'watchPartyParticipants': 2,
            'activeVouchersCount': 1,
            'activeRentalsCount': 0,
            'bySource': [],
          });
        }
        if (path == '/v1/reports/admin/audit-logs') {
          return _json({'items': []});
        }
        if (path == '/v1/billing/admin/vouchers') {
          return _json({'items': []});
        }
        if (path == '/v1/ads/admin/campaigns') {
          return _json({'items': []});
        }
        if (path == '/v1/telemetry/events') {
          return _json({'accepted': true}, 202);
        }
        return _json({'message': 'Not found'}, 404);
      });

      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: mockClient,
      );
      final auth = _SignedInTestAuth();
      final catalog = CatalogRepository(apiClient: apiClient);
      final commercial = CommercialRepository(apiClient: apiClient, authSession: auth);
      final billing = BillingRepository(apiClient: apiClient, authSession: auth);
      final review = ReviewRepository(apiClient: apiClient, authSession: auth);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: ScheduleScreen(catalogRepository: catalog),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Đảo Hải Tặc'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: NotificationsScreen(commercialRepository: commercial),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Thông báo thử nghiệm'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: SupportScreen(
            commercialRepository: commercial,
            authSession: auth,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Hỗ trợ & Pháp lý'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: PlansScreen(
            billingRepository: billing,
            authSession: auth,
            commercialRepository: commercial,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Mã ưu đãi / Voucher'), findsOneWidget);
      expect(find.text('Giới thiệu bạn bè'), findsOneWidget);
      expect(find.text('Hủy gia hạn gói'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: AdminScreen(
            reviewRepository: review,
            catalogRepository: catalog,
            authSession: auth,
            commercialRepository: commercial,
            billingRepository: billing,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Báo cáo & DMCA'), findsOneWidget);
      expect(find.text('Phân tích & QoE'), findsOneWidget);
      expect(find.text('Nguồn phim & Ưu đãi'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
