import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

const _manga = 'integer-fixture';
const _count = 600;
const _boxName = 'manga_progress_integer_fixture';

String _digest(String value) => sha256.convert(utf8.encode(value)).toString();

String _key(String manga, String chapter) =>
    'manga_progress:${md5.convert(utf8.encode(manga.trim()))}:'
    '${md5.convert(utf8.encode(chapter.trim()))}';

MangaReadingProgress _seed(int i) {
  final count = 10 + i % 5;
  final read = i % 4 == 0;
  return MangaReadingProgress(
    mangaId: _manga,
    chapterId: 'chapter-$i',
    pageIndex: read ? count - 1 : i % count,
    pageCount: count,
    updatedAt: 1700000000000 + i,
    isRead: read,
    isBookmarked: i.isEven,
  );
}

class _Storage extends StorageService {
  final reads = <String>[];
  final writes = <(String, String?)>[];
  final failure = StateError('fixture storage rejection');
  String? rejectKey;

  @override
  String? getString(String key) {
    reads.add(key);
    return super.getString(key);
  }

  @override
  Future<void> setString(String key, String? value) async {
    if (key == rejectKey) throw failure;
    await super.setString(key, value);
    writes.add((key, value));
  }
}

class _TrackedString {
  _TrackedString(this.value, {this.failure});

  final String value;
  final Object? failure;
  int calls = 0;

  @override
  String toString() {
    calls++;
    final error = failure;
    if (error != null) throw error;
    return value;
  }
}

class _MutatingProgressValue {
  _MutatingProgressValue(this.mutate);

  final void Function() mutate;
  int conversions = 0;

  @override
  String toString() {
    conversions++;
    mutate();
    return '2';
  }
}

class _TrackedProgressMap extends MapBase<String, Object?> {
  _TrackedProgressMap(this.fields, {this.throwFor});

  final Map<String, Object?> fields;
  final String? throwFor;
  final reads = <Object?>[];

  @override
  Object? operator [](Object? key) {
    reads.add(key);
    if (throwFor != null && key == throwFor) {
      throw StateError('fixture map getter failure');
    }
    return fields[key];
  }

  @override
  void operator []=(String key, Object? value) => fields[key] = value;

  @override
  void clear() => fields.clear();

  @override
  Iterable<String> get keys => fields.keys;

  @override
  Object? remove(Object? key) => fields.remove(key);
}

Future<Box<dynamic>> _openFixture() async {
  final root = await Directory.systemTemp.createTemp('aw-manga-integer-hydration-');
  Hive.init(root.path);
  addTearDown(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });
  return Hive.openBox<dynamic>(_boxName);
}

int _previousReadInt(Object? raw) => int.tryParse(raw?.toString() ?? '') ?? 0;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('240 native manga checkpoints keep exact writes syncs and clamp behavior', () async {
    var box = await _openFixture();
    const chapters = 4;
    const pages = 60;
    final ids = [for (var chapter = 0; chapter < chapters; chapter++) 'checkpoint-$chapter'];
    final keys = [for (final id in ids) _key(_manga, id)];
    await box.putAll({
      for (var chapter = 0; chapter < chapters; chapter++) keys[chapter]:
        jsonEncode(MangaReadingProgress(mangaId: _manga, chapterId: ids[chapter],
          pageIndex: 0, pageCount: pages, updatedAt: 100 + chapter,
          isBookmarked: chapter.isEven).toJson()),
    });
    await box.close();
    box = await Hive.openBox<dynamic>(_boxName);
    final storage = _Storage()..debugBindSettingsBox(box);
    var owner = 'account-a';
    final cloudReads = <(String, String, String)>[];
    final enqueues = <(String, String, List<String>, bool)>[];
    final foregroundSyncs = <(String, String, List<String>, bool)>[];
    List<List<Object?>> syncProjection(
      Iterable<(String, String, List<String>, bool)> rows,
    ) => [for (final row in rows) [row.$1, row.$2, row.$3, row.$4]];
    var changes = 0;
    final repo = MangaReadingRepository(storage,
      isCloudRead: (manga, chapter) {
        cloudReads.add((owner, manga, chapter));
        return owner == 'account-b' && chapter == ids.last;
      },
      enqueueReadStates: (manga, ids, read) async {
        enqueues.add((owner, manga, ids.toList(growable: false), read));
      },
      syncReadStates: (manga, ids, read) async {
        foregroundSyncs.add((owner, manga, ids.toList(growable: false), read));
      },
      onChanged: () => changes++,
    );
    final expectedWrites = <(String, String?)>[];
    final expectedReads = <String>[];
    final expectedCloudReads = <(String, String, String)>[];
    final finalWires = <String>[];

    // Actual autosave-shaped writes: four chapters, each with a valid
    // checkpoint on every page, including the completion transition. The
    // second owner has already read its last chapter remotely, so that
    // save must still avoid a duplicate enqueue.
    // C59_MANGA_CHECKPOINT_TRACE_BEGIN
    for (var chapter = 0; chapter < chapters; chapter++) {
      owner = chapter < 2 ? 'account-a' : 'account-b';
      for (var page = 0; page < pages; page++) {
        final progress = MangaReadingProgress(
          mangaId: _manga, chapterId: ids[chapter], pageIndex: page,
          pageCount: pages, updatedAt: 1000 + chapter * pages + page,
          isRead: page == pages - 1, isBookmarked: chapter.isEven,
        );
        final wire = jsonEncode(progress.toJson());
        await repo.save(progress);
        expect(storage.writes.last, (keys[chapter], wire));
        expect(box.get(keys[chapter]), wire);
        expect(jsonEncode(progress.toJson()), wire);
        expectedWrites.add((keys[chapter], wire));
        expectedReads.add(keys[chapter]);
        expectedCloudReads.add((owner, _manga, ids[chapter]));
        if (page == pages - 1) finalWires.add(wire);
      }
    }
    // C59_MANGA_CHECKPOINT_TRACE_END

    expect(storage.reads, expectedReads);
    expect(storage.writes, expectedWrites);
    expect(storage.writes, hasLength(chapters * pages));
    expect(cloudReads, expectedCloudReads);
    expect(changes, chapters * pages);
    expect(syncProjection(enqueues), [
      ['account-a', _manga, [ids[0]], true],
      ['account-a', _manga, [ids[1]], true],
      ['account-b', _manga, [ids[2]], true],
    ]);
    expect(foregroundSyncs, isEmpty);
    expect([for (final key in keys) box.get(key)], finalWires);
    await box.close();
    box = await Hive.openBox<dynamic>(_boxName);
    storage.debugBindSettingsBox(box);
    expect([for (final key in keys) box.get(key)], finalWires);
    final writesWire = jsonEncode([for (final write in storage.writes) [write.$1, write.$2]]);
    final enqueuesWire = jsonEncode([for (final sync in enqueues)
      [sync.$1, sync.$2, sync.$3, sync.$4]]);
    debugPrint('C59_MANGA_CHECKPOINT_WIRE saves=${chapters * pages} '
        'reads=${storage.reads.length} writes=${storage.writes.length} '
        'cloudReads=${cloudReads.length} notifications=$changes enqueues=${enqueues.length} '
        'writesSha=${_digest(writesWire)} reopenedSha=${_digest(jsonEncode(finalWires))} '
        'syncSha=${_digest(enqueuesWire)}');

    // The old clamp and copy remain necessary for invalid/out-of-range
    // values. Include already-normalized zero/single/very large native int
    // boundaries, whose saved scalar values also match the old writer.
    const large = 1 << 62;
    final limits = <(int, int)>[
      (-4, 10), (99, 10), (1, -5), (0, 0), (8, 0), (-4, 0),
      (0, 1), (1, 1), (large, large), (large - 1, large),
      (-large, large), (large, -large),
    ];
    owner = 'account-a';
    storage.reads.clear();
    storage.writes.clear();
    cloudReads.clear();
    enqueues.clear();
    changes = 0;
    final expectedEdges = <(String, String?)>[];
    final expectedEdgeEnqueues = <(String, String, List<String>, bool)>[];
    // C59_MANGA_CLAMP_TRACE_BEGIN
    for (var i = 0; i < limits.length; i++) {
      final (index, count) = limits[i];
      final input = MangaReadingProgress(mangaId: _manga, chapterId: 'edge-$i',
        pageIndex: index, pageCount: count, updatedAt: 5000 + i,
        isRead: i % 3 == 0, isBookmarked: i.isOdd);
      final key = _key(input.mangaId, input.chapterId);
      final original = jsonEncode(input.toJson());
      // Exact old normalization oracle. Its copy is test-only and does not
      // invoke the repository's private normalization path.
      final oldCount = count < 0 ? 0 : count;
      final oldMax = oldCount <= 0 ? 0 : oldCount - 1;
      final oldIndex = index.clamp(0, oldMax).toInt();
      final wire = jsonEncode(input.copyWith(pageIndex: oldIndex, pageCount: oldCount).toJson());
      await repo.save(input);
      expectedEdges.add((key, wire));
      if (input.isRead) expectedEdgeEnqueues.add((owner, _manga, [input.chapterId], true));
      expect(box.get(key), wire);
      expect(jsonEncode(input.toJson()), original);
    }
    // C59_MANGA_CLAMP_TRACE_END
    expect(storage.writes, expectedEdges);
    expect(storage.reads, [for (final edge in expectedEdges) edge.$1]);
    expect(cloudReads, [for (var i = 0; i < limits.length; i++) (owner, _manga, 'edge-$i')]);
    expect(syncProjection(enqueues), syncProjection(expectedEdgeEnqueues));
    expect(changes, limits.length);
    expect(foregroundSyncs, isEmpty);
    debugPrint('C59_MANGA_CLAMP_WIRE saves=${limits.length} writes=${storage.writes.length} '
        'enqueues=${enqueues.length} wireSha=${_digest(jsonEncode([for (final write in storage.writes) [write.$1, write.$2]]))}');

    // Rejected writes keep the prior durable value and do not notify or
    // enqueue, even for the newly reused already-normalized input.
    storage.rejectKey = keys.first;
    final beforeFailure = box.get(keys.first);
    final writesBeforeFailure = storage.writes.length;
    final changesBeforeFailure = changes;
    final enqueuesBeforeFailure = enqueues.length;
    final readsBeforeFailure = storage.reads.length;
    final cloudBeforeFailure = cloudReads.length;
    await expectLater(repo.save(MangaReadingProgress(mangaId: _manga,
      chapterId: ids.first, pageIndex: 2, pageCount: pages, updatedAt: 9000,
      isBookmarked: true)), throwsA(same(storage.failure)));
    expect(box.get(keys.first), beforeFailure);
    expect(storage.writes, hasLength(writesBeforeFailure));
    expect(changes, changesBeforeFailure);
    expect(enqueues, hasLength(enqueuesBeforeFailure));
    expect(storage.reads, hasLength(readsBeforeFailure + 1));
    expect(cloudReads, hasLength(cloudBeforeFailure + 1));
    expect(cloudReads.last, (owner, _manga, ids.first));
  });

  test('reopened manga progress preserves visible and bulk-write wire across typed integer hydration', () async {
    var box = await _openFixture();
    final seeds = List<MangaReadingProgress>.generate(_count, _seed);
    final chapterIds = [for (final row in seeds) row.chapterId];
    final keys = [for (final id in chapterIds) _key(_manga, id)];
    final seedWire = [for (final row in seeds) jsonEncode(row.toJson())];
    await box.putAll({for (var i = 0; i < _count; i++) keys[i]: seedWire[i]});
    await box.close();
    box = await Hive.openBox<dynamic>(_boxName);
    final storage = _Storage()..debugBindSettingsBox(box);
    String? activeOwner = 'account-a';
    final cloudReads = <(String?, String, String)>[];
    final syncs = <(String?, String, List<String>, bool)>[];
    var changes = 0;
    bool remoteRead(String? owner, int i) => switch (owner) {
      'account-a' => i % 5 == 1,
      'account-b' => i % 5 == 2,
      _ => false,
    };
    MangaReadingRepository makeRepository() => MangaReadingRepository(
      storage,
      isCloudRead: (manga, chapter) {
        cloudReads.add((activeOwner, manga, chapter));
        return remoteRead(activeOwner, int.parse(chapter.substring('chapter-'.length)));
      },
      syncReadStates: (manga, chapters, read) async {
        syncs.add((activeOwner, manga, chapters.toList(growable: false), read));
      },
      onChanged: () => changes++,
    );
    final repo = makeRepository();
    final visibleWires = <String>[];

    // MANGA_PROGRESS_INT_TRACE_BEGIN
    for (final owner in ['account-a', 'account-b']) {
      activeOwner = owner;
      for (var i = 0; i < _count; i++) {
        final local = seeds[i];
        final actual = repo.get(_manga, local.chapterId)!;
        final merged = remoteRead(owner, i) && !local.isRead
            ? local.copyWith(isRead: true, pageIndex: local.pageCount - 1)
            : local;
        final wire = jsonEncode(actual.toJson());
        expect(wire, jsonEncode(merged.toJson()));
        visibleWires.add(wire);
      }
    }
    expect([for (final key in keys) box.get(key)], seedWire);
    expect(storage.writes, isEmpty);
    expect(changes, 0);
    // The actual bulk mutation reads every local row again and preserves
    // each page count/bookmark while writing the new read state once.
    await repo.setReadStates(_manga, chapterIds, read: true);
    // MANGA_PROGRESS_INT_TRACE_END

    expect(storage.reads, [...keys, ...keys, ...keys]);
    expect(cloudReads, [for (final owner in ['account-a', 'account-b'])
      for (final id in chapterIds) (owner, _manga, id)]);
    expect(storage.writes, hasLength(_count));
    expect(changes, 1);
    expect(syncs, hasLength(1));
    expect((syncs.single.$1, syncs.single.$2, syncs.single.$4),
      ('account-b', _manga, true));
    expect(syncs.single.$3, chapterIds);

    final first = jsonDecode(box.get(keys.first) as String) as Map<String, dynamic>;
    final mutationTime = first['updatedAt'] as int;
    expect(mutationTime, greaterThan(0));
    final finalWire = <String>[];
    for (var i = 0; i < _count; i++) {
      final row = seeds[i];
      final expected = row.copyWith(pageIndex: row.pageCount - 1,
        updatedAt: mutationTime, isRead: true);
      final wire = jsonEncode(expected.toJson());
      expect(storage.writes[i], (keys[i], wire));
      expect(box.get(keys[i]), wire);
      finalWire.add(wire);
    }
    await box.close();
    box = await Hive.openBox<dynamic>(_boxName);
    storage.debugBindSettingsBox(box);
    expect([for (final key in keys) box.get(key)], finalWire);
    // Only the real wall-clock timestamp differs between the two CI runs;
    // every persisted byte was checked above using that batch's timestamp.
    final normalized = [for (final key in keys)
      jsonEncode((jsonDecode(box.get(key) as String) as Map<String, dynamic>)
        ..['updatedAt'] = 0),
    ];
    debugPrint('MANGA_PROGRESS_INT_WIRE rows=$_count hydrationReads=${_count * 3} '
        'cloudReads=${cloudReads.length} writes=${storage.writes.length} '
        'notifications=$changes syncs=${syncs.length} '
        'seedSha=${_digest(jsonEncode(seedWire))} '
        'visibleSha=${_digest(jsonEncode(visibleWires))} '
        'normalizedReopenedSha=${_digest(jsonEncode(normalized))}');

    // Fresh direct edits remain authoritative. The device-local progress
    // itself is not account-scoped; only the user's current cloud bit merges.
    final edited = seeds[1].copyWith(pageIndex: 2, isRead: false, updatedAt: 1234);
    await box.put(keys[1], jsonEncode(edited.toJson()));
    activeOwner = 'account-a';
    final held = repo.get(_manga, edited.chapterId)!;
    expect(held.isRead, isTrue);
    expect(held.pageIndex, edited.pageCount - 1);
    activeOwner = 'account-b';
    final switched = makeRepository();
    expect(switched.get(_manga, edited.chapterId)!.toJson(), edited.toJson());
    activeOwner = null;
    expect(repo.get(_manga, edited.chapterId)!.toJson(), edited.toJson());
    expect(held.isRead, isTrue);
    expect(box.get(keys[1]), jsonEncode(edited.toJson()));
    await box.delete(keys[1]);
    expect(repo.get(_manga, edited.chapterId), isNull);
    activeOwner = 'account-a';
    final cloudOnly = switched.get(_manga, edited.chapterId)!;
    expect(cloudOnly.toJson(), {
      'mangaId': _manga, 'chapterId': edited.chapterId, 'pageIndex': 0,
      'pageCount': 0, 'updatedAt': 0, 'isRead': true, 'isBookmarked': false,
    });
    expect(box.containsKey(keys[1]), isFalse);
  });

  test('injected JSON revivers still snapshot maps before scalar hydration', () async {
    final box = await _openFixture();
    final storage = _Storage()..debugBindSettingsBox(box);
    final seed = _seed(3);
    final key = _key(_manga, seed.chapterId);
    final wire = jsonEncode(seed.toJson());
    await box.put(key, wire);
    final held = <String, dynamic>{
      ...seed.toJson(),
      'pageCount': 9,
    };
    final mutating = _MutatingProgressValue(() {
      held['pageCount'] = 90;
    });
    held['pageIndex'] = mutating;
    // Even an ordinary typed map must be copied when a reviver can retain
    // it and return scalar-like objects that mutate its later fields.
    final injected = MangaReadingRepository(
      storage,
      localDecoder: JsonDecoder((key, value) => key == null ? held : value),
    );
    final first = injected.get(_manga, seed.chapterId)!;
    expect(first.toJson(), seed.copyWith(pageIndex: 2, pageCount: 9).toJson());
    expect(held['pageCount'], 90);
    expect(mutating.conversions, 1);
    expect(injected.get(_manga, seed.chapterId), same(first));
    expect(mutating.conversions, 1);

    // A new actual raw value invalidates reuse. It takes a new snapshot,
    // while the caller holding the previous progress still sees 9 pages.
    held['pageCount'] = 23;
    final changed = '$wire ';
    await box.put(key, changed);
    final second = injected.get(_manga, seed.chapterId)!;
    expect(second.toJson(), seed.copyWith(pageIndex: 2, pageCount: 23).toJson());
    expect(held['pageCount'], 90);
    expect(first.pageCount, 9);
    expect(mutating.conversions, 2);
    expect(box.get(key), changed);

    // A custom map's unused getter and a malformed key both failed before
    // any model fields were hydrated in the old Map.from path.
    final broken = _TrackedProgressMap({
      ...seed.toJson(),
      'unrelated': 7,
    }, throwFor: 'unrelated');
    final brokenRepo = MangaReadingRepository(
      storage,
      localDecoder: JsonDecoder((key, value) => key == null ? broken : value),
    );
    expect(brokenRepo.get(_manga, seed.chapterId), isNull);
    expect(broken.reads, contains('unrelated'));
    final invalid = <Object?, Object?>{
      ...seed.toJson(),
      42: 'invalid non-string key',
    };
    final invalidRepo = MangaReadingRepository(
      storage,
      localDecoder: JsonDecoder((key, value) => key == null ? invalid : value),
    );
    expect(invalidRepo.get(_manga, seed.chapterId), isNull);
    expect(storage.writes, isEmpty);
    expect(box.get(key), changed);
  });

  test('public hydration keeps the original coercion, signed integer boundaries and getter order', () {
    const samples = <Object?>[
      0, 1, -1, 1700000000000,
      9223372036854775807, -9223372036854775807 - 1,
      1.0, -0.0, 12.75, double.nan, double.infinity, double.negativeInfinity,
      null, true, false, '', '12', ' +17 ', '-9', '0xFF', '-0x10',
      '9223372036854775807', '-9223372036854775808',
      '9223372036854775808', '-9223372036854775809',
      '0xffffffffffffffff', '1.0', '1e3', '١٢٣', 'not a number',
    ];
    for (final value in samples) {
      final expected = _previousReadInt(value);
      final row = MangaReadingProgress.fromJson({
        'mangaId': ' manga ', 'chapterId': ' chapter ',
        'pageIndex': value, 'pageCount': value, 'updatedAt': value,
        'isRead': true, 'isBookmarked': 'true',
      });
      expect((row.pageIndex, row.pageCount, row.updatedAt),
        (expected, expected, expected), reason: 'legacy input: $value');
      expect((row.mangaId, row.chapterId, row.isRead, row.isBookmarked),
        ('manga', 'chapter', true, false));
    }

    final custom = _TrackedString('+31');
    final raw = _TrackedProgressMap({
      'mangaId': 'manga', 'chapterId': 'chapter', 'pageIndex': custom,
      'pageCount': 40, 'updatedAt': custom, 'isRead': 1, 'isBookmarked': true,
    });
    final result = MangaReadingProgress.fromJson(raw);
    expect(raw.reads, ['mangaId', 'chapterId', 'pageIndex', 'pageCount',
      'updatedAt', 'isRead', 'isBookmarked']);
    expect((result.pageIndex, result.pageCount, result.updatedAt), (31, 40, 31));
    expect(custom.calls, 2);
    final failure = StateError('fixture conversion failure');
    final broken = _TrackedString('', failure: failure);
    raw['pageIndex'] = broken;
    raw.reads.clear();
    expect(() => MangaReadingProgress.fromJson(raw), throwsA(same(failure)));
    expect(raw.reads, ['mangaId', 'chapterId', 'pageIndex']);
    expect(broken.calls, 1);
  });

  test('reopened legacy rows and partial failed bulk writes retain prior semantics', () async {
    var box = await _openFixture();
    const ids = ['old-one', 'old-two', 'old-three'];
    final keys = [for (final id in ids) _key(_manga, id)];
    final legacy = [for (final id in ids) jsonEncode({
      'mangaId': ' $_manga ', 'chapterId': ' $id ', 'pageIndex': '0x2',
      'pageCount': '+6', 'updatedAt': '9223372036854775808',
      'isRead': false, 'isBookmarked': true,
    })];
    await box.putAll({for (var i = 0; i < ids.length; i++) keys[i]: legacy[i]});
    await box.close();
    box = await Hive.openBox<dynamic>(_boxName);
    final storage = _Storage()..debugBindSettingsBox(box);
    var changes = 0;
    var syncs = 0;
    final repo = MangaReadingRepository(storage,
      onChanged: () => changes++,
      syncReadStates: (_, _, _) async {
        syncs++;
      },
    );
    final row = repo.get(_manga, ids.first)!;
    expect(row.toJson(), {
      'mangaId': _manga, 'chapterId': ids.first, 'pageIndex': 2,
      'pageCount': 6, 'updatedAt': _previousReadInt('9223372036854775808'),
      'isRead': false, 'isBookmarked': true,
    });
    storage.reads.clear();
    storage.rejectKey = keys[1];
    await expectLater(repo.setReadStates(_manga, ids, read: true),
      throwsA(same(storage.failure)));
    expect(storage.reads, keys.take(2).toList());
    expect(storage.writes, hasLength(1));
    expect(changes, 0);
    expect(syncs, 0);
    final persistedFirst = box.get(keys.first) as String;
    final time = (jsonDecode(persistedFirst) as Map<String, dynamic>)['updatedAt'] as int;
    expect(persistedFirst, jsonEncode(row.copyWith(pageIndex: 5, updatedAt: time,
      isRead: true).toJson()));
    expect(box.get(keys[1]), legacy[1]);
    expect(box.get(keys[2]), legacy[2]);
    expect(repo.get(_manga, ids.first)!.isRead, isTrue);
    expect(repo.get(_manga, ids[1])!.isRead, isFalse);

    storage.rejectKey = null;
    await repo.setReadStates(_manga, ids, read: false);
    expect(changes, 1);
    expect(syncs, 1);
    final committed = [for (final key in keys) box.get(key) as String];
    await box.close();
    box = await Hive.openBox<dynamic>(_boxName);
    storage.debugBindSettingsBox(box);
    expect([for (final key in keys) box.get(key)], committed);
    for (final id in ids) {
      final progress = repo.get(_manga, id)!;
      expect((progress.pageIndex, progress.pageCount, progress.isRead,
        progress.isBookmarked), (0, 0, false, true));
    }

    final malformed = [
      '{truncated', '[]', 'null', '{"mangaId":" ","chapterId":"old-one"}',
    ];
    for (final raw in malformed) {
      await box.put(keys.first, raw);
      expect(repo.get(_manga, ids.first), isNull);
      expect(box.get(keys.first), raw);
    }
    const overflow = '{"mangaId":"$_manga","chapterId":"old-one",'
        '"pageIndex":9223372036854775808,"pageCount":1.0,"updatedAt":-0.0,'
        '"isRead":"true","isBookmarked":true}';
    await box.put(keys.first, overflow);
    final decoded = jsonDecode(overflow) as Map<String, dynamic>;
    final coerced = repo.get(_manga, ids.first)!;
    expect((coerced.pageIndex, coerced.pageCount, coerced.updatedAt),
      (_previousReadInt(decoded['pageIndex']), _previousReadInt(decoded['pageCount']),
        _previousReadInt(decoded['updatedAt'])));
    expect((coerced.isRead, coerced.isBookmarked), (false, true));
    expect(box.get(keys.first), overflow);
  });
}
