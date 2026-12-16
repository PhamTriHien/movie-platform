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

  String get _activeProfileId =>
      _activeProfileIdProvider?.call() ?? ViewerProfile.defaultProfileId;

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
    );
  }

  Future<PlaybackSession> createSession(
    String episodeId, {
    String? sourceId,
    String? titleSlug,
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
    );

    final json = await _apiClient.postJson(
      '/v1/playback/session',
      body: request.toJson(),
    );
    return _resolveSessionSubtitles(
      PlaybackSession.fromJson(json as Map<String, dynamic>),
    );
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
    return PlaybackHeartbeatResponse.fromJson(json as Map<String, dynamic>);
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
  }) async {
    final normalizedSlug = titleSlug?.trim();
    final json = await _apiClient.getJson(
      '/v1/playback/subtitles/episode/${Uri.encodeComponent(episodeId)}',
      queryParameters: (normalizedSlug != null && normalizedSlug.isNotEmpty)
          ? {'titleSlug': normalizedSlug}
          : null,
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

  Future<SubtitleTrack> createVietsubTrack({
    String? url,
    String? content,
    String? label,
    bool translateToVi = true,
    Map<String, dynamic>? context,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/playback/subtitles/vietsub',
      body: {
        if (url != null && url.trim().isNotEmpty) 'url': url.trim(),
        if (content != null && content.trim().isNotEmpty) 'content': content,
        if (label != null && label.trim().isNotEmpty) 'label': label.trim(),
        'translateToVi': translateToVi,
        if (context != null && context.isNotEmpty) 'context': context,
      },
      timeout: const Duration(seconds: 90),
    );
    final map = json as Map<String, dynamic>;
    return _resolveSubtitleTrack(
      SubtitleTrack.fromJson(map['track'] as Map<String, dynamic>),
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
      },
      timeout: const Duration(seconds: 30),
    );
    return _resolveJobSnapshot(
      AiSubtitleJobSnapshot.fromJson(json as Map<String, dynamic>),
    );
  }

  Future<AiSubtitleJobSnapshot> fetchAutoGenerateVietsubStatus(
    String jobId,
  ) async {
    final json = await _apiClient.getJson(
      '/v1/playback/subtitles/auto-generate/${Uri.encodeComponent(jobId)}',
      timeout: const Duration(seconds: 15),
    );
    return _resolveJobSnapshot(
      AiSubtitleJobSnapshot.fromJson(json as Map<String, dynamic>),
    );
  }

  Future<void> cancelAutoGenerateVietsub(String jobId) async {
    await _apiClient.deleteJson(
      '/v1/playback/subtitles/auto-generate/${Uri.encodeComponent(jobId)}',
    );
  }
}
