import 'dart:collection';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_manifest_v2.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/widgets/bookmarks_tab.dart';
import 'package:animewitcher/features/manga/presentation/manga_details_screen.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_browse.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_controller.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_cover_provider.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_provider.dart';
import 'package:animewitcher/features/manga/reader/subsampling/src/subsampling_image_painter.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_paged_reader.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:image/image.dart' as img;
import 'package:visibility_detector/visibility_detector.dart';

const _expectReuse = bool.fromEnvironment(
  'AW_EXPECT_READER_CATALOG_REUSE',
  defaultValue: true,
);
const _size = 1248;
const _pages = 4;

final class _Storage extends StorageService {
  final strings = <String, String>{};

  @override
  String? getString(String key) => strings[key];

  @override
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      strings.remove(key);
    } else {
      strings[key] = value;
    }
  }

  @override
  Future<void> remove(String key) async => strings.remove(key);

  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) => defaultValue;
}

final class _Source extends AnimeWitcherNativeProvider {
  _Source(_Storage storage, this.catalog)
    : super(Dio(), SettingsRepository(storage));

  final List<MangaChapter> catalog;
  final remote = <String>[];
  int catalogLoads = 0;

  late final item = MultimediaItem(
    title: 'كتاب الاختبار',
    url: 'https://example.test/manga/book',
    posterUrl: '',
    contentType: MultimediaContentType.manga,
    provider: packageName,
    syncData: const {'mangaId': 'book'},
  );

  @override
  Future<MultimediaItem> getMangaDetails(String url) async => item;

  @override
  Future<List<MangaChapter>> getMangaChapters(String url) async {
    catalogLoads++;
    return catalog;
  }

  @override
  Future<List<MangaPage>> getMangaChapterPages(
    String mangaUrl,
    MangaChapter chapter,
  ) async {
    remote.add(chapter.id);
    throw StateError('The offline fixture must not fetch remote pages');
  }
}

final class _Manager extends ExtensionManager {
  _Manager(this.source);
  final _Source source;

  @override
  List<AnimeWitcherProvider> build() => [source];
}

final class _NoArtwork extends ArtworkFallbackService {
  _NoArtwork(_Storage storage) : super(Dio(), storage);

  @override
  Future<({String? cover, String? banner})> mangaArtwork({
    int? malId,
    String title = '',
  }) async => (cover: null, banner: null);
}

final class _NoCovers extends MangaReaderCustomCoversNotifier {
  @override
  Map<String, String> build() => const {};
}

final class _Settings extends MangaReaderSettingsNotifier {
  @override
  MangaReaderSettings build() => const MangaReaderSettings(
    defaultMode: MangaReaderMode.pagedRtl,
    fullScreen: false,
    showReadingMode: false,
    keepScreenOn: false,
    splitWidePages: false,
    pagePreloadAmount: 2,
  );
}

final class _Downloads extends DownloadsNotifier {
  _Downloads(this.rows);
  final List<DownloadItem> rows;

  @override
  Future<List<DownloadItem>> build() async => rows;
}

MangaChapter _chapter(int i, {double? number}) => MangaChapter(
  id: 'c$i',
  mangaId: 'book',
  name: 'فصل $i',
  url: 'https://example.test/chapter/$i',
  number: number ?? i.toDouble(),
);

List<int> _color(MangaChapter chapter, int page) => [
  32 + int.parse(chapter.id.substring(1)) * 19,
  64 + page * 11,
  112,
  255,
];

Future<DownloadItem> _save(
  Directory root,
  MangaChapter chapter,
  MultimediaItem item,
) async {
  final folder = await Directory('${root.path}/${chapter.id}').create();
  for (var p = 0; p < _pages; p++) {
    final rgb = _color(chapter, p);
    final image = img.Image(width: 40, height: 60);
    img.fill(image, color: img.ColorRgb8(rgb[0], rgb[1], rgb[2]));
    await File('${folder.path}/${(p + 1).toString().padLeft(4, '0')}.png')
        .writeAsBytes(img.encodePng(image));
  }
  await MangaChapterManifestV2(
    version: MangaChapterManifestV2.currentVersion,
    mangaId: chapter.mangaId,
    chapterId: chapter.id,
    pageCount: _pages,
    completedIndexes: {for (var p = 0; p < _pages; p++) p},
    isComplete: true,
  ).writeTo(folder);
  return DownloadItem(
    task: DownloadTaskPresentation(taskId: chapter.id, url: chapter.url, filename: 'manga'),
    status: TaskStatus.complete,
    progress: 1,
    item: item,
    chapter: chapter,
    mediaKind: DownloadMediaKind.mangaChapter,
    timestamp: 1,
    destinationPath: folder.path,
  );
}

void main() {
  test(
    'untrusted mutable embeds still give the Reader a detached snapshot',
    () {
      final raw = [_chapter(2), _chapter(1), _chapter(3, number: 2)];
      final order = mangaChaptersInReadingOrder(raw).map((c) => c.id).toList();
      final storage = _Storage();
      final source = _Source(storage, raw);
      final reader = MangaReaderController(
        provider: source,
        progressRepository: MangaReadingRepository(storage),
        manga: source.item,
        chapter: raw[0],
        chapters: raw,
      );
      addTearDown(reader.dispose);
      raw.clear();
      expect(reader.chapters.map((c) => c.id), order);
      expect(() => reader.chapters.clear(), throwsUnsupportedError);
    },
  );

  for (final shape in ['ascending', 'descending', 'ties']) {
    testWidgets('Library to offline Reader with a long $shape catalog', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final oldVisibility =
          VisibilityDetectorController.instance.updateInterval;
      VisibilityDetectorController.instance.updateInterval = Duration.zero;
      addTearDown(
        () => VisibilityDetectorController.instance.updateInterval =
            oldVisibility,
      );

      final ascending = [
        for (var i = 1; i <= _size; i++)
          _chapter(i, number: shape == 'ties' && i == 999 ? 998 : null),
      ];
      final raw = shape == 'ascending'
          ? List<MangaChapter>.of(ascending)
          : ascending.reversed.toList();
      final expected = mangaChaptersInReadingOrder(raw);
      final first = ascending[0], second = ascending[1];
      final root = Directory.systemTemp.createTempSync('aw_reader_handoff_');
      addTearDown(() => root.delete(recursive: true));
      final storage = _Storage();
      final source = _Source(storage, raw);
      final progress = MangaReadingRepository(storage);
      await progress.save(
        MangaReadingProgress(
          mangaId: second.mangaId,
          chapterId: second.id,
          pageIndex: 1,
          pageCount: _pages,
          updatedAt: 1,
        ),
      );
      await progress.save(
        MangaReadingProgress(
          mangaId: first.mangaId,
          chapterId: first.id,
          pageIndex: 0,
          pageCount: _pages,
          updatedAt: 1,
          isRead: true,
        ),
      );
      final saved = (await tester.runAsync(
        () async => [
          for (final chapter in ascending.take(3))
            await _save(root, chapter, source.item),
        ],
      ))!;
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) =>
                Scaffold(body: LibraryItemsGrid(items: [source.item])),
          ),
          GoRoute(
            path: '/manga-details',
            builder: (context, state) => MangaDetailsRoute(
              $extra: state.extra! as MangaDetailsRouteExtra,
            ).build(context, state),
          ),
          GoRoute(
            path: '/manga-reader',
            builder: (context, state) =>
                MangaReaderRoute($extra: state.extra! as MangaReaderRouteExtra)
                    .build(context, state),
          ),
        ],
      );
      addTearDown(router.dispose);
      final boundary = GlobalKey();
      final controllerCreations = <MangaReaderController>[];
      void remember(ObjectEvent event) {
        if (event is ObjectCreated && event.object is MangaReaderController) {
          controllerCreations.add(event.object as MangaReaderController);
        }
      }

      FlutterMemoryAllocations.instance.addListener(remember);
      addTearDown(
        () => FlutterMemoryAllocations.instance.removeListener(remember),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            extensionManagerProvider.overrideWith(() => _Manager(source)),
            storageServiceProvider.overrideWithValue(storage),
            mangaReadingRepositoryProvider.overrideWith(
              (ref) => MangaReadingRepository(
                storage,
                onChanged: () =>
                    ref.read(mangaReadingRevisionProvider.notifier).bump(),
              ),
            ),
            mangaReaderSettingsProvider.overrideWith(_Settings.new),
            mangaReaderCustomCoversProvider.overrideWith(_NoCovers.new),
            artworkFallbackServiceProvider.overrideWithValue(
              _NoArtwork(storage),
            ),
            downloadsProvider.overrideWith(() => _Downloads(saved)),
          ],
          child: RepaintBoundary(
            key: boundary,
            child: MaterialApp.router(
              routerConfig: router,
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
            ),
          ),
        ),
      );
      final pane = find.byType(MangaPagedReader);
      final viewed = <String>[];
      final rasters = <String>[];

      Future<void> waitFor(String stage, bool Function() ready) async {
        final clock = Stopwatch()..start();
        do {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 6)),
          );
          await tester.pump(const Duration(milliseconds: 24));
          if (ready()) return;
        } while (clock.elapsed < const Duration(seconds: 6));
        fail('$shape $stage not reached; seen=$viewed remote=${source.remote}');
      }

      Future<void> expectPage(MangaChapter chapter, int page) async {
        Future<({String digest, List<int> pixel})?> raster() async {
          final layer = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(boundary),
          );
          if (layer.debugNeedsPaint) return null;
          return tester.runAsync(() async {
            final image = await layer.toImage();
            try {
              final bytes = (await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!;
              final at =
                  (image.height ~/ 2 * image.width + image.width ~/ 2) * 4;
              return (
                digest: sha256.convert(bytes.buffer.asUint8List()).toString(),
                pixel: [for (var b = 0; b < 4; b++) bytes.getUint8(at + b)],
              );
            } finally {
              image.dispose();
            }
          });
        }

        await waitFor(
          '${chapter.id}:$page',
          () =>
              pane.evaluate().length == 1 &&
              controllerCreations.isNotEmpty &&
              controllerCreations.last.currentChapter.id == chapter.id &&
              controllerCreations.last.pageIndex == page &&
              !controllerCreations.last.isLoading,
        );
        final controller = controllerCreations.last;
        expect(controller.error, isNull);
        expect(controller.pages, hasLength(_pages));
        expect(
          controller.pages.every((p) => p.imageUrl.startsWith('file:')),
          true,
        );
        expect(Directionality.of(tester.element(pane)), TextDirection.rtl);
        expect(tester.widget<MangaPagedReader>(pane).rtl, true);
        final clock = Stopwatch()..start();
        do {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 8)),
          );
          await tester.pump(const Duration(milliseconds: 32));
          final decoded = find.descendant(
            of: pane,
            matching: find.byType(SubsamplingImageRenderWidget),
          );
          if (decoded.evaluate().isEmpty) continue;
          final frame = await raster();
          if (frame != null && listEquals(frame.pixel, _color(chapter, page))) {
            viewed.add('${chapter.id}:$page');
            rasters.add(frame.digest);
            return;
          }
        } while (clock.elapsed < const Duration(seconds: 6));
        fail('Local image did not paint: ${chapter.id}:$page');
      }

      final library = find.byType(LibraryItemsGrid);
      final details = find.byType(MangaDetailsScreen);
      await waitFor(
        'Library item',
        () => find.text(source.item.title).evaluate().isNotEmpty,
      );
      await tester.tap(find.text(source.item.title).first);
      final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
      await waitFor('Manga Details', () => toggle.evaluate().isNotEmpty);
      await Scrollable.ensureVisible(tester.element(toggle), alignment: .25);
      await tester.pump();
      await tester.tap(toggle.hitTestable());

      // Narrow only the visible rows; the Reader must still receive the
      // complete published catalog regardless of its original ordering.
      final downloaded = find.byKey(
        const ValueKey('manga-chapter-filter-downloaded'),
      );
      await waitFor('Download filter', () => downloaded.evaluate().isNotEmpty);
      await Scrollable.ensureVisible(
        tester.element(downloaded),
        alignment: .25,
      );
      await tester.pump(const Duration(milliseconds: 320));
      await tester.tap(downloaded.hitTestable());
      await tester.pump();

      Future<void> openSecond() async {
        final row = find.byKey(ValueKey('manga-chapter-row-${second.id}'));
        await waitFor('Second chapter', () => row.evaluate().isNotEmpty);
        await Scrollable.ensureVisible(tester.element(row), alignment: .25);
        await tester.pump(const Duration(milliseconds: 320));
        expect(find.byKey(const ValueKey('manga-read-pill')), findsNothing);
        await tester.tap(row.hitTestable());
        await expectPage(second, 1);
      }

      await openSecond();
      // The provider still owns an aliased working list. It must not change
      // either this reader or later ones using the already-published catalog.
      raw.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await expectPage(second, 2);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await expectPage(second, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await expectPage(first, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await expectPage(second, 1);
      for (var i = 0; i < 2; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await waitFor(
          'Back to Details',
          () => pane.evaluate().isEmpty && details.evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(milliseconds: 350));
        await openSecond();
      }

      expect(source.catalogLoads, 1);
      expect(source.remote, isEmpty);
      expect(viewed, ['c2:1', 'c2:2', 'c2:1', 'c1:0', 'c2:1', 'c2:1', 'c2:1']);
      expect(controllerCreations, hasLength(3));
      final distinct = HashSet<List<MangaChapter>>.identity();
      for (final controller in controllerCreations) {
        final snapshot = controller.chapters;
        distinct.add(snapshot);
        expect(snapshot, orderedEquals(expected));
        expect(() => snapshot[0] = first, throwsUnsupportedError);
      }
      expect(distinct.length, _expectReuse && shape != 'ties' ? 1 : 3);
      print(
        'MANGA_HANDOFF_ALLOC $shape chapters=$_size opens=${controllerCreations.length} uniqueReaderLists=${distinct.length}',
      );
      print('MANGA_HANDOFF_RASTER $shape ${rasters.join(',')}');

      router.pop();
      await waitFor(
        'Back to Details',
        () => pane.evaluate().isEmpty && details.evaluate().isNotEmpty,
      );
      await tester.pump(const Duration(milliseconds: 320));
      router.pop();
      await waitFor('Back to Library', () => library.evaluate().isNotEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 500));
    });
  }
}
