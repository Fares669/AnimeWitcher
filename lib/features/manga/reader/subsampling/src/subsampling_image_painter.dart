import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'tiling_engine.dart';

/// A lightweight render object widget that displays the subsampled image.
/// It replaces the use of CustomPaint to eliminate ephemeral allocations of CustomPainter.
class SubsamplingImageRenderWidget extends LeafRenderObjectWidget {
  final TilingEngine tilingEngine;
  final int tilesRevision;
  final double scale;
  final ui.Offset vTranslate;
  final int rotation;
  final int sWidth;
  final int sHeight;
  final bool showDebug;
  final Color? color;
  final BlendMode? colorBlendMode;
  final FilterQuality filterQuality;
  final Size preferredSize;
  final bool clipToViewport;

  const SubsamplingImageRenderWidget({
    super.key,
    required this.tilingEngine,
    required this.tilesRevision,
    required this.scale,
    required this.vTranslate,
    required this.rotation,
    required this.sWidth,
    required this.sHeight,
    required this.showDebug,
    this.color,
    this.colorBlendMode,
    required this.filterQuality,
    required this.preferredSize,
    this.clipToViewport = false,
  });

  @override
  RenderSubsamplingImage createRenderObject(BuildContext context) {
    return RenderSubsamplingImage(
      tilingEngine: tilingEngine,
      tilesRevision: tilesRevision,
      scale: scale,
      vTranslate: vTranslate,
      rotation: rotation,
      sWidth: sWidth,
      sHeight: sHeight,
      color: color,
      colorBlendMode: colorBlendMode,
      filterQuality: filterQuality,
      preferredSize: preferredSize,
      clipToViewport: clipToViewport,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    RenderSubsamplingImage renderObject,
  ) {
    renderObject
      ..tilingEngine = tilingEngine
      ..tilesRevision = tilesRevision
      ..scale = scale
      ..vTranslate = vTranslate
      ..rotation = rotation
      ..sWidth = sWidth
      ..sHeight = sHeight
      ..color = color
      ..colorBlendMode = colorBlendMode
      ..filterQuality = filterQuality
      ..preferredSize = preferredSize
      ..clipToViewport = clipToViewport;
  }
}

/// The RenderBox responsible for drawing the visible tiles on the Flutter Canvas.
/// It directly handles global transformations (translation, scale, rotation) without allocating intermediate objects at each frame.
class RenderSubsamplingImage extends RenderBox {
  RenderSubsamplingImage({
    required this._tilingEngine,
    required this._tilesRevision,
    required this._scale,
    required this._vTranslate,
    required this._rotation,
    required this._sWidth,
    required this._sHeight,
    this._color,
    this._colorBlendMode,
    required this._filterQuality,
    required this._preferredSize,
    bool clipToViewport = false,
  }) : _clipToViewport = clipToViewport {
    _paint.filterQuality = _filterQuality;
    _syncColorFilter();
  }

  TilingEngine _tilingEngine;
  TilingEngine get tilingEngine => _tilingEngine;
  set tilingEngine(TilingEngine value) {
    if (_tilingEngine == value) return;
    _tilingEngine = value;
    markNeedsPaint();
  }

  int _tilesRevision;
  set tilesRevision(int value) {
    if (_tilesRevision == value) return;
    _tilesRevision = value;
    markNeedsPaint();
  }

  double _scale;
  double get scale => _scale;
  set scale(double value) {
    if (_scale == value) return;
    _scale = value;
    markNeedsPaint();
  }

  ui.Offset _vTranslate;
  ui.Offset get vTranslate => _vTranslate;
  set vTranslate(ui.Offset value) {
    if (_vTranslate == value) return;
    _vTranslate = value;
    markNeedsPaint();
  }

  int _rotation;
  int get rotation => _rotation;
  set rotation(int value) {
    if (_rotation == value) return;
    _rotation = value;
    markNeedsPaint();
  }

  int _sWidth;
  int get sWidth => _sWidth;
  set sWidth(int value) {
    if (_sWidth == value) return;
    _sWidth = value;
    markNeedsLayout();
  }

  int _sHeight;
  int get sHeight => _sHeight;
  set sHeight(int value) {
    if (_sHeight == value) return;
    _sHeight = value;
    markNeedsLayout();
  }

  Color? _color;
  Color? get color => _color;
  set color(Color? value) {
    if (_color == value) return;
    _color = value;
    _syncColorFilter();
    markNeedsPaint();
  }

  BlendMode? _colorBlendMode;
  BlendMode? get colorBlendMode => _colorBlendMode;
  set colorBlendMode(BlendMode? value) {
    if (_colorBlendMode == value) return;
    _colorBlendMode = value;
    _syncColorFilter();
    markNeedsPaint();
  }

  FilterQuality _filterQuality;
  FilterQuality get filterQuality => _filterQuality;
  set filterQuality(FilterQuality value) {
    if (_filterQuality == value) return;
    _filterQuality = value;
    _paint.filterQuality = value;
    markNeedsPaint();
  }

  Size _preferredSize;
  Size get preferredSize => _preferredSize;
  set preferredSize(Size value) {
    if (_preferredSize == value) return;
    _preferredSize = value;
    markNeedsLayout();
  }

  bool _clipToViewport;
  set clipToViewport(bool value) {
    if (_clipToViewport == value) return;
    _clipToViewport = value;
    markNeedsPaint();
  }

  final Paint _paint = Paint()..isAntiAlias = true;

  void _syncColorFilter() {
    final color = _color;
    _paint.colorFilter = color == null
        ? null
        : ColorFilter.mode(color, _colorBlendMode ?? BlendMode.srcIn);
  }

  @override
  void performLayout() {
    size = constraints.constrain(_preferredSize);
  }

  @override
  bool hitTestSelf(ui.Offset position) => true;

  @override
  void paint(PaintingContext context, ui.Offset offset) {
    if (_sWidth == 0 || _sHeight == 0) return;

    final canvas = context.canvas;
    canvas.save();

    // Applies the offset specific to the RenderBox
    if (offset != ui.Offset.zero) {
      canvas.translate(offset.dx, offset.dy);
    }

    // 1. Applies base transformations (pan & zoom)
    if (_vTranslate != ui.Offset.zero) {
      canvas.translate(_vTranslate.dx, _vTranslate.dy);
    }
    if (_scale != 1) {
      canvas.scale(_scale, _scale);
    }

    // 2. Handles the image rotation around its logical origin
    if (_rotation == 90) {
      canvas.rotate(pi / 2);
      canvas.translate(0.0, -_sHeight.toDouble());
    } else if (_rotation == 180) {
      canvas.rotate(pi);
      canvas.translate(-_sWidth.toDouble(), -_sHeight.toDouble());
    } else if (_rotation == 270) {
      canvas.rotate(-pi / 2);
      canvas.translate(-_sWidth.toDouble(), 0.0);
    }

    // The base grid always draws first. At most one detail level can be
    // visible on top, so avoid walking unpaintable finer grids on every frame.
    final base = _tilingEngine.baseTiles;
    final detail = _tilingEngine.detailTiles;
    ui.Rect? visible;
    // The production view has a hard ClipRect. Ask for the conservative
    // clip after applying the image transform, and allow for sampling/AA
    // at its edges. Small grids still cost less to draw without a query.
    if (_clipToViewport &&
        base.length + detail.length >= 4 &&
        _scale.isFinite &&
        _scale > 0) {
      final bounds = canvas.getLocalClipBounds();
      if (bounds.isFinite) visible = bounds.inflate(2 + 2 / _scale);
    }
    _paintTiles(canvas, base, visible);
    _paintTiles(canvas, detail, visible);

    canvas.restore();
  }

  void _paintTiles(ui.Canvas canvas, List<Tile> tiles, ui.Rect? visible) {
    for (final tile in tiles) {
      if (visible != null && !visible.overlaps(tile.sRect)) continue;
      final pixels = tile.pixels;
      if (tile.visible && pixels != null) {
        canvas.drawImageRect(
          pixels.image,
          pixels.sourceRect,
          tile.sRect,
          _paint,
        );
      }
    }
  }
}
