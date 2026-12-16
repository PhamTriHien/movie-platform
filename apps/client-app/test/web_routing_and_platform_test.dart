import 'package:flutter_test/flutter_test.dart';
import 'package:movie_client_app/core/platform/platform_info.dart';
import 'package:movie_client_app/ui/app_router.dart';

void main() {
  group('Web Vietnamese route aliases & deep link normalization', () {
    test('maps Vietnamese SEO routes to canonical Flutter app routes', () {
      expect(normalizeDeepLinkUri(Uri.parse('/goi-cuoc')), '/plans');
      expect(
        normalizeDeepLinkUri(Uri.parse('/goi-cuoc?status=success')),
        '/plans?status=success',
      );
      expect(normalizeDeepLinkUri(Uri.parse('/doi-thuong')), '/rewards');
      expect(normalizeDeepLinkUri(Uri.parse('/lich-chieu')), '/schedule');
      expect(normalizeDeepLinkUri(Uri.parse('/ho-tro')), '/support');
      expect(normalizeDeepLinkUri(Uri.parse('/tai-khoan')), '/account');
      expect(normalizeDeepLinkUri(Uri.parse('/login')), '/account');
      expect(normalizeDeepLinkUri(Uri.parse('/dang-nhap')), '/account');
      expect(
        normalizeDeepLinkUri(Uri.parse('/auth/callback?code=123')),
        '/account',
      );
      expect(
        normalizeDeepLinkUri(Uri.parse('/?code=123')),
        '/account',
      );
      expect(
        normalizeDeepLinkUri(Uri.parse('/?error=access_denied')),
        '/account',
      );
      expect(
        normalizeDeepLinkUri(Uri.parse('/tim-kiem?q=conan')),
        '/search?q=conan',
      );
      expect(
        normalizeDeepLinkUri(Uri.parse('/phim/yeu-mot-ke-ngoc')),
        '/title/yeu-mot-ke-ngoc',
      );
      expect(
        normalizeDeepLinkUri(
          Uri.parse('/xem/yeu-mot-ke-ngoc-ep-4?episodeId=ep-4'),
        ),
        '/watch/yeu-mot-ke-ngoc-ep-4?episodeId=ep-4',
      );
    });

    test('preserves movieplatform custom scheme routing', () {
      expect(
        normalizeDeepLinkUri(Uri.parse('movieplatform://rewards')),
        '/rewards',
      );
      expect(
        normalizeDeepLinkUri(Uri.parse('movieplatform://auth/callback?code=1')),
        '/account',
      );
    });

    test('returns null for canonical web routes without redirect loops', () {
      expect(normalizeDeepLinkUri(Uri.parse('/')), isNull);
      expect(normalizeDeepLinkUri(Uri.parse('/plans')), isNull);
      expect(normalizeDeepLinkUri(Uri.parse('/rewards')), isNull);
      expect(normalizeDeepLinkUri(Uri.parse('/title/abc')), isNull);
      expect(normalizeDeepLinkUri(Uri.parse('/watch/ep-1')), isNull);
    });
  });

  group('PlatformInfo adapter', () {
    test('exposes consistent runtime flags', () {
      expect(PlatformInfo.isWeb, isFalse);
      expect(PlatformInfo.platformName, isNotEmpty);
      expect(PlatformInfo.defaultApiBaseUrl(), startsWith('http://'));
      expect(PlatformInfo.localFileExistsSync('non-existent-file-xyz.srt'), isFalse);
      expect(PlatformInfo.webOrigin, isNull);
      expect(PlatformInfo.webCurrentUri, isNull);
      expect(PlatformInfo.isEmbeddedBrowser, isFalse);
      expect(PlatformInfo.isWebPopupWindow, isFalse);
      expect(
        PlatformInfo.openWebPopup(Uri.parse('http://localhost/auth')),
        isFalse,
      );
      PlatformInfo.closeWebWindowIfPopup();
      PlatformInfo.replaceWebPath('/account');
      PlatformInfo.navigateWebSameTab(Uri.parse('http://localhost/account'));
      final unsubscribe = PlatformInfo.listenWebStorageChanges((_) {});
      unsubscribe();
    });
  });
}
