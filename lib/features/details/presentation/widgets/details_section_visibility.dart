import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

bool detailsSectionIsOnScreen(BuildContext context) {
  final object = context.findRenderObject();
  if (object is! RenderBox || !object.hasSize || !object.attached) {
    return false;
  }

  // Sliver viewports do not always apply their scroll offset to
  // [RenderBox.localToGlobal]. Use the viewport reveal offset instead.
  final viewport = RenderAbstractViewport.maybeOf(object);
  final position = Scrollable.maybeOf(context)?.position;
  if (viewport != null &&
      position != null &&
      position.hasPixels &&
      position.hasContentDimensions) {
    final leading = viewport.getOffsetToReveal(object, 0).offset;
    final trailing = leading + object.size.height;
    final viewStart = position.pixels;
    final viewEnd = viewStart + position.viewportDimension;
    return leading < viewEnd && trailing > viewStart;
  }

  final section = object.localToGlobal(Offset.zero) & object.size;
  if (section.isEmpty) return false;
  return section.overlaps(Offset.zero & MediaQuery.sizeOf(context));
}
