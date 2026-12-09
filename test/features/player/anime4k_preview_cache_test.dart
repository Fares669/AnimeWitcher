import 'dart:typed_data';

import 'package:animewitcher/features/player/data/anime4k_preview_cache.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('caps retained bytes while preserving every cached preview exactly', () {
    final cache = Anime4kPreviewCache<String>(maxBytes: 20, maxEntries: 3);
    final a = Uint8List(10), b = Uint8List(8), c = Uint8List(9);
    cache.store('a', a);
    cache.store('b', b);
    expect(cache.lookup('a'), same(a));
    cache.store('c', c);
    expect(cache.lookup('a'), isNull);
    expect(cache.lookup('b'), same(b));
    expect(cache.lookup('c'), same(c));
    cache.store('oversize', Uint8List(21));
    expect(cache.lookup('oversize'), isNull);
    expect(cache.lookup('b'), same(b));
    final replacement = Uint8List(3);
    cache.store('c', replacement);
    expect(cache.lookup('c'), same(replacement));
    cache.store('d', Uint8List(4));
    cache.store('e', Uint8List(4));
    expect(cache.lookup('b'), isNull);
    expect(cache.lookup('c'), same(replacement));
  });
}
