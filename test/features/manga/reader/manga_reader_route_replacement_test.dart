import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_manifest_v2.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_screen.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_provider.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_paged_reader.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_chapter_transition_page.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_webtoon_reader.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:image/image.dart' as img;

class _Storage extends StorageService {
  final values = <String, String>{};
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
}

class _RouteSource extends Fake implements AnimeWitcherProvider {
  _RouteSource(this.getPages);
  final Future<List<MangaPage>> Function(MangaChapter) getPages;
  final calls = <String>[];
  @override
  String get packageName => 'fixture.reader.route-source';
  @override
  String get name => 'Reader Route';
  @override
  Set<ProviderType> get supportedTypes => {ProviderType.manga};
  @override
  Future<List<MangaPage>> getMangaChapterPages(
    String url,
    MangaChapter chapter,
  ) {
    calls.add(chapter.url);
    return getPages(chapter);
  }
}

class _Catalogue extends ExtensionManager {
  _Catalogue([this.source]);
  final _RouteSource? source;
  @override
  List<AnimeWitcherProvider> build() => [if (source != null) source!];
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => [];
}

class _Settings extends MangaReaderSettingsNotifier {
  _Settings([this.mode = MangaReaderMode.pagedRtl, this.personal = const {}]);
  final MangaReaderMode mode;
  final Map<String, MangaReaderMode> personal;
  @override
  MangaReaderSettings build() => MangaReaderSettings(
    showReadingMode: false,
    fullScreen: false,
    keepScreenOn: false,
    defaultMode: mode,
    personalReaderModes: personal,
  );
}

Future<MangaReaderRouteExtra> _makeBook(Directory root, String id) async {
  final book = Directory('${root.path}/$id')..createSync();
  final chapter = MangaChapter(
    id: 'same-local-chapter-id',
    mangaId: id,
    url: 'fixture:/chapter/1',
    name: 'فصل $id',
  );
  for (var i = 1; i <= 4; i++) {
    final art = img.Image(width: 8, height: 12);
    img.fill(art, color: img.ColorRgb8(50 * i, id == 'first' ? 100 : 200, 30));
    File('${book.path}/000$i.png').writeAsBytesSync(img.encodePng(art));
  }
  await MangaChapterManifestV2(
    version: MangaChapterManifestV2.currentVersion,
    mangaId: id,
    chapterId: chapter.id,
    pageCount: 4,
    completedIndexes: const {0, 1, 2, 3},
    isComplete: true,
  ).writeTo(book);
  return MangaReaderRouteExtra(
    manga: MultimediaItem(
      title: 'كتاب $id',
      url: 'fixture:/$id',
      posterUrl: '',
      provider: 'fixture.$id',
      contentType: MultimediaContentType.manga,
    ),
    chapter: chapter,
    chapters: [chapter],
    localChapterDirectory: book.path,
  );
}

Future<void> _until(WidgetTester t, bool Function() condition) async {
  for (var i = 0; i < 80 && !condition(); i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 6)),
    );
    await t.pump(const Duration(milliseconds: 20));
  }
  expect(condition(), isTrue);
}

Future<GoRouter> _pumpRoute(
  WidgetTester t,
  MangaReadingRepository repo, {
  _RouteSource? source,
  MangaReaderMode mode = MangaReaderMode.pagedRtl,
  Map<String, MangaReaderMode> personalModes = const {},
}) async {
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, _) => const SizedBox.shrink()),
      GoRoute(
        path: '/manga-reader',
        builder: (context, state) =>
            MangaReaderRoute($extra: state.extra! as MangaReaderRouteExtra)
                .build(context, state),
      ),
    ],
  );
  addTearDown(router.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        extensionManagerProvider.overrideWith(() => _Catalogue(source)),
        downloadsProvider.overrideWith(_Downloads.new),
        mangaReadingRepositoryProvider.overrideWithValue(repo),
        mangaReaderSettingsProvider.overrideWith(
          () => _Settings(mode, personalModes),
        ),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    ),
  );
  return router;
}

const _stream = '/manga-reader';
final _streamView = find.byType(MangaWebtoonReader);

MangaChapter _streamChapter(String id, int number, {String? url}) =>
    MangaChapter(
      id: id,
      mangaId: 'fixture-stream-book',
      url: url ?? 'fixture:chapter:$id',
      name: 'الفصل $id',
      number: number.toDouble(),
    );

MangaReaderRouteExtra _streamEntry(
  _RouteSource source,
  MangaChapter chapter,
  List<MangaChapter> chapters,
) => MangaReaderRouteExtra(
  manga: MultimediaItem(
    title: 'متابعة القراءة',
    url: 'fixture:book:connected',
    posterUrl: '',
    provider: source.packageName,
    contentType: MultimediaContentType.manga,
  ),
  chapter: chapter,
  chapters: chapters,
);

List<MangaPage> _onDisk(MangaReaderRouteExtra entry) => [
  for (var i = 0; i < 4; i++)
    MangaPage(
      index: i,
      imageUrl: File('${entry.localChapterDirectory}/000${i + 1}.png').uri
          .toString(),
    ),
];

List<MangaPage> _visibleLists(WidgetTester t) =>
    t.widget<MangaWebtoonReader>(_streamView).pages;

Future<void> _openPicker(WidgetTester t) async {
  await t.pump(const Duration(milliseconds: 350));
  await t.tap(find.byTooltip('الفصول'));
  await t.pump();
  await t.pump(const Duration(milliseconds: 450));
}

void main() {
  testWidgets(
    'reader C810: switching books on the same route does not copy a saved vertical mode into the other book',
    (t) async {
      final root = Directory.systemTemp.createTempSync('aw-reader-book-modes-');
      addTearDown(() => root.deleteSync(recursive: true));
      final entries = (await t.runAsync(
        () async => [
          await _makeBook(root, 'first'),
          await _makeBook(root, 'second'),
        ],
      ))!;
      final repo = MangaReadingRepository(_Storage());
      final router = await _pumpRoute(
        t,
        repo,
        mode: MangaReaderMode.pagedLtr,
        personalModes: const {'first': MangaReaderMode.vertical},
      );
      final view = find.byType(PageView);
      router.go(_stream, extra: entries.first);
      await _until(t, () => view.evaluate().isNotEmpty);
      expect(t.widget<PageView>(view).scrollDirection, Axis.vertical);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump(const Duration(milliseconds: 45));
      expect(t.widget<PageView>(view).controller!.page, 1);
      router.go(_stream, extra: entries.last);
      await _until(
        t,
        () =>
            view.evaluate().isNotEmpty &&
            find.text(entries.last.manga.title).evaluate().isNotEmpty,
      );
      expect(t.widget<PageView>(view).scrollDirection, Axis.horizontal);
      expect(t.widget<PageView>(view).controller!.page, 0);
      router.go(_stream, extra: entries.first);
      await _until(
        t,
        () =>
            view.evaluate().isNotEmpty &&
            find.text(entries.first.manga.title).evaluate().isNotEmpty,
      );
      expect(t.widget<PageView>(view).scrollDirection, Axis.vertical);
      expect(t.widget<PageView>(view).controller!.page, 1);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C806: closing the actual route while a continuation loads cannot publish it into the reopened reader',
    (t) async {
      final root = Directory.systemTemp.createTempSync(
        'aw-reader-exit-append-',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final aArt = _onDisk((await t.runAsync(() => _makeBook(root, 'first')))!);
      final bArt = _onDisk(
        (await t.runAsync(() => _makeBook(root, 'pending')))!,
      );
      final cArt = _onDisk(
        (await t.runAsync(() => _makeBook(root, 'reopened')))!,
      );
      final a = _streamChapter('initial', 1);
      final b = _streamChapter('blocked', 2);
      final c = _streamChapter('fresh', 3);
      final gate = Completer<List<MangaPage>>();
      final source = _RouteSource((chapter) async {
        if (chapter.id == b.id) return gate.future;
        return chapter.id == a.id ? aArt : cArt;
      });
      final router = await _pumpRoute(
        t,
        MangaReadingRepository(_Storage()),
        source: source,
        mode: MangaReaderMode.webtoon,
      );
      router.go(_stream, extra: _streamEntry(source, a, [a, b]));
      await _until(t, () => _streamView.evaluate().isNotEmpty);
      (t.widget<MangaWebtoonReader>(_streamView).trailingPage!
              as MangaReaderChapterDivider)
          .onContinue!();
      await _until(t, () => source.calls.contains(b.url));
      router.go('/');
      await t.pumpAndSettle();
      expect(_streamView, findsNothing);
      router.go(_stream, extra: _streamEntry(source, c, [c]));
      await _until(t, () => _streamView.evaluate().isNotEmpty);
      gate.complete(bArt);
      await t.pump(const Duration(milliseconds: 550));
      expect(
        _visibleLists(t).map((page) => page.imageUrl),
        cArt.map((page) => page.imageUrl),
      );
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(milliseconds: 550));
    },
  );

  testWidgets(
    'reader C809: an open chapter picker cannot activate a row withdrawn by the latest catalogue',
    (t) async {
      final root = Directory.systemTemp.createTempSync(
        'aw-reader-picker-withdrawn-',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final original = _onDisk(
        (await t.runAsync(() => _makeBook(root, 'active')))!,
      );
      final other = _onDisk(
        (await t.runAsync(() => _makeBook(root, 'withdrawn')))!,
      );
      final a = _streamChapter('current', 1);
      final b = _streamChapter('withdrawn', 2);
      final source = _RouteSource(
        (chapter) async => chapter.id == a.id ? original : other,
      );
      final router = await _pumpRoute(
        t,
        MangaReadingRepository(_Storage()),
        source: source,
      );
      final pager = find.byType(MangaPagedReader, skipOffstage: false);
      router.go(_stream, extra: _streamEntry(source, a, [a, b]));
      await _until(t, () => pager.evaluate().isNotEmpty);
      await _openPicker(t);
      expect(find.widgetWithText(ListTile, b.name), findsOneWidget);
      router.go(_stream, extra: _streamEntry(source, a, [a]));
      await t.pump();
      expect(find.widgetWithText(ListTile, b.name), findsNothing);
      if (find.widgetWithText(ListTile, a.name).evaluate().isEmpty) {
        await _openPicker(t);
      }
      expect(find.widgetWithText(ListTile, b.name), findsNothing);
      expect(find.widgetWithText(ListTile, a.name), findsOneWidget);
      expect(
        t.widget<MangaPagedReader>(pager).pages.first.imageUrl,
        original.first.imageUrl,
      );
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C796: explicitly selecting the new URL of the current streamed chapter displays its new artwork',
    (t) async {
      final root = Directory.systemTemp.createTempSync(
        'aw-reader-entry-stream-',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final prior = _onDisk(
        (await t.runAsync(() => _makeBook(root, 'prior')))!,
      );
      final fresh = _onDisk(
        (await t.runAsync(() => _makeBook(root, 'fresh')))!,
      );
      final original = _streamChapter('old', 1);
      const amended = MangaChapter(
        id: 'old',
        mangaId: 'fixture-stream-book',
        url: 'fixture:chapter:amended',
        name: 'الفصل المعدل',
        number: 1,
      );
      final source = _RouteSource(
        (chapter) async => chapter.url == amended.url ? fresh : prior,
      );
      final router = await _pumpRoute(
        t,
        MangaReadingRepository(_Storage()),
        source: source,
        mode: MangaReaderMode.webtoon,
      );
      router.go(_stream, extra: _streamEntry(source, original, [original]));
      await _until(t, () => _streamView.evaluate().isNotEmpty);
      expect(_visibleLists(t).first.imageUrl, prior.first.imageUrl);
      router.go(_stream, extra: _streamEntry(source, original, [amended]));
      await t.pump();
      await _openPicker(t);
      await t.tap(find.text(amended.name));
      await _until(
        t,
        () =>
            source.calls.contains(amended.url) &&
            _streamView.evaluate().isNotEmpty &&
            find.text(amended.name).evaluate().isNotEmpty,
      );
      expect(_visibleLists(t).first.imageUrl, fresh.first.imageUrl);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(milliseconds: 550));
    },
  );

  testWidgets(
    'reader C802: catalogue refresh can withdraw the next streamed chapter while it is loading',
    (t) async {
      final root = Directory.systemTemp.createTempSync(
        'aw-reader-stream-withdraw-',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final art = _onDisk(
        (await t.runAsync(() => _makeBook(root, 'current')))!,
      );
      final stale = _onDisk(
        (await t.runAsync(() => _makeBook(root, 'withdrawn')))!,
      );
      final a = _streamChapter('current', 1);
      final b = _streamChapter('withdrawn', 2);
      final next = _streamChapter('replacement', 3);
      final blocked = Completer<List<MangaPage>>();
      final source = _RouteSource(
        (chapter) async => chapter.id == b.id ? blocked.future : art,
      );
      final router = await _pumpRoute(
        t,
        MangaReadingRepository(_Storage()),
        source: source,
        mode: MangaReaderMode.webtoon,
      );
      router.go(_stream, extra: _streamEntry(source, a, [a, b]));
      await _until(t, () => _streamView.evaluate().isNotEmpty);
      final view = t.widget<MangaWebtoonReader>(_streamView);
      final scroll = view.controller!;
      final startAppend =
          (view.trailingPage! as MangaReaderChapterDivider).onContinue!;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      startAppend();
      await _until(t, () => source.calls.contains(b.url));
      await t.pump();
      router.go(_stream, extra: _streamEntry(source, a, [a, next]));
      await t.pump();
      blocked.complete(stale);
      for (var i = 0; i < 10; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 6)),
        );
        await t.pump(const Duration(milliseconds: 30));
      }
      expect(
        _visibleLists(t).map((page) => page.imageUrl),
        isNot(contains(stale.first.imageUrl)),
      );
      expect(
        t.widget<MangaWebtoonReader>(_streamView).controller,
        same(scroll),
      );
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(milliseconds: 550));
    },
  );

  testWidgets(
    'reader C790: same open reader adopts a refreshed chapter catalogue without unmounting current art',
    (t) async {
      final root = Directory.systemTemp.createTempSync(
        'aw-reader-route-chapters-',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final entry = (await t.runAsync(() => _makeBook(root, 'first')))!;
      final repo = MangaReadingRepository(_Storage());
      final router = await _pumpRoute(t, repo);
      final pager = find.byType(MangaPagedReader);
      router.go('/manga-reader', extra: entry);
      await _until(t, () => pager.evaluate().isNotEmpty);
      await t.pump(const Duration(milliseconds: 430));
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump(const Duration(milliseconds: 45));
      final view = find.byType(PageView);
      final tree = t.state(view);
      const newChapter = MangaChapter(
        id: 'new-after-refresh',
        mangaId: 'first',
        url: 'fixture:chapter2',
        name: 'الفصل المتاح الآن',
        number: 2,
      );
      router.go(
        '/manga-reader',
        extra: MangaReaderRouteExtra(
          manga: entry.manga,
          chapter: entry.chapter,
          chapters: [entry.chapter, newChapter],
          localChapterDirectory: entry.localChapterDirectory,
        ),
      );
      await t.pump(const Duration(milliseconds: 350));
      expect(t.state(view), same(tree));
      expect(t.widget<PageView>(view).controller!.page, 1);
      await t.tap(find.byTooltip('الفصول'));
      await t.pump(const Duration(milliseconds: 360));
      expect(find.text(newChapter.name), findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'route C778: refreshing metadata for the exact entry keeps its active pager',
    (t) async {
      final root = Directory.systemTemp.createTempSync(
        'aw-reader-route-stable-',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final entry = (await t.runAsync(() => _makeBook(root, 'first')))!;
      final repo = MangaReadingRepository(_Storage());
      final router = await _pumpRoute(t, repo);
      final pager = find.byType(MangaPagedReader);
      router.go('/manga-reader', extra: entry);
      await _until(t, () => pager.evaluate().isNotEmpty);
      await t.pump(const Duration(milliseconds: 430));
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump(const Duration(milliseconds: 45));
      final view = find.byType(PageView);
      expect(t.widget<PageView>(view).controller!.page, 1);
      final state = t.state(view);

      final update = MangaReaderRouteExtra(
        manga: entry.manga.copyWith(title: 'عنوان محدث'),
        chapter: entry.chapter,
        chapters: List<MangaChapter>.of(entry.chapters),
        localChapterDirectory: entry.localChapterDirectory,
      );
      router.go('/manga-reader', extra: update);
      await _until(
        t,
        () => find.text(update.manga.title).evaluate().isNotEmpty,
      );
      expect(t.state(view), same(state));
      expect(t.widget<PageView>(view).controller!.page, 1);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'route C759: replacing a reader route swaps actual offline book and resume identity',
    (t) async {
      final root = Directory.systemTemp.createTempSync('aw-reader-route-swap-');
      addTearDown(() => root.deleteSync(recursive: true));
      final books = (await t.runAsync(
        () async => [
          await _makeBook(root, 'first'),
          await _makeBook(root, 'second'),
        ],
      ))!;
      final repo = MangaReadingRepository(_Storage());
      await repo.save(
        const MangaReadingProgress(
          mangaId: 'second',
          chapterId: 'same-local-chapter-id',
          pageIndex: 2,
          pageCount: 4,
          updatedAt: 1,
        ),
      );

      final router = await _pumpRoute(t, repo);
      final pager = find.byType(MangaPagedReader);
      MangaPagedReader rendered() => t.widget<MangaPagedReader>(pager);
      router.go('/manga-reader', extra: books.first);
      await _until(t, () => pager.evaluate().isNotEmpty);
      await t.pump(const Duration(milliseconds: 430));
      expect(rendered().pages.first.imageUrl, contains('/first/'));
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump(const Duration(milliseconds: 45));
      expect(rendered().initialPage, 1);
      expect(repo.get('first', books.first.chapter.id), isNull);

      // Replacing the same route location can reuse its page element; do not
      // show the old controller's pages under the new book’s title.
      router.go('/manga-reader', extra: books.last);
      await t.pump();
      await _until(
        t,
        () => find.text(books.last.manga.title).evaluate().isNotEmpty,
      );
      for (var i = 0; i < 15; i++) {
        if (pager.evaluate().isNotEmpty &&
            rendered().pages.first.imageUrl.contains('/second/'))
          break;
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 7)),
        );
        await t.pump(const Duration(milliseconds: 20));
      }
      expect(find.byType(MangaReaderScreen), findsOneWidget);
      expect(rendered().pages.first.imageUrl, contains('/second/'));
      expect(rendered().initialPage, 2);
      expect(repo.get('first', books.first.chapter.id)?.pageIndex, 1);
      expect(repo.get('second', books.last.chapter.id)?.pageIndex, 2);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
}
