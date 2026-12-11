import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_browse.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final class _Storage extends StorageService {
  final Map<String, String> values = <String, String>{};
  final Map<String, Object?> playerSettings = <String, Object?>{};

  @override
  String? getString(String key) {
    if (key.startsWith('manga_progress:')) progressReads++;
    return values[key];
  }

  int progressReads = 0;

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

final class _RestorableAccount extends AnimeWitcherAccountService {
  _RestorableAccount(StorageService storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  @override
  bool get hasRestorableSession => true;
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
  AnimeWitcherAccountService? account,
  TextDirection direction = TextDirection.ltr,
}) => ProviderScope(
  overrides: [
    storageServiceProvider.overrideWithValue(_Storage()),
    if (account != null)
      animeWitcherAccountServiceProvider.overrideWithValue(account),
    mangaReadingRepositoryProvider.overrideWithValue(repository),
  ],
  child: MaterialApp(
    builder: (_, child) => Directionality(
      textDirection: direction,
      child: child!,
    ),
    home: Scaffold(body: MangaChapterList(chapters: chapters ?? _many)),
  ),
);

void main() {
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
    testWidgets('opens on every chapter, with the range menu on all', (
      tester,
    ) async {
      await tester.pumpWidget(_app(await _readUpTo(0)));

      expect(find.text('كل الفصول'), findsOneWidget);
      expect(find.text('Chapter 120'), findsOneWidget);
    });

    testWidgets('cloud-read range counts preserve local and cloud status', (
      tester,
    ) async {
      final storage = _Storage();
      final repository = MangaReadingRepository(
        storage,
        isCloudRead: (_, id) => int.parse(id.substring(1)).isEven,
      );
      await repository.setReadStates('m1', ['c1'], read: true);
      final many = [for (var n = 1000; n > 0; n--) _chapter(n)];
      await tester.pumpWidget(_app(repository, chapters: many));
      storage.progressReads = 0;
      await tester.tap(
        find.byKey(const ValueKey<String>('manga-chapter-range-menu')),
      );
      await tester.pumpAndSettle();
      expect(find.text('26/50'), findsOneWidget);
      expect(find.text('25/50'), findsWidgets);
      debugPrint('DETAILS0172 range-menu localReads=${storage.progressReads}');
      await tester.tap(find.text('كل الفصول').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('manga-chapter-filter-unread')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Chapter 999'), findsOneWidget);
      expect(find.text('Chapter 1000'), findsNothing);
    });

    testWidgets(
      'repeat chapter range opens skip progress work until reading changes',
      (tester) async {
        final storage = _Storage();
        final repository = MangaReadingRepository(storage);
        final many = [for (var n = 1000; n > 0; n--) _chapter(n)];
        await tester.pumpWidget(_app(repository, chapters: many));
        final menu = find.byKey(
          const ValueKey<String>('manga-chapter-range-menu'),
        );
        final list = tester.element(find.byType(MangaChapterList));
        final container = ProviderScope.containerOf(list);
        Future<void> open() async {
          await tester.tap(menu);
          await tester.pumpAndSettle();
        }

        Future<void> close() async {
          Navigator.of(list).pop();
          await tester.pumpAndSettle();
        }

        await open();
        expect(find.text('0/50'), findsWidgets);
        await close();
        storage.progressReads = 0;
        await open();
        expect(find.text('0/50'), findsWidgets);
        debugPrint(
          'DETAILS0177 repeat range-menu localReads=${storage.progressReads}',
        );
        const baseline = bool.fromEnvironment('AW_CYCLE0177_STOCK');
        expect(
          storage.progressReads,
          baseline ? greaterThanOrEqualTo(1000) : lessThan(50),
        );
        await close();

        await repository.setReadStates('m1', ['c1'], read: true);
        container.read(mangaReadingRevisionProvider.notifier).bump();
        await tester.pumpAndSettle();
        await open();
        expect(find.text('1/50'), findsOneWidget);
        await close();
      },
    );

    testWidgets(
      'signed-in range counts notice cloud changes even before revision',
      (tester) async {
        final storage = _Storage();
        var cloudRead = false;
        final repository = MangaReadingRepository(
          storage,
          isCloudRead: (_, chapterId) => cloudRead && chapterId == 'c1',
        );
        await tester.pumpWidget(
          _app(repository, account: _RestorableAccount(storage)),
        );
        final list = tester.element(find.byType(MangaChapterList));
        final menu = find.byKey(
          const ValueKey<String>('manga-chapter-range-menu'),
        );
        await tester.tap(menu);
        await tester.pumpAndSettle();
        expect(find.text('1/50'), findsNothing);
        Navigator.of(list).pop();
        await tester.pumpAndSettle();
        cloudRead = true;
        await tester.tap(menu);
        await tester.pumpAndSettle();
        expect(find.text('1/50'), findsOneWidget);
        Navigator.of(list).pop();
        await tester.pumpAndSettle();
      },
    );

    testWidgets('RTL range badges and unread rows use live progress flags', (
      tester,
    ) async {
      final storage = _Storage();
      var extraCloudRead = false;
      final repository = MangaReadingRepository(
        storage,
        isCloudRead: (_, id) {
          final chapter = int.parse(id.substring(1));
          return chapter % 10 == 0 || (chapter == 2 && extraCloudRead);
        },
      );
      for (var n = 1; n <= 120; n++) {
        if (n % 4 != 1 && n % 4 != 2) continue;
        await repository.save(
          MangaReadingProgress(
            mangaId: 'm1',
            chapterId: 'c$n',
            pageIndex: 3,
            pageCount: 9,
            updatedAt: n,
            isRead: n % 4 == 1,
          ),
        );
      }
      await tester.pumpWidget(
        _app(
          repository,
          account: _RestorableAccount(storage),
          direction: TextDirection.rtl,
        ),
      );
      final list = tester.element(find.byType(MangaChapterList));
      final menu = find.byKey(
        const ValueKey<String>('manga-chapter-range-menu'),
      );
      final calls = <String>[];
      Future<void> openAndExpect(String firstRange) async {
        storage.progressReads = 0;
        calls.clear();
        // Keep the tap synchronous with the test zone so the real range-menu
        // builder's temporary-model instrumentation can be observed.
        await runZoned(
          () => tester.tap(menu),
          zoneSpecification: ZoneSpecification(
            print: (_, __, ___, line) {
              if (line == 'DETAILS04_PROGRESS_MODEL') calls.add(line);
            },
          ),
        );
        final menuReads = storage.progressReads;
        await tester.pumpAndSettle();
        expect(find.text(firstRange), findsOneWidget);
        expect(
          Directionality.of(tester.element(find.text(firstRange))),
          TextDirection.rtl,
        );
        expect(find.text('17/50'), findsOneWidget);
        expect(find.text('7/20'), findsOneWidget);
        // Settling the overlay also lays out visible reading rows. The
        // synchronous menu open (above) is the scoped projection workload.
        expect(menuReads, 120 - (extraCloudRead ? 13 : 12));
        if (const bool.fromEnvironment('AW_DETAILS04_INSTRUMENTED')) {
          const stock = bool.fromEnvironment('AW_DETAILS04_STOCK');
          print('DETAILS04_MANGA_MENU stock=$stock models=${calls.length}');
          expect(calls, hasLength(stock ? (extraCloudRead ? 53 : 54) : 0));
        }
      }

      await openAndExpect('18/50');
      Navigator.of(list).pop();
      await tester.pumpAndSettle();
      extraCloudRead = true;
      await openAndExpect('19/50');
      await tester.tap(find.text('الفصول 1–50'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('manga-chapter-filter-unread')),
      );
      await tester.pumpAndSettle();
      // The newest two stored/cloud rows in the selected range do not
      // return when applying the unread filter to the same catalog.
      expect(find.text('Chapter 50'), findsNothing);
      expect(find.text('Chapter 49'), findsNothing);
      expect(find.text('Chapter 48'), findsOneWidget);
    });

    testWidgets('a range narrows the list to its fifty', (tester) async {
      await tester.pumpWidget(_app(await _readUpTo(0)));

      await tester.tap(
        find.byKey(const ValueKey<String>('manga-chapter-range-menu')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('الفصول 51–100').last);
      await tester.pumpAndSettle();

      expect(find.text('الفصول 51–100'), findsOneWidget);
      expect(find.text('Chapter 120'), findsNothing);
      expect(find.text('Chapter 100'), findsOneWidget);
    });

    testWidgets('search keeps only the chapters it matches', (tester) async {
      await tester.pumpWidget(_app(await _readUpTo(0)));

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

    testWidgets('selection clears when another route opens', (tester) async {
      await tester.pumpWidget(_app(await _readUpTo(0)));

      await tester.longPress(
        find.byKey(const ValueKey<String>('manga-chapter-row-c120')),
      );
      await tester.pumpAndSettle();
      expect(find.text('تم تحديد 1'), findsOneWidget);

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
    });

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
