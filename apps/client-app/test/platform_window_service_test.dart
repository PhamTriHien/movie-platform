import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/core/connectivity_monitor.dart';
import 'package:movie_client_app/data/repositories/offline_repository.dart';
import 'package:movie_client_app/data/services/api_client.dart';
import 'package:movie_client_app/data/services/local_offline_db.dart';
import 'package:movie_client_app/data/services/platform_window_service_io.dart';
import 'package:movie_client_app/data/services/pwa_install_service.dart';
import 'package:movie_client_app/data/services/web_push_service.dart';
import 'package:movie_client_app/data/services/secure_key_value_store.dart';
import 'package:movie_client_app/domain/models/auth_models.dart';
import 'package:movie_client_app/domain/models/offline_models.dart';
import 'package:movie_client_app/domain/models/title_models.dart';
import 'package:movie_client_app/domain/models/user_collection.dart';
import 'package:movie_client_app/domain/ports/auth_session_port.dart';
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:movie_client_app/player/android_media3_offline_bridge.dart';
import 'package:movie_client_app/ui/core/app_shell.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _PassthroughHttpOverrides extends HttpOverrides {}

class _MemSecureStore implements SecureKeyValueStore {
  final Map<String, String> _values = {};

  @override
  Future<void> delete({required String key}) async => _values.remove(key);

  @override
  Future<String?> read({required String key}) async => _values[key];

  @override
  Future<void> write({required String key, required String? value}) async {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }
}

class _StubAuthSession extends ChangeNotifier implements AuthSessionPort {
  @override
  String get apiBaseUrl => 'http://localhost:4000';

  @override
  String? get currentEmail => 'viewer@example.com';

  @override
  AuthSession? get currentSession => null;

  @override
  String? get currentUserId => 'user-1';

  @override
  bool get isSignedIn => false;

  @override
  bool get pendingPasswordRecovery => false;

  @override
  void clearPendingPasswordRecovery() {}

  @override
  Future<void> initialize() async {}

  @override
  Future<void> reloadFromStorage() async {}

  @override
  Future<String> getOrCreateDeviceFingerprint() async => 'fp-window-test';

  @override
  String getPlatformName() => 'windows';

  @override
  String getDeviceName() => 'Test-PC';

  @override
  Future<String?> getValidAccessToken() async => null;

  @override
  Future<AuthSession> signInWithPassword({
    required String email,
    required String password,
  }) =>
      throw UnimplementedError();

  @override
  Future<AuthSession?> signUp({
    required String email,
    required String password,
    String? displayName,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> resendConfirmationEmail(String email) async {}

  @override
  Future<void> signOut() async {}

  @override
  Future<void> deleteAccount() async {}

  @override
  Future<void> sendPasswordResetEmail(String email) async {}

  @override
  Future<void> updatePassword(String newPassword) async {}

  @override
  Future<Set<String>> fetchEnabledOAuthProviders({
    bool forceRefresh = false,
  }) async =>
      const {};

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
  Future<void> updateApiBaseUrl(String url) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  group('PlatformWindowService (IO)', () {
    const channelName = 'com.movieplatform/window_controls';
    const codec = StandardMethodCodec();
    late List<MethodCall> recordedCalls;
    late PlatformWindowService service;

    setUp(() {
      recordedCalls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel(channelName),
        (call) async {
          recordedCalls.add(call);
          switch (call.method) {
            case 'enterPictureInPicture':
            case 'exitPictureInPicture':
            case 'startWindowDrag':
            case 'setPipPlaybackState':
            case 'updateMediaMetadata':
            case 'updateMediaPositionState':
            case 'syncWatchNextProgram':
            case 'removeWatchNextProgram':
            case 'shareText':
            case 'saveJsonDocument':
            case 'attachChildProcessToJob':
              return true;
            case 'setMinimizeToTray':
              final args = call.arguments as Map<Object?, Object?>?;
              return args?['enabled'] == true;
            default:
              return null;
          }
        },
      );
      service = PlatformWindowService();
    });

    tearDown(() {
      service.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(channelName), null);
    });

    Future<void> emitNativeCallback(String method, Object? arguments) async {
      final bytes = codec.encodeMethodCall(MethodCall(method, arguments));
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(channelName, bytes, (_) {});
    }

    test('forwards PiP, window drag, playback state, and media metadata calls',
        () async {
      final supportsPip = Platform.isAndroid || Platform.isWindows;
      final supportsDesktopWindow =
          Platform.isWindows || Platform.isLinux || Platform.isMacOS;

      expect(await service.enterPictureInPicture(), supportsPip);
      expect(await service.exitPictureInPicture(), supportsPip);
      expect(await service.startWindowDrag(), supportsDesktopWindow);
      expect(
        await service.setPipPlaybackState(
          isPlaying: true,
          autoEnterEnabled: true,
        ),
        supportsPip,
      );
      expect(
        await service.updateMediaMetadata(
          title: 'Phim Hành Động',
          subtitle: 'Tập 2',
          artworkUrl: 'https://cdn.example.com/poster.jpg',
          isPlaying: true,
          canGoNext: true,
          canGoPrevious: false,
        ),
        isTrue,
      );
      await service.setAlwaysOnTop(true);
      await service.setFullscreen(true);
      await service.setKeepScreenOn(true);

      final expectedMethods = <String>[
        if (supportsPip) 'enterPictureInPicture',
        if (supportsPip) 'exitPictureInPicture',
        if (supportsDesktopWindow) 'startWindowDrag',
        if (supportsPip) 'setPipPlaybackState',
        'updateMediaMetadata',
        if (supportsDesktopWindow) 'setAlwaysOnTop',
        if (supportsDesktopWindow) 'setFullscreen',
        if (supportsPip) 'setKeepScreenOn',
      ];
      expect(
        recordedCalls.map((c) => c.method).toList(),
        expectedMethods,
      );

      if (supportsPip) {
        final pipStateCall = recordedCalls
            .firstWhere((c) => c.method == 'setPipPlaybackState');
        final pipStateArgs = pipStateCall.arguments as Map<Object?, Object?>;
        expect(pipStateArgs['isPlaying'], isTrue);
        expect(pipStateArgs['autoEnterEnabled'], isTrue);
      }

      final metaCall = recordedCalls
          .firstWhere((c) => c.method == 'updateMediaMetadata');
      final metaArgs = metaCall.arguments as Map<Object?, Object?>;
      expect(metaArgs['title'], 'Phim Hành Động');
      expect(metaArgs['subtitle'], 'Tập 2');
      expect(metaArgs['artworkUrl'], 'https://cdn.example.com/poster.jpg');
      expect(metaArgs['isPlaying'], isTrue);
      expect(metaArgs['canGoNext'], isTrue);
      expect(metaArgs['canGoPrevious'], isFalse);
    });

    test('updates isInPictureInPicture and streams mediaCommands from native callbacks',
        () async {
      final pipTransitions = <bool>[];
      void onPipChanged() =>
          pipTransitions.add(service.isInPictureInPicture.value);
      service.isInPictureInPicture.addListener(onPipChanged);

      final receivedCommands = <String>[];
      final sub = service.mediaCommands.listen(receivedCommands.add);
      addTearDown(() async {
        service.isInPictureInPicture.removeListener(onPipChanged);
        await sub.cancel();
      });

      expect(service.isInPictureInPicture.value, isFalse);

      await emitNativeCallback('onPictureInPictureModeChanged', true);
      expect(service.isInPictureInPicture.value, isTrue);

      await emitNativeCallback('onMediaCommand', 'togglePlayPause');
      await emitNativeCallback('onMediaCommand', 'seekForward');
      await emitNativeCallback('onMediaCommand', 'next');
      await emitNativeCallback('onMediaCommand', 'seek:125');

      await emitNativeCallback('onPictureInPictureModeChanged', false);
      expect(service.isInPictureInPicture.value, isFalse);
      await Future<void>.delayed(Duration.zero);

      expect(pipTransitions, [true, false]);
      expect(receivedCommands, [
        'togglePlayPause',
        'seekForward',
        'next',
        'seek:125',
      ]);
    });

    test(
      'forwards optional PiP geometry/title, artist/album metadata, and handles web-only no-ops safely',
      () async {
        final supportsPip = Platform.isAndroid || Platform.isWindows;
        expect(
          await service.enterPictureInPicture(
            aspectWidth: 16,
            aspectHeight: 9,
            sourceRect: const Rect.fromLTRB(10, 20, 650, 380),
            title: 'Siêu Phẩm',
            subtitle: 'Tập 5',
          ),
          supportsPip,
        );
        expect(
          await service.setPipPlaybackState(
            isPlaying: true,
            autoEnterEnabled: true,
            aspectWidth: 16,
            aspectHeight: 9,
            sourceRect: const Rect.fromLTRB(0, 0, 1280, 720),
            title: 'Siêu Phẩm',
            subtitle: 'Tập 5',
          ),
          supportsPip,
        );
        expect(
          await service.updateMediaMetadata(
            title: 'Siêu Phẩm',
            subtitle: 'Tập 5',
            artist: 'Đạo diễn A',
            album: 'Mùa 1',
            artworkUrl: 'https://cdn.example.com/art.jpg',
            isPlaying: true,
            canGoNext: true,
            canGoPrevious: true,
          ),
          isTrue,
        );
        await service.updateMediaPositionState(
          durationSeconds: 1800,
          positionSeconds: 420,
          playbackRate: 1.25,
        );
        await service.syncThemeColor('#0A0A0A');

        if (supportsPip) {
          final enterCall = recordedCalls
              .firstWhere((c) => c.method == 'enterPictureInPicture');
          final enterArgs = enterCall.arguments as Map<Object?, Object?>;
          expect(enterArgs['aspectWidth'], 16.0);
          expect(enterArgs['aspectHeight'], 9.0);
          expect(enterArgs['sourceRect'], {
            'left': 10,
            'top': 20,
            'right': 650,
            'bottom': 380,
          });
          expect(enterArgs['title'], 'Siêu Phẩm');
          expect(enterArgs['subtitle'], 'Tập 5');
        }

        final metaCall = recordedCalls
            .firstWhere((c) => c.method == 'updateMediaMetadata');
        final metaArgs = metaCall.arguments as Map<Object?, Object?>;
        expect(metaArgs['artist'], 'Đạo diễn A');
        expect(metaArgs['album'], 'Mùa 1');
      },
    );

    test(
      'forwards Windows SMTC2 timeline and system tray calls and guards non-Windows',
      () async {
        final winService = PlatformWindowService(
          isWindowsOverride: true,
          isAndroidOverride: false,
        );
        addTearDown(winService.dispose);

        await winService.updateMediaPositionState(
          durationSeconds: 1800,
          positionSeconds: 420,
          playbackRate: 1.25,
        );
        await winService.updateMediaPositionState(
          durationSeconds: 120,
          positionSeconds: 999,
          playbackRate: 0.0,
        );
        await winService.updateMediaPositionState(
          durationSeconds: 0,
          positionSeconds: 10,
          playbackRate: 0.0,
        );
        expect(await winService.setMinimizeToTray(true), isTrue);
        expect(await winService.setMinimizeToTray(false), isFalse);

        final posCalls = recordedCalls
            .where((c) => c.method == 'updateMediaPositionState')
            .toList();
        expect(posCalls, hasLength(3));
        expect(posCalls[0].arguments, {
          'durationSeconds': 1800.0,
          'positionSeconds': 420.0,
          'playbackRate': 1.25,
        });
        expect(posCalls[1].arguments, {
          'durationSeconds': 120.0,
          'positionSeconds': 120.0,
          'playbackRate': 0.0,
        });
        expect(posCalls[2].arguments, {
          'durationSeconds': 0.0,
          'positionSeconds': 0.0,
          'playbackRate': 0.0,
        });

        final trayCalls = recordedCalls
            .where((c) => c.method == 'setMinimizeToTray')
            .toList();
        expect(trayCalls, hasLength(2));
        expect(trayCalls[0].arguments, {'enabled': true});
        expect(trayCalls[1].arguments, {'enabled': false});

        recordedCalls.clear();
        final nonWinService = PlatformWindowService(
          isWindowsOverride: false,
          isAndroidOverride: false,
        );
        addTearDown(nonWinService.dispose);
        await nonWinService.updateMediaPositionState(
          durationSeconds: 600,
          positionSeconds: 30,
        );
        expect(await nonWinService.setMinimizeToTray(true), isFalse);
        expect(recordedCalls, isEmpty);
      },
    );

    test(
      'forwards Android Watch Next, Share Sheet, and SAF JSON document calls and guards non-Android',
      () async {
        final androidService = PlatformWindowService(
          isWindowsOverride: false,
          isAndroidOverride: true,
        );
        addTearDown(androidService.dispose);

        expect(
          await androidService.syncWatchNextProgram(
            internalProviderId: 'movie-123',
            title: 'Hành Trình Phương Đông',
            intentUri: 'movieplatform://watch/hanh-trinh-phuong-dong',
            description: 'Tập mới nhất',
            posterArtUri: 'https://cdn.example.com/poster-16x9.jpg',
            lastPlaybackPositionMillis: 125000,
            durationMillis: 2700000,
            watchNextType: 'continue',
            contentType: 'episode',
            episodeTitle: 'Tập 4',
            seasonNumber: 1,
            episodeNumber: 4,
          ),
          isTrue,
        );
        expect(
          await androidService.syncWatchNextProgram(
            internalProviderId: '   ',
            title: 'Invalid',
            intentUri: 'movieplatform://watch/invalid',
          ),
          isFalse,
        );
        expect(
          await androidService.removeWatchNextProgram('movie-123'),
          isTrue,
        );
        expect(await androidService.removeWatchNextProgram('  '), isFalse);
        expect(
          await androidService.shareText(
            text: 'https://movie.example.com/watch/phim-hay',
            subject: 'Chia sẻ phim',
          ),
          isTrue,
        );
        expect(await androidService.shareText(text: '   '), isFalse);
        expect(
          await androidService.saveJsonDocument(
            fileName: 'backup-2026.json',
            content: '{"bookmarks":["phim-hay"]}',
          ),
          isTrue,
        );

        final syncCall = recordedCalls
            .firstWhere((c) => c.method == 'syncWatchNextProgram');
        expect(syncCall.arguments, {
          'internalProviderId': 'movie-123',
          'title': 'Hành Trình Phương Đông',
          'intentUri': 'movieplatform://watch/hanh-trinh-phuong-dong',
          'description': 'Tập mới nhất',
          'posterArtUri': 'https://cdn.example.com/poster-16x9.jpg',
          'lastPlaybackPositionMillis': 125000,
          'durationMillis': 2700000,
          'watchNextType': 'continue',
          'contentType': 'episode',
          'episodeTitle': 'Tập 4',
          'seasonNumber': 1,
          'episodeNumber': 4,
          'posterAspectRatio': '16:9',
        });

        final removeCall = recordedCalls
            .firstWhere((c) => c.method == 'removeWatchNextProgram');
        expect(removeCall.arguments, {'internalProviderId': 'movie-123'});

        final shareCall = recordedCalls
            .firstWhere((c) => c.method == 'shareText');
        expect(shareCall.arguments, {
          'text': 'https://movie.example.com/watch/phim-hay',
          'subject': 'Chia sẻ phim',
        });

        final saveCall = recordedCalls
            .firstWhere((c) => c.method == 'saveJsonDocument');
        expect(saveCall.arguments, {
          'fileName': 'backup-2026.json',
          'content': '{"bookmarks":["phim-hay"]}',
        });

        recordedCalls.clear();
        final nonAndroidService = PlatformWindowService(
          isWindowsOverride: true,
          isAndroidOverride: false,
        );
        addTearDown(nonAndroidService.dispose);
        expect(
          await nonAndroidService.syncWatchNextProgram(
            internalProviderId: 'movie-123',
            title: 'Test',
            intentUri: 'movieplatform://watch/test',
          ),
          isFalse,
        );
        expect(
          await nonAndroidService.removeWatchNextProgram('movie-123'),
          isFalse,
        );
        expect(await nonAndroidService.shareText(text: 'hello'), isFalse);
        expect(
          await nonAndroidService.saveJsonDocument(
            fileName: 'a.json',
            content: '{}',
          ),
          isFalse,
        );
        expect(recordedCalls, isEmpty);
      },
    );

    test(
      'handles MissingPluginException and PlatformException safely on new bridge methods',
      () async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel(channelName),
          (call) async {
            if (call.method == 'setMinimizeToTray' ||
                call.method == 'shareText') {
              throw MissingPluginException('missing');
            }
            throw PlatformException(code: 'NATIVE_ERROR');
          },
        );

        final allPlatformsService = PlatformWindowService(
          isWindowsOverride: true,
          isAndroidOverride: true,
        );
        addTearDown(allPlatformsService.dispose);

        await allPlatformsService.updateMediaPositionState(
          durationSeconds: 300,
          positionSeconds: 60,
        );
        expect(await allPlatformsService.setMinimizeToTray(true), isFalse);
        expect(
          await allPlatformsService.syncWatchNextProgram(
            internalProviderId: 'id-1',
            title: 'Title',
            intentUri: 'movieplatform://watch/title',
          ),
          isFalse,
        );
        expect(
          await allPlatformsService.removeWatchNextProgram('id-1'),
          isFalse,
        );
        expect(await allPlatformsService.shareText(text: 'hi'), isFalse);
        expect(
          await allPlatformsService.saveJsonDocument(
            fileName: 'x.json',
            content: '{}',
          ),
          isFalse,
        );
        expect(
          await allPlatformsService.attachChildProcessToJob(4242),
          isFalse,
        );
      },
    );

    test(
      'sends -1.0 for Android brightness reset instead of clamping to 0.0',
      () async {
        final androidService = PlatformWindowService(
          registerCallbackHandler: false,
          isWindowsOverride: false,
          isAndroidOverride: true,
        );
        addTearDown(androidService.dispose);

        await androidService.setScreenBrightness(-1.0);
        await androidService.setScreenBrightness(-0.25);
        await androidService.setScreenBrightness(0.0);
        await androidService.setScreenBrightness(0.65);
        await androidService.setScreenBrightness(1.8);
        await androidService.setScreenBrightness(double.nan);

        final brightnessCalls = recordedCalls
            .where((c) => c.method == 'setScreenBrightness')
            .toList();
        expect(brightnessCalls, hasLength(5));
        expect(brightnessCalls[0].arguments, {'brightness': -1.0});
        expect(brightnessCalls[1].arguments, {'brightness': -1.0});
        expect(brightnessCalls[2].arguments, {'brightness': 0.0});
        expect(brightnessCalls[3].arguments, {'brightness': 0.65});
        expect(brightnessCalls[4].arguments, {'brightness': 1.0});

        recordedCalls.clear();
        final nonAndroidService = PlatformWindowService(
          registerCallbackHandler: false,
          isWindowsOverride: true,
          isAndroidOverride: false,
        );
        addTearDown(nonAndroidService.dispose);
        await nonAndroidService.setScreenBrightness(-1.0);
        expect(recordedCalls, isEmpty);
      },
    );

    test(
      'registerCallbackHandler: false does not hijack or clear active channel handler',
      () async {
        final liveCommands = <String>[];
        final liveSub = service.mediaCommands.listen(liveCommands.add);
        addTearDown(liveSub.cancel);

        final transient = PlatformWindowService(
          registerCallbackHandler: false,
          isWindowsOverride: true,
          isAndroidOverride: true,
        );
        final transientCommands = <String>[];
        final transientSub = transient.mediaCommands.listen(
          transientCommands.add,
        );
        addTearDown(transientSub.cancel);

        expect(await transient.shareText(text: 'https://example.com'), isTrue);
        expect(await transient.attachChildProcessToJob(9001), isTrue);

        await emitNativeCallback('onPictureInPictureModeChanged', true);
        await emitNativeCallback('onMediaCommand', 'play');
        await Future<void>.delayed(Duration.zero);

        expect(service.isInPictureInPicture.value, isTrue);
        expect(transient.isInPictureInPicture.value, isFalse);
        expect(liveCommands, ['play']);
        expect(transientCommands, isEmpty);

        transient.dispose();

        await emitNativeCallback('onPictureInPictureModeChanged', false);
        await emitNativeCallback('onMediaCommand', 'pause');
        await Future<void>.delayed(Duration.zero);

        expect(service.isInPictureInPicture.value, isFalse);
        expect(liveCommands, ['play', 'pause']);
      },
    );

    test(
      'forwards custom posterAspectRatio on syncWatchNextProgram and attaches Windows child PIDs to job object',
      () async {
        final androidService = PlatformWindowService(
          registerCallbackHandler: false,
          isWindowsOverride: false,
          isAndroidOverride: true,
        );
        addTearDown(androidService.dispose);

        expect(
          await androidService.syncWatchNextProgram(
            internalProviderId: 'movie-poster-2x3',
            title: 'Phim Điện Ảnh',
            intentUri: 'movieplatform://watch/phim-dien-anh',
            posterArtUri: 'https://cdn.example.com/poster-2x3.jpg',
            posterAspectRatio: '2:3',
          ),
          isTrue,
        );
        expect(
          await androidService.syncWatchNextProgram(
            internalProviderId: 'movie-poster-blank',
            title: 'Phim Mặc Định',
            intentUri: 'movieplatform://watch/phim-mac-dinh',
            posterAspectRatio: '   ',
          ),
          isTrue,
        );

        final syncCalls = recordedCalls
            .where((c) => c.method == 'syncWatchNextProgram')
            .toList();
        expect(syncCalls, hasLength(2));
        expect(
          (syncCalls[0].arguments as Map<Object?, Object?>)['posterAspectRatio'],
          '2:3',
        );
        expect(
          (syncCalls[1].arguments as Map<Object?, Object?>)['posterAspectRatio'],
          '16:9',
        );

        recordedCalls.clear();
        final winService = PlatformWindowService(
          registerCallbackHandler: false,
          isWindowsOverride: true,
          isAndroidOverride: false,
        );
        addTearDown(winService.dispose);

        expect(await winService.attachChildProcessToJob(4242), isTrue);
        expect(await winService.attachChildProcessToJob(0), isFalse);
        expect(await winService.attachChildProcessToJob(-5), isFalse);
        expect(await androidService.attachChildProcessToJob(4242), isFalse);

        final jobCalls = recordedCalls
            .where((c) => c.method == 'attachChildProcessToJob')
            .toList();
        expect(jobCalls, hasLength(1));
        expect(jobCalls.single.arguments, {'pid': 4242});
      },
    );

    test(
      'applies isWindowsOverride and isAndroidOverride consistently across all platform-guarded methods',
      () async {
        final androidOnly = PlatformWindowService(
          registerCallbackHandler: false,
          isWindowsOverride: false,
          isAndroidOverride: true,
        );
        addTearDown(androidOnly.dispose);

        await androidOnly.setAlwaysOnTop(true);
        await androidOnly.setFullscreen(true);
        expect(await androidOnly.startWindowDrag(), isFalse);
        await androidOnly.updateMediaPositionState(
          durationSeconds: 120,
          positionSeconds: 30,
        );
        expect(await androidOnly.setMinimizeToTray(true), isFalse);
        expect(await androidOnly.attachChildProcessToJob(1234), isFalse);
        expect(recordedCalls, isEmpty);

        expect(await androidOnly.enterPictureInPicture(), isTrue);
        expect(await androidOnly.exitPictureInPicture(), isTrue);
        expect(
          await androidOnly.setPipPlaybackState(isPlaying: true),
          isTrue,
        );
        expect(
          await androidOnly.updateMediaMetadata(
            title: 'Android Film',
            isPlaying: true,
          ),
          isTrue,
        );
        await androidOnly.setScreenBrightness(0.5);
        await androidOnly.setKeepScreenOn(true);

        expect(
          recordedCalls.map((c) => c.method).toList(),
          [
            'enterPictureInPicture',
            'exitPictureInPicture',
            'setPipPlaybackState',
            'updateMediaMetadata',
            'setScreenBrightness',
            'setKeepScreenOn',
          ],
        );

        recordedCalls.clear();
        final windowsOnly = PlatformWindowService(
          registerCallbackHandler: false,
          isWindowsOverride: true,
          isAndroidOverride: false,
        );
        addTearDown(windowsOnly.dispose);

        await windowsOnly.setScreenBrightness(0.5);
        expect(recordedCalls, isEmpty);

        await windowsOnly.setAlwaysOnTop(true);
        await windowsOnly.setFullscreen(true);
        expect(await windowsOnly.startWindowDrag(), isTrue);
        expect(await windowsOnly.enterPictureInPicture(), isTrue);
        expect(await windowsOnly.exitPictureInPicture(), isTrue);
        expect(
          await windowsOnly.setPipPlaybackState(isPlaying: true),
          isTrue,
        );
        expect(
          await windowsOnly.updateMediaMetadata(
            title: 'Windows Film',
            isPlaying: true,
          ),
          isTrue,
        );
        await windowsOnly.setKeepScreenOn(true);
        expect(await windowsOnly.attachChildProcessToJob(777), isTrue);

        expect(
          recordedCalls.map((c) => c.method).toList(),
          [
            'setAlwaysOnTop',
            'setFullscreen',
            'startWindowDrag',
            'enterPictureInPicture',
            'exitPictureInPicture',
            'setPipPlaybackState',
            'updateMediaMetadata',
            'setKeepScreenOn',
            'attachChildProcessToJob',
          ],
        );
      },
    );

    test('WebPushService IO fallback and WebPushSubscriptionData value semantics',
        () async {
      const pushService = WebPushService();
      expect(pushService.isSupported, isFalse);
      expect(await pushService.getPermissionState(), 'unsupported');
      expect(await pushService.getCurrentSubscription(), isNull);
      expect(await pushService.subscribe('dGVzdA'), isNull);
      expect(await pushService.unsubscribe(), isNull);

      const subA = WebPushSubscriptionData(
        endpoint: 'https://push.example.com/sub/1',
        p256dh: 'p256dh-key',
        auth: 'auth-key',
      );
      const subB = WebPushSubscriptionData(
        endpoint: 'https://push.example.com/sub/1',
        p256dh: 'p256dh-key',
        auth: 'auth-key',
      );
      expect(subA, equals(subB));
      expect(subA.hashCode, equals(subB.hashCode));
      expect(subA.toJson(), {
        'endpoint': 'https://push.example.com/sub/1',
        'keys': {
          'p256dh': 'p256dh-key',
          'auth': 'auth-key',
        },
      });
    });
  });

  group('PwaInstallService update hooks & OfflineDownloadStatus', () {
    test(
      'exposes updateAvailableListenable and applyAppUpdate on IO and overrides',
      () {
        final defaultPwa = PwaInstallService();
        addTearDown(defaultPwa.dispose);
        expect(defaultPwa.updateAvailableListenable.value, isFalse);
        expect(defaultPwa.applyAppUpdate(), isFalse);

        final updateNotifier = ValueNotifier<bool>(true);
        var applied = false;
        final overridePwa = PwaInstallService(
          updateAvailableOverride: updateNotifier,
          applyAppUpdateOverride: () {
            applied = true;
            updateNotifier.value = false;
            return true;
          },
        );
        addTearDown(() {
          overridePwa.dispose();
          updateNotifier.dispose();
        });
        expect(overridePwa.updateAvailableListenable.value, isTrue);
        expect(overridePwa.applyAppUpdate(), isTrue);
        expect(applied, isTrue);
        expect(overridePwa.updateAvailableListenable.value, isFalse);
      },
    );

    test(
      'OfflineDownloadStatus parses downloading/failed and gates LocalOfflineRecord.isPlayable',
      () {
        expect(
          OfflineDownloadStatus.fromString('downloading'),
          OfflineDownloadStatus.downloading,
        );
        expect(
          OfflineDownloadStatus.fromString('failed'),
          OfflineDownloadStatus.failed,
        );
        final futureExpiry = DateTime.now().toUtc().add(const Duration(days: 5));
        final base = LocalOfflineRecord(
          id: 'dl-check',
          episodeId: 'ep-check',
          titleSlug: 'phim',
          titleName: 'Phim',
          episodeTitle: 'Tập 1',
          localManifestPath: '/tmp/playlist.m3u8',
          drmMode: OfflineDrmMode.widevineOffline,
          licenseExpiresAt: futureExpiry,
          status: OfflineDownloadStatus.downloading,
          progressPercent: 0,
          createdAt: DateTime.utc(2026, 1, 1),
        );
        expect(base.isPlayable, isFalse);
        expect(
          base.copyWith(status: OfflineDownloadStatus.failed).isPlayable,
          isFalse,
        );
        expect(
          base
              .copyWith(status: OfflineDownloadStatus.active, progressPercent: 50)
              .isPlayable,
          isFalse,
        );
        expect(
          base
              .copyWith(
                status: OfflineDownloadStatus.active,
                progressPercent: 100,
              )
              .isPlayable,
          isTrue,
        );
      },
    );
  });

  group('ConnectivityMonitor & AppShell offline banner', () {
    test('reports offline/online and probes /v1/health on demand', () async {
      var failProbe = true;
      final mockClient = MockClient((request) async {
        expect(request.url.toString(), 'http://localhost:4000/v1/health');
        if (failProbe) {
          throw const SocketException('Network unreachable');
        }
        return http.Response('{"ok":true}', 200);
      });

      final monitor = ConnectivityMonitor(
        apiBaseUrlProvider: () => 'http://localhost:4000/',
        httpClient: mockClient,
      );
      addTearDown(monitor.dispose);

      expect(monitor.isOffline.value, isFalse);
      expect(await monitor.checkReachability(), isFalse);
      expect(monitor.isOffline.value, isTrue);

      failProbe = false;
      expect(await monitor.checkReachability(), isTrue);
      expect(monitor.isOffline.value, isFalse);

      monitor.reportNetworkOffline();
      expect(monitor.isOffline.value, isTrue);
      monitor.reportNetworkOnline();
      expect(monitor.isOffline.value, isFalse);
    });

    testWidgets('AppShell shows offline banner only when offline and navigates to downloads',
        (tester) async {
      final monitor = ConnectivityMonitor(initialOffline: false);
      addTearDown(monitor.dispose);
      String? lastNavigatedUri;

      final router = GoRouter(
        initialLocation: '/',
        routes: [
          ShellRoute(
            builder: (context, state, child) => AppShell(
              location: state.uri.toString(),
              connectivityMonitor: monitor,
              child: child,
            ),
            routes: [
              GoRoute(
                path: '/',
                builder: (_, _) => const Center(child: Text('Home')),
              ),
              GoRoute(
                path: '/library',
                builder: (_, state) {
                  lastNavigatedUri = state.uri.toString();
                  return const Center(child: Text('Library'));
                },
              ),
            ],
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();

      expect(find.text('Không có kết nối mạng'), findsNothing);

      monitor.reportNetworkOffline();
      await tester.pump();

      expect(find.text('Không có kết nối mạng'), findsOneWidget);
      expect(find.text('Mở mục Tải xuống'), findsOneWidget);

      await tester.tap(find.text('Mở mục Tải xuống'));
      await tester.pumpAndSettle();
      expect(lastNavigatedUri, '/library?tab=3');

      monitor.reportNetworkOnline();
      await tester.pump();
      expect(find.text('Không có kết nối mạng'), findsNothing);
    });
  });

  group('LocalOfflineDb collections & watch history pause', () {
    test('supports UserCollection CRUD and watch history pause guard', () async {
      final db = LocalOfflineDb(
        databaseFactoryOverride: databaseFactoryFfi,
        databasePathOverride: inMemoryDatabasePath,
      );
      addTearDown(db.close);

      final now = DateTime.utc(2026, 12, 25, 10, 0);
      final col = UserCollection(
        id: 'col-1',
        name: 'Phim cuối tuần',
        titleSlugs: const ['phim-a', 'phim-b'],
        createdAt: now,
        updatedAt: now,
      );
      await db.upsertCollection(col);
      final listed = await db.listCollections();
      expect(listed, hasLength(1));
      expect(listed.first.name, 'Phim cuối tuần');
      expect(listed.first.titleSlugs, ['phim-a', 'phim-b']);

      await db.upsertCollection(
        col.copyWith(name: 'Phim yêu thích', updatedAt: now.add(const Duration(minutes: 5))),
      );
      expect((await db.listCollections()).first.name, 'Phim yêu thích');

      await db.deleteCollection('col-1');
      expect(await db.listCollections(), isEmpty);

      expect(await db.isWatchHistoryPaused(), isFalse);
      await db.setWatchHistoryPaused(true);
      expect(await db.isWatchHistoryPaused(), isTrue);

      final sampleItem = ContinueWatchingItem(
        episodeId: 'ep-paused',
        titleId: 't-1',
        titleSlug: 'phim-1',
        episodeSlug: 'tap-1',
        title: 'Phim 1',
        episodeTitle: 'Tập 1',
        positionSeconds: 120,
        durationSeconds: 1800,
        completed: false,
        updatedAt: now,
      );
      await db.upsertWatchProgress(sampleItem);
      expect(await db.listWatchHistory(), isEmpty);

      await db.setWatchHistoryPaused(false);
      await db.upsertWatchProgress(sampleItem);
      expect(await db.listWatchHistory(), hasLength(1));

      await db.clearAllWatchHistory();
      expect(await db.listWatchHistory(), isEmpty);
    });
  });

  group('DesktopOfflineVault hardening & OfflineRepository purge', () {
    late Directory tempDir;
    late DesktopOfflineVault vault;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('vault_hardening_test_');
      vault = HttpOverrides.runWithHttpOverrides(
        () => DesktopOfflineVault(
          secureStorage: _MemSecureStore(),
          secretKey:
              SecretKey(List<int>.generate(32, (i) => (i * 11 + 5) & 0xFF)),
          vaultRootProvider: () async => tempDir,
        ),
        _PassthroughHttpOverrides(),
      );
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('downloads HLS with audio & subtitle renditions and retries transient 503',
        () async {
      await HttpOverrides.runWithHttpOverrides(() async {
      final videoSeg = Uint8List.fromList([0x47, 0x40, 0x00, 0x10, 1, 2, 3, 4]);
      final audioSeg = Uint8List.fromList([0x00, 0x00, 0x00, 0x18, 9, 8, 7, 6]);
      final subSeg = Uint8List.fromList(utf8.encode('WEBVTT\n\n00:00:00.000 --> 00:00:02.000\nXin chào\n'));
      var segAttempts = 0;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        switch (request.uri.path) {
          case '/master.m3u8':
            request.response
              ..statusCode = HttpStatus.ok
              ..write(
                '#EXTM3U\n'
                '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Vietnamese",LANGUAGE="vi",DEFAULT=YES,URI="audio.m3u8"\n'
                '#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Tiếng Việt",LANGUAGE="vi",DEFAULT=YES,URI="subs.m3u8"\n'
                '#EXT-X-STREAM-INF:BANDWIDTH=2000000,AUDIO="aud",SUBTITLES="subs"\n'
                'video.m3u8\n',
              );
          case '/video.m3u8':
            request.response
              ..statusCode = HttpStatus.ok
              ..write('#EXTM3U\n#EXTINF:4.0,\nseg0.ts\n#EXT-X-ENDLIST\n');
          case '/audio.m3u8':
            request.response
              ..statusCode = HttpStatus.ok
              ..write('#EXTM3U\n#EXTINF:4.0,\naud0.m4s\n#EXT-X-ENDLIST\n');
          case '/subs.m3u8':
            request.response
              ..statusCode = HttpStatus.ok
              ..write('#EXTM3U\n#EXTINF:4.0,\nsub0.vtt\n#EXT-X-ENDLIST\n');
          case '/seg0.ts':
            segAttempts++;
            if (segAttempts == 1) {
              request.response.statusCode = HttpStatus.serviceUnavailable;
            } else {
              request.response
                ..statusCode = HttpStatus.ok
                ..add(videoSeg);
            }
          case '/aud0.m4s':
            request.response
              ..statusCode = HttpStatus.ok
              ..add(audioSeg);
          case '/sub0.vtt':
            request.response
              ..statusCode = HttpStatus.ok
              ..add(subSeg);
          default:
            request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      VaultProxySession? session;
      try {
        final masterPath = await vault.downloadAndEncryptHls(
          episodeId: 'ep-tracks',
          manifestUrl: 'http://127.0.0.1:${server.port}/master.m3u8',
        );
        expect(segAttempts, 2);

        final masterText = await File(masterPath).readAsString();
        expect(masterText, contains('URI="audio.m3u8"'));
        expect(masterText, contains('URI="subtitles.m3u8"'));
        expect(masterText, contains('video.m3u8'));

        session = await vault.startProxy(
          episodeId: 'ep-tracks',
          licenseExpiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
          manifestPathOverride: masterPath,
        );

        final baseUri = Uri.parse(session.playlistUrl);
        final audResp = await http.get(baseUri.resolve('aud_00000.enc'));
        expect(audResp.statusCode, HttpStatus.ok);
        expect(audResp.bodyBytes, equals(audioSeg));

        final subResp = await http.get(baseUri.resolve('sub_00000.enc'));
        expect(subResp.statusCode, HttpStatus.ok);
        expect(subResp.headers['content-type'], contains('text/vtt'));
        expect(subResp.bodyBytes, equals(subSeg));
      } finally {
        await session?.close();
        await server.close(force: true);
      }
      }, _PassthroughHttpOverrides());
    });

    test('resumes partial MP4 download via HTTP Range header and purges expired records',
        () async {
      await HttpOverrides.runWithHttpOverrides(() async {
      final totalLen = DesktopOfflineVault.mp4ChunkSizeBytes + 2048;
      final mp4Bytes = Uint8List.fromList(
        List<int>.generate(totalLen, (i) => (i * 19 + 3) & 0xFF),
      );
      String? observedRangeHeader;

      final epDir = await vault.getEpisodeDirectory('ep-resume');
      final firstChunkPlain =
          Uint8List.sublistView(mp4Bytes, 0, DesktopOfflineVault.mp4ChunkSizeBytes);
      final firstChunkEnc = await vault.encryptBytes(firstChunkPlain);
      await File(p.join(epDir.path, 'chunk_00000.enc')).writeAsBytes(firstChunkEnc);
      final mediaUrl = 'http://127.0.0.1';

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final fullUrl = '$mediaUrl:${server.port}/movie.mp4';
      await File(p.join(epDir.path, 'mp4_checkpoint.json')).writeAsString(
        jsonEncode({
          'mediaUrl': fullUrl,
          'totalBytes': totalLen,
          'chunks': [
            {
              'file': 'chunk_00000.enc',
              'offset': 0,
              'length': DesktopOfflineVault.mp4ChunkSizeBytes,
            },
          ],
        }),
      );

      server.listen((request) async {
        observedRangeHeader = request.headers.value(HttpHeaders.rangeHeader);
        final start = DesktopOfflineVault.mp4ChunkSizeBytes;
        request.response
          ..statusCode = HttpStatus.partialContent
          ..headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-${totalLen - 1}/$totalLen',
          )
          ..contentLength = totalLen - start
          ..add(Uint8List.sublistView(mp4Bytes, start));
        await request.response.close();
      });

      VaultProxySession? session;
      try {
        final manifestPath = await vault.downloadAndEncryptMp4(
          episodeId: 'ep-resume',
          mediaUrl: fullUrl,
        );
        expect(
          observedRangeHeader,
          'bytes=${DesktopOfflineVault.mp4ChunkSizeBytes}-',
        );
        expect(
          await File(p.join(epDir.path, 'mp4_checkpoint.json')).exists(),
          isFalse,
        );

        session = await vault.startProxy(
          episodeId: 'ep-resume',
          licenseExpiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
          manifestPathOverride: manifestPath,
        );
        final resp = await http.get(Uri.parse(session.playlistUrl));
        expect(resp.statusCode, HttpStatus.ok);
        expect(resp.bodyBytes, equals(mp4Bytes));

        final db = LocalOfflineDb(
          databaseFactoryOverride: databaseFactoryFfi,
          databasePathOverride: p.join(tempDir.path, 'offline_purge.db'),
        );
        addTearDown(db.close);

        await db.upsertDownload(
          LocalOfflineRecord(
            id: 'dl-expired',
            episodeId: 'ep-resume',
            titleSlug: 'phim-het-han',
            titleName: 'Phim Hết Hạn',
            episodeTitle: 'Tập 1',
            localManifestPath: manifestPath,
            drmMode: OfflineDrmMode.desktopAes256,
            licenseExpiresAt:
                DateTime.now().toUtc().subtract(const Duration(hours: 2)),
            status: OfflineDownloadStatus.active,
            progressPercent: 100,
            streamType: 'mp4',
            createdAt: DateTime.utc(2026, 1, 1),
          ),
        );

        final repo = OfflineRepository(
          apiClient: ApiClient(baseUrl: 'http://localhost:4000'),
          authSession: _StubAuthSession(),
          localDb: db,
          desktopVault: vault,
          androidBridge: AndroidMedia3OfflineBridge(),
        );
        addTearDown(repo.dispose);

        expect(await repo.getTotalDownloadedBytes(), greaterThan(0));
        await session.close();
        session = null;

        final purged = await repo.purgeExpiredDownloads();
        expect(purged, 1);
        expect(await db.listDownloads(), isEmpty);
        expect(await epDir.exists(), isFalse);
      } finally {
        await session?.close();
        await server.close(force: true);
      }
      }, _PassthroughHttpOverrides());
    });

    test(
      'authorizeAndDownload fetches offline VTT subtitle, forwards it on playback, and deletes it on removeDownload',
      () async {
        await HttpOverrides.runWithHttpOverrides(() async {
          const vttText =
              'WEBVTT\n\n00:00:00.000 --> 00:00:04.000\nPhụ đề ngoại tuyến\n';
          final segBytes =
              Uint8List.fromList([0x47, 0x40, 0x00, 0x10, 1, 2, 3, 4]);
          final mediaServer =
              await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          mediaServer.listen((request) async {
            if (request.uri.path == '/hls/playlist.m3u8') {
              request.response
                ..statusCode = HttpStatus.ok
                ..write('#EXTM3U\n#EXTINF:4.0,\nseg0.ts\n#EXT-X-ENDLIST\n');
            } else if (request.uri.path == '/hls/seg0.ts') {
              request.response
                ..statusCode = HttpStatus.ok
                ..add(segBytes);
            } else if (request.uri.path == '/subs/vi.vtt') {
              request.response
                ..statusCode = HttpStatus.ok
                ..write(vttText);
            } else {
              request.response.statusCode = HttpStatus.notFound;
            }
            await request.response.close();
          });

          final mockApiClient = ApiClient(
            baseUrl: 'http://localhost:4000',
            httpClient: MockClient((request) async {
              if (request.url.path == '/v1/offline/authorize') {
                return http.Response(
                  jsonEncode({
                    'id': 'dl-sub-1',
                    'episodeId': 'ep-sub-repo',
                    'deviceId': 'dev-1',
                    'drmMode': 'desktop_aes256',
                    'licenseExpiresAt': DateTime.now()
                        .toUtc()
                        .add(const Duration(days: 7))
                        .toIso8601String(),
                    'status': 'active',
                    'streamType': 'hls',
                    'manifestUrl':
                        'http://127.0.0.1:${mediaServer.port}/hls/playlist.m3u8',
                    'createdAt': DateTime.now().toUtc().toIso8601String(),
                  }),
                  200,
                );
              }
              return http.Response('{}', 200);
            }),
          );

          final db = LocalOfflineDb(
            databaseFactoryOverride: databaseFactoryFfi,
            databasePathOverride: p.join(tempDir.path, 'offline_sub.db'),
          );
          addTearDown(db.close);

          final repo = OfflineRepository(
            apiClient: mockApiClient,
            authSession: _StubAuthSession(),
            localDb: db,
            desktopVault: vault,
            androidBridge: AndroidMedia3OfflineBridge(),
          );
          addTearDown(repo.dispose);

          const episode = EpisodeItem(
            id: 'ep-sub-repo',
            slug: 'tap-1',
            episodeNumber: 1,
            title: 'Tập 1',
            durationSeconds: 1200,
            isFreePreview: true,
            drmProtected: false,
          );
          const title = TitleDetail(
            id: 't-sub',
            slug: 'phim-co-phu-de',
            type: TitleType.movie,
            title: 'Phim Có Phụ Đề',
            genres: [],
            seasons: [],
            episodes: [episode],
          );

          try {
            final record = await repo.authorizeAndDownload(
              title: title,
              episode: episode,
              subtitleUrl: 'http://127.0.0.1:${mediaServer.port}/subs/vi.vtt',
              subtitleLanguage: 'vi',
              subtitleLabel: 'Tiếng Việt',
            );
            expect(record.isPlayable, isTrue);
            expect(record.localSubtitlePath, isNotNull);
            expect(record.subtitleLanguage, 'vi');
            expect(record.subtitleLabel, 'Tiếng Việt');
            expect(await File(record.localSubtitlePath!).exists(), isTrue);

            final prepared = await repo.prepareOfflinePlayback(record);
            expect(prepared.localSubtitlePath, record.localSubtitlePath);
            expect(prepared.subtitleLanguage, 'vi');
            expect(prepared.subtitleLabel, 'Tiếng Việt');
            await prepared.vaultSession?.close();

            await repo.removeDownload(record);
            expect(await File(record.localSubtitlePath!).exists(), isFalse);
            expect(await db.getById(record.id), isNull);
          } finally {
            await mediaServer.close(force: true);
          }
        }, _PassthroughHttpOverrides());
      },
    );
  });
}
