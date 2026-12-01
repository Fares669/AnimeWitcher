import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_page_cache.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'large cache worker retains metadata and rejects stale or invalid JSON',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'reader-large-cache-',
      );
      final writer = MangaReaderPageCache(cacheDirectory: directory);
      final reader = MangaReaderPageCache(cacheDirectory: directory);
      addTearDown(() async {
        await writer.waitForMaintenance();
        await directory.delete(recursive: true);
      });
      const chapter = MangaChapter(
        id: 'l',
        mangaId: 'm',
        url: 'test:large',
        name: 'l',
      );
      final pages = <MangaPage>[
        for (var index = 0; index < 1300; index++)
          MangaPage(
            index: index,
            imageUrl: 'https://example.test/雪/$index?long=${'x' * 220}',
            headers: index % 4 == 0
                ? {'Referer': 'https://example.test/$index'}
                : const {},
          ),
      ];
      await writer.put(chapter.mangaId, chapter, pages);
      final file = await directory.list().single as File;
      final original = await file.readAsString();
      expect(original.length, greaterThan(256 * 1024));
      final reopened = (await reader.get(chapter.mangaId, chapter))!;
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
      expect(() => reopened.clear(), throwsUnsupportedError);

      final data = jsonDecode(original) as Map<String, Object?>;
      data['timestamp'] = DateTime.now()
          .subtract(const Duration(minutes: 10))
          .millisecondsSinceEpoch;
      await file.writeAsString(jsonEncode(data));
      expect(await reader.get(chapter.mangaId, chapter), isNull);

      await file.writeAsString(
        '$original}',
      ); // A genuinely large invalid payload.
      expect(await reader.get(chapter.mangaId, chapter), isNull);
    },
  );
  test(
    'large UTF-8 byte payload below the old text cutoff stays exact',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'reader-large-utf8-',
      );
      final reader = MangaReaderPageCache(cacheDirectory: directory);
      addTearDown(() async {
        await reader.waitForMaintenance();
        await directory.delete(recursive: true);
      });
      const chapter = MangaChapter(
        id: 'text',
        mangaId: 'm',
        url: 'fixture:utf8',
        name: 'text',
      );
      final pages = [
        for (var index = 0; index < 130; index++)
          MangaPage(
            index: index,
            imageUrl: 'https://example.test/雪/$index',
            headers: {
              'Referer': 'https://example.test/$index',
              'x-fixture': '${'雪📚' * 450}-$index',
            },
          ),
      ];
      await reader.put(chapter.mangaId, chapter, pages);
      final file = await directory.list().single as File;
      final bytes = await file.readAsBytes();
      expect(bytes.length, greaterThan(256 * 1024));
      expect(utf8.decode(bytes).length, lessThan(256 * 1024));
      final reopened = (await reader.get(chapter.mangaId, chapter))!;
      expect(
        reopened.map((page) => page.imageUrl),
        pages.map((page) => page.imageUrl),
      );
      expect(
        reopened.map((page) => page.headers),
        pages.map((page) => page.headers),
      );
      await file.writeAsBytes([...bytes, 0xff]);
      expect(await reader.get(chapter.mangaId, chapter), isNull);
    },
  );
}
