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
    rows[key] = value;
  }

  @override
  Future<void> delete(dynamic key) async {
    writes.add((operation: 'delete', key: key));
    if (key == failDeleteKey) throw StateError('fixture delete failed');
    rows.remove(key);
  }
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
