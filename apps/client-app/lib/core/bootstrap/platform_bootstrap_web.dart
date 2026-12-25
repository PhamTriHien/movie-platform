import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:go_router/go_router.dart';

void initializePlatformBindings() {
  usePathUrlStrategy();
  GoRouter.optionURLReflectsImperativeAPIs = true;
}

Future<void> detectAndroidTvEnvironment() async {}

Future<bool> ensureLocalApiServerRunning({required String apiBaseUrl}) async =>
    false;

void shutdownOwnedLocalApiServer() {}
