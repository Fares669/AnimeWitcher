import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/features/settings/presentation/account_image_crop_screen.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

Future<Uint8List> _baselineJpeg(
  Uint8List bytes,
  AnimeWitcherProfileImageKind kind,
) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final ui.Image image;
  try {
    image = (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
  try {
    final avatar = kind == AnimeWitcherProfileImageKind.avatar;
    final targetAspect = avatar ? 1.0 : 7 / 4;
    final imageAspect = image.width / image.height;
    final maximum = imageAspect > targetAspect
        ? Size(targetAspect / imageAspect, 1)
        : Size(1, imageAspect / targetAspect);
    final normalized = Rect.fromCenter(
      center: const Offset(0.5, 0.5),
      width: maximum.width * 0.88,
      height: maximum.height * 0.88,
    );
    final source = Rect.fromLTWH(
      normalized.left * image.width,
      normalized.top * image.height,
      normalized.width * image.width,
      normalized.height * image.height,
    );
    final (w, h) = avatar ? (720, 720) : (1400, 800);
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawImageRect(
      image,
      source,
      Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      Paint()..filterQuality = FilterQuality.high,
    );
    final picture = recorder.endRecording();
    final ui.Image rendered;
    try {
      rendered = await picture.toImage(w, h);
    } finally {
      picture.dispose();
    }
    try {
      final png = (await rendered.toByteData(format: ui.ImageByteFormat.png))!;
      final rgba = img.decodeImage(Uint8List.sublistView(png))!;
      return img.encodeJpg(rgba, quality: avatar ? 84 : 82);
    } finally {
      rendered.dispose();
    }
  } finally {
    image.dispose();
  }
}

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
  TestWidgetsFlutterBinding.ensureInitialized();
  late Uint8List opaque;
  late Uint8List mixed;
  setUpAll(() {
    Uint8List build(int width, int height, {required bool alpha}) {
      final source = Uint8List(width * height * 4);
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          final i = (y * width + x) * 4;
          source[i] = (x * 13 + y * 3) & 255;
          source[i + 1] = (x * 11 + y * 7) & 255;
          source[i + 2] = (x * 29 + y * 17) & 255;
          source[i + 3] = alpha
              ? [0, 19, 64, 127, 201, 255][(x ~/ 70 + y ~/ 85) % 6]
              : 255;
        }
      }
      return img.encodePng(
        img.Image.fromBytes(
          width: width,
          height: height,
          bytes: source.buffer,
          order: img.ChannelOrder.rgba,
        ),
        level: 0,
      );
    }

    opaque = build(1380, 980, alpha: false);
    mixed = build(1140, 840, alpha: true);
  });

  for (final (kind, alpha) in [
    (AnimeWitcherProfileImageKind.avatar, false),
    (AnimeWitcherProfileImageKind.cover, true),
  ]) {
    testWidgets('account export stays byte-exact for ${kind.name}', (
      tester,
    ) async {
      final fixture = alpha ? mixed : opaque;
      final expected = (await tester.runAsync(
        () => _baselineJpeg(fixture, kind),
      ))!;
      Uint8List? actual;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  actual = await showAnimeWitcherAccountImageCropper(
                    context,
                    bytes: fixture,
                    kind: kind,
                  );
                },
                child: const Text('Choose fixture'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Choose fixture'));
      await tester.pump();
      await _waitFor(
        tester,
        () => find.text('استخدام الصورة').evaluate().isNotEmpty,
      );
      debugPrint('ARTWORK_0052_FIXTURE_BYTES=${fixture.length}');
      await tester.tap(find.text('استخدام الصورة'));
      await tester.pump();
      await _waitFor(tester, () => actual != null);
      expect(
        listEquals(actual, expected),
        isTrue,
        reason:
            'Same rendered dimensions, alpha handling, crop and JPEG quality; actual ${actual?.length}, expected ${expected.length}',
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a failed source retains its encoded bytes for retry', (
    tester,
  ) async {
    final bad = Uint8List.fromList([7, 3, 1, 9]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () {
                showAnimeWitcherAccountImageCropper(
                  context,
                  bytes: bad,
                  kind: AnimeWitcherProfileImageKind.avatar,
                );
              },
              child: const Text('Choose invalid fixture'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Choose invalid fixture'));
    await tester.pump();
    await _waitFor(
      tester,
      () => find.text('إعادة المحاولة').evaluate().isNotEmpty,
    );
    await tester.tap(find.text('إعادة المحاولة'));
    await tester.pump();
    await _waitFor(
      tester,
      () => find.text('إعادة المحاولة').evaluate().isNotEmpty,
    );
    expect(find.text('تعذّر فتح الصورة المحددة.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
