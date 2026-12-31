import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Applies the section animation to list controls without managing a ticker.
Widget buildListControlsReveal({
  required Animation<double>? animation,
  required Offset begin,
  Key? key,
  required Widget child,
}) {
  if (animation == null) return child;

  return FadeTransition(
    key: key,
    opacity: animation,
    child: SlideTransition(
      position: Tween<Offset>(
        begin: begin,
        end: Offset.zero,
      ).animate(animation),
      child: child,
    ),
  );
}

/// One mounted list's reveal projection. Every row observes the same
/// parent/tween, but still owns its own paint, hit testing and listeners.
/// The projection is lazy so an empty or pending list does not create it.
final class ListRowRevealMotion {
  ListRowRevealMotion(this._animation, this._begin);

  final Animation<double> _animation;
  final Offset _begin;
  late final Animation<Offset> _position =
      Tween<Offset>(begin: _begin, end: Offset.zero).animate(_animation);

  Widget wrap(Widget child) => ListRowReveal._(
    _position,
    resampleOnReuse: true,
    child: FadeTransition(opacity: _animation, child: child),
  );
}

/// Reveals a row inside an already repaint-isolated sliver child.
///
/// Slide the existing opacity layer rather than repainting its text and art
/// at each new offset. The translation drives paint, hit testing and semantics
/// directly, without rebuilding every mounted row for each controller tick.
class ListRowReveal extends SingleChildRenderObjectWidget {
  const ListRowReveal._(
    this._position, {
    bool resampleOnReuse = false,
    required super.child,
  }) : _resampleOnReuse = resampleOnReuse;

  static Widget wrap({
    required Animation<double>? animation,
    required Offset begin,
    required Widget child,
  }) {
    if (animation == null) return child;
    return ListRowReveal._(
      Tween<Offset>(begin: begin, end: Offset.zero).animate(animation),
      child: FadeTransition(opacity: animation, child: child),
    );
  }

  final Animation<Offset> _position;
  final bool _resampleOnReuse;

  @override
  RenderListRowSlide createRenderObject(BuildContext context) =>
      RenderListRowSlide(_position);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderListRowSlide renderObject,
  ) {
    if (_resampleOnReuse) {
      renderObject._updateSharedMotion(_position);
    } else {
      renderObject.position = _position;
    }
  }
}

/// The paint-time translation used by [ListRowReveal].
class RenderListRowSlide extends RenderFractionalTranslation {
  RenderListRowSlide(this._position) : super(translation: _position.value);

  Animation<Offset> _position;
  set position(Animation<Offset> value) {
    if (value == _position) return;
    if (attached) _position.removeListener(_slide);
    _position = value;
    if (attached) _position.addListener(_slide);
    _slide();
  }

  void _updateSharedMotion(Animation<Offset> value) {
    if (identical(value, _position)) {
      // The previous per-row projection was recreated on each config
      // update, which also resampled its value. Preserve that read without
      // removing and re-adding a listener to the same parent.
      _slide();
    } else {
      position = value;
    }
  }

  void _slide() => translation = _position.value;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _position.addListener(_slide);
    _slide();
  }

  @override
  void detach() {
    _position.removeListener(_slide);
    super.detach();
  }
}
