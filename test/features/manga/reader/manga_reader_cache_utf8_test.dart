import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_page_cache.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'chapter cache keeps the same UTF-8 bytes and reopens its pages',
    () async {
      final directory = await Directory.systemTemp.createTemp('reader-utf8-');
      final cache = MangaReaderPageCache(cacheDirectory: directory);
      addTearDown(() async {
        await cache.waitForMaintenance();
        await directory.delete(recursive: true);
      });
      const chapter = MangaChapter(
        id: 'رابط',
        mangaId: '雪',
        url: 'https://example.test/رابط/雪"\\123',
        name: 'رسوم 📚',
      );
      final pages = <MangaPage>[
        for (var index = 0; index < 240; index++)
          MangaPage(
            index: index,
            imageUrl: 'https://example.test/صفحة📚/$index.png?tag="\\雪',
            headers: index.isEven
                ? const {}
                : {'Referer': chapter.url, 'Cookie': 'عنوان=$index\n雪'},
          ),
      ];
      await cache.put(chapter.mangaId, chapter, pages);
      final file = await directory.list().single as File;
      final bytes = await file.readAsBytes();
      final data = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      final stockBytes = utf8.encode(
        jsonEncode(<String, Object?>{
          'timestamp': data['timestamp'],
          'chapterUrl': chapter.url,
          'pages': [
            for (final page in pages)
              <String, Object?>{
                'index': page.index,
                'imageUrl': page.imageUrl,
                if (page.headers.isNotEmpty) 'headers': page.headers,
              },
          ],
        }),
      );
      expect(data['timestamp'], isA<int>());
      expect(bytes, stockBytes);

      final reopened = (await MangaReaderPageCache(cacheDirectory: directory)
          .get(chapter.mangaId, chapter))!;
      expect(
        reopened.map((page) => page.index),
        pages.map((page) => page.index),
      );
      expect(
        reopened.map((page) => page.imageUrl),
        pages.map((page) => page.imageUrl),
      );
      expect(
        reopened.map((page) => page.headers),
        pages.map((page) => page.headers),
      );
    },
  );
}
