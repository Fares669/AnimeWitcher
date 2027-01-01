import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import '../../../../core/domain/entity/manga.dart';
import '../../../../core/utils/manga_image_request_headers.dart';

/// Keep compressed source files ready near the current spread. Never decode
/// a page for prefetch: the reader's native tiler owns visible image pixels.
class MangaPagedPreloader {
  MangaPagedPreloader({Future<void> Function(MangaPage)? fetch})
    : _fetch = fetch ?? _cacheFile;

  final Future<void> Function(MangaPage) _fetch;
  List<MangaPage> _pages = const [];
  final _ready = <int>{};
  List<int> _wanted = const [];
  int _readyStart = 0;
  int _readyEnd = 0;
  int _wantedVersion = 0;
  bool _running = false;
  bool _disposed = false;

  static Future<void> _cacheFile(MangaPage page) async {
    await DefaultCacheManager().getSingleFile(
      page.imageUrl,
      key: mangaImageCacheKey(page.imageUrl, page.headers),
      headers: mangaImageRequestHeaders(page.headers),
    );
  }

  /// Look ahead from the end of the visible spread, alternated with the
  /// nearest earlier pages. At most one background transfer is in flight.
  void update(
    List<MangaPage> pages, {
    required int firstVisible,
    required int lastVisible,
    required int distance,
  }) {
    if (_disposed) return;
    if (!identical(_pages, pages)) _ready.clear();
    _pages = pages;
    final window = distance.clamp(0, 20);
    final wanted = <int>[];
    for (var step = 1; step <= window; step++) {
      final forward = lastVisible + step;
      final backward = firstVisible - step;
      if (forward < pages.length) wanted.add(forward);
      if (backward >= 0) wanted.add(backward);
    }
    _wanted = wanted;
    _wantedVersion++;
    // Do not prefetch the visible spread, but keep completed work while a
    // warmed page passes through it. Otherwise that page is treated as cold
    // again as soon as it moves behind the next spread.
    _readyStart = window == 0
        ? 0
        : (firstVisible - window).clamp(0, pages.length).toInt();
    _readyEnd = window == 0
        ? 0
        : (lastVisible + window + 1).clamp(0, pages.length).toInt();
    _ready.removeWhere((index) => !_retains(index));
    if (!_running && _wanted.isNotEmpty) _drain();
  }

  bool _retains(int index) => index >= _readyStart && index < _readyEnd;

  Future<void> _drain() async {
    _running = true;
    try {
      var version = _wantedVersion;
      var cursor = 0;
      while (!_disposed) {
        if (version != _wantedVersion) {
          version = _wantedVersion;
          cursor = 0;
        }
        // Finished entries remain ready until update changes the window.
        // Continue through this version instead of rescanning its prefix.
        while (cursor < _wanted.length && _ready.contains(_wanted[cursor])) {
          cursor++;
        }
        if (cursor == _wanted.length) return;
        final pageIndex = _wanted[cursor++];
        final pages = _pages;
        final page = pages[pageIndex];
        final scheme = Uri.tryParse(page.imageUrl)?.scheme;
        if (scheme == 'http' || scheme == 'https') {
          try {
            await _fetch(page);
          } catch (_) {
            // A speculative miss must never prevent the real page from
            // loading (or retrying) through the visible reader.
          }
        }
        if (!_disposed && identical(_pages, pages) && _retains(pageIndex)) {
          _ready.add(pageIndex);
        }
      }
    } finally {
      _running = false;
    }
  }

  void dispose() {
    _disposed = true;
    _wanted = const [];
    _pages = const [];
    _ready.clear();
  }
}
