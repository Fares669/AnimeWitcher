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
import 'episode_chrome_motion.dart';
import 'episode_startup_artwork.dart';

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
    this.displayTarget,
    this.inPip = false,
    required this.onPlay,
  });

  final MultimediaItem item;
  final List<Episode> episodes;
  final Episode? current;
  final bool expanded;
  final Widget player;
  final Widget? displayTarget;
  final bool inPip;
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
      body: _WatchStage(
        expanded: expanded,
        inPip: inPip,
        portraitPhone: portraitPhone,
        player: player,
        displayTarget: displayTarget,
        catalog: CustomScrollView(
          key: const PageStorageKey('watch-episode-catalog'),
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                child: current == null
                    ? Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: animeName,
                      )
                    : _WatchEpisodeHeading(
                        key: const ValueKey('watch-episode-heading'),
                        item: item,
                        episode: current!,
                        animeName: animeName,
                        iconsOnly: portraitPhone,
                      ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Divider(height: 1, color: colors.outlineVariant),
                    Padding(
                      padding: EdgeInsets.symmetric(
                        vertical: episodes.length > 1 ? 6 : 12,
                      ),
                      child: Row(
                        textDirection: TextDirection.rtl,
                        children: [
                          Expanded(
                            child: Semantics(
                              header: true,
                              child: Text(
                                l10n.episodes,
                                textAlign: TextAlign.right,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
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
                                  .read(episodeSortAscendingProvider.notifier)
                                  .setAscending(
                                    !ref.read(episodeSortAscendingProvider),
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
                    style: TextStyle(color: colors.onSurfaceVariant),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  16,
                  0,
                  16,
                  16 + MediaQuery.paddingOf(context).bottom,
                ),
                sliver: SliverList.separated(
                  itemCount: rows.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (context, index) {
                    final row = rows[index];
                    if (row is int) {
                      return Text(
                        l10n.seasonWithNumber(row),
                        style: theme.textTheme.labelLarge,
                      );
                    }
                    final episode = row as Episode;
                    final key = episodeSelectionKey(episode);
                    final active = samePlaybackEpisode(episode, current);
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
                        toggle: () => toggleEpisode(episode),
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

/// Animate a single, retained player over the catalogue. Only its frame
/// changes during a flight. The native display target stays at the final
/// size so mpv and the upscaler do not resize their surfaces on every tick.
class _WatchStage extends StatefulWidget {
  const _WatchStage({
    required this.expanded,
    required this.inPip,
    required this.portraitPhone,
    required this.player,
    required this.displayTarget,
    required this.catalog,
  });

  final bool expanded;
  final bool inPip;
  final bool portraitPhone;
  final Widget player;
  final Widget? displayTarget;
  final Widget catalog;

  @override
  State<_WatchStage> createState() => _WatchStageState();
}

class _WatchStageState extends State<_WatchStage>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    value: widget.expanded ? 1 : 0,
    duration: const Duration(milliseconds: 300),
    reverseDuration: const Duration(milliseconds: 250),
  )..addStatusListener(_finishMotion);

  void _finishMotion(AnimationStatus status) {
    // Drop the covered list or release the temporary chrome layers.
    if (status == AnimationStatus.completed ||
        (status == AnimationStatus.dismissed && widget.portraitPhone)) {
      setState(() {});
    }
  }

  bool _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.reduceMotionOf(context);
    if (_reduced) _motion.value = widget.expanded ? 1 : 0;
  }

  @override
  void didUpdateWidget(_WatchStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded == widget.expanded &&
        oldWidget.inPip == widget.inPip)
      return;
    if (_reduced || widget.inPip || oldWidget.inPip) {
      _motion.value = widget.expanded ? 1 : 0;
    } else if (widget.expanded) {
      _motion.forward();
    } else {
      _motion.reverse();
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final top = widget.portraitPhone
        ? ArtworkStatusBarBand.heightOf(context)
        : padding.top;
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        // Reproject the same progress into each new set of constraints:
        // rotation can arrive before, during or after the animation.
        final full = Offset.zero & constraints.biggest;
        final availableWidth = math.max(0.0, full.width - padding.horizontal);
        final width = math.min(760.0, availableWidth);
        final y = math.min(top, full.height);
        final inline = Rect.fromLTWH(
          padding.left + (availableWidth - width) / 2,
          y,
          width,
          math.min(width * 9 / 16, (full.height - y) * .56),
        );
        final band = widget.portraitPhone && !widget.expanded
            ? AnnotatedRegion<SystemUiOverlayStyle>(
                value: theme.brightness == Brightness.dark
                    ? SystemUiOverlayStyle.light
                    : SystemUiOverlayStyle.dark,
                child: const ArtworkStatusBarBand(
                  key: ValueKey('watch-player-status-band'),
                ),
              )
            : null;
        final catalog = LayoutId(
          key: const ValueKey('episode-catalog-slot'),
          id: _StageSlot.catalog,
          child: IgnorePointer(
            ignoring: widget.expanded,
            child: ExcludeSemantics(
              excluding: widget.expanded,
              child: ExcludeFocus(
                excluding: widget.expanded,
                child: widget.catalog,
              ),
            ),
          ),
        );
        final display = widget.expanded ? full : inline;
        return CustomMultiChildLayout(
          delegate: _EpisodeFrame(inline, display, _motion),
          children: [
            if (band != null) LayoutId(id: _StageSlot.band, child: band),
            if (!widget.expanded || !_motion.isCompleted) catalog,
            if (widget.displayTarget case final target?)
              LayoutId(
                key: const ValueKey('episode-display-slot'),
                id: _StageSlot.display,
                child: target,
              ),
            LayoutId(
              key: const ValueKey('episode-live-frame'),
              id: _StageSlot.player,
              child: EpisodeArtworkViewport(
                width: display.width,
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: !widget.expanded,
                  removeLeft: !widget.expanded,
                  removeRight: !widget.expanded,
                  removeBottom: !widget.expanded,
                  child: EpisodeChromeMotion(
                    progress: widget.portraitPhone && _motion.isAnimating
                        ? _motion.view
                        : null,
                    insets: padding,
                    child: widget.player,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

enum _StageSlot { band, catalog, display, player }

// Listen in layout, not build. Only the player gets changing constraints;
// the catalogue and native target retain theirs throughout the flight.
class _EpisodeFrame extends MultiChildLayoutDelegate {
  _EpisodeFrame(this.inline, this.display, this.motion)
    : super(relayout: motion);

  final Rect inline;
  final Rect display;
  final Animation<double> motion;

  void _place(_StageSlot slot, Rect rect) {
    layoutChild(slot, BoxConstraints.tight(rect.size));
    positionChild(slot, rect.topLeft);
  }

  @override
  void performLayout(Size size) {
    if (hasChild(_StageSlot.band)) {
      layoutChild(_StageSlot.band, BoxConstraints.tightFor(width: size.width));
    }
    if (hasChild(_StageSlot.catalog)) {
      _place(
        _StageSlot.catalog,
        Rect.fromLTRB(inline.left, inline.bottom, inline.right, size.height),
      );
    }
    if (hasChild(_StageSlot.display)) _place(_StageSlot.display, display);
    final t = Curves.easeInOut.transform(motion.value);
    _place(_StageSlot.player, Rect.lerp(inline, Offset.zero & size, t)!);
  }

  @override
  bool shouldRelayout(_EpisodeFrame oldDelegate) =>
      inline != oldDelegate.inline ||
      display != oldDelegate.display ||
      motion != oldDelegate.motion;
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
