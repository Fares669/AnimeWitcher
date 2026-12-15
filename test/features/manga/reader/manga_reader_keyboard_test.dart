import 'package:animewitcher/features/manga/reader/manga_reader_keyboard_handler.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'reader C785: reverse Tab traversal cannot request a chapter before focus moves',
    (tester) async {
      final a = FocusNode();
      final b = FocusNode();
      final root = FocusNode();
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      addTearDown(root.dispose);
      final chapters = <String>[];
      final handler = MangaReaderKeyboardHandler(
        onPreviousChapter: () => chapters.add('previous'),
        onNextChapter: () => chapters.add('next'),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: handler.wrapWithKeyboardListener(
              focusNode: root,
              child: Column(
                children: [
                  TextButton(
                    focusNode: a,
                    onPressed: () {},
                    child: const Text('A'),
                  ),
                  TextButton(
                    focusNode: b,
                    onPressed: () {},
                    child: const Text('B'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      b.requestFocus();
      await tester.pump();
      expect(b.hasPrimaryFocus, isTrue);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(a.hasPrimaryFocus, isTrue);
      expect(
        chapters,
        isEmpty,
        reason: 'Shift is not a chapter turn during desktop traversal',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      expect(chapters, ['next']);
    },
  );

  testWidgets(
    'reader C789: an owned Android volume repeat consumes the event without changing a second page',
    (tester) async {
      final focus = FocusNode();
      addTearDown(focus.dispose);
      var readerTurns = 0;
      var systemEvents = 0;
      final handler = MangaReaderKeyboardHandler(
        onNextPage: () => readerTurns++,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Focus(
            onKeyEvent: (_, event) {
              if (event.logicalKey == LogicalKeyboardKey.audioVolumeDown)
                systemEvents++;
              return KeyEventResult.ignored;
            },
            child: handler.wrapWithKeyboardListener(
              focusNode: focus,
              volumeKeys: true,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      focus.requestFocus();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.audioVolumeDown);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.audioVolumeDown);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.audioVolumeDown);
      expect(readerTurns, 1);
      expect(systemEvents, 0);
    },
  );

  test(
    'Mangayomi keyboard mapping keeps RTL page direction and chapter keys',
    () {
      var previousPage = 0;
      var nextPage = 0;
      var previousChapter = 0;
      var nextChapter = 0;
      var close = 0;
      var fullscreen = 0;

      final handler = MangaReaderKeyboardHandler(
        onEscape: () => close++,
        onFullScreen: () => fullscreen++,
        onPreviousPage: () => previousPage++,
        onNextPage: () => nextPage++,
        onPreviousChapter: () => previousChapter++,
        onNextChapter: () => nextChapter++,
      );

      handler.handleKeyEvent(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.arrowLeft,
          logicalKey: LogicalKeyboardKey.arrowLeft,
          timeStamp: Duration.zero,
        ),
        isReverseHorizontal: true,
      );
      expect(nextPage, 1);
      expect(previousPage, 0);

      handler.handleKeyEvent(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.pageDown,
          logicalKey: LogicalKeyboardKey.pageDown,
          timeStamp: Duration.zero,
        ),
      );
      handler.handleKeyEvent(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.pageUp,
          logicalKey: LogicalKeyboardKey.pageUp,
          timeStamp: Duration.zero,
        ),
      );
      expect(nextChapter, 1);
      expect(previousChapter, 1);

      handler.handleKeyEvent(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.escape,
          logicalKey: LogicalKeyboardKey.escape,
          timeStamp: Duration.zero,
        ),
      );
      handler.handleKeyEvent(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.f11,
          logicalKey: LogicalKeyboardKey.f11,
          timeStamp: Duration.zero,
        ),
      );
      expect(close, 1);
      expect(fullscreen, 1);
    },
  );
}
