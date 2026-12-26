part of 'watch_screen.dart';

class _CinemaScrubber extends StatefulWidget {
  const _CinemaScrubber({
    this.focusNode,
    required this.playbackSnapshotListenable,
    this.skipMarkers,
    this.abLoopStart,
    this.abLoopEnd,
    this.momentsListenable,
    required this.trickplayCuesListenable,
    this.trickplayImageHeaders,
    required this.isDesktop,
    required this.onSeek,
    required this.onInteract,
  });

  final FocusNode? focusNode;
  final ValueListenable<PlayerSnapshot> playbackSnapshotListenable;
  final SkipMarkers? skipMarkers;
  final Duration? abLoopStart;
  final Duration? abLoopEnd;
  final ValueListenable<List<TimestampMoment>>? momentsListenable;
  final ValueListenable<List<TrickplayCue>> trickplayCuesListenable;
  final Map<String, String>? trickplayImageHeaders;
  final bool isDesktop;
  final ValueChanged<Duration> onSeek;
  final VoidCallback onInteract;

  @override
  State<_CinemaScrubber> createState() => _CinemaScrubberState();
}

class _CinemaScrubberState extends State<_CinemaScrubber> {
  final ValueNotifier<ScrubberInteractionState> _interactionNotifier =
      ValueNotifier<ScrubberInteractionState>(const ScrubberInteractionState());
  late Listenable _painterRepaintListenable;
  late Listenable _previewListenable;
  Timer? _tvScrubCommitTimer;
  Duration? _tvScrubTarget;

  @override
  void initState() {
    super.initState();
    _rebuildMergedListenables();
  }

  @override
  void didUpdateWidget(covariant _CinemaScrubber oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playbackSnapshotListenable !=
            widget.playbackSnapshotListenable ||
        oldWidget.trickplayCuesListenable != widget.trickplayCuesListenable) {
      _rebuildMergedListenables();
    }
  }

  void _rebuildMergedListenables() {
    _painterRepaintListenable = Listenable.merge([
      widget.playbackSnapshotListenable,
      _interactionNotifier,
    ]);
    _previewListenable = Listenable.merge([
      widget.playbackSnapshotListenable,
      _interactionNotifier,
      widget.trickplayCuesListenable,
    ]);
  }

  @override
  void dispose() {
    _tvScrubCommitTimer?.cancel();
    _interactionNotifier.dispose();
    super.dispose();
  }

  double _fractionForDx(double dx, double width) {
    if (width <= 0) return 0.0;
    return (dx / width).clamp(0.0, 1.0);
  }

  void _seekFromFraction(double fraction) {
    final totalMs =
        widget.playbackSnapshotListenable.value.duration.inMilliseconds;
    if (totalMs <= 0) return;
    final targetMs = (totalMs * fraction.clamp(0.0, 1.0)).round();
    widget.onSeek(Duration(milliseconds: targetMs));
  }

  void _handleTapSeek(Offset localPosition, double width) {
    final totalMs =
        widget.playbackSnapshotListenable.value.duration.inMilliseconds;
    if (totalMs <= 0) return;
    widget.onInteract();
    final moments =
        widget.momentsListenable?.value ?? const <TimestampMoment>[];
    if (moments.isNotEmpty && width > 0) {
      TimestampMoment? nearest;
      var bestDx = 12.0;
      for (final moment in moments) {
        final pinX =
            ((moment.positionSeconds * 1000) / totalMs).clamp(0.0, 1.0) * width;
        final dist = (localPosition.dx - pinX).abs();
        if (dist <= bestDx) {
          bestDx = dist;
          nearest = moment;
        }
      }
      if (nearest != null) {
        widget.onSeek(Duration(seconds: nearest.positionSeconds));
        return;
      }
    }
    _seekFromFraction(_fractionForDx(localPosition.dx, width));
  }

  void _commitTvScrub() {
    _tvScrubCommitTimer?.cancel();
    _tvScrubCommitTimer = null;
    final target = _tvScrubTarget;
    _tvScrubTarget = null;
    _interactionNotifier.value =
        _interactionNotifier.value.copyWith(clearTvScrubFraction: true);
    if (target != null) {
      widget.onSeek(target);
    }
  }

  void _cancelTvScrub() {
    _tvScrubCommitTimer?.cancel();
    _tvScrubCommitTimer = null;
    _tvScrubTarget = null;
    if (_interactionNotifier.value.tvScrubFraction != null) {
      _interactionNotifier.value =
          _interactionNotifier.value.copyWith(clearTvScrubFraction: true);
    }
  }

  void _stepFocusedScrub(int deltaSeconds) {
    final snap = widget.playbackSnapshotListenable.value;
    final totalMs = snap.duration.inMilliseconds;
    if (totalMs <= 0) return;
    widget.onInteract();
    final baseMs = (_tvScrubTarget ?? snap.position).inMilliseconds;
    final targetMs = (baseMs + deltaSeconds * 1000).clamp(0, totalMs);
    if (PlatformInfo.isAndroidTv) {
      _tvScrubTarget = Duration(milliseconds: targetMs);
      _interactionNotifier.value = _interactionNotifier.value.copyWith(
        tvScrubFraction: targetMs / totalMs,
      );
      _tvScrubCommitTimer?.cancel();
      _tvScrubCommitTimer = Timer(
        const Duration(milliseconds: 350),
        _commitTvScrub,
      );
    } else {
      widget.onSeek(Duration(milliseconds: targetMs));
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft) {
      _stepFocusedScrub(-10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _stepFocusedScrub(10);
      return KeyEventResult.handled;
    }
    if (_tvScrubTarget != null) {
      if (key == LogicalKeyboardKey.select ||
          key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter) {
        _commitTvScrub();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.escape ||
          key == LogicalKeyboardKey.goBack) {
        _cancelTvScrub();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final primaryColor = AppThemeColors.of(context).primary;

    return Focus(
      focusNode: widget.focusNode,
      onFocusChange: (focused) {
        if (!focused && _tvScrubTarget != null) {
          _commitTvScrub();
        }
        _interactionNotifier.value =
            _interactionNotifier.value.copyWith(isFocused: focused);
        if (focused) {
          widget.onInteract();
        }
      },
      onKeyEvent: _handleKeyEvent,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;

          return MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) {
              _interactionNotifier.value =
                  _interactionNotifier.value.copyWith(isHovering: true);
            },
            onExit: (_) {
              _interactionNotifier.value = _interactionNotifier.value.copyWith(
                isHovering: false,
                clearHoverFraction: true,
              );
            },
            onHover: (event) {
              widget.onInteract();
              _interactionNotifier.value = _interactionNotifier.value.copyWith(
                isHovering: true,
                hoverFraction: _fractionForDx(event.localPosition.dx, width),
              );
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (details) =>
                  _handleTapSeek(details.localPosition, width),
              onHorizontalDragStart: (details) {
                if (widget.playbackSnapshotListenable.value.duration <=
                    Duration.zero) {
                  return;
                }
                widget.onInteract();
                _interactionNotifier.value =
                    _interactionNotifier.value.copyWith(
                  isDragging: true,
                  dragFraction: _fractionForDx(details.localPosition.dx, width),
                );
              },
              onHorizontalDragUpdate: (details) {
                if (!_interactionNotifier.value.isDragging) return;
                widget.onInteract();
                _interactionNotifier.value =
                    _interactionNotifier.value.copyWith(
                  dragFraction: _fractionForDx(details.localPosition.dx, width),
                );
              },
              onHorizontalDragEnd: (_) {
                final target = _interactionNotifier.value.dragFraction;
                _interactionNotifier.value =
                    _interactionNotifier.value.copyWith(
                  isDragging: false,
                  clearDragFraction: true,
                );
                if (target != null) {
                  _seekFromFraction(target);
                }
              },
              onHorizontalDragCancel: () {
                _interactionNotifier.value =
                    _interactionNotifier.value.copyWith(
                  isDragging: false,
                  clearDragFraction: true,
                );
              },
              child: SizedBox(
                height: 26,
                width: width,
                child: Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.centerLeft,
                  children: [
                    RepaintBoundary(
                      child: widget.momentsListenable != null
                          ? ValueListenableBuilder<List<TimestampMoment>>(
                              valueListenable: widget.momentsListenable!,
                              builder: (context, moments, _) => CustomPaint(
                                size: Size(width, 26),
                                painter: CinemaScrubberPainter(
                                  playbackSnapshotListenable:
                                      widget.playbackSnapshotListenable,
                                  interactionListenable: _interactionNotifier,
                                  repaintListenable: _painterRepaintListenable,
                                  skipMarkers: widget.skipMarkers,
                                  abLoopStart: widget.abLoopStart,
                                  abLoopEnd: widget.abLoopEnd,
                                  moments: moments,
                                  primaryColor: primaryColor,
                                ),
                              ),
                            )
                          : CustomPaint(
                              size: Size(width, 26),
                              painter: CinemaScrubberPainter(
                                playbackSnapshotListenable:
                                    widget.playbackSnapshotListenable,
                                interactionListenable: _interactionNotifier,
                                repaintListenable: _painterRepaintListenable,
                                skipMarkers: widget.skipMarkers,
                                abLoopStart: widget.abLoopStart,
                                abLoopEnd: widget.abLoopEnd,
                                primaryColor: primaryColor,
                              ),
                            ),
                    ),
                    _ScrubberTrickplayOverlay(
                      trackWidth: width,
                      isDesktop: widget.isDesktop,
                      interactionListenable: _interactionNotifier,
                      previewListenable: _previewListenable,
                      playbackSnapshotListenable:
                          widget.playbackSnapshotListenable,
                      trickplayCuesListenable: widget.trickplayCuesListenable,
                      trickplayImageHeaders: widget.trickplayImageHeaders,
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

class _ScrubberTrickplayOverlay extends StatelessWidget {
  const _ScrubberTrickplayOverlay({
    required this.trackWidth,
    required this.isDesktop,
    required this.interactionListenable,
    required this.previewListenable,
    required this.playbackSnapshotListenable,
    required this.trickplayCuesListenable,
    this.trickplayImageHeaders,
  });

  final double trackWidth;
  final bool isDesktop;
  final ValueListenable<ScrubberInteractionState> interactionListenable;
  final Listenable previewListenable;
  final ValueListenable<PlayerSnapshot> playbackSnapshotListenable;
  final ValueListenable<List<TrickplayCue>> trickplayCuesListenable;
  final Map<String, String>? trickplayImageHeaders;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ScrubberInteractionState>(
      valueListenable: interactionListenable,
      builder: (context, interaction, _) {
        if (!interaction.isExpanded) {
          return const SizedBox.shrink();
        }
        return ListenableBuilder(
          listenable: previewListenable,
          builder: (context, _) {
            final currentInteraction = interactionListenable.value;
            if (!currentInteraction.isExpanded) {
              return const SizedBox.shrink();
            }
            final snap = playbackSnapshotListenable.value;
            final totalMs = snap.duration.inMilliseconds;
            if (totalMs <= 0) return const SizedBox.shrink();
            final currentFraction =
                (snap.position.inMilliseconds / totalMs).clamp(0.0, 1.0);
            final previewFraction = currentInteraction.isDragging
                ? currentInteraction.dragFraction
                : (currentInteraction.tvScrubFraction ??
                    (currentInteraction.isFocused
                        ? currentFraction
                        : (isDesktop
                            ? currentInteraction.hoverFraction
                            : null)));
            if (previewFraction == null) {
              return const SizedBox.shrink();
            }
            final previewPos = Duration(
              milliseconds:
                  (totalMs * previewFraction.clamp(0.0, 1.0)).round(),
            );
            final cues = trickplayCuesListenable.value;
            final hasCue = findTrickplayCueAt(
                  cues,
                  previewPos.inMilliseconds / 1000.0,
                ) !=
                null;
            const thumbCardWidth = 176.0;
            final cardWidth = hasCue ? thumbCardWidth : 68.0;
            final left = TrickplayPreviewCard.clampedLeft(
              fraction: previewFraction,
              trackWidth: trackWidth,
              cardWidth: cardWidth,
            );
            return Positioned(
              left: left,
              bottom: 30,
              child: IgnorePointer(
                child: TrickplayPreviewCard(
                  position: previewPos,
                  duration: snap.duration,
                  cues: cues,
                  imageHeaders: trickplayImageHeaders,
                  previewWidth: thumbCardWidth,
                  highlighted: currentInteraction.isFocused ||
                      currentInteraction.tvScrubFraction != null,
                ),
              ),
            );
          },
        );
      },
    );
  }
}
