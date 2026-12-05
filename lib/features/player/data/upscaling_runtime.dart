import 'dart:async';
import 'dart:math' as math;

enum CunnyPlaybackStatus {
  inactive,
  checking,
  active,
  activeNativeSize,
  notNeeded,
  unsupported;

  bool get isProcessing => this == active || this == activeNativeSize;
}

typedef CunnySize = ({int width, int height});
typedef CunnyViewport = ({int width, int height, bool cover});

/// Actual Flutter video viewport, in physical pixels. libmpv's `dwidth`
/// describes the *video*, not the drawable. Only the mpv shader route changes
/// the render target. Metal needs the unscaled decoder-sized input.
typedef CunnySurface = ({
  CunnyViewport? Function() viewport,
  Future<void> Function(CunnySize? size, CunnySize decoded) resize,
});

/// Preserve DAR; a 2x model has no reason to allocate more than a 2x target.
/// Leave rotation/non-square SAR to the standard player rather than warping
/// the model lattice. Both axes must pass the strict 1.3x predicate for a
/// regular 2x inference. DS and Hybrid may otherwise restore
/// the decoded grid and hand it back at source resolution (including downscale
/// and near-1x viewports). Missing geometry is *never* treated as a 1x request.
CunnySize? cunnyTarget({
  required CunnySize decoded,
  required int? displayWidth,
  required int? displayHeight,
  required int? rotation,
  required CunnyViewport? viewport,
  bool restoreAtSourceSize = false,
}) {
  final (width: w, height: h) = decoded;
  if (viewport == null ||
      viewport.width <= 0 ||
      viewport.height <= 0 ||
      w <= 0 ||
      h <= 0 ||
      rotation != 0 ||
      displayWidth != w ||
      displayHeight != h)
    return null;
  final xScale = viewport.width / w;
  final yScale = viewport.height / h;
  final scale = math.min(
    2.0,
    viewport.cover ? math.max(xScale, yScale) : math.min(xScale, yScale),
  );
  final outW = (w * scale).round();
  final outH = (h * scale).round();
  if (outW * 10 <= w * 13 || outH * 10 <= h * 13) {
    return restoreAtSourceSize ? decoded : null;
  }
  return (width: outW, height: outH);
}

/// Avoid races across unrelated asynchronous owners of one mpv shader slot.
/// A new intent invalidates in-flight probes immediately; the next mutation
/// starts only after the previous writer has finished *including* rollback.
class UpscalingMutations {
  Future<void>? _tail;
  int _revision = 0;
  bool get busy => _tail != null;
  void invalidate() => ++_revision;

  Future<void> run(Future<void> Function(bool Function() current) apply) {
    final revision = ++_revision;
    bool current() => revision == _revision;
    final previous = _tail;
    final op = () async {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {
          // A failed previous operation must not strand the off switch.
        }
      }
      if (current()) await apply(current);
    }();
    _tail = op;
    void finish() {
      if (identical(_tail, op)) _tail = null;
    }

    op.then((_) => finish(), onError: (Object _, StackTrace _) => finish());
    return op;
  }
}
