import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../../domain/models/playback_models.dart';
import '../../core/app_theme.dart';

class TrickplaySpriteCache {
  TrickplaySpriteCache._();

  static final TrickplaySpriteCache instance = TrickplaySpriteCache._();
  static const int maxCachedSheets = 8;

  final LinkedHashMap<String, ImageInfo> _entries =
      LinkedHashMap<String, ImageInfo>();
  final Map<String, List<Completer<ImageInfo?>>> _inFlight =
      <String, List<Completer<ImageInfo?>>>{};

  ImageInfo? getSync(String sheetUrl) {
    final existing = _entries.remove(sheetUrl);
    if (existing == null) return null;
    _entries[sheetUrl] = existing;
    return existing.clone();
  }

  Future<ImageInfo?> load(
    String sheetUrl, {
    Map<String, String>? headers,
  }) {
    final cached = getSync(sheetUrl);
    if (cached != null) {
      return Future<ImageInfo?>.value(cached);
    }
    final completer = Completer<ImageInfo?>();
    final existingWaiters = _inFlight[sheetUrl];
    if (existingWaiters != null) {
      existingWaiters.add(completer);
      return completer.future;
    }

    final waiters = <Completer<ImageInfo?>>[completer];
    _inFlight[sheetUrl] = waiters;

    late final ImageStream stream;
    late final ImageStreamListener listener;
    var resolved = false;

    void finish(ImageInfo? sourceInfo) {
      if (resolved) return;
      resolved = true;
      stream.removeListener(listener);
      _inFlight.remove(sheetUrl);
      for (final waiter in waiters) {
        if (!waiter.isCompleted) {
          waiter.complete(sourceInfo?.clone());
        }
      }
    }

    listener = ImageStreamListener(
      (ImageInfo info, bool _) {
        final cachedClone = info.clone();
        final previous = _entries.remove(sheetUrl);
        previous?.dispose();
        _entries[sheetUrl] = cachedClone;
        while (_entries.length > maxCachedSheets) {
          final oldestKey = _entries.keys.first;
          final evicted = _entries.remove(oldestKey);
          evicted?.dispose();
        }
        finish(info);
      },
      onError: (_, _) {
        finish(null);
      },
    );

    try {
      final provider = NetworkImage(sheetUrl, headers: headers);
      stream = provider.resolve(ImageConfiguration.empty);
      stream.addListener(listener);
    } catch (_) {
      _inFlight.remove(sheetUrl);
      for (final waiter in waiters) {
        if (!waiter.isCompleted) {
          waiter.complete(null);
        }
      }
    }

    return completer.future;
  }

  void clear() {
    for (final info in _entries.values) {
      info.dispose();
    }
    _entries.clear();
  }
}

class _TrickplayTilePainter extends CustomPainter {
  const _TrickplayTilePainter({
    required this.image,
    required this.srcRect,
  });

  final ui.Image image;
  final Rect srcRect;

  static final Paint _tilePaint = Paint()
    ..filterQuality = FilterQuality.low
    ..isAntiAlias = true;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.drawImageRect(
      image,
      srcRect,
      Offset.zero & size,
      _tilePaint,
    );
  }

  @override
  bool shouldRepaint(covariant _TrickplayTilePainter oldDelegate) {
    return oldDelegate.image != image || oldDelegate.srcRect != srcRect;
  }
}

class TrickplayPreviewCard extends StatefulWidget {
  const TrickplayPreviewCard({
    super.key,
    required this.position,
    required this.duration,
    required this.cues,
    this.deltaLabel,
    this.imageHeaders,
    this.previewWidth = 176.0,
    this.highlighted = false,
  });

  final Duration position;
  final Duration duration;
  final List<TrickplayCue> cues;
  final String? deltaLabel;
  final Map<String, String>? imageHeaders;
  final double previewWidth;
  final bool highlighted;

  static double clampedLeft({
    required double fraction,
    required double trackWidth,
    required double cardWidth,
  }) {
    if (trackWidth <= cardWidth) return 0.0;
    final raw = fraction.clamp(0.0, 1.0) * trackWidth - (cardWidth / 2.0);
    return raw.clamp(0.0, math.max(0.0, trackWidth - cardWidth));
  }

  @override
  State<TrickplayPreviewCard> createState() => _TrickplayPreviewCardState();
}

class _TrickplayPreviewCardState extends State<TrickplayPreviewCard> {
  String? _requestedSheetUrl;
  String? _resolvedSheetUrl;
  ImageInfo? _resolvedInfo;

  TrickplayCue? get _activeCue {
    if (widget.cues.isEmpty) return null;
    final posSec = widget.position.inMilliseconds / 1000.0;
    return findTrickplayCueAt(widget.cues, posSec);
  }

  void _replaceResolvedInfo(ImageInfo? nextInfo, String? nextUrl) {
    final previous = _resolvedInfo;
    _resolvedInfo = nextInfo;
    _resolvedSheetUrl = nextUrl;
    previous?.dispose();
  }

  @override
  void initState() {
    super.initState();
    _syncCueImage();
  }

  @override
  void didUpdateWidget(covariant TrickplayPreviewCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.position != widget.position ||
        oldWidget.cues != widget.cues ||
        oldWidget.imageHeaders != widget.imageHeaders) {
      _syncCueImage();
    }
  }

  @override
  void dispose() {
    _requestedSheetUrl = null;
    _replaceResolvedInfo(null, null);
    super.dispose();
  }

  void _syncCueImage() {
    final cue = _activeCue;
    if (cue == null || cue.sheetUrl.isEmpty) {
      _requestedSheetUrl = null;
      _replaceResolvedInfo(null, null);
      return;
    }

    final url = cue.sheetUrl;
    if (_resolvedSheetUrl == url && _resolvedInfo != null) {
      _requestedSheetUrl = url;
      return;
    }

    final cached = TrickplaySpriteCache.instance.getSync(url);
    if (cached != null) {
      _requestedSheetUrl = url;
      _replaceResolvedInfo(cached, url);
      return;
    }

    if (_requestedSheetUrl == url) return;
    _requestedSheetUrl = url;
    _replaceResolvedInfo(null, null);
    unawaited(
      TrickplaySpriteCache.instance
          .load(url, headers: widget.imageHeaders)
          .then((info) {
        if (!mounted || _requestedSheetUrl != url || info == null) {
          info?.dispose();
          return;
        }
        setState(() {
          _replaceResolvedInfo(info, url);
        });
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final cue = _activeCue;
    final imageInfo = (cue != null && _resolvedSheetUrl == cue.sheetUrl)
        ? _resolvedInfo
        : null;

    final formattedTime = formatDurationShort(widget.position.inSeconds);
    final delta = widget.deltaLabel?.trim();
    final hasDelta = delta != null && delta.isNotEmpty;

    if (cue == null || imageInfo == null) {
      return ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 56),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: const Color(0xEA0B0D14),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: widget.highlighted
                  ? colors.primary
                  : Colors.white.withValues(alpha: 0.22),
              width: widget.highlighted ? 1.5 : 1.0,
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x70000000),
                blurRadius: 8,
                offset: Offset(0, 3),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (hasDelta) ...[
                Text(
                  delta,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: colors.primary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Text(
                formattedTime,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textPrimary,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      );
    }

    final img = imageInfo.image;
    final imgW = img.width.toDouble();
    final imgH = img.height.toDouble();
    final srcLeft =
        cue.x.toDouble().clamp(0.0, math.max(0.0, imgW - 1.0)).toDouble();
    final srcTop =
        cue.y.toDouble().clamp(0.0, math.max(0.0, imgH - 1.0)).toDouble();
    final srcW = cue.width
        .toDouble()
        .clamp(1.0, math.max(1.0, imgW - srcLeft))
        .toDouble();
    final srcH = cue.height
        .toDouble()
        .clamp(1.0, math.max(1.0, imgH - srcTop))
        .toDouble();
    final aspect = (srcW / srcH).clamp(1.2, 2.4);
    final previewWidth = widget.previewWidth;
    final previewHeight = previewWidth / aspect;

    return Container(
      width: previewWidth,
      height: previewHeight,
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: widget.highlighted
              ? colors.primary
              : Colors.white.withValues(alpha: 0.24),
          width: widget.highlighted ? 1.8 : 1.2,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x99000000),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8.8),
        child: Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(
              child: CustomPaint(
                painter: _TrickplayTilePainter(
                  image: img,
                  srcRect: Rect.fromLTWH(srcLeft, srcTop, srcW, srcH),
                ),
              ),
            ),
            const Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 36,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [
                      Color(0xD8000000),
                      Color(0x00000000),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 6,
              right: 6,
              bottom: 5,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (hasDelta) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        delta,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: colors.primary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                  ],
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      formattedTime,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textPrimary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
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
