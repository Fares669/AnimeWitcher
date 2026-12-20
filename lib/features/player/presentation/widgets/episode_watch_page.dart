import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/providers/episode_sort_provider.dart';
import '../../../../core/storage/episode_watch_repository.dart';
import '../../../../core/utils/episode_order.dart';
import '../../../../core/utils/layout_constants.dart';
import '../../../../core/utils/catalog_title.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../core/utils/media_display_labels.dart';
import '../../../../core/utils/responsive_breakpoints.dart';
import '../../../../core/utils/window_controls_inset.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/widgets/artwork_status_bar_band.dart';
import '../../../details/presentation/details_controller.dart';
import '../../../details/presentation/download_launcher.dart';
import '../../../details/presentation/widgets/details_hero_actions.dart'
    show kDetailsHeroGlassFallback;
import '../../../details/presentation/widgets/details_layout_widgets.dart'
    show buildDetailsSortToggle;
import '../../../details/presentation/widgets/episode_actions.dart';
import '../../../details/presentation/widgets/episode_card.dart';
import '../../../details/presentation/widgets/episode_selection_dock.dart';
import '../../../library/presentation/history_provider.dart';
import '../episode_navigation.dart';
import '../player_episode_rows.dart';
import 'episode_chrome_motion.dart';
import 'episode_rating_row.dart';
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
    this.episodesLoading = false,
    required this.current,
    required this.expanded,
    required this.player,
    this.displayTarget,
    this.inPip = false,
    required this.onPlay,
  });

  final MultimediaItem item;
  final List<Episode> episodes;
  final bool episodesLoading;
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
    final canSort = episodesLoading || episodes.length > 1;
    final desktopScroll = useScrollController();
    // The pivot belongs to a specific edition, not a row number or a raw URL.
    // A sort or metadata refresh can re-index it without initiating a jump.
    final desktopAnchor = useState<(Episode, DubStatus)?>(null);
    final desktopPlatform = ResponsiveBreakpoints.isDesktopPlatform();
    final (activeIndex, anchorIndex) = useMemoized(
      () {
        int indexOf(Episode? target) => target == null
            ? -1
            : rows.indexWhere(
                (row) => row is Episode && samePlaybackEpisode(row, target),
              );
        if (!desktopPlatform || episodesLoading) return (-1, -1);
        return (indexOf(current), indexOf(desktopAnchor.value?.$1));
      },
      [
        rows,
        desktopPlatform,
        episodesLoading,
        current,
        current?.dubStatus,
        desktopAnchor.value,
      ],
    );
    final selected = useState<Set<String>>(const {});
    final keys = selected.value;
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final animeName = Text(
      catalogDisplayTitle(context, item),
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

    Widget heading({required bool iconsOnly}) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: current == null
          ? Align(alignment: AlignmentDirectional.centerStart, child: animeName)
          : _WatchEpisodeHeading(
              key: const ValueKey('watch-episode-heading'),
              item: item,
              episode: current!,
              animeName: animeName,
              iconsOnly: iconsOnly,
            ),
    );

    Widget catalogHeader(bool desktop) {
      const horizontal = EdgeInsets.symmetric(horizontal: 16);
      final divider = Divider(height: 1, color: colors.outlineVariant);
      final locate = desktop && episodes.length > 1 && activeIndex >= 0;
      final content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!desktop) divider,
          Padding(
            padding: EdgeInsets.symmetric(vertical: canSort ? 6 : 12),
            child: Row(
              textDirection: desktop ? null : TextDirection.rtl,
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      l10n.episodes,
                      textAlign: desktop ? TextAlign.start : TextAlign.right,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                if (locate) ...[
                  const SizedBox(width: 8),
                  IconButton(
                    key: const ValueKey('watch-episode-jump-to-current'),
                    tooltip: appText(
                      context,
                      english: 'Jump to current episode',
                      arabic: 'انتقل إلى الحلقة الحالية',
                    ),
                    style: IconButton.styleFrom(
                      foregroundColor: colors.onSurfaceVariant,
                      backgroundColor: kDetailsHeroGlassFallback,
                      minimumSize: const Size.square(44),
                      padding: EdgeInsets.zero,
                      side: BorderSide(
                        color: colors.onSurfaceVariant.withValues(alpha: 0.12),
                      ),
                    ),
                    icon: const Icon(Icons.my_location_rounded, size: 22),
                    onPressed: () {
                      if (!desktopScroll.hasClients) return;
                      final anchor = rows[activeIndex] as Episode;
                      // Zero is the chosen row's position in the new viewport,
                      // not an estimated offset through unmeasured cards.
                      desktopScroll.jumpTo(0);
                      desktopAnchor.value = (anchor, anchor.dubStatus);
                    },
                  ),
                ],
                if (canSort) ...[
                  const SizedBox(width: 8),
                  buildDetailsSortToggle(
                    context,
                    ascending: ascending,
                    inkWellKey: const ValueKey('watch-episode-sort-toggle'),
                    onTap: () => ref
                        .read(episodeSortAscendingProvider.notifier)
                        .setAscending(!ref.read(episodeSortAscendingProvider)),
                  ),
                ],
              ],
            ),
          ),
          if (desktop) divider,
        ],
      );
      return desktop
          ? ColoredBox(
              color: theme.scaffoldBackgroundColor,
              child: Padding(padding: horizontal, child: content),
            )
          : SliverPadding(
              padding: horizontal,
              sliver: SliverToBoxAdapter(child: content),
            );
    }

    Widget episodeRow(int index) {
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
    }

    const separation = SizedBox(height: 12);
    SliverList desktopRows(int count, int Function(int) rowIndex) => SliverList(
      delegate: SliverChildBuilderDelegate(
        (_, index) =>
            index.isEven ? episodeRow(rowIndex(index ~/ 2)) : separation,
        childCount: count * 2 - 1,
        // Both directions use the same logical indices for accessibility.
        semanticIndexCallback: (_, index) =>
            index.isEven ? rowIndex(index ~/ 2) : null,
      ),
    );

    final safeBottom = MediaQuery.paddingOf(context).bottom;
    Widget buildCatalog(bool desktop) {
      final header = catalogHeader(desktop);
      final pivot = desktop ? math.max(0, anchorIndex) : 0;
      const centerKey = ValueKey('watch-episode-current-center');
      final padding = EdgeInsets.fromLTRB(
        16,
        0,
        16,
        16 + (desktop ? 0 : safeBottom),
      );
      final list = CustomScrollView(
        key: const PageStorageKey('watch-episode-catalog'),
        controller: desktop ? desktopScroll : null,
        primary: desktop ? false : null,
        center: pivot > 0 ? centerKey : null,
        semanticChildCount: desktop && !episodesLoading ? rows.length : null,
        slivers: [
          if (!desktop) ...[
            SliverToBoxAdapter(child: heading(iconsOnly: portraitPhone)),
            header,
          ],
          if (episodesLoading)
            SliverPadding(
              padding: padding,
              sliver: SliverSemantics(
                key: const ValueKey('watch-episode-loading-rows'),
                container: true,
                liveRegion: true,
                excludeSemantics: true,
                label: l10n.loading,
                sliver: SliverList.separated(
                  itemCount: 10,
                  separatorBuilder: (_, _) => separation,
                  itemBuilder: (_, index) => EpisodeLoadingRow(index: index),
                ),
              ),
            )
          else if (rows.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  l10n.noEpisodesFound,
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
              ),
            )
          else ...[
            if (pivot > 0)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                sliver: desktopRows(pivot, (index) => pivot - index - 1),
              ),
            SliverPadding(
              key: desktop ? centerKey : null,
              padding: padding,
              sliver: desktop
                  ? desktopRows(rows.length - pivot, (index) => pivot + index)
                  : SliverList.separated(
                      itemCount: rows.length,
                      separatorBuilder: (_, _) => separation,
                      itemBuilder: (_, index) => episodeRow(index),
                    ),
            ),
          ],
        ],
      );
      // The desktop header stays pinned independently of the list's origin,
      // including while scrolling through the rows before a chosen episode.
      return desktop
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                Expanded(child: list),
              ],
            )
          : list;
    }

    // Keep the catalog widgets while a desktop window is resizing. Only
    // the constraints should change until we cross the layout breakpoint.
    late final desktopCatalog = buildCatalog(true);
    late final compactCatalog = buildCatalog(false);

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
        desktopHeading: heading(iconsOnly: true),
        catalogBuilder: (desktop) => desktop ? desktopCatalog : compactCatalog,
      ),
    );
  }
}

/// Animate a single, retained player over the catalogue. Only its frame
/// changes during a flight. The native display target retains the previous
/// settled size until landing, so neither mpv nor the upscaler replaces
/// its drawable partway through the animation.
class _WatchStage extends StatefulWidget {
  const _WatchStage({
    required this.expanded,
    required this.inPip,
    required this.portraitPhone,
    required this.player,
    required this.displayTarget,
    required this.desktopHeading,
    required this.catalogBuilder,
  });

  final bool expanded;
  final bool inPip;
  final bool portraitPhone;
  final Widget player;
  final Widget? displayTarget;
  final Widget desktopHeading;
  final Widget Function(bool desktop) catalogBuilder;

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
        status == AnimationStatus.dismissed) {
      // The visible player has landed. Apply a single drawable resize now,
      // not before the flight and not on its frames.
      setState(() {});
    }
  }

  bool _reduced = false;
  Size? _settledDisplaySize;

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
        oldWidget.inPip == widget.inPip) {
      return;
    }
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
        final desktop =
            ResponsiveBreakpoints.isDesktopPlatform() &&
            availableWidth >= ResponsiveBreakpoints.desktopBreakpoint;
        const margin = LayoutConstants.spacingMd;
        const gutter = LayoutConstants.spacingLg;
        // The sidebar uses the physical right regardless of the app locale.
        // Keep Windows' overlaid window buttons clear of both panes.
        final contentTop = desktop && windowControlsTrailingInset > 0
            ? math.max(top, LayoutConstants.dashboardHeaderHeight)
            : top;
        final y = math.min(desktop ? contentTop + margin : top, full.height);
        final bottom = desktop
            ? math.max(y, full.height - padding.bottom)
            : full.height;
        final room = bottom - y;
        final width = desktop
            ? (availableWidth - 2 * margin - gutter) * .62
            : math.min(760.0, availableWidth);
        final left = desktop
            ? padding.left + margin
            : padding.left + (availableWidth - width) / 2;
        // As the desktop narrows or shortens, leave room for the heading
        // under the video without giving up a usable picture in short windows.
        const headingBudget = 136.0;
        final heightLimit = desktop
            ? math.max(room - headingBudget, room * .56)
            : room * .56;
        final inline = Rect.fromLTWH(
          left,
          y,
          width,
          math.min(width * 9 / 16, heightLimit),
        );
        final belowPlayer = Rect.fromLTRB(
          inline.left,
          inline.bottom,
          inline.right,
          bottom,
        );
        final catalogBounds = desktop
            ? Rect.fromLTRB(
                inline.right + gutter,
                y,
                full.right - padding.right - margin,
                bottom,
              )
            : belowPlayer;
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
        Widget gate(Widget child) => IgnorePointer(
          ignoring: widget.expanded,
          child: ExcludeSemantics(
            excluding: widget.expanded,
            child: ExcludeFocus(excluding: widget.expanded, child: child),
          ),
        );
        final showPage = !widget.expanded || !_motion.isCompleted;
        final endpoint = widget.expanded ? full : inline;
        if (!_motion.isAnimating || _settledDisplaySize == null) {
          _settledDisplaySize = endpoint.size;
        }
        // Keep the native drawable at the last settled dimensions through
        // reversals and rotations. Flutter still fits the live texture into
        // the continuously changing visible rectangle below.
        final display = Offset.zero & _settledDisplaySize!;
        return CustomMultiChildLayout(
          delegate: _EpisodeFrame(
            inline,
            display,
            catalogBounds,
            desktop ? belowPlayer : null,
            _motion,
          ),
          children: [
            if (band != null) LayoutId(id: _StageSlot.band, child: band),
            if (showPage && desktop)
              LayoutId(
                key: const ValueKey('episode-desktop-heading-slot'),
                id: _StageSlot.heading,
                child: gate(
                  // Normally fixed. Allow only the metadata to scroll if
                  // large text or a very short window makes it necessary.
                  SingleChildScrollView(
                    key: const PageStorageKey('watch-episode-metadata'),
                    primary: false,
                    child: widget.desktopHeading,
                  ),
                ),
              ),
            if (showPage)
              LayoutId(
                key: const ValueKey('episode-catalog-slot'),
                id: _StageSlot.catalog,
                child: gate(widget.catalogBuilder(desktop)),
              ),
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
                width: endpoint.width,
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

enum _StageSlot { band, catalog, heading, display, player }

// Listen in layout, not build. Only the player gets changing constraints;
// the catalogue and native target retain theirs throughout the flight.
class _EpisodeFrame extends MultiChildLayoutDelegate {
  _EpisodeFrame(
    this.inline,
    this.display,
    this.catalog,
    this.heading,
    this.motion,
  ) : super(relayout: motion);

  final Rect inline;
  final Rect display;
  final Rect catalog;
  final Rect? heading;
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
      _place(_StageSlot.catalog, catalog);
    }
    if (hasChild(_StageSlot.heading)) {
      _place(_StageSlot.heading, heading!);
    }
    if (hasChild(_StageSlot.display)) _place(_StageSlot.display, display);
    final t = Curves.easeInOut.transform(motion.value);
    _place(_StageSlot.player, Rect.lerp(inline, Offset.zero & size, t)!);
  }

  @override
  bool shouldRelayout(_EpisodeFrame oldDelegate) =>
      inline != oldDelegate.inline ||
      display != oldDelegate.display ||
      catalog != oldDelegate.catalog ||
      heading != oldDelegate.heading ||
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
    final rating = EpisodeRatingRow(item: item, episode: episode);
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
          rating,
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
        rating,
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
    primary = localizedEpisodeLabel(
      context,
      episode: episode.episode,
      isFinal: episode.isFinal,
      serverName: episode.serverName,
    ).primary;
  }
  final title = episodeCreativeDisplayTitle(
    english: appUsesEnglish(context),
    title: episode.name,
    aniZipEnglishTitle: episode.aniZipEnglishTitle,
  ).trim();
  if (primary.isEmpty) return title;
  return title.isEmpty ? primary : '$primary: $title';
}
