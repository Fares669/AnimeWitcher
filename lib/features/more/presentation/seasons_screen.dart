import 'more_sidebar_shell.dart';

import 'package:flutter/material.dart';

import '../../../core/utils/localized_text.dart';

import 'package:animewitcher/shared/widgets/mouse_drag_refresh_indicator.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/underline_segment_tabs.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../core/extensions/native_provider_resolution.dart';
import '../../../core/utils/catalog_text_direction.dart';
import '../../../core/utils/offset_pager.dart';
import '../../../core/utils/request_generation.dart';
import '../../../core/utils/responsive_breakpoints.dart';
import '../../../shared/widgets/anime_catalog_shimmer.dart';
import '../../../shared/widgets/catalog_direction.dart';
import '../../../shared/widgets/multimedia_card.dart';
import '../../../shared/widgets/shimmer_placeholder.dart';
import 'more_catalog_card.dart';
import 'more_catalog_feedback.dart';

class SeasonsScreen extends ConsumerStatefulWidget {
  const SeasonsScreen({super.key});

  @override
  ConsumerState<SeasonsScreen> createState() => _SeasonsScreenState();
}

class _SeasonsScreenState extends ConsumerState<SeasonsScreen>
    with SingleTickerProviderStateMixin {
  late Future<_SeasonsBootstrap> _bootstrapFuture;
  late final TabController _tabController;
  final _bootstrapGeneration = RequestGeneration();
  int get _reloadGeneration => _bootstrapGeneration.current;
  bool _hidesEcchiAtLoad = false;
  bool _loadingConfig = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this, initialIndex: 1);
    _bootstrapFuture = _loadBootstrap();
  }

  @override
  void dispose() {
    _bootstrapGeneration.begin();
    _tabController.dispose();
    super.dispose();
  }

  AnimeWitcherProvider? _readCatalogProvider() {
    final active = ref.read(activeProviderProvider);
    return active?.supportsSeasons == true ? active : ref.nativeProvider;
  }

  Future<_SeasonsBootstrap> _loadBootstrap() async {
    final generationScope = _bootstrapGeneration;
    final generation = generationScope.begin();
    _loadingConfig = true;
    try {
      final provider = _readCatalogProvider();
      _hidesEcchiAtLoad =
          provider is AnimeWitcherNativeProvider &&
          provider.hidesEcchiInDiscovery;
      if (provider == null) {
        throw StateError('Season catalog provider is unavailable');
      }
      final config = await provider.getSeasonConfig();
      return _SeasonsBootstrap(
        provider: provider,
        config: config,
        generationScope: generationScope,
        generation: generation,
      );
    } finally {
      if (generationScope.isCurrent(generation)) _loadingConfig = false;
    }
  }

  Future<void> _refreshSeasons({
    bool waitForArchive = false,
    bool sourceChanged = false,
  }) async {
    if (!mounted || (_loadingConfig && !sourceChanged)) return;
    final future = _loadBootstrap();
    setState(() {
      _bootstrapFuture = future;
    });
    try {
      final data = await future;
      if (!waitForArchive || !mounted || !identical(_bootstrapFuture, future)) {
        return;
      }
      await data.allSeasons;
    } catch (_) {
      // The respective FutureBuilder owns recovery. The refresh gesture must
      // complete normally even if configuration fails before Archive loads.
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(accountDataRevisionProvider, (previous, next) {
      if (previous == next) return;
      final provider = _readCatalogProvider();
      // Account validation and sync also bump this revision. Of the account
      // state, only the native discovery filter affects these results.
      final hidesEcchi =
          provider is AnimeWitcherNativeProvider &&
          provider.hidesEcchiInDiscovery;
      if (hidesEcchi == _hidesEcchiAtLoad) return;
      _refreshSeasons(sourceChanged: true).ignore();
    });
    ref.listen(activeProviderProvider, (previous, next) {
      if (!identical(previous, next) &&
          (previous?.supportsSeasons == true ||
              next?.supportsSeasons == true)) {
        _refreshSeasons(sourceChanged: true).ignore();
      }
    });

    final embedded = MorePaneScope.of(context);
    final headerTop = appPageHeaderContentTopInset(context);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppPageAppBar(
        title: appText(context, english: 'Seasons', arabic: 'المواسم'),
        canPop: !embedded && Navigator.of(context).canPop(),
        onBack: () => Navigator.of(context).pop(),
      ),
      body: Padding(
        padding: EdgeInsets.only(top: headerTop),
        child: FutureBuilder<_SeasonsBootstrap>(
          future: _bootstrapFuture,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return Column(
                children: [
                  _SeasonTabs(controller: _tabController),
                  Expanded(
                    // Once loaded, TabBar and TabBarView already follow the
                    // controller; changing tabs must not rebuild the route.
                    child: ListenableBuilder(
                      listenable: _tabController,
                      builder: (context, _) => _tabController.index == 3
                          ? const _SeasonsLoadingBody(showSeasonTitle: false)
                          : const _SeasonsLoadingBody(showSeasonTitle: true),
                    ),
                  ),
                ],
              );
            }
            if (snapshot.hasError || !snapshot.hasData) {
              return CatalogFirstPageError(
                message: appText(
                  context,
                  english: 'Could not load seasons.',
                  arabic: 'تعذر تحميل بيانات المواسم',
                ),
                onRetry: _refreshSeasons,
              );
            }

            final data = snapshot.data!;
            return Column(
              children: [
                _SeasonTabs(controller: _tabController),
                Expanded(
                  child: TabBarView(
                    controller: _tabController,
                    children: [
                      for (var index = 0; index < 4; index++)
                        LazyTabChild(
                          controller: _tabController,
                          index: index,
                          builder: (context) => MouseDragRefreshIndicator(
                            onRefresh: () =>
                                _refreshSeasons(waitForArchive: index == 3),
                            child: _tabBody(data, index),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _tabBody(_SeasonsBootstrap data, int index) {
    final label = switch (index) {
      0 => data.config.past,
      1 => data.config.current,
      2 => data.config.next,
      _ => null,
    };
    if (label != null && label.trim().isEmpty) {
      return CatalogFirstPageError(
        message: appText(
          context,
          english: 'Could not load this season.',
          arabic: 'تعذر تحميل بيانات الموسم',
        ),
        onRetry: _refreshSeasons,
      );
    }
    switch (index) {
      case 0:
        return _SeasonGrid(
          key: ValueKey('past-${data.config.past}-$_reloadGeneration'),
          catalog: data.catalog(index, data.config.past),
          showSeasonTitle: true,
          emptyLabel: appText(
            context,
            english: 'No anime from the previous season.',
            arabic: 'لا توجد أعمال في الموسم السابق',
          ),
        );
      case 1:
        return _SeasonGrid(
          key: ValueKey('current-${data.config.current}-$_reloadGeneration'),
          catalog: data.catalog(index, data.config.current),
          showSeasonTitle: true,
          emptyLabel: appText(
            context,
            english: 'No anime this season.',
            arabic: 'لا توجد أعمال في الموسم الحالي',
          ),
        );
      case 2:
        return _SeasonGrid(
          key: ValueKey('next-${data.config.next}-$_reloadGeneration'),
          catalog: data.catalog(index, data.config.next),
          showSeasonTitle: true,
          emptyLabel: appText(
            context,
            english: 'No anime announced for next season.',
            arabic: 'لا توجد أعمال في الموسم القادم',
          ),
        );
      default:
        return FutureBuilder<List<_SeasonArchiveYear>>(
          key: ValueKey('other-seasons-$_reloadGeneration'),
          future: data.allSeasons,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const _SeasonsLoadingBody(showSeasonTitle: false);
            }
            if (snapshot.hasError || !snapshot.hasData) {
              return CatalogFirstPageError(
                message: appText(
                  context,
                  english: 'Could not load seasons.',
                  arabic: 'تعذر تحميل بيانات المواسم',
                ),
                onRetry: () => _refreshSeasons(waitForArchive: true).ignore(),
              );
            }
            return _OtherSeasonsList(years: snapshot.requireData);
          },
        );
    }
  }
}

/// Settings `seasons.past|current|next` string shown as-is above the grid.
class SeasonListTitle extends StatelessWidget {
  const SeasonListTitle({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final displayTitle = _seasonDisplayLabel(context, title);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Align(
        alignment: Alignment.center,
        child: Text(
          displayTitle,
          textDirection: catalogTextDirection(
            displayTitle,
            fallback: Directionality.of(context),
          ),
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleLarge
              ?.copyWith(fontWeight: FontWeight.w800),
        ),
      ),
    );
  }
}

/// Loading counterpart of [SeasonListTitle]. It reserves one scaled headline
/// line while the real season/year string is still unknown.
class SeasonListTitleSkeleton extends StatelessWidget {
  const SeasonListTitleSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.titleLarge;
    final fontSize = MediaQuery.textScalerOf(context)
        .scale(style?.fontSize ?? 22);
    final height = fontSize * (style?.height ?? 1.2);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Align(
        alignment: Alignment.center,
        child: ShimmerPlaceholder.rectangular(
          key: const ValueKey('season-title-loading-skeleton'),
          width: 156,
          height: height,
          borderRadius: 6,
        ),
      ),
    );
  }
}

class _SeasonsLoadingBody extends StatelessWidget {
  const _SeasonsLoadingBody({required this.showSeasonTitle});

  final bool showSeasonTitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showSeasonTitle) const SeasonListTitleSkeleton(),
        const Expanded(child: AnimeCatalogShimmer()),
      ],
    );
  }
}

class _SeasonsBootstrap {
  final AnimeWitcherProvider provider;
  final ProviderSeasonConfig config;
  final RequestGeneration generationScope;
  final int generation;

  // Parse and sort the archive once per config/provider generation, only
  // when Archive is opened. Tab visits can rebuild without scanning it again.
  late final Future<List<_SeasonArchiveYear>> allSeasons = _loadArchive();

  Future<List<_SeasonArchiveYear>> _loadArchive() async {
    final labels = await provider.getAllSeasons();
    // Refresh or source changes can supersede an in-flight archive without
    // invalidating the provider's cache. Skip the retired UI projection.
    return generationScope.isCurrent(generation)
        ? _groupArchiveYears(labels)
        : const [];
  }

  // Retain cheap paging/scroll data, not entire trees of offscreen cards.
  final _catalogs = <int, _SeasonCatalog>{};

  _SeasonCatalog catalog(int tab, String season) => _catalogs.putIfAbsent(
    tab,
    () => _SeasonCatalog(provider, season, generationScope, generation),
  );

  _SeasonsBootstrap({
    required this.provider,
    required this.config,
    required this.generationScope,
    required this.generation,
  });
}

class _SeasonTabs extends StatelessWidget {
  final TabController controller;

  const _SeasonTabs({required this.controller});

  @override
  Widget build(BuildContext context) {
    final labels = appUsesEnglish(context)
        ? const <String>['Previous', 'Current', 'Upcoming', 'Other seasons']
        : const <String>['السابق', 'الحالي', 'القادم', 'المواسم الأخرى'];
    const icons = <IconData>[
      Icons.history_rounded,
      Icons.play_circle_outline_rounded,
      Icons.upcoming_outlined,
      Icons.calendar_month_outlined,
    ];
    return FilterStyleTabBar(
      controller: controller,
      tabs: [
        for (var i = 0; i < labels.length; i++)
          FilterStyleTab(label: labels[i], icon: icons[i]),
      ],
    );
  }
}

const _archiveSeasonNames = <String>['شتاء', 'ربيع', 'صيف', 'خريف'];
const _englishArchiveSeasonNames = <String>[
  'Winter',
  'Spring',
  'Summer',
  'Autumn',
];

String _seasonDisplayLabel(BuildContext context, String season) {
  if (!appUsesEnglish(context)) return season;
  final parts = _archiveSeasonKey(season);
  if (parts == null) return season;
  final (index, year) = parts;
  return '${_englishArchiveSeasonNames[index]} $year';
}

final _archiveSeasonPattern = RegExp(r'^(شتاء|ربيع|صيف|خريف)\s+عام\s+(\d{4})$');

// The native provider generates a fixed Arabic label and four ASCII digits.
// Leave custom or whitespace-variant labels to the existing parser.
(int, int)? _archiveSeasonKey(String value) {
  final canonical = _canonicalArchiveSeasonKey(value);
  if (canonical != null) return canonical;
  final match = _archiveSeasonPattern.firstMatch(value);
  if (match == null) return null;
  final year = int.tryParse(match.group(2)!);
  if (year == null) return null;
  return (_archiveSeasonNames.indexOf(match.group(1)!), year);
}

(int, int)? _canonicalArchiveSeasonKey(String value) {
  final digitsStart = value.length - 4;
  if (digitsStart != 9 && digitsStart != 8) return null;
  final season = switch (value.codeUnitAt(0)) {
    0x0634 when digitsStart == 9 && value.startsWith('شتاء عام ') => 0,
    0x0631 when digitsStart == 9 && value.startsWith('ربيع عام ') => 1,
    0x0635 when digitsStart == 8 && value.startsWith('صيف عام ') => 2,
    0x062e when digitsStart == 9 && value.startsWith('خريف عام ') => 3,
    _ => -1,
  };
  if (season < 0) return null;
  var year = 0;
  for (var index = digitsStart; index < value.length; index++) {
    final digit = value.codeUnitAt(index) - 0x30;
    if (digit < 0 || digit > 9) return null;
    year = year * 10 + digit;
  }
  return (season, year);
}

class _SeasonArchiveYear {
  _SeasonArchiveYear(this.year);

  final int year;
  String? _winter, _spring, _summer, _autumn;

  // Only used while grouping, before the archive list is published.
  void _storeSeason(int index, String value) {
    switch (index) {
      case 0:
        _winter = value;
      case 1:
        _spring = value;
      case 2:
        _summer = value;
      case 3:
        _autumn = value;
    }
  }

  String? seasonAt(int index) => switch (index) {
    0 => _winter,
    1 => _spring,
    2 => _summer,
    _ => _autumn,
  };
}

List<_SeasonArchiveYear> _groupArchiveYears(List<String> allSeasons) {
  final grouped = <int, _SeasonArchiveYear>{};
  for (final raw in allSeasons) {
    final value = raw.trim();
    final key = _archiveSeasonKey(value);
    if (key == null) continue;
    final (season, year) = key;
    // Preserve the exact supplied label and last occurrence for this slot.
    grouped
        .putIfAbsent(year, () => _SeasonArchiveYear(year))
        ._storeSeason(season, value);
  }
  final years = grouped.values.toList()
    ..sort((a, b) => b.year.compareTo(a.year));
  return List<_SeasonArchiveYear>.unmodifiable(years);
}

class _OtherSeasonsList extends StatelessWidget {
  final List<_SeasonArchiveYear> years;

  const _OtherSeasonsList({required this.years});

  @override
  Widget build(BuildContext context) {
    if (years.isEmpty) {
      return CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Text(
                appText(
                  context,
                  english: 'No other seasons.',
                  arabic: 'لا توجد مواسم أخرى',
                ),
              ),
            ),
          ),
        ],
      );
    }

    // Archive buttons differ in label and availability, not styling. One
    // theme-bound style also serves rows that mount later during scrolling.
    final colors = Theme.of(context).colorScheme;
    final buttonStyle = FilledButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 13),
      backgroundColor: colors.primary,
      disabledBackgroundColor: colors.surfaceContainerHighest,
      disabledForegroundColor: colors.onSurfaceVariant.withValues(alpha: 0.35),
      shape: const StadiumBorder(),
    );

    final font = Theme.of(context).textTheme.labelLarge?.fontSize ?? 14;
    final targetWidth = MediaQuery.textScalerOf(context).scale(font) * 3.6 + 12;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Preserve the familiar four columns when they fit. In an enlarged
        // Arabic layout give whole words their own room instead of squeezing
        // every button down to the default text size.
        final available = constraints.maxWidth - 32;
        final columns = available >= targetWidth * 4 + 24
            ? 4
            : available >= targetWidth * 2 + 8
            ? 2
            : 1;
        return ListView.separated(
          key: const PageStorageKey<String>('other-seasons'),
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 110),
          itemCount: years.length,
          separatorBuilder: (_, _) => Divider(
            height: 1,
            color: Theme.of(context).dividerColor.withValues(alpha: 0.55),
          ),
          itemBuilder: (context, index) {
            final group = years[index];
            final year = group.year;
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Semantics(
                      header: true,
                      child: Text(
                        '$year',
                        key: ValueKey('other-season-year-$year'),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  for (
                    var start = 0;
                    start < _archiveSeasonNames.length;
                    start += columns
                  ) ...[
                    if (start > 0) const SizedBox(height: 8),
                    Row(
                      children: [
                        for (var i = start; i < start + columns; i++) ...[
                          if (i > start) const SizedBox(width: 8),
                          Expanded(
                            child: _SeasonYearButton(
                              label: (appUsesEnglish(context)
                                  ? _englishArchiveSeasonNames
                                  : _archiveSeasonNames)[i],
                              year: year,
                              season: group.seasonAt(i),
                              style: buttonStyle,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _SeasonYearButton extends StatelessWidget {
  final String label;
  final int year;
  final String? season;
  final ButtonStyle style;

  const _SeasonYearButton({
    required this.label,
    required this.year,
    required this.season,
    required this.style,
  });

  @override
  Widget build(BuildContext context) {
    final fullSeason = season;
    return FilledButton(
      onPressed: fullSeason == null
          ? null
          : () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => _SeasonResultsScreen(season: fullSeason),
                ),
              );
            },
      style: style,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          label,
          maxLines: 1,
          semanticsLabel: appUsesEnglish(context)
              ? '$label $year'
              : '$label عام $year',
        ),
      ),
    );
  }
}

class _SeasonResultsScreen extends ConsumerWidget {
  const _SeasonResultsScreen({required this.season});

  final String season;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(activeProviderProvider);
    final source = active?.supportsSeasons == true
        ? active
        : ref.nativeProvider;
    // A year is a pushed route and can remain open while the parent tabs
    // refresh. Retire only rows from an old source or discovery policy, not
    // after unrelated account syncs.
    final filtered =
        source is AnimeWitcherNativeProvider &&
        ref.watch(
          accountDataRevisionProvider.select(
            (_) => source.hidesEcchiInDiscovery,
          ),
        );
    final headerTop = appPageHeaderContentTopInset(context);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppPageAppBar(
        title: _seasonDisplayLabel(context, season),
        canPop: !MorePaneScope.of(context) && Navigator.of(context).canPop(),
        onBack: () => Navigator.of(context).pop(),
      ),
      body: source == null
          ? Center(
              child: Text(
                appText(
                  context,
                  english: 'Could not load seasons.',
                  arabic: 'تعذر تحميل بيانات المواسم',
                ),
              ),
            )
          : _ArchiveResults(
              key: ValueKey((ObjectKey(source), filtered)),
              provider: source,
              season: season,
              headerTop: headerTop,
            ),
    );
  }
}

class _ArchiveResults extends StatefulWidget {
  const _ArchiveResults({
    super.key,
    required this.provider,
    required this.season,
    required this.headerTop,
  });
  final AnimeWitcherProvider provider;
  final String season;
  final double headerTop;
  @override
  State<_ArchiveResults> createState() => _ArchiveResultsState();
}

class _ArchiveResultsState extends State<_ArchiveResults> {
  final _requests = RequestGeneration();
  late _SeasonCatalog _catalog = _newCatalog();
  bool _refreshFailed = false;
  bool _refreshing = false;

  _SeasonCatalog _newCatalog() => _SeasonCatalog(
    widget.provider,
    widget.season,
    _requests,
    _requests.begin(),
  );

  Future<void> _refresh() async {
    if (_refreshing) return;
    final replacement = _newCatalog();
    setState(() {
      _refreshing = true;
      _refreshFailed = false;
    });
    await replacement.loadNext();
    if (!mounted || !replacement.isCurrent) return;
    setState(() {
      _refreshing = false;
      // Do not discard successful pages on a transient offline refresh.
      _refreshFailed =
          replacement.pager.error != null && _catalog.pager.items.isNotEmpty;
      if (!_refreshFailed) _catalog = replacement;
    });
  }

  @override
  void dispose() {
    _requests.begin();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Expanded(
        child: MouseDragRefreshIndicator(
          onRefresh: _refresh,
          child: _SeasonGrid(
            key: ObjectKey(_catalog),
            catalog: _catalog,
            topPadding: widget.headerTop,
            emptyLabel: appText(
              context,
              english: 'No anime in this season.',
              arabic: 'لا توجد أعمال في هذا الموسم',
            ),
          ),
        ),
      ),
      if (_refreshFailed)
        CatalogRecoveryNotice(
          message: appText(
            context,
            english: 'Could not refresh this season. Showing previous results.',
            arabic: 'تعذر تحديث الموسم، يتم عرض النتائج السابقة',
          ),
          onRetry: _refresh,
        ),
    ],
  );
}

class _SeasonCatalog {
  _SeasonCatalog(this.provider, this.season, this._scope, this._generation);

  final AnimeWitcherProvider provider;
  final String season;
  final RequestGeneration _scope;
  final int _generation;
  bool get isCurrent => _scope.isCurrent(_generation);
  final pager = OffsetPager<MultimediaItem>(keyOf: multimediaItemPageKey);
  double scrollOffset = 0;
  bool requested = false;
  Future<void>? pending;

  Future<void> loadNext() {
    requested = true;
    return pending ??= pager
        .loadNext((offset) async {
          final page = await provider.getSeasonPage(
            season,
            offset: offset,
            limit: 30,
          );
          if (!isCurrent) {
            // A tab may be evicted while its data still belongs to this route.
            // Only a new catalogue generation or a closed route retires the page.
            return (
              items: const <MultimediaItem>[],
              nextOffset: offset,
              hasMore: false,
            );
          }
          if (page.hasMore && page.nextOffset <= offset) {
            throw StateError('Season cursor did not advance');
          }
          return (
            items: page.items,
            nextOffset: page.nextOffset,
            hasMore: page.hasMore,
          );
        })
        .whenComplete(() {
          pending = null;
        });
  }
}

class _SeasonGrid extends StatefulWidget {
  final _SeasonCatalog catalog;
  final double topPadding;
  final String emptyLabel;
  final bool showSeasonTitle;

  const _SeasonGrid({
    super.key,
    required this.catalog,
    this.topPadding = 0,
    required this.emptyLabel,
    this.showSeasonTitle = false,
  });

  @override
  State<_SeasonGrid> createState() => _SeasonGridState();
}

class _SeasonGridState extends State<_SeasonGrid> {
  late final ScrollController _controller = ScrollController(
    initialScrollOffset: widget.catalog.scrollOffset,
    keepScrollOffset: false,
  );

  OffsetPager<MultimediaItem> get _pager => widget.catalog.pager;
  String get _season => widget.catalog.season;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onScroll);
    if (widget.catalog.pending case final pending?) {
      // The previous grid may have left the viewport during a page request.
      _redrawWhenLoaded(pending);
    } else if (!widget.catalog.requested) {
      _loadNext();
    }
  }

  void _onScroll() {
    if (!_controller.hasClients) return;
    final position = _controller.position;
    widget.catalog.scrollOffset = position.pixels.clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (position.pixels > position.minScrollExtent &&
        position.maxScrollExtent > position.minScrollExtent &&
        _pager.shouldLoadMore(_controller)) {
      _loadNext();
    }
  }

  Future<void> _loadNext() async {
    if (!widget.catalog.isCurrent || _pager.loading || !_pager.hasMore) return;
    final future = widget.catalog.loadNext();
    setState(() {});
    await _redrawWhenLoaded(future);
  }

  Future<void> _redrawWhenLoaded(Future<void> future) async {
    await future;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDesktop = context.isDesktop;
    final loading = _pager.loading && widget.catalog.isCurrent;
    final initialLoading = _pager.items.isEmpty && loading;
    final extra = loading
        ? AnimeCatalogShimmer.loadMoreCount
        : (widget.catalog.isCurrent && _pager.hasMore ? 1 : 0);
    return CatalogDirection(
      child: CustomScrollView(
        controller: _controller,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (widget.topPadding > 0)
            SliverToBoxAdapter(child: SizedBox(height: widget.topPadding)),
          if (widget.showSeasonTitle && _season.trim().isNotEmpty)
            SliverToBoxAdapter(child: SeasonListTitle(title: _season)),
          if (_pager.items.isEmpty && !initialLoading)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _pager.error != null
                  ? CatalogFirstPageError(
                      message: appText(
                        context,
                        english: 'Could not load anime for this season.',
                        arabic: 'تعذر تحميل أعمال الموسم',
                      ),
                      onRetry: _loadNext,
                    )
                  : Center(
                      child: _pager.hasMore
                          ? TextButton.icon(
                              icon: const Icon(Icons.expand_more_rounded),
                              onPressed: _loadNext,
                              label: Text(
                                appText(
                                  context,
                                  english: 'Load more',
                                  arabic: 'تحميل المزيد',
                                ),
                                textAlign: TextAlign.center,
                              ),
                            )
                          : Text(
                              widget.emptyLabel,
                              textAlign: TextAlign.center,
                            ),
                    ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                MultimediaCardLayout.catalogGridHorizontalPadding(context),
                16,
                MultimediaCardLayout.catalogGridHorizontalPadding(context),
                110,
              ),
              sliver: SliverGrid(
                gridDelegate: ResponsiveBreakpoints.animeGridDelegate(
                  context,
                  maxCrossAxisExtent: isDesktop ? 240 : 150,
                  childAspectRatio: MultimediaCardLayout.gridAspectRatio(
                    isPortrait: true,
                    isDesktop: isDesktop,
                  ),
                  crossAxisSpacing:
                      MultimediaCardLayout.catalogGridCrossAxisSpacing(context),
                  mainAxisSpacing:
                      MultimediaCardLayout.catalogGridMainAxisSpacing(context),
                  handsetPortraitCrossAxisCount:
                      MultimediaCardLayout.handsetPortraitGridColumns,
                  horizontalPadding:
                      MultimediaCardLayout.catalogGridHorizontalPadding(
                        context,
                      ),
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    if (initialLoading ||
                        (index >= _pager.items.length && loading)) {
                      const poster = RepaintBoundary(
                        child: AnimePosterShimmer(),
                      );
                      if (index != _pager.items.length) return poster;
                      return Semantics(
                        liveRegion: true,
                        container: true,
                        excludeSemantics: true,
                        label: initialLoading
                            ? appText(
                                context,
                                english:
                                    'Loading ${_seasonDisplayLabel(context, _season)} anime',
                                arabic: 'جارٍ تحميل أعمال $_season',
                              )
                            : appText(
                                context,
                                english:
                                    'Loading more ${_seasonDisplayLabel(context, _season)} anime',
                                arabic: 'جارٍ تحميل المزيد من أعمال $_season',
                              ),
                        child: poster,
                      );
                    }
                    if (index >= _pager.items.length) {
                      final retry = _pager.error != null;
                      final label = retry
                          ? appText(
                              context,
                              english: 'Try again',
                              arabic: 'إعادة المحاولة',
                            )
                          : appText(
                              context,
                              english: 'Load more',
                              arabic: 'تحميل المزيد',
                            );
                      return Center(
                        child: IconButton(
                          tooltip: label,
                          onPressed: _loadNext,
                          icon: Icon(
                            retry
                                ? Icons.refresh_rounded
                                : Icons.expand_more_rounded,
                            semanticLabel: appText(
                              context,
                              english:
                                  '$label, ${_seasonDisplayLabel(context, _season)}',
                              arabic: '$label، $_season',
                            ),
                          ),
                        ),
                      );
                    }
                    final item = _pager.items[index];
                    return MoreCatalogCard(
                      key: ValueKey(multimediaItemPageKey(item)),
                      scope: 'season-$_season',
                      item: item,
                      index: index,
                    );
                  },
                  // MultimediaCard is already a repaint boundary.
                  addRepaintBoundaries: false,
                  childCount: initialLoading
                      ? (isDesktop ? 18 : 12)
                      : _pager.items.length + extra,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
