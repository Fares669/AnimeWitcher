import 'dart:ui' show SemanticsAction;

import 'package:animewitcher/features/manga/reader/manga_reader_keyboard_handler.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_page_scrubber.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _DockFixture {
  _DockFixture({required this.vertical});
  final bool vertical;
  final commits = <int>[];
  final outerKeys = <int>[];
  final starts = <int>[];
  var index = 5;
  int? _preview;

  Future<void> pump(WidgetTester tester) async {
    final readerFocus = FocusNode();
    addTearDown(readerFocus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body:
                MangaReaderKeyboardHandler(
                  onPreviousPage: () => outerKeys.add(-1),
                  onNextPage: () => outerKeys.add(1),
                ).wrapWithKeyboardListener(
                  focusNode: readerFocus,
                  isReverseHorizontal: true,
                  child: Center(
                    child: SizedBox(
                      width: vertical ? 56 : 300,
                      height: vertical ? 320 : 56,
                      child: StatefulBuilder(
                        builder: (context, update) => MangaReaderPageScrubber(
                          index: _preview ?? index,
                          lastIndex: 7,
                          vertical: vertical,
                          label: '${(_preview ?? index) + 1}',
                          semanticFormatterCallback: (v) =>
                              'الصفحة ${v.round() + 1} من 8',
                          onChangeStart: (_) {
                            starts.add(index + 1);
                            _preview = index;
                          },
                          onChanged: (v) => update(() => _preview = v.round()),
                          onChangeEnd: (v) => update(() {
                            index = v.round();
                            _preview = null;
                            commits.add(index + 1);
                          }),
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
}

Future<void> _focusSlider(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.tab);
  await tester.pumpAndSettle();
  final control = tester.widget<FocusableActionDetector>(
    find.descendant(
      of: find.byType(Slider),
      matching: find.byType(FocusableActionDetector),
    ),
  );
  expect(control.focusNode!.hasPrimaryFocus, isTrue);
}

void main() {
  testWidgets(
    'R10K-039 focused side Reader scrubber follows physical Down and Up and keeps the final page at its limit',
    (tester) async {
      final fixture = _DockFixture(vertical: true);
      await fixture.pump(tester);
      await _focusSlider(tester);
      for (final key in [
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowUp,
      ]) {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }
      debugPrint(
        'reader_vertical_page_keys committed=${fixture.commits} '
        'start=${fixture.starts} outer=${fixture.outerKeys}',
      );
      expect(fixture.commits, [7, 8, 7]);
      expect(fixture.starts, [6, 7, 8]);
      expect(fixture.outerKeys, isEmpty);
    },
  );

  testWidgets(
    'R10K-040 control: the horizontal RTL Reader scrubber still advances on Left',
    (tester) async {
      final fixture = _DockFixture(vertical: false);
      await fixture.pump(tester);
      await _focusSlider(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(fixture.commits, [7, 6]);
      expect(fixture.outerKeys, isEmpty);
    },
  );

  testWidgets(
    'R10K-041 control: the side scrubber still advances on semantic increase and places the last page lower for touch',
    (tester) async {
      final fixture = _DockFixture(vertical: true);
      await fixture.pump(tester);
      final accessibleSlider = tester.semantics
          .simulatedAccessibilityTraversal()
          .singleWhere(
            (node) => node.getSemanticsData().flagsCollection.isSlider,
          );
      accessibleSlider.owner!.performAction(
        accessibleSlider.id,
        SemanticsAction.increase,
      );
      await tester.pumpAndSettle();
      final track = tester.getRect(find.byType(RotatedBox));
      await tester.tapAt(Offset(track.center.dx, track.bottom - 20));
      await tester.pumpAndSettle();
      await tester.tapAt(Offset(track.center.dx, track.top + 20));
      await tester.pumpAndSettle();
      debugPrint(
        'reader_vertical_touch_semantics committed=${fixture.commits}',
      );
      expect(fixture.commits, [7, 8, 1]);
      expect(fixture.outerKeys, isEmpty);
    },
  );
}
