import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_page_image.dart';
import 'package:cached_network_image/cached_network_image.dart';
// The reader uses Material widgets.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('network GIF redraws reuse headers and update on source change', (
    tester,
  ) async {
    const url = 'https://example.test/reader-trace.gif';
    final providerKey = const CachedNetworkImageProvider(url);
    final cache = PaintingBinding.instance.imageCache;
    final pixels = await tester.runAsync(() => createTestImage(cache: false));
    cache.putIfAbsent(
      providerKey,
      () =>
          OneFrameImageStreamCompleter(Future.value(ImageInfo(image: pixels!))),
    );
    addTearDown(() => cache.evict(providerKey, includeLive: true));

    Widget app({required bool crop, required String referer}) => MaterialApp(
      home: MangaPageImage(
        page: MangaPage(
          index: 0,
          imageUrl: url,
          headers: <String, String>{
            'Referer': referer,
            'user-agent': 'Fixture/1.0',
          },
        ),
        settings: MangaReaderSettings(cropBorders: crop),
      ),
    );
    Map<String, String> headers() => tester
        .widget<CachedNetworkImage>(find.byType(CachedNetworkImage))
        .httpHeaders!;
    const original = 'https://example.test/original';
    await tester.pumpWidget(app(crop: false, referer: original));
    await tester.pump();
    final initial = headers();
    final identities = Set<Map<String, String>>.identity()..add(initial);
    for (var i = 0; i < 32; i++) {
      await tester.pumpWidget(app(crop: i.isEven, referer: original));
      expect(headers(), initial);
      identities.add(headers());
    }
    expect(identities, hasLength(1));
    expect(initial, {'Referer': original, 'user-agent': 'Fixture/1.0'});
    const replacement = 'https://example.test/replacement';
    await tester.pumpWidget(app(crop: false, referer: replacement));
    expect(headers(), isNot(same(initial)));
    expect(headers(), {'Referer': replacement, 'user-agent': 'Fixture/1.0'});
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
