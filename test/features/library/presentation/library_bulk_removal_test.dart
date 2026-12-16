import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/anime3rb_account_models.dart';
import 'package:animewitcher/core/account/anime3rb_account_service.dart';
import 'package:animewitcher/core/account/anime3rb_livewire.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_provider.dart';
import 'package:animewitcher/core/storage/anime3rb_library_service.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/library/domain/custom_library_list.dart';
import 'package:animewitcher/features/library/presentation/custom_lists_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_bulk_removal.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _CatalogTag implements AnimeWitcherProvider {
  const _CatalogTag(this.packageName);

  @override
  final String packageName;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Catalog extends ActiveProvider {
  @override
  AnimeWitcherProvider? build() =>
      const _CatalogTag(animeWitcherNativeProviderId);

  void switchForTest() => state = const _CatalogTag('different-fixture');

  void useAnime3rb() => state = Anime3rbProvider(
    (_, {headers = const {}, cancelToken}) async =>
        throw StateError('Catalog traffic is forbidden in this fixture'),
  );
}

class _Native extends AnimeWitcherAccountService {
  _Native(StorageService storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  String uid = 'fixture-owner';
  int generation = 0;
  bool sessionBound = true;
  final mutations = <(String, String, String, bool)>[];

  @override
  String get accountUid => uid;

  @override
  bool get isSignedIn => true;

  @override
  bool get hasRestorableSession => true;

  @override
  Object? get animeLibrarySessionIdentity =>
      sessionBound ? (uid, generation) : null;

  @override
  Future<void> saveLibraryField(
    MultimediaItem item,
    LibraryMembership membership, {
    required bool changeFavorite,
  }) async => mutations.add((
    uid,
    'favorite',
    item.url,
    changeFavorite && !membership.favorite,
  ));

  @override
  Future<void> removeLibraryItem(
    String itemUrl, {
    bool keepFavorite = false,
  }) async => mutations.add((uid, 'anime-shelf', itemUrl, keepFavorite));

  @override
  Future<void> removeMangaLibraryItem(
    String itemUrl, {
    bool keepFavorite = false,
  }) async => mutations.add((uid, 'manga-shelf', itemUrl, keepFavorite));

  @override
  Future<void> removeLastWatched(String mainUrl) async =>
      mutations.add((uid, 'watched', mainUrl, true));

  @override
  Future<void> removeLastWatchedManga(String mainUrl) async =>
      mutations.add((uid, 'read', mainUrl, true));
}

class _Anime3rb extends Fake implements Anime3rbAccountService {
  @override
  Anime3rbAccountSession? session;

  @override
  String? get accountId => session?.accountId;

  @override
  bool get isSignedIn => session != null;

  @override
  Future<void> updateCachedCounts(Anime3rbListCounts counts) async {}

  @override
  Future<void> signOut({bool notifyRemote = true}) async {
    session = null;
  }

  void useSession(String owner) {
    session = Anime3rbAccountSession(
      sessionCookie: 'fixture=$owner',
      profile: Anime3rbProfile(
        accountId: owner,
        userSlug: owner,
        displayName: owner,
      ),
      updatedAtMillis: 0,
    );
  }
}

class _Anime3rbBackend extends Fake implements Anime3rbLibraryBackend {
  final entered = Completer<void>();
  final complete = Completer<void>();
  final deleted = <(String, String)>[];

  @override
  Future<LibraryCategory?> setCategory({
    required String sessionCookie,
    required String workUrl,
    required LibraryCategory? category,
  }) async {
    if (category != null) return category;
    deleted.add((sessionCookie, workUrl));
    if (!entered.isCompleted) entered.complete();
    await complete.future;
    return null;
  }
}

class _Storage extends StorageService {
  Completer<void>? entered;
  Completer<void>? release;
  String? rejectedUrl;

  @override
  Future<void> setLibraryItemCategory(String url, String? category) async {
    if (url == rejectedUrl) throw StateError('Fixture write rejection');
    await super.setLibraryItemCategory(url, category);
    entered?.complete();
    await release?.future;
  }
}

MultimediaItem _title(String id, {bool manga = false, String? provider}) =>
    MultimediaItem(
      title: id,
      url: 'https://animewitcher.com/${manga ? 'manga' : 'watch'}/$id',
      posterUrl: '',
      provider: provider ?? animeWitcherNativeProviderId,
      contentType: manga
          ? MultimediaContentType.manga
          : MultimediaContentType.anime,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Storage storage;
  late _Native native;
  late ProviderContainer container;
  late LibraryBulkRemoval bulk;
  late CustomLibraryScope scope;
  const watching = LibraryCategory.watching;
  const favorite = LibraryCategory.favorite;
  const manga = LibraryMediaKind.manga;
  const anime = LibraryMediaKind.anime;

  setUp(() async {
    final directory = await Directory.systemTemp.createTemp('aw-bulk-library-');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    addTearDown(() async {
      await Hive.close();
      PathProviderPlatform.instance = previous;
      await directory.delete(recursive: true);
    });
    storage = _Storage();
    await storage.init();
    native = _Native(storage);
    scope = CustomLibraryScope.native(uid: native.uid);
    container = ProviderContainer.test(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        animeWitcherAccountServiceProvider.overrideWithValue(native),
        activeProviderProvider.overrideWith(_Catalog.new),
        customListScopeProvider.overrideWithValue(scope),
      ],
    );
    bulk = container.read(libraryBulkRemovalProvider);
  });

  test('selected anime lose only the active shelf membership', () async {
    final a = _title('first');
    final b = _title('second');
    final keep = _title('unselected');
    final read = _title('manga', manga: true);
    for (final item in [a, b, keep, read]) {
      await storage.addToLibrary(
        item,
        category: watching.storageKey,
        favorite: true,
      );
    }
    final result = await bulk.removeFromShelf(
      bulk.captureOwner(),
      kind: anime,
      category: watching,
      items: [a, read, a, b],
    );
    expect(result.removed, 2);
    expect(result.skipped, 1);
    expect(result.failed, isEmpty);
    expect(result.stopped, isFalse);
    for (final item in [a, b]) {
      expect(storage.getLibraryItemCategory(item.url), isNull);
      expect(storage.isLibraryItemFavorite(item.url), isTrue);
    }
    for (final item in [keep, read]) {
      expect(storage.getLibraryItemCategory(item.url), watching.storageKey);
    }
    expect(native.mutations, [
      (native.uid, 'anime-shelf', a.url, true),
      (native.uid, 'anime-shelf', b.url, true),
    ]);
  });

  test('manga favorite removal keeps its primary category and anime', () async {
    final a = _title('manga', manga: true);
    final b = _title('anime');
    for (final item in [a, b]) {
      await storage.addToLibrary(
        item,
        category: watching.storageKey,
        favorite: true,
      );
    }
    final result = await bulk.removeFromShelf(
      bulk.captureOwner(),
      kind: manga,
      category: favorite,
      items: [a, b],
    );
    expect(result.removed, 1);
    expect(result.skipped, 1);
    expect(storage.getLibraryItemCategory(a.url), watching.storageKey);
    expect(storage.isLibraryItemFavorite(a.url), isFalse);
    expect(storage.isLibraryItemFavorite(b.url), isTrue);
    expect(native.mutations, [(native.uid, 'favorite', a.url, true)]);
  });

  test(
    'skips rows moved to another shelf or owned by another account',
    () async {
      final moved = _title('moved');
      final owned = _title('owned');
      await storage.addToLibrary(moved, category: 'pinned', favorite: true);
      await storage.addToLibrary(
        owned,
        category: watching.storageKey,
        syncedAccountUid: 'another-owner',
      );
      final result = await bulk.removeFromShelf(
        bulk.captureOwner(),
        kind: anime,
        category: watching,
        items: [moved, owned],
      );
      expect(result.removed, 0);
      expect(result.skipped, 2);
      expect(native.mutations, isEmpty);
      expect(storage.getLibraryItemCategory(moved.url), 'pinned');
      expect(storage.getLibraryItemCategory(owned.url), watching.storageKey);
    },
  );

  test(
    'does not retarget an in-flight batch to the replacement owner',
    () async {
      final a = _title('first');
      final b = _title('second');
      for (final item in [a, b]) {
        await storage.addToLibrary(item, category: watching.storageKey);
      }
      storage.entered = Completer<void>();
      storage.release = Completer<void>();
      final owner = bulk.captureOwner();
      final pending = bulk.removeFromShelf(
        owner,
        kind: anime,
        category: watching,
        items: [a, b],
      );
      await storage.entered!.future.timeout(const Duration(seconds: 5));
      native.uid = 'replacement-owner';
      native.generation++;
      storage.release!.complete();
      final result = await pending;
      expect(result.removed, 1);
      expect(result.stopped, isTrue);
      expect(native.mutations, isEmpty);
      expect(storage.getLibraryItemCategory(b.url), watching.storageKey);
      expect(bulk.isCurrentOwner(owner), isFalse);
    },
  );

  test(
    'reports individual errors and finishes the other selected writes',
    () async {
      final failed = _title('rejected');
      final removed = _title('removed');
      for (final item in [failed, removed]) {
        await storage.addToLibrary(item, category: watching.storageKey);
      }
      storage.rejectedUrl = failed.url;
      final result = await bulk.removeFromShelf(
        bulk.captureOwner(),
        kind: anime,
        category: watching,
        items: [failed, removed],
      );
      expect(result.removed, 1);
      expect(result.failed, [failed]);
      expect(result.stopped, isFalse);
      expect(storage.getLibraryItemCategory(failed.url), watching.storageKey);
      expect(storage.getLibraryItemCategory(removed.url), isNull);
      expect(native.mutations, [
        (native.uid, 'anime-shelf', removed.url, true),
      ]);
    },
  );

  test(
    'an old Anime3rb rejection cannot sign out a replacement session',
    () async {
      final oldAccount = _Anime3rb()..useSession('first');
      final backend = _Anime3rbBackend();
      final service = Anime3rbLibraryService(
        storage: storage,
        accountService: oldAccount,
        backend: backend,
      );
      addTearDown(service.dispose);
      final external = ProviderContainer.test(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          animeWitcherAccountServiceProvider.overrideWithValue(native),
          activeProviderProvider.overrideWith(_Catalog.new),
          anime3rbAccountServiceProvider.overrideWithValue(oldAccount),
          anime3rbLibraryServiceProvider.overrideWithValue(service),
        ],
      );
      (external.read(activeProviderProvider.notifier) as _Catalog)
          .useAnime3rb();
      final a = MultimediaItem(
        title: 'Selected A',
        url: 'https://anime3rb.com/titles/selected-a',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
        provider: Anime3rbProvider.id,
      );
      final b = a.copyWith(
        title: 'Selected B',
        url: 'https://anime3rb.com/titles/selected-b',
      );
      await service.setCategory(a, watching);
      await service.setCategory(b, watching);
      await storage.addToLibrary(a, category: watching.storageKey);
      final removals = external.read(libraryBulkRemovalProvider);
      final pending = removals.removeFromShelf(
        removals.captureOwner(),
        kind: anime,
        category: watching,
        items: [a, b],
      );
      await backend.entered.future.timeout(const Duration(seconds: 5));
      oldAccount.useSession('second');
      backend.complete.completeError(const Anime3rbAuthRequiredException());
      final result = await pending;
      expect(oldAccount.accountId, 'second');
      expect(result.stopped, isTrue);
      expect(result.failed, [a]);
      expect(backend.deleted, [('fixture=first', a.url)]);
      expect(storage.getLibraryItemCategory(a.url), watching.storageKey);
      expect(native.mutations, isEmpty);
    },
  );

  test('relogin and catalogue changes invalidate captured selections', () {
    final owner = bulk.captureOwner();
    native.generation++;
    expect(bulk.isCurrentOwner(owner), isFalse);
    final reloginOwner = bulk.captureOwner();
    (container.read(activeProviderProvider.notifier) as _Catalog)
        .switchForTest();
    expect(bulk.isCurrentOwner(reloginOwner), isFalse);
  });

  test('a restoring native owner cannot authorize a deletion', () async {
    native.sessionBound = false;
    final item = _title('keep-while-restoring');
    await storage.saveProgress(item, 10, 100);
    final selection = bulk.captureOwner();
    final result = await bulk.removeFromRecent(
      selection,
      kind: anime,
      items: [item],
    );
    expect(result.stopped, isTrue);
    expect(result.removed, 0);
    expect(storage.getWatchHistory().single['url'], item.url);
    expect(native.mutations, isEmpty);
  });

  test(
    'mixed recent removal is exact and leaves Continue Watching intact',
    () async {
      final a = _title('selected-anime');
      final b = _title('selected-manga', manga: true);
      final keep = _title('unselected-anime');
      for (final item in [a, b, keep]) {
        await storage.saveProgress(item, 20, 100);
        await storage.saveContinueWatchingProgress(item, 20, 100);
      }
      final result = await bulk.removeFromRecent(
        bulk.captureOwner(),
        kind: null,
        items: [a, b],
      );
      expect(result.removed, 2);
      expect(result.failed, isEmpty);
      expect(container.read(watchHistoryProvider).single.item.url, keep.url);
      expect(
        storage.getContinueWatching().map((row) => row['url']),
        unorderedEquals([a.url, b.url, keep.url]),
      );
      expect(native.mutations, [
        (native.uid, 'watched', a.url, true),
        (native.uid, 'read', b.url, true),
      ]);
    },
  );

  test('recent cannot remove another provider, media kind or owner', () async {
    final item = _title('selected');
    final otherProvider = _title('selected', provider: 'unrelated-extension');
    final read = _title('read', manga: true);
    final otherOwner = _title('another-owner');
    await storage.saveProgress(item, 10, 100);
    await storage.saveProgress(read, 10, 100);
    await storage.saveProgress(
      otherOwner,
      10,
      100,
      syncedAccountUid: 'other-owner',
    );
    final result = await bulk.removeFromRecent(
      bulk.captureOwner(),
      kind: anime,
      items: [otherProvider, read, otherOwner],
    );
    expect(result.removed, 0);
    expect(result.skipped, 3);
    expect(native.mutations, isEmpty);
    expect(container.read(watchHistoryProvider), hasLength(3));
  });

  test(
    'custom selection preserves other lists and resets a removed cover',
    () async {
      final a = _title('cover-anime');
      final b = _title('extra-anime');
      final lists = container.read(customListsProvider.notifier);
      final main = await lists.createList(
        scope,
        name: 'Selected list',
        description: '',
      );
      final other = await lists.createList(
        scope,
        name: 'Other list',
        description: '',
      );
      await lists.addTitle(scope, main.id, a);
      await lists.addTitle(scope, main.id, b);
      await lists.addTitle(scope, other.id, a);
      await lists.updateList(
        scope,
        main.id,
        name: main.name,
        description: '',
        cover: CustomListCover.poster(
          animeId: 'cover-anime',
          posterUrl: 'https://artwork.invalid/cover.png',
        ),
      );
      await storage.addToLibrary(a, category: watching.storageKey);

      final result = await bulk.removeFromCustomList(
        scope,
        listId: main.id,
        items: [a, a],
      );
      final rows = await container.read(customListsProvider.future);
      expect(result.removed, 1);
      expect(result.failed, isEmpty);
      expect(customListById(rows, main.id)!.items.single.url, b.url);
      expect(
        customListById(rows, main.id)!.cover,
        CustomListCover.defaultCover,
      );
      expect(customListById(rows, other.id)!.items.single.url, a.url);
      expect(storage.getLibraryItemCategory(a.url), watching.storageKey);
      expect(native.mutations, isEmpty);
    },
  );
}
