import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/platform/platform_info.dart';
import '../../core/user_activity_bus.dart';
import '../../domain/models/playback_models.dart';
import '../../domain/models/sync_models.dart';
import '../../domain/models/title_models.dart';
import '../../domain/models/viewer_profile.dart';
import '../../domain/ports/auth_session_port.dart';
import '../../player/ai_dubbing_models.dart';
import '../services/api_client.dart';
import '../services/local_offline_db.dart';

class PlaybackRepository {
  PlaybackRepository({
    required this._apiClient,
    required this._authSession,
    this._localDb,
    this._activeProfileIdProvider,
    this.activityBus,
    this._httpClient,
  });

  final ApiClient _apiClient;
  final AuthSessionPort _authSession;
  final LocalOfflineDb? _localDb;
  final String Function()? _activeProfileIdProvider;
  final UserActivityBus? activityBus;
  final http.Client? _httpClient;
  http.Client? _ownedHttpClient;
  final Map<String, ({String? stage, String? stageLabel})> _asrJobStages = {};

  http.Client get _client => _httpClient ?? (_ownedHttpClient ??= http.Client());

  void dispose() {
    _ownedHttpClient?.close();
    _ownedHttpClient = null;
  }

  String get _activeProfileId =>
      _activeProfileIdProvider?.call() ?? ViewerProfile.defaultProfileId;

  String? getAsrJobStage(String jobId) => _asrJobStages[jobId]?.stage;

  String? getAsrJobStageLabel(String jobId) => _asrJobStages[jobId]?.stageLabel;

  void _recordAsrStageFromJson(Map<String, dynamic> json, String jobId) {
    if (jobId.isEmpty) return;
    final stage = json['stage']?.toString().trim();
    final stageLabel = json['stageLabel']?.toString().trim();
    if ((stage == null || stage.isEmpty) &&
        (stageLabel == null || stageLabel.isEmpty)) {
      return;
    }
    if (_asrJobStages.length >= 24 && !_asrJobStages.containsKey(jobId)) {
      _asrJobStages.remove(_asrJobStages.keys.first);
    }
    _asrJobStages[jobId] = (
      stage: stage != null && stage.isNotEmpty ? stage : null,
      stageLabel:
          stageLabel != null && stageLabel.isNotEmpty ? stageLabel : null,
    );
  }

  SubtitleTrack _resolveSubtitleTrack(SubtitleTrack track) {
    final resolvedUrl = _apiClient.resolveApiUrl(track.url);
    if (resolvedUrl == track.url) return track;
    return SubtitleTrack(
      id: track.id,
      languageCode: track.languageCode,
      label: track.label,
      format: track.format,
      url: resolvedUrl,
      isDefault: track.isDefault,
    );
  }

  PlaybackSession _resolveSessionAssets(PlaybackSession session) {
    final hasSubtitles = session.subtitles.isNotEmpty;
    final rawTrickplay = session.trickplayUrl?.trim();
    final hasTrickplay = rawTrickplay != null && rawTrickplay.isNotEmpty;
    if (!hasSubtitles && !hasTrickplay) return session;
    final resolvedSubs = hasSubtitles
        ? session.subtitles.map(_resolveSubtitleTrack).toList(growable: false)
        : session.subtitles;
    final resolvedTrickplay = hasTrickplay
        ? _apiClient.resolveApiUrl(rawTrickplay)
        : session.trickplayUrl;
    return session.copyWith(
      subtitles: resolvedSubs,
      trickplayUrl: resolvedTrickplay,
    );
  }

  AiSubtitleJobSnapshot _resolveJobSnapshot(AiSubtitleJobSnapshot snapshot) {
    final track = snapshot.track;
    if (track == null) return snapshot;
    final resolvedTrack = _resolveSubtitleTrack(track);
    if (identical(resolvedTrack, track)) return snapshot;
    return AiSubtitleJobSnapshot(
      jobId: snapshot.jobId,
      status: snapshot.status,
      language: snapshot.language,
      revision: snapshot.revision,
      cueCount: snapshot.cueCount,
      processedSeconds: snapshot.processedSeconds,
      durationSeconds: snapshot.durationSeconds,
      coveredRanges: snapshot.coveredRanges,
      error: snapshot.error,
      track: resolvedTrack,
      cues: snapshot.cues,
      cuesUnchanged: snapshot.cuesUnchanged,
    );
  }

  Future<PlaybackSession> createSession(
    String episodeId, {
    String? sourceId,
    String? titleSlug,
    String? preferredLanguage,
    bool forceTakeover = false,
  }) async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final request = CreatePlaybackSessionRequest(
      episodeId: episodeId,
      deviceFingerprint: fingerprint,
      platform: _authSession.getPlatformName(),
      deviceName: _authSession.getDeviceName(),
      sourceId: sourceId,
      profileId: _activeProfileId,
      titleSlug: titleSlug,
      forceTakeover: forceTakeover,
    );
    final body = request.toJson();
    final normalizedLang = preferredLanguage?.trim();
    if (normalizedLang != null && normalizedLang.isNotEmpty) {
      body['preferredLanguage'] = normalizedLang;
    }

    final json = await _apiClient.postJson(
      '/v1/playback/session',
      body: body,
    );
    return _resolveSessionAssets(
      PlaybackSession.fromJson(json as Map<String, dynamic>),
    );
  }

  Future<void> prewarmEpisode({
    required String episodeId,
    String? sourceId,
  }) async {
    final trimmedEpisodeId = episodeId.trim();
    if (trimmedEpisodeId.isEmpty) return;
    final trimmedSourceId = sourceId?.trim();
    try {
      await _apiClient.postJson(
        '/v1/playback/prewarm',
        body: {
          'episodeId': trimmedEpisodeId,
          if (trimmedSourceId != null && trimmedSourceId.isNotEmpty)
            'sourceId': trimmedSourceId,
        },
        timeout: const Duration(seconds: 8),
      );
    } catch (_) {}
  }

  Future<PlaybackHeartbeatResponse> sendHeartbeat({
    required String sessionId,
    int? positionSeconds,
    int? durationSeconds,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/playback/heartbeat',
      body: {
        'sessionId': sessionId,
        'positionSeconds': ?positionSeconds,
        'durationSeconds': ?durationSeconds,
      },
    );
    final parsed = PlaybackHeartbeatResponse.fromJson(
      json as Map<String, dynamic>,
    );
    final tokens = parsed.refreshedTokens;
    if (tokens == null) return parsed;
    final resolvedStream = tokens.streamUrl != null
        ? _apiClient.resolveApiUrl(tokens.streamUrl!)
        : null;
    final resolvedEmbed = tokens.embedUrl != null
        ? _apiClient.resolveApiUrl(tokens.embedUrl!)
        : null;
    return PlaybackHeartbeatResponse(
      ok: parsed.ok,
      expiresAt: parsed.expiresAt,
      refreshedTokens: RefreshedPlaybackTokens(
        streamUrl: resolvedStream,
        embedUrl: resolvedEmbed,
        drmLicenseToken: tokens.drmLicenseToken,
        expiresAt: tokens.expiresAt,
      ),
    );
  }

  Future<List<ActivePlaybackSession>> listActiveSessions() async {
    final json = await _apiClient.getJson('/v1/playback/sessions');
    final map = json as Map<String, dynamic>;
    final raw = (map['sessions'] as List<dynamic>?) ?? const [];
    return raw
        .whereType<Map>()
        .map(
          (item) => ActivePlaybackSession.fromJson(
            Map<String, dynamic>.from(item),
          ),
        )
        .toList(growable: false);
  }

  Future<void> releaseSession(String sessionId) async {
    await _apiClient.deleteJson(
      '/v1/playback/session/${Uri.encodeComponent(sessionId)}',
    );
  }

  Future<void> saveWatchProgress({
    required String episodeId,
    required int positionSeconds,
    required int durationSeconds,
    String? profileId,
    String? titleId,
    String? titleSlug,
    String? episodeSlug,
    String? title,
    String? episodeTitle,
    String? posterUrl,
    String? backdropUrl,
    String? posterAspect,
    bool? completed,
  }) async {
    if (!_authSession.isSignedIn) return;
    final effectiveProfileId = profileId ?? _activeProfileId;
    final pushedAt = DateTime.now().toUtc();
    await _apiClient.putJson(
      '/v1/activity/progress',
      body: {
        'profileId': effectiveProfileId,
        'episodeId': episodeId,
        if (titleId != null && titleId.isNotEmpty) 'titleId': titleId,
        if (titleSlug != null && titleSlug.isNotEmpty) 'titleSlug': titleSlug,
        if (episodeSlug != null && episodeSlug.isNotEmpty)
          'episodeSlug': episodeSlug,
        if (title != null && title.isNotEmpty) 'title': title,
        if (episodeTitle != null && episodeTitle.isNotEmpty)
          'episodeTitle': episodeTitle,
        if (posterUrl != null && posterUrl.isNotEmpty) 'posterUrl': posterUrl,
        if (backdropUrl != null && backdropUrl.isNotEmpty)
          'backdropUrl': backdropUrl,
        if (posterAspect != null && posterAspect.isNotEmpty)
          'posterAspect': posterAspect,
        'positionSeconds': positionSeconds,
        'durationSeconds': durationSeconds,
        'completed': ?completed,
      },
    );
    await _localDb?.markSyncEntityClean(
      SyncTombstone.typeWatchProgress,
      profileId: effectiveProfileId,
      entityId: episodeId,
      upTo: pushedAt,
    );
    activityBus?.notifyWatchProgressChanged();
  }

  Future<void> saveLocalWatchProgress(ContinueWatchingItem item) async {
    await _localDb?.upsertWatchProgress(item, profileId: _activeProfileId);
    activityBus?.notifyWatchProgressChanged();
  }

  Future<int> getLocalResumeSeconds(String episodeId) async {
    final item = await _localDb?.getWatchProgressByEpisode(
      episodeId,
      profileId: _activeProfileId,
    );
    if (item == null || item.completed || item.positionSeconds < 5) {
      return 0;
    }
    if (item.durationSeconds > 0 &&
        item.positionSeconds >= item.durationSeconds * 0.95) {
      return 0;
    }
    return item.positionSeconds;
  }

  String buildAiDubTtsUrl(
    String text, {
    String lang = 'vi',
    String voice = 'female',
    double? rate,
    double? maxDuration,
  }) {
    final params = <String, String>{
      'text': text,
      'lang': lang,
      'voice': voice,
      if (rate != null) 'rate': rate.clamp(0.75, 2.25).toStringAsFixed(2),
      if (maxDuration != null && maxDuration.isFinite && maxDuration > 0)
        'maxDuration': maxDuration.clamp(0.35, 30.0).toStringAsFixed(2),
    };
    final uri = Uri.parse('${_apiClient.currentBaseUrl}/v1/playback/ai-dub/tts')
        .replace(queryParameters: params);
    return uri.toString();
  }

  Future<List<SubtitleTrack>> fetchEpisodeSubtitles(
    String episodeId, {
    String? titleSlug,
    Map<String, dynamic>? context,
  }) async {
    final params = <String, String>{};
    final normalizedSlug = titleSlug?.trim();
    if (normalizedSlug != null && normalizedSlug.isNotEmpty) {
      params['titleSlug'] = normalizedSlug;
    }
    if (context != null) {
      final title = context['title']?.toString().trim();
      if (title != null && title.isNotEmpty) {
        params['title'] = title;
      }
      final originalTitle = context['originalTitle']?.toString().trim();
      if (originalTitle != null && originalTitle.isNotEmpty) {
        params['originalTitle'] = originalTitle;
      }
      final countryName = context['countryName']?.toString().trim();
      if (countryName != null && countryName.isNotEmpty) {
        params['countryName'] = countryName;
      }
      final rawGenres = context['genres'];
      if (rawGenres is List && rawGenres.isNotEmpty) {
        final joined = rawGenres
            .map((e) => e?.toString().trim() ?? '')
            .where((e) => e.isNotEmpty)
            .join(',');
        if (joined.isNotEmpty) {
          params['genres'] = joined;
        }
      } else if (rawGenres is String && rawGenres.trim().isNotEmpty) {
        params['genres'] = rawGenres.trim();
      }
    }
    final json = await _apiClient.getJson(
      '/v1/playback/subtitles/episode/${Uri.encodeComponent(episodeId)}',
      queryParameters: params.isNotEmpty ? params : null,
      timeout: const Duration(seconds: 15),
    );
    final map = json as Map<String, dynamic>;
    final raw = (map['subtitles'] as List<dynamic>?) ?? const [];
    return raw
        .map(
          (item) => _resolveSubtitleTrack(
            SubtitleTrack.fromJson(item as Map<String, dynamic>),
          ),
        )
        .toList(growable: false);
  }

  Future<({SubtitleTrack track, AiSubtitleJobSnapshot? progressiveJob})>
      createVietsubTrackWithProgress({
    String? url,
    String? content,
    String? label,
    bool translateToVi = true,
    Map<String, dynamic>? context,
    bool progressive = false,
    int? startSeconds,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/playback/subtitles/vietsub',
      body: {
        if (url != null && url.trim().isNotEmpty) 'url': url.trim(),
        if (content != null && content.trim().isNotEmpty) 'content': content,
        if (label != null && label.trim().isNotEmpty) 'label': label.trim(),
        'translateToVi': translateToVi,
        if (context != null && context.isNotEmpty) 'context': context,
        if (progressive) 'progressive': true,
        if (startSeconds != null && startSeconds > 0)
          'startSeconds': startSeconds,
      },
      timeout: const Duration(seconds: 90),
    );
    final map = json as Map<String, dynamic>;
    final track = _resolveSubtitleTrack(
      SubtitleTrack.fromJson(map['track'] as Map<String, dynamic>),
    );
    final rawJob = map['progressiveJob'];
    final progressiveJob = rawJob is Map<String, dynamic>
        ? _resolveJobSnapshot(AiSubtitleJobSnapshot.fromJson(rawJob))
        : null;
    if (rawJob is Map<String, dynamic> && progressiveJob != null) {
      _recordAsrStageFromJson(rawJob, progressiveJob.jobId);
    }
    return (track: track, progressiveJob: progressiveJob);
  }

  Future<SubtitleTrack> createVietsubTrack({
    String? url,
    String? content,
    String? label,
    bool translateToVi = true,
    Map<String, dynamic>? context,
    bool progressive = false,
    int? startSeconds,
  }) async {
    final result = await createVietsubTrackWithProgress(
      url: url,
      content: content,
      label: label,
      translateToVi: translateToVi,
      context: context,
      progressive: progressive,
      startSeconds: startSeconds,
    );
    return result.track;
  }

  Future<AiDubCuesResult> fetchAiDubCuesProgressive({
    String? vttUrl,
    String? vttText,
    bool translateToVi = false,
    Map<String, dynamic>? context,
    int? startSeconds,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/playback/ai-dub/cues',
      body: {
        if (vttUrl != null && vttUrl.trim().isNotEmpty) 'vttUrl': vttUrl.trim(),
        if (vttText != null && vttText.trim().isNotEmpty) 'vttText': vttText,
        'translateToVi': translateToVi,
        if (context != null && context.isNotEmpty) 'context': context,
        'progressive': true,
        if (startSeconds != null && startSeconds > 0)
          'startSeconds': startSeconds,
      },
      timeout: translateToVi
          ? const Duration(seconds: 90)
          : const Duration(seconds: 30),
    );
    final map = json as Map<String, dynamic>;
    final raw = (map['cues'] as List<dynamic>?) ?? const [];
    final rawTrack = map['track'];
    final rawJob = map['progressiveJob'];
    return AiDubCuesResult(
      cues: raw
          .whereType<Map>()
          .map((item) => AiDubCue.fromJson(Map<String, dynamic>.from(item)))
          .toList(growable: false),
      track: rawTrack is Map<String, dynamic>
          ? _resolveSubtitleTrack(SubtitleTrack.fromJson(rawTrack))
          : null,
      progressiveJob: rawJob is Map<String, dynamic>
          ? () {
              final snap = _resolveJobSnapshot(
                AiSubtitleJobSnapshot.fromJson(rawJob),
              );
              _recordAsrStageFromJson(rawJob, snap.jobId);
              return snap;
            }()
          : null,
    );
  }

  Future<List<AiDubCue>> fetchAiDubCues({
    String? vttUrl,
    String? vttText,
    bool translateToVi = false,
    Map<String, dynamic>? context,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/playback/ai-dub/cues',
      body: {
        if (vttUrl != null && vttUrl.trim().isNotEmpty) 'vttUrl': vttUrl.trim(),
        if (vttText != null && vttText.trim().isNotEmpty) 'vttText': vttText,
        'translateToVi': translateToVi,
        if (context != null && context.isNotEmpty) 'context': context,
      },
      timeout: translateToVi
          ? const Duration(seconds: 90)
          : const Duration(seconds: 30),
    );
    final map = json as Map<String, dynamic>;
    final raw = (map['cues'] as List<dynamic>?) ?? const [];
    return raw
        .whereType<Map>()
        .map((item) => AiDubCue.fromJson(Map<String, dynamic>.from(item)))
        .toList(growable: false);
  }

  Future<AiSubtitleJobSnapshot> startAutoGenerateVietsub({
    required String episodeId,
    String? sourceId,
    String? titleSlug,
    int startSeconds = 0,
    Map<String, dynamic>? context,
  }) async {
    final normalizedSlug = titleSlug?.trim();
    final json = await _apiClient.postJson(
      '/v1/playback/subtitles/auto-generate',
      body: {
        'episodeId': episodeId,
        if (sourceId != null && sourceId.trim().isNotEmpty)
          'sourceId': sourceId.trim(),
        if (normalizedSlug != null && normalizedSlug.isNotEmpty)
          'titleSlug': normalizedSlug,
        if (startSeconds > 0) 'startSeconds': startSeconds,
        if (context != null && context.isNotEmpty) 'context': context,
      },
      timeout: const Duration(seconds: 30),
    );
    final map = json as Map<String, dynamic>;
    final snapshot = _resolveJobSnapshot(AiSubtitleJobSnapshot.fromJson(map));
    _recordAsrStageFromJson(map, snapshot.jobId);
    return snapshot;
  }

  Future<AiSubtitleJobSnapshot> fetchAutoGenerateVietsubStatus(
    String jobId, {
    int? sinceRevision,
  }) async {
    final json = await _apiClient.getJson(
      '/v1/playback/subtitles/auto-generate/${Uri.encodeComponent(jobId)}',
      queryParameters: (sinceRevision != null && sinceRevision > 0)
          ? {'sinceRevision': '$sinceRevision'}
          : null,
      timeout: const Duration(seconds: 15),
    );
    final map = json as Map<String, dynamic>;
    final snapshot = _resolveJobSnapshot(AiSubtitleJobSnapshot.fromJson(map));
    _recordAsrStageFromJson(map, snapshot.jobId);
    return snapshot;
  }

  Future<void> cancelAutoGenerateVietsub(String jobId) async {
    _asrJobStages.remove(jobId);
    await _apiClient.deleteJson(
      '/v1/playback/subtitles/auto-generate/${Uri.encodeComponent(jobId)}',
    );
  }

  Future<SkipMarkers?> submitSkipMarkers({
    required String titleSlug,
    required int episodeNumber,
    int? introStartSeconds,
    int? introEndSeconds,
    int? recapStartSeconds,
    int? recapEndSeconds,
    int? outroStartSeconds,
    bool applyToSeries = false,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/playback/skip-markers',
      body: {
        'titleSlug': titleSlug.trim(),
        'episodeNumber': episodeNumber,
        'introStartSeconds': ?introStartSeconds,
        'introEndSeconds': ?introEndSeconds,
        'recapStartSeconds': ?recapStartSeconds,
        'recapEndSeconds': ?recapEndSeconds,
        'outroStartSeconds': ?outroStartSeconds,
        'applyToSeries': applyToSeries,
      },
    );
    final map = json as Map<String, dynamic>;
    final rawMarkers = map['skipMarkers'];
    if (rawMarkers is Map<String, dynamic>) {
      return SkipMarkers.fromJson(rawMarkers);
    }
    if (rawMarkers is Map) {
      return SkipMarkers.fromJson(Map<String, dynamic>.from(rawMarkers));
    }
    return null;
  }

  Future<List<StoryBibleEntry>> fetchStoryBible(String titleSlug) async {
    final cleanSlug = titleSlug.trim();
    if (cleanSlug.isEmpty) return const [];
    final json = await _apiClient.getJson(
      '/v1/playback/story-bible/${Uri.encodeComponent(cleanSlug)}',
    );
    final map = json as Map<String, dynamic>;
    final rawEntries = (map['entries'] as List<dynamic>?) ?? const [];
    return rawEntries
        .whereType<Map>()
        .map((e) => StoryBibleEntry.fromJson(Map<String, dynamic>.from(e)))
        .where((e) => e.source.isNotEmpty && e.target.isNotEmpty)
        .toList(growable: false);
  }

  Future<List<StoryBibleEntry>> saveStoryBible(
    String titleSlug,
    List<StoryBibleEntry> entries,
  ) async {
    final cleanSlug = titleSlug.trim();
    final json = await _apiClient.putJson(
      '/v1/playback/story-bible/${Uri.encodeComponent(cleanSlug)}',
      body: {
        'entries': entries
            .where(
              (e) => e.source.trim().isNotEmpty && e.target.trim().isNotEmpty,
            )
            .map((e) => e.toJson())
            .toList(growable: false),
      },
    );
    final map = json as Map<String, dynamic>;
    final rawEntries = (map['entries'] as List<dynamic>?) ?? const [];
    return rawEntries
        .whereType<Map>()
        .map((e) => StoryBibleEntry.fromJson(Map<String, dynamic>.from(e)))
        .where((e) => e.source.isNotEmpty && e.target.isNotEmpty)
        .toList(growable: false);
  }

  Uri? buildSubtitleExportUri(
    SubtitleTrack track, {
    required String format,
    String? filename,
  }) {
    final resolved = _apiClient.resolveApiUrl(track.url).trim();
    if (resolved.isEmpty) return null;
    final uri = Uri.tryParse(resolved);
    if (uri == null) return null;
    final normalizedFormat = format.trim().toLowerCase() == 'vtt' ? 'vtt' : 'srt';
    final cleanFilename = filename?.trim();

    final cachedMatch = RegExp(
      r'/subtitles/cached/([^/]+)\.vtt$',
      caseSensitive: false,
    ).firstMatch(uri.path);
    final cacheId = cachedMatch != null
        ? Uri.decodeComponent(cachedMatch.group(1)!)
        : uri.queryParameters['cacheId']?.trim();
    final token = uri.queryParameters['token']?.trim();

    if (cacheId != null && cacheId.isNotEmpty) {
      return _apiClient.buildUri('/v1/playback/subtitles/export', {
        'cacheId': cacheId,
        'format': normalizedFormat,
        if (cleanFilename != null && cleanFilename.isNotEmpty)
          'filename': cleanFilename,
      });
    }
    if (token != null && token.isNotEmpty) {
      return _apiClient.buildUri('/v1/playback/subtitles/export', {
        'token': token,
        'format': normalizedFormat,
        if (cleanFilename != null && cleanFilename.isNotEmpty)
          'filename': cleanFilename,
      });
    }
    if (uri.scheme == 'http' || uri.scheme == 'https') {
      return uri;
    }
    return null;
  }

  bool _isSameApiOrigin(Uri target) {
    final apiBase = Uri.tryParse(_apiClient.currentBaseUrl);
    if (apiBase == null || !apiBase.hasScheme || !target.hasScheme) {
      return false;
    }
    int effectivePort(Uri u) =>
        u.hasPort ? u.port : (u.scheme.toLowerCase() == 'https' ? 443 : 80);
    return target.scheme.toLowerCase() == apiBase.scheme.toLowerCase() &&
        target.host.toLowerCase() == apiBase.host.toLowerCase() &&
        effectivePort(target) == effectivePort(apiBase);
  }

  Future<String?> fetchRawSubtitleVtt(String url) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return null;
    final resolved = _apiClient.resolveApiUrl(trimmed);
    final uri = Uri.tryParse(resolved);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      final localPath = (uri != null && uri.scheme == 'file')
          ? uri.toFilePath()
          : resolved;
      return PlatformInfo.readLocalFileText(localPath);
    }

    final headers = <String, String>{
      'Accept': 'text/vtt, text/plain, */*',
    };
    if (_isSameApiOrigin(uri)) {
      final token = await _authSession.getValidAccessToken();
      if (token != null && token.isNotEmpty) {
        headers['Authorization'] = 'Bearer $token';
      }
    }

    try {
      final response = await _client
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 15));
      if (response.statusCode >= 200 && response.statusCode < 300) {
        return utf8.decode(response.bodyBytes, allowMalformed: true);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<
      ({
        String cacheId,
        String status,
        String? trickplayUrl,
        String? statusUrl,
        int tileCount,
      })> requestTrickplay({
    required String episodeId,
    required String streamUrl,
    Map<String, String>? headers,
    int? intervalSeconds,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/playback/trickplay/generate',
      body: {
        'episodeId': episodeId.trim(),
        'streamUrl': streamUrl.trim(),
        if (headers != null && headers.isNotEmpty) 'headers': headers,
        if (intervalSeconds != null && intervalSeconds > 0)
          'intervalSeconds': intervalSeconds,
      },
      timeout: const Duration(seconds: 30),
    );
    final map = json is Map<String, dynamic>
        ? json
        : Map<String, dynamic>.from(json as Map);
    final cacheId = map['cacheId']?.toString().trim() ?? '';
    final rawUrl = map['trickplayUrl']?.toString().trim();
    final resolvedUrl = (rawUrl != null && rawUrl.isNotEmpty)
        ? _apiClient.resolveApiUrl(rawUrl)
        : null;
    final rawStatusUrl = map['statusUrl']?.toString().trim();
    final String? resolvedStatusUrl;
    if (rawStatusUrl != null && rawStatusUrl.isNotEmpty) {
      resolvedStatusUrl = _apiClient.resolveApiUrl(rawStatusUrl);
    } else if (cacheId.isNotEmpty) {
      resolvedStatusUrl = _apiClient.resolveApiUrl(
        '/v1/playback/trickplay/${Uri.encodeComponent(cacheId)}/status',
      );
    } else {
      resolvedStatusUrl = null;
    }
    return (
      cacheId: cacheId,
      status: map['status']?.toString() ?? 'queued',
      trickplayUrl: resolvedUrl,
      statusUrl: resolvedStatusUrl,
      tileCount: (map['tileCount'] as num?)?.toInt() ?? 0,
    );
  }

  Future<({String cacheId, String status, String? trickplayUrl, int tileCount})>
      getTrickplayStatus(String cacheId) async {
    final cleanCacheId = cacheId.trim();
    if (cleanCacheId.isEmpty) {
      return (
        cacheId: '',
        status: 'error',
        trickplayUrl: null,
        tileCount: 0,
      );
    }
    final json = await _apiClient.getJson(
      '/v1/playback/trickplay/${Uri.encodeComponent(cleanCacheId)}/status',
      timeout: const Duration(seconds: 15),
    );
    final map = json is Map<String, dynamic>
        ? json
        : Map<String, dynamic>.from(json as Map);
    final rawUrl = map['trickplayUrl']?.toString().trim();
    final resolvedUrl = (rawUrl != null && rawUrl.isNotEmpty)
        ? _apiClient.resolveApiUrl(rawUrl)
        : null;
    final resolvedCacheId = map['cacheId']?.toString().trim();
    return (
      cacheId: (resolvedCacheId != null && resolvedCacheId.isNotEmpty)
          ? resolvedCacheId
          : cleanCacheId,
      status: map['status']?.toString() ?? 'queued',
      trickplayUrl: resolvedUrl,
      tileCount: (map['tileCount'] as num?)?.toInt() ?? 0,
    );
  }

  Future<List<TrickplayCue>> fetchTrickplayCues(String trickplayVttUrl) async {
    final trimmed = trickplayVttUrl.trim();
    if (trimmed.isEmpty) return const <TrickplayCue>[];
    final resolved = _apiClient.resolveApiUrl(trimmed);
    final uri = Uri.tryParse(resolved);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return const <TrickplayCue>[];
    }

    final headers = <String, String>{
      'Accept': 'text/vtt, text/plain, */*',
    };
    if (_isSameApiOrigin(uri)) {
      final token = await _authSession.getValidAccessToken();
      if (token != null && token.isNotEmpty) {
        headers['Authorization'] = 'Bearer $token';
      }
    }

    try {
      final response = await _client
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 15));
      if (response.statusCode >= 200 && response.statusCode < 300) {
        final vttContent =
            utf8.decode(response.bodyBytes, allowMalformed: true);
        return parseTrickplayVtt(vttContent, resolved);
      }
      return const <TrickplayCue>[];
    } catch (_) {
      return const <TrickplayCue>[];
    }
  }

  Future<List<OnlineDevice>> listOnlineDevices() async {
    final json = await _apiClient.getJson('/v1/devices/online');
    final map = json is Map<String, dynamic>
        ? json
        : Map<String, dynamic>.from(json as Map);
    final raw = (map['items'] as List<dynamic>?) ?? const [];
    return raw
        .whereType<Map>()
        .map((item) => OnlineDevice.fromJson(Map<String, dynamic>.from(item)))
        .where((device) => device.deviceId.isNotEmpty)
        .toList(growable: false);
  }

  Future<String?> _resolveSenderDeviceId(String? override) async {
    final clean = override?.trim();
    if (clean != null && clean.isNotEmpty) return clean;
    try {
      final fp = (await _authSession.getOrCreateDeviceFingerprint()).trim();
      return fp.isNotEmpty ? fp : null;
    } catch (_) {
      return null;
    }
  }

  String? _resolveSenderDeviceName(String? override) {
    final clean = override?.trim();
    if (clean != null && clean.isNotEmpty) return clean;
    try {
      final name = _authSession.getDeviceName().trim();
      return name.isNotEmpty ? name : null;
    } catch (_) {
      return null;
    }
  }

  Future<
      ({
        String handoffId,
        String targetDeviceId,
        int delivered,
        bool online,
        int expiresInSeconds,
      })> sendPlaybackHandoff({
    required String targetDeviceId,
    required String titleSlug,
    String? titleName,
    String? episodeId,
    String? episodeLabel,
    String? sourceId,
    double? positionSeconds,
    double? durationSeconds,
    bool? isPlaying,
    double? playbackSpeed,
    String? subtitleLanguage,
    String? aiDubVoice,
    String? senderDeviceId,
    String? senderDeviceName,
  }) async {
    final resolvedSenderId = await _resolveSenderDeviceId(senderDeviceId);
    final resolvedSenderName = _resolveSenderDeviceName(senderDeviceName);
    final cleanTarget = targetDeviceId.trim();
    final json = await _apiClient.postJson(
      '/v1/devices/handoff',
      body: {
        'targetDeviceId': cleanTarget,
        'titleSlug': titleSlug.trim(),
        if (titleName != null && titleName.trim().isNotEmpty)
          'titleName': titleName.trim(),
        if (episodeId != null && episodeId.trim().isNotEmpty)
          'episodeId': episodeId.trim(),
        if (episodeLabel != null && episodeLabel.trim().isNotEmpty)
          'episodeLabel': episodeLabel.trim(),
        if (sourceId != null && sourceId.trim().isNotEmpty)
          'sourceId': sourceId.trim(),
        if (positionSeconds != null && positionSeconds.isFinite)
          'positionSeconds': positionSeconds < 0 ? 0.0 : positionSeconds,
        if (durationSeconds != null && durationSeconds.isFinite)
          'durationSeconds': durationSeconds < 0 ? 0.0 : durationSeconds,
        'isPlaying': ?isPlaying,
        if (playbackSpeed != null && playbackSpeed.isFinite)
          'playbackSpeed': playbackSpeed,
        if (subtitleLanguage != null && subtitleLanguage.trim().isNotEmpty)
          'subtitleLanguage': subtitleLanguage.trim(),
        if (aiDubVoice != null && aiDubVoice.trim().isNotEmpty)
          'aiDubVoice': aiDubVoice.trim(),
        'senderDeviceId': ?resolvedSenderId,
        'senderDeviceName': ?resolvedSenderName,
      },
    );
    final map = json is Map<String, dynamic>
        ? json
        : Map<String, dynamic>.from(json as Map);
    final delivered = (map['delivered'] as num?)?.toInt() ??
        (map['delivered'] == true ? 1 : 0);
    return (
      handoffId: map['handoffId']?.toString() ?? '',
      targetDeviceId: map['targetDeviceId']?.toString() ?? cleanTarget,
      delivered: delivered,
      online: (map['online'] as bool?) ?? (delivered > 0),
      expiresInSeconds: (map['expiresInSeconds'] as num?)?.toInt() ?? 60,
    );
  }

  Future<({String deviceId, String command, int delivered, String? commandId})>
      sendRemoteCommand({
    required String deviceId,
    required String command,
    num? value,
    String? senderDeviceId,
    String? senderDeviceName,
  }) async {
    final resolvedSenderId = await _resolveSenderDeviceId(senderDeviceId);
    final resolvedSenderName = _resolveSenderDeviceName(senderDeviceName);
    final cleanDeviceId = deviceId.trim();
    final cleanCommand = command.trim().toLowerCase();
    final json = await _apiClient.postJson(
      '/v1/devices/${Uri.encodeComponent(cleanDeviceId)}/remote-command',
      body: {
        'command': cleanCommand,
        'value': ?value,
        'senderDeviceId': ?resolvedSenderId,
        'senderDeviceName': ?resolvedSenderName,
      },
    );
    final map = json is Map<String, dynamic>
        ? json
        : Map<String, dynamic>.from(json as Map);
    final delivered = (map['delivered'] as num?)?.toInt() ??
        (map['delivered'] == true ? 1 : 0);
    final rawCommandId = map['commandId']?.toString().trim();
    return (
      deviceId: map['deviceId']?.toString() ?? cleanDeviceId,
      command: map['command']?.toString() ?? cleanCommand,
      delivered: delivered,
      commandId: (rawCommandId != null && rawCommandId.isNotEmpty)
          ? rawCommandId
          : null,
    );
  }

  Future<bool> sendDevicePlaybackState({
    required String deviceId,
    required DevicePlaybackState state,
  }) async {
    final cleanDeviceId = deviceId.trim();
    if (cleanDeviceId.isEmpty) return false;
    final cleanSlug = state.titleSlug?.trim();
    final cleanName = state.titleName?.trim();
    final cleanEpisodeId = state.episodeId?.trim();
    final cleanEpisodeLabel = state.episodeLabel?.trim();
    try {
      await _apiClient.postJson(
        '/v1/devices/${Uri.encodeComponent(cleanDeviceId)}/playback-state',
        body: {
          if (cleanSlug != null && cleanSlug.isNotEmpty) 'titleSlug': cleanSlug,
          if (cleanName != null && cleanName.isNotEmpty) 'titleName': cleanName,
          if (cleanEpisodeId != null && cleanEpisodeId.isNotEmpty)
            'episodeId': cleanEpisodeId,
          if (cleanEpisodeLabel != null && cleanEpisodeLabel.isNotEmpty)
            'episodeLabel': cleanEpisodeLabel,
          'positionSeconds': state.positionSeconds.isFinite &&
                  state.positionSeconds >= 0
              ? state.positionSeconds
              : 0.0,
          if (state.durationSeconds != null &&
              state.durationSeconds!.isFinite &&
              state.durationSeconds! >= 0)
            'durationSeconds': state.durationSeconds,
          'isPlaying': state.isPlaying,
          if (state.volume != null && state.volume!.isFinite)
            'volume': state.volume!.clamp(0.0, 100.0).toDouble(),
        },
        timeout: const Duration(seconds: 8),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> sendRemoteCommandAck({
    required String deviceId,
    required String command,
    required bool ok,
    double? positionSeconds,
    bool? isPlaying,
    double? volume,
    String? error,
    String? targetDeviceId,
    String? responderDeviceId,
    String? commandId,
  }) async {
    final cleanDeviceId = deviceId.trim();
    final cleanCommand = command.trim().toLowerCase();
    if (cleanDeviceId.isEmpty || cleanCommand.isEmpty) return false;
    final cleanTarget = targetDeviceId?.trim();
    final cleanCommandId = commandId?.trim();
    final cleanError = error?.trim();
    var resolvedResponder = responderDeviceId?.trim();
    if ((cleanTarget == null || cleanTarget.isEmpty) &&
        (resolvedResponder == null || resolvedResponder.isEmpty)) {
      final selfId = await _resolveSenderDeviceId(null);
      if (selfId != null && selfId != cleanDeviceId) {
        resolvedResponder = selfId;
      }
    }
    try {
      await _apiClient.postJson(
        '/v1/devices/${Uri.encodeComponent(cleanDeviceId)}/remote-ack',
        body: {
          if (cleanTarget != null && cleanTarget.isNotEmpty)
            'targetDeviceId': cleanTarget,
          if (resolvedResponder != null && resolvedResponder.isNotEmpty)
            'responderDeviceId': resolvedResponder,
          if (cleanCommandId != null && cleanCommandId.isNotEmpty)
            'commandId': cleanCommandId,
          'command': cleanCommand,
          'ok': ok,
          if (positionSeconds != null &&
              positionSeconds.isFinite &&
              positionSeconds >= 0)
            'positionSeconds': positionSeconds,
          'isPlaying': ?isPlaying,
          if (volume != null && volume.isFinite)
            'volume': volume.clamp(0.0, 100.0).toDouble(),
          if (cleanError != null && cleanError.isNotEmpty) 'error': cleanError,
        },
        timeout: const Duration(seconds: 8),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<PlaybackHandoffEvent?> claimHandoff(String handoffId) async {
    final cleanId = handoffId.trim();
    if (cleanId.isEmpty) return null;
    try {
      final json = await _apiClient.postJson(
        '/v1/devices/handoff/${Uri.encodeComponent(cleanId)}/claim',
        body: const <String, dynamic>{},
        timeout: const Duration(seconds: 10),
      );
      final map = json is Map<String, dynamic>
          ? json
          : (json is Map ? Map<String, dynamic>.from(json) : null);
      if (map == null || map.isEmpty) return null;
      final parsed = PlaybackHandoffEvent.fromJson(map);
      return parsed.titleSlug.isNotEmpty ? parsed : null;
    } on ApiException catch (e) {
      if (e.statusCode == 404 || e.statusCode == 410) {
        return null;
      }
      rethrow;
    }
  }

  Future<SubtitleAutoSyncResult> autoSyncSubtitles({
    String? streamUrl,
    String? episodeId,
    String? vttText,
    String? vttUrl,
    String? sourceId,
    String? titleSlug,
    Map<String, String>? headers,
  }) async {
    final cleanStreamUrl = streamUrl?.trim();
    final cleanEpisodeId = episodeId?.trim();
    final cleanVttUrl = vttUrl?.trim();
    final cleanSourceId = sourceId?.trim();
    final cleanTitleSlug = titleSlug?.trim();
    final json = await _apiClient.postJson(
      '/v1/playback/subtitles/auto-sync',
      body: {
        if (cleanStreamUrl != null && cleanStreamUrl.isNotEmpty)
          'streamUrl': cleanStreamUrl,
        if (cleanEpisodeId != null && cleanEpisodeId.isNotEmpty)
          'episodeId': cleanEpisodeId,
        if (vttText != null && vttText.trim().isNotEmpty) 'vttText': vttText,
        if (cleanVttUrl != null && cleanVttUrl.isNotEmpty)
          'vttUrl': cleanVttUrl,
        if (cleanSourceId != null && cleanSourceId.isNotEmpty)
          'sourceId': cleanSourceId,
        if (cleanTitleSlug != null && cleanTitleSlug.isNotEmpty)
          'titleSlug': cleanTitleSlug,
        if (headers != null && headers.isNotEmpty) 'headers': headers,
      },
      timeout: const Duration(seconds: 45),
    );
    final map = json is Map<String, dynamic>
        ? json
        : Map<String, dynamic>.from(json as Map);
    return SubtitleAutoSyncResult.fromJson(map);
  }

  String _resolveMomentProfileId(String? profileId) {
    final trimmed = profileId?.trim();
    return (trimmed != null && trimmed.isNotEmpty) ? trimmed : _activeProfileId;
  }

  Future<List<TimestampMoment>> listTimestampMoments({
    String? episodeId,
    String? titleSlug,
    String? profileId,
  }) async {
    final db = _localDb;
    if (db == null) return const <TimestampMoment>[];
    return db.listTimestampMoments(
      episodeId: episodeId,
      titleSlug: titleSlug,
      profileId: _resolveMomentProfileId(profileId),
    );
  }

  Future<void> saveTimestampMoment(
    TimestampMoment moment, {
    String? profileId,
  }) async {
    await _localDb?.upsertTimestampMoment(
      moment,
      profileId: _resolveMomentProfileId(profileId),
    );
  }

  Future<void> deleteTimestampMoment(
    String id, {
    String? profileId,
  }) async {
    await _localDb?.deleteTimestampMoment(
      id,
      profileId: _resolveMomentProfileId(profileId),
    );
  }

  Future<String?> getTimestampMomentThumbnailPath(
    String id, {
    String? profileId,
  }) async {
    final db = _localDb;
    if (db == null) return null;
    return db.getTimestampMomentThumbnailPath(
      id,
      profileId: _resolveMomentProfileId(profileId),
    );
  }
}
