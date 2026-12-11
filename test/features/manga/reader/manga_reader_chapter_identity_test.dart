import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/reader_chapter_flow.dart';

void main() {
  testWidgets('chapter C745: exact ID wins when two entries share a URL', (
    tester,
  ) async {
    await openReaderFixture(
      tester,
      count: 3,
      current: 2,
      chapterUrl: (i) => i == 1 ? 'fixture:middle' : 'fixture:common',
    );
    await openChapterSheet(tester);
    final actualRow = tester.widget<ListTile>(chapterTile(2));
    final reusedUrlRow = tester.widget<ListTile>(chapterTile(0));
    expect(actualRow.selected, isTrue);
    expect(reusedUrlRow.selected, isFalse);
    await tester.binding.handlePopRoute();
    await finishReaderRoute(tester);

    const next = ValueKey<String>('manga-reader-next-chapter');
    const previous = ValueKey<String>('manga-reader-previous-chapter');
    expect(tester.widget<IconButton>(find.byKey(next)).onPressed, isNull);
    expect(
      tester.widget<IconButton>(find.byKey(previous)).onPressed,
      isNotNull,
    );
    await tester.tap(find.byKey(previous));
    await finishReaderRoute(tester);
    expect(
      find.descendant(of: readerTitle, matching: find.text(chapterName(1))),
      findsOneWidget,
    );
  });
}
