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
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const _stock = bool.fromEnvironment('RESUME_IMPORT_POINT_STOCK');
const _uid = 'fixture-owner';
const _profile = 'fixture-profile';
const _token = 'fixture-token';
const _root = 'users/$_profile';
final _oldDate = DateTime.utc(2025, 1, 1).millisecondsSinceEpoch;
final _newDate = DateTime.utc(2025, 2, 1);

String _id(int i) => 'resume-$i';
String _url(int i) => AnimeWitcherSyncIds.mainUrl(_id(i));
String _episode(int i) => AnimeWitcherSyncIds.episodeUrl(_id(i), 'local-ep');
String _stopPath(int i) => '$_root/episodes_watched/${_id(i)}/stop_times/local-ep';
MultimediaItem _item(int i) => MultimediaItem(
  title: 'Resume $i', url: _url(i), posterUrl: '', contentType: MultimediaContentType.anime,
);

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Secure extends SecureTokenStorage {
  _Secure(super.storage);
  @override
  Future<String?> read(String key) async => switch (key) {
    'animewitcher_account_session_v1' => jsonEncode(AnimeWitcherSession(
      uid: _uid, idToken: _token, refreshToken: 'fixture-refresh',
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
      signInMethod: AnimeWitcherSignInMethod.email,
    ).toJson()),
    'animewitcher_account_profile_v1' => jsonEncode(const AnimeWitcherProfile(
      uid: _uid, documentId: _profile, signInMethod: AnimeWitcherSignInMethod.email,
    ).toJson()),
    _ => null,
  };
}

class _Cloud extends FirestoreRestClient {
  _Cloud(Dio dio) : super(dio: dio);
  final docs = <FirestoreDocument>[];
  final stops = <String, int>{};
  final reads = <String>[];
  final started = Completer<void>();
  Completer<void>? gate;

  @override
  Future<List<FirestoreDocument>> listDocuments(String path, String idToken, {int pageSize = 100}) async {
    expect((path, idToken), ('$_root/continue_watching', _token));
    reads.add(path);
    return List.of(docs);
  }

  @override
  Future<FirestoreDocument?> getDocument(String path, String idToken) async {
    expect(idToken, _token);
    reads.add(path);
    if (path == _stopPath(0) && gate != null) {
      started.complete();
      await gate!.future;
    }
    return FirestoreDocument(id: 'local-ep', path: path, fields: {'stop_time': stops[path]!});
  }
}

class _Fixture {
  _Fixture(this.storage, this.cloud, this.account);
  final StorageService storage;
  final _Cloud cloud;
  final AnimeWitcherAccountService account;
  Box<dynamic> get box => Hive.box<dynamic>(StorageService.kContinueWatchingBox);

  void invalidate() => storage.debugBindHistoryBoxes(
    history: Hive.box<dynamic>(StorageService.kHistoryBox), continueWatching: box,
  );

  Future<void> reopen() async {
    await box.close();
    await Hive.openBox<dynamic>(StorageService.kContinueWatchingBox);
    invalidate();
  }

  static Future<_Fixture> open() async {
    final dir = await Directory.systemTemp.createTemp('aw-resume-import-point-');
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
    final storage = StorageService();
    await storage.init();
    final cloud = _Cloud(dio);
    final account = AnimeWitcherAccountService(
      storage: storage, secureStorage: _Secure(storage),
      firestore: cloud, auth: FirebaseAuthRestClient(dio: dio),
      functions: FirebaseFunctionsRestClient(dio: dio),
      cloudStorage: FirebaseStorageRestClient(dio: dio),
      diagnostics: AppDiagnostics(sink: const NoopDownloadDiagnosticsV2()),
    );
    expect((await account.restoreCachedSession()).isSignedIn, isTrue);
    return _Fixture(storage, cloud, account);
  }
}

Map<String, dynamic>? _firstFromSnapshot(StorageService storage, String id) {
  for (final row in storage.getContinueWatching()) {
    if (AnimeWitcherSyncIds.animeIdFromUrl((row['url'] ?? '').toString()) == id) {
      return row;
    }
  }
  return null;
}

({Map<String, dynamic>? row})? _probe(StorageService storage, String id) =>
    storage.tryReadContinueWatchingImportRow(id, animeIdFromUrl: AnimeWitcherSyncIds.animeIdFromUrl);

String _wireDigest(Box<dynamic> box) {
  final sorted = box.keys.cast<String>().toList()..sort();
  return sha256.convert(utf8.encode(jsonEncode({for (final key in sorted) key: box.get(key)}))).toString();
}

class _OverriddenStorage extends StorageService {
  @override
  List<Map<String, dynamic>> getContinueWatching() => const [{'url': 'virtual'}];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('changed remote resume imports copy only the previous winning row', () async {
    final f = await _Fixture.open();
    const rows = 240;
    for (var i = 0; i < rows; i++) {
      await f.storage.saveContinueWatchingProgress(
        _item(i), 900 + i, 9000 + i,
        lastEpisodeUrl: _episode(i), timestamp: _oldDate + i,
        syncedAccountUid: i % 5 == 0 ? 'foreign-owner' : _uid,
        syncedAt: _oldDate + i,
      );
      f.cloud.docs.add(FirestoreDocument(
        id: _id(i), path: '$_root/continue_watching/${_id(i)}',
        fields: {
          'anime_id': _id(i), 'date_updated': _newDate,
          'animewitcher_item': _item(i).toJson(),
          'episode_id': 'local-ep', 'episode_name': 'Episode', 'episode_number': 1,
          'progress': i.isEven ? 2 : 0,
        },
      ));
      f.cloud.stops[_stopPath(i)] = i.isEven ? 100 + i : 0;
    }
    await f.reopen();
    expect(f.box.length, rows * 2);
    var copies = 0;
    var scanned = 0;
    var sorts = 0;
    var sortedRows = 0;
    f.storage.debugContinueWatchingRowCopy = () => copies++;
    f.storage.debugContinueWatchingScan = () => scanned++;
    f.storage.debugContinueWatchingSort = (n) { sorts++; sortedRows += n; };

    // The first import suspends on its stop-time read. A subsequent current
    // row changes before that import; both paths must use the fresh local
    // position/duration, not the initial snapshot used for conflict decisions.
    final gate = f.cloud.gate = Completer<void>();
    final sync = f.account.syncContinueWatching();
    try {
      await f.cloud.started.future.timeout(const Duration(seconds: 5));
      await f.storage.saveContinueWatchingProgress(
        _item(1), 765, 12345, lastEpisodeUrl: _episode(1),
        timestamp: _oldDate + 500, syncedAccountUid: _uid, syncedAt: _oldDate + 1,
      );
    } finally {
      gate.complete();
    }
    await sync;
    expect(f.cloud.reads, ['$_root/continue_watching', for (var i = 0; i < rows; i++) _stopPath(i)]);
    expect(scanned, rows * rows);
    expect(copies, _stock ? rows * rows : rows + (rows - 1));
    expect(sorts, _stock ? rows : 1);
    expect(sortedRows, _stock ? rows * rows : rows);
    expect(f.box.length, rows * 2);
    for (var i = 0; i < rows; i++) {
      final raw = f.box.get(_url(i)) as Map;
      expect(raw['position'], i == 1 ? 765 : i.isEven ? 100 + i : 900 + i);
      expect(raw['duration'], i == 1 ? 12345 : 9000 + i);
      expect(raw['timestamp'], _newDate.millisecondsSinceEpoch);
      expect(raw['animeWitcherSyncedUid'], _uid);
      expect(raw['animeWitcherSyncedAt'], _newDate.millisecondsSinceEpoch);
      expect(raw['progress'], i.isEven ? 2 : 0);
      expect(raw['lastEpisodeUrl'], _episode(i));
      expect(f.box.get('EP_${_episode(i)}'), raw);
    }
    final digest = _wireDigest(f.box);
    debugPrint('RESUME_IMPORT_POINT stock=$_stock scans=$scanned copies=$copies '
      'sorts=$sorts sortedRows=$sortedRows wire=$digest');
    // Compare persisted data after reopening, without counting another UI read.
    await f.reopen();
    expect(_wireDigest(f.box), digest);
    expect(f.storage.getContinueWatching(), hasLength(rows));

    // One changed import followed by a large unchanged streak. The first
    // dirty point can be a no-op, so allow only that one extra probe before
    // the old snapshot is rebuilt and shared by the rest of the run.
    copies = scanned = sorts = sortedRows = 0;
    f.cloud.gate = null;
    f.cloud.reads.clear();
    f.cloud.stops[_stopPath(0)] = 125;
    final writes = <BoxEvent>[];
    final subscription = f.box.watch().listen(writes.add);
    addTearDown(subscription.cancel);
    await f.account.syncContinueWatching();
    await Future<void>.delayed(Duration.zero);
    expect(scanned, _stock ? rows : rows * 2);
    expect(copies, _stock ? rows : rows + 1);
    expect(sorts, 1);
    expect(sortedRows, rows);
    expect(writes.map((event) => event.key), [_url(0), 'EP_${_episode(0)}']);
    expect((f.box.get(_url(0)) as Map)['position'], 125);
    expect((f.box.get(_url(1)) as Map)['duration'], 12345);
    debugPrint('RESUME_IMPORT_NOOP stock=$_stock scans=$scanned copies=$copies '
      'sorts=$sorts sortedRows=$sortedRows wire=${_wireDigest(f.box)}');

    // A server-side deletion invalidates any old list and the probe budget.
    f.cloud.docs.removeLast();
    await f.account.syncContinueWatching();
    expect(f.box.get(_url(rows - 1)), isNull);
    expect(f.box.get('EP_${_episode(rows - 1)}'), isNull);
    final deleted = _probe(f.storage, _id(rows - 1));
    expect(deleted, _stock ? isNull : isNotNull);
    expect(deleted?.row, isNull);
    expect(f.storage.getContinueWatching(), hasLength(rows - 1));
  });

  test('latest unique alias, absence, ties, clean snapshot and custom rows', () async {
    final f = await _Fixture.open();
    const target = 'alias';
    final canonical = AnimeWitcherSyncIds.mainUrl(target);
    final latest = <String, dynamic>{'url': ' HTTP://WWW.ANIMEWITCHER.COM/watch/alias/ep ', 'timestamp': 10, 'duration': 42};
    await f.box.putAll({
      for (var i = 0; i < 240; i++) _url(i): {'url': _url(i), 'timestamp': i},
      canonical: {'url': canonical, 'timestamp': 5, 'duration': 1},
      'legacy': latest,
      'EP_alias|ignored': {'url': canonical, 'timestamp': 1000, 'duration': 999},
      'scalar': 5,
    });
    await f.reopen();
    final winner = _probe(f.storage, target);
    if (_stock) {
      expect(winner, isNull);
    } else {
      expect(winner?.row, latest);
      expect(() => winner!.row!['duration'] = 100, throwsUnsupportedError);
      expect(_probe(f.storage, 'absent'), isNull, reason: 'One point-read budget per invalidation');
      f.invalidate();
      final missing = _probe(f.storage, 'absent');
      expect(missing, isNotNull);
      expect(missing!.row, isNull);
      expect(f.storage.debugOwnedHistorySnapshotRows.continueWatching, 0);
    }
    expect(_firstFromSnapshot(f.storage, target), latest);
    expect(_probe(f.storage, target), isNull, reason: 'Already-published cache remains authoritative');

    await f.box.put('other-alias', {'url': canonical, 'timestamp': 10, 'duration': 91});
    f.invalidate();
    expect(_probe(f.storage, target), isNull, reason: 'Full unstable sort chooses ties');
    final tied = _firstFromSnapshot(f.storage, target)!;
    expect(tied['duration'], isIn([42, 91]));

    await f.box.delete('other-alias');
    final unknown = UnmodifiableMapView<String, dynamic>({'url': canonical, 'timestamp': 11, 'duration': 72});
    await f.box.put('custom', unknown);
    expect(identical(f.box.get('custom'), unknown), isTrue);
    f.invalidate();
    expect(_probe(f.storage, target), isNull);
    expect(_firstFromSnapshot(f.storage, target), unknown);
    expect(_probe(_OverriddenStorage(), target), isNull, reason: 'Never bypass virtual history readers');

    await f.box.delete('custom');
    f.invalidate();
    final pending = f.storage.saveContinueWatchingProgress(
      _item(0), 333, 999, lastEpisodeUrl: _episode(0), timestamp: 5000,
    );
    expect(_probe(f.storage, _id(0)), isNull, reason: 'Do not probe during a live two-row write');
    await pending;
    final afterWrite = _probe(f.storage, _id(0));
    expect(afterWrite, _stock ? isNull : isNotNull);
    expect(afterWrite?.row?['position'], _stock ? null : 333);
    expect(_firstFromSnapshot(f.storage, _id(0))?['position'], 333);
  });

  test('legacy invalid keys and timestamps retain full-snapshot errors', () async {
    final f = await _Fixture.open();
    await f.box.putAll({
      for (var i = 0; i < 240; i++) _url(i): {'url': _url(i), 'timestamp': i},
      'malformed-key': {1: 'not a string key', 'url': _url(0), 'timestamp': 100},
    });
    f.invalidate();
    expect(_probe(f.storage, _id(0)), isNull);
    expect(f.storage.getContinueWatching, throwsA(isA<TypeError>()));
    await f.box.delete('malformed-key');
    await f.box.put('malformed-timestamp', {'url': _url(0), 'timestamp': '100'});
    f.invalidate();
    expect(_probe(f.storage, _id(0)), isNull);
    expect(f.storage.getContinueWatching, throwsA(isA<TypeError>()));
  });
}
