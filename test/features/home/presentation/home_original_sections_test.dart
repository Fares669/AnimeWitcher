import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/characters/presentation/character_details_screen.dart';
import 'package:animewitcher/features/characters/presentation/character_profile_panel.dart';
import 'package:animewitcher/features/characters/presentation/characters_screen.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/home_section_preferences.dart';
import 'package:animewitcher/features/home/presentation/home_sections_provider.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_section_header.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/search/data/mal_rankings.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/poster_plate.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart'
    show SynchronousFuture, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../support/debug_shots.dart';
import '../../../support/memory_storage_service.dart';
import '../../../support/arabic_surface_capture.dart'
    show captureArabicSurface, loadArabicSurfaceFonts;

const _art = 'https://home152-visual.fixture.invalid';
const _native = 'com.fares669.animewitcher.native';
const _shotBoundary = ValueKey('home-152-shot');
const _upcomingTitle = 'حلقاتك القادمة';
final _upcomingShots = Platform.environment['AW_UPCOMING_SCREEN_DIR'];
const _ids = [
  'featured',
  'continue_watching',
  upcomingEpisodesHomeSectionId,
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
  _Source(MemoryStorageService settings, this.packageName, {Dio? dio})
    : super(dio ?? Dio(), SettingsRepository(settings));

  @override
  final String packageName;

  final mediaRequests = <Set<String>>[];
  int characterRequests = 0;
  final catalogPages = <int>[];
  int episodeRequests = 0;
  int mangaRequests = 0;
  int newsRequests = 0;
  Future<void>? waitLayout;
  Future<void>? waitManga;
  Future<void>? waitNews;
  bool includeCustomRail = false;
  bool emptyManga = false;
  Future<void>? waitEpisodes;
  Future<void>? waitCharacters;
  bool emptyEpisodes = false;

  @override
  Future<List<AnimeWitcherHomeSection>> getHomeLayoutSections() async {
    if (waitLayout case final hold?) await hold;
    final wire = [
      ..._wire,
      if (includeCustomRail) ('اختيار اليوم', 'anime', 'community_today'),
    ];
    return [
    for (final (i, (title, type, index)) in wire.indexed)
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
  }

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
    if (waitEpisodes case final hold?) await hold;
    final base = packageName == 'anime3rb' ? 1 : 3;
    return MapEntry('أحدث الحلقات', [
      if (!emptyEpisodes)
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
    if (waitManga case final hold?) await hold;
    if (emptyManga) {
      return const MangaLatestChapterPage(items: [], nextOffset: 0, hasMore: false);
    }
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
    if (waitNews case final hold?) await hold;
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
    if (waitCharacters case final hold?) await hold;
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

class _UpcomingAccount extends AnimeWitcherAccountService {
  _UpcomingAccount(MemoryStorageService storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  Object? owner = 'fixture-owner';
  int watchingReads = 0;
  Completer<void>? holdWatching;
  List<MultimediaItem> watching = [
    _item('later', 3, title: 'حارس الغابة'),
    _item('next', 2, title: 'نجمة المساء', latest: true),
    _item('early', 0, title: 'رحلة الأفق'),
    _item('completed', 4, title: 'مكتمل لا يظهر'),
    _item('no-date', 1, title: 'بلا موعد'),
    _item('third-party', 1, title: 'مصدر خارجي', source: 'anime3rb'),
  ];

  @override
  bool get isSignedIn => owner != null;

  @override
  String? get accountUid => owner?.toString();

  @override
  Object? get animeLibrarySessionIdentity => owner;

  @override
  Future<AnimeWitcherLibraryPage> fetchLibraryPage({
    required LibraryCategory category,
    bool manga = false,
    AnimeWitcherLibraryCursor? cursor,
  }) async {
    expect(category, LibraryCategory.watching);
    expect(manga, isFalse);
    watchingReads++;
    final snapshot = List<MultimediaItem>.of(watching);
    if (holdWatching case final held?) await held.future;
    return AnimeWitcherLibraryPage(
      items: snapshot,
      total: snapshot.length,
      nextCursor: null,
    );
  }
}

class _UpcomingAiringTransport {
  final batches = <List<String>>[];
  final now = DateTime.now();
  bool denyTiming = false;
  Completer<void>? holdTiming;

  Dio get dio => Dio()..interceptors.add(
    InterceptorsWrapper(onRequest: (request, handler) async {
      if (!request.path.endsWith(':batchGet')) {
        handler.reject(DioException(requestOptions: request));
        return;
      }
      final documents = List<String>.from(request.data['documents'] as List);
      final mask = List<String>.from(request.data['mask']['fieldPaths'] as List);
      if (!mask.contains('nextEpTimeInSec')) {
        // The real card still warms its own CardFlight detail metadata.
        // Keep that independent batch offline and count only timing traffic.
        handler.resolve(Response<dynamic>(
          requestOptions: request,
          data: [
            for (final name in documents) {'missing': name},
          ],
        ));
        return;
      }
      final ids = documents.map((path) => path.split('/').last).toList();
      batches.add(ids);
      if (holdTiming case final held?) await held.future;
      if (denyTiming) {
        handler.resolve(Response<dynamic>(
          requestOptions: request,
          statusCode: 403,
          data: '{"error":{"status":"PERMISSION_DENIED"}}',
        ));
        return;
      }
      expect(
        mask,
        isNot(contains(anyOf('episode', 'latest_episode', 'name', 'poster_uri'))),
      );
      final response = <Map<String, Object>>[];
      for (final (index, id) in ids.indexed.toList().reversed) {
        final wait = switch (id) {
          'early' => const Duration(hours: 2, minutes: 30),
          'next' => const Duration(hours: 4, minutes: 30),
          'later' => const Duration(days: 1, hours: 1),
          'completed' => const Duration(hours: 1, minutes: 30),
          _ => null,
        };
        response.add({
          'found': {
            'name': documents[index],
            'fields': {
              'state': {'stringValue': id == 'completed' ? 'مكتمل' : 'مستمر'},
              if (wait != null)
                'nextEpTimeInSec': {
                  'integerValue': '${now.add(wait).millisecondsSinceEpoch ~/ 1000}',
                },
            },
          },
        });
      }
      expect(request.responseType, ResponseType.plain);
      handler.resolve(Response<dynamic>(
        requestOptions: request,
        data: response.map(jsonEncode).join('\n'),
      ));
    }),
  );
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

Future<void> _seedUpcomingDecodedPosters() async {
  // The real MultimediaCard asks CachedNetworkImage for this resized key.
  // Put predecoded fixture images in Flutter's cache, as if those correctly
  // sized posters were already on this device. No widget is replaced.
  final width = artworkDisplayDecodeWidth(
    paintedWidth: 130,
    devicePixelRatio: 1,
    highQuality: highQualityArtwork.value,
    sizeHighQualityToDisplay: true,
  );
  for (var i = 0; i < 5; i++) {
    final codec = await ui.instantiateImageCodec(
      Uint8List.fromList(await _image(i)),
    );
    final frame = await codec.getNextFrame();
    codec.dispose();
    final provider = CachedNetworkImageProvider(
      '$_art/$i.png',
      cacheManager: posterCacheManager,
    );
    for (final decodeWidth in {width, null}) {
      final key = await ResizeImage.resizeIfNeeded(decodeWidth, null, provider)
          .obtainKey(ImageConfiguration.empty);
      imageCache.putIfAbsent(
        key,
        () => OneFrameImageStreamCompleter(
          SynchronousFuture(ImageInfo(image: frame.image.clone())),
        ),
      );
      expect(imageCache.statusForKey(key).tracked, isTrue);
    }
    frame.image.dispose();
  }
}

class _Fixture {
  _Fixture({bool upcoming = false, MemoryStorageService? persistedStorage})
    : storage = persistedStorage ?? MemoryStorageService() {
    if (upcoming) {
      account = _UpcomingAccount(storage);
      transport = _UpcomingAiringTransport();
    }
    native = _Source(storage, _native, dio: transport?.dio);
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
        if (account case final signedIn?)
          animeWitcherAccountServiceProvider.overrideWithValue(signedIn),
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

  final MemoryStorageService storage;
  _UpcomingAccount? account;
  _UpcomingAiringTransport? transport;
  late final _Source native, anime3rb, witanime;
  late final ProviderContainer scope;
  int oldRankingRequests = 0;

  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    Locale locale = const Locale('ar'),
    bool settle = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    if (account != null) {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
    }
    addTearDown(tester.view.reset);
    addTearDown(scope.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: account == null
              ? AppTheme.createDarkTheme(null)
              : AppTheme.createPaletteTheme(AppTheme.oceanPalette),
          home: const RepaintBoundary(key: _shotBoundary, child: HomeScreen()),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    }
  }
}

Future<void> _onlyShow(_Fixture f, Set<String> ids) => f.scope
    .read(homeSectionPreferencesProvider.notifier)
    .save(
      order: _ids,
      hidden: _ids.where((entry) => !ids.contains(entry)).toSet(),
    );

// Loading artwork keeps the shared shimmer ticking while the local fixture
// has ready catalogue text. Observe bounded rendered frames, not global idle.
Future<void> _pumpHomeFrames(WidgetTester tester, {int frames = 10}) async {
  for (var frame = 0; frame < frames; frame++) {
    await tester.pump(const Duration(milliseconds: 32));
  }
}

Future<void> _mountWithHeldSection(
  WidgetTester tester,
  _Fixture f, {
  Size size = const Size(390, 844),
  Locale locale = const Locale('en'),
}) async {
  await f.pump(tester, size: size, locale: locale, settle: false);
  await _pumpHomeFrames(tester);
  expect(f.scope.read(homeDataProvider), isA<HomeSuccess>());
}

Finder _homeLoadingStatus(WidgetTester tester) => find.bySemanticsLabel(
  AppLocalizations.of(tester.element(find.byType(HomeScreen)))!.loading,
);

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
      await _pumpHomeFrames(tester);
      return;
    }
    controller.jumpTo(
      (controller.offset + 500)
          .clamp(0, controller.position.maxScrollExtent)
          .toDouble(),
    );
    await _pumpHomeFrames(tester);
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
    if (debugShotDirectory() != null || _upcomingShots?.isNotEmpty == true) {
      await loadArabicSurfaceFonts();
    }
    if (debugShotDirectory() != null) {
      final bytes = {
        '/banner.png': await _image(0, banner: true),
        for (var n = 0; n < 5; n++) '/$n.png': await _image(n),
      };
      // Match the Details/Profile captures: place real fixture bytes in
      // the same local cache the card uses, without HTTP or test-zone IO.
      await posterCacheManager.config.repo.open();
      await posterCacheManager.config.repo.close();
      await posterCacheManager.config.fileSystem.createFile('initialization');
      for (final entry in bytes.entries) {
        final url = '$_art${entry.key}';
        await posterCacheManager.putFile(
          url,
          Uint8List.fromList(entry.value),
          fileExtension: 'png',
          maxAge: const Duration(hours: 1),
        );
        final cached = await posterCacheManager.getFileFromCache(url);
        expect(await cached?.file.exists(), isTrue);
      }
    }
  });
  tearDownAll(() async {
    if (debugShotDirectory() != null || _upcomingShots?.isNotEmpty == true) {
      imageCache
        ..clear()
        ..clearLiveImages();
      await posterCacheManager.dispose();
    }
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

  testWidgets('native Home restarts with all populated public rails while refresh is held', (
    tester,
  ) async {
    final storage = MemoryStorageService();
    final first = _Fixture(persistedStorage: storage);
    first.native.includeCustomRail = true;
    await _onlyShow(first, {
      'continue_watching', 'recent', 'manga_recent', 'recently_added',
      'latest_episodes:anime3rb', 'popular_characters', 'news',
    });
    await first.pump(tester, settle: false);
    await _pumpHomeFrames(tester);
    expect(first.native.mangaRequests, 1);
    expect(first.native.newsRequests, 1);
    expect(first.anime3rb.episodeRequests, 1);
    expect(first.witanime.episodeRequests, 0);
    expect(first.native.characterRequests, 1);
    expect((first.scope.read(homeDataProvider) as HomeSuccess).latestManga, hasLength(5));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    final pending = Completer<void>();
    final reopened = _Fixture(persistedStorage: storage);
    reopened.native
      ..waitLayout = pending.future
      ..waitManga = pending.future
      ..waitNews = pending.future
      ..waitCharacters = pending.future;
    reopened.anime3rb.waitEpisodes = pending.future;
    await reopened.pump(tester, settle: false);
    await _pumpHomeFrames(tester);
    // New provider instances have returned nothing; all three public feed
    // types and the custom layout still come from the first process's disk.
    expect(reopened.native.mediaRequests, isEmpty);
    expect(reopened.native.mangaRequests, 1);
    expect(reopened.native.newsRequests, 1);
    expect(reopened.anime3rb.episodeRequests, 1);
    expect(reopened.witanime.episodeRequests, 0);
    expect(reopened.native.characterRequests, 1);
    for (final id in [
      'continue_watching', 'recent', 'latest_episodes:anime3rb', 'manga_recent',
      'recently_added', 'popular_characters', 'news', 'catalog:anime:community_today:',
    ]) {
      await _reach(tester, id);
      expect(_rail(id), findsOneWidget);
    }
    expect(_rail('latest_episodes:witanime'), findsNothing);
    expect(_homeLoadingStatus(tester), findsNothing);

    pending.completeError(StateError('offline during refresh'));
    await _pumpHomeFrames(tester);
    expect((reopened.scope.read(homeDataProvider) as HomeSuccess).latestManga, hasLength(5));
    tester.widget<CustomScrollView>(_scroll).controller!.jumpTo(0);
    await _pumpHomeFrames(tester);
    await _reach(tester, 'manga_recent');
    expect(find.byWidgetPredicate(
      (widget) => widget is MultimediaCard && widget.episodeBadge == 'الفصل ٦٠',
    ), findsWidgets);

    reopened.native
      ..waitLayout = null
      ..waitManga = null
      ..waitNews = null
      ..emptyManga = true;
    await reopened.scope.read(homeDataProvider.notifier).fetch(keepCurrent: true);
    await _pumpHomeFrames(tester);
    expect((reopened.scope.read(homeDataProvider) as HomeSuccess).latestManga, isEmpty);
    expect(storage.getString('home_chapters_snapshot_v1:$_native'), isNull);
    expect(tester.takeException(), isNull);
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

  testWidgets('Arabic Home renders the native upcoming shelf and toggles it', (
    tester,
  ) async {
    final f = _Fixture(upcoming: true);
    final output = _upcomingShots;
    if (output?.isNotEmpty == true) {
      await tester.runAsync(_seedUpcomingDecodedPosters);
    }
    // Hide unrelated catalogue artwork to capture the real Home rail and its
    // adjacent resume shelf at phone size. No data or UI is mocked visually.
    await _onlyShow(f, {'continue_watching', upcomingEpisodesHomeSectionId});
    await f.pump(tester, settle: false, size: const Size(428, 926));
    await _pumpHomeFrames(tester, frames: 22);

    final rail = _rail(upcomingEpisodesHomeSectionId);
    Finder inside(Finder finder) => find.descendant(of: rail, matching: finder);
    expect(inside(find.text(_upcomingTitle)), findsOneWidget);
    expect(inside(find.text('بعد ساعتين')), findsOneWidget);
    expect(inside(find.text('بعد 4 ساعات')), findsOneWidget);
    expect(inside(find.text('بعد يوم')), findsOneWidget);
    expect(find.text('مكتمل لا يظهر'), findsNothing);
    expect(find.text('بلا موعد'), findsNothing);
    expect(find.text('مصدر خارجي'), findsNothing);
    expect(inside(find.text('الحلقة 11')), findsNothing);
    expect(f.account!.watchingReads, 1);
    expect(f.transport!.batches, [
      ['later', 'next', 'early', 'completed', 'no-date'],
    ]);
    expect(
      tester.getTopLeft(_rail('continue_watching')).dy,
      lessThan(tester.getTopLeft(rail).dy),
    );
    expect(
      tester.getCenter(inside(find.text('رحلة الأفق'))).dx,
      greaterThan(tester.getCenter(inside(find.text('نجمة المساء'))).dx),
    );

    if (output != null && output.isNotEmpty) {
      final decoded = inside(find.byElementPredicate((element) {
        final widget = element.widget;
        return widget is RawImage &&
            widget.image != null &&
            (element.findAncestorWidgetOfExactType<FallbackPosterImage>()
                ?.imageUrl.startsWith(_art) ?? false);
      }));
      await _pumpHomeFrames(tester, frames: 22);
      expect(inside(find.byType(FallbackPosterImage)), findsNWidgets(3));
      debugPrint('Upcoming poster frames decoded: ${decoded.evaluate().length}');
      await tester.runAsync(() async {
        final dir = Directory(output)..createSync(recursive: true);
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(_shotBoundary),
        );
        final frame = await boundary.toImage(pixelRatio: 2);
        try {
          final png = (await frame.toByteData(format: ui.ImageByteFormat.png))!;
          File('${dir.path}/upcoming-episodes-home-ar.png')
              .writeAsBytesSync(png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes));
        } finally {
          frame.dispose();
        }
      });
    }

    await tester.tap(inside(find.byType(HomeViewAllButton)));
    await _pumpHomeFrames(tester, frames: 20);
    expect(find.byType(ViewAllScreen), findsOneWidget);
    expect(find.text('بعد ساعتين'), findsOneWidget);
    expect(f.account!.watchingReads, 1);
    expect(f.transport!.batches, hasLength(1));
    await tester.tap(find.byType(AppBackButton));
    await _pumpHomeFrames(tester, frames: 20);

    final cache = f.scope.read(animeWitcherWatchingShelfCacheProvider);
    final owner = f.account!.animeLibrarySessionIdentity;
    cache.applyCategory(
      owner: owner,
      url: 'https://animewitcher.com/watch/early',
      category: LibraryCategory.completed,
    );
    await _pumpHomeFrames(tester);
    expect(inside(find.text('رحلة الأفق')), findsNothing);
    expect(inside(find.byType(MultimediaCard)), findsNWidgets(2));

    await _onlyShow(f, {'continue_watching'});
    await _pumpHomeFrames(tester);
    expect(rail, findsNothing);
    await _onlyShow(f, {'continue_watching', upcomingEpisodesHomeSectionId});
    await _pumpHomeFrames(tester, frames: 20);
    expect(inside(find.text(_upcomingTitle)), findsOneWidget);
    expect(inside(find.text('رحلة الأفق')), findsNothing);
    expect(f.account!.watchingReads, 1);
    expect(f.transport!.batches, hasLength(1));

    f.account!.owner = null;
    f.scope.read(accountDataRevisionProvider.notifier).bump();
    await _pumpHomeFrames(tester);
    expect(find.text(_upcomingTitle), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    if (output?.isNotEmpty == true) await tester.pump(const Duration(seconds: 11));
    expect(tester.takeException(), isNull);
  });

  testWidgets('initially hidden upcoming shelf makes no Watching or timing read', (
    tester,
  ) async {
    final f = _Fixture(upcoming: true);
    await _onlyShow(f, {'continue_watching'});
    await f.pump(tester, settle: false);
    await _pumpHomeFrames(tester);
    expect(find.text(_upcomingTitle), findsNothing);
    expect(f.account!.watchingReads, 0);
    expect(f.transport!.batches, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('upcoming Home paints last result after restart while timing refresh is held', (
    tester,
  ) async {
    final f = _Fixture(upcoming: true);
    await _onlyShow(f, {upcomingEpisodesHomeSectionId});
    await f.pump(tester, settle: false);
    await _pumpHomeFrames(tester, frames: 22);
    expect(find.text('رحلة الأفق'), findsOneWidget);
    final key = f.storage.settings.keys.singleWhere(
      (key) => key.startsWith('native_watching_shelf_v1:'),
    );
    final data = jsonDecode(f.storage.getString(key)!) as Map;
    expect(data['schema'], 3);
    final timings = data['airing'] as Map;
    expect(timings['early']['unixTime'], isA<int>());
    expect(timings['next']['unixTime'], isA<int>());

    // A fresh process has only the persisted settings box, not any old
    // provider, image, or in-memory timing cache. Make the timing metadata
    // stale while its recorded broadcast deadlines are still in the future.
    final restartedStorage = MemoryStorageService()
      ..settings.addAll(f.storage.settings);
    final at = DateTime.now().millisecondsSinceEpoch;
    for (final value in timings.values) {
      value['observedAtMs'] = at - const Duration(minutes: 30).inMilliseconds;
      value['expiresAtMs'] = at - const Duration(minutes: 10).inMilliseconds;
    }
    await restartedStorage.setString(key, jsonEncode(data));
    await tester.pumpWidget(const SizedBox.shrink());

    final restarted = _Fixture(upcoming: true, persistedStorage: restartedStorage);
    final timing = Completer<void>();
    final membership = Completer<void>();
    restarted.transport!.holdTiming = timing;
    restarted.account!.holdWatching = membership;
    await restarted.pump(tester, settle: false);
    await _pumpHomeFrames(tester, frames: 8);
    final rail = _rail(upcomingEpisodesHomeSectionId);
    expect(find.descendant(of: rail, matching: find.text('رحلة الأفق')), findsOneWidget);
    expect(find.descendant(of: rail, matching: find.text('بعد ساعتين')), findsOneWidget);
    expect(find.descendant(of: rail, matching: find.byType(AnimePosterShimmer)), findsNothing);
    expect(restarted.account!.watchingReads, 0);
    expect(restarted.transport!.batches, hasLength(1));
    expect(timing.isCompleted, isFalse);

    timing.complete();
    membership.complete();
    await _pumpHomeFrames(tester, frames: 12);
    expect(find.text('رحلة الأفق'), findsOneWidget);
    expect(restarted.account!.watchingReads, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('upcoming loading, failure and retry remain visible in Home', (
    tester,
  ) async {
    final f = _Fixture(upcoming: true);
    final held = Completer<void>();
    f.account!.holdWatching = held;
    f.transport!.denyTiming = true;
    await _onlyShow(f, {upcomingEpisodesHomeSectionId});
    await f.pump(tester, settle: false);
    await _pumpHomeFrames(tester, frames: 12);
    final rail = _rail(upcomingEpisodesHomeSectionId);
    expect(find.descendant(of: rail, matching: find.byType(AnimePosterShimmer)),
        findsWidgets);
    expect(f.account!.watchingReads, 1);
    held.complete();
    await _pumpHomeFrames(tester, frames: 22);
    expect(find.text('تعذّر تحميل مواعيد حلقاتك القادمة.'), findsOneWidget);
    expect(f.transport!.batches, hasLength(1));
    f.transport!.denyTiming = false;
    final retry = AppLocalizations.of(tester.element(rail))!.retry;
    await tester.tap(find.descendant(of: rail, matching: find.text(retry)));
    await _pumpHomeFrames(tester, frames: 22);
    expect(find.text('رحلة الأفق'), findsOneWidget);
    expect(find.text('تعذّر تحميل مواعيد حلقاتك القادمة.'), findsNothing);
    expect(f.account!.watchingReads, 1, reason: 'retry timing, not membership');
    expect(f.transport!.batches, hasLength(2));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('new owner loads while previous Watching request is still held', (
    tester,
  ) async {
    final f = _Fixture(upcoming: true);
    final held = Completer<void>();
    f.account!.holdWatching = held;
    f.account!.watching = [_item('early', 0, title: 'old account')];
    await _onlyShow(f, {upcomingEpisodesHomeSectionId});
    await f.pump(tester, settle: false);
    await _pumpHomeFrames(tester, frames: 12);
    expect(f.account!.watchingReads, 1);
    f.account!
      ..owner = 'new-owner'
      ..holdWatching = null
      ..watching = [_item('next', 2, title: 'new account')];
    f.scope.read(accountDataRevisionProvider.notifier).bump();
    await _pumpHomeFrames(tester, frames: 22);
    expect(find.text('new account'), findsOneWidget);
    expect(find.text('old account'), findsNothing);
    expect(f.account!.watchingReads, 2);
    held.complete();
    await _pumpHomeFrames(tester);
    expect(find.text('old account'), findsNothing);
    expect(find.text('new account'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('English Home aligns New Chapters with its neighboring shelves', (
    tester,
  ) async {
    final f = _Fixture();
    await _onlyShow(f, {'recent', 'manga_recent', 'recently_added'});
    await f.pump(tester, locale: const Locale('en'), settle: false);
    await _pumpHomeFrames(tester, frames: 14);
    final shots = debugShotDirectory();
    try {
      if (shots != null) {
        final placeholders = find.descendant(
          of: find.byKey(_shotBoundary),
          matching: find.byType(PosterPlate),
        );
        // Compare the same ready state, not whichever decode happened to
        // complete by a fixed wall-clock delay on this runner.
        for (var n = 0; n < 100 && placeholders.evaluate().isNotEmpty; n++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(
          placeholders,
          findsNothing,
          reason: 'Seeded poster art is ready.',
        );
        await tester.pump(const Duration(milliseconds: 150));
      }
      await captureArabicSurface(tester, _shotBoundary, 'home-new-chapters-en');
      final titleRight = <double>[];
      final actionLeft = <double>[];
      final titleTop = <double>[];
      for (final label in ['New episodes', 'New chapters', 'Recently added']) {
        final header = find.byWidgetPredicate(
          (widget) => widget is HomeSectionHeader && widget.title == label,
        );
        final title = find.descendant(of: header, matching: find.text(label));
        final action = find.descendant(
          of: header,
          matching: find.byType(HomeViewAllButton),
        );
        titleRight.add(tester.getTopRight(title).dx);
        titleTop.add(tester.getTopLeft(title).dy);
        actionLeft.add(tester.getTopLeft(action).dx);
      }
      debugPrint('Home title-right=$titleRight action-left=$actionLeft');
      expect(titleTop[0], lessThan(titleTop[1]));
      expect(titleTop[1], lessThan(titleTop[2]));
      expect(titleRight[1], closeTo(titleRight[0], .5));
      expect(titleRight[1], closeTo(titleRight[2], .5));
      expect(actionLeft[1], closeTo(actionLeft[0], .5));
      expect(actionLeft[1], closeTo(actionLeft[2], .5));
      expect(f.native.mediaRequests, [
        {'recent', 'recently_added'},
      ]);
      expect(f.native.mangaRequests, 1);
    } finally {
      if (shots != null) {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      }
    }
    expect(tester.takeException(), isNull);
  });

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
        await _pumpHomeFrames(tester, frames: 22);
        expect(find.byType(CharactersScreen), findsOneWidget);
        expect(find.text(title), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        expect(find.byType(TabBarView), findsNothing);
        expect(find.text('المفضلة'), findsNothing);
        expect(f.native.catalogPages, [0]);

        await tester.tap(find.byKey(const ValueKey('catalog-character-0')));
        await _pumpHomeFrames(tester, frames: 22);
        expect(find.byType(CharacterDetailsScreen), findsOneWidget);
        expect(find.byType(CharacterShortcuts), findsOneWidget);
        await tester.tap(find.byType(AppBackButton));
        await _pumpHomeFrames(tester, frames: 22);
        expect(find.text(title), findsOneWidget);
        if (language == 'ar') {
          final grid = tester.widget<GridView>(find.byType(GridView));
          grid.controller!.jumpTo(grid.controller!.position.maxScrollExtent);
          await _pumpHomeFrames(tester, frames: 22);
          expect(f.native.catalogPages, [0, 1]);
        }
        await tester.tap(find.byType(AppBackButton));
        await _pumpHomeFrames(tester, frames: 22);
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

  for (final (id, language, size) in [
    ('latest_episodes:anime3rb', 'en', const Size(390, 844)),
    ('latest_episodes:witanime', 'ar', const Size(1280, 900)),
    ('popular_characters', 'en', const Size(390, 844)),
  ]) {
    testWidgets('Home pending-section does not report empty yet: $id', (
      tester,
    ) async {
      final f = _Fixture();
      final response = Completer<void>();
      final source = switch (id) {
        'latest_episodes:anime3rb' => f.anime3rb,
        'latest_episodes:witanime' => f.witanime,
        _ => f.native,
      };
      if (id == 'popular_characters') {
        source.waitCharacters = response.future;
      } else {
        source.waitEpisodes = response.future;
      }
      await _onlyShow(f, {id});
      await _mountWithHeldSection(
        tester,
        f,
        size: size,
        locale: Locale(language),
      );
      expect(source.episodeRequests + source.characterRequests, 1);
      expect(_rail(id), findsNothing);
      await tester.pump(const Duration(seconds: 4));
      final loading = _homeLoadingStatus(tester);
      expect(loading, findsOneWidget);
      final status = tester.getSemantics(loading).getSemanticsData();
      expect(status.flagsCollection.isLiveRegion, isTrue);
      for (final action in [
        ui.SemanticsAction.tap,
        ui.SemanticsAction.scrollLeft,
        ui.SemanticsAction.scrollRight,
      ]) {
        expect(status.hasAction(action), isFalse);
      }
      final skeletons = find.byType(AnimePosterShimmer);
      expect(skeletons, findsWidgets);
      expect(skeletons.hitTestable(), findsNothing);
      final originalViewport = tester.element(_scroll);
      final scrollController = tester
          .widget<CustomScrollView>(_scroll)
          .controller!;
      final originalOffset = scrollController.offset;
      final emptyLabel = language == 'en'
          ? 'Nothing to show right now'
          : 'لا توجد أعمال معروضة الآن';
      final showedEmptyBeforeArrival = find
          .text(emptyLabel)
          .hitTestable()
          .evaluate()
          .isNotEmpty;
      debugPrint(
        'C2_HOME_PENDING $id main=ready section=pending falseEmpty=$showedEmptyBeforeArrival',
      );
      response.complete();
      await _pumpHomeFrames(tester);
      expect(_rail(id), findsOneWidget);
      expect(find.text(emptyLabel), findsNothing);
      expect(_homeLoadingStatus(tester), findsNothing);
      // Flutter may replace the ScrollPosition when the existing ready and
      // empty scroll physics differ. Retain the host, controller and offset.
      expect(tester.element(_scroll), same(originalViewport));
      expect(
        tester.widget<CustomScrollView>(_scroll).controller,
        same(scrollController),
      );
      expect(scrollController.offset, originalOffset);
      expect(source.episodeRequests + source.characterRequests, 1);
      expect(tester.takeException(), isNull);
      expect(showedEmptyBeforeArrival, isFalse);
    });
  }

  testWidgets(
    'Home pending-section genuine empty response still shows Refresh',
    (tester) async {
      final f = _Fixture();
      final response = Completer<void>();
      f.anime3rb
        ..waitEpisodes = response.future
        ..emptyEpisodes = true;
      await _onlyShow(f, {'latest_episodes:anime3rb'});
      await _mountWithHeldSection(tester, f);
      response.complete();
      await _pumpHomeFrames(tester);
      expect(
        find.text('Nothing to show right now').hitTestable(),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(FilledButton, 'Refresh').hitTestable(),
        findsOneWidget,
      );
      expect(_rail('latest_episodes:anime3rb'), findsNothing);
      expect(f.anime3rb.episodeRequests, 1);
      expect(f.witanime.episodeRequests, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Home pending-section error still allows section-only Retry', (
    tester,
  ) async {
    final f = _Fixture();
    final response = Completer<void>();
    f.native.waitCharacters = response.future;
    await _onlyShow(f, {'popular_characters'});
    await _mountWithHeldSection(tester, f);
    response.completeError(StateError('fixture character page failed'));
    await _pumpHomeFrames(tester);
    expect(
      find.text('Could not load this section.').hitTestable(),
      findsOneWidget,
    );
    expect(find.text('Nothing to show right now'), findsNothing);
    expect(f.native.characterRequests, 1);
    expect(f.native.mediaRequests.length, 1);
    final retry = find.widgetWithText(TextButton, 'Retry').hitTestable();
    expect(retry, findsOneWidget);
    f.native.waitCharacters = null;
    await tester.tap(retry);
    await _pumpHomeFrames(tester);
    expect(find.text('Could not load this section.'), findsNothing);
    expect(find.text('Hana').hitTestable(), findsOneWidget);
    expect(f.native.characterRequests, 2);
    expect(f.native.mediaRequests.length, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Home pending-section keeps an already ready rail mounted', (
    tester,
  ) async {
    final f = _Fixture();
    final response = Completer<void>();
    f.anime3rb.waitEpisodes = response.future;
    await _onlyShow(f, {'recent', 'latest_episodes:anime3rb'});
    await _mountWithHeldSection(tester, f);
    final recent = _rail('recent');
    final original = tester.element(recent);
    expect(find.text('New episodes').hitTestable(), findsOneWidget);
    expect(find.text('Nothing to show right now'), findsNothing);
    expect(_rail('latest_episodes:anime3rb'), findsNothing);
    response.complete();
    await _pumpHomeFrames(tester);
    expect(tester.element(recent), same(original));
    expect(_rail('latest_episodes:anime3rb'), findsOneWidget);
    expect(f.anime3rb.episodeRequests, 1);
    expect(f.native.mediaRequests, [
      {'recent'},
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Home pending-section never hides an independent section error', (
    tester,
  ) async {
    final f = _Fixture();
    final episodes = Completer<void>();
    final characters = Completer<void>();
    f.anime3rb.waitEpisodes = episodes.future;
    f.native.waitCharacters = characters.future;
    await _onlyShow(f, {'latest_episodes:anime3rb', 'popular_characters'});
    await _mountWithHeldSection(tester, f);
    expect(_homeLoadingStatus(tester), findsOneWidget);
    characters.completeError(StateError('fixture character page failed'));
    await _pumpHomeFrames(tester);
    expect(
      find.text('Could not load this section.').hitTestable(),
      findsOneWidget,
    );
    expect(
      find.widgetWithText(TextButton, 'Retry').hitTestable(),
      findsOneWidget,
    );
    expect(_homeLoadingStatus(tester), findsNothing);
    expect(_rail('latest_episodes:anime3rb'), findsNothing);
    episodes.complete();
    await _pumpHomeFrames(tester);
    expect(_rail('latest_episodes:anime3rb'), findsOneWidget);
    expect(_rail('popular_characters'), findsOneWidget);
    expect(find.text('Could not load this section.'), findsOneWidget);
    expect(f.anime3rb.episodeRequests, 1);
    expect(f.native.characterRequests, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Home pending-section hidden before response stays hidden', (
    tester,
  ) async {
    final f = _Fixture();
    final episodes = Completer<void>();
    f.anime3rb.waitEpisodes = episodes.future;
    await _onlyShow(f, {'latest_episodes:anime3rb'});
    await _mountWithHeldSection(tester, f);
    expect(_homeLoadingStatus(tester), findsOneWidget);
    await _onlyShow(f, {});
    await _pumpHomeFrames(tester);
    final allHidden = find.byKey(const ValueKey('home-all-sections-hidden'));
    expect(allHidden.hitTestable(), findsOneWidget);
    expect(_homeLoadingStatus(tester), findsNothing);
    episodes.complete();
    await _pumpHomeFrames(tester);
    expect(allHidden.hitTestable(), findsOneWidget);
    expect(_rail('latest_episodes:anime3rb'), findsNothing);
    expect(f.anime3rb.episodeRequests, 1);
    expect(f.native.mediaRequests.length, 1);
    expect(tester.takeException(), isNull);
  });
}
