import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../data/services/secure_key_value_store.dart';
import '../domain/models/offline_vault_models.dart';

export '../domain/models/offline_vault_models.dart';

class DesktopOfflineVault {
  DesktopOfflineVault({
    SecureKeyValueStore? secureStorage,
    SecretKey? secretKey,
    http.Client? httpClient,
    this._vaultRootProvider,
  })  : _secureStorage = secureStorage ?? createPlatformSecureStore(),
        _injectedSecretKey = secretKey,
        _httpClient = httpClient ?? http.Client();

  static const int nonceLength = 12;
  static const int macLength = 16;
  static const int keyLengthBytes = 32;
  static const int mp4ChunkSizeBytes = 512 * 1024;
  static const int _mp4CheckpointBatchChunks = 8;
  static const int _maxConcurrentSegmentDownloads = 4;
  static const int _progressThrottleMs = 150;
  static const String _keyStorageName = 'movie_platform_desktop_vault_key_v1';
  static const List<Duration> _retryDelays = [
    Duration(milliseconds: 250),
    Duration(milliseconds: 600),
    Duration(milliseconds: 1200),
  ];

  final SecureKeyValueStore _secureStorage;
  final SecretKey? _injectedSecretKey;
  final http.Client _httpClient;
  final Future<Directory> Function()? _vaultRootProvider;
  final AesGcm _aesGcm = AesGcm.with256bits();
  final Uuid _uuid = const Uuid();

  final Map<String, int> _activeEpisodeOps = <String, int>{};
  SecretKey? _cachedKey;
  bool _disposed = false;

  String _beginEpisodeOp(String episodeId) {
    final safeId = p.basename(episodeId.trim());
    if (safeId.isNotEmpty) {
      _activeEpisodeOps[safeId] = (_activeEpisodeOps[safeId] ?? 0) + 1;
    }
    return safeId;
  }

  void _endEpisodeOp(String safeId) {
    if (safeId.isEmpty) return;
    final next = (_activeEpisodeOps[safeId] ?? 1) - 1;
    if (next <= 0) {
      _activeEpisodeOps.remove(safeId);
    } else {
      _activeEpisodeOps[safeId] = next;
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _httpClient.close();
  }

  Future<SecretKey> getOrCreateKey() async {
    if (_injectedSecretKey != null) {
      return _injectedSecretKey;
    }
    if (_cachedKey != null) {
      return _cachedKey!;
    }

    final existingBase64 = await _secureStorage.read(key: _keyStorageName);
    if (existingBase64 != null && existingBase64.isNotEmpty) {
      final raw = base64Decode(existingBase64);
      if (raw.length == keyLengthBytes) {
        _cachedKey = SecretKey(raw);
        return _cachedKey!;
      }
    }

    final generated = SecretKeyData.random(length: keyLengthBytes);
    final rawBytes = await generated.extractBytes();
    await _secureStorage.write(
      key: _keyStorageName,
      value: base64Encode(rawBytes),
    );
    _cachedKey = SecretKey(rawBytes);
    return _cachedKey!;
  }

  Future<Uint8List> encryptBytes(Uint8List plainBytes) async {
    final key = await getOrCreateKey();
    final nonce = _aesGcm.newNonce();
    final secretBox = await _aesGcm.encrypt(
      plainBytes,
      secretKey: key,
      nonce: nonce,
    );

    final packed = BytesBuilder(copy: false)
      ..add(secretBox.nonce)
      ..add(secretBox.mac.bytes)
      ..add(secretBox.cipherText);
    return packed.toBytes();
  }

  Future<Uint8List> decryptBytes(Uint8List packedBytes) async {
    if (packedBytes.length < nonceLength + macLength) {
      throw const VaultCryptoException(
        'Độ dài dữ liệu mã hóa không đủ để giải mã.',
      );
    }

    final key = await getOrCreateKey();
    final nonce = packedBytes.sublist(0, nonceLength);
    final mac = Mac(packedBytes.sublist(nonceLength, nonceLength + macLength));
    final cipherText = packedBytes.sublist(nonceLength + macLength);

    try {
      final clear = await _aesGcm.decrypt(
        SecretBox(cipherText, nonce: nonce, mac: mac),
        secretKey: key,
      );
      return Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      throw const VaultCryptoException(
        'Dữ liệu phân đoạn đã bị thay đổi hoặc khóa giải mã không khớp.',
      );
    }
  }

  Future<Directory> getVaultRoot() async {
    if (_vaultRootProvider != null) {
      final dir = await _vaultRootProvider();
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    }

    final supportDir = await getApplicationSupportDirectory();
    final vaultDir = Directory(p.join(supportDir.path, 'offline_vault'));
    if (!await vaultDir.exists()) {
      await vaultDir.create(recursive: true);
    }
    return vaultDir;
  }

  Future<Directory> getEpisodeDirectory(String episodeId) async {
    final root = await getVaultRoot();
    final safeEpisodeId = p.basename(episodeId);
    final dir = Directory(p.join(root.path, safeEpisodeId));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<void> _writeBytesAtomically(File targetFile, Uint8List bytes) async {
    final tmpFile = File('${targetFile.path}.tmp');
    try {
      await tmpFile.writeAsBytes(bytes, flush: true);
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await tmpFile.rename(targetFile.path);
    } catch (_) {
      try {
        if (await tmpFile.exists()) {
          await tmpFile.delete();
        }
      } catch (_) {}
      rethrow;
    }
  }

  Future<void> _writeStringAtomically(File targetFile, String content) {
    return _writeBytesAtomically(
      targetFile,
      Uint8List.fromList(utf8.encode(content)),
    );
  }

  Future<void> _cleanupOrphanedTempFiles(Directory dir) async {
    try {
      if (!await dir.exists()) return;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File && entity.path.endsWith('.tmp')) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  _ParsedMediaPlaylist _parseMediaPlaylist({
    required Uri mediaUri,
    required String content,
    required String segmentPrefix,
    required String mapPrefix,
    required String keyPrefix,
  }) {
    final lines = const LineSplitter().convert(content);
    final segmentEntries = <_PlaylistSegmentTarget>[];
    final keyNameByRemoteUri = <String, String>{};
    final rewrittenLines = <String>[];
    final uriAttrRegex = RegExp(r'URI="([^"]+)"');
    var segmentIndex = 0;
    var initIndex = 0;
    var keyIndex = 0;

    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        rewrittenLines.add(line);
        continue;
      }

      if (trimmed.startsWith('#EXT-X-KEY:') &&
          !trimmed.contains('METHOD=NONE')) {
        final match = uriAttrRegex.firstMatch(trimmed);
        if (match != null) {
          final remoteKeyUri = mediaUri.resolve(match.group(1)!);
          final remoteKeyStr = remoteKeyUri.toString();
          var localName = keyNameByRemoteUri[remoteKeyStr];
          if (localName == null) {
            localName = '$keyPrefix${keyIndex.toString().padLeft(4, '0')}.enc';
            keyIndex++;
            keyNameByRemoteUri[remoteKeyStr] = localName;
            segmentEntries.add(_PlaylistSegmentTarget(
              remoteUri: remoteKeyUri,
              localFileName: localName,
            ));
          }
          rewrittenLines.add(
            trimmed.replaceFirst(match.group(0)!, 'URI="$localName"'),
          );
          continue;
        }
      }

      if (trimmed.startsWith('#EXT-X-MAP:')) {
        final match = uriAttrRegex.firstMatch(trimmed);
        if (match != null) {
          final remoteMapUri = mediaUri.resolve(match.group(1)!);
          final localName =
              '$mapPrefix${initIndex.toString().padLeft(4, '0')}.enc';
          initIndex++;
          segmentEntries.add(_PlaylistSegmentTarget(
            remoteUri: remoteMapUri,
            localFileName: localName,
          ));
          rewrittenLines.add(
            trimmed.replaceFirst(match.group(0)!, 'URI="$localName"'),
          );
          continue;
        }
      }

      if (trimmed.startsWith('#')) {
        rewrittenLines.add(line);
        continue;
      }

      final remoteSegmentUri = mediaUri.resolve(trimmed);
      final localName =
          '$segmentPrefix${segmentIndex.toString().padLeft(5, '0')}.enc';
      segmentIndex++;
      segmentEntries.add(_PlaylistSegmentTarget(
        remoteUri: remoteSegmentUri,
        localFileName: localName,
      ));
      rewrittenLines.add(localName);
    }

    return _ParsedMediaPlaylist(
      rewrittenContent: rewrittenLines.join('\n'),
      segments: segmentEntries,
    );
  }

  Future<String> downloadAndEncryptHls({
    required String episodeId,
    required String manifestUrl,
    Map<String, String> headers = const {},
    int? maxHeight,
    void Function(int completed, int total)? onProgress,
    bool Function()? isCancelled,
    Future<void> Function()? waitIfPaused,
  }) async {
    final safeEpisodeId = _beginEpisodeOp(episodeId);
    try {
      return await _downloadAndEncryptHlsInternal(
        episodeId: episodeId,
        manifestUrl: manifestUrl,
        headers: headers,
        maxHeight: maxHeight,
        onProgress: onProgress,
        isCancelled: isCancelled,
        waitIfPaused: waitIfPaused,
      );
    } finally {
      _endEpisodeOp(safeEpisodeId);
    }
  }

  Future<String> _downloadAndEncryptHlsInternal({
    required String episodeId,
    required String manifestUrl,
    Map<String, String> headers = const {},
    int? maxHeight,
    void Function(int completed, int total)? onProgress,
    bool Function()? isCancelled,
    Future<void> Function()? waitIfPaused,
  }) async {
    final episodeDir = await getEpisodeDirectory(episodeId);
    await _cleanupOrphanedTempFiles(episodeDir);
    if (isCancelled?.call() == true) {
      await _deletePartialDir(episodeDir);
      throw const DownloadCancelledException();
    }

    try {
      final initialUri = Uri.parse(manifestUrl);
      final initialPlaylist = await _fetchText(
        initialUri,
        headers,
        isCancelled: isCancelled,
      );

      final mediaResolution = await _resolveMediaPlaylist(
        baseUri: initialUri,
        content: initialPlaylist,
        headers: headers,
        maxHeight: maxHeight,
        isCancelled: isCancelled,
      );

      final parsedVideo = _parseMediaPlaylist(
        mediaUri: mediaResolution.uri,
        content: mediaResolution.content,
        segmentPrefix: 'seg_',
        mapPrefix: 'init_',
        keyPrefix: 'key_',
      );

      if (parsedVideo.segments.isEmpty) {
        throw const FormatException(
          'Nội dung tải xuống không hợp lệ hoặc đã hết hạn.',
        );
      }

      final allTargets = <_PlaylistSegmentTarget>[...parsedVideo.segments];
      final renditionFiles = <String, String>{};
      final masterRenditionTags = <String>[];

      if (mediaResolution.audioRendition != null) {
        final audio = mediaResolution.audioRendition!;
        final audioContent = await _fetchText(
          audio.uri,
          headers,
          isCancelled: isCancelled,
        );
        final parsedAudio = _parseMediaPlaylist(
          mediaUri: audio.uri,
          content: audioContent,
          segmentPrefix: 'aud_',
          mapPrefix: 'aud_init_',
          keyPrefix: 'aud_key_',
        );
        if (parsedAudio.segments.isNotEmpty) {
          allTargets.addAll(parsedAudio.segments);
          renditionFiles['audio.m3u8'] = parsedAudio.rewrittenContent;
          masterRenditionTags.add(
            _replaceUriAttribute(audio.originalTagLine, 'audio.m3u8'),
          );
        }
      }

      if (mediaResolution.subtitleRendition != null) {
        final subtitle = mediaResolution.subtitleRendition!;
        final subtitleContent = await _fetchText(
          subtitle.uri,
          headers,
          isCancelled: isCancelled,
        );
        final parsedSub = _parseMediaPlaylist(
          mediaUri: subtitle.uri,
          content: subtitleContent,
          segmentPrefix: 'sub_',
          mapPrefix: 'sub_init_',
          keyPrefix: 'sub_key_',
        );
        if (parsedSub.segments.isNotEmpty) {
          allTargets.addAll(parsedSub.segments);
          renditionFiles['subtitles.m3u8'] = parsedSub.rewrittenContent;
          masterRenditionTags.add(
            _replaceUriAttribute(subtitle.originalTagLine, 'subtitles.m3u8'),
          );
        }
      }

      final total = allTargets.length;
      var completed = 0;
      var nextIndex = 0;
      var stopped = false;
      var cancelledByUser = false;
      Object? firstError;
      StackTrace? firstStack;
      var commitChain = Future<void>.value();
      final progressWatch = onProgress == null ? null : (Stopwatch()..start());
      var hasEmittedProgress = false;

      void emitProgress(int done, int totalCount) {
        if (onProgress == null) return;
        final isFinal = totalCount > 0 && done >= totalCount;
        if (hasEmittedProgress &&
            !isFinal &&
            progressWatch!.elapsedMilliseconds < _progressThrottleMs) {
          return;
        }
        hasEmittedProgress = true;
        progressWatch!.reset();
        onProgress(done, totalCount);
      }

      Future<void> runSerializedCommit(Future<void> Function() action) {
        final completer = Completer<void>();
        commitChain = commitChain.then((_) async {
          try {
            await action();
            completer.complete();
          } catch (err, st) {
            completer.completeError(err, st);
          }
        });
        return completer.future;
      }

      Future<void> worker() async {
        while (!stopped) {
          final idx = nextIndex;
          if (idx >= allTargets.length) {
            return;
          }
          nextIndex = idx + 1;
          final target = allTargets[idx];
          final outFile = File(p.join(episodeDir.path, target.localFileName));

          if (await outFile.exists()) {
            final existingLen = await outFile.length();
            if (existingLen >= nonceLength + macLength) {
              await runSerializedCommit(() async {
                if (waitIfPaused != null) {
                  await waitIfPaused();
                }
                if (isCancelled?.call() == true) {
                  cancelledByUser = true;
                  stopped = true;
                  throw const DownloadCancelledException();
                }
                if (stopped) return;
                completed++;
                emitProgress(completed, total);
              });
              continue;
            }
          }

          if (waitIfPaused != null) {
            await waitIfPaused();
          }
          if (stopped) return;
          if (isCancelled?.call() == true) {
            cancelledByUser = true;
            stopped = true;
            throw const DownloadCancelledException();
          }

          final rawBytes = await _fetchBytes(
            target.remoteUri,
            headers,
            isCancelled: isCancelled,
          );
          if (stopped) return;
          final encrypted = await encryptBytes(rawBytes);

          await runSerializedCommit(() async {
            if (waitIfPaused != null) {
              await waitIfPaused();
            }
            if (stopped) return;
            if (isCancelled?.call() == true) {
              cancelledByUser = true;
              stopped = true;
              throw const DownloadCancelledException();
            }
            await _writeBytesAtomically(outFile, encrypted);
            completed++;
            emitProgress(completed, total);
          });
        }
      }

      final workerCount = allTargets.length < _maxConcurrentSegmentDownloads
          ? allTargets.length
          : _maxConcurrentSegmentDownloads;
      await Future.wait(
        List<Future<void>>.generate(
          workerCount,
          (_) => worker().catchError((Object err, StackTrace st) {
            stopped = true;
            if (err is DownloadCancelledException) {
              cancelledByUser = true;
            }
            if (firstError == null) {
              firstError = err;
              firstStack = st;
            }
          }),
        ),
      );
      await commitChain;

      if (cancelledByUser || isCancelled?.call() == true) {
        await _deletePartialDir(episodeDir);
        throw const DownloadCancelledException();
      }
      if (firstError != null) {
        await _cleanupOrphanedTempFiles(episodeDir);
        Error.throwWithStackTrace(firstError!, firstStack ?? StackTrace.current);
      }

      final playlistFile = File(p.join(episodeDir.path, 'playlist.m3u8'));
      if (renditionFiles.isEmpty) {
        await _writeStringAtomically(playlistFile, parsedVideo.rewrittenContent);
      } else {
        final videoPlaylistFile = File(p.join(episodeDir.path, 'video.m3u8'));
        await _writeStringAtomically(
          videoPlaylistFile,
          parsedVideo.rewrittenContent,
        );
        for (final entry in renditionFiles.entries) {
          await _writeStringAtomically(
            File(p.join(episodeDir.path, entry.key)),
            entry.value,
          );
        }
        final masterLines = <String>[
          '#EXTM3U',
          '#EXT-X-VERSION:3',
          ...masterRenditionTags,
          mediaResolution.streamInfTagLine ?? '#EXT-X-STREAM-INF:BANDWIDTH=1000000',
          'video.m3u8',
        ];
        await _writeStringAtomically(playlistFile, masterLines.join('\n'));
      }
      return playlistFile.path;
    } on DownloadCancelledException {
      await _deletePartialDir(episodeDir);
      rethrow;
    } catch (_) {
      await _cleanupOrphanedTempFiles(episodeDir);
      if (isCancelled?.call() == true) {
        await _deletePartialDir(episodeDir);
      }
      rethrow;
    }
  }

  Future<_Mp4ResumeCheckpoint?> _loadMp4Checkpoint(
    Directory episodeDir,
    String mediaUrl,
  ) async {
    final checkpointFile = File(p.join(episodeDir.path, 'mp4_checkpoint.json'));
    if (!await checkpointFile.exists()) return null;
    try {
      final decoded =
          jsonDecode(await checkpointFile.readAsString()) as Map<String, dynamic>;
      if (decoded['mediaUrl']?.toString() != mediaUrl) {
        return null;
      }
      final rawChunks = decoded['chunks'] as List<dynamic>? ?? const [];
      final chunks = <Map<String, Object>>[];
      var expectedOffset = 0;
      for (final item in rawChunks) {
        if (item is! Map) return null;
        final fileName = item['file']?.toString() ?? '';
        final offset = (item['offset'] as num?)?.toInt() ?? -1;
        final length = (item['length'] as num?)?.toInt() ?? -1;
        if (fileName.isEmpty || offset != expectedOffset || length <= 0) {
          return null;
        }
        final chunkFile = File(p.join(episodeDir.path, fileName));
        if (!await chunkFile.exists() ||
            await chunkFile.length() < nonceLength + macLength) {
          return null;
        }
        chunks.add({
          'file': fileName,
          'offset': offset,
          'length': length,
        });
        expectedOffset += length;
      }
      if (expectedOffset <= 0) return null;
      return _Mp4ResumeCheckpoint(
        writtenOffset: expectedOffset,
        chunkIndex: chunks.length,
        totalBytes: (decoded['totalBytes'] as num?)?.toInt() ?? 0,
        chunks: chunks,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveMp4Checkpoint(
    Directory episodeDir, {
    required String mediaUrl,
    required int totalBytes,
    required List<Map<String, Object>> chunks,
  }) async {
    final checkpointFile = File(p.join(episodeDir.path, 'mp4_checkpoint.json'));
    await _writeStringAtomically(
      checkpointFile,
      jsonEncode({
        'mediaUrl': mediaUrl,
        'totalBytes': totalBytes,
        'chunks': chunks,
      }),
    );
  }

  int _parseContentRangeTotal(String? header) {
    if (header == null || header.isEmpty) return 0;
    final slashIndex = header.lastIndexOf('/');
    if (slashIndex < 0 || slashIndex + 1 >= header.length) return 0;
    final raw = header.substring(slashIndex + 1).trim();
    if (raw == '*') return 0;
    return int.tryParse(raw) ?? 0;
  }

  Future<String> downloadAndEncryptMp4({
    required String episodeId,
    required String mediaUrl,
    Map<String, String> headers = const {},
    void Function(int completed, int total)? onProgress,
    bool Function()? isCancelled,
    Future<void> Function()? waitIfPaused,
  }) async {
    final safeEpisodeId = _beginEpisodeOp(episodeId);
    try {
      return await _downloadAndEncryptMp4Internal(
        episodeId: episodeId,
        mediaUrl: mediaUrl,
        headers: headers,
        onProgress: onProgress,
        isCancelled: isCancelled,
        waitIfPaused: waitIfPaused,
      );
    } finally {
      _endEpisodeOp(safeEpisodeId);
    }
  }

  Future<String> _downloadAndEncryptMp4Internal({
    required String episodeId,
    required String mediaUrl,
    Map<String, String> headers = const {},
    void Function(int completed, int total)? onProgress,
    bool Function()? isCancelled,
    Future<void> Function()? waitIfPaused,
  }) async {
    final episodeDir = await getEpisodeDirectory(episodeId);
    await _cleanupOrphanedTempFiles(episodeDir);
    if (isCancelled?.call() == true) {
      await _deletePartialDir(episodeDir);
      throw const DownloadCancelledException();
    }

    final uri = Uri.parse(mediaUrl);
    final checkpoint = await _loadMp4Checkpoint(episodeDir, mediaUrl);

    var chunkEntries = <Map<String, Object>>[...?checkpoint?.chunks];
    var chunkIndex = checkpoint?.chunkIndex ?? 0;
    var writtenOffset = checkpoint?.writtenOffset ?? 0;
    var receivedBytes = writtenOffset;

    final requestHeaders = Map<String, String>.from(headers);
    if (writtenOffset > 0) {
      requestHeaders[HttpHeaders.rangeHeader] = 'bytes=$writtenOffset-';
    }

    Future<http.StreamedResponse> sendMp4Request(
      Map<String, String> reqHeaders,
    ) async {
      final request = http.Request('GET', uri)..headers.addAll(reqHeaders);
      return _httpClient.send(request).timeout(const Duration(seconds: 60));
    }

    var streamed = await sendMp4Request(requestHeaders);
    if (streamed.statusCode == HttpStatus.requestedRangeNotSatisfiable &&
        writtenOffset > 0) {
      await streamed.stream.drain<void>().catchError((_) {});
      if (checkpoint != null &&
          checkpoint.totalBytes > 0 &&
          writtenOffset >= checkpoint.totalBytes) {
        final manifestFile = File(p.join(episodeDir.path, 'mp4_vault.json'));
        await _writeStringAtomically(
          manifestFile,
          jsonEncode({
            'totalBytes': writtenOffset,
            'chunkSize': mp4ChunkSizeBytes,
            'contentType': 'video/mp4',
            'chunks': chunkEntries,
          }),
        );
        final checkpointFile =
            File(p.join(episodeDir.path, 'mp4_checkpoint.json'));
        if (await checkpointFile.exists()) {
          await checkpointFile.delete();
        }
        onProgress?.call(writtenOffset, writtenOffset);
        return manifestFile.path;
      }
      chunkEntries = <Map<String, Object>>[];
      chunkIndex = 0;
      writtenOffset = 0;
      receivedBytes = 0;
      streamed = await sendMp4Request(headers);
    }

    if (streamed.statusCode == HttpStatus.ok && writtenOffset > 0) {
      chunkEntries = <Map<String, Object>>[];
      chunkIndex = 0;
      writtenOffset = 0;
      receivedBytes = 0;
    } else if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      await streamed.stream.drain<void>().catchError((_) {});
      throw HttpException(
        'Tải video thất bại (${streamed.statusCode})',
        uri: uri,
      );
    }

    final rangeTotal = _parseContentRangeTotal(
      streamed.headers[HttpHeaders.contentRangeHeader],
    );
    final totalHeaderBytes = streamed.statusCode == HttpStatus.partialContent
        ? (rangeTotal > 0
            ? rangeTotal
            : writtenOffset + (streamed.contentLength ?? 0))
        : (streamed.contentLength ?? 0);

    final buffer = BytesBuilder(copy: false);
    final progressWatch = onProgress == null ? null : (Stopwatch()..start());
    var hasEmittedProgress = false;

    void emitProgress(int done, int totalCount, {bool force = false}) {
      if (onProgress == null) return;
      if (!force &&
          hasEmittedProgress &&
          progressWatch!.elapsedMilliseconds < _progressThrottleMs) {
        return;
      }
      hasEmittedProgress = true;
      progressWatch!.reset();
      onProgress(done, totalCount);
    }

    var chunksSinceCheckpoint = 0;

    Future<void> flushPendingCheckpoint() async {
      if (chunksSinceCheckpoint <= 0 || chunkEntries.isEmpty) return;
      await _saveMp4Checkpoint(
        episodeDir,
        mediaUrl: mediaUrl,
        totalBytes: totalHeaderBytes,
        chunks: chunkEntries,
      );
      chunksSinceCheckpoint = 0;
    }

    Future<void> flushChunk(
      Uint8List plainChunk, {
      bool forceCheckpoint = false,
    }) async {
      final encrypted = await encryptBytes(plainChunk);
      final fileName = 'chunk_${chunkIndex.toString().padLeft(5, '0')}.enc';
      chunkIndex++;
      final outFile = File(p.join(episodeDir.path, fileName));
      await _writeBytesAtomically(outFile, encrypted);
      chunkEntries.add({
        'file': fileName,
        'offset': writtenOffset,
        'length': plainChunk.length,
      });
      writtenOffset += plainChunk.length;
      chunksSinceCheckpoint++;
      if (forceCheckpoint ||
          chunksSinceCheckpoint >= _mp4CheckpointBatchChunks) {
        await flushPendingCheckpoint();
      }
    }

    try {
      await for (final part in streamed.stream) {
        if (waitIfPaused != null) {
          await waitIfPaused();
        }
        if (isCancelled?.call() == true) {
          await _deletePartialDir(episodeDir);
          throw const DownloadCancelledException();
        }
        if (part.isEmpty) continue;

        buffer.add(part);
        receivedBytes += part.length;

        if (buffer.length >= mp4ChunkSizeBytes) {
          final accumulated = buffer.takeBytes();
          var pos = 0;
          while (accumulated.length - pos >= mp4ChunkSizeBytes) {
            if (waitIfPaused != null) {
              await waitIfPaused();
            }
            if (isCancelled?.call() == true) {
              await _deletePartialDir(episodeDir);
              throw const DownloadCancelledException();
            }
            await flushChunk(
              Uint8List.sublistView(accumulated, pos, pos + mp4ChunkSizeBytes),
            );
            pos += mp4ChunkSizeBytes;
          }
          if (pos < accumulated.length) {
            buffer.add(Uint8List.sublistView(accumulated, pos));
          }
        }

        if (totalHeaderBytes > 0) {
          emitProgress(
            receivedBytes,
            totalHeaderBytes,
            force: receivedBytes >= totalHeaderBytes,
          );
        } else {
          emitProgress(receivedBytes, receivedBytes);
        }
      }

      if (waitIfPaused != null) {
        await waitIfPaused();
      }
      if (isCancelled?.call() == true) {
        await _deletePartialDir(episodeDir);
        throw const DownloadCancelledException();
      }

      if (buffer.length > 0) {
        await flushChunk(buffer.takeBytes(), forceCheckpoint: true);
      } else if (chunksSinceCheckpoint > 0) {
        await flushPendingCheckpoint();
      }

      if (writtenOffset <= 0 || chunkEntries.isEmpty) {
        await _deletePartialDir(episodeDir);
        throw const FormatException('Tệp video tải xuống rỗng.');
      }

      final manifestFile = File(p.join(episodeDir.path, 'mp4_vault.json'));
      await _writeStringAtomically(
        manifestFile,
        jsonEncode({
          'totalBytes': writtenOffset,
          'chunkSize': mp4ChunkSizeBytes,
          'contentType': 'video/mp4',
          'chunks': chunkEntries,
        }),
      );

      final checkpointFile =
          File(p.join(episodeDir.path, 'mp4_checkpoint.json'));
      if (await checkpointFile.exists()) {
        await checkpointFile.delete();
      }

      emitProgress(writtenOffset, writtenOffset, force: true);
      return manifestFile.path;
    } on DownloadCancelledException {
      await _deletePartialDir(episodeDir);
      rethrow;
    } catch (_) {
      await _cleanupOrphanedTempFiles(episodeDir);
      if (isCancelled?.call() == true) {
        await _deletePartialDir(episodeDir);
      } else if (chunksSinceCheckpoint > 0 && chunkEntries.isNotEmpty) {
        try {
          await flushPendingCheckpoint();
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<void> _deletePartialDir(Directory episodeDir) async {
    if (await episodeDir.exists()) {
      await episodeDir.delete(recursive: true);
    }
  }

  Future<void> deleteVaultDirectory(String localManifestPath) async {
    final trimmed = localManifestPath.trim();
    if (trimmed.isEmpty) return;
    try {
      final asDir = Directory(trimmed);
      if (await asDir.exists()) {
        await asDir.delete(recursive: true);
        return;
      }
      final parentDir = File(trimmed).parent;
      final root = await _resolveVaultRootIfExists();
      if (root != null) {
        final normalizedRoot = p.normalize(root.path);
        final normalizedParent = p.normalize(parentDir.path);
        if (normalizedParent != normalizedRoot &&
            p.isWithin(normalizedRoot, normalizedParent) &&
            await parentDir.exists()) {
          await parentDir.delete(recursive: true);
          return;
        }
      }
      final manifestFile = File(trimmed);
      if (await manifestFile.exists()) {
        await manifestFile.delete();
      }
    } catch (_) {}
  }

  Future<VaultProxySession> startProxy({
    required String episodeId,
    required DateTime licenseExpiresAt,
    String? manifestPathOverride,
  }) async {
    if (!DateTime.now().toUtc().isBefore(licenseExpiresAt.toUtc())) {
      throw const VaultLicenseExpiredException(
        'Giấy phép phát ngoại tuyến đã hết hạn.',
      );
    }

    final Directory episodeDir;
    String playlistName;
    if (manifestPathOverride != null && manifestPathOverride.isNotEmpty) {
      final manifestFile = File(manifestPathOverride);
      episodeDir = manifestFile.parent;
      playlistName = p.basename(manifestFile.path);
    } else {
      episodeDir = await getEpisodeDirectory(episodeId);
      playlistName = 'playlist.m3u8';
    }

    final mp4VaultFile = File(p.join(episodeDir.path, 'mp4_vault.json'));
    final hasMp4Vault = await mp4VaultFile.exists();
    if (playlistName == 'mp4_vault.json' || hasMp4Vault) {
      playlistName = 'video.mp4';
    }

    final mp4MetadataCache = _Mp4VaultMetadataCache();
    if (hasMp4Vault) {
      mp4MetadataCache.metadata = await _loadMp4VaultMetadata(mp4VaultFile);
    }

    final token = _uuid.v4().replaceAll('-', '');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);

    server.listen((request) async {
      try {
        await _handleProxyRequest(
          request: request,
          expectedToken: token,
          expectedEpisodeId: episodeId,
          episodeDir: episodeDir,
          licenseExpiresAt: licenseExpiresAt,
          mp4MetadataCache: mp4MetadataCache,
        );
      } on SocketException {
        // Client closed connection mid-transfer.
      } on HttpException {
        // Client aborted HTTP transfer.
      } catch (_) {
        try {
          request.response.statusCode = HttpStatus.internalServerError;
          await request.response.close();
        } catch (_) {}
      }
    });

    final playlistUrl =
        'http://127.0.0.1:${server.port}/$token/$episodeId/$playlistName';

    return _DesktopVaultProxySession(
      playlistUrl: playlistUrl,
      token: token,
      server: server,
      mp4MetadataCache: mp4MetadataCache,
      onClose: () async {
        mp4MetadataCache.clear();
        await server.close(force: true);
      },
    );
  }

  static final RegExp _assHeaderPattern = RegExp(
    r'^\s*\[script info\]',
    caseSensitive: false,
    multiLine: true,
  );
  static final RegExp _srtTimingPattern = RegExp(
    r'\d{1,2}:\d{2}:\d{2},\d{3}\s*-->\s*\d{1,2}:\d{2}:\d{2},\d{3}',
  );
  static final RegExp _vttTimingPattern = RegExp(
    r'\d{1,2}:\d{2}(?::\d{2})?\.\d{3}\s*-->\s*\d{1,2}:\d{2}(?::\d{2})?\.\d{3}',
  );

  static String detectSubtitleExtension({
    required Uri uri,
    required String content,
  }) {
    final normalizedContent =
        content.replaceFirst(RegExp(r'^\uFEFF'), '').trimLeft();
    final upperHead = normalizedContent.length > 16
        ? normalizedContent.substring(0, 16).toUpperCase()
        : normalizedContent.toUpperCase();
    if (upperHead == 'WEBVTT' ||
        upperHead.startsWith('WEBVTT ') ||
        upperHead.startsWith('WEBVTT\t') ||
        upperHead.startsWith('WEBVTT\r') ||
        upperHead.startsWith('WEBVTT\n')) {
      return 'vtt';
    }
    final sniffWindow = normalizedContent.length > 4096
        ? normalizedContent.substring(0, 4096)
        : normalizedContent;
    if (_assHeaderPattern.hasMatch(sniffWindow)) {
      return 'ass';
    }
    if (_srtTimingPattern.hasMatch(sniffWindow)) {
      return 'srt';
    }
    if (_vttTimingPattern.hasMatch(sniffWindow)) {
      return 'vtt';
    }

    final lowerPath = uri.path.toLowerCase();
    if (lowerPath.endsWith('.ass') || lowerPath.endsWith('.ssa')) {
      return 'ass';
    }
    if (lowerPath.endsWith('.srt')) {
      return 'srt';
    }
    if (lowerPath.endsWith('.vtt')) {
      return 'vtt';
    }
    final queryFmt = uri.queryParameters['format']?.trim().toLowerCase();
    if (queryFmt == 'ass' || queryFmt == 'ssa') return 'ass';
    if (queryFmt == 'srt') return 'srt';
    if (queryFmt == 'vtt') return 'vtt';
    return 'vtt';
  }

  Future<String?> downloadOfflineSubtitle({
    required String episodeId,
    required String subtitleUrl,
    Map<String, String> headers = const {},
    String? language,
    bool Function()? isCancelled,
  }) async {
    final trimmed = subtitleUrl.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    final safeEpisodeId = _beginEpisodeOp(episodeId);
    try {
      final response = await _getWithRetry(
        uri,
        headers,
        timeout: const Duration(seconds: 20),
        errorPrefix: 'Tải phụ đề thất bại',
        isCancelled: isCancelled,
      );
      final content =
          utf8.decode(response.bodyBytes, allowMalformed: true).trim();
      if (content.isEmpty) return null;

      final episodeDir = await getEpisodeDirectory(episodeId);
      final sanitizedLang = (language ?? '')
          .trim()
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9_-]'), '');
      final ext = detectSubtitleExtension(uri: uri, content: content);
      final fileName = sanitizedLang.isEmpty
          ? 'subtitle.$ext'
          : 'subtitle_$sanitizedLang.$ext';
      final targetFile = File(p.join(episodeDir.path, fileName));
      await _writeStringAtomically(targetFile, content);
      return targetFile.path;
    } finally {
      _endEpisodeOp(safeEpisodeId);
    }
  }

  Future<void> deleteLocalFile(String? filePath) async {
    final trimmed = filePath?.trim() ?? '';
    if (trimmed.isEmpty) return;
    try {
      final file = File(trimmed);
      if (await file.exists()) {
        await file.delete();
      }
      final parentDir = file.parent;
      final root = await _resolveVaultRootIfExists();
      if (root != null && await parentDir.exists()) {
        final normalizedRoot = p.normalize(root.path);
        final normalizedParent = p.normalize(parentDir.path);
        if (normalizedParent != normalizedRoot &&
            p.isWithin(normalizedRoot, normalizedParent)) {
          final isEmpty = await parentDir.list(followLinks: false).isEmpty;
          if (isEmpty) {
            await parentDir.delete();
          }
        }
      }
    } catch (_) {}
  }

  Future<void> deleteEpisodeVault(String episodeId) async {
    final root = await getVaultRoot();
    final safeEpisodeId = p.basename(episodeId);
    final dir = Directory(p.join(root.path, safeEpisodeId));
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  Future<int> calculateTotalVaultSizeBytes() async {
    try {
      final root = await _resolveVaultRootIfExists();
      if (root == null) return 0;
      return await _sumDirectorySizeBytes(root);
    } on FileSystemException {
      return 0;
    }
  }

  Future<int> calculateEpisodeSizeBytes(String episodeId) async {
    try {
      final root = await _resolveVaultRootIfExists();
      if (root == null) return 0;
      final safeEpisodeId = p.basename(episodeId);
      final dir = Directory(p.join(root.path, safeEpisodeId));
      return await _sumDirectorySizeBytes(dir);
    } on FileSystemException {
      return 0;
    }
  }

  Future<int> pruneOrphanVaultDirectories(Set<String> validEpisodeIds) async {
    try {
      final root = await _resolveVaultRootIfExists();
      if (root == null) return 0;
      final safeValid = validEpisodeIds
          .map((id) => p.basename(id.trim()))
          .where((id) => id.isNotEmpty)
          .toSet();
      var pruned = 0;
      await for (final entity in root.list(followLinks: false)) {
        if (entity is! Directory) continue;
        final dirName = p.basename(entity.path);
        if (dirName.isEmpty || dirName.startsWith('.')) continue;
        if (safeValid.contains(dirName)) continue;
        if ((_activeEpisodeOps[dirName] ?? 0) > 0) continue;
        try {
          await entity.delete(recursive: true);
          pruned += 1;
        } catch (_) {}
      }
      return pruned;
    } on FileSystemException {
      return 0;
    }
  }

  Future<Directory?> _resolveVaultRootIfExists() async {
    if (_vaultRootProvider != null) {
      final dir = await _vaultRootProvider();
      return await dir.exists() ? dir : null;
    }
    final supportDir = await getApplicationSupportDirectory();
    final vaultDir = Directory(p.join(supportDir.path, 'offline_vault'));
    return await vaultDir.exists() ? vaultDir : null;
  }

  Future<int> _sumDirectorySizeBytes(Directory dir) async {
    try {
      if (!await dir.exists()) return 0;
      var total = 0;
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) {
          try {
            final stat = await entity.stat();
            if (stat.size > 0) {
              total += stat.size;
            }
          } on FileSystemException {
            // Skip transient or unreadable files.
          }
        }
      }
      return total;
    } on FileSystemException {
      return 0;
    }
  }

  String _contentTypeForDecryptedSegment(String fileName, Uint8List bytes) {
    if (fileName.startsWith('key_') || fileName.contains('_key_')) {
      return 'application/octet-stream';
    }
    if (fileName.startsWith('init_') || fileName.contains('_init_')) {
      return 'video/mp4';
    }
    if (fileName.startsWith('sub_')) {
      return 'text/vtt; charset=utf-8';
    }
    if (fileName.startsWith('aud_')) {
      if (bytes.isNotEmpty && bytes[0] == 0x47) {
        return 'video/mp2t';
      }
      return 'audio/mp4';
    }
    return 'video/mp2t';
  }

  Future<void> _handleProxyRequest({
    required HttpRequest request,
    required String expectedToken,
    required String expectedEpisodeId,
    required Directory episodeDir,
    required DateTime licenseExpiresAt,
    required _Mp4VaultMetadataCache mp4MetadataCache,
  }) async {
    final segments = request.uri.pathSegments;
    if (segments.length != 3) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final reqToken = segments[0];
    final reqEpisodeId = segments[1];
    final fileName = segments[2];

    if (reqToken != expectedToken ||
        reqEpisodeId != expectedEpisodeId ||
        p.basename(fileName) != fileName) {
      request.response.statusCode = HttpStatus.forbidden;
      await request.response.close();
      return;
    }

    if (!DateTime.now().toUtc().isBefore(licenseExpiresAt.toUtc())) {
      request.response.statusCode = HttpStatus.forbidden;
      request.response.write('Offline license expired');
      await request.response.close();
      return;
    }

    if (fileName == 'video.mp4') {
      final mp4VaultFile = File(p.join(episodeDir.path, 'mp4_vault.json'));
      if (mp4MetadataCache.metadata != null || await mp4VaultFile.exists()) {
        await _handleMp4ProxyRequest(
          request: request,
          episodeDir: episodeDir,
          mp4VaultFile: mp4VaultFile,
          metadataCache: mp4MetadataCache,
        );
        return;
      }
    }

    final targetFile = File(p.join(episodeDir.path, fileName));
    if (!await targetFile.exists()) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    if (fileName.endsWith('.m3u8')) {
      final playlistBytes = await targetFile.readAsBytes();
      request.response.statusCode = HttpStatus.ok;
      request.response.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/vnd.apple.mpegurl',
      );
      request.response.add(playlistBytes);
      await request.response.close();
      return;
    }

    final encryptedBytes = await targetFile.readAsBytes();
    final decrypted = await decryptBytes(encryptedBytes);

    request.response.statusCode = HttpStatus.ok;
    request.response.headers.set(
      HttpHeaders.contentTypeHeader,
      _contentTypeForDecryptedSegment(fileName, decrypted),
    );
    request.response.contentLength = decrypted.length;
    request.response.add(decrypted);
    await request.response.close();
  }

  Future<_Mp4VaultMetadata> _loadMp4VaultMetadata(File mp4VaultFile) async {
    final decoded =
        jsonDecode(await mp4VaultFile.readAsString()) as Map<String, dynamic>;
    final totalBytes = (decoded['totalBytes'] as num).toInt();
    final contentType = (decoded['contentType'] as String?) ?? 'video/mp4';
    final rawChunks = decoded['chunks'] as List<dynamic>;
    final chunks = rawChunks
        .map((c) => _Mp4VaultChunk.fromJson(c as Map<String, dynamic>))
        .toList(growable: false);
    final rawChunkSize = (decoded['chunkSize'] as num?)?.toInt() ?? 0;
    final chunkSize = rawChunkSize > 0
        ? rawChunkSize
        : (chunks.isNotEmpty && chunks.first.length > 0
            ? chunks.first.length
            : mp4ChunkSizeBytes);
    return _Mp4VaultMetadata(
      totalBytes: totalBytes,
      chunkSize: chunkSize,
      contentType: contentType,
      chunks: chunks,
    );
  }

  Future<_Mp4VaultMetadata> _getOrLoadMp4VaultMetadata(
    File mp4VaultFile,
    _Mp4VaultMetadataCache cache,
  ) {
    final cached = cache.metadata;
    if (cached != null) {
      return Future<_Mp4VaultMetadata>.value(cached);
    }
    final inFlight = cache.loadingFuture;
    if (inFlight != null) {
      return inFlight;
    }
    final future = _loadMp4VaultMetadata(mp4VaultFile).then((meta) {
      cache.metadata = meta;
      return meta;
    }).whenComplete(() {
      cache.loadingFuture = null;
    });
    cache.loadingFuture = future;
    return future;
  }

  Future<void> _handleMp4ProxyRequest({
    required HttpRequest request,
    required Directory episodeDir,
    required File mp4VaultFile,
    required _Mp4VaultMetadataCache metadataCache,
  }) async {
    final metadata = await _getOrLoadMp4VaultMetadata(
      mp4VaultFile,
      metadataCache,
    );
    final totalBytes = metadata.totalBytes;
    final chunkSize = metadata.chunkSize;
    final contentType = metadata.contentType;
    final chunks = metadata.chunks;

    request.response.bufferOutput = false;
    request.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    request.response.headers.set(HttpHeaders.contentTypeHeader, contentType);

    if (totalBytes <= 0) {
      request.response.statusCode = HttpStatus.ok;
      request.response.contentLength = 0;
      await request.response.close();
      return;
    }

    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    var start = 0;
    var end = totalBytes - 1;

    if (rangeHeader != null && rangeHeader.trim().isNotEmpty) {
      final parsedRange = _parseByteRange(rangeHeader, totalBytes);
      if (parsedRange == null) {
        request.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */$totalBytes',
        );
        await request.response.close();
        return;
      }
      start = parsedRange.$1;
      end = parsedRange.$2;
      request.response.statusCode = HttpStatus.partialContent;
      request.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$totalBytes',
      );
      request.response.contentLength = end - start + 1;
    } else {
      request.response.statusCode = HttpStatus.ok;
      request.response.contentLength = totalBytes;
    }

    if (request.method.toUpperCase() == 'HEAD') {
      await request.response.close();
      return;
    }

    if (chunks.isNotEmpty) {
      var startIndex =
          chunkSize > 0 ? (start ~/ chunkSize).clamp(0, chunks.length - 1) : 0;
      while (startIndex > 0 && chunks[startIndex].offset > start) {
        startIndex--;
      }
      while (startIndex < chunks.length &&
          chunks[startIndex].offset + chunks[startIndex].length - 1 < start) {
        startIndex++;
      }

      var clientDisconnected = false;
      unawaited(
        request.response.done.then(
          (_) => clientDisconnected = true,
          onError: (_) => clientDisconnected = true,
        ),
      );

      var wroteAnyBytes = false;
      try {
        for (var i = startIndex; i < chunks.length; i++) {
          if (clientDisconnected) {
            break;
          }
          final chunk = chunks[i];
          final chunkStart = chunk.offset;
          if (chunkStart > end) {
            break;
          }
          final chunkEnd = chunkStart + chunk.length - 1;
          if (chunkEnd < start) {
            continue;
          }

          final chunkFile = File(p.join(episodeDir.path, chunk.file));
          if (!await chunkFile.exists()) {
            if (!wroteAnyBytes) {
              request.response.statusCode = HttpStatus.notFound;
            }
            await request.response.close();
            return;
          }

          final decrypted = await decryptBytes(await chunkFile.readAsBytes());
          if (clientDisconnected) {
            break;
          }
          final sliceStart = start > chunkStart ? start - chunkStart : 0;
          final sliceEnd =
              end < chunkEnd ? (end - chunkStart + 1) : decrypted.length;
          if (sliceEnd > sliceStart) {
            request.response.add(
              Uint8List.sublistView(decrypted, sliceStart, sliceEnd),
            );
            wroteAnyBytes = true;
            await request.response.flush();
          }
        }
      } on SocketException {
        return;
      } on HttpException {
        return;
      } on StateError {
        return;
      }
    }

    try {
      await request.response.close();
    } on SocketException {
      // Client closed socket before close completed.
    } on HttpException {
      // Client aborted HTTP transfer.
    } on StateError {
      // Response stream already closed.
    }
  }

  (int, int)? _parseByteRange(String header, int totalBytes) {
    final trimmed = header.trim().toLowerCase();
    if (!trimmed.startsWith('bytes=')) return null;
    final spec = trimmed.substring(6).split(',').first.trim();
    final dashIndex = spec.indexOf('-');
    if (dashIndex < 0) return null;

    final startPart = spec.substring(0, dashIndex).trim();
    final endPart = spec.substring(dashIndex + 1).trim();

    if (startPart.isEmpty) {
      final suffixLen = int.tryParse(endPart);
      if (suffixLen == null || suffixLen <= 0) return null;
      final start = (totalBytes - suffixLen).clamp(0, totalBytes - 1);
      return (start, totalBytes - 1);
    }

    final start = int.tryParse(startPart);
    if (start == null || start < 0 || start >= totalBytes) return null;

    final end = endPart.isEmpty
        ? totalBytes - 1
        : (int.tryParse(endPart) ?? -1).clamp(0, totalBytes - 1);
    if (endPart.isNotEmpty && int.tryParse(endPart) == null) return null;
    if (end < start) return null;
    return (start, end);
  }

  Map<String, String> _parseHlsAttributes(String tagLine) {
    final colonIdx = tagLine.indexOf(':');
    if (colonIdx < 0 || colonIdx + 1 >= tagLine.length) return const {};
    final attrPart = tagLine.substring(colonIdx + 1);
    final attrs = <String, String>{};
    final regex = RegExp(r'([A-Z0-9-]+)=("([^"]*)"|([^,]*))');
    for (final match in regex.allMatches(attrPart)) {
      final key = match.group(1)?.trim().toUpperCase();
      final value = (match.group(3) ?? match.group(4) ?? '').trim();
      if (key != null && key.isNotEmpty) {
        attrs[key] = value;
      }
    }
    return attrs;
  }

  String _replaceUriAttribute(String tagLine, String localPlaylistName) {
    final uriRegex = RegExp(r'URI="([^"]+)"');
    if (uriRegex.hasMatch(tagLine)) {
      return tagLine.replaceFirst(uriRegex, 'URI="$localPlaylistName"');
    }
    return '$tagLine,URI="$localPlaylistName"';
  }

  _HlsMediaRendition? _selectPreferredRendition(
    List<_HlsMediaRendition> candidates, {
    String? preferredGroupId,
  }) {
    if (candidates.isEmpty) return null;
    var pool = candidates;
    if (preferredGroupId != null && preferredGroupId.isNotEmpty) {
      final groupMatches = candidates
          .where((c) => c.groupId == preferredGroupId)
          .toList(growable: false);
      if (groupMatches.isNotEmpty) {
        pool = groupMatches;
      }
    }

    for (final item in pool) {
      final lang = item.language.toLowerCase();
      if (item.isDefault && (lang == 'vi' || lang.startsWith('vi-') || lang == 'vie')) {
        return item;
      }
    }
    for (final item in pool) {
      final lang = item.language.toLowerCase();
      if (lang == 'vi' || lang.startsWith('vi-') || lang == 'vie') {
        return item;
      }
    }
    for (final item in pool) {
      if (item.isDefault) return item;
    }
    return pool.first;
  }

  static _HlsStreamVariant _pickPreferredVariant(
    List<_HlsStreamVariant> variants, {
    int? maxHeight,
  }) {
    if (maxHeight != null && maxHeight > 0) {
      final withResolution =
          variants.where((v) => v.height != null).toList(growable: false);
      if (withResolution.isNotEmpty) {
        final eligible = withResolution
            .where((v) => v.height! <= maxHeight)
            .toList(growable: false);
        if (eligible.isNotEmpty) {
          var best = eligible.first;
          for (final candidate in eligible.skip(1)) {
            if (candidate.bandwidth > best.bandwidth ||
                (candidate.bandwidth == best.bandwidth &&
                    candidate.height! >= best.height!)) {
              best = candidate;
            }
          }
          return best;
        }
        var lowest = withResolution.first;
        for (final candidate in withResolution.skip(1)) {
          if (candidate.bandwidth < lowest.bandwidth ||
              (candidate.bandwidth == lowest.bandwidth &&
                  candidate.height! < lowest.height!)) {
            lowest = candidate;
          }
        }
        return lowest;
      }
    }

    var best = variants.first;
    for (final candidate in variants.skip(1)) {
      if (candidate.bandwidth >= best.bandwidth) {
        best = candidate;
      }
    }
    return best;
  }

  Future<_ResolvedPlaylist> _resolveMediaPlaylist({
    required Uri baseUri,
    required String content,
    required Map<String, String> headers,
    int? maxHeight,
    bool Function()? isCancelled,
  }) async {
    final lines = const LineSplitter().convert(content);
    final variants = <_HlsStreamVariant>[];
    final audioRenditions = <_HlsMediaRendition>[];
    final subtitleRenditions = <_HlsMediaRendition>[];
    final bandwidthRegex = RegExp(r'BANDWIDTH=(\d+)');
    final resolutionRegex =
        RegExp(r'RESOLUTION=(\d+)x(\d+)', caseSensitive: false);

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.startsWith('#EXT-X-MEDIA:')) {
        final attrs = _parseHlsAttributes(line);
        final type = attrs['TYPE']?.toUpperCase() ?? '';
        final rawUri = attrs['URI']?.trim() ?? '';
        if (rawUri.isNotEmpty && (type == 'AUDIO' || type == 'SUBTITLES')) {
          final rendition = _HlsMediaRendition(
            type: type,
            groupId: attrs['GROUP-ID'] ?? '',
            language: attrs['LANGUAGE'] ?? '',
            isDefault: attrs['DEFAULT']?.toUpperCase() == 'YES',
            uri: baseUri.resolve(rawUri),
            originalTagLine: line,
          );
          if (type == 'AUDIO') {
            audioRenditions.add(rendition);
          } else {
            subtitleRenditions.add(rendition);
          }
        }
        continue;
      }

      if (line.startsWith('#EXT-X-STREAM-INF:')) {
        final bwMatch = bandwidthRegex.firstMatch(line);
        final bw = bwMatch != null ? int.tryParse(bwMatch.group(1)!) ?? 0 : 0;
        final resMatch = resolutionRegex.firstMatch(line);
        final height =
            resMatch != null ? int.tryParse(resMatch.group(2)!) : null;

        for (var j = i + 1; j < lines.length; j++) {
          final nextLine = lines[j].trim();
          if (nextLine.isEmpty || nextLine.startsWith('#')) continue;
          variants.add(
            _HlsStreamVariant(
              uri: nextLine,
              streamInfTagLine: line,
              bandwidth: bw,
              height: height,
            ),
          );
          break;
        }
      }
    }

    if (variants.isNotEmpty) {
      final selected = _pickPreferredVariant(variants, maxHeight: maxHeight);
      final streamAttrs = _parseHlsAttributes(selected.streamInfTagLine);
      final audioRendition = _selectPreferredRendition(
        audioRenditions,
        preferredGroupId: streamAttrs['AUDIO'],
      );
      final subtitleRendition = _selectPreferredRendition(
        subtitleRenditions,
        preferredGroupId: streamAttrs['SUBTITLES'],
      );
      final variantUri = baseUri.resolve(selected.uri);
      final variantContent = await _fetchText(
        variantUri,
        headers,
        isCancelled: isCancelled,
      );
      return _ResolvedPlaylist(
        uri: variantUri,
        content: variantContent,
        streamInfTagLine: selected.streamInfTagLine,
        audioRendition: audioRendition,
        subtitleRendition: subtitleRendition,
      );
    }

    return _ResolvedPlaylist(uri: baseUri, content: content);
  }

  bool _isRetryableStatus(int statusCode) =>
      statusCode == 429 || (statusCode >= 500 && statusCode < 600);

  bool _isRetryableException(Object error) =>
      error is SocketException ||
      error is TimeoutException ||
      error is http.ClientException ||
      error is HandshakeException;

  Future<http.Response> _getWithRetry(
    Uri uri,
    Map<String, String> headers, {
    required Duration timeout,
    required String errorPrefix,
    bool Function()? isCancelled,
  }) async {
    for (var attempt = 0; attempt <= _retryDelays.length; attempt++) {
      if (isCancelled?.call() == true) {
        throw const DownloadCancelledException();
      }
      try {
        final response =
            await _httpClient.get(uri, headers: headers).timeout(timeout);
        if (response.statusCode >= 200 && response.statusCode < 300) {
          return response;
        }
        if (_isRetryableStatus(response.statusCode) &&
            attempt < _retryDelays.length) {
          await Future<void>.delayed(_retryDelays[attempt]);
          continue;
        }
        throw HttpException(
          '$errorPrefix (${response.statusCode})',
          uri: uri,
        );
      } on DownloadCancelledException {
        rethrow;
      } catch (err) {
        if (_isRetryableException(err) && attempt < _retryDelays.length) {
          await Future<void>.delayed(_retryDelays[attempt]);
          continue;
        }
        rethrow;
      }
    }
    throw HttpException(errorPrefix, uri: uri);
  }

  Future<String> _fetchText(
    Uri uri,
    Map<String, String> headers, {
    bool Function()? isCancelled,
  }) async {
    final response = await _getWithRetry(
      uri,
      headers,
      timeout: const Duration(seconds: 30),
      errorPrefix: 'Tải playlist thất bại',
      isCancelled: isCancelled,
    );
    return utf8.decode(response.bodyBytes);
  }

  Future<Uint8List> _fetchBytes(
    Uri uri,
    Map<String, String> headers, {
    bool Function()? isCancelled,
  }) async {
    final response = await _getWithRetry(
      uri,
      headers,
      timeout: const Duration(seconds: 60),
      errorPrefix: 'Tải phân đoạn thất bại',
      isCancelled: isCancelled,
    );
    return response.bodyBytes;
  }
}

class _PlaylistSegmentTarget {
  const _PlaylistSegmentTarget({
    required this.remoteUri,
    required this.localFileName,
  });

  final Uri remoteUri;
  final String localFileName;
}

class _ParsedMediaPlaylist {
  const _ParsedMediaPlaylist({
    required this.rewrittenContent,
    required this.segments,
  });

  final String rewrittenContent;
  final List<_PlaylistSegmentTarget> segments;
}

class _HlsMediaRendition {
  const _HlsMediaRendition({
    required this.type,
    required this.groupId,
    required this.language,
    required this.isDefault,
    required this.uri,
    required this.originalTagLine,
  });

  final String type;
  final String groupId;
  final String language;
  final bool isDefault;
  final Uri uri;
  final String originalTagLine;
}

class _HlsStreamVariant {
  const _HlsStreamVariant({
    required this.uri,
    required this.streamInfTagLine,
    required this.bandwidth,
    this.height,
  });

  final String uri;
  final String streamInfTagLine;
  final int bandwidth;
  final int? height;
}

class _ResolvedPlaylist {
  const _ResolvedPlaylist({
    required this.uri,
    required this.content,
    this.streamInfTagLine,
    this.audioRendition,
    this.subtitleRendition,
  });

  final Uri uri;
  final String content;
  final String? streamInfTagLine;
  final _HlsMediaRendition? audioRendition;
  final _HlsMediaRendition? subtitleRendition;
}

class _Mp4ResumeCheckpoint {
  const _Mp4ResumeCheckpoint({
    required this.writtenOffset,
    required this.chunkIndex,
    required this.totalBytes,
    required this.chunks,
  });

  final int writtenOffset;
  final int chunkIndex;
  final int totalBytes;
  final List<Map<String, Object>> chunks;
}

class _Mp4VaultChunk {
  const _Mp4VaultChunk({
    required this.file,
    required this.offset,
    required this.length,
  });

  final String file;
  final int offset;
  final int length;

  factory _Mp4VaultChunk.fromJson(Map<String, dynamic> json) {
    return _Mp4VaultChunk(
      file: json['file'] as String,
      offset: (json['offset'] as num).toInt(),
      length: (json['length'] as num).toInt(),
    );
  }
}

class _Mp4VaultMetadata {
  const _Mp4VaultMetadata({
    required this.totalBytes,
    required this.chunkSize,
    required this.contentType,
    required this.chunks,
  });

  final int totalBytes;
  final int chunkSize;
  final String contentType;
  final List<_Mp4VaultChunk> chunks;
}

class _Mp4VaultMetadataCache {
  _Mp4VaultMetadata? metadata;
  Future<_Mp4VaultMetadata>? loadingFuture;

  void clear() {
    metadata = null;
    loadingFuture = null;
  }
}

class _DesktopVaultProxySession extends VaultProxySession {
  const _DesktopVaultProxySession({
    required super.playlistUrl,
    required super.token,
    required this._mp4MetadataCache,
    super.server,
    super.onClose,
  });

  final _Mp4VaultMetadataCache _mp4MetadataCache;

  @override
  Future<void> close() async {
    _mp4MetadataCache.clear();
    await super.close();
  }
}
