import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_chapter_transition_page.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_paged_reader.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_image_actions_sheet.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/reader_chapter_flow.dart';

const current = MangaChapter(
  id: 'a',
  mangaId: 'm',
  url: 'a',
  name: 'عودة إلى القرية',
);
const next = MangaChapter(
  id: 'b',
  mangaId: 'm',
  url: 'b',
  name: 'الطريق إلى الجبل',
);
const shotKey = ValueKey('reader-surface');
const goKey = ValueKey('manga-reader-next-chapter-transition');

Future<void> scene(
  WidgetTester t,
  Widget widget, {
  Size size = const Size(320, 680),
  double scale = 2,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.createDarkTheme(null),
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: RepaintBoundary(
            key: shotKey,
            child: Scaffold(body: widget),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

Widget completion({
  MangaReaderMode mode = MangaReaderMode.pagedRtl,
  VoidCallback? onContinue,
  bool last = false,
}) => MangaReaderChapterTransitionPage(
  currentChapter: current,
  nextChapter: last ? null : next,
  mangaName: 'رحلة القمر',
  readerMode: mode,
  onContinue: onContinue,
);
Widget actions({VoidCallback? onShare}) => MangaReaderImageActionsSheet(
  onSetCover: () {},
  onShare: onShare ?? () {},
  onSave: () {},
);
int wordLines(RenderParagraph p, String label) =>
    RegExp(r'\S+')
        .allMatches(label)
        .map(
          (w) => p
              .getBoxesForSelection(
                TextSelection(baseOffset: w.start, extentOffset: w.end),
              )
              .map((box) => box.top)
              .toSet()
              .length,
        )
        .fold(0, (a, b) => a > b ? a : b);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$w.ttf'));
    }
    await font.load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  testWidgets('a deep chapter opens on the selected row without a scroll', (
    t,
  ) async {
    await openReaderFixture(t);
    await openChapterSheet(t);
    expect(chapterTile(741).hitTestable(), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
    await openReaderFixture(t, current: 999);
    await openChapterSheet(t);
    final last = chapterTile(999);
    expect(last.hitTestable(), findsOneWidget);
    final viewport = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byType(Scrollable),
    );
    expect(
      t.getBottomRight(last).dy,
      closeTo(t.getBottomRight(viewport).dy, 1),
    );
  });
  testWidgets(
    'short chapter picker keeps the current row reachable after rotation',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 844);
      addTearDown(t.view.reset);
      await openReaderFixture(t, count: 3, current: 2, scale: 3);
      await openChapterSheet(t);
      final current = chapterTile(2);
      expect(current.hitTestable(), findsOneWidget, reason: 'initial portrait');

      t.view.physicalSize = const Size(844, 390);
      await finishReaderRoute(t);
      final focused = FocusManager.instance.primaryFocus?.context;
      final tile = focused?.findAncestorWidgetOfExactType<ListTile>();
      expect((tile?.title as Text?)?.data, chapterName(2));
      expect(
        current.hitTestable(),
        findsOneWidget,
        reason: 'rotated landscape',
      );
      await t.binding.handlePopRoute();
      await finishReaderRoute(t);
      expect(find.byType(BottomSheet), findsNothing);
      expect(
        find.descendant(of: readerTitle, matching: find.text(chapterName(2))),
        findsOneWidget,
      );

      await openChapterSheet(t);
      expect(
        current.hitTestable(),
        findsOneWidget,
        reason: 'reopened landscape',
      );
      await t.tap(current);
      await finishReaderRoute(t);
      expect(find.byType(BottomSheet), findsNothing);
    },
  );

  testWidgets(
    'earlier neighbours retain chronological visual and semantic indices',
    (t) async {
      await openReaderFixture(t, count: 10, current: 4);
      await openChapterSheet(t);
      await t.drag(chapterTile(4), const Offset(0, 60));
      await finishReaderRoute(t);
      for (final i in [2, 3]) {
        final tile = chapterTile(i);
        expect(tile.hitTestable(), findsOneWidget);
        final semantic = t.widget<IndexedSemantics>(
          find
              .ancestor(of: tile, matching: find.byType(IndexedSemantics))
              .first,
        );
        expect(semantic.index, i);
      }
      expect(
        t.getCenter(chapterTile(2)).dy,
        lessThan(t.getCenter(chapterTile(3)).dy),
      );
    },
  );
  testWidgets(
    'decimal chapters without titles have a name in chrome and picker',
    (t) async {
      await openReaderFixture(t, count: 3, current: 1, blankName: true);
      final fallback = find.text('الفصل 1.5');
      expect(
        find.descendant(of: readerTitle, matching: fallback),
        findsOneWidget,
      );
      await openChapterSheet(t);
      expect(find.widgetWithText(ListTile, 'الفصل 1.5'), findsOneWidget);
    },
  );
  testWidgets('picker has an Arabic heading for heading-based navigation', (
    t,
  ) async {
    await openReaderFixture(t, count: 4, current: 1);
    await openChapterSheet(t);
    final heading = t.semantics
        .simulatedAccessibilityTraversal()
        .map((n) => n.getSemanticsData())
        .where((d) => d.label == 'الفصول' && d.flagsCollection.isHeader);
    expect(heading, hasLength(1));
  });
  testWidgets(
    'chapter selection and Back act on the right route',
    readerChapterJourney,
  );
  testWidgets(
    'chapter selection and Back lazily mount and release a large catalogue',
    (t) async {
      await openReaderFixture(t);
      await openChapterSheet(t);
      final tiles = find.byType(ListTile, skipOffstage: false);
      final built = tiles.evaluate().length;
      final onStage = find.byType(ListTile).evaluate().length;
      debugPrint(
        'chapter tiles mounted including offstage: $built / 1000; on stage: $onStage',
      );
      expect(built, inInclusiveRange(1, 35));
      await t.binding.handlePopRoute();
      await finishReaderRoute(t);
      for (var i = 0; i < 12 && tiles.evaluate().isNotEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(tiles, findsNothing);
    },
  );
  testWidgets(
    'a one-chapter catalogue wraps its contents instead of covering the book',
    (t) async {
      await openReaderFixture(t, count: 1, current: 0);
      await openChapterSheet(t);
      final h = t.getSize(find.byType(BottomSheet)).height;
      debugPrint('single-chapter sheet: $h logical px');
      expect(h, lessThan(220));
    },
  );
  testWidgets('narrow completion preserves both full Arabic chapter names', (
    t,
  ) async {
    await scene(t, completion(onContinue: () {}));
    debugPrint(
      'chapter caption bounds: ${t.getRect(find.text('الفصل التالي'))}',
    );
    for (final c in [current, next]) {
      final p = t.renderObject<RenderParagraph>(find.text(c.name));
      expect(p.didExceedMaxLines, isFalse, reason: c.name);
      expect(wordLines(p, c.name), 1, reason: c.name);
    }
    const long = MangaChapter(
      id: 'special',
      mangaId: 'm',
      url: 'special',
      name: 'الرحلة إلى الجبال البعيدة في الليلة الموعودة عند اكتمال القمر',
    );
    await scene(
      t,
      const MangaReaderChapterTransitionPage(
        currentChapter: current,
        nextChapter: long,
        mangaName: 'رحلة القمر',
        readerMode: MangaReaderMode.pagedRtl,
      ),
    );
    expect(
      t.renderObject<RenderParagraph>(find.text(long.name)).didExceedMaxLines,
      isFalse,
    );
  });
  testWidgets(
    'short vertical completion respects large text instead of shrinking the entire page',
    (t) async {
      var calls = 0;
      await scene(
        t,
        completion(mode: MangaReaderMode.vertical, onContinue: () => calls++),
        size: const Size(420, 250),
      );
      final p = t.renderObject<RenderBox>(find.text('نهاية الفصل'));
      final a = p.localToGlobal(Offset.zero);
      final b = p.localToGlobal(const Offset(0, 100));
      debugPrint('requested text renders at ${(b - a).distance}%');
      expect((b - a).distance, closeTo(100, 0.01));
      await t.ensureVisible(find.byKey(goKey));
      await t.pumpAndSettle();
      await t.tap(find.byKey(goKey));
      expect(calls, 1);
    },
  );
  testWidgets(
    'scrolling a long chapter handoff cannot turn a horizontal page',
    (t) async {
      var advances = 0;
      await scene(
        t,
        MangaPagedReader(
          pages: const [MangaPage(index: 0, imageUrl: 'fixture:page')],
          initialPage: 0,
          rtl: false,
          onPageChanged: (_) {},
          pageBuilder: (_, page) => const ColoredBox(color: Colors.black),
          trailingPage: completion(
            mode: MangaReaderMode.pagedLtr,
            onContinue: () {},
          ),
          onTrailingAdvance: () => advances++,
        ),
        size: const Size(320, 270),
      );
      final pager = find.byType(PageView);
      t.widget<PageView>(pager).controller!.jumpToPage(1);
      await t.pumpAndSettle();
      final inner = find.descendant(
        of: find.byType(MangaReaderChapterTransitionPage),
        matching: find.byType(Scrollable),
      );
      final position = t.state<ScrollableState>(inner).position;
      expect(position.maxScrollExtent, greaterThan(0));
      position.jumpTo(position.maxScrollExtent);
      await t.pumpAndSettle();
      await t.dragFrom(const Offset(150, 160), const Offset(0, -120));
      await t.pumpAndSettle();
      expect(advances, 0);
      // pagedLtr is a physical left swipe to advance, even under Arabic UI.
      await t.dragFrom(const Offset(170, 160), const Offset(-140, 0));
      await t.pumpAndSettle();
      expect(advances, 1);
    },
  );
  testWidgets(
    'a keyboard reader can activate the next chapter on the paged end screen',
    (t) async {
      var calls = 0;
      await scene(
        t,
        completion(onContinue: () => calls++),
        size: const Size(720, 520),
        scale: 1,
      );
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(calls, 1);
    },
  );
  testWidgets(
    'a continuous reader divider exposes one action named for its destination',
    (t) async {
      var calls = 0;
      await scene(
        t,
        MangaReaderChapterDivider(
          currentChapter: current,
          nextChapter: next,
          mangaName: 'كتاب',
          onContinue: () => calls++,
        ),
        size: const Size(480, 600),
        scale: 1,
      );
      final labels = t.semantics
          .simulatedAccessibilityTraversal()
          .map((n) => n.getSemanticsData())
          .where((d) => d.flagsCollection.isButton == true)
          .map((d) => d.label);
      debugPrint('divider buttons: $labels');
      expect(labels, ['متابعة إلى الفصل التالي: ${next.name}']);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      await t.pumpAndSettle();
      expect(calls, 1);
    },
  );
  testWidgets('the final chapter never advertises an unavailable next action', (
    t,
  ) async {
    var calls = 0;
    await scene(t, completion(last: true, onContinue: () => calls++));
    expect(find.byKey(goKey), findsNothing);
    expect(find.text('أنهيت قراءة رحلة القمر'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(calls, 0);
  });
  testWidgets(
    'large Arabic image actions keep whole words and full-sized targets',
    (t) async {
      await scene(
        t,
        Align(alignment: Alignment.bottomCenter, child: actions()),
      );
      for (final label in ['تعيين كغلاف', 'مشاركة', 'حفظ']) {
        final p = t.renderObject<RenderParagraph>(find.text(label));
        debugPrint('image action $label word lines ${wordLines(p, label)}');
        expect(wordLines(p, label), 1, reason: label);
        final rect = t.getRect(find.widgetWithText(TextButton, label));
        expect(rect.height, greaterThanOrEqualTo(48));
      }
    },
  );
  testWidgets(
    'image action sheet stays usable when landscape constrains its height',
    (t) async {
      var selected = 0;
      await scene(
        t,
        Align(
          alignment: Alignment.bottomCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 95),
            child: actions(onShare: () => selected++),
          ),
        ),
        size: const Size(440, 240),
      );
      expect(t.takeException(), isNull);
      await t.ensureVisible(find.text('مشاركة'));
      await t.pumpAndSettle();
      await t.tap(find.text('مشاركة'));
      expect(selected, 1);
    },
  );
  testWidgets('a wide next card pairs its ink with the primary container', (
    t,
  ) async {
    await scene(
      t,
      completion(onContinue: () {}),
      size: const Size(720, 520),
      scale: 1,
    );
    final text = find.text(next.name);
    final p = t.renderObject<RenderParagraph>(text);
    final ink = p.text.style?.color;
    final colors = Theme.of(t.element(text)).colorScheme;
    final wanted = colors.onPrimaryContainer;
    final caption = t
        .renderObject<RenderParagraph>(find.text('الفصل التالي'))
        .text
        .style!
        .color!;
    final contrast =
        (caption.computeLuminance() + 0.05) /
        (colors.primaryContainer.computeLuminance() + 0.05);
    debugPrint(
      'next-card ink: title=$ink, caption=$caption, background=${colors.primaryContainer}, contrast=$contrast',
    );
    expect(ink, wanted);
    expect(caption, wanted);
    expect(contrast, greaterThanOrEqualTo(4.5));
  });
  testWidgets(
    'reader chapter transition reference image: Arabic 320 x 680 at 200 percent',
    (t) async {
      await scene(t, completion(onContinue: () {}));
      final heading = find.text('نهاية الفصل');
      final ink = t.renderObject<RenderParagraph>(heading).text.style?.color;
      expect(ink, Theme.of(t.element(heading)).colorScheme.onSurface);
      await expectLater(
        find.byKey(shotKey),
        matchesGoldenFile('goldens/chapter_transition_ar_320_200.png'),
      );
    },
    skip: !Platform.isLinux,
    tags: const ['golden'],
  );
}
