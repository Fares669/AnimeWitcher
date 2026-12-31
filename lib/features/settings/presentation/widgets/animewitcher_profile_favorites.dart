part of '../animewitcher_profile_screen.dart';

String _favoritesTitle(BuildContext context) =>
    appText(context, english: 'Favorites', arabic: 'المفضلة');

String _noFavorites(BuildContext context) => appText(
  context,
  english: 'No favorite titles yet',
  arabic: 'لا توجد أعمال في المفضلة',
);

String _favoritesLoadError(BuildContext context) => appText(
  context,
  english: 'Could not load favorites',
  arabic: 'تعذر تحميل المفضلة',
);

class _ProfileFavoritesLoading extends StatelessWidget {
  const _ProfileFavoritesLoading();

  @override
  Widget build(BuildContext context) => _ProfilePanel(
    title: _favoritesTitle(context),
    icon: Icons.favorite_border_rounded,
    children: const [_FavoritesRailSkeleton()],
  );
}

class _ProfileFavorites extends ConsumerWidget {
  const _ProfileFavorites({
    required this.profileId,
    required this.isVisible,
  });

  final String profileId;
  final bool isVisible;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final title = _favoritesTitle(context);
    if (!isVisible) return _privateFavorites(context, title);

    // The profile is a bounded first-page preview. All further reads belong
    // to the separate catalogue, not to a constantly growing horizontal rail.
    return _ProfilePages<MultimediaItem, FirestoreDocument>(
      key: ValueKey(profileId),
      fetch: (cursor) async {
        final page = await ref
            .read(animeWitcherAccountServiceProvider)
            .loadPublicProfileFavorites(profileId, cursor: cursor);
        return (items: page.items, cursor: page.cursor, hasMore: page.hasMore);
      },
      identity: multimediaCardFlightIdentity,
      builder: (context, page) {
        if (page.isPrivate) return _privateFavorites(context, title);
        final canViewAll =
            !page.loading &&
            page.error == null &&
            (page.items.isNotEmpty || page.hasMore);
        return _ProfilePanel(
          title: title,
          icon: Icons.favorite_border_rounded,
          action: !canViewAll
              ? null
              : HomeViewAllButton(
                  key: const ValueKey('profile-favorites-view-all'),
                  section: title,
                  onTap: () => unawaited(() async {
                    await Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => _ProfileFavoritesScreen(
                          profileId: profileId,
                          onDenied: page.dropRows,
                        ),
                      ),
                    );
                    // Access may have changed while viewing the collection.
                    // Refresh the old preview on return, not a stale cursor.
                    if (page.mounted && !page.isPrivate) await page.refresh();
                  }()),
                ),
          children: [
            if (page.items.isNotEmpty)
              _FavoritesRail(profileId: profileId, items: page.items)
            else if (!page.loading && page.error == null && !page.hasMore)
              _ProfileMessage(
                icon: Icons.bookmark_border_rounded,
                title: _noFavorites(context),
              )
            else if (!page.loading && page.error == null)
              _ProfileMessage(
                icon: Icons.bookmarks_outlined,
                title: appText(
                  context,
                  english: 'Open the complete collection for more titles.',
                  arabic: 'افتح القائمة الكاملة لمشاهدة المزيد من الأعمال.',
                ),
              ),
            if (page.loading) const _FavoritesRailSkeleton(),
            if (page.error != null)
              _ProfileMessage(
                icon: Icons.cloud_off_outlined,
                title: _favoritesLoadError(context),
                action: TextButton(
                  onPressed: () => unawaited(page.refresh()),
                  child: Text(_retryLabel(context)),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _privateFavorites(BuildContext context, String title) =>
      _ProfileSurface(
        child: ListTile(
          leading: Icon(
            Icons.lock_outline_rounded,
            color: Theme.of(context).colorScheme.primary,
          ),
          title: Text(title),
          subtitle: Text(_privateLabel(context)),
        ),
      );
}

double _favoritesRailHeight(BuildContext context, double width) =>
    width * 1.5 + MultimediaCardLayout.animeCaptionExtent(context) + 8;

class _FavoritesRailSkeleton extends StatelessWidget {
  const _FavoritesRailSkeleton();

  @override
  Widget build(BuildContext context) {
    final width = MultimediaCardLayout.cardWidth(context, isPortrait: true);
    const gap = 10.0;
    return SizedBox(
      key: const ValueKey('profile-favorites-skeleton'),
      height: _favoritesRailHeight(context, width),
      child: LayoutBuilder(
        builder: (context, bounds) {
          final slots = (bounds.maxWidth / (width + gap))
              .ceil()
              .clamp(1, 8)
              .toInt();
          final railWidth = (slots * (width + gap)).toDouble();
          return ClipRect(
            child: OverflowBox(
              alignment: AlignmentDirectional.centerStart,
              minWidth: railWidth,
              maxWidth: railWidth,
              child: Row(
                children: [
                  for (var i = 0; i < slots; i++)
                    SizedBox(
                      width: width + gap,
                      child: const Padding(
                        padding: EdgeInsetsDirectional.only(end: gap),
                        child: AnimePosterShimmer(),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _FavoritesRail extends StatelessWidget {
  const _FavoritesRail({required this.profileId, required this.items});

  final String profileId;
  final List<MultimediaItem> items;

  @override
  Widget build(BuildContext context) {
    final width = MultimediaCardLayout.cardWidth(context, isPortrait: true);
    const gap = 10.0;
    return SizedBox(
      height: _favoritesRailHeight(context, width),
      child: HomeShelfRail<MultimediaItem>(
        items: items,
        identity: multimediaCardFlightIdentity,
        stride: width + gap,
        gap: gap,
        inset: 0,
        itemBuilder: (context, index) {
          final item = items[index];
          return Padding(
            padding: const EdgeInsetsDirectional.only(end: gap),
            child: MultimediaCard.fromItem(
              item: item,
              heroTag: heroTagWithUrl('user-favorites/$profileId', item, index),
              onTap: () => unawaited(item.openCatalogDetails(context)),
            ),
          );
        },
      ),
    );
  }
}

/// Same shell and portrait catalogue as Home View All. It owns its cursor
/// rather than borrowing a prior viewer's preview, and always asks the
/// authorized account service to recheck visibility before each page.
class _ProfileFavoritesScreen extends ConsumerWidget {
  const _ProfileFavoritesScreen({
    required this.profileId,
    required this.onDenied,
  });

  final String profileId;
  final ValueChanged<Object> onDenied;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final viewer = ref.watch(
      animeWitcherAccountControllerProvider.select((value) {
        final profile = value.asData?.value.profile;
        return (
          loading: value.isLoading,
          uid: profile?.uid,
          documentId: profile?.documentId,
          hideEcchi: profile?.privacySettings.hideEcchiAnime,
        );
      }),
    );
    if (viewer.loading) {
      return _favoritesCatalogShell(
        context,
        builder: (context, inset) => CatalogBody(
          topInset: inset,
          itemCount: 0,
          isLoading: true,
          itemBuilder: (_, _) => const SizedBox.shrink(),
        ),
      );
    }
    final service = ref.watch(animeWitcherAccountServiceProvider);
    return _ProfileFavoritesCatalog(
      key: ValueKey((profileId, viewer, service)),
      profileId: profileId,
      service: service,
      onDenied: onDenied,
    );
  }
}

Widget _favoritesCatalogShell(
  BuildContext context, {
  required Widget Function(BuildContext, double) builder,
}) => CatalogPage(
  title: _favoritesTitle(context),
  adaptiveHeader: true,
  fitHeaderTitle: MediaQuery.textScalerOf(context).scale(16) > 21,
  onBack: () => Navigator.of(context).maybePop(),
  background: DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Theme.of(context).scaffoldBackgroundColor.withValues(alpha: 0.8),
          Theme.of(context).scaffoldBackgroundColor,
        ],
        stops: const [0, 0.3],
      ),
    ),
    child: const SizedBox.expand(),
  ),
  builder: builder,
);

class _ProfileFavoritesCatalog extends StatefulWidget {
  const _ProfileFavoritesCatalog({
    super.key,
    required this.profileId,
    required this.service,
    required this.onDenied,
  });

  final String profileId;
  final AnimeWitcherAccountService service;
  final ValueChanged<Object> onDenied;

  @override
  State<_ProfileFavoritesCatalog> createState() =>
      _ProfileFavoritesCatalogState();
}

class _ProfileFavoritesCatalogState extends State<_ProfileFavoritesCatalog> {
  final _scroll = ScrollController();
  final _items = <MultimediaItem>[];
  final _seen = <String>{};
  final _seenCursors = <String>{};
  FirestoreDocument? _cursor;
  bool _hasMore = true;
  bool _loading = true;
  Object? _error;
  int _generation = 0;
  int _emptyPages = 0;
  bool _observingScroll = false;

  // A sparse page can consist entirely of missing/filtered or duplicate
  // catalogue IDs. Fill a small run of those, then let an explicit
  // continuation advance from the same cursor. Never exhaust the whole
  // collection in pursuit of one visible card.
  bool get _paused => _emptyPages >= 3 && _hasMore;

  bool get _private => switch (_error) {
    AnimeWitcherAccountException(:final code) => code == 'profile-section-private',
    _ => false,
  };

  bool get _acceptsScrollDemand =>
      mounted && !_loading && _hasMore && !_paused && _error == null;

  void _syncScrollObservation() {
    final observe = _acceptsScrollDemand;
    if (observe == _observingScroll) return;
    _observingScroll = observe;
    // An automatic scroll cannot advance a held, sparse-paused, exhausted
    // or failed catalogue. Direct fill and explicit retry remain independent.
    if (observe) {
      _scroll.addListener(_onScroll);
    } else {
      _scroll.removeListener(_onScroll);
    }
  }

  @override
  void initState() {
    super.initState();
    unawaited(_load(reset: true));
  }

  Future<void> _load({bool reset = false}) async {
    if (!reset && (_loading || !_hasMore || _error != null)) return;
    final generation = ++_generation;
    setState(() {
      if (reset) {
        _items.clear();
        _seen.clear();
        _seenCursors.clear();
        _cursor = null;
        _emptyPages = 0;
        _hasMore = true;
      }
      _loading = true;
      _error = null;
    });
    _syncScrollObservation();

    try {
      final previous = _cursor;
      final page = await widget.service.loadPublicProfileFavorites(
        widget.profileId,
        cursor: previous,
      );
      if (!mounted || generation != _generation) return;
      if (page.hasMore &&
          (page.cursor == null || _seenCursors.contains(page.cursor!.path))) {
        throw const FormatException('Favorites cursor did not advance');
      }
      setState(() {
        final count = _items.length;
        for (final item in page.items) {
          if (_seen.add(item.url)) _items.add(item);
        }
        _emptyPages = count == _items.length ? _emptyPages + 1 : 0;
        _cursor = page.cursor;
        if (_cursor case final cursor?) _seenCursors.add(cursor.path);
        _hasMore = page.hasMore;
        _loading = false;
      });
      _syncScrollObservation();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && generation == _generation) _fillViewport();
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        // Best-effort old rows are not a grant of ongoing access. Clear them
        // immediately if any requested page cannot re-establish visibility.
        _items.clear();
        _seen.clear();
        _seenCursors.clear();
        _cursor = null;
        _hasMore = false;
        _emptyPages = 0;
        _loading = false;
        _error = error;
      });
      _syncScrollObservation();
      if (_private) widget.onDenied(error);
    }
  }

  void _fillViewport({bool emptySpaceOnly = false}) {
    if (!_acceptsScrollDemand) return;
    if (!_scroll.hasClients ||
        (emptySpaceOnly
            ? _scroll.position.maxScrollExtent <= 0
            : _scroll.position.extentAfter <= 500)) {
      unawaited(_load());
    }
  }

  void _onScroll() {
    if (_scroll.hasClients && _scroll.position.extentAfter <= 500) {
      _fillViewport();
    }
  }

  void _continueSparse() {
    if (_loading || !_hasMore) return;
    setState(() => _emptyPages = 0);
    unawaited(_load());
    _syncScrollObservation();
  }

  @override
  void dispose() {
    _generation++;
    if (_observingScroll) _scroll.removeListener(_onScroll);
    _observingScroll = false;
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _favoritesCatalogShell(
    context,
    builder: (context, inset) {
      final isDesktop = context.isDesktop;
      final private = _private;
      final sparseEmpty = _paused && _items.isEmpty;
      final loading = _loading ||
          (_items.isEmpty && _hasMore && !_paused && _error == null);
      final footer = _loading
          ? CatalogFooter.loading
          : _paused && _items.isNotEmpty
          ? CatalogFooter.continuation
          : CatalogFooter.none;
      return NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 &&
              notification.metrics.axis == Axis.vertical) {
            // Metrics can change during layout; defer the next page to avoid
            // mutating the catalogue while that grid is being constructed.
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _fillViewport(emptySpaceOnly: true);
            });
          }
          return false;
        },
        child: SafeArea(
          top: false,
          bottom: false,
          child: CatalogBody(
            key: const ValueKey('profile-favorites-catalog'),
            topInset: inset,
            isLoading: loading,
            itemCount: _items.length,
            scrollController: _scroll,
            onRefresh: private ? null : () => _load(reset: true),
            errorMessage: _error != null && !private
                ? _favoritesLoadError(context)
                : null,
            onRetry: () => _load(reset: true),
            emptyWidget: private
                ? _ProfileMessage(
                    icon: Icons.lock_outline_rounded,
                    title: _privateLabel(context),
                  )
                : sparseEmpty
                ? _ProfileMessage(
                    icon: Icons.bookmarks_outlined,
                    title: appText(
                      context,
                      english: 'No visible titles in these pages.',
                      arabic: 'لم تظهر أعمال في هذه الصفحات.',
                    ),
                    action: TextButton(
                      onPressed: _continueSparse,
                      child: Text(_moreLabel(context)),
                    ),
                  )
                : null,
            emptyMessage: !_hasMore && _error == null
                ? _noFavorites(context)
                : null,
            footer: footer,
            footerBuilder: footer == CatalogFooter.continuation
                ? (context, _) => IconButton(
                    onPressed: _continueSparse,
                    icon: const Icon(Icons.more_horiz_rounded),
                    tooltip: _moreLabel(context),
                  )
                : null,
            isPortrait: true,
            maxCrossAxisExtent: isDesktop ? 240 : 150,
            childAspectRatio: MultimediaCardLayout.gridAspectRatio(
              isPortrait: true,
              isDesktop: isDesktop,
            ),
            horizontalPadding:
                MultimediaCardLayout.catalogGridHorizontalPadding(context),
            crossAxisSpacing:
                MultimediaCardLayout.catalogGridCrossAxisSpacing(context),
            mainAxisSpacing:
                MultimediaCardLayout.catalogGridMainAxisSpacing(context),
            handsetPortraitColumns:
                MultimediaCardLayout.handsetPortraitGridColumns,
            bottomPadding: 16,
            itemBuilder: (context, index) {
              final item = _items[index];
              return MultimediaCard.fromItem(
                key: ValueKey(multimediaCardFlightIdentity(item)),
                item: item,
                isPortrait: true,
                heroTag: heroTagWithId(
                  'profile-favorites-all/${widget.profileId}',
                  item,
                  index,
                ),
                onTap: () => unawaited(item.openCatalogDetails(context)),
              );
            },
          ),
        ),
      );
    },
  );
}
