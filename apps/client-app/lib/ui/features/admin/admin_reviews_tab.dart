part of 'admin_screen.dart';

extension _AdminReviewsTab on _AdminScreenState {
  Future<void> _confirmDeleteReview(UserReviewItem review) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Xóa đánh giá'),
          content: Text(
            'Xóa bình luận của "${review.authorName}" trên phim "${review.titleSlug}"?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: FilledButton.styleFrom(backgroundColor: AppTheme.danger),
              child: const Text('Xóa'),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !mounted) return;
    final error = await _viewModel.deleteReview(review);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(error ?? 'Đã xóa đánh giá thành công.'),
      ),
    );
  }

  Widget _buildReviewsTab() {
    if (_viewModel.reviews.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.rate_review_outlined,
                size: 46,
                color: AppTheme.textSecondary,
              ),
              const SizedBox(height: 12),
              Text(
                _viewModel.errorMessage ?? 'Chưa có đánh giá người dùng nào.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppTheme.textSecondary),
              ),
            ],
          ),
        ),
      );
    }

    final primary = Theme.of(context).colorScheme.primary;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: RefreshIndicator(
          onRefresh: () => _viewModel.refreshTab(AdminViewModel.tabReviews),
          child: ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount:
                _viewModel.reviews.length + (_viewModel.hasMoreReviews ? 2 : 1),
            itemBuilder: (context, index) {
              if (index == 0) {
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    'Tổng cộng ${_viewModel.totalReviews} đánh giá từ người dùng',
                    style: const TextStyle(
                      color: AppTheme.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                );
              }

              final reviewIndex = index - 1;
              if (reviewIndex >= _viewModel.reviews.length) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Center(
                    child: _viewModel.isLoadingMoreReviews
                        ? const CircularProgressIndicator()
                        : OutlinedButton(
                            onPressed: _viewModel.loadMoreReviews,
                            child: const Text('Tải thêm đánh giá'),
                          ),
                  ),
                );
              }

              final review = _viewModel.reviews[reviewIndex];
              final isDeleting = _viewModel.isDeletingReview(review.id);

              return Card(
                margin: const EdgeInsets.only(bottom: 10),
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
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: primary.withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    '★ ${review.rating}/5',
                                    style: TextStyle(
                                      color: primary,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                TvFocusable(
                                  borderRadius: BorderRadius.circular(6),
                                  focusBorderColor: primary,
                                  ensureVisible: false,
                                  semanticLabel: review.titleSlug,
                                  onTap: () => context.push(
                                    buildTitleRoute(review.titleSlug),
                                  ),
                                  builder: (_, _, _) => Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                      vertical: 2,
                                    ),
                                    child: Text(
                                      review.titleSlug,
                                      style: TextStyle(
                                        color: primary,
                                        decoration: TextDecoration.underline,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Xóa đánh giá',
                            onPressed: isDeleting
                                ? null
                                : () => _confirmDeleteReview(review),
                            icon: isDeleting
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(
                                    Icons.delete_outline,
                                    color: AppTheme.danger,
                                  ),
                          ),
                        ],
                      ),
                      if (review.comment.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          review.comment,
                          style: const TextStyle(height: 1.4),
                        ),
                      ],
                      const SizedBox(height: 6),
                      Text(
                        'Cập nhật: ${review.updatedAt.toLocal().toString().split('.').first}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
