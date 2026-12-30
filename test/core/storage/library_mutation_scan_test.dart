import 'dart:collection';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart' show Box;

final class _CountedBox extends Fake implements Box<dynamic> {
  _CountedBox(Map<dynamic, dynamic> source) : rows = Map.of(source);

  final Map<dynamic, dynamic> rows;
  int indexedReads = 0;
  int keyedReads = 0;
  int keySteps = 0;
  int valueSteps = 0;
  final writes = <({String operation, dynamic key})>[];
  dynamic failDeleteKey;
  dynamic failPutKey;

  @override
  int get length => rows.length;

  @override
  Iterable<dynamic> get keys => rows.keys.map((key) {
    keySteps++;
    return key;
  });

  @override
  Iterable<dynamic> get values => rows.values.map((value) {
    valueSteps++;
    return value;
  });

  @override
  dynamic keyAt(int index) {
    indexedReads++;
    return rows.keys.elementAt(index);
  }

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) {
    keyedReads++;
    return rows.containsKey(key) ? rows[key] : defaultValue;
  }

  @override
  Future<void> put(dynamic key, dynamic value) async {
    writes.add((operation: 'put', key: key));
    if (key == failPutKey) throw StateError('fixture put failed');
    rows[key] = value;
  }

  @override
  Future<void> delete(dynamic key) async {
    writes.add((operation: 'delete', key: key));
    if (key == failDeleteKey) throw StateError('fixture delete failed');
    rows.remove(key);
  }
}

final class _CopyRejectingMap extends MapBase<dynamic, dynamic> {
  final source = <dynamic, dynamic>{'url': 'https://fixture.invalid/not-target'};
  int directReads = 0;
  int copyWalks = 0;
  @override
  Iterable<dynamic> get keys {
    copyWalks++;
    throw StateError('fixture custom map cannot be copied');
  }
  @override
  dynamic operator [](Object? key) {
    directReads++;
    return source[key];
  }
  @override
  void operator []=(dynamic key, dynamic value) => source[key] = value;
  @override
  void clear() => source.clear();
  @override
  dynamic remove(Object? key) => source.remove(key);
}

const _url = 'https://animewitcher.com/watch/fixture';
const _alias = ' HTTP://WWW.ANIMEWITCHER.COM/watch/fixture/extra?x=1 ';
MultimediaItem _item() => MultimediaItem(
  title: 'Fresh title',
  url: _url,
  posterUrl: 'https://fixture.invalid/poster',
  contentType: MultimediaContentType.anime,
);

void main() {
  test('custom map copy errors stay ahead of later matching rows', () async {
    final rejecting = _CopyRejectingMap();
    final box = _CountedBox({
      'a-custom': rejecting,
      'b-target': {'url': _url, 'libraryCategory': 'watching'},
    });
    final storage = StorageService()..debugBindLibraryBox(box);
    await expectLater(storage.setLibraryItemCategory(_url, 'completed'), throwsStateError);
    await expectLater(storage.markLibraryItemSynced(_url, accountUid: 'owner', syncedAt: 42), throwsStateError);
    expect(rejecting.copyWalks, greaterThanOrEqualTo(2));
    expect(rejecting.directReads, 0, reason: 'Do not probe custom raw getter before its copy');
    expect(box.writes, isEmpty);
  });

  test('unusual keys and malformed URLs keep copy-first behavior and alias rollback', () async {
    final custom = LinkedHashMap<String, dynamic>(
      equals: (a, b) => a.toLowerCase() == b.toLowerCase(),
      hashCode: (value) => value.toLowerCase().hashCode,
    )
      ..['URL'] = _url
      ..['animeWitcherSyncedUid'] = 'custom-owner';
    expect(custom['url'], _url);
    final mixed = <dynamic, dynamic>{3: 'legacy', 'url': 'https://fixture.invalid/other'};
    final missing = <String, dynamic>{'title': 'No URL'};
    final malformed = <String, dynamic>{'url': 7};
    final alias = <String, dynamic>{
      'url': _alias, 'libraryCategory': 'watching', 'isFavorite': '1',
      'animeWitcherSyncedUid': 'owner-a', 'animeWitcherSyncedAt': 1,
      'legacy_extra': [true, 7, null],
    };
    final duplicate = <String, dynamic>{
      'url': _url, 'libraryCategory': 'onHold', 'animeWitcherSyncedUid': 'owner-b',
    };
    final box = _CountedBox({
      'a-custom': custom, 'b-mixed': mixed, 'c-missing': missing,
      'd-malformed': malformed, 'e-alias': alias, 'f-duplicate': duplicate,
    });
    final storage = StorageService()..debugBindLibraryBox(box);
    final copied = <int>[];
    storage.debugLibraryMutationRowCopy = copied.add;
    await expectLater(storage.setLibraryItemCategory(_url, 'completed'), throwsA(isA<TypeError>()));
    expect(copied, [custom.length, mixed.length, missing.length, malformed.length]);
    expect(box.writes, isEmpty);
    box.rows.remove('d-malformed');
    copied.clear();
    await storage.setLibraryItemCategory(_url, 'completed');
    expect(copied, [custom.length, mixed.length, missing.length, alias.length]);
    expect(box.rows['e-alias'], containsPair('libraryCategory', 'completed'));
    expect(box.rows['e-alias'], containsPair('isFavorite', '1'));
    expect(alias['libraryCategory'], 'watching');
    expect(duplicate['libraryCategory'], 'onHold');
    expect(custom['animeWitcherSyncedUid'], 'custom-owner');
    final held = box.rows['e-alias'] as Map;
    box.failPutKey = 'e-alias';
    copied.clear();
    await expectLater(storage.markLibraryItemSynced(_url, accountUid: 'new-owner', syncedAt: 70), throwsStateError);
    expect(copied, [custom.length, mixed.length, missing.length, held.length]);
    expect(box.rows['e-alias'], same(held));
    expect(held['animeWitcherSyncedUid'], 'owner-a');
    expect(held['animeWitcherSyncedAt'], 1);
    box.failPutKey = null;
    await storage.markLibraryItemSynced(_url, accountUid: 'new-owner', syncedAt: 70);
    expect(box.rows['e-alias'], containsPair('animeWitcherSyncedUid', 'new-owner'));
    expect(box.rows['e-alias'], containsPair('animeWitcherSyncedAt', 70));
    expect(duplicate['animeWitcherSyncedUid'], 'owner-b');
  });

  test('library mutations retain ordered winners without indexed seeks', () async {
    final box = _CountedBox({
      for (var i = 0; i < 512; i++)
        i: i % 8 == 0 ? 'legacy scalar' : {
          'url': 'https://fixture.invalid/media/$i',
          'libraryCategory': 'watching',
        },
      'a-first': {
        'url': _alias,
        'libraryCategory': 'on_Hold',
        'isFavorite': '1',
        'animeWitcherSyncedUid': 'first-owner',
        'animeWitcherSyncedAt': 1,
      },
      'b-second': {
        'url': _url,
        'libraryCategory': 'watching',
        'isFavorite': false,
        'animeWitcherSyncedUid': 'second-owner',
      },
      _url: {
        'url': _url,
        'libraryCategory': 'noWatching',
        'isFavorite': false,
        'animeWitcherSyncedUid': 'canonical-owner',
      },
    });
    final storage = StorageService()..debugBindLibraryBox(box);

    await storage.setLibraryItemCategory(_url, 'completed');
    await storage.markLibraryItemSynced(_url, accountUid: 'updated-owner', syncedAt: 70);
    expect(box.rows['a-first'], containsPair('libraryCategory', 'completed'));
    expect(box.rows['a-first'], containsPair('animeWitcherSyncedUid', 'updated-owner'));
    expect(box.rows['b-second'], containsPair('animeWitcherSyncedUid', 'second-owner'));
    expect(box.rows[_url], containsPair('libraryCategory', 'noWatching'));

    await storage.addToLibrary(_item(), updatedAt: 90);
    expect(box.rows['a-first'], isNull);
    expect(box.rows['b-second'], isNull);
    expect(box.rows[_url], containsPair('title', 'Fresh title'));
    expect(box.rows[_url], containsPair('libraryCategory', 'completed'));
    expect(box.rows[_url], containsPair('isFavorite', true));
    expect(box.rows[_url], containsPair('animeWitcherSyncedUid', 'updated-owner'));
    expect(box.rows[_url], containsPair('animeWitcherSyncedAt', 70));
    expect(box.rows[_url], containsPair('updatedAt', 90));
    await storage.removeFromLibrary(_alias);

    expect(box.rows.length, 512);
    expect(box.writes, [
      (operation: 'put', key: 'a-first'),
      (operation: 'put', key: 'a-first'),
      (operation: 'delete', key: 'a-first'),
      (operation: 'delete', key: 'b-second'),
      (operation: 'put', key: _url),
      (operation: 'delete', key: _url),
    ]);
    expect(box.keySteps, 2054);
    expect(box.valueSteps, 2054);
    expect(box.indexedReads, 0);
    expect(box.keyedReads, 0);
    // ignore: avoid_print
    print('LIBRARY_MUTATION_ROWS rows=2054 indexed=${box.indexedReads} keyed=${box.keyedReads}');
  });

  test('malformed trailing rows do not permit partial alias deletes', () async {
    final box = _CountedBox({
      'a-first': {'url': _alias, 'libraryCategory': 'watching'},
      _url: {'url': _url, 'libraryCategory': 'watching'},
      'z-malformed': {'url': 7},
    });
    final storage = StorageService()..debugBindLibraryBox(box);
    await storage.setLibraryItemCategory(_url, 'completed');
    await storage.markLibraryItemSynced(_url, accountUid: 'owner', syncedAt: 50);
    expect(box.rows['a-first'], containsPair('libraryCategory', 'completed'));
    expect(box.rows['a-first'], containsPair('animeWitcherSyncedAt', 50));
    box.writes.clear();
    await expectLater(storage.addToLibrary(_item()), throwsA(isA<TypeError>()));
    await expectLater(storage.removeFromLibrary(_url), throwsA(isA<TypeError>()));
    expect(box.writes, isEmpty);
    expect(box.rows.keys, ['a-first', _url, 'z-malformed']);
  });

  test('alias deletions still await in order and stop on write failure', () async {
    for (final add in [true, false]) {
      final box = _CountedBox({
        'a-first': {'url': _alias},
        'b-second': {'url': _url},
        _url: {'url': _url},
      })..failDeleteKey = 'b-second';
      final storage = StorageService()..debugBindLibraryBox(box);
      await expectLater(
        add ? storage.addToLibrary(_item()) : storage.removeFromLibrary(_url),
        throwsStateError,
      );
      expect(box.writes, [
        (operation: 'delete', key: 'a-first'),
        (operation: 'delete', key: 'b-second'),
      ]);
      expect(box.rows.keys, ['b-second', _url]);
    }
  });
}
