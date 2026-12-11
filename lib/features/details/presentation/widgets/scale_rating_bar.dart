import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';

/// 1–10 star bar matching APK `ScaleRatingBar`: filled/empty gold stars.
/// Leftmost star is 1 and rightmost is 10 even on an RTL page. Only the
/// tapped (or newly selected) star bounces.
class ScaleRatingBar extends StatefulWidget {
  const ScaleRatingBar({
    super.key,
    required this.rating,
    this.onChanged,
    this.enabled = true,
    this.starSize = 28,
    this.itemCount = 10,
    this.scorePicker = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 2),
  });

  /// Use labeled full-size targets in an editable dialog. Compact summary
  /// bars retain their original single line.
  final bool scorePicker;
  final int rating;
  final ValueChanged<int>? onChanged;
  final bool enabled;
  final double starSize;
  final int itemCount;
  final EdgeInsets padding;

  @override
  State<ScaleRatingBar> createState() => _ScaleRatingBarState();
}

class _ScaleRatingBarState extends State<ScaleRatingBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _bounce;
  late final Animation<double> _scale;
  int? _pulseIndex;
  bool _reduceMotion = false;

  /// The star the pointer is over, if any.
  ///
  /// Hovering fills up to it, so a viewer sees the score they are about to
  /// leave before committing to it — the same way the bar reads after they
  /// have chosen.
  int? _hoverIndex;

  @override
  void initState() {
    super.initState();
    _bounce = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );
    _scale = Tween<double>(
      begin: 1,
      end: 1.28,
    ).animate(CurvedAnimation(parent: _bounce, curve: Curves.elasticOut));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion && _bounce.isAnimating) _bounce.stop();
  }

  @override
  void didUpdateWidget(covariant ScaleRatingBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled ||
        widget.onChanged == null ||
        (_hoverIndex ?? 0) > widget.itemCount) {
      _hoverIndex = null;
    }
    if (!_reduceMotion &&
        oldWidget.rating != widget.rating &&
        widget.rating > 0 &&
        (_pulseIndex != widget.rating || !_bounce.isAnimating)) {
      _pulseIndex = widget.rating;
      _bounce.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _bounce.dispose();
    super.dispose();
  }

  void _select(int value) {
    if (!mounted || !widget.enabled || widget.onChanged == null) return;
    if (!_reduceMotion) {
      setState(() => _pulseIndex = value);
      _bounce.forward(from: 0);
    }
    widget.onChanged!(value);
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.scorePicker ? Theme.of(context).colorScheme : null;
    final gold = palette?.brightness == Brightness.light
        ? palette!.onPrimaryFixedVariant
        : AppTheme.animeWitcherAccent;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: _buildChoices(gold),
    );
  }

  Widget _buildChoices(Color gold) {
    final children = [
      for (var index = 1; index <= widget.itemCount; index++)
        _StarButton(
          index: index,
          filled: index <= (_hoverIndex ?? widget.rating),
          selected: index == widget.rating,
          numbered: widget.scorePicker,
          previewing: _hoverIndex != null,
          animation: index == _pulseIndex && !_reduceMotion ? _bounce : null,
          scale: _scale,
          size: widget.starSize,
          color: gold,
          enabled: widget.enabled && widget.onChanged != null,
          padding: widget.padding,
          onPressed: () => _select(index),
          onHover: (hovering) {
            if (!mounted || !widget.enabled || widget.onChanged == null) return;
            setState(() => _hoverIndex = hovering ? index : null);
          },
        ),
    ];
    if (widget.scorePicker) {
      // Ten 48pt targets cannot fit in a single row on a phone. Keep a
      // predictable five-column grid, wrapping further only on tiny windows.
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: 5 * kMinInteractiveDimension,
          ),
          child: Wrap(alignment: WrapAlignment.center, children: children),
        ),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      textDirection: TextDirection.ltr,
      children: children,
    );
  }
}

class _StarButton extends StatelessWidget {
  const _StarButton({
    required this.index,
    required this.filled,
    required this.previewing,
    required this.numbered,
    required this.selected,
    required this.animation,
    required this.scale,
    required this.size,
    required this.color,
    required this.enabled,
    required this.padding,
    required this.onPressed,
    required this.onHover,
  });

  final int index;
  final bool filled;

  /// Whether the fill is a hover preview rather than the score on record.
  final bool previewing;

  final bool numbered;
  final bool selected;
  final AnimationController? animation;
  final Animation<double> scale;
  final double size;
  final Color color;
  final bool enabled;
  final EdgeInsets padding;
  final VoidCallback onPressed;
  final ValueChanged<bool> onHover;

  @override
  Widget build(BuildContext context) {
    final icon = filled ? Icons.star_rounded : Icons.star_border_rounded;
    final glyph = Icon(
      icon,
      size: size,
      color: filled
          ? (previewing ? color.withValues(alpha: 0.75) : color)
          : numbered
          ? Theme.of(context).colorScheme.onSurfaceVariant
          : color.withValues(alpha: 0.38),
    );
    final bounce = animation;
    final star = bounce == null
        ? glyph
        : AnimatedBuilder(
            animation: bounce,
            child: glyph,
            builder: (context, child) => Transform.scale(
              scale: bounce.isAnimating ? scale.value : 1,
              child: child,
            ),
          );
    final child = numbered
        ? ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: kMinInteractiveDimension,
            ),
            child: SizedBox(
              width: kMinInteractiveDimension,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  star,
                  ExcludeSemantics(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '$index',
                        maxLines: 1,
                        softWrap: false,
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          )
        : Padding(padding: padding, child: star);
    return Semantics(
      button: enabled,
      selected: selected,
      label: '$index',
      child: InkWell(
        onTap: enabled ? onPressed : null,
        onHover: onHover,
        customBorder: const CircleBorder(),
        child: child,
      ),
    );
  }
}
