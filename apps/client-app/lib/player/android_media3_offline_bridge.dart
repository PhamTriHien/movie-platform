import 'package:flutter/services.dart';

class AndroidMedia3OfflineProgressEvent {
  const AndroidMedia3OfflineProgressEvent({
    required this.id,
    required this.status,
    required this.progressPercent,
    required this.bytesDownloaded,
    required this.contentLength,
  });

  final String id;
  final String status;
  final int progressPercent;
  final int bytesDownloaded;
  final int contentLength;

  factory AndroidMedia3OfflineProgressEvent.fromMap(Map<dynamic, dynamic> map) {
    return AndroidMedia3OfflineProgressEvent(
      id: (map['id'] as String?) ?? '',
      status: (map['status'] as String?) ?? 'queued',
      progressPercent: (map['progressPercent'] as num?)?.toInt() ?? 0,
      bytesDownloaded: (map['bytesDownloaded'] as num?)?.toInt() ?? 0,
      contentLength: (map['contentLength'] as num?)?.toInt() ?? -1,
    );
  }
}

class AndroidMedia3OfflineDownloadResult {
  const AndroidMedia3OfflineDownloadResult({
    required this.id,
    required this.localManifestPath,
    required this.status,
    this.keySetId,
    this.progressPercent = 0,
  });

  final String id;
  final String localManifestPath;
  final String status;
  final String? keySetId;
  final int progressPercent;

  factory AndroidMedia3OfflineDownloadResult.fromMap(Map<dynamic, dynamic> map) {
    return AndroidMedia3OfflineDownloadResult(
      id: map['id'] as String,
      localManifestPath: (map['localManifestPath'] as String?) ?? '',
      status: (map['status'] as String?) ?? 'queued',
      keySetId: map['keySetId'] as String?,
      progressPercent: (map['progressPercent'] as num?)?.toInt() ?? 0,
    );
  }
}

class AndroidMedia3OfflineBridge {
  static const MethodChannel _channel = MethodChannel(
    'com.movieplatform/media3_offline',
  );
  static const EventChannel _eventsChannel = EventChannel(
    'com.movieplatform/media3_offline_events',
  );

  Stream<AndroidMedia3OfflineProgressEvent>? _progressStream;

  Stream<AndroidMedia3OfflineProgressEvent> get progressStream {
    return _progressStream ??= _eventsChannel
        .receiveBroadcastStream()
        .where((event) => event is Map<dynamic, dynamic>)
        .map(
          (event) => AndroidMedia3OfflineProgressEvent.fromMap(
            event as Map<dynamic, dynamic>,
          ),
        );
  }

  Future<AndroidMedia3OfflineDownloadResult> enqueueDownload({
    required String id,
    required String manifestUrl,
    required String title,
    String streamType = 'hls',
    String? drmLicenseUrl,
    String? drmToken,
    int? maxHeight,
  }) async {
    final result = await _channel.invokeMapMethod<dynamic, dynamic>(
      'enqueueDownload',
      {
        'id': id,
        'manifestUrl': manifestUrl,
        'title': title,
        'streamType': streamType,
        'drmLicenseUrl': drmLicenseUrl,
        'drmToken': drmToken,
        if (maxHeight != null && maxHeight > 0) 'maxHeight': maxHeight,
      },
    );
    if (result == null) {
      throw PlatformException(
        code: 'null_result',
        message: 'Không nhận được phản hồi từ trình tải xuống thiết bị.',
      );
    }
    return AndroidMedia3OfflineDownloadResult.fromMap(result);
  }

  Future<List<AndroidMedia3OfflineDownloadResult>> listDownloads() async {
    final rawList = await _channel.invokeListMethod<dynamic>('listDownloads');
    if (rawList == null) return const [];
    return rawList
        .whereType<Map<dynamic, dynamic>>()
        .map(AndroidMedia3OfflineDownloadResult.fromMap)
        .toList(growable: false);
  }

  Future<void> removeDownload(String id) async {
    await _channel.invokeMethod<void>('removeDownload', {'id': id});
  }

  Future<int> getStorageBytes() async {
    final bytes = await _channel.invokeMethod<num>('getStorageBytes');
    return bytes?.toInt() ?? 0;
  }

  Future<void> pauseDownload(String id) async {
    await _channel.invokeMethod<void>('pauseDownload', {'id': id});
  }

  Future<void> resumeDownload(String id) async {
    await _channel.invokeMethod<void>('resumeDownload', {'id': id});
  }

  Future<bool> setWifiOnly(bool enabled) async {
    final updated = await _channel.invokeMethod<bool>(
      'setWifiOnly',
      {'enabled': enabled},
    );
    return updated ?? false;
  }
}
