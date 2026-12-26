class WebPushSubscriptionData {
  const WebPushSubscriptionData({
    required this.endpoint,
    required this.p256dh,
    required this.auth,
  });

  final String endpoint;
  final String p256dh;
  final String auth;

  Map<String, Object?> toJson() => {
        'endpoint': endpoint,
        'keys': {
          'p256dh': p256dh,
          'auth': auth,
        },
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WebPushSubscriptionData &&
          endpoint == other.endpoint &&
          p256dh == other.p256dh &&
          auth == other.auth;

  @override
  int get hashCode => Object.hash(endpoint, p256dh, auth);
}

class WebPushService {
  const WebPushService();

  bool get isSupported => false;

  Future<String> getPermissionState() async => 'unsupported';

  Future<WebPushSubscriptionData?> getCurrentSubscription() async => null;

  Future<WebPushSubscriptionData?> subscribe(
    String vapidPublicKeyBase64Url,
  ) async =>
      null;

  Future<String?> unsubscribe() async => null;
}
