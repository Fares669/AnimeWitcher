import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/safe_uri.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

const _prefix = 'https://animewitcher.com/watch/';
const _mangaPrefix = 'https://animewitcher.com/manga/';
const _ordinaryRows = 1200;
const _legacyRows = 100;
const _passes = 10;

String _canonical(int i) => '${_prefix}FiX_$i-ABC';
String _alias(int i) => 'https://www.animewitcher.com/watch/FiX_$i-ABC/episode?legacy=1';
String _canonicalManga(int i) => '${_mangaPrefix}FiX_$i-ABC';

// The exact original normalizer remains an independent reference for edge
// cases and the complete ordered/deduplicated persisted shelf.
({String url, bool rebuilt}) _previousCanonical(String raw) {
  final value = raw.trim();
  final uri = safeTryParseUri(value);
  if (uri == null) return (url: value, rebuilt: false);
  final host = uri.host.toLowerCase();
  if ((host == 'animewitcher.com' || host == 'www.animewitcher.com') &&
      uri.pathSegments.length >= 2 &&
      uri.pathSegments.first == 'watch') {
    final animeId = uri.pathSegments[1].trim();
    if (animeId.isEmpty) return (url: value, rebuilt: false);
    final normalized = Uri(
      scheme: 'https', host: 'animewitcher.com',
      pathSegments: <String>['watch', animeId],
    ).toString();
    return (url: normalized, rebuilt: true);
  }
  return (url: value, rebuilt: false);
}

String _legacyUrl(int i) {
  if (i < 40) return _alias(i);
  if (i < 60) return '${_prefix}percent%20$i';
  if (i < 70) return 'HTTPS://ANIMEWITCHER.COM:443/watch/FiX_$i-ABC';
  if (i < 80) return '${_canonical(i)}/?source=old#fragment';
  if (i < 90) return 'https://fixture.invalid/watch/other-$i';
  return [
    _prefix,
    '${_prefix}a.b',
    '${_prefix}a%2Fb',
    '${_prefix}space%20',
    'https://sample-user@animewitcher.com/watch/FiX_4-ABC',
    '$_prefix%',
    '${_prefix}عربي',
    '${_prefix}..',
    _prefix.padRight(251, 'a'),
    'not-a-uri',
  ][i - 90];
}

// Include 20 exact canonical anime rows (already fast on the prior tree),
// 20 watch aliases, and 60 other URLs that must retain the legacy parser.
String _mixedMangaShelfUrl(int i) {
  if (i < 20) return _canonical(i);
  if (i < 40) return _alias(i - 20);
  if (i < 50) return 'https://www.animewitcher.com/manga/Legacy_$i';
  if (i < 60) return '${_canonicalManga(i)}/?source=old#fragment';
  if (i < 70) return '${_mangaPrefix}percent%20$i';
  if (i < 80) return 'https://animewitcher.com:8443/manga/Mixed_$i';
  if (i < 90) return 'https://fixture.invalid/manga/other-$i';
  return [
    _mangaPrefix,
    '${_mangaPrefix}a.b',
    '${_mangaPrefix}a%2Fb',
    '${_mangaPrefix}space%20',
    'https://sample-user@animewitcher.com/manga/FiX_4-ABC',
    '$_mangaPrefix%',
    '${_mangaPrefix}عربي',
    '${_mangaPrefix}..',
    _mangaPrefix.padRight(251, 'a'),
    'not-a-uri',
  ][i - 90];
}

Map<String, dynamic> _row(int i, String raw) => {
  'title': 'Fixture $i',
  'url': raw,
  'posterUrl': 'https://artwork.invalid/poster/$i',
  'bannerUrl': i.isEven ? 'https://artwork.invalid/banner/$i' : null,
  'description': 'Synopsis $i',
  'type': i % 4 == 0 ? 'manga' : 'anime',
  'catalogType': i % 4 == 0 ? 'Manga' : 'TV',
  'year': 2000 + i % 30,
  'isDubbed': i.isEven,
  'provider': i % 7 == 0 ? 'Local' : 'AnimeWitcher',
  'status': ['ongoing', 'completed', 'upcoming'][i % 3],
  'libraryCategory': LibraryCategory.primaryValues[i % 5].storageKey,
  'isFavorite': i % 3 == 0,
  'updatedAt': i,
  'animeWitcherSyncedUid': i.isEven ? 'owner-a' : 'owner-b',
  'animeWitcherSyncedAt': i - 1,
};

Map<String, dynamic> _mangaRow(int i, String raw) => {
  ..._row(i, raw),
  'type': 'manga',
  'catalogType': 'Manga',
};

List<Object?> _modelCard(MultimediaItem item) => [
  item.url, item.title, item.posterUrl, item.bannerUrl, item.description,
  item.contentType.name, item.catalogType, item.year, item.isDubbed,
  item.provider, item.status.name,
];

List<Object?> _rawCard(String url, Map<dynamic, dynamic> raw) => [
  url, raw['title'], raw['posterUrl'], raw['bannerUrl'], raw['description'],
  raw['type'], raw['catalogType'], raw['year'], raw['isDubbed'],
  raw['provider'], raw['status'],
];

typedef _Reference = ({
  List<List<Object?>> cards,
  Map<String, ({int anime, int manga})> counts,
  int rebuilds,
});

_Reference _reference(Box<dynamic> box) {
  final winners = <String, Map<dynamic, dynamic>>{};
  final seenByShelf = <String, Set<String>>{};
  final counts = <String, ({int anime, int manga})>{};
  var rebuilds = 0;
  for (final value in box.values) {
    final raw = value as Map<dynamic, dynamic>;
    final normalized = _previousCanonical(raw['url'] as String);
    if (normalized.rebuilt) rebuilds++;
    final url = normalized.url;
    if (url.isEmpty) continue;
    winners.putIfAbsent(url, () => raw);
    final manga = raw['type'] == 'manga';
    for (final shelf in [raw['libraryCategory'] as String, if (raw['isFavorite'] == true) 'favorite']) {
      if (!(seenByShelf[shelf] ??= <String>{}).add(url)) continue;
      final old = counts[shelf] ?? (anime: 0, manga: 0);
      counts[shelf] = manga
          ? (anime: old.anime, manga: old.manga + 1)
          : (anime: old.anime + 1, manga: old.manga);
    }
  }
  // All seed timestamps are distinct: first raw winner per canonical URL,
  // then descending persisted timestamp just as the complete shelf does.
  final ordered = winners.entries.toList()
    ..sort((a, b) => (b.value['updatedAt'] as int).compareTo(a.value['updatedAt'] as int));
  return (
    cards: [for (final entry in ordered) _rawCard(entry.key, entry.value)],
    counts: counts,
    rebuilds: rebuilds,
  );
}

String _boxWire(Box<dynamic> box) => jsonEncode([
  for (final entry in box.toMap().entries) [entry.key, entry.value],
]);

Future<void> _temporaryHive() async {
  final root = await Directory.systemTemp.createTemp('aw-native-url-normalization-');
  Hive.init(root.path);
  addTearDown(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });
}

MultimediaItem _item(String url) => MultimediaItem(
  title: 'Fixture edited title', url: url, posterUrl: '',
  contentType: MultimediaContentType.anime, provider: 'AnimeWitcher',
);

MultimediaItem _mangaItem(String url) => MultimediaItem(
  title: 'Fixture edited manga', url: url, posterUrl: '',
  contentType: MultimediaContentType.manga, provider: 'AnimeWitcher',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('returning-user library reads retain exact ordered cards and counts across canonical and legacy URLs', () async {
    await _temporaryHive();
    var box = await Hive.openBox<dynamic>(StorageService.kLibraryBox);
    await box.putAll({
      for (var i = 0; i < _ordinaryRows; i++)
        i: _row(i, i % 7 == 0 ? ' \t${_canonical(i)} \n' : _canonical(i)),
      for (var i = 0; i < _legacyRows; i++)
        _ordinaryRows + i: _row(_ordinaryRows + i, _legacyUrl(i)),
    });
    await box.close();
    box = await Hive.openBox<dynamic>(StorageService.kLibraryBox);
    final storage = StorageService()..debugBindLibraryBox(box);
    expect(box.isOpen, isTrue);
    expect(box.length, _ordinaryRows + _legacyRows);
    final rawBefore = _boxWire(box);
    final reference = _reference(box);
    final referenceRebuilds = reference.rebuilds * _passes;
    expect(reference.cards.length, greaterThan(_ordinaryRows));
    expect(referenceRebuilds, greaterThanOrEqualTo(_ordinaryRows * _passes));

    String? visibleWire;
    // CANONICAL_NATIVE_URL_TRACE_BEGIN
    for (var i = 0; i < _passes ~/ 2; i++) {
      final counts = storage.getLocalLibraryCounts();
      final items = storage.getLibraryItems();
      expect(counts, reference.counts);
      expect(items.map(_modelCard).toList(), reference.cards);
      final wire = jsonEncode({
        'counts': {for (final entry in counts.entries)
          entry.key: [entry.value.anime, entry.value.manga]},
        'cards': [for (final item in items) item.toJson()],
      });
      if (visibleWire != null) expect(wire, visibleWire);
      visibleWire = wire;
    }
    // CANONICAL_NATIVE_URL_TRACE_END

    expect(_boxWire(box), rawBefore);
    debugPrint('CANONICAL_NATIVE_URL_WIRE rows=${box.length} '
        'passes=$_passes ordinary=$_ordinaryRows fallback=$_legacyRows '
        'referenceRebuilds=$referenceRebuilds cards=${reference.cards.length} '
        'visibleSha=${sha256.convert(utf8.encode(visibleWire!))} '
        'rawSha=${sha256.convert(utf8.encode(rawBefore))}');

    // A direct edit must be observed on the next scan, not hidden by a
    // normalization memo. Held card snapshots retain their original value.
    final held = storage.getLibraryItems().singleWhere((item) => item.url == _canonical(0));
    await box.put(0, _row(0, '$_prefix%20Moved_ID-0%20'));
    final edited = _reference(box);
    expect(storage.getLocalLibraryCounts(), edited.counts);
    expect(storage.getLibraryItems().map(_modelCard).toList(), edited.cards);
    expect(held.url, _canonical(0));
    final after = _boxWire(box);
    await box.close();
    box = await Hive.openBox<dynamic>(StorageService.kLibraryBox);
    storage.debugBindLibraryBox(box);
    expect(_boxWire(box), after);
    expect(storage.getLibraryItems().map(_modelCard).toList(), edited.cards);
  });

  test('returning-user manga library scans retain exact cards counts and owner metadata', () async {
    await _temporaryHive();
    var box = await Hive.openBox<dynamic>(StorageService.kLibraryBox);
    await box.putAll({
      for (var i = 0; i < _ordinaryRows; i++)
        i: _mangaRow(i, i % 7 == 0
            ? ' \t${_canonicalManga(i)} \n'
            : _canonicalManga(i)),
      for (var i = 0; i < _legacyRows; i++)
        _ordinaryRows + i: i < 40
            ? _row(_ordinaryRows + i, _mixedMangaShelfUrl(i))
            : _mangaRow(_ordinaryRows + i, _mixedMangaShelfUrl(i)),
    });
    await box.close();
    box = await Hive.openBox<dynamic>(StorageService.kLibraryBox);
    final storage = StorageService()..debugBindLibraryBox(box);
    expect(box.length, _ordinaryRows + _legacyRows);
    final rawBefore = _boxWire(box);
    final reference = _reference(box);
    expect(reference.cards, hasLength(_ordinaryRows + _legacyRows - 20));
    var hydrations = 0;
    storage.debugLibraryHydrate = () => hydrations++;

    String? visibleWire;
    // C51_CANONICAL_MANGA_URL_TRACE_BEGIN
    for (var i = 0; i < _passes ~/ 2; i++) {
      final counts = storage.getLocalLibraryCounts();
      final items = storage.getLibraryItems();
      expect(counts, reference.counts);
      expect(items.map(_modelCard).toList(), reference.cards);
      final wire = jsonEncode({
        'counts': {for (final entry in counts.entries)
          entry.key: [entry.value.anime, entry.value.manga]},
        'cards': [for (final item in items) item.toJson()],
      });
      if (visibleWire != null) expect(wire, visibleWire);
      visibleWire = wire;
    }
    // C51_CANONICAL_MANGA_URL_TRACE_END
    expect(hydrations, reference.cards.length * (_passes ~/ 2));
    expect(_boxWire(box), rawBefore);
    debugPrint('C51_CANONICAL_MANGA_URL_WIRE rows=${box.length} '
        'passes=$_passes canonicalManga=$_ordinaryRows mixed=$_legacyRows '
        'cards=${reference.cards.length} hydrations=$hydrations '
        'visibleSha=${sha256.convert(utf8.encode(visibleWire!))} '
        'rawSha=${sha256.convert(utf8.encode(rawBefore))}');

    // The held presentation snapshot is detached; direct edits still take
    // effect in fresh scans and metadata point reads, including changed owner.
    final canonical = _canonicalManga(0);
    final held = storage.getLibraryItems().singleWhere((item) => item.url == canonical);
    expect(storage.getLibraryItemSyncedAccountUid(canonical), 'owner-a');
    final moved = '${_mangaPrefix}Moved%20ID-0/?source=legacy';
    final replacement = _mangaRow(0, moved)
      ..['animeWitcherSyncedUid'] = 'owner-b'
      ..['animeWitcherSyncedAt'] = 123;
    await box.put(0, replacement);
    final edited = _reference(box);
    expect(storage.getLocalLibraryCounts(), edited.counts);
    expect(storage.getLibraryItems().map(_modelCard).toList(), edited.cards);
    expect(held.url, canonical);
    expect(storage.getLibraryItemSyncedAccountUid(canonical), isNull);
    expect(storage.getLibraryItemSyncedAccountUid(moved), 'owner-b');
    expect(storage.getLibraryItemSyncedAt(moved), 123);
    final after = _boxWire(box);
    await box.close();
    box = await Hive.openBox<dynamic>(StorageService.kLibraryBox);
    storage.debugBindLibraryBox(box);
    expect(_boxWire(box), after);
    expect(storage.getLibraryItems().map(_modelCard).toList(), edited.cards);
    expect(storage.getLibraryItemSyncedAccountUid(moved), 'owner-b');
  });

  test('canonical manga URI boundaries keep old history keys and malformed-route behavior', () async {
    await _temporaryHive();
    final library = await Hive.openBox<dynamic>(StorageService.kLibraryBox);
    final history = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    final resume = await Hive.openBox<dynamic>(StorageService.kContinueWatchingBox);
    final storage = StorageService()..debugBindLibraryBox(library);
    final samples = <String>[
      for (final code in 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_'.codeUnits)
        '$_mangaPrefix${String.fromCharCode(code)}',
      ' ${_canonicalManga(2)} \t\n',
      _mangaPrefix.padRight(250, 'A'),
      _mangaPrefix.padRight(251, 'B'),
      _mangaPrefix,
      '',
      '  ',
      'https://ANIMEWITCHER.COM/manga/Upper',
      'HTTPS://animewitcher.com/manga/Upper',
      'https://www.animewitcher.com/manga/Id',
      'https://sample-user@animewitcher.com/manga/Id',
      'https://animewitcher.com:8443/manga/Id',
      'http://animewitcher.com/manga/Id',
      'ftp://animewitcher.com/manga/Id',
      'https://animewitcher.com.invalid/manga/Id',
      'https://animewitcher.com/MANGA/Id',
      'https://animewitcher.com//manga//Id',
      '${_mangaPrefix}Id/?q=1',
      '${_mangaPrefix}Id#fragment',
      '${_mangaPrefix}Id/',
      '${_mangaPrefix}Id/chapter',
      '${_mangaPrefix}Id%2Fmore',
      '${_mangaPrefix}Id%5Cmore',
      '${_mangaPrefix}%20Id%20',
      '${_mangaPrefix}a.b',
      '${_mangaPrefix}a~b',
      '${_mangaPrefix}a+b',
      '${_mangaPrefix}.',
      '${_mangaPrefix}../other',
      // Dot segments may make a nominal manga pathname into a watch route.
      // The original legacy parser still owns that normalization.
      '${_mangaPrefix}../watch/FiX_0-ABC',
      '${_mangaPrefix}%2e%2e/watch/FiX_0-ABC',
      '$_mangaPrefix%',
      '${_mangaPrefix}%FF',
      '${_mangaPrefix}%ED%A0%80',
      '${_mangaPrefix}%E2%82',
      '${_mangaPrefix}عربى',
      '${_mangaPrefix}a\u0000b',
      '${_mangaPrefix}a\\b',
      'not-a-uri',
    ];
    for (final raw in samples) {
      await library.clear();
      await library.put(0, _mangaRow(0, raw));
      await history.clear();
      storage.debugBindHistoryBoxes(history: history, continueWatching: resume);
      String? normalized;
      Object? referenceError;
      try {
        normalized = _previousCanonical(raw).url;
      } catch (error) {
        referenceError = error;
      }
      if (referenceError != null) {
        final expectedError = referenceError;
        final matcher = predicate<Object>((error) =>
            error.runtimeType == expectedError.runtimeType &&
            error.toString() == expectedError.toString());
        expect(() => storage.getLibraryItems(), throwsA(matcher), reason: raw);
        await expectLater(
          storage.saveProgress(_mangaItem(raw), 10, 100, timestamp: 1),
          throwsA(matcher),
        );
        expect(history.isEmpty, isTrue);
        continue;
      }
      final url = normalized!;
      expect(storage.getLibraryItems().map((item) => item.url),
          url.isEmpty ? <String>[] : [url], reason: raw);
      if (url.isEmpty) continue;
      await storage.saveProgress(_mangaItem(raw), 10, 100, timestamp: 1);
      final oldKey = url.length <= 250 ? url : md5.convert(utf8.encode(url)).toString();
      expect(history.keys, [oldKey], reason: raw);
      expect((history.get(oldKey) as Map<dynamic, dynamic>)['url'], url, reason: raw);
      expect(resume.isEmpty, isTrue);
    }
  });

  test('canonical manga mutations preserve independent legacy aliases and owner guards', () async {
    await _temporaryHive();
    var library = await Hive.openBox<dynamic>(StorageService.kLibraryBox);
    var history = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    final resume = await Hive.openBox<dynamic>(StorageService.kContinueWatchingBox);
    final canonical = _canonicalManga(1);
    final alias = '$canonical/?source=legacy';
    expect(_previousCanonical(canonical).url, canonical);
    expect(_previousCanonical(alias).url, alias);
    final storage = StorageService()
      ..debugBindLibraryBox(library)
      ..debugBindHistoryBoxes(history: history, continueWatching: resume);
    final originalAlias = _mangaRow(0, alias)
      ..['animeWitcherSyncedUid'] = 'other-owner'
      ..['animeWitcherSyncedAt'] = 19
      ..['libraryCategory'] = 'completed'
      ..['isFavorite'] = true;
    await library.putAll({
      0: originalAlias,
      canonical: (_mangaRow(1, canonical)
        ..['animeWitcherSyncedUid'] = 'current-owner'
        ..['animeWitcherSyncedAt'] = 21
        ..['libraryCategory'] = 'watching'
        ..['isFavorite'] = false),
    });
    final aliasWire = jsonEncode(library.get(0));
    await storage.addToLibrary(_mangaItem(canonical), updatedAt: 99);
    expect(library.keys, [0, canonical]);
    final saved = library.get(canonical) as Map<dynamic, dynamic>;
    expect(saved['url'], canonical);
    expect(saved['libraryCategory'], 'watching');
    expect(saved['isFavorite'], isFalse);
    expect(saved['animeWitcherSyncedUid'], 'current-owner');
    expect(saved['animeWitcherSyncedAt'], 21);
    expect(jsonEncode(library.get(0)), aliasWire);
    await storage.markLibraryItemSynced(canonical, accountUid: 'current-owner', syncedAt: 25);
    expect(storage.getLibraryItemSyncedAt(canonical), 25);
    expect(storage.getLibraryItemSyncedAccountUid(alias), 'other-owner');
    expect(jsonEncode(library.get(0)), aliasWire);

    await history.putAll({
      'legacy-manga-alias': {
        'url': alias, 'title': 'Alias', 'timestamp': 1,
        'animeWitcherSyncedUid': 'other-owner',
        'animeWitcherSyncedAt': 5,
        'contentType': 'manga', 'provider': 'AnimeWitcher',
      },
      'canonical-main': {
        'url': canonical, 'title': 'Previous', 'timestamp': 2,
        'animeWitcherSyncedUid': 'current-owner',
        'animeWitcherSyncedAt': 8,
        'contentType': 'manga', 'provider': 'AnimeWitcher',
      },
    });
    final aliasHistoryWire = jsonEncode(history.get('legacy-manga-alias'));
    await storage.saveProgress(_mangaItem(canonical), 20, 200, timestamp: 9);
    expect(history.keys.toSet(), {'legacy-manga-alias', canonical});
    final updated = history.get(canonical) as Map<dynamic, dynamic>;
    expect(updated['url'], canonical);
    expect(updated['animeWitcherSyncedUid'], 'current-owner');
    expect(updated['animeWitcherSyncedAt'], 8);
    expect(updated['position'], 20);
    expect(jsonEncode(history.get('legacy-manga-alias')), aliasHistoryWire);
    final held = storage.getWatchHistory();
    expect(held.map((row) => row['url']), [canonical, alias]);
    expect(await storage.removeSelectedHistory(_mangaItem(canonical),
        ownerUid: 'other-owner'), isFalse);
    expect(storage.getWatchHistory(), same(held));
    expect(await storage.removeSelectedHistory(_mangaItem(canonical),
        ownerUid: 'current-owner'), isTrue);
    expect(history.keys, ['legacy-manga-alias']);
    expect(storage.getWatchHistory().single['url'], alias);
    expect(held.map((row) => row['url']), [canonical, alias]);
    expect(jsonEncode(history.get('legacy-manga-alias')), aliasHistoryWire);
    await storage.removeFromLibrary(canonical);
    expect(library.keys, [0]);
    expect(jsonEncode(library.get(0)), aliasWire);
    expect(resume.isEmpty, isTrue);

    final libraryWire = _boxWire(library);
    final historyWire = _boxWire(history);
    await library.close();
    await history.close();
    library = await Hive.openBox<dynamic>(StorageService.kLibraryBox);
    history = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    expect(_boxWire(library), libraryWire);
    expect(_boxWire(history), historyWire);
  });

  test('ASCII character and length boundaries preserve the original URI and persisted history key semantics', () async {
    await _temporaryHive();
    final library = await Hive.openBox<dynamic>(StorageService.kLibraryBox);
    final history = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    final resume = await Hive.openBox<dynamic>(StorageService.kContinueWatchingBox);
    final storage = StorageService()..debugBindLibraryBox(library);
    final samples = <String>[
      for (final code in 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_'.codeUnits)
        '$_prefix${String.fromCharCode(code)}',
      ' ${_canonical(2)} \t\n',
      _prefix.padRight(250, 'A'),
      _prefix.padRight(251, 'B'),
      _prefix,
      '',
      '  ',
      'https://ANIMEWITCHER.COM/watch/Upper',
      'HTTPS://animewitcher.com/watch/Upper',
      'https://www.animewitcher.com/watch/Id',
      'https://sample-user@animewitcher.com/watch/Id',
      'https://animewitcher.com:8443/watch/Id',
      'http://animewitcher.com/watch/Id',
      'ftp://animewitcher.com/watch/Id',
      'https://animewitcher.com.invalid/watch/Id',
      'https://animewitcher.com/WATCH/Id',
      '${_prefix}Id/?q=1',
      '${_prefix}Id#fragment',
      '${_prefix}Id/',
      '${_prefix}Id/episode',
      '${_prefix}Id%2Fmore',
      '${_prefix}Id%5Cmore',
      '${_prefix}%20Id%20',
      '${_prefix}a.b',
      '${_prefix}a~b',
      '${_prefix}a+b',
      '${_prefix}.',
      '${_prefix}../other',
      '$_prefix%',
      '${_prefix}%FF',
      '${_prefix}عربى',
      '${_prefix}a\u0000b',
      '${_prefix}a\\b',
      'not-a-uri',
    ];

    for (final raw in samples) {
      await library.clear();
      await library.put(0, _row(0, raw));
      await history.clear();
      storage.debugBindHistoryBoxes(history: history, continueWatching: resume);
      String? normalized;
      Object? referenceError;
      try {
        normalized = _previousCanonical(raw).url;
      } catch (error) {
        referenceError = error;
      }
      if (referenceError != null) {
        final expectedError = referenceError;
        final matcher = predicate<Object>((error) =>
            error.runtimeType == expectedError.runtimeType && error.toString() == expectedError.toString());
        expect(() => storage.getLibraryItems(), throwsA(matcher), reason: raw);
        await expectLater(storage.saveProgress(_item(raw), 10, 100, timestamp: 1), throwsA(matcher));
        expect(history.isEmpty, isTrue);
        continue;
      }
      final url = normalized!;
      expect(storage.getLibraryItems().map((item) => item.url),
          url.isEmpty ? <String>[] : [url], reason: raw);
      if (url.isEmpty) continue;
      await storage.saveProgress(_item(raw), 10, 100, timestamp: 1);
      final oldKey = url.length <= 250 ? url : md5.convert(utf8.encode(url)).toString();
      expect(history.keys, [oldKey], reason: raw);
      expect((history.get(oldKey) as Map<dynamic, dynamic>)['url'], url, reason: raw);
      expect(resume.isEmpty, isTrue);
    }
  });

  test('canonical and legacy alias mutations preserve the original winner, metadata and removal order', () async {
    await _temporaryHive();
    var library = await Hive.openBox<dynamic>(StorageService.kLibraryBox);
    var history = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    final resume = await Hive.openBox<dynamic>(StorageService.kContinueWatchingBox);
    final canonical = _canonical(1);
    final alias = _alias(1);
    final storage = StorageService()
      ..debugBindLibraryBox(library)
      ..debugBindHistoryBoxes(history: history, continueWatching: resume);
    await library.putAll({
      0: (_row(0, alias)
        ..['libraryCategory'] = 'completed'
        ..['isFavorite'] = true
        ..['animeWitcherSyncedUid'] = 'first-owner'
        ..['animeWitcherSyncedAt'] = 19),
      canonical: (_row(1, canonical)
        ..['libraryCategory'] = 'watching'
        ..['isFavorite'] = false),
    });
    await storage.addToLibrary(_item(canonical), updatedAt: 99);
    expect(library.keys, [canonical]);
    final saved = library.get(canonical) as Map<dynamic, dynamic>;
    expect(saved['url'], canonical);
    expect(saved['libraryCategory'], 'completed');
    expect(saved['isFavorite'], isTrue);
    expect(saved['animeWitcherSyncedUid'], 'first-owner');
    expect(saved['animeWitcherSyncedAt'], 19);
    await storage.markLibraryItemSynced(alias, accountUid: 'new-owner', syncedAt: 21);
    expect((library.get(canonical) as Map<dynamic, dynamic>)['animeWitcherSyncedUid'], 'new-owner');

    await history.putAll({
      'old-alias': {'url': alias, 'title': 'Older', 'timestamp': 1,
        'animeWitcherSyncedUid': 'other-owner'},
      'latest-alias': {'url': '$canonical?q=old', 'title': 'Latest', 'timestamp': 5,
        'animeWitcherSyncedUid': 'winning-owner', 'animeWitcherSyncedAt': 8},
    });
    await storage.saveProgress(_item(canonical), 20, 200, timestamp: 9);
    expect(history.keys, [canonical]);
    final updated = history.get(canonical) as Map<dynamic, dynamic>;
    expect(updated['url'], canonical);
    expect(updated['animeWitcherSyncedUid'], 'winning-owner');
    expect(updated['animeWitcherSyncedAt'], 8);
    expect(updated['position'], 20);
    expect(storage.getWatchHistory().single['url'], canonical);
    expect(resume.isEmpty, isTrue);

    final libraryWire = _boxWire(library);
    final historyWire = _boxWire(history);
    await library.close();
    await history.close();
    library = await Hive.openBox<dynamic>(StorageService.kLibraryBox);
    history = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    expect(_boxWire(library), libraryWire);
    expect(_boxWire(history), historyWire);
  });
}
