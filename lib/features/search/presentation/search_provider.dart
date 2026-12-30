import 'dart:async';

import 'package:clock/clock.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/utils/catalog_request_window.dart';
import 'search_domain.dart';
import 'search_page_index.dart';

part 'search_provider.g.dart';

/// Non-anime tabs use their own catalog, independently of the selected anime
/// provider and of extension registration order.
AnimeWitcherProvider? searchCatalogProvider(
  SearchDomain domain,
  Iterable<AnimeWitcherProvider> providers, {
  AnimeWitcherProvider? activeAnimeProvider,
}) {
  if (domain == SearchDomain.anime || domain == SearchDomain.all) return null;
  if (domain == SearchDomain.characters &&
      activeAnimeProvider?.supportsCharacters == true) {
    return activeAnimeProvider;
  }
  if (domain == SearchDomain.manga) {
    for (final provider in providers) {
      if (provider is AnimeWitcherNativeProvider) return provider;
    }
    for (final provider in providers) {
      if (provider.supportedTypes.contains(ProviderType.manga)) return provider;
    }
    return null;
  }
  // Animation and characters are exposed by the native catalog API.
  for (final provider in providers) {
    if (provider is AnimeWitcherNativeProvider) return provider;
  }
  return null;
}

/// Filter options for anime follow the chosen provider; other catalogs keep
/// their own provider regardless of the anime selection.
Future<ProviderSearchFilterOptions> searchFilterOptionsFor(
  SearchDomain domain,
  AnimeWitcherProvider? animeProvider,
  AnimeWitcherProvider? catalogProvider,
) async {
  if (!domain.capabilities.showFilter) {
    return const ProviderSearchFilterOptions();
  }
  if (domain == SearchDomain.anime) {
    return await animeProvider?.getSearchFilterOptions() ??
        const ProviderSearchFilterOptions();
  }
  if (domain == SearchDomain.manga) {
    return await catalogProvider?.getMangaSearchFilterOptions() ??
        const ProviderSearchFilterOptions();
  }
  if (domain == SearchDomain.animation && catalogProvider != null) {
    final options = await catalogProvider.getSearchFilterOptions();
    return ProviderSearchFilterOptions(
      statuses: options.statuses,
      types: options.types,
      ageRatings: options.ageRatings,
      years: options.years,
      seasons: options.seasons,
      studios: options.studios,
      genres: options.genres
          .where((genre) => genre != 'انميشن')
          .toList(growable: false),
    );
  }
  return const ProviderSearchFilterOptions();
}

bool searchFilterRequestIsStale(
  SearchDomain domain,
  String? initialAnimeProviderId,
  String? currentAnimeProviderId,
) =>
    domain == SearchDomain.anime &&
    initialAnimeProviderId != currentAnimeProviderId;

class ProviderSearchResult {
  final String providerId;
  final String providerName;
  final List<MultimediaItem> results;

  ProviderSearchResult({
    required this.providerId,
    required this.providerName,
    required this.results,
  });
}

class SearchAggregateState {
  final List<ProviderSearchResult> results;
  final List<Actor> characters;
  final bool isLoading;
  final bool isLoadingMore;
  final bool loadMoreFailed;
  final bool visibleReloadFailed;
  final Set<SearchDomain> failedAllDomains;
  final bool hasMore;
  final int nextOffset;
  final String? errorMessage;

  const SearchAggregateState({
    this.results = const [],
    this.characters = const [],
    this.isLoading = false,
    this.isLoadingMore = false,
    this.loadMoreFailed = false,
    this.visibleReloadFailed = false,
    this.failedAllDomains = const {},
    this.hasMore = false,
    this.nextOffset = 0,
    this.errorMessage,
  });

  SearchAggregateState copyWith({
    List<ProviderSearchResult>? results,
    List<Actor>? characters,
    bool? isLoading,
    bool? isLoadingMore,
    bool? loadMoreFailed,
    bool? visibleReloadFailed,
    Set<SearchDomain>? failedAllDomains,
    bool? hasMore,
    int? nextOffset,
    String? errorMessage,
    bool clearError = false,
  }) {
    return SearchAggregateState(
      results: results ?? this.results,
      characters: characters ?? this.characters,
      isLoading: isLoading ?? this.isLoading,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      loadMoreFailed: loadMoreFailed ?? this.loadMoreFailed,
      visibleReloadFailed: visibleReloadFailed ?? this.visibleReloadFailed,
      failedAllDomains: failedAllDomains ?? this.failedAllDomains,
      hasMore: hasMore ?? this.hasMore,
      nextOffset: nextOffset ?? this.nextOffset,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

@Riverpod(keepAlive: true)
class SearchQuery extends _$SearchQuery {
  @override
  String build() => '';

  void set(String query) => state = query;
}

class SearchProviderFiltersNotifier extends Notifier<ProviderSearchFilters> {
  @override
  ProviderSearchFilters build() {
    ref.watch(searchDomainProvider);
    return const ProviderSearchFilters(sort: 'favorites');
  }

  void set(ProviderSearchFilters value) => state = value;
}

final searchProviderFiltersProvider =
    NotifierProvider<SearchProviderFiltersNotifier, ProviderSearchFilters>(
      SearchProviderFiltersNotifier.new,
    );

class SearchFocusRequestNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void request() => state++;
}

final searchFocusRequestProvider =
    NotifierProvider<SearchFocusRequestNotifier, int>(
      SearchFocusRequestNotifier.new,
    );

class SearchClearRequestNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void request() => state++;
}

final searchClearRequestProvider =
    NotifierProvider<SearchClearRequestNotifier, int>(
      SearchClearRequestNotifier.new,
    );

String _mediaPageKey(MultimediaItem item) {
  final url = item.url.trim();
  return url.isNotEmpty
      ? url
      : '${item.provider ?? ''}|${item.title.trim().toLowerCase()}|${item.year ?? ''}';
}

String _characterPageKey(Actor item) {
  final id = item.id?.trim() ?? '';
  return id.isNotEmpty
      ? id
      : '${item.name.trim().toLowerCase()}|${item.image ?? ''}';
}

typedef _AccountSearchScope = ({int revision, String? owner});

typedef _AllAnimeHandoff = ({
  AnimeWitcherNativeProvider catalog,
  ProviderMediaPage page,
  NativeAnimeSearchScope scope,
  _AccountSearchScope account,
  String query,
  DateTime expiresAt,
  int generation,
});

// Select directly on the revision source. An intermediate provider would
// defer cancellation of in-flight requests after an account or policy change.
void _listenForAccountCatalogChange(Ref ref, void Function() onChanged) {
  final revisions = ref.read(accountDataRevisionProvider.notifier);
  ref.listen(
    accountDataRevisionProvider.select((_) => revisions.catalogRevision),
    (_, _) => onChanged(),
  );
}

class PagedSearchNotifier extends Notifier<SearchAggregateState> {
  final _mediaIndex = SearchPageIndex<MultimediaItem>();
  final _characterIndex = SearchPageIndex<Actor>();
  int _generation = 0;
  String _query = '';
  SearchDomain _domain = SearchDomain.anime;
  ProviderSearchFilters _filters = const ProviderSearchFilters();
  Future<void>? _scheduledReload;
  CancelToken? _nativePage;
  final _pageWindow = CatalogRequestWindow();
  WeakReference<AnimeWitcherProvider>? _settledCommittedProvider;
  _AllAnimeHandoff? _visibleAllAnime;
  _AllAnimeHandoff? _nextAnimeHandoff;
  static const _handoffAge = Duration(seconds: 30);

  _AccountSearchScope _accountSearchScope() => (
    revision: ref.read(accountDataRevisionProvider.notifier).catalogRevision,
    owner: ref.read(animeWitcherAccountServiceProvider).accountUid,
  );

  bool _isDefaultAnimeSearch(ProviderSearchFilters filters) =>
      filters.isEmpty && filters.sort == 'favorites';

  /// Used only by the Anime View All action inside settled committed Search All.
  void openAnimeFromAll() {
    if (ref.read(searchDomainProvider) != SearchDomain.all) return;
    _nextAnimeHandoff = _visibleAllAnime;
    ref.read(searchDomainProvider.notifier).set(SearchDomain.anime);
  }

  /// Failed reloads can leave the old cards visible. Only reuse results
  /// from the current catalog that stayed healthy since page zero.
  bool get canKeepCommittedResultsOnFilterApply {
    final settled = _settledCommittedProvider?.target;
    return settled != null &&
        _scheduledReload == null &&
        !state.isLoading &&
        !state.isLoadingMore &&
        state.errorMessage == null &&
        state.results.any((entry) => entry.results.isNotEmpty) &&
        identical(settled, _provider());
  }

  @override
  SearchAggregateState build() {
    ref.onDispose(() {
      _generation++;
      _cancelCommittedPage();
      _scheduledReload = null;
      _visibleAllAnime = null;
      _nextAnimeHandoff = null;
      _mediaIndex.reset();
      _characterIndex.reset();
    });
    ref.listen(searchQueryProvider, (previous, next) {
      _nextAnimeHandoff = null;
      _query = next;
      // A new search drops what was shown — the catalogue an empty search
      // browses, or the last search — so it is not on screen as if it were
      // the answer while the new one loads.
      _scheduleReload(clearExisting: previous?.trim() != next.trim());
    });
    ref.listen(searchProviderFiltersProvider, (_, next) {
      if (!_isDefaultAnimeSearch(next)) _nextAnimeHandoff = null;
      _scheduleReload();
    });
    ref.listen(searchDomainProvider, (previous, next) {
      if (previous != SearchDomain.all || next != SearchDomain.anime) {
        _nextAnimeHandoff = null;
      }
      _domain = next;
      _scheduleReload(clearExisting: true);
    });
    // An account switch must immediately hide the previous account's items.
    // A failed replacement request must never reveal its cached results.
    _listenForAccountCatalogChange(ref, () {
      _nextAnimeHandoff = null;
      _scheduleReload(clearExisting: true);
    });
    ref.listen(activeProviderProvider, (previous, next) {
      if (!identical(previous, next)) {
        _visibleAllAnime = null;
        _nextAnimeHandoff = null;
      }
      if (previous?.packageName == next?.packageName) return;
      if (_domain == SearchDomain.anime ||
          _domain == SearchDomain.characters ||
          _domain == SearchDomain.all) {
        _scheduleReload(clearExisting: true);
      }
    });
    _query = ref.read(searchQueryProvider);
    _domain = ref.read(searchDomainProvider);
    _scheduleReload(initial: true);
    return const SearchAggregateState(isLoading: true);
  }

  AnimeWitcherProvider? _provider([SearchDomain? domain]) {
    if ((domain ?? _domain) == SearchDomain.anime ||
        (domain ?? _domain) == SearchDomain.all) {
      return ref.read(activeProviderProvider);
    }
    return searchCatalogProvider(
      domain ?? _domain,
      ref.read(extensionManagerProvider.notifier).getAllProviders(),
      activeAnimeProvider: ref.read(activeProviderProvider),
    );
  }

  Future<ProviderMediaPage> _loadPage(
    AnimeWitcherProvider provider,
    int offset,
    SearchDomain domain, {
    CancelToken? cancelToken,
  }) {
    final pageSize = provider.searchPageSize;
    return switch (domain) {
      SearchDomain.anime => provider.searchPage(
        _query,
        _filters,
        offset: offset,
        limit: pageSize,
        cancelToken: cancelToken,
      ),
      SearchDomain.animation => provider.searchAnimationPage(
        _query,
        _filters,
        offset: offset,
        limit: pageSize,
        cancelToken: cancelToken,
      ),
      SearchDomain.manga => provider.searchMangaPage(
        _query,
        _filters,
        offset: offset,
        limit: pageSize,
      ),
      // Characters have a page type of their own, and "all" is assembled
      // from the others by _loadEverything.
      SearchDomain.characters ||
      SearchDomain.all => Future<ProviderMediaPage>.value(
        const ProviderMediaPage(
          items: <MultimediaItem>[],
          nextOffset: 0,
          hasMore: false,
        ),
      ),
    };
  }

  Future<ProviderMediaPage> _loadCommittedPage(
    AnimeWitcherProvider provider,
    int offset,
    SearchDomain domain,
  ) async {
    // Only these transports own the underlying request. Manga can share a
    // pending fetch and third parties aren't required to accept cancellation.
    final canCancel =
        provider is AnimeWitcherNativeProvider &&
        (domain == SearchDomain.anime || domain == SearchDomain.animation);
    final token = canCancel ? CancelToken() : null;
    _nativePage = token;

    try {
      return await _pageWindow.run(
        () => _loadPage(provider, offset, domain, cancelToken: token),
      );
    } on TimeoutException {
      token?.cancel('Search page timed out');
      rethrow;
    } finally {
      if (identical(_nativePage, token)) _nativePage = null;
    }
  }

  void _cancelCommittedPage() {
    _pageWindow.cancel();
    final token = _nativePage;
    _nativePage = null;
    token?.cancel('Committed search superseded');
  }

  Future<ProviderCharacterPage> _loadCharacterPage(
    AnimeWitcherProvider provider,
    int page,
  ) {
    return provider.searchCharacterPage(_query.trim(), page: page);
  }

  /// The first page of each category at once, for [SearchDomain.all]: one
  /// result group per category that found something, named after it, and
  /// the characters beside them. A failed category is identified separately
  /// so the remaining results stay useful. Only when every one fails is it a
  /// full error. Each group links to its own category for more.
  Future<({SearchAggregateState state, _AllAnimeHandoff? handoff})>
  _loadEverything(AnimeWitcherProvider provider, int generation) async {
    const media = <SearchDomain>[
      SearchDomain.anime,
      SearchDomain.animation,
      SearchDomain.manga,
    ];
    List<AnimeWitcherProvider>? providers;
    AnimeWitcherProvider? catalogFor(SearchDomain domain) {
      final snapshot = providers ??= ref
          .read(extensionManagerProvider.notifier)
          .getAllProviders();
      return searchCatalogProvider(
        domain,
        snapshot,
        activeAnimeProvider: provider,
      );
    }

    CancelToken? nativeToken;
    Set<SearchDomain>? failed;
    _AllAnimeHandoff? handoff;
    Future<ProviderMediaPage?> mediaPage(SearchDomain domain) {
      final catalog = domain == SearchDomain.anime
          ? provider
          : catalogFor(domain);
      if (catalog == null) return Future.value(null);
      // Only the native anime/animation transports accept a token here.
      // Keep manga's shared request/cache behavior and third parties intact.
      final cancellable =
          catalog is AnimeWitcherNativeProvider && domain != SearchDomain.manga;
      if (cancellable && nativeToken == null) {
        _nativePage = nativeToken = CancelToken();
      }
      Future<ProviderMediaPage> load() {
        if (domain == SearchDomain.anime &&
            catalog is AnimeWitcherNativeProvider &&
            catalog.runtimeType == AnimeWitcherNativeProvider &&
            _query.trim().isNotEmpty &&
            _isDefaultAnimeSearch(_filters)) {
          final query = _query;
          final account = _accountSearchScope();
          return catalog
              .readCommittedAnimePreview(
                query,
                _filters,
                cancelToken: nativeToken,
              )
              .then((result) {
                if (result.scope case final scope?
                    when result.page.items.isNotEmpty) {
                  handoff = (
                    catalog: catalog,
                    page: result.page,
                    scope: scope,
                    account: account,
                    query: query,
                    expiresAt: clock.now().add(_handoffAge),
                    generation: generation,
                  );
                }
                return result.page;
              });
        }
        return _loadPage(
          catalog,
          0,
          domain,
          cancelToken: cancellable ? nativeToken : null,
        );
      }

      return load().then<ProviderMediaPage?>(
        (page) => page,
        onError: (Object e) {
          if (e is! DioException || !CancelToken.isCancel(e)) {
            (failed ??= <SearchDomain>{}).add(domain);
            debugPrint('[SEARCH ALL] ${domain.name} failed: $e');
          }
          return null;
        },
      );
    }

    try {
      final charactersProvider = catalogFor(SearchDomain.characters);
      final characterPage = charactersProvider == null
          ? Future<ProviderCharacterPage?>.value(null)
          : _loadCharacterPage(
              charactersProvider,
              0,
            ).then<ProviderCharacterPage?>(
              (page) => page,
              onError: (Object e) {
                (failed ??= <SearchDomain>{}).add(SearchDomain.characters);
                debugPrint('[SEARCH ALL] characters failed: $e');
                return null;
              },
            );
      final pages = await Future.wait(media.map(mediaPage));
      final characters = await characterPage;

      if (pages.every((page) => page == null) && characters == null) {
        throw StateError('Every search category failed.');
      }
      return (
        state: SearchAggregateState(
          results: <ProviderSearchResult>[
            for (var i = 0; i < media.length; i++)
              if (pages[i]?.items.isNotEmpty ?? false)
                ProviderSearchResult(
                  providerId: media[i].name,
                  providerName: media[i].name,
                  results: pages[i]!.items,
                ),
          ],
          characters: characters?.items ?? const <Actor>[],
          failedAllDomains: failed == null
              ? const {}
              : Set.unmodifiable(failed!),
          isLoading: false,
        ),
        handoff: handoff,
      );
    } finally {
      if (identical(_nativePage, nativeToken)) _nativePage = null;
    }
  }

  Future<void> _scheduleReload({
    bool clearExisting = false,
    bool initial = false,
    bool keepReloadNotice = false,
  }) {
    const cleared = SearchAggregateState(isLoading: true);
    final scheduled = _scheduledReload;
    if (scheduled != null) {
      if (clearExisting) state = cleared;
      return scheduled;
    }

    // The filter sheet may change the category, reset its filters and apply
    // the selected ones in the same turn. Invalidate old results immediately
    // but start the first page only after those inputs have settled.
    final generation = ++_generation;
    _visibleAllAnime = null;
    _settledCommittedProvider = null;
    _cancelCommittedPage();
    _mediaIndex.reset();
    _characterIndex.reset();
    final reload = Future<void>.microtask(() async {
      if (!ref.mounted || generation != _generation) return;
      // Reading also flushes the domain-dependent defaults when no widget has
      // read them yet. Keep the scheduled reload visible to that listener.
      _filters = ref.read(searchProviderFiltersProvider);
      _scheduledReload = null;
      final handoff = _nextAnimeHandoff;
      _nextAnimeHandoff = null;
      await _loadFirstPage(generation, handoff);
    });
    _scheduledReload = reload;
    if (!initial) {
      state = clearExisting
          ? cleared
          : state.copyWith(
              isLoading: true,
              isLoadingMore: false,
              loadMoreFailed: false,
              visibleReloadFailed: keepReloadNotice,
              failedAllDomains: const {},
              hasMore: false,
              nextOffset: 0,
              clearError: true,
            );
    }
    return reload;
  }

  bool _isCurrent(int generation, SearchDomain domain) =>
      ref.mounted && generation == _generation && domain == _domain;

  ProviderMediaPage? _consumeAnimeHandoff(
    _AllAnimeHandoff? handoff,
    AnimeWitcherProvider provider,
    SearchDomain domain,
    int generation,
  ) {
    if (handoff == null ||
        domain != SearchDomain.anime ||
        generation != handoff.generation + 1 ||
        !identical(provider, handoff.catalog) ||
        handoff.query != _query ||
        !_isDefaultAnimeSearch(_filters) ||
        !handoff.expiresAt.isAfter(clock.now()) ||
        handoff.account != _accountSearchScope() ||
        !handoff.catalog.canTransferCommittedAnimePage(handoff.scope)) {
      return null;
    }
    return handoff.page;
  }

  Future<void> _loadFirstPage(int generation, _AllAnimeHandoff? handoff) async {
    final requestDomain = _domain;
    final provider = _provider();
    if (provider == null) {
      if (_isCurrent(generation, requestDomain)) {
        state = const SearchAggregateState();
      }
      return;
    }

    try {
      if (requestDomain == SearchDomain.all) {
        final everything = await _loadEverything(provider, generation);
        if (!_isCurrent(generation, requestDomain)) return;
        _visibleAllAnime = everything.handoff;
        state = everything.state;
        return;
      }

      if (requestDomain == SearchDomain.characters) {
        final page = await _loadCharacterPage(provider, 0);
        if (!_isCurrent(generation, requestDomain)) return;
        state = SearchAggregateState(
          characters: page.items,
          isLoading: false,
          hasMore: page.hasMore,
          nextOffset: page.page + 1,
        );
        return;
      }

      final page =
          _consumeAnimeHandoff(handoff, provider, requestDomain, generation) ??
          await _loadCommittedPage(provider, 0, requestDomain);
      if (!_isCurrent(generation, requestDomain)) return;
      _settledCommittedProvider = WeakReference(provider);
      state = SearchAggregateState(
        results: page.items.isEmpty
            ? const <ProviderSearchResult>[]
            : <ProviderSearchResult>[
                ProviderSearchResult(
                  providerId: provider.packageName,
                  providerName: provider.name,
                  results: page.items,
                ),
              ],
        isLoading: false,
        hasMore: page.hasMore,
        nextOffset: page.nextOffset,
      );
    } catch (e) {
      if (_isCurrent(generation, requestDomain)) {
        debugPrint('[SEARCH PAGE] initial load failed: $e');
        // Keep the last rendered cards on transient network failures, but
        // don't present them as results for the failed sort/filter request.
        final hasCards =
            state.characters.isNotEmpty ||
            state.results.any((entry) => entry.results.isNotEmpty);
        state = state.copyWith(
          isLoading: false,
          isLoadingMore: false,
          hasMore: false,
          visibleReloadFailed: hasCards,
          errorMessage: hasCards ? null : 'Unable to load search results.',
          clearError: hasCards,
        );
      }
    }
  }

  bool _canLoadMore({required bool retry}) {
    final current = state;
    return !current.isLoading &&
        !current.isLoadingMore &&
        current.hasMore &&
        (!current.loadMoreFailed || retry);
  }

  /// Scroll notifications are frequent even while an append is pending or
  /// exhausted. Let the UI check the same live admission guard synchronously.
  bool get canAutomaticallyLoadMore => _canLoadMore(retry: false);

  Future<void> loadMore({bool retry = false}) async {
    if (!_canLoadMore(retry: retry)) return;
    final provider = _provider();
    if (provider == null) return;
    final generation = _generation;
    final requestDomain = _domain;
    final cursor = state.nextOffset;
    state = state.copyWith(isLoadingMore: true, loadMoreFailed: false);

    try {
      if (requestDomain == SearchDomain.characters) {
        final page = await _loadCharacterPage(provider, cursor);
        if (!_isCurrent(generation, requestDomain)) return;
        if (page.hasMore && page.page + 1 <= cursor) {
          throw StateError('The character page cursor did not advance.');
        }
        final merged = _characterIndex.append(
          state.characters,
          page.items,
          _characterPageKey,
          hasMore: page.hasMore,
        );
        state = SearchAggregateState(
          characters: merged,
          isLoading: false,
          isLoadingMore: false,
          hasMore: page.hasMore,
          nextOffset: page.page + 1,
        );
        return;
      }

      final page = await _loadCommittedPage(provider, cursor, requestDomain);
      if (!_isCurrent(generation, requestDomain)) return;
      if (page.hasMore && page.nextOffset <= cursor) {
        throw StateError('The search page cursor did not advance.');
      }
      final current = state.results.isEmpty
          ? const <MultimediaItem>[]
          : state.results.first.results;
      final merged = _mediaIndex.append(
        current,
        page.items,
        _mediaPageKey,
        hasMore: page.hasMore,
      );
      if (!identical(_settledCommittedProvider?.target, provider)) {
        _settledCommittedProvider = null;
      }
      state = SearchAggregateState(
        results: merged.isEmpty
            ? const <ProviderSearchResult>[]
            : <ProviderSearchResult>[
                ProviderSearchResult(
                  providerId: provider.packageName,
                  providerName: provider.name,
                  results: merged,
                ),
              ],
        isLoading: false,
        isLoadingMore: false,
        hasMore: page.hasMore,
        nextOffset: page.nextOffset,
      );
    } catch (e) {
      if (_isCurrent(generation, requestDomain)) {
        debugPrint('[SEARCH PAGE] load more failed: $e');
        _settledCommittedProvider = null;
        state = state.copyWith(isLoadingMore: false, loadMoreFailed: true);
      }
    }
  }

  Future<void> retryVisibleResults() async {
    if (!state.visibleReloadFailed || state.isLoading) return;
    // Retry just this query. The previous request failed, but the catalog
    // still has useful results; do not force-close shared healthy requests.
    await _scheduleReload(keepReloadNotice: true);
  }

  Future<void> retry() {
    _nextAnimeHandoff = null;
    try {
      _provider()?.prepareForNetworkRetry();
    } catch (_) {
      // A provider's optional connection reset must not block the retry.
    }
    return _scheduleReload();
  }
}

final searchPagedResultsProvider =
    NotifierProvider<PagedSearchNotifier, SearchAggregateState>(
      PagedSearchNotifier.new,
    );

class SearchSuggestionState {
  final List<String> suggestions;

  /// The results the titles came from, for the results shown while typing:
  /// the category searched, or anime when every category is.
  final List<MultimediaItem> items;

  /// Searching every category: what the others found.
  final List<MultimediaItem> animation;
  final List<MultimediaItem> manga;
  final List<Actor> characters;
  final bool isLoading;
  // A single title catalogue failed. Mixed queries keep their established
  // best-effort result merge rather than treating one missing source as fatal.
  final bool mediaFailed;
  final String query;

  const SearchSuggestionState({
    this.suggestions = const [],
    this.items = const [],
    this.animation = const [],
    this.manga = const [],
    this.characters = const [],
    this.isLoading = false,
    this.mediaFailed = false,
    this.query = '',
  });

  bool get hasResults =>
      items.isNotEmpty ||
      animation.isNotEmpty ||
      manga.isNotEmpty ||
      characters.isNotEmpty;

  SearchSuggestionState copyWith({
    List<String>? suggestions,
    List<MultimediaItem>? items,
    List<MultimediaItem>? animation,
    List<MultimediaItem>? manga,
    List<Actor>? characters,
    bool? isLoading,
    bool? mediaFailed,
    String? query,
  }) {
    return SearchSuggestionState(
      suggestions: suggestions ?? this.suggestions,
      items: items ?? this.items,
      animation: animation ?? this.animation,
      manga: manga ?? this.manga,
      characters: characters ?? this.characters,
      isLoading: isLoading ?? this.isLoading,
      mediaFailed: mediaFailed ?? this.mediaFailed,
      query: query ?? this.query,
    );
  }
}

@riverpod
class SearchSuggestionController extends _$SearchSuggestionController {
  final _mediaWait = CatalogRequestWindow();
  Timer? _debounce;
  CancelToken? _inFlight;
  int _generation = 0;

  @override
  SearchSuggestionState build() {
    _listenForAccountCatalogChange(ref, () {
      // Invalidate the in-flight generation and purge the previous account's
      // instant suggestions before requesting the current account's catalog.
      _restartForCatalogChange();
    });
    ref.listen(activeProviderProvider, (previous, next) {
      if (previous?.packageName == next?.packageName) return;
      final domain = ref.read(searchDomainProvider);
      if (domain != SearchDomain.anime &&
          domain != SearchDomain.characters &&
          domain != SearchDomain.all) {
        return;
      }
      _restartForCatalogChange();
    });
    ref.listen(searchDomainProvider, (_, _) => _restartForCatalogChange());
    ref.onDispose(_cancelPendingWork);
    return const SearchSuggestionState();
  }

  void _cancelPendingWork() {
    _debounce?.cancel();
    _mediaWait.cancel();
    _debounce = null;
    final inFlight = _inFlight;
    _inFlight = null;
    inFlight?.cancel();
  }

  void _restartForCatalogChange() => _applyQuery(state.query, force: true);

  void onQueryChanged(String query) => _applyQuery(query);

  void retryMedia(SearchSuggestionState failed) {
    if (!ref.mounted || !failed.mediaFailed || !identical(failed, state)) {
      return;
    }
    _applyQuery(failed.query, force: true);
  }

  void _applyQuery(String query, {bool force = false}) {
    if (!force && query == state.query) return;

    final generation = ++_generation;
    _cancelPendingWork();
    if (query.trim().length < 2) {
      // A catalog change does not change an already empty short-query view.
      if (force) return;
      state = SearchSuggestionState(query: query);
      return;
    }

    state = SearchSuggestionState(query: query, isLoading: true);

    if (!ref.mounted || generation != _generation) return;
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      _debounce = null;
      // Only instant suggestions share this token; a submitted result is
      // owned separately by PagedSearchNotifier.
      final token = CancelToken();
      _inFlight = token;
      var singleMedia = false;
      try {
        final domain = ref.read(searchDomainProvider);
        singleMedia =
            domain == SearchDomain.anime ||
            domain == SearchDomain.animation ||
            domain == SearchDomain.manga;
        final everything = domain == SearchDomain.all;
        final animeProvider = ref.read(activeProviderProvider);
        List<AnimeWitcherProvider>? providers;
        AnimeWitcherProvider? catalogFor(SearchDomain category) {
          if (!everything && domain != category) return null;
          final snapshot = providers ??= ref
              .read(extensionManagerProvider.notifier)
              .getAllProviders();
          return searchCatalogProvider(
            category,
            snapshot,
            activeAnimeProvider: animeProvider,
          );
        }

        final animationProvider = catalogFor(SearchDomain.animation);
        final mangaProvider = catalogFor(SearchDomain.manga);
        final charactersProvider = catalogFor(SearchDomain.characters);
        const none = ProviderSearchFilters();
        Future<List<MultimediaItem>> media(
          Future<List<MultimediaItem>> Function() request,
        ) => singleMedia
            ? _mediaWait.run(request)
            : request().catchError((Object _) => const <MultimediaItem>[]);
        Future<List<MultimediaItem>> mediaPage(
          Future<ProviderMediaPage> Function() request,
        ) => media(() => request().then((page) => page.items));
        // Each category its own catalogue; "all" asks them all at once, as
        // the full search does, and a category that fails is left out.
        final animationFuture = animationProvider != null
            ? mediaPage(
                () => animationProvider.searchAnimationPage(
                  query,
                  none,
                  offset: 0,
                  limit: 20,
                  cancelToken: token,
                ),
              )
            : null;
        final mangaFuture = mangaProvider != null
            ? mediaPage(
                () => mangaProvider.searchMangaPage(
                  query,
                  none,
                  offset: 0,
                  limit: 20,
                  cancelToken: token,
                ),
              )
            : null;
        final charactersFuture = charactersProvider?.supportsCharacters == true
            ? charactersProvider!
                  .searchCharacterPage(query, cancelToken: token)
                  .then((page) => page.items)
                  .catchError((Object _) => const <Actor>[])
            : null;
        final animeFuture =
            animeProvider != null &&
                (everything || domain == SearchDomain.anime)
            ? media(() => animeProvider.search(query, cancelToken: token))
            : null;
        // Unavailable categories have no async work to await. Start all
        // applicable transports above, then join only the active futures.
        final anime = animeFuture == null
            ? const <MultimediaItem>[]
            : await animeFuture;
        final animation = animationFuture == null
            ? const <MultimediaItem>[]
            : await animationFuture;
        final mangaItems = mangaFuture == null
            ? const <MultimediaItem>[]
            : await mangaFuture;
        final characters = charactersFuture == null
            ? const <Actor>[]
            : await charactersFuture;
        // A committed search or newer query may have invalidated this reply.
        // Do not walk either suggestion projection for an abandoned result.
        if (!ref.mounted || generation != _generation || state.query != query) {
          return;
        }
        final results = switch (domain) {
          SearchDomain.animation => animation,
          SearchDomain.manga => mangaItems,
          _ => anime,
        };
        const suggestionLimit = 10;
        const itemLimit = 30;
        final titles = <String>{};
        final seenUrls = <String>{};
        final items = <MultimediaItem>[];
        // The labels and cards have independent first winners. Read each
        // title once and stop only after both visible quotas are filled.
        for (final item in results) {
          final title = item.title.trim();
          if (title.isEmpty) continue;
          if (titles.length < suggestionLimit) titles.add(title);
          if (items.length < itemLimit && seenUrls.add(item.url)) {
            items.add(item);
          }
          if (titles.length == suggestionLimit && items.length == itemLimit) {
            break;
          }
        }
        if (ref.mounted && generation == _generation && state.query == query) {
          state = state.copyWith(
            suggestions: titles.toList(growable: false),
            items: items.toList(growable: false),
            animation: everything ? animation : const [],
            manga: everything ? mangaItems : const [],
            characters: characters.take(12).toList(growable: false),
            isLoading: false,
          );
        }
      } catch (error) {
        if (ref.mounted && generation == _generation && state.query == query) {
          // Signal only this draft's request. An adapter may ignore it; the
          // bounded UI wait never lets that late response replace a retry.
          if (singleMedia && error is TimeoutException) token.cancel();
          state = SearchSuggestionState(query: query, mediaFailed: singleMedia);
        }
      } finally {
        if (identical(_inFlight, token)) _inFlight = null;
      }
    });
  }

  void clear() {
    _generation++;
    _cancelPendingWork();
    state = const SearchSuggestionState();
  }
}
