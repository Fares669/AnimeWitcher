import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

/// Paint only the visible part of a clamped hero scrim. The shader still
/// receives the original complete rectangle, including its transparent area.
class BoundedLinearScrimDecoration extends BoxDecoration {
  const BoundedLinearScrimDecoration(LinearGradient gradient)
    : _linear = gradient, super(gradient: gradient);

  final LinearGradient _linear;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) {
    final stops = _linear.stops;
    final colors = _linear.colors;
    if (kIsWeb || _linear.transform != null ||
        _linear.tileMode != TileMode.clamp || stops == null ||
        stops.length != colors.length || stops.length < 2) {
      return super.createBoxPainter(onChanged);
    }
    double previous = 0;
    for (final stop in stops) {
      if (!stop.isFinite || stop < previous || stop > 1) {
        return super.createBoxPainter(onChanged);
      }
      previous = stop;
    }
    // A pair of completely transparent stops defines a transparent prefix.
    if (_linear.begin == Alignment.topCenter &&
        _linear.end == Alignment.bottomCenter &&
        colors[0] == Colors.transparent && colors[1] == Colors.transparent &&
        stops[1] > 0 && stops[1] < 1) {
      return _BoundedScrimPainter(_linear, vertical: true, boundary: stops[1]);
    }
    // The clamped last transparent stop leaves the directional trailing
    // part unpainted. Resolve start/end from the actual paint context.
    if (_linear.begin == AlignmentDirectional.centerStart &&
        _linear.end == AlignmentDirectional.centerEnd &&
        colors.last == Colors.transparent && stops.last > 0 && stops.last < 1) {
      return _BoundedScrimPainter(_linear, vertical: false, boundary: stops.last);
    }
    return super.createBoxPainter(onChanged);
  }
}

class _BoundedScrimPainter extends BoxPainter {
  _BoundedScrimPainter(this.gradient, {required this.vertical, required this.boundary});

  final LinearGradient gradient;
  final bool vertical;
  final double boundary;
  final Paint _paint = Paint();
  Rect? _shaderRect;
  TextDirection? _shaderDirection;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final rect = offset & configuration.size!;
    final direction = configuration.textDirection;
    if (_shaderRect != rect || _shaderDirection != direction) {
      _paint.shader = gradient.createShader(rect, textDirection: direction);
      _shaderRect = rect;
      _shaderDirection = direction;
    }
    var visible = rect;
    final dpr = configuration.devicePixelRatio;
    if (rect.isFinite && !rect.isEmpty && dpr != null && dpr.isFinite && dpr > 0) {
      // Leave a transparent margin around the gradient stop. The draw edge
      // cannot touch visible pixels, even at fractional device coordinates.
      final pad = math.max(4.0, 4 / dpr);
      if (vertical) {
        visible = Rect.fromLTRB(rect.left, math.max(rect.top, rect.top + rect.height * boundary - pad), rect.right, rect.bottom);
      } else if (direction == TextDirection.ltr) {
        visible = Rect.fromLTRB(rect.left, rect.top, math.min(rect.right, rect.left + rect.width * boundary + pad), rect.bottom);
      } else if (direction == TextDirection.rtl) {
        visible = Rect.fromLTRB(math.max(rect.left, rect.right - rect.width * boundary - pad), rect.top, rect.right, rect.bottom);
      }
    }
    canvas.drawRect(visible, _paint);
  }
}
