class UserReviewItem {
  const UserReviewItem({
    required this.id,
    required this.titleSlug,
    required this.authorName,
    required this.rating,
    required this.comment,
    required this.origin,
    required this.isMine,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String titleSlug;
  final String authorName;
  final int rating;
  final String comment;
  final String origin;
  final bool isMine;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory UserReviewItem.fromJson(Map<String, dynamic> json) {
    final now = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final createdRaw = json['createdAt']?.toString();
    final updatedRaw = json['updatedAt']?.toString();
    final createdAt = createdRaw != null ? (DateTime.tryParse(createdRaw) ?? now) : now;
    final updatedAt = updatedRaw != null ? (DateTime.tryParse(updatedRaw) ?? createdAt) : createdAt;

    return UserReviewItem(
      id: json['id']?.toString() ?? '',
      titleSlug: json['titleSlug']?.toString() ?? '',
      authorName: json['authorName']?.toString() ?? 'Khán giả',
      rating: (json['rating'] as num?)?.toInt() ?? 0,
      comment: json['comment']?.toString() ?? '',
      origin: json['origin']?.toString() ?? 'app',
      isMine: (json['isMine'] as bool?) ?? false,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'titleSlug': titleSlug,
        'authorName': authorName,
        'rating': rating,
        'comment': comment,
        'origin': origin,
        'isMine': isMine,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
      };
}

class UserRatingSummary {
  const UserRatingSummary({
    required this.averageRating,
    required this.totalReviews,
    required this.distribution,
  });

  final double averageRating;
  final int totalReviews;
  final Map<int, int> distribution;

  factory UserRatingSummary.fromJson(Map<String, dynamic> json) {
    final parsedDist = <int, int>{1: 0, 2: 0, 3: 0, 4: 0, 5: 0};
    final rawDist = json['distribution'];
    if (rawDist is Map) {
      rawDist.forEach((key, value) {
        final star = int.tryParse(key.toString());
        if (star != null && star >= 1 && star <= 5) {
          parsedDist[star] = (value as num?)?.toInt() ?? 0;
        }
      });
    }

    return UserRatingSummary(
      averageRating: (json['averageRating'] as num?)?.toDouble() ?? 0.0,
      totalReviews: (json['totalReviews'] as num?)?.toInt() ?? 0,
      distribution: Map<int, int>.unmodifiable(parsedDist),
    );
  }

  Map<String, dynamic> toJson() => {
        'averageRating': averageRating,
        'totalReviews': totalReviews,
        'distribution': {
          for (final entry in distribution.entries) '${entry.key}': entry.value,
        },
      };
}

class ExternalRatingScore {
  const ExternalRatingScore({
    required this.source,
    required this.label,
    required this.rating,
    required this.scale,
    required this.votes,
    this.tags = const [],
  });

  final String source;
  final String label;
  final double rating;
  final int scale;
  final int votes;
  final List<String> tags;

  factory ExternalRatingScore.fromJson(Map<String, dynamic> json) {
    final rawTags = (json['tags'] as List<dynamic>?) ?? const [];
    return ExternalRatingScore(
      source: json['source']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      rating: (json['rating'] as num?)?.toDouble() ?? 0.0,
      scale: (json['scale'] as num?)?.toInt() ?? 10,
      votes: (json['votes'] as num?)?.toInt() ?? 0,
      tags: rawTags.map((e) => e.toString()).toList(growable: false),
    );
  }

  Map<String, dynamic> toJson() => {
        'source': source,
        'label': label,
        'rating': rating,
        'scale': scale,
        'votes': votes,
        'tags': tags,
      };
}

class TitleReviewsResponse {
  const TitleReviewsResponse({
    required this.titleSlug,
    required this.userSummary,
    required this.reviews,
    required this.total,
    this.myReview,
    this.externalRatings = const [],
  });

  final String titleSlug;
  final UserRatingSummary userSummary;
  final UserReviewItem? myReview;
  final List<ExternalRatingScore> externalRatings;
  final List<UserReviewItem> reviews;
  final int total;

  bool get hasMore => reviews.length < total;

  factory TitleReviewsResponse.fromJson(Map<String, dynamic> json) {
    final rawSummary =
        (json['userSummary'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final rawMyReview = json['myReview'] as Map<String, dynamic>?;
    final rawExternal = (json['externalRatings'] as List<dynamic>?) ?? const [];
    final rawReviews = (json['reviews'] as List<dynamic>?) ?? const [];

    return TitleReviewsResponse(
      titleSlug: json['titleSlug']?.toString() ?? '',
      userSummary: UserRatingSummary.fromJson(rawSummary),
      myReview: rawMyReview != null ? UserReviewItem.fromJson(rawMyReview) : null,
      externalRatings: rawExternal
          .map((item) => ExternalRatingScore.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      reviews: rawReviews
          .map((item) => UserReviewItem.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      total: (json['total'] as num?)?.toInt() ?? rawReviews.length,
    );
  }

  TitleReviewsResponse copyWith({
    UserRatingSummary? userSummary,
    UserReviewItem? myReview,
    bool clearMyReview = false,
    List<ExternalRatingScore>? externalRatings,
    List<UserReviewItem>? reviews,
    int? total,
  }) {
    return TitleReviewsResponse(
      titleSlug: titleSlug,
      userSummary: userSummary ?? this.userSummary,
      myReview: clearMyReview ? null : (myReview ?? this.myReview),
      externalRatings: externalRatings ?? this.externalRatings,
      reviews: reviews ?? this.reviews,
      total: total ?? this.total,
    );
  }
}

class SubmitReviewResult {
  const SubmitReviewResult({
    required this.review,
    required this.userSummary,
  });

  final UserReviewItem review;
  final UserRatingSummary userSummary;

  factory SubmitReviewResult.fromJson(Map<String, dynamic> json) {
    return SubmitReviewResult(
      review: UserReviewItem.fromJson(json['review'] as Map<String, dynamic>),
      userSummary: UserRatingSummary.fromJson(
        (json['userSummary'] as Map<String, dynamic>?) ?? const <String, dynamic>{},
      ),
    );
  }
}

class RatingsDatasetInfo {
  const RatingsDatasetInfo({
    required this.loaded,
    required this.loading,
    required this.fileExists,
    this.count = 0,
    this.moviesCount = 0,
    this.ratingsCount = 0,
  });

  final bool loaded;
  final bool loading;
  final bool fileExists;
  final int count;
  final int moviesCount;
  final int ratingsCount;

  factory RatingsDatasetInfo.fromJson(Map<String, dynamic> json) {
    return RatingsDatasetInfo(
      loaded: (json['loaded'] as bool?) ?? false,
      loading: (json['loading'] as bool?) ?? false,
      fileExists: (json['fileExists'] as bool?) ?? false,
      count: (json['count'] as num?)?.toInt() ?? 0,
      moviesCount: (json['moviesCount'] as num?)?.toInt() ?? 0,
      ratingsCount: (json['ratingsCount'] as num?)?.toInt() ?? 0,
    );
  }
}

class RatingsDatasetStatus {
  const RatingsDatasetStatus({
    required this.imdb,
    required this.community,
  });

  final RatingsDatasetInfo imdb;
  final RatingsDatasetInfo community;

  factory RatingsDatasetStatus.fromJson(Map<String, dynamic> json) {
    final rawImdb =
        (json['imdb'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final rawCommunity =
        (json['movielens'] as Map<String, dynamic>?) ??
            (json['community'] as Map<String, dynamic>?) ??
            const <String, dynamic>{};
    return RatingsDatasetStatus(
      imdb: RatingsDatasetInfo.fromJson(rawImdb),
      community: RatingsDatasetInfo.fromJson(rawCommunity),
    );
  }
}

class AdminRecentReviewsResponse {
  const AdminRecentReviewsResponse({
    required this.reviews,
    required this.total,
    this.datasets,
  });

  final List<UserReviewItem> reviews;
  final int total;

  bool get hasMore => reviews.length < total;
  final RatingsDatasetStatus? datasets;

  factory AdminRecentReviewsResponse.fromJson(Map<String, dynamic> json) {
    final rawReviews = (json['reviews'] as List<dynamic>?) ?? const [];
    final rawDatasets = json['datasets'] as Map<String, dynamic>?;
    return AdminRecentReviewsResponse(
      reviews: rawReviews
          .map((item) => UserReviewItem.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      total: (json['total'] as num?)?.toInt() ?? rawReviews.length,
      datasets: rawDatasets != null
          ? RatingsDatasetStatus.fromJson(rawDatasets)
          : null,
    );
  }
}

class EpisodeCommentItem {
  const EpisodeCommentItem({
    required this.id,
    required this.titleSlug,
    required this.episodeId,
    this.episodeNumber,
    this.episodeTitle,
    this.parentId,
    this.isSpoiler = false,
    this.likeCount = 0,
    this.isLikedByMe = false,
    required this.authorName,
    this.rating,
    required this.comment,
    required this.createdAt,
    required this.updatedAt,
    this.isMine = false,
    this.replyCount = 0,
    this.replies = const [],
  });

  final String id;
  final String titleSlug;
  final String episodeId;
  final int? episodeNumber;
  final String? episodeTitle;
  final String? parentId;
  final bool isSpoiler;
  final int likeCount;
  final bool isLikedByMe;
  final String authorName;
  final int? rating;
  final String comment;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool isMine;
  final int replyCount;
  final List<EpisodeCommentItem> replies;

  factory EpisodeCommentItem.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    final rawReplies = (json['replies'] as List<dynamic>?) ?? const [];
    final parsedReplies = rawReplies
        .whereType<Map<String, dynamic>>()
        .map(EpisodeCommentItem.fromJson)
        .toList(growable: false);
    final rawReplyCount = (json['replyCount'] as num?)?.toInt();

    return EpisodeCommentItem(
      id: json['id']?.toString() ?? '',
      titleSlug: json['titleSlug']?.toString() ?? '',
      episodeId: json['episodeId']?.toString() ?? '',
      episodeNumber: (json['episodeNumber'] as num?)?.toInt(),
      episodeTitle: json['episodeTitle']?.toString(),
      parentId: json['parentId']?.toString(),
      isSpoiler: (json['isSpoiler'] as bool?) ?? false,
      likeCount: (json['likeCount'] as num?)?.toInt() ?? 0,
      isLikedByMe: (json['isLikedByMe'] as bool?) ?? false,
      authorName: json['authorName']?.toString() ?? 'Khán giả',
      rating: (json['rating'] as num?)?.toInt(),
      comment: json['comment']?.toString() ?? '',
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ?? now,
      updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? '') ?? now,
      isMine: (json['isMine'] as bool?) ?? false,
      replyCount: rawReplyCount ?? parsedReplies.length,
      replies: parsedReplies,
    );
  }

  EpisodeCommentItem copyWith({
    int? likeCount,
    bool? isLikedByMe,
    int? replyCount,
    List<EpisodeCommentItem>? replies,
  }) {
    return EpisodeCommentItem(
      id: id,
      titleSlug: titleSlug,
      episodeId: episodeId,
      episodeNumber: episodeNumber,
      episodeTitle: episodeTitle,
      parentId: parentId,
      isSpoiler: isSpoiler,
      likeCount: likeCount ?? this.likeCount,
      isLikedByMe: isLikedByMe ?? this.isLikedByMe,
      authorName: authorName,
      rating: rating,
      comment: comment,
      createdAt: createdAt,
      updatedAt: updatedAt,
      isMine: isMine,
      replyCount: replyCount ?? this.replyCount,
      replies: replies ?? this.replies,
    );
  }
}

class ToggleCommentLikeResult {
  const ToggleCommentLikeResult({
    required this.commentId,
    required this.liked,
    required this.likeCount,
  });

  final String commentId;
  final bool liked;
  final int likeCount;

  factory ToggleCommentLikeResult.fromJson(Map<String, dynamic> json) {
    return ToggleCommentLikeResult(
      commentId: json['commentId']?.toString() ?? '',
      liked: (json['liked'] as bool?) ?? false,
      likeCount: (json['likeCount'] as num?)?.toInt() ?? 0,
    );
  }
}

class EpisodeCommentsSummary {
  const EpisodeCommentsSummary({
    required this.count,
    required this.ratedCount,
    this.averageRating,
  });

  final int count;
  final int ratedCount;
  final double? averageRating;

  factory EpisodeCommentsSummary.fromJson(Map<String, dynamic> json) {
    return EpisodeCommentsSummary(
      count: (json['count'] as num?)?.toInt() ?? 0,
      ratedCount: (json['ratedCount'] as num?)?.toInt() ?? 0,
      averageRating: (json['averageRating'] as num?)?.toDouble(),
    );
  }
}

class EpisodeCommentsResponse {
  const EpisodeCommentsResponse({
    required this.titleSlug,
    this.episodeId,
    required this.summary,
    required this.comments,
    required this.page,
    required this.limit,
    required this.total,
  });

  final String titleSlug;
  final String? episodeId;
  final EpisodeCommentsSummary summary;
  final List<EpisodeCommentItem> comments;
  final int page;
  final int limit;
  final int total;

  bool get hasMore => comments.length < total;

  factory EpisodeCommentsResponse.fromJson(Map<String, dynamic> json) {
    final rawComments = (json['comments'] as List<dynamic>?) ?? const [];
    final rawSummary =
        (json['summary'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    return EpisodeCommentsResponse(
      titleSlug: json['titleSlug']?.toString() ?? '',
      episodeId: json['episodeId']?.toString(),
      summary: EpisodeCommentsSummary.fromJson(rawSummary),
      comments: rawComments
          .map((item) => EpisodeCommentItem.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      page: (json['page'] as num?)?.toInt() ?? 1,
      limit: (json['limit'] as num?)?.toInt() ?? 20,
      total: (json['total'] as num?)?.toInt() ?? rawComments.length,
    );
  }

  EpisodeCommentsResponse copyWith({
    EpisodeCommentsSummary? summary,
    List<EpisodeCommentItem>? comments,
    int? page,
    int? limit,
    int? total,
  }) {
    return EpisodeCommentsResponse(
      titleSlug: titleSlug,
      episodeId: episodeId,
      summary: summary ?? this.summary,
      comments: comments ?? this.comments,
      page: page ?? this.page,
      limit: limit ?? this.limit,
      total: total ?? this.total,
    );
  }
}

class CreateEpisodeCommentResult {
  const CreateEpisodeCommentResult({
    required this.comment,
    required this.summary,
  });

  final EpisodeCommentItem comment;
  final EpisodeCommentsSummary summary;

  factory CreateEpisodeCommentResult.fromJson(Map<String, dynamic> json) {
    return CreateEpisodeCommentResult(
      comment: EpisodeCommentItem.fromJson(json['comment'] as Map<String, dynamic>),
      summary: EpisodeCommentsSummary.fromJson(
        (json['summary'] as Map<String, dynamic>?) ?? const <String, dynamic>{},
      ),
    );
  }
}
