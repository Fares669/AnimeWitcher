import 'dart:ui' as ui;

import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('default backdrop bands reuse filters across fresh native scenes', (
    tester,
  ) async {
    const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0093_BASELINE');
    tester.view.physicalSize = const Size(400, 440);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final defaults = Set<ui.ImageFilter>.identity();
    final custom = Set<ui.ImageFilter>.identity();
    for (var frame = 0; frame < 3; frame++) {
      final capture = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          key: ValueKey(frame),
          textDirection: frame.isEven ? TextDirection.ltr : TextDirection.rtl,
          child: Center(
            child: RepaintBoundary(
              key: capture,
              child: SizedBox(
                width: 360,
                height: 110 + 15.0 * frame,
                child: Row(
                  children: [
                    for (var header = 0; header < 4; header++)
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (var stripe = 0; stripe < 11; stripe++)
                                  Expanded(
                                    child: ColoredBox(
                                      color: stripe.isEven
                                          ? const Color(0xff104060)
                                          : const Color(0xfffac898),
                                    ),
                                  ),
                              ],
                            ),
                            AppProgressiveHeaderBackdrop(
                              maxSigma: header == 3 ? 17 + 1.0 * frame : 12,
                              foregroundColor: header.isEven
                                  ? Colors.white
                                  : Colors.black,
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final headers = find.byType(AppProgressiveHeaderBackdrop);
      expect(headers, findsNWidgets(4));
      for (var i = 0; i < 4; i++) {
        final filters = tester
            .widgetList<BackdropFilter>(
              find.descendant(
                of: headers.at(i),
                matching: find.byType(BackdropFilter),
              ),
            )
            .map((widget) => widget.filter!)
            .toList();
        expect(filters.toSet(), hasLength(4));
        (i == 3 ? custom : defaults).addAll(filters);
      }
      final boundary =
          capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final digest = await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: frame == 0 ? 1 : 1.5);
        try {
          final rgba = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          return sha256.convert(rgba.buffer.asUint8List()).toString();
        } finally {
          image.dispose();
        }
      });
      expect(digest, isNotNull);
      debugPrint('ARTWORK_0093_RGBA $frame $digest');
    }
    debugPrint(
      'ARTWORK_0093_FILTERS default=${defaults.length} custom=${custom.length}',
    );
    expect(defaults, hasLength(baseline ? 36 : 4));
    expect(custom, hasLength(12));
  });
}
