import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/skip/data/skip_id_persistence.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

final class _Counts {
  int decodes = 0;
  int mapCalls = 0;
  int copiedEntries = 0;
}

final class _CountedRows extends MapBase<String, dynamic> {
  _CountedRows(this.source, this.counts);
  final Map<String, dynamic> source;
  final _Counts counts;

  @override
  Iterable<String> get keys => source.keys;
  @override
  dynamic operator [](Object? key) => source[key];
  @override
  void operator []=(String key, dynamic value) => source[key] = value;
  @override
  void clear() => source.clear();
  @override
  dynamic remove(Object? key) => source.remove(key);
  @override
  Map<K, V> map<K, V>(MapEntry<K, V> Function(String, dynamic) convert) {
    counts.mapCalls++;
    return source.map<K, V>((key, value) {
      counts.copiedEntries++;
      return convert(key, value);
    });
  }
}

JsonDecoder _countingDecoder(_Counts counts) => JsonDecoder((key, value) {
  if (key == null && value is Map<String, dynamic>) {
    counts.decodes++;
    return _CountedRows(value, counts);
  }
  return value;
});

/// Exact pre-optimization writer with only the decoder seam for counters.
Future<void> _oldWrite(
  StorageService storage,
  String storageKey,
  String key,
  int maxEntries,
  Object Function() buildValue, {
  JsonDecoder decoder = const JsonDecoder(),
}) async {
  try {
    final raw = storage.getString(storageKey);
    final decoded = raw == null || raw.trim().isEmpty
        ? <String, dynamic>{}
        : decoder.convert(raw);
    final all = decoded is Map
        ? decoded.map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};
    all.remove(key);
    all[key] = buildValue();
    while (all.length > maxEntries) {
      all.remove(all.keys.first);
    }
    await storage.setString(storageKey, jsonEncode(all));
  } catch (_) {}
}

final class _Memory extends StorageService {
  _Memory(this.raw, {this.failWrite = false});
  String? raw;
  final bool failWrite;
  int writes = 0;
  @override
  String? getString(String key) => raw;
  @override
  Future<void> setString(String key, String? value) async {
    writes++;
    if (failWrite) throw StateError('fixture write failure');
    raw = value;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('real Hive mapping writes preserve exact bytes without full map copies', () async {
    final root = await Directory.systemTemp.createTemp('aw-skip-id-copy-');
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    Hive.init(root.path);
    final box = await Hive.openBox<dynamic>('skip-id-copy-fixture');
    final storage = StorageService()..debugBindSettingsBox(box);
    // The two actual persisted mapping limits/shapes: MAL IDs (500) and
    // AniZip external-ID mappings (400).
    for (final limit in [500, 400]) {
      Object valueFor(int i) => limit == 500
          ? 10000 + i
          : <String, Object>{'imdb': 'tt$i', 'tmdb': 10000 + i};
      final raw = jsonEncode({
        for (var i = 0; i < limit; i++) 'id-$i': valueFor(i),
      });
      expect(const JsonDecoder().convert(raw), isA<Map<String, dynamic>>());
      final oldKey = 'old-$limit';
      final newKey = 'new-$limit';
      await storage.setString(oldKey, raw);
      await storage.setString(newKey, raw);
      final oldCounts = _Counts();
      final newCounts = _Counts();
      final oldDecoder = _countingDecoder(oldCounts);
      final newDecoder = _countingDecoder(newCounts);
      for (var i = 0; i < 20; i++) {
        final key = i.isEven ? 'id-${limit - 1 - i ~/ 2}' : 'new-$i';
        final next = valueFor(limit + i);
        await _oldWrite(storage, oldKey, key, limit, () => next, decoder: oldDecoder);
        await saveSkipId(storage, newKey, key, limit, () => next, decoder: newDecoder);
        expect(storage.getString(newKey), storage.getString(oldKey),
          reason: 'Recency order, eviction and wire values must stay identical');
      }
      expect(oldCounts.decodes, 20);
      expect(newCounts.decodes, 20);
      expect(oldCounts.mapCalls, 20);
      expect(oldCounts.copiedEntries, limit * 20);
      expect(newCounts.mapCalls, 0);
      expect(newCounts.copiedEntries, 0);
      // ignore: avoid_print
      print('SKIP_ID_MAP_COPIES limit=$limit old=${oldCounts.copiedEntries} new=${newCounts.copiedEntries}');
      final persisted = jsonDecode(storage.getString(newKey)!) as Map<String, dynamic>;
      expect(persisted.length, limit);
      expect(persisted.keys.last, 'new-19');
      expect(persisted.containsKey('id-0'), isFalse);
      expect(readSkipId(storage, newKey, 'new-19', (value) => value), valueFor(limit + 19));
    }
  });

  test('malformed, duplicate and legacy shapes match the old writer', () async {
    for (final raw in <String?>[
      null, '', '   ', '[]', '7', 'null',
      '{"duplicate":1,"duplicate":2,"keep":{"tmdb":9}}',
      '{bad json',
    ]) {
      final old = _Memory(raw);
      final candidate = _Memory(raw);
      var oldBuilds = 0;
      var newBuilds = 0;
      await _oldWrite(old, 'key', 'new', 3, () {
        oldBuilds++;
        return 42;
      });
      await saveSkipId(candidate, 'key', 'new', 3, () {
        newBuilds++;
        return 42;
      });
      expect(candidate.raw, old.raw);
      expect(candidate.writes, old.writes);
      expect(newBuilds, oldBuilds);
    }

    // Retain the old key-coercing copy path for unexpected decoder shapes.
    final legacyDecoder = JsonDecoder((key, value) => key == null
        ? <Object?, Object?>{1: 'first', 'keep': {'tmdb': 7}}
        : value);
    final old = _Memory('{"ignored":9}');
    final candidate = _Memory(old.raw);
    await _oldWrite(old, 'key', 'new', 3, () => 3, decoder: legacyDecoder);
    await saveSkipId(candidate, 'key', 'new', 3, () => 3, decoder: legacyDecoder);
    expect(candidate.raw, old.raw);
    expect(candidate.raw, '{"1":"first","keep":{"tmdb":7},"new":3}');
  });

  test('failed writes and values cannot mutate the original persisted string', () async {
    const raw = '{"keep":1}';
    for (final limit in [0, -1, 2]) {
      final old = _Memory(raw, failWrite: true);
      final candidate = _Memory(raw, failWrite: true);
      await _oldWrite(old, 'key', 'new', limit, () => 2);
      await saveSkipId(candidate, 'key', 'new', limit, () => 2);
      expect(candidate.raw, raw);
      expect(candidate.writes, old.writes);
    }
    final old = _Memory(raw);
    final candidate = _Memory(raw);
    Object badValue() => throw StateError('cannot build value');
    await _oldWrite(old, 'key', 'new', 2, badValue);
    await saveSkipId(candidate, 'key', 'new', 2, badValue);
    expect(candidate.raw, old.raw);
    expect(candidate.writes, 0);
  });
}
