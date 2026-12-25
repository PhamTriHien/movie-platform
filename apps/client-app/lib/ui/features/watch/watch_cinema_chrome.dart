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
