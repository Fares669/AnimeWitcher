import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_watching_shelf_cache.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

class _Storage extends MemoryStorageService {
  Completer<String>? shelfWrite;

  @override
  Future<void> setString(String key, String? value) async {
    await super.setString(key, value);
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
    expect(saved['schema'], 2);
    expect(saved['complete'], isTrue);
    final reopened = AnimeWitcherWatchingShelfCache(fixture.account, fixture.storage);
    addTearDown(reopened.dispose);
    await reopened.ensureSnapshot();
    expect(reopened.cards.single.title, 'recovered');
    expect(fixture.firestore.requests, hasLength(1));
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
    oldHeld.complete();
    await old;
    expect(fixture.cache.cards.single.title, 'new-private');
  });
}
