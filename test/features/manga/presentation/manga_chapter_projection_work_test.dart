import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_row.dart';

import 'dart:collection';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/providers/episode_sort_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/download_progress_data.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_list.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
// Keep the Material compatibility API used by the Details widgets.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _CountedChapterList extends ListBase<MangaChapter> {
  _CountedChapterList(int size, {bool descending = false, bool alias = false})
    : _rows = [
        for (var i = 0; i < size; i++)
          _chapter(descending ? size - i : i + 1, alias),
      ];

  static MangaChapter _chapter(int n, bool alias) => MangaChapter(
    id: alias && n == 1550 ? 'c2' : 'c$n',
    mangaId: 'manga',
    url: 'https://manga.fixture/c$n',
    name: 'Fictional Chapter $n',
    number: n.toDouble(),
  );

  final List<MangaChapter> _rows;
  int reads = 0;

  @override
  int get length => _rows.length;

  @override
  set length(int value) => throw UnsupportedError('immutable chart');

  @override
  MangaChapter operator [](int index) {
    reads++;
    return _rows[index];
  }

  @override
  void operator []=(int index, MangaChapter chapter) =>
      throw UnsupportedError('immutable chart');
}

class _Progress extends Notifier<Map<String, DownloadProgressData>> {
  @override
  Map<String, DownloadProgressData> build() => const {};
  void publish(Map<String, DownloadProgressData> next) => state = next;
}

final _progress =
    NotifierProvider<_Progress, Map<String, DownloadProgressData>>(
      _Progress.new,
    );

class _Sort extends EpisodeSortAscendingNotifier {
  @override
  bool build() => true;

  @override
  void setAscending(bool value) => state = value;
}

Future<_Progress> _mount(
  WidgetTester tester,
  List<MangaChapter> chapters, {
  ValueChanged<MangaChapter>? onDownload,
}) async {
  final storage = MemoryStorageService();
  final container = ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(storage),
      mangaReadingRepositoryProvider.overrideWithValue(
        MangaReadingRepository(storage),
      ),
      episodeSortAscendingProvider.overrideWith(_Sort.new),
      downloadProgressProvider.overrideWith((ref) => ref.watch(_progress)),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Scaffold(
          body: MangaChapterList(chapters: chapters, onDownload: onDownload),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container.read(_progress.notifier);
}

DownloadProgressData _status(TaskStatus status, {double progress = .3}) =>
    DownloadProgressData(taskId: 'fixture', progress: progress, status: status);

Finder _row(int n) => find.byKey(ValueKey('manga-chapter-row-c$n'));

Future<void> _downloaded(WidgetTester tester) async {
  await tester.tap(
    find.byKey(const ValueKey('manga-chapter-filter-downloaded')),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final embedded in [false, true]) {
    testWidgets(
      'Manga chapter reading updates stay within affected rows '
      '(embedded=$embedded)',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1150);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final storage = MemoryStorageService();
        final chapters = _CountedChapterList(6);
        final cloudRead = <String>{'c6'};
        final container = ProviderContainer(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            mangaReadingRepositoryProvider.overrideWith((ref) {
              // Match the real repository's lifetime: account changes
              // create a new merged cloud/local view.
              ref.watch(accountDataRevisionProvider);
              return MangaReadingRepository(
                storage,
                isCloudRead: (mangaId, chapterId) =>
                    mangaId == 'manga' && cloudRead.contains(chapterId),
                onChanged: () =>
                    ref.read(mangaReadingRevisionProvider.notifier).bump(),
              );
            }),
            episodeSortAscendingProvider.overrideWith(_Sort.new),
            downloadProgressProvider.overrideWith((ref) => ref.watch(_progress)),
          ],
        );
        addTearDown(container.dispose);
        final opened = <MangaChapter>[];
        final list = MangaChapterList(
          chapters: chapters,
          embedded: embedded,
          onOpen: opened.add,
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: embedded ? CustomScrollView(slivers: [list]) : list,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(MangaChapterRow), findsNWidgets(6));
        MangaChapterRow row(int n) => tester.widget<MangaChapterRow>(_row(n));
        expect(row(6).progress?.isRead, isTrue);
        final toolbar = find.byKey(
          const ValueKey('manga-chapter-filter-all'),
        );
        final toolbarElement = tester.element(toolbar);

        MangaReadingRepository repository() =>
            container.read(mangaReadingRepositoryProvider);
        Future<void> save(
          String mangaId,
          String chapterId,
          int index,
        ) async {
          await repository().save(
            MangaReadingProgress(
              mangaId: mangaId,
              chapterId: chapterId,
              pageIndex: index,
              pageCount: 20,
              updatedAt: index + 1,
            ),
          );
          await tester.pumpAndSettle();
        }

        var listBuilds = 0;
        final rowBuilds = <String>[];
        void resetCounts() {
          listBuilds = 0;
          rowBuilds.clear();
        }

        final previous = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previous?.call(element, builtOnce);
          final widget = element.widget;
          if (widget is MangaChapterList) listBuilds++;
          if (widget is MangaChapterRow) rowBuilds.add(widget.chapter.id);
        };
        const baseline = bool.fromEnvironment('MANGA_CHAPTER_READING_BASELINE');
        try {
          for (var i = 0; i < 8; i++) {
            await save('unrelated-manga', 'c2', i);
          }
          debugPrint(
            'MANGA_CHAPTER_READING embedded=$embedded '
            'unrelated_list_builds=$listBuilds '
            'unrelated_row_builds=${rowBuilds.length}',
          );
          expect(listBuilds, baseline ? 8 : 0);
          expect(rowBuilds.length, baseline ? 48 : 0);
          expect(tester.element(toolbar), same(toolbarElement));
          expect(row(2).progress, isNull);
          // A cloud-only read state is newly allocated by get() each time,
          // but it remains the same exact displayed/account-visible record.
          expect(row(6).progress?.isRead, isTrue);

          resetCounts();
          await save('manga', 'c2', 3);
          debugPrint(
            'MANGA_CHAPTER_READING embedded=$embedded '
            'one_save_list_builds=$listBuilds '
            'one_save_row_builds=${rowBuilds.length}',
          );
          expect(listBuilds, baseline ? 1 : 0);
          expect(rowBuilds.length, baseline ? 6 : 1);
          expect(rowBuilds, contains('c2'));
          expect(row(2).progressLabel, '4/20');
          final meter = find.descendant(
            of: _row(2),
            matching: find.byKey(
              const ValueKey('manga-chapter-current-progress'),
            ),
          );
          expect(tester.widget<LinearProgressIndicator>(meter).value, .2);

          resetCounts();
          await repository().setReadStates('manga', ['c2'], read: true);
          await tester.pumpAndSettle();
          expect(listBuilds, baseline ? 1 : 0);
          expect(rowBuilds.length, baseline ? 6 : 1);
          expect(row(2).progress?.isRead, isTrue);
          expect(row(2).progressLabel, isNull);
          expect(meter, findsNothing);

          // Preserve all fields, not just the pixels shown by the row.
          resetCounts();
          expect(await repository().toggleBookmark('manga', 'c3'), isTrue);
          await tester.pumpAndSettle();
          expect(listBuilds, baseline ? 1 : 0);
          expect(rowBuilds.length, baseline ? 6 : 1);
          expect(row(3).progress?.isBookmarked, isTrue);

          resetCounts();
          cloudRead.clear();
          container.read(accountDataRevisionProvider.notifier).bump();
          await tester.pumpAndSettle();
          expect(row(6).progress, isNull);
          expect(row(2).progress?.isRead, isTrue);
          expect(row(3).progress?.isBookmarked, isTrue);

          // A reading update must not retire an active selection or change
          // its gestures in either the embedded or full-screen layout.
          await tester.longPress(_row(3).hitTestable());
          await tester.pumpAndSettle();
          expect(row(3).selected, isTrue);
          await save('manga', 'c4', 4);
          expect(row(3).selected, isTrue);
          expect(row(4).progressLabel, '5/20');
          await tester.tap(_row(3).hitTestable());
          await tester.pumpAndSettle();
          expect(row(3).selecting, isFalse);
          await tester.tap(_row(1).hitTestable());
          await tester.pumpAndSettle();
          expect(opened.single.id, 'c1');

          // The download subset still uses its independent membership and
          // shows live reading state without rebuilding the subset on
          // unrelated progress.
          final downloads = container.read(_progress.notifier);
          downloads.publish({
            chapters[2].url: _status(TaskStatus.complete),
            chapters[3].url: _status(TaskStatus.complete),
          });
          await _downloaded(tester);
          expect(find.byType(MangaChapterRow), findsNWidgets(2));
          resetCounts();
          await save('manga', 'c4', 9);
          expect(listBuilds, baseline ? 1 : 0);
          expect(rowBuilds.length, baseline ? 2 : 1);
          expect(row(4).progressLabel, '10/20');
          expect(_row(3), findsOneWidget);

          // Unread membership is the list-level dependency that must
          // still refresh when a chapter is explicitly marked.
          await tester.tap(
            find.byKey(const ValueKey('manga-chapter-filter-unread')),
          );
          await tester.pumpAndSettle();
          expect(_row(2), findsNothing);
          expect(_row(4), findsOneWidget);
          await repository().setReadStates('manga', ['c4'], read: true);
          await tester.pumpAndSettle();
          expect(_row(4), findsNothing);
          await repository().setReadStates('manga', ['c2'], read: false);
          await tester.pumpAndSettle();
          expect(_row(2), findsOneWidget);
          expect(row(2).progress?.isRead, isFalse);
        } finally {
          debugOnRebuildDirtyWidget = previous;
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  }

  testWidgets('Manga row actions do not hash chapters for foreign progress', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1150);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final chapters = _CountedChapterList(50);
    final first = chapters.first;
    final last = chapters.last;
    final launched = <MangaChapter>[];
    final progress = await _mount(tester, chapters, onDownload: launched.add);
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(MangaChapterList)),
    );
    final sort = scope.read(episodeSortAscendingProvider.notifier);
    var hashes = 0;
    final previous = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message == 'DETAILS0229_CHAPTER_ACTION_HASH') hashes++;
    };
    addTearDown(() => debugPrint = previous);
    final foreign = {
      'video-1': _status(TaskStatus.running),
      first.url: _status(TaskStatus.running),
      last.url: _status(TaskStatus.running),
    };
    progress.publish(foreign);
    await tester.pumpAndSettle();
    expect(find.byTooltip('جارٍ تنزيل الفصل'), findsOneWidget);
    final cold = hashes;
    hashes = 0;
    for (var tick = 1; tick <= 8; tick++) {
      sort.setAscending(tick.isEven);
      await tester.pumpAndSettle();
      expect(find.byTooltip('جارٍ تنزيل الفصل'), findsOneWidget);
    }
    if (const bool.fromEnvironment('AW_CYCLE0229_INSTRUMENTED')) {
      const stock = bool.fromEnvironment('AW_CYCLE0229_STOCK');
      previous(
        'DETAILS0229 logical hashes cold=$cold, eight sort flips=$hashes',
      );
      if (stock) {
        expect(cold, greaterThan(8));
        expect(hashes, greaterThan(64));
      } else {
        expect(cold, 0);
        expect(hashes, 0);
      }
    }
    final canonical = logicalDownloadIdForMangaChapter(
      mangaId: first.mangaId,
      chapterId: first.id,
    ).value;
    progress.publish({...foreign, canonical: _status(TaskStatus.paused)});
    await tester.pumpAndSettle();
    final own = _row(1);
    expect(
      find.descendant(
        of: own,
        matching: find.byTooltip('التنزيل متوقف مؤقتًا'),
      ),
      findsOneWidget,
    );
    progress.publish(foreign);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: own, matching: find.byTooltip('جارٍ تنزيل الفصل')),
      findsOneWidget,
    );
    progress.publish(const {});
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: own, matching: find.byTooltip('تنزيل الفصل')),
    );
    expect(launched.single, same(first));
  });

  testWidgets('Manga downloaded filter reuses membership across sort flips', (
    tester,
  ) async {
    final chapters = _CountedChapterList(1600);
    final first = chapters.first;
    final last = chapters.last;
    final progress = await _mount(tester, chapters);
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(MangaChapterList)),
    );
    final sort = scope.read(episodeSortAscendingProvider.notifier);
    progress.publish({first.url: _status(TaskStatus.complete)});
    await _downloaded(tester);
    expect(_row(1), findsOneWidget);
    expect(_row(1600), findsNothing);
    chapters.reads = 0;
    for (var tick = 1; tick <= 8; tick++) {
      sort.setAscending(tick.isEven);
      await tester.pump();
      expect(_row(1), findsOneWidget);
      expect(_row(1600), findsNothing);
    }
    print('DETAILS0226 downloaded membership source reads=${chapters.reads}');
    const stock = bool.fromEnvironment('AW_CYCLE0226_STOCK');
    expect(chapters.reads, stock ? 12800 : 0);
    progress.publish({last.url: _status(TaskStatus.complete)});
    await tester.pumpAndSettle();
    expect(_row(1), findsNothing);
    expect(_row(1600), findsOneWidget);
  });

  testWidgets('Manga downloaded filter avoids absent canonical chapter keys', (
    tester,
  ) async {
    final chapters = _CountedChapterList(1600);
    final first = chapters.first;
    final progress = await _mount(tester, chapters);
    var digestBuilds = 0;
    final previous = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message == 'DETAILS0188_CHAPTER_DIGEST') digestBuilds++;
    };
    addTearDown(() => debugPrint = previous);
    progress.publish({
      'dl_other_video': _status(TaskStatus.running),
      first.url: _status(TaskStatus.complete),
    });
    await _downloaded(tester);
    if (const bool.fromEnvironment('AW_CYCLE0188_INSTRUMENTED')) {
      previous('DETAILS0188 chapter hashes=$digestBuilds');
      const stock = bool.fromEnvironment('AW_CYCLE0188_STOCK');
      expect(digestBuilds, stock ? 1600 : 0);
    }
    expect(_row(1), findsOneWidget);
    expect(_row(2), findsNothing);
  });

  testWidgets('Manga downloaded rows ignore byte ticks but retain precedence', (
    tester,
  ) async {
    final chapters = _CountedChapterList(1600);
    final first = chapters.first;
    final canonical = logicalDownloadIdForMangaChapter(
      mangaId: first.mangaId,
      chapterId: first.id,
    ).value;
    final progress = await _mount(tester, chapters);
    Map<String, DownloadProgressData> snapshot(TaskStatus status, int tick) => {
      'dl_other_video': _status(TaskStatus.running, progress: tick / 10),
      first.url: _status(TaskStatus.complete),
      canonical: _status(status, progress: tick / 10),
    };
    progress.publish(snapshot(TaskStatus.running, 1));
    await _downloaded(tester);
    expect(_row(1), findsNothing, reason: 'active canonical overrides alias');

    chapters.reads = 0;
    for (var tick = 2; tick <= 9; tick++) {
      progress.publish(snapshot(TaskStatus.running, tick));
      await tester.pump();
      expect(_row(1), findsNothing);
    }
    debugPrint('DETAILS0189 filtered chapter scans=${chapters.reads}');
    const stock = bool.fromEnvironment('AW_CYCLE0189_STOCK');
    expect(chapters.reads, stock ? 12800 : 0);

    progress.publish(snapshot(TaskStatus.complete, 10));
    await tester.pumpAndSettle();
    expect(_row(1), findsOneWidget);
    expect(_row(2), findsNothing);

    progress.publish({
      first.url: _status(TaskStatus.complete),
      canonical: _status(TaskStatus.failed),
    });
    await tester.pumpAndSettle();
    expect(_row(1), findsNothing);
    progress.publish({first.url: _status(TaskStatus.complete)});
    await tester.pumpAndSettle();
    expect(_row(1), findsOneWidget);
  });

  testWidgets(
    'the full 1600-chapter catalog stays lazy and searches by record number',
    (tester) async {
      final chapters = _CountedChapterList(1600, descending: true, alias: true);
      await _mount(tester, chapters);
      expect(chapters.reads, lessThan(80));
      expect(_row(1600), findsOneWidget);

      final launcher = find.byKey(const ValueKey('manga-chapter-search'));
      final field = find.byKey(const ValueKey('manga-chapter-go-to'));
      chapters.reads = 0;
      await tester.tap(launcher.hitTestable());
      await tester.pumpAndSettle();
      expect(
        chapters.reads,
        lessThan(80),
        reason: 'Opening search is not a scan',
      );

      await tester.enterText(field, '١٥٥٠');
      await tester.pumpAndSettle();
      final alias = find.byWidgetPredicate(
        (widget) => widget is MangaChapterRow && widget.chapter.number == 1550,
      );
      expect(alias.hitTestable(), findsOneWidget);
      expect(_row(1600), findsNothing);

      await tester.enterText(field, '2');
      await tester.pumpAndSettle();
      expect(
        alias,
        findsNothing,
        reason: 'An alias does not change its number',
      );
      expect(tester.takeException(), isNull);
    },
  );
}
