import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/presentation_geometry.dart';
import '../services/presentation_parser.dart';

/// Paints OOXML vector shapes, connectors, arrowheads, custom paths, and gradients.
class SlideShapePainter extends CustomPainter {
  const SlideShapePainter({
    required this.element,
  });

  final SlideShapeElement element;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final bounds = Offset.zero & size;

    if (element.customPaths != null && element.customPaths!.isNotEmpty) {
      final built = PresentationGeometry.buildCustomPaths(
        customPaths: element.customPaths!,
        width: size.width,
        height: size.height,
        flipH: element.flipH,
        flipV: element.flipV,
      );
      for (final (path, filled, stroked) in built) {
        if (filled) _drawFill(canvas, path, bounds);
        if (stroked) {
          _drawStroke(
            canvas,
            path,
            isOpen: !filled,
            drawEnds: !filled,
          );
        }
      }
      return;
    }

    final preset = element.presetGeometry ?? 'rect';
    final path = PresentationGeometry.buildPresetPath(
      preset: preset,
      width: size.width,
      height: size.height,
      adjustValues: element.adjustValues,
      flipH: element.flipH,
      flipV: element.flipV,
    );
    if (path == null) return;

    final isOpen = PresentationGeometry.isOpenStrokePreset(preset);
    if (!isOpen) {
      _drawFill(canvas, path, bounds);
    }
    _drawStroke(canvas, path, isOpen: isOpen, drawEnds: isOpen);
  }

  void _drawFill(Canvas canvas, Path path, Rect bounds) {
    if (element.fillGradient != null) {
      final paint = Paint()
        ..style = PaintingStyle.fill
        ..shader = element.fillGradient!.createShader(bounds);
      canvas.drawPath(path, paint);
    } else if (element.fillColor != null) {
      final paint = Paint()
        ..style = PaintingStyle.fill
        ..color = element.fillColor!;
      canvas.drawPath(path, paint);
    }
  }

  void _drawStroke(
    Canvas canvas,
    Path path, {
    required bool isOpen,
    required bool drawEnds,
  }) {
    final borderColor = element.borderColor;
    final borderWidth = element.borderWidth;
    if (borderColor == null || borderWidth <= 0) return;

    final strokeW = borderWidth.clamp(0.5, 12.0);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..color = borderColor
      ..strokeWidth = strokeW
      ..strokeCap = isOpen ? StrokeCap.round : StrokeCap.butt
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(path, paint);

    if (drawEnds && (element.headEnd != null || element.tailEnd != null)) {
      final metrics = path.computeMetrics().toList();
      if (metrics.isEmpty) return;
      if (element.headEnd != null) {
        final first = metrics.first;
        if (first.length > 0.1) {
          final t = first.getTangentForOffset(0.0);
          if (t != null) {
            _drawLineEnd(
              canvas: canvas,
              pos: t.position,
              tipDir: -t.vector,
              end: element.headEnd!,
              color: borderColor,
              strokeWidth: strokeW,
            );
          }
        }
      }
      if (element.tailEnd != null) {
        final last = metrics.last;
        if (last.length > 0.1) {
          final t = last.getTangentForOffset(last.length);
          if (t != null) {
            _drawLineEnd(
              canvas: canvas,
              pos: t.position,
              tipDir: t.vector,
              end: element.tailEnd!,
              color: borderColor,
              strokeWidth: strokeW,
            );
          }
        }
      }
    }
  }

  void _drawLineEnd({
    required Canvas canvas,
    required Offset pos,
    required Offset tipDir,
    required SlideLineEnd end,
    required Color color,
    required double strokeWidth,
  }) {
    final dirLen = tipDir.distance;
    if (dirLen <= 1e-5) return;
    final dir = tipDir / dirLen;
    final perp = Offset(-dir.dy, dir.dx);

    double mult(SlideLineEndSize s) => switch (s) {
          SlideLineEndSize.sm => 2.2,
          SlideLineEndSize.med => 3.2,
          SlideLineEndSize.lg => 4.6,
        };

    final base = math.max(strokeWidth, 1.5);
    final wHalf = base * mult(end.width) * 0.55;
    final len = base * mult(end.length);

    final fillPaint = Paint()
      ..style = PaintingStyle.fill
      ..color = color;

    switch (end.type) {
      case SlideLineEndType.none:
        break;
      case SlideLineEndType.oval:
        final rx = wHalf * 0.9;
        canvas.drawCircle(pos, rx, fillPaint);
      case SlideLineEndType.triangle:
        final tip = pos + dir * (len * 0.25);
        final back = pos - dir * (len * 0.75);
        final p = Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(back.dx + perp.dx * wHalf, back.dy + perp.dy * wHalf)
          ..lineTo(back.dx - perp.dx * wHalf, back.dy - perp.dy * wHalf)
          ..close();
        canvas.drawPath(p, fillPaint);
      case SlideLineEndType.stealth:
        final tip = pos + dir * (len * 0.25);
        final back = pos - dir * (len * 0.8);
        final notch = pos - dir * (len * 0.5);
        final p = Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(back.dx + perp.dx * wHalf, back.dy + perp.dy * wHalf)
          ..lineTo(notch.dx, notch.dy)
          ..lineTo(back.dx - perp.dx * wHalf, back.dy - perp.dy * wHalf)
          ..close();
        canvas.drawPath(p, fillPaint);
      case SlideLineEndType.diamond:
        final halfL = len * 0.5;
        final p = Path()
          ..moveTo(pos.dx + dir.dx * halfL, pos.dy + dir.dy * halfL)
          ..lineTo(pos.dx + perp.dx * wHalf, pos.dy + perp.dy * wHalf)
          ..lineTo(pos.dx - dir.dx * halfL, pos.dy - dir.dy * halfL)
          ..lineTo(pos.dx - perp.dx * wHalf, pos.dy - perp.dy * wHalf)
          ..close();
        canvas.drawPath(p, fillPaint);
      case SlideLineEndType.arrow:
        final tip = pos + dir * (len * 0.15);
        final back = pos - dir * (len * 0.75);
        final strokePaint = Paint()
          ..style = PaintingStyle.stroke
          ..color = color
          ..strokeWidth = strokeWidth
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round;
        final p = Path()
          ..moveTo(back.dx + perp.dx * wHalf, back.dy + perp.dy * wHalf)
          ..lineTo(tip.dx, tip.dy)
          ..lineTo(back.dx - perp.dx * wHalf, back.dy - perp.dy * wHalf);
        canvas.drawPath(p, strokePaint);
    }
  }

  @override
  bool shouldRepaint(covariant SlideShapePainter oldDelegate) {
    return oldDelegate.element != element;
  }
}

/// Clips a picture to an OOXML preset geometry (e.g. `diamond`, `ellipse`) or custom path.
class SlidePictureShapeClipper extends CustomClipper<Path> {
  const SlidePictureShapeClipper({
    this.presetGeometry,
    this.adjustValues = const {},
    this.customPaths,
    this.flipH = false,
    this.flipV = false,
  });

  final String? presetGeometry;
  final Map<String, double> adjustValues;
  final List<SlideCustomPath>? customPaths;
  final bool flipH;
  final bool flipV;

  @override
  Path getClip(Size size) {
    if (customPaths != null && customPaths!.isNotEmpty) {
      final built = PresentationGeometry.buildCustomPaths(
        customPaths: customPaths!,
        width: size.width,
        height: size.height,
        flipH: flipH,
        flipV: flipV,
      );
      final combined = Path();
      for (final (p, _, _) in built) {
        combined.addPath(p, Offset.zero);
      }
      return combined;
    }
    if (presetGeometry != null) {
      final p = PresentationGeometry.buildPresetPath(
        preset: presetGeometry!,
        width: size.width,
        height: size.height,
        adjustValues: adjustValues,
        flipH: flipH,
        flipV: flipV,
      );
      if (p != null) return p;
    }
    return Path()..addRect(Offset.zero & size);
  }

  @override
  bool shouldReclip(covariant SlidePictureShapeClipper oldClipper) {
    return oldClipper.presetGeometry != presetGeometry ||
        oldClipper.customPaths != customPaths ||
        oldClipper.flipH != flipH ||
        oldClipper.flipV != flipV;
  }
}

/// Paints the border around a clipped picture shape.
class SlidePictureBorderPainter extends CustomPainter {
  const SlidePictureBorderPainter({
    required this.borderColor,
    required this.borderWidth,
    this.presetGeometry,
    this.adjustValues = const {},
    this.customPaths,
    this.flipH = false,
    this.flipV = false,
  });

  final Color borderColor;
  final double borderWidth;
  final String? presetGeometry;
  final Map<String, double> adjustValues;
  final List<SlideCustomPath>? customPaths;
  final bool flipH;
  final bool flipV;

  @override
  void paint(Canvas canvas, Size size) {
    if (borderWidth <= 0 || size.width <= 0 || size.height <= 0) return;
    final path = SlidePictureShapeClipper(
      presetGeometry: presetGeometry,
      adjustValues: adjustValues,
      customPaths: customPaths,
      flipH: flipH,
      flipV: flipV,
    ).getClip(size);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..color = borderColor
      ..strokeWidth = borderWidth.clamp(0.5, 12.0)
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant SlidePictureBorderPainter oldDelegate) {
    return oldDelegate.borderColor != borderColor ||
        oldDelegate.borderWidth != borderWidth ||
        oldDelegate.presetGeometry != presetGeometry ||
        oldDelegate.customPaths != customPaths;
  }
}

/// Renders an image stretched to fill its target bounds while honoring OOXML `<a:srcRect>` crops.
Widget buildCroppedSlideImage({
  required Uint8List imageBytes,
  required double width,
  required double height,
  required int cacheWidth,
  required FilterQuality filterQuality,
  double cropLeft = 0.0,
  double cropTop = 0.0,
  double cropRight = 0.0,
  double cropBottom = 0.0,
}) {
  final hasCrop = cropLeft != 0.0 ||
      cropTop != 0.0 ||
      cropRight != 0.0 ||
      cropBottom != 0.0;

  if (!hasCrop) {
    return Image.memory(
      imageBytes,
      fit: BoxFit.fill,
      width: width,
      height: height,
      cacheWidth: cacheWidth,
      gaplessPlayback: true,
      filterQuality: filterQuality,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );
  }

  final visW = (1.0 - cropLeft - cropRight).clamp(0.02, 2.0);
  final visH = (1.0 - cropTop - cropBottom).clamp(0.02, 2.0);
  final fullW = width / visW;
  final fullH = height / visH;
  final dx = -cropLeft * fullW;
  final dy = -cropTop * fullH;
  final adjustedCacheW = (cacheWidth / visW).round().clamp(128, 2400);

  return ClipRect(
    child: SizedBox(
      width: width,
      height: height,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: dx,
            top: dy,
            width: fullW,
            height: fullH,
            child: Image.memory(
              imageBytes,
              fit: BoxFit.fill,
              cacheWidth: adjustedCacheW,
              gaplessPlayback: true,
              filterQuality: filterQuality,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
        ],
      ),
    ),
  );
}
