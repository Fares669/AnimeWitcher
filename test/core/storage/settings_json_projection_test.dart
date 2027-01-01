import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

const _coversKey = 'manga_reader_custom_covers_json';
const _readerKey = 'manga_reader_settings_json';
const _searchKey = 'animewitcher_search_settings_json';
const _search2Key = 'animewitcher_search_settings2_json';
const _stock = bool.fromEnvironment('SETTINGS_JSON_MAP_STOCK');

Map<String, dynamic> _previousRead(
  StorageService storage,
  String key, {
  void Function()? copiedEntry,
}) {
  try {
    final raw = storage.getString(key);
    if (raw == null || raw.trim().isEmpty) return const <String, dynamic>{};
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return const <String, dynamic>{};
    return decoded.map<String, dynamic>((dynamic k, dynamic v) {
      copiedEntry?.call();
      return MapEntry<String, dynamic>(k.toString(), v);
    });
  } catch (_) {
    return const <String, dynamic>{};
  }
}

Map<String, String> _previousCovers(Map<String, dynamic> raw) =>
    <String, String>{
      for (final entry in raw.entries)
        if (entry.value != null && entry.value.toString().trim().isNotEmpty)
          entry.key: entry.value.toString(),
    };

Future<Box<dynamic>> _temporarySettingsBox() async {
  final root = await Directory.systemTemp.createTemp('aw-settings-json-');
  addTearDown(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });
  Hive.init(root.path);
  return Hive.openBox<dynamic>('settings-json-fixture');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reopened Hive settings reuse their fresh JSON maps without cloning rows', () async {
    var box = await _temporarySettingsBox();
    final seed = SettingsRepository(StorageService()..debugBindSettingsBox(box));
    final covers = <String, String>{
      for (var i = 0; i < 1200; i++)
        'https://fixture.invalid/manga/$i': 'file:///fixture/cover-$i.jpg',
    };
    const reader = MangaReaderSettings(
      personalReaderModes: {'fixture-0': MangaReaderMode.webtoon},
    );
    final readerWire = reader.toJson();
    const search = <String, dynamic>{
      'app_id': 'fixture-app', 'api_key': 'synthetic-only',
      'is_search_active': true,
    };
    const search2 = <String, dynamic>{
      'app_id': 'fixture-app-2', 'api_key': 'synthetic-only-2',
    };
    await seed.saveMangaReaderCustomCovers(covers);
    await seed.saveMangaReaderSettings(readerWire);
    await seed.saveAnimeWitcherSearchSettings(search);
    await seed.saveAnimeWitcherSearchSettings2(search2);
    await box.close();
    box = await Hive.openBox<dynamic>('settings-json-fixture');
    final storage = StorageService()..debugBindSettingsBox(box);
    final candidate = SettingsRepository(storage);
    final projections = <(int, bool)>[];
    candidate.debugJsonMapProjection = (entries, reused) {
      projections.add((entries, reused));
    };

    var previousCopies = 0;
    Map<String, dynamic> previous(String key) => _previousRead(
      storage, key, copiedEntry: () => previousCopies++,
    );
    final oldCovers = _previousCovers(previous(_coversKey));
    final oldReader = previous(_readerKey);
    final oldSearch = previous(_searchKey);
    final oldSearch2 = previous(_search2Key);
    final actualCovers = candidate.getMangaReaderCustomCovers();
    final actualReader = candidate.getMangaReaderSettings();
    final actualSearch = candidate.getAnimeWitcherSearchSettings();
    final actualSearch2 = candidate.getAnimeWitcherSearchSettings2();
    expect(actualCovers, covers);
    expect(actualCovers, oldCovers);
    expect(actualReader, oldReader);
    expect(actualSearch, oldSearch);
    expect(actualSearch2, oldSearch2);
    expect(actualSearch, search);
    expect(actualSearch2, search2);
    expect(MangaReaderSettings.fromJson(actualReader), reader);
    expect(jsonEncode(actualCovers), jsonEncode(oldCovers));
    expect(jsonEncode(actualReader), jsonEncode(oldReader));
    expect(jsonEncode(actualSearch), jsonEncode(oldSearch));
    expect(jsonEncode(actualSearch2), jsonEncode(oldSearch2));
    expect(projections, [
      (covers.length, !_stock), (readerWire.length, !_stock),
      (search.length, !_stock), (search2.length, !_stock),
    ]);
    final candidateCopies = projections.fold<int>(
      0, (sum, p) => sum + (p.$2 ? 0 : p.$1),
    );
    expect(previousCopies, covers.length + readerWire.length + search.length + search2.length);
    expect(candidateCopies, _stock ? previousCopies : 0);
    debugPrint('SETTINGS_JSON_MAP_COPIES stock=$_stock reference=$previousCopies actual=$candidateCopies');

    final originalReaderText = storage.getString(_readerKey);
    (actualReader['personalReaderModes'] as Map<String, dynamic>)['fixture-0'] = 'pagedRtl';
    actualReader.remove('defaultMode');
    actualCovers.remove(covers.keys.first);
    actualCovers['local-only'] = 'file:///local-only.jpg';
    actualSearch['app_id'] = 'edited-locally';
    actualSearch2.clear();
    expect(storage.getString(_readerKey), originalReaderText);
    expect(candidate.getMangaReaderSettings(), oldReader);
    expect(candidate.getMangaReaderCustomCovers(), oldCovers);
    expect(candidate.getAnimeWitcherSearchSettings(), oldSearch);
    expect(candidate.getAnimeWitcherSearchSettings2(), oldSearch2);

    await box.put(_readerKey, '{"defaultMode":"webtoon"}');
    expect(candidate.getMangaReaderSettings(), {'defaultMode': 'webtoon'});
    await box.delete(_readerKey);
    expect(candidate.getMangaReaderSettings(), isEmpty);
  });

  test('invalid, empty, mixed and duplicate JSON values keep previous behavior', () async {
    final box = await _temporarySettingsBox();
    final storage = StorageService()..debugBindSettingsBox(box);
    final repo = SettingsRepository(storage);
    for (final raw in <Object?>[
      null, '', '   ', 42, 'not JSON', '[]', '7', 'true', 'null', '{}',
      '{"duplicate":1,"duplicate":2,"null":null,"empty":"  ",'
          '"padded":" file:///cover.jpg ","list":[1,true],"nested":{"id":9}}',
    ]) {
      for (final key in [_readerKey, _coversKey]) {
        if (raw == null) {
          await box.delete(key);
        } else {
          await box.put(key, raw);
        }
      }
      final old = _previousRead(storage, _readerKey);
      final actual = repo.getMangaReaderSettings();
      expect(actual, old);
      expect(jsonEncode(actual), jsonEncode(old));
      final oldCovers = _previousCovers(_previousRead(storage, _coversKey));
      final actualCovers = repo.getMangaReaderCustomCovers();
      expect(actualCovers, oldCovers);
      expect(jsonEncode(actualCovers), jsonEncode(oldCovers));
      if (raw == '{}') {
        actual['local'] = true;
        expect(repo.getMangaReaderSettings(), isEmpty);
      }
      if (raw == null || raw == 'not JSON') {
        expect(() => actual['local'] = true, throwsUnsupportedError);
      }
      expect(actualCovers..['local'] = 'mutable', containsPair('local', 'mutable'));
      expect(repo.getMangaReaderCustomCovers(), oldCovers);
      expect(box.get(_readerKey), raw);
      expect(box.get(_coversKey), raw);
    }
    await box.close();
    expect(repo.getMangaReaderSettings(), isEmpty);
    expect(repo.getMangaReaderCustomCovers(), isEmpty);
  });
}
