import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/models/title_models.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'fade_in_network_image.dart';
import 'proxied_image_url.dart';

class HoverPreviewController with WidgetsBindingObserver {
  HoverPreviewController._();

  static final HoverPreviewController instance = HoverPreviewController._();

  static const Duration _dismissGraceDelay = Duration(milliseconds: 140);
  static const double _viewportMargin = 12.0;
  static const double _estimatedHeight = 396.0;

  OverlayEntry? _activeEntry;
  Object? _activeOwner;
  Timer? _dismissTimer;
  final List<ScrollPosition> _scrollPositions = <ScrollPosition>[];
  Animation<double>? _routeAnimation;
  Animation<double>? _routeSecondaryAnimation;
  bool _observingEvents = false;
  bool _pointerOnCard = false;
  bool _pointerOnPopover = false;

  bool isActiveFor(Object owner) =>
      _activeEntry != null && identical(_activeOwner, owner);

  void show({
    required Object owner,
    required BuildContext anchorContext,
    required TitleSummary title,
    required VoidCallback onOpenDetail,
    required VoidCallback onWatchNow,
  }) {
    if (!anchorContext.mounted || !TickerMode.valuesOf(anchorContext).enabled) return;
    final route = ModalRoute.of(anchorContext);
    if (route != null && !route.isCurrent) return;
    final overlay = Overlay.maybeOf(anchorContext, rootOverlay: true);
    if (overlay == null) return;
    final renderObject = anchorContext.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize || !renderObject.attached) {
      return;
    }

    final viewport = MediaQuery.sizeOf(anchorContext);
    if (viewport.width < 280 || viewport.height < 260) return;

    dismiss();

    final origin = renderObject.localToGlobal(Offset.zero);
    final anchorRect = origin & renderObject.size;
    final popoverWidth = math.min(304.0, viewport.width - (_viewportMargin * 2));
    final maxLeft =
        math.max(_viewportMargin, viewport.width - popoverWidth - _viewportMargin);
    final centeredLeft = anchorRect.center.dx - (popoverWidth / 2);
    final left = centeredLeft.clamp(_viewportMargin, maxLeft).toDouble();

    final maxPopoverHeight =
        math.max(120.0, viewport.height - (_viewportMargin * 2));
    final effectiveHeight = math.min(_estimatedHeight, maxPopoverHeight);
    final maxTop = math.max(
      _viewportMargin,
      viewport.height - effectiveHeight - _viewportMargin,
    );
    final preferredTop = anchorRect.top - 12.0;
    final top = preferredTop.clamp(_viewportMargin, maxTop).toDouble();

    _activeOwner = owner;
    _pointerOnCard = true;
    _pointerOnPopover = false;

    anchorContext.visitAncestorElements((element) {
      if (element is StatefulElement && element.state is ScrollableState) {
        final pos = (element.state as ScrollableState).position;
        if (!_scrollPositions.contains(pos)) {
          _scrollPositions.add(pos);
          pos.addListener(_handleScrollChange);
        }
      }
      return true;
    });

    if (route != null) {
      _routeAnimation = route.animation;
      _routeSecondaryAnimation = route.secondaryAnimation;
      _routeAnimation?.addStatusListener(_handleRouteAnimationStatus);
      _routeSecondaryAnimation?.addListener(_handleRouteSecondaryProgress);
    }

    if (!_observingEvents) {
      WidgetsBinding.instance.addObserver(this);
      HardwareKeyboard.instance.addHandler(_handleKeyEvent);
      _observingEvents = true;
    }

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (overlayContext) {
        return Positioned(
          left: left,
          top: top,
          width: popoverWidth,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxPopoverHeight),
            child: HoverPreviewCard(
              title: title,
              onHoverChanged: (hovering) => setPopoverHovering(owner, hovering),
              onOpenDetail: () {
                dismiss(owner: owner);
                onOpenDetail();
              },
              onWatchNow: () {
                dismiss(owner: owner);
                onWatchNow();
              },
            ),
          ),
        );
      },
    );

    _activeEntry = entry;
    overlay.insert(entry);
  }

  void setCardHovering(Object owner, bool hovering) {
    if (!identical(_activeOwner, owner)) return;
    _pointerOnCard = hovering;
    _updateDismissSchedule();
  }

  void setPopoverHovering(Object owner, bool hovering) {
    if (!identical(_activeOwner, owner)) return;
    _pointerOnPopover = hovering;
    _updateDismissSchedule();
  }

  void _updateDismissSchedule() {
    if (_pointerOnCard || _pointerOnPopover) {
      _dismissTimer?.cancel();
      _dismissTimer = null;
      return;
    }
    _dismissTimer?.cancel();
    final owner = _activeOwner;
    _dismissTimer = Timer(_dismissGraceDelay, () {
      if (identical(_activeOwner, owner) &&
          !_pointerOnCard &&
          !_pointerOnPopover) {
        dismiss(owner: owner);
      }
    });
  }

  void _handleScrollChange() {
    dismiss();
  }

  void _handleRouteAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.reverse ||
        status == AnimationStatus.dismissed) {
      dismiss();
    }
  }

  void _handleRouteSecondaryProgress() {
    final value = _routeSecondaryAnimation?.value ?? 0.0;
    if (value > 0.0) {
      dismiss();
    }
  }

  @override
  void didChangeMetrics() {
    dismiss();
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (_activeEntry == null) return false;
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      dismiss();
      return true;
    }
    return false;
  }

  void dismiss({Object? owner}) {
    if (owner != null && !identical(_activeOwner, owner)) return;
    _dismissTimer?.cancel();
    _dismissTimer = null;

    if (_observingEvents) {
      WidgetsBinding.instance.removeObserver(this);
      HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
      _observingEvents = false;
    }

    for (final pos in _scrollPositions) {
      pos.removeListener(_handleScrollChange);
    }
    _scrollPositions.clear();

    _routeAnimation?.removeStatusListener(_handleRouteAnimationStatus);
    _routeAnimation = null;

    _routeSecondaryAnimation?.removeListener(_handleRouteSecondaryProgress);
    _routeSecondaryAnimation = null;

    final entry = _activeEntry;
    _activeEntry = null;
    _activeOwner = null;
    _pointerOnCard = false;
    _pointerOnPopover = false;
    entry?.remove();
  }
}

class HoverPreviewCard extends StatefulWidget {
  const HoverPreviewCard({
    super.key,
    required this.title,
    required this.onHoverChanged,
    required this.onOpenDetail,
    required this.onWatchNow,
  });

  final TitleSummary title;
  final ValueChanged<bool> onHoverChanged;
  final VoidCallback onOpenDetail;
  final VoidCallback onWatchNow;

  @override
  State<HoverPreviewCard> createState() => _HoverPreviewCardState();
}

class _HoverPreviewCardState extends State<HoverPreviewCard>
    with SingleTickerProviderStateMixin {
  static const Curve _popoverCurve = Cubic(0.23, 1.0, 0.32, 1.0);
  static const Duration _popoverDuration = Duration(milliseconds: 160);
  static final RegExp _htmlTagPattern = RegExp(r'<[^>]*>');
  static final RegExp _whitespacePattern = RegExp(r'\s+');

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _popoverDuration,
  );
  late final Animation<double> _opacityAnimation = _controller.drive(
    CurveTween(curve: _popoverCurve),
  );
  late final Animation<double> _scaleAnimation = _controller.drive(
    Tween<double>(begin: 0.95, end: 1.0).chain(CurveTween(curve: _popoverCurve)),
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (AppMotion.isReduced(context)) {
      _controller.value = 1.0;
    } else {
      _controller.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String? _cleanSynopsis(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final stripped = raw
        .replaceAll(_htmlTagPattern, ' ')
        .replaceAll(_whitespacePattern, ' ')
        .trim();
    return stripped.isEmpty ? null : stripped;
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.title;
    final colors = AppThemeColors.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final reduced = AppMotion.isReduced(context);

    final rawArtwork = (title.backdropUrl != null &&
            title.backdropUrl!.trim().isNotEmpty)
        ? title.backdropUrl
        : title.posterUrl;
    final artworkUrl = resolveDisplayImageUrl(
      rawArtwork,
      maxWidth: kIsWeb ? 480 : null,
      maxHeight: kIsWeb ? 270 : null,
      fit: kIsWeb ? 'cover' : null,
    );

    final typeLabel = title.type == TitleType.series ? 'Phim bộ' : 'Phim lẻ';
    final quality = title.quality?.trim();
    final episodeCurrent = title.episodeCurrent?.trim();
    final period = title.formattedReleasePeriod;
    final duration = title.durationText?.trim();
    final country = title.countryName?.trim();
    final synopsis = _cleanSynopsis(title.synopsis);

    final metaParts = <String>[
      if (period != null && period.isNotEmpty) period,
      if (duration != null && duration.isNotEmpty && duration.length <= 24)
        duration,
      if (country != null && country.isNotEmpty) country,
    ];
    final genres = title.genres
        .map((g) => g.name.trim())
        .where((name) => name.isNotEmpty)
        .take(3)
        .toList(growable: false);

    final cardBody = MouseRegion(
      onEnter: (_) => widget.onHoverChanged(true),
      onExit: (_) => widget.onHoverChanged(false),
      child: Material(
        color: colors.surfaceElevated,
        elevation: 16,
        shadowColor: Colors.black.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: colorScheme.primary.withValues(alpha: 0.45),
            ),
          ),
          child: SingleChildScrollView(
            physics: const ClampingScrollPhysics(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onOpenDetail,
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (artworkUrl != null)
                        FadeInNetworkImage(
                          url: artworkUrl,
                          fit: BoxFit.cover,
                          cacheWidth: kIsWeb ? null : 480,
                          placeholderColor: colors.surface,
                          errorBuilder: (_, _, _) => ColoredBox(
                            color: colors.surface,
                            child: Center(
                              child: Icon(
                                Icons.movie_outlined,
                                size: 32,
                                color: textTheme.bodySmall?.color,
                              ),
                            ),
                          ),
                        )
                      else
                        ColoredBox(
                          color: colors.surface,
                          child: Center(
                            child: Icon(
                              Icons.movie_outlined,
                              size: 32,
                              color: textTheme.bodySmall?.color,
                            ),
                          ),
                        ),
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              stops: const [0.35, 1.0],
                              colors: [
                                Colors.transparent,
                                colors.surfaceElevated,
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (title.rating != null && title.rating! > 0)
                        Positioned(
                          top: 8,
                          left: 8,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.74),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: colorScheme.outline),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 3,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.star_rounded,
                                    size: 13,
                                    color: colorScheme.primary,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    title.rating!.toStringAsFixed(1),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: colorScheme.onSurface,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      Positioned(
                        top: 8,
                        right: 8,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (quality != null && quality.isNotEmpty) ...[
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  color: colorScheme.primary,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  child: Text(
                                    quality,
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      color: colorScheme.onPrimary,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 5),
                            ],
                            DecoratedBox(
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.74),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: colorScheme.outline),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                child: Text(
                                  typeLabel,
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                    color: colorScheme.onSurface,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (title.isUpcoming ||
                          (episodeCurrent != null && episodeCurrent.isNotEmpty))
                        Positioned(
                          left: 10,
                          bottom: 6,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (title.isUpcoming)
                                DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: colorScheme.primary,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    child: Text(
                                      'Sắp chiếu',
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        color: colorScheme.onPrimary,
                                      ),
                                    ),
                                  ),
                                ),
                              if (title.isUpcoming &&
                                  episodeCurrent != null &&
                                  episodeCurrent.isNotEmpty)
                                const SizedBox(width: 6),
                              if (episodeCurrent != null &&
                                  episodeCurrent.isNotEmpty)
                                DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.72),
                                    borderRadius: BorderRadius.circular(6),
                                    border:
                                        Border.all(color: colorScheme.outline),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    child: Text(
                                      episodeCurrent,
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w600,
                                        color: colorScheme.onSurface,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: widget.onOpenDetail,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: colorScheme.onSurface,
                              height: 1.25,
                            ),
                          ),
                          if (metaParts.isNotEmpty) ...[
                            const SizedBox(height: 3),
                            Text(
                              metaParts.join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.bodySmall,
                            ),
                          ],
                          if (genres.isNotEmpty) ...[
                            const SizedBox(height: 7),
                            Wrap(
                              spacing: 5,
                              runSpacing: 4,
                              children: [
                                for (final genre in genres)
                                  DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: colors.surface,
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: colorScheme.outline,
                                      ),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 2,
                                      ),
                                      child: Text(
                                        genre,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w500,
                                          color: colorScheme.onSurface
                                              .withValues(alpha: 0.85),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                          if (synopsis != null) ...[
                            const SizedBox(height: 7),
                            Text(
                              synopsis,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.bodySmall?.copyWith(height: 1.35),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: title.isUpcoming
                                ? widget.onOpenDetail
                                : widget.onWatchNow,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 36),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              textStyle: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            icon: Icon(
                              title.isUpcoming
                                  ? Icons.info_outline_rounded
                                  : Icons.play_arrow_rounded,
                              size: 18,
                            ),
                            label: Text(
                              title.isUpcoming ? 'Xem chi tiết' : 'Xem ngay',
                            ),
                          ),
                        ),
                        if (!title.isUpcoming) ...[
                          const SizedBox(width: 8),
                          Tooltip(
                            message: 'Chi tiết phim',
                            child: OutlinedButton(
                              onPressed: widget.onOpenDetail,
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(36, 36),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                              ),
                              child: const Icon(
                                Icons.info_outline_rounded,
                                size: 18,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          ),
        ),
      ),
    );

    if (reduced) {
      return cardBody;
    }

    return FadeTransition(
      opacity: _opacityAnimation,
      child: ScaleTransition(
        scale: _scaleAnimation,
        child: cardBody,
      ),
    );
  }
}
