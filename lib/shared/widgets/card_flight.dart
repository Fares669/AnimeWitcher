import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import 'interface_effects_scope.dart';

/// Opt-in source recovery for one surviving shelf. The shelf owns this
/// registry; only running flights register, never an inventory of idle cards.
class CardFlightSourceRegistry {
  /// Check the whole current shelf, including entries that are not mounted.
  CardFlightSourceRegistry(this._hasUniqueSource, {this._isCurrentScope});

  final bool Function(Object) _hasUniqueSource;
  final bool Function()? _isCurrentScope;
  Set<_SourceWatch>? _watches;
  bool _disposed = false;

  _SourceWatch _watch(Object identity, CardFlight flight) {
    final watch = _SourceWatch(
      WeakReference(this),
      identity,
      flight,
      canRecover: !_disposed && _hasUniqueSource(identity),
    );
    if (!_disposed) (_watches ??= <_SourceWatch>{}).add(watch);
    return watch;
  }

  void _mounted(_OriginOpacity source, Object identity) {
    final watches = _watches;
    if (watches == null) return;
    for (final watch in watches) {
      if (watch.canRecover && watch.identity == identity) {
        watch._candidate = WeakReference(source);
      }
    }
  }

  void _unbind(_OriginOpacity source) {
    final watches = _watches;
    if (watches == null) return;
    for (final watch in watches) {
      if (identical(watch.flight._source, source)) watch.flight._box = null;
      if (identical(watch._candidate?.target, source)) watch._candidate = null;
    }
  }

  void _remove(_SourceWatch watch) {
    final watches = _watches;
    if (watches == null) return;
    watches.remove(watch);
    if (watches.isEmpty) _watches = null;
  }

  void dispose() {
    _disposed = true;
    final watches = _watches;
    _watches = null;
    if (watches == null) return;
    for (final watch in watches) {
      final source = watch.flight._source;
      watch.flight._box = null;
      if (source is _OriginOpacity && identical(source._registry, this)) {
        source._releaseBorrow();
      }
    }
  }
}

class _SourceWatch {
  _SourceWatch(
    this._registry,
    this.identity,
    this.flight, {
    required this.canRecover,
  });

  final WeakReference<CardFlightSourceRegistry> _registry;
  final Object identity;
  CardFlight flight;
  final bool canRecover;
  WeakReference<_OriginOpacity>? _candidate;

  void resolve() {
    final registry = _registry.target;
    if (registry == null || registry._disposed) return;
    // The list may be identical across accounts. A canceled swipe may
    // already have adopted its source, so check before the attached fast path.
    if (registry._isCurrentScope?.call() == false) {
      registry.dispose();
      return;
    }
    if (!canRecover || flight._source?.attached == true) return;
    final candidateRef = _candidate;
    final candidate = candidateRef?.target;
    if (candidate != null &&
        candidate.attached &&
        identical(candidate._registry, registry) &&
        candidate._identity == identity &&
        registry._hasUniqueSource(identity)) {
      flight._box = candidateRef;
    }
  }

  void close() => _registry.target?._remove(this);
}

/// A passive paint boundary for one tappable card. There is no controller,
/// listener, or opacity layer on any idle card. Its route borrows it only
/// during a flight and holds no strong reference to this subtree.
class CardFlightSource extends SingleChildRenderObjectWidget {
  const CardFlightSource({
    super.key,
    this.registry,
    this.identity,
    required super.child,
  });

  CardFlightSource.builder({super.key, required WidgetBuilder builder})
    : registry = null,
      identity = null,
      super(child: Builder(builder: builder));

  final CardFlightSourceRegistry? registry;
  final Object? identity;

  void _configure(BuildContext context, _OriginOpacity origin) {
    origin
      ..bind(registry, identity)
      ..pressEnabled =
          InterfaceEffectsScope.watchCardFlightEnabled(context) &&
          MediaQuery.maybeDisableAnimationsOf(context) != true;
  }

  @override
  RenderOpacity createRenderObject(BuildContext context) {
    final origin = _OriginOpacity();
    _configure(context, origin);
    return origin;
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderOpacity renderObject,
  ) => _configure(context, renderObject as _OriginOpacity);
}

// RenderOpacity already skips paint and semantics at zero, and updates just
// the composited layer between fractional values. At 1 we don't need a layer
// either: this is the long-lived state for an entire list of source cards.
class _FlightOpacity extends RenderOpacity {
  _FlightOpacity({super.opacity});

  @override
  bool get alwaysNeedsCompositing =>
      opacity < 1 && super.alwaysNeedsCompositing;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      opacity > 0 && super.hitTest(result, position: position);
}

// Preserve the tapped frame on entry (including its original ink). On
// return, let a late image or progress update repaint the borrowed face.
class _FlightOwner {
  WeakReference<_RenderLiftedCard>? face;
  bool returning = false;
  Rect? projectedFace;

  void refresh() {
    if (returning) face?.target?.markNeedsPaint();
  }
}

// Only a finger-down card owns this short-lived pose. One frame callback
// drives a retained transform; there is no controller, ticker or matrix pair
// on idle cards. The route takes over on its first paintable frame.
class _Press {
  _Press(this.host, PointerDownEvent down)
    : pointer = down.pointer,
      position = down.position,
      _downUs = down.timeStamp.inMicroseconds;

  final _OriginOpacity host;
  int? pointer;
  Offset position;
  int? frame;
  int? _start;
  int _downUs;
  double _from = 1;
  double scale = 1;
  double speed = 0;
  late final Matrix4 _a = Matrix4.identity();
  late final Matrix4 _b = Matrix4.identity();
  late final FrameCallback _callback = _tick;

  void schedule() =>
      frame ??= SchedulerBinding.instance.scheduleFrameCallback(_callback);

  void start(int? id, PointerEvent event) {
    pointer = id;
    position = event.position;
    _downUs = event.timeStamp.inMicroseconds;
    _from = scale;
    _start = null;
    schedule();
  }

  void _tick(Duration now) {
    frame = null;
    if (!host.attached || SemanticsBinding.instance.disableAnimations) {
      host._stopPress();
      return;
    }
    if (_start == null) {
      // Count the time to the first vsync, not an extra frame at 100%.
      // Some embedders and synthetic events use unrelated clocks. In that
      // case a missing/stale timestamp must not jump straight to 97%.
      final first = SchedulerBinding.instance.currentSystemFrameTimeStamp;
      final age = first.inMicroseconds - _downUs;
      final timed = pointer != null && _downUs > 0 && age > 0 && age <= 80000;
      _start = now.inMicroseconds - (timed ? age : 0);
    }
    final elapsed = now.inMicroseconds - _start!;
    final t = (elapsed / 80000).clamp(0.0, 1.0);
    if (t == 1 && pointer == null) {
      host._stopPress();
      return;
    }
    if (t > 0) {
      final delta = (pointer == null ? 1.0 : .97) - _from;
      final wasIdle = scale == 1;
      scale = _from + delta * t * t * (3 - 2 * t);
      speed = delta * 6 * t * (1 - t) / .08;
      if (wasIdle) {
        host._pressBoundaryChanged();
      } else {
        host.markNeedsCompositedLayerUpdate();
        host.markNeedsSemanticsUpdate();
      }
    }
    if (t < 1) schedule();
  }

  void transform(Matrix4 matrix) {
    final size = host.size;
    final shift = (1 - scale) * .5;
    matrix
      ..translateByDouble(size.width * shift, size.height * shift, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  void update(TransformLayer layer) {
    final matrix = identical(layer.transform, _a) ? _b : _a;
    transform(matrix..setIdentity());
    layer.transform = matrix;
  }
}

class _OriginOpacity extends _FlightOpacity {
  _Press? _press;
  bool _enabled = true;

  set pressEnabled(bool enabled) {
    _enabled = enabled;
    if (!enabled) _stopPress();
  }

  void _pressBoundaryChanged() {
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  void _stopPress() {
    final press = _press;
    if (press == null) return;
    _press = null;
    final id = press.frame;
    if (id != null) SchedulerBinding.instance.cancelFrameCallbackWithId(id);
    if (press.scale != 1) _pressBoundaryChanged();
  }

  // Observe the existing hit path. Never join the gesture arena or prevent
  // a child tap, scroll, long press, or platform gesture from winning it.
  @override
  void handleEvent(PointerEvent event, covariant BoxHitTestEntry entry) {
    super.handleEvent(event, entry);
    final press = _press;
    if (event is PointerDownEvent) {
      if (!_enabled ||
          activeFlight != null ||
          press?.pointer != null ||
          event.buttons != kPrimaryButton ||
          SemanticsBinding.instance.disableAnimations) {
        return;
      }
      if (press == null) {
        _press = _Press(this, event)..schedule();
      } else {
        press.start(event.pointer, event);
      }
    } else if (press != null &&
        event.pointer == press.pointer &&
        (event is PointerUpEvent ||
            event is PointerCancelEvent ||
            event is PointerMoveEvent &&
                (event.position - press.position).distanceSquared >
                    kTouchSlop * kTouchSlop)) {
      if (press.scale == 1) {
        _stopPress();
      } else {
        press.start(null, event);
      }
    }
  }

  @override
  bool get alwaysNeedsCompositing =>
      (_press?.scale ?? 1) != 1 || super.alwaysNeedsCompositing;

  // The origin itself only ever switches between hidden and fully opaque.
  // Its sole temporary composited layer is the touch-down transform.
  @override
  OffsetLayer updateCompositedLayer({required OffsetLayer? oldLayer}) {
    final layer = oldLayer as TransformLayer? ?? TransformLayer();
    _press!.update(layer);
    return layer;
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    _press?.transform(transform);
  }

  _FlightOwner? activeFlight;
  CardFlightSourceRegistry? _registry;
  Object? _identity;
  int _binding = 0;

  void bind(CardFlightSourceRegistry? registry, Object? identity) {
    if (identical(registry, _registry) && identity == _identity) return;
    _stopPress();
    _registry?._unbind(this);
    _releaseBorrow();
    _binding++;
    _registry = registry;
    _identity = identity;
    if (attached && identity != null) registry?._mounted(this, identity);
  }

  void _releaseBorrow() {
    final previousFlight = activeFlight;
    if (previousFlight == null) return;
    activeFlight = null;
    opacity = 1;
    previousFlight.refresh();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    final identity = _identity;
    if (identity != null) _registry?._mounted(this, identity);
  }

  _SourceWatch? watch(CardFlight flight) {
    final identity = _identity;
    return identity == null ? null : _registry?._watch(identity, flight);
  }

  @override
  void markNeedsPaint() {
    super.markNeedsPaint();
    activeFlight?.refresh();
  }

  // If a keyed card moves while covered, never leave it faded on reattach.
  @override
  void detach() {
    _stopPress();
    super.detach();
    activeFlight = null;
    opacity = 1;
  }
}

// This leaf borrows only the selected source's existing paint subtree. It
// never lays out, reparents, hit tests or duplicates the card's widgets.
// The source skips that child while lent, so a retained child layer can
// only have one paint parent at any time. No bitmap or video is captured.
class _LiftedCard extends LeafRenderObjectWidget {
  const _LiftedCard(this.source, this.token)
    : super(key: const ValueKey('card-flight-lift'));

  final CardFlight source;
  final _FlightOwner token;

  @override
  RenderBox createRenderObject(BuildContext context) =>
      _RenderLiftedCard(source, token);
}

class _RenderLiftedCard extends RenderBox {
  _RenderLiftedCard(this.source, this.token);

  final CardFlight source;
  final _FlightOwner token;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    token.face = WeakReference(this);
  }

  @override
  void detach() {
    if (token.face?.target == this) token.face = null;
    super.detach();
  }

  // Reuse the selected face while it moves, without blending it into the
  // list. This boundary exists only for the short hand-off near the card.
  @override
  bool get isRepaintBoundary => true;

  @override
  void performLayout() => size = constraints.biggest;

  @override
  void paint(PaintingContext context, Offset offset) {
    final box = source._source;
    if (box is! _OriginOpacity || !box.attached || box.activeFlight != token) {
      return;
    }
    final face = box.child;
    if (face == null || !face.attached || !face.hasSize) return;
    final live = face.size;
    if (live == size) {
      context.paintChild(face, offset);
      return;
    }
    // Layout updated the artwork after this pose was sampled. The outer
    // projection already covers the target using the previous size. Replace
    // that scale, rather than multiplying two covers across aspect changes.
    final target = token.projectedFace;
    if (target == null || target.isEmpty || live.isEmpty || size.isEmpty) {
      return;
    }
    final prior = math.max(
      target.width / size.width,
      target.height / size.height,
    );
    final current = math.max(
      target.width / live.width,
      target.height / live.height,
    );
    final scale = current / prior;
    final transform = Matrix4.identity()
      ..translateByDouble(
        (size.width - live.width * scale) / 2,
        (size.height - live.height * scale) / 2,
        0,
        1,
      )
      ..scaleByDouble(scale, scale, 1, 1);
    context.pushTransform(
      face.needsCompositing,
      offset,
      transform,
      (context, offset) => context.paintChild(face, offset),
    );
  }
}

// Navigator still owns the ticker. Publish its resolved pose only after the
// route has sampled the live source, release and redirect for this same tick.
// Listening to animation.value first would use stale or incomplete geometry.
class _FlightSignal extends ChangeNotifier {
  final clip = ValueNotifier<RRect?>(null);
  double x = 0, y = 0, scale = 1, opacity = 1;
  double liftX = 0, liftY = 0, liftScale = 1;

  void present(RRect? next) {
    if (clip.value == null && next == null) return;
    clip.value = next;
    notifyListeners();
  }

  @override
  void dispose() {
    clip.dispose();
    super.dispose();
  }
}

mixin _ObserveFlight on RenderObject {
  _FlightSignal get signal;
  void readFrame();

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    signal.addListener(readFrame);
    readFrame();
  }

  @override
  void detach() {
    signal.removeListener(readFrame);
    super.detach();
  }
}

class _FlightProjection extends SingleChildRenderObjectWidget {
  const _FlightProjection({
    required this.signal,
    this.lift = false,
    required super.child,
    super.key,
  });

  final _FlightSignal signal;
  final bool lift;

  @override
  _RenderPageProjection createRenderObject(BuildContext context) =>
      _RenderPageProjection(Directionality.maybeOf(context), signal, lift);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPageProjection renderObject,
  ) {
    assert(identical(signal, renderObject.signal) && lift == renderObject.lift);
    renderObject.textDirection = Directionality.maybeOf(context);
  }
}

class _RenderPageProjection extends RenderTransform with _ObserveFlight {
  _RenderPageProjection(TextDirection? direction, this.signal, this.lift)
    : super(transform: Matrix4.identity(), textDirection: direction);

  @override
  final _FlightSignal signal;
  final bool lift;

  bool _moving = false;
  // Double-buffer matrices so TransformLayer.transform sees a distinct value
  // on every tick (mutating a single matrix in place would trip
  // `value == _transform` and skip markNeedsAddToScene) without heap
  // allocations per frame.
  final Matrix4 _matrixA = Matrix4.identity();
  final Matrix4 _matrixB = Matrix4.identity();
  bool _useA = true;
  Matrix4 get _activeMatrix => _useA ? _matrixA : _matrixB;

  @override
  bool get isRepaintBoundary => _moving;

  @override
  bool get alwaysNeedsCompositing => _moving;

  @override
  TransformLayer updateCompositedLayer({
    required covariant TransformLayer? oldLayer,
  }) {
    final layer = oldLayer ?? TransformLayer();
    layer.transform = _activeMatrix;
    return layer;
  }

  @override
  void readFrame() {
    final nextMoving = signal.clip.value != null;
    if (_moving != nextMoving) {
      _moving = nextMoving;
      markNeedsCompositingBitsUpdate();
      markNeedsPaint();
    }
    if (lift) {
      project(signal.liftX, signal.liftY, signal.liftScale);
    } else {
      project(signal.x, signal.y, signal.scale);
    }
  }

  double _x = 0;
  double _y = 0;
  double _scale = 1;

  void project(double x, double y, double factor) {
    if (x == _x && y == _y && factor == _scale) return;
    _x = x;
    _y = y;
    _scale = factor;
    // Reset each time: composing deltas would drift across an interrupted
    // gesture. Write into the alternate buffer so the previous TransformLayer
    // matrix stays intact until composited.
    _useA = !_useA;
    final matrix = _activeMatrix..setIdentity();
    if (x != 0 || y != 0) matrix.translateByDouble(x, y, 0, 1);
    if (factor != 1) matrix.scaleByDouble(factor, factor, 1, 1);
    if (_moving) {
      markNeedsCompositedLayerUpdate();
    } else {
      markNeedsPaint();
    }
    markNeedsSemanticsUpdate();
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    transform.multiply(_activeMatrix);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return result.addWithPaintTransform(
      transform: transformHitTests ? _activeMatrix : null,
      position: position,
      hitTest: (BoxHitTestResult result, Offset position) {
        return child?.hitTest(result, position: position) ?? false;
      },
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) return;
    if (_moving) {
      final det = _activeMatrix.determinant();
      if (det == 0 || !det.isFinite) return;
      context.paintChild(child, offset);
      return;
    }
    if (_x == 0 && _y == 0 && _scale == 1) {
      context.paintChild(child, offset);
      return;
    }
    super.paint(context, offset);
  }
}

class _PageFade extends SingleChildRenderObjectWidget {
  const _PageFade(this.signal, {required super.child});
  final _FlightSignal signal;

  @override
  RenderOpacity createRenderObject(BuildContext context) => _PageAlpha(signal);
}

class _PageAlpha extends _FlightOpacity with _ObserveFlight {
  _PageAlpha(this.signal) : super(opacity: signal.opacity);

  @override
  final _FlightSignal signal;

  @override
  void readFrame() => opacity = signal.opacity;
}

// A sliver item can stay at the same index while its viewport scrolls or
// a neighbouring widget changes its placement. Keep only the relevant weak
// layout signals during Back. No callbacks or state on idle cards.
abstract class _Placement {
  const _Placement(this.next);
  final _Placement? next;
  bool get changed;
}

// Use layout's result rather than the controller's current pixels: those
// can change before the list actually lays out its items. Keep the index
// check as well for a keyed reorder that reuses the same geometry.
class _SliverPlacement extends _Placement {
  _SliverPlacement(RenderSliver sliver, RenderObject child, super.next)
    : _child = WeakReference(child),
      _geometry = sliver.geometry,
      _index = _indexOf(child);

  final WeakReference<RenderObject> _child;
  final SliverGeometry? _geometry;
  final int? _index;

  static int? _indexOf(RenderObject child) {
    final data = child.parentData;
    return data is SliverMultiBoxAdaptorParentData ? data.index : null;
  }

  @override
  bool get changed {
    final child = _child.target;
    final sliver = child?.parent;
    return child == null ||
        sliver is! RenderSliver ||
        !identical(sliver.geometry, _geometry) ||
        _index != _indexOf(child);
  }
}

class _BoxPlacement extends _Placement {
  _BoxPlacement(BoxParentData data, super.next)
    : _data = WeakReference(data),
      _offset = data.offset;

  final WeakReference<BoxParentData> _data;
  final Offset _offset;

  @override
  bool get changed => _data.target?.offset != _offset;
}

// SingleChildScrollView applies scroll at paint time, not through sliver
// layout. The same position can also be clipped by a resized viewport.
// Sample just that edge and its extent, reusing the transform matrix.
class _ViewportPlacement extends _Placement {
  _ViewportPlacement(RenderBox child, this._scratch, super.next)
    : _child = WeakReference(child),
      _size = _viewportSize(child.parent) {
    child.parent!.applyPaintTransform(child, _scratch..setIdentity());
    _x = _scratch.storage[12];
    _y = _scratch.storage[13];
  }

  final WeakReference<RenderBox> _child;
  final Matrix4 _scratch;
  final Size? _size;

  static Size? _viewportSize(RenderObject? parent) =>
      parent is RenderBox && parent.hasSize ? parent.size : null;
  late final double _x;
  late final double _y;

  @override
  bool get changed {
    final child = _child.target;
    final parent = child?.parent;
    if (child == null ||
        !child.attached ||
        parent is! RenderAbstractViewport ||
        _viewportSize(parent) != _size) {
      return true;
    }
    parent.applyPaintTransform(child, _scratch..setIdentity());
    return _scratch.storage[12] != _x || _scratch.storage[13] != _y;
  }
}

typedef _CardBounds = ({
  Rect visible,
  Rect card,
  _Placement? placement,
  double width,
  double height,
  double viewportWidth,
  double viewportHeight,
  bool tracking,
});

bool _unchanged(_CardBounds previous, RenderBox source, RenderBox overlay) {
  if (!previous.tracking ||
      !source.hasSize ||
      previous.width != source.size.width ||
      previous.height != source.size.height ||
      previous.viewportWidth != overlay.size.width ||
      previous.viewportHeight != overlay.size.height) {
    return false;
  }
  for (var link = previous.placement; link != null; link = link.next) {
    if (link.changed) return false;
  }
  return true;
}

/// One launch, not one tag per title. Two copies of a show on different rails
/// can coexist. Holding a route must never keep its source list or images alive.
class CardFlight {
  CardFlight._(RenderBox box, this.identity, this._reduced)
    : _box = WeakReference(box),
      _binding = box is _OriginOpacity ? box._binding : 0;

  static final ValueNotifier<bool> _animating = ValueNotifier<bool>(false);
  static int _activeFlightCount = 0;

  /// Whether any CardFlight transition is currently animating.
  /// Covered screens can pause decorative tickers while a card flight is active.
  static ValueListenable<bool> get isAnimating => _animating;

  /// Whether [route] is driven by a [CardFlight] transition.
  static bool isFlightRoute(Route<dynamic>? route) =>
      route is _CardRoute || route is _CardPreviewRoute;

  static void _setFlightActive(bool active) {
    if (active) {
      _activeFlightCount++;
    } else if (_activeFlightCount > 0) {
      _activeFlightCount--;
    }
    final next = _activeFlightCount > 0;
    if (_animating.value != next) _animating.value = next;
  }

  WeakReference<RenderBox>? _box;
  RenderBox? get _source => _box?.target;
  final int _binding;
  final Object? identity;
  final bool _reduced;

  // A preview-to-details flight borrows the summary for entry and adopts
  // its original catalogue card as the Back destination after arrival.
  _SourceWatch? Function(CardFlight flight)? _previewArrival;

  /// Keep the origin through asynchronous source selection. A cancelled action
  /// can't leave a pending global origin for a later (unrelated) navigation.
  static T run<T>(
    BuildContext context,
    T Function() action, {
    Object? identity,
  }) {
    // With CardFlight disabled, use the app's original themed page route
    // (the fixed-LTR Cupertino slide on iOS). Do not carry a card origin
    // into the push or confuse this preference with system reduced motion.
    if (context.mounted &&
        !InterfaceEffectsScope.cardFlightEnabledOf(context)) {
      return runZoned(action, zoneValues: {CardFlight: null});
    }
    final box = context.mounted ? context.findRenderObject() : null;
    if (box is! RenderBox || !box.attached || !box.hasSize) return action();
    final reduced =
        context
            .getInheritedWidgetOfExactType<MediaQuery>()
            ?.data
            .disableAnimations ??
        false;
    final launch = _Launch(CardFlight._(_originOf(box), identity, reduced));
    return runZoned(action, zoneValues: {CardFlight: launch});
  }

  static RenderBox _originOf(RenderBox box) {
    // VoiceOver can activate the outer Semantics instead of its CardsWrapper.
    // Follow only its single-child, size-preserving proxies, never a row/list.
    for (RenderBox? node = box; node is RenderProxyBox; node = node.child) {
      if (node is _OriginOpacity) return node;
    }
    // A pill or keyboard handler may have supplied a context inside its card.
    for (RenderObject? node = box.parent; node != null; node = node.parent) {
      if (node is _OriginOpacity) return node;
      if (node is RenderAbstractViewport || node is _FlightOpacity) break;
    }
    return box;
  }

  /// Consume only the first supported push; auto-play can open a second page.
  static CardFlight? take() {
    final launch = Zone.current[CardFlight] as _Launch?;
    final flight = launch?.flight;
    if (launch != null) launch.flight = null;
    final source = flight?._source;
    if (source?.attached != true ||
        (source is _OriginOpacity &&
            (source._binding != flight!._binding ||
                source._registry?._disposed == true))) {
      return null;
    }
    return flight;
  }

  static MaterialPageRoute<T> route<T>({required WidgetBuilder builder}) {
    final flight = take();
    return flight == null
        ? MaterialPageRoute<T>(builder: builder)
        : _CardRoute<T>(flight: flight, builder: builder, detailPage: true);
  }

  /// Freezes the visible source's vertical position for quick-preview layout.
  /// The placement remains useful even when CardFlight motion is disabled.
  static double? previewSourceY(BuildContext context) {
    if (!context.mounted) return null;
    final overlay = Navigator.maybeOf(
      context,
      rootNavigator: true,
    )?.overlay?.context.findRenderObject();
    final box = context.findRenderObject();
    if (overlay is! RenderBox ||
        !overlay.attached ||
        !overlay.hasSize ||
        overlay.size.height <= 0 ||
        box is! RenderBox ||
        !box.attached ||
        !box.hasSize) {
      return null;
    }
    final origin = _bounds(overlay, _originOf(box), tracking: false);
    if (origin == null || origin.visible.isEmpty) return null;
    return (origin.visible.center.dy / overlay.size.height).clamp(0.0, 1.0);
  }

  /// Transparent, card-sized counterpart of the full Details flight.
  /// It borrows the same registered source; only its landing surface differs.
  static DialogRoute<T> previewRoute<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    required Color barrierColor,
    CapturedThemes? themes,
  }) {
    final flight = take();
    if (flight == null || flight._source is! _OriginOpacity) {
      return DialogRoute<T>(
        context: context,
        builder: builder,
        themes: themes,
        barrierColor: barrierColor,
      );
    }
    return _CardPreviewRoute<T>(
      flight: flight,
      context: context,
      builder: builder,
      themes: themes,
      barrierColor: barrierColor,
    );
  }

  /// Opens a full page from the currently presented preview's actual summary.
  /// Returns false when the host has no flight to hand off.
  static bool openFromPreview(
    BuildContext context,
    Future<void> Function() action,
  ) => _PreviewFlightScope.maybeOf(context)?._openDetails(action) ?? false;

  // Resolve on entry, return or a layout change, not on every tick.
  // Clip against scroll viewports too: an offscreen keep-alive rail can still
  // have a perfectly valid global rectangle in a neighbouring row.
  static _CardBounds? _bounds(
    RenderBox overlay,
    RenderBox? source, {
    bool tracking = true,
    _CardBounds? presented,
  }) {
    _Placement? placement;
    if (source == null ||
        !source.attached ||
        !source.hasSize ||
        source.size.isEmpty) {
      return null;
    }
    // Every enclosing viewport clips this card. A separate getTransformTo
    // per clip walks the same ancestors and allocates another matrix and
    // path. Accumulate their common transform once, outermost first.
    final path = <RenderObject>[];
    final transform = Matrix4.zero();
    for (RenderObject? node = source; node != overlay; node = node.parent) {
      if (node == null || (node is RenderOffstage && node.offstage)) {
        return null;
      }
      // Predictive Back can insert a new, not-yet-laid-out transform
      // around the previous route. applyPaintTransform may read its size.
      // Hold the previously presented slot only for this still-attached
      // source, and retry after the ancestor completes its first layout.
      if (node is RenderBox && !node.hasSize) {
        if (presented == null) return null;
        return (
          visible: presented.visible,
          card: presented.card,
          placement: null,
          width: presented.width,
          height: presented.height,
          viewportWidth: presented.viewportWidth,
          viewportHeight: presented.viewportHeight,
          tracking: false,
        );
      }
      if (tracking) {
        final data = node.parentData;
        if (node is RenderSliver &&
            (node is RenderSliverMultiBoxAdaptor ||
                node.parent is RenderAbstractViewport)) {
          placement = _SliverPlacement(node, path.last, placement);
        } else if (node is RenderBox && node.parent is RenderAbstractViewport) {
          placement = _ViewportPlacement(node, transform, placement);
        } else if (data is BoxParentData &&
            (data is FlexParentData ||
                data is StackParentData && data.isPositioned)) {
          placement = _BoxPlacement(data, placement);
        }
      }
      path.add(node);
    }

    Rect? card;
    Rect bounds = Offset.zero & overlay.size;
    transform.setIdentity();
    RenderObject parent = overlay;
    for (var i = path.length - 1; i >= 0; i--) {
      final node = path[i];
      parent.applyPaintTransform(node, transform);
      parent = node;
      if (node is RenderBox &&
          (node == source || node is RenderAbstractViewport)) {
        if (!node.hasSize) return null;
        final local = MatrixUtils.transformRect(
          transform,
          Offset.zero & node.size,
        );
        if (!local.isFinite || local.isEmpty) return null;
        if (node == source) card = local;
        bounds = bounds.intersect(local);
        if (bounds.isEmpty) return null;
      }
    }
    return (
      visible: bounds,
      card: card ?? bounds,
      placement: placement,
      width: source.size.width,
      height: source.size.height,
      viewportWidth: overlay.size.width,
      viewportHeight: overlay.size.height,
      tracking: tracking,
    );
  }
}

class _Launch {
  _Launch(this.flight);
  CardFlight? flight;
}

/// A regular MaterialPage for go_router, including its identity and restoration
/// data. Only the transition changes. No image, texture or snapshot is copied.
class CardFlightPage<T> extends MaterialPage<T> {
  const CardFlightPage({
    required this.flight,
    required super.child,
    this.detailPage = false,
    super.key,
    super.name,
    super.arguments,
    super.restorationId,
  }) : super(allowSnapshotting: false);

  final CardFlight flight;
  final bool detailPage;

  @override
  PageRoute<T> createRoute(BuildContext context) => _CardRoute<T>(
    flight: flight,
    detailPage: detailPage,
    settings: this,
    builder: (context) =>
        (ModalRoute.settingsOf(context)! as CardFlightPage<T>).child,
  );
}

// The custom route never caches Navigator's changing focus and input gate.
// Retain the visual hierarchy, rebuilding it only on a real topology change.
enum _FlightPart { scene, gate }

class _FlightFrame extends InheritedModel<_FlightPart> {
  const _FlightFrame({
    required this.scene,
    required this.gate,
    required super.child,
  });

  final Widget scene;
  final Widget gate;

  static Widget read(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_FlightFrame>(
        aspect: _FlightPart.scene,
      )!
      .scene;

  static Widget readGate(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_FlightFrame>(
        aspect: _FlightPart.gate,
      )!
      .gate;

  @override
  bool updateShouldNotify(_FlightFrame oldWidget) =>
      scene != oldWidget.scene || gate != oldWidget.gate;

  @override
  bool updateShouldNotifyDependent(
    _FlightFrame oldWidget,
    Set<_FlightPart> dependencies,
  ) =>
      (scene != oldWidget.scene && dependencies.contains(_FlightPart.scene)) ||
      (gate != oldWidget.gate && dependencies.contains(_FlightPart.gate));
}

// Keep clip and transform repaints inside the flight. Its OffsetLayer exists
// only in motion, not on idle cards or on the settled player or reader.
class _FlightPaint extends SingleChildRenderObjectWidget {
  const _FlightPaint({required this.moving, required super.child, super.key});

  final bool moving;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _FlightBoundary(moving);

  @override
  void updateRenderObject(BuildContext context, _FlightBoundary renderObject) =>
      renderObject.moving = moving;
}

class _FlightBoundary extends RenderProxyBox {
  _FlightBoundary(this._moving);

  bool _moving;
  set moving(bool value) {
    if (_moving == value) return;
    _moving = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get isRepaintBoundary => _moving;
}

// The native recognizer has already committed Back. Keep its controller and
// the last displayed pose; only the release-to-card timing changes.
class _LandingSpring extends Curve {
  const _LandingSpring._(this.duration, this._decay, this._lag);

  final Duration duration;
  final double _decay;
  final double _lag;

  // Unit travel left for a critically damped spring:
  // (1 + (omega - initialRate) * time) * exp(-omega * time).
  // A nonnegative lag and 0 <= initialRate <= omega make it monotone.
  @override
  double transformInternal(double t) =>
      1 - (1 + _lag * t) * math.exp(-_decay * t);

  // Match the old cubic's first millisecond at 90% travel. Keep its
  // velocity response and 96ms floor for the visible part of the swipe.
  static int _travelMs(Duration budget, double distance, double ratePerUs) {
    const floor = Duration(milliseconds: 96);
    final rest = budget.inMicroseconds * math.sqrt(distance);
    final micros = math.min(
      budget.inMicroseconds,
      math.max(
        floor.inMicroseconds,
        (rest / (1 + rest * ratePerUs / 3)).round(),
      ),
    );
    final slope = (ratePerUs * micros).clamp(0.0, 3.0);
    var lo = 0;
    var hi = (micros / 1000).ceil();
    while (hi - lo > 1) {
      final mid = (lo + hi) ~/ 2;
      final t = mid * 1000 / micros;
      final travel = t * (slope + t * (3 - 2 * slope + t * (slope - 2)));
      if (travel < .9) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return hi;
  }

  // All fitting happens once on release, not during the drag or on ticks.
  static _LandingSpring fit(Duration budget, _Landing release) {
    final ratePerUs =
        release.speed / (release.remaining * Duration.microsecondsPerSecond);
    final t90 = _travelMs(budget, release.remaining, ratePerUs);
    final rate = ratePerUs * Duration.microsecondsPerMillisecond;

    // Solve in dimensionless time u = omega * t90. The limiting cases
    // are a pure exponential and a stationary release, respectively.
    final q = rate * t90;
    var low = math.ln10;
    var high = 3.889720169867429; // (1 + u) * exp(-u) = .1.
    if (q >= low) {
      high = low;
    } else if (q > 0) {
      for (var i = 0; i < 30; i++) {
        final u = (low + high) / 2;
        if ((1 + u - q) * math.exp(-u) > .1) {
          low = u;
        } else {
          high = u;
        }
      }
    }
    final omega = high / t90;
    final initial = math.min(rate, omega);
    final lag = omega - initial;

    // Do not tick out an invisible asymptote. After t90 both distance
    // and speed decrease; settle once every edge is within half a logical
    // pixel and moving slower than 8 logical pixels/s on this release leg.
    var lo = t90 - 1;
    var hi = (16 / omega).ceil();
    while (hi - lo > 1) {
      final mid = (lo + hi) ~/ 2;
      final envelope = release.extent * math.exp(-omega * mid);
      if (envelope * (1 + lag * mid) > .5 ||
          envelope * (initial + omega * lag * mid) > .008) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return _LandingSpring._(Duration(milliseconds: hi), omega * hi, lag * hi);
  }
}

typedef _Landing = ({double speed, double remaining, double extent});

// Flutter's closed-form, critically damped solution keeps the exact signed
// tangent through a reversal. Settle by displacement and velocity tolerances
// rather than truncating the spring at a fixed wall-clock duration, and expose
// the solved settle duration so geometry-retargeting clocks match the spring.
class _PageSpring extends SpringSimulation {
  factory _PageSpring(
    double from,
    double to,
    double velocity, {
    required double omega,
    double distanceTolerance = defaultDistanceTolerance,
    double velocityTolerance = defaultVelocityTolerance,
  }) {
    final description = SpringDescription(
      mass: 1,
      stiffness: omega * omega,
      damping: 2 * omega,
    );
    final settleSeconds = _solveSettleSeconds(
      from: from,
      to: to,
      velocity: velocity,
      omega: omega,
      distanceTolerance: distanceTolerance,
      velocityTolerance: velocityTolerance,
    );
    return _PageSpring._(
      description,
      from,
      to,
      velocity,
      settleSeconds,
      Tolerance(distance: distanceTolerance, velocity: velocityTolerance),
    );
  }

  _PageSpring._(
    super.description,
    super.from,
    super.to,
    super.velocity,
    this._seconds,
    Tolerance tolerance,
  ) : super(tolerance: tolerance, snapToEnd: true);

  static const openDuration = Duration(milliseconds: 450);
  static const closeDuration = Duration(milliseconds: 400);

  // Unit critical spring from rest at the requested settle time d:
  // (1 + omega*d) * exp(-omega*d) <= .0002 and
  // omega² * d * exp(-omega*d) <= .005. Distance limits Open; velocity
  // limits Back. A reversal still solves from its actual signed velocity.
  static const double openRate = 24.44954;
  static const double closeRate = 27.53178;
  static const double cancelRate = 29.0;

  // Normalized settle tolerances (~0.17pt & ~4.2pt/s on an 844pt viewport),
  // keeping endpoint snap sub-pixel even on 3x displays without truncating.
  static const double defaultDistanceTolerance = 0.0002;
  static const double defaultVelocityTolerance = 0.005;
  static const double _maxSettleSeconds = 1.5;

  final double _seconds;

  Duration get settleDuration => Duration(
    microseconds: (_seconds * Duration.microsecondsPerSecond).round(),
  );

  static double _solveSettleSeconds({
    required double from,
    required double to,
    required double velocity,
    required double omega,
    required double distanceTolerance,
    required double velocityTolerance,
  }) {
    final c1 = from - to;
    if (c1.abs() <= distanceTolerance && velocity.abs() <= velocityTolerance) {
      return 0;
    }
    final c2 = velocity + omega * c1;
    bool settledAt(double t) {
      final decay = math.exp(-omega * t);
      final disp = (c1 + c2 * t) * decay;
      final vel = (velocity - omega * c2 * t) * decay;
      return disp.abs() <= distanceTolerance && vel.abs() <= velocityTolerance;
    }

    // After both extrema of |disp(t)| (where vel == 0) and |vel(t)| (where
    // accel == 0), both magnitudes decay strictly monotonically to zero.
    var tFloor = 0.0;
    var tDispPeak = -1.0;
    var tVelPeak = -1.0;
    if (c2 != 0) {
      final tE = velocity / (omega * c2);
      if (tE.isFinite && tE > 0) {
        tDispPeak = tE;
        if (tE > tFloor) tFloor = tE;
      }
      final tV = (c2 + velocity) / (omega * c2);
      if (tV.isFinite && tV > 0) {
        tVelPeak = tV;
        if (tV > tFloor) tFloor = tV;
      }
    }
    tFloor = math.min(tFloor, _maxSettleSeconds);

    if (settledAt(tFloor)) {
      // Check whether the trajectory already entered and stayed inside
      // tolerance before tFloor (only possible if any remaining extremum is
      // also within tolerance).
      bool settledForeverFrom(double t) {
        if (!settledAt(t)) return false;
        if (tDispPeak > t) {
          final d = (c1 + c2 * tDispPeak) * math.exp(-omega * tDispPeak);
          if (d.abs() > distanceTolerance) return false;
        }
        if (tVelPeak > t) {
          final v =
              (velocity - omega * c2 * tVelPeak) * math.exp(-omega * tVelPeak);
          if (v.abs() > velocityTolerance) return false;
        }
        return true;
      }

      var lo = 0.0;
      var hi = tFloor;
      for (var i = 0; i < 24; i++) {
        final mid = (lo + hi) * 0.5;
        if (settledForeverFrom(mid)) {
          hi = mid;
        } else {
          lo = mid;
        }
      }
      return hi;
    }

    var lo = tFloor;
    var hi = math.min(_maxSettleSeconds, tFloor + 0.1);
    while (hi < _maxSettleSeconds && !settledAt(hi)) {
      lo = hi;
      hi = math.min(_maxSettleSeconds, hi * 2);
    }
    if (!settledAt(hi)) return _maxSettleSeconds;
    for (var i = 0; i < 24; i++) {
      final mid = (lo + hi) * 0.5;
      if (settledAt(mid)) {
        hi = mid;
      } else {
        lo = mid;
      }
    }
    return hi;
  }

  @override
  bool isDone(double time) => time >= _seconds;
}

// The iOS presentation is a floating viewport, while Cupertino's animation
// value continues to represent the horizontal gesture's navigation progress.
// The proportions come from the reference iPhone screenshots, not private
// Apple constants. At the edge, the panel is ~52.5% of the viewport, with its
// centre just past the right edge and a consistent rounded outline.
class _IOSPose {
  const _IOSPose(this.clip, this.face, this.radius);

  final Rect clip;
  final Rect face;
  final double radius;

  static const minScale = .525;
  static const edgeCenter = 1.02;
  static const cornerFraction = .056;

  // Upward travel is deliberately heavy. Two smooth rubber bands give a
  // quick initial resistance, then approach a limit of 14% of the viewport
  // height. Their combined tangent is 1 at zero, matching free downward
  // travel without a discontinuity in position or release velocity.
  static (double, double) _verticalMotion(double height, double dy) {
    if (dy >= 0) return (dy, 1);
    final up = -dy / height;
    final fast = .012 / (.012 + up);
    final slow = .268 / (.268 + up);
    return (dy * (fast + slow) / 2, (fast * fast + slow * slow) / 2);
  }

  static _IOSPose held(Size size, double travel, double dy) {
    final scale = 1 - (1 - minScale) * travel;
    final (vertical, _) = _verticalMotion(size.height, dy);
    final rect = Rect.fromCenter(
      center: Offset(
        size.width * (.5 + (edgeCenter - .5) * travel),
        (size.height * .5 + vertical).clamp(0.0, size.height),
      ),
      width: size.width * scale,
      height: size.height * scale,
    );
    return _IOSPose(rect, rect, size.width * cornerFraction * travel);
  }

  static const still = _IOSPose(Rect.zero, Rect.zero, 0);

  // Rects in the velocity pose are four signed edge derivatives, not bounds.
  static _IOSPose velocity(Size size, double travel, double dy, Offset speed) {
    var dx = (speed.dx / size.width).clamp(-4.0, 4.0);
    final (vertical, tangent) = _verticalMotion(size.height, dy);
    var vy = speed.dy.clamp(-4 * size.height, 4 * size.height) * tangent;
    if (travel >= 1 && dx > 0 || travel <= 0 && dx < 0) dx = 0;
    final cy = size.height * .5 + vertical;
    if (cy >= size.height && vy > 0 || cy <= 0 && vy < 0) vy = 0;
    final vx = size.width * (edgeCenter - .5) * dx;
    final dw = -size.width * (1 - minScale) * dx / 2;
    final dh = -size.height * (1 - minScale) * dx / 2;
    final edges = Rect.fromLTRB(vx - dw, vy - dh, vx + dw, vy + dh);
    return _IOSPose(edges, edges, size.width * cornerFraction * dx);
  }
}

// One route-owned clock for the entire 2D settle. The actual geometry is
// spring-driven independently of the recognizer's remaining scalar distance.
// In particular, swiping all the way right must not reduce the return to a
// tiny (or zero-duration) scalar animation.
class _IOSClock extends Simulation {
  _IOSClock(this.from, this.to, this.duration);

  final double from;
  final double to;
  final Duration duration;

  double get seconds => duration.inMicroseconds / 1e6;

  @override
  double x(double time) => from + (to - from) * (time / seconds).clamp(0.0, 1.0);

  @override
  double dx(double time) => isDone(time) ? 0 : (to - from) / seconds;

  @override
  bool isDone(double time) => time >= seconds;
}

class _IOSSettle {
  _IOSSettle(this.committed, this._from, this._velocity, this._target);

  // A conservative critical spring close to the existing CardFlight response;
  // the exact duration/curve Apple uses internally is not publicly specified.
  static const duration = Duration(milliseconds: 420);
  static const _rate = _PageSpring.closeRate;
  final bool committed;
  _IOSPose _from;
  _IOSPose _velocity;
  _IOSPose _target;
  int _at = 0;
  double _omega = _rate;

  double envelope(int micros) {
    final t = micros.clamp(0, duration.inMicroseconds) / 1e6;
    final u = _rate * t;
    return (1 + u) * math.exp(-u);
  }

  // If the shelf reflows after finger-up, retain the exact presented pose and
  // tangent, then retarget the remaining clock. Apply the same motion to the
  // full face and visible clip so clipped artwork keeps its alignment.
  void retarget(_IOSPose target, int at) {
    if (target.clip == _target.clip &&
        target.face == _target.face && target.radius == _target.radius) {
      return;
    }
    final sample = _sample(at);
    _from = sample.$1;
    _velocity = sample.$2;
    _target = target;
    _at = at;
    final secondsLeft = (duration.inMicroseconds - at) / 1e6;
    _omega = math.max(_rate, 11 / math.max(.004, secondsLeft));
  }

  _IOSPose pose(int at) => _sample(at).$1;
  _IOSPose velocity(int at) => _sample(at).$2;

  (_IOSPose, _IOSPose) _sample(int micros) {
    if (micros >= duration.inMicroseconds) return (_target, _IOSPose.still);
    if (micros <= _at) return (_from, _velocity);
    final t = math.max(0.0, (micros - _at) / 1e6);
    final exp = math.exp(-_omega * t);
    double position(double a, double b, double v) =>
        b + (a - b + (v + _omega * (a - b)) * t) * exp;
    double speed(double a, double b, double v) =>
        (v - _omega * (v + _omega * (a - b)) * t) * exp;
    _IOSPose project(double Function(double, double, double) f) {
      Rect edges(Rect a, Rect b, Rect v) => Rect.fromLTRB(
        f(a.left, b.left, v.left),
        f(a.top, b.top, v.top),
        f(a.right, b.right, v.right),
        f(a.bottom, b.bottom, v.bottom),
      );
      return _IOSPose(
        edges(_from.clip, _target.clip, _velocity.clip),
        edges(_from.face, _target.face, _velocity.face),
        f(_from.radius, _target.radius, _velocity.radius),
      );
    }
    return (project(position), project(speed));
  }
}

class _FlightController extends AnimationController {
  _FlightController({
    required super.vsync,
    required super.duration,
    required super.reverseDuration,
    required super.debugLabel,
    required this.gestureSpring,
    required this.iosMotion,
    required this.holdingIOS,
  });

  final Simulation? Function({required bool cancel}) gestureSpring;
  final _IOSSettle? Function() iosMotion;
  final bool Function() holdingIOS;

  // Flutter's recognizer updates the controller horizontally. A vertical-only
  // pointer move must still paint a new panel pose at the next frame.
  void refreshGesturePose() => notifyListeners();

  @override
  set value(double newValue) {
    // Cupertino still owns the decision to dismiss. Keep a live clock even
    // if the finger reaches the extreme right before it commits Back.
    super.value = holdingIOS() ? math.max(.0001, newValue) : newValue;
  }

  _Landing? landing;
  Duration? landingDuration;
  Duration? springDuration;

  Duration get activeReturnDuration =>
      landingDuration ?? springDuration ?? reverseDuration!;

  @override
  TickerFuture animateWith(Simulation simulation) {
    landingDuration = null;
    springDuration = switch (simulation) {
      _PageSpring() => simulation.settleDuration,
      _IOSClock() => simulation.duration,
      _ => null,
    };
    return super.animateWith(simulation);
  }

  @override
  TickerFuture animateBackWith(Simulation simulation) {
    landingDuration = null;
    springDuration = switch (simulation) {
      _PageSpring() => simulation.settleDuration,
      _IOSClock() => simulation.duration,
      _ => null,
    };
    return super.animateBackWith(simulation);
  }

  // Gesture ownership, the choice of endpoint and the final status callback
  // still belong to Cupertino (animateTo) or predictive Back (forward).
  @override
  TickerFuture animateTo(
    double target, {
    Duration? duration,
    Curve curve = Curves.linear,
  }) {
    final spring = target == upperBound && duration != Duration.zero
        ? gestureSpring(cancel: true)
        : null;
    if (spring != null) return animateWith(spring);
    landingDuration = null;
    springDuration = null;
    return super.animateTo(target, duration: duration, curve: curve);
  }

  @override
  TickerFuture forward({double? from}) {
    final spring = from == null ? gestureSpring(cancel: true) : null;
    if (spring != null) return animateWith(spring);
    landingDuration = null;
    springDuration = null;
    return super.forward(from: from);
  }

  @override
  TickerFuture reverse({double? from}) {
    // Flutter predictive Back normally restarts the reverse leg from 1.
    // Our page already followed the finger, so keep its presented pose
    // and start settling immediately rather than waiting at that pose.
    final spring = from == upperBound ? gestureSpring(cancel: false) : null;
    if (spring != null) return animateBackWith(spring);
    landingDuration = null;
    springDuration = null;
    return super.reverse(from: from);
  }

  // Cupertino calls animateBack immediately AFTER Navigator.pop has
  // started reverse(). Tune that same ticker, not a competing animation.
  @override
  TickerFuture animateBack(
    double target, {
    Duration? duration,
    Curve curve = Curves.linear,
  }) {
    final release = landing;
    landing = null;
    springDuration = null;
    if (iosMotion()?.committed == true && target == lowerBound) {
      // The native recognizer starts its own settle immediately after pop.
      // Keep the same clock length as the 2D motion installed by didPop.
      landingDuration = _IOSSettle.duration;
      return super.animateBack(target, duration: landingDuration);
    }
    if (release != null &&
        target == lowerBound &&
        duration != null &&
        duration > Duration.zero) {
      final spring = _LandingSpring.fit(duration, release);
      duration = spring.duration;
      curve = spring;
    }
    // Cupertino can still commit after pointer cancellation, without
    // a velocity sample. Redirects must follow that actual settle clock.
    landingDuration = target == lowerBound ? duration : null;
    return super.animateBack(target, duration: duration, curve: curve);
  }
}

// A cubic ending at rest has two identical final controls (the target).
// Keep the other two when a moving shelf redirects again. Splitting the
// previous curve here preserves both position and velocity on each edge.
class _SlidingRect {
  _SlidingRect(Rect target, _SlidingRect? prior, double remaining)
    : start = prior?.at(target, remaining) ?? target,
      control = prior == null
          ? target
          : Rect.lerp(target, prior.control, remaining * remaining)!;

  final Rect start;
  final Rect control;

  Rect at(Rect target, double remaining) {
    final factor = 3 - 2 * remaining;
    final edge = identical(start, control)
        ? start
        : Rect.lerp(control, start, remaining / factor)!;
    return Rect.lerp(target, edge, remaining * remaining * factor)!;
  }
}

class _CardRoute<T> extends MaterialPageRoute<T> {
  _CardRoute({
    required this.flight,
    required this.detailPage,
    required super.builder,
    super.settings,
  }) : super(allowSnapshotting: false);

  final CardFlight flight;
  final bool detailPage;
  double _lastDrag = 1;
  _PageSpring? _returnShift;
  _PageSpring? _pressPose;
  int _lastReturnUs = 0;
  double? _releasedAt;
  double? _gestureDissolveStart;
  int? _pointer;
  VelocityTracker? _samples;
  Offset? _iosDown;
  Offset _iosDelta = Offset.zero;
  Offset _iosFingerVelocity = Offset.zero;
  Duration? _iosLastMove;
  double _iosTravel = 0;
  double _iosDy = 0;
  _IOSPose? _iosPresented;
  _IOSSettle? _iosMotion;
  int _iosPresentedUs = 0;
  _CardBounds? _origin;
  bool _checked = false;
  bool _flightActive = false;
  final _owner = _FlightOwner();
  late final _liftedCard = _LiftedCard(flight, _owner);
  _SourceWatch? _sourceWatch;
  Rect? _lastClip;
  double _lastProgress = 1;
  ({Rect clip, Rect? oldSlot, double at, double shown, double opacity})?
  _missingReturn;
  ({Rect clip, Rect face, double at, int? changedAt, _PageSpring? slot})?
  _redirect;
  ({_SlidingRect clip, _SlidingRect face, int at, double dragLeft})? _slide;

  final _signal = _FlightSignal();
  late final _clipper = _PageClipper(_signal);
  late final _page = _FlightProjection(
    key: const ValueKey('card-flight-page'),
    signal: _signal,
    child: _PageFade(
      _signal,
      child: const Builder(builder: _FlightFrame.readGate),
    ),
  );
  _FlightPaint? _scene;
  Size? _liftSize;

  Widget _surface(Size? lift) {
    final moving = _signal.clip.value != null;
    final cached = _scene;
    if (cached != null && cached.moving == moving && _liftSize == lift) {
      return cached;
    }
    _liftSize = lift;
    return _scene = _FlightPaint(
      key: ObjectKey(_signal),
      moving: moving,
      child: ClipRRect(
        key: const ValueKey('card-flight-clip'),
        clipper: moving ? _clipper : null,
        clipBehavior: moving ? Clip.antiAlias : Clip.none,
        child: Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            if (lift != null)
              Positioned(
                left: 0,
                top: 0,
                width: lift.width,
                height: lift.height,
                child: _FlightProjection(
                  signal: _signal,
                  lift: true,
                  child: _liftedCard,
                ),
              ),
            _page,
          ],
        ),
      ),
    );
  }

  Widget? _shell;
  (PageTransitionsTheme, Animation<double>, bool, AnimationStatus)? _shellKey;

  void _restoreCard() {
    final box = flight._source;
    if (box is _OriginOpacity && box.activeFlight == _owner) {
      box.activeFlight = null;
      box.opacity = 1;
    }
  }

  // In the exponential tail the zoom may have a fraction of a pixel
  // left while the target can still move across the whole shelf.
  double _timeLeft(int at, int? now) {
    final clock = controller! as _FlightController;
    final end = clock.activeReturnDuration.inMicroseconds;
    return ((end - (now ?? end)) / math.max(1, end - at)).clamp(0.0, 1.0);
  }

  void _checkReturnTarget(
    RenderBox overlay,
    RenderBox? source, {
    bool released = false,
  }) {
    final anchor = _origin;
    if (anchor == null) return;
    if (!released &&
        source != null &&
        source.attached &&
        (source is! _OriginOpacity || source.activeFlight == _owner) &&
        _unchanged(anchor, source, overlay)) {
      return;
    }

    // Rebase from the last presented frame, not the old slot. This keeps
    // a late reorder or an interrupted push from jumping sideways.
    _origin = CardFlight._bounds(
      overlay,
      source,
      // Reparenting the same keyed source clears activeFlight on detach.
      // The weak reference still points to it after the new parent attaches.
      presented:
          source is _OriginOpacity &&
              (source.activeFlight == null || source.activeFlight == _owner)
          ? anchor
          : null,
    );
    // A fixed top-left card can keep both rectangles across a rotation.
    // Its other endpoint (the screen) still moved, so redirect that leg too.
    if (_origin?.visible == anchor.visible &&
        _origin?.card == anchor.card &&
        overlay.size.width == anchor.viewportWidth &&
        overlay.size.height == anchor.viewportHeight) {
      return;
    }
    final next = _origin;
    final previous = _lastClip;
    if (next == null) {
      _restoreCard();
      // Keep the last painted pose and remaining opacity. A card lost during
      // the handoff must not make a transparent page flash back into view.
      if (previous != null && _lastProgress > 0 && _lastProgress < 1) {
        final slide = _slide;
        _missingReturn = (
          clip: previous,
          oldSlot: slide == null
              ? anchor.visible
              : slide.clip.at(
                  anchor.visible,
                  _timeLeft(slide.at, _lastReturnUs),
                ),
          at: _lastProgress,
          shown: _lastProgress,
          opacity: _signal.opacity,
        );
      }
      _redirect = null;
      _slide = null;
      return;
    }
    // Scroll corrections and reorders change the landing slot, not the
    // zoom or the swipe. Keep both running, even after a prior reversal.
    // At repeated moves, start at the effective slot of the previous frame.
    if (!released &&
        _lastReturnUs > 0 &&
        overlay.size.width == anchor.viewportWidth &&
        overlay.size.height == anchor.viewportHeight) {
      final prior = _slide;
      final left = prior == null ? 0.0 : _timeLeft(prior.at, _lastReturnUs);
      _slide = (
        clip: _SlidingRect(anchor.visible, prior?.clip, left),
        face: _SlidingRect(anchor.card, prior?.face, left),
        at: _lastReturnUs,
        dragLeft: prior?.dragLeft ?? anchor.visible.left,
      );
      return;
    }
    _slide = null;
    // A Back interrupt can coincide with a reordered source. Zoom still
    // has outward velocity. Do not freeze the clip at the last pose while
    // waiting for the spring to turn around. Rebase the slot independently.
    final turning =
        !released &&
        _releasedAt == null &&
        _lastReturnUs == 0 &&
        overlay.size.width == anchor.viewportWidth &&
        overlay.size.height == anchor.viewportHeight &&
        controller!.velocity > 0;
    _redirect = previous != null && _lastProgress > 0 && _lastProgress < 1
        ? (
            clip: turning ? anchor.visible : previous,
            face: turning ? anchor.card : _owner.projectedFace ?? previous,
            at: _lastProgress,
            slot: turning
                ? _PageSpring(1, 0, 0, omega: _PageSpring.closeRate)
                : null,
            // Layout publishes a new slot *after* the preceding build.
            // Include the elapsed time since that presented frame when
            // retargeting, even on a sparse or coalesced tail.
            changedAt: released ? null : _lastReturnUs,
          )
        : null;
  }

  @override
  void install() {
    super.install();
    final source = flight._source;
    if (!flight._reduced && source is _OriginOpacity) {
      _sourceWatch = source.watch(flight);
    }
  }

  // Navigator can remove the overlay on dismissal without building the
  // final zero-progress frame. Hand the face back before that frame paints;
  // waiting for dispose leaves the source slot empty for one frame.
  @override
  AnimationController createAnimationController() => _FlightController(
    vsync: navigator!,
    duration: transitionDuration,
    reverseDuration: reverseTransitionDuration,
    debugLabel: debugLabel,
    gestureSpring: _gestureSpring,
    iosMotion: () => _iosMotion,
    holdingIOS: () =>
        _iosDown != null && _iosMotion == null && popGestureInProgress,
  )..addStatusListener(_onFlightStatus);

  bool get _useSpring =>
      !flight._reduced &&
      !SemanticsBinding.instance.disableAnimations &&
      !(navigator?.context
              .getInheritedWidgetOfExactType<MediaQuery>()
              ?.data
              .disableAnimations ??
          false);

  // Cupertino still marks the gesture active while cancel is settling.
  // A programmatic Back then interrupts an actual moving page, not a drag.
  bool get _reversingCancel =>
      popGestureInProgress &&
      controller!.isAnimating &&
      controller!.status == AnimationStatus.forward;

  static double _dragShift(double value) =>
      (1 - value) * Curves.easeInOut.transform(math.min(1.0, value * 2));

  // Only on Back interrupting a canceled swipe. Differencing the two
  // quantized easeInOut samples can amplify a sub-pixel drag difference
  // into a large, spurious horizontal impulse. Keep the presented shift
  // exactly as-is and take the tangent of that same cubic analytically.
  static double _dragShiftSlope(double progress) {
    if (progress >= .5) return -1;
    const curve = Curves.easeInOut;
    final a = 3 * curve.a;
    final b = 3 * curve.c - 2 * a;
    final c = 1 - a - b;
    final x = 2 * progress;
    // Solve Bx(t) = x. Its slope is at least .87 on this curve; three
    // Newton steps from x suffice even at the steepest part of By(Bx).
    var t = x;
    for (var i = 0; i < 3; i++) {
      final error = t * (a + t * (b + c * t)) - x;
      t -= error / (a + t * (2 * b + 3 * c * t));
    }
    final y = t * t * (3 - 2 * t);
    final slope = 6 * t * (1 - t) / (a + t * (2 * b + 3 * c * t));
    return 2 * (1 - progress) * slope - y;
  }

  @override
  Simulation? createSimulation({required bool forward}) {
    if (_iosMotion != null) {
      return _IOSClock(
        controller!.value,
        forward ? 1 : 0,
        _IOSSettle.duration,
      );
    }
    // Native swipes set controller.value directly while held. On commit
    // Cupertino starts reverse and immediately replaces it with animateBack.
    if (!_useSpring || (popGestureInProgress && !_reversingCancel)) {
      return null;
    }
    final current = controller!;
    final target = forward ? current.upperBound : current.lowerBound;
    if (current.value == target) return null;
    if (!forward && _reversingCancel) {
      // Keep the drag's horizontal displacement when Cupertino hands
      // control back. Its derivative must be carried as well as zoom's.
      final value = current.value;
      _returnShift = _PageSpring(
        _dragShift(value),
        0,
        current.velocity * _dragShiftSlope(value),
        omega: _PageSpring.closeRate,
      );
    }
    // A quick Back may reverse a partially pressed opening. Sample the old
    // clock before Navigator restarts it so the card cannot jump in size.
    final press = _pressPose;
    if (!forward && press != null) {
      final t = (current.lastElapsedDuration?.inMicroseconds ?? 0) / 1e6;
      _pressPose = _PageSpring(
        press.x(t),
        1,
        press.dx(t),
        omega: _PageSpring.closeRate,
      );
    }
    // Read both before Navigator replaces the current simulation.
    return _PageSpring(
      current.value,
      target,
      current.velocity,
      omega: forward ? _PageSpring.openRate : _PageSpring.closeRate,
    );
  }

  Simulation? _gestureSpring({required bool cancel}) {
    if (!popGestureInProgress || !_useSpring) return null;
    if (cancel && isCurrent && _iosDown != null) {
      _startIOSSettle(committed: false);
      if (_iosMotion != null) {
        return _IOSClock(controller!.value, 1, _IOSSettle.duration);
      }
    }
    if (!cancel) {
      // Android supplies progress, not Cupertino pointer velocity.
      // Navigator still owns the pop, direction and stop callback.
      return _releasedAt == null
          ? null
          : _PageSpring(controller!.value, 0, 0, omega: _PageSpring.closeRate);
    }
    if (!isCurrent) return null;
    // The final move and release can arrive between frames. Start at the
    // last presented pose, not the unseen last controller update.
    final from = _lastDrag;
    final samples = _samples;
    _samples = null;
    var speed = 0.0;
    if (samples != null && _pointer == null) {
      final overlay = navigator?.overlay?.context.findRenderObject();
      if (overlay is RenderBox && overlay.hasSize && !overlay.size.isEmpty) {
        speed = -samples.getVelocity().pixelsPerSecond.dx / overlay.size.width;
      }
    }
    final limit = _PageSpring.cancelRate * (1 - from);
    return _PageSpring(
      from,
      1,
      speed.isFinite ? speed.clamp(0.0, limit) : 0,
      omega: _PageSpring.cancelRate,
    );
  }

  void _syncFlightActive(bool active) {
    if (_flightActive == active) return;
    _flightActive = active;
    CardFlight._setFlightActive(active);
  }

  void _onFlightStatus(AnimationStatus status) {
    _syncFlightActive(
      !flight._reduced &&
          (status == AnimationStatus.forward ||
              status == AnimationStatus.reverse),
    );
    if (status == AnimationStatus.dismissed) _restoreCard();
    if (status == AnimationStatus.completed) {
      _owner.returning = true;
      if (_pointer == null) _samples = null;
      final arrival = flight._previewArrival;
      if (arrival != null) {
        // Entry has finished at full screen. Return to the original shelf,
        // not the transient summary that just provided the entry artwork.
        flight._previewArrival = null;
        _restoreCard();
        _sourceWatch?.close();
        _sourceWatch = arrival(flight);
      }
    }
    if (status == AnimationStatus.reverse && !_owner.returning) {
      // A presented push already checked its origin. Resolve only at this
      // Back boundary so a same-shelf remount can rebase the return.
      if (_checked) {
        _sourceWatch?.resolve();
        // The source may have disappeared before the opening ever projected
        // a frame. Its actual pose is then full screen, even mid-opening.
        if (_origin == null && _lastClip == null) {
          final box = navigator?.overlay?.context.findRenderObject();
          final at = controller!.value;
          if (box is RenderBox && box.hasSize && at > 0 && at < 1) {
            _missingReturn = (
              clip: Offset.zero & box.size,
              oldSlot: null,
              at: at,
              shown: 1,
              opacity: 1,
            );
          }
        }
      }
      // Back interrupted the push. The same lift may still be mounted with
      // changes that arrived while its entry frame was held.
      _owner
        ..returning = true
        ..refresh();
    }
  }

  @override
  void dispose() {
    flight._previewArrival = null;
    _syncFlightActive(false);
    _sourceWatch?.close();
    controller?.removeStatusListener(_onFlightStatus);
    _signal.dispose();
    _restoreCard();
    super.dispose();
  }

  // The native recognizer alone decides whether to pop. Passively sample
  // its physical-left strip; calculate velocity only after an accepted pop.
  void _sample(PointerEvent event) {
    if (event is PointerDownEvent) {
      if (_pointer != null || !isCurrent || popGestureInProgress) return;
      final media = navigator?.context
          .getInheritedWidgetOfExactType<MediaQuery>()
          ?.data;
      if (event.localPosition.dx > math.max(20.0, media?.padding.left ?? 0) ||
          (media?.disableAnimations ?? false)) {
        return;
      }
      _pointer = event.pointer;
      _samples = VelocityTracker.withKind(event.kind);
      _iosDown = event.position;
      _iosDelta = Offset.zero;
      _iosFingerVelocity = Offset.zero;
      _iosLastMove = null;
    }
    if (event.pointer != _pointer) return;
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      final lastMove = _iosLastMove;
      _iosFingerVelocity = event is PointerUpEvent &&
              lastMove != null &&
              event.timeStamp - lastMove <= const Duration(milliseconds: 100)
          ? _samples?.getVelocity().pixelsPerSecond ?? Offset.zero
          : Offset.zero;
      _pointer = null;
      if (!popGestureInProgress && _iosMotion == null) _iosDown = null;
      if (event is PointerCancelEvent || !isCurrent || !popGestureInProgress) {
        _samples = null;
      }
    } else if (!event.synthesized) {
      _samples?.addPosition(event.timeStamp, event.localPosition);
      if (event is PointerMoveEvent && _iosDown != null) {
        final delta = event.position - _iosDown!;
        final updateY = delta.dy != _iosDelta.dy;
        _iosDelta = delta;
        _iosLastMove = event.timeStamp;
        if (updateY && popGestureInProgress && _iosMotion == null) {
          (controller! as _FlightController).refreshGesturePose();
        }
      }
    }
  }

  _IOSPose _iosTarget(Size size, {required bool committed}) {
    final screen = Offset.zero & size;
    if (!committed) return _IOSPose(screen, screen, 0);
    final center = _centerReturnTarget(size);
    return _IOSPose(_origin?.visible ?? center, _origin?.card ?? center, 12);
  }

  void _startIOSSettle({required bool committed}) {
    final overlay = navigator?.overlay?.context.findRenderObject();
    if (overlay is! RenderBox || !overlay.hasSize || overlay.size.isEmpty) return;
    final size = overlay.size;
    final previous = _iosMotion;
    final start = _iosPresented ?? _IOSPose.held(size, 0, 0);
    final finger = _pointer != null
        ? _samples?.getVelocity().pixelsPerSecond ?? Offset.zero
        : _iosFingerVelocity;
    final velocity = previous != null
        ? previous.velocity(_iosPresentedUs)
        : _IOSPose.velocity(
            size,
            _iosTravel,
            _iosDy,
            finger.isFinite ? finger : Offset.zero,
          );
    if (committed) {
      _sourceWatch?.resolve();
      _origin = CardFlight._bounds(overlay, flight._source, presented: _origin);
      _checked = true;
    }
    _iosMotion = _IOSSettle(
      committed,
      start,
      velocity,
      _iosTarget(size, committed: committed),
    );
    _iosPresentedUs = 0;
    _samples = null;
  }

  @override
  bool didPop(T? result) {
    // Cupertino keeps popGestureInProgress set throughout its settling
    // animation. A committed pop is no longer a finger moving outwards.
    // Use the controller for time, but start at the last presented frame
    // even when the last pointer update and the release share one frame.
    final gestureValue = popGestureInProgress ? controller?.value : null;
    final release = _reversingCancel ? null : gestureValue;
    final floating = gestureValue != null && _iosDown != null && _useSpring;
    if (floating) _startIOSSettle(committed: true);
    final popped = super.didPop(result);
    if (!popped && floating) _iosMotion = null;
    // A pointer-up may cancel Back, and a system pointer cancellation may
    // commit it. Only the committed route can start the visual handoff.
    if (popped && gestureValue != null && gestureValue > 0) {
      _gestureDissolveStart = gestureValue;
    }
    if (popped && release != null && release > 0) {
      _releasedAt = release;
      final samples = _samples;
      _samples = null;
      if (_iosMotion == null &&
          _pointer == null && samples != null && _lastDrag > 0) {
        _land(samples);
      }
    }
    return popped;
  }

  void _land(VelocityTracker samples) {
    final overlay = navigator?.overlay?.context.findRenderObject();
    if (overlay is! RenderBox || !overlay.hasSize || overlay.size.isEmpty) {
      return;
    }
    // Even an unchanged list index can move while the finger is down.
    // Resolve it once here, not on every update or settling frame.
    if (_checked) {
      _checkReturnTarget(overlay, flight._source, released: true);
    } else {
      // Every pointer update and the release may precede the next frame.
      _sourceWatch?.resolve();
      _origin = CardFlight._bounds(overlay, flight._source);
      _checked = true;
    }
    final target = _origin?.visible ?? _centerReturnTarget(overlay.size);
    final from = _lastClip ?? (Offset.zero & overlay.size);
    final extent = math.max(
      math.max(
        (from.left - target.left).abs(),
        (from.right - target.right).abs(),
      ),
      math.max(
        (from.top - target.top).abs(),
        (from.bottom - target.bottom).abs(),
      ),
    );
    // The drag changes one unit of expansion per overlay width. Negative
    // momentum may still commit by distance; start that return at rest.
    final speed = samples.getVelocity().pixelsPerSecond.dx / overlay.size.width;
    if (!speed.isFinite) return;
    (controller as _FlightController).landing = (
      speed: math.max(0.0, speed),
      remaining: _lastDrag,
      extent: extent,
    );
  }

  @override
  Duration get transitionDuration =>
      flight._reduced ? Duration.zero : _PageSpring.openDuration;

  @override
  Duration get reverseTransitionDuration =>
      flight._reduced ? Duration.zero : _PageSpring.closeDuration;

  @override
  bool canTransitionFrom(TransitionRoute<dynamic> previousRoute) => false;

  @override
  DelegatedTransitionBuilder? get delegatedTransition => null;

  bool get _canFlingBack =>
      isCurrent && !popGestureInProgress && popGestureEnabled;

  @override
  Widget buildContent(BuildContext context) {
    final content = HeroMode(
      enabled: false,
      child: super.buildContent(context),
    );
    if (!detailPage || Theme.of(context).platform != TargetPlatform.iOS) {
      return content;
    }

    // Keep the content mounted if the app language changes on this route.
    // The regular Cupertino left-edge drag stays in both directions. Only
    // RTL registers the additional right-edge Back, behind child gestures.
    final rtlWidth = Directionality.of(context) == TextDirection.rtl
        ? MediaQuery.sizeOf(context).width
        : null;
    return RawGestureDetector(
      excludeFromSemantics: true,
      gestures: rtlWidth == null
          ? const {}
          : {
              _RightEdgeFling:
                  GestureRecognizerFactoryWithHandlers<_RightEdgeFling>(
                    _RightEdgeFling.new,
                    (gesture) => gesture
                      ..edge = rtlWidth - 20
                      ..minFlingVelocity = rtlWidth
                      ..minFlingDistance = 32
                      ..onEnd = (details) {
                        if ((details.primaryVelocity ?? 0) < 0 &&
                            _canFlingBack) {
                          unawaited(navigator!.maybePop());
                        }
                      }
                      ..canStart = () => _canFlingBack,
                  ),
            },
      child: content,
    );
  }

  // There is no artwork to land on. Collapse to a small, non-singular
  // rectangle at the centre of the visible route instead of an old slot.
  static Rect _centerReturnTarget(Size size) => Rect.fromCenter(
    center: size.center(Offset.zero),
    width: size.width * .12,
    height: size.height * .12,
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final theme = Theme.of(context);
    final isIOS = theme.platform == TargetPlatform.iOS;
    final floatingIOS = isIOS &&
        (_iosMotion != null || _iosDown != null && popGestureInProgress);
    final overlay = navigator?.overlay?.context.findRenderObject();
    final moving =
        !animation.isCompleted &&
        !flight._reduced &&
        !MediaQuery.disableAnimationsOf(context) &&
        overlay is RenderBox &&
        overlay.hasSize &&
        !overlay.size.isEmpty;
    var source = moving ? flight._source : null;
    if (!moving) {
      if (_checked) _restoreCard();
      _checked = false;
      _origin = null;
      _lastDrag = 1;
      _returnShift = null;
      _pressPose = null;
      _lastClip = _owner.projectedFace = null;
      _missingReturn = null;
      _redirect = null;
      _slide = null;
      _iosMotion = null;
      _iosPresented = null;
      _iosPresentedUs = 0;
      if (_pointer == null) _iosDown = null;
    } else if (!_checked) {
      _checked = true;
      if (_owner.returning && _sourceWatch != null) {
        // Bind at the start of Back, never in the middle of an active drag
        // or return. Unavailable targets return to the centre instead.
        _sourceWatch!.resolve();
        source = flight._source;
        // The covered sliver may rebuild at the same instant Back starts.
        // Retry before the first moving pose, never after leaving fullscreen.
        if (source?.attached != true &&
            _sourceWatch!.canRecover &&
            animation.status == AnimationStatus.reverse &&
            animation.value == 1 &&
            !popGestureInProgress) {
          _checked = false;
        }
      }
      _origin = CardFlight._bounds(overlay, source, tracking: _owner.returning);
      if (source is _OriginOpacity) {
        final press = source._press;
        if (!_owner.returning && press != null && press.scale != 1) {
          _pressPose = _PageSpring(
            press.scale,
            1,
            press.speed,
            omega: _PageSpring.openRate,
          );
        }
        source._stopPress();
      }
    } else if (!floatingIOS && animation.status == AnimationStatus.reverse &&
        (_releasedAt != null || !popGestureInProgress)) {
      _checkReturnTarget(overlay, source);
    }

    _lastReturnUs = moving && animation.status == AnimationStatus.reverse
        ? controller?.lastElapsedDuration?.inMicroseconds ?? 0
        : 0;

    // Always retain exactly the same child tree, even at rest. In particular
    // a player must not detach its video surface when the transition settles.
    var pageX = 0.0;
    var pageY = 0.0;
    var pageScale = 1.0;
    RRect? clip;
    Size? lift;
    var incoming = 1.0;
    final origin = _origin;
    final redirect = _redirect;
    final slide = _slide;
    if (moving && floatingIOS) {
      final size = overlay.size;
      final motion = _iosMotion;
      final elapsed = controller!.lastElapsedDuration?.inMicroseconds ?? 0;
      final _IOSPose pose;
      if (motion == null) {
        // Use the finger's physical displacement, not the source card's
        // position or aspect ratio, for the whole held viewport.
        _iosTravel = (_iosDelta.dx / size.width).clamp(0.0, 1.0);
        _iosDy = _iosDelta.dy;
        pose = _IOSPose.held(size, _iosTravel, _iosDy);
        _iosPresentedUs = 0;
      } else {
        if (motion.committed) {
          final anchor = _origin;
          if (anchor != null &&
              (source == null || !source.attached ||
                  !_unchanged(anchor, source, overlay))) {
            _origin = CardFlight._bounds(overlay, source, presented: anchor);
          }
        }
        motion.retarget(
          _iosTarget(size, committed: motion.committed),
          _iosPresentedUs,
        );
        pose = motion.pose(elapsed);
        _iosPresentedUs = elapsed;
        if (motion.committed) {
          final mix = ((motion.envelope(elapsed) - .02) / .18).clamp(0.0, 1.0);
          incoming = (mix * (2 - mix) * 255).round() / 255;
        }
      }
      _iosPresented = pose;
      _lastClip = pose.clip;
      _owner.projectedFace = pose.face;
      final rect = pose.clip;
      final anchor = _origin;
      if (anchor != null && source is _OriginOpacity && source.attached &&
          source.hasSize && !source.size.isEmpty) {
        if (source.activeFlight != _owner) {
          source
            ..activeFlight = _owner
            ..opacity = 0;
        }
        if (incoming < 1) {
          final card = source.size;
          final scale = math.max(pose.face.width / card.width, pose.face.height / card.height);
          lift = card;
          _signal
            ..liftX = pose.face.center.dx - card.width * scale / 2
            ..liftY = pose.face.center.dy - card.height * scale / 2
            ..liftScale = scale;
        }
      }
      pageScale = math.max(rect.width / size.width, rect.height / size.height);
      pageX = rect.center.dx - size.width * pageScale / 2;
      pageY = rect.top;
      clip = RRect.fromRectAndRadius(
        rect,
        Radius.circular(pose.radius.clamp(0.0, rect.shortestSide / 2)),
      );
    } else if (moving && (origin != null || _owner.returning)) {
      final size = overlay.size;
      final vanished = _missingReturn;
      final centerTarget = origin == null ? _centerReturnTarget(size) : null;
      final release = _releasedAt;
      final interrupted = _returnShift;
      final interactive =
          release != null || (popGestureInProgress && interrupted == null);
      if (interactive && release == null) _lastDrag = animation.value;
      // While held, the page follows the finger. Once released, scale BOTH
      // the expansion and its offset down together. Every edge then travels
      // straight to the original card instead of continuing an outward arc.
      final remaining = release == null
          ? 1.0
          : (animation.value / release).clamp(0.0, 1.0);
      // Non-interactive route values already carry the spring response.
      final progress = interactive ? _lastDrag * remaining : animation.value;
      var shift = Offset.zero;
      if ((interactive || interrupted != null) &&
          (redirect == null || redirect.slot != null) &&
          vanished == null) {
        final displacement = interrupted == null
            ? _dragShift(_lastDrag) * remaining
            : interrupted.x(
                (controller!.lastElapsedDuration ?? interrupted.settleDuration)
                        .inMicroseconds /
                    Duration.microsecondsPerSecond,
              );
        // A Back during a canceled swipe can also interrupt a reorder.
        // The residual shift was measured from the *old* slot. Decay it
        // on that same scale while the clip independently redirects.
        final left =
            redirect?.clip.left ??
            slide?.dragLeft ??
            origin?.visible.left ??
            centerTarget!.left;
        shift = Offset((size.width - left) * displacement, 0);
      }
      final screen = Offset.zero & size;
      var fraction = progress;
      double? oldSlot;
      if (redirect != null) {
        final at = redirect.changedAt;
        final slot = redirect.slot;
        if (slot != null) {
          // For a zero-velocity spring q, the old slot, new slot and
          // screen have weights q-p, 1-q and p. Since q'(0) == 0, the
          // new target contributes no velocity at the interruption.
          final time = controller!.lastElapsedDuration ?? Duration.zero;
          final q = slot.x(
            time.inMicroseconds / Duration.microsecondsPerSecond,
          );
          oldSlot = progress == 1
              ? 0
              : ((q - progress) / (1 - progress)).clamp(0.0, 1.0);
        } else if (at == null || at == 0) {
          fraction = (progress / redirect.at).clamp(0.0, 1.0);
        } else {
          final left = _timeLeft(
            at,
            controller!.lastElapsedDuration?.inMicroseconds,
          );
          fraction = left * left * (3 - 2 * left);
        }
      }
      final left = slide == null ? 0.0 : _timeLeft(slide.at, _lastReturnUs);
      final press = _pressPose;
      var inset = 0.0;
      if (press != null) {
        final t = (controller!.lastElapsedDuration?.inMicroseconds ?? 0) / 1e6;
        if (press.isDone(t)) {
          _pressPose = null;
        } else {
          inset = (1 - press.x(t)) * .5;
        }
      }
      Rect expand(Rect start, Rect? previous, _SlidingRect? from) {
        if (from != null) start = from.at(start, left);
        if (oldSlot case final weight?) {
          start = Rect.lerp(start, previous, weight)!;
          previous = null;
        }
        // Shrink about the full card's centre before intersecting the rail,
        // never about the centre of its visible fragment. Keep a single rect
        // per result, as on the ordinary unpressed Rect.lerp path.
        if (inset != 0 && previous == null && origin != null) {
          final base = from == null && oldSlot == null ? origin.card : start;
          final dx = base.width * inset;
          final dy = base.height * inset;
          final rest = 1 - fraction;
          return Rect.fromLTRB(
            math.max(start.left, base.left + dx) * rest,
            math.max(start.top, base.top + dy) * rest,
            math.min(start.right, base.right - dx) * rest +
                screen.width * fraction,
            math.min(start.bottom, base.bottom - dy) * rest +
                screen.height * fraction,
          );
        }
        final expanded = Rect.lerp(start, previous ?? screen, fraction)!;
        return shift == Offset.zero ? expanded : expanded.shift(shift);
      }

      final missingProgress = vanished == null
          ? progress
          : (progress / vanished.at).clamp(0.0, 1.0);
      Rect rect;
      if (origin == null) {
        final oldSlot = vanished?.oldSlot;
        // Bend away from the old landing instead of instantly changing the
        // translation direction. At the rebase the new slot contributes
        // quadratically, so only the old momentum is visible at first.
        final target = oldSlot == null
            ? centerTarget!
            : Rect.lerp(centerTarget, oldSlot, missingProgress)!;
        rect = Rect.lerp(target, vanished?.clip ?? screen, missingProgress)!;
        if (shift != Offset.zero) rect = rect.shift(shift);
      } else {
        rect = expand(origin.visible, redirect?.clip, slide?.clip);
      }
      final shown = vanished == null
          ? progress
          : missingProgress * vanished.shown;
      _lastClip = rect;
      _owner.projectedFace = null;
      _lastProgress = shown;
      final scale = math.max(
        rect.width / size.width,
        rect.height / size.height,
      );
      // Dissolve just once, close to the card. The page covers the real
      // face instead of fading both against the list, so posters behind
      // them don't ghost through. Back can move and resize the iOS detail
      // surface while held, but it only hands off to the card on commit.
      const cardOnly = .02;
      const pageOnly = .20;
      var dissolve = vanished == null
          ? shown
          : missingProgress * math.max(pageOnly, vanished.shown);
      final commit = isIOS ? _gestureDissolveStart : null;
      final holdingDetail = isIOS && popGestureInProgress && commit == null;
      if (commit != null) {
        // On a deep swipe the held rect is already in the dissolve zone.
        // Rebase the dissolve independently so its first settle frame still
        // shows exactly the held face. The geometry/spring is unchanged.
        final remaining = (animation.value / commit).clamp(0.0, 1.0);
        dissolve = math.max(dissolve, pageOnly * remaining);
      }
      incoming = holdingDetail ? 1 : vanished?.opacity ?? 1;
      if (!holdingDetail && dissolve < pageOnly) {
        final mix = math.max(
          0.0,
          (dissolve - cardOnly) / (pageOnly - cardOnly),
        );
        // Ease out and quantize once: both endpoints avoid fractional layers.
        incoming = (incoming * mix * (2 - mix) * 255).round() / 255;
      }
      // Without a valid target the page fades over the revealed shelf,
      // never borrowing or re-hiding a replacement card.
      if (origin != null &&
          (progress > 0 || _pressPose != null) &&
          source is _OriginOpacity &&
          source.attached &&
          source.hasSize &&
          !source.size.isEmpty) {
        // Let the actual surface (theme, gradient or artwork) show through
        // the vacated slot. The card keeps its size and paints only in flight.
        if (source.activeFlight != _owner) {
          source
            ..activeFlight = _owner
            ..opacity = 0;
        }
        if (incoming == 1 &&
            (holdingDetail || commit != null) &&
            shown < pageOnly) {
          // Retain the full, unclipped face geometry even while only the
          // detail page paints. Release can redirect to a moved shelf slot;
          // rebasing the artwork from the visible clip instead would lose
          // the portion hidden by a rail or the viewport edge.
          _owner.projectedFace = expand(
            origin.card,
            redirect?.face,
            slide?.face,
          );
        }
        if (incoming < 1) {
          // Keep the face in its natural aspect, even for wide episodes or
          // a card partially clipped by a rail. Only the clip morphs shape.
          final face = expand(origin.card, redirect?.face, slide?.face);
          // On a clipped card the artwork extends past the visible slot.
          // A release rebase needs both rectangles, even outside a sliver.
          _owner.projectedFace = face;
          final card = source.size;
          var factor = math.max(
            face.width / card.width,
            face.height / card.height,
          );
          // Only the borrowed face gets the last 2% of give. Never scale the
          // destination, the live slot, or a held/cancelled swipe.
          if (incoming == 0 &&
              _lastReturnUs > 0 &&
              (controller!.isAnimating || _releasedAt != null)) {
            final duration = (controller! as _FlightController)
                .activeReturnDuration
                .inMicroseconds;
            // A live reflow can still be resizing the slot during the
            // rebound. Remove the screen component from the *presented*
            // face instead of snapping to the new slot's final size.
            final rest = slide == null
                ? math.max(
                    origin.card.width / card.width,
                    origin.card.height / card.height,
                  )
                : math.max(
                        (face.width - size.width * progress) / card.width,
                        (face.height - size.height * progress) / card.height,
                      ) /
                      (1 - progress);
            factor = _landingScale(
              factor,
              rest,
              progress,
              _lastReturnUs,
              duration,
            );
          }
          lift = card;
          _signal
            ..liftX = face.left + face.width / 2 - card.width / 2 * factor
            ..liftY = face.top + face.height / 2 - card.height / 2 * factor
            ..liftScale = factor;
        }
      } else if (origin != null) {
        _restoreCard();
      }
      pageX = rect.center.dx - size.width * scale / 2;
      pageY = rect.top;
      pageScale = scale;
      clip = RRect.fromRectAndRadius(rect, Radius.circular(12 * (1 - shown)));
    }
    _signal
      ..x = pageX
      ..y = pageY
      ..scale = pageScale
      ..opacity = incoming
      ..present(clip);
    // The primary platform transition stays at completed. Reuse it only
    // while this card moves. A new theme, gesture, direction or transition
    // above this page must still reach the platform builder.
    final key = moving && secondaryAnimation.isDismissed
        ? (
            theme.pageTransitionsTheme,
            secondaryAnimation,
            popGestureInProgress,
            animation.status,
          )
        : null;
    if (key == null || _shellKey != key) {
      _shellKey = key;
      _shell = super.buildTransitions(
        context,
        kAlwaysCompleteAnimation,
        secondaryAnimation,
        const Builder(builder: _FlightFrame.read),
      );
      if (!flight._reduced && isIOS) {
        _shell = Listener(
          onPointerDown: _sample,
          onPointerMove: _sample,
          onPointerUp: _sample,
          onPointerCancel: _sample,
          child: _shell,
        );
      }
    }
    return _FlightFrame(scene: _surface(lift), gate: child, child: _shell!);
  }
}

// Snappy-inspired recovery: bounce .15 → damping ratio .85. Use only the
// first half-cycle, normalized to end *at rest* at 1, not a second bounce.
// The final 120ms of a 400ms return belongs to recovery, not an extra ticker.
double _landingScale(
  double projected,
  double rest,
  double progress,
  int elapsed,
  int duration,
) {
  if (duration <= 0) return projected;
  final tail = math.min(120000.0, duration * .4);
  final time = ((elapsed - duration + tail) / tail).clamp(0.0, 1.0);
  // Begin only after the page is transparent. At 280ms the calibrated
  // button Back spring has 0.391% of the journey left. Also ramp in by
  // elapsed time when a finger releases already on top of the card.
  final t = math
      .min((.02 - progress) / .0160913, elapsed / 36000)
      .clamp(0.0, 1.0);
  final blend = t * t * (3 - 2 * t);
  const ratio = 1.613568592779248; // .85 / sqrt(1 - .85²)
  const normalizer = 1.0062876037849584;
  final phase = time * math.pi;
  final rebound = time == 0
      ? 0.0
      : (1 -
                math.exp(-ratio * phase) *
                    (math.cos(phase) + ratio * math.sin(phase))) /
            normalizer;
  return projected + (rest * (.98 + .02 * rebound) - projected) * blend;
}

class _RightEdgeFling extends HorizontalDragGestureRecognizer {
  _RightEdgeFling() : super(supportedDevices: const {PointerDeviceKind.touch});

  late bool Function() canStart;
  late double edge;
  bool _released = false;

  @override
  void handleEvent(PointerEvent event) {
    // DragEndDetails can also be produced by a system pointer cancel.
    _released = event is PointerUpEvent;
    super.handleEvent(event);
  }

  @override
  bool isPointerAllowed(PointerEvent event) =>
      event.localPosition.dx >= edge &&
      canStart() &&
      super.isPointerAllowed(event);

  @override
  bool isFlingGesture(VelocityEstimate estimate, PointerDeviceKind kind) =>
      _released &&
      estimate.offset.dx < -estimate.offset.dy.abs() &&
      estimate.pixelsPerSecond.dx < -estimate.pixelsPerSecond.dy.abs() &&
      super.isFlingGesture(estimate, kind);
}

class _PageClipper extends CustomClipper<RRect> {
  _PageClipper(this.signal) : super(reclip: signal.clip);

  final _FlightSignal signal;

  @override
  RRect getClip(Size size) =>
      signal.clip.value ?? RRect.fromRectXY(Offset.zero & size, 0, 0);

  @override
  bool shouldReclip(_PageClipper oldClipper) => signal != oldClipper.signal;
}

/// Marks the actual summary layout as the destination of a quick preview.
/// A regular dialog (no source, disabled motion) simply keeps its child.
class CardFlightPreviewTarget extends StatelessWidget {
  const CardFlightPreviewTarget({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final route = _PreviewFlightScope.maybeOf(context);
    if (route == null) return child;
    return _PreviewDestination(
      key: route._targetKey,
      hideInitially: route._hideInitialTarget,
      child: child,
    );
  }
}

/// Companion controls stay in their final layout while the summary travels.
class CardFlightPreviewReveal extends StatelessWidget {
  const CardFlightPreviewReveal({
    super.key,
    required this.child,
    this.start = .52,
    this.verticalShift = 12,
  }) : assert(start >= 0 && start < 1);

  final Widget child;

  /// Summary typography should wait until the rectangle is almost at its
  /// final aspect ratio; the independent action row can emerge earlier.
  final double start;
  final double verticalShift;

  @override
  Widget build(BuildContext context) {
    final route = _PreviewFlightScope.maybeOf(context);
    final animation = route?.animation;
    if (animation == null) return child;
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final p = ((animation.value - start) / (1 - start))
            .clamp(0.0, 1.0);
        return ExcludeFocus(
          excluding: !animation.isCompleted,
          child: ExcludeSemantics(
            excluding: !animation.isCompleted,
            child: IgnorePointer(
              ignoring: !animation.isCompleted,
              child: Opacity(
                opacity: p,
                child: Transform.translate(
                  offset: Offset(0, verticalShift * (1 - p)),
                  child: child,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PreviewFlightScope extends InheritedWidget {
  const _PreviewFlightScope({
    required this.route,
    required super.child,
  });

  final _CardPreviewRoute<dynamic> route;

  static _CardPreviewRoute<dynamic>? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PreviewFlightScope>()?.route;

  @override
  bool updateShouldNotify(_PreviewFlightScope oldWidget) =>
      route != oldWidget.route;
}

// Use the same lendable live paint boundary as every catalogue card, but do
// not apply the poster's touch-down shrink to the entire summary on a tap.
class _PreviewDestination extends SingleChildRenderObjectWidget {
  const _PreviewDestination({
    super.key,
    required this.hideInitially,
    required super.child,
  });

  final bool hideInitially;

  @override
  RenderOpacity createRenderObject(BuildContext context) => _OriginOpacity()
    ..pressEnabled = false
    ..opacity = hideInitially ? 0.0 : 1.0;
}

/// A transparent CardFlight uses the real source/target paint subtrees. The
/// destination's normal widget/layout never moves and is not duplicated. Only
/// its borrowed visual face is projected into the spring's changing rect.
class _CardPreviewRoute<T> extends DialogRoute<T> {
  _CardPreviewRoute({
    required this.flight,
    required super.context,
    required super.builder,
    super.themes,
    required super.barrierColor,
  });

  final CardFlight flight;
  final _targetKey = GlobalKey();
  final _sourceOwner = _FlightOwner();
  final _targetOwner = _FlightOwner()..returning = true;
  _SourceWatch? _sourceWatch;
  CardFlight? _targetFlight;
  _CardBounds? _openingOrigin;
  bool _capturedOrigin = false;
  bool _hideInitialTarget = false;
  bool _flightActive = false;
  bool _openingPage = false;
  bool _handedOff = false;
  Rect? _lastRect;
  Rect? _lastFace;
  ({Rect rect, Rect face, double progress})? _orphan;
  ({
    Rect sourceClip,
    Rect sourceFace,
    Rect targetClip,
    Rect targetFace,
    bool returning,
  })? _geometry;
  ({Rect clipDelta, Rect faceDelta, double at, bool returning})? _correction;

  Rect _plus(Rect a, Rect delta, double weight) => Rect.fromLTRB(
    a.left + delta.left * weight,
    a.top + delta.top * weight,
    a.right + delta.right * weight,
    a.bottom + delta.bottom * weight,
  );

  Rect _delta(Rect a, Rect b) => Rect.fromLTRB(
    a.left - b.left,
    a.top - b.top,
    a.right - b.right,
    a.bottom - b.bottom,
  );

  Rect _correct(Rect rect, double progress, {required bool face}) {
    final correction = _correction;
    if (correction == null) return rect;
    final weight = correction.returning
        ? progress / math.max(.0001, correction.at)
        : (1 - progress) / math.max(.0001, 1 - correction.at);
    return _plus(
      rect,
      face ? correction.faceDelta : correction.clipDelta,
      weight.clamp(0.0, 1.0),
    );
  }

  _OriginOpacity? get _target {
    final context = _targetKey.currentContext;
    if (context == null || !context.mounted) return null;
    final object = context.findRenderObject();
    return object is _OriginOpacity && object.attached ? object : null;
  }

  bool get _motionAllowed =>
      !flight._reduced &&
      !SemanticsBinding.instance.disableAnimations &&
      !(navigator?.context
              .getInheritedWidgetOfExactType<MediaQuery>()
              ?.data
              .disableAnimations ??
          false);

  @override
  Duration get transitionDuration =>
      flight._reduced ? Duration.zero : _PageSpring.openDuration;

  @override
  Duration get reverseTransitionDuration =>
      flight._reduced ? Duration.zero : _PageSpring.closeDuration;

  @override
  Simulation? createSimulation({required bool forward}) {
    if (!_motionAllowed) return null;
    final current = controller!;
    final end = forward ? 1.0 : 0.0;
    if (current.value == end) return null;
    return _PageSpring(
      current.value,
      end,
      current.velocity,
      omega: forward ? _PageSpring.openRate : _PageSpring.closeRate,
    );
  }

  @override
  void install() {
    super.install();
    final source = flight._source;
    if (!flight._reduced && source is _OriginOpacity) {
      _sourceWatch = source.watch(flight);
    }
    animation!.addStatusListener(_status);
  }

  void _setActive(bool active) {
    if (_flightActive == active) return;
    _flightActive = active;
    CardFlight._setFlightActive(active);
  }

  void _status(AnimationStatus status) {
    _setActive(
      _motionAllowed &&
          (status == AnimationStatus.forward || status == AnimationStatus.reverse),
    );
    if (status == AnimationStatus.reverse) {
      _sourceOwner
        ..returning = true
        ..refresh();
      _sourceWatch?.resolve();
      _orphan = null;
    }
    if (status == AnimationStatus.completed) {
      _hideInitialTarget = false;
      _restoreTarget();
      _lastRect = null;
      _lastFace = null;
      _geometry = null;
      _correction = null;
    }
    if (status == AnimationStatus.dismissed) {
      _hideInitialTarget = false;
      _restoreTarget();
      _restoreSource();
    }
  }

  void _restoreTarget() {
    final target = _target;
    if (target != null &&
        (target.activeFlight == null || target.activeFlight == _targetOwner)) {
      target
        ..activeFlight = null
        ..opacity = 1;
    }
  }

  void _restoreSource() {
    final source = flight._source;
    if (source is _OriginOpacity && source.activeFlight == _sourceOwner) {
      source
        ..activeFlight = null
        ..opacity = 1;
    }
  }

  _CardBounds? _pressedOrigin(RenderBox overlay, _OriginOpacity source) {
    final raw = CardFlight._bounds(overlay, source, tracking: false);
    if (raw == null) return null;
    final scale = source._press?.scale ?? 1;
    if (scale == 1) return raw;
    final card = Rect.fromCenter(
      center: raw.card.center,
      width: raw.card.width * scale,
      height: raw.card.height * scale,
    );
    return (
      visible: raw.visible.intersect(card),
      card: card,
      placement: raw.placement,
      width: raw.width,
      height: raw.height,
      viewportWidth: raw.viewportWidth,
      viewportHeight: raw.viewportHeight,
      tracking: false,
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (!_motionAllowed) {
      _restoreTarget();
      _restoreSource();
      return child;
    }

    final overlay = navigator?.overlay?.context.findRenderObject();
    final source = flight._source;
    final moving = !animation.isCompleted && !animation.isDismissed;
    if (!_capturedOrigin &&
        overlay is RenderBox &&
        overlay.hasSize &&
        source is _OriginOpacity) {
      _capturedOrigin = true;
      _openingOrigin = _pressedOrigin(overlay, source);
      _hideInitialTarget = _openingOrigin != null && !animation.isCompleted;
    }

    Widget scene({Widget? morph, double fade = 1}) => Stack(
      fit: StackFit.expand,
      children: [
        _PreviewFlightScope(
          route: this,
          child: Opacity(
            opacity: fade,
            child: HeroMode(enabled: false, child: child),
          ),
        ),
        if (morph != null) morph,
      ],
    );

    if (!moving) {
      _restoreTarget();
      if (animation.isDismissed && _capturedOrigin) {
        _restoreSource();
      }
      return scene();
    }

    final target = _target;
    if (overlay is! RenderBox || !overlay.hasSize || target == null) {
      // Its first route layout establishes the summary geometry. Leave the
      // pressed source visible until that layout can supply the face.
      return scene();
    }
    final destination = CardFlight._bounds(overlay, target, tracking: false);
    if (destination == null || target.size.isEmpty) {
      _restoreSource();
      _restoreTarget();
      return scene(fade: animation.value.clamp(0.0, 1.0));
    }

    final showing = animation.value.clamp(0.0, 1.0);
    final returning = animation.status == AnimationStatus.reverse;
    final opening = _openingOrigin;
    if (!returning &&
        opening != null &&
        (opening.viewportWidth != overlay.size.width ||
            opening.viewportHeight != overlay.size.height) &&
        source is _OriginOpacity &&
        source.attached) {
      _openingOrigin = _pressedOrigin(overlay, source);
    }
    final anchor = source is _OriginOpacity && source.attached
        ? (returning
              ? CardFlight._bounds(overlay, source, tracking: false)
              : _openingOrigin)
        : null;
    final haveSource = anchor != null && source is _OriginOpacity;
    if (!haveSource && _lastRect == null) {
      _restoreSource();
      _restoreTarget();
      return scene(fade: showing);
    }

    // A row can disappear on a refresh, selection or rotation. Keep the
    // last presented pose and fade it rather than jumping to another card.
    if (!haveSource) {
      _orphan ??= (
        rect: _lastRect!,
        face: _lastFace ?? _lastRect!,
        progress: showing,
      );
    }
    final orphan = _orphan;
    final Rect rect;
    final Rect face;
    final double incoming;
    final double overlayOpacity;
    if (orphan != null) {
      if (returning) {
        final left = orphan.progress <= 0
            ? 0.0
            : (showing / orphan.progress).clamp(0.0, 1.0);
        rect = orphan.rect;
        face = orphan.face;
        incoming = 1;
        overlayOpacity = left;
      } else {
        final travel = ((showing - orphan.progress) /
                math.max(.001, 1 - orphan.progress))
            .clamp(0.0, 1.0);
        rect = Rect.lerp(orphan.rect, destination.visible, travel)!;
        face = Rect.lerp(orphan.face, destination.card, travel)!;
        incoming = 1;
        overlayOpacity = 1;
      }
    } else {
      final geometry = (
        sourceClip: anchor!.visible,
        sourceFace: anchor.card,
        targetClip: destination.visible,
        targetFace: destination.card,
        returning: returning,
      );
      final desiredRect = Rect.lerp(
        geometry.sourceClip, geometry.targetClip, showing,
      )!;
      final desiredFace = Rect.lerp(
        geometry.sourceFace, geometry.targetFace, showing,
      )!;
      final old = _geometry;
      if (old != null && old != geometry) {
        // Keep the same presented position as layout changes. Corrections
        // decay on the remaining spring progress, so a reflow or rotation
        // cannot snap the panel and its final endpoint stays exact.
        final previousRect = _correct(
          Rect.lerp(old.sourceClip, old.targetClip, showing)!,
          showing,
          face: false,
        );
        final previousFace = _correct(
          Rect.lerp(old.sourceFace, old.targetFace, showing)!,
          showing,
          face: true,
        );
        _correction = (
          clipDelta: _delta(previousRect, desiredRect),
          faceDelta: _delta(previousFace, desiredFace),
          at: showing,
          returning: returning,
        );
      }
      _geometry = geometry;
      rect = _correct(desiredRect, showing, face: false);
      face = _correct(desiredFace, showing, face: true);
      final mix = ((showing - .08) / .36).clamp(0.0, 1.0);
      incoming = mix * mix * (3 - 2 * mix);
      overlayOpacity = 1;
    }
    _lastRect = rect;
    _lastFace = face;

    if (haveSource &&
        source is _OriginOpacity &&
        source.activeFlight != _sourceOwner) {
      source
        .._stopPress()
        ..activeFlight = _sourceOwner
        ..opacity = 0;
    }
    if (target.activeFlight != _targetOwner) {
      target
        ..activeFlight = _targetOwner
        ..opacity = 0;
      _targetFlight = CardFlight._(target, null, flight._reduced);
    }
    final targetFlight = _targetFlight;
    _sourceOwner.projectedFace = face;
    _targetOwner.projectedFace = face;
    final radius = 12 + 12 * showing;
    return scene(
      morph: Positioned.fromRect(
        rect: rect,
        child: IgnorePointer(
          child: Opacity(
            opacity: overlayOpacity,
            child: ClipRRect(
              key: const ValueKey('card-flight-preview-morph'),
              borderRadius: BorderRadius.circular(
                math.min(radius, rect.shortestSide / 2),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (haveSource && source is _OriginOpacity && incoming < 1)
                    _PreviewFace(
                      flight: flight,
                      owner: _sourceOwner,
                      natural: source.size,
                      projected: face,
                      clip: rect,
                    ),
                  if (targetFlight != null && incoming > 0)
                    Opacity(
                      opacity: incoming,
                      child: _PreviewFace(
                        flight: targetFlight,
                        owner: _targetOwner,
                        natural: target.size,
                        projected: face,
                        clip: rect,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  bool _openDetails(Future<void> Function() action) {
    if (_openingPage || !isCurrent || animation?.isCompleted != true) {
      // A repeat or a tap during entry is consumed, not a fallback close.
      return true;
    }
    final target = _target;
    if (target == null || !target.hasSize || !_motionAllowed) return false;
    _openingPage = true;
    final pageFlight = CardFlight._(target, flight.identity, flight._reduced)
      .._previewArrival = _adoptLanding;
    final launch = _Launch(pageFlight);
    void failed(Object error, StackTrace stack) {
      _openingPage = false;
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          context: ErrorDescription('opening details from CardFlight preview'),
        ),
      );
    }

    final Future<void> result;
    try {
      result = runZoned(action, zoneValues: {CardFlight: launch});
    } catch (error, stack) {
      failed(error, stack);
      return true;
    }
    // If the route was not accepted, do not replay an asynchronous action.
    unawaited(result.then<void>(
      (_) {
        _openingPage = false;
      },
      onError: failed,
    ));
    return true;
  }

  _SourceWatch? _adoptLanding(CardFlight pageFlight) {
    _handedOff = true;
    _sourceWatch?.resolve();
    final source = flight._source;
    pageFlight._box = source?.attached == true ? WeakReference(source!) : null;
    _restoreSource();
    final watch = _sourceWatch;
    _sourceWatch = null;
    if (watch != null) watch.flight = pageFlight;
    final host = navigator;
    // The arriving page is now opaque; removing this underlying PopupRoute
    // is invisible, and leaves Back with the original catalogue slot.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (host?.mounted == true && isActive && _handedOff) {
        host!.removeRoute(this);
      }
    });
    return watch;
  }

  @override
  void dispose() {
    _setActive(false);
    animation?.removeStatusListener(_status);
    _sourceWatch?.close();
    _restoreSource();
    _restoreTarget();
    super.dispose();
  }
}

class _PreviewFace extends StatelessWidget {
  const _PreviewFace({
    required this.flight,
    required this.owner,
    required this.natural,
    required this.projected,
    required this.clip,
  });

  final CardFlight flight;
  final _FlightOwner owner;
  final Size natural;
  final Rect projected;
  final Rect clip;

  @override
  Widget build(BuildContext context) {
    final scale = math.max(
      projected.width / natural.width,
      projected.height / natural.height,
    );
    return Transform.translate(
      offset: projected.center - clip.center,
      child: Transform.scale(
        scale: scale,
        child: OverflowBox(
          minWidth: natural.width,
          maxWidth: natural.width,
          minHeight: natural.height,
          maxHeight: natural.height,
          child: _LiftedCard(flight, owner),
        ),
      ),
    );
  }
}
