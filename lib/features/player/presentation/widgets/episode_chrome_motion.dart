import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart' show RenderProxyBox;

/// Only the moving portrait controls need the insets hidden from the inline
/// player. Read the shared clock during layout, not on every widget build.
class EpisodeChromeMotion extends InheritedWidget {
  const EpisodeChromeMotion({
    required this.progress,
    required this.insets,
    required super.child,
    super.key,
  });

  final Animation<double>? progress;
  final EdgeInsets insets;

  static EpisodeChromeMotion? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<EpisodeChromeMotion>();

  static bool movingOf(BuildContext context) =>
      maybeOf(context)?.progress != null;

  @override
  bool updateShouldNotify(EpisodeChromeMotion oldWidget) =>
      progress != oldWidget.progress || insets != oldWidget.insets;
}

/// The play row is centered on the picture, not the gap between the bars.
class EpisodeTransportCenter extends StatelessWidget {
  const EpisodeTransportCenter({
    required this.expanded,
    required this.child,
    super.key,
  });
  final bool expanded;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final moving = EpisodeChromeMotion.movingOf(context);
    return Center(
      child: _BarLayer(
        moving: moving,
        // Continue the inline 12 dp clearance while the controls share a row.
        child: Padding(
          padding: EdgeInsets.only(bottom: moving && expanded ? 12 : 0),
          child: child,
        ),
      ),
    );
  }
}

/// Reserve the full vertical interval for the picture even when the inline
/// player is still too short for both full-screen scrims.
class EpisodeChromeBars extends StatelessWidget {
  const EpisodeChromeBars({
    required this.touchEpisode,
    required this.expanded,
    required this.top,
    required this.bottom,
    super.key,
  });
  final bool touchEpisode;
  final bool expanded;
  final Widget top;
  final Widget bottom;

  @override
  Widget build(BuildContext context) {
    final flight = touchEpisode ? EpisodeChromeMotion.maybeOf(context) : null;
    final progress = flight?.progress;
    final moving = progress != null;
    if (flight == null) {
      return Column(
        children: [
          top,
          const Expanded(child: SizedBox.expand()),
          bottom,
        ],
      );
    }
    return CustomMultiChildLayout(
      delegate: _EpisodeBarLayout(progress, flight.insets, expanded),
      children: [
        LayoutId(
          id: AxisDirection.up,
          child: _BarLayer(moving: moving, child: top),
        ),
        LayoutId(
          id: AxisDirection.down,
          child: _BarLayer(moving: moving, child: bottom),
        ),
      ],
    );
  }
}

// A moving frame starts below the status bar and reaches the home indicator
// only at the end. Use its own easing so Back and the edge controls never
// jump into the notch or reserve the safe areas twice.
class _EpisodeBarLayout extends MultiChildLayoutDelegate {
  _EpisodeBarLayout(this.progress, this.insets, this.expanded);
  final bool expanded;
  final Animation<double>? progress;
  final EdgeInsets insets;

  @override
  void performLayout(Size size) {
    final t = progress == null
        ? 0.0
        : Curves.easeInOut.transform(progress!.value) - (expanded ? 1 : 0);
    final bounds = BoxConstraints.tightFor(width: size.width);
    layoutChild(AxisDirection.up, bounds);
    final bottom = layoutChild(AxisDirection.down, bounds);
    positionChild(AxisDirection.up, Offset(0, insets.top * t));
    positionChild(
      AxisDirection.down,
      Offset(0, size.height - bottom.height - insets.bottom * t),
    );
  }

  @override
  bool shouldRelayout(_EpisodeBarLayout oldDelegate) =>
      oldDelegate.insets != insets ||
      oldDelegate.progress != progress ||
      oldDelegate.expanded != expanded;
}

// The picture changes size each tick, but its bars mostly translate. Retain
// their paint and the center row while moving, not a second video surface.
// Release the temporary layers when the picture comes to rest.
class _BarLayer extends SingleChildRenderObjectWidget {
  const _BarLayer({required this.moving, required super.child});

  final bool moving;

  @override
  _RenderBarLayer createRenderObject(BuildContext context) =>
      _RenderBarLayer(moving);

  @override
  void updateRenderObject(BuildContext context, _RenderBarLayer renderObject) =>
      renderObject.moving = moving;
}

class _RenderBarLayer extends RenderProxyBox {
  _RenderBarLayer(this._moving);
  bool _moving;

  @override
  bool get isRepaintBoundary => _moving;

  set moving(bool value) {
    if (_moving == value) return;
    _moving = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }
}
