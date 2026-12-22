import 'dart:io';

import 'package:animewitcher/core/services/download_v2/desktop_download_publisher.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('exclusive publication retains foreign files and moves only into an empty path', () async {
    if (!supportsExclusiveDesktopDownloadPublicationV2) return;
    final directory = await Directory.systemTemp.createTemp('desktop-publish-');
    try {
      if (!await probeDesktopDownloadPublicationV2(directory)) return;
      final range = File.fromUri(directory.uri.resolve('stage.part'));
      final target = File.fromUri(directory.uri.resolve('episode.mp4'));
      await range.writeAsBytes([1, 3, 5], flush: true);
      await target.writeAsBytes([7, 9, 2], flush: true);
      expect(
        await promoteCompletedDesktopDownloadFileV2(range, target, 3),
        isFalse,
      );
      expect(await target.readAsBytes(), [7, 9, 2]);
      expect(await range.readAsBytes(), [1, 3, 5]);

      await target.delete();
      expect(
        await promoteCompletedDesktopDownloadFileV2(range, target, 4),
        isFalse,
      );
      expect(await range.exists(), isTrue);
      expect(await target.exists(), isFalse);

      if (!Platform.isWindows) {
        final foreign = File.fromUri(directory.uri.resolve('foreign.bin'));
        await foreign.writeAsBytes([8, 8, 8], flush: true);
        final symbolicTarget = Link(target.path);
        await symbolicTarget.create(foreign.path);
        expect(
          await promoteCompletedDesktopDownloadFileV2(range, target, 3),
          isFalse,
        );
        expect(await symbolicTarget.exists(), isTrue);
        expect(await foreign.readAsBytes(), [8, 8, 8]);
        await symbolicTarget.delete();
      }

      expect(
        await promoteCompletedDesktopDownloadFileV2(range, target, 3),
        isTrue,
      );
      expect(await range.exists(), isFalse);
      expect(await target.readAsBytes(), [1, 3, 5]);
    } finally {
      await directory.delete(recursive: true);
    }
  });
}
