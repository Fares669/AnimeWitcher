import 'dart:io';

import 'package:animewitcher/core/services/download_v2/download_integrity_verifier_v2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('closing a card pool rejects queued checks without disabling future reads', () async {
    final root = await Directory.systemTemp.createTemp('aw-card-integrity-close-');
    addTearDown(() => root.delete(recursive: true));
    final file = await File(p.join(root.path, 'one.mp4')).writeAsBytes([1, 2]);
    const verifier = DownloadIntegrityVerifierV2();
    final batch = verifier.cardBatchSession();
    final checks = [
      for (var i = 0; i < 12; i++)
        expectLater(batch.verify(file, expectedBytes: 2), throwsStateError),
    ];
    // All ownership has been assigned or queued before the acquire futures
    // resume. Close before a file worker starts, including queued waiters.
    batch.close();
    batch.close();
    await Future.wait(checks).timeout(const Duration(seconds: 5));
    await expectLater(batch.verify(file), throwsStateError);
    expect((await verifier.verify(file, expectedBytes: 2)).isValid, isTrue);
  }, timeout: const Timeout(Duration(seconds: 15)));
}
