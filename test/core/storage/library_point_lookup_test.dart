import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_sync_ids.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/library_repository.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

Map<String, dynamic> _row(
  String url, {
  int updatedAt = 10,
  dynamic syncedAt = 11,
  dynamic owner = 'owner',
  String? category,
  dynamic favorite,
}) => {
  'url': url,
  'updatedAt': updatedAt,
  'animeWitcherSyncedAt': syncedAt,
  'animeWitcherSyncedUid': owner,
  if (favorite != null) 'isFavorite': favorite,
  if (category != null) 'libraryCategory': category,
};

final class _VirtualStorage extends StorageService {
  @override
  List<MultimediaItem> getLibraryItems({String? category}) => [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late StorageService storage;
  late Box<dynamic> box;

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('aw-library-point-');
    final previous = PathProviderPlatform.instance;
    final worker = DownloadPersistenceWorker.forDirectory(root.path);
    PathProviderPlatform.instance = _Paths(root.path);
    addTearDown(() async {
      await Hive.close();
      await worker.close();
      PathProviderPlatform.instance = previous;
      await root.delete(recursive: true);
    });
    storage = StorageService(downloadPersistenceWorker: worker);
    await storage.init();
    box = Hive.box<dynamic>(StorageService.kLibraryBox);
  });

  test('native sync copies only the selected row from a large decoded Hive shelf', () async {
    const count = 2000;
    const baselineName = 'library-mutation-copy-baseline';
    String urlFor(int i) => 'https://animewitcher.com/watch/sync-$i';
    final rows = {
      for (var i = 0; i < count; i++) i: <String, dynamic>{
        'title': 'Fixture $i', 'url': urlFor(i),
        'posterUrl': 'https://fixture.invalid/poster/$i',
        'bannerUrl': null, 'description': 'Synopsis $i',
        'type': i % 4 == 0 ? 'manga' : 'anime',
        'catalogType': i % 4 == 0 ? 'Manga' : 'TV', 'year': 2000 + i % 20,
        'isDubbed': i.isEven, 'provider': 'AnimeWitcher', 'status': 'ongoing',
        'libraryCategory': 'watching', 'isFavorite': i.isOdd,
        'updatedAt': i, 'animeWitcherSyncedUid': i.isEven ? 'owner-a' : 'owner-b',
        'animeWitcherSyncedAt': i - 1,
        'legacy_extra': {'values': [i, true, null]},
      },
    };
    var baseline = await Hive.openBox<dynamic>(baselineName);
    await box.putAll(rows);
    await baseline.putAll(rows);
    await box.close();
    await baseline.close();
    box = await Hive.openBox<dynamic>(StorageService.kLibraryBox);
    baseline = await Hive.openBox<dynamic>(baselineName);
    storage.debugBindLibraryBox(box);
    var oldMaps = 0;
    var oldEntries = 0;
    var newMaps = 0;
    var newEntries = 0;
    storage.debugLibraryMutationRowCopy = (size) {
      newMaps++;
      newEntries += size;
    };

    // Exact old first-winner copy traversal for these canonical URL rows.
    ({dynamic key, Map<dynamic, dynamic> row})? oldFind(String url) {
      final values = baseline.values.iterator;
      for (final key in baseline.keys) {
        if (!values.moveNext()) throw StateError('fixture box order mismatch');
        final raw = values.current;
        if (raw is! Map) continue;
        final copied = Map<dynamic, dynamic>.from(raw);
        oldMaps++;
        oldEntries += copied.length;
        if ((copied['url'] as String?) == url) return (key: key, row: copied);
      }
      return null;
    }

    for (var i = count - 10; i < count; i++) {
      final url = urlFor(i);
      final owner = i.isEven ? 'owner-b' : 'owner-a';
      final syncedAt = 10000 + i;
      final old = oldFind(url)!;
      old.row['animeWitcherSyncedUid'] = owner;
      old.row['animeWitcherSyncedAt'] = syncedAt;
      await baseline.put(old.key, old.row);
      final heldRaw = box.get(i) as Map;
      final heldOwner = heldRaw['animeWitcherSyncedUid'];
      await storage.markLibraryItemSynced(url, accountUid: owner, syncedAt: syncedAt);
      expect(box.get(i), baseline.get(i));
      expect(heldRaw['animeWitcherSyncedUid'], heldOwner,
        reason: 'Matching row still copied before any mutation');
      expect((box.get(i) as Map)['updatedAt'], i);
    }
    final fieldsPerRow = rows[0]!.length;
    expect(oldMaps, 19955);
    expect(oldEntries, 19955 * fieldsPerRow);
    expect(newMaps, 10);
    expect(newEntries, 10 * fieldsPerRow);
    // ignore: avoid_print
    print('LIBRARY_MUTATION_COPY old_maps=$oldMaps new_maps=$newMaps old_entries=$oldEntries new_entries=$newEntries');
    await box.close();
    await baseline.close();
    box = await Hive.openBox<dynamic>(StorageService.kLibraryBox);
    baseline = await Hive.openBox<dynamic>(baselineName);
    storage.debugBindLibraryBox(box);
    expect(box.toMap(), baseline.toMap());
  });

  test('library mutation keeps first live alias across mixed Hive keys', () async {
    const canonical = 'https://animewitcher.com/watch/mutation-fixture';
    const alias = ' HTTP://WWW.ANIMEWITCHER.COM/watch/mutation-fixture/extra?x=1 ';
    await box.putAll({
      0: _row('https://fixture.invalid/unrelated'),
      1: 'legacy scalar',
      'a-first': _row(alias, owner: 'first-owner', category: 'completed', favorite: '1'),
      'b-second': _row(canonical, owner: 'second-owner', category: 'watching', favorite: false),
      canonical: _row(canonical, owner: 'canonical-owner', category: 'noWatching', favorite: false),
    });
    await storage.markLibraryItemSynced(alias, accountUid: 'changed-owner', syncedAt: 71);
    await storage.setLibraryItemCategory(alias, 'onHold');
    await storage.addToLibrary(MultimediaItem(
      title: 'New item', url: canonical, posterUrl: '',
      contentType: MultimediaContentType.anime,
    ), updatedAt: 80);
    expect(box.keys, unorderedEquals([0, 1, canonical]));
    expect(box.get(canonical), containsPair('libraryCategory', 'onHold'));
    expect(box.get(canonical), containsPair('isFavorite', true));
    expect(box.get(canonical), containsPair('animeWitcherSyncedUid', 'changed-owner'));
    expect(box.get(canonical), containsPair('animeWitcherSyncedAt', 71));
    expect(box.get(canonical), containsPair('updatedAt', 80));
    // A direct new alias participates on the next mutation, without a retained index.
    await box.put(2, _row(alias, owner: 'other-owner', category: 'watching', favorite: false));
    await storage.setLibraryItemCategory(canonical, null);
    expect(box.containsKey(2), isFalse);
    expect(storage.getLibraryItemSyncedAccountUid(canonical), 'changed-owner');
    await storage.removeFromLibrary(alias);
    expect(box.keys, unorderedEquals([0, 1]));
  });

  test(
    'point reads keep the first ordered legacy row and sync ownership',
    () async {
      const canonical = 'https://animewitcher.com/watch/series';
      const alias = ' HTTP://WWW.ANIMEWITCHER.COM/watch/series/extra?fake=x ';
      await box.putAll({
        canonical: _row(canonical, updatedAt: 90, owner: 'Canonical Owner'),
        'b-legacy': _row(canonical, updatedAt: 20, favorite: false),
        'a-legacy': _row(
          alias,
          updatedAt: 15,
          syncedAt: '14',
          owner: ' First Owner ',
          category: 'on_Hold',
          favorite: '1',
        ),
        8: 'unrelated non-map',
      });
      for (final url in [canonical, alias, canonical, alias]) {
        expect(storage.getLibraryItemUpdatedAt(url), 15);
        expect(storage.getLibraryItemSyncedAt(url), 14);
        expect(storage.getLibraryItemSyncedAccountUid(url), 'First Owner');
        expect(storage.getLibraryItemCategory(url), 'onHold');
        expect(storage.isLibraryItemFavorite(url), isTrue);
        expect(storage.isInLibrary(url), isTrue);
      }

      // An account update changes live fields without changing the normalized URL.
      await storage.markLibraryItemSynced(
        canonical,
        accountUid: 'Edited Owner',
        syncedAt: 23,
      );
      expect(storage.getLibraryItemSyncedAt(alias), 23);
      expect(storage.getLibraryItemSyncedAccountUid(alias), 'Edited Owner');
      expect(storage.getLibraryItemUpdatedAt(alias), 15);
      await storage.setLibraryItemCategory(alias, 'completed');
      expect(storage.getLibraryItemCategory(canonical), 'completed');
      expect(storage.isLibraryItemFavorite(canonical), isTrue);
      expect(storage.getLibraryItemSyncedAccountUid(canonical), 'Edited Owner');

      final write = box.put(
        0,
        _row(alias, updatedAt: 41, owner: 'New Earlier', favorite: 'false'),
      );
      expect(storage.getLibraryItemUpdatedAt(canonical), 41);
      expect(storage.isLibraryItemFavorite(canonical), isFalse);
      await write;
      final delete = box.delete(0);
      expect(storage.getLibraryItemSyncedAccountUid(canonical), 'Edited Owner');
      await delete;

      await box.delete('a-legacy');
      expect(storage.getLibraryItemUpdatedAt(alias), 20);
      expect(storage.isLibraryItemFavorite(alias), isFalse);
      await storage.removeFromLibrary(canonical);
      expect(storage.isInLibrary(canonical), isFalse);
      expect(storage.getLibraryItemSyncedAccountUid(alias), isNull);
      expect(storage.getLibraryItemUpdatedAt(alias), 0);
    },
  );

  test(
    'large local shelf returns the exact legacy visible prefix and count',
    () async {
      const length = 3200;
      final rows = {
        for (var i = 0; i < length; i++)
          i: {
            ..._row(
              'https://animewitcher.com/watch/shelf-$i',
              updatedAt: (i * 73) % 3203,
              category: 'watching',
              favorite: i % 2 == 0,
            ),
            'title': i.isEven ? 'عنوان $i' : 'TITLE $i',
            'type': i % 4 == 0 ? 'manga' : 'anime',
            'year': 2000 + i % 22,
          },
      };
      await box.putAll({
        ...rows,
        // The earlier Manga row must win before filtering by media kind.
        length + 1: {
          ..._row(
            ' HTTP://WWW.ANIMEWITCHER.COM/watch/shelf-0/extra?p=1 ',
            updatedAt: 9000,
            category: 'watching',
            favorite: true,
          ),
          'title': 'wrong later anime alias',
          'type': 'anime',
        },
      });

      void verify(String category, bool manga, int limit) {
        final legacy = storage
            .getLibraryItems(category: category)
            .where(
              (item) =>
                  (item.contentType == MultimediaContentType.manga) == manga,
            )
            .toList();
        final actual = storage.getLocalLibraryShelf(
          category: category,
          manga: manga,
          limit: limit,
        );
        expect(actual.total, legacy.length);
        expect(
          actual.items.map((item) => item.toJson()).toList(),
          equals(legacy.take(limit).map((item) => item.toJson()).toList()),
        );
      }

      final sortedSizes = <int>[];
      storage.debugLibrarySort = sortedSizes.add;
      ({List<int> full, List<int> batch}) verifyBatch(
        bool manga,
        Map<String, int> limits,
      ) {
        sortedSizes.clear();
        final expected = <String, List<MultimediaItem>>{
          for (final category in limits.keys)
            category: storage.getLibraryItems(category: category).where(
              (item) => (item.contentType == MultimediaContentType.manga) == manga,
            ).toList(),
        };
        final fullSizes = List<int>.of(sortedSizes);
        sortedSizes.clear();
        final batch = storage.getLocalLibraryShelves(limits: limits, manga: manga);
        final batchSizes = List<int>.of(sortedSizes);
        for (final entry in limits.entries) {
          final shelf = batch[entry.key]!;
          final legacy = expected[entry.key]!;
          expect(shelf.total, legacy.length);
          expect(shelf.items.map((item) => item.toJson()),
              legacy.take(entry.value).map((item) => item.toJson()));
        }
        return (full: fullSizes, batch: batchSizes);
      }
      for (final manga in [false, true]) {
        final work = verifyBatch(manga, {'watching': 30, 'favorite': 30});
        expect(work.full, [3200, 1600]);
        expect(work.batch, [30, 30]);
        final edge = verifyBatch(manga, {'watching': 0, 'favorite': 4000});
        expect(edge.batch, [3200, 1600]);
      }

      for (final manga in [false, true]) {
        for (final limit in [0, 1, 30, 120, 121, 4000]) {
          verify('watching', manga, limit);
        }
        verify('favorite', manga, 30);
      }

      // The visible order must match Dart's existing unstable full sort when
      // exact timestamp/title ranks tie, including a tie across rank 30.
      final animeBeforeTie = storage
          .getLibraryItems(category: 'watching')
          .where((item) => item.contentType != MultimediaContentType.manga)
          .toList();
      final boundary = animeBeforeTie[29];
      await box.put(length + 2, {
        ..._row(
          'https://animewitcher.com/watch/shelf-boundary-tie',
          updatedAt: storage.getLibraryItemUpdatedAt(boundary.url),
          category: 'watching',
        ),
        'title': boundary.title.toLowerCase(),
        'type': 'anime',
      });
      verify('watching', false, 30);
      final tiedWork = verifyBatch(false, {'watching': 30, 'favorite': 30});
      expect(tiedWork.batch, contains(length + 1),
          reason: 'Ambiguous rank must use original full sort order');

      // No retained index or sort snapshot can hide live Hive updates.
      await box.put(3, {
        ...rows[3]!,
        'updatedAt': 20000,
        'title': 'محدّث للتو',
      });
      verify('watching', false, 30);
      expect(
        storage
            .getLocalLibraryShelf(category: 'watching', manga: false, limit: 30)
            .items
            .first
            .title,
        'محدّث للتو',
      );

      verifyBatch(false, {'watching': 30, 'favorite': 30});
      expect(storage.getLocalLibraryShelves(
        limits: {'watching': 30, 'favorite': 30}, manga: false,
      )['watching']!.items.first.title, 'محدّث للتو');

      // Unhydrated malformed row error behavior stays observable.
      await box.put(length + 3, {
        ..._row(
          'https://animewitcher.com/watch/invalid-type',
          updatedAt: -1,
          category: 'watching',
        ),
        'type': 7,
      });
      expect(
        () => storage.getLocalLibraryShelf(
          category: 'watching',
          manga: false,
          limit: 30,
        ),
        throwsA(isA<TypeError>()),
      );
      expect(() => storage.getLocalLibraryShelves(
        limits: {'watching': 30, 'favorite': 30}, manga: false,
      ), throwsA(isA<TypeError>()));
    },
  );

  test(
    'exact item lookup matches the projected URL and first canonical row',
    () async {
      const canonical = 'https://animewitcher.com/watch/duplicate';
      const alias =
          ' HTTP://WWW.ANIMEWITCHER.COM/watch/duplicate/extra?fake=x ';
      const malformed = 'http://[not-a-host';
      const external = 'https://example.test/series/2?q=x';
      await box.putAll({
        'a-first': {
          ..._row(alias, updatedAt: 1, category: 'watching'),
          'title': 'First legacy',
          'posterUrl': 'https://example.test/first.jpg',
          'type': 'manga',
          'provider': 'legacy-provider',
          'status': 'completed',
        },
        'b-other': {
          ..._row(canonical, updatedAt: 100),
          'title': 'Later canonical',
          'type': 'anime',
          'provider': 'canonical-provider',
        },
        'c-invalid-uri': _row('  $malformed  '),
        'd-external': _row(external),
        'e-empty': _row(' '),
      });

      final all = storage.getLibraryItems();
      for (final url in [
        canonical,
        alias,
        malformed,
        external,
        '',
        'missing',
      ]) {
        final old = all.where((item) => item.url == url).firstOrNull;
        expect(storage.getLibraryItemByExactUrl(url)?.toJson(), old?.toJson());
      }
      expect(
        storage.getLibraryItemByExactUrl(canonical)?.title,
        'First legacy',
      );

      // Direct Hive updates, including in-place URL changes, are visible to
      // the next lookup. Weak URL normalization is not a cached membership.
      final legacy = box.get('a-first') as Map;
      legacy['url'] = 'https://animewitcher.com/watch/rekeyed';
      expect(
        storage.getLibraryItemByExactUrl(canonical)?.title,
        'Later canonical',
      );
      expect(
        storage.getLibraryItemByExactUrl(legacy['url'] as String)?.provider,
        'legacy-provider',
      );
      await box.delete('b-other');
      expect(storage.getLibraryItemByExactUrl(canonical), isNull);
    },
  );

  test(
    'repository mutations keep first-winner status and manga ownership',
    () async {
      const animeUrl = 'https://animewitcher.com/watch/status';
      const mangaUrl = 'https://animewitcher.com/manga/chapters';
      await box.putAll({
        'a-anime-first': {
          ..._row('$animeUrl/extra?legacy=1', category: 'watching'),
          'type': 'anime',
          'title': 'First status',
          'status': 'ongoing',
        },
        'b-anime-newer': {
          ..._row(animeUrl, updatedAt: 100, category: 'watching'),
          'title': 'Newer duplicate',
          'type': 'anime',
          'status': 'completed',
        },
        'c-manga-first': {
          ..._row(mangaUrl, category: 'watching'),
          'type': 'manga',
        },
        'd-manga-newer': {
          ..._row(mangaUrl, updatedAt: 100, category: 'watching'),
          'type': 'anime',
        },
      });
      final account = AnimeWitcherAccountService(
        storage: storage,
        secureStorage: SecureTokenStorage(storage),
      );
      final repository = LibraryRepository(storage, account);
      await repository.moveToCategory(animeUrl, LibraryCategory.completed);
      expect(storage.getLibraryItemCategory(animeUrl), 'watching');

      expect(
        storage.getLibraryItemByExactUrl(mangaUrl)?.contentType,
        MultimediaContentType.manga,
      );
      await expectLater(
        repository.removeFromLibrary(mangaUrl),
        throwsStateError,
      );
      await expectLater(repository.clearCategory(mangaUrl), throwsStateError);
      await expectLater(
        repository.moveToCategory(mangaUrl, LibraryCategory.continueLater),
        throwsStateError,
      );
      expect(storage.getLibraryItemCategory(mangaUrl), 'watching');
      expect(storage.getLibraryItems().length, 2);
    },
  );

  test(
    'row object changes, malformed URLs, and direct canonical keys stay live',
    () async {
      const original = 'https://extension.example.test/one';
      const changed = 'https://extension.example.test/two';
      const malformed = 'http://[not-a-host';
      final mutable = _row(original, owner: 'Owner A');
      await box.putAll({
        'a': mutable,
        'b': _row(malformed, syncedAt: 'bad-number', owner: '  '),
        'c': {'url': 7},
        'https://extension.example.test/direct-only': 123,
      });

      expect(storage.getLibraryItemSyncedAccountUid(original), 'Owner A');
      // Mutation changes the stored string without allocating a new Map.
      final row = box.get('a') as Map;
      row['url'] = changed;
      row['animeWitcherSyncedUid'] = 'Owner B';
      expect(storage.getLibraryItemSyncedAccountUid(changed), 'Owner B');
      expect(storage.getLibraryItemUpdatedAt(malformed), 10);
      expect(storage.getLibraryItemSyncedAt(' $malformed '), 0);
      expect(storage.getLibraryItemSyncedAccountUid(malformed), isNull);
      // Direct canonical-key lookup is intentionally checked before malformed rows.
      expect(
        storage.isInLibrary('https://extension.example.test/direct-only'),
        isTrue,
      );
      expect(
        () => storage.isLibraryItemFavorite(original),
        throwsA(isA<TypeError>()),
      );
      await box.delete('c');
      expect(storage.isInLibrary(original), isFalse);
      expect(storage.isInLibrary(changed), isTrue);
      await box.clear();
      expect(storage.isInLibrary(changed), isFalse);
    },
  );
  test('single mutation card avoids full shelf hydration but preserves rank', () async {
    const count = 1000;
    const target = 'https://animewitcher.com/watch/target';
    final rows = {
      for (var i = 0; i < count; i++) i: {
        ..._row('https://animewitcher.com/watch/filler-$i', updatedAt: i,
          category: 'watching', favorite: i.isEven),
        'title': 'Filler $i', 'type': i % 4 == 0 ? 'manga' : 'anime',
      },
      count: {
        ..._row(target, updatedAt: 5000, owner: 'canonical-owner', category: 'watching', favorite: false),
        'title': 'First canonical manga', 'type': 'manga',
      },
      count + 1: {
        ..._row(' HTTP://WWW.ANIMEWITCHER.COM/watch/target/extra?x=1 ',
          updatedAt: 9999, owner: 'newer-owner', category: 'watching', favorite: true),
        'title': 'Later canonical anime', 'type': 'anime',
      },
      count + 2: {
        ..._row('https://animewitcher.com/WATCH/target', updatedAt: 7000, category: 'watching', favorite: true),
        'title': 'Alias winner', 'type': 'movie',
      },
      count + 3: {
        ..._row('https://animewitcher.com/WaTcH/target?legacy=1', updatedAt: 6000, category: 'watching', favorite: false),
        'title': 'Older alias', 'type': 'anime',
      },
      count + 4: {
        ..._row('https://animewitcher.com/WATCH/target?manga=1', updatedAt: 8000, category: 'watching', favorite: true),
        'title': 'Manga alias winner', 'type': 'manga',
      },
    };
    await box.putAll(rows);
    final account = AnimeWitcherAccountService(storage: storage, secureStorage: SecureTokenStorage(storage));
    final repository = LibraryRepository(storage, account);
    String identityFor(String url) {
      final id = AnimeWitcherSyncIds.animeIdFromUrl(url);
      return id == null ? url.trim() : 'aw:$id';
    }
    final virtual = _VirtualStorage()..debugBindLibraryBox(box);
    final virtualRepo = LibraryRepository(virtual, account);
    expect(virtualRepo.tryProjectMutationCard(category: LibraryCategory.watching,
      manga: false, identity: identityFor(target), identityFor: identityFor), isNull);
    expect(virtualRepo.getLibraryItems(category: LibraryCategory.watching), isEmpty);
    var hydrated = 0;
    final sortedSizes = <int>[];
    storage.debugLibraryHydrate = () => hydrated++;
    storage.debugLibrarySort = sortedSizes.add;

    ({MultimediaItem? item})? project(LibraryCategory category, bool manga, String url) =>
      repository.tryProjectMutationCard(category: category, manga: manga,
        identity: identityFor(url), identityFor: identityFor);

    void verify(LibraryCategory category, bool manga, String url, int fullSize, String? title) {
      hydrated = 0;
      sortedSizes.clear();
      final old = repository.getLibraryItems(category: category).where((item) =>
        (item.contentType == MultimediaContentType.manga) == manga &&
        identityFor(item.url) == identityFor(url)).firstOrNull;
      expect(old?.title, title);
      expect(hydrated, fullSize);
      expect(sortedSizes, [fullSize]);
      hydrated = 0;
      sortedSizes.clear();
      final projected = project(category, manga, url);
      expect(projected, isNotNull, reason: 'A missing card is a supported empty result');
      expect(projected!.item?.toJson(), old?.toJson());
      expect(hydrated, old == null ? 0 : 1);
      expect(sortedSizes, isEmpty);
    }
    verify(LibraryCategory.watching, false, target, 1004, 'Alias winner');
    verify(LibraryCategory.watching, true, target, 1004, 'Manga alias winner');
    verify(LibraryCategory.watching, false, 'https://animewitcher.com/watch/absent', 1004, null);
    verify(LibraryCategory.favorite, false, target, 503, 'Later canonical anime');
    expect(box.get(count), containsPair('animeWitcherSyncedUid', 'canonical-owner'));
    expect(box.get(count + 1), containsPair('animeWitcherSyncedUid', 'newer-owner'));

    final edited = box.get(count + 3) as Map;
    edited['updatedAt'] = 9000;
    edited['title'] = 'Fresh alias';
    verify(LibraryCategory.watching, false, target, 1004, 'Fresh alias');
    await box.put(count + 5, {
      ..._row('https://animewitcher.com/wAtCh/target?tie=1', updatedAt: 9000, category: 'watching'),
      'title': 'FRESH ALIAS', 'type': 'anime',
    });
    hydrated = 0;
    sortedSizes.clear();
    expect(project(LibraryCategory.watching, false, target), isNull,
      reason: 'Identical top rank leaves the original list sort authoritative');
    expect(hydrated, 0);
    expect(sortedSizes, isEmpty);
    await box.delete(count + 5);
    await box.delete(count);
    verify(LibraryCategory.watching, false, target, 1004, 'Later canonical anime');

    await box.put(count + 6, {
      ..._row('https://animewitcher.com/watch/bad', category: 'watching'),
      'type': 'anime', 'posterUrl': 7,
    });
    expect(project(LibraryCategory.watching, false, target), isNull);
    expect(() => repository.getLibraryItems(category: LibraryCategory.watching), throwsA(isA<TypeError>()));
  });
}
