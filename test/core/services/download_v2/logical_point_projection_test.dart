import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

const _boxName = 'logical_point_projection_fixture';
const _measuredRows = 120;
const _sweeps = 2;
const _trace = bool.fromEnvironment('LOGICAL_POINT_PROJECTION_TRACE');
const _stock = bool.fromEnvironment('LOGICAL_POINT_PROJECTION_STOCK');

LogicalDownloadRecordV2 _row(String id, int i) => LogicalDownloadRecordV2(
  schemaVersion: kLogicalDownloadSchemaVersionV2,
  logicalId: DownloadLogicalId(id),
  mediaKind: i.isEven ? DownloadMediaKind.videoEpisode : DownloadMediaKind.mangaChapter,
  mediaId: 'media-${i % 10}',
  unitKey: 'unit-$i',
  variantKey: 'default',
  generation: 1 + i % 3,
  taskId: 'task-$i',
  intent: i.isEven ? DownloadUserIntent.active : DownloadUserIntent.paused,
  destinationPath: '/fixture/download-$i',
  sourceDescriptor: {
    'provider': 'provider-${i % 2}',
    'owner': 'owner-${i % 3}',
    'nested': {'segments': [i, i + 1], 'title': 'Fixture $i'},
  },
  expectedBytes: 10000 + i,
  completedAtMillis: i % 4 == 0 ? 5000 + i : null,
  allowPause: i % 3 != 0,
  retries: i % 4,
  parallelChunks: 1 + i % 5,
  awaitingAdmission: i % 3 == 0,
  updatedAtMillis: 4000 + i,
  enqueuedAtMillis: 3000 + i,
);

Future<void> _expectDecodeFailure(
  HiveLogicalDownloadStoreV2 store,
  String key,
) async {
  Object? failure;
  StackTrace? originalStack;
  try {
    await store.get(DownloadLogicalId(key));
  } catch (error, stack) {
    failure = error;
    originalStack = stack;
  }
  expect(failure, isA<TypeError>());
  // The worker protocol must preserve the actual decoder stack rather than
  // replace this with a generic missing-record or isolate-exit error.
  expect(originalStack.toString(), contains('LogicalDownloadRecordV2'));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('real persisted logical point reads preserve decode, detached records '
      'and fresh mutations', () async {
    final root = await Directory.systemTemp.createTemp('aw-logical-point-');
    Hive.init(root.path);
    var worker = DownloadPersistenceWorker.forDirectory(root.path);
    addTearDown(() async {
      await worker.close();
      await Hive.close();
      await root.delete(recursive: true);
    });
    final measured = [
      for (var i = 0; i < _measuredRows; i++) _row('point-measured-$i', i),
    ];
    final initial = <dynamic, dynamic>{
      for (final row in measured)
        row.logicalId.value: (row.toJson()
          // Persisted old aliases and unknown fields are deliberately present
          // in this fixture; they cannot escape into the typed record.
          ..['animeId'] = 'ignored legacy title'
          ..['episodeKey'] = 'ignored legacy unit'
          ..['unknownLegacyMetadata'] = {'unused': [1, 2, 3]}),
      for (var i = 0; i < 480; i++) 'unrelated-$i': _row('unrelated-$i', 1000 + i).toJson(),
      'mutable': _row('mutable', 900).toJson(),
      'legacy-key': (_row('legacy-id', 810).toJson()
        ..['schemaVersion'] = 1
        ..remove('mediaKind')
        ..remove('mediaId')
        ..['animeId'] = ' legacy media '
        ..remove('unitKey')
        ..['episodeKey'] = ' legacy episode '
        ..remove('allowPause')
        ..remove('enqueuedAtMillis')
        ..['completedAtMillis'] = 5.5),
      'bad-source': (_row('bad-source', 0).toJson()
        ..['sourceDescriptor'] = <dynamic, dynamic>{1: 'invalid key'}),
      'bad-outer': <dynamic, dynamic>{1: 'invalid key', 'logicalId': 'bad-outer'},
      'invalid-schema': (_row('invalid-schema', 0).toJson()
        ..['schemaVersion'] = 0
        ..['sourceDescriptor'] = <dynamic, dynamic>{1: 'ignored invalid key'}),
      'scalar': 'not a record',
    };
    final seed = await Hive.openBox<dynamic>(_boxName);
    await seed.putAll(initial);
    await seed.close();
    final store = HiveLogicalDownloadStoreV2(boxName: _boxName, worker: worker);

    // This workload goes through the ordinary public store API on a real
    // worker reopening the Hive box. Paired CI instruments its actual
    // decoder and response sites temporarily (no production tracing).
    final outputs = <Map<String, Object?>>[];
    var rawFields = 0;
    var sourceFields = 0;
    for (var sweep = 0; sweep < _sweeps; sweep++) {
      for (final row in measured) {
        final got = await store.get(row.logicalId);
        expect(got?.toJson(), row.toJson());
        outputs.add(got!.toJson());
        rawFields += (initial[row.logicalId.value] as Map).length;
        sourceFields += row.sourceDescriptor.length;
      }
    }
    final wireSha = sha256.convert(utf8.encode(jsonEncode(outputs)));
    debugPrint('LOGICAL_POINT_FIXTURE reads=${outputs.length} '
        'persistedRawFields=$rawFields sourceFields=$sourceFields wireSha=$wireSha');
    if (_trace) {
      // This operation and its counters exist only in the temporary paired
      // CI checkout. Ordinary tests exercise the public API unchanged.
      final stats = await worker.run('debug.logicalPointStats', []) as Map;
      expect(stats['decodedRows'], _stock ? 0 : outputs.length);
      expect(stats['decodedOuterFields'], _stock ? 0 : rawFields);
      expect(stats['decodedSourceFields'], _stock ? 0 : sourceFields);
      expect(stats['rawRows'], _stock ? outputs.length : 0);
      expect(stats['rawFields'], _stock ? rawFields : 0);
      expect(stats['modelRows'], _stock ? 0 : outputs.length);
      debugPrint('LOGICAL_POINT_WORKER stock=$_stock stats=${jsonEncode(stats)}');
    }

    const aliasKey = DownloadLogicalId('legacy-key');
    final legacy = await store.get(aliasKey);
    expect(legacy?.toJson(),
        LogicalDownloadRecordV2.fromJson(initial[aliasKey.value])?.toJson());
    expect(legacy!.logicalId, const DownloadLogicalId('legacy-id'));
    expect(legacy.mediaId, 'legacy media');
    expect(legacy.unitKey, 'legacy episode');
    expect(legacy.mediaKind, DownloadMediaKind.videoEpisode);
    expect(legacy.completedAtMillis, isNull);
    expect(legacy.allowPause, isTrue);
    expect(legacy.queueOrderMillis, legacy.updatedAtMillis);
    expect(await store.get(const DownloadLogicalId('missing')), isNull);
    expect(await store.get(const DownloadLogicalId('scalar')), isNull);
    expect(await store.get(const DownloadLogicalId('invalid-schema')), isNull);
    await _expectDecodeFailure(store, 'bad-source');
    await _expectDecodeFailure(store, 'bad-outer');

    // Independently read snapshots, including nested mutable source fields,
    // remain detached from each other and the worker-owned raw data.
    const id = DownloadLogicalId('mutable');
    final original = _row(id.value, 900);
    final held = (await store.get(id))!;
    final sibling = (await store.get(id))!;
    held.sourceDescriptor['owner'] = 'caller edit';
    ((held.sourceDescriptor['nested'] as Map)['segments'] as List).clear();
    expect(sibling.toJson(), original.toJson());
    expect((await store.get(id))!.toJson(), original.toJson());

    // Mutations still serialize per logical ID and read the current durable
    // state each time. A failed callback does not overwrite persisted data.
    final startBytes = original.expectedBytes!;
    final changed = await Future.wait([
      for (var i = 0; i < 12; i++)
        store.mutate(id, (current) => current!.copyWith(
          expectedBytes: current.expectedBytes! + 1,
        )),
    ]);
    expect(changed.map((record) => record!.expectedBytes),
        orderedEquals([for (var i = 1; i <= 12; i++) startBytes + i]));
    final failure = StateError('fixture mutation rejected');
    await expectLater(store.mutate(id, (_) => throw failure), throwsA(same(failure)));
    final confirmed = changed.last!;
    expect((await store.get(id))!.toJson(), confirmed.toJson());
    final replacement = confirmed.copyWith(expectedBytes: 123456, updatedAtMillis: 99999);
    await worker.run('hive.put', [_boxName, id.value, replacement.toJson()]);
    expect((await store.get(id))!.toJson(), replacement.toJson());
    initial[id.value] = replacement.toJson();

    await worker.close();
    await expectLater(store.get(id), throwsStateError);
    final persisted = await Hive.openBox<dynamic>(_boxName);
    expect(persisted.toMap(), initial);
    await persisted.close();
    worker = DownloadPersistenceWorker.forDirectory(root.path);
    final reloaded = HiveLogicalDownloadStoreV2(boxName: _boxName, worker: worker);
    expect((await reloaded.get(id))!.toJson(), replacement.toJson());
    await _expectDecodeFailure(reloaded, 'bad-source');
    // A rejected malformed record must not stop the persistence worker.
    expect((await reloaded.get(id))!.toJson(), replacement.toJson());
  }, timeout: const Timeout(Duration(seconds: 120)));
}
