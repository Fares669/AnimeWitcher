import 'package:animewitcher/features/manga/reader/widgets/manga_reader_page_indicator.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _font = 'Readex Pro';
const _spread = '98-99/124';
const _spokenSpread = 'الصفحتان 98 إلى 99 من 124';

Future<void> _badge(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double textScale = 1,
  bool visible = true,
  int total = 124,
  String? range,
  VoidCallback? onPageTap,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(fontFamily: _font),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            padding: const EdgeInsets.only(bottom: 24),
          ),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: Stack(
                fit: StackFit.expand,
                children: [
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onPageTap,
                    child: const ColoredBox(color: Colors.white),
                  ),
                  MangaReaderPageIndicator(
                    visible: visible,
                    currentPage: 65,
                    currentLabel: range,
                    totalPages: total,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    final font = FontLoader(_font);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await font.load();
  });

  testWidgets(
    'R10K-013 tapping the passive page counter reaches the reader beneath',
    (t) async {
      var taps = 0;
      await _badge(t, onPageTap: () => taps++);
      await t.tapAt(t.getCenter(find.text('65/124')));
      expect(
        taps,
        1,
        reason: 'The passive badge must not consume reading gestures',
      );
      expect(find.bySemanticsLabel('الصفحة 65 من 124'), findsOneWidget);
    },
  );

  testWidgets(
    'R10K-014 a narrow reader keeps the full page spread on a single line',
    (t) async {
      const viewport = Size(160, 420);
      const scale = 3.2;
      await _badge(t, range: '98-99', size: viewport, textScale: scale);
      final text = find.text(_spread);
      final rich = find.descendant(of: text, matching: find.byType(RichText));
      final paragraph = t.renderObject<RenderParagraph>(rich);
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: _spread.length),
      );
      final lineCount = boxes.map((box) => box.top).toSet().length;
      final painted = t.getRect(rich);
      final unit =
          (paragraph.localToGlobal(const Offset(0, 100)) -
                  paragraph.localToGlobal(Offset.zero))
              .distance /
          100;
      final font = t.widget<Text>(text).style!.fontSize! * scale * unit;
      debugPrint(
        'reader_badge_spread lines=$lineCount height=${painted.height.toStringAsFixed(2)}dp effective_font=${font.toStringAsFixed(2)}dp',
      );
      expect(lineCount, 1);
      expect(painted.left, greaterThanOrEqualTo(8));
      expect(painted.right, lessThanOrEqualTo(viewport.width - 8));
      expect(font, greaterThanOrEqualTo(18));
      expect(Directionality.of(t.element(text)), TextDirection.ltr);
    },
  );

  testWidgets(
    'R10K-015 the Arabic spread announcement has RTL semantic direction',
    (t) async {
      await _badge(t, range: '98-99');
      final announce = find.bySemanticsLabel(_spokenSpread);
      expect(announce, findsOneWidget);
      expect(
        t.getSemantics(announce).getSemanticsData().textDirection,
        TextDirection.rtl,
      );
      expect(
        Directionality.of(t.element(find.text(_spread))),
        TextDirection.ltr,
      );
    },
  );

  testWidgets(
    'R10K-016 control: hidden and empty page states do not expose a useless badge',
    (t) async {
      for (final (visible, total) in [(false, 124), (true, 0)]) {
        await _badge(t, visible: visible, total: total);
        expect(find.text('65/$total'), findsNothing);
        expect(find.bySemanticsLabel('الصفحة 65 من $total'), findsNothing);
      }
    },
  );
}
