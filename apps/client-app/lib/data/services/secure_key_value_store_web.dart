import 'package:web/web.dart' as web;

import 'secure_key_value_store_interface.dart';

class WebLocalStorageSecureStore implements SecureKeyValueStore {
  static const _prefix = 'movie_platform_kv_';

  @override
  Future<String?> read({required String key}) async {
    try {
      return web.window.localStorage.getItem('$_prefix$key');
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write({required String key, required String? value}) async {
    try {
      if (value == null) {
        web.window.localStorage.removeItem('$_prefix$key');
      } else {
        web.window.localStorage.setItem('$_prefix$key', value);
      }
    } catch (_) {}
  }

  @override
  Future<void> delete({required String key}) async {
    try {
      web.window.localStorage.removeItem('$_prefix$key');
    } catch (_) {}
  }
}

SecureKeyValueStore createPlatformSecureStore() => WebLocalStorageSecureStore();
