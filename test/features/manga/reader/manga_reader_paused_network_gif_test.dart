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
