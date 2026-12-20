import 'package:flutter/material.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';

class ExpandableText extends StatefulWidget {
  final String text;
  final int maxLines;
  final TextStyle? style;
  final TextAlign? textAlign;

  /// The colour of the show more / show less toggle.
  ///
  /// The accent is right in a card on the page's own background and loud on
  /// artwork, where the words around it are white.
  final Color? toggleColor;

  const ExpandableText({
    super.key,
    required this.text,
    this.maxLines = 4,
    this.style,
    this.textAlign,
    this.toggleColor,
  });

  /// Creates a four-line synopsis preview styled for hero artwork.
  factory ExpandableText.heroStory({
    required String text,
    required ThemeData theme,
  }) {
    final foreground = theme.colorScheme.onSurface;
    return ExpandableText(
      text: text,
      maxLines: 4,
      toggleColor: foreground,
      style: theme.textTheme.bodyLarge?.copyWith(
        color: foreground.withValues(alpha: 0.86),
        height: 1.6,
      ),
    );
  }

  @override
  State<ExpandableText> createState() => _ExpandableTextState();
}

class _ExpandableTextState extends State<ExpandableText> {
  bool _isExpanded = false;

  void _toggle() => setState(() => _isExpanded = !_isExpanded);

  // Keep the overflow probe cached: the story does not need to be laid
  // out again on every parent rebuild. The key must match the text's actual
  // layout inputs, including accessibility settings inherited by Text.
  bool _didExceedMaxLines = false;
  String? _cachedText;
  int? _cachedMaxLines;
  double? _cachedMaxWidth;
  TextStyle? _cachedStyle;
  TextDirection? _cachedTextDirection;
  TextScaler? _cachedTextScaler;
  Locale? _cachedLocale;

  bool _recomputeIfNeeded(
    BoxConstraints constraints, {
    required TextDirection textDirection,
    required TextScaler textScaler,
    required TextStyle style,
    required Locale? locale,
  }) {
    if (_cachedText == widget.text &&
        _cachedMaxLines == widget.maxLines &&
        _cachedMaxWidth == constraints.maxWidth &&
        _cachedStyle == style &&
        _cachedTextDirection == textDirection &&
        _cachedTextScaler == textScaler &&
        _cachedLocale == locale) {
      return _didExceedMaxLines;
    }
    final textPainter = TextPainter(
      text: TextSpan(text: widget.text, style: style),
      maxLines: widget.maxLines,
      ellipsis: '…',
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
    )..layout(maxWidth: constraints.maxWidth);
    _didExceedMaxLines = textPainter.didExceedMaxLines;
    textPainter.dispose();
    _cachedText = widget.text;
    _cachedMaxLines = widget.maxLines;
    _cachedMaxWidth = constraints.maxWidth;
    _cachedStyle = style;
    _cachedTextDirection = textDirection;
    _cachedTextScaler = textScaler;
    _cachedLocale = locale;
    return _didExceedMaxLines;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final textDirection = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final inheritedStyle = DefaultTextStyle.of(context).style
        .merge(widget.style);
    final bold = MediaQuery.boldTextOf(context);
    final letterSpacing = MediaQuery.maybeLetterSpacingOverrideOf(context);
    final wordSpacing = MediaQuery.maybeWordSpacingOverrideOf(context);
    final measuringStyle = bold || letterSpacing != null || wordSpacing != null
        ? inheritedStyle.copyWith(
            fontWeight: bold ? FontWeight.bold : null,
            letterSpacing: letterSpacing,
            wordSpacing: wordSpacing,
          )
        : inheritedStyle;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isTruncated = _recomputeIfNeeded(
          constraints,
          textDirection: textDirection,
          textScaler: textScaler,
          style: measuringStyle,
          locale: locale,
        );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExpandableTextReveal(
              child: Text(
                widget.text,
                maxLines: _isExpanded ? null : widget.maxLines,
                overflow: _isExpanded
                    ? TextOverflow.visible
                    : TextOverflow.ellipsis,
                style: widget.style,
                textAlign: widget.textAlign,
              ),
            ),
            if (isTruncated || _isExpanded) ...[
              const SizedBox(height: 4),
              _StoryToggle(
                color: colorScheme.primary,
                onTap: _toggle,
                child: Text(
                  _isExpanded ? l10n.showLess : l10n.showMore,
                  style: TextStyle(
                    color: widget.toggleColor ?? colorScheme.primary,
                    fontWeight: FontWeight.bold,
                    fontSize: (widget.style?.fontSize ?? 14) * 0.9,
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Shared top-anchored reveal for story text and character biographies.
class ExpandableTextReveal extends StatelessWidget {
  const ExpandableTextReveal({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return AnimatedSize(
      key: const ValueKey<String>('expandable-text-size-transition'),
      duration: const Duration(milliseconds: 240),
      reverseDuration: const Duration(milliseconds: 190),
      curve: Curves.easeOutCubic,
      alignment: AlignmentDirectional.topStart,
      clipBehavior: Clip.hardEdge,
      child: child,
    );
  }
}

// Keep keyboard/D-pad focus local. A shorter synopsis can remove this button;
// a later replacement must not inherit focus from the removed control.
class _StoryToggle extends StatefulWidget {
  const _StoryToggle({
    required this.color,
    required this.onTap,
    required this.child,
  });

  final Color color;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_StoryToggle> createState() => _StoryToggleState();
}

class _StoryToggleState extends State<_StoryToggle> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return FocusableActionDetector(
      mouseCursor: SystemMouseCursors.click,
      onShowFocusHighlight: (value) => setState(() => _focused = value),
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap();
            return null;
          },
        ),
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: _ToggleGlow(
          glow: _focused ? widget.color : null,
          child: widget.child,
        ),
      ),
    );
  }
}

// The localized label drives layout. Paint the glow in its own tight layout
// scope so its focus animation doesn't reflow the entire synopsis.
class _ToggleGlow extends StatefulWidget {
  const _ToggleGlow({required this.glow, required this.child});

  final Color? glow;
  final Widget child;

  @override
  State<_ToggleGlow> createState() => _ToggleGlowState();
}

class _ToggleGlowState extends State<_ToggleGlow> {
  static BoxDecoration _decoration(Color? glow) => BoxDecoration(
    color: glow?.withValues(alpha: 0.22) ?? Colors.transparent,
    borderRadius: BorderRadius.circular(6),
    border: Border.all(color: glow ?? Colors.transparent, width: 2),
    boxShadow: glow == null
        ? null
        : [
            BoxShadow(
              color: glow.withValues(alpha: 0.55),
              blurRadius: 18,
              spreadRadius: 1.5,
            ),
          ],
  );

  static final _idle = _decoration(null);
  bool _fading = false;

  @override
  void didUpdateWidget(_ToggleGlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.glow != widget.glow) _fading = widget.glow == null;
  }

  @override
  Widget build(BuildContext context) {
    final glow = widget.glow;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        // No extra layer or ticker for touch or after the focus fade.
        if (glow != null || _fading)
          Positioned.fill(
            child: RepaintBoundary(
              child: LayoutBuilder(
                builder: (_, _) => TweenAnimationBuilder<Decoration>(
                  tween: DecorationTween(
                    begin: _idle,
                    end: glow == null ? _idle : _decoration(glow),
                  ),
                  duration: const Duration(milliseconds: 150),
                  onEnd: () {
                    if (_fading) setState(() => _fading = false);
                  },
                  builder: (_, frame, _) => DecoratedBox(decoration: frame),
                ),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 3,
          ).add(_idle.padding),
          child: widget.child,
        ),
      ],
    );
  }
}
