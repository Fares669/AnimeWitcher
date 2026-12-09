import 'dart:typed_data';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/features/settings/presentation/account_image_crop_screen.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  testWidgets('removing the crop route during a save leaves no result', (
    tester,
  ) async {
    final source = img.Image(width: 350, height: 210, numChannels: 3);
    img.fill(source, color: img.ColorRgb8(33, 75, 141));
    final encoded = img.encodePng(source);
    final navigator = GlobalKey<NavigatorState>();
    var done = false;
    Uint8List? result;
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showAnimeWitcherAccountImageCropper(
                  context,
                  bytes: encoded,
                  kind: AnimeWitcherProfileImageKind.avatar,
                );
                done = true;
              },
              child: const Text('Open crop'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open crop'));
    await tester.pump();
    final submit = find.widgetWithText(FilledButton, 'استخدام الصورة');
    for (var i = 0; i < 450 && submit.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 8)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(submit, findsOneWidget);
    await tester.pumpAndSettle();

    final cropForm = tester.element(submit);
    final route = ModalRoute.of(cropForm)!;
    final action = tester.widget<FilledButton>(submit).onPressed!;
    debugPrint('ARTWORK_0079_LATE_BEGIN');
    action();
    navigator.currentState!.removeRoute(route);
    // Finish overlay removal without advancing the test clock past the
    // instrumented native-raster continuation. The form must really unmount.
    await tester.pump();
    await tester.pump();
    expect(cropForm.mounted, isFalse);
    debugPrint('ARTWORK_0079_ROUTE_UNMOUNTED');
    for (var i = 0; i < 75; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 8)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    debugPrint('ARTWORK_0079_LATE_END');
    expect(done, isTrue);
    expect(result, isNull);
    expect(find.text('Open crop'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
