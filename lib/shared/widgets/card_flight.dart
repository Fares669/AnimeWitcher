import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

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
    final launch = _Launch(CardFlight._(box, identity, reduced));
    return runZoned(action, zoneValues: {CardFlight: launch});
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
  Rect? _bounds(RenderBox overlay) {
    final source = _box.target;
    if (source == null ||
        !source.attached ||
        !source.hasSize ||
        source.size.isEmpty) {
      return null;
    }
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
        bounds = bounds.intersect(local);
        if (bounds.isEmpty) return null;
      }
    }
    return bounds;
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
  Rect? _origin;
  bool _checked = false;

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
    final origin = _origin;
    if (moving && origin != null) {
      final progress = popGestureInProgress
          ? animation.value
          : Curves.easeInOut.transform(animation.value);
      final size = overlay.size;
      final rect = Rect.lerp(origin, Offset.zero & size, progress)!;
      final scale = math.max(
        rect.width / size.width,
        rect.height / size.height,
      );
      // Expose the card at rest, never a mostly-black miniature page. Reveal
      // the first few pixels inside the same clip, without a second layer.
      final remaining = math.max(0.0, 1 - animation.value * 5);
      matrix
        ..translateByDouble(
          rect.center.dx - size.width * scale / 2,
          rect.top + origin.height * remaining * remaining,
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
      child: Transform(transform: matrix, child: child),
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
