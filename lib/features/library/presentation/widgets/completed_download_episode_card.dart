import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart'
    show ValueListenable, kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:octo_image/octo_image.dart';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/core/utils/image_fallbacks.dart';
import 'package:animewitcher/core/utils/layout_constants.dart';
import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:animewitcher/core/utils/catalog_title.dart';
import 'package:animewitcher/core/utils/media_display_labels.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_action_chip.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart'
    show watchHistoryProvider;
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/episode_filler_badge.dart';
import 'package:animewitcher/shared/widgets/episode_watch_presentation.dart';
import 'package:animewitcher/shared/widgets/thumbnail_error_placeholder.dart';

import '../download_episode_artwork.dart';
import '../downloads_provider.dart';

/// Episode-row presentation for the Completed downloads tab.
///
/// This deliberately follows the details-page [EpisodeCard] watch-state
/// presentation: the same watched darkening, progress line, and
/// watched/watching/last-watched badge rules. The only action difference is a
/// single delete button centered where download + comments normally live.
class CompletedDownloadEpisodeCard extends ConsumerStatefulWidget {
  const CompletedDownloadEpisodeCard({
    super.key,
    required this.item,
    required this.onPlay,
    required this.onDelete,
    this.deletePending,
    this.focusNode,
    this.selecting = false,
    this.selected = false,
  });

  final DownloadItem item;
  final VoidCallback onPlay;
  final VoidCallback onDelete;
  final ValueListenable<bool>? deletePending;
  final FocusNode? focusNode;
  final bool selecting;
  final bool selected;

  @override
  ConsumerState<CompletedDownloadEpisodeCard> createState() =>
      _CompletedDownloadEpisodeCardState();
}

class _CompletedDownloadEpisodeCardState
    extends ConsumerState<CompletedDownloadEpisodeCard> {
  static const _thumbnailWidth = 140.0;
  static const _localArtworkGrace = Duration(milliseconds: 60);

  late Future<File?> _artwork;
  Timer? _artworkGraceTimer;
  String? _episodePosterUrl;
  String? _thumbnailFallbackUrl;
  bool _mayShowPendingFallback = false;
  Widget? _presentation;
  ({
    String title,
    String numberLabel,
    String description,
    EpisodeWatchPresentation watch,
  })? _presentationInputs;

  void _forgetPresentation() {
    _presentation = null;
    _presentationInputs = null;
  }

  @override
  void initState() {
    super.initState();
    _loadArtwork();
  }

  @override
  void didUpdateWidget(covariant CompletedDownloadEpisodeCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A new parent configuration may contain new actions, selection, focus,
    // metadata or artwork. Never keep the old surface through that update.
    _forgetPresentation();
    if (oldWidget.item.id != widget.item.id ||
        oldWidget.item.logicalId != widget.item.logicalId ||
        oldWidget.item.artworkMetadataVerified !=
            widget.item.artworkMetadataVerified ||
        oldWidget.item.episode?.posterUrl != widget.item.episode?.posterUrl ||
        oldWidget.item.item.bannerUrl != widget.item.item.bannerUrl ||
        oldWidget.item.item.posterUrl != widget.item.item.posterUrl) {
      _loadArtwork();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _forgetPresentation();
  }

  @override
  void dispose() {
    _artworkGraceTimer?.cancel();
    _forgetPresentation();
    super.dispose();
  }

  void _loadArtwork() {
    _forgetPresentation();
    _artworkGraceTimer?.cancel();
    _artworkGraceTimer = null;
    _mayShowPendingFallback = false;
    final item = widget.item;
    final episodePosterUrl = _episodePosterUrl = AppImageFallbacks.optional(
      item.episode?.posterUrl,
    );
    _thumbnailFallbackUrl =
        episodePosterUrl ??
        AppImageFallbacks.episode(
          bannerUrl: item.item.bannerUrl,
          posterUrl: item.item.posterUrl,
        );
    final artwork = _artwork = ensureDownloadedEpisodeArtwork(
      taskId: item.id,
      logicalId: item.logicalId,
      episode: item.episode,
      item: item.item,
      allowMetadataBackfill: item.artworkMetadataVerified,
    );

    if (_thumbnailFallbackUrl == null) return;
    // Prefer the owned offline thumbnail without opening another image
    // stream. A miss releases the fallback immediately; slow storage only
    // holds it for the same grace period as the completed-group poster.
    _artworkGraceTimer = Timer(_localArtworkGrace, () {
      _artworkGraceTimer = null;
      if (mounted) {
        setState(() {
          _mayShowPendingFallback = true;
          _forgetPresentation();
        });
      }
    });
    void cancelGrace() {
      if (!identical(_artwork, artwork)) return;
      _artworkGraceTimer?.cancel();
      _artworkGraceTimer = null;
    }

    unawaited(
      artwork.then<void>(
        (_) => cancelGrace(),
        onError: (Object _, StackTrace _) {
          cancelGrace();
        },
      ),
    );
  }

  EpisodeWatchPresentation _watchPresentation(
    BuildContext context,
    HistoryItem? historyItem,
  ) {
    final episode = widget.item.episode;
    if (episode == null) return noEpisodeWatch;

    HistoryRepository? historyRepo;
    EpisodeWatchRepository? episodeWatchRepo;

    // DownloadsTab widget tests intentionally mount only the downloads
    // provider. Production always supplies these repositories at app scope;
    // keeping the reads guarded means the card can still render a neutral
    // state in isolated previews/tests instead of coupling them to app setup.
    try {
      historyRepo = ref.watch(historyRepositoryProvider);
    } catch (_) {}
    try {
      ref.watch(episodeWatchRevisionProvider);
    } catch (_) {}
    try {
      ref.watch(accountDataRevisionProvider);
    } catch (_) {}
    try {
      episodeWatchRepo = ref.watch(episodeWatchRepositoryProvider);
    } catch (_) {}

    if (historyRepo == null) return noEpisodeWatch;

    final history = episode.historyProgress(historyRepo, widget.item.item);
    final progress = history.progress;

    final explicitWatchState = episodeWatchRepo == null
        ? null
        : episodeExplicitStateFor(episodeWatchRepo, widget.item.item, episode);
    final isWatched =
        (episodeWatchRepo == null
            ? null
            : episodeIsWatchedFor(
                episodeWatchRepo,
                widget.item.item,
                episode,
              )) ??
        (history.duration > 0 && progress >= 0.90);
    return episode.watchPresentation(
      AppLocalizations.of(context)!,
      historyItem,
      progress,
      isWatched: isWatched,
      explicitWatchState: explicitWatchState,
    );
  }

  HistoryItem? _historyItemForSeries() {
    try {
      ref.watch(watchHistoryProvider);
      return ref
          .watch(historyRepositoryProvider)
          .getWatchHistoryItem(widget.item.item);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final episode = widget.item.episode;

    final episodeTitle = episode == null
        ? ''
        : episodeCreativeDisplayTitle(
            english: appUsesEnglish(context),
            title: episode.name,
            aniZipEnglishTitle: episode.aniZipEnglishTitle,
          );
    final episodeNumberLabel = episode == null
        ? catalogDisplayTitle(context, widget.item.item)
        : localizedEpisodeLabel(
            context,
            episode: episode.episode,
            isFinal: episode.isFinal,
            serverName: episode.serverName,
          ).primary;
    final description = episode?.description?.trim() ?? '';
    final watchState = _watchPresentation(context, _historyItemForSeries());
    // Keep every existing authoritative repository read. Local playback
    // progress can change before a history publication, so the projection
    // above must remain fresh even on unrelated root builds. Only retain the
    // actual visual configuration of an unchanged, ordinary saved episode.
    // Provider subtypes and episode-less legacy rows take the original path.
    final canRetain =
        widget.item.runtimeType == DownloadItem &&
        widget.item.item.runtimeType == MultimediaItem &&
        episode?.runtimeType == Episode;
    final inputs = (
      title: episodeTitle,
      numberLabel: episodeNumberLabel,
      description: description,
      watch: watchState,
    );
    if (canRetain &&
        _presentation != null &&
        _presentationInputs == inputs) {
      return _presentation!;
    }
    final normalCardColor = theme.colorScheme.surfaceContainerLow;
    final watchedCardColor = Color.alphaBlend(
      Colors.black.withValues(
        alpha: theme.brightness == Brightness.dark ? 0.30 : 0.14,
      ),
      normalCardColor,
    );
    final episodeNumberStyle = theme.textTheme.titleSmall?.copyWith(
      fontWeight: FontWeight.bold,
      color: watchState.isWatched
          ? theme.colorScheme.onSurface.withValues(alpha: 0.65)
          : theme.colorScheme.onSurface,
    );

    final surface = Directionality(
      textDirection: TextDirection.rtl,
      child: InkWell(
        focusNode: widget.focusNode,
        onTap: widget.selecting
            ? widget.onPlay
            : () => CardFlight.run(
                context,
                widget.onPlay,
                identity: widget.item.id,
              ),
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          decoration: BoxDecoration(
            color: widget.selected
                ? theme.colorScheme.primary.withValues(alpha: 0.24)
                : watchState.isWatched
                ? watchedCardColor
                : normalCardColor,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: widget.selected
                  ? theme.colorScheme.primary
                  : theme.dividerColor.withValues(
                      alpha: theme.brightness == Brightness.dark ? 0.1 : 0.5,
                    ),
              width: widget.selected ? 2 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          padding: const EdgeInsets.all(LayoutConstants.spacingSm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildThumbnail(
                    context,
                    watchState.progress,
                    watchState.statusBadge,
                    isWatched: watchState.isWatched,
                  ),
                  const SizedBox(width: LayoutConstants.spacingMd),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Wrap the identifier and filler badge within the
                        // space between the thumbnail and the delete target.
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (episodeNumberLabel.isNotEmpty)
                              Text(
                                episodeNumberLabel,
                                style: episodeNumberStyle,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                              ),
                            if (episode?.isFiller == true)
                              buildEpisodeFillerBadge(),
                          ],
                        ),
                        if (episodeTitle.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            episodeTitle,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w500,
                              color: theme.colorScheme.onSurfaceVariant
                                  .withValues(
                                    alpha: watchState.isWatched ? 0.55 : 0.72,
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
                  // Preserve the vertical rhythm of the two-action stock row,
                  // but give the independent delete action a full touch target.
                  SizedBox(
                    width: kMinInteractiveDimension,
                    height: 76,
                    child: Center(
                      child: widget.selecting
                          ? Icon(
                              widget.selected
                                  ? Icons.check_circle_rounded
                                  : Icons.radio_button_unchecked_rounded,
                              color: theme.colorScheme.primary,
                              size: 30,
                            )
                          : _deleteAction(context),
                    ),
                  ),
                ],
              ),
              if (description.isNotEmpty) ...[
                const SizedBox(height: LayoutConstants.spacingSm),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    description,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.8,
                      ),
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
    );
    final presentation = CardFlightSource(child: surface);
    if (canRetain) {
      _presentationInputs = inputs;
      _presentation = presentation;
    } else {
      _forgetPresentation();
    }
    return presentation;
  }

  Widget _deleteAction(BuildContext context) {
    final tooltip = appText(
      context,
      english: 'Delete episode',
      arabic: 'حذف الحلقة',
    );
    final color = Theme.of(context).colorScheme.error;
    Widget buildChip(bool busy) => EpisodeActionChip(
      size: kMinInteractiveDimension,
      tooltip: tooltip,
      icon: Icons.delete_outline_rounded,
      color: color,
      onPressed: widget.onDelete,
      enabled: !busy,
    );
    final pending = widget.deletePending;
    if (pending == null) return buildChip(false);
    return ValueListenableBuilder<bool>(
      valueListenable: pending,
      builder: (_, busy, _) => buildChip(busy),
    );
  }

  Widget _buildThumbnail(
    BuildContext context,
    double progress,
    String? statusBadge, {
    required bool isWatched,
  }) {
    final episodePosterUrl = _episodePosterUrl;
    final fallbackUrl = _thumbnailFallbackUrl;
    final placeholderColor = Theme.of(context)
        .colorScheme
        .surfaceContainerHighest;

    return Stack(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            width: _thumbnailWidth,
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: FutureBuilder<File?>(
                future: _artwork,
                builder: (context, snapshot) {
                  final local = snapshot.data;
                  if (local != null) {
                    return ArtworkDecode(
                      // Retain the saved original on disk, but size its
                      // in-memory decode to the fixed episode tile.
                      paintedWidth: _thumbnailWidth,
                      sizeHighQualityToDisplay: true,
                      builder: (context, decodeWidth) => Image(
                        image: downloadedArtworkImage(local, decodeWidth),
                        fit: BoxFit.cover,
                        width: double.infinity,
                        height: double.infinity,
                        filterQuality: FilterQuality.medium,
                        errorBuilder: (_, _, _) => _networkThumbnail(
                          fallbackUrl,
                          episodePosterUrl,
                          placeholderColor,
                        ),
                      ),
                    );
                  }
                  if (fallbackUrl != null &&
                      !_mayShowPendingFallback &&
                      snapshot.connectionState != ConnectionState.done) {
                    return ColoredBox(color: placeholderColor);
                  }
                  return _networkThumbnail(
                    fallbackUrl,
                    episodePosterUrl,
                    placeholderColor,
                  );
                },
              ),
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
        if (progress > 0) buildEpisodeWatchProgressOverlay(context, progress),
        if (statusBadge != null)
          buildEpisodeWatchBadgeOverlay(context, statusBadge),
      ],
    );
  }

  Widget _networkThumbnail(
    String? imageUrl,
    String? episodePosterUrl,
    Color placeholderColor,
  ) {
    if (imageUrl == null || imageUrl.isEmpty) {
      return const ThumbnailErrorPlaceholder();
    }
    return ArtworkDecode(
      paintedWidth: _thumbnailWidth,
      sizeHighQualityToDisplay: true,
      builder: (context, decodeWidth) => OctoImage(
        // An owned thumbnail is handled above. For the bounded public
        // fallback, decode the same default-cache file without a Dart
        // copy of its full encoded contents on supported native targets.
        image: !kIsWeb &&
                defaultTargetPlatform != TargetPlatform.windows &&
                decodeWidth != null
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
        errorBuilder: (_, _, _) => episodePosterUrl != null
            ? ColoredBox(color: placeholderColor)
            : const ThumbnailErrorPlaceholder(),
      ),
    );
  }
}
