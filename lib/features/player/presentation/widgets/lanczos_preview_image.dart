import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Retain the original provider/decoder/backing store; never encode, read
/// GPU pixels to the CPU, or resample in response to moving the swipe divider.
Widget lanczosPreviewFrame(
  BuildContext context,
  Widget child,
  int? frame,
  bool sync,
) {
  if (child is! RawImage || child.image == null) return child;
  final image = child.image!;
  return LayoutBuilder(
    builder: (context, box) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final w = (box.maxWidth * dpr).round(), h = (box.maxHeight * dpr).round();
      if (w <= 0 || h <= 0) return child;
      return _Preview(image: image, w: w, h: h, dpr: dpr, child: child);
    },
  );
}

Future<ui.FragmentProgram>? _program;

class _Preview extends StatefulWidget {
  const _Preview({
    required this.image,
    required this.w,
    required this.h,
    required this.dpr,
    required this.child,
  });
  final ui.Image image;
  final double dpr;
  final int w, h;
  final Widget child;
  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  int _revision = 0;
  bool _running = false;
  ui.Image? _ready;
  @override
  void initState() {
    super.initState();
    _request();
  }

  @override
  void didUpdateWidget(_Preview old) {
    super.didUpdateWidget(old);
    if (!old.image.isCloneOf(widget.image) ||
        (old.w, old.h) != (widget.w, widget.h))
      _request();
  }

  void _request() {
    ++_revision;
    _ready?.dispose();
    _ready = null;
    if (!_running) unawaited(_prepare());
  }

  Future<void> _prepare() async {
    _running = true;
    final id = _revision;
    final w = widget.w, h = widget.h;
    var current = widget.image.clone();
    try {
      final origScale = math.max(w / current.width, h / current.height);
      if ((origScale - 1).abs() < 1e-10 ||
          w * h > 8 * 1024 * 1024 ||
          w > 8192 ||
          h > 8192)
        return;
      final effect = await (_program ??= ui.FragmentProgram.fromAsset(
        'shaders/preview_lanczos.frag',
      ));
      if (!mounted || id != _revision) return;
      Future<void> pass(
        int x,
        int y,
        double dx,
        double dy,
        bool vertical,
      ) async {
        final shader = effect.fragmentShader()
          ..setFloat(0, current.width.toDouble())
          ..setFloat(1, current.height.toDouble())
          ..setFloat(2, x.toDouble())
          ..setFloat(3, y.toDouble())
          ..setFloat(4, dx)
          ..setFloat(5, dy)
          ..setFloat(6, vertical ? 1 : 0)
          ..setImageSampler(0, current);
        final recorder = ui.PictureRecorder();
        final rect = ui.Rect.fromLTWH(0, 0, x.toDouble(), y.toDouble());
        ui.Canvas(recorder).drawRect(rect, ui.Paint()..shader = shader);
        final picture = recorder.endRecording();
        try {
          final next = await picture.toImage(x, y);
          current.dispose();
          current = next;
        } finally {
          picture.dispose();
          shader.dispose();
        }
      }

      while (math.max(w / current.width, h / current.height) < .125) {
        final smallerH = (current.height / 4).ceil(),
            smallerW = (current.width / 4).ceil();
        await pass(current.width, smallerH, 1, current.height / smallerH, true);
        if (!mounted || id != _revision) return;
        await pass(
          smallerW,
          current.height,
          current.width / smallerW,
          1,
          false,
        );
        if (!mounted || id != _revision) return;
      }
      final scale = math.max(w / current.width, h / current.height);
      await pass(current.width, h, 1, 1 / scale, true);
      if (!mounted || id != _revision) return;
      await pass(w, h, 1 / scale, 1, false);
      if (!mounted || id != _revision) return;
      setState(() {
        _ready = current.clone();
      });
    } catch (_) {
      // No shader support or surface lost. Use the exact decoded-pixel view;
      // do not attribute an unverified bilinear fallback to either engine.
    } finally {
      current.dispose();
      _running = false;
      if (mounted && id != _revision) unawaited(_prepare());
    }
  }

  @override
  void dispose() {
    ++_revision;
    _ready?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _ExactPixels(
    image: _ready ?? widget.image,
    dpr: widget.dpr,
    child: widget.child,
  );
}

// The child owns the codec, semantics, sizing and image-cache handles.
// Override paint instead of painting a second copy of the complete image.
class _ExactPixels extends SingleChildRenderObjectWidget {
  const _ExactPixels({
    required this.image,
    required this.dpr,
    required super.child,
  });
  final ui.Image image;
  final double dpr;
  @override
  _RenderPixels createRenderObject(BuildContext context) =>
      _RenderPixels(image, dpr);
  @override
  void updateRenderObject(BuildContext context, _RenderPixels render) {
    render.update(image, dpr);
  }
}

class _RenderPixels extends RenderProxyBox {
  _RenderPixels(this.image, this.dpr);
  ui.Image image;
  double dpr;
  void update(ui.Image next, double scale) {
    image = next;
    dpr = scale;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final w = math.min(image.width, (size.width * dpr).round());
    final h = math.min(image.height, (size.height * dpr).round());
    if (w <= 0 || h <= 0) return;
    final src = Rect.fromLTWH(
      ((image.width - w) ~/ 2).toDouble(),
      ((image.height - h) ~/ 2).toDouble(),
      w.toDouble(),
      h.toDouble(),
    );
    final dst = Rect.fromCenter(
      center: offset + size.center(Offset.zero),
      width: w / dpr,
      height: h / dpr,
    );
    context.canvas.drawImageRect(
      image,
      src,
      dst,
      Paint()..filterQuality = FilterQuality.none,
    );
  }
}
