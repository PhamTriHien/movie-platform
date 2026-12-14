abstract class DomainApiException implements Exception {
  int get statusCode;
  String get message;
  String? get error;
  String? get code;
  Map<String, dynamic>? get details;

  bool get isUnauthorized => statusCode == 401;
  bool get isPaymentRequired => statusCode == 402;
}
