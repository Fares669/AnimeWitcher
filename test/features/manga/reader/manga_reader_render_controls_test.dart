import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/subsampling/ffi_image_decoder.dart';
import 'package:animewitcher/features/manga/reader/subsampling/src/subsampling_image_painter.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_page_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

Future<void> _until(WidgetTester t, bool Function() condition) async {
  for (var i = 0; i < 80 && !condition(); i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await t.pump(const Duration(milliseconds: 20));
  }
  expect(condition(), isTrue);
}

void main() {
  test('image C775: equivalent header ordering shares the same provider cache identity', () {
    const url = 'https://example.test/reader-stable.png';
    const a = MangaPage(
      index: 0,
      imageUrl: url,
      headers: {'Referer': 'fixture:reader', 'X-Variant': 'export-1'},
    );
    const b = MangaPage(
      index: 2,
      imageUrl: url,
      headers: {'X-Variant': 'export-1', 'Referer': 'fixture:reader'},
    );
    final first = mangaPageImageProvider(a);
    final second = mangaPageImageProvider(b);
    expect(first, second);
    expect(first.hashCode, second.hashCode);
  });

  testWidgets(
    'image C777: native static page recovers after the local file is repaired',
    (t) async {
      final folder = Directory.systemTemp.createTempSync(
        'reader-static-repair-',
      );
      addTearDown(() async {
        await ffiImageDecoder.stop();
        folder.deleteSync(recursive: true);
      });
      final file = File('${folder.path}/page.png')
        ..writeAsBytesSync([0, 1, 2, 3]);
      final sizes = <Size>[];
      await t.pumpWidget(
        MaterialApp(
          home: MangaPageImage(
            expand: true,
            page: MangaPage(index: 0, imageUrl: file.uri.toString()),
            onImageSize: sizes.add,
          ),
        ),
      );
      final retry = find.widgetWithText(FilledButton, 'إعادة المحاولة');
      await _until(t, () => retry.evaluate().isNotEmpty);
      expect(sizes, isEmpty);
      expect(retry.hitTestable(), findsOneWidget);
      file.writeAsBytesSync(img.encodePng(img.Image(width: 19, height: 31)));
      await t.tap(retry);
      await _until(t, () => sizes.isNotEmpty);
      expect(sizes, [const Size(19, 31)]);
      expect(find.byType(SubsamplingImageRenderWidget), findsWidgets);
      expect(retry, findsNothing);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
}
