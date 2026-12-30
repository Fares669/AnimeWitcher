import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

/// Completed reader pages, retained by page offset for the life of a strip.
///
/// Offsets only come from the reader's page list, so a packed bitset can keep
/// chapter-long history without a hash entry for every image. Replaying into
/// a rebuilt scheduler still starts at the lowest completed page.
final class MangaReaderSettledPages {
  Uint8List _bits = Uint8List(0);
  int _firstByte = 0;
  int _lastByte = -1;

  @visibleForTesting
  static void Function(int pageCallbacks, int copiedBytes)? debugOnReplay;

  // A small or empty history keeps its existing direct callback replay.
  bool get prefersPackedRestore => _lastByte - _firstByte >= 8;

  /// Copy only the occupied byte range into a fresh scheduler bitset.
  /// A shrunk catalogue ignores out-of-range history just like markSettled.
  void copyInto(Uint8List target) {
    final end = target.length < _lastByte + 1 ? target.length : _lastByte + 1;
    final copied = end > _firstByte ? end - _firstByte : 0;
    if (copied != 0) target.setRange(_firstByte, end, _bits, _firstByte);
    assert(() {
      debugOnReplay?.call(0, copied);
      return true;
    }());
  }

  bool contains(int index) {
    if (index < 0) return false;
    final byte = index >> 3;
    return byte <= _lastByte && (_bits[byte] & (1 << (index & 7))) != 0;
  }

  void add(int index) {
    if (index < 0) return;
    final byte = index >> 3;
    if (byte >= _bits.length) {
      final doubled = _bits.length * 2;
      final size = doubled > byte ? doubled : byte + 1;
      final resized = Uint8List(size);
      resized.setRange(0, _bits.length, _bits);
      if (_lastByte == -1) _firstByte = byte;
      _bits = resized;
    } else if (byte < _firstByte) {
      _firstByte = byte;
    }
    _bits[byte] |= 1 << (index & 7);
    if (byte > _lastByte) _lastByte = byte;
  }

  /// Callbacks consume history but do not add more entries during replay.
  void visitAscending(void Function(int pageIndex) onPage) {
    var callbacks = 0;
    assert(() {
      if (debugOnReplay != null) {
        final consume = onPage;
        onPage = (page) {
          callbacks++;
          consume(page);
        };
      }
      return true;
    }());
    final bits = _bits;
    final lastByte = _lastByte;
    // A resumed chapter may not have settled any of its earlier pages.
    for (var byte = _firstByte; byte <= lastByte; byte++) {
      var pending = bits[byte];
      final first = byte << 3;
      // A fully settled byte needs no per-page bit tests.
      if (pending == 0xff) {
        final end = first + 8;
        for (var page = first; page < end; page++) {
          onPage(page);
        }
        continue;
      }
      for (var page = first; pending != 0; page++, pending >>= 1) {
        if (pending & 1 != 0) onPage(page);
      }
    }
    assert(() {
      debugOnReplay?.call(callbacks, 0);
      return true;
    }());
  }
}
