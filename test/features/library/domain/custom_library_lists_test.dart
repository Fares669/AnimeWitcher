import 'dart:async';

import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/library/domain/custom_library_list.dart';
import 'package:animewitcher/features/library/presentation/custom_lists_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final _ownerProvider = NotifierProvider<_Owner, CustomLibraryScope?>(
  _Owner.new,
);

final class _Owner extends Notifier<CustomLibraryScope?> {
  @override
  CustomLibraryScope? build() => null;

  void use(CustomLibraryScope? owner) => state = owner;
}

final class _Memory {
  final text = <String, String>{'existing-built-in-library': 'unchanged'};
  final writeKeys = <String>[];
  Completer<void>? writeEntered;
  Completer<void>? holdWrite;

  CustomLibraryListStore get store => CustomLibraryListStore(
    readText: (key) => text[key],
    writeText: (key, value) async {
      writeKeys.add(key);
      writeEntered?.complete();
      await holdWrite?.future;
      text[key] = value;
    },
  );
}

ProviderContainer _container(_Memory memory) {
  final c = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      customListScopeProvider.overrideWith((ref) => ref.watch(_ownerProvider)),
      customLibraryListStoreProvider.overrideWithValue(memory.store),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

void _use(ProviderContainer c, CustomLibraryScope? owner) =>
    c.read(_ownerProvider.notifier).use(owner);

MultimediaItem _title({
  String? url,
  bool manga = false,
  String provider = animeWitcherNativeProviderId,
}) => MultimediaItem(
  title: manga ? 'صفحات من الجبال' : 'رحلة إلى الجبال',
  url:
      url ??
      (manga
          ? 'https://animewitcher.com/manga/shared'
          : 'https://animewitcher.com/watch/shared'),
  posterUrl: 'https://artwork.invalid/public-fixture.jpg',
  provider: provider,
  contentType: manga
      ? MultimediaContentType.manga
      : MultimediaContentType.anime,
  headers: const {'Auth': 'fictional-private-header'},
  syncData: const {'unused': 'fictional-metadata'},
);

void main() {
  test('Custom lists persist native items and metadata independently of built-in shelves', () async {
    final memory = _Memory();
    final c = _container(memory);
    final owner = CustomLibraryScope.native(uid: 'fixture-owner');
    _use(c, owner);
    final lists = c.read(customListsProvider.notifier);
    final list = await lists.createList(
      owner,
      name: '  عطلة الأسبوع  ',
      description: ' مختارات ',
      cover: CustomListCover.preset(4),
    );
    expect(list.name, 'عطلة الأسبوع');
    expect(list.description, 'مختارات');
    expect(list.cover, CustomListCover.preset(4));
    final first = _title();
    final alias = _title(
      url: 'http://www.animewitcher.com/watch/shared/?unused=yes',
    );
    final writes = await Future.wait([
      lists.addTitle(owner, list.id, first),
      lists.addTitle(owner, list.id, alias),
    ]);
    expect(writes, [true, false]);
    await expectLater(
      lists.addTitle(owner, list.id, _title(manga: true)),
      throwsA(isA<CustomListException>()),
    );
    await expectLater(
      lists.addTitle(owner, list.id, _title(provider: 'witanime')),
      throwsA(isA<CustomListException>()),
    );
    await expectLater(
      lists.addTitle(
        owner,
        list.id,
        _title(url: 'https://animewitcher.com.example.invalid/watch/shared'),
      ),
      throwsA(isA<CustomListException>()),
    );
    await expectLater(
      lists.addTitle(
        owner,
        list.id,
        _title(url: 'https://animewitcher.com/watch/unsafe%2Fpath'),
      ),
      throwsA(isA<CustomListException>()),
    );
    expect(
      memory.text[owner.storageKey],
      isNot(contains('fictional-private-header')),
    );
    expect(
      memory.text[owner.storageKey],
      isNot(contains('fictional-metadata')),
    );
    expect(memory.writeKeys, [owner.storageKey, owner.storageKey]);

    final reopened = _container(memory);
    final freshOwner = CustomLibraryScope.native(uid: 'fixture-owner');
    _use(reopened, freshOwner);
    final restored = (await reopened.read(customListsProvider.future)).single;
    expect(restored.id, list.id);
    expect(restored.name, 'عطلة الأسبوع');
    expect(restored.description, 'مختارات');
    expect(restored.cover, CustomListCover.preset(4));
    expect(restored.coverUrl, isNull);
    expect(restored.items.map((row) => row.contentType), [
      MultimediaContentType.anime,
    ]);
    expect(restored.items.map((row) => row.url), [
      'https://animewitcher.com/watch/shared',
    ]);
    expect(restored.items.length, 1);
    expect(() => restored.items.clear(), throwsUnsupportedError);
    expect(restored.containsTitle(alias), isTrue);
    expect(
      restored.items.every(
        (item) => item.headers == null && item.streams == null,
      ),
      isTrue,
    );
    expect(memory.text['existing-built-in-library'], 'unchanged');
  });

  test(
    'Custom lists reject stale confirmation and remove only the named title',
    () async {
      final memory = _Memory();
      final c = _container(memory);
      final owner = CustomLibraryScope.native();
      _use(c, owner);
      final lists = c.read(customListsProvider.notifier);
      await expectLater(
        lists.createList(owner, name: '  ', description: ''),
        throwsA(isA<CustomListException>()),
      );
      final list = await lists.createList(
        owner,
        name: 'قائمتي',
        description: '',
      );
      final other = await lists.createList(
        owner,
        name: 'أخرى',
        description: '',
      );
      final title = _title();
      expect(await lists.addTitle(owner, list.id, title), isTrue);
      expect(await lists.addTitle(owner, other.id, title), isTrue);
      await lists.updateList(
        owner,
        list.id,
        name: 'اسم جديد',
        description: 'وصف جديد',
      );
      await expectLater(
        lists.deleteList(owner, list.id, confirmedName: list.name),
        throwsA(isA<CustomListException>()),
      );
      expect(await lists.removeTitle(owner, list.id, title), isTrue);
      final rows = await c.read(customListsProvider.future);
      expect(customListById(rows, list.id)!.items, isEmpty);
      expect(customListById(rows, list.id)!.name, 'اسم جديد');
      expect(customListById(rows, other.id)!.items.single.url, title.url);
      await lists.deleteList(owner, list.id, confirmedName: 'اسم جديد');
      expect((await c.read(customListsProvider.future)).single.id, other.id);
      expect(memory.text['existing-built-in-library'], 'unchanged');
    },
  );

  test('Custom lists isolate owners and reject queued edits after ownership changes', () async {
    final memory = _Memory();
    final c = _container(memory);
    final a = CustomLibraryScope.native(uid: 'fixture-owner-A');
    final b = CustomLibraryScope.native(uid: 'fixture-owner-B');
    final guest = CustomLibraryScope.native();
    _use(c, guest);
    final lists = c.read(customListsProvider.notifier);
    await lists.createList(guest, name: 'محلي للضيف', description: '');
    _use(c, a);
    expect(await c.read(customListsProvider.future), isEmpty);
    memory.writeEntered = Completer<void>();
    memory.holdWrite = Completer<void>();
    final alreadyWriting = lists.createList(
      a,
      name: 'مؤكدة قبل التبديل',
      description: '',
    );
    final firstGuard = expectLater(
      alreadyWriting,
      throwsA(isA<CustomListException>()),
    );
    await memory.writeEntered!.future;
    final queued = lists.createList(a, name: 'لم تبدأ', description: '');
    final queuedGuard = expectLater(
      queued,
      throwsA(isA<CustomListException>()),
    );
    _use(c, b);
    expect(await c.read(customListsProvider.future), isEmpty);
    // The disk operation that had already begun may finish only against its
    // original namespace. The still-queued stale edit must never start.
    memory.holdWrite!.complete();
    await Future.wait([firstGuard, queuedGuard]);
    memory.writeEntered = null;
    memory.holdWrite = null;
    expect(memory.writeKeys, [guest.storageKey, a.storageKey]);
    final bLists = c.read(customListsProvider.notifier);
    await bLists.createList(b, name: 'حساب آخر', description: '');
    expect((await c.read(customListsProvider.future)).single.name, 'حساب آخر');
    _use(c, null);
    expect(await c.read(customListsProvider.future), isEmpty);
    final returned = CustomLibraryScope.native(uid: 'fixture-owner-A');
    _use(c, returned);
    expect(
      (await c.read(customListsProvider.future)).single.name,
      'مؤكدة قبل التبديل',
    );
    await expectLater(
      c
          .read(customListsProvider.notifier)
          .createList(a, name: 'طلب من جلسة قديمة', description: ''),
      throwsA(isA<CustomListException>()),
    );
    _use(c, guest);
    expect(
      (await c.read(customListsProvider.future)).single.name,
      'محلي للضيف',
    );
  });

  test('Custom lists never overwrite an unreadable local payload', () async {
    final memory = _Memory();
    final owner = CustomLibraryScope.native();
    const unreadable = '{"version":4,"lists":[{"kept":"fixture"}]}';
    memory.text[owner.storageKey] = unreadable;
    final c = _container(memory);
    _use(c, owner);
    await expectLater(
      c.read(customListsProvider.future),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      c
          .read(customListsProvider.notifier)
          .createList(owner, name: 'قائمة', description: ''),
      throwsA(isA<FormatException>()),
    );
    expect(memory.text[owner.storageKey], unreadable);
    expect(memory.writeKeys, isEmpty);
  });

  test('Custom lists sync covers and anime mutations with remote server and reset poster cover on removal', () async {
    final memory = _Memory();
    final remote = _FakeRemote([
      CustomLibraryList(
        id: 'remote-list-1',
        name: 'قائمة السيرفر',
        description: 'من أندرويد',
        cover: CustomListCover.preset(17),
      ),
    ]);
    final owner = CustomLibraryScope.native(
      uid: 'synced-owner',
      remote: remote,
    );
    final c = _container(memory);
    _use(c, owner);
    await c.read(customListsProvider.notifier).refreshFromServer(owner);
    final loaded = await c.read(customListsProvider.future);
    expect(loaded.single.id, 'remote-list-1');
    expect(loaded.single.cover, CustomListCover.preset(17));
    expect(loaded.single.cover.preset.isGradient, isTrue);

    final notifier = c.read(customListsProvider.notifier);
    final created = await notifier.createList(
      owner,
      name: 'أكشن',
      description: 'حماس',
      cover: CustomListCover.preset(2),
    );
    expect(remote.created.single.id, created.id);
    expect(remote.created.single.cover.toFirestoreMap(), {'style': 2});

    final anime = _title();
    expect(await notifier.addTitle(owner, created.id, anime), isTrue);
    expect(remote.addedAnime.single.$1, created.id);
    expect(
      remote.addedAnime.single.$2.url,
      'https://animewitcher.com/watch/shared',
    );

    final posterCover = CustomListCover.poster(
      animeId: 'shared',
      posterUrl: 'https://artwork.invalid/public-fixture.jpg',
    );
    expect(posterCover.toFirestoreMap(), {
      'anime_id': 'shared',
      'poster_uri': 'https://artwork.invalid/public-fixture.jpg',
    });
    await notifier.updateCover(owner, created.id, posterCover);
    expect(remote.covers.single, (created.id, posterCover));
    expect(remote.updated, isEmpty);
    expect(
      customListById(
        await c.read(customListsProvider.future),
        created.id,
      )!.cover,
      posterCover,
    );

    // Removing the anime used as cover resets the cover back to preset 0.
    expect(await notifier.removeTitle(owner, created.id, anime), isTrue);
    expect(remote.removedAnime.single, (created.id, 'shared', true));
    expect(
      customListById(
        await c.read(customListsProvider.future),
        created.id,
      )!.cover,
      CustomListCover.defaultCover,
    );

    await notifier.deleteList(owner, created.id, confirmedName: 'أكشن');
    expect(remote.deletedIds, [created.id]);
  });

  test(
    'separate metadata and cover edits do not clobber or roll back each other',
    () async {
      final memory = _Memory();
      final remote = _FakeRemote([
        CustomLibraryList(
          id: 'list',
          name: 'Before',
          description: 'Original notes',
          cover: CustomListCover.preset(17),
        ),
      ]);
      final owner = CustomLibraryScope.native(
        uid: 'isolated-owner',
        remote: remote,
      );
      final c = _container(memory);
      _use(c, owner);
      final notifier = c.read(customListsProvider.notifier);
      await notifier.refreshFromServer(owner);
      Future<CustomLibraryList> current() async =>
          (await c.read(customListsProvider.future)).single;

      final initial = await current();
      await Future.wait<void>([
        notifier.updateList(owner, 'list', name: 'After', description: ''),
        notifier.updateCover(owner, 'list', CustomListCover.preset(3)),
      ]);
      expect(remote.updated, [(id: 'list', name: 'After', description: '')]);
      expect(remote.covers, [('list', CustomListCover.preset(3))]);
      expect((await current()).name, 'After');
      expect((await current()).description, isEmpty);
      expect((await current()).cover, CustomListCover.preset(3));

      final successfulWrites = memory.writeKeys.length;
      remote.rejectCover = true;
      await expectLater(
        notifier.updateCover(owner, 'list', initial.cover),
        throwsA(isA<CustomListException>()),
      );
      remote.rejectMetadata = true;
      await expectLater(
        notifier.updateList(
          owner,
          'list',
          name: 'Not Saved',
          description: 'Not Saved',
        ),
        throwsA(isA<CustomListException>()),
      );
      expect(memory.writeKeys, hasLength(successfulWrites));
      expect((await current()).name, 'After');
      expect((await current()).description, isEmpty);
      expect((await current()).cover, CustomListCover.preset(3));

      remote.rejectCover = false;
      await notifier.updateCover(owner, 'list', initial.cover);
      expect((await current()).cover, initial.cover);
      expect((await current()).name, 'After');
      expect(memory.writeKeys, hasLength(successfulWrites + 1));
    },
  );

  test(
    'cover update rejects a poster removed while its chooser was open',
    () async {
      final memory = _Memory();
      final remote = _FakeRemote([
        CustomLibraryList(
          id: 'list',
          name: 'List',
          description: '',
          items: [_title()],
        ),
      ]);
      final owner = CustomLibraryScope.native(
        uid: 'isolated-owner',
        remote: remote,
      );
      final c = _container(memory);
      _use(c, owner);
      final notifier = c.read(customListsProvider.notifier);
      await notifier.refreshFromServer(owner);
      final cover = CustomListCover.poster(
        animeId: 'shared',
        posterUrl: 'https://artwork.invalid/public-fixture.jpg',
      );
      await notifier.removeTitle(owner, 'list', _title());
      await expectLater(
        notifier.updateCover(owner, 'list', cover),
        throwsA(isA<CustomListException>()),
      );
      expect(remote.covers, isEmpty);
      expect(
        (await c.read(customListsProvider.future)).single.cover,
        CustomListCover.defaultCover,
      );
    },
  );

  test('CustomListCover supports all 24 Android v1.5.1 presets and Firestore roundtrip', () {
    expect(CustomListCover.presets.length, 24);
    expect(CustomListCover.pickerOrder.toSet().length, 24);
    for (var style = 0; style < 24; style++) {
      final cover = CustomListCover.preset(style);
      final parsed = CustomListCover.fromFirestore(cover.toFirestoreMap());
      expect(parsed, cover);
      expect(parsed.preset.isGradient, style >= 16);
    }
    final poster = CustomListCover.fromFirestore(const {
      'anime_id': 'one-piece',
      'poster_uri': 'https://cdn.invalid/op.jpg',
    });
    expect(poster.isPoster, isTrue);
    expect(poster.animeId, 'one-piece');
    expect(poster.posterUrl, 'https://cdn.invalid/op.jpg');
  });
}

final class _FakeRemote implements CustomListsRemote {
  _FakeRemote(this.remoteLists);

  final List<CustomLibraryList> remoteLists;
  final created = <CustomLibraryList>[];
  final updated = <({String id, String? name, String? description})>[];
  final covers = <(String, CustomListCover)>[];
  bool rejectMetadata = false;
  bool rejectCover = false;
  final deletedIds = <String>[];
  final addedAnime = <(String, MultimediaItem)>[];
  final removedAnime = <(String, String, bool)>[];

  @override
  Future<List<CustomLibraryList>> loadLists() async => remoteLists;

  @override
  Future<void> createList(CustomLibraryList list) async {
    created.add(list);
  }

  @override
  Future<void> updateList(
    String id, {
    String? name,
    String? description,
  }) async {
    updated.add((id: id, name: name, description: description));
    if (rejectMetadata) throw StateError('Mock metadata request rejected');
  }

  @override
  Future<void> updateCover(String id, CustomListCover cover) async {
    covers.add((id, cover));
    if (rejectCover) throw StateError('Mock cover request rejected');
  }

  @override
  Future<void> deleteList(String id) async {
    deletedIds.add(id);
  }

  @override
  Future<void> addAnime(String id, MultimediaItem item) async {
    addedAnime.add((id, item));
  }

  @override
  Future<void> removeAnime(
    String id,
    String animeId, {
    bool resetCoverToDefault = false,
  }) async {
    removedAnime.add((id, animeId, resetCoverToDefault));
  }
}
