import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pagelit/screens/presentation_viewer_screen.dart';
import 'package:pagelit/services/presentation_parser.dart';

Uint8List _buildMinimalPptx({required String slideXml}) {
  final archive = Archive();

  void addStr(String path, String content) {
    final bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(path, bytes.length, bytes));
  }

  addStr(
    '[Content_Types].xml',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>'
        '<Override PartName="/ppt/slides/slide1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>'
        '</Types>',
  );
  addStr(
    '_rels/.rels',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="ppt/presentation.xml"/>'
        '</Relationships>',
  );
  addStr(
    'ppt/presentation.xml',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<p:sldIdLst><p:sldId id="256" r:id="rId1"/></p:sldIdLst>'
        '<p:sldSz cx="12192000" cy="6858000"/>'
        '</p:presentation>',
  );
  addStr(
    'ppt/_rels/presentation.xml.rels',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide1.xml"/>'
        '</Relationships>',
  );
  addStr('ppt/slides/slide1.xml', slideXml);

  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  test('PresentationParser parses bodyPr insets, wrap=none, normAutofit, and thin lines', () async {
    final pptx = _buildMinimalPptx(
      slideXml: '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
          'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
          '<p:cSld><p:spTree>'
          '<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
          '<p:grpSpPr/>'
          '<p:sp>'
          '  <p:nvSpPr><p:cNvPr id="2" name="Label"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>'
          '  <p:spPr>'
          '    <a:xfrm><a:off x="609600" y="685800"/><a:ext cx="2438400" cy="457200"/></a:xfrm>'
          '  </p:spPr>'
          '  <p:txBody>'
          '    <a:bodyPr wrap="none" lIns="0" tIns="0" rIns="0" bIns="0" anchor="ctr">'
          '      <a:normAutofit fontScale="80000"/>'
          '    </a:bodyPr>'
          '    <a:p><a:pPr algn="ctr"/><a:r><a:rPr sz="2000"/><a:t>Q4 Revenue Target</a:t></a:r></a:p>'
          '  </p:txBody>'
          '</p:sp>'
          '<p:sp>'
          '  <p:nvSpPr><p:cNvPr id="3" name="Divider"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>'
          '  <p:spPr>'
          '    <a:xfrm><a:off x="609600" y="1371600"/><a:ext cx="6096000" cy="0"/></a:xfrm>'
          '    <a:solidFill><a:srgbClr val="E5453B"/></a:solidFill>'
          '  </p:spPr>'
          '</p:sp>'
          '</p:spTree></p:cSld></p:sld>',
    );

    final deck = await PresentationParser.parse(pptx);
    expect(deck.slides, hasLength(1));
    final elements = deck.slides.first.elements;
    expect(elements, hasLength(2));

    final label = elements[0] as SlideShapeElement;
    expect(label.wrapText, isFalse);
    expect(label.padding, EdgeInsets.zero);
    expect(label.textScale, closeTo(0.8, 0.001));
    expect(label.paragraphs.first.spans.first.fontSize, closeTo(16.0, 0.01));

    final divider = elements[1] as SlideShapeElement;
    expect(divider.height, lessThan(0.005));
  });

  testWidgets('SlideCanvasView renders on narrow 360px mobile with 1.4x textScaler without overflow', (tester) async {
    final slide = PresentationSlide(
      slideNumber: 1,
      title: 'Mobile Layout',
      bulletPoints: const [],
      images: const [],
      elements: const [
        SlideShapeElement(
          x: 0.05,
          y: 0.10,
          width: 0.30,
          height: 0.12,
          wrapText: false,
          padding: EdgeInsets.zero,
          verticalAlignment: Alignment.centerLeft,
          paragraphs: [
            SlideParagraph(
              alignment: TextAlign.center,
              spans: [SlideTextSpan(text: 'Status: Active', fontSize: 12.0)],
            ),
          ],
        ),
        SlideShapeElement(
          x: 0.05,
          y: 0.28,
          width: 0.90,
          height: 0.002,
          fillColor: Color(0xFFE5453B),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 640),
            textScaler: TextScaler.linear(1.4),
          ),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                height: 202.5,
                child: SlideCanvasView(
                  slide: slide,
                  aspectRatio: 16 / 9,
                  themeColors: const {},
                  enableAnimations: false,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Status: Active', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
