import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:movie_client_app/data/services/secure_key_value_store.dart';
import 'package:movie_client_app/offline/desktop_offline_vault.dart';
import 'package:path/path.dart' as p;

class _MemorySecureStore implements SecureKeyValueStore {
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

void main() {
  group('DesktopOfflineVault', () {
    late Directory tempDir;
    late SecretKey testKey;
    late DesktopOfflineVault vault;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('movie_vault_test_');
      testKey = SecretKey(List<int>.generate(32, (i) => (i * 7 + 3) & 0xFF));
      vault = DesktopOfflineVault(
        secureStorage: _MemorySecureStore(),
        secretKey: testKey,
        vaultRootProvider: () async => tempDir,
      );
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('AES-256-GCM encryption/decryption roundtrip packs [nonce(12)|mac(16)|ciphertext]',
        () async {
      final plaintext = Uint8List.fromList(utf8.encode('TS_SEGMENT_BINARY_PAYLOAD_123456'));
      final packed = await vault.encryptBytes(plaintext);

      expect(
        packed.length,
        DesktopOfflineVault.nonceLength +
            DesktopOfflineVault.macLength +
            plaintext.length,
      );
      expect(packed.sublist(28), isNot(equals(plaintext)));

      final decrypted = await vault.decryptBytes(packed);
      expect(decrypted, equals(plaintext));
    });

    test('tampered ciphertext or MAC is rejected', () async {
      final plaintext = Uint8List.fromList(List<int>.generate(128, (i) => i));
      final packed = await vault.encryptBytes(plaintext);

      final tampered = Uint8List.fromList(packed);
      tampered[tampered.length - 1] ^= 0x01;

      await expectLater(
        vault.decryptBytes(tampered),
        throwsA(isA<VaultCryptoException>()),
      );
    });

    test('expired offline license is rejected before starting proxy', () async {
      final expiredAt = DateTime.now().toUtc().subtract(const Duration(minutes: 1));
      await expectLater(
        vault.startProxy(
          episodeId: 'ep-expired',
          licenseExpiresAt: expiredAt,
        ),
        throwsA(isA<VaultLicenseExpiredException>()),
      );
    });

    test('downloads HLS, encrypts segments on disk, and serves decrypted bytes via loopback proxy',
        () async {
      final seg0Bytes = Uint8List.fromList([0x47, 0x40, 0x00, 0x10, 1, 2, 3, 4]);
      final seg1Bytes = Uint8List.fromList([0x47, 0x40, 0x00, 0x11, 5, 6, 7, 8]);

      final originServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      originServer.listen((request) async {
        final path = request.uri.path;
        if (path == '/stream/master.m3u8') {
          request.response
            ..statusCode = HttpStatus.ok
            ..write('#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1200000\nmedia.m3u8\n');
        } else if (path == '/stream/media.m3u8') {
          request.response
            ..statusCode = HttpStatus.ok
            ..write(
              '#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4.0,\nseg0.ts\n#EXTINF:4.0,\nseg1.ts\n#EXT-X-ENDLIST\n',
            );
        } else if (path == '/stream/seg0.ts') {
          request.response
            ..statusCode = HttpStatus.ok
            ..add(seg0Bytes);
        } else if (path == '/stream/seg1.ts') {
          request.response
            ..statusCode = HttpStatus.ok
            ..add(seg1Bytes);
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      VaultProxySession? proxySession;
      try {
        final localPlaylistPath = await vault.downloadAndEncryptHls(
          episodeId: 'ep-100',
          manifestUrl: 'http://127.0.0.1:${originServer.port}/stream/master.m3u8',
        );

        final localPlaylist = await File(localPlaylistPath).readAsString();
        expect(localPlaylist, contains('seg_00000.enc'));
        expect(localPlaylist, contains('seg_00001.enc'));

        final encryptedSeg0 = await File(
          p.join(p.dirname(localPlaylistPath), 'seg_00000.enc'),
        ).readAsBytes();
        expect(encryptedSeg0, isNot(equals(seg0Bytes)));

        proxySession = await vault.startProxy(
          episodeId: 'ep-100',
          licenseExpiresAt: DateTime.now().toUtc().add(const Duration(hours: 2)),
          manifestPathOverride: localPlaylistPath,
        );

        final playlistResp = await http.get(Uri.parse(proxySession.playlistUrl));
        expect(playlistResp.statusCode, HttpStatus.ok);
        expect(playlistResp.body, contains('seg_00000.enc'));

        final seg0ProxyUri = Uri.parse(proxySession.playlistUrl).resolve('seg_00000.enc');
        final seg0Resp = await http.get(seg0ProxyUri);
        expect(seg0Resp.statusCode, HttpStatus.ok);
        expect(seg0Resp.bodyBytes, equals(seg0Bytes));

        final seg1ProxyUri = Uri.parse(proxySession.playlistUrl).resolve('seg_00001.enc');
        final seg1Resp = await http.get(seg1ProxyUri);
        expect(seg1Resp.statusCode, HttpStatus.ok);
        expect(seg1Resp.bodyBytes, equals(seg1Bytes));

        final badTokenUri = Uri.parse(
          'http://127.0.0.1:${proxySession.server.port}/invalid-token/ep-100/seg_00000.enc',
        );
        final forbiddenResp = await http.get(badTokenUri);
        expect(forbiddenResp.statusCode, HttpStatus.forbidden);
      } finally {
        await proxySession?.close();
        await originServer.close(force: true);
      }
    });

    test('downloads MP4 in encrypted 512KB chunks and serves HTTP 206 Range requests',
        () async {
      final totalLen = DesktopOfflineVault.mp4ChunkSizeBytes + 4321;
      final mp4Bytes = Uint8List.fromList(
        List<int>.generate(totalLen, (i) => (i * 13 + 7) & 0xFF),
      );

      final originServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      originServer.listen((request) async {
        if (request.uri.path == '/media/movie.mp4') {
          request.response
            ..statusCode = HttpStatus.ok
            ..contentLength = mp4Bytes.length
            ..add(mp4Bytes);
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      VaultProxySession? proxySession;
      try {
        final vaultManifestPath = await vault.downloadAndEncryptMp4(
          episodeId: 'ep-mp4-1',
          mediaUrl: 'http://127.0.0.1:${originServer.port}/media/movie.mp4',
        );

        expect(p.basename(vaultManifestPath), 'mp4_vault.json');
        final episodeDir = File(vaultManifestPath).parent;
        final chunk0 = await File(p.join(episodeDir.path, 'chunk_00000.enc')).readAsBytes();
        final chunk1 = await File(p.join(episodeDir.path, 'chunk_00001.enc')).readAsBytes();
        expect(chunk0, isNot(equals(mp4Bytes.sublist(0, DesktopOfflineVault.mp4ChunkSizeBytes))));
        expect(chunk1.length, greaterThan(4321));

        proxySession = await vault.startProxy(
          episodeId: 'ep-mp4-1',
          licenseExpiresAt: DateTime.now().toUtc().add(const Duration(hours: 2)),
          manifestPathOverride: vaultManifestPath,
        );
        expect(proxySession.playlistUrl, endsWith('/ep-mp4-1/video.mp4'));

        final fullResp = await http.get(Uri.parse(proxySession.playlistUrl));
        expect(fullResp.statusCode, HttpStatus.ok);
        expect(fullResp.headers['accept-ranges'], 'bytes');
        expect(fullResp.bodyBytes, equals(mp4Bytes));

        final rangeStart = DesktopOfflineVault.mp4ChunkSizeBytes - 500;
        final rangeEnd = DesktopOfflineVault.mp4ChunkSizeBytes + 999;
        final rangeResp = await http.get(
          Uri.parse(proxySession.playlistUrl),
          headers: {'Range': 'bytes=$rangeStart-$rangeEnd'},
        );
        expect(rangeResp.statusCode, HttpStatus.partialContent);
        expect(rangeResp.headers['accept-ranges'], 'bytes');
        expect(
          rangeResp.headers['content-range'],
          'bytes $rangeStart-$rangeEnd/${mp4Bytes.length}',
        );
        expect(
          rangeResp.bodyBytes,
          equals(mp4Bytes.sublist(rangeStart, rangeEnd + 1)),
        );

        final badRangeResp = await http.get(
          Uri.parse(proxySession.playlistUrl),
          headers: {'Range': 'bytes=${mp4Bytes.length + 100}-'},
        );
        expect(badRangeResp.statusCode, HttpStatus.requestedRangeNotSatisfiable);
      } finally {
        await proxySession?.close();
        await originServer.close(force: true);
      }
    });

    test('supports pause and resume via waitIfPaused during download', () async {
      final seg0Bytes = Uint8List.fromList([1, 2, 3, 4]);
      final seg1Bytes = Uint8List.fromList([5, 6, 7, 8]);

      final originServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      originServer.listen((request) async {
        final path = request.uri.path;
        if (path == '/stream/media.m3u8') {
          request.response
            ..statusCode = HttpStatus.ok
            ..write('#EXTM3U\n#EXTINF:4.0,\nseg0.ts\n#EXTINF:4.0,\nseg1.ts\n#EXT-X-ENDLIST\n');
        } else if (path == '/stream/seg0.ts') {
          request.response
            ..statusCode = HttpStatus.ok
            ..add(seg0Bytes);
        } else if (path == '/stream/seg1.ts') {
          request.response
            ..statusCode = HttpStatus.ok
            ..add(seg1Bytes);
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      final pausedGate = Completer<void>();
      final reachedPause = Completer<void>();
      var pauseAfterFirstSegment = false;
      var completedSegments = 0;
      Future<String>? downloadFuture;

      try {
        downloadFuture = vault.downloadAndEncryptHls(
          episodeId: 'ep-pause-1',
          manifestUrl: 'http://127.0.0.1:${originServer.port}/stream/media.m3u8',
          onProgress: (completed, total) {
            completedSegments = completed;
            if (completed == 1) {
              pauseAfterFirstSegment = true;
            }
          },
          waitIfPaused: () async {
            if (pauseAfterFirstSegment && !pausedGate.isCompleted) {
              if (!reachedPause.isCompleted) {
                reachedPause.complete();
              }
              await pausedGate.future;
            }
          },
        );

        await reachedPause.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(completedSegments, 1);

        pausedGate.complete();
        final playlistPath = await downloadFuture;
        expect(completedSegments, 2);
        expect(await File(playlistPath).exists(), isTrue);
      } finally {
        if (!pausedGate.isCompleted) {
          pausedGate.complete();
        }
        try {
          await downloadFuture?.timeout(const Duration(seconds: 5));
        } catch (_) {}
        await originServer.close(force: true);
      }
    });

    test(
      'caches mp4_vault.json inside VaultProxySession, uses O(1) range seeking, batches checkpoints, and handles client abort cleanly',
      () async {
        const chunkCount = 10;
        final totalLen = DesktopOfflineVault.mp4ChunkSizeBytes * chunkCount + 1234;
        final mp4Bytes = Uint8List.fromList(
          List<int>.generate(totalLen, (i) => (i * 29 + 11) & 0xFF),
        );

        final originServer =
            await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        originServer.listen((request) async {
          if (request.uri.path == '/media/big.mp4') {
            request.response
              ..statusCode = HttpStatus.ok
              ..contentLength = mp4Bytes.length
              ..add(mp4Bytes);
          } else {
            request.response.statusCode = HttpStatus.notFound;
          }
          await request.response.close();
        });

        VaultProxySession? proxySession;
        try {
          final vaultManifestPath = await vault.downloadAndEncryptMp4(
            episodeId: 'ep-mp4-big',
            mediaUrl: 'http://127.0.0.1:${originServer.port}/media/big.mp4',
          );
          final episodeDir = File(vaultManifestPath).parent;
          expect(
            await File(p.join(episodeDir.path, 'mp4_checkpoint.json')).exists(),
            isFalse,
          );

          proxySession = await vault.startProxy(
            episodeId: 'ep-mp4-big',
            licenseExpiresAt:
                DateTime.now().toUtc().add(const Duration(hours: 2)),
            manifestPathOverride: vaultManifestPath,
          );

          // Delete mp4_vault.json after proxy starts to verify Range requests use cached metadata.
          await File(vaultManifestPath).delete();

          final tailStart = DesktopOfflineVault.mp4ChunkSizeBytes * 9 + 500;
          final tailEnd = totalLen - 1;
          final tailResp = await http.get(
            Uri.parse(proxySession.playlistUrl),
            headers: {'Range': 'bytes=$tailStart-$tailEnd'},
          );
          expect(tailResp.statusCode, HttpStatus.partialContent);
          expect(
            tailResp.bodyBytes,
            equals(mp4Bytes.sublist(tailStart, tailEnd + 1)),
          );

          // Simulate abrupt client socket close mid-stream and verify proxy keeps serving cleanly.
          final uri = Uri.parse(proxySession.playlistUrl);
          final rawSocket = await Socket.connect(uri.host, uri.port);
          rawSocket.write(
            'GET ${uri.path} HTTP/1.1\r\nHost: ${uri.host}:${uri.port}\r\n\r\n',
          );
          await rawSocket.flush();
          await rawSocket.first;
          rawSocket.destroy();
          await Future<void>.delayed(const Duration(milliseconds: 80));

          final postAbortResp = await http.get(
            uri,
            headers: {'Range': 'bytes=0-1023'},
          );
          expect(postAbortResp.statusCode, HttpStatus.partialContent);
          expect(postAbortResp.bodyBytes, equals(mp4Bytes.sublist(0, 1024)));
        } finally {
          await proxySession?.close();
          await originServer.close(force: true);
        }
      },
    );

    test(
      'downloads and deletes offline VTT subtitle alongside episode and closes httpClient on dispose',
      () async {
        const vttContent =
            'WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nXin chào ngoại tuyến\n';
        final originServer =
            await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        originServer.listen((request) async {
          if (request.uri.path == '/subs/vi.vtt') {
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.set(
                HttpHeaders.contentTypeHeader,
                'text/vtt; charset=utf-8',
              )
              ..write(vttContent);
          } else {
            request.response.statusCode = HttpStatus.notFound;
          }
          await request.response.close();
        });

        var clientClosed = false;
        final trackingClient = _TrackingHttpClient(() => clientClosed = true);
        final disposableVault = DesktopOfflineVault(
          secureStorage: _MemorySecureStore(),
          secretKey: testKey,
          httpClient: trackingClient,
          vaultRootProvider: () async => tempDir,
        );

        try {
          final subPath = await disposableVault.downloadOfflineSubtitle(
            episodeId: 'ep-sub-1',
            subtitleUrl: 'http://127.0.0.1:${originServer.port}/subs/vi.vtt',
            language: 'vi',
          );
          expect(subPath, isNotNull);
          expect(
            await File(subPath!).readAsString(),
            contains('Xin chào ngoại tuyến'),
          );

          await disposableVault.deleteLocalFile(subPath);
          expect(await File(subPath).exists(), isFalse);
        } finally {
          disposableVault.dispose();
          await originServer.close(force: true);
        }
        expect(clientClosed, isTrue);
      },
    );

    test(
      'detects real subtitle extension (.vtt, .srt, .ass) from sniffed content and URL path',
      () async {
        const srtContent =
            '1\n00:00:01,000 --> 00:00:03,500\nPhụ đề SRT ngoại tuyến\n';
        const assContent =
            '[Script Info]\nTitle: Anime\n[Events]\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Xin chào ASS\n';
        const vttContent =
            'WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nPhụ đề VTT\n';

        final originServer =
            await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        originServer.listen((request) async {
          if (request.uri.path == '/subs/proxy' &&
              request.uri.queryParameters['kind'] == 'srt') {
            request.response
              ..statusCode = HttpStatus.ok
              ..write(srtContent);
          } else if (request.uri.path == '/subs/proxy' &&
              request.uri.queryParameters['kind'] == 'ass') {
            request.response
              ..statusCode = HttpStatus.ok
              ..write(assContent);
          } else if (request.uri.path == '/subs/proxy' &&
              request.uri.queryParameters['kind'] == 'vtt') {
            request.response
              ..statusCode = HttpStatus.ok
              ..write(vttContent);
          } else {
            request.response.statusCode = HttpStatus.notFound;
          }
          await request.response.close();
        });

        try {
          final srtPath = await vault.downloadOfflineSubtitle(
            episodeId: 'ep-fmt',
            subtitleUrl:
                'http://127.0.0.1:${originServer.port}/subs/proxy?kind=srt',
            language: 'vi',
          );
          final assPath = await vault.downloadOfflineSubtitle(
            episodeId: 'ep-fmt',
            subtitleUrl:
                'http://127.0.0.1:${originServer.port}/subs/proxy?kind=ass',
            language: 'vi',
          );
          final vttPath = await vault.downloadOfflineSubtitle(
            episodeId: 'ep-fmt',
            subtitleUrl:
                'http://127.0.0.1:${originServer.port}/subs/proxy?kind=vtt',
            language: 'vi',
          );

          expect(srtPath, endsWith('subtitle_vi.srt'));
          expect(assPath, endsWith('subtitle_vi.ass'));
          expect(vttPath, endsWith('subtitle_vi.vtt'));
          expect(await File(srtPath!).exists(), isTrue);
          expect(await File(assPath!).exists(), isTrue);
          expect(await File(vttPath!).exists(), isTrue);
        } finally {
          await originServer.close(force: true);
        }
      },
    );

    test(
      'pruneOrphanVaultDirectories deletes orphan subdirs while preserving valid, regular files, and active downloads',
      () async {
        final validDir = Directory(p.join(tempDir.path, 'ep-valid'));
        final orphan1 = Directory(p.join(tempDir.path, 'ep-orphan-1'));
        final orphan2 = Directory(p.join(tempDir.path, 'ep-orphan-2'));
        await validDir.create(recursive: true);
        await orphan1.create(recursive: true);
        await orphan2.create(recursive: true);
        await File(p.join(validDir.path, 'playlist.m3u8')).writeAsString('#EXTM3U');
        await File(p.join(orphan1.path, 'seg_00000.enc')).writeAsBytes([1, 2, 3]);
        final dbFile = File(p.join(tempDir.path, 'offline.db'));
        await dbFile.writeAsString('sqlite-placeholder');

        final segBytes = Uint8List.fromList([0x47, 0x40, 0x00, 0x10, 1, 2]);
        final originServer =
            await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final hitActive = Completer<void>();
        final releaseActive = Completer<void>();
        originServer.listen((request) async {
          if (request.uri.path == '/active/media.m3u8') {
            request.response
              ..statusCode = HttpStatus.ok
              ..write('#EXTM3U\n#EXTINF:4.0,\nseg0.ts\n#EXT-X-ENDLIST\n');
          } else if (request.uri.path == '/active/seg0.ts') {
            if (!hitActive.isCompleted) hitActive.complete();
            await releaseActive.future;
            request.response
              ..statusCode = HttpStatus.ok
              ..add(segBytes);
          } else {
            request.response.statusCode = HttpStatus.notFound;
          }
          await request.response.close();
        });

        try {
          final activeDownloadFuture = vault.downloadAndEncryptHls(
            episodeId: 'ep-active',
            manifestUrl: 'http://127.0.0.1:${originServer.port}/active/media.m3u8',
          );
          await hitActive.future;

          final pruned = await vault.pruneOrphanVaultDirectories({'ep-valid'});
          expect(pruned, 2);
          expect(await validDir.exists(), isTrue);
          expect(await orphan1.exists(), isFalse);
          expect(await orphan2.exists(), isFalse);
          expect(await dbFile.exists(), isTrue);
          expect(
            await Directory(p.join(tempDir.path, 'ep-active')).exists(),
            isTrue,
          );

          releaseActive.complete();
          final playlistPath = await activeDownloadFuture;
          expect(await File(playlistPath).exists(), isTrue);
        } finally {
          if (!releaseActive.isCompleted) releaseActive.complete();
          await originServer.close(force: true);
        }
      },
    );
  });
}

class _TrackingHttpClient extends http.BaseClient {
  _TrackingHttpClient(this._onClose);

  final http.Client _inner = http.Client();
  final void Function() _onClose;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _inner.send(request);

  @override
  void close() {
    _onClose();
    _inner.close();
  }
}
