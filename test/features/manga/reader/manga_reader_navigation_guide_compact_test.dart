import 'package:animewitcher/features/manga/reader/widgets/manga_reader_navigation_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _close = 'إغلاق دليل مناطق اللمس';
const _size = Size(240, 420);
const _previous = 'السابق';
const _next = 'التالي';
const _menu = 'القائمة';
const _guideFont = 'Readex Pro';
const _previousColor = Color(0xCCFF7733);
const _nextColor = Color(0xCC84E296);
const _menuColor = Color(0xCC95818D);

Future<void> _guide(
  WidgetTester tester, {
  int layout = 3,
  int inversion = 0,
  bool isRtl = true,
  double textScale = 2.4,
  EdgeInsets padding = EdgeInsets.zero,
  VoidCallback? onClose,
  VoidCallback? onUnderlay,
  FocusNode? focus,
}) async {
  tester.view.physicalSize = _size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(fontFamily: _guideFont),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            padding: padding,
          ),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: Stack(
                fit: StackFit.expand,
                children: [
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onUnderlay,
                    child: const ColoredBox(color: Colors.white),
                  ),
                  MangaReaderNavigationOverlay(
                    navigationLayout: layout,
                    tappingInversion: inversion,
                    isRtl: isRtl,
                    onClose: onClose ?? () {},
                    focusNode: focus,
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

double _paintedFont(WidgetTester t, String label) {
  final finder = find.text(label);
  final box = t.renderObject<RenderParagraph>(finder);
  final paintScale =
      (box.localToGlobal(const Offset(0, 100)) - box.localToGlobal(Offset.zero))
          .distance /
      100;
  final style = t.widget<Text>(finder).style!;
  return paintScale *
      MediaQuery.textScalerOf(t.element(finder)).scale(style.fontSize!);
}

Rect _region(WidgetTester t, Color color) => t.getRect(
  find.byWidgetPredicate(
    (w) =>
        w is DecoratedBox &&
        w.decoration is BoxDecoration &&
        (w.decoration as BoxDecoration).border != null &&
        (w.decoration as BoxDecoration).color == color,
  ),
);

void main() {
  setUpAll(() async {
    final font = FontLoader(_guideFont);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await font.load();
  });

  testWidgets('R10K-008 compact edge guide keeps both outer labels legible', (
    t,
  ) async {
    const inset = EdgeInsets.symmetric(horizontal: 8);
    await _guide(t, padding: inset);
    final next = _paintedFont(t, _next);
    final previous = _paintedFont(t, _previous);
    final nextRect = t.getRect(find.text(_next));
    final menuRect = t.getRect(find.text(_menu));
    final previousRect = t.getRect(find.text(_previous));
    debugPrint(
      'reader_edge_font next=${next.toStringAsFixed(2)}dp previous=${previous.toStringAsFixed(2)}dp',
    );
    expect(next, greaterThanOrEqualTo(13));
    expect(previous, greaterThanOrEqualTo(13));
    expect(nextRect.left, greaterThanOrEqualTo(inset.left));
    expect(previousRect.right, lessThanOrEqualTo(_size.width - inset.right));
    expect(nextRect.right, lessThan(menuRect.left));
    expect(menuRect.right, lessThan(previousRect.left));
  });

  testWidgets(
    'R10K-009 screen reader hears the actual zone directions without extra fake buttons',
    (t) async {
      final guide = find.bySemanticsLabel(_close);
      await _guide(t);
      expect(guide, findsOneWidget);
      expect(
        t.getSemantics(guide).getSemanticsData().hint,
        allOf(
          contains('الحافة اليسرى: التالي'),
          contains('الحافة اليمنى: السابق'),
        ),
      );
      await _guide(t, inversion: 1);
      expect(
        t.getSemantics(guide).getSemanticsData().hint,
        allOf(
          contains('الحافة اليسرى: السابق'),
          contains('الحافة اليمنى: التالي'),
        ),
      );
      await _guide(t, layout: 0, inversion: 2);
      expect(
        t.getSemantics(guide).getSemanticsData().hint,
        allOf(contains('أعلى الشاشة: التالي'), contains('أسفل الشاشة: السابق')),
      );
      expect(find.bySemanticsLabel(_next), findsNothing);
      expect(find.bySemanticsLabel(_previous), findsNothing);
    },
  );

  testWidgets(
    'R10K-010 control: the edge guide preserves physical command strip widths',
    (t) async {
      await _guide(t, padding: const EdgeInsets.symmetric(horizontal: 8));
      final left = _region(t, _nextColor);
      final right = _region(t, _previousColor);
      final middle = _region(t, _menuColor);
      expect(left.left, 0);
      expect(left.right, closeTo(_size.width / 7, .01));
      expect(middle.left, closeTo(left.right, .01));
      expect(middle.right, closeTo(right.left, .01));
      expect(right.left, closeTo(6 * _size.width / 7, .01));
      expect(right.right, closeTo(_size.width, .01));
    },
  );

  testWidgets(
    'R10K-011 control: touching the guide closes it without touching the page',
    (t) async {
      var closes = 0;
      var pageTaps = 0;
      await _guide(t, onClose: () => closes++, onUnderlay: () => pageTaps++);
      await t.tapAt(const Offset(4, 200));
      expect(closes, 1);
      expect(pageTaps, 0);
    },
  );

  testWidgets(
    'R10K-012 control: keyboard dismissal remains available with a single accessible action',
    (t) async {
      final focus = FocusNode();
      addTearDown(focus.dispose);
      var closes = 0;
      await _guide(t, layout: 5, focus: focus, onClose: () => closes++);
      final guide = find.bySemanticsLabel(_close);
      expect(guide, findsOneWidget);
      expect(
        t.getSemantics(guide).getSemanticsData().hint,
        'اللمس يُظهر أدوات القارئ',
      );
      focus.requestFocus();
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(closes, 1);
    },
  );
}
