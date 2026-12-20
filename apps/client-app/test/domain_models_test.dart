import 'package:flutter_test/flutter_test.dart';
import 'package:movie_client_app/domain/models/billing_models.dart';
import 'package:movie_client_app/domain/models/offline_models.dart';
import 'package:movie_client_app/domain/models/playback_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/ui/app_router.dart';

void main() {
  group('OpenAPI Domain Models', () {
    test('parses HomeCatalogResponse matching contracts/openapi.yaml', () {
      final json = {
        'featured': {
          'id': '11111111-1111-1111-1111-111111111111',
          'slug': 'dat-rung-phuong-nam',
          'type': 'movie',
          'title': 'Đất Rừng Phương Nam',
          'originalTitle': null,
          'synopsis': 'Hành trình tìm cha đầy cảm xúc.',
          'releaseYear': 2023,
          'countryCode': 'VN',
          'ageRating': 'T13',
          'posterUrl': 'https://cdn.example.com/poster.jpg',
          'backdropUrl': 'https://cdn.example.com/backdrop.jpg',
          'drmProtected': true,
          'genres': [
            {
              'id': '22222222-2222-2222-2222-222222222222',
              'slug': 'phieu-luu',
              'name': 'Phiêu lưu',
            },
          ],
        },
        'rails': [
          {
            'key': 'trending',
            'title': 'Thịnh hành',
            'items': [
              {
                'id': '33333333-3333-3333-3333-333333333333',
                'slug': 'mai',
                'type': 'movie',
                'title': 'Mai',
                'drmProtected': false,
                'genres': [],
              },
            ],
          },
        ],
        'genres': [
          {
            'id': '22222222-2222-2222-2222-222222222222',
            'slug': 'phieu-luu',
            'name': 'Phiêu lưu',
          },
        ],
      };

      final parsed = HomeCatalogResponse.fromJson(json);

      expect(parsed.featured, isNotNull);
      expect(parsed.featured!.slug, 'dat-rung-phuong-nam');
      expect(parsed.featured!.type, TitleType.movie);
      expect(parsed.featured!.drmProtected, isTrue);
      expect(parsed.rails, hasLength(1));
      expect(parsed.rails.first.items.first.title, 'Mai');
      expect(parsed.genres.single.slug, 'phieu-luu');
    });

    test('parses TitleDetail with seasons and episodes', () {
      final json = {
        'id': '44444444-4444-4444-4444-444444444444',
        'slug': 'series-hanh-dong',
        'type': 'series',
        'title': 'Biệt Đội Săn Đêm',
        'genres': [
          {
            'id': '55555555-5555-5555-5555-555555555555',
            'slug': 'hanh-dong',
            'name': 'Hành động',
          },
        ],
        'seoMeta': {'title': 'Biệt Đội Săn Đêm'},
        'seasons': [
          {
            'id': '66666666-6666-6666-6666-666666666666',
            'seasonNumber': 1,
            'name': 'Mùa 1',
            'episodes': [
              {
                'id': '77777777-7777-7777-7777-777777777777',
                'slug': 'tap-1',
                'seasonNumber': 1,
                'episodeNumber': 1,
                'title': 'Khởi đầu',
                'durationSeconds': 2700,
                'isFreePreview': true,
                'drmProtected': false,
              },
            ],
          },
        ],
        'episodes': [],
      };

      final detail = TitleDetail.fromJson(json);

      expect(detail.type, TitleType.series);
      expect(detail.seasons, hasLength(1));
      expect(detail.allEpisodes, hasLength(1));
      expect(detail.allEpisodes.first.isFreePreview, isTrue);
      expect(detail.allEpisodes.first.durationSeconds, 2700);
    });

    test('parses PlaybackSession with DRM config and subtitles', () {
      final json = {
        'sessionId': '88888888-8888-8888-8888-888888888888',
        'episodeId': '77777777-7777-7777-7777-777777777777',
        'streamType': 'dash',
        'manifestUrl': 'http://localhost:4000/v1/playback/hls-proxy?token=abc',
        'directManifestUrl': 'https://cdn.example.com/manifest.mpd',
        'maxResolution': '2160p',
        'resumePositionSeconds': 125,
        'drm': {
          'scheme': 'widevine',
          'licenseUrl': 'http://localhost:4000/v1/playback/drm/license',
          'drmToken': 'signed-drm-jwt',
        },
        'subtitles': [
          {
            'id': '99999999-9999-9999-9999-999999999999',
            'languageCode': 'vi',
            'label': 'Tiếng Việt',
            'format': 'vtt',
            'url': 'https://cdn.example.com/sub-vi.vtt',
            'isDefault': true,
          },
        ],
        'expiresAt': '2026-12-01T10:00:00.000Z',
      };

      final session = PlaybackSession.fromJson(json);

      expect(session.streamType, 'dash');
      expect(session.maxResolution, '2160p');
      expect(session.resumePositionSeconds, 125);
      expect(session.drm, isNotNull);
      expect(session.drm!.scheme, 'widevine');
      expect(session.drm!.drmToken, 'signed-drm-jwt');
      expect(session.subtitles.single.languageCode, 'vi');
      expect(session.subtitles.single.isDefault, isTrue);
    });

    test('parses PlanItem matching billing schema', () {
      final json = {
        'id': 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
        'code': 'vip-4k',
        'name': 'Gói 4K Gia Đình',
        'description': 'Xem 4K trên 4 thiết bị và tải ngoại tuyến.',
        'priceVnd': 149000,
        'billingCycleDays': 30,
        'maxConcurrentStreams': 4,
        'maxResolution': '2160p',
        'allowOfflineDownload': true,
        'maxOfflineDownloads': 20,
        'googlePlayProductId': 'vip_4k_monthly',
      };

      final plan = PlanItem.fromJson(json);

      expect(plan.code, 'vip-4k');
      expect(plan.priceVnd, 149000);
      expect(plan.allowOfflineDownload, isTrue);
      expect(plan.maxOfflineDownloads, 20);
      expect(plan.googlePlayProductId, 'vip_4k_monthly');
    });

    test('parses PaymentTransactionItem and PayOsOrderStatus', () {
      final tx = PaymentTransactionItem.fromJson({
        'id': 'tx-1',
        'orderCode': 1712345678901,
        'planCode': 'vip-4k',
        'planName': 'Gói 4K Gia Đình',
        'provider': 'payos',
        'amountVnd': 149000,
        'currency': 'VND',
        'status': 'paid',
        'createdAt': '2026-11-20T10:00:00.000Z',
        'paidAt': '2026-11-20T10:01:12.000Z',
      });
      expect(tx.id, 'tx-1');
      expect(tx.orderCode, 1712345678901);
      expect(tx.planCode, 'vip-4k');
      expect(tx.planName, 'Gói 4K Gia Đình');
      expect(tx.amountVnd, 149000);
      expect(tx.status, 'paid');
      expect(tx.paidAt, isNotNull);

      final pending = PayOsOrderStatus.fromJson({
        'orderCode': 1712345678901,
        'status': 'pending',
        'amountVnd': 149000,
      });
      expect(pending.isPaid, isFalse);
      expect(pending.isTerminalFailure, isFalse);

      final paid = PayOsOrderStatus.fromJson({
        'orderCode': 1712345678901,
        'status': 'paid',
        'amountVnd': 149000,
        'paidAt': '2026-11-20T10:01:12.000Z',
      });
      expect(paid.isPaid, isTrue);
      expect(paid.isTerminalFailure, isFalse);

      final cancelled = PayOsOrderStatus.fromJson({
        'orderCode': 1712345678901,
        'status': 'cancelled',
        'amountVnd': 149000,
      });
      expect(cancelled.isTerminalFailure, isTrue);
    });

    test('infers OfflineDownloadItem streamType cleanly when omitted', () {
      final mpd = OfflineDownloadItem.fromJson({
        'id': 'dl-1',
        'episodeId': 'ep-1',
        'deviceId': 'dev-1',
        'drmMode': 'widevine_offline',
        'licenseExpiresAt': '2026-12-01T00:00:00.000Z',
        'status': 'active',
        'manifestUrl': 'https://cdn.example.com/movie/manifest.mpd',
        'createdAt': '2026-11-20T00:00:00.000Z',
      });
      expect(mpd.streamType, 'dash');

      final mp4 = OfflineDownloadItem.fromJson({
        'id': 'dl-2',
        'episodeId': 'ep-2',
        'deviceId': 'dev-1',
        'drmMode': 'desktop_aes256',
        'licenseExpiresAt': '2026-12-01T00:00:00.000Z',
        'status': 'active',
        'manifestUrl': 'https://cdn.example.com/video.mp4?token=abc',
        'createdAt': '2026-11-20T00:00:00.000Z',
      });
      expect(mp4.streamType, 'mp4');

      final hls = OfflineDownloadItem.fromJson({
        'id': 'dl-3',
        'episodeId': 'ep-3',
        'deviceId': 'dev-1',
        'drmMode': 'desktop_aes256',
        'licenseExpiresAt': '2026-12-01T00:00:00.000Z',
        'status': 'active',
        'manifestUrl': 'http://localhost:4000/v1/playback/hls-proxy?token=xyz',
        'createdAt': '2026-11-20T00:00:00.000Z',
      });
      expect(hls.streamType, 'hls');
    });

    test('normalizeDeepLinkUri maps movieplatform:// URIs to router paths', () {
      expect(
        normalizeDeepLinkUri(Uri.parse('movieplatform://title/dao-hai-tac')),
        '/title/dao-hai-tac',
      );
      expect(
        normalizeDeepLinkUri(
          Uri.parse('movieplatform://watch/dao-hai-tac?episodeId=ep-12'),
        ),
        '/watch/dao-hai-tac?episodeId=ep-12',
      );
      expect(
        normalizeDeepLinkUri(Uri.parse('movieplatform:///title/mai')),
        '/title/mai',
      );
      expect(
        normalizeDeepLinkUri(Uri.parse('movieplatform://plans')),
        '/plans',
      );
      expect(
        normalizeDeepLinkUri(Uri.parse('/title/mai')),
        isNull,
      );
    });

    test('TitleRentalItem.displayTitle strips provider prefixes cleanly', () {
      TitleRentalItem make(String slug) => TitleRentalItem(
            id: 'r-1',
            titleSlug: slug,
            amountVnd: 29000,
            rentalHours: 72,
            status: 'active',
          );

      expect(make('nc:dao-hai-tac').displayTitle, 'Dao Hai Tac');
      expect(make('vs:sub~tro-choi-con-muc').displayTitle, 'Tro Choi Con Muc');
      expect(make('ia:night_of_the_living_dead').displayTitle, 'Night Of The Living Dead');
      expect(make('yt_muse_vn:12345').displayTitle, 'Phim đã thuê');
    });
  });
}
