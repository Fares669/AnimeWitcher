import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:animewitcher/core/storage/scoped_cache_files.dart';
import 'package:flutter_test/flutter_test.dart';

final class _LengthProbe implements File {
  _LengthProbe(this.disk, this.forceLength);

  final File disk;
  final Future<int> Function() forceLength;

  @override
  String get path => disk.path;
  @override
  Directory get parent => disk.parent;
  @override
  File get absolute => disk.absolute;
  @override
  Future<String> resolveSymbolicLinks() => disk.resolveSymbolicLinks();
  @override
  Future<int> length() => forceLength();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('indexed validation probes each file once in bounded batches', () async {
    final root = await Directory.systemTemp.createTemp('aw_cache_validate_');
    addTearDown(() => root.delete(recursive: true));
    final tracked = [
      for (var index = 0; index < 18; index++)
        File('${root.path}/$index.png')
          ..writeAsBytesSync(List<int>.filled(index + 1, 7)),
      File('${root.path}/expired.png'),
    ];
    final unindexed = File('${root.path}/keep.jpg')..writeAsStringSync('keep');
    final paths = {for (final file in tracked) file.path};
    final probes = <String, int>{};
    final parent = Zone.current;
    final firstStarted = Completer<void>();
    final release = Completer<void>();
    var active = 0;
    var peak = 0;

    Future<FileSystemEntityType> probe(String path, bool followLinks) async {
      Future<FileSystemEntityType> actual() => parent.run(
        () => FileSystemEntity.type(path, followLinks: followLinks),
      );
      if (!paths.contains(path)) return actual();
      expect(followLinks, isFalse);
      probes[path] = (probes[path] ?? 0) + 1;
      active++;
      peak = math.max(active, peak);
      if (!firstStarted.isCompleted) firstStarted.complete();
      try {
        await release.future;
        return await actual();
      } finally {
        active--;
      }
    }

    final scoped = ScopedCacheFiles(
      trackedFiles: tracked,
      trackedDirectories: [root],
      ownedDirectories: const [],
    );
    final reading = IOOverrides.runZoned(
      scoped.bytes,
      fseGetType: probe,
    );
    try {
      // Hold filesystem probes before they reach disk. Starting the next
      // seven proves overlap without sleeping or measuring wall-clock time.
      await firstStarted.future;
      expect(active, 8);
      expect(probes, hasLength(8));
    } finally {
      release.complete();
      expect(await reading, 171);
    }
    expect(peak, 8);
    expect(probes, {for (final path in paths) path: 1});

    await IOOverrides.runZoned(scoped.clear, fseGetType: probe);
    expect(probes, {for (final path in paths) path: 2});
    expect(peak, 8);
    expect(active, 0);
    for (final file in tracked) {
      expect(await file.exists(), isFalse);
    }
    expect(await unindexed.readAsString(), 'keep');
  });

  test('validation failure order is stable and clears nothing', () async {
    final root = await Directory.systemTemp.createTemp('aw_cache_order_');
    addTearDown(() => root.delete(recursive: true));
    final prefix = [
      for (var index = 0; index < 8; index++)
        File('${root.path}/prefix-$index')..writeAsStringSync('prefix'),
    ];
    final first = File('${root.path}/first')..writeAsStringSync('first');
    final second = File('${root.path}/second')..writeAsStringSync('second');
    final valid = File('${root.path}/valid')..writeAsStringSync('valid');
    final firstError = FileSystemException('first validation', first.path);
    final secondError = FileSystemException('second validation', second.path);
    final firstStarted = Completer<void>();
    final releaseFirst = Completer<void>();
    var secondReached = false;
    final parent = Zone.current;
    final scoped = ScopedCacheFiles(
      // A whole successful batch precedes the failing one, but still must
      // remain untouched when any later validation fails.
      trackedFiles: [...prefix, first, second, valid],
      trackedDirectories: [root],
      ownedDirectories: const [],
    );
    final clearing = IOOverrides.runZoned(
      scoped.clear,
      fseGetType: (path, followLinks) async {
        if (path == first.path) {
          firstStarted.complete();
          await releaseFirst.future;
          throw firstError;
        }
        if (path == second.path) {
          secondReached = true;
          throw secondError;
        }
        return parent.run(
          () => FileSystemEntity.type(path, followLinks: followLinks),
        );
      },
    );
    final failed = expectLater(clearing, throwsA(same(firstError)));
    try {
      await firstStarted.future;
      expect(secondReached, isTrue);
      expect(await valid.readAsString(), 'valid');
    } finally {
      releaseFirst.complete();
      await failed;
    }
    expect(await first.readAsString(), 'first');
    expect(await second.readAsString(), 'second');
    expect(await valid.readAsString(), 'valid');
    for (final file in prefix) {
      expect(await file.readAsString(), 'prefix');
    }
  });

  test(
    'a link substituted after the type probe fails closed before clearing',
    () async {
      final root = await Directory.systemTemp.createTemp('aw_cache_swap_');
      addTearDown(() => root.delete(recursive: true));
      final managed = Directory('${root.path}/managed')..createSync();
      final outside = File('${root.path}/outside')..writeAsStringSync('outside');
      final swap = File('${managed.path}/swap')..writeAsStringSync('old image');
      final valid = File('${managed.path}/valid')..writeAsStringSync('valid');
      final scoped = ScopedCacheFiles(
        trackedFiles: [valid, swap],
        trackedDirectories: [managed],
        ownedDirectories: const [],
      );
      final parent = Zone.current;
      var replaced = false;
      await expectLater(
        IOOverrides.runZoned(
          scoped.clear,
          fseGetType: (path, followLinks) async {
            final type = await parent.run(
              () => FileSystemEntity.type(path, followLinks: followLinks),
            );
            if (path == swap.path && !replaced) {
              replaced = true;
              await parent.run(() async {
                await swap.delete();
                await Link(swap.path).create(outside.path);
              });
            }
            return type;
          },
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(replaced, isTrue);
      expect(
        await FileSystemEntity.type(swap.path, followLinks: false),
        FileSystemEntityType.link,
      );
      expect(await outside.readAsString(), 'outside');
      expect(await valid.readAsString(), 'valid');
    },
  );

  test('bytes uses bounded probes and missing entries count as zero', () async {
    final root = await Directory.systemTemp.createTemp('aw_sized_cache_');
    addTearDown(() => root.delete(recursive: true));
    var active = 0;
    var peak = 0;
    final tracked = <File>[];
    for (var index = 0; index < 19; index++) {
      final file = File('${root.path}/$index.png')
        ..writeAsBytesSync(List<int>.filled(index + 1, 21));
      tracked.add(
        _LengthProbe(file, () async {
          active++;
          peak = math.max(active, peak);
          try {
            await Future<void>.delayed(const Duration(milliseconds: 3));
            if (index == 3) await file.delete();
            return await file.length();
          } finally {
            active--;
          }
        }),
      );
    }
    final outside = await Directory.systemTemp.createTemp('other_cache_');
    addTearDown(() => outside.delete(recursive: true));
    final keep = File('${outside.path}/unrelated.txt')
      ..writeAsStringSync('keep');
    final scoped = ScopedCacheFiles(
      trackedFiles: tracked,
      trackedDirectories: [root],
      ownedDirectories: [],
    );
    expect(await scoped.bytes(), 186);
    expect(peak, 8);
    expect(keep.readAsStringSync(), 'keep');
    expect(File('${root.path}/18.png').lengthSync(), 19);
  });

  test('bytes reports the first error by encounter order', () async {
    final root = await Directory.systemTemp.createTemp('aw_sized_order_');
    addTearDown(() => root.delete(recursive: true));
    final first = File('${root.path}/first')..writeAsStringSync('a');
    final second = File('${root.path}/second')..writeAsStringSync('b');
    final firstError = FileSystemException('first probe', first.path);
    final secondError = FileSystemException('second probe', second.path);
    final scoped = ScopedCacheFiles(
      trackedFiles: [
        _LengthProbe(first, () async {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          throw firstError;
        }),
        _LengthProbe(second, () async => throw secondError),
      ],
      trackedDirectories: [root],
      ownedDirectories: [],
    );
    await expectLater(scoped.bytes(), throwsA(same(firstError)));
  });

  test('allows symlinked ancestor root while refusing symlinked cache files', () async {
    final physical = await Directory.systemTemp.createTemp('aw_scoped_phys_');
    addTearDown(() => physical.delete(recursive: true));
    final aliasParent = await Directory.systemTemp.createTemp('aw_scoped_alias_');
    addTearDown(() => aliasParent.delete(recursive: true));
    final aliasLink = Link('${aliasParent.path}/var-alias')
      ..createSync(physical.path);
    final managedDir = Directory('${aliasLink.path}/cache')..createSync();
    final validFile = File('${managedDir.path}/poster.png')
      ..writeAsBytesSync([1, 2, 3, 4]);

    final okScoped = ScopedCacheFiles(
      trackedFiles: [validFile],
      trackedDirectories: [managedDir],
      ownedDirectories: const [],
    );
    expect(await okScoped.bytes(), 4);

    final outside = File('${physical.path}/secret.txt')
      ..writeAsStringSync('outside');
    final escapedLink = Link('${managedDir.path}/escape.png')
      ..createSync(outside.path);
    final badScoped = ScopedCacheFiles(
      trackedFiles: [File(escapedLink.path)],
      trackedDirectories: [managedDir],
      ownedDirectories: const [],
    );
    await expectLater(
      badScoped.bytes(),
      throwsA(isA<FileSystemException>()),
    );
  });
}
