import 'dart:async';
import 'dart:typed_data';

import 'package:animewitcher/core/utils/account_profile_avatar.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

class _ConfiguredSource extends ImageProvider<String> {
  final answer = Completer<String>();
  int resolves = 0;
  ImageConfiguration? requested;

  @override
  Future<String> obtainKey(ImageConfiguration configuration) {
    requested = configuration;
    resolves++;
    return answer.future;
  }
}

void main() {
  test(
    'stock avatar sources share exact configured keys synchronously',
    () async {
      debugPrint('ARTWORK_0042_STOCK_BEGIN');
      for (final source in <ImageProvider<Object>>[
        const NetworkImage('https://avatar.fixture.invalid/profile.jpg'),
        MemoryImage(Uint8List(0)),
      ]) {
        final avatar = AccountProfileAvatar(source);
        for (final (ratio, pixels) in [
          (null, 116),
          (1.0, 116),
          (1.25, 145),
          (2.0, 232),
        ]) {
          final configuration = ImageConfiguration(devicePixelRatio: ratio);
          final key = avatar.obtainKey(configuration);
          expect(
            key,
            isA<SynchronousFuture<({Object source, int diameter})>>(),
          );
          final actual = await key;
          expect(actual.source, same(source));
          expect(actual.source, same(await source.obtainKey(configuration)));
          expect(actual.diameter, pixels);
        }
      }
      debugPrint('ARTWORK_0042_STOCK_END');
    },
  );

  test('an unrecognized avatar source keeps its own async cache key', () async {
    final source = _ConfiguredSource();
    final avatar = AccountProfileAvatar(source);
    const config = ImageConfiguration(
      devicePixelRatio: 1.5,
      size: Size(100, 100),
    );
    var completed = false;
    final result = avatar.obtainKey(config).then((value) {
      completed = true;
      return value;
    });
    expect(source.resolves, 1);
    expect(source.requested, same(config));
    expect(completed, isFalse);
    source.answer.complete('own-indexed-key');
    expect(await result, (source: 'own-indexed-key', diameter: 174));
  });
}
