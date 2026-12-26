import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/services/download_parallel.dart';
import 'package:animewitcher/core/services/persistent_parallel_download.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('completed Range accepts whitespace, case and an unknown total', () {
    for (final value in ['BYTES 0-4/20', 'bytes 0 - 4 / 20', 'bytes 0-4/*']) {
      expect(
        downloadPartResponseMatchesRequestedRange(
          from: 0,
          to: 4,
          resourceSize: 20,
          statusCode: 206,
          responseHeaders: {'Content-Range': value},
        ),
        isTrue,
      );
    }
    expect(
      downloadPartResponseMatchesRequestedRange(
        from: 0,
        to: 4,
        resourceSize: 20,
        statusCode: 206,
        responseHeaders: {'Content-Range': 'bytes 0-4/21'},
      ),
      isFalse,
    );
  });

  void testRestore(
    String name,
    int version, {
    Map<String, Object> header = const {},
    bool valid = true,
  }) {
    test(name, () async {
      final directory = await Directory.systemTemp.createTemp(
        'parallel-range-identity-',
      );
      final starts = <DownloadTask>[];
      final records = <String, TaskRecord>{};
      final parent = ParallelDownloadTask(
        taskId: 'episode',
        url: 'https://example.com/video',
        filename: 'video.mp4',
        directory: directory.path,
        baseDirectory: BaseDirectory.root,
        chunks: 2,
        allowPause: true,
      );
      final coordinator = PersistentParallelDownload(
        startPart: (task, progress, size) async {
          starts.add(task);
          return true;
        },
        pausePart: (_) async {},
        cancelParts: (_) async {},
        saveRecord: (record) async {
          records[record.task.taskId] = record;
        },
        recordForId: (id) async => records[id],
        onUpdate: (_) {},
        onPartProgress: (_, _, _) {},
        livePartIds: () async => <String>{},
        recoveryDelay: const Duration(milliseconds: 10),
      );

      try {
        final childDirectory = '${directory.path}/video.mp4.parts';
        DownloadTask child(int index, int from, int to, String range) =>
            DownloadTask(
              taskId: 'episode.part.$index',
              url: parent.url,
              filename: '$index.part',
              directory: childDirectory,
              baseDirectory: BaseDirectory.root,
              headers: <String, String>{
                'Range': range,
                'Accept-Encoding': 'identity',
              },
              updates: Updates.statusAndProgress,
              retries: kDownloadPartRetries,
              allowPause: true,
              group: kPersistentDownloadChunkGroup,
              metaData: jsonEncode(<String, Object>{
                'parentTaskId': parent.taskId,
              }),
            );

        final first = child(0, 0, 499, 'bytes=0-9');
        final second = child(1, 500, 999, 'bytes=500-999');
        final manifest = File('${await parent.filePath()}.parts/manifest.json');
        await manifest.parent.create(recursive: true);
        await manifest.writeAsString(
          jsonEncode(<String, Object?>{
            'schemaVersion': version,
            ...header,
            'parentTaskId': parent.taskId,
            'parentTask': parent.toJson(),
            'generation': 1,
            'checkpointSequence': 1,
            'expectedBytes': 1000,
            'totalBytes': 1000,
            'resourceValidator': null,
            'parts': <Map<String, Object?>>[
              <String, Object?>{
                'task': first.toJson(),
                'from': 0,
                'to': 499,
                'progress': 0.0,
                'credibleProgress': 0.0,
                'durableBytes': 0,
                'complete': false,
                'attemptGeneration': 1,
                'sourceValidationRequired': false,
              },
              <String, Object?>{
                'task': second.toJson(),
                'from': 500,
                'to': 999,
                'progress': 0.0,
                'credibleProgress': 0.0,
                'durableBytes': 0,
                'complete': false,
                'attemptGeneration': 1,
                'sourceValidationRequired': false,
              },
            ],
          }),
          flush: true,
        );

        if (!valid) {
          final original = await manifest.readAsBytes();
          expect(await coordinator.start(parent, 1000), isFalse);
          expect(starts, isEmpty);
          expect(await manifest.readAsBytes(), orderedEquals(original));
          return;
        }
        expect(await coordinator.start(parent, 1000), isTrue);
        expect(starts, hasLength(1));
        expect(starts.single.headers['Range'], 'bytes=0-499');
      } finally {
        await coordinator.dispose();
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
      }
    });
  }

  const name = 'restore canonicalizes child Range header from manifest bounds';
  const storeId = 'cafe0000cafe0000cafe0000cafe0000';
  // Mirror the production writer, not the maximum supported schema. Numbered
  // ranges use v7; v8 may reserve a backing store before the first slot; an
  // active native incremental plan requires its v9 ownership header.
  testRestore(name, 7);
  testRestore('$name (settled v8)', 8, header: {'settledStoreId': storeId});
  testRestore(
    '$name (native v9)',
    9,
    header: {'nativeIncrementalAssembly': true, 'nativeAssemblyId': storeId},
  );
  testRestore(
    'restore rejects a v9 Range manifest without a native owner',
    9,
    valid: false,
  );
}
