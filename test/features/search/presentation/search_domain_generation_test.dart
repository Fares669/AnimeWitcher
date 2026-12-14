import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final class _TestStorageService extends StorageService {
  @override
  bool isHighQualityPostersEnabled() => true;

  @override
  bool isEpisodeImagesFromAniZipEnabled() => false;
}

class _DeferredSearchProvider extends AnimeWitcherNativeProvider {
  _DeferredSearchProvider()
    : super(Dio(), SettingsRepository(_TestStorageService()));

  final Completer<ProviderMediaPage> anime = Completer<ProviderMediaPage>();
  final Completer<ProviderMediaPage> manga = Completer<ProviderMediaPage>();
  final Completer<ProviderMediaPage> animation = Completer<ProviderMediaPage>();
  final Completer<ProviderCharacterPage> characters =
      Completer<ProviderCharacterPage>();
  int animeCalls = 0;
  int mangaCalls = 0;
  int animationCalls = 0;
  int characterCalls = 0;

  @override
  Future<ProviderSearchFilterOptions> getSearchFilterOptions() async =>
      ProviderSearchFilterOptions(genres: [packageName]);

  @override
  Future<ProviderSearchFilterOptions> getMangaSearchFilterOptions() async =>
      ProviderSearchFilterOptions(genres: ['manga-$packageName']);

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async {
    animeCalls++;
    return (await anime.future).items;
  }

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) {
    animeCalls++;
    return anime.future;
  }

  @override
  Future<ProviderMediaPage> searchMangaPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) {
    mangaCalls++;
    return manga.future;
  }

  @override
  Future<ProviderMediaPage> searchAnimationPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) {
    animationCalls++;
    return animation.future;
  }

  @override
  Future<ProviderCharacterPage> searchCharacterPage(
    String query, {
    int page = 0,
    CancelToken? cancelToken,
  }) {
    characterCalls++;
    return characters.future;
  }
}

final class _AggregateCancellationProvider extends _DeferredSearchProvider {
  int transportsCancelled = 0;

  Future<ProviderMediaPage> _track(
    Future<ProviderMediaPage> transport,
    CancelToken? token,
  ) {
    if (token == null) return transport;
    return Future.any([
      transport,
      token.whenCancel.then<ProviderMediaPage>((error) {
        transportsCancelled++;
        throw error;
      }),
    ]);
  }

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) => _track(
    super.searchPage(query, filters, offset: offset, limit: limit),
    cancelToken,
  );

  @override
  Future<ProviderMediaPage> searchAnimationPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) => _track(
    super.searchAnimationPage(query, filters, offset: offset, limit: limit),
    cancelToken,
  );
}

final class _SyncAccount extends Fake implements AnimeWitcherAccountService {
  var profile = const AnimeWitcherProfile(
    uid: 'offline',
    documentId: 'offline',
    signInMethod: AnimeWitcherSignInMethod.email,
  );
  int syncs = 0;

  @override
  AnimeWitcherAccountSnapshot get snapshot => AnimeWitcherAccountSnapshot(
    profile: profile,
    lastSyncAt: DateTime.utc(2026, 1, 1, 0, syncs),
  );

  @override
  Future<AnimeWitcherAccountSnapshot> restoreCachedSession() async => snapshot;

  @override
  bool get hasRestorableSession => false;

  @override
  Future<void> syncAll({bool includeLibrary = true}) async {
    expect(includeLibrary, isFalse);
    syncs++;
  }
}

final class _AccountSwitchSearchProvider extends AnimeWitcherNativeProvider {
  _AccountSwitchSearchProvider()
    : super(Dio(), SettingsRepository(_TestStorageService()));

  int pageCalls = 0;
  final refreshedPage = Completer<ProviderMediaPage>();
  final refreshedSuggestions = Completer<List<MultimediaItem>>();
  int suggestionCalls = 0;

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) {
    if (++pageCalls == 1) {
      return Future.value(
        ProviderMediaPage(
          items: [_item('previous-account', MultimediaContentType.anime)],
          nextOffset: 0,
          hasMore: false,
        ),
      );
    }
    return refreshedPage.future;
  }

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) {
    if (++suggestionCalls == 1) {
      return Future.value([
        _item('previous-account', MultimediaContentType.anime),
      ]);
    }
    return refreshedSuggestions.future;
  }
}

final class _FakeExtensionManager extends ExtensionManager {
  _FakeExtensionManager(this.provider);

  final AnimeWitcherProvider provider;
  int snapshots = 0;

  @override
  List<AnimeWitcherProvider> getAllProviders() {
    snapshots++;
    return super.getAllProviders();
  }

  @override
  List<AnimeWitcherProvider> build() => <AnimeWitcherProvider>[provider];
}

final class _NamedDeferredProvider extends _DeferredSearchProvider {
  _NamedDeferredProvider(this.id);

  final String id;
  @override
  String get packageName => id;
}

final class _TwoProviderManager extends ExtensionManager {
  _TwoProviderManager(this.first, this.second);
  final AnimeWitcherProvider first;
  final AnimeWitcherProvider second;
  @override
  List<AnimeWitcherProvider> build() => [first, second];
}

final class _TestActiveProvider extends ActiveProvider {
  _TestActiveProvider(this.initial);
  final AnimeWitcherProvider initial;
  @override
  AnimeWitcherProvider? build() => initial;
  @override
  Future<void> set(AnimeWitcherProvider? provider) async => state = provider;
}

MultimediaItem _item(String title, MultimediaContentType type) =>
    MultimediaItem(
      title: title,
      url: 'test://${Uri.encodeComponent(title)}',
      posterUrl: '',
      contentType: type,
    );

Future<void> _flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  testWidgets(
    'foreground progress sync preserves the page and suggestions, not a privacy change',
    (tester) async {
      final account = _SyncAccount();
      final provider = _AccountSwitchSearchProvider();
      final container = ProviderContainer(
        overrides: [
          animeWitcherAccountServiceProvider.overrideWithValue(account),
          extensionManagerProvider.overrideWith(
            () => _FakeExtensionManager(provider),
          ),
          activeProviderProvider.overrideWithValue(provider),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(
        animeWitcherAccountControllerProvider.notifier,
      );
      final subscription = container.listen(
        searchSuggestionControllerProvider,
        (_, _) {},
      );
      addTearDown(subscription.close);
      container.read(searchQueryProvider.notifier).set('anime');
      container.read(searchPagedResultsProvider);
      container
          .read(searchSuggestionControllerProvider.notifier)
          .onQueryChanged('hero');
      await tester.pump(const Duration(milliseconds: 400));
      final page = container.read(searchPagedResultsProvider);
      final preview = container.read(searchSuggestionControllerProvider);
      expect(page.results, isNotEmpty);
      expect(preview.items, isNotEmpty);

      await controller.syncNow();
      await tester.pump(const Duration(milliseconds: 400));
      expect(container.read(accountDataRevisionProvider), 1);
      expect(container.read(searchPagedResultsProvider), same(page));
      expect(container.read(searchSuggestionControllerProvider), same(preview));
      expect((provider.pageCalls, provider.suggestionCalls), (1, 1));

      // Even if the UID is unchanged, a replacement profile can change
      // which titles are allowed to remain visible.
      account.profile = account.profile.copyWith(
        privacySettings: const AnimeWitcherPrivacySettings(
          hideEcchiAnime: true,
        ),
      );
      await controller.syncNow();
      expect(container.read(searchPagedResultsProvider).results, isEmpty);
      expect(container.read(searchSuggestionControllerProvider).items, isEmpty);
      await tester.pump(const Duration(milliseconds: 400));
      expect((provider.pageCalls, provider.suggestionCalls), (2, 2));
      provider.refreshedPage.complete(
        const ProviderMediaPage(items: [], nextOffset: 0, hasMore: false),
      );
      provider.refreshedSuggestions.complete([]);
      await tester.pump();
    },
  );

  test(
    'account revision removes old paged results even when refresh fails',
    () async {
      final provider = _AccountSwitchSearchProvider();
      final container = ProviderContainer(
        overrides: [
          extensionManagerProvider.overrideWith(
            () => _FakeExtensionManager(provider),
          ),
          activeProviderProvider.overrideWith(
            () => _TestActiveProvider(provider),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.read(searchPagedResultsProvider);
      await _flush();
      expect(container.read(searchPagedResultsProvider).results, isNotEmpty);

      container.read(accountDataRevisionProvider.notifier).bump();
      expect(container.read(searchPagedResultsProvider).results, isEmpty);
      await _flush();
      expect(provider.pageCalls, 2);
      provider.refreshedPage.completeError(
        StateError('new account unavailable'),
      );
      await _flush();
      expect(container.read(searchPagedResultsProvider).results, isEmpty);
    },
  );

  test('account revision purges instant results and refetches query', () async {
    final provider = _AccountSwitchSearchProvider();
    final container = ProviderContainer(
      overrides: [
        extensionManagerProvider.overrideWith(
          () => _FakeExtensionManager(provider),
        ),
        activeProviderProvider.overrideWith(
          () => _TestActiveProvider(provider),
        ),
      ],
    );
    addTearDown(container.dispose);
    final subscription = container.listen(
      searchSuggestionControllerProvider,
      (_, _) {},
    );
    addTearDown(subscription.close);
    container
        .read(searchSuggestionControllerProvider.notifier)
        .onQueryChanged('hero');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await _flush();
    expect(
      container.read(searchSuggestionControllerProvider).items,
      isNotEmpty,
    );

    container.read(accountDataRevisionProvider.notifier).bump();
    expect(container.read(searchSuggestionControllerProvider).items, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(provider.suggestionCalls, 2);
    provider.refreshedSuggestions.completeError(StateError('account changed'));
    await _flush();
    expect(container.read(searchSuggestionControllerProvider).items, isEmpty);
  });

  test(
    'filter options follow anime selection without changing manga or animation',
    () async {
      final original = _NamedDeferredProvider('original');
      final selected = _NamedDeferredProvider('selected');
      expect(
        (await searchFilterOptionsFor(
          SearchDomain.anime,
          selected,
          original,
        )).genres,
        ['selected'],
      );
      expect(
        (await searchFilterOptionsFor(
          SearchDomain.animation,
          selected,
          original,
        )).genres,
        ['original'],
      );
      expect(
        (await searchFilterOptionsFor(
          SearchDomain.manga,
          selected,
          original,
        )).genres,
        ['manga-original'],
      );
    },
  );

  test('filter staleness follows only the anime catalog', () {
    expect(
      searchFilterRequestIsStale(SearchDomain.anime, 'old', 'new'),
      isTrue,
    );
    for (final domain in <SearchDomain>[
      SearchDomain.all,
      SearchDomain.animation,
      SearchDomain.manga,
      SearchDomain.characters,
    ]) {
      expect(
        searchFilterRequestIsStale(domain, 'old', 'new'),
        isFalse,
        reason: domain.name,
      );
    }
  });

  test(
    'suggestions follow provider switches and discard older responses',
    () async {
      final original = _NamedDeferredProvider('original');
      final alternate = _NamedDeferredProvider('alternate');
      final container = ProviderContainer(
        overrides: [
          extensionManagerProvider.overrideWith(
            () => _TwoProviderManager(original, alternate),
          ),
          activeProviderProvider.overrideWith(
            () => _TestActiveProvider(original),
          ),
        ],
      );
      addTearDown(container.dispose);
      final subscription = container.listen(
        searchSuggestionControllerProvider,
        (_, _) {},
      );
      addTearDown(subscription.close);
      container
          .read(searchSuggestionControllerProvider.notifier)
          .onQueryChanged('anime');
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(original.animeCalls, 1);
      await container.read(activeProviderProvider.notifier).set(alternate);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(alternate.animeCalls, 1);
      alternate.anime.complete(
        ProviderMediaPage(
          items: [_item('new', MultimediaContentType.anime)],
          nextOffset: 0,
          hasMore: false,
        ),
      );
      await _flush();
      original.anime.complete(
        ProviderMediaPage(
          items: [_item('old', MultimediaContentType.anime)],
          nextOffset: 0,
          hasMore: false,
        ),
      );
      await _flush();
      expect(
        container.read(searchSuggestionControllerProvider).items.single.title,
        'new',
      );
    },
  );

  test(
    'changing the search tab clears suggestions and loads that catalog',
    () async {
      final catalog = _DeferredSearchProvider();
      final container = ProviderContainer(
        overrides: [
          extensionManagerProvider.overrideWith(
            () => _FakeExtensionManager(catalog),
          ),
          activeProviderProvider.overrideWith(
            () => _TestActiveProvider(catalog),
          ),
        ],
      );
      addTearDown(container.dispose);
      final subscription = container.listen(
        searchSuggestionControllerProvider,
        (_, _) {},
      );
      addTearDown(subscription.close);
      container
          .read(searchSuggestionControllerProvider.notifier)
          .onQueryChanged('hero');
      await Future<void>.delayed(const Duration(milliseconds: 400));
      catalog.anime.complete(
        ProviderMediaPage(
          items: [_item('Anime suggestion', MultimediaContentType.anime)],
          nextOffset: 0,
          hasMore: false,
        ),
      );
      await _flush();
      expect(
        container.read(searchSuggestionControllerProvider).items.single.title,
        'Anime suggestion',
      );

      container.read(searchDomainProvider.notifier).set(SearchDomain.manga);
      final pending = container.read(searchSuggestionControllerProvider);
      expect(pending.items, isEmpty);
      expect(pending.suggestions, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(catalog.mangaCalls, 1);
      catalog.manga.complete(
        ProviderMediaPage(
          items: [_item('Manga suggestion', MultimediaContentType.manga)],
          nextOffset: 0,
          hasMore: false,
        ),
      );
      await _flush();
      expect(
        container.read(searchSuggestionControllerProvider).items.single.title,
        'Manga suggestion',
      );
    },
  );

  test('a late anime suggestion cannot replace the manga tab', () async {
    final catalog = _DeferredSearchProvider();
    final container = ProviderContainer(
      overrides: [
        extensionManagerProvider.overrideWith(
          () => _FakeExtensionManager(catalog),
        ),
        activeProviderProvider.overrideWith(() => _TestActiveProvider(catalog)),
      ],
    );
    addTearDown(container.dispose);
    final subscription = container.listen(
      searchSuggestionControllerProvider,
      (_, _) {},
    );
    addTearDown(subscription.close);
    container
        .read(searchSuggestionControllerProvider.notifier)
        .onQueryChanged('hero');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(catalog.animeCalls, 1);

    container.read(searchDomainProvider.notifier).set(SearchDomain.manga);
    expect(container.read(searchSuggestionControllerProvider).items, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    catalog.manga.complete(
      ProviderMediaPage(
        items: [_item('new manga', MultimediaContentType.manga)],
        nextOffset: 0,
        hasMore: false,
      ),
    );
    await _flush();
    catalog.anime.complete(
      ProviderMediaPage(
        items: [_item('old anime', MultimediaContentType.anime)],
        nextOffset: 0,
        hasMore: false,
      ),
    );
    await _flush();
    expect(
      container.read(searchSuggestionControllerProvider).items.single.title,
      'new manga',
    );
  });

  test(
    'switching anime provider drops stale results and keeps manga independent',
    () async {
      final original = _NamedDeferredProvider('original');
      final alternate = _NamedDeferredProvider('alternate');
      final container = ProviderContainer(
        overrides: [
          extensionManagerProvider.overrideWith(
            () => _TwoProviderManager(original, alternate),
          ),
          activeProviderProvider.overrideWith(
            () => _TestActiveProvider(original),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.read(searchPagedResultsProvider);
      await _flush();
      expect(original.animeCalls, 1);
      await container.read(activeProviderProvider.notifier).set(alternate);
      await _flush();
      expect(alternate.animeCalls, 1);
      alternate.anime.complete(
        ProviderMediaPage(
          items: [_item('alternate', MultimediaContentType.anime)],
          nextOffset: 0,
          hasMore: false,
        ),
      );
      await _flush();
      original.anime.complete(
        ProviderMediaPage(
          items: [_item('stale', MultimediaContentType.anime)],
          nextOffset: 0,
          hasMore: false,
        ),
      );
      await _flush();
      expect(
        container
            .read(searchPagedResultsProvider)
            .results
            .single
            .results
            .single
            .title,
        'alternate',
      );
      container.read(searchDomainProvider.notifier).set(SearchDomain.manga);
      await _flush();
      expect(original.mangaCalls, 1);
      expect(alternate.mangaCalls, 0);
    },
  );

  test('late anime completion cannot overwrite a newer manga domain', () async {
    final fake = _DeferredSearchProvider();
    final container = ProviderContainer(
      overrides: [
        extensionManagerProvider.overrideWith(
          () => _FakeExtensionManager(fake),
        ),
        activeProviderProvider.overrideWith(() => _TestActiveProvider(fake)),
      ],
    );
    addTearDown(container.dispose);

    container.read(searchPagedResultsProvider);
    await _flush();
    expect(fake.animeCalls, 1);

    container.read(searchDomainProvider.notifier).set(SearchDomain.manga);
    await _flush();
    expect(fake.mangaCalls, 1);

    fake.manga.complete(
      ProviderMediaPage(
        items: <MultimediaItem>[
          _item('Manga result', MultimediaContentType.manga),
        ],
        nextOffset: 30,
        hasMore: false,
      ),
    );
    await _flush();

    expect(
      container
          .read(searchPagedResultsProvider)
          .results
          .expand((entry) => entry.results)
          .map((item) => item.title),
      contains('Manga result'),
    );

    fake.anime.complete(
      ProviderMediaPage(
        items: <MultimediaItem>[
          _item('Late anime result', MultimediaContentType.anime),
        ],
        nextOffset: 30,
        hasMore: false,
      ),
    );
    await _flush();

    final renderedTitles = container
        .read(searchPagedResultsProvider)
        .results
        .expand((entry) => entry.results)
        .map((item) => item.title)
        .toList(growable: false);
    expect(renderedTitles, contains('Manga result'));
    expect(renderedTitles, isNot(contains('Late anime result')));
  });

  test(
    'animation domain uses the animation catalog instead of anime',
    () async {
      final fake = _DeferredSearchProvider();
      final container = ProviderContainer(
        overrides: [
          extensionManagerProvider.overrideWith(
            () => _FakeExtensionManager(fake),
          ),
          activeProviderProvider.overrideWith(() => _TestActiveProvider(fake)),
        ],
      );
      addTearDown(container.dispose);

      container.read(searchDomainProvider.notifier).set(SearchDomain.animation);
      container.read(searchPagedResultsProvider);
      await _flush();

      expect(fake.animationCalls, 1);
      expect(fake.animeCalls, 0);

      fake.animation.complete(
        ProviderMediaPage(
          items: <MultimediaItem>[
            _item('Animation result', MultimediaContentType.movie),
          ],
          nextOffset: 30,
          hasMore: false,
        ),
      );
      await _flush();

      final titles = container
          .read(searchPagedResultsProvider)
          .results
          .expand((entry) => entry.results)
          .map((item) => item.title);
      expect(titles, contains('Animation result'));
    },
  );

  test('characters stay in separate character result state', () async {
    final fake = _DeferredSearchProvider();
    final container = ProviderContainer(
      overrides: [
        extensionManagerProvider.overrideWith(
          () => _FakeExtensionManager(fake),
        ),
        activeProviderProvider.overrideWith(() => _TestActiveProvider(fake)),
      ],
    );
    addTearDown(container.dispose);

    container.read(searchDomainProvider.notifier).set(SearchDomain.characters);
    container.read(searchPagedResultsProvider);
    await _flush();

    expect(fake.characterCalls, 1);
    fake.characters.complete(
      ProviderCharacterPage(
        items: <Actor>[
          Actor(
            id: 'c1',
            name: 'Character One',
            image: 'https://img.example/c1.webp',
          ),
        ],
        page: 0,
        hasMore: false,
      ),
    );
    await _flush();

    final state = container.read(searchPagedResultsProvider);
    expect(state.results, isEmpty);
    expect(state.characters.map((item) => item.name), <String>[
      'Character One',
    ]);
  });

  test('all searches every category at once and names each group', () async {
    final fake = _DeferredSearchProvider();
    final extensions = _FakeExtensionManager(fake);
    final container = ProviderContainer(
      overrides: [
        extensionManagerProvider.overrideWith(() => extensions),
        activeProviderProvider.overrideWith(() => _TestActiveProvider(fake)),
      ],
    );
    addTearDown(container.dispose);

    container.read(searchDomainProvider.notifier).set(SearchDomain.all);
    container.read(searchPagedResultsProvider);
    await _flush();

    // All four asked at once, not one after another.
    expect(fake.animeCalls, 1);
    expect(fake.animationCalls, 1);
    expect(fake.mangaCalls, 1);
    expect(fake.characterCalls, 1);
    final calls =
        fake.animeCalls +
        fake.animationCalls +
        fake.mangaCalls +
        fake.characterCalls;
    // ignore: avoid_print
    print(
      'NAV0684 aggregate_requests=$calls registry_snapshots=${extensions.snapshots}',
    );
    expect(extensions.snapshots, 1);

    fake.anime.complete(
      ProviderMediaPage(
        items: <MultimediaItem>[
          _item('Anime hit', MultimediaContentType.anime),
        ],
        nextOffset: 30,
        hasMore: true,
      ),
    );
    fake.animation.complete(
      const ProviderMediaPage(
        items: <MultimediaItem>[],
        nextOffset: 0,
        hasMore: false,
      ),
    );
    fake.manga.complete(
      ProviderMediaPage(
        items: <MultimediaItem>[
          _item('Manga hit', MultimediaContentType.manga),
        ],
        nextOffset: 30,
        hasMore: true,
      ),
    );
    fake.characters.complete(
      ProviderCharacterPage(
        items: <Actor>[Actor(id: 'c1', name: 'Character One')],
        page: 0,
        hasMore: false,
      ),
    );
    await _flush();

    final state = container.read(searchPagedResultsProvider);
    // One group per category that found something, named after it; the
    // empty animation list is left out.
    expect(state.results.map((group) => group.providerId), <String>[
      'anime',
      'manga',
    ]);
    expect(state.results.first.results.single.title, 'Anime hit');
    expect(state.characters.single.name, 'Character One');
    // No paging here: each group leads into its own category for more.
    expect(state.hasMore, isFalse);
    expect(state.isLoading, isFalse);
  });

  test(
    'superseding Search All aborts only its two cancellable native legs',
    () async {
      final fake = _AggregateCancellationProvider();
      final container = ProviderContainer(
        overrides: [
          extensionManagerProvider.overrideWith(
            () => _FakeExtensionManager(fake),
          ),
          activeProviderProvider.overrideWith(() => _TestActiveProvider(fake)),
        ],
      );
      addTearDown(container.dispose);
      final domains = container.read(searchDomainProvider.notifier);
      domains.set(SearchDomain.all);
      container.read(searchPagedResultsProvider);
      await _flush();
      expect(
        (
          fake.animeCalls,
          fake.animationCalls,
          fake.mangaCalls,
          fake.characterCalls,
        ),
        (1, 1, 1, 1),
      );

      domains.set(SearchDomain.manga);
      await _flush();
      expect(fake.mangaCalls, 2);
      final stopped = fake.transportsCancelled;
      // The superseding view succeeds without waiting for either old leg; the
      // still-shared manga and noncancellable character transport are intact.
      fake.manga.complete(
        ProviderMediaPage(
          items: [_item('New manga hit', MultimediaContentType.manga)],
          nextOffset: 1,
          hasMore: false,
        ),
      );
      await _flush();
      expect(
        container
            .read(searchPagedResultsProvider)
            .results
            .single
            .results
            .single
            .title,
        'New manga hit',
      );

      fake.anime.complete(
        const ProviderMediaPage(items: [], nextOffset: 0, hasMore: false),
      );
      fake.animation.complete(
        const ProviderMediaPage(items: [], nextOffset: 0, hasMore: false),
      );
      fake.characters.complete(
        ProviderCharacterPage(items: [], page: 0, hasMore: false),
      );
      await _flush();
      expect(
        container
            .read(searchPagedResultsProvider)
            .results
            .single
            .results
            .single
            .title,
        'New manga hit',
      );
      // ignore: avoid_print
      print('NAV0681 native_transports_aborted=$stopped');
      expect(stopped, 2);
    },
  );

  test('one failing category does not sink the others in all', () async {
    final fake = _DeferredSearchProvider();
    final container = ProviderContainer(
      overrides: [
        extensionManagerProvider.overrideWith(
          () => _FakeExtensionManager(fake),
        ),
        activeProviderProvider.overrideWith(() => _TestActiveProvider(fake)),
      ],
    );
    addTearDown(container.dispose);

    container.read(searchDomainProvider.notifier).set(SearchDomain.all);
    container.read(searchPagedResultsProvider);
    await _flush();

    fake.anime.completeError(StateError('anime is down'));
    fake.animation.completeError(StateError('animation is down'));
    fake.manga.complete(
      ProviderMediaPage(
        items: <MultimediaItem>[
          _item('Manga hit', MultimediaContentType.manga),
        ],
        nextOffset: 30,
        hasMore: false,
      ),
    );
    fake.characters.completeError(StateError('characters are down'));
    await _flush();

    final state = container.read(searchPagedResultsProvider);
    expect(state.errorMessage, isNull);
    expect(state.results.single.providerId, 'manga');
  });
}
