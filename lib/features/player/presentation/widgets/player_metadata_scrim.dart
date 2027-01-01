import 'dart:io';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:octo_image/octo_image.dart';

import '../../../../core/utils/media_display_labels.dart';
import '../../../../core/utils/catalog_title.dart';
import '../../../../core/utils/localized_text.dart';

import 'package:intl/intl.dart' show Bidi;

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/network/queued_poster_image_provider.dart';
import '../../../../core/utils/artwork_quality.dart';
import '../../../../core/utils/episode_label.dart';
import '../playback_chrome_deadline.dart';
import 'hotstar_player_style.dart';

/// Netflix-style left-anchored metadata scrim overlay.
///
/// Sits over the paused video as a responsive panel with a horizontal gradient
/// (opaque black on the left → transparent on the right). It is a sibling of the
/// player controls — never inside the center-controls region.
///
/// **Visibility logic (the "when"):**
/// [scheduleMetadataVisibility] is called on every play/pause state change and
/// every auto-hide cycle. When paused → `postDelayed(8 s)` then a 4-guard
/// fade-in. When not paused → fade-out immediately. One trailing deadline
/// is cancelled when playback resumes or a dialog opens.
///
/// **Animations:**
/// - *Fade*: alpha 0→1 over 500 ms (decelerate) on show; alpha→0 over 300 ms
///   (accelerateDecelerate) on hide.
/// - *Slide*: translateY synced with the HUD (top bar / bottom bar toggle).
///
/// **Content (per-field graceful degradation):**
/// - Logo (ImageView) / Title (Text) — mutually exclusive; logo hides title.
///   If logo URL is blank or fails to load → falls back to title text.
/// - Meta line: tags • year • season/ep • ⭐ score — joined with " • ". Hidden
///   if all parts are null/blank.
/// - Description: synopsis, max 5 lines. Hidden if null/blank.
///
/// Only shown on TV and desktop — never on phones.
class PlayerMetadataScrim extends StatefulWidget {
  /// The multimedia item whose metadata to display.
  final MultimediaItem? item;

  /// The current episode (nullable for movies).
  final Episode? episode;

  /// Whether this is a series (show season/episode info in the meta line).
  final bool isSeries;

  /// Whether the player is currently paused. Drives the 8-second schedule.
  final bool isPaused;

  /// Whether a dialog is currently open (sources, audio, subtitles, speed,
  /// episodes, content panel). The scrim won't appear while a dialog is open.
  final bool isDialogOpen;

  /// Whether the player chrome (controls) is visible. The scrim slides in
  /// tandem with the chrome hide/show.
  final bool controlsVisible;

  /// True on Android/Fire TV.
  final bool isTv;

  /// Called when the scrim wants the player UI (chrome) hidden so the info
  /// panel has a clean backdrop.
  final VoidCallback? onHidePlayerUI;

  const PlayerMetadataScrim({
    super.key,
    required this.item,
    this.episode,
    this.isSeries = false,
    required this.isPaused,
    this.isDialogOpen = false,
    this.controlsVisible = false,
    this.isTv = false,
    this.onHidePlayerUI,
  });

  @override
  State<PlayerMetadataScrim> createState() => PlayerMetadataScrimState();
}

class PlayerMetadataScrimState extends State<PlayerMetadataScrim>
    with TickerProviderStateMixin {
  /// Whether the scrim content is logically visible (controls the animation
  /// target; actual visibility waits for the fade to finish).
  bool _isVisible = false;
  bool _motionInitialized = false;
  // Preserve the hidden chrome's slide target even before a panel has ever
  // needed a ticker. The first visible animation starts at the same value.
  double _hiddenSlide = 1.0;

  late final AnimationController _fadeController;
  late final AnimationController _slideController;
  late final Listenable _panelMotion = Listenable.merge([
    _fadeController,
    _slideController,
  ]);

  late final _showDeadline = PlaybackChromeDeadline(
    _showIfStillEligible,
    const Duration(seconds: 8),
  );

  ({
    MultimediaItem item,
    Episode? episode,
    bool isSeries,
    bool isTv,
    bool english,
    List<String> tags,
    Widget child,
  })?
  _visibleContent;

  @override
  void initState() {
    super.initState();
    // Schedule initial visibility check without allocating animation
    // controllers for ongoing playback or a platform that never shows it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scheduleMetadataVisibility();
    });
  }

  void _ensureMotion() {
    if (_motionInitialized) return;
    _fadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500), // fade-in
      reverseDuration: const Duration(milliseconds: 300), // fade-out
    );
    _slideController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
      value: _hiddenSlide,
    );

    _fadeController.addStatusListener(_onFadeStatus);
    _motionInitialized = true;
  }

  static final _isDesktop =
      Platform.isMacOS || Platform.isWindows || Platform.isLinux;
  int _heldPointers = 0;
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.disableAnimationsOf(context);
    if (reduce && !_reduceMotion) {
      if (_motionInitialized) {
        _fadeController.value = _isVisible ? 1 : 0;
        _slideController.value = _isVisible ? 0 : 1;
      } else {
        _hiddenSlide = 1.0;
      }
    }
    _reduceMotion = reduce;
  }

  bool _canShow(PlayerMetadataScrim input) {
    final item = input.item;
    if (!input.isPaused ||
        input.isDialogOpen ||
        (!_isDesktop && !input.isTv) ||
        item == null) {
      return false;
    }
    return item.title.trim().isNotEmpty ||
        (item.logoUrl?.trim().isNotEmpty ?? false) ||
        (item.description?.trim().isNotEmpty ?? false) ||
        (item.year ?? 0) > 0 ||
        (item.score?.isFinite == true && item.score! > 0) ||
        (item.tags?.take(6).any((tag) => tag.trim().isNotEmpty) ?? false) ||
        _hasEpisodeText(input.episode, input.isSeries);
  }

  // A slow scrub is not inactivity. Keep the deadline suspended until the
  // last finger lifts, even if a child wins or cancels the gesture.
  void beginInput() {
    if (!_isDesktop && !widget.isTv) return;
    if (++_heldPointers == 1) _showDeadline.cancel();
  }

  void endInput() {
    if (_heldPointers == 0 || --_heldPointers != 0) return;
    if (widget.isPaused) _scheduleMetadataVisibility();
  }

  @override
  void didUpdateWidget(covariant PlayerMetadataScrim oldWidget) {
    super.didUpdateWidget(oldWidget);
    final itemChanged = widget.item?.url != oldWidget.item?.url;
    final chromeChanged = widget.controlsVisible != oldWidget.controlsVisible;
    final eligibilityChanged = _canShow(widget) != _canShow(oldWidget);

    // Never reveal a different film behind the previous film's visible
    // synopsis, or leave fading text on top of new dialog actions.
    if (itemChanged ||
        widget.isDialogOpen ||
        (eligibilityChanged && widget.isPaused && !_canShow(widget))) {
      _hideScrim(immediate: true);
    }
    if (chromeChanged) {
      if (widget.controlsVisible) _hideScrim();
      _moveForChrome(widget.controlsVisible ? 1.0 : 0.0);
    }
    if (itemChanged || chromeChanged || eligibilityChanged) {
      _scheduleMetadataVisibility();
    }
  }

  void _moveForChrome(double target) {
    if (!_motionInitialized) {
      _hiddenSlide = target;
      return;
    }
    // A chrome change restarts the eight-second wait even while paused.
    // This hidden slide would finish before the panel can appear. Keep a
    // visible or fading panel moving with the controls as before.
    if (_reduceMotion || (!_isVisible && !_fadeController.isAnimating)) {
      _slideController.value = target;
      return;
    }
    _slideController.animateTo(target, curve: Curves.easeOut);
  }

  @override
  void dispose() {
    _showDeadline.cancel();
    if (_motionInitialized) {
      _fadeController.removeStatusListener(_onFadeStatus);
      _fadeController.dispose();
      _slideController.dispose();
    }
    super.dispose();
  }

  void _onFadeStatus(AnimationStatus status) {
    // animateTo(0) reports completed, not dismissed. Remove the content
    // only at zero opacity, without changing the existing fade timing.
    if (mounted &&
        !_isVisible &&
        (status == AnimationStatus.completed ||
            status == AnimationStatus.dismissed) &&
        _fadeController.value == _fadeController.lowerBound) {
      setState(() {});
    }
  }

  /// The core scheduling routine. Called on every play/pause transition,
  /// autoHide, and uiReset.
  void _scheduleMetadataVisibility() {
    final eligible = _canShow(widget);
    if (!eligible || _isVisible || _heldPointers > 0) {
      _showDeadline.cancel();
      if (!eligible) _hideScrim();
      return;
    }
    _showDeadline.restart();
  }

  void _showIfStillEligible() {
    if (!mounted || _isVisible || !_canShow(widget) || _heldPointers > 0) {
      return;
    }
    _showScrim();
  }

  /// Public method so the parent can force a reschedule (e.g. on autoHide).
  void resetSchedule() {
    _scheduleMetadataVisibility();
  }

  void _showScrim() {
    if (!mounted || _isVisible) return;
    _ensureMotion();
    setState(() => _isVisible = true);

    if (_reduceMotion) {
      _fadeController.value = 1;
      _slideController.value = 0;
    } else {
      _fadeController.animateTo(1.0, curve: Curves.decelerate);
      _slideController.animateTo(0.0, curve: Curves.easeOut);
    }

    // Hide the player chrome so the info panel has a clean backdrop.
    widget.onHidePlayerUI?.call();
  }

  void _hideScrim({bool immediate = false}) {
    if (!mounted) return;
    if (immediate || _reduceMotion) {
      _isVisible = false;
      if (_motionInitialized &&
          (_fadeController.isAnimating || _fadeController.value != 0)) {
        _fadeController.value = 0;
      }
      return;
    }
    if (!_isVisible) return;
    setState(() => _isVisible = false);

    // Fade out with AccelerateDecelerateInterpolator.
    _fadeController.animateTo(0.0, curve: Curves.easeInOut);
  }

  @override
  Widget build(BuildContext context) {
    // Don't show on phones — only TV and desktop.
    final item = widget.item;
    if ((!widget.isTv && !_isDesktop) ||
        item == null ||
        (!_isVisible &&
            (!_motionInitialized || !_fadeController.isAnimating))) {
      // Don't retain artwork or text after the fade is fully dismissed.
      _visibleContent = null;
      return const SizedBox.shrink();
    }
    final screenWidth = MediaQuery.sizeOf(context).width;
    // Fixed width: 44% on desktop, 50% on TV including the feathered edge.
    final panelWidth = (screenWidth * (widget.isTv ? 0.50 : 0.44)).clamp(
      352.0,
      660.0,
    );

    return Positioned.fill(
      child: Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(
          width: panelWidth,
          height: double.infinity,
          child: AnimatedBuilder(
            animation: _panelMotion,
            builder: (context, child) {
              return Opacity(
                opacity: _fadeController.value,
                child: Transform.translate(
                  offset: Offset(0, _slideController.value * 20),
                  child: child,
                ),
              );
            },
            child: _contentFor(item),
          ),
        ),
      ),
    );
  }

  Widget _contentFor(MultimediaItem item) {
    final cached = _visibleContent;
    final episode = widget.episode;
    final isSeries = widget.isSeries;
    final isTv = widget.isTv;
    final english = appUsesEnglish(context);
    final tags = item.tags;
    final totalTags = tags?.length ?? 0;
    final tagCount = totalTags > 6 ? 6 : totalTags;

    // HUD settings and backend state can update without changing anything
    // painted by the scrim. Keep AnimatedBuilder's static child identical.
    // Item and episode fields are final, but providers can expose mutable tags.
    if (cached != null &&
        identical(cached.item, item) &&
        identical(cached.episode, episode) &&
        cached.isSeries == isSeries &&
        cached.isTv == isTv &&
        cached.english == english &&
        _sameTags(cached.tags, tags, tagCount)) {
      return cached.child;
    }

    final shownTags = tagCount == 0
        ? const <String>[]
        : tags!.sublist(0, tagCount);
    final child = _buildContent(item, episode, isSeries, isTv, shownTags);
    _visibleContent = (
      item: item,
      episode: episode,
      isSeries: isSeries,
      isTv: isTv,
      english: english,
      tags: shownTags,
      child: child,
    );
    return child;
  }

  bool _sameTags(List<String> before, List<String>? after, int count) {
    if (before.length != count) return false;
    for (var index = 0; index < count; index++) {
      if (before[index] != after![index]) return false;
    }
    return true;
  }

  Widget _buildContent(
    MultimediaItem item,
    Episode? episode,
    bool isSeries,
    bool isTv,
    List<String> tags,
  ) {
    final title = catalogDisplayTitle(context, item).trim();
    final logo = item.logoUrl?.trim() ?? '';
    final metadata = _metadata(item, episode, isSeries, tags);
    final plot = item.description?.trim() ?? '';
    final heading = title.isNotEmpty || logo.isNotEmpty;

    return IgnorePointer(
      child: DecoratedBox(
        // Keep the fade to transparent beyond the text column. Even the
        // final word of a line may be over a fully white paused video.
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: [
              Color(0xe0000000),
              Color(0xc2000000),
              Color(0xb3000000),
              Color(0x93000000),
              Color(0x1f000000),
              Colors.transparent,
            ],
            stops: [0.0, 0.56, 0.8, 0.85, 0.95, 1.0],
          ),
        ),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, bounds) {
              final scaler = MediaQuery.textScalerOf(context);
              final h = bounds.maxHeight;
              final compact = h < 340;
              final gap = compact ? 8.0 : 16.0;
              final inset = math.min(h * .06, compact ? 12.0 : 40.0);
              final start = math.min(
                bounds.maxWidth * .12,
                isTv
                    ? HotstarPlayerStyle.tvEdgeInset
                    : HotstarPlayerStyle.edgeInset + 8,
              );
              final end = math.max(bounds.maxWidth * .20, 16.0);
              final headingSize = isTv ? 32.0 : 28.0;
              final metaSize = isTv ? 16.0 : 14.0;
              final plotSize = isTv ? 15.0 : 13.0;

              // Reserve one readable title and metadata row before spending
              // the remaining height on wrapping and lower-priority synopsis.
              final titleLine =
                  (scaler.scale(headingSize) * 1.15).ceilToDouble() + 1;
              final metaLine =
                  (scaler.scale(metaSize) * 1.4).ceilToDouble() + 1;
              final plotLine =
                  (scaler.scale(plotSize) * 1.55).ceilToDouble() + 1;
              final available = math.max(0.0, h - inset * 2);
              final showMeta =
                  metadata.isNotEmpty &&
                  (!heading || available >= titleLine + gap + metaLine);
              final room = math.max(
                0.0,
                available - (showMeta ? metaLine + gap : 0),
              );
              final lines = room >= titleLine * 2 ? 2 : 1;
              final headingLimit = !heading
                  ? 0.0
                  : math.min(
                      room,
                      logo.isNotEmpty
                          ? (isTv ? 120.0 : 100.0)
                          : titleLine * lines,
                    );
              final metaRoom = available - headingLimit - (heading ? gap : 0.0);
              final metaLines = metaRoom >= metaLine * 2 ? 2 : 1;

              return Padding(
                padding: EdgeInsets.fromLTRB(start, inset, end, inset),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (heading)
                      ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: headingLimit),
                        child: _heading(
                          title,
                          logo,
                          headingSize,
                          lines,
                          headingLimit,
                        ),
                      ),
                    if (showMeta) ...[
                      if (heading) SizedBox(height: gap),
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: math.max(0.0, metaRoom),
                        ),
                        child: Text(
                          metadata,
                          textDirection: _direction(metadata),
                          style: TextStyle(
                            color: const Color(0xe0ffffff),
                            fontSize: metaSize,
                            fontWeight: FontWeight.w500,
                            height: 1.4,
                          ),
                          maxLines: metaLines,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                    if (plot.isNotEmpty)
                      Flexible(
                        child: LayoutBuilder(
                          builder: (context, space) {
                            final top = heading || showMeta ? gap : 0.0;
                            final count = ((space.maxHeight - top) / plotLine)
                                .floor()
                                .clamp(0, 5);
                            if (count == 0) return const SizedBox.shrink();
                            return Padding(
                              padding: EdgeInsets.only(top: top),
                              child: Text(
                                plot,
                                textDirection: _direction(plot),
                                style: TextStyle(
                                  color: const Color(0xc9ffffff),
                                  fontSize: plotSize,
                                  fontWeight: FontWeight.w400,
                                  height: 1.55,
                                ),
                                maxLines: count,
                                overflow: TextOverflow.ellipsis,
                              ),
                            );
                          },
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  TextDirection _direction(String text) =>
      Bidi.startsWithRtl(text) ? TextDirection.rtl : TextDirection.ltr;

  Widget _heading(
    String title,
    String logo,
    double size,
    int lines,
    double height,
  ) {
    Widget fallback() => Text(
      title,
      textDirection: _direction(title),
      style: TextStyle(
        color: HotstarPlayerStyle.primaryText,
        fontSize: size,
        fontWeight: FontWeight.w800,
        height: 1.15,
        letterSpacing: -0.3,
      ),
      maxLines: lines,
      overflow: TextOverflow.ellipsis,
    );
    if (logo.isEmpty) return fallback();
    return ArtworkDecode(
      paintedWidth: 400,
      builder: (context, decodeWidth) => OctoImage(
        // Keep the existing title/logo and full-source quality policy. The
        // bounded preview can decode the default-cache file directly.
        image: !kIsWeb &&
                defaultTargetPlatform != TargetPlatform.windows &&
                decodeWidth != null
            ? QueuedPosterImageProvider.defaultCacheDisk(logo)
            : CachedNetworkImageProvider(logo),
        height: height,
        alignment: Alignment.centerLeft,
        fit: BoxFit.contain,
        memCacheWidth: decodeWidth,
        placeholderBuilder: (_) => fallback(),
        errorBuilder: (_, _, _) => fallback(),
      ),
    );
  }

  bool _hasEpisodeText(Episode? episode, bool series) =>
      episode != null &&
      (series && episode.episode > 0 ||
          _aniZipTitle(episode).isNotEmpty ||
          formatEpisodeLabel(
            episode: episode.episode,
            title: episode.name,
            isFinal: episode.isFinal,
            serverName: episode.serverName,
          ).trim().isNotEmpty);

  String _aniZipTitle(Episode episode) {
    final title = episode.aniZipEnglishTitle;
    return title == null
        ? ''
        : episodeCreativeDisplayTitle(
            english: appUsesEnglish(context),
            aniZipEnglishTitle: title,
          );
  }

  String _episodeText(Episode? episode, bool series) {
    if (episode == null) return '';
    if (series && episode.episode > 0) {
      final season = episode.season > 0 ? 'S${episode.season}:' : '';
      final number =
          rawEpisodeNumberForDisplay(episode.serverNumber)?.trim() ??
          episode.episode.toString();
      final suffix = episode.isFinal
          ? appText(context, english: ' (Final)', arabic: ' والأخيرة')
          : '';
      final primary = '${season}E$number$suffix';
      final creative = _aniZipTitle(episode);
      return creative.isEmpty ? primary : '$primary: $creative';
    }
    return localizedEpisodeLabel(
      context,
      episode: episode.episode,
      title: episode.name,
      aniZipEnglishTitle: episode.aniZipEnglishTitle,
      isFinal: episode.isFinal,
      serverName: episode.serverName,
    ).full.trim();
  }

  String _metadata(
    MultimediaItem item,
    Episode? episode,
    bool isSeries,
    List<String> tags,
  ) {
    final genres = [
      for (final tag in tags)
        if (tag.trim().isNotEmpty) tag.trim(),
    ];
    final label = _episodeText(episode, isSeries);
    final score = item.score;
    return [
      if (genres.isNotEmpty)
        genres.join(Bidi.startsWithRtl(genres.first) ? '، ' : ', '),
      if ((item.year ?? 0) > 0) item.year.toString(),
      if (label.isNotEmpty) label,
      if (score != null && score.isFinite && score > 0)
        '⭐ ${score.toStringAsFixed(1)}',
    ].join('  •  ');
  }
}
