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
