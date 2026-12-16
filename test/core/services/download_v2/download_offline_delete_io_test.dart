import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'offline artwork, playback and deletion survive a saturated DNS pool',
    () async {
      final temp = Directory.systemTemp.createTempSync('offline-delete-dns-');
      try {
        final library = '${temp.path}/stalled_dns.so';
        final compile = await Process.run('cc', [
          '-shared',
          '-fPIC',
          '-o',
          library,
          'test/support/stalled_dns.c',
        ]);
        expect(
          compile.exitCode,
          0,
          reason: '${compile.stdout}\n${compile.stderr}',
        );
        final process = await Process.start(
          'flutter',
          [
            'test',
            '--no-pub',
            '--no-test-assets',
            '--concurrency=1',
            '--dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key',
            'test/support/offline_download_delete_check.dart',
            'test/support/offline_download_playback_check.dart',
          ],
          environment: {'LD_PRELOAD': library},
        );
        final output = process.stdout.transform(utf8.decoder).join();
        final errors = process.stderr.transform(utf8.decoder).join();
        try {
          // Flutter builds native dependencies before the child runs its
          // independent offline I/O checks in separate test processes.
          final code = await process.exitCode.timeout(
            const Duration(minutes: 6),
          );
          expect(code, 0, reason: '${await output}\n${await errors}');
          expect(
            await output,
            contains('PASS: downloaded episode deletion bypasses stalled DNS'),
          );
          expect(
            await output,
            contains('PASS: offline downloaded playback and cached art'),
          );
        } finally {
          process.kill(ProcessSignal.sigkill);
        }
      } finally {
        temp.deleteSync(recursive: true);
      }
    },
    skip: !Platform.isLinux,
    timeout: const Timeout(Duration(minutes: 7)),
  );
}
