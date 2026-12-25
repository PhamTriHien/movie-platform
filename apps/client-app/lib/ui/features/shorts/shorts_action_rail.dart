import 'package:flutter/material.dart';

import '../../../domain/models/short_models.dart';
import '../../core/app_motion.dart';
import '../../core/app_theme.dart';
import '../../core/tv_focus_utils.dart';

String formatShortCount(int count) {
  if (count <= 0) return '0';
  if (count >= 1000000) {
    final val = (count / 1000000).toStringAsFixed(1);
    return '${val.replaceAll('.0', '').replaceAll('.', ',')}M';
  }
  if (count >= 1000) {
    final val = (count / 1000).toStringAsFixed(1);
    return '${val.replaceAll('.0', '').replaceAll('.', ',')}K';
  }
  return '$count';
}

class ShortsActionRail extends StatelessWidget {
  const ShortsActionRail({
    super.key,
    required this.item,
    required this.isSaved,
    required this.isMuted,
    required this.isAiEnabled,
    required this.isAiLoading,
    required this.onToggleLike,
    required this.onOpenComments,
    required this.onToggleBookmark,
    required this.onOpenEpisodes,
    required this.onToggleAi,
    required this.onToggleMute,
    this.onShare,
    this.isCleanMode = false,
    this.onToggleCleanMode,
    this.firstFocusNode,
  });

  final ShortVideoItem item;
  final bool isSaved;
  final bool isMuted;
  final bool isAiEnabled;
  final bool isAiLoading;
  final VoidCallback onToggleLike;
  final VoidCallback onOpenComments;
  final VoidCallback onToggleBookmark;
  final VoidCallback onOpenEpisodes;
  final VoidCallback onToggleAi;
  final VoidCallback onToggleMute;
  final VoidCallback? onShare;
  final bool isCleanMode;
  final VoidCallback? onToggleCleanMode;
  final FocusNode? firstFocusNode;

  @override
  Widget build(BuildContext context) {
    return FocusTraversalGroup(
      policy: OrderedTraversalPolicy(),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _RailActionButton(
            focusNode: firstFocusNode,
            icon: item.likedByMe
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
            iconColor: item.likedByMe ? const Color(0xFFEF4444) : Colors.white,
            label: formatShortCount(item.likeCount),
            semanticLabel: item.likedByMe ? 'Bỏ thích' : 'Thích',
            onTap: onToggleLike,
          ),
          const SizedBox(height: 10),
          _RailActionButton(
            icon: Icons.chat_bubble_rounded,
            label: 'Bình luận',
            semanticLabel: 'Bình luận',
            onTap: onOpenComments,
          ),
          const SizedBox(height: 10),
          _RailActionButton(
            icon: isSaved
                ? Icons.bookmark_rounded
                : Icons.bookmark_border_rounded,
            iconColor: isSaved ? AppTheme.primary : Colors.white,
            label: isSaved ? 'Đã lưu' : 'Lưu',
            semanticLabel: isSaved ? 'Bỏ lưu' : 'Lưu vào thư viện',
            onTap: onToggleBookmark,
          ),
          if (onShare != null) ...[
            const SizedBox(height: 10),
            _RailActionButton(
              icon: Icons.share_rounded,
              label: 'Chia sẻ',
              semanticLabel: 'Chia sẻ',
              onTap: onShare!,
            ),
          ],
          if (item.hasMultipleEpisodes) ...[
            const SizedBox(height: 10),
            _RailActionButton(
              icon: Icons.video_library_rounded,
              label: 'Tập',
              semanticLabel: 'Danh sách tập',
              onTap: onOpenEpisodes,
            ),
          ],
          if (item.supportsAiSubtitles) ...[
            const SizedBox(height: 10),
            _RailActionButton(
              icon: Icons.subtitles_rounded,
              iconColor: isAiEnabled ? AppTheme.primary : Colors.white,
              borderColor: isAiEnabled ? AppTheme.primary : null,
              isLoading: isAiLoading,
              label: 'Vietsub',
              semanticLabel:
                  isAiEnabled ? 'Tắt phụ đề và lồng tiếng' : 'Bật phụ đề và lồng tiếng',
              onTap: onToggleAi,
            ),
          ],
          const SizedBox(height: 10),
          _RailActionButton(
            icon: isMuted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
            iconColor: isMuted ? AppTheme.textSecondary : Colors.white,
            label: isMuted ? 'Tắt tiếng' : 'Âm thanh',
            semanticLabel: isMuted ? 'Bật âm thanh' : 'Tắt âm thanh',
            onTap: onToggleMute,
          ),
          if (onToggleCleanMode != null) ...[
            const SizedBox(height: 10),
            _RailActionButton(
              icon: isCleanMode
                  ? Icons.visibility_rounded
                  : Icons.visibility_off_outlined,
              iconColor: isCleanMode ? AppTheme.primary : Colors.white,
              label: 'Chế độ gọn',
              semanticLabel:
                  isCleanMode ? 'Thoát chế độ gọn' : 'Bật chế độ gọn',
              onTap: onToggleCleanMode!,
            ),
          ],
        ],
      ),
    );
  }
}

class _RailActionButton extends StatelessWidget {
  const _RailActionButton({
    required this.icon,
    required this.label,
    required this.semanticLabel,
    required this.onTap,
    this.focusNode,
    this.iconColor = Colors.white,
    this.borderColor,
    this.isLoading = false,
  });

  final IconData icon;
  final String label;
  final String semanticLabel;
  final VoidCallback onTap;
  final FocusNode? focusNode;
  final Color iconColor;
  final Color? borderColor;
  final bool isLoading;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TvFocusable(
          focusNode: focusNode,
          borderRadius: BorderRadius.circular(999),
          ensureVisible: false,
          scaleOnHover: 1.06,
          scaleOnPress: 0.90,
          semanticLabel: semanticLabel,
          onTap: onTap,
          builder: (context, isFocused, isHovered) {
            final activeBorder = borderColor ??
                (isHovered
                    ? Colors.white.withValues(alpha: 0.42)
                    : Colors.white.withValues(alpha: 0.16));
            final isActiveToggle =
                icon == Icons.favorite_rounded || icon == Icons.bookmark_rounded;
            return AnimatedContainer(
              duration: AppMotion.duration(context, AppMotion.fast),
              curve: AppMotion.easeOut,
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.black.withValues(alpha: isHovered ? 0.65 : 0.46),
                border: Border.all(
                  color: activeBorder,
                  width: borderColor != null ? 1.8 : 1.0,
                ),
              ),
              alignment: Alignment.center,
              child: AnimatedSwitcher(
                duration: AppMotion.duration(
                  context,
                  const Duration(milliseconds: 180),
                ),
                switchInCurve:
                    isActiveToggle ? AppMotion.springBack : AppMotion.easeOut,
                switchOutCurve: Curves.easeOut,
                transitionBuilder: (child, animation) {
                  if (AppMotion.isReduced(context)) return child;
                  return FadeTransition(
                    opacity: animation,
                    child: ScaleTransition(
                      scale: Tween<double>(begin: 0.78, end: 1.0)
                          .animate(animation),
                      child: child,
                    ),
                  );
                },
                child: isLoading
                    ? const SizedBox(
                        key: ValueKey('rail-loading'),
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppTheme.primary,
                        ),
                      )
                    : Icon(
                        icon,
                        key: ValueKey((icon, iconColor.toARGB32(), isLoading)),
                        size: 22,
                        color: iconColor,
                      ),
              ),
            );
          },
        ),
        const SizedBox(height: 4),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: Colors.white,
              shadows: [
                Shadow(
                  color: Color(0xAA000000),
                  blurRadius: 6,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
