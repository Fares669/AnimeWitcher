import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/providers/episode_sort_provider.dart';
import '../../../../core/storage/episode_watch_repository.dart';
import '../../../../core/utils/episode_label.dart';
import '../../../../core/utils/episode_order.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../core/utils/responsive_breakpoints.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/widgets/artwork_status_bar_band.dart';
import '../../../details/presentation/details_controller.dart';
import '../../../details/presentation/download_launcher.dart';
import '../../../details/presentation/widgets/details_layout_widgets.dart'
    show buildDetailsSortToggle;
import '../../../details/presentation/widgets/episode_actions.dart';
import '../../../details/presentation/widgets/episode_card.dart';
import '../../../details/presentation/widgets/episode_selection_dock.dart';
import '../../../library/presentation/history_provider.dart';
import '../episode_navigation.dart';
import '../player_episode_rows.dart';

/// Use the app's physical-left Cupertino route transition, not a second
/// drag recognizer over the video. A short/cancelled swipe never commits
/// a pop. Non-iOS and expanded playback keep the guarded Back path.
class EpisodePageBackScope extends StatelessWidget {
  const EpisodePageBackScope({
    super.key,
    required this.allowSwipe,
    required this.onBack,
    required this.onPopped,
    required this.child,
  });

  final bool allowSwipe;
  final VoidCallback onBack;
  final VoidCallback onPopped;
  final Widget child;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: allowSwipe && Theme.of(context).platform == TargetPlatform.iOS,
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) {
        onPopped();
      } else {
        onBack();
      }
    },
    child: child,
  );
}

/// Holds the same video surface at the top of the watch page and in full
/// screen. The catalog scrolls separately so the picture stays in view.
class EpisodeWatchPage extends HookConsumerWidget {
  const EpisodeWatchPage({
    super.key,
    required this.item,
    required this.episodes,
    required this.current,
    required this.expanded,
    required this.player,
    required this.onPlay,
  });

  final MultimediaItem item;
  final List<Episode> episodes;
  final Episode? current;
  final bool expanded;
  final Widget player;
  final ValueChanged<Episode> onPlay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ascending = ref.watch(episodeSortAscendingProvider);
    final ordered = useMemoized(
      () => episodesInDisplayOrder(episodes, ascending: ascending),
      [episodes, ascending],
    );
    final rows = useMemoized(
      () => buildPlayerEpisodeRows(ordered, seasonsAscending: ascending),
      [ordered, ascending],
    );
    final selected = useState<Set<String>>(const {});
    final keys = selected.value;
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final animeName = Text(
      item.title,
      style: theme.textTheme.bodySmall?.copyWith(
        color: colors.onSurfaceVariant,
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
    final portraitPhone =
        !expanded &&
        context.isHandset &&
        MediaQuery.orientationOf(context) == Orientation.portrait;

    List<Episode> selectedEpisodes() => ordered
        .where((episode) => keys.contains(episodeSelectionKey(episode)))
        .toList(growable: false);

    void toggleEpisode(Episode episode) {
      final next = Set<String>.of(selected.value);
      final key = episodeSelectionKey(episode);
      if (!next.add(key)) next.remove(key);
      selected.value = next;
    }

    Future<void> setSelectedWatched(bool watched) async {
      final selection = selectedEpisodes();
      if (selection.isEmpty) return;
      final watch = ref.read(episodeWatchRepositoryProvider);
      final history = ref.read(continueWatchingProvider.notifier);
      await setEpisodesWatchedFor(watch, item, selection, watched);
      if (!context.mounted) return;
      await history.removeForItem(item);
      if (context.mounted && identical(selected.value, keys)) {
        selected.value = const {};
      }
    }

    return Scaffold(
      backgroundColor: expanded ? Colors.black : null,
      bottomNavigationBar: expanded || keys.isEmpty
          ? null
          : EpisodeSelectionDock(
              selectedCount: keys.length,
              onClear: () => selected.value = const {},
              onDownload: () {
                final selection = selectedEpisodes();
                if (selection.isEmpty) return;
                ref
                    .read(downloadLauncherProvider)
                    .launchBatch(context, item, selection);
              },
              onSetWatched: setSelectedWatched,
              onSelectAll: () =>
                  selected.value = ordered.map(episodeSelectionKey).toSet(),
            ),
      body: SafeArea(
        top: !expanded && !portraitPhone,
        bottom: false,
        left: !expanded,
        right: !expanded,
        child: Column(
          children: [
            if (portraitPhone)
              AnnotatedRegion<SystemUiOverlayStyle>(
                value: theme.brightness == Brightness.dark
                    ? SystemUiOverlayStyle.light
                    : SystemUiOverlayStyle.dark,
                child: const ArtworkStatusBarBand(
                  key: ValueKey('watch-player-status-band'),
                ),
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = expanded
                      ? constraints.maxWidth
                      : math.min(760.0, constraints.maxWidth);
                  final height = expanded
                      ? constraints.maxHeight
                      : math.min(width * 9 / 16, constraints.maxHeight * 0.56);
                  return Center(
                    child: SizedBox(
                      width: width,
                      child: Column(
                        children: [
                          SizedBox(
                            width: width,
                            height: height,
                            child: MediaQuery.removePadding(
                              context: context,
                              removeTop: !expanded,
                              removeBottom: !expanded,
                              child: player,
                            ),
                          ),
                          if (!expanded)
                            Expanded(
                              child: CustomScrollView(
                                key: const PageStorageKey(
                                  'watch-episode-catalog',
                                ),
                                slivers: [
                                  SliverToBoxAdapter(
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        16,
                                        16,
                                        12,
                                      ),
                                      child: current == null
                                          ? Align(
                                              alignment: AlignmentDirectional
                                                  .centerStart,
                                              child: animeName,
                                            )
                                          : _WatchEpisodeHeading(
                                              key: const ValueKey(
                                                'watch-episode-heading',
                                              ),
                                              item: item,
                                              episode: current!,
                                              animeName: animeName,
                                              iconsOnly: portraitPhone,
                                            ),
                                    ),
                                  ),
                                  SliverPadding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                    ),
                                    sliver: SliverToBoxAdapter(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Divider(
                                            height: 1,
                                            color: colors.outlineVariant,
                                          ),
                                          Padding(
                                            padding: EdgeInsets.symmetric(
                                              vertical: episodes.length > 1
                                                  ? 6
                                                  : 12,
                                            ),
                                            child: Row(
                                              textDirection: TextDirection.rtl,
                                              children: [
                                                Expanded(
                                                  child: Semantics(
                                                    header: true,
                                                    child: Text(
                                                      l10n.episodes,
                                                      textAlign:
                                                          TextAlign.right,
                                                      style: theme
                                                          .textTheme
                                                          .titleMedium
                                                          ?.copyWith(
                                                            fontWeight:
                                                                FontWeight.w700,
                                                          ),
                                                    ),
                                                  ),
                                                ),
                                                if (episodes.length > 1) ...[
                                                  const SizedBox(width: 8),
                                                  buildDetailsSortToggle(
                                                    context,
                                                    ascending: ascending,
                                                    inkWellKey: const ValueKey(
                                                      'watch-episode-sort-toggle',
                                                    ),
                                                    onTap: () => ref
                                                        .read(
                                                          episodeSortAscendingProvider
                                                              .notifier,
                                                        )
                                                        .setAscending(
                                                          !ref.read(
                                                            episodeSortAscendingProvider,
                                                          ),
                                                        ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  if (rows.isEmpty)
                                    SliverToBoxAdapter(
                                      child: Padding(
                                        padding: const EdgeInsets.all(16),
                                        child: Text(
                                          l10n.noEpisodesFound,
                                          style: TextStyle(
                                            color: colors.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                    )
                                  else
                                    SliverPadding(
                                      padding: EdgeInsets.fromLTRB(
                                        16,
                                        0,
                                        16,
                                        16 +
                                            MediaQuery.paddingOf(context)
                                                .bottom,
                                      ),
                                      sliver: SliverList.separated(
                                        itemCount: rows.length,
                                        separatorBuilder: (_, _) =>
                                            const SizedBox(height: 12),
                                        itemBuilder: (context, index) {
                                          final row = rows[index];
                                          if (row is int) {
                                            return Text(
                                              l10n.seasonWithNumber(row),
                                              style: theme.textTheme.labelLarge,
                                            );
                                          }
                                          final episode = row as Episode;
                                          final key = episodeSelectionKey(
                                            episode,
                                          );
                                          final active = samePlaybackEpisode(
                                            episode,
                                            current,
                                          );
                                          return EpisodeCard(
                                            key: ValueKey(key),
                                            parentItem: item,
                                            episode: episode,
                                            plain: true,
                                            isCurrent: active,
                                            onPlay: () {
                                              if (!active) onPlay(episode);
                                            },
                                            selection: (
                                              active: keys.isNotEmpty,
                                              selected: keys.contains(key),
                                              toggle: () =>
                                                  toggleEpisode(episode),
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WatchEpisodeHeading extends HookConsumerWidget {
  const _WatchEpisodeHeading({
    super.key,
    required this.item,
    required this.episode,
    required this.animeName,
    required this.iconsOnly,
  });

  static const _actionSize = 48.0;
  final MultimediaItem item;
  final Episode episode;
  final Widget animeName;
  final bool iconsOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final download = useEpisodeDownloadAction(
      context,
      ref,
      item,
      episode,
      labeled: !iconsOnly,
      iconButtonSize: _actionSize,
    ).button;
    final openComments = episodeCommentsAction(context, item, episode);
    final commentsLabel = episodeCommentsLabel(context);
    final title = Semantics(
      header: true,
      child: Text(
        _episodeHeading(context, episode),
        style: Theme.of(context).textTheme.titleLarge
            ?.copyWith(fontWeight: FontWeight.w700),
      ),
    );
    if (iconsOnly) {
      Widget actionRow(Widget action, Widget label) => Row(
        textDirection: TextDirection.ltr,
        children: [
          SizedBox.square(
            dimension: _actionSize,
            child: Center(child: action),
          ),
          const SizedBox(width: 12),
          Expanded(child: label),
        ],
      );

      return Column(
        children: [
          actionRow(download, animeName),
          actionRow(
            IconButton(
              tooltip: commentsLabel,
              onPressed: openComments,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              iconSize: 21,
              icon: const Icon(Icons.chat_bubble_outline_rounded),
            ),
            title,
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        animeName,
        const SizedBox(height: 4),
        title,
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            download,
            OutlinedButton.icon(
              onPressed: openComments,
              icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
              label: Text(commentsLabel),
            ),
          ],
        ),
      ],
    );
  }
}

String _episodeHeading(BuildContext context, Episode episode) {
  final String primary;
  if (episode.episode > 0) {
    final number = episode.serverNumber?.trim();
    final displayNumber = number == null || number.isEmpty
        ? episode.episode
        : number;
    primary = appText(
      context,
      english: 'Episode $displayNumber',
      arabic: 'حلقة $displayNumber',
    );
  } else {
    primary = formatEpisodePrimaryLabel(
      episode: episode.episode,
      isFinal: episode.isFinal,
      serverName: episode.serverName,
    );
  }
  final title = realEpisodeTitle(episode.name).trim();
  if (primary.isEmpty) return title;
  return title.isEmpty ? primary : '$primary: $title';
}
