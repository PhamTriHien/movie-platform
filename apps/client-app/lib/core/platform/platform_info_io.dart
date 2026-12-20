import 'dart:convert';
import 'dart:io';

abstract final class PlatformInfo {
  static bool _isAndroidTv = false;
  static bool get isAndroidTv => _isAndroidTv;
  static void setAndroidTv(bool value) {
    _isAndroidTv = value;
  }

  static bool get isWeb => false;
  static bool get isAndroid => Platform.isAndroid;
  static bool get isIOS => Platform.isIOS;
  static bool get isWindows => Platform.isWindows;
  static bool get isMacOS => Platform.isMacOS;
  static bool get isLinux => Platform.isLinux;
  static bool get isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;
  static bool get isTouchDevice =>
      (Platform.isAndroid && !_isAndroidTv) || Platform.isIOS;

  static String get platformName {
    if (Platform.isAndroid) return 'android';
    if (Platform.isWindows) return 'windows';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isLinux) return 'linux';
    return 'windows';
  }

  static String get deviceName {
    final host = Platform.localHostname.trim();
    if (host.isNotEmpty) {
      return host;
    }
    return '${Platform.operatingSystem} client';
  }

  static String defaultApiBaseUrl() {
    if (Platform.isAndroid) {
      return 'http://10.0.2.2:4000';
    }
    return 'http://localhost:4000';
  }

  static bool isNetworkSocketError(Object error) => error is SocketException;

  static const int _maxLocalTextBytes = 3 * 1024 * 1024;

  static bool localFileExistsSync(String path) => File(path).existsSync();

  static Future<String?> readLocalFileText(String path) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return null;
    try {
      final file = trimmed.startsWith('file://')
          ? File.fromUri(Uri.parse(trimmed))
          : File(trimmed);
      if (!await file.exists()) return null;
      final size = await file.length();
      if (size > _maxLocalTextBytes) return null;
      final bytes = await file.readAsBytes();
      if (bytes.length > _maxLocalTextBytes) return null;
      String decoded;
      try {
        decoded = utf8.decode(bytes, allowMalformed: false);
      } on FormatException {
        decoded = latin1.decode(bytes);
      }
      return decoded.startsWith('\uFEFF') ? decoded.substring(1) : decoded;
    } catch (_) {
      return null;
    }
  }

  static String? get webOrigin => null;

  static Uri? get webCurrentUri => null;

  static void replaceWebPath(String path) {}

  static void navigateWebSameTab(Uri uri) {}

  static bool get isEmbeddedBrowser => false;

  static bool get isWebPopupWindow => false;

  static bool openWebPopup(Uri uri, {String name = 'movie_oauth_popup'}) =>
      false;

  static void closeWebWindowIfPopup() {}

  static void Function() listenWebStorageChanges(
    void Function(String? key) onChanged,
  ) =>
      () {};

  static Future<T> runWithAuthRefreshLock<T>(
    Future<T> Function() action,
  ) =>
      action();
}
