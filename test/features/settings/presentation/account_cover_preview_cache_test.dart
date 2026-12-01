import 'package:animewitcher/features/settings/presentation/account_cropped_cover_preview.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  testWidgets('superseded local edit covers do not stay in the shared cache', (
    tester,
  ) async {
    const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0058_BASELINE');
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    imageCache
      ..clear()
      ..clearLiveImages();
    addTearDown(
      () => imageCache
        ..clear()
        ..clearLiveImages(),
    );
    final input = img.Image(width: 1400, height: 800, numChannels: 3);
    final providers = <ImageProvider<Object>>[];
    final bytes = <Uint8List>[];
    final image = find.descendant(
      of: find.byType(AccountCroppedCoverPreview),
      matching: find.byType(Image),
    );

    for (var index = 0; index < 6; index++) {
      img.fill(input, color: img.ColorRgb8(32 * index, 200 - index * 20, 91));
      final selected = img.encodeJpg(input, quality: 82);
      bytes.add(selected);
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 390,
              height: 186,
              child: AccountCroppedCoverPreview(selected),
            ),
          ),
        ),
      );
      final provider = tester.widget<Image>(image).image;
      providers.add(provider);
      await tester.runAsync(
        () => precacheImage(
          provider,
          tester.element(image),
        ).timeout(const Duration(seconds: 9)),
      );
      await tester.pump();
      await tester.pump();
      expect(
        tester
            .widget<RawImage>(
              find.descendant(of: image, matching: find.byType(RawImage)),
            )
            .image,
        isNotNull,
      );
      expect(imageCache.currentSize, baseline ? index + 1 : 1);
    }

    final current = imageCache.currentSize;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump();
    final retained = imageCache.currentSize;
    expect(retained, baseline ? 6 : 0);
    expect(imageCache.liveImageCount, 0);
    for (final provider in providers) {
      final key = await provider.obtainKey(ImageConfiguration.empty);
      expect(imageCache.statusForKey(key).keepAlive, baseline);
    }
    debugPrint(
      'ARTWORK_0058_EDIT_CACHE beforeClose=$current afterClose=$retained',
    );
    expect(bytes.toSet(), hasLength(6));
    expect(tester.takeException(), isNull);
  });
}
