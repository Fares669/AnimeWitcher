import 'dart:ui' as ui;

/// Renders a crop and releases its recorded native picture even if rendering
/// fails. The caller owns the returned image.
Future<ui.Image> rasterizeAccountCropPicture(
  ui.Picture picture,
  int width,
  int height,
) async {
  try {
    return await picture.toImage(width, height);
  } finally {
    picture.dispose();
  }
}
