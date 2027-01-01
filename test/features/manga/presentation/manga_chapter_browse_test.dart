import 'dart:async';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_browse.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_list.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/haptic_probe.dart';

final class _Storage extends StorageService {
  final Map<String, String> values = <String, String>{};
  final Map<String, Object?> playerSettings = <String, Object?>{};

  @override
  String? getString(String key) => values[key];

  @override
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (playerSettings[key] ?? defaultValue) as T?;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    playerSettings[key] = value;
  }
}

MangaChapter _chapter(int n) => MangaChapter(
  id: 'c$n',
  mangaId: 'm1',
  url: 'https://example.test/c$n',
  name: 'Chapter $n',
  number: n.toDouble(),
);

/// Newest first, the way sources tend to list them.
final List<MangaChapter> _many = <MangaChapter>[
  for (var n = 120; n >= 1; n--) _chapter(n),
];

Future<MangaReadingRepository> _readUpTo(int last) async {
  final repository = MangaReadingRepository(_Storage());
  await repository.setReadStates('m1', <String>[
    for (var n = 1; n <= last; n++) 'c$n',
  ], read: true);
  return repository;
}

Widget _app(
  MangaReadingRepository repository, {
  List<MangaChapter>? chapters,
  TextDirection direction = TextDirection.ltr,
}) => ProviderScope(
  overrides: [
    storageServiceProvider.overrideWithValue(_Storage()),
    mangaReadingRepositoryProvider.overrideWithValue(repository),
  ],
  child: MaterialApp(
    builder: (_, child) =>
        Directionality(textDirection: direction, child: child!),
    home: Scaffold(body: MangaChapterList(chapters: chapters ?? _many)),
  ),
);

final _searchButton = find.byKey(
  const ValueKey<String>('manga-chapter-search'),
);
final _searchField = find.byKey(const ValueKey<String>('manga-chapter-go-to'));

Future<void> _openSearch(WidgetTester tester) async {
  await tester.tap(_searchButton.hitTestable());
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'open chapter catalogue switches controls and civil dates in place',
    (tester) async {
      final language = ValueNotifier(const Locale('ar'));
      addTearDown(language.dispose);
      const sourceTitle = 'فصل خاص من المصدر';
      final rows = [
        MangaChapter(
          id: 'm-locale-special',
          mangaId: 'm1',
          url: 'https://fixture.invalid/m1/special',
          name: sourceTitle,
          publishedAt: DateTime.utc(2025, 12, 2),
        ),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(_Storage()),
            mangaReadingRepositoryProvider.overrideWithValue(
              MangaReadingRepository(_Storage()),
            ),
          ],
          child: ValueListenableBuilder<Locale>(
            valueListenable: language,
            child: MangaChapterList(chapters: rows),
            builder: (_, locale, chapters) => MaterialApp(
              locale: locale,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(body: chapters),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('غير المقروءة'), findsOneWidget);
      expect(find.text('2025-12-02'), findsOneWidget);
      language.value = const Locale('en');
      await tester.pumpAndSettle();
      expect(find.text('Unread'), findsOneWidget);
      expect(find.text('Downloaded'), findsOneWidget);
      expect(find.text('Dec 2, 2025'), findsOneWidget);
      expect(
        find.textContaining(sourceTitle, findRichText: true),
        findsOneWidget,
      );
      await tester.tap(find.text('Downloaded'));
      await tester.pumpAndSettle();
      expect(find.text('No chapters here'), findsOneWidget);
      language.value = const Locale('ar');
      await tester.pumpAndSettle();
      expect(find.text('لا توجد فصول هنا'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  group('ranges and go-to', () {
    test(
      'descending chapter groups never require a full temporary catalog',
      () {
        final rows = <MangaChapter>[
          for (var n = 1603; n >= 1; n--) _chapter(n),
        ];
        final mixed = [
          ...rows.take(731),
          const MangaChapter(
            id: 'special',
            mangaId: 'm1',
            url: 'https://example.test/special',
            name: 'Special',
          ),
          ...rows.skip(731),
        ];
        final copies = <int>[];
        runZoned(
          () {
            final normal = mangaChapterRanges(rows);
            final special = mangaChapterRanges(mixed, size: 37);
            expect(normal.length, 33);
            expect(normal.last.length, 3);
            expect(special.last.length, 13);
            final flatNormal = normal.expand((group) => group).toList();
            final flatMixed = special.expand((group) => group).toList();
            for (var i = 0; i < rows.length; i++) {
              expect(flatNormal[i], same(rows[rows.length - 1 - i]));
            }
            for (var i = 0; i < mixed.length; i++) {
              expect(flatMixed[i], same(mixed[mixed.length - 1 - i]));
            }
            final original = rows.last;
            normal.first[0] = _chapter(8000);
            expect(rows.last, same(original));
          },
          zoneSpecification: ZoneSpecification(
            print: (self, parent, zone, line) {
              const prefix = 'DETAILS0224_RANGE_TEMP_REFS=';
              if (line.startsWith(prefix)) {
                copies.add(int.parse(line.substring(prefix.length)));
              }
            },
          ),
        );
        if (const bool.fromEnvironment('AW_CYCLE0224_INSTRUMENTED')) {
          final count = copies.fold<int>(0, (a, b) => a + b);
          print('DETAILS0224 temporary descending catalog refs=$count');
          const stock = bool.fromEnvironment('AW_CYCLE0224_STOCK');
          expect(count, stock ? 3207 : 0);
        }
      },
    );

    test('ranges run in reading order, fifty at a time', () {
      final ranges = mangaChapterRanges(_many);
      expect(ranges, hasLength(3));
      expect(mangaChapterRangeLabel(ranges[0], 0), '1–50');
      expect(mangaChapterRangeLabel(ranges[2], 2), '101–120');
    });

    test('reading order matches numeric sort with ties and shuffled input', () {
      final chapters = [for (var i = 48; i >= 0; i--) _chapter((i * 13) % 17)];
      final expected = [...chapters]
        ..sort((a, b) => a.number!.compareTo(b.number!));
      expect(mangaChaptersInReadingOrder(chapters), orderedEquals(expected));
    });

    test('descending numbered ends still reverse an unnumbered special', () {
      const special = MangaChapter(
        id: 'special',
        mangaId: 'm1',
        url: 'https://example.test/special',
        name: 'Special',
      );
      final descending = [_chapter(2), special, _chapter(1)];
      expect(
        mangaChaptersInReadingOrder(descending),
        orderedEquals(descending.reversed),
      );
    });

    test('a typed number finds that chapter, or the next one there is', () {
      final gappy = <MangaChapter>[_chapter(1), _chapter(2), _chapter(5)];
      expect(mangaChapterForNumber(gappy, 2)?.id, 'c2');
      expect(mangaChapterForNumber(gappy, 3)?.id, 'c5');
      expect(mangaChapterForNumber(gappy, 9), isNull);
    });

    test('a list without numbers keeps its own order', () {
      const unnumbered = <MangaChapter>[
        MangaChapter(id: 'a', mangaId: 'm1', url: 'a', name: 'Prologue'),
        MangaChapter(id: 'b', mangaId: 'm1', url: 'b', name: 'Extra'),
      ];
      expect(mangaChaptersInReadingOrder(unnumbered).map((c) => c.id), [
        'a',
        'b',
      ]);
    });
  });

  group('chapter list tools', () {
    testWidgets(
      'shows the full catalog and a round expanding search instead of ranges',
      (tester) async {
        await tester.pumpWidget(_app(await _readUpTo(0)));

        expect(find.text('كل الفصول'), findsNothing);
        expect(
          find.byKey(const ValueKey('manga-chapter-range-menu')),
          findsNothing,
        );
        expect(find.text('Chapter 120'), findsOneWidget);
        expect(_searchField, findsNothing);
        expect(tester.getSize(_searchButton), const Size.square(44));
        expect(find.byTooltip('ابحث عن فصل'), findsOneWidget);

        await _openSearch(tester);
        expect(tester.getSize(_searchButton).width, greaterThan(44));
        final editor = find.descendant(
          of: _searchField,
          matching: find.byType(EditableText),
        );
        expect(tester.widget<EditableText>(editor).focusNode.hasFocus, isTrue);
        // This would be outside either of the first two old range groups.
        await tester.enterText(_searchField, 'Chapter 120');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('manga-chapter-row-c120')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('manga-chapter-row-c119')),
          findsNothing,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(_searchField, findsNothing);
        expect(tester.getSize(_searchButton), const Size.square(44));
        expect(
          find.byKey(const ValueKey('manga-chapter-row-c119')),
          findsOneWidget,
        );
      },
    );

    testWidgets('the unread filter still checks cloud and local progress', (
      tester,
    ) async {
      final repository = MangaReadingRepository(
        _Storage(),
        isCloudRead: (_, id) => id == 'c120',
      );
      await repository.setReadStates('m1', ['c119'], read: true);
      await tester.pumpWidget(_app(repository, direction: TextDirection.rtl));
      final unread = find.byKey(
        const ValueKey<String>('manga-chapter-filter-unread'),
      );
      final reversal = find.byKey(
        const ValueKey<String>('manga-chapter-sort-toggle'),
      );
      expect(
        tester.getCenter(_searchButton).dx,
        greaterThan(tester.getCenter(reversal).dx),
      );
      await tester.tap(unread.hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('Chapter 118'), findsOneWidget);
      expect(find.text('Chapter 119'), findsNothing);
      expect(find.text('Chapter 120'), findsNothing);
    });

    testWidgets('search keeps only the chapters it matches', (tester) async {
      await tester.pumpWidget(_app(await _readUpTo(0)));
      await _openSearch(tester);

      await tester.enterText(
        find.byKey(const ValueKey<String>('manga-chapter-go-to')),
        '7',
      );
      await tester.pumpAndSettle();

      // As the anime episode search: 7, and 70 to 79, and nothing else.
      expect(find.text('Chapter 79'), findsOneWidget);
      expect(find.text('Chapter 80'), findsNothing);
      expect(find.text('Chapter 120'), findsNothing);

      await tester.enterText(
        find.byKey(const ValueKey<String>('manga-chapter-go-to')),
        '120',
      );
      await tester.pumpAndSettle();
      expect(find.text('Chapter 120'), findsOneWidget);
      expect(find.text('Chapter 79'), findsNothing);
      expect(find.text('Chapter 12'), findsNothing);
    });

    testWidgets(
      'chapter search refines typing and resets on deletion or mode change',
      (tester) async {
        final long = [
          for (var n = 1800; n > 0; n--) _chapter(n),
          const MangaChapter(
            id: 'alternate',
            mangaId: 'm1',
            url: 'https://example.test/alternate',
            name: '123 special',
            number: 42,
          ),
        ];
        await tester.pumpWidget(_app(await _readUpTo(0), chapters: long));
        await _openSearch(tester);
        final search = find.byKey(
          const ValueKey<String>('manga-chapter-go-to'),
        );

        for (final (query, expected) in [
          ('١', 'Chapter 1800'),
          ('۱۲', 'Chapter 1299'),
          ('123', 'Chapter 1239'),
          ('123 s', '123 special'),
          ('123 sp', '123 special'),
          ('12', 'Chapter 1299'),
          ('', 'Chapter 1800'),
        ]) {
          await tester.enterText(search, query);
          await tester.pumpAndSettle();
          expect(find.text(expected), findsOneWidget);
        }
      },
    );

    testWidgets('a search with no chapter says so', (tester) async {
      await tester.pumpWidget(_app(await _readUpTo(0)));
      await _openSearch(tester);

      await tester.enterText(
        find.byKey(const ValueKey<String>('manga-chapter-go-to')),
        '999',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('manga-chapter-filter-empty')),
        findsOneWidget,
      );

      // Clearing it brings every chapter back.
      await tester.enterText(
        find.byKey(const ValueKey<String>('manga-chapter-go-to')),
        '',
      );
      await tester.pumpAndSettle();
      expect(find.text('Chapter 120'), findsOneWidget);
    });

    testWidgets('unread hides what has been read', (tester) async {
      await tester.pumpWidget(_app(await _readUpTo(119)));

      await tester.tap(
        find.byKey(const ValueKey<String>('manga-chapter-filter-unread')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Chapter 120'), findsOneWidget);
      expect(find.text('Chapter 119'), findsNothing);
    });

    testWidgets('downloaded with none shows a note, not a blank', (
      tester,
    ) async {
      await tester.pumpWidget(_app(await _readUpTo(0)));

      await tester.tap(
        find.byKey(const ValueKey<String>('manga-chapter-filter-downloaded')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('manga-chapter-filter-empty')),
        findsOneWidget,
      );
    });

    testWidgets('chapter tools do not expose a current-chapter shortcut', (
      tester,
    ) async {
      await tester.pumpWidget(_app(await _readUpTo(9)));

      expect(
        find.byKey(const ValueKey<String>('manga-chapter-to-current')),
        findsNothing,
      );
    });

    testWidgets('chapter selection confirms once and clears on route changes', (tester) async {
      await tester.pumpWidget(_app(await _readUpTo(0)));

      final haptics = recordHapticVibrations();
      final row = find.byKey(const ValueKey<String>('manga-chapter-row-c120'));
      await tester.longPress(row);
      await tester.pumpAndSettle();
      expect(find.text('تم تحديد 1'), findsOneWidget);
      expect(haptics, [nativeLongPressImpact]);

      // A repeated hold on the already selected chapter changes nothing.
      await tester.longPress(row);
      await tester.pumpAndSettle();
      expect(find.text('تم تحديد 1'), findsOneWidget);
      expect(haptics, [nativeLongPressImpact]);

      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      navigator.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('next route')),
        ),
      );
      await tester.pumpAndSettle();
      navigator.pop();
      await tester.pumpAndSettle();

      expect(find.text('تم تحديد 1'), findsNothing);
    }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

    testWidgets('the current chapter is not tinted differently', (
      tester,
    ) async {
      final repository = await _readUpTo(9);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(_Storage()),
            mangaReadingRepositoryProvider.overrideWithValue(repository),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: MangaChapterList(
                chapters: <MangaChapter>[
                  for (var n = 12; n >= 1; n--) _chapter(n),
                ],
              ),
            ),
          ),
        ),
      );

      final row = find.byKey(const ValueKey<String>('manga-chapter-row-c10'));
      expect(row, findsOneWidget);
      final container = tester.widget<AnimatedContainer>(
        find.descendant(of: row, matching: find.byType(AnimatedContainer)),
      );
      final decoration = container.decoration! as BoxDecoration;
      expect(decoration.color, Colors.transparent);
    });
  });

  group('chapter search', () {
    MangaChapter chapter(double? number, String name) => MangaChapter(
      id: name,
      mangaId: 'm',
      url: 'c://$name',
      name: name,
      number: number,
    );

    test('C527 mixed Arabic text and Western digits match a stored Arabic-Indic title', () {
      expect(
        mangaChapterMatchesQuery(chapter(12, 'الفصل ١٢ البداية'), 'الفصل 12'),
        isTrue,
      );
    });

    test('C528 a mixed chapter name query preserves fractional matching across localized decimal marks', () {
      expect(
        mangaChapterMatchesQuery(chapter(12.5, 'الفصل 12٫5'), 'الفصل ١٢٫٥'),
        isTrue,
      );
      expect(
        mangaChapterMatchesQuery(chapter(12.4, 'الفصل 12٫4'), 'الفصل ١٢٫٥'),
        isFalse,
      );
    });

    test('C529 a pasted full-width numeric prefix matches the programme chapter number', () {
      expect(mangaChapterMatchesQuery(chapter(129, 'البداية'), '１２'), isTrue);
      expect(mangaChapterMatchesQuery(chapter(29, 'البداية'), '１２'), isFalse);
    });

    test('C530 full-width numbers in an unnumbered title keep fractional search available', () {
      expect(
        mangaChapterMatchesQuery(chapter(null, 'Chapter １２．５'), '12.5'),
        isTrue,
      );
    });

    test(
      'C531 a title query with a literal comma keeps the literal punctuation',
      () {
        expect(
          mangaChapterMatchesQuery(
            chapter(9, 'مغامرة, جديدة'),
            'مغامرة, جديدة',
          ),
          isTrue,
        );
        expect(
          mangaChapterMatchesQuery(
            chapter(9, 'مغامرة. جديدة'),
            'مغامرة, جديدة',
          ),
          isFalse,
        );
      },
    );

    test('C532 a numbered chapter marker outranks an earlier volume number when the catalogue has no number', () {
      final extra = chapter(null, 'الجزء ٢ - الفصل ٥٠');
      expect(mangaChapterMatchesQuery(extra, '50'), isTrue);
      expect(mangaChapterMatchesQuery(extra, '2'), isFalse);
    });

    testWidgets(
      'C533 mixed localized query respects an active unread filter and clears back to its group',
      (t) async {
        MangaChapter named(int n, String name) => MangaChapter(
          id: 'c$n',
          mangaId: 'm1',
          url: 'https://example.test/c$n',
          name: name,
          number: n.toDouble(),
        );
        final first = named(1, 'الفصل ١ - البداية');
        final next = named(12, 'الفصل ١٢ - الانطلاق');
        final other = named(24, 'الفصل ٢٤ - العودة');
        await t.pumpWidget(
          _app(
            await _readUpTo(1),
            chapters: [other, next, first],
            direction: TextDirection.rtl,
          ),
        );
        final unread = find.byKey(
          const ValueKey<String>('manga-chapter-filter-unread'),
        );
        await t.tap(unread.hitTestable());
        await t.pumpAndSettle();
        await _openSearch(t);
        final search = find.byKey(
          const ValueKey<String>('manga-chapter-go-to'),
        );
        await t.enterText(search, 'الفصل 12');
        await t.pumpAndSettle();
        expect(find.text(next.name), findsOneWidget);
        expect(find.text(first.name), findsNothing);
        expect(find.text(other.name), findsNothing);
        final clear = find.byTooltip('مسح بحث الفصول');
        await t.tap(clear.hitTestable());
        await t.pumpAndSettle();
        expect(find.text(next.name), findsOneWidget);
        expect(find.text(other.name), findsOneWidget);
        expect(find.text(first.name), findsNothing);
        expect(t.widget<ChoiceChip>(unread).selected, isTrue);
      },
    );

    test('C534 actual chapter numbers keep authority while a phrase still searches its rendered words', () {
      final selected = chapter(2, 'الجزء 99 - الفصل 10');
      expect(mangaChapterMatchesQuery(selected, '2'), isTrue);
      expect(mangaChapterMatchesQuery(selected, '99'), isFalse);
      expect(mangaChapterMatchesQuery(selected, 'الجزء 99'), isTrue);
    });

    test('a number keeps the chapters that start with it', () {
      expect(mangaChapterMatchesQuery(chapter(1, 'الفصل 1'), '1'), isTrue);
      expect(mangaChapterMatchesQuery(chapter(10, 'الفصل 10'), '1'), isTrue);
      expect(mangaChapterMatchesQuery(chapter(21, 'الفصل 21'), '1'), isFalse);
      expect(
        mangaChapterMatchesQuery(chapter(12.5, 'الفصل 12.5'), '12.'),
        isTrue,
      );
    });

    test('Arabic digits find the same chapter', () {
      expect(mangaChapterMatchesQuery(chapter(47, 'الفصل 47'), '٤٧'), isTrue);
    });

    test('a chapter with no number is found by the number in its name', () {
      expect(
        mangaChapterMatchesQuery(chapter(null, 'Chapter 305'), '30'),
        isTrue,
      );
    });

    test('words search the name', () {
      expect(
        mangaChapterMatchesQuery(
          chapter(3, 'الفصل 3 - الوقوع في الفخ'),
          'الفخ',
        ),
        isTrue,
      );
      expect(mangaChapterMatchesQuery(chapter(3, 'الفصل 3'), 'الفخ'), isFalse);
      expect(mangaChapterMatchesQuery(chapter(3, 'الفصل 3'), '  '), isTrue);
    });
  });
}
