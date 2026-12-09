// Ported from Harbor (src/components/poster.tsx: posterPlate, gradient,
// hash; src/components/poster-retry.ts).
// Harbor: Copyright (c) 2026 Harbor, MIT License — see THIRD_PARTY_NOTICES.md.

import 'dart:ui' show Shader;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

/// A poster's own colour while its picture loads: two soft glows over a dark
/// diagonal, their hue taken from the title, so a row that is still loading
/// reads as a row of different things rather than a block of grey.
class PosterPlate extends StatelessWidget {
  const PosterPlate({super.key, required this.seed, this.child});

  /// What the colour is taken from — the title — so a card keeps its colour.
  final String seed;
  final Widget? child;

  /// Harbor's string hash: the same title always gives the same hue.
  static int hueOf(String seed) {
    var h = 0;
    // Native int overflow preserves the low 32 bits, so only the final
    // result needs sign extension. JavaScript numbers need stepwise wrapping.
    if (!kIsWeb) {
      for (var i = 0; i < seed.length; i++) {
        h = h * 31 + seed.codeUnitAt(i);
      }
      return h.toSigned(32).abs() % 360;
    }
    for (var i = 0; i < seed.length; i++) {
      h = (((h << 5).toSigned(32)) - h + seed.codeUnitAt(i)).toSigned(32);
    }
    return h.abs() % 360;
  }

  // At most 360 palettes, regardless of how many titles are displayed.
  static final _decorations = List<_PlateDecoration?>.filled(360, null);

  static _PlateDecoration _decorationFor(int hue) {
    final a = hue.toDouble();
    final b = (a + 140) % 360;
    final c = (a + 60) % 360;
    // Harbor writes these in OKLCH; these HSL values are near enough.
    Color tone(double hue, double saturation, double lightness) =>
        HSLColor.fromAHSL(1, hue, saturation, lightness).toColor();
    final outerTone = tone(b, 0.40, 0.27);
    final innerTone = tone(a, 0.45, 0.40);
    return _PlateDecoration(
      base: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [tone(c, 0.30, 0.15), tone(b, 0.25, 0.07)],
      ),
      outerGlow: RadialGradient(
        center: const Alignment(0.5, 0.5),
        radius: 0.8,
        colors: [outerTone, outerTone.withAlpha(0)],
      ),
      innerGlow: RadialGradient(
        center: const Alignment(-0.5, -0.4),
        radius: 0.8,
        colors: [innerTone, innerTone.withAlpha(0)],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hue = hueOf(seed);
    return DecoratedBox(
      decoration: _decorations[hue] ??= _decorationFor(hue),
      child: child ?? const SizedBox.expand(),
    );
  }
}

/// Composite the base and two highlights in one box painter without adding
/// extra widgets, elements or render boxes for every loading card.
class _PlateDecoration extends Decoration {
  const _PlateDecoration({
    required this.base,
    required this.outerGlow,
    required this.innerGlow,
  });

  final LinearGradient base;
  final RadialGradient outerGlow;
  final RadialGradient innerGlow;

  // Use one size across visible copies of each hue, without retaining its
  // native resources after the last painter goes away.
  static final _recentShaders = Expando<WeakReference<_PlateShaders>>();

  _PlateShaders shadersFor(Rect rect) {
    // Dart can polyfill weak references strongly on older browsers. Keep
    // their shaders painter-local rather than accidentally pinning them.
    final current = kIsWeb ? null : _recentShaders[this]?.target;
    if (current != null && current.rect == rect) return current;
    final created = _PlateShaders(
      rect,
      base.createShader(rect),
      outerGlow.createShader(rect),
      innerGlow.createShader(rect),
      _glowBounds(outerGlow, rect),
      _glowBounds(innerGlow, rect),
    );
    if (!kIsWeb) _recentShaders[this] = WeakReference(created);
    return created;
  }

  static Rect _glowBounds(RadialGradient glow, Rect rect) {
    if (kIsWeb ||
        rect.isEmpty ||
        glow.tileMode != TileMode.clamp ||
        glow.focal != null ||
        glow.transform != null ||
        glow.colors.last.a != 0) {
      return rect;
    }
    // Outside a clamped, transparent outer stop the old pass paints nothing.
    // Pad the same shader radius by one logical pixel for fractional edges.
    return Rect.fromCircle(
      center: glow.center.resolve(null).withinRect(rect),
      radius: glow.radius * rect.shortestSide + 1,
    ).intersect(rect);
  }

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) => _PlatePainter(this);
}

class _PlateShaders {
  const _PlateShaders(
    this.rect,
    this.base,
    this.outer,
    this.inner,
    this.outerBounds,
    this.innerBounds,
  );

  final Rect rect;
  final Shader base;
  final Shader outer;
  final Shader inner;
  final Rect outerBounds;
  final Rect innerBounds;
}

class _PlatePainter extends BoxPainter {
  _PlatePainter(this.decoration);

  final _PlateDecoration decoration;
  final Paint _paint = Paint();
  _PlateShaders? _shaders;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size!;
    var shaders = _shaders;
    if (shaders == null ||
        shaders.rect.width != size.width ||
        shaders.rect.height != size.height) {
      // Local coordinates preserve the gradients while this poster moves.
      _shaders = shaders = decoration.shadersFor(Offset.zero & size);
    }
    final rect = shaders.rect;
    final translated = offset != Offset.zero;
    if (translated) {
      canvas.save();
      canvas.translate(offset.dx, offset.dy);
    }
    canvas.drawRect(rect, _paint..shader = shaders.base);
    canvas.drawRect(shaders.outerBounds, _paint..shader = shaders.outer);
    canvas.drawRect(shaders.innerBounds, _paint..shader = shaders.inner);
    if (translated) canvas.restore();
  }
}

/// When a poster that failed is tried again: after 1.2 s, then twice as long
/// each time, five times; then the address rests for ten minutes before it
/// is asked again. A slow or briefly unreachable image host often answers on
/// a second try, and a card that gives up at once stays blank for the visit.
class PosterRetryPolicy {
  PosterRetryPolicy._();

  static final PosterRetryPolicy instance = PosterRetryPolicy._();

  static const int limit = 5;
  static const Duration base = Duration(milliseconds: 1200);
  static const Duration cooldown = Duration(minutes: 10);
  static const int _maxCooling = 1024;
  static final _retryDelays = List<Duration>.generate(
    limit,
    (retry) => base * (1 << retry),
    growable: false,
  );

  // Store instant values rather than keeping one DateTime per cooled URL.
  final Map<String, int> _cooling = <String, int>{};

  bool isCooling(String url, [DateTime? now]) {
    final until = _cooling[url];
    if (until == null) return false;
    if (until > (now ?? DateTime.now()).microsecondsSinceEpoch) return true;
    _cooling.remove(url);
    return false;
  }

  void cool(String url, [DateTime? now]) {
    final stamp = now ?? DateTime.now();
    // Cooldown entries are ordered by when they were last cooled. Expired
    // URLs need not be seen again to be released, and a prolonged outage
    // cannot grow this history for the lifetime of the app.
    _cooling.remove(url);
    _cooling[url] = stamp.add(cooldown).microsecondsSinceEpoch;
    final stampMicros = stamp.microsecondsSinceEpoch;
    while (_cooling.isNotEmpty) {
      final oldest = _cooling.keys.first;
      if (_cooling.length <= _maxCooling && _cooling[oldest]! > stampMicros) {
        break;
      }
      _cooling.remove(oldest);
    }
  }

  void clear(String url) => _cooling.remove(url);

  /// The wait before retry number [retry] (from 0), or null past the limit.
  Duration? delayFor(int retry) {
    if (retry >= limit) return null;
    // Reuse the fixed wait durations while a row of posters retries.
    return retry < 0 ? base * (1 << retry) : _retryDelays[retry];
  }

  bool canRetry(String url, int retry) =>
      delayFor(retry) != null && !isCooling(url);
}
