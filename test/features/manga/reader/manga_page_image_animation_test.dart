import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/subsampling/manga_min_subsampling_image.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_page_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

Future<void> _until(WidgetTester t, bool Function() ready) async {
  for (var i = 0; i < 100 && !ready(); i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 4)),
    );
    await t.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue);
}

void main() {
  testWidgets('image C741: damaged offline GIF can retry the same file', (
    t,
  ) async {
    final directory = Directory.systemTemp.createTempSync(
      'manga-damaged-page-',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/damaged.gif')
      ..writeAsStringSync('GIF89a');
    var settlements = 0;
    final dimensions = <Size>[];
    await t.pumpWidget(
      MaterialApp(
        home: MangaPageImage(
          page: MangaPage(index: 1, imageUrl: file.uri.toString()),
          onLoadSettled: () => settlements++,
          onImageSize: dimensions.add,
        ),
      ),
    );
    final retry = find.widgetWithText(FilledButton, 'إعادة المحاولة');
    await _until(t, () => retry.evaluate().isNotEmpty);
    await t.pump();
    expect(retry.hitTestable(), findsOneWidget);
    expect(settlements, 1);
    expect(dimensions, isEmpty);

    file.writeAsBytesSync(img.encodeGif(img.Image(width: 11, height: 19)));
    await t.tap(retry);
    await _until(t, () => dimensions.isNotEmpty);
    expect(dimensions, [const Size(11, 19)]);
    expect(settlements, 2);
    expect(retry, findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('image C742: late damaged GIF never masks a replacement page', (
    t,
  ) async {
    final directory = Directory.systemTemp.createTempSync(
      'manga-switch-damaged-',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final broken = File('${directory.path}/delayed.gif')
      ..writeAsStringSync('GIF89a');
    final replacement = File('${directory.path}/valid.gif')
      ..writeAsBytesSync(img.encodeGif(img.Image(width: 13, height: 21)));
    final events = <(String, Size?)>[];
    Widget show(File file) => MaterialApp(
      home: MangaPageImage(
        page: MangaPage(index: 0, imageUrl: file.uri.toString()),
        onImageSize: (size) => events.add((file.path, size)),
        onLoadSettled: () => events.add((file.path, null)),
      ),
    );
    await t.pumpWidget(show(broken));
    await t.pumpWidget(show(replacement));
    await _until(t, () => events.length >= 2);
    await t.pump(const Duration(milliseconds: 210));
    expect(events, [
      (replacement.path, const Size(13, 21)),
      (replacement.path, null),
    ]);
    expect(find.text('إعادة المحاولة'), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a reused page widget updates its local file and decoder tier', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('manga-source-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final gif = File('${directory.path}/first page.GIF');
    final png = File('${directory.path}/second page.png');
    final pixels = img.Image(width: 8, height: 12);
    gif.writeAsBytesSync(img.encodeGif(pixels));
    png.writeAsBytesSync(img.encodePng(pixels));
    Widget app(File source) => MaterialApp(
      home: MangaPageImage(
        page: MangaPage(index: 0, imageUrl: source.uri.toString()),
      ),
    );

    await tester.pumpWidget(app(gif));
    expect(find.byType(MangaMinSubsamplingImage), findsNothing);
    expect(tester.widget<Image>(find.byType(Image)).image, FileImage(gif));
    await tester.pumpWidget(app(png));
    final staticPage = tester.widget<MangaMinSubsamplingImage>(
      find.byType(MangaMinSubsamplingImage),
    );
    expect(staticPage.image, FileImage(png));
    expect(staticPage.resolvedFilePath, png.path);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('paused local GIF keeps first pixels without a size listener', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('manga-gif-ticker-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/page.gif');
    final original = img.fill(
      img.Image(width: 12, height: 20, frameDuration: 80),
      color: img.ColorRgb8(197, 23, 73),
    );
    original.addFrame(
      img.fill(
        img.Image(width: 12, height: 20, frameDuration: 80),
        color: img.ColorRgb8(18, 171, 210),
      ),
    );
    file.writeAsBytesSync(img.encodeGif(original));
    final sizes = <Size>[];
    await tester.pumpWidget(
      MaterialApp(
        home: TickerMode(
          enabled: false,
          child: MangaPageImage(
            page: MangaPage(index: 0, imageUrl: file.uri.toString()),
            onImageSize: sizes.add,
          ),
        ),
      ),
    );
    final finder = find.byType(RawImage);
    ui.Image? firstImage;
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 4)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      firstImage = tester.widget<RawImage>(finder).image;
      if (firstImage != null) break;
    }
    expect(firstImage, isNotNull);
    expect(sizes, [const Size(12, 20)]);
    // A query, not an observer: attaching another full listener would make
    // the engine animate even though Image correctly honors TickerMode.
    final status = await FileImage(file)
        .obtainCacheStatus(configuration: ImageConfiguration.empty);
    expect(status?.live, isFalse);
    final copy = firstImage!.clone();
    try {
      final bytes = await tester.runAsync(
        () => copy.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      expect(
        [
          for (var channel = 0; channel < 4; channel++)
            bytes!.getUint8(channel),
        ],
        [197, 23, 73, 255],
      );
    } finally {
      copy.dispose();
    }

    await tester.pump(const Duration(milliseconds: 320));
    expect(tester.widget<RawImage>(finder).image, same(firstImage));
    await tester.pumpWidget(const SizedBox());
  });
}
