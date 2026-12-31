import 'package:flutter/material.dart';
import 'package:flutter/painting.dart' show PaintingBinding;
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/utils/episode_label.dart';
import 'package:animewitcher/core/utils/episode_order.dart';
import 'package:animewitcher/core/utils/layout_constants.dart';
import 'package:animewitcher/shared/widgets/custom_widgets.dart';
import 'package:animewitcher/shared/widgets/list_row_reveal.dart';
import 'package:animewitcher/shared/widgets/paged_rail.dart';

import '../../../library/presentation/history_provider.dart';

import '../details_controller.dart';

import 'episode_card.dart';
import 'episode_browse.dart';
import 'episode_download_index.dart';
import 'episode_search.dart';
import 'episode_view_mode.dart';
import 'desktop_episode_loading.dart';
import 'details_hero_actions.dart';
import 'details_rotating_arrow.dart';

import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';

import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/utils/responsive_breakpoints.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/core/utils/localized_text.dart';

// A selection changes the individual cards, not the list projection.
class _EpisodeListInputs {
  const _EpisodeListInputs({
    this.episodes = const <Episode>[],
    this.ascending = true,
    this.isMovie = false,
    this.dubStatus = DubStatus.none,
  });

  factory _EpisodeListInputs.from(DetailsState state) => _EpisodeListInputs(
    episodes: state.seasonMap[state.selectedSeason] ?? const <Episode>[],
    ascending: state.isAscending,
    isMovie: state.isMovie,
    dubStatus: state.selectedDubStatus,
  );

  final List<Episode> episodes;
  final bool ascending;
  final bool isMovie;
  final DubStatus dubStatus;

  @override
  bool operator ==(Object other) =>
      other is _EpisodeListInputs &&
      identical(episodes, other.episodes) &&
      ascending == other.ascending &&
      isMovie == other.isMovie &&
      dubStatus == other.dubStatus;

  @override
  int get hashCode =>
      Object.hash(identityHashCode(episodes), ascending, isMovie, dubStatus);
}

class _EpisodePresentation {
  _EpisodePresentation({
    required List<Episode> episodes,
    required this.ascending,
    required bool isMovie,
    required this.selectedDubStatus,
  }) {
    final standalone =
        !isMovie &&
        isStandaloneEpisodeCatalog(
          episodes.map(
            (episode) => (serverName: episode.serverName, name: episode.name),
          ),
        );
    if (isMovie || standalone) {
      showLanguageToggle = false;
      ordered = episodesInDisplayOrder(episodes, ascending: ascending);
      return;
    }

    var hasDubbed = false;
    var hasSubbed = false;
    final matching = selectedDubStatus == DubStatus.none ? null : <Episode>[];
    var index = 0;
    while (index < episodes.length && !(hasDubbed && hasSubbed)) {
      final episode = episodes[index++];
      final status = episode.dubStatus;
      hasDubbed |= status == DubStatus.dubbed;
      hasSubbed |= status == DubStatus.subbed;
      if (matching != null && status == selectedDubStatus)
        matching.add(episode);
    }
    showLanguageToggle = hasDubbed && hasSubbed;
    if (matching == null) {
      ordered = episodesInDisplayOrder(episodes, ascending: ascending);
    } else {
      for (; index < episodes.length; index++) {
        final episode = episodes[index];
        if (episode.dubStatus == selectedDubStatus) matching.add(episode);
      }
      // The exact filtered display list is already owned by this projection.
      // Reverse it in place instead of materializing another set of rows.
      if (!ascending) {
        for (
          var left = 0, right = matching.length - 1;
          left < right;
          left++, right--
        ) {
          final first = matching[left];
          matching[left] = matching[right];
          matching[right] = first;
        }
      }
      ordered = matching;
    }
  }

  final bool ascending;
  final DubStatus selectedDubStatus;
  late final bool showLanguageToggle;
  late final List<Episode> ordered;
  late final List<List<Episode>> ranges = episodeRangesApply(ordered.length)
      ? episodeRanges(ordered, borrowUnchangedRows: true)
      : const <List<Episode>>[];

  ({List<Episode> source, EpisodeSearchQuery query, List<Episode> rows})?
  _matchedSearch;

  List<Episode> rowsMatchingSearch(
    List<Episode> source,
    EpisodeSearchQuery? search,
  ) {
    if (search == null || search.isEmpty) {
      _matchedSearch = null;
      return source;
    }
    final previous = _matchedSearch;
    var candidates = source;
    if (previous != null && identical(previous.source, source)) {
      if (search.hasSameNeedle(previous.query)) return previous.rows;
      if (search.refines(previous.query)) candidates = previous.rows;
    }
    final rows = candidates
        .where((episode) => search.matches(episode.episode, episode.name))
        .toList(growable: false);
    _matchedSearch = (source: source, query: search, rows: rows);
    return rows;
  }

  int? _projectedRangeIndex;
  List<Episode>? _projectedRange;
  bool? _distinctBrowseUrls;

  List<Episode>? _alignedRange(int index) {
    if (_distinctBrowseUrls == false) return null;
    final block = ranges[index];
    final start = ascending
        ? index * episodeRangeSize
        : ordered.length - index * episodeRangeSize - block.length;
    for (var offset = 0; offset < block.length; offset++) {
      final local = ascending ? offset : block.length - offset - 1;
      if (!identical(ordered[start + offset], block[local])) return null;
    }
    // A real alias elsewhere in the catalog is part of the range under the
    // old URL-based rule. Prove uniqueness once, retaining only this bool.
    final distinct = _distinctBrowseUrls ??= _proveDistinctBrowseUrls();
    if (!distinct) return null;
    return ascending ? block : block.reversed.toList(growable: false);
  }

  bool _proveDistinctBrowseUrls() {
    final urls = <String>{};
    return ordered.every((episode) => urls.add(episode.url));
  }

  // Range membership uses the static list and display order only. Searching
  // and live watch/download filters can reuse it without revisiting the
  // entire season. Retain only the current range, never its live results.
  List<Episode> rowsInBrowseRange(int? index) {
    if (index == null || index < 0 || index >= ranges.length) {
      _projectedRangeIndex = null;
      _projectedRange = null;
      return ordered;
    }
    if (index != _projectedRangeIndex) {
      _projectedRange =
          _alignedRange(index) ??
          episodeRowsInRange(ordered, ranges[index]).toList(growable: false);
      _projectedRangeIndex = index;
    }
    return _projectedRange!;
  }
}

bool _sameEpisodeRows(List<Episode> first, List<Episode> second) {
  if (identical(first, second)) return true;
  if (first.length != second.length) return false;
  for (var i = 0; i < first.length; i++) {
    if (!identical(first[i], second[i])) return false;
  }
  return true;
}

/// The controller may publish a fresh list of the same rows when watched
/// state changes. Reuse the static projection in that case, never the live
/// watch/download decisions. The controller replaces published season lists
/// rather than mutating them, and new row objects invalidate the memo.
_EpisodePresentation _useEpisodePresentation(
  List<Episode> episodes,
  _EpisodeListInputs details,
) {
  final memo =
      useRef<
        ({
          List<Episode> source,
          (bool, bool, DubStatus) options,
          _EpisodePresentation projection,
        })?
      >(null);
  final options = (details.ascending, details.isMovie, details.dubStatus);
  final previous = memo.value;
  if (previous != null &&
      previous.options == options &&
      _sameEpisodeRows(previous.source, episodes)) {
    if (!identical(previous.source, episodes)) {
      memo.value = (
        source: episodes,
        options: options,
        projection: previous.projection,
      );
    }
    return previous.projection;
  }
  final projection = _EpisodePresentation(
    episodes: episodes,
    ascending: details.ascending,
    isMovie: details.isMovie,
    selectedDubStatus: details.dubStatus,
  );
  memo.value = (source: episodes, options: options, projection: projection);
  return projection;
}

List<Episode> _browseDetailsEpisodes(
  WidgetRef ref, {
  required MultimediaItem parentItem,
  required _EpisodePresentation presentation,
  required EpisodeBrowseState browseState,
  EpisodeSearchQuery? search,
  required bool showRangeMenu,
}) {
  final filter = browseState.filter.value;
  final candidates = presentation.rowsMatchingSearch(
    presentation.rowsInBrowseRange(
      showRangeMenu ? browseState.rangeIndex.value : null,
    ),
    search,
  );
  if (filter == EpisodeListFilter.all) return candidates;
  EpisodeWatchRepository? watchRepository;
  EpisodeDownloadMembership? completed;
  if (filter == EpisodeListFilter.unwatched) {
    ref.watch(episodeWatchRevisionProvider);
    watchRepository = ref.watch(episodeWatchRepositoryProvider);
  } else if (filter == EpisodeListFilter.downloaded) {
    final scope = ref.watch(
      episodeDownloadScopeProvider((
        provider: parentItem.provider,
        url: parentItem.url,
      )),
    );
    completed = ref.watch(
      episodeDownloadsForDetailsProvider(scope)
          .select((index) => index.completedEpisodes),
    );
  }
  return browseEpisodes(
    ordered: candidates,
    rangeIndex: null,
    filter: filter,
    isWatched: (episode) =>
        episodeIsWatchedFor(watchRepository!, parentItem, episode),
    isDownloaded: (episode) => completed!.contains(episode.url.trim()),
  );
}

/// What the play button should say for [itemUrl] right now.
///
/// "Play" until there is somewhere to pick up from, then "Resume", and either
/// with the episode named after it — the season too, unless there is only one
/// and naming it would be noise.
///
/// The desktop hero and the handset button row both put this on their own
/// button, and a label that reads one way in one place and another way in the
/// other would be its own small bug.
String detailsPlayActionLabel(
  BuildContext context,
  WidgetRef ref, {
  required MultimediaItem item,
  required String itemUrl,
}) {
  final l10n = AppLocalizations.of(context)!;
  // The target may be unchanged when its saved playback position changes.
  ref.watch(watchHistoryProvider);
  final historyRepo = ref.watch(historyRepositoryProvider);
  final targetEpisode = ref.watch(
    detailsControllerProvider(itemUrl).select((s) => s.targetEpisode),
  );
  final isMovie = ref.watch(
    detailsControllerProvider(itemUrl).select((s) => s.isMovie),
  );
  final seasonMap = ref.watch(
    detailsControllerProvider(itemUrl).select((s) => s.seasonMap),
  );

  return _detailsPlayLabel(
    l10n,
    position: _detailsPlayPosition(historyRepo, item, targetEpisode),
    targetEpisode: targetEpisode,
    isMovie: isMovie,
    isSingleSeason: seasonMap.length <= 1,
  );
}

int _detailsPlayPosition(
  HistoryRepository historyRepo,
  MultimediaItem item,
  Episode? targetEpisode,
) => targetEpisode == null
    ? historyPositionForItem(historyRepo, item)
    : historyPositionForItem(
        historyRepo,
        item,
        episodeUrl: targetEpisode.url,
        season: targetEpisode.season,
        episode: targetEpisode.episode,
      );

String _detailsPlayLabel(
  AppLocalizations l10n, {
  required int position,
  required Episode? targetEpisode,
  required bool isMovie,
  required bool isSingleSeason,
}) {
  final label = position > 5000 ? l10n.resume : l10n.play;
  if (targetEpisode == null || isMovie) return label;
  if (targetEpisode.serverName.trim().isNotEmpty) {
    return '$label ${targetEpisode.serverName}';
  }

  return isSingleSeason
      ? l10n.playEpisodeOnly(label, targetEpisode.episode)
      : l10n.playEpisode(label, targetEpisode.season, targetEpisode.episode);
}

class DetailsSeasonListWrapper extends ConsumerWidget {
  const DetailsSeasonListWrapper({
    super.key,
    required this.itemUrl,
    this.bottomInset = 0,
  });

  final String itemUrl;
  final double bottomInset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final seasonMap = ref.watch(
      detailsControllerProvider(itemUrl).select((s) => s.seasonMap),
    );
    if (seasonMap.keys.length <= 1) return const SizedBox.shrink();

    final selectedSeason = ref.watch(
      detailsControllerProvider(itemUrl).select((s) => s.selectedSeason),
    );
    final seasons = seasonMap.keys.toList()..sort();

    return SizedBox(
      height: 40 + bottomInset,
      child: ListView.separated(
        padding: EdgeInsets.only(bottom: bottomInset),
        scrollDirection: Axis.horizontal,
        itemCount: seasons.length,
        separatorBuilder: (_, _) =>
            const SizedBox(width: LayoutConstants.spacingXs),
        itemBuilder: (context, index) {
          final s = seasons[index];
          final isSelected = s == selectedSeason;
          return FilterChip(
            label: Text(AppLocalizations.of(context)!.seasonWithNumber(s)),
            selected: isSelected,
            onSelected: (_) => ref
                .read(detailsControllerProvider(itemUrl).notifier)
                .setSeason(s),
            backgroundColor: isSelected
                ? Theme.of(context).colorScheme.primaryContainer
                : null,
            labelStyle: TextStyle(
              color: isSelected
                  ? Theme.of(context).colorScheme.onPrimaryContainer
                  : null,
            ),
          );
        },
      ),
    );
  }
}

class DetailsActionButtons extends HookConsumerWidget {
  final MultimediaItem item;
  final MultimediaItem? details;
  final String itemUrl;
  final bool vertical;

  const DetailsActionButtons({
    super.key,
    required this.item,
    required this.details,
    required this.itemUrl,
    this.vertical = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(watchHistoryProvider);
    final historyRepo = ref.watch(historyRepositoryProvider);
    final targetEpisode = ref.watch(
      detailsControllerProvider(itemUrl).select((s) => s.targetEpisode),
    );
    final isLaunching = ref.watch(
      detailsControllerProvider(itemUrl).select((s) => s.isLaunching),
    );
    final isMovie = ref.watch(
      detailsControllerProvider(itemUrl).select((s) => s.isMovie),
    );
    final seasonMap = ref.watch(
      detailsControllerProvider(itemUrl).select((s) => s.seasonMap),
    );
    final isSingleSeason = seasonMap.keys.length <= 1;

    final playFocusNode = useFocusNode();
    final isTv = ref.watch(deviceProfileProvider).asData?.value.isTv ?? false;
    final isMobile = context.isMobile;

    final btnPadding = EdgeInsets.symmetric(
      vertical: isMobile
          ? LayoutConstants.spacingSm
          : LayoutConstants.spacingMd,
      horizontal: LayoutConstants.spacingMd,
    );

    final pos = _detailsPlayPosition(historyRepo, item, targetEpisode);
    final playLabel = _detailsPlayLabel(
      AppLocalizations.of(context)!,
      position: pos,
      targetEpisode: targetEpisode,
      isMovie: isMovie,
      isSingleSeason: isSingleSeason,
    );

    final playBtn = CustomButton(
      isPrimary: true,
      focusNode: playFocusNode,
      autofocus: true,
      onPressed:
          (details != null &&
              details!.episodes != null &&
              details!.episodes!.isNotEmpty)
          ? () async {
              await ref
                  .read(
                    detailsControllerProvider(detailsControllerKey(item))
                        .notifier,
                  )
                  .handlePlayPress(context, details!);

              // Phase 10 Fix: TV Focus restoration on return from player
              if (context.mounted && isTv) {
                playFocusNode.requestFocus();
              }
            }
          : null,
      child: Padding(
        padding: btnPadding,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: isLaunching
              ? [
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: LayoutConstants.spacingXs),
                  Text(AppLocalizations.of(context)!.resolving),
                ]
              : [
                  const Icon(Icons.play_arrow_rounded),
                  const SizedBox(width: LayoutConstants.spacingXs),
                  Flexible(
                    child: Text(
                      playLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
        ),
      ),
    );

    // Preferred quality is configured globally in Settings.
    // Movies and one-episode titles download from the episode card, not a
    // second primary button next to Play.
    final isLivestream = item.contentType == MultimediaContentType.livestream;

    Widget progressWidget = const SizedBox.shrink();
    final dur = pos <= 0 || isLivestream
        ? 0
        : targetEpisode == null
        ? historyDurationForItem(historyRepo, item)
        : historyDurationForItem(
            historyRepo,
            item,
            episodeUrl: targetEpisode.url,
            season: targetEpisode.season,
            episode: targetEpisode.episode,
          );
    if (dur > 0) {
      final progress = (pos / dur).clamp(0.0, 1.0);
      progressWidget = Padding(
        padding: const EdgeInsets.only(bottom: 16.0, left: 8.0, right: 8.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(100), // Stadium style
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 6,
                backgroundColor: Theme.of(context).colorScheme.onSurface
                    .withValues(alpha: 0.1),
                valueColor: AlwaysStoppedAnimation<Color>(
                  Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(
                  Icons.history_toggle_off_rounded,
                  size: 14,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 4),
                Text(
                  "${AppLocalizations.of(context)!.percentWatched((progress * 100).toInt())}${!isMovie && targetEpisode != null ? (isSingleSeason ? ' • E${targetEpisode.episode}' : ' • S${targetEpisode.season} E${targetEpisode.episode}') : ''}",
                  style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2,
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [progressWidget, playBtn],
    );
  }
}

/// One column in portrait; two side-by-side cards in phone landscape.
class SliverEpisodeCardGrid extends StatelessWidget {
  const SliverEpisodeCardGrid({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.mainAxisSpacing = 12,
    this.crossAxisSpacing = 8,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double mainAxisSpacing;
  final double crossAxisSpacing;

  @override
  Widget build(BuildContext context) {
    final crossAxisCount = ResponsiveBreakpoints.episodeCrossAxisCount(context);
    final rowCount = (itemCount / crossAxisCount).ceil();

    return SliverList.separated(
      itemCount: rowCount,
      separatorBuilder: (_, _) => SizedBox(height: mainAxisSpacing),
      itemBuilder: (context, rowIndex) {
        final startIndex = rowIndex * crossAxisCount;
        // A single card already determines its row height. IntrinsicHeight
        // adds a speculative layout pass to every newly visible episode.
        if (crossAxisCount == 1) return itemBuilder(context, startIndex);
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < crossAxisCount; i++)
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(
                      left: i == 0 ? 0 : crossAxisSpacing / 2,
                      right: i == crossAxisCount - 1 ? 0 : crossAxisSpacing / 2,
                    ),
                    child: startIndex + i < itemCount
                        ? itemBuilder(context, startIndex + i)
                        : const SizedBox.shrink(),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _EpisodeSearchEmpty extends StatelessWidget {
  const _EpisodeSearchEmpty(this.query);

  final String query;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Center(
        child: Semantics(
          liveRegion: true,
          child: Text(
            appText(
              context,
              english: 'No episode matches “$query”',
              arabic: 'لا توجد حلقة تطابق "$query"',
            ),
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

class SliverDetailsEpisodeList extends HookConsumerWidget {
  final MultimediaItem parentItem;
  final String itemUrl;
  final bool isMovie;
  final Animation<double>? transition;
  final Offset transitionOffset;
  final EpisodeBrowseState? browseState;
  final ValueNotifier<String>? search;
  final bool showRangeMenu;
  final Widget? seasonSelector;

  /// A sliver for pending, failed or empty data. Controls stay mounted
  /// separately so search focus does not change when the results arrive.
  final Widget? bodyPlaceholder;

  const SliverDetailsEpisodeList({
    super.key,
    required this.parentItem,
    required this.itemUrl,
    required this.isMovie,
    this.transition,
    this.transitionOffset = Offset.zero,
    this.browseState,
    this.search,
    this.showRangeMenu = true,
    this.seasonSelector,
    this.bodyPlaceholder,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inputs = isMovie
        ? const _EpisodeListInputs()
        : ref.watch(
            detailsControllerProvider(itemUrl).select(_EpisodeListInputs.from),
          );
    final episodes = inputs.episodes;
    final presentation = _useEpisodePresentation(episodes, inputs);
    // All lazy rows use one reveal clock and offset for the lifetime of
    // this mounted list. Share only that projection, not their render
    // objects, opacity layers, or listeners.
    final animation = transition;
    final readyRows = !isMovie && bodyPlaceholder == null && episodes.isNotEmpty;
    final rowReveal = useMemoized(
      () => animation == null || !readyRows
          ? null
          : ListRowRevealMotion(animation, transitionOffset),
      [ObjectKey(animation), transitionOffset, readyRows],
    );
    if (isMovie || (episodes.isEmpty && bodyPlaceholder == null)) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    final choices = browseState ?? defaultEpisodeBrowseState;
    final query = search ?? episodeSearchQuery;
    final controls = _buildControls(presentation);
    return ListenableBuilder(
      listenable: Listenable.merge([choices.listenable, query]),
      builder: (_, _) => Consumer(
        builder: (context, ref, _) => _buildSliverEpisodes(
          displayedEpisodes: bodyPlaceholder != null
              ? const <Episode>[]
              : _browseDetailsEpisodes(
                  ref,
                  parentItem: parentItem,
                  presentation: presentation,
                  browseState: choices,
                  search: EpisodeSearchQuery(query.value),
                  showRangeMenu: showRangeMenu,
                ),
          searchQuery: query.value,
          controls: controls,
          rowReveal: rowReveal,
        ),
      ),
    );
  }

  Widget _buildControls(_EpisodePresentation presentation) {
    return buildListControlsReveal(
      animation: transition,
      begin: transitionOffset,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: LayoutConstants.spacingMd),
            child: EpisodeBrowseBar(
              episodes: presentation.ordered,
              ranges: showRangeMenu ? presentation.ranges : null,
              showRangeMenu: showRangeMenu,
              keepFilterChipsTogether: true,
              state: browseState,
              leading: Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  DetailsEpisodeFilterBar(
                    itemUrl: itemUrl,
                    visible: presentation.showLanguageToggle,
                    selected: presentation.selectedDubStatus,
                  ),
                  EpisodeSearchButton(query: search),
                ],
              ),
              trailing: DetailsEpisodeSortButton(itemUrl: itemUrl),
            ),
          ),
        ],
      ),
      key: const ValueKey<String>('details-episode-controls-reveal'),
    );
  }

  Widget _buildSliverEpisodes({
    required List<Episode> displayedEpisodes,
    required String searchQuery,
    required Widget controls,
    required ListRowRevealMotion? rowReveal,
  }) {
    final placeholder = bodyPlaceholder;
    final seasons = seasonSelector;
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(child: controls),
        if (seasons != null) SliverToBoxAdapter(child: seasons),
        if (placeholder != null) placeholder,
        if (placeholder == null && displayedEpisodes.isEmpty)
          SliverToBoxAdapter(
            child: searchQuery.trim().isEmpty
                ? const EpisodeBrowseEmpty()
                : _EpisodeSearchEmpty(searchQuery),
          ),
        if (placeholder == null)
          SliverEpisodeCardGrid(
            itemCount: displayedEpisodes.length,
            itemBuilder: (_, index) {
              final ep = displayedEpisodes[index];
              final card = EpisodeCard(
                key: ValueKey(ep.url),
                episode: ep,
                parentItem: parentItem,
                // Rows on the page, as the PC and tablet list has them: no
                // panel round each one, only the current or chosen
                // episode filled.
                plain: true,
              );
              return rowReveal?.wrap(card) ?? card;
            },
          ),
      ],
    );
  }
}

class DetailsEpisodeFilterBar extends ConsumerWidget {
  final String itemUrl;

  const DetailsEpisodeFilterBar({
    super.key,
    required this.itemUrl,
    required this.visible,
    required this.selected,
  });

  final bool visible;
  final DubStatus selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!visible) return const SizedBox.shrink();
    return _buildLanguageToggle(context, ref, selected);
  }

  Widget _buildLanguageToggle(
    BuildContext context,
    WidgetRef ref,
    DubStatus selected,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      padding: const EdgeInsets.all(4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _LanguageButton(
            label: AppLocalizations.of(context)!.sub,
            isSelected: selected == DubStatus.subbed,
            onTap: () => ref
                .read(detailsControllerProvider(itemUrl).notifier)
                .setDubStatus(DubStatus.subbed),
          ),
          const SizedBox(width: 4),
          _LanguageButton(
            label: AppLocalizations.of(context)!.dub,
            isSelected: selected == DubStatus.dubbed,
            onTap: () => ref
                .read(detailsControllerProvider(itemUrl).notifier)
                .setDubStatus(DubStatus.dubbed),
          ),
        ],
      ),
    );
  }
}

/// Shared glass toggle for the episode and chapter sort controls.
Widget buildDetailsSortToggle(
  BuildContext context, {
  required bool ascending,
  required Key inkWellKey,
  required VoidCallback onTap,
}) {
  final next = ascending
      ? appText(
          context,
          english: 'Switch to newest first',
          arabic: 'التبديل إلى الأحدث أولاً',
        )
      : appText(
          context,
          english: 'Switch to oldest first',
          arabic: 'التبديل إلى الأقدم أولاً',
        );
  return Tooltip(
    message: next,
    excludeFromSemantics: true,
    child: Semantics(
      button: true,
      label: appText(context, english: 'Sort order', arabic: 'ترتيب العرض'),
      value: ascending
          ? appText(context, english: 'Oldest first', arabic: 'الأقدم أولاً')
          : appText(context, english: 'Newest first', arabic: 'الأحدث أولاً'),
      hint: next,
      child: SizedBox(
        height: 40,
        child: AppleLiquidGlassSurface(
          borderRadius: BorderRadius.circular(20),
          interactive: true,
          fallbackColor: kDetailsHeroGlassFallback,
          fallbackBorder: BorderSide(
            color: Theme.of(context).colorScheme.onSurfaceVariant
                .withValues(alpha: 0.12),
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: inkWellKey,
              borderRadius: BorderRadius.circular(20),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: DetailsRotatingArrow(
                  icon: Icons.arrow_upward_rounded,
                  flipped: ascending,
                  size: 22,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class DetailsEpisodeSortButton extends ConsumerWidget {
  const DetailsEpisodeSortButton({super.key, required this.itemUrl});

  final String itemUrl;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ascending = ref.watch(
      detailsControllerProvider(itemUrl).select((state) => state.isAscending),
    );
    return buildDetailsSortToggle(
      context,
      ascending: ascending,
      inkWellKey: const ValueKey<String>('episode-sort-toggle'),
      onTap: () =>
          ref.read(detailsControllerProvider(itemUrl).notifier).toggleSort(),
    );
  }
}

class _LanguageButton extends StatefulWidget {
  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  const _LanguageButton({
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  @override
  State<_LanguageButton> createState() => _LanguageButtonState();
}

class _LanguageButtonState extends State<_LanguageButton> {
  bool _isFocused = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: widget.isSelected,
      inMutuallyExclusiveGroup: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onFocusChange: (hasFocus) => setState(() => _isFocused = hasFocus),
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(8),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeInOut,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(
              color: widget.isSelected
                  ? colors.primary.withValues(alpha: 40 / 255)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: _isFocused
                    ? colors.onSurface
                    : (widget.isSelected
                          ? colors.primary.withValues(alpha: 80 / 255)
                          : Colors.transparent),
                width: _isFocused ? 2 : 1,
              ),
            ),
            child: Text(
              widget.label,
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                color: !widget.isSelected
                    ? colors.onSurfaceVariant
                    : colors.brightness == Brightness.light
                    ? colors.onSurface
                    : colors.primary,
                fontWeight: widget.isSelected
                    ? FontWeight.bold
                    : FontWeight.normal,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Desktop episode grid laid out inside the details page's scroll view.
class DetailsDesktopEpisodeColumn extends HookConsumerWidget {
  final MultimediaItem parentItem;
  final String itemUrl;
  final bool isMovie;
  final EpisodeBrowseState? browseState;
  final ValueNotifier<String>? search;
  final bool showRangeMenu;
  final Widget? seasonSelector;
  final Widget? bodyPlaceholder;

  const DetailsDesktopEpisodeColumn({
    super.key,
    required this.parentItem,
    required this.itemUrl,
    required this.isMovie,
    this.browseState,
    this.search,
    this.showRangeMenu = true,
    this.seasonSelector,
    this.bodyPlaceholder,
  });

  Widget _buildEpisodeRow(
    List<Episode> episodes,
    int rowIndex,
    int crossAxisCount, {
    bool plain = false,
    bool vertical = false,
    double? maxContentWidth,
  }) {
    final startIndex = rowIndex * crossAxisCount;
    final endIndex = (startIndex + crossAxisCount).clamp(0, episodes.length);
    final rowEpisodes = episodes.sublist(startIndex, endIndex);

    if (crossAxisCount == 1) {
      return EpisodeCard(
        key: ValueKey(rowEpisodes.single.url),
        episode: rowEpisodes.single,
        parentItem: parentItem,
        plain: plain,
        vertical: vertical,
        maxContentWidth: maxContentWidth,
      );
    }

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var index = 0; index < crossAxisCount; index++)
            Expanded(
              child: Padding(
                padding: DesktopEpisodeGeometry.gridCardPadding(
                  index,
                  crossAxisCount,
                ),
                child: index < rowEpisodes.length
                    ? EpisodeCard(
                        key: ValueKey(rowEpisodes[index].url),
                        episode: rowEpisodes[index],
                        parentItem: parentItem,
                        plain: plain,
                        vertical: vertical,
                      )
                    : const SizedBox.shrink(),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inputs = isMovie
        ? const _EpisodeListInputs()
        : ref.watch(
            detailsControllerProvider(itemUrl).select(_EpisodeListInputs.from),
          );
    final episodes = inputs.episodes;
    final presentation = _useEpisodePresentation(episodes, inputs);
    if (isMovie || (episodes.isEmpty && bodyPlaceholder == null)) {
      return const SizedBox.shrink();
    }
    // Typing or updating the filtered rows doesn't change these inputs. The
    // controls still listen to their own browse, sort and history state.
    final controls = _episodeControls(presentation);
    final choices = browseState ?? defaultEpisodeBrowseState;
    final searchState = search ?? episodeSearchQuery;
    return ListenableBuilder(
      listenable: Listenable.merge([searchState, choices.listenable]),
      builder: (_, _) => Consumer(
        builder: (context, ref, _) {
          final query = searchState.value;
          final displayedEpisodes = bodyPlaceholder != null
              ? const <Episode>[]
              : _browseDetailsEpisodes(
                  ref,
                  parentItem: parentItem,
                  presentation: presentation,
                  browseState: choices,
                  search: EpisodeSearchQuery(query),
                  showRangeMenu: showRangeMenu,
                );
          return _buildEpisodesSection(
            context,
            displayedEpisodes,
            query,
            controls: controls,
          );
        },
      ),
    );
  }

  List<Widget> _episodeControls(_EpisodePresentation presentation) => [
    Padding(
      padding: const EdgeInsets.only(bottom: LayoutConstants.spacingMd),
      child: Wrap(
        spacing: 10,
        runSpacing: 10,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          EpisodeSearchButton(query: search),
          const EpisodeViewModeToggle(),
        ],
      ),
    ),
    Padding(
      padding: const EdgeInsets.only(bottom: LayoutConstants.spacingMd),
      child: EpisodeBrowseBar(
        episodes: presentation.ordered,
        ranges: showRangeMenu ? presentation.ranges : null,
        showRangeMenu: showRangeMenu,
        state: browseState,
        leading: DetailsEpisodeFilterBar(
          itemUrl: itemUrl,
          visible: presentation.showLanguageToggle,
          selected: presentation.selectedDubStatus,
        ),
        trailing: DetailsEpisodeSortButton(itemUrl: itemUrl),
      ),
    ),
  ];

  Widget _buildEpisodesSection(
    BuildContext context,
    List<Episode> displayedEpisodes,
    String query, {
    required List<Widget> controls,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ...controls,
        if (seasonSelector != null) seasonSelector!,
        if (bodyPlaceholder != null)
          bodyPlaceholder!
        else if (displayedEpisodes.isEmpty && query.trim().isEmpty)
          const EpisodeBrowseEmpty()
        else if (displayedEpisodes.isEmpty)
          _EpisodeSearchEmpty(query)
        else
          Consumer(
            builder: (context, ref, _) {
              final mode = ref.watch(episodeViewModeProvider);
              if (mode == EpisodeViewMode.rail) {
                return _DesktopEpisodeRail(
                  episodes: displayedEpisodes,
                  parentItem: parentItem,
                );
              }

              return LayoutBuilder(
                builder: (context, constraints) {
                  // One card to a row reads as a list; several reads as a wall
                  // of artwork. The same card either way, given more or less
                  // room to lay itself out in.
                  final crossAxisCount = DesktopEpisodeGeometry.crossAxisCount(
                    mode,
                    constraints.maxWidth,
                  );
                  final maxContentWidth = mode == EpisodeViewMode.list
                      ? DesktopEpisodeGeometry.listContentWidth(context)
                      : null;
                  final rowCount = (displayedEpisodes.length / crossAxisCount)
                      .ceil();

                  // Short and ordinary runs flow into the page, so the whole
                  // thing scrolls as one. A very long one keeps a viewport of
                  // its own: a thousand-episode series would otherwise build a
                  // thousand cards to show a dozen.
                  const flowLimit = 80;
                  if (displayedEpisodes.length <= flowLimit) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var rowIndex = 0; rowIndex < rowCount; rowIndex++)
                          Padding(
                            padding: EdgeInsets.only(
                              bottom: rowIndex == rowCount - 1
                                  ? 0
                                  : DesktopEpisodeGeometry.spacing,
                            ),
                            child: _buildEpisodeRow(
                              displayedEpisodes,
                              rowIndex,
                              crossAxisCount,
                              plain: true,
                              vertical: mode == EpisodeViewMode.grid,
                              maxContentWidth: maxContentWidth,
                            ),
                          ),
                      ],
                    );
                  }

                  final viewportHeight = MediaQuery.sizeOf(context).height;
                  final availableHeight = (viewportHeight - 160)
                      .clamp(220.0, 820.0)
                      .toDouble();
                  final maximumHeight = (viewportHeight * 0.72)
                      .clamp(220.0, availableHeight)
                      .toDouble();

                  return SizedBox(
                    height: maximumHeight,
                    child: Scrollbar(
                      child: ListView.separated(
                        primary: false,
                        padding: EdgeInsets.zero,
                        scrollCacheExtent: const ScrollCacheExtent.pixels(700),
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        itemCount: rowCount,
                        separatorBuilder: (_, _) => const SizedBox(
                          height: DesktopEpisodeGeometry.spacing,
                        ),
                        // The same rows the shorter lists get: without these
                        // a long series fell back to the defaults and drew
                        // the old boxed card, so One Piece looked like a
                        // different app to a twelve-episode season.
                        itemBuilder: (context, rowIndex) => _buildEpisodeRow(
                          displayedEpisodes,
                          rowIndex,
                          crossAxisCount,
                          plain: true,
                          vertical: mode == EpisodeViewMode.grid,
                          maxContentWidth: maxContentWidth,
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
      ],
    );
  }
}

// The lazy desktop rail has a fixed card width. Keep its one measured height
// while the list changes; only inherited typography or fonts can change it.
class _DesktopEpisodeRail extends StatefulWidget {
  const _DesktopEpisodeRail({required this.episodes, required this.parentItem});

  final List<Episode> episodes;
  final MultimediaItem parentItem;

  @override
  State<_DesktopEpisodeRail> createState() => _DesktopEpisodeRailState();
}

class _DesktopEpisodeRailState extends State<_DesktopEpisodeRail> {
  double? _height;

  @override
  void initState() {
    super.initState();
    PaintingBinding.instance.systemFonts.addListener(_onFontsChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // railHeight registers Theme and MediaQuery.textScaler dependencies on
    // this State's context, so neither input needs to be sampled per update.
    _height = null;
  }

  void _onFontsChanged() => setState(() => _height = null);

  @override
  void dispose() {
    PaintingBinding.instance.systemFonts.removeListener(_onFontsChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final episodes = widget.episodes;
    final parentItem = widget.parentItem;
    return SizedBox(
      height: _height ??= EpisodeCard.railHeight(
        context,
        width: DesktopEpisodeGeometry.railCardWidth,
      ),
      // Keep the existing lazy, draggable row and preserve card keys and scope.
      child: PagedRail(
        itemExtent: DesktopEpisodeGeometry.railExtent,
        itemCount: episodes.length,
        padding: EdgeInsets.zero,
        itemBuilder: (context, index) {
          final episode = episodes[index];
          return Padding(
            padding: DesktopEpisodeGeometry.railPadding,
            child: SizedBox(
              width: DesktopEpisodeGeometry.railCardWidth,
              child: EpisodeCard(
                key: ValueKey(episode.url),
                episode: episode,
                parentItem: parentItem,
                vertical: true,
                plain: true,
                showDescription: false,
              ),
            ),
          );
        },
      ),
    );
  }
}
