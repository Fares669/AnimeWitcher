import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/anime3rb_comment_models.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/features/comments/presentation/anime3rb_comments_screen.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_comments_screen.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/core/utils/episode_label.dart';
import 'package:animewitcher/core/utils/image_fallbacks.dart';
import 'package:animewitcher/core/utils/layout_constants.dart';
import 'package:animewitcher/core/utils/responsive_breakpoints.dart';

import 'package:animewitcher/shared/widgets/episode_filler_badge.dart';
import 'package:animewitcher/shared/widgets/episode_watch_presentation.dart';

import '../../../../shared/widgets/thumbnail_error_placeholder.dart';
import '../../../library/presentation/download_delete_confirmation.dart';
import '../../../library/presentation/download_progress_v2_provider.dart';
import '../../../library/presentation/downloads_provider.dart';
import '../../../library/presentation/history_provider.dart';
import '../details_controller.dart';
import '../download_launcher.dart';
import '../downloaded_file_provider.dart';
import 'episode_action_chip.dart';
import 'episode_download_index.dart';
import 'download_progress_dialog.dart';
import 'download_management_dialog.dart';
import 'witanime_report_dialog.dart';
import '../../../../l10n/generated/app_localizations.dart';

String _downloadDialogTitle(MultimediaItem parentItem, Episode episode) =>
    formatEpisodeLabel(
      episode: episode.episode,
      title: episode.name,
      isFinal: episode.isFinal,
      serverName: episode.serverName,
      whenEmpty: () => parentItem.title,
    );

class EpisodeCard extends HookConsumerWidget {
  static const double _thumbnailAspectRatio = 16 / 9;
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

  const EpisodeCard({
    super.key,
    required this.episode,
    required this.parentItem,
    this.width,
    this.plain = false,
    this.vertical = false,
    this.showDescription = true,
  });

  Future<void> _deleteCompletedDownload(
    BuildContext context,
    WidgetRef ref,
    DownloadItem item,
  ) async {
    await confirmAndRemoveDownload(context, ref, item);
    if (!context.mounted) return;
    await ref
        .read(downloadedFilesProvider.notifier)
        .checkFile(parentItem, episode: episode);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;

    // Progress, focus and selection can rebuild a card without changing its
    // raw episode labels. The two display lines have independent inputs.
    final episodeTitle = useMemoized(
      () => realEpisodeTitle(episode.name),
      [episode.name],
    );
    final episodeNumberLabel = useMemoized(
      () => formatEpisodePrimaryLabel(
        episode: episode.episode,
        isFinal: episode.isFinal,
        serverName: episode.serverName,
      ),
      [episode.episode, episode.isFinal, episode.serverName],
    );
    final hasPrimaryLabel = episodeNumberLabel.isNotEmpty;
    final hasServerName = episodeTitle.isNotEmpty;
    final historyRepo = ref.watch(historyRepositoryProvider);
    ref.watch(watchHistoryProvider);
    ref.watch(episodeWatchRevisionProvider);
    ref.watch(accountDataRevisionProvider);
    final episodeWatchRepo = ref.watch(episodeWatchRepositoryProvider);

    final explicitWatchState = episodeExplicitStateFor(
      episodeWatchRepo,
      parentItem,
      episode,
    );
    // A visible explicit mark is authoritative, including false. Do not
    // resolve the same local digest again just to find the watch status.
    final isWatched =
        explicitWatchState ??
        episodeIsWatchedFor(episodeWatchRepo, parentItem, episode);
    // A watched row paints a full meter and the watched badge regardless
    // of saved progress or the last episode. Read those only when needed.
    final watch = episode.watchPresentation(
      l10n,
      isWatched ? null : historyRepo.getWatchHistoryItem(parentItem),
      isWatched
          ? 0.0
          : episode.historyProgress(historyRepo, parentItem).progress,
      isWatched: isWatched,
      explicitWatchState: explicitWatchState,
    );

    final episodeTrackingUrl = episode.url.trim();
    final scope = ref.watch(
      episodeDownloadScopeProvider((
        provider: parentItem.provider,
        url: parentItem.url,
      )),
    );
    final downloadIndex = episodeDownloadsForDetailsProvider(scope);
    final (:completedDownload, :isDownloading) = ref.watch(
      downloadIndex.select((index) {
        final (:completed, :active) = index.forEpisode(episodeTrackingUrl);
        return (completedDownload: completed, isDownloading: active != null);
      }),
    );

    final detailsProvider = detailsControllerProvider(
      detailsControllerKey(parentItem),
    );
    final selectionKey = episodeSelectionKey(episode);
    final (:isSelectionMode, :isSelected) = ref.watch(
      detailsProvider.select(
        (state) => (
          isSelectionMode: state.selectedEpisodeKeys.isNotEmpty,
          isSelected: state.selectedEpisodeKeys.contains(selectionKey),
        ),
      ),
    );

    final fileKey = useMemoized(
      () => downloadedFileKeyInScope(episode.url, providerScope: scope.$1),
      [episode.url, scope.$1],
    );
    // Each visible row resolves its file asynchronously. Watching the whole
    // map rebuilds every row for every result as the user scrolls.
    final downloadedFile = ref.watch(
      downloadedFilesProvider.select((files) => files[fileKey]),
    );

    // Check for downloaded file on load
    useEffect(() {
      if (!isDownloading) {
        Future.microtask(() {
          if (ref.context.mounted) {
            ref
                .read(downloadedFilesProvider.notifier)
                .checkFile(parentItem, episode: episode);
          }
        });
      }
      return null;
    }, [episode.url, isDownloading]);

    final isFocused = useState(false);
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
      color: isWatched
          ? theme.colorScheme.onSurface.withValues(alpha: 0.65)
          : theme.colorScheme.onSurface,
    );

    void showActiveDownload() {
      // The card body does not watch progress, so a Menu key or chip tap
      // must resolve the currently owned task when it is pressed.
      final active = ref
          .read(downloadIndex)
          .forEpisode(episodeTrackingUrl)
          .active;
      if (active == null) return;
      final logicalId = active.logicalId?.trim();
      final hasLogicalId = logicalId != null && logicalId.isNotEmpty;
      if (!hasLogicalId &&
          ref.read(downloadProgressProvider)[episode.url]?.taskId !=
              active.id) {
        return;
      }
      DownloadProgressDialog.show(
        context,
        _downloadDialogTitle(parentItem, episode),
        hasLogicalId ? logicalId : episode.url,
      );
    }

    Widget activeDownloadAction() => Consumer(
      builder: (context, actionRef, _) {
        final active = actionRef.watch(
          downloadIndex.select((index) {
            final item = index.forEpisode(episodeTrackingUrl).active;
            if (item == null) return null;
            return (item.id, item.logicalId?.trim(), item.progress);
          }),
        );
        if (active == null) return const SizedBox.shrink();
        final (taskId, logicalId, fallback) = active;
        final (value, status) = logicalId != null && logicalId.isNotEmpty
            ? actionRef.watch(
                downloadProgressProvider.select((items) {
                  final current = items[logicalId];
                  if (current == null || current.taskId != taskId) {
                    return (null, null);
                  }
                  return (current.progress, current.status);
                }),
              )
            : (null, null);
        return _buildDownloadProgressChip(
          context,
          value ?? fallback,
          status,
          showActiveDownload,
        );
      },
    );

    void triggerDownload() {
      if (completedDownload != null && !isDownloading) {
        unawaited(_deleteCompletedDownload(context, ref, completedDownload));
      } else if (downloadedFile != null && !isDownloading) {
        DownloadManagementDialog.show(
          context,
          ref.read(detailsProvider).item ?? parentItem,
          downloadedFile,
          episode: episode,
        );
      } else if (isDownloading) {
        showActiveDownload();
      } else {
        ref
            .read(downloadLauncherProvider)
            .launch(
              context,
              parentItem,
              episodeUrl: episode.url,
              episode: episode,
            );
      }
    }

    void updateSelection() {
      HapticFeedback.selectionClick();

      ref
          .read(
            detailsControllerProvider(detailsControllerKey(parentItem))
                .notifier,
          )
          .toggleEpisodeSelection(episode);
    }

    void handleEpisodeTap() {
      final selectionActive = ref
          .read(detailsControllerProvider(detailsControllerKey(parentItem)))
          .selectedEpisodeKeys
          .isNotEmpty;

      if (selectionActive) {
        updateSelection();
        return;
      }

      ref
          .read(
            detailsControllerProvider(detailsControllerKey(parentItem))
                .notifier,
          )
          .handlePlayPress(context, parentItem, specificEpisode: episode);
    }

    final selectKeyDown = useRef(false);
    final longPressTriggered = useRef(false);

    return Focus(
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
            triggerDownload();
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
                handleEpisodeTap();
              }
              selectKeyDown.value = false;
              longPressTriggered.value = false;
              return KeyEventResult.handled;
            }
          }

          return KeyEventResult.ignored;
        },
        child: InkWell(
          onTap: handleEpisodeTap,
          onLongPress: updateSelection,
          borderRadius: BorderRadius.circular(12),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: width,
            decoration: BoxDecoration(
              color: isSelected
                  ? primary.withValues(alpha: 0.24)
                  : isFocused.value
                  ? primary.withValues(alpha: 0.18)
                  : plain
                  ? Colors.transparent
                  : isWatched
                  ? watchedCardColor
                  : normalCardColor,
              borderRadius: BorderRadius.circular(12.0),
              border: Border.all(
                color: isSelected || isFocused.value
                    ? primary
                    : plain
                    ? Colors.transparent
                    : Theme.of(context).dividerColor.withValues(
                        alpha: Theme.of(context).brightness == Brightness.dark
                            ? 0.1
                            : 0.5,
                      ),
                width: isSelected || isFocused.value ? _focusedBorderWidth : 1,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            padding: const EdgeInsets.all(LayoutConstants.spacingSm),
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
                        height: vertical ? 30 : 140 / _thumbnailAspectRatio,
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
                        completedDownload,
                        downloadedFile,
                        isDownloading ? activeDownloadAction() : null,
                        downloadFocusNode,
                        bodyFocusNode,
                      ),
                  ],
                ),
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
  }

  Widget _buildActionButtons(
    BuildContext context,
    WidgetRef ref,
    DownloadItem? completedDownload,
    File? downloadedFile,
    Widget? activeAction,
    FocusNode focusNode,
    FocusNode bodyFocusNode,
  ) {
    final rawDownload =
        activeAction ??
        _buildRawActionButton(context, ref, completedDownload, downloadedFile);
    final Widget? downloadAction;
    // No download permission must not also hide the independent comments.
    if (rawDownload == null) {
      downloadAction = null;
    } else if (context.isDesktop) {
      downloadAction = ExcludeFocus(child: rawDownload);
    } else {
      downloadAction = _FocusableActionWrapper(
        focusNode: focusNode,
        bodyFocusNode: bodyFocusNode,
        child: rawDownload,
      );
    }

    final commentsTarget = isAnimeWitcherCommentItem(parentItem)
        ? animeWitcherEpisodeCommentTarget(parentItem, episode)
        : null;
    final anime3rbCommentsTarget = Anime3rbCommentTarget.fromEpisode(
      parentItem,
      episode,
    );
    final showWitanimeReport = parentItem.provider == WitanimeProvider.id;
    if (commentsTarget == null &&
        anime3rbCommentsTarget == null &&
        !showWitanimeReport) {
      return downloadAction ?? const SizedBox.shrink();
    }

    final extraButtons = <Widget>[
      if (commentsTarget != null)
        ExcludeFocus(
          child: EpisodeActionChip(
            tooltip: 'تعليقات الحلقة',
            icon: Icons.chat_bubble_outline_rounded,
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      AnimeWitcherCommentsScreen(target: commentsTarget),
                ),
              );
            },
          ),
        ),
      if (anime3rbCommentsTarget != null)
        ExcludeFocus(
          child: EpisodeActionChip(
            tooltip: 'تعليقات الحلقة',
            icon: Icons.chat_bubble_outline_rounded,
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      Anime3rbCommentsScreen(target: anime3rbCommentsTarget),
                ),
              );
            },
          ),
        ),
      if (showWitanimeReport)
        ExcludeFocus(
          child: EpisodeActionChip(
            tooltip: 'الإبلاغ عن مشكلة',
            icon: Icons.flag_outlined,
            onPressed: () => unawaited(
              showWitanimeReportDialog(
                context,
                ref,
                title: _downloadDialogTitle(parentItem, episode),
                targetUrl: episode.url,
              ),
            ),
          ),
        ),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (downloadAction != null) downloadAction,
        for (var i = 0; i < extraButtons.length; i++) ...[
          if (downloadAction != null || i > 0)
            const SizedBox(height: _actionSpacing),
          extraButtons[i],
        ],
      ],
    );
  }

  Widget? _buildRawActionButton(
    BuildContext context,
    WidgetRef ref,
    DownloadItem? completedDownload,
    File? downloadedFile,
  ) {
    if (completedDownload != null) {
      return EpisodeActionChip(
        tooltip: appText(
          context,
          english: 'Delete episode',
          arabic: 'حذف الحلقة',
        ),
        icon: Icons.delete_outline_rounded,
        color: Theme.of(context).colorScheme.error,
        onPressed: () => unawaited(
          _deleteCompletedDownload(context, ref, completedDownload),
        ),
      );
    } else if (downloadedFile != null) {
      return EpisodeActionChip(
        tooltip: appText(
          context,
          english: 'Delete episode',
          arabic: 'حذف الحلقة',
        ),
        icon: Icons.delete_outline_rounded,
        color: Theme.of(context).colorScheme.error,
        onPressed: () {
          DownloadManagementDialog.show(
            context,
            ref
                    .read(
                      detailsControllerProvider(
                        detailsControllerKey(parentItem),
                      ),
                    )
                    .item ??
                parentItem,
            downloadedFile,
            episode: episode,
          );
        },
      );
    } else {
      return EpisodeActionChip(
        tooltip: appText(
          context,
          english: 'Download episode',
          arabic: 'تنزيل الحلقة',
        ),
        icon: Icons.save_alt_rounded,
        onPressed: () {
          ref
              .read(downloadLauncherProvider)
              .launch(
                context,
                parentItem,
                episodeUrl: episode.url,
                episode: episode,
              );
        },
      );
    }
  }

  Widget _buildDownloadProgressChip(
    BuildContext context,
    double downloadProgress,
    TaskStatus? downloadProgressStatus,
    VoidCallback onPressed,
  ) {
    return EpisodeActionChip(
      tooltip: appText(context, english: 'Downloading', arabic: 'جارٍ التنزيل'),
      onPressed: onPressed,
      child: Padding(
        padding: const EdgeInsets.all(4.0),
        child: downloadProgressStatus == TaskStatus.paused
            ? Icon(
                Icons.pause_rounded,
                size: 16,
                color: Theme.of(context).colorScheme.primary,
              )
            : Stack(
                alignment: Alignment.center,
                children: [
                  CircularProgressIndicator(
                    value: downloadProgress > 0 ? downloadProgress : null,
                    strokeWidth: 2,
                  ),
                  Text(
                    "${(downloadProgress * 100).toInt()}%", // Display the percentage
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
    final reusePortraitArtwork =
        plain &&
        !vertical &&
        ResponsiveBreakpoints.isHandset(context) &&
        !context.isHandsetLandscape;

    Widget buildThumbnailImage(double paintedWidth) {
      if (imageUrl == null || imageUrl.isEmpty) {
        return const ThumbnailErrorPlaceholder();
      }
      return ArtworkDecode(
        paintedWidth: paintedWidth,
        sizeHighQualityToDisplay: true,
        bucketStandardDecode: true,
        builder: (BuildContext context, int? decodeWidth) => CachedNetworkImage(
          imageUrl: imageUrl,
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          memCacheWidth: decodeWidth,
          filterQuality: FilterQuality.medium,
          fadeInDuration: Duration.zero,
          fadeOutDuration: Duration.zero,
          useOldImageOnUrlChange: true,
          placeholder: (_, _) => ColoredBox(color: placeholderColor),
          errorWidget: (_, _, _) => isEpisodeStill
              ? ColoredBox(color: placeholderColor)
              : const ThumbnailErrorPlaceholder(),
        ),
      );
    }

    Widget buildArtwork() => LayoutBuilder(
      builder: (_, constraints) => buildThumbnailImage(
        constraints.hasBoundedWidth ? constraints.maxWidth : 140.0,
      ),
    );

    return Stack(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            width: width ?? 140,
            child: AspectRatio(
              aspectRatio: _thumbnailAspectRatio,
              // The still needn't rebuild with badges or selection. Reuse
              // the LayoutBuilder, not dimensions or an image: changes to the
              // actual constraints, DPR or artwork quality still propagate.
              child: reusePortraitArtwork
                  ? HookBuilder(
                      builder: (_) => useMemoized(buildArtwork, [
                        imageUrl,
                        isEpisodeStill,
                        placeholderColor,
                      ]),
                    )
                  : buildArtwork(),
            ),
          ),
        ),
        if (isWatched)
          Positioned.fill(
            child: IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  color: Colors.black.withValues(alpha: 0.28),
                ),
              ),
            ),
          ),
        if (progress > 0)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 3,
              backgroundColor: Colors.black26,
              valueColor: AlwaysStoppedAnimation<Color>(
                Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
        if (statusBadge != null)
          Positioned(
            top: 8,
            left: 8,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primary
                    .withValues(alpha: 0.9),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                statusBadge,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 9,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.5,
                ),
              ),
            ),
          ),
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
