// Adapted from Mangayomi reader image-file utilities (Apache-2.0).
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_avif_platform_interface/flutter_avif_platform_interface.dart';
import 'package:path/path.dart' as p;

import '../manga_image_signatures.dart';

final _pendingImageFileWrites = <String, Future<File>>{};
var _imageFileWriteSerial = 0;

Future<File> cacheImageBytesToTempFile({
  required Directory tempDir,
  required String baseName,
  required String extension,
  required FutureOr<Uint8List> Function() bytesProvider,
}) async {
  final file = File(p.join(tempDir.path, '$baseName$extension'));
  // The cache filename identifies the encoded result. A miss already
  // being filled should not run another full PNG/AVIF encode.
  while (true) {
    final existing = _pendingImageFileWrites[file.path];
    if (existing != null) {
      try {
        return await existing;
      } catch (_) {
        // The original caller still receives its failure. Let a waiting
        // caller try its own provider instead of poisoning the shared key.
        if (identical(_pendingImageFileWrites[file.path], existing)) {
          _pendingImageFileWrites.remove(file.path);
        }
        continue;
      }
    }

    final writer = _publishCachedImage(file, bytesProvider);
    _pendingImageFileWrites[file.path] = writer;
    try {
      return await writer;
    } finally {
      if (identical(_pendingImageFileWrites[file.path], writer)) {
        _pendingImageFileWrites.remove(file.path);
      }
    }
  }
}

Future<File> _publishCachedImage(
  File file,
  FutureOr<Uint8List> Function() bytesProvider,
) async {
  if (await file.exists()) return file;

  final sequence = _imageFileWriteSerial++;
  final temporary = File(
    '${file.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.$sequence.tmp',
  );
  try {
    await temporary.writeAsBytes(await bytesProvider(), flush: true);
    // A renderer or another isolate must never open partially encoded data.
    return await temporary.rename(file.path);
  } catch (_) {
    try {
      if (await temporary.exists()) await temporary.delete();
    } catch (_) {}
    rethrow;
  }
}

String detectImageExtension(Uint8List bytes) {
  if (hasJpegSignature(bytes)) return '.jpg';
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4e &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0d &&
      bytes[5] == 0x0a &&
      bytes[6] == 0x1a &&
      bytes[7] == 0x0a) {
    return '.png';
  }
  if (hasWebPSignature(bytes)) return '.webp';
  if (hasGifSignature(bytes)) return '.gif';
  if (isAvifImage(bytes)) return '.avif';
  return '.jpg';
}

bool isAvifImage(Uint8List bytes) {
  if (bytes.length < 12 ||
      bytes[4] != 0x66 ||
      bytes[5] != 0x74 ||
      bytes[6] != 0x79 ||
      bytes[7] != 0x70) {
    return false;
  }
  final boxSize = ByteData.sublistView(bytes, 0, 4).getUint32(0);
  final end = boxSize == 0 || boxSize > bytes.length ? bytes.length : boxSize;
  bool isBrand(int offset) =>
      offset + 4 <= end &&
      bytes[offset] == 0x61 &&
      bytes[offset + 1] == 0x76 &&
      bytes[offset + 2] == 0x69 &&
      (bytes[offset + 3] == 0x66 || bytes[offset + 3] == 0x73);
  if (isBrand(8)) return true;
  for (var offset = 16; offset + 4 <= end; offset += 4) {
    if (isBrand(offset)) return true;
  }
  return false;
}

Future<Uint8List> decodeAvifToPng(Uint8List bytes) async {
  final frame = await FlutterAvifPlatform.api.decodeSingleFrameImage(
    avifBytes: bytes,
  );
  if (frame.width == 0 || frame.height == 0) {
    throw StateError('libavif returned an empty frame');
  }
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    frame.data is Uint8List
        ? frame.data as Uint8List
        : Uint8List.fromList(frame.data),
    frame.width,
    frame.height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  final image = await completer.future;
  try {
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    if (png == null) throw StateError('Failed to encode decoded AVIF as PNG');
    return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
  } finally {
    image.dispose();
  }
}
