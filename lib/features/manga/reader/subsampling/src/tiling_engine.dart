import 'dart:ui' as ui;

import '../ffi_image_decoder.dart';

/// Represents an image tile in the grid
class Tile {
  final ui.Rect sRect;
  final int sampleSize;
  bool visible = false;
  bool loading = false;
  ({ui.Image image, ui.Rect sourceRect})? _pixels;

  ({ui.Image image, ui.Rect sourceRect})? get pixels => _pixels;

  ui.Image? get image => _pixels?.image;

  set image(ui.Image? value) {
    _pixels = value == null
        ? null
        : (
            image: value,
            sourceRect: ui.Rect.fromLTWH(
              0,
              0,
              value.width.toDouble(),
              value.height.toDouble(),
            ),
          );
  }

  Tile({required this.sRect, required this.sampleSize});

  /// Releases the graphical memory of the tile
  void dispose({bool cancelQueued = true}) {
    image?.dispose();
    image = null;
    if (loading) {
      if (cancelQueued) ffiImageDecoder.cancel(this);
      loading = false;
    }
  }
}

/// Manages tiling partition and memory recycling
class TilingEngine {
  Map<int, List<Tile>> tileMap = {};
  int fullImageSampleSize = 1;
  int? _detailSampleSize;

  List<Tile> get baseTiles => tileMap[fullImageSampleSize] ?? const [];
  List<Tile> get detailTiles => tileMap[_detailSampleSize] ?? const [];

  /// Initializes the tile grid for different sampleSizes (powers of 2)
  void initialiseTileMap({
    required int sWidth,
    required int sHeight,
    required double maxTileWidth,
    required double maxTileHeight,
    required int baseSampleSize,
    required double viewWidth,
    required double viewHeight,
  }) {
    // The map stays with this engine; dispose clears every retired grid.
    dispose();
    fullImageSampleSize = baseSampleSize;
    int sampleSize = fullImageSampleSize;

    while (true) {
      // A grid of tiles, none decoding to more than the maximum tile size.
      // One tile for the whole image made a tall webtoon page — 800 by
      // 15,000 pixels — a single texture taller than the graphics card
      // takes, and the page stayed black in the long-strip modes.
      final tileWidth = maxTileWidth * sampleSize;
      final tileHeight = maxTileHeight * sampleSize;
      final tiles = <Tile>[];
      for (var top = 0.0; top < sHeight; top += tileHeight) {
        for (var left = 0.0; left < sWidth; left += tileWidth) {
          tiles.add(
            Tile(
              sRect: ui.Rect.fromLTRB(
                left,
                top,
                (left + tileWidth).clamp(0, sWidth).toDouble(),
                (top + tileHeight).clamp(0, sHeight).toDouble(),
              ),
              sampleSize: sampleSize,
            )..visible = sampleSize == fullImageSampleSize,
          );
        }
      }
      tileMap[sampleSize] = tiles;

      if (sampleSize == 1) {
        break;
      } else {
        sampleSize = sampleSize ~/ 2;
      }
    }
  }

  /// Updates visibility and loads tiles.
  /// Keeps loaded tiles visible without disposing them on scroll to ensure 0 FFI overhead during panning.
  bool refreshRequiredTiles({
    required double scale,
    required ui.Offset vTranslate,
    required ui.Size viewSize,
    required int rotation,
    required int sWidth,
    required int sHeight,
    required int targetSampleSize,
    required void Function(Tile tile)? loadTileCallback,
  }) {
    _detailSampleSize = targetSampleSize == fullImageSampleSize
        ? null
        : targetSampleSize;
    var targetHasTiles = false;
    var targetComplete = true;
    for (final entry in tileMap.entries) {
      final tiles = entry.value;

      for (final tile in tiles) {
        if (tile.sampleSize == targetSampleSize) {
          targetHasTiles = true;
          tile.visible = true;
          if (tile.image == null) {
            targetComplete = false;
            if (!tile.loading) loadTileCallback?.call(tile);
          }
        } else if (tile.sampleSize != fullImageSampleSize) {
          tile.visible = false;
          tile.dispose();
        }
      }
    }
    return targetHasTiles && targetComplete;
  }

  /// Re-arm tiles leaving the admitted set without discarding decoded pixels.
  /// Tile tokens belong only to region jobs, not shared dimension readers.
  bool cancelPendingRegionLoads(FfiImageDecoder decoder) {
    Set<Object>? pending;
    for (final grid in tileMap.values) {
      for (final tile in grid) {
        if (!tile.loading) continue;
        (pending ??= <Object>{}).add(tile);
        tile.loading = false;
      }
    }
    if (pending == null) return false;
    decoder.cancelRegionJobs(pending);
    return true;
  }

  /// Determines if the base layer is completely loaded
  bool isBaseLayerReady() {
    final baseGrid = tileMap[fullImageSampleSize];
    if (baseGrid == null || baseGrid.isEmpty) return false;
    for (final tile in baseGrid) {
      if (tile.image == null) return false;
    }
    return true;
  }

  /// Disposes of all tiles
  void dispose() {
    Tile? firstPending;
    Set<Object>? pending;
    for (final grid in tileMap.values) {
      for (final tile in grid) {
        if (tile.loading) {
          final first = firstPending;
          if (first == null) {
            firstPending = tile;
          } else {
            (pending ??= <Object>{first}).add(tile);
          }
        }
        tile.dispose(cancelQueued: false);
      }
    }
    if (pending != null) {
      ffiImageDecoder.cancelRegionJobs(pending);
    } else if (firstPending != null) {
      ffiImageDecoder.cancel(firstPending);
    }
    tileMap.clear();
    _detailSampleSize = null;
  }
}
