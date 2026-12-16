import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_layout_widgets.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_browse.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_browse.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_list.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_row.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _chapter = MangaChapter(
  id: 'a',
  mangaId: 'm',
  url: 'chapter:a',
  name: 'الفصل الثاني عشر: عندما تعود رياح الربيع إلى قريتنا',
  number: 12.5,
);
const _short = MangaChapter(
  id: 'b',
  mangaId: 'm',
  url: 'chapter:b',
  name: 'بداية الحكاية',
  number: 10,
);
const _other = MangaChapter(
  id: 'c',
  mangaId: 'm',
  url: 'chapter:c',
  name: 'ليلة أخرى',
  number: 8,
);
const _boundary = ValueKey('round2-details-fixture');
const _sortKey = ValueKey('episode-sort-toggle');
const _progress = MangaReadingProgress(
  mangaId: 'm',
  chapterId: 'a',
  pageIndex: 2,
  pageCount: 9,
  updatedAt: 0,
);

class _Details extends DetailsController {
  @override
  DetailsState build(String itemUrl) =>
      const DetailsState(selectedDubStatus: DubStatus.subbed);
}

Future<void> _show(
  WidgetTester t,
  Widget body, {
  double scale = 1,
  bool dark = false,
  double width = 320,
  MangaReadingRepository? repo,
}) async {
  t.view
    ..physicalSize = Size(width, 720)
    ..devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final storage = MemoryStorageService();
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        mangaReadingRepositoryProvider.overrideWithValue(
          repo ?? MangaReadingRepository(storage),
        ),
        detailsControllerProvider('test').overrideWith(_Details.new),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: dark
            ? AppTheme.createDarkTheme(null)
            : AppTheme.createLightTheme(null),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: RepaintBoundary(
          key: _boundary,
          child: Scaffold(body: body),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

Widget _list() => const MangaChapterList(chapters: [_chapter, _short, _other]);
Future<void> _font() async {
  final font = FontLoader(AppTheme.appFontFamily);
  for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    font.addFont(
      rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
    );
  }
  await font.load();
  final icons = FontLoader('MaterialIcons')
    ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await icons.load();
}

Widget _language() => Consumer(
  builder: (_, ref, _) {
    final s = ref.watch(detailsControllerProvider('test')).selectedDubStatus;
    return DetailsEpisodeFilterBar(itemUrl: 'test', visible: true, selected: s);
  },
);
Widget _row({
  bool select = false,
  bool read = false,
  bool progress = false,
  VoidCallback? tap,
}) => MangaChapterRow(
  chapter: _chapter,
  selecting: select,
  selected: select,
  onTap: tap ?? () {},
  publishedLabel: 'منذ يومين',
  progress: read
      ? _progress.copyWith(isRead: true)
      : (progress ? _progress : null),
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_font);
  testWidgets('expanded chapter search still fits 320 px at 200% Arabic type', (
    t,
  ) async {
    await _show(t, _list(), scale: 2);
    final launcher = find.byKey(const ValueKey('manga-chapter-search'));
    final reversal = find.byKey(const ValueKey('manga-chapter-sort-toggle'));
    expect(launcher.hitTestable(), findsOneWidget);
    expect(reversal.hitTestable(), findsOneWidget);
    expect(t.getCenter(launcher).dx, greaterThan(t.getCenter(reversal).dx));

    await t.tap(launcher);
    await t.pumpAndSettle();
    final field = find.byKey(const ValueKey('manga-chapter-go-to'));
    expect(field.hitTestable(), findsOneWidget);
    expect(t.getRect(field).left, greaterThanOrEqualTo(0));
    expect(t.getRect(field).right, lessThanOrEqualTo(320));
    for (final name in ['all', 'unread', 'downloaded']) {
      final chip = find.byKey(ValueKey('manga-chapter-filter-$name'));
      expect(chip.hitTestable(), findsOneWidget);
      expect(
        t.widget<ChoiceChip>(chip).labelStyle?.fontFamily,
        AppTheme.appFontFamily,
      );
    }
    expect(reversal.hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'C118 chapter name search requests a keyboard that can enter letters',
    (t) async {
      await _show(t, _list());
      await t.tap(find.byKey(const ValueKey('manga-chapter-search')));
      await t.pumpAndSettle();
      final field = find.byKey(const ValueKey('manga-chapter-go-to'));
      await t.showKeyboard(field);
      final type = t.testTextInput.setClientArgs?['inputType'] as Map?;
      expect(type?['name'], 'TextInputType.text');
      await t.enterText(field, 'الحكاية');
      await t.pumpAndSettle();
      expect(find.text(_short.name), findsOneWidget);
      expect(find.text(_other.name), findsNothing);
    },
  );
  test('C119 Arabic decimal chapter numbers match fractional chapters and title-only sources', () {
    final titleOnly = MangaChapter(
      id: 'special',
      mangaId: 'm',
      url: 'chapter:special',
      name: 'الفصل ١٢٫٥: ملحق',
    );
    expect([_chapter, _other, titleOnly].where(mangaChapterMatcher('١٢٫٥')), [
      _chapter,
      titleOnly,
    ]);
    expect(mangaChapterMatchesQuery(_chapter, '12,5'), isTrue);
  });
  testWidgets(
    'C120 clearing chapter text restores only the active unread filter',
    (t) async {
      final repo = MangaReadingRepository(MemoryStorageService());
      await repo.setReadStates('m', ['c'], read: true);
      await _show(t, _list(), repo: repo);
      await t.tap(find.byKey(const ValueKey('manga-chapter-filter-unread')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('manga-chapter-search')));
      await t.pumpAndSettle();
      await t.enterText(
        find.byKey(const ValueKey('manga-chapter-go-to')),
        'الحكاية',
      );
      await t.pumpAndSettle();
      expect(find.text(_chapter.name), findsNothing);
      final clear = find.byTooltip('مسح بحث الفصول');
      expect(clear, findsOneWidget);
      await t.tap(clear);
      await t.pumpAndSettle();
      expect(find.text(_chapter.name), findsOneWidget);
      expect(find.text(_other.name), findsNothing);
      expect(clear, findsNothing);
    },
  );
  testWidgets(
    'C121 selected chapter announces one selectable action, not two identical targets',
    (t) async {
      int taps = 0;
      await _show(t, _row(select: true, tap: () => taps++));
      final n = t.getSemantics(find.text(_chapter.name));
      expect(n.flagsCollection.isSelected, ui.Tristate.isTrue);
      final hits = find.semantics.byAction(ui.SemanticsAction.tap);
      expect(hits, findsOne);
      await t.tap(find.byIcon(Icons.check_circle_rounded));
      await t.pumpAndSettle();
      expect(taps, 1);

      var downloads = 0;
      await _show(
        t,
        MangaChapterRow(
          chapter: _short,
          onTap: () => taps++,
          action: IconButton(
            tooltip: 'تنزيل الفصل',
            icon: const Icon(Icons.download),
            onPressed: () => downloads++,
          ),
        ),
      );
      await t.tap(find.byTooltip('تنزيل الفصل'));
      await t.pumpAndSettle();
      expect(downloads, 1);
      expect(taps, 1);
    },
  );
  testWidgets(
    'C122 already-read chapters have a noncolor marker without implying selection',
    (t) async {
      await _show(t, _row(read: true));
      expect(find.bySemanticsLabel(RegExp('تمت قراءته')), findsWidgets);
      expect(find.byIcon(Icons.check_circle_outline_rounded), findsOneWidget);
      expect(
        t.getSemantics(find.text(_chapter.name)).flagsCollection.isSelected,
        ui.Tristate.none,
      );
    },
  );
  testWidgets('C123 chapter names remain readable at 200 percent Arabic type', (
    t,
  ) async {
    await _show(t, _row(), scale: 2);
    final p = t.renderObject<RenderParagraph>(find.text(_chapter.name));
    expect(
      p.didExceedMaxLines,
      isFalse,
      reason: 'full chapter name must be visible at large type',
    );
  });
  testWidgets(
    'C124 reading position speaks completed pages in order, not a bare fraction',
    (t) async {
      await _show(t, _row(progress: true));
      expect(find.bySemanticsLabel(RegExp('الصفحة 3 من 9')), findsWidgets);
      expect(
        find.byKey(const ValueKey('manga-chapter-current-progress')),
        findsOneWidget,
      );
      expect(find.semantics.byValue(RegExp(r'[%٪]')), findsNothing);
      // The visible fraction is deliberately hidden upon reaching the last
      // page before a manual read mark. Its progress must remain accessible.
      await _show(
        t,
        MangaChapterRow(
          chapter: _short,
          progress: _progress.copyWith(pageIndex: 8),
        ),
      );
      expect(t.takeException(), isNull);
      expect(find.bySemanticsLabel(RegExp('الصفحة 9 من 9')), findsWidgets);
      expect(find.semantics.byValue(RegExp(r'[%٪]')), findsNothing);
    },
  );
  testWidgets(
    'C125 an episode sort change names its current order and changes the control',
    (t) async {
      bool asc = false;
      await _show(
        t,
        StatefulBuilder(
          builder: (context, ss) => Align(
            alignment: Alignment.topRight,
            child: buildDetailsSortToggle(
              context,
              ascending: asc,
              inkWellKey: _sortKey,
              onTap: () => ss(() => asc = !asc),
            ),
          ),
        ),
      );
      expect(find.semantics.byValue('الأحدث أولاً'), findsOne);
      await t.tap(find.byKey(_sortKey));
      await t.pumpAndSettle();
      expect(asc, isTrue);
      expect(find.semantics.byValue('الأقدم أولاً'), findsOne);
    },
  );
  testWidgets(
    'C126 switching audio announces exactly the new episode language',
    (t) async {
      await _show(t, Align(alignment: Alignment.topRight, child: _language()));
      await t.tap(find.text('دبلجة'));
      await t.pumpAndSettle();
      for (final l in ['دبلجة', 'ترجمة']) {
        final selected = t
            .getSemantics(find.text(l))
            .flagsCollection
            .isSelected;
        expect(
          selected,
          l == 'دبلجة' ? ui.Tristate.isTrue : ui.Tristate.isFalse,
        );
      }
      final selected = find.text('دبلجة');
      final ink = t.widget<Text>(selected).style!.color!;
      final scheme = Theme.of(t.element(selected)).colorScheme;
      final fill = Color.alphaBlend(
        scheme.primary.withValues(alpha: 40 / 255),
        scheme.surfaceContainer,
      );
      final l1 = fill.computeLuminance();
      final l2 = ink.computeLuminance();
      expect((l1 + 0.05) / (l2 + 0.05), greaterThanOrEqualTo(4.5));
    },
  );
  testWidgets('C127 large-type audio button keeps the full Arabic line box', (
    t,
  ) async {
    await _show(
      t,
      Align(alignment: Alignment.topRight, child: _language()),
      scale: 2,
    );
    final r = t.renderObject<RenderParagraph>(find.text('دبلجة'));
    final boxes = r.getBoxesForSelection(
      const TextSelection(baseOffset: 0, extentOffset: 5),
    );
    expect(
      boxes.last.bottom,
      lessThanOrEqualTo(r.size.height + 0.5),
      reason: 'Arabic ascenders/descenders must not spill out of their box',
    );
  });
  testWidgets(
    'C128 a deep episode range fits next to sort even at 200 percent type',
    (t) async {
      addTearDown(resetEpisodeBrowse);
      episodeRangeIndex.value = 8;
      final eps = [
        for (var i = 1; i <= 912; i++)
          Episode(name: 'الحلقة $i', url: 'e$i', episode: i),
      ];
      await _show(
        t,
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: EpisodeBrowseBar(
            episodes: eps,
            trailing: const SizedBox(width: 48, height: 48),
          ),
        ),
        scale: 2,
      );
      expect(t.takeException(), isNull);
      final menu = find.byKey(const ValueKey<String>('episode-range-menu'));
      await t.tap(menu);
      await t.pumpAndSettle();
      final first = find.byKey(const ValueKey<String>('episode-range-0'));
      await t.ensureVisible(first);
      await t.tap(first);
      await t.pumpAndSettle();
      expect(episodeRangeIndex.value, 0);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'golden: chapter reading state and full Arabic titles at large type',
    (t) async {
      await _show(
        t,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.all(14),
              child: Text(
                'فصول المانجا',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ),
            _row(read: true),
            const Divider(height: 1),
            MangaChapterRow(
              chapter: _short,
              progress: _progress,
              onTap: () {},
              publishedLabel: 'منذ ثلاثة أيام',
            ),
          ],
        ),
        scale: 2,
        dark: true,
      );
      await expectLater(
        find.byKey(_boundary),
        matchesGoldenFile('goldens/details_chapters_large_ar.png'),
      );
      await _show(
        t,
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'الحلقات',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              _language(),
            ],
          ),
        ),
        scale: 2,
      );
      await expectLater(
        find.byKey(_boundary),
        matchesGoldenFile('goldens/details_languages_large_ar.png'),
      );
    },
    skip: !Platform.isLinux,
  );
}
