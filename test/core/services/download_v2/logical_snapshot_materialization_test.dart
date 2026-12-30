import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

const _trace = bool.fromEnvironment('LOGICAL_RECORD_MATERIALIZATION_TRACE');
const _stock = bool.fromEnvironment('LOGICAL_RECORD_MATERIALIZATION_STOCK');
const _boxName = 'logical_materialization_fixture';
const _rounds = 6;

LogicalDownloadRecordV2 _row(int i) => LogicalDownloadRecordV2(
  schemaVersion: kLogicalDownloadSchemaVersionV2,
  logicalId: DownloadLogicalId('fixture-$i'),
  mediaKind: i.isEven ? DownloadMediaKind.videoEpisode : DownloadMediaKind.mangaChapter,
  mediaId: 'media-${i % 30}',
  unitKey: 'unit-$i',
  variantKey: 'default',
  generation: 1 + i % 3,
  taskId: 'task-$i',
  intent: i < 900 || i >= 1120
      ? DownloadUserIntent.active
      : i < 1020
      ? DownloadUserIntent.paused
      : i < 1080
      ? DownloadUserIntent.canceled
      : DownloadUserIntent.failed,
  destinationPath: '/fixture/download-$i',
  sourceDescriptor: {
    'provider': 'provider-${i % 2}',
    'owner': 'owner-${i % 3}',
    'nested': {'segments': [i, i + 1], 'title': 'Title $i'},
  },
  expectedBytes: 10000 + i,
  completedAtMillis: i < 900 ? 5000 + i : null,
  failureCategory: i >= 1080 && i < 1120
      ? DownloadFailureCategory.retainedCheckpoint
      : null,
  failureMessage: i >= 1080 && i < 1120 ? 'fixture failure' : null,
  allowPause: i % 5 != 0,
  retries: i % 4,
  parallelChunks: 1 + i % 5,
  awaitingAdmission: i >= 1160,
  updatedAtMillis: 4000 + i,
  enqueuedAtMillis: 3000 + i,
);

List<Map<String, Object?>> _wire(Iterable<LogicalDownloadRecordV2> rows) =>
    [for (final row in rows) row.toJson()];

bool _waiting(LogicalDownloadRecordV2 row) =>
    row.intent == DownloadUserIntent.active && row.awaitingAdmission;

// The paired CI checkout temporarily instruments the actual decoder just
// before its record constructor and exposes that count on the test worker.
// The ordinary suite uses the same public reads without any tracing protocol.
Future<void> _beginTrace(DownloadPersistenceWorker worker) async {
  if (_trace) {
    expect(await worker.run('debug.logicalRecordMaterializations', [true]), isNull);
  }
}

Future<int?> _endTrace(DownloadPersistenceWorker worker) async => _trace
    ? await worker.run('debug.logicalRecordMaterializations', [false]) as int
    : null;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('real persisted admission and capacity snapshots validate discarded rows '
      'without materializing them', () async {
    final root = await Directory.systemTemp.createTemp('aw-logical-projection-');
    Hive.init(root.path);
    final seed = await Hive.openBox<dynamic>(_boxName);
    final initial = <dynamic, dynamic>{
      for (var i = 0; i < 1200; i++) 'fixture-$i': _row(i).toJson(),
      // Legacy alias fields, whitespace, and a Hive key unrelated to the
      // logical ID must still decode identically and keep box order.
      123: (_row(1160).toJson()
        ..['logicalId'] = 'legacy-id'
        ..['schemaVersion'] = 1
        ..remove('mediaKind')
        ..remove('mediaId')
        ..['animeId'] = ' legacy-media '
        ..remove('unitKey')
        ..['episodeKey'] = ' legacy-episode '
        ..remove('allowPause')
        ..remove('enqueuedAtMillis')),
      'legacy-completion': (_row(0).toJson()
        ..['logicalId'] = 'legacy-completion'
        ..['completedAtMillis'] = 12.5),
      // An unusual but valid completed active waiter was included in the
      // original admission API. Capacity alone excludes completed models.
      'archive-waiting': (_row(0).toJson()
        ..['logicalId'] = 'archive-waiting'
        ..['awaitingAdmission'] = true),
      'invalid-schema': (_row(0).toJson()
        ..['schemaVersion'] = 0
        ..['sourceDescriptor'] = <dynamic, dynamic>{1: 'never converted'}),
      'invalid-source': (_row(0).toJson()..['sourceDescriptor'] = <int>[]),
      'scalar': 'not a record',
    };
    await seed.putAll(initial);
    await seed.close();
    final worker = DownloadPersistenceWorker.forDirectory(root.path);
    addTearDown(() async {
      await worker.close();
      await Hive.close();
      await root.delete(recursive: true);
    });
    final store = HiveLogicalDownloadStoreV2(boxName: _boxName, worker: worker);

    await _beginTrace(worker);
    final all = await store.all();
    final allCount = await _endTrace(worker);
    expect(all, hasLength(1203));
    if (_trace) expect(allCount, all.length);
    final expectedCapacity = _wire(all.where((row) => row.completedAtMillis == null));
    final expectedWaiting = _wire(all.where(_waiting));
    expect(expectedCapacity, hasLength(302));
    expect(expectedWaiting, hasLength(42));
    final legacy = all.singleWhere((row) => row.logicalId.value == 'legacy-id');
    expect(legacy.mediaId, 'legacy-media');
    expect(legacy.unitKey, 'legacy-episode');
    expect(legacy.mediaKind, DownloadMediaKind.videoEpisode);
    expect(legacy.allowPause, isTrue);
    expect(legacy.queueOrderMillis, legacy.updatedAtMillis);
    expect(expectedWaiting.map((row) => row['logicalId']), contains('archive-waiting'));
    expect(expectedCapacity.map((row) => row['logicalId']), contains('legacy-completion'));

    await _beginTrace(worker);
    for (var i = 0; i < _rounds; i++) {
      expect(_wire(await store.capacityRecords()), expectedCapacity);
      expect(_wire(await store.admissionRecords()), expectedWaiting);
    }
    final materialized = await _endTrace(worker);
    if (_trace) {
      expect(materialized, _rounds * (_stock
          ? 2 * all.length
          : expectedCapacity.length + expectedWaiting.length));
      final wireSha = sha256.convert(utf8.encode(jsonEncode([
        expectedCapacity, expectedWaiting,
      ])));
      debugPrint('LOGICAL_RECORD_MATERIALIZATION stock=$_stock '
          'scans=${2 * _rounds} validPerScan=${all.length} '
          'materialized=$materialized allMaterialized=$allCount '
          'capacity=${expectedCapacity.length} admission=${expectedWaiting.length} '
          'wireSha=$wireSha');
    }

    final held = await store.capacityRecords();
    final first = held.first;
    first.sourceDescriptor['owner'] = 'caller edit';
    (first.sourceDescriptor['nested'] as Map)['title'] = 'caller edit';
    expect(_wire(await store.capacityRecords()), expectedCapacity);
    // A fresh durable state change is seen on the next projection. Return it
    // to its original state to verify exact reopened storage below.
    final parked = all.singleWhere((row) => row.logicalId.value == 'fixture-900');
    await store.put(parked.copyWith(
      intent: DownloadUserIntent.active,
      awaitingAdmission: true,
    ));
    expect((await store.admissionRecords()).map((r) => r.logicalId), contains(parked.logicalId));
    await store.put(parked);
    expect(_wire(await store.admissionRecords()), expectedWaiting);

    // This row would otherwise be discarded from BOTH projections. The
    // original cast error must still reach the caller, not vanish behind an
    // early filter. The worker must survive the rejected read.
    await worker.run('hive.put', [_boxName, 'bad-source', (_row(0).toJson()
      ..['intent'] = 'paused'
      ..['sourceDescriptor'] = <dynamic, dynamic>{1: 'bad source key'})]);
    await expectLater(store.all(), throwsA(isA<TypeError>()));
    await expectLater(store.capacityRecords(), throwsA(isA<TypeError>()));
    await expectLater(store.admissionRecords(), throwsA(isA<TypeError>()));
    await worker.run('hive.delete', [_boxName, 'bad-source']);
    await worker.run('hive.put', [_boxName, 'bad-outer', <dynamic, dynamic>{
      1: 'bad outer key', 'completedAtMillis': 11, 'intent': 'paused',
    }]);
    await expectLater(store.capacityRecords(), throwsA(isA<TypeError>()));
    await expectLater(store.admissionRecords(), throwsA(isA<TypeError>()));
    await worker.run('hive.delete', [_boxName, 'bad-outer']);
    expect(_wire(await store.capacityRecords()), expectedCapacity);
    expect(_wire(await store.admissionRecords()), expectedWaiting);

    await worker.close();
    final reopened = await Hive.openBox<dynamic>(_boxName);
    expect(reopened.toMap(), initial);
    await reopened.close();
  }, timeout: const Timeout(Duration(seconds: 120)));
}
