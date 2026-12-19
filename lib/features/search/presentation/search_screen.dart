import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_section_header.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:animewitcher/shared/widgets/app_search_field.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';

import '../../../core/account/animewitcher_character_models.dart';
import '../../../core/utils/layout_constants.dart';
import '../../../core/providers/device_info_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/utils/responsive_breakpoints.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../home/presentation/widgets/provider_search_filter_dialog.dart';
import '../../characters/presentation/character_card.dart';
import '../../characters/presentation/character_details_screen.dart';
import 'search_domain.dart';
import 'search_provider.dart';
import 'search_query_keyboard.dart';
import 'search_text_direction.dart';
import '../../../l10n/generated/app_localizations.dart';
import 'widgets/search_action_buttons.dart';
import 'widgets/search_glass_surface.dart';
import 'widgets/search_result_section.dart';
import 'widgets/search_header_bar.dart';
import 'widgets/search_sort_dialog.dart';
import '../../../shared/widgets/card_flight.dart';
import '../../../shared/widgets/catalog_direction.dart';
import '../../../shared/widgets/loading_indicator.dart';
import '../../../shared/widgets/anime_catalog_shimmer.dart';
import '../../../shared/widgets/app_page_header.dart';
import '../../../shared/widgets/multimedia_card.dart';
import '../../../shared/widgets/apple_liquid_glass.dart';
import '../../../shared/widgets/recoverable_network_state.dart';
import '../../../shared/widgets/glass_dialog.dart';

import 'package:animewitcher/core/utils/localized_text.dart';

import 'search_filter_display_label.dart';

import '../data/recent_searches.dart';
import 'widgets/search_start_page.dart';
import 'widgets/search_instant_results.dart';
import 'widgets/phone_suggestion_box.dart';
import '../../../core/domain/entity/multimedia_item.dart';

// Selection order is visible in the chips and in the provider payload.
bool _sameOrderedFilters(ProviderSearchFilters a, ProviderSearchFilters b) {
  bool sameValues(Set<String> first, Set<String> second) {
    if (identical(first, second)) return true;
    if (first.length != second.length) return false;
    final next = second.iterator;
    for (final value in first) {
      if (!next.moveNext() || next.current != value) return false;
    }
    return true;
  }

  return a.sort == b.sort &&
      sameValues(a.statuses, b.statuses) &&
      sameValues(a.types, b.types) &&
      sameValues(a.ageRatings, b.ageRatings) &&
      sameValues(a.countries, b.countries) &&
      sameValues(a.years, b.years) &&
      sameValues(a.seasons, b.seasons) &&
      sameValues(a.genres, b.genres) &&
      sameValues(a.tags, b.tags) &&
      sameValues(a.studios, b.studios) &&
      sameValues(a.sources, b.sources) &&
      sameValues(a.versions, b.versions);
}

class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final FocusNode _clearButtonFocusNode = FocusNode();
  final FocusNode _firstSuggestionFocusNode = FocusNode();
  final FocusNode _firstResultFocusNode = FocusNode();
  final _recentHistory = GlobalKey<SearchStartPageState>();
  final _resultsUnderHeader = ValueNotifier(false);
  late final _resultsScrollController = ScrollController(
    onAttach: _updateResultsUnderHeader,
    onDetach: (_) => _resultsUnderHeader.value = false,
  );
  ProviderSubscription<int>? _clearRequestSub;
  ProviderSubscription<int>? _focusRequestSub;
  final _filterLoading = ValueNotifier<bool>(false);
  final _fieldText = ValueNotifier<String>('');

  @override
  void initState() {
    super.initState();
    // Restore any previously committed query into the text field.
    _controller.text = ref.read(searchQueryProvider);
    _fieldText.value = _controller.text;
    _clearRequestSub = ref.listenManual<int>(searchClearRequestProvider, (
      previous,
      next,
    ) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _controller.clear();
      });
    });
    _focusRequestSub = ref.listenManual<int>(searchFocusRequestProvider, (
      previous,
      next,
    ) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _requestSearchFocus();
        final textLength = _controller.text.length;
        _controller.selection = TextSelection.collapsed(offset: textLength);
      });
    });
    _controller.addListener(_onTextChanged);
    _resultsScrollController.addListener(_onResultsScroll);
    _focusNode.onKeyEvent = (_, event) => handleSearchQueryKey(
      event,
      value: _controller.value,
      fallbackDirection: Directionality.of(context),
      clearButton: _clearButtonFocusNode,
      onEscape: () {
        // Cancel edits before closing a committed search. Escape with no
        // outstanding draft retains the established clear-and-refocus action.
        if (_hasUncommittedDraft(_controller.text)) {
          _dismissDraftSuggestions();
        } else {
          _closeResultsPanel();
        }
      },
      focusResults: _requestFirstResultFocus,
    );

    _clearButtonFocusNode.onKeyEvent = (node, event) {
      if (event is KeyDownEvent) {
        if (event.logicalKey == _queryStartArrow) {
          _requestSearchFocus();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
            _requestFirstResultFocus()) {
          return KeyEventResult.handled;
        }
      }
      return KeyEventResult.ignored;
    };

    KeyEventResult moveUpToSearch(FocusNode _, KeyEvent event) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.arrowUp) {
        _requestSearchFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    _firstResultFocusNode.onKeyEvent = moveUpToSearch;
    _firstSuggestionFocusNode.onKeyEvent = moveUpToSearch;
  }

  bool get _rtlQuery =>
      searchTextDirection(
        _controller.text,
        fallback: Directionality.of(context),
      ) ==
      TextDirection.rtl;

  LogicalKeyboardKey get _queryStartArrow =>
      _rtlQuery ? LogicalKeyboardKey.arrowRight : LogicalKeyboardKey.arrowLeft;

  void _onTextChanged() {
    final text = _controller.text;
    // The field already owns cursor, selection and IME composition updates.
    // Search results and their overlay only depend on the text.
    if (!mounted || text == _fieldText.value) return;
    _fieldText.value = text;
  }

  bool _requestFirstResultFocus() {
    // Don't swallow arrow input for a hidden or not-yet-mounted row.
    final suggestion = _firstSuggestionFocusNode;
    if (suggestion.context != null && suggestion.canRequestFocus) {
      suggestion.requestFocus();
      return true;
    }
    // A desktop suggestions panel dims and blocks the underlying cards.
    // While its rows are pending, keep the focus out of that backdrop.
    if (!_isPhone(context)) {
      final draft = ref.read(searchSuggestionControllerProvider).query.trim();
      if (draft.length >= 2 && draft != ref.read(searchQueryProvider).trim()) {
        return false;
      }
    }
    if (_controller.text.trim().isEmpty &&
        (_recentHistory.currentState?.focusFirstChip() ?? false)) {
      return true;
    }
    final result = _firstResultFocusNode;
    if (result.context == null || !result.canRequestFocus) return false;
    result.requestFocus();
    return true;
  }

  void _requestSearchFocus() {
    _focusNode.requestFocus();
  }

  void _updateResultsUnderHeader(ScrollPosition position) {
    // All result slivers start with an empty header inset. A restored offset
    // can already be nonzero on attach, before the first scroll notification.
    _resultsUnderHeader.value = !position.hasPixels || position.pixels > 0;
  }

  void _onResultsScroll() {
    if (!_resultsScrollController.hasClients) return;
    final position = _resultsScrollController.position;
    _updateResultsUnderHeader(position);
    if (position.extentAfter < 600) {
      ref.read(searchPagedResultsProvider.notifier).loadMore();
    }
  }

  @override
  void dispose() {
    _clearRequestSub?.close();
    _focusRequestSub?.close();
    _controller.removeListener(_onTextChanged);
    _resultsScrollController.removeListener(_onResultsScroll);
    _resultsScrollController.dispose();
    _resultsUnderHeader.dispose();
    _controller.dispose();
    _fieldText.dispose();
    _filterLoading.dispose();
    _focusNode.dispose();
    _clearButtonFocusNode.dispose();
    _firstSuggestionFocusNode.dispose();
    _firstResultFocusNode.dispose();
    super.dispose();
  }

  Future<void> _showSearchFilters() async {
    if (_filterLoading.value) return;
    final providers = ref
        .read(extensionManagerProvider.notifier)
        .getAllProviders();
    if (providers.isEmpty) return;

    _filterLoading.value = true;
    ProviderSearchFilters? selected;
    SearchDomain? pickedDomain;
    final animeProvider = ref.read(activeProviderProvider);
    final initialDomain = ref.read(searchDomainProvider);
    // CardFlight still draws Search during a root push. Sample router ownership
    // without subscribing the Search header or results to route changes.
    final router = GoRouter.maybeOf(context);
    ValueKey<String>? topPageKey() =>
        router?.routerDelegate.currentConfiguration.lastOrNull?.pageKey;
    final originPage = topPageKey();
    final originUri = router?.routeInformationProvider.value.uri;
    try {
      // All, anime, animation, manga and characters are the sheet's main
      // categories; only the ones that can be filtered bring their tabs.
      Future<ProviderSearchFilterOptions> optionsFor(SearchDomain domain) =>
          searchFilterOptionsFor(
            domain,
            animeProvider,
            searchCatalogProvider(domain, providers),
          );

      bool staleSource() =>
          !TickerMode.getValuesNotifier(context).value.enabled ||
          topPageKey() != originPage ||
          router?.routeInformationProvider.value.uri != originUri ||
          ref.read(searchDomainProvider) != initialDomain ||
          searchFilterRequestIsStale(
            initialDomain,
            animeProvider?.packageName,
            ref.read(activeProviderProvider)?.packageName,
          );
      late final ProviderSearchFilterOptions options;
      try {
        options = await optionsFor(initialDomain);
      } catch (_) {
        // The first request precedes the dialog. Keep the existing results and
        // offer the same recovery as a failed category switch inside the sheet.
        if (!mounted || staleSource()) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              appText(
                context,
                english: 'Could not load filters',
                arabic: 'تعذر تحميل الفلاتر',
              ),
            ),
            action: SnackBarAction(
              label: AppLocalizations.of(context)!.retry,
              onPressed: () {
                if (mounted) unawaited(_showSearchFilters());
              },
            ),
          ),
        );
        return;
      }
      if (!mounted || staleSource()) return;

      // Use the exact same filter surface as the Home page so both entry
      // points have identical tabs, spacing, selection behavior, and glass.
      // A phone's filters rise from the bottom over the whole screen.
      final sheet = _isPhone(context);
      Widget filters(BuildContext dialogContext) => ProviderSearchFilterDialog(
        asSheet: sheet,
        options: options,
        initialValue: ref.read(searchProviderFiltersProvider),
        categories: [
          for (final value in SearchDomain.values)
            ProviderSearchFilterCategory(
              value: value.name,
              label: searchDomainLabel(dialogContext, value),
              icon: searchDomainIcon(value),
              noFiltersNote: switch (value) {
                SearchDomain.all => appText(
                  dialogContext,
                  english: 'Choose Anime, Animation, or Manga to use filters.',
                  arabic: 'اختر أنمي أو انميشن أو مانجا لاستخدام الفلاتر.',
                ),
                SearchDomain.characters => appText(
                  dialogContext,
                  english: 'Search for characters by name.',
                  arabic: 'ابحث عن الشخصية بالاسم.',
                ),
                _ => null,
              },
            ),
        ],
        category: initialDomain.name,
        optionsFor: (name) => optionsFor(SearchDomain.values.byName(name)),
        onCategoryApplied: (name) =>
            pickedDomain = SearchDomain.values.byName(name),
      );
      selected = sheet
          ? await showProviderSearchFilterSheet(
              context: context,
              builder: filters,
            )
          : await showGlassDialog<ProviderSearchFilters>(
              context: context,
              builder: filters,
            );
    } finally {
      if (mounted) _filterLoading.value = false;
    }

    final appliedDomain = pickedDomain ?? initialDomain;
    if (!mounted ||
        selected == null ||
        searchFilterRequestIsStale(
          appliedDomain,
          animeProvider?.packageName,
          ref.read(activeProviderProvider)?.packageName,
        )) {
      return;
    }
    if (appliedDomain == initialDomain &&
        appliedDomain == ref.read(searchDomainProvider) &&
        appliedDomain.capabilities.showFilter &&
        _canReuseFilterResults(selected)) {
      return;
    }
    if (pickedDomain != null) _selectSearchDomain(pickedDomain!);
    _resetResultsScrollPosition();
    ref.read(searchProviderFiltersProvider.notifier).set(selected);
  }

  bool _canReuseFilterResults(ProviderSearchFilters selected) {
    final committedQuery = ref.read(searchQueryProvider).trim();
    if (_controller.text.trim() != committedQuery) return false;
    final suggestion = ref.read(searchSuggestionControllerProvider);
    final suggestionQuery = suggestion.query.trim();
    if (suggestion.isLoading ||
        (suggestionQuery.length >= 2 && suggestionQuery != committedQuery)) {
      return false;
    }
    return ref
            .read(searchPagedResultsProvider.notifier)
            .canKeepCommittedResultsOnFilterApply &&
        _sameOrderedFilters(ref.read(searchProviderFiltersProvider), selected);
  }

  void _removeSearchFilter(String group, String value) {
    final current = ref.read(searchProviderFiltersProvider);
    final updated = switch (group) {
      'statuses' => current.copyWith(
        statuses: {...current.statuses}..remove(value),
      ),
      'types' => current.copyWith(types: {...current.types}..remove(value)),
      'countries' => current.copyWith(
        countries: {...current.countries}..remove(value),
      ),
      'ageRatings' => current.copyWith(
        ageRatings: {...current.ageRatings}..remove(value),
      ),
      'years' => current.copyWith(
        years: {...current.years}..remove(value),
        // The year/season pair is required in the filter sheet as well.
        seasons: current.years.length == 1 && current.years.contains(value)
            ? const <String>{}
            : current.seasons,
      ),
      'seasons' => current.copyWith(
        seasons: {...current.seasons}..remove(value),
      ),
      'genres' => current.copyWith(genres: {...current.genres}..remove(value)),
      'tags' => current.copyWith(tags: {...current.tags}..remove(value)),
      'studios' => current.copyWith(
        studios: {...current.studios}..remove(value),
      ),
      'sources' => current.copyWith(
        sources: {...current.sources}..remove(value),
      ),
      'versions' => current.copyWith(
        versions: {...current.versions}..remove(value),
      ),
      _ => current,
    };

    if (identical(updated, current)) return;
    ref.read(searchProviderFiltersProvider.notifier).set(updated);
  }

  void _clearSearchFilters() {
    if (!mounted) return;
    final query = ref.read(searchQueryProvider).trim();
    if (query.isEmpty ||
        _controller.text.trim() != query ||
        !ref.read(searchDomainProvider).capabilities.showFilter) {
      return;
    }
    final current = ref.read(searchProviderFiltersProvider);
    if (current.isEmpty) return;
    _resetResultsScrollPosition();
    ref
        .read(searchProviderFiltersProvider.notifier)
        .set(ProviderSearchFilters(sort: current.sort));
  }

  void _setSearchSort(String value) {
    final current = ref.read(searchProviderFiltersProvider);
    if (value == current.sort) return;
    _resetResultsScrollPosition();
    ref
        .read(searchProviderFiltersProvider.notifier)
        .set(current.copyWith(sort: value));
  }

  List<AppleNativeMenuItem> _searchSortMenuItems(BuildContext context) {
    return <AppleNativeMenuItem>[
      for (final option in SearchSortOption.values)
        AppleNativeMenuItem(
          value: option.value,
          label: option.label(context),
          systemImage: _searchSortSystemImage(option),
          icon: _searchSortFallbackIcon(option),
        ),
    ];
  }

  String _sortLabel(BuildContext context, String value) =>
      SearchSortOption.fromValue(value).label(context);

  IconData _sortMenuIcon(String value) =>
      _searchSortFallbackIcon(SearchSortOption.fromValue(value));

  String _sortMenuSystemImage(String value) =>
      _searchSortSystemImage(SearchSortOption.fromValue(value));

  String _searchSortSystemImage(SearchSortOption option) {
    return switch (option) {
      SearchSortOption.mostFavorited => 'star.fill',
      SearchSortOption.productionDateAscending => 'arrow.up',
      SearchSortOption.productionDateDescending => 'arrow.down',
      SearchSortOption.nameAscending => 'animewitcher.abc',
      SearchSortOption.nameDescending => 'animewitcher.zyx',
    };
  }

  IconData _searchSortFallbackIcon(SearchSortOption option) {
    return switch (option) {
      SearchSortOption.mostFavorited => Icons.star_rounded,
      SearchSortOption.productionDateAscending => Icons.arrow_upward_rounded,
      SearchSortOption.productionDateDescending => Icons.arrow_downward_rounded,
      SearchSortOption.nameAscending => Icons.abc_rounded,
      SearchSortOption.nameDescending => Icons.sort_by_alpha_rounded,
    };
  }

  void _selectSearchDomain(SearchDomain domain, {bool fromAllPreview = false}) {
    if (ref.read(searchDomainProvider) == domain) return;
    _resetResultsScrollPosition();
    if (fromAllPreview && domain == SearchDomain.anime) {
      ref.read(searchPagedResultsProvider.notifier).openAnimeFromAll();
    } else {
      ref.read(searchDomainProvider.notifier).set(domain);
    }
  }

  void _resetResultsScrollPosition() {
    if (_resultsScrollController.hasClients) {
      _resultsScrollController.jumpTo(0);
    }
  }

  bool _hasUncommittedDraft(String text) {
    final draft = text.trim();
    return draft.isNotEmpty && draft != ref.read(searchQueryProvider).trim();
  }

  /// Discard only the temporary preview. An existing committed catalogue
  /// retains its query, page cursor and card widgets.
  void _dismissDraftSuggestions({bool keepFocus = true}) {
    final committed = ref.read(searchQueryProvider);
    _controller.value = TextEditingValue(
      text: committed,
      selection: TextSelection.collapsed(offset: committed.length),
    );
    ref.read(searchSuggestionControllerProvider.notifier).clear();
    if (keepFocus) {
      _focusNode.requestFocus();
    } else {
      _focusNode.unfocus();
    }
  }

  /// Closes the committed results: the typed text goes, the page returns.
  void _closeResultsPanel() {
    _controller.clear();
    ref.read(searchSuggestionControllerProvider.notifier).clear();
    ref.read(searchQueryProvider.notifier).set('');
    _focusNode.requestFocus();
  }

  void _stepBackSearchPage() {
    if (_hasUncommittedDraft(_controller.text)) {
      _dismissDraftSuggestions(keepFocus: false);
    } else {
      _backToSearchPage();
    }
  }

  /// From a search's results back to the search page, keyboard down.
  void _backToSearchPage() {
    _controller.clear();
    ref.read(searchSuggestionControllerProvider.notifier).clear();
    ref.read(searchQueryProvider.notifier).set('');
    _focusNode.unfocus();
  }

  void _submitSearch(String val) {
    final trimmed = val.trim();
    _resetResultsScrollPosition();
    _controller.value = TextEditingValue(
      text: trimmed,
      selection: TextSelection.collapsed(offset: trimmed.length),
    );
    ref.read(searchSuggestionControllerProvider.notifier).clear();
    ref.read(searchQueryProvider.notifier).set(trimmed);
    // Recorded on submit rather than as you type: a half-typed title is not
    // a search anyone wants offered back to them.
    ref.read(recentSearchesProvider.notifier).record(trimmed);
    // Keep the field focused after Search/Enter. The app-wide scroll behavior
    // dismisses the keyboard only when the user starts dragging a scroll view.
  }

  Future<void> _retrySearch() async {
    _resetResultsScrollPosition();
    await ref.read(searchPagedResultsProvider.notifier).retry();
  }

  @override
  Widget build(BuildContext context) {
    final reportsTv = ref.watch(
      deviceProfileProvider.select((state) => state.asData?.value.isTv == true),
    );
    final isTv = reportsTv || context.isTv;
    final isWidescreen = isTv || context.isTabletOrLarger;

    final theme = Theme.of(context);
    final fieldExtent = AppSearchField.accessibleExtentOf(context);
    final domain = ref.watch(searchDomainProvider);
    final domainCapabilities = domain.capabilities;

    if (isWidescreen) {
      final headerExtent = SearchHeaderBar.extentForField(fieldExtent);
      return Scaffold(
        backgroundColor: theme.scaffoldBackgroundColor,
        body: Stack(
          children: [
            // The results run to the top of the window and scroll under the
            // controls, so the strip the controls sit on shows the artwork
            // moving behind them rather than a band of background colour.
            Positioned.fill(
              child: _searchBody(
                withFilterChips: true,
                topInset: headerExtent + 16,
              ),
            ),

            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SizedBox(
                height: headerExtent + MediaQuery.paddingOf(context).top,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    const AppProgressiveHeaderBackdrop(),
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: SearchHeaderBar(
                        textController: _controller,
                        displayText: _fieldText,
                        searchFocusNode: _focusNode,
                        clearButtonFocusNode: _clearButtonFocusNode,
                        isCompact: false,
                        onShowFilters: _showSearchFilters,
                        onSortSelected: _setSearchSort,
                        sortValue: ref
                            .watch(searchProviderFiltersProvider)
                            .sort,
                        sortItems: _searchSortMenuItems(context),
                        sortIcon: _sortMenuIcon(
                          ref.watch(searchProviderFiltersProvider).sort,
                        ),
                        sortSystemImage: _sortMenuSystemImage(
                          ref.watch(searchProviderFiltersProvider).sort,
                        ),
                        sortTooltip:
                            '${appText(context, english: 'Sort by', arabic: 'الترتيب حسب')}: '
                            '${_sortLabel(context, ref.watch(searchProviderFiltersProvider).sort)}',
                        activeFilterCount: domainCapabilities.showFilter
                            ? ref.watch(searchProviderFiltersProvider).count
                            : 0,
                        filterLoading: _filterLoading,
                        showSort: domainCapabilities.showSort,
                        // Always there: the filter sheet is also where the category is
                        // picked, anime or manga, so every category needs a way in.
                        showFilter: true,
                        onSubmitted: _submitSearch,
                        onChanged: (val) {
                          ref
                              .read(searchSuggestionControllerProvider.notifier)
                              .onQueryChanged(val);
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              top: MediaQuery.viewPaddingOf(context).top + 8,
              left: 12,
              child: const AppSideMenuButton(),
            ),
          ],
        ),
      );
    }

    // Mobile layout: existing AppBar
    return _buildMobileLayout(context, fieldExtent);
  }

  Widget _buildMobileSearchActionGroup(
    BuildContext context,
    WidgetRef actionRef,
  ) {
    final capabilities = actionRef.watch(searchDomainProvider).capabilities;
    final settings = actionRef.watch(
      searchProviderFiltersProvider.select(
        (filters) => (
          sort: filters.sort,
          count: capabilities.showFilter ? filters.count : 0,
        ),
      ),
    );

    return SearchActionButtons(
      isolateSortInk: true,
      showSort: capabilities.showSort,
      // The sheet also picks the category, so it is always there.
      showFilter: true,
      filterCount: settings.count,
      filterLoading: _filterLoading,
      sortValue: settings.sort,
      sortItems: _searchSortMenuItems(context),
      onSortSelected: _setSearchSort,
      sortIcon: _sortMenuIcon(settings.sort),
      sortSystemImage: _sortMenuSystemImage(settings.sort),
      sortTooltip:
          '${appText(context, english: 'Sort by', arabic: 'الترتيب حسب')}: ${_sortLabel(context, settings.sort)}',
      filterTooltip: appText(context, english: 'Filters', arabic: 'الفلاتر'),
      // Match the library filter's theme accent.
      tintColor: Theme.of(context).colorScheme.primary,
      height: SearchGlassSurface.height,
      onFilterPressed: _showSearchFilters,
    );
  }

  Widget _buildMobileSearchField(
    BuildContext context,
    WidgetRef fieldRef,
    TextDirection fieldDirection,
    double fieldExtent,
  ) {
    final theme = Theme.of(context);
    final searchPlaceholder = searchDomainHint(
      context,
      fieldRef.watch(searchDomainProvider),
    );
    // Only whether a search is running: watching the whole results state
    // rebuilt the field with every page of results that came in.
    final searching = fieldRef.watch(
      searchPagedResultsProvider.select((state) => state.isLoading),
    );

    return ValueListenableBuilder<String>(
      valueListenable: _fieldText,
      builder: (context, text, child) {
        Widget? suffix;
        if (text.isEmpty && searching) {
          suffix = Padding(
            padding: const EdgeInsets.all(12),
            child: AppLoadingIndicator(
              color: theme.colorScheme.primary,
              constraints: BoxConstraints.tight(const Size(18, 18)),
            ),
          );
        } else if (text.isNotEmpty) {
          suffix = SearchFieldClearButton(
            focusNode: _clearButtonFocusNode,
            searching: searching,
            onPressed: () {
              _controller.clear();
              ref.read(searchSuggestionControllerProvider.notifier).clear();
              ref.read(searchQueryProvider.notifier).set('');
              _focusNode.requestFocus();
            },
          );
        }

        final field = AppSearchField(
          controller: _controller,
          fieldExtent: fieldExtent,
          focusNode: _focusNode,
          hintText: searchPlaceholder,
          textDirection: searchTextDirection(text, fallback: fieldDirection),
          onChanged: (val) {
            ref
                .read(searchSuggestionControllerProvider.notifier)
                .onQueryChanged(val);
          },
          onSubmitted: _submitSearch,
          suffixIcon: suffix,
        );
        return field;
      },
    );
  }

  /// A phone: neither a desktop nor a tablet-sized screen.
  bool _isPhone(BuildContext context) =>
      !ResponsiveBreakpoints.isDesktopPlatform() &&
      MediaQuery.sizeOf(context).shortestSide < 600;

  Widget _buildMobileLayout(BuildContext context, double fieldExtent) {
    final fieldDirection = Directionality.of(context);
    final usePersistentGlass = appleUsesPersistentLiquidGlassHeader;
    // Results of a search are on screen: back returns to the search page.
    final searched = ref.watch(
      searchQueryProvider.select((query) => query.trim().isNotEmpty),
    );

    // The chips ride in the bar rather than below it, so they stay put while
    // the results scroll under both.
    final capabilities = ref.watch(searchDomainProvider).capabilities;
    final hasFilterChips =
        capabilities.showFilter &&
        ref.watch(
          searchProviderFiltersProvider.select((filters) => filters.count > 0),
        );
    final chipsHeight =
        8.0 + math.max(44.0, MediaQuery.textScalerOf(context).scale(14) * 1.6);
    final toolbarHeight =
        (Theme.of(context).appBarTheme.toolbarHeight ?? kToolbarHeight) +
        fieldExtent -
        AppSearchField.height;
    // Only the top safe area positions the toolbar. Bottom keyboard padding
    // still reaches Scaffold and the suggestion panel, not the whole grid.
    final barExtent =
        MediaQuery.viewPaddingOf(context).top +
        toolbarHeight +
        (hasFilterChips ? chipsHeight : 0);

    final scaffold = Scaffold(
      // Nothing is painted behind the bar: the results show through it as
      // they scroll past, the way the desktop one behaves.
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        toolbarHeight: toolbarHeight,
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        flexibleSpace: Consumer(
          builder: (_, headerRef, _) {
            // The raised phone preview can cast a shadow under the bar even
            // when the catalogue itself is at the top.
            final preview = headerRef.watch(
              searchSuggestionControllerProvider.select(
                (state) => state.query.trim().length >= 2,
              ),
            );
            return AppProgressiveHeaderBackdrop(
              blurEnabled: preview ? null : _resultsUnderHeader,
            );
          },
        ),
        bottom: !hasFilterChips
            ? null
            : PreferredSize(
                preferredSize: Size.fromHeight(chipsHeight),
                child: Consumer(
                  builder: (context, chipRef, _) => _ActiveSearchFilterChips(
                    filters: chipRef.watch(searchProviderFiltersProvider),
                    onRemove: _removeSearchFilter,
                  ),
                ),
              ),
        automaticallyImplyLeading: false,
        centerTitle: false,
        titleSpacing: 12,
        title: Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            children: [
              // The side menu's button, in the corner the menu comes from —
              // or, showing a search's results, the way back to the page.
              if (searched)
                IconButton(
                  key: const ValueKey<String>('search-results-back'),
                  tooltip: appText(context, english: 'Back', arabic: 'رجوع'),
                  icon: const Icon(Icons.arrow_back_rounded),
                  onPressed: _stepBackSearchPage,
                )
              else
                const AppSideMenuButton(padding: EdgeInsets.only(right: 8)),
              Expanded(
                child: Consumer(
                  // Result loading changes the field suffix, not the AppBar,
                  // filter chips or the menu controls around it.
                  builder: (context, fieldRef, _) => _buildMobileSearchField(
                    context,
                    fieldRef,
                    fieldDirection,
                    fieldExtent,
                  ),
                ),
              ),
              const SizedBox(width: 2),
              Consumer(
                builder: (context, actionRef, _) =>
                    _buildMobileSearchActionGroup(context, actionRef),
              ),
              // Details pins its iOS toolbar 34pt from the trailing edge.
              // AppBar already contributes 12pt of title spacing, so reserve
              // the remaining 22pt here to put Search on the same coordinate.
              const SizedBox(width: 22),
            ],
          ),
        ),
      ),
      body: _searchBody(topInset: barExtent + 8),
    );

    // The system Back action dismisses a draft before clearing submitted
    // results or popping Search. Keep the toolbar/body stable as text changes.
    final withBack = ValueListenableBuilder<String>(
      valueListenable: _fieldText,
      child: scaffold,
      builder: (context, text, base) => PopScope(
        canPop: !searched && !_hasUncommittedDraft(text),
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _stepBackSearchPage();
        },
        child: base!,
      ),
    );

    // These glass controls belong to this row, not the persistent overlay.
    if (!usePersistentGlass) return withBack;
    return ApplePersistentGlassHeaderScope(
      branchIndex: TaskbarDestination.search.branchIndex,
      trailingButtons: const <AppleLiquidGlassToolbarButton>[],
      child: withBack,
    );
  }

  // The committed catalogue and the typing overlay have separate inputs.
  // Reuse the catalogue child even when the overlay opens or dismisses, so
  // keystrokes do not reconfigure the underlying grids and their scroll view.
  Widget _searchBody({
    bool withFilterChips = false,
    required double topInset,
  }) => ValueListenableBuilder<String>(
    valueListenable: _fieldText,
    child: Consumer(
      builder: (context, bodyRef, _) => _buildBody(
        context,
        bodyRef,
        withFilterChips: withFilterChips,
        topInset: topInset,
      ),
    ),
    builder: (context, fieldText, base) => Consumer(
      builder: (context, overlayRef, _) => _buildSuggestionsOverlay(
        context,
        overlayRef,
        base: base!,
        fieldText: fieldText,
        topInset: topInset,
      ),
    ),
  );

  Widget _dismissibleDraftPreview(Widget child) => CallbackShortcuts(
    // Only focused preview actions handle this shortcut. The query editor
    // keeps its own Escape handling so it can honor IME composition.
    bindings: {
      const SingleActivator(LogicalKeyboardKey.escape, includeRepeats: false):
          _dismissDraftSuggestions,
    },
    child: child,
  );

  Widget _buildSuggestionsOverlay(
    BuildContext context,
    WidgetRef overlayRef, {
    required Widget base,
    required String fieldText,
    required double topInset,
  }) {
    final domain = overlayRef.watch(searchDomainProvider);
    // Keep observing the controller for character focus/typing without
    // rebuilding on changes to suggestions that cannot be displayed here.
    final suggestions = domain == SearchDomain.characters
        ? overlayRef.watch(
            searchSuggestionControllerProvider.select(
              (_) => const SearchSuggestionState(),
            ),
          )
        : overlayRef.watch(searchSuggestionControllerProvider);
    final phone = _isPhone(context);
    final suggestionQuery = suggestions.query.trim();
    var visible = false;
    if (suggestionQuery.length >= 2) {
      final committedQuery = overlayRef.watch(searchQueryProvider).trim();
      if (phone) {
        final typed = fieldText.trim();
        visible = typed.isNotEmpty && typed != committedQuery;
      } else {
        visible = suggestionQuery != committedQuery;
      }
    }
    final hasModalPreview = visible && !phone;
    // Keep the gallery mounted behind the desktop pointer barrier, but
    // don't offer its masked actions to a keyboard or a screen reader.
    // The inline phone preview does not make the gallery modal.
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeFocus(
          excluding: hasModalPreview,
          child: ExcludeSemantics(excluding: hasModalPreview, child: base),
        ),
        if (!visible && domain.capabilities.showFilter)
          Positioned(
            left: 12,
            right: 12,
            bottom: MediaQuery.paddingOf(context).bottom + 12,
            child: const Align(
              alignment: Alignment.bottomCenter,
              child: _PreviousSearchResultsNotice(),
            ),
          ),
        if (visible && phone)
          Positioned(
            top: topInset - 4,
            left: 12,
            right: 12,
            bottom: 4 + MediaQuery.paddingOf(context).bottom,
            // Scaffold has already subtracted the keyboard. Align loosens
            // only the panel's constraints so a short result list still leaves
            // the rest of the catalogue visible and interactive.
            child: Align(
              alignment: Alignment.topCenter,
              // Row ink paints on the panel's Material. Keep those frames
              // from repainting the search field and its header backdrop.
              child: RepaintBoundary(
                child: _dismissibleDraftPreview(
                  PhoneSuggestionBox(
                    query: suggestionQuery,
                    items: suggestions.items,
                    animation: suggestions.animation,
                    manga: suggestions.manga,
                    firstItemFocusNode: _firstSuggestionFocusNode,
                    loading: suggestions.isLoading,
                    failure: _mediaFailure(suggestions),
                    onOpen: (item) =>
                        item.contentType == MultimediaContentType.manga
                        ? MangaDetailsRoute(
                            $extra: MangaDetailsRouteExtra(item: item),
                          ).push<void>(context)
                        : item.openDetails(context),
                    onSeeAll: () => _submitPreview(suggestions),
                  ),
                ),
              ),
            ),
          ),
        if (hasModalPreview) ...[
          GestureDetector(
            key: const ValueKey<String>('search-results-barrier'),
            onTap: _dismissDraftSuggestions,
            child: const ColoredBox(color: Color(0x8C000000)),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(16, topInset, 16, 16),
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                // Sized to its results, up to three quarters of the window.
                constraints: BoxConstraints(
                  maxWidth: 820,
                  maxHeight: MediaQuery.sizeOf(context).height * 0.75,
                ),
                child: TweenAnimationBuilder<double>(
                  tween: Tween<double>(begin: 0, end: 1),
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 160),
                  curve: Curves.easeOutCubic,
                  builder: (context, t, child) => Opacity(
                    opacity: t,
                    child: Transform.translate(
                      offset: Offset(0, (1 - t) * -12),
                      child: child,
                    ),
                  ),
                  child: Material(
                    key: const ValueKey<String>('search-results-panel'),
                    color: Theme.of(context).colorScheme.surfaceContainer,
                    elevation: 16,
                    shadowColor: Colors.black,
                    borderRadius: BorderRadius.circular(18),
                    clipBehavior: Clip.antiAlias,
                    child: _buildSuggestionsView(context, suggestions),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildBody(
    BuildContext context,
    WidgetRef bodyRef, {
    required bool withFilterChips,
    required double topInset,
  }) {
    final state = bodyRef.watch(searchPagedResultsProvider);
    final domain = bodyRef.watch(searchDomainProvider);
    final chips = withFilterChips && domain.capabilities.showFilter
        ? _ActiveSearchFilterChips(
            filters: bodyRef.watch(searchProviderFiltersProvider),
            onRemove: _removeSearchFilter,
          )
        : const SizedBox.shrink();

    // Only the results scroll; hold other states below the controls.
    Widget belowHeader(Widget child) => _buildSearchStatusLayout(
      topInset: topInset,
      leading: [
        if (withFilterChips) chips,
        _buildRecentSearches(context, bodyRef),
      ],
      status: child,
    );

    if (domain == SearchDomain.characters) {
      if (state.characters.isEmpty && state.isLoading) {
        return belowHeader(
          const AnimeCatalogShimmer(characterCaptionSpace: true),
        );
      }
      if (state.characters.isEmpty && state.errorMessage != null) {
        return belowHeader(_buildSearchError(context));
      }
      if (state.characters.isEmpty) {
        return belowHeader(
          state.hasMore
              ? _buildSparseSearchPage(state)
              : _buildEmptyState(context, bodyRef),
        );
      }

      return _buildResultsScroll([
        SliverToBoxAdapter(child: SizedBox(height: topInset)),
        SliverToBoxAdapter(child: _buildRecentSearches(context, bodyRef)),
        _characterGrid(
          context,
          state.characters,
          loadingMore: state.isLoadingMore,
          bottomPadding: state.hasMore ? 10 : 100,
          firstCardFocusNode: _firstResultFocusNode,
        ),
        if (state.hasMore) ...[
          _buildResultsContinuation(state),
          const SliverToBoxAdapter(child: SizedBox(height: 100)),
        ],
      ]);
    }

    if (domain == SearchDomain.all) {
      return _buildAllBody(context, bodyRef, state, topInset: topInset);
    }

    final hasResults = state.results.any((entry) => entry.results.isNotEmpty);
    if (!hasResults && state.isLoading) {
      return belowHeader(_buildLoadingIndicator(context));
    }
    if (!hasResults && state.errorMessage != null) {
      return belowHeader(_buildSearchError(context));
    }
    if (!hasResults) {
      return belowHeader(
        state.hasMore
            ? _buildSparseSearchPage(state)
            : _buildEmptyState(
                context,
                bodyRef,
                allowClearFilters: domain.capabilities.showFilter,
              ),
      );
    }

    return _buildResultsScroll([
      SliverToBoxAdapter(child: SizedBox(height: topInset)),
      SliverToBoxAdapter(child: _buildRecentSearches(context, bodyRef)),
      if (withFilterChips) SliverToBoxAdapter(child: chips),
      if (state.visibleReloadFailed)
        SliverToBoxAdapter(
          child: _buildVisibleReloadNotice(context, loading: state.isLoading),
        ),
      for (var index = 0; index < state.results.length; index++)
        SearchResultSection(
          key: ValueKey(state.results[index].providerId),
          providerName: state.results[index].providerName,
          providerId: state.results[index].providerId,
          results: state.results[index].results,
          isLoadingMore:
              state.isLoadingMore && index == state.results.length - 1,
          firstCardFocusNode: index == 0 ? _firstResultFocusNode : null,
        ),
      if (state.hasMore) _buildResultsContinuation(state),
      const SliverToBoxAdapter(child: SizedBox(height: 100)),
    ]);
  }

  Widget _buildVisibleReloadNotice(
    BuildContext context, {
    required bool loading,
  }) {
    final theme = Theme.of(context);
    return Directionality(
      textDirection: Directionality.of(context),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Material(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(
                    appText(
                      context,
                      english:
                          'Could not refresh search. Showing previous results.',
                      arabic: 'تعذّر تحديث البحث. هذه هي النتائج السابقة.',
                    ),
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
                TextButton(
                  onPressed: loading
                      ? null
                      : ref
                            .read(searchPagedResultsProvider.notifier)
                            .retryVisibleResults,
                  child: Text(
                    loading
                        ? appText(
                            context,
                            english: 'Refreshing search…',
                            arabic: 'جارٍ تحديث البحث…',
                          )
                        : appText(
                            context,
                            english: 'Retry search refresh',
                            arabic: 'إعادة محاولة تحديث البحث',
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildResultsContinuation(
    SearchAggregateState state,
  ) => SliverToBoxAdapter(
    // Skeleton cards inside the grid already signal active pagination.
    child: state.isLoadingMore && !state.loadMoreFailed
        ? const SizedBox.shrink()
        : Center(
            // Short nonempty pages may not scroll far enough to trigger the
            // listener. Keep an explicit action without adding any requests.
            child: state.loadMoreFailed
                ? _buildAppendRetryAction()
                : _buildNextPageAction(loading: false),
          ),
  );

  Widget _buildNextPageAction({required bool loading, bool primary = false}) {
    final label = Text(
      loading
          ? appText(
              context,
              english: 'Loading results…',
              arabic: 'جارٍ تحميل النتائج…',
            )
          : appText(
              context,
              english: 'Load more results',
              arabic: 'تحميل نتائج أكثر',
            ),
    );
    final onPressed = loading
        ? null
        : ref.read(searchPagedResultsProvider.notifier).loadMore;
    final icon = loading
        ? const SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.expand_more_rounded);
    return Directionality(
      textDirection: Directionality.of(context),
      child: primary
          ? FilledButton.icon(onPressed: onPressed, icon: icon, label: label)
          : TextButton.icon(onPressed: onPressed, icon: icon, label: label),
    );
  }

  Widget _buildAppendRetryAction() => Semantics(
    liveRegion: true,
    // The recovery control follows the app, not the poster grid.
    child: Directionality(
      textDirection: appUsesEnglish(context)
          ? TextDirection.ltr
          : TextDirection.rtl,
      child: Center(
        child: TextButton.icon(
          onPressed: () => ref
              .read(searchPagedResultsProvider.notifier)
              .loadMore(retry: true),
          icon: const Icon(Icons.refresh_rounded),
          label: Text(
            appText(
              context,
              english: 'Retry loading more',
              arabic: 'إعادة محاولة تحميل المزيد',
            ),
          ),
        ),
      ),
    ),
  );

  Widget _buildSearchStatusLayout({
    required double topInset,
    required List<Widget> leading,
    required Widget status,
  }) => Padding(
    padding: EdgeInsets.only(top: topInset),
    // Measure the real header, including wrapped history and filter chips.
    // Only a short viewport needs to scroll these rows out of the way. Keep
    // the status bounded so its shimmer or retry panel can lay itself out.
    child: CustomScrollView(
      primary: false,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
      slivers: [
        for (final row in leading) SliverToBoxAdapter(child: row),
        SliverLayoutBuilder(
          builder: (context, slot) => SliverToBoxAdapter(
            child: SizedBox(
              height: math.max(
                180.0,
                slot.viewportMainAxisExtent - slot.precedingScrollExtent,
              ),
              child: status,
            ),
          ),
        ),
      ],
    ),
  );

  Widget _buildSparseSearchPage(SearchAggregateState state) => Center(
    child: SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            appText(
              context,
              english: 'No results on this page.',
              arabic: 'لم تظهر نتائج في هذه الصفحة.',
            ),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 12),
          if (state.loadMoreFailed)
            _buildAppendRetryAction()
          else
            _buildNextPageAction(loading: state.isLoadingMore, primary: true),
        ],
      ),
    ),
  );

  Widget _buildSearchError(BuildContext context) => RecoverableNetworkState(
    onRetry: _retrySearch,
    onOpenDownloads: () => const DownloadsRoute().go(context),
  );

  Widget _buildResultsScroll(List<Widget> slivers) => RepaintBoundary(
    child: CatalogDirection(
      child: CustomScrollView(
        controller: _resultsScrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: slivers,
      ),
    ),
  );

  /// How many of each category "all" shows before its "see all" button:
  /// a few full rows at the grid's own width, so no section ends on a
  /// half-filled line.
  int _allSectionLimit(BuildContext context) {
    final isLarge =
        ResponsiveBreakpoints.isDesktopPlatform() || context.isTabletOrLarger;
    if (!isLarge) {
      final columns = context.isHandsetLandscape
          ? ResponsiveBreakpoints.handsetLandscapeAnimeColumns
          : MultimediaCardLayout.handsetPortraitGridColumns;
      return columns * 2;
    }
    final size = MediaQuery.sizeOf(context);
    if (size.width > size.height) {
      return ResponsiveBreakpoints.desktopLandscapeColumnsForViewport(context) *
          2;
    }
    // An upright tablet shows a sliding rail, which any count fills.
    return 12;
  }

  /// Every category at once: each one that found something under its name,
  /// a few of its results, and a button into that category for the rest.
  Widget _buildAllBody(
    BuildContext context,
    WidgetRef bodyRef,
    SearchAggregateState state, {
    required double topInset,
  }) {
    final hasAny =
        state.characters.isNotEmpty ||
        state.results.any((entry) => entry.results.isNotEmpty);
    Widget clearOfHeader(Widget child) => _buildSearchStatusLayout(
      topInset: topInset,
      leading: [_buildRecentSearches(context, bodyRef)],
      status: child,
    );
    if (!hasAny && state.isLoading) {
      return clearOfHeader(_buildLoadingIndicator(context));
    }
    if (!hasAny && state.errorMessage != null) {
      return clearOfHeader(_buildSearchError(context));
    }
    final partial = state.failedAllDomains.isEmpty
        ? null
        : _buildPartialSearchNotice(
            context,
            state.failedAllDomains,
            hasAny: hasAny,
          );
    if (!hasAny) {
      return clearOfHeader(
        partial == null
            ? _buildEmptyState(context, bodyRef)
            : Center(
                child: SingleChildScrollView(primary: false, child: partial),
              ),
      );
    }

    final limit = _allSectionLimit(context);
    // The results are laid out left to right, the way posters read; the
    // headings keep the language's own direction.
    final textDirection = Directionality.of(context);
    Widget heading(SearchDomain domain) => SliverToBoxAdapter(
      child: Directionality(
        textDirection: textDirection,
        child: _AllSearchHeading(
          key: ValueKey<String>('search-all-heading-${domain.name}'),
          label: searchDomainLabel(context, domain),
          icon: searchDomainIcon(domain),
          onSeeAll: () => _selectSearchDomain(domain, fromAllPreview: true),
        ),
      ),
    );

    return _buildResultsScroll([
      SliverToBoxAdapter(child: SizedBox(height: topInset)),
      SliverToBoxAdapter(child: _buildRecentSearches(context, bodyRef)),
      if (partial != null) SliverToBoxAdapter(child: partial),
      for (var index = 0; index < state.results.length; index++) ...[
        heading(SearchDomain.values.byName(state.results[index].providerId)),
        SearchResultSection(
          key: ValueKey('search-all-${state.results[index].providerId}'),
          providerName: state.results[index].providerName,
          providerId: state.results[index].providerId,
          results: state.results[index].results,
          maxResults: limit,
          isLoadingMore: false,
          firstCardFocusNode: index == 0 ? _firstResultFocusNode : null,
        ),
      ],
      if (state.characters.isNotEmpty) ...[
        heading(SearchDomain.characters),
        _characterGrid(
          context,
          state.characters,
          loadingMore: false,
          maxResults: limit,
          firstCardFocusNode: state.results.isEmpty
              ? _firstResultFocusNode
              : null,
        ),
      ],
      const SliverToBoxAdapter(child: SizedBox(height: 100)),
    ]);
  }

  Widget _buildPartialSearchNotice(
    BuildContext context,
    Set<SearchDomain> failed, {
    required bool hasAny,
  }) {
    final theme = Theme.of(context);
    return Directionality(
      textDirection: Directionality.of(context),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Material(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(
                    appText(
                      context,
                      english: 'Some search categories could not load.',
                      arabic: 'تعذّر تحميل بعض أقسام البحث.',
                    ),
                  ),
                ),
                if (!hasAny)
                  Text(
                    appText(
                      context,
                      english: 'There were no results in the categories that did load.',
                      arabic: 'لم تظهر نتائج في الأقسام التي اكتمل البحث فيها.',
                    ),
                  ),
                const SizedBox(height: 8),
                Text(
                  appText(
                    context,
                    english: 'Retry a category:',
                    arabic: 'أعد المحاولة في:',
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final domain in SearchDomain.values)
                      if (failed.contains(domain))
                        TextButton(
                          onPressed: () => _selectSearchDomain(domain),
                          child: Text(searchDomainLabel(context, domain)),
                        ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _characterGrid(
    BuildContext context,
    List<Actor> characters, {
    required bool loadingMore,
    int? maxResults,
    double bottomPadding = 100,
    FocusNode? firstCardFocusNode,
  }) {
    final length = characters.length;
    final itemCount = maxResults == null || maxResults >= length
        ? length
        : maxResults;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(
        MultimediaCardLayout.catalogGridHorizontalPadding(context),
        10,
        MultimediaCardLayout.catalogGridHorizontalPadding(context),
        bottomPadding,
      ),
      sliver: SliverGrid(
        gridDelegate: ResponsiveBreakpoints.animeGridDelegate(
          context,
          maxCrossAxisExtent: 140,
          childAspectRatio: MultimediaCardLayout.characterGridAspectRatio,
          crossAxisSpacing: MultimediaCardLayout.catalogGridCrossAxisSpacing(
            context,
            fallback: 12,
          ),
          mainAxisSpacing: MultimediaCardLayout.catalogGridMainAxisSpacing(
            context,
            fallback: 14,
          ),
          handsetPortraitCrossAxisCount:
              MultimediaCardLayout.handsetPortraitGridColumns,
          horizontalPadding: MultimediaCardLayout.catalogGridHorizontalPadding(
            context,
          ),
        ),
        delegate: SliverChildBuilderDelegate(
          (context, index) {
            if (index >= itemCount) {
              return const AnimePosterShimmer();
            }
            final character = characters[index];
            final characterId = character.id?.trim() ?? '';
            final entryFocus = index == 0 ? firstCardFocusNode : null;
            final card = CharacterPosterCard(
              key: ValueKey('search-character-$characterId'),
              focusNode: entryFocus,
              character: AnimeWitcherCharacterHit(
                id: characterId,
                name: character.name,
                imageUrl: character.image,
                likes: character.likes,
              ),
              onTap: characterId.isEmpty
                  ? () {}
                  : () {
                      Navigator.of(context).push(
                        CardFlight.route<void>(
                          builder: (_) => CharacterDetailsScreen(
                            characterId: characterId,
                            initialName: character.name,
                            initialImageUrl: character.image,
                          ),
                        ),
                      );
                    },
            );
            if (entryFocus == null) return card;
            // The card owns its activation keys; only the Search entry card
            // needs a shortcut back to the query field.
            return CallbackShortcuts(
              key: ValueKey(('character-keyboard-entry', characterId)),
              bindings: {
                const SingleActivator(
                  LogicalKeyboardKey.arrowUp,
                  includeRepeats: false,
                ): _requestSearchFocus,
              },
              child: card,
            );
          },
          childCount:
              itemCount +
              (loadingMore
                  ? MultimediaCardLayout.handsetPortraitGridColumns
                  : 0),
        ),
      ),
    );
  }

  Widget _buildLoadingIndicator(BuildContext context) {
    return const AnimeCatalogShimmer();
  }

  bool _hasCurrentPreview(SearchSuggestionState preview) =>
      mounted &&
      _controller.text.trim() == preview.query.trim() &&
      ModalRoute.isCurrentOf(context) != false &&
      ref.read(searchSuggestionControllerProvider).query == preview.query;

  void _submitPreview(SearchSuggestionState preview) {
    if (_hasCurrentPreview(preview)) _submitSearch(preview.query);
  }

  Widget? _mediaFailure(SearchSuggestionState preview) {
    if (!preview.mediaFailed) return null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              appText(
                context,
                english: 'Could not load suggestions.',
                arabic: 'تعذر تحميل الاقتراحات',
              ),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          TextButton.icon(
            key: const ValueKey('search-media-suggestions-retry'),
            focusNode: _firstSuggestionFocusNode,
            onPressed: () {
              if (!_hasCurrentPreview(preview)) return;
              ref
                  .read(searchSuggestionControllerProvider.notifier)
                  .retryMedia(preview);
            },
            icon: const Icon(Icons.refresh_rounded),
            label: Text(
              AppLocalizations.of(context)?.retry ?? 'إعادة المحاولة',
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSuggestionsView(
    BuildContext context,
    SearchSuggestionState suggestionState,
  ) {
    final items = suggestionState.items;
    if (!suggestionState.hasResults && suggestionState.isLoading) {
      // A spinner, not the catalogue's poster placeholders, which need a
      // page's height and are cut off in the panel.
      return SizedBox(
        height: 120,
        child: Center(
          child: AppLoadingIndicator(
            color: Theme.of(context).colorScheme.primary,
            constraints: BoxConstraints.tight(const Size(28, 28)),
          ),
        ),
      );
    }

    if (!suggestionState.hasResults) {
      final failure = _mediaFailure(suggestionState);
      final fallback = ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 160),
        child: Center(
          // Keep the normal panel size, but fit enlarged labels and actions
          // before scrolling when the window genuinely runs out of space.
          heightFactor: 1,
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                failure ??
                    Text(
                      appText(
                        context,
                        english: 'No suggestions found',
                        arabic: 'لم يتم العثور على اقتراحات',
                      ),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                const SizedBox(height: 12),
                FilledButton(
                  key: const ValueKey<String>('search-empty-preview-see-all'),
                  focusNode: failure == null ? _firstSuggestionFocusNode : null,
                  onPressed: () => _submitPreview(suggestionState),
                  child: Text(
                    appText(
                      context,
                      english: 'View all results',
                      arabic: 'عرض كل النتائج',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      return _dismissibleDraftPreview(fallback);
    }

    // The best match, the rest of its series, then series and films — the
    // way Harbor answers a search as it is typed.
    // Searching manga alone, its results are manga, not anime series.
    final mangaOnly = ref.read(searchDomainProvider) == SearchDomain.manga;
    return SearchInstantResults(
      items: mangaOnly ? const <MultimediaItem>[] : items,
      animation: suggestionState.animation,
      manga: mangaOnly ? items : suggestionState.manga,
      characters: suggestionState.characters,
      onOpenCharacter: (character) => Navigator.of(context).push(
        CardFlight.route<void>(
          builder: (_) => CharacterDetailsScreen(
            characterId: character.id?.trim() ?? '',
            initialName: character.name,
            initialImageUrl: character.image,
          ),
        ),
      ),
      loading: suggestionState.isLoading,
      firstFocusNode: _firstSuggestionFocusNode,
      onOpen: (item) => item.contentType == MultimediaContentType.manga
          ? MangaDetailsRoute($extra: MangaDetailsRouteExtra(item: item))
                .push<void>(context)
          : item.openDetails(context),
      onSeeAll: () => _submitSearch(_controller.text),
      onClose: _dismissDraftSuggestions,
    );
  }

  Widget _buildEmptyState(
    BuildContext context,
    WidgetRef bodyRef, {
    bool allowClearFilters = false,
  }) {
    final query = bodyRef.watch(searchQueryProvider);
    if (query.isEmpty) return _buildSearchInvitation(context);
    final filtered =
        allowClearFilters &&
        bodyRef.watch(
          searchProviderFiltersProvider.select((filters) => filters.isNotEmpty),
        );
    return ValueListenableBuilder<String>(
      valueListenable: _fieldText,
      child: Center(
        child: Text(
          appText(
            context,
            english: 'No Results Found',
            arabic: 'لم يتم العثور على نتائج',
          ),
          style: Theme.of(context).textTheme.bodyLarge
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ),
      builder: (context, text, noResults) {
        final draft = text.trim();
        if (draft.isEmpty) return _buildSearchInvitation(context);
        return filtered && draft == query.trim()
            ? _buildFilteredEmptyState(context)
            : noResults!;
      },
    );
  }

  Widget _buildFilteredEmptyState(BuildContext context) => Center(
    child: SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              appText(
                context,
                english: 'No results match the current filters',
                arabic: 'لا توجد نتائج تطابق الفلاتر الحالية',
              ),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _clearSearchFilters,
            child: Text(
              appText(context, english: 'Clear filters', arabic: 'مسح الفلاتر'),
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    ),
  );

  bool _ownsHistory(List<String> snapshot) =>
      TickerMode.getValuesNotifier(context).value.enabled &&
      identical(snapshot, ref.read(recentSearchesProvider));

  Future<void> _checkHistoryWrite(Future<bool> write) async {
    final snapshot = ref.read(recentSearchesProvider);
    if (await write || !mounted || !_ownsHistory(snapshot)) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          appText(
            context,
            english: 'Could not save the change to your search history.',
            arabic: 'تعذّر حفظ التغيير في سجل البحث',
          ),
        ),
        action: SnackBarAction(
          label: AppLocalizations.of(context)!.retry,
          onPressed: () {
            if (!mounted || !_ownsHistory(snapshot)) return;
            unawaited(
              _checkHistoryWrite(
                ref.read(recentSearchesProvider.notifier).retrySave(),
              ),
            );
          },
        ),
      ),
    );
  }

  void _toggleRecentPin(String query) {
    final save = ref.read(recentSearchesProvider.notifier).togglePin(query);
    if (save == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            appText(
              context,
              english: '3 searches pinned. Unpin one first.',
              arabic: 'لديك ٣ عمليات بحث مثبّتة. ألغِ تثبيت واحدة أولًا.',
            ),
          ),
        ),
      );
      return;
    }
    unawaited(_checkHistoryWrite(save));
  }

  Future<void> _confirmClearRecents() async {
    final snapshot = ref.read(recentSearchesProvider);
    final hasPins = ref.read(recentSearchPinsProvider).isNotEmpty;
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          appText(
            context,
            english: hasPins
                ? 'Clear unpinned searches?'
                : 'Clear recent searches?',
            arabic: hasPins
                ? 'مسح عمليات البحث غير المثبّتة؟'
                : 'مسح عمليات البحث الأخيرة؟',
          ),
        ),
        content: Text(
          appText(
            context,
            english: hasPins
                ? 'Pinned searches stay on this device.'
                : 'This clears search history on this device.',
            arabic: hasPins
                ? 'تبقى عمليات البحث المثبّتة على هذا الجهاز.'
                : 'سيُمسح سجل البحث من هذا الجهاز.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              hasPins
                  ? appText(
                      context,
                      english: 'Clear unpinned',
                      arabic: 'مسح غير المثبّت',
                    )
                  : l10n.clearAll,
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (!identical(snapshot, ref.read(recentSearchesProvider))) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            appText(
              context,
              english: 'Search history changed. Review it before clearing.',
              arabic: 'تغيّر سجل البحث. راجعه قبل المسح.',
            ),
          ),
        ),
      );
      return;
    }
    await _checkHistoryWrite(ref.read(recentSearchesProvider.notifier).clear());
  }

  Widget _buildRecentSearches(BuildContext context, WidgetRef bodyRef) {
    if (bodyRef.watch(searchQueryProvider).trim().isNotEmpty) {
      return const SizedBox.shrink();
    }
    return Directionality(
      textDirection: Directionality.of(context),
      child: SearchStartPage(
        key: _recentHistory,
        recents: bodyRef.watch(recentSearchesProvider),
        pinned: bodyRef.watch(recentSearchPinsProvider),
        onTogglePin: _toggleRecentPin,
        onRecent: _submitSearch,
        onRemoveRecent: (value) => unawaited(
          _checkHistoryWrite(
            ref.read(recentSearchesProvider.notifier).remove(value),
          ),
        ),
        onClearRecents: _confirmClearRecents,
        onRequestSearchFocus: _requestSearchFocus,
      ),
    );
  }

  Widget _buildSearchInvitation(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Center(
      child: SingleChildScrollView(
        primary: false,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.movie_filter_rounded,
              size: 64,
              color: Theme.of(context).colorScheme.onSurfaceVariant
                  .withValues(alpha: 0.65),
            ),
            const SizedBox(height: LayoutConstants.spacingMd),
            Text(
              l10n.searchFavoriteContent,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge,
            ),
            const SizedBox(height: 8),
            Text(
              l10n.pressSearchOrEnter,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Keep the previous posters in place and actionable while the next page zero
// is pending. The separate inline failure/Retry notice owns a failed reload.
class _PreviousSearchResultsNotice extends ConsumerWidget {
  const _PreviousSearchResultsNotice();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final showingPrevious = ref.watch(
      searchPagedResultsProvider.select(
        (state) =>
            state.isLoading &&
            !state.visibleReloadFailed &&
            state.results.any((entry) => entry.results.isNotEmpty),
      ),
    );
    if (!showingPrevious) return const SizedBox.shrink();

    final theme = Theme.of(context);
    return IgnorePointer(
      child: Semantics(
        container: true,
        liveRegion: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Text(
              appText(
                context,
                english: 'Updating. Showing previous results',
                arabic: 'جارٍ التحديث، هذه النتائج السابقة',
              ),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ActiveSearchFilterChips extends StatelessWidget {
  final ProviderSearchFilters filters;
  final void Function(String group, String value) onRemove;

  const _ActiveSearchFilterChips({
    required this.filters,
    required this.onRemove,
  });

  List<(String, String, String)> _displayItems(BuildContext context) {
    final groups = [
      ('genres', 'Genres', 'التصنيفات', filters.genres),
      ('tags', 'Tags', 'الوسوم', filters.tags),
      ('years', 'Release year', 'سنة الإصدار', filters.years),
      ('seasons', 'Season', 'الموسم', filters.seasons),
      ('ageRatings', 'Age rating', 'التصنيف العمري', filters.ageRatings),
      ('countries', 'Country of origin', 'بلد المنشأ', filters.countries),
      ('types', 'Type', 'النوع', filters.types),
      ('statuses', 'Status', 'الحالة', filters.statuses),
      ('studios', 'Studio', 'الاستوديو', filters.studios),
      ('sources', 'Source', 'المصدر', filters.sources),
      ('versions', 'Version', 'النسخة', filters.versions),
    ];
    // Keep unique chips short; distinguish shared names in both the visible
    // chip and its removal action without changing the underlying selection.
    final seenValues = <String>{};
    final duplicates = <String>{};
    for (final (_, _, _, choices) in groups) {
      for (final value in choices) {
        if (!seenValues.add(value)) duplicates.add(value);
      }
    }

    return [
      for (final (group, english, arabic, choices) in groups)
        for (final value in choices)
          (
            group,
            value,
            duplicates.contains(value)
                ? appText(
                    context,
                    english:
                        '$english: ${searchFilterDisplayLabel(context, group, value)}',
                    arabic: '$arabic: $value',
                  )
                : searchFilterDisplayLabel(context, group, value),
          ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (filters.isEmpty) return const SizedBox.shrink();
    final items = _displayItems(context);

    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (group, value, label) in items)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.primary,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(
                        start: 14,
                        end: 4,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 180),
                            child: Tooltip(
                              message: label,
                              excludeFromSemantics: true,
                              child: Text(
                                label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: colors.onPrimary,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.standard,
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            padding: EdgeInsets.zero,
                            splashRadius: 22,
                            tooltip: appText(
                              context,
                              english: 'Remove filter: $label',
                              arabic: 'إزالة الفلتر: $label',
                            ),
                            icon: Icon(
                              Icons.close_rounded,
                              size: 18,
                              color: colors.onPrimary,
                            ),
                            onPressed: () => onRemove(group, value),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The name of one category in the "all" results, with a way into the
/// whole of it.
class _AllSearchHeading extends StatelessWidget {
  const _AllSearchHeading({
    super.key,
    required this.label,
    required this.icon,
    required this.onSeeAll,
  });

  final String label;
  final IconData icon;
  final VoidCallback onSeeAll;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        MultimediaCardLayout.catalogGridHorizontalPadding(context),
        20,
        MultimediaCardLayout.catalogGridHorizontalPadding(context),
        0,
      ),
      child: Row(
        children: [
          Icon(icon, size: 22, color: colors.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          // The same pill as home's rows.
          HomeViewAllButton(onTap: onSeeAll),
        ],
      ),
    );
  }
}
