class PlanItem {
  const PlanItem({
    required this.id,
    required this.code,
    required this.name,
    required this.priceVnd,
    required this.billingCycleDays,
    required this.maxConcurrentStreams,
    required this.maxResolution,
    required this.allowOfflineDownload,
    required this.maxOfflineDownloads,
    this.description,
    this.googlePlayProductId,
  });

  final String id;
  final String code;
  final String name;
  final String? description;
  final int priceVnd;
  final int billingCycleDays;
  final int maxConcurrentStreams;
  final String maxResolution;
  final bool allowOfflineDownload;
  final int maxOfflineDownloads;
  final String? googlePlayProductId;

  factory PlanItem.fromJson(Map<String, dynamic> json) {
    return PlanItem(
      id: json['id'] as String,
      code: json['code'] as String,
      name: json['name'] as String,
      description: json['description'] as String?,
      priceVnd: (json['priceVnd'] as num).toInt(),
      billingCycleDays: (json['billingCycleDays'] as num).toInt(),
      maxConcurrentStreams: (json['maxConcurrentStreams'] as num).toInt(),
      maxResolution: json['maxResolution'] as String,
      allowOfflineDownload: (json['allowOfflineDownload'] as bool?) ?? false,
      maxOfflineDownloads: (json['maxOfflineDownloads'] as num).toInt(),
      googlePlayProductId: json['googlePlayProductId'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'code': code,
        'name': name,
        'description': description,
        'priceVnd': priceVnd,
        'billingCycleDays': billingCycleDays,
        'maxConcurrentStreams': maxConcurrentStreams,
        'maxResolution': maxResolution,
        'allowOfflineDownload': allowOfflineDownload,
        'maxOfflineDownloads': maxOfflineDownloads,
        'googlePlayProductId': googlePlayProductId,
      };
}

class SubscriptionStatus {
  const SubscriptionStatus({
    required this.active,
    required this.plan,
    this.subscriptionId,
    this.provider,
    this.status,
    this.currentPeriodEnd,
  });

  final bool active;
  final String? subscriptionId;
  final String? provider;
  final String? status;
  final DateTime? currentPeriodEnd;
  final PlanItem plan;

  factory SubscriptionStatus.fromJson(Map<String, dynamic> json) {
    return SubscriptionStatus(
      active: (json['active'] as bool?) ?? false,
      subscriptionId: json['subscriptionId'] as String?,
      provider: json['provider'] as String?,
      status: json['status'] as String?,
      currentPeriodEnd: json['currentPeriodEnd'] != null
          ? DateTime.parse(json['currentPeriodEnd'] as String)
          : null,
      plan: PlanItem.fromJson(json['plan'] as Map<String, dynamic>),
    );
  }

  Map<String, dynamic> toJson() => {
        'active': active,
        'subscriptionId': subscriptionId,
        'provider': provider,
        'status': status,
        'currentPeriodEnd': currentPeriodEnd?.toIso8601String(),
        'plan': plan.toJson(),
      };
}

class PayOsCheckoutResponse {
  const PayOsCheckoutResponse({
    required this.transactionId,
    required this.orderCode,
    required this.amountVnd,
    required this.checkoutUrl,
    this.discountVnd = 0,
    this.voucherCode,
    this.qrCode,
  });

  final String transactionId;
  final int orderCode;
  final int amountVnd;
  final int discountVnd;
  final String? voucherCode;
  final String checkoutUrl;
  final String? qrCode;

  factory PayOsCheckoutResponse.fromJson(Map<String, dynamic> json) {
    return PayOsCheckoutResponse(
      transactionId: json['transactionId'] as String,
      orderCode: (json['orderCode'] as num).toInt(),
      amountVnd: (json['amountVnd'] as num).toInt(),
      discountVnd: (json['discountVnd'] as num?)?.toInt() ?? 0,
      voucherCode: json['voucherCode'] as String?,
      checkoutUrl: json['checkoutUrl'] as String,
      qrCode: json['qrCode'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'transactionId': transactionId,
        'orderCode': orderCode,
        'amountVnd': amountVnd,
        'discountVnd': discountVnd,
        if (voucherCode != null) 'voucherCode': voucherCode,
        'checkoutUrl': checkoutUrl,
        'qrCode': qrCode,
      };
}

class VoucherValidationResult {
  const VoucherValidationResult({
    required this.valid,
    required this.code,
    required this.discountType,
    required this.discountValue,
    required this.originalAmountVnd,
    required this.discountVnd,
    required this.finalAmountVnd,
    this.voucherId,
  });

  final bool valid;
  final String? voucherId;
  final String code;
  final String discountType;
  final int discountValue;
  final int originalAmountVnd;
  final int discountVnd;
  final int finalAmountVnd;

  factory VoucherValidationResult.fromJson(Map<String, dynamic> json) {
    return VoucherValidationResult(
      valid: (json['valid'] as bool?) ?? false,
      voucherId: json['voucherId']?.toString(),
      code: json['code']?.toString() ?? '',
      discountType: json['discountType']?.toString() ?? 'percent',
      discountValue: (json['discountValue'] as num?)?.toInt() ?? 0,
      originalAmountVnd: (json['originalAmountVnd'] as num?)?.toInt() ?? 0,
      discountVnd: (json['discountVnd'] as num?)?.toInt() ?? 0,
      finalAmountVnd: (json['finalAmountVnd'] as num?)?.toInt() ?? 0,
    );
  }
}

class VoucherItem {
  const VoucherItem({
    required this.id,
    required this.code,
    required this.discountType,
    required this.discountValue,
    this.minAmountVnd = 0,
    this.maxDiscountVnd,
    this.maxUses,
    this.usedCount = 0,
    this.applicablePlanCodes = const [],
    this.expiresAt,
    this.isActive = true,
    this.createdAt,
  });

  final String id;
  final String code;
  final String discountType;
  final int discountValue;
  final int minAmountVnd;
  final int? maxDiscountVnd;
  final int? maxUses;
  final int usedCount;
  final List<String> applicablePlanCodes;
  final DateTime? expiresAt;
  final bool isActive;
  final DateTime? createdAt;

  factory VoucherItem.fromJson(Map<String, dynamic> json) {
    final rawPlans = (json['applicablePlanCodes'] as List<dynamic>?) ?? const [];
    return VoucherItem(
      id: json['id']?.toString() ?? '',
      code: json['code']?.toString() ?? '',
      discountType: json['discountType']?.toString() ?? 'percent',
      discountValue: (json['discountValue'] as num?)?.toInt() ?? 0,
      minAmountVnd: (json['minAmountVnd'] as num?)?.toInt() ?? 0,
      maxDiscountVnd: (json['maxDiscountVnd'] as num?)?.toInt(),
      maxUses: (json['maxUses'] as num?)?.toInt(),
      usedCount: (json['usedCount'] as num?)?.toInt() ?? 0,
      applicablePlanCodes: rawPlans.map((e) => e.toString()).toList(growable: false),
      expiresAt: json['expiresAt'] != null
          ? DateTime.tryParse(json['expiresAt'].toString())
          : null,
      isActive: (json['isActive'] as bool?) ?? true,
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'].toString())
          : null,
    );
  }
}

class TitleRentalStatus {
  const TitleRentalStatus({
    required this.titleSlug,
    required this.rented,
    this.status,
    this.expiresAt,
    required this.priceVnd,
    required this.rentalHours,
  });

  final String titleSlug;
  final bool rented;
  final String? status;
  final DateTime? expiresAt;
  final int priceVnd;
  final int rentalHours;

  factory TitleRentalStatus.fromJson(Map<String, dynamic> json) {
    return TitleRentalStatus(
      titleSlug: json['titleSlug']?.toString() ?? '',
      rented: (json['rented'] as bool?) ?? false,
      status: json['status']?.toString(),
      expiresAt: json['expiresAt'] != null
          ? DateTime.tryParse(json['expiresAt'].toString())
          : null,
      priceVnd: (json['priceVnd'] as num?)?.toInt() ?? 29000,
      rentalHours: (json['rentalHours'] as num?)?.toInt() ?? 72,
    );
  }
}

class TitleRentalItem {
  const TitleRentalItem({
    required this.id,
    required this.titleSlug,
    this.orderCode,
    required this.amountVnd,
    required this.rentalHours,
    required this.status,
    this.expiresAt,
    this.createdAt,
  });

  final String id;
  final String titleSlug;
  final int? orderCode;
  final int amountVnd;
  final int rentalHours;
  final String status;
  final DateTime? expiresAt;
  final DateTime? createdAt;

  bool get isActiveNow =>
      status.toLowerCase() == 'active' &&
      (expiresAt == null || expiresAt!.isAfter(DateTime.now()));

  String get displayTitle {
    var raw = titleSlug.trim();
    raw = raw.replaceFirst(
      RegExp(r'^[a-z0-9_]+:(?:[a-z0-9_]+~)*', caseSensitive: false),
      '',
    );
    raw = raw.replaceAll(RegExp(r'[-_]+'), ' ').trim();
    if (raw.isEmpty || RegExp(r'^\d+$').hasMatch(raw)) {
      return 'Phim đã thuê';
    }
    return raw
        .split(RegExp(r'\s+'))
        .map((w) => w.isEmpty ? '' : '${w[0].toUpperCase()}${w.substring(1)}')
        .join(' ');
  }

  factory TitleRentalItem.fromJson(Map<String, dynamic> json) {
    return TitleRentalItem(
      id: json['id']?.toString() ?? '',
      titleSlug: json['titleSlug']?.toString() ?? '',
      orderCode: (json['orderCode'] as num?)?.toInt(),
      amountVnd: (json['amountVnd'] as num?)?.toInt() ?? 0,
      rentalHours: (json['rentalHours'] as num?)?.toInt() ?? 72,
      status: json['status']?.toString() ?? 'pending',
      expiresAt: json['expiresAt'] != null
          ? DateTime.tryParse(json['expiresAt'].toString())
          : null,
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'].toString())
          : null,
    );
  }
}

class RentalCheckoutResponse {
  const RentalCheckoutResponse({
    required this.transactionId,
    required this.orderCode,
    required this.amountVnd,
    required this.rentalHours,
    required this.checkoutUrl,
    this.discountVnd = 0,
    this.voucherCode,
    this.qrCode,
  });

  final String transactionId;
  final int orderCode;
  final int amountVnd;
  final int rentalHours;
  final int discountVnd;
  final String? voucherCode;
  final String checkoutUrl;
  final String? qrCode;

  PayOsCheckoutResponse toPayOsCheckout() {
    return PayOsCheckoutResponse(
      transactionId: transactionId,
      orderCode: orderCode,
      amountVnd: amountVnd,
      discountVnd: discountVnd,
      voucherCode: voucherCode,
      checkoutUrl: checkoutUrl,
      qrCode: qrCode,
    );
  }

  factory RentalCheckoutResponse.fromJson(Map<String, dynamic> json) {
    return RentalCheckoutResponse(
      transactionId: json['transactionId']?.toString() ?? '',
      orderCode: (json['orderCode'] as num?)?.toInt() ?? 0,
      amountVnd: (json['amountVnd'] as num?)?.toInt() ?? 0,
      rentalHours: (json['rentalHours'] as num?)?.toInt() ?? 72,
      discountVnd: (json['discountVnd'] as num?)?.toInt() ?? 0,
      voucherCode: json['voucherCode']?.toString(),
      checkoutUrl: json['checkoutUrl']?.toString() ?? '',
      qrCode: json['qrCode']?.toString(),
    );
  }
}

class ReferralSummary {
  const ReferralSummary({
    required this.code,
    required this.rewardDays,
    required this.usesCount,
    this.createdAt,
  });

  final String code;
  final int rewardDays;
  final int usesCount;
  final DateTime? createdAt;

  factory ReferralSummary.fromJson(Map<String, dynamic> json) {
    return ReferralSummary(
      code: json['code']?.toString() ?? '',
      rewardDays: (json['rewardDays'] as num?)?.toInt() ?? 7,
      usesCount: (json['usesCount'] as num?)?.toInt() ?? 0,
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'].toString())
          : null,
    );
  }
}

class ReferralRedeemResult {
  const ReferralRedeemResult({
    required this.redeemed,
    required this.rewardDays,
  });

  final bool redeemed;
  final int rewardDays;

  factory ReferralRedeemResult.fromJson(Map<String, dynamic> json) {
    return ReferralRedeemResult(
      redeemed: (json['redeemed'] as bool?) ?? false,
      rewardDays: (json['rewardDays'] as num?)?.toInt() ?? 7,
    );
  }
}

class PaymentTransactionItem {
  const PaymentTransactionItem({
    required this.id,
    required this.provider,
    required this.amountVnd,
    required this.currency,
    required this.status,
    required this.createdAt,
    this.orderCode,
    this.planCode,
    this.planName,
    this.paidAt,
  });

  final String id;
  final int? orderCode;
  final String? planCode;
  final String? planName;
  final String provider;
  final int amountVnd;
  final String currency;
  final String status;
  final DateTime createdAt;
  final DateTime? paidAt;

  factory PaymentTransactionItem.fromJson(Map<String, dynamic> json) {
    final planRaw = json['plan'];
    final planMap = planRaw is Map<String, dynamic> ? planRaw : null;
    return PaymentTransactionItem(
      id: json['id']?.toString() ?? '',
      orderCode: (json['orderCode'] as num?)?.toInt(),
      planCode: (json['planCode'] as String?) ?? (planMap?['code'] as String?),
      planName: (json['planName'] as String?) ?? (planMap?['name'] as String?),
      provider: (json['provider'] as String?) ?? 'payos',
      amountVnd: (json['amountVnd'] as num?)?.toInt() ?? 0,
      currency: (json['currency'] as String?) ?? 'VND',
      status: (json['status'] as String?) ?? 'pending',
      createdAt: DateTime.parse(json['createdAt'] as String),
      paidAt: json['paidAt'] != null
          ? DateTime.parse(json['paidAt'] as String)
          : null,
    );
  }
}

class PayOsOrderStatus {
  const PayOsOrderStatus({
    required this.orderCode,
    required this.status,
    required this.amountVnd,
    this.paidAt,
  });

  final int orderCode;
  final String status;
  final int amountVnd;
  final DateTime? paidAt;

  bool get isPaid => status.toLowerCase() == 'paid';
  bool get isTerminalFailure {
    final s = status.toLowerCase();
    return s == 'failed' || s == 'cancelled' || s == 'expired';
  }

  factory PayOsOrderStatus.fromJson(Map<String, dynamic> json) {
    return PayOsOrderStatus(
      orderCode: (json['orderCode'] as num).toInt(),
      status: (json['status'] as String?) ?? 'pending',
      amountVnd: (json['amountVnd'] as num?)?.toInt() ?? 0,
      paidAt: json['paidAt'] != null
          ? DateTime.parse(json['paidAt'] as String)
          : null,
    );
  }
}
