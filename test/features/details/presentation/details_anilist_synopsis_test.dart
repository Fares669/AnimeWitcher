import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/item_provider_resolution.dart';
import 'package:animewitcher/core/network/stale_connection_retry.dart';
import 'package:animewitcher/core/services/anilist_franchise_service.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/details_screen.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_hero_synopsis.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _sourceStory = 'هذه نبذة المصدر الأصلية.';
const _sourceLabel = 'Synopsis: AniList';

class _Request {
  _Request(this.options);

  final RequestOptions options;
  final result = Completer<ResponseBody>();

  void complete({
    required String description,
    int id = 101,
    int mal = 401,
    int year = 2024,
  }) => result.complete(
    ResponseBody.fromString(
      jsonEncode({
        'data': {
          'Media': {
            'id': id,
            'idMal': mal,
            'type': 'ANIME',
            'format': 'TV',
            'startDate': {'year': year},
            'description': description,
          },
        },
      }),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    ),
  );
}

class _Transport implements HttpClientAdapter {
  final requests = <_Request>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    expect(options.method, 'POST');
    expect(options.uri.host, 'graphql.anilist.co');
    final payload = options.data as Map<String, dynamic>;
    expect(payload['query'], contains('type: ANIME'));
    expect(payload['query'], contains('description(asHtml: true)'));
    expect(payload['query'], isNot(contains('search:')));
    expect(payload['query'], isNot(contains('relations')));
    expect(
      options.headers.keys.map((key) => key.toLowerCase()),
      isNot(contains('authorization')),
    );
    final request = _Request(options);
    requests.add(request);
    return request.result.future;
  }

  @override
  void close({bool force = false}) {}
}

class _Details extends DetailsController {
  _Details(this.original);
  final MultimediaItem original;

  @override
  DetailsState build(String itemUrl) => DetailsState(
    details: AsyncData(original),
    episodes: const AsyncData(<Episode>[]),
    cast: const AsyncData(<Actor>[]),
    trailers: const AsyncData(<Trailer>[]),
    related: const AsyncData(<MultimediaItem>[]),
    recommendations: const AsyncData(<MultimediaItem>[]),
    item: original,
    basicDetailsResolved: true,
    nextAiringResolved: true,
  );

  @override
  Future<void> loadDetails(
    MultimediaItem item, {
    bool autoPlay = false,
  }) async {}
  @override
  Future<void> loadEpisodesOnDemand({bool forceReload = false}) async {}
}

class _Library extends Library {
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

MultimediaItem _item({
  int? id = 101,
  int? mal = 401,
  String url = 'https://animewitcher.com/watch/synopsis-first',
  String provider = animeWitcherNativeProviderId,
  bool verified = true,
  String story = _sourceStory,
  MultimediaContentType kind = MultimediaContentType.anime,
}) => MultimediaItem(
  title: 'Title fixture',
  url: url,
  posterUrl: '',
  provider: provider,
  contentType: kind,
  catalogType: 'مسلسل',
  description: story,
  year: 2024,
  nativeCatalogueIds: verified && (id != null || mal != null)
      ? (aniListId: id, malId: mal, hasAmbiguousIds: false)
      : null,
  syncData: {
    if (id != null) 'anilistId': '$id',
    if (mal != null) 'malId': '$mal',
  },
);

Future<void> _mount(
  WidgetTester tester, {
  required Widget body,
  required ValueNotifier<Locale> language,
  required _Transport transport,
  MultimediaItem? routeItem,
  Size viewport = const Size(390, 844),
}) async {
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final originalArtworkSetting = artworkFallbackEnabled.value;
  artworkFallbackEnabled.value = false;
  addTearDown(() => artworkFallbackEnabled.value = originalArtworkSetting);
  final dio = createAnimeWitcherDio(httpClientAdapter: transport);
  addTearDown(() => dio.close(force: true));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        itemSourceProvider(animeWitcherNativeProviderId)
            .overrideWithValue(null),
        libraryProvider.overrideWith(_Library.new),
        aniListFranchiseServiceProvider.overrideWithValue(
          AniListFranchiseService(dio),
        ),
        if (routeItem != null)
          detailsControllerProvider(routeItem.url)
              .overrideWith(() => _Details(routeItem)),
      ],
      child: ValueListenableBuilder<Locale>(
        valueListenable: language,
        builder: (_, locale, _) => MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: body,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'phone Details shows the source immediately, then English, then the original',
    (t) async {
      final language = ValueNotifier(const Locale('ar'));
      addTearDown(language.dispose);
      final transport = _Transport();
      final item = _item();
      await _mount(
        t,
        body: DetailsScreen(item: item),
        language: language,
        transport: transport,
        routeItem: item,
      );
      expect(find.text(_sourceStory), findsOneWidget);
      expect(transport.requests, isEmpty);
      language.value = const Locale('en');
      await t.pumpAndSettle();
      expect(find.text(_sourceStory), findsOneWidget);
      expect(find.text(_sourceLabel), findsNothing);
      final request = transport.requests.single;
      expect((request.options.data as Map)['variables'], {
        'id': 101,
        'malId': 401,
      });
      request.complete(description: '<b>Run!</b>');
      await t.pumpAndSettle();
      expect(find.text('Run!'), findsOneWidget);
      expect(find.text(_sourceLabel), findsOneWidget);
      expect(find.text(_sourceStory), findsNothing);
      final scope = ProviderScope.containerOf(
        t.element(find.byType(DetailsScreen)),
      );
      expect(
        scope.read(detailsControllerProvider(item.url)).item?.description,
        _sourceStory,
      );
      for (var i = 0; i < 3; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(transport.requests, hasLength(1));

      language.value = const Locale('ar');
      await t.pumpAndSettle();
      expect(find.text(_sourceStory), findsOneWidget);
      expect(find.text('Run!'), findsNothing);
      expect(find.text(_sourceLabel), findsNothing);
      expect(transport.requests, hasLength(1));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'the English Details synopsis can be opened when system text grows',
    (t) async {
      const english =
          'The last train reaches the coast, where the friends uncover a secret.';
      final language = ValueNotifier(const Locale('en'));
      addTearDown(language.dispose);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final transport = _Transport();
      final item = _item();
      await _mount(
        t,
        body: DetailsScreen(item: item),
        routeItem: item,
        language: language,
        transport: transport,
      );
      transport.requests.single.complete(description: english);
      await t.pumpAndSettle();
      final synopsis = find.byType(DetailsHeroSynopsis, skipOffstage: false);
      final paragraph = find.descendant(
        of: find.text(english, skipOffstage: false),
        matching: find.byType(RichText, skipOffstage: false),
        skipOffstage: false,
      );
      final more = find.descendant(
        of: synopsis,
        matching: find.text('Show more', skipOffstage: false),
        skipOffstage: false,
      );
      final less = find.descendant(
        of: synopsis,
        matching: find.text('Show less', skipOffstage: false),
        skipOffstage: false,
      );
      bool clipped() =>
          t.renderObject<RenderParagraph>(paragraph).didExceedMaxLines;
      expect(clipped(), isFalse);
      expect(more, findsNothing);

      // Change the real platform setting without remounting the route or
      // replacing the already-resolved text from AniList.
      t.platformDispatcher.textScaleFactorTestValue = 2;
      await t.pumpAndSettle();
      expect(clipped(), isTrue);
      expect(
        more,
        findsOneWidget,
        reason: 'The last lines cannot otherwise be read',
      );
      await t.ensureVisible(more);
      await t.pumpAndSettle();
      await t.tap(more);
      await t.pumpAndSettle();
      expect(clipped(), isFalse);
      expect(less, findsOneWidget);
      await t.ensureVisible(less);
      await t.pumpAndSettle();
      await t.tap(less);
      await t.pumpAndSettle();
      expect(clipped(), isTrue);

      // At large sizes this lazy section may be below the fold. Scroll
      // down to lay out the heading and back to the same synopsis.
      final episodes = find.byKey(const ValueKey('details-episodes-toggle'));
      final scrollable = find.byType(Scrollable).first;
      await t.scrollUntilVisible(episodes, 160, scrollable: scrollable);
      await t.pumpAndSettle();
      final arrow = find.descendant(
        of: episodes,
        matching: find.byIcon(Icons.keyboard_arrow_down_rounded),
      );
      expect(t.getRect(episodes).contains(t.getCenter(arrow)), isTrue);
      await t.ensureVisible(more);
      await t.pumpAndSettle();

      t.platformDispatcher.textScaleFactorTestValue = 1;
      await t.pumpAndSettle();
      expect(clipped(), isFalse);
      expect(more, findsNothing);
      expect(transport.requests, hasLength(1));
      language.value = const Locale('ar');
      await t.pumpAndSettle();
      expect(find.text(_sourceStory, skipOffstage: false), findsOneWidget);
      expect(find.text(_sourceLabel), findsNothing);
      expect(transport.requests, hasLength(1));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'desktop MAL-only lookup keeps the original story on a socket failure',
    (t) async {
      final language = ValueNotifier(const Locale('en'));
      addTearDown(language.dispose);
      final transport = _Transport();
      final item = _item(id: null);
      await _mount(
        t,
        body: DetailsScreen(item: item),
        language: language,
        transport: transport,
        routeItem: item,
        viewport: const Size(1250, 900),
      );
      expect(find.text(_sourceStory), findsOneWidget);
      final request = transport.requests.single;
      expect((request.options.data as Map)['variables'], {'malId': 401});
      request.result.completeError(const SocketException('Fixture offline'));
      await t.pumpAndSettle();
      expect(find.text(_sourceStory), findsOneWidget);
      expect(find.text(_sourceLabel), findsNothing);
      expect(
        transport.requests,
        hasLength(1),
        reason: 'Optional lookup must not retry',
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'a late answer cannot replace a different anime or leak into Arabic',
    (t) async {
      final language = ValueNotifier(const Locale('en'));
      final selection = ValueNotifier(_item());
      addTearDown(language.dispose);
      addTearDown(selection.dispose);
      final transport = _Transport();
      await _mount(
        t,
        body: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: selection,
            builder: (_, item, _) =>
                DetailsHeroSynopsis(original: item.description, resolved: item),
          ),
        ),
        language: language,
        transport: transport,
      );
      final a = transport.requests.single;
      selection.value = _item(
        id: 102,
        mal: 402,
        url: 'https://animewitcher.com/watch/synopsis-second',
        story: 'العمل الثاني',
      );
      await t.pumpAndSettle();
      expect(find.text('العمل الثاني'), findsOneWidget);
      expect(transport.requests, hasLength(2));
      expect(a.options.cancelToken?.isCancelled, true);
      final b = transport.requests.last;
      b.complete(id: 102, mal: 402, description: 'Second synopsis');
      await t.pumpAndSettle();
      expect(find.text('Second synopsis'), findsOneWidget);

      language.value = const Locale('ar');
      await t.pumpAndSettle();
      a.complete(description: 'Obsolete first response');
      await t.pumpAndSettle();
      expect(find.text('العمل الثاني'), findsOneWidget);
      expect(find.text('Obsolete first response'), findsNothing);
      expect(find.text('Second synopsis'), findsNothing);
      expect(transport.requests, hasLength(2));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'English never fetches raw hints, Anime3rb, or non-anime stories',
    (t) async {
      final language = ValueNotifier(const Locale('en'));
      addTearDown(language.dispose);
      final transport = _Transport();
      final nameOnly = _item(id: null, mal: null);
      final manga = _item(kind: MultimediaContentType.manga);
      final thenUnproven = _item(verified: false);
      final anime3rb = _item(provider: 'anime3rb');
      await _mount(
        t,
        body: Scaffold(
          body: Column(
            children: [
              DetailsHeroSynopsis(original: 'Title only', resolved: nameOnly),
              const DetailsHeroSynopsis(
                original: 'Pending metadata',
                resolved: null,
              ),
              DetailsHeroSynopsis(
                original: 'Original manga copy',
                resolved: manga,
              ),
              DetailsHeroSynopsis(
                original: 'Unverified native opening hint',
                resolved: thenUnproven,
              ),
              DetailsHeroSynopsis(
                original: 'Original Anime3rb copy',
                resolved: anime3rb,
              ),
            ],
          ),
        ),
        language: language,
        transport: transport,
      );
      expect(find.text('Title only'), findsOneWidget);
      expect(find.text('Pending metadata'), findsOneWidget);
      expect(find.text('Original manga copy'), findsOneWidget);
      expect(find.text('Unverified native opening hint'), findsOneWidget);
      expect(find.text('Original Anime3rb copy'), findsOneWidget);
      expect(transport.requests, isEmpty);
    },
  );
}
