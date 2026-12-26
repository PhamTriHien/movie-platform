import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/platform/platform_info.dart';
import '../../../core/user_activity_bus.dart';
import '../../../data/repositories/billing_repository.dart';
import '../../../data/repositories/commercial_repository.dart';
import '../../../data/repositories/user_sync_repository.dart';
import '../../../domain/models/billing_models.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../core/user_error_formatter.dart';

class PlansViewModel extends ChangeNotifier {
  PlansViewModel({
    required this._billingRepository,
    required this._authSession,
    this.commercialRepository,
    this.userSyncRepository,
    this.activityBus,
  }) {
    _wasSignedIn = _authSession.isSignedIn;
    _lastSyncVersion = userSyncRepository?.syncVersion ?? 0;
    _lastEntitlementVersion = activityBus?.entitlementVersion ?? 0;
    _authSession.addListener(_onAuthChanged);
    userSyncRepository?.addListener(_onSyncChanged);
    activityBus?.addListener(_onActivityBusChanged);
    _billingRepository.startGooglePlayPurchaseListener();
    _playUpdateSub =
        _billingRepository.googlePlaySubscriptionUpdates.listen((status) {
      if (_disposed) return;
      subscription = status;
      restoreMessage = 'Đã đồng bộ trạng thái gói đăng ký từ Google Play.';
      notifyListeners();
    });
  }

  final BillingRepository _billingRepository;
  final AuthSessionPort _authSession;
  final CommercialRepository? commercialRepository;
  final UserSyncRepository? userSyncRepository;
  final UserActivityBus? activityBus;
  StreamSubscription<SubscriptionStatus>? _playUpdateSub;
  bool _wasSignedIn = false;
  int _lastSyncVersion = 0;
  int _lastEntitlementVersion = 0;
  int _loadEpoch = 0;
  int _voucherEpoch = 0;
  bool _suppressSelfEntitlementReload = false;
  bool _disposed = false;

  void _onActivityBusChanged() {
    if (_disposed) return;
    final bus = activityBus;
    if (bus == null || bus.entitlementVersion == _lastEntitlementVersion) {
      return;
    }
    _lastEntitlementVersion = bus.entitlementVersion;
    if (_suppressSelfEntitlementReload) return;
    load();
  }

  void _onAuthChanged() {
    if (_disposed) return;
    final nowSignedIn = _authSession.isSignedIn;
    if (nowSignedIn != _wasSignedIn) {
      _wasSignedIn = nowSignedIn;
      load();
    }
  }

  void _onSyncChanged() {
    if (_disposed) return;
    final repo = userSyncRepository;
    if (repo == null || repo.syncVersion == _lastSyncVersion) return;
    _lastSyncVersion = repo.syncVersion;
    final bus = activityBus;
    if (bus != null) {
      _lastEntitlementVersion = bus.entitlementVersion;
    }
    load();
  }

  bool isLoading = false;
  bool isCheckingOut = false;
  bool isGooglePlayAvailable = false;
  bool isRestoringPurchases = false;
  bool isValidatingVoucher = false;
  bool isCancelingSubscription = false;
  bool isRedeemingReferral = false;
  String? errorMessage;
  String? restoreMessage;
  String? voucherErrorMessage;
  String? referralErrorMessage;
  String? referralSuccessMessage;
  List<PlanItem> plans = const [];
  SubscriptionStatus? subscription;
  List<PaymentTransactionItem> transactions = const [];
  List<TitleRentalItem> myRentals = const [];
  ReferralSummary? referralSummary;
  VoucherValidationResult? voucherPreview;
  String? voucherPreviewPlanCode;
  PayOsCheckoutResponse? latestCheckout;

  Future<void> load() async {
    final requestEpoch = ++_loadEpoch;
    isLoading = true;
    errorMessage = null;
    notifyListeners();

    commercialRepository?.recordTelemetryEvent(eventType: 'paywall_view');

    try {
      final results = await Future.wait<dynamic>([
        _billingRepository.fetchPlans(),
        _billingRepository.isGooglePlayAvailable(),
      ]);
      if (_disposed || requestEpoch != _loadEpoch) return;
      plans = results[0] as List<PlanItem>;
      isGooglePlayAvailable = results[1] as bool;
      if (_authSession.isSignedIn) {
        await Future.wait([
          _loadSafely(() async {
            final next = await _billingRepository.fetchSubscriptionStatus();
            if (!_disposed && requestEpoch == _loadEpoch) {
              subscription = next;
            }
          }, () {
            if (!_disposed && requestEpoch == _loadEpoch) {
              subscription = null;
            }
          }),
          _loadSafely(() async {
            final next = await _billingRepository.fetchTransactions();
            if (!_disposed && requestEpoch == _loadEpoch) {
              transactions = next;
            }
          }, () {
            if (!_disposed && requestEpoch == _loadEpoch) {
              transactions = const [];
            }
          }),
          _loadSafely(() async {
            final next = await _billingRepository.fetchMyRentals();
            if (!_disposed && requestEpoch == _loadEpoch) {
              myRentals = next;
            }
          }, () {
            if (!_disposed && requestEpoch == _loadEpoch) {
              myRentals = const [];
            }
          }),
          _loadSafely(() async {
            final next = await _billingRepository.fetchReferral();
            if (!_disposed && requestEpoch == _loadEpoch) {
              referralSummary = next;
            }
          }, () {
            if (!_disposed && requestEpoch == _loadEpoch) {
              referralSummary = null;
            }
          }),
        ]);
        if (_disposed || requestEpoch != _loadEpoch) return;
      } else {
        subscription = null;
        transactions = const [];
        myRentals = const [];
        referralSummary = null;
      }
    } catch (e) {
      if (_disposed || requestEpoch != _loadEpoch) return;
      errorMessage = formatUserError(e);
    } finally {
      if (!_disposed && requestEpoch == _loadEpoch) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> _loadSafely(
    Future<void> Function() task,
    VoidCallback onError,
  ) async {
    try {
      await task();
    } catch (_) {
      onError();
    }
  }

  Future<void> validateVoucherForPlan({
    required PlanItem plan,
    required String voucherCode,
  }) async {
    final trimmed = voucherCode.trim();
    if (trimmed.isEmpty) {
      clearVoucher();
      return;
    }

    final requestEpoch = ++_voucherEpoch;
    isValidatingVoucher = true;
    voucherErrorMessage = null;
    notifyListeners();

    try {
      final result = await _billingRepository.validateVoucher(
        planCode: plan.code,
        baseAmountVnd: plan.priceVnd,
        voucherCode: trimmed,
      );
      if (_disposed || requestEpoch != _voucherEpoch) return;
      voucherPreview = result;
      voucherPreviewPlanCode = plan.code;
    } catch (e) {
      if (_disposed || requestEpoch != _voucherEpoch) return;
      voucherPreview = null;
      voucherPreviewPlanCode = null;
      voucherErrorMessage = formatUserError(e);
    } finally {
      if (!_disposed && requestEpoch == _voucherEpoch) {
        isValidatingVoucher = false;
        notifyListeners();
      }
    }
  }

  void clearVoucher() {
    _voucherEpoch += 1;
    isValidatingVoucher = false;
    voucherPreview = null;
    voucherPreviewPlanCode = null;
    voucherErrorMessage = null;
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _notifyEntitlementIfNeeded(int? beforeVersion) {
    final bus = activityBus;
    if (bus == null) return;
    if (bus.entitlementVersion == beforeVersion) {
      bus.notifyEntitlementChanged();
    }
    _lastEntitlementVersion = bus.entitlementVersion;
  }

  Future<String?> cancelSubscription() async {
    isCancelingSubscription = true;
    notifyListeners();

    final beforeVersion = activityBus?.entitlementVersion;
    _suppressSelfEntitlementReload = true;
    try {
      final nextStatus = await _billingRepository.cancelSubscription();
      if (_disposed) return null;
      subscription = nextStatus;
      _notifyEntitlementIfNeeded(beforeVersion);
      return null;
    } catch (e) {
      if (_disposed) return null;
      return formatUserError(e);
    } finally {
      _suppressSelfEntitlementReload = false;
      if (!_disposed) {
        isCancelingSubscription = false;
        notifyListeners();
      }
    }
  }

  Future<bool> redeemReferralCode(String code) async {
    final trimmed = code.trim();
    if (trimmed.isEmpty) {
      referralErrorMessage = 'Vui lòng nhập mã giới thiệu.';
      referralSuccessMessage = null;
      notifyListeners();
      return false;
    }

    isRedeemingReferral = true;
    referralErrorMessage = null;
    referralSuccessMessage = null;
    notifyListeners();

    final beforeVersion = activityBus?.entitlementVersion;
    _suppressSelfEntitlementReload = true;
    try {
      final result = await _billingRepository.redeemReferral(trimmed);
      if (_disposed) return false;
      referralSuccessMessage =
          'Đã nhận thưởng +${result.rewardDays} ngày VIP thành công!';
      await _loadSafely(() async {
        final nextSub = await _billingRepository.fetchSubscriptionStatus();
        if (!_disposed) {
          subscription = nextSub;
        }
      }, () {});
      if (_disposed) return false;
      await _loadSafely(() async {
        final nextRef = await _billingRepository.fetchReferral();
        if (!_disposed) {
          referralSummary = nextRef;
        }
      }, () {});
      if (_disposed) return false;
      _notifyEntitlementIfNeeded(beforeVersion);
      return true;
    } catch (e) {
      if (_disposed) return false;
      referralErrorMessage = formatUserError(e);
      return false;
    } finally {
      _suppressSelfEntitlementReload = false;
      if (!_disposed) {
        isRedeemingReferral = false;
        notifyListeners();
      }
    }
  }

  Future<PayOsOrderStatus?> fetchPayOsOrderStatus(int orderCode) async {
    try {
      return await _billingRepository.fetchPayOsOrderStatus(orderCode);
    } catch (_) {
      return null;
    }
  }

  Future<String?> startPayOsCheckout(
    String planCode, {
    String? voucherCode,
  }) async {
    isCheckingOut = true;
    notifyListeners();

    commercialRepository?.recordTelemetryEvent(
      eventType: 'checkout_start',
      metadata: {'planCode': planCode},
    );

    final effectiveVoucher = voucherCode?.trim().isNotEmpty == true
        ? voucherCode!.trim()
        : (voucherPreviewPlanCode == planCode ? voucherPreview?.code : null);

    final returnBase = PlatformInfo.isWeb
        ? '${PlatformInfo.webOrigin}/plans'
        : 'movieplatform://plans';

    try {
      final checkout = await _billingRepository.createPayOsCheckout(
        planCode: planCode,
        voucherCode: effectiveVoucher,
        returnUrl: '$returnBase?status=success',
        cancelUrl: '$returnBase?status=cancelled',
      );
      if (_disposed) return null;
      latestCheckout = checkout;
      return null;
    } catch (e) {
      if (_disposed) return null;
      return formatUserError(e);
    } finally {
      if (!_disposed) {
        isCheckingOut = false;
        notifyListeners();
      }
    }
  }

  Future<String?> startGooglePlayPurchase(PlanItem plan) async {
    isCheckingOut = true;
    notifyListeners();

    try {
      final nextSub = await _billingRepository.purchaseWithGooglePlay(plan);
      if (_disposed) return null;
      subscription = nextSub;
      try {
        final nextTx = await _billingRepository.fetchTransactions();
        if (!_disposed) {
          transactions = nextTx;
        }
      } catch (_) {}
      return null;
    } catch (e) {
      if (_disposed) return null;
      return formatUserError(e);
    } finally {
      if (!_disposed) {
        isCheckingOut = false;
        notifyListeners();
      }
    }
  }

  Future<String?> restoreGooglePlayPurchases() async {
    isRestoringPurchases = true;
    restoreMessage = null;
    notifyListeners();

    try {
      await _billingRepository.restoreGooglePlayPurchases();
      if (_disposed) return null;
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if (_disposed) return null;
      if (_authSession.isSignedIn) {
        await load();
      }
      if (!_disposed && restoreMessage == null) {
        restoreMessage = 'Đã kiểm tra và đồng bộ gói đã mua trên Google Play.';
      }
      return null;
    } catch (e) {
      if (_disposed) return null;
      return formatUserError(e);
    } finally {
      if (!_disposed) {
        isRestoringPurchases = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _playUpdateSub?.cancel();
    _authSession.removeListener(_onAuthChanged);
    userSyncRepository?.removeListener(_onSyncChanged);
    activityBus?.removeListener(_onActivityBusChanged);
    super.dispose();
  }
}
