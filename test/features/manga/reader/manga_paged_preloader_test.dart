import 'dart:async';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_paged_preloader.dart';
import 'package:flutter_test/flutter_test.dart';

List<MangaPage> _chapter(int count, [String name = 'chapter']) => [
  for (var index = 0; index < count; index++)
    MangaPage(index: index, imageUrl: 'https://example.test/$name/$index.jpg'),
];

Future<void> _yield() => Future<void>.delayed(Duration.zero);

void main() {
  test(
    'a long chapter fetches only the nearby pages, not the visible ones',
    () async {
      final fetched = <int>[];
      final loader = MangaPagedPreloader(
        fetch: (page) async {
          fetched.add(page.index);
        },
      );
      addTearDown(loader.dispose);
      final chapter = _chapter(120);
      loader.update(chapter, firstVisible: 60, lastVisible: 61, distance: 3);
      await _yield();
      expect(fetched, [62, 59, 63, 58, 64, 57]);

      loader.update(chapter, firstVisible: 62, lastVisible: 63, distance: 3);
      await _yield();
      expect(fetched, [62, 59, 63, 58, 64, 57, 61, 65, 60, 66]);

      loader.update(chapter, firstVisible: 0, lastVisible: 0, distance: 0);
      await _yield();
      expect(fetched, hasLength(10));
    },
  );

  test(
    'the capped window preserves order and reuses the bounded overlap',
    () async {
      final fetched = <int>[];
      final loader = MangaPagedPreloader(
        fetch: (page) async {
          fetched.add(page.index);
        },
      );
      addTearDown(loader.dispose);
      final chapter = _chapter(50);

      loader.update(chapter, firstVisible: 48, lastVisible: 49, distance: 30);
      await _yield();
      expect(fetched, [for (var index = 47; index >= 28; index--) index]);

      fetched.clear();
      loader.update(chapter, firstVisible: 46, lastVisible: 47, distance: 30);
      await _yield();
      expect(fetched, [48, 49, 27, 26]);
    },
  );

  test(
    'rapid jumps replace queued work without overlapping transfers',
    () async {
      final requested = <String>[];
      final first = Completer<void>();
      final loader = MangaPagedPreloader(
        fetch: (page) async {
          requested.add(page.imageUrl);
          if (requested.length == 1) await first.future;
        },
      );
      addTearDown(loader.dispose);
      loader.update(
        _chapter(100, 'old'),
        firstVisible: 0,
        lastVisible: 0,
        distance: 12,
      );
      final current = _chapter(100, 'current');
      loader.update(current, firstVisible: 80, lastVisible: 80, distance: 2);
      loader.update(current, firstVisible: 90, lastVisible: 90, distance: 1);
      expect(requested, ['https://example.test/old/1.jpg']);
      first.complete();
      await _yield();
      expect(requested, [
        'https://example.test/old/1.jpg',
        'https://example.test/current/91.jpg',
        'https://example.test/current/89.jpg',
      ]);
    },
  );

  test('a moved window reuses an in-flight overlapping page', () async {
    final requested = <int>[];
    final first = Completer<void>();
    final loader = MangaPagedPreloader(
      fetch: (page) {
        requested.add(page.index);
        return requested.length == 1 ? first.future : Future<void>.value();
      },
    );
    addTearDown(loader.dispose);
    final chapter = _chapter(12);
    loader.update(chapter, firstVisible: 4, lastVisible: 4, distance: 2);
    expect(requested, [5]);
    loader.update(chapter, firstVisible: 6, lastVisible: 6, distance: 2);
    expect(requested, [5]);
    first.complete();
    await _yield();
    expect(requested, [5, 7, 8, 4]);

    loader.update(chapter, firstVisible: 7, lastVisible: 7, distance: 2);
    await _yield();
    expect(requested, [5, 7, 8, 4, 6, 9]);
  });

  test('a warmed page stays ready while it is visible', () async {
    final requested = <int>[];
    final loader = MangaPagedPreloader(
      fetch: (page) async {
        requested.add(page.index);
      },
    );
    addTearDown(loader.dispose);
    final chapter = _chapter(10);

    loader.update(chapter, firstVisible: 0, lastVisible: 0, distance: 1);
    await _yield();
    expect(requested, [1]);

    loader.update(chapter, firstVisible: 1, lastVisible: 1, distance: 1);
    await _yield();
    expect(requested, [1, 2, 0]);

    loader.update(chapter, firstVisible: 2, lastVisible: 2, distance: 1);
    await _yield();
    expect(requested, [1, 2, 0, 3]);

    // A distant jump still evicts the old window's ready indices.
    loader.update(chapter, firstVisible: 8, lastVisible: 8, distance: 1);
    await _yield();
    loader.update(chapter, firstVisible: 2, lastVisible: 2, distance: 1);
    await _yield();
    expect(requested, [1, 2, 0, 3, 9, 7, 3, 1]);
  });

  test('a page can finish warming while it is visible', () async {
    final requested = <int>[];
    final first = Completer<void>();
    final loader = MangaPagedPreloader(
      fetch: (page) {
        requested.add(page.index);
        return requested.length == 1 ? first.future : Future<void>.value();
      },
    );
    addTearDown(loader.dispose);
    final chapter = _chapter(10);

    loader.update(chapter, firstVisible: 0, lastVisible: 0, distance: 1);
    loader.update(chapter, firstVisible: 1, lastVisible: 1, distance: 1);
    expect(requested, [1]);
    first.complete();
    await _yield();
    expect(requested, [1, 2, 0]);

    loader.update(chapter, firstVisible: 2, lastVisible: 2, distance: 1);
    await _yield();
    expect(requested, [1, 2, 0, 3]);
  });

  test(
    'a speculative failure still lets the rest of the window load',
    () async {
      final requested = <int>[];
      final loader = MangaPagedPreloader(
        fetch: (page) async {
          requested.add(page.index);
          if (page.index == 2) throw StateError('speculative miss');
        },
      );
      addTearDown(loader.dispose);
      final chapter = _chapter(5);
      loader.update(chapter, firstVisible: 1, lastVisible: 1, distance: 2);
      await _yield();
      expect(requested, [2, 0, 3]);
      loader.update(chapter, firstVisible: 1, lastVisible: 1, distance: 2);
      await _yield();
      expect(requested, [2, 0, 3]);
    },
  );

  test(
    'local files do not hit network and disposal drops pending work',
    () async {
      final requested = <int>[];
      final blocked = Completer<void>();
      final loader = MangaPagedPreloader(
        fetch: (page) {
          requested.add(page.index);
          return blocked.future;
        },
      );
      final chapter = _chapter(8);
      chapter[1] = const MangaPage(index: 1, imageUrl: 'file:///offline/1.jpg');
      loader.update(chapter, firstVisible: 0, lastVisible: 0, distance: 5);
      expect(requested, [2]);
      loader.dispose();
      blocked.complete();
      await _yield();
      expect(requested, [2]);
    },
  );
}
