import 'dart:io';

import 'package:animewitcher/features/player/presentation/local_video_file.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory folder;

  setUp(
    () async => folder = await Directory.systemTemp.createTemp('local-media-'),
  );
  tearDown(() => folder.delete(recursive: true));

  File file(String name, {Directory? inDirectory}) =>
      File.fromUri((inDirectory ?? folder).uri.resolve(name));

  test('validates a nonempty file without reading its contents', () async {
    final original = file('a%20movie%20%231.mkv');
    final handle = await original.open(mode: FileMode.writeOnly);
    try {
      await handle.truncate(1024 * 1024 * 1024);
    } finally {
      await handle.close();
    }

    expect((await validatePickedLocalVideo(original.uri)).path, original.path);
    expect(await original.length(), 1024 * 1024 * 1024);
  });

  test('only files on this device are eligible', () async {
    final empty = await file('empty.mp4').create();
    for (final uri in [empty.uri, file('missing.mp4').uri, folder.uri]) {
      await expectLater(
        validatePickedLocalVideo(uri),
        throwsA(isA<FileSystemException>()),
      );
    }
    for (final uri in [
      Uri.parse('https://example.test/clip.mp4'),
      Uri.parse('file://example.test/clip.mp4'),
      Uri.parse('content://fixture/clip.mp4'),
    ]) {
      await expectLater(validatePickedLocalVideo(uri), throwsFormatException);
    }
  });

  test(
    'cleans only the picker-owned file and its now-empty directory',
    () async {
      final cache = await Directory.fromUri(folder.uri.resolve('picker-cache/'))
          .create();
      const id = '12345678-9abc-4def-8123-456789abcdef';
      final pick = await Directory.fromUri(cache.uri.resolve('$id/')).create();
      final originalDir = await Directory.fromUri(folder.uri.resolve('$id/'))
          .create();
      final copy = await file('same.mp4', inDirectory: pick).writeAsBytes([1]);
      final original = await file(
        'same.mp4',
        inDirectory: originalDir,
      ).writeAsBytes([2]);
      final otherPick = await file(
        'another.mp4',
        inDirectory: cache,
      ).writeAsBytes([3]);

      await removePickedLocalVideoCopy(original, cache);
      await removePickedLocalVideoCopy(otherPick, cache);
      await removePickedLocalVideoCopy(copy, cache);
      expect(await original.readAsBytes(), [2]);
      expect(await otherPick.readAsBytes(), [3]);
      expect(await copy.exists(), isFalse);
      expect(await pick.exists(), isFalse);
    },
  );

  test(
    'cleanup leaves a symlink outside the picker and its target alone',
    () async {
      final cache = await Directory.fromUri(folder.uri.resolve('picker-cache/'))
          .create();
      const id = '12345678-9abc-4def-8123-456789abcdef';
      final actualDirectory = await Directory.fromUri(
        folder.uri.resolve('$id/'),
      ).create();
      final original = await file(
        'movie.mp4',
        inDirectory: actualDirectory,
      ).writeAsBytes([1]);
      final link = await Link.fromUri(cache.uri.resolve(id))
          .create(actualDirectory.path);
      await removePickedLocalVideoCopy(
        File('${link.path}${Platform.pathSeparator}movie.mp4'),
        cache,
      );
      expect(await original.readAsBytes(), [1]);
      expect(await link.exists(), isTrue);
    },
    skip: Platform.isWindows
        ? 'Creating symlinks may require developer mode'
        : false,
  );
}
