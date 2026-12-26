part of 'title_detail_screen.dart';

String _sanitizeExternalRatingLabel(String raw) {
  final lower = raw.toLowerCase();
  if (lower.contains('movielens') || lower.contains('tsv')) {
    return 'Cộng đồng';
  }
  if (lower.contains('internet archive') || lower.contains('archive')) {
    return 'Kho kinh điển';
  }
  return raw;
}

String _formatReviewDate(DateTime dt) {
  final local = dt.toLocal();
  final d = local.day.toString().padLeft(2, '0');
  final m = local.month.toString().padLeft(2, '0');
  return '$d/$m/${local.year}';
}

class _ReviewsSection extends StatefulWidget {
  const _ReviewsSection({
    required this.viewModel,
    required this.defaultAuthorName,
  });

  final TitleDetailViewModel viewModel;
  final String defaultAuthorName;

  @override
  State<_ReviewsSection> createState() => _ReviewsSectionState();
}

class _ReviewsSectionState extends State<_ReviewsSection> {
  final _authorController = TextEditingController();
  final _commentController = TextEditingController();
  int _selectedRating = 5;
  String? _syncedMyReviewKey;

  @override
  void initState() {
    super.initState();
    _authorController.text = widget.defaultAuthorName;
    widget.viewModel.addListener(_onViewModelChanged);
    _syncFromMyReview();
  }

  @override
  void didUpdateWidget(covariant _ReviewsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.viewModel != widget.viewModel) {
      oldWidget.viewModel.removeListener(_onViewModelChanged);
      widget.viewModel.addListener(_onViewModelChanged);
      _syncedMyReviewKey = null;
      _selectedRating = 5;
      _commentController.clear();
      _authorController.text = widget.defaultAuthorName;
      _syncFromMyReview();
    } else if (oldWidget.defaultAuthorName != widget.defaultAuthorName &&
        _authorController.text.trim().isEmpty) {
      _authorController.text = widget.defaultAuthorName;
    }
  }

  void _onViewModelChanged() {
    if (!mounted) return;
    if (_syncFromMyReview()) {
      setState(() {});
    }
  }

  bool _syncFromMyReview() {
    final myReview = widget.viewModel.reviewsResponse?.myReview;
    final nextKey = myReview == null
        ? 'none'
        : '${myReview.id}:${myReview.rating}:${myReview.authorName}:${myReview.comment}';
    if (_syncedMyReviewKey == nextKey) return false;
    _syncedMyReviewKey = nextKey;

    if (myReview != null) {
      _selectedRating = myReview.rating.clamp(1, 5);
      _authorController.text = myReview.authorName;
      _commentController.text = myReview.comment;
      return true;
    } else if (_authorController.text.trim().isEmpty) {
      _authorController.text = widget.defaultAuthorName;
      return true;
    }
    return false;
  }

  @override
  void dispose() {
    widget.viewModel.removeListener(_onViewModelChanged);
    _authorController.dispose();
    _commentController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final comment = _commentController.text.trim();
    if (comment.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Vui lòng nhập nội dung nhận xét.')),
      );
      return;
    }

    final ok = await widget.viewModel.submitUserReview(
      rating: _selectedRating,
      comment: comment,
      authorName: _authorController.text,
    );
    if (!mounted) return;
    if (ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đã lưu đánh giá của bạn.')),
      );
    }
  }

  Future<void> _delete() async {
    final ok = await widget.viewModel.deleteUserReview();
    if (!mounted) return;
    if (ok) {
      _selectedRating = 5;
      _commentController.clear();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đã xóa đánh giá của bạn.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final vm = widget.viewModel;
    final response = vm.reviewsResponse;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (vm.isLoadingReviews && response == null)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: CircularProgressIndicator()),
            ),
          )
        else if (vm.reviewsErrorMessage != null && response == null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  const Icon(
                    Icons.info_outline,
                    color: AppTheme.textSecondary,
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Không thể tải đánh giá lúc này.',
                      style: TextStyle(color: AppTheme.textSecondary),
                    ),
                  ),
                  TextButton(
                    onPressed: vm.loadReviews,
                    child: const Text('Thử lại'),
                  ),
                ],
              ),
            ),
          )
        else ...[
          if (response != null) ...[
            _RatingSummaryCard(summary: response.userSummary),
            if (response.externalRatings.isNotEmpty) ...[
              const SizedBox(height: 12),
              _ExternalRatingsCard(ratings: response.externalRatings),
            ],
            const SizedBox(height: 12),
          ],
          _ReviewComposerCard(
            selectedRating: _selectedRating,
            authorController: _authorController,
            commentController: _commentController,
            hasExistingReview: response?.myReview != null,
            isSubmitting: vm.isSubmittingReview,
            errorMessage: vm.reviewActionErrorMessage,
            onSelectRating: (star) => setState(() => _selectedRating = star),
            onSubmit: _submit,
            onDelete: response?.myReview != null ? _delete : null,
          ),
          const SizedBox(height: 14),
          if (response == null || response.reviews.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Chưa có bình luận nào. Hãy là người đầu tiên chia sẻ cảm nhận!',
                  style: TextStyle(color: AppTheme.textSecondary),
                ),
              ),
            )
          else ...[
            for (final review in response.reviews)
              _ReviewItemCard(review: review),
            if (response.hasMore) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: vm.isLoadingMoreReviews ? null : vm.loadMoreReviews,
                icon: vm.isLoadingMoreReviews
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.expand_more_rounded),
                label: Text(
                  vm.isLoadingMoreReviews
                      ? 'Đang tải thêm...'
                      : 'Xem thêm đánh giá (${response.reviews.length}/${response.total})',
                ),
              ),
            ],
          ],
        ],
      ],
    );
  }
}

class _RatingSummaryCard extends StatelessWidget {
  const _RatingSummaryCard({required this.summary});

  final UserRatingSummary summary;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final total = summary.totalReviews;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isCompact = constraints.maxWidth < 460;
            final scoreColumn = Column(
              crossAxisAlignment: isCompact
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.start,
              children: [
                Text(
                  summary.averageRating.toStringAsFixed(1),
                  style: Theme.of(context).textTheme.headlineLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: colorScheme.primary,
                      ),
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 1; i <= 5; i++)
                      Icon(
                        summary.averageRating >= i
                            ? Icons.star_rounded
                            : (summary.averageRating >= i - 0.5
                                ? Icons.star_half_rounded
                                : Icons.star_border_rounded),
                        size: 18,
                        color: colorScheme.primary,
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '$total đánh giá',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            );

            final barsColumn = Column(
              children: [
                for (var star = 5; star >= 1; star--) ...[
                  _DistributionBarRow(
                    star: star,
                    count: summary.distribution[star] ?? 0,
                    total: total,
                  ),
                  if (star > 1) const SizedBox(height: 6),
                ],
              ],
            );

            if (isCompact) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(child: scoreColumn),
                  const SizedBox(height: 14),
                  barsColumn,
                ],
              );
            }

            return Row(
              children: [
                SizedBox(width: 128, child: scoreColumn),
                const SizedBox(width: 16),
                Expanded(child: barsColumn),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _DistributionBarRow extends StatelessWidget {
  const _DistributionBarRow({
    required this.star,
    required this.count,
    required this.total,
  });

  final int star;
  final int count;
  final int total;

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final ratio = total > 0 ? (count / total).clamp(0.0, 1.0) : 0.0;

    return Row(
      children: [
        SizedBox(
          width: 28,
          child: Text(
            '$star ★',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppTheme.textSecondary,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 7,
              backgroundColor: themeColors.surfaceElevated,
              valueColor: AlwaysStoppedAnimation<Color>(colorScheme.primary),
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 32,
          child: Text(
            '$count',
            textAlign: TextAlign.end,
            style: const TextStyle(
              fontSize: 12,
              color: AppTheme.textSecondary,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

class _ExternalRatingsCard extends StatelessWidget {
  const _ExternalRatingsCard({required this.ratings});

  final List<ExternalRatingScore> ratings;

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Điểm từ cộng đồng quốc tế',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final ext in ratings)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: themeColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppTheme.borderSubtle),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.star_rounded,
                              size: 16,
                              color: colorScheme.primary,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '${_sanitizeExternalRatingLabel(ext.label.isNotEmpty ? ext.label : ext.source)}: ${ext.rating.toStringAsFixed(1)}/${ext.scale}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                            if (ext.votes > 0) ...[
                              const SizedBox(width: 6),
                              Text(
                                '(${_formatVotesCompact(ext.votes)} lượt)',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppTheme.textSecondary,
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (ext.tags.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final tag in ext.tags.take(5))
                                DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: themeColors.surface,
                                    borderRadius: BorderRadius.circular(999),
                                    border:
                                        Border.all(color: AppTheme.borderSubtle),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    child: Text(
                                      tag,
                                      style: const TextStyle(
                                        fontSize: 11,
                                        color: AppTheme.textSecondary,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ReviewComposerCard extends StatelessWidget {
  const _ReviewComposerCard({
    required this.selectedRating,
    required this.authorController,
    required this.commentController,
    required this.hasExistingReview,
    required this.isSubmitting,
    required this.errorMessage,
    required this.onSelectRating,
    required this.onSubmit,
    this.onDelete,
  });

  final int selectedRating;
  final TextEditingController authorController;
  final TextEditingController commentController;
  final bool hasExistingReview;
  final bool isSubmitting;
  final String? errorMessage;
  final ValueChanged<int> onSelectRating;
  final VoidCallback onSubmit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  hasExistingReview ? 'Đánh giá của bạn' : 'Viết đánh giá',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: AppTheme.textPrimary,
                  ),
                ),
                const Spacer(),
                for (var star = 1; star <= 5; star++)
                  IconButton(
                    tooltip: '$star sao',
                    visualDensity: VisualDensity.compact,
                    onPressed: isSubmitting ? null : () => onSelectRating(star),
                    icon: Icon(
                      star <= selectedRating
                          ? Icons.star_rounded
                          : Icons.star_border_rounded,
                      color: colorScheme.primary,
                      size: 24,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            TvTextFieldEscape(
              controller: authorController,
              builder: (context, focusNode) => TextField(
                focusNode: focusNode,
                controller: authorController,
                enabled: !isSubmitting,
                decoration: const InputDecoration(
                  labelText: 'Tên hiển thị',
                  hintText: 'Khán giả',
                ),
              ),
            ),
            const SizedBox(height: 10),
            TvTextFieldEscape(
              controller: commentController,
              multiline: true,
              builder: (context, focusNode) => TextField(
                focusNode: focusNode,
                controller: commentController,
                enabled: !isSubmitting,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Nhận xét',
                  hintText: 'Chia sẻ cảm nhận của bạn về bộ phim...',
                ),
              ),
            ),
            if (errorMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                errorMessage!,
                style: TextStyle(
                  color: colorScheme.error,
                  fontSize: 12,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              children: [
                if (onDelete != null)
                  OutlinedButton.icon(
                    onPressed: isSubmitting ? null : onDelete,
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('Xóa đánh giá'),
                  ),
                FilledButton(
                  onPressed: isSubmitting ? null : onSubmit,
                  child: isSubmitting
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: colorScheme.onPrimary,
                          ),
                        )
                      : Text(
                          hasExistingReview
                              ? 'Cập nhật đánh giá'
                              : 'Gửi đánh giá',
                        ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ReviewItemCard extends StatelessWidget {
  const _ReviewItemCard({required this.review});

  final UserReviewItem review;

  @override
  Widget build(BuildContext context) {
    final themeColors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final originLabel = review.isMine
        ? 'Của bạn'
        : (review.origin == 'community' ? 'Cộng đồng' : 'Người dùng');

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: review.isMine
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: colorScheme.primary.withValues(alpha: 0.55)),
            )
          : null,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        review.authorName,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: review.isMine
                              ? colorScheme.primary.withValues(alpha: 0.16)
                              : themeColors.surfaceElevated,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: AppTheme.borderSubtle),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          child: Text(
                            originLabel,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: review.isMine
                                  ? colorScheme.primary
                                  : AppTheme.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Text(
                  _formatReviewDate(review.updatedAt),
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var star = 1; star <= 5; star++)
                  Icon(
                    star <= review.rating
                        ? Icons.star_rounded
                        : Icons.star_border_rounded,
                    size: 16,
                    color: colorScheme.primary,
                  ),
              ],
            ),
            if (review.comment.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                review.comment,
                style: TextStyle(
                  color: AppTheme.textPrimary.withValues(alpha: 0.92),
                  height: 1.45,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
