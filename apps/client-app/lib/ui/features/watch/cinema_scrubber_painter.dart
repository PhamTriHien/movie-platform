import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/material.dart';

import '../../../domain/models/playback_models.dart';
import '../../../player/app_player_engine.dart';

class ScrubberInteractionState {
  const ScrubberInteractionState({
    this.isHovering = false,
    this.isDragging = false,
    this.isFocused = false,
    this.hoverFraction,
    this.dragFraction,
    this.tvScrubFraction,
  });

  final bool isHovering;
  final bool isDragging;
  final bool isFocused;
  final double? hoverFraction;
  final double? dragFraction;
  final double? tvScrubFraction;

  bool get isExpanded =>
      isHovering || isDragging || isFocused || tvScrubFraction != null;

  ScrubberInteractionState copyWith({
    bool? isHovering,
    bool? isDragging,
    bool? isFocused,
    double? hoverFraction,
    bool clearHoverFraction = false,
    double? dragFraction,
    bool clearDragFraction = false,
    double? tvScrubFraction,
    bool clearTvScrubFraction = false,
  }) {
    return ScrubberInteractionState(
      isHovering: isHovering ?? this.isHovering,
      isDragging: isDragging ?? this.isDragging,
      isFocused: isFocused ?? this.isFocused,
      hoverFraction:
          clearHoverFraction ? null : (hoverFraction ?? this.hoverFraction),
      dragFraction:
          clearDragFraction ? null : (dragFraction ?? this.dragFraction),
      tvScrubFraction: clearTvScrubFraction
          ? null
          : (tvScrubFraction ?? this.tvScrubFraction),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ScrubberInteractionState &&
        other.isHovering == isHovering &&
        other.isDragging == isDragging &&
        other.isFocused == isFocused &&
        other.hoverFraction == hoverFraction &&
        other.dragFraction == dragFraction &&
        other.tvScrubFraction == tvScrubFraction;
  }

  @override
  int get hashCode => Object.hash(
        isHovering,
        isDragging,
        isFocused,
        hoverFraction,
        dragFraction,
        tvScrubFraction,
      );
}

class CinemaScrubberPainter extends CustomPainter {
  CinemaScrubberPainter({
    required this.playbackSnapshotListenable,
    required this.interactionListenable,
    Listenable? repaintListenable,
    this.skipMarkers,
    this.abLoopStart,
    this.abLoopEnd,
    this.moments = const <TimestampMoment>[],
    required this.primaryColor,
    this.bufferedColor = const Color(0x61FFFFFF),
    this.trackColor = const Color(0x33FFFFFF),
    this.recapMarkerColor = const Color(0xCC38BDF8),
    this.introMarkerColor = const Color(0xCCFBBF24),
    this.outroMarkerColor = const Color(0xCCA78BFA),
    this.abLoopColor = const Color(0xFF22C55E),
    this.momentPinColor = const Color(0xFFFBBF24),
  })  : _trackPaint = Paint()..color = trackColor,
        _bufferedPaint = Paint()..color = bufferedColor,
        _playedPaint = Paint()..color = primaryColor,
        _recapPaint = Paint()..color = recapMarkerColor,
        _introPaint = Paint()..color = introMarkerColor,
        _outroPaint = Paint()..color = outroMarkerColor,
        _abSpanPaint = Paint()..color = abLoopColor.withValues(alpha: 0.45),
        _abPinPaint = Paint()..color = abLoopColor,
        _momentPinPaint = Paint()..color = momentPinColor,
        _momentPinStrokePaint = Paint()
          ..color = const Color(0xCC000000)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.1,
        _hoverTickPaint = Paint()
          ..color = const Color(0xB8FFFFFF)
          ..strokeWidth = 1.6,
        _focusBorderPaint = Paint()
          ..color = primaryColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
        _thumbShadowPaint = Paint()
          ..color = const Color(0x88000000)
          ..maskFilter = _thumbShadowMaskFilter,
        super(
          repaint: repaintListenable ??
              Listenable.merge([
                playbackSnapshotListenable,
                interactionListenable,
              ]),
        );

  static const MaskFilter _thumbShadowMaskFilter =
      MaskFilter.blur(BlurStyle.normal, 3.0);

  final ValueListenable<PlayerSnapshot> playbackSnapshotListenable;
  final ValueListenable<ScrubberInteractionState> interactionListenable;
  final SkipMarkers? skipMarkers;
  final Duration? abLoopStart;
  final Duration? abLoopEnd;
  final List<TimestampMoment> moments;
  final Color primaryColor;
  final Color bufferedColor;
  final Color trackColor;
  final Color recapMarkerColor;
  final Color introMarkerColor;
  final Color outroMarkerColor;
  final Color abLoopColor;
  final Color momentPinColor;

  final Paint _trackPaint;
  final Paint _bufferedPaint;
  final Paint _playedPaint;
  final Paint _recapPaint;
  final Paint _introPaint;
  final Paint _outroPaint;
  final Paint _abSpanPaint;
  final Paint _abPinPaint;
  final Paint _momentPinPaint;
  final Paint _momentPinStrokePaint;
  final Paint _hoverTickPaint;
  final Paint _focusBorderPaint;
  final Paint _thumbShadowPaint;
  final Path _momentPinPath = Path();

  void _paintSegment(
    Canvas canvas, {
    required double trackTop,
    required double trackHeight,
    required double width,
    required double startFraction,
    required double endFraction,
    required Paint paint,
  }) {
    final s = startFraction.clamp(0.0, 1.0);
    final e = endFraction.clamp(0.0, 1.0);
    if (e <= s) return;
    final left = s * width;
    final segW = math.max(2.0, (e - s) * width);
    canvas.drawRect(
      Rect.fromLTWH(left, trackTop, segW, trackHeight),
      paint,
    );
  }

  void _paintLoopPin(
    Canvas canvas, {
    required double x,
    required double centerY,
    required double trackHeight,
  }) {
    final halfH = (trackHeight / 2.0) + 4.0;
    final rect = RRect.fromRectAndRadius(
      Rect.fromLTRB(x - 1.5, centerY - halfH, x + 1.5, centerY + halfH),
      const Radius.circular(1.5),
    );
    canvas.drawRRect(rect, _abPinPaint);
  }

  void _paintMomentPin(
    Canvas canvas, {
    required double x,
    required double centerY,
    required bool expanded,
  }) {
    final r = expanded ? 5.0 : 3.6;
    _momentPinPath
      ..reset()
      ..moveTo(x, centerY - r)
      ..lineTo(x + r, centerY)
      ..lineTo(x, centerY + r)
      ..lineTo(x - r, centerY)
      ..close();
    canvas.drawPath(_momentPinPath, _momentPinPaint);
    canvas.drawPath(_momentPinPath, _momentPinStrokePaint);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width;
    if (width <= 0) return;

    final snapshot = playbackSnapshotListenable.value;
    final interaction = interactionListenable.value;

    final totalMs = snapshot.duration.inMilliseconds;
    final currentFraction = totalMs > 0
        ? (snapshot.position.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;
    final bufferedFraction = totalMs > 0
        ? (snapshot.bufferedPosition.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;

    final double effectiveFraction;
    if (interaction.isDragging && interaction.dragFraction != null) {
      effectiveFraction = interaction.dragFraction!.clamp(0.0, 1.0);
    } else if (interaction.tvScrubFraction != null) {
      effectiveFraction = interaction.tvScrubFraction!.clamp(0.0, 1.0);
    } else {
      effectiveFraction = currentFraction;
    }

    final isExpanded = interaction.isExpanded;
    final trackHeight = isExpanded ? 7.0 : 3.5;
    final centerY = size.height / 2.0;
    final trackTop = centerY - (trackHeight / 2.0);
    final trackRadius = Radius.circular(trackHeight / 2.0);
    final trackRRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0.0, trackTop, width, trackHeight),
      trackRadius,
    );

    canvas.save();
    canvas.clipRRect(trackRRect);

    canvas.drawRect(Rect.fromLTWH(0.0, trackTop, width, trackHeight), _trackPaint);

    if (bufferedFraction > 0) {
      canvas.drawRect(
        Rect.fromLTWH(0.0, trackTop, bufferedFraction * width, trackHeight),
        _bufferedPaint,
      );
    }

    if (totalMs > 0 && skipMarkers != null) {
      final totalSec = totalMs / 1000.0;
      final markers = skipMarkers!;
      if (markers.hasRecap) {
        _paintSegment(
          canvas,
          trackTop: trackTop,
          trackHeight: trackHeight,
          width: width,
          startFraction: markers.recapStartSeconds! / totalSec,
          endFraction: markers.recapEndSeconds! / totalSec,
          paint: _recapPaint,
        );
      }
      if (markers.introEndSeconds != null) {
        final introStart = (markers.introStartSeconds ?? 0).toDouble();
        final introEnd = markers.introEndSeconds!.toDouble();
        if (introEnd > introStart) {
          _paintSegment(
            canvas,
            trackTop: trackTop,
            trackHeight: trackHeight,
            width: width,
            startFraction: introStart / totalSec,
            endFraction: introEnd / totalSec,
            paint: _introPaint,
          );
        }
      }
      if (markers.outroStartSeconds != null &&
          markers.outroStartSeconds! < totalSec) {
        _paintSegment(
          canvas,
          trackTop: trackTop,
          trackHeight: trackHeight,
          width: width,
          startFraction: markers.outroStartSeconds! / totalSec,
          endFraction: 1.0,
          paint: _outroPaint,
        );
      }
    }

    if (totalMs > 0 &&
        abLoopStart != null &&
        abLoopEnd != null &&
        abLoopEnd! > abLoopStart!) {
      _paintSegment(
        canvas,
        trackTop: trackTop,
        trackHeight: trackHeight,
        width: width,
        startFraction: abLoopStart!.inMilliseconds / totalMs,
        endFraction: abLoopEnd!.inMilliseconds / totalMs,
        paint: _abSpanPaint,
      );
    }

    if (effectiveFraction > 0) {
      canvas.drawRect(
        Rect.fromLTWH(0.0, trackTop, effectiveFraction * width, trackHeight),
        _playedPaint,
      );
    }

    canvas.restore();

    if (interaction.isFocused) {
      canvas.drawRRect(trackRRect, _focusBorderPaint);
    }

    if (totalMs > 0) {
      if (abLoopStart != null) {
        final pinX = (abLoopStart!.inMilliseconds / totalMs).clamp(0.0, 1.0) *
            width;
        _paintLoopPin(
          canvas,
          x: pinX.clamp(1.5, math.max(1.5, width - 1.5)),
          centerY: centerY,
          trackHeight: trackHeight,
        );
      }
      if (abLoopEnd != null) {
        final pinX =
            (abLoopEnd!.inMilliseconds / totalMs).clamp(0.0, 1.0) * width;
        _paintLoopPin(
          canvas,
          x: pinX.clamp(1.5, math.max(1.5, width - 1.5)),
          centerY: centerY,
          trackHeight: trackHeight,
        );
      }
      if (moments.isNotEmpty) {
        for (final moment in moments) {
          final frac = ((moment.positionSeconds * 1000) / totalMs).clamp(0.0, 1.0);
          final pinX = (frac * width).clamp(4.0, math.max(4.0, width - 4.0));
          _paintMomentPin(
            canvas,
            x: pinX.toDouble(),
            centerY: centerY,
            expanded: isExpanded,
          );
        }
      }
    }

    if (interaction.isHovering &&
        !interaction.isDragging &&
        interaction.hoverFraction != null &&
        totalMs > 0) {
      final hx = (interaction.hoverFraction!.clamp(0.0, 1.0) * width)
          .clamp(1.0, math.max(1.0, width - 1.0))
          .toDouble();
      canvas.drawLine(
        Offset(hx, trackTop - 2.0),
        Offset(hx, trackTop + trackHeight + 2.0),
        _hoverTickPaint,
      );
    }

    if (isExpanded && totalMs > 0) {
      const thumbRadius = 6.5;
      final thumbX = (effectiveFraction * width)
          .clamp(thumbRadius, math.max(thumbRadius, width - thumbRadius))
          .toDouble();
      final center = Offset(thumbX, centerY);
      canvas.drawCircle(center, thumbRadius + 0.5, _thumbShadowPaint);
      canvas.drawCircle(center, thumbRadius, _playedPaint);
    }
  }

  @override
  bool shouldRepaint(covariant CinemaScrubberPainter oldDelegate) {
    return oldDelegate.playbackSnapshotListenable !=
            playbackSnapshotListenable ||
        oldDelegate.interactionListenable != interactionListenable ||
        oldDelegate.skipMarkers != skipMarkers ||
        oldDelegate.abLoopStart != abLoopStart ||
        oldDelegate.abLoopEnd != abLoopEnd ||
        !listEquals(oldDelegate.moments, moments) ||
        oldDelegate.momentPinColor != momentPinColor ||
        oldDelegate.primaryColor != primaryColor ||
        oldDelegate.bufferedColor != bufferedColor ||
        oldDelegate.trackColor != trackColor;
  }
}
