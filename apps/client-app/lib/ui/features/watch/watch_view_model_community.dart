part of 'watch_view_model.dart';

extension WatchViewModelCommunity on WatchViewModel {
  Future<void> _initOnlineCommunityAndStatus(TitleDetail titleDetail) async {
    try {
      if (_authSession.isSignedIn) {
        final watchlist =
            await _catalogRepository.fetchWatchlist(includeRemote: true);
        isInWatchlist = watchlist.any((item) => item.id == titleDetail.id);
      } else {
        isInWatchlist = await _catalogRepository.isTitleInLocalWatchlist(
          titleDetail.id,
        );
      }
      if (!_disposed) {
        _notifyStateChanged();
      }
    } catch (_) {
      try {
        isInWatchlist = await _catalogRepository.isTitleInLocalWatchlist(
          titleDetail.id,
        );
        if (!_disposed) {
          _notifyStateChanged();
        }
      } catch (_) {}
    }
    await loadReviews();
  }

  Future<void> _onEpisodeChangedForCommunity(EpisodeItem episode) async {
    await Future.wait([
      _refreshCurrentEpisodeDownloadState(episode.id),
      loadEpisodeComments(resetPage: true),
    ]);
  }

  Future<void> _refreshCurrentEpisodeDownloadState(String episodeId) async {
    try {
      final downloads = await _offlineRepository.syncAndListDownloads();
      if (_disposed || currentEpisode?.id != episodeId) return;
      final downloaded = downloads.any(
        (d) =>
            d.episodeId == episodeId &&
            d.status == OfflineDownloadStatus.active,
      );
      if (isCurrentEpisodeDownloaded != downloaded) {
        isCurrentEpisodeDownloaded = downloaded;
        _notifyStateChanged();
      }
    } catch (_) {}
  }

  Future<void> toggleWatchlist() async {
    final titleDetail = detail;
    if (titleDetail == null || isTogglingWatchlist) return;

    isTogglingWatchlist = true;
    _notifyStateChanged();
    try {
      if (isInWatchlist) {
        await _catalogRepository.removeFromWatchlist(
          titleDetail.id,
          syncRemote: _authSession.isSignedIn,
        );
        isInWatchlist = false;
      } else {
        await _catalogRepository.saveToWatchlist(
          titleDetail,
          syncRemote: _authSession.isSignedIn,
        );
        isInWatchlist = true;
      }
    } catch (_) {
    } finally {
      isTogglingWatchlist = false;
      if (!_disposed) {
        _notifyStateChanged();
      }
    }
  }

  Future<String?> downloadCurrentEpisode() async {
    final titleDetail = detail;
    final episode = currentEpisode;
    if (titleDetail == null || episode == null) return null;
    if (!capabilities.supportsDownload) return null;
    if (isDownloadingCurrentEpisode || isCurrentEpisodeDownloaded) return null;

    isDownloadingCurrentEpisode = true;
    currentEpisodeDownloadProgress = 0.0;
    _notifyStateChanged();

    final subtitles = allSubtitles;
    final subToDownload = selectedSubtitle ??
        subtitles.cast<SubtitleTrack?>().firstWhere(
              (s) =>
                  s != null &&
                  (s.languageCode.toLowerCase().startsWith('vi') ||
                      s.isDefault),
              orElse: () => subtitles.isNotEmpty ? subtitles.first : null,
            );

    try {
      await _offlineRepository.authorizeAndDownload(
        title: titleDetail,
        episode: episode,
        subtitleUrl: subToDownload?.url,
        subtitleLanguage: subToDownload?.languageCode,
        subtitleLabel: subToDownload?.label,
        onProgress: (completed, total) {
          if (total > 0 && !_disposed && currentEpisode?.id == episode.id) {
            currentEpisodeDownloadProgress = completed / total;
          }
        },
      );
      if (!_disposed && currentEpisode?.id == episode.id) {
        isCurrentEpisodeDownloaded = true;
      }
      return null;
    } on DownloadCancelledException {
      return null;
    } catch (e) {
      return formatUserError(e);
    } finally {
      if (!_disposed) {
        isDownloadingCurrentEpisode = false;
        currentEpisodeDownloadProgress = null;
        _notifyStateChanged();
      }
    }
  }

  Future<void> loadReviews() async {
    final repo = reviewRepository;
    if (repo == null) return;

    final epoch = ++_reviewsEpoch;
    isLoadingReviews = true;
    isLoadingMoreReviews = false;
    reviewsErrorMessage = null;
    _reviewsPage = 1;
    if (!_disposed) {
      _notifyStateChanged();
    }

    try {
      final fetched = await repo.fetchTitleReviews(
        slug,
        page: 1,
        limit: WatchViewModel._communityPageSize,
      );
      if (_disposed || epoch != _reviewsEpoch) return;
      reviewsResponse = fetched;
    } catch (e) {
      if (_disposed || epoch != _reviewsEpoch) return;
      reviewsErrorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _reviewsEpoch) {
        isLoadingReviews = false;
        _notifyStateChanged();
      }
    }
  }

  Future<void> loadMoreReviews() async {
    final repo = reviewRepository;
    final current = reviewsResponse;
    if (repo == null ||
        current == null ||
        isLoadingMoreReviews ||
        isSubmittingReview ||
        !current.hasMore) {
      return;
    }

    final epoch = _reviewsEpoch;
    isLoadingMoreReviews = true;
    _notifyStateChanged();

    try {
      final nextPage = _reviewsPage + 1;
      final fetched = await repo.fetchTitleReviews(
        slug,
        page: nextPage,
        limit: WatchViewModel._communityPageSize,
      );
      if (_disposed || epoch != _reviewsEpoch || isSubmittingReview) return;
      final seenIds = current.reviews.map((item) => item.id).toSet();
      final merged = <UserReviewItem>[
        ...current.reviews,
        for (final item in fetched.reviews)
          if (!seenIds.contains(item.id)) item,
      ];
      _reviewsPage = nextPage;
      reviewsResponse = fetched.copyWith(reviews: merged);
    } catch (e) {
      if (_disposed || epoch != _reviewsEpoch) return;
      reviewActionErrorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _reviewsEpoch) {
        isLoadingMoreReviews = false;
        _notifyStateChanged();
      }
    }
  }

  Future<bool> submitTitleReview({
    required int rating,
    required String comment,
    required String authorName,
  }) async {
    final repo = reviewRepository;
    if (repo == null) return false;

    final epoch = ++_reviewsEpoch;
    isLoadingMoreReviews = false;
    isSubmittingReview = true;
    reviewActionErrorMessage = null;
    _notifyStateChanged();

    try {
      final trimmedName = authorName.trim();
      final resolvedName = trimmedName.isEmpty ? defaultAuthorName : trimmedName;
      final result = await repo.submitReview(
        slug: slug,
        titleId: detail?.id,
        rating: rating,
        comment: comment.trim(),
        authorName: resolvedName,
      );
      if (_disposed || epoch != _reviewsEpoch) return true;

      final current = reviewsResponse;
      final existingReviews = current?.reviews ?? const <UserReviewItem>[];
      final existingIndex = existingReviews.indexWhere(
        (item) => item.id == result.review.id || item.isMine,
      );
      final updatedReviews = <UserReviewItem>[
        result.review,
        for (var i = 0; i < existingReviews.length; i++)
          if (i != existingIndex) existingReviews[i],
      ];
      final nextTotal = existingIndex >= 0
          ? math.max(current?.total ?? updatedReviews.length, updatedReviews.length)
          : math.max((current?.total ?? 0) + 1, result.userSummary.totalReviews);

      reviewsResponse = TitleReviewsResponse(
        titleSlug: current?.titleSlug.isNotEmpty == true ? current!.titleSlug : slug,
        userSummary: result.userSummary,
        myReview: result.review,
        externalRatings: current?.externalRatings ?? const [],
        reviews: updatedReviews,
        total: nextTotal,
      );
      return true;
    } catch (e) {
      if (_disposed || epoch != _reviewsEpoch) return false;
      reviewActionErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed && epoch == _reviewsEpoch) {
        isSubmittingReview = false;
        _notifyStateChanged();
      }
    }
  }

  Future<bool> deleteMyTitleReview() async {
    final repo = reviewRepository;
    final current = reviewsResponse;
    final myReview = current?.myReview;
    if (repo == null || current == null || myReview == null) return false;

    final epoch = ++_reviewsEpoch;
    isLoadingMoreReviews = false;
    isSubmittingReview = true;
    reviewActionErrorMessage = null;
    _notifyStateChanged();

    try {
      final nextSummary = await repo.deleteReview(
        slug: slug,
        reviewId: myReview.id,
      );
      if (_disposed || epoch != _reviewsEpoch) return true;

      final remainingReviews = current.reviews
          .where((item) => item.id != myReview.id && !item.isMine)
          .toList(growable: false);

      reviewsResponse = current.copyWith(
        userSummary: nextSummary ?? current.userSummary,
        clearMyReview: true,
        reviews: remainingReviews,
        total: math.max(0, current.total - 1),
      );
      unawaited(loadReviews());
      return true;
    } catch (e) {
      if (_disposed || epoch != _reviewsEpoch) return false;
      reviewActionErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed && epoch == _reviewsEpoch) {
        isSubmittingReview = false;
        _notifyStateChanged();
      }
    }
  }

  Future<void> setCommentsFilterOnlyCurrentEpisode(bool onlyCurrent) async {
    if (commentsOnlyCurrentEpisode == onlyCurrent) return;
    commentsOnlyCurrentEpisode = onlyCurrent;
    await loadEpisodeComments(resetPage: true);
  }

  Future<void> loadEpisodeComments({bool resetPage = true}) async {
    final repo = reviewRepository;
    if (repo == null) return;

    final episodeId =
        commentsOnlyCurrentEpisode ? currentEpisode?.id : null;
    if (commentsOnlyCurrentEpisode && (episodeId == null || episodeId.isEmpty)) {
      return;
    }

    final epoch = ++_episodeCommentsEpoch;
    if (resetPage) {
      _episodeCommentsPage = 1;
    }
    isLoadingEpisodeComments = true;
    isLoadingMoreEpisodeComments = false;
    episodeCommentsErrorMessage = null;
    if (!_disposed) {
      _notifyStateChanged();
    }

    try {
      final fetched = await repo.fetchEpisodeComments(
        slug,
        episodeId: episodeId,
        page: 1,
        limit: WatchViewModel._communityPageSize,
      );
      if (_disposed || epoch != _episodeCommentsEpoch) return;
      episodeCommentsResponse = fetched;
    } catch (e) {
      if (_disposed || epoch != _episodeCommentsEpoch) return;
      episodeCommentsErrorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _episodeCommentsEpoch) {
        isLoadingEpisodeComments = false;
        _notifyStateChanged();
      }
    }
  }

  Future<void> loadMoreEpisodeComments() async {
    final repo = reviewRepository;
    final current = episodeCommentsResponse;
    if (repo == null ||
        current == null ||
        isLoadingMoreEpisodeComments ||
        !current.hasMore) {
      return;
    }

    final epoch = _episodeCommentsEpoch;
    isLoadingMoreEpisodeComments = true;
    _notifyStateChanged();

    try {
      final nextPage = _episodeCommentsPage + 1;
      final fetched = await repo.fetchEpisodeComments(
        slug,
        episodeId: commentsOnlyCurrentEpisode ? currentEpisode?.id : null,
        page: nextPage,
        limit: WatchViewModel._communityPageSize,
      );
      if (_disposed || epoch != _episodeCommentsEpoch) return;
      final seenIds = current.comments.map((item) => item.id).toSet();
      final merged = <EpisodeCommentItem>[
        ...current.comments,
        for (final item in fetched.comments)
          if (!seenIds.contains(item.id)) item,
      ];
      _episodeCommentsPage = nextPage;
      episodeCommentsResponse = fetched.copyWith(comments: merged);
    } catch (e) {
      if (_disposed || epoch != _episodeCommentsEpoch) return;
      episodeCommentActionErrorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _episodeCommentsEpoch) {
        isLoadingMoreEpisodeComments = false;
        _notifyStateChanged();
      }
    }
  }

  void setReplyingTo(EpisodeCommentItem? comment) {
    replyingToComment = comment;
    _notifyStateChanged();
  }

  void setCommentIsSpoiler(bool value) {
    commentIsSpoiler = value;
    _notifyStateChanged();
  }

  void revealSpoilerComment(String commentId) {
    if (revealedSpoilerCommentIds.add(commentId)) {
      _notifyStateChanged();
    }
  }

  Future<bool> submitEpisodeComment({
    required String authorName,
    int? rating,
    required String comment,
  }) async {
    final repo = reviewRepository;
    final episode = currentEpisode;
    if (repo == null || episode == null) return false;

    final cleanComment = comment.trim();
    if (cleanComment.isEmpty) {
      episodeCommentActionErrorMessage = 'Vui lòng nhập nội dung bình luận.';
      _notifyStateChanged();
      return false;
    }

    isSubmittingEpisodeComment = true;
    episodeCommentActionErrorMessage = null;
    _notifyStateChanged();

    final parent = replyingToComment;

    try {
      final trimmedName = authorName.trim();
      final resolvedName = trimmedName.isEmpty ? defaultAuthorName : trimmedName;
      final result = await repo.createEpisodeComment(
        slug: slug,
        titleId: detail?.id,
        episodeId: episode.id,
        episodeNumber: episode.episodeNumber,
        episodeTitle: episode.title,
        parentId: parent?.id,
        isSpoiler: commentIsSpoiler,
        authorName: resolvedName,
        rating: parent != null ? null : rating,
        comment: cleanComment,
      );
      if (_disposed) return true;

      final current = episodeCommentsResponse;
      if (parent != null && current != null) {
        final updatedComments = current.comments.map((item) {
          if (item.id != parent.id) return item;
          final nextReplies = [...item.replies, result.comment];
          return item.copyWith(
            replyCount: nextReplies.length,
            replies: nextReplies,
          );
        }).toList(growable: false);
        episodeCommentsResponse = current.copyWith(
          summary: result.summary,
          comments: updatedComments,
        );
      } else {
        final nextComments = <EpisodeCommentItem>[
          result.comment,
          ...(current?.comments ?? const <EpisodeCommentItem>[]),
        ];
        final nextTotal = math.max(
          (current?.total ?? 0) + 1,
          nextComments.length,
        );
        episodeCommentsResponse = EpisodeCommentsResponse(
          titleSlug: slug,
          episodeId: commentsOnlyCurrentEpisode ? episode.id : null,
          summary: result.summary,
          comments: nextComments,
          page: current?.page ?? 1,
          limit: current?.limit ?? WatchViewModel._communityPageSize,
          total: nextTotal,
        );
      }

      replyingToComment = null;
      commentIsSpoiler = false;
      return true;
    } catch (e) {
      if (_disposed) return false;
      episodeCommentActionErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed) {
        isSubmittingEpisodeComment = false;
        _notifyStateChanged();
      }
    }
  }

  Future<void> toggleCommentLike(String commentId) async {
    final repo = reviewRepository;
    if (repo == null) return;
    try {
      final res = await repo.toggleEpisodeCommentLike(
        slug: slug,
        commentId: commentId,
      );
      if (_disposed) return;
      final current = episodeCommentsResponse;
      if (current == null) return;

      EpisodeCommentItem updateNode(EpisodeCommentItem item) {
        final updatedReplies = item.replies.map(updateNode).toList(growable: false);
        if (item.id == res.commentId) {
          return item.copyWith(
            likeCount: res.likeCount,
            isLikedByMe: res.liked,
            replies: updatedReplies,
          );
        }
        return item.copyWith(replies: updatedReplies);
      }

      episodeCommentsResponse = current.copyWith(
        comments: current.comments.map(updateNode).toList(growable: false),
      );
      _notifyStateChanged();
    } catch (e) {
      if (!_disposed) {
        episodeCommentActionErrorMessage = formatUserError(e);
        _notifyStateChanged();
      }
    }
  }

  Future<String?> reportComment({
    required EpisodeCommentItem comment,
    required String reason,
    String details = '',
  }) async {
    final repo = commercialRepository;
    if (repo == null) return 'Chức năng báo cáo chưa khả dụng.';
    try {
      await repo.createReport(
        reportType: 'comment_abuse',
        titleSlug: slug,
        episodeId: comment.episodeId,
        targetId: comment.id,
        reason: reason,
        details: details,
      );
      return null;
    } catch (e) {
      return formatUserError(e);
    }
  }

  Future<String?> reportBrokenStream({
    String reportType = 'broken_stream',
    required String reason,
    String details = '',
  }) async {
    final repo = commercialRepository;
    if (repo == null) return 'Chức năng báo lỗi chưa khả dụng.';
    try {
      await repo.createReport(
        reportType: reportType,
        titleSlug: slug,
        episodeId: currentEpisode?.id,
        targetId: selectedSourceId,
        reason: reason,
        details: details,
      );
      return null;
    } catch (e) {
      return formatUserError(e);
    }
  }

  Future<bool> deleteEpisodeComment(String commentId) async {
    final repo = reviewRepository;
    if (repo == null) return false;

    episodeCommentActionErrorMessage = null;
    try {
      final ok = await repo.deleteEpisodeComment(
        slug: slug,
        commentId: commentId,
      );
      if (!ok || _disposed) return ok;

      final current = episodeCommentsResponse;
      if (current != null) {
        final remaining = current.comments
            .where((item) => item.id != commentId)
            .toList(growable: false);
        episodeCommentsResponse = current.copyWith(
          comments: remaining,
          total: math.max(0, current.total - 1),
        );
        _notifyStateChanged();
      }
      unawaited(loadEpisodeComments(resetPage: false));
      return true;
    } catch (e) {
      if (!_disposed) {
        episodeCommentActionErrorMessage = formatUserError(e);
        _notifyStateChanged();
      }
      return false;
    }
  }
}
