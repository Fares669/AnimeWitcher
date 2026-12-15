import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_page_image.dart';
import 'package:cached_network_image/cached_network_image.dart';
// The reader's widget harness uses Material.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final class _FrameSource extends ImageStreamCompleter {
  void emit(ui.Image frame) => setImage(ImageInfo(image: frame.clone()));
}

void main() {
  testWidgets(
    'image C774: changing source headers on the same address never paints another variant',
    (t) async {
      const url = 'https://example.test/reader-authenticated.gif';
      final first = MangaPage(
        index: 0,
        imageUrl: url,
        headers: const {'Referer': 'fixture:first'},
      );
      final second = MangaPage(
        index: 0,
        imageUrl: url,
        headers: const {'Referer': 'fixture:second'},
      );
      final keyA = mangaPageImageProvider(first);
      final keyB = mangaPageImageProvider(second);
      final cache = PaintingBinding.instance.imageCache;
      final old = _FrameSource();
      final fresh = _FrameSource();
      cache.putIfAbsent(keyA, () => old);
      cache.putIfAbsent(keyB, () => fresh);
      addTearDown(() {
        cache.evict(keyA, includeLive: true);
        cache.evict(keyB, includeLive: true);
      });
      final oldFrame = (await t.runAsync(
        () => createTestImage(width: 11, height: 19, cache: false),
      ))!;
      final freshFrame = (await t.runAsync(
        () => createTestImage(width: 17, height: 29, cache: false),
      ))!;
      addTearDown(oldFrame.dispose);
      addTearDown(freshFrame.dispose);
      final sizes = <Size>[];
      Widget show(MangaPage page) => MaterialApp(
        home: MangaPageImage(page: page, onImageSize: sizes.add),
      );

      await t.pumpWidget(show(first));
      old.emit(oldFrame);
      await t.pump(const Duration(milliseconds: 250));
      expect(sizes, [const Size(11, 19)]);
      await t.pumpWidget(show(second));
      fresh.emit(freshFrame);
      await t.pump(const Duration(milliseconds: 500));
      expect(sizes.last, const Size(17, 29));
      expect(
        t.widgetList<RawImage>(find.byType(RawImage)).last.image?.width,
        17,
      );
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('hidden network GIF resumes with refreshed dimensions', (
    tester,
  ) async {
    final url = 'https://example.test/reader-paused.gif';
    final cacheKey = CachedNetworkImageProvider(url);
    final cache = PaintingBinding.instance.imageCache;
    final stream = _FrameSource();
    cache.putIfAbsent(cacheKey, () => stream);
    addTearDown(() => cache.evict(cacheKey, includeLive: true));
    final original = (await tester.runAsync(
      () => createTestImage(width: 12, height: 20, cache: false),
    ))!;
    final replacement = (await tester.runAsync(
      () => createTestImage(width: 24, height: 28, cache: false),
    ))!;
    addTearDown(original.dispose);
    addTearDown(replacement.dispose);
    final sizes = <Size>[];
    Widget page(bool enabled) => MaterialApp(
      home: TickerMode(
        enabled: enabled,
        child: MangaPageImage(
          page: MangaPage(index: 0, imageUrl: url),
          onImageSize: sizes.add,
        ),
      ),
    );

    await tester.pumpWidget(page(false));
    for (var i = 0; i < 21; i++) {
      stream.emit(original);
      await tester.pump(const Duration(milliseconds: 35));
    }
    expect(sizes, [const Size(12, 20)]);

    // A stale/matching URL can produce a replacement codec with a new size.
    // Skip hidden metadata churn, but never miss visible replacement sizing.
    stream.emit(replacement);
    await tester.pump();
    expect(sizes, [const Size(12, 20)]);
    await tester.pumpWidget(page(true));
    expect(sizes.last, const Size(24, 28));
    stream.emit(original);
    await tester.pump();
    expect(sizes.last, const Size(12, 20));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
