import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_manifest_v2.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/widgets/m3_feedback_pill.dart';
import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_image_actions.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_screen.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_image_actions_sheet.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_settings_panel.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_provider.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_paged_reader.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_continuous_reader.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_chapter_transition_page.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_webtoon_reader.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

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
  MangaReaderRouteExtra? launch,
  MangaReaderImageActions? imageActions,
  SettingsRepository? coverSettings,
  MangaReaderMode mode = MangaReaderMode.pagedRtl,
  Map<String, MangaReaderMode> personalModes = const {},
}) async {
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (context, _) => launch == null
            ? const SizedBox.shrink()
            : Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () =>
                        context.push<void>('/manga-reader', extra: launch),
                    child: const Text('افتح الكتاب'),
                  ),
                ),
              ),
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
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        extensionManagerProvider.overrideWith(() => _Catalogue(source)),
        downloadsProvider.overrideWith(_Downloads.new),
        if (imageActions != null)
          mangaReaderImageActionsProvider.overrideWithValue(imageActions),
        if (coverSettings != null)
          settingsRepositoryProvider.overrideWithValue(coverSettings),
        mangaReadingRepositoryProvider.overrideWithValue(repo),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
        mangaReaderSettingsProvider.overrideWith(
          () => _Settings(mode, personalModes),
        ),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        builder: (_, child) => M3ToastOverlay(child: child!),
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

final class _RecordingCoverRepo extends SettingsRepository {
  _RecordingCoverRepo() : super(_Storage());
  Map<String, String> covers = {};
  int writes = 0;
  @override
  Map<String, String> getMangaReaderCustomCovers() => Map.of(covers);
  @override
  Future<void> saveMangaReaderCustomCovers(Map<String, String> values) async {
    covers = Map.of(values);
    writes++;
  }
}

final class _ActionPaths extends PathProviderPlatform {
  _ActionPaths(this.root);
  final String root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => root;
}

final class _RecordingActions extends MangaReaderImageActions {
  _RecordingActions(this.root) : super(Dio());
  final Directory root;
  final shares = <({MangaPage page, Rect? origin})>[];
  final saves = <MangaPage>[];
  final covers = <MangaPage>[];
  Completer<File>? coverGate;

  @override
  Future<void> sharePage({
    required MangaPage page,
    required String mangaTitle,
    required String chapterName,
    Rect? sharePositionOrigin,
  }) async => shares.add((page: page, origin: sharePositionOrigin));

  @override
  Future<File> savePage({
    required MangaPage page,
    required String mangaTitle,
    required String chapterName,
  }) async {
    saves.add(page);
    return File('${root.path}/export.gif');
  }

  @override
  Future<File> saveCover({
    required MangaPage page,
    required String mangaTitle,
    String? mangaIdentity,
  }) async {
    covers.add(page);
    return coverGate?.future ?? File('${root.path}/published.gif');
  }
}

Directory _actionRoot() {
  final root = Directory.systemTemp.createTempSync('aw-reader-actions-route-');
  addTearDown(() => root.deleteSync(recursive: true));
  return root;
}

Future<void> _openActions(WidgetTester t) async {
  final area = t.getRect(find.byType(MangaReaderScreen));
  await t.pump(const Duration(milliseconds: 350));
  await t.tapAt(
    area.center,
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await t.pump();
  await t.pump(const Duration(milliseconds: 450));
  await t.pump(); // Paint the post-layout sheet clearance after the slide.
  expect(find.byType(MangaReaderImageActionsSheet), findsOneWidget);
}

Future<void> _openCoverConfirmation(
  WidgetTester t, {
  bool expectPreviousCoverNotice = false,
}) async {
  await _openActions(t);
  if (expectPreviousCoverNotice) {
    final notice = find.text('تم تحديث الغلاف');
    expect(notice.hitTestable(), findsOneWidget);
    expect(
      find.ancestor(of: notice, matching: find.byType(M3FeedbackPill)),
      findsOneWidget,
    );
    for (final label in ['تعيين كغلاف', 'مشاركة', 'حفظ']) {
      expect(find.widgetWithText(TextButton, label).hitTestable(), findsOneWidget);
    }
  }
  await t.tap(find.text('تعيين كغلاف'));
  await t.pump();
  await t.pump(const Duration(milliseconds: 450));
  expect(find.byType(AlertDialog), findsOneWidget);
}

Future<void> _confirmCover(
  WidgetTester t, {
  bool expectPreviousCoverNotice = false,
}) async {
  await _openCoverConfirmation(
    t,
    expectPreviousCoverNotice: expectPreviousCoverNotice,
  );
  await t.tap(find.text('موافق'));
  await t.pump();
  await t.pump(const Duration(milliseconds: 450));
}

void main() {
  testWidgets(
    'reader C832: returning before the first image list exists leaves the book unread even after the retired reply arrives',
    (t) async {
      final folder = _actionRoot();
      final pending = Completer<List<MangaPage>>();
      final loaded = _onDisk(
        (await t.runAsync(() => _makeBook(folder, 'first')))!,
      );
      final chapter = _streamChapter('initial-cancelled', 1);
      final source = _RouteSource((_) => pending.future);
      final entry = _streamEntry(source, chapter, [chapter]);
      final store = _Storage();
      final progress = MangaReadingRepository(store);
      await _pumpRoute(t, progress, source: source, launch: entry);
      await t.tap(find.text('افتح الكتاب'));
      await _until(t, () => source.calls.isNotEmpty);
      expect(find.bySemanticsLabel('جارٍ تحميل صفحات الفصل'), findsOneWidget);
      expect(store.values, isEmpty);
      await t.binding.handlePopRoute();
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      expect(find.text('افتح الكتاب'), findsOneWidget);
      expect(find.byType(MangaReaderScreen), findsNothing);
      pending.complete(loaded);
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      expect(store.values, isEmpty);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C833: dismissing an inline settings panel is not cancellation of the first chapter load',
    (t) async {
      final folder = _actionRoot();
      final pending = Completer<List<MangaPage>>();
      final pages = _onDisk(
        (await t.runAsync(() => _makeBook(folder, 'first')))!,
      );
      final chapter = _streamChapter('initial-still-active', 1);
      final source = _RouteSource((_) => pending.future);
      final progress = MangaReadingRepository(_Storage());
      final router = await _pumpRoute(t, progress, source: source);
      router.go(_stream, extra: _streamEntry(source, chapter, [chapter]));
      await _until(t, () => source.calls.isNotEmpty);
      await t.pump(const Duration(milliseconds: 370));
      await t.tap(find.byKey(const ValueKey('manga-reader-settings-button')));
      await t.pump();
      final panel = find.byType(MangaReaderSettingsPanel);
      expect(panel, findsOneWidget);
      await t.tapAt(const Offset(16, 16));
      await t.pump();
      expect(panel, findsNothing);
      expect(find.bySemanticsLabel('جارٍ تحميل صفحات الفصل'), findsOneWidget);
      pending.complete(pages);
      final pager = find.byType(MangaPagedReader);
      await _until(t, () => pager.evaluate().isNotEmpty);
      expect(
        t.widget<MangaPagedReader>(pager).pages.first.imageUrl,
        pages.first.imageUrl,
      );
      expect(source.calls, [chapter.url]);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C834: an older larger page count resumes on the last available artwork rather than the continuation card',
    (t) async {
      final folder = _actionRoot();
      final entry = (await t.runAsync(() => _makeBook(folder, 'first')))!;
      final progress = MangaReadingRepository(_Storage());
      await progress.save(
        MangaReadingProgress(
          mangaId: entry.chapter.mangaId,
          chapterId: entry.chapter.id,
          pageIndex: 28,
          pageCount: 34,
          updatedAt: 1,
        ),
      );
      final router = await _pumpRoute(t, progress);
      router.go(_stream, extra: entry);
      final page = find.byType(PageView);
      await _until(t, () => page.evaluate().isNotEmpty);
      expect(t.widget<PageView>(page).controller!.page, 3);
      final pager = find.byType(MangaPagedReader);
      expect(
        t.widget<MangaPagedReader>(pager).pages.last.imageUrl,
        _onDisk(entry).last.imageUrl,
      );
      expect(
        find.byType(MangaReaderChapterTransitionPage).hitTestable(),
        findsNothing,
      );
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C835: explicit unread state reopens the actual chapter route at its first painted page',
    (t) async {
      final folder = _actionRoot();
      final entry = (await t.runAsync(() => _makeBook(folder, 'first')))!;
      final progress = MangaReadingRepository(_Storage());
      await progress.save(
        MangaReadingProgress(
          mangaId: entry.chapter.mangaId,
          chapterId: entry.chapter.id,
          pageIndex: 3,
          pageCount: 4,
          updatedAt: 1,
          isRead: true,
        ),
      );
      await _pumpRoute(t, progress, launch: entry);
      await progress.setReadStates(entry.chapter.mangaId, [
        entry.chapter.id,
      ], read: false);
      await t.tap(find.text('افتح الكتاب'));
      final page = find.byType(PageView);
      await _until(t, () => page.evaluate().isNotEmpty);
      expect(t.widget<PageView>(page).controller!.page, 0);
      expect(
        progress.get(entry.chapter.mangaId, entry.chapter.id)?.isRead,
        isFalse,
      );
      expect(
        t
            .widget<MangaPagedReader>(find.byType(MangaPagedReader))
            .pages
            .first
            .imageUrl,
        _onDisk(entry).first.imageUrl,
      );
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C812: the real tablet share action supplies a visible popover origin and the chosen page',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1024, 768);
      addTearDown(t.view.reset);
      final folder = _actionRoot();
      final actions = _RecordingActions(folder);
      final entry = (await t.runAsync(() => _makeBook(folder, 'first')))!;
      final router = await _pumpRoute(
        t,
        MangaReadingRepository(_Storage()),
        imageActions: actions,
      );
      router.go(_stream, extra: entry);
      final pager = find.byType(MangaPagedReader);
      await _until(t, () => pager.evaluate().isNotEmpty);
      await _openActions(t);
      await t.tap(find.text('مشاركة'));
      await t.pump();
      expect(actions.shares, hasLength(1));
      expect(
        actions.shares.single.page.imageUrl,
        _onDisk(entry).first.imageUrl,
      );
      final origin = actions.shares.single.origin;
      expect(origin, isNotNull);
      expect(origin!.isEmpty, isFalse);
      expect(
        t.getRect(find.byType(MangaReaderScreen)).contains(origin.center),
        isTrue,
      );
      await t.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'reader C813: dismissing the image-action sheet performs no action and returns keyboard reading to the open page',
    (t) async {
      final folder = _actionRoot();
      final actions = _RecordingActions(folder);
      final entry = (await t.runAsync(() => _makeBook(folder, 'first')))!;
      final router = await _pumpRoute(
        t,
        MangaReadingRepository(_Storage()),
        imageActions: actions,
      );
      router.go(_stream, extra: entry);
      final pager = find.byType(PageView);
      await _until(t, () => pager.evaluate().isNotEmpty);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump(const Duration(milliseconds: 100));
      expect(t.widget<PageView>(pager).controller!.page, 1);
      await _openActions(t);
      await t.binding.handlePopRoute();
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      expect(find.byType(MangaReaderImageActionsSheet), findsNothing);
      expect(
        (actions.saves.length, actions.shares.length, actions.covers.length),
        (0, 0, 0),
      );
      expect(t.widget<PageView>(pager).controller!.page, 1);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump(const Duration(milliseconds: 100));
      expect(t.widget<PageView>(pager).controller!.page, 2);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C814: cancelling the cover confirmation leaves the previous cover untouched',
    (t) async {
      final folder = _actionRoot();
      final actions = _RecordingActions(folder);
      final entry = (await t.runAsync(() => _makeBook(folder, 'first')))!;
      final coverRepo = _RecordingCoverRepo()
        ..covers[entry.manga.url] = 'file:///fixture-prior.png';
      final router = await _pumpRoute(
        t,
        MangaReadingRepository(_Storage()),
        imageActions: actions,
        coverSettings: coverRepo,
      );
      router.go(_stream, extra: entry);
      await _until(
        t,
        () => find.byType(MangaPagedReader).evaluate().isNotEmpty,
      );
      await _openCoverConfirmation(t);
      await t.tap(find.text('إلغاء'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      expect(actions.covers, isEmpty);
      expect(coverRepo.writes, 0);
      expect(coverRepo.covers[entry.manga.url], 'file:///fixture-prior.png');
      expect(find.byType(AlertDialog), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C815: saving from the real sheet captures the visible non-first page and reports the result',
    (t) async {
      final folder = _actionRoot();
      final actions = _RecordingActions(folder);
      final entry = (await t.runAsync(() => _makeBook(folder, 'first')))!;
      final router = await _pumpRoute(
        t,
        MangaReadingRepository(_Storage()),
        imageActions: actions,
      );
      router.go(_stream, extra: entry);
      await _until(t, () => find.byType(PageView).evaluate().isNotEmpty);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump(const Duration(milliseconds: 120));
      await _openActions(t);
      await t.tap(find.text('حفظ'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      expect(actions.saves.single.imageUrl, _onDisk(entry)[1].imageUrl);
      final saved = find.textContaining('تم حفظ الصورة');
      expect(saved.hitTestable(), findsOneWidget);
      expect(
        find.ancestor(of: saved, matching: find.byType(M3FeedbackPill)),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsNothing);
      expect(actions.shares, isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C816: a previously confirmed cover commits only to its original book after closing the reader',
    (t) async {
      final folder = _actionRoot();
      final actions = _RecordingActions(folder)..coverGate = Completer<File>();
      final coverRepo = _RecordingCoverRepo();
      final books = (await t.runAsync(
        () async => [
          await _makeBook(folder, 'first'),
          await _makeBook(folder, 'second'),
        ],
      ))!;
      final router = await _pumpRoute(
        t,
        MangaReadingRepository(_Storage()),
        imageActions: actions,
        coverSettings: coverRepo,
      );
      router.go(_stream, extra: books.first);
      await _until(t, () => find.byType(PageView).evaluate().isNotEmpty);
      await _confirmCover(t);
      expect(actions.covers, hasLength(1));
      expect(coverRepo.writes, 0);
      router.go('/');
      await t.pumpAndSettle();
      expect(find.byType(MangaReaderScreen), findsNothing);
      router.go(_stream, extra: books.last);
      await _until(
        t,
        () => find.text(books.last.manga.title).evaluate().isNotEmpty,
      );
      final result = File('${folder.path}/confirmed-cover.png');
      actions.coverGate!.complete(result);
      await t.pump();
      await t.pump(const Duration(milliseconds: 650));
      expect(coverRepo.covers[books.first.manga.url], result.uri.toString());
      expect(coverRepo.covers[books.last.manga.url], isNull);
      expect(coverRepo.writes, 1);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C817: different books with identical visible titles cannot overwrite their real cover images',
    (t) async {
      final folder = _actionRoot();
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _ActionPaths(folder.path);
      addTearDown(() => PathProviderPlatform.instance = previous);
      final coverRepo = _RecordingCoverRepo();
      final raw = (await t.runAsync(
        () async => [
          await _makeBook(folder, 'first'),
          await _makeBook(folder, 'second'),
        ],
      ))!;
      final books = [
        for (final item in raw)
          MangaReaderRouteExtra(
            manga: item.manga.copyWith(title: 'العنوان العربي نفسه'),
            chapter: item.chapter,
            chapters: item.chapters,
            localChapterDirectory: item.localChapterDirectory,
          ),
      ];
      final router = await _pumpRoute(
        t,
        MangaReadingRepository(_Storage()),
        imageActions: MangaReaderImageActions(Dio()),
        coverSettings: coverRepo,
      );
      for (final (index, entry) in books.indexed) {
        router.go(_stream, extra: entry);
        await _until(t, () {
          final pager = find.byType(MangaPagedReader);
          return pager.evaluate().isNotEmpty &&
              t.widget<MangaPagedReader>(pager).pages.first.imageUrl ==
                  _onDisk(entry).first.imageUrl;
        });
        await _confirmCover(t, expectPreviousCoverNotice: index > 0);
        await _until(t, () => coverRepo.covers.containsKey(entry.manga.url));
      }
      final firstUri = coverRepo.covers[books.first.manga.url]!;
      final secondUri = coverRepo.covers[books.last.manga.url]!;
      expect(firstUri, isNot(secondUri));
      final first = File.fromUri(Uri.parse(firstUri));
      final second = File.fromUri(Uri.parse(secondUri));
      expect(
        first.readAsBytesSync(),
        File.fromUri(Uri.parse(_onDisk(books.first).first.imageUrl))
            .readAsBytesSync(),
      );
      expect(
        second.readAsBytesSync(),
        File.fromUri(Uri.parse(_onDisk(books.last).first.imageUrl))
            .readAsBytesSync(),
      );
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C831: choosing a different cover page gives the cover UI an updated file identity',
    (t) async {
      final folder = _actionRoot();
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _ActionPaths(folder.path);
      addTearDown(() => PathProviderPlatform.instance = previous);
      final coverRepo = _RecordingCoverRepo();
      final entry = (await t.runAsync(() => _makeBook(folder, 'first')))!;
      final router = await _pumpRoute(
        t,
        MangaReadingRepository(_Storage()),
        imageActions: MangaReaderImageActions(Dio()),
        coverSettings: coverRepo,
      );
      router.go(_stream, extra: entry);
      await _until(t, () => find.byType(PageView).evaluate().isNotEmpty);
      await _confirmCover(t);
      await _until(t, () => coverRepo.writes == 1);
      final before = coverRepo.covers[entry.manga.url];
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump(const Duration(milliseconds: 120));
      await _confirmCover(t, expectPreviousCoverNotice: true);
      await _until(t, () => coverRepo.writes == 2);
      final after = coverRepo.covers[entry.manga.url];
      expect(after, isNot(before));
      expect(
        File.fromUri(Uri.parse(after!)).readAsBytesSync(),
        File.fromUri(Uri.parse(_onDisk(entry)[1].imageUrl)).readAsBytesSync(),
      );
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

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

  for (final (mode, fallbackOnly) in [
    (MangaReaderMode.webtoon, false),
    (MangaReaderMode.verticalContinuous, false),
    (MangaReaderMode.webtoon, true),
  ]) {
    final path = fallbackOnly ? 'URL-only catalogue fallback' : 'matching ID';
    testWidgets(
      'connected stream uses the right next chapter (${mode.name}, $path)',
      (t) async {
        final root = Directory.systemTemp.createTempSync(
          'aw-reader-shared-url-',
        );
        addTearDown(() => root.deleteSync(recursive: true));
        final previousPaths = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _ActionPaths(root.path);
        addTearDown(() => PathProviderPlatform.instance = previousPaths);
        final current = _streamChapter('2', 2, url: 'fixture:shared');
        final earlier = _streamChapter(
          '1',
          1,
          url: fallbackOnly ? null : current.url,
        );
        final listedCurrent = fallbackOnly
            ? _streamChapter('catalogue-2', 2, url: current.url)
            : current;
        final next = _streamChapter('3', 3);
        final art = {
          earlier.id: _onDisk(
            (await t.runAsync(() => _makeBook(root, 'first')))!,
          ),
          current.id: _onDisk(
            (await t.runAsync(() => _makeBook(root, 'current')))!,
          ),
          next.id: _onDisk((await t.runAsync(() => _makeBook(root, 'next')))!),
        };
        final releaseNext = Completer<void>();
        addTearDown(() {
          if (!releaseNext.isCompleted) releaseNext.complete();
        });
        final source = _RouteSource((chapter) async {
          if (chapter.id == next.id) await releaseNext.future;
          return art[chapter.id]!;
        });
        final entry = _streamEntry(source, current, [
          earlier,
          listedCurrent,
          next,
        ]);
        await _pumpRoute(
          t,
          MangaReadingRepository(_Storage()),
          source: source,
          launch: entry,
          mode: mode,
        );
        await t.tap(find.text('افتح الكتاب'));

        final view = mode == MangaReaderMode.webtoon
            ? find.byType(MangaWebtoonReader)
            : find.byType(MangaContinuousReader);
        await _until(t, () => view.evaluate().isNotEmpty);
        final state = t.state(view);
        (List<MangaPage>, ScrollController) snapshot() =>
            switch (t.widget(view)) {
              MangaWebtoonReader(:final pages, :final controller) => (
                pages,
                controller!,
              ),
              MangaContinuousReader(:final pages, :final controller) => (
                pages,
                controller!,
              ),
              _ => throw StateError('Expected the mounted connected reader'),
            };

        final (initialPages, scroll) = snapshot();
        expect(initialPages.first.imageUrl, art[current.id]!.first.imageUrl);
        await _until(
          t,
          () => scroll.hasClients && scroll.position.hasContentDimensions,
        );
        final ready = find.text('الفصل التالي').hitTestable();
        final pending = find.text('جارٍ تحميل الفصل التالي').hitTestable();

        Future<void> readDown() async {
          await t.drag(view, const Offset(0, -440));
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 8)),
          );
          await t.pump(const Duration(milliseconds: 220));
        }

        // Use the gesture people use, not the widget's private callback or a
        // controller jump. Hold the next lookup so it can't append before we
        // read which chapter this already-rendered status actually names.
        for (var i = 0; i < 24; i++) {
          if (ready.evaluate().isNotEmpty || pending.evaluate().isNotEmpty) {
            break;
          }
          await readDown();
        }
        final visibleStatus = pending.evaluate().isNotEmpty ? pending : ready;
        expect(visibleStatus, findsOneWidget);
        final visibleCard = find
            .ancestor(of: visibleStatus, matching: find.byType(Material))
            .first;
        final onScreenNames = t
            .widgetList<Text>(
              find.descendant(of: visibleCard, matching: find.byType(Text)),
            )
            .map((text) => text.data)
            .toList();
        final nextTitleShown = onScreenNames.contains(next.name);
        final repeatedCurrentTitle = onScreenNames.contains(current.name);

        final nextIsCorrect = nextTitleShown && !repeatedCurrentTitle;
        if (nextIsCorrect) {
          // A ready card is already visible just before the seam. Finish
          // scrolling so this test releases the fixture only once the real
          // connected handoff has entered its loading state.
          for (var i = 0; i < 12 && pending.evaluate().isEmpty; i++) {
            await readDown();
          }
          expect(pending, findsOneWidget);
        }
        releaseNext.complete();
        if (nextIsCorrect) {
          // Give the file-backed page cache real time to publish the pages.
          // Don't add another gesture that could conceal a scroll reset.
          for (
            var i = 0;
            i < 160 && snapshot().$1.length == initialPages.length;
            i++
          ) {
            await t.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 12)),
            );
            await t.pump(const Duration(milliseconds: 20));
          }
        } else {
          await readDown(); // Observe the dead end after trying to advance.
        }
        final (joined, after) = snapshot();
        debugPrint(
          'chapter ID witness ${mode.name}/$path: '
          'visible=$onScreenNames pages=${initialPages.length}->${joined.length} '
          'nextLookups=${source.calls.where((url) => url == next.url).length}',
        );
        expect(
          (nextTitleShown, repeatedCurrentTitle, joined.length),
          (true, false, 8),
          reason: 'Opening chapter 2 must show and append chapter 3',
        );
        expect(
          joined.take(4).map((page) => page.imageUrl),
          art[current.id]!.map((page) => page.imageUrl),
        );
        expect(
          joined.skip(4).map((page) => page.imageUrl),
          art[next.id]!.map((page) => page.imageUrl),
        );
        expect(after, same(scroll));
        expect(t.state(view), same(state));
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox.shrink());
        await t.pump(const Duration(milliseconds: 550));
      },
    );
  }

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
