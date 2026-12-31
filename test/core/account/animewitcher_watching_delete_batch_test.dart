import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/firebase_auth_rest_client.dart';
import 'package:animewitcher/core/account/firebase_functions_rest_client.dart';
import 'package:animewitcher/core/account/firebase_storage_rest_client.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

const _stock = bool.fromEnvironment('WATCHING_DELETE_BATCH_STOCK');
const _journal = 'animewitcher_account_pending_library_deletes_v1';
const _owner = 'fixture-owner-a';
const _otherOwner = 'fixture-owner-b';
const _profileId = 'fixture-profile-a';
const _otherProfileId = 'fixture-profile-b';
const _token = 'synthetic-session';
const _requested = 30;
const _journalRows = 400;

String _id(int i) => i == 7 ? 'title-%-7' : 'title-$i';
int _index(String id) => int.parse(id.split('-').last);
bool _cloudWatching(int i) => i % 10 != 9;

String _journalWire({bool alternate = false}) => jsonEncode({
  for (var i = 0; i < _journalRows; i++)
    Uri.encodeComponent(_id(i)): {
      // Point resolution uses the outer canonical mutation key, not this
      // diagnostic payload's possibly older title ID.
      'anime_id': i == 0 ? 'old-payload-id' : _id(i),
      'revision': 'fixture-revision-$i',
      if (alternate || i % 6 != 3)
        'owner_uid': alternate
            ? _owner
            : switch (i % 6) {
                0 => ' $_owner ',
                2 => _otherOwner,
                4 => '   ',
                _ => _owner,
              },
      'keep_category': alternate
          ? false
          : switch (i % 6) {
              1 => true,
              5 => 'true',
              _ => false,
            },
      'keep_favorite': i.isEven,
    },
  'ignored-scalar': 7,
  'ignored-list': ['legacy'],
});

bool _visibleForOwner(int i, String owner) => _cloudWatching(i) &&
    (owner == _owner
        ? const {1, 2}.contains(i % 6)
        : const {0, 1, 5}.contains(i % 6));

Set<String> _expected(String owner) => {
  for (var i = 0; i < _requested; i++)
    if (_visibleForOwner(i, owner)) _id(i),
};

final class _Storage extends StorageService {
  final journalReads = <String?>[];
  int journalReadAttempts = 0;
  int journalWrites = 0;
  String? Function(int read, String? realValue)? dynamicRead;

  @override
  String? getString(String key) {
    if (key == _journal) journalReadAttempts++;
    final value = super.getString(key);
    if (key != _journal) return value;
    final hook = dynamicRead;
    final observed = hook == null ? value : hook(journalReads.length, value);
    journalReads.add(observed);
    return observed;
  }

  @override
  Future<void> setString(String key, String? value) async {
    if (key == _journal) journalWrites++;
    await super.setString(key, value);
  }
}

final class _Secure extends SecureTokenStorage {
  _Secure(super.storage);
  final values = <String, String>{};

  void seed(String uid, String profileId) {
    values['animewitcher_account_session_v1'] = jsonEncode(AnimeWitcherSession(
      uid: uid,
      idToken: _token,
      refreshToken: 'synthetic-refresh',
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
      signInMethod: AnimeWitcherSignInMethod.email,
    ).toJson());
    values['animewitcher_account_profile_v1'] = jsonEncode(AnimeWitcherProfile(
      uid: uid,
      documentId: profileId,
      signInMethod: AnimeWitcherSignInMethod.email,
    ).toJson());
  }

  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

final class _Hold {
  final entered = Completer<void>();
  final release = Completer<void>();
}

final class _Cloud extends FirestoreRestClient {
  _Cloud(Dio dio) : super(dio: dio);
  final batches = <List<String>>[];
  final tokens = <CancelToken?>[];
  _Hold? hold;
  bool omitEverything = false;

  @override
  Future<Map<String, Map<String, dynamic>?>> batchGetAnimeLibraryCategories(
    List<String> paths,
    String token, {
    CancelToken? cancelToken,
  }) async {
    expect(token, _token);
    batches.add(List.of(paths));
    tokens.add(cancelToken);
    final gate = hold;
    if (gate != null) {
      gate.entered.complete();
      await gate.release.future;
    }
    return {
      for (final path in paths)
        path: omitEverything ? null : FirestoreValueCodec.encodeFields({
          'type': _cloudWatching(_index(path.split('/').last)) ? 'watching' : 'completed',
        }),
    };
  }
}

final class _Fixture {
  _Fixture(this.storage, this.secure, this.cloud, this.account, this.settings);
  final _Storage storage;
  final _Secure secure;
  final _Cloud cloud;
  final AnimeWitcherAccountService account;
  final Box<dynamic> settings;
  int rowVisits = 0;
  int reusedRows = 0;

  void countRows() {
    rowVisits = reusedRows = 0;
    storage.journalReads.clear();
    storage.journalReadAttempts = 0;
    account.debugPendingMutationRowProjection = (fields, reused) {
      rowVisits++;
      if (reused) reusedRows++;
    };
  }

  Future<Set<String>> read(CancelToken token) => account.fetchWatchingAnimeIds({
    '',
    'invalid/path',
    for (var i = 0; i < _requested; i++) _id(i),
    'not-in-bounded-batch',
  }, cancelToken: token);

  void expectBatch(String profile, CancelToken token) {
    expect(cloud.batches.last, [
      for (var i = 0; i < _requested; i++) 'users/$profile/user_anime/${_id(i)}',
    ]);
    expect(cloud.tokens.last, same(token));
  }
}

Future<_Fixture> _fixture(String raw) async {
  final dir = await Directory.systemTemp.createTemp('aw-watching-delete-batch-');
  Hive.init(dir.path);
  final dio = Dio()..interceptors.add(InterceptorsWrapper(onRequest: (request, handler) {
    handler.reject(DioException(requestOptions: request,
        error: StateError('Unexpected network in Watching fixture')));
  }));
  addTearDown(() async {
    dio.close(force: true);
    await Hive.close();
    await dir.delete(recursive: true);
  });
  final library = await Hive.openBox<dynamic>(StorageService.kLibraryBox);
  var settings = await Hive.openBox<dynamic>(StorageService.kSettingsBox);
  await settings.put(_journal, raw);
  await settings.close();
  settings = await Hive.openBox<dynamic>(StorageService.kSettingsBox);
  final storage = _Storage()
    ..debugBindLibraryBox(library)
    ..debugBindSettingsBox(settings);
  final secure = _Secure(storage)..seed(_owner, _profileId);
  final cloud = _Cloud(dio);
  final account = AnimeWitcherAccountService(
    storage: storage,
    secureStorage: secure,
    firestore: cloud,
    auth: FirebaseAuthRestClient(dio: dio),
    functions: FirebaseFunctionsRestClient(dio: dio),
    cloudStorage: FirebaseStorageRestClient(dio: dio),
  );
  expect((await account.restoreCachedSession()).isSignedIn, isTrue);
  return _Fixture(storage, secure, cloud, account, settings);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Watching canonical batch reads current Hive journal for every title but decodes it once', () async {
    final raw = _journalWire();
    final f = await _fixture(raw);
    f.countRows();
    final token = CancelToken();
    // WATCHING_DELETE_BATCH_TRACE_BEGIN
    final result = await f.read(token);
    // WATCHING_DELETE_BATCH_TRACE_END
    expect(result, _expected(_owner));
    expect(() => result.clear(), throwsUnsupportedError);
    expect(f.cloud.batches, hasLength(1));
    f.expectBatch(_profileId, token);
    expect(f.storage.journalReads, List.filled(_requested, raw));
    expect(f.storage.journalReadAttempts, _requested);
    expect(f.rowVisits, _stock ? _requested * _journalRows : _journalRows);
    expect(f.reusedRows, f.rowVisits);
    expect(f.storage.journalWrites, 0);
    expect(f.settings.get(_journal), raw);
    debugPrint('WATCHING_DELETE_BATCH stock=$_stock reads=${f.storage.journalReads.length} '
        'rowVisits=${f.rowVisits} returned=${result.length} '
        'ids=${(result.toList()..sort()).join(",")} '
        'sha=${sha256.convert(utf8.encode(raw))}');
  });

  test('a synchronous changed raw response never reuses a different journal or malformed result', () async {
    final raw = _journalWire();
    final alternate = _journalWire(alternate: true);
    const malformed = '{"unfinished":';
    final f = await _fixture(raw);
    f.countRows();
    // This virtual storage still reads the actual box on every call; simulate
    // a replacement raw value from a synchronous storage callback mid-loop.
    f.storage.dynamicRead = (read, realValue) {
      expect(realValue, raw);
      if (read < 10 || read >= 25) return raw;
      return read < 20 ? alternate : malformed;
    };
    // WATCHING_DELETE_DYNAMIC_TRACE_BEGIN
    final result = await f.read(CancelToken());
    // WATCHING_DELETE_DYNAMIC_TRACE_END
    final expected = {
      for (var i = 0; i < _requested; i++)
        if (i < 10 || i >= 25)
          if (_visibleForOwner(i, _owner)) _id(i),
      for (var i = 20; i < 25; i++)
        if (_cloudWatching(i)) _id(i),
    };
    expect(result, expected);
    expect(f.storage.journalReads, [
      ...List.filled(10, raw), ...List.filled(10, alternate),
      ...List.filled(5, malformed), ...List.filled(5, raw),
    ]);
    expect(f.storage.journalReadAttempts, _requested);
    expect(f.rowVisits, _stock ? 25 * _journalRows : 3 * _journalRows);
    expect(f.reusedRows, f.rowVisits);
    expect(f.cloud.batches, hasLength(1));
    expect(f.settings.get(_journal), raw);
    expect(f.storage.journalWrites, 0);
    debugPrint('WATCHING_DELETE_DYNAMIC stock=$_stock reads=${f.storage.journalReads.length} '
        'rowVisits=${f.rowVisits} ids=${(result.toList()..sort()).join(",")}');
  });

  test('a storage read failure keeps only the previously resolved Watching titles', () async {
    final raw = _journalWire();
    final f = await _fixture(raw);
    f.countRows();
    f.storage.dynamicRead = (read, realValue) {
      if (read == 3) throw StateError('fixture journal unavailable');
      return realValue;
    };
    expect(await f.read(CancelToken()), {_id(1), _id(2)});
    expect(f.storage.journalReadAttempts, 4);
    expect(f.storage.journalReads, List.filled(3, raw));
    expect(f.rowVisits, _stock ? 3 * _journalRows : _journalRows);
    expect(f.settings.get(_journal), raw);
    expect(f.storage.journalWrites, 0);
  });

  test('a fresh raw journal after the held request and another account never inherits the previous batch', () async {
    final raw = _journalWire();
    final alternate = _journalWire(alternate: true);
    final f = await _fixture(raw);
    f.countRows();
    final hold = f.cloud.hold = _Hold();
    final heldToken = CancelToken();
    final pending = f.read(heldToken);
    await hold.entered.future;
    expect(f.storage.journalReads, isEmpty);
    await f.settings.put(_journal, alternate);
    hold.release.complete();
    expect(await pending, isEmpty);
    expect(f.storage.journalReads, List.filled(_requested, alternate));
    expect(f.rowVisits, _stock ? _requested * _journalRows : _journalRows);
    f.expectBatch(_profileId, heldToken);

    f.cloud.hold = null;
    await f.settings.put(_journal, raw);
    f.countRows();
    expect(await f.read(CancelToken()), _expected(_owner));
    expect(f.rowVisits, _stock ? _requested * _journalRows : _journalRows);
    expect(f.storage.journalReads, List.filled(_requested, raw));

    // Cancellation while the authenticated response is held must suppress
    // the whole apply loop, including journal reads.
    f.countRows();
    final canceledHold = f.cloud.hold = _Hold();
    final canceledToken = CancelToken();
    final canceled = f.read(canceledToken);
    await canceledHold.entered.future;
    canceledToken.cancel('fixture canceled');
    canceledHold.release.complete();
    expect(await canceled, isEmpty);
    expect(f.storage.journalReads, isEmpty);
    expect(f.rowVisits, 0);

    final switchedHold = f.cloud.hold = _Hold();
    final oldOwner = f.read(CancelToken());
    await switchedHold.entered.future;
    f.secure.seed(_otherOwner, _otherProfileId);
    expect((await f.account.restoreCachedSession()).isSignedIn, isTrue);
    switchedHold.release.complete();
    expect(await oldOwner, isEmpty);
    expect(f.storage.journalReads, isEmpty);
    expect(f.rowVisits, 0);

    f.cloud.hold = null;
    f.countRows();
    final otherToken = CancelToken();
    expect(await f.read(otherToken), _expected(_otherOwner));
    f.expectBatch(_otherProfileId, otherToken);
    expect(f.storage.journalReads, List.filled(_requested, raw));
    expect(f.rowVisits, _stock ? _requested * _journalRows : _journalRows);
    expect(f.settings.get(_journal), raw);
    expect(f.storage.journalWrites, 0);

    // Missing documents cannot force a journal read that did not exist on
    // the original path, even if no prior request decoded any category.
    f.countRows();
    f.cloud.omitEverything = true;
    expect(await f.read(CancelToken()), isEmpty);
    expect(f.storage.journalReads, isEmpty);
    expect(f.rowVisits, 0);
  });
}
