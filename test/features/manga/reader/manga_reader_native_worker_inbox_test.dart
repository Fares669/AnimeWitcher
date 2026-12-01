import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/features/manga/reader/subsampling/ffi_image_decoder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'a decoder restart drains stale replies without revoking an owned tile',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'reader-reply-inbox',
      );
      final source = _bitmap(directory);
      final decoder = FfiImageDecoder.withTileBudget(1024 * 1024);
      addTearDown(() async {
        await decoder.stop();
        directory.deleteSync(recursive: true);
      });

      DecodeParams tile() => DecodeParams(
        filePath: source.path,
        left: 0,
        top: 0,
        right: 4,
        bottom: 4,
        sampleSize: 1,
      );
      await tester.runAsync(() async {
        await decoder.start();
        final held = (await decoder.decodeRegionAsync(tile()))!;
        expect(held.pointerAddress, isNotNull, reason: held.error);
        expect(decoder.debugReservedTileBytes, 64);
        try {
          final stoppedJobs = [
            for (var index = 0; index < 3; index++)
              decoder.decodeRegionAsync(tile()),
          ];
          await Future<void>.value();
          expect(decoder.debugReservedTileBytes, 4 * 64);

          final draining = decoder.stop();
          final freshDimensions = decoder.getImageDimensionsAsync(source.path);
          expect(await freshDimensions, [4, 4]);
          expect(await Future.wait(stoppedJobs), everyElement(isNull));
          await draining;
          expect(decoder.debugReservedTileBytes, 0);

          final fresh = (await decoder.decodeRegionAsync(tile()))!;
          try {
            expect(fresh.pointerAddress, isNotNull, reason: fresh.error);
            expect(decoder.debugReservedTileBytes, 64);
            final oldPixels = await held.consumeImage();
            try {
              expect((oldPixels.width, oldPixels.height), (4, 4));
              final data = (await oldPixels.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!;
              expect(data.buffer.asUint8List().take(4), [131, 99, 69, 255]);
            } finally {
              oldPixels.dispose();
            }
            // Releasing an already-delivered old-generation tile cannot
            // change a reservation belonging to the restarted worker.
            expect(decoder.debugReservedTileBytes, 64);
          } finally {
            fresh.dispose();
          }
          expect(decoder.debugReservedTileBytes, 0);
        } finally {
          held.dispose();
        }
      });
    },
    skip: !Platform.isLinux,
  );
}

File _bitmap(Directory folder) {
  final bytes = Uint8List(54 + 4 * 4 * 4);
  final data = ByteData.sublistView(bytes)
    ..setUint16(0, 0x4d42, Endian.little)
    ..setUint32(2, bytes.length, Endian.little)
    ..setUint32(10, 54, Endian.little)
    ..setUint32(14, 40, Endian.little)
    ..setInt32(18, 4, Endian.little)
    ..setInt32(22, -4, Endian.little)
    ..setUint16(26, 1, Endian.little)
    ..setUint16(28, 32, Endian.little);
  for (var i = 54; i < bytes.length; i += 4) {
    data.setUint32(i, 0xff836345, Endian.little);
  }
  return File('${folder.path}/inbox.bmp')..writeAsBytesSync(bytes);
}
