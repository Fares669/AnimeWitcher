import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_persistent_storage_v2.dart';
import 'package:animewitcher/core/services/download_parallel.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

// The extensionless, flattened task JSON used by background_downloader 9.6.2.
// Keep this independent of the adapter's serializers to catch layout changes.
const _legacyTaskJson = '''
{
  "url": "https://example.invalid/episode.mp4",
  "headers": {"Accept": "video/mp4"},
  "httpRequestMethod": "GET",
  "post": null,
  "retries": 2,
  "retriesRemaining": 1,
  "creationTime": 1700000000000,
  "taskId": "legacy/task:1",
  "filename": "episode.mp4",
  "directory": "downloads",
  "baseDirectory": 2,
  "group": "anime-downloads",
  "updates": 3,
  "requiresWiFi": false,
  "allowPause": true,
  "priority": 5,
  "metaData": "legacy-metadata",
  "displayName": "Episode 1",
  "options": null,
  "taskType": "DownloadTask"
}
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory support;
  late Directory documents;
  late DownloadPersistenceWorker worker;
  late DownloadPersistentStorageV2 storage;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('download-storage-v2-');
    support = await Directory(p.join(root.path, 'support')).create();
    documents = await Directory(p.join(root.path, 'documents')).create();
    worker = DownloadPersistenceWorker.forDirectory(
      support.path,
      documentsDirectory: documents.path,
    );
    storage = DownloadPersistentStorageV2(worker: worker);
  });

  tearDown(() async {
    await worker.close();
    await root.delete(recursive: true);
  });

  test('durable cleanup IDs stay sorted, exact, and freshly validated', () async {
    const parent = 'exact-durable-parent';
    const other = 'independent-durable-parent';
    final children = [
      for (var i = 23; i >= 0; i--)
        DownloadTask(
          taskId: '$parent.part.$i',
          url: 'https://example.invalid/video',
          group: kPersistentDownloadChunkGroup,
          metaData: jsonEncode({'parentTaskId': ' $parent '}),
        ),
    ];
    for (final child in children) {
      await storage.storeTaskRecord(TaskRecord(child, TaskStatus.complete, 1, 4));
    }
    final row = TaskRecord(children.last, TaskStatus.complete, 1, 4).toJson();
    final folder = p.join(support.path, DownloadPersistentStorageV2.taskRecordsPath);
    // Duplicate IDs persisted under a legacy filename are selected like the
    // old record-based cleanup, not deduplicated or filtered by filename.
    await File(p.join(folder, 'legacy-alias')).writeAsString(jsonEncode(row));

    expect(await storage.hasDurableChildRecord(parent), isTrue);
    expect(await storage.hasDurableChildRecord(other), isFalse);
    expect(await storage.retrieveDurableChildTaskIds(other), isEmpty);
    expect(await storage.retrieveDurableChildTaskIds(parent), [
      for (final child in children) child.taskId,
      children.last.taskId,
    ]..sort());

    // Refresh the ownership in the warmed row, then tear its record shape.
    // The old filename index is not authority for the current record content.
    final legacy = File(p.join(folder, 'legacy-alias'));
    await legacy.writeAsString(jsonEncode({
      ...row,
      'metaData': jsonEncode({'parentTaskId': other}),
    }));
    expect(await storage.retrieveDurableChildTaskIds(parent), [
      for (final child in children) child.taskId,
    ]..sort());
    await legacy.writeAsString(jsonEncode({...row, 'status': 'bad package enum'}));
    await expectLater(
      storage.retrieveDurableChildTaskIds(parent),
      throwsA(isA<TypeError>()),
    );
    await expectLater(storage.hasDurableChildRecord(parent), throwsA(isA<TypeError>()));
  });

  test('discarded task rejects late native resume and paused writes', () async {
    final task = DownloadTask(taskId: 'discarded', url: 'https://example.test/video');
    await storage.storeResumeData(ResumeData(task, 'before'));
    await storage.discardTask(task.taskId);
    await storage.storeResumeData(ResumeData(task, 'late'));
    await storage.storePausedTask(task);
    await storage.storeTaskRecord(TaskRecord(task, TaskStatus.paused, 0, 1));
    expect(await storage.retrieveResumeData(task.taskId), isNull);
    expect(await storage.retrievePausedTask(task.taskId), isNull);
    expect(await storage.retrieveTaskRecord(task.taskId), isNull);
  });

  Future<void> reopen() async {
    await worker.close();
    worker = DownloadPersistenceWorker.forDirectory(
      support.path,
      documentsDirectory: documents.path,
    );
    storage = DownloadPersistentStorageV2(worker: worker);
  }

  DownloadTask task(String id, {String metadata = ''}) => DownloadTask(
    taskId: id,
    url: 'https://example.invalid/episode.mp4',
    filename: 'episode.mp4',
    allowPause: true,
    metaData: metadata,
    creationTime: DateTime.fromMillisecondsSinceEpoch(1700000000000),
  );

  Future<void> writeJson(
    Directory directory,
    String collection,
    String id,
    Map<String, dynamic> json,
  ) async {
    final file = File(p.join(directory.path, collection, id));
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(json), flush: true);
  }

  Future<void> seedLegacy(Directory directory) async {
    final json = jsonDecode(_legacyTaskJson) as Map<String, dynamic>;
    await writeJson(
      directory,
      'backgroundDownloaderPausedTasks',
      'legacy_task_1',
      json,
    );
    await writeJson(
      directory,
      'backgroundDownloaderTaskRecords',
      'legacy_task_1',
      {
        ...json,
        'status': 7,
        'progress': 0.25,
        'expectedFileSize': 4096,
        'exception': null,
      },
    );
    await writeJson(
      directory,
      'backgroundDownloaderResumeData',
      'legacy_task_1',
      {
        'task': json,
        'data': p.join(root.path, 'partial-download'),
        'requiredStartByte': 1024,
        'eTag': 'legacy-etag',
      },
    );
  }

  Future<void> expectLegacyRecords() async {
    final record = await storage.retrieveTaskRecord('legacy/task:1');
    expect(record, isNotNull);
    expect(record!.status, TaskStatus.paused);
    expect(record.progress, 0.25);
    expect(record.expectedFileSize, 4096);
    expect(record.task.toJson(), jsonDecode(_legacyTaskJson));
    final paused = await storage.retrievePausedTask('legacy/task:1');
    expect(paused!.toJson(), jsonDecode(_legacyTaskJson));
    final resume = await storage.retrieveResumeData('legacy/task:1');
    expect(resume!.task.toJson(), jsonDecode(_legacyTaskJson));
    expect(resume.requiredStartByte, 1024);
    expect(resume.eTag, 'legacy-etag');
    expect(await storage.retrieveAllTaskRecords(), [record]);
    expect(await storage.retrieveAllPausedTasks(), [paused]);
    expect(await storage.retrieveAllResumeData(), [resume]);
  }

  test(
    'preserves the package Localstore version and collection names',
    () async {
      expect(storage.currentDatabaseVersion, ('Localstore', 1));
      expect(await storage.storedDatabaseVersion, ('Localstore', 0));
      expect(
        DownloadPersistentStorageV2.taskRecordsPath,
        LocalStorePersistentStorage.taskRecordsPath,
      );
      expect(
        DownloadPersistentStorageV2.pausedTasksPath,
        LocalStorePersistentStorage.pausedTasksPath,
      );
      expect(
        DownloadPersistentStorageV2.resumeDataPath,
        LocalStorePersistentStorage.resumeDataPath,
      );
      await storage.initialize();
      expect(await storage.storedDatabaseVersion, ('Localstore', 1));
      expect(
        jsonDecode(
          await File(
            p.join(support.path, 'backgroundDownloaderDatabase', 'metaData'),
          ).readAsString(),
        ),
        {'version': 1},
      );
    },
  );

  test('batched resume count preserves requested duplicates and legacy names', () async {
    await seedLegacy(support);
    await writeJson(support, 'backgroundDownloaderDatabase', 'metaData', {
      'version': 1,
    });
    final malformed = File(p.join(support.path, DownloadPersistentStorageV2.resumeDataPath, 'malformed'));
    await malformed.writeAsString('{broken');
    expect(await storage.countResumeDataForTasks([]), 0);
    expect(await storage.countResumeDataForTasks(['legacy/task:1', 'missing', 'malformed', 'legacy/task:1']), 2);
    await reopen();
    expect(await storage.countResumeDataForTasks(['legacy/task:1']), 1);
    final invalid = File(p.join(support.path, DownloadPersistentStorageV2.resumeDataPath, 'invalid'));
    await invalid.writeAsString('{}');
    await expectLater(storage.retrieveResumeData('invalid'), throwsA(isA<TypeError>()));
    await expectLater(storage.countResumeDataForTasks(['invalid']), throwsA(isA<TypeError>()));
  });

  test('parallel resume checks every durable child on each retry', () async {
    final parent = ParallelDownloadTask(
      taskId: 'parallel-readiness',
      url: 'https://example.invalid/episode.mp4',
      filename: 'resume.mp4',
      chunks: 16,
      allowPause: true,
    );
    final children = List.generate(16, (index) => task('resume:$index'));
    final parentRow = ResumeData(
      parent,
      jsonEncode([
        for (final child in [...children, children.first])
          {'task': {'taskId': child.taskId}},
        {'task': {'taskId': ''}},
      ]),
    );
    await storage.storeResumeData(parentRow);
    for (final child in children.take(15)) {
      await storage.storeResumeData(ResumeData(child, 'opaque'));
    }

    Future<({int childRequests, int us})> run(bool useBatch) async {
      await storage.removeResumeData(children.last.taskId);
      var retryCount = 0;
      var parentReads = 0;
      var childReads = 0;
      Future<ResumeData?> read(String id) async {
        if (id == parent.taskId) {
          parentReads++;
        } else {
          childReads++;
        }
        return storage.retrieveResumeData(id);
      }

      Future<int> count(Iterable<String> ids) {
        expect(ids, children.map((child) => child.taskId));
        childReads++;
        return storage.countResumeDataForTasks(ids);
      }

      final watch = Stopwatch()..start();
      final ready = await waitForPackageParallelResumeDataV2(
        task: parent,
        retrieveResumeData: read,
        countChildResumeData: useBatch ? count : null,
        maxAttempts: 12,
        delay: (_) async {
          retryCount++;
          if (retryCount == 10) {
            // A previously visible child can disappear. Don't memoize it.
            await storage.removeResumeData(children.first.taskId);
            await storage.storeResumeData(ResumeData(children.last, 'late'));
          } else if (retryCount == 11) {
            await storage.storeResumeData(ResumeData(children.first, 'restored'));
          }
        },
      );
      watch.stop();
      expect(ready, isTrue);
      expect(parentReads, 12);
      expect(retryCount, 11);
      return (childRequests: childReads, us: watch.elapsedMicroseconds);
    }

    await run(false);
    await run(true);
    final original = <int>[];
    final batched = <int>[];
    for (final useBatch in [false, true, true, false, false, true]) {
      final result = await run(useBatch);
      expect(result.childRequests, useBatch ? 12 : 192);
      (useBatch ? batched : original).add(result.us);
    }
    original.sort();
    batched.sort();
    print('0371 12 polls, 16 children, child IPC 192->12; '
        'wall median us ${original[1]} -> ${batched[1]} all $original / $batched');
  });

  test('range pause checkpoint pair retains exact task and attempt ownership', () async {
    final children = List.generate(
      48,
      (i) => task('native:range/$i', metadata: '{"attemptGeneration":${i + 1}}'),
    );
    for (var i = 0; i < children.length; i++) {
      final child = children[i];
      if (i % 5 != 0) {
        await storage.storeResumeData(ResumeData(child, 'opaque resume $i'));
      }
      if (i % 7 != 0) {
        final paused = i % 3 == 0
            ? task(child.taskId, metadata: '{"attemptGeneration":0}')
            : child;
        await storage.storePausedTask(paused);
      }
    }
    Future<bool> individual(DownloadTask child) async {
      final resume = await storage.retrieveResumeData(child.taskId);
      final paused = await storage.retrievePausedTask(child.taskId);
      return resume?.task.taskId == child.taskId &&
          paused?.taskId == child.taskId &&
          resume?.task.metaData == child.metaData &&
          paused?.metaData == child.metaData;
    }

    Future<({List<bool> values, int us})> run(bool usePair) async {
      final elapsed = Stopwatch()..start();
      final values = <bool>[];
      // Native range waits use a bounded, typically 16-child cohort.
      for (var start = 0; start < children.length; start += 16) {
        values.addAll(await Future.wait(
          children.skip(start).take(16).map((child) => usePair
              ? storage.matchesNativePauseCheckpoint(child.taskId, child.metaData)
              : individual(child)),
        ));
      }
      elapsed.stop();
      return (values: values, us: elapsed.elapsedMicroseconds);
    }

    final baseline = await run(false);
    expect((await run(true)).values, baseline.values);
    expect(baseline.values, [
      for (var i = 0; i < children.length; i++)
        i % 5 != 0 && i % 7 != 0 && i % 3 != 0,
    ]);
    final before = <int>[], paired = <int>[];
    for (final usePair in [false, true, true, false, false, true]) {
      final result = await run(usePair);
      expect(result.values, baseline.values);
      (usePair ? paired : before).add(result.us);
    }
    before.sort();
    paired.sort();
    print('0375 48 exact range rows, IPC 96->48, '
        'wall median us ${before[1]} -> ${paired[1]}, $before / $paired');

    final invalid = File(p.join(support.path,
        DownloadPersistentStorageV2.resumeDataPath, 'invalid_resume'));
    await invalid.writeAsString('{}');
    await expectLater(
      storage.matchesNativePauseCheckpoint('invalid/resume', ''),
      throwsA(isA<TypeError>()),
    );
  });

  test('diagnostic presence stays bool while preserving checkpoint decode errors', () async {
    final ids = [for (var index=0; index<24; index++) 'diagnostic-$index'];
    // Synthetic opaque stand-in; never an account or actual resume token.
    final payload = List<String>.filled(8192, 'ZXQ8Qw==').join();
    for (var index=0; index<ids.length; index++) {
      final child = task(ids[index], metadata: '{"attemptGeneration":1}');
      if (index % 4 != 0) await storage.storeResumeData(ResumeData(child, payload));
      if (index % 3 != 0) await storage.storePausedTask(child);
    }
    Future<List<(bool, bool)>> readAll(bool old) async => [
      for (final id in ids)
        old ? (
          await storage.retrieveResumeData(id) != null,
          await storage.retrievePausedTask(id) != null,
        ) : (
          await storage.hasResumeData(id),
          await storage.hasPausedTask(id),
        ),
    ];
    expect(await readAll(false), await readAll(true));
    expect(await readAll(false), [
      for (var i=0; i<ids.length; i++) (i % 4 != 0, i % 3 != 0),
    ]);
    final bad=File(p.join(support.path,
        DownloadPersistentStorageV2.resumeDataPath, 'invalid_diagnostic'));
    await bad.writeAsString('{}');
    await expectLater(storage.retrieveResumeData('invalid/diagnostic'), throwsA(isA<TypeError>()));
    await expectLater(storage.hasResumeData('invalid/diagnostic'), throwsA(isA<TypeError>()));

    if (const bool.fromEnvironment('AW_LANE_BENCH')) {
      final before=<int>[],after=<int>[];
      for (var i=-4; i<16; i++) {
        final old = i % 4 == 0 || i % 4 == 3;
        final timer=Stopwatch()..start();
        await readAll(old);
        if (i>=0) (old ? before : after).add(timer.elapsedMicroseconds);
      }
      before.sort(); after.sort();
      // Ignore the outer message envelope: only the checkpoint reply payload
      // changes, and deadlines/order remain two sequential calls per range.
      // ignore: avoid_print
      print('0409 actual worker 24 checkpoint pairs: 34 typed record payloads (1179648 opaque chars) -> 0; 48 unchanged calls; median µs ${before[before.length~/2]} -> ${after[after.length~/2]}; $before / $after');
    }
  });

  test('typed worker replies remain independent of other durable reads', () async {
    final original = DownloadTask(
      taskId: 'independent',
      url: 'https://example.invalid/fixture',
      headers: {'Accept': 'video/mp4'},
    );
    await storage.storeTaskRecord(TaskRecord(original, TaskStatus.complete, 1, 120));
    final first = (await storage.retrieveAllTaskRecords()).single;
    first.task.headers['Accept'] = 'application/json';
    final second = (await storage.retrieveTaskRecord(original.taskId))!;
    expect(second.task.headers, {'Accept': 'video/mp4'});
    expect(second.status, TaskStatus.complete);
  });

  test('manga IPC keeps only scoped candidates, including legacy duplicate IDs', () async {
    const parent = 'aw_v2_manga_0123456789abcdef0123456789abcdef_g1';
    await storage.initialize();
    final folder = Directory(p.join(
      support.path,
      DownloadPersistentStorageV2.taskRecordsPath,
    ))..createSync();
    void write(String name, String id, {String group = 'other', bool running = false}) {
      final child = DownloadTask(
        taskId: id,
        url: 'https://fixture.invalid/page',
        group: group,
        creationTime: DateTime.utc(2025),
      );
      File(p.join(folder.path, name)).writeAsStringSync(jsonEncode(
        TaskRecord(child, running ? TaskStatus.running : TaskStatus.complete, 1, 200).toJson(),
      ));
    }

    for (var index = 0; index < 1175; index++) {
      write('unrelated-$index', 'unrelated-$index');
    }
    for (var index = 1; index <= 24; index++) {
      final digits = index.toString().padLeft(4, '0');
      write('page-$digits', '${parent}_p$digits', group: 'manga');
    }
    write('Old-Alias', '${parent}_p0010', running: true);
    File(p.join(folder.path, '.aw-persistence-unpublished.tmp')).writeAsStringSync('{}');
    File(p.join(folder.path, 'torn')).writeAsStringSync('{');
    if (!Platform.isWindows) {
      Link(p.join(folder.path, 'symlink')).createSync(p.join(folder.path, 'Old-Alias'));
    }
    final all = await storage.retrieveAllTaskRecords();
    final scoped = await storage.retrieveMangaChildCandidates(parent);
    expect(all.length, 1200);
    expect(scoped.length, 25);
    expect(scoped.map((record) => record.toJson()),
        all.where((record) => record.taskId.startsWith('${parent}_p')).map((record) => record.toJson()));
    expect(scoped.where((record) => record.taskId == '${parent}_p0010').map((record) => record.status),
        unorderedEquals([TaskStatus.complete, TaskStatus.running]));
    File(p.join(folder.path, 'unrelated-invalid-task')).writeAsStringSync('{}');
    await expectLater(storage.retrieveAllTaskRecords(), throwsArgumentError);
    await expectLater(
      storage.retrieveMangaChildCandidates(parent),
      throwsArgumentError,
    );
    expect(await storage.retrieveTaskRecord('unrelated-1'), isNotNull);
  });

  test('bounded settled-child cleanup attempts later batches after a failure', () async {
    await storage.initialize();
    final ids = List.generate(70, (index) => 'settled/child:$index');
    final rows = [
      for (final collection in [
        DownloadPersistentStorageV2.resumeDataPath,
        DownloadPersistentStorageV2.pausedTasksPath,
      ])
        Directory(p.join(support.path, collection))..createSync(),
    ];
    for (final folder in rows) {
      for (var index = 0; index < ids.length; index++) {
        File(p.join(folder.path, 'settled_child_$index')).writeAsStringSync('{}');
      }
      File(p.join(folder.path, 'unrelated')).writeAsStringSync('unchanged');
    }
    final first = File(p.join(rows.first.path, 'settled_child_0'));
    if (!Platform.isWindows) {
      first.deleteSync();
      final external = File(p.join(root.path, 'do-not-follow'))..writeAsStringSync('safe');
      final link = Link(first.path)..createSync(external.path);
      await expectLater(
        storage.removeSettledChildCheckpoints([...ids, ids.last]),
        throwsA(isA<FileSystemException>()),
      );
      expect(await external.readAsString(), 'safe');
      expect(await link.exists(), isTrue);
      await link.delete();
    } else {
      await storage.removeSettledChildCheckpoints([...ids, ids.last]);
    }
    for (final folder in rows) {
      expect(folder.listSync().map((entry) => p.basename(entry.path)), ['unrelated']);
    }
  });

  test('reads existing extensionless v1 JSON and survives reopening', () async {
    await seedLegacy(support);
    await writeJson(support, 'backgroundDownloaderDatabase', 'metaData', {
      'version': 1,
    });
    await expectLegacyRecords();
    await reopen();
    await expectLegacyRecords();
  });

  test('migrates existing v0 documents into the same support layout', () async {
    await seedLegacy(documents);
    await expectLegacyRecords();
    expect(await storage.storedDatabaseVersion, ('Localstore', 1));
    for (final path in [
      DownloadPersistentStorageV2.taskRecordsPath,
      DownloadPersistentStorageV2.pausedTasksPath,
      DownloadPersistentStorageV2.resumeDataPath,
    ]) {
      expect(await Directory(p.join(documents.path, path)).exists(), isFalse);
      expect(
        await File(p.join(support.path, path, 'legacy_task_1')).exists(),
        isTrue,
      );
    }
    await reopen();
    await expectLegacyRecords();
  });

  test('ignores empty and malformed legacy rows beside valid JSON', () async {
    await seedLegacy(support);
    await writeJson(support, 'backgroundDownloaderDatabase', 'metaData', {
      'version': 1,
    });
    for (final collection in [
      DownloadPersistentStorageV2.taskRecordsPath,
      DownloadPersistentStorageV2.pausedTasksPath,
      DownloadPersistentStorageV2.resumeDataPath,
    ]) {
      await File(p.join(support.path, collection, 'empty')).writeAsString('');
      await File(p.join(support.path, collection, 'invalid'))
          .writeAsString('{');
      await File(p.join(support.path, collection, 'not-a-map'))
          .writeAsString('[]');
    }
    for (final id in ['empty', 'invalid', 'not-a-map']) {
      expect(await storage.retrieveTaskRecord(id), isNull);
      expect(await storage.retrievePausedTask(id), isNull);
      expect(await storage.retrieveResumeData(id), isNull);
    }
    await expectLegacyRecords();
    await reopen();
    await expectLegacyRecords();
  });

  test('empty legacy metadata still triggers v0 migration', () async {
    await seedLegacy(documents);
    final metadata = File(
      p.join(support.path, 'backgroundDownloaderDatabase', 'metaData'),
    );
    await metadata.parent.create(recursive: true);
    await metadata.writeAsString('');
    await expectLegacyRecords();
    expect(await storage.storedDatabaseVersion, ('Localstore', 1));
    expect(jsonDecode(await metadata.readAsString()), {'version': 1});
  });

  test(
    'rejects a symlink migration root without touching its target',
    () async {
      final external = await Directory(p.join(root.path, 'external')).create();
      final sentinel = File(p.join(external.path, 'keep'));
      await sentinel.writeAsString('preserve-external-data');
      final source = Link(
        p.join(documents.path, DownloadPersistentStorageV2.taskRecordsPath),
      );
      await source.create(external.path);
      await expectLater(storage.initialize(), throwsA(anything));
      expect(await source.exists(), isTrue);
      expect(await sentinel.readAsString(), 'preserve-external-data');
      expect(await storage.storedDatabaseVersion, ('Localstore', 0));
    },
  );

  test(
    'writes package JSON and sanitizes exactly the legacy filename characters',
    () async {
      const id = r'task\/:*?"<>|end';
      const safeId = 'task_________end';
      final download = task(id);
      final record = TaskRecord(download, TaskStatus.paused, 0.5, 1024);
      final resume = ResumeData(
        download,
        p.join(root.path, 'part'),
        512,
        'etag',
      );
      await Future.wait([
        storage.storeTaskRecord(record),
        storage.storePausedTask(download),
        storage.storeResumeData(resume),
      ]);
      for (final entry in {
        DownloadPersistentStorageV2.taskRecordsPath: record.toJson(),
        DownloadPersistentStorageV2.pausedTasksPath: download.toJson(),
        DownloadPersistentStorageV2.resumeDataPath: resume.toJson(),
      }.entries) {
        final file = File(p.join(support.path, entry.key, safeId));
        expect(jsonDecode(await file.readAsString()), entry.value);
      }
      await reopen();
      expect(await storage.retrieveTaskRecord(id), record);
      expect(await storage.retrievePausedTask(id), download);
      expect(await storage.retrieveResumeData(id), resume);
      await Future.wait([
        storage.removeTaskRecord(id),
        storage.removePausedTask(id),
        storage.removeResumeData(id),
      ]);
      await reopen();
      expect(await storage.retrieveTaskRecord(id), isNull);
      expect(await storage.retrievePausedTask(id), isNull);
      expect(await storage.retrieveResumeData(id), isNull);
      expect(await storage.retrieveAllTaskRecords(), isEmpty);
      expect(await storage.retrieveAllPausedTasks(), isEmpty);
      expect(await storage.retrieveAllResumeData(), isEmpty);
      for (final path in [
        DownloadPersistentStorageV2.taskRecordsPath,
        DownloadPersistentStorageV2.pausedTasksPath,
        DownloadPersistentStorageV2.resumeDataPath,
      ]) {
        expect(
          await File(p.join(support.path, path, safeId)).exists(),
          isFalse,
        );
      }
    },
  );

  test('shorter overwrites leave valid JSON after reopening', () async {
    final longRecord = TaskRecord(
      task('overwrite', metadata: 'x' * 8192),
      TaskStatus.running,
      0.5,
      4096,
    );
    final shortRecord = TaskRecord(
      task('overwrite'),
      TaskStatus.complete,
      1,
      4096,
    );
    await storage.storeTaskRecord(longRecord);
    await storage.storeTaskRecord(shortRecord);
    await reopen();
    expect(
      (await storage.retrieveTaskRecord('overwrite'))!.toJson(),
      shortRecord.toJson(),
    );
  });

  test('cold-start stores and deletes complete in submission order', () async {
    final operations = <Future<void>>[
      storage.initialize(),
      storage.initialize(),
    ];
    for (var index = 0; index < 32; index++) {
      final download = task('race-$index');
      operations.add(
        storage.storeTaskRecord(
          TaskRecord(download, TaskStatus.running, 0.5, 1024),
        ),
      );
      operations.add(storage.storePausedTask(download));
      operations.add(storage.storeResumeData(ResumeData(download, 'partial')));
      operations.add(storage.removeTaskRecord(download.taskId));
      operations.add(storage.removePausedTask(download.taskId));
      operations.add(storage.removeResumeData(download.taskId));
    }
    await Future.wait(operations);
    await reopen();
    expect(await storage.retrieveAllTaskRecords(), isEmpty);
    expect(await storage.retrieveAllPausedTasks(), isEmpty);
    expect(await storage.retrieveAllResumeData(), isEmpty);
  });

  test('collection deletion is ordered with later writes', () async {
    final oldTask = task('old');
    final newTask = task('new');
    await storage.storePausedTask(oldTask);
    await Future.wait([
      storage.storeTaskRecord(
        TaskRecord(oldTask, TaskStatus.paused, 0.5, 1024),
      ),
      storage.removeTaskRecord(null),
      storage.storeTaskRecord(
        TaskRecord(newTask, TaskStatus.complete, 1, 1024),
      ),
      storage.removePausedTask(null),
      storage.storePausedTask(newTask),
      storage.storeResumeData(ResumeData(oldTask, 'old-partial')),
      storage.removeResumeData(null),
      storage.storeResumeData(ResumeData(newTask, 'new-partial')),
    ]);
    await reopen();
    expect(
      (await storage.retrieveAllTaskRecords()).map((record) => record.taskId),
      ['new'],
    );
    expect(
      (await storage.retrieveAllPausedTasks()).map((task) => task.taskId),
      ['new'],
    );
    expect(
      (await storage.retrieveAllResumeData()).map((resume) => resume.taskId),
      ['new'],
    );
  });

  test(
    'write errors reach callers without poisoning later operations',
    () async {
      await storage.initialize();
      final blocked = File(
        p.join(support.path, DownloadPersistentStorageV2.taskRecordsPath),
      );
      if (await Directory(blocked.path).exists()) {
        await Directory(blocked.path).delete(recursive: true);
      }
      await blocked.writeAsString('blocked');
      final record = TaskRecord(task('recover'), TaskStatus.complete, 1, 1024);
      await expectLater(storage.storeTaskRecord(record), throwsA(anything));
      await blocked.delete();
      await storage.storeTaskRecord(record);
      await reopen();
      expect(await storage.retrieveTaskRecord(record.taskId), record);
    },
  );

  test('initialization retries after an IO failure is repaired', () async {
    final blocked = File(p.join(support.path, 'backgroundDownloaderDatabase'));
    await blocked.writeAsString('blocked');
    await expectLater(storage.initialize(), throwsA(anything));
    await blocked.delete();
    await storage.initialize();
    expect(await storage.storedDatabaseVersion, ('Localstore', 1));
    final record = TaskRecord(task('after-retry'), TaskStatus.complete, 1, 512);
    await storage.storeTaskRecord(record);
    expect(await storage.retrieveTaskRecord(record.taskId), record);
  });
}
