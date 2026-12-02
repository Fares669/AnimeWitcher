import 'dart:typed_data';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/features/settings/presentation/account_image_crop_screen.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  const stock = bool.fromEnvironment('STOCK_CROP_SATURATION');
  for (final kind in AnimeWitcherProfileImageKind.values) {
    testWidgets('saturated crop samples keep the same frame on ${kind.name}', (
      tester,
    ) async {
      final boundary = GlobalKey();
      final pixels = img.Image(width: 360, height: 300, numChannels: 4);
      for (var y = 0; y < pixels.height; y++) {
        for (var x = 0; x < pixels.width; x++) {
          pixels.setPixelRgba(
            x,
            y,
            (x * 37 + y * 17) & 255,
            (x * 19 + y * 23) & 255,
            (x * 11 + y * 7) & 255,
            160 + ((x + y) & 63),
          );
        }
      }
      final encoded = img.encodePng(pixels);
      var closed = false;
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    await showAnimeWitcherAccountImageCropper(
                      context,
                      bytes: encoded,
                      kind: kind,
                    );
                    closed = true;
                  },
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
      for (var i = 0; i < 250 && slider.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 8)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(slider, findsOneWidget);
      await tester.pumpAndSettle();
      final canvas = find.byWidgetPredicate(
        (w) => w is GestureDetector && w.onScaleUpdate != null,
      );
      expect(canvas, findsOneWidget);
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      Future<String> digest() async => (await tester.runAsync(() async {
        final screenshot = await render.toImage();
        try {
          return sha256
              .convert(Uint8List.sublistView((await screenshot.toByteData())!))
              .toString();
        } finally {
          screenshot.dispose();
        }
      }))!;

      final start = tester.getCenter(canvas);
      final gesture = await tester.startGesture(start);
      await gesture.moveTo(start + const Offset(45, 0));
      await tester.pump();
      final initial = await digest();
      final clampedPointer = start + const Offset(220, 0);
      await gesture.moveTo(clampedPointer);
      await tester.pump();
      final atEdge = await digest();
      expect(atEdge, isNot(initial));
      var previous = tester.widget<Slider>(slider);
      var dragBuilds = 0;
      for (var sample = 1; sample <= 20; sample++) {
        await gesture.moveTo(clampedPointer + Offset(sample.toDouble(), 0));
        await tester.pump(const Duration(milliseconds: 16));
        final current = tester.widget<Slider>(slider);
        if (!identical(previous, current)) dragBuilds++;
        previous = current;
      }
      expect(await digest(), atEdge);
      // Moving away from the limit must still move the crop immediately.
      await gesture.moveTo(start + const Offset(55, 0));
      await tester.pump();
      final returned = await digest();
      expect(returned, isNot(atEdge));
      await gesture.up();
      await tester.pumpAndSettle();

      tester.widget<Slider>(slider).onChanged!(0.61);
      await tester.pump();
      final beforeDuplicateScale = await digest();
      previous = tester.widget<Slider>(slider);
      var sliderBuilds = 0;
      for (var sample = 0; sample < 8; sample++) {
        previous.onChanged!(0.61);
        await tester.pump(const Duration(milliseconds: 16));
        final current = tester.widget<Slider>(slider);
        if (!identical(previous, current)) sliderBuilds++;
        previous = current;
      }
      expect(await digest(), beforeDuplicateScale);
      previous.onChanged!(0.44);
      await tester.pump();
      final changedScale = await digest();
      expect(changedScale, isNot(beforeDuplicateScale));
      debugPrint(
        'ARTWORK03_WORK ${kind.name} drag_builds=$dragBuilds '
        'slider_builds=$sliderBuilds',
      );
      debugPrint(
        'ARTWORK03_PIXELS ${kind.name} $initial $atEdge $returned '
        '$beforeDuplicateScale $changedScale',
      );
      expect(dragBuilds, stock ? 20 : 0);
      expect(sliderBuilds, stock ? 8 : 0);

      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}
