import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/features/manga/reader/subsampling/ffi_image_decoder.dart';
import 'package:flutter_test/flutter_test.dart';

int _channel(int x, int y, int c) => (13 * x + 7 * y + 71 * c) & 255;

Uint8List _bmp(int width, int height, {required bool topDown}) {
  const offset = 62;
  final bytes = Uint8List(offset + width * height * 4);
  final header = ByteData.sublistView(bytes);
  header
    ..setUint16(0, 0x4d42, Endian.little)
    ..setUint32(2, bytes.length, Endian.little)
    ..setUint32(10, offset, Endian.little)
    ..setUint32(14, 40, Endian.little)
    ..setInt32(18, width, Endian.little)
    ..setInt32(22, topDown ? -height : height, Endian.little)
    ..setUint16(26, 1, Endian.little)
    ..setUint16(28, 32, Endian.little);
  for (var y = 0; y < height; y++) {
    final row = topDown ? y : height - y - 1;
    for (var x = 0; x < width; x++) {
      final i = offset + 4 * (row * width + x);
      bytes[i] = _channel(x, y, 2);
      bytes[i + 1] = _channel(x, y, 1);
      bytes[i + 2] = _channel(x, y, 0);
      bytes[i + 3] = _channel(x, y, 3);
    }
  }
  return bytes;
}

Uint8List _expected(DecodeParams p) {
  final bytes = Uint8List(p.pixelBytes);
  for (var y = 0; y < p.pixelHeight; y++) {
    for (var x = 0; x < p.pixelWidth; x++) {
      final i = 4 * (y * p.pixelWidth + x);
      for (var c = 0; c < 4; c++) {
        bytes[i + c] = _channel(
          p.left + x * p.sampleSize,
          p.top + y * p.sampleSize,
          c,
        );
      }
    }
  }
  return bytes;
}

void main() {
  test(
    'full-width BMP tiles preserve exact pixels and reject a short input',
    () async {
      const width = 704;
      const height = 133;
      final temp = await Directory.systemTemp.createTemp('aw_bmp_tile_parity_');
      final decoder = FfiImageDecoder();
      addTearDown(() async {
        await decoder.stop();
        await temp.delete(recursive: true);
      });
      for (final topDown in [true, false]) {
        final file = File('${temp.path}/$topDown.bmp');
        final bytes = _bmp(width, height, topDown: topDown);
        await file.writeAsBytes(bytes);
        for (final (left, top, right, bottom, sample) in [
          (0, 9, width, height - 11, 1), // full width across several batches
          (0, 9, width, height - 11, 2), // sampling retains the prior route
          (3, 9, width - 7, height - 11, 1), // partial width
          (0, 9, width, 15, 1), // short tile
        ]) {
          final p = DecodeParams(
            filePath: file.path,
            left: left,
            top: top,
            right: right,
            bottom: bottom,
            sampleSize: sample,
          );
          final result = (await decoder.decodeRegionAsync(p))!;
          try {
            expect(result.error, isNull);
            final actual = Pointer<Uint8>.fromAddress(result.pointerAddress!)
                .asTypedList(p.pixelBytes);
            expect(actual, _expected(p));
          } finally {
            result.dispose();
          }
        }
        final short = File('${temp.path}/short-$topDown.bmp');
        await short.writeAsBytes(
          Uint8List.sublistView(bytes, 0, bytes.length ~/ 2),
        );
        final missing = (await decoder.decodeRegionAsync(
          DecodeParams(
            filePath: short.path,
            left: 0,
            top: 0,
            right: width,
            bottom: height,
            sampleSize: 1,
          ),
        ))!;
        expect(missing.error, 'Region decoding failed.');
        expect(missing.pointerAddress, isNull);
        expect(decoder.debugReservedTileBytes, 0);
      }
    },
  );

  test('odd top-down full-width tile preserves channels and rejects last-row truncation', () async {
    const width = 703;
    const height = 149;
    final dir = await Directory.systemTemp.createTemp('aw_bmp_topdown_');
    final decoder = FfiImageDecoder();
    addTearDown(() async {
      await decoder.stop();
      await dir.delete(recursive: true);
    });
    final complete = File('${dir.path}/complete.bmp');
    final partial = File('${dir.path}/short.bmp');
    final bytes = _bmp(width, height, topDown: true);
    await complete.writeAsBytes(bytes);
    const top = 3;
    const bottom = 142;
    // Keep all but the last byte of the very last requested row.
    await partial.writeAsBytes(Uint8List.sublistView(bytes, 0, 62 + bottom * width * 4 - 1));
    DecodeParams params(File file) => DecodeParams(
      filePath: file.path,
      left: 0,
      top: top,
      right: width,
      bottom: bottom,
      sampleSize: 1,
    );
    final p = params(complete);
    final valid = (await decoder.decodeRegionAsync(p))!;
    try {
      expect(valid.error, isNull);
      expect(Pointer<Uint8>.fromAddress(valid.pointerAddress!).asTypedList(p.pixelBytes), _expected(p));
    } finally {
      valid.dispose();
    }
    expect(decoder.debugReservedTileBytes, 0);
    final bad = (await decoder.decodeRegionAsync(params(partial)))!;
    expect(bad.error, 'Region decoding failed.');
    expect(bad.pointerAddress, isNull);
    expect(decoder.debugReservedTileBytes, 0);
    final retry = (await decoder.decodeRegionAsync(p))!;
    try {
      expect(retry.error, isNull);
      expect(Pointer<Uint8>.fromAddress(retry.pointerAddress!).asTypedList(p.pixelBytes), _expected(p));
    } finally {
      retry.dispose();
    }
    expect(decoder.debugReservedTileBytes, 0);
  });
}
