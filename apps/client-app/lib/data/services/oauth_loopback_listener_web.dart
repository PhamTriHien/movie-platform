class OAuthLoopbackListener {
  OAuthLoopbackListener._();

  static Future<OAuthLoopbackListener> start() => Future.error(
        UnsupportedError('OAuthLoopbackListener is not supported on Web.'),
      );

  Uri get callbackUri => Uri();

  Future<Uri?> waitForCallback({
    Duration timeout = const Duration(minutes: 3),
  }) async =>
      null;

  Future<void> cancel() async {}
}
