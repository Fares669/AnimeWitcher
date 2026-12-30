import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/features/manga/reader/subsampling/ffi_image_decoder.dart';
import 'package:animewitcher/features/manga/reader/subsampling/src/tiling_engine.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'a large tile holds its staging budget until consumed or discarded',
    (tester) async {
      final temp = Directory.systemTemp.createTempSync('aw_tile_budget_');
      addTearDown(() => temp.deleteSync(recursive: true));
      final source = _bmp(temp);
      final decoder = FfiImageDecoder.withTileBudget(24);
      addTearDown(decoder.stop);

      const bytes = 4 * 4 * 4;
      DecodeParams params({int sample = 1}) => DecodeParams(
        filePath: source,
        left: 0,
        top: 0,
        right: 4,
        bottom: 4,
        sampleSize: sample,
      );

      await tester.runAsync(() async {
        final first = (await decoder.decodeRegionAsync(params()))!;
        expect(first.pointerAddress, isNotNull, reason: first.error);
        expect(decoder.debugReservedTileBytes, bytes);
        try {
          final token = Object();
          final canceled = decoder.decodeRegionAsync(
            params(),
            cancelToken: token,
          );
          var delivered = false;
          final next = decoder.decodeRegionAsync(params()).then((result) {
            delivered = true;
            return result;
          });
          // Zero-pixel metadata requests can still complete while even a
          // single oversized tile owns the staging budget.
          expect(await decoder.getImageDimensionsAsync(source), [4, 4]);
          expect(delivered, isFalse);
          decoder.cancel(token);
          expect((await canceled)?.error, 'Cancelled');
          expect(decoder.debugReservedTileBytes, bytes);
          expect(
            (await decoder.decodeRegionAsync(params(sample: 0)))?.error,
            'Invalid tile size',
          );

          first.dispose();
          first.dispose();
          final second = (await next)!;
          expect(second.pointerAddress, isNotNull, reason: second.error);
          expect(decoder.debugReservedTileBytes, bytes);
          try {
            final image = await second.consumeImage();
            addTearDown(image.dispose);
            expect((image.width, image.height), (4, 4));
            expect(second.pointerAddress, isNull);
            expect(decoder.debugReservedTileBytes, 0);
          } finally {
            second.dispose();
          }
        } finally {
          first.dispose();
        }
      });
    },
    skip: !Platform.isLinux,
  );

  testWidgets(
    'retiring admitted tiles scans unrelated queued regions only once',
    (tester) async {
      final temp = Directory.systemTemp.createTempSync('aw_tile_retire_');
      addTearDown(() => temp.deleteSync(recursive: true));
      final source = _bmp(temp, height: 48);
      final decoder = FfiImageDecoder.withTileBudget(24);
      addTearDown(decoder.stop);
      final engine = TilingEngine()
        ..initialiseTileMap(
          sWidth: 4,
          sHeight: 48,
          maxTileWidth: 4,
          maxTileHeight: 4,
          baseSampleSize: 1,
          viewWidth: 4,
          viewHeight: 48,
        );
      final tiles = engine.baseTiles;
      expect(tiles, hasLength(12));
      DecodeParams params(Tile tile) => DecodeParams(
        filePath: source,
        left: tile.sRect.left.toInt(),
        top: tile.sRect.top.toInt(),
        right: tile.sRect.right.toInt(),
        bottom: tile.sRect.bottom.toInt(),
        sampleSize: tile.sampleSize,
      );

      await tester.runAsync(() async {
        final first = tiles.first..loading = true;
        final held = (await decoder.decodeRegionAsync(
          params(first),
          cancelToken: first,
        ))!;
        expect(held.pointerAddress, isNotNull, reason: held.error);
        expect(decoder.debugReservedTileBytes, 64);
        try {
          // An oversized result holds the staging budget, so every further
          // region remains in the real worker queue until we release it.
          final retiring = [
            for (final tile in tiles.skip(1))
              decoder.decodeRegionAsync(
                params(tile..loading = true),
                cancelToken: tile,
              ),
          ];
          final probes = List.generate(24, (_) => _QueueProbeToken());
          final unrelated = [
            for (final token in probes)
              decoder.decodeRegionAsync(
                params(first),
                cancelToken: token,
              ).then((result) {
                final delivered = result?.pointerAddress != null;
                result?.dispose();
                return delivered;
              }),
          ];
          final dimensions = [
            for (var i = 0; i < 5; i++)
              decoder.getImageDimensionsAsync(source, cancelToken: Object()),
          ];
          await Future<void>.value();
          expect(decoder.debugQueuedDimensions, 1);
          expect(decoder.debugReservedTileBytes, 64);
          for (final probe in probes) {
            probe.reset();
          }

          expect(engine.cancelPendingRegionLoads(decoder), isTrue);
          expect(tiles.every((tile) => !tile.loading), isTrue);
          int comparisons() => probes.fold(0, (sum, p) => sum + p.comparisons);
          int hashes() => probes.fold(0, (sum, p) => sum + p.hashes);
          final compared = comparisons();
          final hashed = hashes();
          // ignore: avoid_print
          print('tile-retirement unrelated equality=$compared hash=$hashed');
          if (const bool.fromEnvironment('CYCLE14_TILE_RETIRE_BASELINE')) {
            expect(compared, 12 * probes.length);
            expect(hashed, 0);
          } else {
            expect(hashed, probes.length);
            expect(compared, lessThan(12 * probes.length));
          }
          expect(engine.cancelPendingRegionLoads(decoder), isFalse);
          expect(comparisons(), compared);
          expect(hashes(), hashed);
          expect((await Future.wait(retiring)).map((r) => r?.error),
              everyElement('Cancelled'));
          final sizes = await Future.wait(dimensions);
          expect(sizes, everyElement([4, 48]));
          expect(sizes[3], isNot(same(sizes[4])));
          expect(held.pointerAddress, isNotNull);
          expect(decoder.debugReservedTileBytes, 64);

          final resumedTile = tiles.last..loading = true;
          final resumed = decoder.decodeRegionAsync(
            params(resumedTile),
            cancelToken: resumedTile,
          ).then((result) {
            final delivered = result?.pointerAddress != null;
            result?.dispose();
            resumedTile.loading = false;
            return delivered;
          });
          final image = await held.consumeImage();
          try {
            expect((image.width, image.height), (4, 4));
          } finally {
            image.dispose();
          }
          expect(await Future.wait(unrelated), everyElement(isTrue));
          expect(await resumed, isTrue);
          expect(decoder.debugReservedTileBytes, 0);
          expect(engine.cancelPendingRegionLoads(decoder), isFalse);
        } finally {
          held.dispose();
        }
      });
    },
    timeout: const Timeout(Duration(seconds: 45)),
    skip: !Platform.isLinux,
  );

  testWidgets('an unsuccessful decode returns its staging budget', (
    tester,
  ) async {
    final temp = Directory.systemTemp.createTempSync('aw_tile_budget_error_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final decoder = FfiImageDecoder.withTileBudget(24);
    addTearDown(decoder.stop);
    DecodeParams params(String filePath) => DecodeParams(
      filePath: filePath,
      left: 0,
      top: 0,
      right: 4,
      bottom: 4,
      sampleSize: 1,
    );
    await tester.runAsync(() async {
      final missing = await decoder.decodeRegionAsync(
        params('${temp.path}/missing.bmp'),
      );
      expect(missing?.error, contains('initialize decoder'));
      expect(decoder.debugReservedTileBytes, 0);
      final next = (await decoder.decodeRegionAsync(params(_bmp(temp))))!;
      expect(next.pointerAddress, isNotNull, reason: next.error);
      next.dispose();
      expect(decoder.debugReservedTileBytes, 0);
    });
  }, skip: !Platform.isLinux);
}

class _QueueProbeToken {
  int comparisons = 0;
  int hashes = 0;

  void reset() {
    comparisons = 0;
    hashes = 0;
  }

  @override
  bool operator ==(Object other) {
    comparisons++;
    return identical(this, other);
  }

  @override
  int get hashCode {
    hashes++;
    return identityHashCode(this);
  }
}

String _bmp(Directory dir, {int height = 4}) {
  final pixels = 4 * height * 4;
  final data = Uint8List(54 + pixels);
  final header = ByteData.sublistView(data)
    ..setUint16(0, 0x4d42, Endian.little)
    ..setUint32(2, data.length, Endian.little)
    ..setUint32(10, 54, Endian.little)
    ..setUint32(14, 40, Endian.little)
    ..setInt32(18, 4, Endian.little)
    ..setInt32(22, -height, Endian.little)
    ..setUint16(26, 1, Endian.little)
    ..setUint16(28, 32, Endian.little);
  // Uniform premultiplied BGRA fixture pixel.
  for (var offset = 54; offset < data.length; offset += 4) {
    header.setUint32(offset, 0xff82643a, Endian.little);
  }
  final file = File('${dir.path}/tile.bmp')..writeAsBytesSync(data);
  return file.path;
}
