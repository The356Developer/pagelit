import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:xml/xml.dart';

/// Supported OOXML line endpoint types (`<a:headEnd>` / `<a:tailEnd>`).
enum SlideLineEndType {
  none,
  triangle,
  stealth,
  diamond,
  oval,
  arrow,
}

/// Line endpoint size (`sm`, `med`, `lg`).
enum SlideLineEndSize {
  sm,
  med,
  lg,
}

/// Endpoint decoration for lines, connectors, and open curves.
class SlideLineEnd {
  const SlideLineEnd({
    required this.type,
    this.width = SlideLineEndSize.med,
    this.length = SlideLineEndSize.med,
  });

  final SlideLineEndType type;
  final SlideLineEndSize width;
  final SlideLineEndSize length;

  static SlideLineEnd? fromXml(XmlElement? elem) {
    if (elem == null) return null;
    final rawType = elem.getAttribute('type') ?? 'none';
    final type = switch (rawType) {
      'triangle' => SlideLineEndType.triangle,
      'stealth' => SlideLineEndType.stealth,
      'diamond' => SlideLineEndType.diamond,
      'oval' => SlideLineEndType.oval,
      'arrow' => SlideLineEndType.arrow,
      _ => SlideLineEndType.none,
    };
    if (type == SlideLineEndType.none) return null;
    return SlideLineEnd(
      type: type,
      width: _parseSize(elem.getAttribute('w')),
      length: _parseSize(elem.getAttribute('len')),
    );
  }

  static SlideLineEndSize _parseSize(String? raw) {
    return switch (raw) {
      'sm' => SlideLineEndSize.sm,
      'lg' => SlideLineEndSize.lg,
      _ => SlideLineEndSize.med,
    };
  }
}

/// Path command types in normalized `0.0..1.0` coordinates.
enum SlidePathOp {
  moveTo,
  lineTo,
  cubicTo,
  quadTo,
  arcTo,
  close,
}

/// A single drawing command inside a [SlideCustomPath] in normalized coordinates.
class SlidePathCommand {
  const SlidePathCommand({
    required this.op,
    this.x1 = 0.0,
    this.y1 = 0.0,
    this.x2 = 0.0,
    this.y2 = 0.0,
    this.x3 = 0.0,
    this.y3 = 0.0,
  });

  final SlidePathOp op;
  final double x1;
  final double y1;
  final double x2;
  final double y2;
  final double x3;
  final double y3;
}

/// A single subpath from OOXML `<a:custGeom><a:pathLst><a:path>`.
class SlideCustomPath {
  const SlideCustomPath({
    required this.commands,
    this.filled = true,
    this.stroked = true,
  });

  final List<SlidePathCommand> commands;
  final bool filled;
  final bool stroked;
}

/// Geometry utilities for OOXML `<a:prstGeom>` and `<a:custGeom>`.
class PresentationGeometry {
  const PresentationGeometry._();

  /// Returns true if the preset geometry is an open stroke path (never filled).
  static bool isOpenStrokePreset(String? preset) {
    return switch (preset) {
      'line' ||
      'lineInv' ||
      'straightConnector1' ||
      'bentConnector2' ||
      'bentConnector3' ||
      'bentConnector4' ||
      'bentConnector5' ||
      'curvedConnector2' ||
      'curvedConnector3' ||
      'curvedConnector4' ||
      'curvedConnector5' ||
      'arc' =>
        true,
      _ => false,
    };
  }

  /// Parses `<a:custGeom>` into normalized [SlideCustomPath] entries.
  static List<SlideCustomPath>? parseCustomGeometry(
    XmlElement spPr, {
    int fallbackWidthEmu = 100000,
    int fallbackHeightEmu = 100000,
  }) {
    final custGeom = _directChild(spPr, 'custGeom');
    if (custGeom == null) return null;

    final pathLst = _directChild(custGeom, 'pathLst');
    if (pathLst == null) return null;

    // Evaluate optional <a:avLst> and <a:gdLst> guides in case coordinates reference guide names.
    final guides = <String, double>{
      'l': 0.0,
      't': 0.0,
      'r': fallbackWidthEmu.toDouble(),
      'b': fallbackHeightEmu.toDouble(),
      'w': fallbackWidthEmu.toDouble(),
      'h': fallbackHeightEmu.toDouble(),
      'wd2': fallbackWidthEmu / 2.0,
      'hd2': fallbackHeightEmu / 2.0,
      'wd4': fallbackWidthEmu / 4.0,
      'hd4': fallbackHeightEmu / 4.0,
      'hc': fallbackWidthEmu / 2.0,
      'vc': fallbackHeightEmu / 2.0,
      'ss': math.min(fallbackWidthEmu, fallbackHeightEmu).toDouble(),
      'ls': math.max(fallbackWidthEmu, fallbackHeightEmu).toDouble(),
    };
    final avLst = _directChild(custGeom, 'avLst');
    if (avLst != null) {
      for (final gd in _directChildren(avLst, 'gd')) {
        _evalGuide(gd, guides);
      }
    }
    final gdLst = _directChild(custGeom, 'gdLst');
    if (gdLst != null) {
      for (final gd in _directChildren(gdLst, 'gd')) {
        _evalGuide(gd, guides);
      }
    }

    final result = <SlideCustomPath>[];
    for (final pathElem in _directChildren(pathLst, 'path')) {
      final pathW = (double.tryParse(pathElem.getAttribute('w') ?? '') ??
              fallbackWidthEmu.toDouble())
          .clamp(1.0, double.infinity);
      final pathH = (double.tryParse(pathElem.getAttribute('h') ?? '') ??
              fallbackHeightEmu.toDouble())
          .clamp(1.0, double.infinity);

      final fillAttr = pathElem.getAttribute('fill');
      final strokeAttr = pathElem.getAttribute('stroke');
      final filled = fillAttr != 'none';
      final stroked = strokeAttr != '0' && strokeAttr != 'false';

      final commands = <SlidePathCommand>[];
      for (final cmd in pathElem.children.whereType<XmlElement>()) {
        final local = cmd.name.local;
        switch (local) {
          case 'moveTo':
            final pt = _directChild(cmd, 'pt');
            if (pt != null) {
              commands.add(
                SlidePathCommand(
                  op: SlidePathOp.moveTo,
                  x1: _resolveCoord(pt.getAttribute('x'), guides) / pathW,
                  y1: _resolveCoord(pt.getAttribute('y'), guides) / pathH,
                ),
              );
            }
          case 'lnTo':
            final pt = _directChild(cmd, 'pt');
            if (pt != null) {
              commands.add(
                SlidePathCommand(
                  op: SlidePathOp.lineTo,
                  x1: _resolveCoord(pt.getAttribute('x'), guides) / pathW,
                  y1: _resolveCoord(pt.getAttribute('y'), guides) / pathH,
                ),
              );
            }
          case 'cubicBezTo':
            final pts = _directChildren(cmd, 'pt').toList();
            if (pts.length >= 3) {
              commands.add(
                SlidePathCommand(
                  op: SlidePathOp.cubicTo,
                  x1: _resolveCoord(pts[0].getAttribute('x'), guides) / pathW,
                  y1: _resolveCoord(pts[0].getAttribute('y'), guides) / pathH,
                  x2: _resolveCoord(pts[1].getAttribute('x'), guides) / pathW,
                  y2: _resolveCoord(pts[1].getAttribute('y'), guides) / pathH,
                  x3: _resolveCoord(pts[2].getAttribute('x'), guides) / pathW,
                  y3: _resolveCoord(pts[2].getAttribute('y'), guides) / pathH,
                ),
              );
            }
          case 'quadBezTo':
            final pts = _directChildren(cmd, 'pt').toList();
            if (pts.length >= 2) {
              commands.add(
                SlidePathCommand(
                  op: SlidePathOp.quadTo,
                  x1: _resolveCoord(pts[0].getAttribute('x'), guides) / pathW,
                  y1: _resolveCoord(pts[0].getAttribute('y'), guides) / pathH,
                  x2: _resolveCoord(pts[1].getAttribute('x'), guides) / pathW,
                  y2: _resolveCoord(pts[1].getAttribute('y'), guides) / pathH,
                ),
              );
            }
          case 'arcTo':
            final wR = _resolveCoord(cmd.getAttribute('wR'), guides) / pathW;
            final hR = _resolveCoord(cmd.getAttribute('hR'), guides) / pathH;
            final stAng =
                _resolveCoord(cmd.getAttribute('stAng'), guides) / 60000.0;
            final swAng =
                _resolveCoord(cmd.getAttribute('swAng'), guides) / 60000.0;
            if (wR > 0 && hR > 0) {
              commands.add(
                SlidePathCommand(
                  op: SlidePathOp.arcTo,
                  x1: wR,
                  y1: hR,
                  x2: stAng,
                  y2: swAng,
                ),
              );
            }
          case 'close':
            commands.add(const SlidePathCommand(op: SlidePathOp.close));
        }
      }

      if (commands.isNotEmpty) {
        result.add(
          SlideCustomPath(
            commands: commands,
            filled: filled,
            stroked: stroked,
          ),
        );
      }
    }

    return result.isEmpty ? null : result;
  }

  /// Builds a Flutter [Path] for a shape or picture clip in `[0..width] x [0..height]`.
  static Path? buildPresetPath({
    required String preset,
    required double width,
    required double height,
    Map<String, double> adjustValues = const {},
    bool flipH = false,
    bool flipV = false,
    bool centerZeroHeightLine = true,
  }) {
    final path = _buildRawPresetPath(
      preset: preset,
      width: width,
      height: height,
      adjustValues: adjustValues,
      centerZeroHeightLine: centerZeroHeightLine,
    );
    if (path == null) return null;
    if (!flipH && !flipV) return path;
    return _flipPath(path, width, height, flipH: flipH, flipV: flipV);
  }

  /// Materializes normalized [SlideCustomPath] commands into [Path]s in `[0..width] x [0..height]`.
  static List<(Path path, bool filled, bool stroked)> buildCustomPaths({
    required List<SlideCustomPath> customPaths,
    required double width,
    required double height,
    bool flipH = false,
    bool flipV = false,
  }) {
    final out = <(Path, bool, bool)>[];
    for (final cp in customPaths) {
      final path = Path();
      double curX = 0.0;
      double curY = 0.0;
      double startX = 0.0;
      double startY = 0.0;

      for (final cmd in cp.commands) {
        switch (cmd.op) {
          case SlidePathOp.moveTo:
            curX = cmd.x1 * width;
            curY = cmd.y1 * height;
            startX = curX;
            startY = curY;
            path.moveTo(curX, curY);
          case SlidePathOp.lineTo:
            curX = cmd.x1 * width;
            curY = cmd.y1 * height;
            path.lineTo(curX, curY);
          case SlidePathOp.cubicTo:
            curX = cmd.x3 * width;
            curY = cmd.y3 * height;
            path.cubicTo(
              cmd.x1 * width,
              cmd.y1 * height,
              cmd.x2 * width,
              cmd.y2 * height,
              curX,
              curY,
            );
          case SlidePathOp.quadTo:
            curX = cmd.x2 * width;
            curY = cmd.y2 * height;
            path.quadraticBezierTo(
              cmd.x1 * width,
              cmd.y1 * height,
              curX,
              curY,
            );
          case SlidePathOp.arcTo:
            final rx = cmd.x1 * width;
            final ry = cmd.y1 * height;
            final stRad = cmd.x2 * (math.pi / 180.0);
            final swRad = cmd.y2 * (math.pi / 180.0);
            final endRad = stRad + swRad;
            // Center of ellipse so that point at stRad matches (curX, curY)
            final cx = curX - rx * math.cos(stRad);
            final cy = curY - ry * math.sin(stRad);
            final oval = Rect.fromCenter(
              center: Offset(cx, cy),
              width: rx * 2.0,
              height: ry * 2.0,
            );
            path.arcTo(oval, stRad, swRad, false);
            curX = cx + rx * math.cos(endRad);
            curY = cy + ry * math.sin(endRad);
          case SlidePathOp.close:
            path.close();
            curX = startX;
            curY = startY;
        }
      }

      final finalPath = (flipH || flipV)
          ? _flipPath(path, width, height, flipH: flipH, flipV: flipV)
          : path;
      out.add((finalPath, cp.filled, cp.stroked));
    }
    return out;
  }

  /// Returns the normalized corner radius ratio (`0.0..0.5`) for `roundRect`.
  static double roundRectCornerRatio(Map<String, double> adjustValues) {
    final adj = (adjustValues['adj'] ?? 16667.0).clamp(0.0, 50000.0);
    return adj / 100000.0;
  }

  static Path _flipPath(
    Path path,
    double width,
    double height, {
    required bool flipH,
    required bool flipV,
  }) {
    final sx = flipH ? -1.0 : 1.0;
    final sy = flipV ? -1.0 : 1.0;
    final tx = flipH ? width : 0.0;
    final ty = flipV ? height : 0.0;
    final matrix = Float64List.fromList([
      sx, 0.0, 0.0, 0.0,
      0.0, sy, 0.0, 0.0,
      0.0, 0.0, 1.0, 0.0,
      tx, ty, 0.0, 1.0,
    ]);
    return path.transform(matrix);
  }

  static Path? _buildRawPresetPath({
    required String preset,
    required double width,
    required double height,
    required Map<String, double> adjustValues,
    required bool centerZeroHeightLine,
  }) {
    final w = width;
    final h = height;
    final minDim = math.min(w, h);

    double adj(String name, double fallback) => adjustValues[name] ?? fallback;

    switch (preset) {
      case 'rect':
        return Path()..addRect(Rect.fromLTWH(0, 0, w, h));

      case 'roundRect':
        final r = roundRectCornerRatio(adjustValues) * minDim;
        return Path()
          ..addRRect(RRect.fromRectAndRadius(
            Rect.fromLTWH(0, 0, w, h),
            Radius.circular(r),
          ));

      case 'round1Rect':
        final r = (adj('adj', 16667.0).clamp(0.0, 50000.0) / 100000.0) * minDim;
        return Path()
          ..addRRect(RRect.fromRectAndCorners(
            Rect.fromLTWH(0, 0, w, h),
            topRight: Radius.circular(r),
          ));

      case 'round2SameRect':
        final r1 = (adj('adj1', 16667.0).clamp(0.0, 50000.0) / 100000.0) * minDim;
        final r2 = (adj('adj2', 0.0).clamp(0.0, 50000.0) / 100000.0) * minDim;
        return Path()
          ..addRRect(RRect.fromRectAndCorners(
            Rect.fromLTWH(0, 0, w, h),
            topLeft: Radius.circular(r1),
            topRight: Radius.circular(r1),
            bottomLeft: Radius.circular(r2),
            bottomRight: Radius.circular(r2),
          ));

      case 'snip1Rect':
        final d = (adj('adj', 16667.0).clamp(0.0, 50000.0) / 100000.0) * minDim;
        return Path()
          ..moveTo(0, 0)
          ..lineTo(w - d, 0)
          ..lineTo(w, d)
          ..lineTo(w, h)
          ..lineTo(0, h)
          ..close();

      case 'ellipse':
        return Path()..addOval(Rect.fromLTWH(0, 0, w, h));

      case 'line':
      case 'straightConnector1':
        if (centerZeroHeightLine && h <= 1.5 && w > 4.0) {
          return Path()
            ..moveTo(0, h / 2)
            ..lineTo(w, h / 2);
        }
        if (centerZeroHeightLine && w <= 1.5 && h > 4.0) {
          return Path()
            ..moveTo(w / 2, 0)
            ..lineTo(w / 2, h);
        }
        return Path()
          ..moveTo(0, 0)
          ..lineTo(w, h);

      case 'lineInv':
        return Path()
          ..moveTo(0, h)
          ..lineTo(w, 0);

      case 'bentConnector2':
        return Path()
          ..moveTo(0, 0)
          ..lineTo(w, 0)
          ..lineTo(w, h);

      case 'bentConnector3':
        final a1 = (adj('adj1', 50000.0) / 100000.0);
        final mx = w * a1;
        return Path()
          ..moveTo(0, 0)
          ..lineTo(mx, 0)
          ..lineTo(mx, h)
          ..lineTo(w, h);

      case 'bentConnector4':
        final a1 = (adj('adj1', 50000.0) / 100000.0);
        final a2 = (adj('adj2', 50000.0) / 100000.0);
        final mx = w * a1;
        final my = h * a2;
        return Path()
          ..moveTo(0, 0)
          ..lineTo(mx, 0)
          ..lineTo(mx, my)
          ..lineTo(w, my)
          ..lineTo(w, h);

      case 'bentConnector5':
        final a1 = (adj('adj1', 50000.0) / 100000.0);
        final a2 = (adj('adj2', 50000.0) / 100000.0);
        final a3 = (adj('adj3', 50000.0) / 100000.0);
        final x1 = w * a1;
        final y2 = h * a2;
        final x3 = w * a3;
        return Path()
          ..moveTo(0, 0)
          ..lineTo(x1, 0)
          ..lineTo(x1, y2)
          ..lineTo(x3, y2)
          ..lineTo(x3, h)
          ..lineTo(w, h);

      case 'curvedConnector2':
        return Path()
          ..moveTo(0, 0)
          ..quadraticBezierTo(w, 0, w, h);

      case 'curvedConnector3':
        final a1 = (adj('adj1', 50000.0) / 100000.0);
        final mx = w * a1;
        return Path()
          ..moveTo(0, 0)
          ..cubicTo(mx, 0, mx, h, w, h);

      case 'curvedConnector4':
      case 'curvedConnector5':
        return Path()
          ..moveTo(0, 0)
          ..cubicTo(w * 0.5, 0, w * 0.5, h, w, h);

      case 'diamond':
        return Path()
          ..moveTo(w / 2, 0)
          ..lineTo(w, h / 2)
          ..lineTo(w / 2, h)
          ..lineTo(0, h / 2)
          ..close();

      case 'triangle':
        final ax = (adj('adj', 50000.0).clamp(0.0, 100000.0) / 100000.0) * w;
        return Path()
          ..moveTo(ax, 0)
          ..lineTo(w, h)
          ..lineTo(0, h)
          ..close();

      case 'rtTriangle':
        return Path()
          ..moveTo(0, 0)
          ..lineTo(w, h)
          ..lineTo(0, h)
          ..close();

      case 'parallelogram':
        final dx = ((adj('adj', 25000.0) / 100000.0) * minDim).clamp(0.0, w);
        return Path()
          ..moveTo(dx, 0)
          ..lineTo(w, 0)
          ..lineTo(w - dx, h)
          ..lineTo(0, h)
          ..close();

      case 'trapezoid':
        final dx =
            ((adj('adj', 25000.0) / 100000.0) * minDim).clamp(0.0, w / 2);
        return Path()
          ..moveTo(dx, 0)
          ..lineTo(w - dx, 0)
          ..lineTo(w, h)
          ..lineTo(0, h)
          ..close();

      case 'pentagon':
        return _regularPolygon(w, h, 5);

      case 'hexagon':
        final dx =
            ((adj('adj', 25000.0) / 100000.0) * minDim).clamp(0.0, w / 2);
        return Path()
          ..moveTo(dx, 0)
          ..lineTo(w - dx, 0)
          ..lineTo(w, h / 2)
          ..lineTo(w - dx, h)
          ..lineTo(dx, h)
          ..lineTo(0, h / 2)
          ..close();

      case 'octagon':
        final d =
            ((adj('adj', 29289.0) / 100000.0) * minDim).clamp(0.0, minDim / 2);
        return Path()
          ..moveTo(d, 0)
          ..lineTo(w - d, 0)
          ..lineTo(w, d)
          ..lineTo(w, h - d)
          ..lineTo(w - d, h)
          ..lineTo(d, h)
          ..lineTo(0, h - d)
          ..lineTo(0, d)
          ..close();

      case 'rightArrow':
        final shaftRatio = adj('adj1', 50000.0).clamp(0.0, 100000.0) / 100000.0;
        final headW = ((adj('adj2', 50000.0).clamp(0.0, 100000.0) / 100000.0) *
                minDim)
            .clamp(0.0, w);
        final dy = h * (1.0 - shaftRatio) / 2.0;
        return Path()
          ..moveTo(0, dy)
          ..lineTo(w - headW, dy)
          ..lineTo(w - headW, 0)
          ..lineTo(w, h / 2)
          ..lineTo(w - headW, h)
          ..lineTo(w - headW, h - dy)
          ..lineTo(0, h - dy)
          ..close();

      case 'leftArrow':
        final shaftRatio = adj('adj1', 50000.0).clamp(0.0, 100000.0) / 100000.0;
        final headW = ((adj('adj2', 50000.0).clamp(0.0, 100000.0) / 100000.0) *
                minDim)
            .clamp(0.0, w);
        final dy = h * (1.0 - shaftRatio) / 2.0;
        return Path()
          ..moveTo(w, dy)
          ..lineTo(headW, dy)
          ..lineTo(headW, 0)
          ..lineTo(0, h / 2)
          ..lineTo(headW, h)
          ..lineTo(headW, h - dy)
          ..lineTo(w, h - dy)
          ..close();

      case 'upArrow':
        final shaftRatio = adj('adj1', 50000.0).clamp(0.0, 100000.0) / 100000.0;
        final headH = ((adj('adj2', 50000.0).clamp(0.0, 100000.0) / 100000.0) *
                minDim)
            .clamp(0.0, h);
        final dx = w * (1.0 - shaftRatio) / 2.0;
        return Path()
          ..moveTo(dx, h)
          ..lineTo(dx, headH)
          ..lineTo(0, headH)
          ..lineTo(w / 2, 0)
          ..lineTo(w, headH)
          ..lineTo(w - dx, headH)
          ..lineTo(w - dx, h)
          ..close();

      case 'downArrow':
        final shaftRatio = adj('adj1', 50000.0).clamp(0.0, 100000.0) / 100000.0;
        final headH = ((adj('adj2', 50000.0).clamp(0.0, 100000.0) / 100000.0) *
                minDim)
            .clamp(0.0, h);
        final dx = w * (1.0 - shaftRatio) / 2.0;
        return Path()
          ..moveTo(dx, 0)
          ..lineTo(w - dx, 0)
          ..lineTo(w - dx, h - headH)
          ..lineTo(w, h - headH)
          ..lineTo(w / 2, h)
          ..lineTo(0, h - headH)
          ..lineTo(dx, h - headH)
          ..close();

      case 'notchedRightArrow':
        final shaftRatio = adj('adj1', 50000.0).clamp(0.0, 100000.0) / 100000.0;
        final headW = ((adj('adj2', 50000.0).clamp(0.0, 100000.0) / 100000.0) *
                minDim)
            .clamp(0.0, w);
        final dy = h * (1.0 - shaftRatio) / 2.0;
        final notch = (h * shaftRatio / 2.0).clamp(0.0, w - headW);
        return Path()
          ..moveTo(0, dy)
          ..lineTo(w - headW, dy)
          ..lineTo(w - headW, 0)
          ..lineTo(w, h / 2)
          ..lineTo(w - headW, h)
          ..lineTo(w - headW, h - dy)
          ..lineTo(0, h - dy)
          ..lineTo(notch, h / 2)
          ..close();

      case 'chevron':
        final dx = ((adj('adj', 50000.0).clamp(0.0, 100000.0) / 100000.0) *
                minDim)
            .clamp(0.0, w);
        return Path()
          ..moveTo(0, 0)
          ..lineTo(w - dx, 0)
          ..lineTo(w, h / 2)
          ..lineTo(w - dx, h)
          ..lineTo(0, h)
          ..lineTo(dx, h / 2)
          ..close();

      case 'homePlate':
        final dx = ((adj('adj', 50000.0).clamp(0.0, 100000.0) / 100000.0) *
                minDim)
            .clamp(0.0, w);
        return Path()
          ..moveTo(0, 0)
          ..lineTo(w - dx, 0)
          ..lineTo(w, h / 2)
          ..lineTo(w - dx, h)
          ..lineTo(0, h)
          ..close();

      case 'plus':
        final d = ((adj('adj', 25000.0).clamp(0.0, 50000.0) / 100000.0) *
                minDim)
            .clamp(0.0, minDim / 2);
        return Path()
          ..moveTo(d, 0)
          ..lineTo(w - d, 0)
          ..lineTo(w - d, d)
          ..lineTo(w, d)
          ..lineTo(w, h - d)
          ..lineTo(w - d, h - d)
          ..lineTo(w - d, h)
          ..lineTo(d, h)
          ..lineTo(d, h - d)
          ..lineTo(0, h - d)
          ..lineTo(0, d)
          ..lineTo(d, d)
          ..close();

      case 'donut':
        final t = ((adj('adj', 25000.0).clamp(0.0, 50000.0) / 100000.0) *
            minDim);
        final innerW = math.max(0.0, w - 2 * t);
        final innerH = math.max(0.0, h - 2 * t);
        final p = Path()..fillType = PathFillType.evenOdd;
        p.addOval(Rect.fromLTWH(0, 0, w, h));
        if (innerW > 0 && innerH > 0) {
          p.addOval(Rect.fromLTWH(t, t, innerW, innerH));
        }
        return p;

      case 'arc':
        final stDeg = adj('adj1', 16200000.0) / 60000.0;
        final enDeg = adj('adj2', 0.0) / 60000.0;
        double swDeg = ((enDeg - stDeg) % 360.0 + 360.0) % 360.0;
        if (swDeg == 0.0) swDeg = 359.9;
        return Path()
          ..addArc(
            Rect.fromLTWH(0, 0, w, h),
            stDeg * (math.pi / 180.0),
            swDeg * (math.pi / 180.0),
          );

      case 'blockArc':
        final stDeg = adj('adj1', 10800000.0) / 60000.0;
        final enDeg = adj('adj2', 0.0) / 60000.0;
        final t = ((adj('adj3', 25000.0).clamp(0.0, 50000.0) / 100000.0) *
            minDim);
        double swDeg = ((enDeg - stDeg) % 360.0 + 360.0) % 360.0;
        if (swDeg == 0.0 || swDeg >= 359.99) {
          final innerW = math.max(0.0, w - 2 * t);
          final innerH = math.max(0.0, h - 2 * t);
          final p = Path()..fillType = PathFillType.evenOdd;
          p.addOval(Rect.fromLTWH(0, 0, w, h));
          if (innerW > 0 && innerH > 0) {
            p.addOval(Rect.fromLTWH(t, t, innerW, innerH));
          }
          return p;
        }
        final stRad = stDeg * (math.pi / 180.0);
        final swRad = swDeg * (math.pi / 180.0);
        final outer = Rect.fromLTWH(0, 0, w, h);
        final inner = Rect.fromLTWH(
          t,
          t,
          math.max(0.1, w - 2 * t),
          math.max(0.1, h - 2 * t),
        );
        final p = Path();
        p.arcTo(outer, stRad, swRad, true);
        p.arcTo(inner, stRad + swRad, -swRad, false);
        p.close();
        return p;

      case 'pie':
        final stDeg = adj('adj1', 0.0) / 60000.0;
        final enDeg = adj('adj2', 16200000.0) / 60000.0;
        double swDeg = ((enDeg - stDeg) % 360.0 + 360.0) % 360.0;
        if (swDeg == 0.0) {
          return Path()..addOval(Rect.fromLTWH(0, 0, w, h));
        }
        return Path()
          ..moveTo(w / 2, h / 2)
          ..arcTo(
            Rect.fromLTWH(0, 0, w, h),
            stDeg * (math.pi / 180.0),
            swDeg * (math.pi / 180.0),
            false,
          )
          ..close();

      case 'chord':
        final stDeg = adj('adj1', 2700000.0) / 60000.0;
        final enDeg = adj('adj2', 16200000.0) / 60000.0;
        double swDeg = ((enDeg - stDeg) % 360.0 + 360.0) % 360.0;
        if (swDeg == 0.0) {
          return Path()..addOval(Rect.fromLTWH(0, 0, w, h));
        }
        return Path()
          ..arcTo(
            Rect.fromLTWH(0, 0, w, h),
            stDeg * (math.pi / 180.0),
            swDeg * (math.pi / 180.0),
            true,
          )
          ..close();

      case 'star4':
        return _starPolygon(w, h, 4, adj('adj', 12500.0) / 100000.0);
      case 'star5':
        return _starPolygon(w, h, 5, adj('adj', 19098.0) / 100000.0);
      case 'star6':
        return _starPolygon(w, h, 6, adj('adj', 28868.0) / 100000.0);
      case 'star8':
        return _starPolygon(w, h, 8, adj('adj', 37500.0) / 100000.0);

      default:
        return null;
    }
  }

  static Path _regularPolygon(double w, double h, int sides) {
    final p = Path();
    final rx = w / 2;
    final ry = h / 2;
    for (int i = 0; i < sides; i++) {
      final angle = -math.pi / 2 + (2 * math.pi * i / sides);
      final x = rx + rx * math.cos(angle);
      final y = ry + ry * math.sin(angle);
      if (i == 0) {
        p.moveTo(x, y);
      } else {
        p.lineTo(x, y);
      }
    }
    p.close();
    return p;
  }

  static Path _starPolygon(double w, double h, int points, double innerRatio) {
    final p = Path();
    final rx = w / 2;
    final ry = h / 2;
    final inner = innerRatio.clamp(0.05, 0.95);
    final total = points * 2;
    for (int i = 0; i < total; i++) {
      final angle = -math.pi / 2 + (math.pi * i / points);
      final rFactor = i.isEven ? 1.0 : inner;
      final x = rx + rx * rFactor * math.cos(angle);
      final y = ry + ry * rFactor * math.sin(angle);
      if (i == 0) {
        p.moveTo(x, y);
      } else {
        p.lineTo(x, y);
      }
    }
    p.close();
    return p;
  }

  static XmlElement? _directChild(XmlElement parent, String localName) {
    for (final child in parent.children.whereType<XmlElement>()) {
      if (child.name.local == localName) return child;
    }
    return null;
  }

  static Iterable<XmlElement> _directChildren(
    XmlElement parent,
    String localName,
  ) {
    return parent.children
        .whereType<XmlElement>()
        .where((c) => c.name.local == localName);
  }

  static double _resolveCoord(String? raw, Map<String, double> guides) {
    if (raw == null || raw.isEmpty) return 0.0;
    return double.tryParse(raw) ?? guides[raw] ?? 0.0;
  }

  static void _evalGuide(XmlElement gd, Map<String, double> guides) {
    final name = gd.getAttribute('name');
    final fmla = gd.getAttribute('fmla');
    if (name == null || fmla == null) return;
    final parts = fmla.trim().split(RegExp(r'\s+'));
    if (parts.isEmpty) return;

    double arg(int i) => i < parts.length ? _resolveCoord(parts[i], guides) : 0.0;

    final op = parts[0];
    double? val;
    switch (op) {
      case 'val':
        val = arg(1);
      case '+-':
        val = arg(1) + arg(2) - arg(3);
      case '+/':
        final d = arg(3);
        val = d == 0 ? 0.0 : (arg(1) + arg(2)) / d;
      case '*/':
        final d = arg(3);
        val = d == 0 ? 0.0 : (arg(1) * arg(2)) / d;
      case 'abs':
        val = arg(1).abs();
      case 'min':
        val = math.min(arg(1), arg(2));
      case 'max':
        val = math.max(arg(1), arg(2));
      case 'pin':
        val = arg(2).clamp(math.min(arg(1), arg(3)), math.max(arg(1), arg(3)));
      case '?:':
        val = arg(1) > 0 ? arg(2) : arg(3);
      case 'sin':
        val = arg(1) * math.sin(arg(2) / 60000.0 * math.pi / 180.0);
      case 'cos':
        val = arg(1) * math.cos(arg(2) / 60000.0 * math.pi / 180.0);
    }
    if (val != null) {
      guides[name] = val;
    }
  }
}
