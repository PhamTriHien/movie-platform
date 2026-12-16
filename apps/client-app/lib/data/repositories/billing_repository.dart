import 'dart:async';

import '../../core/user_activity_bus.dart';
import '../../domain/models/auth_models.dart';
import '../../domain/models/billing_models.dart';
import '../../domain/ports/auth_session_port.dart';
import '../services/api_client.dart';
import '../services/google_play_billing_service.dart';

class BillingRepository {
  BillingRepository({
    required this._apiClient,
    required this._authSession,
    this._googlePlayService,
    this.activityBus,
  });

  final ApiClient _apiClient;
  final AuthSessionPort _authSession;
  final GooglePlayBillingService? _googlePlayService;
  final UserActivityBus? activityBus;

  final StreamController<SubscriptionStatus> _subscriptionUpdateController =
      StreamController<SubscriptionStatus>.broadcast();
  final Set<String> _verifiedPlayTokens = <String>{};
  List<PlanItem>? _cachedPlans;
  StreamSubscription<dynamic>? _playPurchaseSub;
  bool _isDirectPurchaseInFlight = false;
  bool _disposed = false;

  Stream<SubscriptionStatus> get googlePlaySubscriptionUpdates =>
      _subscriptionUpdateController.stream;

  Future<bool> isGooglePlayAvailable() async {
    final service = _googlePlayService;
    if (service == null) return false;
    return service.isAvailable();
  }

  Future<List<PlanItem>> fetchPlans() async {
    final json = await _apiClient.getJson(
      '/v1/billing/plans',
      authenticated: false,
    );
    final list = json as List<dynamic>;
    final plans = list
        .map((item) => PlanItem.fromJson(item as Map<String, dynamic>))
        .toList(growable: false);
    _cachedPlans = plans;
    return plans;
  }

  Future<SubscriptionStatus> fetchSubscriptionStatus() async {
    final json = await _apiClient.getJson('/v1/billing/subscription');
    return SubscriptionStatus.fromJson(json as Map<String, dynamic>);
  }

  Future<PayOsCheckoutResponse> createPayOsCheckout({
    required String planCode,
    String? voucherCode,
    String? returnUrl,
    String? cancelUrl,
  }) async {
    final cleanVoucher = voucherCode?.trim();
    final json = await _apiClient.postJson(
      '/v1/billing/checkout/payos',
      body: {
        'planCode': planCode,
        if (cleanVoucher != null && cleanVoucher.isNotEmpty)
          'voucherCode': cleanVoucher,
        'returnUrl': ?returnUrl,
        'cancelUrl': ?cancelUrl,
      },
    );
    return PayOsCheckoutResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<VoucherValidationResult> validateVoucher({
    String? planCode,
    String? titleSlug,
    int? baseAmountVnd,
    required String voucherCode,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/billing/vouchers/validate',
      body: {
        if (planCode != null && planCode.isNotEmpty) 'planCode': planCode,
        if (titleSlug != null && titleSlug.isNotEmpty) 'titleSlug': titleSlug,
        'baseAmountVnd': ?baseAmountVnd,
        'voucherCode': voucherCode.trim(),
      },
    );
    return VoucherValidationResult.fromJson(json as Map<String, dynamic>);
  }

  Future<SubscriptionStatus> cancelSubscription() async {
    final json = await _apiClient.postJson('/v1/billing/subscriptions/cancel');
    final status = SubscriptionStatus.fromJson(json as Map<String, dynamic>);
    activityBus?.notifyEntitlementChanged();
    return status;
  }

  Future<List<TitleRentalItem>> fetchMyRentals() async {
    final json = await _apiClient.getJson('/v1/billing/rentals');
    final rawList = json is List
        ? json
        : (json is Map<String, dynamic> && json['items'] is List
            ? json['items'] as List<dynamic>
            : const <dynamic>[]);
    return rawList
        .whereType<Map<String, dynamic>>()
        .map(TitleRentalItem.fromJson)
        .toList(growable: false);
  }

  Future<TitleRentalStatus> fetchTitleRental(String slug) async {
    final json = await _apiClient.getJson(
      '/v1/billing/rentals/${Uri.encodeComponent(slug)}',
    );
    return TitleRentalStatus.fromJson(json as Map<String, dynamic>);
  }

  Future<RentalCheckoutResponse> createRentalCheckout({
    required String slug,
    String? voucherCode,
    String? returnUrl,
    String? cancelUrl,
  }) async {
    final cleanVoucher = voucherCode?.trim();
    final json = await _apiClient.postJson(
      '/v1/billing/rentals/${Uri.encodeComponent(slug)}/checkout',
      body: {
        if (cleanVoucher != null && cleanVoucher.isNotEmpty)
          'voucherCode': cleanVoucher,
        'returnUrl': ?returnUrl,
        'cancelUrl': ?cancelUrl,
      },
    );
    return RentalCheckoutResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<ReferralSummary> fetchReferral() async {
    final json = await _apiClient.getJson('/v1/billing/referral');
    return ReferralSummary.fromJson(json as Map<String, dynamic>);
  }

  Future<ReferralRedeemResult> redeemReferral(String code) async {
    final json = await _apiClient.postJson(
      '/v1/billing/referral/redeem',
      body: {'code': code.trim()},
    );
    final result = ReferralRedeemResult.fromJson(json as Map<String, dynamic>);
    activityBus?.notifyEntitlementChanged();
    return result;
  }

  Future<List<VoucherItem>> fetchAdminVouchers() async {
    final json = await _apiClient.getJson('/v1/billing/admin/vouchers');
    final rawList = json is List
        ? json
        : (json is Map<String, dynamic> && json['items'] is List
            ? json['items'] as List<dynamic>
            : const <dynamic>[]);
    return rawList
        .whereType<Map<String, dynamic>>()
        .map(VoucherItem.fromJson)
        .toList(growable: false);
  }

  Future<VoucherItem> createAdminVoucher({
    required String code,
    String discountType = 'percent',
    required int discountValue,
    int minAmountVnd = 0,
    int? maxDiscountVnd,
    int? maxUses,
    List<String> applicablePlanCodes = const [],
    DateTime? expiresAt,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/billing/admin/vouchers',
      body: {
        'code': code.trim().toUpperCase(),
        'discountType': discountType,
        'discountValue': discountValue,
        'minAmountVnd': minAmountVnd,
        'maxDiscountVnd': ?maxDiscountVnd,
        'maxUses': ?maxUses,
        if (applicablePlanCodes.isNotEmpty)
          'applicablePlanCodes': applicablePlanCodes,
        if (expiresAt != null) 'expiresAt': expiresAt.toUtc().toIso8601String(),
      },
    );
    return VoucherItem.fromJson(json as Map<String, dynamic>);
  }

  Future<VoucherItem> toggleAdminVoucher({
    required String voucherId,
    required bool isActive,
  }) async {
    final json = await _apiClient.patchJson(
      '/v1/billing/admin/vouchers/${Uri.encodeComponent(voucherId)}',
      body: {'isActive': isActive},
    );
    return VoucherItem.fromJson(json as Map<String, dynamic>);
  }

  Future<SubscriptionStatus> verifyGooglePlay({
    required String planCode,
    required String purchaseToken,
    required String productId,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/billing/verify/google-play',
      body: {
        'planCode': planCode,
        'purchaseToken': purchaseToken,
        'productId': productId,
      },
    );
    final status = SubscriptionStatus.fromJson(json as Map<String, dynamic>);
    activityBus?.notifyEntitlementChanged();
    return status;
  }

  Future<SubscriptionStatus> purchaseWithGooglePlay(PlanItem plan) async {
    final service = _googlePlayService;
    if (service == null) {
      throw StateError('Dịch vụ thanh toán Google Play chưa được khởi tạo.');
    }
    final productId = plan.googlePlayProductId?.trim() ?? '';
    if (productId.isEmpty) {
      throw StateError('Gói ${plan.name} chưa hỗ trợ thanh toán Google Play.');
    }
    _isDirectPurchaseInFlight = true;
    try {
      final receipt = await service.purchaseSubscription(productId);
      final status = await verifyGooglePlay(
        planCode: plan.code,
        purchaseToken: receipt.purchaseToken,
        productId: receipt.productId,
      );
      _verifiedPlayTokens.add(receipt.purchaseToken);
      await receipt.acknowledge();
      if (!_disposed && !_subscriptionUpdateController.isClosed) {
        _subscriptionUpdateController.add(status);
      }
      return status;
    } finally {
      _isDirectPurchaseInFlight = false;
    }
  }

  Future<String?> _resolvePlanCodeForProduct(String productId) async {
    final cleanId = productId.trim();
    if (cleanId.isEmpty) return null;
    var plans = _cachedPlans;
    if (plans == null || plans.isEmpty) {
      try {
        plans = await fetchPlans();
      } catch (_) {
        return null;
      }
    }
    for (final plan in plans) {
      if (plan.googlePlayProductId?.trim() == cleanId) {
        return plan.code;
      }
    }
    return null;
  }

  Future<SubscriptionStatus?> handleGooglePlayReceipt(
    GooglePlayPurchaseReceipt receipt, {
    String? knownPlanCode,
  }) async {
    if (!_authSession.isSignedIn) return null;
    if (knownPlanCode == null &&
        _verifiedPlayTokens.contains(receipt.purchaseToken)) {
      await receipt.acknowledge();
      return null;
    }
    final planCode =
        knownPlanCode ?? await _resolvePlanCodeForProduct(receipt.productId);
    if (planCode == null) return null;

    final status = await verifyGooglePlay(
      planCode: planCode,
      purchaseToken: receipt.purchaseToken,
      productId: receipt.productId,
    );
    _verifiedPlayTokens.add(receipt.purchaseToken);
    await receipt.acknowledge();
    if (!_disposed && !_subscriptionUpdateController.isClosed) {
      _subscriptionUpdateController.add(status);
    }
    return status;
  }

  void startGooglePlayPurchaseListener({
    void Function(SubscriptionStatus status)? onSubscriptionUpdated,
    void Function(Object error)? onError,
  }) {
    final service = _googlePlayService;
    if (service == null || _playPurchaseSub != null) return;
    _playPurchaseSub = service.startPurchaseListener(
      onReceipt: (receipt) async {
        if (_isDirectPurchaseInFlight) return;
        final status = await handleGooglePlayReceipt(receipt);
        if (status != null) {
          onSubscriptionUpdated?.call(status);
        }
      },
      onError: onError,
    );
  }

  Future<void> restoreGooglePlayPurchases() async {
    final service = _googlePlayService;
    if (service == null) {
      throw StateError('Dịch vụ thanh toán Google Play chưa được khởi tạo.');
    }
    _cachedPlans ??= await fetchPlans();
    await service.restorePurchases();
  }

  Future<void> dispose() async {
    _disposed = true;
    await _playPurchaseSub?.cancel();
    _playPurchaseSub = null;
    await _subscriptionUpdateController.close();
  }

  Future<UserProfile> fetchProfile() async {
    final json = await _apiClient.getJson('/v1/auth/me');
    return UserProfile.fromJson(json as Map<String, dynamic>);
  }

  Future<UserProfile> updateProfile({
    String? displayName,
    String? avatarUrl,
  }) async {
    final body = <String, dynamic>{
      if (displayName != null) 'displayName': displayName.trim(),
      if (avatarUrl != null) 'avatarUrl': avatarUrl.trim(),
    };
    final json = await _apiClient.patchJson('/v1/auth/me', body: body);
    return UserProfile.fromJson(json as Map<String, dynamic>);
  }

  Future<List<PaymentTransactionItem>> fetchTransactions() async {
    final json = await _apiClient.getJson('/v1/billing/transactions');
    final list = json is List
        ? json
        : (json is Map<String, dynamic> && json['items'] is List
            ? json['items'] as List
            : const <dynamic>[]);
    return list
        .map((item) => PaymentTransactionItem.fromJson(item as Map<String, dynamic>))
        .toList(growable: false);
  }

  Future<PayOsOrderStatus> fetchPayOsOrderStatus(int orderCode) async {
    final json = await _apiClient.getJson('/v1/billing/checkout/payos/$orderCode');
    final result = PayOsOrderStatus.fromJson(json as Map<String, dynamic>);
    if (result.isPaid) {
      activityBus?.notifyEntitlementChanged();
    }
    return result;
  }

  Future<UserDevice> registerCurrentDevice() async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final json = await _apiClient.postJson(
      '/v1/devices/register',
      body: {
        'deviceFingerprint': fingerprint,
        'platform': _authSession.getPlatformName(),
        'deviceName': _authSession.getDeviceName(),
      },
    );
    return UserDevice.fromJson(json as Map<String, dynamic>);
  }

  Future<List<UserDevice>> listDevices() async {
    final json = await _apiClient.getJson('/v1/devices');
    final list = json as List<dynamic>;
    return list
        .map((item) => UserDevice.fromJson(item as Map<String, dynamic>))
        .toList(growable: false);
  }

  Future<bool> revokeDevice(String deviceId) async {
    final json = await _apiClient.deleteJson(
      '/v1/devices/${Uri.encodeComponent(deviceId)}',
    );
    return (json as Map<String, dynamic>)['revoked'] as bool? ?? true;
  }
}
