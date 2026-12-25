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
  });

  final ApiClient _apiClient;
  final AuthSessionPort _authSession;
  final LocalOfflineDb? _localDb;
  final String Function()? _activeProfileIdProvider;
  final UserActivityBus? activityBus;
  final Map<String, ({String? stage, String? stageLabel})> _asrJobStages = {};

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

  PlaybackSession _resolveSessionSubtitles(PlaybackSession session) {
    if (session.subtitles.isEmpty) return session;
    final resolvedSubs =
        session.subtitles.map(_resolveSubtitleTrack).toList(growable: false);
    return PlaybackSession(
      sessionId: session.sessionId,
      episodeId: session.episodeId,
      streamType: session.streamType,
      manifestUrl: session.manifestUrl,
      directManifestUrl: session.directManifestUrl,
      maxResolution: session.maxResolution,
      resumePositionSeconds: session.resumePositionSeconds,
      drm: session.drm,
      subtitles: resolvedSubs,
      expiresAt: session.expiresAt,
      activeSourceId: session.activeSourceId,
      sources: session.sources,
      skipMarkers: session.skipMarkers,
      entitlement: session.entitlement,
      capabilities: session.capabilities,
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
    return _resolveSessionSubtitles(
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
          .map((item) => AiDubCue.fromJson(item as Map<String, dynamic>))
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
        .map((item) => AiDubCue.fromJson(item as Map<String, dynamic>))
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
}
