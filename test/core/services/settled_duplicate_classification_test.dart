import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/services/settled_range_store.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/settled_sibling_test_writer.dart';

void main() {
  test(
    'classify only exact bytes under real disjoint 8 MiB stage churn',
    () async {
      const size = 1 << 23;
      final root = await Directory.systemTemp.createTemp('aw-duplicate-span-');
      final stage = File('${root.path}/active.stage');
      final source = File('${root.path}/accepted.part');
      final data = Uint8List(size);
      for (var i = 0; i < data.length; i++) {
        data[i] = (i + (i >> 11)) & 255;
      }
      final digest = sha256.convert(data).toString();
      final sibling = DisjointStageWriter(stage, 0, data);
      Future<SettledDuplicateVerification> classify(
        String proof, {
        File? original,
        int length = size,
      }) => verifySettledDuplicateReceipt(
        store: stage,
        source: original ?? source,
        offset: size,
        length: length,
        digest: proof,
      );
      try {
        await source.writeAsBytes(data, flush: true);
        final out = await stage.open(mode: FileMode.write);
        try {
          await out.setPosition(size);
          await out.writeFrom(data);
          await out.flush();
        } finally {
          await out.close();
        }
        expect(await classify(digest), SettledDuplicateVerification.verified);
        sibling.start();
        expect(
          await classify(digest),
          SettledDuplicateVerification.stageChanged,
        );
        expect(
          await verifySettledDuplicate(
            store: stage,
            source: source,
            offset: size,
            length: size,
            digest: digest,
          ),
          isFalse,
          reason:
              'legacy callers cannot accidentally treat stageChanged as proof',
        );
        expect(await classify('f' * 64), SettledDuplicateVerification.invalid);
        expect(
          await classify(digest, original: stage),
          SettledDuplicateVerification.invalid,
        );
        expect(
          await classify(digest, length: size - 1),
          SettledDuplicateVerification.invalid,
        );
        final bad = await source.open(mode: FileMode.append);
        try {
          await bad.setPosition(size - 1);
          await bad.writeByte(data.last ^ 255);
          await bad.flush();
        } finally {
          await bad.close();
        }
        expect(
          await classify(digest),
          SettledDuplicateVerification.invalid,
          reason: 'genuine corrupt bytes cannot become a retry signal even while the stage is changing',
        );
        expect(sibling.writes, greaterThan(1));
      } finally {
        sibling.stop();
        await root.delete(recursive: true);
      }
    },
  );
}
