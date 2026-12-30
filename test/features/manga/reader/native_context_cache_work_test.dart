import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/features/manga/reader/subsampling/ffi_image_decoder.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as pixel;

void _writeBmp(File file, int seed, {int height = 40}) {
  const width = 8;
  final bytes = Uint8List(54 + width * height * 4);
  final header = ByteData.sublistView(bytes)
    ..setUint16(0, 0x4d42, Endian.little)
    ..setUint32(2, bytes.length, Endian.little)
    ..setUint32(10, 54, Endian.little)
    ..setUint32(14, 40, Endian.little)
    ..setInt32(18, width, Endian.little)
    ..setInt32(22, -height, Endian.little)
    ..setUint16(26, 1, Endian.little)
    ..setUint16(28, 32, Endian.little);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final [r, g, b, a] = _bmpPixel(seed, x, y);
      header.setUint32(54 + 4 * (y * width + x), (a << 24) | (r << 16) | (g << 8) | b, Endian.little);
    }
  }
  file.writeAsBytesSync(bytes);
}

List<int> _bmpPixel(int seed, int x, int y) => [(seed * 13 + x * 17 + y * 3) & 255, (seed * 7 + y * 11 + x) & 255, (seed * 19 + x * 5 + y) & 255, 255];

List<int> _pngPixel(int seed, int x, int y, int width, int height) {
  if (x < 4 || x >= width - 4 || y < 4 || y >= height - 4) return [255, 255, 255, 255];
  final colors = x <= 18 ? [100 + seed, 40 + seed, 56] : [20, 166, 76 + seed];
  return [...colors, x == 20 && y == 8 ? 254 : 255];
}

void _writePng(File file, int seed, {int width = 39, int height = 32}) {
  final image = pixel.Image(width: width, height: height, numChannels: 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final [r, g, b, a] = _pngPixel(seed, x, y, width, height);
      image.setPixelRgba(x, y, r, g, b, a);
    }
  }
  file.writeAsBytesSync(pixel.encodePng(image));
}

DecodeParams _tile(File file, {bool crop = false, int left = 2, int top = 3, int right = 6, int bottom = 7, int sample = 1}) => DecodeParams(filePath: file.path, left: left, top: top, right: right, bottom: bottom, sampleSize: sample, cropBorders: crop);

Future<DecodeResult> _assertTile(FfiImageDecoder decoder, DecodeParams params, List<int> dimensions, List<int> Function(int, int) expectedPixel, List<String> hashes) async {
  final result = (await decoder.decodeRegionAsync(params))!;
  try {
    expect(result.error, isNull);
    expect(result.pointerAddress, isNotNull);
    expect([result.width, result.height], dimensions);
    expect(decoder.debugReservedTileBytes, params.pixelBytes);
    final exact = <int>[
      for (var y = 0; y < params.pixelHeight; y++)
        for (var x = 0; x < params.pixelWidth; x++)
          ...expectedPixel(params.left + x * params.sampleSize, params.top + y * params.sampleSize),
    ];
    final raw = Pointer<Uint8>.fromAddress(result.pointerAddress!).asTypedList(params.pixelBytes);
    expect(raw, exact);
    hashes.add(sha256.convert(raw).toString());
    return result;
  } catch (_) {
    result.dispose();
    rethrow;
  }
}

Future<void> _assertEnginePixels(DecodeResult held, DecodeParams params, List<int> Function(int, int) expectedPixel, List<String> hashes) async {
  final frame = await held.consumeImage();
  try {
    expect(held.pointerAddress, isNull);
    expect((frame.width, frame.height), (params.pixelWidth, params.pixelHeight));
    final raw = (await frame.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final bytes = raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes);
    expect(bytes, <int>[
      for (var y = 0; y < params.pixelHeight; y++)
        for (var x = 0; x < params.pixelWidth; x++)
          ...expectedPixel(params.left + x * params.sampleSize, params.top + y * params.sampleSize),
    ]);
    hashes.add(sha256.convert(bytes).toString());
  } finally {
    frame.dispose();
  }
}

void main() {
  testWidgets('warm native context bookkeeping retains exact BMP pixels, capacity and ownership', (tester) async {
    await tester.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('aw_native_context_bmp_');
      final decoder = FfiImageDecoder.withTileBudget(1024 * 1024);
      final release = decoder.retainRenderer();
      final hashes = <String>[];
      final files = [for (final name in ['صفحة_true', 'صفحة_false', 'third.bmp', 'fourth.bmp', 'fifth.bmp', 'sixth.bmp']) File('${dir.path}/$name')];
      try {
        for (var i = 0; i < files.length; i++) {
          _writeBmp(files[i], i + 1);
        }
        Future<void> tile(int i, {int? seed, int height = 40, int sample = 1}) async {
          final result = await _assertTile(decoder, _tile(files[i], sample: sample), [8, height], (x, y) => _bmpPixel(seed ?? i + 1, x, y), hashes);
          result.dispose();
          expect(decoder.debugReservedTileBytes, 0);
        }
        for (var i = 0; i < 5; i++) {
          expect(await decoder.getImageDimensionsAsync(files[i].path), [8, 40]);
          await tile(i);
        }
        // Paired instrumentation snapshots exactly this already-warm sequence.
        // ignore: avoid_print
        print('C33_CONTEXT_WARM_BEGIN');
        expect(await decoder.debugNativeCacheEntryCount(), 5);
        expect(await decoder.debugNativeCacheRetainedBufferBytes(), 0);
        for (var i = 0; i < 20; i++) {
          final page = i % 5;
          expect(await decoder.getImageDimensionsAsync(files[page].path), [8, 40]);
          await tile(page, sample: i.isEven ? 1 : 2);
        }
        expect(await decoder.debugNativeCacheEntryCount(), 5);
        // ignore: avoid_print
        print('C33_CONTEXT_WARM_END');
        // Allocation order is A,B,C,D,E; after a warm dimension request A
        // becomes newest. The sixth allocation retires B, NOT A.
        expect(await decoder.getImageDimensionsAsync(files[0].path), [8, 40]);
        files[0].deleteSync();
        files[1].deleteSync();
        expect(await decoder.getImageDimensionsAsync(files[5].path), [8, 40]);
        expect(await decoder.debugNativeCacheEntryCount(), 5);
        final bad = (await decoder.decodeRegionAsync(_tile(files[5], right: 9)))!;
        try {
          expect(bad.error, 'Region decoding failed.');
          expect(bad.pointerAddress, isNull);
          expect(decoder.debugReservedTileBytes, 0);
        } finally {
          bad.dispose();
        }
        await tile(5);
        await tile(0);
        // An unsuccessful new init at count capacity still retires oldest C.
        expect(await decoder.getImageDimensionsAsync(files[1].path), isNull);
        expect(await decoder.debugNativeCacheEntryCount(), 4);
        files[2].deleteSync();
        expect(await decoder.getImageDimensionsAsync(files[2].path), isNull);
        expect(await decoder.debugNativeCacheEntryCount(), 4);
        _writeBmp(files[1], 12, height: 48);
        expect(await decoder.getImageDimensionsAsync(files[1].path), [8, 48]);
        await tile(1, seed: 12, height: 48);
        expect(await decoder.debugNativeCacheEntryCount(), 5);

        final heldParams = _tile(files[0]);
        final held = await _assertTile(decoder, heldParams, [8, 40], (x, y) => _bmpPixel(1, x, y), hashes);
        try {
          release();
          await Future<void>.value();
          expect(await decoder.debugNativeCacheEntryCount(), 0);
          expect(await decoder.debugNativeCacheRetainedBufferBytes(), 0);
          expect(held.pointerAddress, isNotNull);
          expect(decoder.debugReservedTileBytes, heldParams.pixelBytes);
          await _assertEnginePixels(held, heldParams, (x, y) => _bmpPixel(1, x, y), hashes);
          expect(decoder.debugReservedTileBytes, 0);
        } finally {
          held.dispose();
        }
        final reopened = decoder.retainRenderer();
        try {
          expect(await decoder.getImageDimensionsAsync(files[0].path), isNull);
          expect(await decoder.getImageDimensionsAsync(files[1].path), [8, 48]);
          expect(await decoder.debugNativeCacheEntryCount(), 1);
          await decoder.stop();
          expect(await decoder.debugNativeCacheEntryCount(), 0);
          expect(await decoder.getImageDimensionsAsync(files[1].path), [8, 48]);
          await tile(1, seed: 12, height: 48);
          expect(await decoder.debugNativeCacheEntryCount(), 1);
        } finally {
          reopened();
        }
        // ignore: avoid_print
        print('C33_CONTEXT_PIXELS bmp=${sha256.convert(hashes.join(",").codeUnits)} samples=${hashes.length}');
      } finally {
        release();
        try {
          await decoder.stop();
        } finally {
          dir.deleteSync(recursive: true);
        }
      }
    });
  }, skip: !Platform.isLinux, timeout: const Timeout(Duration(seconds: 45)));

  testWidgets('native context retained budget preserves crop keys, LRU and oversized page reuse', (tester) async {
    await tester.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('aw_native_context_png_');
      // Cropped view still owns the uncropped source buffer.
      const small = 39 * 32 * 4;
      const large = 64 * 64 * 4;
      final decoder = FfiImageDecoder.withTileBudget(1024 * 1024, nativeCacheBudget: 2 * small);
      final release = decoder.retainRenderer();
      final hashes = <String>[];
      final files = [for (final name in ['cover_true.png', 'cover_false.png', 'third.png', 'next.png', 'oversize.png']) File('${dir.path}/$name')];
      try {
        for (var i = 0; i < 4; i++) {
          _writePng(files[i], i + 1);
        }
        _writePng(files[4], 5, width: 64, height: 64);
        Future<void> cache(int count, int bytes) async {
          expect(await decoder.debugNativeCacheEntryCount(), count);
          expect(await decoder.debugNativeCacheRetainedBufferBytes(), bytes);
        }
        Future<void> tile(int i, {bool crop = false, bool oversized = false}) async {
          final dims = oversized ? [64, 64] : (crop ? [31, 24] : [39, 32]);
          final params = _tile(files[i], crop: crop);
          final result = await _assertTile(decoder, params, dims, (x, y) => _pngPixel(i + 1, x + (crop ? 4 : 0), y + (crop ? 4 : 0), oversized ? 64 : 39, oversized ? 64 : 32), hashes);
          result.dispose();
          expect(decoder.debugReservedTileBytes, 0);
        }
        expect(await decoder.getImageDimensionsAsync(files[0].path), [39, 32]);
        await tile(0);
        await cache(1, small);
        expect(await decoder.getImageDimensionsAsync(files[0].path, cropBorders: true), [31, 24]);
        await tile(0, crop: true);
        await cache(2, 2 * small);
        await tile(0);
        expect(await decoder.getImageDimensionsAsync(files[1].path), [39, 32]);
        await cache(2, 2 * small);
        files[0].deleteSync();
        expect(await decoder.getImageDimensionsAsync(files[0].path, cropBorders: true), isNull);
        expect(await decoder.getImageDimensionsAsync(files[0].path), [39, 32]);
        await tile(0);
        await cache(2, 2 * small);
        expect(await decoder.getImageDimensionsAsync(files[2].path), [39, 32]);
        files[1].deleteSync();
        expect(await decoder.getImageDimensionsAsync(files[1].path), isNull);
        await tile(0);
        await tile(2);
        await cache(2, 2 * small);

        expect(await decoder.getImageDimensionsAsync(files[4].path), [64, 64]);
        await cache(1, large);
        await tile(4, oversized: true);
        expect(await decoder.getImageDimensionsAsync(files[4].path), [64, 64]);
        await tile(4, oversized: true);
        await cache(1, large);
        // A subsequent normal page can retire that oversized context.
        expect(await decoder.getImageDimensionsAsync(files[3].path), [39, 32]);
        await cache(1, small);
        files[4].deleteSync();
        expect(await decoder.getImageDimensionsAsync(files[4].path), isNull);
        final params = _tile(files[3]);
        final held = await _assertTile(decoder, params, [39, 32], (x, y) => _pngPixel(4, x, y, 39, 32), hashes);
        try {
          release();
          await Future<void>.value();
          await cache(0, 0);
          expect(held.pointerAddress, isNotNull);
          expect(decoder.debugReservedTileBytes, params.pixelBytes);
          await _assertEnginePixels(held, params, (x, y) => _pngPixel(4, x, y, 39, 32), hashes);
          expect(decoder.debugReservedTileBytes, 0);
        } finally {
          held.dispose();
        }
        // ignore: avoid_print
        print('C33_CONTEXT_PIXELS png=${sha256.convert(hashes.join(",").codeUnits)} samples=${hashes.length}');
      } finally {
        release();
        try {
          await decoder.stop();
        } finally {
          dir.deleteSync(recursive: true);
        }
      }
    });
  }, skip: !Platform.isLinux, timeout: const Timeout(Duration(seconds: 45)));
}
