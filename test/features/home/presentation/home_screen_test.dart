import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/widgets/m3_feedback_pill.dart';
import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/latest_episodes_provider.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_carousel.dart';
import 'package:animewitcher/features/home/presentation/widgets/media_horizontal_list.dart';
import 'package:animewitcher/features/home/presentation/widgets/latest_manga_chapters_section.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_section_header.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_section.dart';
import 'package:animewitcher/features/news/presentation/news_list_screen.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/search/data/mal_rankings.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../support/test_fonts.dart';
import '../../../support/debug_shots.dart';
import '../../../support/memory_storage_service.dart';

const _brokenChapterId = 'RxOiaLyVTBIUObsclHrw';

MultimediaItem _item(String title, {String? catalogType}) {
  return MultimediaItem(
    title: title,
    url: 'https://example.test/watch/$title',
    posterUrl: '',
    catalogType: catalogType,
  );
}

class _FakeHomeSource extends AnimeWitcherNativeProvider {
  _FakeHomeSource() : super(Dio(), SettingsRepository(MemoryStorageService()));

  @override
  String get packageName => 'fake.home';

  @override
  String get name => 'Fake';

  @override
  String get mainUrl => 'https://example.test';

  @override
  String get version => '1';

  @override
  List<String> get languages => const <String>['ar'];

  @override
  Set<ProviderType> get supportedTypes => const {
    ProviderType.anime,
    ProviderType.manga,
  };

  @override
  Future<ProviderNewsPage> getHomeNewsPage({
    int offset = 0,
    int limit = 10,
  }) async => const ProviderNewsPage(items: [], nextOffset: 0, hasMore: false);

  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) async {
    return MangaLatestChapterPage(
      items: <MangaLatestChapter>[
        MangaLatestChapter(
          manga: MultimediaItem(
            title: 'Latest Manga',
            url: 'https://animewitcher.com/manga/latest',
            posterUrl: 'https://example.test/latest-manga.jpg',
            contentType: MultimediaContentType.manga,
            provider: packageName,
          ),
          chapter: const MangaChapter(
            id: '44',
            mangaId: 'latest',
            url: 'https://mangalik.net/manga/latest/chapter-44/',
            name: 'الفصل 44',
            number: 44,
          ),
        ),
      ],
      nextOffset: 1,
      hasMore: false,
    );
  }

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async {
    return <String, List<MultimediaItem>>{
      'Trending': <MultimediaItem>[_item('Hero Show')],
      'الحلقات الجديدة': <MultimediaItem>[_item('Episode Show')],
      'فصول جديدة': <MultimediaItem>[
        _item(_brokenChapterId, catalogType: 'مانهوا'),
        _item('zQY3tAdwWaVZ5O31zMVd', catalogType: 'مانهوا'),
        _item('ggsM4RzcTrOWXpJudOnj', catalogType: 'مانهوا'),
      ],
      'آخر الأعمال المضافة': <MultimediaItem>[_item('Added Show')],
    };
  }

  @override
  Future<MapEntry<String, List<MultimediaItem>>> getLatestHomeEpisodes() async {
    const title = 'الحلقات الجديدة';
    return MapEntry(title, (await getHome())[title]!);
  }

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async {
    return const <MultimediaItem>[];
  }

  @override
  Future<MultimediaItem> getDetails(String url) async {
    return MultimediaItem(title: 'Details', url: url, posterUrl: '');
  }

  @override
  Future<List<StreamResult>> loadStreams(String url) async {
    return const <StreamResult>[];
  }
}

final class _ObservedRailMap extends MapBase<String, List<MultimediaItem>> {
  _ObservedRailMap(int count)
    : data = {
        'Trending': [_item('Hero Show')],
        'Animation most watched': [_item('Most Watched')],
        for (var rail = 0; rail < count; rail++)
          'Catalog rail $rail': [
            for (var item = 0; item < 14; item++)
              _item('Rail $rail item $item'),
          ],
      };

  final Map<String, List<MultimediaItem>> data;
  final reads = <String, int>{};

  @override
  Iterable<String> get keys => data.keys;

  @override
  List<MultimediaItem>? operator [](Object? key) {
    if (key is String && key.startsWith('Catalog rail ')) {
      reads.update(key, (count) => count + 1, ifAbsent: () => 1);
    }
    return data[key];
  }

  @override
  void operator []=(String key, List<MultimediaItem> value) =>
      throw UnsupportedError('Fixture uses immutable snapshots');
  @override
  void clear() => throw UnsupportedError('Fixture uses immutable snapshots');
  @override
  List<MultimediaItem>? remove(Object? key) =>
      throw UnsupportedError('Fixture uses immutable snapshots');
}

final class _ObservedRailSource extends _FakeHomeSource {
  _ObservedRailSource(int count) : catalogue = _ObservedRailMap(count);
  final _ObservedRailMap catalogue;
  final news = Completer<ProviderNewsPage>();
  int newsRequests = 0;

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => catalogue;

  @override
  Future<ProviderNewsPage> getHomeNewsPage({int offset = 0, int limit = 10}) {
    newsRequests++;
    return news.future;
  }
}

final class _RefreshingNewsSource extends _FakeHomeSource {
  final newsRequests = <Completer<ProviderNewsPage>>[];
  final catalogues = <_ObservedRailMap>[];

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async {
    // Match the native/external apps: actual refreshes produce a new
    // catalogue map. Only the later news arrival retains that new map.
    final catalogue = _ObservedRailMap(8);
    catalogues.add(catalogue);
    return catalogue;
  }

  @override
  Future<ProviderNewsPage> getHomeNewsPage({int offset = 0, int limit = 10}) {
    final request = Completer<ProviderNewsPage>();
    newsRequests.add(request);
    return request.future;
  }

  @override
  Future<ProviderNewsPage> getNewsPage({int offset = 0, int limit = 20}) async {
    return const ProviderNewsPage(items: [], nextOffset: 0, hasMore: false);
  }

  void finishNews(String? title) {
    newsRequests.last.complete(
      ProviderNewsPage(
        items: [
          if (title != null)
            NewsItem(id: 'same-news-id', title: title, imageUrl: ''),
        ],
        nextOffset: title == null ? 0 : 1,
        hasMore: false,
      ),
    );
  }
}

class _CapabilityProbeSource extends _FakeHomeSource {
  _CapabilityProbeSource(this.packageName);

  @override
  final String packageName;

  @override
  String get name => packageName;

  int capabilityReads = 0;
  int latestRequests = 0;

  @override
  Set<ProviderType> get supportedTypes {
    capabilityReads++;
    return const {ProviderType.anime};
  }

  @override
  Future<MapEntry<String, List<MultimediaItem>>> getLatestHomeEpisodes() async {
    latestRequests++;
    return MapEntry('الحلقات الجديدة', [_item('Secondary $packageName')]);
  }
}

class _HeldNativeHome extends _FakeHomeSource {
  final release = Completer<void>();
  int calls = 0;

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async {
    calls++;
    await release.future;
    return super.getHome();
  }
}

class _HeldSecondaryEpisodes extends _CapabilityProbeSource {
  _HeldSecondaryEpisodes(super.packageName);

  final release = Completer<void>();

  @override
  Future<MapEntry<String, List<MultimediaItem>>> getLatestHomeEpisodes() async {
    latestRequests++;
    await release.future;
    return MapEntry('الحلقات الجديدة', [_item('Secondary $packageName')]);
  }
}

class _EmptyContinueWatching extends ContinueWatchingNotifier {
  @override
  List<HistoryItem> build() => const <HistoryItem>[];

  @override
  Future<void> refreshFromServer() async {}
}

Widget _app({
  bool withRankings = false,
  bool emptyRankings = false,
  int rankingOffset = 10,
  ProviderMediaPage Function(MalRanking)? loadRanking,
  AnimeWitcherProvider? secondarySource,
  bool startOnSecondary = false,
  void Function(MalRanking, AnimeWitcherProvider?)? recordRankingInit,
  List<AnimeWitcherProvider> otherSources = const [],
  bool mangaOnOwnTab = false,
  Future<DeviceProfile>? profile,
  _FakeHomeSource? nativeSource,
}) {
  final source = nativeSource ?? _FakeHomeSource();
  final storage = MemoryStorageService();
  return ProviderScope(
    overrides: [
      storageServiceProvider.overrideWithValue(storage),
      extensionManagerProvider.overrideWithValue(<AnimeWitcherProvider>[
        if (startOnSecondary) ?secondarySource,
        source,
        if (!startOnSecondary) ?secondarySource,
        ...otherSources,
      ]),
      if (secondarySource == null)
        activeProviderProvider.overrideWithValue(source),
      mangaHasOwnTabProvider.overrideWithValue(mangaOnOwnTab),
      continueWatchingProvider.overrideWith(_EmptyContinueWatching.new),
      homeMalRankingPageProvider.overrideWith((ref, ranking) async {
        if (recordRankingInit != null) {
          recordRankingInit(ranking, ref.watch(activeProviderProvider));
        }
        return loadRanking?.call(ranking) ??
            ProviderMediaPage(
              items: withRankings && !emptyRankings
                  ? [for (var i = 0; i < 10; i++) _item('${ranking.name} $i')]
                  : [],
              nextOffset: rankingOffset,
              hasMore: withRankings,
            );
      }),
      deviceProfileProvider.overrideWith(
        (ref) => profile ?? Future.value(const DeviceProfile()),
      ),
    ],
    child: MaterialApp(
      builder: (_, child) => M3ToastOverlay(child: child!),
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(
        brightness: Brightness.dark,
        fontFamily: 'NotoSansArabic',
        scaffoldBackgroundColor: Colors.black,
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFEEC60A),
          surface: Color(0xFF000000),
          onSurface: Color(0xFFE5E7EB),
        ),
      ),
      home: const RepaintBoundary(
        key: ValueKey('home-no-new-chapters'),
        child: HomeScreen(),
      ),
    ),
  );
}

Future<void> _loadHomeSuccess(WidgetTester tester) async {
  await tester.pumpWidget(_app());
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

class _CountedHomeRanking extends ListBase<MultimediaItem> {
  _CountedHomeRanking(this.items);
  final List<MultimediaItem> items;
  int reads = 0;

  @override
  int get length => items.length;
  @override
  set length(int value) => throw UnsupportedError('read-only provider list');

  @override
  MultimediaItem operator [](int index) {
    reads++;
    return items[index];
  }

  @override
  void operator []=(int index, MultimediaItem value) =>
      throw UnsupportedError('read-only provider list');
}

final class _MutableHomeSource extends _FakeHomeSource {
  _MutableHomeSource(
    this.rows, {
    this.withManga = false,
    this.withNews = false,
  });

  Map<String, List<MultimediaItem>> rows;
  bool withManga;
  bool withNews;
  bool failNews = false;
  Object? nextError;
  int loads = 0;

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async {
    loads++;
    final error = nextError;
    nextError = null;
    if (error != null) throw error;
    return Map<String, List<MultimediaItem>>.of(rows);
  }

  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) async => withManga
      ? await super.getLatestMangaPage(offset: offset, limit: limit)
      : const MangaLatestChapterPage(items: [], nextOffset: 0, hasMore: false);

  @override
  Future<ProviderNewsPage> getHomeNewsPage({
    int offset = 0,
    int limit = 10,
  }) async {
    if (failNews) throw StateError('fixture side source error');
    return ProviderNewsPage(
      items: [
        if (withNews)
          const NewsItem(id: 'only-news', title: 'خبر متاح وحده', imageUrl: ''),
      ],
      nextOffset: withNews ? 1 : 0,
      hasMore: false,
    );
  }

  @override
  Future<ProviderNewsPage> getNewsPage({int offset = 0, int limit = 20}) =>
      getHomeNewsPage(offset: offset, limit: limit);
}

Future<void> _openMutableHome(
  WidgetTester tester,
  _MutableHomeSource source, {
  bool mangaOnOwnTab = true,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    _app(nativeSource: source, mangaOnOwnTab: mangaOnOwnTab),
  );
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 32));
  }
}

Future<void> _pullHome(WidgetTester tester) async {
  final refresh = tester.widget<RefreshIndicator>(
    find.byType(RefreshIndicator).first,
  );
  final finished = refresh.onRefresh();
  await tester.pump();
  await finished;
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  VisibilityDetectorController.instance.updateInterval = Duration.zero;

  tearDown(() {
    VisibilityDetectorController.instance.notifyNow();
  });

  testWidgets(
    '258 Home with a successful empty catalogue explains it and refreshes the same source',
    (t) async {
      final source = _MutableHomeSource({
        'Trending': [],
        'فصول جديدة': [_item('غير قابل للعرض')],
      });
      await _openMutableHome(t, source);
      final empty = find.text('لا توجد أعمال معروضة الآن');
      debugPrint(
        'DISC258 emptyHomeNotice=${empty.evaluate().length} requests=${source.loads}',
      );
      expect(empty, findsOneWidget);
      expect(find.text('تعذر الاتصال بالإنترنت'), findsNothing);
      expect(find.text('غير قابل للعرض'), findsNothing);
      final button = find.widgetWithText(FilledButton, 'تحديث').hitTestable();
      expect(button, findsOneWidget);
      source.rows = {
        'Trending': [_item('عاد كتالوج المصدر')],
      };
      await t.tap(button);
      for (var i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 55));
      }
      expect(source.loads, 2);
      expect(find.text('عاد كتالوج المصدر'), findsWidgets);
      expect(empty, findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '259 Home promotes a usable fallback hero when an earlier shelf is empty',
    (t) async {
      final source = _MutableHomeSource({
        'أحدث الإضافات': [],
        'اختيارات للعرض': [_item('بطل قابل للعرض')],
      });
      await _openMutableHome(t, source);
      final carousel = t.widget<HomeHeroCarousel>(
        find.byType(HomeHeroCarousel),
      );
      debugPrint('DISC259 firstFallbackMovies=${carousel.movies.length}');
      expect(carousel.movies.single.title, 'بطل قابل للعرض');
      expect(find.text('لا توجد أعمال معروضة الآن'), findsNothing);
    },
  );

  testWidgets(
    '260 explicit empty Trending keeps a regular shelf from being duplicated as a hero',
    (t) async {
      final source = _MutableHomeSource({
        'Trending': [],
        'واجهة الكتالوج': [_item('صورة العرض')],
      });
      await _openMutableHome(t, source);
      final hero = find.byType(HomeHeroCarousel);
      if (hero.evaluate().isNotEmpty) {
        expect(t.widget<HomeHeroCarousel>(hero).movies, isEmpty);
      }
      expect(
        find.byWidgetPredicate(
          (w) => w is MultimediaCard && w.title == 'صورة العرض',
        ),
        findsOneWidget,
      );
      expect(find.text('لا توجد أعمال معروضة الآن'), findsNothing);
    },
  );

  testWidgets(
    '261 latest manga remains reachable with no anime-episode shelf',
    (t) async {
      final source = _MutableHomeSource({}, withManga: true);
      await _openMutableHome(t, source, mangaOnOwnTab: false);
      final latest = find.text('Latest Manga');
      debugPrint('DISC261 latestMangaOnly=${latest.evaluate().length}');
      expect(latest, findsWidgets);
      expect(find.byType(LatestMangaChapterCard).hitTestable(), findsOneWidget);
      expect(find.text('لا توجد أعمال معروضة الآن'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '262 incoming News remains usable by itself in an otherwise empty Home feed',
    (t) async {
      final source = _MutableHomeSource({}, withNews: true);
      await _openMutableHome(t, source);
      expect(find.text('خبر متاح وحده').hitTestable(), findsOneWidget);
      expect(find.text('لا توجد أعمال معروضة الآن'), findsNothing);
      final button = find.byType(HomeViewAllButton).hitTestable();
      expect(button, findsOneWidget);
      await t.tap(button);
      await t.pumpAndSettle();
      expect(find.byType(NewsListScreen), findsOneWidget);
      expect(find.text('خبر متاح وحده').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    '263 manual Home refresh failure retains the existing catalogue and shows a retry',
    (t) async {
      final source = _MutableHomeSource({
        'Trending': [_item('عمل من الكتالوج المؤقت')],
      });
      await _openMutableHome(t, source);
      final scope = ProviderScope.containerOf(
        t.element(find.byType(HomeScreen)),
      );
      final previous = scope.read(homeDataProvider);
      source.nextError = StateError('fixture source timeout');
      await _pullHome(t);
      expect(source.loads, 2);
      expect(scope.read(homeDataProvider), same(previous));
      expect(find.text('عمل من الكتالوج المؤقت'), findsWidgets);
      final notice = find.text('تعذر تحديث الصفحة. حاول مرة أخرى.');
      debugPrint(
        'DISC263 failedHomeNotice=${notice.evaluate().length} retained=true',
      );
      expect(notice.hitTestable(), findsOneWidget);
      final pill = find.ancestor(
        of: notice,
        matching: find.byType(M3FeedbackPill),
      );
      expect(pill.hitTestable(), findsOneWidget);
      expect(
        find
            .descendant(of: pill, matching: find.text('إعادة المحاولة'))
            .hitTestable(),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    '264 real Home refresh retry recovers once without dropping the previous list prematurely',
    (t) async {
      final source = _MutableHomeSource({
        'Trending': [_item('محتوى محفوظ')],
      });
      await _openMutableHome(t, source);
      source.nextError = StateError('fixture one bad response');
      await _pullHome(t);
      expect(find.text('محتوى محفوظ'), findsWidgets);
      final pill = find.ancestor(
        of: find.text('تعذر تحديث الصفحة. حاول مرة أخرى.'),
        matching: find.byType(M3FeedbackPill),
      );
      final retry = find
          .descendant(of: pill, matching: find.text('إعادة المحاولة'))
          .hitTestable();
      expect(retry, findsOneWidget);
      source.rows = {
        'Trending': [_item('محتوى متجدد')],
      };
      await t.tap(retry);
      await t.pumpAndSettle();
      expect(source.loads, 3);
      expect(find.text('محتوى متجدد'), findsWidgets);
      expect(find.text('محتوى محفوظ'), findsNothing);
      expect(find.text('تعذر تحديث الصفحة. حاول مرة أخرى.'), findsNothing);
    },
  );

  testWidgets(
    '265 a failed Home background fetch does not interrupt the visible catalogue',
    (t) async {
      final source = _MutableHomeSource({
        'Trending': [_item('محفوظ للخلفية')],
      });
      await _openMutableHome(t, source);
      final scope = ProviderScope.containerOf(
        t.element(find.byType(HomeScreen)),
      );
      source.nextError = StateError('fixture account background timeout');
      await scope.read(homeDataProvider.notifier).fetch(keepCurrent: true);
      await t.pump();
      expect(source.loads, 2);
      expect(find.text('محفوظ للخلفية'), findsWidgets);
      expect(find.text('تعذر تحديث الصفحة. حاول مرة أخرى.'), findsNothing);
    },
  );

  testWidgets(
    '266 optional News failure does not misreport a healthy manual Home refresh',
    (t) async {
      final source = _MutableHomeSource({
        'Trending': [_item('القديم')],
      });
      await _openMutableHome(t, source);
      source.rows = {
        'Trending': [_item('الجديد')],
      };
      source.failNews = true;
      await _pullHome(t);
      expect(source.loads, 2);
      expect(find.text('الجديد'), findsWidgets);
      expect(find.text('تعذر تحديث الصفحة. حاول مرة أخرى.'), findsNothing);
    },
  );

  for (final count in [4, 40]) {
    testWidgets('Home lazy rails $count: late news keeps the mounted rail', (
      tester,
    ) async {
      const stock = bool.fromEnvironment('HOME_RAILS_EXACT_STOCK');
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final source = _ObservedRailSource(count);
      await tester.pumpWidget(_app(nativeSource: source, mangaOnOwnTab: true));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }

      final vertical = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(CustomScrollView),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      vertical.jumpTo(400);
      await tester.pump(const Duration(milliseconds: 16));
      final first = find.byKey(const ValueKey(('fake.home', 'Catalog rail 0')));
      final firstElement = tester.element(first);
      final horizontal = tester
          .state<ScrollableState>(
            find.descendant(of: first, matching: find.byType(Scrollable)).first,
          )
          .position;
      horizontal.jumpTo(90);
      await tester.pump(const Duration(milliseconds: 16));

      source.catalogue.reads.clear();
      source.news.complete(
        const ProviderNewsPage(
          items: [NewsItem(id: 'late-news', title: 'خبر متأخر', imageUrl: '')],
          nextOffset: 1,
          hasMore: false,
        ),
      );
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }

      final reads = source.catalogue.reads;
      debugPrint(
        'HOME_LAZY_RAILS $count mounted/seen=${reads.length} reads=$reads',
      );
      expect(reads['Catalog rail 0'], greaterThanOrEqualTo(1));
      if (count == 40) {
        expect(reads.containsKey('Catalog rail 39'), stock);
        if (!stock) expect(reads.length, lessThan(10));
      }
      expect(source.newsRequests, 1);
      expect(find.text('خبر متأخر'), findsOneWidget);
      expect(tester.element(first), same(firstElement));
      expect(
        tester
            .state<ScrollableState>(
              find
                  .descendant(of: first, matching: find.byType(Scrollable))
                  .first,
            )
            .position,
        same(horizontal),
      );
      expect(horizontal.pixels, 90);
      expect(vertical.pixels, 400);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('Home reuses the capped ranking while window metrics change', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final counted = _CountedHomeRanking([
      for (var index = 0; index < 13; index++) _item('Ranked $index'),
    ]);
    final replacement = _CountedHomeRanking([
      for (var index = 0; index < 13; index++) _item('Refreshed rank $index'),
    ]);
    final requests = <MalRanking>[];
    var useNewPage = false;
    await tester.pumpWidget(
      _app(
        loadRanking: (ranking) {
          requests.add(ranking);
          return ranking == MalRanking.airing
              ? ProviderMediaPage(
                  items: useNewPage ? replacement : counted,
                  nextOffset: 20,
                  hasMore: true,
                )
              : const ProviderMediaPage(
                  items: [],
                  nextOffset: 0,
                  hasMore: false,
                );
        },
      ),
    );
    for (var index = 0; index < 12; index++) {
      await tester.pump(const Duration(milliseconds: 45));
    }
    expect(
      requests,
      unorderedEquals([MalRanking.airing, MalRanking.top, MalRanking.popular]),
    );
    final initialReads = counted.reads;
    for (var index = 0; index < 6; index++) {
      tester.view.viewPadding = FakeViewPadding(
        top: (14 + index * 6).toDouble(),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
    }
    final rereads = counted.reads - initialReads;
    debugPrint(
      'NAV0764 ranking_metric_ticks=6 repeated_source_rows=$rereads ranking_requests=${requests.length}',
    );
    expect(rereads, 0);
    expect(requests, hasLength(3));

    final home = find.byType(HomeScreen);
    final scope = ProviderScope.containerOf(
      tester.element(home),
      listen: false,
    );
    useNewPage = true;
    scope.invalidate(homeMalRankingPageProvider(MalRanking.airing));
    for (var index = 0; index < 8; index++) {
      await tester.pump(const Duration(milliseconds: 45));
    }
    final rail = find.byKey(const ValueKey<String>('home-mal-airing'));
    if (rail.evaluate().isEmpty) {
      final scroll = find
          .descendant(of: home, matching: find.byType(Scrollable))
          .first;
      await tester.scrollUntilVisible(
        rail,
        240,
        scrollable: scroll,
        maxScrolls: 9,
      );
    }
    final current = tester.widget<MediaHorizontalList>(rail);
    expect(current.mediaList, hasLength(10));
    expect(current.mediaList.first.title, 'Refreshed rank 0');
    expect(current.initialViewAllOffset, 20);
    expect(current.initialViewAllHasMore, isTrue);
    expect(requests, hasLength(4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone keeps unrelated Home rails when held headlines update', (
    tester,
  ) async {
    const stock = bool.fromEnvironment('HOME_NEWS_ROUTE_STOCK');
    const capture = bool.fromEnvironment('HOME_NEWS_ROUTE_RASTER');
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final source = _RefreshingNewsSource();
    await tester.pumpWidget(_app(nativeSource: source, mangaOnOwnTab: true));

    Future<void> draw() async {
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    Future<void> grab(int phase) async {
      if (!capture) return;
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('home-no-new-chapters')),
        );
        final image = await boundary.toImage();
        try {
          final pixels = (await image.toByteData())!.buffer.asUint8List();
          debugPrint(
            'HOME_NEWS_RASTER phase=$phase sha256=${sha256.convert(pixels)}',
          );
        } finally {
          image.dispose();
        }
      });
    }

    await draw();
    expect(source.catalogues, hasLength(1));
    expect(source.newsRequests, hasLength(1));
    final home = find.byType(HomeScreen);
    final scope = ProviderScope.containerOf(
      tester.element(home),
      listen: false,
    );
    // The hero's SliverToBoxAdapter still has a widget configuration when
    // scrolled past; ViewportElement omits it from visible-only finders.
    final hero = find.byType(HomeHeroCarousel, skipOffstage: false);
    final rail = find.byKey(const ValueKey(('fake.home', 'Catalog rail 0')));
    final news = find.byType(NewsSection);
    expect(news, findsNothing);
    final initialHero = tester.widget<HomeHeroCarousel>(hero);
    source.finishNews('خبر أول');
    await draw();
    expect(news, findsOneWidget);
    expect(tester.widget<NewsSection>(news).items.single.title, 'خبر أول');
    // Empty → present still changes the catalogue's sliver structure.
    expect(tester.widget<HomeHeroCarousel>(hero), isNot(same(initialHero)));

    final vertical = tester
        .state<ScrollableState>(
          find.descendant(of: home, matching: find.byType(Scrollable)).first,
        )
        .position;
    vertical.jumpTo(400);
    await draw();
    expect(rail, findsOneWidget);
    final horizontal = tester
        .state<ScrollableState>(
          find.descendant(of: rail, matching: find.byType(Scrollable)).first,
        )
        .position;
    horizontal.jumpTo(90);
    await draw();

    var heroReplacements = 0;
    var railReplacements = 0;
    var railReads = 0;
    for (var step = 0; step < 4; step++) {
      final oldCatalogue = source.catalogues.last;
      await scope.read(homeDataProvider.notifier).fetch(keepCurrent: true);
      await draw();
      expect(source.catalogues.last, isNot(same(oldCatalogue)));
      expect(source.newsRequests, hasLength(step + 2));
      final beforeHero = tester.widget<HomeHeroCarousel>(hero);
      final beforeRail = tester.widget<MediaHorizontalList>(rail);
      final beforeNews = tester.element(news);
      source.catalogues.last.reads.clear();
      final title = 'خبر اليوم $step';
      source.finishNews(title);
      await draw();
      if (!identical(tester.widget<HomeHeroCarousel>(hero), beforeHero)) {
        heroReplacements++;
      }
      if (!identical(tester.widget<MediaHorizontalList>(rail), beforeRail)) {
        railReplacements++;
      }
      railReads += source.catalogues.last.reads['Catalog rail 0'] ?? 0;
      expect(tester.widget<NewsSection>(news).items.single.title, title);
      expect(tester.element(news), same(beforeNews));
      expect(vertical.pixels, 400);
      expect(horizontal.pixels, 90);
      if (step == 0 || step == 3) await grab(step);
    }
    debugPrint(
      'HOME_NEWS_COUNTS hero=$heroReplacements rail=$railReplacements '
      'reads=$railReads requests=${source.newsRequests.length}',
    );
    expect(heroReplacements, stock ? 4 : 0);
    expect(railReplacements, stock ? 4 : 0);
    if (stock) {
      expect(railReads, greaterThanOrEqualTo(4));
    } else {
      expect(railReads, 0);
    }

    // The local child callback must take the latest headline, not the
    // list last seen by the parent catalogue when the refresh began.
    final viewAll = find.descendant(
      of: news,
      matching: find.byType(HomeViewAllButton),
    );
    await tester.ensureVisible(viewAll);
    await tester.tap(viewAll);
    await draw();
    await tester.pump(const Duration(milliseconds: 400));
    final list = tester.widget<NewsListScreen>(find.byType(NewsListScreen));
    expect(list.initialItems.single.title, 'خبر اليوم 3');
    Navigator.of(tester.element(find.byType(NewsListScreen))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await draw();
    expect(news, findsOneWidget);
    expect(tester.takeException(), isNull);

    await scope.read(homeDataProvider.notifier).fetch(keepCurrent: true);
    await draw();
    expect(news, findsOneWidget);
    source.finishNews(null);
    await draw();
    expect(news, findsNothing);
    expect(source.newsRequests, hasLength(6));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('wide Home still ignores its separately presented headlines', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1260, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final source = _RefreshingNewsSource();
    await tester.pumpWidget(_app(nativeSource: source, mangaOnOwnTab: true));
    await tester.pump();
    await tester.pump();
    final finder = find.byType(HomeHeroCarousel);
    final previous = tester.widget<HomeHeroCarousel>(finder);

    source.finishNews('أخبار للتصميم العريض');
    await tester.pump();
    await tester.pump();
    expect(tester.widget<HomeHeroCarousel>(finder), same(previous));
    expect(find.byType(NewsSection), findsNothing);
    expect(source.newsRequests, hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('phone profile discovery keeps the loaded Home hero untouched', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final profile = Completer<DeviceProfile>();
    await tester.pumpWidget(_app(profile: profile.future));
    await tester.pump();
    await tester.pump();
    final finder = find.byType(HomeHeroCarousel);
    expect(finder, findsOneWidget);
    final previous = tester.widget<HomeHeroCarousel>(finder);

    profile.complete(const DeviceProfile());
    await tester.pump();
    await tester.pump();
    final replaced = !identical(
      tester.widget<HomeHeroCarousel>(finder),
      previous,
    );
    debugPrint('NAV0677 phone_profile_replaced_hero=$replaced');
    expect(replaced, isFalse);
    expect(
      find.descendant(of: finder, matching: find.text('Hero Show')),
      findsWidgets,
    );
  });

  testWidgets('external Home starts no idle native-only ranking providers', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final external = WitanimeProvider(
      (uri, {cancelToken}) async =>
          '<main><section><h2>أحدث الحلقات</h2>'
          '<a href="/watch/new/7"><h3>External Home episode</h3></a></section></main>',
    );
    final rankLoads = <(MalRanking, AnimeWitcherProvider?)>[];
    await tester.pumpWidget(
      _app(
        secondarySource: external,
        startOnSecondary: true,
        mangaOnOwnTab: true,
        withRankings: true,
        recordRankingInit: (rank, source) => rankLoads.add((rank, source)),
      ),
    );
    await tester.pumpAndSettle();
    final unusedOnExternal = rankLoads.length;
    expect(find.text('External Home episode'), findsWidgets);
    expect(find.byKey(const ValueKey('home-mal-airing')), findsNothing);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(HomeScreen)),
    );
    final native = container
        .read(extensionManagerProvider)
        .whereType<AnimeWitcherNativeProvider>()
        .single;
    await container.read(activeProviderProvider.notifier).set(native);
    await tester.pumpAndSettle();
    final nativeRankLoads = rankLoads
        .where((entry) => identical(entry.$2, native))
        .toList();
    debugPrint(
      'NAV0727 external_rank_initializations=$unusedOnExternal '
      'native_rank_initializations=${nativeRankLoads.length}',
    );
    expect(nativeRankLoads.map((entry) => entry.$1).toSet(), {
      MalRanking.airing,
      MalRanking.top,
      MalRanking.popular,
    });
    expect(nativeRankLoads, hasLength(3));
    expect(find.byKey(const ValueKey('home-mal-airing')), findsOneWidget);
    expect(find.text('الحلقات الجديدة'), findsOneWidget);
    expect(unusedOnExternal, 0);
  });

  testWidgets('Home only checks capability of enabled secondary sources', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final disabled = [
      for (var index = 0; index < 8; index++)
        _CapabilityProbeSource('disabled-$index'),
    ];
    final enabled = _CapabilityProbeSource('enabled');
    await tester.pumpWidget(
      _app(otherSources: [...disabled, enabled], mangaOnOwnTab: true),
    );
    await tester.pumpAndSettle();
    expect(find.text('الحلقات الجديدة'), findsOneWidget);
    final initialCapabilityReads = disabled.fold<int>(
      0,
      (sum, source) => sum + source.capabilityReads,
    );

    final container = ProviderScope.containerOf(
      tester.element(find.byType(HomeScreen)),
    );
    await container
        .read(latestEpisodesSettingsProvider.notifier)
        .setEnabled(enabled.packageName, true);
    await tester.pumpAndSettle();
    expect(find.text('أحدث الحلقات (enabled)'), findsOneWidget);
    expect(enabled.latestRequests, 1);
    expect(disabled.every((source) => source.latestRequests == 0), isTrue);
    final totalCapabilityReads = disabled.fold<int>(
      0,
      (sum, source) => sum + source.capabilityReads,
    );
    debugPrint(
      'NAV0721 disabled_capability_reads_initial=$initialCapabilityReads '
      'disabled_capability_reads_total=$totalCapabilityReads '
      'enabled_latest_requests=${enabled.latestRequests}',
    );
    expect(initialCapabilityReads, 0);
    expect(totalCapabilityReads, 0);
  });

  testWidgets(
    'hidden secondary episodes warm without rebuilding the Home loader',
    (tester) async {
      const baseline = bool.fromEnvironment('NAV_MEASURE_0779_BASELINE');
      await tester.binding.setSurfaceSize(const Size(430, 2500));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final primary = _HeldNativeHome();
      final sources = [
        for (var index = 0; index < 3; index++)
          _HeldSecondaryEpisodes('held-$index'),
      ];
      await tester.pumpWidget(
        _app(nativeSource: primary, otherSources: sources, mangaOnOwnTab: true),
      );
      await tester.pump();
      expect(primary.calls, 1);
      expect(find.byType(HomeHeroCarousel), findsNothing);
      final settings = ProviderScope.containerOf(
        tester.element(find.byType(HomeScreen)),
      ).read(latestEpisodesSettingsProvider.notifier);
      for (final source in sources) {
        await settings.setEnabled(source.packageName, true);
      }
      await tester.pump();
      await tester.pump();
      expect(sources.map((source) => source.latestRequests), everyElement(1));
      int capabilityTotal() =>
          sources.fold(0, (total, source) => total + source.capabilityReads);
      final before = capabilityTotal();
      for (final source in sources) {
        source.release.complete();
        await tester.pump();
        await tester.pump();
        expect(find.byType(HomeHeroCarousel), findsNothing);
      }
      final released = capabilityTotal() - before;
      debugPrint('NAV0779 loading capability_reads=$released');
      expect(released, baseline ? greaterThanOrEqualTo(9) : 0);
      primary.release.complete();
      await tester.pumpAndSettle();
      expect(find.byType(HomeHeroCarousel), findsOneWidget);
      for (final source in sources) {
        expect(
          find.text('أحدث الحلقات (${source.packageName})'),
          findsOneWidget,
        );
        expect(source.latestRequests, 1);
      }
    },
  );

  testWidgets('optional latest episodes follow the active rail and source', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 3000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var home = Completer<String>();
    final requests = <String>[];
    final witanime = WitanimeProvider((uri, {cancelToken}) async {
      requests.add(uri.path.isEmpty ? '/' : uri.path);
      return uri.path == '/new-episodes'
          ? '<main><a href="/anime/other"><h3>Another show</h3></a></main>'
          : home.future;
    });
    const nativeTitle = 'الحلقات الجديدة';
    const witTitle = 'أحدث الحلقات';
    const witSecondaryTitle = 'أحدث الحلقات (Witanime)';
    const nativeSecondaryTitle = 'أحدث الحلقات (Fake)';
    const html =
        '<main><section><h2>أحدث الحلقات</h2>'
        '<a href="/watch/new/7"><h3>Wit episode</h3></a></section></main>';

    await tester.pumpWidget(_app(secondarySource: witanime));
    await tester.pumpAndSettle();
    expect(find.text(nativeTitle), findsOneWidget);
    expect(find.text(witSecondaryTitle), findsNothing);
    expect(requests, isEmpty);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(HomeScreen)),
    );
    final settings = container.read(latestEpisodesSettingsProvider.notifier);
    final native = container.read(activeProviderProvider)!;
    await settings.setEnabled(witanime.packageName, true);
    await tester.pumpAndSettle();
    expect(requests, ['/']);
    expect(find.text(nativeTitle), findsOneWidget);
    expect(find.text(witSecondaryTitle), findsNothing);

    home.completeError(StateError('Witanime unavailable'));
    await tester.pumpAndSettle();
    expect(find.text(nativeTitle), findsOneWidget);
    expect(find.text(witSecondaryTitle), findsNothing);

    home = Completer<String>()..complete(html);
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    final titles = tester
        .widgetList<MediaHorizontalList>(find.byType(MediaHorizontalList))
        .map((rail) => rail.title);
    expect(titles.take(2), [nativeTitle, witSecondaryTitle]);
    final secondaryRail = tester.widget<MediaHorizontalList>(
      find.widgetWithText(MediaHorizontalList, witSecondaryTitle),
    );
    final item = secondaryRail.mediaList.single;
    expect(item.provider, WitanimeProvider.id);
    expect(
      item.syncData?[WitanimeProvider.watchUrlKey],
      endsWith('/watch/new/7'),
    );
    final page = await secondaryRail.loadViewAllPage!(0);
    expect(page.items.single.title, 'Another show');
    expect(requests.last, '/new-episodes');

    await container.read(activeProviderProvider.notifier).set(witanime);
    await tester.pumpAndSettle();
    expect(find.text(witTitle), findsOneWidget);
    expect(find.text(witSecondaryTitle), findsNothing);
    expect(find.text(nativeTitle), findsNothing);

    await settings.setEnabled(native.packageName, true);
    await tester.pumpAndSettle();
    final nativeSecondary = find.text(nativeSecondaryTitle);
    expect(nativeSecondary, findsOneWidget);
    expect(
      tester.getTopLeft(nativeSecondary).dy,
      greaterThan(tester.getTopLeft(find.text(witTitle)).dy),
    );
    await settings.setEnabled(native.packageName, false);
    await tester.pumpAndSettle();
    expect(nativeSecondary, findsNothing);
    expect(find.text(witTitle), findsOneWidget);
  });

  testWidgets(
    'each Home anime ranking seeds ten titles and the next source offset',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 3000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_app(withRankings: true));
      await tester.pump();
      await tester.pump();
      await tester.pumpAndSettle();
      for (final (ranking, title) in [
        (MalRanking.airing, 'رائج الآن'),
        (MalRanking.top, 'الأفضل'),
        (MalRanking.popular, 'الأكثر مشاهدة'),
      ]) {
        final rail = tester.widget<MediaHorizontalList>(
          find.byKey(ValueKey('home-mal-${ranking.name}')),
        );
        expect(rail.title, title);
        expect(rail.mediaList, hasLength(10));
        expect(rail.initialViewAllOffset, 10);
        expect(rail.loadViewAllPage, isNotNull);
      }
    },
  );

  testWidgets('Home starts and refreshes only the three rendered rankings', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 3000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var version = 1;
    final calls = <MalRanking, int>{};
    await tester.pumpWidget(
      _app(
        loadRanking: (ranking) {
          calls.update(ranking, (count) => count + 1, ifAbsent: () => 1);
          return ProviderMediaPage(
            items: [_item('${ranking.name} version $version')],
            nextOffset: 10,
            hasMore: true,
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, {
      MalRanking.airing: 1,
      MalRanking.top: 1,
      MalRanking.popular: 1,
    });
    final railFinder = find.byKey(const ValueKey('home-mal-top'));
    expect(
      tester.widget<MediaHorizontalList>(railFinder).mediaList.single.title,
      'top version 1',
    );
    version = 2;
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(calls, {
      MalRanking.airing: 2,
      MalRanking.top: 2,
      MalRanking.popular: 2,
    });
    expect(
      tester.widget<MediaHorizontalList>(railFinder).mediaList.single.title,
      'top version 2',
    );
  });

  testWidgets(
    'empty ranking discovery keeps View all and its actual next cursor',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 3000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _app(withRankings: true, emptyRankings: true, rankingOffset: 30),
      );
      await tester.pumpAndSettle();
      for (final ranking in [
        MalRanking.airing,
        MalRanking.top,
        MalRanking.popular,
      ]) {
        final railFinder = find.byKey(ValueKey('home-mal-${ranking.name}'));
        final rail = tester.widget<MediaHorizontalList>(railFinder);
        expect(rail.mediaList, isEmpty);
        expect(rail.initialViewAllOffset, 30);
        expect(rail.initialViewAllHasMore, isTrue);
        expect(
          find.descendant(of: railFinder, matching: find.text('عرض الكل')),
          findsOneWidget,
        );
      }
    },
  );

  testWidgets('home renders the new manga rail without legacy broken ids', (
    tester,
  ) async {
    const size = Size(390, 1800);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await _loadHomeSuccess(tester);

    expect(find.text('فصول جديدة'), findsOneWidget);
    expect(find.text('Latest Manga'), findsWidgets);
    expect(find.text(_brokenChapterId), findsNothing);
    expect(find.text('zQY3tAdwWaVZ5O31zMVd'), findsNothing);
    expect(find.text('ggsM4RzcTrOWXpJudOnj'), findsNothing);

    expect(find.text('الحلقات الجديدة'), findsOneWidget);
    expect(find.text('آخر الأعمال المضافة'), findsOneWidget);
    expect(find.text('Episode Show'), findsWidgets);
    expect(find.text('Added Show'), findsWidgets);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byIcon(Icons.search_rounded), findsNothing);
    expect(find.byType(AppBar), findsNothing);
  });

  testWidgets('latest manga chapters render directly below new episodes', (
    tester,
  ) async {
    const size = Size(390, 2200);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await _loadHomeSuccess(tester);
    await tester.pumpAndSettle();

    expect(find.text('الحلقات الجديدة'), findsOneWidget);
    expect(find.text('فصول جديدة'), findsOneWidget);
    expect(find.text('Latest Manga'), findsWidgets);
    expect(find.text('آخر الأعمال المضافة'), findsOneWidget);

    final episodesY = tester.getTopLeft(find.text('الحلقات الجديدة')).dy;
    final chaptersY = tester.getTopLeft(find.text('فصول جديدة')).dy;
    final addedY = tester.getTopLeft(find.text('آخر الأعمال المضافة')).dy;
    expect(episodesY, lessThan(chaptersY));
    expect(chaptersY, lessThan(addedY));
  });

  testWidgets('home with New Chapters screenshot for walkthrough', (
    tester,
  ) async {
    await tester.runAsync(TestFonts.loadWalkthroughFonts);

    const size = Size(390, 1800);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await _loadHomeSuccess(tester);

    expect(find.text('فصول جديدة'), findsOneWidget);
    expect(find.text('آخر الأعمال المضافة'), findsOneWidget);

    final artifacts = debugShotDirectory();
    if (artifacts == null) {
      return;
    }

    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('home-no-new-chapters')),
      );
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('${artifacts.path}/home_without_new_chapters.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}
