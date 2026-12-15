import 'dart:math' as math;

import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_page_scrubber.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _font = 'Readex Pro';
const _pageCount = 124;
const _pageIndex = 118;
const _totalLabel = '124';
const _labelSize = 13.0;
final _currentLabel = mangaReaderPageLabel(
  pageIndex: _pageIndex,
  pageCount: _pageCount,
  doublePage: true,
  singleFirst: false,
);

Future<void> _pumpLayout(
  WidgetTester tester, {
  required double width,
  required double scale,
}) async {
  final digitWidth = _labelSize * scale * .75;
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(fontFamily: _font),
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: MediaQuery.withClampedTextScaling(
          minScaleFactor: scale,
          maxScaleFactor: scale,
          child: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(
                width: width,
                child: MangaReaderHorizontalScrubberLayout(
                  currentLabel: _currentLabel,
                  totalLabel: _totalLabel,
                  currentWidth: math.max(
                    40,
                    (_totalLabel.length * 2 + 1) * digitWidth + 8,
                  ),
                  totalWidth: math.max(40, _totalLabel.length * digitWidth + 8),
                  labelStyle: const TextStyle(fontSize: _labelSize),
                  slider: MangaReaderPageScrubber(
                    index: _pageIndex,
                    lastIndex: _pageCount - 1,
                    vertical: false,
                    label: _currentLabel,
                    semanticFormatterCallback: (v) =>
                        'الصفحة ${v.round() + 1} من $_totalLabel',
                    onChanged: (_) {},
                    onChangeStart: null,
                    onChangeEnd: null,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

RenderParagraph _paragraph(WidgetTester tester, String label) =>
    tester.renderObject<RenderParagraph>(find.text(label));

void main() {
  setUpAll(() async {
    final font = FontLoader(_font);
    font.addFont(
      rootBundle.load('assets/fonts/readex_pro/ReadexPro-Regular.ttf'),
    );
    await font.load();
  });

  testWidgets(
    'R10K-044 the bottom dock shows the complete RTL spread and total at maximum text size',
    (tester) async {
      // A 320dp reader minus two chapter controls and the dock margins.
      await _pumpLayout(tester, width: 188, scale: 3.2);
      final paragraph = _paragraph(tester, _currentLabel);
      final finalDigit = paragraph.getBoxesForSelection(
        TextSelection(
          baseOffset: _currentLabel.length - 1,
          extentOffset: _currentLabel.length,
        ),
      );
      final apparentScale =
          (paragraph.localToGlobal(const Offset(100, 0)) -
                  paragraph.localToGlobal(Offset.zero))
              .distance /
          100;
      debugPrint(
        'reader_bottom_spread title=$_currentLabel truncated=${paragraph.didExceedMaxLines} '
        'lastDigit=${finalDigit.length} paintedWidth=${tester.getSize(find.text(_currentLabel)).width} '
        'typeScale=$apparentScale',
      );
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(finalDigit, isNotEmpty);
      expect(_paragraph(tester, _totalLabel).didExceedMaxLines, isFalse);
      expect(paragraph.textDirection, TextDirection.ltr);
      expect(apparentScale, greaterThan(0.95));
      final track = tester.getRect(find.byType(Slider));
      expect(
        tester.getRect(find.text(_totalLabel)).bottom,
        lessThanOrEqualTo(track.top),
      );
      expect(track.width, 188);
      expect(track.width, greaterThanOrEqualTo(64));
    },
  );

  testWidgets(
    'R10K-045 control: the roomy bottom dock keeps both numbers on the slider line',
    (tester) async {
      await _pumpLayout(tester, width: 316, scale: 1);
      final first = tester.getCenter(find.text(_currentLabel));
      final track = tester.getCenter(find.byType(Slider));
      final last = tester.getCenter(find.text(_totalLabel));
      expect(first.dy, closeTo(track.dy, .1));
      expect(last.dy, closeTo(track.dy, .1));
      expect(first.dx, greaterThan(track.dx));
      expect(last.dx, lessThan(track.dx));
      expect(_paragraph(tester, _currentLabel).didExceedMaxLines, isFalse);
    },
  );
}
