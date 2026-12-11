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

class _Catalogue extends ExtensionManager {
  @override
  List<AnimeWitcherProvider> build() => [];
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => [];
}

class _Settings extends MangaReaderSettingsNotifier {
  @override
  MangaReaderSettings build() => const MangaReaderSettings(
    showReadingMode: false,
    fullScreen: false,
    keepScreenOn: false,
    defaultMode: MangaReaderMode.pagedRtl,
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

Future<GoRouter> _pumpRoute(WidgetTester t, MangaReadingRepository repo) async {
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
        extensionManagerProvider.overrideWith(_Catalogue.new),
        downloadsProvider.overrideWith(_Downloads.new),
        mangaReadingRepositoryProvider.overrideWithValue(repo),
        mangaReaderSettingsProvider.overrideWith(_Settings.new),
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

void main() {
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
