import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';

final class _MemoryStorage extends StorageService {
  final Map<String, String> values = <String, String>{};
  int reads = 0;
  bool rejectWrites = false;

  @override
  Future<void> setString(String key, String? value) async {
    if (rejectWrites) throw StateError('fixture write rejected');
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  String? getString(String key) {
    reads++;
    return values[key];
  }

  @override
  Future<void> remove(String key) async {
    values.remove(key);
  }
}

void main() {
  test('markRead reuses decode while rechecking storage and cloud', () async {
    final storage = _MemoryStorage();
    var decodes = 0;
    final events = <String>[];
    final repository = MangaReadingRepository(
      storage,
      localDecoder: JsonDecoder((key, value) {
        if (key == null) decodes++;
        return value;
      }),
      isCloudRead: (manga, chapter) {
        events.add('cloud:$manga:$chapter');
        return false;
      },
      enqueueReadStates: (manga, chapters, read) async {
        events.add('enqueue:$manga:${chapters.single}:$read');
      },
      onChanged: () => events.add('changed'),
    );
    await repository.save(const MangaReadingProgress(
      mangaId: 'm1', chapterId: 'c1', pageIndex: 2,
      pageCount: 10, updatedAt: 100, isBookmarked: true,
    ));
    final key = storage.values.keys.single;
    storage.reads = 0;
    events.clear();
    decodes = 0;
    await repository.markRead(' m1 ', ' c1 ');
    expect(storage.reads, 2, reason: 'Both authoritative storage reads remain');
    expect(decodes, 1, reason: 'The second read has identical raw JSON');
    expect(events, ['cloud:m1:c1', 'changed', 'enqueue:m1:c1:true']);
    final completed = repository.get('m1', 'c1')!;
    expect((completed.pageIndex, completed.pageCount, completed.isBookmarked),
        (9, 10, true));
    expect(completed.isRead, isTrue);
    final cachedDecodes = decodes;
    events.clear();
    expect(repository.isChapterRead('m1', 'c1'), isTrue);
    expect(decodes, cachedDecodes);
    expect(events, ['cloud:m1:c1']);
    events.clear();
    await repository.markRead('m1', 'c1');
    expect(decodes, cachedDecodes);
    expect(events, ['cloud:m1:c1', 'changed']);

    // A raw change is not hidden by the previous decoded progress snapshot.
    final changedRaw = jsonDecode(storage.values[key]!) as Map<String, dynamic>;
    changedRaw['isRead'] = false;
    changedRaw['pageIndex'] = 3;
    final unreadRaw = jsonEncode(changedRaw);
    storage.values[key] = unreadRaw;
    events.clear();
    await repository.markRead('m1', 'c1');
    expect(decodes, cachedDecodes + 1);
    expect(events, ['cloud:m1:c1', 'changed', 'enqueue:m1:c1:true']);
    storage.values[key] = unreadRaw;
    storage.rejectWrites = true;
    events.clear();
    await expectLater(repository.markRead('m1', 'c1'), throwsStateError);
    expect(storage.values[key], unreadRaw);
    expect(events, ['cloud:m1:c1']);
  });

  test('mis-keyed legacy row still checks actual destination before syncing', () async {
    final storage = _MemoryStorage();
    var decodes = 0;
    final syncs = <String>[];
    final repository = MangaReadingRepository(
      storage,
      localDecoder: JsonDecoder((key, value) {
        if (key == null) decodes++;
        return value;
      }),
      enqueueReadStates: (manga, chapters, read) async {
        syncs.add('$manga:${chapters.single}:$read');
      },
    );
    await repository.save(const MangaReadingProgress(
      mangaId: 'source', chapterId: 'c1', pageIndex: 1,
      pageCount: 6, updatedAt: 1,
    ));
    await repository.save(const MangaReadingProgress(
      mangaId: 'destination', chapterId: 'c2', pageIndex: 11,
      pageCount: 12, updatedAt: 2, isRead: true,
    ));
    final keys = storage.values.keys.toList();
    final misKeyed = jsonEncode(const MangaReadingProgress(
      mangaId: 'destination', chapterId: 'c2', pageIndex: 2,
      pageCount: 6, updatedAt: 3,
    ).toJson());
    storage.values[keys.first] = misKeyed;
    syncs.clear();
    storage.reads = 0;
    decodes = 0;
    await repository.markRead('source', 'c1');
    expect(storage.reads, 2);
    expect(decodes, 2, reason: 'Different raw destination must be parsed');
    expect(syncs, isEmpty, reason: 'Destination was already read');
    expect(storage.values[keys.first], misKeyed);
    final destination = repository.get('destination', 'c2')!;
    expect((destination.pageIndex, destination.pageCount, destination.isRead),
        (5, 6, true));
  });

  test(
    'read-only manga flag keeps legacy validation and reads mutations',
    () async {
      final storage = _MemoryStorage();
      var cloudRead = false;
      final repository = MangaReadingRepository(
        storage,
        isCloudRead: (_, _) => cloudRead,
      );
      const progress = MangaReadingProgress(
        mangaId: 'مانغا',
        chapterId: 'الفصل ١',
        pageIndex: 7,
        pageCount: 15,
        updatedAt: 123,
        isRead: true,
        isBookmarked: true,
      );
      await repository.save(progress);
      final key = storage.values.keys.single;
      final own = progress.toJson();
      final corrupt = [
        null,
        '',
        '   ',
        '{invalid',
        '[]',
        'true',
        jsonEncode({...own, 'mangaId': '   '}),
        jsonEncode({...own, 'chapterId': null}),
        jsonEncode({...own, 'isRead': 'true'}),
        jsonEncode({...own, 'isRead': 1}),
        jsonEncode({...own, 'isRead': false}),
      ];
      final readable = [
        jsonEncode(own),
        jsonEncode({...own, 'mangaId': ' مانغا ', 'chapterId': ' الفصل ١ '}),
        jsonEncode({...own, 'mangaId': 12, 'chapterId': 34}),
        jsonEncode({
          ...own,
          'pageIndex': '7',
          'pageCount': null,
          'updatedAt': '123',
        }),
      ];
      for (final (raw, expected) in [
        for (final raw in corrupt) (raw, false),
        for (final raw in readable) (raw, true),
        (null, false),
      ]) {
        await storage.setString(key, raw);
        expect(repository.isChapterRead('مانغا', 'الفصل ١'), expected);
        expect(repository.get('مانغا', 'الفصل ١')?.isRead ?? false, expected);
      }
      cloudRead = true;
      expect(repository.isChapterRead('مانغا', 'الفصل ١'), isTrue);
      cloudRead = false;
      expect(repository.isChapterRead('مانغا', 'الفصل ١'), isFalse);
    },
  );
  test('visible Manga progress decodes the same stored data only once', () async {
    final storage = _MemoryStorage();
    var cloudRead = false;
    var cloudReads = 0;
    final repository = MangaReadingRepository(
      storage,
      isCloudRead: (_, chapterId) {
        cloudReads++;
        return cloudRead && chapterId == '1';
      },
    );
    for (var n = 1; n <= 16; n++) {
      await repository.save(
        MangaReadingProgress(
          mangaId: 'title',
          chapterId: '$n',
          pageIndex: n,
          pageCount: 33,
          updatedAt: n,
        ),
      );
    }
    cloudReads = 0;
    var decodes = 0;
    var first = 0;
    runZoned(
      () {
        for (var round = 0; round <= 8; round++) {
          for (var n = 1; n <= 16; n++) {
            final row = repository.get('title', '$n')!;
            expect(row.pageIndex, n);
            expect(row.isRead, isFalse);
            expect(row.updatedAt, n);
          }
          if (round == 0) first = decodes;
        }
      },
      zoneSpecification: ZoneSpecification(
        print: (_, __, ___, line) {
          if (line == 'DETAILS0228_PARSE_MANGA_PROGRESS') decodes++;
        },
      ),
    );
    expect(cloudReads, 16 * 9);
    if (const bool.fromEnvironment('AW_CYCLE0228_INSTRUMENTED')) {
      const stock = bool.fromEnvironment('AW_CYCLE0228_STOCK');
      print(
        'DETAILS0228 Manga local JSON cold=$first, eight revisits=${decodes - first}',
      );
      expect(first, 16);
      expect(decodes - first, stock ? 128 : 0);
    }
    final key = storage.values.keys.first;
    storage.values[key] = storage.values[key]!.replaceFirst(
      '"pageIndex":1',
      '"pageIndex":6',
    );
    expect(repository.get('title', '1')?.pageIndex, 6);
    cloudRead = true;
    expect(repository.get('title', '1')?.pageIndex, 32);
    expect(repository.get('title', '1')?.isRead, isTrue);
    cloudRead = false;
    expect(repository.get('title', '1')?.pageIndex, 6);
    storage.values.remove(key);
    expect(repository.get('title', '1'), isNull);
  });

  test('saving repeated pages reuses only the Manga chapter key', () async {
    final storage = _MemoryStorage();
    var cloudRead = false;
    final repository = MangaReadingRepository(
      storage,
      isCloudRead: (mangaId, chapterId) =>
          cloudRead && mangaId == 'title-a' && chapterId == 'chapter-7',
    );
    MangaReadingProgress page(int n, {String mangaId = 'title-a'}) =>
        MangaReadingProgress(
          mangaId: mangaId,
          chapterId: 'chapter-7',
          pageIndex: n,
          pageCount: 45,
          updatedAt: n,
        );
    await repository.save(page(0));
    var digests = 0;
    await runZoned(
      () async {
        for (var index = 1; index <= 16; index++) {
          await repository.save(page(index));
          final latest = repository.get('title-a', 'chapter-7')!;
          expect(latest.pageIndex, index);
          expect(latest.updatedAt, index);
        }
      },
      zoneSpecification: ZoneSpecification(
        print: (_, __, ___, line) {
          if (line == 'DETAILS0241_CHAPTER_KEY') digests++;
        },
      ),
    );
    if (const bool.fromEnvironment('AW_CYCLE0241_INSTRUMENTED')) {
      const stock = bool.fromEnvironment('AW_CYCLE0241_STOCK');
      print('DETAILS0241 repeated Manga page key hashes=$digests');
      expect(digests, stock ? 48 : 0);
    }
    await repository.save(page(25, mangaId: 'title-b'));
    expect(storage.values, hasLength(2));
    expect(repository.get('title-b', 'chapter-7')?.pageIndex, 25);
    expect(repository.get('title-a', 'chapter-7')?.pageIndex, 16);
    cloudRead = true;
    expect(repository.get('title-a', 'chapter-7')?.pageIndex, 44);
    cloudRead = false;
    expect(repository.get('title-a', 'chapter-7')?.pageIndex, 16);
  });

  test('reading progress survives repository round trip', () async {
    final repository = MangaReadingRepository(_MemoryStorage());

    await repository.save(
      const MangaReadingProgress(
        mangaId: 'm1',
        chapterId: '12.5',
        pageIndex: 7,
        pageCount: 30,
        updatedAt: 100,
      ),
    );

    final restored = repository.get('m1', '12.5');
    expect(restored, isNotNull);
    expect(restored!.pageIndex, 7);
    expect(restored.pageCount, 30);
    expect(restored.isRead, isFalse);
  });

  test('interleaved Arabic titles keep the existing keys and live reads', () async {
    final storage = _MemoryStorage();
    var cloudRead = false;
    var changes = 0;
    final repository = MangaReadingRepository(
      storage,
      isCloudRead: (mangaId, chapterId) =>
          cloudRead && mangaId == 'مانغا أ' && chapterId == 'الفصل ١',
      onChanged: () => changes++,
    );
    const first = MangaReadingProgress(
      mangaId: '  مانغا أ\t',
      chapterId: ' الفصل ١ ',
      pageIndex: 1,
      pageCount: 10,
      updatedAt: 100,
      isBookmarked: true,
    );
    const firstKey =
        'manga_progress:43dab5526e801c6b38500854bb807650:8d1c614980bd37b6904f746d7354702e';
    const secondKey =
        'manga_progress:43dab5526e801c6b38500854bb807650:280e2a499543fd71a0d139f0abe90473';
    const otherTitleKey =
        'manga_progress:18b073b9d45fe4cff5b77d925d7d67ba:8d1c614980bd37b6904f746d7354702e';

    await repository.save(first);
    await repository.save(
      const MangaReadingProgress(
        mangaId: '  مانغا أ\t',
        chapterId: 'الفصل ٢',
        pageIndex: 3,
        pageCount: 10,
        updatedAt: 101,
      ),
    );
    await repository.save(
      const MangaReadingProgress(
        mangaId: 'مانغا ب',
        chapterId: 'الفصل ١',
        pageIndex: 7,
        pageCount: 10,
        updatedAt: 102,
      ),
    );
    expect(storage.values.keys, [firstKey, secondKey, otherTitleKey]);
    expect(repository.get('مانغا ب', 'الفصل ١')?.pageIndex, 7);

    final progress = repository.get('مانغا أ', 'الفصل ١')!;
    expect(progress.mangaId, 'مانغا أ');
    expect(progress.chapterId, 'الفصل ١');
    expect(progress.pageIndex, 1);
    expect(progress.isBookmarked, isTrue);
    expect(repository.get('مانغا أ', 'الفصل ٢')?.pageIndex, 3);

    final originalRow = storage.values[firstKey]!;
    storage.values[firstKey] = originalRow.replaceFirst(
      '"pageIndex":1',
      '"pageIndex":5',
    );
    expect(repository.get('مانغا أ', 'الفصل ١')?.pageIndex, 5);
    cloudRead = true;
    expect(repository.get('مانغا أ', 'الفصل ١')?.pageIndex, 9);
    expect(repository.get('مانغا أ', 'الفصل ١')?.isRead, isTrue);
    cloudRead = false;
    expect(repository.get('مانغا أ', 'الفصل ١')?.pageIndex, 5);
    expect(changes, 3);
  });

  test('toggleBookmark creates progress for an unseen chapter', () async {
    final repository = MangaReadingRepository(_MemoryStorage());

    expect(await repository.toggleBookmark('m1', 'c1'), isTrue);

    final restored = repository.get('m1', 'c1');
    expect(restored, isNotNull);
    expect(restored!.isBookmarked, isTrue);
    expect(restored.isRead, isFalse);
  });

  test('toggleRead creates a read row then toggles it unread', () async {
    final repository = MangaReadingRepository(_MemoryStorage());

    expect(await repository.toggleRead('m1', 'c1', pageCount: 12), isTrue);
    var restored = repository.get('m1', 'c1');
    expect(restored, isNotNull);
    expect(restored!.isRead, isTrue);
    expect(restored.pageIndex, 11);
    expect(restored.pageCount, 12);

    expect(await repository.toggleRead('m1', 'c1'), isFalse);
    restored = repository.get('m1', 'c1');
    expect(restored!.isRead, isFalse);
    expect(restored.pageIndex, 0);
    expect(restored.pageCount, 0);
  });

  test('markRead can create a read row for an unseen duplicate chapter', () async {
    final repository = MangaReadingRepository(_MemoryStorage());

    await repository.markRead('m1', 'duplicate', pageCount: 1);

    final restored = repository.get('m1', 'duplicate');
    expect(restored, isNotNull);
    expect(restored!.isRead, isTrue);
    expect(restored.pageIndex, 0);
    expect(restored.pageCount, 1);
  });

  test('markRead preserves identity and marks the last page', () async {
    final repository = MangaReadingRepository(_MemoryStorage());
    await repository.save(
      const MangaReadingProgress(
        mangaId: 'm1',
        chapterId: '13',
        pageIndex: 2,
        pageCount: 10,
        updatedAt: 100,
      ),
    );

    await repository.markRead('m1', '13');

    final restored = repository.get('m1', '13')!;
    expect(restored.isRead, isTrue);
    expect(restored.pageIndex, 9);
  });
  test('cloud read state is visible without duplicating local storage', () {
    final repository = MangaReadingRepository(
      _MemoryStorage(),
      isCloudRead: (mangaId, chapterId) =>
          mangaId == 'm1' && chapterId == 'remote-read',
    );

    final restored = repository.get('m1', 'remote-read');

    expect(restored, isNotNull);
    expect(restored!.isRead, isTrue);
    expect(restored.pageCount, 0);
  });

  test('batch read state syncs once and unread clears stale page progress', () async {
    final calls = <({String mangaId, List<String> ids, bool read})>[];
    final repository = MangaReadingRepository(
      _MemoryStorage(),
      syncReadStates: (mangaId, chapterIds, read) async {
        calls.add((mangaId: mangaId, ids: chapterIds.toList(), read: read));
      },
    );
    await repository.save(
      const MangaReadingProgress(
        mangaId: 'm1',
        chapterId: 'c1',
        pageIndex: 9,
        pageCount: 10,
        updatedAt: 100,
        isRead: true,
      ),
    );
    calls.clear();

    await repository.setReadStates(
      'm1',
      const <String>['c1', 'c2'],
      read: false,
    );

    expect(calls, hasLength(1));
    expect(calls.single.mangaId, 'm1');
    expect(calls.single.ids, <String>['c1', 'c2']);
    expect(calls.single.read, isFalse);
    final unread = repository.get('m1', 'c1')!;
    expect(unread.isRead, isFalse);
    expect(unread.pageCount, 0);
    expect(unread.pageIndex, 0);
  });

}
