import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const stock = bool.fromEnvironment('AW_CARD_DOCUMENTS_STOCK');
final _item = MultimediaItem(
  title: 'Offline show',
  url: 'show://one',
  posterUrl: '',
);
Episode _episode(int index) =>
    Episode(name: '$index', url: 'episode://$index');
String _relativePath(int index) => p.join('Downloads', '$index.mp4');

Future<File> _write(Directory root, int index, {int bytes = 2}) async {
  final file = File(p.join(root.path, _relativePath(index)));
  await file.parent.create(recursive: true);
  return file.writeAsBytes(List<int>.filled(bytes, 1));
}

LogicalDownloadRecordV2 _record(int index, String path) =>
    LogicalDownloadRecordV2(
      schemaVersion: kLogicalDownloadSchemaVersionV2,
      logicalId: DownloadLogicalId('one-$index'),
      mediaId: _item.url,
      unitKey: _episode(index).url,
      variantKey: 'sub',
      generation: 1,
      taskId: 'task-$index',
      intent: DownloadUserIntent.active,
      destinationPath: path,
      sourceDescriptor: const {},
      updatedAtMillis: 1,
      completedAtMillis: 1,
      expectedBytes: 2,
    );

class _Paths extends PathProviderPlatform {
  _Paths(this.directory);

  String directory;
  int calls = 0;
  bool failNext = false;
  Completer<String?>? holdNext;
  final heldStarted = Completer<void>();

  @override
  Future<String?> getApplicationDocumentsPath() async {
    calls++;
    final held = holdNext;
    if (held != null) {
      holdNext = null;
      heldStarted.complete();
      return held.future;
    }
    if (failNext) {
      failNext = false;
      throw StateError('documents lookup failed');
    }
    return directory;
  }
}

class _Fixture {
  _Fixture(this.root, this.paths, this.store, this.container);

  final Directory root;
  final _Paths paths;
  final InMemoryLogicalDownloadStoreV2 store;
  final ProviderContainer container;

  DownloadedFiles get files => container.read(downloadedFilesProvider.notifier);

  Future<void> check(int index) =>
      files.checkFile(_item, episode: _episode(index));
  String? saved(int index) => container.read(downloadedFilesProvider)[
    downloadedFileKey(_item, episode: _episode(index))
  ]?.path;
}

Future<_Fixture> _fixture() async {
  final root = await Directory.systemTemp.createTemp('aw-card-documents-');
  addTearDown(() => root.delete(recursive: true));
  final paths = _Paths(root.path);
  final previous = PathProviderPlatform.instance;
  PathProviderPlatform.instance = paths;
  addTearDown(() => PathProviderPlatform.instance = previous);
  final store = InMemoryLogicalDownloadStoreV2();
  final container = ProviderContainer(
    overrides: [logicalDownloadStoreV2Provider.overrideWithValue(store)],
  );
  addTearDown(container.dispose);
  return _Fixture(root, paths, store, container);
}

void main() {
  const deadline = Timeout(Duration(seconds: 30));

  test('one relative-path lookup per successful card batch, fresh verification and playback', () async {
    final f = await _fixture();
    const count = 30;
    for (var i = 0; i < count; i++) {
      if (i < count - 1) {
        // Include a wrong-size file and an absent file in the same batch.
        await _write(f.root, i, bytes: i == count - 2 ? 1 : 2);
      }
      await f.store.put(_record(i, _relativePath(i)));
    }
    final absolute = await _write(f.root, count);
    await f.store.put(_record(count, absolute.path));
    await Future.wait([f.check(count), f.check(count + 1)]);
    expect(f.paths.calls, 0);
    expect(f.saved(count), absolute.path);
    expect(f.saved(count + 1), isNull);

    await Future.wait([
      for (var i = 0; i <= count + 1; i++) f.check(i),
    ]);
    final firstBatchCalls = f.paths.calls;
    expect(firstBatchCalls, stock ? count : 1);
    for (var i = 0; i < count - 2; i++) {
      expect(f.saved(i), p.join(f.root.path, _relativePath(i)));
    }
    expect(f.saved(count - 2), isNull);
    expect(f.saved(count - 1), isNull);
    expect(f.saved(count), absolute.path);
    expect(f.saved(count + 1), isNull);

    // Each batch still verifies the current bytes, not a cached validity result.
    await File(p.join(f.root.path, _relativePath(1))).delete();
    await Future.wait([f.check(0), f.check(1)]);
    final deletionCalls = f.paths.calls - firstBatchCalls;
    expect(deletionCalls, stock ? 2 : 1);
    expect(f.saved(0), p.join(f.root.path, _relativePath(0)));
    expect(f.saved(1), isNull);

    // No cross-batch or direct-playback documents path is retained.
    final relocated = await Directory(p.join(f.root.path, 'relocated')).create();
    final relocatedFile = await _write(relocated, 0);
    f.paths.directory = relocated.path;
    var before = f.paths.calls;
    final playback = await f.files.resolveFile(_item, episode: _episode(0));
    expect(playback?.path, relocatedFile.path);
    expect(f.paths.calls - before, 1);
    before = f.paths.calls;
    await Future.wait([f.check(0), f.check(1)]);
    final relocatedCalls = f.paths.calls - before;
    expect(relocatedCalls, stock ? 2 : 1);
    expect(f.saved(0), relocatedFile.path);
    expect(f.saved(1), isNull);
    debugPrint(
      'C22 documents: batch=$firstBatchCalls '
      'deletion=$deletionCalls relocated=$relocatedCalls playback=1 '
      'real file integrity outcomes unchanged',
    );
  }, timeout: deadline);

  test('failed lookup does not poison unrelated cards or a later batch', () async {
    final f = await _fixture();
    for (var i = 0; i < 3; i++) {
      await _write(f.root, i);
      await f.store.put(_record(i, _relativePath(i)));
    }
    final absolute = await _write(f.root, 3);
    await f.store.put(_record(3, absolute.path));
    f.paths.failNext = true;
    final first = expectLater(f.check(0), throwsStateError);
    await Future.wait([first, f.check(1), f.check(2), f.check(3)]);
    expect(f.paths.calls, 3);
    expect(f.saved(0), isNull);
    expect(f.saved(1), p.join(f.root.path, _relativePath(1)));
    expect(f.saved(2), p.join(f.root.path, _relativePath(2)));
    expect(f.saved(3), absolute.path);

    await Future.wait([f.check(0), f.check(1)]);
    expect(f.paths.calls, 3 + (stock ? 2 : 1));
    expect(f.saved(0), p.join(f.root.path, _relativePath(0)));
    expect(f.saved(1), p.join(f.root.path, _relativePath(1)));
  }, timeout: deadline);

  test('an older held directory lookup cannot overwrite a newer card batch', () async {
    final f = await _fixture();
    await _write(f.root, 0);
    await _write(f.root, 1);
    await f.store.put(_record(0, _relativePath(0)));
    await f.store.put(_record(1, _relativePath(1)));

    final held = Completer<String?>();
    f.paths.holdNext = held;
    final older = Future.wait([f.check(0), f.check(1)]);
    try {
      await f.paths.heldStarted.future.timeout(const Duration(seconds: 5));
      final relocated = await Directory(p.join(f.root.path, 'relocated')).create();
      final first = await _write(relocated, 0);
      final second = await _write(relocated, 1);
      f.paths.directory = relocated.path;
      await Future.wait([f.check(0), f.check(1)])
          .timeout(const Duration(seconds: 5));
      expect(f.saved(0), first.path);
      expect(f.saved(1), second.path);
      held.complete(f.root.path);
      await older.timeout(const Duration(seconds: 5));
      expect(f.saved(0), first.path);
      expect(f.saved(1), second.path);
      expect(f.paths.calls, stock ? 4 : 2);
    } finally {
      if (!held.isCompleted) held.complete(f.root.path);
      await older.timeout(const Duration(seconds: 5));
    }
  }, timeout: deadline);
}
