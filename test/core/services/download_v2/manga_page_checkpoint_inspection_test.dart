import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/services/download_v2/manga_chapter_manifest_v2.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'checkpoint inspection reads a settled image once and hashes all bytes',
    () async {
      final root = await Directory.systemTemp.createTemp('aw-page-inspection-');
      addTearDown(() => root.delete(recursive: true));
      final data = Uint8List(64 * 1024 + 66)
        ..setAll(0, [0xff, 0xd8, 0xff])
        ..[64 * 1024 + 65] = 123;
      final file = File('${root.path}/page.jpg');
      await file.writeAsBytes(data);
      final observed = _ObservedFile(file);

      expect(await inspectCompletedMangaPageV2(observed), (
        bytes: data.length,
        digest: sha256.convert(data).toString(),
      ));
      expect(observed.openCount, 1);
      expect(observed.statCount, 1);
    },
  );

  test('large checkpoint worker preserves length, SHA and unsupported body', () async {
    final root = await Directory.systemTemp.createTemp('aw-large-page-');
    addTearDown(() => root.delete(recursive: true));
    final size = 5 * 1024 * 1024 + 11;
    final data = Uint8List(size)
      ..setAll(0, [0xff, 0xd8, 0xff])
      ..[size - 1] = 149;
    final valid = File('${root.path}/page.jpg');
    final bad = File('${root.path}/bad.jpg');
    await valid.writeAsBytes(data);
    await bad.writeAsBytes(data..[0] = 0);
    data[0] = 0xff;

    final expected = (bytes: size, digest: sha256.convert(data).toString());
    // Simultaneous chapters may fall back to the existing asynchronous hash.
    expect(await Future.wait([
      inspectCompletedMangaPageV2(valid, offloadLarge: true),
      inspectCompletedMangaPageV2(valid, offloadLarge: true),
    ]), [expected, expected]);
    expect(await inspectCompletedMangaPageV2(bad, offloadLarge: true),
        (bytes: size, digest: null));
  });

  test('missing or empty page is distinguishable from a non-image', () async {
    final root = await Directory.systemTemp.createTemp('aw-page-inspection-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/page.jpg');

    expect(await inspectCompletedMangaPageV2(file), (bytes: 0, digest: null));
    await file.create();
    expect(await inspectCompletedMangaPageV2(file), (bytes: 0, digest: null));
    const text = '<html>Not an image</html>';
    await file.writeAsString(text);
    expect(await inspectCompletedMangaPageV2(file), (
      bytes: text.length,
      digest: null,
    ));
  });
}

final class _ObservedFile implements File {
  _ObservedFile(this.file);

  final File file;
  int openCount = 0;
  int statCount = 0;

  @override
  String get path => file.path;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) {
    openCount++;
    return file.open(mode: mode);
  }

  @override
  Future<FileStat> stat() {
    statCount++;
    return file.stat();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
