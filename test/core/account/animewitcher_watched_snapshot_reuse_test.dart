import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_sync_ids.dart';
import 'package:animewitcher/core/account/firebase_auth_rest_client.dart';
import 'package:animewitcher/core/account/firebase_functions_rest_client.dart';
import 'package:animewitcher/core/account/firebase_storage_rest_client.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/app_diagnostics.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_diagnostics.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../support/memory_storage_service.dart';

const _profile = AnimeWitcherProfile(
  documentId: 'fixture-profile',
  uid: 'fixture-user',
  signInMethod: AnimeWitcherSignInMethod.email,
  email: 'fixture@example.invalid',
  userName: 'Fixture',
  providerIds: ['password'],
);
const _sessionsKey = 'animewitcher_account_session_v1';
const _profileKey = 'animewitcher_account_profile_v1';
const _pendingEpisodeKey = 'animewitcher_account_pending_watched_v1';
const _episodes = 'episodes_watched';
const _chapters = 'chapters_watched';
const _resume = 'continue_watching';

class _AccountStorage extends MemoryStorageService {
  int pendingReads = 0;
  bool failPendingRead = false;
  Completer<void>? pendingWriteHold;

  @override
  String? getString(String key) {
    if (key == _pendingEpisodeKey) {
      pendingReads++;
      if (failPendingRead) throw StateError('fixture read failure');
    }
    return super.getString(key);
  }

  @override
  Future<void> setString(String key, String? value) async {
    final hold = key == _pendingEpisodeKey ? pendingWriteHold : null;
    if (hold == null) {
      await super.setString(key, value);
      return;
    }
    final existed = settings.containsKey(key);
    final previous = settings[key];
    if (value == null) {
      settings.remove(key);
    } else {
      settings[key] = value;
    }
    try {
      await hold.future;
    } catch (_) {
      if (existed) {
        settings[key] = previous;
      } else {
        settings.remove(key);
      }
      rethrow;
    }
  }

  @override
  List<MultimediaItem> getLibraryItems({String? category}) => const [];

  @override
  List<Map<String, dynamic>> getContinueWatching() => const [];

  @override
  Future<void> remove(String key) async {
    settings.remove(key);
  }
}

class _RouteStorage extends StorageService {
  int pendingReads = 0;
  bool rejectPendingWrite = false;
  bool rejectPendingRead = false;
  final pendingWrites = <String?>[];
  final failure = StateError('fixture pending persistence failure');

  @override
  String? getString(String key) {
    if (key == _pendingEpisodeKey) {
      pendingReads++;
      if (rejectPendingRead) throw failure;
    }
    return super.getString(key);
  }

  @override
  Future<void> setString(String key, String? value) async {
    if (key == _pendingEpisodeKey && rejectPendingWrite) throw failure;
    await super.setString(key, value);
    if (key == _pendingEpisodeKey) pendingWrites.add(value);
  }
}

class _SecureStorage extends SecureTokenStorage {
  _SecureStorage(super.storage);

  final values = <String, String>{};

  void seed(String token, {AnimeWitcherProfile profile = _profile}) {
    values[_sessionsKey] = jsonEncode(
      AnimeWitcherSession(
        uid: profile.uid,
        idToken: token,
        refreshToken: 'fixture-refresh',
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
        signInMethod: profile.signInMethod,
        email: profile.email,
        providerIds: profile.providerIds,
      ).toJson(),
    );
    values[_profileKey] = jsonEncode(profile.toJson());
  }

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

Dio _offlineTransport() => Dio()
  ..interceptors.add(
    InterceptorsWrapper(
      onRequest: (request, handler) => handler.reject(
        DioException(
          requestOptions: request,
          error: StateError('Network is disabled for this test'),
        ),
      ),
    ),
  );

class _Auth extends FirebaseAuthRestClient {
  _Auth(Dio dio) : super(dio: dio);

  @override
  Future<Map<String, dynamic>> lookup(String idToken) async => {
    'emailVerified': true,
    'email': _profile.email,
    'providerUserInfo': [
      {'providerId': 'password'},
    ],
  };

  @override
  Future<void> signOut() async {}
}

class _Functions extends FirebaseFunctionsRestClient {
  _Functions(Dio dio) : super(dio: dio);

  @override
  Future<void> syncNewAuthEmailToFirestore(String idToken) async {}
}

class _Counts {
  int rebuiltSets = 0;
  int projectedIds = 0;
}

// Tracks the normalization pass at the fake transport's decoded-list boundary.
// Does not count Firestore decoding, transport work, or process allocation.
class _CountedIds extends ListBase<Object?> {
  _CountedIds(this.values, this.counts);

  final List<Object?> values;
  final _Counts counts;

  @override
  int get length => values.length;

  @override
  set length(int _) => throw UnsupportedError('read-only fixture');

  @override
  Object? operator [](int index) => values[index];

  @override
  void operator []=(int index, Object? value) =>
      throw UnsupportedError('read-only fixture');

  @override
  Iterable<T> map<T>(T Function(Object?) toElement) {
    counts.rebuiltSets++;
    counts.projectedIds += values.length;
    return values.map(toElement);
  }
}

class _SnapshotHold {
  final release = Completer<void>();
  final started = Completer<void>();
  int _watchedReads = 0;

  Future<void> onRead() async {
    if (++_watchedReads == 2) started.complete();
    await release.future;
  }
}

FirestoreDocument _doc(
  String field,
  String id,
  Object? values, {
  bool all = false,
}) => FirestoreDocument(
  id: id,
  path: 'users/${_profile.documentId}/$field/$id',
  fields: {field: values, if (all) 'all_eps_watched': true},
);

class _Firestore extends FirestoreRestClient {
  _Firestore(Dio dio) : super(dio: dio);

  final snapshots = <String, List<FirestoreDocument>>{
    _episodes: [],
    _chapters: [],
    _resume: [],
  };
  final reads = <String>[];
  final writes = <(String, List<dynamic>, bool)>[];
  _SnapshotHold? hold;

  @override
  Future<List<FirestoreDocument>> queryByStringField({
    required String collectionId,
    required String field,
    required String value,
    required String idToken,
    int limit = 20,
  }) async {
    expect((collectionId, field, value), ('users', 'uid', _profile.uid));
    return const [
      FirestoreDocument(
        id: 'fixture-profile',
        path: 'users/fixture-profile',
        fields: {'uid': 'fixture-user', 'user_name': 'Fixture'},
      ),
    ];
  }

  @override
  Future<List<FirestoreDocument>> listDocuments(
    String collectionPath,
    String idToken, {
    int pageSize = 100,
  }) async {
    final collection = collectionPath.split('/').last;
    if (collectionPath != 'users/${_profile.documentId}/$collection' ||
        !snapshots.containsKey(collection)) {
      throw StateError('Unexpected collection: $collectionPath');
    }
    reads.add(collection);
    final result = snapshots[collection]!;
    if (collection != _resume) await hold?.onRead();
    return result;
  }

  @override
  Future<FirestoreDocument?> getDocument(String path, String idToken) async {
    for (final docs in snapshots.values) {
      for (final doc in docs) {
        if (doc.path == path) return doc;
      }
    }
    return null;
  }

  @override
  Future<void> transformArrayFieldValues(
    String path, {
    required String idToken,
    required String field,
    required Iterable<dynamic> values,
    required bool append,
    Map<String, dynamic> baseFields = const {},
  }) async {
    expect(idToken, 'fixture-token');
    expect(path, startsWith('users/${_profile.documentId}/$field/'));
    writes.add((field, values.toList(), append));
  }
}

class _RouteFirestore extends _Firestore {
  _RouteFirestore(super.dio);

  final documentReads = <(String, String)>[];
  final transformPaths = <String>[];
  void Function()? beforeTransform;

  @override
  Future<FirestoreDocument?> getDocument(String path, String idToken) {
    documentReads.add((path, idToken));
    return super.getDocument(path, idToken);
  }

  @override
  Future<void> transformArrayFieldValues(
    String path, {
    required String idToken,
    required String field,
    required Iterable<dynamic> values,
    required bool append,
    Map<String, dynamic> baseFields = const {},
  }) {
    transformPaths.add(path);
    beforeTransform?.call();
    return super.transformArrayFieldValues(path, idToken: idToken,
      field: field, values: values, append: append, baseFields: baseFields);
  }
}

class _UnwatchStorage extends _RouteStorage {
  _UnwatchStorage(this.events);

  final List<String> events;
  int pendingRemovals = 0;

  @override
  Future<void> setString(String key, String? value) async {
    await super.setString(key, value);
    if (key == _pendingEpisodeKey) events.add('persist');
  }

  @override
  Future<void> remove(String key) async {
    await super.remove(key);
    if (key == _pendingEpisodeKey) {
      pendingRemovals++;
      events.add('remove');
    }
  }
}

/// Simulates an actual authoritative arrayRemove followed by its point GET.
/// The production account service, queue, and journal run unchanged.
class _UnwatchFirestore extends _RouteFirestore {
  _UnwatchFirestore(super.dio, this.events);

  final List<String> events;
  final baseFieldsSeen = <Map<String, dynamic>>[];
  Object? rejectInitialRead;
  Object? rejectTransform;
  Object? rejectConfirmation;
  void Function()? beforeConfirmation;
  Completer<void>? confirmationHold;
  Completer<void>? confirmationStarted;
  bool _needsConfirmation = false;

  @override
  Future<FirestoreDocument?> getDocument(String path, String idToken) async {
    final result = await super.getDocument(path, idToken);
    if (_needsConfirmation) {
      _needsConfirmation = false;
      events.add('confirm');
      beforeConfirmation?.call();
      final error = rejectConfirmation;
      if (error != null) throw error;
      confirmationStarted?.complete();
      await confirmationHold?.future;
    } else {
      final error = rejectInitialRead;
      if (error != null) throw error;
    }
    return result;
  }

  @override
  Future<void> transformArrayFieldValues(
    String path, {
    required String idToken,
    required String field,
    required Iterable<dynamic> values,
    required bool append,
    Map<String, dynamic> baseFields = const {},
  }) async {
    events.add('transform');
    final error = rejectTransform;
    if (error != null) throw error;
    final submitted = values.toList();
    baseFieldsSeen.add(Map<String, dynamic>.of(baseFields));
    await super.transformArrayFieldValues(path, idToken: idToken,
      field: field, values: submitted, append: append, baseFields: baseFields);
    final docs = snapshots[field]!;
    final index = docs.indexWhere((doc) => doc.path == path);
    final old = docs[index];
    final next = List<dynamic>.of(old.fields[field] as List);
    if (append) {
      for (final value in submitted) {
        if (!next.contains(value)) next.add(value);
      }
    } else {
      next.removeWhere(submitted.contains);
    }
    docs[index] = FirestoreDocument(id: old.id, path: old.path,
      fields: {...old.fields, ...baseFields, field: next});
    _needsConfirmation = !append;
  }
}

class _FailingWatchSnapshot extends SetBase<String> {
  _FailingWatchSnapshot(this.failure);
  final StateError failure;
  int iterations = 0;

  @override
  Iterator<String> get iterator {
    iterations++;
    throw failure;
  }

  @override
  Set<String> toSet() {
    iterations++;
    throw failure;
  }

  @override
  int get length => 1;

  @override
  bool contains(Object? element) => element == 'old';

  @override
  String? lookup(Object? element) => contains(element) ? 'old' : null;

  @override
  bool add(String value) => throw UnsupportedError('fixture set');

  @override
  bool remove(Object? value) => throw UnsupportedError('fixture set');
}

class _VirtualUnwatchAccount extends AnimeWitcherAccountService {
  _VirtualUnwatchAccount({
    required super.storage,
    required super.secureStorage,
    super.auth,
    super.firestore,
    super.cloudStorage,
    super.functions,
    super.diagnostics,
  });

  final watchedReads = <(String, bool)>[];
  final failingSnapshot = _FailingWatchSnapshot(StateError('fixture virtual iterator failure'));

  @override
  Future<Set<String>> watchedEpisodeIds(String mainUrl, {bool refresh = false}) async {
    watchedReads.add((mainUrl, refresh));
    return failingSnapshot;
  }
}

typedef _EpisodeRouteFixture = ({String url, String id});

_EpisodeRouteFixture _routeFixture(int i) {
  switch (i % 6) {
    case 0:
      final id = 'ep-$i';
      return (url: 'anime|$id', id: id);
    case 1:
      final id = 'ep-$i عربي 😀';
      return (url: AnimeWitcherSyncIds.episodeUrl('anime', id), id: id);
    case 2:
      final id = 'ep-$i|alt|dub';
      return (url: AnimeWitcherSyncIds.episodeUrl('anime', id), id: id);
    case 3:
      final id = 'ep-$i|literal|tail';
      return (url: ' anime| $id \t ', id: id);
    case 4:
      final id = 'ep-$i%zz|special';
      return (url: 'anime|$id', id: id);
    default:
      final id = 'ep-$i%20';
      return (url: 'anime|ep-$i%2520', id: id);
  }
}

String _episodeJournalKey(String id) => 'anime|${Uri.encodeComponent(id)}';

String _routeDigest(String raw) => sha256.convert(utf8.encode(raw)).toString();

class _Fixture {
  _Fixture({JsonDecoder pendingWatchedDecoder = const JsonDecoder()}) {
    secure = _SecureStorage(storage)..seed('fixture-token');
    final offline = _offlineTransport();
    firestore = _Firestore(offline);
    service = AnimeWitcherAccountService(
      storage: storage,
      secureStorage: secure,
      auth: _Auth(offline),
      firestore: firestore,
      cloudStorage: FirebaseStorageRestClient(dio: offline),
      functions: _Functions(offline),
      diagnostics: AppDiagnostics(sink: const NoopDownloadDiagnosticsV2()),
      pendingWatchedDecoder: pendingWatchedDecoder,
    );
  }

  final storage = _AccountStorage();
  late final _Firestore firestore;
  late final _SecureStorage secure;
  late final AnimeWitcherAccountService service;

  Future<void> startup() async {
    expect((await service.restoreCachedSession()).isSignedIn, isTrue);
    expect(firestore.reads, isEmpty);
    expect((await service.refreshRestoredSession()).isSignedIn, isTrue);
    expect(firestore.reads, unorderedEquals([_episodes, _chapters, _resume]));
  }

  bool episodeCached(String anime, String episode) =>
      service.isEpisodeWatchedCached(
        AnimeWitcherSyncIds.mainUrl(anime),
        AnimeWitcherSyncIds.episodeUrl(anime, episode),
      );

  Future<Set<String>> episodes(String anime) =>
      service.watchedEpisodeIds(AnimeWitcherSyncIds.mainUrl(anime));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reopened unwatch journal confirms every removal without a provisional cache publish', () async {
    final root = await Directory.systemTemp.createTemp('aw-unwatch-copy-');
    Hive.init(root.path);
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    const boxName = 'episode_unwatch_copy_fixture';
    var box = await Hive.openBox<dynamic>(boxName);
    await box.put('fixture-unrelated-setting', 'unchanged');
    await box.close();
    box = await Hive.openBox<dynamic>(boxName);
    final events = <String>[];
    final storage = _UnwatchStorage(events)..debugBindSettingsBox(box);
    final secure = _SecureStorage(storage)..seed('fixture-token');
    final offline = _offlineTransport();
    addTearDown(() => offline.close(force: true));
    final firestore = _UnwatchFirestore(offline, events);
    const initialCount = 1100;
    const removals = 100;
    final mainUrl = AnimeWitcherSyncIds.mainUrl('anime');
    final documentPath = 'users/${_profile.documentId}/$_episodes/anime';
    final routes = List<_EpisodeRouteFixture>.generate(initialCount, _routeFixture);
    final original = routes.map((route) => route.id).toList();
    expect(original.toSet(), hasLength(initialCount));
    firestore.snapshots[_episodes] = [_doc(_episodes, 'anime', original)];
    final service = AnimeWitcherAccountService(storage: storage, secureStorage: secure,
      auth: _Auth(offline), firestore: firestore, cloudStorage: FirebaseStorageRestClient(dio: offline),
      functions: _Functions(offline), diagnostics: AppDiagnostics(sink: const NoopDownloadDiagnosticsV2()));
    expect((await service.restoreCachedSession()).isSignedIn, isTrue);
    final held = await service.watchedEpisodeIds(mainUrl);
    expect(held, orderedEquals(original));
    expect(() => held.add('outside'), throwsUnsupportedError);
    final stableDigests = <String>[];
    final observedRevisions = <String>{};
    String? pendingAtTransform;
    var index = 0;
    firestore.beforeTransform = () {
      final route = routes[index];
      final wire = box.get(_pendingEpisodeKey) as String;
      final decoded = jsonDecode(wire) as Map<String, dynamic>;
      final row = decoded[_episodeJournalKey(route.id)] as Map<String, dynamic>;
      final revision = row['revision'] as String;
      expect(revision, isNotEmpty);
      expect(observedRevisions.add(revision), isTrue);
      final expected = {
        _episodeJournalKey(route.id): {
          'anime_id': 'anime', 'episode_id': route.id, 'main_url': mainUrl,
          'episode_url': route.url, 'watched': false, 'anime_type': 'anime',
          'owner_uid': _profile.uid, 'revision': revision,
        },
      };
      expect(wire, jsonEncode(expected));
      expect(storage.pendingWrites.last, wire);
      expect(service.isEpisodeWatchedCached(mainUrl, route.url), isTrue);
      pendingAtTransform = wire;
      // The generated revision is the only wall-clock-derived value. Verify
      // all actual persisted bytes first, then normalize it for paired hashing.
      row['revision'] = 'REVISION';
      stableDigests.add(_routeDigest(jsonEncode(decoded)));
    };
    firestore.beforeConfirmation = () {
      expect(box.get(_pendingEpisodeKey), pendingAtTransform);
      expect(service.isEpisodeWatchedCached(mainUrl, routes[index].url), isTrue);
    };

    // UNWATCH_DISCARDED_COPY_TRACE_BEGIN
    for (index = 0; index < removals; index++) {
      final route = routes[index];
      await service.setEpisodeWatched(
        mainUrl: mainUrl, episodeUrl: route.url, watched: false,
      );
      expect(box.containsKey(_pendingEpisodeKey), isFalse);
      expect(service.isEpisodeWatchedCached(mainUrl, route.url), isFalse);
      expect(service.isEpisodeWatchedCached(mainUrl, routes[index + 1].url), isTrue);
    }
    // UNWATCH_DISCARDED_COPY_TRACE_END

    expect(storage.pendingReads, removals * 2);
    expect(storage.pendingWrites, hasLength(removals));
    expect(storage.pendingRemovals, removals);
    expect(events, [
      for (var i = 0; i < removals; i++) ...['persist', 'transform', 'confirm', 'remove'],
    ]);
    expect(firestore.documentReads, [
      for (var i = 0; i <= removals; i++) (documentPath, 'fixture-token'),
    ]);
    expect(firestore.transformPaths, List.filled(removals, documentPath));
    expect(firestore.writes, hasLength(removals));
    for (var i = 0; i < removals; i++) {
      expect(firestore.writes[i].$1, _episodes);
      expect(firestore.writes[i].$2, [routes[i].id]);
      expect(firestore.writes[i].$3, isFalse);
    }
    expect(firestore.baseFieldsSeen, List.generate(removals, (_) => <String, dynamic>{}));
    expect(firestore.reads, isEmpty);
    final current = await service.watchedEpisodeIds(mainUrl);
    expect(current, orderedEquals(original.skip(removals)));
    expect(held, orderedEquals(original));
    expect(() => current.remove(original.last), throwsUnsupportedError);
    expect(box.get('fixture-unrelated-setting'), 'unchanged');
    debugPrint('UNWATCH_DISCARDED_COPY_WIRE initial=$initialCount removals=$removals '
      'gets=${firestore.documentReads.length} transforms=${firestore.writes.length} '
      'pendingReads=${storage.pendingReads} pendingWrites=${storage.pendingWrites.length} '
      'pendingRemoves=${storage.pendingRemovals} '
      'idsSha=${_routeDigest(jsonEncode(current.toList()))} '
      'heldSha=${_routeDigest(jsonEncode(held.toList()))} '
      'journalSha=${_routeDigest(jsonEncode(stableDigests))} '
      'eventsSha=${_routeDigest(jsonEncode(events))}');

    // Existing initial-read, remote-transform, and confirmation failures
    // leave the local cache and the correctly owner-scoped outbox unchanged.
    firestore.beforeTransform = null;
    firestore.beforeConfirmation = null;
    final failure = StateError('fixture remote failure');
    final route = routes[removals];
    final key = _episodeJournalKey(route.id);
    storage.rejectPendingWrite = true;
    await expectLater(service.setEpisodeWatched(
      mainUrl: mainUrl, episodeUrl: route.url, watched: false,
    ), throwsA(same(storage.failure)));
    storage.rejectPendingWrite = false;
    expect(box.containsKey(_pendingEpisodeKey), isFalse);
    expect(firestore.writes, hasLength(removals));

    firestore.rejectTransform = failure;
    await expectLater(service.setEpisodeWatched(
      mainUrl: mainUrl, episodeUrl: route.url, watched: false,
    ), throwsA(same(failure)));
    final failedWire = box.get(_pendingEpisodeKey) as String;
    final failed = (jsonDecode(failedWire) as Map<String, dynamic>)[key] as Map;
    expect(failed['owner_uid'], _profile.uid);
    expect(failed['watched'], isFalse);
    expect(service.isEpisodeWatchedCached(mainUrl, route.url), isTrue);
    expect(firestore.writes, hasLength(removals));
    firestore.rejectTransform = null;

    firestore.rejectConfirmation = failure;
    await expectLater(service.setEpisodeWatched(
      mainUrl: mainUrl, episodeUrl: route.url, watched: false,
    ), throwsA(same(failure)));
    expect(service.isEpisodeWatchedCached(mainUrl, route.url), isTrue);
    expect((jsonDecode(box.get(_pendingEpisodeKey) as String) as Map)[key], isNotNull);
    expect(firestore.writes, hasLength(removals + 1));
    firestore.rejectConfirmation = null;
    await service.setEpisodeWatched(mainUrl: mainUrl, episodeUrl: route.url, watched: false);
    expect(box.containsKey(_pendingEpisodeKey), isFalse);
    expect(service.isEpisodeWatchedCached(mainUrl, route.url), isFalse);
    expect(current, orderedEquals(original.skip(removals)));

    final coldUrl = AnimeWitcherSyncIds.mainUrl('cold');
    final coldEpisode = AnimeWitcherSyncIds.episodeUrl('cold', 'cold-episode');
    firestore.snapshots[_episodes]!.add(_doc(_episodes, 'cold', ['cold-episode']));
    final submittedBeforeCold = firestore.writes.length;
    firestore.rejectInitialRead = failure;
    await expectLater(service.setEpisodeWatched(
      mainUrl: coldUrl, episodeUrl: coldEpisode, watched: false,
    ), throwsA(same(failure)));
    expect(firestore.writes, hasLength(submittedBeforeCold));
    final coldPending = jsonDecode(box.get(_pendingEpisodeKey) as String) as Map;
    final coldRow = coldPending['cold|cold-episode'] as Map;
    expect(coldRow['owner_uid'], _profile.uid);
    expect(coldRow['watched'], isFalse);
    firestore.rejectInitialRead = null;
    await service.setEpisodeWatched(mainUrl: coldUrl, episodeUrl: coldEpisode, watched: false);
    expect(firestore.writes, hasLength(submittedBeforeCold + 1));
    expect(box.containsKey(_pendingEpisodeKey), isFalse);
    expect(service.isEpisodeWatchedCached(coldUrl, coldEpisode), isFalse);

    // A real confirmation response for an old profile must not replace
    // another profile's cache while the confirmation GET is in flight.
    final hold = firestore.confirmationHold = Completer<void>();
    final started = firestore.confirmationStarted = Completer<void>();
    final lateRoute = routes[removals + 1];
    final late = service.setEpisodeWatched(
      mainUrl: mainUrl, episodeUrl: lateRoute.url, watched: false,
    );
    final other = _profile.copyWith(uid: 'other-owner', documentId: 'other-profile');
    try {
      await started.future.timeout(const Duration(seconds: 10));
      await service.signOut();
      secure.seed('other-token', profile: other);
      expect((await service.restoreCachedSession()).isSignedIn, isTrue);
      firestore.snapshots[_episodes]!.add(FirestoreDocument(
        id: 'anime', path: 'users/${other.documentId}/$_episodes/anime',
        fields: {_episodes: ['other-only']},
      ));
      expect(await service.watchedEpisodeIds(mainUrl), {'other-only'});
    } finally {
      hold.complete();
    }
    await late;
    expect(await service.watchedEpisodeIds(mainUrl), {'other-only'});
    expect(service.isEpisodeWatchedCached(mainUrl, lateRoute.url), isFalse);
    expect(held, orderedEquals(original));
    // Acknowledged old-owner mutations continue to clear their own journal.
    expect(box.containsKey(_pendingEpisodeKey), isFalse);
    await box.close();
    box = await Hive.openBox<dynamic>(boxName);
    expect(box.containsKey(_pendingEpisodeKey), isFalse);
    expect(box.get('fixture-unrelated-setting'), 'unchanged');
  });

  test('virtual watched snapshot iteration failure still prevents an unwatch write', () async {
    final root = await Directory.systemTemp.createTemp('aw-virtual-unwatch-');
    Hive.init(root.path);
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    const name = 'virtual_unwatch_copy_fixture';
    var box = await Hive.openBox<dynamic>(name);
    await box.close();
    box = await Hive.openBox<dynamic>(name);
    final storage = _RouteStorage()..debugBindSettingsBox(box);
    final secure = _SecureStorage(storage)..seed('fixture-token');
    final offline = _offlineTransport();
    addTearDown(() => offline.close(force: true));
    final firestore = _RouteFirestore(offline);
    final service = _VirtualUnwatchAccount(storage: storage, secureStorage: secure,
      auth: _Auth(offline), firestore: firestore, cloudStorage: FirebaseStorageRestClient(dio: offline),
      functions: _Functions(offline), diagnostics: AppDiagnostics(sink: const NoopDownloadDiagnosticsV2()));
    expect((await service.restoreCachedSession()).isSignedIn, isTrue);
    final mainUrl = AnimeWitcherSyncIds.mainUrl('anime');
    final episodeUrl = AnimeWitcherSyncIds.episodeUrl('anime', 'old');
    await expectLater(service.setEpisodeWatched(
      mainUrl: mainUrl, episodeUrl: episodeUrl, watched: false,
    ), throwsA(same(service.failingSnapshot.failure)));
    expect(service.watchedReads, [(mainUrl, false)]);
    expect(service.failingSnapshot.iterations, greaterThan(0));
    expect(firestore.writes, isEmpty);
    expect(firestore.documentReads, isEmpty);
    expect(firestore.transformPaths, isEmpty);
    final durable = box.get(_pendingEpisodeKey) as String;
    final row = (jsonDecode(durable) as Map<String, dynamic>)[_episodeJournalKey('old')] as Map;
    expect(row['owner_uid'], _profile.uid);
    expect(row['watched'], isFalse);
    expect(row['episode_id'], 'old');
    expect(storage.pendingWrites, [durable]);
    await box.close();
    box = await Hive.openBox<dynamic>(name);
    expect(box.get(_pendingEpisodeKey), durable);
  });

  test('reopened episode routes preserve cached and pending membership and exact durable IDs', () async {
    final root = await Directory.systemTemp.createTemp('aw-episode-route-lookup-');
    Hive.init(root.path);
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    const boxName = 'episode_route_lookup_fixture';
    const count = 600;
    const passes = 10;
    final mainUrl = AnimeWitcherSyncIds.mainUrl('anime');
    final routes = List<_EpisodeRouteFixture>.generate(count, _routeFixture);
    final pendingRows = <String, Map<String, dynamic>>{
      for (var i = 0; i < count; i++) _episodeJournalKey(routes[i].id): {
        if (i % 4 == 0) 'owner_uid': _profile.uid,
        if (i % 4 == 1) 'owner_uid': 'other-owner',
        if (i % 4 == 3) 'owner_uid': '  ',
        'watched': i.isEven,
      },
    };
    expect(pendingRows.length, count);
    final original = jsonEncode(pendingRows);
    var box = await Hive.openBox<dynamic>(boxName);
    await box.put(_pendingEpisodeKey, original);
    await box.close();
    box = await Hive.openBox<dynamic>(boxName);
    final storage = _RouteStorage()..debugBindSettingsBox(box);
    final secure = _SecureStorage(storage)..seed('fixture-token');
    final offline = _offlineTransport();
    addTearDown(() => offline.close(force: true));
    final firestore = _RouteFirestore(offline);
    final cloudIds = [for (var i = 0; i < count; i++) if (i % 3 == 0) routes[i].id];
    firestore.snapshots[_episodes] = [_doc(_episodes, 'anime', cloudIds)];
    final service = AnimeWitcherAccountService(storage: storage, secureStorage: secure,
      auth: _Auth(offline), firestore: firestore, cloudStorage: FirebaseStorageRestClient(dio: offline),
      functions: _Functions(offline), diagnostics: AppDiagnostics(sink: const NoopDownloadDiagnosticsV2()));
    expect((await service.restoreCachedSession()).isSignedIn, isTrue);
    expect(await service.watchedEpisodeIds(mainUrl), cloudIds.toSet());
    final documentPath = 'users/${_profile.documentId}/episodes_watched/anime';
    expect(firestore.documentReads, [(documentPath, 'fixture-token')]);
    expect(firestore.reads, isEmpty);
    final decodedIds = [for (final route in routes)
      AnimeWitcherSyncIds.episodeIdFromUrl(route.url)];
    expect(decodedIds, routes.map((route) => route.id).toList());
    storage.pendingReads = 0;
    final observed = <List<bool>>[];

    // EPISODE_ROUTE_SPLIT_TRACE_BEGIN
    for (var pass = 0; pass < passes; pass++) {
      for (var i = 0; i < count; i++) {
        final route = routes[i];
        final watched = service.isEpisodeWatchedCached(mainUrl, route.url);
        final pending = service.hasPendingEpisodeWatched(mainUrl, route.url);
        expect(watched, i % 3 == 0, reason: route.url);
        expect(pending, i % 4 != 1, reason: route.url);
        observed.add([watched, pending]);
      }
    }
    // EPISODE_ROUTE_SPLIT_TRACE_END

    expect(storage.pendingReads, count * passes);
    expect(storage.pendingWrites, isEmpty);
    expect(firestore.documentReads, [(documentPath, 'fixture-token')]);
    expect(firestore.reads, isEmpty);
    expect(firestore.writes, isEmpty);
    expect(box.get(_pendingEpisodeKey), original);
    debugPrint('EPISODE_ROUTE_SPLIT_WIRE rows=$count calls=${count * passes * 2} '
      'pendingReads=${storage.pendingReads} gets=${firestore.documentReads.length} '
      'idsSha=${_routeDigest(jsonEncode(decodedIds))} '
      'answersSha=${_routeDigest(jsonEncode(observed))} '
      'pendingSha=${_routeDigest(box.get(_pendingEpisodeKey) as String)}');

    // The actual mutation uses the decoded ID for both the encoded journal
    // key and the remote array value, even with a literal pipe or bad percent.
    const rawAlias = ' anime| new|raw%zz|tail  ';
    const aliasId = 'new|raw%zz|tail';
    final aliasKey = _episodeJournalKey(aliasId);
    final encodedAlias = AnimeWitcherSyncIds.episodeUrl('anime', aliasId);
    expect(service.isEpisodeWatchedCached(mainUrl, rawAlias), isFalse);
    expect(service.hasPendingEpisodeWatched(mainUrl, encodedAlias), isFalse);
    storage.rejectPendingWrite = true;
    await expectLater(service.setEpisodeWatched(mainUrl: mainUrl,
      episodeUrl: rawAlias, watched: true), throwsA(same(storage.failure)));
    expect(box.get(_pendingEpisodeKey), original);
    expect(storage.pendingWrites, isEmpty);
    expect(firestore.writes, isEmpty);
    expect(service.isEpisodeWatchedCached(mainUrl, rawAlias), isFalse);
    expect(service.hasPendingEpisodeWatched(mainUrl, rawAlias), isFalse);

    storage.rejectPendingWrite = false;
    String? durableAtTransform;
    firestore.beforeTransform = () {
      durableAtTransform = box.get(_pendingEpisodeKey) as String;
      expect(service.hasPendingEpisodeWatched(mainUrl, rawAlias), isTrue);
      expect(service.hasPendingEpisodeWatched(mainUrl, encodedAlias), isTrue);
    };
    await service.setEpisodeWatched(mainUrl: mainUrl, episodeUrl: rawAlias, watched: true);
    expect(firestore.transformPaths, [documentPath]);
    expect(firestore.writes, hasLength(1));
    expect(firestore.writes.single.$1, _episodes);
    expect(firestore.writes.single.$2, [aliasId]);
    expect(firestore.writes.single.$3, isTrue);
    final durable = jsonDecode(durableAtTransform!) as Map<String, dynamic>;
    final aliasRow = durable[aliasKey] as Map<String, dynamic>;
    final revision = aliasRow['revision'] as String;
    expect(revision, isNotEmpty);
    final expectedDurable = <String, Map<String, dynamic>>{
      ...pendingRows,
      aliasKey: {
        'anime_id': 'anime', 'episode_id': aliasId, 'main_url': mainUrl,
        'episode_url': rawAlias, 'watched': true, 'anime_type': 'anime',
        'owner_uid': _profile.uid, 'revision': revision,
      },
    };
    expect(durableAtTransform, jsonEncode(expectedDurable));
    expect(storage.pendingWrites, [jsonEncode(expectedDurable), original]);
    expect(box.get(_pendingEpisodeKey), original);
    expect(service.isEpisodeWatchedCached(mainUrl, rawAlias), isTrue);
    expect(service.isEpisodeWatchedCached(mainUrl, encodedAlias), isTrue);
    expect(service.hasPendingEpisodeWatched(mainUrl, encodedAlias), isFalse);
    expect(firestore.documentReads, [(documentPath, 'fixture-token')]);
    // Revision is the only wall-clock-derived field of this exact real write.
    aliasRow['revision'] = 'REVISION';
    debugPrint('EPISODE_ROUTE_MUTATION_WIRE '
      'durableSha=${_routeDigest(jsonEncode(durable))} '
      'restoredSha=${_routeDigest(box.get(_pendingEpisodeKey) as String)}');

    final changed = <String, Map<String, dynamic>>{
      ...pendingRows,
      _episodeJournalKey(routes[0].id): {'owner_uid': 'other-owner'},
      _episodeJournalKey(routes[1].id): {'owner_uid': _profile.uid},
    };
    final changedRaw = jsonEncode(changed);
    await box.put(_pendingEpisodeKey, changedRaw);
    expect(service.hasPendingEpisodeWatched(mainUrl, routes[0].url), isFalse);
    expect(service.hasPendingEpisodeWatched(mainUrl, routes[1].url), isTrue);
    storage.rejectPendingRead = true;
    expect(() => service.hasPendingEpisodeWatched(mainUrl, routes[1].url),
      throwsA(same(storage.failure)));
    storage.rejectPendingRead = false;
    expect(service.hasPendingEpisodeWatched(mainUrl, routes[1].url), isTrue);

    await service.signOut();
    expect(service.isEpisodeWatchedCached(mainUrl, encodedAlias), isFalse);
    expect(service.hasPendingEpisodeWatched(mainUrl, routes[1].url), isFalse);
    expect(service.hasPendingEpisodeWatched(mainUrl, routes[2].url), isTrue,
      reason: 'Existing ownerless pending membership remains visible as a guest.');
    final other = _profile.copyWith(uid: 'other-owner', documentId: 'other-profile');
    secure.seed('other-token', profile: other);
    expect((await service.restoreCachedSession()).isSignedIn, isTrue);
    final otherPath = 'users/${other.documentId}/episodes_watched/anime';
    firestore.snapshots[_episodes]!.add(FirestoreDocument(id: 'anime', path: otherPath,
      fields: {_episodes: [routes[1].id]}));
    expect(await service.watchedEpisodeIds(mainUrl), {routes[1].id});
    expect(service.isEpisodeWatchedCached(mainUrl, routes[0].url), isFalse);
    expect(service.isEpisodeWatchedCached(mainUrl, routes[1].url), isTrue);
    expect(service.hasPendingEpisodeWatched(mainUrl, routes[0].url), isTrue);
    expect(service.hasPendingEpisodeWatched(mainUrl, routes[1].url), isFalse);
    expect(firestore.documentReads, [(documentPath, 'fixture-token'), (otherPath, 'other-token')]);
    await box.close();
    box = await Hive.openBox<dynamic>(boxName);
    storage.debugBindSettingsBox(box);
    expect(box.get(_pendingEpisodeKey), changedRaw);
    expect(service.hasPendingEpisodeWatched(mainUrl, routes[0].url), isTrue);
    expect(service.hasPendingEpisodeWatched(mainUrl, routes[1].url), isFalse);
    expect(storage.pendingWrites, hasLength(2));
  });

  test('pending watched reads reuse only the current live wire projection', () async {
    var decodes = 0;
    final fixture = _Fixture(pendingWatchedDecoder: JsonDecoder((key, value) {
      if (key == null) decodes++;
      return value;
    }));
    expect((await fixture.service.restoreCachedSession()).isSignedIn, isTrue);
    final mainUrl = AnimeWitcherSyncIds.mainUrl('anime');
    bool pending(String id) => fixture.service.hasPendingEpisodeWatched(
      mainUrl, AnimeWitcherSyncIds.episodeUrl('anime', id),
    );
    final raw = jsonEncode({
      for (var i = 0; i < 240; i++) 'anime|ep-$i': {
        if (i % 4 == 0) 'owner_uid': _profile.uid,
        if (i % 4 == 1) 'owner_uid': 'other-owner',
        if (i % 4 == 3) 'owner_uid': '  ',
        'watched': false,
      },
      'anime|scalar': 7,
    });
    await fixture.storage.setString(_pendingEpisodeKey, raw);
    fixture.storage.pendingReads = 0;
    for (var repeat = 0; repeat < 10; repeat++) {
      for (var i = 0; i < 150; i++) {
        expect(pending('ep-$i'), i % 4 != 1);
      }
    }
    expect(fixture.storage.pendingReads, 1500);
    expect(decodes, 1, reason: '1500 live raw reads of 240 rows need one decode');
    expect(fixture.service.hasPendingEpisodeWatched('https://fixture.invalid', 'anime|ep-0'), isFalse);
    expect(fixture.service.hasPendingEpisodeWatched(mainUrl, 'invalid'), isFalse);
    expect(fixture.storage.pendingReads, 1500);
    expect(pending('scalar'), isFalse);
    expect(pending('absent'), isFalse);
    expect(decodes, 1);

    final changed = jsonEncode({
      'anime|ep-0': {'owner_uid': 'other-owner'},
      'anime|ep-1': {'owner_uid': _profile.uid},
      'anime|legacy': {'owner_uid': '  '},
    });
    await fixture.storage.setString(_pendingEpisodeKey, changed);
    expect(pending('ep-0'), isFalse);
    expect(pending('ep-1'), isTrue);
    expect(decodes, 2);

    final hold = fixture.storage.pendingWriteHold = Completer<void>();
    final tentative = fixture.storage.setString(_pendingEpisodeKey, raw);
    expect(pending('ep-0'), isTrue);
    expect(pending('ep-1'), isFalse);
    expect(decodes, 3);
    final failed = expectLater(tentative, throwsStateError);
    hold.completeError(StateError('fixture write failed'));
    await failed;
    fixture.storage.pendingWriteHold = null;
    expect(pending('ep-0'), isFalse);
    expect(pending('ep-1'), isTrue);
    expect(decodes, 4);
    fixture.storage.failPendingRead = true;
    expect(() => pending('ep-1'), throwsStateError);
    fixture.storage.failPendingRead = false;
    expect(pending('ep-1'), isTrue);
    expect(decodes, 5, reason: 'Storage failures must not serve a cached answer');

    fixture.secure.seed('other-token', profile: _profile.copyWith(
      uid: 'other-owner', documentId: 'other-profile',
    ));
    expect((await fixture.service.restoreCachedSession()).isSignedIn, isTrue);
    expect(pending('ep-0'), isTrue);
    expect(pending('ep-1'), isFalse);
    expect(decodes, 6);
    await fixture.service.signOut();
    expect(pending('legacy'), isTrue);
    expect(pending('ep-0'), isFalse);
    expect(decodes, 8, reason: 'No projection retained for a signed-out lookup');
    fixture.secure.seed('fixture-token');
    expect((await fixture.service.restoreCachedSession()).isSignedIn, isTrue);
    expect(pending('ep-0'), isFalse);
    expect(pending('ep-1'), isTrue);
    expect(decodes, 9);
  });

  test('pending projection respects malformed/large wire rows and real flush', () async {
    var decodes = 0;
    final fixture = _Fixture(pendingWatchedDecoder: JsonDecoder((key, value) {
      if (key == null) decodes++;
      return value;
    }));
    await fixture.startup();
    final mainUrl = AnimeWitcherSyncIds.mainUrl('anime');
    bool pending(String id) => fixture.service.hasPendingEpisodeWatched(
      mainUrl, AnimeWitcherSyncIds.episodeUrl('anime', id),
    );
    await fixture.storage.setString(_pendingEpisodeKey,
      '{"anime|dup":{"owner_uid":"other-owner"},'
      '"anime|dup":{"owner_uid":"fixture-user","watched":false}}');
    expect(pending('dup'), isTrue);
    expect(pending('dup'), isTrue);
    expect(decodes, 1);
    await fixture.storage.setString(_pendingEpisodeKey,
      '{"anime|dup":{"owner_uid":"fixture-user"},"anime|dup":7}');
    expect(pending('dup'), isFalse);
    expect(decodes, 2);
    await fixture.storage.setString(_pendingEpisodeKey, '[');
    expect(pending('dup'), isFalse);
    expect(pending('dup'), isFalse);
    await fixture.storage.setString(_pendingEpisodeKey, '[]');
    var before = decodes;
    expect(pending('dup'), isFalse);
    expect(pending('dup'), isFalse);
    expect(decodes, before + 2, reason: 'Malformed top-level wire is not retained');

    await fixture.storage.setString(_pendingEpisodeKey, jsonEncode({
      'anime|complex': {'owner_uid': {'legacy': 'fixture-user'}},
      'anime|legacy': {},
    }));
    before = decodes;
    expect(pending('complex'), isFalse);
    expect(pending('legacy'), isTrue);
    expect(decodes, before + 2, reason: 'Complex owners use exact point checks');

    await fixture.storage.setString(_pendingEpisodeKey, jsonEncode({
      for (var i = 0; i < 2049; i++) 'anime|ep-$i': {'owner_uid': _profile.uid},
    }));
    before = decodes;
    expect(pending('ep-0'), isTrue);
    expect(pending('ep-2048'), isTrue);
    expect(decodes, before + 2);
    await fixture.storage.setString(_pendingEpisodeKey, jsonEncode({
      'anime|dup': {'owner_uid': _profile.uid},
      'ignored-padding': 'x'.padRight(1024 * 1024 + 1, 'x'),
    }));
    before = decodes;
    expect(pending('dup'), isTrue);
    expect(pending('dup'), isTrue);
    expect(decodes, before + 2);

    await fixture.storage.setString(_pendingEpisodeKey, jsonEncode({
      'anime|new': {
        'anime_id': 'anime', 'episode_id': 'new', 'watched': true,
        'owner_uid': _profile.uid, 'revision': 'fixture-revision',
      },
    }));
    expect(pending('new'), isTrue);
    await fixture.service.syncAll(includeLibrary: false);
    expect(fixture.firestore.writes, hasLength(1));
    expect(fixture.firestore.writes.single.$1, _episodes);
    expect(fixture.firestore.writes.single.$2, ['new']);
    expect(fixture.firestore.writes.single.$3, isTrue);
    expect(fixture.storage.getString(_pendingEpisodeKey), isNull);
    expect(pending('new'), isFalse);
  });


  test(
    'startup loads every watched ID; unchanged foreground refreshes reuse sets',
    () async {
      const anime = 320;
      const manga = 240;
      const ids = 192;
      const repeats = 5;
      final fixture = _Fixture();
      final counts = _Counts();
      final values = List.generate(ids, (i) => 'item-$i');
      fixture.firestore.snapshots[_episodes] = [
        for (var i = 0; i < anime; i++)
          _doc(_episodes, 'anime-$i', _CountedIds(values, counts)),
      ];
      fixture.firestore.snapshots[_chapters] = [
        for (var i = 0; i < manga; i++)
          _doc(_chapters, 'manga-$i', _CountedIds(values, counts)),
      ];

      await fixture.startup();
      expect(counts.rebuiltSets, anime + manga);
      expect(counts.projectedIds, (anime + manga) * ids);
      counts.rebuiltSets = counts.projectedIds = 0;

      for (var i = 0; i < repeats; i++) {
        await fixture.service.syncAll(includeLibrary: false);
      }
      expect(counts.rebuiltSets, 0);
      expect(counts.projectedIds, 0);
      expect(fixture.firestore.reads, hasLength((repeats + 1) * 3));
      for (final category in [_episodes, _chapters, _resume]) {
        expect(
          fixture.firestore.reads.where((read) => read == category),
          hasLength(repeats + 1),
        );
      }
      expect(await fixture.episodes('anime-319'), orderedEquals(values));
      expect(
        await fixture.service.watchedMangaChapterIds('manga-239'),
        orderedEquals(values),
      );
    },
  );

  test(
    'watched snapshots remain authoritative for ordering, flags, and deletes',
    () async {
      final fixture = _Fixture();
      final firestore = fixture.firestore;
      firestore.snapshots[_episodes] = [
        _doc(_episodes, 'changed', ['a', 7, 'b'], all: true),
        _doc(_episodes, 'removed', ['was-watched']),
        _doc(_episodes, 'empty', [], all: true),
      ];
      firestore.snapshots[_chapters] = [
        _doc(_chapters, 'changed', ['a', 'b', 'c']),
        _doc(_chapters, 'removed', ['was-watched']),
      ];
      await fixture.startup();
      expect(fixture.episodeCached('changed', 'not-listed'), isTrue);
      expect(fixture.episodeCached('empty', 'not-listed'), isTrue);
      expect(fixture.episodeCached('removed', 'was-watched'), isTrue);
      expect(
        fixture.service.isMangaChapterWatchedCached('removed', 'was-watched'),
        isTrue,
      );

      firestore.snapshots[_episodes] = [
        _doc(_episodes, 'changed', ['b', 7, 'a']),
        _doc(_episodes, 'empty', null),
      ];
      firestore.snapshots[_chapters] = [
        _doc(_chapters, 'changed', ['a', 'b', 'b', null]),
      ];
      await fixture.service.syncAll(includeLibrary: false);
      expect(await fixture.episodes('changed'), orderedEquals(['b', '7', 'a']));
      expect(await fixture.episodes('empty'), isEmpty);
      expect(fixture.episodeCached('changed', 'not-listed'), isFalse);
      expect(fixture.episodeCached('empty', 'not-listed'), isFalse);
      expect(fixture.episodeCached('removed', 'was-watched'), isFalse);
      expect(
        fixture.service.isMangaChapterWatchedCached('removed', 'was-watched'),
        isFalse,
      );
      expect(
        await fixture.service.watchedMangaChapterIds('changed'),
        orderedEquals(['a', 'b', 'null']),
      );
    },
  );

  test(
    'unchanged full snapshots still flush pending local watched writes',
    () async {
      final fixture = _Fixture();
      fixture.firestore.snapshots[_episodes] = [
        _doc(_episodes, 'anime', ['old']),
      ];
      fixture.firestore.snapshots[_chapters] = [
        _doc(_chapters, 'manga', ['old']),
      ];
      await fixture.startup();
      const pendingEpisode = 'animewitcher_account_pending_watched_v1';
      const pendingChapter = 'animewitcher_account_pending_manga_watched_v1';
      await fixture.storage.setString(
        pendingEpisode,
        jsonEncode({
          'episode-write': {
            'anime_id': 'anime',
            'episode_id': 'new',
            'watched': true,
            'owner_uid': _profile.uid,
            'revision': 'fixture-episode-revision',
          },
        }),
      );
      await fixture.storage.setString(
        pendingChapter,
        jsonEncode({
          'chapter-write': {
            'manga_id': 'manga',
            'chapter_ids': ['new'],
            'watched': true,
            'owner_uid': _profile.uid,
            'revision': 'fixture-chapter-revision',
          },
        }),
      );

      await fixture.service.syncAll(includeLibrary: false);
      expect(
        fixture.firestore.writes.map((write) => write.$1),
        unorderedEquals([_episodes, _chapters]),
      );
      for (final write in fixture.firestore.writes) {
        expect(write.$2, ['new']);
        expect(write.$3, isTrue);
      }
      expect(await fixture.episodes('anime'), orderedEquals(['old', 'new']));
      expect(
        await fixture.service.watchedMangaChapterIds('manga'),
        orderedEquals(['old', 'new']),
      );
      expect(fixture.storage.getString(pendingEpisode), isNull);
      expect(fixture.storage.getString(pendingChapter), isNull);
    },
  );

  test(
    'delayed watched snapshots cannot replace a new same-UID session',
    () async {
      final fixture = _Fixture();
      await fixture.startup();
      fixture.firestore.snapshots[_episodes] = [
        _doc(_episodes, 'anime', ['old']),
      ];
      fixture.firestore.snapshots[_chapters] = [
        _doc(_chapters, 'manga', ['old']),
      ];
      final hold = fixture.firestore.hold = _SnapshotHold();
      final oldSync = fixture.service.syncAll(includeLibrary: false);
      await hold.started.future;

      await fixture.service.signOut();
      fixture.secure.seed('new-fixture-token');
      expect((await fixture.service.restoreCachedSession()).isSignedIn, isTrue);
      hold.release.complete();
      await oldSync;
      expect(fixture.episodeCached('anime', 'old'), isFalse);
      expect(
        fixture.service.isMangaChapterWatchedCached('manga', 'old'),
        isFalse,
      );
    },
  );
}
