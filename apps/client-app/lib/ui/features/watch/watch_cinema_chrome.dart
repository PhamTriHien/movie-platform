part of 'watch_screen.dart';

class _DockedEmbedTopBar extends StatelessWidget {
  const _DockedEmbedTopBar({
    required this.title,
    this.subtitle,
    required this.sources,
    required this.selectedSourceId,
    required this.hasEpisodes,
    this.currentEpisodeNumber,
    required this.totalEpisodes,
    required this.isEpisodesOpen,
    required this.hasNextEpisode,
    required this.hasCommunity,
    required this.isCommunityOpen,
    required this.communityCount,
    required this.isDesktop,
    required this.isAlwaysOnTop,
    required this.isFullscreen,
    required this.onBack,
    required this.onSourceMenuOpened,
    required this.onSourceMenuCanceled,
    required this.onSourceChanged,
    required this.onToggleEpisodes,
    required this.onNextEpisode,
    required this.onToggleCommunity,
    required this.onToggleAlwaysOnTop,
    required this.onToggleFullscreen,
  });

  final String title;
  final String? subtitle;
  final List<PlaybackSource> sources;
  final String? selectedSourceId;
  final bool hasEpisodes;
  final int? currentEpisodeNumber;
  final int totalEpisodes;
  final bool isEpisodesOpen;
  final bool hasNextEpisode;
  final bool hasCommunity;
  final bool isCommunityOpen;
  final int communityCount;
  final bool isDesktop;
  final bool isAlwaysOnTop;
  final bool isFullscreen;
  final VoidCallback onBack;
  final VoidCallback onSourceMenuOpened;
  final VoidCallback onSourceMenuCanceled;
  final ValueChanged<String> onSourceChanged;
  final VoidCallback onToggleEpisodes;
  final VoidCallback onNextEpisode;
  final VoidCallback onToggleCommunity;
  final VoidCallback onToggleAlwaysOnTop;
  final VoidCallback onToggleFullscreen;

  String _activeSourceLabel() {
    final idx = sources.indexWhere((s) => s.id == selectedSourceId);
    if (idx < 0) return 'Máy chủ';
    return formatPlaybackServerDisplayLabel(sources[idx], idx);
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF0C1018),
      child: Container(
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: Colors.white12)),
        ),
        child: SafeArea(
          bottom: false,
          child: SizedBox(
            height: 48,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth >= 680;
                final showCommunityCount =
                    constraints.maxWidth >= 780 && communityCount > 0;
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [
                      _DockedIconButton(
                        tooltip: 'Quay lại',
                        icon: Icons.arrow_back_rounded,
                        onPressed: onBack,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.textPrimary,
                                height: 1.15,
                              ),
                            ),
                            if (subtitle != null)
                              Text(
                                subtitle!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                  color: AppTheme.textPrimary
                                      .withValues(alpha: 0.7),
                                  height: 1.15,
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      if (sources.length > 1) ...[
                        PopupMenuButton<String>(
                          tooltip: 'Đổi máy chủ phát',
                          initialValue: selectedSourceId,
                          onOpened: onSourceMenuOpened,
                          onCanceled: onSourceMenuCanceled,
                          onSelected: onSourceChanged,
                          itemBuilder: (context) => [
                            for (var i = 0; i < sources.length; i++)
                              PopupMenuItem<String>(
                                value: sources[i].id,
                                child: Text(
                                  formatPlaybackServerDisplayLabel(
                                    sources[i],
                                    i,
                                  ),
                                ),
                              ),
                          ],
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 140),
                            child: _PlayerPillButton(
                              icon: Icons.dns_outlined,
                              label: isWide ? _activeSourceLabel() : null,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      if (hasEpisodes) ...[
                        Tooltip(
                          message: 'Danh sách tập',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: onToggleEpisodes,
                            child: _PlayerPillButton(
                              icon: Icons.view_list_rounded,
                              label: isWide
                                  ? (currentEpisodeNumber != null
                                      ? 'Tập $currentEpisodeNumber/$totalEpisodes'
                                      : '$totalEpisodes tập')
                                  : null,
                              highlighted: isEpisodesOpen,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                      ],
                      if (hasNextEpisode)
                        _DockedIconButton(
                          tooltip: 'Tập tiếp theo',
                          icon: Icons.skip_next_rounded,
                          onPressed: onNextEpisode,
                        ),
                      if (hasCommunity)
                        showCommunityCount
                            ? Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: Tooltip(
                                  message: 'Bình luận & Đánh giá',
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(8),
                                    onTap: onToggleCommunity,
                                    child: _PlayerPillButton(
                                      icon: Icons.forum_outlined,
                                      label: '$communityCount',
                                      highlighted: isCommunityOpen,
                                    ),
                                  ),
                                ),
                              )
                            : _DockedIconButton(
                                tooltip: 'Bình luận & Đánh giá',
                                icon: Icons.forum_outlined,
                                highlighted: isCommunityOpen,
                                onPressed: onToggleCommunity,
                              ),
                      if (isDesktop)
                        _DockedIconButton(
                          tooltip: isAlwaysOnTop
                              ? 'Bỏ ghim nổi'
                              : 'Ghim cửa sổ nổi',
                          icon: isAlwaysOnTop
                              ? Icons.push_pin_rounded
                              : Icons.push_pin_outlined,
                          highlighted: isAlwaysOnTop,
                          onPressed: onToggleAlwaysOnTop,
                        ),
                      _DockedIconButton(
                        tooltip: isFullscreen ? 'Thu nhỏ' : 'Toàn màn hình',
                        icon: isFullscreen
                            ? Icons.fullscreen_exit_rounded
                            : Icons.fullscreen_rounded,
                        onPressed: onToggleFullscreen,
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _DockedIconButton extends StatelessWidget {
  const _DockedIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.highlighted = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      padding: const EdgeInsets.all(6),
      constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
      visualDensity: VisualDensity.compact,
      icon: Icon(
        icon,
        size: 19,
        color: highlighted ? AppTheme.primary : AppTheme.textPrimary,
      ),
    );
  }
}

class _TopCinemaBar extends StatelessWidget {
  const _TopCinemaBar({
    required this.title,
    this.subtitle,
    required this.sleepTimerRemainingListenable,
    required this.isDesktop,
    required this.isWeb,
    required this.isTouch,
    required this.showPip,
    required this.isAlwaysOnTop,
    required this.onBack,
    required this.onToggleAlwaysOnTop,
    required this.onEnterPip,
    required this.onLockTouch,
  });

  final String title;
  final String? subtitle;
  final ValueListenable<Duration?> sleepTimerRemainingListenable;
  final bool isDesktop;
  final bool isWeb;
  final bool isTouch;
  final bool showPip;
  final bool isAlwaysOnTop;
  final VoidCallback onBack;
  final VoidCallback onToggleAlwaysOnTop;
  final VoidCallback onEnterPip;
  final VoidCallback onLockTouch;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0.0, 0.55, 1.0],
          colors: [
            Colors.black.withValues(alpha: 0.85),
            Colors.black.withValues(alpha: 0.38),
            Colors.transparent,
          ],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 26),
          child: Row(
            children: [
              _GlassCircleButton(
                tooltip: 'Quay lại',
                icon: Icons.arrow_back_rounded,
                onPressed: onBack,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textPrimary,
                        shadows: [Shadow(color: Colors.black54, blurRadius: 6)],
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: AppTheme.textPrimary.withValues(alpha: 0.72),
                          shadows: const [
                            Shadow(color: Colors.black54, blurRadius: 4),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              RepaintBoundary(
                child: ValueListenableBuilder<Duration?>(
                  valueListenable: sleepTimerRemainingListenable,
                  builder: (context, remaining, _) {
                    if (remaining == null) return const SizedBox.shrink();
                    return Container(
                      margin: const EdgeInsets.only(left: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: AppTheme.primary.withValues(alpha: 0.7),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.bedtime_outlined,
                            size: 13,
                            color: AppTheme.primary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            formatDurationShort(remaining.inSeconds),
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.primary,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(width: 8),
              if (isDesktop && !isWeb) ...[
                _GlassCircleButton(
                  tooltip: isAlwaysOnTop ? 'Bỏ ghim nổi' : 'Ghim cửa sổ nổi',
                  icon: isAlwaysOnTop
                      ? Icons.push_pin_rounded
                      : Icons.push_pin_outlined,
                  iconColor:
                      isAlwaysOnTop ? AppTheme.primary : AppTheme.textPrimary,
                  onPressed: onToggleAlwaysOnTop,
                ),
                if (showPip) const SizedBox(width: 8),
              ],
              if (showPip)
                _GlassCircleButton(
                  tooltip: 'Cửa sổ nổi',
                  icon: Icons.picture_in_picture_alt_outlined,
                  onPressed: onEnterPip,
                ),
              if (isTouch) ...[
                if (showPip) const SizedBox(width: 8),
                _GlassCircleButton(
                  tooltip: 'Khóa cảm ứng',
                  icon: Icons.lock_outline_rounded,
                  onPressed: onLockTouch,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _GlassCircleButton extends StatelessWidget {
  const _GlassCircleButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.iconColor = AppTheme.textPrimary,
    this.size = 19,
    this.padding = 8,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final Color iconColor;
  final double size;
  final double padding;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: TvFocusable(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(999),
        ensureVisible: false,
        semanticLabel: tooltip,
        builder: (_, isFocused, isHovered) => AnimatedContainer(
          duration: AppMotion.duration(context, AppMotion.fast),
          curve: AppMotion.easeOut,
          padding: EdgeInsets.all(padding),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.black.withValues(
              alpha: isFocused || isHovered ? 0.68 : 0.44,
            ),
            border: Border.all(
              color: isFocused
                  ? AppTheme.primary
                  : Colors.white.withValues(alpha: 0.14),
              width: isFocused ? 2.0 : 1.0,
            ),
          ),
          child: Icon(icon, size: size, color: iconColor),
        ),
      ),
    );
  }
}

class _PlayerPillButton extends StatelessWidget {
  const _PlayerPillButton({
    this.label,
    this.icon,
    this.highlighted = false,
    this.focused = false,
    this.showWarningDot = false,
  });

  final String? label;
  final IconData? icon;
  final bool highlighted;
  final bool focused;
  final bool showWarningDot;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: label == null ? 8 : 10,
        vertical: 5,
      ),
      decoration: BoxDecoration(
        color: highlighted
            ? AppTheme.navIndicator
            : Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: focused
              ? AppTheme.primary
              : highlighted
                  ? AppTheme.primary.withValues(alpha: 0.65)
                  : Colors.white.withValues(alpha: 0.14),
          width: focused ? 2.0 : 1.0,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: highlighted ? AppTheme.primary : AppTheme.textPrimary,
                ),
                if (showWarningDot)
                  Positioned(
                    top: -2,
                    right: -2,
                    child: Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: Colors.amberAccent,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.black,
                          width: 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            if (label != null) const SizedBox(width: 5),
          ],
          if (label != null)
            Flexible(
              child: Text(
                label!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: highlighted ? AppTheme.primary : AppTheme.textPrimary,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PlayerSourceMenuButton extends StatefulWidget {
  const _PlayerSourceMenuButton({
    required this.sources,
    required this.selectedSourceId,
    required this.activeLabel,
    required this.onOpened,
    required this.onSelected,
  });

  final List<PlaybackSource> sources;
  final String? selectedSourceId;
  final String activeLabel;
  final VoidCallback onOpened;
  final ValueChanged<String> onSelected;

  @override
  State<_PlayerSourceMenuButton> createState() =>
      _PlayerSourceMenuButtonState();
}

class _PlayerSourceMenuButtonState extends State<_PlayerSourceMenuButton> {
  bool _isFocused = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (_isFocused != focused) {
          setState(() => _isFocused = focused);
        }
      },
      child: PopupMenuButton<String>(
        tooltip: 'Máy chủ phát',
        initialValue: widget.selectedSourceId,
        onOpened: widget.onOpened,
        onSelected: widget.onSelected,
        itemBuilder: (context) => [
          for (var i = 0; i < widget.sources.length; i++)
            PopupMenuItem(
              value: widget.sources[i].id,
              child: Text(
                formatPlaybackServerDisplayLabel(widget.sources[i], i),
              ),
            ),
        ],
        child: _PlayerPillButton(
          icon: Icons.dns_outlined,
          label: widget.activeLabel,
          focused: _isFocused,
        ),
      ),
    );
  }
}

class _CinemaScrubber extends StatefulWidget {
  const _CinemaScrubber({
    this.focusNode,
    required this.position,
    required this.buffered,
    required this.duration,
    required this.isDesktop,
    required this.onSeek,
    required this.onInteract,
  });

  final FocusNode? focusNode;
  final Duration position;
  final Duration buffered;
  final Duration duration;
  final bool isDesktop;
  final ValueChanged<Duration> onSeek;
  final VoidCallback onInteract;

  @override
  State<_CinemaScrubber> createState() => _CinemaScrubberState();
}

class _CinemaScrubberState extends State<_CinemaScrubber> {
  bool _isHovering = false;
  bool _isDragging = false;
  bool _isFocused = false;
  double? _hoverFraction;
  double? _dragFraction;

  double _fractionForDx(double dx, double width) {
    if (width <= 0) return 0.0;
    return (dx / width).clamp(0.0, 1.0);
  }

  void _seekFromFraction(double fraction) {
    final totalMs = widget.duration.inMilliseconds;
    if (totalMs <= 0) return;
    final targetMs = (totalMs * fraction.clamp(0.0, 1.0)).round();
    widget.onSeek(Duration(milliseconds: targetMs));
  }

  void _seekByDeltaSeconds(int deltaSeconds) {
    final totalMs = widget.duration.inMilliseconds;
    if (totalMs <= 0) return;
    widget.onInteract();
    final targetMs =
        (widget.position.inMilliseconds + deltaSeconds * 1000).clamp(0, totalMs);
    widget.onSeek(Duration(milliseconds: targetMs));
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft) {
      _seekByDeltaSeconds(-10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _seekByDeltaSeconds(10);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final totalMs = widget.duration.inMilliseconds;
    final currentFraction = totalMs > 0
        ? (widget.position.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;
    final bufferedFraction = totalMs > 0
        ? (widget.buffered.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;
    final effectiveFraction =
        _isDragging ? (_dragFraction ?? currentFraction) : currentFraction;
    final isExpanded = _isHovering || _isDragging || _isFocused;

    return Focus(
      focusNode: widget.focusNode,
      onFocusChange: (focused) {
        if (_isFocused != focused) {
          setState(() => _isFocused = focused);
        }
        if (focused) {
          widget.onInteract();
        }
      },
      onKeyEvent: _handleKeyEvent,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final previewFraction = _isDragging
              ? _dragFraction
              : (_isFocused
                  ? effectiveFraction
                  : (widget.isDesktop ? _hoverFraction : null));
          final previewSeconds = totalMs > 0 && previewFraction != null
              ? ((totalMs * previewFraction) / 1000).round()
              : null;

          return MouseRegion(
            cursor: totalMs > 0
                ? SystemMouseCursors.click
                : MouseCursor.defer,
            onEnter: (_) => setState(() => _isHovering = true),
            onExit: (_) => setState(() {
              _isHovering = false;
              _hoverFraction = null;
            }),
            onHover: (event) {
              widget.onInteract();
              setState(() {
                _hoverFraction = _fractionForDx(event.localPosition.dx, width);
              });
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: totalMs > 0
                  ? (details) {
                      widget.onInteract();
                      _seekFromFraction(
                        _fractionForDx(details.localPosition.dx, width),
                      );
                    }
                  : null,
              onHorizontalDragStart: totalMs > 0
                  ? (details) {
                      widget.onInteract();
                      setState(() {
                        _isDragging = true;
                        _dragFraction = _fractionForDx(
                          details.localPosition.dx,
                          width,
                        );
                      });
                    }
                  : null,
              onHorizontalDragUpdate: totalMs > 0
                  ? (details) {
                      widget.onInteract();
                      setState(() {
                        _dragFraction = _fractionForDx(
                          details.localPosition.dx,
                          width,
                        );
                      });
                    }
                  : null,
              onHorizontalDragEnd: totalMs > 0
                  ? (_) {
                      final target = _dragFraction;
                      setState(() {
                        _isDragging = false;
                        _dragFraction = null;
                      });
                      if (target != null) {
                        _seekFromFraction(target);
                      }
                    }
                  : null,
              onHorizontalDragCancel: () {
                setState(() {
                  _isDragging = false;
                  _dragFraction = null;
                });
              },
              child: SizedBox(
                height: 26,
                child: Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.centerLeft,
                  children: [
                    if (previewSeconds != null &&
                        previewFraction != null &&
                        isExpanded)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 24,
                        child: Align(
                          alignment: Alignment(previewFraction * 2 - 1, 0),
                          child: IgnorePointer(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minWidth: 52),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xE60B0D14),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: _isFocused
                                        ? AppTheme.primary
                                        : Colors.white24,
                                    width: _isFocused ? 1.5 : 1.0,
                                  ),
                                ),
                                child: Text(
                                  formatDurationShort(previewSeconds),
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: AppTheme.textPrimary,
                                    fontFeatures: [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      height: isExpanded ? 7.0 : 3.0,
                      width: width,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(999),
                        border: _isFocused
                            ? Border.all(color: AppTheme.primary, width: 1.5)
                            : null,
                      ),
                      child: Stack(
                        children: [
                          FractionallySizedBox(
                            widthFactor: bufferedFraction,
                            alignment: Alignment.centerLeft,
                            child: Container(
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.38),
                                borderRadius: BorderRadius.circular(999),
                              ),
                            ),
                          ),
                          FractionallySizedBox(
                            widthFactor: effectiveFraction,
                            alignment: Alignment.centerLeft,
                            child: Container(
                              decoration: BoxDecoration(
                                color: AppTheme.primary,
                                borderRadius: BorderRadius.circular(999),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (totalMs > 0)
                      Positioned(
                        left: (effectiveFraction * width - (isExpanded ? 6.5 : 0))
                            .clamp(0.0, math.max(0.0, width - 13.0)),
                        child: AnimatedScale(
                          scale: isExpanded ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 120),
                          child: Container(
                            width: 13,
                            height: 13,
                            decoration: const BoxDecoration(
                              color: AppTheme.primary,
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black54,
                                  blurRadius: 4,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _PreRollAdOverlay extends StatelessWidget {
  const _PreRollAdOverlay({
    required this.slot,
    required this.secondsRemaining,
    required this.canSkip,
    required this.skipRemainingSeconds,
    required this.onSkip,
    required this.onTapAd,
  });

  final AdSlotItem slot;
  final int secondsRemaining;
  final bool canSkip;
  final int skipRemainingSeconds;
  final VoidCallback onSkip;
  final VoidCallback onTapAd;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.black.withValues(alpha: 0.9),
      padding: const EdgeInsets.all(24),
      child: Stack(
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.campaign_outlined,
                        size: 38,
                        color: AppTheme.primary,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        slot.title,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Phát phim sau ${secondsRemaining}s',
                        style: const TextStyle(color: AppTheme.textSecondary),
                      ),
                      if (slot.clickUrl != null &&
                          slot.clickUrl!.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        OutlinedButton.icon(
                          onPressed: onTapAd,
                          icon: const Icon(Icons.open_in_new, size: 16),
                          label: const Text('Tìm hiểu thêm'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            right: 12,
            bottom: 12,
            child: FilledButton(
              onPressed: canSkip ? onSkip : null,
              child: Text(
                canSkip
                    ? 'Bỏ qua quảng cáo'
                    : 'Bỏ qua sau ${skipRemainingSeconds}s',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BottomCinemaBar extends StatelessWidget {
  const _BottomCinemaBar({
    required this.snapshot,
    required this.playbackSnapshotListenable,
    this.scrubberFocusNode,
    required this.sources,
    required this.selectedSourceId,
    required this.hasEpisodes,
    this.currentEpisodeNumber,
    required this.totalEpisodes,
    required this.isEpisodesOpen,
    required this.hasCommunity,
    required this.isCommunityOpen,
    required this.communityCount,
    this.hasWatchParty = false,
    this.isWatchPartyOpen = false,
    this.watchPartyCount = 0,
    this.hasSubtitles = true,
    required this.isSubtitlesOpen,
    required this.isSubtitleActive,
    this.hasAiDub = true,
    required this.isAiDubOpen,
    required this.isAiDubActive,
    this.isAiDubError = false,
    required this.isSettingsOpen,
    required this.isMuted,
    required this.volume,
    required this.isFullscreen,
    required this.hasNextEpisode,
    required this.isDesktop,
    required this.onTogglePlayPause,
    required this.onSeek,
    required this.onSeekBackward,
    required this.onSeekForward,
    required this.onToggleMute,
    required this.onVolumeChanged,
    required this.onSourceChanged,
    required this.onToggleEpisodes,
    required this.onToggleCommunity,
    this.onToggleWatchParty,
    required this.onToggleSubtitles,
    required this.onToggleAiDub,
    required this.onToggleSettings,
    required this.onToggleFullscreen,
    required this.onNextEpisode,
    required this.onInteract,
  });

  final PlayerSnapshot snapshot;
  final ValueListenable<PlayerSnapshot> playbackSnapshotListenable;
  final FocusNode? scrubberFocusNode;
  final List<PlaybackSource> sources;
  final String? selectedSourceId;
  final bool hasEpisodes;
  final int? currentEpisodeNumber;
  final int totalEpisodes;
  final bool isEpisodesOpen;
  final bool hasCommunity;
  final bool isCommunityOpen;
  final int communityCount;
  final bool hasWatchParty;
  final bool isWatchPartyOpen;
  final int watchPartyCount;
  final bool hasSubtitles;
  final bool isSubtitlesOpen;
  final bool isSubtitleActive;
  final bool hasAiDub;
  final bool isAiDubOpen;
  final bool isAiDubActive;
  final bool isAiDubError;
  final bool isSettingsOpen;
  final bool isMuted;
  final double volume;
  final bool isFullscreen;
  final bool hasNextEpisode;
  final bool isDesktop;
  final VoidCallback onTogglePlayPause;
  final ValueChanged<Duration> onSeek;
  final VoidCallback onSeekBackward;
  final VoidCallback onSeekForward;
  final VoidCallback onToggleMute;
  final ValueChanged<double> onVolumeChanged;
  final ValueChanged<String> onSourceChanged;
  final VoidCallback onToggleEpisodes;
  final VoidCallback onToggleCommunity;
  final VoidCallback? onToggleWatchParty;
  final VoidCallback onToggleSubtitles;
  final VoidCallback onToggleAiDub;
  final VoidCallback onToggleSettings;
  final VoidCallback onToggleFullscreen;
  final VoidCallback onNextEpisode;
  final VoidCallback onInteract;

  String _activeSourceLabel() {
    final idx = sources.indexWhere((s) => s.id == selectedSourceId);
    if (idx < 0) return 'Máy chủ';
    return formatPlaybackServerDisplayLabel(sources[idx], idx);
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final showVolumeSlider = width >= 640;

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          stops: const [0.0, 0.52, 1.0],
          colors: [
            Colors.black.withValues(alpha: 0.92),
            Colors.black.withValues(alpha: 0.56),
            Colors.transparent,
          ],
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 28, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              RepaintBoundary(
                child: ValueListenableBuilder<PlayerSnapshot>(
                  valueListenable: playbackSnapshotListenable,
                  builder: (context, liveSnapshot, _) => _CinemaScrubber(
                    focusNode: scrubberFocusNode,
                    position: liveSnapshot.position,
                    buffered: liveSnapshot.bufferedPosition,
                    duration: liveSnapshot.duration,
                    isDesktop: isDesktop,
                    onSeek: onSeek,
                    onInteract: onInteract,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: snapshot.isPlaying ? 'Tạm dừng' : 'Phát',
                            onPressed: onTogglePlayPause,
                            visualDensity: VisualDensity.compact,
                            icon: Icon(
                              snapshot.isPlaying
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              color: AppTheme.primary,
                              size: 26,
                            ),
                          ),
                          IconButton(
                            tooltip: 'Tua lại 10 giây',
                            onPressed: onSeekBackward,
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.replay_10, size: 20),
                          ),
                          IconButton(
                            tooltip: 'Tua tới 10 giây',
                            onPressed: onSeekForward,
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.forward_10, size: 20),
                          ),
                          if (hasNextEpisode)
                            IconButton(
                              tooltip: 'Tập tiếp theo',
                              onPressed: onNextEpisode,
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(
                                Icons.skip_next_rounded,
                                size: 24,
                              ),
                            ),
                          IconButton(
                            tooltip: isMuted ? 'Bật tiếng' : 'Tắt tiếng',
                            onPressed: onToggleMute,
                            visualDensity: VisualDensity.compact,
                            icon: Icon(
                              isMuted
                                  ? Icons.volume_off_rounded
                                  : Icons.volume_up_rounded,
                              size: 20,
                            ),
                          ),
                          if (showVolumeSlider)
                            SizedBox(
                              width: 72,
                              child: SliderTheme(
                                data: Theme.of(context).sliderTheme.copyWith(
                                      trackHeight: 2.5,
                                      thumbShape: const RoundSliderThumbShape(
                                        enabledThumbRadius: 4.5,
                                      ),
                                      overlayShape: const RoundSliderOverlayShape(
                                        overlayRadius: 10,
                                      ),
                                    ),
                                child: TvFriendlySlider(
                                  builder: (context, focusNode) => Slider(
                                    focusNode: focusNode,
                                    value: volume.clamp(0.0, 1.0),
                                    onChanged: onVolumeChanged,
                                  ),
                                ),
                              ),
                            ),
                          const SizedBox(width: 6),
                          RepaintBoundary(
                            child: ValueListenableBuilder<PlayerSnapshot>(
                              valueListenable: playbackSnapshotListenable,
                              builder: (context, liveSnapshot, _) => Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(
                                      text: formatDurationShort(
                                        liveSnapshot.position.inSeconds,
                                      ),
                                      style: const TextStyle(
                                        color: AppTheme.textPrimary,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    TextSpan(
                                      text:
                                          ' / ${formatDurationShort(liveSnapshot.duration.inSeconds)}',
                                      style: TextStyle(
                                        color:
                                            Colors.white.withValues(alpha: 0.56),
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                ),
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (hasEpisodes) ...[
                    Tooltip(
                      message: 'Danh sách tập',
                      child: TvFocusable(
                        trackHover: false,
                        borderRadius: BorderRadius.circular(8),
                        onTap: onToggleEpisodes,
                        showFocusRing: false,
                        builder: (context, isFocused, isHovered) =>
                            _PlayerPillButton(
                          icon: Icons.view_list_rounded,
                          label: currentEpisodeNumber != null
                              ? 'Tập $currentEpisodeNumber/$totalEpisodes'
                              : '$totalEpisodes tập',
                          highlighted: isEpisodesOpen,
                          focused: isFocused,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (hasCommunity) ...[
                    Tooltip(
                      message: 'Bình luận & Đánh giá',
                      child: TvFocusable(
                        trackHover: false,
                        borderRadius: BorderRadius.circular(8),
                        onTap: onToggleCommunity,
                        showFocusRing: false,
                        builder: (context, isFocused, isHovered) =>
                            _PlayerPillButton(
                          icon: Icons.forum_outlined,
                          label: communityCount > 0 ? '$communityCount' : null,
                          highlighted: isCommunityOpen,
                          focused: isFocused,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (hasWatchParty && onToggleWatchParty != null) ...[
                    Tooltip(
                      message: 'Xem chung',
                      child: TvFocusable(
                        trackHover: false,
                        borderRadius: BorderRadius.circular(8),
                        onTap: onToggleWatchParty,
                        showFocusRing: false,
                        builder: (context, isFocused, isHovered) =>
                            _PlayerPillButton(
                          icon: Icons.groups_outlined,
                          label: watchPartyCount > 0 ? '$watchPartyCount' : null,
                          highlighted: isWatchPartyOpen,
                          focused: isFocused,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (sources.length > 1) ...[
                    _PlayerSourceMenuButton(
                      sources: sources,
                      selectedSourceId: selectedSourceId,
                      activeLabel: _activeSourceLabel(),
                      onOpened: onInteract,
                      onSelected: onSourceChanged,
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (hasSubtitles) ...[
                    Tooltip(
                      message: 'Phụ đề',
                      child: TvFocusable(
                        trackHover: false,
                        borderRadius: BorderRadius.circular(8),
                        onTap: onToggleSubtitles,
                        showFocusRing: false,
                        builder: (context, isFocused, isHovered) =>
                            _PlayerPillButton(
                          icon: Icons.subtitles_outlined,
                          highlighted: isSubtitlesOpen || isSubtitleActive,
                          focused: isFocused,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (hasAiDub) ...[
                    Tooltip(
                      message: 'Lồng tiếng AI',
                      child: TvFocusable(
                        trackHover: false,
                        borderRadius: BorderRadius.circular(8),
                        onTap: onToggleAiDub,
                        showFocusRing: false,
                        builder: (context, isFocused, isHovered) =>
                            _PlayerPillButton(
                          icon: Icons.record_voice_over_outlined,
                          highlighted: isAiDubOpen || isAiDubActive,
                          focused: isFocused,
                          showWarningDot: isAiDubError,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Tooltip(
                    message: 'Cài đặt phát',
                    child: TvFocusable(
                      trackHover: false,
                      borderRadius: BorderRadius.circular(8),
                      onTap: onToggleSettings,
                      showFocusRing: false,
                      builder: (context, isFocused, isHovered) =>
                          _PlayerPillButton(
                        icon: Icons.settings_rounded,
                        highlighted: isSettingsOpen,
                        focused: isFocused,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: isFullscreen ? 'Thu nhỏ' : 'Toàn màn hình',
                    onPressed: onToggleFullscreen,
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      isFullscreen
                          ? Icons.fullscreen_exit_rounded
                          : Icons.fullscreen_rounded,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ExternalSubtitleImportDialog extends StatefulWidget {
  const _ExternalSubtitleImportDialog({
    required this.viewModel,
    required this.autoEnableDub,
  });

  final WatchViewModel viewModel;
  final bool autoEnableDub;

  @override
  State<_ExternalSubtitleImportDialog> createState() =>
      _ExternalSubtitleImportDialogState();
}

class _ExternalSubtitleImportDialogState
    extends State<_ExternalSubtitleImportDialog> {
  final _pathController = TextEditingController();
  final _contentController = TextEditingController();
  final _labelController = TextEditingController(text: 'Vietsub ngoài');
  bool _translateToVi = true;
  bool _isSubmitting = false;
  bool _isPickingFile = false;
  String? _pickedFileName;
  String? _validationError;

  @override
  void dispose() {
    _pathController.dispose();
    _contentController.dispose();
    _labelController.dispose();
    super.dispose();
  }

  Future<void> _pickLocalSubtitleFile() async {
    if (_isSubmitting || _isPickingFile) return;
    setState(() {
      _isPickingFile = true;
      _validationError = null;
    });
    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'Phụ đề',
            extensions: ['srt', 'vtt', 'ass'],
          ),
        ],
      );
      if (file == null || !mounted) {
        if (mounted) {
          setState(() => _isPickingFile = false);
        }
        return;
      }
      final bytes = await file.readAsBytes();
      final decoded = utf8.decode(bytes, allowMalformed: true).trim();
      if (!mounted) return;
      if (decoded.isEmpty) {
        setState(() {
          _isPickingFile = false;
          _validationError = 'Tệp phụ đề được chọn không có nội dung.';
        });
        return;
      }
      final baseName = file.name.replaceFirst(RegExp(r'\.[^.]+$'), '').trim();
      setState(() {
        _isPickingFile = false;
        _pickedFileName = file.name;
        _contentController.text = decoded;
        if (file.path.trim().isNotEmpty) {
          _pathController.text = file.path.trim();
        }
        if (baseName.isNotEmpty &&
            (_labelController.text.trim().isEmpty ||
                _labelController.text.trim() == 'Vietsub ngoài')) {
          _labelController.text = baseName;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isPickingFile = false;
        _validationError = formatUserError(e);
      });
    }
  }

  Future<void> _submit() async {
    final rawPath = _pathController.text.trim();
    final rawContent = _contentController.text.trim();
    if (rawPath.isEmpty && rawContent.isEmpty) {
      setState(() {
        _validationError = 'Vui lòng nhập liên kết hoặc dán nội dung phụ đề.';
      });
      return;
    }

    setState(() {
      _isSubmitting = true;
      _validationError = null;
    });

    try {
      final isHttp =
          rawPath.startsWith('http://') || rawPath.startsWith('https://');
      final isContentUri = rawPath.startsWith('content://');
      if (rawContent.isNotEmpty) {
        await widget.viewModel.importAndTranslateVietsub(
          content: rawContent,
          label: _labelController.text.trim(),
          translateToVi: _translateToVi,
        );
      } else if (isHttp) {
        await widget.viewModel.importAndTranslateVietsub(
          url: rawPath,
          label: _labelController.text.trim(),
          translateToVi: _translateToVi,
        );
      } else if (!isContentUri) {
        final fileText = await PlatformInfo.readLocalFileText(rawPath);
        if (fileText != null && fileText.trim().isNotEmpty) {
          await widget.viewModel.importAndTranslateVietsub(
            content: fileText,
            label: _labelController.text.trim(),
            translateToVi: _translateToVi,
          );
        } else if (!_translateToVi &&
            PlatformInfo.localFileExistsSync(rawPath)) {
          await widget.viewModel.loadExternalSubtitle(
            pathOrUrl: rawPath,
            label: _labelController.text,
          );
        } else {
          throw StateError(
            PlatformInfo.isWeb
                ? 'Trình duyệt Web chỉ hỗ trợ phụ đề dạng liên kết (https://...) hoặc dán nội dung.'
                : 'Không thể đọc tệp phụ đề trên thiết bị.',
          );
        }
      } else {
        if (_translateToVi) {
          throw StateError(
            'Không hỗ trợ dịch trực tiếp liên kết content://. Vui lòng chọn tệp hoặc dán nội dung.',
          );
        }
        await widget.viewModel.loadExternalSubtitle(
          pathOrUrl: rawPath,
          label: _labelController.text,
        );
      }
      if (widget.autoEnableDub) {
        await widget.viewModel.toggleAiDubbing(true);
      }
      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _validationError = formatUserError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Nạp & dịch phụ đề Vietsub'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: (_isSubmitting || _isPickingFile)
                        ? null
                        : _pickLocalSubtitleFile,
                    icon: const Icon(Icons.folder_open_outlined, size: 18),
                    label: Text(
                      _isPickingFile ? 'Đang mở...' : 'Chọn file từ máy',
                    ),
                  ),
                  if (_pickedFileName != null) ...[
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _pickedFileName!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _pathController,
                decoration: const InputDecoration(
                  labelText: 'Liên kết tệp phụ đề (.srt / .vtt)',
                  hintText: 'https://... (hoặc bỏ trống nếu chọn tệp / dán bên dưới)',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _contentController,
                minLines: 3,
                maxLines: 5,
                decoration: const InputDecoration(
                  labelText: 'Hoặc dán nội dung phụ đề (.srt / .vtt)',
                  hintText: '1\n00:00:01,000 --> 00:00:04,000\nHello world',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _labelController,
                decoration: const InputDecoration(
                  labelText: 'Tên hiển thị',
                ),
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _translateToVi,
                onChanged: _isSubmitting
                    ? null
                    : (val) => setState(() {
                          _translateToVi = val ?? true;
                        }),
                title: const Text('Tự động dịch sang tiếng Việt'),
                controlAffinity: ListTileControlAffinity.leading,
              ),
              if (_validationError != null) ...[
                const SizedBox(height: 8),
                Text(
                  _validationError!,
                  style: const TextStyle(
                    color: Colors.redAccent,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSubmitting ? null : () => Navigator.of(context).pop(),
          child: const Text('Hủy'),
        ),
        FilledButton(
          onPressed: _isSubmitting ? null : _submit,
          child: Text(_isSubmitting ? 'Đang xử lý...' : 'Nạp phụ đề'),
        ),
      ],
    );
  }
}

class _DualSubtitleOverlay extends StatelessWidget {
  const _DualSubtitleOverlay({
    required this.secondaryTextListenable,
    required this.style,
  });

  final ValueListenable<String?> secondaryTextListenable;
  final SubtitleStyleConfig style;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ValueListenableBuilder<String?>(
        valueListenable: secondaryTextListenable,
        builder: (context, text, _) {
          if (text == null || text.trim().isEmpty) {
            return const SizedBox.shrink();
          }
          final primaryFontSize = style.fontSize.clamp(12.0, 48.0);
          final secondaryFontSize = (primaryFontSize * 0.82).clamp(11.0, 28.0);
          final bottomPadding = 24.0 +
              style.bottomOffset.clamp(0.0, 120.0) +
              (primaryFontSize * 2.2) +
              12.0;

          return Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: EdgeInsets.fromLTRB(28, 12, 28, bottomPadding),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.62),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  child: Text(
                    text,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      height: 1.32,
                      fontSize: secondaryFontSize,
                      fontWeight: FontWeight.w500,
                      color: const Color(0xFFF3F4F6),
                      shadows: const [
                        Shadow(
                          color: Color(0xCC000000),
                          offset: Offset(0, 1),
                          blurRadius: 3,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _PlaybackStatsOverlayCard extends StatelessWidget {
  const _PlaybackStatsOverlayCard({
    required this.statsListenable,
    required this.onClose,
  });

  final ValueListenable<PlaybackStats?> statsListenable;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ValueListenableBuilder<PlaybackStats?>(
        valueListenable: statsListenable,
        builder: (context, stats, _) {
          final current = stats ?? const PlaybackStats();
          return Container(
            width: 244,
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.76),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.white12),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Thông số phát',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.primary,
                        ),
                      ),
                    ),
                    InkWell(
                      onTap: onClose,
                      borderRadius: BorderRadius.circular(12),
                      child: const Padding(
                        padding: EdgeInsets.all(2),
                        child: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                _StatInfoRow(label: 'Độ phân giải', value: current.resolutionLabel),
                _StatInfoRow(label: 'Mã hóa', value: current.codecLabel),
                _StatInfoRow(label: 'Tốc độ bit', value: current.bitrateLabel),
                _StatInfoRow(label: 'Khung hình', value: current.fpsLabel),
                _StatInfoRow(label: 'Bộ đệm', value: current.bufferedAheadLabel),
                _StatInfoRow(
                  label: 'Khung bị bỏ',
                  value: '${current.droppedFrames}',
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _StatInfoRow extends StatelessWidget {
  const _StatInfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 11.5,
              color: AppTheme.textSecondary,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: AppTheme.textPrimary,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _WatchPartyFloatingReactionsOverlay extends StatelessWidget {
  const _WatchPartyFloatingReactionsOverlay({
    required this.reactionsListenable,
  });

  final ValueListenable<List<WatchPartyReaction>> reactionsListenable;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ValueListenableBuilder<List<WatchPartyReaction>>(
        valueListenable: reactionsListenable,
        builder: (context, reactions, _) {
          if (reactions.isEmpty) return const SizedBox.shrink();
          return LayoutBuilder(
            builder: (context, constraints) {
              return Stack(
                fit: StackFit.expand,
                children: [
                  for (final reaction in reactions)
                    _FloatingReactionBubble(
                      key: ValueKey(reaction.id),
                      reaction: reaction,
                      maxHeight: constraints.maxHeight,
                    ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _FloatingReactionBubble extends StatelessWidget {
  const _FloatingReactionBubble({
    super.key,
    required this.reaction,
    required this.maxHeight,
  });

  final WatchPartyReaction reaction;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final lane = (reaction.id.hashCode.abs() % 5);
    final rightOffset = 20.0 + lane * 28.0;
    final riseDistance = math.min(220.0, math.max(100.0, maxHeight * 0.45));

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0.0, end: 1.0),
      duration: AppMotion.isReduced(context)
          ? const Duration(milliseconds: 200)
          : const Duration(milliseconds: 2200),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) {
        final opacity = t < 0.15
            ? (t / 0.15)
            : (t > 0.72 ? (1.0 - (t - 0.72) / 0.28).clamp(0.0, 1.0) : 1.0);
        final scale = t < 0.2 ? (0.7 + (t / 0.2) * 0.35) : 1.05 - (t * 0.1);
        return Positioned(
          right: rightOffset,
          bottom: 108.0 + (riseDistance * t),
          child: Opacity(
            opacity: opacity,
            child: Transform.scale(scale: scale, child: child),
          ),
        );
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.56),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: Colors.white12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(reaction.emoji, style: const TextStyle(fontSize: 20)),
            if (reaction.displayName.isNotEmpty) ...[
              const SizedBox(width: 5),
              Text(
                reaction.displayName,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textPrimary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _WatchPartyQuickReactionBar extends StatelessWidget {
  const _WatchPartyQuickReactionBar({required this.onSendReaction});

  final ValueChanged<String> onSendReaction;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.68),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final emoji in const ['🔥', '😂', '😮', '❤️', '👏', '😢'])
              InkWell(
                onTap: () => onSendReaction(emoji),
                borderRadius: BorderRadius.circular(999),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  child: Text(emoji, style: const TextStyle(fontSize: 18)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TranscriptSearchDialog extends StatefulWidget {
  const _TranscriptSearchDialog({required this.viewModel});

  final WatchViewModel viewModel;

  @override
  State<_TranscriptSearchDialog> createState() =>
      _TranscriptSearchDialogState();
}

class _TranscriptSearchDialogState extends State<_TranscriptSearchDialog> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.viewModel,
      builder: (context, _) {
        final cues = widget.viewModel.searchPrimarySubtitleCues(_query);
        final isLoading = widget.viewModel.isLoadingPrimarySubtitleCues;

        return AlertDialog(
          title: const Text('Tìm lời thoại'),
          content: SizedBox(
            width: 460,
            height: 400,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _searchController,
                  autofocus: true,
                  onChanged: (value) => setState(() => _query = value),
                  decoration: InputDecoration(
                    hintText: 'Nhập từ khóa lời thoại...',
                    prefixIcon: const Icon(Icons.search_rounded, size: 18),
                    suffixIcon: _query.isNotEmpty
                        ? IconButton(
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _query = '');
                            },
                            icon: const Icon(Icons.close_rounded, size: 18),
                          )
                        : null,
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: isLoading && cues.isEmpty
                      ? const Center(child: CircularProgressIndicator())
                      : cues.isEmpty
                          ? const Center(
                              child: Text(
                                'Không tìm thấy câu thoại phù hợp.',
                                style: TextStyle(color: AppTheme.textSecondary),
                              ),
                            )
                          : ListView.separated(
                              itemCount: cues.length,
                              separatorBuilder: (_, _) =>
                                  const Divider(height: 1, color: Colors.white12),
                              itemBuilder: (context, index) {
                                final cue = cues[index];
                                return ListTile(
                                  dense: true,
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  leading: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppTheme.navIndicator,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      formatDurationShort(
                                        cue.startSeconds.round(),
                                      ),
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: AppTheme.primary,
                                        fontFeatures: [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ),
                                  title: Text(
                                    cue.text,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                  onTap: () {
                                    Navigator.of(context).pop();
                                    unawaited(
                                      widget.viewModel.jumpToSubtitleCue(cue),
                                    );
                                  },
                                );
                              },
                            ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Đóng'),
            ),
          ],
        );
      },
    );
  }
}

class _StoryBibleDialog extends StatefulWidget {
  const _StoryBibleDialog({required this.viewModel});

  final WatchViewModel viewModel;

  @override
  State<_StoryBibleDialog> createState() => _StoryBibleDialogState();
}

class _StoryBibleDialogState extends State<_StoryBibleDialog> {
  final TextEditingController _sourceController = TextEditingController();
  final TextEditingController _targetController = TextEditingController();
  final TextEditingController _noteController = TextEditingController();
  List<StoryBibleEntry> _entries = [];
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadInitial();
  }

  Future<void> _loadInitial() async {
    final loaded = await widget.viewModel.loadStoryBible();
    if (!mounted) return;
    setState(() {
      _entries = List<StoryBibleEntry>.from(loaded);
      _loading = false;
      _error = widget.viewModel.storyBibleError;
    });
  }

  @override
  void dispose() {
    _sourceController.dispose();
    _targetController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  void _addEntry() {
    final source = _sourceController.text.trim();
    final target = _targetController.text.trim();
    final note = _noteController.text.trim();
    if (source.isEmpty || target.isEmpty) {
      setState(() => _error = 'Vui lòng nhập đầy đủ Tên gốc và Tên dịch.');
      return;
    }
    setState(() {
      _error = null;
      _entries.removeWhere(
        (e) => e.source.toLowerCase() == source.toLowerCase(),
      );
      _entries.add(StoryBibleEntry(source: source, target: target, note: note));
      _sourceController.clear();
      _targetController.clear();
      _noteController.clear();
    });
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final ok = await widget.viewModel.saveStoryBible(_entries);
    if (!mounted) return;
    setState(() {
      _saving = false;
      _error = ok ? null : widget.viewModel.storyBibleError;
    });
    if (ok) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Từ điển nhân vật'),
      content: SizedBox(
        width: 480,
        child: _loading
            ? const SizedBox(
                height: 160,
                child: Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _sourceController,
                            decoration: const InputDecoration(
                              labelText: 'Tên gốc',
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: _targetController,
                            decoration: const InputDecoration(
                              labelText: 'Tên dịch',
                              isDense: true,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _noteController,
                            decoration: const InputDecoration(
                              labelText: 'Ghi chú (tùy chọn)',
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonalIcon(
                          onPressed: _saving ? null : _addEntry,
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('Thêm'),
                        ),
                      ],
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        _error!,
                        style: const TextStyle(
                          color: Colors.redAccent,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    if (_entries.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Text(
                          'Chưa có mục từ điển nào cho phim này.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: AppTheme.textSecondary),
                        ),
                      )
                    else
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 240),
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: _entries.length,
                          separatorBuilder: (_, _) =>
                              const Divider(height: 1, color: Colors.white12),
                          itemBuilder: (context, index) {
                            final entry = _entries[index];
                            return ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                '${entry.source} → ${entry.target}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                              subtitle: entry.note.isNotEmpty
                                  ? Text(
                                      entry.note,
                                      style: const TextStyle(fontSize: 12),
                                    )
                                  : null,
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    tooltip: 'Sửa',
                                    icon: const Icon(Icons.edit_outlined, size: 17),
                                    onPressed: _saving
                                        ? null
                                        : () {
                                            _sourceController.text = entry.source;
                                            _targetController.text = entry.target;
                                            _noteController.text = entry.note;
                                          },
                                  ),
                                  IconButton(
                                    tooltip: 'Xóa',
                                    icon: const Icon(
                                      Icons.delete_outline,
                                      size: 17,
                                      color: Colors.redAccent,
                                    ),
                                    onPressed: _saving
                                        ? null
                                        : () => setState(
                                              () => _entries.removeAt(index),
                                            ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Hủy'),
        ),
        FilledButton(
          onPressed: (_loading || _saving) ? null : _save,
          child: Text(_saving ? 'Đang lưu...' : 'Lưu từ điển'),
        ),
      ],
    );
  }
}

class _SkipMarkersDialog extends StatefulWidget {
  const _SkipMarkersDialog({required this.viewModel});

  final WatchViewModel viewModel;

  @override
  State<_SkipMarkersDialog> createState() => _SkipMarkersDialogState();
}

class _SkipMarkersDialogState extends State<_SkipMarkersDialog> {
  late final TextEditingController _introStartController;
  late final TextEditingController _introEndController;
  late final TextEditingController _outroStartController;
  bool _applyToSeries = false;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final existing = widget.viewModel.activeSession?.skipMarkers;
    final currentSec = widget.viewModel.playerSnapshot.position.inSeconds;
    _introStartController = TextEditingController(
      text: existing?.introStartSeconds != null
          ? '${existing!.introStartSeconds}'
          : '$currentSec',
    );
    _introEndController = TextEditingController(
      text: existing?.introEndSeconds != null
          ? '${existing!.introEndSeconds}'
          : '',
    );
    _outroStartController = TextEditingController(
      text: existing?.outroStartSeconds != null
          ? '${existing!.outroStartSeconds}'
          : '',
    );
  }

  @override
  void dispose() {
    _introStartController.dispose();
    _introEndController.dispose();
    _outroStartController.dispose();
    super.dispose();
  }

  int? _parseOptionalSeconds(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.contains(':')) {
      final parts = trimmed.split(':').map((e) => int.tryParse(e.trim())).toList();
      if (parts.any((e) => e == null)) return null;
      if (parts.length == 2) return parts[0]! * 60 + parts[1]!;
      if (parts.length == 3) return parts[0]! * 3600 + parts[1]! * 60 + parts[2]!;
      return null;
    }
    return int.tryParse(trimmed);
  }

  void _fillCurrentTime(TextEditingController controller) {
    final sec = widget.viewModel.playerSnapshot.position.inSeconds;
    setState(() => controller.text = '$sec');
  }

  Future<void> _submit() async {
    final rawIntroStart = _introStartController.text.trim();
    final rawIntroEnd = _introEndController.text.trim();
    final rawOutroStart = _outroStartController.text.trim();

    final introStart = _parseOptionalSeconds(rawIntroStart);
    final introEnd = _parseOptionalSeconds(rawIntroEnd);
    final outroStart = _parseOptionalSeconds(rawOutroStart);

    if ((rawIntroStart.isNotEmpty && introStart == null) ||
        (rawIntroEnd.isNotEmpty && introEnd == null) ||
        (rawOutroStart.isNotEmpty && outroStart == null)) {
      setState(() => _error = 'Vui lòng nhập thời điểm hợp lệ (giây hoặc mm:ss).');
      return;
    }

    final hasIntro = introStart != null || introEnd != null;
    if (hasIntro && (introStart == null || introEnd == null)) {
      setState(
        () => _error = 'Cần nhập đủ cả mốc bắt đầu và kết thúc Intro.',
      );
      return;
    }
    if (introStart != null && introEnd != null && introEnd <= introStart + 5) {
      setState(
        () => _error = 'Mốc kết thúc Intro phải lớn hơn bắt đầu ít nhất 6 giây.',
      );
      return;
    }
    if (!hasIntro && outroStart == null) {
      setState(() => _error = 'Vui lòng nhập ít nhất mốc Intro hoặc Outro.');
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.viewModel.submitSkipMarkers(
        introStartSeconds: introStart,
        introEndSeconds: introEnd,
        outroStartSeconds: outroStart,
        applyToSeries: _applyToSeries,
      );
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = formatUserError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Đánh dấu mốc Intro / Outro'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _introStartController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Bắt đầu Intro (giây)',
                        isDense: true,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Lấy thời điểm hiện tại',
                    onPressed: () => _fillCurrentTime(_introStartController),
                    icon: const Icon(Icons.my_location_rounded, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _introEndController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Kết thúc Intro (giây)',
                        isDense: true,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Lấy thời điểm hiện tại',
                    onPressed: () => _fillCurrentTime(_introEndController),
                    icon: const Icon(Icons.my_location_rounded, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _outroStartController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Bắt đầu Outro (giây, tùy chọn)',
                        isDense: true,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Lấy thời điểm hiện tại',
                    onPressed: () => _fillCurrentTime(_outroStartController),
                    icon: const Icon(Icons.my_location_rounded, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Áp dụng cho cả bộ phim'),
                value: _applyToSeries,
                onChanged: _submitting
                    ? null
                    : (val) => setState(() => _applyToSeries = val ?? false),
              ),
              if (_error != null) ...[
                const SizedBox(height: 6),
                Text(
                  _error!,
                  style: const TextStyle(color: Colors.redAccent, fontSize: 12.5),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('Hủy'),
        ),
        FilledButton(
          onPressed: _submitting ? null : _submit,
          child: Text(_submitting ? 'Đang lưu...' : 'Lưu mốc'),
        ),
      ],
    );
  }
}
