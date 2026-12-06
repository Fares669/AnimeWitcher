import 'dart:typed_data';

/// In-memory cache of sample PNGs, bounded by count and bytes.
/// Oversize previews can still be displayed by their caller, just not retained.
class Anime4kPreviewCache<Key extends Object> {
  Anime4kPreviewCache({this.maxEntries = 16, this.maxBytes = 8 * 1024 * 1024})
    : assert(maxEntries > 0),
      assert(maxBytes > 0);

  final int maxEntries;
  final int maxBytes;
  final _images = <Key, Uint8List>{};
  int _bytes = 0;

  Uint8List? lookup(Key key) => _images[key];

  void clear() {
    _images.clear();
    _bytes = 0;
  }

  void store(Key key, Uint8List image) {
    if (image.lengthInBytes > maxBytes) return;
    final previous = _images.remove(key);
    if (previous != null) _bytes -= previous.lengthInBytes;

    while (_images.isNotEmpty &&
        (_images.length >= maxEntries ||
            _bytes + image.lengthInBytes > maxBytes)) {
      _bytes -= _images.remove(_images.keys.first)!.lengthInBytes;
    }
    _images[key] = image;
    _bytes += image.lengthInBytes;
  }
}
