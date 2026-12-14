import '../../domain/models/playback_models.dart';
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
  });

  final ApiClient _apiClient;
  final AuthSessionPort _authSession;
  final LocalOfflineDb? _localDb;
  final String Function()? _activeProfileIdProvider;

  String get _activeProfileId =>
      _activeProfileIdProvider?.call() ?? ViewerProfile.defaultProfileId;

  Future<PlaybackSession> createSession(
    String episodeId, {
    String? sourceId,
  }) async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final request = CreatePlaybackSessionRequest(
      episodeId: episodeId,
      deviceFingerprint: fingerprint,
      platform: _authSession.getPlatformName(),
      deviceName: _authSession.getDeviceName(),
      sourceId: sourceId,
      profileId: _activeProfileId,
    );

    final json = await _apiClient.postJson(
      '/v1/playback/session',
      body: request.toJson(),
    );
    return PlaybackSession.fromJson(json as Map<String, dynamic>);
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
    bool? completed,
  }) async {
    if (!_authSession.isSignedIn) return;
    await _apiClient.putJson(
      '/v1/activity/progress',
      body: {
        'profileId': profileId ?? _activeProfileId,
        'episodeId': episodeId,
        if (titleId != null && titleId.isNotEmpty) 'titleId': titleId,
        if (titleSlug != null && titleSlug.isNotEmpty) 'titleSlug': titleSlug,
        if (episodeSlug != null && episodeSlug.isNotEmpty)
          'episodeSlug': episodeSlug,
        if (title != null && title.isNotEmpty) 'title': title,
        if (episodeTitle != null && episodeTitle.isNotEmpty)
          'episodeTitle': episodeTitle,
        if (posterUrl != null && posterUrl.isNotEmpty) 'posterUrl': posterUrl,
        'positionSeconds': positionSeconds,
        'durationSeconds': durationSeconds,
        'completed': ?completed,
      },
    );
  }

  Future<void> saveLocalWatchProgress(ContinueWatchingItem item) async {
    await _localDb?.upsertWatchProgress(item, profileId: _activeProfileId);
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

  Future<List<SubtitleTrack>> fetchEpisodeSubtitles(String episodeId) async {
    final json = await _apiClient.getJson(
      '/v1/playback/subtitles/episode/${Uri.encodeComponent(episodeId)}',
    );
    final map = json as Map<String, dynamic>;
    final raw = (map['subtitles'] as List<dynamic>?) ?? const [];
    return raw
        .map((item) => SubtitleTrack.fromJson(item as Map<String, dynamic>))
        .toList(growable: false);
  }

  Future<SubtitleTrack> createVietsubTrack({
    String? url,
    String? content,
    String? label,
    bool translateToVi = true,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/playback/subtitles/vietsub',
      body: {
        if (url != null && url.trim().isNotEmpty) 'url': url.trim(),
        if (content != null && content.trim().isNotEmpty) 'content': content,
        if (label != null && label.trim().isNotEmpty) 'label': label.trim(),
        'translateToVi': translateToVi,
      },
    );
    final map = json as Map<String, dynamic>;
    return SubtitleTrack.fromJson(map['track'] as Map<String, dynamic>);
  }

  Future<List<AiDubCue>> fetchAiDubCues({
    String? vttUrl,
    String? vttText,
    bool translateToVi = false,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/playback/ai-dub/cues',
      body: {
        if (vttUrl != null && vttUrl.trim().isNotEmpty) 'vttUrl': vttUrl.trim(),
        if (vttText != null && vttText.trim().isNotEmpty) 'vttText': vttText,
        'translateToVi': translateToVi,
      },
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
    int startSeconds = 0,
  }) async {
    final json = await _apiClient.postJson(
      '/v1/playback/subtitles/auto-generate',
      body: {
        'episodeId': episodeId,
        if (sourceId != null && sourceId.trim().isNotEmpty)
          'sourceId': sourceId.trim(),
        if (startSeconds > 0) 'startSeconds': startSeconds,
      },
    );
    return AiSubtitleJobSnapshot.fromJson(json as Map<String, dynamic>);
  }

  Future<AiSubtitleJobSnapshot> fetchAutoGenerateVietsubStatus(
    String jobId,
  ) async {
    final json = await _apiClient.getJson(
      '/v1/playback/subtitles/auto-generate/${Uri.encodeComponent(jobId)}',
    );
    return AiSubtitleJobSnapshot.fromJson(json as Map<String, dynamic>);
  }
}
