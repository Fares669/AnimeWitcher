import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/services/download_concurrency.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'gateway subscribes before package replays background updates',
    () async {
      final downloader = _StartupDownloader();
      addTearDown(downloader.database.destroy);
      final gateway = PackageBackgroundDownloaderGateway(
        downloader: downloader,
        notificationPreferences: () => DownloadNotificationPrefs.disabled,
      );

      await gateway.initialize();

      expect(downloader.listenerPresentAtReplay, isTrue);
      await downloader.updatesController.close();
    },
  );

  test(
    'startup preserves old completion records until V2 reconciles them',
    () async {
      final downloader = _StartupDownloader();
      addTearDown(downloader.database.destroy);
      final completed = TaskRecord(
        DownloadTask(
          taskId: 'old-background-completion',
          url: 'https://example.invalid/video',
          filename: 'video.mp4',
          creationTime: DateTime.now().subtract(const Duration(days: 11)),
        ),
        TaskStatus.complete,
        1,
        100,
      );
      await downloader.database.updateRecord(completed);
      final gateway = PackageBackgroundDownloaderGateway(
        downloader: downloader,
        notificationPreferences: () => DownloadNotificationPrefs.disabled,
      );

      await gateway.initialize();
      await Future<void>.delayed(Duration.zero);

      expect(
        await downloader.database.recordForId(completed.taskId),
        isNotNull,
      );
      await downloader.updatesController.close();
    },
  );

  test(
    'gateway parks assembly on the destination volume without deleting ranges',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'aw_gateway_storage_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final previousPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _PrivateSupportPaths(
        '${directory.path}/support',
      );
      addTearDown(() {
        PathProviderPlatform.instance = previousPaths;
      });
      final downloader = _StartupDownloader();
      addTearDown(downloader.database.destroy);
      final parent = ParallelDownloadTask(
        taskId: 'storage-parent',
        url: 'https://example.invalid/video',
        filename: 'video.mp4',
        directory: directory.path,
        baseDirectory: BaseDirectory.root,
        group: kDownloadV2DurableParallelGroup,
        chunks: 2,
        allowPause: true,
      );
      final parts = Directory('${directory.path}/video.mp4.parts');
      await parts.create();
      final children = <DownloadTask>[
        for (var index = 0; index < 2; index++)
          DownloadTask(
            taskId: '${parent.taskId}.part.$index',
            url: parent.url,
            filename: '$index.part',
            directory: parts.path,
            baseDirectory: BaseDirectory.root,
            group: 'animewitcher_parts',
            headers: <String, String>{
              'Range': 'bytes=${index * 4}-${index * 4 + 3}',
            },
            metaData: jsonEncode(<String, String>{
              'parentTaskId': parent.taskId,
            }),
          ),
      ];
      for (final child in children) {
        await File(await child.filePath()).writeAsBytes(<int>[1, 2, 3, 4]);
      }
      await File('${parts.path}/manifest.json').writeAsString(
        jsonEncode(<String, Object>{
          'schemaVersion': 2,
          'parentTaskId': parent.taskId,
          'generation': 1,
          'checkpointSequence': 1,
          'expectedBytes': 8,
          'totalBytes': 8,
          'parts': <Object>[
            for (var index = 0; index < 2; index++)
              <String, Object>{
                'task': children[index].toJson(),
                'from': index * 4,
                'to': index * 4 + 3,
                'progress': 1.0,
                'credibleProgress': 1.0,
                'durableBytes': 4,
                'complete': true,
                'attemptGeneration': 1,
              },
          ],
        }),
      );
      await downloader.database.updateRecord(
        TaskRecord(parent, TaskStatus.paused, 1, 8),
      );
      const channel = MethodChannel(
        'com.animewitcher.app/download_continued_processing',
      );
      final storageProbes = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method != 'availableDiskBytes') return null;
            storageProbes.add(call);
            return 0;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      final gateway = PackageBackgroundDownloaderGateway(
        downloader: downloader,
        initializePackage: () async {},
        isIOS: () => true,
      );
      final handle = (await gateway.attach(parent.taskId))!;
      addTearDown(() async {
        await handle.cancel();
        await downloader.updatesController.close();
      });

      // Resume acknowledges admission before asynchronous settled-range
      // packing checks storage. Observe the new pause, not the restored one.
      expect(handle.current.status, DownloadTransportStatus.paused);
      final updates = StreamIterator(
        handle.snapshots.map((update) => update.status),
      );
      addTearDown(updates.cancel);
      final enqueued = updates.moveNext();
      expect(await handle.resume(), isTrue);
      expect(await enqueued, isTrue);
      expect(updates.current, DownloadTransportStatus.queued);
      expect(
        await updates.moveNext().timeout(const Duration(seconds: 5)),
        isTrue,
      );
      expect(updates.current, DownloadTransportStatus.paused);

      // Both the fast pack and the legacy fallback check their real write
      // destinations. The zero-space fallback must not mutate the payload.
      expect(storageProbes.map((probe) => probe.arguments), [
        <String, Object>{'path': parts.path},
        <String, Object>{'path': directory.path},
      ]);
      expect(handle.current.status, DownloadTransportStatus.paused);
      expect(handle.current.transferredBytes, 8);
      expect(await File('${directory.path}/video.mp4').exists(), isFalse);
      expect(
        await File('${directory.path}/video.mp4.assembling').exists(),
        isFalse,
      );
      for (final child in children) {
        expect(await File(await child.filePath()).readAsBytes(), <int>[
          1,
          2,
          3,
          4,
        ]);
      }
    },
  );

  test(
    'cold gateway restores only absent rows and independently checks packed bytes',
    () async {
      final fixture = await _ColdPackedStartup.create();
      addTearDown(fixture.dispose);
      final existing = await fixture.writeCheckpoint('existing', corrupt: true);
      final terminal = await fixture.writeCheckpoint('terminal', corrupt: true);
      final good = await fixture.writeCheckpoint('good');
      final corrupt = await fixture.writeCheckpoint('corrupt', corrupt: true);
      final foreign = await fixture.writeCheckpoint(
        'foreign',
        group: kDownloadV2PackageGroup,
      );
      await fixture.downloader.database.updateRecord(
        TaskRecord(existing, TaskStatus.paused, 0.25, 16),
      );
      final completedRecord = TaskRecord(terminal, TaskStatus.complete, 1, 16);
      await fixture.downloader.database.updateRecord(completedRecord);
      final gateway = fixture.gateway;
      fixture.storage.writes.clear();
      await gateway.initialize();
      expect(
        fixture.storage.writes.map((row) => row.taskId),
        unorderedEquals([good.taskId, corrupt.taskId]),
      );
      expect(fixture.storage.records[existing.taskId]?.progress, 0.25);
      expect(fixture.storage.records[terminal.taskId], same(completedRecord));
      expect(fixture.storage.records[good.taskId]?.progress, 0.5);
      expect(fixture.storage.records[corrupt.taskId]?.progress, 0);
      expect(fixture.storage.records[foreign.taskId], isNull);

      // Rehydration still gets a fresh inventory, but not a new projection for
      // any extant row. A late manifest appeared since initialize().
      final lateTask = await fixture.writeCheckpoint('late');
      fixture.storage.writes.clear();
      final handles = {
        for (final handle in await gateway.rehydrate()) handle.taskId: handle,
      };
      expect(fixture.storage.writes.map((row) => row.taskId), [lateTask.taskId]);
      expect(fixture.storage.records[lateTask.taskId]?.progress, 0.5);
      expect(handles[good.taskId]?.current.transferredBytes, 8);
      expect(handles[good.taskId]?.current.status, DownloadTransportStatus.paused);
      expect(handles[existing.taskId]?.current.status, DownloadTransportStatus.missing);
      expect(handles[corrupt.taskId]?.current.status, DownloadTransportStatus.missing);
      expect(handles[terminal.taskId]?.current.status, DownloadTransportStatus.complete);
      expect(handles.containsKey(foreign.taskId), isFalse);
    },
  );

  test('a row reported after the first missing check wins during synthesis', () async {
    final fixture = await _ColdPackedStartup.create();
    addTearDown(fixture.dispose);
    final task = await fixture.writeCheckpoint('arriving');
    final concurrent = TaskRecord(task, TaskStatus.paused, 0.25, 16);
    fixture.storage.afterRead = (id, value) async {
      if (id != task.taskId || value != null) return;
      fixture.storage.afterRead = null;
      await fixture.downloader.database.updateRecord(concurrent);
    };
    await fixture.gateway.initialize();
    expect(fixture.storage.records[task.taskId], same(concurrent));
    expect(fixture.storage.writes, [same(concurrent)]);
    expect(fixture.storage.lookups[task.taskId], greaterThanOrEqualTo(2));
  });

  test('later exact attach proves fresh bytes after an existing row is removed', () async {
    final fixture = await _ColdPackedStartup.create();
    addTearDown(fixture.dispose);
    final task = await fixture.writeCheckpoint('previously-known');
    await fixture.downloader.database.updateRecord(
      TaskRecord(task, TaskStatus.paused, 0.5, 16),
    );
    await fixture.gateway.initialize();
    await fixture.downloader.database.deleteRecordWithId(task.taskId);
    final manifest = await privateParallelManifestFileV2(task);
    final json = jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
    final store = File('${await task.filePath()}.parts/.settled-${json['settledStoreId']}.stage');
    await store.writeAsBytes(List<int>.filled(8, 255), flush: true);

    // Independent gateway with package initialization already done: this path
    // exercises the on-demand exact lookup, not the global startup inventory.
    final exact = PackageBackgroundDownloaderGateway(
      downloader: fixture.downloader,
      initializePackage: () async {},
      isIOS: () => true,
    );
    final handle = await exact.attach(task.taskId);
    expect(handle?.current.status, DownloadTransportStatus.missing);
    expect(fixture.storage.records[task.taskId]?.progress, 0);
  });

  test(
    'storage probe reads free bytes for the actual destination volume',
    () async {
      const channel = MethodChannel(
        'com.animewitcher.app/download_continued_processing',
      );
      MethodCall? received;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            received = call;
            return 4096;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      expect(await availableDownloadStorageBytesV2('/downloads/episode'), 4096);
      expect(received!.method, 'availableDiskBytes');
      expect(received!.arguments, <String, Object>{
        'path': '/downloads/episode',
      });
    },
  );

  test(
    'storage probe allows unsupported native hosts to retain fallback',
    () async {
      expect(await availableDownloadStorageBytesV2('/downloads'), isNull);
    },
  );
}

final class _StartupDownloader implements FileDownloader {
  _StartupDownloader([_StartupStorage? storage])
    : database = Database(storage ?? _StartupStorage()) {
    transfers = _StartupTransfers(this);
  }

  @override
  final Database database;
  @override
  late Transfers transfers;
  final updatesController = StreamController<TaskUpdate>.broadcast();
  bool listenerPresentAtReplay = false;

  @override
  Stream<TaskUpdate> get updates => updatesController.stream;

  @override
  Future<List<(String, String)>> configure({
    dynamic globalConfig,
    dynamic androidConfig,
    dynamic iOSConfig,
    dynamic desktopConfig,
  }) async => <(String, String)>[];

  @override
  Future<void> start({
    bool doTrackTasks = true,
    bool markDownloadedComplete = true,
    bool doRescheduleKilledTasks = true,
    bool autoCleanDatabase = false,
  }) async {
    listenerPresentAtReplay = updatesController.hasListener;
    if (autoCleanDatabase) database.cleanUp();
  }

  @override
  Future<List<Task>> allTasks({
    String group = FileDownloader.defaultGroup,
    bool includeTasksWaitingToRetry = true,
    bool allGroups = false,
  }) async => <Task>[];

  @override
  Future<bool> cancelTasksWithIds(Iterable<String> taskIds) async => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _StartupStorage implements PersistentStorage {
  final records = <String, TaskRecord>{};
  final writes = <TaskRecord>[];
  final lookups = <String, int>{};
  Future<void> Function(String, TaskRecord?)? afterRead;

  @override
  Future<void> storeTaskRecord(TaskRecord record) async {
    records[record.taskId] = record;
    writes.add(record);
  }

  @override
  Future<TaskRecord?> retrieveTaskRecord(String taskId) async {
    final value = records[taskId];
    lookups.update(taskId, (count) => count + 1, ifAbsent: () => 1);
    await afterRead?.call(taskId, value);
    return value;
  }

  @override
  Future<List<TaskRecord>> retrieveAllTaskRecords() async =>
      records.values.toList();

  @override
  Future<void> removeTaskRecord(String? taskId) async {
    if (taskId == null) {
      records.clear();
    } else {
      records.remove(taskId);
    }
  }

  @override
  Future<List<Task>> retrieveAllPausedTasks() async => <Task>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _StartupTransfers implements Transfers {
  _StartupTransfers(this.downloader);
  @override
  final _StartupDownloader downloader;
  @override
  Transfer? forId(String taskId) => null;
  @override
  Future<List<Transfer>> rehydrateFromDatabase({String? group}) async => [];
  @override
  Transfer? remove(String taskId, {bool dispose = true}) => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _PrivateSupportPaths extends PathProviderPlatform {
  _PrivateSupportPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}


final class _ColdPackedStartup {
  _ColdPackedStartup(this.root, this.previousPaths, this.storage, this.downloader)
    : gateway = PackageBackgroundDownloaderGateway(
        downloader: downloader,
        notificationPreferences: () => DownloadNotificationPrefs.disabled,
        isIOS: () => true,
      );

  static Future<_ColdPackedStartup> create() async {
    final root = await Directory.systemTemp.createTemp('startup-packed-gateway-');
    final previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _ColdPackedPaths(root.path);
    final storage = _StartupStorage();
    return _ColdPackedStartup(root, previousPaths, storage, _StartupDownloader(storage));
  }

  final Directory root;
  final PathProviderPlatform previousPaths;
  final _StartupStorage storage;
  final _StartupDownloader downloader;
  final PackageBackgroundDownloaderGateway gateway;

  Future<void> dispose() async {
    await downloader.updatesController.close();
    downloader.database.destroy();
    PathProviderPlatform.instance = previousPaths;
    await root.delete(recursive: true);
  }

  Future<ParallelDownloadTask> writeCheckpoint(
    String id, {
    bool corrupt = false,
    int bytes = 8,
    String group = kDownloadV2DurableParallelGroup,
  }) async {
    final downloads = Directory('${root.path}/Documents/Downloads');
    final parent = ParallelDownloadTask(
      taskId: id,
      url: 'https://example.invalid/video',
      filename: '$id.mp4',
      directory: downloads.path,
      baseDirectory: BaseDirectory.root,
      group: group,
      chunks: 2,
      allowPause: true,
    );
    final parts = Directory('${await parent.filePath()}.parts');
    await parts.create(recursive: true);
    const storeId = 'cafe0000cafe0000cafe0000cafe0000';
    final data = Uint8List(bytes)..[0] = 12;
    final digest = sha256.convert(data).toString();
    if (corrupt) data[0] ^= 0xff;
    await File('${parts.path}/.settled-$storeId.stage')
        .writeAsBytes(data, flush: true);
    final manifest = await privateParallelManifestFileV2(parent);
    await manifest.parent.create(recursive: true);
    await manifest.writeAsString(jsonEncode(<String, Object>{
      'schemaVersion': 8,
      'parentTaskId': id,
      'parentTask': parent.toJson(),
      'generation': 1,
      'checkpointSequence': 1,
      'totalBytes': 2 * bytes,
      'settledStoreId': storeId,
      'parts': [
        for (var index = 0; index < 2; index++)
          <String, Object>{
            'task': DownloadTask(
              taskId: '$id.part.$index',
              url: parent.url,
              filename: '$index.part',
              directory: parts.path,
              baseDirectory: BaseDirectory.root,
              group: 'animewitcher_parts',
              headers: {'Range': 'bytes=${index * bytes}-${(index + 1) * bytes - 1}'},
            ).toJson(),
            'from': index * bytes,
            'to': (index + 1) * bytes - 1,
            'progress': index == 0 ? 1 : 0,
            'complete': index == 0,
            'durableBytes': index == 0 ? bytes : 0,
            if (index == 0) 'settledDigest': digest,
          },
      ],
    }), flush: true);
    return parent;
  }
}

final class _ColdPackedPaths extends PathProviderPlatform {
  _ColdPackedPaths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => '$root/Library/Application Support';
  @override
  Future<String?> getApplicationDocumentsPath() async => '$root/Documents';
}
