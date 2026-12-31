import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:octo_image/octo_image.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/network/queued_poster_image_provider.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/utils/artwork_quality.dart';
import '../../../../core/utils/catalog_episode_display.dart';
import '../../../../core/utils/catalog_text_direction.dart';
import '../../../../core/utils/episode_label.dart';
import '../../../../core/utils/image_fallbacks.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/widgets/card_flight.dart';
import '../../../../shared/widgets/interface_effects_scope.dart';
import '../../../../shared/widgets/touch_long_press_feedback.dart';
import '../../../library/presentation/history_provider.dart';
import 'resume_history_owner.dart';

enum ContinueWatchingPreviewAction { episode, details }

final _previewStacks = <NavigatorState>{};

/// The same live-card handoff as catalogue previews. The returned action is
/// only for the ordinary, no-flight fallback (e.g. CardFlight is disabled).
Future<ContinueWatchingPreviewAction?> showContinueWatchingPreview(
  BuildContext context, {
  required HistoryItem history,
  required String title,
  required bool Function() sourceIsCurrent,
  required Future<void> Function(BuildContext) openEpisode,
  required Future<void> Function(BuildContext) openDetails,
  required bool touchLongPress,
}) async {
  if (!context.mounted || !sourceIsCurrent()) return null;
  if (ModalRoute.isCurrentOf(context) == false) return null;
  final host = Navigator.of(context, rootNavigator: true);
  if (!_previewStacks.add(host)) return null;
  try {
    final sourceY = CardFlight.previewSourceY(context);
    final route = CardFlight.previewRoute<ContinueWatchingPreviewAction>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: host.context),
      barrierColor: Colors.black.withValues(alpha: .43),
      builder: (_) => _ContinueWatchingPreview(
        history: history,
        title: title,
        sourceY: sourceY,
        sourceIsCurrent: sourceIsCurrent,
        openEpisode: openEpisode,
        openDetails: openDetails,
      ),
    );
    final result = host.push<ContinueWatchingPreviewAction>(route);
    if (touchLongPress) TouchLongPressFeedback.confirm(context);
    final action = await result;
    await route.completed;
    return action;
  } finally {
    _previewStacks.remove(host);
  }
}

class _ContinueWatchingPreview extends ConsumerStatefulWidget {
  const _ContinueWatchingPreview({
    required this.history,
    required this.title,
    required this.sourceY,
    required this.sourceIsCurrent,
    required this.openEpisode,
    required this.openDetails,
  });

  final HistoryItem history;
  final String title;
  final double? sourceY;
  final bool Function() sourceIsCurrent;
  final Future<void> Function(BuildContext) openEpisode;
  final Future<void> Function(BuildContext) openDetails;

  @override
  ConsumerState<_ContinueWatchingPreview> createState() =>
      _ContinueWatchingPreviewState();
}

class _ContinueWatchingPreviewState
    extends ConsumerState<_ContinueWatchingPreview> {
  late final ResumeHistoryOwner _owner;
  late final Set<LogicalKeyboardKey> _openingKeys;
  bool _busy = false;
  bool _removing = false;
  bool _removed = false;
  bool _removalFaceGone = false;

  @override
  void initState() {
    super.initState();
    _owner = ResumeHistoryOwner(ref);
    // Select-repeat can open the panel before the remote is released. Do
    // not let the same hold activate a newly focused action.
    _openingKeys = HardwareKeyboard.instance.logicalKeysPressed.intersection({
      LogicalKeyboardKey.select,
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.space,
    });
  }

  @override
  void dispose() {
    _owner.close();
    super.dispose();
  }

  bool get _sourceIsCurrent => _owner.current && widget.sourceIsCurrent();
  bool get _canClose => mounted && ModalRoute.isCurrentOf(context) != false;

  void _close() {
    if (_canClose) Navigator.of(context).pop();
  }

  void _dismiss() {
    if (!_removing) _close();
  }

  void _open(ContinueWatchingPreviewAction action) {
    if (!_canClose || _busy) return;
    if (!_sourceIsCurrent) {
      _close();
      return;
    }
    final launch = action == ContinueWatchingPreviewAction.episode
        ? widget.openEpisode
        : widget.openDetails;
    final route = ModalRoute.of(context);
    if (CardFlight.openFromPreview(context, () async {
      setState(() => _busy = true);
      try {
        await launch(context);
      } catch (_) {
        if (mounted && _owner.current && (route?.isCurrent ?? true)) {
          ref.read(notificationServiceProvider).showError(
            appText(context,
              english: 'Could not open this item. Try again.',
              arabic: 'تعذّر فتح العنصر. حاول مجددًا.',
            ),
          );
        }
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    })) {
      return;
    }
    Navigator.of(context).pop(action);
  }

  Future<void> _remove() async {
    if (!_canClose || _busy) return;
    if (!_sourceIsCurrent) {
      _close();
      return;
    }
    final l10n = AppLocalizations.of(context)!;
    final queue = l10n.continueWatching;
    final title = widget.title;
    final notifications = ref.read(notificationServiceProvider);
    final notifier = ref.read(continueWatchingProvider.notifier);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : _removeDuration;
    setState(() {
      _busy = true;
      _removing = true;
    });
    try {
      // Same queue-only deletion as the old menu. Animate the enlarged
      // card away only after that existing action succeeds.
      await notifier.removeForItem(widget.history.item);
      if (!_canClose || !_owner.current) {
        _close();
        return;
      }
      setState(() => _removed = true);
      if (duration != Duration.zero) await Future<void>.delayed(duration);
      if (!_canClose) return;
      // The removal animation already erased the card. Unmount its flight
      // target before closing, so the preview route cannot repaint a deleted
      // face on its reverse flight. Keep the barrier/blur for its usual fade.
      setState(() => _removalFaceGone = true);
      await WidgetsBinding.instance.endOfFrame;
      if (!_canClose) return;
      if (_owner.current) {
        notifications.showSuccess(appText(context,
          english: 'Removed $title from $queue',
          arabic: 'تم حذف $title من $queue',
        ));
      }
      _close();
    } catch (_) {
      if (!_canClose) return;
      if (_owner.current) {
        notifications.showError(appText(context,
          english: 'Could not remove from $queue. Try again.',
          arabic: 'تعذّر الحذف من $queue. حاول مجددًا.',
        ));
      }
      // No successful persistence: return to the still-existing card.
      // This also releases the pending-removal navigation lock for retry.
      _close();
    }
  }

  static const _removeDuration = Duration(milliseconds: 220);
  static const _actionGap = 10.0;

  Widget _actionMenu(
    BuildContext context,
    _ResumeMenuLayout layout,
    List<String> labels,
    String queue,
  ) => CardFlightPreviewReveal(
    child: Stack(
      children: [
        // The narrow menu leaves part of the preview column empty. Treat
        // that space just like the surrounding dismissible backdrop.
        Positioned.fill(
          child: GestureDetector(
            onTap: _dismiss,
            excludeFromSemantics: true,
            behavior: HitTestBehavior.opaque,
          ),
        ),
        Align(
          alignment: AlignmentDirectional.topStart,
          child: SizedBox(
            key: const ValueKey('continue-preview-actions'),
            width: layout.width,
            child: Material(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(20),
              elevation: 5,
              clipBehavior: Clip.antiAlias,
              surfaceTintColor: Colors.transparent,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ActionRow(
                    icon: Icons.play_arrow_rounded,
                    label: labels[0],
                    height: layout.rowHeights[0],
                    onTap: () => _open(ContinueWatchingPreviewAction.episode),
                  ),
                  const Divider(height: 1),
                  _ActionRow(
                    icon: Icons.info_outline_rounded,
                    label: labels[1],
                    height: layout.rowHeights[1],
                    onTap: () => _open(ContinueWatchingPreviewAction.details),
                  ),
                  const Divider(height: 1),
                  _ActionRow(
                    icon: Icons.delete_outline_rounded,
                    label: labels[2],
                    semanticsLabel: appText(
                      context,
                      english: 'Remove ${widget.title} from $queue',
                      arabic: 'حذف ${widget.title} من $queue',
                    ),
                    height: layout.rowHeights[2],
                    destructive: true,
                    onTap: () => unawaited(_remove()),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final blur = InterfaceEffectsScope.blurEnabledOf(context);
    final l10n = AppLocalizations.of(context)!;
    final queue = l10n.continueWatching;
    final isLive = widget.history.item.contentType ==
        MultimediaContentType.livestream;
    final isMovie = widget.history.item.contentType ==
        MultimediaContentType.movie;
    final motion = !MediaQuery.disableAnimationsOf(context);
    final labels = [
      isLive
          ? appText(context, english: 'Open stream', arabic: 'فتح البث')
          : isMovie
              ? appText(context, english: 'Open movie', arabic: 'فتح الفيلم')
              : appText(context, english: 'Open episode', arabic: 'فتح الحلقة'),
      l10n.viewDetails,
      appText(context, english: 'Remove from $queue', arabic: 'حذف من $queue'),
    ];
    final panel = Stack(
      fit: StackFit.expand,
      children: [
        if (blur)
          Positioned.fill(
            child: IgnorePointer(
              child: ClipRect(
                child: AnimatedBuilder(
                  animation: ModalRoute.of(context)?.animation ??
                      kAlwaysCompleteAnimation,
                  builder: (context, child) {
                    final sigma = 2.5 * (ModalRoute.of(context)
                        ?.animation?.value ?? 1.0).clamp(0.0, 1.0);
                    return BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                      child: child!,
                    );
                  },
                  child: const ColoredBox(color: Colors.transparent),
                ),
              ),
            ),
          ),
        if (!_removalFaceGone) SafeArea(
          child: LayoutBuilder(
            builder: (context, bounds) {
              final wide = bounds.maxWidth >= 720;
              final margin = wide ? 28.0 : 18.0;
              final width = math.min(wide ? 560.0 : 440.0,
                  math.max(1.0, bounds.maxWidth - margin * 2));
              final edge = math.min(18.0, bounds.maxHeight * .06);
              final usable = math.max(0.0, bounds.maxHeight - edge * 2);
              final menu = _measureResumeMenu(context, labels, width);
              final actions = menu.rowHeights.fold<double>(
                _actionGap + 2,
                (total, height) => total + height,
              );
              final artHeight = math.min(width * 9 / 16,
                math.max(100.0, usable - actions - math.min(36.0, usable * .05)));
              final panelHeight = artHeight + actions;
              final position = (((widget.sourceY ?? .5) - .14) / .56)
                  .clamp(0.0, 1.0);
              final top = edge + position *
                  math.max(0.0, math.min(usable * .45, usable - panelHeight));
              return Padding(
                padding: EdgeInsets.fromLTRB(margin, top, margin, edge),
                child: Align(
                  alignment: Alignment.topCenter,
                  child: SingleChildScrollView(
                    physics: panelHeight > usable
                        ? const ClampingScrollPhysics()
                        : const NeverScrollableScrollPhysics(),
                    child: Focus(
                      canRequestFocus: false,
                      skipTraversal: true,
                      onKeyEvent: (_, event) {
                        if (!_openingKeys.contains(event.logicalKey)) {
                          return KeyEventResult.ignored;
                        }
                        if (event is KeyUpEvent || event is KeyDownEvent) {
                          _openingKeys.remove(event.logicalKey);
                        }
                        return event is KeyDownEvent
                            ? KeyEventResult.ignored
                            : KeyEventResult.handled;
                      },
                      child: FocusTraversalGroup(
                        child: IgnorePointer(
                          ignoring: _busy,
                          child: AnimatedScale(
                            key: const ValueKey('continue-preview-removal'),
                            scale: _removed ? .90 : 1,
                            duration: motion ? _removeDuration : Duration.zero,
                            curve: Curves.easeInOutCubic,
                            child: AnimatedOpacity(
                              opacity: _removed ? 0 : 1,
                              duration: motion ? _removeDuration : Duration.zero,
                              curve: Curves.easeInOutCubic,
                              child: SizedBox(
                                width: width,
                                key: const ValueKey('continue-watching-preview'),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    CardFlightPreviewTarget(
                                      child: _EpisodePreviewFace(
                                        history: widget.history,
                                        title: widget.title,
                                        width: width,
                                        height: artHeight,
                                      ),
                                    ),
                                    GestureDetector(
                                      onTap: _dismiss,
                                      excludeFromSemantics: true,
                                      behavior: HitTestBehavior.opaque,
                                      child: const SizedBox(height: _actionGap),
                                    ),
                                    _actionMenu(context, menu, labels, queue),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
    // Pointer, keyboard and system Back must all wait for the queue-only
    // persistence result. Other navigation (such as leaving the app) still
    // retires the route through its owner guard.
    return PopScope<ContinueWatchingPreviewAction>(
      canPop: !_removing,
      child: panel,
    );
  }
}

typedef _ResumeMenuLayout = ({double width, List<double> rowHeights});

// Keep the full artwork width independent of this directionally-aligned menu.
// Measure using the same real fonts, locale, accessibility scaler and chrome
// as the action rows. Only a genuinely constrained viewport wraps labels.
_ResumeMenuLayout _measureResumeMenu(
  BuildContext context,
  List<String> labels,
  double available,
) {
  var style = DefaultTextStyle.of(context).style.merge(
    _ActionRow.labelStyle(context),
  );
  if (MediaQuery.boldTextOf(context)) {
    style = style.merge(const TextStyle(fontWeight: FontWeight.bold));
  }
  final painters = [
    for (final label in labels)
      TextPainter(
        text: TextSpan(text: label, style: style),
        textDirection: Directionality.of(context),
        locale: Localizations.maybeLocaleOf(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(),
  ];
  try {
    final longest = painters.fold<double>(
      0,
      (width, painter) => math.max(width, painter.width),
    );
    // Four spare logical pixels prevent a fractional glyph/paint width
    // rounding difference from wrapping an otherwise single-line label.
    final width = math.min(
      available,
      longest.ceilToDouble() + _ActionRow.chromeWidth + 4,
    );
    final textWidth = math.max(1.0, width - _ActionRow.chromeWidth);
    return (
      width: width,
      rowHeights: [
        for (final painter in painters)
          math.max(
            50.0,
            (painter..layout(maxWidth: textWidth)).height.ceilToDouble() + 22,
          ),
      ],
    );
  } finally {
    for (final painter in painters) {
      painter.dispose();
    }
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({required this.icon, required this.label, required this.height,
    required this.onTap, this.semanticsLabel, this.destructive = false});

  final IconData icon;
  final String label;
  final String? semanticsLabel;
  final double height;
  final VoidCallback onTap;
  final bool destructive;

  static const _horizontalPadding = 14.0;
  static const _iconSize = 22.0;
  static const _iconGap = 11.0;
  static const chromeWidth = 2 * _horizontalPadding + _iconSize + _iconGap;

  static TextStyle labelStyle(BuildContext context) =>
      (Theme.of(context).textTheme.labelLarge ?? const TextStyle()).copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w600,
      );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = destructive ? colors.error : colors.onSurface;
    return MergeSemantics(
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: height,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: _horizontalPadding),
            child: Row(
              children: [
                Icon(icon, size: _iconSize,
                    color: destructive ? colors.error : colors.primary),
                const SizedBox(width: _iconGap),
                Expanded(
                  child: Text(
                    label,
                    semanticsLabel: semanticsLabel,
                    softWrap: true,
                    style: labelStyle(context).copyWith(color: color),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EpisodePreviewFace extends StatelessWidget {
  const _EpisodePreviewFace({
    required this.history,
    required this.title,
    required this.width,
    required this.height,
  });

  final HistoryItem history;
  final String title;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final item = history.item;
    final direction = Directionality.of(context);
    final isLive = item.contentType == MultimediaContentType.livestream;
    final episodic = item.contentType == MultimediaContentType.anime ||
        item.contentType == MultimediaContentType.series;
    final labels = episodic ? continueWatchingLabels(
      episode: history.episode,
      episodeTitle: history.episodeTitle,
      episodeServerName: history.episodeServerName,
      episodeServerNumber: history.episodeServerNumber,
    ) : null;
    final primary = labels?.primary ?? '';
    final episode = isLive ? appText(context, english: 'LIVE', arabic: 'مباشر')
        : appUsesEnglish(context) ? englishCatalogEpisodeLabel(primary) : primary;
    final subtitle = labels?.secondary.trim() ?? '';
    final still = episodic
        ? AppImageFallbacks.optional(history.episodePosterUrl)
        : null;
    final artwork = <String>{
      if (still != null) still,
      if (AppImageFallbacks.optional(item.bannerUrl) case final image?) image,
      if (AppImageFallbacks.poster(item.posterUrl) case final image?) image,
    }.toList(growable: false);
    Widget image(int i, int? decodeWidth) => i >= artwork.length
        ? const SizedBox.shrink()
        : OctoImage(
            // The preview gets its own display-sized decode. Reuse the
            // existing default-cache native loader rather than copying the
            // entire encoded artwork into Dart again at this larger size.
            image: !kIsWeb &&
                    defaultTargetPlatform != TargetPlatform.windows &&
                    decodeWidth != null
                ? QueuedPosterImageProvider.defaultCacheDisk(artwork[i])
                : CachedNetworkImageProvider(artwork[i]),
            fit: BoxFit.cover,
            memCacheWidth: decodeWidth,
            filterQuality: FilterQuality.medium,
            placeholderBuilder: (_) => const SizedBox.shrink(),
            errorBuilder: (_, _, _) => image(i + 1, decodeWidth),
          );
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      elevation: 8,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(24),
      child: SizedBox(
        key: const ValueKey('continue-preview-episode-art'),
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (artwork.isNotEmpty)
              ArtworkDecode(
                paintedWidth: width,
                sizeHighQualityToDisplay: true,
                builder: (_, decodeWidth) => image(0, decodeWidth),
              ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x35000000), Color(0x10000000),
                    Color(0xe8000000)],
                  stops: [0, .35, 1],
                ),
              ),
            ),
            PositionedDirectional(
              bottom: 14, start: 16, end: 16,
              child: CardFlightPreviewReveal(
                start: .76, verticalShift: 0,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Semantics(header: true, child: Text(title,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      textDirection: catalogTextDirection(title, fallback: direction),
                      textAlign: TextAlign.start,
                      style: const TextStyle(color: Colors.white, fontSize: 17,
                        fontWeight: FontWeight.w800),
                    )),
                    if (episode.trim().isNotEmpty ||
                        (subtitle.isNotEmpty && subtitle != title))
                      Text([
                        if (episode.trim().isNotEmpty) episode,
                        if (subtitle.isNotEmpty && subtitle != title) subtitle,
                      ].join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Color(0xdfffffff),
                          fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                  ],
                ),
              ),
            ),
            if (!isLive &&
                (history.progressPercentage != null || history.duration > 0))
              Positioned(bottom: 0, left: 0, right: 0,
                child: LinearProgressIndicator(minHeight: 4,
                  value: history.progress,
                  semanticsLabel: appText(context,
                    english: 'Watch progress', arabic: 'نسبة المشاهدة'),
                  backgroundColor: Colors.white24,
                  valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
