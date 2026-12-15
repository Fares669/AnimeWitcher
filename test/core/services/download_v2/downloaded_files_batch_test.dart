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

final _item = MultimediaItem(title: 'Show', url: 'show://one', posterUrl: '');
Episode _episode(int number) =>
    Episode(name: '$number', url: 'episode://$number');

void main() {
  Future<Directory> scopedFiles() async {
    final directory = await Directory.systemTemp.createTemp(
      'aw-resume-trust-fixture-',
    );
    addTearDown(() => directory.delete(recursive: true));
    return directory;
  }

  LogicalDownloadRecordV2 scopedRecord(
    File file,
    String id,
    String work,
    int updated,
  ) => LogicalDownloadRecordV2(
    schemaVersion: kLogicalDownloadSchemaVersionV2,
    logicalId: DownloadLogicalId(id),
    mediaId: work,
    unitKey: 'chapter://same-tracking-key',
    variantKey: 'fixture',
    generation: 1,
    taskId: 'task-$id',
    intent: DownloadUserIntent.active,
    destinationPath: file.path,
    sourceDescriptor: const {},
    updatedAtMillis: updated,
    completedAtMillis: 1,
    expectedBytes: 2,
  );

  Future<DownloadedFiles> resolverWith(
    List<LogicalDownloadRecordV2> rows,
  ) async {
    final store = _CountingStore();
    for (final row in rows) {
      await store.put(row);
    }
    final container = ProviderContainer(
      overrides: [logicalDownloadStoreV2Provider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);
    return container.read(downloadedFilesProvider.notifier);
  }

  Future<File?> resume(DownloadedFiles resolver, MultimediaItem item) =>
      resolver.resolveFileForTrackingUrl(
        'chapter://same-tracking-key',
        item: item,
      );

  test('UI684 a verified local resume prefers its exact durable work over a newer other title', () async {
    final root = await scopedFiles();
    final mine = await File('${root.path}/matching.mp4').writeAsBytes([1, 2]);
    final other = await File('${root.path}/wrong.mp4').writeAsBytes([3, 4]);
    final files = await resolverWith([
      scopedRecord(other, 'other-newer', '1084', 9),
      scopedRecord(mine, 'exact-known', '1082', 4),
    ]);
    expect(
      (await resume(files, _item.copyWith(tmdbId: 1082)))?.path,
      mine.path,
    );
  });

  test('UI685 a single same-tracking file of a different identified work is not offered for resume', () async {
    final root = await scopedFiles();
    final other = await File('${root.path}/competing.mp4').writeAsBytes([1, 2]);
    final files = await resolverWith([
      scopedRecord(other, 'single-other', '1184', 9),
    ]);
    final known = _item.copyWith(tmdbId: 1182);
    expect(await resume(files, known), isNull);
    // Playback's ordinary fallback may recheck the episode after a rejected
    // tracking lookup. It must not reintroduce the incompatible bytes.
    expect(
      await files.resolveFile(
        known,
        episode: Episode(
          name: 'Same saved URL',
          url: 'chapter://same-tracking-key',
        ),
      ),
      isNull,
    );
  });

  test('UI686 damaged exact bytes cannot fall back to ambiguous URL-keyed bytes when another work shares the key', () async {
    final root = await scopedFiles();
    final broken = await File('${root.path}/broken.mp4').writeAsBytes([1]);
    final previous = await File('${root.path}/trusted-legacy.mp4')
        .writeAsBytes([2, 3]);
    final other = await File('${root.path}/other-newest.mp4')
        .writeAsBytes([4, 5]);
    final files = await resolverWith([
      scopedRecord(other, 'wrong-newest', '1284', 90),
      scopedRecord(broken, 'matching-bytes-damaged', '1282', 20),
      scopedRecord(previous, 'compatible-url-save', _item.url, 5),
    ]);
    expect(await resume(files, _item.copyWith(tmdbId: 1282)), isNull);
  });

  test('UI687 two unrelated durable work IDs do not authorize an arbitrary weak-history local file', () async {
    final root = await scopedFiles();
    final first = await File('${root.path}/same-key-a.mp4')
        .writeAsBytes([1, 2]);
    final second = await File('${root.path}/same-key-b.mp4')
        .writeAsBytes([3, 4]);
    final files = await resolverWith([
      scopedRecord(first, 'ambiguous-first', '1382', 4),
      scopedRecord(second, 'ambiguous-second', '1384', 9),
    ]);
    expect(await resume(files, _item), isNull);
    expect(
      await files.resolveFile(
        _item,
        episode: Episode(
          name: 'Same saved URL',
          url: 'chapter://same-tracking-key',
        ),
      ),
      isNull,
    );
  });

  test('UI688 weak history still resolves a coherent single-enriched-work set of saved variants', () async {
    final root = await scopedFiles();
    final first = await File('${root.path}/older-cut.mp4').writeAsBytes([1, 2]);
    final second = await File('${root.path}/newer-cut.mp4')
        .writeAsBytes([3, 4]);
    final files = await resolverWith([
      scopedRecord(first, 'same-work-first-quality', '1482', 4),
      scopedRecord(second, 'same-work-second-quality', '1482', 9),
    ]);
    expect((await resume(files, _item))?.path, second.path);
  });

  test('a full card batch reads its completed files once', () async {
    const count = 128;
    final root = await Directory.systemTemp.createTemp('aw-file-owned-batch-');
    addTearDown(() => root.delete(recursive: true));
    final file = await File('${root.path}/episode.mp4').writeAsBytes([1, 2]);
    final store = _CountingStore();
    for (var i = 0; i < count; i++) {
      await store.put(_record(file.path, number: i));
    }
    final container = ProviderContainer(
      overrides: [logicalDownloadStoreV2Provider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);
    final files = container.read(downloadedFilesProvider.notifier);
    final original = debugPrint;
    final copies = <String>[];
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message?.startsWith('DETAILS0199_COPY_') ?? false) {
        copies.add(message!);
      }
    };
    try {
      await Future.wait([
        for (var i = 0; i < count; i++)
          files.checkFile(_item, episode: _episode(i)),
      ]);
    } finally {
      debugPrint = original;
    }
    expect(store.scans, 1);
    expect(container.read(downloadedFilesProvider).length, count);
    for (var i = 0; i < count; i++) {
      final key = downloadedFileKey(_item, episode: _episode(i));
      expect(container.read(downloadedFilesProvider)[key]?.path, file.path);
    }
    if (const bool.fromEnvironment('AW_CYCLE0199_INSTRUMENTED')) {
      const stock = bool.fromEnvironment('AW_CYCLE0199_STOCK');
      expect(
        copies,
        stock
            ? ['DETAILS0199_COPY_BATCH=128', 'DETAILS0199_COPY_BUCKETS=128/128']
            : ['DETAILS0199_COPY_BATCH=0', 'DETAILS0199_COPY_BUCKETS=0/0'],
      );
      debugPrint('DETAILS0199 copied references=$copies');
    }
  });

  test('older absent batch cannot overwrite a newer completed file', () async {
    final root = await Directory.systemTemp.createTemp('aw-file-race-');
    addTearDown(() => root.delete(recursive: true));
    final gate = Completer<void>();
    final store = _CountingStore(firstScanGate: gate);
    final container = ProviderContainer(
      overrides: [logicalDownloadStoreV2Provider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);
    final files = container.read(downloadedFilesProvider.notifier);
    final episode = _episode(1);
    final older = files.checkFile(_item, episode: episode);
    await store.firstScanStarted.future;
    final file = await File('${root.path}/one.mp4').writeAsBytes([1, 2]);
    await store.put(_record(file.path));
    await files.checkFile(_item, episode: episode);
    final key = downloadedFileKey(_item, episode: episode);
    expect(container.read(downloadedFilesProvider)[key]?.path, file.path);
    gate.complete();
    await older;
    expect(container.read(downloadedFilesProvider)[key]?.path, file.path);
  });

  test('100 absent rows share one scan and publish no map changes', () async {
    final store = _CountingStore();
    final container = ProviderContainer(
      overrides: [logicalDownloadStoreV2Provider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);
    var changes = 0;
    container.listen(downloadedFilesProvider, (_, _) => changes++);
    final files = container.read(downloadedFilesProvider.notifier);
    await Future.wait([
      for (var i = 0; i < 100; i++)
        files.checkFile(_item, episode: _episode(i)),
    ]);
    expect(store.scans, 1);
    expect(changes, 0);
    expect(container.read(downloadedFilesProvider), isEmpty);
  });

  test(
    'batch detects later completed, external bytes and deleted records',
    () async {
      final root = await Directory.systemTemp.createTemp('aw-file-batch-');
      addTearDown(() => root.delete(recursive: true));
      final store = _CountingStore();
      final container = ProviderContainer(
        overrides: [logicalDownloadStoreV2Provider.overrideWithValue(store)],
      );
      addTearDown(container.dispose);
      var changes = 0;
      container.listen(downloadedFilesProvider, (_, _) => changes++);
      final files = container.read(downloadedFilesProvider.notifier);
      final episode = _episode(1);
      final key = downloadedFileKey(_item, episode: episode);
      await files.checkFile(_item, episode: episode);
      final file = File('${root.path}/one.mp4');
      final record = _record(file.path);
      await store.put(record);
      await files.checkFile(_item, episode: episode);
      expect(container.read(downloadedFilesProvider)[key], isNull);
      await file.writeAsBytes([1, 2]);
      await files.checkFile(_item, episode: episode);
      expect(container.read(downloadedFilesProvider)[key]?.path, file.path);
      final changedAfterCompletion = changes;
      await Future.wait(
        List.generate(100, (_) => files.checkFile(_item, episode: episode)),
      );
      expect(changes, changedAfterCompletion);
      await store.remove(record.logicalId);
      await files.checkFile(_item, episode: episode);
      expect(container.read(downloadedFilesProvider)[key], isNull);
      expect(changes, changedAfterCompletion + 1);
      await store.put(record);
      await file.delete();
      await files.checkFile(_item, episode: episode);
      expect(container.read(downloadedFilesProvider)[key], isNull);
    },
  );
}

LogicalDownloadRecordV2 _record(String path, {int number = 1}) =>
    LogicalDownloadRecordV2(
      schemaVersion: kLogicalDownloadSchemaVersionV2,
      logicalId: DownloadLogicalId('one-$number'),
      mediaId: 'show://one',
      unitKey: 'episode://$number',
      variantKey: 'sub',
      generation: 1,
      taskId: 'task-one',
      intent: DownloadUserIntent.active,
      destinationPath: path,
      sourceDescriptor: const {},
      updatedAtMillis: 1,
      completedAtMillis: 1,
      expectedBytes: 2,
    );

class _CountingStore implements LogicalDownloadStoreV2 {
  _CountingStore({this.firstScanGate});
  final Completer<void>? firstScanGate;
  final firstScanStarted = Completer<void>();
  final delegate = InMemoryLogicalDownloadStoreV2();
  int scans = 0;
  @override
  Future<List<LogicalDownloadRecordV2>> all() async {
    final scan = ++scans;
    final records = await delegate.all();
    if (scan == 1) {
      firstScanStarted.complete();
      await firstScanGate?.future;
    }
    return records;
  }

  @override
  Future<LogicalDownloadRecordV2?> get(DownloadLogicalId id) =>
      delegate.get(id);
  @override
  Future<void> put(LogicalDownloadRecordV2 record) => delegate.put(record);
  @override
  Future<void> remove(DownloadLogicalId id) => delegate.remove(id);
  @override
  Future<LogicalDownloadRecordV2?> mutate(
    DownloadLogicalId id,
    LogicalDownloadRecordV2? Function(LogicalDownloadRecordV2?) change,
  ) => delegate.mutate(id, change);
}
