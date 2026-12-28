import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_section_header.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_result_section.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:clock/clock.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import '../../../support/native_details_seed_transport.dart';

const _query = 'عنوان للاختبار';
const _newQuery = 'استعلام مختلف';

final class _Storage extends MemoryStorageService {
  int nativeModelProjections = 0;
  bool hideEcchi = false;
  bool highQuality = false;

  @override
  bool isHighQualityPostersEnabled() {
    if (StackTrace.current.toString().contains(
      'AnimeWitcherNativeProvider._mapHit',
    )) {
      nativeModelProjections++;
    }
    return highQuality;
  }
}

final class _ActiveCatalog extends ActiveProvider {
  _ActiveCatalog(this.catalog);
  final AnimeWitcherNativeProvider catalog;

  @override
  AnimeWitcherNativeProvider build() => catalog;
  void replace(AnimeWitcherNativeProvider next) => state = next;
}

final class _Account extends AnimeWitcherAccountService {
  _Account(MemoryStorageService store)
    : super(storage: store, secureStorage: SecureTokenStorage(store));
  String? owner = 'fixture-original-owner';

  @override
  String? get accountUid => owner;
}

final class _Extensions extends ExtensionManager {
  _Extensions(this.catalog);
  final AnimeWitcherProvider catalog;

  @override
  List<AnimeWitcherProvider> build() => [catalog];
}

final class _NativeAnimeRequest {
  _NativeAnimeRequest(this.options, this.parameters, this.page)
    : query = Uri.splitQueryString(parameters)['query']!;
  final RequestOptions options;
  final String parameters;
  final String query;
  final int page;
  final response = Completer<ResponseBody>();

  void release({int? count, int status = 200}) {
    if (status != 200) {
      response.complete(_wire(const {}, status: status));
      return;
    }
    final start = page * 30;
    response.complete(
      _wire({
        'page': page,
        'nbPages': query == _query ? 2 : 1,
        'hits': [
          for (var i = start; i < start + (count ?? (page == 0 ? 30 : 3)); i++)
            {
              'objectID': query == _query ? 'see-all-anime-$i' : 'different-$i',
              'doc_ref': query == _query
                  ? 'anime_list/see-all-anime-$i'
                  : 'anime_list/different-$i',
              'name': query == _query ? 'عنوان القائمة $i' : 'جديد $i',
              'story': 'وصف تجريبي للعمل $i',
              if (i == 0) 'tags': ['ايتشي'],
            },
        ],
      }),
    );
  }
}

ResponseBody _wire(Object body, {int status = 200}) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

bool _isFilteredAnimation(String? filters) =>
    (filters?.split(' AND ') ?? const <String>[]).contains('tags:"انميشن"');

final class _Transport implements HttpClientAdapter {
  final anime = <_NativeAnimeRequest>[];
  final unknownPaths = <String>[];
  final otherCatalogs = <String>[];
  final seedDocuments = <String>[];
  int constantsFetches = 0;
  int filteredAnimations = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    await requestStream?.drain<void>();
    final path = options.uri.path;
    final seeds = nativeDetailsSeedDocuments(options);
    if (seeds != null) {
      seedDocuments.addAll(seeds);
      return _wire(missingNativeDetailsSeeds(seeds));
    }
    if (options.uri.host == 'firestore.googleapis.com' &&
        path.endsWith('/Settings/constants')) {
      constantsFetches++;
      return _wire({
        'fields': {
          'search_settings': {
            'mapValue': {
              'fields': {
                'app_id_v3': {'stringValue': 'SEEALLAPP1'},
                'api_key': {'stringValue': 'fixture-not-a-credential'},
                'is_search_active': {'booleanValue': true},
              },
            },
          },
        },
      });
    }
    if (options.uri.host.contains('algolia') &&
        path.endsWith('/indexes/series/query')) {
      final body = options.data as Map;
      final parameters = body['params'] as String;
      final parsed = Uri.splitQueryString(parameters);
      // A real filtered Animation leg uses the same series index but always
      // adds this exact tag. It is not a second held Anime page.
      if (_isFilteredAnimation(parsed['filters'])) {
        filteredAnimations++;
        otherCatalogs.add(path);
        return _wire({'page': 0, 'nbPages': 0, 'hits': const []});
      }
      final request = _NativeAnimeRequest(
        options,
        parameters,
        int.parse(parsed['page']!),
      );
      anime.add(request);
      return request.response.future;
    }
    if (options.uri.host.contains('algolia') &&
        (path.endsWith('/indexes/all_animation/query') ||
            path.endsWith('/indexes/manga_views_desc/query') ||
            path.contains('/indexes/characters/'))) {
      otherCatalogs.add(path);
      return _wire({'page': 0, 'nbPages': 0, 'hits': const []});
    }
    unknownPaths.add(path);
    return _wire(const {}, status: 503);
  }

  @override
  void close({bool force = false}) {
    for (final request in anime) {
      if (!request.response.isCompleted) request.release(count: 0);
    }
  }
}

Future<void> _frames(WidgetTester tester, [int count = 10]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 40));
  }
}

void main() {
  testWidgets(
    'native Anime View All transfers only its matching fresh, healthy page zero',
    (tester) async {
      final previousPlatform = debugDefaultTargetPlatformOverride;
      final previousFallback = artworkFallbackEnabled.value;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      artworkFallbackEnabled.value = false;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.reset();
        debugDefaultTargetPlatformOverride = previousPlatform;
        artworkFallbackEnabled.value = previousFallback;
      });

      var now = DateTime.utc(2026, 12, 4);
      await withClock(Clock(() => now), () async {
        final storage = _Storage();
        final account = _Account(storage);
        final transport = _Transport();
        int decodedAnimePages = 0;
        final decodedBodies = <String>[];
        final dio = Dio()..httpClientAdapter = transport;
        dio.interceptors.add(
          InterceptorsWrapper(
            onResponse: (response, handler) {
              if (response.requestOptions.uri.path.endsWith(
                    '/indexes/series/query',
                  ) &&
                  !_isFilteredAnimation(
                    Uri.splitQueryString(
                      (response.requestOptions.data as Map)['params'] as String,
                    )['filters'],
                  ) &&
                  response.data is Map &&
                  (response.data as Map)['hits'] is List) {
                decodedAnimePages++;
                decodedBodies.add(jsonEncode(response.data));
              }
              handler.next(response);
            },
          ),
        );
        addTearDown(() => dio.close(force: true));
        final catalog = AnimeWitcherNativeProvider(
          dio,
          SettingsRepository(storage),
          isEcchiHidden: () => storage.hideEcchi,
        );
        final container = ProviderContainer(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            activeProviderProvider.overrideWith(() => _ActiveCatalog(catalog)),
            animeWitcherAccountServiceProvider.overrideWithValue(account),
            extensionManagerProvider.overrideWith(() => _Extensions(catalog)),
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(searchDomainProvider.notifier).set(SearchDomain.all);
        container.read(searchQueryProvider.notifier).set(_query);
        SearchAggregateState results() =>
            container.read(searchPagedResultsProvider);
        List<String> titles(Iterable<MultimediaItem> items) =>
            items.map((item) => item.title).toList();
        List<String> expected(int start, int end) => [
          for (var i = start; i < end; i++) 'عنوان القائمة $i',
        ];

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              locale: Locale('ar'),
              themeMode: ThemeMode.light,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: SearchScreen(),
            ),
          ),
        );
        await _frames(tester);
        expect(transport.anime, hasLength(1));
        final first = transport.anime.single;
        expect(first.query, _query);
        expect(first.page, 0);
        expect(Uri.splitQueryString(first.parameters)['hitsPerPage'], '30');
        expect(transport.constantsFetches, 1);
        first.release();
        await tester.pumpAndSettle();
        expect(decodedAnimePages, 1);
        expect(storage.nativeModelProjections, 30);
        final preview = results().results.single.results;
        expect(titles(preview), expected(0, 30));
        final heading = find.byKey(const ValueKey('search-all-heading-anime'));
        final seeAll = find
            .descendant(of: heading, matching: find.byType(HomeViewAllButton))
            .hitTestable();
        expect(seeAll, findsOneWidget);
        expect(Directionality.of(tester.element(heading)), TextDirection.rtl);
        final section = find.byKey(const ValueKey('search-all-anime'));
        expect(tester.widget<SearchResultSection>(section).maxResults, 6);
        expect(find.text('عنوان القائمة 0'), findsWidgets);
        expect(find.text('عنوان القائمة 6'), findsNothing);

        await tester.tap(seeAll);
        await _frames(tester);
        expect(container.read(searchDomainProvider), SearchDomain.anime);
        expect(transport.anime, hasLength(1));
        expect(results().isLoading, isFalse);
        final full = results().results.single.results;
        expect(titles(full), expected(0, 30));
        expect(full.map((item) => item.url), preview.map((item) => item.url));
        expect(full, same(preview));
        expect(decodedAnimePages, 1);
        expect(decodedBodies, hasLength(1));
        expect(storage.nativeModelProjections, 30);
        expect(results().nextOffset, 30);
        expect(results().hasMore, isTrue);
        expect(transport.constantsFetches, 1);
        expect(transport.seedDocuments, isNotEmpty);
        expect(
          transport.seedDocuments.toSet(),
          hasLength(transport.seedDocuments.length),
        );
        debugPrint(
          'NATIVE_SEARCH_SEE_ALL_CANDIDATE repeats=0 decodes=0 mapped=0 '
          'exact_ordered=30 held_loading=0 next_offset=30',
        );

        final scroll = tester
            .widget<CustomScrollView>(find.byType(CustomScrollView).first)
            .controller!;
        expect(scroll.position.maxScrollExtent, greaterThan(0));
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await _frames(tester);
        expect(transport.anime, hasLength(2));
        final append = transport.anime.last;
        expect(append.query, _query);
        expect(append.page, 1);
        append.release();
        await tester.pumpAndSettle();
        expect(titles(results().results.single.results), expected(0, 33));
        expect(results().hasMore, isFalse);
        expect(decodedAnimePages, 2);
        expect(storage.nativeModelProjections, 33);

        // A genuine policy/account invalidation must rebuild the full domain.
        storage.hideEcchi = true;
        container.read(accountDataRevisionProvider.notifier).bump();
        await _frames(tester);
        expect(transport.anime, hasLength(3));
        final policy = transport.anime.last;
        expect(policy.parameters, first.parameters);
        policy.release();
        await tester.pumpAndSettle();
        expect(titles(results().results.single.results), expected(1, 30));
        expect(decodedAnimePages, 3);
        expect(storage.nativeModelProjections, 62);
        expect(transport.otherCatalogs, hasLength(3));
        expect(transport.unknownPaths, isEmpty);
        expect(tester.takeException(), isNull);
        debugPrint(
          'NATIVE_SEARCH_SEE_ALL_CONTROLS append_page=1 appended=3 '
          'policy_removes=1 other_legs=3 requests=3',
        );
        container.read(searchQueryProvider.notifier).set(_newQuery);
        await _frames(tester);
        expect(transport.anime, hasLength(4));
        final newSearch = transport.anime.last;
        expect(newSearch.query, _newQuery);
        expect(newSearch.page, 0);
        expect(newSearch.parameters, isNot(first.parameters));
        expect(results().isLoading, isTrue);
        expect(results().results, isEmpty);
        newSearch.release(count: 4);
        await tester.pumpAndSettle();
        expect(titles(results().results.single.results), [
          for (var i = 1; i < 4; i++) 'جديد $i',
        ]);
        expect(decodedAnimePages, 4);
        expect(storage.nativeModelProjections, 65);
        expect(transport.unknownPaths, isEmpty);
        expect(
          transport.seedDocuments.every(
            (document) =>
                document.contains('/anime_list/see-all-anime-') ||
                document.contains('/anime_list/different-'),
          ),
          isTrue,
        );
        expect(tester.takeException(), isNull);
        debugPrint(
          'NATIVE_SEARCH_SEE_ALL_CROSS_QUERY clean=1 page=0 '
          'privacy_preserved=1 new_rows=3 requests=4',
        );
        final domain = container.read(searchDomainProvider.notifier);
        final query = container.read(searchQueryProvider.notifier);
        final filters = container.read(searchProviderFiltersProvider.notifier);
        Future<_NativeAnimeRequest> nextPageZero(int before) async {
          await _frames(tester);
          expect(transport.anime, hasLength(before + 1));
          final request = transport.anime.last;
          expect(request.query, _query);
          expect(request.page, 0);
          expect(results().isLoading, isTrue);
          return request;
        }

        Future<_NativeAnimeRequest> startAll() async {
          final before = transport.anime.length;
          domain.set(SearchDomain.all);
          query.set(_query);
          return nextPageZero(before);
        }

        Future<void> showAll({_NativeAnimeRequest? pending}) async {
          final response = pending ?? await startAll();
          response.release();
          await tester.pumpAndSettle();
          expect(container.read(searchDomainProvider), SearchDomain.all);
          expect(seeAll, findsOneWidget);
        }

        Future<_NativeAnimeRequest> tapAndRefetch() async {
          final before = transport.anime.length;
          await tester.tap(seeAll);
          final requested = await nextPageZero(before);
          expect(container.read(searchDomainProvider), SearchDomain.anime);
          return requested;
        }

        Future<void> releaseAndCheck(
          _NativeAnimeRequest requested, {
          bool hide = true,
        }) async {
          requested.release();
          await tester.pumpAndSettle();
          expect(
            titles(results().results.single.results),
            expected(hide ? 1 : 0, 30),
          );
        }

        // Same held All data but different owner or projection policy is not reusable.
        await showAll();
        account.owner = 'fixture-different-owner';
        await releaseAndCheck(await tapAndRefetch());

        await showAll();
        storage.hideEcchi = false;
        await releaseAndCheck(await tapAndRefetch(), hide: false);

        await showAll();
        storage.highQuality = true;
        await releaseAndCheck(await tapAndRefetch(), hide: false);

        // Aging the shared preview must not bypass a fresh first page.
        await showAll();
        now = now.add(const Duration(seconds: 31));
        await releaseAndCheck(await tapAndRefetch(), hide: false);

        await showAll();
        final constantsBefore = transport.constantsFetches;
        catalog.prepareForNetworkRetry();
        final afterExpiredConfig = await tapAndRefetch();
        expect(transport.constantsFetches, constantsBefore + 1);
        await releaseAndCheck(afterExpiredConfig, hide: false);

        // Domain changes reset their dependent filter state. Commit the
        // nondefault filter only after the actual All transition settles.
        await showAll();
        final beforeFiltered = transport.anime.length;
        final beforeAnimation = transport.filteredAnimations;
        filters.set(
          const ProviderSearchFilters(sort: 'favorites', genres: {'مغامرات'}),
        );
        final filtered = await nextPageZero(beforeFiltered);
        expect(Uri.splitQueryString(filtered.parameters)['filters'], isNotNull);
        await showAll(pending: filtered);
        expect(transport.filteredAnimations, beforeAnimation + 1);
        final normal = await tapAndRefetch();
        expect(Uri.splitQueryString(normal.parameters)['filters'], isNull);
        await releaseAndCheck(normal, hide: false);

        // Ordinary category entry remains a fresh read, not another cache path.
        await showAll();
        var before = transport.anime.length;
        domain.set(SearchDomain.anime);
        await releaseAndCheck(await nextPageZero(before), hide: false);

        // A settled missing/failed All Anime cannot populate the next view.
        final failedAll = await startAll();
        failedAll.release(status: 403);
        await tester.pumpAndSettle();
        expect(seeAll, findsNothing);
        before = transport.anime.length;
        domain.set(SearchDomain.anime);
        await releaseAndCheck(await nextPageZero(before), hide: false);

        // A same-package but different native object is not the previous source.
        await showAll();
        final replacementCatalog = AnimeWitcherNativeProvider(
          dio,
          SettingsRepository(storage),
          isEcchiHidden: () => storage.hideEcchi,
        );
        (container.read(activeProviderProvider.notifier) as _ActiveCatalog)
            .replace(replacementCatalog);
        await releaseAndCheck(await tapAndRefetch(), hide: false);

        expect(tester.takeException(), isNull);
        expect(transport.unknownPaths, isEmpty);
        debugPrint(
          'NATIVE_SEARCH_SEE_ALL_GUARDS owner=1 ecchi=1 high_quality=1 '
          'view_ttl=1 config_retry=1 filters=1 ordinary=1 failed=1 provider=1',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      });
    },
  );
}
