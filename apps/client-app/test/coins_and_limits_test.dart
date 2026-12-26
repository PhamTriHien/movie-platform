import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/data/repositories/catalog_repository.dart';
import 'package:movie_client_app/data/repositories/coin_repository.dart';
import 'package:movie_client_app/data/repositories/offline_repository.dart';
import 'package:movie_client_app/data/repositories/playback_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/coin_models.dart';
import 'package:movie_client_app/domain/models/playback_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/domain/ports/window_control_port.dart';
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/player/app_player_engine.dart';
import 'package:movie_client_app/ui/core/app_theme.dart';
import 'package:movie_client_app/ui/features/rewards/rewards_screen.dart';
import 'package:movie_client_app/ui/features/watch/watch_view_model.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakePlayerEngine implements AppPlayerEngine {
  final _controller = StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  final List<String> qualitySelections = [];

  void emitSnapshot(PlayerSnapshot next) {
    _snapshot = next;
    _controller.add(next);
  }

  @override
  Widget buildVideoView({
    Key? key,
    BoxFit fit = BoxFit.contain,
    SubtitleStyleConfig? subtitleStyle,
  }) =>
      const SizedBox.shrink();

  @override
  PlayerSnapshot get currentSnapshot => _snapshot;

  @override
  Future<void> dispose() async {
    await _controller.close();
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<void> load(PlayerMediaSource source) async {
    emitSnapshot(
      _snapshot.copyWith(
        status: PlayerStatus.playing,
        position: source.initialPosition,
        duration: const Duration(minutes: 25),
        videoQualities: const [
          VideoQualityOption(id: 'auto', label: 'Tự động'),
          VideoQualityOption(id: '2160', label: '2160p', height: 2160),
          VideoQualityOption(id: '1080', label: '1080p', height: 1080),
          VideoQualityOption(id: '720', label: '720p', height: 720),
          VideoQualityOption(id: '480', label: '480p', height: 480),
        ],
        selectedQualityId: 'auto',
      ),
    );
  }

  @override
  Future<void> pause() async {
    emitSnapshot(_snapshot.copyWith(status: PlayerStatus.paused));
  }

  @override
  Future<void> play() async {
    emitSnapshot(_snapshot.copyWith(status: PlayerStatus.playing));
  }

  @override
  Future<void> seekTo(Duration position) async {
    emitSnapshot(_snapshot.copyWith(position: position));
  }

  @override
  Future<void> selectSubtitle(SubtitleTrack? track) async {}

  @override
  Future<void> addExternalSubtitle(SubtitleTrack track) async {}

  @override
  Future<void> setSubtitleStyle(SubtitleStyleConfig style) async {}

  @override
  Future<void> setAudioEnhancement(String mode) async {}

  @override
  Future<void> setAspectRatioPreset(String preset) async {}

  @override
  Future<PlaybackStats?> getPlaybackStats() async => null;

  @override
  Future<void> stepFrame({required bool forward}) async {}

  @override
  Future<void> setPrimary(bool isPrimary) async {}

  @override
  Future<void> setVideoTrackDisabled(bool disabled) async {}

  @override
  Future<void> setEqualizerBands(List<double> gainsDb) async {}

  @override
  Future<Uint8List?> captureFrame() async => null;

  @override
  Future<void> setSubtitleDelay(double delaySeconds) async {}

  @override
  Future<void> selectVideoQuality(String qualityId) async {
    qualitySelections.add(qualityId);
    emitSnapshot(_snapshot.copyWith(selectedQualityId: qualityId));
  }

  @override
  Future<void> selectAudioTrack(String trackId) async {
    emitSnapshot(_snapshot.copyWith(selectedAudioTrackId: trackId));
  }

  @override
  Future<void> setFitMode(VideoFitMode mode) async {}

  @override
  Future<void> setPlaybackSpeed(double speed) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Stream<PlayerSnapshot> get snapshotStream => _controller.stream;
}

class _FakeWindowControl implements WindowControlPort {
  final ValueNotifier<bool> _isInPictureInPicture = ValueNotifier<bool>(false);

  @override
  ValueNotifier<bool> get isInPictureInPicture => _isInPictureInPicture;

  @override
  Stream<String> get mediaCommands => const Stream<String>.empty();

  @override
  Future<bool> enterPictureInPicture({
    double? aspectWidth,
    double? aspectHeight,
    Rect? sourceRect,
    String? title,
    String? subtitle,
  }) async =>
      false;

  @override
  Future<bool> exitPictureInPicture() async => false;

  @override
  Future<bool> startWindowDrag() async => false;

  @override
  Future<bool> setPipPlaybackState({
    required bool isPlaying,
    bool autoEnterEnabled = false,
    double? aspectWidth,
    double? aspectHeight,
    Rect? sourceRect,
    String? title,
    String? subtitle,
  }) async =>
      false;

  @override
  Future<bool> updateMediaMetadata({
    required String title,
    String? subtitle,
    String? artist,
    String? album,
    String? artworkUrl,
    required bool isPlaying,
    bool canGoNext = false,
    bool canGoPrevious = false,
  }) async =>
      false;

  @override
  Future<void> updateMediaPositionState({
    required double durationSeconds,
    required double positionSeconds,
    double playbackRate = 1.0,
  }) async {}

  @override
  Future<void> syncThemeColor(String hex) async {}

  @override
  Future<bool> setMinimizeToTray(bool enabled) async => false;

  @override
  Future<bool> syncWatchNextProgram({
    required String internalProviderId,
    required String title,
    required String intentUri,
    String? description,
    String? posterArtUri,
    int lastPlaybackPositionMillis = 0,
    int durationMillis = 0,
    String watchNextType = 'continue',
    String contentType = 'movie',
    String? episodeTitle,
    int? seasonNumber,
    int? episodeNumber,
    String posterAspectRatio = '16:9',
  }) async =>
      false;

  @override
  Future<bool> attachChildProcessToJob(int pid) async => false;

  @override
  Future<bool> removeWatchNextProgram(String internalProviderId) async => false;

  @override
  Future<bool> shareText({required String text, String? subject}) async =>
      false;

  @override
  Future<bool> saveJsonDocument({
    required String fileName,
    required String content,
  }) async =>
      false;

  @override
  Future<void> setAlwaysOnTop(bool enabled) async {}

  @override
  Future<void> setFullscreen(bool enabled) async {}

  @override
  Future<void> setKeepScreenOn(bool enabled) async {}

  @override
  Future<void> setScreenBrightness(double brightness) async {}
}

class _GuestAuthSession extends ChangeNotifier implements AuthSessionPort {
  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => null;

  @override
  AuthSession? get currentSession => null;

  @override
  String? get currentUserId => null;

  @override
  String getDeviceName() => 'Test-PC';

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-coins-test-1234';

  @override
  String getPlatformName() => 'windows';

  @override
  Future<String?> getValidAccessToken() async => null;

  @override
  Future<void> initialize() async {}

  @override
  bool get isSignedIn => false;

  @override
  bool get pendingPasswordRecovery => false;

  @override
  void clearPendingPasswordRecovery() {}

  @override
  Future<void> reloadFromStorage() async {}

  @override
  Future<void> resendConfirmationEmail(String email) async {}

  @override
  Future<Set<String>> fetchEnabledOAuthProviders({
    bool forceRefresh = false,
  }) async =>
      const {'google'};

  @override
  Future<AuthSession> signInWithPassword({
    required String email,
    required String password,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> signOut() async {}

  @override
  Future<void> deleteAccount() async {}

  @override
  Future<void> sendPasswordResetEmail(String email) async {}

  @override
  Future<void> updatePassword(String newPassword) async {}

  @override
  Future<Uri> startOAuthSignIn(String provider, {String? redirectTo}) =>
      throw UnimplementedError();

  @override
  Future<AuthSession> completeOAuthCallback(Uri callbackUri) =>
      throw UnimplementedError();

  @override
  Future<OAuthSignInResult> signInWithOAuthProvider(
    String provider, {
    Future<bool> Function(Uri uri)? openExternalUrl,
    void Function(Uri authorizeUri)? onAuthorizeUriReady,
  }) async =>
      const OAuthSignInResult(status: OAuthSignInStatus.cancelled);

  @override
  Future<void> cancelPendingOAuth() async {}

  @override
  Future<AuthSession?> signUp({
    required String email,
    required String password,
    String? displayName,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> updateApiBaseUrl(String url) async {}
}

http.Response _json(Object payload, [int status = 200]) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    status,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  sqfliteFfiInit();

  group('PlaybackSession & Coin Models', () {
    test('PlaybackSession.maxAllowedResolutionHeight maps 720p Free vs 2160p Premium', () {
      final freeSession = PlaybackSession.fromJson({
        'sessionId': 's-free',
        'episodeId': 'ep-1',
        'streamType': 'hls',
        'manifestUrl': 'https://cdn.example.com/1.m3u8',
        'directManifestUrl': 'https://cdn.example.com/1.m3u8',
        'maxResolution': '720p',
        'resumePositionSeconds': 0,
        'subtitles': [],
        'expiresAt': '2030-01-01T00:00:00.000Z',
        'entitlement': {
          'planCode': 'free',
          'planName': 'Miễn phí',
          'isPremium': false,
          'hasRental': false,
          'maxResolution': '720p',
          'freeEpisodeLimit': 3,
          'unlockedByCoins': false,
        },
      });
      expect(freeSession.maxAllowedResolutionHeight, 720);
      expect(freeSession.entitlement.isPremium, isFalse);
      expect(freeSession.entitlement.freeEpisodeLimit, 3);

      final premiumSession = PlaybackSession.fromJson({
        'sessionId': 's-vip',
        'episodeId': 'ep-4',
        'streamType': 'hls',
        'manifestUrl': 'https://cdn.example.com/4.m3u8',
        'directManifestUrl': 'https://cdn.example.com/4.m3u8',
        'maxResolution': '2160p',
        'resumePositionSeconds': 0,
        'subtitles': [],
        'expiresAt': '2030-01-01T00:00:00.000Z',
        'entitlement': {
          'planCode': 'premium_yearly',
          'planName': 'Premium Năm',
          'isPremium': true,
          'hasRental': false,
          'maxResolution': '2160p',
          'freeEpisodeLimit': 3,
          'unlockedByCoins': false,
        },
      });
      expect(premiumSession.maxAllowedResolutionHeight, 2160);
      expect(premiumSession.entitlement.isPremium, isTrue);

      final nullEntitlementSession = PlaybackSession.fromJson({
        'sessionId': 's-legacy',
        'episodeId': 'ep-1',
        'streamType': 'hls',
        'manifestUrl': 'https://cdn.example.com/1.m3u8',
        'directManifestUrl': 'https://cdn.example.com/1.m3u8',
        'maxResolution': '1080p',
        'resumePositionSeconds': 0,
        'subtitles': [],
        'expiresAt': '2030-01-01T00:00:00.000Z',
        'entitlement': null,
      });
      expect(nullEntitlementSession.maxAllowedResolutionHeight, 1080);
      expect(nullEntitlementSession.entitlement.planCode, 'free');
    });

    test('ApiException parses code and details on 402 EPISODE_LOCKED', () async {
      final mockClient = MockClient((request) async {
        return _json({
          'statusCode': 402,
          'error': 'Payment Required',
          'message': 'Tập 4 yêu cầu gói Premium hoặc mở khóa bằng 20 Xu',
          'code': 'EPISODE_LOCKED',
          'details': {
            'code': 'EPISODE_LOCKED',
            'episodeId': 'ep-4',
            'episodeNumber': 4,
            'freeEpisodeLimit': 3,
            'requiredCoins': 20,
            'currentBalance': 5,
            'adRewardCoins': 20,
            'adMinWatchSeconds': 10,
          },
        }, 402);
      });

      final client = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: mockClient,
      );

      await expectLater(
        client.postJson('/v1/playback/session', body: {'episodeId': 'ep-4'}),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 402)
              .having((e) => e.code, 'code', 'EPISODE_LOCKED')
              .having((e) => e.details?['requiredCoins'], 'requiredCoins', 20)
              .having((e) => e.details?['currentBalance'], 'currentBalance', 5),
        ),
      );
    });

    test('CoinWalletSummary.fromJson parses backend payload cleanly', () {
      final wallet = CoinWalletSummary.fromJson({
        'balance': 45,
        'lifetimeEarned': 65,
        'lifetimeSpent': 20,
        'streakDays': 3,
        'canCheckInToday': false,
        'nextCheckInReward': 25,
        'dailyAdRewardsUsed': 2,
        'dailyAdRewardLimit': 20,
        'unlockedEpisodeIds': ['ep-4'],
        'policy': {
          'freeEpisodeLimit': 3,
          'freeMaxResolution': '720p',
          'episodeUnlockCostCoins': 20,
          'adRewardCoins': 20,
          'adRewardMinWatchSeconds': 10,
          'dailyAdRewardLimit': 20,
        },
        'recentTransactions': [
          {
            'id': 'tx-1',
            'txType': 'daily_checkin',
            'amount': 20,
            'balanceAfter': 45,
            'description': 'Điểm danh ngày',
            'createdAt': '2026-11-28T05:00:00.000Z',
          },
        ],
      });

      expect(wallet.balance, 45);
      expect(wallet.streakDays, 3);
      expect(wallet.canCheckInToday, isFalse);
      expect(wallet.nextCheckInRewardCoins, 25);
      expect(wallet.remainingAdRewardsToday, 18);
      expect(wallet.unlockedEpisodeIds, ['ep-4']);
      expect(wallet.transactions.single.amount, 20);
      expect(wallet.policy.freeMaxResolution, '720p');
    });
  });

  group('WatchViewModel 402 Unlock Gate & 720p Quality Clamp', () {
    late Directory tempDir;
    late LocalOfflineDb localDb;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('coins_limits_test_');
      localDb = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: p.join(tempDir.path, 'coins_test.db'),
      );
    });

    tearDown(() async {
      await localDb.close();
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    test('clamps quality above 720p for Free session and unlocks ep 4 via coins', () async {
      var ep4Unlocked = false;
      var balance = 30;
      String? seenFingerprintHeader;

      final mockClient = MockClient((request) async {
        final path = request.url.path;
        if (path.startsWith('/v1/coins/')) {
          seenFingerprintHeader = request.headers['x-device-fingerprint'];
        }
        if (path == '/v1/catalog/titles/test-series') {
          return _json({
            'id': 'title-1',
            'slug': 'test-series',
            'type': 'series',
            'title': 'Phim Bộ Miễn Phí',
            'genres': [],
            'seasons': [],
            'episodes': [
              {
                'id': 'ep-1',
                'slug': 'tap-1',
                'episodeNumber': 1,
                'title': 'Tập 1',
                'durationSeconds': 1200,
                'isFreePreview': true,
                'drmProtected': false,
              },
              {
                'id': 'ep-4',
                'slug': 'tap-4',
                'episodeNumber': 4,
                'title': 'Tập 4',
                'durationSeconds': 1200,
                'isFreePreview': false,
                'drmProtected': false,
              },
            ],
          });
        }
        if (path == '/v1/coins/unlocks/test-series') {
          return _json({
            'titleSlug': 'test-series',
            'freeEpisodeLimit': 3,
            'unlockCostCoins': 20,
            'unlockedEpisodeIds': ep4Unlocked ? ['ep-4'] : [],
          });
        }
        if (path == '/v1/coins/wallet') {
          return _json({
            'balance': balance,
            'canCheckInToday': true,
            'nextCheckInReward': 10,
            'recentTransactions': [],
          });
        }
        if (path == '/v1/coins/unlock-episode' && request.method == 'POST') {
          ep4Unlocked = true;
          balance -= 20;
          return _json({
            'unlocked': true,
            'episodeId': 'ep-4',
            'alreadyUnlocked': false,
            'coinsSpent': 20,
            'wallet': {
              'balance': balance,
              'canCheckInToday': true,
              'nextCheckInReward': 10,
              'recentTransactions': [],
            },
          });
        }
        if (path == '/v1/playback/session' && request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final epId = body['episodeId'] as String;
          if (epId == 'ep-4' && !ep4Unlocked) {
            return _json({
              'statusCode': 402,
              'error': 'Payment Required',
              'message': 'Tập 4 yêu cầu gói Premium hoặc mở khóa bằng 20 Xu',
              'code': 'EPISODE_LOCKED',
              'details': {
                'code': 'EPISODE_LOCKED',
                'episodeId': 'ep-4',
                'episodeNumber': 4,
                'freeEpisodeLimit': 3,
                'requiredCoins': 20,
                'currentBalance': balance,
                'adRewardCoins': 20,
                'adMinWatchSeconds': 10,
              },
            }, 402);
          }
          return _json({
            'sessionId': 'sess-$epId',
            'episodeId': epId,
            'streamType': 'hls',
            'manifestUrl': 'https://cdn.example.com/$epId/index.m3u8',
            'directManifestUrl': 'https://cdn.example.com/$epId/index.m3u8',
            'maxResolution': '720p',
            'resumePositionSeconds': 0,
            'subtitles': [],
            'expiresAt': '2030-01-01T00:00:00.000Z',
            'entitlement': {
              'planCode': 'free',
              'planName': 'Miễn phí',
              'isPremium': false,
              'hasRental': false,
              'maxResolution': '720p',
              'freeEpisodeLimit': 3,
              'unlockedByCoins': epId == 'ep-4' && ep4Unlocked,
            },
          });
        }
        if (path.startsWith('/v1/playback/session/') &&
            request.method == 'DELETE') {
          return _json({'ok': true});
        }
        return _json({'message': 'Not found'}, 404);
      });

      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: mockClient,
      );
      final auth = _GuestAuthSession();
      final fakeEngine = _FakePlayerEngine();
      final vm = WatchViewModel(
        slug: 'test-series',
        catalogRepository: CatalogRepository(apiClient: apiClient),
        playbackRepository:
            PlaybackRepository(apiClient: apiClient, authSession: auth),
        offlineRepository: OfflineRepository(
          apiClient: apiClient,
          authSession: auth,
          localDb: localDb,
          desktopVault: DesktopOfflineVault(),
          androidBridge: AndroidMedia3OfflineBridge(),
        ),
        coinRepository: CoinRepository(apiClient: apiClient, authSession: auth),
        authSession: auth,
        windowControl: _FakeWindowControl(),
        playerEngine: fakeEngine,
      );

      await vm.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(seenFingerprintHeader, 'fp-coins-test-1234');
      expect(vm.maxAllowedResolutionHeight, 720);

      // Free tier cannot select 1080p or 2160p -> clamped to 720p.
      final blocked1080 = await vm.selectVideoQuality('1080');
      expect(blocked1080, isFalse);
      expect(vm.selectedQualityId, '720');

      final allowed480 = await vm.selectVideoQuality('480');
      expect(allowed480, isTrue);
      expect(vm.selectedQualityId, '480');

      final allowed720 = await vm.selectVideoQuality('720');
      expect(allowed720, isTrue);
      expect(vm.selectedQualityId, '720');

      // Switching to ep 4 hits 402 EPISODE_LOCKED cleanly without generic errorMessage.
      final ep4 = vm.detail!.allEpisodes[1];
      await vm.switchEpisode(ep4);
      expect(vm.errorMessage, isNull);
      expect(vm.lockedEpisodeDetails, isNotNull);
      expect(vm.lockedEpisodeDetails!.episodeNumber, 4);
      expect(vm.lockedEpisodeDetails!.requiredCoins, 20);
      expect(vm.lockedEpisodeDetails!.currentBalance, 30);

      // Unlocking with coins automatically reloads playback for ep 4.
      final unlockedOk = await vm.unlockCurrentEpisodeWithCoins();
      expect(unlockedOk, isTrue);
      expect(vm.lockedEpisodeDetails, isNull);
      expect(vm.activeSession?.episodeId, 'ep-4');
      expect(vm.activeSession?.entitlement.unlockedByCoins, isTrue);
      expect(vm.coinBalance, 10);

      vm.dispose();
    });
  });

  group('RewardsScreen Widget Test', () {
    testWidgets('renders balance, daily check-in, ad reward, and reward catalog',
        (tester) async {
      final mockClient = MockClient((request) async {
        if (request.url.path == '/v1/coins/wallet') {
          return _json({
            'balance': 120,
            'lifetimeEarned': 120,
            'lifetimeSpent': 0,
            'streakDays': 2,
            'canCheckInToday': true,
            'nextCheckInReward': 15,
            'dailyAdRewardsUsed': 1,
            'dailyAdRewardLimit': 20,
            'policy': {
              'freeEpisodeLimit': 3,
              'freeMaxResolution': '720p',
              'episodeUnlockCostCoins': 20,
              'adRewardCoins': 20,
              'adRewardMinWatchSeconds': 10,
              'dailyAdRewardLimit': 20,
            },
            'recentTransactions': [],
          });
        }
        if (request.url.path == '/v1/coins/rewards') {
          return _json({
            'items': [
              {
                'code': 'vip_1_day',
                'name': '1 ngày Premium',
                'description': 'Mở khóa toàn bộ tập và 4K trong 24 giờ.',
                'rewardType': 'vip_days',
                'costCoins': 100,
                'rewardValue': 1,
                'isActive': true,
              },
              {
                'code': 'voucher_20k',
                'name': 'Mã giảm giá 20.000đ',
                'description': 'Giảm 20.000đ khi nâng cấp gói.',
                'rewardType': 'voucher_fixed',
                'costCoins': 180,
                'rewardValue': 20000,
                'isActive': true,
              },
            ],
            'redemptions': [],
          });
        }
        return _json({'message': 'Not found'}, 404);
      });

      final apiClient = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: mockClient,
      );
      final auth = _GuestAuthSession();
      final coinRepo = CoinRepository(apiClient: apiClient, authSession: auth);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: RewardsScreen(
            coinRepository: coinRepo,
            authSession: auth,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('120 Xu'), findsOneWidget);
      expect(find.text('Điểm danh nhận +15 Xu'), findsOneWidget);
      expect(find.text('Xem quảng cáo nhận +20 Xu'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Mã giảm giá 20.000đ'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('1 ngày Premium'), findsOneWidget);
      expect(find.text('Mã giảm giá 20.000đ'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets(
      'applies OLED/accent theme, avoids <360px overflow with active ad, disables unaffordable redeem, and shows ad start errors',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(340, 800);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        var startAdCount = 0;
        final mockClient = MockClient((request) async {
          if (request.url.path == '/v1/coins/wallet') {
            return _json({
              'balance': 120,
              'lifetimeEarned': 120,
              'lifetimeSpent': 0,
              'streakDays': 2,
              'canCheckInToday': true,
              'nextCheckInReward': 15,
              'dailyAdRewardsUsed': 0,
              'dailyAdRewardLimit': 5,
              'policy': {
                'freeEpisodeLimit': 3,
                'freeMaxResolution': '720p',
                'episodeUnlockCostCoins': 20,
                'adRewardCoins': 20,
                'adRewardMinWatchSeconds': 10,
                'dailyAdRewardLimit': 5,
              },
              'recentTransactions': [],
            });
          }
          if (request.url.path == '/v1/coins/rewards') {
            return _json({
              'items': [
                {
                  'code': 'vip_1_day',
                  'name': '1 ngày Premium',
                  'description': 'Mở khóa toàn bộ tập và 4K trong 24 giờ.',
                  'rewardType': 'vip_days',
                  'costCoins': 100,
                  'rewardValue': 1,
                  'isActive': true,
                },
                {
                  'code': 'voucher_20k',
                  'name': 'Mã giảm giá 20.000đ',
                  'description': 'Giảm 20.000đ khi nâng cấp gói.',
                  'rewardType': 'voucher_fixed',
                  'costCoins': 180,
                  'rewardValue': 20000,
                  'isActive': true,
                },
              ],
              'redemptions': [],
            });
          }
          if (request.url.path == '/v1/coins/ad-reward/start') {
            startAdCount += 1;
            if (startAdCount == 1) {
              return _json({
                'message': 'Tạm hết nguồn quảng cáo lúc này.',
              }, 503);
            }
            return _json({
              'tokenId': 'ad-tok-1',
              'rewardCoins': 20,
              'minWatchSeconds': 10,
              'adSlot': {
                'id': 'slot-1',
                'title': 'Nhà tài trợ đối tác siêu dài để kiểm tra không tràn',
                'mediaUrl': 'https://example.com/ad.mp4',
              },
            });
          }
          return _json({'message': 'Not found'}, 404);
        });

        final apiClient = ApiClient(
          baseUrl: 'http://localhost:4000',
          httpClient: mockClient,
        );
        final auth = _GuestAuthSession();
        final coinRepo = CoinRepository(apiClient: apiClient, authSession: auth);
        final cyanTheme = AppTheme.dark(
          surfaceMode: 'oled',
          accentColorKey: 'cyan',
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: cyanTheme,
            home: RewardsScreen(
              coinRepository: coinRepo,
              authSession: auth,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(tester.takeException(), isNull);

        // Balance text uses active cyan accent instead of hardcoded gold.
        final balanceText = tester.widget<Text>(find.text('120 Xu'));
        expect(balanceText.style?.color, cyanTheme.colorScheme.primary);

        // First ad start fails and surfaces SnackBar instead of swallowing.
        await tester.tap(find.text('Xem quảng cáo (+20 Xu)'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('Tạm hết nguồn quảng cáo lúc này.'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Second ad start succeeds and active countdown fits cleanly at 340px.
        await tester.tap(find.text('Xem quảng cáo (+20 Xu)'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.textContaining('Vui lòng chờ'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Scroll to reward catalog: affordable item enabled, unaffordable disabled.
        await tester.scrollUntilVisible(
          find.text('Mã giảm giá 20.000đ'),
          180,
          scrollable: find.descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final redeemButtons = tester
            .widgetList<FilledButton>(
              find.ancestor(
                of: find.text('Đổi ngay'),
                matching: find.byType(FilledButton),
              ),
            )
            .toList();
        expect(redeemButtons, hasLength(2));
        expect(redeemButtons[0].onPressed, isNotNull);
        expect(redeemButtons[1].onPressed, isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
