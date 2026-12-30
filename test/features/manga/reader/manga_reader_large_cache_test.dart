import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_page_cache.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('known large manifest worker parses exact UTF8 with bounded raw staging', () async {
    const stock = bool.fromEnvironment('CYCLE21_CACHE_STAGING_BASELINE');
    const boundary = 64 * 1024;
    final directory = await Directory.systemTemp.createTemp('reader-streamed-json-');
    final staging = <int>[];
    final cache = MangaReaderPageCache(
      cacheDirectory: directory,
      debugOnWorkerStagingBytes: staging.add,
    );
    addTearDown(() async {
      await cache.waitForMaintenance();
      await directory.delete(recursive: true);
    });
    const chapter = MangaChapter(id: 'chunked', mangaId: 'm',
        url: 'fixture:chunked', name: 'chunked');
    const firstUrl = 'https://example.test/0';
    // Start a multibyte character exactly one byte before the first worker
    // chunk boundary. The writer uses the same compact JSON field order.
    final prefix = '{"timestamp":${DateTime.now().millisecondsSinceEpoch},'
        '"chapterUrl":${jsonEncode(chapter.url)},"pages":[{"index":0,'
        '"imageUrl":${jsonEncode(firstUrl)},"headers":{"x-fixture":"';
    final pad = boundary - 1 - utf8.encode(prefix).length;
    expect(pad, greaterThan(0));
    final pages = [
      MangaPage(index: 0, imageUrl: firstUrl, headers: {
        'x-fixture': '${'x' * pad}${'雪📚' * 1000}\n"\\',
      }),
      for (var i = 1; i < 130; i++)
        MangaPage(index: i, imageUrl: 'https://example.test/雪/$i',
            headers: {'x-fixture': '${'雪📚' * 450}-$i'}),
    ];
    String digest(List<MangaPage> values) => sha256.convert(utf8.encode(jsonEncode([
      for (final page in values)
        {'index': page.index, 'imageUrl': page.imageUrl, 'headers': page.headers},
    ]))).toString();
    final expected = digest(pages);
    Future<void> expectOriginal() async {
      final result = (await cache.get(chapter.mangaId, chapter))!;
      expect(result, hasLength(pages.length));
      expect(digest(result), expected);
      expect(() => result.clear(), throwsUnsupportedError);
    }
    await cache.put(chapter.mangaId, chapter, pages);
    await cache.waitForMaintenance();
    final file = await directory.list().single as File;
    final original = await file.readAsBytes();
    expect(original.length, greaterThan(4 * boundary));
    expect(original[boundary - 1], 0xe9);
    expect(original[boundary], 0x9b); // Split UTF-8 for 雪, not a token boundary.
    for (var i = 0; i < 3; i++) {
      await expectOriginal();
    }
    expect(staging, List.filled(3, stock ? original.length : boundary));
    // ignore: avoid_print
    print('worker_chunked_manifest file=${original.length} '
        'raw_staging=$staging pages_sha256=$expected');

    // UTF8 BOM and trailing JSON whitespace remain valid across chunks.
    await file.writeAsBytes([0xef, 0xbb, 0xbf, ...original, 10, 32, 9]);
    await expectOriginal();
    // A truncated code point at EOF is invalid even after the JSON value.
    await file.writeAsBytes([...original, 0xe9]);
    expect(await cache.get(chapter.mangaId, chapter), isNull);
    // A failed read clears the large hint; the normal cold read restores it.
    await file.writeAsBytes(original);
    await expectOriginal();
    await file.writeAsBytes([...original, ...utf8.encode('{}')]);
    expect(await cache.get(chapter.mangaId, chapter), isNull);
    await file.writeAsBytes(original);
    await expectOriginal();
    await file.writeAsBytes(const <int>[]);
    expect(await cache.get(chapter.mangaId, chapter), isNull);
    await file.writeAsBytes(original);
    await expectOriginal();
    final stale = jsonDecode(utf8.decode(original)) as Map<String, dynamic>;
    stale['timestamp'] = DateTime.now().subtract(const Duration(minutes: 6))
        .millisecondsSinceEpoch;
    await file.writeAsString(jsonEncode(stale));
    expect(await cache.get(chapter.mangaId, chapter), isNull);

    // A known-large path may be replaced with a small valid manifest. The
    // worker reports its actual size, then normal small reads resume.
    const small = [MangaPage(index: 7, imageUrl: 'fixture:small-replacement')];
    final smaller = MangaReaderPageCache(cacheDirectory: directory);
    addTearDown(smaller.waitForMaintenance);
    await smaller.put(chapter.mangaId, chapter, small);
    await smaller.waitForMaintenance();
    final beforeSmall = staging.length;
    expect(digest((await cache.get(chapter.mangaId, chapter))!), digest(small));
    expect(staging.length, beforeSmall + 1);
    expect(digest((await cache.get(chapter.mangaId, chapter))!), digest(small));
    expect(staging.length, beforeSmall + 1);
  });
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
