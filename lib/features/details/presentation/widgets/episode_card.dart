import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:octo_image/octo_image.dart';
import 'package:flutter/material.dart';
import 'package:animewitcher/core/utils/catalog_episode_display.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/core/utils/episode_label.dart';
import 'package:animewitcher/core/utils/image_fallbacks.dart';
import 'package:animewitcher/core/utils/layout_constants.dart';
import 'package:animewitcher/core/utils/media_display_labels.dart';
import 'package:animewitcher/core/utils/responsive_breakpoints.dart';

import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/episode_filler_badge.dart';
import 'package:animewitcher/shared/widgets/episode_watch_presentation.dart';
import 'package:animewitcher/core/utils/localized_text.dart';

import '../../../../shared/widgets/thumbnail_error_placeholder.dart';
import '../../../../shared/widgets/shimmer_placeholder.dart';
import '../../../../shared/widgets/touch_long_press_feedback.dart';
import '../../../library/presentation/history_provider.dart';
import '../details_controller.dart';
import 'episode_action_chip.dart';
import 'episode_actions.dart';
import 'witanime_report_dialog.dart';
import '../../../../l10n/generated/app_localizations.dart';

/// Retain the authoritative row inputs, not Episode's narrower equality
/// (which excludes dub status and the name used by special/legacy marks).
/// The same mounted row can reuse the family across unrelated rebuilds,
/// while enriched/replaced models are projected afresh.
final class _EpisodeCardWatchQuery {
  const _EpisodeCardWatchQuery(this.item, this.episode);

  final MultimediaItem item;
  final Episode episode;

  @override
  bool operator ==(Object other) =>
      other is _EpisodeCardWatchQuery &&
      identical(item, other.item) &&
      identical(episode, other.episode);

  @override
  int get hashCode =>
      Object.hash(identityHashCode(item), identityHashCode(episode));
}

/// A watch-history refresh can replace the entire history list without
/// changing any mounted episode row. Recompute the same authoritative
/// projection but notify a card only when its displayed watch state differs.
final _episodeCardWatchProvider = Provider.autoDispose
    .family<EpisodeWatchSnapshot, _EpisodeCardWatchQuery>((ref, query) {
      ref.watch(watchHistoryProvider);
      ref.watch(episodeWatchRevisionProvider);
      ref.watch(accountDataRevisionProvider);
      final historyRepo = ref.watch(historyRepositoryProvider);
      final episodeWatchRepo = ref.watch(episodeWatchRepositoryProvider);
      final item = query.item;
      final episode = query.episode;
      final explicitWatchState = episodeExplicitStateFor(
        episodeWatchRepo,
        item,
        episode,
      );
      // An explicit false is just as authoritative as a true mark.
      final isWatched =
          explicitWatchState ??
          episodeIsWatchedFor(episodeWatchRepo, item, episode);
      // Watched rows paint a full meter and badge; ignore history inputs
      // that cannot affect either.
      return episode.watchSnapshot(
        isWatched ? null : historyRepo.getWatchHistoryItem(item),
        isWatched ? 0.0 : episode.historyProgress(historyRepo, item).progress,
        isWatched: isWatched,
        explicitWatchState: explicitWatchState,
      );
    });

extension _EpisodeContentTrack on Widget {
  Widget withEpisodeTrackWidth(double? maxWidth) {
    if (maxWidth == null) return this;
    return Align(
      alignment: AlignmentDirectional.topStart,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: this,
      ),
    );
  }
}

class EpisodeLoadingRow extends StatelessWidget {
  const EpisodeLoadingRow({
    super.key,
    this.index = 0,
    this.vertical = false,
    this.plain = true,
    this.showDescription = true,
    this.showComments = true,
    this.maxContentWidth,
  });

  final int index;
  final bool vertical;
  final bool plain;
  final bool showDescription;
  final bool showComments;
  final double? maxContentWidth;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    // Each episode slot has a different line length, but builds, theme
    // changes and search/filter interactions do not reshuffle the same slots.
    final shape = _EpisodeLoadingShape(
      rtl: textDirection == TextDirection.rtl,
      vertical: vertical,
      titleHeight: textScaler.scale(13) * 1.2,
      descriptionHeight: showDescription ? textScaler.scale(11) * 1.2 : 0,
      descriptionWidth: 0.25 + math.Random(index ^ 0x39a55).nextDouble() * 0.5,
      showComments: showComments,
    );
    return ExcludeSemantics(
      child: Container(
        decoration: BoxDecoration(
          color: plain
              ? Colors.transparent
              : theme.colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: plain
                ? Colors.transparent
                : theme.dividerColor.withValues(
                    alpha: theme.brightness == Brightness.dark ? 0.1 : 0.5,
                  ),
          ),
        ),
        padding: const EdgeInsets.all(LayoutConstants.spacingSm),
        // Use intrinsic-capable box widgets: phone landscape pairs these
        // rows in an IntrinsicHeight, so a LayoutBuilder here would fail.
        child: Stack(
          children: [
            if (vertical)
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const AspectRatio(
                    aspectRatio: EpisodeCard._thumbnailAspectRatio,
                  ),
                  SizedBox(
                    height: LayoutConstants.spacingSm + shape.labelRowHeight,
                  ),
                ],
              )
            else
              SizedBox(
                width: double.infinity,
                height: math.max(
                  EpisodeCard._thumbnailWidth /
                      EpisodeCard._thumbnailAspectRatio,
                  shape.labelRowHeight,
                ),
              ),
            Positioned.fill(child: ShimmerPlaceholder(shapeBorder: shape)),
          ],
        ).withEpisodeTrackWidth(maxContentWidth),
      ),
    );
  }
}

/// One themed shimmer per card, rather than a ticker/shader for every line
/// and action. The layout mirrors the still, labels and action column in
/// [EpisodeCard] without mounting inert controls or real content.
class _EpisodeLoadingShape extends ShapeBorder {
  const _EpisodeLoadingShape({
    required this.rtl,
    required this.vertical,
    required this.titleHeight,
    required this.descriptionHeight,
    required this.descriptionWidth,
    required this.showComments,
  });

  final bool rtl;
  final bool vertical;
  final double titleHeight;
  final double descriptionHeight;
  final double descriptionWidth;
  final bool showComments;

  double get labelRowHeight {
    final labelsHeight =
        titleHeight +
        (descriptionHeight > 0
            ? LayoutConstants.spacingXs + descriptionHeight
            : 0);
    const slot = EpisodeActionChip.defaultSize;
    final actionsHeight = showComments
        ? 2 * slot + EpisodeCard._actionSpacing
        : slot;
    return math.max(labelsHeight, actionsHeight);
  }

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    final path = Path();
    double x(double start, double span) =>
        rtl ? rect.right - start - span : rect.left + start;

    void bar(
      double start,
      double top,
      double span,
      double height,
      double radius,
    ) {
      if (span <= 0 || height <= 0) return;
      path.addRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x(start, span), rect.top + top, span, height),
          Radius.circular(radius),
        ),
      );
    }

    final width = rect.width;
    final thumbnailWidth = vertical
        ? width
        : math.min(EpisodeCard._thumbnailWidth, width / 2);
    final thumbnailHeight = thumbnailWidth / EpisodeCard._thumbnailAspectRatio;
    final actionSlot = math.min(EpisodeActionChip.defaultSize, width / 4);
    final labelsTop = vertical
        ? thumbnailHeight + LayoutConstants.spacingSm
        : 0.0;
    bar(0, 0, thumbnailWidth, thumbnailHeight, EpisodeCard._thumbnailRadius);
    final labelsStart = vertical
        ? 0.0
        : thumbnailWidth + LayoutConstants.spacingMd;
    final labelsWidth =
        width - labelsStart - actionSlot - LayoutConstants.spacingXs;
    bar(
      labelsStart,
      labelsTop,
      math.min(96.0, labelsWidth * 0.4),
      titleHeight,
      4,
    );
    bar(
      labelsStart,
      labelsTop + titleHeight + LayoutConstants.spacingXs,
      labelsWidth * descriptionWidth,
      descriptionHeight,
      4,
    );

    final circleSize = math.min(16.0, actionSlot);
    if (circleSize > 0) {
      final left = x(width - (actionSlot + circleSize) / 2, circleSize);
      final top = rect.top + labelsTop + (actionSlot - circleSize) / 2;
      path.addOval(Rect.fromLTWH(left, top, circleSize, circleSize));
      if (showComments) {
        path.addOval(
          Rect.fromLTWH(
            left,
            top + actionSlot + EpisodeCard._actionSpacing,
            circleSize,
            circleSize,
          ),
        );
      }
    }
    return path;
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect, textDirection: textDirection);

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  ShapeBorder scale(double t) => this;

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  // ShimmerPlaceholder can retain the same ShapeDecoration across rebuilds.
  @override
  bool operator ==(Object other) =>
      other is _EpisodeLoadingShape &&
      rtl == other.rtl &&
      vertical == other.vertical &&
      titleHeight == other.titleHeight &&
      descriptionHeight == other.descriptionHeight &&
      descriptionWidth == other.descriptionWidth &&
      showComments == other.showComments;

  @override
  int get hashCode => Object.hash(
    rtl,
    vertical,
    titleHeight,
    descriptionHeight,
    descriptionWidth,
    showComments,
  );
}

class EpisodeCard extends HookConsumerWidget {
  static const double _thumbnailAspectRatio = 16 / 9;
  static const double _thumbnailWidth = 140;
  static const double _thumbnailRadius = 8;
  static const double _focusedBorderWidth = 2;
  static const double _actionSpacing = 8;

  /// Fits the rail's image, two title lines and download/comment controls,
  /// including the thicker focus border and the viewer's text scale.
  static double railHeight(BuildContext context, {required double width}) {
    final theme = Theme.of(context);
    double textHeight(TextStyle? style, int lines) {
      final painter = TextPainter(
        text: TextSpan(
          text: List.filled(lines, 'الحلقة').join('\n'),
          style: style,
        ),
        textDirection: TextDirection.rtl,
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: lines,
      )..layout();
      final height = painter.height;
      painter.dispose();
      return height;
    }

    final labelsHeight =
        textHeight(
          theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
          1,
        ) +
        2 +
        textHeight(
          theme.textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.w500,
            height: 1.25,
          ),
          2,
        );
    const actionsHeight = EpisodeActionChip.defaultSize * 2 + _actionSpacing;
    final contentHeight = labelsHeight > actionsHeight
        ? labelsHeight
        : actionsHeight;
    const insets = (LayoutConstants.spacingSm + _focusedBorderWidth) * 2;
    return (insets +
            (width - insets) / _thumbnailAspectRatio +
            LayoutConstants.spacingSm +
            contentHeight)
        .ceilToDouble();
  }

  final Episode episode;
  final MultimediaItem parentItem;
  final double? width;
  final bool isCurrent;
  final VoidCallback? onPlay;
  final ({bool active, bool selected, VoidCallback toggle})? selection;

  /// Drops the panel and the outline, leaving the still and the words on the
  /// page itself.
  ///
  /// A column of cards down a whole page is a column of boxes; read as a
  /// list, the episodes want nothing drawn around them. Being chosen or
  /// focused still fills the row, since that has to be visible.
  final bool plain;

  /// Whether the episode's own summary is shown under its title.
  ///
  /// A row to flick along has a fixed height, and a summary that runs to two
  /// lines on one episode and none on the next would either overflow it or
  /// leave it padded out for the worst case.
  final bool showDescription;

  /// Stacks the still above the words instead of setting them side by side.
  ///
  /// Side by side is right for a list read top to bottom, where the still is
  /// a thumbnail beside the title. In a row to flick along or a wall of
  /// cards, the still is the thing being looked at and wants the full width
  /// of the card, with the title underneath it.
  final bool vertical;

  /// Limit the inner still, caption and actions while keeping the full row
  /// interactive and preserving its existing CardFlight surface.
  final double? maxContentWidth;

  const EpisodeCard({
    super.key,
    required this.episode,
    required this.parentItem,
    this.width,
    this.plain = false,
    this.vertical = false,
    this.showDescription = true,
    this.isCurrent = false,
    this.onPlay,
    this.selection,
    this.maxContentWidth,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;

    // Progress, focus and selection can rebuild a card without changing its
    // raw episode labels. The two display lines have independent inputs.
    final english = appUsesEnglish(context);
    final episodeTitle = useMemoized(
      () => episodeCreativeDisplayTitle(
        english: english,
        title: episode.name,
        aniZipEnglishTitle: episode.aniZipEnglishTitle,
      ),
      [english, episode.name, episode.aniZipEnglishTitle],
    );
    final rawEpisodeNumberLabel = useMemoized(
      () => formatEpisodePrimaryLabel(
        episode: episode.episode,
        isFinal: episode.isFinal,
        serverName: episode.serverName,
      ),
      [episode.episode, episode.isFinal, episode.serverName],
    );
    final episodeNumberLabel = english
        ? englishCatalogEpisodeLabel(rawEpisodeNumberLabel)
        : rawEpisodeNumberLabel;
    final hasPrimaryLabel = episodeNumberLabel.isNotEmpty;
    final hasServerName = episodeTitle.isNotEmpty;
    // Preserve the existing explicit-mark and account invalidations at
    // the row boundary. Frequent whole-history updates instead reach
    // the row only through its equal-by-value visual projection.
    ref.watch(episodeWatchRevisionProvider);
    ref.watch(accountDataRevisionProvider);
    final watchSnapshot = ref.watch(
      _episodeCardWatchProvider(_EpisodeCardWatchQuery(parentItem, episode)),
    );
    final isWatched = watchSnapshot.isWatched;
    final watch = watchSnapshot.localized(l10n);

    final download = useEpisodeDownloadAction(
      context,
      ref,
      parentItem,
      episode,
    );
    final detailsProvider = detailsControllerProvider(
      detailsControllerKey(parentItem),
    );
    final selectionKey = episodeSelectionKey(episode);
    final (isSelectionMode, isSelected) = selection == null
        ? ref.watch(
            detailsProvider.select(
              (state) => (
                state.selectedEpisodeKeys.isNotEmpty,
                state.selectedEpisodeKeys.contains(selectionKey),
              ),
            ),
          )
        : (selection!.active, selection!.selected);

    // Only the animated outline and tint depend on this passive focus
    // observation. Keep the episode content and its provider subscriptions
    // out of the focus-driven rebuild, without changing focus admission or
    // the existing ensureVisible animation.
    final isFocused = useValueNotifier(false);
    // A virtual model may expose live getters. Retain its previous whole-row
    // focus refresh; ordinary catalogue rows have fixed display inputs.
    useListenable<Listenable>(
      episode.runtimeType == Episode &&
              parentItem.runtimeType == MultimediaItem
          ? const AlwaysStoppedAnimation<bool>(false)
          : isFocused,
    );
    final downloadFocusNode = useFocusNode(debugLabel: 'ep_download');
    final bodyFocusNode = useFocusNode(debugLabel: 'ep_body');
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final normalCardColor = theme.colorScheme.surfaceContainerLow;
    final watchedCardColor = Color.alphaBlend(
      Colors.black.withValues(
        alpha: theme.brightness == Brightness.dark ? 0.30 : 0.14,
      ),
      normalCardColor,
    );
    final episodeNumberStyle = Theme.of(context).textTheme.titleSmall?.copyWith(
      fontWeight: FontWeight.bold,
      color: isWatched && !isCurrent
          ? theme.colorScheme.onSurface.withValues(alpha: 0.65)
          : theme.colorScheme.onSurface,
    );

    bool updateSelection() {
      if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) {
        return false;
      }
      final rowSelection = selection;
      if (rowSelection != null) {
        rowSelection.toggle();
      } else {
        ref.read(detailsProvider.notifier).toggleEpisodeSelection(episode);
      }
      return true;
    }

    void handleEpisodeTap({bool tapFeedback = true}) {
      if (selection?.active ??
          ref.read(detailsProvider).selectedEpisodeKeys.isNotEmpty) {
        if (updateSelection() && tapFeedback) {
          unawaited(HapticFeedback.selectionClick());
        }
        return;
      }
      final play = onPlay;
      if (play != null) {
        // The episode page switches streams in place, not via a new route.
        play();
      } else {
        CardFlight.run(
          context,
          () => ref
              .read(detailsProvider.notifier)
              .handlePlayPress(context, parentItem, specificEpisode: episode),
          identity: (episode.season, episode.episode),
        );
      }
    }

    final selectKeyDown = useRef(false);
    final longPressTriggered = useRef(false);

    final card = Focus(
      // Passive observer — let the inner InkWell be the real focus target so
      // OK plays and Right can traverse into the download icon (a descendant).
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (f) {
        isFocused.value = f;
        if (!f) {
          selectKeyDown.value = false;
          longPressTriggered.value = false;
        }
        if (f) {
          // Center the focused episode in the viewport when reachable.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            final ctx = FocusManager.instance.primaryFocus?.context;
            final ro = ctx?.findRenderObject();
            if (ctx != null && ctx.mounted && ro != null) {
              Scrollable.maybeOf(ctx)?.position.ensureVisible(
                ro,
                alignment: 0.5,
                duration: const Duration(milliseconds: 380),
                curve: Curves.fastOutSlowIn,
              );
            }
          });
        }
      },
      child: Focus(
        focusNode: bodyFocusNode,
        onKeyEvent: (node, event) {
          // Menu key → trigger download immediately.
          final isMenu =
              event.logicalKey == LogicalKeyboardKey.contextMenu ||
              event.logicalKey == LogicalKeyboardKey.f10;
          if (event is KeyDownEvent && isMenu) {
            download.onPressed();
            return KeyEventResult.handled;
          }

          // Select / Enter / Space → long-press detection via KeyRepeatEvent.
          if (event.logicalKey == LogicalKeyboardKey.select ||
              event.logicalKey == LogicalKeyboardKey.enter ||
              event.logicalKey == LogicalKeyboardKey.space) {
            if (event is KeyDownEvent) {
              selectKeyDown.value = true;
              longPressTriggered.value = false;
              return KeyEventResult.handled;
            } else if (event is KeyRepeatEvent) {
              if (selectKeyDown.value && !longPressTriggered.value) {
                longPressTriggered.value = true;
                updateSelection();
              }
              return KeyEventResult.handled;
            } else if (event is KeyUpEvent) {
              if (selectKeyDown.value && !longPressTriggered.value) {
                // Short press plays normally, or toggles when selecting.
                handleEpisodeTap(tapFeedback: false);
              }
              selectKeyDown.value = false;
              longPressTriggered.value = false;
              return KeyEventResult.handled;
            }
          }

          return KeyEventResult.ignored;
        },
        child: TouchLongPressInkWell(
          onTap: handleEpisodeTap,
          onLongPress: updateSelection,
          borderRadius: BorderRadius.circular(12),
          child: ValueListenableBuilder<bool>(
            valueListenable: isFocused,
            builder: (context, focused, child) => AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              width: width,
              decoration: BoxDecoration(
                color: isSelected
                    ? primary.withValues(alpha: 0.24)
                    : focused || isCurrent
                    ? primary.withValues(alpha: 0.18)
                    : plain
                    ? Colors.transparent
                    : isWatched
                    ? watchedCardColor
                    : normalCardColor,
                borderRadius: BorderRadius.circular(12.0),
                border: Border.all(
                  color: isSelected || focused
                      ? primary
                      : plain
                      ? Colors.transparent
                      : theme.dividerColor.withValues(
                          alpha: theme.brightness == Brightness.dark
                              ? 0.1
                              : 0.5,
                        ),
                  width: isSelected || focused ? _focusedBorderWidth : 1,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              padding: const EdgeInsets.all(LayoutConstants.spacingSm),
              child: child,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (vertical)
                  _buildThumbnail(
                    context,
                    watch.progress,
                    watch.statusBadge,
                    isWatched: isWatched,
                    width: double.infinity,
                  ),
                if (vertical) const SizedBox(height: LayoutConstants.spacingSm),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!vertical) ...[
                      _buildThumbnail(
                        context,
                        watch.progress,
                        watch.statusBadge,
                        isWatched: isWatched,
                      ),
                      const SizedBox(width: LayoutConstants.spacingMd),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            textDirection: TextDirection.rtl,
                            children: [
                              if (hasPrimaryLabel)
                                Flexible(
                                  child: Text(
                                    episodeNumberLabel,
                                    style: episodeNumberStyle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              if (episode.isFiller) ...[
                                const SizedBox(width: 8),
                                buildEpisodeFillerBadge(),
                              ],
                            ],
                          ),
                          if (hasServerName) ...[
                            const SizedBox(height: 2),
                            Text(
                              episodeTitle,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    fontWeight: FontWeight.w500,
                                    color: theme.colorScheme.onSurfaceVariant
                                        .withValues(
                                          alpha: isWatched ? 0.55 : 0.72,
                                        ),
                                    height: 1.25,
                                  ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: LayoutConstants.spacingXs),
                    // Download icon — uses an explicit FocusNode so the parent
                    // onKeyEvent can force focus here from the body. Left from
                    // the icon returns focus to the body via this widget's own
                    // onKeyEvent.
                    if (isSelectionMode)
                      SizedBox(
                        height: vertical
                            ? 30
                            : _thumbnailWidth / _thumbnailAspectRatio,
                        width: 30,
                        child: Center(
                          child: Icon(
                            isSelected
                                ? Icons.check_circle_rounded
                                : Icons.radio_button_unchecked_rounded,
                            color: isSelected
                                ? primary
                                : theme.colorScheme.onSurfaceVariant,
                            size: 30,
                          ),
                        ),
                      )
                    else
                      _buildActionButtons(
                        context,
                        ref,
                        download.button,
                        downloadFocusNode,
                        bodyFocusNode,
                      ),
                  ],
                ).withEpisodeTrackWidth(maxContentWidth),
                if (showDescription &&
                    episode.description != null &&
                    episode.description!.isNotEmpty) ...[
                  const SizedBox(height: LayoutConstants.spacingSm),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4.0),
                    child: Text(
                      episode.description!,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant
                            .withValues(alpha: 0.8),
                        height: 1.4,
                      ),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    final surface = Semantics(
      selected: isCurrent || isSelected ? true : null,
      child: card,
    );
    // A row already inside the player changes streams without navigation.
    return onPlay == null ? CardFlightSource(child: surface) : surface;
  }

  Widget _buildActionButtons(
    BuildContext context,
    WidgetRef ref,
    Widget download,
    FocusNode focusNode,
    FocusNode bodyFocusNode,
  ) {
    final downloadAction = context.isDesktop
        ? ExcludeFocus(child: download)
        : _FocusableActionWrapper(
            focusNode: focusNode,
            bodyFocusNode: bodyFocusNode,
            child: download,
          );
    final openComments = episodeCommentsAction(context, parentItem, episode);
    final showWitanimeReport = parentItem.provider == WitanimeProvider.id;
    if (openComments == null && !showWitanimeReport) return downloadAction;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        downloadAction,
        if (openComments != null) ...[
          const SizedBox(height: _actionSpacing),
          ExcludeFocus(
            child: EpisodeActionChip(
              tooltip: appText(
                context,
                english: 'Episode comments',
                arabic: 'تعليقات الحلقة',
              ),
              icon: Icons.chat_bubble_outline_rounded,
              onPressed: openComments,
            ),
          ),
        ],
        if (showWitanimeReport) ...[
          const SizedBox(height: _actionSpacing),
          ExcludeFocus(
            child: EpisodeActionChip(
              tooltip: appText(
                context,
                english: 'Report an issue',
                arabic: 'الإبلاغ عن مشكلة',
              ),
              icon: Icons.flag_outlined,
              onPressed: () => unawaited(
                showWitanimeReportDialog(
                  context,
                  ref,
                  title: episodeActionTitle(parentItem, episode),
                  targetUrl: episode.url,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildThumbnail(
    BuildContext context,
    double progress,
    String? statusBadge, {
    required bool isWatched,
    double? width,
  }) {
    final episodePosterUrl = AppImageFallbacks.optional(episode.posterUrl);
    // Prefer the episode still (AniZip). Falling back through CachedNetworkImage
    // errorWidget to the anime banner caused a visible flash: after leaving
    // the episodes tab the still is evicted, remount treats it as an error,
    // and the in-memory banner paints for a frame before AniZip returns.
    final imageUrl =
        episodePosterUrl ??
        AppImageFallbacks.episode(
          bannerUrl: parentItem.bannerUrl,
          posterUrl: parentItem.posterUrl,
        );
    final placeholderColor = Theme.of(context)
        .colorScheme
        .surfaceContainerHighest;
    final isEpisodeStill = episodePosterUrl != null;

    Widget buildThumbnailImage(double paintedWidth) {
      if (imageUrl == null || imageUrl.isEmpty) {
        return const ThumbnailErrorPlaceholder();
      }
      return ArtworkDecode(
        paintedWidth: paintedWidth,
        sizeHighQualityToDisplay: true,
        bucketStandardDecode: true,
        builder: (BuildContext context, int? decodeWidth) => OctoImage(
          image: !kIsWeb && defaultTargetPlatform != TargetPlatform.windows && decodeWidth != null
              ? QueuedPosterImageProvider.defaultCacheDisk(imageUrl)
              : CachedNetworkImageProvider(imageUrl),
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          memCacheWidth: decodeWidth,
          filterQuality: FilterQuality.medium,
          fadeInDuration: Duration.zero,
          fadeOutDuration: Duration.zero,
          gaplessPlayback: true,
          placeholderBuilder: (_) => ColoredBox(color: placeholderColor),
          errorBuilder: (_, _, _) => isEpisodeStill
              ? ColoredBox(color: placeholderColor)
              : const ThumbnailErrorPlaceholder(),
        ),
      );
    }

    Widget buildArtwork() => LayoutBuilder(
      builder: (_, constraints) => buildThumbnailImage(
        constraints.hasBoundedWidth ? constraints.maxWidth : _thumbnailWidth,
      ),
    );

    return Stack(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(_thumbnailRadius),
          child: SizedBox(
            width: width ?? _thumbnailWidth,
            child: AspectRatio(
              aspectRatio: _thumbnailAspectRatio,
              // The still needn't rebuild with badges or selection. Reuse
              // the LayoutBuilder, not dimensions or an image: changes to the
              // actual constraints, DPR or artwork quality still propagate.
              child: HookBuilder(
                builder: (_) => useMemoized(buildArtwork, [
                  imageUrl,
                  isEpisodeStill,
                  placeholderColor,
                ]),
              ),
            ),
          ),
        ),
        if (isWatched)
          Positioned.fill(
            child: IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(_thumbnailRadius),
                  color: Colors.black.withValues(alpha: 0.28),
                ),
              ),
            ),
          ),
        if (isCurrent)
          const Positioned.fill(
            child: Align(
              child: Icon(
                Icons.play_arrow_rounded,
                color: Colors.white,
                size: 36,
                shadows: [Shadow(color: Colors.black87, blurRadius: 10)],
              ),
            ),
          ),
        if (progress > 0) buildEpisodeWatchProgressOverlay(context, progress),
        if (statusBadge != null)
          buildEpisodeWatchBadgeOverlay(context, statusBadge),
      ],
    );
  }
}

/// Wraps the small download icon so D-pad / Tab focus is unmistakable when it
/// has focus (the IconButton's default focus ring is too subtle on TV).
class _FocusableActionWrapper extends StatefulWidget {
  final Widget child;
  final FocusNode focusNode;
  final FocusNode bodyFocusNode;
  const _FocusableActionWrapper({
    required this.child,
    required this.focusNode,
    required this.bodyFocusNode,
  });

  @override
  State<_FocusableActionWrapper> createState() =>
      _FocusableActionWrapperState();
}

class _FocusableActionWrapperState extends State<_FocusableActionWrapper> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Focus(
      focusNode: widget.focusNode,
      onFocusChange: (f) => setState(() => _focused = f),
      onKeyEvent: (node, event) {
        // Left from the download icon returns focus to the card body.
        if ((event is KeyDownEvent || event is KeyRepeatEvent) &&
            event.logicalKey == LogicalKeyboardKey.arrowLeft &&
            widget.bodyFocusNode.canRequestFocus) {
          widget.bodyFocusNode.requestFocus();
          return KeyEventResult.handled;
        }
        // Enter/Select on the download icon activates it (the child
        // IconButton/InkWell already handles mouse tap, but D-pad
        // select events may not propagate to the IconButton.onPressed).
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.space)) {
          // Find and activate the nearest InkWell / IconButton child.
          // The child's onPressed is what we need to trigger.
          return KeyEventResult.ignored; // Let it bubble to the IconButton
        }
        return KeyEventResult.ignored;
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: _focused ? primary.withValues(alpha: 0.22) : null,
          border: Border.all(
            color: _focused ? primary : Colors.transparent,
            width: 2,
          ),
        ),
        child: widget.child,
      ),
    );
  }
}
