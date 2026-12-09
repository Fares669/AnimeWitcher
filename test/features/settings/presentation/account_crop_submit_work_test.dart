import 'dart:typed_data';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/features/settings/presentation/account_image_crop_screen.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

Future<void> _waitFor(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 500 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 12)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(ready(), isTrue);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a second crop input in the same frame keeps the same result', (
    tester,
  ) async {
    final source = img.Image(width: 240, height: 210, numChannels: 3);
    for (var y = 0; y < 210; y++) {
      for (var x = 0; x < 240; x++) {
        source.setPixelRgb(x, y, (x * 3) & 255, (y * 5) & 255, (x + y) & 255);
      }
    }
    final encoded = img.encodePng(source);
    Uint8List? actual;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () {
                Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => Scaffold(
                      body: Builder(
                        builder: (host) => TextButton(
                          onPressed: () async {
                            actual = await showAnimeWitcherAccountImageCropper(
                              host,
                              bytes: encoded,
                              kind: AnimeWitcherProfileImageKind.avatar,
                            );
                          },
                          child: const Text('Open crop'),
                        ),
                      ),
                    ),
                  ),
                );
              },
              child: const Text('Open editor'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open editor'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open crop'));
    await tester.pump();
    final submit = find.widgetWithText(FilledButton, 'استخدام الصورة');
    await _waitFor(tester, () => submit.evaluate().isNotEmpty);
    final action = tester.widget<FilledButton>(submit).onPressed!;
    debugPrint('ARTWORK_0062_SUBMIT_BEGIN');
    action();
    action();
    await tester.pump();
    await _waitFor(tester, () => actual != null);
    debugPrint('ARTWORK_0062_SUBMIT_END');
    expect(img.decodeJpg(actual!)?.width, 720);
    expect(img.decodeJpg(actual!)?.height, 720);
    debugPrint('ARTWORK_0062_JPEG ${sha256.convert(actual!)}');
    expect(tester.takeException(), isNull);
  });
}
