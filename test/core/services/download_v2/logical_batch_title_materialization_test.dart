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

const _trace = bool.fromEnvironment('LOGICAL_BATCH_TITLE_TRACE');
const _stock = bool.fromEnvironment('LOGICAL_BATCH_TITLE_STOCK');
const _largeBox = 'logical_batch_title_inventory';
const _smallBox = 'logical_batch_title_small_inventory';
const _title = 'wanted';
const _rounds = 5;

LogicalDownloadRecordV2 _row(int i) => LogicalDownloadRecordV2(
  schemaVersion: kLogicalDownloadSchemaVersionV2,
  logicalId: DownloadLogicalId('inventory-$i'),
  mediaKind: i < 24 || (i >= 48 && i.isEven)
      ? DownloadMediaKind.videoEpisode
      : DownloadMediaKind.mangaChapter,
  mediaId: i < 48 ? _title : 'other-${i % 37}',
  unitKey: 'unit-$i',
  variantKey: 'default',
  generation: 1 + i % 3,
  taskId: 'task-$i',
  intent: DownloadUserIntent.values[i % DownloadUserIntent.values.length],
  destinationPath: '/fixture/download-$i',
  sourceDescriptor: {
    'provider': 'provider-${i % 3}',
    'owner': 'owner-${i % 2}',
    'nested': {'segments': [i, i + 1], 'title': 'Fixture $i'},
  },
  expectedBytes: 10000 + i,
  completedAtMillis: i % 3 == 0 ? 5000 + i : null,
  allowPause: i % 4 != 0,
  retries: i % 4,
  parallelChunks: 1 + i % 5,
  awaitingAdmission: i % 5 == 0,
  updatedAtMillis: 4000 + i,
  enqueuedAtMillis: 3000 + i,
);

List<Map<String, Object?>> _wire(Iterable<LogicalDownloadRecordV2> rows) =>
    [for (final row in rows) row.toJson()];

bool _wantedVideo(LogicalDownloadRecordV2 row) =>
    row.mediaKind == DownloadMediaKind.videoEpisode && row.mediaId == _title;

// The paired CI copies instrument the actual decoder's materialization
// site only while exercising the normal durable store API.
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

  test('reopened large batch-title inventory validates unrelated rows '
      'without constructing them', () async {
    final root = await Directory.systemTemp.createTemp('aw-batch-title-inventory-');
    Hive.init(root.path);
    final worker = DownloadPersistenceWorker.forDirectory(root.path);
    addTearDown(() async {
      await worker.close();
      await Hive.close();
      await root.delete(recursive: true);
    });
    final initial = <dynamic, dynamic>{
      for (var i = 0; i < 1200; i++) 'inventory-$i': _row(i).toJson(),
      // Canonical title ID falls back to the old persisted aliases.
      123: (_row(0).toJson()
        ..['logicalId'] = 'legacy-wanted'
        ..['schemaVersion'] = 1
        ..remove('mediaKind')
        ..remove('mediaId')
        ..['animeId'] = ' wanted '
        ..remove('unitKey')
        ..['episodeKey'] = ' legacy episode '
        ..remove('enqueuedAtMillis')
        ..remove('allowPause')
        ..['completedAtMillis'] = 12.5),
      // Unknown media kinds retain the original default to video.
      'unknown-video': (_row(0).toJson()
        ..['logicalId'] = 'unknown-video'
        ..['mediaKind'] = 'legacy unknown'
        ..['mediaId'] = ' wanted '),
      'empty-title-alias': (_row(0).toJson()
        ..['logicalId'] = 'empty-title-alias'
        ..['mediaId'] = '   '
        ..['animeId'] = _title),
      // A nonempty current ID takes precedence over its old alias.
      'conflicting-alias': (_row(0).toJson()
        ..['logicalId'] = 'conflicting-alias'
        ..['mediaId'] = 'other title'
        ..['animeId'] = _title),
      'invalid-schema': (_row(0).toJson()
        ..['schemaVersion'] = 0
        ..['sourceDescriptor'] = <dynamic, dynamic>{1: 'not converted'}),
      'invalid-title': (_row(0).toJson()
        ..['mediaId'] = ''
        ..['sourceDescriptor'] = <dynamic, dynamic>{1: 'not converted'}),
      'scalar': 'not a record',
    };
    final smallInitial = <dynamic, dynamic>{
      for (var i = 0; i < 30; i++) 'inventory-$i': _row(i).toJson(),
      'scalar': 'not a record',
    };
    final seed = await Hive.openBox<dynamic>(_largeBox);
    await seed.putAll(initial);
    await seed.close();
    final smallSeed = await Hive.openBox<dynamic>(_smallBox);
    await smallSeed.putAll(smallInitial);
    await smallSeed.close();

    final store = HiveLogicalDownloadStoreV2(boxName: _largeBox, worker: worker);
    final small = HiveLogicalDownloadStoreV2(boxName: _smallBox, worker: worker);
    await _beginTrace(worker);
    final all = await store.all();
    final allCount = await _endTrace(worker);
    expect(all, hasLength(1204));
    if (_trace) expect(allCount, all.length);
    final expectedRows = all.where(_wantedVideo).toList();
    final expected = _wire(expectedRows);
    expect(expectedRows, hasLength(27));
    expect(expectedRows.map((row) => row.intent).toSet(), DownloadUserIntent.values.toSet());
    expect(expectedRows.map((row) => row.sourceDescriptor['provider']).toSet(),
        {'provider-0', 'provider-1', 'provider-2'});
    expect(expectedRows.any((row) => row.completedAtMillis != null), isTrue);
    final legacy = expectedRows.singleWhere((row) => row.logicalId.value == 'legacy-wanted');
    expect(legacy.mediaId, _title);
    expect(legacy.unitKey, 'legacy episode');
    expect(legacy.mediaKind, DownloadMediaKind.videoEpisode);
    expect(legacy.allowPause, isTrue);
    expect(legacy.completedAtMillis, isNull);
    expect(legacy.queueOrderMillis, legacy.updatedAtMillis);

    await _beginTrace(worker);
    for (var i = 0; i < _rounds; i++) {
      final projected = await store.batchTitleVideos(' wanted ');
      expect(projected.titleFiltered, isTrue);
      expect(_wire(projected.records), expected);
    }
    final materialized = await _endTrace(worker);
    if (_trace) {
      expect(materialized, _rounds * (_stock ? all.length : expectedRows.length));
      final wireSha = sha256.convert(utf8.encode(jsonEncode(expected)));
      debugPrint('LOGICAL_BATCH_TITLE_MATERIALIZATION stock=$_stock scans=$_rounds '
          'validPerScan=${all.length} materialized=$materialized '
          'allMaterialized=$allCount titleRows=${expectedRows.length} wireSha=$wireSha');
    }

    final noTitle = await store.batchTitleVideos('   ');
    expect(noTitle.titleFiltered, isTrue);
    expect(noTitle.records, isEmpty);
    final another = await store.batchTitleVideos(' other title ');
    expect(another.titleFiltered, isTrue);
    expect(another.records.single.logicalId.value, 'conflicting-alias');
    final held = (await store.batchTitleVideos(_title)).records.first;
    held.sourceDescriptor['owner'] = 'caller edit';
    ((held.sourceDescriptor['nested'] as Map)['segments'] as List).clear();
    expect(_wire((await store.batchTitleVideos(_title)).records), expected);

    final changedTitle = all.singleWhere((row) => row.logicalId.value == 'inventory-0');
    await store.put(changedTitle.copyWith(mediaId: 'moved elsewhere'));
    expect((await store.batchTitleVideos(_title)).records, hasLength(26));
    await store.put(changedTitle);
    final changedKind = all.singleWhere((row) => row.logicalId.value == 'inventory-24');
    await store.put(changedKind.copyWith(mediaKind: DownloadMediaKind.videoEpisode));
    expect((await store.batchTitleVideos(_title)).records, hasLength(28));
    await store.put(changedKind);
    expect(_wire((await store.batchTitleVideos(_title)).records), expected);

    // The threshold is the physical box length, not hydrated valid rows.
    // A small read still intentionally returns the full inventory.
    final smallAll = await small.all();
    expect(smallAll, hasLength(30));
    final smallRead = await small.batchTitleVideos(_title);
    expect(smallRead.titleFiltered, isFalse);
    expect(_wire(smallRead.records), _wire(smallAll));
    await worker.run('hive.put', [_smallBox, 'threshold', 'ignored scalar']);
    final atThreshold = await small.batchTitleVideos(_title);
    expect(atThreshold.titleFiltered, isTrue);
    expect(atThreshold.records, hasLength(24));
    expect(_wire(atThreshold.records), _wire(smallAll.where(_wantedVideo)));
    await worker.run('hive.delete', [_smallBox, 'threshold']);
    expect((await small.batchTitleVideos(_title)).titleFiltered, isFalse);

    // Never skip validation merely because a row is irrelevant to this
    // title or is manga. The original TypeError must reach the caller.
    await worker.run('hive.put', [_largeBox, 'bad-source', (_row(48).toJson()
      ..['mediaKind'] = 'mangaChapter'
      ..['sourceDescriptor'] = <dynamic, dynamic>{1: 'bad source key'})]);
    await expectLater(store.all(), throwsA(isA<TypeError>()));
    await expectLater(store.batchTitleVideos(_title), throwsA(isA<TypeError>()));
    await worker.run('hive.delete', [_largeBox, 'bad-source']);
    await worker.run('hive.put', [_largeBox, 'bad-outer', <dynamic, dynamic>{
      1: 'bad key', 'mediaId': 'unrelated', 'mediaKind': 'mangaChapter',
    }]);
    await expectLater(store.batchTitleVideos(_title), throwsA(isA<TypeError>()));
    await worker.run('hive.delete', [_largeBox, 'bad-outer']);
    expect(_wire((await store.batchTitleVideos(_title)).records), expected);

    await worker.close();
    final persisted = await Hive.openBox<dynamic>(_largeBox);
    final smallPersisted = await Hive.openBox<dynamic>(_smallBox);
    expect(persisted.toMap(), initial);
    expect(smallPersisted.toMap(), smallInitial);
    await persisted.close();
    await smallPersisted.close();
  }, timeout: const Timeout(Duration(seconds: 120)));
}
