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
              return true;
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

      await emitNativeCallback('onPictureInPictureModeChanged', false);
      expect(service.isInPictureInPicture.value, isFalse);
      await Future<void>.delayed(Duration.zero);

      expect(pipTransitions, [true, false]);
      expect(receivedCommands, ['togglePlayPause', 'seekForward', 'next']);
    });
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
  });
}
