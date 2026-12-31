import '../../more/presentation/more_sidebar_shell.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:animewitcher/shared/widgets/mouse_drag_refresh_indicator.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/core/utils/localized_text.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/account/animewitcher_character_models.dart';
import '../../../core/account/firestore_rest_client.dart';
import '../../../core/extensions/native_provider_resolution.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../core/utils/request_generation.dart';
import '../../../shared/widgets/card_flight.dart';
import '../../../shared/widgets/anime_catalog_shimmer.dart';
import '../../../shared/widgets/app_page_header.dart';
import '../../../shared/widgets/catalog_direction.dart';
import '../../../shared/widgets/loading_indicator.dart';
import '../../../shared/widgets/multimedia_card.dart';
import '../../../shared/widgets/underline_segment_tabs.dart';
import '../../search/presentation/search_text_direction.dart';
import '../../../shared/widgets/account_avatar_button.dart';
import 'character_card.dart';
import 'character_details_screen.dart';
import 'character_page_append.dart';

class CharactersScreen extends ConsumerStatefulWidget {
  const CharactersScreen({
    super.key,
    this.favoritesOnly = false,
    this.embedded = false,
  }) : _popularTitle = null;

  /// Home's View All keeps its localized heading and the paged catalog only.
  const CharactersScreen.popular({super.key, required String title})
    : _popularTitle = title,
      favoritesOnly = false,
      embedded = false;

  final String? _popularTitle;

  /// Only the favourite characters, as the library shows them: no search
  /// and no catalogue.
  final bool favoritesOnly;

  /// The grid alone, with no page or bar around it, for the library's pane
  /// on PC and tablet. Only with [favoritesOnly].
  final bool embedded;

  @override
  ConsumerState<CharactersScreen> createState() => _CharactersScreenState();
}

class _CharactersScreenState extends ConsumerState<CharactersScreen>
    with SingleTickerProviderStateMixin {
  static const Duration _searchDebounce = Duration(milliseconds: 350);

  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final ScrollController _catalogController = ScrollController();
  final ScrollController _favoritesController = ScrollController();
  final RequestGeneration _catalogGeneration = RequestGeneration();
  final RequestGeneration _searchGeneration = RequestGeneration();
  final RequestGeneration _favoritesGeneration = RequestGeneration();
  final _popularCatalogChanges = ValueNotifier<int>(0);
  final _favoriteChanges = ValueNotifier<int>(0);

  TabController? _tabs;
  TabController get _tabController =>
      _tabs ??= TabController(length: 2, vsync: this);
  Timer? _searchDebounceTimer;

  final List<AnimeWitcherCharacterHit> _catalog = <AnimeWitcherCharacterHit>[];
  final List<AnimeWitcherFavoriteCharacter> _favorites =
      <AnimeWitcherFavoriteCharacter>[];

  AnimeWitcherNativeProvider? _provider;
  Object? _catalogError;
  Object? _favoritesError;
  FirestoreDocument? _favoritesCursor;
  int _catalogPage = 0;
  bool _catalogLoading = false;
  bool _catalogHasMore = true;
  bool _searching = false;
  bool _favoritesLoading = false;
  bool _favoritesHasMore = true;
  String _activeQuery = '';

  @override
  void initState() {
    super.initState();
    _catalogController.addListener(_onCatalogScroll);
    if (widget._popularTitle == null) {
      _favoritesController.addListener(_onFavoritesScroll);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!widget.favoritesOnly) unawaited(_loadCatalog(reset: true));
      if (widget._popularTitle == null) unawaited(_loadFavorites(reset: true));
    });
  }

  @override
  void dispose() {
    _searchDebounceTimer?.cancel();
    _tabs?.dispose();
    _catalogController
      ..removeListener(_onCatalogScroll)
      ..dispose();
    _favoritesController
      ..removeListener(_onFavoritesScroll)
      ..dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _popularCatalogChanges.dispose();
    _favoriteChanges.dispose();
    super.dispose();
  }

  void _updateCatalog(VoidCallback update) {
    // Popular View All has a static fitted page header and no search or
    // favorites chrome. Browse pagination only changes its body.
    if (widget._popularTitle != null) {
      update();
      _popularCatalogChanges.value++;
    } else {
      setState(update);
    }
  }

  void _updateFavorites(VoidCallback update) {
    // Catalog and favorites can finish independently, including while the
    // favorite tab is hidden. Rebuild only the favorite pane for its rows,
    // cursor and pending/error state.
    update();
    _favoriteChanges.value++;
  }

  void _onCatalogScroll() {
    if (!_catalogController.hasClients ||
        _catalogLoading ||
        !_catalogHasMore ||
        _activeQuery.isNotEmpty) {
      return;
    }
    if (_catalogController.position.extentAfter < 520) {
      unawaited(_loadCatalog());
    }
  }

  void _onFavoritesScroll() {
    if (!_favoritesController.hasClients ||
        _favoritesLoading ||
        !_favoritesHasMore) {
      return;
    }
    if (_favoritesController.position.extentAfter < 420) {
      unawaited(_loadFavorites());
    }
  }

  void _onSearchChanged(String value) {
    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = Timer(_searchDebounce, () {
      unawaited(_applySearch(value));
    });
  }

  Future<void> _applySearch(String raw) async {
    final query = raw.trim();
    if (query == _activeQuery &&
        (_catalog.isNotEmpty || (query.isNotEmpty && _searching))) {
      // Submitting the field again must not restart its pending search.
      // An empty or failed settled response can still be explicitly retried.
      return;
    }
    _activeQuery = query;
    if (_tabController.index != 0) {
      _tabController.animateTo(0);
    }
    if (query.isEmpty) {
      await _loadCatalog(reset: true);
      return;
    }
    await _search(query);
  }

  Future<void> _search(String query) async {
    // Browse and search share the same visible rows. Starting one makes an
    // earlier completion of the other ineligible to index or replace them.
    _catalogGeneration.begin();
    final provider = _provider ??= ref.nativeProvider;
    if (provider == null) {
      if (mounted) {
        setState(() {
          _catalogError = nativeProviderUnavailable();
          _catalogLoading = false;
          _searching = false;
        });
      }
      return;
    }
    final generation = _searchGeneration.begin();
    setState(() {
      _searching = true;
      _catalogLoading = true;
      _catalogError = null;
      _catalogHasMore = false;
    });
    try {
      final page = await provider.searchCharacters(query);
      if (!mounted || !_searchGeneration.isCurrent(generation)) return;
      setState(() {
        _catalog
          ..clear()
          ..addAll(page.items);
        _catalogHasMore = false;
        _catalogLoading = false;
        _searching = false;
      });
    } catch (error) {
      if (!mounted || !_searchGeneration.isCurrent(generation)) return;
      setState(() {
        _catalogError = error;
        _catalogLoading = false;
        _searching = false;
      });
    }
  }

  Future<void> _loadCatalog({bool reset = false}) async {
    if (_catalogLoading && !reset) return;
    if (_activeQuery.isNotEmpty) {
      await _search(_activeQuery);
      return;
    }
    _searchGeneration.begin();
    final provider = _provider ??= ref.nativeProvider;
    if (provider == null) {
      if (mounted) {
        _updateCatalog(() {
          _catalogError = nativeProviderUnavailable();
          _searching = false;
        });
      }
      return;
    }
    final generation = _catalogGeneration.begin();
    final page = reset ? 0 : _catalogPage;
    _updateCatalog(() {
      _searching = false;
      _catalogLoading = true;
      _catalogError = null;
      if (reset) {
        _catalog.clear();
        _catalogPage = 0;
        _catalogHasMore = true;
      }
    });
    try {
      final result = await provider.getCharactersPage(page: page);
      if (!mounted || !_catalogGeneration.isCurrent(generation)) return;
      _updateCatalog(() {
        appendCharacterPage(_catalog, result.items, (item) => item.id);
        _catalogPage = result.page + 1;
        _catalogHasMore = result.hasMore;
        _catalogLoading = false;
      });
    } catch (error) {
      if (!mounted || !_catalogGeneration.isCurrent(generation)) return;
      _updateCatalog(() {
        _catalogError = error;
        _catalogLoading = false;
      });
    }
  }

  Future<void> _loadFavorites({bool reset = false}) async {
    final service = ref.read(animeWitcherAccountServiceProvider);
    if (!service.isSignedIn) {
      _favoritesGeneration.begin();
      if (mounted) {
        _updateFavorites(() {
          _favorites.clear();
          _favoritesError = null;
          _favoritesLoading = false;
          _favoritesHasMore = false;
        });
      }
      return;
    }
    if (_favoritesLoading && !reset) return;
    final generation = _favoritesGeneration.begin();
    final owner = service.accountUid;
    bool isCurrent() =>
        mounted &&
        _favoritesGeneration.isCurrent(generation) &&
        service.isSignedIn &&
        service.accountUid == owner;
    _updateFavorites(() {
      _favoritesLoading = true;
      _favoritesError = null;
      if (reset) {
        _favorites.clear();
        _favoritesCursor = null;
        _favoritesHasMore = true;
      }
    });
    try {
      final page = await service.loadFavoriteCharacters(
        cursor: reset ? null : _favoritesCursor,
      );
      if (!isCurrent()) return;
      _updateFavorites(() {
        appendCharacterPage(_favorites, page.items, (item) => item.malId);
        _favoritesCursor = page.cursor;
        _favoritesHasMore = page.hasMore;
        _favoritesLoading = false;
      });
    } catch (error) {
      if (!isCurrent()) return;
      _updateFavorites(() {
        _favoritesError = error;
        _favoritesLoading = false;
      });
    }
  }

  Future<void> _refreshVisible() async {
    if (_tabs?.index == 1) {
      await _loadFavorites(reset: true);
      return;
    }
    if (_activeQuery.isNotEmpty) {
      await _search(_activeQuery);
      return;
    }
    await _loadCatalog(reset: true);
  }

  void _openCharacter(AnimeWitcherCharacterHit character) {
    Navigator.of(context).push(
      CardFlight.route<void>(
        builder: (_) => CharacterDetailsScreen(
          characterId: character.id,
          initialName: character.name,
          initialImageUrl: character.imageUrl,
        ),
      ),
    );
  }

  String _catalogErrorMessage(BuildContext context, Object error) {
    if (error is AnimeWitcherSearchDisabledException) {
      return error.message.isEmpty || error.message == 'لا يوجد بيانات'
          ? appText(
              context,
              english: 'No data available',
              arabic: 'لا يوجد بيانات',
            )
          : error.message;
    }
    return appText(
      context,
      english: 'Could not load characters',
      arabic: 'تعذر تحميل الشخصيات',
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget._popularTitle case final title?) {
      final header = AppPageAppBar.fittingTitle(
        context,
        title: title,
        paneWidth: MediaQuery.sizeOf(context).width,
        canPop: ModalRoute.canPopOf(context) ?? false,
      );
      return Scaffold(
        extendBodyBehindAppBar: true,
        appBar: header,
        body: Padding(
          padding: EdgeInsets.only(
            top:
                MediaQuery.paddingOf(context).top + header.preferredSize.height,
          ),
          child: ValueListenableBuilder<int>(
            valueListenable: _popularCatalogChanges,
            builder: (context, _, _) => _buildCatalogTab(context),
          ),
        ),
      );
    }
    ref.listen<int>(accountDataRevisionProvider, (previous, next) {
      if (previous == next) return;
      unawaited(_loadFavorites(reset: true));
    });

    if (widget.favoritesOnly && widget.embedded) {
      return _buildFavoritesPane();
    }
    final title = widget.favoritesOnly
        ? appText(
            context,
            english: 'Favorite Characters',
            arabic: 'الشخصيات المفضلة',
          )
        : appText(context, english: 'Characters', arabic: 'الشخصيات');
    final embedded = MorePaneScope.of(context);
    final headerTop = appPageHeaderContentTopInset(context);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppPageAppBar(
        title: title,
        canPop: !embedded && Navigator.of(context).canPop(),
        onBack: () => Navigator.of(context).pop(),
      ),
      body: Padding(
        padding: EdgeInsets.only(top: headerTop),
        child: widget.favoritesOnly
            ? _buildFavoritesPane()
            : Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    child: _CharacterSearchBar(
                      controller: _searchController,
                      focusNode: _searchFocusNode,
                      searching: _searching,
                      hintText: appText(
                        context,
                        english: 'Search characters',
                        arabic: 'من الذي ترغب بالبحث عنه؟',
                      ),
                      onChanged: _onSearchChanged,
                      onSubmitted: (value) {
                        _searchDebounceTimer?.cancel();
                        unawaited(_applySearch(value));
                      },
                      onClear: () {
                        _searchController.clear();
                        _searchDebounceTimer?.cancel();
                        unawaited(_applySearch(''));
                        _searchFocusNode.requestFocus();
                      },
                    ),
                  ),
                  FilterStyleTabBar(
                    controller: _tabController,
                    isScrollable: false,
                    tabs: [
                      FilterStyleTab(
                        label: appText(
                          context,
                          english: 'Characters',
                          arabic: 'الشخصيات',
                        ),
                        icon: Icons.groups_rounded,
                      ),
                      FilterStyleTab(
                        label: appText(
                          context,
                          english: 'Favorites',
                          arabic: 'المفضلة',
                        ),
                        icon: Icons.favorite_rounded,
                      ),
                    ],
                  ),
                  Expanded(
                    child: TabBarView(
                      controller: _tabController,
                      children: [
                        _buildCatalogTab(context),
                        _buildFavoritesPane(),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildCatalogTab(BuildContext context) {
    if (_catalog.isEmpty && _catalogLoading) {
      return const AnimeCatalogShimmer(characterCaptionSpace: true);
    }
    if (_catalog.isEmpty && _catalogError != null) {
      return _CharactersStatus(
        message: _catalogErrorMessage(context, _catalogError!),
        icon: Icons.cloud_off_rounded,
        onRetry: _refreshVisible,
      );
    }
    if (_catalog.isEmpty) {
      return _CharactersStatus(
        message: _activeQuery.isEmpty
            ? appText(
                context,
                english: 'No data available',
                arabic: 'لا يوجد بيانات',
              )
            : appText(context, english: 'No results', arabic: 'لا توجد نتائج'),
        icon: _activeQuery.isEmpty
            ? Icons.person_off_rounded
            : Icons.search_off_rounded,
        onRetry: _activeQuery.isEmpty ? _refreshVisible : null,
      );
    }

    final extra = _catalogLoading && _activeQuery.isEmpty
        ? AnimeCatalogShimmer.loadMoreCount
        : 0;
    return _buildCharacterGrid(
      context,
      controller: _catalogController,
      onRefresh: _refreshVisible,
      itemCount: _catalog.length + extra,
      itemBuilder: (context, index) {
        if (index >= _catalog.length) {
          return const AnimePosterShimmer(characterCaptionSpace: true);
        }
        final character = _catalog[index];
        return CharacterPosterCard(
          key: ValueKey('catalog-${character.id}'),
          character: character,
          onTap: () => _openCharacter(character),
        );
      },
    );
  }

  Widget _buildFavoritesPane() {
    // Keep the screen's account subscription even when its favorite pane
    // is not mounted. A session change must still take the original route
    // rebuild path. While account state is unsettled, re-read the service
    // fallback on each favorite-only update, just as a root rebuild did.
    final signedIn = ref.watch(
      animeWitcherAccountControllerProvider.select(
        (state) => state.asData?.value.isSignedIn,
      ),
    );
    return ValueListenableBuilder<int>(
      valueListenable: _favoriteChanges,
      builder: (context, _, _) => _buildFavoritesTab(
        context,
        signedIn ?? ref.read(animeWitcherAccountServiceProvider).isSignedIn,
      ),
    );
  }

  Widget _buildFavoritesTab(BuildContext context, bool signedIn) {
    if (!signedIn) {
      return _CharactersStatus(
        message: appText(
          context,
          english: 'Sign in required',
          arabic: 'يجب تسجيل الدخول',
        ),
        icon: Icons.lock_outline_rounded,
        actionLabel: appText(
          context,
          english: 'Sign In',
          arabic: 'تسجيل الدخول',
        ),
        onRetry: () async {
          await openAccountScreen(this.context);
          if (mounted) await _loadFavorites(reset: true);
        },
      );
    }
    if (_favorites.isEmpty && _favoritesLoading) {
      return const AnimeCatalogShimmer(characterCaptionSpace: true);
    }
    if (_favorites.isEmpty && _favoritesError != null) {
      return _CharactersStatus(
        message: appText(
          context,
          english: 'Could not load favorite characters',
          arabic: 'تعذر تحميل الشخصيات المفضلة',
        ),
        icon: Icons.cloud_off_rounded,
        onRetry: () => _loadFavorites(reset: true),
      );
    }
    if (_favorites.isEmpty) {
      return _CharactersStatus(
        message: appText(
          context,
          english: 'No favorite characters',
          arabic: 'لا توجد شخصيات في المفضلة',
        ),
        icon: Icons.favorite_border_rounded,
      );
    }

    final extra = _favoritesLoading ? AnimeCatalogShimmer.loadMoreCount : 0;
    return _buildCharacterGrid(
      context,
      controller: _favoritesController,
      onRefresh: () => _loadFavorites(reset: true),
      itemCount: _favorites.length + extra,
      itemBuilder: (context, index) {
        if (index >= _favorites.length) {
          return const AnimePosterShimmer(characterCaptionSpace: true);
        }
        final favorite = _favorites[index];
        return CharacterPosterCard(
          key: ValueKey('fav-${favorite.malId}'),
          character: favorite.asHit,
          onTap: () => _openCharacter(favorite.asHit),
        );
      },
    );
  }

  Widget _buildCharacterGrid(
    BuildContext context, {
    required ScrollController controller,
    required RefreshCallback onRefresh,
    required int itemCount,
    required IndexedWidgetBuilder itemBuilder,
  }) {
    final sidePadding = MultimediaCardLayout.catalogGridHorizontalPadding(
      context,
    );
    return MouseDragRefreshIndicator(
      onRefresh: onRefresh,
      child: CatalogDirection(
        child: GridView.builder(
          controller: controller,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(sidePadding, 16, sidePadding, 110),
          gridDelegate: MultimediaCardLayout.characterCatalogGridDelegate(
            context,
            horizontalPadding: sidePadding,
          ),
          itemCount: itemCount,
          itemBuilder: itemBuilder,
        ),
      ),
    );
  }
}

class _CharacterSearchBar extends StatelessWidget {
  const _CharacterSearchBar({
    required this.controller,
    required this.focusNode,
    required this.searching,
    required this.hintText,
    required this.onChanged,
    required this.onSubmitted,
    required this.onClear,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool searching;
  final String hintText;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return _CharacterEditorChrome(
      controller: controller,
      fallback: appUsesEnglish(context)
          ? TextDirection.ltr
          : TextDirection.rtl,
      builder: (context, chrome) {
        Widget? suffix;
        if (searching) {
          suffix = Padding(
            padding: const EdgeInsets.all(14),
            child: SizedBox(
              width: 20,
              height: 20,
              child: AppLoadingIndicator(
                color: theme.colorScheme.primary,
                constraints: BoxConstraints.tight(const Size(20, 20)),
              ),
            ),
          );
        } else if (chrome.hasText) {
          suffix = IconButton(
            tooltip: appText(context, english: 'Clear', arabic: 'مسح'),
            icon: Icon(
              Icons.clear_rounded,
              size: 18,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            onPressed: onClear,
          );
        }
        return Container(
          height: 48,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            color: theme.colorScheme.surfaceContainerHighest.withValues(
              alpha: 0.92,
            ),
            border: Border.all(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.12)
                  : theme.colorScheme.outlineVariant,
              width: 1.2,
            ),
          ),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              textInputAction: TextInputAction.search,
              onChanged: onChanged,
              onSubmitted: onSubmitted,
              textDirection: chrome.direction,
              textAlign: TextAlign.start,
              textAlignVertical: TextAlignVertical.center,
              style: TextStyle(
                fontSize: 14,
                color: theme.colorScheme.onSurface,
              ),
              decoration: InputDecoration(
                hintText: hintText,
                hintStyle: TextStyle(
                  fontSize: 13,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                border: InputBorder.none,
                focusedBorder: InputBorder.none,
                enabledBorder: InputBorder.none,
                filled: false,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 15,
                ),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  size: 20,
                  color: theme.colorScheme.primary,
                ),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 46,
                  minHeight: 48,
                ),
                suffixIcon: suffix,
                suffixIconConstraints: const BoxConstraints(
                  minWidth: 46,
                  minHeight: 48,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

typedef _CharacterEditorPresentation = ({
  TextDirection direction,
  bool hasText,
});

/// The native TextField already listens to its own controller for text,
/// selection and composing updates. Its surrounding configuration only
/// changes when the paragraph direction or the clear action changes.
class _CharacterEditorChrome extends StatefulWidget {
  const _CharacterEditorChrome({
    required this.controller,
    required this.fallback,
    required this.builder,
  });

  final TextEditingController controller;
  final TextDirection fallback;
  final Widget Function(BuildContext, _CharacterEditorPresentation) builder;

  @override
  State<_CharacterEditorChrome> createState() => _CharacterEditorChromeState();
}

class _CharacterEditorChromeState extends State<_CharacterEditorChrome> {
  late String _lastText;
  late _CharacterEditorPresentation _presentation;

  _CharacterEditorPresentation _project(String text) => (
    direction: searchTextDirection(text, fallback: widget.fallback),
    hasText: text.isNotEmpty,
  );

  @override
  void initState() {
    super.initState();
    _lastText = widget.controller.value.text;
    _presentation = _project(_lastText);
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant _CharacterEditorChrome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
    // Parent updates keep their original theme, locale, pending and callback
    // rebuilds even when the draft text has not changed.
    _lastText = widget.controller.value.text;
    _presentation = _project(_lastText);
  }

  void _changed() {
    final text = widget.controller.value.text;
    if (_lastText == text) return;
    _lastText = text;
    final next = _project(text);
    if (next != _presentation) setState(() => _presentation = next);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _presentation);
}

class _CharactersStatus extends StatelessWidget {
  const _CharactersStatus({
    required this.message,
    required this.icon,
    this.onRetry,
    this.actionLabel,
  });

  final String message;
  final IconData icon;
  final Future<void> Function()? onRetry;
  final String? actionLabel;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 42),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            if (onRetry != null) ...[
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: () => onRetry!(),
                icon: const Icon(Icons.refresh_rounded),
                label: Text(
                  actionLabel ??
                      appText(
                        context,
                        english: 'Retry',
                        arabic: 'إعادة المحاولة',
                      ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
