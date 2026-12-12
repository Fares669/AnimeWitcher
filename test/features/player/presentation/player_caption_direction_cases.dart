part of 'player_subtitle_overlay_test.dart';

void _registerCaptionDirection() {
  const latin = 'See you tomorrow!';
  const arabic = 'سنلتقي غدًا!';
  final view = find.bySubtype<SubtitleView>();

  for (final (code, scenario) in [
    ('P540', 'Arabic terminal punctuation is at the left visual edge'),
    ('P541', 'a leading pause mark is at the right visual edge in Arabic'),
    ('P542', 'an embedded Latin name stays readable inside an Arabic cue'),
    ('P543', 'alternating languages update the same subtitle view'),
    ('P544', 'leading Western digits do not pick the caption direction'),
    ('P545', 'blank lines and numeric time do not own a wrapped Arabic cue'),
    ('P546', 'an English cue keeps its left-to-right punctuation'),
    ('P547', 'a number-only cue keeps the player’s fallback direction'),
    ('P548', 'caption layout stays off the pointer and inside the safe area'),
  ]) {
    testWidgets('$code $scenario', (tester) async {
      final lines = switch (code) {
        'P540' => const [arabic],
        'P541' => const ['…لحظة واحدة'],
        'P542' => const ['رجعنا من Tokyo اليوم!'],
        'P544' => const ['12: استعدوا.'],
        'P545' => const [' ', '00:13', 'انظروا هناك.'],
        'P547' => const ['00:13 – 00:25'],
        'P548' => const ['انتبه للصخرة'],
        _ => const [latin],
      };
      final controller = _MediaPlayer(lines);
      final controls = ValueNotifier(false);
      var pictureTaps = 0;
      tester.view.physicalSize = const Size(560, 300);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const safe = EdgeInsets.fromLTRB(32, 12, 38, 22);
      try {
        await tester.pumpWidget(
          _captionShell(
            _MemorySettings(),
            PlayerSubtitleOverlay(
              controller: _VideoController(controller),
              controlsVisible: controls,
            ),
            padding: safe,
            onBehindTap: () => pictureTaps++,
          ),
        );
        await tester.pumpAndSettle();
        final before = tester.state<SubtitleViewState>(view);
        final text = lines
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty)
            .join('\n');

        RenderParagraph paragraph(String text) =>
            tester.renderObject<RenderParagraph>(find.text(text));

        double glyph(String text, int index) => paragraph(text)
            .getBoxesForSelection(
              TextSelection(baseOffset: index, extentOffset: index + 1),
            )
            .first
            .toRect()
            .center
            .dx;

        void note(String actual) => debugPrint('CAPTION$code $actual');

        switch (code) {
          case 'P540':
            final offset = glyph(text, text.length - 1) - glyph(text, 0);
            note('terminal minus first glyph: ${offset.toStringAsFixed(2)}');
            expect(offset, lessThan(0));
          case 'P541':
            final offset = glyph(text, 0) - glyph(text, 1);
            note('ellipsis minus first letter: ${offset.toStringAsFixed(2)}');
            expect(offset, greaterThan(0));
          case 'P542':
            final start = text.indexOf('Tokyo');
            final latinWidth = glyph(text, start + 4) - glyph(text, start);
            final punctuation = glyph(text, text.length - 1) - glyph(text, 0);
            note('Latin run delta=$latinWidth terminal delta=$punctuation');
            expect(latinWidth, greaterThan(0));
            expect(punctuation, lessThan(0));
          case 'P543':
            expect(paragraph(latin).textDirection, TextDirection.ltr);
            controller.emit([arabic]);
            await tester.pumpAndSettle();
            note('Arabic cue direction=${paragraph(arabic).textDirection}');
            expect(paragraph(arabic).textDirection, TextDirection.rtl);
            expect(tester.state(view), same(before));
            controller.emit([latin]);
            await tester.pumpAndSettle();
            expect(paragraph(latin).textDirection, TextDirection.ltr);
          case 'P544':
            final digitDelta = glyph(text, 1) - glyph(text, 0);
            final punctuation = glyph(text, text.length - 1) - glyph(text, 4);
            note('digit delta=$digitDelta terminal delta=$punctuation');
            expect(digitDelta, greaterThan(0));
            expect(punctuation, lessThan(0));
          case 'P545':
            final firstArabic = text.indexOf('ا');
            final punctuation =
                glyph(text, text.length - 1) - glyph(text, firstArabic);
            note('wrapped cue terminal delta=$punctuation');
            expect(paragraph(text).textDirection, TextDirection.rtl);
            expect(punctuation, lessThan(0));
          case 'P546':
            expect(paragraph(text).textDirection, TextDirection.ltr);
            expect(glyph(text, text.length - 1), greaterThan(glyph(text, 0)));
          case 'P547':
            expect(paragraph(text).textDirection, TextDirection.ltr);
            expect(glyph(text, text.length - 1), greaterThan(glyph(text, 0)));
          case 'P548':
            expect(
              Directionality.of(
                tester.element(find.byType(PlayerSubtitleOverlay)),
              ),
              TextDirection.ltr,
            );
            controls.value = true;
            await tester.pumpAndSettle();
            final rect = tester.getRect(find.text(text));
            expect(rect.left, greaterThanOrEqualTo(safe.left));
            expect(rect.right, lessThanOrEqualTo(560 - safe.right));
            await tester.tapAt(rect.center);
            expect(pictureTaps, 1);
            expect(tester.state(view), same(before));
        }
        expect(controller.streamReads, 1);
        expect(tester.state(view), same(before));
        expect(controller.cues.hasListener, isTrue);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await controller.cues.close();
        controls.dispose();
      }
    });
  }
}
