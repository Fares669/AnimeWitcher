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
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_section_header.dart';
import 'package:animewitcher/features/home/presentation/widgets/latest_manga_chapters_section.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/manga/presentation/manga_home_screen.dart';
import 'package:animewitcher/features/manga/presentation/manga_view_all_screen.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../support/memory_storage_service.dart';

const _recentIndex = 'fixture_chapters_live';
const _shelfLimit = 7;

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
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        extensionManagerProvider.overrideWithValue([source]),
        activeProviderProvider.overrideWithValue(source),
        animeWitcherAccountControllerProvider.overrideWith(_Guest.new),
        continueWatchingProvider.overrideWith(_EmptyHistory.new),
        mangaHasOwnTabProvider.overrideWithValue(mangaTab),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null),
        home: mangaTab ? const MangaHomeScreen() : const HomeScreen(),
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
  expect(
    tester.getCenter(first).dx,
    locale.languageCode == 'ar'
        ? greaterThan(tester.getCenter(second).dx)
        : lessThan(tester.getCenter(second).dx),
    reason:
        'The compact row and full catalogue use the same reading direction.',
  );
  await tester.tap(seeAll);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  expect(_feed, findsOneWidget);
}

void main() {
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
    expect(fixture.unexpectedPaths, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
