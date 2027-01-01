import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/anime3rb_account_models.dart';
import 'package:animewitcher/core/account/anime3rb_account_service.dart';
import 'package:animewitcher/core/account/anime3rb_livewire.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_provider.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_transport.dart';
import 'package:animewitcher/core/storage/anime3rb_library_service.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/details/presentation/details_ratings.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_ratings_row.dart';
import 'package:animewitcher/features/settings/presentation/widgets/anime3rb_account_section.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../support/memory_storage_service.dart';

class _FakeAccountBackend implements Anime3rbAccountBackend {
  Anime3rbProfile profile = const Anime3rbProfile(
    accountId: '99',
    userSlug: 'tester',
    displayName: 'Tester',
  );

  @override
  Future<Anime3rbProfile?> fetchProfile(String sessionCookie) async =>
      sessionCookie.trim().isEmpty ? null : profile;

  @override
  Future<List<Anime3rbNotificationItem>> fetchNotifications(
    String sessionCookie,
  ) async => const <Anime3rbNotificationItem>[];

  @override
  Future<({bool blocked, String? blockedMessage, List<Anime3rbReportIssueOption> issues, List<Anime3rbReportScopeOption> scopes})>
  fetchReportForm({
    required String sessionCookie,
    required Uri episodeUri,
  }) async => const (
    issues: <Anime3rbReportIssueOption>[],
    scopes: Anime3rbReportScopeOption.defaults,
    blocked: false,
    blockedMessage: null,
  );

  @override
  Future<void> logoutOtherBrowserSessions({
    required String sessionCookie,
    required String password,
  }) async {}

  @override
  Future<void> markNotificationsRead(String sessionCookie) async {}

  @override
  Future<void> signOut(String sessionCookie) async {}

  @override
  Future<void> submitEpisodeReport({
    required String sessionCookie,
    required Uri episodeUri,
    required int issueId,
    required String scope,
    String? videosNumbers,
    String message = '',
  }) async {}

  @override
  Future<void> updatePassword({
    required String sessionCookie,
    required String currentPassword,
    required String password,
    required String passwordConfirmation,
  }) async {}

  @override
  Future<Anime3rbProfile> updateProfile({
    required String sessionCookie,
    required String displayName,
    required String email,
  }) async => profile.copyWith(displayName: displayName, email: email);
}

class _LivewireStubTransport implements Anime3rbTransport {
  final List<({Uri uri, Map<String, dynamic> payload})> livewirePosts = [];
  String? currentList;
  int? currentRate;
  bool failNextPostTransient = false;
  bool failNextPostPermanent = false;

  static final _itemCard = '''
    <div class="title-card" data-title="one-piece" data-list="watching" data-rate="9">
      <a href="https://anime3rb.com/titles/one-piece">
        <img src="https://images.anime3rb.com/poster.jpg" alt="One Piece">
        <h2 class="title-name">One Piece</h2>
      </a>
    </div>
  ''';

  @override
  Future<Anime3rbHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
    bool followRedirects = true,
    bool inspectMedia = false,
    CancelToken? cancelToken,
    String operation = 'get',
  }) async {
    if (uri.path == '/titles/tester/watching') {
      return Anime3rbHttpResponse(
        statusCode: 200,
        finalUri: uri,
        body: '<div class="titles-list">$_itemCard</div>',
      );
    }
    if (uri.path == '/titles/tester/ratings') {
      return Anime3rbHttpResponse(
        statusCode: 200,
        finalUri: uri,
        body: '<div class="titles-list">$_itemCard</div>',
      );
    }
    if (uri.path.startsWith('/titles/tester/')) {
      return Anime3rbHttpResponse(
        statusCode: 200,
        finalUri: uri,
        body: '<div class="titles-list"></div>',
      );
    }
    final menuSnap = const HtmlEscape().convert(
      jsonEncode({
        'data': {'classes': ''},
        'memo': {'name': 'title.title-menus'},
      }),
    );
    return Anime3rbHttpResponse(
      statusCode: 200,
      finalUri: uri,
      body: '''
        <html>
          <head><meta name="csrf-token" content="csrf-abc"></head>
          <body>
            <form action="/logout"></form>
            <div class="title-card" data-title="one-piece" ${currentList != null ? 'data-list="$currentList"' : ''} ${currentRate != null ? 'data-rate="$currentRate"' : ''}></div>
            <div wire:name="title.title-menus" wire:snapshot="$menuSnap"></div>
            <script data-update-uri="https://anime3rb.com/livewire-daa1cdb1/update"></script>
          </body>
        </html>
      ''',
    );
  }

  @override
  Future<Anime3rbHttpResponse> post(
    Uri uri, {
    Object? body,
    Map<String, String> headers = const {},
    bool followRedirects = true,
    CancelToken? cancelToken,
    String operation = 'post',
  }) async {
    if (failNextPostTransient) {
      failNextPostTransient = false;
      return const Anime3rbHttpResponse(statusCode: 503, body: 'busy');
    }
    if (failNextPostPermanent) {
      failNextPostPermanent = false;
      return const Anime3rbHttpResponse(
        statusCode: 422,
        body: '{"message":"تقييم غير صالح"}',
      );
    }
    final decoded = jsonDecode(body as String) as Map<String, dynamic>;
    livewirePosts.add((uri: uri, payload: decoded));
    final comps = decoded['components'] as List;
    final calls = (comps.first as Map)['calls'] as List;
    final call = calls.first as Map;
    final method = call['method']?.toString();
    final params = call['params'] as List;
    if (method == 'addToList') {
      currentList = params[1]?.toString();
      return Anime3rbHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'components': [
            {
              'snapshot': '{}',
              'effects': {
                'returns': [
                  {'list': currentList, 'html': ''},
                ],
              },
            },
          ],
        }),
      );
    }
    if (method == 'rate') {
      currentRate = params[1] as int?;
      return Anime3rbHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'components': [
            {
              'snapshot': '{}',
              'effects': {
                'returns': [
                  {'rate': currentRate, 'html': ''},
                ],
              },
            },
          ],
        }),
      );
    }
    return const Anime3rbHttpResponse(statusCode: 404, body: '{}');
  }

  @override
  Future<Anime3rbHttpResponse> put(
    Uri uri, {
    Object? body,
    Map<String, String> headers = const {},
    bool followRedirects = true,
    CancelToken? cancelToken,
    String operation = 'put',
  }) async => const Anime3rbHttpResponse(statusCode: 404, body: '');

  @override
  Future<Anime3rbHttpResponse> delete(
    Uri uri, {
    Object? body,
    Map<String, String> headers = const {},
    bool followRedirects = true,
    CancelToken? cancelToken,
    String operation = 'delete',
  }) async => const Anime3rbHttpResponse(statusCode: 404, body: '');

  @override
  Future<String> fetchHtml(
    Uri uri, {
    Map<String, String> headers = const {},
    CancelToken? cancelToken,
    String operation = 'catalog',
  }) async => (await get(uri, headers: headers)).body;

  @override
  void close({bool force = false}) {}
}

class _MemoryTokenStorage extends SecureTokenStorage {
  _MemoryTokenStorage(super.fallback);

  final Map<String, String> _values = <String, String>{};

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

class _LocalLibraryStorage extends MemoryStorageService {
  final Map<String, String> _witcherCategories = <String, String>{};

  @override
  String? getLibraryItemCategory(String url) => _witcherCategories[url];

  @override
  Future<void> setLibraryItemCategory(String url, String? category) async {
    if (category == null) {
      _witcherCategories.remove(url);
    } else {
      _witcherCategories[url] = category;
    }
  }
}

final class _PointStorage extends StorageService {
  int libraryReads = 0;

  @override
  String? getString(String key) {
    if (key.startsWith('anime3rb_lib_v1:')) libraryReads++;
    return super.getString(key);
  }
}

final class _PendingJournalStorage extends StorageService {
  final reads = <String>[];
  final writes = <String>[];
  bool failNextPendingWrite = false;

  @override
  String? getString(String key) {
    if (key.startsWith('anime3rb_pending_v1:')) reads.add(key);
    return super.getString(key);
  }

  @override
  Future<void> setString(String key, String? value) async {
    final isPending = key.startsWith('anime3rb_pending_v1:');
    if (isPending) {
      if (failNextPendingWrite) {
        failNextPendingWrite = false;
        throw StateError('fixture journal write failed');
      }
    }
    await super.setString(key, value);
    if (isPending) writes.add(key);
  }
}

typedef _PendingRequest = ({
  String cookie,
  String workUrl,
  String field,
  LibraryCategory? category,
  int? rating,
});

final class _PendingJournalBackend implements Anime3rbLibraryBackend {
  final requests = <_PendingRequest>[];
  int unexpectedReads = 0;
  Future<void> Function(_PendingRequest)? onRequest;

  @override
  Future<Anime3rbRemoteShelfSnapshot> fetchLibrary({
    required String sessionCookie,
    required String userSlug,
  }) async {
    unexpectedReads++;
    throw StateError('Unexpected shelf pull during journal retry');
  }

  @override
  Future<({LibraryCategory? category, int? userRating})?> fetchTitleState({
    required String sessionCookie,
    required String workUrl,
  }) async {
    unexpectedReads++;
    throw StateError('Unexpected title pull during journal retry');
  }

  @override
  Future<LibraryCategory?> setCategory({
    required String sessionCookie,
    required String workUrl,
    required LibraryCategory? category,
  }) async {
    final _PendingRequest request = (
      cookie: sessionCookie,
      workUrl: workUrl,
      field: 'category',
      category: category,
      rating: null,
    );
    requests.add(request);
    await onRequest?.call(request);
    return category;
  }

  @override
  Future<int?> setRating({
    required String sessionCookie,
    required String workUrl,
    required int? rating,
  }) async {
    final _PendingRequest request = (
      cookie: sessionCookie,
      workUrl: workUrl,
      field: 'rating',
      category: null,
      rating: rating,
    );
    requests.add(request);
    await onRequest?.call(request);
    return rating;
  }
}

final class _MutatingPendingWorkUrl {
  _MutatingPendingWorkUrl(this.url, this.mutate);

  final String url;
  final void Function() mutate;

  @override
  String toString() {
    mutate();
    return url;
  }
}

// A public/reviver-supplied typed map can be stateful even if every field
// that Episode reads is valid. The old wrapper copy observes its traversal.
final class _ThrowingEpisodeRow extends MapBase<String, dynamic> {
  final _fields = <String, dynamic>{'name': 'Valid', 'url': 'fixture-episode'};
  final failure = StateError('fixture episode map traversal');
  int traversals = 0;

  @override
  dynamic operator [](Object? key) => _fields[key];

  @override
  void operator []=(String key, dynamic value) => _fields[key] = value;

  @override
  Iterable<String> get keys {
    traversals++;
    throw failure;
  }

  @override
  void forEach(void Function(String, dynamic) action) {
    traversals++;
    throw failure;
  }

  @override
  void clear() => _fields.clear();

  @override
  dynamic remove(Object? key) => _fields.remove(key);
}

const _pointStock = bool.fromEnvironment('ANIME3RB_POINT_STOCK');
const _ownedRowsStock = bool.fromEnvironment('ANIME3RB_OWNED_ROWS_STOCK');

void main() {
  final onePiece = MultimediaItem(
    title: 'One Piece',
    url: 'https://anime3rb.com/titles/one-piece',
    posterUrl: 'https://images.anime3rb.com/poster.jpg',
    provider: Anime3rbProvider.id,
    score: 8.9,
  );

  test('Anime3rb reopened pending journal retries preserve every ordered acknowledgment', () async {
    final root = await Directory.systemTemp.createTemp('aw-anime3rb-pending-');
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    Hive.init(root.path);
    const boxName = 'anime3rb-pending-owned-fixture';
    var box = await Hive.openBox<dynamic>(boxName);
    String key(String prefix, String owner) =>
        '${prefix}_v1:${base64Url.encode(utf8.encode(owner))}';
    final aPending = key('anime3rb_pending', '99');
    final bPending = key('anime3rb_pending', '100');
    final aEntries = key('anime3rb_lib', '99');
    final bEntries = key('anime3rb_lib', '100');
    const count = 240;
    final mutations = <Anime3rbPendingMutation>[
      for (var i = 0; i < count; i++)
        Anime3rbPendingMutation(
          workUrl: 'https://anime3rb.com/titles/pending-$i',
          item: MultimediaItem(
            title: 'Pending $i',
            url: 'https://anime3rb.com/titles/pending-$i',
            posterUrl: 'https://example.invalid/pending-$i.jpg',
            contentType: MultimediaContentType.anime,
            provider: Anime3rbProvider.id,
            headers: {'x-fixture': 'unchanged'},
            tags: ['fixture', 'anime'],
            syncData: {'fixture': '$i'},
            score: 8.5,
          ),
          field: i.isEven ? 'category' : 'rating',
          category: i % 4 == 0 ? LibraryCategory.continueLater : null,
          userRating: i % 4 == 1 ? i % 10 + 1 : null,
          updatedAtMillis: i + 2000,
        ),
    ];
    final rows = [for (final mutation in mutations) mutation.toJson()];
    String pendingWire(Iterable<int> indexes) =>
        jsonEncode([for (final i in indexes) rows[i]]);
    String tailWire(int index) => jsonEncode(rows.skip(index).toList());
    final initialEntries = <String, Anime3rbStoredLibraryEntry>{
      for (var i = 0; i < count; i++)
        if (i % 4 < 2)
          mutations[i].workUrl: Anime3rbStoredLibraryEntry(
            item: mutations[i].item,
            category: mutations[i].category ?? LibraryCategory.watching,
            confirmedCategory: LibraryCategory.completed,
            favorite: i.isEven,
            userRating: mutations[i].userRating,
            confirmedUserRating: i.isOdd ? 1 : null,
            updatedAtMillis: mutations[i].updatedAtMillis,
          ),
    };
    String entriesWire(Map<String, Anime3rbStoredLibraryEntry> entries) =>
        jsonEncode({
          for (final entry in entries.entries) entry.key: entry.value.toJson(),
        });
    final expectedEntries = Map<String, Anime3rbStoredLibraryEntry>.of(initialEntries);
    _PendingRequest request(int i, {String cookie = 'fixture=owner-a'}) => (
      cookie: cookie,
      workUrl: mutations[i].workUrl,
      field: mutations[i].field,
      category: mutations[i].category,
      rating: mutations[i].userRating,
    );
    void applyExpectedAck(int i) {
      final mutation = mutations[i];
      final cur = expectedEntries[mutation.workUrl];
      if (cur == null) return;
      expectedEntries[mutation.workUrl] = mutation.field == 'category'
          ? cur.copyWith(
              confirmedCategory: mutation.category,
              clearConfirmedCategory: mutation.category == null,
            )
          : cur.copyWith(
              confirmedUserRating: mutation.userRating,
              clearConfirmedUserRating: mutation.userRating == null,
            );
    }

    // Every row has the real writer shape, including conditional null fields.
    // The old public parser remains the normalization oracle for this trace.
    var expectedFields = 0;
    for (var i = 0; i < count; i++) {
      final row = rows[i];
      expect(
        jsonEncode(Anime3rbPendingMutation.fromJson(jsonDecode(jsonEncode(row)))!.toJson()),
        jsonEncode(row),
      );
      expectedFields += (i + 2) *
          (row.length + (row['item'] as Map<String, dynamic>).length);
    }
    const expectedHydrates = count + count * (count + 1) ~/ 2;
    final initialPending = tailWire(0);
    final initialEntryWire = entriesWire(initialEntries);
    final otherPending = pendingWire([count - 1]);
    final otherEntries = entriesWire({
      mutations[count - 1].workUrl: Anime3rbStoredLibraryEntry(
        item: mutations[count - 1].item,
        category: LibraryCategory.completed,
        confirmedCategory: LibraryCategory.completed,
      ),
    });
    await box.put(aPending, initialPending);
    await box.put(aEntries, initialEntryWire);
    await box.put(bPending, otherPending);
    await box.put(bEntries, otherEntries);
    await box.close();
    box = await Hive.openBox<dynamic>(boxName);

    final storage = _PendingJournalStorage()..debugBindSettingsBox(box);
    final accountBackend = _FakeAccountBackend();
    final account = Anime3rbAccountService(
      tokenStorage: _MemoryTokenStorage(storage),
      backend: accountBackend,
    );
    final backend = _PendingJournalBackend();
    final service = Anime3rbLibraryService(
      storage: storage, accountService: account, backend: backend,
    );
    addTearDown(account.dispose);
    addTearDown(service.dispose);
    await account.completeBrowserAuth(sessionCookie: 'fixture=owner-a');
    var notifications = 0;
    var localChanges = 0;
    service.addListener(() => notifications++);
    var index = 0;
    backend.onRequest = (observed) async {
      expect(observed, request(index));
      // Check the actual journal and confirmed shelf *before* each ack.
      // This also catches any accidental partial/stale read or reordering.
      expect(box.get(aPending), tailWire(index));
      expect(box.get(aEntries), entriesWire(expectedEntries));
      expect(box.get(bPending), otherPending);
      expect(box.get(bEntries), otherEntries);
      applyExpectedAck(index++);
    };
    debugPrintSynchronously('ANIME3RB_PENDING_OWNED_TRACE_BEGIN');
    await service.retryPendingSync(onLocalChanged: () => localChanges++);
    debugPrintSynchronously('ANIME3RB_PENDING_OWNED_TRACE_END');
    expect(index, count);
    expect(backend.requests, [for (var i = 0; i < count; i++) request(i)]);
    expect(backend.unexpectedReads, 0);
    expect(storage.reads, List.filled(count + 1, aPending));
    expect(storage.writes, List.filled(count, aPending));
    expect(notifications, 1);
    expect(localChanges, 0);
    expect(box.get(aPending), '[]');
    final finalEntryWire = entriesWire(expectedEntries);
    expect(box.get(aEntries), finalEntryWire);
    expect(box.get(bPending), otherPending);
    expect(box.get(bEntries), otherEntries);
    final witness = sha256.convert(utf8.encode(jsonEncode({
      'pending': box.get(aPending),
      'entries': box.get(aEntries),
      'otherPending': box.get(bPending),
      'otherEntries': box.get(bEntries),
      'requests': [
        for (final row in backend.requests)
          [row.workUrl, row.field, row.category?.storageKey, row.rating, row.cookie],
      ],
    }))).toString();
    debugPrintSynchronously(
      'ANIME3RB_PENDING_OWNED_WIRE hydrates=$expectedHydrates '
      'maps=${expectedHydrates * 2} fields=$expectedFields '
      'reads=${storage.reads.length} writes=${storage.writes.length} '
      'requests=${backend.requests.length} sha=$witness',
    );

    await box.close();
    box = await Hive.openBox<dynamic>(boxName);
    storage.debugBindSettingsBox(box);
    expect(box.get(aPending), '[]');
    expect(box.get(aEntries), finalEntryWire);
    expect(box.get(bPending), otherPending);
    expect(box.get(bEntries), otherEntries);

    // A transient error leaves the row queued; permanent rejection discards
    // that row and invokes the original callback, not a broad rollback.
    // A later success keeps its exact optimistic/confirmed state.
    await box.put(aPending, pendingWire([0, 1, 4]));
    await box.put(aEntries, initialEntryWire);
    expectedEntries
      ..clear()
      ..addAll(initialEntries);
    backend.requests.clear();
    backend.onRequest = (observed) async {
      if (observed == request(0)) throw StateError('fixture temporary error');
      if (observed == request(1)) {
        throw const Anime3rbPermanentRejectionException('fixture rejection');
      }
      expect(observed, request(4));
      expect(box.get(aPending), pendingWire([0, 4]));
      applyExpectedAck(4);
    };
    await service.retryPendingSync(onLocalChanged: () => localChanges++);
    expect(localChanges, 1);
    expect(backend.requests, [request(0), request(1), request(4)]);
    expect(box.get(aPending), pendingWire([0]));
    expect(box.get(aEntries), entriesWire(expectedEntries));
    expect(service.isItemPending(mutations[0].workUrl), isTrue);
    expect(service.isItemPending(mutations[1].workUrl), isFalse);

    // An acknowledged row whose durable outbox write fails remains queued.
    backend.onRequest = null;
    storage.failNextPendingWrite = true;
    await service.retryPendingSync();
    applyExpectedAck(0);
    expect(box.get(aEntries), entriesWire(expectedEntries));
    expect(box.get(aPending), pendingWire([0]));
    await service.retryPendingSync();
    expect(box.get(aPending), '[]');
    expect(box.get(aEntries), entriesWire(expectedEntries));

    // Direct edits are authoritative. Structural skips remain lenient, but
    // a throwing model anywhere makes the whole journal unreadable.
    final legacy = Map<String, Object?>.of(rows[1])
      ..['workUrl'] = ' ${mutations[1].workUrl} '
      ..['field'] = ' rating '
      ..['category'] = 'on-hold'
      ..['userRating'] = '7'
      ..['updatedAtMillis'] = '17';
    final coerced = Anime3rbPendingMutation.fromJson(legacy)!;
    expect(coerced.workUrl, mutations[1].workUrl);
    expect(coerced.category, LibraryCategory.continueLater);
    expect(coerced.userRating, 7);
    expect(coerced.updatedAtMillis, 17);
    final mixed = jsonEncode([
      null, 12,
      {...rows[0], 'item': null},
      {...rows[0], 'field': 'unknown'},
      {...rows[0], 'workUrl': ''},
      legacy,
    ]);
    final invalid = jsonEncode([
      rows[0], {...rows[1], 'item': {'title': 17}},
    ]);
    await box.put(aPending, invalid);
    expect(service.isItemPending(mutations[0].workUrl), isFalse);
    backend.requests.clear();
    await service.retryPendingSync();
    expect(backend.requests, isEmpty);
    expect(box.get(aPending), invalid);
    await box.put(aPending, mixed);
    expect(service.isItemPending(mutations[0].workUrl), isFalse);
    expect(service.isItemPending(mutations[1].workUrl), isTrue);
    await service.retryPendingSync();
    expect(backend.requests, [(cookie: 'fixture=owner-a',
      workUrl: coerced.workUrl, field: 'rating', category: null, rating: 7)]);
    expect(box.get(aPending), '[]');

    // Legacy duplicates share an outbox key, but distinct fields do not.
    // The retry loop still visits its original snapshot in insertion order;
    // no coalescing/early return or altered last-rating semantics.
    final duplicate = <String, Object?>{
      ...rows[1],
      'workUrl': mutations[0].workUrl,
      'item': mutations[0].item.toJson(),
      'userRating': 7,
    };
    final duplicateLater = {...duplicate, 'userRating': 8};
    await box.put(aPending, jsonEncode([duplicate, rows[0], duplicateLater]));
    backend.requests.clear();
    await service.retryPendingSync();
    expect(backend.requests, [
      (cookie: 'fixture=owner-a', workUrl: mutations[0].workUrl,
        field: 'rating', category: null, rating: 7),
      request(0),
      (cookie: 'fixture=owner-a', workUrl: mutations[0].workUrl,
        field: 'rating', category: null, rating: 8),
    ]);
    expect(service.cachedUserRating(mutations[0].workUrl), isNull,
      reason: 'Retry updates confirmed rating only, not the optimistic rating');
    final afterDuplicate = jsonDecode(box.get(aEntries) as String) as Map<String, dynamic>;
    expect(afterDuplicate[mutations[0].workUrl], containsPair('confirmedUserRating', 8));
    expect(box.get(aPending), '[]');

    // A late acknowledgment uses the original account's outbox. The next
    // iteration observes the account switch, never mutating B's journal.
    await box.put(aPending, pendingWire([2, 3]));
    final entered = Completer<void>();
    final release = Completer<void>();
    backend.requests.clear();
    backend.onRequest = (observed) async {
      if (!entered.isCompleted) entered.complete();
      expect(observed, request(2));
      await release.future;
    };
    final held = service.retryPendingSync();
    try {
      await entered.future.timeout(const Duration(seconds: 10));
      accountBackend.profile = const Anime3rbProfile(
        accountId: '100', userSlug: 'other', displayName: 'Other',
      );
      await account.completeBrowserAuth(sessionCookie: 'fixture=owner-b');
      expect(service.isItemPending(mutations[2].workUrl), isFalse);
      expect(service.isItemPending(mutations[count - 1].workUrl), isTrue);
      expect(box.get(aPending), pendingWire([2, 3]));
    } finally {
      release.complete();
      await held;
    }
    expect(backend.requests, [request(2)]);
    expect(box.get(aPending), pendingWire([3]));
    expect(box.get(bPending), otherPending);
    expect(box.get(bEntries), otherEntries);
    expect(backend.unexpectedReads, 0);
    backend.onRequest = (_) async => throw const Anime3rbAuthRequiredException();
    await service.retryPendingSync();
    expect(backend.requests, [request(2), request(count - 1, cookie: 'fixture=owner-b')]);
    expect(account.accountId, isNull);
    final signedOutReads = storage.reads.length;
    expect(service.isItemPending(mutations[3].workUrl), isFalse);
    await service.retryPendingSync();
    expect(storage.reads.length, signedOutReads);
    expect(box.get(aPending), pendingWire([3]));
    expect(box.get(bPending), otherPending);
    expect(box.get(bEntries), otherEntries);
  });

  test('Anime3rb pending public parser snapshots source maps before coercion', () {
    final original = <String, Object?>{
      'item': onePiece.copyWith(headers: {'x-fixture': 'original'}, tags: ['original']).toJson(),
      'field': ' rating ',
      'category': ' on-hold ',
      'userRating': '9',
      'updatedAtMillis': '23',
    };
    final originalItem = original['item'] as Map<String, dynamic>;
    original['workUrl'] = _MutatingPendingWorkUrl(onePiece.url, () {
      original['item'] = {'title': 'replacement'};
      original['field'] = 'unknown';
      original['category'] = 'completed';
      original['userRating'] = 1;
      original['updatedAtMillis'] = 88;
    });
    final parsed = Anime3rbPendingMutation.fromJson(original)!;
    expect(parsed.workUrl, onePiece.url);
    expect(parsed.item.title, onePiece.title);
    expect(parsed.field, 'rating');
    expect(parsed.category, LibraryCategory.continueLater);
    expect(parsed.userRating, 9);
    expect(parsed.updatedAtMillis, 23);
    (originalItem['headers'] as Map<String, String>)['x-fixture'] = 'changed';
    (originalItem['tags'] as List<String>).clear();
    expect(parsed.item.headers, {'x-fixture': 'original'});
    expect(parsed.item.tags, ['original']);
    expect(
      () => Anime3rbPendingMutation.fromJson({1: 'invalid key', ...parsed.toJson()}),
      throwsA(isA<TypeError>()),
    );
    expect(
      () => Anime3rbPendingMutation.fromJson({...parsed.toJson(), 'item': {1: 'invalid key'}}),
      throwsA(isA<TypeError>()),
    );
    final coercesFirst = StateError('fixture rating coercion');
    final invalidNested = {
      ...parsed.toJson(),
      'userRating': _MutatingPendingWorkUrl('', () => throw coercesFirst),
      'item': {1: 'invalid key'},
    };
    expect(
      () => Anime3rbPendingMutation.fromJson(invalidNested),
      throwsA(same(coercesFirst)),
    );
  });

  test('Anime3rb reopened shelves and mutations reuse only owned decoded maps', () async {
    final root = await Directory.systemTemp.createTemp('aw-anime3rb-owned-rows-');
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    Hive.init(root.path);
    const boxName = 'anime3rb-owned-rows-fixture';
    var box = await Hive.openBox<dynamic>(boxName);
    String key(String id) => 'anime3rb_lib_v1:${base64Url.encode(utf8.encode(id))}';
    const watching = LibraryCategory.watching;
    const favorite = LibraryCategory.favorite;
    const count = 600;
    final at = DateTime.utc(2025, 1, 1);
    MultimediaItem item(int i) => (i == 0 ? onePiece : MultimediaItem(
      title: 'Fixture $i', url: 'https://anime3rb.com/titles/fixture-$i',
      posterUrl: 'https://example.invalid/poster-$i', provider: Anime3rbProvider.id,
    )).copyWith(
      headers: {'x-fixture': 'unchanged'},
      tags: ['fixture'],
      syncData: {'fixture': 'unchanged'},
      episodes: [Episode(name: 'Episode', url: 'https://example.invalid/episode-$i',
        headers: {'x-fixture': 'nested'}, streams: [StreamResult(
          url: 'https://example.invalid/stream-$i', source: 'fixture',
          headers: {'x-fixture': 'stream'},
          subtitles: [SubtitleFile(url: 'https://example.invalid/subtitle', label: 'fixture')],
        )],
      )],
      related: [MultimediaItem(title: 'Related', url: 'https://example.invalid/related',
        posterUrl: '', headers: {'x-fixture': 'related'})],
    );
    Map<String, Object?> row(int i, {bool updated = false}) => Anime3rbStoredLibraryEntry(
      item: item(i), category: watching, confirmedCategory: watching,
      favorite: i.isEven,
      userRating: updated && i == 0 ? 9 : 5,
      confirmedUserRating: updated && i == 0 ? 9 : 5,
      updatedAtMillis: updated && i == 0 ? at.millisecondsSinceEpoch : i,
    ).toJson();
    String wire({bool updated = false}) => jsonEncode({
      for (var i = 0; i < count; i++) item(i).url: row(i, updated: updated),
    });
    final initial = wire();
    await box.put(key('99'), initial);
    await box.close();
    box = await Hive.openBox<dynamic>(boxName);
    final storage = _PointStorage()..debugBindSettingsBox(box);
    final accountBackend = _FakeAccountBackend();
    final account = Anime3rbAccountService(
      tokenStorage: _MemoryTokenStorage(storage), backend: accountBackend,
    );
    final transport = _LivewireStubTransport();
    var hydrated = 0, projectedMaps = 0, projectedFields = 0;
    var copiedMaps = 0, copiedFields = 0;
    final service = Anime3rbLibraryService(
      storage: storage, accountService: account,
      backend: HttpAnime3rbLibraryBackend(transport), now: () => at,
    )
      ..debugEntryHydrated = () { hydrated++; }
      ..debugEntryMapProjection = (fields, reused) {
        projectedMaps++;
        projectedFields += fields;
        if (!reused) { copiedMaps++; copiedFields += fields; }
      };
    addTearDown(account.dispose);
    addTearDown(service.dispose);
    await account.completeBrowserAuth(sessionCookie: 'fixture=owned');
    storage.libraryReads = 0;

    // C64_EPISODE_ROW_TRACE_BEGIN
    // C70_SHELF_COLD_TRACE_BEGIN
    final all = service.itemsForCategory(watching);
    expect(all.map((item) => item.url), [for (var i = count - 1; i >= 0; i--) item(i).url]);
    final favorites = service.itemsForCategory(favorite);
    final card = favorites.first;
    expect(card.url, item(count - 2).url);
    card.headers!['x-fixture'] = 'changed';
    card.tags!.clear();
    card.syncData!['fixture'] = 'changed';
    card.episodes!.single.headers!['x-fixture'] = 'changed';
    card.episodes!.single.streams!.single.headers!['x-fixture'] = 'changed';
    card.episodes!.single.streams!.single.subtitles!.clear();
    card.related!.single.headers!['x-fixture'] = 'changed';
    favorites.clear();
    final untouched = service.itemsForCategory(favorite).first;
    expect(untouched.toJson(), item(count - 2).toJson());
    expect(service.countForCategory(watching), count);
    expect(box.get(key('99')), initial);
    // C70_SHELF_COLD_TRACE_END

    // C70_SHELF_MUTATION_TRACE_BEGIN
    for (final rating in [6, 7, 8, 9]) {
      expect(await service.setUserRating(item(0), rating), rating);
    }
    transport.failNextPostPermanent = true;
    await expectLater(service.setUserRating(item(0), 3), throwsA(isA<Anime3rbPermanentRejectionException>()));
    expect(transport.livewirePosts, hasLength(4));
    expect(transport.currentRate, 9);
    expect(service.isItemPending(item(0).url), isFalse);
    final after = service.itemsForCategory(watching);
    expect(after.first.url, item(0).url);
    expect(after, hasLength(count));
    expect(after.map((item) => item.url), [item(0).url, for (var i = count - 1; i > 0; i--) item(i).url]);
    final expected = wire(updated: true);
    final persisted = box.get(key('99')) as String;
    final persistedDigest = sha256.convert(utf8.encode(persisted)).toString();
    expect(persisted == expected, isTrue,
      reason: 'Persisted wire: $persistedDigest; expected ${sha256.convert(utf8.encode(expected))}');
    // C70_SHELF_MUTATION_TRACE_END
    // Two fresh shelf hydrations (each projects the entry, item and private
    // source row), four successful mutations (three full reads each), and
    // one rejected mutation (four full reads, including rollback/counts).
    expect(storage.libraryReads, 21);
    expect(hydrated, count * 18);
    const expectedMaps = count * (2 * 3 + 16 * 2);
    final rowFields = row(0).length;
    final itemFields = item(0).toJson().length;
    final expectedFields = count * (2 * (rowFields + 2 * itemFields) + 16 * (rowFields + itemFields));
    expect(projectedMaps, expectedMaps);
    expect(projectedFields, expectedFields);
    expect(copiedMaps, _ownedRowsStock ? expectedMaps : 0);
    expect(copiedFields, _ownedRowsStock ? expectedFields : 0);
    // C64_EPISODE_ROW_TRACE_END
    debugPrint('ANIME3RB_OWNED_ROWS stock=$_ownedRowsStock reads=${storage.libraryReads} '
      'hydrated=$hydrated maps=$projectedMaps fields=$projectedFields '
      'copiedMaps=$copiedMaps copiedFields=$copiedFields wire=$persistedDigest');
    await box.close();
    box = await Hive.openBox<dynamic>(boxName);
    storage.debugBindSettingsBox(box);
    expect(box.get(key('99')), expected);
    expect(service.cachedUserRating(item(0).url), 9);

    await account.signOut(notifyRemote: false);
    expect(service.itemsForCategory(watching), isEmpty);
    accountBackend.profile = const Anime3rbProfile(accountId: '100', userSlug: 'other', displayName: 'Other');
    await box.put(key('100'), jsonEncode({item(1).url: row(1)}));
    await account.completeBrowserAuth(sessionCookie: 'fixture=other');
    expect(service.itemsForCategory(watching).single.url, item(1).url);
    expect(box.get(key('99')), expected);
    expect(service.cachedUserRating(item(0).url), isNull);

    // An injected reviver may return an externally owned typed map; the
    // private shelf projection must still copy it, including the item map.
    final held = row(2);
    final heldItem = held['item'] as Map<String, dynamic>;
    final nestedBad = row(3);
    final nestedBadItem = nestedBad['item'] as Map<String, dynamic>;
    nestedBadItem['episodes'] = [<dynamic, dynamic>{
      'name': 'Valid', 'url': 'fixture-episode', 17: 'invalid unused key',
    }];
    final throwingEpisode = _ThrowingEpisodeRow();
    final nestedTrap = row(4);
    final nestedTrapItem = nestedTrap['item'] as Map<String, dynamic>;
    nestedTrapItem['episodes'] = [throwingEpisode];
    final observed = <bool>[];
    final custom = Anime3rbLibraryService(
      storage: storage, accountService: account,
      backend: HttpAnime3rbLibraryBackend(transport),
      entriesDecoder: JsonDecoder((key, value) {
        if (key == 'custom') return held;
        if (key == 'bad') return {1: 'invalid key', 'item': heldItem};
        if (key == 'nestedBad') return nestedBad;
        if (key == 'nestedTrap') return nestedTrap;
        return value;
      }),
    )..debugEntryMapProjection = (_, reused) => observed.add(reused);
    addTearDown(custom.dispose);
    await box.put(key('100'), '{"custom":{}}');
    expect(custom.itemsForCategory(watching).single.title, item(2).title);
    expect(observed, [false, false, false]);
    heldItem['title'] = 'external edit';
    expect(custom.itemsForCategory(watching).single.title, item(2).title);
    await box.put(key('100'), '{"custom":{},"bad":{}}');
    expect(custom.itemsForCategory(watching), isEmpty);
    expect(() => Anime3rbStoredLibraryEntry.fromJson({1: 'invalid key', 'item': heldItem}),
      throwsA(isA<TypeError>()));
    // Keep the exact defensive copy and failure at the nested public and
    // reviver boundary, even for fields the Episode model never reads.
    expect(() => MultimediaItem.fromJson(nestedBadItem), throwsA(isA<TypeError>()));
    expect(() => Anime3rbStoredLibraryEntry.fromJson(nestedBad), throwsA(isA<TypeError>()));
    final beforePublic = throwingEpisode.traversals;
    expect(() => MultimediaItem.fromJson(nestedTrapItem), throwsA(same(throwingEpisode.failure)));
    expect(throwingEpisode.traversals, beforePublic + 1);
    final beforeEntry = throwingEpisode.traversals;
    expect(() => Anime3rbStoredLibraryEntry.fromJson(nestedTrap), throwsA(same(throwingEpisode.failure)));
    expect(throwingEpisode.traversals, beforeEntry + 1);
    await box.put(key('100'), '{"custom":{},"nestedBad":{}}');
    expect(custom.itemsForCategory(watching), isEmpty);
    final beforeReviver = throwingEpisode.traversals;
    await box.put(key('100'), '{"custom":{},"nestedTrap":{}}');
    expect(custom.itemsForCategory(watching), isEmpty);
    expect(throwingEpisode.traversals, beforeReviver + 1);

    // A standard JSON decoder still rejects malformed episode rows, lists
    // and nested header values, retaining the whole-document failure rule.
    for (final malformed in <Object?>[
      7,
      [7],
      [{'name': 7}],
      [{'name': 'Valid', 'headers': {'invalid': 1}}],
    ]) {
      await box.put(key('100'), jsonEncode({'valid': row(1), 'malformed': {
        'item': {'title': 'Malformed', 'url': 'fixture-malformed', 'episodes': malformed},
      }}));
      expect(service.itemsForCategory(watching), isEmpty);
    }
    await box.put(key('100'), jsonEncode({'valid': row(1), 'bad': {'item': {'title': 7}}}));
    expect(service.itemsForCategory(watching), isEmpty);
  });

  test('Anime3rb reopened shelves preserve exact timestamp and tie order', () async {
    final root = await Directory.systemTemp.createTemp('aw-anime3rb-shelf-order-');
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    Hive.init(root.path);
    const boxName = 'anime3rb-shelf-order-fixture';
    var box = await Hive.openBox<dynamic>(boxName);
    String key(String owner) => 'anime3rb_lib_v1:${base64Url.encode(utf8.encode(owner))}';
    const count = 600;
    String wire(String owner, int size, int Function(int) rank) {
      final rows = <String, Object?>{};
      for (var i = 0; i < size; i++) {
        final url = 'https://anime3rb.com/titles/$owner-$i';
        final category = LibraryCategory.primaryValues[i % LibraryCategory.primaryValues.length];
        final row = Anime3rbStoredLibraryEntry(
          item: MultimediaItem(
            title: '$owner shelf $i', url: url, posterUrl: 'https://example.invalid/poster-$i',
            provider: Anime3rbProvider.id, headers: {'x-fixture': 'original'},
            tags: ['shelf', owner],
          ),
          category: i % 11 == 0 ? null : category,
          confirmedCategory: category,
          favorite: i % 3 == 0,
          updatedAtMillis: rank(i),
        ).toJson();
        // Exercise the existing decoded integer/string coercion before sort.
        if (i.isEven) row['updatedAtMillis'] = '${rank(i)}';
        rows[url] = row;
      }
      rows['ignored'] = const {'item': 7};
      return jsonEncode(rows);
    }

    final descending = wire('a', count, (i) => 300 - i);
    final tied = wire('b', count, (i) => i ~/ 2 - 150);
    await box.put(key('99'), descending);
    await box.put(key('100'), tied);
    await box.close();
    box = await Hive.openBox<dynamic>(boxName);
    final storage = _PointStorage()..debugBindSettingsBox(box);
    final accountBackend = _FakeAccountBackend();
    final account = Anime3rbAccountService(
      tokenStorage: _MemoryTokenStorage(storage), backend: accountBackend,
    );
    final transport = _LivewireStubTransport();
    var hydrated = 0;
    final service = Anime3rbLibraryService(
      storage: storage, accountService: account,
      backend: HttpAnime3rbLibraryBackend(transport),
    )..debugEntryHydrated = () { hydrated++; };
    addTearDown(account.dispose);
    addTearDown(service.dispose);
    await account.completeBrowserAuth(sessionCookie: 'fixture=shelf-a');

    void verifyShelves(String phase, String owner, String raw, {int freshRows = count}) {
      // Use the actual former comparator and input encounter order, not a
      // stable-sort oracle, because equal timestamps had no tie-breaker.
      final oracle = <String, Anime3rbStoredLibraryEntry>{};
      for (final entry in (jsonDecode(raw) as Map<String, dynamic>).entries) {
        final parsed = Anime3rbStoredLibraryEntry.fromJson(entry.value);
        if (parsed != null) oracle[entry.key] = parsed;
      }
      final ordered = oracle.entries.toList()
        ..sort((a, b) => b.value.updatedAtMillis.compareTo(a.value.updatedAtMillis));
      final observed = <String, Object?>{};
      final previousHydrated = hydrated;
      storage.libraryReads = 0;
      // C70_SHELF_CASE_TRACE_BEGIN
      for (final category in LibraryCategory.values) {
        final expected = [
          for (final entry in ordered)
            if (category == LibraryCategory.favorite
                ? entry.value.favorite
                : entry.value.category == category)
              entry.value.item.toJson(),
        ];
        final items = service.itemsForCategory(category);
        final actual = items.map((item) => item.toJson()).toList();
        expect(actual, expected, reason: '$phase $category');
        expect(service.countForCategory(category), expected.length);
        observed[category.storageKey] = actual;
      }
      // C70_SHELF_CASE_TRACE_END
      expect(hydrated - previousHydrated, freshRows, reason: phase);
      expect(storage.libraryReads, LibraryCategory.values.length * 2);
      expect(box.get(key(owner)), raw);
      debugPrintSynchronously('C70_SHELF_WIRE $phase rows=${oracle.length} '
        'hydrated=${hydrated - previousHydrated} reads=${storage.libraryReads} '
        'wire=${sha256.convert(utf8.encode(raw))} '
        'cards=${sha256.convert(utf8.encode(jsonEncode(observed)))}');
    }

    verifyShelves('DESCENDING', '99', descending);
    final held = service.itemsForCategory(LibraryCategory.watching).first;
    held.headers!['x-fixture'] = 'changed';
    held.tags!.clear();
    verifyShelves('WARM', '99', descending, freshRows: 0);

    final ascending = wire('a', count, (i) => i - 300);
    await box.put(key('99'), ascending);
    verifyShelves('ASCENDING', '99', ascending);
    final lateTie = wire('a', count, (i) => i == count - 1 ? i - 1 : i);
    await box.put(key('99'), lateTie);
    verifyShelves('LATE_TIE', '99', lateTie);
    final mixed = wire('a', count, (i) => (i * 73) % count - 300);
    await box.put(key('99'), mixed);
    verifyShelves('MIXED', '99', mixed);
    final lateMixed = wire('a', count, (i) => i == count - 2 ? i + 1 : i == count - 1 ? i - 1 : i);
    await box.put(key('99'), lateMixed);
    verifyShelves('LATE_MIXED', '99', lateMixed);
    final small = wire('a', 63, (i) => i);
    await box.put(key('99'), small);
    verifyShelves('SMALL', '99', small, freshRows: 63);
    final boundary = wire('a', 64, (i) => 64 - i);
    await box.put(key('99'), boundary);
    verifyShelves('BOUNDARY', '99', boundary, freshRows: 64);

    await account.signOut(notifyRemote: false);
    expect(service.itemsForCategory(LibraryCategory.watching), isEmpty);
    accountBackend.profile = const Anime3rbProfile(
      accountId: '100', userSlug: 'other', displayName: 'Other',
    );
    await account.completeBrowserAuth(sessionCookie: 'fixture=shelf-b');
    verifyShelves('TIED', '100', tied);
    expect(box.get(key('99')), boundary);
    expect(service.cachedUserRating(held.url), isNull);
    expect(held.headers!['x-fixture'], 'changed');

    // A malformed direct write invalidates the whole projection just as in
    // the old app. Restoring the exact durable bytes rebuilds the shelf.
    final malformed = jsonEncode({
      ...(jsonDecode(tied) as Map<String, dynamic>),
      'malformed': {'item': {'title': 7}},
    });
    await box.put(key('100'), malformed);
    expect(service.itemsForCategory(LibraryCategory.watching), isEmpty);
    await box.put(key('100'), tied);
    verifyShelves('RESTORED_TIED', '100', tied);
    await box.close();
    box = await Hive.openBox<dynamic>(boxName);
    storage.debugBindSettingsBox(box);
    expect(box.get(key('99')), boundary);
    expect(box.get(key('100')), tied);
    expect(transport.livewirePosts, isEmpty);
  });

  test('Anime3rb details point reads reuse only validated current library scalars', () async {
    final root = await Directory.systemTemp.createTemp('aw-anime3rb-points-');
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    Hive.init(root.path);
    var box = await Hive.openBox<dynamic>('anime3rb-point-fixture');
    String storageKey(String id) =>
        'anime3rb_lib_v1:${base64Url.encode(utf8.encode(id))}';
    final aKey = storageKey('99');
    final bKey = storageKey('100');
    MultimediaItem item(int i) => i == 0
        ? onePiece
        : MultimediaItem(
            title: 'Fixture $i',
            url: 'https://anime3rb.com/titles/fixture-$i',
            posterUrl: 'https://fixture.invalid/poster-$i.jpg',
            provider: Anime3rbProvider.id,
            tags: ['fixture'],
          );
    const categories = [
      LibraryCategory.watching,
      LibraryCategory.planToWatch,
      LibraryCategory.completed,
    ];
    int rating(int i) => i % 10 + 1;
    final rows = <String, Object?>{
      for (var i = 0; i < 240; i++)
        item(i).url: Anime3rbStoredLibraryEntry(
          item: item(i),
          category: categories[i % categories.length],
          confirmedCategory: categories[i % categories.length],
          favorite: i.isEven,
          userRating: rating(i),
          confirmedUserRating: rating(i),
          updatedAtMillis: i,
        ).toJson(),
      'ignored': const {'item': 7},
    };
    final initialRaw = jsonEncode(rows);
    await box.put(aKey, initialRaw);
    await box.close();
    box = await Hive.openBox<dynamic>('anime3rb-point-fixture');
    final storage = _PointStorage()..debugBindSettingsBox(box);
    final accountBackend = _FakeAccountBackend();
    final account = Anime3rbAccountService(
      tokenStorage: _MemoryTokenStorage(storage), backend: accountBackend,
    );
    final transport = _LivewireStubTransport();
    var decodes = 0;
    var hydrations = 0;
    final service = Anime3rbLibraryService(
      storage: storage,
      accountService: account,
      backend: HttpAnime3rbLibraryBackend(transport),
      entriesDecoder: JsonDecoder((key, value) {
        if (key == null) decodes++;
        return value;
      }),
    )..debugEntryHydrated = () => hydrations++;
    addTearDown(account.dispose);
    addTearDown(service.dispose);
    await account.completeBrowserAuth(sessionCookie: 'fixture=a');
    final url = onePiece.url;
    const alias = 'https://www.anime3rb.com/episode/one-piece/1?fixture=1';
    expect(Anime3rbLibraryService.canonicalWorkUrl(alias), url);
    storage.libraryReads = 0;
    for (var i = 0; i < 20; i++) {
      final index = i * 11;
      final media = item(index);
      final lookup = index == 0 ? alias : media.url;
      final opened = media.copyWith(url: lookup);
      final expected = (
        category: categories[index % categories.length],
        favorite: index.isEven,
      );
      expect(service.cachedMembership(lookup), expected);
      expect(service.cachedUserRating(lookup), rating(index));
      // These are the actual async details membership/rating entry points.
      // The known local row must bypass their existing network fallback.
      expect(await service.fetchMembership(opened), expected);
      expect(await service.loadUserRating(opened), rating(index));
    }
    expect(storage.libraryReads, 80);
    expect(decodes, _pointStock ? 80 : 1);
    expect(hydrations, _pointStock ? 80 * 240 : 240);
    expect(box.get(aKey), initialRaw, reason: 'Reads are never writes');
    debugPrint(
      'ANIME3RB_POINT stock=$_pointStock rawReads=${storage.libraryReads} '
      'decodes=$decodes hydratedEntries=$hydrations',
    );
    expect(transport.livewirePosts, isEmpty);

    // A fresh direct Hive write is authoritative, not the initial snapshot.
    final changed = Map<String, Object?>.of(rows);
    changed[url] = Map<String, Object?>.of(changed[url] as Map<String, Object?>)
      ..['category'] = 'completed'
      ..['confirmedCategory'] = 'completed'
      ..['favorite'] = false
      ..['userRating'] = '7'
      ..['confirmedUserRating'] = '7';
    final updatedRaw = jsonEncode(changed);
    await box.put(aKey, updatedRaw);
    var before = decodes;
    expect(service.cachedMembership(alias), (
      category: LibraryCategory.completed, favorite: false,
    ));
    expect(await service.loadUserRating(onePiece), 7);
    expect(decodes, before + (_pointStock ? 2 : 1));
    expect(box.get(aKey), updatedRaw);
    // Existing validation drops the whole document when any model throws.
    await box.put(aKey, jsonEncode({
      ...changed,
      'unreadable': {'item': {'title': 17}},
    }));
    before = decodes;
    expect(service.cachedMembership(url), isNull);
    expect(service.cachedUserRating(url), isNull);
    expect(decodes, before + (_pointStock ? 2 : 1));
    await box.put(aKey, '{malformed');
    expect(service.cachedMembership(url), isNull);
    expect(service.cachedUserRating(url), isNull);
    await box.put(aKey, updatedRaw);
    expect(service.cachedUserRating(url), 7);
    // A legacy noncanonical storage key has never been a canonical point hit.
    await box.put(aKey, jsonEncode({
      'https://www.anime3rb.com/titles/one-piece': changed[url],
    }));
    expect(service.cachedMembership(url), isNull);
    expect(service.cachedUserRating(alias), isNull);
    await box.put(aKey, updatedRaw);
    expect(service.cachedMembership(url)?.category, LibraryCategory.completed);

    // Keep the former session alive to demonstrate that identical bytes after
    // re-authentication are not a hit on the former session's projection.
    final heldSession = account.session!;
    before = decodes;
    final beforeSignedOutReads = storage.libraryReads;
    await account.signOut(notifyRemote: false);
    expect(service.cachedMembership(url), isNull);
    expect(await service.loadUserRating(onePiece), isNull);
    expect(storage.libraryReads, beforeSignedOutReads);
    expect(decodes, before);
    await account.completeBrowserAuth(sessionCookie: 'fixture=a-again');
    expect(identical(account.session, heldSession), isFalse);
    expect(service.cachedUserRating(url), 7);
    expect(decodes, before + 1);
    await box.put(bKey, jsonEncode({
      url: Anime3rbStoredLibraryEntry(
        item: onePiece, category: LibraryCategory.planToWatch,
        favorite: true, userRating: 10,
      ).toJson(),
    }));
    accountBackend.profile = const Anime3rbProfile(
      accountId: '100', userSlug: 'other', displayName: 'Other',
    );
    await account.completeBrowserAuth(sessionCookie: 'fixture=b');
    expect(service.cachedMembership(alias), (
      category: LibraryCategory.planToWatch, favorite: true,
    ));
    expect(await service.loadUserRating(onePiece), 10);
    expect(box.get(aKey), updatedRaw);
    accountBackend.profile = const Anime3rbProfile(
      accountId: '99', userSlug: 'tester', displayName: 'Tester',
    );
    await account.completeBrowserAuth(sessionCookie: 'fixture=a-return');
    expect(service.cachedMembership(url)?.category, LibraryCategory.completed);
    expect(service.cachedUserRating(url), 7);

    // Preserve optimistic publication/rollback in the mutable write path.
    transport.failNextPostPermanent = true;
    final observedCategories = <LibraryCategory?>[];
    await expectLater(service.setCategory(
      onePiece, LibraryCategory.watching,
      onLocalChanged: () => observedCategories.add(service.cachedMembership(url)?.category),
    ), throwsA(isA<Anime3rbPermanentRejectionException>()));
    expect(observedCategories, [LibraryCategory.watching, LibraryCategory.completed]);
    transport.failNextPostPermanent = true;
    final observedRatings = <int?>[];
    await expectLater(service.setUserRating(
      onePiece, 3,
      onLocalChanged: () => observedRatings.add(service.cachedUserRating(url)),
    ), throwsA(isA<Anime3rbPermanentRejectionException>()));
    expect(observedRatings, [3, 7]);
    expect(service.cachedUserRating(url), 7);
    expect(service.cachedMembership(url), (
      category: LibraryCategory.completed, favorite: false,
    ));
    final persisted = jsonDecode(storage.getString(aKey)!) as Map<String, dynamic>;
    expect(persisted[url], containsPair('category', 'completed'));
    expect(persisted[url], containsPair('confirmedUserRating', 7));

    // Independently exercise both retention limits. Compact legacy rows keep
    // the 1025-row fixture well below the raw-length cap.
    final many = jsonEncode({
      for (var i = 0; i < 1025; i++) item(i).url: {
        'item': {'title': 'Test $i', 'url': item(i).url, 'posterUrl': ''},
        'category': 'watching', 'favorite': true, 'userRating': 8,
      },
    });
    expect(many.length, lessThan(1024 * 1024));
    await box.put(aKey, many);
    before = decodes;
    expect(service.cachedMembership(url)?.favorite, isTrue);
    expect(service.cachedUserRating(item(1024).url), 8);
    expect(decodes, before + 2);
    await box.put(aKey, jsonEncode({
      url: changed[url],
      'ignored-padding': 'x'.padRight(1024 * 1024 + 1, 'x'),
    }));
    before = decodes;
    expect(service.cachedMembership(url)?.favorite, isFalse);
    expect(await service.loadUserRating(onePiece), 7);
    expect(decodes, before + 2);
    await service.wipeLocalSessionData();
    expect(service.cachedMembership(url), isNull);
    expect(service.cachedUserRating(url), isNull);
  });

  test('HttpAnime3rbLibraryBackend pulls all 5 shelves + ratings and invokes Livewire addToList/rate', () async {
    final transport = _LivewireStubTransport();
    final backend = HttpAnime3rbLibraryBackend(transport);

    final pulled = await backend.fetchLibrary(
      sessionCookie: 's=1',
      userSlug: 'tester',
    );
    expect(pulled.shelves[LibraryCategory.watching], hasLength(1));
    expect(pulled.shelves[LibraryCategory.watching]!.single.url, onePiece.url);
    expect(pulled.ratings[onePiece.url]?.rating, 9);

    final updatedList = await backend.setCategory(
      sessionCookie: 's=1',
      workUrl: onePiece.url,
      category: LibraryCategory.continueLater,
    );
    expect(updatedList, LibraryCategory.continueLater);
    expect(
      transport.livewirePosts.last.uri.toString(),
      'https://anime3rb.com/livewire-daa1cdb1/update',
    );
    final call1 =
        ((transport.livewirePosts.last.payload['components'] as List).first
                as Map)['calls']
            as List;
    expect((call1.first as Map)['params'], ['one-piece', 'on-hold']);

    final savedRate = await backend.setRating(
      sessionCookie: 's=1',
      workUrl: onePiece.url,
      rating: 10,
    );
    expect(savedRate, 10);
  });

  test('Anime3rb shelves keep order and fresh isolated cards across writes and accounts', () async {
    final storage = _LocalLibraryStorage();
    final accountBackend = _FakeAccountBackend();
    final account = Anime3rbAccountService(
      tokenStorage: _MemoryTokenStorage(storage),
      backend: accountBackend,
    );
    final service = Anime3rbLibraryService(
      storage: storage,
      accountService: account,
      backend: HttpAnime3rbLibraryBackend(_LivewireStubTransport()),
    );
    addTearDown(service.dispose);
    addTearDown(account.dispose);
    await account.completeBrowserAuth(sessionCookie: 'fixture=first');
    String key(String id) =>
        'anime3rb_lib_v1:${base64Url.encode(utf8.encode(id))}';
    Map<String, dynamic> card(String name, int stamp, {bool favorite = true}) =>
        {
          'item': {
            'title': '$name &amp;lt;',
            'url': 'https://anime3rb.com/titles/$name',
            'posterUrl': '',
            'headers': {'x-fixture': 'unchanged'},
            'tags': ['fixture'],
            'episodes': [
              {
                'name': 'Episode',
                'url': 'https://example.test/synthetic',
                'headers': {'x-fixture': 'nested unchanged'},
              },
            ],
          },
          'category': 'watching',
          'favorite': favorite,
          'updatedAtMillis': stamp,
        };
    final tieFirst = card('tie-first', 10);
    final tieNext = card('tie-next', 10, favorite: false);
    final recent = card('latest', 14);
    String snapshot() => jsonEncode({
      'tie-first': tieFirst,
      'tie-next': tieNext,
      'latest': recent,
    });
    List<String> urls(List<MultimediaItem> cards) => [
      for (final item in cards) item.url.split('/').last,
    ];
    const watching = LibraryCategory.watching;
    const favorite = LibraryCategory.favorite;
    await storage.setString(key('99'), snapshot());
    expect(urls(service.itemsForCategory(watching)), [
      'latest',
      'tie-first',
      'tie-next',
    ]);
    final delivered = service.itemsForCategory(favorite);
    expect(urls(delivered), ['latest', 'tie-first']);
    expect(service.countForCategory(watching), 3);
    expect(
      delivered.first.title,
      MultimediaItem.fromJson(recent['item'] as Map<String, dynamic>).title,
    );
    delivered.first.headers!['x-fixture'] = 'changed';
    delivered.first.tags!.clear();
    delivered.first.episodes!.single.headers!['x-fixture'] = 'changed';
    delivered.clear();
    final fresh = service.itemsForCategory(favorite);
    expect(urls(fresh), ['latest', 'tie-first']);
    expect(fresh.first.headers!['x-fixture'], 'unchanged');
    expect(
      fresh.first.episodes!.single.headers!['x-fixture'],
      'nested unchanged',
    );
    expect(fresh.first.tags, ['fixture']);

    await storage.setString(
      key('99'),
      jsonEncode({'older': card('older', 30)}),
    );
    expect(urls(service.itemsForCategory(watching)), ['older']);
    await storage.setString(key('99'), '{invalid');
    expect(service.itemsForCategory(watching), isEmpty);
    await storage.setString(
      key('99'),
      jsonEncode({
        'valid': card('valid', 30),
        'bad': {
          'item': {'title': 7},
        },
      }),
    );
    expect(service.itemsForCategory(favorite), isEmpty);
    await storage.setString(key('99'), snapshot());

    // Re-authentication happens between reads, with identical bytes/UID.
    expect(urls(service.itemsForCategory(watching)), [
      'latest',
      'tie-first',
      'tie-next',
    ]);
    await account.signOut(notifyRemote: false);
    await account.completeBrowserAuth(sessionCookie: 'fixture=relogin');
    expect(urls(service.itemsForCategory(watching)), [
      'latest',
      'tie-first',
      'tie-next',
    ]);
    await storage.setString(
      key('100'),
      jsonEncode({'second': card('second-account', 1)}),
    );

    await account.signOut(notifyRemote: false);
    expect(service.itemsForCategory(watching), isEmpty);
    accountBackend.profile = const Anime3rbProfile(
      accountId: '100',
      userSlug: 'tester-two',
      displayName: 'Fixture Two',
    );
    await account.completeBrowserAuth(sessionCookie: 'fixture=second');
    expect(urls(service.itemsForCategory(watching)), ['second-account']);
    await storage.setString(key('100'), null);
    expect(service.itemsForCategory(watching), isEmpty);
  });

  test('Anime3rb badges preserve local totals and profile fallbacks', () async {
    final storage = _LocalLibraryStorage();
    final accountBackend = _FakeAccountBackend()
      ..profile = const Anime3rbProfile(
        accountId: '99',
        userSlug: 'tester',
        displayName: 'Tester',
        counts: Anime3rbListCounts(watching: 99, completed: 8),
      );
    final account = Anime3rbAccountService(
      tokenStorage: _MemoryTokenStorage(storage),
      backend: accountBackend,
    );
    final service = Anime3rbLibraryService(
      storage: storage,
      accountService: account,
      backend: HttpAnime3rbLibraryBackend(_LivewireStubTransport()),
    );
    addTearDown(service.dispose);
    addTearDown(account.dispose);
    const watching = LibraryCategory.watching;
    const favorite = LibraryCategory.favorite;
    const completed = LibraryCategory.completed;
    String key(String id) =>
        'anime3rb_lib_v1:${base64Url.encode(utf8.encode(id))}';
    String shelf(int size) => jsonEncode({
      for (var index = 0; index < size; index++)
        'series-$index': {
          'item': {
            'title': 'أنمي $index',
            'url': 'https://anime3rb.com/titles/series-$index',
            'posterUrl': '',
            'tags': ['تجربة'],
            'headers': {'x-fixture': 'value'},
          },
          'category': 'watching',
          'favorite': index.isEven,
          'updatedAtMillis': index,
        },
    });

    await account.completeBrowserAuth(sessionCookie: 'fixture=first');
    await storage.setString(key('99'), shelf(180));
    expect(service.countForCategory(watching), 180);
    expect(service.countForCategory(favorite), 90);
    expect(service.countForCategory(completed), 8);
    final independent = service.itemsForCategory(watching);
    expect(independent.first.url, endsWith('/series-179'));
    independent.first.tags!.clear();
    independent.clear();
    expect(service.countForCategory(watching), 180);
    expect(service.itemsForCategory(watching).first.tags, ['تجربة']);

    await storage.setString(key('99'), shelf(3));
    expect(service.countForCategory(watching), 3);
    expect(service.countForCategory(favorite), 2);
    await storage.setString(key('99'), '{malformed');
    expect(service.countForCategory(watching), 99);
    await storage.setString(
      key('99'),
      jsonEncode({
        'valid': jsonDecode(shelf(1))['series-0'],
        'unreadable-item': {
          'item': {'title': 17},
        },
      }),
    );
    expect(service.countForCategory(watching), 99);
    expect(service.countForCategory(favorite), 0);
    await account.signOut(notifyRemote: false);
    expect(service.countForCategory(watching), 0);
    accountBackend.profile = const Anime3rbProfile(
      accountId: '100',
      userSlug: 'other',
      displayName: 'Other',
      counts: Anime3rbListCounts(watching: 12),
    );
    await storage.setString(key('100'), shelf(1));
    await account.completeBrowserAuth(sessionCookie: 'fixture=second');
    expect(service.countForCategory(watching), 1);
    await storage.setString(key('100'), null);
    expect(service.countForCategory(watching), 12);
  });

  test('Anime3rbLibraryService supports optimistic sync, outbox retry, rollback, and Witcher isolation', () async {
    final storage = _LocalLibraryStorage();
    await storage.setLibraryItemCategory(
      'https://animewitcher.com/anime/99',
      LibraryCategory.completed.storageKey,
    );

    final transport = _LivewireStubTransport();
    final accountService = Anime3rbAccountService(
      tokenStorage: _MemoryTokenStorage(storage),
      backend: _FakeAccountBackend(),
    );
    await accountService.completeBrowserAuth(sessionCookie: 's=1');

    final service = Anime3rbLibraryService(
      storage: storage,
      accountService: accountService,
      backend: HttpAnime3rbLibraryBackend(transport),
    );

    await service.refreshListsFromServer();
    expect(
      service.itemsForCategory(LibraryCategory.watching).single.url,
      onePiece.url,
    );
    expect(service.cachedUserRating(onePiece.url), 9);

    // Transient error queues pending category mutation and retries later.
    transport.failNextPostTransient = true;
    await service.setCategory(onePiece, LibraryCategory.notInterested);
    expect(
      service.cachedMembership(onePiece.url)?.category,
      LibraryCategory.notInterested,
    );
    expect(service.isItemPending(onePiece.url), isTrue);

    await service.retryPendingSync();
    expect(service.isItemPending(onePiece.url), isFalse);
    expect(transport.currentList, 'dropped');

    // Permanent rejection rolls rating back cleanly.
    transport.failNextPostPermanent = true;
    await expectLater(
      () => service.setUserRating(onePiece, 3),
      throwsA(isA<Anime3rbPermanentRejectionException>()),
    );
    expect(service.cachedUserRating(onePiece.url), 9);

    // Local Witcher storage remains untouched.
    expect(
      storage.getLibraryItemCategory('https://animewitcher.com/anime/99'),
      LibraryCategory.completed.storageKey,
    );

    await service.wipeLocalSessionData();
    expect(service.itemsForCategory(LibraryCategory.notInterested), isEmpty);
    expect(
      storage.getLibraryItemCategory('https://animewitcher.com/anime/99'),
      LibraryCategory.completed.storageKey,
    );
  });

  test('AnimeDetailsRatings enables rating for Anime3rb without Witcher id', () {
    final ratings = AnimeDetailsRatings.fromItem(onePiece);
    expect(ratings.isAnime3rb, isTrue);
    expect(ratings.canRate, isTrue);
    expect(ratings.witcherScore, 8.9);
  });

  testWidgets('Anime3rbAccountSection and DetailsRatingsRow render Anime3rb controls cleanly', (tester) async {
    final storage = _LocalLibraryStorage();
    final accountService = Anime3rbAccountService(
      tokenStorage: _MemoryTokenStorage(storage),
      backend: _FakeAccountBackend(),
    );
    final libraryService = Anime3rbLibraryService(
      storage: storage,
      accountService: accountService,
      backend: HttpAnime3rbLibraryBackend(_LivewireStubTransport()),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          anime3rbAccountServiceProvider.overrideWithValue(accountService),
          anime3rbLibraryServiceProvider.overrideWithValue(libraryService),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          home: Scaffold(
            body: ListView(
              children: [
                const Anime3rbAccountSection(),
                DetailsRatingsRow(item: onePiece),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('تسجيل الدخول إلى Anime3rb'), findsOneWidget);
    expect(find.text('تقييم أنمي عرب'), findsOneWidget);
    expect(find.text('التعليقات'), findsOneWidget);

    await tester.runAsync(
      () => accountService.completeBrowserAuth(sessionCookie: 's=1'),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('Tester (@tester)'), findsOneWidget);
  });
}
