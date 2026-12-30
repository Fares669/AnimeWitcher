import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_sync_ids.dart';
import 'package:animewitcher/core/account/firebase_auth_rest_client.dart';
import 'package:animewitcher/core/account/firebase_functions_rest_client.dart';
import 'package:animewitcher/core/account/firebase_storage_rest_client.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/services/app_diagnostics.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_diagnostics.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const _stock = bool.fromEnvironment('PENDING_JOURNAL_ROWS_STOCK');
const _journal = 'animewitcher_account_pending_watched_v1';
const _uid = 'fixture-owner';
const _profile = 'fixture-profile';
const _token = 'fixture-token';
const _anime = 'fixture-anime';
const _watchedPath = 'users/$_profile/episodes_watched/$_anime';

final class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

final class _Storage extends StorageService {
  int journalReads = 0;
  bool rejectJournalWrites = false;

  @override
  String? getString(String key) {
    if (key == _journal) journalReads++;
    return super.getString(key);
  }

  @override
  Future<void> setString(String key, String? value) async {
    if (key == _journal && rejectJournalWrites) {
      throw StateError('fixture rejected journal write');
    }
    await super.setString(key, value);
  }
}

final class _Secure extends SecureTokenStorage {
  _Secure(super.storage);
  final values = <String, String>{
    'animewitcher_account_session_v1': jsonEncode(AnimeWitcherSession(
      uid: _uid,
      idToken: _token,
      refreshToken: 'fixture-refresh',
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
      signInMethod: AnimeWitcherSignInMethod.email,
    ).toJson()),
    'animewitcher_account_profile_v1': jsonEncode(const AnimeWitcherProfile(
      uid: _uid,
      documentId: _profile,
      signInMethod: AnimeWitcherSignInMethod.email,
    ).toJson()),
  };

  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

final class _Firestore extends FirestoreRestClient {
  _Firestore(Dio dio) : super(dio: dio);
  final writes = <String>[];
  final started = Completer<void>();
  Completer<void>? gate;

  @override
  Future<List<FirestoreDocument>> listDocuments(
    String collectionPath,
    String idToken, {
    int pageSize = 100,
  }) async {
    expect(idToken, _token);
    expect(collectionPath, isIn([
      'users/$_profile/episodes_watched',
      'users/$_profile/chapters_watched',
      'users/$_profile/continue_watching',
    ]));
    return const [];
  }

  @override
  Future<FirestoreDocument?> getDocument(String path, String idToken) async {
    expect((path, idToken), (_watchedPath, _token));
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
    expect((path, idToken, field, append),
      (_watchedPath, _token, 'episodes_watched', true));
    final id = values.single as String;
    expect(baseFields, {
      'user_id': _profile,
      'type': 'anime',
      'last_episode_watched_id': id,
    });
    if (!started.isCompleted) started.complete();
    await gate?.future;
    writes.add(id);
  }
}

final class _Fixture {
  _Fixture(this.storage, this.firestore, this.account);
  final _Storage storage;
  final _Firestore firestore;
  final AnimeWitcherAccountService account;

  Box<dynamic> get box => Hive.box<dynamic>(StorageService.kSettingsBox);

  Future<void> reopen() async {
    await box.close();
    storage.debugBindSettingsBox(await Hive.openBox<dynamic>(StorageService.kSettingsBox));
  }

  static Future<_Fixture> open({JsonDecoder decoder = const JsonDecoder()}) async {
    final dir = await Directory.systemTemp.createTemp('aw-pending-journal-');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(dir.path);
    final dio = Dio()..interceptors.add(InterceptorsWrapper(onRequest: (request, handler) {
      handler.reject(DioException(requestOptions: request, error: 'fixture is offline'));
    }));
    addTearDown(() async {
      dio.close(force: true);
      await Hive.close();
      PathProviderPlatform.instance = previous;
      await dir.delete(recursive: true);
    });
    final storage = _Storage();
    await storage.init();
    final firestore = _Firestore(dio);
    final account = AnimeWitcherAccountService(
      storage: storage,
      secureStorage: _Secure(storage),
      auth: FirebaseAuthRestClient(dio: dio),
      firestore: firestore,
      functions: FirebaseFunctionsRestClient(dio: dio),
      cloudStorage: FirebaseStorageRestClient(dio: dio),
      diagnostics: AppDiagnostics(sink: const NoopDownloadDiagnosticsV2()),
      pendingWatchedDecoder: decoder,
    );
    return _Fixture(storage, firestore, account);
  }
}

String _episode(int i) => 'episode-$i';
String _key(int i) => '$_anime|${_episode(i)}';

Map<String, dynamic> _row(int i, {String? owner = _uid, String? revision}) => {
  'anime_id': _anime,
  'episode_id': _episode(i),
  'main_url': AnimeWitcherSyncIds.mainUrl(_anime),
  'episode_url': AnimeWitcherSyncIds.episodeUrl(_anime, _episode(i)),
  'watched': true,
  'anime_type': 'anime',
  'owner_uid': owner,
  'revision': revision ?? 'revision-$i',
  'legacy_nested': {'array': [i, false, null, {'name': 'fixture'}]},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reopened offline journal flush does not copy freshly decoded rows', () async {
    final fixture = await _Fixture.open();
    const count = 240;
    final rows = {
      for (var i = 0; i < count; i++)
        _key(i): _row(i, owner: i % 4 == 1 ? 'foreign-owner' : i % 4 == 2 ? null : _uid),
    };
    final original = jsonEncode({...rows, 'ignored-scalar': 9});
    await fixture.box.put(_journal, original);
    await fixture.reopen();
    expect(fixture.box.get(_journal), original);
    expect((await fixture.account.restoreCachedSession()).isSignedIn, isTrue);
    final uploads = [for (var i = 0; i < count; i++) if (i % 4 != 1) _episode(i)];
    final remaining = {
      for (var i = 0; i < count; i++) if (i % 4 == 1) _key(i): rows[_key(i)]!,
    };
    var projectedRows = 0;
    var copiedRows = 0;
    var copiedFields = 0;
    fixture.account.debugPendingMutationRowProjection = (fields, reused) {
      projectedRows++;
      if (!reused) {
        copiedRows++;
        copiedFields += fields;
      }
    };
    await fixture.account.syncAll(includeLibrary: false);

    expect(fixture.firestore.writes, uploads);
    expect(await fixture.account.watchedEpisodeIds(AnimeWitcherSyncIds.mainUrl(_anime)),
      orderedEquals(uploads));
    // One full read plus the revision-guarded removal after each upload.
    expect(fixture.storage.journalReads, 181);
    expect(projectedRows, 27330);
    expect(copiedRows, _stock ? 27330 : 0);
    expect(copiedFields, _stock ? 245970 : 0);
    debugPrint('PENDING_JOURNAL_ROWS stock=$_stock reads=${fixture.storage.journalReads} '
      'projected=$projectedRows copiedRows=$copiedRows copiedFields=$copiedFields');
    expect(fixture.box.get(_journal), jsonEncode(remaining));
    await fixture.reopen();
    expect(fixture.box.get(_journal), jsonEncode(remaining));
  });

  test('current journal revision wins during a held upload; failed writes keep it', () async {
    final fixture = await _Fixture.open();
    expect((await fixture.account.restoreCachedSession()).isSignedIn, isTrue);
    final foreign = _row(1, owner: 'foreign-owner');
    await fixture.box.put(_journal, jsonEncode({_key(0): _row(0), _key(1): foreign}));
    final gate = fixture.firestore.gate = Completer<void>();
    final sync = fixture.account.syncAll(includeLibrary: false);
    final current = jsonEncode({_key(0): _row(0, revision: 'newer'), _key(1): foreign});
    try {
      await fixture.firestore.started.future.timeout(const Duration(seconds: 5));
      await fixture.box.put(_journal, current);
    } finally {
      gate.complete();
    }
    await sync;
    expect(fixture.firestore.writes, [_episode(0)]);
    expect(fixture.box.get(_journal), current);

    fixture.storage.rejectJournalWrites = true;
    await expectLater(fixture.account.syncAll(includeLibrary: false), throwsStateError);
    expect(fixture.box.get(_journal), current);
    fixture.storage.rejectJournalWrites = false;
    await fixture.account.syncAll(includeLibrary: false);
    expect(fixture.firestore.writes, List.filled(3, _episode(0)));
    expect(fixture.box.get(_journal), jsonEncode({_key(1): foreign}));
    await fixture.reopen();
    expect(fixture.box.get(_journal), jsonEncode({_key(1): foreign}));
  });

  test('custom reviver rows still copy; legacy and malformed JSON retain behavior', () async {
    final held = <String, dynamic>{'owner_uid': _uid, 'watched': false};
    final fixture = await _Fixture.open(decoder: JsonDecoder((key, value) {
      return key == _key(0) ? held : value;
    }));
    expect((await fixture.account.restoreCachedSession()).isSignedIn, isTrue);
    final copied = <(int, bool)>[];
    fixture.account.debugPendingMutationRowProjection = (fields, reused) => copied.add((fields, reused));
    bool pending(int i) => fixture.account.hasPendingEpisodeWatched(
      AnimeWitcherSyncIds.mainUrl(_anime), AnimeWitcherSyncIds.episodeUrl(_anime, _episode(i)),
    );
    await fixture.box.put(_journal, jsonEncode({_key(0): {}, _key(1): 7, _key(2): {'owner_uid': 'foreign-owner'}}));
    expect(pending(0), isTrue);
    expect(pending(1), isFalse);
    expect(pending(2), isFalse);
    expect(copied, [(2, false), (1, false)]);
    expect(held, {'owner_uid': _uid, 'watched': false});
    await fixture.box.put(_journal, '[');
    expect(pending(0), isFalse);
    await fixture.box.put(_journal, '[]');
    expect(pending(0), isFalse);
  });

  test('default guest mutation preserves nested legacy fields and duplicate-key winner', () async {
    // The normal mutation decoder still drops non-map legacy rows and uses
    // the current last value for a duplicate JSON key.
    final guest = await _Fixture.open();
    await guest.box.put(_journal, '{"${_key(2)}":{"owner_uid":"old"},'
      '"${_key(2)}":{"owner_uid":"new","meta":[1,{"x":true}]},"invalid":false}');
    await guest.account.setEpisodeWatched(
      mainUrl: AnimeWitcherSyncIds.mainUrl(_anime),
      episodeUrl: AnimeWitcherSyncIds.episodeUrl(_anime, _episode(3)),
      watched: false,
    );
    final journal = jsonDecode(guest.box.get(_journal) as String) as Map;
    expect(journal.keys, [_key(2), _key(3)]);
    expect(journal[_key(2)], {'owner_uid': 'new', 'meta': [1, {'x': true}]});
    expect(journal[_key(3)]['owner_uid'], isNull);
    expect(journal[_key(3)]['watched'], isFalse);
  });
}
