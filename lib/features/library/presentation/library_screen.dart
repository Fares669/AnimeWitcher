import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';

import '../../../core/extensions/extension_manager.dart';
import '../../../core/extensions/providers/witanime_provider.dart';
import '../../../core/providers/device_info_provider.dart';
import '../../../core/storage/library_category.dart';
import '../../../core/storage/storage_service.dart';
import '../../../core/storage/witanime_library_service.dart';
import '../../../core/utils/layout_constants.dart';
import '../../../core/utils/responsive_breakpoints.dart';
import '../../../shared/widgets/apple_liquid_glass.dart';
import '../../../shared/widgets/app_side_menu.dart';
import '../../characters/presentation/characters_screen.dart';
import '../../more/presentation/recent_watched_screen.dart';
import 'history_provider.dart';
import 'custom_lists_provider.dart';
import 'library_lists.dart';
import 'library_provider.dart';
import 'library_media_kind.dart';
import 'widgets/bookmarks_tab.dart';
import 'widgets/custom_lists_screen.dart';
import 'widgets/library_phone_shelves.dart';
import 'widgets/library_side_list.dart';

/// The library. On PC and tablet every list sits in a side column, anime
/// and manga under their own headings with the watch history first, and the
/// one picked fills the rest. On a phone it is [LibraryPhoneShelves].
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  /// The side column's "آخر المشاهدات" (anime) or "آخر القراءة" (manga) is
  /// picked rather than a list category.
  LibraryMediaKind? _recentKind;

  /// The favourite characters are picked rather than a list.
  bool _characters = false;
  bool _filterOpen = false;
  ModalRoute<void>? _wideFilterRoute;
  ValueListenable<TickerModeData>? _entryMode;
  bool _entryScheduled = false;

  /// The filter's settings, shared with the phone's shelves.
  late final LibraryShelfPrefs _prefs;

  @override
  void initState() {
    super.initState();
    _prefs = LibraryShelfPrefs(ref.read(storageServiceProvider));
    _watchForEntry();
  }

  @override
  void activate() {
    super.activate();
    if (_entryMode != null) _watchForEntry();
  }

  // A prebuilt branch needs its first visible frame, not a dependency
  // that rebuilds the entire shelf every time the user switches tabs.
  void _watchForEntry() {
    _entryMode?.removeListener(_scheduleEntry);
    _entryMode = TickerMode.getValuesNotifier(context)
      ..addListener(_scheduleEntry);
    _scheduleEntry();
  }

  void _scheduleEntry() {
    if (_entryScheduled || _entryMode?.value.enabled != true) return;
    _entryScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _entryScheduled = false;
      final mode = _entryMode;
      if (mode == null || !mode.value.enabled) return;
      mode.removeListener(_scheduleEntry);
      _entryMode = null;
      final state = ref.read(libraryProvider);
      unawaited(
        ref
            .read(libraryProvider.notifier)
            .refreshVisibleFromServer(
              category: state.category,
              mediaKind: state.mediaKind,
            ),
      );
    });
  }

  @override
  void dispose() {
    _entryMode?.removeListener(_scheduleEntry);
    _entryMode = null;
    // Switching shell branches can remove this page without removing
    // showDialog's root overlay. Never pop a newer page to close it.
    _dismissWideFilter();
    _prefs.dispose();
    super.dispose();
  }

  void _dismissWideFilter() {
    final oldFilter = _wideFilterRoute;
    if (oldFilter == null) return;
    _wideFilterRoute = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (oldFilter.isActive) oldFilter.navigator?.removeRoute(oldFilter);
    });
  }

  Future<void> _openFilter(LibraryMediaKind kind) async {
    if (_filterOpen) return;
    _filterOpen = true;
    try {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) {
          _wideFilterRoute = ModalRoute.of(dialogContext);
          return Dialog(
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: LibraryFilterPanel(prefs: _prefs, kind: kind),
              ),
            ),
          );
        },
      );
    } finally {
      _wideFilterRoute = null;
      _filterOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isTv =
        ref.watch(
          deviceProfileProvider.select(
            (state) => state.asData?.value.isTv == true,
          ),
        ) ||
        context.isTv;
    final isWidescreen = isTv || context.isTabletOrLarger;
    if (isWidescreen) return _buildWide(context);
    _dismissWideFilter();

    final phone = LibraryPhoneShelves(prefs: _prefs);
    if (!appleUsesPersistentLiquidGlassHeader) return phone;
    return ApplePersistentGlassHeaderScope(
      branchIndex: TaskbarDestination.library.branchIndex,
      trailingButtons: const <AppleLiquidGlassToolbarButton>[],
      child: phone,
    );
  }

  Widget _buildWide(BuildContext context) {
    final libraryState = ref.watch(libraryProvider);
    final showCustomLists = ref.watch(nativeCustomListsAvailableProvider);
    final witanimeActive =
        ref.watch(activeProviderProvider) is WitanimeProvider;
    final kind = libraryState.mediaKind;
    final category =
        witanimeActive &&
            kind == LibraryMediaKind.anime &&
            !isWitanimeSyncedCategory(libraryState.category)
        ? LibraryCategory.watching
        : libraryState.category;
    final counts = ref
        .read(libraryProvider.notifier)
        .categoryCounts(witanimeAnime: witanimeActive);
    final title = _characters
        ? libraryCharactersLabel(context)
        : _recentKind != null
        ? libraryRecentLabel(context, _recentKind!)
        : libraryCategoryLabel(context, category, kind);
    final theme = Theme.of(context);
    final showPageMenu =
        AppSideMenuScope.maybeOf(context)?.showPageButtons ?? false;

    return ListenableBuilder(
      listenable: _prefs,
      builder: (context, _) => Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          bottom: false,
          child: Stack(
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 272,
                    // Watch-history changes affect only this badge, not the
                    // selected shelf or the other counts' storage projection.
                    child: Consumer(
                      builder: (context, ref, _) {
                        final recentCounts =
                            _prefs.showsRecent() || _recentKind != null
                            ? ref.watch(
                                watchHistoryProvider.select(
                                  libraryRecentCounts,
                                ),
                              )
                            : (anime: 0, manga: 0);
                        return LibrarySideList(
                          kind: kind,
                          category: category,
                          witanimeAnime: witanimeActive,
                          recentSelected:
                              _recentKind == LibraryMediaKind.anime,
                          mangaRecentSelected:
                              _recentKind == LibraryMediaKind.manga,
                          charactersSelected: _characters,
                          onCharacters: () {
                            if (!libraryControlsActive(context)) return;
                            setState(() {
                              _recentKind = null;
                              _characters = true;
                            });
                          },
                          counts: counts,
                          recentCount: recentCounts.anime,
                          mangaRecentCount: recentCounts.manga,
                          prefs: _prefs,
                          onCustomLists: showCustomLists
                              ? () {
                                  if (libraryControlsActive(context)) {
                                    unawaited(openCustomLibraryLists(context));
                                  }
                                }
                              : null,
                          onFilter: () {
                            if (libraryControlsActive(context)) {
                              unawaited(_openFilter(kind));
                            }
                          },
                          onRecent: () {
                            if (!libraryControlsActive(context)) return;
                            setState(() {
                              _recentKind = LibraryMediaKind.anime;
                              _characters = false;
                            });
                          },
                          onMangaRecent: () {
                            if (!libraryControlsActive(context)) return;
                            setState(() {
                              _recentKind = LibraryMediaKind.manga;
                              _characters = false;
                            });
                          },
                          onSelect: (listKind, listCategory) {
                            if (!libraryControlsActive(context)) return;
                            setState(() {
                              _recentKind = null;
                              _characters = false;
                            });
                            unawaited(
                              ref
                                  .read(libraryProvider.notifier)
                                  .select(listKind, listCategory),
                            );
                          },
                        );
                      },
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          constraints: BoxConstraints(
                            minHeight: LayoutConstants.dashboardHeaderHeight,
                            maxHeight: (MediaQuery.sizeOf(context).height * .45)
                                .clamp(
                                  LayoutConstants.dashboardHeaderHeight,
                                  360.0,
                                ),
                          ),
                          padding: EdgeInsets.only(
                            top: 8,
                            left: showPageMenu
                                ? 64
                                : LayoutConstants.dashboardContentPadding,
                            right: LayoutConstants.dashboardContentPadding,
                          ),
                          // Wrap the title within the accessibility cap, rather
                          // than expanding a one-line heading to that full height.
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            heightFactor: 1,
                            child: SingleChildScrollView(
                              key: ValueKey(title),
                              primary: false,
                              child: Semantics(
                                header: true,
                                child: Text(
                                  _recentKind != null || _characters
                                      ? title
                                      : '${libraryKindLabel(context, kind)} · $title',
                                  key: const ValueKey<String>(
                                    'library-pane-title',
                                  ),
                                  style: theme.textTheme.titleLarge?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: _characters
                              ? const CharactersScreen(
                                  key: ValueKey<String>('library-characters'),
                                  favoritesOnly: true,
                                  embedded: true,
                                )
                              : _recentKind != null
                              ? RecentWatchedBody(
                                  key: ValueKey<String>(
                                    _recentKind == LibraryMediaKind.manga
                                        ? 'library-manga-recent'
                                        : 'library-recent',
                                  ),
                                  mediaKind: _recentKind!,
                                  sort: _prefs.sort,
                                )
                              // Keep the active shelf widget stable on display-
                              // only filter changes. It still watches library data.
                              : switch (_prefs.sort) {
                                  LibrarySort.added => const BookmarksTab(
                                    sort: LibrarySort.added,
                                  ),
                                  LibrarySort.name => const BookmarksTab(
                                    sort: LibrarySort.name,
                                  ),
                                  LibrarySort.year => const BookmarksTab(
                                    sort: LibrarySort.year,
                                  ),
                                },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              Positioned(top: 8, left: 12, child: const AppSideMenuButton()),
            ],
          ),
        ),
      ),
    );
  }
}
