import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/core/user_activity_bus.dart';
import 'package:movie_client_app/data/repositories/billing_repository.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/coin_repository.dart';
import 'package:movie_client_app/data/repositories/commercial_repository.dart';
import 'package:movie_client_app/data/repositories/review_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/ui/features/admin/admin_view_model.dart';
import 'package:movie_client_app/ui/features/plans/plans_view_model.dart';
import 'package:movie_client_app/ui/features/rewards/rewards_view_model.dart';

class _MutableAuthSession extends ChangeNotifier implements AuthSessionPort {
  _MutableAuthSession({bool signedIn = true}) : _isSignedIn = signedIn;

  bool _isSignedIn;

  void setSignedIn(bool value) {
    if (_isSignedIn == value) return;
    _isSignedIn = value;
    notifyListeners();
  }

  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => _isSignedIn ? 'user@example.com' : null;

  @override
  AuthSession? get currentSession => _isSignedIn
      ? AuthSession(
          accessToken: 'jwt-test-token',
          refreshToken: 'refresh-test-token',
          expiresAt: DateTime(2030, 1, 1),
          userId: 'user-commercial-1',
          email: 'user@example.com',
        )
      : null;

  @override
  String? get currentUserId => _isSignedIn ? 'user-commercial-1' : null;

  @override
  String getDeviceName() => 'CommercialTestPC';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-commercial-vm';

  @override
  String getPlatformName() => 'windows';

  @override
  Future<String?> getValidAccessToken() async =>
      _isSignedIn ? 'jwt-test-token' : null;

  @override
  Future<void> initialize() async {}

  @override
  bool get isSignedIn => _isSignedIn;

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
  Future<void> signOut() async => setSignedIn(false);

  @override
  Future<void> deleteAccount() async => setSignedIn(false);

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
  }) =>
      throw UnimplementedError();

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

Map<String, dynamic> _vipPlanJson() => const {
      'id': 'plan-vip',
      'code': 'vip_month',
      'name': 'VIP Tháng',
      'description': 'Xem 4K không quảng cáo',
      'priceVnd': 49000,
      'billingCycleDays': 30,
      'maxConcurrentStreams': 4,
      'maxResolution': '4K',
      'allowOfflineDownload': true,
      'maxOfflineDownloads': 20,
    };

Map<String, dynamic> _freePlanJson() => const {
      'id': 'plan-free',
      'code': 'free',
      'name': 'Miễn phí',
      'priceVnd': 0,
      'billingCycleDays': 30,
      'maxConcurrentStreams': 1,
      'maxResolution': '720p',
      'allowOfflineDownload': false,
      'maxOfflineDownloads': 0,
    };

void main() {
  group('PlansViewModel', () {
    test(
      'loads signed-in billing state, validates voucher, runs PayOS checkout + polling transition, cancels subscription, and redeems referral',
      () async {
        final auth = _MutableAuthSession(signedIn: true);
        final bus = UserActivityBus();
        addTearDown(() {
          auth.dispose();
          bus.dispose();
        });

        var pollCount = 0;
        var checkoutVoucherSent = '';
        var subActive = false;

        final apiClient = ApiClient(
          baseUrlProvider: () => auth.apiBaseUrl,
          tokenProvider: auth.getValidAccessToken,
          httpClient: MockClient((request) async {
            final path = request.url.path;
            if (path == '/v1/billing/plans') {
              return _json([_freePlanJson(), _vipPlanJson()]);
            }
            if (path == '/v1/billing/subscription') {
              return _json({
                'active': subActive,
                'status': subActive ? 'active' : 'free',
                'plan': subActive ? _vipPlanJson() : _freePlanJson(),
              });
            }
            if (path == '/v1/billing/transactions') {
              return _json([
                {
                  'id': 'tx-1',
                  'orderCode': 9001,
                  'planCode': 'vip_month',
                  'planName': 'VIP Tháng',
                  'provider': 'payos',
                  'amountVnd': 49000,
                  'currency': 'VND',
                  'status': 'paid',
                  'createdAt': '2026-12-01T10:00:00Z',
                },
              ]);
            }
            if (path == '/v1/billing/rentals') {
              return _json([
                {
                  'id': 'rent-1',
                  'titleSlug': 'mai-2026',
                  'amountVnd': 29000,
                  'rentalHours': 72,
                  'status': 'active',
                  'expiresAt': '2030-01-01T00:00:00Z',
                },
              ]);
            }
            if (path == '/v1/billing/referral') {
              return _json({
                'code': 'REF2026',
                'rewardDays': 7,
                'usesCount': 2,
              });
            }
            if (path == '/v1/billing/vouchers/validate') {
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              if (body['voucherCode'] == 'INVALID') {
                return _json({'message': 'Mã giảm giá không hợp lệ'}, 400);
              }
              return _json({
                'valid': true,
                'voucherId': 'v-1',
                'code': 'SALE20',
                'discountType': 'percent',
                'discountValue': 20,
                'originalAmountVnd': 49000,
                'discountVnd': 9800,
                'finalAmountVnd': 39200,
              });
            }
            if (path == '/v1/billing/checkout/payos' &&
                request.method == 'POST') {
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              checkoutVoucherSent = body['voucherCode']?.toString() ?? '';
              return _json({
                'transactionId': 'tx-new-1',
                'orderCode': 123456,
                'amountVnd': 39200,
                'discountVnd': 9800,
                'voucherCode': 'SALE20',
                'checkoutUrl': 'https://pay.payos.vn/web/123456',
                'qrCode': '000201010212...',
              });
            }
            if (path == '/v1/billing/checkout/payos/123456') {
              pollCount += 1;
              if (pollCount == 1) {
                return _json({
                  'orderCode': 123456,
                  'status': 'pending',
                  'amountVnd': 39200,
                });
              }
              subActive = true;
              return _json({
                'orderCode': 123456,
                'status': 'paid',
                'amountVnd': 39200,
                'paidAt': '2026-12-20T12:00:00Z',
              });
            }
            if (path == '/v1/billing/subscriptions/cancel') {
              subActive = false;
              return _json({
                'active': false,
                'status': 'cancelled',
                'plan': _freePlanJson(),
              });
            }
            if (path == '/v1/billing/referral/redeem') {
              subActive = true;
              return _json({'redeemed': true, 'rewardDays': 7});
            }
            if (path == '/v1/telemetry/events') {
              return _json({'ok': true});
            }
            return _json({'message': 'Not found'}, 404);
          }),
        );

        final billingRepo = BillingRepository(
          apiClient: apiClient,
          authSession: auth,
          activityBus: bus,
        );
        addTearDown(billingRepo.dispose);

        final vm = PlansViewModel(
          billingRepository: billingRepo,
          authSession: auth,
          activityBus: bus,
        );
        addTearDown(vm.dispose);

        await vm.load();
        expect(vm.isLoading, isFalse);
        expect(vm.errorMessage, isNull);
        expect(vm.plans, hasLength(2));
        expect(vm.transactions, hasLength(1));
        expect(vm.myRentals, hasLength(1));
        expect(vm.referralSummary?.code, 'REF2026');

        final vipPlan = vm.plans.last;
        await vm.validateVoucherForPlan(plan: vipPlan, voucherCode: 'INVALID');
        expect(vm.voucherPreview, isNull);
        expect(vm.voucherErrorMessage, isNotNull);

        await vm.validateVoucherForPlan(plan: vipPlan, voucherCode: 'SALE20');
        expect(vm.voucherPreview?.finalAmountVnd, 39200);
        expect(vm.voucherErrorMessage, isNull);

        final checkoutErr = await vm.startPayOsCheckout(vipPlan.code);
        expect(checkoutErr, isNull);
        expect(checkoutVoucherSent, 'SALE20');
        expect(vm.latestCheckout?.orderCode, 123456);

        final firstPoll = await vm.fetchPayOsOrderStatus(123456);
        expect(firstPoll?.isPaid, isFalse);
        expect(bus.entitlementVersion, 0);

        final secondPoll = await vm.fetchPayOsOrderStatus(123456);
        expect(secondPoll?.isPaid, isTrue);
        expect(bus.entitlementVersion, 1);

        final cancelErr = await vm.cancelSubscription();
        expect(cancelErr, isNull);
        expect(vm.subscription?.active, isFalse);

        final emptyRedeem = await vm.redeemReferralCode('   ');
        expect(emptyRedeem, isFalse);
        expect(vm.referralErrorMessage, isNotNull);

        final okRedeem = await vm.redeemReferralCode('FRIEND7');
        expect(okRedeem, isTrue);
        expect(vm.referralSuccessMessage, contains('+7'));
        expect(vm.subscription?.active, isTrue);

        auth.setSignedIn(false);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(vm.subscription, isNull);
        expect(vm.transactions, isEmpty);
      },
    );

    test('handles fetchPlans errors and disposes safely mid-request', () async {
      final auth = _MutableAuthSession(signedIn: false);
      addTearDown(auth.dispose);

      final completer = Completer<http.Response>();
      var failImmediately = true;

      final apiClient = ApiClient(
        baseUrlProvider: () => auth.apiBaseUrl,
        tokenProvider: auth.getValidAccessToken,
        httpClient: MockClient((request) async {
          if (request.url.path == '/v1/billing/plans') {
            if (failImmediately) {
              return _json({'message': 'Lỗi máy chủ'}, 500);
            }
            return completer.future;
          }
          return _json({});
        }),
      );

      final billingRepo = BillingRepository(
        apiClient: apiClient,
        authSession: auth,
      );
      addTearDown(billingRepo.dispose);

      final vm = PlansViewModel(
        billingRepository: billingRepo,
        authSession: auth,
      );

      await vm.load();
      expect(vm.isLoading, isFalse);
      expect(vm.errorMessage, isNotNull);

      failImmediately = false;
      final inFlight = vm.load();
      vm.dispose();
      completer.complete(_json([_freePlanJson()]));
      await inFlight;
    });
  });

  group('AdminViewModel', () {
    test(
      'guards unauthenticated load, loads moderation/commercial data, paginates reviews, resolves reports, and manages vouchers/ads safely',
      () async {
        final auth = _MutableAuthSession(signedIn: false);
        addTearDown(auth.dispose);

        var openReports = <Map<String, dynamic>>[
          {
            'id': 'rep-1',
            'reportType': 'review',
            'status': 'open',
            'reason': 'Spam',
            'details': 'Nội dung quảng cáo',
            'createdAt': '2026-12-20T00:00:00Z',
            'updatedAt': '2026-12-20T00:00:00Z',
          },
        ];

        final apiClient = ApiClient(
          baseUrlProvider: () => auth.apiBaseUrl,
          tokenProvider: auth.getValidAccessToken,
          httpClient: MockClient((request) async {
            final path = request.url.path;
            if (path == '/v1/reviews/admin/recent') {
              final page = int.parse(request.url.queryParameters['page'] ?? '1');
              return _json({
                'reviews': [
                  {
                    'id': 'rev-$page',
                    'titleSlug': 'phim-$page',
                    'authorName': 'Khán giả $page',
                    'rating': 5,
                    'comment': 'Hay lắm $page',
                    'createdAt': '2026-12-20T00:00:00Z',
                    'updatedAt': '2026-12-20T00:00:00Z',
                  },
                ],
                'total': 2,
              });
            }
            if (path == '/v1/reviews/titles/phim-1/rev-1' &&
                request.method == 'DELETE') {
              return _json({'deleted': true});
            }
            if (path == '/v1/catalog/sources') {
              return _json({
                'sources': const [
                  {'key': 'phimapi', 'label': 'KKPhim', 'available': true},
                ],
              });
            }
            if (path == '/v1/reviews/datasets/status') {
              return _json({
                'imdb': {'loaded': true, 'loading': false, 'fileExists': true},
                'community': {
                  'loaded': false,
                  'loading': false,
                  'fileExists': false,
                },
              });
            }
            if (path == '/v1/reports/admin' && request.method == 'GET') {
              return _json({
                'items': openReports,
                'total': openReports.length,
                'page': 1,
                'limit': 40,
              });
            }
            if (path == '/v1/reports/admin/rep-1' &&
                request.method == 'PATCH') {
              openReports = const [];
              return _json({
                'report': {
                  'id': 'rep-1',
                  'reportType': 'review',
                  'status': 'resolved',
                  'reason': 'Spam',
                  'details': 'Đã xử lý',
                  'createdAt': '2026-12-20T00:00:00Z',
                  'updatedAt': '2026-12-20T01:00:00Z',
                },
                'deletedTarget': true,
              });
            }
            if (path == '/v1/telemetry/admin/summary') {
              return _json({
                'windowDays': 7,
                'totalEvents': 50,
                'startupCount': 20,
                'avgStartupMs': 310,
                'rebufferCount': 1,
                'errorCount': 0,
                'completeCount': 10,
                'errorRatePercent': 0,
                'paywallViews': 5,
                'checkoutStarts': 2,
              });
            }
            if (path == '/v1/reports/admin/audit-logs') {
              return _json({
                'items': [
                  {
                    'id': 'log-1',
                    'adminUserId': 'admin-1',
                    'action': 'resolve_report',
                    'entityType': 'report',
                    'entityId': 'rep-1',
                    'createdAt': '2026-12-20T01:00:00Z',
                  },
                ],
              });
            }
            if (path == '/v1/ads/admin/campaigns' && request.method == 'GET') {
              return _json({'items': const []});
            }
            if (path == '/v1/ads/admin/campaigns' && request.method == 'POST') {
              return _json({
                'id': 'ad-1',
                'name': 'Tết 2027',
                'placement': 'pre_roll',
                'mediaUrl': 'https://cdn.example.com/ad.mp4',
                'durationSeconds': 15,
                'skipAfterSeconds': 5,
                'isActive': true,
              });
            }
            if (path == '/v1/ads/admin/campaigns/ad-1' &&
                request.method == 'PATCH') {
              return _json({
                'id': 'ad-1',
                'name': 'Tết 2027',
                'placement': 'pre_roll',
                'mediaUrl': 'https://cdn.example.com/ad.mp4',
                'durationSeconds': 15,
                'skipAfterSeconds': 5,
                'isActive': false,
              });
            }
            if (path == '/v1/billing/admin/vouchers' &&
                request.method == 'GET') {
              return _json({'items': const []});
            }
            if (path == '/v1/billing/admin/vouchers' &&
                request.method == 'POST') {
              return _json({
                'id': 'v-1',
                'code': 'TET50',
                'discountType': 'percent',
                'discountValue': 50,
                'isActive': true,
              });
            }
            if (path == '/v1/billing/admin/vouchers/v-1' &&
                request.method == 'PATCH') {
              return _json({
                'id': 'v-1',
                'code': 'TET50',
                'discountType': 'percent',
                'discountValue': 50,
                'isActive': false,
              });
            }
            if (path == '/v1/notifications/admin/broadcast') {
              return _json({
                'id': 'notif-b1',
                'category': 'system',
                'title': 'Bảo trì',
                'body': 'Hoàn tất nâng cấp',
                'isRead': false,
                'createdAt': '2026-12-20T02:00:00Z',
              });
            }
            return _json({});
          }),
        );

        final reviewRepo = ReviewRepository(
          apiClient: apiClient,
          authSession: auth,
        );
        final catalogRepo = CatalogRepository(apiClient: apiClient);
        final commRepo = CommercialRepository(
          apiClient: apiClient,
          authSession: auth,
        );
        final billingRepo = BillingRepository(
          apiClient: apiClient,
          authSession: auth,
        );
        addTearDown(billingRepo.dispose);

        final vm = AdminViewModel(
          reviewRepository: reviewRepo,
          catalogRepository: catalogRepo,
          authSession: auth,
          commercialRepository: commRepo,
          billingRepository: billingRepo,
        );
        addTearDown(vm.dispose);

        await vm.load();
        expect(vm.errorMessage, isNotNull);
        expect(vm.reviews, isEmpty);

        auth.setSignedIn(true);
        await vm.load();
        expect(vm.errorMessage, isNull);
        expect(vm.reviews, hasLength(1));
        expect(vm.hasMoreReviews, isTrue);
        expect(vm.sources, hasLength(1));
        expect(vm.reports, hasLength(1));
        expect(vm.telemetrySummary?.avgStartupMs, 310);

        await vm.loadMoreReviews();
        expect(vm.reviews, hasLength(2));
        expect(vm.hasMoreReviews, isFalse);

        final delErr = await vm.deleteReview(vm.reviews.first);
        expect(delErr, isNull);
        expect(vm.reviews, hasLength(1));
        expect(vm.totalReviews, 1);

        final resolveErr = await vm.resolveReport(
          reportId: 'rep-1',
          status: 'resolved',
          resolutionNote: 'Đã gỡ spam',
          deleteTarget: true,
        );
        expect(resolveErr, isNull);
        expect(vm.reports, isEmpty);
        expect(vm.auditLogs, hasLength(1));

        expect(
          await vm.createVoucher(
            code: 'TET50',
            discountType: 'percent',
            discountValue: 50,
          ),
          isNull,
        );
        expect(vm.vouchers.single.isActive, isTrue);
        expect(await vm.toggleVoucher(vm.vouchers.single, false), isNull);
        expect(vm.vouchers.single.isActive, isFalse);

        expect(
          await vm.createAdCampaign(
            name: 'Tết 2027',
            mediaUrl: 'https://cdn.example.com/ad.mp4',
          ),
          isNull,
        );
        expect(vm.adCampaigns.single.isActive, isTrue);
        expect(await vm.toggleAdCampaign(vm.adCampaigns.single, false), isNull);
        expect(vm.adCampaigns.single.isActive, isFalse);

        expect(
          await vm.broadcastNotification(
            title: 'Bảo trì',
            body: 'Hoàn tất nâng cấp',
          ),
          isNull,
        );
      },
    );

    test('disposes safely while admin load is pending', () async {
      final auth = _MutableAuthSession(signedIn: true);
      addTearDown(auth.dispose);

      final completer = Completer<http.Response>();
      final apiClient = ApiClient(
        baseUrlProvider: () => auth.apiBaseUrl,
        tokenProvider: auth.getValidAccessToken,
        httpClient: MockClient((request) async {
          if (request.url.path == '/v1/reviews/admin/recent') {
            return completer.future;
          }
          return _json({'sources': const []});
        }),
      );

      final vm = AdminViewModel(
        reviewRepository: ReviewRepository(
          apiClient: apiClient,
          authSession: auth,
        ),
        catalogRepository: CatalogRepository(apiClient: apiClient),
        authSession: auth,
      );

      final pending = vm.load();
      vm.dispose();
      completer.complete(_json({'reviews': const [], 'total': 0}));
      await pending;
    });
  });

  group('RewardsViewModel', () {
    test(
      'loads wallet + rewards, executes check-in, handles ad reward countdown & claim, and redeems rewards with 401 sign-in handling',
      () async {
        final auth = _MutableAuthSession(signedIn: false);
        addTearDown(auth.dispose);

        var balance = 50;
        var checkedIn = false;

        Map<String, dynamic> walletJson() => {
              'balance': balance,
              'lifetimeEarned': balance,
              'lifetimeSpent': 0,
              'streakDays': checkedIn ? 3 : 2,
              'canCheckInToday': !checkedIn,
              'nextCheckInRewardCoins': 15,
              'dailyAdRewardsUsed': 0,
              'dailyAdRewardLimit': 20,
            };

        final apiClient = ApiClient(
          baseUrlProvider: () => auth.apiBaseUrl,
          tokenProvider: auth.getValidAccessToken,
          httpClient: MockClient((request) async {
            final path = request.url.path;
            if (path == '/v1/coins/wallet') {
              return _json(walletJson());
            }
            if (path == '/v1/coins/rewards') {
              return _json({
                'rewards': [
                  {
                    'code': 'vip_3d',
                    'name': 'VIP 3 ngày',
                    'description': 'Đổi 3 ngày VIP',
                    'rewardType': 'vip_days',
                    'costCoins': 40,
                    'rewardValue': 3,
                  },
                ],
                'redemptions': const [],
              });
            }
            if (path == '/v1/coins/checkin') {
              if (checkedIn) {
                return _json({'message': 'Hôm nay bạn đã điểm danh rồi'}, 409);
              }
              checkedIn = true;
              balance += 15;
              return _json({
                'awardedCoins': 15,
                'streakDays': 3,
                'balance': balance,
                'wallet': walletJson(),
              });
            }
            if (path == '/v1/coins/ad-reward/start') {
              return _json({
                'tokenId': 'ad-tok-1',
                'rewardCoins': 20,
                'minWatchSeconds': 1,
                'remainingToday': 19,
                'dailyLimit': 20,
              });
            }
            if (path == '/v1/coins/ad-reward/complete') {
              balance += 20;
              return _json({
                'awardedCoins': 20,
                'balance': balance,
                'wallet': walletJson(),
              });
            }
            if (path == '/v1/coins/rewards/vip_3d/redeem') {
              if (!auth.isSignedIn) {
                return _json({'message': 'Vui lòng đăng nhập để đổi VIP'}, 401);
              }
              balance -= 40;
              return _json({
                'redeemed': true,
                'resultCode': 'VIP-3D-OK',
                'resultSummary': 'Đã kích hoạt 3 ngày VIP!',
                'wallet': walletJson(),
              });
            }
            return _json({});
          }),
        );

        final coinRepo = CoinRepository(
          apiClient: apiClient,
          authSession: auth,
        );
        addTearDown(coinRepo.dispose);

        final vm = RewardsViewModel(
          coinRepository: coinRepo,
          authSession: auth,
        );
        addTearDown(vm.dispose);

        await vm.load();
        expect(vm.wallet?.balance, 50);
        expect(vm.rewards, hasLength(1));

        expect(await vm.checkIn(), isTrue);
        expect(vm.wallet?.balance, 65);
        expect(vm.wallet?.streakDays, 3);

        expect(await vm.checkIn(), isFalse);
        expect(vm.actionErrorMessage, isNotNull);

        await vm.startRewardedAd();
        expect(vm.activeAdSession?.tokenId, 'ad-tok-1');
        expect(vm.adCountdownSeconds, 1);
        expect(vm.canClaimAd, isFalse);
        expect(await vm.claimRewardedAd(), isFalse);

        await Future<void>.delayed(const Duration(milliseconds: 1150));
        expect(vm.adCountdownSeconds, 0);
        expect(vm.canClaimAd, isTrue);

        expect(await vm.claimRewardedAd(), isTrue);
        expect(vm.wallet?.balance, 85);
        expect(vm.activeAdSession, isNull);

        final guestRedeem = await vm.redeemReward(vm.rewards.first);
        expect(guestRedeem, isNull);
        expect(vm.needsSignInForReward, isTrue);

        auth.setSignedIn(true);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        final signedInRedeem = await vm.redeemReward(vm.rewards.first);
        expect(signedInRedeem?.redeemed, isTrue);
        expect(vm.wallet?.balance, 45);
        expect(vm.redemptions, hasLength(1));
      },
    );

    test('cancels active ad timer cleanly on dispose', () async {
      final auth = _MutableAuthSession(signedIn: true);
      addTearDown(auth.dispose);

      final apiClient = ApiClient(
        baseUrlProvider: () => auth.apiBaseUrl,
        tokenProvider: auth.getValidAccessToken,
        httpClient: MockClient((request) async {
          if (request.url.path == '/v1/coins/ad-reward/start') {
            return _json({
              'tokenId': 'ad-tok-dispose',
              'rewardCoins': 20,
              'minWatchSeconds': 10,
              'remainingToday': 19,
              'dailyLimit': 20,
            });
          }
          return _json({});
        }),
      );

      final coinRepo = CoinRepository(
        apiClient: apiClient,
        authSession: auth,
      );
      addTearDown(coinRepo.dispose);

      final vm = RewardsViewModel(
        coinRepository: coinRepo,
        authSession: auth,
      );

      await vm.startRewardedAd();
      expect(vm.adCountdownSeconds, 10);
      vm.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
  });
}
