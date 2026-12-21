import 'package:flutter/material.dart';

import '../../../domain/models/review_models.dart';
import '../../../domain/models/short_models.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/tv_focus_utils.dart';
import 'shorts_view_model.dart';

Future<void> showShortsEpisodesSheet({
  required BuildContext context,
  required ShortsViewModel viewModel,
  required ShortVideoItem item,
  required VoidCallback onOpenDetail,
}) async {
  final isWide = MediaQuery.sizeOf(context).width >= 720;
  if (isWide) {
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Đóng danh sách tập',
      barrierColor: Colors.black54,
      transitionDuration: AppMotion.duration(context, AppMotion.emphasis),
      pageBuilder: (dialogContext, _, _) => Align(
        alignment: Alignment.centerRight,
        child: Material(
          color: AppTheme.surface,
          child: SizedBox(
            width: 400,
            height: double.infinity,
            child: _ShortsEpisodesSheetContent(
              viewModel: viewModel,
              item: item,
              onOpenDetail: () {
                Navigator.of(dialogContext).pop();
                onOpenDetail();
              },
              onClose: () => Navigator.of(dialogContext).pop(),
            ),
          ),
        ),
      ),
      transitionBuilder: (_, animation, _, child) {
        if (AppMotion.isReduced(context)) return child;
        final curved = CurvedAnimation(
          parent: animation,
          curve: AppMotion.drawer,
          reverseCurve: Curves.easeInCubic,
        );
        return SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(curved),
          child: FadeTransition(opacity: curved, child: child),
        );
      },
    );
    return;
  }

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppTheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (sheetContext) => FractionallySizedBox(
      heightFactor: 0.68,
      child: _ShortsEpisodesSheetContent(
        viewModel: viewModel,
        item: item,
        onOpenDetail: () {
          Navigator.of(sheetContext).pop();
          onOpenDetail();
        },
        onClose: () => Navigator.of(sheetContext).pop(),
      ),
    ),
  );
}

class _ShortsEpisodesSheetContent extends StatefulWidget {
  const _ShortsEpisodesSheetContent({
    required this.viewModel,
    required this.item,
    required this.onOpenDetail,
    required this.onClose,
  });

  final ShortsViewModel viewModel;
  final ShortVideoItem item;
  final VoidCallback onOpenDetail;
  final VoidCallback onClose;

  @override
  State<_ShortsEpisodesSheetContent> createState() =>
      _ShortsEpisodesSheetContentState();
}

class _ShortsEpisodesSheetContentState
    extends State<_ShortsEpisodesSheetContent> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.viewModel.loadEpisodesForCurrent();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.viewModel,
      builder: (context, _) {
        final vm = widget.viewModel;
        final current = vm.currentItem ?? widget.item;
        final cacheKey = current.titleSlug.isNotEmpty
            ? current.titleSlug
            : current.shortId;
        final data = vm.episodesCache[cacheKey];

        return SafeArea(
          top: true,
          bottom: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 10, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            current.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Danh sách tập (${data?.episodeTotal ?? current.episodeTotal})',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Đóng',
                      onPressed: widget.onClose,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: _buildBody(vm, current, data),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.all(14),
                child: OutlinedButton.icon(
                  onPressed: widget.onOpenDetail,
                  icon: const Icon(Icons.open_in_new_rounded, size: 18),
                  label: const Text('Mở trang chi tiết'),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildBody(
    ShortsViewModel vm,
    ShortVideoItem current,
    ShortEpisodesResponse? data,
  ) {
    if (vm.isLoadingEpisodes && data == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (vm.episodesError != null && data == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                vm.episodesError!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppTheme.textSecondary),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => vm.loadEpisodesForCurrent(force: true),
                child: const Text('Thử lại'),
              ),
            ],
          ),
        ),
      );
    }
    final episodes = data?.episodes ?? const <ShortEpisodeEntry>[];
    if (episodes.isEmpty) {
      return const Center(
        child: Text(
          'Chưa có danh sách tập khả dụng.',
          style: TextStyle(color: AppTheme.textSecondary),
        ),
      );
    }

    return GridView.builder(
      padding: const EdgeInsets.all(16),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 86,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 1.45,
      ),
      itemCount: episodes.length,
      itemBuilder: (context, index) {
        final ep = episodes[index];
        final isActive = ep.episodeId == current.episodeId ||
            ep.episodeNumber == current.episodeNumber;
        return TvFocusable(
          borderRadius: BorderRadius.circular(10),
          semanticLabel: 'Tập ${ep.episodeNumber}',
          onTap: () {
            widget.onClose();
            vm.selectEpisode(ep);
          },
          builder: (_, isFocused, isHovered) => Container(
            decoration: BoxDecoration(
              color: isActive
                  ? AppTheme.navIndicator
                  : (isHovered
                      ? AppTheme.surfaceElevated
                      : AppTheme.background),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: isActive
                    ? AppTheme.primary
                    : (isFocused ? AppTheme.primary : AppTheme.borderSubtle),
                width: isActive ? 1.8 : 1.0,
              ),
            ),
            alignment: Alignment.center,
            child: Text(
              '${ep.episodeNumber}',
              style: TextStyle(
                fontSize: 14,
                fontWeight: isActive ? FontWeight.w800 : FontWeight.w600,
                color: isActive ? AppTheme.primary : AppTheme.textPrimary,
              ),
            ),
          ),
        );
      },
    );
  }
}

Future<void> showShortsCommentsSheet({
  required BuildContext context,
  required ShortsViewModel viewModel,
  required ShortVideoItem item,
}) async {
  final isWide = MediaQuery.sizeOf(context).width >= 720;
  if (isWide) {
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Đóng bình luận',
      barrierColor: Colors.black54,
      transitionDuration: AppMotion.duration(context, AppMotion.emphasis),
      pageBuilder: (dialogContext, _, _) => Align(
        alignment: Alignment.centerRight,
        child: Material(
          color: AppTheme.surface,
          child: SizedBox(
            width: 420,
            height: double.infinity,
            child: _ShortsCommentsSheetContent(
              viewModel: viewModel,
              item: item,
              onClose: () => Navigator.of(dialogContext).pop(),
            ),
          ),
        ),
      ),
      transitionBuilder: (_, animation, _, child) {
        if (AppMotion.isReduced(context)) return child;
        final curved = CurvedAnimation(
          parent: animation,
          curve: AppMotion.drawer,
          reverseCurve: Curves.easeInCubic,
        );
        return SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(curved),
          child: FadeTransition(opacity: curved, child: child),
        );
      },
    );
    return;
  }

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppTheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (sheetContext) => Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
      ),
      child: FractionallySizedBox(
        heightFactor: 0.72,
        child: _ShortsCommentsSheetContent(
          viewModel: viewModel,
          item: item,
          onClose: () => Navigator.of(sheetContext).pop(),
        ),
      ),
    ),
  );
}

class _ShortsCommentsSheetContent extends StatefulWidget {
  const _ShortsCommentsSheetContent({
    required this.viewModel,
    required this.item,
    required this.onClose,
  });

  final ShortsViewModel viewModel;
  final ShortVideoItem item;
  final VoidCallback onClose;

  @override
  State<_ShortsCommentsSheetContent> createState() =>
      _ShortsCommentsSheetContentState();
}

class _ShortsCommentsSheetContentState
    extends State<_ShortsCommentsSheetContent> {
  final TextEditingController _commentController = TextEditingController();
  EpisodeCommentsResponse? _response;
  bool _isLoading = true;
  bool _isSubmitting = false;
  String? _error;
  String? _actionError;

  @override
  void initState() {
    super.initState();
    _loadComments();
  }

  @override
  void dispose() {
    _commentController.dispose();
    super.dispose();
  }

  String _defaultAuthorName() {
    final email = widget.viewModel.authSession.currentEmail?.trim();
    if (email != null && email.contains('@')) {
      final prefix = email.split('@').first.trim();
      if (prefix.isNotEmpty) return prefix;
    }
    return 'Khán giả';
  }

  Future<void> _loadComments() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final res = await widget.viewModel.reviewRepository.fetchEpisodeComments(
        widget.item.titleSlug,
        episodeId: widget.item.episodeId,
        page: 1,
        limit: 30,
      );
      if (!mounted) return;
      setState(() {
        _response = res;
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = 'Không thể tải bình luận lúc này.';
      });
    }
  }

  Future<void> _submitComment() async {
    final text = _commentController.text.trim();
    if (text.isEmpty || _isSubmitting) return;
    setState(() {
      _isSubmitting = true;
      _actionError = null;
    });
    try {
      final created =
          await widget.viewModel.reviewRepository.createEpisodeComment(
        slug: widget.item.titleSlug,
        titleId: widget.item.titleId,
        episodeId: widget.item.episodeId,
        episodeNumber: widget.item.episodeNumber,
        episodeTitle: widget.item.episodeLabel,
        authorName: _defaultAuthorName(),
        comment: text,
      );
      if (!mounted) return;
      _commentController.clear();
      setState(() {
        _isSubmitting = false;
        final current = _response;
        if (current != null) {
          _response = current.copyWith(
            summary: created.summary,
            comments: [created.comment, ...current.comments],
            total: current.total + 1,
          );
        } else {
          _response = EpisodeCommentsResponse(
            titleSlug: widget.item.titleSlug,
            episodeId: widget.item.episodeId,
            summary: created.summary,
            comments: [created.comment],
            page: 1,
            limit: 30,
            total: 1,
          );
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _actionError = 'Không thể gửi bình luận. Vui lòng thử lại.';
      });
    }
  }

  Future<void> _toggleLike(EpisodeCommentItem comment) async {
    final current = _response;
    if (current == null) return;
    final prevLiked = comment.isLikedByMe;
    final prevCount = comment.likeCount;
    final optimisticLiked = !prevLiked;
    final optimisticCount = (prevCount + (optimisticLiked ? 1 : -1)).clamp(0, 1 << 30);

    _replaceComment(
      comment.id,
      (c) => c.copyWith(isLikedByMe: optimisticLiked, likeCount: optimisticCount),
    );
    try {
      final result =
          await widget.viewModel.reviewRepository.toggleEpisodeCommentLike(
        slug: widget.item.titleSlug,
        commentId: comment.id,
      );
      if (!mounted) return;
      _replaceComment(
        comment.id,
        (c) => c.copyWith(
          isLikedByMe: result.liked,
          likeCount: result.likeCount,
        ),
      );
    } catch (_) {
      if (!mounted) return;
      _replaceComment(
        comment.id,
        (c) => c.copyWith(isLikedByMe: prevLiked, likeCount: prevCount),
      );
    }
  }

  void _replaceComment(
    String commentId,
    EpisodeCommentItem Function(EpisodeCommentItem) updater,
  ) {
    final current = _response;
    if (current == null) return;
    final nextList = current.comments
        .map((c) => c.id == commentId ? updater(c) : c)
        .toList(growable: false);
    setState(() {
      _response = current.copyWith(comments: nextList);
    });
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
    final total = _response?.total ?? 0;
    return SafeArea(
      top: true,
      bottom: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 10, 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Bình luận${total > 0 ? ' ($total)' : ''}',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Đóng',
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(child: _buildList()),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_actionError != null) ...[
                  Text(
                    _actionError!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFFEF4444),
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _commentController,
                        minLines: 1,
                        maxLines: 3,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => _submitComment(),
                        decoration: const InputDecoration(
                          hintText: 'Viết bình luận...',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      tooltip: 'Gửi bình luận',
                      onPressed: _isSubmitting ? null : _submitComment,
                      icon: _isSubmitting
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppTheme.onPrimary,
                              ),
                            )
                          : const Icon(Icons.send_rounded, size: 18),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildList() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppTheme.textSecondary),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _loadComments,
                child: const Text('Thử lại'),
              ),
            ],
          ),
        ),
      );
    }
    final comments = _response?.comments ?? const <EpisodeCommentItem>[];
    if (comments.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Chưa có bình luận nào. Hãy chia sẻ cảm nhận đầu tiên!',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppTheme.textSecondary),
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(14),
      itemCount: comments.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final comment = comments[index];
        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppTheme.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      comment.authorName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                  ),
                  Text(
                    _formatDate(comment.createdAt),
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                comment.comment,
                style: const TextStyle(
                  fontSize: 13,
                  height: 1.4,
                  color: AppTheme.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => _toggleLike(comment),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 4,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        comment.isLikedByMe
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                        size: 15,
                        color: comment.isLikedByMe
                            ? const Color(0xFFEF4444)
                            : AppTheme.textSecondary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${comment.likeCount}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
