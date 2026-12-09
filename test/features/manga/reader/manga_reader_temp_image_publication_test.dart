import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/features/manga/reader/subsampling/subsampling_image_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'concurrent image file fills share bytes and retry a failed owner',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'reader-temp-image',
      );
      addTearDown(() => directory.delete(recursive: true));
      final ready = Completer<void>();
      final started = Completer<void>();
      var encodes = 0;
      final bytes = Uint8List.fromList(List.generate(120000, (i) => i % 251));

      final futures = [
        for (var index = 0; index < 12; index++)
          cacheImageBytesToTempFile(
            tempDir: directory,
            baseName: 'chapter-page',
            extension: '.png',
            bytesProvider: () async {
              encodes++;
              if (!started.isCompleted) started.complete();
              await ready.future;
              return bytes;
            },
          ),
      ];
      await started.future;
      expect(encodes, 1);
      expect(
        await File('${directory.path}/chapter-page.png').exists(),
        isFalse,
      );
      ready.complete();
      final completed = await Future.wait(futures);
      expect(completed.map((file) => file.path).toSet().length, 1);
      expect(await completed.first.readAsBytes(), bytes);

      final created = Completer<void>();
      final fail = Completer<void>();
      final first = cacheImageBytesToTempFile(
        tempDir: directory,
        baseName: 'retry',
        extension: '.png',
        bytesProvider: () async {
          created.complete();
          await fail.future;
          throw const FormatException('first writer failed');
        },
      );
      final error = expectLater(first, throwsFormatException);
      await created.future;
      final second = cacheImageBytesToTempFile(
        tempDir: directory,
        baseName: 'retry',
        extension: '.png',
        bytesProvider: () => Uint8List.fromList([42, 105, 7]),
      );
      fail.complete();
      await error;
      expect(await (await second).readAsBytes(), [42, 105, 7]);
      expect(await directory.list().length, 2);
    },
  );
}
