import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/providers/episode_sort_provider.dart';
import 'package:animewitcher/core/providers/locale_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_comments_screen.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_desktop_hero.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_list.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_loading_row.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_information_section.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_row.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/features/manga/presentation/manga_details_screen.dart';
import 'package:animewitcher/features/manga/presentation/manga_details_controller.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_cover_provider.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:octo_image/octo_image.dart';

import '../../../support/retained_row_slide.dart';
import '../../../support/details_hero_controls.dart';

/// Answers every artwork lookup at once with nothing, so a page that asks
/// for a manga's banner leaves no batch timer behind and makes no request.
final class _NoArtwork extends ArtworkFallbackService {
  _NoArtwork() : super(Dio(), StorageService());

  @override
  Future<({String? cover, String? banner})> mangaArtwork({
    int? malId,
    String title = '',
  }) async => (cover: null, banner: null);
}

final class _MangaProvider extends AnimeWitcherProvider {
  _MangaProvider({
    this.chapterCount,
    this.chapterName = 'الفصل 12.5',
    this.packageName = 'test.manga',
    this.referenceData,
    this.detailsGate,
    this.cover = '',
    this.largeCover,
  });

  final Map<String, String>? referenceData;
  final Future<void>? detailsGate;
  final String cover;
  final String? largeCover;

  /// Serves this many chapters instead of the single 12.5.
  final int? chapterCount;
  final String chapterName;

  List<MangaChapter>? _replacementChapters;
  Future<List<MangaChapter>>? chaptersGate;
  int detailsCalls = 0;
  String description = 'Manga description';
  int chaptersCalls = 0;
  bool detailsFinished = false;
  bool chaptersStartedBeforeDetailsFinished = false;

  @override
  final String packageName;

  @override
  String get name => 'Manga Provider';

  @override
  String get mainUrl => 'https://example.test';

  @override
  String get version => '1';

  @override
  List<String> get languages => const <String>['ar'];

  @override
  Set<ProviderType> get supportedTypes => const <ProviderType>{
    ProviderType.manga,
  };

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => const <MultimediaItem>[];

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async =>
      const <String, List<MultimediaItem>>{};

  @override
  Future<MultimediaItem> getDetails(String url) =>
      throw UnsupportedError('Anime details must not be used');

  @override
  Future<List<StreamResult>> loadStreams(String url) =>
      throw UnsupportedError('Streams must not be used');

  @override
  Future<MultimediaItem> getMangaDetails(String url) async {
    detailsCalls += 1;
    await Future<void>.delayed(Duration.zero);
    if (detailsGate case final gate?) await gate;
    detailsFinished = true;
    return MultimediaItem(
      title: 'Solo Leveling',
      url: url,
      posterUrl: cover,
      fullPosterUrl: largeCover,
      description: description,
      contentType: MultimediaContentType.manga,
      provider: packageName,
      catalogType: 'مانهوا',
      syncData: referenceData,
      year: 2018,
      tags: const <String>['Action', 'Fantasy'],
    );
  }

  @override
  Future<List<MangaChapter>> getMangaChapters(String url) async {
    chaptersCalls += 1;
    chaptersStartedBeforeDetailsFinished = !detailsFinished;
    if (chaptersGate case final pending?) return pending;
    final replacement = _replacementChapters;
    if (replacement != null) return replacement;
    final count = chapterCount;
    if (count != null) {
      return <MangaChapter>[
        for (var i = 1; i <= count; i++)
          MangaChapter(
            id: '$i',
            mangaId: 'm1',
            url: 'chapter://$i',
            name: 'الفصل $i',
            number: i.toDouble(),
          ),
      ];
    }
    return <MangaChapter>[
      MangaChapter(
        id: '12.5',
        mangaId: 'm1',
        url: 'chapter://12.5',
        name: chapterName,
        number: 12.5,
      ),
    ];
  }
}

final class _MangaDetailsReaderSettingsNotifier
    extends MangaReaderSettingsNotifier {
  @override
  MangaReaderSettings build() => const MangaReaderSettings();
}

final class _MangaDetailsEmptyCoverNotifier
    extends MangaReaderCustomCoversNotifier {
  @override
  Map<String, String> build() => const <String, String>{};

  void publish(String url, String cover) =>
      state = cover.isEmpty ? const {} : {url: cover};
}

final class _MangaDetailsReadingStorage extends StorageService {
  final Map<String, String> values = <String, String>{};
  final Map<String, Object?> playerSettings = <String, Object?>{};

  int readingLookups = 0;
  Set<String> watchedProgressKeys = const {};
  int watchedProgressLookups = 0;

  @override
  String? getString(String key) {
    if (key.startsWith('manga_progress:')) readingLookups++;
    if (watchedProgressKeys.contains(key)) watchedProgressLookups++;
    return values[key];
  }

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

  @override
  Future<void> remove(String key) async {
    values.remove(key);
  }
}

final class _Manager extends ExtensionManager {
  _Manager(this.provider);
  final AnimeWitcherProvider provider;

  @override
  List<AnimeWitcherProvider> build() => <AnimeWitcherProvider>[provider];
}

final class _MembershipAccount extends AnimeWitcherAccountService {
  _MembershipAccount(StorageService storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  LibraryMembership membership = (
    category: LibraryCategory.watching,
    favorite: true,
  );
  int reads = 0;
  bool _signedIn = true;
  final _cloudRead = <String>{};

  @override
  bool get isSignedIn => _signedIn;

  @override
  bool isMangaChapterWatchedCached(String mangaId, String chapterId) =>
      _signedIn && mangaId == 'm1' && _cloudRead.contains(chapterId);

  @override
  String get accountUid => 'manga-account';

  @override
  Future<LibraryMembership?> fetchMangaLibraryMembership(
    MultimediaItem item,
  ) async {
    reads++;
    return membership;
  }

  final commentTargets = <AnimeWitcherCommentTarget>[];

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    commentTargets.add(target);
    return AnimeWitcherCommentPage(
      items: [
        AnimeWitcherComment.fromDocument(
          const FirestoreDocument(
            id: 'c',
            path: 'manga_list/m1/comments/c',
            fields: {
              'manga_id': 'm1',
              'manga_name': 'Solo Leveling',
              'comment': 'رائع',
            },
          ),
        ),
      ],
      cursor: null,
      hasMore: false,
    );
  }

  @override
  Future<int?> loadMangaUserRating(String mangaId) async => null;
}

final class _MembershipLibrary extends Library {
  @override
  LibraryState build() =>
      const LibraryEmpty(LibraryCategory.favorite, LibraryMediaKind.manga);

  @override
  bool isFavorite(String url, {String? providerId}) => false;

  @override
  LibraryCategory? itemCategory(
    String url, {
    String? providerId,
    bool manga = false,
  }) => null;

  @override
  Future<void> addItem(
    MultimediaItem item, {
    LibraryCategory? category,
    LibraryMembership? membership,
  }) async {}

  @override
  Future<void> setFavorite(
    MultimediaItem item,
    bool favorite, {
    LibraryMembership? membership,
  }) async {}
}

final class _MangaDetailsDownloadFeed extends DownloadsNotifier {
  _MangaDetailsDownloadFeed({this.pending});
  final Future<List<DownloadItem>>? pending;
  int _starts = 0;

  @override
  Future<List<DownloadItem>> build() async {
    _starts++;
    return pending ?? const [];
  }

  final removedRows = <DownloadItem>[];

  void publishRows(List<DownloadItem> rows) => state = AsyncData(rows);

  @override
  Future<void> removeDownload(DownloadItem item) async {
    removedRows.add(item);
    publishRows([
      for (final row in state.requireValue)
        if (!identical(row, item)) row,
    ]);
  }

  void publishProgress(double progress) {
    state = AsyncData([
      DownloadItem(
        task: DownloadTaskPresentation(
          taskId: 'other-download',
          url: 'https://example.test/fixture.mp4',
          filename: 'fixture.mp4',
        ),
        item: MultimediaItem(
          title: 'Other anime',
          url: 'https://example.test/other',
          posterUrl: '',
          contentType: MultimediaContentType.anime,
        ),
        timestamp: 1,
        status: TaskStatus.running,
        progress: progress,
      ),
    ]);
  }
}

final class _ChapterDownloadReadCounter {
  int statuses = 0;
  int aliasReads = 0;
}

final class _TrackedChapterDownload extends DownloadItem {
  _TrackedChapterDownload({
    required this.counter,
    required String taskId,
    String? url,
    super.chapter,
    super.destinationPath,
    DownloadMediaKind kind = DownloadMediaKind.mangaChapter,
    super.status = TaskStatus.complete,
  }) : super(
         task: DownloadTaskPresentation(
           taskId: taskId,
           url: 'https://example.test/fixture',
           filename: 'fixture',
         ),
         progress: 1,
         item: _manga,
         timestamp: 1,
         mediaKind: kind,
         trackingUrl: url,
       );

  final _ChapterDownloadReadCounter counter;
  static final _manga = MultimediaItem(
    title: 'A download fixture',
    url: 'https://example.test/manga/fixture',
    posterUrl: '',
    contentType: MultimediaContentType.manga,
  );

  @override
  TaskStatus get status {
    counter.statuses++;
    return super.status;
  }

  @override
  String get trackingUrl {
    counter.aliasReads++;
    return super.trackingUrl;
  }
}

Widget _app(
  AnimeWitcherProvider provider, {
  MangaReadingRepository? progressRepository,
  _MembershipAccount? account,
  _MangaDetailsReadingStorage? readingStorage,
  _MangaDetailsDownloadFeed? downloadFeed,
  ValueChanged<MangaChapter>? onOpenChapter,
  Locale? locale = const Locale('ar'),
  double? textScale,
  ValueNotifier<int>? rebuild,
  _MangaDetailsEmptyCoverNotifier? covers,
  GoRouter Function(Widget Function())? fixtureRouter,
}) {
  final item = MultimediaItem(
    title: 'Solo Leveling',
    url: 'https://animewitcher.com/manga/m1',
    posterUrl: '',
    contentType: MultimediaContentType.manga,
    provider: provider.packageName,
    syncData: const <String, String>{'mangaId': 'm1', 'awScore': '9.2'},
  );
  Widget screen() =>
      MangaDetailsScreen(onOpenChapter: onOpenChapter, item: item);
  return ProviderScope(
    overrides: [
      extensionManagerProvider.overrideWith(() => _Manager(provider)),
      if (account != null) ...[
        animeWitcherAccountServiceProvider.overrideWithValue(account),
        libraryProvider.overrideWith(_MembershipLibrary.new),
      ],
      artworkFallbackServiceProvider.overrideWithValue(_NoArtwork()),
      storageServiceProvider.overrideWithValue(
        readingStorage ?? _MangaDetailsReadingStorage(),
      ),
      if (downloadFeed != null)
        downloadsProvider.overrideWith(() => downloadFeed),
      mangaReaderSettingsProvider.overrideWith(
        _MangaDetailsReaderSettingsNotifier.new,
      ),
      mangaReaderCustomCoversProvider.overrideWith(
        () => covers ?? _MangaDetailsEmptyCoverNotifier(),
      ),
      if (readingStorage == null || progressRepository != null)
        mangaReadingRepositoryProvider.overrideWithValue(
          progressRepository ??
              MangaReadingRepository(_MangaDetailsReadingStorage()),
        ),
    ],
    child: fixtureRouter != null
        ? MaterialApp.router(
            routerConfig: fixtureRouter(screen),
            locale: locale,
            localeListResolutionCallback: resolveAppLocale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          )
        : MaterialApp(
            locale: locale,
            builder: textScale == null
                ? null
                : (context, child) => MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(textScaler: TextScaler.linear(textScale)),
                    child: child!,
                  ),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: [
              ...AppLocalizations.supportedLocales,
              // The app ships Arabic only; let this fixture exercise an Arabic
              // region change without pretending an English delegate exists.
              if (locale?.countryCode != null) locale!,
            ],
            home: rebuild == null
                ? screen()
                : ValueListenableBuilder<int>(
                    valueListenable: rebuild,
                    builder: (_, _, _) => screen(),
                  ),
          ),
  );
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  String reason = 'expected widget state did not arrive',
}) async {
  for (var i = 0; i < 100; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (condition()) {
      await tester.pump();
      return;
    }
  }
  fail(reason);
}

/// A phone-sized window, which draws the page's compact header.
void _usePhoneWindow(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

final class _ChapterRouteObserver extends NavigatorObserver {
  static const readerRoute = 'manga-reader-fixture';
  final opens = <MangaReaderRouteExtra>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route.settings.name == readerRoute) {
      opens.add(route.settings.arguments! as MangaReaderRouteExtra);
    }
  }
}

final class _CoveringPage extends StatelessWidget {
  const _CoveringPage();

  static const label = 'وجهة أخرى تغطي صفحة المانغا';

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: Text(label)));
}

void main() {
  const toggleKey = ValueKey<String>('manga-chapters-toggle');
  const searchKey = ValueKey<String>('manga-chapter-search');
  const fieldKey = ValueKey<String>('manga-chapter-go-to');

  for (final (label, size) in [
    ('phone', const Size(428, 926)),
    ('desktop', const Size(1280, 900)),
  ]) {
    testWidgets('pending $label chapter search keeps focus and query on load', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final response = Completer<List<MangaChapter>>();
      final source = _MangaProvider()..chaptersGate = response.future;
      final skeleton = find.byType(MangaChapterLoadingRow);
      final launcher = find.byKey(searchKey);
      final field = find.byKey(fieldKey);
      final controls = find.byKey(toggleKey);
      final unread = find.byKey(const ValueKey('manga-chapter-filter-unread'));
      final sort = find.byKey(const ValueKey('manga-chapter-sort-toggle'));

      await tester.pumpWidget(_app(source));
      await _pumpUntil(tester, () => source.detailsFinished);
      await tester.ensureVisible(controls);
      await tester.pumpAndSettle();
      expect(source.chaptersCalls, 0);
      expect(skeleton, findsNothing);

      await tester.tap(controls.hitTestable());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      await Scrollable.ensureVisible(tester.element(launcher), alignment: .2);
      await tester.pump();
      expect(source.chaptersCalls, 1);
      expect(skeleton, findsWidgets);
      expect(find.byType(MangaChapterRow), findsNothing);
      final loadingLabel = AppLocalizations.of(tester.element(launcher))!
          .loading;
      expect(find.bySemanticsLabel(loadingLabel), findsOneWidget);
      expect(tester.getSize(launcher), const Size.square(44));
      expect(field, findsNothing);
      expect(sort.hitTestable(), findsOneWidget);
      expect(
        find
            .byKey(const ValueKey('manga-chapter-filter-downloaded'))
            .hitTestable(),
        findsOneWidget,
      );
      await tester.tap(unread.hitTestable());
      await tester.pump();
      final retainedLauncher = tester.element(launcher);
      await tester.tap(launcher.hitTestable());
      await tester.pump();
      expect(field.hitTestable(), findsOneWidget);
      expect(tester.getSize(launcher).width, greaterThan(44));
      await tester.enterText(field, '١٢');
      await tester.pump();

      final editing = tester.widget<TextField>(field);
      expect(editing.focusNode!.hasFocus, isTrue);
      final shimmer = find.descendant(
        of: skeleton,
        matching: find.byType(ShimmerSweep),
      );
      await tester.pump(const Duration(seconds: 4));
      expect(shimmer, findsWidgets, reason: 'Still showing pending chapters');
      expect(skeleton, findsWidgets, reason: 'Still waiting for the catalogue');

      MangaChapter chapter(int n) => MangaChapter(
        id: '$n',
        mangaId: 'm1',
        url: 'chapter://$n',
        name: 'الفصل $n',
        number: n.toDouble(),
      );
      response.complete([chapter(12), chapter(13)]);
      await _pumpUntil(tester, () => skeleton.evaluate().isEmpty);
      expect(tester.element(launcher), same(retainedLauncher));
      final loaded = tester.widget<TextField>(field);
      expect(loaded.focusNode, same(editing.focusNode));
      expect(loaded.focusNode!.hasFocus, isTrue);
      expect(loaded.controller!.text, '١٢');
      expect(tester.widget<ChoiceChip>(unread).selected, isTrue);
      expect(
        find.byKey(const ValueKey('manga-chapter-row-12')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('manga-chapter-row-13')), findsNothing);
      expect(find.bySemanticsLabel(loadingLabel), findsNothing);

      // Close and reopen without re-fetching or flashing a loading surface.
      await tester.ensureVisible(controls);
      await tester.pumpAndSettle();
      await tester.tap(controls.hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(controls.hitTestable());
      await tester.pump();
      expect(skeleton, findsNothing);
      await tester.pumpAndSettle();
      expect(source.chaptersCalls, 1);
      expect(
        find.byKey(const ValueKey('manga-chapter-row-12')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('manga-chapter-row-13')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'chapter loading gives way to retry, then the actual empty state',
    (tester) async {
      _usePhoneWindow(tester);
      final failed = Completer<List<MangaChapter>>();
      final source = _MangaProvider()..chaptersGate = failed.future;
      final toggle = find.byKey(toggleKey);
      final skeleton = find.byType(MangaChapterLoadingRow);

      await tester.pumpWidget(_app(source));
      await _pumpUntil(tester, () => source.detailsFinished);
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle.hitTestable());
      await _pumpUntil(tester, () => skeleton.evaluate().isNotEmpty);
      failed.completeError(StateError('chapter service is offline'));
      await tester.pumpAndSettle();
      expect(skeleton, findsNothing);

      final l10n = AppLocalizations.of(tester.element(toggle))!;
      final retry = find.text(l10n.retry);
      final empty = find.text(l10n.mangaNoChapters);
      expect(retry, findsOneWidget);
      expect(empty, findsNothing);
      final response = Completer<List<MangaChapter>>();
      source.chaptersGate = response.future;
      await tester.ensureVisible(retry);
      await tester.tap(retry.hitTestable());
      await _pumpUntil(tester, () => skeleton.evaluate().isNotEmpty);
      response.complete(const []);
      await tester.pumpAndSettle();
      expect(empty, findsOneWidget);
      expect(retry, findsNothing);
      expect(skeleton, findsNothing);
      expect(source.chaptersCalls, 2);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'C518 the real manga hero opens its valid cover when the full-size field is blank',
    (tester) async {
      _usePhoneWindow(tester);
      const cover = 'https://fixture.invalid/manga-thumbnail-only.png';
      final source = _MangaProvider(cover: cover, largeCover: ' ');
      await tester.pumpWidget(_app(source));
      await _pumpUntil(tester, () => source.detailsFinished);
      await tester.pump(const Duration(milliseconds: 220));
      final poster = find.byKey(const ValueKey<String>('details-hero-poster'));
      expect(poster.hitTestable(), findsOneWidget);
      await tester.tap(poster.hitTestable());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      final viewer = find.byType(InteractiveViewer);
      expect(viewer, findsOneWidget);
      final leaf = find.descendant(
        of: viewer,
        matching: find.byType(OctoImage),
      );
      expect(
        leaf,
        findsOneWidget,
        reason: 'blank full field opens exactly the valid cover',
      );
      final image = tester.widget<OctoImage>(leaf);
      expect(
        image.image,
        isA<CachedNetworkImageProvider>(),
        reason: 'viewer retains full-source key',
      );
      final provider = image.image as CachedNetworkImageProvider;
      expect(provider.url, cover);
      expect(provider, const CachedNetworkImageProvider(cover));
      expect(provider.cacheManager, isNull);
      expect(provider.cacheKey, isNull);
      expect(provider.headers, isNull);
      expect(
        provider is QueuedPosterImageProvider,
        !kIsWeb && defaultTargetPlatform != TargetPlatform.windows,
      );
      if (provider is QueuedPosterImageProvider) {
        expect(provider.reportProgress, isTrue);
      }
      expect(image.fit, BoxFit.contain);
      expect(image.filterQuality, FilterQuality.high);
      expect(image.gaplessPlayback, isFalse);
      await tester.tap(find.byTooltip('إغلاق الصورة').hitTestable());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
      expect(viewer, findsNothing);
      expect(poster.hitTestable(), findsOneWidget);
    },
  );

  Future<
    ({
      Completer<List<DownloadItem>> downloads,
      GlobalKey<NavigatorState> nav,
      GoRouter router,
      _ChapterRouteObserver observer,
      Finder chapterRow,
    })
  >
  mountReaderHandoff(WidgetTester tester) async {
    _usePhoneWindow(tester);
    final downloads = Completer<List<DownloadItem>>();
    final nav = GlobalKey<NavigatorState>();
    final observer = _ChapterRouteObserver();
    final source = _MangaProvider(chapterCount: 2);
    final progress = MangaReadingRepository(_MangaDetailsReadingStorage());
    await progress.save(
      const MangaReadingProgress(
        mangaId: 'm1',
        chapterId: '1',
        pageIndex: 2,
        pageCount: 20,
        updatedAt: 1,
      ),
    );
    late GoRouter router;
    await tester.pumpWidget(
      _app(
        source,
        account: _MembershipAccount(_MangaDetailsReadingStorage()),
        progressRepository: progress,
        downloadFeed: _MangaDetailsDownloadFeed(pending: downloads.future),
        fixtureRouter: (screen) {
          router = GoRouter(
            navigatorKey: nav,
            observers: [observer],
            routes: [
              GoRoute(path: '/', builder: (_, _) => screen()),
              GoRoute(path: '/away', builder: (_, _) => const _CoveringPage()),
              GoRoute(
                path: '/manga-reader',
                pageBuilder: (_, state) => MaterialPage<void>(
                  key: state.pageKey,
                  name: _ChapterRouteObserver.readerRoute,
                  arguments: state.extra as MangaReaderRouteExtra,
                  child: const Scaffold(
                    body: Center(child: Text('صفحة القارئ')),
                  ),
                ),
              ),
            ],
          );
          addTearDown(router.dispose);
          return router;
        },
      ),
    );
    await _pumpUntil(tester, () => source.detailsFinished);
    final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
    await Scrollable.ensureVisible(tester.element(toggle), alignment: .25);
    await tester.pump();
    await tester.tap(toggle.hitTestable());
    final row = find.byKey(const ValueKey('manga-chapter-row-1'));
    await _pumpUntil(tester, () => row.evaluate().isNotEmpty);
    await Scrollable.ensureVisible(tester.element(row), alignment: .25);
    await tester.pump(const Duration(milliseconds: 280));
    expect(find.byKey(const ValueKey('manga-read-pill')), findsNothing);
    expect(row.hitTestable(), findsOneWidget);
    expect(tester.widget<MangaChapterRow>(row).progressLabel, '3/20');
    return (
      downloads: downloads,
      nav: nav,
      router: router,
      observer: observer,
      chapterRow: row,
    );
  }

  testWidgets('C466 tapping a saved chapter twice starts one reader route', (
    tester,
  ) async {
    final handoff = await mountReaderHandoff(tester);
    await tester.tap(handoff.chapterRow.hitTestable());
    await tester.tap(handoff.chapterRow.hitTestable());
    handoff.downloads.complete([]);
    await tester.pumpAndSettle();
    expect(handoff.observer.opens.map((r) => r.chapter.id), ['1']);
    expect(find.text('صفحة القارئ').hitTestable(), findsOneWidget);
  });

  testWidgets('C467 a late manga open cannot cover another screen', (
    tester,
  ) async {
    final handoff = await mountReaderHandoff(tester);
    await tester.tap(handoff.chapterRow.hitTestable());
    unawaited(
      handoff.nav.currentState!.push<void>(
        MaterialPageRoute<void>(builder: (_) => const _CoveringPage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(_CoveringPage.label).hitTestable(), findsOneWidget);
    handoff.downloads.complete([]);
    await tester.pumpAndSettle();
    expect(handoff.observer.opens, isEmpty);
    expect(find.text(_CoveringPage.label).hitTestable(), findsOneWidget);
  });

  testWidgets(
    'C468 returning to manga details after an interrupted open restores the action',
    (tester) async {
      final handoff = await mountReaderHandoff(tester);
      await tester.tap(handoff.chapterRow.hitTestable());
      unawaited(
        handoff.nav.currentState!.push<void>(
          MaterialPageRoute<void>(builder: (_) => const _CoveringPage()),
        ),
      );
      await tester.pumpAndSettle();
      handoff.downloads.complete([]);
      await tester.pumpAndSettle();
      handoff.nav.currentState!.pop();
      await tester.pumpAndSettle();
      expect(handoff.chapterRow.hitTestable(), findsOneWidget);
      await tester.tap(handoff.chapterRow.hitTestable());
      await tester.pumpAndSettle();
      expect(handoff.observer.opens.map((r) => r.chapter.id), ['1']);
    },
  );

  testWidgets(
    'C469 an available downloaded chapter retains its local destination and ordered catalogue',
    (tester) async {
      final handoff = await mountReaderHandoff(tester);
      await tester.tap(handoff.chapterRow.hitTestable());
      handoff.downloads.complete([
        _TrackedChapterDownload(
          counter: _ChapterDownloadReadCounter(),
          taskId: 'manga-launch-local',
          url: 'chapter://1',
          destinationPath: '/fixture/only/chapter-1',
        ),
      ]);
      await tester.pumpAndSettle();
      final opened = handoff.observer.opens.single;
      expect(opened.chapter.id, '1');
      expect(opened.localChapterDirectory, '/fixture/only/chapter-1');
      expect(opened.chapters.map((chapter) => chapter.id), ['1', '2']);
    },
  );

  testWidgets(
    'C470 a replaced manga route cannot launch its old queued chapter',
    (tester) async {
      final handoff = await mountReaderHandoff(tester);
      await tester.tap(handoff.chapterRow.hitTestable());
      handoff.router.go('/away');
      await tester.pumpAndSettle();
      handoff.downloads.complete([]);
      await tester.pumpAndSettle();
      expect(handoff.observer.opens, isEmpty);
      expect(find.text(_CoveringPage.label).hitTestable(), findsOneWidget);
    },
  );

  Future<Finder> mountSavedChapter(
    WidgetTester t, {
    required String chapterName,
    required double scale,
    required ValueChanged<MangaChapter> onOpen,
  }) async {
    t.view.physicalSize = const Size(320, 920);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final repository = MangaReadingRepository(_MangaDetailsReadingStorage());
    await repository.save(
      const MangaReadingProgress(
        mangaId: 'm1',
        chapterId: '12.5',
        pageIndex: 2,
        pageCount: 20,
        updatedAt: 1,
      ),
    );
    final source = _MangaProvider(chapterName: chapterName);
    await t.pumpWidget(
      _app(
        source,
        progressRepository: repository,
        textScale: scale,
        onOpenChapter: onOpen,
      ),
    );
    await _pumpUntil(t, () => source.detailsFinished);
    final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
    await Scrollable.ensureVisible(t.element(toggle), alignment: .25);
    await t.pump();
    await t.tap(toggle.hitTestable());
    final row = find.byKey(const ValueKey('manga-chapter-row-12.5'));
    await _pumpUntil(t, () => row.evaluate().isNotEmpty);
    await Scrollable.ensureVisible(t.element(row), alignment: .15);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('manga-read-pill')), findsNothing);
    expect(find.text('تابع · $chapterName'), findsNothing);
    return row;
  }

  testWidgets('C457 a long saved chapter fits a narrow details page', (
    t,
  ) async {
    const name =
        'الفصل الثاني عشر والنصف: عندما نعود إلى رحلة الأصدقاء بعد زمن طويل';
    final row = await mountSavedChapter(
      t,
      chapterName: name,
      scale: 1,
      onOpen: (_) {},
    );
    expect(t.takeException(), isNull);
    final label = find.descendant(of: row, matching: find.byType(Text));
    expect(row.hitTestable(), findsOneWidget);
    expect(t.getRect(row).contains(t.getCenter(label)), isTrue);
    expect(t.getRect(label).width, lessThan(t.getRect(row).width));
  });

  testWidgets(
    'C458 200% Arabic manga row stays tappable with the original chapter identity',
    (t) async {
      const name =
          'الفصل الثاني عشر والنصف: عندما نعود إلى رحلة الأصدقاء بعد زمن طويل';
      MangaChapter? opened;
      final row = await mountSavedChapter(
        t,
        chapterName: name,
        scale: 2,
        onOpen: (chapter) => opened = chapter,
      );
      expect(t.takeException(), isNull);
      await t.tap(row.hitTestable());
      await t.pumpAndSettle();
      expect(opened?.id, '12.5');
      expect(opened?.name, name);
    },
  );

  testWidgets(
    'C459 saved progress stays in its chapter row directly below the filters',
    (t) async {
      final row = await mountSavedChapter(
        t,
        chapterName: 'الفصل 12.5',
        scale: 1,
        onOpen: (_) {},
      );
      expect(t.widget<MangaChapterRow>(row).progressLabel, '3/20');
      final filters = find.byKey(
        const ValueKey('manga-chapter-filter-downloaded'),
      );
      final gap = t.getTopLeft(row).dy - t.getBottomLeft(filters).dy;
      expect(gap, closeTo(8, .01));
      expect(t.takeException(), isNull);
    },
  );
  for (final phone in [true, false]) {
    testWidgets(
      'Manga Details isolates its hero from download updates (phone=$phone)',
      (tester) async {
        if (phone) {
          _usePhoneWindow(tester);
        } else {
          tester.view.physicalSize = const Size(1280, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
        }
        final source = _MangaProvider(chapterCount: 1600);
        final downloads = _MangaDetailsDownloadFeed();
        final opened = <String>[];
        await tester.pumpWidget(
          _app(
            source,
            downloadFeed: downloads,
            onOpenChapter: (chapter) => opened.add(chapter.id),
          ),
        );
        await _pumpUntil(tester, () => source.detailsFinished);
        await tester.pumpAndSettle();

        final heroFinder = find.byType(DetailsDesktopHero);
        final chapterListFinder = find.byType(MangaChapterList);
        final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
        final genre = find.byKey(const ValueKey('manga-genre-Action'));
        DetailsDesktopHero hero() => tester.widget(heroFinder);
        MangaChapterList list() => tester.widget(chapterListFinder);

        final coldStarts = downloads._starts;
        // Another part of the app can start a download independently. The
        // closed Details route still must not start watching those updates.
        final scope = ProviderScope.containerOf(tester.element(heroFinder));
        await scope.read(downloadsProvider.future);
        await tester.pumpAndSettle();
        const ticks = 6;

        Future<({int hero, int story, int actions, int lists})> burst({
          required bool chaptersVisible,
        }) async {
          var heroChanges = 0;
          var storyChanges = 0;
          var actionChanges = 0;
          var listChanges = 0;
          for (var tick = 1; tick <= ticks; tick++) {
            final before = hero();
            final beforeList = chaptersVisible ? list() : null;
            downloads.publishProgress(tick / (ticks + 1));
            await tester.pump(const Duration(milliseconds: 100));
            final after = hero();
            if (!identical(before, after)) heroChanges++;
            if (!identical(before.story, after.story)) storyChanges++;
            if (!identical(before.heroActions, after.heroActions)) {
              actionChanges++;
            }
            if (chaptersVisible && !identical(beforeList, list())) {
              listChanges++;
            }
          }
          return (
            hero: heroChanges,
            story: storyChanges,
            actions: actionChanges,
            lists: listChanges,
          );
        }

        final collapsed = await burst(chaptersVisible: false);
        expect(chapterListFinder, findsNothing);
        expect(source.chaptersCalls, 0);
        expect(genre, findsOneWidget);

        Future<void> toggleList() async {
          await Scrollable.ensureVisible(tester.element(toggle), alignment: .2);
          await tester.pumpAndSettle();
          await tester.tap(toggle.hitTestable());
          await tester.pumpAndSettle();
        }

        await toggleList();
        expect(chapterListFinder, findsOneWidget);
        final downloaded = find.byKey(
          const ValueKey('manga-chapter-filter-downloaded'),
        );
        await Scrollable.ensureVisible(
          tester.element(downloaded),
          alignment: .2,
        );
        await tester.pumpAndSettle();
        final scroll = Scrollable.of(tester.element(downloaded)).position;
        final beforeUpdates = scroll.pixels;
        final expanded = await burst(chaptersVisible: true);
        expect(scroll.pixels, beforeUpdates);

        await tester.tap(downloaded.hitTestable());
        await tester.pumpAndSettle();
        Finder row(String id) =>
            find.byKey(ValueKey<String>('manga-chapter-row-$id'));
        expect(row('3'), findsNothing);
        final completion = _TrackedChapterDownload(
          counter: _ChapterDownloadReadCounter(),
          taskId: 'route-local-chapter',
          url: ' chapter://3 ',
        );
        final heroAtCompletion = hero();
        downloads.publishRows([completion]);
        await tester.pumpAndSettle();
        final completionKeptHero = identical(heroAtCompletion, hero());
        expect(row('3'), findsOneWidget);
        await Scrollable.ensureVisible(tester.element(row('3')), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(row('3').hitTestable());
        await tester.pumpAndSettle();
        expect(opened, ['3']);

        await toggleList();
        expect(chapterListFinder, findsNothing);
        final closedAgain = await burst(chaptersVisible: false);
        downloads.publishRows([completion]);
        await tester.pumpAndSettle();
        await toggleList();
        await Scrollable.ensureVisible(
          tester.element(downloaded),
          alignment: .2,
        );
        await tester.pumpAndSettle();
        await tester.tap(downloaded.hitTestable());
        await tester.pumpAndSettle();
        expect(row('3'), findsOneWidget);
        expect(source.detailsCalls, 1);
        expect(source.chaptersCalls, 1);

        expect(coldStarts, 0);
        expect(collapsed, (hero: 0, story: 0, actions: 0, lists: 0));
        expect(expanded.hero, 0);
        expect(expanded.story, 0);
        expect(expanded.actions, 0);
        expect(closedAgain, (hero: 0, story: 0, actions: 0, lists: 0));
        expect(completionKeptHero, isTrue);
      },
    );
  }

  for (final phone in [true, false]) {
    testWidgets(
      'Manga Details does not rescan download history for each chapter '
      '(phone=$phone)',
      (tester) async {
        if (phone) {
          _usePhoneWindow(tester);
        } else {
          tester.view.physicalSize = const Size(1280, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
        }
        const chapterCount = 1600;
        const ticks = 8;
        final source = _MangaProvider(chapterCount: chapterCount)
          .._replacementChapters = List<MangaChapter>.generate(
            chapterCount,
            (i) => MangaChapter(
              id: '${i + 1}',
              mangaId: 'm1',
              url: 'chapter://${i + 1}',
              name: 'الفصل ${i + 1}',
              number: (i == 1 ? 1 : i + 1).toDouble(),
            ),
            growable: false,
          );
        final feed = _MangaDetailsDownloadFeed();
        final counter = _ChapterDownloadReadCounter();
        final opened = <String>[];
        await tester.pumpWidget(
          _app(
            source,
            downloadFeed: feed,
            onOpenChapter: (chapter) => opened.add(chapter.id),
          ),
        );
        await _pumpUntil(tester, () => source.detailsFinished);
        final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
        await Scrollable.ensureVisible(tester.element(toggle), alignment: .25);
        await tester.pump();
        await tester.tap(toggle.hitTestable());
        final downloaded = find.byKey(
          const ValueKey('manga-chapter-filter-downloaded'),
        );
        await _pumpUntil(tester, () => downloaded.evaluate().isNotEmpty);
        await Scrollable.ensureVisible(
          tester.element(downloaded),
          alignment: .15,
        );
        await tester.pump(const Duration(milliseconds: 260));
        final standingRows =
            List<DownloadItem>.generate(
              192,
              (i) => _TrackedChapterDownload(
                counter: counter,
                taskId: 'unrelated-$i',
                url: 'chapter://other/$i',
              ),
            )..addAll([
              _TrackedChapterDownload(
                counter: counter,
                taskId: 'first',
                url: ' chapter://1 ',
              ),
              _TrackedChapterDownload(
                counter: counter,
                taskId: 'second',
                chapter: const MangaChapter(
                  id: ' 2 ',
                  mangaId: ' m1 ',
                  url: 'chapter://rotated',
                  name: 'Alternate URL',
                ),
              ),
              _TrackedChapterDownload(
                counter: counter,
                taskId: 'video-collision',
                kind: DownloadMediaKind.videoEpisode,
                url: 'chapter://3',
              ),
              _TrackedChapterDownload(
                counter: counter,
                taskId: 'failed',
                status: TaskStatus.failed,
                url: 'chapter://4',
              ),
            ]);
        feed.publishRows(standingRows);
        await tester.pump();
        await tester.tap(downloaded.hitTestable());
        await tester.pump(const Duration(milliseconds: 300));

        Finder row(int n) =>
            find.byKey(ValueKey<String>('manga-chapter-row-$n'));
        expect(row(1), findsOneWidget);
        expect(row(2), findsOneWidget);
        expect(row(3), findsNothing);
        expect(row(4), findsNothing);
        final firstOffset = Scrollable.of(tester.element(downloaded))
            .position
            .pixels;

        var copiedReferences = 0;
        final originalDebugPrint = debugPrint;
        debugPrint = (message, {wrapWidth}) {
          const prefix = 'DETAILS0244_PROJECTED=';
          if (message != null && message.startsWith(prefix)) {
            copiedReferences += int.parse(message.substring(prefix.length));
          }
        };
        try {
          counter.statuses = 0;
          counter.aliasReads = 0;
          for (var tick = 0; tick < ticks; tick++) {
            feed.publishRows([
              ...standingRows,
              _TrackedChapterDownload(
                counter: counter,
                taskId: 'tick-$tick',
                kind: DownloadMediaKind.videoEpisode,
                status: TaskStatus.running,
                url: 'episode://unrelated',
              ),
            ]);
            await tester.pump(const Duration(milliseconds: 90));
          }
        } finally {
          debugPrint = originalDebugPrint;
        }
        if (const bool.fromEnvironment('AW_CYCLE0244_INSTRUMENTED')) {
          const stock = bool.fromEnvironment('AW_CYCLE0244_STOCK');
          debugPrint(
            'DETAILS0244 video ticks copied references=$copiedReferences',
          );
          expect(copiedReferences, stock ? ticks * 195 : 0);
        }
        // These transport ticks change only the unrelated video row. The
        // installed Manga aliases should not have to be read or parsed again.
        expect(counter.aliasReads, 0);
        expect(counter.statuses, lessThan(1900));
        expect(
          Scrollable.of(tester.element(downloaded)).position.pixels,
          firstOffset,
        );
        expect(row(1), findsOneWidget);
        expect(row(2), findsOneWidget);
        expect(row(3), findsNothing);
        expect(source.chaptersCalls, 1);

        final launcher = find.byKey(const ValueKey('manga-chapter-search'));
        await tester.tap(launcher.hitTestable());
        await tester.pumpAndSettle();
        final search = find.byKey(const ValueKey('manga-chapter-go-to'));
        await tester.enterText(search, '١');
        await tester.pump(const Duration(milliseconds: 300));
        expect(row(1), findsOneWidget);
        expect(row(2), findsOneWidget);
        await tester.enterText(search, '٢');
        await tester.pump(const Duration(milliseconds: 300));
        expect(row(1), findsNothing);
        expect(row(2), findsNothing);
        expect(
          find.byKey(const ValueKey('manga-chapter-filter-empty')),
          findsOneWidget,
        );
        await tester.enterText(search, '');
        await tester.testTextInput.receiveAction(TextInputAction.go);
        await tester.pump(const Duration(milliseconds: 300));
        await Scrollable.ensureVisible(tester.element(row(1)), alignment: .4);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(row(1).hitTestable());
        await tester.pump();
        expect(opened, ['1']);

        final freshAlias = _TrackedChapterDownload(
          counter: counter,
          taskId: 'fresh-choice',
          chapter: const MangaChapter(
            id: '1',
            mangaId: 'm1',
            url: 'chapter://new-source/1',
            name: 'الفصل 1',
          ),
          destinationPath: '/offline/fixture/fresh-choice',
        );
        feed.publishRows([...standingRows, freshAlias]);
        await tester.pump(const Duration(milliseconds: 200));

        Future<void> removeFirstChapter() async {
          final chip = find.descendant(
            of: row(1),
            matching: find.byTooltip('حذف التنزيل'),
          );
          await Scrollable.ensureVisible(tester.element(chip), alignment: .35);
          await tester.pump();
          await tester.tap(chip.hitTestable());
          await tester.pumpAndSettle();
          final confirm = find.widgetWithText(FilledButton, 'حذف');
          expect(confirm, findsOneWidget);
          await tester.tap(confirm);
          await tester.pumpAndSettle();
        }

        // A later exact-identity match cannot beat the first URL alias.
        final first = standingRows.firstWhere((entry) => entry.id == 'first');
        await removeFirstChapter();
        expect(feed.removedRows, [first]);
        expect(row(1), findsOneWidget);

        // Replacing the same logical row with a new local destination must
        // update the action target, even when every visible label is the same.
        final replacement = _TrackedChapterDownload(
          counter: counter,
          taskId: freshAlias.id,
          chapter: freshAlias.chapter,
          destinationPath: '/offline/fixture/replacement',
        );
        feed.publishRows([
          for (final entry in standingRows)
            if (!identical(entry, first)) entry,
          replacement,
        ]);
        await tester.pump(const Duration(milliseconds: 200));
        await removeFirstChapter();
        expect(feed.removedRows, [first, replacement]);
        expect(
          feed.removedRows.last.destinationPath,
          '/offline/fixture/replacement',
        );
        expect(row(1), findsNothing);
        expect(row(2), findsOneWidget);
      },
    );
  }

  for (final phone in [true, false]) {
    testWidgets(
      'Manga Details searches chapters with direction and live filters '
      '(phone=$phone)',
      (tester) async {
        if (phone) {
          _usePhoneWindow(tester);
        } else {
          tester.view.physicalSize = const Size(1280, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
        }
        MangaChapter chapter(int n) => MangaChapter(
          id: '$n',
          mangaId: 'm1',
          url: 'chapter://$n',
          name: 'الفصل $n',
          number: n.toDouble(),
        );
        final source = _MangaProvider()
          .._replacementChapters = [
            chapter(1600),
            const MangaChapter(
              id: 'bonus-duplicate',
              mangaId: 'm1',
              url: 'chapter://bonus-duplicate',
              name: 'Duplicate 1600',
              number: 1600,
            ),
            if (!phone)
              const MangaChapter(
                id: 'bonus-unnumbered',
                mangaId: 'm1',
                url: 'chapter://bonus-unnumbered',
                name: 'Bonus ١٦٠٠',
              ),
            for (var n = 1599; n > 0; n--) chapter(n),
          ];
        final storage = _MangaDetailsReadingStorage();
        final feed = _MangaDetailsDownloadFeed();
        final opened = <String>[];
        await tester.pumpWidget(
          _app(
            source,
            readingStorage: storage,
            downloadFeed: feed,
            onOpenChapter: (chapter) => opened.add(chapter.id),
          ),
        );
        await _pumpUntil(tester, () => source.detailsFinished);
        final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
        await Scrollable.ensureVisible(tester.element(toggle), alignment: .2);
        await tester.pump();
        await tester.tap(toggle.hitTestable());
        final searchButton = find.byKey(const ValueKey('manga-chapter-search'));
        await _pumpUntil(tester, () => searchButton.evaluate().isNotEmpty);
        await Scrollable.ensureVisible(
          tester.element(searchButton),
          alignment: .1,
        );
        await tester.pump(const Duration(milliseconds: 300));

        final container = ProviderScope.containerOf(
          tester.element(searchButton),
        );
        final scroll = Scrollable.of(tester.element(searchButton)).position;
        final search = find.byKey(const ValueKey('manga-chapter-go-to'));
        final descendingPeak = <String>[
          '1600',
          'bonus-duplicate',
          if (!phone) 'bonus-unnumbered',
        ];
        Finder row(String id) =>
            find.byKey(ValueKey<String>('manga-chapter-row-$id'));
        void expectOrdered(List<String> ids) {
          for (final id in ids) {
            expect(row(id), findsOneWidget);
          }
          for (var i = 1; i < ids.length; i++) {
            expect(
              tester.getTopLeft(row(ids[i])).dy,
              greaterThan(tester.getTopLeft(row(ids[i - 1])).dy),
            );
          }
        }

        expectOrdered(descendingPeak);
        expect(find.text('كل الفصول'), findsNothing);
        expect(search, findsNothing);
        final originalOffset = scroll.pixels;
        for (var tick = 1; tick <= 8; tick++) {
          feed.publishProgress(tick / 10);
          await tester.pump(const Duration(milliseconds: 90));
        }
        expect(scroll.pixels, originalOffset);
        expectOrdered(descendingPeak);

        await tester.tap(searchButton.hitTestable());
        await tester.pumpAndSettle();
        await tester.enterText(search, '١٦٠٠');
        await tester.pump(const Duration(milliseconds: 200));
        expectOrdered(descendingPeak);
        expect(row('1599'), findsNothing);
        final filteredOffset = scroll.pixels;
        for (var tick = 1; tick <= 8; tick++) {
          feed.publishProgress(tick / 10);
          await tester.pump(const Duration(milliseconds: 90));
        }
        expect(scroll.pixels, filteredOffset);
        expectOrdered(descendingPeak);

        final sort = find.byKey(const ValueKey('manga-chapter-sort-toggle'));
        await tester.tap(sort.hitTestable());
        await tester.pump(const Duration(milliseconds: 200));
        expect(container.read(episodeSortAscendingProvider), isFalse);
        expectOrdered(descendingPeak.reversed.toList());

        final unread = find.byKey(
          const ValueKey('manga-chapter-filter-unread'),
        );
        await tester.tap(unread.hitTestable());
        await tester.pump(const Duration(milliseconds: 200));
        await container.read(mangaReadingRepositoryProvider).setReadStates(
          'm1',
          const ['1600'],
          read: true,
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(row('1600'), findsNothing);
        expect(row('bonus-duplicate'), findsOneWidget);

        await tester.tap(
          find
              .byKey(const ValueKey('manga-chapter-filter-downloaded'))
              .hitTestable(),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(row('bonus-duplicate'), findsNothing);
        feed.publishRows([
          _TrackedChapterDownload(
            counter: _ChapterDownloadReadCounter(),
            taskId: 'fixture-completed',
            url: 'chapter://bonus-duplicate',
          ),
        ]);
        await tester.pump(const Duration(milliseconds: 200));
        expect(row('bonus-duplicate'), findsOneWidget);
        expect(row('1600'), findsNothing);
        await tester.tap(
          find.byKey(const ValueKey('manga-chapter-filter-all')).hitTestable(),
        );
        await tester.pump(const Duration(milliseconds: 200));

        await tester.tap(find.byTooltip('مسح بحث الفصول').hitTestable());
        await tester.pump(const Duration(milliseconds: 200));
        expect(search, findsNothing);
        expectOrdered(['1', '2', '3']);

        await tester.tap(sort.hitTestable());
        await tester.pump(const Duration(milliseconds: 240));
        expect(container.read(episodeSortAscendingProvider), isTrue);
        expectOrdered(descendingPeak);

        await tester.tap(searchButton.hitTestable());
        await tester.pumpAndSettle();
        final editor = find.descendant(
          of: search,
          matching: find.byType(EditableText),
        );
        final focus = tester.widget<EditableText>(editor).focusNode;
        await tester.enterText(search, '٤٩٠');
        await tester.pump(const Duration(milliseconds: 200));
        expect(focus.hasFocus, isTrue);
        expectOrdered(['490']);
        expect(row('49'), findsNothing);

        await tester.enterText(search, '٢٠٠٠');
        await tester.pump(const Duration(milliseconds: 200));
        expect(row('490'), findsNothing);
        expect(
          find.byKey(const ValueKey('manga-chapter-filter-empty')),
          findsOneWidget,
        );

        await tester.enterText(search, 'الفصل 49');
        await tester.pump(const Duration(milliseconds: 200));
        final target = row('49');
        await tester.scrollUntilVisible(
          target,
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await Scrollable.ensureVisible(tester.element(target), alignment: .5);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(target.hitTestable());
        await tester.pump();
        expect(opened, ['49']);
        expect(source.chaptersCalls, 1);
      },
    );
  }

  testWidgets('Manga Details publishes a detached chapter snapshot', (
    tester,
  ) async {
    _usePhoneWindow(tester);
    const first = MangaChapter(
      id: 'first',
      mangaId: 'm1',
      url: 'chapter://first',
      name: 'First',
      number: 1,
    );
    const replacement = MangaChapter(
      id: 'replacement',
      mangaId: 'm1',
      url: 'chapter://replacement',
      name: 'Replacement',
      number: 2,
    );
    final providerList = [first];
    final source = _MangaProvider().._replacementChapters = providerList;
    await tester.pumpWidget(_app(source));
    await _pumpUntil(tester, () => source.detailsFinished);
    final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
    await Scrollable.ensureVisible(tester.element(toggle), alignment: .2);
    await tester.pump();
    await tester.tap(toggle.hitTestable());

    final details = mangaDetailsControllerProvider(
      'https://animewitcher.com/manga/m1',
    );
    final scope = ProviderScope.containerOf(tester.element(toggle));
    await _pumpUntil(tester, () => scope.read(details).chapters.hasValue);
    final initial = scope.read(details).chapters.requireValue;
    expect(initial, [first]);
    expect(() => initial.add(replacement), throwsUnsupportedError);

    providerList[0] = replacement;
    await tester.pump();
    expect(scope.read(details).chapters.requireValue, [first]);
    final newLoad = scope.read(details.notifier).retry();
    await _pumpUntil(tester, () {
      final chapters = scope.read(details).chapters.asData?.value;
      return chapters?.first.id == replacement.id;
    });
    await newLoad;
    expect(initial, [first]);
    expect(scope.read(details).chapters.requireValue, [replacement]);
    expect(source.chaptersCalls, 2);
  });

  testWidgets('Arabic manga synopsis reveals its clipped text at large sizes', (
    tester,
  ) async {
    _usePhoneWindow(tester);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    const story = 'رحلة إلى مدن الساحل.\nعودة إلى بيت قديم.\nسر بين الأصدقاء.';
    final source = _MangaProvider()..description = story;
    await tester.pumpWidget(_app(source));
    await _pumpUntil(tester, () => source.detailsFinished);
    await tester.pumpAndSettle();

    final screen = tester.element(find.byType(MangaDetailsScreen));
    final paragraph = find.descendant(
      of: find.text(story),
      matching: find.byType(RichText),
    );
    bool clipped() =>
        tester.renderObject<RenderParagraph>(paragraph).didExceedMaxLines;
    final more = find.text('عرض المزيد');
    final less = find.text('عرض أقل');
    expect(clipped(), isFalse);
    expect(more, findsNothing);

    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await tester.pumpAndSettle();
    expect(clipped(), isTrue);
    expect(more, findsOneWidget);
    await tester.ensureVisible(more);
    await tester.pumpAndSettle();
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(clipped(), isFalse);
    expect(less, findsOneWidget);

    await tester.ensureVisible(less);
    await tester.pumpAndSettle();
    await tester.tap(less);
    await tester.pumpAndSettle();
    expect(clipped(), isTrue);
    tester.platformDispatcher.textScaleFactorTestValue = 1;
    await tester.pumpAndSettle();
    expect(clipped(), isFalse);
    expect(more, findsNothing);
    expect(tester.element(find.byType(MangaDetailsScreen)), same(screen));
    expect(source.detailsCalls, 1);
    expect(source.chaptersCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Manga Details reuses civil date labels for mounted revisions', (
    tester,
  ) async {
    _usePhoneWindow(tester);
    MangaChapter chapter(int index, DateTime? publishedAt) => MangaChapter(
      id: 'day-$index',
      mangaId: 'm1',
      url: 'chapter://day-$index',
      name: 'Dated chapter $index',
      number: index.toDouble(),
      publishedAt: publishedAt,
    );
    final chapters = [
      chapter(1, DateTime.utc(2026, 12, 1, 2)),
      chapter(2, DateTime(2026, 12, 1, 23, 59)),
      chapter(3, DateTime.utc(-1, 2, 3)),
      chapter(4, null),
    ];
    final source = _MangaProvider().._replacementChapters = chapters;
    final storage = _MangaDetailsReadingStorage();
    final downloads = _MangaDetailsDownloadFeed();
    Widget route({Locale locale = const Locale('ar'), double? scale}) => _app(
      source,
      readingStorage: storage,
      downloadFeed: downloads,
      locale: locale,
      textScale: scale,
    );
    await tester.pumpWidget(route());
    await _pumpUntil(tester, () => source.detailsFinished);
    final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
    await Scrollable.ensureVisible(tester.element(toggle), alignment: .25);
    await tester.pump();
    await tester.tap(toggle.hitTestable());
    final filters = find.byKey(const ValueKey('manga-chapter-filter-all'));
    await _pumpUntil(tester, () => filters.evaluate().isNotEmpty);
    await Scrollable.ensureVisible(tester.element(filters), alignment: .15);
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('2026-12-01'), findsNWidgets(2));
    expect(find.text('00-1-02-03'), findsOneWidget);
    expect(find.byType(MangaChapterRow), findsNWidgets(4));
    final scope = ProviderScope.containerOf(tester.element(filters));
    final revision = scope.read(mangaReadingRevisionProvider.notifier);
    var formats = 0;
    final oldDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message == 'DETAILS0251_FORMAT_DAY') formats++;
    };
    try {
      for (var i = 0; i < 8; i++) {
        revision.bump();
        await tester.pump();
        expect(find.text('2026-12-01'), findsNWidgets(2));
      }
    } finally {
      debugPrint = oldDebugPrint;
    }
    if (const bool.fromEnvironment('AW_CYCLE0251_INSTRUMENTED')) {
      const stock = bool.fromEnvironment('AW_CYCLE0251_STOCK');
      debugPrint('DETAILS0251 steady day formats=$formats');
      expect(formats, stock ? 24 : 0);
    }

    const regionalArabic = Locale('ar', 'JO');
    await tester.pumpWidget(route(locale: regionalArabic, scale: 1.2));
    await tester.pumpAndSettle();
    expect(find.text('2026-12-01'), findsNWidgets(2));
    expect(find.text('00-1-02-03'), findsOneWidget);
    final row = find.byKey(const ValueKey('manga-chapter-row-day-1'));
    final now = tester.element(row);
    expect(Localizations.localeOf(now), regionalArabic);
    expect(MediaQuery.textScalerOf(now).scale(10), 12);

    source._replacementChapters = [
      chapter(1, DateTime.utc(2030, 4, 7, 23)),
      ...chapters.skip(1),
    ];
    await scope
        .read(
          mangaDetailsControllerProvider('https://animewitcher.com/manga/m1')
              .notifier,
        )
        .loadChaptersOnDemand(forceReload: true);
    await tester.pumpAndSettle();
    expect(find.text('2030-04-07'), findsOneWidget);
    expect(find.text('2026-12-01'), findsOneWidget);
    expect(find.text('00-1-02-03'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Manga rows skip catalog-wide reads for cloud progress', (
    tester,
  ) async {
    _usePhoneWindow(tester);
    final source = _MangaProvider(chapterCount: 1600);
    final storage = _MangaDetailsReadingStorage();
    final account = _MembershipAccount(storage);
    final opened = <String>[];
    const completed = 1200;
    for (var i = 1; i <= completed; i++) {
      account._cloudRead.add('$i');
    }
    final prefix = md5.convert(utf8.encode('m1'));
    storage.watchedProgressKeys = {
      for (final id in account._cloudRead)
        'manga_progress:$prefix:${md5.convert(utf8.encode(id))}',
    };

    await tester.pumpWidget(
      _app(
        source,
        readingStorage: storage,
        account: account,
        onOpenChapter: (chapter) => opened.add(chapter.id),
      ),
    );
    await _pumpUntil(tester, () => source.detailsFinished);
    final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
    await Scrollable.ensureVisible(tester.element(toggle), alignment: .25);
    await tester.pump();
    await tester.tap(toggle.hitTestable());
    final readPill = find.byKey(const ValueKey('manga-read-pill'));
    final unread = find.byKey(const ValueKey('manga-chapter-filter-unread'));
    await _pumpUntil(tester, () => unread.evaluate().isNotEmpty);
    await Scrollable.ensureVisible(tester.element(unread), alignment: .25);
    await tester.pump(const Duration(milliseconds: 260));
    expect(readPill, findsNothing);
    expect(find.text('اقرأ · الفصل 1201'), findsNothing);
    final routeScope = ProviderScope.containerOf(tester.element(unread));
    final revision = routeScope.read(mangaReadingRevisionProvider.notifier);

    const revisions = 8;
    storage.watchedProgressLookups = 0;
    for (var i = 0; i < revisions; i++) {
      revision.bump();
      await tester.pump();
      expect(readPill, findsNothing);
    }
    debugPrint(
      'DETAILS0243 cloud-completed local reads='
      '${storage.watchedProgressLookups}',
    );
    // Mounted chapter rows still legitimately inspect their own progress.
    // They add only a viewport's worth of reads, not another catalog scan.
    expect(storage.watchedProgressLookups, inInclusiveRange(0, 30 * revisions));

    await tester.tap(unread.hitTestable());
    await tester.pumpAndSettle();
    final next = find.byKey(const ValueKey('manga-chapter-row-1201'));
    await tester.tap(next.hitTestable());
    await tester.pump();
    expect(opened, ['1201']);
    expect(source.chaptersCalls, 1);

    account._signedIn = false;
    routeScope.read(accountDataRevisionProvider.notifier).bump();
    await tester.pump();
    expect(readPill, findsNothing);
    await routeScope
        .read(mangaReadingRepositoryProvider)
        .save(
          const MangaReadingProgress(
            mangaId: 'm1',
            chapterId: '1',
            pageIndex: 2,
            pageCount: 12,
            updatedAt: 1,
          ),
        );
    await tester.pump();
    expect(readPill, findsNothing);
    final first = find.byKey(const ValueKey('manga-chapter-row-1'));
    expect(tester.widget<MangaChapterRow>(first).progressLabel, '3/12');
  });

  testWidgets('Manga Details keeps reading work scoped to reading changes', (
    tester,
  ) async {
    _usePhoneWindow(tester);
    const count = 1600;
    const tickCount = 8;
    final source = _MangaProvider(chapterCount: count);
    final storage = _MangaDetailsReadingStorage();
    final account = _MembershipAccount(storage);
    final feed = _MangaDetailsDownloadFeed();
    final opened = <String>[];
    await tester.pumpWidget(
      _app(
        source,
        readingStorage: storage,
        account: account,
        downloadFeed: feed,
        onOpenChapter: (chapter) => opened.add(chapter.id),
      ),
    );
    await _pumpUntil(tester, () => source.detailsFinished);
    final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
    await Scrollable.ensureVisible(tester.element(toggle), alignment: .25);
    await tester.pump();
    expect(toggle.hitTestable(), findsOneWidget);
    await tester.tap(toggle.hitTestable());
    final readPill = find.byKey(const ValueKey('manga-read-pill'));
    final filters = find.byKey(const ValueKey('manga-chapter-filter-all'));
    await _pumpUntil(tester, () => filters.evaluate().isNotEmpty);
    await Scrollable.ensureVisible(tester.element(filters), alignment: .25);
    await tester.pump(const Duration(milliseconds: 260));
    expect(filters.hitTestable(), findsOneWidget);
    expect(readPill, findsNothing);
    expect(source.chaptersCalls, 1);
    final routeScope = ProviderScope.containerOf(tester.element(filters));
    final firstOffset = Scrollable.of(tester.element(filters)).position.pixels;
    storage.readingLookups = 0;
    for (var tick = 0; tick < tickCount; tick++) {
      feed.publishProgress((tick + 1) / 10);
      await tester.pump(const Duration(milliseconds: 90));
    }
    expect(Scrollable.of(tester.element(filters)).position.pixels, firstOffset);
    expect(readPill, findsNothing);
    expect(source.chaptersCalls, 1);
    // Visible chapter rows still rebuild to display download actions, but
    // unrelated transport ticks must not re-read every chapter's progress.
    expect(storage.readingLookups, lessThan(240));

    account._cloudRead.add('9');
    routeScope.read(accountDataRevisionProvider.notifier).bump();
    await tester.pump();
    expect(readPill, findsNothing);

    account._signedIn = false;
    routeScope.read(accountDataRevisionProvider.notifier).bump();
    await tester.pump();
    expect(readPill, findsNothing);

    await routeScope
        .read(mangaReadingRepositoryProvider)
        .save(
          const MangaReadingProgress(
            mangaId: 'm1',
            chapterId: '1',
            pageIndex: 3,
            pageCount: 20,
            updatedAt: 1,
          ),
        );
    await tester.pump();
    final first = find.byKey(const ValueKey('manga-chapter-row-1'));
    final revision = routeScope.read(mangaReadingRevisionProvider.notifier);
    for (var i = 0; i < 8; i++) {
      revision.bump();
      await tester.pump();
      expect(readPill, findsNothing);
      expect(tester.widget<MangaChapterRow>(first).progressLabel, '4/20');
    }
    await tester.tap(first.hitTestable());
    await tester.pump();
    expect(opened, ['1']);

    source._replacementChapters = const [
      MangaChapter(
        id: 'new',
        mangaId: 'm1',
        url: 'chapter://new',
        name: 'فصل أحدث',
        number: 0.5,
      ),
      MangaChapter(
        id: '1',
        mangaId: 'm1',
        url: 'chapter://1',
        name: 'الفصل 1',
        number: 1,
      ),
    ];
    await routeScope
        .read(
          mangaDetailsControllerProvider('https://animewitcher.com/manga/m1')
              .notifier,
        )
        .loadChaptersOnDemand(forceReload: true);
    await tester.pump();
    expect(source.chaptersCalls, 2);
    expect(readPill, findsNothing);
    final newChapter = find.byKey(const ValueKey('manga-chapter-row-new'));
    await Scrollable.ensureVisible(tester.element(newChapter), alignment: .25);
    await tester.pump();
    await tester.tap(newChapter.hitTestable());
    await tester.pump();
    expect(opened, ['1', 'new']);
  });

  testWidgets('manga comments are scoped to this work and loaded only on tap', (
    tester,
  ) async {
    _usePhoneWindow(tester);
    final account = _MembershipAccount(_MangaDetailsReadingStorage());
    final provider = _MangaProvider(packageName: animeWitcherNativeProviderId);
    await tester.pumpWidget(_app(provider, account: account));
    await _pumpUntil(tester, () => provider.detailsFinished);
    final action = find.byKey(const ValueKey('manga-comments-action'));
    expect(action, findsOneWidget);
    final report = find.byTooltip('الإبلاغ عن مشكلة');
    expect(report, findsOneWidget);
    expect(tester.getCenter(report).dy, lessThan(tester.getCenter(action).dy));
    expect(tester.getCenter(report).dx, greaterThan(340));
    expect(report.hitTestable(), findsOneWidget);
    expect(account.commentTargets, isEmpty);
    await tester.ensureVisible(action);
    await tester.tap(action);
    await _pumpUntil(tester, () => account.commentTargets.isNotEmpty);
    expect(find.byType(AnimeWitcherCommentsScreen), findsOneWidget);
    expect(
      account.commentTargets.single.collectionPath,
      'manga_list/m1/comments',
    );
    expect(account.commentTargets.single.mangaName, 'Solo Leveling');
    await _pumpUntil(tester, () => find.text('رائع').evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    // The title is already known here, as on the anime comments route.
    expect(find.text('Solo Leveling'), findsNothing);
    final commentsScreen = find.byType(AnimeWitcherCommentsScreen);
    final backTooltip = MaterialLocalizations.of(tester.element(commentsScreen))
        .backButtonTooltip;
    await tester.tap(find.byTooltip(backTooltip));
    await tester.pumpAndSettle();
    expect(find.byType(AnimeWitcherCommentsScreen), findsNothing);
    expect(action, findsOneWidget);
    expect(provider.detailsCalls, 1);
    expect(provider.chaptersCalls, 0);
  });

  testWidgets('manga details refreshes server membership after reopening', (
    tester,
  ) async {
    _usePhoneWindow(tester);
    // This fixture has just one collapsed chapter, so shorten the phone
    // viewport to leave enough content for a real vertical scroll.
    tester.view.physicalSize = const Size(390, 540);
    final provider = _MangaProvider();
    final account = _MembershipAccount(_MangaDetailsReadingStorage());
    await tester.pumpWidget(_app(provider, account: account));
    await _pumpUntil(
      tester,
      () => find.text('أقرأها حاليًا').evaluate().isNotEmpty,
      reason: 'the list should come from the server even with an empty local library',
    );
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    await chooseListFromDetailsHero(tester, choose: 'تمت قراءتها');
    await tester.tap(find.byIcon(Icons.favorite_rounded));
    await tester.pump();
    expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
    expect(find.text('تمت قراءتها'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    account.membership = (category: LibraryCategory.completed, favorite: true);
    await tester.pumpWidget(_app(provider, account: account));
    await _pumpUntil(
      tester,
      () => find.text('تمت قراءتها').evaluate().isNotEmpty,
      reason: 'reopening should show the list currently on the server',
    );
    expect(account.reads, 2);
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
  });

  testWidgets(
    'manga details defers chapters until the collapsed section opens once',
    (tester) async {
      final provider = _MangaProvider();

      expect(provider.detailsCalls, 0);
      expect(provider.chaptersCalls, 0);

      await tester.pumpWidget(_app(provider));
      await _pumpUntil(
        tester,
        () => provider.detailsFinished,
        reason: 'manga details did not finish loading',
      );

      expect(provider.detailsCalls, 1);
      expect(provider.chaptersCalls, 0);
      expect(
        find.byKey(const ValueKey<String>('manga-chapters-toggle')),
        findsOneWidget,
      );

      await tester.ensureVisible(
        find.byKey(const ValueKey<String>('manga-chapters-toggle')),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('manga-chapters-toggle')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(
        find.byKey(const ValueKey<String>('manga-chapters-reveal')),
        findsOneWidget,
      );
      final reveal = tester.widget<FadeTransition>(
        find.byKey(const ValueKey<String>('manga-chapters-reveal')),
      );
      expect(reveal.opacity.value, greaterThan(0));
      expect(reveal.opacity.value, lessThan(1));

      await _pumpUntil(
        tester,
        () => provider.chaptersCalls == 1,
        reason: 'opening chapters did not start the chapter request',
      );

      expect(provider.chaptersStartedBeforeDetailsFinished, isFalse);

      await tester.tap(
        find.byKey(const ValueKey<String>('manga-chapters-toggle')),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('manga-chapters-toggle')),
      );
      await tester.pump();

      expect(provider.chaptersCalls, 1);
    },
  );

  testWidgets('unread manga places chapters directly below the filters', (
    tester,
  ) async {
    _usePhoneWindow(tester);
    final source = _MangaProvider(chapterCount: 17);
    final opened = <String>[];
    await tester.pumpWidget(
      _app(source, onOpenChapter: (chapter) => opened.add(chapter.id)),
    );
    await _pumpUntil(tester, () => source.detailsFinished);
    final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
    await Scrollable.ensureVisible(tester.element(toggle), alignment: .2);
    await tester.pumpAndSettle();
    await tester.tap(toggle.hitTestable());
    final revealingRow = find.byType(MangaChapterRow).first;
    await _pumpUntil(tester, () => revealingRow.evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 50));
    await expectLocalTogglePaint(tester, toggle, 'Solo Leveling');
    await expectRetainedRowSlide(tester, revealingRow);
    await tester.pumpAndSettle();

    final sort = find.byKey(const ValueKey('manga-chapter-sort-toggle'));
    await Scrollable.ensureVisible(tester.element(sort), alignment: .2);
    await tester.pump();
    await tester.tap(sort.hitTestable());
    await tester.pumpAndSettle();
    final filters = find.byKey(
      const ValueKey('manga-chapter-filter-downloaded'),
    );
    final first = find.byType(MangaChapterRow).first;
    expect(find.byKey(const ValueKey('manga-read-pill')), findsNothing);
    expect(find.text('ابدأ القراءة'), findsNothing);
    final gap = tester.getTopLeft(first).dy - tester.getBottomLeft(filters).dy;
    expect(gap, closeTo(8, .01));
    expect(tester.widget<MangaChapterRow>(first).chapter.id, '17');
    await tester.tap(first.hitTestable());
    await tester.pump();
    expect(opened, ['17']);
  });

  testWidgets('Manga Details shares current pages across fraction and bar', (
    tester,
  ) async {
    _usePhoneWindow(tester);
    final source = _MangaProvider();
    final storage = _MangaDetailsReadingStorage();
    final downloads = _MangaDetailsDownloadFeed();
    await tester.pumpWidget(
      _app(source, readingStorage: storage, downloadFeed: downloads),
    );
    await _pumpUntil(tester, () => source.detailsFinished);
    final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
    await Scrollable.ensureVisible(tester.element(toggle), alignment: .25);
    await tester.pump();
    await tester.tap(toggle.hitTestable());
    final row = find.byKey(const ValueKey('manga-chapter-row-12.5'));
    await _pumpUntil(tester, () => row.evaluate().isNotEmpty);
    await Scrollable.ensureVisible(tester.element(row), alignment: .2);
    await tester.pump(const Duration(milliseconds: 300));
    final scope = ProviderScope.containerOf(tester.element(row));
    final repository = scope.read(mangaReadingRepositoryProvider);

    Future<void> publish(int index, {int count = 16, bool read = false}) =>
        repository.save(
          MangaReadingProgress(
            mangaId: 'm1',
            chapterId: '12.5',
            pageIndex: index,
            pageCount: count,
            updatedAt: index,
            isRead: read,
          ),
        );

    final bar = find.descendant(
      of: row,
      matching: find.byKey(
        const ValueKey<String>('manga-chapter-current-progress'),
      ),
    );
    String renderedChapter() => tester
        .widgetList<Text>(find.descendant(of: row, matching: find.byType(Text)))
        .singleWhere((text) => text.textSpan != null)
        .textSpan!
        .toPlainText(includeSemanticsLabels: false);

    await publish(0);
    await tester.pump();
    var pageReads = 0;
    final oldDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message == 'DETAILS0253_ROW_PAGES_READ') pageReads++;
    };
    try {
      for (var index = 1; index <= 8; index++) {
        await publish(index);
        await tester.pump();
        expect(renderedChapter(), endsWith(' • ${index + 1}/16'));
        expect(
          tester.widget<LinearProgressIndicator>(bar).value,
          (index + 1) / 16,
        );
      }
    } finally {
      debugPrint = oldDebugPrint;
    }
    if (const bool.fromEnvironment('AW_CYCLE0253_INSTRUMENTED')) {
      const stock = bool.fromEnvironment('AW_CYCLE0253_STOCK');
      debugPrint('DETAILS0253 mounted page-count reads=$pageReads');
      expect(pageReads, stock ? 64 : 8);
    }

    // The fraction is hidden once the final page is reached, but the bar
    // keeps its full value until the chapter is actually marked read.
    await publish(15);
    await tester.pump();
    expect(renderedChapter(), 'الفصل 12.5');
    expect(tester.widget<LinearProgressIndicator>(bar).value, 1);
    await publish(15, read: true);
    await tester.pump();
    expect(renderedChapter(), 'الفصل 12.5');
    expect(bar, findsNothing);
    await publish(0, count: 0);
    await tester.pump();
    expect(renderedChapter(), 'الفصل 12.5');
    expect(bar, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ready chapter forwards the exact saved directory', (
    tester,
  ) async {
    final handoff = await mountReaderHandoff(tester);
    final chapter = tester.widget<MangaChapterRow>(handoff.chapterRow).chapter;
    final earlierAlias = MangaChapter(
      id: 'alternate',
      mangaId: chapter.mangaId,
      url: chapter.url,
      name: 'Earlier chapter',
    );
    final counter = _ChapterDownloadReadCounter();
    const savedDirectory = '/fixture/archive/chapter-1';
    handoff.downloads.complete([
      _TrackedChapterDownload(
        counter: counter,
        taskId: 'earlier-alias',
        chapter: earlierAlias,
        url: chapter.url,
        destinationPath: '/fixture/archive/earlier',
      ),
      _TrackedChapterDownload(
        counter: counter,
        taskId: 'exact-chapter',
        chapter: chapter,
        url: chapter.url,
        destinationPath: savedDirectory,
      ),
    ]);
    await tester.pumpAndSettle();
    await tester.tap(handoff.chapterRow.hitTestable());
    await tester.pumpAndSettle();
    final opened = handoff.observer.opens.single;
    expect(opened.chapter.id, chapter.id);
    expect(opened.localChapterDirectory, savedDirectory);
    expect(opened.chapters.map((chapter) => chapter.id), ['1', '2']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'browsing a genre from manga details preserves the original page',
    (tester) async {
      _usePhoneWindow(tester);
      final source = _MangaProvider();
      await tester.pumpWidget(_app(source));
      final chip = find.byKey(const ValueKey<String>('manga-genre-Action'));
      await _pumpUntil(tester, () => chip.evaluate().isNotEmpty);
      await Scrollable.ensureVisible(tester.element(chip), alignment: 0.5);
      await tester.pump();
      await tester.tap(chip);
      final empty = find.text('لم يتم العثور على نتائج.');
      // Wait for the outgoing hero (which also says Action) to be offstage.
      await _pumpUntil(
        tester,
        () => empty.evaluate().isNotEmpty && chip.evaluate().isEmpty,
      );
      expect(find.text('Action'), findsOneWidget);

      Navigator.of(tester.element(empty)).pop();
      await _pumpUntil(tester, () => chip.hitTestable().evaluate().isNotEmpty);
      expect(source.detailsCalls, 1);
      expect(source.chaptersCalls, 0);
    },
  );

  testWidgets('long pressing manga title copies it like anime details', (
    tester,
  ) async {
    _usePhoneWindow(tester);
    String? clipboardText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData' && call.arguments is Map) {
          clipboardText =
              Map<Object?, Object?>.from(call.arguments as Map)['text']
                  as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    await tester.pumpWidget(_app(_MangaProvider()));
    await _pumpUntil(
      tester,
      () => find.text('Solo Leveling').evaluate().isNotEmpty,
      reason: 'manga title did not render',
    );

    // The name in the header, not the small one on the poster's stand-in.
    final title = find.byWidgetPredicate(
      (widget) =>
          widget is Text &&
          widget.data == 'Solo Leveling' &&
          widget.maxLines == 3,
    );
    expect(title, findsOneWidget);

    await tester.longPress(title);
    await tester.pump();

    expect(clipboardText, 'Solo Leveling');

    // NotificationService keeps the success toast alive for one second.
    // Let that timer expire so this widget test does not leak a pending timer.
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets(
    'custom cover projection follows the actual manga and cover changes',
    (tester) async {
      const baseline = bool.fromEnvironment('DETAILS_MEASURE_0252_BASELINE');
      const mangaUrl = 'https://animewitcher.com/manga/m1';
      const cover1 = 'https://examples.test/manga-1.webp';
      const cover2 = 'https://examples.test/manga-2.webp';
      final provider = _MangaProvider();
      final covers = _MangaDetailsEmptyCoverNotifier();
      final rebuild = ValueNotifier<int>(0);
      addTearDown(rebuild.dispose);
      _usePhoneWindow(tester);
      await tester.pumpWidget(_app(provider, rebuild: rebuild, covers: covers));
      await _pumpUntil(
        tester,
        () => find.text('Manga description').evaluate().isNotEmpty,
      );
      final state = tester.state(find.byType(MangaDetailsScreen));
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MangaDetailsScreen)),
      );
      MultimediaItem info() => tester
          .widget<MangaInformationSection>(find.byType(MangaInformationSection))
          .item;

      covers.publish(mangaUrl, '  $cover1  ');
      await tester.pump();
      expect(info().posterUrl, cover1);
      expect(info().fullPosterUrl, cover1);
      final seen = HashSet<MultimediaItem>.identity()..add(info());
      for (var i = 0; i < 8; i++) {
        rebuild.value++;
        await tester.pump();
        expect(tester.state(find.byType(MangaDetailsScreen)), same(state));
        expect(info().posterUrl, cover1);
        seen.add(info());
      }
      debugPrint('DETAILS0252 COVER_ITEMS ${seen.length}');
      expect(seen.length, baseline ? 9 : 1);
      covers.publish(mangaUrl, cover2);
      await tester.pump();
      expect(info().posterUrl, cover2);
      expect(info().fullPosterUrl, cover2);
      final old = info();

      provider.description = 'Updated authoritative description';
      unawaited(
        container
            .read(mangaDetailsControllerProvider(mangaUrl).notifier)
            .retry(),
      );
      await _pumpUntil(
        tester,
        () => find
            .text('Updated authoritative description')
            .evaluate()
            .isNotEmpty,
      );
      expect(info(), isNot(same(old)));
      expect(info().posterUrl, cover2);

      covers.publish(mangaUrl, '');
      await tester.pump();
      expect(info().posterUrl, isNot(cover2));
      expect(info().fullPosterUrl, isNot(cover2));
      expect(info().description, 'Updated authoritative description');
      expect(tester.takeException(), isNull);
    },
  );

  test('manga details uses the reader custom cover override', () {
    final base = MultimediaItem(
      title: 'Solo Leveling',
      url: 'https://animewitcher.com/manga/m1',
      posterUrl: 'https://example.test/default.webp',
      fullPosterUrl: 'https://example.test/default-full.webp',
      contentType: MultimediaContentType.manga,
      provider: 'test.manga',
    );
    const custom = 'file:///tmp/custom-cover.webp';

    final item = mangaDetailsItemWithCustomCover(base, custom);

    expect(item.posterUrl, custom);
    expect(item.fullPosterUrl, custom);
  });

  testWidgets('a phone gets the anime page layout, compact, on one page', (
    tester,
  ) async {
    _usePhoneWindow(tester);
    await tester.pumpWidget(_app(_MangaProvider()));
    await _pumpUntil(
      tester,
      () => find.text('Manga description').evaluate().isNotEmpty,
      reason: 'manga details content did not render',
    );

    expect(
      find.byKey(const ValueKey<String>('manga-details-wide')),
      findsOneWidget,
    );
    // One page, not the old two tabs.
    expect(find.byType(TabBarView), findsNothing);
    expect(find.text('Solo Leveling'), findsWidgets);
    expect(find.byIcon(Icons.favorite_border_rounded), findsWidgets);
    expect(find.byTooltip('الإبلاغ عن مشكلة'), findsNothing);

    final page = find.byType(Scrollable).first;
    expect(
      find.byKey(const ValueKey<String>('manga-chapter-row-12.5')),
      findsNothing,
    );
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey<String>('manga-chapters-toggle')),
      200,
      scrollable: page,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('manga-chapters-toggle')),
    );
    await _pumpUntil(
      tester,
      () => find
          .byKey(const ValueKey<String>('manga-chapter-row-12.5'))
          .evaluate()
          .isNotEmpty,
      reason: 'opening chapters did not render the chapter row',
    );
    expect(find.text('الفصل 12.5'), findsOneWidget);
    // Nothing of the anime page's own sections.
    expect(find.text('الحلقات'), findsNothing);
    expect(find.text('متشابهة'), findsNothing);
    expect(find.text('ذات صلة'), findsNothing);
  });

  testWidgets(
    'a wide window gets the anime page layout, chapters on the page',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const chapterName = '  ٠١٢.٥ &amp; <b>خاص</b>  ';
      final progressRepository = MangaReadingRepository(
        _MangaDetailsReadingStorage(),
      );
      await progressRepository.save(
        const MangaReadingProgress(
          mangaId: 'm1',
          chapterId: '12.5',
          pageIndex: 2,
          pageCount: 20,
          updatedAt: 1,
        ),
      );
      await tester.pumpWidget(
        _app(
          _MangaProvider(chapterName: chapterName),
          progressRepository: progressRepository,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey<String>('manga-details-wide'))
            .evaluate()
            .isNotEmpty,
        reason: 'the wide page did not appear',
      );
      final page = find.byType(Scrollable).first;

      expect(
        find.byKey(const ValueKey<String>('manga-details-wide')),
        findsOneWidget,
      );
      expect(find.byTooltip('الإبلاغ عن مشكلة'), findsNothing);
      // One page, not the phone's two tabs.
      expect(find.byType(TabBarView), findsNothing);
      // Chapter-only controls stay out of the hero and remain hidden until
      // the collapsed section is opened.
      expect(
        find.byKey(const ValueKey<String>('manga-read-pill')),
        findsNothing,
      );
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey<String>('manga-chapters-toggle')),
        200,
        scrollable: page,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('manga-chapters-toggle')),
      );
      final row = find.byKey(const ValueKey('manga-chapter-row-12.5'));
      await _pumpUntil(
        tester,
        () => row.evaluate().isNotEmpty,
        reason: 'opening chapters did not reveal the saved chapter',
      );
      expect(find.byKey(const ValueKey('manga-read-pill')), findsNothing);
      final chapter = tester.widget<MangaChapterRow>(row);
      expect(chapter.chapter.name, chapterName);
      expect(chapter.progressLabel, '3/20');
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey<String>('manga-genre-Action')),
        200,
        scrollable: page,
      );
      expect(
        find.byKey(const ValueKey<String>('manga-genre-Action')),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'chapter sort control sits on the filter row at the physical left',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_app(_MangaProvider()));
      await _pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey<String>('manga-chapters-toggle'))
            .evaluate()
            .isNotEmpty,
        reason: 'the collapsed chapters heading did not appear',
      );

      expect(
        find.byKey(const ValueKey<String>('manga-chapter-sort-toggle')),
        findsNothing,
      );

      final toggle = find.byKey(
        const ValueKey<String>('manga-chapters-toggle'),
      );
      double turns(Finder control) => tester
          .widget<RotationTransition>(
            find.descendant(
              of: control,
              matching: find.byType(RotationTransition),
            ),
          )
          .turns
          .value;
      expect(turns(toggle), 0);
      await tester.tap(toggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(turns(toggle), allOf(greaterThan(0), lessThan(0.5)));
      await _pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey<String>('manga-chapter-sort-toggle'))
            .evaluate()
            .isNotEmpty,
        reason: 'opening chapters did not reveal the sort control',
      );

      final filter = find.byKey(
        const ValueKey<String>('manga-chapter-filter-all'),
      );
      final sort = find.byKey(
        const ValueKey<String>('manga-chapter-sort-toggle'),
      );
      final filterCenter = tester.getCenter(filter);
      final sortCenter = tester.getCenter(sort);

      expect((filterCenter.dy - sortCenter.dy).abs(), lessThan(12));
      expect(sortCenter.dx, lessThan(filterCenter.dx));
      await tester.pumpAndSettle();
      expect(turns(toggle), 0.5);
      expect(turns(sort), 0.5);

      Future<void> tapThroughRotation(Finder control) async {
        if (control.hitTestable().evaluate().isEmpty) {
          await Scrollable.ensureVisible(
            tester.element(control),
            alignment: 0.35,
          );
          await tester.pumpAndSettle();
        }
        await tester.tap(control.hitTestable());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(turns(control), allOf(greaterThan(0), lessThan(0.5)));
        await tester.pumpAndSettle();
      }

      await tapThroughRotation(sort);
      expect(turns(sort), 0);

      await tapThroughRotation(toggle);
      expect(turns(toggle), 0);
      expect(sort, findsNothing);
    },
  );

  Future<
    ({
      _MangaProvider source,
      Finder row,
      Finder dock,
      MangaReadingRepository progress,
    })
  >
  openChapterSelectionWithSystemLanguage(
    WidgetTester tester, {
    Locale systemLocale = const Locale('ar', 'EG'),
  }) async {
    _usePhoneWindow(tester);
    final platform = tester.platformDispatcher;
    platform.localesTestValue = [systemLocale];
    addTearDown(platform.clearLocalesTestValue);
    final source = _MangaProvider(chapterCount: 6);
    final storage = _MangaDetailsReadingStorage();
    final progress = MangaReadingRepository(storage);
    final openManga = find.byKey(const ValueKey('open-manga-dock-fixture'));
    final item = MultimediaItem(
      title: 'Solo Leveling',
      url: 'https://animewitcher.com/manga/m1',
      posterUrl: '',
      contentType: MultimediaContentType.manga,
      provider: 'test.manga',
    );
    await tester.pumpWidget(
      _app(
        source,
        locale: AppLanguage.system.localeOverride,
        readingStorage: storage,
        progressRepository: progress,
        downloadFeed: _MangaDetailsDownloadFeed(),
        fixtureRouter: (_) {
          final router = GoRouter(
            routes: [
              GoRoute(
                path: '/',
                builder: (context, _) => Scaffold(
                  body: Center(
                    child: FilledButton(
                      key: const ValueKey('open-manga-dock-fixture'),
                      onPressed: () => unawaited(
                        MangaDetailsRoute(
                          $extra: MangaDetailsRouteExtra(item: item),
                        ).push<void>(context),
                      ),
                      child: const Text('Open manga'),
                    ),
                  ),
                ),
              ),
              $mangaDetailsRoute,
            ],
          );
          addTearDown(router.dispose);
          return router;
        },
      ),
    );
    await tester.tap(openManga.hitTestable());
    await _pumpUntil(tester, () => source.detailsFinished);
    await tester.pumpAndSettle();
    expect((source.detailsCalls, source.chaptersCalls), (1, 0));

    final toggle = find.byKey(const ValueKey<String>('manga-chapters-toggle'));
    await Scrollable.ensureVisible(tester.element(toggle), alignment: .25);
    await tester.pump();
    await tester.tap(toggle.hitTestable());
    final row = find.byKey(const ValueKey<String>('manga-chapter-row-1'));
    await _pumpUntil(tester, () => row.evaluate().isNotEmpty);
    await Scrollable.ensureVisible(tester.element(row), alignment: .2);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.longPress(row.hitTestable());
    await tester.pumpAndSettle();
    final dock = find.byKey(
      const ValueKey<String>('manga-selection-bottom-bar'),
    );
    expect(dock, findsOneWidget);
    final selectedCount = systemLocale.languageCode == 'en'
        ? 'Selected: 1'
        : 'تم تحديد 1';
    expect(find.text(selectedCount), findsOneWidget);
    expect(tester.widget<MangaChapterRow>(row).selected, isTrue);
    expect((source.detailsCalls, source.chaptersCalls), (1, 1));
    expect(tester.takeException(), isNull);
    return (source: source, row: row, dock: dock, progress: progress);
  }

  testWidgets(
    'C15 selected Manga chapters relabel a mounted dock when system language changes',
    (tester) async {
      final fixture = await openChapterSelectionWithSystemLanguage(tester);
      final screen = find.byType(MangaDetailsScreen);
      final state = tester.state(screen);
      final route = ModalRoute.of(tester.element(screen));
      Finder dockText(String text) =>
          find.descendant(of: fixture.dock, matching: find.text(text));
      Finder dockTooltip(String label) =>
          find.descendant(of: fixture.dock, matching: find.byTooltip(label));
      expect(Directionality.of(tester.element(screen)), TextDirection.rtl);
      expect(dockTooltip('إلغاء التحديد'), findsOneWidget);
      expect(fixture.progress.get('m1', '1'), isNull);

      tester.platformDispatcher.localesTestValue = const [Locale('en', 'GB')];
      await tester.pumpAndSettle();
      expect(tester.state(screen), same(state));
      expect(ModalRoute.of(tester.element(screen)), same(route));
      expect(Directionality.of(tester.element(screen)), TextDirection.ltr);
      expect(tester.widget<MangaChapterRow>(fixture.row).selected, isTrue);
      expect(
        (fixture.source.detailsCalls, fixture.source.chaptersCalls),
        (1, 1),
      );
      expect(fixture.progress.get('m1', '1'), isNull);
      expect(dockText('Selected: 1'), findsOneWidget);
      expect(dockText('تم تحديد 1'), findsNothing);
      expect(dockTooltip('Clear selection').hitTestable(), findsOneWidget);
      expect(dockText('Download 1 chapter').hitTestable(), findsOneWidget);

      final markRead = dockText('Mark as read');
      expect(markRead.hitTestable(), findsOneWidget);
      await tester.tap(markRead.hitTestable());
      await tester.pumpAndSettle();
      expect(fixture.dock, findsNothing);
      expect(fixture.progress.get('m1', '1')?.isRead, isTrue);
      expect(fixture.progress.get('m1', '2'), isNull);
      expect(
        (fixture.source.detailsCalls, fixture.source.chaptersCalls),
        (1, 1),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('C15 Manga chapter dock fits at normal English text size', (
    tester,
  ) async {
    final fixture = await openChapterSelectionWithSystemLanguage(
      tester,
      systemLocale: const Locale('en', 'GB'),
    );
    expect(find.text('Mark as unread').hitTestable(), findsOneWidget);
    final cancel = find.byTooltip('Clear selection');
    await tester.tap(cancel.hitTestable());
    await tester.pumpAndSettle();
    expect(fixture.dock, findsNothing);
    expect(fixture.progress.get('m1', '1'), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'C15 active Manga selection dock adapts to a 300% system text size',
    (tester) async {
      final fixture = await openChapterSelectionWithSystemLanguage(tester);
      tester.platformDispatcher.textScaleFactorTestValue = 3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      final dockScroll = find.descendant(
        of: fixture.dock,
        matching: find.byType(SingleChildScrollView),
      );
      expect(dockScroll, findsOneWidget);
      expect(
        MediaQuery.textScalerOf(tester.element(fixture.dock)).scale(14),
        42,
      );
      expect(
        find.descendant(
          of: fixture.dock,
          matching: find.byTooltip('إلغاء التحديد').hitTestable(),
        ),
        findsOneWidget,
      );
      expect(find.text('تم تحديد 1'), findsOneWidget);
      expect(
        (fixture.source.detailsCalls, fixture.source.chaptersCalls),
        (1, 1),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'C16 failed Manga chapter refresh retires its selected dock and stale actions',
    (tester) async {
      final fixture = await openChapterSelectionWithSystemLanguage(
        tester,
        systemLocale: const Locale('en', 'GB'),
      );
      final screen = find.byType(MangaDetailsScreen);
      final route = ModalRoute.of(tester.element(screen));
      final page = find.byKey(
        const PageStorageKey<String>('desktop-details-info-tab'),
      );
      final scroll = find.descendant(
        of: page,
        matching: find.byType(Scrollable),
      );
      final scrollHost = tester.state<ScrollableState>(scroll);
      final scaffold = find.descendant(
        of: screen,
        matching: find.byType(Scaffold),
      );
      final markRead = find.text('Mark as read');
      final oldRead = tester
          .widget<FilledButton>(
            find.ancestor(
              of: markRead,
              matching: find.byWidgetPredicate(
                (widget) => widget is FilledButton,
              ),
            ),
          )
          .onPressed!;

      ({bool dock, bool action, bool reservedSpace}) dockState() => (
        dock: fixture.dock.evaluate().isNotEmpty,
        action: markRead.hitTestable().evaluate().isNotEmpty,
        reservedSpace:
            tester.getRect(scaffold).bottom - tester.getRect(page).bottom > 1,
      );
      expect(dockState(), (dock: true, action: true, reservedSpace: true));
      expect(scrollHost.position.pixels, greaterThan(0));

      final blocked = Completer<List<MangaChapter>>();
      fixture.source.chaptersGate = blocked.future;
      scrollHost.position.jumpTo(scrollHost.position.minScrollExtent);
      await tester.pump();
      final pageBox = tester.getRect(page);
      await tester.dragFrom(
        Offset(pageBox.center.dx, pageBox.top + 165),
        const Offset(0, 360),
      );
      await _pumpUntil(tester, () => fixture.source.chaptersCalls == 2);
      expect(fixture.source.detailsCalls, 2);
      final during = dockState();

      blocked.completeError(StateError('fixture chapter refresh failed'));
      await tester.pumpAndSettle();
      final retry = find.text('Retry');
      await tester.scrollUntilVisible(retry, 150, scrollable: scroll);
      await tester.pumpAndSettle();
      expect(retry.hitTestable(), findsOneWidget);
      expect(tester.state<ScrollableState>(scroll), same(scrollHost));
      expect(ModalRoute.of(tester.element(screen)), same(route));
      const released = (dock: false, action: false, reservedSpace: false);
      expect((during, dockState()), (released, released));

      oldRead(); // A key action queued before the chapter list was removed.
      await tester.pump();
      expect(fixture.progress.get('m1', '1'), isNull);
      expect(tester.takeException(), isNull);

      const replacement = MangaChapter(
        id: 'replacement',
        mangaId: 'm1',
        url: 'chapter://replacement',
        name: 'Replacement chapter',
        number: 7,
      );
      fixture.source
        ..chaptersGate = null
        .._replacementChapters = [replacement];
      await tester.tap(retry.hitTestable());
      final newRow = find.byKey(
        const ValueKey('manga-chapter-row-replacement'),
      );
      await _pumpUntil(tester, () => newRow.evaluate().isNotEmpty);
      await Scrollable.ensureVisible(tester.element(newRow), alignment: .25);
      await tester.pumpAndSettle();
      expect(
        (fixture.source.detailsCalls, fixture.source.chaptersCalls),
        (3, 3),
      );
      expect(dockState(), released);
      expect(tester.widget<MangaChapterRow>(newRow).selected, isFalse);
      await tester.longPress(newRow.hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('Selected: 1'), findsOneWidget);

      oldRead();
      await tester.pump();
      expect(fixture.progress.get('m1', replacement.id), isNull);
      expect(tester.widget<MangaChapterRow>(newRow).selected, isTrue);
      await tester.tap(markRead.hitTestable());
      await tester.pumpAndSettle();
      expect(fixture.progress.get('m1', '1'), isNull);
      expect(fixture.progress.get('m1', replacement.id)?.isRead, isTrue);
      expect(dockState(), released);
      expect(
        (fixture.source.detailsCalls, fixture.source.chaptersCalls),
        (3, 3),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'chapter selection controls stay pinned while the manga page scrolls',
    (tester) async {
      _usePhoneWindow(tester);
      await tester.pumpWidget(_app(_MangaProvider(chapterCount: 200)));
      await _pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey<String>('manga-details-wide'))
            .evaluate()
            .isNotEmpty,
        reason: 'the manga page did not appear',
      );

      final page = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey<String>('manga-chapters-toggle')),
        200,
        scrollable: page,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('manga-chapters-toggle')),
      );
      await _pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey<String>('manga-chapter-search'))
            .evaluate()
            .isNotEmpty,
        reason: 'opening chapters did not reveal chapter tools',
      );
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey<String>('manga-chapter-search')),
        200,
        scrollable: page,
      );
      for (
        var i = 0;
        i < 6 && find.byType(MangaChapterRow).evaluate().isEmpty;
        i++
      ) {
        await tester.drag(page, const Offset(0, -140));
        await tester.pumpAndSettle();
      }
      final visibleRow = find.byType(MangaChapterRow).first;
      expect(visibleRow, findsOneWidget);
      await tester.longPress(visibleRow);
      await tester.pumpAndSettle();
      expect(find.text('تم تحديد 1'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('manga-selection-bottom-bar')),
        findsOneWidget,
      );
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
      expect(scaffold.bottomNavigationBar, isNotNull);

      final addable = find
          .byWidgetPredicate(
            (widget) => widget is MangaChapterRow && !widget.selected,
          )
          .hitTestable();
      final candidateKey = tester.widget<MangaChapterRow>(addable.first).key!;
      final candidate = find.byKey(candidateKey);
      var pageBuilds = 0;
      var rowBuilds = 0;
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.widget is MangaDetailsScreen) pageBuilds++;
        if (element.widget is MangaChapterRow) rowBuilds++;
      };
      try {
        for (var i = 0; i < 8; i++) {
          expect(candidate.hitTestable(), findsOneWidget);
          await tester.tap(candidate.hitTestable());
          await tester.pumpAndSettle();
          expect(find.text('تم تحديد ${i.isEven ? 2 : 1}'), findsOneWidget);
        }
      } finally {
        debugOnRebuildDirtyWidget = null;
      }
      debugPrint(
        'DETAILS0234 manga page rebuilds during eight selection updates=$pageBuilds',
      );
      const stock = bool.fromEnvironment('AW_CYCLE0234_STOCK');
      expect(pageBuilds, stock ? 8 : 0);
      if (const bool.fromEnvironment('AW_CYCLE0239_INSTRUMENTED')) {
        const before = bool.fromEnvironment('AW_CYCLE0239_STOCK');
        debugPrint('DETAILS0239 mounted Manga row builds=$rowBuilds');
        expect(rowBuilds, before ? greaterThan(8) : 8);
      }

      await tester.drag(page, const Offset(0, -400));
      await tester.pumpAndSettle();

      final selectionLabel = find.text('تم تحديد 1');
      expect(selectionLabel, findsOneWidget);
      expect(
        tester.getCenter(selectionLabel).dy,
        greaterThan(tester.view.physicalSize.height * 0.75),
      );
    },
  );

  testWidgets(
    'a long manga on a wide window builds only the chapters in view',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_app(_MangaProvider(chapterCount: 1500)));
      await _pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey<String>('manga-details-wide'))
            .evaluate()
            .isNotEmpty,
        reason: 'the wide page did not appear',
      );
      final page = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey<String>('manga-chapters-toggle')),
        200,
        scrollable: page,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('manga-chapters-toggle')),
      );
      await _pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey<String>('manga-chapter-search'))
            .evaluate()
            .isNotEmpty,
        reason: 'opening chapters did not reveal the search launcher',
      );
      // Down to the chapters, and a screen into them.
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey<String>('manga-chapter-search')),
        200,
        scrollable: page,
      );
      await tester.drag(page, const Offset(0, -600));
      await tester.pumpAndSettle();

      final built = find.byType(MangaChapterRow).evaluate().length;
      expect(built, greaterThan(0));
      // A screenful, not all fifteen hundred.
      expect(built, lessThan(60));

      // "Go to" still reaches a chapter far from any built row.
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey<String>('manga-chapter-search')),
        -200,
        scrollable: page,
      );
      await tester.tap(
        find
            .byKey(const ValueKey<String>('manga-chapter-search'))
            .hitTestable(),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey<String>('manga-chapter-go-to')),
        '1200',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('manga-chapter-row-1200')),
        findsOneWidget,
      );
      expect(
        tester
            .getRect(
              find.byKey(const ValueKey<String>('manga-chapter-row-1200')),
            )
            .overlaps(Offset.zero & tester.view.physicalSize),
        isTrue,
      );
    },
  );

  testWidgets(
    'phone shows reference data from details before opening chapters',
    (tester) async {
      _usePhoneWindow(tester);
      final provider = _MangaProvider(
        referenceData: const {
          'malId': '42',
          'awMalScore': '8.7',
          'awAniListScore': '86',
          'awOtherNames': 'اسم بديل',
        },
      );
      await tester.pumpWidget(_app(provider));
      await _pumpUntil(tester, () => provider.detailsFinished);
      // Both source ratings are visible beside the initial poster, not in
      // secondary panels below the information section.
      final mal = find.byKey(const ValueKey('manga-rating-mal'));
      final aniList = find.byKey(const ValueKey('manga-rating-anilist'));
      final info = find.byKey(const ValueKey('details-hero-info'));
      expect(find.descendant(of: info, matching: mal), findsOneWidget);
      expect(find.descendant(of: info, matching: aniList), findsOneWidget);
      final poster = tester.getRect(
        find.byKey(const ValueKey('details-hero-poster')),
      );
      for (final finder in [mal, aniList]) {
        final rect = tester.getRect(finder);
        expect(rect.right, lessThan(poster.left));
        expect(rect.center.dy, inInclusiveRange(poster.top, poster.bottom));
        expect(finder.hitTestable(), findsOneWidget);
      }
      final names = find.byKey(const ValueKey('manga-other-names'));
      // A lazy sliver can be built just beyond the viewport; scroll like
      // the reader until the expansion header can actually receive a tap.
      final header = find.text('أسماء أخرى').hitTestable();
      final page = find.byType(Scrollable).first;
      for (var i = 0; i < 10 && header.evaluate().isEmpty; i++) {
        await tester.drag(page, const Offset(0, -180));
        await tester.pumpAndSettle();
      }
      expect(names, findsOneWidget);
      expect(header, findsOneWidget);
      expect(find.textContaining('عدد المصوّتين'), findsNothing);
      expect(find.text('اسم بديل'), findsOneWidget);
      await tester.tap(header);
      await tester.pumpAndSettle();
      expect(find.text('اسم بديل'), findsNothing);
      expect(provider.detailsCalls, 1);
      expect(provider.chaptersCalls, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('other names do not read or overwrite the page scroll offset', (
    tester,
  ) async {
    _usePhoneWindow(tester);
    final details = Completer<void>();
    final provider = _MangaProvider(
      referenceData: const {'awOtherNames': 'اسم بديل'},
      detailsGate: details.future,
    );
    await tester.pumpWidget(_app(provider));
    final page = tester.element(find.byType(CustomScrollView));
    final bucket = PageStorage.of(page);
    // The page can store its position before the asynchronously loaded names
    // panel mounts. ExpansionTile restores a bool, not this scroll offset.
    bucket.writeState(page, 80.0);
    details.complete();
    await _pumpUntil(tester, () => provider.detailsFinished);
    expect(tester.takeException(), isNull);

    final header = find.text('أسماء أخرى');
    await tester.ensureVisible(header);
    await tester.pumpAndSettle();
    final offset = bucket.readState(page);
    expect(offset, isA<double>());
    expect(find.text('اسم بديل'), findsOneWidget);
    await tester.tap(header);
    await tester.pumpAndSettle();
    expect(find.text('اسم بديل'), findsNothing);
    expect(bucket.readState(page), offset);
    await tester.tap(header);
    await tester.pumpAndSettle();
    expect(find.text('اسم بديل'), findsOneWidget);
    expect(bucket.readState(page), offset);
    expect(tester.takeException(), isNull);
  });

  testWidgets('chapter search ignores stale expansion state in page storage', (
    tester,
  ) async {
    _usePhoneWindow(tester);
    final provider = _MangaProvider(chapterCount: 22);
    await tester.pumpWidget(_app(provider));
    await _pumpUntil(tester, () => provider.detailsFinished);
    final page = tester.element(find.byType(CustomScrollView));
    final toggle = find.byKey(const ValueKey<String>('manga-chapters-toggle'));
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    // The old names panel wrote its expansion bool into this same page slot.
    PageStorage.of(page).writeState(page, true);
    await tester.tap(toggle);
    await _pumpUntil(tester, () => provider.chaptersCalls > 0);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final launcher = find.byKey(const ValueKey<String>('manga-chapter-search'));
    await tester.ensureVisible(launcher);
    await tester.tap(launcher.hitTestable());
    await tester.pumpAndSettle();
    final search = find.byKey(const ValueKey<String>('manga-chapter-go-to'));
    await tester.enterText(search, '١٢');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('manga-chapter-row-12')), findsOneWidget);
    expect(find.byKey(const ValueKey('manga-chapter-row-13')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
