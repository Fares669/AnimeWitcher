import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shimmer/shimmer.dart';

class ShimmerPlaceholder extends StatefulWidget {
  final double? width;
  final double? height;
  final ShapeBorder shapeBorder;
  final Widget? _group;

  /// One bounded, theme-aware sweep over an entire static silhouette group.
  const ShimmerPlaceholder.group({super.key, required Widget child})
    : _group = child,
      width = null,
      height = null,
      shapeBorder = const RoundedRectangleBorder();

  ShimmerPlaceholder({
    super.key,
    this.width,
    this.height,
    double borderRadius = 0,
    ShapeBorder shapeBorder = const RoundedRectangleBorder(),
  }) : _group = null,
       shapeBorder = borderRadius > 0
           ? RoundedRectangleBorder(
               borderRadius: BorderRadius.all(Radius.circular(borderRadius)),
             )
           : shapeBorder;

  ShimmerPlaceholder.rectangular({
    super.key,
    this.width,
    this.height,
    double borderRadius = 0,
  }) : _group = null,
       shapeBorder = RoundedRectangleBorder(
         borderRadius: BorderRadius.all(Radius.circular(borderRadius)),
       );

  const ShimmerPlaceholder.circular({super.key, this.width, this.height})
    : _group = null,
      shapeBorder = const CircleBorder();

  @override
  State<ShimmerPlaceholder> createState() => _ShimmerPlaceholderState();
}

class _ShimmerPlaceholderState extends State<ShimmerPlaceholder> {
  static const _motionBudget = Duration(seconds: 3);
  Timer? _stop;
  bool _motionFinished = false;
  late bool _reduceMotion;
  Container? _cachedSurface;
  Shimmer? _cachedMotion;
  Color? _motionAccent;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion) {
      _stop?.cancel();
      _stop = null;
    } else if (!_motionFinished) {
      _stop ??= Timer(_motionBudget, () {
        setState(() => _motionFinished = true);
      });
    }
  }

  @override
  void dispose() {
    _stop?.cancel();
    super.dispose();
  }

  Widget _surfaceFor(Color color) {
    final cached = _cachedSurface;
    final width = widget.width;
    final height = widget.height;
    final shape = widget.shapeBorder;
    if (cached != null) {
      final decoration = cached.decoration as ShapeDecoration;
      final constraints = cached.constraints;
      // This container only receives width/height, so each explicit
      // dimension is a tight constraint and each omitted one stays loose.
      final oldWidth = constraints != null && constraints.hasTightWidth
          ? constraints.minWidth
          : null;
      final oldHeight = constraints != null && constraints.hasTightHeight
          ? constraints.minHeight
          : null;
      if (decoration.color == color &&
          decoration.shape == shape &&
          oldWidth == width &&
          oldHeight == height) {
        return cached;
      }
    }
    return _cachedSurface = Container(
      width: width,
      height: height,
      decoration: ShapeDecoration(color: color, shape: shape),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final baseColor = colors.surfaceContainerHighest;
    final placeholder = widget._group ?? _surfaceFor(baseColor);

    // Long waits keep the same skeleton geometry but stop asking the engine
    // to repaint every frame. Removing Shimmer also drops its shader layer.
    if (_motionFinished || _reduceMotion) {
      _cachedMotion = null;
      _motionAccent = null;
      return placeholder;
    }
    final accent = colors.primary;
    final cached = _cachedMotion;
    // The animation's own ticker still updates its shader; a parent refresh
    // with an unchanged surface and palette need not rebuild the wrapper.
    if (cached != null &&
        identical(cached.child, placeholder) &&
        cached.gradient.colors.first == baseColor &&
        _motionAccent == accent) {
      return cached;
    }
    _motionAccent = accent;
    return _cachedMotion = Shimmer.fromColors(
      baseColor: baseColor,
      highlightColor: Color.alphaBlend(
        accent.withValues(alpha: 0.16),
        baseColor,
      ),
      child: placeholder,
    );
  }
}
