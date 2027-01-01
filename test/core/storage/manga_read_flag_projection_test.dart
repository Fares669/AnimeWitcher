import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

const _stock = bool.fromEnvironment('MANGA_READ_FLAG_STOCK');
const _manga = 'manga-fixture';

final class _Storage extends StorageService {
  int reads = 0;
  bool rejectWrites = false;

  @override
  String? getString(String key) {
    if (key.startsWith('manga_progress:')) reads++;
    return super.getString(key);
  }

  @override
  Future<void> setString(String key, String? value) async {
    if (rejectWrites) throw StateError('fixture write rejected');
    await super.setString(key, value);
  }
}

String _key(String manga, String chapter) =>
    'manga_progress:${md5.convert(utf8.encode(manga.trim()))}:'
    '${md5.convert(utf8.encode(chapter.trim()))}';

MangaReadingProgress _progress(
  String chapter, {
  required bool read,
  int updatedAt = 100,
}) => MangaReadingProgress(
  mangaId: _manga,
  chapterId: chapter,
  pageIndex: read ? 9 : 3,
  pageCount: 10,
  updatedAt: updatedAt,
  isRead: read,
  isBookmarked: true,
);

Future<Box<dynamic>> _openFixture() async {
  final root = await Directory.systemTemp.createTemp('aw-manga-read-flags-');
  addTearDown(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });
  Hive.init(root.path);
  return Hive.openBox<dynamic>('manga-read-flag-fixture');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reopened Hive unread sweeps decode each unchanged chapter once', () async {
    var box = await _openFixture();
    final storage = _Storage()..debugBindSettingsBox(box);
    final seed = MangaReadingRepository(storage);
    const count = 240;
    final chapters = [for (var i = 0; i < count; i++) 'chapter-$i'];
    bool initialRead(int i) => i % 3 == 0;
    for (var i = 0; i < count; i++) {
      await seed.save(_progress(chapters[i], read: initialRead(i), updatedAt: i));
    }
    await box.close();
    box = await Hive.openBox<dynamic>('manga-read-flag-fixture');
    storage.debugBindSettingsBox(box);
    final persisted = box.toMap();
    final codeUnits = persisted.entries.fold<int>(
      0, (sum, e) => sum + (e.key as String).length + (e.value as String).length,
    );
    expect(codeUnits, lessThan(64 * 1024));

    var decodes = 0;
    var cloudLookups = 0;
    String? cloudReadChapter;
    var changes = 0;
    final syncs = <(String, List<String>, bool)>[];
    final repo = MangaReadingRepository(
      storage,
      localDecoder: JsonDecoder((key, value) {
        if (key == null) decodes++;
        return value;
      }),
      isCloudRead: (manga, chapter) {
        cloudLookups++;
        return manga == _manga && chapter == cloudReadChapter;
      },
      onChanged: () => changes++,
      enqueueReadStates: (manga, ids, read) async {
        syncs.add((manga, ids.toList(), read));
      },
    );
    storage.reads = 0;
    final expectedUnread = [
      for (var i = 0; i < count; i++)
        if (!initialRead(i)) chapters[i],
    ];
    for (var round = 0; round < 20; round++) {
      // The exact local read predicate used by the real Unread filter.
      final unread = chapters.where((id) => !repo.isChapterRead(_manga, id)).toList();
      expect(unread, expectedUnread);
    }
    expect(storage.reads, 4800);
    expect(cloudLookups, 4800);
    expect(decodes, _stock ? 4800 : 240);
    expect(box.toMap(), persisted, reason: 'A read sweep must not write');
    expect(repo.debugLocalReadFlagCacheSize, (
      rows: _stock ? 0 : count,
      codeUnits: _stock ? 0 : codeUnits,
    ));
    debugPrint(
      'MANGA_READ_FLAGS stock=$_stock rawReads=${storage.reads} '
      'decodes=$decodes retainedRows=${repo.debugLocalReadFlagCacheSize.rows} '
      'retainedCodeUnits=${repo.debugLocalReadFlagCacheSize.codeUnits}',
    );

    // Direct edits supersede memoized results with no revision signal.
    final first = chapters.first;
    final firstKey = _key(_manga, first);
    final changed = jsonEncode(_progress(first, read: false, updatedAt: 500).toJson());
    await box.put(firstKey, changed);
    var before = decodes;
    expect(repo.isChapterRead(_manga, first), isFalse);
    expect(repo.isChapterRead(_manga, first), isFalse);
    expect(decodes, before + (_stock ? 2 : 1));
    final changedWeight = codeUnits - (persisted[firstKey] as String).length + changed.length;
    expect(repo.debugLocalReadFlagCacheSize, (
      rows: _stock ? 0 : count,
      codeUnits: _stock ? 0 : changedWeight,
    ));

    // The live cloud answer wins before any local lookup. Switching back
    // must reveal the current local false, not a previous account's flag.
    cloudReadChapter = first;
    final beforeReads = storage.reads;
    before = decodes;
    expect(repo.isChapterRead(_manga, first), isTrue);
    expect(storage.reads, beforeReads);
    expect(decodes, before);
    cloudReadChapter = null;
    expect(repo.isChapterRead(_manga, first), isFalse);

    // Direct deletion removes the obsolete raw reference on the next read.
    await box.delete(firstKey);
    expect(repo.isChapterRead(_manga, first), isFalse);
    final afterRemovalWeight = changedWeight - firstKey.length - changed.length;
    expect(repo.debugLocalReadFlagCacheSize, (
      rows: _stock ? 0 : count - 1,
      codeUnits: _stock ? 0 : afterRemovalWeight,
    ));

    // The same live local read bit controls a write's transition. Rejected
    // writes publish nothing; a successful write invalidates the old scalar.
    final second = chapters[1];
    final secondKey = _key(_manga, second);
    final oldSecond = box.get(secondKey) as String;
    final complete = _progress(second, read: true, updatedAt: 700);
    storage.rejectWrites = true;
    await expectLater(repo.save(complete), throwsStateError);
    expect(box.get(secondKey), oldSecond);
    expect(changes, 0);
    expect(syncs, isEmpty);
    expect(repo.isChapterRead(_manga, second), isFalse);
    expect(repo.debugLocalReadFlagCacheSize.rows, _stock ? 0 : count - 1);
    storage.rejectWrites = false;
    await repo.save(complete);
    expect(changes, 1);
    expect(syncs, hasLength(1));
    expect(syncs.single.$1, _manga);
    expect(syncs.single.$2, [second]);
    expect(syncs.single.$3, isTrue);
    expect(repo.debugLocalReadFlagCacheSize.rows, _stock ? 0 : count - 2);
    final completedRaw = jsonEncode(complete.toJson());
    expect(box.get(secondKey), completedRaw);
    await box.close();
    box = await Hive.openBox<dynamic>('manga-read-flag-fixture');
    storage.debugBindSettingsBox(box);
    expect(box.get(secondKey), completedRaw);
    expect(repo.isChapterRead(_manga, second), isTrue);
    final progress = repo.get(_manga, second)!;
    expect((progress.pageIndex, progress.pageCount, progress.isBookmarked), (9, 10, true));

    await box.clear();
    for (final chapter in chapters) {
      expect(repo.isChapterRead(_manga, chapter), isFalse);
    }
    expect(repo.debugLocalReadFlagCacheSize, (rows: 0, codeUnits: 0));
  });

  test('scalar projection enforces independent count and aggregate text caps', () async {
    final box = await _openFixture();
    final storage = _Storage()..debugBindSettingsBox(box);
    var decodes = 0;
    MangaReadingRepository repository() => MangaReadingRepository(
      storage,
      localDecoder: JsonDecoder((key, value) {
        if (key == null) decodes++;
        return value;
      }),
    );
    final compact = [for (var i = 0; i < 257; i++) 'c$i'];
    final shortRows = {
      for (final id in compact)
        _key(_manga, id): jsonEncode(_progress(id, read: true).toJson()),
    };
    final shortWeight = shortRows.entries.fold<int>(
      0, (sum, e) => sum + e.key.length + e.value.length,
    );
    expect(shortWeight, lessThan(64 * 1024));
    await box.putAll(shortRows);
    var repo = repository();
    for (final id in compact) {
      expect(repo.isChapterRead(_manga, id), isTrue);
    }
    expect(repo.debugLocalReadFlagCacheSize.rows, _stock ? 0 : 256);
    final firstKey = _key(_manga, compact.first);
    expect(repo.debugLocalReadFlagCacheSize.codeUnits,
      _stock ? 0 : shortWeight - firstKey.length - shortRows[firstKey]!.length,
    );
    var before = decodes;
    expect(repo.isChapterRead(_manga, compact.last), isTrue);
    expect(decodes, before + (_stock ? 1 : 0));
    before = decodes;
    expect(repo.isChapterRead(_manga, compact.first), isTrue);
    expect(decodes, before + 1, reason: 'The 257th admission evicts oldest');

    // Fewer rows, each valid and under individual max, but too much text
    // together. Both row count and actual retained String lengths are bounded.
    final longIds = [for (var i = 0; i < 42; i++) 'long-$i-'.padRight(1650, 'x')];
    final longRows = {
      for (final id in longIds)
        _key(_manga, id): jsonEncode(_progress(id, read: false).toJson()),
    };
    expect(longRows.values.every((value) => value.length <= 2048), isTrue);
    await box.clear();
    await box.putAll(longRows);
    repo = repository();
    for (final id in longIds) {
      expect(repo.isChapterRead(_manga, id), isFalse);
    }
    var expectedCount = 0;
    var expectedCodeUnits = 0;
    for (final entry in longRows.entries.toList().reversed) {
      final weight = entry.key.length + entry.value.length;
      if (expectedCodeUnits + weight > 64 * 1024) break;
      expectedCodeUnits += weight;
      expectedCount++;
    }
    expect(expectedCount, lessThan(longIds.length));
    expect(repo.debugLocalReadFlagCacheSize, (
      rows: _stock ? 0 : expectedCount,
      codeUnits: _stock ? 0 : expectedCodeUnits,
    ));
    before = decodes;
    expect(repo.isChapterRead(_manga, longIds.last), isFalse);
    expect(decodes, before + (_stock ? 1 : 0));
    before = decodes;
    expect(repo.isChapterRead(_manga, longIds.first), isFalse);
    expect(decodes, before + 1, reason: 'Aggregate limit evicts oldest');
  });

  test('legacy, mis-keyed, invalid and oversized progress keeps the old decoder', () async {
    final box = await _openFixture();
    final storage = _Storage()..debugBindSettingsBox(box);
    var decodes = 0;
    final repo = MangaReadingRepository(
      storage,
      localDecoder: JsonDecoder((key, value) {
        if (key == null) decodes++;
        return value;
      }),
    );
    const id = 'legacy';
    final key = _key(_manga, id);
    final own = _progress(id, read: true).toJson();
    final cases = <(Object, bool)>[
      (<String, Object?>{...own, 'mangaId': 12, 'chapterId': 3}, true),
      (<String, Object?>{...own, 'mangaId': 'another-manga'}, true),
      (<String, Object?>{...own, 'pageIndex': '9'}, true),
      (<String, Object?>{...own, 'pageIndex': -8}, true),
      (<String, Object?>{...own, 'mangaId': '   '}, false),
      (<String, Object?>{...own, 'isRead': 'true'}, false),
      (<String, Object?>{...own, 'unrecognized': 'legacy'}, true),
      (<Object?>[], false),
    ];
    for (final (value, expected) in cases) {
      await box.put(key, jsonEncode(value));
      final before = decodes;
      expect(repo.isChapterRead(_manga, id), expected);
      expect(repo.isChapterRead(_manga, id), expected);
      expect(decodes, before + 2, reason: 'No memo for an invalid/legacy writer shape');
      expect(repo.debugLocalReadFlagCacheSize, (rows: 0, codeUnits: 0));
    }
    await box.put(key, '{invalid');
    expect(repo.isChapterRead(_manga, id), isFalse);
    expect(repo.isChapterRead(_manga, id), isFalse);
    expect(repo.debugLocalReadFlagCacheSize, (rows: 0, codeUnits: 0));
    final oversizedId = 'oversized-'.padRight(2100, 'x');
    final oversized = jsonEncode(_progress(oversizedId, read: true).toJson());
    expect(oversized.length, greaterThan(2048));
    await box.put(_key(_manga, oversizedId), oversized);
    final before = decodes;
    expect(repo.isChapterRead(_manga, oversizedId), isTrue);
    expect(repo.isChapterRead(_manga, oversizedId), isTrue);
    expect(decodes, before + 2);
    expect(repo.debugLocalReadFlagCacheSize, (rows: 0, codeUnits: 0));
  });
}
