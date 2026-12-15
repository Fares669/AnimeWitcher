import 'package:animewitcher/features/comments/presentation/widgets/comment_context_tag.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget surface(Widget child) => MaterialApp(
    home: Scaffold(
      body: Directionality(
        textDirection: TextDirection.rtl,
        child: Center(child: child),
      ),
    ),
  );
  const label = 'حكايات البحر';
  testWidgets('C023 touch on manga tag outer edge actually opens destination', (
    tester,
  ) async {
    int opens = 0;
    await tester.pumpWidget(
      surface(MangaCommentTag(id: 'm', name: label, onTap: () => opens++)),
    );
    final ink = find.descendant(
      of: find.byType(MangaCommentTag),
      matching: find.byType(InkWell),
    );
    final rect = tester.getRect(ink);
    expect(
      rect.shortestSide,
      greaterThanOrEqualTo(kMinInteractiveDimension),
      reason: 'actual hit box: $rect',
    );
    await tester.tapAt(Offset(rect.center.dx, rect.top + 2));
    await tester.pump();
    expect(opens, 1);
  });
  testWidgets(
    'C024 the manga link has one announced name; plain episode is not a button',
    (tester) async {

      await tester.pumpWidget(
        surface(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              MangaCommentTag(id: 'm', name: label, onTap: () {}),
              const CommentContextTag(Icons.movie, 'حلقة 2'),
            ],
          ),
        ),
      );
      final link = tester.getSemantics(find.byType(MangaCommentTag));
      expect(link.label, label);
      expect(link.flagsCollection.isButton, isTrue);
      final plain = tester.getSemantics(find.text('حلقة 2'));
      expect(plain.label, 'حلقة 2');
      expect(plain.flagsCollection.isButton, isFalse);
    },
  );
}
