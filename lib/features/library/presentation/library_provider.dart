import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/anime3rb_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_sync_ids.dart';
import 'package:animewitcher/core/account/witanime_account_service.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_provider.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/services/app_diagnostics.dart';
import '../../../core/storage/anime3rb_library_service.dart';
import '../../../core/storage/library_category.dart';
import '../../../core/storage/library_repository.dart';
import '../../../core/storage/storage_service.dart';
import '../../../core/storage/witanime_library_service.dart';
import './library_auth.dart';
import './library_media_kind.dart';
import './library_page_identity_index.dart';
import './library_state.dart';

part 'library_provider.g.dart';

/// The server total is independent of the number of cards loaded on screen.
class LibraryShelfPageInfo {
  const LibraryShelfPageInfo({
    required this.loaded,
    required this.hasMore,
    required this.loading,
    this.loadFailed = false,
    this.total,
  });

  final int loaded;
  final int? total;
  final bool hasMore;
  final bool loading;
  final bool loadFailed;
}

enum _LibraryBadgeAuthority { localOrNative, witanime, anime3rb }

class _LibraryShelfCursorState {
  int visibleLimit = Library.pageSize;
  int cachedLocalCount = 0;
  int? total;
  bool loading = false;
  bool loadFailed = false;
  bool hasMore = false;
  bool receivedRemotePage = false;
  int mutationVersion = 0;
  AnimeWitcherLibraryCursor? cursor;
  final List<MultimediaItem> items = <MultimediaItem>[];
}

@Riverpod(keepAlive: true)
class Library extends _$Library {
  static const int pageSize = 30;

  final _pages = <String, _LibraryShelfCursorState>{};
  final _pageIdentityIndex = LibraryPageIdentityIndex<MultimediaItem>();
  _LibraryShelfCursorState? _visiblePage;
  int _visibleCount = 0;
  List<MultimediaItem> _visibleSnapshot = const [];
  final _confirmedCounts = <String, Map<LibraryCategory, int>>{};
  final _countRequests = <String, Future<void>>{};
  final _inFlightCountDeltas = <String, Map<LibraryCategory, int>>{};

  int _countRevision = 0;
  int get countRevision => _countRevision;
  int _pageRevision = 0;
  int get pageRevision => _pageRevision;
  int _selectionGeneration = 0;

  String? get _accountUid =>
      ref.read(animeWitcherAccountServiceProvider).accountUid;

  bool get _witanimeAccountSignedIn {
    try {
      return ref.read(witanimeAccountServiceProvider).isSignedIn;
    } catch (_) {
      return false;
    }
  }

  bool get _isWitanimeActiveCatalog {
    try {
      return ref.read(activeProviderProvider) is WitanimeProvider;
    } catch (_) {
      return false;
    }
  }

  bool _useWitanimeShelf(LibraryMediaKind kind) =>
      kind == LibraryMediaKind.anime &&
      _isWitanimeActiveCatalog &&
      _witanimeAccountSignedIn;

  bool _usesWitanimeSync({String? providerId, bool manga = false}) {
    if (manga || !_witanimeAccountSignedIn) return false;
    final normalized = providerId?.trim() ?? '';
    return normalized == WitanimeProvider.id ||
        (normalized.isEmpty && _isWitanimeActiveCatalog);
  }

  bool get _anime3rbAccountSignedIn {
    try {
      return ref.read(anime3rbAccountServiceProvider).isSignedIn;
    } catch (_) {
      return false;
    }
  }

  bool get _isAnime3rbActiveCatalog {
    try {
      return ref.read(activeProviderProvider) is Anime3rbProvider;
    } catch (_) {
      return false;
    }
  }

  bool _useAnime3rbShelf(LibraryMediaKind kind) =>
      kind == LibraryMediaKind.anime &&
      _isAnime3rbActiveCatalog &&
      _anime3rbAccountSignedIn;

  bool _usesAnime3rbSync({String? providerId, bool manga = false}) {
    if (manga || !_anime3rbAccountSignedIn) return false;
    final normalized = providerId?.trim() ?? '';
    return normalized == Anime3rbProvider.id ||
        (normalized.isEmpty && _isAnime3rbActiveCatalog);
  }

  LibraryCategory? localOnlyAnimeWitcherCategory(String url) {
    try {
      final category = _localItemCategory(url);
      if (category == null || isWitanimeSyncedCategory(category)) return null;
      return category;
    } catch (_) {
      return null;
    }
  }

  String _pageKey(LibraryMediaKind kind, LibraryCategory category) =>
      _pageKeyForOwner(_accountUid, kind, category);

  String _pageKeyForOwner(
    String? owner,
    LibraryMediaKind kind,
    LibraryCategory category,
  ) => 'native:${owner ?? 'guest'}:${kind.storageKey}:${category.storageKey}';

  String _countsKey(LibraryMediaKind kind) =>
      _countsKeyForOwner(_accountUid, kind);

  String _countsKeyForOwner(String? owner, LibraryMediaKind kind) =>
      '${_pageKeyForOwner(owner, kind, LibraryCategory.watching)}:counts';

  _LibraryShelfCursorState _page(
    LibraryMediaKind kind,
    LibraryCategory category,
  ) => _pageForOwner(_accountUid, kind, category);

  _LibraryShelfCursorState _pageForOwner(
    String? owner,
    LibraryMediaKind kind,
    LibraryCategory category,
  ) => _pages.putIfAbsent(
    _pageKeyForOwner(owner, kind, category),
    _LibraryShelfCursorState.new,
  );

  List<MultimediaItem> _localItems(
    LibraryMediaKind kind,
    LibraryCategory category,
  ) => filterLibraryItemsByKind(
    ref.read(libraryRepositoryProvider).getLibraryItems(category: category),
    kind,
  );

  Map<String, int> _cachedCategoryCounts(LibraryMediaKind kind) {
    final owner = _accountUid;
    if (owner == null || owner.isEmpty) return const <String, int>{};
    return ref
        .read(storageServiceProvider)
        .getCachedLibraryCounts(
          providerKey: 'native',
          accountKey: owner,
          mediaKindKey: kind.storageKey,
        );
  }

  int? _cachedCategoryCount(LibraryMediaKind kind, LibraryCategory category) =>
      _cachedCategoryCounts(kind)[category.storageKey];

  Future<void> _saveCachedCategoryCounts(
    LibraryMediaKind kind,
    Map<LibraryCategory, int> counts,
  ) async {
    final owner = _accountUid;
    if (owner == null || owner.isEmpty || counts.isEmpty) return;
    await ref
        .read(storageServiceProvider)
        .setCachedLibraryCounts(
          providerKey: 'native',
          accountKey: owner,
          mediaKindKey: kind.storageKey,
          counts: {
            for (final entry in counts.entries)
              entry.key.storageKey: entry.value,
          },
        );
  }

  /// Counts are loaded on opening a shelf, never during provider construction.
  Future<void> refreshServerCounts(LibraryMediaKind kind) {
    final key = _countsKey(kind);
    if (_confirmedCounts.containsKey(key)) return Future<void>.value();
    final active = _countRequests[key];
    if (active != null) return active;
    final service = ref.read(animeWitcherAccountServiceProvider);
    if (!service.isSignedIn) return Future<void>.value();
    final account = service.accountUid;

    final request = () async {
      try {
        final counts = await service.fetchLibraryCounts(
          manga: kind == LibraryMediaKind.manga,
        );
        if (!ref.mounted ||
            account != service.accountUid ||
            key != _countsKey(kind)) {
          return;
        }
        final deltas = _inFlightCountDeltas.remove(key);
        final adjusted = deltas == null || deltas.isEmpty
            ? counts
            : <LibraryCategory, int>{
                for (final entry in counts.entries)
                  entry.key: (entry.value + (deltas[entry.key] ?? 0)).clamp(
                    0,
                    1 << 30,
                  ),
              };
        _confirmedCounts[key] = adjusted;
        await _saveCachedCategoryCounts(kind, adjusted);
        _countRevision++;
        refresh();
      } catch (_) {
        // An offline count is unknown, not zero. Retry on the next visit.
      }
    }();
    _countRequests[key] = request;
    return request.whenComplete(() {
      _countRequests.remove(key);
      _inFlightCountDeltas.remove(key);
    });
  }

  List<MultimediaItem> _remoteSnapshot(_LibraryShelfCursorState page) {
    final count = page.visibleLimit.clamp(0, page.items.length);
    if (!identical(_visiblePage, page) || _visibleCount != count) {
      // Retain one shelf across state changes such as loading and counts.
      // Old state must not observe in-place mutations of the page.
      _visiblePage = page;
      _visibleCount = count;
      _visibleSnapshot = List.unmodifiable(page.items.take(count));
    }
    return _visibleSnapshot;
  }

  /// Proof that these are the immutable rows of the current native account
  /// and shelf. Local and third-party projections never return this identity.
  Object? currentNativeSnapshotIdentity(LibrarySuccess shelf) {
    if (!identical(shelf.items, _visibleSnapshot)) return null;
    final owner = _accountUid;
    if (owner == null) return null;
    final page =
        _pages[_pageKeyForOwner(owner, shelf.mediaKind, shelf.category)];
    return page != null && identical(page, _visiblePage) ? page : null;
  }

  void _invalidateVisibleSnapshot(_LibraryShelfCursorState page) {
    if (identical(_visiblePage, page)) {
      _visiblePage = null;
      _visibleSnapshot = const [];
    }
  }

  List<MultimediaItem> _visibleItems(
    LibraryMediaKind kind,
    LibraryCategory category,
  ) {
    if (_useWitanimeShelf(kind) && isWitanimeSyncedCategory(category)) {
      final page = _page(kind, category);
      final items = ref.read(witanimeLibraryServiceProvider).itemsForCategory(
        category,
      );
      page.cachedLocalCount = items.length;
      return items.take(page.visibleLimit).toList(growable: false);
    }
    if (_useAnime3rbShelf(kind)) {
      final page = _page(kind, category);
      final items = ref.read(anime3rbLibraryServiceProvider).itemsForCategory(
        category,
      );
      page.cachedLocalCount = items.length;
      return items.take(page.visibleLimit).toList(growable: false);
    }
    final page = _page(kind, category);
    if (_accountUid != null) {
      if (!page.receivedRemotePage && page.mutationVersion == 0) {
        page.cachedLocalCount = 0;
        return const <MultimediaItem>[];
      }
      page.cachedLocalCount = page.items.length;
      return _remoteSnapshot(page);
    }
    final local = ref
        .read(libraryRepositoryProvider)
        .getLocalShelf(
          category: category,
          manga: kind == LibraryMediaKind.manga,
          limit: page.visibleLimit,
        );
    page.cachedLocalCount = local.total;
    // After a successful page, Firestore ordering is authoritative. Older
    // local caches can contain more cards than the requested server page.
    return page.receivedRemotePage
        ? _remoteSnapshot(page)
        : local.items;
  }

  int? _knownTotal(LibraryMediaKind kind, LibraryCategory category) =>
      _page(kind, category).total ??
      _confirmedCounts[_countsKey(kind)]?[category];

  LibraryShelfPageInfo pageInfo(
    LibraryMediaKind kind,
    LibraryCategory category, {
    int? loadedLocalCount,
  }) {
    // Resolve the current account and cursor once: totals and visibility
    // belong to the same account snapshot as this rendered shelf.
    final owner = _accountUid;
    final page = _pageForOwner(owner, kind, category);
    final total = page.total ??
        _confirmedCounts[_countsKeyForOwner(owner, kind)]?[category];
    final signedInNative =
        owner != null &&
        !(_useWitanimeShelf(kind) && isWitanimeSyncedCategory(category)) &&
        !_useAnime3rbShelf(kind);
    final pendingInitialRemote =
        signedInNative &&
        !page.receivedRemotePage &&
        page.mutationVersion == 0 &&
        !page.loadFailed;
    final count =
        (page.receivedRemotePage ||
            (signedInNative && page.mutationVersion > 0))
        ? page.items.length
        : (loadedLocalCount ?? page.cachedLocalCount);
    final loaded = count.clamp(0, page.visibleLimit);
    return LibraryShelfPageInfo(
      loaded: loaded,
      total: total,
      hasMore:
          (total == null ||
              loaded < total ||
              (kind == LibraryMediaKind.anime &&
                  category == LibraryCategory.watching &&
                  page.cursor?.totalIsConfirmed == false)) &&
          (page.hasMore ||
              page.loading ||
              page.loadFailed ||
              pendingInitialRemote ||
              (!page.receivedRemotePage &&
                  page.cachedLocalCount > page.visibleLimit)),
      loading: page.loading || pendingInitialRemote,
      loadFailed: page.loadFailed,
    );
  }

  int? categoryCount(LibraryMediaKind kind, LibraryCategory category) =>
      _categoryCount(
        kind,
        category,
        kind == LibraryMediaKind.anime
            ? _animeBadgeAuthority()
            : _LibraryBadgeAuthority.localOrNative,
        () => _localItems(kind, category).length,
        () => _cachedCategoryCount(kind, category),
      );

  _LibraryBadgeAuthority _animeBadgeAuthority() {
    try {
      final provider = ref.read(activeProviderProvider);
      if (provider is WitanimeProvider && _witanimeAccountSignedIn) {
        return _LibraryBadgeAuthority.witanime;
      }
      if (provider is Anime3rbProvider && _anime3rbAccountSignedIn) {
        return _LibraryBadgeAuthority.anime3rb;
      }
    } catch (_) {
      // An unavailable provider leaves the local/native authority unchanged.
    }
    return _LibraryBadgeAuthority.localOrNative;
  }

  /// Batch badge counts for the requested phone tabs without opening shelves.
  Map<LibraryCategory, int?> categoryCountsFor(
    LibraryMediaKind kind,
    Iterable<LibraryCategory> categories,
  ) {
    final count = _countProjection();
    return {for (final category in categories) category: count(kind, category)};
  }

  /// A synchronous desktop sidebar projection.
  Map<LibraryMediaKind, Map<LibraryCategory, int?>> categoryCounts({
    required bool witanimeAnime,
  }) {
    final count = _countProjection();
    return {
      for (final kind in LibraryMediaKind.values)
        kind: {
          for (final category in LibraryCategory.valuesForCatalog(
            witanimeAnime: witanimeAnime && kind == LibraryMediaKind.anime,
          ))
            category: count(kind, category),
        },
    };
  }

  // Reuse local, cached and Witanime counts only within this projection.
  // Writes and account switches remain visible to the next caller.
  int? Function(LibraryMediaKind, LibraryCategory) _countProjection() {
    Map<String, ({int anime, int manga})>? local;
    final cached = <LibraryMediaKind, Map<String, int>>{};
    Map<LibraryCategory, int>? witanime;
    _LibraryBadgeAuthority? animeAuthority;
    return (kind, category) {
      final authority = kind == LibraryMediaKind.anime
          ? (animeAuthority ??= _animeBadgeAuthority())
          : _LibraryBadgeAuthority.localOrNative;
      if (authority == _LibraryBadgeAuthority.witanime &&
          isWitanimeSyncedCategory(category)) {
        final counts = witanime ??= ref
            .read(witanimeLibraryServiceProvider)
            .badgeCounts();
        return counts[category] ?? 0;
      }
      return _categoryCount(
        kind,
        category,
        authority,
        () {
          final counts = (local ??= ref
              .read(storageServiceProvider)
              .getLocalLibraryCounts())[category.storageKey];
          return (kind == LibraryMediaKind.manga
                  ? counts?.manga
                  : counts?.anime) ??
              0;
        },
        () => cached.putIfAbsent(
          kind,
          () => _cachedCategoryCounts(kind),
        )[category.storageKey],
      );
    };
  }

  int? _categoryCount(
    LibraryMediaKind kind,
    LibraryCategory category,
    _LibraryBadgeAuthority authority,
    int Function() getLocal,
    int? Function() getCached,
  ) {
    if (authority == _LibraryBadgeAuthority.witanime &&
        isWitanimeSyncedCategory(category)) {
      return ref
          .read(witanimeLibraryServiceProvider)
          .countForCategory(category);
    }
    if (authority == _LibraryBadgeAuthority.anime3rb) {
      return ref
          .read(anime3rbLibraryServiceProvider)
          .countForCategory(category);
    }
    final confirmed = _knownTotal(kind, category);
    if (confirmed != null) return confirmed;
    if (!ref.read(animeWitcherAccountServiceProvider).isSignedIn) {
      return getLocal();
    }
    final cached = getCached();
    if (cached != null && cached > 0) return cached;
    final local = getLocal();
    if (local > 0) return local;
    // Do not render an unqueried server shelf as a confirmed empty shelf.
    return cached;
  }

  @override
  LibraryState build() {
    ref.watch(accountDataRevisionProvider);
    ref.listen(activeProviderProvider, (previous, next) {
      if (previous?.packageName != next?.packageName && ref.mounted) {
        _countRevision++;
        refresh();
      }
    });
    final wtService = ref.watch(witanimeLibraryServiceProvider);
    void onWitanimeChanged() {
      if (ref.mounted) {
        _countRevision++;
        refresh();
      }
    }

    wtService.addListener(onWitanimeChanged);
    ref.onDispose(() => wtService.removeListener(onWitanimeChanged));
    final a3Service = ref.watch(anime3rbLibraryServiceProvider);
    void onAnime3rbChanged() {
      if (ref.mounted) {
        _countRevision++;
        refresh();
      }
    }

    a3Service.addListener(onAnime3rbChanged);
    ref.onDispose(() => a3Service.removeListener(onAnime3rbChanged));

    final kind = LibraryMediaKind.fromStorageKey(
      ref.read(storageServiceProvider).getString('library_media_kind'),
    );
    final category = _categoryFor();
    final items = _visibleItems(kind, category);
    return items.isEmpty
        ? LibraryEmpty(category, kind)
        : LibrarySuccess(items, category, kind);
  }

  List<MultimediaItem> itemsForCategory(
    LibraryMediaKind kind,
    LibraryCategory category,
  ) => _visibleItems(kind, category);

  /// Only guest/local shelves may search beyond their displayed page.
  /// A signed-in or external catalogue keeps its provider-authoritative view.
  LocalLibraryTitleMatches? findCompleteLocalTitles(
    LibraryMediaKind kind,
    List<LibraryCategory> categories, {
    required bool Function(String) matchesTitle,
    required Set<String> candidateHistoryUrls,
    required int limit,
    int Function(String, int?, String, int?)? compare,
  }) {
    if (_accountUid != null ||
        _useWitanimeShelf(kind) ||
        _useAnime3rbShelf(kind) ||
        categories.any(
          (category) => _page(kind, category).receivedRemotePage,
        )) {
      return null;
    }
    return ref
        .read(storageServiceProvider)
        .findLocalLibraryTitles(
          categories: categories.map((category) => category.storageKey),
          manga: kind == LibraryMediaKind.manga,
          matchesTitle: matchesTitle,
          candidateHistoryUrls: candidateHistoryUrls,
          limit: limit,
          compare: compare,
        );
  }

  /// Load only the missing search shelves. Signed-in shelves retain their
  /// existing provider/page authority; only shelves sourced from the local
  /// library participate in the shared read.
  Map<LibraryCategory, List<MultimediaItem>> itemsForSearchShelves(
    LibraryMediaKind kind,
    Iterable<LibraryCategory> categories,
  ) {
    final shelves = <LibraryCategory, List<MultimediaItem>>{};
    final local = <LibraryCategory, _LibraryShelfCursorState>{};
    final guest = _accountUid == null;
    final witanime = _useWitanimeShelf(kind);
    final anime3rb = _useAnime3rbShelf(kind);
    for (final category in categories) {
      final page = _page(kind, category);
      if (guest &&
          !anime3rb &&
          !(witanime && isWitanimeSyncedCategory(category)) &&
          !page.receivedRemotePage) {
        local[category] = page;
      } else {
        shelves[category] = _visibleItems(kind, category);
      }
    }
    if (local.length == 1) {
      final category = local.keys.single;
      shelves[category] = _visibleItems(kind, category);
    } else if (local.isNotEmpty) {
      final batch = ref
          .read(libraryRepositoryProvider)
          .getLocalShelves(
            limits: {
              for (final entry in local.entries)
                entry.key.storageKey: entry.value.visibleLimit,
            },
            manga: kind == LibraryMediaKind.manga,
          );
      for (final entry in local.entries) {
        final shelf = batch[entry.key.storageKey]!;
        entry.value.cachedLocalCount = shelf.total;
        shelves[entry.key] = shelf.items;
      }
    }
    return shelves;
  }

  LibraryCategory get selectedCategory => state.category;
  LibraryMediaKind get selectedMediaKind => state.mediaKind;

  LibraryState refresh({
    LibraryCategory? category,
    LibraryMediaKind? mediaKind,
  }) {
    _pageRevision++;
    final selected = category ?? state.category;
    final selectedKind = mediaKind ?? state.mediaKind;
    final items = _visibleItems(selectedKind, selected);
    state = items.isEmpty
        ? LibraryEmpty(selected, selectedKind)
        : LibrarySuccess(items, selected, selectedKind);
    return state;
  }

  /// Only the first 30 cards are fetched on entry. An expanded shelf retains
  /// its loaded cards and cursor when a fresh first page is requested.
  Future<void> refreshVisibleFromServer({
    LibraryCategory? category,
    LibraryMediaKind? mediaKind,
  }) async {
    final kind = mediaKind ?? state.mediaKind;
    final shelf = category ?? state.category;
    final page = _page(kind, shelf);
    if (page.loading) return;
    if (_useWitanimeShelf(kind) && isWitanimeSyncedCategory(shelf)) {
      page.loading = true;
      page.loadFailed = false;
      refresh();
      try {
        final wtLibrary = ref.read(witanimeLibraryServiceProvider);
        await wtLibrary.retryPendingSync(
          onLocalChanged: () {
            _countRevision++;
            if (ref.mounted) refresh();
          },
        );
        await wtLibrary.refreshListsFromServer();
        unawaited(ref.read(witanimeAccountServiceProvider).refreshProfile());
      } catch (_) {
        page.loadFailed = true;
      } finally {
        page.loading = false;
        _countRevision++;
        if (ref.mounted) refresh();
      }
      return;
    }
    if (_useAnime3rbShelf(kind)) {
      page.loading = true;
      page.loadFailed = false;
      refresh();
      try {
        final a3Library = ref.read(anime3rbLibraryServiceProvider);
        await a3Library.retryPendingSync(
          onLocalChanged: () {
            _countRevision++;
            if (ref.mounted) refresh();
          },
        );
        await a3Library.refreshListsFromServer();
        unawaited(ref.read(anime3rbAccountServiceProvider).refreshProfile());
      } catch (_) {
        page.loadFailed = true;
      } finally {
        page.loading = false;
        _countRevision++;
        if (ref.mounted) refresh();
      }
      return;
    }
    final service = ref.read(animeWitcherAccountServiceProvider);
    final account = service.accountUid;
    if (account == null) return;
    unawaited(refreshServerCounts(kind));
    page.loading = true;
    page.loadFailed = false;
    refresh();
    final key = _pageKey(kind, shelf);
    final mutationVersion = page.mutationVersion;
    final elapsed = Stopwatch()..start();
    try {
      final result = await (kind == LibraryMediaKind.anime &&
                  shelf == LibraryCategory.watching &&
                  service.animeLibrarySessionIdentity != null
              ? ref.read(animeWitcherWatchingShelfCacheProvider).readPage()
              : service.fetchLibraryPage(
                  category: shelf,
                  manga: kind == LibraryMediaKind.manga,
                ))
          .timeout(const Duration(seconds: 25));
      if (!ref.mounted ||
          account != service.accountUid ||
          key != _pageKey(kind, shelf) ||
          page.mutationVersion != mutationVersion) {
        return;
      }

      _invalidateVisibleSnapshot(page);
      _pageIdentityIndex.invalidate(page.items);
      if (page.receivedRemotePage &&
          page.visibleLimit > pageSize &&
          page.items.length > pageSize) {
        final targetLength = result.total < pageSize
            ? result.total
            : page.items.length.clamp(pageSize, result.total);
        final merged = <MultimediaItem>[];
        final seen = <String>{};
        for (final item in result.items) {
          if (seen.add(_mediaIdentity(item.url))) merged.add(item);
        }
        for (final item in page.items) {
          if (merged.length >= targetLength) break;
          if (seen.add(_mediaIdentity(item.url))) merged.add(item);
        }
        page.items
          ..clear()
          ..addAll(merged);
        page.cursor ??= result.nextCursor;
        page.total = result.total;
        page.hasMore =
            page.items.length < result.total &&
            (result.hasMore || page.cursor != null);
        page.visibleLimit = page.items.length.clamp(pageSize, 20000);
      } else {
        page.items
          ..clear()
          ..addAll(result.items);
        page.cursor = result.nextCursor;
        page.total = result.total;
        page.hasMore = result.hasMore;
        page.visibleLimit = pageSize;
      }
      page.receivedRemotePage = true;
      final counts = _confirmedCounts[_countsKey(kind)];
      if (counts != null) {
        counts[shelf] = result.total;
        _countRevision++;
      }
      await _saveCachedCategoryCounts(kind, {shelf: result.total});
    } catch (error) {
      page.loadFailed = true;
      appDiagnostics.record('library.page', {
        'action': 'first',
        'status': error is TimeoutException ? 'timeout' : 'failed',
        'reason': 'native',
        'durationMs': elapsed.elapsedMilliseconds,
        'retryable': true,
      });
    } finally {
      page.loading = false;
      if (!page.loadFailed) {
        appDiagnostics.record('library.page', {
          'action': 'first',
          'status': 'ok',
          'reason': 'native',
          'durationMs': elapsed.elapsedMilliseconds,
          'count': page.visibleLimit,
        });
      }
      if (ref.mounted) refresh();
    }
  }

  /// Next pages are requested only by a visible grid reaching its bottom.
  Future<void> loadNextPage({
    required LibraryMediaKind mediaKind,
    required LibraryCategory category,
  }) async {
    final page = _page(mediaKind, category);
    if (page.loading) return;
    final key = _pageKey(mediaKind, category);
    final service = ref.read(animeWitcherAccountServiceProvider);
    final account = service.accountUid;
    if (account == null) {
      page.visibleLimit += pageSize;
      refresh();
      return;
    }
    if (!page.receivedRemotePage) {
      await refreshVisibleFromServer(category: category, mediaKind: mediaKind);
      if (!ref.mounted || _pageKey(mediaKind, category) != key) return;
      if (!page.receivedRemotePage || page.loadFailed) {
        if (page.cachedLocalCount > page.visibleLimit) {
          page.visibleLimit = (page.visibleLimit + pageSize).clamp(
            pageSize,
            page.cachedLocalCount,
          );
          page.loadFailed = false;
          refresh();
        }
        return;
      }
      if (!page.hasMore || page.visibleLimit > pageSize) return;
    }
    final total = _knownTotal(mediaKind, category);
    if (total != null &&
        page.items.length >= total &&
        !(mediaKind == LibraryMediaKind.anime &&
            category == LibraryCategory.watching &&
            page.hasMore)) {
      page.hasMore = false;
      return;
    }
    if (!page.hasMore) return;
    page.loading = true;
    page.loadFailed = false;
    final mutationVersion = page.mutationVersion;
    refresh();
    final elapsed = Stopwatch()..start();
    try {
      final cursor = page.cursor;
      if (cursor == null) {
        page.loadFailed = true;
        return;
      }
      final result = await (mediaKind == LibraryMediaKind.anime &&
                  category == LibraryCategory.watching &&
                  service.animeLibrarySessionIdentity != null
              ? ref
                    .read(animeWitcherWatchingShelfCacheProvider)
                    .readPage(cursor: cursor)
              : service.fetchLibraryPage(
                  category: category,
                  manga: mediaKind == LibraryMediaKind.manga,
                  cursor: cursor,
                ))
          .timeout(const Duration(seconds: 25));
      if (!ref.mounted ||
          account != service.accountUid ||
          _pageKey(mediaKind, category) != key ||
          page.mutationVersion != mutationVersion) {
        return;
      }
      // Appending never changes the already visible prefix, and a changed
      // visible length is detected when the snapshot is next read.
      _pageIdentityIndex.append(
        page.items,
        result.items,
        (item) => _mediaIdentity(item.url),
        hasMore: result.hasMore,
      );
      page.cursor = result.nextCursor;
      page.hasMore = result.hasMore;
      page.visibleLimit = page.items.length;
      page.total = result.total;
      await _saveCachedCategoryCounts(mediaKind, {category: result.total});
    } catch (error) {
      page.loadFailed = true;
      appDiagnostics.record('library.page', {
        'action': 'next',
        'status': error is TimeoutException ? 'timeout' : 'failed',
        'reason': 'native',
        'durationMs': elapsed.elapsedMilliseconds,
        'retryable': true,
      });
    } finally {
      page.loading = false;
      if (!page.loadFailed) {
        appDiagnostics.record('library.page', {
          'action': 'next',
          'status': 'ok',
          'reason': 'native',
          'durationMs': elapsed.elapsedMilliseconds,
          'count': page.visibleLimit,
        });
      }
      if (ref.mounted) refresh();
    }
  }

  bool _shouldRefreshShelfOnSelect(
    LibraryMediaKind kind,
    LibraryCategory category,
  ) {
    final page = _page(kind, category);
    return !page.receivedRemotePage ||
        page.loadFailed ||
        page.visibleLimit <= pageSize;
  }

  Future<void> selectCategory(LibraryCategory category) async {
    final generation = ++_selectionGeneration;
    final kind = state.mediaKind;
    final account = _accountUid;
    await ref.read(libraryRepositoryProvider).setSelectedCategory(category);
    if (ref.mounted &&
        generation == _selectionGeneration &&
        account == _accountUid) {
      refresh(category: category);
      if (_shouldRefreshShelfOnSelect(kind, category)) {
        unawaited(
          refreshVisibleFromServer(category: category, mediaKind: kind),
        );
      }
    }
  }

  Future<void> select(
    LibraryMediaKind mediaKind,
    LibraryCategory category,
  ) async {
    final generation = ++_selectionGeneration;
    final account = _accountUid;
    await ref
        .read(storageServiceProvider)
        .setString('library_media_kind', mediaKind.storageKey);
    await ref.read(libraryRepositoryProvider).setSelectedCategory(category);
    if (ref.mounted &&
        generation == _selectionGeneration &&
        account == _accountUid) {
      refresh(category: category, mediaKind: mediaKind);
      if (_shouldRefreshShelfOnSelect(mediaKind, category)) {
        unawaited(
          refreshVisibleFromServer(category: category, mediaKind: mediaKind),
        );
      }
    }
  }

  Future<void> selectMediaKind(LibraryMediaKind mediaKind) async {
    final generation = ++_selectionGeneration;
    final account = _accountUid;
    await ref
        .read(storageServiceProvider)
        .setString('library_media_kind', mediaKind.storageKey);
    if (ref.mounted &&
        generation == _selectionGeneration &&
        account == _accountUid) {
      final category = _categoryFor();
      refresh(category: category, mediaKind: mediaKind);
      if (_shouldRefreshShelfOnSelect(mediaKind, category)) {
        unawaited(
          refreshVisibleFromServer(category: category, mediaKind: mediaKind),
        );
      }
    }
  }

  LibraryCategory _categoryFor() =>
      ref.read(libraryRepositoryProvider).getSelectedCategory();

  String _mediaIdentity(String url) {
    final animeId = AnimeWitcherSyncIds.animeIdFromUrl(url);
    if (animeId != null) return 'aw:$animeId';
    return url.trim();
  }

  Iterable<LibraryCategory> _loadedNativeCategories(
    String url,
    LibraryMediaKind kind,
  ) sync* {
    final id = _mediaIdentity(url);
    for (final category in LibraryCategory.primaryValues) {
      final page = _pages[_pageKey(kind, category)];
      if (page != null &&
          _pageIdentityIndex.contains(
            page.items,
            id,
            (item) => _mediaIdentity(item.url),
          )) {
        yield category;
      }
    }
  }

  LibraryCategory? _trackedCategoryForMutation(
    String url,
    LibraryMediaKind kind,
  ) =>
      _localItemCategory(url) ?? _loadedNativeCategories(url, kind).firstOrNull;

  MultimediaItem? _findLocalItemByUrl(
    LibraryMediaKind kind,
    LibraryCategory category,
    String url,
  ) {
    final id = _mediaIdentity(url);
    final repository = ref.read(libraryRepositoryProvider);
    final projected = repository.runtimeType == LibraryRepository
        ? repository.tryProjectMutationCard(
            category: category,
            manga: kind == LibraryMediaKind.manga,
            identity: id,
            identityFor: _mediaIdentity,
          )
        : null;
    if (projected != null) return projected.item;
    for (final item in _localItems(kind, category)) {
      if (_mediaIdentity(item.url) == id) return item;
    }
    return null;
  }

  void _adjustCategoryCount(
    LibraryMediaKind kind,
    LibraryCategory category,
    int delta,
  ) {
    if (delta == 0) return;
    final key = _countsKey(kind);
    if (_countRequests.containsKey(key)) {
      final deltas = _inFlightCountDeltas.putIfAbsent(
        key,
        () => <LibraryCategory, int>{},
      );
      deltas[category] = (deltas[category] ?? 0) + delta;
    }
    final page = _page(kind, category);
    final known = _knownTotal(kind, category);
    if (known != null) {
      final next = (known + delta).clamp(0, 1 << 30);
      page.total = next;
      _confirmedCounts[key]?[category] = next;
      unawaited(_saveCachedCategoryCounts(kind, {category: next}));
    } else {
      final cached = _cachedCategoryCount(kind, category);
      if (cached != null) {
        unawaited(
          _saveCachedCategoryCounts(kind, {
            category: (cached + delta).clamp(0, 1 << 30),
          }),
        );
      }
    }
    _countRevision++;
  }

  void _addLocalItemToShelf(
    LibraryMediaKind kind,
    LibraryCategory category,
    MultimediaItem item,
  ) {
    final page = _page(kind, category);
    final id = _mediaIdentity(item.url);
    final previousLength = page.items.length;
    _invalidateVisibleSnapshot(page);
    _pageIdentityIndex.invalidate(page.items);
    page.mutationVersion++;
    page.items.removeWhere((row) => _mediaIdentity(row.url) == id);
    final hadItem = page.items.length != previousLength;
    page.items.insert(0, item);
    if (page.receivedRemotePage &&
        !hadItem &&
        page.items.length > page.visibleLimit) {
      page.visibleLimit = page.items.length;
    }
    if (!hadItem) _adjustCategoryCount(kind, category, 1);
  }

  void _removeLocalItemFromShelf(
    LibraryMediaKind kind,
    LibraryCategory category,
    String url,
  ) {
    final page = _page(kind, category);
    final id = _mediaIdentity(url);
    _invalidateVisibleSnapshot(page);
    _pageIdentityIndex.invalidate(page.items);
    page.mutationVersion++;
    page.items.removeWhere((row) => _mediaIdentity(row.url) == id);
    _adjustCategoryCount(kind, category, -1);
  }

  void _upsertLocalItemInShelf(
    LibraryMediaKind kind,
    LibraryCategory category,
    MultimediaItem item,
  ) {
    final page = _page(kind, category);
    final id = _mediaIdentity(item.url);
    final index = page.items.indexWhere((row) => _mediaIdentity(row.url) == id);
    if (index >= 0) {
      _invalidateVisibleSnapshot(page);
      page.items[index] = item;
    }
  }

  Future<void> addItem(
    MultimediaItem item, {
    LibraryCategory? category,
    LibraryMembership? membership,
  }) async {
    final selected = category ?? state.category;
    if (selected == LibraryCategory.favorite) {
      await setFavorite(item, true, membership: membership);
      return;
    }
    final manga = item.contentType == MultimediaContentType.manga;
    if (_usesWitanimeSync(providerId: item.provider, manga: manga)) {
      final wtLibrary = ref.read(witanimeLibraryServiceProvider);
      if (isWitanimeSyncedCategory(selected)) {
        if (localOnlyAnimeWitcherCategory(item.url) != null) {
          await ref.read(storageServiceProvider).setLibraryItemCategory(
            item.url,
            null,
          );
        }
        await wtLibrary.setCategory(
          item,
          selected,
          previousMembership: membership,
          onLocalChanged: () {
            _countRevision++;
            refresh();
          },
        );
        _countRevision++;
        refresh();
        return;
      }
      final existingWt = wtLibrary.cachedMembership(item.url);
      if (existingWt?.category != null ||
          (membership?.category != null &&
              isWitanimeSyncedCategory(membership!.category!))) {
        await wtLibrary.setCategory(
          item,
          null,
          previousMembership: membership,
          onLocalChanged: () {
            _countRevision++;
            refresh();
          },
        );
      }
    }
    if (_usesAnime3rbSync(providerId: item.provider, manga: manga)) {
      final a3Library = ref.read(anime3rbLibraryServiceProvider);
      await a3Library.setCategory(
        item,
        selected,
        previousMembership: membership,
        onLocalChanged: () {
          _countRevision++;
          refresh();
        },
      );
      _countRevision++;
      refresh();
      return;
    }
    _requireSignedIn(allowWitanimeOnly: _usesWitanimeSync(providerId: item.provider, manga: manga) && !isWitanimeSyncedCategory(selected));
    await _addNativeItem(item, selected, membership: membership);
  }

  Future<void> _addNativeItem(
    MultimediaItem item,
    LibraryCategory selected, {
    LibraryMembership? membership,
    bool Function()? isCurrent,
  }) async {
    if (isCurrent?.call() == false) return;
    final manga = item.contentType == MultimediaContentType.manga;
    final kind = manga ? LibraryMediaKind.manga : LibraryMediaKind.anime;
    var tracked =
        _trackedCategoryForMutation(item.url, kind) ?? membership?.category;
    void syncLocal() {
      final current = _localItemCategory(item.url);
      if (current != tracked) {
        if (tracked != null) {
          _removeLocalItemFromShelf(kind, tracked!, item.url);
        }
        if (current != null) {
          _addLocalItemToShelf(
            kind,
            current,
            _findLocalItemByUrl(kind, current, item.url) ?? item,
          );
        }
        tracked = current;
      } else if (current != null) {
        _upsertLocalItemInShelf(
          kind,
          current,
          _findLocalItemByUrl(kind, current, item.url) ?? item,
        );
      }
    }

    await ref
        .read(libraryRepositoryProvider)
        .addToLibrary(
          item,
          category: selected,
          membership: membership,
          isCurrent: isCurrent,
          onLocalChanged: () {
            syncLocal();
            refresh();
          },
        );
    if (isCurrent?.call() == false) return;
    syncLocal();
    refresh();
  }

  /// Uses the same native shelf mutations as Details, but binds a quick
  /// preview's confirmed, single-field change to the owner that chose it.
  Future<void> editNativeAnimePreviewMembership(
    MultimediaItem item, {
    required LibraryMembership previous,
    required LibraryMembership next,
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent()) return;
    if (AnimeWitcherSyncIds.nativePreviewAnimeId(item) == null) {
      throw ArgumentError.value(item.url, 'item', 'Not a native anime.');
    }
    await _editNativePreviewMembership(
      item,
      manga: false,
      previous: previous,
      next: next,
      isCurrent: isCurrent,
    );
  }

  Future<void> editNativeMangaPreviewMembership(
    MultimediaItem item, {
    required LibraryMembership previous,
    required LibraryMembership next,
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent()) return;
    if (AnimeWitcherSyncIds.nativePreviewMangaId(item) == null) {
      throw ArgumentError.value(item.url, 'item', 'Not a native manga.');
    }
    await _editNativePreviewMembership(
      item,
      manga: true,
      previous: previous,
      next: next,
      isCurrent: isCurrent,
    );
  }

  Future<void> _editNativePreviewMembership(
    MultimediaItem item, {
    required bool manga,
    required LibraryMembership previous,
    required LibraryMembership next,
    required bool Function() isCurrent,
  }) async {
    final categoryChanged = next.category != previous.category;
    final favoriteChanged = next.favorite != previous.favorite;
    if (categoryChanged && favoriteChanged) {
      throw ArgumentError('Change one library field at a time.');
    }
    if (!categoryChanged && !favoriteChanged) return;
    _requireSignedIn();
    if (favoriteChanged) {
      await _setNativeFavorite(
        item,
        next.favorite,
        membership: previous,
        isCurrent: isCurrent,
      );
    } else if (next.category == null) {
      await _clearNativeCategory(
        item.url,
        manga: manga,
        previousCategory: previous.category,
        isCurrent: isCurrent,
      );
    } else {
      final category = next.category!;
      final categories = manga
          ? LibraryCategory.primaryValues
          : LibraryCategory.assignmentValuesFor(item);
      if (!categories.contains(category)) {
        throw ArgumentError('List is unavailable for this title.');
      }
      await _addNativeItem(
        item,
        category,
        membership: previous,
        isCurrent: isCurrent,
      );
    }
  }

  /// Remove just the selected shelf membership, using that shelf's authority
  /// rather than the provider attached to the poster (which can differ).
  Future<bool> removeSelectedFromShelf(
    MultimediaItem item, {
    required LibraryMediaKind kind,
    required LibraryCategory category,
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent() || !kind.accepts(item)) return false;
    final favorite = category == LibraryCategory.favorite;
    bool matches(LibraryMembership? membership) =>
        membership != null &&
        (favorite ? membership.favorite : membership.category == category);
    void refreshExternal() {
      if (!isCurrent()) return;
      _countRevision++;
      refresh();
    }

    if (_useWitanimeShelf(kind) && isWitanimeSyncedCategory(category)) {
      final service = ref.read(witanimeLibraryServiceProvider);
      final membership = service.cachedMembership(item.url);
      if (!matches(membership)) return false;
      if (favorite) {
        await service.setFavorite(item, false, previousMembership: membership);
      } else {
        await service.setCategory(item, null, previousMembership: membership);
      }
      refreshExternal();
      return true;
    }
    if (_useAnime3rbShelf(kind)) {
      final service = ref.read(anime3rbLibraryServiceProvider);
      final membership = service.cachedMembership(item.url);
      if (!matches(membership)) return false;
      if (favorite) {
        await service.setFavorite(item, false, previousMembership: membership);
      } else {
        await service.setCategory(item, null, previousMembership: membership);
      }
      refreshExternal();
      return true;
    }

    final storage = ref.read(storageServiceProvider);
    final local = storage.getLibraryItemByExactUrl(item.url);
    final localOwner = storage.getLibraryItemSyncedAccountUid(item.url);
    if ((local != null && !kind.accepts(local)) ||
        (localOwner != null && localOwner != _accountUid)) {
      return false;
    }
    final repository = ref.read(libraryRepositoryProvider);
    final currentCategory = local == null
        ? _loadedNativeCategories(item.url, kind).firstOrNull
        : repository.getItemCategory(item.url);
    if (favorite) {
      final page = _pages[_pageKey(kind, LibraryCategory.favorite)];
      final marked = local != null
          ? repository.isFavorite(item.url)
          : page != null &&
                _pageIdentityIndex.contains(
                  page.items,
                  _mediaIdentity(item.url),
                  (row) => _mediaIdentity(row.url),
                );
      if (!marked) return false;
      await _setNativeFavorite(
        local ?? item,
        false,
        membership: (category: currentCategory, favorite: true),
        isCurrent: isCurrent,
      );
    } else {
      if (currentCategory != category) return false;
      await _clearNativeCategory(
        item.url,
        manga: kind == LibraryMediaKind.manga,
        previousCategory: category,
        isCurrent: isCurrent,
      );
    }
    return true;
  }

  Future<void> clearItemCategory(
    String url, {
    bool manga = false,
    String? providerId,
    LibraryCategory? previousCategory,
  }) async {
    if (_usesWitanimeSync(providerId: providerId, manga: manga)) {
      final wtLibrary = ref.read(witanimeLibraryServiceProvider);
      final wtExisting = wtLibrary.cachedMembership(url);
      final hadWtCategory =
          wtExisting?.category != null ||
          (previousCategory != null &&
              isWitanimeSyncedCategory(previousCategory));
      if (hadWtCategory) {
        await wtLibrary.setCategory(
          MultimediaItem(
            title: '',
            url: url,
            posterUrl: '',
            provider: WitanimeProvider.id,
          ),
          null,
          previousMembership: (
            category: previousCategory ?? wtExisting?.category,
            favorite: wtExisting?.favorite ?? false,
          ),
          onLocalChanged: () {
            _countRevision++;
            refresh();
          },
        );
      }
      if (localOnlyAnimeWitcherCategory(url) != null) {
        await ref.read(storageServiceProvider).setLibraryItemCategory(url, null);
      }
      _countRevision++;
      refresh();
      return;
    }
    if (_usesAnime3rbSync(providerId: providerId, manga: manga)) {
      final a3Library = ref.read(anime3rbLibraryServiceProvider);
      final existing = a3Library.cachedMembership(url);
      await a3Library.setCategory(
        MultimediaItem(
          title: '',
          url: url,
          posterUrl: '',
          provider: Anime3rbProvider.id,
        ),
        null,
        previousMembership: (
          category: previousCategory ?? existing?.category,
          favorite: existing?.favorite ?? false,
        ),
        onLocalChanged: () {
          _countRevision++;
          refresh();
        },
      );
      _countRevision++;
      refresh();
      return;
    }
    await _clearNativeCategory(
      url,
      manga: manga,
      previousCategory: previousCategory,
    );
  }

  Future<void> _clearNativeCategory(
    String url, {
    required bool manga,
    LibraryCategory? previousCategory,
    bool Function()? isCurrent,
  }) async {
    _requireSignedIn();
    final kind = manga ? LibraryMediaKind.manga : LibraryMediaKind.anime;
    var tracked = _trackedCategoryForMutation(url, kind) ?? previousCategory;
    void syncLocal() {
      final current = _localItemCategory(url);
      if (current != tracked) {
        if (tracked != null) {
          _removeLocalItemFromShelf(kind, tracked!, url);
        }
        if (current != null) {
          final restored = _findLocalItemByUrl(kind, current, url);
          if (restored != null) _addLocalItemToShelf(kind, current, restored);
        }
        tracked = current;
      }
      if (current == null) {
        for (final cached in _loadedNativeCategories(url, kind).toList()) {
          if (cached != tracked) {
            _removeLocalItemFromShelf(kind, cached, url);
          }
        }
      }
    }

    await ref
        .read(libraryRepositoryProvider)
        .clearCategory(
          url,
          manga: manga,
          isCurrent: isCurrent,
          onLocalChanged: () {
            syncLocal();
            refresh();
          },
        );
    if (isCurrent?.call() == false) return;
    syncLocal();
    refresh();
  }

  Future<void> setFavorite(
    MultimediaItem item,
    bool favorite, {
    LibraryMembership? membership,
  }) async {
    final manga = item.contentType == MultimediaContentType.manga;
    if (_usesWitanimeSync(providerId: item.provider, manga: manga)) {
      await ref.read(witanimeLibraryServiceProvider).setFavorite(
        item,
        favorite,
        previousMembership: membership,
        onLocalChanged: () {
          _countRevision++;
          refresh();
        },
      );
      _countRevision++;
      refresh();
      return;
    }
    if (_usesAnime3rbSync(providerId: item.provider, manga: manga)) {
      await ref.read(anime3rbLibraryServiceProvider).setFavorite(
        item,
        favorite,
        previousMembership: membership,
        onLocalChanged: () {
          _countRevision++;
          refresh();
        },
      );
      _countRevision++;
      refresh();
      return;
    }
    await _setNativeFavorite(item, favorite, membership: membership);
  }

  Future<void> _setNativeFavorite(
    MultimediaItem item,
    bool favorite, {
    LibraryMembership? membership,
    bool Function()? isCurrent,
  }) async {
    final manga = item.contentType == MultimediaContentType.manga;
    _requireSignedIn();
    final kind = manga ? LibraryMediaKind.manga : LibraryMediaKind.anime;
    var trackedFavorite = membership?.favorite ?? isFavorite(item.url);
    void syncLocal() {
      final current = isFavorite(item.url);
      if (current == trackedFavorite) return;
      if (current) {
        _addLocalItemToShelf(
          kind,
          LibraryCategory.favorite,
          _findLocalItemByUrl(kind, LibraryCategory.favorite, item.url) ?? item,
        );
      } else {
        _removeLocalItemFromShelf(kind, LibraryCategory.favorite, item.url);
      }
      trackedFavorite = current;
    }

    await ref
        .read(libraryRepositoryProvider)
        .setFavorite(
          item,
          favorite,
          membership: membership,
          isCurrent: isCurrent,
          onLocalChanged: () {
            syncLocal();
            refresh();
          },
        );
    if (isCurrent?.call() == false) return;
    syncLocal();
    refresh();
  }

  void _requireSignedIn({bool allowWitanimeOnly = false}) {
    if (allowWitanimeOnly && _witanimeAccountSignedIn) return;
    requireLibrarySignIn(
      ref.read(animeWitcherAccountServiceProvider).isSignedIn,
    );
  }

  bool isFavorite(String url, {String? providerId}) {
    if (_usesWitanimeSync(providerId: providerId)) {
      final wt = ref.read(witanimeLibraryServiceProvider).cachedMembership(url);
      if (wt != null) return wt.favorite;
    }
    if (_usesAnime3rbSync(providerId: providerId)) {
      final a3 = ref.read(anime3rbLibraryServiceProvider).cachedMembership(url);
      if (a3 != null) return a3.favorite;
    }
    return ref.read(libraryRepositoryProvider).isFavorite(url);
  }

  LibraryCategory? itemCategory(
    String url, {
    String? providerId,
    bool manga = false,
  }) {
    if (_usesWitanimeSync(providerId: providerId, manga: manga)) {
      final wt = ref.read(witanimeLibraryServiceProvider).cachedMembership(url);
      if (wt?.category != null) return wt!.category;
      return localOnlyAnimeWitcherCategory(url);
    }
    if (_usesAnime3rbSync(providerId: providerId, manga: manga)) {
      return ref
          .read(anime3rbLibraryServiceProvider)
          .cachedMembership(url)
          ?.category;
    }
    return _trackedCategoryForMutation(
      url,
      manga ? LibraryMediaKind.manga : LibraryMediaKind.anime,
    );
  }

  LibraryCategory? _localItemCategory(String url) =>
      ref.read(libraryRepositoryProvider).getItemCategory(url);
}
