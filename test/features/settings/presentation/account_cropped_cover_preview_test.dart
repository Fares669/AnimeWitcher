import 'dart:typed_data';

import 'package:animewitcher/features/settings/presentation/account_cropped_cover_preview.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  testWidgets('a newly cropped cover decodes for the edit panel only', (
    tester,
  ) async {
    const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0057_BASELINE');
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final fixture = img.Image(width: 1400, height: 800, numChannels: 3);
    img.fill(fixture, color: img.ColorRgb8(31, 83, 152));
    final encoded = img.encodeJpg(fixture, quality: 82);
    final source = Uint8List.fromList(encoded);
    Future<void> assemble(double width) => tester.pumpWidget(
      MaterialApp(
        home: Align(
          child: SizedBox(
            width: width,
            height: 186,
            child: AccountCroppedCoverPreview(encoded),
          ),
        ),
      ),
    );
    final widget = find.descendant(
      of: find.byType(AccountCroppedCoverPreview),
      matching: find.byType(Image),
    );
    final raw = find.descendant(of: widget, matching: find.byType(RawImage));
    Future<RawImage> decode() async {
      final image = tester.widget<Image>(widget);
      await tester.runAsync(
        () => precacheImage(
          image.image,
          tester.element(widget),
        ).timeout(const Duration(seconds: 9)),
      );
      await tester.pump();
      return tester.widget<RawImage>(raw);
    }

    await assemble(390);
    final phone = await decode();
    expect(phone.fit, BoxFit.cover);
    expect(tester.getSize(raw), const Size(390, 186));
    expect(phone.image?.width, baseline ? 1400 : 448);
    expect(phone.image?.height, baseline ? 800 : 256);
    final phoneBytes = phone.image!.width * phone.image!.height * 4;
    final phonePixel = await tester.runAsync(() async {
      final data = (await phone.image!.toByteData())!;
      return data.getUint32(
        (phone.image!.height ~/ 2 * phone.image!.width +
                phone.image!.width ~/ 2) *
            4,
      );
    });

    final first = tester.widget<Image>(widget).image;
    await assemble(397);
    expect(tester.widget<Image>(widget).image, first);
    tester.view.devicePixelRatio = 2;
    await assemble(390);
    final retina = await decode();
    expect(retina.image!.width, baseline ? 1400 : 832);
    expect(retina.image!.width, greaterThanOrEqualTo(780));
    expect(retina.image!.height, greaterThanOrEqualTo(372));
    final retinaBytes = retina.image!.width * retina.image!.height * 4;

    tester.view.devicePixelRatio = 1;
    await assemble(1430);
    final large = await decode();
    expect((large.image!.width, large.image!.height), (1400, 800));
    final fullPixel = await tester.runAsync(() async {
      final data = (await large.image!.toByteData())!;
      return data.getUint32((400 * 1400 + 700) * 4);
    });
    expect(fullPixel, phonePixel);
    expect(encoded, source);
    expect(tester.takeException(), isNull);
    debugPrint(
      'ARTWORK_0057_SURFACE_BYTES phone=$phoneBytes retina=$retinaBytes',
    );
  });
}
