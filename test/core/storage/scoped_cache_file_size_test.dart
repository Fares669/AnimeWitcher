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
