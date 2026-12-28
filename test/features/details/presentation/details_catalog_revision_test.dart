import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/network/dio_client_provider.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/providers/locale_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/franchise_works.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/characters/presentation/character_portrait_image.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/details_screen.dart';
import 'package:animewitcher/features/details/presentation/extra_anime_list_screen.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_desktop_hero.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_extra_tabs.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_poster_grid.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/home_section_preferences.dart';
import 'package:animewitcher/features/home/presentation/home_sections_provider.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
// Keep the same Material compatibility API as DetailsScreen.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/memory_storage_service.dart';
import '../../../support/arabic_surface_capture.dart';
import '../../../support/debug_shots.dart';
import '../../../support/settle_loading_layout.dart';

const _url = 'https://animewitcher.com/watch/source-anime';
const _sourceTitle = 'مغامرة الاختبار';
const _open = 'Open measured Details';

final class _Storage extends MemoryStorageService {
  @override
  List<Map<String, dynamic>> getWatchHistory() => const [];
  @override
  String getLanguage() => getString('language') ?? 'ar';

  @override
  Future<void> setLanguage(String value) => setString('language', value);
  @override
  int getPosition(String url) => 0;
  @override
  Future<Map<String, Map<String, dynamic>>> getAllDownloadMetadata() async =>
      const {};
}

final class _EmptyDownloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];
}

final class _EmptyResume extends ContinueWatchingNotifier {
  @override
  List<HistoryItem> build() => const [];
}

final class _LocaleHomeData extends HomeData {
  _LocaleHomeData(this.item);

  final MultimediaItem item;

  @override
  HomeState build() => HomeSuccess({
    'الأنميات الأكثر مشاهدة': [item],
  });
}

final class _EmptyHistory extends WatchHistory {
  @override
  List<HistoryItem> build() => const [];
}

final class _EmptyLibrary extends Library {
  @override
  LibraryState build() =>
      const LibraryEmpty(LibraryCategory.favorite, LibraryMediaKind.anime);

  @override
  bool isFavorite(String url, {String? providerId}) => false;

  @override
  LibraryCategory? itemCategory(
    String url, {
    String? providerId,
    bool manga = false,
  }) => null;
}

final class _GuestAccount extends AnimeWitcherAccountService {
  _GuestAccount(_Storage storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async => const AnimeWitcherCommentPage(
    items: <AnimeWitcherComment>[],
    cursor: null,
    hasMore: false,
  );
}

final class _Manager extends ExtensionManager {
  _Manager(this._source);
  final AnimeWitcherProvider _source;

  @override
  List<AnimeWitcherProvider> build() => [_source];
}

final class _Native extends AnimeWitcherNativeProvider {
  _Native(Dio dio, _Storage storage, _Catalog catalog)
    : _catalog = catalog,
      super(
        dio,
        SettingsRepository(storage),
        algoliaSearchApiKey: 'local-details-fixture',
        isEcchiHidden: () => catalog.hide,
        resolveAnimeByMalIds: catalog.relatedHits,
      );

  final _Catalog _catalog;
  int relatedCalls = 0;

  @override
  Future<List<Actor>> getCast(String url) {
    final pending = _catalog.holdNextCast;
    _catalog.holdNextCast = null;
    return pending?.future ?? super.getCast(url);
  }

  @override
  Future<List<MultimediaItem>?> getNativeFranchiseWorks(String url) {
    relatedCalls++;
    return super.getNativeFranchiseWorks(url);
  }
}

final class _DeferredSections extends _Native {
  _DeferredSections(super.dio, super.storage, super.catalog);

  final basic = Completer<void>();
  var trailers = Completer<List<Trailer>>();
  var similar = Completer<SimilarAnimePage>();
  int similarReads = 0;

  @override
  Future<MultimediaItem> getDetails(String url) async {
    await basic.future;
    return super.getDetails(url);
  }

  @override
  Future<List<Trailer>> getTrailers(String url) => trailers.future;

  @override
  Future<SimilarAnimePage> getRecommendationsPage(
    String url, {
    bool includeAll = false,
  }) {
    similarReads++;
    return similar.future;
  }
}

Map<String, dynamic> _hit(
  String id,
  String title, {
  int? malId,
  bool hidden = false,
}) => {
  'objectID': id,
  'anime_id': id,
  'name': title,
  'tags': hidden ? ['ecchi'] : ['دراما'],
  'mal_id': ?malId,
};

typedef _Work = (
  String id,
  String title,
  String? start,
  String tag,
  String type,
);
const _sourceWork = (
  'source-anime',
  _sourceTitle,
  '2023-03-04',
  'دراما',
  'مسلسل',
);
const _smallWorks = <_Work>[
  _sourceWork,
  ('related-filtered', 'Related tagged', '2024-01-03', 'ecchi', 'مسلسل'),
  ('related-ok', 'Related safe', '2022-01-03', 'دراما', 'مسلسل'),
];
const _longWorks = <_Work>[
  ('last', 'عمل بدون تاريخ', null, 'دراما', 'خاص'),
  ('film-2026', 'الفيلم الختامي', '2026-02-13', 'دراما', 'فيلم'),
  ('film-2023', 'فيلم الميناء', '2023-11-04', 'دراما', 'فيلم'),
  ('ova-1999', 'أوفا البحر', '1999-01-04', 'دراما', 'اوفا'),
  _sourceWork,
  ('film-2002', 'فيلم المدينة', '2002-10-10', 'دراما', 'فيلم'),
  ('first', 'بداية السلسلة', '1998-09-11', 'دراما', 'مسلسل'),
  ('series-2024', 'رحلة إلى الجزر', '2024-01-07', 'دراما', 'مسلسل'),
];
const _posterHost = 'https://franchise-art.fixture.invalid';
String _poster(String id) => '$_posterHost/$id.png';

final class _Catalog {
  _Catalog({
    this.works = _smallWorks,
    this.withArt = false,
    this.withSynopsis = false,
  });
  final List<_Work> works;
  final bool withArt;
  final bool withSynopsis;
  int synopsisReads = 0;
  bool hide = false;
  bool failFranchise = false;
  bool withoutFranchise = false;
  int fallbackQueries = 0;
  List<Map<String, dynamic>>? similarHits;
  int similarPosts = 0;
  int basicReads = 0;
  int relatedBatches = 0;
  Completer<void>? holdNextSimilar;
  Completer<void>? holdNextFranchise;
  Completer<List<Actor>>? holdNextCast;

  Future<List<Map<String, dynamic>>> relatedHits(Iterable<int> ids) async {
    relatedBatches++;
    return [
      if (ids.contains(11)) _hit('related-ok', 'Related safe', malId: 11),
      if (ids.contains(12))
        _hit('related-filtered', 'Related tagged', malId: 12, hidden: true),
    ];
  }

  Map<String, Object> _record(_Work work) {
    final (id, title, start, tag, type) = work;
    return {
      'document': {
        'name': 'projects/fixture/databases/(default)/documents/anime_list/$id',
        'fields': {
          if (withoutFranchise)
            'mal_id': {'integerValue': '990001'}
          else
            'franchise_id': {'stringValue': 'same-franchise'},
          'name': {'stringValue': title},
          'type': {'stringValue': type},
          if (withArt) 'poster_uri': {'stringValue': _poster(id)},
          'tags': {
            'arrayValue': {
              'values': [
                {'stringValue': tag},
              ],
            },
          },
          'details': {
            'mapValue': {
              'fields': {
                if (start != null) 'start_date': {'stringValue': start},
              },
            },
          },
        },
      },
    };
  }

  Dio createDio() => Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          final path = options.uri.path;
          Object data = <String, dynamic>{};
          var status = 200;
          final id = options.uri.pathSegments.lastOrNull;
          final detail = id == _sourceWork.$1
              ? _sourceWork
              : works.where((work) => work.$1 == id).firstOrNull;
          if (detail != null &&
              (path.contains('/indexes/series/') ||
                  path.contains('/documents/anime_list/'))) {
            basicReads++;
            final (itemId, title, start, tag, type) = detail;
            final raw = <String, dynamic>{
              'objectID': itemId,
              'anime_id': itemId,
              'name': title,
              'tags': [tag],
              'type': type,
              if (withoutFranchise)
                'mal_id': 990001
              else
                'franchise_id': 'same-franchise',
              if (withSynopsis) 'mal_id': 990001,
              if (withArt) 'poster_uri': _poster(itemId),
              'details': {if (start != null) 'start_date': start},
            };
            data = path.contains('/indexes/series/')
                ? raw
                : _record(detail)['document']!;
          } else if (path.endsWith(':runQuery') &&
              '${options.data}'.contains('franchise_id')) {
            relatedBatches++;
            final hold = holdNextFranchise;
            holdNextFranchise = null;
            if (hold != null) await hold.future;
            status = failFranchise ? 503 : 200;
            data = [for (final work in works) _record(work)];
          } else if (options.uri.host == 'graphql.anilist.co' &&
              '${options.data}'.contains('AnimeSynopsis')) {
            synopsisReads++;
            data = {
              'data': {
                'Media': {
                  'id': 990002,
                  'idMal': 990001,
                  'type': 'ANIME',
                  'format': 'TV',
                  'startDate': {'year': 2023},
                  'description': 'The local English story.',
                },
              },
            };
          } else if (options.uri.host == 'graphql.anilist.co' &&
              '${options.data}'.contains('relations')) {
            fallbackQueries++;
            data = {
              'data': {
                'Media': {
                  'idMal': 990001,
                  'relations': {
                    'edges': [
                      {
                        'relationType': 'SIDE_STORY',
                        'node': {'idMal': 11},
                      },
                    ],
                  },
                },
              },
            };
          } else if (path.endsWith('/indexes/series_similar/query')) {
            similarPosts++;
            final hold = holdNextSimilar;
            holdNextSimilar = null;
            if (hold != null) await hold.future;
            data = {
              'hits':
                  similarHits ??
                  [
                    _hit('similar-ok', 'Similar safe'),
                    _hit('similar-filtered', 'Similar tagged', hidden: true),
                  ],
              'nbPages': 1,
            };
          }

          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: status,
              data: data,
            ),
          );
        },
      ),
    );
}

Future<void> _settle(WidgetTester tester) async {
  await settleLoadingLayout(
    tester,
    const Duration(milliseconds: 40),
    EnginePhase.sendSemanticsUpdate,
    const Duration(seconds: 4),
  );
}

Future<void> _completeWithinFrames(
  WidgetTester tester,
  Future<void> operation,
) async {
  var finished = false;
  final tracked = operation.then((_) => finished = true);
  for (var i = 0; i < 30 && !finished; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(finished, isTrue, reason: 'mocked refresh must complete');
  await tracked;
}

Future<void> _openDetails(
  WidgetTester tester,
  ProviderContainer container,
  MultimediaItem item, {
  Key? witness,
}) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: witness == null
            ? ThemeData.dark()
            : ThemeData(brightness: Brightness.dark, fontFamily: _font),
        builder: witness == null
            ? null
            : (context, child) => RepaintBoundary(key: witness, child: child),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => DetailsScreen(item: item),
                ),
              ),
              child: const Text(_open),
            ),
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
  await tester.tap(find.text(_open));
  await _settle(tester);
  expect(find.text(_sourceTitle), findsWidgets);
}

Future<void> _showExtras(WidgetTester tester) async {
  final target = find.text(animeWitcherSimilarTabLabel);
  expect(find.byType(DetailsExtraTabs), findsOneWidget);
  for (var i = 0; i < 6 && target.hitTestable().evaluate().isEmpty; i++) {
    await tester.drag(find.byType(DetailsDesktopHero), const Offset(0, -280));
    await _settle(tester);
  }
  await tester.ensureVisible(target);
  await _settle(tester);
}

Future<void> _showTab(WidgetTester tester, String label) async {
  final tab = find.text(label);
  await tester.ensureVisible(tab);
  await tester.tap(tab);
  await _settle(tester);
}

const _font = 'C24DetailsReadex';
const _shot = ValueKey('c24-details-extra-projection');
const _projectedWorkTest =
    'Arabic Details projects Related and Similar without repeat identities';

final class _IdentityReads {
  int count = 0;
}

final class _CountedAnime extends MultimediaItem {
  _CountedAnime(int index, String tab, this.probe)
    : super(
        title: 'عمل $tab $index',
        url: 'https://example.test/$tab/$index',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
      );

  final _IdentityReads probe;

  @override
  String get url {
    probe.count++;
    return super.url;
  }
}

final class _ExtraProjectionDetails extends DetailsController {
  _ExtraProjectionDetails(this.item, this.related, this.similar);

  final MultimediaItem item;
  final List<MultimediaItem> related;
  final List<MultimediaItem> similar;

  @override
  DetailsState build(String itemUrl) => DetailsState(
    details: AsyncData(item),
    item: item,
    episodes: const AsyncData(<Episode>[]),
    cast: const AsyncData(<Actor>[]),
    trailers: const AsyncData(<Trailer>[]),
    related: AsyncData(related),
    recommendations: AsyncData(similar),
    relatedHasMore: true,
    similarHasMore: true,
    basicDetailsResolved: true,
    nextAiringResolved: true,
  );

  @override
  Future<void> loadDetails(
    MultimediaItem item, {
    bool autoPlay = false,
  }) async {}

  @override
  Future<void> loadRelatedIfNeeded() async {}

  @override
  Future<void> loadRecommendationsIfNeeded() async {}

  void publishTrailerMetadata(int revision) {
    // Details watches continuing trailer metadata independently of the already
    // resolved Related/Similar snapshots.
    state = state.copyWith(
      trailers: AsyncData([Trailer(url: 'https://fixture.invalid/$revision')]),
    );
  }

  void publishRelated(List<MultimediaItem> replacement) {
    state = state.copyWith(related: AsyncData(replacement));
  }
}

MultimediaItem _extraItem(String title, String url, {String? date}) =>
    MultimediaItem(
      title: title,
      url: url,
      posterUrl: '',
      year: 2024,
      syncData: {if (date != null) franchiseStartDateKey: date},
      provider: 'animewitcher',
      contentType: MultimediaContentType.anime,
    );

Future<String> _extraRaster(
  WidgetTester tester,
) async => (await tester.runAsync(() async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_shot),
  );
  final image = await boundary.toImage();
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    return sha256
        .convert(
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        )
        .toString();
  } finally {
    image.dispose();
  }
}))!;

final class _FranchisePaths extends PathProviderPlatform {
  _FranchisePaths(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

const _franchiseShot = ValueKey('franchise-real-route');

Future<void> _seedFranchiseArt(int index, String id) async {
  const width = 300, height = 450;
  final hue = (index * 47 + 10) % 360;
  final base = HSLColor.fromAHSL(1, hue.toDouble(), .45, .46).toColor();
  final deep = HSLColor.fromAHSL(1, hue.toDouble(), .52, .15).toColor();
  const bounds = Rect.fromLTWH(0, 0, width * 1.0, height * 1.0);
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)
    ..drawRect(
      bounds,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [base, deep],
        ).createShader(bounds),
    )
    ..drawCircle(
      Offset(180 - 12.0 * index, 125),
      42 + 1.8 * index,
      Paint()..color = const Color(0xfff7dca8),
    );
  for (var layer = 0; layer < 4; layer++) {
    final y = 240.0 + layer * 40;
    canvas.drawPath(
      Path()
        ..moveTo(0, y)
        ..lineTo(78, y - 73)
        ..lineTo(170, y + 8)
        ..lineTo(250, y - 55)
        ..lineTo(300, y - 20)
        ..lineTo(300, 450)
        ..lineTo(0, 450)
        ..close(),
      Paint()..color = deep.withValues(alpha: .44 + layer * .16),
    );
  }
  final picture = recorder.endRecording();
  final image = picture.toImageSync(width, height);
  picture.dispose();
  try {
    final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    await posterCacheManager.putFile(
      _poster(id),
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      fileExtension: 'png',
      maxAge: const Duration(hours: 1),
    );
  } finally {
    image.dispose();
  }
}

Future<({List<MultimediaItem> opened, _Native native})> _openRealFranchise(
  WidgetTester tester,
  _Catalog catalog, {
  Locale? homeSystemLocale,
  bool reduceMotion = false,
}) async {
  final fromHomeFollowingSystem = homeSystemLocale != null;
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final storage = _Storage();
  if (homeSystemLocale != null) {
    tester.platformDispatcher.localesTestValue = [homeSystemLocale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await storage.setLanguage(AppLanguage.system.preference);
  }
  final dio = catalog.createDio();
  final source = _Native(dio, storage, catalog);
  final item = MultimediaItem(
    title: _sourceTitle,
    url: _url,
    posterUrl: catalog.withArt ? _poster(_sourceWork.$1) : '',
    provider: source.packageName,
    contentType: MultimediaContentType.anime,
  );
  final opened = <MultimediaItem>[];
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (context, _) => fromHomeFollowingSystem
            ? const HomeScreen()
            : Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () => item.openDetails(context),
                    child: const Text(_open),
                  ),
                ),
              ),
      ),
      GoRoute(
        path: '/details',
        pageBuilder: (context, state) {
          final extra = state.extra! as DetailsRouteExtra;
          opened.add(extra.item);
          return DetailsRoute($extra: extra).buildPage(context, state);
        },
      ),
    ],
  );
  final container = ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(storage),
      dioClientProvider.overrideWithValue(dio),
      animeWitcherAccountServiceProvider.overrideWithValue(
        _GuestAccount(storage),
      ),
      extensionManagerProvider.overrideWith(() => _Manager(source)),
      activeProviderProvider.overrideWithValue(source),
      if (fromHomeFollowingSystem) ...[
        homeDataProvider.overrideWith(() => _LocaleHomeData(item)),
        originalHomeSlotsProvider.overrideWithValue(const [
          HomeSectionSlot(
            HomeSectionDescriptor(
              id: 'most_viewed_anime',
              title: 'الأنميات الأكثر مشاهدة',
              englishTitle: 'Most watched anime',
            ),
          ),
        ]),
        providerResolutionLoadingProvider.overrideWithValue(false),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
        continueWatchingProvider.overrideWith(_EmptyResume.new),
        mangaHasOwnTabProvider.overrideWithValue(false),
      ],
      downloadsProvider.overrideWith(_EmptyDownloads.new),
      watchHistoryProvider.overrideWith(_EmptyHistory.new),
      libraryProvider.overrideWith(_EmptyLibrary.new),
      logicalDownloadStoreV2Provider.overrideWithValue(
        InMemoryLogicalDownloadStoreV2(),
      ),
    ],
  );
  addTearDown(() {
    router.dispose();
    container.dispose();
    dio.close(force: true);
  });
  Widget app(Locale? locale) => MaterialApp.router(
    routerConfig: router,
    locale: locale,
    localeListResolutionCallback: fromHomeFollowingSystem
        ? resolveAppLocale
        : null,
    theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
      child: RepaintBoundary(key: _franchiseShot, child: child),
    ),
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: fromHomeFollowingSystem
          ? Consumer(
              builder: (_, ref, _) =>
                  app(ref.watch(localeProvider).localeOverride),
            )
          : app(const Locale('ar')),
    ),
  );
  if (fromHomeFollowingSystem) {
    final poster = find
        .descendant(
          of: find.byType(HomeScreen),
          matching: find.byType(MultimediaCard),
        )
        .hitTestable();
    for (var frame = 0; frame < 20 && poster.evaluate().isEmpty; frame++) {
      await tester.pump(const Duration(milliseconds: 32));
    }
    expect(poster, findsOneWidget, reason: 'Opening the actual Home poster');
    await tester.tap(poster);
  } else {
    await _settle(tester);
    await tester.tap(find.text(_open));
  }
  await _settle(tester);
  expect(find.byType(DetailsScreen), findsOneWidget);
  expect(find.byType(DetailsSeasonsBar), findsNothing);
  return (opened: opened, native: source);
}

Future<void> _showPhoneExtras(WidgetTester tester) async {
  final label = find.text(animeWitcherRelatedTabLabel);
  final view = find.byType(CustomScrollView).first;
  for (var i = 0; i < 10 && label.hitTestable().evaluate().isEmpty; i++) {
    await tester.drag(view, const Offset(0, -235));
    await _settle(tester);
  }
  await tester.ensureVisible(find.byType(DetailsExtraTabs));
  await _settle(tester);
}

Future<void> _openPhoneFranchiseTab(WidgetTester tester) async {
  await _showPhoneExtras(tester);
  await _showTab(tester, animeWitcherRelatedTabLabel);
}

Future<void> _captureFranchise(WidgetTester tester, String name) async {
  if (debugShotDirectory() == null) return;
  for (var n = 0; n < 7; n++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  await captureArabicSurface(tester, _franchiseShot, name);
}

// Read the actual painted image silhouette, not the surrounding cell with
// its caption. This catches an image sliding inside an otherwise fixed cell.
List<Rect> _loadingArtworkRects(WidgetTester tester, Finder slot) {
  final paint = tester.widget(slot) is CustomPaint
      ? slot
      : find.descendant(of: slot, matching: find.byType(CustomPaint));
  final box = tester.renderObject<RenderBox>(paint);
  final canvas = TestRecordingCanvas();
  tester.widget<CustomPaint>(paint).painter!.paint(canvas, box.size);
  final transform = box.getTransformTo(null);
  return canvas.invocations
      .map((record) => record.invocation)
      .where((call) => call.memberName == #drawRRect)
      .map((call) => (call.positionalArguments.first as RRect).outerRect)
      .where((rect) => rect.top == 0)
      .map((rect) => MatrixUtils.transformRect(transform, rect))
      .toList();
}

List<Rect> _readyArtworkRects(Finder panel, Type image) => [
  for (final element
      in find.descendant(of: panel, matching: find.byType(image)).evaluate())
    _artworkRect(element.findRenderObject()! as RenderBox),
];

Rect _artworkRect(RenderBox box) =>
    MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size);

void _expectSameArtworkTrack(Rect loading, Rect ready, String witness) {
  expect(ready.left, closeTo(loading.left, 0.001), reason: witness);
  expect(ready.top, closeTo(loading.top, 0.001), reason: witness);
  expect(ready.width, closeTo(loading.width, 0.001), reason: witness);
  // Real text rounds its line height; the silhouette estimates it.
  expect(ready.height, closeTo(loading.height, 0.5), reason: witness);
}

Future<void> _watchReplacementFrames(
  WidgetTester tester,
  void Function(int elapsedMs) verify,
) async {
  for (var frame = 0; frame <= 20; frame++) {
    await tester.pump(
      frame == 0 ? Duration.zero : const Duration(milliseconds: 16),
    );
    verify(frame * 16);
  }
}

void main() {
  testWidgets(
    'Arabic Details previews pending catalog sections with inert skeletons',
    (tester) async {
      if (debugShotDirectory() != null) {
        await tester.runAsync(loadArabicSurfaceFonts);
      }
      final similar = Completer<void>();
      final related = Completer<void>();
      final cast = Completer<List<Actor>>();
      final catalog = _Catalog(works: _longWorks)
        ..holdNextSimilar = similar
        ..holdNextFranchise = related
        ..holdNextCast = cast;
      final (:native, opened: _) = await _openRealFranchise(tester, catalog);
      final extras = find.byType(DetailsExtraTabs);
      final label = find.text(animeWitcherSimilarTabLabel);
      final view = find.byType(CustomScrollView).first;
      for (var i = 0; i < 10 && label.hitTestable().evaluate().isEmpty; i++) {
        await tester.drag(view, const Offset(0, -235));
        await _settle(tester);
      }
      await _showTab(tester, animeWitcherSimilarTabLabel);

      Finder part(String key) =>
          find.descendant(of: extras, matching: find.byKey(ValueKey(key)));
      void expectPendingGrid(String name) {
        expect(part('$name-loading-grid'), findsOneWidget);
        final right = part('$name-loading-0');
        final left = part('$name-loading-2');
        expect(
          tester.getCenter(right).dx,
          greaterThan(tester.getCenter(left).dx),
        );
        expect(part('$name-loading-5'), findsOneWidget);
        expect(right.hitTestable(), findsNothing);
        expect(part('$name-grid'), findsNothing);
        expect(part('$name-more'), findsNothing);
      }

      expect(catalog.similarPosts, 1);
      expectPendingGrid('similar');
      await _captureFranchise(tester, 'details-loading-similar-ar');
      similar.complete();
      await _settle(tester);
      expect(part('similar-loading-grid'), findsNothing);
      expect(part('similar-grid'), findsOneWidget);

      expect(native.relatedCalls, 0);
      await _showTab(tester, animeWitcherRelatedTabLabel);
      expect(native.relatedCalls, 1);
      expectPendingGrid('related');
      await _captureFranchise(tester, 'details-loading-related-ar');
      related.complete();
      await _settle(tester);
      expect(part('related-loading-grid'), findsNothing);
      expect(part('related-more'), findsOneWidget);

      expect(catalog.holdNextCast, same(cast));
      final castTab = find.text(animeWitcherCharactersTabLabel);
      await tester.ensureVisible(castTab);
      await tester.tap(castTab);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final main = part('characters-loading-main');
      final supporting = part('characters-loading-supporting');
      final pager = tester.getRect(part('details-extra-tab-view'));
      final exposed = tester.getRect(main).intersect(pager);
      expect(exposed.width, inExclusiveRange(0, pager.width));
      await _captureFranchise(tester, 'details-loading-characters-entering-ar');
      await _settle(tester);
      expect(catalog.holdNextCast, isNull);
      expect(main, findsOneWidget);
      expect(supporting, findsOneWidget);
      expect(main.hitTestable(), findsNothing);
      final spinner = find.descendant(
        of: extras,
        matching: find.byType(CircularProgressIndicator),
      );
      expect(spinner, findsNothing);
      await _captureFranchise(tester, 'details-loading-characters-ar');
      cast.complete([
        Actor(id: 'main-cast', name: 'شخصية رئيسية', role: 'Main'),
        Actor(id: 'support-cast', name: 'شخصية مساعدة', role: 'Supporting'),
      ]);
      await _settle(tester);
      expect(main, findsNothing);
      expect(supporting, findsNothing);
      expect(part('details-character-Main-0'), findsOneWidget);
      expect(part('details-character-Supporting-0'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Arabic Details shows its ordered franchise and routes through More',
    (tester) async {
      final capture = debugShotDirectory() != null;
      if (capture) {
        final previous = PathProviderPlatform.instance;
        final directory = await tester.runAsync(
          () => Directory.systemTemp.createTemp('franchise-ui'),
        );
        PathProviderPlatform.instance = _FranchisePaths(directory!.path);
        addTearDown(() async {
          PathProviderPlatform.instance = previous;
          await directory.delete(recursive: true);
        });
        await tester.runAsync(() async {
          await loadArabicSurfaceFonts();
          for (final (index, work) in _longWorks.indexed) {
            await _seedFranchiseArt(index, work.$1);
          }
        });
      }
      final catalog = _Catalog(works: _longWorks, withArt: capture);
      final (:opened, :native) = await _openRealFranchise(tester, catalog);
      expect(native.relatedCalls, 0);
      await _openPhoneFranchiseTab(tester);
      final preview = tester.widget<DetailsPosterGrid>(
        find.byWidgetPredicate(
          (w) => w is DetailsPosterGrid && w.keyPrefix == 'related',
        ),
      );
      expect(preview.items.map((work) => work.title), [
        'أوفا البحر',
        'فيلم المدينة',
        _sourceTitle,
        'فيلم الميناء',
        'رحلة إلى الجزر',
      ]);
      // A missing poster can repeat the title inside the placeholder.
      // Compare and activate the intended cards, not their text descendants.
      Finder workCard(Finder panel, String title) => find.descendant(
        of: panel,
        matching: find.byWidgetPredicate(
          (widget) => widget is MultimediaCard && widget.title == title,
          description: 'franchise work card "$title"',
        ),
      );
      final grid = find.byKey(const ValueKey('related-grid'));
      final first = workCard(grid, 'أوفا البحر');
      final second = workCard(grid, 'فيلم المدينة');
      final current = workCard(grid, _sourceTitle);
      expect(
        find.descendant(of: current, matching: find.text('العمل الحالي')),
        findsOneWidget,
      );
      expect(tester.widget<MultimediaCard>(current).isCurrentWork, isTrue);
      expect(
        tester.getCenter(first).dx,
        greaterThan(tester.getCenter(second).dx),
      );
      expect(
        tester.getCenter(second).dx,
        greaterThan(tester.getCenter(current).dx),
      );
      final before = opened.length;
      await tester.ensureVisible(current);
      await tester.tapAt(tester.getCenter(current));
      await _settle(tester);
      expect(opened, hasLength(before));
      await tester.ensureVisible(find.text(animeWitcherRelatedTabLabel));
      await _settle(tester);
      await _captureFranchise(tester, 'franchise-preview-ar');
      final more = find.byKey(const ValueKey('related-more'));
      await tester.ensureVisible(more);
      await tester.tap(more);
      await _settle(tester);
      final fullScreen = find.byType(FranchiseWorksScreen);
      final full = tester.widget<FranchiseWorksScreen>(fullScreen);
      expect(full.works.map((work) => work.title), [
        'بداية السلسلة',
        'أوفا البحر',
        'فيلم المدينة',
        _sourceTitle,
        'فيلم الميناء',
        'رحلة إلى الجزر',
        'الفيلم الختامي',
        'عمل بدون تاريخ',
      ]);
      expect(find.text('العمل الحالي'), findsOneWidget);
      expect(native.relatedCalls, 1);
      expect(catalog.relatedBatches, 1);
      await _captureFranchise(tester, 'franchise-full-ar');
      final firstFullWork = workCard(fullScreen, 'بداية السلسلة');
      await tester.ensureVisible(firstFullWork);
      await tester.tap(firstFullWork);
      await _settle(tester);
      expect(opened.last.url, 'https://animewitcher.com/watch/first');
      expect(opened.last.provider, animeWitcherNativeProviderId);
      expect(find.byType(DetailsScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      if (capture) await tester.pump(const Duration(seconds: 11));
    },
  );

  testWidgets(
    'related works retries failure and shows complete short or empty sets',
    (tester) async {
      final catalog = _Catalog()..failFranchise = true;
      await _openRealFranchise(tester, catalog);
      await _openPhoneFranchiseTab(tester);
      expect(find.text(animeWitcherRelatedErrorMessage), findsOneWidget);
      expect(find.byKey(const ValueKey('related-more')), findsNothing);
      catalog.failFranchise = false;
      final retry = find.text('إعادة المحاولة');
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await _settle(tester);
      expect(find.text('العمل الحالي'), findsOneWidget);
      for (final title in ['Related safe', 'Related tagged']) {
        expect(
          find.byWidgetPredicate(
            (w) => w is MultimediaCard && w.title == title,
          ),
          findsOneWidget,
        );
      }
      expect(find.byKey(const ValueKey('related-more')), findsNothing);
      expect(catalog.relatedBatches, 2);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('scrolled Similar posters replace each loading cell in place', (
    tester,
  ) async {
    await tester.runAsync(loadArabicSurfaceFonts);
    final pending = Completer<void>();
    final items = _longWorks.where((work) => work != _sourceWork).take(6);
    final catalog = _Catalog(works: _longWorks)
      ..similarHits = [for (final item in items) _hit(item.$1, item.$2)]
      ..holdNextSimilar = pending;
    final (:native, :opened) = await _openRealFranchise(tester, catalog);
    await _showPhoneExtras(tester);
    final extras = find.byType(DetailsExtraTabs);
    final outer = Scrollable.of(tester.element(extras)).position;
    final initial = outer.pixels;
    expect(initial, greaterThan(0));
    expect(catalog.similarPosts, 1);
    Finder cell(String prefix, int i) => find.byKey(ValueKey('$prefix-$i'));
    List<Rect> cells(String prefix) => [
      for (var i = 0; i < items.length; i++) tester.getRect(cell(prefix, i)),
    ];
    final expected = cells('similar-loading');
    final pendingArtwork = [
      for (var i = 0; i < items.length; i++)
        _loadingArtworkRects(tester, cell('similar-loading', i)).single,
    ];
    pending.complete();
    // Do not settle first: that masks the iOS bounce from an inherited
    // vertical scroll offset, during which the first row can even be absent.
    await _watchReplacementFrames(tester, (ms) {
      expect(cell('similar-loading', 0), findsNothing);
      expect(cells('similar'), expected);
      final ready = _readyArtworkRects(
        find.byKey(const ValueKey('similar-grid')),
        FallbackPosterImage,
      );
      expect(ready, hasLength(items.length));
      for (var i = 0; i < ready.length; i++) {
        _expectSameArtworkTrack(
          pendingArtwork[i],
          ready[i],
          'Similar $i at $ms ms',
        );
      }
      expect(outer.pixels, initial);
    });
    await tester.tap(cell('similar', 0));
    await _settle(tester);
    expect(opened.last.url, endsWith('/${items.first.$1}'));
    final beforeReturn = catalog.similarPosts;
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(cells('similar'), expected);
    expect(catalog.similarPosts, beforeReturn);
    expect(native.relatedCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (label, works, count, hasMore) in [
    ('short', _smallWorks, 3, false),
    ('long', _longWorks, 5, true),
  ]) {
    testWidgets('scrolled $label Related grid replaces artwork in place', (
      tester,
    ) async {
      await tester.runAsync(loadArabicSurfaceFonts);
      final reply = Completer<void>();
      final catalog = _Catalog(works: works)..holdNextFranchise = reply;
      final (:native, opened: _) = await _openRealFranchise(tester, catalog);
      await _showPhoneExtras(tester);
      expect(native.relatedCalls, 0);
      await _showTab(tester, animeWitcherRelatedTabLabel);
      expect(native.relatedCalls, 1);
      expect(catalog.relatedBatches, 1);
      final tabs = find.byType(DetailsExtraTabs);
      final outer = Scrollable.of(tester.element(tabs)).position;
      final offset = outer.pixels;
      expect(offset, greaterThan(0));
      Finder slot(int i) => find.byKey(ValueKey('related-loading-$i'));
      final pending = [
        for (var i = 0; i < count; i++)
          _loadingArtworkRects(tester, slot(i)).single,
      ];
      final moreTrack = tester.getRect(slot(5));

      reply.complete();
      await _watchReplacementFrames(tester, (ms) {
        expect(
          slot(0),
          findsNothing,
          reason: 'skeleton still present at $ms ms',
        );
        final grid = find.byKey(const ValueKey('related-grid'));
        final ready = _readyArtworkRects(grid, FallbackPosterImage);
        expect(ready, hasLength(count), reason: 'ready posters at $ms ms');
        for (var i = 0; i < count; i++) {
          _expectSameArtworkTrack(
            pending[i],
            ready[i],
            '$label Related $i at $ms ms',
          );
        }
        final more = find.byKey(const ValueKey('related-more'));
        if (hasMore) {
          expect(tester.getRect(more), moreTrack);
        } else {
          expect(more, findsNothing);
        }
        expect(
          outer.pixels,
          offset,
          reason: 'parent scroll position at $ms ms',
        );
      });
      expect(find.text('العمل الحالي'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final (label, roles, atBottom, moving) in [
    ('both rails', ['Main', 'Supporting'], false, false),
    ('only main', ['Main'], false, false),
    ('only supporting at scroll end', ['Supporting'], true, false),
    ('while the tab slides', ['Main', 'Supporting'], false, true),
  ]) {
    testWidgets('scrolled Characters $label replaces artwork in place', (
      tester,
    ) async {
      await tester.runAsync(loadArabicSurfaceFonts);
      final reply = Completer<List<Actor>>();
      final catalog = _Catalog(works: _longWorks)..holdNextCast = reply;
      await _openRealFranchise(tester, catalog);
      await _openPhoneFranchiseTab(tester);
      final tab = find.text(animeWitcherCharactersTabLabel);
      await tester.ensureVisible(tab);
      await tester.tap(tab);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      if (!moving) await _settle(tester);

      final tabs = find.byType(DetailsExtraTabs);
      final outer = Scrollable.of(tester.element(tabs)).position;
      if (atBottom) {
        outer.jumpTo(outer.maxScrollExtent);
        await tester.pump();
      }
      final offset = outer.pixels;
      final tabTop = tester.getTopLeft(tab).dy;
      expect(offset, greaterThan(0));
      expect(catalog.holdNextCast, isNull);

      final view = find.byKey(const ValueKey('details-extra-tab-view'));
      final controller = tester.widget<TabBarView>(view).controller!;
      expect(controller.indexIsChanging, moving);
      Offset tabMotion() {
        final page = tester
            .widget<PageView>(
              find.descendant(of: view, matching: find.byType(PageView)),
            )
            .controller!
            .page!;
        // The pager runs in RTL, so an entering page slides right. Subtract
        // only that intended horizontal motion and the parent scroll offset.
        return Offset(
          (page - detailsExtraCharactersTabIndex) * tester.getSize(view).width,
          tester.getTopLeft(tab).dy,
        );
      }

      final pendingRails = [
        find.byKey(const ValueKey('characters-loading-main')),
        find.byKey(const ValueKey('characters-loading-supporting')),
      ];
      List<Rect> loadingTrack(int i, Offset motion) => _loadingArtworkRects(
        tester,
        pendingRails[i],
      ).take(2).map((rect) => rect.shift(-motion)).toList();
      final pending = [
        for (var r = 0; r < roles.length; r++) loadingTrack(r, tabMotion()),
      ];
      reply.complete([
        for (final role in roles)
          for (var i = 0; i < 2; i++)
            Actor(
              id: '$role-$i',
              name: i == 0 ? 'شخصية الاختبار' : 'North 4',
              role: role,
            ),
      ]);

      var rendered = false;
      await _watchReplacementFrames(tester, (ms) {
        final motion = tabMotion();
        final ready = [
          for (final role in roles)
            _readyArtworkRects(
              find.byKey(ValueKey('details-character-rail-$role')),
              CharacterPortraitImage,
            ),
        ];
        final readyInFrame = ready.first.isNotEmpty;
        if (!readyInFrame) {
          // A fast response during a Flutter tab slide is still covered by
          // the skeleton until that view hands off, with no blank frame.
          expect(
            moving && !rendered,
            isTrue,
            reason: 'missing artwork at $ms ms',
          );
        } else {
          rendered = true;
        }

        for (var rail = 0; rail < roles.length; rail++) {
          final track = readyInFrame
              ? ready[rail].map((rect) => rect.shift(-motion)).toList()
              : loadingTrack(rail, motion);
          expect(track, hasLength(2));
          for (var i = 0; i < track.length; i++) {
            _expectSameArtworkTrack(
              pending[rail][i],
              track[i],
              '$label rail $rail at $ms ms',
            );
          }
        }
        if (readyInFrame) {
          for (final pendingRail in pendingRails) {
            expect(pendingRail, findsNothing);
          }
          final all = _readyArtworkRects(tabs, CharacterPortraitImage);
          expect(all, hasLength(2 * roles.length));
        }
        // Removing the extra preview rail may clamp the *whole page* if
        // already at the bottom, but cannot move an avatar inside its tab.
        if (atBottom) {
          expect(motion.dy - tabTop, closeTo(offset - outer.pixels, 0.001));
        } else {
          expect(outer.pixels, offset);
          expect(motion.dy, tabTop);
        }
      });
      expect(rendered, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final reduceMotion in [false, true]) {
    testWidgets(
      'iOS Home to Details retains scroll and intentional lazy reads on system language change ($reduceMotion)',
      (tester) async {
        final catalog = _Catalog(works: _longWorks, withSynopsis: true);
        final (:native, :opened) = await _openRealFranchise(
          tester,
          catalog,
          homeSystemLocale: const Locale('en', 'GB'),
          reduceMotion: reduceMotion,
        );
        final page = find.byType(DetailsScreen);
        final element = tester.element(page);
        final route = ModalRoute.of(element)!;
        final container = ProviderScope.containerOf(element, listen: false);
        final stored = container.read(storageServiceProvider);
        expect(CardFlight.isFlightRoute(route), isTrue);
        expect(Localizations.localeOf(element).languageCode, 'en');
        expect(Directionality.of(element), TextDirection.ltr);
        expect(opened.single.url, _url);
        expect(catalog.synopsisReads, 1);
        expect(find.text('Synopsis: AniList'), findsOneWidget);

        final extras = find.byType(DetailsExtraTabs);
        final outer = find
            .descendant(of: page, matching: find.byType(CustomScrollView))
            .first;
        final pager = find.byKey(const ValueKey('details-extra-tab-view'));
        TabController tabs() => tester.widget<TabBarView>(pager).controller!;
        ScrollableState scrollHost() => Scrollable.of(tester.element(extras));
        ScrollPosition scroll() => scrollHost().position;

        final similar = find.text('Similar anime');
        // The labels can fit at y=0 on the taller fixture. Start a real
        // nonzero vertical scroll even when the anchor is already visible.
        await tester.drag(outer, const Offset(0, -156));
        await _settle(tester);
        for (
          var n = 0;
          n < 8 && similar.hitTestable().evaluate().isEmpty;
          n++
        ) {
          await tester.drag(outer, const Offset(0, -180));
          await _settle(tester);
        }
        expect(similar.hitTestable(), findsOneWidget);
        final scrollOwner = scrollHost();
        final tabOwner = tabs();
        final extrasState = tester.state(extras);
        final settledOffset = scroll().pixels;
        expect(settledOffset, greaterThan(70));
        expect(tabOwner.index, detailsExtraSimilarTabIndex);
        final basic = catalog.basicReads;
        final similarPosts = catalog.similarPosts;
        expect(basic, greaterThan(0));
        expect(similarPosts, 1);

        void expectReads({required int related, required int english}) {
          expect(catalog.basicReads, basic);
          expect(catalog.similarPosts, similarPosts);
          expect(native.relatedCalls, related);
          expect(catalog.relatedBatches, related);
          expect(catalog.fallbackQueries, 0);
          expect(catalog.synopsisReads, english);
        }

        Future<void> locale(Locale locale, TextDirection direction) async {
          tester.platformDispatcher.localesTestValue = [locale];
          await _settle(tester);
          expect(tester.element(page), same(element));
          expect(ModalRoute.of(tester.element(page)), same(route));
          expect(route.isCurrent, isTrue);
          expect(opened, hasLength(1));
          // Flutter can absorb the position into a new ScrollPosition when
          // inherited scroll configuration updates; check the same mounted
          // host and actual offset, not that disposable implementation object.
          expect(scrollHost(), same(scrollOwner));
          expect(tabs(), same(tabOwner));
          expect(tester.state(extras), same(extrasState));
          expect(scroll().pixels, greaterThan(70));
          expect(
            Localizations.localeOf(element).languageCode,
            locale.languageCode,
          );
          expect(Directionality.of(element), direction);
          expect(container.read(localeProvider), AppLanguage.system);
          expect(stored.getLanguage(), AppLanguage.system.preference);
          expect(tester.takeException(), isNull);
        }

        expectReads(related: 0, english: 1);
        await locale(const Locale('ar', 'EG'), TextDirection.rtl);
        expect(tabs().index, detailsExtraSimilarTabIndex);
        expect(scroll().pixels, closeTo(settledOffset, 1));
        expect(
          find.text(animeWitcherSimilarTabLabel).hitTestable(),
          findsOneWidget,
        );
        expectReads(related: 0, english: 1);

        final hold = catalog.holdNextFranchise = Completer<void>();
        addTearDown(() {
          if (!hold.isCompleted) hold.complete();
        });
        final related = find.text(animeWitcherRelatedTabLabel);
        await tester.tap(related.hitTestable());
        await _settle(tester);
        final relatedOffset = scroll().pixels;
        expect(tabs().index, detailsExtraRelatedTabIndex);
        expect(
          find.byKey(const ValueKey('related-loading-grid')),
          findsOneWidget,
        );
        expectReads(related: 1, english: 1);

        await locale(const Locale('en', 'GB'), TextDirection.ltr);
        expect(tabs().index, detailsExtraRelatedTabIndex);
        expect(scroll().pixels, closeTo(relatedOffset, 1));
        expect(find.text('Related works').hitTestable(), findsOneWidget);
        expect(
          find.byKey(const ValueKey('related-loading-grid')),
          findsOneWidget,
        );
        expectReads(related: 1, english: 2);
        hold.complete();
        await _settle(tester);
        expect(
          find.byKey(const ValueKey('related-loading-grid')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('related-grid')), findsOneWidget);
        expect(tabs().index, detailsExtraRelatedTabIndex);
        expectReads(related: 1, english: 2);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final (locale, swipeSign, labels) in [
    (
      const Locale('en', 'GB'),
      -1.0,
      ['Similar anime', 'Related works', 'Characters'],
    ),
    (
      const Locale('ar', 'EG'),
      1.0,
      [
        animeWitcherSimilarTabLabel,
        animeWitcherRelatedTabLabel,
        animeWitcherCharactersTabLabel,
      ],
    ),
  ]) {
    testWidgets('Home to Details tabs use the $locale reading direction', (
      tester,
    ) async {
      final catalog = _Catalog(works: _longWorks);
      final (:native, :opened) = await _openRealFranchise(
        tester,
        catalog,
        homeSystemLocale: locale,
      );
      final details = find.byType(DetailsScreen);
      final route = ModalRoute.of(tester.element(details))!;
      final strip = find.descendant(
        of: find.byType(DetailsExtraTabs),
        matching: find.byType(TabBar),
      );
      final pager = find.byKey(const ValueKey('details-extra-tab-view'));
      final controller = tester.widget<TabBarView>(pager).controller!;
      await tester.ensureVisible(find.byType(DetailsExtraTabs));
      await _settle(tester);
      expect(controller.index, detailsExtraSimilarTabIndex);
      expect(
        Localizations.localeOf(tester.element(details)).languageCode,
        locale.languageCode,
      );
      expect(CardFlight.isFlightRoute(route), isTrue);
      final centers = [
        for (final label in labels)
          tester
              .getCenter(
                find
                    .descendant(of: strip, matching: find.text(label))
                    .hitTestable(),
              )
              .dx,
      ];

      void expectReads(int count) {
        expect(native.relatedCalls, count);
        expect(catalog.relatedBatches, count);
        expect(catalog.fallbackQueries, 0);
      }

      expectReads(0);
      final bounds = tester.getRect(pager);
      // Start inside the pager, not at a system swipe-back edge or in the
      // tab labels; the actual horizontal PageView must receive the drag.
      final anchor = bounds.center;
      final cancelledSwipe = await tester.startGesture(anchor);
      await cancelledSwipe.moveBy(Offset(20 * swipeSign, 0));
      await tester.pump();
      await cancelledSwipe.moveBy(Offset(bounds.width * .35 * swipeSign, 0));
      await tester.pump();
      final partialPage = controller.animation!.value;
      expectReads(0);
      await cancelledSwipe.cancel();
      await _settle(tester);
      final cancelledIndex = controller.index;
      expectReads(0);
      expect(cancelledIndex, detailsExtraSimilarTabIndex);

      final hold = catalog.holdNextFranchise = Completer<void>();
      addTearDown(() {
        if (!hold.isCompleted) hold.complete();
      });
      await tester.dragFrom(anchor, Offset(bounds.width * .8 * swipeSign, 0));
      await _settle(tester);
      final forwardIndex = controller.index;
      final witness =
          '$locale centers=$centers direction=${Directionality.of(tester.element(pager))} '
          'cancelled-progress=$partialPage index=$cancelledIndex '
          'forward-index=$forwardIndex requests=${native.relatedCalls}';
      debugPrint('DETAILS_TABS_DIRECTION $witness');
      expect(
        centers[0] * swipeSign,
        greaterThan(centers[1] * swipeSign),
        reason: witness,
      );
      expect(
        centers[1] * swipeSign,
        greaterThan(centers[2] * swipeSign),
        reason: witness,
      );
      expect(partialPage, inExclusiveRange(0, 1), reason: witness);
      expect(forwardIndex, detailsExtraRelatedTabIndex, reason: witness);
      expectReads(1);
      expect(
        find.byKey(const ValueKey('related-loading-grid')),
        findsOneWidget,
      );
      hold.complete();
      await _settle(tester);
      expect(find.byKey(const ValueKey('related-loading-grid')), findsNothing);
      final grid = find.byKey(const ValueKey('related-grid'));
      final works = find.descendant(
        of: grid,
        matching: find.byType(MultimediaCard),
      );
      // The fix is scoped to the strip and pager; preserve the preview's
      // existing card placement and chronology.
      expect(tester.widget<MultimediaCard>(works.at(0)).title, 'أوفا البحر');
      expect(tester.widget<MultimediaCard>(works.at(1)).title, 'فيلم المدينة');
      expect(
        tester.getCenter(works.at(0)).dx,
        greaterThan(tester.getCenter(works.at(1)).dx),
      );
      expectReads(1);
      expect(ModalRoute.of(tester.element(details)), same(route));
      expect(opened.single.url, _url);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('Related waits for a settled swipe, not a passing index', (
    tester,
  ) async {
    final catalog = _Catalog(works: _longWorks);
    final (:native, opened: _) = await _openRealFranchise(tester, catalog);
    void expectRequests(int count) {
      expect(native.relatedCalls, count);
      expect(catalog.relatedBatches, count);
    }

    expectRequests(0);
    await _showPhoneExtras(tester);
    await _showTab(tester, animeWitcherCharactersTabLabel);
    await _showTab(tester, animeWitcherSimilarTabLabel);
    expectRequests(0);
    final pager = find.byKey(const ValueKey('details-extra-tab-view'));
    final controller = tester.widget<TabBarView>(pager).controller!;
    final bounds = tester.getRect(pager);
    final gesture = await tester.startGesture(bounds.center);
    await gesture.moveBy(const Offset(20, 0));
    await tester.pump();
    await gesture.moveBy(Offset(bounds.width * .35, 0));
    await tester.pump();
    expect(controller.animation!.value, inExclusiveRange(0, 1));
    expectRequests(0);
    // Flutter changes the index once we cross a whole page, even though
    // the finger is still down and can turn back without selecting it.
    await gesture.moveBy(Offset(bounds.width * .73, 0));
    await tester.pump();
    expect(controller.index, detailsExtraRelatedTabIndex);
    expectRequests(0);
    await gesture.moveBy(Offset(-bounds.width * 1.08, 0));
    await tester.pump(const Duration(milliseconds: 350));
    await gesture.up();
    await _settle(tester);
    expect(controller.index, detailsExtraSimilarTabIndex);
    expectRequests(0);

    await tester.drag(pager, Offset(bounds.width * .8, 0));
    await _settle(tester);
    expect(controller.index, detailsExtraRelatedTabIndex);
    expectRequests(1);
    expect(find.byKey(const ValueKey('related-grid')), findsOneWidget);
    await _showTab(tester, animeWitcherCharactersTabLabel);
    await _showTab(tester, animeWitcherRelatedTabLabel);
    expectRequests(1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a title with no franchise key also delays the catalog fallback',
    (tester) async {
      final catalog = _Catalog()..withoutFranchise = true;
      final (:native, opened: _) = await _openRealFranchise(tester, catalog);
      await _showPhoneExtras(tester);
      await _showTab(tester, animeWitcherCharactersTabLabel);
      expect(native.relatedCalls, 0);
      expect(catalog.fallbackQueries, 0);
      expect(catalog.relatedBatches, 0);
      await _showTab(tester, animeWitcherRelatedTabLabel);
      expect(native.relatedCalls, 1);
      final tabs = tester.widget<DetailsExtraTabs>(
        find.byType(DetailsExtraTabs),
      );
      expect(catalog.fallbackQueries, 1, reason: '${tabs.related}');
      expect(catalog.relatedBatches, 1);
      expect(find.text('Related safe'), findsWidgets);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('no other works never invents a current-only shelf', (
    tester,
  ) async {
    final catalog = _Catalog(works: const [_sourceWork]);
    await _openRealFranchise(tester, catalog);
    await _openPhoneFranchiseTab(tester);
    expect(find.text(animeWitcherRelatedEmptyMessage), findsOneWidget);
    expect(find.text('العمل الحالي'), findsNothing);
    expect(find.byKey(const ValueKey('related-more')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(_projectedWorkTest, (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final font = FontLoader(_font)
        ..addFont(
          rootBundle.load('assets/fonts/readex_pro/ReadexPro-Regular.ttf'),
        )
        ..addFont(
          rootBundle.load('assets/fonts/readex_pro/ReadexPro-Bold.ttf'),
        );
      await font.load();
    });
    final storage = _Storage();
    final catalog = _Catalog();
    final dio = catalog.createDio();
    final provider = _Native(dio, storage, catalog);
    final item = MultimediaItem(
      title: _sourceTitle,
      url: _url,
      posterUrl: '',
      provider: provider.packageName,
      contentType: MultimediaContentType.anime,
      syncData: const {franchiseStartDateKey: '2023-04-04'},
    );
    final relatedProbe = _IdentityReads();
    final similarProbe = _IdentityReads();
    final original = _extraItem(
      'العمل السابق',
      'https://fixture.invalid/shared',
      date: '2019-04-04',
    );
    final legacy = _extraItem(' Legacy Title ', '');
    final related = [
      original,
      _extraItem('نسخة لا تظهر', ' https://fixture.invalid/shared '),
      legacy,
      _extraItem('legacy title', ''),
      for (final (i, date) in [
        '2020-04-04',
        '2023-10-10',
        '2024-01-01',
      ].indexed)
        _extraItem('صلة $i', 'https://fixture.invalid/related/$i', date: date),
      for (var i = 0; i < 72; i++) _CountedAnime(i, 'related', relatedProbe),
    ];
    final similar = [
      _extraItem('المتداخل لا يظهر', 'https://fixture.invalid/shared'),
      _extraItem('  LEGACY TITLE', ''),
      for (var i = 0; i < 5; i++)
        _extraItem('شبيه $i', 'https://fixture.invalid/similar/$i'),
      _extraItem('شبيه مكرر', ' https://fixture.invalid/similar/0 '),
      for (var i = 0; i < 96; i++) _CountedAnime(i, 'similar', similarProbe),
    ];
    final detail = _ExtraProjectionDetails(item, related, similar);
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        dioClientProvider.overrideWithValue(dio),
        animeWitcherAccountServiceProvider.overrideWithValue(
          _GuestAccount(storage),
        ),
        extensionManagerProvider.overrideWith(() => _Manager(provider)),
        activeProviderProvider.overrideWithValue(provider),
        downloadsProvider.overrideWith(_EmptyDownloads.new),
        watchHistoryProvider.overrideWith(_EmptyHistory.new),
        libraryProvider.overrideWith(_EmptyLibrary.new),
        logicalDownloadStoreV2Provider.overrideWithValue(
          InMemoryLogicalDownloadStoreV2(),
        ),
        detailsControllerProvider(_url).overrideWith(() => detail),
      ],
    );
    addTearDown(() {
      container.dispose();
      dio.close(force: true);
    });

    final extras = find.byType(DetailsExtraTabs);
    DetailsExtraTabs projected() => tester.widget<DetailsExtraTabs>(extras);
    DetailsPosterGrid grid(String name) => tester.widget<DetailsPosterGrid>(
      find.byWidgetPredicate(
        (widget) => widget is DetailsPosterGrid && widget.keyPrefix == name,
      ),
    );
    await _openDetails(tester, container, item, witness: _shot);
    await _showExtras(tester);
    expect(
      Directionality.of(tester.element(find.text(animeWitcherSimilarTabLabel))),
      TextDirection.rtl,
    );
    expect(grid('similar').items, orderedEquals(similar.sublist(2, 7)));
    expect(projected().similar.requireValue.length, 101);
    expect(projected().related.requireValue.length, 77);
    final similarFrame = await _extraRaster(tester);
    await _showTab(tester, animeWitcherRelatedTabLabel);
    expect(
      grid('related').items,
      orderedEquals([original, related[4], item, related[5], related[6]]),
    );
    // Track the actual selected Material tab's Focus (rather than forcing
    // primary focus into the poster grid's nested handset viewport).
    final relatedTab = find.text(animeWitcherRelatedTabLabel);
    expect(relatedTab.hitTestable(), findsOneWidget);
    final tabContext = tester.element(relatedTab);
    final focus = Focus.of(tabContext);
    expect(focus, isNot(same(FocusScope.of(tabContext))));
    expect(focus.canRequestFocus, isTrue);
    focus.requestFocus();
    FocusManager.instance.applyFocusChangesIfNeeded();
    await _settle(tester);
    expect(FocusManager.instance.primaryFocus, same(focus));
    final before = await _extraRaster(tester);

    relatedProbe.count = 0;
    similarProbe.count = 0;
    const updates = 6;
    for (var i = 0; i < updates; i++) {
      final previous = projected();
      detail.publishTrailerMetadata(i);
      await _settle(tester);
      expect(projected(), isNot(same(previous)));
      expect(Focus.of(tester.element(relatedTab)), same(focus));
      expect(FocusManager.instance.primaryFocus, same(focus));
      expect(grid('related').items.first, same(original));
      expect(projected().similar.requireValue.length, 101);
    }
    // Trailer data resolves during these publications, so the full frame can
    // legitimately change between checkpoints. Compare each checkpoint with
    // the same checkpoint on the other production build, not a stale frame.
    final after = await _extraRaster(tester);
    debugPrint(
      'C24_DETAILS_EXTRA related=${relatedProbe.count} '
      'similar=${similarProbe.count} frames=$similarFrame,$before,$after',
    );
    // The title-specific snapshots are unchanged by trailer metadata.
    // These updates preserve the first projected rows without rescanning
    // either raw source; replacing Related below still invalidates both.
    expect(relatedProbe.count, 0);
    expect(similarProbe.count, 0);

    // A Related replacement must still immediately affect Similar exclusion.
    detail.publishRelated([original, ...related.sublist(4)]);
    await _settle(tester);
    await _showTab(tester, animeWitcherSimilarTabLabel);
    expect(grid('similar').items.first, same(similar[1]));
    expect(projected().similar.requireValue.length, 102);

    // Use the rendered Related More affordance and return to the same tab.
    await _showTab(tester, animeWitcherRelatedTabLabel);
    final more = find.byKey(const ValueKey('related-more'));
    await tester.ensureVisible(more);
    await _settle(tester);
    expect(more.hitTestable(), findsOneWidget);
    await tester.tap(more);
    await _settle(tester);
    expect(find.byType(FranchiseWorksScreen), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(FranchiseWorksScreen),
        matching: find.byWidgetPredicate(
          (w) => w is MultimediaCard && w.title == 'العمل السابق',
        ),
      ),
      findsOneWidget,
    );
    expect(find.text('العمل الحالي'), findsOneWidget);
    expect(
      provider.relatedCalls,
      0,
      reason: 'More reuses the already loaded snapshot',
    );
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.byType(FranchiseWorksScreen), findsNothing);
    expect(find.byKey(const ValueKey('related-grid')), findsOneWidget);
    expect(grid('related').items.first, same(original));
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.text(_open), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Empty Details responses settle without replacing the visible hero',
    (tester) async {
      tester.view.physicalSize = const Size(428, 926);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final storage = _Storage();
      final catalog = _Catalog();
      final dio = catalog.createDio();
      final provider = _DeferredSections(dio, storage, catalog);
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          dioClientProvider.overrideWithValue(dio),
          animeWitcherAccountServiceProvider.overrideWithValue(
            _GuestAccount(storage),
          ),
          extensionManagerProvider.overrideWith(() => _Manager(provider)),
          activeProviderProvider.overrideWithValue(provider),
          downloadsProvider.overrideWith(_EmptyDownloads.new),
          watchHistoryProvider.overrideWith(_EmptyHistory.new),
          libraryProvider.overrideWith(_EmptyLibrary.new),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
        ],
      );
      addTearDown(() {
        container.dispose();
        dio.close(force: true);
      });
      final item = MultimediaItem(
        title: 'Initial fallback title',
        url: _url,
        posterUrl: '',
        provider: provider.packageName,
        contentType: MultimediaContentType.anime,
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: DetailsScreen(item: item),
          ),
        ),
      );
      const frame = Duration(milliseconds: 16);
      DetailsDesktopHero hero() =>
          tester.widget(find.byType(DetailsDesktopHero));
      DetailsExtraTabs tabs() => tester.widget(find.byType(DetailsExtraTabs));
      DetailsState snapshot() =>
          container.read(detailsControllerProvider(_url));

      // There is no replacement full-page loading shell any more. The
      // opening card owns a visible, mounted hero throughout that same
      // post-frame publication and subsequent authoritative metadata read.
      final shell = tester.element(find.byType(Scaffold));
      final openingHero = tester.element(find.byType(DetailsDesktopHero));
      expect(hero().displayItem.title, item.title);
      expect(snapshot().details.isLoading, isTrue);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.pump(frame);
      expect(tester.element(find.byType(Scaffold)), same(shell));
      expect(
        tester.element(find.byType(DetailsDesktopHero)),
        same(openingHero),
      );
      expect(hero().displayItem.title, item.title);
      expect(snapshot().details.isLoading, isTrue);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      provider.basic.complete();
      for (var i = 0; i < 8; i++) {
        await tester.pump(frame);
      }
      expect(tester.element(find.byType(Scaffold)), same(shell));
      expect(tester.element(find.byType(DetailsDesktopHero)), same(openingHero));
      expect(snapshot().details.isLoading, isFalse);
      final before = hero();
      expect(before.displayItem.title, _sourceTitle);
      expect(provider.similarReads, 1);
      expect(tabs().similar.isLoading, isTrue);
      expect(snapshot().trailers.isLoading, isTrue);
      provider.trailers.complete(const []);
      await tester.pump(frame);
      expect(snapshot().trailers.requireValue, isEmpty);
      expect(snapshot().item!.trailers, isEmpty);
      expect(find.byTooltip('العرض الدعائي'), findsNothing);
      final afterTrailer = hero();

      provider.similar.complete(const SimilarAnimePage(items: []));
      await tester.pump(frame);
      expect(snapshot().details.requireValue!.recommendations, isEmpty);
      expect(tabs().similar.requireValue, isEmpty);
      expect(afterTrailer, same(before));
      expect(hero(), same(before));

      // A refresh must still reveal real controls and results, then remove them.
      for (final populated in [true, false]) {
        provider.trailers = Completer();
        provider.similar = Completer();
        final refresh = hero().onRefresh();
        provider.trailers.complete([
          if (populated) Trailer(url: 'https://example.test/trailer'),
        ]);
        provider.similar.complete(
          SimilarAnimePage(
            items: [
              if (populated) _extraItem('شبيه', 'https://example.test/other'),
            ],
          ),
        );
        await _completeWithinFrames(tester, refresh);
        await _settle(tester);
        expect(
          find.byTooltip('العرض الدعائي'),
          populated ? findsOneWidget : findsNothing,
        );
        expect(tabs().similar.requireValue, hasLength(populated ? 1 : 0));
      }
      expect(provider.similarReads, 3);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('Details catalog ignores unrelated account revisions', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final storage = _Storage();
    final catalog = _Catalog();
    final dio = catalog.createDio();
    final provider = _Native(dio, storage, catalog);
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        dioClientProvider.overrideWithValue(dio),
        animeWitcherAccountServiceProvider.overrideWithValue(
          _GuestAccount(storage),
        ),
        extensionManagerProvider.overrideWith(() => _Manager(provider)),
        activeProviderProvider.overrideWithValue(provider),
        downloadsProvider.overrideWith(_EmptyDownloads.new),
        watchHistoryProvider.overrideWith(_EmptyHistory.new),
        libraryProvider.overrideWith(_EmptyLibrary.new),
        logicalDownloadStoreV2Provider.overrideWithValue(
          InMemoryLogicalDownloadStoreV2(),
        ),
      ],
    );
    addTearDown(() {
      container.dispose();
      dio.close(force: true);
    });
    final item = MultimediaItem(
      title: 'Initial fallback title',
      url: _url,
      posterUrl: '',
      provider: provider.packageName,
      contentType: MultimediaContentType.anime,
    );

    await _openDetails(tester, container, item);
    expect(provider.relatedCalls, 0);
    await _showExtras(tester);
    expect(catalog.similarPosts, 1);
    expect(find.text('Similar tagged'), findsWidgets);
    await _showTab(tester, animeWitcherRelatedTabLabel);
    expect(provider.relatedCalls, 1);
    expect(find.text('Related tagged'), findsWidgets);
    expect(catalog.relatedBatches, 1);
    final basicReads = catalog.basicReads;

    final revision = container.read(accountDataRevisionProvider.notifier);
    for (var i = 0; i < 8; i++) {
      revision.bump();
      await _settle(tester);
    }
    expect(catalog.similarPosts, 1);
    expect(provider.relatedCalls, 1);
    expect(catalog.relatedBatches, 1);
    expect(catalog.basicReads, basicReads);
    expect(find.text('Related safe'), findsWidgets);
    expect(find.text('Related tagged'), findsWidgets);

    catalog.hide = true;
    revision.bump();
    await _settle(tester);
    expect(catalog.similarPosts, 2);
    expect(provider.relatedCalls, 2);
    expect(find.text('Related tagged'), findsNothing);
    expect(find.text('Related safe'), findsWidgets);
    await _showTab(tester, animeWitcherSimilarTabLabel);
    expect(find.text('Similar tagged'), findsNothing);
    expect(find.text('Similar safe'), findsWidgets);

    // The same visible page still makes a real request on pull to refresh.
    final hero = tester.widget<DetailsDesktopHero>(
      find.byType(DetailsDesktopHero),
    );
    await _completeWithinFrames(tester, hero.onRefresh());
    await _settle(tester);
    expect(catalog.similarPosts, 3);
    expect(provider.relatedCalls, 3);
    expect(catalog.basicReads, greaterThan(basicReads));
    expect(find.text('Similar safe'), findsWidgets);

    // Simulates sign-out resetting the effective native setting to false.
    // Hold a request initiated while hidden, then release it after the new
    // catalogue renders. Its old filtered response must not overwrite it.
    final hold = Completer<void>();
    catalog.holdNextSimilar = hold;
    final controller = container.read(detailsControllerProvider(_url).notifier);
    final older = controller.refreshDetails();
    for (var i = 0; i < 20 && catalog.holdNextSimilar != null; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(catalog.holdNextSimilar, isNull);
    catalog.hide = false;
    revision.bump();
    await _settle(tester);
    expect(find.text('Similar tagged'), findsWidgets);
    hold.complete();
    await _completeWithinFrames(tester, older);
    await _settle(tester);
    expect(find.text('Similar tagged'), findsWidgets);
    await _showTab(tester, animeWitcherRelatedTabLabel);
    expect(find.text('Related tagged'), findsWidgets);

    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await _settle(tester);
    expect(find.text(_open), findsOneWidget);
    final beforeReopen = catalog.similarPosts;
    await tester.tap(find.text(_open));
    await _settle(tester);
    await _showExtras(tester);
    expect(catalog.similarPosts, beforeReopen + 1);
    expect(find.text('Similar tagged'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
