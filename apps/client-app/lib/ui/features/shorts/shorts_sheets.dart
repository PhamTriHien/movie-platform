import 'dart:async';

import 'package:flutter/material.dart';

import '../../../domain/models/review_models.dart';
import '../../../domain/models/short_models.dart';
import '../../../player/ai_dubbing_models.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/skeleton_box.dart';
import '../../core/tv_focus_utils.dart';
import 'shorts_action_rail.dart';
import 'shorts_view_model.dart';

Future<void> showShortsEpisodesSheet({
  required BuildContext context,
  required ShortsViewModel viewModel,
  required ShortVideoItem item,
  required VoidCallback onOpenDetail,
}) async {
  await showAppAdaptiveSheet<void>(
    context: context,
    desktopWidth: 400,
    barrierLabel: 'Đóng danh sách tập',
    builder: (sheetContext) {
      final isWide = MediaQuery.sizeOf(sheetContext).width >= 720;
      final content = _ShortsEpisodesSheetContent(
        viewModel: viewModel,
        item: item,
        onOpenDetail: () {
          Navigator.of(sheetContext).pop();
          onOpenDetail();
        },
        onClose: () => Navigator.of(sheetContext).pop(),
      );
      if (isWide) return content;
      return SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * 0.68,
        child: content,
      );
    },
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
      return const _ShortsEpisodesSkeleton();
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
        final colors = AppThemeColors.of(context);
        final primary = Theme.of(context).colorScheme.primary;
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
                  ? primary.withValues(alpha: 0.18)
                  : (isHovered
                      ? colors.surfaceElevated
                      : colors.background),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: isActive || isFocused
                    ? primary
                    : AppTheme.borderSubtle,
                width: isActive ? 1.8 : 1.0,
              ),
            ),
            alignment: Alignment.center,
            child: Text(
              '${ep.episodeNumber}',
              style: TextStyle(
                fontSize: 14,
                fontWeight: isActive ? FontWeight.w800 : FontWeight.w600,
                color: isActive ? primary : AppTheme.textPrimary,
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
  await showAppAdaptiveSheet<void>(
    context: context,
    desktopWidth: 420,
    barrierLabel: 'Đóng bình luận',
    builder: (sheetContext) {
      final isWide = MediaQuery.sizeOf(sheetContext).width >= 720;
      final content = _ShortsCommentsSheetContent(
        viewModel: viewModel,
        item: item,
        onClose: () => Navigator.of(sheetContext).pop(),
      );
      if (isWide) return content;
      return Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.72,
          child: content,
        ),
      );
    },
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
  final FocusNode _commentFocusNode = FocusNode();
  final Set<String> _revealedSpoilerIds = <String>{};
  EpisodeCommentsResponse? _response;
  EpisodeCommentItem? _replyingTo;
  bool _isSpoiler = false;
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
    _commentFocusNode.dispose();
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

  void _startReply(EpisodeCommentItem comment) {
    setState(() {
      _replyingTo = comment;
      _actionError = null;
    });
    _commentFocusNode.requestFocus();
  }

  void _cancelReply() {
    setState(() => _replyingTo = null);
  }

  void _revealSpoiler(String commentId) {
    if (_revealedSpoilerIds.contains(commentId)) return;
    setState(() => _revealedSpoilerIds.add(commentId));
  }

  Future<void> _submitComment() async {
    final text = _commentController.text.trim();
    if (text.isEmpty || _isSubmitting) return;
    final replyingTo = _replyingTo;
    final targetParentId = replyingTo == null
        ? null
        : ((replyingTo.parentId != null && replyingTo.parentId!.isNotEmpty)
            ? replyingTo.parentId
            : replyingTo.id);
    final submitSpoiler = _isSpoiler;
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
        parentId: targetParentId,
        isSpoiler: submitSpoiler,
        authorName: _defaultAuthorName(),
        comment: text,
      );
      if (!mounted) return;
      _commentController.clear();
      setState(() {
        _isSubmitting = false;
        _replyingTo = null;
        _isSpoiler = false;
        final current = _response;
        if (current != null) {
          if (targetParentId != null) {
            var attached = false;
            final updatedComments = current.comments.map((item) {
              if (item.id == targetParentId) {
                attached = true;
                return item.copyWith(
                  replyCount: item.replyCount + 1,
                  replies: [...item.replies, created.comment],
                );
              }
              return item;
            }).toList(growable: false);
            _response = current.copyWith(
              summary: created.summary,
              comments: attached
                  ? updatedComments
                  : [created.comment, ...current.comments],
              total: current.total + 1,
            );
          } else {
            _response = current.copyWith(
              summary: created.summary,
              comments: [created.comment, ...current.comments],
              total: current.total + 1,
            );
          }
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

  EpisodeCommentItem _updateCommentNode(
    EpisodeCommentItem node,
    String targetId,
    EpisodeCommentItem Function(EpisodeCommentItem) updater,
  ) {
    if (node.id == targetId) return updater(node);
    if (node.replies.isEmpty) return node;
    var changed = false;
    final updatedReplies = <EpisodeCommentItem>[];
    for (final reply in node.replies) {
      final next = _updateCommentNode(reply, targetId, updater);
      if (!identical(next, reply)) changed = true;
      updatedReplies.add(next);
    }
    return changed ? node.copyWith(replies: updatedReplies) : node;
  }

  void _replaceComment(
    String commentId,
    EpisodeCommentItem Function(EpisodeCommentItem) updater,
  ) {
    final current = _response;
    if (current == null) return;
    final nextList = current.comments
        .map((c) => _updateCommentNode(c, commentId, updater))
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
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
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
                if (_replyingTo != null) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surfaceElevated,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppTheme.borderSubtle),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.reply_rounded,
                          size: 14,
                          color: colorScheme.primary,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Đang trả lời ${_replyingTo!.authorName}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: AppTheme.textPrimary,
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
                          onPressed: _cancelReply,
                          icon: const Icon(
                            Icons.close_rounded,
                            size: 16,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => setState(() => _isSpoiler = !_isSpoiler),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 20,
                          height: 20,
                          child: Checkbox(
                            value: _isSpoiler,
                            onChanged: (v) =>
                                setState(() => _isSpoiler = v ?? false),
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                          ),
                        ),
                        const SizedBox(width: 8),
                        const Flexible(
                          child: Text(
                            'Chứa tiết lộ nội dung (Spoiler)',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 6),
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
                        focusNode: _commentFocusNode,
                        minLines: 1,
                        maxLines: 3,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => _submitComment(),
                        decoration: InputDecoration(
                          hintText: _replyingTo != null
                              ? 'Viết trả lời cho ${_replyingTo!.authorName}...'
                              : 'Viết bình luận...',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      tooltip: 'Gửi bình luận',
                      onPressed: _isSubmitting ? null : _submitComment,
                      icon: _isSubmitting
                          ? SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: colorScheme.onPrimary,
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
      return const _ShortsCommentsSkeleton();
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
        return _ShortCommentTile(
          comment: comment,
          formatDate: _formatDate,
          revealedSpoilerIds: _revealedSpoilerIds,
          onRevealSpoiler: _revealSpoiler,
          onToggleLike: _toggleLike,
          onReply: _startReply,
        );
      },
    );
  }
}

class _ShortCommentTile extends StatelessWidget {
  const _ShortCommentTile({
    required this.comment,
    required this.formatDate,
    required this.revealedSpoilerIds,
    required this.onRevealSpoiler,
    required this.onToggleLike,
    required this.onReply,
    this.isReply = false,
  });

  final EpisodeCommentItem comment;
  final String Function(DateTime) formatDate;
  final Set<String> revealedSpoilerIds;
  final ValueChanged<String> onRevealSpoiler;
  final ValueChanged<EpisodeCommentItem> onToggleLike;
  final ValueChanged<EpisodeCommentItem> onReply;
  final bool isReply;

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final hideSpoiler =
        comment.isSpoiler && !revealedSpoilerIds.contains(comment.id);

    return Container(
      padding: EdgeInsets.all(isReply ? 10 : 12),
      decoration: BoxDecoration(
        color: isReply ? colors.surface : colors.surfaceElevated,
        borderRadius: BorderRadius.circular(isReply ? 10 : 12),
        border: Border.all(color: AppTheme.borderSubtle),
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
                      comment.authorName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    if (comment.isSpoiler)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: AppTheme.accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text(
                          'Spoiler',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.accent,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Text(
                formatDate(comment.createdAt),
                style: const TextStyle(
                  fontSize: 11,
                  color: AppTheme.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (hideSpoiler)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => onRevealSpoiler(comment.id),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: colors.background.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: AppTheme.accent.withValues(alpha: 0.45),
                  ),
                ),
                child: const Row(
                  children: [
                    Icon(
                      Icons.visibility_off_outlined,
                      size: 15,
                      color: AppTheme.accent,
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Nội dung tiết lộ — Chạm để xem',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.accent,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            Text(
              comment.comment,
              style: const TextStyle(
                fontSize: 13,
                height: 1.4,
                color: AppTheme.textPrimary,
              ),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => onToggleLike(comment),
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
              const SizedBox(width: 10),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => onReply(comment),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.reply_rounded,
                        size: 15,
                        color: AppTheme.textSecondary,
                      ),
                      SizedBox(width: 4),
                      Text(
                        'Trả lời',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (comment.replies.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              margin: const EdgeInsets.only(left: 10),
              padding: const EdgeInsets.only(left: 10),
              decoration: const BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: AppTheme.borderHighlight,
                    width: 2,
                  ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < comment.replies.length; i += 1) ...[
                    if (i > 0) const SizedBox(height: 8),
                    _ShortCommentTile(
                      comment: comment.replies[i],
                      formatDate: formatDate,
                      revealedSpoilerIds: revealedSpoilerIds,
                      onRevealSpoiler: onRevealSpoiler,
                      onToggleLike: onToggleLike,
                      onReply: onReply,
                      isReply: true,
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

Future<void> showShortsAiOptionsSheet({
  required BuildContext context,
  required ShortsViewModel viewModel,
}) async {
  await showAppAdaptiveSheet<void>(
    context: context,
    desktopWidth: 380,
    barrierLabel: 'Đóng tùy chọn phụ đề',
    builder: (sheetContext) {
      final isWide = MediaQuery.sizeOf(sheetContext).width >= 720;
      final content = _ShortsAiOptionsSheetContent(
        viewModel: viewModel,
        onClose: () => Navigator.of(sheetContext).pop(),
      );
      if (isWide) return content;
      return SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * 0.62,
        child: content,
      );
    },
  );
}

class _ShortsAiOptionsSheetContent extends StatelessWidget {
  const _ShortsAiOptionsSheetContent({
    required this.viewModel,
    required this.onClose,
  });

  final ShortsViewModel viewModel;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: viewModel,
      builder: (context, _) {
        final modes = <({String id, String label, IconData icon})>[
          (
            id: ShortsViewModel.vietsubModeOff,
            label: 'Tắt',
            icon: Icons.subtitles_off_outlined,
          ),
          (
            id: ShortsViewModel.vietsubModeSubOnly,
            label: 'Chỉ phụ đề',
            icon: Icons.subtitles_rounded,
          ),
          (
            id: ShortsViewModel.vietsubModeSubAndDub,
            label: 'Phụ đề + Lồng tiếng',
            icon: Icons.record_voice_over_rounded,
          ),
        ];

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
                    const Expanded(
                      child: Text(
                        'Phụ đề & Lồng tiếng',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Đóng',
                      onPressed: onClose,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    const Text(
                      'Chế độ hiển thị',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final mode in modes) ...[
                      _SelectableSheetRow(
                        icon: mode.icon,
                        label: mode.label,
                        selected: viewModel.vietsubMode == mode.id,
                        onTap: () => unawaited(viewModel.setVietsubMode(mode.id)),
                      ),
                      const SizedBox(height: 8),
                    ],
                    const SizedBox(height: 10),
                    const Text(
                      'Giọng đọc',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final voice in AiDubVoiceProfile.values)
                          ChoiceChip(
                            label: Text(voice.label),
                            selected: viewModel.aiVoice == voice,
                            onSelected: (_) =>
                                unawaited(viewModel.setAiVoice(voice)),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

Future<void> showShortsSpeedSheet({
  required BuildContext context,
  required ShortsViewModel viewModel,
}) async {
  await showAppAdaptiveSheet<void>(
    context: context,
    desktopWidth: 360,
    barrierLabel: 'Đóng tốc độ phát',
    builder: (sheetContext) {
      final isWide = MediaQuery.sizeOf(sheetContext).width >= 720;
      final content = _ShortsSpeedSheetContent(
        viewModel: viewModel,
        onClose: () => Navigator.of(sheetContext).pop(),
      );
      if (isWide) return content;
      return SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * 0.52,
        child: content,
      );
    },
  );
}

class _ShortsSpeedSheetContent extends StatelessWidget {
  const _ShortsSpeedSheetContent({
    required this.viewModel,
    required this.onClose,
  });

  final ShortsViewModel viewModel;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: viewModel,
      builder: (context, _) {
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
                    const Expanded(
                      child: Text(
                        'Tốc độ phát',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Đóng',
                      onPressed: onClose,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    for (final speed in ShortsViewModel.supportedPlaybackSpeeds) ...[
                      _SelectableSheetRow(
                        icon: Icons.speed_rounded,
                        label: formatShortSpeed(speed),
                        selected: (viewModel.playbackSpeed - speed).abs() < 0.01,
                        onTap: () {
                          unawaited(viewModel.setPlaybackSpeed(speed));
                          onClose();
                        },
                      ),
                      const SizedBox(height: 8),
                    ],
                    const Divider(height: 20),
                    SwitchListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                      title: const Text(
                        'Tự chuyển video tiếp theo',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      value: viewModel.autoAdvanceEnabled,
                      onChanged: (_) =>
                          unawaited(viewModel.toggleAutoAdvance()),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SelectableSheetRow extends StatelessWidget {
  const _SelectableSheetRow({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    return TvFocusable(
      borderRadius: BorderRadius.circular(12),
      semanticLabel: label,
      onTap: onTap,
      builder: (_, isFocused, isHovered) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: selected
              ? primary.withValues(alpha: 0.18)
              : (isHovered ? colors.surfaceElevated : colors.background),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected || isFocused ? primary : AppTheme.borderSubtle,
            width: selected ? 1.5 : 1.0,
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 18,
              color: selected ? primary : AppTheme.textSecondary,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? primary : AppTheme.textPrimary,
                ),
              ),
            ),
            if (selected)
              Icon(
                Icons.check_rounded,
                size: 18,
                color: primary,
              ),
          ],
        ),
      ),
    );
  }
}

class _ShortsEpisodesSkeleton extends StatelessWidget {
  const _ShortsEpisodesSkeleton();

  @override
  Widget build(BuildContext context) {
    return SkeletonPulseScope(
      child: GridView.builder(
        padding: const EdgeInsets.all(16),
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 86,
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.45,
        ),
        itemCount: 12,
        itemBuilder: (_, _) => const SkeletonBox(borderRadius: 10),
      ),
    );
  }
}

class _ShortsCommentsSkeleton extends StatelessWidget {
  const _ShortsCommentsSkeleton();

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    return SkeletonPulseScope(
      child: ListView.separated(
        padding: const EdgeInsets.all(14),
        physics: const NeverScrollableScrollPhysics(),
        itemCount: 5,
        separatorBuilder: (_, _) => const SizedBox(height: 10),
        itemBuilder: (_, _) => Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: colors.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.borderSubtle),
          ),
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  SkeletonBox(width: 110, height: 12, borderRadius: 4),
                  Spacer(),
                  SkeletonBox(width: 56, height: 10, borderRadius: 4),
                ],
              ),
              SizedBox(height: 8),
              FractionallySizedBox(
                widthFactor: 0.9,
                alignment: Alignment.centerLeft,
                child: SkeletonBox(height: 12, borderRadius: 4),
              ),
              SizedBox(height: 6),
              FractionallySizedBox(
                widthFactor: 0.55,
                alignment: Alignment.centerLeft,
                child: SkeletonBox(height: 12, borderRadius: 4),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
