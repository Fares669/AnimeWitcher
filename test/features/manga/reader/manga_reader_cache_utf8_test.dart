import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_page_cache.dart';
import 'package:flutter_test/flutter_test.dart';

final class _ReadAudit extends IOOverrides {
  int existsCalls = 0;
  int loaded = 0;
  @override
  File createFile(String path) {
    final real = super.createFile(path);
    return path.endsWith('.json') ? _AuditedFile(real, this) : real;
  }
}

class _AuditedFile implements File {
  _AuditedFile(this.real, this.audit);
  final File real;
  final _ReadAudit audit;
  @override
  String get path => real.path;
  @override
  Future<bool> exists() {
    audit.existsCalls++;
    return real.exists();
  }

  @override
  Future<Uint8List> readAsBytes() {
    audit.loaded++;
    return real.readAsBytes();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('reader C791: expired signed page addresses never return from an otherwise valid saved list', () async {
    final folder = await Directory.systemTemp.createTemp(
      'reader-expired-token-',
    );
    final cache = MangaReaderPageCache(cacheDirectory: folder);
    addTearDown(() async {
      await cache.waitForMaintenance();
      await folder.delete(recursive: true);
    });
    const chapter = MangaChapter(
      id: 'signed-url-ttl',
      mangaId: 'cache-fixture',
      url: 'fixture:chapter',
      name: 'cache',
    );
    const old = [MangaPage(index: 0, imageUrl: 'fixture:old-signed-page')];
    const fresh = [MangaPage(index: 0, imageUrl: 'fixture:new-signed-page')];
    await cache.put(chapter.mangaId, chapter, old);
    await cache.waitForMaintenance();
    final file = await folder.list().single as File;
    final serialized =
        jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    serialized['timestamp'] = DateTime.now()
        .subtract(const Duration(minutes: 6))
        .millisecondsSinceEpoch;
    await file.writeAsString(jsonEncode(serialized));
    expect(await cache.get(chapter.mangaId, chapter), isNull);
    await cache.put(chapter.mangaId, chapter, fresh);
    expect(
      (await cache.get(chapter.mangaId, chapter))?.single.imageUrl,
      fresh.single.imageUrl,
    );
  });

  test('reader C792: cache maintenance removes old disposable manifests before a recent publication', () async {
    final folder = await Directory.systemTemp.createTemp(
      'reader-evict-oldest-',
    );
    final cache = MangaReaderPageCache(cacheDirectory: folder);
    addTearDown(() async {
      await cache.waitForMaintenance();
      await folder.delete(recursive: true);
    });
    final expired = File('${folder.path}/expired.json');
    // Sparse file: exercise the real 100 MiB cap without allocating buffers.
    final handle = await expired.open(mode: FileMode.write);
    await handle.truncate(MangaReaderPageCache.maxCacheSizeBytes + 1);
    await handle.close();
    await expired.setLastModified(
      DateTime.now().subtract(const Duration(days: 3)),
    );
    const chapter = MangaChapter(
      id: 'current',
      mangaId: 'fixture',
      url: 'fixture:current',
      name: 'current',
    );
    const art = [MangaPage(index: 0, imageUrl: 'fixture:fresh-art')];
    await cache.put(chapter.mangaId, chapter, art);
    await cache.waitForMaintenance();
    expect(await expired.exists(), isFalse);
    expect(
      (await cache.get(chapter.mangaId, chapter))?.single.imageUrl,
      art.single.imageUrl,
    );
  });

  test(
    'cache C764: chapters with the same URL keep separate actual page lists',
    () async {
      final folder = await Directory.systemTemp.createTemp('reader-same-url-');
      final cache = MangaReaderPageCache(cacheDirectory: folder);
      addTearDown(() async {
        await cache.waitForMaintenance();
        await folder.delete(recursive: true);
      });
      const first = MangaChapter(
        id: 'first',
        mangaId: 'title',
        url: 'fixture:shared',
        name: 'A',
      );
      const second = MangaChapter(
        id: 'second',
        mangaId: 'title',
        url: 'fixture:shared',
        name: 'B',
      );
      const artA = [MangaPage(index: 0, imageUrl: 'fixture:art:A')];
      const artB = [MangaPage(index: 0, imageUrl: 'fixture:art:B')];
      await cache.put(first.mangaId, first, artA);
      expect(await cache.get(second.mangaId, second), isNull);
      await cache.put(second.mangaId, second, artB);
      final reopen = MangaReaderPageCache(cacheDirectory: folder);
      expect(
        (await reopen.get(first.mangaId, first))?.single.imageUrl,
        artA.single.imageUrl,
      );
      expect(
        (await reopen.get(second.mangaId, second))?.single.imageUrl,
        artB.single.imageUrl,
      );
      await reopen.remove(second.mangaId, second);
      expect(
        (await reopen.get(first.mangaId, first))?.single.imageUrl,
        artA.single.imageUrl,
      );
    },
  );

  test('a previously read chapter still notices removal and refill', () async {
    const baseline = bool.fromEnvironment('READER_MEASURE_0609_BASELINE');
    final directory = await Directory.systemTemp.createTemp('reader-reread-');
    final cache = MangaReaderPageCache(cacheDirectory: directory);
    final audit = _ReadAudit();
    addTearDown(() async {
      await cache.waitForMaintenance();
      await directory.delete(recursive: true);
    });
    const chapter = MangaChapter(
      id: 'm1-c4',
      mangaId: 'm1',
      url: 'https://reader.test/4',
      name: '٤',
    );
    final pages = [
      MangaPage(index: 0, imageUrl: 'https://reader.test/4/0.png'),
    ];
    await cache.put(chapter.mangaId, chapter, pages);
    await cache.waitForMaintenance();
    final file = await directory.list().single as File;
    final original = await file.readAsBytes();
    await IOOverrides.runWithIOOverrides(() async {
      for (var index = 0; index < 6; index++) {
        final loaded = await cache.get(chapter.mangaId, chapter);
        expect(loaded?.single.imageUrl, pages.single.imageUrl);
      }
      final checks = audit.existsCalls;
      // ignore: avoid_print
      print('READER0609 EXISTS_PROBES $checks');
      expect(checks, baseline ? 6 : 1);
      expect(audit.loaded, 6);
      await file.delete();
      expect(await cache.get(chapter.mangaId, chapter), isNull);
      expect(await cache.get(chapter.mangaId, chapter), isNull);
      await file.writeAsBytes(original);
      expect((await cache.get(chapter.mangaId, chapter))?.single.index, 0);
    }, audit);
  });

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
