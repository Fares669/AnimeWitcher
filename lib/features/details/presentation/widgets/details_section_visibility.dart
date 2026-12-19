import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

bool detailsSectionIsOnScreen(BuildContext context) {
  final object = context.findRenderObject();
  if (object is! RenderBox || !object.hasSize || !object.attached) {
    return false;
  }

  final inScrollViewport = detailsSectionIntersectsScrollViewport(
    object,
    viewport: RenderAbstractViewport.maybeOf(object),
    position: Scrollable.maybeOf(context)?.position,
  );
  if (inScrollViewport != null) return inScrollViewport;

  final section = object.localToGlobal(Offset.zero) & object.size;
  if (section.isEmpty) return false;
  return section.overlaps(Offset.zero & MediaQuery.sizeOf(context));
}

/// Tests section bounds in the supplied scroll viewport, or returns null
/// when the caller must fall back to screen coordinates.
bool? detailsSectionIntersectsScrollViewport(
  RenderBox section, {
  required RenderAbstractViewport? viewport,
  required ScrollPosition? position,
}) {
  if (viewport == null ||
      position == null ||
      !position.hasPixels ||
      !position.hasContentDimensions) {
    return null;
  }

  // Sliver viewports do not always apply their scroll offset to
  // [RenderBox.localToGlobal]. Use the viewport reveal offset instead.
  final leading = viewport.getOffsetToReveal(section, 0).offset;
  final trailing = leading + section.size.height;
  final viewStart = position.pixels;
  final viewEnd = viewStart + position.viewportDimension;
  return leading < viewEnd && trailing > viewStart;
}
