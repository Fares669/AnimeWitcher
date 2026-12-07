import 'dart:ui' as ui;

import 'package:animewitcher/features/player/data/preview_lanczos.dart';
import 'package:animewitcher/features/player/presentation/widgets/lanczos_preview_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  testWidgets(
    'physical settings still uses two real shader axes, not a Flutter linear copy',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(100, 80);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      const iw = 12, ih = 8, w = 24, h = 16;
      final original = img.Image(width: iw, height: ih, numChannels: 4);
      for (final p in original) {
        p.setRgba(
          30 + ((p.x + p.y) % 3) * 70,
          24 + ((p.x * 3 + p.y) % 5) * 42,
          18 + ((p.x * p.y) % 7) * 30,
          255,
        );
      }
      final codec = await t.runAsync(
        () => ui.instantiateImageCodec(img.encodePng(original)),
      );
      final input = (await t.runAsync(() => codec!.getNextFrame()))!.image;
      codec!.dispose();
      final key = GlobalKey();
      await t.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 1),
          child: Center(
            child: RepaintBoundary(
              key: key,
              child: SizedBox(
                width: w.toDouble(),
                height: h.toDouble(),
                child: Builder(
                  builder: (c) => lanczosPreviewFrame(
                    c,
                    RawImage(image: input, filterQuality: FilterQuality.none),
                    0,
                    true,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      // Pictures are asynchronous; do not make test clock advancement a GPU fence.
      final expected = previewLanczos3(original, w, h);
      int? maxDiff;
      for (var attempt = 0; attempt < 80; attempt++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await t.pump();
        maxDiff = await t.runAsync<int?>(() async {
          final image =
              await (key.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage(pixelRatio: 1);
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          image.dispose();
          if (data.getUint8(3) == 0) return null;
          var md = 0;
          for (final px in expected) {
            final offset = (px.y * w + px.x) * 4;
            for (final (ch, ref) in [(0, px.r), (1, px.g), (2, px.b)]) {
              final diff = (data.getUint8(offset + ch) - ref).abs().toInt();
              if (diff > md) md = diff;
            }
          }
          return md;
        });
        if (maxDiff != null) break;
      }
      expect(
        maxDiff,
        isNotNull,
        reason: 'The exact-pixel unscaled fallback has an empty top-left.',
      );
      // Flutter SDR intermediate rounds one channel once before the second pass.
      expect(maxDiff, lessThanOrEqualTo(2));
      await t.pumpWidget(const SizedBox());
      input.dispose();
    },
  );
}
