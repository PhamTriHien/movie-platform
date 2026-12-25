import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/services/app_update_service.dart';

void main() {
  group('AppUpdateService.compareSemver', () {
    test('compares major, minor, patch, leading v, and prerelease correctly', () {
      expect(AppUpdateService.compareSemver('1.0.27', '1.0.26'), greaterThan(0));
      expect(AppUpdateService.compareSemver('v1.0.27', '1.0.26'), greaterThan(0));
      expect(AppUpdateService.compareSemver('1.0.26', '1.0.26'), equals(0));
      expect(AppUpdateService.compareSemver('1.0.26+27', '1.0.26'), equals(0));
      expect(AppUpdateService.compareSemver('1.0.25', '1.0.26'), lessThan(0));
      expect(AppUpdateService.compareSemver('1.10.0', '1.2.9'), greaterThan(0));
      expect(AppUpdateService.compareSemver('2.0.0', '1.99.99'), greaterThan(0));
      expect(
        AppUpdateService.compareSemver('1.0.27', '1.0.27-beta.1'),
        greaterThan(0),
      );
      expect(
        AppUpdateService.compareSemver('1.0.27-beta.2', '1.0.27-beta.1'),
        greaterThan(0),
      );
    });
  });

  group('AppUpdateService.checkForUpdate', () {
    test('detects available update from GitHub latest release response', () async {
      Uri? requestedUri;
      String? acceptHeader;
      final mockHttp = MockClient((request) async {
        requestedUri = request.url;
        acceptHeader = request.headers['Accept'];
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'tag_name': 'v1.0.27',
              'name': 'Phiên bản 1.0.27',
              'html_url':
                  'https://github.com/PhamTriHien/movie-platform/releases/tag/v1.0.27',
              'body': 'Cải thiện hiệu năng và sửa lỗi phát video.',
              'published_at': '2026-12-25T08:00:00Z',
            }),
          ),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final service = AppUpdateService(
        httpClient: mockHttp,
        currentVersionProvider: () async => '1.0.26',
      );
      addTearDown(service.dispose);

      final info = await service.checkForUpdate();
      expect(
        requestedUri.toString(),
        'https://api.github.com/repos/PhamTriHien/movie-platform/releases/latest',
      );
      expect(acceptHeader, 'application/vnd.github+json');
      expect(info.currentVersion, '1.0.26');
      expect(info.latestVersion, '1.0.27');
      expect(info.hasUpdate, isTrue);
      expect(
        info.releaseUrl,
        'https://github.com/PhamTriHien/movie-platform/releases/tag/v1.0.27',
      );
      expect(info.releaseName, 'Phiên bản 1.0.27');
      expect(info.releaseNotes, contains('Cải thiện hiệu năng'));
      expect(info.publishedAt, DateTime.utc(2026, 12, 25, 8, 0));
    });

    test('returns hasUpdate=false when already on latest or newer version', () async {
      final mockHttp = MockClient((_) async {
        return http.Response(
          jsonEncode({
            'tag_name': 'v1.0.26',
            'html_url':
                'https://github.com/PhamTriHien/movie-platform/releases/tag/v1.0.26',
          }),
          200,
        );
      });

      final service = AppUpdateService(
        httpClient: mockHttp,
        currentVersionProvider: () async => '1.0.26',
      );
      addTearDown(service.dispose);

      final info = await service.checkForUpdate();
      expect(info.hasUpdate, isFalse);
      expect(info.latestVersion, '1.0.26');
    });

    test('returns hasUpdate=false on 404 and surfaces Vietnamese error on rate limit',
        () async {
      final notFoundService = AppUpdateService(
        httpClient: MockClient((_) async => http.Response('Not Found', 404)),
        currentVersionProvider: () async => '1.0.26',
      );
      addTearDown(notFoundService.dispose);
      final notFoundInfo = await notFoundService.checkForUpdate();
      expect(notFoundInfo.hasUpdate, isFalse);

      final rateLimitedService = AppUpdateService(
        httpClient: MockClient((_) async => http.Response('Rate limited', 403)),
        currentVersionProvider: () async => '1.0.26',
      );
      addTearDown(rateLimitedService.dispose);
      await expectLater(
        rateLimitedService.checkForUpdate(),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('giới hạn'),
          ),
        ),
      );
    });

    test('falls back safely when PackageInfo platform channel is unavailable', () async {
      final service = AppUpdateService(fallbackVersion: '1.0.26');
      addTearDown(service.dispose);
      expect(await service.getCurrentVersion(), '1.0.26');
    });
  });
}
