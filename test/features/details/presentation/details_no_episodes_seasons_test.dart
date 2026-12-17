import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/item_provider_resolution.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/services/anilist_franchise_service.dart';
import 'package:animewitcher/core/services/anizip_service.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/comments/presentation/widgets/comment_list_skeleton.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/details_screen.dart';
import 'package:animewitcher/features/details/presentation/widgets/next_airing_chip.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_anime_news.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_comments_preview.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_extra_tabs.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_hero_actions.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_hero_library_actions.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';
import '../../../support/details_hero_controls.dart';

final class _Storage extends MemoryStorageService {
  @override
  String? getString(String key) => settings[key] as String?;

  @override
  int getPosition(String url) => 0;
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

typedef _FixtureLibraryRead = ({
  Future<({LibraryCategory? category})?> category,
  Future<LibraryMembership?> membership,
});

final class _MembershipAccount extends AnimeWitcherAccountService {
  _MembershipAccount(_Storage storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  LibraryMembership membership = (
    category: LibraryCategory.continueLater,
    favorite: true,
  );
  int reads = 0;
  String owner = 'test-account';
  Object? sessionIdentity;
  LibraryMembership? cachedMembership;
  _FixtureLibraryRead? splitRead;
  Future<LibraryMembership?> Function()? readMembership;

  @override
  _FixtureLibraryRead? startAnimeLibraryRead(String url) {
    if (splitRead != null) reads++;
    return splitRead;
  }

  @override
  Object? get animeLibrarySessionIdentity => sessionIdentity;

  @override
  LibraryMembership? peekAnimeLibraryMembership(String url) => cachedMembership;

  @override
  bool get isSignedIn => true;

  @override
  String get accountUid => owner;

  @override
  Future<LibraryMembership?> fetchAnimeLibraryMembership(String url) async {
    reads++;
    return readMembership == null ? membership : await readMembership!();
  }

  @override
  Future<int?> loadAnimeUserRating(String animeId) async => null;
}

final class _NoEpisodeDetailsController extends DetailsController {
  _NoEpisodeDetailsController(this.item);

  final MultimediaItem item;

  @override
  DetailsState build(String itemUrl) => DetailsState(
    details: AsyncData<MultimediaItem?>(item),
    episodes: const AsyncData<List<Episode>>(<Episode>[]),
    cast: const AsyncData<List<Actor>>(<Actor>[]),
    trailers: AsyncData<List<Trailer>>(item.trailers ?? const []),
    related: AsyncData<List<MultimediaItem>>(
      item.related ?? const <MultimediaItem>[],
    ),
    recommendations: const AsyncData<List<MultimediaItem>>(<MultimediaItem>[]),
    item: item,
    basicDetailsResolved: true,
    nextAiringResolved: true,
  );

  @override
  Future<void> loadDetails(
    MultimediaItem item, {
    bool autoPlay = false,
  }) async {}
}

final class _FranchiseProbe extends AniListFranchiseService {
  _FranchiseProbe(this.nodes) : super(Dio());

  final Map<int, AniListFranchiseNode> nodes;
  final requests = <int>[];

  @override
  Future<AniListFranchiseNode?> fetchByMalId(int malId) async {
    requests.add(malId);
    return nodes[malId];
  }
}

final class _SeasonMappingProbe extends AniZipService {
  _SeasonMappingProbe(this.immediate, {required this.unmapped})
    : super(dio: Dio());

  final Map<int, AniZipMapping> immediate;
  final int unmapped;
  final requests = <int>[];

  @override
  Future<AniZipMapping?> fetchSeasonMapping(int aniListId) {
    requests.add(aniListId);
    if (aniListId == unmapped) return Future.value();
    final mapped = immediate[aniListId];
    if (mapped != null) return Future.value(mapped);
    // Irrelevant TV-format extras have a slow but successful response.
    return Future.delayed(
      const Duration(milliseconds: 600),
      () => const AniZipMapping(seasonNumber: 99),
    );
  }
}

final class _CatalogueProbe extends AnimeWitcherNativeProvider {
  _CatalogueProbe(_Storage storage, this.results)
    : super(Dio(), SettingsRepository(storage));

  final Map<int, MultimediaItem> results;
  final requests = <Set<int>>[];

  @override
  Future<Map<int, MultimediaItem>> resolveCatalogAnimeByMalIds(
    Iterable<int> rawIds,
  ) async {
    final ids = rawIds.toSet();
    requests.add(ids);
    return {
      for (final id in ids)
        if (results.containsKey(id)) id: results[id]!,
    };
  }
}

final class _NewsCatalogue extends _CatalogueProbe {
  _NewsCatalogue(_Storage storage) : super(storage, const {});

  @override
  Future<ProviderNewsPage> getAnimeNewsPage(
    String animeId, {
    int offset = 0,
  }) async => const ProviderNewsPage(
    items: [NewsItem(id: 'article', title: 'Fixture news', imageUrl: '')],
    nextOffset: 1,
    hasMore: false,
  );
}

final class _ReviewsAccount extends AnimeWitcherAccountService {
  _ReviewsAccount(_Storage storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  final loads = <FirestoreDocument?>[];
  final requests = <Completer<AnimeWitcherCommentPage>>[];

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) {
    expect(target.isReviews, isTrue);
    expect(target.animeId, 'anime');
    expect(sort, AnimeWitcherCommentSort.newest);
    expect(limit, kDetailsCommentsPageSize);
    loads.add(cursor);
    final request = Completer<AnimeWitcherCommentPage>();
    requests.add(request);
    return request.future;
  }
}

MultimediaItem _franchiseFixture(
  int id, {
  String? relation,
  String? provider,
}) => MultimediaItem(
  title: 'Probe Title $id',
  url: provider == null
      ? 'anilist-mal:$id'
      : 'https://example.test/watch/probe-$id',
  posterUrl: '',
  relationType: relation,
  provider: provider,
  catalogType: 'مسلسل',
  syncData: {'malId': '$id'},
);

final _coldItem = MultimediaItem(
  title: 'Anime',
  duration: 24,
  url: 'https://animewitcher.com/watch/anime',
  posterUrl: '',
  contentType: MultimediaContentType.anime,
);

Future<ProviderContainer> _openDetailsWithoutLibrary(
  WidgetTester tester,
  _Storage storage,
  _MembershipAccount account, {
  AnimeWitcherNativeProvider? source,
  bool navigate = false,
}) async {
  await tester.binding.setSurfaceSize(const Size(590, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (source != null)
          itemSourceProvider(animeWitcherNativeProviderId)
              .overrideWithValue(source),
        storageServiceProvider.overrideWithValue(storage),
        animeWitcherAccountServiceProvider.overrideWithValue(account),
        libraryProvider.overrideWith(() {
          throw StateError('Details must not initialize the library shelf.');
        }),
        detailsControllerProvider(_coldItem.url)
            .overrideWith(() => _NoEpisodeDetailsController(_coldItem)),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData.dark(),
        home: navigate
            ? Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => DetailsScreen(item: _coldItem),
                      ),
                    ),
                    child: const Text('Open anime details'),
                  ),
                ),
              )
            : DetailsScreen(item: _coldItem),
      ),
    ),
  );
  if (navigate) {
    await tester.tap(find.text('Open anime details'));
    // MaterialRoute enters offstage before the transition starts. Settle the
    // transition only; the separately controlled membership future stays held.
    await tester.pumpAndSettle();
  }
  return ProviderScope.containerOf(tester.element(find.byType(DetailsScreen)));
}

void main() {
  Future<({Finder strip, List<MultimediaItem> opened})> mountSeasonStrip(
    WidgetTester tester, {
    SeasonsBarStyle style = SeasonsBarStyle.cards,
    bool reduceMotion = false,
    double scale = 1,
  }) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final storage = _Storage()
      ..settings[SeasonsBarStyleNotifier.storageKey] = style.name;
    final current = _franchiseFixture(
      1,
      provider: animeWitcherNativeProviderId,
    );
    final nodes = {
      for (var i = 1; i <= 5; i++)
        i: AniListFranchiseNode(
          item: _franchiseFixture(i),
          related: i == 5 ? [] : [_franchiseFixture(i + 1, relation: 'SEQUEL')],
        ),
    };
    final catalogue = _CatalogueProbe(storage, {
      for (var i = 2; i <= 5; i++)
        i: _franchiseFixture(i, provider: animeWitcherNativeProviderId),
    });
    final opened = <MultimediaItem>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          itemSourceProvider(animeWitcherNativeProviderId)
              .overrideWithValue(catalogue),
          storageServiceProvider.overrideWithValue(storage),
          aniListFranchiseServiceProvider.overrideWithValue(
            _FranchiseProbe(nodes),
          ),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: reduceMotion,
            ),
            child: child!,
          ),
          home: Scaffold(
            body: DetailsSeasonsBar(
              itemUrl: current.url,
              current: current,
              onOpen: opened.add,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final strip = find.descendant(
      of: find.byType(DetailsSeasonsBar),
      matching: find.byType(Scrollable),
    );
    expect(strip, findsOneWidget);
    expect(Directionality.of(tester.element(strip)), TextDirection.rtl);
    expect(catalogue.requests.single, {2, 3, 4, 5});
    return (strip: strip, opened: opened);
  }

  testWidgets(
    'C476 next seasons arrow exposes an Arabic screen-reader action',
    (tester) async {
      await mountSeasonStrip(tester);
      final arrow = find.bySemanticsLabel('المواسم التالية');
      expect(arrow, findsOneWidget);
      expect(
        tester.getSemantics(arrow),
        matchesSemantics(
          label: 'المواسم التالية',
          isButton: true,
          hasTapAction: true,
          hasFocusAction: true,
          isFocusable: true,
        ),
      );
    },
  );

  testWidgets(
    'C477 the next strip arrow has a 44-point target on a narrow phone',
    (tester) async {
      await mountSeasonStrip(tester);
      final arrow = find.ancestor(
        of: find.byIcon(Icons.chevron_left_rounded),
        matching: find.byType(InkWell),
      );
      expect(arrow, findsOneWidget);
      expect(tester.getSize(arrow).shortestSide, greaterThanOrEqualTo(44));
      expect(tester.getCenter(arrow).dx, lessThan(44));
    },
  );

  testWidgets(
    'C478 reduced-motion season navigation moves the viewport without animation',
    (tester) async {
      final fixture = await mountSeasonStrip(tester, reduceMotion: true);
      final position = tester.state<ScrollableState>(fixture.strip).position;
      expect(position.pixels, 0);
      await tester.tap(find.byIcon(Icons.chevron_left_rounded));
      await tester.pump();
      expect(position.pixels, greaterThan(230));
      await tester.pumpAndSettle();
      expect(fixture.opened, isEmpty);
    },
  );

  testWidgets(
    'C479 previously hidden seasons can be reached with a labelled RTL return control',
    (tester) async {
      final fixture = await mountSeasonStrip(tester);
      await tester.tap(find.byIcon(Icons.chevron_left_rounded));
      await tester.pumpAndSettle();
      final returnArrow = find.bySemanticsLabel('المواسم السابقة');
      expect(returnArrow.hitTestable(), findsOneWidget);
      expect(tester.getCenter(returnArrow).dx, greaterThan(276));
      await tester.tap(returnArrow.hitTestable());
      await tester.pumpAndSettle();
      expect(tester.state<ScrollableState>(fixture.strip).position.pixels, 0);
    },
  );

  testWidgets(
    'C480 enlarged Arabic season pills fit the painted label and its vertical padding',
    (tester) async {
      final fixture = await mountSeasonStrip(
        tester,
        style: SeasonsBarStyle.pills,
        scale: 2.5,
      );
      final label = find.text('الموسم 1');
      expect(label, findsOneWidget);
      final centeredLine = tester.getSize(label).height;
      // The line may have been constrained by an already too-short viewport;
      // independently measure its natural height at the same text size.
      final text = tester.widget<Text>(label);
      final painter = TextPainter(
        text: TextSpan(text: text.data, style: text.style),
        textDirection: TextDirection.rtl,
        textScaler: const TextScaler.linear(2.5),
      )..layout();
      expect(centeredLine, greaterThanOrEqualTo(painter.height));
      expect(
        tester.getSize(fixture.strip).height,
        greaterThanOrEqualTo(painter.height + 8),
      );
      painter.dispose();
    },
  );

  testWidgets(
    'C481 moving a season strip still selects the correct underlying work',
    (tester) async {
      final fixture = await mountSeasonStrip(tester);
      await tester.tap(find.byIcon(Icons.chevron_left_rounded));
      await tester.pumpAndSettle();
      final next = find.text('الموسم 3');
      expect(next.hitTestable(), findsOneWidget);
      await tester.tap(next.hitTestable());
      await tester.pumpAndSettle();
      expect(fixture.opened.single.syncData!['malId'], '3');
    },
  );

  testWidgets(
    'phone details places anime news between metadata and discovery even without episodes',
    (tester) async {
      final storage = _Storage();
      await _openDetailsWithoutLibrary(
        tester,
        storage,
        _MembershipAccount(storage),
        source: _NewsCatalogue(storage),
      );
      await tester.pumpAndSettle();
      final news = find.byType(DetailsAnimeNews);
      await tester.ensureVisible(news);
      await tester.pumpAndSettle();
      final heading = find.text('أخبار الأنمي');
      expect(heading, findsOneWidget);
      expect(
        tester.getBottomLeft(find.text('24 دقيقة')).dy,
        lessThan(tester.getTopLeft(heading).dy),
      );
      expect(
        tester.getBottomLeft(news).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.byType(DetailsExtraTabs)).dy),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('RTL details appends reviews without rebuilding previous rows', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(590, 650));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = _Storage();
    final account = _ReviewsAccount(storage);
    final item = MultimediaItem(
      title: 'أنمي',
      url: 'https://animewitcher.com/watch/anime',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          animeWitcherAccountServiceProvider.overrideWithValue(account),
          libraryProvider.overrideWith(_EmptyLibrary.new),
          detailsControllerProvider(item.url)
              .overrideWith(() => _NoEpisodeDetailsController(item)),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => DetailsScreen(item: item),
                  ),
                ),
                child: const Text('فتح'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('فتح'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final footer = find.byKey(kDetailsCommentsPreviewKey);
    final view = tester.element(footer);
    expect(Directionality.of(view), TextDirection.rtl);
    final position = Scrollable.of(view).position;
    if (account.loads.isEmpty) {
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
    }

    final oldBuildCallback = debugOnRebuildDirtyWidget;
    var rebuilds = 0;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      oldBuildCallback?.call(element, builtOnce);
      if (element.widget.runtimeType.toString() == '_CommentRow') rebuilds++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = oldBuildCallback);

    final counts = <int>[];
    final spoiler = find.descendant(
      of: footer,
      matching: find.text('يحتوي على حرق — افتح للقراءة'),
    );
    const pages = 4;
    const pageSize = kDetailsCommentsPageSize;
    FirestoreDocument? cursor;
    for (var page = 0; page < pages; page++) {
      rebuilds = 0;
      if (page > 0) {
        position.jumpTo(0);
        position.jumpTo(position.maxScrollExtent);
        await tester.pump();
      }
      expect(account.loads, hasLength(page + 1));
      expect(account.loads.last, same(cursor));
      final offset = page * pageSize;
      final contents = List.generate(pageSize, (index) {
        final number = offset + index;
        return AnimeWitcherComment(
          id: '$number',
          path: 'anime_list/anime/reviews/$number',
          text: 'مراجعة رقم $number',
          userId: 'user-$number',
          userName: 'كاتب $number',
          likes: page,
          replies: index.isEven ? 1 : 0,
          spoiler: index == 1,
        );
      });
      cursor = FirestoreDocument(
        id: contents.last.id,
        path: contents.last.path,
        fields: const {},
      );
      account.requests.last.complete(
        AnimeWitcherCommentPage(
          items: contents,
          cursor: cursor,
          hasMore: page + 1 < pages,
        ),
      );
      await tester.pump();
      await tester.pump();
      counts.add(rebuilds);

      expect(spoiler, findsNWidgets(page + 1));
      expect(find.text('مراجعة رقم ${offset + 1}'), findsNothing);
      expect(find.text('مراجعة رقم ${offset + 2}'), findsOneWidget);
    }

    final authors = tester.widgetList<Text>(
      find.descendant(
        of: footer,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Text && (widget.data?.startsWith('كاتب ') ?? false),
        ),
      ),
    );
    expect(
      authors.map((text) => text.data),
      List.generate(pages * pageSize, (index) => 'كاتب $index'),
    );
    position.jumpTo(0);
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(account.loads, hasLength(pages));
    expect(counts, [6, 6, 6, 6], reason: 'Review row builds per page');
  });

  testWidgets('Arabic phone Details swaps review placeholders for real rows', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(428, 926);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(loadArabicSurfaceFonts);
    final storage = _Storage();
    final account = _ReviewsAccount(storage);
    final item = MultimediaItem(
      title: 'مغامرة الاختبار',
      url: 'https://animewitcher.com/watch/anime',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
    );
    const phone = ValueKey('details-review-preview-phone');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          animeWitcherAccountServiceProvider.overrideWithValue(account),
          libraryProvider.overrideWith(_EmptyLibrary.new),
          detailsControllerProvider(item.url)
              .overrideWith(() => _NoEpisodeDetailsController(item)),
        ],
        child: RepaintBoundary(
          key: phone,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette)
                .copyWith(platform: TargetPlatform.iOS),
            home: DetailsScreen(item: item),
          ),
        ),
      ),
    );
    final preview = find.byKey(kDetailsCommentsPreviewKey);
    final scroll = find.byType(Scrollable).first;
    await tester.pump(const Duration(milliseconds: 400));
    if (account.requests.isEmpty) {
      final position = tester.state<ScrollableState>(scroll).position;
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
      await tester.pump();
    }
    expect(account.requests, hasLength(1));
    final sectionTitle = find.text('المراجعات');
    expect(sectionTitle, findsOneWidget);
    await tester.ensureVisible(sectionTitle);
    await tester.pump(const Duration(milliseconds: 440));
    final skeleton = find.descendant(
      of: preview,
      matching: find.byType(CommentListSkeleton),
    );
    expect(skeleton.hitTestable(), findsOneWidget);
    expect(find.text('عرض الكل').hitTestable(), findsWidgets);
    await captureArabicSurface(tester, phone, 'details-reviews-loading-ar');
    account.requests.single.complete(
      AnimeWitcherCommentPage(
        items: [
          for (final (id, name, review) in [
            ('1', 'نور', 'القصة ممتعة والرسم جميل.'),
            ('2', 'سارة', 'أعجبتني الشخصيات وتطوّر القصة.'),
            ('3', 'ليث', 'الموسيقى مناسبة للمشاهد.'),
          ])
            AnimeWitcherComment(
              id: id,
              path: 'anime_list/anime/reviews/$id',
              text: review,
              userId: 'fixture-$id',
              userName: name,
              likes: 0,
              replies: 0,
              spoiler: false,
            ),
        ],
        cursor: null,
        hasMore: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(skeleton, findsNothing);
    expect(find.text('القصة ممتعة والرسم جميل.'), findsOneWidget);
    await tester.ensureVisible(sectionTitle);
    await tester.pump();
    await captureArabicSurface(tester, phone, 'details-reviews-ready-ar');
    expect(tester.takeException(), isNull);
  });

  for (final scenario in ['external', 'standalone', 'sequel']) {
    testWidgets(
      'opening Details never starts the removed season strip ($scenario)',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(590, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final storage = _Storage();
        storage.settings[SeasonsBarStyleNotifier.storageKey] =
            SeasonsBarStyle.pills.name;
        const rootId = 101;
        const nextId = 102;
        final sequel = _franchiseFixture(nextId, relation: 'SEQUEL');
        final franchise = _FranchiseProbe({
          rootId: AniListFranchiseNode(
            item: _franchiseFixture(rootId),
            related: scenario == 'standalone' ? [] : [sequel],
          ),
          nextId: AniListFranchiseNode(item: sequel, related: []),
        });
        final native = _CatalogueProbe(storage, {
          nextId: _franchiseFixture(nextId, provider: 'probe'),
        });
        final available = scenario == 'external'
            ? WitanimeProvider((_, {cancelToken}) async => '')
            : native;
        final item = _franchiseFixture(rootId, provider: 'probe');
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              storageServiceProvider.overrideWithValue(storage),
              libraryProvider.overrideWith(_EmptyLibrary.new),
              detailsControllerProvider(item.url)
                  .overrideWith(() => _NoEpisodeDetailsController(item)),
              itemSourceProvider(item.provider).overrideWithValue(available),
              aniListFranchiseServiceProvider.overrideWithValue(franchise),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: ThemeData.dark(),
              home: DetailsScreen(item: item),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(DetailsSeasonsBar), findsNothing);
        expect(
          find.byKey(const ValueKey('details-episodes-toggle')),
          findsOneWidget,
        );
        expect(find.text('الموسم 2'), findsNothing);
        expect(franchise.requests, isEmpty);
        expect(native.requests, isEmpty);
      },
    );
  }

  testWidgets('Details no longer asks AniZip to number franchise posters', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1180, 980));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = _Storage();
    storage.settings[SeasonsBarStyleNotifier.storageKey] =
        SeasonsBarStyle.pills.name;
    const root = 181;
    const next = 182;
    const side = 183;
    const spin = 184;
    const film = 185;
    const unmapped = 186;
    const mappingOffset = 1000;
    MultimediaItem row(
      int id,
      String? relation, {
      String format = 'TV',
      String key = 'anilistId',
    }) => _franchiseFixture(id, relation: relation).copyWith(
      syncData: {
        'malId': '$id',
        'anilistFormat': format,
        key: '${id + mappingOffset}',
      },
    );

    final first = row(root, null, key: 'anilist_id');
    final sequel = row(next, 'SEQUEL');
    final namedSide = row(side, 'SIDE_STORY');
    final namedSpinOff = row(spin, 'SPIN_OFF');
    final movie = row(
      film,
      'SIDE_STORY',
      format: 'MOVIE',
    ).copyWith(catalogType: 'فيلم');
    final withoutMapping = row(unmapped, 'SEQUEL');
    final franchise = _FranchiseProbe({
      root: AniListFranchiseNode(
        item: first,
        related: [sequel, namedSide, namedSpinOff, movie],
      ),
      next: AniListFranchiseNode(item: sequel, related: [withoutMapping]),
      unmapped: AniListFranchiseNode(item: withoutMapping, related: []),
      spin: AniListFranchiseNode(item: namedSpinOff, related: []),
    });
    final native = _CatalogueProbe(storage, {
      for (final id in [next, side, spin, film, unmapped])
        id: _franchiseFixture(id, provider: 'probe'),
    });
    final mappings = _SeasonMappingProbe({
      root + mappingOffset: const AniZipMapping(seasonNumber: 4),
      next + mappingOffset: const AniZipMapping(seasonNumber: 5),
    }, unmapped: unmapped + mappingOffset);
    final item = _franchiseFixture(root, provider: 'probe');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          libraryProvider.overrideWith(_EmptyLibrary.new),
          detailsControllerProvider(item.url)
              .overrideWith(() => _NoEpisodeDetailsController(item)),
          itemSourceProvider(item.provider).overrideWithValue(native),
          aniListFranchiseServiceProvider.overrideWithValue(franchise),
          seasonsBarAniZipProvider.overrideWithValue(mappings),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData.dark(),
          home: DetailsScreen(item: item),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(DetailsSeasonsBar), findsNothing);
    expect(
      find.byKey(const ValueKey('details-episodes-toggle')),
      findsOneWidget,
    );
    expect(franchise.requests, isEmpty);
    expect(native.requests, isEmpty);
    expect(mappings.requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('known anime list is visible before a delayed membership read', (
    tester,
  ) async {
    final storage = _Storage();
    final response = Completer<LibraryMembership?>();
    final account = _MembershipAccount(storage)
      ..cachedMembership = (category: LibraryCategory.watching, favorite: true)
      ..readMembership = () => response.future;
    await _openDetailsWithoutLibrary(tester, storage, account, navigate: true);
    expect(account.reads, 1);
    expect(response.isCompleted, isFalse);
    expect(find.text('أشاهده حاليًا'), findsOneWidget);
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    expect(find.text('جارٍ التحقق من القائمة…'), findsNothing);
    expect(find.text('أضف لقائمة'), findsNothing);

    response.complete((category: LibraryCategory.completed, favorite: false));
    await tester.pumpAndSettle();
    expect(find.text('تمت مشاهدته'), findsOneWidget);
    expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
  });

  testWidgets(
    'cold anime keeps stable add-to-list and empty heart until resolved',
    (tester) async {
      final storage = _Storage();
      final category = Completer<({LibraryCategory? category})?>();
      final membership = Completer<LibraryMembership?>();
      final account = _MembershipAccount(
        storage,
      )..splitRead = (category: category.future, membership: membership.future);
      await _openDetailsWithoutLibrary(
        tester,
        storage,
        account,
        navigate: true,
      );
      expect(find.text('أضف لقائمة'), findsOneWidget);
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(DetailsHeroLibraryMenu),
          matching: find.byIcon(Icons.keyboard_arrow_down_rounded),
        ),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.hourglass_empty_rounded), findsNothing);
      expect(find.text('جارٍ التحقق من القائمة…'), findsNothing);

      category.complete((category: LibraryCategory.watching));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('أشاهده حاليًا'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(DetailsHeroLibraryMenu),
          matching: find.byIcon(Icons.keyboard_arrow_down_rounded),
        ),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
      expect(find.byIcon(Icons.hourglass_empty_rounded), findsNothing);
      expect(find.byTooltip('جارٍ التحقق من المفضلة…'), findsNothing);
      expect(account.reads, 1);
      expect(membership.isCompleted, isFalse);

      membership.completeError(StateError('offline favorite fixture'));
      await tester.pumpAndSettle();
      expect(find.text('أشاهده حاليًا'), findsOneWidget);
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
      expect(find.byTooltip('أعد التحقق من المفضلة'), findsNothing);
      final fresh = Completer<LibraryMembership?>();
      account.splitRead = (category: category.future, membership: fresh.future);
      await tester.tap(find.byIcon(Icons.favorite_border_rounded));
      await tester.pump();
      expect(account.reads, 2);
      expect(find.text('أشاهده حاليًا'), findsOneWidget);
      fresh.complete((category: LibraryCategory.watching, favorite: true));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
      expect(find.byIcon(Icons.hourglass_empty_rounded), findsNothing);
    },
  );

  testWidgets('a failed refresh preserves already known anime membership', (
    tester,
  ) async {
    final storage = _Storage();
    final account = _MembershipAccount(storage)
      ..cachedMembership = (
        category: LibraryCategory.continueLater,
        favorite: true,
      )
      ..readMembership = () async => throw StateError('offline fixture');
    await _openDetailsWithoutLibrary(tester, storage, account);
    await tester.pumpAndSettle();
    expect(account.reads, 1);
    expect(find.text('أكملها لاحقًا'), findsOneWidget);
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    expect(find.text('أعد التحقق من القائمة'), findsNothing);
    expect(find.text('أضف لقائمة'), findsNothing);
  });

  testWidgets('opens an anime and resolves its server list without the shelf', (
    tester,
  ) async {
    final storage = _Storage();
    final response = Completer<LibraryMembership?>();
    final account = _MembershipAccount(storage)
      ..readMembership = () => response.future;
    await _openDetailsWithoutLibrary(tester, storage, account);
    await tester.pump();
    expect(account.reads, 1);
    expect(find.text('أضف لقائمة'), findsOneWidget);
    expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
    expect(find.byIcon(Icons.hourglass_empty_rounded), findsNothing);
    expect(find.text('جارٍ التحقق من القائمة…'), findsNothing);
    expect(find.byTooltip('الإبلاغ عن مشكلة'), findsOneWidget);

    response.complete((category: LibraryCategory.completed, favorite: true));
    await tester.pumpAndSettle();
    expect(find.text('تمت مشاهدته'), findsOneWidget);
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    expect(find.text('أضف لقائمة'), findsNothing);
  });

  testWidgets(
    'failed lookup keeps default buttons and retries cleanly on heart tap',
    (tester) async {
      final storage = _Storage();
      final account = _MembershipAccount(storage)
        ..readMembership = () async => throw StateError('connection failed');
      await _openDetailsWithoutLibrary(tester, storage, account);
      await tester.pumpAndSettle();
      expect(find.text('أضف لقائمة'), findsOneWidget);
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
      expect(find.text('أعد التحقق من القائمة'), findsNothing);
      expect(find.byIcon(Icons.hourglass_empty_rounded), findsNothing);

      final response = Completer<LibraryMembership?>();
      account.readMembership = () => response.future;
      await tester.tap(find.byIcon(Icons.favorite_border_rounded));
      await tester.pump();
      expect(account.reads, 2);
      expect(find.text('أضف لقائمة'), findsOneWidget);
      expect(find.text('جارٍ التحقق من القائمة…'), findsNothing);
      response.complete((category: null, favorite: true));
      await tester.pumpAndSettle();
      expect(find.text('أضف لقائمة'), findsOneWidget);
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    },
  );

  testWidgets('the same UID with a new session cannot publish its old read', (
    tester,
  ) async {
    final storage = _Storage();
    final oldReply = Completer<LibraryMembership?>();
    final reply = Completer<LibraryMembership?>();
    final account = _MembershipAccount(storage)
      ..sessionIdentity = 'old profile/session'
      ..cachedMembership = (category: LibraryCategory.watching, favorite: true)
      ..readMembership = () => oldReply.future;
    final container = await _openDetailsWithoutLibrary(
      tester,
      storage,
      account,
    );
    expect(find.text('أشاهده حاليًا'), findsOneWidget);
    account
      ..sessionIdentity = 'new profile/session'
      ..cachedMembership = null
      ..readMembership = () => reply.future;
    container.read(accountDataRevisionProvider.notifier).bump();
    await tester.pump();
    expect(find.text('أشاهده حاليًا'), findsNothing);
    expect(find.text('أضف لقائمة'), findsOneWidget);
    expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
    expect(account.reads, 2);
    oldReply.complete((category: LibraryCategory.watching, favorite: true));
    await tester.pump();
    expect(find.text('أضف لقائمة'), findsOneWidget);
    expect(find.text('أشاهده حاليًا'), findsNothing);
    reply.complete((category: LibraryCategory.completed, favorite: false));
    await tester.pumpAndSettle();
    expect(find.text('تمت مشاهدته'), findsOneWidget);
  });

  testWidgets('a late server reply cannot show the previous account list', (
    tester,
  ) async {
    final storage = _Storage();
    final oldReply = Completer<LibraryMembership?>();
    final newReply = Completer<LibraryMembership?>();
    final account = _MembershipAccount(storage)
      ..readMembership = () => oldReply.future;
    final container = await _openDetailsWithoutLibrary(
      tester,
      storage,
      account,
    );
    await tester.pump();
    account
      ..owner = 'other-account'
      ..readMembership = () => newReply.future;
    container.read(accountDataRevisionProvider.notifier).bump();
    await tester.pump();
    expect(account.reads, 2);
    newReply.complete((category: LibraryCategory.completed, favorite: false));
    await tester.pumpAndSettle();
    expect(find.text('تمت مشاهدته'), findsOneWidget);

    oldReply.complete((
      category: LibraryCategory.continueLater,
      favorite: true,
    ));
    await tester.pumpAndSettle();
    expect(find.text('تمت مشاهدته'), findsOneWidget);
    expect(find.text('أكملها لاحقًا'), findsNothing);
  });

  testWidgets(
    'details reload server membership on reopen and update the heart immediately',
    (tester) async {
      tester.view
        ..physicalSize = const Size(390, 640)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final storage = _Storage();
      final account = _MembershipAccount(storage);
      final item = MultimediaItem(
        title: 'Anime',
        url: 'https://animewitcher.com/watch/anime',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
        trailers: [Trailer(url: 'https://example.test/trailer')],
        nextAiring: NextAiring(
          episode: 2,
          unixTime: DateTime.utc(2035).millisecondsSinceEpoch ~/ 1000,
        ),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            animeWitcherAccountServiceProvider.overrideWithValue(account),
            libraryProvider.overrideWith(_EmptyLibrary.new),
            detailsControllerProvider(item.url)
                .overrideWith(() => _NoEpisodeDetailsController(item)),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData.dark(),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => DetailsScreen(item: item),
                    ),
                  ),
                  child: const Text('Open anime'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open anime'));
      await tester.pumpAndSettle();
      expect(find.text('أكملها لاحقًا'), findsOneWidget);
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
      final report = find.byTooltip('الإبلاغ عن مشكلة');
      final trailer = find.byTooltip('العرض الدعائي');
      expect(report, findsOneWidget);
      expect(trailer, findsOneWidget);
      final reportCenter = tester.getCenter(report);
      final trailerCenter = tester.getCenter(trailer);
      // Report sits as a bare icon in the top-right corner of the hero above
      // the hero action row and scrolls away with the artwork.
      expect(reportCenter.dy, lessThan(trailerCenter.dy));
      expect(reportCenter.dx, greaterThan(trailerCenter.dx));
      expect(
        tester.getTopLeft(find.byType(NextAiringChip)).dy,
        greaterThan(tester.getBottomLeft(trailer).dy),
      );
      await chooseListFromDetailsHero(tester, choose: 'أرغب بمشاهدته');
      await tester.tap(find.byIcon(Icons.favorite_rounded));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);

      Navigator.of(tester.element(find.byType(DetailsScreen))).pop();
      await tester.pumpAndSettle();
      account.membership = (
        category: LibraryCategory.completed,
        favorite: true,
      );
      await tester.tap(find.text('Open anime'));
      await tester.pumpAndSettle();
      expect(account.reads, 2);
      expect(find.text('تمت مشاهدته'), findsOneWidget);
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    },
  );

  testWidgets('no obsolete season strip when an anime has no episodes yet', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(590, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final firstSeason = MultimediaItem(
      title: 'Example Season 1',
      url: 'https://animewitcher.test/watch/example-s1',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
      catalogType: 'مسلسل',
      relationType: 'PREQUEL',
      year: 2024,
    );
    final upcomingSeason = MultimediaItem(
      title: 'Example Season 2',
      url: 'https://animewitcher.test/watch/example-s2',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
      catalogType: 'مسلسل',
      year: 2027,
      description: 'Upcoming season',
      related: <MultimediaItem>[firstSeason],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          libraryProvider.overrideWith(_EmptyLibrary.new),
          detailsControllerProvider(upcomingSeason.url)
              .overrideWith(() => _NoEpisodeDetailsController(upcomingSeason)),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData.dark(),
          home: DetailsScreen(item: upcomingSeason),
        ),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byType(DetailsSeasonsBar), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('details-episodes-toggle')),
      findsOneWidget,
    );
    expect(
      find.byType(DetailsHeroPlayPill),
      findsNothing,
      reason: 'series playback stays inside the collapsed episodes section',
    );
  });
}
