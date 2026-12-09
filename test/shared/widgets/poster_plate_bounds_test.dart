import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/shared/widgets/poster_plate.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'clamped poster glow paint retains exact pixels over real card geometries',
    (tester) async {
      const fixtures = [
        (Size(120, 180), 1.0, Offset.zero, 'بداية'),
        (Size(160, 240), 1.25, Offset(4.25, 5.75), 'Long title for a card'),
        (Size(180.5, 300.75), 2.0, Offset(7.5, 4.25), 'タイトル'),
        (Size(220, 400), 2.5, Offset(12.25, 13.75), 'بداية'),
        (Size(180, 130.5), 1.25, Offset(3.5, 7.5), 'Wide art'),
        (Size(80.25, 80.25), 2.0, Offset(1.25, 2.5), 'Square'),
      ];
      final digests = <String>[];
      for (final (size, dpr, offset, seed) in fixtures) {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.rtl,
            child: Center(
              child: SizedBox.fromSize(
                size: size,
                child: PosterPlate(seed: seed),
              ),
            ),
          ),
        );
        final plate = tester.widget<DecoratedBox>(
          find.descendant(
            of: find.byType(PosterPlate),
            matching: find.byType(DecoratedBox),
          ),
        );
        final painter = plate.decoration.createBoxPainter();
        final digest = await tester.runAsync(() async {
          final recorder = ui.PictureRecorder();
          final canvas = ui.Canvas(recorder)..scale(dpr);
          canvas.drawColor(const Color(0xff402d2f), BlendMode.src);
          debugPrint('ARTWORK_0089_DRAW_BEGIN ${digests.length}');
          painter.paint(
            canvas,
            offset,
            ImageConfiguration(size: size, devicePixelRatio: dpr),
          );
          debugPrint('ARTWORK_0089_DRAW_END ${digests.length}');
          final picture = recorder.endRecording();
          final frame = await picture.toImage(
            ((size.width + offset.dx + 20) * dpr).ceil(),
            ((size.height + offset.dy + 20) * dpr).ceil(),
          );
          picture.dispose();
          try {
            final data = (await frame.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            return sha256.convert(Uint8List.sublistView(data)).toString();
          } finally {
            frame.dispose();
          }
        });
        painter.dispose();
        expect(digest, isNotNull);
        debugPrint('ARTWORK_0089_DRAW_RGBA ${digests.length} $digest');
        digests.add(digest!);
      }
      expect(digests.toSet(), hasLength(fixtures.length));
      expect(tester.takeException(), isNull);
    },
  );
}
