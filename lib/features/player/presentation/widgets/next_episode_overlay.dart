import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';

import '../../../../core/utils/media_display_labels.dart';
import '../../../../core/utils/localized_text.dart';

import 'package:intl/intl.dart' show Bidi;

import 'package:flutter/services.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/shared/widgets/thumbnail_error_placeholder.dart';

import 'hotstar_player_style.dart';
import 'player_key_activation.dart';
import 'player_prompt_placement.dart';

class NextEpisodeOverlay extends StatefulWidget {
  final String nextEpisodeTitle;
  final String? nextEpisodeAniZipEnglishTitle;
  final String? animeTitle;
  final String? nextEpisodePosterUrl;
  final double? nextEpisodeRating;
  final int? nextEpisodeNumber;
  final int? nextEpisodeSeason;

  /// Episode runtime in seconds.
  final int? nextEpisodeRuntime;

  /// Short synopsis / description of the next episode.
  final String? nextEpisodeDescription;

  final bool nextEpisodeIsFinal;
  final String? nextEpisodeServerName;

  /// The provider marked the next episode as filler.
  final bool nextEpisodeIsFiller;

  /// Label of the next episode that carries story, when there is one to jump
  /// to. Null hides the jump entirely — there is no point offering it when
  /// everything after this is filler as well.
  final String? skipFillerLabel;

  final FutureOr<void> Function() onPlayNext;

  /// Continue at the next episode that is not filler.
  final FutureOr<void> Function()? onSkipFiller;
  final VoidCallback onDismiss;
  final bool isTv;
  final FocusNode? focusNode;
  final bool isPlaying;

  const NextEpisodeOverlay({
    super.key,
    required this.nextEpisodeTitle,
    this.nextEpisodeAniZipEnglishTitle,
    this.animeTitle,
    this.nextEpisodePosterUrl,
    this.nextEpisodeRating,
    this.nextEpisodeNumber,
    this.nextEpisodeSeason,
    this.nextEpisodeRuntime,
    this.nextEpisodeDescription,
    this.nextEpisodeIsFinal = false,
    this.nextEpisodeServerName,
    this.nextEpisodeIsFiller = false,
    this.skipFillerLabel,
    required this.onPlayNext,
    this.onSkipFiller,
    required this.onDismiss,
    this.isTv = false,
    this.focusNode,
    this.isPlaying = true,
  });

  @override
  State<NextEpisodeOverlay> createState() => _NextEpisodeOverlayState();
}

// The thumbnail sits in an unbounded scroll view. Pass it the available
// size without rebuilding the whole decision when the player frame changes.
class _NextPosterSize extends InheritedWidget {
  const _NextPosterSize(this.size, {required super.child});
  final Size size;
  @override
  bool updateShouldNotify(_NextPosterSize oldWidget) => size != oldWidget.size;
}

class _NextEpisodeOverlayState extends State<NextEpisodeOverlay>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  // Use monotonic elapsed time in production, and honor the fake clock
  // supplied by the Flutter test zone so timeout/pause behavior is testable.
  final Stopwatch _countdownClock = identical(clock, const Clock())
      ? Stopwatch()
      : clock.stopwatch();
  late final AnimationController _entranceController;
  late final Animation<Offset> _slideAnimation;
  late final Animation<double> _fadeAnimation;
  late final FocusNode _cancelFocusNode;
  ScrollController? _compactCardScroll;
  Timer? _timer;
  bool _dismissed = false;
  bool _actionPending = false;
  bool _manualChoice = false;
  bool _entranceStarted = false;
  bool _reduceMotion = false;
  bool _accessibleNavigation = false;
  int _heldPointers = 0;
  bool _isCurrent = false;
  bool _isForeground = true;
  ({String? poster, int? runtime, double width, Widget child})? _thumbnail;
  static const _countdownDuration = Duration(seconds: 15);

  @override
  void initState() {
    super.initState();
    _cancelFocusNode = FocusNode(debugLabel: 'next_ep_cancel');

    _entranceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    );
    _entranceController.addStatusListener((status) {
      if (status == AnimationStatus.dismissed && _dismissed) {
        widget.onDismiss();
      }
    });

    _slideAnimation =
        Tween<Offset>(begin: const Offset(0.12, 0.0), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _entranceController,
            curve: Curves.easeOutCubic,
          ),
        );

    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _entranceController,
        curve: const Cubic(0.0, 0.0, 0.3, 1.0),
      ),
    );

    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    final phase = binding.lifecycleState;
    _isForeground = phase == null || phase == AppLifecycleState.resumed;
    _cancelFocusNode.addListener(_syncCountdown);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isCurrent = ModalRoute.isCurrentOf(context) ?? true;
    _accessibleNavigation = MediaQuery.accessibleNavigationOf(context);
    _syncCountdown();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_dismissed) return;
    if (_reduceMotion) {
      _entranceController.value = 1;
    } else if (!_entranceStarted) {
      _entranceController.forward();
    }
    _entranceStarted = true;
  }

  bool get _interactionBlocked => _dismissed || _actionPending;

  // The 15 seconds count only when the prompt is actionable. A temporary
  // blocker neither consumes time nor awards a fresh interval. Re-evaluate
  // all owners together so releasing one does not bypass another. Wait
  // for an explicit choice while a screen reader is navigating the prompt.
  void _syncCountdown() {
    if (_interactionBlocked ||
        _manualChoice ||
        _accessibleNavigation ||
        !widget.isPlaying ||
        !_isForeground ||
        !_isCurrent ||
        _heldPointers > 0 ||
        _cancelFocusNode.hasFocus) {
      _countdownClock.stop();
      _timer?.cancel();
      _timer = null;
      return;
    }
    if (_timer != null) return;
    _countdownClock.start();
    _timer = Timer(
      _countdownDuration - _countdownClock.elapsed,
      _handleTimeout,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _isForeground = state == AppLifecycleState.resumed;
    _syncCountdown();
  }

  void _endTouch(PointerEvent event) {
    if (_heldPointers > 0 && --_heldPointers == 0) _syncCountdown();
  }

  @override
  void didUpdateWidget(NextEpisodeOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying != oldWidget.isPlaying) _syncCountdown();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _entranceController.dispose();
    _cancelFocusNode.dispose();
    _compactCardScroll?.dispose();
    super.dispose();
  }

  void _handlePressed() => unawaited(_choose(widget.onPlayNext));

  void _handleTimeout() => _handlePressed();

  void _handleStory() {
    final callback = widget.onSkipFiller;
    if (callback != null) unawaited(_choose(callback));
  }

  Future<void> _choose(FutureOr<void> Function() callback) async {
    if (_interactionBlocked) return;
    final currentFocus = FocusManager.instance.primaryFocus;
    final choiceFocus =
        currentFocus?.context
                ?.findAncestorStateOfType<_NextEpisodeOverlayState>() ==
            this
        ? currentFocus
        : null;
    _manualChoice = true;
    _timer?.cancel();
    _countdownClock.stop();
    setState(() => _actionPending = true);
    try {
      await callback();
    } finally {
      // Canceling the source picker leaves the prompt usable, but does not
      // start a countdown that could surprise the viewer a second time.
      if (mounted) {
        setState(() => _actionPending = false);
        if (choiceFocus != null) _restoreChoiceFocus(choiceFocus);
      }
    }
  }

  void _restoreChoiceFocus(FocusNode choiceFocus) {
    final focusAtReturn = FocusManager.instance.primaryFocus;
    final scope = choiceFocus.enclosingScope;
    if (scope == null) return;
    final alreadyInPromptScope = focusAtReturn?.nearestScope == scope;
    // The chooser can hide this card; the original action is focusable only
    // after the player reveals it again. Never pull focus into a stale route.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_isCurrent || _interactionBlocked) return;
      if (choiceFocus.context?.mounted != true ||
          choiceFocus.enclosingScope != scope ||
          !choiceFocus.canRequestFocus) {
        return;
      }
      if (alreadyInPromptScope &&
          FocusManager.instance.primaryFocus != focusAtReturn) {
        return;
      }
      choiceFocus.requestFocus();
    });
  }

  void _handleDismiss() {
    if (_interactionBlocked) return;
    setState(() => _dismissed = true);
    _timer?.cancel();
    _countdownClock.stop();
    if (_reduceMotion) {
      _entranceController.value = 0;
    } else {
      _entranceController.reverse();
    }
  }

  TextDirection _paragraphDirection(String text) =>
      Bidi.startsWithRtl(text) ? TextDirection.rtl : TextDirection.ltr;

  Widget _durationLabel(int seconds, TextStyle style) =>
      _NextEpisodeRuntimeLabel(seconds: seconds, style: style);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final size = MediaQuery.sizeOf(context);
    final isCompact = size.shortestSide < 600;
    final cardWidth = isCompact ? 280.0 : (widget.isTv ? 440.0 : 360.0);

    // Reuse the two layouts only within this build. Metadata, locale,
    // focus actions and pending state still update with the prompt.
    late final illustrated = _buildCard(isCompact, l10n, showPoster: true);
    late final summary = _buildCard(isCompact, l10n, showPoster: false);

    return PlayerPromptPlacement(
      isTv: widget.isTv,
      alignment: widget.isTv
          ? PromptVerticalAlignment.center
          : PromptVerticalAlignment.bottom,
      child: FadeTransition(
        opacity: _fadeAnimation,
        child: SlideTransition(
          position: _slideAnimation,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = math.min(cardWidth, constraints.maxWidth);
              final textScaler = MediaQuery.textScalerOf(context);
              final showPoster =
                  !isCompact ||
                  constraints.maxHeight >= 244 ||
                  textScaler.scale(16) <= 21;
              final posterHeight = isCompact
                  ? math.min(width * 9 / 16, constraints.maxHeight * 0.4)
                  : width * 9 / 16;
              return Listener(
                onPointerDown: (_) {
                  if (++_heldPointers == 1) _syncCountdown();
                },
                onPointerUp: _endTouch,
                onPointerCancel: _endTouch,
                child: SizedBox(
                  width: width,
                  child: _NextPosterSize(
                    Size(width, posterHeight),
                    child: showPoster ? illustrated : summary,
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildCard(
    bool isCompact,
    AppLocalizations l10n, {
    required bool showPoster,
  }) {
    final cardContent = ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Stack(
        children: [
          Positioned.fill(
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: 6, sigmaY: 6),
              child: const ColoredBox(color: Color(0xbf000000)),
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showPoster)
                Builder(
                  builder: (context) {
                    final size = context
                        .dependOnInheritedWidgetOfExactType<_NextPosterSize>()!
                        .size;
                    return SizedBox(
                      height: size.height,
                      child: _thumbnailForWidth(size.width),
                    );
                  },
                ),
              _buildInfo(isCompact, showRuntime: !showPoster),
            ],
          ),
        ],
      ),
    );

    final card = isCompact
        ? Semantics(
            container: true,
            explicitChildNodes: true,
            label: l10n.playNow,
            button: true,
            enabled: !_interactionBlocked,
            onTap: _interactionBlocked ? null : _handlePressed,
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                excludeFromSemantics: true,
                onTap: _interactionBlocked ? null : _handlePressed,
                child: cardContent,
              ),
            ),
          )
        : cardContent;
    final scroll = !showPoster
        ? _compactCardScroll ??= ScrollController()
        : null;
    final scrollView = SingleChildScrollView(
      primary: false,
      controller: scroll,
      child: card,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isCompact) _buildCompactClose(48),
        Flexible(
          child: scroll == null
              ? scrollView
              : MediaQuery.removePadding(
                  context: context,
                  // Placement already applied the display insets.
                  // A local scrollbar must size to the card itself.
                  removeLeft: true,
                  removeTop: true,
                  removeRight: true,
                  removeBottom: true,
                  child: Scrollbar(
                    controller: scroll,
                    thumbVisibility: true,
                    child: scrollView,
                  ),
                ),
        ),
        if (!isCompact) _buildButtons(isCompact, l10n),
      ],
    );
  }

  Widget _buildCompactClose(double targetSize) {
    final label = MaterialLocalizations.of(context).closeButtonTooltip;
    final dismiss = _interactionBlocked ? null : _handleDismiss;
    return Center(
      child: Semantics(
        label: label,
        button: true,
        enabled: dismiss != null,
        onTap: dismiss,
        child: ExcludeSemantics(
          child: Material(
            type: MaterialType.transparency,
            child: IconButton(
              focusNode: _cancelFocusNode,
              tooltip: label,
              onPressed: dismiss,
              style: IconButton.styleFrom(
                minimumSize: Size.square(targetSize),
                padding: EdgeInsets.zero,
              ),
              icon: Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: const Color(0x99000000),
                  shape: BoxShape.circle,
                  border: Border.all(color: const Color(0x40FFFFFF)),
                ),
                child: const Icon(Icons.close, color: Colors.white, size: 18),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _thumbnailForWidth(double width) {
    final poster = widget.nextEpisodePosterUrl;
    final runtime = widget.nextEpisodeRuntime;
    final previous = _thumbnail;
    // Height changes during fullscreen motion. The parent sizes the
    // image; only width controls its decode request.
    if (previous != null &&
        previous.poster == poster &&
        previous.runtime == runtime &&
        previous.width == width) {
      return previous.child;
    }
    final child = _buildThumbnail(width, poster, runtime);
    _thumbnail = (poster: poster, runtime: runtime, width: width, child: child);
    return child;
  }

  Widget _buildThumbnail(double cardWidth, String? poster, int? runtime) {
    final imageUrl = poster?.isNotEmpty == true ? poster : null;

    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (imageUrl != null)
            ArtworkDecode(
              paintedWidth: cardWidth,
              sizeHighQualityToDisplay: true,
              builder: (BuildContext context, int? decodeWidth) =>
                  CachedNetworkImage(
                    imageUrl: imageUrl,
                    fit: BoxFit.cover,
                    memCacheWidth: decodeWidth,
                    filterQuality: FilterQuality.medium,
                    errorWidget: (context, url, error) =>
                        const ThumbnailErrorPlaceholder(),
                    placeholder: (context, url) => Container(
                      color: Colors.white.withValues(alpha: 0.05),
                      child: const Center(
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    ),
                  ),
            )
          else
            const ThumbnailErrorPlaceholder(),

          // Gradient fade overlay on the top of the thumbnail container
          FractionallySizedBox(
            alignment: Alignment.topCenter,
            heightFactor: 0.35,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.45),
                      Colors.black.withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),
          ),

          if (runtime != null && runtime >= 60)
            Positioned(
              top: 6,
              right: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: _durationLabel(
                  runtime,
                  const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildInfo(bool isCompact, {required bool showRuntime}) {
    final score = widget.nextEpisodeRating;
    final hasRating = score != null && score > 0 && score <= 10;
    final labels = localizedEpisodeLabel(
      context,
      episode: widget.nextEpisodeNumber ?? 0,
      title: widget.nextEpisodeTitle.trim(),
      aniZipEnglishTitle: widget.nextEpisodeAniZipEnglishTitle,
      isFinal: widget.nextEpisodeIsFinal,
      serverName: widget.nextEpisodeServerName?.trim(),
    );
    final episodeTitle = labels.secondary.trim();
    final primary = labels.primary.trim();
    final episodeNumberLabel = primary.isEmpty && episodeTitle.isEmpty
        ? appText(context, english: 'Next episode', arabic: 'الحلقة التالية')
        : primary;
    final hasPrimaryLabel = episodeNumberLabel.isNotEmpty;
    final hasTitle = episodeTitle.isNotEmpty && episodeTitle != primary;
    final description = widget.nextEpisodeDescription?.trim() ?? '';

    return Padding(
      padding: EdgeInsets.fromLTRB(
        isCompact ? 12 : 16,
        isCompact ? 12 : 14,
        isCompact ? 12 : 16,
        isCompact ? 8 : 10,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        // Keep the surrounding controls physically LTR. Only the card's
        // metadata edge follows the app language.
        textDirection: WidgetsLocalizations.of(context).textDirection,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.animeTitle?.trim().isNotEmpty == true) ...[
            Text(
              widget.animeTitle!.trim(),
              textDirection: _paragraphDirection(widget.animeTitle!),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 2),
          ],
          if (hasPrimaryLabel)
            Text(
              episodeNumberLabel,
              textDirection: _paragraphDirection(episodeNumberLabel),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          if (hasTitle) ...[
            if (hasPrimaryLabel) const SizedBox(height: 2),
            Text(
              episodeTitle,
              textDirection: _paragraphDirection(episodeTitle),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
          if (showRuntime && (widget.nextEpisodeRuntime ?? 0) >= 60) ...[
            const SizedBox(height: 4),
            _durationLabel(
              widget.nextEpisodeRuntime!,
              const TextStyle(
                color: HotstarPlayerStyle.secondaryText,
                fontSize: 11,
              ),
            ),
          ],
          if (widget.nextEpisodeIsFiller) ...[
            const SizedBox(height: 6),
            _buildFillerNote(isCompact),
          ],
          if (hasRating) ...[
            const SizedBox(height: 4),
            _buildRating(isCompact),
          ],
          if (description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                description,
                textDirection: _paragraphDirection(description),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: HotstarPlayerStyle.secondaryText,
                  fontSize: isCompact ? 11 : 12,
                  fontWeight: FontWeight.w400,
                  height: 1.4,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Says the next one is filler, and offers the story episode after it.
  ///
  /// Shown rather than acted on: whether filler is worth watching is the
  /// viewer's call, and the setting decides whether they are asked at all.
  Widget _buildFillerNote(bool isCompact) {
    final destination = widget.skipFillerLabel?.trim();
    final canSkip =
        widget.onSkipFiller != null && destination?.isNotEmpty == true;

    return Wrap(
      textDirection: WidgetsLocalizations.of(context).textDirection,
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: const Color(0xE6D32F2F),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            appText(context, english: 'Filler', arabic: 'فلر'),
            style: TextStyle(
              color: Colors.white,
              fontSize: isCompact ? 10 : 11,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        if (canSkip)
          Material(
            color: const Color(0x24FFFFFF),
            borderRadius: BorderRadius.circular(24),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: _interactionBlocked ? null : _handleStory,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Text(
                    appText(
                      context,
                      english: 'Skip to $destination',
                      arabic: 'تخطي إلى $destination',
                    ),
                    textDirection: appUsesEnglish(context)
                        ? TextDirection.ltr
                        : TextDirection.rtl,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: isCompact ? 11 : 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildRating(bool isCompact) {
    final rating = widget.nextEpisodeRating ?? 0.0;
    final fullStars = rating ~/ 2;
    final halfStar = rating % 2 >= 1;
    final numeric = rating.toStringAsFixed(1);

    return Semantics(
      container: true,
      excludeSemantics: true,
      label: appText(
        context,
        english: 'Rating $numeric out of 10',
        arabic: 'التقييم $numeric من 10',
      ),
      textDirection: appUsesEnglish(context)
          ? TextDirection.ltr
          : TextDirection.rtl,
      child: Wrap(
        spacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var index = 0; index < 5; index++)
                Padding(
                  padding: EdgeInsets.only(right: isCompact ? 1 : 1.5),
                  child: Icon(
                    index < fullStars
                        ? Icons.star_rounded
                        : index == fullStars && halfStar
                        ? Icons.star_half_rounded
                        : Icons.star_outline_rounded,
                    size: isCompact ? 13 : 14,
                    color: index < fullStars || (index == fullStars && halfStar)
                        ? const Color(0xffffc107)
                        : Colors.white54,
                  ),
                ),
            ],
          ),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              textDirection: TextDirection.ltr,
              children: [
                Text(
                  numeric,
                  style: TextStyle(
                    color: HotstarPlayerStyle.secondaryText,
                    fontSize: isCompact ? 10 : 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  '/10',
                  style: TextStyle(
                    color: HotstarPlayerStyle.secondaryText,
                    fontSize: isCompact ? 9 : 10,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildButtons(bool isCompact, AppLocalizations l10n) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        isCompact ? 12 : 16,
        isCompact ? 8 : 10,
        isCompact ? 12 : 16,
        isCompact ? 8 : 10,
      ),
      child: Row(
        children: [
          Expanded(
            child: _PlayNowButton(
              onPressed: _handlePressed,
              isTv: widget.isTv,
              isCompact: isCompact,
              label: l10n.playNow,
              isCompleted: _interactionBlocked,
              focusNode: widget.focusNode,
            ),
          ),
          SizedBox(width: isCompact ? 8 : 10),
          Expanded(
            child: _CancelButton(
              onPressed: _handleDismiss,
              isTv: widget.isTv,
              isCompact: isCompact,
              label: MaterialLocalizations.of(context).closeButtonTooltip,
              isCompleted: _interactionBlocked,
              focusNode: _cancelFocusNode,
            ),
          ),
        ],
      ),
    );
  }
}

class _PlayNowButton extends StatefulWidget {
  final VoidCallback onPressed;
  final bool isTv;
  final bool isCompact;
  final String label;
  final bool isCompleted;
  final FocusNode? focusNode;

  const _PlayNowButton({
    required this.onPressed,
    required this.isTv,
    required this.isCompact,
    required this.label,
    required this.isCompleted,
    this.focusNode,
  });

  @override
  State<_PlayNowButton> createState() => _PlayNowButtonState();
}

class _PlayNowButtonState extends State<_PlayNowButton>
    with SingleTickerProviderStateMixin {
  bool _isFocused = false;
  bool _isHovered = false;
  late AnimationController _shineController;

  static const double _skew = -0.21;

  bool get _isActive => _isFocused || _isHovered;

  @override
  void initState() {
    super.initState();
    _shineController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    );
  }

  @override
  void dispose() {
    _shineController.dispose();
    super.dispose();
  }

  void _onHover(bool hovering) {
    if (!mounted) return;
    setState(() => _isHovered = hovering);
    if (hovering && !MediaQuery.disableAnimationsOf(context)) {
      _shineController.forward(from: 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isCompact = widget.isCompact;
    final colors = Theme.of(context).colorScheme;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final motion = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 150);
    final button = Transform(
      alignment: Alignment.center,
      transform: Matrix4.skewX(_skew),
      child: AnimatedScale(
        scale: _isActive && !reduceMotion ? 1.03 : 1.0,
        duration: motion,
        child: AnimatedContainer(
          duration: motion,
          height: isCompact ? 40 : null,
          decoration: BoxDecoration(
            color: colors.primary,
            boxShadow: _isActive
                ? [
                    BoxShadow(
                      color: colors.primary.withValues(alpha: 0.5),
                      blurRadius: 16,
                      spreadRadius: 1,
                    ),
                  ]
                : null,
          ),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // Shine overlay
              if (!reduceMotion)
                Positioned.fill(
                  child: ClipRect(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final w = constraints.maxWidth;
                        return AnimatedBuilder(
                          animation: _shineController,
                          // The gradient depends on layout, not the sweep position.
                          child: Container(
                            width: w * 0.4,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  Colors.transparent,
                                  (colors.onPrimary == Colors.white
                                          ? Colors.black
                                          : Colors.white)
                                      .withValues(alpha: 0.28),
                                  Colors.transparent,
                                ],
                              ),
                            ),
                          ),
                          builder: (context, child) => Transform.translate(
                            offset: Offset(
                              (-0.6 + _shineController.value * 2.1) * w,
                              0,
                            ),
                            child: child,
                          ),
                        );
                      },
                    ),
                  ),
                ),
              // Content (counter-skewed)
              Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: widget.isCompleted ? null : widget.onPressed,
                  onHover: widget.isTv ? null : _onHover,
                  splashColor: Colors.white.withValues(alpha: 0.15),
                  highlightColor: Colors.white.withValues(alpha: 0.05),
                  child: Transform(
                    alignment: Alignment.center,
                    transform: Matrix4.skewX(-_skew),
                    child: Center(
                      widthFactor: isCompact ? null : 1.0,
                      heightFactor: isCompact ? null : 1.0,
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: isCompact ? 16 : 32,
                          vertical: isCompact ? 0 : 12,
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.play_arrow_rounded,
                                color: colors.onPrimary,
                                size: isCompact ? 18 : 20,
                              ),
                              SizedBox(width: isCompact ? 6 : 8),
                              Text(
                                widget.label.toUpperCase(),
                                style: TextStyle(
                                  color: colors.onPrimary,
                                  fontSize: isCompact ? 11 : 13,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 2.6,
                                ),
                              ),
                            ],
                          ),
                        ),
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

    if (widget.isTv) {
      return Focus(
        focusNode: widget.focusNode,
        onFocusChange: (focused) {
          if (mounted && focused != _isFocused) {
            setState(() => _isFocused = focused);
          }
        },
        autofocus: true,
        onKeyEvent: (_, event) =>
            handlePlayerActivationKey(event, widget.onPressed),
        child: button,
      );
    }
    return button;
  }
}

class _CancelButton extends StatefulWidget {
  final VoidCallback onPressed;
  final bool isTv;
  final bool isCompact;
  final String label;
  final bool isCompleted;
  final FocusNode? focusNode;

  const _CancelButton({
    required this.onPressed,
    required this.isTv,
    required this.isCompact,
    required this.label,
    required this.isCompleted,
    this.focusNode,
  });

  @override
  State<_CancelButton> createState() => _CancelButtonState();
}

class _CancelButtonState extends State<_CancelButton> {
  bool _isFocused = false;
  bool _isHovered = false;

  bool get _isActive => _isFocused || _isHovered;
  static const double _skew = -0.21;

  void _onHover(bool hovering) {
    if (!mounted) return;
    setState(() => _isHovered = hovering);
  }

  @override
  Widget build(BuildContext context) {
    final isCompact = widget.isCompact;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final motion = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 150);
    final detailMotion = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 300);
    final primary = Theme.of(context).colorScheme.primary;
    final button = Transform(
      alignment: Alignment.center,
      transform: Matrix4.skewX(_skew),
      child: AnimatedScale(
        scale: _isActive && !reduceMotion ? 1.03 : 1.0,
        duration: motion,
        child: AnimatedContainer(
          duration: motion,
          height: isCompact ? 40 : null,
          decoration: BoxDecoration(
            color: _isActive
                ? Colors.black.withValues(alpha: 0.8)
                : Colors.black.withValues(alpha: 0.6),
            border: Border.all(
              color: _isActive
                  ? primary.withValues(alpha: 0.8)
                  : Colors.white.withValues(alpha: 0.1),
              width: 1,
            ),
          ),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // Right edge vertical line
              Positioned(
                top: 0,
                right: 0,
                bottom: 0,
                width: 1,
                child: AnimatedContainer(
                  duration: detailMotion,
                  color: _isActive
                      ? primary.withValues(alpha: 0.5)
                      : Colors.white.withValues(alpha: 0.1),
                ),
              ),
              // Gradient overlay (fades in on hover)
              Positioned.fill(
                child: AnimatedOpacity(
                  opacity: _isActive ? 1.0 : 0.0,
                  duration: detailMotion,
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [
                          primary.withValues(alpha: 0.0),
                          primary.withValues(alpha: 0.15),
                          primary.withValues(alpha: 0.0),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              // Content (counter-skewed)
              Material(
                color: Colors.transparent,
                child: InkWell(
                  // TV already owns focus on its surrounding remote control.
                  focusNode: widget.isTv ? null : widget.focusNode,
                  onTap: widget.isCompleted ? null : widget.onPressed,
                  onHover: widget.isTv ? null : _onHover,
                  splashColor: Colors.white.withValues(alpha: 0.1),
                  highlightColor: Colors.white.withValues(alpha: 0.03),
                  child: Transform(
                    alignment: Alignment.center,
                    transform: Matrix4.skewX(-_skew),
                    child: Center(
                      widthFactor: isCompact ? null : 1.0,
                      heightFactor: isCompact ? null : 1.0,
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: isCompact ? 16 : 32,
                          vertical: isCompact ? 0 : 12,
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              AnimatedRotation(
                                turns: _isActive && !reduceMotion ? 0.25 : 0.0,
                                duration: detailMotion,
                                child: Icon(
                                  Icons.close_rounded,
                                  color: Colors.white,
                                  size: isCompact ? 18 : 20,
                                ),
                              ),
                              SizedBox(width: isCompact ? 6 : 8),
                              Text(
                                widget.label.toUpperCase(),
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: isCompact ? 11 : 13,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 2.6,
                                ),
                              ),
                            ],
                          ),
                        ),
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

    if (widget.isTv) {
      return Focus(
        focusNode: widget.focusNode,
        onFocusChange: (focused) {
          if (mounted && focused != _isFocused) {
            setState(() => _isFocused = focused);
          }
        },
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.select ||
              key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.space) {
            widget.onPressed();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.goBack) {
            widget.onPressed();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: button,
      );
    }
    return button;
  }
}

// The thumbnail above retains its artwork and layout. Let the badge depend
// on locale itself so only this child refreshes the spoken label.
class _NextEpisodeRuntimeLabel extends StatelessWidget {
  const _NextEpisodeRuntimeLabel({required this.seconds, required this.style});

  final int seconds;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final english = appUsesEnglish(context);
    return Semantics(
      container: true,
      excludeSemantics: true,
      textDirection: english ? TextDirection.ltr : TextDirection.rtl,
      label: _spokenRuntime(seconds, english: english),
      child: Text(
        _formatRuntime(seconds),
        textDirection: TextDirection.ltr,
        style: style,
      ),
    );
  }

  String _formatRuntime(int seconds) {
    final h = seconds ~/ 3600;
    final m = (seconds % 3600) ~/ 60;
    if (h > 0) return m == 0 ? '${h}h' : '${h}h ${m}m';
    return '${m}m';
  }

  String _spokenRuntime(int seconds, {required bool english}) {
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    if (english) {
      final parts = [
        if (hours > 0) '$hours ${hours == 1 ? 'hour' : 'hours'}',
        if (minutes > 0) '$minutes ${minutes == 1 ? 'minute' : 'minutes'}',
      ];
      return 'Runtime: ${parts.join(' and ')}';
    }
    final parts = [
      if (hours > 0)
        switch (hours) {
          1 => 'ساعة واحدة',
          2 => 'ساعتان',
          <= 10 => '$hours ساعات',
          _ => '$hours ساعة',
        },
      if (minutes > 0)
        switch (minutes) {
          1 => 'دقيقة واحدة',
          2 => 'دقيقتان',
          <= 10 => '$minutes دقائق',
          _ => '$minutes دقيقة',
        },
    ];
    return 'المدة: ${parts.join(" و")}';
  }
}
