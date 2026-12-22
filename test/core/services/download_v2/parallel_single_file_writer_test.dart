import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/utils/parallel_single_file_writer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  late File staging;
  ParallelSingleFileWriter? current;

  Future<ParallelSingleFileWriter> open(
    int totalBytes, {
    bool resume = false,
    Iterable<ParallelSingleFileExtent> committedRanges =
        const <ParallelSingleFileExtent>[],
  }) async {
    final writer = await ParallelSingleFileWriter.open(
      file: staging,
      totalBytes: totalBytes,
      resume: resume,
      committedRanges: committedRanges,
    );
    current = writer;
    return writer;
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('parallel-one-file-');
    staging = File.fromUri(directory.uri.resolve('video.part'));
    current = null;
  });

  tearDown(() async {
    await current?.close();
    await directory.delete(recursive: true);
  });

  Future<void> noop() async {}

  test('independent streams can finish out of order in one file', () async {
    final writer = await open(12);
    final firstBlockWritten = Completer<void>();
    final allowHeadToFinish = Completer<void>();
    final checkpoints = <int>[];

    Stream<List<int>> head() async* {
      yield <int>[1, 2, 3];
      firstBlockWritten.complete();
      await allowHeadToFinish.future;
      yield <int>[4, 5, 6];
    }

    final first = writer.writeRange(
      offset: 0,
      length: 6,
      source: head(),
      commit: () async => checkpoints.add(0),
    );
    try {
      await firstBlockWritten.future;
      // Concurrent writers may own distinct positions, never the active span.
      await expectLater(
        writer.writeRange(
          offset: 4,
          length: 3,
          source: Stream<List<int>>.value(<int>[5, 6, 7]),
          commit: noop,
        ),
        throwsStateError,
      );
      await writer.writeRange(
        offset: 6,
        length: 6,
        source: Stream<List<int>>.fromIterable(<List<int>>[
          <int>[7, 8],
          <int>[9, 10, 11, 12],
        ]),
        commit: () async {
          expect((await staging.readAsBytes()).sublist(6), <int>[
            7,
            8,
            9,
            10,
            11,
            12,
          ]);
          checkpoints.add(6);
        },
      );
      expect(await staging.length(), 12);
      expect(writer.committedBytes, 6);
      expect(writer.isComplete, isFalse);
      await expectLater(writer.finish(), throwsStateError);
    } finally {
      allowHeadToFinish.complete();
      await first;
    }

    expect(checkpoints, <int>[6, 0]);
    final file = await writer.finish();
    expect(await FileSystemEntity.identical(staging.path, file.path), isTrue);
    expect(await file.readAsBytes(), List<int>.generate(12, (i) => i + 1));
  });

  test(
    'only manifest extents survive reopen, not bytes in a sparse file',
    () async {
      final first = await open(6);
      await first.writeRange(
        offset: 4,
        length: 2,
        source: Stream<List<int>>.value(<int>[70, 80]),
        commit: noop,
      );
      // No checkpoint from this stream: even its first bytes must be replayed.
      await expectLater(
        first.writeRange(
          offset: 0,
          length: 4,
          source: Stream<List<int>>.value(<int>[1, 2]),
          commit: noop,
        ),
        throwsFormatException,
      );
      await first.close();

      final resumed = await open(
        6,
        resume: true,
        committedRanges: <ParallelSingleFileExtent>[(offset: 4, length: 2)],
      );
      expect(resumed.isComplete, isFalse);
      expect(resumed.committedBytes, 2);
      await expectLater(resumed.finish(), throwsStateError);
      await expectLater(
        resumed.writeRange(
          offset: 5,
          length: 1,
          source: Stream<List<int>>.value(<int>[1]),
          commit: noop,
        ),
        throwsStateError,
      );
      await resumed.writeRange(
        offset: 0,
        length: 4,
        source: Stream<List<int>>.value(<int>[30, 40, 50, 60]),
        commit: noop,
      );
      final publishedStaging = await resumed.finish();
      expect(await publishedStaging.readAsBytes(), <int>[
        30,
        40,
        50,
        60,
        70,
        80,
      ]);
    },
  );

  test('oversized streams cannot overwrite another committed extent', () async {
    final writer = await open(6);
    await writer.writeRange(
      offset: 3,
      length: 3,
      source: Stream<List<int>>.value(<int>[14, 15, 16]),
      commit: noop,
    );
    var commits = 0;
    await expectLater(
      writer.writeRange(
        offset: 0,
        length: 3,
        source: Stream<List<int>>.fromIterable(<List<int>>[
          <int>[1],
          <int>[2, 3, 4],
        ]),
        commit: () async {
          commits++;
        },
      ),
      throwsFormatException,
    );
    expect(commits, 0);
    expect((await staging.readAsBytes()).sublist(3), <int>[14, 15, 16]);
    await writer.writeRange(
      offset: 0,
      length: 3,
      source: Stream<List<int>>.value(<int>[11, 12, 13]),
      commit: noop,
    );
    expect(await (await writer.finish()).readAsBytes(), <int>[
      11,
      12,
      13,
      14,
      15,
      16,
    ]);
  });

  test(
    'imports a settled package part in bounded blocks at its offset',
    () async {
      final data = Uint8List.fromList(
        List<int>.generate(600000, (i) => (i * 17 + (i ~/ 733)) % 256),
      );
      final part = File.fromUri(directory.uri.resolve('native-child.part'));
      await part.writeAsBytes(data, flush: true);
      final writer = await open(data.length + 2);

      await writer.copySettledPart(
        part: part,
        offset: 2,
        length: data.length,
        commit: () async {
          expect(await part.exists(), isTrue);
          expect((await staging.readAsBytes()).sublist(2), orderedEquals(data));
        },
      );
      expect(writer.committedBytes, data.length);
      expect(
        await part.exists(),
        isTrue,
        reason: 'Caller owns source cleanup.',
      );
      await writer.writeRange(
        offset: 0,
        length: 2,
        source: Stream<List<int>>.value(<int>[1, 2]),
        commit: noop,
      );
      final file = await writer.finish();
      final bytes = await file.readAsBytes();
      expect(bytes.take(2), <int>[1, 2]);
      expect(bytes.skip(2), orderedEquals(data));
    },
  );

  test('rejects short native parts and the output itself as input', () async {
    final writer = await open(4);
    final part = File.fromUri(directory.uri.resolve('short-child.part'));
    await part.writeAsBytes(<int>[11, 12]);
    var commits = 0;
    await expectLater(
      writer.copySettledPart(
        part: part,
        offset: 0,
        length: 4,
        commit: () async {
          commits++;
        },
      ),
      throwsFormatException,
    );
    await expectLater(
      writer.copySettledPart(
        part: staging,
        offset: 0,
        length: 4,
        commit: () async {
          commits++;
        },
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(commits, 0);
    expect(await staging.length(), 0);
  });

  test('revoked work never credits its partial bytes', () async {
    final writer = await open(4);
    var ownsRange = true;
    var commits = 0;

    Stream<List<int>> source() async* {
      yield <int>[1, 2];
      ownsRange = false;
      yield <int>[3, 4];
    }

    await expectLater(
      writer.writeRange(
        offset: 0,
        length: 4,
        source: source(),
        canWrite: () => ownsRange,
        commit: () async {
          commits++;
        },
      ),
      throwsStateError,
    );
    expect(writer.committedBytes, 0);
    expect(commits, 0);
    expect(await staging.readAsBytes(), <int>[1, 2]);
  });

  test('close immediately fences and cancels an idle producer', () async {
    final writer = await open(4);
    final subscribed = Completer<void>();
    final cancelled = Completer<void>();
    final source = StreamController<List<int>>(
      onListen: () => subscribed.complete(),
      onCancel: () => cancelled.complete(),
    );
    final settled = expectLater(
      writer.writeRange(
        offset: 0,
        length: 4,
        source: source.stream,
        commit: () async => fail('A closed writer cannot commit'),
      ),
      throwsStateError,
    );
    await subscribed.future;
    await writer.close();
    await cancelled.future;
    await settled;
    await source.close();
    expect(await staging.length(), 0);
  });

  test('an ambiguous checkpoint failure requires reopening', () async {
    final writer = await open(4);
    await expectLater(
      writer.writeRange(
        offset: 0,
        length: 2,
        source: Stream<List<int>>.value(<int>[1, 2]),
        commit: () async =>
            throw const FileSystemException('Checkpoint success is unknown'),
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(writer.committedBytes, 0);
    await expectLater(
      writer.writeRange(
        offset: 2,
        length: 2,
        source: Stream<List<int>>.value(<int>[3, 4]),
        commit: noop,
      ),
      throwsStateError,
    );
    await writer.close();
    final recovered = await open(4, resume: true);
    await recovered.writeRange(
      offset: 0,
      length: 4,
      source: Stream<List<int>>.value(<int>[5, 6, 7, 8]),
      commit: noop,
    );
    expect(await (await recovered.finish()).readAsBytes(), <int>[5, 6, 7, 8]);
  });

  test(
    'fences double-open and rejects unsafe restore or fresh truncation',
    () async {
      await expectLater(
        open(4, resume: true),
        throwsA(isA<FileSystemException>()),
      );
      final writer = await open(4);
      await expectLater(open(4, resume: true), throwsStateError);
      await writer.close();

      await staging.writeAsBytes(<int>[99]);
      await expectLater(open(4), throwsA(isA<FileSystemException>()));
      await expectLater(
        open(
          4,
          resume: true,
          committedRanges: <ParallelSingleFileExtent>[(offset: 1, length: 1)],
        ),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        open(
          4,
          resume: true,
          committedRanges: <ParallelSingleFileExtent>[
            (offset: 0, length: 2),
            (offset: 1, length: 2),
          ],
        ),
        throwsArgumentError,
      );
      expect(await staging.readAsBytes(), <int>[99]);
    },
  );
}
