import 'dart:async';

class GooglePlayPurchaseReceipt {
  const GooglePlayPurchaseReceipt({
    required this.productId,
    required this.purchaseToken,
    required this.acknowledge,
  });

  final String productId;
  final String purchaseToken;
  final Future<void> Function() acknowledge;
}

class GooglePlayBillingService {
  GooglePlayBillingService({Object? inAppPurchase});

  Future<bool> isAvailable() async => false;

  Future<GooglePlayPurchaseReceipt> purchaseSubscription(String productId) {
    throw StateError('Thanh toán Google Play chỉ khả dụng trên Android.');
  }

  Future<void> restorePurchases() async {}

  StreamSubscription<dynamic>? startPurchaseListener({
    required FutureOr<void> Function(GooglePlayPurchaseReceipt receipt)
        onReceipt,
    void Function(Object error)? onError,
  }) =>
      null;
}
