import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_page_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);

  final String root;
  int calls = 0;

  @override
  Future<String?> getTemporaryPath() async {
    if (++calls == 1) return null;
    return root;
  }
}

void main() {
  test(
    'reader shares temp path lookup, retries failure, and recreates cache',
    () async {
      final root = await Directory.systemTemp.createTemp('reader-temp-path');
      final previous = PathProviderPlatform.instance;
      final paths = _Paths(root.path);
      final cache = MangaReaderPageCache();
      PathProviderPlatform.instance = paths;
      addTearDown(() async {
        PathProviderPlatform.instance = previous;
        await cache.waitForMaintenance();
        await root.delete(recursive: true);
      });
      const chapter = MangaChapter(
        id: '1',
        mangaId: 'm',
        url: 'test:chapter',
        name: '1',
      );
      const page = MangaPage(
        index: 0,
        imageUrl: 'test:image',
        headers: {'Referer': 'test:chapter'},
      );
      expect(await cache.get('m', chapter), isNull);
      await cache.put('m', chapter, const [page]);
      final reads = await Future.wait([
        for (var index = 0; index < 12; index++) cache.get('m', chapter),
      ]);
      expect(
        reads.map((pages) => pages?.single.imageUrl),
        everyElement('test:image'),
      );
      expect(paths.calls, 2);

      await cache.waitForMaintenance();
      final directory = await root.list().single as Directory;
      await directory.delete(recursive: true);
      expect(await cache.get('m', chapter), isNull);
      expect(await directory.exists(), isTrue);
      await cache.put('m', chapter, const [page]);
      expect(
        (await cache.get('m', chapter))?.single.headers['Referer'],
        'test:chapter',
      );
      expect(paths.calls, 2);
    },
  );
}
