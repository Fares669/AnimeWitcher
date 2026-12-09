import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/features/player/data/anime4k_download.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'pinned offline preview shaders materialize away from playback',
    () async {
      final parent = await Directory.systemTemp.createTemp('aw-preview-test-');
      addTearDown(() => parent.delete(recursive: true));
      final directory = Directory('${parent.path}/preview');
      final playing = Directory('${parent.path}/live')..createSync();
      final liveMarker = File('${playing.path}/untouched')
        ..writeAsStringSync('live');
      final zip = await File('assets/anime4k-preview/Anime4K_v4.0.zip')
          .readAsBytes();
      expect(
        sha256.convert(zip).toString(),
        '139cd282086457c5adc79caf7b75b8b825091d71c9b54958c18745fea62d7ed7',
      );

      final result = await Anime4kDownloader.installVerifiedArchive(
        zip,
        target: directory,
      );
      expect(result.directory, directory.path);
      expect(result.written, anime4kV401ExpectedManifest.length);
      final files = directory.listSync().whereType<File>();
      expect(
        files
            .map((item) => item.path.split(Platform.pathSeparator).last)
            .toSet(),
        anime4kV401ExpectedManifest.keys.toSet(),
      );
      expect(liveMarker.readAsStringSync(), 'live');

      await expectLater(
        Anime4kDownloader.installVerifiedArchive(
          Uint8List.fromList([0, 1, 2, 3]),
          target: directory,
        ),
        throwsA(isA<Anime4kDownloadException>()),
      );
      expect(
        directory.listSync(),
        hasLength(anime4kV401ExpectedManifest.length),
      );
    },
  );
}
