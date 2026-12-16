import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/account/account_providers.dart';
import '../../../../core/extensions/extension_manager.dart';
import '../../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../../core/extensions/providers/witanime_provider.dart';
import '../../../../core/storage/library_category.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/app_search_field.dart';
import '../../../../shared/widgets/app_side_menu.dart';
import '../../../characters/presentation/characters_screen.dart';
import '../../../more/presentation/recent_watched_screen.dart';
import '../custom_lists_provider.dart';
import '../history_provider.dart';
import '../library_lists.dart';
import '../library_media_kind.dart';
import '../library_provider.dart';
import '../library_state.dart';
import 'bookmarks_tab.dart';
import 'custom_lists_screen.dart';

String _t(BuildContext context, String en, String ar) =>
    appText(context, english: en, arabic: ar);

enum LibraryPhoneSection { anime, manga, characters }

String _sectionLabel(BuildContext context, LibraryPhoneSection section) =>
    switch (section) {
      LibraryPhoneSection.anime => _t(context, 'Anime', 'أنمي'),
      LibraryPhoneSection.manga => _t(context, 'Manga', 'مانجا'),
      LibraryPhoneSection.characters => _t(context, 'Characters', 'شخصيات'),
    };

LibraryMediaKind? _sectionKind(LibraryPhoneSection section) =>
    switch (section) {
      LibraryPhoneSection.anime => LibraryMediaKind.anime,
      LibraryPhoneSection.manga => LibraryMediaKind.manga,
      LibraryPhoneSection.characters => null,
    };

final _animeHistoryCount = watchHistoryProvider.select(animeLibraryRecentCount);
final _mangaHistoryCount = watchHistoryProvider.select(mangaLibraryRecentCount);

typedef _LibraryListTab = ({
  String key,
  String label,
  int? count,
  LibraryCategory? category,
});

typedef _NativeNameSortSource = ({
  List<MultimediaItem> items,
  Object shelf,
  Object? provider,
  int accountRevision,
});

typedef _LibrarySearchResults = ({
  String input,
  LibraryTitleQuery query,
  LibraryMediaKind kind,
  List<HistoryItem>? history,
  List<MultimediaItem> items,
  Expando<String> titleKeys,
  bool completeLocal,
  bool truncated,
});

/// Route status is queried by taps and scroll-end handlers, not used to
/// render the shelf. Keep the ModalRoute dependency on this small ancestor
/// so these guards do not invalidate the Library when a route covers it.
class _PhoneRouteLookup extends StatelessWidget {
  const _PhoneRouteLookup({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      _PhoneRoute(route: ModalRoute.of(context), child: child);

  static bool controlsActive(BuildContext context) {
    if (!context.mounted) return false;
    final route = context.getInheritedWidgetOfExactType<_PhoneRoute>()?.route;
    return (route?.isCurrent ?? true) &&
        TickerMode.getValuesNotifier(context).value.enabled;
  }
}

class _PhoneRoute extends InheritedWidget {
  const _PhoneRoute({required this.route, required super.child});

  final ModalRoute<Object?>? route;

  @override
  bool updateShouldNotify(_PhoneRoute oldWidget) => route != oldWidget.route;
}

/// The phone library is always a poster grid. The bar below search selects a
/// concrete list; the filter chooses Anime, Manga, or favorite Characters and
/// which list tabs are visible.
class LibraryPhoneShelves extends ConsumerStatefulWidget {
  const LibraryPhoneShelves({super.key, required this.prefs});

  // Keep the same stored filter choices if the library crosses the wide
  // breakpoint during resizing, split view or device rotation.
  final LibraryShelfPrefs prefs;

  @override
  ConsumerState<LibraryPhoneShelves> createState() =>
      _LibraryPhoneShelvesState();
}

class _LibraryPhoneShelvesState extends ConsumerState<LibraryPhoneShelves> {
  late final LibraryShelfPrefs _prefs;
  late LibraryPhoneSection _section;
  final TextEditingController _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'Library search');
  String _selectedListKey = LibraryCategory.watching.storageKey;
  String _query = '';
  LibraryTitleQuery _parsedQuery = LibraryTitleQuery('');

  void _updateQuery(String value) {
    _query = value;
    _parsedQuery = LibraryTitleQuery(value);
  }

  final _canClear = ValueNotifier(false);
  final Set<LibraryMediaKind> _startedHistorySync = <LibraryMediaKind>{};
  final _historySync = RecentHistorySync();
  bool _filterOpen = false;
  ModalRoute<void>? _filterRoute;

  Timer? _typing;
  String? _deferredQuery;
  static const Duration _typingPause = Duration(milliseconds: 500);

  void _cancelPendingSearch() {
    _typing?.cancel();
    _deferredQuery = null;
  }

  void _applySearch(String query) {
    if (!mounted) return;
    if (!TickerMode.valuesOf(context).enabled) {
      _deferredQuery = query;
      return;
    }
    setState(() => _updateQuery(query));
  }

  final Map<(LibraryMediaKind, LibraryCategory), List<MultimediaItem>> _lists =
      <(LibraryMediaKind, LibraryCategory), List<MultimediaItem>>{};
  final Map<(LibraryMediaKind, LibraryCategory), int?> _tabCounts = {};
  final PageStorageBucket _scrollBucket = PageStorageBucket();
  Object? _listsFor;
  LibrarySort? _listsSort;
  _NativeNameSortSource? _nativeNameSortSource;
  _LibrarySearchResults? _searchResults;

  @override
  void initState() {
    super.initState();
    _prefs = widget.prefs..addListener(_onShelfPrefsChanged);
    final library = ref.read(libraryProvider);
    _section = library.mediaKind == LibraryMediaKind.manga
        ? LibraryPhoneSection.manga
        : LibraryPhoneSection.anime;
    _selectedListKey = library.category.storageKey;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!TickerMode.valuesOf(context).enabled) return;
    final deferred = _deferredQuery;
    if (deferred != null) {
      _deferredQuery = null;
      _updateQuery(deferred);
    }
    final kind = _sectionKind(_section);
    if (kind == null || _startedHistorySync.contains(kind)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !TickerMode.valuesOf(context).enabled) return;
      _syncHistoryIfNeeded();
    });
  }

  void _syncHistoryIfNeeded() {
    final kind = _sectionKind(_section);
    if (kind == null ||
        _startedHistorySync.contains(kind) ||
        !_prefs.showsRecent()) {
      return;
    }
    _startedHistorySync.add(kind);
    unawaited(_syncHistory(kind));
  }

  Future<void> _syncHistory(LibraryMediaKind kind) async {
    try {
      await _historySync.warm(ref, mediaKind: kind);
    } catch (_) {
      // Keep the latest local history when the account is temporarily offline.
    }
  }

  @override
  void dispose() {
    _typing?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    _canClear.dispose();
    _prefs.removeListener(_onShelfPrefsChanged);
    final staleFilter = _filterRoute;
    if (staleFilter != null) {
      // The old handset filter never gets to mutate an unmounted section.
      // Remove only its exact route, without popping a newer overlay.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (staleFilter.isActive) {
          staleFilter.navigator?.removeRoute(staleFilter);
        }
      });
    }
    super.dispose();
  }

  List<MultimediaItem> _list(
    LibraryMediaKind kind,
    LibraryCategory category, {
    bool usePublishedRows = false,
    bool active = false,
  }) => _lists.putIfAbsent((kind, category), () {
    final library = ref.read(libraryProvider.notifier);
    // TabBarView retains its old child builders while paging. They can
    // mount the incoming page after Library.select has already hydrated it.
    // Read the current published shelf instead of hydrating it again from
    // an old builder. Other shelves and custom notifiers still read their
    // own source, including while a selection has not yet been published.
    final published = usePublishedRows && library.runtimeType == Library
        ? ref.read(libraryProvider)
        : null;
    final selected =
        published?.mediaKind == kind && published?.category == category
        ? switch (published) {
            LibrarySuccess(:final items) => items,
            LibraryEmpty() => const <MultimediaItem>[],
            _ => null,
          }
        : null;
    final sorted = sortLibraryItems(
      selected ?? library.itemsForCategory(kind, category),
      _prefs.sort,
    );
    if (active && selected != null && published is LibrarySuccess) {
      _nativeNameSortSource = _nativeSortSource(library, published);
    }
    return sorted;
  });

  _NativeNameSortSource? _nativeSortSource(
    Library library,
    LibrarySuccess view,
  ) {
    if (library.runtimeType != Library ||
        _prefs.sort != LibrarySort.name ||
        !_parsedQuery.isEmpty ||
        view.mediaKind != _sectionKind(_section) ||
        view.category.storageKey != _selectedListKey ||
        !_prefs.shows(view.category)) {
      return null;
    }
    final provider = ref.read(activeProviderProvider);
    if (provider != null &&
        provider.runtimeType != AnimeWitcherNativeProvider) {
      return null;
    }
    final shelf = library.currentNativeSnapshotIdentity(view);
    if (shelf == null) return null;
    return (
      items: view.items,
      shelf: shelf,
      provider: provider,
      accountRevision: ref.read(accountDataRevisionProvider),
    );
  }

  Iterable<MultimediaItem> _entries(
    LibraryMediaKind kind,
    List<HistoryItem> history, {
    required bool witanimeAnime,
  }) sync* {
    final categories = LibraryCategory.valuesForCatalog(
      witanimeAnime: witanimeAnime,
    ).where(_prefs.shows);
    final missing = categories
        .where((category) => !_lists.containsKey((kind, category)))
        .toList(growable: false);
    if (missing.isNotEmpty) {
      final shelves = ref
          .read(libraryProvider.notifier)
          .itemsForSearchShelves(kind, missing);
      for (final entry in shelves.entries) {
        _lists[(kind, entry.key)] = sortLibraryItems(entry.value, _prefs.sort);
      }
    }
    final seen = <String>{};
    for (final category in categories) {
      for (final item in _list(kind, category)) {
        if (seen.add(item.url)) yield item;
      }
    }
    if (libraryKindHasRecent(kind) && _prefs.showsRecent()) {
      for (final entry in sortLibrarySearchHistory(
        libraryRecentEntries(history, kind),
        _prefs.sort,
      )) {
        if (seen.add(entry.item.url)) yield entry.item;
      }
    }
  }

  void _forgetSearchResults() => _searchResults = null;

  bool _searchHasUnloadedItems(
    LibraryMediaKind kind, {
    required bool witanimeAnime,
  }) {
    if (_searchResults?.completeLocal == true) return false;
    final library = ref.read(libraryProvider.notifier);
    for (final category in LibraryCategory.valuesForCatalog(
      witanimeAnime: witanimeAnime,
    ).where(_prefs.shows)) {
      final loaded = _lists[(kind, category)]?.length;
      final page = library.pageInfo(kind, category, loadedLocalCount: loaded);
      if (page.hasMore || page.loading || page.loadFailed) return true;
    }
    return false;
  }

  void _onShelfPrefsChanged() {
    setState(() {
      _nativeNameSortSource = null;
      _forgetSearchResults();
    });
    if (TickerMode.valuesOf(context).enabled) _syncHistoryIfNeeded();
  }

  List<MultimediaItem> _searchItems(
    LibraryMediaKind kind,
    List<HistoryItem> history, {
    required bool witanimeAnime,
    required LibraryTitleQuery query,
  }) {
    // WatchHistory publishes immutable snapshots. Manga and hidden history
    // do not participate in the search, so their updates need not reset it.
    final sourceHistory = libraryKindHasRecent(kind) && _prefs.showsRecent()
        ? history
        : null;
    final prior = _searchResults;
    final reusable =
        prior != null &&
        prior.kind == kind &&
        identical(prior.history, sourceHistory);
    if (reusable && prior.input == _query) return prior.items;
    // Keep normalized text only while searching the same snapshot. These
    // weak keys neither retain old titles nor grow the persistent shelf data.
    final titleKeys = reusable ? prior.titleKeys : Expando<String>();

    final List<MultimediaItem> items;
    var completeLocal = false;
    var truncated = false;
    if (reusable && query.sameWordsAs(prior.query)) {
      items = prior.items;
      completeLocal = prior.completeLocal;
      truncated = prior.truncated;
    } else if (reusable && !prior.truncated && query.narrows(prior.query)) {
      items = query.filter(prior.items, titleKeys: titleKeys);
      completeLocal = prior.completeLocal;
    } else {
      final categories = LibraryCategory.valuesForCatalog(
        witanimeAnime: witanimeAnime,
      ).where(_prefs.shows).toList(growable: false);
      final hasDeepLocalShelf = categories.any(
        (category) => (_tabCounts[(kind, category)] ?? 0) > Library.pageSize,
      );
      final historyMatches = hasDeepLocalShelf && sourceHistory != null
          ? sortLibrarySearchHistory(
              libraryRecentEntries(
                sourceHistory,
                kind,
              ).where((record) => query.matchesTitle(record.item.title)),
              _prefs.sort,
            )
          : const <HistoryItem>[];
      final local = hasDeepLocalShelf
          ? ref
                .read(libraryProvider.notifier)
                .findCompleteLocalTitles(
                  kind,
                  categories,
                  matchesTitle: query.matchesTitle,
                  candidateHistoryUrls: historyMatches
                      .map((r) => r.item.url)
                      .toSet(),
                  limit: 120,
                  compare: switch (_prefs.sort) {
                    LibrarySort.added => null,
                    LibrarySort.name => (
                      a,
                      _,
                      b,
                      _,
                    ) => a.toLowerCase().compareTo(b.toLowerCase()),
                    LibrarySort.year => (_, a, _, b) => (b ?? 0).compareTo(
                      a ?? 0,
                    ),
                  },
                )
          : null;
      if (local == null) {
        items = query.filter(
          _entries(kind, history, witanimeAnime: witanimeAnime),
          titleKeys: titleKeys,
        );
      } else {
        items = local.items;
        completeLocal = true;
        truncated = local.truncated;
        // Existing local shelf priority wins over watch history before matching.
        final claimed = local.historyOwners;
        for (final record in historyMatches) {
          if (!claimed.add(record.item.url)) continue;
          if (items.length >= 120) {
            truncated = true;
            break;
          }
          items.add(record.item);
        }
      }
    }
    // Keep only the list that the grid would already hold. Clearing the field
    // or changing a data/prefs source releases this view-local reference.
    _searchResults = (
      input: _query,
      query: query,
      kind: kind,
      history: sourceHistory,
      items: items,
      titleKeys: titleKeys,
      completeLocal: completeLocal,
      truncated: truncated,
    );
    return items;
  }

  List<_LibraryListTab> _listTabs(
    LibraryMediaKind kind, {
    required bool witanimeAnime,
    required int recentCount,
  }) {
    final tabs = <_LibraryListTab>[];
    if (libraryKindHasRecent(kind) && _prefs.showsRecent()) {
      if (!_prefs.hideEmpty || recentCount > 0) {
        tabs.add((
          key: LibraryShelfPrefs.recentKey,
          label: libraryRecentLabel(context, kind),
          count: recentCount,
          category: null,
        ));
      }
    }
    final categories = LibraryCategory.valuesForCatalog(
      witanimeAnime: witanimeAnime,
    ).where(_prefs.shows);
    final missing = categories.where(
      (category) => !_tabCounts.containsKey((kind, category)),
    );
    if (missing.isNotEmpty) {
      final counts = ref
          .read(libraryProvider.notifier)
          .categoryCountsFor(kind, missing);
      for (final entry in counts.entries) {
        _tabCounts[(kind, entry.key)] = entry.value;
      }
    }

    for (final category in categories) {
      // The server total can exceed the number of loaded poster cards.
      final count = _tabCounts[(kind, category)];
      if (_prefs.hideEmpty && count == 0) continue;
      tabs.add((
        key: category.storageKey,
        label: libraryCategoryLabel(context, category, kind),
        count: count,
        category: category,
      ));
    }
    return tabs;
  }

  _LibraryListTab? _effectiveTab(List<_LibraryListTab> tabs) {
    for (final tab in tabs) {
      if (tab.key == _selectedListKey) return tab;
    }
    return tabs.isEmpty ? null : tabs.first;
  }

  void _selectList(LibraryMediaKind kind, _LibraryListTab tab) {
    if (_selectedListKey == tab.key) return;
    setState(() => _selectedListKey = tab.key);
    final category = tab.category;
    if (category != null) {
      unawaited(ref.read(libraryProvider.notifier).select(kind, category));
    }
  }

  Widget _listBody(
    LibraryMediaKind kind,
    _LibraryListTab tab, {
    required bool isActive,
  }) {
    if (tab.key == LibraryShelfPrefs.recentKey) {
      return RecentWatchedBody(
        key: ValueKey<String>(
          kind == LibraryMediaKind.manga
              ? 'library-manga-recent'
              : 'library-recent',
        ),
        mediaKind: kind,
        historySync: _historySync,
        sort: _prefs.sort,
        isActive: isActive,
      );
    }
    final category = tab.category!;
    final items = _list(
      kind,
      category,
      usePublishedRows: true,
      active: isActive,
    );
    final notifier = ref.read(libraryProvider.notifier);
    final page = notifier.pageInfo(
      kind,
      category,
      loadedLocalCount: items.length,
    );
    if (isActive && items.isEmpty && page.loadFailed) {
      return LibraryShelfNetworkError(mediaKind: kind, category: category);
    }
    if (items.isEmpty && !page.hasMore && !page.loading) {
      return LibraryEmptyState(mediaKind: kind, isActive: isActive);
    }
    final published = notifier.runtimeType == Library
        ? ref.read(libraryProvider)
        : null;
    final snapshot = published is LibrarySuccess &&
            published.mediaKind == kind &&
            published.category == category &&
            !page.hasMore &&
            !page.loading &&
            !page.loadFailed
        ? published
        : null;
    return _PhoneShelfGridProjection(
      key: ValueKey((kind, category)),
      snapshot: snapshot,
      grid: LibraryItemsGrid(
        key: ValueKey<String>(
          'library-grid-${kind.storageKey}-${category.storageKey}',
        ),
        items: items,
        heroPrefix: 'lib_${kind.storageKey}_${category.storageKey}',
        selectionTarget: (kind, category),
        selectionActive: isActive,
        totalCount: page.total,
        hasMore: page.hasMore,
        loadingMore: page.loading,
        loadFailed: page.loadFailed,
        // A proven complete page has no paging action. For every other
        // state keep the existing callback, including load/retry edges.
        onLoadMore: isActive && snapshot == null
            ? () => ref.read(libraryProvider.notifier).loadNextPage(
                mediaKind: kind,
                category: category,
              )
            : null,
      ),
    );
  }

  void _selectSection(LibraryPhoneSection section) {
    if (_section == section) return;
    final kind = _sectionKind(section);
    _cancelPendingSearch();
    _canClear.value = false;
    setState(() {
      _section = section;
      _updateQuery('');
      _search.clear();
      _selectedListKey = kind == null
          ? 'characters'
          : ref.read(libraryProvider).category.storageKey;
    });
    _syncHistoryIfNeeded();
    if (kind != null) {
      unawaited(ref.read(libraryProvider.notifier).selectMediaKind(kind));
    }
  }

  Widget _buildFilteredEmpty(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.filter_list_off,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            size: 40,
          ),
          const SizedBox(height: 12),
          Text(
            _t(
              context,
              'No lists are visible with these filters',
              'لا توجد قوائم ظاهرة مع التصفية الحالية',
            ),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () => _openFilterSheet(context),
            icon: const Icon(Icons.tune_rounded),
            label: Text(_t(context, 'Edit filters', 'تعديل التصفية')),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final library = ref.watch(libraryProvider);
    final showCustomLists = ref.watch(nativeCustomListsAvailableProvider);
    final witanimeActive =
        ref.watch(activeProviderProvider) is WitanimeProvider;
    final dataRevision = ref.watch(accountDataRevisionProvider);
    final query = _parsedQuery;
    final searching = !query.isEmpty;
    final kindForSection = _sectionKind(_section);
    final showsRecent = kindForSection != null && _prefs.showsRecent();
    // A hidden Recent tab contributes neither a badge nor searchable rows.
    // Drop both history subscriptions until the user enables it again.
    final recentCount = showsRecent
        ? ref.watch(
            kindForSection == LibraryMediaKind.manga
                ? _mangaHistoryCount
                : _animeHistoryCount,
          )
        : 0;
    final history = showsRecent && searching
        ? ref.watch(watchHistoryProvider)
        : const <HistoryItem>[];
    final colors = Theme.of(context).colorScheme;

    // Each published Library state has its own identity. Reuse it as
    // the shelf token instead of rescanning every URL on a local rebuild.
    final notifier = ref.read(libraryProvider.notifier);
    final listsFor = (
      library,
      witanimeActive,
      dataRevision,
      notifier.countRevision,
      notifier.pageRevision,
    );
    final dataChanged = listsFor != _listsFor;
    if (dataChanged) _tabCounts.clear();
    // Sort affects row order, not membership or the stored badge counts.
    if (dataChanged || _prefs.sort != _listsSort) {
      final previous = _nativeNameSortSource;
      // Preserve only the existing current name sort of the same immutable
      // native rows. Counts, spinner/error, image widgets and all other
      // shelf/search projections still follow their original rebuild path.
      if (previous != null &&
          library is LibrarySuccess &&
          identical(previous.items, library.items) &&
          previous == _nativeSortSource(notifier, library)) {
        final key = (library.mediaKind, library.category);
        final ordered = _lists[key];
        _lists.clear();
        if (ordered != null) _lists[key] = ordered;
      } else {
        _lists.clear();
        _nativeNameSortSource = null;
      }
      _forgetSearchResults();
      _listsFor = listsFor;
      _listsSort = _prefs.sort;
    }

    final kind = _sectionKind(_section);
    if (!searching || kind == null) _forgetSearchResults();
    final witanimeAnime = witanimeActive && kind == LibraryMediaKind.anime;
    final tabs = _section == LibraryPhoneSection.characters
        ? <_LibraryListTab>[
            (
              key: 'characters',
              label: libraryCharactersLabel(context),
              count: null,
              category: null,
            ),
          ]
        : _listTabs(
            kind!,
            witanimeAnime: witanimeAnime,
            recentCount: recentCount,
          );
    final selected = _effectiveTab(tabs);
    final selectedIndex = selected == null
        ? 0
        : tabs.indexWhere((tab) => tab.key == selected.key);
    final controllerKey = ValueKey<String>(
      'library-tabs-${_section.name}-'
      '${tabs.map((tab) => tab.key).join('-')}',
    );

    final content = PageStorage(
      bucket: _scrollBucket,
      child: DefaultTabController(
        key: controllerKey,
        length: tabs.isEmpty ? 1 : tabs.length,
        initialIndex: selectedIndex < 0 ? 0 : selectedIndex,
        child: Builder(
          builder: (tabContext) {
            final controller = DefaultTabController.of(tabContext);

            Widget body;
            if (_section == LibraryPhoneSection.characters) {
              body = const CharactersScreen(
                key: ValueKey<String>('library-characters'),
                favoritesOnly: true,
                embedded: true,
              );
            } else if (searching) {
              final shown = _searchItems(
                kind!,
                history,
                witanimeAnime: witanimeAnime,
                query: query,
              );
              final partial = _searchHasUnloadedItems(
                kind,
                witanimeAnime: witanimeAnime,
              );
              final truncated = _searchResults?.truncated == true;
              // If the filters left no searchable shelf, changing the text
              // can't recover the results. Reopen the filters without losing
              // the query; actual matches and partial-search notices win.
              body = shown.isEmpty && tabs.isEmpty && !partial
                  ? _buildFilteredEmpty(tabContext)
                  : shown.isEmpty
                  ? _LibrarySearchEmpty(
                      // Return to browsing; clearing from the field itself
                      // instead lets the user keep typing.
                      onClear: _leaveSearchForShelf,
                      partial: partial,
                    )
                  : LibraryItemsGrid(
                      key: ValueKey<String>(
                        'library-grid-${kind.storageKey}-search',
                      ),
                      items: shown,
                      heroPrefix: 'lib_search_${kind.storageKey}',
                      // Enlarged notices cannot push the results outside a
                      // short landscape or keyboard viewport when they share
                      // the same scroll as the posters.
                      scrollHeader: partial || truncated
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (partial)
                                  const _LibrarySearchCoverageNotice(),
                                if (truncated)
                                  Padding(
                                    padding: const EdgeInsets.all(8),
                                    child: Text(
                                      _t(
                                        context,
                                        'First 120 matches. Refine your search for more.',
                                        'أول 120 نتيجة. حدّد البحث لرؤية غيرها.',
                                      ),
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                              ],
                            )
                          : null,
                    );
            } else if (tabs.isEmpty) {
              body = _buildFilteredEmpty(tabContext);
            } else {
              body = NotificationListener<ScrollEndNotification>(
                onNotification: (notification) {
                  if (!tabContext.mounted ||
                      notification.depth != 0 ||
                      notification.metrics.axis != Axis.horizontal) {
                    return false;
                  }
                  final index = controller.index;
                  if (index >= 0 && index < tabs.length) {
                    final next = tabs[index];
                    // A swipe to another shelf is the same browsing action
                    // as tapping its tab. A short drag that snaps back must
                    // not clear a draft still waiting for its search timer.
                    if (next.key != _effectiveTab(tabs)?.key &&
                        _PhoneRouteLookup.controlsActive(tabContext)) {
                      _leaveSearchForShelf();
                    }
                    _selectList(kind!, next);
                  }
                  return false;
                },
                child: TabBarView(
                  key: const ValueKey<String>('library-list-pager'),
                  controller: controller,
                  // TabBarView builds adjacent pages lazily. Do not decode
                  // and sort every stored shelf on each swipe/scroll frame.
                  children: [
                    for (final tab in tabs)
                      Builder(
                        builder: (_) => _listBody(
                          kind!,
                          tab,
                          // A warp can mount this older builder after the
                          // tab tap updates the selected shelf. Read the
                          // current key so it does not land as an inactive
                          // grid and need a second build at settle.
                          isActive: tab.key == _effectiveTab(tabs)?.key,
                        ),
                      ),
                  ],
                ),
              );
            }

            final toolbarTheme = AppBarTheme.of(tabContext);
            final filterButton = IconButton(
              key: const ValueKey<String>('library-filter'),
              tooltip: _t(context, 'Filter', 'تصفية'),
              icon: Icon(
                Icons.tune_rounded,
                color: libraryForegroundAccent(colors),
              ),
              onPressed: () => _openFilterSheet(tabContext),
            );
            return Scaffold(
              appBar: AppBar(
                titleSpacing: 12,
                title: kind == null
                    ? Text(_t(context, 'Library', 'المكتبة'))
                    : ValueListenableBuilder<bool>(
                        valueListenable: _canClear,
                        builder: (context, canClear, _) => AppSearchField(
                          fieldKey: const ValueKey<String>('library-search'),
                          controller: _search,
                          focusNode: _searchFocus,
                          hintText: _t(
                            context,
                            'Search your library',
                            'ابحث في مكتبتك',
                          ),
                          onChanged: (value) {
                            _cancelPendingSearch();
                            _canClear.value = value.isNotEmpty;
                            if (value.isEmpty) {
                              if (_query.isNotEmpty) {
                                setState(() => _updateQuery(''));
                              }
                              return;
                            }
                            _typing = Timer(
                              _typingPause,
                              () => _applySearch(value),
                            );
                          },
                          onSubmitted: (value) {
                            _cancelPendingSearch();
                            _applySearch(value);
                          },
                          suffixIcon: canClear
                              ? IconButton(
                                  tooltip: _t(context, 'Clear', 'مسح'),
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    size: 18,
                                  ),
                                  onPressed: _clearSearch,
                                )
                              : null,
                        ),
                      ),
                // Move the existing action width from the menu side to
                // the filter side without taking any width from the search.
                leadingWidth: showCustomLists
                    ? kToolbarHeight + kMinInteractiveDimension
                    : null,
                leading: showCustomLists
                    ? Row(
                        children: [
                          SizedBox(
                            width: kToolbarHeight,
                            child: Center(child: filterButton),
                          ),
                          Expanded(
                            child: IconButton(
                              key: const ValueKey<String>('open-custom-lists'),
                              // Keep the tint of a trailing action after moving
                              // the button into the AppBar's leading group.
                              color: toolbarTheme.actionsIconTheme?.color ??
                                  toolbarTheme.iconTheme?.color ??
                                  toolbarTheme.foregroundColor ??
                                  colors.onSurfaceVariant,
                              tooltip: appText(
                                context,
                                english: 'My lists',
                                arabic: 'قوائمي',
                              ),
                              icon: const Icon(
                                Icons.collections_bookmark_outlined,
                              ),
                              onPressed: () {
                                if (_PhoneRouteLookup.controlsActive(
                                  tabContext,
                                )) {
                                  unawaited(openCustomLibraryLists(tabContext));
                                }
                              },
                            ),
                          ),
                        ],
                      )
                    : filterButton,
                actions: const [
                  AppSideMenuButton(
                    padding: EdgeInsetsDirectional.only(start: 2, end: 4),
                  ),
                  SizedBox(width: 4),
                ],
                bottom: tabs.isEmpty
                    ? null
                    : libraryPhoneTabStrip(
                        context,
                        controller: controller,
                        shelves: [
                          for (final tab in tabs)
                            (
                              key: tab.key,
                              label: tab.count == null
                                  ? tab.label
                                  : '${tab.label} ${tab.count}',
                            ),
                        ],
                        onTap: kind == null
                            ? null
                            : (index) {
                                if (!_PhoneRouteLookup.controlsActive(
                                  tabContext,
                                )) {
                                  return;
                                }
                                _leaveSearchForShelf();
                                _selectList(kind, tabs[index]);
                              },
                      ),
              ),
              body: body,
            );
          },
        ),
      ),
    );
    return _PhoneRouteLookup(child: content);
  }

  void _clearSearch() {
    _search.clear();
    _canClear.value = false;
    _cancelPendingSearch();
    if (_query.isNotEmpty) setState(() => _updateQuery(''));
  }

  void _leaveSearchForShelf() {
    // Drop focus without subscribing the whole shelf to future focus moves,
    // such as when a filter sheet receives or returns focus.
    FocusScope.of(context, createDependency: false).unfocus();
    _clearSearch();
  }

  Future<void> _openFilterSheet(BuildContext context) async {
    if (_filterOpen || !_PhoneRouteLookup.controlsActive(context)) return;
    _filterOpen = true;
    // Hide the search keyboard on touch without clearing the route's saved
    // focus when Tab/Enter opened the sheet from an actual control.
    _searchFocus.unfocus();
    var section = _section;
    try {
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (_) => StatefulBuilder(
          builder: (context, setSheetState) {
            _filterRoute = ModalRoute.of<void>(context);
            // The sheet translates as a unit. Retain the controls' paint
            // while letting chips, focus and scroll feedback repaint normally.
            return RepaintBoundary(
              child: SafeArea(
                child: LibraryFilterPanel(
                  prefs: _prefs,
                  kind: _sectionKind(section),
                  phoneSection: section,
                  onPhoneSectionChanged: (value) {
                    if (!mounted) return;
                    setSheetState(() => section = value);
                    _selectSection(value);
                  },
                ),
              ),
            );
          },
        ),
      );
    } finally {
      _filterOpen = false;
      _filterRoute = null;
    }
  }
}

/// TabBarView refreshes both page wrappers when a scroll animation ends.
/// Keep the already-mounted card grid for a settled page only while its
/// authoritative publication and sorted row projection are both identical.
class _PhoneShelfGridProjection extends StatefulWidget {
  const _PhoneShelfGridProjection({
    required super.key,
    required this.snapshot,
    required this.grid,
  });

  final LibrarySuccess? snapshot;
  final LibraryItemsGrid grid;

  @override
  State<_PhoneShelfGridProjection> createState() =>
      _PhoneShelfGridProjectionState();
}

class _PhoneShelfGridProjectionState extends State<_PhoneShelfGridProjection> {
  late LibraryItemsGrid _grid = widget.grid;

  @override
  void didUpdateWidget(covariant _PhoneShelfGridProjection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.grid;
    if (widget.snapshot == null ||
        !identical(widget.snapshot, oldWidget.snapshot) ||
        !identical(next.items, _grid.items) ||
        next.selectionActive != _grid.selectionActive ||
        next.totalCount != _grid.totalCount) {
      _grid = next;
    }
  }

  @override
  Widget build(BuildContext context) => _grid;
}

class _LibrarySearchEmpty extends StatelessWidget {
  const _LibrarySearchEmpty({required this.onClear, required this.partial});

  final VoidCallback onClear;
  final bool partial;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              partial
                  ? _t(
                      context,
                      'No matches in loaded titles',
                      'لا توجد نتائج في العناصر المحمّلة',
                    )
                  : _t(context, 'No results', 'لا توجد نتائج'),
              key: const ValueKey<String>('library-search-empty'),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge,
            ),
          ),
          if (partial) const _LibrarySearchCoverageNotice(),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: onClear,
            child: Text(
              _t(context, 'Clear search', 'مسح البحث'),
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    ),
  );
}

class _LibrarySearchCoverageNotice extends StatelessWidget {
  const _LibrarySearchCoverageNotice();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
    child: Text(
      _t(
        context,
        'Open a list to load more titles.',
        'افتح إحدى القوائم لتحميل المزيد من العناوين.',
      ),
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.bodySmall,
    ),
  );
}

/// The library filter. On phone it also chooses Anime, Manga, or favorite
/// Characters. Desktop passes only [kind] and keeps its existing navigation.
class LibraryFilterPanel extends ConsumerWidget {
  const LibraryFilterPanel({
    super.key,
    required this.prefs,
    this.kind,
    this.phoneSection,
    this.onPhoneSectionChanged,
  }) : assert(kind != null || phoneSection != null);

  final LibraryShelfPrefs prefs;
  final LibraryMediaKind? kind;
  final LibraryPhoneSection? phoneSection;
  final ValueChanged<LibraryPhoneSection>? onPhoneSectionChanged;

  void _keepKeyboardControlVisible(BuildContext panel) {
    final manager = FocusManager.instance;
    final focused = manager.primaryFocus;
    if (focused == null ||
        manager.highlightMode != FocusHighlightMode.traditional) {
      return;
    }

    // The pinned status can shrink the controls after Tab has already
    // scrolled to the chosen chip. Reveal it without moving keyboard focus.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!panel.mounted ||
          !libraryControlsActive(panel) ||
          !identical(manager.primaryFocus, focused) ||
          manager.highlightMode != FocusHighlightMode.traditional) {
        return;
      }
      final target = focused.context;
      if (target == null ||
          !target.mounted ||
          !identical(
            target.findAncestorWidgetOfExactType<LibraryFilterPanel>(),
            panel.widget,
          )) {
        return;
      }
      unawaited(
        Scrollable.ensureVisible(
          target,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext panelContext, WidgetRef ref) {
    final witanimeActive =
        ref.watch(activeProviderProvider) is WitanimeProvider;
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) {
        final theme = Theme.of(context);
        final activeKind = phoneSection == LibraryPhoneSection.characters
            ? null
            : phoneSection == LibraryPhoneSection.manga
            ? LibraryMediaKind.manga
            : phoneSection == LibraryPhoneSection.anime
            ? LibraryMediaKind.anime
            : kind;

        final accent = libraryForegroundAccent(theme.colorScheme);
        bool canEdit() => libraryControlsActive(context);

        Widget heading(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
          child: Semantics(
            header: true,
            child: Text(
              text,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        );
        Widget wrap(List<Widget> chips) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Wrap(spacing: 8, runSpacing: 8, children: chips),
        );
        Widget choice<T>(
          T value,
          T current,
          String label,
          ValueChanged<T> on, {
          Key? key,
        }) => ChoiceChip(
          key: key,
          label: Text(label),
          selected: value == current,
          showCheckmark: false,
          onSelected: (selected) {
            if (selected && canEdit()) on(value);
          },
        );

        final controls = SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 12),
          child: MetaData(
            key: const ValueKey<String>('library-filter-sheet'),
            behavior: HitTestBehavior.translucent,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
              if (phoneSection != null) ...[
                heading(_t(context, 'Library section', 'القسم')),
                wrap([
                  for (final section in LibraryPhoneSection.values)
                    choice<LibraryPhoneSection>(
                      section,
                      phoneSection!,
                      _sectionLabel(context, section),
                      onPhoneSectionChanged ?? (_) {},
                      key: ValueKey<String>('library-section-${section.name}'),
                    ),
                ]),
              ],
              heading(_t(context, 'Lists shown', 'القوائم الظاهرة')),
              if (phoneSection == LibraryPhoneSection.characters)
                wrap([
                  FilterChip(
                    key: const ValueKey<String>('library-filter-characters'),
                    label: Text(libraryCharactersLabel(context)),
                    selected: true,
                    showCheckmark: false,
                    onSelected: null,
                  ),
                ])
              else if (activeKind != null)
                wrap([
                  if (libraryKindHasRecent(activeKind))
                    FilterChip(
                      key: const ValueKey<String>('library-filter-recent'),
                      label: Text(libraryRecentLabel(context, activeKind)),
                      selected: prefs.showsRecent(),
                      showCheckmark: true,
                      onSelected: (on) {
                        if (canEdit()) {
                          prefs.setShown(LibraryShelfPrefs.recentKey, on);
                        }
                      },
                    ),
                  for (final category in LibraryCategory.valuesForCatalog(
                    witanimeAnime:
                        witanimeActive && activeKind == LibraryMediaKind.anime,
                  ))
                    FilterChip(
                      key: ValueKey<String>(
                        'library-filter-${category.storageKey}',
                      ),
                      label: Text(
                        libraryCategoryLabel(context, category, activeKind),
                      ),
                      selected: prefs.shows(category),
                      showCheckmark: true,
                      onSelected: (on) {
                        if (canEdit()) prefs.setShown(category.storageKey, on);
                      },
                    ),
                ]),
              if (activeKind != null) ...[
                heading(_t(context, 'Sort', 'الترتيب')),
                wrap([
                  for (final (value, label) in <(LibrarySort, String)>[
                    (
                      LibrarySort.added,
                      _t(context, 'Latest added', 'آخر إضافة'),
                    ),
                    (LibrarySort.name, _t(context, 'Name', 'الاسم')),
                    (LibrarySort.year, _t(context, 'Year', 'السنة')),
                  ])
                    choice<LibrarySort>(
                      value,
                      prefs.sort,
                      label,
                      (v) => prefs.sort = v,
                    ),
                ]),
              ],
              if (activeKind != null) ...[
                const SizedBox(height: 6),
                SwitchListTile(
                  key: const ValueKey<String>('library-filter-hide-empty'),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                  title: Text(
                    _t(context, 'Hide empty lists', 'إخفاء القوائم الفارغة'),
                  ),
                  value: prefs.hideEmpty,
                  onChanged: (on) {
                    if (canEdit()) prefs.hideEmpty = on;
                  },
                ),
              ],
            ],
          ),
          ),
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: theme.brightness == Brightness.light
                  ? ChipTheme(
                      data: theme.chipTheme.copyWith(
                        secondaryLabelStyle:
                            (theme.chipTheme.secondaryLabelStyle ??
                                    const TextStyle())
                                .copyWith(color: accent),
                        checkmarkColor: accent,
                      ),
                      child: controls,
                    )
                  : controls,
            ),
            ValueListenableBuilder<LibraryFilterStatus>(
              valueListenable: prefs.status,
              builder: (context, state, _) {
                if (state == LibraryFilterStatus.idle) {
                  return const SizedBox.shrink();
                }
                _keepKeyboardControlVisible(panelContext);
                final failed = state == LibraryFilterStatus.failed;
                final tint = failed ? theme.colorScheme.error : accent;
                return Semantics(
                  liveRegion: true,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height * .27,
                    ),
                    child: SingleChildScrollView(
                      primary: false,
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                      child: Row(
                        children: [
                          Icon(
                            failed
                                ? Icons.error_outline_rounded
                                : Icons.save_outlined,
                            color: tint,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              failed
                                  ? _t(
                                      context,
                                      'Could not save the filter. Select it again.',
                                      'تعذّر حفظ التصفية. اخترها مجددًا.',
                                    )
                                  : _t(
                                      context,
                                      'Saving filter…',
                                      'جارٍ حفظ التصفية…',
                                    ),
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: tint,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        );
      },
    );
  }
}
