import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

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
  Container? _cachedSurface;
  ShimmerSweep? _cachedMotion;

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

    if (MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.reduceMotionOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      _cachedMotion = null;
      return placeholder;
    }

    final highlightColor = Color.alphaBlend(
      colors.primary.withValues(alpha: 0.16),
      baseColor,
    );
    final scroll = (
      Scrollable.maybeOf(context, axis: Axis.horizontal)?.position,
      Scrollable.maybeOf(context, axis: Axis.vertical)?.position,
    );
    final direction = Directionality.maybeOf(context);
    final cached = _cachedMotion;
    if (cached != null &&
        identical(cached.child, placeholder) &&
        cached.baseColor == baseColor &&
        cached.highlightColor == highlightColor &&
        cached._scroll == scroll &&
        cached._direction == direction) {
      return cached;
    }
    return _cachedMotion = ShimmerSweep._(
      baseColor: baseColor,
      highlightColor: highlightColor,
      shape: widget._group == null ? widget.shapeBorder : null,
      direction: direction,
      scroll: scroll,
      child: placeholder,
    );
  }
}

/// Paints a silhouette using the same view-wide sweep as its neighbors.
class ShimmerSweep extends SingleChildRenderObjectWidget {
  const ShimmerSweep._({
    required this.baseColor,
    required this.highlightColor,
    required ShapeBorder? shape,
    required TextDirection? direction,
    required (ScrollPosition?, ScrollPosition?) scroll,
    required super.child,
  }) : _shape = shape,
       _direction = direction,
       _scroll = scroll;

  /// Whether the shared clock is scheduling a frame in widget tests.
  @visibleForTesting
  static bool get debugHasFrameCallback =>
      _ShimmerClock.instance._ticker?.isTicking ?? false;

  final Color baseColor;
  final Color highlightColor;
  final ShapeBorder? _shape;
  final TextDirection? _direction;
  final (ScrollPosition?, ScrollPosition?) _scroll;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderShimmerSweep(this);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderShimmerSweep renderObject,
  ) => renderObject.update(this);
}

// There is only one scheduler callback, even when cards, labels, and rails
// paint independently. No ticker (or lifecycle observer) is kept running
// when the last visible skeleton goes away.
class _ShimmerClock with WidgetsBindingObserver {
  static final instance = _ShimmerClock();
  static const _periodMicros = 1500 * 1000;

  final _visible = <_RenderShimmerSweep>{};
  final _scrollWakes = <ScrollPosition, _ShimmerScrollWake>{};
  Ticker? _ticker;
  bool _observe = false;
  double phase = 0;

  bool get canAnimate => switch (WidgetsBinding.instance.lifecycleState) {
    null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
    _ => false,
  };

  void show(_RenderShimmerSweep source) {
    if (_visible.add(source)) _sync();
  }

  void hide(_RenderShimmerSweep source) {
    if (_visible.remove(source)) _sync();
  }

  void _sync() {
    final hasVisible = _visible.isNotEmpty;
    if (hasVisible != _observe) {
      _observe = hasVisible;
      if (_observe) {
        WidgetsBinding.instance.addObserver(this);
      } else {
        WidgetsBinding.instance.removeObserver(this);
      }
    }
    if (!hasVisible || !canAnimate) {
      _ticker?.dispose();
      _ticker = null;
      phase = 0;
      return;
    }
    if (_ticker != null) return;
    _ticker = Ticker(_tick, debugLabel: 'Shared loading skeletons')..start();
  }

  void _tick(Duration elapsed) {
    phase = (elapsed.inMicroseconds % _periodMicros) / _periodMicros;
    _visible.removeWhere((source) {
      // Offstage and retained sliver children don't necessarily get another
      // paint to unregister themselves. Dirty once so a returning cached
      // child can rejoin, then stop asking it for frames.
      source.markNeedsPaint();
      return !source._isPaintedByAncestors;
    });
    if (_visible.isEmpty) _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _sync();
    for (final source in _visible) {
      source.markNeedsPaint();
    }
  }

  void watchScroll(ScrollPosition? position, _RenderShimmerSweep source) {
    if (position == null) return;
    _scrollWakes
        .putIfAbsent(position, () => _ShimmerScrollWake(position))
        .sources
        .add(source);
  }

  void unwatchScroll(ScrollPosition? position, _RenderShimmerSweep source) {
    final wake = _scrollWakes[position];
    if (wake == null || !wake.sources.remove(source)) return;
    if (wake.sources.isEmpty) {
      wake.dispose();
      _scrollWakes.remove(position);
    }
  }
}

class _ShimmerScrollWake {
  _ShimmerScrollWake(this.position) {
    position.addListener(_onScroll);
  }

  final ScrollPosition position;
  final sources = <_RenderShimmerSweep>{};

  void _onScroll() {
    for (final source in sources) {
      source.markNeedsPaint();
    }
  }

  void dispose() => position.removeListener(_onScroll);
}

class _RenderShimmerSweep extends RenderProxyBox {
  _RenderShimmerSweep(this._spec) {
    _setColors();
  }

  // Scratch data is used synchronously, before any child painting.
  static final _path = <RenderObject>[];
  static final _transform = Matrix4.identity();
  static const _stops = <double>[0, .5, 1];
  static final _clock = _ShimmerClock.instance;

  ShimmerSweep _spec;
  final _paint = Paint();
  final _mask = LayerHandle<ShaderMaskLayer>();
  late List<Color> _colors;
  ui.Path? _outline;
  Size? _outlineSize;
  bool _watchingScroll = false;
  double _bandStart = 0;
  double _bandEnd = 0;
  double _localX = 0;
  double _localY = 0;

  bool get _useMask =>
      _spec._shape == null ||
      _spec.baseColor.a != 1 ||
      switch (_spec._shape) {
        OutlinedBorder(:final side) => side.style != BorderStyle.none,
        _ => false,
      };

  @override
  bool get alwaysNeedsCompositing => _useMask && child != null;

  void _setColors() {
    _colors = [_spec.baseColor, _spec.highlightColor, _spec.baseColor];
  }

  void update(ShimmerSweep value) {
    final oldMask = _useMask;
    final old = _spec;
    final wasWatching = _watchingScroll;
    if (wasWatching && old._scroll != value._scroll) _watchScroll(false);
    _spec = value;
    if (wasWatching && old._scroll != value._scroll) _watchScroll(true);
    if (old.baseColor != value.baseColor ||
        old.highlightColor != value.highlightColor) {
      _setColors();
    }
    if (old._shape != value._shape || old._direction != value._direction) {
      _outline = null;
    }
    if (oldMask != _useMask) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  void _watchScroll(bool watch) {
    if (_watchingScroll == watch) return;
    _watchingScroll = watch;
    final (horizontal, vertical) = _spec._scroll;
    if (watch) {
      _clock.watchScroll(horizontal, this);
      _clock.watchScroll(vertical, this);
    } else {
      _clock.unwatchScroll(horizontal, this);
      _clock.unwatchScroll(vertical, this);
    }
  }

  bool get _isPaintedByAncestors {
    RenderObject child = this;
    for (var parent = child.parent; parent != null; parent = child.parent) {
      if (!parent.paintsChild(child)) return false;
      child = parent;
    }
    return attached;
  }

  @override
  void detach() {
    _watchScroll(false);
    _clock.hide(this);
    _mask.layer = null;
    super.detach();
  }

  @override
  void dispose() {
    _mask.layer = null;
    super.dispose();
  }

  // Read the real paint transform, not the widget index or an LTR/RTL
  // caption's local origin. Adjacent cards see different slices of one
  // field, and a scrolled or scaled card stays aligned with its neighbor.
  // The root RenderView itself applies DPR; our field is in logical pixels.
  bool _findBand() {
    if (size.isEmpty) return false;
    final path = _path;
    try {
      RenderObject node = this;
      path.add(node);
      for (var parent = node.parent; parent != null; parent = node.parent) {
        if (!parent.paintsChild(node)) return false;
        path.add(parent);
        node = parent;
      }
      if (node is! RenderView || node.size.isEmpty) return false;
      var clip = Offset.zero & node.size;
      final matrix = _transform..setIdentity();
      for (var index = path.length - 2; index > 0; index--) {
        final parent = path[index];
        final child = path[index - 1];
        if (parent is RenderAbstractViewport) {
          final bounds = parent.describeApproximatePaintClip(child);
          if (bounds != null) {
            clip = clip.intersect(MatrixUtils.transformRect(matrix, bounds));
          }
        }
        parent.applyPaintTransform(child, matrix);
      }
      final visible = clip.intersect(
        MatrixUtils.transformRect(matrix, Offset.zero & size),
      );
      if (!visible.isFinite || visible.isEmpty) return false;

      final viewWidth = node.size.width;
      final halfBand = viewWidth * .19;
      final center = (viewWidth + 2 * halfBand) * _clock.phase - halfBand;
      _bandStart = center - halfBand;
      _bandEnd = center + halfBand;
      if (_bandStart >= visible.right || _bandEnd <= visible.left) {
        _localX = _localY = 0;
        return true;
      }

      // Project the sweep onto local axes (including when a transition scales
      // or rotates the page). Store the endpoints as scalars until painting.
      final x = matrix.entry(0, 0);
      final y = matrix.entry(0, 1);
      final magnitude = x * x + y * y;
      if (!magnitude.isFinite || magnitude <= 0) {
        _localX = _localY = 0;
        return true;
      }
      _bandStart -= matrix.entry(0, 3);
      _bandEnd -= matrix.entry(0, 3);
      _localX = x / magnitude;
      _localY = y / magnitude;
      return true;
    } finally {
      path.clear();
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final visible = _findBand();
    _watchScroll(!visible);
    if (visible) {
      _clock.show(this);
    } else {
      _clock.hide(this);
    }

    // Most silhouettes are flat ShapeBorders. Paint their fill directly
    // rather than adding one compositing mask/offscreen pass per card part.
    // Only composite existing grouped silhouettes or authored outlines.
    if (!visible || !_clock.canAnimate || (_localX == 0 && _localY == 0)) {
      _mask.layer = null;
      super.paint(context, offset);
      return;
    }
    final start = Offset(_bandStart * _localX, _bandStart * _localY);
    final end = Offset(_bandEnd * _localX, _bandEnd * _localY);
    if (_useMask) {
      final layer = _mask.layer ??= ShaderMaskLayer();
      layer
        ..shader = ui.Gradient.linear(start, end, _colors, _stops)
        ..maskRect = offset & size
        ..blendMode = BlendMode.srcIn;
      context.pushLayer(layer, super.paint, offset);
      return;
    }

    final shape = _spec._shape!;
    final canvas = context.canvas;
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    _paint.shader = ui.Gradient.linear(start, end, _colors, _stops);
    final rect = Offset.zero & size;
    if (shape.preferPaintInterior) {
      shape.paintInterior(
        canvas,
        rect,
        _paint,
        textDirection: _spec._direction,
      );
    } else {
      if (_outlineSize != size) {
        _outline = null;
        _outlineSize = size;
      }
      canvas.drawPath(
        _outline ??= shape.getOuterPath(rect, textDirection: _spec._direction),
        _paint,
      );
    }
    _paint.shader = null;
    canvas.restore();
  }
}
