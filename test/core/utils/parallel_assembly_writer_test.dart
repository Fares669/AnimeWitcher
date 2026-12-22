import 'dart:io';

import 'package:animewitcher/core/utils/parallel_assembly_writer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'assembly boundaries recheck a settled part against its live size',
    () async {
      final directory = await Directory.systemTemp.createTemp('assembly-stat-');
      addTearDown(() => directory.delete(recursive: true));
      final part = File('${directory.path}/range.part');
      expect(await assemblyPartMatchesLength(part, 3), isFalse);

      await part.writeAsBytes([1, 2, 3]);
      expect(await assemblyPartMatchesLength(part, 3), isTrue);
      await part.writeAsBytes([1, 2]);
      expect(await assemblyPartMatchesLength(part, 3), isFalse);

      await part.delete();
      await Directory(part.path).create();
      expect(await assemblyPartMatchesLength(part, 3), isFalse);
    },
  );

  test('workers are limited to one and an error does not hold the lease', () async {
    final directory = await Directory.systemTemp.createTemp('assembly-lease-');
    final first = File('${directory.path}/first');
    final second = File('${directory.path}/second');
    final input = File('${directory.path}/range');
    try {
      final writer = (await ParallelAssemblyWriter.tryOpen(first.path, 3, 2))!;
      try {
        // A sibling assembly must retain the original path, without opening or
        // truncating its staging file in this worker.
        await second.writeAsBytes([9, 8, 7]);
        expect(await ParallelAssemblyWriter.tryOpen(second.path, 3, 2), isNull);
        expect(await second.readAsBytes(), [9, 8, 7]);

        // The exact filesystem error is propagated, not treated as EOF.
        await expectLater(
          writer.copy(input.path, 3),
          throwsA(isA<FileSystemException>()),
        );
      } finally {
        await writer.close();
      }
      // The failed writer released its fd before cleanup/retry.
      await first.delete();
      await input.writeAsBytes([3, 2, 1]);
      final retry = (await ParallelAssemblyWriter.tryOpen(first.path, 3, 2))!;
      try {
        expect(await retry.copy(input.path, 3), isTrue);
        await retry.flush();
      } finally {
        await retry.close();
      }
      expect(await first.readAsBytes(), [3, 2, 1]);
      expect(await second.readAsBytes(), [9, 8, 7]);
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('combined flush and close frees the lease before publication', () async {
    final root = await Directory.systemTemp.createTemp('assembly-flush-close-');
    addTearDown(() => root.delete(recursive: true));
    final part = File('${root.path}/part')..writeAsBytesSync([5, 6, 7]);
    final output = File('${root.path}/staged');
    final worker = (await ParallelAssemblyWriter.tryOpen(output.path, 3, 2))!;
    expect(await worker.copy(part.path, 3), isTrue);
    await worker.flushAndClose();
    expect(await output.readAsBytes(), [5, 6, 7]);
    final second = (await ParallelAssemblyWriter.tryOpen(
      '${root.path}/next', 3, 2,
    ))!;
    await second.close();
  });

  test(
    'early staging only owns its exclusive leaf and its exact extents',
    () async {
      final root = await Directory.systemTemp.createTemp('assembly-early-');
      addTearDown(() => root.delete(recursive: true));
      final left = File('${root.path}/left')..writeAsBytesSync([1, 2, 3]);
      final right = File('${root.path}/right')..writeAsBytesSync([4, 5, 6, 7]);
      final existing = File('${root.path}/existing')..writeAsBytesSync([99]);
      await expectLater(
        ParallelAssemblyWriter.tryOpen(existing.path, 7, 2, progressive: true),
        throwsA(isA<FileSystemException>()),
      );
      expect(await existing.readAsBytes(), [99]);

      final output = File('${root.path}/stage');
      final writer = (await ParallelAssemblyWriter.tryOpen(
        output.path,
        7,
        2,
        progressive: true,
      ))!;
      try {
        expect(
          await ParallelAssemblyWriter.tryOpen(
            '${root.path}/second',
            7,
            2,
            progressive: true,
          ),
          isNull,
        );
        final normal = (await ParallelAssemblyWriter.tryOpen(
          '${root.path}/ordinary',
          7,
          2,
        ))!;
        await normal.close();
        final rightStamp = (await writer.copyAt(right.path, 3, 4))!;
        expect(await writer.copyAt(left.path, 2, 3), isNull, reason: 'overlap');
        expect(
          await writer.copyAt(left.path, 6, 3),
          isNull,
          reason: 'past end',
        );
        final leftStamp = (await writer.copyAt(left.path, 0, 3))!;
        final stamps = {left.path: leftStamp, right.path: rightStamp};
        expect(await writer.sourcesUnchanged(stamps), isTrue);
        await left.writeAsBytes([9, 2, 3], flush: true);
        left.setLastModifiedSync(DateTime(2012));
        expect(await writer.sourcesUnchanged(stamps), isFalse);
        expect(await output.readAsBytes(), [1, 2, 3, 4, 5, 6, 7]);
        expect(await right.readAsBytes(), [4, 5, 6, 7]);
      } finally {
        await writer.close();
      }
    },
  );

  test('relative offsets and no-follow inputs fail closed', () async {
    final root = await Directory.systemTemp.createTemp(
      'assembly-early-unsafe-',
    );
    addTearDown(() => root.delete(recursive: true));
    final regular = File('${root.path}/regular')..writeAsBytesSync([1, 2, 3]);
    final writer = (await ParallelAssemblyWriter.tryOpen(
      '${root.path}/stage',
      3,
      2,
      progressive: true,
    ))!;
    try {
      expect(await writer.copyAt(regular.path, -1, 3), isNull);
      expect(await writer.copyAt(regular.path, 0, 2), isNull);
      if (!Platform.isWindows) {
        final link = Link('${root.path}/link')..createSync(regular.path);
        expect(await writer.copyAt(link.path, 0, 3), isNull);
      }
    } finally {
      await writer.close();
    }
  });

  test('worker comparison verifies every range byte and rejects links', () async {
    final directory = await Directory.systemTemp.createTemp('assembly-compare-');
    addTearDown(() => directory.delete(recursive: true));
    final left = File('${directory.path}/left')..writeAsBytesSync([5, 6, 7]);
    final right = File('${directory.path}/right');
    final tail = List<int>.generate(64 * 1024 + 9, (index) => index % 251);
    right.writeAsBytesSync(tail);
    final target = File('${directory.path}/existing')
      ..writeAsBytesSync([5, 6, 7, ...tail]);
    final ranges = [(path: left.path, bytes: 3), (path: right.path, bytes: tail.length)];
    final length = 3 + tail.length;
    final comparing = tryAssemblyWorkerMatchesRanges(target.path, ranges, length);
    expect(await tryAssemblyWorkerMatchesRanges(target.path, ranges, length), isNull);
    expect(await comparing, isTrue);
    expect(
      await tryAssemblyWorkerMatchesRanges(target.path, ranges, length - 1),
      isFalse,
    );

    tail[tail.length - 1] = 255;
    right.writeAsBytesSync(tail);
    expect(await tryAssemblyWorkerMatchesRanges(target.path, ranges, length), isFalse);
    right.writeAsBytesSync(tail.take(tail.length - 1).toList());
    expect(await tryAssemblyWorkerMatchesRanges(target.path, ranges, length), isFalse);
    if (!Platform.isWindows) {
      final link = Link('${directory.path}/foreign-link')..createSync(target.path);
      expect(await tryAssemblyWorkerMatchesRanges(link.path, ranges, length), isFalse);
      final sourceLink = Link('${directory.path}/source-link')..createSync(left.path);
      expect(await tryAssemblyWorkerMatchesRanges(
        target.path,
        [(path: sourceLink.path, bytes: 3), ranges.last],
        length,
      ), isFalse);
    }
  });

  test(
    'worker comparison finds changed words, block seams and tails',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'assembly-compare-word-groups-',
      );
      addTearDown(() => root.delete(recursive: true));
      const blockBytes = 64 * 1024;
      final original = List<int>.generate(
        blockBytes + 19,
        (index) => (index * 29) & 0xff,
      );
      final part = File('${root.path}/part')..writeAsBytesSync(original);
      final target = File('${root.path}/target')..writeAsBytesSync(original);
      final ranges = [(path: part.path, bytes: original.length)];
      Future<bool?> compare() =>
          tryAssemblyWorkerMatchesRanges(target.path, ranges, original.length);
      expect(await compare(), isTrue);
      for (final offset in [
        0,
        7,
        8,
        16,
        24,
        32,
        39,
        40,
        47,
        blockBytes - 32,
        blockBytes - 8,
        blockBytes - 1,
        blockBytes,
        blockBytes + 8,
        blockBytes + 18,
      ]) {
        original[offset] ^= 0x80;
        target.writeAsBytesSync(original);
        expect(await compare(), isFalse, reason: 'changed byte $offset');
        original[offset] ^= 0x80;
      }
      target.writeAsBytesSync(original);
      expect(await compare(), isTrue);
    },
  );

  test('failure to create staging releases the worker budget', () async {
    final directory = await Directory.systemTemp.createTemp('assembly-init-');
    try {
      await expectLater(
        ParallelAssemblyWriter.tryOpen('${directory.path}/absent/output', 2, 1),
        throwsA(isA<FileSystemException>()),
      );
      final output = File('${directory.path}/output');
      final writer = (await ParallelAssemblyWriter.tryOpen(output.path, 2, 1))!;
      await writer.close();
      expect(await output.length(), 2);
    } finally {
      await directory.delete(recursive: true);
    }
  });
}
