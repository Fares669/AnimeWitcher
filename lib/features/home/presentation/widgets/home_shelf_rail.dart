import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../../../core/utils/responsive_breakpoints.dart';
import '../../../../shared/widgets/paged_rail.dart';

import 'home_section_header.dart';

/// Frames a ready Home shelf from the right without owning the rail or routing.
Widget buildHomeShelfFrame({
  required String title,
  required double railHeight,
  required Widget? rail,
  VoidCallback? onViewAll,
}) => Directionality(
  textDirection: TextDirection.rtl,
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      HomeSectionHeader(
        title: title,
        action: onViewAll == null
            ? null
            : HomeViewAllButton(section: title, onTap: onViewAll),
      ),
      if (rail != null) SizedBox(height: railHeight, child: rail),
    ],
  ),
);

/// Home's uniformly spaced shelves. Retain the reader's place
/// through background refreshes, not a raw pixel offset into unrelated works.
class HomeShelfRail<T> extends StatefulWidget {
  const HomeShelfRail({
    super.key,
    required this.items,
    required this.identity,
    required this.stride,
    required this.gap,
    required this.inset,
    required this.itemBuilder,
    this.clipBehavior = Clip.hardEdge,
  });

  final List<T> items;
  final Object Function(T) identity;
  final double stride;
  final double gap;
  final double inset;
  final IndexedWidgetBuilder itemBuilder;
  final Clip clipBehavior;

  @override
  State<HomeShelfRail<T>> createState() => _HomeShelfRailState<T>();
}

class _HomeShelfRailState<T> extends State<HomeShelfRail<T>> {
  final _controller = ScrollController();

  @override
  void didUpdateWidget(covariant HomeShelfRail<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_controller.hasClients ||
        oldWidget.items.isEmpty ||
        widget.items.isEmpty ||
        (identical(oldWidget.items, widget.items) &&
            oldWidget.stride == widget.stride)) {
      return;
    }
    final position = _controller.position;
    final oldPixels = position.pixels;
    // At the head, allow newly arrived works to lead; never interrupt a fling.
    if (oldPixels <= 0 || position.isScrollingNotifier.value) return;
    final previous = oldWidget.items;
    final index = (oldPixels / oldWidget.stride).floor().clamp(
      0,
      previous.length - 1,
    );
    final anchor = oldWidget.identity(previous[index]);
    final current = widget.items;
    final unchanged =
        index < current.length && widget.identity(current[index]) == anchor;
    if (unchanged && oldWidget.stride == widget.stride) return;

    int? next = unchanged
        ? index
        : current.indexWhere((item) => widget.identity(item) == anchor);
    final sameWork = next >= 0;
    if (!sameWork) {
      // If the selected work vanished, prefer the next surviving one. A
      // complete catalogue replacement starts from the beginning instead.
      final lookup = {
        for (var i = 0; i < current.length; i++) widget.identity(current[i]): i,
      };
      next = null;
      for (int i = index + 1; i < previous.length && next == null; i++) {
        next = lookup[oldWidget.identity(previous[i])];
      }
      for (int i = index - 1; i >= 0 && next == null; i--) {
        next = lookup[oldWidget.identity(previous[i])];
      }
    }
    final partial = sameWork
        ? (oldPixels - index * oldWidget.stride) / oldWidget.stride
        : 0.0;
    final target = ((next ?? 0) + partial) * widget.stride;
    final updating = widget;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(updating, widget) || !_controller.hasClients) {
        return;
      }
      final position = _controller.position;
      // A shortened feed automatically clamps the old pixel offset during
      // layout. That correction is not a new gesture from the viewer.
      final retained = oldPixels.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (position.isScrollingNotifier.value ||
          (position.pixels - retained).abs() > 0.5) {
        return;
      }
      final offset = target
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      if ((position.pixels - offset).abs() > 0.5) _controller.jumpTo(offset);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PagedRail(
    controller: _controller,
    itemCount: widget.items.length,
    itemExtent: widget.stride,
    itemBuilder: widget.itemBuilder,
    clipBehavior: widget.clipBehavior,
    // Preserve the low-RAM Android bound on all handsets. Keep about a
    // viewport plus a card ahead, without mounting several hidden screens.
    cacheExtent: context.isHandset
        ? math.min(
            1200.0,
            math.max(600.0, MediaQuery.sizeOf(context).width + widget.stride),
          )
        : 1200.0,
    // Each child owns its trailing gap inside the fixed stride. Resolve the
    // asymmetric padding in the same direction as the horizontal viewport.
    padding: EdgeInsetsDirectional.only(
      start: widget.inset,
      end: math.max(0.0, widget.inset - widget.gap),
    ).resolve(Directionality.of(context)),
  );
}
