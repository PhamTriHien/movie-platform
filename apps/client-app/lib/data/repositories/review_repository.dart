import '../../domain/models/review_models.dart';
import '../../domain/ports/auth_session_port.dart';
import '../services/api_client.dart';

class ReviewRepository {
  ReviewRepository({
    required this._apiClient,
    required this._authSession,
  });

  final ApiClient _apiClient;
  final AuthSessionPort _authSession;

  Future<TitleReviewsResponse> fetchTitleReviews(
    String slug, {
    int page = 1,
    int limit = 20,
  }) async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final json = await _apiClient.getJson(
      '/v1/reviews/titles/${Uri.encodeComponent(slug)}',
      queryParameters: {
        'page': '$page',
        'limit': '$limit',
        'deviceFingerprint': fingerprint,
      },
      headers: {
        'x-device-fingerprint': fingerprint,
      },
    );
    return TitleReviewsResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<SubmitReviewResult> submitReview({
    required String slug,
    String? titleId,
    required int rating,
    required String comment,
    required String authorName,
  }) async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final json = await _apiClient.postJson(
      '/v1/reviews/titles/${Uri.encodeComponent(slug)}',
      headers: {
        'x-device-fingerprint': fingerprint,
      },
      body: {
        if (titleId != null && titleId.isNotEmpty) 'titleId': titleId,
        'rating': rating,
        'comment': comment,
        'authorName': authorName,
        'deviceFingerprint': fingerprint,
      },
    );
    return SubmitReviewResult.fromJson(json as Map<String, dynamic>);
  }

  Future<UserRatingSummary?> deleteReview({
    required String slug,
    required String reviewId,
  }) async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final json = await _apiClient.deleteJson(
      '/v1/reviews/titles/${Uri.encodeComponent(slug)}/${Uri.encodeComponent(reviewId)}',
      queryParameters: {
        'deviceFingerprint': fingerprint,
      },
      headers: {
        'x-device-fingerprint': fingerprint,
      },
    );
    if (json is Map<String, dynamic> && json['userSummary'] is Map<String, dynamic>) {
      return UserRatingSummary.fromJson(
        json['userSummary'] as Map<String, dynamic>,
      );
    }
    return null;
  }

  Future<RatingsDatasetStatus> fetchDatasetsStatus() async {
    final json = await _apiClient.getJson(
      '/v1/reviews/datasets/status',
      authenticated: false,
    );
    return RatingsDatasetStatus.fromJson(json as Map<String, dynamic>);
  }

  Future<AdminRecentReviewsResponse> fetchAdminRecentReviews({
    int page = 1,
    int limit = 30,
  }) async {
    final json = await _apiClient.getJson(
      '/v1/reviews/admin/recent',
      queryParameters: {
        'page': '$page',
        'limit': '$limit',
      },
    );
    return AdminRecentReviewsResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<EpisodeCommentsResponse> fetchEpisodeComments(
    String slug, {
    String? episodeId,
    int page = 1,
    int limit = 20,
  }) async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final json = await _apiClient.getJson(
      '/v1/reviews/titles/${Uri.encodeComponent(slug)}/comments',
      queryParameters: {
        if (episodeId != null && episodeId.isNotEmpty) 'episodeId': episodeId,
        'page': '$page',
        'limit': '$limit',
        'deviceFingerprint': fingerprint,
      },
      headers: {
        'x-device-fingerprint': fingerprint,
      },
    );
    return EpisodeCommentsResponse.fromJson(json as Map<String, dynamic>);
  }

  Future<CreateEpisodeCommentResult> createEpisodeComment({
    required String slug,
    String? titleId,
    required String episodeId,
    int? episodeNumber,
    String? episodeTitle,
    String? parentId,
    bool isSpoiler = false,
    required String authorName,
    int? rating,
    required String comment,
  }) async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final json = await _apiClient.postJson(
      '/v1/reviews/titles/${Uri.encodeComponent(slug)}/comments',
      headers: {
        'x-device-fingerprint': fingerprint,
      },
      body: {
        if (titleId != null && titleId.isNotEmpty) 'titleId': titleId,
        'episodeId': episodeId,
        'episodeNumber': ?episodeNumber,
        if (episodeTitle != null && episodeTitle.isNotEmpty) 'episodeTitle': episodeTitle,
        if (parentId != null && parentId.isNotEmpty) 'parentId': parentId,
        if (isSpoiler) 'isSpoiler': true,
        'authorName': authorName,
        'rating': ?rating,
        'comment': comment,
        'deviceFingerprint': fingerprint,
      },
    );
    return CreateEpisodeCommentResult.fromJson(json as Map<String, dynamic>);
  }

  Future<ToggleCommentLikeResult> toggleEpisodeCommentLike({
    required String slug,
    required String commentId,
  }) async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final json = await _apiClient.postJson(
      '/v1/reviews/titles/${Uri.encodeComponent(slug)}/comments/${Uri.encodeComponent(commentId)}/like',
      headers: {
        'x-device-fingerprint': fingerprint,
      },
      body: {
        'deviceFingerprint': fingerprint,
      },
    );
    return ToggleCommentLikeResult.fromJson(json as Map<String, dynamic>);
  }

  Future<bool> deleteEpisodeComment({
    required String slug,
    required String commentId,
  }) async {
    final fingerprint = await _authSession.getOrCreateDeviceFingerprint();
    final json = await _apiClient.deleteJson(
      '/v1/reviews/titles/${Uri.encodeComponent(slug)}/comments/${Uri.encodeComponent(commentId)}',
      queryParameters: {
        'deviceFingerprint': fingerprint,
      },
      headers: {
        'x-device-fingerprint': fingerprint,
      },
    );
    return json is Map<String, dynamic> && json['deleted'] == true;
  }
}
