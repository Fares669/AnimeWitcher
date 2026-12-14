import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show Bidi;
import 'package:lucide_icons_flutter/lucide_icons_200.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:flutter/services.dart';

import '../../../../shared/widgets/custom_widgets.dart';
import 'episode_chrome_motion.dart';
import 'hotstar_player_style.dart';
import 'player_key_activation.dart';

export '../playback_timeline_labels.dart' show formatPlayerDuration;

/// A ±N second seek glyph: lucide's rotate arrows with the configured
/// duration inside them, the way Harbor draws its seek buttons.
///
/// The two directions are separate glyphs rather than one mirrored: lucide
/// puts the arrowhead at the top of both, and mirroring moved it to the
/// wrong side of the circle.
///
/// The number is drawn rather than baked in because Material only ships
/// replay_5/10/30 — not every value the seek-duration setting allows.
class SeekIcon extends StatelessWidget {
  final bool forward;
  final int seconds;
  final double size;
  final Color color;

  const SeekIcon({
    super.key,
    required this.forward,
    required this.seconds,
    this.size = 24,
    this.color = Colors.white,
  });

  @override
  Widget build(BuildContext context) {
    final arrow = Icon(
      forward ? LucideIcons200.rotateCw : LucideIcons200.rotateCcw,
      size: size,
      color: color,
    );
    final label = seconds.toString();
    final double fontSize = size * (label.length >= 3 ? 0.26 : 0.34);
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          arrow,
          Padding(
            // Sits a touch below centre: the arrowhead takes the top of the
            // ring, so centring the number in the box reads as high.
            padding: EdgeInsets.only(top: size * 0.08),
            child: ExcludeSemantics(
              child: Text(
                label,
                // The number is part of the glyph, not body copy. Its action
                // exposes the full localized duration via the button tooltip.
                textScaler: TextScaler.noScaling,
                textDirection: TextDirection.ltr,
                style: TextStyle(
                  color: color,
                  fontSize: fontSize,
                  fontWeight: FontWeight.w700,
                  height: 1.0,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A phone with an arrow turning around it: the button that flips the player
/// between portrait and landscape.
///
/// Lucide has no single glyph for this, and the mark this replaces —
/// `rotate-3d` — is a cube tumbling in space, which named the verb without
/// naming what it turns. Two of lucide's own glyphs stacked say both, and
/// keep the stroke weight of the row they sit in, which a Material icon
/// borrowed for the purpose would not.
class RotateScreenIcon extends StatelessWidget {
  const RotateScreenIcon({
    super.key,
    this.size = 24,
    this.color = Colors.white,
  });

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(LucideIcons200.rotateCw, size: size, color: color),
          // Half the box: the ring's clear middle is about seven tenths of
          // it, so the phone sits inside without its corners meeting the
          // stroke.
          Icon(LucideIcons200.smartphone, size: size * 0.5, color: color),
        ],
      ),
    );
  }
}

/// Top zone: back button + title/subtitle with a scrim behind the header.
class PlayerTopBar extends StatelessWidget {
  final String title;
  final String? episodeLabel;
  final VoidCallback? onBack;
  final bool isTv;
  final FocusNode? backFocusNode;
  final Widget? trailing;
  final bool useEpisodeInsets;
  final bool showScrim;

  const PlayerTopBar({
    super.key,
    required this.title,
    this.episodeLabel,
    this.onBack,
    this.isTv = false,
    this.backFocusNode,
    this.trailing,
    this.useEpisodeInsets = false,
    this.showScrim = true,
  });

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.viewPaddingOf(context);
    final episodeHeader = (useEpisodeInsets || trailing != null) && !isTv;
    final edge = isTv
        ? HotstarPlayerStyle.tvEdgeInset
        : episodeHeader
        ? AppBackButton.artworkInset
        : HotstarPlayerStyle.edgeInset;
    final top = episodeHeader
        ? (kToolbarHeight - AppBackButton.defaultSize) / 2
        : 4.0;
    final double leftPadding = isTv
        ? edge
        : (padding.left > edge ? padding.left : edge);
    final double rightPadding = isTv
        ? edge
        : (padding.right > edge ? padding.right : edge);
    final content = SafeArea(
      left: false,
      right: false,
      bottom: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(leftPadding, top, rightPadding, 14),
        child: Row(
          children: [
            AppBackButton(onPressed: onBack, focusNode: backFocusNode),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    // Only the transport keeps its physical direction. A
                    // bilingual title must anchor punctuation to its script.
                    textDirection: Bidi.startsWithRtl(title)
                        ? TextDirection.rtl
                        : TextDirection.ltr,
                    textAlign: TextAlign.start,
                    style: TextStyle(
                      color: HotstarPlayerStyle.primaryText,
                      fontSize: isTv ? 22 : 18,
                      fontWeight: FontWeight.w700,
                      shadows: HotstarPlayerStyle.glyphShadows,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (episodeLabel != null && episodeLabel!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      episodeLabel!,
                      textDirection: Bidi.startsWithRtl(episodeLabel!)
                          ? TextDirection.rtl
                          : TextDirection.ltr,
                      style: TextStyle(
                        color: HotstarPlayerStyle.secondaryText,
                        fontSize: isTv ? 16 : 13,
                        fontWeight: FontWeight.w500,
                        height: 1.25,
                        shadows: HotstarPlayerStyle.glyphShadows,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
    if (!showScrim) return content;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        const Positioned.fill(
          bottom: -HotstarPlayerStyle.topScrimExtension,
          child: DecoratedBox(
            decoration: BoxDecoration(gradient: HotstarPlayerStyle.topGradient),
          ),
        ),
        content,
      ],
    );
  }
}

class _EpisodeSlot extends InheritedWidget {
  const _EpisodeSlot({required this.constraints, required super.child});

  final BoxConstraints constraints;

  @override
  bool updateShouldNotify(_EpisodeSlot oldWidget) =>
      constraints != oldWidget.constraints;
}

/// Bottom zone shell: the scrubber and a responsive transport. Touch keeps
/// the leading group pinned and uses a right-anchored action strip. Desktop
/// can move its seek trio to its own line without covering either side.
///
/// On TV, Left/Right are driven explicitly by reading-order focus traversal
/// ([FocusNode.nextFocus]/[previousFocus]) within the row's own
/// [FocusTraversalGroup]; the handler consumes the arrows *before* the inner
/// [Scrollable] sees them, so focus moves cleanly across the whole row (and the
/// scroll view follows focus via the framework's ensureVisible) with no scroll
/// trap. Up/Down still bubble out to move between the scrubber / controls /
/// top-bar rows. (Off TV the handler is null, so desktop keyboard arrows keep
/// their seek/volume behaviour and touch just scrolls.) Paints its own scrim.
///
/// The optional [center] group is the desktop seek trio.
class PlayerBottomBar extends StatelessWidget {
  final Widget progressBar;
  final List<Widget> leading;
  final List<Widget> actions;
  final bool isTv;
  final bool compactPortrait;

  /// An expanded episode keeps the rotation and episode controls together.
  final bool keepActionsVisible;

  /// On touch the [actions] go in a finger-scrollable strip (so a long list is
  /// reachable); on TV/desktop they stay a fixed right-aligned group navigated
  /// by D-pad. A keyboard [Scrollable] would re-introduce the focus trap, so it
  /// is used only where there's no directional focus (touch).
  final bool isTouch;

  /// The desktop seek trio. Keep it centered between balanced gutters
  /// or on its own row, without intercepting clicks on other controls.
  final Widget? center;

  const PlayerBottomBar({
    super.key,
    required this.progressBar,
    this.leading = const [],
    this.actions = const [],
    this.isTv = false,
    this.compactPortrait = false,
    this.keepActionsVisible = false,
    this.isTouch = false,
    this.center,
  });

  KeyEventResult _handleRowKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final primary = FocusManager.instance.primaryFocus;
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      primary?.nextFocus();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      primary?.previousFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.viewPaddingOf(context);
    final edge = isTv
        ? HotstarPlayerStyle.tvEdgeInset
        : HotstarPlayerStyle.edgeInset;
    final double leftPadding = isTv
        ? edge
        : (padding.left > edge ? padding.left : edge);
    final double rightPadding = isTv
        ? edge
        : (padding.right > edge ? padding.right : edge);
    // Its own scrim, dark at the foot, so the white controls are never
    // lost against a bright frame.
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: HotstarPlayerStyle.bottomGradient,
      ),
      child: compactPortrait
          ? Padding(padding: const EdgeInsets.only(top: 18), child: progressBar)
          : SafeArea(
              left: false,
              right: false,
              top: false,
              child: Padding(
                padding: EdgeInsets.fromLTRB(leftPadding, 18, rightPadding, 6),
                child: _transport(context),
              ),
            ),
    );
  }

  Widget _transport(BuildContext context) {
    final flight =
        isTouch &&
            keepActionsVisible &&
            actions.isNotEmpty &&
            MediaQuery.orientationOf(context) == Orientation.portrait
        ? EpisodeChromeMotion.maybeOf(context)
        : null;
    if (flight == null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [progressBar, _buildRow()],
      );
    }
    // Keep the live timeline mounted. Share the last line with the
    // essential actions until the picture can hold the full controls.
    final moving = flight.progress != null;
    final row = _episodeRow(condensed: moving);
    return LayoutBuilder(
      builder: (context, bounds) {
        final width = bounds.maxWidth;
        final slot = math.max(
          kMinInteractiveDimension,
          width / (leading.length + actions.length),
        );
        // A short time pair fits in 88 dp. Let it wrap before taking
        // width from the buttons, but keep a tappable seek track.
        final clock = (width - actions.length * kMinInteractiveDimension).clamp(
          kMinInteractiveDimension,
          88.0,
        );
        final buttons = moving
            ? math.min(math.max(0.0, width - clock), slot * actions.length)
            : width;
        return Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: moving ? width - buttons : width,
              child: progressBar,
            ),
            SizedBox(width: buttons, child: row),
          ],
        );
      },
    );
  }

  Widget _buildRow() {
    if (center != null) return _desktopRow(center!);
    if (isTouch && keepActionsVisible && actions.isNotEmpty) {
      return _episodeRow();
    }
    return _controlsRow(leading, actions);
  }

  Widget _episodeRow({bool condensed = false}) {
    // Keep focus and horizontal scroll state out of the width-dependent
    // rebuild. Only these two button groups need new slot constraints.
    Widget group(
      List<Widget> buttons, {
      Widget? trailing,
      MainAxisSize size = MainAxisSize.max,
    }) => Builder(
      builder: (context) {
        final slot = context
            .dependOnInheritedWidgetOfExactType<_EpisodeSlot>()!
            .constraints;
        return Row(
          mainAxisSize: size,
          children: [
            for (final button in buttons)
              ConstrainedBox(constraints: slot, child: button),
            ?trailing,
          ],
        );
      },
    );
    final strip = _actionStrip(group(actions, size: MainAxisSize.min));
    late final single = _rowFocus(
      group(condensed ? const [] : leading, trailing: strip),
    );
    late final wrapped = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        group(leading),
        _rowFocus(Row(children: [strip])),
      ],
    );
    final count = leading.length + actions.length;
    return LayoutBuilder(
      builder: (context, bounds) {
        // Spend excess button padding before wrapping. On a narrow portrait
        // phone the lock and neighbors can move above the right-aligned group,
        // keeping Rotate next to Episodes without a sideways swipe.
        final width = bounds.maxWidth;
        final split =
            !condensed &&
            leading.isNotEmpty &&
            width < count * kMinInteractiveDimension &&
            MediaQuery.orientationOf(context) == Orientation.portrait;
        final columns = condensed
            ? actions.length
            : split
            ? math.max(leading.length, actions.length)
            : count;
        return _EpisodeSlot(
          constraints: BoxConstraints(
            maxWidth: math.max(kMinInteractiveDimension, width / columns),
          ),
          child: split ? wrapped : single,
        );
      },
    );
  }

  // Touch: a right-anchored strip keeps every action reachable.
  Widget _actionStrip(Widget child) => Expanded(
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      reverse: true,
      child: child,
    ),
  );

  Widget _rowFocus(Widget child) => FocusTraversalGroup(
    child: Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: isTv ? _handleRowKey : null,
      child: child,
    ),
  );

  Widget _controlsRow(List<Widget> leading, List<Widget> actions) {
    return _rowFocus(
      Row(
        children: [
          // Left group: play/pause, lock, next, volume - always visible.
          ...leading,
          if (isTouch)
            _actionStrip(Row(mainAxisSize: MainAxisSize.min, children: actions))
          else if (isTv)
            // Keep transport geometry and D-pad traversal. Constrain only
            // the trailing group on narrow TV viewports, without scrolling.
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerEnd,
                child: Row(mainAxisSize: MainAxisSize.min, children: actions),
              ),
            )
          else ...[
            const Spacer(),
            ...actions,
          ],
        ],
      ),
    );
  }

  Widget _desktopRow(Widget transport) {
    return FocusTraversalGroup(
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Keep equal gutters for the volume and utility groups when
          // there is room for three desktop actions and their key hints.
          // At medium widths spend the gutters first, then give transport
          // its own row. Wrap still measures actual sizes at every scale.
          final width = constraints.maxWidth;
          final compact = width < 560;
          final stacked = width < 470;
          final gutter = width < 660 ? 0.0 : (width - 228) / 2;
          final playback = SizedBox(
            key: const ValueKey('transport'),
            width: stacked ? width : null,
            child: Align(widthFactor: 1, child: transport),
          );
          // Preserve usable targets without the extra text-button padding
          // around each desktop icon on a narrow surface.
          final buttons = TextButtonTheme.of(context);
          return TextButtonTheme(
            data: compact
                ? TextButtonThemeData(
                    style: (buttons.style ?? const ButtonStyle()).copyWith(
                      padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                      minimumSize: const WidgetStatePropertyAll(
                        Size.square(48),
                      ),
                    ),
                  )
                : buttons,
            child: Wrap(
              alignment: stacked
                  ? WrapAlignment.center
                  : WrapAlignment.spaceBetween,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (stacked) playback,
                ConstrainedBox(
                  key: const ValueKey('volume'),
                  constraints: BoxConstraints(minWidth: gutter),
                  child: Row(mainAxisSize: MainAxisSize.min, children: leading),
                ),
                if (!stacked) playback,
                ConstrainedBox(
                  key: const ValueKey('utilities'),
                  constraints: BoxConstraints(minWidth: gutter),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: actions,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Compact icon-only button for utilities (resize, PiP, fullscreen) and the
/// top-bar back button. Tooltip doubles as the semantics label.
class PlayerIconButton extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool isTv;
  final bool highlight;
  final FocusNode? focusNode;

  /// Optional icon-size override (the tap target grows to match). Used by the
  /// top-bar back button so it reads at the same weight as the title.
  final double? iconSize;
  final Color? foregroundColor;

  /// When set, replaces the plain [icon] glyph with a custom-built one (e.g.
  /// [SeekIcon]) that still gets this button's hover/highlight color and
  /// sizing. [icon] is still required as the semantic fallback value.
  final Widget Function(Color color, double size)? iconBuilder;

  const PlayerIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.isTv = false,
    this.highlight = false,
    this.focusNode,
    this.iconSize,
    this.foregroundColor,
    this.iconBuilder,
  });

  @override
  State<PlayerIconButton> createState() => _PlayerIconButtonState();
}

class _PlayerIconButtonState extends State<PlayerIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final double glyph = widget.iconSize ?? (widget.isTv ? 28 : 26);
    final double box = glyph + (widget.isTv ? 20 : 18);

    Color iconColor;
    if (widget.foregroundColor != null) {
      iconColor = widget.foregroundColor!;
    } else if (_hovered) {
      iconColor = Theme.of(context).colorScheme.primary;
    } else if (widget.highlight) {
      iconColor = Theme.of(context).colorScheme.primary;
    } else {
      iconColor = Colors.white;
    }

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: CustomButton(
          onPressed: widget.onPressed,
          showFocusHighlight: widget.isTv,
          focusNode: widget.focusNode,
          shape: const CircleBorder(),
          child: SizedBox(
            width: box,
            height: box,
            child: widget.iconBuilder != null
                ? widget.iconBuilder!(iconColor, glyph)
                : Icon(
                    widget.icon,
                    color: iconColor,
                    size: glyph,
                    shadows: HotstarPlayerStyle.glyphShadows,
                  ),
          ),
        ),
      ),
    );
  }
}

/// Labelled icon button for the controls row (Sources, Subtitles, Speed, â¦).
/// Activates on tap and on D-pad/keyboard select/enter/space when focused;
/// directional navigation between buttons is handled natively by the
/// enclosing traversal group â this widget never moves focus itself.
class PlayerActionButton extends StatefulWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool highlight;
  final bool isTv;
  final FocusNode? focusNode;

  const PlayerActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.highlight = false,
    this.isTv = false,
    this.focusNode,
  });

  @override
  State<PlayerActionButton> createState() => _PlayerActionButtonState();
}

class _PlayerActionButtonState extends State<PlayerActionButton> {
  bool _hovered = false;
  bool _focused = false;
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final showBg = (widget.highlight || _focused || _pressed) && !_hovered;
    final color = (widget.highlight || _hovered || _focused || _pressed)
        ? Theme.of(context).colorScheme.primary
        : Colors.white;
    final showTvFocusRing = widget.isTv && _focused;

    return Semantics(
      button: true,
      selected: widget.highlight,
      // The visible text supplies the name on the same actionable node.
      child: Focus(
        focusNode: widget.focusNode,
        onFocusChange: (value) => setState(() => _focused = value),
        onKeyEvent: (_, event) =>
            handlePlayerActivationKey(event, widget.onTap),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() {
            _hovered = false;
            _pressed = false;
          }),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              // The outer Focus owns keyboard and remote activation; the
              // inkwell still handles touch and the semantic tap action.
              canRequestFocus: false,
              onTap: widget.onTap,
              onHighlightChanged: _setPressed,
              borderRadius: BorderRadius.circular(8),
              hoverColor: Colors.transparent,
              focusColor: Colors.transparent,
              splashColor: Colors.transparent,
              highlightColor: Colors.transparent,
              child: AnimatedContainer(
                duration: HotstarPlayerStyle.fastMotionDuration,
                constraints: const BoxConstraints(minHeight: 44),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: showBg
                      ? Theme.of(context).colorScheme.primary
                            .withValues(alpha: 0.16)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                  border: showTvFocusRing
                      ? Border.all(
                          color: Theme.of(context).colorScheme.primary,
                          width: 2,
                        )
                      : null,
                  boxShadow: showTvFocusRing
                      ? [
                          BoxShadow(
                            color: Theme.of(context).colorScheme.primary
                                .withValues(alpha: 0.2),
                            blurRadius: 8,
                          ),
                        ]
                      : null,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      widget.icon,
                      color: color,
                      size: 20,
                      shadows: HotstarPlayerStyle.glyphShadows,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      widget.label,
                      style: TextStyle(
                        color: color,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        shadows: HotstarPlayerStyle.glyphShadows,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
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
