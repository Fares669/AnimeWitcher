import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_settings_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _margin = find.byKey(const ValueKey('manga-reader-slider-side-padding'));

Future<SemanticsData> _readMargin(WidgetTester tester) async {
  await tester.ensureVisible(_margin);
  await tester.pumpAndSettle();
  return tester.semantics
      .simulatedAccessibilityTraversal()
      .map((node) => node.getSemanticsData())
      .singleWhere(
        (data) =>
            data.flagsCollection.isSlider && data.label == 'الهامش الجانبي',
      );
}

class _ReaderPanel {
  _ReaderPanel(int margin)
    : settings = MangaReaderSettings.fromJson({'webtoonSidePadding': margin});
  MangaReaderSettings settings;
  final updates = <int>[];

  Future<void> pump(
    WidgetTester t, {
    MangaReaderMode mode = MangaReaderMode.webtoon,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(540, 980);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: StatefulBuilder(
                builder: (context, update) => MangaReaderSettingsPanel(
                  settings: settings,
                  mode: mode,
                  doublePage: false,
                  touchDevice: false,
                  onMode: (_) {},
                  onDoublePage: (_) {},
                  onUpdate: (change) => update(() {
                    settings = change(settings);
                    updates.add(settings.webtoonSidePadding);
                  }),
                  onOpenAllSettings: () {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> pressMarginKey(WidgetTester t, LogicalKeyboardKey key) async {
    await t.ensureVisible(_margin);
    final detector = t.widget<FocusableActionDetector>(
      find.descendant(
        of: _margin,
        matching: find.byType(FocusableActionDetector),
      ),
    );
    final focus = detector.focusNode!;
    focus.requestFocus();
    await t.pumpAndSettle();
    expect(focus.hasPrimaryFocus, isTrue);
    await t.sendKeyEvent(key);
    await t.pumpAndSettle();
  }
}

void main() {
  testWidgets(
    'R10K-017 quick Reader announces a saved wide margin and adjusts it from that value',
    (t) async {
      final panel = _ReaderPanel(42);
      await panel.pump(t);
      expect(find.text('42%'), findsOneWidget);
      expect(panel.updates, isEmpty);
      final spoken = (await _readMargin(t)).value;
      final value = t.widget<Slider>(_margin).value;
      // The horizontal range mirrors the RTL interface; Right decreases.
      await panel.pressMarginKey(t, LogicalKeyboardKey.arrowRight);
      debugPrint(
        'reader_margin_wide visible=42% semantics=$spoken range_value=$value after=${panel.settings.webtoonSidePadding}%',
      );
      expect(spoken, '42%');
      expect(value, 42);
      expect(panel.updates, [41]);
      expect(find.text('41%'), findsOneWidget);
    },
  );

  testWidgets(
    'R10K-018 keyboard and accessibility adjust a regular margin by one percentage point',
    (t) async {
      final panel = _ReaderPanel(15);
      await panel.pump(t);
      final semantics = await _readMargin(t);
      expect(semantics.value, '15%');
      // Left increases in the RTL quick panel.
      await panel.pressMarginKey(t, LogicalKeyboardKey.arrowLeft);
      debugPrint(
        'reader_margin_step forecast=${semantics.increasedValue} after=${panel.settings.webtoonSidePadding}%',
      );
      expect(semantics.increasedValue, '16%');
      expect(semantics.decreasedValue, '14%');
      expect(panel.updates, [16]);
      expect((await _readMargin(t)).value, '16%');
    },
  );

  testWidgets(
    'R10K-019 control: paged mode does not offer a strip-only margin control',
    (t) async {
      final panel = _ReaderPanel(42);
      await panel.pump(t, mode: MangaReaderMode.pagedRtl);
      expect(_margin, findsNothing);
      expect(find.bySemanticsLabel('الهامش الجانبي'), findsNothing);
      expect(panel.updates, isEmpty);
    },
  );
}
