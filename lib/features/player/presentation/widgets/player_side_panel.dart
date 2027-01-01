import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/utils/media_display_labels.dart';

import 'package:flutter/rendering.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:octo_image/octo_image.dart';
import '../../../../core/network/queued_poster_image_provider.dart';

import 'dart:ui' show ImageFilter;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/services/download_v2/download_task_status.dart';
import 'package:collection/collection.dart';
import 'package:intl/intl.dart' show Bidi;
import 'package:animewitcher/l10n/generated/app_localizations.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/storage/history_repository.dart';
import '../../../../core/storage/episode_watch_repository.dart';
import '../../../../core/account/account_providers.dart';
import '../../../../core/services/download_v2/download_v2_models.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../core/utils/download_progress_data.dart'
    show DownloadProgressData, visibleDownloadFraction;
import '../../../library/presentation/download_delete_confirmation.dart';
import '../../../library/presentation/download_progress_v2_provider.dart';
import '../../../library/presentation/downloads_provider.dart';

import '../episode_navigation.dart' show samePlaybackEpisode;
import '../player_episode_rows.dart';
import '../player_controller.dart';
import '../../../details/presentation/details_controller.dart';
import '../../../details/presentation/playback_launcher.dart';
import '../../../details/presentation/download_launcher.dart';
import '../../../details/presentation/downloaded_file_provider.dart';
import '../../../details/presentation/widgets/download_management_dialog.dart';
import '../../../details/presentation/widgets/download_progress_dialog.dart';
import '../../../details/presentation/widgets/episode_action_chip.dart';
import 'hotstar_player_style.dart';
import 'player_key_activation.dart';

import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/core/utils/episode_label.dart';
import 'package:animewitcher/core/utils/episode_order.dart';

const List<Shadow> _kGlassTextShadow = [
  Shadow(color: Colors.black54, offset: Offset(0, 1.5), blurRadius: 3.0),
];

DownloadItem? _activeEpisodeDownload(
  List<DownloadItem> downloads,
  String episodeUrl,
  MultimediaItem parentItem,
) {
  final key = episodeUrl.trim();
  final parentUrl = parentItem.url.trim();
  return downloads.firstWhereOrNull((item) {
    final matches =
        item.trackingUrl.trim() == key ||
        (item.episode?.url.trim() ?? '') == key;
    if (item.mediaKind != DownloadMediaKind.videoEpisode ||
        !matches ||
        !sameDownloadProvider(item.item, parentItem) ||
        (parentUrl.isNotEmpty && item.item.url.trim() != parentUrl)) {
      return false;
    }
    return item.status != TaskStatus.complete &&
        item.status != TaskStatus.canceled;
  });
}

typedef _EpisodeDownloadProjection = ({
  DownloadItem? completedDownload,
  DownloadItem? activeDownload,
  String? progressKey,
});

// Preserve first matches in provider order and check legacy URL alias safety.
_EpisodeDownloadProjection _projectEpisodeDownloads(
  List<DownloadItem> downloads,
  String episodeUrl,
  MultimediaItem parentItem,
) {
  final key = episodeUrl.trim();
  final parentUrl = parentItem.url.trim();
  DownloadItem? completed;
  DownloadItem? active;
  String? logicalId;
  var aliasConflicts = false;

  for (final item in downloads) {
    if (item.mediaKind != DownloadMediaKind.videoEpisode ||
        (item.trackingUrl.trim() != key && item.episode?.url.trim() != key)) {
      continue;
    }
    final sameProvider = sameDownloadProvider(item.item, parentItem);
    final sameParent = item.item.url.trim() == parentUrl;
    if (!sameProvider || !sameParent) aliasConflicts = true;
    if (sameProvider && (parentUrl.isEmpty || sameParent)) {
      if (item.status == TaskStatus.complete) {
        // completedEpisodeDownload deliberately rejects an empty target URL.
        if (key.isNotEmpty) completed ??= item;
      } else if (active == null && item.status != TaskStatus.canceled) {
        active = item;
        logicalId = item.logicalId?.trim();
      }
    }
    if (active != null &&
        (completed != null || key.isEmpty) &&
        (logicalId?.isNotEmpty == true || aliasConflicts)) {
      break;
    }
  }

  return (
    completedDownload: completed,
    activeDownload: active,
    progressKey: active == null || logicalId?.isNotEmpty == true
        ? logicalId
        : aliasConflicts
        ? null
        : episodeUrl,
  );
}

String _playerEpisodeDownloadTitle(
  BuildContext context,
  MultimediaItem item,
  Episode episode,
) {
  final label = localizedEpisodeLabel(
    context,
    episode: episode.episode,
    title: episode.name,
    aniZipEnglishTitle: episode.aniZipEnglishTitle,
    isFinal: episode.isFinal,
    serverName: episode.serverName,
  );
  return label.isEmpty ? item.title : label.full;
}

void _showPendingEpisodeDownloadProgress(
  BuildContext context,
  DownloadItem download,
  MultimediaItem parentItem,
  Episode episode,
  String logicalId,
) {
  final taskId = download.id;
  final parentKey = parentItem.url.trim();
  final episodeKey = episode.url.trim();
  showDialog<void>(
    context: context,
    builder: (dialogContext) => Consumer(
      builder: (context, ref, _) {
        final current = ref.watch(
          downloadsProvider.select((snapshot) {
            final row = snapshot.value?.firstWhereOrNull(
              (item) =>
                  item.id == taskId &&
                  item.mediaKind == DownloadMediaKind.videoEpisode &&
                  item.logicalId?.trim() == logicalId &&
                  sameDownloadProvider(item.item, parentItem) &&
                  item.item.url.trim() == parentKey &&
                  (item.trackingUrl.trim() == episodeKey ||
                      item.episode?.url.trim() == episodeKey) &&
                  item.status != TaskStatus.complete &&
                  item.status != TaskStatus.canceled,
            );
            return row == null
                ? null
                : (
                    progress: row.progress,
                    status: row.status,
                    totalSize: row.totalBytes ?? -1,
                  );
          }),
        );
        final observed = ref.watch(
          downloadProgressProvider.select((progress) {
            final row = progress[logicalId];
            if (row == null || row.taskId != taskId) return null;
            return (
              progress: row.progress,
              status: row.status,
              totalSize: row.totalSize,
              completedPages: row.completedPages,
              totalPages: row.totalPages,
            );
          }),
        );
        final snapshot = current == null
            ? null
            : DownloadProgressData(
                taskId: taskId,
                progress: observed?.progress ?? current.progress,
                status: observed?.status ?? current.status,
                totalSize: observed?.totalSize ?? current.totalSize,
                completedPages: observed?.completedPages,
                totalPages: observed?.totalPages,
              );

        // The V2 task can exist before its first progress projection. Supply
        // only this task's exact logical key until the live snapshot arrives.
        return ProviderScope(
          overrides: [
            downloadProgressProvider.overrideWithValue({
              if (snapshot != null) logicalId: snapshot,
            }),
          ],
          child: DownloadProgressDialog(
            title: _playerEpisodeDownloadTitle(context, parentItem, episode),
            trackingUrl: logicalId,
          ),
        );
      },
    ),
  );
}

/// A reusable right-anchored drawer shell for the player.
///
/// Layout is a pure [Row] — an [Expanded] scrim on the left, the drawer surface
/// on the right — so there is no inner [Stack] and no magic-offset [Positioned].
/// The parent mounts it via a single `Positioned.fill` in the one overlay layer
/// that already sits over the video.
///
/// Visibility animates the drawer width (0 → [panel width]); the content is held
/// at full width by an [OverflowBox] pinned to the right edge, so it slides
/// cleanly from the right in both directions. The shell is present from the
/// start, but the content only mounts on the first opening. Once mounted,
/// keep it for subsequent focus, scrolling and in-flight choices. While
/// closed it ignores pointers and is excluded from focus, so taps and D-pad
/// fall through to the chrome below.
class PlayerSidePanel extends StatefulWidget {
  final bool isVisible;
  final bool isTv;
  final VoidCallback onDismiss;
  final Widget child;

  const PlayerSidePanel({
    super.key,
    required this.isVisible,
    required this.onDismiss,
    required this.child,
    this.isTv = false,
  });

  @override
  State<PlayerSidePanel> createState() => _PlayerSidePanelState();
}

class _PlayerSidePanelState extends State<PlayerSidePanel> {
  late bool _hasOpened = widget.isVisible;
  final _drawerScope = FocusScopeNode(debugLabel: 'player_side_panel');

  @override
  void dispose() {
    _drawerScope.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant PlayerSidePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isVisible) _hasOpened = true;
  }

  @override
  Widget build(BuildContext context) {
    final PlayerSidePanel(:isVisible, :onDismiss, :child) = widget;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final panel = LayoutBuilder(
      builder: (context, constraints) {
        final screen = MediaQuery.sizeOf(context);
        final size = Size(
          constraints.hasBoundedWidth ? constraints.maxWidth : screen.width,
          constraints.hasBoundedHeight ? constraints.maxHeight : screen.height,
        );
        final isCompact = size.shortestSide < 600;
        final basePanelWidth = isCompact
            ? (size.width * 0.8).clamp(260.0, 380.0)
            : 350.0;
        // A 5% scrim leaves just 16 logical pixels to dismiss on phones.
        // Leave room for a thumb without starving very narrow split panes.
        final episodeDrawer = child is PlayerEpisodesPanel;
        final widthScale = episodeDrawer ? 1.25 : 1.0;
        final maxWidth = episodeDrawer
            ? size.width - (size.width * .20).clamp(0, 48)
            : size.width * .95;
        final panelWidth = (basePanelWidth * widthScale)
            .clamp(0.0, maxWidth)
            .toDouble();

        // Keep the expensive subtree stable while the viewport animates.
        final surface = _hasOpened
            ? _PanelSurface(
                child: FocusScope(
                  node: _drawerScope,
                  child: FocusTraversalGroup(
                    policy: WidgetOrderTraversalPolicy(),
                    child: child,
                  ),
                ),
              )
            : null;

        return IgnorePointer(
          ignoring: !isVisible,
          child: ExcludeFocus(
            excluding: !isVisible,
            child: ExcludeSemantics(
              excluding: !isVisible,
              child: Row(
                textDirection: TextDirection.ltr,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Semantics(
                      button: true,
                      label: isVisible
                          ? MaterialLocalizations.of(context)
                                .modalBarrierDismissLabel
                          : null,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: onDismiss,
                        child: AnimatedContainer(
                          duration: reduceMotion
                              ? Duration.zero
                              : HotstarPlayerStyle.controlFadeDuration,
                          color: Colors.black.withValues(
                            alpha: isVisible ? 0.45 : 0.0,
                          ),
                        ),
                      ),
                    ),
                  ),
                  ClipRect(
                    child: AnimatedContainer(
                      duration: reduceMotion
                          ? Duration.zero
                          : HotstarPlayerStyle.panelMotionDuration,
                      curve: Curves.fastOutSlowIn,
                      width: isVisible ? panelWidth : 0,
                      child: LayoutBuilder(
                        builder: (context, viewport) => OverflowBox(
                          alignment: Alignment.centerRight,
                          minWidth: panelWidth,
                          maxWidth: panelWidth,
                          child: surface == null
                              ? null
                              : Offstage(
                                  // Preserve the fixed-width layout and
                                  // scroll state, but don't paint the blur or
                                  // rows once the viewport is fully closed.
                                  offstage: viewport.maxWidth == 0,
                                  child: surface,
                                ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );

    // Keep the zero-width animation endpoints mounted for the first tap.
    // The full-screen toggle changes both constraints on every tick; until
    // this drawer has content it needs neither layout updates nor paint.
    return Opacity(
      opacity: _hasOpened ? 1 : 0,
      child: FractionallySizedBox(
        widthFactor: _hasOpened ? null : 0,
        heightFactor: _hasOpened ? null : 0,
        child: panel,
      ),
    );
  }
}

class _PanelSurface extends StatelessWidget {
  final Widget child;

  const _PanelSurface({required this.child});

  // Reuse the two immutable edge passes, in hairline-then-wash paint order.
  static final _hairlineEdge = _rightEdge(.5, .12, const [0, .15, .85, 1]);
  static final _softEdge = _rightEdge(1.5, .04, const [0, .20, .80, 1]);

  static Widget _rightEdge(double width, double alpha, List<double> stops) {
    final fade = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: const [
        Colors.transparent,
        Colors.white,
        Colors.white,
        Colors.transparent,
      ],
      stops: stops,
    );
    return Positioned.fill(
      child: Align(
        alignment: Alignment.centerRight,
        child: SizedBox(
          // Only the right stroke has pixels. Keep the same mask operation
          // and transparent padding around its inner anti-aliased edge, but
          // don't give the shader the entire drawer-sized layer bounds.
          width: 4,
          height: double.infinity,
          child: IgnorePointer(
            child: ShaderMask(
              shaderCallback: fade.createShader,
              blendMode: BlendMode.dstIn,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(
                    right: BorderSide(
                      color: Colors.white.withValues(alpha: alpha),
                      width: width,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.50),
            blurRadius: 50,
            spreadRadius: 0,
            offset: const Offset(-8, 0),
          ),
        ],
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 22.0, sigmaY: 22.0),
              child: const DecoratedBox(
                decoration: BoxDecoration(color: Color(0xA6060608)),
              ),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Colors.white.withValues(alpha: 0.04),
                      Colors.white.withValues(alpha: 0.01),
                      Colors.transparent,
                    ],
                    stops: const [0.0, 0.4, 1.0],
                  ),
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(-0.6, -0.7),
                    radius: 1.5,
                    colors: [
                      Colors.white.withValues(alpha: 0.02),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          _hairlineEdge,
          _softEdge,
          Positioned.fill(child: child),
        ],
      ),
    );
  }
}

class PlayerEpisodesPanel extends ConsumerStatefulWidget {
  final MultimediaItem item;
  final bool isTv;
  final bool isVisible;
  final VoidCallback onClose;
  final Future<void> Function(Episode)? onChooseStartupEpisode;

  const PlayerEpisodesPanel({
    super.key,
    required this.item,
    required this.onClose,
    this.onChooseStartupEpisode,
    this.isTv = false,
    this.isVisible = true,
  });

  @override
  ConsumerState<PlayerEpisodesPanel> createState() =>
      _PlayerEpisodesPanelState();
}

class _PlayerEpisodesPanelState extends ConsumerState<PlayerEpisodesPanel> {
  final FocusNode _anchorNode = FocusNode(debugLabel: 'episodes_panel_anchor');
  final FocusNode _jumpNode = FocusNode(debugLabel: 'episodes_panel_jump');
  final FocusNode _closeNode = FocusNode(debugLabel: 'episodes_panel_close');
  int? _jumpCenter;
  String? _jumpEpisode;
  int _jumpRevision = 0;
  Object? _pendingEpisodeChoice;

  ({
    List<Episode> catalogue,
    String? currentUrl,
    Episode? anchor,
    bool isSeries,
    bool ascending,
    DubStatus variant,
    List<Object> rows,
    int anchorIndex,
  })?
  _rowLayout;

  ({List<Object> rows, int anchorIndex}) _episodeRowLayout({
    required List<Episode> catalogue,
    required String? currentUrl,
    required Episode? anchor,
    required bool isSeries,
    required bool ascending,
  }) {
    // Watch/history updates may rebuild mounted cards without changing the
    // catalogue, its ordering or the current episode used as the focus anchor.
    final previous = _rowLayout;
    final sameCatalogue =
        previous != null &&
        identical(previous.catalogue, catalogue) &&
        previous.isSeries == isSeries &&
        previous.ascending == ascending;
    if (sameCatalogue &&
        previous.currentUrl == currentUrl &&
        samePlaybackEpisode(previous.anchor, anchor)) {
      return (rows: previous.rows, anchorIndex: previous.anchorIndex);
    }

    final variant = isSeries
        ? anchor?.dubStatus ??
              catalogue
                  .firstWhereOrNull((e) => e.url == currentUrl)
                  ?.dubStatus ??
              DubStatus.none
        : DubStatus.none;
    bool isAnchor(Object row) =>
        row is Episode &&
        row.url == currentUrl &&
        (anchor == null || samePlaybackEpisode(row, anchor));

    if (sameCatalogue && previous.variant == variant) {
      // Changing the active row within this dub only moves the anchor, not
      // any data in the sorted and grouped descriptors.
      final anchorIndex = previous.rows.indexWhere(isAnchor);
      _rowLayout = (
        catalogue: catalogue,
        currentUrl: currentUrl,
        anchor: anchor,
        isSeries: isSeries,
        ascending: ascending,
        variant: variant,
        rows: previous.rows,
        anchorIndex: anchorIndex,
      );
      return (rows: previous.rows, anchorIndex: anchorIndex);
    }

    final visible = variant == DubStatus.none
        ? catalogue
        : catalogue.where((e) => e.dubStatus == variant);
    final episodes = episodesInDisplayOrder(visible, ascending: ascending);
    // Descriptors only; the sliver still creates cards and history lazily.
    final rows = buildPlayerEpisodeRows(episodes);
    final anchorIndex = rows.indexWhere(isAnchor);
    _rowLayout = (
      catalogue: catalogue,
      currentUrl: currentUrl,
      anchor: anchor,
      isSeries: isSeries,
      ascending: ascending,
      variant: variant,
      rows: rows,
      anchorIndex: anchorIndex,
    );
    return (rows: rows, anchorIndex: anchorIndex);
  }

  @override
  void initState() {
    super.initState();
    if (widget.isVisible &&
        ref.read(playerControllerProvider).showEpisodeList) {
      _focusAnchor();
    }
  }

  @override
  void didUpdateWidget(covariant PlayerEpisodesPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isVisible && widget.isVisible) {
      // Reopening is a new intent even if the user dismisses without picking.
      _pendingEpisodeChoice = null;
      _focusAnchor();
    }
  }

  @override
  void dispose() {
    _anchorNode.dispose();
    _jumpNode.dispose();
    _closeNode.dispose();
    super.dispose();
  }

  void _focusAnchor() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.isVisible) return;
      final ctx = _anchorNode.context;
      if (ctx == null) {
        // A lazy list may not have attached the selected row yet. Keep
        // controls local to the drawer instead of activating the video below.
        (_jumpNode.context != null ? _jumpNode : _closeNode).requestFocus();
        return;
      }
      _anchorNode.requestFocus();
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.5,
        duration: MediaQuery.disableAnimationsOf(ctx)
            ? Duration.zero
            : const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  void _jumpToCurrent(int index, String? url) {
    setState(() {
      _jumpCenter = index;
      _jumpEpisode = url;
      _jumpRevision++;
    });
    _focusAnchor();
  }

  Future<void> _selectEpisode(BuildContext context, Episode episode) async {
    // A second pointer or key can arrive before the first close is painted.
    if (_pendingEpisodeChoice != null) return;
    final active = ref.read(playerControllerProvider);
    final controller = ref.read(playerControllerProvider.notifier);
    final item = widget.item;
    final route = ModalRoute.of(context);
    final token = _pendingEpisodeChoice = Object();
    widget.onClose();

    Episode? currentChoice() {
      if (!mounted ||
          !context.mounted ||
          route?.isCurrent == false ||
          !identical(_pendingEpisodeChoice, token)) {
        return null;
      }
      final now = ref.read(playerControllerProvider);
      if (!identical(ref.read(playerControllerProvider.notifier), controller) ||
          now.activeEpisodeUrl != active.activeEpisodeUrl ||
          now.sourceSessionId != active.sourceSessionId ||
          now.currentStreamIndex != active.currentStreamIndex ||
          widget.item.url != item.url ||
          widget.item.provider != item.provider) {
        return null;
      }
      // URLs can be shared by dubs or recycled when the provider refreshes.
      // Keep new metadata, but never send another episode a stale file.
      final catalogue = widget.item.episodes;
      if (identical(catalogue, item.episodes)) return episode;
      return catalogue?.firstWhereOrNull(
        (row) => samePlaybackEpisode(row, episode),
      );
    }

    try {
      // An Episode page explicitly allows replacing a still-loading episode.
      // The ordinary ready drawer retains its existing source chooser.
      final chooseStartupEpisode = widget.onChooseStartupEpisode;
      if (chooseStartupEpisode != null) {
        final current = currentChoice();
        if (current != null) await chooseStartupEpisode(current);
        return;
      }
      final selected = await ref
          .read(playbackLauncherProvider)
          .chooseSourceForItem(context, item, episode.url, episode: episode);
      // The launcher arbitrates overlapping choices on this route. The
      // drawer also owns the episode/source snapshot during that wait.
      if (selected == null) return;
      final current = currentChoice();
      if (current == null) return;
      await controller.loadEpisode(current, selectedSource: selected);
    } catch (_) {
      if (!context.mounted || currentChoice() == null) return;
      ref
          .read(notificationServiceProvider)
          .showError(AppLocalizations.of(context)!.playbackError);
    } finally {
      if (identical(_pendingEpisodeChoice, token)) _pendingEpisodeChoice = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    const panelDirection = TextDirection.rtl;
    final player = ref.read(playerControllerProvider.notifier);
    // A provider can reuse one link for several seasons or dubs. An audio
    // switch may invalidate the projection without changing the URL.
    final active = ref.watch(
      playerControllerProvider.select(
        (s) => (s.activeEpisodeUrl, s.sourceSessionId),
      ),
    );
    final currentUrl = active.$1 ?? player.currentEpisodeUrl;
    final selected = player.currentEpisode;
    final (:rows, :anchorIndex) = _episodeRowLayout(
      catalogue: widget.item.episodes ?? const <Episode>[],
      currentUrl: currentUrl,
      anchor: selected?.url == currentUrl ? selected : null,
      isSeries:
          widget.item.contentType == MultimediaContentType.series ||
          widget.item.contentType == MultimediaContentType.anime,
      ascending: ref.watch(
        detailsControllerProvider(detailsControllerKey(widget.item))
            .select((state) => state.isAscending),
      ),
    );
    final historyRepo = ref.read(historyRepositoryProvider);
    // The closed shell keeps this element for scroll/focus continuity, but
    // should not project history again until those rows can be seen.
    if (widget.isVisible) {
      ref.watch(episodeWatchRevisionProvider);
      ref.watch(accountDataRevisionProvider);
    }
    final episodeWatchRepo = widget.isVisible
        ? ref.watch(episodeWatchRepositoryProvider)
        : ref.read(episodeWatchRepositoryProvider);

    Widget buildRow(int index, bool compact) {
      final row = rows[index];
      if (row is int) return _PanelSubheader(title: l10n.seasonWithNumber(row));
      final ep = row as Episode;
      final isWatched = episodeIsWatchedFor(episodeWatchRepo, widget.item, ep);
      var progress = 1.0;
      if (!isWatched) {
        final (:position, :duration) = historyRepo.getEpisodeTimeline(
          ep.url,
          mainUrl: widget.item.url,
          season: ep.season,
          episode: ep.episode,
        );
        progress = duration > 0 ? (position / duration).clamp(0.0, 1.0) : 0.0;
      }
      return _EpisodeRow(
        compact: compact,
        parentItem: widget.item,
        episode: ep,
        isCurrent: index == anchorIndex,
        isWatched: isWatched,
        progress: progress,
        isTv: widget.isTv,
        focusNode: index == anchorIndex ? _anchorNode : null,
        onTap: () => unawaited(_selectEpisode(context, ep)),
      );
    }

    return SafeArea(
      left: false,
      child: LayoutBuilder(
        builder: (context, bounds) {
          // Compute once per drawer, not once for every visible card.
          final compact =
              bounds.maxWidth < 320 ||
              (bounds.maxWidth < 380 &&
                  MediaQuery.textScalerOf(context).scale(14) > 20);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 12, 20, 12),
                child: Directionality(
                  textDirection: panelDirection,
                  child: Row(
                    children: [
                      if (bounds.maxWidth >= 260) ...[
                        const Icon(
                          Icons.video_library_outlined,
                          color: Colors.white,
                          size: 22,
                        ),
                        const SizedBox(width: 14),
                      ],
                      Expanded(
                        child: FittedBox(
                          alignment: AlignmentDirectional.centerStart,
                          fit: BoxFit.scaleDown,
                          child: Text(
                            l10n.episodes,
                            textAlign: TextAlign.start,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: HotstarPlayerStyle.primaryText,
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.3,
                              shadows: _kGlassTextShadow,
                            ),
                          ),
                        ),
                      ),
                      // Earlier rows can still be outside a short or
                      // large-text viewport, including the first after
                      // browsing. Offer Jump whenever a queue has an anchor.
                      if (anchorIndex >= 0 && rows.length > 1)
                        IconButton(
                          focusNode: _jumpNode,
                          visualDensity: VisualDensity.standard,
                          constraints: const BoxConstraints(
                            minWidth: 48,
                            minHeight: 48,
                          ),
                          onPressed: () =>
                              _jumpToCurrent(anchorIndex, currentUrl),
                          tooltip: appText(
                            context,
                            english: 'Jump to current episode',
                            arabic: 'انتقل إلى الحلقة الحالية',
                          ),
                          icon: const Icon(Icons.my_location_rounded),
                          color: HotstarPlayerStyle.secondaryText,
                        ),
                      IconButton(
                        focusNode: _closeNode,
                        onPressed: widget.onClose,
                        tooltip: MaterialLocalizations.of(context)
                            .closeButtonTooltip,
                        visualDensity: VisualDensity.standard,
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        padding: EdgeInsets.zero,
                        iconSize: 22,
                        icon: const Icon(Icons.close_rounded),
                        color: HotstarPlayerStyle.secondaryText,
                      ),
                    ],
                  ),
                ),
              ),
              const Divider(color: HotstarPlayerStyle.divider, height: 1),
              Expanded(
                child: rows.isEmpty
                    ? _EmptyHint(text: l10n.noEpisodesFound)
                    : _OptionList(
                        key: ValueKey(_jumpRevision),
                        itemCount: rows.length,
                        itemBuilder: (_, index) => buildRow(index, compact),
                        centerIndex: _jumpEpisode == currentUrl
                            ? _jumpCenter
                            : null,
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _EpisodeRow extends ConsumerStatefulWidget {
  final bool compact;
  final MultimediaItem parentItem;
  final Episode episode;
  final bool isCurrent;
  final bool isWatched;
  final double progress;
  final bool isTv;
  final FocusNode? focusNode;
  final VoidCallback onTap;

  const _EpisodeRow({
    required this.compact,
    required this.parentItem,
    required this.episode,
    required this.isCurrent,
    required this.isWatched,
    required this.progress,
    required this.isTv,
    required this.onTap,
    this.focusNode,
  });

  @override
  ConsumerState<_EpisodeRow> createState() => _EpisodeRowState();
}

class _EpisodeRowState extends ConsumerState<_EpisodeRow> {
  bool _focused = false;
  bool _hovered = false;
  bool _deletingDownload = false;
  final _highlight = ValueNotifier<int>(0);

  void _updateHighlight(VoidCallback update) {
    // Keep the original refresh for virtual catalogue getters. Ordinary
    // rows have fixed label inputs and live download subscriptions; a local
    // hover/focus edge only needs to retarget the existing decoration.
    if (widget.episode.runtimeType != Episode ||
        widget.parentItem.runtimeType != MultimediaItem) {
      setState(update);
      return;
    }
    update();
    _highlight.value++;
  }

  @override
  void dispose() {
    _highlight.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _queueDownloadedFileCheck();
  }

  @override
  void didUpdateWidget(covariant _EpisodeRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.episode.url != widget.episode.url ||
        oldWidget.parentItem.url != widget.parentItem.url ||
        !sameDownloadProvider(oldWidget.parentItem, widget.parentItem)) {
      _queueDownloadedFileCheck();
    }
  }

  void _queueDownloadedFileCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final downloads =
          ref.read(downloadsProvider).value ?? const <DownloadItem>[];
      if (_activeEpisodeDownload(
            downloads,
            widget.episode.url,
            widget.parentItem,
          ) !=
          null) {
        return;
      }
      ref
          .read(downloadedFilesProvider.notifier)
          .checkFile(widget.parentItem, episode: widget.episode);
    });
  }

  Future<void> _deleteCompletedDownload(DownloadItem item) async {
    if (_deletingDownload) return;
    _deletingDownload = true;
    try {
      await confirmAndRemoveDownload(context, ref, item);
      if (!mounted) return;
      await ref
          .read(downloadedFilesProvider.notifier)
          .checkFile(widget.parentItem, episode: widget.episode);
    } catch (error) {
      if (mounted) {
        showDownloadActionError(
          context,
          ref.read(notificationServiceProvider),
          error,
        );
      }
    } finally {
      _deletingDownload = false;
    }
  }

  Widget _buildDownloadAction(
    BuildContext context, {
    required bool isDownloaded,
    required bool isDownloading,
    required double downloadProgress,
    required TaskStatus? progressStatus,
    required VoidCallback onPressed,
  }) {
    final targetSize = widget.isTv ? EpisodeActionChip.defaultSize : 48.0;
    if (isDownloaded && !isDownloading) {
      return EpisodeActionChip(
        size: targetSize,
        tooltip: appText(
          context,
          english: 'Delete episode',
          arabic: 'حذف الحلقة',
        ),
        icon: Icons.delete_outline_rounded,
        color: Theme.of(context).colorScheme.error,
        onPressed: onPressed,
      );
    }

    if (isDownloading) {
      final l10n = AppLocalizations.of(context)!;
      final progress = visibleDownloadFraction(downloadProgress);
      final statusLabel = switch (progressStatus) {
        TaskStatus.paused => l10n.downloadPaused,
        TaskStatus.enqueued => l10n.statusQueued,
        TaskStatus.waitingToRetry => l10n.statusWaiting,
        TaskStatus.failed => l10n.statusFailed,
        TaskStatus.notFound => l10n.fileNotFound,
        _ => l10n.downloading,
      };
      final marker = switch (progressStatus) {
        TaskStatus.paused => Icons.pause_rounded,
        TaskStatus.failed || TaskStatus.notFound => Icons.error_outline_rounded,
        TaskStatus.waitingToRetry => Icons.schedule_rounded,
        _ => null,
      };
      return EpisodeActionChip(
        size: targetSize,
        tooltip: statusLabel,
        onPressed: onPressed,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: marker != null
              ? Icon(
                  marker,
                  size: 16,
                  color: marker == Icons.error_outline_rounded
                      ? Theme.of(context).colorScheme.error
                      : Theme.of(context).colorScheme.primary,
                )
              : Stack(
                  alignment: Alignment.center,
                  children: [
                    CircularProgressIndicator(value: progress, strokeWidth: 2),
                    if (progress != null)
                      Text(
                        '${(progress * 100).toInt()}%',
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                  ],
                ),
        ),
      );
    }

    return EpisodeActionChip(
      size: targetSize,
      tooltip: appText(
        context,
        english: 'Download episode',
        arabic: 'تنزيل الحلقة',
      ),
      icon: Icons.save_alt_rounded,
      color: HotstarPlayerStyle.secondaryText,
      onPressed: onPressed,
    );
  }

  @override
  Widget build(BuildContext context) {
    final ep = widget.episode;
    final parentItem = widget.parentItem;
    // The paint selector and completion listener inspect the same delivered
    // snapshot. Share its projection without retaining a cache across row
    // builds or missing the synchronous active→inactive edge.
    AsyncValue<List<DownloadItem>>? projectedSnapshot;
    _EpisodeDownloadProjection? projection;
    _EpisodeDownloadProjection project(AsyncValue<List<DownloadItem>> snapshot) {
      if (!identical(projectedSnapshot, snapshot)) {
        projection = _projectEpisodeDownloads(
          snapshot.value ?? const <DownloadItem>[],
          ep.url,
          parentItem,
        );
        projectedSnapshot = snapshot;
      }
      return projection!;
    }

    final (:completedDownload, :activeDownload, :progressKey) = ref.watch(
      downloadsProvider.select(project),
    );
    final isDownloading = activeDownload != null;
    final logicalId = activeDownload?.logicalId?.trim();
    final selectedProgress = progressKey == null || activeDownload == null
        ? null
        : ref.watch(
            downloadProgressProvider.select((progress) {
              final row = progress[progressKey];
              if (row == null || row.taskId != activeDownload.id) return null;
              return (progress: row.progress, status: row.status);
            }),
          );
    final downloadProgress =
        selectedProgress?.progress ?? activeDownload?.progress ?? 0.0;
    final fileKey = downloadedFileKey(parentItem, episode: ep);
    final downloadedFile = ref.watch(
      downloadedFilesProvider.select((files) => files[fileKey]),
    );
    ref.listen(
      downloadsProvider.select((snapshot) => project(snapshot).activeDownload != null),
      (wasDownloading, isStillDownloading) {
        if (wasDownloading == true && !isStillDownloading) {
          _queueDownloadedFileCheck();
        }
      },
    );

    void triggerDownload() {
      if (_deletingDownload) return;
      if (completedDownload != null && !isDownloading) {
        unawaited(_deleteCompletedDownload(completedDownload));
      } else if (downloadedFile != null && !isDownloading) {
        DownloadManagementDialog.show(
          context,
          widget.parentItem,
          downloadedFile,
          episode: ep,
        );
      } else if (isDownloading) {
        if (logicalId != null && logicalId.isNotEmpty) {
          _showPendingEpisodeDownloadProgress(
            context,
            activeDownload,
            widget.parentItem,
            ep,
            logicalId,
          );
        } else if (selectedProgress != null) {
          DownloadProgressDialog.show(
            context,
            _playerEpisodeDownloadTitle(context, widget.parentItem, ep),
            ep.url,
          );
        }
      } else {
        ref
            .read(downloadLauncherProvider)
            .launch(
              context,
              widget.parentItem,
              episodeUrl: ep.url,
              episode: ep,
            );
      }
    }

    final accent = Theme.of(context).colorScheme.primary;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : HotstarPlayerStyle.fastMotionDuration;

    const rowDirection = TextDirection.rtl;
    final label = localizedEpisodeLabel(
      context,
      episode: ep.episode,
      title: ep.name,
      aniZipEnglishTitle: ep.aniZipEnglishTitle,
      serverName: ep.serverName,
      isFinal: ep.isFinal,
    );
    final title = label.secondary;
    // Classification must use the source's label, not its translated text.
    final standaloneLabel = isStandaloneEpisodeLabel(
      ep.serverName.trim().isNotEmpty ? ep.serverName : ep.name,
    );
    final thumbnail = _EpisodeThumbnail(
      posterUrl: ep.posterUrl,
      isCurrent: widget.isCurrent,
      isWatched: widget.isWatched,
      progress: widget.progress,
    );
    final metadata = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (label.primary.isNotEmpty)
              Text(
                label.primary,
                // At 200% text a narrow drawer can wrap the
                // episode number below the title word.
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.start,
                style: TextStyle(
                  color: widget.isCurrent
                      ? HotstarPlayerStyle.primaryText
                      : HotstarPlayerStyle.secondaryText,
                  fontSize: 14,
                  fontWeight: widget.isCurrent
                      ? FontWeight.w800
                      : FontWeight.w600,
                  shadows: _kGlassTextShadow,
                ),
              ),
            if (ep.isFiller) const _FillerBadge(),
            if (ep.dubStatus != DubStatus.none && !standaloneLabel)
              _DubBadge(dubStatus: ep.dubStatus, isCurrent: widget.isCurrent),
          ],
        ),
        if (title.isNotEmpty && title.trim() != label.primary.trim()) ...[
          if (label.primary.isNotEmpty ||
              ep.isFiller ||
              ep.dubStatus != DubStatus.none)
            const SizedBox(height: 4),
          Text(
            title,
            textDirection: Bidi.startsWithRtl(title)
                ? TextDirection.rtl
                : TextDirection.ltr,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.right,
            style: TextStyle(
              color: widget.isCurrent
                  ? Color.lerp(Colors.white, accent, .2)
                  : HotstarPlayerStyle.secondaryText,
              fontSize: 12,
              fontWeight: FontWeight.w500,
              shadows: _kGlassTextShadow,
            ),
          ),
        ],
      ],
    );
    final action = SizedBox(
      width: widget.isTv ? EpisodeActionChip.defaultSize : 48,
      child: ExcludeFocus(
        excluding: widget.isTv,
        child: _buildDownloadAction(
          context,
          isDownloaded: completedDownload != null || downloadedFile != null,
          isDownloading: isDownloading,
          downloadProgress: downloadProgress,
          progressStatus: selectedProgress?.status ?? activeDownload?.status,
          onPressed: triggerDownload,
        ),
      ),
    );

    return Semantics(
      button: true,
      selected: widget.isCurrent,
      child: Focus(
        focusNode: widget.focusNode,
        onFocusChange: (v) => _updateHighlight(() => _focused = v),
        // Enter on a nested download action must not also select its episode.
        onKeyEvent: (node, event) => node.hasPrimaryFocus
            ? handlePlayerActivationKey(event, widget.onTap)
            : KeyEventResult.ignored,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => _updateHighlight(() => _hovered = true),
          onExit: (_) => _updateHighlight(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: ValueListenableBuilder<int>(
              valueListenable: _highlight,
              builder: (context, _, child) => AnimatedContainer(
                duration: duration,
                margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                decoration: _panelRowDecoration(
                  accent: accent,
                  focusedOnTv: _focused && widget.isTv,
                  selected: widget.isCurrent,
                  hovered: _focused || _hovered,
                ),
                child: child,
              ),
              child: Directionality(
                textDirection: rowDirection,
                child: widget.compact
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Flexible(child: thumbnail),
                              const SizedBox(width: 8),
                              action,
                            ],
                          ),
                          const SizedBox(height: 8),
                          metadata,
                        ],
                      )
                    : Row(
                        children: [
                          thumbnail,
                          const SizedBox(width: 12),
                          Expanded(child: metadata),
                          const SizedBox(width: 10),
                          action,
                        ],
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FillerBadge extends StatelessWidget {
  const _FillerBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xFFD32F2F),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        appText(context, english: 'Filler', arabic: 'فلر'),
        style: const TextStyle(
          color: Colors.white,
          fontSize: 9,
          fontWeight: FontWeight.w800,
          height: 1.1,
        ),
      ),
    );
  }
}

class _DubBadge extends StatelessWidget {
  final DubStatus dubStatus;
  final bool isCurrent;

  const _DubBadge({required this.dubStatus, required this.isCurrent});

  @override
  Widget build(BuildContext context) {
    final isSub = dubStatus == DubStatus.subbed;
    final label = isSub
        ? AppLocalizations.of(context)!.sub.toUpperCase()
        : AppLocalizations.of(context)!.dub.toUpperCase();
    final tint = isSub ? const Color(0xFF64B5F6) : const Color(0xFFFFB74D);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: isCurrent ? 0.22 : 0.14),
        borderRadius: BorderRadius.circular(4),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            offset: const Offset(0, 1),
            blurRadius: 2,
          ),
          BoxShadow(
            color: tint.withValues(alpha: 0.18),
            offset: const Offset(0, -0.5),
            blurRadius: 1,
            spreadRadius: 0,
          ),
        ],
        border: Border.all(color: tint.withValues(alpha: 0.25), width: 0.5),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: isCurrent ? tint : tint.withValues(alpha: 0.85),
          fontSize: 9,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.8,
          height: 1.2,
          shadows: _kGlassTextShadow,
        ),
      ),
    );
  }
}

class _EpisodeThumbnail extends StatelessWidget {
  final String? posterUrl;
  final bool isCurrent;
  final bool isWatched;
  final double progress;

  const _EpisodeThumbnail({
    required this.posterUrl,
    required this.isCurrent,
    required this.isWatched,
    required this.progress,
  });

  @override
  Widget build(BuildContext context) {
    final hasPoster = posterUrl != null && posterUrl!.isNotEmpty;
    final hasProgress = !isWatched && progress > 0.02 && progress < 0.98;
    final watchedLabel = AppLocalizations.of(context)!.watched.toUpperCase();
    final accent = Theme.of(context).colorScheme.primary;
    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          width: 104,
          height: 58,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (hasPoster)
                ArtworkDecode(
                  paintedWidth: 104,
                  sizeHighQualityToDisplay: true,
                  builder: (BuildContext context, int? decodeWidth) =>
                      OctoImage(
                        image: !kIsWeb && defaultTargetPlatform != TargetPlatform.windows && decodeWidth != null
                            ? QueuedPosterImageProvider.defaultCacheDisk(posterUrl!)
                            : CachedNetworkImageProvider(posterUrl!),
                        fit: BoxFit.cover,
                        memCacheWidth: decodeWidth,
                        filterQuality: FilterQuality.medium,
                        fadeInDuration: Duration.zero,
                        fadeOutDuration: Duration.zero,
                        placeholderBuilder: (_) => const _ThumbPlaceholder(),
                        errorBuilder: (_, _, _) => const _ThumbPlaceholder(),
                      ),
                )
              else
                const _ThumbPlaceholder(),
              if (isWatched)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.28),
                  ),
                ),
              if (isCurrent)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.4),
                  ),
                  child: const Center(
                    child: Icon(
                      Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: 28,
                    ),
                  ),
                ),
              if (isWatched)
                Positioned(
                  top: 5,
                  left: 5,
                  right: 5,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: accent,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          watchedLabel,
                          style: TextStyle(
                            color: accent.computeLuminance() > .179
                                ? Colors.black
                                : Colors.white,
                            fontSize: 8,
                            fontWeight: FontWeight.w800,
                            height: 1.15,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (isWatched || hasProgress)
                Align(
                  alignment: Alignment.bottomCenter,
                  child: LinearProgressIndicator(
                    value: isWatched ? 1.0 : progress,
                    minHeight: 3,
                    backgroundColor: Colors.white24,
                    valueColor: AlwaysStoppedAnimation<Color>(accent),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ThumbPlaceholder extends StatelessWidget {
  const _ThumbPlaceholder();

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(
      color: Color(0x14FFFFFF),
      child: Center(
        child: Icon(
          Icons.movie_outlined,
          color: HotstarPlayerStyle.mutedText,
          size: 22,
        ),
      ),
    );
  }
}

class _OptionList extends StatelessWidget {
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final int? centerIndex;

  const _OptionList({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.centerIndex,
  });

  @override
  Widget build(BuildContext context) {
    final center = centerIndex;
    const cache = ScrollCacheExtent.pixels(1200);
    const padding = EdgeInsets.symmetric(vertical: 12);
    final list = center == null || center <= 0 || center >= itemCount
        ? ListView.builder(
            padding: padding,
            scrollCacheExtent: cache,
            itemCount: itemCount,
            itemBuilder: itemBuilder,
          )
        : CustomScrollView(
            center: const ValueKey('current-episode-center'),
            scrollCacheExtent: cache,
            slivers: [
              SliverList.builder(
                itemCount: center,
                itemBuilder: (context, index) =>
                    itemBuilder(context, center - 1 - index),
              ),
              SliverPadding(
                key: const ValueKey('current-episode-center'),
                padding: padding,
                sliver: SliverList.builder(
                  itemCount: itemCount - center,
                  itemBuilder: (context, index) =>
                      itemBuilder(context, center + index),
                ),
              ),
            ],
          );
    return FocusTraversalGroup(
      policy: WidgetOrderTraversalPolicy(),
      child: list,
    );
  }
}

class _EmptyHint extends StatelessWidget {
  final String text;

  const _EmptyHint({required this.text});

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: SingleChildScrollView(
        primary: false,
        child: Semantics(
          liveRegion: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
            child: Text(
              text,
              textAlign: TextAlign.start,
              style: const TextStyle(
                color: HotstarPlayerStyle.secondaryText,
                fontSize: 14,
                fontWeight: FontWeight.w600,
                shadows: _kGlassTextShadow,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

BoxDecoration _panelRowDecoration({
  required Color accent,
  required bool focusedOnTv,
  required bool selected,
  required bool hovered,
}) {
  final Color bg;
  if (focusedOnTv) {
    bg = accent.withValues(alpha: 0.30);
  } else if (selected) {
    bg = accent.withValues(alpha: 0.14);
  } else if (hovered) {
    bg = Colors.white.withValues(alpha: 0.08);
  } else {
    bg = Colors.transparent;
  }
  return BoxDecoration(
    color: bg,
    borderRadius: BorderRadius.circular(8),
    border: Border.all(
      color: focusedOnTv ? accent : Colors.transparent,
      width: 2,
    ),
    boxShadow: focusedOnTv
        ? [BoxShadow(color: accent.withValues(alpha: 0.35), blurRadius: 12)]
        : null,
  );
}

class _PanelSubheader extends StatelessWidget {
  final String title;

  const _PanelSubheader({required this.title});

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
        child: Text(
          title.toUpperCase(),
          textAlign: TextAlign.start,
          style: const TextStyle(
            color: HotstarPlayerStyle.mutedText,
            fontSize: 12,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.2,
            shadows: _kGlassTextShadow,
          ),
        ),
      ),
    );
  }
}
