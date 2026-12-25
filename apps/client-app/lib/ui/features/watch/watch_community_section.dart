import 'package:flutter/material.dart';

import '../../../domain/models/review_models.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/skeleton_box.dart';
import '../../core/tv_focus_utils.dart';
import 'watch_view_model.dart';

class WatchCommunitySection extends StatefulWidget {
  const WatchCommunitySection({
    super.key,
    required this.viewModel,
    this.compact = false,
  });

  final WatchViewModel viewModel;
  final bool compact;

  @override
  State<WatchCommunitySection> createState() => _WatchCommunitySectionState();
}

class _WatchCommunitySectionState extends State<WatchCommunitySection> {
  int _activeTab = 0;

  late final TextEditingController _commentAuthorController;
  late final TextEditingController _commentBodyController;
  int? _selectedEpisodeRating;

  late final TextEditingController _reviewAuthorController;
  late final TextEditingController _reviewBodyController;
  int _selectedMovieRating = 5;
  String? _syncedTitleSlug;
  String? _syncedMyReviewId;
  int? _syncedMyReviewRating;
  String? _syncedMyReviewComment;
  String? _syncedMyReviewAuthor;
  bool _commentAuthorTouched = false;
  bool _reviewAuthorTouched = false;

  @override
  void initState() {
    super.initState();
    _syncedTitleSlug = widget.viewModel.slug;
    final defaultAuthor = widget.viewModel.defaultAuthorName;
    _commentAuthorController = TextEditingController(text: defaultAuthor);
    _commentBodyController = TextEditingController();
    _reviewAuthorController = TextEditingController(text: defaultAuthor);
    _reviewBodyController = TextEditingController();
  }

  @override
  void dispose() {
    _commentAuthorController.dispose();
    _commentBodyController.dispose();
    _reviewAuthorController.dispose();
    _reviewBodyController.dispose();
    super.dispose();
  }

  void _syncDefaultsFromViewModel() {
    final vm = widget.viewModel;
    final slug = vm.slug;
    if (_syncedTitleSlug != slug) {
      _syncedTitleSlug = slug;
      _syncedMyReviewId = null;
      _syncedMyReviewRating = null;
      _syncedMyReviewComment = null;
      _syncedMyReviewAuthor = null;
      _commentAuthorTouched = false;
      _reviewAuthorTouched = false;
      final defaultAuthor = vm.defaultAuthorName;
      _commentAuthorController.text = defaultAuthor;
      _reviewAuthorController.text = defaultAuthor;
    } else if (!_commentAuthorTouched && _commentAuthorController.text.isEmpty) {
      _commentAuthorController.text = vm.defaultAuthorName;
    }

    final myReview = vm.reviewsResponse?.myReview;
    if (myReview == null) {
      if (_syncedMyReviewId != null) {
        _syncedMyReviewId = null;
        _syncedMyReviewRating = null;
        _syncedMyReviewComment = null;
        _syncedMyReviewAuthor = null;
        _selectedMovieRating = 5;
        _reviewBodyController.clear();
        if (!_reviewAuthorTouched) {
          _reviewAuthorController.text = vm.defaultAuthorName;
        }
      }
      return;
    }

    if (_syncedMyReviewId == myReview.id &&
        _syncedMyReviewRating == myReview.rating &&
        _syncedMyReviewComment == myReview.comment &&
        _syncedMyReviewAuthor == myReview.authorName) {
      return;
    }

    _syncedMyReviewId = myReview.id;
    _syncedMyReviewRating = myReview.rating;
    _syncedMyReviewComment = myReview.comment;
    _syncedMyReviewAuthor = myReview.authorName;
    _selectedMovieRating = myReview.rating.clamp(1, 5);
    _reviewBodyController.text = myReview.comment;
    if (!_reviewAuthorTouched) {
      _reviewAuthorController.text = myReview.authorName;
    }
  }

  Future<void> _submitComment() async {
    final ok = await widget.viewModel.submitEpisodeComment(
      authorName: _commentAuthorController.text,
      rating: _selectedEpisodeRating,
      comment: _commentBodyController.text,
    );
    if (!mounted || !ok) return;
    _commentBodyController.clear();
    setState(() => _selectedEpisodeRating = null);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Đã gửi bình luận của bạn.')),
    );
  }

  Future<void> _openReportCommentDialog(EpisodeCommentItem comment) async {
    final reasonController = TextEditingController();
    var isSubmitting = false;
    final messenger = ScaffoldMessenger.of(context);

    try {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              return AlertDialog(
                title: const Text('Báo cáo bình luận'),
                content: SizedBox(
                  width: 380,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Bình luận của ${comment.authorName}: "${comment.comment}"',
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: reasonController,
                        decoration: const InputDecoration(
                          labelText: 'Lý do báo cáo',
                          hintText: 'Ví dụ: Tiết lộ nội dung, ngôn từ không phù hợp...',
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: isSubmitting
                        ? null
                        : () => Navigator.of(dialogContext).pop(),
                    child: const Text('Hủy'),
                  ),
                  FilledButton(
                    onPressed: isSubmitting
                        ? null
                        : () async {
                            final reason = reasonController.text.trim();
                            if (reason.length < 2) {
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text('Vui lòng nhập lý do báo cáo.'),
                                ),
                              );
                              return;
                            }
                            setDialogState(() => isSubmitting = true);
                            final err = await widget.viewModel.reportComment(
                              comment: comment,
                              reason: reason,
                            );
                            if (!dialogContext.mounted) return;
                            setDialogState(() => isSubmitting = false);
                            if (err != null) {
                              messenger.showSnackBar(SnackBar(content: Text(err)));
                              return;
                            }
                            Navigator.of(dialogContext).pop();
                            messenger.showSnackBar(
                              const SnackBar(
                                content: Text('Đã gửi báo cáo bình luận.'),
                              ),
                            );
                          },
                    child: Text(isSubmitting ? 'Đang gửi...' : 'Gửi báo cáo'),
                  ),
                ],
              );
            },
          );
        },
      );
    } finally {
      reasonController.dispose();
    }
  }

  Future<void> _submitReview() async {
    final ok = await widget.viewModel.submitTitleReview(
      rating: _selectedMovieRating,
      comment: _reviewBodyController.text,
      authorName: _reviewAuthorController.text,
    );
    if (!mounted || !ok) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Đã lưu đánh giá phim.')),
    );
  }

  Future<void> _deleteReview() async {
    final ok = await widget.viewModel.deleteMyTitleReview();
    if (!mounted || !ok) return;
    _reviewBodyController.clear();
    setState(() => _selectedMovieRating = 5);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Đã xóa đánh giá của bạn.')),
    );
  }

  String _formatDate(DateTime dt) {
    final local = dt.toLocal();
    final diff = DateTime.now().difference(local);
    if (diff.inMinutes < 1) return 'Vừa xong';
    if (diff.inHours < 1) return '${diff.inMinutes} phút trước';
    if (diff.inDays < 1) return '${diff.inHours} giờ trước';
    final d = local.day.toString().padLeft(2, '0');
    final m = local.month.toString().padLeft(2, '0');
    return '$d/$m/${local.year}';
  }

  @override
  Widget build(BuildContext context) {
    _syncDefaultsFromViewModel();
    final vm = widget.viewModel;
    final commentsCount = vm.episodeCommentsResponse?.total ?? 0;
    final reviewsCount = vm.reviewsResponse?.total ?? 0;

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _CommunityTabBar(
          activeTab: _activeTab,
          commentsCount: commentsCount,
          reviewsCount: reviewsCount,
          onSelect: (index) => setState(() => _activeTab = index),
        ),
        const SizedBox(height: 14),
        if (_activeTab == 0)
          _buildCommentsTab(vm)
        else
          _buildReviewsTab(vm),
      ],
    );

    if (widget.compact) {
      return content;
    }

    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.borderSubtle),
      ),
      padding: const EdgeInsets.all(18),
      child: content,
    );
  }

  Widget _buildCommentsTab(WatchViewModel vm) {
    final ep = vm.currentEpisode;
    final response = vm.episodeCommentsResponse;
    final epLabel = ep != null ? 'Tập ${ep.episodeNumber}' : 'Tập hiện tại';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ChoiceChip(
              label: Text(epLabel),
              selected: vm.commentsOnlyCurrentEpisode,
              onSelected: (_) => vm.setCommentsFilterOnlyCurrentEpisode(true),
            ),
            ChoiceChip(
              label: const Text('Tất cả tập'),
              selected: !vm.commentsOnlyCurrentEpisode,
              onSelected: (_) => vm.setCommentsFilterOnlyCurrentEpisode(false),
            ),
            if (response != null && response.summary.ratedCount > 0)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceElevated,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: AppTheme.borderSubtle),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.star_rounded,
                      size: 15,
                      color: AppTheme.primary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '${response.summary.averageRating?.toStringAsFixed(1) ?? '-'} (${response.summary.ratedCount})',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppTheme.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (vm.replyingToComment != null) ...[
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.navIndicator,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: AppTheme.primary.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.reply_rounded,
                        size: 16,
                        color: AppTheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Đang trả lời ${vm.replyingToComment!.authorName}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.primary,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Hủy trả lời',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 24,
                          minHeight: 24,
                        ),
                        onPressed: () => vm.setReplyingTo(null),
                        icon: const Icon(Icons.close, size: 16),
                      ),
                    ],
                  ),
                ),
              ],
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _commentAuthorController,
                      onChanged: (_) => _commentAuthorTouched = true,
                      decoration: const InputDecoration(
                        labelText: 'Tên hiển thị',
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              if (vm.replyingToComment == null) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text(
                      'Đánh giá tập này:',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppTheme.textSecondary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 6),
                    for (var star = 1; star <= 5; star++)
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 30,
                          minHeight: 30,
                        ),
                        tooltip: '$star sao',
                        onPressed: () {
                          setState(() {
                            _selectedEpisodeRating =
                                _selectedEpisodeRating == star ? null : star;
                          });
                        },
                        icon: Icon(
                          (_selectedEpisodeRating ?? 0) >= star
                              ? Icons.star_rounded
                              : Icons.star_outline_rounded,
                          size: 21,
                          color: (_selectedEpisodeRating ?? 0) >= star
                              ? AppTheme.primary
                              : AppTheme.textSecondary,
                        ),
                      ),
                    if (_selectedEpisodeRating != null)
                      Text(
                        '$_selectedEpisodeRating/5',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              TextField(
                controller: _commentBodyController,
                minLines: 2,
                maxLines: 4,
                maxLength: 1000,
                decoration: InputDecoration(
                  hintText: vm.replyingToComment != null
                      ? 'Viết câu trả lời của bạn...'
                      : 'Chia sẻ cảm nhận của bạn về $epLabel...',
                  isDense: true,
                  counterText: '',
                ),
              ),
              if (vm.episodeCommentActionErrorMessage != null) ...[
                const SizedBox(height: 8),
                Text(
                  vm.episodeCommentActionErrorMessage!,
                  style: const TextStyle(color: Colors.redAccent, fontSize: 12),
                ),
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilterChip(
                    label: const Text('Che nội dung tiết lộ'),
                    selected: vm.commentIsSpoiler,
                    onSelected: vm.setCommentIsSpoiler,
                    avatar: const Icon(Icons.visibility_off_outlined, size: 16),
                  ),
                  FilledButton.icon(
                    onPressed: vm.isSubmittingEpisodeComment || ep == null
                        ? null
                        : _submitComment,
                    icon: vm.isSubmittingEpisodeComment
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.send_rounded, size: 16),
                    label: Text(
                      vm.replyingToComment != null
                          ? 'Gửi trả lời'
                          : 'Gửi bình luận',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (vm.isLoadingEpisodeComments && response == null)
          const _CommunityListSkeleton()
        else if (vm.episodeCommentsErrorMessage != null && response == null)
          _InlineRetryBox(
            message: 'Không thể tải bình luận lúc này.',
            onRetry: () => vm.loadEpisodeComments(resetPage: true),
          )
        else if (response == null || response.comments.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text(
              'Chưa có bình luận nào. Hãy là người đầu tiên chia sẻ cảm nhận!',
              style: TextStyle(color: AppTheme.textSecondary),
            ),
          )
        else ...[
          for (final item in response.comments)
            _EpisodeCommentCard(
              item: item,
              dateLabel: _formatDate(item.createdAt),
              isSpoilerRevealed:
                  vm.revealedSpoilerCommentIds.contains(item.id),
              revealedSpoilerIds: vm.revealedSpoilerCommentIds,
              onRevealSpoiler: vm.revealSpoilerComment,
              onToggleLike: vm.toggleCommentLike,
              onReply: () => vm.setReplyingTo(item),
              onReport: vm.commercialRepository != null
                  ? _openReportCommentDialog
                  : null,
              onDelete: item.isMine ? () => vm.deleteEpisodeComment(item.id) : null,
              formatDate: _formatDate,
            ),
          if (response.hasMore) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: vm.isLoadingMoreEpisodeComments
                  ? null
                  : vm.loadMoreEpisodeComments,
              icon: vm.isLoadingMoreEpisodeComments
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.expand_more_rounded),
              label: Text(
                vm.isLoadingMoreEpisodeComments
                    ? 'Đang tải thêm...'
                    : 'Xem toàn bộ bình luận (${response.comments.length}/${response.total})',
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildReviewsTab(WatchViewModel vm) {
    final response = vm.reviewsResponse;
    final myReview = response?.myReview;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (response != null) ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppTheme.surfaceElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.borderSubtle),
            ),
            child: Wrap(
              spacing: 16,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.star_rounded,
                      color: AppTheme.primary,
                      size: 28,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      response.userSummary.averageRating > 0
                          ? response.userSummary.averageRating.toStringAsFixed(1)
                          : '-',
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '/5 · ${response.userSummary.totalReviews} lượt đánh giá',
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
                for (final ext in response.externalRatings) ...[
                  Builder(
                    builder: (context) {
                      final lowerLabel = ext.label.toLowerCase();
                      final displayLabel = lowerLabel.contains('movielens')
                          ? 'Cộng đồng'
                          : lowerLabel.contains('archive')
                              ? 'Kho kinh điển'
                              : ext.label;
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: AppTheme.surface,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: AppTheme.borderSubtle),
                        ),
                        child: Text(
                          '$displayLabel: ${ext.rating.toStringAsFixed(1)}/${ext.scale}',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppTheme.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                myReview != null ? 'Đánh giá phim của bạn' : 'Chấm điểm & đánh giá phim',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (var star = 1; star <= 5; star++)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 32,
                      ),
                      tooltip: '$star sao',
                      onPressed: () => setState(() => _selectedMovieRating = star),
                      icon: Icon(
                        _selectedMovieRating >= star
                            ? Icons.star_rounded
                            : Icons.star_outline_rounded,
                        size: 24,
                        color: _selectedMovieRating >= star
                            ? AppTheme.primary
                            : AppTheme.textSecondary,
                      ),
                    ),
                  const SizedBox(width: 6),
                  Text(
                    '$_selectedMovieRating/5 sao',
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppTheme.primary,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _reviewAuthorController,
                onChanged: (_) => _reviewAuthorTouched = true,
                decoration: const InputDecoration(
                  labelText: 'Tên hiển thị',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _reviewBodyController,
                minLines: 2,
                maxLines: 4,
                maxLength: 1000,
                decoration: const InputDecoration(
                  hintText: 'Viết nhận xét tổng quan về bộ phim...',
                  isDense: true,
                  counterText: '',
                ),
              ),
              if (vm.reviewActionErrorMessage != null) ...[
                const SizedBox(height: 8),
                Text(
                  vm.reviewActionErrorMessage!,
                  style: const TextStyle(color: Colors.redAccent, fontSize: 12),
                ),
              ],
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (myReview != null) ...[
                    OutlinedButton(
                      onPressed: vm.isSubmittingReview ? null : _deleteReview,
                      child: const Text('Xóa'),
                    ),
                    const SizedBox(width: 8),
                  ],
                  FilledButton(
                    onPressed: vm.isSubmittingReview ? null : _submitReview,
                    child: Text(myReview != null ? 'Cập nhật' : 'Gửi đánh giá'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (vm.isLoadingReviews && response == null)
          const _CommunityListSkeleton()
        else if (vm.reviewsErrorMessage != null && response == null)
          _InlineRetryBox(
            message: 'Không thể tải đánh giá phim lúc này.',
            onRetry: vm.loadReviews,
          )
        else if (response == null || response.reviews.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text(
              'Chưa có bài đánh giá nào cho phim này.',
              style: TextStyle(color: AppTheme.textSecondary),
            ),
          )
        else ...[
          for (final review in response.reviews)
            _MovieReviewCard(
              review: review,
              dateLabel: _formatDate(review.createdAt),
            ),
          if (response.hasMore) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: vm.isLoadingMoreReviews ? null : vm.loadMoreReviews,
              icon: vm.isLoadingMoreReviews
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.expand_more_rounded),
              label: Text(
                vm.isLoadingMoreReviews
                    ? 'Đang tải thêm...'
                    : 'Xem toàn bộ đánh giá (${response.reviews.length}/${response.total})',
              ),
            ),
          ],
        ],
      ],
    );
  }
}

class _CommunityTabBar extends StatelessWidget {
  const _CommunityTabBar({
    required this.activeTab,
    required this.commentsCount,
    required this.reviewsCount,
    required this.onSelect,
  });

  final int activeTab;
  final int commentsCount;
  final int reviewsCount;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _TabPill(
            label: commentsCount > 0 ? 'Bình luận ($commentsCount)' : 'Bình luận',
            selected: activeTab == 0,
            onTap: () => onSelect(0),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _TabPill(
            label: reviewsCount > 0
                ? 'Đánh giá phim ($reviewsCount)'
                : 'Đánh giá phim',
            selected: activeTab == 1,
            onTap: () => onSelect(1),
          ),
        ),
      ],
    );
  }
}

class _CommunityListSkeleton extends StatelessWidget {
  const _CommunityListSkeleton();

  @override
  Widget build(BuildContext context) {
    return SkeletonPulseScope(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          children: [
            for (var i = 0; i < 3; i++)
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.borderSubtle),
                ),
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        SkeletonBox(width: 28, height: 28, borderRadius: 99),
                        SizedBox(width: 8),
                        SkeletonBox(width: 112, height: 12, borderRadius: 4),
                        Spacer(),
                        SkeletonBox(width: 56, height: 10, borderRadius: 4),
                      ],
                    ),
                    SizedBox(height: 10),
                    FractionallySizedBox(
                      widthFactor: 0.92,
                      alignment: Alignment.centerLeft,
                      child: SkeletonBox(height: 12, borderRadius: 4),
                    ),
                    SizedBox(height: 6),
                    FractionallySizedBox(
                      widthFactor: 0.6,
                      alignment: Alignment.centerLeft,
                      child: SkeletonBox(height: 12, borderRadius: 4),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TabPill extends StatelessWidget {
  const _TabPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final duration = AppMotion.duration(context, AppMotion.fast);
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: AnimatedContainer(
          duration: duration,
          curve: AppMotion.easeOut,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: selected ? AppTheme.navIndicator : AppTheme.surfaceElevated,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? AppTheme.primary : AppTheme.borderSubtle,
            ),
          ),
          alignment: Alignment.center,
          child: AnimatedDefaultTextStyle(
            duration: duration,
            curve: AppMotion.easeOut,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: selected ? AppTheme.primary : AppTheme.textSecondary,
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ),
    );
  }
}

class _EpisodeCommentCard extends StatelessWidget {
  const _EpisodeCommentCard({
    required this.item,
    required this.dateLabel,
    required this.isSpoilerRevealed,
    required this.revealedSpoilerIds,
    required this.onRevealSpoiler,
    required this.onToggleLike,
    required this.formatDate,
    this.onReply,
    this.onReport,
    this.onDelete,
    this.isReply = false,
  });

  final EpisodeCommentItem item;
  final String dateLabel;
  final bool isSpoilerRevealed;
  final Set<String> revealedSpoilerIds;
  final ValueChanged<String> onRevealSpoiler;
  final ValueChanged<String> onToggleLike;
  final String Function(DateTime) formatDate;
  final VoidCallback? onReply;
  final ValueChanged<EpisodeCommentItem>? onReport;
  final VoidCallback? onDelete;
  final bool isReply;

  @override
  Widget build(BuildContext context) {
    final initial =
        item.authorName.trim().isNotEmpty ? item.authorName.trim()[0].toUpperCase() : 'K';
    final hideContent = item.isSpoiler && !isSpoilerRevealed;

    final card = Container(
      margin: EdgeInsets.only(bottom: 10, left: isReply ? 22 : 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isReply ? AppTheme.surface : AppTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: item.isMine
              ? AppTheme.primary.withValues(alpha: 0.4)
              : AppTheme.borderSubtle,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 14,
                backgroundColor: AppTheme.navIndicator,
                child: Text(
                  initial,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.primary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      item.authorName,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    if (item.episodeNumber != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: AppTheme.surface,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: AppTheme.borderSubtle),
                        ),
                        child: Text(
                          'Tập ${item.episodeNumber}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppTheme.textSecondary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    if (item.isSpoiler)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.orange.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text(
                          'Tiết lộ nội dung',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: Colors.orangeAccent,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    if (item.rating != null)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.star_rounded,
                            size: 14,
                            color: AppTheme.primary,
                          ),
                          const SizedBox(width: 2),
                          Text(
                            '${item.rating}',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.primary,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
              Text(
                dateLabel,
                style: const TextStyle(
                  fontSize: 11,
                  color: AppTheme.textSecondary,
                ),
              ),
              if (onDelete != null) ...[
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Xóa bình luận',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                  onPressed: onDelete,
                  icon: const Icon(
                    Icons.delete_outline,
                    size: 16,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          if (hideContent)
            TvFocusable(
              trackHover: false,
              borderRadius: BorderRadius.circular(8),
              onTap: () => onRevealSpoiler(item.id),
              builder: (context, isFocused, isHovered) => Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: AppTheme.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: Colors.orangeAccent.withValues(alpha: 0.4),
                  ),
                ),
                child: const Row(
                  children: [
                    Icon(
                      Icons.visibility_outlined,
                      size: 16,
                      color: Colors.orangeAccent,
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Bình luận có tiết lộ nội dung · Nhấn để xem',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.orangeAccent,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            Text(
              item.comment,
              style: const TextStyle(
                fontSize: 13,
                height: 1.4,
                color: AppTheme.textPrimary,
              ),
            ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              TextButton.icon(
                onPressed: () => onToggleLike(item.id),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: Size.zero,
                  foregroundColor: item.isLikedByMe
                      ? AppTheme.primary
                      : AppTheme.textSecondary,
                ),
                icon: Icon(
                  item.isLikedByMe
                      ? Icons.thumb_up_alt_rounded
                      : Icons.thumb_up_alt_outlined,
                  size: 14,
                ),
                label: Text(
                  item.likeCount > 0 ? 'Thích (${item.likeCount})' : 'Thích',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              if (onReply != null && !isReply)
                TextButton.icon(
                  onPressed: onReply,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: Size.zero,
                    foregroundColor: AppTheme.textSecondary,
                  ),
                  icon: const Icon(Icons.reply_rounded, size: 14),
                  label: const Text('Trả lời', style: TextStyle(fontSize: 12)),
                ),
              if (onReport != null)
                TextButton.icon(
                  onPressed: () => onReport!(item),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: Size.zero,
                    foregroundColor: AppTheme.textSecondary,
                  ),
                  icon: const Icon(Icons.flag_outlined, size: 14),
                  label: const Text('Báo cáo', style: TextStyle(fontSize: 12)),
                ),
            ],
          ),
          if (item.replies.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final reply in item.replies)
              _EpisodeCommentCard(
                item: reply,
                dateLabel: formatDate(reply.createdAt),
                isSpoilerRevealed: revealedSpoilerIds.contains(reply.id),
                revealedSpoilerIds: revealedSpoilerIds,
                onRevealSpoiler: onRevealSpoiler,
                onToggleLike: onToggleLike,
                onReport: onReport,
                formatDate: formatDate,
                isReply: true,
              ),
          ],
        ],
      ),
    );
    return isReply ? card : RepaintBoundary(child: card);
  }
}

class _MovieReviewCard extends StatelessWidget {
  const _MovieReviewCard({
    required this.review,
    required this.dateLabel,
  });

  final UserReviewItem review;
  final String dateLabel;

  @override
  Widget build(BuildContext context) {
    final card = Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: review.isMine
              ? AppTheme.primary.withValues(alpha: 0.45)
              : AppTheme.borderSubtle,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      review.authorName,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    if (review.origin != 'app')
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: AppTheme.surface,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text(
                          'Cộng đồng',
                          style: TextStyle(
                            fontSize: 11,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 1; i <= 5; i++)
                          Icon(
                            i <= review.rating
                                ? Icons.star_rounded
                                : Icons.star_outline_rounded,
                            size: 14,
                            color: i <= review.rating
                                ? AppTheme.primary
                                : AppTheme.textSecondary,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              Text(
                dateLabel,
                style: const TextStyle(
                  fontSize: 11,
                  color: AppTheme.textSecondary,
                ),
              ),
            ],
          ),
          if (review.comment.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              review.comment,
              style: const TextStyle(
                fontSize: 13,
                height: 1.4,
                color: AppTheme.textPrimary,
              ),
            ),
          ],
        ],
      ),
    );
    return RepaintBoundary(child: card);
  }
}

class _InlineRetryBox extends StatelessWidget {
  const _InlineRetryBox({
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.borderSubtle),
      ),
      child: Row(
        children: [
          const Icon(Icons.info_outline, size: 18, color: AppTheme.textSecondary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(fontSize: 13, color: AppTheme.textSecondary),
            ),
          ),
          TextButton(
            onPressed: onRetry,
            child: const Text('Thử lại'),
          ),
        ],
      ),
    );
  }
}
