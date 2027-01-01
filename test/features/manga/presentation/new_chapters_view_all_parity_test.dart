import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_section_header.dart';
import 'package:animewitcher/features/home/presentation/widgets/latest_manga_chapters_section.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/manga/presentation/manga_details_screen.dart';
import 'package:animewitcher/features/manga/presentation/manga_home_screen.dart';
import 'package:animewitcher/features/manga/presentation/manga_view_all_screen.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/paged_rail.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

const _recentIndex = 'fixture_chapters_live';
const _shelfLimit = 7;
const _shelfShot = ValueKey<String>('new-chapters-shelf-fixture');
const _mangaPreviewPrefix =
    'projects/animewitcher-1c66d/databases/(default)/documents/manga_list';
const _mangaPreviewFields = {
  'name',
  'manga_name',
  'title',
  'english_title',
  'englishTitle',
  'name_english',
  'manga_name_english',
  'details.english_title',
  'details.englishTitle',
  'details.name_english',
  'details.manga_name_english',
  'story',
  'story_ar',
  'details.story',
  'tags',
  'poster.large',
  'poster.medium',
  'poster.small',
  'poster.url',
  'poster.uri',
  'image',
  'poster_uri',
  'posterUrl',
  'poster_url',
  'cover_uri',
  'coverUrl',
  'mal_id',
  'malId',
  'aniList_id',
  'anilist_id',
  'anilistId',
};

int? _previewMangaNumber(Object? name) {
  if (name is! String || !name.startsWith('$_mangaPreviewPrefix/m')) {
    return null;
  }
  final number = int.tryParse(name.substring(_mangaPreviewPrefix.length + 2));
  if (number == null ||
      number < 1 ||
      number > 200 ||
      name != '$_mangaPreviewPrefix/m$number') {
    return null;
  }
  return number;
}

const _fields = <String, Object>{
  'sections': {
    'arrayValue': {
      'values': [
        {
          'mapValue': {
            'fields': {
              'enabled': {'booleanValue': true},
              'title': {'stringValue': 'فصول جديدة'},
              'type': {'stringValue': 'manga_recent'},
              'index_name': {'stringValue': _recentIndex},
              'hits_per_page': {'integerValue': '7'},
            },
          },
        },
      ],
    },
  },
};

String _mangaName(int number) => switch (number) {
  1 => 'Zulu first',
  2 => 'Alpha second',
  _ => 'Manga $number',
};

class _Catalogue {
  _Catalogue({
    this.failFirstFullFetch = false,
    this.includeRecentSection = true,
  }) {
    dio.interceptors.add(InterceptorsWrapper(onRequest: _intercept));
  }

  final dio = Dio();
  final bool failFirstFullFetch;
  final bool includeRecentSection;
  final fullFeedGate = Completer<void>();
  int homeSectionReads = 0;
  final searches = <Map<String, String>>[];
  final unexpectedPaths = <String>[];
  final previewBatches = <List<int>>[];

  Set<int> get warmedManga => previewBatches.expand((batch) => batch).toSet();

  void expectVisiblePreviewWarmup({required bool jumpedToEnd}) {
    expect(previewBatches, isNotEmpty);
    // Each successful public metadata read is cached, including when a
    // previously painted card appears in the compact shelf or View All.
    expect(
      warmedManga,
      hasLength(previewBatches.fold<int>(0, (n, batch) => n + batch.length)),
    );
    expect(warmedManga, containsAll([1, 2]));
    // This test paints the initial viewport, then optionally jumps to the
    // final one. The 200-item chapter feed must never warm its unseen middle.
    expect(
      warmedManga,
      everyElement(
        predicate<int>(
          (number) => number <= 24 || (jumpedToEnd && number >= 176),
          'a title from the painted end of the fixture feed',
        ),
      ),
    );
    if (jumpedToEnd) {
      expect(warmedManga.any((number) => number >= 185), isTrue);
    }
  }
  static const _publishedSeconds = 1789916400;

  Future<void> _intercept(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    void resolve(Map<String, Object> data) => handler.resolve(
      Response<dynamic>(requestOptions: options, statusCode: 200, data: data),
    );

    if (options.uri.path.endsWith('/Settings/home_sections2')) {
      homeSectionReads++;
      resolve({
        'fields': includeRecentSection
            ? _fields
            : {
                'sections': {
                  'arrayValue': {'values': <Object>[]},
                },
              },
      });
      return;
    }
    if (options.uri.path.endsWith('/Settings/constants')) {
      resolve({
        'fields': {
          'search_settings': {
            'mapValue': {
              'fields': {
                'app_id_v3': {'stringValue': 'MOCKAPP'},
                'api_key': {'stringValue': 'fixture-only-search-key'},
                'is_search_active': {'booleanValue': true},
              },
            },
          },
        },
      });
      return;
    }
    if (options.uri.host == 'firestore.googleapis.com' &&
        options.uri.path ==
            '/v1/projects/animewitcher-1c66d/databases/(default)/documents:batchGet') {
      final body = options.data;
      final names = body is Map ? body['documents'] : null;
      final mask = body is Map ? body['mask'] : null;
      final fields = mask is Map ? mask['fieldPaths'] : null;
      // Model only the exact, bounded native manga preview read. A full
      // document fetch, another collection, chapter data, or any separate
      // unexpected request is still a failure, even if it is swallowed by
      // the app's speculative network path.
      final valid = options.method == 'POST' &&
          options.responseType == ResponseType.plain &&
          body is Map &&
          body.length == 2 &&
          names is List &&
          names.isNotEmpty &&
          names.length <= 12 &&
          names.toSet().length == names.length &&
          names.every((name) => _previewMangaNumber(name) != null) &&
          mask is Map &&
          mask.length == 1 &&
          fields is List &&
          fields.length == _mangaPreviewFields.length &&
          fields.toSet().containsAll(_mangaPreviewFields);
      if (valid && names is List) {
        final ids = names.map((name) => _previewMangaNumber(name)!).toList();
        previewBatches.add(ids);
        handler.resolve(
          Response<dynamic>(
            requestOptions: options,
            statusCode: 200,
            data: jsonEncode([
              for (final id in ids)
                {
                  'found': {
                    'name': '$_mangaPreviewPrefix/m$id',
                    'fields': {
                      'name': {'stringValue': _mangaName(id)},
                      'story': {'stringValue': 'Preview of manga $id'},
                      'tags': {
                        'arrayValue': {
                          'values': [
                            {'stringValue': 'Fantasy'},
                          ],
                        },
                      },
                    },
                  },
                },
            ]),
          ),
        );
        return;
      }
    }
    if (options.uri.path.endsWith('/indexes/$_recentIndex/query')) {
      final request = Uri.splitQueryString(
        (options.data as Map)['params'].toString(),
      );
      searches.add(request);
      final limit = int.parse(request['hitsPerPage']!);
      final page = int.parse(request['page']!);
      if (limit == 200) {
        await fullFeedGate.future;
        if (failFirstFullFetch &&
            searches.where((q) => q['hitsPerPage'] == '200').length == 1) {
          resolve({'message': 'fixture feed unavailable'});
          return;
        }
      }
      resolve({
        'hits': [
          for (
            int n = page * limit + 1;
            n <= (page + 1) * limit && n <= 205;
            n++
          )
            {
              'objectID': 'chapter-$n',
              'manga_id': 'm$n',
              'manga_name': _mangaName(n),
              'chapter_id': '$n',
              'chapter_name': 'الفصل $n',
              'date': n == 1
                  ? {'_seconds': _publishedSeconds}
                  : (_publishedSeconds + n * 3600) * 1000,
              'type': 'مانهوا',
            },
        ],
        'page': page,
        'nbPages': (205 / limit).ceil(),
        'nbHits': 205,
      });
      return;
    }
    unexpectedPaths.add(options.uri.path);
    handler.reject(
      DioException(
        requestOptions: options,
        type: DioExceptionType.connectionError,
        error: 'Unexpected fixture request',
      ),
    );
  }
}

class _Native extends AnimeWitcherNativeProvider {
  _Native(Dio dio, StorageService storage)
    : super(dio, SettingsRepository(storage));

  // Only the unrelated Home shelves are stubbed. Both new-chapter methods
  // are inherited from the real provider and execute against the Dio fixture.
  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => const {};

  @override
  Future<MultimediaItem> getMangaDetails(String url) async {
    final id = Uri.parse(url).pathSegments.last;
    return MultimediaItem(
      title: _mangaName(int.parse(id.substring(1))),
      url: url,
      posterUrl: '',
      contentType: MultimediaContentType.manga,
      provider: packageName,
      syncData: {'mangaId': id},
    );
  }

  @override
  Future<ProviderMediaPage> searchMangaPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async => const ProviderMediaPage(items: [], nextOffset: 0, hasMore: false);

  @override
  Future<ProviderNewsPage> getHomeNewsPage({
    int offset = 0,
    int limit = 10,
  }) async => const ProviderNewsPage(items: [], nextOffset: 0, hasMore: false);
}

class _Registry extends ExtensionManager {
  _Registry(this.source);

  final AnimeWitcherProvider source;

  @override
  List<AnimeWitcherProvider> build() => [source];
}

class _Guest extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

class _EmptyHistory extends ContinueWatchingNotifier {
  @override
  List<HistoryItem> build() => const [];
}

final _feed = find.byType(MangaViewAllScreen<MangaLatestChapter>);

Finder _feedCard(String title) => find.descendant(
  of: _feed,
  matching: find.byWidgetPredicate(
    (widget) =>
        widget is LatestMangaChapterCard && widget.entry.manga.title == title,
  ),
);

Finder _feedText(String label) =>
    find.descendant(of: _feed, matching: find.text(label));

Future<void> _openNewChapters(
  WidgetTester tester,
  _Catalogue fixture, {
  required bool mangaTab,
  Locale locale = const Locale('ar'),
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final interval = VisibilityDetectorController.instance.updateInterval;
  VisibilityDetectorController.instance.updateInterval = Duration.zero;
  addTearDown(() {
    VisibilityDetectorController.instance.updateInterval = interval;
    fixture.dio.close(force: true);
  });
  final storage = MemoryStorageService();
  final source = _Native(fixture.dio, storage);
  final details = <MangaDetailsRouteExtra>[];
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) =>
            mangaTab ? const MangaHomeScreen() : const HomeScreen(),
      ),
      GoRoute(
        path: '/manga-details',
        pageBuilder: (context, state) {
          final extra = state.extra! as MangaDetailsRouteExtra;
          details.add(extra);
          return MangaDetailsRoute($extra: extra).buildPage(context, state);
        },
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        extensionManagerProvider.overrideWith(() => _Registry(source)),
        activeProviderProvider.overrideWithValue(source),
        animeWitcherAccountControllerProvider.overrideWith(_Guest.new),
        continueWatchingProvider.overrideWith(_EmptyHistory.new),
        mangaHasOwnTabProvider.overrideWithValue(mangaTab),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
      child: RepaintBoundary(
        key: _shelfShot,
        child: MaterialApp.router(
          routerConfig: router,
          debugShowCheckedModeBanner: false,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createDarkTheme(null),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final shelf = find.byType(LatestMangaChaptersSection);
  expect(
    tester.widget<LatestMangaChaptersSection>(shelf).items,
    hasLength(_shelfLimit),
  );
  expect(fixture.searches.map((q) => (q['page'], q['hitsPerPage'])), [
    ('0', '$_shelfLimit'),
  ]);
  final seeAll = find.descendant(
    of: shelf,
    matching: find.byType(HomeViewAllButton),
  );
  await tester.ensureVisible(seeAll);
  await tester.pump();
  Finder compactChapter(String id) => find.descendant(
    of: shelf,
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is LatestMangaChapterCard && widget.entry.chapter.id == id,
    ),
  );
  final first = compactChapter('1').hitTestable();
  final second = compactChapter('2').hitTestable();
  expect(first, findsOneWidget);
  expect(second, findsOneWidget);
  final english = locale.languageCode == 'en';
  final scope = mangaTab ? 'manga' : 'home';
  final rail = find.descendant(of: shelf, matching: find.byType(PagedRail));
  final position = tester.widget<PagedRail>(rail).controller!.position;
  final badge = find.descendant(
    of: first,
    matching: find.text(english ? 'Chapter 1' : 'الفصل 1'),
  );
  expect(badge, findsOneWidget);
  expect(
    tester.renderObject<RenderParagraph>(badge).textDirection,
    english ? TextDirection.ltr : TextDirection.rtl,
    reason: 'English chapter captions keep their own natural text direction.',
  );
  await captureArabicSurface(
    tester,
    _shelfShot,
    'new-chapters-shelf-$scope-${locale.languageCode}',
  );
  final header = find.descendant(
    of: shelf,
    matching: find.byType(HomeSectionHeader),
  );
  final title = find
      .descendant(
        of: header,
        matching: find.text(english ? 'New chapters' : 'فصول جديدة'),
      )
      .hitTestable();
  final accent = find.descendant(
    of: header,
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is Container &&
          widget.constraints?.maxHeight == 3 &&
          widget.decoration is BoxDecoration,
    ),
  );
  expect(title, findsOneWidget);
  expect(seeAll.hitTestable(), findsOneWidget);
  final titleBox = tester.getRect(title);
  final actionBox = tester.getRect(seeAll);
  final accentBox = tester.getRect(accent);
  debugPrint(
    'New chapters $scope ${locale.languageCode}: axis=${position.axisDirection}, '
    'title=${titleBox.center.dx}, action=${actionBox.center.dx}, '
    'accent=${accentBox.right}, first=${tester.getCenter(first).dx}, '
    'second=${tester.getCenter(second).dx}',
  );
  expect(
    titleBox.left,
    greaterThan(actionBox.right),
    reason: 'The heading and its action follow the surrounding RTL shelves.',
  );
  expect(accentBox.right, closeTo(titleBox.right, .5));
  expect(
    tester.getCenter(first).dx,
    greaterThan(tester.getCenter(second).dx),
    reason: 'New Chapters starts at the right even in English; do not reverse the data.',
  );
  expect(position.axisDirection, AxisDirection.left);
  expect(
    tester
        .widget<LatestMangaChaptersSection>(shelf)
        .items
        .map((entry) => entry.chapter.id),
    [for (var index = 1; index <= _shelfLimit; index++) '$index'],
  );

  await tester.drag(rail, const Offset(155, 0));
  await tester.pumpAndSettle();
  final anchor = position.pixels;
  expect(anchor, greaterThan(0), reason: 'Dragging right reveals older cards.');
  final actual = second.evaluate().isNotEmpty
      ? second
      : compactChapter('3').hitTestable();
  final expected = tester.widget<LatestMangaChapterCard>(actual).entry;
  await tester.tap(actual);
  await tester.pumpAndSettle();
  expect(find.byType(MangaDetailsScreen), findsOneWidget);
  expect(details.map((route) => route.item.url).toSet(), {expected.manga.url});
  expect(details.last.item.syncData?['mangaId'], expected.chapter.mangaId);
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  expect(find.byType(MangaDetailsScreen), findsNothing);
  expect(tester.widget<PagedRail>(rail).controller!.position, same(position));
  expect(position.pixels, closeTo(anchor, .5));
  expect(fixture.searches, hasLength(1));
  expect(
    fixture.warmedManga,
    everyElement(inInclusiveRange(1, _shelfLimit)),
    reason: 'Opening a chapter from the compact shelf must not warm the full feed.',
  );

  await tester.tap(seeAll);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  expect(_feed, findsOneWidget);
}

void main() {
  setUpAll(loadArabicSurfaceFonts);
  test(
    'missing New Chapters section does not query another catalogue',
    () async {
      final fixture = _Catalogue(includeRecentSection: false);
      addTearDown(() => fixture.dio.close(force: true));
      final source = _Native(fixture.dio, MemoryStorageService());
      await expectLater(source.getLatestMangaViewAllPage(), throwsStateError);
      expect(fixture.homeSectionReads, 1);
      expect(fixture.searches, isEmpty);
      expect(fixture.unexpectedPaths, isEmpty);
    },
  );

  test('a native View All append is terminal without any request', () async {
    final fixture = _Catalogue();
    addTearDown(() => fixture.dio.close(force: true));
    final source = _Native(fixture.dio, MemoryStorageService());
    final page = await source.getLatestMangaViewAllPage(offset: 200);
    expect(page.items, isEmpty);
    expect(page.nextOffset, 200);
    expect(page.hasMore, isFalse);
    expect(fixture.homeSectionReads, 0);
    expect(fixture.searches, isEmpty);
  });

  for (final (mangaTab, language) in [
    (false, 'ar'),
    (false, 'en'),
    (true, 'ar'),
    (true, 'en'),
  ]) {
    final entry = mangaTab ? 'Manga tab' : 'Home';
    final rtl = language == 'ar';
    testWidgets(
      '$entry New Chapters View All lays out the original feed once ($language)',
      (tester) async {
        final fixture = _Catalogue();
        await _openNewChapters(
          tester,
          fixture,
          mangaTab: mangaTab,
          locale: Locale(language),
        );
        expect(
          fixture.searches.map((q) => (q['page'], q['hitsPerPage'])),
          [('0', '$_shelfLimit'), ('0', '200')],
          reason: 'Opening View All must not reuse the seven-item rail limit.',
        );
        final fullRequest = fixture.searches.last;
        expect(fullRequest['query'], '');
        expect(
          jsonDecode(fullRequest['attributesToRetrieve']!),
          unorderedEquals([
            'objectID',
            'manga_id',
            'manga_name',
            'chapter_id',
            'chapter_name',
            'poster_url',
            'poster_url_aniList',
            'date',
            'type',
            'title',
          ]),
        );
        expect(
          find.descendant(of: _feed, matching: find.byType(AnimePosterShimmer)),
          findsWidgets,
        );
        expect(_feedCard('Zulu first'), findsNothing); // route is still loading
        fixture.fullFeedGate.complete();
        await tester.pumpAndSettle();
        final first = _feedCard('Zulu first');
        final second = _feedCard('Alpha second');
        expect(first.hitTestable(), findsOneWidget);
        expect(second.hitTestable(), findsOneWidget);
        final firstCenter = tester.getCenter(first);
        final secondCenter = tester.getCenter(second);
        debugPrint(
          '$entry New Chapters $language: $firstCenter, $secondCenter',
        );
        expect(firstCenter.dy, closeTo(secondCenter.dy, 0.1));
        expect(
          firstCenter.dx,
          rtl ? greaterThan(secondCenter.dx) : lessThan(secondCenter.dx),
          reason: 'The first two source items should follow $language order.',
        );
        final firstCard = tester.widget<LatestMangaChapterCard>(first);
        expect(firstCard.entry.chapter.id, '1');
        expect(
          tester.widget<LatestMangaChapterCard>(second).entry.chapter.id,
          '2',
        );
        expect(
          firstCard.entry.chapter.publishedAt?.millisecondsSinceEpoch,
          _Catalogue._publishedSeconds * 1000,
        );
        expect(_feedText(rtl ? 'الفصل 1' : 'Chapter 1'), findsOneWidget);
        final grid = find.descendant(
          of: _feed,
          matching: find.byType(CustomScrollView),
        );
        final controller = tester.widget<CustomScrollView>(grid).controller!;
        controller.jumpTo(controller.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(_feedCard('Manga 200'), findsOneWidget);
        expect(_feedCard('Manga 201'), findsNothing);
        expect(fixture.searches, hasLength(2));

        await tester.tap(
          find.descendant(of: _feed, matching: find.byType(AppBackButton)),
        );
        await tester.pumpAndSettle();
        final shelf = find.byType(LatestMangaChaptersSection);
        expect(
          tester.widget<LatestMangaChaptersSection>(shelf).items,
          hasLength(_shelfLimit),
        );
        expect(fixture.searches, hasLength(2));
        fixture.expectVisiblePreviewWarmup(jumpedToEnd: true);
        expect(fixture.unexpectedPaths, isEmpty);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('a failed English full feed still offers an explicit retry', (
    tester,
  ) async {
    final fixture = _Catalogue(failFirstFullFetch: true);
    await _openNewChapters(
      tester,
      fixture,
      mangaTab: true,
      locale: const Locale('en'),
    );
    fixture.fullFeedGate.complete();
    await tester.pumpAndSettle();
    expect(_feedText('New chapters'), findsOneWidget);
    expect(_feedText('Retry'), findsOneWidget);
    expect(fixture.searches.map((q) => q['hitsPerPage']), ['7', '200']);
    await tester.tap(_feedText('Retry'));
    await tester.pumpAndSettle();
    expect(_feedCard('Zulu first'), findsOneWidget);
    expect(_feedText('Chapter 1'), findsOneWidget);
    expect(_feedText('Retry'), findsNothing);
    expect(fixture.searches.map((q) => (q['page'], q['hitsPerPage'])), [
      ('0', '7'),
      ('0', '200'),
      ('0', '200'),
    ]);
    fixture.expectVisiblePreviewWarmup(jumpedToEnd: false);
    expect(fixture.unexpectedPaths, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
