import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/safe_uri.dart';
import 'package:animewitcher/features/library/domain/custom_library_list.dart';
import 'package:animewitcher/features/library/presentation/custom_lists_provider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

final _ownerProvider = NotifierProvider<_Owner, CustomLibraryScope?>(_Owner.new);

final class _Owner extends Notifier<CustomLibraryScope?> {
  @override
  CustomLibraryScope? build() => null;
  void use(CustomLibraryScope owner) => state = owner;
}

final class _CountedStorage extends StorageService {
  final reads = <String>[];
  final writes = <String>[];
  bool rejectWrite = false;

  @override
  String? getString(String key) {
    reads.add(key);
    return super.getString(key);
  }

  @override
  Future<void> setString(String key, String? value) async {
    writes.add(key);
    if (rejectWrite) throw StateError('fixture write rejected');
    await super.setString(key, value);
  }
}

const _listCount = 20;
const _titleCount = 120;
const _boxName = 'custom-list-materialization-fixture';

Map<String, Object?> _item(int i, int j, {required bool canonical}) {
  final id = 'list-$i-title-$j';
  final type = ['anime', 'movie', 'series'][j % 3];
  final poster = 'https://artwork.invalid/$id.jpg';
  return {
    'title': canonical ? 'Title $i/$j' : '  Title $i/$j  ',
    'url': canonical
        ? 'https://animewitcher.com/watch/$id'
        : ' http://www.animewitcher.com/WATCH/$id/?unused=$j ',
    'posterUrl': j % 11 == 0
        ? (canonical ? '' : 'https://user@artwork.invalid/$id.jpg')
        : (canonical ? poster : ' $poster '),
    'type': type,
    if (j.isEven) 'year': 2000 + j % 26,
    if (!canonical) 'headers': {'fixture': 'must not be retained'},
  };
}

Map<String, Object?> _list(int i, {required bool canonical, bool edited = false}) => {
  'id': 'list-$i',
  'name': edited ? 'Changed name' : (canonical ? 'List $i' : '  List $i  '),
  'description': edited ? 'Changed notes' : (canonical ? 'Notes $i' : ' Notes $i '),
  'cover': {'style': i % 24},
  'items': [
    for (var j = 0; j < _titleCount; j++) _item(i, j, canonical: canonical),
    if (!canonical)
      {
        'title': 'Legacy manga',
        'url': 'not a native anime URL',
        'posterUrl': '',
        'type': 'manga',
      },
  ],
};

String _wire({required bool canonical, bool edited = false}) => jsonEncode({
  'version': 1,
  'lists': [
    for (var i = 0; i < _listCount; i++)
      _list(i, canonical: canonical, edited: edited && i == 0),
  ],
});

Map<String, Object?> _singleList(Iterable<Object?> items) => {
  'id': 'fixture',
  'name': 'Fixture',
  'description': '',
  'items': items.toList(),
};

Matcher _format(String message) => isA<FormatException>()
    .having((error) => error.message, 'message', message);

// The exact prior URL parser, independently exercised against the public
// helper and the stored-row hydration path. All legacy separators and URI
// decoding behavior (including errors) belong to this oracle.
String? _previousCustomListRoute(String url) {
  final uri = safeTryParseUri(url);
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.userInfo.isNotEmpty ||
      (uri.host != 'animewitcher.com' && uri.host != 'www.animewitcher.com')) {
    return null;
  }
  final segments = uri.pathSegments.where((value) => value.isNotEmpty).toList();
  if (segments.length != 2 || segments.first.toLowerCase() != 'watch') {
    return null;
  }
  final id = segments.last.trim();
  if (id.isEmpty ||
      id == '.' ||
      id == '..' ||
      RegExp(r'[/\\\x00-\x1F\x7F]').hasMatch(id)) {
    return null;
  }
  return id;
}

String _previousCustomListKey(String id) => Uri(
  scheme: 'https',
  host: 'animewitcher.com',
  pathSegments: ['watch', id],
).toString();

Object? _outcome(Object? Function() read) {
  try {
    return read();
  } catch (error) {
    return (error.runtimeType, error.toString());
  }
}

// fromJson is also public: preserve the existing validation/getter order even
// for an unusual Map that does not behave like a freshly decoded JSON row.
final class _ObservedRow extends MapBase<String, Object?> {
  _ObservedRow(this.delegate, {this.changeRead});
  final Map<String, Object?> delegate;
  final Object? Function(Object? key, int reads, Object? value)? changeRead;
  final reads = <Object?>[];

  @override
  Object? operator [](Object? key) {
    reads.add(key);
    final value = delegate[key];
    final change = changeRead;
    return change == null ? value : change(key, reads.length, value);
  }

  @override
  void operator []=(String key, Object? value) => delegate[key] = value;
  @override
  Iterable<String> get keys => delegate.keys;
  @override
  Object? remove(Object? key) => delegate.remove(key);
  @override
  void clear() => delegate.clear();
}

final class _ObservedItem extends MultimediaItem {
  _ObservedItem({
    String provider = animeWitcherNativeProviderId,
    MultimediaContentType type = MultimediaContentType.anime,
    String url = 'http://www.animewitcher.com/WATCH/fixture/?q=old',
  }) : super(
         provider: provider,
         contentType: type,
         url: url,
         title: ' Fixture ',
         posterUrl: ' https://artwork.invalid/fixture.jpg ',
         year: 2020,
       );
  final reads = <String>[];

  @override
  String? get provider { reads.add('provider'); return super.provider; }
  @override
  MultimediaContentType get contentType { reads.add('type'); return super.contentType; }
  @override
  String get url { reads.add('url'); return super.url; }
  @override
  String get title { reads.add('title'); return super.title; }
  @override
  String get posterUrl { reads.add('poster'); return super.posterUrl; }
  @override
  int? get year { reads.add('year'); return super.year; }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reopened Hive custom-list restore and serialized edits hydrate each stored title once', () async {
    final root = await Directory.systemTemp.createTemp('aw-custom-list-hydration-');
    Hive.init(root.path);
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    final owner = CustomLibraryScope.native(uid: 'fixture-owner-a');
    final other = CustomLibraryScope.native(uid: 'fixture-owner-b');
    final seedWire = _wire(canonical: false);
    final otherWire = jsonEncode({
      'version': 1,
      'lists': [_singleList(const [])],
    });
    var box = await Hive.openBox<dynamic>(_boxName);
    await box.putAll({owner.storageKey: seedWire, other.storageKey: otherWire});
    await box.close();
    box = await Hive.openBox<dynamic>(_boxName);
    final storage = _CountedStorage()..debugBindSettingsBox(box);
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        customListScopeProvider.overrideWith((ref) => ref.watch(_ownerProvider)),
      ],
    );
    addTearDown(container.dispose);
    container.read(_ownerProvider.notifier).use(owner);

    // CUSTOM_LIST_HYDRATION_TRACE_BEGIN
    final initial = await container.read(customListsProvider.future);
    final notifier = container.read(customListsProvider.notifier);
    expect(initial, hasLength(_listCount));
    expect(initial.every((list) => list.items.length == _titleCount), isTrue);
    expect(jsonEncode({'version': 1, 'lists': initial.map((e) => e.toJson()).toList()}),
        _wire(canonical: true));
    expect(() => initial.first.items.clear(), throwsUnsupportedError);
    expect(initial.expand((list) => list.items).every((item) =>
        item.provider == animeWitcherNativeProviderId && item.headers == null &&
        item.streams == null && item.episodes == null && item.syncData == null), isTrue);

    for (var i = 1; i <= 4; i++) {
      await notifier.updateList(owner, 'list-$i',
          name: 'List $i', description: 'Notes $i');
    }
    expect(storage.writes, isEmpty);
    expect(box.get(owner.storageKey), seedWire);
    await notifier.updateList(owner, 'list-0',
        name: 'Changed name', description: 'Changed notes');
    // CUSTOM_LIST_HYDRATION_TRACE_END

    expect(storage.reads, List.filled(6, owner.storageKey));
    expect(storage.writes, [owner.storageKey]);
    final expected = _wire(canonical: true, edited: true);
    expect(box.get(owner.storageKey), expected);
    expect(box.get(other.storageKey), otherWire);
    expect(initial.first.name, 'List 0');
    expect(initial.first.items.first.url, 'https://animewitcher.com/watch/list-0-title-0');
    final published = await container.read(customListsProvider.future);
    expect(published.first.name, 'Changed name');
    expect(published.first.items.map((item) => item.url),
        initial.first.items.map((item) => item.url));
    expect(identical(published.first.items.first, initial.first.items.first), isFalse);
    debugPrint('CUSTOM_LIST_HYDRATION_WIRE reads=${storage.reads.length} '
        'acceptedRows=${6 * _listCount * _titleCount} '
        'inputRows=${6 * _listCount * (_titleCount + 1)} '
        'sha=${sha256.convert(utf8.encode(expected))}');

    storage.rejectWrite = true;
    await expectLater(notifier.updateList(owner, 'list-0',
        name: 'Rejected edit', description: ''), throwsStateError);
    storage.rejectWrite = false;
    expect(box.get(owner.storageKey), expected);
    expect(await container.read(customListsProvider.future), same(published));

    // A direct external malformed edit must not be replaced by the held,
    // previously published good models on the next serial operation.
    const malformed = '{"version":1,"lists":[{"id":"corrupt"}]}';
    await box.put(owner.storageKey, malformed);
    final writesBeforeBadRead = storage.writes.length;
    await expectLater(notifier.updateList(owner, 'list-0',
        name: 'Must not save', description: ''), throwsFormatException);
    expect(storage.writes, hasLength(writesBeforeBadRead));
    expect(box.get(owner.storageKey), malformed);
    await box.put(owner.storageKey, expected);

    container.read(_ownerProvider.notifier).use(other);
    expect((await container.read(customListsProvider.future)).single.id, 'fixture');
    final writesBeforeStale = storage.writes.length;
    await expectLater(notifier.updateList(owner, 'list-0',
        name: 'Stale owner', description: ''), throwsA(isA<CustomListException>()));
    expect(storage.writes, hasLength(writesBeforeStale));
    expect(box.get(owner.storageKey), expected);
    expect(box.get(other.storageKey), otherWire);

    await box.close();
    box = await Hive.openBox<dynamic>(_boxName);
    storage.debugBindSettingsBox(box);
    final store = container.read(customLibraryListStoreProvider);
    final reopened = store.read(owner);
    expect(jsonEncode({'version': 1, 'lists': reopened.map((e) => e.toJson()).toList()}), expected);
    expect(box.get(other.storageKey), otherWire);
  });

  test('stored list validation keeps original malformed and legacy outcomes', () {
    final good = _item(0, 1, canonical: false);
    final canonical = _item(0, 1, canonical: true);
    CustomLibraryList read(Object? row) => CustomLibraryList.fromJson(_singleList([row]));
    expect(read(good).toJson()['items'], [canonical]);
    expect(read({...good, 'type': 'manga', 'url': 'invalid-url'}).items, isEmpty);
    expect(() => read({...good, 'year': '2020'}), throwsA(_format('Invalid custom list item')));
    expect(() => read({...good, 'type': 1}), throwsA(_format('Invalid custom list item')));
    expect(() => read({...good, 'type': 'ANIME'}), throwsA(_format('Invalid custom list item type')));
    for (final row in [
      {...good, 'type': 'livestream'},
      {...good, 'type': 'other'},
      {...good, 'title': '   '},
      {...good, 'url': 'https://user@animewitcher.com/watch/id'},
      {...good, 'url': 'ftp://animewitcher.com/watch/id'},
      {...good, 'url': 'https://animewitcher.com.invalid/watch/id'},
      {...good, 'url': 'https://animewitcher.com/watch/x%2Fy'},
      {...good, 'url': 'https://animewitcher.com/manga/id'},
      {...good, 'url': 'https://animewitcher.com/watch/id/extra'},
    ]) {
      expect(() => read(row), throwsA(_format('Invalid native list item')));
    }
    expect(read({...good, 'url': 'https://animewitcher.com/watch/50%25'}).items.single.url,
        'https://animewitcher.com/watch/50%25');
    expect(() => CustomLibraryList.fromJson(_singleList([good, canonical])),
        throwsA(_format('Duplicate custom list item')));

    final observed = _ObservedRow({...good, 'year': 2020});
    expect(read(observed).items.single.year, 2020);
    expect(observed.reads, ['title', 'url', 'posterUrl', 'type', 'year', 'year',
        'type', 'title', 'url', 'posterUrl', 'year']);
    final changed = _ObservedRow({...good, 'year': 2020},
        changeRead: (key, reads, value) => key == 'title' && reads == 8 ? 42 : value);
    expect(() => read(changed), throwsA(isA<TypeError>()));
    expect(changed.reads, ['title', 'url', 'posterUrl', 'type', 'year', 'year',
        'type', 'title']);
    final legacy = _ObservedRow({...good, 'type': 'manga', 'year': 2020});
    expect(read(legacy).items, isEmpty);
    expect(legacy.reads, ['title', 'url', 'posterUrl', 'type', 'year', 'year', 'type']);
  });

  test('native custom list route scan preserves previous decoded segment and error behavior', () {
    final accepted = <String, String>{
      'https://animewitcher.com/watch/id': 'id',
      ' http://www.animewitcher.com/WATCH/id/?unused=1 ': 'id',
      'https://animewitcher.com///watch//id///?unused=1#anchor': 'id',
      'https://animewitcher.com:8443/watch/id': 'id',
      'https://animewitcher.com/watch/%20id%20': 'id',
      'https://animewitcher.com/watch/id%20with%20spaces': 'id with spaces',
      'https://animewitcher.com/watch/literal%2520': 'literal%20',
      'https://animewitcher.com/watch/bad%zz': 'bad%zz',
      'https://animewitcher.com/watch/%25': '%',
      'https://animewitcher.com/watch/%E6%97%A5%E6%9C%AC': '日本',
      'https://animewitcher.com/watch/%F0%9F%98%80': '😀',
    };
    final variants = <String>[
      ...accepted.keys,
      '',
      ' ',
      'watch/id',
      'https://animewitcher.com',
      'https://animewitcher.com/watch',
      'https://animewitcher.com//watch///',
      'https://animewitcher.com/id/watch',
      'https://animewitcher.com/manga/id',
      'https://animewitcher.com/watch/id/extra',
      'https://animewitcher.com/watch//id//extra//',
      'https://animewitcher.com/watch/id/extra/%FF',
      'https://animewitcher.com/watch/%2e',
      'https://animewitcher.com/watch/%2e%2e',
      'https://animewitcher.com/watch/%20',
      'https://animewitcher.com/watch/a%2Fb',
      'https://animewitcher.com/watch/a%5Cb',
      'https://animewitcher.com/watch/a%00b',
      'https://animewitcher.com/watch/a%1Fb',
      'https://animewitcher.com/watch/a%7Fb',
      'https://animewitcher.com/watch/%FF',
      'https://animewitcher.com/watch/%ED%A0%80',
      'https://animewitcher.com/watch/%E2%82',
      'https://animewitcher.com/watch/${String.fromCharCode(0xd800)}',
      'https://user@animewitcher.com/watch/id',
      'https://animewitcher.com.invalid/watch/id',
      'ftp://animewitcher.com/watch/id',
      '//animewitcher.com/watch/id',
    ];
    // Exercise an ordinary range of legacy separator positions as well as
    // the explicit URI edge cases. Do not normalize the URL before testing.
    for (var prefix = 1; prefix <= 3; prefix++) {
      for (var middle = 1; middle <= 3; middle++) {
        for (var suffix = 0; suffix <= 3; suffix++) {
          variants.add(
            'https://animewitcher.com${'/' * prefix}WATCH${'/' * middle}id${'/' * suffix}',
          );
        }
      }
    }
    final good = _item(0, 1, canonical: false);
    for (final raw in variants) {
      final old = _outcome(() => _previousCustomListRoute(raw));
      if (accepted.containsKey(raw)) expect(old, accepted[raw]);
      final item = _ObservedItem(url: raw);
      expect(_outcome(() => customListAnimeId(item)), old, reason: raw);
      expect(item.reads, ['provider', 'type', 'url'], reason: raw);
      final title = _ObservedItem(url: raw);
      final expectedKey = old is String
          ? _outcome(() => _previousCustomListKey(old))
          : old;
      expect(_outcome(() => customListTitleKey(title)), expectedKey, reason: raw);
      expect(title.reads, ['provider', 'type', 'url'], reason: raw);
      final row = {...good, 'url': raw};
      final hydrated = _outcome(() =>
          CustomLibraryList.fromJson(_singleList([row])).items.single.url);
      final expectedHydration = old == null
          ? _outcome(() => throw const FormatException('Invalid native list item'))
          : expectedKey;
      expect(hydrated, expectedHydration, reason: raw);
    }
  });

  test('public native title validation retains provider, type and getter ordering', () {
    final valid = _ObservedItem();
    final snapshot = customListTitleSnapshot(valid)!;
    expect(snapshot.url, 'https://animewitcher.com/watch/fixture');
    expect(snapshot.title, 'Fixture');
    expect(snapshot.posterUrl, 'https://artwork.invalid/fixture.jpg');
    expect(snapshot.year, 2020);
    expect(valid.reads, ['provider', 'type', 'url', 'title', 'poster', 'type', 'year']);

    final foreign = _ObservedItem(provider: 'witanime');
    expect(customListTitleSnapshot(foreign), isNull);
    expect(foreign.reads, ['provider', 'title']);
    final wrongType = _ObservedItem(type: MultimediaContentType.manga);
    expect(customListTitleSnapshot(wrongType), isNull);
    expect(wrongType.reads, ['provider', 'type', 'title']);
    final wrongUrl = _ObservedItem(url: 'https://animewitcher.com.invalid/watch/fixture');
    expect(customListTitleSnapshot(wrongUrl), isNull);
    expect(wrongUrl.reads, ['provider', 'type', 'url', 'title']);
  });
}
