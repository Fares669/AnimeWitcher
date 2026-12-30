import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_watching_shelf_cache.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/domain/entity/native_upcoming_airing.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

class _Storage extends MemoryStorageService {
  Completer<String>? shelfWrite;
  Completer<void>? holdShelfWrite;
  Completer<void>? shelfWriteStarted;
  void Function(String, String?)? afterShelfWrite;

  @override
  Future<void> setString(String key, String? value) async {
    final isShelf = key.startsWith('native_watching_shelf_v1:');
    final held = holdShelfWrite;
    if (isShelf && held != null) {
      holdShelfWrite = null;
      shelfWriteStarted?.complete();
      await held.future;
    }
    await super.setString(key, value);
    if (isShelf) afterShelfWrite?.call(key, value);
    final observer = shelfWrite;
    if (observer != null && !observer.isCompleted &&
        key.startsWith('native_watching_shelf_v1:') && value != null) {
      observer.complete(key);
    }
  }

  @override
  bool isHighQualityPostersEnabled() => false;

  @override
  List<MultimediaItem> getLibraryItems({String? category}) => [];
}

class _Tokens extends SecureTokenStorage {
  _Tokens(super.legacy);

  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  void seed(String owner) {
    values['animewitcher_account_session_v1'] = jsonEncode(
      AnimeWitcherSession(
        uid: 'uid-$owner',
        idToken: 'fixture-$owner',
        refreshToken: 'offline-only',
        expiresAt: DateTime.utc(2099),
        signInMethod: AnimeWitcherSignInMethod.email,
      ).toJson(),
    );
    values['animewitcher_account_profile_v1'] = jsonEncode(
      AnimeWitcherProfile(
        documentId: 'profile-$owner',
        uid: 'uid-$owner',
        signInMethod: AnimeWitcherSignInMethod.email,
      ).toJson(),
    );
  }
}

class _Firestore extends FirestoreRestClient {
  final rows = <String, List<String>>{};
  final requests = <(String, String?)>[];
  Completer<void>? hold;
  bool failCount = false;
  bool failAppend = false;
  bool rejectUnmapped = false;
  bool denyMembership = false;

  @override
  Future<List<FirestoreDocument>> queryLibraryDocumentsPage(
    String path,
    String token, {
    String? type,
    FirestoreDocument? startAfter,
    int limit = 30,
  }) async {
    expect(type, 'watching');
    expect(limit, 30);
    final profile = path.split('/')[1];
    expect(token, 'fixture-${profile.split('-').last}');
    requests.add((profile, startAfter?.id));
    if (denyMembership) {
      throw const AnimeWitcherAccountException('permission-denied', 'fixture denial');
    }
    if (failAppend && startAfter != null) throw StateError('offline append');
    final ids = List.of(rows[profile] ?? const <String>[]);
    final wait = hold;
    if (wait != null) await wait.future;
    final offset = startAfter == null ? 0 : ids.indexOf(startAfter.id) + 1;
    return [
      for (final id in ids.skip(offset).take(limit))
        FirestoreDocument(
          id: id,
          path: '$path/$id',
          fields: {
            'type': 'watching',
            'date': DateTime.utc(2026, 12, 29),
            if (!rejectUnmapped || id != 'unmapped') 'name': id,
            if (!rejectUnmapped || id != 'unmapped')
              'image': 'https://art.fixture.invalid/$id.png',
          },
        ),
    ];
  }

  @override
  Future<int> countLibraryDocuments(
    String path,
    String token, {
    String? type,
  }) async {
    if (failCount) throw StateError('aggregate temporarily unavailable');
    return rows[path.split('/')[1]]?.length ?? 0;
  }

  @override
  Future<Map<String, Map<String, dynamic>>> fetchCatalogLibraryFields(
    List<String> ids,
    String token, {
    required bool manga,
  }) async => {};
}

class _Fixture {
  final storage = _Storage();
  final firestore = _Firestore();
  late final tokens = _Tokens(storage);
  late final account = AnimeWitcherAccountService(
    storage: storage,
    secureStorage: tokens,
    firestore: firestore,
  );
  late final cache = AnimeWitcherWatchingShelfCache(account, storage);

  Future<void> signIn(String owner) async {
    tokens.seed(owner);
    await account.restoreCachedSession();
  }
}

void main() {
  test('unchanged active shelf reuses detached projections, never another owner', () async {
    final fixture = _Fixture();
    addTearDown(fixture.cache.dispose);
    await fixture.signIn('a');
    fixture.firestore.rows['profile-a'] = [
      for (var i = 1; i <= 45; i++) 'title-$i',
    ];
    fixture.firestore.rows['profile-b'] = ['private-b'];
    await fixture.cache.ensureSnapshot();
    final ownerA = fixture.account.animeLibrarySessionIdentity!;
    final now = DateTime.now();
    final original = _record(now.subtract(const Duration(seconds: 2)));
    fixture.cache.rememberAiring(ownerA, {
      for (var i = 1; i <= 45; i++) 'title-$i': original,
    });
    final cards = fixture.cache.cards;
    final airing = fixture.cache.airingRecords;
    expect(cards, hasLength(45));
    expect(airing, hasLength(45));
    final cardReads = Set<List<MultimediaItem>>.identity()..add(cards);
    final timingReads = Set<Map<String, NativeUpcomingAiringRecord>>.identity()..add(airing);
    for (var i = 0; i < 30; i++) {
      cardReads.add(fixture.cache.cards);
      timingReads.add(fixture.cache.airingRecords);
    }
    expect(cardReads, hasLength(1));
    expect(timingReads, hasLength(1));
    expect(() => cards.clear(), throwsUnsupportedError);
    expect(() => airing.clear(), throwsUnsupportedError);

    fixture.cache.rememberAiring(ownerA, {'title-1': original});
    expect(fixture.cache.cards, same(cards));
    expect(fixture.cache.airingRecords, same(airing));
    fixture.cache.applyCategory(
      owner: ownerA,
      url: 'https://animewitcher.com/watch/not-member',
      category: null,
    );
    expect(fixture.cache.cards, same(cards));
    expect(fixture.cache.airingRecords, same(airing));
    final revised = _record(now);
    late List<MultimediaItem> observedCards;
    late Map<String, NativeUpcomingAiringRecord> observedAiring;
    void observe() {
      observedCards = fixture.cache.cards;
      observedAiring = fixture.cache.airingRecords;
    }
    fixture.cache.addListener(observe);
    fixture.cache.rememberAiring(ownerA, {'title-1': revised});
    final revisedAiring = fixture.cache.airingRecords;
    fixture.cache.removeListener(observe);
    expect(observedCards, same(cards));
    expect(observedAiring, same(revisedAiring));
    expect(fixture.cache.cards, same(cards));
    expect(revisedAiring, isNot(same(airing)));
    expect(revisedAiring['title-1'], revised);
    expect(airing['title-1'], original);
    fixture.cache.addListener(observe);
    fixture.cache.applyCategory(
      owner: ownerA,
      url: 'https://animewitcher.com/watch/title-1',
      category: LibraryCategory.completed,
    );
    final removedCards = fixture.cache.cards;
    final removedAiring = fixture.cache.airingRecords;
    fixture.cache.removeListener(observe);
    expect(observedCards, same(removedCards));
    expect(observedAiring, same(removedAiring));
    expect(removedCards, hasLength(44));
    expect(removedAiring, hasLength(44));
    expect(removedCards, isNot(same(cards)));
    expect(removedAiring.containsKey('title-1'), isFalse);
    expect(cards, hasLength(45));
    expect(revisedAiring['title-1'], revised);

    await fixture.signIn('b');
    // Owner guard runs even before a consumer calls restore/activate.
    expect(fixture.cache.cards, isEmpty);
    expect(fixture.cache.airingRecords, isEmpty);
    fixture.cache.restoreLocalSnapshot();
    await fixture.cache.ensureSnapshot();
    final ownerB = fixture.account.animeLibrarySessionIdentity!;
    fixture.cache.rememberAiring(ownerB, {'private-b': original});
    final bCards = fixture.cache.cards;
    final bAiring = fixture.cache.airingRecords;
    expect(bCards.single.title, 'private-b');
    expect(bAiring, {'private-b': original});
    fixture.cache.rememberAiring(ownerA, {'private-b': revised});
    fixture.cache.applyCategory(
      owner: ownerA,
      url: 'https://animewitcher.com/watch/private-b',
      category: null,
    );
    expect(fixture.cache.cards, same(bCards));
    expect(fixture.cache.airingRecords, same(bAiring));
    fixture.firestore.denyMembership = true;
    await expectLater(fixture.cache.readPage(), throwsA(isA<AnimeWitcherAccountException>()));
    expect(fixture.cache.cards, isEmpty);
    expect(fixture.cache.airingRecords, isEmpty);
    expect(bCards.single.title, 'private-b');
    expect(bAiring, {'private-b': original});

    await fixture.signIn('a');
    fixture.cache.restoreLocalSnapshot();
    expect(fixture.cache.cards, hasLength(44));
    expect(fixture.cache.airingRecords, hasLength(44));
    expect(fixture.cache.airingRecords.containsKey('private-b'), isFalse);
    expect(fixture.cache.airingRecords.containsKey('title-1'), isFalse);
    expect(fixture.cache.cards.map((item) => item.url),
        removedCards.map((item) => item.url));
  });

  test('fills beyond 30 even when aggregate is unavailable, then reuses disk', () async {
    final fixture = _Fixture();
    addTearDown(fixture.cache.dispose);
    await fixture.signIn('a');
    fixture.firestore
      ..failCount = true
      ..rows['profile-a'] = [for (var n = 1; n <= 31; n++) 'title-$n'];

    await fixture.cache.ensureSnapshot();
    expect(fixture.cache.cards.last.title, 'title-31');
    expect(fixture.cache.hasCompleteSnapshot, isTrue);
    expect(fixture.firestore.requests, [
      ('profile-a', null),
      ('profile-a', 'title-30'),
    ]);
    await fixture.cache.ensureSnapshot();
    final reopened = AnimeWitcherWatchingShelfCache(fixture.account, fixture.storage);
    addTearDown(reopened.dispose);
    await reopened.ensureSnapshot();
    expect(reopened.cards.last.title, 'title-31');
    expect(fixture.firestore.requests, hasLength(2));

    // The same entry point used by the actual Watching grid refreshes the
    // cache. A Home revisit never triggers another membership request.
    fixture.firestore.rows['profile-a'] = ['server-replacement'];
    await reopened.readPage();
    await reopened.ensureSnapshot();
    expect(reopened.cards.single.title, 'server-replacement');
    expect(fixture.firestore.requests, hasLength(3));
  });

  test('migrates an old empty snapshot once and keeps the recovered membership', () async {
    final fixture = _Fixture();
    addTearDown(fixture.cache.dispose);
    await fixture.signIn('a');
    final scope = base64Url.encode(utf8.encode(jsonEncode([
      fixture.account.accountUid, fixture.account.snapshot.profile?.documentId,
    ])));
    final key = 'native_watching_shelf_v1:$scope';
    await fixture.storage.setString(key, jsonEncode({
      'hasSnapshot': true, 'complete': true, 'truncated': false, 'cards': [],
    }));
    final persisted = fixture.storage.shelfWrite = Completer<String>();
    fixture.firestore.rows['profile-a'] = ['recovered'];
    await fixture.cache.ensureSnapshot();
    expect(fixture.cache.cards.single.title, 'recovered');
    expect(fixture.cache.hasCompleteSnapshot, isTrue);
    // The cache persists asynchronously so Home can paint immediately. Await
    // the observed write, not an arbitrary delay, before simulating a restart.
    expect(await persisted.future.timeout(const Duration(seconds: 2)), key);
    final saved = jsonDecode(fixture.storage.getString(key)!) as Map;
    expect(saved['schema'], 3);
    expect(saved['complete'], isTrue);
    final reopened = AnimeWitcherWatchingShelfCache(fixture.account, fixture.storage);
    addTearDown(reopened.dispose);
    await reopened.ensureSnapshot();
    expect(reopened.cards.single.title, 'recovered');
    expect(fixture.firestore.requests, hasLength(1));
  });

  test('schema 2 membership hydrates synchronously without another library read', () async {
    final fixture = _Fixture();
    addTearDown(fixture.cache.dispose);
    await fixture.signIn('a');
    final scope = base64Url.encode(utf8.encode(jsonEncode([
      fixture.account.accountUid, fixture.account.snapshot.profile?.documentId,
    ])));
    final key = 'native_watching_shelf_v1:$scope';
    await fixture.storage.setString(key, jsonEncode({
      'schema': 2, 'hasSnapshot': true, 'complete': true, 'truncated': false,
      'cards': [
        MultimediaItem(
          url: 'https://animewitcher.com/watch/old',
          title: 'old',
          posterUrl: '',
          provider: AnimeWitcherAccountService.animeWitcherProvider,
          contentType: MultimediaContentType.anime,
        ).toJson(),
      ],
    }));
    fixture.cache.restoreLocalSnapshot();
    expect(fixture.cache.cards.single.title, 'old');
    expect(fixture.cache.airingRecords, isEmpty);
    expect(fixture.cache.hasCompleteSnapshot, isTrue);
    await fixture.cache.ensureSnapshot();
    expect(fixture.firestore.requests, isEmpty);
  });

  test('pending disk writes never restore removed membership or another account', () async {
    final fixture = _Fixture();
    addTearDown(fixture.cache.dispose);
    await fixture.signIn('a');
    fixture.firestore.rows['profile-a'] = ['private-a'];
    final firstWrite = fixture.storage.shelfWrite = Completer<String>();
    await fixture.cache.ensureSnapshot();
    final key = await firstWrite.future.timeout(const Duration(seconds: 2));
    final owner = fixture.account.animeLibrarySessionIdentity!;
    final held = fixture.storage.holdShelfWrite = Completer<void>();
    final started = fixture.storage.shelfWriteStarted = Completer<void>();
    final record = _record(DateTime.now());
    fixture.cache.rememberAiring(owner, {'private-a': record});
    await started.future.timeout(const Duration(seconds: 2));

    // A newer removal is queued behind a held older write.
    final newest = Completer<void>();
    fixture.storage.afterShelfWrite = (writtenKey, encoded) {
      if (writtenKey == key && encoded != null &&
          (jsonDecode(encoded)['cards'] as List).isEmpty && !newest.isCompleted) {
        newest.complete();
      }
    };
    fixture.cache.applyCategory(
      owner: owner,
      url: 'https://animewitcher.com/watch/private-a',
      category: LibraryCategory.completed,
    );
    expect(fixture.cache.cards, isEmpty);
    expect(fixture.cache.airingRecords, isEmpty);

    await fixture.signIn('b');
    fixture.cache.restoreLocalSnapshot();
    expect(fixture.cache.cards, isEmpty);
    expect(fixture.cache.airingRecords, isEmpty);
    await fixture.signIn('a');
    final reopened = AnimeWitcherWatchingShelfCache(fixture.account, fixture.storage);
    addTearDown(reopened.dispose);
    reopened.restoreLocalSnapshot();
    expect(reopened.cards, isEmpty);
    expect(reopened.airingRecords, isEmpty);
    expect(reopened.hasCompleteSnapshot, isTrue);
    await reopened.ensureSnapshot();
    expect(fixture.firestore.requests, hasLength(1));
    held.complete();
    await newest.future.timeout(const Duration(seconds: 2));
    final saved = jsonDecode(fixture.storage.getString(key)!) as Map;
    expect(saved['cards'], isEmpty);
    expect(saved['airing'], isEmpty);
  });

  test('persisted timing restores only its own account and membership denials clear it', () async {
    final fixture = _Fixture();
    addTearDown(fixture.cache.dispose);
    await fixture.signIn('a');
    fixture.firestore.rows['profile-a'] = ['one'];
    fixture.firestore.rows['profile-b'] = ['two'];
    final first = fixture.storage.shelfWrite = Completer<String>();
    await fixture.cache.ensureSnapshot();
    final key = await first.future.timeout(const Duration(seconds: 2));
    final owner = fixture.account.animeLibrarySessionIdentity!;
    final timing = _record(DateTime.now());
    final written = fixture.storage.shelfWrite = Completer<String>();
    fixture.cache.rememberAiring(owner, {'one': timing, 'not-member': timing});
    expect(await written.future.timeout(const Duration(seconds: 2)), key);
    expect(fixture.cache.airingRecords, {'one': timing});

    // A different StorageService simulates an actual process restart.
    final diskCopy = _Storage()..settings.addAll(fixture.storage.settings);
    final restarted = AnimeWitcherWatchingShelfCache(fixture.account, diskCopy);
    addTearDown(restarted.dispose);
    restarted.restoreLocalSnapshot();
    expect(restarted.cards.single.title, 'one');
    expect(restarted.airingRecords, {'one': timing});
    await fixture.signIn('b');
    restarted.restoreLocalSnapshot();
    expect(restarted.cards, isEmpty);
    expect(restarted.airingRecords, isEmpty);
    await fixture.signIn('a');
    restarted.restoreLocalSnapshot();
    expect(restarted.airingRecords, {'one': timing});
    fixture.firestore.denyMembership = true;
    await expectLater(restarted.readPage(), throwsA(isA<AnimeWitcherAccountException>()));
    expect(restarted.cards, isEmpty);
    expect(restarted.airingRecords, isEmpty);
    expect(restarted.hasCompleteSnapshot, isFalse);
  });

  test('an incomplete or failed append does not become an empty success', () async {
    final fixture = _Fixture();
    addTearDown(fixture.cache.dispose);
    await fixture.signIn('a');
    fixture.firestore
      ..failAppend = true
      ..rows['profile-a'] = [for (var n = 1; n <= 31; n++) 'title-$n'];
    await fixture.cache.ensureSnapshot();
    expect(fixture.cache.cards, hasLength(30));
    expect(fixture.cache.hasCompleteSnapshot, isFalse);
    await fixture.cache.ensureSnapshot();
    expect(fixture.firestore.requests, hasLength(2));

    fixture.firestore.failAppend = false;
    await fixture.cache.ensureSnapshot(retry: true);
    expect(fixture.cache.cards.last.title, 'title-31');
    expect(fixture.cache.hasCompleteSnapshot, isTrue);
    expect(fixture.firestore.requests, hasLength(3));

    fixture.firestore
      ..rejectUnmapped = true
      ..rows['profile-a'] = ['unmapped'];
    await fixture.cache.readPage();
    expect(fixture.cache.cards, isEmpty);
    expect(fixture.cache.hasCompleteSnapshot, isFalse);
  });

  test('optimistic list changes win over a read that started before the edit', () async {
    final fixture = _Fixture();
    addTearDown(fixture.cache.dispose);
    await fixture.signIn('a');
    fixture.firestore.rows['profile-a'] = ['removed'];
    await fixture.cache.ensureSnapshot();

    final held = Completer<void>();
    fixture.firestore.hold = held;
    final refreshing = fixture.cache.readPage();
    final sharedRefresh = fixture.cache.readPage();
    expect(identical(refreshing, sharedRefresh), isTrue);
    final owner = fixture.account.animeLibrarySessionIdentity;
    fixture.cache.applyCategory(
      owner: owner,
      url: fixture.cache.cards.single.url,
      category: null,
    );
    final newItem = MultimediaItem(
      title: 'Added',
      url: 'https://animewitcher.com/watch/added',
      posterUrl: '',
      provider: AnimeWitcherAccountService.animeWitcherProvider,
      contentType: MultimediaContentType.anime,
      episodeBadge: 'الحلقة 44',
      headers: {'Authorization': 'private'},
    );
    fixture.cache.applyCategory(
      owner: owner,
      url: newItem.url,
      item: newItem,
      category: LibraryCategory.watching,
    );
    expect(fixture.cache.cards.single.title, 'Added');
    held.complete();
    await refreshing;
    expect(fixture.cache.cards.single.title, 'Added');
    expect(fixture.cache.cards.single.episodeBadge, isNull);
    expect(fixture.cache.cards.single.headers, isNull);
    expect(fixture.firestore.requests, hasLength(2));
  });

  test('account switch never publishes the previous owner’s pending cards', () async {
    final fixture = _Fixture();
    addTearDown(fixture.cache.dispose);
    await fixture.signIn('a');
    fixture.firestore.rows['profile-a'] = ['old-private'];
    fixture.firestore.rows['profile-b'] = ['new-private'];
    final oldHeld = Completer<void>();
    fixture.firestore.hold = oldHeld;
    final old = fixture.cache.ensureSnapshot();
    await Future<void>.delayed(Duration.zero);
    await fixture.signIn('b');
    expect(fixture.cache.cards, isEmpty);
    fixture.firestore.hold = null;
    await fixture.cache.ensureSnapshot();
    expect(fixture.cache.cards.single.title, 'new-private');
    final currentCards = fixture.cache.cards;
    final currentAiring = fixture.cache.airingRecords;
    oldHeld.complete();
    await old;
    expect(fixture.cache.cards.single.title, 'new-private');
    expect(fixture.cache.cards, same(currentCards));
    expect(fixture.cache.airingRecords, same(currentAiring));
  });
}

NativeUpcomingAiringRecord _record(DateTime now) => (
  unixTime: now.add(const Duration(hours: 3)).millisecondsSinceEpoch ~/ 1000,
  ecchi: false,
  denied: false,
  observedAtMs: now.millisecondsSinceEpoch,
  expiresAtMs: now.add(const Duration(minutes: 20)).millisecondsSinceEpoch,
);
