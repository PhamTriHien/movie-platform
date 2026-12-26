import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/platform/platform_info.dart';
import '../../domain/models/offline_models.dart';
import '../../domain/models/title_models.dart';
import '../../domain/ports/auth_session_port.dart';
import '../../offline/desktop_offline_vault.dart';
import '../../player/android_media3_offline_bridge.dart';
import '../services/api_client.dart';
import '../services/local_offline_db.dart';

class PreparedOfflinePlayback {
  const PreparedOfflinePlayback({
    required this.uri,
    required this.streamType,
    this.drmLicenseUrl,
    this.drmToken,
    this.offlineKeySetId,
    this.vaultSession,
    this.localSubtitlePath,
    this.subtitleLanguage,
    this.subtitleLabel,
  });

  final String uri;
  final String streamType;
  final String? drmLicenseUrl;
  final String? drmToken;
  final String? offlineKeySetId;
  final VaultProxySession? vaultSession;
  final String? localSubtitlePath;
  final String? subtitleLanguage;
  final String? subtitleLabel;
}

class OfflineWifiOnlyException implements Exception {
  const OfflineWifiOnlyException([this.message = defaultMessage]);

  static const String defaultMessage =
      'Đang bật chế độ Chỉ tải qua Wi-Fi. Hãy kết nối Wi-Fi để tải xuống.';

  final String message;

  @override
  String toString() => message;
}

class PendingDownloadQueueEntry {
  const PendingDownloadQueueEntry({
    required this.episodeId,
    required this.titleSlug,
    required this.titleName,
    required this.episodeTitle,
    this.posterUrl,
    this.maxHeight,
    this.subtitleUrl,
    this.subtitleLanguage,
    this.subtitleLabel,
    required this.queuedAt,
  });

  final String episodeId;
  final String titleSlug;
  final String titleName;
  final String episodeTitle;
  final String? posterUrl;
  final int? maxHeight;
  final String? subtitleUrl;
  final String? subtitleLanguage;
  final String? subtitleLabel;
  final DateTime queuedAt;

  Map<String, dynamic> toJson() => {
        'episodeId': episodeId,
        'titleSlug': titleSlug,
        'titleName': titleName,
        'episodeTitle': episodeTitle,
        'posterUrl': posterUrl,
        if (maxHeight != null && maxHeight! > 0) 'maxHeight': maxHeight,
        if (subtitleUrl != null && subtitleUrl!.trim().isNotEmpty)
          'subtitleUrl': subtitleUrl!.trim(),
        if (subtitleLanguage != null && subtitleLanguage!.trim().isNotEmpty)
          'subtitleLanguage': subtitleLanguage!.trim(),
        if (subtitleLabel != null && subtitleLabel!.trim().isNotEmpty)
          'subtitleLabel': subtitleLabel!.trim(),
        'queuedAt': queuedAt.toUtc().toIso8601String(),
      };

  factory PendingDownloadQueueEntry.fromJson(Map<String, dynamic> json) {
    final rawSubUrl = json['subtitleUrl']?.toString().trim();
    final rawSubLang = json['subtitleLanguage']?.toString().trim();
    final rawSubLabel = json['subtitleLabel']?.toString().trim();
    return PendingDownloadQueueEntry(
      episodeId: (json['episodeId'] ?? '').toString(),
      titleSlug: (json['titleSlug'] ?? '').toString(),
      titleName: (json['titleName'] ?? '').toString(),
      episodeTitle: (json['episodeTitle'] ?? '').toString(),
      posterUrl: json['posterUrl']?.toString(),
      maxHeight: (json['maxHeight'] as num?)?.toInt(),
      subtitleUrl:
          rawSubUrl != null && rawSubUrl.isNotEmpty ? rawSubUrl : null,
      subtitleLanguage:
          rawSubLang != null && rawSubLang.isNotEmpty ? rawSubLang : null,
      subtitleLabel:
          rawSubLabel != null && rawSubLabel.isNotEmpty ? rawSubLabel : null,
      queuedAt:
          DateTime.tryParse(json['queuedAt']?.toString() ?? '')?.toUtc() ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }
}

class OfflineRepository {
  OfflineRepository({
    required this._apiClient,
    required this._authSession,
    required this._localDb,
    required this._desktopVault,
    required this._androidBridge,
    this.isUnmeteredNetworkCheck,
    @visibleForTesting this.isAndroidOverride,
  }) {
    if (_isAndroid) {
      _androidProgressSub = _androidBridge.progressStream.listen(
        _onAndroidProgressEvent,
      );
    }
  }

  final ApiClient _apiClient;
  final AuthSessionPort _authSession;
  final LocalOfflineStore _localDb;
  final DesktopOfflineVault _desktopVault;
  final AndroidMedia3OfflineBridge _androidBridge;
  final Future<bool> Function()? isUnmeteredNetworkCheck;
  final bool? isAndroidOverride;

  bool get _isAndroid => isAndroidOverride ?? PlatformInfo.isAndroid;

  static const MethodChannel _windowControlsChannel = MethodChannel(
    'com.movieplatform/window_controls',
  );
  static const int _progressThrottleMs = 150;
  static const String _pendingQueueStorageKey = 'pending_download_queue_v1';
  static const String _appSettingsStorageKey = 'app_settings_v1';

  static int? maxHeightForQuality(String? quality) {
    switch (quality?.trim().toLowerCase()) {
      case '480p':
        return 480;
      case '720p':
        return 720;
      case '1080p':
        return 1080;
      default:
        return null;
    }
  }

  Future<Map<String, dynamic>> _readPersistedSettingsMap() async {
    try {
      final raw = await _localDb.getSetting(_appSettingsStorageKey);
      if (raw == null || raw.isEmpty) return const {};
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return const {};
  }

  Future<bool> isWifiOnlyEnabled() async {
    final settings = await _readPersistedSettingsMap();
    return settings['downloadOnWifiOnly'] == true;
  }

  Future<String> getDefaultDownloadQuality() async {
    final settings = await _readPersistedSettingsMap();
    final raw = settings['downloadQuality']?.toString().trim().toLowerCase();
    if (raw == '480p' || raw == '720p' || raw == '1080p' || raw == 'auto') {
      return raw!;
    }
    return 'auto';
  }

  Future<bool> isSmartDownloadsEnabled() async {
    final settings = await _readPersistedSettingsMap();
    return settings['smartDownloadsEnabled'] == true;
  }

  Future<bool> isUnmeteredNetwork() async {
    final override = isUnmeteredNetworkCheck;
    if (override != null) {
      return override();
    }
    if (!_isAndroid) {
      return true;
    }
    try {
      final unmetered = await _windowControlsChannel.invokeMethod<bool>(
        'isUnmeteredNetwork',
      );
      return unmetered ?? true;
    } on MissingPluginException {
      return true;
    } on PlatformException {
      return true;
    }
  }

  Future<void> _enforceWifiOnlyGuard() async {
    final wifiOnly = await isWifiOnlyEnabled();
    if (_isAndroid) {
      try {
        await _androidBridge.setWifiOnly(wifiOnly);
      } catch (_) {}
    }
    if (!wifiOnly) return;
    final unmetered = await isUnmeteredNetwork();
    if (!unmetered) {
      throw const OfflineWifiOnlyException();
    }
  }

  final ValueNotifier<Map<String, ActiveDownloadTask>> activeDownloads =
      ValueNotifier(const {});
  final ValueNotifier<Map<String, String>> downloadErrors =
      ValueNotifier(const {});
  final ValueNotifier<String?> lastDownloadError = ValueNotifier<String?>(null);

  final Set<String> _cancelledEpisodeIds = {};
  final Map<String, Completer<void>> _pauseCompleters = {};
  final Map<String, String> _androidDownloadIdsByEpisode = {};
  final Map<String, String> _episodeIdsByAndroidDownload = {};
  final Map<String, Stopwatch> _androidProgressWatches = {};
  StreamSubscription<AndroidMedia3OfflineProgressEvent>? _androidProgressSub;

  void dispose() {
    _androidProgressSub?.cancel();
    _androidProgressWatches.clear();
    activeDownloads.dispose();
    downloadErrors.dispose();
    lastDownloadError.dispose();
  }

  void _setDownloadError(String episodeId, String message) {
    final next = Map<String, String>.from(downloadErrors.value);
    next[episodeId] = message;
    downloadErrors.value = Map.unmodifiable(next);
    lastDownloadError.value = message;
  }

  void clearDownloadError(String episodeId) {
    if (!downloadErrors.value.containsKey(episodeId)) return;
    final next = Map<String, String>.from(downloadErrors.value)
      ..remove(episodeId);
    downloadErrors.value = Map.unmodifiable(next);
    if (next.isEmpty) {
      lastDownloadError.value = null;
    }
  }

  Future<List<PendingDownloadQueueEntry>> listPendingDownloadQueue() async {
    final raw = await _localDb.getSetting(_pendingQueueStorageKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map(
              (item) => PendingDownloadQueueEntry.fromJson(
                Map<String, dynamic>.from(item),
              ),
            )
            .where((entry) => entry.episodeId.isNotEmpty)
            .toList(growable: false);
      }
    } catch (_) {}
    return const [];
  }

  Future<void> _savePendingDownloadQueue(
    List<PendingDownloadQueueEntry> entries,
  ) async {
    await _localDb.setSetting(
      _pendingQueueStorageKey,
      jsonEncode(entries.map((e) => e.toJson()).toList(growable: false)),
    );
  }

  Future<void> _upsertPendingQueueEntries(
    List<PendingDownloadQueueEntry> newEntries,
  ) async {
    if (newEntries.isEmpty) return;
    final existing = await listPendingDownloadQueue();
    final byEpisodeId = <String, PendingDownloadQueueEntry>{
      for (final item in existing) item.episodeId: item,
    };
    for (final entry in newEntries) {
      byEpisodeId[entry.episodeId] = entry;
    }
    await _savePendingDownloadQueue(byEpisodeId.values.toList(growable: false));
  }

  Future<void> _removeFromPendingQueue(String episodeId) async {
    final existing = await listPendingDownloadQueue();
    final remaining = existing
        .where((item) => item.episodeId != episodeId)
        .toList(growable: false);
    if (remaining.length != existing.length) {
      await _savePendingDownloadQueue(remaining);
    }
  }

  Future<void> clearPendingDownloadQueue() =>
      _savePendingDownloadQueue(const []);

  void _onAndroidProgressEvent(AndroidMedia3OfflineProgressEvent event) {
    final episodeId = _episodeIdsByAndroidDownload[event.id];
    if (episodeId == null) return;
    final current = activeDownloads.value[episodeId];

    if (event.status == 'completed' ||
        event.status == 'failed' ||
        event.status == 'removing') {
      _episodeIdsByAndroidDownload.remove(event.id);
      _androidDownloadIdsByEpisode.remove(episodeId);
      _androidProgressWatches.remove(episodeId);
      _removeTask(episodeId);
      if (event.status == 'completed') {
        clearDownloadError(episodeId);
        unawaited(_removeFromPendingQueue(episodeId));
        unawaited(
          _localDb.updateStatus(
            id: event.id,
            status: OfflineDownloadStatus.active,
            progressPercent: 100,
          ),
        );
      } else if (event.status == 'failed') {
        unawaited(
          _localDb.updateStatus(
            id: event.id,
            status: OfflineDownloadStatus.failed,
            progressPercent: event.progressPercent.clamp(0, 99),
          ),
        );
        final label = current != null && current.episodeTitle.isNotEmpty
            ? '${current.titleName} - ${current.episodeTitle}'
            : 'tập phim';
        _setDownloadError(
          episodeId,
          'Tải xuống "$label" thất bại. Vui lòng kiểm tra kết nối và thử lại.',
        );
      } else if (event.status == 'removing') {
        unawaited(_removeFromPendingQueue(episodeId));
      }
      return;
    }

    final clampedPercent = event.progressPercent.clamp(0, 99);
    final nextProgress = (clampedPercent / 100.0).clamp(0.0, 0.99);
    final nextPaused = event.status == 'stopped';
    final watch = _androidProgressWatches[episodeId];
    final isBoundary = watch == null ||
        clampedPercent <= 0 ||
        (current != null && nextPaused != current.isPaused);
    if (!isBoundary && watch.elapsedMilliseconds < _progressThrottleMs) {
      return;
    }
    (_androidProgressWatches[episodeId] ??= Stopwatch())
      ..reset()
      ..start();
    unawaited(
      _localDb.updateStatus(
        id: event.id,
        status: OfflineDownloadStatus.downloading,
        progressPercent: clampedPercent,
      ),
    );
    if (current != null) {
      _setTask(
        current.copyWith(
          progress: nextProgress,
          isPaused: nextPaused,
        ),
      );
    }
  }

  void _setTask(ActiveDownloadTask task) {
    final next = Map<String, ActiveDownloadTask>.from(activeDownloads.value);
    next[task.episodeId] = task;
    activeDownloads.value = Map.unmodifiable(next);
  }

  void _removeTask(String episodeId) {
    _androidProgressWatches.remove(episodeId);
    if (!activeDownloads.value.containsKey(episodeId)) return;
    final next = Map<String, ActiveDownloadTask>.from(activeDownloads.value)
      ..remove(episodeId);
    activeDownloads.value = Map.unmodifiable(next);
  }

  Future<void> pauseDownload(String episodeId) async {
    final existing = activeDownloads.value[episodeId];
    if (existing == null || existing.isCancelling || existing.isPaused) return;
    if (_isAndroid) {
      final downloadId = _androidDownloadIdsByEpisode[episodeId] ??
          (await _localDb.getByEpisodeId(episodeId))?.id;
      if (downloadId != null) {
        await _androidBridge.pauseDownload(downloadId);
      }
    } else {
      _pauseCompleters.putIfAbsent(episodeId, Completer<void>.new);
    }
    final latest = activeDownloads.value[episodeId];
    if (latest != null) {
      _setTask(latest.copyWith(isPaused: true));
    }
  }

  Future<void> resumeDownload(String episodeId) async {
    final existing = activeDownloads.value[episodeId];
    if (existing == null || existing.isCancelling || !existing.isPaused) return;
    if (_isAndroid) {
      final downloadId = _androidDownloadIdsByEpisode[episodeId] ??
          (await _localDb.getByEpisodeId(episodeId))?.id;
      if (downloadId != null) {
        await _androidBridge.resumeDownload(downloadId);
      }
    } else {
      final completer = _pauseCompleters.remove(episodeId);
      if (completer != null && !completer.isCompleted) {
        completer.complete();
      }
    }
    final latest = activeDownloads.value[episodeId];
    if (latest != null) {
      _setTask(latest.copyWith(isPaused: false));
    }
  }

  void cancelDownload(String episodeId) {
    _cancelledEpisodeIds.add(episodeId);
    unawaited(_removeFromPendingQueue(episodeId));
    final completer = _pauseCompleters.remove(episodeId);
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    final existing = activeDownloads.value[episodeId];
    if (existing != null && !existing.isCancelling) {
      _setTask(existing.copyWith(isCancelling: true));
    }
    if (_isAndroid) {
      final downloadId = _androidDownloadIdsByEpisode.remove(episodeId);
      if (downloadId != null) {
        _episodeIdsByAndroidDownload.remove(downloadId);
        unawaited(_androidBridge.removeDownload(downloadId).catchError((_) {}));
        _removeTask(episodeId);
      }
    }
  }

  Future<void> enqueueBatchDownload({
    required TitleDetail title,
    required List<EpisodeItem> episodes,
    int? maxHeight,
    bool useDefaultQualityIfNull = true,
  }) async {
    if (PlatformInfo.isWeb) {
      throw UnsupportedError(
        'Tính năng tải xem ngoại tuyến chỉ khả dụng trên ứng dụng Windows và Android.',
      );
    }
    await _enforceWifiOnlyGuard();

    final effectiveMaxHeight = (maxHeight != null && maxHeight > 0)
        ? maxHeight
        : (useDefaultQualityIfNull
            ? maxHeightForQuality(await getDefaultDownloadQuality())
            : null);

    final existingRecords = await _localDb.listDownloads();
    final downloadedIds = existingRecords
        .where(
          (r) =>
              r.status == OfflineDownloadStatus.active &&
              r.progressPercent >= 100,
        )
        .map((r) => r.episodeId)
        .toSet();

    final pending = episodes
        .where(
          (ep) =>
              !downloadedIds.contains(ep.id) &&
              !activeDownloads.value.containsKey(ep.id),
        )
        .toList(growable: false);

    if (pending.isEmpty) return;

    final queuedAt = DateTime.now().toUtc();
    await _upsertPendingQueueEntries(
      pending
          .map(
            (ep) => PendingDownloadQueueEntry(
              episodeId: ep.id,
              titleSlug: title.slug,
              titleName: title.title,
              episodeTitle: ep.title,
              posterUrl: title.posterUrl,
              maxHeight: effectiveMaxHeight,
              queuedAt: queuedAt,
            ),
          )
          .toList(growable: false),
    );

    for (final ep in pending) {
      _cancelledEpisodeIds.remove(ep.id);
      clearDownloadError(ep.id);
      _setTask(
        ActiveDownloadTask(
          episodeId: ep.id,
          titleSlug: title.slug,
          titleName: title.title,
          episodeTitle: ep.title,
          posterUrl: title.posterUrl,
          progress: 0.0,
        ),
      );
    }

    for (final ep in pending) {
      if (_cancelledEpisodeIds.contains(ep.id)) {
        _cancelledEpisodeIds.remove(ep.id);
        await _removeFromPendingQueue(ep.id);
        _removeTask(ep.id);
        continue;
      }
      try {
        await authorizeAndDownload(
          title: title,
          episode: ep,
          maxHeight: effectiveMaxHeight,
          useDefaultQualityIfNull: false,
        );
        await _removeFromPendingQueue(ep.id);
      } on DownloadCancelledException {
        await _removeFromPendingQueue(ep.id);
        _removeTask(ep.id);
      } on OfflineWifiOnlyException {
        _removeTask(ep.id);
        rethrow;
      } catch (_) {
        _removeTask(ep.id);
      }
    }
  }

  Future<int> resumePendingDownloadQueue({int? maxHeight}) async {
    if (PlatformInfo.isWeb) return 0;
    final queued = await listPendingDownloadQueue();
    if (queued.isEmpty) return 0;

    await _enforceWifiOnlyGuard();

    final existingRecords = await _localDb.listDownloads();
    final downloadedIds = existingRecords
        .where(
          (r) =>
              r.status == OfflineDownloadStatus.active &&
              r.progressPercent >= 100,
        )
        .map((r) => r.episodeId)
        .toSet();

    final remaining = <PendingDownloadQueueEntry>[];
    for (final entry in queued) {
      if (downloadedIds.contains(entry.episodeId)) {
        await _removeFromPendingQueue(entry.episodeId);
        continue;
      }
      if (activeDownloads.value.containsKey(entry.episodeId)) {
        continue;
      }
      remaining.add(entry);
    }
    if (remaining.isEmpty) return 0;

    var resumed = 0;
    for (final entry in remaining) {
      final episode = EpisodeItem(
        id: entry.episodeId,
        slug: entry.episodeId,
        episodeNumber: 1,
        title: entry.episodeTitle.isNotEmpty ? entry.episodeTitle : 'Tập phim',
        durationSeconds: 0,
        isFreePreview: false,
        drmProtected: false,
      );
      final title = TitleDetail(
        id: entry.titleSlug,
        slug: entry.titleSlug,
        type: TitleType.series,
        title: entry.titleName.isNotEmpty ? entry.titleName : entry.titleSlug,
        posterUrl: entry.posterUrl,
        genres: const [],
        seasons: const [],
        episodes: [episode],
      );
      var resolvedSubUrl = entry.subtitleUrl?.trim();
      var resolvedSubLang = entry.subtitleLanguage?.trim();
      var resolvedSubLabel = entry.subtitleLabel?.trim();
      if (resolvedSubUrl == null || resolvedSubUrl.isEmpty) {
        final preferredSub = await _fetchPreferredEpisodeSubtitle(
          episodeId: entry.episodeId,
          titleSlug: entry.titleSlug,
          titleDetail: title,
        );
        if (preferredSub != null) {
          resolvedSubUrl = preferredSub.url;
          resolvedSubLang = preferredSub.languageCode;
          resolvedSubLabel = preferredSub.label;
        }
      }
      try {
        await authorizeAndDownload(
          title: title,
          episode: episode,
          maxHeight: maxHeight ?? entry.maxHeight,
          subtitleUrl: resolvedSubUrl,
          subtitleLanguage: resolvedSubLang,
          subtitleLabel: resolvedSubLabel,
        );
        await _removeFromPendingQueue(entry.episodeId);
        resumed++;
      } on DownloadCancelledException {
        await _removeFromPendingQueue(entry.episodeId);
      } on OfflineWifiOnlyException {
        rethrow;
      } catch (e) {
        _setDownloadError(entry.episodeId, e.toString());
      }
    }
    return resumed;
  }

  static SubtitleTrack? selectPreferredSubtitleTrack(
    List<SubtitleTrack> tracks,
  ) {
    final valid = tracks
        .where((track) => track.url.trim().isNotEmpty)
        .toList(growable: false);
    if (valid.isEmpty) return null;
    bool isVi(SubtitleTrack track) {
      final lang = track.languageCode.trim().toLowerCase();
      return lang == 'vi' || lang.startsWith('vi-') || lang == 'vie';
    }

    for (final track in valid) {
      if (track.isDefault && isVi(track)) return track;
    }
    for (final track in valid) {
      if (isVi(track)) return track;
    }
    for (final track in valid) {
      if (track.isDefault) return track;
    }
    return valid.first;
  }

  SubtitleTrack? _extractMetadataSubtitle(
    TitleDetail? titleDetail,
    String episodeId,
  ) {
    if (titleDetail == null || titleDetail.seoMeta.isEmpty) return null;
    Object? raw;
    final perEpisode = titleDetail.seoMeta['episodeSubtitles'];
    if (perEpisode is Map && perEpisode[episodeId] is List) {
      raw = perEpisode[episodeId];
    } else if (titleDetail.seoMeta['subtitles'] is List) {
      raw = titleDetail.seoMeta['subtitles'];
    }
    if (raw is! List) return null;
    final parsed = <SubtitleTrack>[];
    for (final item in raw) {
      if (item is! Map) continue;
      try {
        final track = SubtitleTrack.fromJson(Map<String, dynamic>.from(item));
        final resolvedUrl = _apiClient.resolveApiUrl(track.url).trim();
        if (resolvedUrl.isEmpty) continue;
        parsed.add(
          SubtitleTrack(
            id: track.id,
            languageCode: track.languageCode,
            label: track.label,
            format: track.format,
            url: resolvedUrl,
            isDefault: track.isDefault,
          ),
        );
      } catch (_) {}
    }
    return selectPreferredSubtitleTrack(parsed);
  }

  Future<SubtitleTrack?> _fetchPreferredEpisodeSubtitle({
    required String episodeId,
    String? titleSlug,
    TitleDetail? titleDetail,
  }) async {
    final fromMeta = _extractMetadataSubtitle(titleDetail, episodeId);
    if (fromMeta != null) return fromMeta;
    final cleanEpisodeId = episodeId.trim();
    if (cleanEpisodeId.isEmpty) return null;
    final params = <String, String>{};
    final cleanSlug = (titleSlug ?? titleDetail?.slug)?.trim();
    if (cleanSlug != null && cleanSlug.isNotEmpty) {
      params['titleSlug'] = cleanSlug;
    }
    final titleText = titleDetail?.title.trim();
    if (titleText != null && titleText.isNotEmpty) {
      params['title'] = titleText;
    }
    final originalTitle = titleDetail?.originalTitle?.trim();
    if (originalTitle != null && originalTitle.isNotEmpty) {
      params['originalTitle'] = originalTitle;
    }
    final countryName = titleDetail?.countryName?.trim();
    if (countryName != null && countryName.isNotEmpty) {
      params['countryName'] = countryName;
    }
    if (titleDetail != null && titleDetail.genres.isNotEmpty) {
      final joined = titleDetail.genres
          .map((g) => g.name.trim())
          .where((g) => g.isNotEmpty)
          .join(',');
      if (joined.isNotEmpty) {
        params['genres'] = joined;
      }
    }
    try {
      final json = await _apiClient.getJson(
        '/v1/playback/subtitles/episode/${Uri.encodeComponent(cleanEpisodeId)}',
        queryParameters: params.isNotEmpty ? params : null,
        timeout: const Duration(seconds: 10),
      );
      if (json is! Map) return null;
      final raw = json['subtitles'];
      if (raw is! List) return null;
      final tracks = <SubtitleTrack>[];
      for (final item in raw) {
        if (item is! Map) continue;
        try {
          final parsed =
              SubtitleTrack.fromJson(Map<String, dynamic>.from(item));
          final resolvedUrl = _apiClient.resolveApiUrl(parsed.url).trim();
          if (resolvedUrl.isEmpty) continue;
          tracks.add(
            SubtitleTrack(
              id: parsed.id,
              languageCode: parsed.languageCode,
              label: parsed.label,
              format: parsed.format,
              url: resolvedUrl,
              isDefault: parsed.isDefault,
            ),
          );
        } catch (_) {}
      }
      return selectPreferredSubtitleTrack(tracks);
    } catch (_) {
      return null;
    }
  }

  Future<bool> handleSmartDownloadOnCompleted({
    required String completedEpisodeId,
    EpisodeItem? nextEpisode,
    TitleDetail? titleDetail,
    String? subtitleUrl,
    String? subtitleLanguage,
    String? subtitleLabel,
  }) async {
    if (PlatformInfo.isWeb) return false;
    var didAct = false;

    final completedRecord = await _localDb.getByEpisodeId(completedEpisodeId);
    if (completedRecord != null) {
      await removeDownload(completedRecord);
      didAct = true;
    }

    if (nextEpisode == null ||
        titleDetail == null ||
        !nextEpisode.supportsDownload) {
      return didAct;
    }

    final existingNext = await _localDb.getByEpisodeId(nextEpisode.id);
    if (existingNext != null &&
        existingNext.status == OfflineDownloadStatus.active &&
        existingNext.progressPercent >= 100) {
      return didAct;
    }
    if (activeDownloads.value.containsKey(nextEpisode.id)) {
      return didAct;
    }

    final wifiOnly = await isWifiOnlyEnabled();
    if (_isAndroid) {
      try {
        await _androidBridge.setWifiOnly(wifiOnly);
      } catch (_) {}
    }
    if (wifiOnly && !(await isUnmeteredNetwork())) {
      return didAct;
    }

    try {
      final defaultMaxHeight =
          maxHeightForQuality(await getDefaultDownloadQuality());
      var resolvedSubUrl = subtitleUrl?.trim();
      var resolvedSubLang = subtitleLanguage?.trim();
      var resolvedSubLabel = subtitleLabel?.trim();
      if (resolvedSubUrl == null || resolvedSubUrl.isEmpty) {
        final preferredSub = await _fetchPreferredEpisodeSubtitle(
          episodeId: nextEpisode.id,
          titleSlug: titleDetail.slug,
          titleDetail: titleDetail,
        );
        if (preferredSub != null) {
          resolvedSubUrl = preferredSub.url;
          resolvedSubLang = preferredSub.languageCode;
          resolvedSubLabel = preferredSub.label;
        }
      }
      await authorizeAndDownload(
        title: titleDetail,
        episode: nextEpisode,
        maxHeight: defaultMaxHeight,
        useDefaultQualityIfNull: false,
        subtitleUrl: resolvedSubUrl,
        subtitleLanguage: resolvedSubLang,
        subtitleLabel: resolvedSubLabel,
      );
      return true;
    } catch (_) {
      return didAct;
    }
  }

  bool _isSameApiOrigin(Uri candidate) {
    final apiUri = Uri.tryParse(_apiClient.resolveApiUrl('/'));
    if (apiUri == null || !apiUri.hasScheme) return false;
    return candidate.scheme == apiUri.scheme &&
        candidate.host == apiUri.host &&
        candidate.port == apiUri.port;
  }

  Future<LocalOfflineRecord> authorizeAndDownload({
    required TitleDetail title,
    required EpisodeItem episode,
    int? maxHeight,
    bool useDefaultQualityIfNull = true,
    void Function(int completed, int total)? onProgress,
    String? subtitleUrl,
    String? subtitleLanguage,
    String? subtitleLabel,
  }) async {
    if (PlatformInfo.isWeb) {
      throw UnsupportedError(
        'Tính năng tải xem ngoại tuyến chỉ khả dụng trên ứng dụng Windows và Android.',
      );
    }
    await _enforceWifiOnlyGuard();

    final effectiveMaxHeight = (maxHeight != null && maxHeight > 0)
        ? maxHeight
        : (useDefaultQualityIfNull
            ? maxHeightForQuality(await getDefaultDownloadQuality())
            : null);

    _cancelledEpisodeIds.remove(episode.id);
    clearDownloadError(episode.id);
    _setTask(
      ActiveDownloadTask(
        episodeId: episode.id,
        titleSlug: title.slug,
        titleName: title.title,
        episodeTitle: episode.title,
        posterUrl: title.posterUrl,
        progress: 0.0,
      ),
    );

    try {
      final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
      final platform = _authSession.getPlatformName();
      final drmMode = _isAndroid
          ? OfflineDrmMode.widevineOffline
          : OfflineDrmMode.desktopAes256;

      final json = await _apiClient.postJson(
        '/v1/offline/authorize',
        body: {
          'episodeId': episode.id,
          'titleSlug': title.slug,
          'deviceFingerprint': fingerprint,
          'platform': platform,
          'deviceName': _authSession.getDeviceName(),
          'drmMode': drmMode.value,
        },
      );

      if (_cancelledEpisodeIds.contains(episode.id)) {
        throw const DownloadCancelledException();
      }

      final authItem = OfflineDownloadItem.fromJson(json as Map<String, dynamic>);
      final manifestUrl = authItem.manifestUrl;
      if (manifestUrl == null || manifestUrl.isEmpty) {
        throw const ApiException(
          statusCode: 422,
          message: 'Máy chủ không trả về đường dẫn phát để tải xuống.',
        );
      }

      final streamType = inferOfflineStreamType(
        streamType: authItem.streamType,
        urlOrPath: manifestUrl,
      );

      String localManifestPath;
      String? offlineKeySetId;
      int progressPercent = 0;
      OfflineDownloadStatus recordStatus = authItem.status;
      var keepActiveAfterReturn = false;
      String? persistedAndroidRowId;
      var androidEnqueued = false;

      try {
      if (_isAndroid) {
        final initialRecord = LocalOfflineRecord(
          id: authItem.id,
          episodeId: episode.id,
          titleSlug: title.slug,
          titleName: title.title,
          episodeTitle: episode.title,
          posterUrl: title.posterUrl,
          localManifestPath: manifestUrl,
          drmMode: authItem.drmMode,
          licenseExpiresAt: authItem.licenseExpiresAt,
          status: OfflineDownloadStatus.downloading,
          progressPercent: 0,
          streamType: streamType,
          drmLicenseUrl: authItem.drmLicenseUrl,
          drmToken: authItem.drmToken,
          createdAt: authItem.createdAt,
        );
        await _localDb.upsertDownload(initialRecord);
        persistedAndroidRowId = authItem.id;
        _androidDownloadIdsByEpisode[episode.id] = authItem.id;
        _episodeIdsByAndroidDownload[authItem.id] = episode.id;
        final result = await _androidBridge.enqueueDownload(
          id: authItem.id,
          manifestUrl: manifestUrl,
          title: '${title.title} - ${episode.title}',
          streamType: streamType,
          drmLicenseUrl: authItem.drmLicenseUrl,
          drmToken: authItem.drmToken,
          maxHeight: effectiveMaxHeight,
        );
        androidEnqueued = true;
        if (_cancelledEpisodeIds.contains(episode.id)) {
          throw const DownloadCancelledException();
        }
        localManifestPath = result.localManifestPath.isNotEmpty
            ? result.localManifestPath
            : manifestUrl;
        offlineKeySetId = result.keySetId;
        if (result.status == 'completed') {
          recordStatus = OfflineDownloadStatus.active;
          progressPercent = 100;
          keepActiveAfterReturn = false;
        } else if (result.status == 'failed') {
          recordStatus = OfflineDownloadStatus.failed;
          progressPercent = result.progressPercent.clamp(0, 99);
          keepActiveAfterReturn = false;
        } else {
          recordStatus = OfflineDownloadStatus.downloading;
          progressPercent = 0;
          keepActiveAfterReturn = true;
        }
      } else {
        final token = await _authSession.getValidAccessToken();
        final headers = <String, String>{
          if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
        };
        Future<void> waitIfPaused() async {
          final completer = _pauseCompleters[episode.id];
          if (completer != null && !completer.isCompleted) {
            await completer.future;
          }
        }

        final progressWatch = Stopwatch()..start();
        var hasEmittedProgress = false;

        void handleProgress(int completed, int total) {
          final isFinal = total > 0 && completed >= total;
          if (hasEmittedProgress &&
              !isFinal &&
              completed > 0 &&
              progressWatch.elapsedMilliseconds < _progressThrottleMs) {
            return;
          }
          hasEmittedProgress = true;
          progressWatch.reset();
          if (total > 0) {
            final currentTask = activeDownloads.value[episode.id];
            if (currentTask != null) {
              _setTask(
                currentTask.copyWith(
                  progress: (completed / total).clamp(0.0, 1.0),
                ),
              );
            }
          }
          onProgress?.call(completed, total);
        }

        if (streamType == 'mp4') {
          localManifestPath = await _desktopVault.downloadAndEncryptMp4(
            episodeId: episode.id,
            mediaUrl: manifestUrl,
            headers: headers,
            isCancelled: () => _cancelledEpisodeIds.contains(episode.id),
            waitIfPaused: waitIfPaused,
            onProgress: handleProgress,
          );
        } else {
          localManifestPath = await _desktopVault.downloadAndEncryptHls(
            episodeId: episode.id,
            manifestUrl: manifestUrl,
            headers: headers,
            maxHeight: effectiveMaxHeight,
            isCancelled: () => _cancelledEpisodeIds.contains(episode.id),
            waitIfPaused: waitIfPaused,
            onProgress: handleProgress,
          );
        }
        progressPercent = 100;
      }

      String? localSubtitlePath;
      final trimmedSubUrl = subtitleUrl?.trim() ?? '';
      if (trimmedSubUrl.isNotEmpty && !PlatformInfo.isWeb) {
        final resolvedSubUrl = _apiClient.resolveApiUrl(trimmedSubUrl);
        final subUri = Uri.tryParse(resolvedSubUrl);
        final subHeaders = <String, String>{};
        if (subUri != null && _isSameApiOrigin(subUri)) {
          final token = await _authSession.getValidAccessToken();
          if (token != null && token.isNotEmpty) {
            subHeaders['Authorization'] = 'Bearer $token';
          }
        }
        try {
          localSubtitlePath = await _desktopVault.downloadOfflineSubtitle(
            episodeId: episode.id,
            subtitleUrl: resolvedSubUrl,
            headers: subHeaders,
            language: subtitleLanguage,
            isCancelled: () => _cancelledEpisodeIds.contains(episode.id),
          );
        } on DownloadCancelledException {
          rethrow;
        } catch (_) {
          localSubtitlePath = null;
        }
      }

      if (_cancelledEpisodeIds.contains(episode.id)) {
        if (localSubtitlePath != null) {
          await _desktopVault.deleteLocalFile(localSubtitlePath);
        }
        if (!_isAndroid) {
          await _desktopVault.deleteEpisodeVault(episode.id);
        }
        throw const DownloadCancelledException();
      }

      if (_isAndroid && persistedAndroidRowId != null) {
        final latest = await _localDb.getById(persistedAndroidRowId);
        if (latest != null) {
          if (latest.status == OfflineDownloadStatus.active ||
              latest.status == OfflineDownloadStatus.failed) {
            recordStatus = latest.status;
            progressPercent = latest.progressPercent;
            keepActiveAfterReturn = false;
          } else if (latest.progressPercent > progressPercent) {
            progressPercent = latest.progressPercent;
          }
          offlineKeySetId ??= latest.offlineKeySetId;
        }
      }

      final normalizedSubLang = subtitleLanguage?.trim();
      final normalizedSubLabel = subtitleLabel?.trim();
      final record = LocalOfflineRecord(
        id: authItem.id,
        episodeId: episode.id,
        titleSlug: title.slug,
        titleName: title.title,
        episodeTitle: episode.title,
        posterUrl: title.posterUrl,
        localManifestPath: localManifestPath,
        drmMode: authItem.drmMode,
        licenseExpiresAt: authItem.licenseExpiresAt,
        status: recordStatus,
        progressPercent: progressPercent,
        streamType: streamType,
        drmLicenseUrl: authItem.drmLicenseUrl,
        drmToken: authItem.drmToken,
        offlineKeySetId: offlineKeySetId,
        localSubtitlePath: localSubtitlePath,
        subtitleLanguage: localSubtitlePath != null &&
                normalizedSubLang != null &&
                normalizedSubLang.isNotEmpty
            ? normalizedSubLang
            : null,
        subtitleLabel: localSubtitlePath != null &&
                normalizedSubLabel != null &&
                normalizedSubLabel.isNotEmpty
            ? normalizedSubLabel
            : null,
        createdAt: authItem.createdAt,
      );

      await _localDb.upsertDownload(record);
      if (!keepActiveAfterReturn) {
        _androidDownloadIdsByEpisode.remove(episode.id);
        _episodeIdsByAndroidDownload.remove(authItem.id);
        _removeTask(episode.id);
        await _removeFromPendingQueue(episode.id);
      }
      return record;
      } catch (err) {
        if (persistedAndroidRowId != null &&
            (!androidEnqueued || err is DownloadCancelledException)) {
          if (androidEnqueued) {
            try {
              await _androidBridge.removeDownload(persistedAndroidRowId);
            } catch (_) {}
          }
          try {
            await _localDb.deleteDownload(persistedAndroidRowId);
          } catch (_) {}
        }
        rethrow;
      }
    } catch (_) {
      final downloadId = _androidDownloadIdsByEpisode.remove(episode.id);
      if (downloadId != null) {
        _episodeIdsByAndroidDownload.remove(downloadId);
      }
      _removeTask(episode.id);
      rethrow;
    } finally {
      _pauseCompleters.remove(episode.id);
      _cancelledEpisodeIds.remove(episode.id);
    }
  }

  Future<List<LocalOfflineRecord>> syncAndListDownloads() async {
    var localItems = await _localDb.listDownloads();

    if (_authSession.isSignedIn) {
      try {
        final rawRemote = await _apiClient.getJson('/v1/offline/downloads');
        final remoteItems = (rawRemote as List<dynamic>)
            .map((e) => OfflineDownloadItem.fromJson(e as Map<String, dynamic>))
            .toList(growable: false);
        final remoteById = {for (final item in remoteItems) item.id: item};

        for (final local in localItems) {
          final remote = remoteById[local.id];
          if (remote == null) continue;
          final shouldApplyRemoteStatus =
              remote.status == OfflineDownloadStatus.revoked ||
                  remote.status == OfflineDownloadStatus.expired ||
                  local.progressPercent >= 100;
          final nextStatus =
              shouldApplyRemoteStatus ? remote.status : local.status;
          if (nextStatus != local.status ||
              remote.licenseExpiresAt != local.licenseExpiresAt) {
            await _localDb.upsertDownload(
              local.copyWith(
                status: nextStatus,
                licenseExpiresAt: remote.licenseExpiresAt,
              ),
            );
          }
        }
      } catch (_) {
        // Offline or network error: keep local database state intact.
      }
    }

    if (_isAndroid) {
      try {
        final nativeDownloads = await _androidBridge.listDownloads();
        final byId = {for (final item in nativeDownloads) item.id: item};
        for (final local in localItems) {
          final native = byId[local.id];
          if (native == null) continue;
          final isTerminalRemote = local.status == OfflineDownloadStatus.revoked ||
              local.status == OfflineDownloadStatus.expired;
          OfflineDownloadStatus nextStatus = local.status;
          int nextProgress = native.progressPercent;
          if (!isTerminalRemote) {
            if (native.status == 'completed') {
              nextStatus = OfflineDownloadStatus.active;
              nextProgress = 100;
            } else if (native.status == 'failed') {
              nextStatus = OfflineDownloadStatus.failed;
              nextProgress = native.progressPercent.clamp(0, 99);
            } else {
              nextStatus = OfflineDownloadStatus.downloading;
              nextProgress = native.progressPercent.clamp(0, 99);
            }
          }
          if (nextStatus != local.status ||
              nextProgress != local.progressPercent ||
              native.keySetId != local.offlineKeySetId) {
            await _localDb.upsertDownload(
              local.copyWith(
                status: nextStatus,
                progressPercent: nextProgress,
                offlineKeySetId: native.keySetId,
              ),
            );
          }
        }
      } catch (_) {
        // Ignore bridge query failures if native service is unavailable.
      }
    }

    localItems = await _localDb.listDownloads();
    final nowUtc = DateTime.now().toUtc();
    for (final item in localItems) {
      if (item.status == OfflineDownloadStatus.active &&
          !nowUtc.isBefore(item.licenseExpiresAt.toUtc())) {
        await _localDb.updateStatus(
          id: item.id,
          status: OfflineDownloadStatus.expired,
        );
      }
    }

    final finalItems = await _localDb.listDownloads();
    if (!PlatformInfo.isWeb && !_isAndroid) {
      try {
        final pendingEntries = await listPendingDownloadQueue();
        final knownIds = <String>{
          for (final item in finalItems) item.episodeId,
          ...activeDownloads.value.keys,
          for (final entry in pendingEntries) entry.episodeId,
        };
        await _desktopVault.pruneOrphanVaultDirectories(knownIds);
      } catch (_) {}
    }
    return finalItems;
  }

  Future<LocalOfflineRecord?> getLocalDownloadById(String id) {
    return _localDb.getById(id);
  }

  Future<PreparedOfflinePlayback> prepareOfflinePlayback(
    LocalOfflineRecord record,
  ) async {
    if (record.status == OfflineDownloadStatus.revoked) {
      throw const VaultLicenseExpiredException(
        'Bản tải ngoại tuyến này đã bị thu hồi quyền truy cập.',
      );
    }

    if (!DateTime.now().toUtc().isBefore(record.licenseExpiresAt.toUtc())) {
      await _localDb.updateStatus(
        id: record.id,
        status: OfflineDownloadStatus.expired,
      );
      throw const VaultLicenseExpiredException(
        'Giấy phép xem ngoại tuyến đã hết hạn.',
      );
    }

    if (_isAndroid) {
      return PreparedOfflinePlayback(
        uri: record.localManifestPath,
        streamType: record.streamType,
        drmLicenseUrl: record.drmLicenseUrl,
        drmToken: record.drmToken,
        offlineKeySetId: record.offlineKeySetId,
        localSubtitlePath: record.localSubtitlePath,
        subtitleLanguage: record.subtitleLanguage,
        subtitleLabel: record.subtitleLabel,
      );
    }

    final proxy = await _desktopVault.startProxy(
      episodeId: record.episodeId,
      licenseExpiresAt: record.licenseExpiresAt,
      manifestPathOverride: record.localManifestPath,
    );

    final streamType =
        record.streamType == 'mp4' || proxy.playlistUrl.endsWith('.mp4')
            ? 'mp4'
            : 'hls';

    return PreparedOfflinePlayback(
      uri: proxy.playlistUrl,
      streamType: streamType,
      vaultSession: proxy,
      localSubtitlePath: record.localSubtitlePath,
      subtitleLanguage: record.subtitleLanguage,
      subtitleLabel: record.subtitleLabel,
    );
  }

  Future<void> removeDownload(LocalOfflineRecord record) async {
    if (_authSession.isSignedIn) {
      try {
        await _apiClient.postJson(
          '/v1/offline/revoke/${Uri.encodeComponent(record.id)}',
        );
      } catch (_) {
        // Always clean up local storage even if offline.
      }
    }

    if (record.localSubtitlePath != null) {
      await _desktopVault.deleteLocalFile(record.localSubtitlePath);
    }
    if (_isAndroid) {
      try {
        await _androidBridge.removeDownload(record.id);
      } catch (_) {}
    } else {
      await _desktopVault.deleteEpisodeVault(record.episodeId);
      if (record.localManifestPath.isNotEmpty) {
        await _desktopVault.deleteVaultDirectory(record.localManifestPath);
      }
    }

    await _localDb.deleteDownload(record.id);
    await _removeFromPendingQueue(record.episodeId);
    clearDownloadError(record.episodeId);
  }

  Future<int> purgeExpiredDownloads() async {
    final records = await _localDb.listDownloads();
    final nowUtc = DateTime.now().toUtc();
    var purged = 0;

    for (final record in records) {
      final isExpired = record.status == OfflineDownloadStatus.expired ||
          !nowUtc.isBefore(record.licenseExpiresAt.toUtc());
      if (!isExpired) continue;

      if (record.localSubtitlePath != null) {
        await _desktopVault.deleteLocalFile(record.localSubtitlePath);
      }
      if (_isAndroid) {
        try {
          await _androidBridge.removeDownload(record.id);
        } catch (_) {}
      } else {
        await _desktopVault.deleteEpisodeVault(record.episodeId);
        if (record.localManifestPath.isNotEmpty) {
          await _desktopVault.deleteVaultDirectory(record.localManifestPath);
        }
      }
      await _localDb.deleteDownload(record.id);
      await _removeFromPendingQueue(record.episodeId);
      clearDownloadError(record.episodeId);
      purged++;
    }

    return purged;
  }

  Future<int> getTotalDownloadedBytes() => getTotalStorageBytes();

  Future<int> getTotalStorageBytes() async {
    if (PlatformInfo.isWeb) {
      return 0;
    }
    if (!_isAndroid) {
      try {
        return await _desktopVault.calculateTotalVaultSizeBytes();
      } catch (_) {
        return 0;
      }
    }
    try {
      return await _androidBridge.getStorageBytes();
    } catch (_) {
      return 0;
    }
  }
}
