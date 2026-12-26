import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/firebase_auth_rest_client.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_source_resolver_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_manifest_v2.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/manga/presentation/manga_details_screen.dart';
import 'package:animewitcher/features/manga/presentation/manga_home_screen.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_row.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_cover_provider.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_screen.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_provider.dart';
import 'package:animewitcher/features/manga/reader/subsampling/src/subsampling_image_painter.dart'
    show SubsamplingImageRenderWidget;
import 'package:animewitcher/features/manga/reader/widgets/manga_chapter_transition_page.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_chapter_picker.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_paged_reader.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_page_image.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_page_scrubber.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_webtoon_reader.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:image/image.dart' as img;
import 'package:visibility_detector/visibility_detector.dart';

import '../../../support/arabic_surface_capture.dart';

const _pageCount = 96;
const _resumePage = _pageCount - 3;
const _first = MangaChapter(
  id: 'offline-c1',
  mangaId: 'offline-manga',
  name: 'الفصل ١',
  url: 'https://example.test/chapter/1',
  number: 1,
);
const _second = MangaChapter(
  id: 'offline-c2',
  mangaId: 'offline-manga',
  name: 'الفصل ٢',
  url: 'https://example.test/chapter/2',
  number: 2,
);

final class _Storage extends StorageService {
  final _values = <String, String>{};

  @override
  String? getString(String key) => _values[key];

  @override
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }

  @override
  Future<void> remove(String key) async => _values.remove(key);

  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) => defaultValue;
}

final class _HeldPageFrame extends ImageStreamCompleter {
  void emit(ui.Image frame) => setImage(ImageInfo(image: frame.clone()));
}

// Account progress also rebuilds the normal Library, which is empty here.
final class _ReopenStorage extends _Storage {
  @override
  String getSelectedLibraryCategory() => 'favorite';

  @override
  ({List<MultimediaItem> items, int total}) getLocalLibraryShelf({
    required String category,
    required bool manga,
    required int limit,
  }) => (items: const <MultimediaItem>[], total: 0);
}

final class _Source extends AnimeWitcherNativeProvider {
  _Source(_Storage storage, {this.chapters = const [_first, _second]})
    : super(Dio(), SettingsRepository(storage));

  final List<MangaChapter> chapters;

  final remotePageRequests = <String>[];
  late final work = MultimediaItem(
    title: 'قصة بلا اتصال',
    url: 'https://example.test/manga/offline-manga',
    posterUrl: '',
    contentType: MultimediaContentType.manga,
    provider: packageName,
    syncData: const {'mangaId': 'offline-manga'},
  );

  @override
  Future<ProviderMediaPage> searchMangaPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async => ProviderMediaPage(items: [work], nextOffset: 1, hasMore: false);

  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) async => MangaLatestChapterPage(
    items: [MangaLatestChapter(manga: work, chapter: _second)],
    nextOffset: 1,
    hasMore: false,
  );

  @override
  Future<MultimediaItem> getMangaDetails(String url) async => work;

  @override
  Future<List<MangaChapter>> getMangaChapters(String url) async => chapters;

  @override
  Future<List<MangaPage>> getMangaChapterPages(
    String mangaUrl,
    MangaChapter chapter,
  ) async {
    remotePageRequests.add(chapter.id);
    throw StateError('A downloaded chapter must not request remote pages');
  }
}

final class _HeldChapterSource extends _Source {
  _HeldChapterSource(super.storage, this.pending, {required super.chapters});

  final Future<List<MangaPage>> pending;

  @override
  Future<List<MangaPage>> getMangaChapterPages(
    String mangaUrl,
    MangaChapter chapter,
  ) {
    if (chapter.id != _second.id) {
      return super.getMangaChapterPages(mangaUrl, chapter);
    }
    remotePageRequests.add(chapter.id);
    return pending;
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
  _Settings([this.defaultMode = MangaReaderMode.webtoon]);

  final MangaReaderMode defaultMode;

  @override
  MangaReaderSettings build() => MangaReaderSettings(
    defaultMode: defaultMode,
    fullScreen: false,
    showReadingMode: false,
    keepScreenOn: false,
    pagePreloadAmount: 4,
  );

  @override
  Future<void> setSettings(MangaReaderSettings value) async => state = value;
}

class _NoTransport extends Fake implements BackgroundDownloaderGateway {}

class _NoDownloadSource extends Fake implements DownloadSourceResolverV2 {}

final class _Downloads extends DownloadsNotifier {
  _Downloads(this.rows, {this.pending, this.watchAccountProgress = false});
  final bool watchAccountProgress;
  final List<DownloadItem> rows;
  final Future<List<DownloadItem>>? Function()? pending;

  @override
  Future<List<DownloadItem>> build() async {
    if (watchAccountProgress) ref.watch(accountDataRevisionProvider);
    final refresh = pending?.call();
    return refresh == null ? rows : await refresh;
  }
}

const _readerProfile = AnimeWitcherProfile(
  documentId: 'offline-reader-profile',
  uid: 'offline-reader-uid',
  signInMethod: AnimeWitcherSignInMethod.email,
);
const _readerToken = 'offline-reader-fixture-token';
const _pendingWatched = 'animewitcher_account_pending_manga_watched_v1';

final class _CachedReaderAccount extends SecureTokenStorage {
  _CachedReaderAccount(super.storage);

  @override
  Future<String?> read(String key) async => switch (key) {
    'animewitcher_account_profile_v1' => jsonEncode(_readerProfile.toJson()),
    'animewitcher_account_session_v1' => jsonEncode(
      AnimeWitcherSession(
        uid: _readerProfile.uid,
        idToken: _readerToken,
        refreshToken: 'offline-fixture-refresh',
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
        signInMethod: _readerProfile.signInMethod,
      ).toJson(),
    ),
    _ => null,
  };
}

final class _RestoredReaderAccount extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      ref.read(animeWitcherAccountServiceProvider).snapshot;
}

final class _HeldReaderProgressAck extends FirestoreRestClient {
  _HeldReaderProgressAck({required super.dio});

  final ack = Completer<void>();
  final writes =
      <({String path, String token, List<Object?> ids, bool read})>[];

  @override
  Future<FirestoreDocument?> getDocument(String path, String idToken) async =>
      null;

  @override
  Future<void> transformArrayFieldValues(
    String path, {
    required String idToken,
    required String field,
    required Iterable<dynamic> values,
    required bool append,
    Map<String, dynamic> baseFields = const <String, dynamic>{},
  }) async {
    expect(field, 'chapters_watched');
    writes.add((
      path: path,
      token: idToken,
      ids: values.toList(),
      read: append,
    ));
    await ack.future;
  }
}

List<int> _color(MangaChapter chapter, int page) => [
  32 + page % 128,
  chapter == _first ? 71 : 158,
  103,
  255,
];

Future<DownloadItem> _download(
  Directory folder,
  MangaChapter chapter,
  MultimediaItem work, {
  int pageCount = _pageCount,
  bool sealManifest = false,
  bool lastAsGif = false,
  String? logicalId,
}) async {
  await folder.create();
  final digests = <int, String>{};
  for (var page = 0; page < pageCount; page++) {
    final color = _color(chapter, page);
    final picture = img.Image(width: 22, height: 26);
    img.fill(picture, color: img.ColorRgb8(color[0], color[1], color[2]));
    final prefix = (page + 1).toString().padLeft(4, '0');
    final gif = lastAsGif && page == pageCount - 1;
    final file = File('${folder.path}/$prefix.${gif ? 'gif' : 'png'}');
    file.writeAsBytesSync(
      gif ? img.encodeGif(picture) : img.encodePng(picture),
    );
    if (sealManifest) {
      digests[page] = await MangaChapterManifestV2.pageDigest(file);
    }
  }
  await MangaChapterManifestV2(
    version: MangaChapterManifestV2.currentVersion,
    mangaId: chapter.mangaId,
    chapterId: chapter.id,
    pageCount: pageCount,
    completedIndexes: {for (var p = 0; p < pageCount; p++) p},
    isComplete: true,
    pageDigests: digests,
  ).writeTo(folder);
  return DownloadItem(
    task: DownloadTaskPresentation(taskId: chapter.id, url: chapter.url, filename: 'manga'),
    status: TaskStatus.complete,
    progress: 1,
    item: work,
    chapter: chapter,
    mediaKind: DownloadMediaKind.mangaChapter,
    timestamp: 1,
    logicalId: logicalId,
    destinationPath: folder.path,
  );
}

GoRouter _offlineRouter() => GoRouter(
  routes: [
    GoRoute(path: '/', builder: (_, _) => const MangaHomeScreen()),
    GoRoute(
      path: '/manga-details',
      builder: (context, state) =>
          MangaDetailsRoute($extra: state.extra! as MangaDetailsRouteExtra)
              .build(context, state),
    ),
    GoRoute(
      path: '/manga-reader',
      builder: (context, state) =>
          MangaReaderRoute($extra: state.extra! as MangaReaderRouteExtra)
              .build(context, state),
    ),
  ],
);

Widget _offlineApp({
  required GoRouter router,
  required _Storage storage,
  required _Source source,
  required List<DownloadItem> downloads,
  required GlobalKey boundaryKey,
  MangaReaderMode mode = MangaReaderMode.webtoon,
  AnimeWitcherAccountService? account,
  bool useProductionTheme = false,
  Future<List<DownloadItem>>? Function()? downloadsPending,
  LogicalDownloadStoreV2? downloadStore,
  bool watchAccountProgress = false,
  Future<void> Function(String, Iterable<String>, bool)? enqueueReading,
}) => ProviderScope(
  overrides: [
    extensionManagerProvider.overrideWith(() => _Manager(source)),
    storageServiceProvider.overrideWithValue(storage),
    if (account == null)
      mangaReadingRepositoryProvider.overrideWith(
        (ref) => MangaReadingRepository(
          storage,
          enqueueReadStates: enqueueReading,
          onChanged: () =>
              ref.read(mangaReadingRevisionProvider.notifier).bump(),
        ),
      )
    else ...[
      secureTokenStorageProvider.overrideWithValue(
        _CachedReaderAccount(storage),
      ),
      animeWitcherAccountServiceProvider.overrideWithValue(account),
      animeWitcherAccountControllerProvider.overrideWith(
        _RestoredReaderAccount.new,
      ),
    ],
    mangaReaderSettingsProvider.overrideWith(() => _Settings(mode)),
    mangaReaderCustomCoversProvider.overrideWith(_NoCovers.new),
    artworkFallbackServiceProvider.overrideWithValue(_NoArtwork(storage)),
    downloadsProvider.overrideWith(
      () => _Downloads(
        downloads,
        pending: downloadsPending,
        watchAccountProgress: watchAccountProgress,
      ),
    ),
    if (downloadStore != null) ...[
      logicalDownloadStoreV2Provider.overrideWithValue(downloadStore),
      downloadManagerV2Provider.overrideWith((ref) {
        final manager = DownloadManagerV2(
          store: downloadStore,
          gateway: _NoTransport(),
          sourceResolver: _NoDownloadSource(),
        );
        ref.onDispose(() => unawaited(manager.dispose()));
        return manager;
      }),
    ],
    // These are completed files; no fixture relies on the native queue.
    downloadProgressProvider.overrideWithValue(const {}),
  ],
  child: RepaintBoundary(
    key: boundaryKey,
    child: MaterialApp.router(
      routerConfig: router,
      debugShowCheckedModeBanner: account == null && !useProductionTheme,
      theme: account != null || useProductionTheme
          ? AppTheme.createDarkTheme(null)
          : null,
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
    ),
  ),
);

Future<void> _openChapterRow(
  WidgetTester tester,
  MangaChapter chapter,
  Future<void> Function(String, bool Function()) waitFor,
) async {
  // The rows below the toolbar are built lazily on the small phone.
  final filters = find.byKey(const ValueKey('manga-chapter-filter-all'));
  await waitFor('Chapter filters', () => filters.evaluate().isNotEmpty);
  await Scrollable.ensureVisible(tester.element(filters), alignment: .25);
  await tester.pump(const Duration(milliseconds: 260));
  final row = find.byKey(ValueKey('manga-chapter-row-${chapter.id}'));
  await waitFor('Chapter ${chapter.id}', () => row.evaluate().isNotEmpty);
  await Scrollable.ensureVisible(tester.element(row), alignment: .5);
  await tester.pump();
  expect(find.byKey(const ValueKey('manga-read-pill')), findsNothing);
  await tester.tap(row.hitTestable());
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets(
    'single-page Webtoon centers the persisted page with multiple seams',
    (tester) async {
      const opening = SizedBox(height: 25);
      const preceding = SizedBox(height: 26);
      const centered = SizedBox(height: 27);
      const following = SizedBox(height: 28);
      const invalid = SizedBox(height: 29);
      final oldInterval = VisibilityDetectorController.instance.updateInterval;
      VisibilityDetectorController.instance.updateInterval = Duration.zero;
      addTearDown(
        () =>
            VisibilityDetectorController.instance.updateInterval = oldInterval,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: MangaWebtoonReader(
            pages: List.generate(
              8,
              (i) => MangaPage(index: i, imageUrl: 'page:$i'),
            ),
            initialPage: 3,
            onPageChanged: (_) {},
            pageBuilder: (_, _) => const SizedBox(height: 80),
            sectionDividers: const {
              6: following,
              3: centered,
              2: preceding,
              0: opening,
              8: invalid,
              -1: invalid,
            },
          ),
        ),
      );
      final scrollView = find.byType(CustomScrollView);
      final scroll = tester.widget<CustomScrollView>(scrollView);
      final lists = scroll.slivers.whereType<SliverList>().toList();
      expect(lists.map((sliver) => sliver.delegate.estimatedChildCount), [
        6,
        6,
      ]);
      expect(scroll.center, lists.last.key);
      final context = tester.element(scrollView);
      Object? rowIdentity(Widget? row) =>
          row is KeepAlive ? row.child.key : row;
      Iterable<Object?> rows(SliverList list) sync* {
        final delegate = list.delegate as SliverChildBuilderDelegate;
        for (var i = 0; i < delegate.childCount!; i++) {
          yield rowIdentity(delegate.builder(context, i));
        }
      }

      const page = 'manga-webtoon';
      // The leading sliver grows upward from the center. Delegate index 0
      // is immediately before the resumed page; top-to-bottom reverses it.
      final leadingRows = rows(lists.first).toList(growable: false);
      expect(leadingRows.first, same(centered));
      expect(leadingRows.reversed, [
        opening,
        const ValueKey('$page-0-0'),
        const ValueKey('$page-1-1'),
        preceding,
        const ValueKey('$page-2-2'),
        centered,
      ]);
      expect(rows(lists.last), [
        const ValueKey('$page-3-3'),
        const ValueKey('$page-4-4'),
        const ValueKey('$page-5-5'),
        following,
        const ValueKey('$page-6-6'),
        const ValueKey('$page-7-7'),
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'Arabic Manga Home resumes offline Webtoon and scrolls through its chapter seam',
    (tester) async {
      tester.view.physicalSize = const Size(390, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final visibility = VisibilityDetectorController.instance;
      final visibilityInterval = visibility.updateInterval;
      visibility.updateInterval = Duration.zero;
      addTearDown(() => visibility.updateInterval = visibilityInterval);
      final root = Directory.systemTemp.createTempSync('aw_manga_home_seam_');
      addTearDown(() => root.delete(recursive: true));
      final storage = _Storage();
      final source = _Source(storage);
      final progress = MangaReadingRepository(storage);
      final downloads = (await tester.runAsync(
        () async => [
          for (final chapter in [_first, _second])
            await _download(
              Directory('${root.path}/${chapter.id}'),
              chapter,
              source.work,
            ),
        ],
      ))!;
      await progress.save(
        MangaReadingProgress(
          mangaId: _first.mangaId,
          chapterId: _first.id,
          pageIndex: _resumePage,
          pageCount: _pageCount,
          updatedAt: 1,
        ),
      );

      final router = _offlineRouter();
      addTearDown(router.dispose);
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        _offlineApp(
          router: router,
          storage: storage,
          source: source,
          downloads: downloads,
          boundaryKey: boundaryKey,
        ),
      );

      final webtoon = find.byType(MangaWebtoonReader);
      final scrollView = find.descendant(
        of: webtoon,
        matching: find.byType(CustomScrollView),
      );
      final mangaReader = find.byType(MangaReaderScreen);
      final details = find.byType(MangaDetailsScreen);
      final home = find.byType(MangaHomeScreen);

      MangaWebtoonReader reader() => tester.widget<MangaWebtoonReader>(webtoon);
      int? savedPage(MangaChapter chapter) =>
          progress.get(chapter.mangaId, chapter.id)?.pageIndex;
      Finder row(int index) =>
          find.byKey(ValueKey('manga-webtoon-$index-$index'));

      Future<void> waitFor(String stage, bool Function() done) async {
        for (var i = 0; i < 280; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 4)),
          );
          await tester.pump(const Duration(milliseconds: 24));
          if (done()) return;
        }
        fail(
          '$stage did not arrive; remote=${source.remotePageRequests}, '
          'chapter 1=${savedPage(_first)}, chapter 2=${savedPage(_second)}',
        );
      }

      Future<List<int>?> renderedPixel(int index) =>
          tester.runAsync<List<int>?>(() async {
            final rowFinder = row(index);
            if (rowFinder.evaluate().isEmpty) return null;
            final visible = tester
                .getRect(rowFinder)
                .intersect(tester.getRect(scrollView));
            if (visible.width < 20 || visible.height < 20) return null;
            final point = visible.center;
            final boundary = tester.renderObject<RenderRepaintBoundary>(
              find.byKey(boundaryKey),
            );
            if (boundary.debugNeedsPaint) return null;
            final image = await boundary.toImage();
            try {
              final rgba = (await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!;
              final offset =
                  (point.dy.floor() * image.width + point.dx.floor()) * 4;
              return [for (var i = 0; i < 4; i++) rgba.getUint8(offset + i)];
            } finally {
              image.dispose();
            }
          });

      Future<void> expectPainted(
        int flatPage,
        MangaChapter chapter,
        int page,
      ) async {
        // Mounting a row is not the readiness signal for a local PNG.
        // The real decode isolate and engine upload must publish its tile
        // before this page owns an image painter, even if fake frames pass.
        final pageRow = row(flatPage);
        final painter = find.descendant(
          of: pageRow,
          matching: find.byType(SubsamplingImageRenderWidget),
        );
        final retry = find.descendant(
          of: pageRow,
          matching: find.text('إعادة المحاولة'),
        );
        final clock = Stopwatch()..start();
        var painterSeen = false;
        List<int>? painted;
        final wanted = _color(chapter, page);
        do {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 8)),
          );
          await tester.pump(const Duration(milliseconds: 32));
          expect(retry, findsNothing, reason: 'local page ${chapter.id}:$page');
          if (painter.evaluate().isEmpty) continue;
          painterSeen = true;
          painted = await renderedPixel(flatPage);
          if (listEquals(painted, wanted)) return;
        } while (clock.elapsed < const Duration(seconds: 4));
        expect(painterSeen, isTrue, reason: 'decoded ${chapter.id}:$page');
        expect(
          painted,
          wanted,
          reason: 'painted RGBA of page $page in ${chapter.id}',
        );
      }

      void expectLayout(int behind, int ahead, {Key? center}) {
        final scroll = tester.widget<CustomScrollView>(scrollView);
        final lists = scroll.slivers.whereType<SliverList>().toList();
        expect(
          lists.map((list) => list.delegate.estimatedChildCount),
          behind == 0 ? [ahead] : [behind, ahead],
        );
        expect(scroll.center, lists.last.key);
        if (center != null) expect(scroll.center, same(center));
      }

      await waitFor(
        'Manga Home',
        () => find.text(source.work.title).evaluate().isNotEmpty,
      );
      final rail = find.text('فصول جديدة');
      expect(rail, findsOneWidget);
      final latest = find.text(source.work.title).first;
      expect(Directionality.of(tester.element(latest)), TextDirection.rtl);
      await tester.tap(latest);
      final chapterToggle = find.byKey(const ValueKey('manga-chapters-toggle'));
      await waitFor(
        'Details chapter section',
        () => chapterToggle.evaluate().isNotEmpty,
      );
      await Scrollable.ensureVisible(
        tester.element(chapterToggle),
        alignment: .25,
      );
      await tester.pump();
      await tester.tap(chapterToggle.hitTestable());
      await _openChapterRow(tester, _first, waitFor);
      await waitFor('Initial download', () => webtoon.evaluate().isNotEmpty);
      expect(Directionality.of(tester.element(webtoon)), TextDirection.rtl);
      expect(reader().initialPage, _resumePage);
      final anchorPages = reader().pages;
      expect(anchorPages, hasLength(_pageCount));
      final readerState = tester.state(webtoon);
      final center = tester.widget<CustomScrollView>(scrollView).center!;
      final controller = reader().controller!;
      expectLayout(_resumePage, 3, center: center);
      await expectPainted(_resumePage, _first, _resumePage);

      for (var i = 0; i < 10 && reader().pages.length == _pageCount; i++) {
        await tester.timedDrag(
          scrollView,
          const Offset(0, -410),
          const Duration(milliseconds: 420),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 9)),
        );
        await tester.pump(const Duration(milliseconds: 30));
      }
      await waitFor(
        'Append second download',
        () => reader().pages.length == 2 * _pageCount,
      );
      final appendedPages = reader().pages;
      expect(appendedPages, isNot(same(anchorPages)));
      expect(appendedPages.take(_pageCount), orderedEquals(anchorPages));
      expect(reader().sectionDividers.keys, [_pageCount]);
      final seam = find.byWidgetPredicate(
        (widget) =>
            widget is MangaReaderChapterDivider &&
            widget.currentChapter.id == _first.id &&
            widget.nextChapter?.id == _second.id,
      );
      expect(seam, findsOneWidget);
      expect(
        find.descendant(of: seam, matching: find.text('الفصل التالي')),
        findsOneWidget,
      );
      expect(tester.state(webtoon), same(readerState));
      expect(reader().controller, same(controller));
      expectLayout(_resumePage, _pageCount + 4, center: center);

      for (var i = 0; i < 16 && (savedPage(_second) ?? -1) < 1; i++) {
        await tester.timedDrag(
          scrollView,
          const Offset(0, -250),
          const Duration(milliseconds: 390),
        );
        await tester.pump(const Duration(milliseconds: 1100));
      }
      // Advance beyond the first page's height change before sampling the
      // persisted anchor. Native image completion can otherwise settle
      // between the last screenshot and the navigation flush.
      await tester.timedDrag(
        scrollView,
        const Offset(0, -350),
        const Duration(milliseconds: 450),
      );
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 350));
      }
      final secondPage = savedPage(_second);
      expect(secondPage, greaterThanOrEqualTo(1));
      await expectPainted(_pageCount + secondPage!, _second, secondPage);
      final settledOffset = controller.offset;
      final scope = ProviderScope.containerOf(tester.element(webtoon));
      final settings = scope.read(mangaReaderSettingsProvider.notifier);
      final standardSettings = scope.read(mangaReaderSettingsProvider);

      final gear = find
          .byKey(const ValueKey<String>('manga-reader-settings-button'))
          .hitTestable();
      final scrim = find.byKey(
        const ValueKey<String>('manga-reader-settings-scrim'),
      );
      if (gear.evaluate().isEmpty) {
        await tester.tapAt(tester.getCenter(scrollView));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(milliseconds: 350));
      }
      expect(gear, findsOneWidget);
      expect(scrim, findsNothing);

      List<SliverChildDelegate> delegates() => tester
          .widget<CustomScrollView>(scrollView)
          .slivers
          .whereType<SliverList>()
          .map((sliver) => sliver.delegate)
          .toList();
      var changedBodies = 0;
      var changedDelegates = 0;
      for (var i = 0; i < 12; i++) {
        final before = reader();
        final beforeDelegates = delegates();
        if (i.isEven) {
          expect(gear, findsOneWidget);
          await tester.tap(gear);
        } else {
          await tester.tapAt(const Offset(16, 105));
        }
        await tester.pump();
        expect(scrim, i.isEven ? findsOneWidget : findsNothing);
        final after = reader();
        final afterDelegates = delegates();
        if (!identical(before, after)) changedBodies++;
        expect(afterDelegates, hasLength(2));
        for (var j = 0; j < afterDelegates.length; j++) {
          if (!identical(beforeDelegates[j], afterDelegates[j])) {
            changedDelegates++;
          }
        }
        expect(after.pages, same(appendedPages));
        expect(after.settings, same(standardSettings));
        expect(after.controller, same(controller));
        expect(tester.state(webtoon), same(readerState));
        expect(controller.offset, settledOffset);
      }
      printOnFailure(
        'Webtoon overlay opens/closes: '
        'body replacements=$changedBodies, '
        'sliver delegate replacements=$changedDelegates',
      );
      final stockBody = Platform.environment['AW_WEBTOON_BODY_STOCK'] == '1';
      expect(changedBodies, stockBody ? 12 : 0);
      expect(changedDelegates, stockBody ? 24 : 0);
      expect(savedPage(_second), secondPage);
      await expectPainted(_pageCount + secondPage, _second, secondPage);
      debugPrint(
        'WEBTOON_OVERLAY_METRICS body_replacements=$changedBodies '
        'delegate_replacements=$changedDelegates toggles=12',
      );
      var changedPageLists = 0;
      var copiedPageReferences = 0;
      for (var i = 0; i < 12; i++) {
        final before = reader();
        await settings.setSettings(
          standardSettings.copyWith(showPageNumber: i.isOdd),
        );
        await tester.pump(const Duration(milliseconds: 32));
        final after = reader();
        expect(after, isNot(same(before)), reason: 'reader actually rebuilt');
        if (!identical(after.pages, before.pages)) {
          changedPageLists++;
          copiedPageReferences += after.pages.length;
        }
        expect(after.pages, orderedEquals(appendedPages));
      }
      expect(
        changedPageLists,
        0,
        reason: 'unchanged stream keeps its page list',
      );
      expect(copiedPageReferences, 0);
      expect(controller.offset, settledOffset);
      expectLayout(_resumePage, _pageCount + 4, center: center);
      expect(tester.state(webtoon), same(readerState));
      expect(savedPage(_second), secondPage);
      await expectPainted(_pageCount + secondPage, _second, secondPage);

      expect(source.remotePageRequests, isEmpty);
      router.pop();
      await waitFor(
        'Back to Details',
        () => mangaReader.evaluate().isEmpty && details.evaluate().isNotEmpty,
      );
      await tester.pump(const Duration(milliseconds: 300));
      final reopenPage = savedPage(_second)!;
      expect(reopenPage, greaterThan(0));
      await _openChapterRow(tester, _second, waitFor);
      await waitFor(
        'Reopen second download',
        () => webtoon.evaluate().isNotEmpty,
      );
      expect(reader().initialPage, reopenPage);
      expect(reader().pages, isNot(same(appendedPages)));
      expect(
        reader().pages.map((page) => page.imageUrl),
        orderedEquals(
          appendedPages.skip(_pageCount).map((page) => page.imageUrl),
        ),
      );
      expect(reader().sectionDividers, isEmpty);
      expectLayout(reopenPage, _pageCount - reopenPage);
      await expectPainted(reopenPage, _second, reopenPage);

      router.pop();
      await waitFor(
        'Back to Details again',
        () => mangaReader.evaluate().isEmpty && details.evaluate().isNotEmpty,
      );
      router.pop();
      await waitFor(
        'Back to Manga Home',
        () => details.evaluate().isEmpty && home.evaluate().isNotEmpty,
      );
      expect(rail, findsOneWidget);
      expect(source.remotePageRequests, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 500));
    },
  );

  testWidgets(
    'Arabic Manga Home opens local paged chapters, follows RTL keys and restores progress',
    (tester) async {
      tester.view.physicalSize = const Size(390, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final root = Directory.systemTemp.createTempSync('aw_manga_paged_');
      addTearDown(() => root.delete(recursive: true));
      final storage = _Storage();
      final source = _Source(storage, chapters: const [_second, _first]);
      final progress = MangaReadingRepository(storage);
      final downloads = (await tester.runAsync(
        () async => [
          for (final chapter in [_second, _first])
            await _download(
              Directory('${root.path}/${chapter.id}'),
              chapter,
              source.work,
            ),
        ],
      ))!;
      await progress.save(
        const MangaReadingProgress(
          mangaId: 'offline-manga',
          chapterId: 'offline-c1',
          pageIndex: _resumePage,
          pageCount: _pageCount,
          updatedAt: 2,
          isBookmarked: true,
        ),
      );
      await progress.save(
        const MangaReadingProgress(
          mangaId: 'offline-manga',
          chapterId: 'offline-c2',
          pageIndex: 13,
          pageCount: _pageCount,
          updatedAt: 1,
        ),
      );

      final router = _offlineRouter();
      addTearDown(router.dispose);
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        _offlineApp(
          router: router,
          storage: storage,
          source: source,
          downloads: downloads,
          boundaryKey: boundaryKey,
          mode: MangaReaderMode.pagedRtl,
        ),
      );

      final paged = find.byType(MangaPagedReader);
      final pageView = find.descendant(
        of: paged,
        matching: find.byType(PageView),
      );
      final details = find.byType(MangaDetailsScreen);
      final home = find.byType(MangaHomeScreen);
      final visited = <String>[];
      MangaPagedReader reader() => tester.widget<MangaPagedReader>(paged);
      Future<void> waitFor(String stage, bool Function() ready) async {
        final clock = Stopwatch()..start();
        do {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 6)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (ready()) return;
        } while (clock.elapsed < const Duration(seconds: 5));
        fail(
          '$stage not reached; visited=$visited, remote=${source.remotePageRequests}',
        );
      }

      final retry = find.text('إعادة المحاولة');
      Future<void> expectPage(
        MangaChapter chapter,
        int index, {
        required MangaChapter? next,
      }) async {
        await waitFor('${chapter.id}:$index with a mounted page', () {
          if (paged.evaluate().length != 1) return false;
          final value = reader();
          final transition =
              value.trailingPage! as MangaReaderChapterTransitionPage;
          final controller = tester.widget<PageView>(pageView).controller!;
          return transition.currentChapter.id == chapter.id &&
              controller.hasClients &&
              controller.page == index.toDouble();
        });
        final value = reader();
        final transition =
            value.trailingPage! as MangaReaderChapterTransitionPage;
        expect(transition.nextChapter?.id, next?.id);
        expect(value.onTrailingAdvance != null, next != null);
        expect(value.rtl, isTrue);
        expect(value.doublePage, isFalse);
        expect(value.settings.splitWidePages, isFalse);
        expect(Directionality.of(tester.element(paged)), TextDirection.rtl);
        expect(
          value.pages.map((page) => page.index),
          orderedEquals(List<int>.generate(_pageCount, (i) => i)),
        );
        for (final page in value.pages) {
          final uri = Uri.parse(page.imageUrl);
          expect(uri.scheme, 'file');
          expect(uri.pathSegments.reversed.take(2), [
            '${(page.index + 1).toString().padLeft(4, '0')}.png',
            chapter.id,
          ]);
        }
        final expected = _color(chapter, index);
        List<int>? painted;
        final clock = Stopwatch()..start();
        do {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 8)),
          );
          await tester.pump(const Duration(milliseconds: 24));
          expect(retry, findsNothing);
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(boundaryKey),
          );
          if (boundary.debugNeedsPaint) continue;
          painted = await tester.runAsync(() async {
            final image = await boundary.toImage();
            try {
              final rgba = (await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!;
              final offset =
                  (image.height ~/ 2 * image.width + image.width ~/ 2) * 4;
              return [for (var i = 0; i < 4; i++) rgba.getUint8(offset + i)];
            } finally {
              image.dispose();
            }
          });
          if (listEquals(painted, expected)) break;
        } while (clock.elapsed < const Duration(seconds: 5));
        expect(
          painted,
          expected,
          reason: 'offline RGBA of ${chapter.id}:$index',
        );
        visited.add('${chapter.id}:$index:${painted!.join(',')}');
      }

      await waitFor(
        'Manga Home',
        () => find.text(source.work.title).evaluate().isNotEmpty,
      );
      await tester.tap(find.text(source.work.title).first);
      final chapterToggle = find.byKey(const ValueKey('manga-chapters-toggle'));
      await waitFor('Details', () => chapterToggle.evaluate().isNotEmpty);
      await Scrollable.ensureVisible(
        tester.element(chapterToggle),
        alignment: .25,
      );
      await tester.pump();
      await tester.tap(chapterToggle.hitTestable());
      await _openChapterRow(tester, _first, waitFor);
      await expectPage(_first, _resumePage, next: _second);
      for (final (key, index) in [
        (LogicalKeyboardKey.arrowLeft, _resumePage + 1),
        (LogicalKeyboardKey.arrowRight, _resumePage),
        (LogicalKeyboardKey.arrowRight, _resumePage - 1),
      ]) {
        await tester.sendKeyEvent(key);
        await expectPage(_first, index, next: _second);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await expectPage(_second, 13, next: null);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await expectPage(_second, 14, next: null);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await expectPage(_first, _resumePage - 1, next: _second);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await expectPage(_second, 14, next: null);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await waitFor(
        'Back to Details',
        () => paged.evaluate().isEmpty && details.evaluate().isNotEmpty,
      );
      await tester.pump(const Duration(milliseconds: 320));
      await _openChapterRow(tester, _second, waitFor);
      await expectPage(_second, 14, next: null);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await waitFor(
        'Restored Details',
        () => paged.evaluate().isEmpty && details.evaluate().isNotEmpty,
      );
      await tester.pump(const Duration(milliseconds: 320));

      final saved = Map<String, Object?>.fromEntries(
        storage._values.entries
            .where((e) => e.key.startsWith('manga_progress:'))
            .map((e) {
              final row = jsonDecode(e.value) as Map<String, dynamic>;
              expect(row.remove('updatedAt'), greaterThan(2));
              return MapEntry(e.key, row);
            }),
      );
      expect(saved, {
        'manga_progress:5d627ffeb08abfe290f60a6db6fc1d2b:3ec63289e41198a4c121c057aa9b6cad':
            {
              'mangaId': 'offline-manga',
              'chapterId': 'offline-c1',
              'pageIndex': _resumePage - 1,
              'pageCount': _pageCount,
              'isRead': false,
              'isBookmarked': true,
            },
        'manga_progress:5d627ffeb08abfe290f60a6db6fc1d2b:299bcd3c884984ce35fe0046afa6bd99':
            {
              'mangaId': 'offline-manga',
              'chapterId': 'offline-c2',
              'pageIndex': 14,
              'pageCount': _pageCount,
              'isRead': false,
              'isBookmarked': false,
            },
      });
      expect(source.remotePageRequests, isEmpty);
      router.pop();
      await waitFor(
        'Back to Manga Home',
        () => details.evaluate().isEmpty && home.evaluate().isNotEmpty,
      );
      expect(find.text('فصول جديدة'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 500));
    },
  );

  testWidgets(
    'offline Next paints the saved chapter before the completed chapter cloud ACK',
    (tester) async {
      tester.view.physicalSize = const Size(390, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(loadArabicSurfaceFonts);
      final storage = _Storage();
      final source = _Source(storage);
      final local = MangaReadingRepository(storage);
      final temp = Directory.systemTemp.createTempSync(
        'aw_offline_reader_ack_',
      );
      addTearDown(() => temp.delete(recursive: true));
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) => handler.reject(
              DioException(
                requestOptions: options,
                message: 'Unexpected offline fixture request',
              ),
            ),
          ),
        );
      addTearDown(() => dio.close(force: true));
      final firestore = _HeldReaderProgressAck(dio: dio);
      final account = AnimeWitcherAccountService(
        storage: storage,
        secureStorage: _CachedReaderAccount(storage),
        auth: FirebaseAuthRestClient(
          dio: dio,
          apiKey: 'offline-reader-fixture',
        ),
        firestore: firestore,
      );
      await account.restoreCachedSession();
      expect(account.isSignedIn, isTrue);
      const pageCount = 4;
      final downloads = (await tester.runAsync(
        () async => [
          for (final chapter in [_first, _second])
            await _download(
              Directory('${temp.path}/${chapter.id}'),
              chapter,
              source.work,
              pageCount: pageCount,
            ),
        ],
      ))!;
      for (final (chapter, page) in [(_first, pageCount - 2), (_second, 1)]) {
        await local.save(
          MangaReadingProgress(
            mangaId: chapter.mangaId,
            chapterId: chapter.id,
            pageIndex: page,
            pageCount: pageCount,
            updatedAt: 1,
            isBookmarked: true,
          ),
        );
      }
      MangaReadingProgress? saved(MangaChapter chapter) =>
          local.get(chapter.mangaId, chapter.id);
      final priorB = saved(_second)!.toJson();
      final router = _offlineRouter();
      addTearDown(router.dispose);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        _offlineApp(
          router: router,
          storage: storage,
          source: source,
          downloads: downloads,
          boundaryKey: boundary,
          mode: MangaReaderMode.pagedRtl,
          account: account,
        ),
      );
      Future<void> pumpDiskFrame() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 12)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }

      Future<void> waitFor(String stage, bool Function() ready) async {
        for (var i = 0; i < 45 && !ready(); i++) {
          await pumpDiskFrame();
        }
        expect(ready(), isTrue, reason: stage);
      }

      Future<List<int>?> paintedColor() async {
        final surface = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(boundary),
        );
        if (surface.debugNeedsPaint) return null;
        return tester.runAsync(() async {
          final image = await surface.toImage();
          try {
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            final offset =
                (image.height ~/ 2 * image.width + image.width ~/ 2) * 4;
            return [for (var i = 0; i < 4; i++) bytes.getUint8(offset + i)];
          } finally {
            image.dispose();
          }
        });
      }

      final paged = find.byType(MangaPagedReader);
      final reader = find.byType(MangaReaderScreen);
      final details = find.byType(MangaDetailsScreen);
      MangaPagedReader pageView() => tester.widget<MangaPagedReader>(paged);
      MangaChapter visibleChapter() =>
          (pageView().trailingPage! as MangaReaderChapterTransitionPage)
              .currentChapter;
      int visibleIndex() => tester
          .widget<MangaReaderPageScrubber>(find.byType(MangaReaderPageScrubber))
          .index;

      try {
        await waitFor(
          'Manga Home',
          () => find.text(source.work.title).evaluate().isNotEmpty,
        );
        await tester.tap(find.text(source.work.title).first);
        final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
        await waitFor('Manga Details', () => toggle.evaluate().isNotEmpty);
        await Scrollable.ensureVisible(tester.element(toggle), alignment: .25);
        await tester.pump();
        await tester.tap(toggle.hitTestable());
        final detailsState = tester.state(details);
        await _openChapterRow(tester, _first, waitFor);
        await waitFor('A has local pages', () => paged.evaluate().length == 1);
        final readerState = tester.state(reader);
        expect(visibleChapter().id, _first.id);
        expect(visibleIndex(), pageCount - 2);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump(const Duration(milliseconds: 16));
        expect(visibleIndex(), pageCount - 1);
        expect(saved(_first)?.isRead, isFalse);
        expect(firestore.writes, isEmpty);
        final next = find.byKey(const ValueKey('manga-reader-next-chapter'));
        expect(next.hitTestable(), findsOneWidget);
        await tester.tap(next);
        await waitFor(
          'finished A entered its cloud write',
          () => firestore.writes.isNotEmpty,
        );
        final outbox = storage.getString(_pendingWatched)!;
        final mutation =
            (jsonDecode(outbox) as Map<String, dynamic>).values.single
                as Map<String, dynamic>;
        expect(mutation['owner_uid'], _readerProfile.uid);
        expect(mutation['revision'], isNotEmpty);
        expect(mutation['manga_id'], _first.mangaId);
        expect(mutation['chapter_ids'], [_first.id]);
        expect(mutation['watched'], isTrue);
        final write = firestore.writes.single;
        expect(
          write.path,
          'users/${_readerProfile.documentId}/chapters_watched/${_first.mangaId}',
        );
        expect(write.token, _readerToken);
        expect(write.ids, [_first.id]);
        expect(write.read, isTrue);
        final savedA = saved(_first)!;
        expect(
          (savedA.pageIndex, savedA.isRead, savedA.isBookmarked),
          (pageCount - 1, true, true),
        );

        // Bound both captures to the same logical step with only remote ACK
        // held. Allow local manifest reads/decode to finish in the meantime.
        List<int>? pixel;
        for (var i = 0; i < 30; i++) {
          await pumpDiskFrame();
          pixel = await paintedColor();
        }
        expect(firestore.ack.isCompleted, isFalse);
        expect(tester.state(reader), same(readerState));
        expect(source.remotePageRequests, isEmpty);
        expect(saved(_second)!.toJson(), priorB);
        final actual = (visibleChapter().id, visibleIndex());
        debugPrint(
          'offline Reader while cloud ACK held: $actual, RGBA=$pixel; durable A=${savedA.isRead}',
        );
        await captureArabicSurface(
          tester,
          boundary,
          'offline-reader-next-cloud-ack',
        );
        expect(actual, (_second.id, 1));
        expect(pixel, _color(_second, 1));
        expect(
          Uri.parse(pageView().pages[1].imageUrl).toFilePath(),
          '${downloads[1].destinationPath}/0002.png',
        );

        // B can continue and save independently of A's network failure.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump(const Duration(milliseconds: 16));
        expect(visibleIndex(), 2);
        await tester.pump(const Duration(milliseconds: 1016));
        await waitFor(
          'B saved its own progress',
          () => saved(_second)?.pageIndex == 2,
        );
        final savedB = saved(_second)!.toJson();
        expect(savedB['isRead'], isFalse);
        expect(savedB['isBookmarked'], isTrue);
        firestore.ack.completeError(StateError('offline ACK unavailable'));
        for (var i = 0; i < 3; i++) {
          await pumpDiskFrame();
        }
        expect((visibleChapter().id, visibleIndex()), (_second.id, 2));
        expect(saved(_first)!.toJson(), savedA.toJson());
        expect(saved(_second)!.toJson(), savedB);
        expect(storage.getString(_pendingWatched), outbox);
        expect(firestore.writes, hasLength(1));
        expect(source.remotePageRequests, isEmpty);
        expect(tester.takeException(), isNull);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await waitFor(
          'back to the mounted Details route',
          () => reader.evaluate().isEmpty && details.evaluate().isNotEmpty,
        );
        expect(tester.state(details), same(detailsState));
      } finally {
        if (!firestore.ack.isCompleted) firestore.ack.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 500));
      }
    },
  );

  for (final (label, inPlace, legacyOnly, brokenExact) in [
    ('exact chapter after an earlier URL alias', false, false, false),
    ('next chapter after an earlier URL alias', true, false, false),
    ('one legacy archive with the correct manifest', false, true, false),
    ('corrupt exact chapter never opens the earlier alias', false, false, true),
  ]) {
    testWidgets('Offline reader: $label', (tester) async {
      await tester.runAsync(loadArabicSurfaceFonts);
      tester.view.physicalSize = const Size(390, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final root = Directory.systemTemp.createTempSync(
        'aw_manga_exact_archive_',
      );
      addTearDown(() => root.delete(recursive: true));
      // Two real saved chapters can share a provider URL. Their file and
      // progress identities remain different, even if the labels agree.
      const target = MangaChapter(
        id: 'offline-c2',
        mangaId: 'offline-manga',
        name: 'الفصل ٢',
        url: 'https://example.test/chapter/1',
        number: 2,
      );
      const pageCount = 4;
      final storage = _Storage();
      final source = _Source(
        storage,
        chapters: inPlace ? const [_first, target] : const [target],
      );
      final progress = MangaReadingRepository(storage);
      final rows = (await tester.runAsync(() async {
        Future<DownloadItem> row(
          MangaChapter chapter, {
          bool legacy = false,
        }) async {
          final saved = await _download(
            Directory('${root.path}/${chapter.id}'),
            chapter,
            source.work,
            pageCount: pageCount,
            sealManifest: true,
          );
          return DownloadItem(
            task: saved.task,
            status: saved.status,
            progress: saved.progress,
            item: saved.item,
            mediaKind: saved.mediaKind,
            trackingUrl: chapter.url,
            chapter: legacy ? null : chapter,
            logicalId: legacy
                ? null
                : logicalDownloadIdForMangaChapter(
                    mangaId: chapter.mangaId,
                    chapterId: chapter.id,
                  ).value,
            timestamp: saved.timestamp,
            destinationPath: saved.destinationPath,
          );
        }

        final firstRow = await row(_first);
        final targetRow = await row(target, legacy: legacyOnly);
        if (brokenExact) {
          // A valid but different PNG at the selected path must not beat its
          // sealed manifest. The neighboring chapter remains intact.
          await File('${firstRow.destinationPath}/0002.png')
              .copy('${targetRow.destinationPath}/0002.png');
        }
        return [if (!legacyOnly) firstRow, targetRow];
      }))!;
      final bPage = '${rows.last.destinationPath}/0002.png';
      final bBytes = File(bPage).readAsBytesSync();
      for (final (chapter, page) in [(_first, 2), (target, 1)]) {
        await progress.save(
          MangaReadingProgress(
            mangaId: chapter.mangaId,
            chapterId: chapter.id,
            pageIndex: page,
            pageCount: pageCount,
            updatedAt: 1,
            isBookmarked: true,
          ),
        );
      }
      Map<String, Object?> saved(MangaChapter chapter) =>
          progress.get(chapter.mangaId, chapter.id)!.toJson();
      final oldA = saved(_first);
      final oldB = saved(target);

      final router = _offlineRouter();
      addTearDown(router.dispose);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        _offlineApp(
          router: router,
          storage: storage,
          source: source,
          downloads: rows,
          boundaryKey: boundary,
          mode: MangaReaderMode.pagedRtl,
          useProductionTheme: true,
        ),
      );
      Future<void> diskFrame() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 12)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }

      Future<void> waitFor(String stage, bool Function() ready) async {
        for (var i = 0; i < 80 && !ready(); i++) {
          await diskFrame();
        }
        expect(ready(), isTrue, reason: '$stage: ${source.remotePageRequests}');
      }

      final details = find.byType(MangaDetailsScreen);
      final reader = find.byType(MangaReaderScreen);
      final paged = find.byType(MangaPagedReader);
      final failed = find.text('تعذر تحميل صفحات الفصل');
      MangaPagedReader pageView() => tester.widget<MangaPagedReader>(paged);
      String? visibleChapter() => paged.evaluate().isEmpty
          ? null
          : (pageView().trailingPage! as MangaReaderChapterTransitionPage)
                .currentChapter
                .id;
      try {
        final cover = find.text(source.work.title);
        await waitFor('Manga Home card', () => cover.evaluate().isNotEmpty);
        await tester.tap(cover.hitTestable().first);
        final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
        await waitFor('Manga Details', () => toggle.evaluate().isNotEmpty);
        await Scrollable.ensureVisible(tester.element(toggle), alignment: .25);
        await tester.pump();
        await tester.tap(toggle.hitTestable());
        final parent = tester.state(details);
        final parentRoute = ModalRoute.of(tester.element(details));

        Object? priorReader;
        if (inPlace) {
          await _openChapterRow(tester, _first, waitFor);
          await waitFor('A opens locally', () => visibleChapter() == _first.id);
          priorReader = tester.state(reader);
          // The arrow is the ordinary paged-reader action, not a controller
          // method. It moves to the last page and reveals the Next button.
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          final next = find.byKey(const ValueKey('manga-reader-next-chapter'));
          await waitFor(
            'Next chapter action',
            () => next.hitTestable().evaluate().isNotEmpty,
          );
          await tester.tap(next.hitTestable());
        } else {
          await _openChapterRow(tester, target, waitFor);
        }
        await waitFor(
          'settled Reader result for B',
          () => visibleChapter() == target.id || failed.evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(milliseconds: 350));
        if (failed.evaluate().isNotEmpty) {
          if (!legacyOnly && !inPlace && !brokenExact) {
            final initial = tester
                .widget<MangaReaderScreen>(reader)
                .localChapterDirectory;
            // Keep the stock witness's exact route candidate and fallback
            // in the test log even when the desired positive assertion fails.
            debugPrint(
              'C35 target=${target.id} initialFolder='
              '${initial?.split(Platform.pathSeparator).last} '
              'sourceRequests=${source.remotePageRequests}',
            );
            await captureArabicSurface(
              tester,
              boundary,
              'offline-exact-chapter',
            );
          }
          expect(
            brokenExact,
            isTrue,
            reason: 'Intact exact B must open offline',
          );
          expect(paged, findsNothing);
          expect(source.remotePageRequests, [target.id]);
        } else {
          expect(brokenExact, isFalse);
          expect(visibleChapter(), target.id);
          if (inPlace) expect(tester.state(reader), same(priorReader));
          expect(
            tester
                .widget<MangaReaderPageScrubber>(
                  find.byType(MangaReaderPageScrubber),
                )
                .index,
            1,
          );
          expect(Uri.parse(pageView().pages[1].imageUrl).toFilePath(), bPage);
          List<int>? pixel;
          for (var i = 0; i < 80; i++) {
            await diskFrame();
            final surface = tester.renderObject<RenderRepaintBoundary>(
              find.byKey(boundary),
            );
            if (surface.debugNeedsPaint) continue;
            pixel = await tester.runAsync(() async {
              final image = await surface.toImage();
              try {
                final rgba = (await image.toByteData(
                  format: ui.ImageByteFormat.rawRgba,
                ))!;
                final offset =
                    (image.height ~/ 2 * image.width + image.width ~/ 2) * 4;
                return [for (var i = 0; i < 4; i++) rgba.getUint8(offset + i)];
              } finally {
                image.dispose();
              }
            });
            if (listEquals(pixel, _color(target, 1))) break;
          }
          expect(pixel, _color(target, 1));
          if (!legacyOnly && !inPlace) {
            debugPrint(
              'C35 target=${target.id} page=2 RGBA=$pixel '
              'sourceRequests=${source.remotePageRequests}',
            );
            await captureArabicSurface(
              tester,
              boundary,
              'offline-exact-chapter',
            );
          }
          expect(source.remotePageRequests, isEmpty);
        }
        expect(saved(target), oldB);
        if (!inPlace) expect(saved(_first), oldA);
        expect(File(bPage).readAsBytesSync(), bBytes);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await waitFor(
          'Return to the same Manga Details',
          () => reader.evaluate().isEmpty && details.evaluate().isNotEmpty,
        );
        expect(tester.state(details), same(parent));
        expect(ModalRoute.of(tester.element(details)), same(parentRoute));
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        if (inPlace) {
          // A neighbouring local chapter may still be releasing its shared
          // file-validation permits. Let real IO and its fake-zone callbacks
          // finish before this test's clock is retired.
          for (var frame = 0; frame < 8; frame++) {
            await diskFrame();
          }
        }
        await tester.pump(const Duration(milliseconds: 500));
      }
    });
  }

  for (final (label, corrupt, relocate, repairBeforeArchive) in [
    (
      'paints the exact local page while the archive projection is pending',
      false,
      false,
      false,
    ),
    (
      'rejects a damaged original and can retry the repaired chapter',
      true,
      false,
      false,
    ),
    (
      'uses an authoritative relocation when its archive is ready',
      false,
      true,
      false,
    ),
    (
      'recognizes the original repaired before the pending archive returns',
      true,
      false,
      true,
    ),
  ]) {
    testWidgets('Offline reader refresh $label', (tester) async {
      tester.view.physicalSize = const Size(390, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(loadArabicSurfaceFonts);
      final root = Directory.systemTemp.createTempSync(
        'aw_offline_reader_refresh_',
      );
      addTearDown(() => root.delete(recursive: true));
      final storage = _Storage();
      final source = _Source(storage, chapters: const [_second]);
      final progress = MangaReadingRepository(storage);
      final download = (await tester.runAsync(
        () => _download(
          Directory('${root.path}/${_second.id}'),
          _second,
          source.work,
          pageCount: 4,
          sealManifest: true,
        ),
      ))!;
      final rows = [download];
      final originalPage = File('${download.destinationPath}/0002.png');
      final originalBytes = originalPage.readAsBytesSync();
      const savedPage = 1;
      await progress.save(
        const MangaReadingProgress(
          mangaId: 'offline-manga',
          chapterId: 'offline-c2',
          pageIndex: savedPage,
          pageCount: 4,
          updatedAt: 1,
          isBookmarked: true,
        ),
      );
      final pending = Completer<List<DownloadItem>>();
      int pendingBuilds = 0;
      var holdArchive = false;
      final boundary = GlobalKey();
      final router = _offlineRouter();
      addTearDown(router.dispose);
      await tester.pumpWidget(
        _offlineApp(
          router: router,
          storage: storage,
          source: source,
          downloads: rows,
          boundaryKey: boundary,
          mode: MangaReaderMode.pagedRtl,
          useProductionTheme: true,
          downloadsPending: () {
            if (!holdArchive) return null;
            pendingBuilds++;
            return pending.future;
          },
        ),
      );

      Future<void> diskFrame() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 12)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }

      Future<void> waitFor(String stage, bool Function() ready) async {
        for (var i = 0; i < 80 && !ready(); i++) {
          await diskFrame();
        }
        expect(ready(), isTrue, reason: stage);
      }

      Future<List<int>?> paintedColor() async {
        final surface = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(boundary),
        );
        if (surface.debugNeedsPaint) return null;
        return tester.runAsync(() async {
          final image = await surface.toImage();
          try {
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            final offset =
                (image.height ~/ 2 * image.width + image.width ~/ 2) * 4;
            return [
              for (var index = 0; index < 4; index++)
                bytes.getUint8(offset + index),
            ];
          } finally {
            image.dispose();
          }
        });
      }

      final details = find.byType(MangaDetailsScreen);
      final reader = find.byType(MangaReaderScreen);
      final paged = find.byType(MangaPagedReader);
      final expectedBytes = _color(_second, savedPage);
      Future<List<int>?> pageColor({int frames = 32}) async {
        List<int>? pixel;
        for (var index = 0; index < frames; index++) {
          await diskFrame();
          pixel = await paintedColor();
          if (listEquals(pixel, expectedBytes)) return pixel;
        }
        return pixel;
      }

      void expectPage(DownloadItem expectedDownload) {
        expect(paged, findsOneWidget);
        final pages = tester.widget<MangaPagedReader>(paged).pages;
        expect(
          Uri.parse(pages[savedPage].imageUrl).toFilePath(),
          '${expectedDownload.destinationPath}/0002.png',
        );
        expect(
          tester
              .widget<MangaReaderPageScrubber>(
                find.byType(MangaReaderPageScrubber),
              )
              .index,
          savedPage,
        );
      }

      try {
        final cover = find.text(source.work.title);
        await waitFor('home work', () => cover.evaluate().isNotEmpty);
        await tester.tap(cover.hitTestable().first);
        final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
        await waitFor(
          'typed Manga Details',
          () => toggle.evaluate().isNotEmpty,
        );
        await Scrollable.ensureVisible(tester.element(toggle), alignment: .25);
        await tester.pump();
        await tester.tap(toggle.hitTestable());
        final parent = tester.state(details);
        final parentRoute = ModalRoute.of(tester.element(details));
        await _openChapterRow(tester, _second, waitFor);
        await waitFor(
          'first exact local chapter',
          () => paged.evaluate().isNotEmpty,
        );
        expect(await pageColor(frames: 80), expectedBytes);
        expectPage(download);
        final readerState = tester.state(reader);
        final readerRoute = ModalRoute.of(tester.element(reader));
        expect(
          tester.widget<MangaReaderScreen>(reader).localChapterDirectory,
          download.destinationPath,
        );

        final container = ProviderScope.containerOf(
          tester.element(reader),
          listen: false,
        );
        holdArchive = true;
        unawaited(container.refresh(downloadsProvider.future));
        await waitFor('refreshed projection entered', () => pendingBuilds == 1);
        expect(container.read(downloadsProvider).isLoading, isTrue);
        expect(pending.isCompleted, isFalse);
        var expectedDownload = download;
        if (relocate) {
          expectedDownload = (await tester.runAsync(
            () => _download(
              Directory('${root.path}/relocated'),
              _second,
              source.work,
              pageCount: 4,
              sealManifest: true,
            ),
          ))!;
          pending.complete([expectedDownload]);
          await waitFor(
            'authoritative relocation is now available',
            () => !container.read(downloadsProvider).isLoading,
          );
        }
        if (corrupt) {
          // A different valid PNG fails the matching manifest's page digest.
          final different = File('${download.destinationPath}/0003.png');
          originalPage.writeAsBytesSync(different.readAsBytesSync());
        }
        final refresh = find.byTooltip('تحديث الصفحات').hitTestable();
        expect(refresh, findsOneWidget);
        await tester.tap(refresh);
        // Keep the mock projection held through the same bounded checkpoint
        // in both trees; waiting for the shimmer to settle would hide the bug.
        for (var index = 0; index < 32; index++) {
          await diskFrame();
        }
        expect(pending.isCompleted, relocate);
        expect(container.read(downloadsProvider).isLoading, !relocate);
        expect(tester.state(reader), same(readerState));
        expect(ModalRoute.of(tester.element(reader)), same(readerRoute));
        if (corrupt) {
          expect(paged, findsNothing);
          expect(source.remotePageRequests, isEmpty);
          if (repairBeforeArchive) originalPage.writeAsBytesSync(originalBytes);
          pending.complete(rows);
          if (!repairBeforeArchive) {
            final retry = find.text('إعادة المحاولة').hitTestable();
            await waitFor(
              'strict offline failure offers Retry',
              () => retry.evaluate().isNotEmpty,
            );
            expect(paged, findsNothing);
            expect(source.remotePageRequests, [_second.id]);
            originalPage.writeAsBytesSync(originalBytes);
            await tester.tap(retry);
          }
          expect(await pageColor(frames: 80), expectedBytes);
        } else {
          final pixel = await paintedColor();
          if (!relocate) {
            debugPrint(
              'C39 pendingBuilds=$pendingBuilds '
              'paged=${paged.evaluate().length} center=$pixel remote=${source.remotePageRequests}',
            );
            await captureArabicSurface(
              tester,
              boundary,
              'offline-reader-refresh',
            );
          }
          expect(
            pixel,
            expectedBytes,
            reason: 'Validated local page 2 remains available without the archive blocking it.',
          );
        }
        expectPage(expectedDownload);
        expect(originalPage.readAsBytesSync(), originalBytes);
        expect(
          source.remotePageRequests,
          corrupt && !repairBeforeArchive ? [_second.id] : isEmpty,
        );

        // Leaving does not need the archive result, and a late replacement
        // cannot re-open the old route or write a different chapter bookmark.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await waitFor(
          'back to Manga Details',
          () => reader.evaluate().isEmpty && details.evaluate().isNotEmpty,
        );
        expect(tester.state(details), same(parent));
        expect(ModalRoute.of(tester.element(details)), same(parentRoute));
        if (!pending.isCompleted) pending.complete(rows);
        for (var index = 0; index < 4; index++) {
          await diskFrame();
        }
        expect(reader, findsNothing);
        final saved = progress.get(_second.mangaId, _second.id)!;
        expect(
          (saved.pageIndex, saved.pageCount, saved.isBookmarked, saved.isRead),
          (savedPage, 4, true, false),
        );
        expect(
          source.remotePageRequests,
          corrupt && !repairBeforeArchive ? [_second.id] : isEmpty,
        );
        expect(tester.takeException(), isNull);
      } finally {
        if (!pending.isCompleted) pending.complete(rows);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 500));
      }
    });
  }

  for (final viaPicker in [false, true]) {
    testWidgets(
      viaPicker
          ? 'A picked chapter does not inherit the superseded Next lock'
          : 'Previous returns to the saved chapter while Next is still loading',
      (t) async {
        t.view.physicalSize = const Size(390, 844);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        await t.runAsync(loadArabicSurfaceFonts);
        final folder = Directory.systemTemp.createTempSync(
          'aw-reader-previous-',
        );
        addTearDown(() => folder.delete(recursive: true));
        final storage = _Storage();
        const third = MangaChapter(
          id: 'offline-c3',
          mangaId: 'offline-manga',
          name: 'الفصل ٣',
          url: 'https://example.test/chapter/3',
          number: 3,
        );
        final pending = Completer<List<MangaPage>>();
        final source = _HeldChapterSource(
          storage,
          pending.future,
          chapters: const [_first, _second, third],
        );
        final rows = (await t.runAsync(
          () async => [
            for (final chapter in [_first, third])
              await _download(
                Directory('${folder.path}/${chapter.id}'),
                chapter,
                source.work,
                pageCount: 4,
                sealManifest: true,
              ),
          ],
        ))!;
        final file = File('${rows.first.destinationPath}/0002.png');
        final original = file.readAsBytesSync();
        final progress = MangaReadingRepository(storage);
        await progress.save(
          const MangaReadingProgress(
            mangaId: 'offline-manga',
            chapterId: 'offline-c1',
            pageIndex: 1,
            pageCount: 4,
            updatedAt: 1,
            isBookmarked: true,
          ),
        );
        final boundary = GlobalKey();
        final router = _offlineRouter();
        addTearDown(router.dispose);
        await t.pumpWidget(
          _offlineApp(
            router: router,
            storage: storage,
            source: source,
            downloads: rows,
            boundaryKey: boundary,
            mode: MangaReaderMode.pagedRtl,
            useProductionTheme: true,
          ),
        );
        Future<void> diskFrame() async {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 12)),
          );
          await t.pump(const Duration(milliseconds: 16));
        }

        Future<void> waitFor(String stage, bool Function() ready) async {
          for (var n = 0; n < 80 && !ready(); n++) {
            await diskFrame();
          }
          expect(ready(), isTrue, reason: stage);
        }

        Future<List<int>?> pixel() {
          final surface = t.renderObject<RenderRepaintBoundary>(
            find.byKey(boundary),
          );
          return t.runAsync(() async {
            final image = await surface.toImage();
            try {
              final data = (await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!;
              final at =
                  (image.height ~/ 2 * image.width + image.width ~/ 2) * 4;
              return [
                for (var index = 0; index < 4; index++)
                  data.getUint8(at + index),
              ];
            } finally {
              image.dispose();
            }
          });
        }

        final details = find.byType(MangaDetailsScreen);
        final reader = find.byType(MangaReaderScreen);
        final paged = find.byType(MangaPagedReader);
        final a = find.text(_first.name).hitTestable();
        final b = find.text(_second.name).hitTestable();
        final next = find
            .byKey(const ValueKey('manga-reader-next-chapter'))
            .hitTestable();
        final previous = find
            .byKey(const ValueKey('manga-reader-previous-chapter'))
            .hitTestable();
        void expectA() {
          expect(a, findsOneWidget);
          final pages = t.widget<MangaPagedReader>(paged).pages;
          expect(Uri.parse(pages[1].imageUrl).toFilePath(), file.path);
          expect(
            t
                .widget<MangaReaderPageScrubber>(
                  find.byType(MangaReaderPageScrubber),
                )
                .index,
            1,
          );
        }

        try {
          final cover = find.text(source.work.title).hitTestable();
          await waitFor('Manga Home work', () => cover.evaluate().isNotEmpty);
          await t.tap(cover.first);
          final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
          await waitFor('Manga Details', () => toggle.evaluate().isNotEmpty);
          await Scrollable.ensureVisible(t.element(toggle), alignment: .25);
          await t.pump();
          await t.tap(toggle.hitTestable());
          final parent = t.state(details);
          final parentRoute = ModalRoute.of(t.element(details));
          await _openChapterRow(t, _first, waitFor);
          await waitFor('A opens locally', () => paged.evaluate().isNotEmpty);
          expectA();
          for (var n = 0; n < 32; n++) {
            await diskFrame();
          }
          expect(await pixel(), _color(_first, 1));
          final owner = t.state(reader);
          final route = ModalRoute.of(t.element(reader));

          await t.tap(next);
          await waitFor(
            'B is current and pending',
            () =>
                b.evaluate().isNotEmpty &&
                paged.evaluate().isEmpty &&
                source.remotePageRequests.isNotEmpty,
          );
          expect(t.widget<IconButton>(previous).onPressed, isNotNull);
          expect(t.widget<IconButton>(next).onPressed, isNotNull);
          await t.tap(next); // A repeated Next must not move to C.
          await diskFrame();
          expect(b, findsOneWidget);
          expect(paged, findsNothing);

          if (viaPicker) {
            await t.tap(find.byTooltip('الفصول').hitTestable());
            final pickA = find
                .descendant(
                  of: find.byType(MangaReaderChapterPicker),
                  matching: find.text(_first.name),
                )
                .hitTestable();
            await waitFor(
              'The real chapter picker offers A',
              () => pickA.evaluate().isNotEmpty,
            );
            await t.tap(pickA);
            await waitFor(
              'A opens from the picker before B settles',
              () =>
                  a.evaluate().isNotEmpty &&
                  paged.evaluate().isNotEmpty &&
                  next.evaluate().isNotEmpty,
            );
            expectA();
            expect(pending.isCompleted, isFalse);
            await t.tap(next);
            await waitFor(
              'A fresh Next must work after selecting A from the picker',
              () => b.evaluate().isNotEmpty && paged.evaluate().isEmpty,
            );
            expect(source.remotePageRequests, [_second.id]);
          }
          await t.tap(previous);
          for (var n = 0; n < 32; n++) {
            await diskFrame();
          }
          final painted = await pixel();
          debugPrint(
            'C51 B-pending=${!pending.isCompleted} A=${a.evaluate().length} '
            'visible=${paged.evaluate().length} center=$painted requests=${source.remotePageRequests}',
          );
          if (!viaPicker) {
            await captureArabicSurface(t, boundary, 'offline-reader-previous');
          }
          expect(pending.isCompleted, isFalse);
          expect(a, findsOneWidget, reason: 'Previous must not wait for B');
          expect(painted, _color(_first, 1));
          expectA();
          expect(t.state(reader), same(owner));
          expect(ModalRoute.of(t.element(reader)), same(route));
          final pager = t.state(paged);

          pending.completeError(
            StateError('B lost its connection after leaving it'),
          );
          for (var n = 0; n < 10; n++) {
            await diskFrame();
          }
          expect(t.state(paged), same(pager));
          expectA();
          expect(find.text('إعادة المحاولة').hitTestable(), findsNothing);
          expect(source.remotePageRequests, [_second.id]);
          expect(progress.get(_second.mangaId, _second.id), isNull);

          await t.sendKeyEvent(LogicalKeyboardKey.escape);
          await waitFor(
            'Back returns to Details',
            () => reader.evaluate().isEmpty && details.evaluate().isNotEmpty,
          );
          expect(t.state(details), same(parent));
          expect(ModalRoute.of(t.element(details)), same(parentRoute));
          final saved = progress.get(_first.mangaId, _first.id)!;
          expect(
            (
              saved.pageIndex,
              saved.pageCount,
              saved.isBookmarked,
              saved.isRead,
            ),
            (1, 4, true, false),
          );
          expect(file.readAsBytesSync(), original);
          expect(t.takeException(), isNull);
        } finally {
          if (!pending.isCompleted) pending.complete(const []);
          await t.pumpWidget(const SizedBox.shrink());
          await t.pump(const Duration(milliseconds: 500));
        }
      },
    );
  }

  for (final (label, retireRecord, corruptPages, afterSync) in [
    (
      'does not wait for the full archive after progress sync',
      false,
      false,
      true,
    ),
    ('does not wait for an explicit archive refresh', false, false, false),
    ('does not trust a retired archive row', true, false, true),
    ('does not display a corrupt retained download', false, true, true),
  ]) {
    testWidgets('Saved chapter reopening $label', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(loadArabicSurfaceFonts);
      final directory = Directory.systemTemp.createTempSync(
        'aw_offline_reopen_chapter_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final storage = _ReopenStorage();
      final source = _Source(storage, chapters: const [_second]);
      final progress = MangaReadingRepository(storage);
      final logicalId = logicalDownloadIdForMangaChapter(
        mangaId: _second.mangaId,
        chapterId: _second.id,
      );
      final download = (await tester.runAsync(
        () => _download(
          Directory('${directory.path}/saved'),
          _second,
          source.work,
          pageCount: 4,
          sealManifest: true,
          logicalId: logicalId.value,
        ),
      ))!;
      final store = InMemoryLogicalDownloadStoreV2();
      final record = LogicalDownloadRecordV2(
        schemaVersion: kLogicalDownloadSchemaVersionV2,
        mediaKind: DownloadMediaKind.mangaChapter,
        logicalId: logicalId,
        mediaId: _second.mangaId,
        unitKey: _second.id,
        variantKey: 'pages',
        generation: 1,
        taskId: download.id,
        intent: DownloadUserIntent.active,
        destinationPath: download.destinationPath,
        sourceDescriptor: const {},
        updatedAtMillis: 1,
        completedAtMillis: 1,
      );
      await store.put(record);
      await progress.save(
        const MangaReadingProgress(
          mangaId: 'offline-manga',
          chapterId: 'offline-c2',
          pageIndex: 1,
          pageCount: 4,
          updatedAt: 1,
          isBookmarked: true,
        ),
      );

      final gate = Completer<List<DownloadItem>>();
      final boundary = GlobalKey();
      final router = _offlineRouter();
      addTearDown(router.dispose);
      var holdArchive = false;
      var pendingBuilds = 0;
      await tester.pumpWidget(
        _offlineApp(
          router: router,
          storage: storage,
          source: source,
          downloads: [download],
          boundaryKey: boundary,
          mode: MangaReaderMode.pagedRtl,
          useProductionTheme: true,
          downloadsPending: () {
            if (!holdArchive) return null;
            pendingBuilds++;
            return gate.future;
          },
          downloadStore: store,
          watchAccountProgress: afterSync,
        ),
      );

      Future<void> diskFrame() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 12)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }

      Future<void> waitFor(String stage, bool Function() ready) async {
        for (var index = 0; index < 84 && !ready(); index++) {
          await diskFrame();
        }
        expect(ready(), isTrue, reason: stage);
      }

      Future<List<int>?> paintedCenter() async {
        final surface = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(boundary),
        );
        if (surface.debugNeedsPaint) return null;
        return tester.runAsync(() async {
          final image = await surface.toImage();
          try {
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            final offset =
                (image.height ~/ 2 * image.width + image.width ~/ 2) * 4;
            return [
              for (var index = 0; index < 4; index++)
                bytes.getUint8(offset + index),
            ];
          } finally {
            image.dispose();
          }
        });
      }

      final details = find.byType(MangaDetailsScreen);
      final reader = find.byType(MangaReaderScreen);
      final paged = find.byType(MangaPagedReader);
      final row = find.byKey(const ValueKey('manga-chapter-row-offline-c2'));
      final downloaded = find.byKey(
        const ValueKey('manga-chapter-filter-downloaded'),
      );
      final page = File('${download.destinationPath}/0002.png');
      final originalBytes = page.readAsBytesSync();
      final expectedBytes = _color(_second, 1);

      void expectReaderAtSavedPage() {
        expect(reader, findsOneWidget);
        expect(tester.widget<MangaReaderScreen>(reader).chapter.id, _second.id);
        expect(paged, findsOneWidget);
        expect(
          Uri.parse(tester.widget<MangaPagedReader>(paged).pages[1].imageUrl)
              .toFilePath(),
          page.path,
        );
        expect(
          tester
              .widget<MangaReaderPageScrubber>(
                find.byType(MangaReaderPageScrubber),
              )
              .index,
          1,
        );
      }

      Future<void> backToDetails({bool savedRow = true}) async {
        final back = find
            .descendant(of: reader, matching: find.byType(AppBackButton))
            .hitTestable();
        expect(back, findsOneWidget);
        await tester.tap(back);
        await waitFor(
          'actual Back returns to Details',
          () =>
              reader.evaluate().isEmpty &&
              details.evaluate().isNotEmpty &&
              (!savedRow || row.hitTestable().evaluate().isNotEmpty),
        );
      }

      try {
        final cover = find.text(source.work.title).hitTestable();
        await waitFor('home work', () => cover.evaluate().isNotEmpty);
        await tester.tap(cover.first);
        final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
        await waitFor('typed Details', () => toggle.evaluate().isNotEmpty);
        await Scrollable.ensureVisible(tester.element(toggle), alignment: .25);
        await tester.pump();
        await tester.tap(toggle.hitTestable());
        await waitFor(
          'chapter filters',
          () => downloaded.evaluate().isNotEmpty,
        );
        await Scrollable.ensureVisible(
          tester.element(downloaded),
          alignment: .25,
        );
        await tester.pump(const Duration(milliseconds: 260));
        await tester.tap(downloaded.hitTestable());
        final detailsState = tester.state(details);
        final detailsRoute = ModalRoute.of(tester.element(details));
        await _openChapterRow(tester, _second, waitFor);
        await waitFor(
          'first saved chapter open',
          () => paged.evaluate().isNotEmpty,
        );
        for (var index = 0; index < 60; index++) {
          await diskFrame();
          if (listEquals(await paintedCenter(), expectedBytes)) break;
        }
        expectReaderAtSavedPage();
        expect(await paintedCenter(), expectedBytes);
        final firstReader = tester.state(reader);

        final container = ProviderScope.containerOf(
          tester.element(reader),
          listen: false,
        );
        // Real archive build already reads this manager. Keep the fixture
        // transport inert while testing the same availability check.
        container.read(downloadManagerV2Provider);
        holdArchive = true;
        if (afterSync) {
          // Same-account progress sync uses this production dependency
          // revision, not an explicit Riverpod archive invalidation.
          container
              .read(accountDataRevisionProvider.notifier)
              .bump(progressOnly: true);
          unawaited(container.read(downloadsProvider.future));
        } else {
          unawaited(container.refresh(downloadsProvider.future));
        }
        await waitFor('pending archive build', () => pendingBuilds == 1);
        await backToDetails();
        expect(tester.state(details), same(detailsState));
        expect(ModalRoute.of(tester.element(details)), same(detailsRoute));
        expect(tester.widget<ChoiceChip>(downloaded).selected, isTrue);
        final position = Scrollable.of(tester.element(row)).position;
        final offset = position.pixels;
        final snapshot = container.read(downloadsProvider);
        expect(snapshot.isLoading, isTrue);
        expect(snapshot.isReloading, afterSync);
        expect(snapshot.isRefreshing, !afterSync);
        expect(snapshot.value, [download]);
        expect(gate.isCompleted, isFalse);
        expect(source.remotePageRequests, isEmpty);
        if (retireRecord) {
          // Previous directory still has complete, valid, matching bytes,
          // but its owning archive record has already been removed.
          await store.remove(logicalId);
          expect(page.existsSync(), isTrue);
        } else if (corruptPages) {
          // Different PNG bytes with the same chapter/manifest authority.
          page.writeAsBytesSync(
            File('${download.destinationPath}/0003.png').readAsBytesSync(),
          );
        }

        await tester.tap(row.hitTestable());
        await tester.tap(row.hitTestable(), warnIfMissed: false);
        for (var index = 0; index < 40; index++) {
          await diskFrame();
        }
        expect(gate.isCompleted, isFalse);
        expect(pendingBuilds, 1);
        expect(source.remotePageRequests, isEmpty);
        if (retireRecord || corruptPages) {
          expect(paged, findsNothing);
          expect(await paintedCenter(), isNot(expectedBytes));
          gate.complete(retireRecord ? const [] : [download]);
          final retry = find.text('إعادة المحاولة').hitTestable();
          await waitFor(
            'unavailable chapter follows existing Retry path',
            () => retry.evaluate().isNotEmpty,
          );
          expect(paged, findsNothing);
          expect(source.remotePageRequests, [_second.id]);
          expect(page.existsSync(), isTrue);
          if (corruptPages) {
            page.writeAsBytesSync(originalBytes);
            await tester.tap(retry);
            await waitFor(
              'Retry after repair opens a verified local chapter',
              () => paged.evaluate().isNotEmpty,
            );
            for (var index = 0; index < 60; index++) {
              await diskFrame();
              if (listEquals(await paintedCenter(), expectedBytes)) break;
            }
            expectReaderAtSavedPage();
            expect(await paintedCenter(), expectedBytes);
          }
        } else {
          final pixel = await paintedCenter();
          debugPrint(
            'C52 archive held: reader=${reader.evaluate().length} '
            'details=${details.evaluate().length} center=$pixel',
          );
          if (afterSync) {
            await captureArabicSurface(
              tester,
              boundary,
              'offline-reopen-saved-chapter',
            );
          }
          expect(
            pixel,
            expectedBytes,
            reason: 'Existing local page 2 opens while the archive is still pending.',
          );
          expectReaderAtSavedPage();
          expect(tester.state(reader), isNot(same(firstReader)));
        }

        await backToDetails(savedRow: !retireRecord);
        expect(tester.state(details), same(detailsState));
        expect(ModalRoute.of(tester.element(details)), same(detailsRoute));
        expect(tester.widget<ChoiceChip>(downloaded).selected, isTrue);
        if (retireRecord) {
          expect(row, findsNothing);
        } else {
          expect(Scrollable.of(tester.element(row)).position, same(position));
          expect(position.pixels, closeTo(offset, 1));
        }
        if (!gate.isCompleted) gate.complete([download]);
        for (var index = 0; index < 8; index++) {
          await diskFrame();
        }
        expect(reader, findsNothing);
        final saved = progress.get(_second.mangaId, _second.id)!;
        expect(
          (saved.pageIndex, saved.pageCount, saved.isBookmarked, saved.isRead),
          (1, 4, true, false),
        );
        expect(
          source.remotePageRequests,
          retireRecord || corruptPages ? [_second.id] : isEmpty,
        );
        final retained = await store.get(logicalId);
        expect(
          retained?.destinationPath,
          retireRecord ? isNull : download.destinationPath,
        );
        expect(tester.takeException(), isNull);
      } finally {
        if (!gate.isCompleted) gate.complete(const []);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 500));
        for (var index = 0; index < 8; index++) {
          await diskFrame();
        }
      }
    });
  }

  testWidgets(
    'Back from the unseen clamped page preserves the original chapter progress',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(loadArabicSurfaceFonts);
      final root = Directory.systemTemp.createTempSync('aw-unseen-resume-');
      addTearDown(() => root.delete(recursive: true));
      final storage = _Storage();
      final source = _Source(storage, chapters: const [_second]);
      final progress = MangaReadingRepository(storage);
      const old = MangaReadingProgress(
        mangaId: 'offline-manga',
        chapterId: 'offline-c2',
        pageIndex: 28,
        pageCount: 34,
        updatedAt: 1,
        isBookmarked: true,
      );
      await progress.save(old);
      final download = (await tester.runAsync(
        () => _download(
          Directory('${root.path}/shortened'),
          _second,
          source.work,
          pageCount: 4,
          sealManifest: true,
          lastAsGif: true,
        ),
      ))!;

      // The completed local file is real and strictly verified as usual.
      // Delay only the target's decoded first image frame, not its metadata,
      // an adjoining page, provider work, or the archive catalogue.
      final file = File('${download.destinationPath}/0004.gif');
      final url = file.uri.toString();
      final cacheKey = mangaPageImageProvider(
        MangaPage(index: 3, imageUrl: url),
      );
      final heldFrame = _HeldPageFrame();
      final imageCache = PaintingBinding.instance.imageCache;
      imageCache.putIfAbsent(cacheKey, () => heldFrame);
      addTearDown(() => imageCache.evict(cacheKey, includeLive: true));
      final writes = <(String, List<String>, bool)>[];
      final downloads = [download];
      final boundary = GlobalKey();
      final router = _offlineRouter();
      addTearDown(router.dispose);
      await tester.pumpWidget(
        _offlineApp(
          router: router,
          storage: storage,
          source: source,
          downloads: downloads,
          boundaryKey: boundary,
          mode: MangaReaderMode.pagedRtl,
          useProductionTheme: true,
          enqueueReading: (mangaId, chapters, read) async {
            writes.add((mangaId, chapters.toList(), read));
          },
        ),
      );

      Future<void> diskFrame() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 12)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }

      Future<void> waitFor(String stage, bool Function() ready) async {
        for (var index = 0; index < 90 && !ready(); index++) {
          await diskFrame();
        }
        expect(ready(), isTrue, reason: stage);
      }

      Future<List<int>?> paintedColor() {
        return tester.runAsync(() async {
          final surface = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(boundary),
          );
          final painted = await surface.toImage();
          try {
            final bytes = (await painted.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            final offset =
                (painted.height ~/ 2 * painted.width + painted.width ~/ 2) * 4;
            return [
              for (var index = 0; index < 4; index++)
                bytes.getUint8(offset + index),
            ];
          } finally {
            painted.dispose();
          }
        });
      }

      final details = find.byType(MangaDetailsScreen);
      final reader = find.byType(MangaReaderScreen);
      final row = find.byKey(const ValueKey('manga-chapter-row-offline-c2'));
      final rawPage = find.descendant(
        of: find.byWidgetPredicate(
          (widget) => widget is MangaPageImage && widget.page.imageUrl == url,
        ),
        matching: find.byType(RawImage),
      );
      final scrubber = find.byType(MangaReaderPageScrubber);
      final pageView = find.descendant(
        of: find.byType(MangaPagedReader),
        matching: find.byType(PageView),
      );
      final mode = find.byType(MangaPagedReader);
      final readIcon = find.descendant(
        of: row,
        matching: find.byIcon(Icons.check_circle_outline_rounded),
      );
      MangaReadingProgress saved() =>
          progress.get(_second.mangaId, _second.id)!;

      void expectSelectedLastArtwork(String currentUrl) {
        expect(mode, findsOneWidget);
        expect(tester.widget<MangaPagedReader>(mode).pages.length, 4);
        expect(
          tester.widget<MangaPagedReader>(mode).pages.last.imageUrl,
          currentUrl,
        );
        expect(tester.widget<PageView>(pageView).controller!.page, 3);
        expect(tester.widget<MangaReaderPageScrubber>(scrubber).index, 3);
      }

      Future<void> back() async {
        final control = find
            .descendant(of: reader, matching: find.byType(AppBackButton))
            .hitTestable();
        expect(control, findsOneWidget);
        await tester.tap(control);
        await waitFor(
          'Back restores the same visible chapter row',
          () =>
              reader.evaluate().isEmpty &&
              row.hitTestable().evaluate().isNotEmpty,
        );
        for (var index = 0; index < 12; index++) {
          await diskFrame();
        }
      }

      try {
        final work = find.text(source.work.title).hitTestable();
        await waitFor('Manga Home work card', () => work.evaluate().isNotEmpty);
        await tester.tap(work.first);
        final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
        await waitFor(
          'typed Manga Details',
          () => toggle.evaluate().isNotEmpty,
        );
        await Scrollable.ensureVisible(tester.element(toggle), alignment: .25);
        await tester.pump();
        await tester.tap(toggle.hitTestable());
        await waitFor('saved chapter row', () => row.evaluate().isNotEmpty);
        expect(tester.widget<MangaChapterRow>(row).progressLabel, '29/34');
        final parent = tester.state(details);
        final parentRoute = ModalRoute.of(tester.element(details));
        await _openChapterRow(tester, _second, waitFor);
        await waitFor(
          'exact final artwork mounted',
          () => rawPage.evaluate().length == 1,
        );
        expectSelectedLastArtwork(url);
        expect(tester.renderObject<RenderImage>(rawPage).image, isNull);
        expect(saved().toJson(), old.toJson());
        expect(writes, isEmpty);
        expect(source.remotePageRequests, isEmpty);

        await back();
        expect(tester.state(details), same(parent));
        expect(ModalRoute.of(tester.element(details)), same(parentRoute));
        debugPrint(
          'C57 Back before bitmap: ${saved().pageIndex}/${saved().pageCount} '
          'read=${saved().isRead} bookmarked=${saved().isBookmarked} '
          'badge=${tester.widget<MangaChapterRow>(row).progressLabel} '
          'outbox=$writes',
        );
        await captureArabicSurface(
          tester,
          boundary,
          'offline-unseen-clamp-back',
        );
        expect(saved().toJson(), old.toJson());
        expect(tester.widget<MangaChapterRow>(row).progressLabel, '29/34');
        expect(readIcon, findsNothing);
        expect(writes, isEmpty);

        // A retired frame is harmless even if decode completes after the
        // first pop. On a deliberate re-open, it is now real visible artwork.
        final actual = (await tester.runAsync(() async {
          final codec = await ui.instantiateImageCodec(
            await file.readAsBytes(),
          );
          try {
            return (await codec.getNextFrame()).image;
          } finally {
            codec.dispose();
          }
        }))!;
        addTearDown(actual.dispose);
        heldFrame.emit(actual);
        await diskFrame();
        expect(saved().toJson(), old.toJson());
        expect(writes, isEmpty);

        // A separate mounted stream receives the same genuine file's pixels.
        // Do not assume the previous route's retired cache listener survives.
        imageCache.evict(cacheKey, includeLive: true);
        final reopenedFrame = _HeldPageFrame();
        imageCache.putIfAbsent(cacheKey, () => reopenedFrame);
        await tester.tap(row.hitTestable());
        await waitFor(
          'reopened last page mounts before its first bitmap',
          () => rawPage.evaluate().length == 1,
        );
        expectSelectedLastArtwork(url);
        expect(tester.renderObject<RenderImage>(rawPage).image, isNull);
        reopenedFrame.emit(actual);
        await waitFor(
          'the reopened last page really has a decoded image',
          () =>
              rawPage.evaluate().length == 1 &&
              tester.renderObject<RenderImage>(rawPage).image != null,
        );
        expectSelectedLastArtwork(url);
        for (var index = 0; index < 3; index++) {
          await diskFrame();
        }
        expect(await paintedColor(), _color(_second, 3));
        await back();
        expect(
          (
            saved().pageIndex,
            saved().pageCount,
            saved().isRead,
            saved().isBookmarked,
          ),
          (3, 4, true, true),
        );
        expect(readIcon, findsOneWidget);
        expect(writes.length, 1);
        expect(writes.single.$1, _second.mangaId);
        expect(writes.single.$2, [_second.id]);
        expect(writes.single.$3, isTrue);

        // A deliberate page turn away from the not-yet-drawn resume position
        // is still a valid reading checkpoint; it must not be dropped.
        final app = ProviderScope.containerOf(
          tester.element(details),
          listen: false,
        );
        final appProgress = app.read(mangaReadingRepositoryProvider);
        await appProgress.save(old);
        imageCache.evict(cacheKey, includeLive: true);
        imageCache.putIfAbsent(cacheKey, _HeldPageFrame.new);
        await tester.tap(row.hitTestable());
        await waitFor(
          'last page loading again',
          () => rawPage.evaluate().length == 1,
        );
        expectSelectedLastArtwork(url);
        expect(tester.renderObject<RenderImage>(rawPage).image, isNull);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await waitFor(
          'a real page turn before the first bitmap',
          () =>
              scrubber.evaluate().isNotEmpty &&
              tester.widget<MangaReaderPageScrubber>(scrubber).index == 2,
        );
        await back();
        expect(
          (
            saved().pageIndex,
            saved().pageCount,
            saved().isRead,
            saved().isBookmarked,
          ),
          (2, 4, false, true),
        );
        expect(writes.length, 1);

        // The ordinary static page renderer also unlocks the clamp on its
        // real painted artwork, without the held animation stream fixture.
        final staticDownload = (await tester.runAsync(
          () => _download(
            Directory('${root.path}/static-restored'),
            _second,
            source.work,
            pageCount: 4,
            sealManifest: true,
          ),
        ))!;
        await appProgress.save(old);
        downloads[0] = staticDownload;
        await app.refresh(downloadsProvider.future);
        await tester.tap(row.hitTestable());
        final staticUrl = File('${staticDownload.destinationPath}/0004.png').uri
            .toString();
        await waitFor(
          'the local PNG page list and selected pager are loaded',
          () => mode.evaluate().isNotEmpty && scrubber.evaluate().isNotEmpty,
        );
        expectSelectedLastArtwork(staticUrl);
        List<int>? staticPixel;
        for (var index = 0; index < 70; index++) {
          await diskFrame();
          staticPixel = await paintedColor();
          if (listEquals(staticPixel, _color(_second, 3))) break;
        }
        expect(staticPixel, _color(_second, 3));
        await back();
        expect(
          (saved().pageIndex, saved().pageCount, saved().isRead),
          (3, 4, true),
        );
        expect(writes.length, 2);
        expect(source.remotePageRequests, isEmpty);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 500));
        for (var index = 0; index < 8; index++) {
          await diskFrame();
        }
      }
    },
  );
}
