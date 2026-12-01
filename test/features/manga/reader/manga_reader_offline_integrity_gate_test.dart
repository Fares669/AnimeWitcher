import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/services/download_v2/manga_chapter_manifest_v2.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_offline_pages.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/manga_image_fixtures.dart';

void main() {
  test(
    'offline chapters publish only complete ordered checksum matches',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'reader-integrity-gate',
      );
      addTearDown(() => directory.delete(recursive: true));

      final digests = <int, String>{};
      final goodFiles = <File>[];
      for (var index = 0; index < 7; index++) {
        final prefix = (index + 1).toString().padLeft(4, '0');
        final file = File('${directory.path}/$prefix.jpg');
        final bytes = Uint8List.fromList([...tinyMangaJpeg, index]);
        if (index == 0) {
          await File('${directory.path}/$prefix.webp').writeAsBytes([0, 7]);
        }
        if (index == 1) {
          await File('${directory.path}/$prefix.jpeg').writeAsBytes(bytes);
        }
        if (index == 2) {
          await File('${directory.path}/$prefix.tmp').writeAsBytes(bytes);
        }
        await file.writeAsBytes(bytes);
        digests[index] = await MangaChapterManifestV2.pageDigest(file);
        goodFiles.add(file);
      }
      final manifest = MangaChapterManifestV2(
        version: MangaChapterManifestV2.currentVersion,
        mangaId: 'offline',
        chapterId: 'multi',
        pageCount: 7,
        completedIndexes: digests.keys.toSet(),
        isComplete: true,
        pageDigests: digests,
      );
      final candidates = await directory.list(followLinks: false).toList();
      final firstMatchingExtension = candidates.firstWhere(
        (file) =>
            file.path.endsWith('0002.jpeg') || file.path.endsWith('0002.jpg'),
      );
      final pages = await validateOfflineMangaReaderPages(directory, manifest);
      expect(pages.map((page) => page.index), [0, 1, 2, 3, 4, 5, 6]);
      expect(pages.first.imageUrl, goodFiles.first.uri.toString());
      expect(pages[1].imageUrl, firstMatchingExtension.uri.toString());
      expect(
        await validateOfflineMangaReaderPages(
          directory,
          manifest,
          shouldAbort: () => true,
        ),
        isEmpty,
      );
      expect(
        await validateOfflineMangaReaderPages(
          directory,
          manifest.copyWith(isComplete: false),
        ),
        isEmpty,
      );

      final last = goodFiles.last;
      final original = await last.readAsBytes();
      // Same dimensions and byte length, but still rejected at checksum time.
      final changed = Uint8List.fromList(original);
      changed[changed.length - 1] ^= 0x11;
      await last.writeAsBytes(changed);
      expect(
        await validateOfflineMangaReaderPages(directory, manifest),
        isEmpty,
      );

      await last.writeAsBytes(original);
      final restored = await validateOfflineMangaReaderPages(
        directory,
        manifest,
      );
      expect(
        restored.map((page) => page.imageUrl),
        pages.map((page) => page.imageUrl),
      );
    },
  );
}
