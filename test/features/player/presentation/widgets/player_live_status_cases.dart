part of 'player_scrub_safety_test.dart';

void _registerLiveStatus() {
  const visual = 'مباشر';
  const accessible = 'بث مباشر';
  const capture = ValueKey('offline-live-status-frame');
  final label = find.text(visual);
  final spoken = find.semantics.byLabel(accessible);
  final pill = find.ancestor(of: label, matching: find.byType(Container)).first;

  for (final (code, scenario) in [
    (
      'P555',
      'live status stays readable over a white frame under the real chrome',
    ),
    ('P556', 'a narrow TV-width player keeps the full large-type live label'),
    ('P557', 'live status has a single descriptive Arabic accessibility label'),
    (
      'P558',
      'the live indicator never becomes an elapsed toggle or seek action',
    ),
    ('P559', 'on-demand playback still shows the elapsed label, not Live'),
    ('P560', 'live status stays steady as the fake clock changes'),
  ]) {
    testWidgets('$code $scenario', (tester) async {
      final semantics = tester.ensureSemantics();
      _Fixture? fixture;
      try {
        fixture = await _mount(
          tester,
          tv: code == 'P556',
          live: code != 'P559',
          width: code == 'P556' ? 300 : 430,
          textScale: code == 'P556' ? 3.118 : 1,
          liveBackdrop: Colors.white,
          paintKey: capture,
        );

        switch (code) {
          case 'P555':
            final ink = tester.widget<Text>(label).style!.color!;
            final boundary = tester.renderObject<RenderRepaintBoundary>(
              find.byKey(capture),
            );
            final rect = tester.getRect(pill);
            final sample = boundary.globalToLocal(
              Offset(rect.right - 4, rect.center.dy),
            );
            final color = await tester.runAsync(() async {
              final image = await boundary.toImage();
              try {
                final data = (await image.toByteData(
                  format: ImageByteFormat.rawRgba,
                ))!;
                final i =
                    (sample.dy.floor() * image.width + sample.dx.floor()) * 4;
                return Color.fromARGB(
                  data.getUint8(i + 3),
                  data.getUint8(i),
                  data.getUint8(i + 1),
                  data.getUint8(i + 2),
                );
              } finally {
                image.dispose();
              }
            });
            final background = color!.computeLuminance() + 0.05;
            final foreground =
                Color.alphaBlend(ink, color).computeLuminance() + 0.05;
            final ratio = background < foreground
                ? foreground / background
                : background / foreground;
            debugPrint('LIVE555 backing=$color contrast=$ratio');
            expect(ratio, greaterThanOrEqualTo(4.5));
          case 'P556':
            final layout = tester.takeException();
            debugPrint('LIVE556 overflow=${layout != null}');
            expect(layout, isNull);
            final body = tester.getRect(pill);
            final text = tester.getRect(label);
            expect(text.left, greaterThanOrEqualTo(body.left));
            expect(text.right, lessThanOrEqualTo(body.right));
            expect(text.bottom, lessThanOrEqualTo(body.bottom));
            final paragraph = tester.renderObject<RenderParagraph>(label);
            expect(paragraph.didExceedMaxLines, isFalse);
            final glyphs = paragraph.getBoxesForSelection(
              const TextSelection(baseOffset: 0, extentOffset: visual.length),
            );
            expect(glyphs, isNotEmpty);
            for (final glyph in glyphs) {
              final bounds = glyph.toRect().shift(text.topLeft);
              expect(bounds.left, greaterThanOrEqualTo(body.left - 0.1));
              expect(bounds.right, lessThanOrEqualTo(body.right + 0.1));
              expect(bounds.bottom, lessThanOrEqualTo(body.bottom + 0.1));
            }
          case 'P557':
            debugPrint('LIVE557 spoken=${spoken.evaluate().length}');
            expect(spoken, findsOne);
            expect(find.semantics.byLabel(visual), findsNothing);
            final data = spoken.evaluate().single.getSemanticsData();
            expect(data.textDirection, TextDirection.rtl);
            expect(data.flagsCollection.isButton, isFalse);
            expect(data.hasAction(SemanticsAction.tap), isFalse);
          case 'P558':
            expect(label, findsOneWidget);
            final available = tester.getSemantics(label).getSemanticsData();
            expect(available.hasAction(SemanticsAction.tap), isFalse);
            await tester.tap(label);
            expect(fixture.controller.seeks, isEmpty);
            expect(find.text('0:05 / 2:00'), findsNothing);
            expect(
              find.bySemanticsLabel(RegExp('الوقت المتبقي')),
              findsNothing,
            );
          case 'P559':
            expect(find.text('0:05 / 2:00'), findsOneWidget);
            expect(label, findsNothing);
            expect(spoken, findsNothing);
          case 'P560':
            final id = tester.getSemantics(label).id;
            fixture.media.publishPosition(const Duration(seconds: 45));
            await tester.pumpAndSettle();
            expect(label, findsOneWidget);
            expect(tester.getSemantics(label).id, id);
            expect(find.text('0:45 / 2:00'), findsNothing);
            expect(fixture.controller.seeks, isEmpty);
        }
        expect(tester.takeException(), isNull);
      } finally {
        await fixture?.unmount();
        semantics.dispose();
      }
    });
  }
}
