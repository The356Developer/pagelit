import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart' show compute, kIsWeb;
import 'package:flutter/material.dart';
import 'package:xml/xml.dart';

import 'encoding_utils.dart';
import 'presentation_geometry.dart';

/// Single formatted text run within a slide paragraph.
class SlideTextSpan {
  const SlideTextSpan({
    required this.text,
    this.fontSize = 14.0,
    this.fontColor,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.fontFamily,
  });

  final String text;
  final double fontSize;
  final Color? fontColor;
  final bool bold;
  final bool italic;
  final bool underline;
  final String? fontFamily;
}

/// A paragraph in a slide text frame.
class SlideParagraph {
  const SlideParagraph({
    required this.spans,
    this.alignment = TextAlign.left,
    this.isBullet = false,
    this.bulletChar,
    this.spaceBefore = 0.0,
    this.spaceAfter = 0.0,
    this.marginLeft = 0.0,
    this.firstLineIndent = 0.0,
    this.lineSpacing,
  });

  final List<SlideTextSpan> spans;
  final TextAlign alignment;
  final bool isBullet;
  final String? bulletChar;
  final double spaceBefore;
  final double spaceAfter;
  final double marginLeft;
  final double firstLineIndent;
  final double? lineSpacing;

  String get plainText => spans.map((s) => s.text).join();
}

/// Base class for all visual slide elements.
abstract class SlideElement {
  const SlideElement({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.rotation = 0.0,
    this.flipH = false,
    this.flipV = false,
    this.shapeId,
    this.groupShapeId,
    this.isBackgroundDecor = false,
  });

  /// Relative coordinates (0.0 to 1.0) normalized to the slide canvas.
  final double x;
  final double y;
  final double width;
  final double height;

  /// Rotation in degrees clockwise.
  final double rotation;
  final bool flipH;
  final bool flipV;

  /// OOXML `<p:cNvPr id="..."/>` identifier for animation targeting.
  final String? shapeId;

  /// Parent group shape identifier when inside `<p:grpSp>`.
  final String? groupShapeId;

  /// Whether this element is decorative background / edge chrome rather than foreground content.
  final bool isBackgroundDecor;
}

/// A shape or text box on the slide canvas.
class SlideShapeElement extends SlideElement {
  const SlideShapeElement({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    super.rotation = 0.0,
    super.flipH = false,
    super.flipV = false,
    super.shapeId,
    super.groupShapeId,
    super.isBackgroundDecor = false,
    this.fillColor,
    this.fillGradient,
    this.borderColor,
    this.borderWidth = 0.0,
    this.borderRadius = 0.0,
    this.cornerRadiusRatio = 0.0,
    this.isCircle = false,
    this.presetGeometry,
    this.adjustValues = const {},
    this.customPaths,
    this.headEnd,
    this.tailEnd,
    this.backgroundImageBytes,
    this.paragraphs = const [],
    this.verticalAlignment = Alignment.topLeft,
    this.isPlaceholder = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 7.2, vertical: 3.6),
    this.wrapText = true,
    this.textScale = 1.0,
  });

  final Color? fillColor;
  final Gradient? fillGradient;
  final Color? borderColor;
  final double borderWidth;
  final double borderRadius;
  final double cornerRadiusRatio;
  final bool isCircle;
  final String? presetGeometry;
  final Map<String, double> adjustValues;
  final List<SlideCustomPath>? customPaths;
  final SlideLineEnd? headEnd;
  final SlideLineEnd? tailEnd;
  final Uint8List? backgroundImageBytes;
  final List<SlideParagraph> paragraphs;
  final Alignment verticalAlignment;
  final bool isPlaceholder;
  final EdgeInsets padding;
  final bool wrapText;
  final double textScale;

  String get plainText => paragraphs.map((p) => p.plainText).join('\n').trim();
}

/// An embedded picture positioned on the slide canvas.
class SlidePictureElement extends SlideElement {
  const SlidePictureElement({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    super.rotation = 0.0,
    super.flipH = false,
    super.flipV = false,
    super.shapeId,
    super.groupShapeId,
    super.isBackgroundDecor = false,
    required this.imageBytes,
    this.borderRadius = 0.0,
    this.cornerRadiusRatio = 0.0,
    this.cropLeft = 0.0,
    this.cropTop = 0.0,
    this.cropRight = 0.0,
    this.cropBottom = 0.0,
    this.opacity = 1.0,
    this.presetGeometry,
    this.adjustValues = const {},
    this.customPaths,
    this.borderColor,
    this.borderWidth = 0.0,
  });

  final Uint8List imageBytes;
  final double borderRadius;
  final double cornerRadiusRatio;
  final double cropLeft;
  final double cropTop;
  final double cropRight;
  final double cropBottom;
  final double opacity;
  final String? presetGeometry;
  final Map<String, double> adjustValues;
  final List<SlideCustomPath>? customPaths;
  final Color? borderColor;
  final double borderWidth;
}

/// Cell in a presentation table.
class SlideTableCell {
  const SlideTableCell({
    required this.paragraphs,
    this.fillColor,
    this.borderColor,
  });

  final List<SlideParagraph> paragraphs;
  final Color? fillColor;
  final Color? borderColor;

  String get plainText => paragraphs.map((p) => p.plainText).join('\n').trim();
}

/// A table positioned on the slide canvas.
class SlideTableElement extends SlideElement {
  const SlideTableElement({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    super.rotation = 0.0,
    super.shapeId,
    super.groupShapeId,
    super.isBackgroundDecor = false,
    required this.rows,
    required this.colWidthRatios,
  });

  final List<List<SlideTableCell>> rows;
  final List<double> colWidthRatios;
}

/// Type of transition when moving between slides.
enum SlideTransitionType {
  fade,
  pushLeft,
  pushRight,
  pushUp,
  pushDown,
  wipe,
  zoom,
  cover,
  uncover,
  split,
  cut,
  none,
}

/// Visual effect for an animated shape on a slide (`<p:timing>`).
enum SlideAnimationEffect {
  appear,
  fade,
  flyIn,
  floatIn,
  wipe,
  zoom,
  split,
  emphasis,
}

/// Entrance direction parsed from OOXML `presetSubtype`.
enum SlideAnimationDirection {
  fromBottom,
  fromLeft,
  fromRight,
  fromTop,
  center,
}

/// Trigger mode parsed from OOXML `nodeType`.
enum SlideAnimationTrigger {
  onClick,
  withPrevious,
  afterPrevious,
}

/// Phase of an OOXML `<p:timing>` animation step.
enum SlideAnimationPhase {
  entrance,
  emphasis,
  exit,
}

/// Single step in a slide's OOXML `<p:timing>` animation timeline.
class SlideAnimationStep {
  const SlideAnimationStep({
    required this.shapeId,
    required this.effect,
    this.direction = SlideAnimationDirection.center,
    this.trigger = SlideAnimationTrigger.onClick,
    this.durationMs = 420,
    this.delayMs = 0,
    this.clickGroup = 1,
    this.phase = SlideAnimationPhase.entrance,
  });

  final String shapeId;
  final SlideAnimationEffect effect;
  final SlideAnimationDirection direction;
  final SlideAnimationTrigger trigger;
  final int durationMs;
  final int delayMs;

  /// `0` = auto-plays on slide entry; `>= 1` = plays on tap step `clickGroup`.
  final int clickGroup;
  final SlideAnimationPhase phase;

  bool get isEntrance => phase == SlideAnimationPhase.entrance;
  bool get isEmphasis => phase == SlideAnimationPhase.emphasis;
  bool get isExit => phase == SlideAnimationPhase.exit;
}

/// A complete presentation slide containing visual elements, extracted text, speaker notes, and media.
class PresentationSlide {
  const PresentationSlide({
    required this.slideNumber,
    required this.title,
    required this.bulletPoints,
    required this.images,
    this.elements = const [],
    this.speakerNotes = const [],
    this.backgroundColor,
    this.backgroundGradient,
    this.backgroundImage,
    this.backgroundCropLeft = 0.0,
    this.backgroundCropTop = 0.0,
    this.backgroundCropRight = 0.0,
    this.backgroundCropBottom = 0.0,
    this.backgroundImageOpacity = 1.0,
    this.transitionType = SlideTransitionType.fade,
    this.transitionDurationMs = 400,
    this.animations = const [],
  });

  final int slideNumber;
  final String title;
  final List<String> bulletPoints;
  final List<Uint8List> images;
  final List<SlideElement> elements;
  final List<SlideParagraph> speakerNotes;
  final Color? backgroundColor;
  final Gradient? backgroundGradient;
  final Uint8List? backgroundImage;
  final double backgroundCropLeft;
  final double backgroundCropTop;
  final double backgroundCropRight;
  final double backgroundCropBottom;
  final double backgroundImageOpacity;
  final SlideTransitionType transitionType;
  final int transitionDurationMs;
  final List<SlideAnimationStep> animations;

  /// Plain-text speaker notes joined by paragraph breaks.
  String get speakerNotesPlain => speakerNotes
      .map((p) => p.plainText.trim())
      .where((t) => t.isNotEmpty)
      .join('\n\n');

  bool get hasSpeakerNotes => speakerNotes.any((p) => p.plainText.trim().isNotEmpty);

  /// Number of interactive click steps (`clickGroup >= 1`) on this slide.
  int get animationClickStepCount {
    int maxGroup = 0;
    for (final step in animations) {
      if (step.clickGroup > maxGroup) {
        maxGroup = step.clickGroup;
      }
    }
    return maxGroup;
  }
}

/// An entire parsed presentation deck with canvas dimensions and slides.
class PresentationDeck {
  const PresentationDeck({
    required this.slides,
    this.slideWidthEmu = 12192000,
    this.slideHeightEmu = 6858000,
    this.themeColors = const {},
  });

  final List<PresentationSlide> slides;
  final int slideWidthEmu;
  final int slideHeightEmu;
  final Map<String, Color> themeColors;

  /// Aspect ratio of the presentation (e.g. 16:9 = ~1.778, 4:3 = ~1.333).
  double get aspectRatio =>
      slideHeightEmu > 0 ? (slideWidthEmu / slideHeightEmu) : (16 / 9);

  /// Logical canvas width in OOXML points (1 pt = 12700 EMU).
  double get logicalWidthPt =>
      slideWidthEmu > 0 ? (slideWidthEmu / 12700.0) : 960.0;
}

/// Coordinate transformation context for nested group shapes (`p:grpSp`).
class _TransformContext {
  const _TransformContext({
    required this.offX,
    required this.offY,
    required this.extW,
    required this.extH,
    required this.chOffX,
    required this.chOffY,
    required this.chExtW,
    required this.chExtH,
  });

  final int offX;
  final int offY;
  final int extW;
  final int extH;
  final int chOffX;
  final int chOffY;
  final int chExtW;
  final int chExtH;

  int transformX(int x) {
    if (chExtW == 0) return offX + x;
    return (offX + ((x - chOffX) * extW / chExtW)).round();
  }

  int transformY(int y) {
    if (chExtH == 0) return offY + y;
    return (offY + ((y - chOffY) * extH / chExtH)).round();
  }

  int transformW(int w) {
    if (chExtW == 0) return w;
    return (w * extW / chExtW).round();
  }

  int transformH(int h) {
    if (chExtH == 0) return h;
    return (h * extH / chExtH).round();
  }
}

class _TextLevelStyle {
  const _TextLevelStyle({
    this.fontSize,
    this.fontColor,
    this.bold,
    this.italic,
    this.fontFamily,
    this.alignment,
    this.marginLeft,
    this.firstLineIndent,
    this.spaceBefore,
    this.spaceAfter,
    this.lineSpacing,
  });

  final double? fontSize;
  final Color? fontColor;
  final bool? bold;
  final bool? italic;
  final String? fontFamily;
  final TextAlign? alignment;
  final double? marginLeft;
  final double? firstLineIndent;
  final double? spaceBefore;
  final double? spaceAfter;
  final double? lineSpacing;

  _TextLevelStyle merge(_TextLevelStyle? override) {
    if (override == null) return this;
    return _TextLevelStyle(
      fontSize: override.fontSize ?? fontSize,
      fontColor: override.fontColor ?? fontColor,
      bold: override.bold ?? bold,
      italic: override.italic ?? italic,
      fontFamily: override.fontFamily ?? fontFamily,
      alignment: override.alignment ?? alignment,
      marginLeft: override.marginLeft ?? marginLeft,
      firstLineIndent: override.firstLineIndent ?? firstLineIndent,
      spaceBefore: override.spaceBefore ?? spaceBefore,
      spaceAfter: override.spaceAfter ?? spaceAfter,
      lineSpacing: override.lineSpacing ?? lineSpacing,
    );
  }
}

class _ParsedFill {
  const _ParsedFill({
    this.explicitNoFill = false,
    this.color,
    this.gradient,
  });

  final bool explicitNoFill;
  final Color? color;
  final Gradient? gradient;
}

class _ParsedTransform {
  const _ParsedTransform({
    required this.rect,
    required this.rotation,
    required this.flipH,
    required this.flipV,
    required this.rawWidthEmu,
    required this.rawHeightEmu,
  });

  final Rect rect;
  final double rotation;
  final bool flipH;
  final bool flipV;
  final int rawWidthEmu;
  final int rawHeightEmu;
}

class _BackgroundData {
  const _BackgroundData({
    this.color,
    this.gradient,
    this.image,
    this.cropLeft = 0.0,
    this.cropTop = 0.0,
    this.cropRight = 0.0,
    this.cropBottom = 0.0,
    this.imageOpacity = 1.0,
  });

  final Color? color;
  final Gradient? gradient;
  final Uint8List? image;
  final double cropLeft;
  final double cropTop;
  final double cropRight;
  final double cropBottom;
  final double imageOpacity;
}

class _PlaceholderTemplate {
  const _PlaceholderTemplate({
    this.rect,
    this.rotation = 0.0,
    this.flipH = false,
    this.flipV = false,
    this.fillColor,
    this.fillGradient,
    this.explicitNoFill = false,
    this.borderColor,
    this.borderWidth = 0.0,
    this.presetGeometry,
    this.adjustValues = const {},
    this.customPaths,
    this.cornerRadiusRatio = 0.0,
    this.isCircle = false,
    this.verticalAlignment,
    this.padding,
    this.wrapText,
    this.levelStyles = const {},
    this.defaultFontSize,
    this.defaultFontColor,
    this.defaultBold,
  });

  final Rect? rect;
  final double rotation;
  final bool flipH;
  final bool flipV;
  final Color? fillColor;
  final Gradient? fillGradient;
  final bool explicitNoFill;
  final Color? borderColor;
  final double borderWidth;
  final String? presetGeometry;
  final Map<String, double> adjustValues;
  final List<SlideCustomPath>? customPaths;
  final double cornerRadiusRatio;
  final bool isCircle;
  final Alignment? verticalAlignment;
  final EdgeInsets? padding;
  final bool? wrapText;
  final Map<int, _TextLevelStyle> levelStyles;
  final double? defaultFontSize;
  final Color? defaultFontColor;
  final bool? defaultBold;
}

class _LayoutTemplate {
  const _LayoutTemplate({
    this.backgroundColor,
    this.backgroundGradient,
    this.backgroundImage,
    this.backgroundCropLeft = 0.0,
    this.backgroundCropTop = 0.0,
    this.backgroundCropRight = 0.0,
    this.backgroundCropBottom = 0.0,
    this.backgroundImageOpacity = 1.0,
    this.colorMap = const {},
    this.titleStyles = const {},
    this.bodyStyles = const {},
    this.otherStyles = const {},
    this.byTypeAndIdx = const {},
    this.byType = const {},
    this.decorativeElements = const [],
  });

  final Color? backgroundColor;
  final Gradient? backgroundGradient;
  final Uint8List? backgroundImage;
  final double backgroundCropLeft;
  final double backgroundCropTop;
  final double backgroundCropRight;
  final double backgroundCropBottom;
  final double backgroundImageOpacity;
  final Map<String, String> colorMap;
  final Map<int, _TextLevelStyle> titleStyles;
  final Map<int, _TextLevelStyle> bodyStyles;
  final Map<int, _TextLevelStyle> otherStyles;
  final Map<String, _PlaceholderTemplate> byTypeAndIdx;
  final Map<String, _PlaceholderTemplate> byType;
  final List<SlideElement> decorativeElements;

  _PlaceholderTemplate? lookup(String? type, String? idx) {
    if (type != null && idx != null) {
      final exact = byTypeAndIdx['$type#$idx'];
      if (exact != null) return exact;
    }
    if (type != null) {
      final byT = byType[type];
      if (byT != null) return byT;
      if (type == 'ctrTitle') return byType['title'];
      if (type == 'title') return byType['ctrTitle'];
      if (type == 'obj') return byType['body'];
      if (type == 'body') return byType['obj'];
    }
    return null;
  }

  Map<int, _TextLevelStyle> masterStylesFor(String? phType) {
    if (phType == 'title' || phType == 'ctrTitle') return titleStyles;
    if (phType == 'body' || phType == 'obj' || phType == 'subTitle') {
      return bodyStyles;
    }
    return otherStyles;
  }
}

/// Comprehensive parser for PowerPoint (.pptx) presentations.
/// Extracts high-fidelity visual layout (geometry, shapes, styling, fonts, images),
/// slide transitions, and `<p:timing>` animations, while preserving text / bullets
/// for outline and search.
class PresentationParser {
  const PresentationParser._();

  static const int _defaultSlideWidthEmu = 12192000; // 13.33 inches (16:9 widescreen)
  static const int _defaultSlideHeightEmu = 6858000; // 7.5 inches
  static const int _isolateThresholdBytes = 32 * 1024;

  static Future<PresentationDeck> parse(Uint8List bytes) async {
    if (!kIsWeb && bytes.length >= _isolateThresholdBytes) {
      return compute(parseSync, bytes);
    }
    return parseSync(bytes);
  }

  static PresentationDeck parseSync(Uint8List bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 0xD0 &&
        bytes[1] == 0xCF &&
        bytes[2] == 0x11 &&
        bytes[3] == 0xE0) {
      throw const FormatException(
        'Legacy PowerPoint 97–2003 (.ppt) binary files are not supported directly. Please re-save as .pptx.',
      );
    }
    final archive = ZipDecoder().decodeBytes(bytes);

    // 1. Read slide dimensions from presentation.xml
    int slideWidthEmu = _defaultSlideWidthEmu;
    int slideHeightEmu = _defaultSlideHeightEmu;

    final presFile = archive.findFile('ppt/presentation.xml');
    if (presFile != null) {
      try {
        final content = EncodingUtils.decodeDocumentBytes(presFile.content as List<int>);
        final doc = XmlDocument.parse(content);
        final sldSz = doc.findAllElements('p:sldSz').firstOrNull ??
            doc.findAllElements('sldSz').firstOrNull;
        if (sldSz != null) {
          final cx = int.tryParse(sldSz.getAttribute('cx') ?? '');
          final cy = int.tryParse(sldSz.getAttribute('cy') ?? '');
          if (cx != null && cx > 0) slideWidthEmu = cx;
          if (cy != null && cy > 0) slideHeightEmu = cy;
        }
      } catch (_) {
        // Fall back to 16:9 standard
      }
    }

    // 2. Read Theme colors and fonts from ppt/theme/theme1.xml
    final themeColors = <String, Color>{
      'dk1': const Color(0xFF000000),
      'lt1': const Color(0xFFFFFFFF),
      'dk2': const Color(0xFF1F497D),
      'lt2': const Color(0xFFEEECE1),
      'accent1': const Color(0xFF4F81BD),
      'accent2': const Color(0xFFC0504D),
      'accent3': const Color(0xFF9BBB59),
      'accent4': const Color(0xFF8064A2),
      'accent5': const Color(0xFF4BACC6),
      'accent6': const Color(0xFFF79646),
      'hlink': const Color(0xFF0000FF),
      'folHlink': const Color(0xFF800080),
    };
    final themeFonts = <String, String>{};

    final themeFile = archive.findFile('ppt/theme/theme1.xml') ??
        archive.files.where((f) => f.name.startsWith('ppt/theme/theme') && f.name.endsWith('.xml')).firstOrNull;
    if (themeFile != null) {
      try {
        final content = EncodingUtils.decodeDocumentBytes(themeFile.content as List<int>);
        final doc = XmlDocument.parse(content);
        final clrScheme = doc.findAllElements('a:clrScheme').firstOrNull ??
            doc.findAllElements('clrScheme').firstOrNull;
        if (clrScheme != null) {
          for (final child in clrScheme.children.whereType<XmlElement>()) {
            final key = child.name.local;
            final color = _parseRawColor(child, themeColors);
            if (color != null) {
              themeColors[key] = color;
            }
          }
        }

        final fontScheme = doc.findAllElements('a:fontScheme').firstOrNull ??
            doc.findAllElements('fontScheme').firstOrNull;
        if (fontScheme != null) {
          final major = _directChild(fontScheme, 'majorFont');
          final minor = _directChild(fontScheme, 'minorFont');
          final majorLatin = major != null ? _directChild(major, 'latin')?.getAttribute('typeface') : null;
          final minorLatin = minor != null ? _directChild(minor, 'latin')?.getAttribute('typeface') : null;
          if (majorLatin != null && majorLatin.isNotEmpty) {
            themeFonts['major'] = majorLatin;
          }
          if (minorLatin != null && minorLatin.isNotEmpty) {
            themeFonts['minor'] = minorLatin;
          }
        }
      } catch (_) {}
    }

    // 3. Read slide order from presentation.xml.rels and presentation.xml
    final presRelsFile = archive.findFile('ppt/_rels/presentation.xml.rels');
    final slidePathsMap = <String, String>{};
    if (presRelsFile != null) {
      try {
        final content = EncodingUtils.decodeDocumentBytes(presRelsFile.content as List<int>);
        final doc = XmlDocument.parse(content);
        for (final rel in doc.findAllElements('Relationship')) {
          final id = rel.getAttribute('Id');
          final target = rel.getAttribute('Target');
          if (id != null && target != null && target.contains('slide')) {
            final normalized = _normalizePptTarget('ppt/', target);
            slidePathsMap[id] = normalized;
          }
        }
      } catch (_) {}
    }

    final slidePaths = <String>[];
    if (presFile != null) {
      try {
        final content = EncodingUtils.decodeDocumentBytes(presFile.content as List<int>);
        final doc = XmlDocument.parse(content);
        for (final sldId in doc.findAllElements('p:sldId')) {
          final rId = sldId.getAttribute('r:id');
          if (rId != null && slidePathsMap.containsKey(rId)) {
            slidePaths.add(slidePathsMap[rId]!);
          }
        }
      } catch (_) {}
    }

    // Fallback: list slide files in archive
    if (slidePaths.isEmpty) {
      for (final file in archive.files) {
        if (file.name.startsWith('ppt/slides/slide') && file.name.endsWith('.xml') && !file.name.contains('_rels')) {
          slidePaths.add(file.name);
        }
      }
      slidePaths.sort();
    }

    final mediaCache = <String, Uint8List>{};
    final masterCache = <String, _LayoutTemplate>{};
    final layoutCache = <String, _LayoutTemplate>{};
    final parsedSlides = <PresentationSlide>[];

    for (int i = 0; i < slidePaths.length; i++) {
      final path = slidePaths[i];
      final slideFile = archive.findFile(path);
      if (slideFile == null) continue;

      // Map slide-specific relationships (media, slide layouts, speaker notes)
      final relsPath = _relsPathFor(path);
      final slideRelsFile = archive.findFile(relsPath);
      final mediaMap = <String, String>{};
      String? layoutPath;
      String? notesPath;

      if (slideRelsFile != null) {
        try {
          final relsXml = EncodingUtils.decodeDocumentBytes(slideRelsFile.content as List<int>);
          final relsDoc = XmlDocument.parse(relsXml);
          for (final rel in relsDoc.findAllElements('Relationship')) {
            final id = rel.getAttribute('Id');
            final target = rel.getAttribute('Target');
            final type = rel.getAttribute('Type') ?? '';
            if (id == null || target == null) continue;

            if (type.contains('slideLayout') || target.contains('slideLayout')) {
              layoutPath = _normalizePptTarget(_dirOf(path), target);
            } else if (type.contains('notesSlide') || target.contains('notesSlides/')) {
              notesPath = _normalizePptTarget(_dirOf(path), target);
            } else if (target.contains('media/')) {
              mediaMap[id] = _normalizePptTarget(_dirOf(path), target);
            }
          }
        } catch (_) {}
      }

      // Load and cache slideLayout (+ its parent slideMaster) template
      final _LayoutTemplate? layoutTemplate = layoutPath != null
          ? _loadLayoutTemplate(
              layoutPath: layoutPath,
              archive: archive,
              themeColors: themeColors,
              themeFonts: themeFonts,
              slideWidthEmu: slideWidthEmu,
              slideHeightEmu: slideHeightEmu,
              mediaCache: mediaCache,
              masterCache: masterCache,
              layoutCache: layoutCache,
            )
          : null;

      // Parse slide XML
      final slideXml = EncodingUtils.decodeDocumentBytes(slideFile.content as List<int>);
      final slideDoc = XmlDocument.parse(slideXml);
      final sldRoot = slideDoc.findAllElements('p:sld').firstOrNull ??
          slideDoc.findAllElements('sld').firstOrNull;
      final showMasterShapes = sldRoot?.getAttribute('showMasterSp') != '0';
      final effectiveColorMap = _parseColorMapOverride(
        slideDoc,
        fallback: layoutTemplate?.colorMap ?? const {},
      );
      final effectiveTheme = _applyColorMap(themeColors, effectiveColorMap);

      // Slide background (slide -> layout -> master)
      final slideBg = _parseBackground(
        doc: slideDoc,
        archive: archive,
        mediaMap: mediaMap,
        mediaCache: mediaCache,
        themeColors: effectiveTheme,
      );
      final bool slideHasExplicitBg =
          slideBg.color != null || slideBg.gradient != null || slideBg.image != null;
      final Color? slideBackgroundColor =
          slideHasExplicitBg ? slideBg.color : layoutTemplate?.backgroundColor;
      final Gradient? slideBackgroundGradient =
          slideHasExplicitBg ? slideBg.gradient : layoutTemplate?.backgroundGradient;
      final Uint8List? slideBackgroundImage =
          slideBg.image ?? layoutTemplate?.backgroundImage;
      final double bgCropLeft = slideBg.image != null
          ? slideBg.cropLeft
          : (layoutTemplate?.backgroundCropLeft ?? 0.0);
      final double bgCropTop = slideBg.image != null
          ? slideBg.cropTop
          : (layoutTemplate?.backgroundCropTop ?? 0.0);
      final double bgCropRight = slideBg.image != null
          ? slideBg.cropRight
          : (layoutTemplate?.backgroundCropRight ?? 0.0);
      final double bgCropBottom = slideBg.image != null
          ? slideBg.cropBottom
          : (layoutTemplate?.backgroundCropBottom ?? 0.0);
      final double bgOpacity = slideBg.image != null
          ? slideBg.imageOpacity
          : (layoutTemplate?.backgroundImageOpacity ?? 1.0);

      final visualElements = <SlideElement>[
        if (showMasterShapes && layoutTemplate != null)
          ...layoutTemplate.decorativeElements,
      ];
      final allImages = <Uint8List>[];

      // Parse Shape Tree (p:spTree)
      final spTree = slideDoc.findAllElements('p:spTree').firstOrNull ??
          slideDoc.findAllElements('spTree').firstOrNull;

      if (spTree != null) {
        _parseShapeContainer(
          container: spTree,
          archive: archive,
          mediaMap: mediaMap,
          mediaCache: mediaCache,
          themeColors: effectiveTheme,
          themeFonts: themeFonts,
          slideWidthEmu: slideWidthEmu,
          slideHeightEmu: slideHeightEmu,
          elementsOut: visualElements,
          imagesOut: allImages,
          layoutTemplate: layoutTemplate,
        );
      }

      // Extract titles and bullets for backward compatibility and outline mode
      String title = '';
      final bulletPoints = <String>[];

      for (final sp in slideDoc.findAllElements('p:sp')) {
        final isTitle = sp.findAllElements('p:ph').any((ph) {
          final type = ph.getAttribute('type');
          return type == 'title' || type == 'ctrTitle';
        });

        final paragraphs = sp.findAllElements('a:p');
        for (final p in paragraphs) {
          final text = p.findAllElements('a:t').map((e) => e.innerText).join().trim();
          if (text.isEmpty) continue;

          if (isTitle && title.isEmpty) {
            title = text;
          } else {
            bulletPoints.add(text);
          }
        }
      }

      if (title.isEmpty && bulletPoints.isNotEmpty) {
        title = bulletPoints.removeAt(0);
      }
      if (title.isEmpty) {
        title = 'Slide ${i + 1}';
      }

      final speakerNotes = notesPath != null
          ? _parseNotesSlide(
              archive: archive,
              notesPath: notesPath,
              themeColors: effectiveTheme,
            )
          : const <SlideParagraph>[];

      final transitionType = _parseTransition(slideDoc);
      final transitionDurationMs = _parseTransitionDuration(slideDoc);
      final animations = _parseTiming(slideDoc);

      parsedSlides.add(
        PresentationSlide(
          slideNumber: i + 1,
          title: title,
          bulletPoints: bulletPoints,
          images: allImages,
          elements: visualElements,
          speakerNotes: speakerNotes,
          backgroundColor: slideBackgroundColor,
          backgroundGradient: slideBackgroundGradient,
          backgroundImage: slideBackgroundImage,
          backgroundCropLeft: bgCropLeft,
          backgroundCropTop: bgCropTop,
          backgroundCropRight: bgCropRight,
          backgroundCropBottom: bgCropBottom,
          backgroundImageOpacity: bgOpacity,
          transitionType: transitionType,
          transitionDurationMs: transitionDurationMs,
          animations: animations,
        ),
      );
    }

    return PresentationDeck(
      slides: parsedSlides,
      slideWidthEmu: slideWidthEmu,
      slideHeightEmu: slideHeightEmu,
      themeColors: themeColors,
    );
  }

  static String _dirOf(String path) {
    final idx = path.lastIndexOf('/');
    return idx >= 0 ? path.substring(0, idx + 1) : '';
  }

  static String _relsPathFor(String xmlPath) {
    final dir = _dirOf(xmlPath);
    final fileName = xmlPath.substring(dir.length);
    return '${dir}_rels/$fileName.rels';
  }

  static String _normalizePptTarget(String baseDir, String target) {
    if (target.startsWith('/')) {
      return target.substring(1);
    }
    final combined = '$baseDir$target';
    final parts = combined.split('/');
    final resolved = <String>[];
    for (final part in parts) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (resolved.isNotEmpty) resolved.removeLast();
      } else {
        resolved.add(part);
      }
    }
    return resolved.join('/');
  }

  static Uint8List? _loadMediaBytes(
    Archive archive,
    String path,
    Map<String, Uint8List> mediaCache,
  ) {
    final cached = mediaCache[path];
    if (cached != null) return cached;

    var file = archive.findFile(path);
    if (file == null) {
      final fileName = path.split('/').last;
      file = archive.findFile('ppt/media/$fileName');
    }
    if (file == null) return null;

    final bytes = Uint8List.fromList(file.content as List<int>);
    mediaCache[path] = bytes;
    return bytes;
  }

  static _BackgroundData _parseBackground({
    required XmlDocument doc,
    required Archive archive,
    required Map<String, String> mediaMap,
    required Map<String, Uint8List> mediaCache,
    required Map<String, Color> themeColors,
  }) {
    final bgElem =
        doc.findAllElements('p:bg').firstOrNull ?? doc.findAllElements('bg').firstOrNull;
    if (bgElem == null) return const _BackgroundData();

    Color? bgColor;
    Gradient? bgGradient;
    Uint8List? bgImage;
    double cropL = 0.0, cropT = 0.0, cropR = 0.0, cropB = 0.0;
    double imgOpacity = 1.0;

    final bgPr = _directChild(bgElem, 'bgPr');
    if (bgPr != null) {
      final fill = _parseFill(bgPr, themeColors);
      bgColor = fill.color;
      bgGradient = fill.gradient;
      final blipFill = _directChild(bgPr, 'blipFill');
      if (blipFill != null) {
        final blip = _directChild(blipFill, 'blip');
        if (blip != null) {
          final rEmbed = blip.getAttribute('r:embed');
          if (rEmbed != null && mediaMap.containsKey(rEmbed)) {
            bgImage = _loadMediaBytes(archive, mediaMap[rEmbed]!, mediaCache);
          }
          imgOpacity = _parseBlipOpacity(blip);
        }
        final crop = _parseSrcRect(blipFill);
        cropL = crop.$1;
        cropT = crop.$2;
        cropR = crop.$3;
        cropB = crop.$4;
      }
    }

    if (bgColor == null && bgGradient == null) {
      final bgRef = _directChild(bgElem, 'bgRef');
      if (bgRef != null && bgRef.getAttribute('idx') != '0') {
        bgColor = _parseRawColor(bgRef, themeColors);
      }
    }

    return _BackgroundData(
      color: bgColor,
      gradient: bgGradient,
      image: bgImage,
      cropLeft: cropL,
      cropTop: cropT,
      cropRight: cropR,
      cropBottom: cropB,
      imageOpacity: imgOpacity,
    );
  }

  static Map<String, String> _readRelsMediaAndMaster(
    Archive archive,
    String xmlPath, {
    required void Function(String masterPath) onMasterFound,
  }) {
    final mediaMap = <String, String>{};
    final relsFile = archive.findFile(_relsPathFor(xmlPath));
    if (relsFile == null) return mediaMap;

    try {
      final relsXml = EncodingUtils.decodeDocumentBytes(relsFile.content as List<int>);
      final relsDoc = XmlDocument.parse(relsXml);
      final baseDir = _dirOf(xmlPath);
      for (final rel in relsDoc.findAllElements('Relationship')) {
        final id = rel.getAttribute('Id');
        final target = rel.getAttribute('Target');
        final type = rel.getAttribute('Type') ?? '';
        if (id == null || target == null) continue;
        if (type.contains('slideMaster') || target.contains('slideMaster')) {
          onMasterFound(_normalizePptTarget(baseDir, target));
        } else if (target.contains('media/')) {
          mediaMap[id] = _normalizePptTarget(baseDir, target);
        }
      }
    } catch (_) {}
    return mediaMap;
  }

  static _LayoutTemplate? _loadLayoutTemplate({
    required String layoutPath,
    required Archive archive,
    required Map<String, Color> themeColors,
    required Map<String, String> themeFonts,
    required int slideWidthEmu,
    required int slideHeightEmu,
    required Map<String, Uint8List> mediaCache,
    required Map<String, _LayoutTemplate> masterCache,
    required Map<String, _LayoutTemplate> layoutCache,
  }) {
    final existing = layoutCache[layoutPath];
    if (existing != null) return existing;

    final layoutFile = archive.findFile(layoutPath);
    if (layoutFile == null) return null;

    String? masterPath;
    final layoutMediaMap = _readRelsMediaAndMaster(
      archive,
      layoutPath,
      onMasterFound: (p) => masterPath = p,
    );

    _LayoutTemplate? masterTemplate;
    if (masterPath != null) {
      masterTemplate = masterCache[masterPath];
      if (masterTemplate == null) {
        final masterFile = archive.findFile(masterPath!);
        if (masterFile != null) {
          try {
            final masterMediaMap = _readRelsMediaAndMaster(
              archive,
              masterPath!,
              onMasterFound: (_) {},
            );
            final masterDoc = XmlDocument.parse(
              EncodingUtils.decodeDocumentBytes(masterFile.content as List<int>),
            );
            masterTemplate = _parseTemplateDoc(
              doc: masterDoc,
              archive: archive,
              mediaMap: masterMediaMap,
              mediaCache: mediaCache,
              themeColors: themeColors,
              themeFonts: themeFonts,
              slideWidthEmu: slideWidthEmu,
              slideHeightEmu: slideHeightEmu,
            );
            masterCache[masterPath!] = masterTemplate;
          } catch (_) {}
        }
      }
    }

    try {
      final layoutDoc = XmlDocument.parse(
        EncodingUtils.decodeDocumentBytes(layoutFile.content as List<int>),
      );
      final parsedLayout = _parseTemplateDoc(
        doc: layoutDoc,
        archive: archive,
        mediaMap: layoutMediaMap,
        mediaCache: mediaCache,
        themeColors: themeColors,
        themeFonts: themeFonts,
        slideWidthEmu: slideWidthEmu,
        slideHeightEmu: slideHeightEmu,
        parent: masterTemplate,
      );
      layoutCache[layoutPath] = parsedLayout;
      return parsedLayout;
    } catch (_) {
      return masterTemplate;
    }
  }

  static _LayoutTemplate _parseTemplateDoc({
    required XmlDocument doc,
    required Archive archive,
    required Map<String, String> mediaMap,
    required Map<String, Uint8List> mediaCache,
    required Map<String, Color> themeColors,
    required Map<String, String> themeFonts,
    required int slideWidthEmu,
    required int slideHeightEmu,
    _LayoutTemplate? parent,
  }) {
    final colorMap = _parseColorMapOverride(
      doc,
      fallback: parent?.colorMap ?? _parseMasterColorMap(doc),
    );
    final effectiveTheme = _applyColorMap(themeColors, colorMap);

    // Parse slideMaster <p:txStyles> if present
    var titleStyles = parent?.titleStyles ?? const <int, _TextLevelStyle>{};
    var bodyStyles = parent?.bodyStyles ?? const <int, _TextLevelStyle>{};
    var otherStyles = parent?.otherStyles ?? const <int, _TextLevelStyle>{};

    final txStyles = doc.findAllElements('p:txStyles').firstOrNull ??
        doc.findAllElements('txStyles').firstOrNull;
    if (txStyles != null) {
      final titleElem = _directChild(txStyles, 'titleStyle');
      if (titleElem != null) {
        titleStyles = _parseListStyle(titleElem, effectiveTheme, themeFonts);
      }
      final bodyElem = _directChild(txStyles, 'bodyStyle');
      if (bodyElem != null) {
        bodyStyles = _parseListStyle(bodyElem, effectiveTheme, themeFonts);
      }
      final otherElem = _directChild(txStyles, 'otherStyle');
      if (otherElem != null) {
        otherStyles = _parseListStyle(otherElem, effectiveTheme, themeFonts);
      }
    }

    final bg = _parseBackground(
      doc: doc,
      archive: archive,
      mediaMap: mediaMap,
      mediaCache: mediaCache,
      themeColors: effectiveTheme,
    );

    final byTypeAndIdx = <String, _PlaceholderTemplate>{
      ...?parent?.byTypeAndIdx,
    };
    final byType = <String, _PlaceholderTemplate>{
      ...?parent?.byType,
    };

    for (final sp in doc.findAllElements('p:sp')) {
      final ph = sp.findAllElements('p:ph').firstOrNull ??
          sp.findAllElements('ph').firstOrNull;
      if (ph == null) continue;

      final phType = ph.getAttribute('type') ?? 'body';
      final phIdx = ph.getAttribute('idx');

      final spPr = _directChild(sp, 'spPr');
      final xfrm = _parseTransform(
        spPr: spPr,
        slideWidthEmu: slideWidthEmu,
        slideHeightEmu: slideHeightEmu,
      );

      _ParsedFill fill = const _ParsedFill();
      Color? borderColor;
      double borderWidth = 0.0;
      String? presetGeometry;
      Map<String, double> adjustValues = const {};
      List<SlideCustomPath>? customPaths;
      double cornerRadiusRatio = 0.0;
      bool isCircle = false;

      if (spPr != null) {
        fill = _parseFill(spPr, effectiveTheme);
        final ln = _directChild(spPr, 'ln');
        if (ln != null) {
          final lnFill = _parseFill(ln, effectiveTheme);
          if (!lnFill.explicitNoFill) {
            borderColor = lnFill.color;
            final wAttr = ln.getAttribute('w');
            if (wAttr != null) {
              final emuW = int.tryParse(wAttr) ?? 0;
              borderWidth = (emuW / 12700.0).clamp(0.5, 12.0);
            } else if (borderColor != null) {
              borderWidth = 1.0;
            }
          }
        }
        final geom = _parsePresetGeometry(spPr);
        presetGeometry = geom.$1;
        adjustValues = geom.$2;
        if (presetGeometry == 'roundRect') {
          cornerRadiusRatio =
              PresentationGeometry.roundRectCornerRatio(adjustValues);
        } else if (presetGeometry == 'ellipse') {
          isCircle = true;
        }
        customPaths = PresentationGeometry.parseCustomGeometry(
          spPr,
          fallbackWidthEmu: xfrm?.rawWidthEmu ?? 100000,
          fallbackHeightEmu: xfrm?.rawHeightEmu ?? 100000,
        );
      }

      // Check <p:style> fillRef/lnRef on template placeholder
      final styleElem = _directChild(sp, 'style');
      if (styleElem != null) {
        if (!fill.explicitNoFill && fill.color == null && fill.gradient == null) {
          final fillRef = _directChild(styleElem, 'fillRef');
          if (fillRef != null && fillRef.getAttribute('idx') != '0') {
            final c = _parseRawColor(fillRef, effectiveTheme);
            if (c != null) fill = _ParsedFill(color: c);
          }
        }
        if (borderColor == null) {
          final ln = spPr != null ? _directChild(spPr, 'ln') : null;
          final lnHasNoFill = ln != null && _directChild(ln, 'noFill') != null;
          if (!lnHasNoFill) {
            final lnRef = _directChild(styleElem, 'lnRef');
            if (lnRef != null && lnRef.getAttribute('idx') != '0') {
              borderColor = _parseRawColor(lnRef, effectiveTheme);
              if (borderColor != null && borderWidth <= 0) {
                borderWidth = 1.0;
              }
            }
          }
        }
      }

      final txBody = _directChild(sp, 'txBody');
      Alignment? verticalAlignment;
      EdgeInsets? bodyPadding;
      bool? wrapText;
      Map<int, _TextLevelStyle> levelStyles = const {};
      if (txBody != null) {
        final bodyPr = _directChild(txBody, 'bodyPr');
        if (bodyPr != null) {
          final anchor = bodyPr.getAttribute('anchor');
          if (anchor == 'ctr') {
            verticalAlignment = Alignment.centerLeft;
          } else if (anchor == 'b') {
            verticalAlignment = Alignment.bottomLeft;
          } else if (anchor == 't') {
            verticalAlignment = Alignment.topLeft;
          }
          final wrapAttr = bodyPr.getAttribute('wrap');
          if (wrapAttr == 'none') {
            wrapText = false;
          } else if (wrapAttr == 'square') {
            wrapText = true;
          }
          if (bodyPr.getAttribute('lIns') != null ||
              bodyPr.getAttribute('tIns') != null ||
              bodyPr.getAttribute('rIns') != null ||
              bodyPr.getAttribute('bIns') != null) {
            bodyPadding = EdgeInsets.fromLTRB(
              _parseInsetPt(bodyPr.getAttribute('lIns'), 7.2),
              _parseInsetPt(bodyPr.getAttribute('tIns'), 3.6),
              _parseInsetPt(bodyPr.getAttribute('rIns'), 7.2),
              _parseInsetPt(bodyPr.getAttribute('bIns'), 3.6),
            );
          }
        }
        final lstStyle = _directChild(txBody, 'lstStyle');
        if (lstStyle != null) {
          levelStyles = _parseListStyle(lstStyle, effectiveTheme, themeFonts);
        }
      }

      final inherited = parent?.lookup(phType, phIdx);
      final mergedLevels = <int, _TextLevelStyle>{
        ...?inherited?.levelStyles,
      };
      for (final entry in levelStyles.entries) {
        mergedLevels[entry.key] =
            mergedLevels[entry.key]?.merge(entry.value) ?? entry.value;
      }

      double? defaultFontSize = mergedLevels[0]?.fontSize;
      Color? defaultFontColor = mergedLevels[0]?.fontColor;
      bool? defaultBold = mergedLevels[0]?.bold;
      if (defaultFontSize == null || defaultFontColor == null || defaultBold == null) {
        final defRPr = sp.findAllElements('a:defRPr').firstOrNull ??
            sp.findAllElements('defRPr').firstOrNull;
        if (defRPr != null) {
          final parsed = _parseRPrStyle(defRPr, effectiveTheme, themeFonts);
          defaultFontSize ??= parsed.fontSize;
          defaultFontColor ??= parsed.fontColor;
          defaultBold ??= parsed.bold;
        }
      }

      final bool noFill = fill.explicitNoFill;
      final tpl = _PlaceholderTemplate(
        rect: xfrm?.rect ?? inherited?.rect,
        rotation: xfrm?.rotation ?? inherited?.rotation ?? 0.0,
        flipH: xfrm?.flipH ?? inherited?.flipH ?? false,
        flipV: xfrm?.flipV ?? inherited?.flipV ?? false,
        explicitNoFill: noFill,
        fillColor: noFill ? null : (fill.color ?? inherited?.fillColor),
        fillGradient: noFill ? null : (fill.gradient ?? inherited?.fillGradient),
        borderColor: borderColor ?? inherited?.borderColor,
        borderWidth: borderWidth > 0 ? borderWidth : (inherited?.borderWidth ?? 0.0),
        presetGeometry: presetGeometry ?? inherited?.presetGeometry,
        adjustValues: adjustValues.isNotEmpty ? adjustValues : (inherited?.adjustValues ?? const {}),
        customPaths: customPaths ?? inherited?.customPaths,
        cornerRadiusRatio: cornerRadiusRatio > 0 ? cornerRadiusRatio : (inherited?.cornerRadiusRatio ?? 0.0),
        isCircle: isCircle || (inherited?.isCircle ?? false),
        verticalAlignment: verticalAlignment ?? inherited?.verticalAlignment,
        padding: bodyPadding ?? inherited?.padding,
        wrapText: wrapText ?? inherited?.wrapText,
        levelStyles: mergedLevels,
        defaultFontSize: defaultFontSize ?? inherited?.defaultFontSize,
        defaultFontColor: defaultFontColor ?? inherited?.defaultFontColor,
        defaultBold: defaultBold ?? inherited?.defaultBold,
      );

      if (phIdx != null) {
        byTypeAndIdx['$phType#$phIdx'] = tpl;
      }
      byType[phType] = tpl;
    }

    // Extract non-placeholder background chrome/logos from master & layout
    final sldLayoutElem = doc.findAllElements('p:sldLayout').firstOrNull ??
        doc.findAllElements('sldLayout').firstOrNull;
    final showParentMasterShapes =
        sldLayoutElem?.getAttribute('showMasterSp') != '0';
    final rawDecor = <SlideElement>[];
    final templateSpTree = doc.findAllElements('p:spTree').firstOrNull ??
        doc.findAllElements('spTree').firstOrNull;
    if (templateSpTree != null) {
      _parseShapeContainer(
        container: templateSpTree,
        archive: archive,
        mediaMap: mediaMap,
        mediaCache: mediaCache,
        themeColors: effectiveTheme,
        themeFonts: themeFonts,
        slideWidthEmu: slideWidthEmu,
        slideHeightEmu: slideHeightEmu,
        elementsOut: rawDecor,
        imagesOut: <Uint8List>[],
        skipPlaceholders: true,
        forceBackgroundDecor: true,
      );
    }

    final decorativeElements = <SlideElement>[
      if (showParentMasterShapes && parent != null)
        ...parent.decorativeElements,
      ...rawDecor,
    ];

    final bool hasOwnBg =
        bg.color != null || bg.gradient != null || bg.image != null;
    return _LayoutTemplate(
      backgroundColor: hasOwnBg ? bg.color : parent?.backgroundColor,
      backgroundGradient: hasOwnBg ? bg.gradient : parent?.backgroundGradient,
      backgroundImage: bg.image ?? parent?.backgroundImage,
      backgroundCropLeft: bg.image != null
          ? bg.cropLeft
          : (parent?.backgroundCropLeft ?? 0.0),
      backgroundCropTop: bg.image != null
          ? bg.cropTop
          : (parent?.backgroundCropTop ?? 0.0),
      backgroundCropRight: bg.image != null
          ? bg.cropRight
          : (parent?.backgroundCropRight ?? 0.0),
      backgroundCropBottom: bg.image != null
          ? bg.cropBottom
          : (parent?.backgroundCropBottom ?? 0.0),
      backgroundImageOpacity: bg.image != null
          ? bg.imageOpacity
          : (parent?.backgroundImageOpacity ?? 1.0),
      colorMap: colorMap,
      titleStyles: titleStyles,
      bodyStyles: bodyStyles,
      otherStyles: otherStyles,
      byTypeAndIdx: byTypeAndIdx,
      byType: byType,
      decorativeElements: decorativeElements,
    );
  }

  /// Extracts formatted speaker notes paragraphs from `ppt/notesSlides/notesSlideN.xml`.
  static List<SlideParagraph> _parseNotesSlide({
    required Archive archive,
    required String notesPath,
    required Map<String, Color> themeColors,
  }) {
    final notesFile = archive.findFile(notesPath);
    if (notesFile == null) return const [];

    try {
      final xml = EncodingUtils.decodeDocumentBytes(notesFile.content as List<int>);
      final doc = XmlDocument.parse(xml);
      final notesParagraphs = <SlideParagraph>[];

      for (final sp in doc.findAllElements('p:sp')) {
        final ph = sp.findAllElements('p:ph').firstOrNull ??
            sp.findAllElements('ph').firstOrNull;
        final phType = ph?.getAttribute('type');
        // Exclude slide thumbnail, slide number, header, footer, and date placeholders
        if (phType == 'sldImg' ||
            phType == 'sldNum' ||
            phType == 'hdr' ||
            phType == 'ftr' ||
            phType == 'dt') {
          continue;
        }

        final txBody = sp.findAllElements('p:txBody').firstOrNull ??
            sp.findAllElements('txBody').firstOrNull;
        if (txBody == null) continue;

        for (final p in txBody.findAllElements('a:p')) {
          final pPr = p.findAllElements('a:pPr').firstOrNull ??
              p.findAllElements('pPr').firstOrNull;
          TextAlign alignment = TextAlign.left;
          bool isBullet = false;
          String? bulletChar;

          if (pPr != null) {
            final algn = pPr.getAttribute('algn');
            if (algn == 'ctr') {
              alignment = TextAlign.center;
            } else if (algn == 'r') {
              alignment = TextAlign.right;
            } else if (algn == 'just') {
              alignment = TextAlign.justify;
            }

            final buChar = pPr.findAllElements('a:buChar').firstOrNull ??
                pPr.findAllElements('buChar').firstOrNull;
            if (buChar != null) {
              isBullet = true;
              bulletChar = buChar.getAttribute('char') ?? '•';
            } else if (pPr.findAllElements('a:buNone').isEmpty &&
                pPr.getAttribute('lvl') != null) {
              isBullet = true;
              bulletChar = '•';
            }
          }

          final spans = <SlideTextSpan>[];
          for (final childNode in p.children.whereType<XmlElement>()) {
            final nodeName = childNode.name.local;
            if (nodeName == 'r' || nodeName == 'fld') {
              if (nodeName == 'fld') {
                final fldType = childNode.getAttribute('type') ?? '';
                if (fldType.contains('slidenum')) continue;
              }
              final rPr = childNode.findAllElements('a:rPr').firstOrNull ??
                  childNode.findAllElements('rPr').firstOrNull;
              final t = childNode.findAllElements('a:t').firstOrNull ??
                  childNode.findAllElements('t').firstOrNull;
              final text = t?.innerText ?? '';
              if (text.isEmpty) continue;

              double fontSize = 15.0;
              bool bold = false;
              bool italic = false;
              bool underline = false;
              Color? fontColor;

              if (rPr != null) {
                final sz = int.tryParse(rPr.getAttribute('sz') ?? '');
                if (sz != null && sz > 0) fontSize = sz / 100.0;
                final b = rPr.getAttribute('b');
                if (b != null) bold = b == '1' || b == 'true';
                final i = rPr.getAttribute('i');
                if (i != null) italic = i == '1' || i == 'true';
                final u = rPr.getAttribute('u');
                if (u != null && u != 'none') underline = true;
                fontColor = _parseColorFromParent(rPr, themeColors);
              }

              spans.add(
                SlideTextSpan(
                  text: text,
                  fontSize: fontSize,
                  fontColor: fontColor,
                  bold: bold,
                  italic: italic,
                  underline: underline,
                ),
              );
            } else if (nodeName == 'br') {
              spans.add(const SlideTextSpan(text: '\n'));
            }
          }

          if (spans.isNotEmpty &&
              spans.map((s) => s.text).join().trim().isNotEmpty) {
            notesParagraphs.add(
              SlideParagraph(
                spans: spans,
                alignment: alignment,
                isBullet: isBullet,
                bulletChar: bulletChar,
              ),
            );
          }
        }
      }

      return notesParagraphs;
    } catch (_) {
      return const [];
    }
  }

  static String? _extractShapeId(XmlElement element, String nvContainerTag) {
    final nv = element.findElements(nvContainerTag).firstOrNull ??
        element.findElements(nvContainerTag.replaceFirst('p:', '')).firstOrNull;
    final cNvPr = nv?.findElements('p:cNvPr').firstOrNull ??
        nv?.findElements('cNvPr').firstOrNull ??
        element.findAllElements('p:cNvPr').firstOrNull ??
        element.findAllElements('cNvPr').firstOrNull;
    return cNvPr?.getAttribute('id');
  }

  /// Parses all children of a container (spTree or grpSp) in z-order.
  static void _parseShapeContainer({
    required XmlElement container,
    required Archive archive,
    required Map<String, String> mediaMap,
    required Map<String, Uint8List> mediaCache,
    required Map<String, Color> themeColors,
    required Map<String, String> themeFonts,
    required int slideWidthEmu,
    required int slideHeightEmu,
    required List<SlideElement> elementsOut,
    required List<Uint8List> imagesOut,
    _LayoutTemplate? layoutTemplate,
    _TransformContext? transformContext,
    String? groupShapeId,
    int? fallbackIndex,
    bool skipPlaceholders = false,
    bool forceBackgroundDecor = false,
  }) {
    int autoFlowIndex = fallbackIndex ?? 0;

    for (final child in container.children.whereType<XmlElement>()) {
      final name = child.name.local;

      if (name == 'pic') {
        // ------------------ PICTURE ------------------
        final shapeId = _extractShapeId(child, 'p:nvPicPr');
        final spPr = _directChild(child, 'spPr');
        final xfrm = _parseTransform(
          spPr: spPr,
          slideWidthEmu: slideWidthEmu,
          slideHeightEmu: slideHeightEmu,
          transformContext: transformContext,
        );

        final blipFill = _directChild(child, 'blipFill');
        final blip = blipFill != null
            ? _directChild(blipFill, 'blip')
            : (child.findAllElements('a:blip').firstOrNull ??
                child.findAllElements('blip').firstOrNull);
        Uint8List? imgBytes;
        if (blip != null) {
          final rEmbed = blip.getAttribute('r:embed');
          if (rEmbed != null && mediaMap.containsKey(rEmbed)) {
            imgBytes = _loadMediaBytes(archive, mediaMap[rEmbed]!, mediaCache);
            if (imgBytes != null) {
              imagesOut.add(imgBytes);
            }
          }
        }

        if (imgBytes != null) {
          final rect = xfrm?.rect ??
              _fallbackRectForIndex(autoFlowIndex++, isImage: true);
          final rot = xfrm?.rotation ?? 0.0;
          final crop = blipFill != null
              ? _parseSrcRect(blipFill)
              : (0.0, 0.0, 0.0, 0.0);
          final opacity = blip != null ? _parseBlipOpacity(blip) : 1.0;

          String? presetGeometry;
          Map<String, double> adjustValues = const {};
          List<SlideCustomPath>? customPaths;
          double cornerRadiusRatio = 0.0;
          Color? borderColor;
          double borderWidth = 0.0;

          if (spPr != null) {
            final geom = _parsePresetGeometry(spPr);
            presetGeometry = geom.$1;
            adjustValues = geom.$2;
            if (presetGeometry == 'roundRect') {
              cornerRadiusRatio =
                  PresentationGeometry.roundRectCornerRatio(adjustValues);
            }
            customPaths = PresentationGeometry.parseCustomGeometry(
              spPr,
              fallbackWidthEmu: xfrm?.rawWidthEmu ?? 100000,
              fallbackHeightEmu: xfrm?.rawHeightEmu ?? 100000,
            );
            final ln = _directChild(spPr, 'ln');
            if (ln != null) {
              final lnFill = _parseFill(ln, themeColors);
              if (!lnFill.explicitNoFill) {
                borderColor = lnFill.color;
                final wAttr = ln.getAttribute('w');
                if (wAttr != null) {
                  final emuW = int.tryParse(wAttr) ?? 0;
                  borderWidth = (emuW / 12700.0).clamp(0.5, 12.0);
                } else if (borderColor != null) {
                  borderWidth = 1.0;
                }
              }
            }
          }

          elementsOut.add(
            SlidePictureElement(
              x: rect.left,
              y: rect.top,
              width: rect.width,
              height: rect.height,
              rotation: rot,
              flipH: xfrm?.flipH ?? false,
              flipV: xfrm?.flipV ?? false,
              shapeId: forceBackgroundDecor ? null : shapeId,
              groupShapeId: forceBackgroundDecor ? null : groupShapeId,
              isBackgroundDecor: forceBackgroundDecor,
              imageBytes: imgBytes,
              cornerRadiusRatio: cornerRadiusRatio,
              cropLeft: crop.$1,
              cropTop: crop.$2,
              cropRight: crop.$3,
              cropBottom: crop.$4,
              opacity: opacity,
              presetGeometry: presetGeometry,
              adjustValues: adjustValues,
              customPaths: customPaths,
              borderColor: borderColor,
              borderWidth: borderWidth,
            ),
          );
        }
      } else if (name == 'sp' || name == 'cxnSp') {
        // ------------------ SHAPE / CONNECTOR / TEXT ------------------
        final shapeId = _extractShapeId(
          child,
          name == 'cxnSp' ? 'p:nvCxnSpPr' : 'p:nvSpPr',
        );
        final spPr = _directChild(child, 'spPr');
        final txBody = _directChild(child, 'txBody');
        final styleElem = _directChild(child, 'style');

        final ph = child.findAllElements('p:ph').firstOrNull ??
            child.findAllElements('ph').firstOrNull;
        final isPlaceholder = ph != null;
        if (skipPlaceholders && isPlaceholder) continue;
        final phType = ph?.getAttribute('type') ?? (isPlaceholder ? 'body' : null);
        final phIdx = ph?.getAttribute('idx');
        final phTemplate = isPlaceholder ? layoutTemplate?.lookup(phType, phIdx) : null;

        final isTitle = phType == 'title' || phType == 'ctrTitle';

        final xfrm = _parseTransform(
          spPr: spPr,
          slideWidthEmu: slideWidthEmu,
          slideHeightEmu: slideHeightEmu,
          transformContext: transformContext,
        );

        _ParsedFill fill = const _ParsedFill();
        Color? borderColor;
        double borderWidth = 0.0;
        double borderRadius = 0.0;
        double cornerRadiusRatio = 0.0;
        bool isCircle = false;
        String? presetGeometry;
        Map<String, double> adjustValues = const {};
        List<SlideCustomPath>? customPaths;
        SlideLineEnd? headEnd;
        SlideLineEnd? tailEnd;
        Uint8List? shapeBlipBytes;

        if (spPr != null) {
          final geom = _parsePresetGeometry(spPr);
          presetGeometry = geom.$1;
          adjustValues = geom.$2;
          if (presetGeometry == 'roundRect') {
            cornerRadiusRatio =
                PresentationGeometry.roundRectCornerRatio(adjustValues);
          } else if (presetGeometry == 'ellipse') {
            isCircle = true;
          }

          customPaths = PresentationGeometry.parseCustomGeometry(
            spPr,
            fallbackWidthEmu: xfrm?.rawWidthEmu ?? 100000,
            fallbackHeightEmu: xfrm?.rawHeightEmu ?? 100000,
          );

          fill = _parseFill(spPr, themeColors);
          final blipFill = _directChild(spPr, 'blipFill');
          final blip = blipFill != null ? _directChild(blipFill, 'blip') : null;
          if (blip != null) {
            final rEmbed = blip.getAttribute('r:embed');
            if (rEmbed != null && mediaMap.containsKey(rEmbed)) {
              shapeBlipBytes = _loadMediaBytes(archive, mediaMap[rEmbed]!, mediaCache);
              if (shapeBlipBytes != null) {
                imagesOut.add(shapeBlipBytes);
              }
            }
          }

          final ln = _directChild(spPr, 'ln');
          if (ln != null) {
            final lnFill = _parseFill(ln, themeColors);
            if (!lnFill.explicitNoFill) {
              borderColor = lnFill.color;
              final wAttr = ln.getAttribute('w');
              if (wAttr != null) {
                final emuW = int.tryParse(wAttr) ?? 0;
                borderWidth = (emuW / 12700.0).clamp(0.5, 12.0);
              } else if (borderColor != null) {
                borderWidth = 1.0;
              }
            }
            headEnd = SlideLineEnd.fromXml(_directChild(ln, 'headEnd'));
            tailEnd = SlideLineEnd.fromXml(_directChild(ln, 'tailEnd'));
          }
        }

        // Inherit preset geometry from placeholder template if not overridden
        if (presetGeometry == null && customPaths == null && phTemplate != null) {
          presetGeometry = phTemplate.presetGeometry;
          adjustValues = phTemplate.adjustValues;
          customPaths = phTemplate.customPaths;
          cornerRadiusRatio = phTemplate.cornerRadiusRatio;
          isCircle = phTemplate.isCircle;
        }

        final bool isOpenStroke =
            PresentationGeometry.isOpenStrokePreset(presetGeometry);

        // Style fallback (<p:style><a:fillRef> / <a:lnRef> / <a:fontRef>)
        Color? styleFontColor;
        if (styleElem != null) {
          if (!isOpenStroke &&
              !fill.explicitNoFill &&
              fill.color == null &&
              fill.gradient == null &&
              shapeBlipBytes == null) {
            final fillRef = _directChild(styleElem, 'fillRef');
            if (fillRef != null && fillRef.getAttribute('idx') != '0') {
              final c = _parseRawColor(fillRef, themeColors);
              if (c != null) fill = _ParsedFill(color: c);
            }
          }
          final ln = spPr != null ? _directChild(spPr, 'ln') : null;
          final lnHasNoFill = ln != null && _directChild(ln, 'noFill') != null;
          if (!lnHasNoFill && borderColor == null) {
            final lnRef = _directChild(styleElem, 'lnRef');
            if (lnRef != null && lnRef.getAttribute('idx') != '0') {
              borderColor = _parseRawColor(lnRef, themeColors);
              if (borderColor != null && borderWidth <= 0) {
                borderWidth = 1.0;
              }
            }
          }
          final fontRef = _directChild(styleElem, 'fontRef');
          if (fontRef != null && fontRef.getAttribute('idx') != 'none') {
            styleFontColor = _parseRawColor(fontRef, themeColors);
          }
        }

        Color? fillColor = isOpenStroke || fill.explicitNoFill ? null : fill.color;
        Gradient? fillGradient =
            isOpenStroke || fill.explicitNoFill ? null : fill.gradient;

        if (!isOpenStroke &&
            !fill.explicitNoFill &&
            fillColor == null &&
            fillGradient == null &&
            phTemplate != null &&
            !phTemplate.explicitNoFill) {
          fillColor = phTemplate.fillColor;
          fillGradient = phTemplate.fillGradient;
        }

        if (borderColor == null && phTemplate?.borderColor != null) {
          borderColor = phTemplate!.borderColor;
          borderWidth = phTemplate.borderWidth;
        }

        // Open connectors/lines with <a:ln> but no explicit color/width still get default width if colored
        if (isOpenStroke && borderColor != null && borderWidth <= 0) {
          borderWidth = 1.0;
        }

        // Parse paragraphs & text style inheritance
        final paragraphs = <SlideParagraph>[];
        Alignment verticalAlignment =
            phTemplate?.verticalAlignment ?? Alignment.topLeft;
        EdgeInsets bodyPadding = phTemplate?.padding ??
            const EdgeInsets.symmetric(horizontal: 7.2, vertical: 3.6);
        bool wrapText = phTemplate?.wrapText ?? true;
        double textScale = 1.0;

        if (txBody != null) {
          final bodyPr = _directChild(txBody, 'bodyPr');
          if (bodyPr != null) {
            final anchor = bodyPr.getAttribute('anchor');
            if (anchor == 'ctr') {
              verticalAlignment = Alignment.centerLeft;
            } else if (anchor == 'b') {
              verticalAlignment = Alignment.bottomLeft;
            } else if (anchor == 't') {
              verticalAlignment = Alignment.topLeft;
            }

            final wrapAttr = bodyPr.getAttribute('wrap');
            if (wrapAttr == 'none') {
              wrapText = false;
            } else if (wrapAttr == 'square') {
              wrapText = true;
            }

            bodyPadding = EdgeInsets.fromLTRB(
              _parseInsetPt(bodyPr.getAttribute('lIns'), bodyPadding.left),
              _parseInsetPt(bodyPr.getAttribute('tIns'), bodyPadding.top),
              _parseInsetPt(bodyPr.getAttribute('rIns'), bodyPadding.right),
              _parseInsetPt(bodyPr.getAttribute('bIns'), bodyPadding.bottom),
            );

            final normAutofit = _directChild(bodyPr, 'normAutofit');
            if (normAutofit != null) {
              final fsAttr = normAutofit.getAttribute('fontScale');
              final fsInt = fsAttr != null ? int.tryParse(fsAttr) : null;
              if (fsInt != null && fsInt > 0) {
                textScale = (fsInt / 100000.0).clamp(0.35, 1.0);
              }
            }
          }

          final lstStyleElem = _directChild(txBody, 'lstStyle');
          final shapeLevelStyles = lstStyleElem != null
              ? _parseListStyle(lstStyleElem, themeColors, themeFonts)
              : const <int, _TextLevelStyle>{};
          final masterStyles = isPlaceholder
              ? (layoutTemplate?.masterStylesFor(phType) ?? const <int, _TextLevelStyle>{})
              : const <int, _TextLevelStyle>{};

          for (final p in _directChildren(txBody, 'p')) {
            final pPr = _directChild(p, 'pPr');
            final lvl = int.tryParse(pPr?.getAttribute('lvl') ?? '0') ?? 0;

            var levelStyle = const _TextLevelStyle();
            if (masterStyles[lvl] != null) {
              levelStyle = levelStyle.merge(masterStyles[lvl]);
            }
            if (phTemplate?.levelStyles[lvl] != null) {
              levelStyle = levelStyle.merge(phTemplate!.levelStyles[lvl]);
            } else if (lvl == 0 && phTemplate != null) {
              levelStyle = levelStyle.merge(_TextLevelStyle(
                fontSize: phTemplate.defaultFontSize,
                fontColor: phTemplate.defaultFontColor,
                bold: phTemplate.defaultBold,
              ));
            }
            if (shapeLevelStyles[lvl] != null) {
              levelStyle = levelStyle.merge(shapeLevelStyles[lvl]);
            }

            TextAlign alignment = levelStyle.alignment ?? TextAlign.left;
            bool isBullet = false;
            String? bulletChar;
            double marginLeft = levelStyle.marginLeft ?? 0.0;
            double firstLineIndent = levelStyle.firstLineIndent ?? 0.0;
            double spaceBefore = levelStyle.spaceBefore ?? 0.0;
            double spaceAfter = levelStyle.spaceAfter ?? 0.0;
            double? lineSpacing = levelStyle.lineSpacing;
            XmlElement? defRPr;

            if (pPr != null) {
              defRPr = _directChild(pPr, 'defRPr');
              final algn = pPr.getAttribute('algn');
              if (algn == 'ctr') {
                alignment = TextAlign.center;
              } else if (algn == 'r') {
                alignment = TextAlign.right;
              } else if (algn == 'just') {
                alignment = TextAlign.justify;
              } else if (algn == 'l') {
                alignment = TextAlign.left;
              }

              final marLAttr = int.tryParse(pPr.getAttribute('marL') ?? '');
              if (marLAttr != null) {
                marginLeft = (marLAttr / 12700.0).clamp(0.0, 200.0);
              }
              final indentAttr = int.tryParse(pPr.getAttribute('indent') ?? '');
              if (indentAttr != null) {
                firstLineIndent = (indentAttr / 12700.0).clamp(-100.0, 100.0);
              }

              final spcBef = _parseSpacingPt(_directChild(pPr, 'spcBef'));
              if (spcBef != null) spaceBefore = spcBef;
              final spcAft = _parseSpacingPt(_directChild(pPr, 'spcAft'));
              if (spcAft != null) spaceAfter = spcAft;
              final lnSpc = _parseLineSpacing(_directChild(pPr, 'lnSpc'));
              if (lnSpc != null) lineSpacing = lnSpc;

              final buChar = _directChild(pPr, 'buChar');
              if (buChar != null) {
                isBullet = true;
                bulletChar = buChar.getAttribute('char') ?? '•';
              } else if (_directChild(pPr, 'buAutoNum') != null) {
                isBullet = true;
                bulletChar = '•';
              } else if (_directChild(pPr, 'buNone') == null &&
                  pPr.getAttribute('lvl') != null) {
                isBullet = true;
                bulletChar = '•';
              }
            }

            final spans = <SlideTextSpan>[];
            for (final childNode in p.children.whereType<XmlElement>()) {
              final nodeName = childNode.name.local;

              if (nodeName == 'r' || nodeName == 'fld') {
                final rPr = _directChild(childNode, 'rPr');
                final t = _directChild(childNode, 't');
                final text = t?.innerText ?? '';
                if (text.isEmpty) continue;

                double fontSize =
                    levelStyle.fontSize ?? (isTitle ? 28.0 : 16.0);
                bool bold = levelStyle.bold ?? isTitle;
                bool italic = levelStyle.italic ?? false;
                bool underline = false;
                Color? fontColor = levelStyle.fontColor ?? styleFontColor;
                String? fontFamily = levelStyle.fontFamily;

                void applyRPr(XmlElement? props) {
                  if (props == null) return;
                  final parsed = _parseRPrStyle(props, themeColors, themeFonts);
                  if (parsed.fontSize != null) fontSize = parsed.fontSize!;
                  if (parsed.bold != null) bold = parsed.bold!;
                  if (parsed.italic != null) italic = parsed.italic!;
                  if (parsed.fontColor != null) fontColor = parsed.fontColor!;
                  if (parsed.fontFamily != null) fontFamily = parsed.fontFamily!;
                  final u = props.getAttribute('u');
                  if (u != null && u != 'none') underline = true;
                }

                applyRPr(defRPr);
                applyRPr(rPr);

                spans.add(
                  SlideTextSpan(
                    text: text,
                    fontSize: fontSize * textScale,
                    fontColor: fontColor,
                    bold: bold,
                    italic: italic,
                    underline: underline,
                    fontFamily: fontFamily,
                  ),
                );
              } else if (nodeName == 'br') {
                spans.add(const SlideTextSpan(text: '\n'));
              }
            }

            if (spans.isNotEmpty) {
              paragraphs.add(
                SlideParagraph(
                  spans: spans,
                  alignment: alignment,
                  isBullet: isBullet,
                  bulletChar: bulletChar,
                  spaceBefore: spaceBefore,
                  spaceAfter: spaceAfter,
                  marginLeft: marginLeft,
                  firstLineIndent: firstLineIndent,
                  lineSpacing: lineSpacing,
                ),
              );
            }
          }
        }

        // Only add if there is visual presence (text or fill or gradient or border or image fill)
        final hasText = paragraphs.any((p) => p.plainText.trim().isNotEmpty);
        final hasVisualBox = fillColor != null ||
            fillGradient != null ||
            borderColor != null ||
            shapeBlipBytes != null;

        if (hasText || hasVisualBox) {
          final rect = xfrm?.rect ??
              phTemplate?.rect ??
              (isTitle
                  ? const Rect.fromLTWH(0.08, 0.08, 0.84, 0.16)
                  : _fallbackRectForIndex(autoFlowIndex++));
          final rot = xfrm?.rotation ?? phTemplate?.rotation ?? 0.0;
          final flipH = xfrm?.flipH ?? phTemplate?.flipH ?? false;
          final flipV = xfrm?.flipV ?? phTemplate?.flipV ?? false;

          if (shapeBlipBytes != null && !hasText) {
            elementsOut.add(
              SlidePictureElement(
                x: rect.left,
                y: rect.top,
                width: rect.width,
                height: rect.height,
                rotation: rot,
                flipH: flipH,
                flipV: flipV,
                borderRadius: borderRadius,
                cornerRadiusRatio: cornerRadiusRatio,
                presetGeometry: presetGeometry,
                adjustValues: adjustValues,
                customPaths: customPaths,
                borderColor: borderColor,
                borderWidth: borderWidth,
                shapeId: forceBackgroundDecor ? null : shapeId,
                groupShapeId: forceBackgroundDecor ? null : groupShapeId,
                isBackgroundDecor: forceBackgroundDecor,
                imageBytes: shapeBlipBytes,
              ),
            );
            continue;
          }

          final isBgDecor = forceBackgroundDecor ||
              (!hasText &&
                  ((rect.width * rect.height >= 0.60) ||
                      (rect.width >= 0.90 && rect.height <= 0.08) ||
                      (rect.height >= 0.90 && rect.width <= 0.08)));

          elementsOut.add(
            SlideShapeElement(
              x: rect.left,
              y: rect.top,
              width: rect.width,
              height: rect.height,
              rotation: rot,
              flipH: flipH,
              flipV: flipV,
              shapeId: forceBackgroundDecor ? null : shapeId,
              groupShapeId: forceBackgroundDecor ? null : groupShapeId,
              isBackgroundDecor: isBgDecor,
              fillColor: fillColor,
              fillGradient: fillGradient,
              borderColor: borderColor,
              borderWidth: borderWidth,
              borderRadius: borderRadius,
              cornerRadiusRatio: cornerRadiusRatio,
              isCircle: isCircle,
              presetGeometry: presetGeometry,
              adjustValues: adjustValues,
              customPaths: customPaths,
              headEnd: headEnd,
              tailEnd: tailEnd,
              backgroundImageBytes: shapeBlipBytes,
              paragraphs: paragraphs,
              verticalAlignment: verticalAlignment,
              isPlaceholder: isPlaceholder,
              padding: bodyPadding,
              wrapText: wrapText,
              textScale: textScale,
            ),
          );
        }
      } else if (name == 'graphicFrame') {
        // ------------------ TABLE / GRAPHIC ------------------
        final shapeId = _extractShapeId(child, 'p:nvGraphicFramePr');
        final xfrm = _parseTransform(
          spPr: child.findAllElements('p:spPr').firstOrNull ?? child.findAllElements('spPr').firstOrNull ?? child,
          slideWidthEmu: slideWidthEmu,
          slideHeightEmu: slideHeightEmu,
          transformContext: transformContext,
        );

        final tbl = child.findAllElements('a:tbl').firstOrNull ?? child.findAllElements('tbl').firstOrNull;
        if (tbl != null) {
          final colWidthRatios = <double>[];
          final tblGrid = tbl.findAllElements('a:tblGrid').firstOrNull ?? tbl.findAllElements('tblGrid').firstOrNull;
          if (tblGrid != null) {
            for (final col in tblGrid.findAllElements('a:gridCol')) {
              final w = int.tryParse(col.getAttribute('w') ?? '') ?? 1;
              colWidthRatios.add(w.toDouble());
            }
          }

          final rows = <List<SlideTableCell>>[];
          for (final tr in tbl.findAllElements('a:tr')) {
            final rowCells = <SlideTableCell>[];
            for (final tc in tr.findAllElements('a:tc')) {
              final tcPr = tc.findAllElements('a:tcPr').firstOrNull ?? tc.findAllElements('tcPr').firstOrNull;
              Color? cellFill;
              if (tcPr != null) {
                cellFill = _parseColorFromParent(tcPr, themeColors);
              }

              final cellParagraphs = <SlideParagraph>[];
              for (final p in tc.findAllElements('a:p')) {
                final spans = <SlideTextSpan>[];
                for (final r in p.findAllElements('a:r')) {
                  final t = r.findAllElements('a:t').firstOrNull?.innerText ?? '';
                  if (t.isNotEmpty) {
                    spans.add(SlideTextSpan(text: t, fontSize: 13.0));
                  }
                }
                if (spans.isNotEmpty) {
                  cellParagraphs.add(SlideParagraph(spans: spans));
                }
              }
              rowCells.add(SlideTableCell(paragraphs: cellParagraphs, fillColor: cellFill));
            }
            if (rowCells.isNotEmpty) rows.add(rowCells);
          }

          if (rows.isNotEmpty) {
            final rect = xfrm?.rect ?? _fallbackRectForIndex(autoFlowIndex++);
            elementsOut.add(
              SlideTableElement(
                x: rect.left,
                y: rect.top,
                width: rect.width,
                height: rect.height,
                rotation: xfrm?.rotation ?? 0.0,
                shapeId: shapeId,
                groupShapeId: groupShapeId,
                rows: rows,
                colWidthRatios: colWidthRatios,
              ),
            );
          }
        }
      } else if (name == 'grpSp') {
        // ------------------ GROUP SHAPES ------------------
        final grpId = _extractShapeId(child, 'p:nvGrpSpPr') ?? groupShapeId;
        final grpSpPr = child.findAllElements('p:grpSpPr').firstOrNull ?? child.findAllElements('grpSpPr').firstOrNull;
        _TransformContext? groupContext;

        if (grpSpPr != null) {
          final xfrm = grpSpPr.findAllElements('a:xfrm').firstOrNull ?? grpSpPr.findAllElements('xfrm').firstOrNull;
          if (xfrm != null) {
            final off = xfrm.findAllElements('a:off').firstOrNull ?? xfrm.findAllElements('off').firstOrNull;
            final ext = xfrm.findAllElements('a:ext').firstOrNull ?? xfrm.findAllElements('ext').firstOrNull;
            final chOff = xfrm.findAllElements('a:chOff').firstOrNull ?? xfrm.findAllElements('chOff').firstOrNull;
            final chExt = xfrm.findAllElements('a:chExt').firstOrNull ?? xfrm.findAllElements('chExt').firstOrNull;

            if (off != null && ext != null) {
              int offX = int.tryParse(off.getAttribute('x') ?? '0') ?? 0;
              int offY = int.tryParse(off.getAttribute('y') ?? '0') ?? 0;
              int extW = int.tryParse(ext.getAttribute('cx') ?? '0') ?? 0;
              int extH = int.tryParse(ext.getAttribute('cy') ?? '0') ?? 0;
              final chOffX = chOff != null
                  ? (int.tryParse(chOff.getAttribute('x') ?? '0') ?? 0)
                  : offX;
              final chOffY = chOff != null
                  ? (int.tryParse(chOff.getAttribute('y') ?? '0') ?? 0)
                  : offY;
              final chExtW = chExt != null
                  ? (int.tryParse(chExt.getAttribute('cx') ?? '0') ?? 0)
                  : extW;
              final chExtH = chExt != null
                  ? (int.tryParse(chExt.getAttribute('cy') ?? '0') ?? 0)
                  : extH;

              if (transformContext != null) {
                offX = transformContext.transformX(offX);
                offY = transformContext.transformY(offY);
                extW = transformContext.transformW(extW);
                extH = transformContext.transformH(extH);
              }

              groupContext = _TransformContext(
                offX: offX,
                offY: offY,
                extW: extW,
                extH: extH,
                chOffX: chOffX,
                chOffY: chOffY,
                chExtW: chExtW,
                chExtH: chExtH,
              );
            }
          }
        }

        // Recurse into group children
        _parseShapeContainer(
          container: child,
          archive: archive,
          mediaMap: mediaMap,
          mediaCache: mediaCache,
          themeColors: themeColors,
          themeFonts: themeFonts,
          slideWidthEmu: slideWidthEmu,
          slideHeightEmu: slideHeightEmu,
          elementsOut: elementsOut,
          imagesOut: imagesOut,
          layoutTemplate: layoutTemplate,
          transformContext: groupContext ?? transformContext,
          groupShapeId: grpId,
          fallbackIndex: autoFlowIndex,
          skipPlaceholders: skipPlaceholders,
          forceBackgroundDecor: forceBackgroundDecor,
        );
      }
    }
  }

  /// Parses 2D position, dimensions, flip, and rotation from `<a:xfrm>`.
  static _ParsedTransform? _parseTransform({
    required XmlElement? spPr,
    required int slideWidthEmu,
    required int slideHeightEmu,
    _TransformContext? transformContext,
  }) {
    if (spPr == null) return null;
    final xfrm = _directChild(spPr, 'xfrm') ??
        spPr.findAllElements('a:xfrm').firstOrNull ??
        spPr.findAllElements('xfrm').firstOrNull;
    if (xfrm == null) return null;

    final off = _directChild(xfrm, 'off') ??
        xfrm.findAllElements('a:off').firstOrNull ??
        xfrm.findAllElements('off').firstOrNull;
    final ext = _directChild(xfrm, 'ext') ??
        xfrm.findAllElements('a:ext').firstOrNull ??
        xfrm.findAllElements('ext').firstOrNull;
    if (off == null || ext == null) return null;

    int x = int.tryParse(off.getAttribute('x') ?? '') ?? 0;
    int y = int.tryParse(off.getAttribute('y') ?? '') ?? 0;
    int w = int.tryParse(ext.getAttribute('cx') ?? '') ?? 0;
    int h = int.tryParse(ext.getAttribute('cy') ?? '') ?? 0;

    if (w <= 0 && h <= 0) return null;
    final rawW = w;
    final rawH = h;
    if (w <= 0) w = 12700; // 1pt vertical line
    if (h <= 0) h = 12700; // 1pt horizontal line

    if (transformContext != null) {
      x = transformContext.transformX(x);
      y = transformContext.transformY(y);
      w = transformContext.transformW(w);
      h = transformContext.transformH(h);
    }

    double rot = 0.0;
    final rotAttr = xfrm.getAttribute('rot');
    if (rotAttr != null) {
      final rotInt = int.tryParse(rotAttr);
      if (rotInt != null) {
        rot = rotInt / 60000.0; // 60,000ths of a degree
      }
    }
    final flipH = xfrm.getAttribute('flipH') == '1' ||
        xfrm.getAttribute('flipH') == 'true';
    final flipV = xfrm.getAttribute('flipV') == '1' ||
        xfrm.getAttribute('flipV') == 'true';

    final normX = (x / slideWidthEmu).clamp(-0.5, 2.0);
    final normY = (y / slideHeightEmu).clamp(-0.5, 2.0);
    final normW = (w / slideWidthEmu).clamp(0.001, 2.0);
    final normH = (h / slideHeightEmu).clamp(0.001, 2.0);

    return _ParsedTransform(
      rect: Rect.fromLTWH(normX, normY, normW, normH),
      rotation: rot,
      flipH: flipH,
      flipV: flipV,
      rawWidthEmu: rawW > 0 ? rawW : w,
      rawHeightEmu: rawH > 0 ? rawH : h,
    );
  }

  /// Fallback rectangle for shapes or images that lack explicit `<a:xfrm>`.
  static Rect _fallbackRectForIndex(int index, {bool isImage = false}) {
    final top = 0.28 + (index * 0.14);
    if (isImage) {
      return Rect.fromLTWH(0.55, top.clamp(0.1, 0.7), 0.38, 0.25);
    }
    return Rect.fromLTWH(0.08, top.clamp(0.1, 0.85), 0.84, 0.12);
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

  static double _parseInsetPt(String? raw, double fallback) {
    if (raw == null) return fallback;
    final emu = int.tryParse(raw);
    if (emu == null) return fallback;
    return (emu / 12700.0).clamp(0.0, 72.0);
  }

  static double? _parseSpacingPt(XmlElement? spcElem) {
    if (spcElem == null) return null;
    final pts = _directChild(spcElem, 'spcPts');
    if (pts != null) {
      final val = int.tryParse(pts.getAttribute('val') ?? '');
      if (val != null) return (val / 100.0).clamp(0.0, 72.0);
    }
    return null;
  }

  static double? _parseLineSpacing(XmlElement? lnSpcElem) {
    if (lnSpcElem == null) return null;
    final pct = _directChild(lnSpcElem, 'spcPct');
    if (pct != null) {
      final val = int.tryParse(pct.getAttribute('val') ?? '');
      if (val != null && val > 0) {
        return (val / 100000.0 * 1.15).clamp(0.7, 3.0);
      }
    }
    return null;
  }

  static (double, double, double, double) _parseSrcRect(XmlElement blipFill) {
    final srcRect = _directChild(blipFill, 'srcRect');
    if (srcRect == null) return (0.0, 0.0, 0.0, 0.0);
    double parseSide(String attr) {
      final raw = int.tryParse(srcRect.getAttribute(attr) ?? '');
      if (raw == null) return 0.0;
      return (raw / 100000.0).clamp(-0.5, 0.9);
    }

    final l = parseSide('l');
    final t = parseSide('t');
    final r = parseSide('r');
    final b = parseSide('b');
    if (l + r >= 0.98 || t + b >= 0.98) return (0.0, 0.0, 0.0, 0.0);
    return (l, t, r, b);
  }

  static double _parseBlipOpacity(XmlElement blip) {
    final alphaModFix = _directChild(blip, 'alphaModFix');
    if (alphaModFix != null) {
      final amt = int.tryParse(alphaModFix.getAttribute('amt') ?? '');
      if (amt != null) return (amt / 100000.0).clamp(0.0, 1.0);
    }
    return 1.0;
  }

  static (String?, Map<String, double>) _parsePresetGeometry(XmlElement spPr) {
    final prstGeom = _directChild(spPr, 'prstGeom');
    if (prstGeom == null) return (null, const {});
    final prst = prstGeom.getAttribute('prst');
    final avLst = _directChild(prstGeom, 'avLst');
    if (avLst == null) return (prst, const {});
    final adj = <String, double>{};
    for (final gd in _directChildren(avLst, 'gd')) {
      final name = gd.getAttribute('name');
      final fmla = gd.getAttribute('fmla');
      if (name != null && fmla != null) {
        final parts = fmla.trim().split(RegExp(r'\s+'));
        if (parts.length >= 2 && parts[0] == 'val') {
          final v = double.tryParse(parts[1]);
          if (v != null) adj[name] = v;
        }
      }
    }
    return (prst, adj);
  }

  static Map<String, String> _parseMasterColorMap(XmlDocument doc) {
    final clrMap = doc.findAllElements('p:clrMap').firstOrNull ??
        doc.findAllElements('clrMap').firstOrNull;
    if (clrMap == null) return const {};
    final map = <String, String>{};
    for (final attr in clrMap.attributes) {
      map[attr.name.local] = attr.value;
    }
    return map;
  }

  static Map<String, String> _parseColorMapOverride(
    XmlDocument doc, {
    required Map<String, String> fallback,
  }) {
    final ovr = doc.findAllElements('p:clrMapOvr').firstOrNull ??
        doc.findAllElements('clrMapOvr').firstOrNull;
    if (ovr == null) return fallback;
    final overrideMapping = _directChild(ovr, 'overrideClrMapping');
    if (overrideMapping == null) return fallback;
    final map = <String, String>{...fallback};
    for (final attr in overrideMapping.attributes) {
      map[attr.name.local] = attr.value;
    }
    return map;
  }

  static Map<String, Color> _applyColorMap(
    Map<String, Color> baseTheme,
    Map<String, String> colorMap,
  ) {
    if (colorMap.isEmpty) return baseTheme;
    final out = <String, Color>{...baseTheme};
    for (final entry in colorMap.entries) {
      final resolved = baseTheme[entry.value];
      if (resolved != null) {
        out[entry.key] = resolved;
      }
    }
    return out;
  }

  static String? _resolveFontFamily(
    String? raw,
    Map<String, String> themeFonts,
  ) {
    if (raw == null || raw.isEmpty) return null;
    if (raw.startsWith('+mj')) return themeFonts['major'];
    if (raw.startsWith('+mn')) return themeFonts['minor'];
    return raw;
  }

  static _TextLevelStyle _parseRPrStyle(
    XmlElement props,
    Map<String, Color> themeColors,
    Map<String, String> themeFonts,
  ) {
    double? fontSize;
    final sz = props.getAttribute('sz');
    if (sz != null) {
      final szInt = int.tryParse(sz);
      if (szInt != null && szInt > 0) fontSize = szInt / 100.0;
    }
    bool? bold;
    final b = props.getAttribute('b');
    if (b != null) bold = b == '1' || b == 'true';
    bool? italic;
    final i = props.getAttribute('i');
    if (i != null) italic = i == '1' || i == 'true';

    final fontColor = _parseColorFromParent(props, themeColors);
    final latin = _directChild(props, 'latin');
    final fontFamily =
        _resolveFontFamily(latin?.getAttribute('typeface'), themeFonts);

    return _TextLevelStyle(
      fontSize: fontSize,
      fontColor: fontColor,
      bold: bold,
      italic: italic,
      fontFamily: fontFamily,
    );
  }

  static Map<int, _TextLevelStyle> _parseListStyle(
    XmlElement container,
    Map<String, Color> themeColors,
    Map<String, String> themeFonts,
  ) {
    final map = <int, _TextLevelStyle>{};
    for (int lvl = 0; lvl < 9; lvl++) {
      final pPr = _directChild(container, 'lvl${lvl + 1}pPr');
      if (pPr == null) continue;
      final defRPr = _directChild(pPr, 'defRPr');
      final rStyle = defRPr != null
          ? _parseRPrStyle(defRPr, themeColors, themeFonts)
          : const _TextLevelStyle();

      TextAlign? alignment;
      final algn = pPr.getAttribute('algn');
      if (algn == 'ctr') {
        alignment = TextAlign.center;
      } else if (algn == 'r') {
        alignment = TextAlign.right;
      } else if (algn == 'just') {
        alignment = TextAlign.justify;
      } else if (algn == 'l') {
        alignment = TextAlign.left;
      }

      double? marginLeft;
      final marL = int.tryParse(pPr.getAttribute('marL') ?? '');
      if (marL != null) marginLeft = (marL / 12700.0).clamp(0.0, 200.0);

      double? firstLineIndent;
      final ind = int.tryParse(pPr.getAttribute('indent') ?? '');
      if (ind != null) firstLineIndent = (ind / 12700.0).clamp(-100.0, 100.0);

      map[lvl] = _TextLevelStyle(
        fontSize: rStyle.fontSize,
        fontColor: rStyle.fontColor,
        bold: rStyle.bold,
        italic: rStyle.italic,
        fontFamily: rStyle.fontFamily,
        alignment: alignment,
        marginLeft: marginLeft,
        firstLineIndent: firstLineIndent,
        spaceBefore: _parseSpacingPt(_directChild(pPr, 'spcBef')),
        spaceAfter: _parseSpacingPt(_directChild(pPr, 'spcAft')),
        lineSpacing: _parseLineSpacing(_directChild(pPr, 'lnSpc')),
      );
    }
    return map;
  }

  /// Extracts direct-child fill (solid, gradient, or explicit noFill) from a parent element.
  /// Never descends into child `<a:ln>` or `<a:effectLst>` elements.
  static _ParsedFill _parseFill(
    XmlElement parent,
    Map<String, Color> themeColors,
  ) {
    if (_directChild(parent, 'noFill') != null) {
      return const _ParsedFill(explicitNoFill: true);
    }

    final solidFill = _directChild(parent, 'solidFill');
    if (solidFill != null) {
      return _ParsedFill(color: _parseRawColor(solidFill, themeColors));
    }

    final gradFill = _directChild(parent, 'gradFill');
    if (gradFill != null) {
      final gradient = _parseGradient(gradFill, themeColors);
      if (gradient != null) {
        return _ParsedFill(gradient: gradient);
      }
      final gsLst = _directChild(gradFill, 'gsLst');
      final firstStop = gsLst != null ? _directChild(gsLst, 'gs') : null;
      if (firstStop != null) {
        return _ParsedFill(color: _parseRawColor(firstStop, themeColors));
      }
    }

    return const _ParsedFill();
  }

  static Gradient? _parseGradient(
    XmlElement gradFill,
    Map<String, Color> themeColors,
  ) {
    final gsLst = _directChild(gradFill, 'gsLst');
    if (gsLst == null) return null;

    final stops = <(double pos, Color color)>[];
    for (final gs in _directChildren(gsLst, 'gs')) {
      final posInt = int.tryParse(gs.getAttribute('pos') ?? '0') ?? 0;
      final c = _parseRawColor(gs, themeColors);
      if (c != null) {
        stops.add(((posInt / 100000.0).clamp(0.0, 1.0), c));
      }
    }
    if (stops.length < 2) return null;
    stops.sort((a, b) => a.$1.compareTo(b.$1));

    final colors = stops.map((s) => s.$2).toList();
    final stopPositions = stops.map((s) => s.$1).toList();

    final pathElem = _directChild(gradFill, 'path');
    if (pathElem != null) {
      return RadialGradient(
        colors: colors,
        stops: stopPositions,
        radius: 0.75,
      );
    }

    final lin = _directChild(gradFill, 'lin');
    final angRaw = int.tryParse(lin?.getAttribute('ang') ?? '0') ?? 0;
    final rad = (angRaw / 60000.0) * (math.pi / 180.0);
    final dx = math.cos(rad);
    final dy = math.sin(rad);
    final maxAbs = math.max(dx.abs(), dy.abs());
    final ux = maxAbs > 1e-6 ? dx / maxAbs : 1.0;
    final uy = maxAbs > 1e-6 ? dy / maxAbs : 0.0;

    return LinearGradient(
      begin: Alignment(-ux, -uy),
      end: Alignment(ux, uy),
      colors: colors,
      stops: stopPositions,
    );
  }

  /// Extracts direct-child solid or first-stop gradient color from a parent element.
  static Color? _parseColorFromParent(
    XmlElement parent,
    Map<String, Color> themeColors,
  ) {
    if (_directChild(parent, 'noFill') != null) return null;

    final solidFill = _directChild(parent, 'solidFill');
    if (solidFill != null) {
      return _parseRawColor(solidFill, themeColors);
    }

    final gradFill = _directChild(parent, 'gradFill');
    if (gradFill != null) {
      final gsLst = _directChild(gradFill, 'gsLst');
      final firstStop = gsLst != null ? _directChild(gsLst, 'gs') : null;
      if (firstStop != null) {
        return _parseRawColor(firstStop, themeColors);
      }
    }

    return null;
  }

  /// Resolves raw color elements (`srgbClr`, `schemeClr`, `sysClr`, `prstClr`).
  static Color? _parseRawColor(XmlElement container, Map<String, Color> themeColors) {
    // 1. Exact RGB Hex
    final srgb = _directChild(container, 'srgbClr') ??
        container.findAllElements('a:srgbClr').firstOrNull ??
        container.findAllElements('srgbClr').firstOrNull;
    if (srgb != null) {
      final val = srgb.getAttribute('val');
      if (val != null) {
        final hex = int.tryParse(val, radix: 16);
        if (hex != null) {
          return _applyModifiers(Color(0xFF000000 | hex), srgb);
        }
      }
    }

    // 2. Scheme color lookup
    final scheme = _directChild(container, 'schemeClr') ??
        container.findAllElements('a:schemeClr').firstOrNull ??
        container.findAllElements('schemeClr').firstOrNull;
    if (scheme != null) {
      final val = scheme.getAttribute('val');
      if (val != null) {
        Color? base = themeColors[val];
        if (base == null) {
          if (val == 'tx1') base = themeColors['dk1'];
          if (val == 'tx2') base = themeColors['dk2'];
          if (val == 'bg1') base = themeColors['lt1'];
          if (val == 'bg2') base = themeColors['lt2'];
        }
        if (base != null) {
          return _applyModifiers(base, scheme);
        }
      }
    }

    // 3. System color
    final sys = _directChild(container, 'sysClr') ??
        container.findAllElements('a:sysClr').firstOrNull ??
        container.findAllElements('sysClr').firstOrNull;
    if (sys != null) {
      final lastClr = sys.getAttribute('lastClr');
      if (lastClr != null) {
        final hex = int.tryParse(lastClr, radix: 16);
        if (hex != null) {
          return _applyModifiers(Color(0xFF000000 | hex), sys);
        }
      }
    }

    // 4. Preset color
    final prst = _directChild(container, 'prstClr') ??
        container.findAllElements('a:prstClr').firstOrNull ??
        container.findAllElements('prstClr').firstOrNull;
    if (prst != null) {
      final val = prst.getAttribute('val')?.toLowerCase();
      final base = _presetColors[val];
      if (base != null) {
        return _applyModifiers(base, prst);
      }
    }

    return null;
  }

  /// Applies alpha, tint, shade, luminance, and saturation modifiers.
  static Color _applyModifiers(Color base, XmlElement colorElem) {
    double r = base.r;
    double g = base.g;
    double b = base.b;
    double a = base.a;

    for (final mod in colorElem.children.whereType<XmlElement>()) {
      final val = int.tryParse(mod.getAttribute('val') ?? '');
      if (val == null) continue;
      final f = val / 100000.0;

      switch (mod.name.local) {
        case 'alpha':
          a = f.clamp(0.0, 1.0);
        case 'alphaMod':
          a = (a * f).clamp(0.0, 1.0);
        case 'alphaOff':
          a = (a + f).clamp(0.0, 1.0);
        case 'shade':
          final s = f.clamp(0.0, 1.0);
          r = (r * s).clamp(0.0, 1.0);
          g = (g * s).clamp(0.0, 1.0);
          b = (b * s).clamp(0.0, 1.0);
        case 'tint':
          final t = f.clamp(0.0, 1.0);
          r = (r * t + (1.0 - t)).clamp(0.0, 1.0);
          g = (g * t + (1.0 - t)).clamp(0.0, 1.0);
          b = (b * t + (1.0 - t)).clamp(0.0, 1.0);
        case 'lumMod':
          final hsl = HSLColor.fromColor(Color.from(alpha: a, red: r, green: g, blue: b));
          final c = hsl.withLightness((hsl.lightness * f).clamp(0.0, 1.0)).toColor();
          r = c.r;
          g = c.g;
          b = c.b;
        case 'lumOff':
          final hsl = HSLColor.fromColor(Color.from(alpha: a, red: r, green: g, blue: b));
          final c = hsl.withLightness((hsl.lightness + f).clamp(0.0, 1.0)).toColor();
          r = c.r;
          g = c.g;
          b = c.b;
        case 'satMod':
          final hsl = HSLColor.fromColor(Color.from(alpha: a, red: r, green: g, blue: b));
          final c = hsl.withSaturation((hsl.saturation * f).clamp(0.0, 1.0)).toColor();
          r = c.r;
          g = c.g;
          b = c.b;
        case 'satOff':
          final hsl = HSLColor.fromColor(Color.from(alpha: a, red: r, green: g, blue: b));
          final c = hsl.withSaturation((hsl.saturation + f).clamp(0.0, 1.0)).toColor();
          r = c.r;
          g = c.g;
          b = c.b;
      }
    }

    return Color.from(alpha: a, red: r, green: g, blue: b);
  }

  /// Extracts slide-to-slide transition from `<p:transition>`.
  static SlideTransitionType _parseTransition(XmlDocument slideDoc) {
    final transitions = slideDoc.findAllElements('p:transition').isNotEmpty
        ? slideDoc.findAllElements('p:transition')
        : slideDoc.findAllElements('transition');
    if (transitions.isEmpty) return SlideTransitionType.none;

    final transitionElem = transitions.first;
    bool hasTag(String localName) =>
        transitionElem.findAllElements('p:$localName').isNotEmpty ||
        transitionElem.findAllElements(localName).isNotEmpty;

    final push = transitionElem.findAllElements('p:push').firstOrNull ??
        transitionElem.findAllElements('push').firstOrNull;
    if (push != null) {
      final dir = push.getAttribute('dir');
      if (dir == 'l') return SlideTransitionType.pushLeft;
      if (dir == 'r') return SlideTransitionType.pushRight;
      if (dir == 'u') return SlideTransitionType.pushUp;
      if (dir == 'd') return SlideTransitionType.pushDown;
      return SlideTransitionType.pushLeft;
    }

    if (hasTag('cover')) return SlideTransitionType.cover;
    if (hasTag('pull')) return SlideTransitionType.uncover;
    if (hasTag('split')) return SlideTransitionType.split;
    if (hasTag('cut')) return SlideTransitionType.cut;
    if (hasTag('wipe') || hasTag('blinds')) return SlideTransitionType.wipe;
    if (hasTag('zoom')) return SlideTransitionType.zoom;
    if (hasTag('fade') || hasTag('dissolve') || hasTag('morph')) {
      return SlideTransitionType.fade;
    }
    return SlideTransitionType.fade;
  }

  /// Parses transition duration in milliseconds.
  static int _parseTransitionDuration(XmlDocument slideDoc) {
    final transitionElem = slideDoc.findAllElements('p:transition').firstOrNull ??
        slideDoc.findAllElements('transition').firstOrNull;
    if (transitionElem == null) return 400;
    final dur = transitionElem.getAttribute('dur');
    if (dur != null) {
      final durInt = int.tryParse(dur);
      if (durInt != null && durInt > 0) return durInt.clamp(150, 2000);
    }
    final spd = transitionElem.getAttribute('spd');
    if (spd == 'slow') return 600;
    if (spd == 'fast') return 250;
    return 400;
  }

  /// Extracts OOXML `<p:timing>` entrance and emphasis animations.
  static List<SlideAnimationStep> _parseTiming(XmlDocument slideDoc) {
    final timing = slideDoc.findAllElements('p:timing').firstOrNull ??
        slideDoc.findAllElements('timing').firstOrNull;
    if (timing == null) return const [];

    // Prefer mainSeq if present so interactive triggers don't pollute tap timeline.
    XmlElement root = timing;
    for (final cTn in timing.findAllElements('p:cTn')) {
      if (cTn.getAttribute('nodeType') == 'mainSeq') {
        root = cTn;
        break;
      }
    }
    if (identical(root, timing)) {
      for (final cTn in timing.findAllElements('cTn')) {
        if (cTn.getAttribute('nodeType') == 'mainSeq') {
          root = cTn;
          break;
        }
      }
    }

    final steps = <SlideAnimationStep>[];
    final seenPairs = <String>{};
    int clickGroup = 0;
    bool currentGroupHasSteps = false;

    void walk(
      XmlElement node,
      SlideAnimationTrigger inheritedTrigger,
      int inheritedDelay,
    ) {
      for (final child in node.children.whereType<XmlElement>()) {
        final local = child.name.local;
        if (local == 'cTn') {
          final nodeType = child.getAttribute('nodeType');
          SlideAnimationTrigger trigger = inheritedTrigger;

          if (nodeType == 'clickEffect') {
            if (clickGroup == 0 || currentGroupHasSteps) {
              clickGroup++;
              currentGroupHasSteps = false;
            }
            trigger = SlideAnimationTrigger.onClick;
          } else if (nodeType == 'withEffect') {
            trigger = SlideAnimationTrigger.withPrevious;
          } else if (nodeType == 'afterEffect') {
            trigger = SlideAnimationTrigger.afterPrevious;
          }

          final delayFromCond = _extractStartDelayMs(child) ?? inheritedDelay;
          final presetClass = child.getAttribute('presetClass');

          if (presetClass == 'entr' ||
              presetClass == 'emph' ||
              presetClass == 'exit') {
            final phase = switch (presetClass) {
              'emph' => SlideAnimationPhase.emphasis,
              'exit' => SlideAnimationPhase.exit,
              _ => SlideAnimationPhase.entrance,
            };
            final presetId = child.getAttribute('presetID');
            final subtype = child.getAttribute('presetSubtype');

            final effect = phase == SlideAnimationPhase.emphasis
                ? SlideAnimationEffect.emphasis
                : _mapPresetIdToEffect(presetId);
            final direction = _mapSubtypeToDirection(subtype);
            final durMs = _extractAnimationDurationMs(child, effect);
            final effectiveDelay =
                trigger == SlideAnimationTrigger.afterPrevious &&
                        delayFromCond == 0
                    ? 180
                    : delayFromCond;

            final targetIds = <String>{};
            for (final spTgt in child.findAllElements('p:spTgt')) {
              final spid = spTgt.getAttribute('spid');
              if (spid != null && spid.isNotEmpty) targetIds.add(spid);
            }
            for (final spTgt in child.findAllElements('spTgt')) {
              final spid = spTgt.getAttribute('spid');
              if (spid != null && spid.isNotEmpty) targetIds.add(spid);
            }

            for (final spid in targetIds) {
              final dedupKey = '$spid#$clickGroup#${phase.name}';
              if (!seenPairs.add(dedupKey)) continue;
              steps.add(
                SlideAnimationStep(
                  shapeId: spid,
                  effect: effect,
                  direction: direction,
                  trigger: trigger,
                  durationMs: durMs,
                  delayMs: effectiveDelay,
                  clickGroup: clickGroup,
                  phase: phase,
                ),
              );
              currentGroupHasSteps = true;
            }
            continue;
          }

          walk(child, trigger, delayFromCond);
        } else {
          walk(child, inheritedTrigger, inheritedDelay);
        }
      }
    }

    walk(root, SlideAnimationTrigger.withPrevious, 0);
    return steps;
  }

  static int? _extractStartDelayMs(XmlElement cTn) {
    final stCondLst = cTn.findElements('p:stCondLst').firstOrNull ??
        cTn.findElements('stCondLst').firstOrNull;
    if (stCondLst == null) return null;
    for (final cond in stCondLst.children.whereType<XmlElement>()) {
      if (cond.name.local != 'cond') continue;
      final delayAttr = cond.getAttribute('delay');
      if (delayAttr != null && delayAttr != 'indefinite') {
        final ms = int.tryParse(delayAttr);
        if (ms != null && ms >= 0) return ms.clamp(0, 3000);
      }
    }
    return null;
  }

  static int _extractAnimationDurationMs(
    XmlElement cTn,
    SlideAnimationEffect effect,
  ) {
    final directDur = int.tryParse(cTn.getAttribute('dur') ?? '');
    if (directDur != null && directDur > 1) {
      return directDur.clamp(120, 2000);
    }
    for (final childCtn in cTn.findAllElements('p:cTn')) {
      final d = int.tryParse(childCtn.getAttribute('dur') ?? '');
      if (d != null && d > 1) return d.clamp(120, 2000);
    }
    for (final childCtn in cTn.findAllElements('cTn')) {
      final d = int.tryParse(childCtn.getAttribute('dur') ?? '');
      if (d != null && d > 1) return d.clamp(120, 2000);
    }
    return effect == SlideAnimationEffect.appear ? 80 : 420;
  }

  static SlideAnimationEffect _mapPresetIdToEffect(String? presetId) {
    return switch (presetId) {
      '1' => SlideAnimationEffect.appear,
      '2' => SlideAnimationEffect.flyIn,
      '10' => SlideAnimationEffect.fade,
      '16' => SlideAnimationEffect.split,
      '22' => SlideAnimationEffect.wipe,
      '23' || '37' || '53' => SlideAnimationEffect.zoom,
      '42' => SlideAnimationEffect.floatIn,
      _ => SlideAnimationEffect.fade,
    };
  }

  static SlideAnimationDirection _mapSubtypeToDirection(String? subtype) {
    return switch (subtype) {
      '4' => SlideAnimationDirection.fromBottom,
      '8' => SlideAnimationDirection.fromLeft,
      '2' => SlideAnimationDirection.fromRight,
      '1' => SlideAnimationDirection.fromTop,
      _ => SlideAnimationDirection.center,
    };
  }

  static const Map<String, Color> _presetColors = {
    'white': Color(0xFFFFFFFF),
    'black': Color(0xFF000000),
    'red': Color(0xFFFF0000),
    'green': Color(0xFF008000),
    'blue': Color(0xFF0000FF),
    'yellow': Color(0xFFFFFF00),
    'gray': Color(0xFF808080),
    'grey': Color(0xFF808080),
    'orange': Color(0xFFFFA500),
    'purple': Color(0xFF800080),
  };
}
