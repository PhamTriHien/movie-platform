import 'dart:async';
import 'dart:io';

import 'package:in_app_purchase/in_app_purchase.dart';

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
  GooglePlayBillingService({InAppPurchase? inAppPurchase})
      : _iap = inAppPurchase;

  final InAppPurchase? _iap;

  InAppPurchase get _client => _iap ?? InAppPurchase.instance;

  Future<bool> isAvailable() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _client.isAvailable();
    } catch (_) {
      return false;
    }
  }

  Future<GooglePlayPurchaseReceipt> purchaseSubscription(String productId) async {
    if (!Platform.isAndroid) {
      throw StateError('Thanh toán Google Play chỉ khả dụng trên Android.');
    }
    final cleanProductId = productId.trim();
    if (cleanProductId.isEmpty) {
      throw ArgumentError('Gói chưa có mã sản phẩm Google Play.');
    }

    final available = await _client.isAvailable();
    if (!available) {
      throw StateError('Google Play Billing hiện không khả dụng trên thiết bị này.');
    }

    final response = await _client.queryProductDetails({cleanProductId});
    if (response.error != null) {
      throw StateError(response.error!.message);
    }
    final product = response.productDetails
        .cast<ProductDetails?>()
        .firstWhere((item) => item?.id == cleanProductId, orElse: () => null);
    if (product == null) {
      throw StateError(
        'Không tìm thấy gói đăng ký trên Google Play ($cleanProductId).',
      );
    }

    final completer = Completer<GooglePlayPurchaseReceipt>();
    late final StreamSubscription<List<PurchaseDetails>> sub;

    sub = _client.purchaseStream.listen(
      (purchases) {
        for (final purchase in purchases) {
          if (purchase.productID != cleanProductId) continue;
          if (purchase.status == PurchaseStatus.pending) continue;

          if (purchase.status == PurchaseStatus.purchased ||
              purchase.status == PurchaseStatus.restored) {
            final token = purchase.verificationData.serverVerificationData.trim();
            if (token.isEmpty) {
              if (!completer.isCompleted) {
                completer.completeError(
                  StateError('Không nhận được mã xác thực giao dịch Google Play.'),
                );
              }
              return;
            }
            if (!completer.isCompleted) {
              completer.complete(
                GooglePlayPurchaseReceipt(
                  productId: purchase.productID,
                  purchaseToken: token,
                  acknowledge: () async {
                    if (purchase.pendingCompletePurchase) {
                      await _client.completePurchase(purchase);
                    }
                  },
                ),
              );
            }
            return;
          }

          if (purchase.status == PurchaseStatus.canceled) {
            if (!completer.isCompleted) {
              completer.completeError(
                StateError('Giao dịch Google Play đã bị hủy.'),
              );
            }
            return;
          }

          if (purchase.status == PurchaseStatus.error) {
            if (!completer.isCompleted) {
              completer.completeError(
                StateError(
                  purchase.error?.message ?? 'Thanh toán Google Play thất bại.',
                ),
              );
            }
            return;
          }
        }
      },
      onError: (Object error) {
        if (!completer.isCompleted) {
          completer.completeError(error);
        }
      },
    );

    try {
      final started = await _client.buyNonConsumable(
        purchaseParam: PurchaseParam(productDetails: product),
      );
      if (!started && !completer.isCompleted) {
        throw StateError('Không thể khởi tạo giao dịch Google Play.');
      }
      return await completer.future.timeout(
        const Duration(minutes: 3),
        onTimeout: () => throw TimeoutException(
          'Hết thời gian chờ xác nhận thanh toán Google Play.',
        ),
      );
    } finally {
      await sub.cancel();
    }
  }

  Future<void> restorePurchases() async {
    if (!Platform.isAndroid) {
      throw StateError('Khôi phục gói Google Play chỉ khả dụng trên Android.');
    }
    final available = await _client.isAvailable();
    if (!available) {
      throw StateError('Google Play Billing hiện không khả dụng trên thiết bị này.');
    }
    await _client.restorePurchases();
  }

  StreamSubscription<List<PurchaseDetails>>? startPurchaseListener({
    required FutureOr<void> Function(GooglePlayPurchaseReceipt receipt)
        onReceipt,
    void Function(Object error)? onError,
  }) {
    if (!Platform.isAndroid && _iap == null) {
      return null;
    }
    return _client.purchaseStream.listen(
      (purchases) async {
        for (final purchase in purchases) {
          if (purchase.status != PurchaseStatus.purchased &&
              purchase.status != PurchaseStatus.restored) {
            continue;
          }
          final token =
              purchase.verificationData.serverVerificationData.trim();
          if (token.isEmpty) continue;
          try {
            await onReceipt(
              GooglePlayPurchaseReceipt(
                productId: purchase.productID,
                purchaseToken: token,
                acknowledge: () async {
                  if (purchase.pendingCompletePurchase) {
                    await _client.completePurchase(purchase);
                  }
                },
              ),
            );
          } catch (e) {
            onError?.call(e);
          }
        }
      },
      onError: (Object error) => onError?.call(error),
    );
  }
}
