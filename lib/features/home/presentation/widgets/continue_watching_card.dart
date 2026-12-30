import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:octo_image/octo_image.dart';
import 'package:animewitcher/features/details/presentation/playback_launcher.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/network/queued_poster_image_provider.dart';
import '../../../../core/utils/catalog_text_direction.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/utils/image_fallbacks.dart';
import 'package:animewitcher/core/utils/layout_constants.dart';

import '../../../../core/extensions/extension_manager.dart';
import '../../../../shared/widgets/card_flight.dart'
    show CardFlight, CardFlightSourceRegistry;
import '../../../../shared/widgets/cards_wrapper.dart';
import '../../../../shared/widgets/loading_dialog.dart';

import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/core/services/notification_service.dart';

import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:animewitcher/core/utils/catalog_title.dart';
import 'package:animewitcher/core/utils/catalog_episode_display.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/core/utils/episode_label.dart';

import 'continue_watching_preview.dart';
import 'resume_history_owner.dart';

class ContinueWatchingCard extends ConsumerStatefulWidget {
  final HistoryItem historyItem;
  final Future<void> Function(BuildContext, HistoryItem)? onResume;
  final Future<void> Function(BuildContext, HistoryItem)? onPreviewResume;
  final double width;
  final bool isLarge;
  final CardFlightSourceRegistry? flightSourceRegistry;
  final Object? flightSourceIdentity;

  const ContinueWatchingCard({
    super.key,
    required this.historyItem,
    this.onResume,
    this.onPreviewResume,
    this.flightSourceRegistry,
    this.flightSourceIdentity,
    this.width = 280,
    this.isLarge = false,
  });

  @override
  ConsumerState<ContinueWatchingCard> createState() =>
      _ContinueWatchingCardState();
}

class _ContinueWatchingCardState extends ConsumerState<ContinueWatchingCard> {
  final _hovered = ValueNotifier<bool>(false);
  int _openingCount = 0;
  bool _showingActions = false;
  ({double width, String? episode, String? backdrop, String poster})?
  _artworkInputs;
  Widget? _artwork;
  _ContinueWatchingScrimPainter? _scrimPainter;

  _ContinueWatchingScrimPainter _scrimFor(double fadeHeight) {
    final current = _scrimPainter;
    if (current != null && current.fadeHeight == fadeHeight) return current;
    return _scrimPainter = _ContinueWatchingScrimPainter(fadeHeight: fadeHeight);
  }


  EpisodeLabel? _labels;

  @override
  void didUpdateWidget(covariant ContinueWatchingCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final prior = oldWidget.historyItem;
    final history = widget.historyItem;
    // History publishes new values for progress without changing the label.
    // Invalidate only when one of the formatter's inputs has changed.
    if (prior.episode != history.episode ||
        prior.episodeTitle != history.episodeTitle ||
        prior.episodeServerName != history.episodeServerName ||
        prior.episodeServerNumber != history.episodeServerNumber) {
      _labels = null;
    }
  }

  @override
  void dispose() {
    _scrimPainter = null;
    _hovered.dispose();
    super.dispose();
  }

  void _setHovered(bool value) {
    if (mounted) _hovered.value = value;
  }

  EpisodeLabel _labelsFor(HistoryItem history) =>
      _labels ??= continueWatchingLabels(
        episode: history.episode,
        episodeTitle: history.episodeTitle,
        episodeServerName: history.episodeServerName,
        episodeServerNumber: history.episodeServerNumber,
      );

  Widget? _artworkFor(HistoryItem history, {required bool hasEpisodes}) {
    final inputs = (
      width: widget.width,
      episode: hasEpisodes ? history.episodePosterUrl : null,
      backdrop: history.item.bannerUrl,
      poster: history.item.posterUrl,
    );
    // Progress and mouse hover update card chrome, not the artwork or its
    // current fallback. Leave that element alone until its inputs change.
    if (_artworkInputs == inputs) return _artwork;

    final episode = AppImageFallbacks.optional(inputs.episode);
    final backdrop = AppImageFallbacks.optional(inputs.backdrop);
    final poster = AppImageFallbacks.poster(inputs.poster);
    final candidates = <String>{
      if (episode != null) episode,
      if (backdrop != null) backdrop,
      if (poster != null) poster,
    }.toList(growable: false);
    Widget buildCandidate(int index) {
      if (index >= candidates.length) return const SizedBox.shrink();
      return ArtworkDecode(
        paintedWidth: inputs.width,
        sizeHighQualityToDisplay: true,
        builder: (context, decodeWidth) => OctoImage(
          image: !kIsWeb &&
                  defaultTargetPlatform != TargetPlatform.windows &&
                  decodeWidth != null
              ? QueuedPosterImageProvider.defaultCacheDisk(candidates[index])
              : CachedNetworkImageProvider(candidates[index]),
          fit: BoxFit.cover,
          memCacheWidth: decodeWidth,
          filterQuality: FilterQuality.medium,
          placeholderBuilder: (_) => const SizedBox.shrink(),
          errorBuilder: (_, _, _) => buildCandidate(index + 1),
        ),
      );
    }

    _artworkInputs = inputs;
    return _artwork = candidates.isEmpty ? null : buildCandidate(0);
  }

  static String _normalizeMatchKey(String value) {
    return value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  }

  static MultimediaItem? _pickBestLiveMatch(
    Iterable<MultimediaItem> candidates,
    MultimediaItem target,
  ) {
    final normalizedTarget = _normalizeMatchKey(target.title);
    if (normalizedTarget.isEmpty) return null;

    final exactTitleMatches = candidates.where(
      (candidate) =>
          candidate.contentType == MultimediaContentType.livestream &&
          _normalizeMatchKey(candidate.title) == normalizedTarget,
    );

    if (target.posterUrl.isNotEmpty) {
      final posterMatch = exactTitleMatches.firstWhereOrNull(
        (candidate) => candidate.posterUrl == target.posterUrl,
      );
      if (posterMatch != null) return posterMatch;
    }

    return exactTitleMatches.firstOrNull;
  }

  Future<MultimediaItem?> _resolveFreshLiveItem(
    WidgetRef ref,
    MultimediaItem item,
  ) async {
    final providerId = item.provider;
    if (providerId == null || providerId.isEmpty) return null;

    final manager = ref.read(extensionManagerProvider.notifier);
    final provider = manager.getAllProviders().firstWhereOrNull(
      (p) => p.packageName == providerId || p.name == providerId,
    );
    if (provider == null) return null;

    try {
      final results = await provider.search(item.title);
      final match = _pickBestLiveMatch(results, item);
      if (match != null) {
        return match.copyWith(provider: provider.packageName);
      }
    } catch (_) {}

    try {
      final homeSections = await provider.getHome();
      final flattened = homeSections.values.expand((items) => items);
      final match = _pickBestLiveMatch(flattened, item);
      if (match != null) {
        return match.copyWith(provider: provider.packageName);
      }
    } catch (_) {}

    return null;
  }

  String _displayTitle(MultimediaItem item) {
    final name = catalogDisplayTitle(context, item).trim();
    if (name.isNotEmpty) return name;
    final alternate = item.artworkLookupTitle.trim();
    return alternate.isEmpty
        ? AppLocalizations.of(context)!.unknown
        : alternate;
  }

  static Object _resumeIdentity(HistoryItem history) => (
    history.item.provider,
    history.item.url,
    history.item.contentType,
    history.item.isDubbed,
    history.lastEpisodeUrl?.trim(),
    history.season,
    history.episode,
  );

  Future<void> _openActions(
    HistoryItem history, {
    bool touchLongPress = false,
  }) async {
    if (_showingActions || _openingCount != 0) return;
    _showingActions = true;
    final item = history.item;
    final identity = _resumeIdentity(history);
    final slot = widget.flightSourceIdentity;
    final hostRoute = ModalRoute.of(context);
    final owner = ResumeHistoryOwner(ref);
    bool ownsPreview() => mounted && owner.current &&
        widget.flightSourceIdentity == slot &&
        _resumeIdentity(widget.historyItem) == identity;
    try {
      final action = await CardFlight.run(
        context,
        () => showContinueWatchingPreview(
          context,
          history: history,
          title: _displayTitle(item),
          sourceIsCurrent: ownsPreview,
          openEpisode: (page) => _resume(
            page, history, forPreview: true, canContinue: ownsPreview,
          ),
          openDetails: (page) => item.openCatalogDetails(page),
          touchLongPress: touchLongPress,
        ),
        identity: slot,
      );
      if (action == null || !ownsPreview() || hostRoute?.isCurrent == false) {
        return;
      }
      // A regular dialog has already left the stack. Preserve the same
      // guarded launch if CardFlight is disabled or its origin was absent.
      await CardFlight.run(
        context,
        () => switch (action) {
          ContinueWatchingPreviewAction.episode => _resume(
            context, history, forPreview: true, canContinue: ownsPreview,
          ),
          ContinueWatchingPreviewAction.details => item.openCatalogDetails(context),
        },
        identity: slot,
      );
    } finally {
      owner.close();
      _showingActions = false;
    }
  }

  Future<void> _resume(
    BuildContext launchContext,
    HistoryItem history, {
    bool forPreview = false,
    bool Function()? canContinue,
  }) async {
    final item = history.item;
    final isLivestream = item.contentType == MultimediaContentType.livestream;
    final resume = forPreview ? widget.onPreviewResume : widget.onResume;
    if (!launchContext.mounted || canContinue?.call() == false ||
        (_showingActions && !forPreview) ||
        (_openingCount != 0 && (forPreview || resume == null || isLivestream))) {
      return;
    }
    final route = ModalRoute.of(launchContext);
    _openingCount++;
    try {
      if (isLivestream) {
        bool dialogDismissed = false;
        bool canceled = false;
        unawaited(
          LoadingDialog.show(
            launchContext,
            message: AppLocalizations.of(launchContext)!.refreshingLiveStream,
            onCancel: () {
              canceled = true;
              dialogDismissed = true;
            },
          ),
        );
        final refreshedItem = await _resolveFreshLiveItem(ref, item);
        if (!launchContext.mounted || canceled) return;
        if (!dialogDismissed) {
          Navigator.of(launchContext, rootNavigator: true).pop();
          dialogDismissed = true;
        }
        if (!launchContext.mounted || canceled || canContinue?.call() == false) {
          return;
        }
        final liveItem = refreshedItem ?? item;
        // The ordinary live tap deliberately consumes its queued bookmark.
        // Keep a preview's live source until return so its flight owns it.
        if (!forPreview) {
          unawaited(
            ref.read(continueWatchingProvider.notifier).removeForItem(item),
          );
        }
        await PlayerRoute(
          $extra: PlayerRouteExtra(item: liveItem, videoUrl: liveItem.url),
        ).push<void>(launchContext);
        return;
      }
      if (resume != null) {
        await resume(launchContext, history);
      } else {
        await ref.read(playbackLauncherProvider).playFromContinueWatching(
          launchContext, history, canContinue: canContinue,
        );
      }
    } catch (_) {
      if (launchContext.mounted && (route?.isCurrent ?? true) &&
          canContinue?.call() != false && mounted) {
        ref.read(notificationServiceProvider).showError(appText(
          launchContext,
          english: 'Unable to resume playback. Try again.',
          arabic: 'تعذّر استئناف المشاهدة. حاول مرة أخرى.',
        ));
      }
    } finally {
      _openingCount--;
    }
  }

  @override
  Widget build(BuildContext context) {
    final history = widget.historyItem;
    final item = history.item;

    final isLivestream = item.contentType == MultimediaContentType.livestream;
    final isSeries = item.contentType == MultimediaContentType.series;
    final isAnime = item.contentType == MultimediaContentType.anime;
    final hasEpisodes = isSeries || isAnime;
    final hasProgress =
        !isLivestream &&
        (history.progressPercentage != null || history.duration > 0);

    final artwork = _artworkFor(history, hasEpisodes: hasEpisodes);

    final title = _displayTitle(item);
    final direction = Directionality.of(context);
    // Stale episode fields on a migrated movie entry are not a film name.
    final labels = hasEpisodes ? _labelsFor(history) : null;
    final rawPrimary = labels?.primary ?? '';
    final primaryLabel = appUsesEnglish(context)
        ? englishCatalogEpisodeLabel(rawPrimary)
        : rawPrimary;
    final secondaryTitle = labels?.secondary ?? '';
    final hasPrimaryLabel = primaryLabel.trim().isNotEmpty;
    final hasSecondaryTitle =
        secondaryTitle.trim().isNotEmpty && secondaryTitle.trim() != title;
    final hasEpisodeLabel = hasPrimaryLabel || hasSecondaryTitle;
    final card = CardsWrapper(
      flightSourceRegistry: widget.flightSourceRegistry,
      flightSourceIdentity: widget.flightSourceIdentity,
      onTap: () => unawaited(_resume(context, history)),
      onLongPress: () => unawaited(_openActions(history)),
      onTouchLongPress: () => unawaited(_openActions(history, touchLongPress: true)),
      onSecondaryTap: () => unawaited(_openActions(history)),
      onKeyboardContextAction: () => unawaited(_openActions(history)),
      borderRadius: BorderRadius.circular(LayoutConstants.radiusLg),
      child: MouseRegion(
        onEnter: (_) => _setHovered(true),
        onExit: (_) => _setHovered(false),
        child: SizedBox(
          width: widget.width,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(LayoutConstants.radiusLg),
            child: Stack(
              children: [
                // Banner background
                Positioned.fill(
                  child: Container(
                    color: Theme.of(context).colorScheme.surfaceContainer,
                    child: artwork,
                  ),
                ),

                // Dark overlay (full card): 20% at rest, 40% on hover.
                Positioned.fill(
                  child: IgnorePointer(
                    // Only this paint transition follows pointer hover. The
                    // outer CardsWrapper still owns its scale and focus, but
                    // captions, progress, and action configuration need not
                    // rebuild when the pointer enters or leaves.
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _hovered,
                      builder: (_, hovered, _) => _HoverTint(
                        color: Colors.black.withValues(
                          alpha: hovered ? 0.40 : 0.20,
                        ),
                      ),
                    ),
                  ),
                ),

                // Size the scrim with the text so it stays readable at every
                // text scale, with a generous C1-smooth fade above the labels
                // to avoid a visible dividing line.
                // Keep the bottom 4dp clear for determinate progress.
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: CustomPaint(
                    painter: _scrimFor(widget.isLarge ? 84.0 : 68.0),
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        12,
                        widget.isLarge ? 84 : 68,
                        12,
                        hasSecondaryTitle ? 10 : 12,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isLivestream ||
                              (hasEpisodes && hasEpisodeLabel)) ...[
                            Text(
                              title,
                              textDirection: catalogTextDirection(
                                title,
                                fallback: direction,
                              ),
                              textAlign: TextAlign.start,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xD6FFFFFF),
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            SizedBox(height: hasSecondaryTitle ? 2 : 4),
                          ],
                          if (isLivestream)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFB91C1C),
                                borderRadius: BorderRadius.circular(
                                  LayoutConstants.radiusSm,
                                ),
                              ),
                              child: Text(
                                appText(
                                  context,
                                  english: 'LIVE',
                                  arabic: 'مباشر',
                                ),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                  letterSpacing: 0.5,
                                ),
                              ),
                            )
                          else if (hasEpisodeLabel) ...[
                            if (hasPrimaryLabel)
                              Text(
                                primaryLabel,
                                textDirection: catalogTextDirection(
                                  primaryLabel,
                                  fallback: direction,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            if (hasSecondaryTitle) ...[
                              if (hasPrimaryLabel) const SizedBox(height: 2),
                              Text(
                                secondaryTitle,
                                textDirection: catalogTextDirection(
                                  secondaryTitle,
                                  fallback: direction,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xD6FFFFFF),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ] else
                            Text(
                              title,
                              textDirection: catalogTextDirection(
                                title,
                                fallback: direction,
                              ),
                              textAlign: TextAlign.start,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                // Progress is only determinate when a duration or percentage
                // is available. A known zero still belongs in the semantics.
                if (hasProgress)
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: SizedBox(
                      height: 4,
                      child: LinearProgressIndicator(
                        value: history.progress,
                        semanticsLabel: appText(
                          context,
                          english: 'Watch progress',
                          arabic: 'نسبة المشاهدة',
                        ),
                        backgroundColor: Colors.transparent,
                        valueColor: const AlwaysStoppedAnimation<Color>(
                          Colors.white,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    return Semantics(button: true, child: card);
  }
}

// Touch-only cards never need a tint ticker. Initialize to the requested
// color on mount (including the first hover scale), then paint changes
// without rebuilding or laying out the card on each animation tick.
class _HoverTint extends StatefulWidget {
  const _HoverTint({required this.color});

  final Color color;

  @override
  State<_HoverTint> createState() => _HoverTintState();
}

class _HoverTintState extends State<_HoverTint>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  ValueNotifier<Color>? _current;
  late Color _begin;

  @override
  void didUpdateWidget(_HoverTint oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.color == widget.color) return;
    // Restart from the displayed color, including on a mid-fade reversal.
    _current ??= ValueNotifier(oldWidget.color);
    _begin = _current!.value;
    _controller ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    )..addListener(_tick);
    _controller!.forward(from: 0);
  }

  void _tick() {
    // Duplicate endpoint ticks need not repaint the artwork underneath.
    final t = Curves.easeInOut.transform(_controller!.value);
    _current!.value = Color.lerp(_begin, widget.color, t)!;
  }

  @override
  void dispose() {
    _controller?.dispose();
    _current?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: _TintPainter(widget.color, _current));
}

class _TintPainter extends CustomPainter {
  _TintPainter(this.target, this.current) : super(repaint: current);

  final Color target;
  final ValueNotifier<Color>? current;
  Color get color => current?.value ?? target;

  @override
  void paint(Canvas canvas, Size size) =>
      canvas.drawRect(Offset.zero & size, Paint()..color = color);

  @override
  bool shouldRepaint(_TintPainter oldDelegate) => oldDelegate.color != color;
}

class _ContinueWatchingScrimPainter extends CustomPainter {
  final double fadeHeight;

  _ContinueWatchingScrimPainter({required this.fadeHeight});

  Paint? _paint;
  Size? _shaderSize;

  static const double _textTopAlpha = 0.52;
  static const double _bottomAlpha = 0.86;
  static const double _easeOutPower = 1.5;
  static const int _fadeSteps = 8;
  static const int _bodySteps = 4;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final rect = Offset.zero & size;
    if (_shaderSize != size || _paint == null) {
      final height = size.height;
      final fade = fadeHeight.clamp(0.0, height);
      final body = height - fade;
      // Match the slope across the fade-to-text boundary so the transition into
      // the caption area never creates a hard line or Mach band.
      final bodySlope = body > 0
          ? (_bottomAlpha - _textTopAlpha) * _easeOutPower / body
          : 0.0;
      final endSlope = (bodySlope * fade).clamp(0.0, _textTopAlpha * 1.5);

      final colors = <Color>[];
      final stops = <double>[];

      if (fade > 0) {
        for (var i = 0; i <= _fadeSteps; i++) {
          final s = i / _fadeSteps;
          final s2 = s * s;
          final s3 = s2 * s;
          // Cubic Hermite: a(0) = 0, a'(0) = 0, a(1) = _textTopAlpha, a'(1) = endSlope.
          final alpha =
              ((3 * _textTopAlpha - endSlope) * s2 +
                      (endSlope - 2 * _textTopAlpha) * s3)
                  .clamp(0.0, 1.0);
          colors.add(Colors.black.withValues(alpha: alpha));
          stops.add((s * fade) / height);
        }
      }

      if (body > 0) {
        for (var i = fade > 0 ? 1 : 0; i <= _bodySteps; i++) {
          final u = i / _bodySteps;
          final alpha =
              _textTopAlpha +
              (_bottomAlpha - _textTopAlpha) *
                  (1 - math.pow(1 - u, _easeOutPower).toDouble());
          colors.add(Colors.black.withValues(alpha: alpha.clamp(0.0, 1.0)));
          stops.add((fade + u * body) / height);
        }
      }

      if (colors.length < 2) return;

      (_paint ??= Paint()).shader = ui.Gradient.linear(
        rect.topCenter,
        rect.bottomCenter,
        colors,
        stops,
      );
      _shaderSize = size;
    }
    canvas.drawRect(rect, _paint!);
  }

  @override
  bool shouldRepaint(covariant _ContinueWatchingScrimPainter oldDelegate) =>
      oldDelegate.fadeHeight != fadeHeight;
}
