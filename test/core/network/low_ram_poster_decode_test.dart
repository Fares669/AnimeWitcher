import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/network/poster_decode_queue.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

final class _HeldNativeCodec implements ui.Codec {
  _HeldNativeCodec(this.delegate, this.id, this.started, this.barrier);

  final ui.Codec delegate;
  final int id;
  final List<int> started;
  final Future<void> barrier;

  @override
  int get frameCount => delegate.frameCount;
  @override
  int get repetitionCount => delegate.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() async {
    started.add(id);
    // Actually dispatch the pinned native codec. Hold its result at the app's
    // first-frame boundary so available permits can be observed deterministically.
    final frame = await delegate.getNextFrame();
    await barrier;
    return frame;
  }

  @override
  void dispose() => delegate.dispose();
}

Future<({Uint8List encoded, String rgba})> _source() async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)
    ..drawColor(const ui.Color(0xff174095), ui.BlendMode.src);
  canvas.drawRect(
    const ui.Rect.fromLTWH(10, 4, 201, 288),
    ui.Paint()..color = const ui.Color(0xffddb937),
  );
  final picture = recorder.endRecording();
  final image = picture.toImageSync(512, 768);
  picture.dispose();
  try {
    final encoded = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    final raw = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    return (
      encoded: Uint8List.sublistView(encoded),
      rgba: sha256.convert(Uint8List.sublistView(raw)).toString(),
    );
  } finally {
    image.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ({Uint8List encoded, String rgba}) source;
  setUpAll(() async => source = await _source());
  tearDown(() => configureArtworkMemoryClass(lowRamAndroid: false));

  for (final constrained in [false, true]) {
    test(
      'actual native poster frames keep FIFO and exact pixels (low RAM: $constrained)',
      () async {
        const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0088_BASELINE');
        configureArtworkMemoryClass(lowRamAndroid: constrained);
        final queue = PosterDecodeQueue.shared;
        expect(queue.activeCount, 0);
        final held = List.generate(6, (_) => Completer<void>());
        final started = <int>[];
        final codecs = <ui.Codec>[];
        final expected = constrained && !baseline ? 2 : 4;
        try {
          for (var i = 0; i < held.length; i++) {
            final native = await ui.instantiateImageCodec(source.encoded);
            codecs.add(
              PosterDecodeCodec.wrap(
                _HeldNativeCodec(native, i, started, held[i].future),
              ),
            );
          }
          final frames = [for (final codec in codecs) codec.getNextFrame()];
          expect(started, List<int>.generate(expected, (i) => i));
          expect(queue.activeCount, expected);
          expect(queue.queuedCount, held.length - expected);
          debugPrint(
            'ARTWORK_0088_NATIVE_FIRST constrained=$constrained active=${started.length}',
          );
          for (final release in held) {
            release.complete();
          }
          for (final result in frames) {
            final frame = await result;
            try {
              expect((frame.image.width, frame.image.height), (512, 768));
              final data = (await frame.image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!;
              expect(
                sha256.convert(Uint8List.sublistView(data)).toString(),
                source.rgba,
              );
            } finally {
              frame.image.dispose();
            }
          }
          expect(started, List<int>.generate(held.length, (i) => i));
          expect(queue.activeCount, 0);
          expect(queue.queuedCount, 0);
        } finally {
          for (final release in held) {
            if (!release.isCompleted) release.complete();
          }
          for (final codec in codecs) {
            codec.dispose();
          }
        }
      },
    );
  }

  test(
    'lowering the shared budget retires existing slots without reordering',
    () async {
      const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0088_BASELINE');
      configureArtworkMemoryClass(lowRamAndroid: false);
      final held = List.generate(6, (_) => Completer<void>());
      final started = <int>[];
      final codecs = <ui.Codec>[];
      try {
        for (var i = 0; i < held.length; i++) {
          final native = await ui.instantiateImageCodec(source.encoded);
          codecs.add(
            PosterDecodeCodec.wrap(
              _HeldNativeCodec(native, i, started, held[i].future),
            ),
          );
        }
        final frames = [for (final codec in codecs) codec.getNextFrame()];
        expect(started, [0, 1, 2, 3]);
        configureArtworkMemoryClass(lowRamAndroid: true);
        held[0].complete();
        (await frames.first).image.dispose();
        await Future<void>.delayed(Duration.zero);
        expect(started, baseline ? [0, 1, 2, 3, 4] : [0, 1, 2, 3]);
        configureArtworkMemoryClass(lowRamAndroid: false);
        await Future<void>.delayed(Duration.zero);
        expect(started, [0, 1, 2, 3, 4]);
        for (final release in held.skip(1)) {
          release.complete();
        }
        for (final result in frames.skip(1)) {
          (await result).image.dispose();
        }
        expect(started, [0, 1, 2, 3, 4, 5]);
        expect(PosterDecodeQueue.shared.activeCount, 0);
      } finally {
        for (final release in held) {
          if (!release.isCompleted) release.complete();
        }
        for (final codec in codecs) {
          codec.dispose();
        }
      }
    },
  );
}
