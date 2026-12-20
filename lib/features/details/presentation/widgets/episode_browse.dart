/// Finding your way through a long series: the episodes in blocks of a
/// hundred, as the big streaming apps split One Piece, and a filter for the
/// ones not yet watched or already downloaded, as Aniyomi has it.
library;

import 'package:flutter/material.dart';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/utils/localized_text.dart';

import 'episode_ranges.dart';

export 'episode_ranges.dart';

/// Which episodes the list shows.
enum EpisodeListFilter { all, unwatched, downloaded }

/// Range and watched/downloaded choices belong to just one details route.
class EpisodeBrowseState {
  final rangeIndex = ValueNotifier<int?>(null);
  final filter = ValueNotifier<EpisodeListFilter>(EpisodeListFilter.all);
  late final Listenable listenable = Listenable.merge([rangeIndex, filter]);

  void reset() {
    rangeIndex.value = null;
    filter.value = EpisodeListFilter.all;
  }

  void dispose() {
    rangeIndex.dispose();
    filter.dispose();
  }
}

final defaultEpisodeBrowseState = EpisodeBrowseState();

// Standalone embedders retain their original default behavior.
final episodeRangeIndex = defaultEpisodeBrowseState.rangeIndex;
final episodeListFilter = defaultEpisodeBrowseState.filter;
void resetEpisodeBrowse() => defaultEpisodeBrowseState.reset();

/// The rows of [ordered] whose URLs appear in [block], in display order.
Iterable<Episode> episodeRowsInRange(
  List<Episode> ordered,
  List<Episode> block,
) {
  final urls = {for (final episode in block) episode.url};
  return ordered.where((episode) => urls.contains(episode.url));
}

/// [ordered] cut to the block at [rangeIndex] and to [filter], its order
/// kept. A block past the end, as after a season change, means every one.
List<Episode> browseEpisodes({
  required List<Episode> ordered,
  required int? rangeIndex,
  List<List<Episode>>? ranges,
  required EpisodeListFilter filter,
  required bool Function(Episode) isWatched,
  required bool Function(Episode) isDownloaded,
  bool Function(Episode)? matchesSearch,
}) {
  Iterable<Episode> candidates = ordered;
  if (rangeIndex != null && episodeRangesApply(ordered.length)) {
    final blocks = ranges ?? episodeRanges(ordered);
    if (rangeIndex >= 0 && rangeIndex < blocks.length) {
      candidates = episodeRowsInRange(ordered, blocks[rangeIndex]);
    }
  }
  // Narrow the range by text before asking storage about watch/download
  // state; deep episode searches often leave only one row for that lookup.
  final search = matchesSearch;
  if (search != null) candidates = candidates.where(search);
  return <Episode>[
    for (final episode in candidates)
      if (switch (filter) {
        EpisodeListFilter.all => true,
        EpisodeListFilter.unwatched => !isWatched(episode),
        EpisodeListFilter.downloaded => isDownloaded(episode),
      })
        episode,
  ];
}

/// Either default notifier changing.
final episodeBrowseListenable = defaultEpisodeBrowseState.listenable;

/// The block menu, when the series runs past one block, and the filter
/// chips beside it.
class EpisodeBrowseBar extends StatelessWidget {
  const EpisodeBrowseBar({
    super.key,
    required this.episodes,
    this.ranges,
    this.showRangeMenu = true,
    this.keepFilterChipsTogether = false,
    this.leading,
    this.trailing,
    this.state,
  });

  /// Every episode of the season, before any block or filter.
  final List<Episode> episodes;
  final List<List<Episode>>? ranges;
  final bool showRangeMenu;

  /// Let the filter choices move to their own row when a leading control
  /// expands, rather than wrapping only one choice away from the others.
  final bool keepFilterChipsTogether;
  final Widget? leading;
  final Widget? trailing;
  final EpisodeBrowseState? state;

  @override
  Widget build(BuildContext context) {
    String t(String en, String ar) => appText(context, english: en, arabic: ar);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final choices = state ?? defaultEpisodeBrowseState;
    final ranges = !showRangeMenu
        ? const <List<Episode>>[]
        : this.ranges ??
              (episodeRangesApply(episodes.length)
                  ? episodeRanges(episodes)
                  : const <List<Episode>>[]);

    return ListenableBuilder(
      listenable: choices.listenable,
      builder: (context, _) {
        final current = choices.rangeIndex.value;
        final rangeIndex = current != null && current < ranges.length
            ? current
            : null;
        final filter = choices.filter.value;
        // Same pill as the manga chapter filters: stadium outline, the
        // selected one ringed and worded in the primary colour.
        Widget chip(EpisodeListFilter value, String label) => FilterChip(
          key: ValueKey<String>('episode-filter-${value.name}'),
          label: Text(label),
          selected: filter == value,
          showCheckmark: false,
          onSelected: (_) => choices.filter.value = value,
          labelStyle: TextStyle(
            fontFamily: theme.textTheme.labelLarge?.fontFamily,
            fontSize: 13,
            color: filter == value ? colors.primary : colors.onSurface,
          ),
          side: BorderSide(
            color: filter == value
                ? colors.primary
                : colors.onSurfaceVariant.withValues(alpha: 0.16),
          ),
          shape: const StadiumBorder(),
        );
        final chips = [
          chip(EpisodeListFilter.all, t('All', 'الكل')),
          chip(EpisodeListFilter.unwatched, t('Unwatched', 'لم تُشاهد')),
          chip(EpisodeListFilter.downloaded, t('Downloaded', 'المُنزّلة')),
        ];
        final filters = Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            if (leading != null) leading!,
            if (ranges.isNotEmpty)
              PopupMenuButton<int>(
                key: const ValueKey<String>('episode-range-menu'),
                tooltip: t('Episode range', 'نطاق الحلقات'),
                initialValue: rangeIndex ?? -1,
                onSelected: (value) =>
                    choices.rangeIndex.value = value < 0 ? null : value,
                itemBuilder: (_) => <PopupMenuEntry<int>>[
                  PopupMenuItem<int>(
                    value: -1,
                    child: Text(t('All episodes', 'كل الحلقات')),
                  ),
                  for (var i = 0; i < ranges.length; i++)
                    PopupMenuItem<int>(
                      key: ValueKey<String>('episode-range-$i'),
                      value: i,
                      child: Text(
                        '${t('Episodes', 'الحلقات')} '
                        '${episodeRangeLabel(ranges[i])}',
                      ),
                    ),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.format_list_numbered_rounded,
                        size: 18,
                        color: colors.primary,
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          rangeIndex == null
                              ? t('All episodes', 'كل الحلقات')
                              : '${t('Episodes', 'الحلقات')} '
                                    '${episodeRangeLabel(ranges[rangeIndex])}',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(Icons.arrow_drop_down_rounded, size: 20),
                    ],
                  ),
                ),
              ),
            if (keepFilterChipsTogether)
              // Keep the search in its existing slot and let this group
              // still wrap internally for narrow panes or larger text.
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: chips,
              )
            else
              ...chips,
          ],
        );
        if (trailing == null) return filters;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(child: filters),
            const SizedBox(width: 8),
            trailing!,
          ],
        );
      },
    );
  }
}

/// Said in place of the list when a block or filter leaves nothing to show.
class EpisodeBrowseEmpty extends StatelessWidget {
  const EpisodeBrowseEmpty({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Center(
        child: Text(
          appText(
            context,
            english: 'No episodes here',
            arabic: 'لا توجد حلقات هنا',
          ),
          key: const ValueKey<String>('episode-browse-empty'),
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
