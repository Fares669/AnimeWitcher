import 'dart:typed_data';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/features/settings/presentation/account_image_input.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

const _mib = 1024 * 1024;

final class _Selection extends PlatformFile {
  _Selection({
    required this.declared,
    required this.actual,
    this.contentProvider = false,
  });
  final bool contentProvider;
  final int? declared;
  final int actual;
  int fullReads = 0;
  int deliveredBytes = 0;
  bool streamClosed = false;

  @override
  String get name => 'fixture.png';
  @override
  Uri get uri => Uri.parse(
    contentProvider ? 'content://fixture/picked-art' : 'file:///fixture.png',
  );
  @override
  Never get xFile => throw UnsupportedError('Use the PlatformFile contract.');
  @override
  int? lengthSync() => declared;
  @override
  Future<int?> length() async =>
      throw UnsupportedError('No metadata I/O in this trial.');

  Uint8List _bytes(int start, int length) {
    final out = Uint8List(length);
    if (length <= 1024) {
      for (var i = 0; i < length; i++) {
        out[i] = (start + i) & 255;
      }
    }
    return out;
  }

  @override
  Future<Uint8List> readAsBytes() async {
    fullReads++;
    deliveredBytes += actual;
    return _bytes(0, actual);
  }

  @override
  Stream<Uint8List> readAsByteStream() async* {
    try {
      for (var i = 0; i < actual; i += _mib) {
        final left = actual - i;
        final chunk = _bytes(i, left < _mib ? left : _mib);
        deliveredBytes += chunk.length;
        yield chunk;
      }
    } finally {
      streamClosed = true;
    }
  }
}

Matcher _code(String name) =>
    isA<AnimeWitcherAccountException>().having((e) => e.code, 'code', name);

void main() {
  const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0053_BASELINE');

  test('known over-limit selection is rejected before reading bytes', () async {
    final picked = _Selection(declared: 48 * _mib, actual: 48 * _mib);
    await expectLater(
      readAnimeWitcherAccountImage(picked),
      throwsA(_code('image-too-large')),
    );
    expect(picked.fullReads, baseline ? 1 : 0);
    expect(picked.deliveredBytes, baseline ? 48 * _mib : 0);
  });

  test(
    'unknown length stops delivery when a chunk crosses the limit',
    () async {
      final picked = _Selection(declared: null, actual: 48 * _mib);
      await expectLater(
        readAnimeWitcherAccountImage(picked),
        throwsA(_code('image-too-large')),
      );
      expect(picked.fullReads, baseline ? 1 : 0);
      expect(picked.deliveredBytes, baseline ? 48 * _mib : 21 * _mib);
      expect(picked.streamClosed, !baseline);
    },
  );

  test(
    'positive provider metadata can still be lower than the actual size',
    () async {
      const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0077_BASELINE');
      final picked = _Selection(
        declared: 64 * 1024,
        actual: 48 * _mib,
        contentProvider: true,
      );
      await expectLater(
        readAnimeWitcherAccountImage(picked),
        throwsA(_code('image-too-large')),
      );
      expect(picked.fullReads, baseline ? 1 : 0);
      expect(picked.deliveredBytes, baseline ? 48 * _mib : 21 * _mib);
      expect(picked.streamClosed, !baseline);
      debugPrint('ARTWORK_0077_DELIVERED ${picked.deliveredBytes}');
      final valid = _Selection(declared: 9, actual: 9, contentProvider: true);
      expect(await readAnimeWitcherAccountImage(valid), [
        0,
        1,
        2,
        3,
        4,
        5,
        6,
        7,
        8,
      ]);
    },
  );

  test(
    'valid and invalid selections preserve the old bytes and error codes',
    () async {
      for (final declared in [null, 0, 9]) {
        final picked = _Selection(declared: declared, actual: 9);
        expect(await readAnimeWitcherAccountImage(picked), [
          0,
          1,
          2,
          3,
          4,
          5,
          6,
          7,
          8,
        ]);
      }
      await expectLater(
        readAnimeWitcherAccountImage(_Selection(declared: null, actual: 0)),
        throwsA(_code('invalid-image')),
      );
      await expectLater(
        readAnimeWitcherAccountImage(
          _Selection(declared: 10, actual: 21 * _mib),
        ),
        throwsA(_code('image-too-large')),
      );
    },
  );
}
