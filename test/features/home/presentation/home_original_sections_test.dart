import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/characters/presentation/character_details_screen.dart';
import 'package:animewitcher/features/characters/presentation/character_profile_panel.dart';
import 'package:animewitcher/features/characters/presentation/characters_screen.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/home_section_preferences.dart';
import 'package:animewitcher/features/home/presentation/home_sections_provider.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_section_header.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/search/data/mal_rankings.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../support/debug_shots.dart';
import '../../../support/memory_storage_service.dart';
import '../../../support/arabic_surface_capture.dart'
    show loadArabicSurfaceFonts;

const _art = 'https://home152-visual.fixture.invalid';
const _native = 'com.fares669.animewitcher.native';
const _shotBoundary = ValueKey('home-152-shot');
const _ids = [
  'featured',
  'continue_watching',
  'recent',
  'latest_episodes:anime3rb',
  'latest_episodes:witanime',
  'manga_recent',
  'recently_added',
  'most_viewed_anime',
  'most_viewed_manga',
  'most_watched_animation',
  'popular_characters',
  'news',
];
const _wire = [
  ('مميز هذا الموسم', 'carousel', 'featured'),
  ('أكمل المشاهدة', 'continue_watching', ''),
  ('حلقات جديدة', 'anime_recent', 'recent'),
  ('فصول جديدة', 'manga_recent', 'recent_manga'),
  ('أخر الأعمال المضافة', 'anime', 'series_date_created'),
  ('الأنميات الأكثر مشاهدة', 'anime', 'series'),
  ('المانجا الأكثر مشاهدة', 'manga', 'manga_views_desc'),
  ('الانميشن الاكثر مشاهدة', 'anime', 'most_watched_animations'),
  ('الشخصيات الأكثر شعبية', 'characters', 'characters'),
  ('اخر الأخبار', 'news', 'news'),
];
const _titles = [
  'رحلة الأفق',
  'أجنحة الشرق',
  'سماء الربيع',
  'حارس الغابة',
  'مدينة الضوء',
];

MultimediaItem _item(
  String id,
  int art, {
  String? title,
  String source = _native,
  bool manga = false,
  bool hero = false,
  bool latest = false,
}) => MultimediaItem(
  title: title ?? _titles[art],
  provider: source,
  url: 'https://animewitcher.com/${manga ? 'manga' : 'watch'}/$id',
  posterUrl: '$_art/$art.png',
  bannerUrl: hero ? '$_art/banner.png' : null,
  description: hero ? 'رحلة تبدأ عند حدود المدينة القديمة.' : null,
  contentType: manga
      ? MultimediaContentType.manga
      : MultimediaContentType.anime,
  catalogType: manga ? 'مانجا' : 'مسلسل',
  episodeBadge: latest ? 'الحلقة ${12 - art}' : null,
);

class _Source extends AnimeWitcherNativeProvider {
  _Source(MemoryStorageService settings, this.packageName)
    : super(Dio(), SettingsRepository(settings));

  @override
  final String packageName;

  final mediaRequests = <Set<String>>[];
  int characterRequests = 0;
  final catalogPages = <int>[];
  int episodeRequests = 0;
  int mangaRequests = 0;
  int newsRequests = 0;

  @override
  Future<List<AnimeWitcherHomeSection>> getHomeLayoutSections() async => [
    for (final (i, (title, type, index)) in _wire.indexed)
      AnimeWitcherHomeSection(
        title: title,
        type: type,
        indexName: index,
        searchText: '',
        hitsPerPage: 10,
        order: i,
        enabled: true,
        autoScroll: false,
      ),
  ];

  @override
  Future<Map<String, List<MultimediaItem>>> getOfficialHomeMedia({
    bool Function(String id)? includeSection,
  }) async {
    final slots = (await getHomeLayoutSections())
        .where(
          (section) =>
              section.isMedia && (includeSection?.call(section.id) ?? true),
        )
        .toList();
    mediaRequests.add(slots.map((slot) => slot.id).toSet());
    return {
      for (final (i, slot) in slots.indexed)
        slot.dataKey: [
          for (var n = 0; n < (slot.id == 'featured' ? 1 : 5); n++)
            _item(
              '${slot.id}-$n',
              (n + i) % 5,
              manga: slot.id == 'most_viewed_manga',
              hero: slot.id == 'featured',
              latest: slot.id == 'recent',
            ),
        ],
    };
  }

  @override
  Future<MapEntry<String, List<MultimediaItem>>> getLatestHomeEpisodes() async {
    episodeRequests++;
    final base = packageName == 'anime3rb' ? 1 : 3;
    return MapEntry('أحدث الحلقات', [
      for (var i = 0; i < 5; i++)
        _item(
          '$packageName-$i',
          (i + base) % 5,
          source: packageName,
          latest: true,
        ),
    ]);
  }

  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) async {
    mangaRequests++;
    return MangaLatestChapterPage(
      items: [
        for (var n = 0; n < 5; n++)
          MangaLatestChapter(
            manga: _item('manga-$n', n, manga: true),
            chapter: MangaChapter(
              id: '60',
              mangaId: 'manga-$n',
              name: 'الفصل ٦٠',
              url: 'https://example.test/chapter-60',
            ),
          ),
      ],
      nextOffset: 5,
      hasMore: false,
    );
  }

  @override
  Future<ProviderNewsPage> getHomeNewsPage({
    int offset = 0,
    int limit = 10,
  }) async {
    newsRequests++;
    return const ProviderNewsPage(
      items: [
        NewsItem(
          id: 'n1',
          title: 'كشف الملصق الأول لموسم الخريف',
          imageUrl: '$_art/banner.png',
        ),
        NewsItem(
          id: 'n2',
          title: 'عرض دعائي جديد لأحد أعمال الشتاء',
          imageUrl: '$_art/2.png',
        ),
      ],
      nextOffset: 2,
      hasMore: false,
    );
  }

  @override
  Future<AnimeWitcherCharacterPage> getCharactersPage({
    int page = 0,
    int hitsPerPage = animeWitcherCharacterBrowseHitsPerPage,
  }) async {
    catalogPages.add(page);
    return AnimeWitcherCharacterPage(
      page: page,
      hasMore: page == 0,
      items: [
        for (var n = 0; n < hitsPerPage; n++)
          AnimeWitcherCharacterHit(
            id: 'character-${page * hitsPerPage + n}',
            name: 'Hana ${page * hitsPerPage + n}',
          ),
      ],
    );
  }

  @override
  Future<AnimeWitcherCharacterDocument?> getCharacterDocument(
    String id,
  ) async => AnimeWitcherCharacterDocument.fromFields(id, {
    'data': {'name': 'Hana'},
  });

  @override
  Future<List<AnimeWitcherCharacterShow>> getCharacterAnimes(
    AnimeWitcherCharacterDocument character,
  ) async => [];

  @override
  Future<List<AnimeWitcherCharacterHit>> getPopularHomeCharacters() async {
    characterRequests++;
    return [
      for (var n = 0; n < 5; n++)
        AnimeWitcherCharacterHit(
          id: 'character-$n',
          name: ['Hana', 'Seiji', 'Kaoru', 'Yuki', 'Aoi'][n],
          imageUrl: '$_art/$n.png',
          likes: 950 - 74 * n,
        ),
    ];
  }
}

class _History extends ContinueWatchingNotifier {
  @override
  List<HistoryItem> build() => [
    for (var index = 0; index < 3; index++)
      HistoryItem(
        item: _item('resume-$index', index),
        position: 60 + 15 * index,
        duration: 140,
        timestamp: 0,
        episode: 2 + index,
      ),
  ];
  @override
  Future<void> refreshFromServer() async {}
}

class _Guest extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

class _Paths extends PathProviderPlatform {
  _Paths(this.dir);
  final String dir;
  @override
  Future<String?> getTemporaryPath() async => dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

/// Small synthetic layered artwork used exclusively to render Home previews;
/// tests never write profile data or request real posters.
Future<List<int>> _image(int index, {bool banner = false}) async {
  final width = banner ? 880 : 300;
  final height = banner ? 530 : 450;
  final w = width.toDouble(), h = height.toDouble();
  final rect = Rect.fromLTWH(0, 0, w, h);
  const dark = [0xff16312f, 0xff251e3e, 0xff1a3457, 0xff662c32, 0xff514126];
  const bright = [0xff8ecaac, 0xffbb95dc, 0xff6fa4ce, 0xffdb8b79, 0xffebb775];
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)
    ..drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.bottomLeft,
          end: Alignment.topRight,
          colors: [Color(dark[index]), Color(bright[index])],
        ).createShader(rect),
    )
    ..drawCircle(
      Offset(w * .65, h * .31),
      h * .115,
      Paint()..color = const Color(0xfff8dab3),
    );
  for (var layer = 0; layer < 5; layer++) {
    final y = h * (.52 + layer * .10);
    final path = Path()..moveTo(0, y);
    for (var point = 1; point < 8; point++) {
      final bump = ((point * 7 + layer * 3 + index * 6) % 6) - 3;
      path.lineTo(w * point / 8, y + bump * h * .035);
    }
    path
      ..lineTo(w, y + h * .035)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(
      path,
      Paint()..color = Color(dark[index]).withValues(alpha: .48 + layer * .11),
    );
  }
  final picture = recorder.endRecording();
  final image = picture.toImageSync(width, height);
  picture.dispose();
  try {
    return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
        .asUint8List();
  } finally {
    image.dispose();
  }
}

class _Fixture {
  _Fixture() {
    native = _Source(storage, _native);
    anime3rb = _Source(storage, 'anime3rb');
    witanime = _Source(storage, 'witanime');
    scope = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        extensionManagerProvider.overrideWithValue([
          native,
          witanime,
          anime3rb,
        ]),
        activeProviderProvider.overrideWithValue(native),
        animeWitcherAccountControllerProvider.overrideWith(_Guest.new),
        continueWatchingProvider.overrideWith(_History.new),
        mangaHasOwnTabProvider.overrideWithValue(true),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
        homeMalRankingPageProvider.overrideWith((_, _) async {
          oldRankingRequests++;
          return const ProviderMediaPage(
            items: [],
            nextOffset: 0,
            hasMore: false,
          );
        }),
      ],
    );
  }

  final storage = MemoryStorageService();
  late final _Source native, anime3rb, witanime;
  late final ProviderContainer scope;
  int oldRankingRequests = 0;

  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    Locale locale = const Locale('ar'),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(scope.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createDarkTheme(null),
          home: const RepaintBoundary(key: _shotBoundary, child: HomeScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }
}

Finder _rail(String id) => find.byKey(ValueKey(id));
Finder get _scroll => find
    .descendant(
      of: find.byType(HomeScreen),
      matching: find.byType(CustomScrollView),
    )
    .first;

Future<void> _reach(WidgetTester tester, String id) async {
  final controller = tester.widget<CustomScrollView>(_scroll).controller!;
  for (var n = 0; n < 16; n++) {
    if (_rail(id).evaluate().isNotEmpty) {
      await tester.ensureVisible(_rail(id));
      await tester.pumpAndSettle();
      return;
    }
    controller.jumpTo(
      (controller.offset + 500)
          .clamp(0, controller.position.maxScrollExtent)
          .toDouble(),
    );
    await tester.pumpAndSettle();
  }
  fail('Could not scroll to $id');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PathProviderPlatform paths;
  late Directory cache;
  setUpAll(() async {
    paths = PathProviderPlatform.instance;
    cache = await Directory.systemTemp.createTemp('aw-home-152-posters-');
    PathProviderPlatform.instance = _Paths(cache.path);
    if (debugShotDirectory() != null) {
      await loadArabicSurfaceFonts();
      final bytes = {
        '/banner.png': await _image(0, banner: true),
        for (var n = 0; n < 5; n++) '/$n.png': await _image(n),
      };
      await http.runWithClient(
        () async {
          for (final name in bytes.keys) {
            await posterCacheManager.getSingleFile('$_art$name');
          }
        },
        () => MockClient(
          (req) async => http.Response.bytes(
            bytes[req.url.path]!,
            200,
            headers: const {
              'content-type': 'image/png',
              'cache-control': 'max-age=3600',
            },
          ),
        ),
      );
    }
  });
  tearDownAll(() async {
    PathProviderPlatform.instance = paths;
    await cache.delete(recursive: true);
  });
  setUp(() {
    final previous = VisibilityDetectorController.instance.updateInterval;
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    addTearDown(
      () => VisibilityDetectorController.instance.updateInterval = previous,
    );
  });

  testWidgets(
    'native Home keeps both episode sources and offers all configured sections',
    (tester) async {
      final f = _Fixture();
      await f.pump(tester);
      expect(
        f.scope.read(homeSectionDescriptorsProvider).map((slot) => slot.id),
        _ids,
      );
      expect(f.anime3rb.episodeRequests, 1);
      expect(f.witanime.episodeRequests, 1);
      expect(f.native.mangaRequests, 1);
      expect(f.native.characterRequests, 1);
      expect(f.oldRankingRequests, 0);
      final shots = debugShotDirectory();
      Future<void> capture(String name) async {
        if (shots == null) return;
        for (var n = 0; n < 5; n++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.runAsync(() async {
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(_shotBoundary),
          );
          final frame = await boundary.toImage(pixelRatio: 2);
          try {
            final pixels = (await frame.toByteData(
              format: ui.ImageByteFormat.png,
            ))!;
            File('${shots.path}/$name.png')
                .writeAsBytesSync(pixels.buffer.asUint8List());
          } finally {
            frame.dispose();
          }
        });
      }

      await capture('home-1-featured-and-resume');
      for (final (id, name) in [
        ('recent', 'home-2-native-and-external-episodes'),
        ('manga_recent', 'home-3-new-chapters-and-recently-added'),
        ('most_viewed_anime', 'home-4-ranked-anime-manga-animation'),
        ('popular_characters', 'home-5-popular-characters-and-news'),
      ]) {
        await _reach(tester, id);
        await capture(name);
      }
      if (shots != null) {
        // Unmount before advancing the fake clock so the artwork cache can
        // finish its 10-second cleanup without starting more image requests.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      }
      expect(tester.takeException(), isNull);
    },
  );

  for (final (language, title, size) in [
    ('ar', 'الشخصيات الأكثر شعبية', const Size(390, 844)),
    ('en', 'Most popular characters', const Size(1280, 900)),
  ]) {
    testWidgets(
      'Home opens the popular grid without search or tabs ($language)',
      (tester) async {
        final f = _Fixture();
        await f.pump(tester, size: size, locale: Locale(language));
        await _reach(tester, 'popular_characters');
        await tester.tap(
          find.descendant(
            of: _rail('popular_characters'),
            matching: find.byType(HomeViewAllButton),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(CharactersScreen), findsOneWidget);
        expect(find.text(title), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        expect(find.byType(TabBarView), findsNothing);
        expect(find.text('المفضلة'), findsNothing);
        expect(f.native.catalogPages, [0]);

        await tester.tap(find.byKey(const ValueKey('catalog-character-0')));
        await tester.pumpAndSettle();
        expect(find.byType(CharacterDetailsScreen), findsOneWidget);
        expect(find.byType(CharacterShortcuts), findsOneWidget);
        await tester.tap(find.byType(AppBackButton));
        await tester.pumpAndSettle();
        expect(find.text(title), findsOneWidget);
        if (language == 'ar') {
          final grid = tester.widget<GridView>(find.byType(GridView));
          grid.controller!.jumpTo(grid.controller!.position.maxScrollExtent);
          await tester.pumpAndSettle();
          expect(f.native.catalogPages, [0, 1]);
        }
        await tester.tap(find.byType(AppBackButton));
        await tester.pumpAndSettle();
        expect(_rail('popular_characters'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'prefs reorder visible slots, avoid hidden work, and restore sections',
    (tester) async {
      final f = _Fixture();
      final prefs = f.scope.read(homeSectionPreferencesProvider.notifier);
      await prefs.save(
        order: [
          'latest_episodes:witanime',
          ..._ids.where((id) => id != 'latest_episodes:witanime'),
        ],
        hidden: {
          'latest_episodes:anime3rb',
          'featured',
          'recently_added',
          'popular_characters',
        },
      );
      await f.pump(tester);
      expect(f.anime3rb.episodeRequests, 0);
      expect(f.witanime.episodeRequests, 1);
      expect(f.native.characterRequests, 0);
      expect(
        f.native.mediaRequests.single,
        isNot(contains(anyOf('featured', 'recently_added'))),
      );
      expect(
        tester.getTopLeft(_rail('latest_episodes:witanime')).dy,
        lessThan(tester.getTopLeft(_rail('recent')).dy),
      );
      await prefs.reset();
      await tester.pumpAndSettle();
      expect(f.anime3rb.episodeRequests, 1);
      expect(f.native.characterRequests, 1);
      expect(
        f.native.mediaRequests.last,
        containsAll(['featured', 'recently_added']),
      );
    },
  );

  testWidgets(
    'all hidden gives a recovery message and no hidden source calls',
    (tester) async {
      final f = _Fixture();
      await f.scope
          .read(homeSectionPreferencesProvider.notifier)
          .save(order: _ids, hidden: _ids.toSet());
      await f.pump(tester);
      expect(
        find.byKey(const ValueKey('home-all-sections-hidden')),
        findsOneWidget,
      );
      expect(f.native.mediaRequests.single, isEmpty);
      expect(
        f.native.characterRequests +
            f.native.mangaRequests +
            f.native.newsRequests,
        0,
      );
      expect(f.anime3rb.episodeRequests + f.witanime.episodeRequests, 0);
    },
  );

  testWidgets('wide English Home retains manga and its news shelf', (
    tester,
  ) async {
    final f = _Fixture();
    await f.pump(
      tester,
      size: const Size(1280, 900),
      locale: const Locale('en'),
    );
    await _reach(tester, 'most_viewed_manga');
    expect(find.text('Most viewed manga'), findsOneWidget);
    await _reach(tester, 'news');
    expect(find.text('Latest news'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
