import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// The crop worker already owns the packed RGBA readback. The JPEG encoder
/// only reads this image, so don't reallocate and copy all of its pixel rows.
img.Image accountCropImageFromRgba(Uint8List rgba, int width, int height) {
  assert(width > 0 && height > 0 && rgba.lengthInBytes == width * height * 4);
  final image = img.Image.empty()..data = _CropRgbaData(rgba, width, height);
  image.frames.add(image);
  return image;
}

final class _CropRgbaData extends img.ImageDataUint8 {
  _CropRgbaData(this.data, int width, int height) : super(0, 0, 4) {
    this.width = width;
    this.height = height;
  }

  @override
  final Uint8List data;

  // JPEG asks for this view repeatedly. Preserve its offset and length in the
  // native readback and don't create another view per encoding block.
  @override
  Uint8List toUint8List() => data;
}
