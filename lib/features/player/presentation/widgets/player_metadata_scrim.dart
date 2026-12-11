import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/utils/artwork_quality.dart';
import '../../../../core/utils/episode_label.dart';
import '../playback_chrome_deadline.dart';
import 'hotstar_player_style.dart';

/// Netflix-style left-anchored metadata scrim overlay.
///
/// Sits over the paused video as a fixed-width panel with a horizontal gradient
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
    List<String> tags,
    Widget child,
  })?
  _visibleContent;

  @override
  void initState() {
    super.initState();
    _fadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500), // fade-in
      reverseDuration: const Duration(milliseconds: 300), // fade-out
    );
    _slideController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
      value: 1.0, // start off-screen (slid down)
    );

    _fadeController.addStatusListener(_onFadeStatus);

    // Schedule initial visibility check.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scheduleMetadataVisibility();
    });
  }

  static final _isDesktop =
      Platform.isMacOS || Platform.isWindows || Platform.isLinux;
  int _heldPointers = 0;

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
        input.episode != null;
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
    // While playing, a settled hidden panel cannot paint this slide or
    // enter partway through it. Keep the final geometry without a ticker.
    // A visible fade or an eligible pause still follows the original path.
    if (!widget.isPaused && !_isVisible && !_fadeController.isAnimating) {
      _slideController.value = target;
      return;
    }
    _slideController.animateTo(target, curve: Curves.easeOut);
  }

  @override
  void dispose() {
    _showDeadline.cancel();
    _fadeController.removeStatusListener(_onFadeStatus);
    _fadeController.dispose();
    _slideController.dispose();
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
    if (!mounted || _isVisible || !_canShow(widget) || _heldPointers > 0)
      return;
    _showScrim();
  }

  /// Public method so the parent can force a reschedule (e.g. on autoHide).
  void resetSchedule() {
    _scheduleMetadataVisibility();
  }

  void _showScrim() {
    if (!mounted || _isVisible) return;
    setState(() => _isVisible = true);

    // Fade in with DecelerateInterpolator.
    _fadeController.animateTo(1.0, curve: Curves.decelerate);

    // Slide in.
    _slideController.animateTo(0.0, curve: Curves.easeOut);

    // Hide the player chrome so the info panel has a clean backdrop.
    widget.onHidePlayerUI?.call();
  }

  void _hideScrim({bool immediate = false}) {
    if (!mounted) return;
    if (immediate) {
      // Immediate hides only run inside didUpdateWidget, before rebuild.
      _isVisible = false;
      if (_fadeController.isAnimating || _fadeController.value != 0) {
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
        (!_isVisible && !_fadeController.isAnimating)) {
      // Don't retain artwork or text after the fade is fully dismissed.
      _visibleContent = null;
      return const SizedBox.shrink();
    }
    final screenWidth = MediaQuery.sizeOf(context).width;
    // Fixed width: ~40% of screen on desktop, ~45% on TV, clamped.
    final panelWidth = (screenWidth * (widget.isTv ? 0.45 : 0.40)).clamp(
      320.0,
      600.0,
    );

    return Positioned(
      left: 0,
      top: 0,
      bottom: 0,
      width: panelWidth,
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
    );
  }

  Widget _contentFor(MultimediaItem item) {
    final cached = _visibleContent;
    final episode = widget.episode;
    final isSeries = widget.isSeries;
    final isTv = widget.isTv;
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
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: [
              Colors.black.withValues(alpha: 0.85),
              Colors.black.withValues(alpha: 0.65),
              Colors.black.withValues(alpha: 0.30),
              Colors.transparent,
            ],
            stops: const [0.0, 0.45, 0.75, 1.0],
          ),
        ),
        child: SafeArea(
          right: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              isTv
                  ? HotstarPlayerStyle.tvEdgeInset
                  : HotstarPlayerStyle.edgeInset + 8,
              isTv ? 80 : 60,
              40,
              isTv ? 80 : 60,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                // --- Logo / Title (mutually exclusive) ---
                _buildLogoOrTitle(item.title, item.logoUrl, isTv),

                const SizedBox(height: 20),

                // --- Meta line ---
                _buildMetaLine(item, episode, isSeries, isTv, tags),

                const SizedBox(height: 16),

                // --- Description ---
                _buildDescription(item.description, isTv),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Logo (if available) with text-title fallback. If the logo URL is blank
  /// or fails to load, the title text is shown instead.
  /// Sizing matches the details desktop hero pattern (height: 200) but scaled
  /// proportionally for the narrower scrim panel.
  Widget _buildLogoOrTitle(String title, String? logoUrl, bool isTv) {
    if (logoUrl == null || logoUrl.isEmpty) return _titleText(title, isTv);

    final double logoHeight = isTv ? 120 : 100;

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: logoHeight,
        maxWidth: double.infinity,
      ),
      child: ArtworkDecode(
        paintedWidth: 400,
        builder: (BuildContext context, int? decodeWidth) => CachedNetworkImage(
          imageUrl: logoUrl,
          height: logoHeight,
          alignment: Alignment.centerLeft,
          fit: BoxFit.contain,
          memCacheWidth: decodeWidth,
          placeholder: (_, _) => _titleText(title, isTv),
          errorWidget: (_, _, _) => _titleText(title, isTv),
        ),
      ),
    );
  }

  Widget _titleText(String title, bool isTv) {
    return Text(
      title,
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.start,
      style: TextStyle(
        color: HotstarPlayerStyle.primaryText,
        fontSize: isTv ? 32 : 28,
        fontWeight: FontWeight.w800,
        height: 1.15,
        letterSpacing: -0.3,
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }

  /// Meta line: tags • year • S1:E3 • ⭐ 8.5
  Widget _buildMetaLine(
    MultimediaItem item,
    Episode? ep,
    bool isSeries,
    bool isTv,
    List<String> tags,
  ) {
    final parts = <String>[];

    // Tags / genres (first 6).
    if (tags.isNotEmpty) parts.add(tags.join(', '));

    // Year.
    if (item.year != null) {
      parts.add(item.year.toString());
    }

    // Season/Episode for series. Numberless rows (specials, OVAs, مترجم /
    // مدبلج) have no S/E pair, so show their name instead of "E0".
    if (ep != null) {
      if (isSeries && ep.episode > 0) {
        parts.add('S${ep.season}:E${ep.episode}');
      } else {
        final label = formatEpisodeLabel(
          episode: ep.episode,
          title: ep.name,
          isFinal: ep.isFinal,
          serverName: ep.serverName,
        );
        if (label.isNotEmpty) parts.add(label);
      }
    }

    // Score / Rating.
    if (item.score != null && item.score! > 0) {
      parts.add('⭐ ${item.score!.toStringAsFixed(1)}');
    }

    if (parts.isEmpty) return const SizedBox.shrink();

    return Text(
      parts.join('  •  '),
      style: TextStyle(
        color: HotstarPlayerStyle.secondaryText,
        fontSize: isTv ? 16 : 14,
        fontWeight: FontWeight.w500,
        height: 1.4,
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }

  /// Synopsis / description, max 5 lines.
  Widget _buildDescription(String? description, bool isTv) {
    final plot = description?.trim();
    if (plot == null || plot.isEmpty) return const SizedBox.shrink();

    return Text(
      plot,
      style: TextStyle(
        color: HotstarPlayerStyle.mutedText,
        fontSize: isTv ? 15 : 13,
        fontWeight: FontWeight.w400,
        height: 1.55,
      ),
      maxLines: 5,
      overflow: TextOverflow.ellipsis,
    );
  }
}
