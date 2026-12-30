import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

final _item = MultimediaItem(
  title: 'Offline show',
  url: 'show://one',
  posterUrl: '',
);

Episode _episode(int index) =>
    Episode(name: '$index', url: 'episode://$index');

LogicalDownloadRecordV2 _record(
  int index,
  String path, {
  required String id,
  int updated = 1,
}) => LogicalDownloadRecordV2(
  schemaVersion: kLogicalDownloadSchemaVersionV2,
  logicalId: DownloadLogicalId(id),
  mediaId: _item.url,
  unitKey: _episode(index).url,
  variantKey: id,
  generation: 1,
  taskId: 'task-$id',
  intent: DownloadUserIntent.active,
  destinationPath: path,
  sourceDescriptor: const {},
  updatedAtMillis: updated,
  completedAtMillis: 1,
  expectedBytes: 2,
);

class _Fixture {
  _Fixture(this.root, this.store, this.container);

  final Directory root;
  final InMemoryLogicalDownloadStoreV2 store;
  final ProviderContainer container;

  DownloadedFiles get files => container.read(downloadedFilesProvider.notifier);
  File file(int index) => File(p.join(root.path, '$index.mp4'));

  Future<void> check(int index) =>
      files.checkFile(_item, episode: _episode(index));

  String? saved(int index) => container.read(downloadedFilesProvider)[
    downloadedFileKey(_item, episode: _episode(index))
  ]?.path;

  Future<void> record(int index, {int? bytes = 2}) async {
    final path = file(index);
    if (bytes != null) await path.writeAsBytes(List<int>.filled(bytes, 1));
    await store.put(_record(index, path.path, id: 'one-$index'));
  }
}

Future<_Fixture> _fixture() async {
  final root = await Directory.systemTemp.createTemp('aw-card-integrity-');
  addTearDown(() => root.delete(recursive: true));
  final store = InMemoryLogicalDownloadStoreV2();
  final container = ProviderContainer(
    overrides: [logicalDownloadStoreV2Provider.overrideWithValue(store)],
  );
  addTearDown(container.dispose);
  return _Fixture(root, store, container);
}

void main() {
  const deadline = Timeout(Duration(seconds: 30));

  // This fixed workload is also run in a paired CI source-instrumented build.
  // It has precisely 30 selected artifacts, each with exactly one stat check.
  test('30 completed card artifacts receive independent live integrity checks', () async {
    final f = await _fixture();
    const count = 30;
    for (var i = 0; i < count; i++) {
      await f.record(i, bytes: switch (i) {
        27 => 0,
        28 => 1,
        29 => null,
        _ => 2,
      });
    }

    // Neither missing metadata nor an absent row needs a filesystem worker.
    // All present paths are absolute, so this is not a directory-lookup test.
    await Future.wait([f.check(count), f.check(count + 1)]);
    expect(f.container.read(downloadedFilesProvider), isEmpty);
    await Future.wait([
      for (var i = 0; i <= count + 1; i++) f.check(i),
    ]);
    for (var i = 0; i < 27; i++) {
      expect(f.saved(i), f.file(i).path);
    }
    for (var i = 27; i <= count + 1; i++) {
      expect(f.saved(i), isNull);
    }
    expect(f.container.read(downloadedFilesProvider).length, 27);
  }, timeout: deadline);

  test('later checks, variant fallback and direct playback use current bytes', () async {
    final f = await _fixture();
    await f.record(0);
    await f.record(1);
    await f.record(2);
    final brokenNewest = File(p.join(f.root.path, 'broken-newest.mp4'));
    await brokenNewest.writeAsBytes([1]);
    await f.store.put(_record(
      2,
      brokenNewest.path,
      id: 'newer-broken-2',
      updated: 2,
    ));

    await Future.wait([for (var i = 0; i < 3; i++) f.check(i)]);
    expect(f.saved(0), f.file(0).path);
    expect(f.saved(1), f.file(1).path);
    expect(f.saved(2), f.file(2).path);

    // The older valid file is now deleted, and the newest variant repaired.
    // A previous worker's validity result must never authorize new bytes.
    await f.file(0).delete();
    await f.file(1).writeAsBytes([1]);
    await f.file(2).delete();
    await brokenNewest.writeAsBytes([1, 2]);
    await Future.wait([for (var i = 0; i < 3; i++) f.check(i)]);
    expect(f.saved(0), isNull);
    expect(f.saved(1), isNull);
    expect(f.saved(2), brokenNewest.path);

    await brokenNewest.delete();
    expect(
      await f.files.resolveFile(_item, episode: _episode(2)),
      isNull,
    );
    await f.file(2).writeAsBytes([1, 2]);
    expect(
      (await f.files.resolveFile(_item, episode: _episode(2)))?.path,
      f.file(2).path,
    );
  }, timeout: deadline);
}
