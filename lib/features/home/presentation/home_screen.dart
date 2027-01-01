import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

import '../../../core/services/notification_service.dart';
import '../../../core/account/account_providers.dart';

import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/core/navigation/home_tab_reselection.dart';

import '../../settings/presentation/general_settings_provider.dart';

import 'package:animewitcher/shared/widgets/mouse_drag_refresh_indicator.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/core/navigation/app_layout_style.dart';

import 'home_provider.dart';
import 'home_section_preferences.dart';
import 'home_sections_provider.dart';
import 'home_section_titles.dart';
import 'home_state.dart';
import 'latest_episodes_provider.dart';
import '../../manga/presentation/new_chapters_view_all.dart';
import '../../news/presentation/open_news.dart';

import 'package:animewitcher/features/home/presentation/widgets/continue_watching_section.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';

import 'widgets/home_hero_carousel.dart';
import 'widgets/home_hero_layout.dart';
import 'widgets/home_poster_rail_layout.dart';
import 'widgets/home_popular_characters_section.dart';
import 'widgets/home_section_header.dart';
import 'widgets/home_watching_episodes.dart';
import 'widgets/home_upcoming_episodes_section.dart';
import 'widgets/latest_manga_chapters_section.dart';
import 'widgets/media_horizontal_list.dart';
import 'view_all_screen.dart';
import '../../../shared/widgets/loading_indicator.dart';

import '../../../l10n/generated/app_localizations.dart';

import 'package:animewitcher/core/account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/home_section_titles.dart'
    show isLatestEpisodesSectionTitle;
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';

import '../../../shared/widgets/shimmer_placeholder.dart';
import '../../../shared/widgets/anime_catalog_shimmer.dart';
import '../../../shared/widgets/apple_liquid_glass.dart';
import '../../../shared/widgets/recoverable_network_state.dart';
import '../../../core/utils/layout_constants.dart';
import '../../../core/utils/responsive_breakpoints.dart';
import '../../../core/providers/device_info_provider.dart';
import 'widgets/news_section.dart';
import '../../../shared/widgets/taskbar_visibility.dart';

import 'package:animewitcher/features/news/presentation/news_list_screen.dart';
import 'package:animewitcher/features/news/presentation/news_utils.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/search/data/mal_rankings.dart';
import 'package:animewitcher/features/manga/presentation/manga_home_prefetch.dart';
import 'package:animewitcher/core/utils/localized_text.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

/// Hides the platform scrollbar — replaced by a gradient edge hint.
class _NoScrollbarBehavior extends ScrollBehavior {
  const _NoScrollbarBehavior();

  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(
    BuildContext context,
  ) => ScrollViewKeyboardDismissBehavior.onDrag;

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }
}

// Section rules depend on ordered titles, not on the cards or late News
// and manga payloads. Keep only title metadata; read row items from the
// current catalogue even when a provider reuses the same keys.
class _HomeCatalogueLayout {
  _HomeCatalogueLayout(Iterable<String> keys) : keys = keys.toList() {
    for (final title in this.keys) {
      final rule = classifyHomeRailTitle(
        title,
        checkLatestEpisodes: latestEpisodesIndex < 0,
        checkMostWatched: mostWatchedIndex < 0,
      );
      if (rule.hidden) continue;
      final index = rails.length;
      if (rule.latestEpisodes) latestEpisodesIndex = index;
      if (rule.mostWatched) mostWatchedIndex = index;
      if (latestAddedIndex < 0 && rule.latestAdded) latestAddedIndex = index;
      ordinalByTitle[title] = index;
      rails.add((title, rule.latestAdded));
    }
  }

  final List<String> keys;
  final rails = <(String, bool)>[];
  final ordinalByTitle = <String, int>{};
  int latestEpisodesIndex = -1;
  int mostWatchedIndex = -1;
  int latestAddedIndex = -1;

  int get newsAfterIndex => mostWatchedIndex >= 0
      ? mostWatchedIndex
      : latestAddedIndex >= 0
      ? latestAddedIndex
      : rails.length - 1;

  ({List<MultimediaItem>? heroMovies, bool hasAnime}) availableContent(
    Map<String, List<MultimediaItem>> data,
  ) {
    final trending = data['Trending'];
    if (trending != null && trending.isNotEmpty) {
      return (heroMovies: trending, hasAnime: true);
    }
    for (final (title, _) in rails) {
      final items = data[title];
      if (items == null || items.isEmpty) continue;
      // The native provider intentionally retains an empty Trending key
      // when a configured carousel fails. Only an absent key can fall back.
      return (heroMovies: trending == null ? items : null, hasAnime: true);
    }
    return (heroMovies: null, hasAnime: false);
  }

  bool matches(Map<String, List<MultimediaItem>> data) {
    if (data.length != keys.length) return false;
    var index = 0;
    for (final title in data.keys) {
      if (title != keys[index++]) return false;
    }
    return true;
  }
}

class _HomeScreenState extends ConsumerState<HomeScreen>
    with AutomaticKeepAliveClientMixin, SingleTickerProviderStateMixin {
  static const _rankingRails = <(MalRanking, String, String)>[
    (MalRanking.airing, 'Trending now', 'رائج الآن'),
    (MalRanking.top, 'Top rated', 'الأفضل'),
    (MalRanking.popular, 'Most watched', 'الأكثر مشاهدة'),
  ];

  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<bool> _showBottomFade = ValueNotifier(false);
  final _refreshIndicatorKey = GlobalKey<RefreshIndicatorState>();
  Future<void>? _refreshFuture;
  Future<void>? _homeReselectionFuture;
  Future<void>? _refreshIndicatorDismissal;
  late final AnimationController _refreshDismissalController;
  _HomeCatalogueLayout? _catalogueLayout;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _refreshDismissalController = AnimationController(
      vsync: this,
      duration: kThemeAnimationDuration,
    );
    _scrollController.addListener(_onScroll);
    // These rails are native-only. Warm them when that source becomes
    // active, without creating unused ranking work for external catalogues.
    ref.listenManual(
      activeProviderProvider.select(
        (source) =>
            source is AnimeWitcherNativeProvider &&
            originalHomeSource(source) == null,
      ),
      (_, nativeActive) {
        if (!nativeActive) return;
        for (final (ranking, _, _) in _rankingRails) {
          ref.read(homeMalRankingPageProvider(ranking).future).ignore();
        }
      },
      fireImmediately: true,
    );
    // Once home has had the network to itself for a while, the manga tab's
    // first page is fetched too, so the tab opens already filled.
    _prefetchTimer = Timer(const Duration(seconds: 6), () {
      if (!mounted || !ref.read(mangaHasOwnTabProvider)) return;
      ref
          .read(mangaHomeWarmupProvider)
          .prefetch(() => mangaCatalogueOf(ref.read(extensionManagerProvider)));
    });
  }

  Timer? _prefetchTimer;

  void _onScroll() {
    if (!_scrollController.hasClients) return;

    // Track gradient edge hint visibility — fades away near the bottom.
    final maxScroll = _scrollController.position.maxScrollExtent;
    final currentScroll = _scrollController.offset;
    final showFade = maxScroll > 0 && currentScroll < maxScroll - 10;
    if (showFade != _showBottomFade.value) {
      _showBottomFade.value = showFade;
    }
  }

  @override
  void dispose() {
    _prefetchTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _refreshDismissalController.dispose();
    _showBottomFade.dispose();
    super.dispose();
  }

  Future<void> _refresh() {
    if (_refreshFuture != null) return _refreshFuture!;
    ref.invalidate(secondaryLatestEpisodesProvider);
    refreshHomeWatchingEpisodes(ref);
    refreshHomeUpcomingEpisodes(ref);
    if (originalHomeSource(ref.read(activeProviderProvider)) != null) {
      ref.invalidate(originalHomeConfigurationProvider);
      ref.invalidate(originalHomeCharactersProvider);
    } else {
      for (final (ranking, _, _) in _rankingRails) {
        ref.invalidate(homeMalRankingPageProvider(ranking));
      }
    }
    return _refreshFuture =
        Future.wait<void>([
              ref.read(continueWatchingProvider.notifier).refreshFromServer(),
              ref.read(homeDataProvider.notifier).refreshVisible(),
            ])
            .then<void>((_) {})
            .catchError((Object _) {
              if (!mounted ||
                  !TickerMode.getValuesNotifier(context).value.enabled) {
                return;
              }
              ref
                  .read(notificationServiceProvider)
                  .showToast(
                    message: appText(
                      context,
                      english: 'Unable to refresh. Try again.',
                      arabic: 'تعذر تحديث الصفحة. حاول مرة أخرى.',
                    ),
                    type: ToastType.error,
                    duration: const Duration(seconds: 6),
                    actionLabel: AppLocalizations.of(context)!.retry,
                    onAction: () {
                      if (mounted &&
                          TickerMode.getValuesNotifier(context).value.enabled) {
                        unawaited(_refresh());
                      }
                    },
                  );
            })
            .whenComplete(() {
              _refreshFuture = null;
              if (!mounted) return;
              // Material's show future completes before its scale-out animation.
              _refreshIndicatorDismissal = _refreshDismissalController
                  .forward(from: 0)
                  .orCancel
                  .then<void>((_) async {
                    if (mounted) await WidgetsBinding.instance.endOfFrame;
                  })
                  .catchError((Object _) {});
            });
  }

  void _onHomeTabReselected() {
    (_homeReselectionFuture ??= _scrollToTopAndRefresh().whenComplete(
      () => _homeReselectionFuture = null,
    )).ignore();
  }

  Future<void> _scrollToTopAndRefresh() async {
    if (_scrollController.hasClients) {
      final top = _scrollController.position.minScrollExtent;
      if (MediaQuery.disableAnimationsOf(context)) {
        _scrollController.jumpTo(top);
      } else if (_scrollController.offset != top) {
        await _scrollController.animateTo(
          top,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
        );
      }
    }
    final dismissal = _refreshIndicatorDismissal;
    if (dismissal != null) await dismissal;
    if (!mounted) return;
    final indicator = _refreshIndicatorKey.currentState;
    if (indicator != null) {
      indicator.show().ignore();
    } else {
      await _refresh();
    }
  }

  final _newsArticleOpener = NewsArticleOpener();

  void _openNewsArticle(NewsItem item) {
    unawaited(_newsArticleOpener.open(context, item));
  }

  void _openNewsList(
    BuildContext context,
    AnimeWitcherProvider provider,
    List<NewsItem> items,
  ) {
    // Theme rebuilds of this route must not look like a new news source.
    Future<ProviderNewsPage> loadPage(int offset, int limit) =>
        provider.getNewsPage(offset: offset, limit: limit);

    pushOverTaskbar<void>(
      context,
      MaterialPageRoute<void>(
        builder: (routeContext) => NewsListScreen(
          initialItems: items,
          loadPage: loadPage,
          onAnimeTap: (item) {
            openLinkedNewsAnime(routeContext, provider, item);
          },
        ),
      ),
    );
  }

  HomeState _watchHomeLayout({required bool showNewsOnHome}) {
    ref.watch(
      homeDataProvider.select(
        (state) => switch (state) {
          // A phone only needs to rearrange the catalogue when the News
          // rail appears or disappears. The headlines belong to the rail.
          HomeSuccess(:final data, :final latestManga, :final news) =>
            showNewsOnHome
                ? (data, latestManga, news.isNotEmpty)
                : (data, latestManga),
          _ => state,
        },
      ),
    );
    return ref.read(homeDataProvider);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    ref.listen(homeTabReselectionProvider, (_, _) => _onHomeTabReselected());
    // On a desktop or tablet the shell has its own News button, which reads
    // the latest articles on tap. Only phones render the News rail here.
    final original = ref.watch(
      activeProviderProvider.select(
        (source) => originalHomeSource(source) != null,
      ),
    );
    final showNewsOnHome = original || !appLayoutsAvailable(context);
    final homeDataAsync = _watchHomeLayout(showNewsOnHome: showNewsOnHome);
    // Keep history subscribed from startup, but only rearrange Home when
    // the shelf appears or disappears. Progress updates belong to its cards.
    final hasContinueWatching = ref.watch(
      continueWatchingProvider.select((items) => items.isNotEmpty),
    );
    final hasLargeDeviceProfile = ref.watch(
      deviceProfileProvider.select((state) {
        final profile = state.asData?.value;
        return profile?.isTv == true || profile?.isLargeScreen == true;
      }),
    );
    final isWidescreen =
        hasLargeDeviceProfile || context.isTv || context.isTabletOrLarger;

    final scaffold = AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        // The theme's page colour, so the amber theme reaches home too.
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: Stack(
          children: [
            Positioned.fill(
              child: _buildBody(
                context,
                homeDataAsync,
                hasContinueWatching: hasContinueWatching,
                showNewsOnHome: showNewsOnHome,
                isWidescreen: isWidescreen,
              ),
            ),
            // The side menu's button, over the artwork in the corner the
            // menu comes from; nothing in the other layouts.
            Positioned(
              top: MediaQuery.viewPaddingOf(context).top + 8,
              left: 12,
              child: const AppSideMenuButton(overArtwork: true),
            ),
          ],
        ),
      ),
    );

    if (!appleUsesPersistentLiquidGlassHeader) return scaffold;
    return ApplePersistentGlassHeaderScope(
      branchIndex: TaskbarDestination.home.branchIndex,
      trailingButtons: const <AppleLiquidGlassToolbarButton>[],
      child: scaffold,
    );
  }

  Widget _buildNewsRail(
    BuildContext context,
    AnimeWitcherProvider provider,
    String title,
  ) {
    return Consumer(
      key: const ValueKey<String>('home-news'),
      builder: (_, ref, _) {
        final news = ref.watch(
          homeDataProvider.select(
            (state) => switch (state) {
              HomeSuccess(:final news) => news,
              _ => const <NewsItem>[],
            },
          ),
        );
        return NewsSection(
          title: title,
          items: news,
          onViewAll: () => _openNewsList(context, provider, news),
          onOpen: _openNewsArticle,
          canOpen: (item) => newsArticleUri(item) != null,
          onAnimeTap: (item) {
            openLinkedNewsAnime(context, provider, item);
          },
        );
      },
    );
  }

  SliverChildBuilderDelegate _buildProviderSectionsWithNews(
    BuildContext context,
    Map<String, List<MultimediaItem>> data,
    List<MangaLatestChapter> latestManga,
    AnimeWitcherProvider provider,
    List<Widget> secondaryEpisodeRails,
    _HomeCatalogueLayout layout, {
    required bool hasNews,
    required bool hasManga,
    required List<Widget> rankingRails,
  }) {
    final entries = layout.rails;
    final latestEpisodesIndex = layout.latestEpisodesIndex;
    final newsAfterIndex = layout.newsAfterIndex;

    // Preserve the catalog order and existing insertion priorities without
    // constructing rail widgets/callbacks for rows the sliver never mounts.
    final beforeRail = <int, List<Widget>>{};
    void insert(int before, List<Widget> rows) {
      if (rows.isEmpty) return;
      (beforeRail[before] ??= []).addAll(rows);
    }

    // A provider can publish new manga without labeling any anime shelf
    // "Latest Episodes". In that case the extra rails belong at the start.
    final afterEpisodes = latestEpisodesIndex + 1;
    insert(afterEpisodes, secondaryEpisodeRails);
    if (hasManga) {
      insert(afterEpisodes, [
        LatestMangaChaptersSection(
          title: AppLocalizations.of(context)!.latestChapters,
          items: latestManga,
          onTap: (latest) {
            MangaDetailsRoute(
              $extra: MangaDetailsRouteExtra(item: latest.manga),
            ).push<void>(context);
          },
        ),
      ]);
    }
    if (hasNews) {
      insert(entries.isEmpty ? 0 : newsAfterIndex + 1, [
        _buildNewsRail(
          context,
          provider,
          appText(context, english: 'News', arabic: 'الأخبار'),
        ),
      ]);
    }
    // Keep observing all three ranking seeds from Home rather than starting
    // subscriptions from an individual lazy child.
    insert(entries.isEmpty ? 0 : 1, rankingRails);

    final groups = beforeRail.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final sourceId = provider.packageName;
    return SliverChildBuilderDelegate(
      (_, index) {
        var ordinal = index;
        for (final MapEntry(:key, :value) in groups) {
          if (ordinal < key) break;
          if (ordinal < key + value.length) return value[ordinal - key];
          ordinal -= value.length;
        }
        final (title, forcePortrait) = entries[ordinal];
        return _buildMediaSection(
          context,
          provider,
          title,
          data[title]!,
          forcePortrait: forcePortrait,
          highlightWatching:
              ordinal == latestEpisodesIndex &&
              provider.packageName == animeWitcherNativeProviderId,
        );
      },
      childCount:
          entries.length +
          groups.fold(0, (length, group) => length + group.value.length),
      // The former list delegate automatically reconciled keyed rails when
      // rankings or catalog sections arrived above them. Retain that state.
      findChildIndexCallback: (key) {
        if (key is ValueKey<(String, String)> && key.value.$1 == sourceId) {
          final ordinal = layout.ordinalByTitle[key.value.$2];
          if (ordinal == null) return null;
          var index = ordinal;
          for (final group in groups) {
            if (group.key > ordinal) break;
            index += group.value.length;
          }
          return index;
        }
        var inserted = 0;
        for (final group in groups) {
          for (var i = 0; i < group.value.length; i++) {
            if (group.value[i].key == key) return group.key + inserted + i;
          }
          inserted += group.value.length;
        }
        return null;
      },
    );
  }

  Widget _buildMediaSection(
    BuildContext context,
    AnimeWitcherProvider provider,
    String sectionTitle,
    List<MultimediaItem> mediaList, {
    String? title,
    required bool forcePortrait,
    bool highlightWatching = false,
    bool manga = false,
  }) {
    final key = ValueKey((provider.packageName, sectionTitle));
    Widget buildRail(
      List<MultimediaItem> items,
      Set<MultimediaItem> watching, {
      Key? railKey,
    }) => MediaHorizontalList(
      key: railKey,
      flightShelfIdentity: key.value,
      title: title ?? sectionTitle,
      mediaList: items,
      highlightedWatching: watching,
      highlightWatchingInViewAll: highlightWatching,
      warmProviderPosters: true,
      category: ViewAllCategory.providerContent,
      loadViewAllPage: (offset) => provider.getHomeSectionPage(
        sectionTitle,
        offset: offset,
        limit: provider.viewAllPageSize,
      ),
      onTap: (item) {
        if (manga) {
          _openManga(context, item);
        } else {
          item.openDetails(context);
        }
      },
      heroTagPrefix: title == null ? 'home' : 'home_${provider.packageName}',
      forcePortrait: forcePortrait,
    );
    if (!highlightWatching || mediaList.isEmpty) {
      return buildRail(mediaList, const {}, railKey: key);
    }
    return HomeWatchingEpisodes(
      key: key,
      items: mediaList,
      builder: (items, watching) => buildRail(items, watching),
    );
  }

  /// MyAnimeList's rankings — popular now, best rated, most watched — as
  /// rails with their "view all" pages. Only the catalogue's own shows are
  /// in them; a ranking not fetched yet is left out until it is.
  List<Widget> _malRankingRails(
    BuildContext context, {
    required bool requireCachedPreview,
  }) {
    if (ref.watch(activeProviderProvider) is! AnimeWitcherNativeProvider) {
      return const <Widget>[];
    }
    final load = ref.watch(malRankingLoaderProvider);
    final rails = <Widget>[];
    for (final (ranking, english, arabic) in _rankingRails) {
      if (requireCachedPreview &&
          !ref.watch(hasRestoredHomeRankingProvider(ranking))) {
        continue;
      }
      final seed = ref.watch(homeMalRankingSeedProvider(ranking));
      if (seed == null) continue;
      final (:page, :items) = seed;
      rails.add(
        MediaHorizontalList(
          key: ValueKey<String>('home-mal-${ranking.name}'),
          flightShelfIdentity: ranking,
          title: appText(context, english: english, arabic: arabic),
          mediaList: items,
          // Keep ranking data ready, but leave encoded poster warming to the
          // mounted rail's post-frame path, behind the visible cards.
          warmProviderPosters: true,
          category: ViewAllCategory.providerContent,
          showViewAll: true,
          loadViewAllPage: (offset) => load(ranking, offset),
          initialViewAllOffset: page.nextOffset,
          initialViewAllHasMore: page.hasMore,
          showWhenEmpty: page.hasMore,
          onTap: (item) {
            item.openDetails(context);
          },
          heroTagPrefix: 'home_mal_${ranking.name}',
          forcePortrait: true,
        ),
      );
    }
    return rails;
  }

  Widget _buildBody(
    BuildContext context,
    HomeState state, {
    required bool hasContinueWatching,
    required bool showNewsOnHome,
    bool isWidescreen = false,
  }) {
    final l10n = AppLocalizations.of(context)!;
    final isResolving = ref.watch(providerResolutionLoadingProvider);

    if (isResolving) {
      return Center(
        child: AppLoadingIndicator(
          color: Theme.of(context).colorScheme.primary,
        ),
      );
    }

    final activeProvider = ref.watch(activeProviderProvider);
    if (activeProvider == null) {
      return _buildNoProviderState(context, l10n, isWidescreen: isWidescreen);
    }
    final original = originalHomeSource(activeProvider);
    if (original != null) {
      return _buildOriginalBody(
        context,
        state,
        original,
        hasContinueWatching: hasContinueWatching,
        isWidescreen: isWidescreen,
      );
    }
    final secondaryEnabled = ref.watch(latestEpisodesSettingsProvider);
    final secondarySources = secondaryEnabled.isEmpty
        ? const <AnimeWitcherProvider>[]
        : ref.watch(extensionManagerProvider);
    final activeId = activeProvider.packageName;
    final catalogueReady = state is HomeSuccess;
    final secondaryEpisodeRails = <Widget>[];
    for (final source in secondarySources) {
      final id = source.packageName;
      if (id == activeId ||
          !secondaryEnabled.contains(id) ||
          !source.supportedTypes.contains(ProviderType.anime)) {
        continue;
      }
      if (!catalogueReady &&
          ref.watch(restoredSecondaryLatestEpisodesProvider(source)) == null) {
        // Keep a cold rail's existing request warm without rebuilding the
        // whole loading screen when the independently loaded result lands.
        ref.listen(secondaryLatestEpisodesProvider(source), (_, _) {});
        continue;
      }
      final entry = ref.watch(cachedSecondaryLatestEpisodesProvider(source))
          .value;
      if (entry == null || entry.value.isEmpty) continue;
      secondaryEpisodeRails.add(
        _buildMediaSection(
          context,
          source,
          entry.key,
          entry.value,
          title: appText(
            context,
            english: 'Latest Episodes (${source.name})',
            arabic: 'أحدث الحلقات (${source.name})',
          ),
          forcePortrait: isLatestAddedSectionTitle(entry.key),
        ),
      );
    }

    final rankingRails = _malRankingRails(
      context,
      requireCachedPreview: !catalogueReady,
    );
    final content = switch (state) {
      HomeSuccess loaded => loaded,
      HomeLoading() || HomeError() || HomeOffline()
          when hasContinueWatching ||
              secondaryEpisodeRails.isNotEmpty ||
              rankingRails.isNotEmpty => const HomeSuccess({}),
      _ => null,
    };
    if (content != null) {
      return _buildSuccessBody(
        context,
        l10n,
        content,
        activeProvider,
        secondaryEpisodeRails,
        rankingRails,
        showCatalogueFailure: state is HomeOffline || state is HomeError,
        hasContinueWatching: hasContinueWatching,
        showNewsOnHome: showNewsOnHome,
        isWidescreen: isWidescreen,
      );
    }

    return switch (state) {
      HomeLoading() || HomeSuccess() => _buildLoading(context),
      HomeNoProvider() => _buildNoProviderState(
        context,
        l10n,
        isWidescreen: isWidescreen,
      ),
      HomeOffline() => _buildErrorState(context, ref, isOffline: true),
      HomeError() => _buildErrorState(context, ref),
    };
  }

  Widget _buildOriginalBody(
    BuildContext context,
    HomeState state,
    AnimeWitcherNativeProvider source, {
    required bool hasContinueWatching,
    required bool isWidescreen,
  }) {
    final slots = ref.watch(originalHomeSlotsProvider);
    final preferences = ref.watch(homeSectionPreferencesProvider);
    final visible = preferences.arrange(slots, (slot) => slot.id);
    final locale = Localizations.localeOf(context);
    final content = state is HomeSuccess ? state : null;
    final builders = <(String, WidgetBuilder)>[];
    var hasPendingVisibleRail = false;
    for (final slot in visible) {
      final id = slot.id;
      final title = slot.descriptor.titleFor(locale);
      if (slot.episodeSource case final external?) {
        final provider = secondaryLatestEpisodesProvider(external);
        final data = ref.watch(cachedSecondaryLatestEpisodesProvider(external));
        if (data.value case final entry? when entry.value.isNotEmpty) {
          builders.add((
            id,
            (context) => _buildMediaSection(
              context,
              external,
              entry.key,
              entry.value,
              title: title,
              forcePortrait: false,
            ),
          ));
        } else if (data.hasError && content != null) {
          builders.add((
            id,
            (context) => _buildFailedRail(context, title, () {
              external.prepareForNetworkRetry();
              ref.invalidate(provider);
            }),
          ));
        } else if (data.isLoading) {
          hasPendingVisibleRail = true;
        }
        continue;
      }

      switch (id) {
        case 'continue_watching':
          if (hasContinueWatching) {
            builders.add((
              id,
              (_) => Consumer(
                builder: (context, ref, _) => ContinueWatchingSection(
                  title: title,
                  items: ref.watch(continueWatchingProvider),
                  usesLiveHistory: true,
                  topPadding: isWidescreen ? 0 : null,
                ),
              ),
            ));
          }
        case upcomingEpisodesHomeSectionId:
          final account = ref.watch(animeWitcherAccountServiceProvider);
          final owner = ref.watch(
            accountDataRevisionProvider.select(
              (_) => account.animeLibrarySessionIdentity,
            ),
          );
          if (owner != null &&
              (content != null || _hasCachedUpcomingEpisodes(source, owner))) {
            builders.add((
              id,
              (_) => HomeUpcomingEpisodesSection(title: title, source: source),
            ));
          }
        case 'manga_recent':
          if (content != null && content.latestManga.isNotEmpty) {
            builders.add((
              id,
              (context) => LatestMangaChaptersSection(
                title: title,
                items: content.latestManga,
                onTap: (latest) => _openManga(context, latest.manga),
                onViewAll: () => _openNewChapters(context, title, source),
              ),
            ));
          }
        case 'popular_characters':
          final characters = ref.watch(cachedOriginalHomeCharactersProvider);
          if (characters.value case final items? when items.isNotEmpty) {
            builders.add((
              id,
              (_) =>
                  HomePopularCharactersSection(title: title, characters: items),
            ));
          } else if (characters.hasError && content != null) {
            builders.add((
              id,
              (context) => _buildFailedRail(
                context,
                title,
                () => ref.invalidate(originalHomeCharactersProvider),
              ),
            ));
          } else if (characters.isLoading) {
            hasPendingVisibleRail = true;
          }
        case 'news':
          if (content != null && content.news.isNotEmpty) {
            builders.add((
              id,
              (context) => _buildNewsRail(context, source, title),
            ));
          }
        default:
          if (content == null) continue;
          final currentKey = slot.remote?.dataKey;
          final key = content.data.containsKey(currentKey)
              ? currentKey
              : _keptSectionKey(id, content.data);
          if (key == null) continue;
          final items = content.data[key];
          if (items == null || items.isEmpty) continue;
          if (id == 'featured') {
            final leading = builders.isEmpty;
            builders.add((
              id,
              (context) => _buildHomeHero(
                context,
                items,
                scrollController: leading ? _scrollController : null,
                parallaxStartsAtScrollOrigin:
                    leading && state is! HomeError && state is! HomeOffline,
              ),
            ));
          } else {
            builders.add((
              id,
              (context) => _buildMediaSection(
                context,
                source,
                key,
                items,
                title: title,
                forcePortrait: id != 'recent',
                highlightWatching: id == 'recent',
                manga: id == 'most_viewed_manga',
              ),
            ));
          }
      }
    }
    final allHidden = slots.isNotEmpty && visible.isEmpty;
    if (builders.isEmpty && !allHidden) {
      switch (state) {
        case HomeLoading():
          return _buildLoading(
            context,
            hasFeatured: !preferences.isHidden('featured'),
          );
        case HomeOffline():
          return _buildErrorState(context, ref, isOffline: true);
        case HomeError():
          return _buildErrorState(context, ref);
        case HomeNoProvider():
          return _buildNoProviderState(
            context,
            AppLocalizations.of(context)!,
            isWidescreen: isWidescreen,
          );
        case HomeSuccess():
          break;
      }
    }
    final indices = {
      for (var index = 0; index < builders.length; index++)
        builders[index].$1: index,
    };
    return _withGradientEdgeHint(
      MouseDragRefreshIndicator(
        indicatorKey: _refreshIndicatorKey,
        onRefresh: _refresh,
        child: CustomScrollView(
          controller: _scrollController,
          physics: builders.isEmpty
              ? const AlwaysScrollableScrollPhysics()
              : null,
          slivers: [
            if (!isWidescreen && builders.firstOrNull?.$1 != 'featured')
              SliverPadding(
                padding: EdgeInsets.only(
                  top: MediaQuery.viewPaddingOf(context).top + 40,
                ),
              ),
            if (!allHidden && (state is HomeError || state is HomeOffline))
              SliverToBoxAdapter(
                child: _buildFailedRail(
                  context,
                  'AnimeWitcher',
                  () => ref.read(homeDataProvider.notifier).retry(),
                ),
              ),
            SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, index) {
                  final (id, build) = builders[index];
                  return KeyedSubtree(key: ValueKey(id), child: build(context));
                },
                childCount: builders.length,
                findChildIndexCallback: (key) =>
                    key is ValueKey<String> ? indices[key.value] : null,
              ),
            ),
            // The native catalogue can settle before another enabled shelf.
            // Keep the scroll host and show loading instead of a false empty.
            if (builders.isEmpty && content != null && hasPendingVisibleRail)
              SliverToBoxAdapter(
                child: Semantics(
                  container: true,
                  liveRegion: true,
                  excludeSemantics: true,
                  label: AppLocalizations.of(context)!.loading,
                  child: IgnorePointer(child: _buildListShimmer(context)),
                ),
              )
            else if (builders.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: allHidden
                    ? _buildAllSectionsHidden(context)
                    : _buildEmptyCatalogue(context),
              ),
            const SliverPadding(padding: EdgeInsets.only(bottom: 100)),
          ],
        ),
      ),
    );
  }

  bool _hasCachedUpcomingEpisodes(
    AnimeWitcherNativeProvider source,
    Object owner,
  ) {
    final cache = ref.read(animeWitcherWatchingShelfCacheProvider);
    // A cold launch doesn't start a separate Watching request. If the
    // same account already has valid cards, it needn't wait for the public feed.
    cache.restoreLocalSnapshot();
    source.prepareUpcomingAiringScope(owner, cache.airingRecords);
    return source.cachedUpcomingAiring(cache.cards).isNotEmpty;
  }

  /// Legacy snapshots lack the wire's section metadata. Match only known
  /// shelves while the live section list loads; never promote the wrong hero.
  String? _keptSectionKey(String id, Map<String, List<MultimediaItem>> data) {
    if (id == 'featured') return 'Trending';
    for (final title in data.keys) {
      final matched = switch (id) {
        'recent' => isLatestEpisodesSectionTitle(title),
        'recently_added' => isLatestAddedSectionTitle(title),
        'most_watched_animation' => isMostWatchedAnimationSectionTitle(title),
        'most_viewed_anime' => title == 'الأنميات الأكثر مشاهدة',
        'most_viewed_manga' => title == 'المانجا الأكثر مشاهدة',
        _ => false,
      };
      if (matched) return title;
    }
    return null;
  }

  Widget _buildAllSectionsHidden(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            appText(
              context,
              english: 'All home sections are hidden',
              arabic: 'جميع أقسام الرئيسية مخفية',
            ),
            key: const ValueKey('home-all-sections-hidden'),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: () => const SettingsRoute().go(context),
            child: Text(AppLocalizations.of(context)!.settings),
          ),
        ],
      ),
    ),
  );

  Widget _buildFailedRail(
    BuildContext context,
    String title,
    VoidCallback retry,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      HomeSectionHeader(title: title),
      Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: LayoutConstants.spacingMd,
        ),
        child: Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              appText(
                context,
                english: 'Could not load this section.',
                arabic: 'تعذّر تحميل هذا القسم.',
              ),
            ),
            TextButton.icon(
              onPressed: retry,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(AppLocalizations.of(context)!.retry),
            ),
          ],
        ),
      ),
    ],
  );

  void _openManga(BuildContext context, MultimediaItem item) {
    MangaDetailsRoute($extra: MangaDetailsRouteExtra(item: item))
        .push<void>(context);
  }

  Widget _buildHomeHero(
    BuildContext context,
    List<MultimediaItem> movies, {
    ScrollController? scrollController,
    required bool parallaxStartsAtScrollOrigin,
  }) => Consumer(
    // Theme/appearance changes affect only this shelf, not Home's rails.
    builder: (_, ref, _) => HomeHeroCarousel(
      movies: movies,
      scrollController: scrollController,
      parallaxStartsAtScrollOrigin: parallaxStartsAtScrollOrigin,
      cinematicAnimeDetails: ref.watch(
        generalSettingsProvider.select((state) => state.cinematicAnimeDetails),
      ),
      onTap: (item) => item.openDetails(context),
      onPlay: (item) => item.openDetails(context, autoPlay: true),
    ),
  );

  void _openNewChapters(
    BuildContext context,
    String title,
    AnimeWitcherProvider source,
  ) {
    pushOverTaskbar<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => buildNewChaptersViewAllScreen(
          title: title,
          loadLatestPage: source.getLatestMangaViewAllPage,
          heroTagFor: (entry, _) =>
              'home_chapters_all_${entry.manga.url}_${entry.chapter.id}',
          onOpenManga: _openManga,
        ),
      ),
    );
  }

  Widget _buildSuccessBody(
    BuildContext context,
    AppLocalizations l10n,
    HomeSuccess state,
    AnimeWitcherProvider activeProvider,
    List<Widget> secondaryEpisodeRails,
    List<Widget> rankingRails, {
    required bool showCatalogueFailure,
    required bool hasContinueWatching,
    required bool showNewsOnHome,
    required bool isWidescreen,
  }) {
    final HomeSuccess(:data, news: homeNews, :latestManga) = state;
    var layout = _catalogueLayout;
    if (layout == null || !layout.matches(data)) {
      _catalogueLayout = layout = _HomeCatalogueLayout(data.keys);
    }
    final (:heroMovies, :hasAnime) = layout.availableContent(data);
    final hasManga =
        latestManga.isNotEmpty && !ref.watch(mangaHasOwnTabProvider);
    final hasNews = showNewsOnHome && homeNews.isNotEmpty;
    final isEmpty =
        !hasAnime &&
        !hasContinueWatching &&
        !hasManga &&
        !hasNews &&
        secondaryEpisodeRails.isEmpty &&
        rankingRails.isEmpty;
    return _withGradientEdgeHint(
      MouseDragRefreshIndicator(
        indicatorKey: _refreshIndicatorKey,
        onRefresh: _refresh,
        child: CustomScrollView(
          controller: _scrollController,
          physics: isEmpty ? const AlwaysScrollableScrollPhysics() : null,
          slivers: [
            if (heroMovies != null)
              SliverToBoxAdapter(
                child: _buildHomeHero(
                  context,
                  heroMovies,
                  scrollController: _scrollController,
                  parallaxStartsAtScrollOrigin: true,
                ),
              )
            else if (!isWidescreen)
              // Keep content below the status area when no banner is present.
              SliverPadding(
                padding: EdgeInsets.only(
                  top: MediaQuery.viewPaddingOf(context).top,
                ),
              ),

            if (hasContinueWatching)
              SliverToBoxAdapter(
                child: Consumer(
                  builder: (context, ref, _) => ContinueWatchingSection(
                    title: l10n.continueWatching,
                    items: ref.watch(continueWatchingProvider),
                    usesLiveHistory: true,
                    topPadding: isWidescreen ? 0 : null,
                  ),
                ),
              ),

            if (showCatalogueFailure)
              SliverToBoxAdapter(
                child: _buildFailedRail(
                  context,
                  activeProvider.name,
                  () => ref.read(homeDataProvider.notifier).retry(),
                ),
              ),
            SliverList(
              delegate: _buildProviderSectionsWithNews(
                context,
                data,
                latestManga,
                activeProvider,
                secondaryEpisodeRails,
                layout,
                hasNews: hasNews,
                hasManga: hasManga,
                rankingRails: rankingRails,
              ),
            ),
            if (isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: _buildEmptyCatalogue(context),
              ),

            const SliverPadding(padding: EdgeInsets.only(bottom: 100)),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyCatalogue(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.movie_filter_outlined,
              size: 40,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Semantics(
              header: true,
              child: Text(
                appText(
                  context,
                  english: 'Nothing to show right now',
                  arabic: 'لا توجد أعمال معروضة الآن',
                ),
                textAlign: TextAlign.center,
                style: theme.textTheme.titleLarge,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              appText(
                context,
                english: 'Refresh to see the latest titles.',
                arabic: 'حدّث الصفحة لعرض أحدث الأعمال.',
              ),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _refresh,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(
                appText(context, english: 'Refresh', arabic: 'تحديث'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _withGradientEdgeHint(Widget scrollView) {
    return Stack(
      children: [
        ScrollConfiguration(
          behavior: const _NoScrollbarBehavior(),
          child: scrollView,
        ),
        Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          height: 48, // Taller height for smoother blend
          child: ValueListenableBuilder<bool>(
            valueListenable: _showBottomFade,
            builder: (context, show, _) {
              if (!show) return const SizedBox.shrink();
              final surfaceColor = Theme.of(context).colorScheme.surface;
              return IgnorePointer(
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        surfaceColor.withValues(alpha: 0.0),
                        surfaceColor.withValues(alpha: 0.15),
                        surfaceColor.withValues(alpha: 0.45),
                        surfaceColor.withValues(alpha: 0.8),
                        surfaceColor,
                      ],
                      stops: const [0.0, 0.5, 0.75, 0.9, 1.0],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildNoProviderState(
    BuildContext context,
    AppLocalizations l10n, {
    bool isWidescreen = false,
  }) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.extension_off_rounded,
            size: 64,
            color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.5),
          ),
          const SizedBox(height: 16),
          Text(
            l10n.selectProviderToStart,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          if (isWidescreen) ...[
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: () => ref.invalidate(homeDataProvider),
              icon: const Icon(Icons.refresh_rounded),
              label: Text(l10n.retry),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 14,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    LayoutConstants.radiusPill,
                  ),
                ),
              ),
            ),
          ] else
            Text(l10n.tapExtensionIcon),
        ],
      ),
    );
  }

  Widget _buildErrorState(
    BuildContext context,
    WidgetRef ref, {
    bool isOffline = false,
  }) {
    return RecoverableNetworkState(
      isOffline: isOffline,
      onRetry: () => ref.read(homeDataProvider.notifier).retry(),
      onOpenDownloads: () => const DownloadsRoute().go(context),
    );
  }

  Widget _buildLoading(BuildContext context, {bool hasFeatured = true}) =>
      _withGradientEdgeHint(
        Semantics(
          // Announce the whole placeholder once, not its decorative rails.
          container: true,
          liveRegion: true,
          excludeSemantics: true,
          label: AppLocalizations.of(context)!.loading,
          child: CustomScrollView(
            controller: _scrollController,
            slivers: [
              if (hasFeatured)
                SliverToBoxAdapter(child: _buildCarouselShimmer(context)),
              for (var i = 0; i < 3; i++)
                SliverToBoxAdapter(child: _buildListShimmer(context)),
            ],
          ),
        ),
      );

  Widget _buildCarouselShimmer(BuildContext context) {
    return HomeHeroFrame(
      builder: (context, heroHeight) => ShimmerPlaceholder.rectangular(
        width: double.infinity,
        height: heroHeight,
        borderRadius: 0,
      ),
    );
  }

  Widget _buildListShimmer(BuildContext context) {
    final (:cardWidth, :listHeight, :spacing, :horizontalPadding) =
        homePosterRailLayout(context, isPortrait: true);

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              horizontalPadding,
              LayoutConstants.spacingLg,
              horizontalPadding,
              LayoutConstants.spacingSm,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: ShimmerPlaceholder.rectangular(
                      width: 150,
                      height: 24,
                      borderRadius: 4,
                    ),
                  ),
                ),
                const SizedBox(width: LayoutConstants.spacingMd),
                ShimmerPlaceholder.rectangular(
                  width: 84,
                  height: 30,
                  borderRadius: 20,
                ),
              ],
            ),
          ),
          const SizedBox(height: LayoutConstants.spacingMd),
          SizedBox(
            height: listHeight,
            child: ListView.separated(
              padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
              scrollDirection: Axis.horizontal,
              itemCount: 10,
              separatorBuilder: (_, _) => SizedBox(width: spacing),
              itemBuilder: (context, index) {
                return SizedBox(
                  width: cardWidth,
                  height: listHeight,
                  child: const AnimePosterShimmer(),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
