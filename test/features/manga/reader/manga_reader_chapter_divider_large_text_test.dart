import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_chapter_transition_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _font = 'Readex Pro';
const _prefix =
    'العودة إلى القرية البعيدة عبر طريق الجبل في ليلة اكتمال القمر: الفصل ';
const _finished = MangaChapter(
  id: 'finished',
  mangaId: 'fixture',
  url: '',
  name: '${_prefix}12',
);
const _next = MangaChapter(
  id: 'next',
  mangaId: 'fixture',
  url: '',
  name: '${_prefix}12.5',
);
final _continue = find.byKey(
  const ValueKey<String>('manga-reader-next-chapter-transition'),
);

Future<void> _pumpDivider(
  WidgetTester tester, {
  required double scale,
  VoidCallback? onContinue,
}) async {
  tester.view.physicalSize = const Size(320, 520);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(fontFamily: _font),
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: Scaffold(
              body: SingleChildScrollView(
                child: MangaReaderChapterDivider(
                  currentChapter: _finished,
                  nextChapter: _next,
                  mangaName: 'حكاية خيالية',
                  onContinue: onContinue,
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

RenderParagraph _title(WidgetTester tester, MangaChapter chapter) =>
    tester.renderObject<RenderParagraph>(find.text(chapter.name));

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
    'R10K-032 large Arabic text keeps the distinct chapter-title endings visible in the divider',
    (tester) async {
      await _pumpDivider(tester, scale: 2);
      final clips = <bool>[];
      final suffixes = <int>[];
      for (final chapter in [_finished, _next]) {
        final paragraph = _title(tester, chapter);
        clips.add(paragraph.didExceedMaxLines);
        final suffix = paragraph.getBoxesForSelection(
          TextSelection(
            baseOffset: _prefix.length,
            extentOffset: chapter.name.length,
          ),
        );
        suffixes.add(suffix.length);
        debugPrint(
          'reader_large_divider title=${chapter.id} clipped=${clips.last} '
          'height=${paragraph.size.height.toStringAsFixed(2)}dp '
          'suffix_boxes=${suffix.length}',
        );
      }
      expect(clips, [false, false]);
      expect(suffixes, everyElement(greaterThanOrEqualTo(1)));
    },
  );

  testWidgets(
    'R10K-033 control: ordinary text keeps the continuous chapter divider compact',
    (tester) async {
      await _pumpDivider(tester, scale: 1);
      for (final chapter in [_finished, _next]) {
        final paragraph = _title(tester, chapter);
        expect(paragraph.maxLines, 2);
        debugPrint(
          'reader_standard_divider title=${chapter.id} height=${paragraph.size.height.toStringAsFixed(2)}dp',
        );
      }
      final size = tester.getSize(find.byType(MangaReaderChapterDivider));
      debugPrint(
        'reader_standard_divider height=${size.height.toStringAsFixed(2)}dp',
      );
      // Keep the 240dp reference seam compact without depending on exact
      // glyph rounding across engines.
      expect(size.height, inInclusiveRange(225, 250));
    },
  );

  testWidgets(
    'R10K-034 control: large continuous divider still scrolls to the next chapter action and fires it once',
    (tester) async {
      var calls = 0;
      await _pumpDivider(tester, scale: 3.2, onContinue: () => calls++);
      await tester.ensureVisible(_continue);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(_continue.hitTestable(), findsOneWidget);
      await tester.tap(_continue);
      await tester.pumpAndSettle();
      expect(calls, 1);
    },
  );
}
