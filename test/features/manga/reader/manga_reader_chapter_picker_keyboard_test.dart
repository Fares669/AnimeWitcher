import 'dart:ui' show SemanticsAction, Tristate;

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_chapter_picker.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _start = ValueKey('open reader');
const _open = ValueKey('open chapter picker');
const _covered = ValueKey('covering panel');

List<MangaChapter> _chapters(int count) => List.generate(
  count,
  (i) => MangaChapter(
    id: 'chapter-$i',
    mangaId: 'fictional-reader',
    url: 'synthetic-chapter-$i',
    name: 'الفصل ${i + 1}',
    number: i + 1.0,
  ),
);

Finder _tile(int index) => find.widgetWithText(ListTile, 'الفصل ${index + 1}');

class _ReaderModal {
  final navigator = GlobalKey<NavigatorState>();
  final results = <MangaChapter?>[];

  Future<void> open(
    WidgetTester t, {
    int count = 8,
    int current = 4,
    bool light = true,
    bool fromKeyboard = false,
    Locale locale = const Locale('ar'),
    List<MangaChapter>? chapterRows,
  }) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final chapters = chapterRows ?? _chapters(count);
    await t.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: light
            ? AppTheme.createLightTheme(null)
            : AppTheme.createDarkTheme(null),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              key: _start,
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (context) {
                    return Scaffold(
                      body: TextButton(
                        key: _open,
                        autofocus: true,
                        onPressed: () async {
                          final picked =
                              await showModalBottomSheet<MangaChapter>(
                                context: context,
                                showDragHandle: true,
                                builder: (_) => MangaReaderChapterPicker(
                                  chapters: chapters,
                                  currentIndex: current,
                                ),
                              );
                          results.add(picked);
                        },
                        child: const Text('الفصول'),
                      ),
                    );
                  },
                ),
              ),
              child: const Text('القارئ'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.byKey(_start));
    await t.pumpAndSettle();
    if (fromKeyboard) {
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
    } else {
      await t.tap(find.byKey(_open));
    }
    await t.pumpAndSettle();
    expect(find.byType(MangaReaderChapterPicker), findsOneWidget);
  }

  void cover() => navigator.currentState!.push(
    MaterialPageRoute<void>(
      builder: (context) =>
          const Scaffold(body: Text('نافذة أخرى', key: _covered)),
    ),
  );
}

double _contrast(Color foreground, Color background) {
  final a = foreground.computeLuminance();
  final b = background.computeLuminance();
  return a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
}

void _verifySelectedRowContrast(WidgetTester t, {required String mode}) {
  final selected = _tile(4);
  final title = find.descendant(of: selected, matching: find.text('الفصل 5'));
  final icon = find.descendant(
    of: selected,
    matching: find.byIcon(Icons.menu_book_rounded),
  );
  final material = t
      .widgetList<Material>(
        find.ancestor(of: selected, matching: find.byType(Material)),
      )
      .firstWhere((material) => material.color != null);
  final surface = material.color!;
  final rowColor = t.widget<ListTile>(selected).selectedTileColor;
  final background = rowColor == null
      ? surface
      : Color.alphaBlend(rowColor, surface);
  final foreground = t.renderObject<RenderParagraph>(title).text.style!.color!;
  final iconColor = IconTheme.of(t.element(icon)).color!;
  final titleRatio = _contrast(foreground, background);
  final iconRatio = _contrast(iconColor, background);
  debugPrint(
    'chapter_picker $mode title=${titleRatio.toStringAsFixed(2)}:1 icon=${iconRatio.toStringAsFixed(2)}:1',
  );
  expect(titleRatio, greaterThanOrEqualTo(4.5));
  expect(iconRatio, greaterThanOrEqualTo(3));
}

void main() {
  testWidgets(
    'R10K-001 selected chapter text and icon remain readable in light mode',
    (t) async {
      await _ReaderModal().open(t);
      _verifySelectedRowContrast(t, mode: 'light');
    },
  );

  testWidgets(
    'R10K-002 keyboard opens at the current chapter and Down reaches its neighbour',
    (t) async {
      final fixture = _ReaderModal();
      await fixture.open(t, count: 1000, current: 741, fromKeyboard: true);
      final focused = FocusManager.instance.primaryFocus!.context;
      final row = focused?.findAncestorWidgetOfExactType<ListTile>();
      expect((row?.title as Text?)?.data, 'الفصل 742');
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(fixture.results.single?.id, 'chapter-742');
      expect(find.byKey(_open), findsOneWidget);
    },
  );

  testWidgets('R10K-003 a second queued activation does not close the reader', (
    t,
  ) async {
    final fixture = _ReaderModal();
    await fixture.open(t, count: 3, current: 1);
    final choose = t.widget<ListTile>(_tile(2)).onTap!;
    choose();
    choose(); // e.g. a second touch or accessibility activation during close.
    await t.pumpAndSettle();
    expect(fixture.results.single?.id, 'chapter-2');
    expect(find.byKey(_open), findsOneWidget);
    expect(find.byKey(_start), findsNothing);
  });

  testWidgets('R10K-004 a covered picker does not dismiss the covering route', (
    t,
  ) async {
    final fixture = _ReaderModal();
    await fixture.open(t, count: 3, current: 1);
    final choose = t.widget<ListTile>(_tile(2)).onTap!;
    fixture.cover();
    await t.pump();
    choose();
    await t.pumpAndSettle();
    expect(fixture.results, isEmpty);
    expect(find.byKey(_covered), findsOneWidget);
  });

  testWidgets('R10K-005 control: dark mode selected row stays readable', (
    t,
  ) async {
    await _ReaderModal().open(t, light: false);
    _verifySelectedRowContrast(t, mode: 'dark');
  });

  testWidgets(
    'R10K-006 control: tapping an ordinary row returns the selected chapter once',
    (t) async {
      final fixture = _ReaderModal();
      await fixture.open(t, count: 3, current: 1);
      await t.tap(_tile(0));
      await t.pumpAndSettle();
      expect(fixture.results.single?.id, 'chapter-0');
      expect(find.byKey(_open), findsOneWidget);
    },
  );

  testWidgets(
    'R10K-007 control: long chapter lists open on the current row and stay lazy',
    (t) async {
      await _ReaderModal().open(t, count: 1000, current: 741);
      expect(_tile(741).hitTestable(), findsOneWidget);
      expect(find.byType(ListTile).evaluate().length, inInclusiveRange(1, 35));
    },
  );

  testWidgets(
    'R10K-037 screen readers can choose the precise numbered chapter when titles match',
    (t) async {
      final fixture = _ReaderModal();
      await fixture.open(
        t,
        current: 0,
        chapterRows: const [
          MangaChapter(
            id: 'current',
            mangaId: 'fixture',
            url: '',
            name: 'الفصل 11',
            number: 11,
          ),
          MangaChapter(
            id: 'twelve',
            mangaId: 'fixture',
            url: '',
            name: 'طريق العودة',
            number: 12,
          ),
          MangaChapter(
            id: 'extra',
            mangaId: 'fixture',
            url: '',
            name: 'طريق العودة',
            number: 12.5,
          ),
        ],
      );
      final actions = t.semantics.simulatedAccessibilityTraversal().where((
        node,
      ) {
        final data = node.getSemanticsData();
        return data.label.contains('طريق العودة') &&
            data.hasAction(SemanticsAction.tap);
      }).toList();
      final labels = actions
          .map((node) => node.getSemanticsData().label)
          .toList();
      debugPrint('chapter_picker_matching_title actions=$labels');
      expect(labels, ['الفصل 12، طريق العودة', 'الفصل 12.5، طريق العودة']);
      expect(find.text('طريق العودة'), findsNWidgets(2));
      final target = actions.singleWhere(
        (node) => node.getSemanticsData().label == 'الفصل 12.5، طريق العودة',
      );
      target.owner!.performAction(target.id, SemanticsAction.tap);
      await t.pumpAndSettle();
      expect(fixture.results.single?.id, 'extra');
      expect(find.byKey(_open), findsOneWidget);
    },
  );

  testWidgets('announces duplicate chapter names in the app locale', (t) async {
    const title = 'The Return';
    const canonical = 'Chapter 11: Beginning';
    final fixture = _ReaderModal();
    await fixture.open(
      t,
      locale: const Locale('en'),
      current: 0,
      chapterRows: const [
        MangaChapter(
          id: 'current',
          mangaId: 'fixture',
          url: '',
          name: canonical,
          number: 11,
        ),
        MangaChapter(
          id: 'twelve',
          mangaId: 'fixture',
          url: '',
          name: title,
          number: 12,
        ),
        MangaChapter(
          id: 'extra',
          mangaId: 'fixture',
          url: '',
          name: title,
          number: 12.5,
        ),
      ],
    );
    final labels = t.semantics.simulatedAccessibilityTraversal().where((node) {
      final data = node.getSemanticsData();
      return data.hasAction(SemanticsAction.tap) &&
          (data.label.contains(title) || data.label.contains(canonical));
    });
    expect(labels.map((node) => node.label), [
      canonical,
      'Chapter 12, $title',
      'Chapter 12.5, $title',
    ]);
    expect(find.text(title).hitTestable(), findsNWidgets(2));
    final target = labels.singleWhere(
      (node) => node.label == 'Chapter 12.5, $title',
    );
    target.owner!.performAction(target.id, SemanticsAction.tap);
    await t.pumpAndSettle();
    expect(fixture.results.single?.id, 'extra');
  });

  testWidgets(
    'R10K-056 a digit in a volume title cannot hide the precise chapter action',
    (t) async {
      const title = 'المجلد ٣: طريق العودة';
      final fixture = _ReaderModal();
      await fixture.open(
        t,
        current: 0,
        chapterRows: const [
          MangaChapter(
            id: 'current',
            mangaId: 'fixture',
            url: '',
            name: 'الفصل 11',
            number: 11,
          ),
          MangaChapter(
            id: 'twelve',
            mangaId: 'fixture',
            url: '',
            name: title,
            number: 12,
          ),
          MangaChapter(
            id: 'extra',
            mangaId: 'fixture',
            url: '',
            name: title,
            number: 12.5,
          ),
        ],
      );
      final actions = t.semantics.simulatedAccessibilityTraversal().where((
        node,
      ) {
        final data = node.getSemanticsData();
        return data.label.contains(title) &&
            data.hasAction(SemanticsAction.tap);
      }).toList();
      final labels = actions.map((node) => node.label).toList();
      expect(find.text(title).hitTestable(), findsNWidgets(2));
      debugPrint('chapter_picker_volume_title actions=$labels');
      expect(labels, ['الفصل 12، $title', 'الفصل 12.5، $title']);
      final target = actions.singleWhere(
        (node) => node.label == 'الفصل 12.5، $title',
      );
      target.owner!.performAction(target.id, SemanticsAction.tap);
      await t.pumpAndSettle();
      expect(fixture.results.single?.id, 'extra');
      expect(find.byKey(_open), findsOneWidget);
    },
  );

  testWidgets(
    'R10K-057 control: Arabic decimal and numeric-only titles do not repeat the chapter number',
    (t) async {
      const decimal = 'الفصل ١٢٫٥: طريق العودة';
      const numeric = '۱۲';
      final fixture = _ReaderModal();
      await fixture.open(
        t,
        current: 0,
        chapterRows: const [
          MangaChapter(
            id: 'plain',
            mangaId: 'fixture',
            url: '',
            name: numeric,
            number: 12,
          ),
          MangaChapter(
            id: 'canonical-decimal',
            mangaId: 'fixture',
            url: '',
            name: decimal,
            number: 12.5,
          ),
        ],
      );
      final labels = t.semantics
          .simulatedAccessibilityTraversal()
          .map((node) => node.getSemanticsData())
          .where((data) => data.hasAction(SemanticsAction.tap))
          .map((data) => data.label)
          .where((label) => label.contains(decimal) || label.contains(numeric));
      expect(labels, [numeric, decimal]);
      expect(find.text(numeric).hitTestable(), findsOneWidget);
      expect(find.text(decimal).hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'R10K-038 control: cancel and reopen keeps one correctly marked current chapter without repeating its number',
    (t) async {
      final fixture = _ReaderModal();
      await fixture.open(t, count: 3, current: 1);
      List<String> marked() => t.semantics
          .simulatedAccessibilityTraversal()
          .map((node) => node.getSemanticsData())
          .where(
            (data) =>
                data.flagsCollection.isSelected == Tristate.isTrue &&
                data.hasAction(SemanticsAction.tap),
          )
          .map((data) => data.label)
          .toList();
      expect(marked(), ['الفصل 2']);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(fixture.results, [null]);
      await t.tap(find.byKey(_open));
      await t.pumpAndSettle();
      expect(marked(), ['الفصل 2']);
      expect(fixture.results, [null]);
      expect(find.byIcon(Icons.menu_book_rounded), findsOneWidget);
    },
  );
}
