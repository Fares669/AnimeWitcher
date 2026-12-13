import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// A passive paint boundary for one tappable card. There is no controller,
/// listener, or opacity layer on any idle card. Its route borrows it only
/// during a flight and holds no strong reference to this subtree.
class CardFlightSource extends SingleChildRenderObjectWidget {
  const CardFlightSource({super.key, required super.child});

  CardFlightSource.builder({super.key, required WidgetBuilder builder})
    : super(child: Builder(builder: builder));

  @override
  RenderOpacity createRenderObject(BuildContext context) => _OriginOpacity();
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

class _OriginOpacity extends _FlightOpacity {
  Object? activeFlight;

  // Keep the original in layout, but lend its paint to the overlay. A dark
  // wallpaper, gradient or another poster must never show through this slot.
  @override
  void paint(PaintingContext context, Offset offset) {
    if (activeFlight != null) {
      context.canvas.drawRect(offset & size, Paint()..color = Colors.black);
    } else {
      super.paint(context, offset);
    }
  }

  // If a keyed card moves while covered, never leave it faded on reattach.
  @override
  void detach() {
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
  const _LiftedCard(this.source, this.token);

  final WeakReference<RenderBox> source;
  final Object token;

  @override
  RenderBox createRenderObject(BuildContext context) =>
      _RenderLiftedCard(source, token);
}

class _RenderLiftedCard extends RenderBox {
  _RenderLiftedCard(this.source, this.token);

  final WeakReference<RenderBox> source;
  final Object token;

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void performLayout() => size = constraints.biggest;

  @override
  void paint(PaintingContext context, Offset offset) {
    final box = source.target;
    if (box is! _OriginOpacity || !box.attached || box.activeFlight != token) {
      return;
    }
    final face = box.child;
    if (face != null && face.attached && face.hasSize) {
      context.paintChild(face, offset);
    }
  }
}

class _PageFade extends Opacity {
  const _PageFade({super.key, required super.opacity, required super.child});

  @override
  RenderOpacity createRenderObject(BuildContext context) =>
      _FlightOpacity(opacity: opacity);
}

/// One launch, not one tag per title. Two copies of a show on different rails
/// can coexist. Holding a route must never keep its source list or images alive.
class CardFlight {
  CardFlight._(RenderBox box, this.identity, this._reduced)
    : _box = WeakReference(box);

  final WeakReference<RenderBox> _box;
  final Object? identity;
  final bool _reduced;

  /// Keep the origin through asynchronous source selection. A cancelled action
  /// can't leave a pending global origin for a later (unrelated) navigation.
  static T run<T>(
    BuildContext context,
    T Function() action, {
    Object? identity,
  }) {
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
    return flight?._box.target?.attached == true ? flight : null;
  }

  static MaterialPageRoute<T> route<T>({required WidgetBuilder builder}) {
    final flight = take();
    return flight == null
        ? MaterialPageRoute<T>(builder: builder)
        : _CardRoute<T>(flight: flight, builder: builder);
  }

  // Resolve once on entry and once on return, not on every animation tick.
  // Clip against scroll viewports too: an offscreen keep-alive rail can still
  // have a perfectly valid global rectangle in a neighbouring row.
  ({Rect visible, Rect card})? _bounds(RenderBox overlay) {
    final source = _box.target;
    if (source == null ||
        !source.attached ||
        !source.hasSize ||
        source.size.isEmpty) {
      return null;
    }
    Rect? card;
    Rect bounds = Offset.zero & overlay.size;
    for (RenderObject? node = source; node != overlay; node = node.parent) {
      if (node == null || (node is RenderOffstage && node.offstage)) {
        return null;
      }
      if (node is RenderBox &&
          (node == source || node is RenderAbstractViewport)) {
        if (!node.hasSize) return null;
        final local = MatrixUtils.transformRect(
          node.getTransformTo(overlay),
          Offset.zero & node.size,
        );
        if (!local.isFinite || local.isEmpty) return null;
        card ??= local;
        bounds = bounds.intersect(local);
        if (bounds.isEmpty) return null;
      }
    }
    return (visible: bounds, card: card ?? bounds);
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
    super.key,
    super.name,
    super.arguments,
    super.restorationId,
  }) : super(allowSnapshotting: false);

  final CardFlight flight;

  @override
  PageRoute<T> createRoute(BuildContext context) => _CardRoute<T>(
    flight: flight,
    settings: this,
    builder: (context) =>
        (ModalRoute.settingsOf(context)! as CardFlightPage<T>).child,
  );
}

class _CardRoute<T> extends MaterialPageRoute<T> {
  _CardRoute({required this.flight, required super.builder, super.settings})
    : super(allowSnapshotting: false);

  final CardFlight flight;
  ({Rect visible, Rect card})? _origin;
  bool _checked = false;
  final _owner = Object();

  void _restoreCard() {
    final box = flight._box.target;
    if (box is _OriginOpacity && box.activeFlight == _owner) {
      box.activeFlight = null;
      box.opacity = 1;
    }
  }

  @override
  void dispose() {
    _restoreCard();
    super.dispose();
  }

  @override
  Duration get transitionDuration =>
      flight._reduced ? Duration.zero : const Duration(milliseconds: 260);

  @override
  Duration get reverseTransitionDuration =>
      flight._reduced ? Duration.zero : const Duration(milliseconds: 220);

  @override
  bool canTransitionFrom(TransitionRoute<dynamic> previousRoute) => false;

  @override
  DelegatedTransitionBuilder? get delegatedTransition => null;

  @override
  Widget buildContent(BuildContext context) =>
      HeroMode(enabled: false, child: super.buildContent(context));

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final overlay = navigator?.overlay?.context.findRenderObject();
    final moving =
        !animation.isCompleted &&
        !flight._reduced &&
        !MediaQuery.disableAnimationsOf(context) &&
        overlay is RenderBox &&
        overlay.hasSize;
    if (!moving) {
      if (_checked) _restoreCard();
      _checked = false;
      _origin = null;
    } else if (!_checked) {
      _checked = true;
      _origin = flight._bounds(overlay);
    }

    // Always retain exactly the same child tree, even at rest. In particular
    // a player must not detach its video surface when the transition settles.
    final matrix = Matrix4.identity();
    RRect? clip;
    Widget? lift;
    var incoming = 1.0;
    final origin = _origin;
    if (moving && origin != null) {
      final dragging = popGestureInProgress;
      final progress = dragging
          ? animation.value
          : Curves.easeInOut.transform(animation.value);
      final size = overlay.size;
      // The app's Cupertino edge is physically left even in RTL. Follow the
      // finger to the right, exposing the black slot. As the page approaches
      // its card, ease the same translation back to zero. At both ends this
      // matches the non-interactive path exactly, including cancellation.
      final shift = dragging
          ? Offset(
              (size.width - origin.visible.left) *
                  (1 - progress) *
                  Curves.easeInOut.transform(math.min(1.0, progress * 2)),
              0,
            )
          : Offset.zero;
      Rect expand(Rect start) =>
          Rect.lerp(start, Offset.zero & size, progress)!.shift(shift);
      final rect = expand(origin.visible);
      final scale = math.max(
        rect.width / size.width,
        rect.height / size.height,
      );
      // Overlap the two fades slightly so the background never flashes
      // between the card and page. Finish while the page is still clipped.
      // Quantize once: 0/255 bypass fractional compositing and hit test
      // visibility matches what the engine actually paints.
      final t = math.min(1.0, progress / .75);
      incoming = (t * 255).round() / 255;
      final source = flight._box.target;
      if (incoming > 0 &&
          source is _OriginOpacity &&
          source.attached &&
          source.hasSize &&
          !source.size.isEmpty) {
        source
          ..activeFlight = _owner
          ..opacity = 0;
        if (incoming < 1) {
          // Keep the face in its natural aspect, even for wide episodes or
          // a card partially clipped by a rail. Only the clip morphs shape.
          final face = expand(origin.card);
          final factor = math.max(
            face.width / source.size.width,
            face.height / source.size.height,
          );
          final at = face.center - source.size.center(Offset.zero) * factor;
          lift = Positioned.fromRect(
            rect: Offset.zero & source.size,
            child: Transform(
              transform: Matrix4.identity()
                ..translateByDouble(at.dx, at.dy, 0, 1)
                ..scaleByDouble(factor, factor, 1, 1),
              child: _PageFade(
                key: const ValueKey('card-flight-lift'),
                opacity: 1 - (t * t * 255).round() / 255,
                child: _LiftedCard(flight._box, _owner),
              ),
            ),
          );
        }
      } else {
        _restoreCard();
      }
      matrix
        ..translateByDouble(
          rect.center.dx - size.width * scale / 2,
          rect.top,
          0,
          1,
        )
        ..scaleByDouble(scale, scale, 1, 1);
      clip = RRect.fromRectAndRadius(
        rect,
        Radius.circular(12 * (1 - progress)),
      );
    }
    final content = ClipRRect(
      key: const ValueKey('card-flight-clip'),
      clipper: clip == null ? null : _PageClipper(clip),
      clipBehavior: clip == null ? Clip.none : Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          ?lift,
          Transform(
            key: const ValueKey('card-flight-page'),
            transform: matrix,
            child: _PageFade(opacity: incoming, child: child),
          ),
        ],
      ),
    );
    // Retain the application's Cupertino edge recognizer and predictive back
    // handling, but never stack the stock slide/zoom on the card's expansion.
    return super.buildTransitions(
      context,
      kAlwaysCompleteAnimation,
      secondaryAnimation,
      content,
    );
  }
}

class _PageClipper extends CustomClipper<RRect> {
  const _PageClipper(this.rect);

  final RRect rect;

  @override
  RRect getClip(Size size) => rect;

  @override
  bool shouldReclip(_PageClipper oldClipper) => rect != oldClipper.rect;
}
