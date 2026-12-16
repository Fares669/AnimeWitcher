import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/account_providers.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/router/app_router.dart';
import '../../../../core/storage/library_category.dart';
import '../../../../core/utils/layout_constants.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../core/utils/responsive_breakpoints.dart';
import '../../../../shared/widgets/catalog_direction.dart';
import '../../../../shared/widgets/anime_catalog_shimmer.dart';
import '../../../../shared/widgets/multimedia_card.dart';
import '../../../../shared/widgets/recoverable_network_state.dart';
import '../../../settings/presentation/account_screen.dart';
import '../library_auth.dart';
import '../library_bulk_removal.dart';
import '../library_lists.dart';
import '../library_provider.dart';
import '../library_media_kind.dart';

import '../library_state.dart';
import 'library_selection_pane.dart';

class BookmarksTab extends ConsumerStatefulWidget {
  const BookmarksTab({super.key, this.sort});

  /// The order from the library's filter; the stored order when null.
  final LibrarySort? sort;

  @override
  ConsumerState<BookmarksTab> createState() => _BookmarksTabState();
}

class _BookmarksTabState extends ConsumerState<BookmarksTab>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final libraryState = ref.watch(libraryProvider);
    final page = ref
        .read(libraryProvider.notifier)
        .pageInfo(libraryState.mediaKind, libraryState.category);
    if (libraryState is LibraryEmpty && page.loadFailed) {
      return LibraryShelfNetworkError(
        mediaKind: libraryState.mediaKind,
        category: libraryState.category,
      );
    }
    final content = switch (libraryState) {
      LibraryLoading() => const AnimeCatalogShimmer(),
      LibraryError(message: final msg) => Center(child: Text(msg)),
      LibraryEmpty() =>
        page.hasMore
            ? LibraryItemsGrid(
                items: const [],
                heroPrefix:
                    'lib_bookmark_${libraryState.mediaKind.storageKey}_${libraryState.category.storageKey}',
                totalCount: page.total,
                hasMore: true,
                loadingMore: page.loading,
                loadFailed: page.loadFailed,
                onLoadMore: () => ref
                    .read(libraryProvider.notifier)
                    .loadNextPage(
                      mediaKind: libraryState.mediaKind,
                      category: libraryState.category,
                    ),
              )
            : LibraryEmptyState(mediaKind: libraryState.mediaKind),
      LibrarySuccess(items: final items) => LibraryItemsGrid(
        items: widget.sort == null
            ? items
            : sortLibraryItems(items, widget.sort!),
        heroPrefix:
            'lib_bookmark_${libraryState.mediaKind.storageKey}_${libraryState.category.storageKey}',
        selectionTarget: (libraryState.mediaKind, libraryState.category),
        totalCount: page.total,
        hasMore: page.hasMore,
        loadingMore: page.loading,
        loadFailed: page.loadFailed,
        onLoadMore: () => ref
            .read(libraryProvider.notifier)
            .loadNextPage(
              mediaKind: libraryState.mediaKind,
              category: libraryState.category,
            ),
      ),
    };
    return content;
  }
}

/// Match Search's offline panel without replacing the Library's navigation.
class LibraryShelfNetworkError extends ConsumerWidget {
  const LibraryShelfNetworkError({
    super.key,
    required this.mediaKind,
    required this.category,
  });

  final LibraryMediaKind mediaKind;
  final LibraryCategory category;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Builder(
    // The outer consumer can be reused as the selected category changes.
    // Retire the exact commands as well as the previous busy indicator.
    key: ValueKey((mediaKind, category)),
    builder: (owner) => RecoverableNetworkState(
      onRetry: () async {
        if (!libraryControlsActive(owner)) return;
        await ref
            .read(libraryProvider.notifier)
            .refreshVisibleFromServer(mediaKind: mediaKind, category: category);
      },
      onOpenDownloads: () {
        if (libraryControlsActive(owner)) const DownloadsRoute().go(owner);
      },
    ),
  );
}

/// Opens [item] on its own details page, anime or manga.
void openLibraryItem(BuildContext context, MultimediaItem item) {
  if (item.contentType == MultimediaContentType.manga) {
    MangaDetailsRoute($extra: MangaDetailsRouteExtra(item: item))
        .push<void>(context);
    return;
  }
  item.openDetails(context);
}

/// The library's poster grid. [labels], when given, names the list each
/// title came from in a tag on its poster, as the phone's search does.
class LibraryItemsGrid extends StatelessWidget {
  const LibraryItemsGrid({
    super.key,
    required this.items,
    this.labels,
    this.scrollHeader,
    this.heroPrefix = 'lib_bookmark',
    this.onLongPress,
    this.selectionTarget,
    this.selectionActive = true,
    this.totalCount,
    this.hasMore = false,
    this.loadingMore = false,
    this.loadFailed = false,
    this.onLoadMore,
  });

  final List<MultimediaItem> items;
  final List<String>? labels;

  /// Context for these results that shares their scrollable viewport.
  final Widget? scrollHeader;
  final String heroPrefix;
  final void Function(MultimediaItem item)? onLongPress;
  final (LibraryMediaKind, LibraryCategory)? selectionTarget;
  final bool selectionActive;
  final int? totalCount;
  final bool hasMore;
  final bool loadingMore;
  final bool loadFailed;
  final Future<void> Function()? onLoadMore;

  @override
  Widget build(BuildContext context) {
    final target = selectionTarget;
    if (target == null) return _buildGrid(context, null);
    final (kind, category) = target;
    return LibrarySelectionPane<LibraryBulkRemovalOwner>(
      key: ValueKey(target),
      items: items,
      scopeLabel: libraryCategoryLabel(context, category, kind),
      hasUnloadedItems: hasMore,
      isActive: selectionActive,
      captureOwner: (bulk) => bulk.captureOwner(),
      isCurrentOwner: (bulk, owner) => bulk.isCurrentOwner(owner),
      onRemove: (bulk, owner, selected) => bulk.removeFromShelf(
        owner,
        kind: kind,
        category: category,
        items: selected,
      ),
      builder: (controls) => _buildGrid(context, controls),
    );
  }

  Widget _buildGrid(BuildContext context, LibrarySelectionControls? controls) {
    final isDesktop = context.isDesktop;
    final gridHorizontalPadding =
        MultimediaCardLayout.catalogGridHorizontalPadding(context);
    // Poster *width* budget per column, the same the other grids use.
    final double maxCardWidth = isDesktop ? 240.0 : 150.0;
    final colors = Theme.of(context).colorScheme;

    final canLoadMore =
        hasMore && (totalCount == null || items.length < totalCount!);
    return _ShelfPager(
      key: ValueKey(heroPrefix),
      loadedCount: items.length,
      hasMore: canLoadMore,
      loading: loadingMore,
      failed: loadFailed,
      onLoadMore: onLoadMore,
      grid: (pager) {
        if (items.isEmpty && loadingMore && canLoadMore) {
          return const AnimeCatalogShimmer();
        }
        // Unlike the poster thumbnails, an enlarged action needs a fluid
        // height and the width of the shelf. Keep one lazy grid and scroll
        // identity through all page states, including loading skeletons.
        final largeType = MediaQuery.textScalerOf(context).scale(14) >= 18;
        final footerBelow = largeType && canLoadMore && !loadingMore;
        final usesSlivers = largeType || scrollHeader != null;
        pager._prepareLayoutFocus(usesSlivers);
        final scrollKey = PageStorageKey<String>('library-scroll-$heroPrefix');
        final padding = EdgeInsets.fromLTRB(
          gridHorizontalPadding,
          LayoutConstants.spacingMd,
          gridHorizontalPadding,
          100,
        );
        final gridDelegate = ResponsiveBreakpoints.animeGridDelegate(
          context,
          maxCrossAxisExtent: maxCardWidth,
          childAspectRatio: MultimediaCardLayout.gridAspectRatio(
            isPortrait: true,
            isDesktop: isDesktop,
          ),
          crossAxisSpacing: MultimediaCardLayout.catalogGridCrossAxisSpacing(
            context,
          ),
          mainAxisSpacing: MultimediaCardLayout.catalogGridMainAxisSpacing(
            context,
          ),
          handsetPortraitCrossAxisCount:
              MultimediaCardLayout.handsetPortraitGridColumns,
          horizontalPadding: gridHorizontalPadding,
        );
        Map<String, int>? posterIndices;
        final children = SliverChildBuilderDelegate(
          (context, index) {
            if (index >= items.length) {
              return Center(
                key: ValueKey<String>(
                  'library-lazy-loading-${index - items.length}',
                ),
                child: loadingMore
                    ? const AnimePosterShimmer()
                    : pager.footer(totalCount),
              );
            }
            final item = items[index];
            final key = ValueKey(item.url);
            final label = labels?[index];
            final selection = controls?.stateFor(item);
            final card = MultimediaCard.fromItem(
              key: label == null ? key : null,
              item: item,
              heroTag: heroTagWithUrl(heroPrefix, item, index),
              focusNode: pager._focusForPoster(item.url),
              selection: selection,
              onTap: selection == null
                  ? () => openLibraryItem(context, item)
                  : () => controls!.toggle(item),
              onLongPress: controls != null
                  ? () => controls.toggle(item)
                  : onLongPress == null
                  ? null
                  : () => onLongPress!(item),
            );
            if (label == null) return card;
            return Stack(
              key: key,
              children: [
                Positioned.fill(child: card),
                PositionedDirectional(
                  top: 6,
                  start: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surface.withValues(alpha: 0.86),
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: colors.primary,
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
          childCount:
              items.length +
              (!canLoadMore || footerBelow
                  ? 0
                  : loadingMore
                  ? 3
                  : 1),
          // A shelf can reorder while its details route is open. Preserve
          // mounted poster state by URL so Back can restore keyboard focus.
          findChildIndexCallback: (key) {
            if (key is! ValueKey<String>) return null;
            return (posterIndices ??= {
              for (var index = 0; index < items.length; index++)
                items[index].url: index,
            })[key.value];
          },
        );
        return CatalogDirection(
          child: usesSlivers
              ? CustomScrollView(
                  key: scrollKey,
                  slivers: [
                    if (scrollHeader != null)
                      SliverToBoxAdapter(child: scrollHeader),
                    SliverPadding(
                      padding: footerBelow
                          ? padding.copyWith(bottom: LayoutConstants.spacingSm)
                          : padding,
                      sliver: SliverGrid(
                        gridDelegate: gridDelegate,
                        delegate: children,
                      ),
                    ),
                    if (footerBelow)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: padding.copyWith(top: 0),
                          child: Center(
                            key: const ValueKey('library-lazy-loading-0'),
                            child: pager.footer(totalCount),
                          ),
                        ),
                      ),
                  ],
                )
              : GridView.custom(
                  key: scrollKey,
                  padding: padding,
                  gridDelegate: gridDelegate,
                  childrenDelegate: children,
                ),
        );
      },
    );
  }
}

/// Keep automatic requests, scroll updates and manual Retry on the same
/// cursor. An acknowledgement only repaints the footer, never every poster.
class _ShelfPager extends StatefulWidget {
  const _ShelfPager({
    required super.key,
    required this.loadedCount,
    required this.hasMore,
    required this.loading,
    required this.failed,
    required this.onLoadMore,
    required this.grid,
  });

  final int loadedCount;
  final bool hasMore;
  final bool loading;
  final bool failed;
  final Future<void> Function()? onLoadMore;
  final Widget Function(_ShelfPagerState) grid;

  @override
  State<_ShelfPager> createState() => _ShelfPagerState();
}

typedef _FooterStatus = ({bool pending, bool failed});

class _ShelfPagerState extends State<_ShelfPager> {
  static const _idle = (pending: false, failed: false);
  final _status = ValueNotifier<_FooterStatus>(_idle);
  int _cursor = 0;
  bool _underfilled = false;
  bool _attempted = false;
  bool? _usesSlivers;
  ({String url, FocusNode node})? _layoutFocus;
  int _layoutFocusGeneration = 0;

  FocusNode? _focusForPoster(String url) {
    final focus = _layoutFocus;
    return focus != null && focus.url == url ? focus.node : null;
  }

  void _prepareLayoutFocus(bool usesSlivers) {
    final previous = _usesSlivers;
    _usesSlivers = usesSlivers;
    if (previous == null || previous == usesSlivers) return;
    final generation = ++_layoutFocusGeneration;
    final focused = FocusManager.instance.primaryFocus;
    final origin = focused?.context;
    if (origin == null ||
        !origin.mounted ||
        !libraryControlsActive(context) ||
        origin.findAncestorStateOfType<_ShelfPagerState>() != this) {
      return;
    }
    final key = origin.findAncestorWidgetOfExactType<MultimediaCard>()?.key;
    if (key is! ValueKey<String>) return;
    final scope = focused?.nearestScope;
    // Both viewport types keep their own layout and PageStorage position.
    // Lazily lend one focus node to the same mounted poster across the switch.
    final node = _layoutFocus?.node ?? FocusNode(debugLabel: 'Library poster');
    _layoutFocus = (url: key.value, node: node);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          generation != _layoutFocusGeneration ||
          !libraryControlsActive(context)) {
        return;
      }
      final target = node.context;
      if (target == null ||
          !target.mounted ||
          !node.canRequestFocus ||
          node.nearestScope != scope ||
          target.findAncestorStateOfType<_ShelfPagerState>() != this) {
        return;
      }
      final current = FocusManager.instance.primaryFocus;
      // Do this in the frame that retired the old poster, before the queued
      // route fallback can bring up the search keyboard. Don't take an
      // already assigned unrelated control's focus.
      if (current != null &&
          current != scope &&
          current != focused &&
          current != node) {
        return;
      }
      node.requestFocus();
    });
  }

  bool get _eligible =>
      widget.hasMore &&
      !widget.loading &&
      widget.onLoadMore != null &&
      !_status.value.pending &&
      libraryControlsActive(context);

  bool get _failed => widget.failed || _status.value.failed;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _fillIfNeeded();
  }

  @override
  void didUpdateWidget(covariant _ShelfPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.loadedCount != widget.loadedCount ||
        (oldWidget.hasMore && !widget.hasMore)) {
      _cursor++;
      _attempted = false;
      _status.value = _idle;
    }
    // A newly active tab, a larger known total, or the end of a load can
    // expose a short row without changing any scroll metrics.
    _fillIfNeeded();
  }

  void _fillIfNeeded() {
    if (!_underfilled || _attempted || _failed || !_eligible) return;
    final cursor = _cursor;
    _attempted = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Flutter posts the new scroll metrics in a microtask after layout.
      // If a large page has just arrived, don't trust the previous extent.
      scheduleMicrotask(() {
        if (!mounted || cursor != _cursor) return;
        if (!_underfilled || _failed || !_eligible) {
          _attempted = false;
          return;
        }
        unawaited(_request(cursor));
      });
    });
  }

  Future<void> _request(int cursor, {bool manual = false}) async {
    if (!mounted || cursor != _cursor || !_eligible || (!manual && _failed)) {
      return;
    }
    final request = widget.onLoadMore!;
    _status.value = (pending: true, failed: _status.value.failed);
    try {
      await request();
      if (mounted && cursor == _cursor) _status.value = _idle;
    } catch (_) {
      // Keep cached cards and a local Retry, never raw provider diagnostics.
      if (mounted && cursor == _cursor) {
        _status.value = (pending: false, failed: true);
      }
    }
  }

  bool _onScroll(ScrollNotification event) {
    if (event is ScrollUpdateNotification &&
        event.depth == 0 &&
        event.metrics.axis == Axis.vertical &&
        event.metrics.extentAfter < 500 &&
        widget.hasMore &&
        !_failed &&
        _eligible) {
      unawaited(_request(_cursor));
    }
    return false;
  }

  Widget footer(int? total) {
    final cursor = _cursor;
    return ValueListenableBuilder<_FooterStatus>(
      valueListenable: _status,
      builder: (context, status, _) {
        final retry = widget.failed || status.failed;
        const loadingLabel = 'جارٍ تحميل المزيد';
        final announcement =
            widget.onLoadMore == null || !libraryControlsActive(context)
            ? null
            : status.pending
            ? loadingLabel
            : retry
            ? 'تعذّر تحميل المزيد'
            : null;
        return Semantics(
          label: announcement,
          liveRegion: announcement != null,
          excludeSemantics: status.pending,
          child: TextButton(
            onPressed: status.pending || widget.onLoadMore == null
                ? null
                : () => _request(cursor, manual: true),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  status.pending
                      ? loadingLabel
                      : retry
                      ? appText(
                          context,
                          english: 'Retry',
                          arabic: 'إعادة المحاولة',
                        )
                      : appText(
                          context,
                          english: 'Load more',
                          arabic: 'تحميل المزيد',
                        ),
                  textAlign: TextAlign.center,
                  // The action stays disabled, but this is readable status
                  // text, not a dimmed Retry that looks like it did nothing.
                  style: status.pending
                      ? TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        )
                      : null,
                ),
                if (!retry && total != null)
                  Text(
                    '${widget.loadedCount} / $total',
                    textDirection: TextDirection.ltr,
                    semanticsLabel:
                        'تم تحميل ${widget.loadedCount} من أصل $total',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _layoutFocus?.node.dispose();
    _status.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 &&
              notification.metrics.axis == Axis.vertical) {
            _underfilled = notification.metrics.maxScrollExtent <= 0;
            _fillIfNeeded();
          }
          return false;
        },
        child: NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: widget.grid(this),
        ),
      );
}

/// Said in place of an empty list; for anime while signed out, the way in.
class LibraryEmptyState extends ConsumerWidget {
  const LibraryEmptyState({
    super.key,
    required this.mediaKind,
    this.isActive = true,
  });

  final bool isActive;

  final LibraryMediaKind mediaKind;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      _buildEmpty(context, ref, mediaKind);

  Widget _buildEmpty(
    BuildContext context,
    WidgetRef ref,
    LibraryMediaKind mediaKind,
  ) {
    final isManga = mediaKind == LibraryMediaKind.manga;
    final signedIn =
        isManga ||
        ref.watch(
          animeWitcherAccountControllerProvider.select(
            (account) => account.asData?.value.isSignedIn ?? false,
          ),
        );
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              signedIn
                  ? Icons.bookmark_outline_rounded
                  : Icons.lock_outline_rounded,
              size: 64,
              color: signedIn
                  ? colors.onSurfaceVariant
                  : libraryForegroundAccent(colors),
            ),
            const SizedBox(height: 16),
            Semantics(
              liveRegion: isActive && libraryControlsActive(context),
              child: Text(
                signedIn
                    ? appText(
                        context,
                        english: isManga
                            ? 'No manga in this list yet'
                            : 'No titles in this list yet',
                        arabic: isManga
                            ? 'لا توجد مانجا في هذه القائمة بعد'
                            : 'لا توجد أعمال في هذه القائمة بعد',
                      )
                    : librarySignInRequiredMessage(),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            ),
            if (!signedIn) ...[
              const SizedBox(height: 16),
              _ShelfSignInButton(active: isActive),
            ],
          ],
        ),
      ),
    );
  }
}

// Keep a route handoff bound to this specific guest prompt, not the
// surrounding shelf (which can survive login, logout or a switch to Manga).
class _ShelfSignInButton extends ConsumerStatefulWidget {
  const _ShelfSignInButton({required this.active});
  final bool active;

  @override
  ConsumerState<_ShelfSignInButton> createState() => _ShelfSignInButtonState();
}

class _ShelfSignInButtonState extends ConsumerState<_ShelfSignInButton> {
  bool _opening = false;

  Future<void> _openAccount() async {
    if (!mounted ||
        _opening ||
        !widget.active ||
        !libraryControlsActive(context)) {
      return;
    }
    // Restoration may have finished between this frame and the tap.
    final account = ref
        .read(animeWitcherAccountControllerProvider)
        .asData
        ?.value;
    if (account?.isSignedIn == true) return;
    _opening = true;
    try {
      await Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(
          builder: (_) => const AnimeWitcherAccountScreen(),
        ),
      );
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FilledButton(
      onPressed: widget.active ? _openAccount : null,
      style: FilledButton.styleFrom(
        backgroundColor: colors.primary,
        foregroundColor: colors.onPrimary,
      ),
      child: Text(appText(context, english: 'Sign in', arabic: 'تسجيل الدخول')),
    );
  }
}
