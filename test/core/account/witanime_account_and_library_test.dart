import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/witanime_account_models.dart';
import 'package:animewitcher/core/account/witanime_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/extensions/providers/witanime_transport.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/witanime_library_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../support/memory_storage_service.dart';

class _LibraryMemoryStorage extends MemoryStorageService {
  int libraryReads = 0;

  @override
  String? getString(String key) {
    if (key.startsWith('witanime_lib_v1:')) libraryReads++;
    return super.getString(key);
  }

  final Map<String, String> _categories = {};
  final Set<String> _favorites = {};
  String _selectedCategory = 'watching';

  @override
  String getSelectedLibraryCategory() => _selectedCategory;

  @override
  Future<void> setSelectedLibraryCategory(String category) async {
    _selectedCategory = category;
  }

  @override
  String? getLibraryItemCategory(String url) => _categories[url];

  @override
  Future<void> setLibraryItemCategory(String url, String? category) async {
    if (category == null) {
      _categories.remove(url);
    } else {
      _categories[url] = category;
    }
  }

  @override
  bool isLibraryItemFavorite(String url) => _favorites.contains(url);
}

class _OwnedRowsStorage extends StorageService {
  final reads = <String>[];
  final writes = <(String, String?)>[];

  @override
  String? getString(String key) {
    reads.add(key);
    return super.getString(key);
  }

  @override
  Future<void> setString(String key, String? value) async {
    await super.setString(key, value);
    writes.add((key, value));
  }
}

class _TrackingItemMap extends MapBase<String, dynamic> {
  _TrackingItemMap(this.valuesMap);

  final Map<String, dynamic> valuesMap;
  int keyTraversals = 0;
  bool rejectTraversal = false;
  final failure = StateError('fixture item map traversal failed');

  @override
  Iterable<String> get keys {
    keyTraversals++;
    if (rejectTraversal) throw failure;
    return valuesMap.keys;
  }

  @override
  dynamic operator [](Object? key) => valuesMap[key];

  @override
  void operator []=(String key, dynamic value) => valuesMap[key] = value;

  @override
  void clear() => valuesMap.clear();

  @override
  dynamic remove(Object? key) => valuesMap.remove(key);
}

class _MemoryTokenStorage extends SecureTokenStorage {
  _MemoryTokenStorage(super.legacy, {this.failWrite = false});

  final Map<String, String> values = <String, String>{};
  bool failWrite;

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    if (failWrite) throw StateError('Keychain unavailable');
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _FakeAccountBackend implements WitanimeAccountBackend {
  final Map<String, WitanimeProfile> profilesByCookie = {};

  @override
  Future<WitanimeProfile?> fetchProfile(String sessionCookie) async =>
      profilesByCookie[sessionCookie];

  @override
  Future<void> signOut(String sessionCookie) async {}

  @override
  Future<void> updatePassword({
    required String sessionCookie,
    required String currentPassword,
    required String newPassword,
    required String confirmPassword,
  }) async {}

  @override
  Future<WitanimeProfile> updateProfile({
    required String sessionCookie,
    required String displayName,
    String? email,
    String? avatarUrl,
  }) async {
    final existing = profilesByCookie[sessionCookie]!;
    final updated = existing.copyWith(
      displayName: displayName,
      email: email ?? existing.email,
      avatarUrl: avatarUrl ?? existing.avatarUrl,
    );
    profilesByCookie[sessionCookie] = updated;
    return updated;
  }
}

class _FakeLibraryBackend implements WitanimeLibraryBackend {
  final Map<String, ({LibraryCategory? category, bool favorite})> remote = {};
  final List<WitanimeStoredLibraryEntry> remoteLists = [];
  bool offline = false;
  int? permanentErrorCode;
  Future<LibraryMembership?> Function()? overrideRead;
  Future<List<WitanimeStoredLibraryEntry>> Function()? overrideLists;

  @override
  Future<LibraryMembership?> fetchMembership({
    required String sessionCookie,
    required String workUrl,
  }) async {
    if (overrideRead != null) return overrideRead!();
    return remote[workUrl];
  }

  @override
  Future<List<WitanimeStoredLibraryEntry>> fetchLists({
    required String sessionCookie,
  }) async {
    if (offline) throw const WitanimeTransientSyncException('offline');
    if (overrideLists != null) return overrideLists!();
    return List<WitanimeStoredLibraryEntry>.from(remoteLists);
  }

  @override
  Future<void> setCategory({
    required String sessionCookie,
    required String workUrl,
    required LibraryCategory? category,
  }) async {
    if (permanentErrorCode != null) {
      throw WitanimePermanentRejectionException(
        'رفض خادم Witanime حفظ التعديل (HTTP $permanentErrorCode).',
        statusCode: permanentErrorCode,
      );
    }
    if (offline) throw const WitanimeTransientSyncException('offline');
    final existing = remote[workUrl];
    remote[workUrl] = (category: category, favorite: existing?.favorite ?? false);
  }

  @override
  Future<void> setFavorite({
    required String sessionCookie,
    required String workUrl,
    required bool favorite,
  }) async {
    if (permanentErrorCode != null) {
      throw WitanimePermanentRejectionException(
        'رفض خادم Witanime حفظ المفضلة (HTTP $permanentErrorCode).',
        statusCode: permanentErrorCode,
      );
    }
    if (offline) throw const WitanimeTransientSyncException('offline');
    final existing = remote[workUrl];
    remote[workUrl] = (category: existing?.category, favorite: favorite);
  }
}

class _OwnedRowsBackend extends _FakeLibraryBackend {
  final categoryRequests = <(String, String, LibraryCategory?)>[];

  @override
  Future<void> setCategory({
    required String sessionCookie,
    required String workUrl,
    required LibraryCategory? category,
  }) {
    categoryRequests.add((sessionCookie, workUrl, category));
    return super.setCategory(
      sessionCookie: sessionCookie,
      workUrl: workUrl,
      category: category,
    );
  }
}

void main() {
  test('Witanime read summary reuses validated scalars within one live session', () async {
    final storage = _LibraryMemoryStorage();
    final accountBackend = _FakeAccountBackend()
      ..profilesByCookie['cookie-a'] = const WitanimeProfile(accountId: 'acc-a', displayName: 'A')
      ..profilesByCookie['cookie-b'] = const WitanimeProfile(accountId: 'acc-b', displayName: 'B');
    final account = WitanimeAccountService(
      tokenStorage: _MemoryTokenStorage(storage), backend: accountBackend,
    );
    final backend = _FakeLibraryBackend();
    var decodes = 0;
    final library = WitanimeLibraryService(storage: storage, accountService: account,
      backend: backend,
      entriesDecoder: JsonDecoder((key, value) {
        if (key == null) decodes++;
        return value;
      }),
    );
    addTearDown(account.dispose);
    addTearDown(library.dispose);
    String storageKey(String owner) => 'witanime_lib_v1:${base64Url.encode(utf8.encode(owner))}';
    MultimediaItem item(int i) => MultimediaItem(title: 'Fixture $i',
      url: 'https://witanime.site/anime/fixture-$i', posterUrl: '', provider: WitanimeProvider.id);
    const categories = [LibraryCategory.watching, LibraryCategory.planToWatch, LibraryCategory.completed];
    final rows = <String, Object?>{
      for (var i = 0; i < 240; i++) item(i).url: WitanimeStoredLibraryEntry(
        item: item(i), category: categories[i % 3], confirmedCategory: categories[i % 3],
        favorite: i % 4 == 0, confirmedFavorite: i % 4 == 0, updatedAtMillis: i,
      ).toJson(),
      'ignored': const {'item': 7},
    };
    final aKey = storageKey('acc-a');
    final bKey = storageKey('acc-b');
    final url = item(0).url;
    await storage.setString(aKey, jsonEncode(rows));
    await storage.setString(bKey, jsonEncode({
      url: WitanimeStoredLibraryEntry(item: item(0), category: LibraryCategory.planToWatch, favorite: true).toJson(),
    }));
    await account.completeBrowserAuth(sessionCookie: 'cookie-a');
    storage.libraryReads = 0;
    const initial = {LibraryCategory.favorite: 60, LibraryCategory.watching: 80,
      LibraryCategory.planToWatch: 80, LibraryCategory.completed: 80};
    final oldCounts = library.badgeCounts();
    expect(oldCounts, initial);
    for (var i = 0; i < 20; i++) {
      expect(library.badgeCounts(), initial);
      expect(library.cachedMembership(url), (category: LibraryCategory.watching, favorite: true));
    }
    expect(storage.libraryReads, 41, reason: 'Every call checks the live stored JSON');
    expect(decodes, 1, reason: '41 unchanged reads require one validated decode');
    oldCounts[LibraryCategory.watching] = -1;
    expect(library.badgeCounts(), initial);
    expect(decodes, 1);

    // Fresh direct raw edits, including exact membership and confirmed fields.
    final changed = Map<String, Object?>.of(rows);
    changed[url] = (Map<String, Object?>.of(changed[url] as Map<String, Object?>)
      ..['category'] = LibraryCategory.completed.storageKey
      ..['confirmedCategory'] = LibraryCategory.completed.storageKey
      ..['favorite'] = false
      ..['confirmedFavorite'] = false);
    final changedRaw = jsonEncode(changed);
    await storage.setString(aKey, changedRaw);
    const changedCounts = {LibraryCategory.favorite: 59, LibraryCategory.watching: 79,
      LibraryCategory.planToWatch: 80, LibraryCategory.completed: 81};
    expect(library.badgeCounts(), changedCounts);
    expect(library.cachedMembership(url), (category: LibraryCategory.completed, favorite: false));
    expect(decodes, 2);
    final corrupt = Map<String, Object?>.of(changed)..['bad-row'] = {
      'item': item(999).toJson(), 'updatedAtMillis': 'bad number', 'category': 'watching',
    };
    await storage.setString(aKey, jsonEncode(corrupt));
    expect(library.badgeCounts(), {for (final category in LibraryCategory.witanimeValues) category: 0});
    expect(library.cachedMembership(url), isNull);
    expect(decodes, 3, reason: 'A thrown legacy row still invalidates the entire decode');
    await storage.setString(aKey, changedRaw);
    expect(library.badgeCounts(), changedCounts);
    expect(decodes, 4);

    // Same URL belongs to a different account, then a fully signed-out read.
    await account.completeBrowserAuth(sessionCookie: 'cookie-b');
    expect(library.cachedMembership(url), (category: LibraryCategory.planToWatch, favorite: true));
    expect(library.badgeCounts()[LibraryCategory.planToWatch], 1);
    expect(library.badgeCounts()[LibraryCategory.completed], 0);
    expect(decodes, 5);
    await account.signOut(notifyRemote: false);
    expect(library.badgeCounts(), isEmpty);
    expect(library.cachedMembership(url), isNull);
    expect(decodes, 5);
    await account.completeBrowserAuth(sessionCookie: 'cookie-a');
    expect(library.badgeCounts(), changedCounts);
    expect(library.cachedMembership(url), (category: LibraryCategory.completed, favorite: false));
    expect(decodes, 6, reason: 'New A session must validate its own current raw data');

    // Write/rollback still use the ordinary fresh mutable decoded entries.
    backend.permanentErrorCode = 422;
    final observed = <LibraryCategory?>[];
    await expectLater(library.setCategory(item(0), LibraryCategory.watching,
      onLocalChanged: () => observed.add(library.cachedMembership(url)?.category),
    ), throwsA(isA<WitanimePermanentRejectionException>()));
    expect(observed, [LibraryCategory.watching, LibraryCategory.completed]);
    expect(library.cachedMembership(url), (category: LibraryCategory.completed, favorite: false));
    expect(library.badgeCounts(), changedCounts);

    // Large row count and raw document limits preserve the unretained path.
    await storage.setString(aKey, jsonEncode({
      for (var i = 0; i < 1025; i++) item(i).url: WitanimeStoredLibraryEntry(
        item: item(i), category: LibraryCategory.watching,
      ).toJson(),
    }));
    var before = decodes;
    expect(library.badgeCounts()[LibraryCategory.watching], 1025);
    expect(library.cachedMembership(item(1024).url), (category: LibraryCategory.watching, favorite: false));
    expect(decodes, before + 2);
    await storage.setString(aKey, jsonEncode({
      url: WitanimeStoredLibraryEntry(item: item(0), category: LibraryCategory.watching).toJson(),
      'ignored-padding': 'x'.padRight(1024 * 1024 + 1, 'x'),
    }));
    before = decodes;
    expect(library.badgeCounts()[LibraryCategory.watching], 1);
    expect(library.cachedMembership(url), (category: LibraryCategory.watching, favorite: false));
    expect(decodes, before + 2);
  });


  test('reopened Witanime shelves and local writes retain exact owned row wire', () async {
    final root = await Directory.systemTemp.createTemp('aw-witanime-owned-rows-');
    Hive.init(root.path);
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    String scope(String owner) => base64Url.encode(utf8.encode(owner));
    final aKey = 'witanime_lib_v1:${scope('acc-a')}';
    final bKey = 'witanime_lib_v1:${scope('acc-b')}';
    final pendingKey = 'witanime_pending_v1:${scope('acc-a')}';
    String url(int i) => 'https://witanime.site/anime/owned-fixture-$i';
    MultimediaItem item(int i, {String prefix = 'Fixture'}) => MultimediaItem(
      title: '$prefix $i',
      url: url(i),
      posterUrl: 'https://example.invalid/poster/$i',
      contentType: MultimediaContentType.anime,
      provider: WitanimeProvider.id,
      status: ShowStatus.completed,
      score: 7.25,
      tags: ['sample', 'action'],
      headers: {'fixture': 'source'},
      syncData: {'fixture-id': '$i'},
      episodes: [Episode(name: 'Episode 1', url: 'ep://$i', episode: 1,
        headers: {'fixture-episode': 'source'})],
      related: [MultimediaItem(title: 'Related $i', url: '${url(i)}-related',
        posterUrl: '', headers: {'fixture-related': 'source'})],
    );
    const rows = 600;
    const sweeps = 3;
    const categories = LibraryCategory.witanimeValues;
    final seeded = <String, Object?>{
      for (var i = 0; i < rows; i++)
        url(i): WitanimeStoredLibraryEntry(
          item: item(i),
          category: LibraryCategory.witanimePrimaryValues[i % 3],
          confirmedCategory: LibraryCategory.witanimePrimaryValues[i % 3],
          favorite: i % 4 == 0,
          confirmedFavorite: i % 4 == 0,
          updatedAtMillis: i,
        ).toJson(),
      'ignored-non-item': const {'item': 7},
      'ignored-non-map': 'old scalar',
    };
    final original = jsonEncode(seeded);
    final other = jsonEncode({url(0): WitanimeStoredLibraryEntry(
      item: item(0, prefix: 'Other'), category: LibraryCategory.watching,
    ).toJson()});
    const boxName = 'witanime_owned_rows_fixture';
    var box = await Hive.openBox<dynamic>(boxName);
    await box.putAll({aKey: original, bKey: other, pendingKey: '[]'});
    await box.close();
    box = await Hive.openBox<dynamic>(boxName);
    final storage = _OwnedRowsStorage()..debugBindSettingsBox(box);
    final accountBackend = _FakeAccountBackend()
      ..profilesByCookie['cookie-a'] = const WitanimeProfile(accountId: 'acc-a', displayName: 'A')
      ..profilesByCookie['cookie-b'] = const WitanimeProfile(accountId: 'acc-b', displayName: 'B');
    final account = WitanimeAccountService(
      tokenStorage: _MemoryTokenStorage(storage), backend: accountBackend,
    );
    final backend = _OwnedRowsBackend();
    final now = DateTime.utc(2030, 1, 1).millisecondsSinceEpoch;
    final library = WitanimeLibraryService(storage: storage, accountService: account,
      backend: backend, now: () => DateTime.fromMillisecondsSinceEpoch(now));
    addTearDown(account.dispose);
    addTearDown(library.dispose);
    await account.completeBrowserAuth(sessionCookie: 'cookie-a');
    storage.reads.clear();
    storage.writes.clear();
    var notifications = 0;
    library.addListener(() => notifications++);

    // The public parser retains the original defensive copy and is also
    // an independent reference for skip behavior, normalization and order.
    final expected = <String, WitanimeStoredLibraryEntry>{};
    var fieldsPerPass = 0;
    for (final entry in (jsonDecode(original) as Map<String, dynamic>).entries) {
      final parsed = WitanimeStoredLibraryEntry.fromJson(entry.value);
      if (parsed == null) continue;
      expected[entry.key] = parsed;
      final raw = entry.value as Map<String, dynamic>;
      fieldsPerPass += (raw['item'] as Map<String, dynamic>).length;
    }
    expect(expected.length, rows);
    expect(fieldsPerPass, greaterThan(rows * 20));
    String wireExpected() => jsonEncode({for (final entry in expected.entries)
      entry.key: entry.value.toJson(),});
    String shelfWire(LibraryCategory category) {
      final matching = expected.values.where((entry) => category == LibraryCategory.favorite
          ? entry.favorite : entry.category == category).toList()
        ..sort((a, b) => b.updatedAtMillis.compareTo(a.updatedAtMillis));
      return jsonEncode([for (final entry in matching) entry.item.toJson()]);
    }
    final expectedShelves = {for (final category in categories) category: shelfWire(category)};
    final shelfWires = <String>[];

    // WITANIME_OWNED_ROWS_READ_TRACE_BEGIN
    for (var round = 0; round < sweeps; round++) {
      for (final category in categories) {
        final actual = library.itemsForCategory(category);
        final wire = jsonEncode([for (final card in actual) card.toJson()]);
        expect(wire, expectedShelves[category]);
        shelfWires.add(wire);
      }
    }
    // WITANIME_OWNED_ROWS_READ_TRACE_END

    expect(storage.reads, List<String>.filled(sweeps * categories.length, aKey));
    expect(storage.writes, isEmpty);
    expect(box.get(aKey), original);
    expect(box.get(bKey), other);
    expect(notifications, 0);

    storage.reads.clear();
    storage.writes.clear();
    final key = url(0);
    final target = expected[key]!.item;
    final expectedWrites = <(String, String?)>[];
    final callbacks = <String>[];
    final expectedCallbacks = <String>[];
    void recordCallback() => callbacks.add(box.get(aKey) as String);
    void expectLocalWrite({bool callback = false}) {
      final next = wireExpected();
      expectedWrites.add((aKey, next));
      if (callback) expectedCallbacks.add(next);
    }

    expected[key] = expected[key]!.copyWith(category: LibraryCategory.completed,
      updatedAtMillis: now);
    expectLocalWrite(callback: true);
    expected[key] = expected[key]!.copyWith(confirmedCategory: LibraryCategory.completed);
    expectLocalWrite();
    expectedWrites.add((pendingKey, '[]'));
    final successWire = wireExpected();
    expected[key] = expected[key]!.copyWith(category: LibraryCategory.planToWatch,
      updatedAtMillis: now);
    expectLocalWrite(callback: true);
    expected[key] = expected[key]!.copyWith(category: LibraryCategory.completed,
      confirmedCategory: LibraryCategory.completed);
    expectLocalWrite(callback: true);
    expectedWrites.add((pendingKey, '[]'));
    final rollbackWire = wireExpected();
    expect(rollbackWire, successWire);

    // WITANIME_OWNED_ROWS_MUTATION_TRACE_BEGIN
    await library.setCategory(target, LibraryCategory.completed, onLocalChanged: recordCallback);
    expect(box.get(aKey), successWire);
    backend.permanentErrorCode = 422;
    await expectLater(library.setCategory(target, LibraryCategory.planToWatch,
      onLocalChanged: recordCallback), throwsA(isA<WitanimePermanentRejectionException>()));
    // WITANIME_OWNED_ROWS_MUTATION_TRACE_END

    expect(storage.reads, [aKey, aKey, pendingKey, aKey, aKey, pendingKey]);
    expect(storage.writes, expectedWrites);
    expect(callbacks, expectedCallbacks);
    expect(notifications, 4);
    expect(backend.categoryRequests, [
      ('cookie-a', key, LibraryCategory.completed),
      ('cookie-a', key, LibraryCategory.planToWatch),
    ]);
    expect(box.get(aKey), rollbackWire);
    expect(box.get(bKey), other);
    expect(box.get(pendingKey), '[]');
    final writesWire = jsonEncode([for (final write in storage.writes) [write.$1, write.$2]]);
    await box.close();
    box = await Hive.openBox<dynamic>(boxName);
    storage.debugBindSettingsBox(box);
    expect(box.get(aKey), rollbackWire);
    expect(box.get(bKey), other);
    expect(box.get(pendingKey), '[]');
    String digest(String value) => sha256.convert(utf8.encode(value)).toString();
    debugPrint('WITANIME_OWNED_ROWS_WIRE rows=$rows reads=${sweeps * categories.length} '
        'mutationReads=4 writes=${expectedWrites.length} fieldsPerPass=$fieldsPerPass '
        'shelvesSha=${digest(jsonEncode(shelfWires))} writesSha=${digest(writesWire)} '
        'reopenedSha=${digest(rollbackWire)} otherSha=${digest(other)}');

    // Held models from fresh JSON reads never alias another returned model,
    // even inside nested mutable fields, or modify the persisted document.
    final held = library.itemsForCategory(LibraryCategory.completed).singleWhere((card) => card.url == key);
    held.headers!['fixture'] = 'caller edit';
    held.tags!.clear();
    held.syncData!['fixture-id'] = 'caller edit';
    held.episodes!.single.headers!['fixture-episode'] = 'caller edit';
    held.related!.single.headers!['fixture-related'] = 'caller edit';
    final fresh = library.itemsForCategory(LibraryCategory.completed).singleWhere((card) => card.url == key);
    expect(fresh.headers, {'fixture': 'source'});
    expect(fresh.tags, ['sample', 'action']);
    expect(fresh.syncData, {'fixture-id': '0'});
    expect(fresh.episodes!.single.headers, {'fixture-episode': 'source'});
    expect(fresh.related!.single.headers, {'fixture-related': 'source'});
    expect(box.get(aKey), rollbackWire);

    final direct = jsonDecode(rollbackWire) as Map<String, dynamic>;
    final directItem = (direct[key] as Map<String, dynamic>)['item'] as Map<String, dynamic>;
    directItem['title'] = 'Direct edit';
    final directWire = jsonEncode(direct);
    await box.put(aKey, directWire);
    expect(library.itemsForCategory(LibraryCategory.completed).singleWhere((card) => card.url == key).title,
      'Direct edit');
    expect(held.title, 'Fixture 0');

    await account.completeBrowserAuth(sessionCookie: 'cookie-b');
    expect(library.itemsForCategory(LibraryCategory.watching).single.title, 'Other 0');
    expect(library.itemsForCategory(LibraryCategory.completed), isEmpty);
    await account.signOut(notifyRemote: false);
    storage.reads.clear();
    expect(library.itemsForCategory(LibraryCategory.watching), isEmpty);
    expect(storage.reads, isEmpty);
    await account.completeBrowserAuth(sessionCookie: 'cookie-a');
    expect(library.itemsForCategory(LibraryCategory.completed).singleWhere((card) => card.url == key).title,
      'Direct edit');
    expect(box.get(aKey), directWire);
    expect(box.get(bKey), other);
  });

  test('Witanime public and injected maps retain defensive copies and malformed-row behavior', () async {
    final root = await Directory.systemTemp.createTemp('aw-witanime-owned-errors-');
    Hive.init(root.path);
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    final box = await Hive.openBox<dynamic>('witanime_owned_errors_fixture');
    final storage = _OwnedRowsStorage()..debugBindSettingsBox(box);
    final accountBackend = _FakeAccountBackend()
      ..profilesByCookie['cookie-a'] = const WitanimeProfile(accountId: 'acc-a', displayName: 'A');
    final account = WitanimeAccountService(tokenStorage: _MemoryTokenStorage(storage), backend: accountBackend);
    final backend = _FakeLibraryBackend();
    final library = WitanimeLibraryService(storage: storage, accountService: account, backend: backend);
    addTearDown(account.dispose);
    addTearDown(library.dispose);
    await account.completeBrowserAuth(sessionCookie: 'cookie-a');
    final key = 'witanime_lib_v1:${base64Url.encode(utf8.encode('acc-a'))}';
    const url = 'https://witanime.site/anime/owned-error';
    final itemRaw = <String, dynamic>{'title': 'One', 'url': url, 'posterUrl': '',
      'headers': <String, String>{'fixture': 'source'}};
    final valid = <String, dynamic>{'item': itemRaw, 'category': 'watching',
      'updatedAtMillis': 1.5};
    final standard = jsonEncode({url: valid, 'ignored': {'item': 7},
      'blank-url': {'item': {'title': 'Blank', 'url': ' ', 'posterUrl': ''}}});
    await box.put(key, standard);
    expect(library.itemsForCategory(LibraryCategory.watching).single.title, 'One');
    expect(WitanimeStoredLibraryEntry.fromJson(valid)!.updatedAtMillis, 1);

    for (final invalid in <Map<String, dynamic>>[
      {'item': itemRaw, 'updatedAtMillis': 'not numeric'},
      {'item': {...itemRaw, 'title': 123}},
      {'item': {...itemRaw, 'headers': {'fixture': 123}}},
    ]) {
      final bad = jsonEncode({url: valid, 'bad': invalid});
      await box.put(key, bad);
      expect(library.itemsForCategory(LibraryCategory.watching), isEmpty,
        reason: 'A throwing row still invalidates the entire decode.');
      expect(box.get(key), bad);
      expect(() => WitanimeStoredLibraryEntry.fromJson(invalid), throwsA(isA<TypeError>()));
    }
    await box.put(key, '{malformed-json');
    expect(library.itemsForCategory(LibraryCategory.watching), isEmpty);
    await box.put(key, standard);
    expect(library.itemsForCategory(LibraryCategory.watching).single.title, 'One');

    final publicMap = _TrackingItemMap(Map<String, dynamic>.of(itemRaw));
    final publicEntry = WitanimeStoredLibraryEntry.fromJson({...valid, 'item': publicMap})!;
    expect(publicMap.keyTraversals, greaterThan(0));
    (itemRaw['headers'] as Map<String, String>)['fixture'] = 'source edit';
    expect(publicEntry.item.headers, {'fixture': 'source'});
    publicMap.rejectTraversal = true;
    expect(() => WitanimeStoredLibraryEntry.fromJson({...valid, 'item': publicMap}),
      throwsA(same(publicMap.failure)));
    expect(() => WitanimeStoredLibraryEntry.fromJson({'item': {1: 'invalid', ...itemRaw}}),
      throwsA(isA<TypeError>()));

    var rejectTraversal = false;
    final injectedMaps = <_TrackingItemMap>[];
    final injected = WitanimeLibraryService(storage: storage, accountService: account,
      backend: backend, entriesDecoder: JsonDecoder((key, value) {
        if (key == 'item' && value is Map<String, dynamic>) {
          final map = _TrackingItemMap(value)..rejectTraversal = rejectTraversal;
          injectedMaps.add(map);
          return map;
        }
        return value;
      }));
    addTearDown(injected.dispose);
    final injectedCard = injected.itemsForCategory(LibraryCategory.watching).single;
    expect(injectedCard.title, 'One');
    expect(injectedMaps.first.keyTraversals, greaterThan(0));
    (injectedMaps.first.valuesMap['headers'] as Map<String, dynamic>)['fixture'] = 'reviver edit';
    expect(injectedCard.headers, {'fixture': 'source'});
    rejectTraversal = true;
    expect(injected.itemsForCategory(LibraryCategory.watching), isEmpty);
    expect(injectedMaps.lastWhere((map) => map.valuesMap['url'] == url).keyTraversals, greaterThan(0));
    rejectTraversal = false;
    expect(injected.itemsForCategory(LibraryCategory.watching).single.headers, {'fixture': 'source'});
    expect(box.get(key), standard);
    expect(storage.writes, isEmpty);
  });

  test('Witanime refresh merges a large reopened pending journal with exact '
      'membership, order and persisted results', () async {
    final root = await Directory.systemTemp.createTemp('aw-witanime-pending-refresh-');
    Hive.init(root.path);
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    String scope(String owner) => base64Url.encode(utf8.encode(owner));
    final aKey = 'witanime_lib_v1:${scope('acc-a')}';
    final pendingKey = 'witanime_pending_v1:${scope('acc-a')}';
    final bKey = 'witanime_lib_v1:${scope('acc-b')}';
    String url(int i) => 'https://witanime.site/anime/fixture-$i';
    MultimediaItem item(int i, {String prefix = 'Local'}) => MultimediaItem(
      title: '$prefix $i',
      url: url(i),
      posterUrl: 'https://example.invalid/poster/$i',
      provider: WitanimeProvider.id,
      headers: {'fixture': 'unchanged'},
      tags: ['sample'],
    );
    WitanimeStoredLibraryEntry local(int i) => WitanimeStoredLibraryEntry(
      item: item(i),
      category: i == 0
          ? null
          : i.isEven ? LibraryCategory.watching : LibraryCategory.completed,
      confirmedCategory: LibraryCategory.planToWatch,
      favorite: i % 3 == 0,
      confirmedFavorite: false,
      updatedAtMillis: 1000 + i,
    );
    WitanimeStoredLibraryEntry remote(int i, {String prefix = 'Remote'}) =>
        WitanimeStoredLibraryEntry(
          item: item(i, prefix: prefix),
          category: i.isEven ? LibraryCategory.completed : LibraryCategory.planToWatch,
          confirmedCategory: i.isEven ? LibraryCategory.completed : LibraryCategory.planToWatch,
          favorite: i % 5 == 0,
          confirmedFavorite: i % 5 == 0,
          updatedAtMillis: 9000 + i,
        );
    Map<String, Object?> pending(int i, String field) => WitanimePendingMutation(
      workUrl: url(i),
      item: item(i),
      field: field,
      category: field == 'category' && i != 0 ? LibraryCategory.watching : null,
      favorite: field == 'favorite' ? i.isEven : null,
      updatedAtMillis: 2000 + i,
    ).toJson();
    final localRaw = jsonEncode({
      for (var i = 0; i < 600; i++) url(i): local(i).toJson(),
    });
    final pendingRaw = jsonEncode([
      for (var i = 0; i < 60; i++) pending(i, 'category'),
      for (var i = 450; i < 480; i++) pending(i, 'category'),
      for (var i = 60; i < 120; i++) pending(i, 'favorite'),
      for (var i = 480; i < 510; i++) pending(i, 'favorite'),
      for (var i = 0; i < 10; i++) pending(i, 'favorite'),
      for (var i = 450; i < 460; i++) pending(i, 'favorite'),
      for (var i = 510; i < 519; i++) pending(i, 'unknown'),
      // Noncanonical stored URL must NOT become a pending match. Only the
      // parser's existing whitespace trim is applied, not canonicalization.
      pending(519, 'category')..['workUrl'] = '${url(519)}/',
      pending(0, 'category')..['workUrl'] = ' ${url(0)} ',
      pending(450, 'category'),
      pending(60, 'favorite'),
      pending(480, 'favorite'),
      const {'item': 7}, // ignored by the existing journal parser
    ]);
    final otherRaw = jsonEncode({url(0): remote(0, prefix: 'Other').toJson()});
    const boxName = 'witanime_pending_refresh_fixture';
    final seed = await Hive.openBox<dynamic>(boxName);
    await seed.putAll({aKey: localRaw, pendingKey: pendingRaw, bKey: otherRaw});
    await seed.close();
    final reopened = await Hive.openBox<dynamic>(boxName);
    final storage = StorageService()..debugBindSettingsBox(reopened);
    final accountBackend = _FakeAccountBackend()
      ..profilesByCookie['cookie-a'] = const WitanimeProfile(accountId: 'acc-a', displayName: 'A')
      ..profilesByCookie['cookie-b'] = const WitanimeProfile(accountId: 'acc-b', displayName: 'B');
    final account = WitanimeAccountService(
      tokenStorage: _MemoryTokenStorage(storage), backend: accountBackend,
    );
    final backend = _FakeLibraryBackend()
      ..remoteLists.addAll([
        for (var i = 0; i < 450; i++) remote(i),
        for (var i = 600; i < 750; i++) remote(i),
        remote(42, prefix: 'Last duplicate'),
      ]);
    final now = DateTime.utc(2030, 1, 1);
    final library = WitanimeLibraryService(
      storage: storage, accountService: account, backend: backend, now: () => now,
    );
    addTearDown(account.dispose);
    addTearDown(library.dispose);
    await account.completeBrowserAuth(sessionCookie: 'cookie-a');

    // Reference the previous per-row membership scan, including order,
    // duplicate/unknown journal fields, and local-only pending entries.
    final pendingRows = (jsonDecode(pendingRaw) as List)
        .map(WitanimePendingMutation.fromJson).whereType<WitanimePendingMutation>().toList();
    expect(pendingRows, hasLength(214));
    final expected = <String, WitanimeStoredLibraryEntry>{
      for (final entry in (jsonDecode(localRaw) as Map<String, dynamic>).entries)
        entry.key: WitanimeStoredLibraryEntry.fromJson(entry.value)!,
    };
    final fetched = <String, WitanimeStoredLibraryEntry>{
      for (final entry in backend.remoteLists)
        WitanimeLibraryService.canonicalWorkUrl(entry.item.url): entry,
    };
    expect(fetched, hasLength(600));
    var referenceChecks = 0;
    bool hasPending(String key, String field) => pendingRows.any((mutation) {
      referenceChecks++;
      return mutation.workUrl == key && mutation.field == field;
    });
    for (final entry in fetched.entries) {
      final old = expected[entry.key];
      final hasCat = hasPending(entry.key, 'category');
      final hasFav = hasPending(entry.key, 'favorite');
      expected[entry.key] = entry.value.copyWith(
        category: hasCat ? old?.category : entry.value.category,
        clearCategory: hasCat ? old?.category == null : entry.value.category == null,
        favorite: hasFav ? (old?.favorite ?? false) : entry.value.favorite,
        updatedAtMillis: old?.updatedAtMillis ?? now.millisecondsSinceEpoch,
      );
    }
    for (final key in expected.keys.toList()) {
      if (fetched.containsKey(key)) continue;
      final hasCat = hasPending(key, 'category');
      final hasFav = hasPending(key, 'favorite');
      if (!hasCat && !hasFav) {
        expected.remove(key);
      } else {
        final old = expected[key]!;
        expected[key] = old.copyWith(
          clearCategory: !hasCat,
          clearConfirmedCategory: true,
          favorite: hasFav ? old.favorite : false,
          confirmedFavorite: false,
        );
      }
    }
    expect(referenceChecks, 298300);
    expect(expected, hasLength(660));
    final expectedRaw = jsonEncode({
      for (final entry in expected.entries) entry.key: entry.value.toJson(),
    });
    await library.refreshListsFromServer();
    expect(storage.getString(aKey), expectedRaw);
    expect(storage.getString(pendingKey), pendingRaw);
    expect(storage.getString(bKey), otherRaw);
    expect(library.cachedMembership(url(0))?.category, isNull);
    expect(library.cachedMembership(url(519)), isNull);
    expect(library.cachedMembership(url(510)), isNull);
    expect(library.itemsForCategory(LibraryCategory.watching)
        .singleWhere((card) => card.url == url(42)).title, 'Last duplicate 42');
    final held = library.itemsForCategory(LibraryCategory.watching)
        .singleWhere((card) => card.url == url(450));
    held.headers!['fixture'] = 'caller edit';
    held.tags!.clear();
    final fresh = library.itemsForCategory(LibraryCategory.watching)
        .singleWhere((card) => card.url == url(450));
    expect(fresh.headers!['fixture'], 'unchanged');
    expect(fresh.tags, ['sample']);
    expect(storage.getString(aKey), expectedRaw);
    await account.completeBrowserAuth(sessionCookie: 'cookie-b');
    expect(library.itemsForCategory(LibraryCategory.completed).single.title, 'Other 0');
    expect(library.syncSnapshot().hasPending, isFalse);
    await reopened.close();
    final persisted = await Hive.openBox<dynamic>(boxName);
    expect(persisted.get(aKey), expectedRaw);
    expect(persisted.get(pendingKey), pendingRaw);
    expect(persisted.get(bKey), otherRaw);
    final wireSha = sha256.convert(utf8.encode(jsonEncode([
      persisted.get(aKey), persisted.get(pendingKey), persisted.get(bKey),
    ])));
    debugPrint('WITANIME_REFRESH_PENDING_WIRE local=600 fetched=600 pending=214 '
        'merged=660 referenceChecks=$referenceChecks wireSha=$wireSha');
  });

  test('Witanime refresh does not overwrite newer edits or another account', () async {
    final storage = _LibraryMemoryStorage();
    final accountBackend = _FakeAccountBackend()
      ..profilesByCookie['cookie-a'] = const WitanimeProfile(accountId: 'acc-a', displayName: 'A')
      ..profilesByCookie['cookie-b'] = const WitanimeProfile(accountId: 'acc-b', displayName: 'B');
    final account = WitanimeAccountService(
      tokenStorage: _MemoryTokenStorage(storage), backend: accountBackend,
    );
    final backend = _FakeLibraryBackend();
    final library = WitanimeLibraryService(
      storage: storage, accountService: account, backend: backend,
      now: () => DateTime.utc(2030, 1, 1),
    );
    addTearDown(account.dispose);
    addTearDown(library.dispose);
    final item = MultimediaItem(
      title: 'Fixture', url: 'https://witanime.site/anime/fixture',
      posterUrl: '', provider: WitanimeProvider.id,
    );
    final old = WitanimeStoredLibraryEntry(
      item: item, category: LibraryCategory.watching,
      confirmedCategory: LibraryCategory.watching,
    );
    String key(String owner) => 'witanime_lib_v1:${base64Url.encode(utf8.encode(owner))}';
    final original = jsonEncode({item.url: old.toJson()});
    await storage.setString(key('acc-a'), original);
    await storage.setString(key('acc-b'), original);
    await account.completeBrowserAuth(sessionCookie: 'cookie-a');
    var gate = Completer<List<WitanimeStoredLibraryEntry>>();
    backend.overrideLists = () => gate.future;
    final first = library.refreshListsFromServer();
    await library.setCategory(item, LibraryCategory.completed);
    final editedRaw = storage.getString(key('acc-a'));
    gate.complete([old]);
    await first;
    expect(storage.getString(key('acc-a')), editedRaw);
    expect(library.cachedMembership(item.url)?.category, LibraryCategory.completed);

    gate = Completer<List<WitanimeStoredLibraryEntry>>();
    final stale = library.refreshListsFromServer();
    await account.completeBrowserAuth(sessionCookie: 'cookie-b');
    gate.complete([old.copyWith(category: LibraryCategory.planToWatch)]);
    await stale;
    expect(storage.getString(key('acc-a')), editedRaw);
    expect(storage.getString(key('acc-b')), original);
    expect(library.cachedMembership(item.url)?.category, LibraryCategory.watching);
  });

  test('Witanime profile HTML parser extracts counters and falls back to memory when storage fails', () async {
    const profileHtml = '''
    <main data-user-id="u-42">
      <h1 data-profile-name>أحمد</h1>
      <span data-profile-email>ahmed@example.com</span>
      <img data-profile-avatar src="/avatars/u42.png">
      <div data-count="watching">5</div>
      <div data-count="completed">12</div>
      <div data-count="plan_to_watch">8</div>
      <div data-count="favorites">3</div>
    </main>
    ''';
    final parsed = WitanimeProfile.fromProfileHtml(
      profileHtml,
      baseUri: Uri.https('witanime.site'),
    );
    expect(parsed, isNotNull);
    expect(parsed!.accountId, 'u-42');
    expect(parsed.displayName, 'أحمد');
    expect(parsed.avatarUrl, 'https://witanime.site/avatars/u42.png');
    expect(parsed.counts.watching, 5);
    expect(parsed.counts.completed, 12);
    expect(parsed.counts.planToWatch, 8);
    expect(parsed.counts.favorites, 3);

    final storage = MemoryStorageService();
    final tokens = _MemoryTokenStorage(storage, failWrite: true);
    final backend = _FakeAccountBackend()..profilesByCookie['sess-1'] = parsed;
    final opened = <Uri>[];
    final account = WitanimeAccountService(
      tokenStorage: tokens,
      backend: backend,
      openWebsite: (uri) async {
        opened.add(uri);
        return true;
      },
    );

    await account.beginOfficialAuth(
      WitanimeAuthAction.signIn,
      returnRoute: '/anime/one-piece',
    );
    expect(opened.single.toString(), 'https://witanime.site/login');

    final completed = await account.completeBrowserAuth(sessionCookie: 'sess-1');
    expect(completed.returnRoute, '/anime/one-piece');
    expect(account.isSignedIn, isTrue);
    expect(account.usingInMemorySessionFallback, isTrue);

    await account.signOut();
    expect(account.isSignedIn, isFalse);
  });

  test('Witanime library keeps favorite independent of list removal, guards stale reads, and retries offline mutations', () async {
    final storage = _LibraryMemoryStorage();
    await storage.setActiveProviderId(WitanimeProvider.id);
    final tokens = _MemoryTokenStorage(storage);
    final accountBackend = _FakeAccountBackend()
      ..profilesByCookie['cookie-a'] = const WitanimeProfile(
        accountId: 'acc-a',
        displayName: 'User A',
      )
      ..profilesByCookie['cookie-b'] = const WitanimeProfile(
        accountId: 'acc-b',
        displayName: 'User B',
      );
    final accountService = WitanimeAccountService(
      tokenStorage: tokens,
      backend: accountBackend,
    );
    await accountService.completeBrowserAuth(sessionCookie: 'cookie-a');

    final libBackend = _FakeLibraryBackend();
    final libService = WitanimeLibraryService(
      storage: storage,
      accountService: accountService,
      backend: libBackend,
    );
    final witanime = WitanimeProvider((_, {cancelToken}) async => '<main></main>');
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        secureTokenStorageProvider.overrideWithValue(tokens),
        witanimeAccountServiceProvider.overrideWithValue(accountService),
        witanimeLibraryServiceProvider.overrideWithValue(libService),
        witanimeCatalogProvider.overrideWithValue(witanime),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(libraryProvider.notifier);
    final anime = MultimediaItem(
      title: 'Sample',
      url: 'https://witanime.site/anime/sample',
      posterUrl: '',
      provider: WitanimeProvider.id,
      status: ShowStatus.completed,
    );

    // 1. Add to watching AND favorite -> verify independent removal
    await notifier.addItem(anime, category: LibraryCategory.watching);
    await notifier.setFavorite(anime, true);
    expect(notifier.categoryCount(LibraryMediaKind.anime, LibraryCategory.watching), 1);
    expect(notifier.categoryCount(LibraryMediaKind.anime, LibraryCategory.favorite), 1);

    await notifier.clearItemCategory(anime.url, providerId: WitanimeProvider.id);
    expect(notifier.categoryCount(LibraryMediaKind.anime, LibraryCategory.watching), 0);
    expect(notifier.categoryCount(LibraryMediaKind.anime, LibraryCategory.favorite), 1);
    expect(notifier.isFavorite(anime.url, providerId: WitanimeProvider.id), isTrue);

    // 2. Reverse: set category completed, remove favorite -> stays in completed
    await notifier.addItem(anime, category: LibraryCategory.completed);
    await notifier.setFavorite(anime, false);
    expect(notifier.itemCategory(anime.url, providerId: WitanimeProvider.id), LibraryCategory.completed);
    expect(notifier.isFavorite(anime.url, providerId: WitanimeProvider.id), isFalse);

    // 3. Offline mutation stays locally visible and queues pending sync
    libBackend.offline = true;
    await notifier.addItem(anime, category: LibraryCategory.planToWatch);
    expect(libService.isItemPending(anime.url), isTrue);
    expect(notifier.itemCategory(anime.url, providerId: WitanimeProvider.id), LibraryCategory.planToWatch);

    libBackend.offline = false;
    await libService.retryPendingSync();
    expect(libService.isItemPending(anime.url), isFalse);
    expect(libBackend.remote[anime.url]?.category, LibraryCategory.planToWatch);

    // 4. Permanent rejection rolls back to confirmed server state
    libBackend.permanentErrorCode = 422;
    await expectLater(
      notifier.addItem(anime, category: LibraryCategory.watching),
      throwsA(isA<WitanimePermanentRejectionException>()),
    );
    expect(notifier.itemCategory(anime.url, providerId: WitanimeProvider.id), LibraryCategory.planToWatch);
    libBackend.permanentErrorCode = null;

    // 5. Account switch isolates data and rejects stale responses
    await accountService.completeBrowserAuth(sessionCookie: 'cookie-b');
    expect(notifier.categoryCount(LibraryMediaKind.anime, LibraryCategory.planToWatch), 0);
  });

  test('HttpWitanimeLibraryBackend reads and mutates Witanime Livewire lists and favorites', () async {
    final calls = <Map<String, Object?>>[];
    final watchSnapshot = jsonEncode({
      'data': {
        'mediaId': 2319,
        'mediaType': 'anime',
        'status': 'watching',
        'isFavorite': true,
        'compact': false,
      },
      'memo': {'id': 'comp-watch', 'name': 'watchlist-button'},
      'checksum': 'chk-1',
    });
    final listsSnapshot = jsonEncode({
      'data': {'tab': 'watching', 'page': 1},
      'memo': {'id': 'comp-lists', 'name': 'my-anime-list'},
      'checksum': 'chk-lists',
    });

    final transport = _StubLivewireTransport((method, uri, body, headers) async {
      if (method == 'GET' && uri.path == '/anime/devils-crest') {
        return WitanimeHttpResponse(
          statusCode: 200,
          headers: const {
            'set-cookie': ['witanime_session=rotated-sess; Path=/'],
          },
          body: '''
            <html>
              <head><meta name="csrf-token" content="csrf-livewire"></head>
              <body>
                <div wire:id="comp-watch" wire:name="watchlist-button" wire:snapshot='${const HtmlEscape(HtmlEscapeMode.attribute).convert(watchSnapshot)}'></div>
                <script src="/livewire-747df6fe/livewire.min.js" data-update-uri="https://witanime.site/livewire-747df6fe/update"></script>
              </body>
            </html>
          ''',
        );
      }
      if (method == 'GET' && uri.path == '/profile/lists') {
        return WitanimeHttpResponse(
          statusCode: 200,
          body: '''
            <html>
              <head><meta name="csrf-token" content="csrf-lists"></head>
              <body>
                <div wire:id="comp-lists" wire:name="my-anime-list" wire:snapshot='${const HtmlEscape(HtmlEscapeMode.attribute).convert(listsSnapshot)}'>
                  <button wire:click="setTab('favorites')">المفضلة <span>1</span></button>
                  <button wire:click="setTab('watching')">أشاهده <span>1</span></button>
                  <button wire:click="setTab('completed')">أكملته <span>0</span></button>
                  <button wire:click="setTab('plan')">أنوي مشاهدته <span>0</span></button>
                  <div wire:key="grid-1">
                    <a href="https://witanime.site/anime/devils-crest">
                      <img src="https://images.witanime.site/posters/dc.jpg" alt="Devils' Crest">
                      <h3>Devils' Crest</h3>
                    </a>
                  </div>
                </div>
                <script src="/livewire-747df6fe/livewire.min.js" data-update-uri="https://witanime.site/livewire-747df6fe/update"></script>
              </body>
            </html>
          ''',
        );
      }
      if (method == 'POST' && uri.path == '/livewire-747df6fe/update') {
        final payload = jsonDecode(body as String) as Map<String, dynamic>;
        final comp = (payload['components'] as List).first as Map<String, dynamic>;
        final call = (comp['calls'] as List).first as Map<String, dynamic>;
        calls.add({
          'token': payload['_token'],
          'cookie': headers['Cookie'],
          'xLivewire': headers['X-Livewire'],
          'method': call['method'],
          'params': call['params'],
        });
        if (call['method'] == 'setTab') {
          return WitanimeHttpResponse(
            statusCode: 200,
            body: jsonEncode({
              'components': [
                {
                  'snapshot': listsSnapshot,
                  'effects': {
                    'html': '''
                      <div wire:name="my-anime-list">
                        <a href="https://witanime.site/anime/devils-crest">
                          <img src="https://images.witanime.site/posters/dc.jpg" alt="Devils' Crest">
                          <h3>Devils' Crest</h3>
                        </a>
                      </div>
                    ''',
                  },
                },
              ],
            }),
          );
        }
        return const WitanimeHttpResponse(
          statusCode: 200,
          body: '{"components":[{"snapshot":"{}","effects":{}}]}',
        );
      }
      return const WitanimeHttpResponse(statusCode: 404, body: '');
    });

    final backend = HttpWitanimeLibraryBackend(transport);

    final membership = await backend.fetchMembership(
      sessionCookie: 'witanime_session=initial',
      workUrl: 'https://witanime.site/anime/devils-crest',
    );
    expect(membership?.category, LibraryCategory.watching);
    expect(membership?.favorite, isTrue);

    await backend.setCategory(
      sessionCookie: 'witanime_session=initial',
      workUrl: 'https://witanime.site/anime/devils-crest',
      category: LibraryCategory.completed,
    );
    await backend.setCategory(
      sessionCookie: 'witanime_session=initial',
      workUrl: 'https://witanime.site/anime/devils-crest',
      category: null,
    );
    // Already true -> idempotent no-op.
    await backend.setFavorite(
      sessionCookie: 'witanime_session=initial',
      workUrl: 'https://witanime.site/anime/devils-crest',
      favorite: true,
    );
    // Toggling off calls toggleFavorite.
    await backend.setFavorite(
      sessionCookie: 'witanime_session=initial',
      workUrl: 'https://witanime.site/anime/devils-crest',
      favorite: false,
    );

    final lists = await backend.fetchLists(
      sessionCookie: 'witanime_session=initial',
    );
    expect(lists.length, 1);
    expect(lists.single.item.title, "Devils' Crest");
    expect(lists.single.category, LibraryCategory.watching);
    expect(lists.single.favorite, isTrue);

    expect(calls.map((c) => c['method']).toList(), [
      'setStatus',
      'removeFromList',
      'toggleFavorite',
      'setTab',
    ]);
    expect(calls[0]['params'], ['completed']);
    expect(calls[0]['cookie'], 'witanime_session=rotated-sess');
    expect(calls[0]['xLivewire'], '1');
    expect(calls[3]['params'], ['favorites']);
  });
}

class _StubLivewireTransport implements WitanimeTransport {
  _StubLivewireTransport(this.handler);

  final Future<WitanimeHttpResponse> Function(
    String method,
    Uri uri,
    Object? body,
    Map<String, String> headers,
  )
  handler;

  @override
  void close({bool force = false}) {}

  @override
  Future<String> fetchHtml(
    Uri uri, {
    CancelToken? cancelToken,
    String operation = 'catalog',
  }) async => (await get(uri, cancelToken: cancelToken, operation: operation)).body;

  @override
  Future<WitanimeHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
    bool followRedirects = true,
    bool inspectMedia = false,
    CancelToken? cancelToken,
    String operation = 'get',
  }) => handler('GET', uri, null, headers);

  @override
  Future<WitanimeHttpResponse> post(
    Uri uri, {
    Object? body,
    Map<String, String> headers = const {},
    bool followRedirects = true,
    CancelToken? cancelToken,
    String operation = 'post',
  }) => handler('POST', uri, body, headers);
}
