import 'dart:math';

import 'package:animewitcher/core/services/download_http_validator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('owned range parser keeps previous exact syntax and integer limits', () {
    final regex = RegExp(r'^bytes=(\d+)-(\d+)$');
    (int, int)? previous(String? value) {
      final match = regex.firstMatch(value ?? '');
      if (match == null) return null;
      final start = int.tryParse(match[1]!);
      final end = int.tryParse(match[2]!);
      return start == null || end == null || start < 0 || end < start
          ? null
          : (start, end);
    }

    final rng = Random(425026);
    final values = <String?>[
      null,
      '',
      'bytes=0-0',
      'bytes=12-1',
      'bytes=00012-000014',
      'bytes=00000000000000000000000000000000000001-9',
      'bytes=0-9223372036854775807',
      'bytes=0-9223372036854775808',
      'bytes=999999999999999-1000000000000000',
      'bytes=1-2\n',
      'bytes=1-2\r',
      'bytes=1-2\u2028',
      'BYTES=1-2',
      'bytes=١-٢',
      'bytes=0-1,2-3',
      'bytes=-1',
      'bytes=1-',
      'bytes=+1-2',
      'bytes=01 - 2',
      'bytes=1-2/3',
    ];
    const symbols = '0x-+ 1_8/9٣\u2029';
    for (var index = 0; index < 2048; index++) {
      final start = rng.nextInt(1 << 30);
      final end = start + rng.nextInt(1 << 28);
      final canonical = 'bytes=$start-$end';
      final offset = rng.nextInt(canonical.length);
      final symbol = symbols[rng.nextInt(symbols.length)];
      values.add(canonical);
      values.add(canonical.replaceRange(offset, offset + 1, symbol));
      values.add(
        'bytes=${'0' * rng.nextInt(40)}$start-${'0' * rng.nextInt(40)}$end',
      );
    }
    for (final value in values) {
      expect(
        parseOwnedDownloadRangeHeaderV2(value),
        previous(value),
        reason: '$value',
      );
    }
  });
}
