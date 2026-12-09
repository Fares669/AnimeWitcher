import 'dart:typed_data';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/features/settings/presentation/account_image_crop_screen.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

class _PaintProbe implements Canvas {
  final paints = Set<Paint>.identity();
  int draws = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    for (final paint in invocation.positionalArguments.whereType<Paint>()) {
      paints.add(paint);
      draws++;
    }
  }
}

void main() {
  for (final kind in AnimeWitcherProfileImageKind.values) {
    _registerCropPaintFixture(kind);
  }
}

void _registerCropPaintFixture(AnimeWitcherProfileImageKind kind) {
  testWidgets(
    'crop slider frames keep identical pixels with one source layer: ${kind.name}',
    (tester) async {
      final pixelFixture = Uint8List(360 * 300 * 4);
      for (var y = 0; y < 300; y++) {
        for (var x = 0; x < 360; x++) {
          final i = (y * 360 + x) * 4;
          pixelFixture[i] = (x * 3 + y * 7) & 255;
          pixelFixture[i + 1] = (x * 7 + y * 13) & 255;
          pixelFixture[i + 2] = (x * 5 + y * 17) & 255;
          pixelFixture[i + 3] = 192 + ((x + y) & 63);
        }
      }
      final encoded = img.encodePng(
        img.Image.fromBytes(
          width: 360,
          height: 300,
          bytes: pixelFixture.buffer,
          order: img.ChannelOrder.rgba,
        ),
      );
      final boundary = GlobalKey();
      debugPrint('ARTWORK_0070_GEOMETRY_BEGIN');
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            theme: ThemeData(
              colorSchemeSeed: kind == AnimeWitcherProfileImageKind.avatar
                  ? Colors.blue
                  : Colors.orange,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showAnimeWitcherAccountImageCropper(
                    context,
                    bytes: encoded,
                    kind: kind,
                  ),
                  child: const Text('Open crop'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open crop'));
      await tester.pump();
      final slider = find.byType(Slider);
      for (var i = 0; i < 300 && slider.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 8)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(slider, findsOneWidget);
      await tester.pumpAndSettle();
      final image =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      Future<String> digest() async => (await tester.runAsync(() async {
        final result = await image.toImage();
        try {
          return sha256
              .convert(Uint8List.sublistView((await result.toByteData())!))
              .toString();
        } finally {
          result.dispose();
        }
      }))!;

      final frames = <String>[await digest()];
      final canvas = find.byWidgetPredicate(
        (w) => w is GestureDetector && w.onScaleUpdate != null,
      );
      final layers = find.descendant(
        of: canvas,
        matching: find.byType(CustomPaint),
      );
      expect(layers, findsNWidgets(2));
      // Probe the same overlay painter built by each live slider sample. The
      // real painted Flutter frame below remains the visual parity control.
      final probe = _PaintProbe();
      debugPrint('ARTWORK_0059_SLIDER_BEGIN');
      for (final scale in [0.76, 0.62, 0.48, 0.33, 0.22, 0.55]) {
        // The callback is the same one invoked by a drag, without changing
        // pointer-dependent Ink effects between separate A/B processes.
        tester.widget<Slider>(slider).onChanged!(scale);
        await tester.pump(const Duration(milliseconds: 16));
        final overlay = tester.widget<CustomPaint>(layers.last);
        overlay.painter!.paint(probe, tester.getSize(layers.last));
        frames.add(await digest());
      }
      debugPrint('ARTWORK_0059_SLIDER_END');
      debugPrint('ARTWORK_0070_GEOMETRY_END');
      expect(frames.toSet(), hasLength(7));
      const stock = bool.fromEnvironment('STOCK_CROP_OVERLAY_PAINT');
      expect(probe.paints.length, stock ? 24 : 4);
      expect(
        probe.draws,
        kind == AnimeWitcherProfileImageKind.avatar ? 60 : 84,
      );
      debugPrint(
        'ARTWORK05_PAINT ${kind.name} handles=${probe.paints.length} draws=${probe.draws}',
      );
      debugPrint('ARTWORK_0059_PIXELS ${kind.name} ${frames.join(' ')}');
      expect(tester.takeException(), isNull);
    },
  );
}
