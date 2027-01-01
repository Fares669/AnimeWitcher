// Adapted from Mangayomi's ChapterCache (Apache-2.0).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/domain/entity/manga.dart';
import '../../../core/utils/local_file_io.dart';

class MangaReaderPageCache {
  MangaReaderPageCache({
    Directory? cacheDirectory,
    void Function(int bytes)? debugOnWorkerStagingBytes,
  }) : _customCacheDirectory = cacheDirectory,
       _debugOnWorkerStagingBytes = debugOnWorkerStagingBytes;

  static const String cacheFolderName = 'manga_reader_chapter_cache';
  static const int maxCacheSizeBytes = 100 * 1024 * 1024;

  final Directory? _customCacheDirectory;
  final void Function(int bytes)? _debugOnWorkerStagingBytes;
  Future<Directory>? _temporaryCacheDirectory;
  _PageCacheMaintenance? _lastMaintenance;
  static int _temporaryFileId = 0;

  // Repeated visits and preloads of neighbouring chapters reuse only the
  // filename digest. Directory existence and content are still read afresh.
  final _recentFileNames =
      List<({String manga, String chapter, String url, String name})?>.filled(
        8,
        null,
      );

  static const _largeCacheBytes = 256 * 1024;
  // The hint selects an execution lane, not a cached result. Every get
  // reads the current file and checks its actual size and expiration.
  final _recentReadable =
      List<({String path, bool large})?>.filled(8, null);

  Future<Directory> _directory() async {
    final custom = _customCacheDirectory;
    if (custom != null) {
      if (!await custom.exists()) await custom.create(recursive: true);
      return custom;
    }
    // The app's temp path is stable while this controller is alive. Share
    // resolution, but recheck the directory on each use because cache
    // clearing may remove it (and don't cache a transient failure).
    final pending = _temporaryCacheDirectory ??= _resolveCacheDirectory();
    try {
      final directory = await pending;
      if (!await directory.exists()) await directory.create(recursive: true);
      return directory;
    } catch (_) {
      if (identical(_temporaryCacheDirectory, pending)) {
        _temporaryCacheDirectory = null;
      }
      rethrow;
    }
  }

  Future<Directory> _resolveCacheDirectory() async {
    final root = await getTemporaryDirectory();
    return Directory(p.join(root.path, cacheFolderName));
  }

  int _slot(MangaChapter chapter) =>
      (chapter.id.hashCode ^ chapter.url.hashCode) & 7;

  String _fileName(String mangaId, MangaChapter chapter) {
    // Older URL-only entries cannot prove which chapter they contain when
    // two catalogue rows share a URL. Ignore them and let the normal size
    // limit evict them; this is only a disposable page-list cache.
    final slot = _slot(chapter);
    final prior = _recentFileNames[slot];
    if (prior != null &&
        prior.manga == mangaId &&
        prior.chapter == chapter.id &&
        prior.url == chapter.url) {
      return prior.name;
    }
    final key = jsonEncode([mangaId.trim(), chapter.id, chapter.url]);
    final hash = md5.convert(utf8.encode(key)).toString();
    final name = '$hash.json';
    _recentFileNames[slot] = (
      manga: mangaId,
      chapter: chapter.id,
      url: chapter.url,
      name: name,
    );
    return name;
  }

  Future<File> _file(String mangaId, MangaChapter chapter) async {
    final directory = await _directory();
    return File(p.join(directory.path, _fileName(mangaId, chapter)));
  }

  Future<List<MangaPage>?> get(String mangaId, MangaChapter chapter) async {
    final slot = _slot(chapter);
    String? attemptedPath;
    try {
      final file = await _file(mangaId, chapter);
      attemptedPath = file.path;
      final known = _recentReadable[slot];
      var useWorker = known != null && known.path == attemptedPath && known.large;
      if (known?.path != attemptedPath) {
        if (IOOverrides.current != null) {
          // Preserve the caller's filesystem and original probe semantics.
          if (!await file.exists()) return null;
        } else {
          // The cold path already probes the file. Ask for its length
          // instead of presence so even a first large read uses bounded
          // worker staging. This is a lane hint, never cached content.
          try {
            useWorker = await file.length() >= _largeCacheBytes;
          } on FileSystemException {
            return null;
          }
        }
      }
      if (useWorker) {
        // Read and decode directly on the existing worker lane. Do not
        // allocate raw bytes on the reader isolate, then copy them into
        // TransferableTypedData, merely to deliver this same local file.
        final result = await _readLargeCachedPageFile(file.path);
        _debugOnWorkerStagingBytes?.call(result.stagingBytes);
        _recentReadable[slot] = (
          path: file.path,
          large: result.byteCount >= _largeCacheBytes,
        );
        return result.pages;
      }
      final bytes = await file.readAsBytes();
      final large = bytes.length >= _largeCacheBytes;
      _recentReadable[slot] = (path: file.path, large: large);
      if (!large) {
        return _decodeCachedPages(utf8.decode(bytes));
      }
      final transfer = TransferableTypedData.fromList([bytes]);
      return await _decodeLargeCachedPageBytes(transfer);
    } catch (_) {
      if (attemptedPath != null &&
          _recentReadable[slot]?.path == attemptedPath) {
        _recentReadable[slot] = null;
      }
      return null;
    }
  }

  Future<void> put(
    String mangaId,
    MangaChapter chapter,
    List<MangaPage> pages,
  ) async {
    if (pages.isEmpty || pages.every((page) => page.imageUrl.trim().isEmpty)) {
      return;
    }
    try {
      final file = await _file(mangaId, chapter);
      final maintenance = _lastMaintenance = _PageCacheMaintenance.forFile(
        file,
      );
      await maintenance.mutate(file.path, () async {
        final stamp = DateTime.now();
        final id = _temporaryFileId++;
        final temp = File(
          '${file.path}.$pid.${stamp.microsecondsSinceEpoch}.$id.tmp',
        );
        try {
          final int byteCount;
          if (_needsEncodingWorker(pages)) {
            byteCount = await _writeLargeCachePages(
              temp.path,
              stamp.millisecondsSinceEpoch,
              chapter.url,
              pages,
            );
          } else {
            final bytes = _encodeCachePages(
              stamp.millisecondsSinceEpoch,
              chapter.url,
              pages,
            );
            byteCount = bytes.length;
            await temp.writeAsBytes(bytes, flush: true);
          }
          // The published name is never a partially written JSON file.
          await temp.rename(file.path);
          final slot = _slot(chapter);
          final large = byteCount >= _largeCacheBytes;
          // A successful large publication already establishes its size.
          // Keep the existing cold small-file behavior.
          if (large || _recentReadable[slot]?.path == file.path) {
            _recentReadable[slot] = (path: file.path, large: large);
          }
        } catch (_) {
          try {
            await temp.delete();
          } catch (_) {}
          rethrow;
        }
      }, requestTrim: true);
    } catch (_) {}
  }

  Future<void> remove(String mangaId, MangaChapter chapter) async {
    try {
      final file = await _file(mangaId, chapter);
      final maintenance = _lastMaintenance = _PageCacheMaintenance.forFile(
        file,
      );
      await maintenance.mutate(file.path, () async {
        if (await file.exists()) await file.delete();
      });
    } catch (_) {}
  }

  /// Used for explicit shutdown. Chapter loads wait only for publication.
  Future<void> waitForMaintenance() async {
    await _lastMaintenance?.settled;
  }
}

typedef _CacheEntry = ({
  String path,
  int size,
  DateTime modified,
  DateTime changed,
});
typedef _CacheTrimPlan = ({int totalBytes, List<_CacheEntry> entries});

// Instances sharing a directory share one scan, including adjacent chapter
// preloads. A write during a scan invalidates that snapshot and requests one
// follow-up; it does not create a worker per chapter or wait for the scan.
final class _PageCacheMaintenance {
  _PageCacheMaintenance(this.path);

  static final _active = <String, _PageCacheMaintenance>{};
  final String path;
  final _mutations = <String, Future<void>>{};
  bool _dirty = false;
  Future<void>? _trim;
  Future<void>? _eviction;
  final _settled = Completer<void>();

  static _PageCacheMaintenance forFile(File file) {
    final path = p.normalize(p.absolute(file.parent.path));
    return _active.putIfAbsent(path, () => _PageCacheMaintenance(path));
  }

  Future<void> get settled => _settled.future;

  Future<void> mutate(
    String filePath,
    Future<void> Function() operation, {
    bool requestTrim = false,
  }) async {
    final key = p.normalize(p.absolute(filePath));
    if (_trim != null) _dirty = true;
    final predecessor = _mutations[key];
    final eviction = _eviction;
    final tracked = Completer<void>();
    _mutations[key] = tracked.future;
    try {
      if (predecessor != null) await predecessor;
      if (eviction != null) await eviction;
      await operation();
      if (requestTrim) _dirty = true;
    } finally {
      tracked.complete();
      if (identical(_mutations[key], tracked.future)) {
        unawaited(_mutations.remove(key));
      }
      _schedule();
    }
  }

  void _schedule() {
    if (_trim != null || _mutations.isNotEmpty) return;
    if (!_dirty) {
      _active.remove(path);
      _settled.complete();
      return;
    }
    _dirty = false;
    _trim = _trimIfNeeded(path).whenComplete(() {
      _trim = null;
      _schedule();
    });
  }

  Future<void> _trimIfNeeded(String directoryPath) async {
    try {
      // Only the path is sent to the worker. The old list/stat loop must not
      // block drawing, nor make successful puts wait for maintenance.
      final plan = await _scanReaderCache(directoryPath);
      if (plan == null || _dirty || _mutations.isNotEmpty) return;
      // New mutations wait only while victims are being removed (most scans
      // have none). Old snapshots cannot delete an in-app replacement.
      final eviction = _deleteCacheEntries(plan);
      _eviction = eviction;
      try {
        await eviction;
      } finally {
        _eviction = null;
      }
    } catch (_) {}
  }
}

Future<_CacheTrimPlan?> _scanReaderCache(String path) => runLocalFileIo(() {
  final entries = <_CacheEntry>[];
  var total = 0;
  for (final entity in Directory(path).listSync(followLinks: false)) {
    if (entity is! File || !entity.path.endsWith('.json')) continue;
    final stat = entity.statSync();
    if (stat.type != FileSystemEntityType.file) continue;
    total += stat.size;
    entries.add((
      path: entity.path,
      size: stat.size,
      modified: stat.modified,
      changed: stat.changed,
    ));
  }
  if (total <= MangaReaderPageCache.maxCacheSizeBytes) return null;
  entries.sort((a, b) => a.modified.compareTo(b.modified));
  return (totalBytes: total, entries: entries);
});

Future<void> _deleteCacheEntries(_CacheTrimPlan plan) => runLocalFileIo(() {
  var total = plan.totalBytes;
  for (final entry in plan.entries) {
    if (total <= MangaReaderPageCache.maxCacheSizeBytes) break;
    final file = File(entry.path);
    try {
      final type = FileSystemEntity.typeSync(entry.path, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        total -= entry.size;
        continue;
      }
      // Settings-level cache clearing bypasses the coordinator. Stop instead
      // of pruning a recreated or linked entry using an obsolete snapshot.
      if (type != FileSystemEntityType.file) return;
      final stat = file.statSync();
      if (stat.size != entry.size ||
          stat.modified != entry.modified ||
          stat.changed != entry.changed) {
        return;
      }
      file.deleteSync();
      total -= entry.size;
    } catch (_) {
      // Best effort: a locked old file does not block pruning the next one.
    }
  }
});

bool _needsEncodingWorker(List<MangaPage> pages) {
  if (pages.length >= 512) return true;
  var text = 0;
  for (final page in pages) {
    text += page.imageUrl.length;
    for (final header in page.headers.entries) {
      text += header.key.length + header.value.length;
    }
    if (text >= 256 * 1024) return true;
  }
  return false;
}

Map<String, Object?> _cachePageObject(
  int stamp,
  String url,
  List<MangaPage> pages,
) => {'timestamp': stamp, 'chapterUrl': url, 'pages': pages};

List<int> _encodeCachePages(int stamp, String url, List<MangaPage> pages) =>
    JsonUtf8Encoder(
      null,
      _encodeMangaPage,
    ).convert(_cachePageObject(stamp, url, pages));

// The encoder pushes bounded chunks straight to the worker-owned file.
// Atomic replacement and maintenance remain on the serialized caller path.
Future<int> _writeLargeCachePages(
  String path,
  int stamp,
  String url,
  List<MangaPage> pages,
) => runLocalFileIo(() {
  final output = File(path).openSync(mode: FileMode.write);
  try {
    final sink = _CacheFileSink(output);
    final encoder = JsonUtf8Encoder(
      null,
      _encodeMangaPage,
      64 * 1024,
    ).startChunkedConversion(sink);
    encoder
      ..add(_cachePageObject(stamp, url, pages))
      ..close();
    output.flushSync();
    return sink.byteCount;
  } finally {
    output.closeSync();
  }
});

final class _CacheFileSink implements Sink<List<int>> {
  _CacheFileSink(this.file);
  final RandomAccessFile file;
  int byteCount = 0;

  @override
  void add(List<int> chunk) {
    file.writeFromSync(chunk);
    byteCount += chunk.length;
  }

  @override
  void close() {} // The caller flushes and closes the opened file.
}

Map<String, Object?> _encodeMangaPage(Object? value) {
  final page = value as MangaPage;
  return <String, Object?>{
    'index': page.index,
    'imageUrl': page.imageUrl,
    if (page.headers.isNotEmpty) 'headers': page.headers,
  };
}

List<MangaPage>? _decodeCachedPages(String json) =>
    _decodeCachedPageObject(jsonDecode(json));

List<MangaPage>? _decodeCachedPageObject(Object? decoded) {
  if (decoded is! Map) return null;
  final savedAt = decoded['timestamp'];
  if (savedAt is! int ||
      DateTime.now().millisecondsSinceEpoch - savedAt >
          const Duration(minutes: 5).inMilliseconds) {
    return null;
  }
  final rawPages = decoded['pages'];
  if (rawPages is! List || rawPages.isEmpty) return null;

  final pages = <MangaPage>[];
  for (final raw in rawPages) {
    if (raw is! Map) continue;
    final imageUrl = raw['imageUrl']?.toString().trim() ?? '';
    if (imageUrl.isEmpty) continue;
    final headersRaw = raw['headers'];
    final headers = headersRaw is Map && headersRaw.isNotEmpty
        ? <String, String>{
            for (final entry in headersRaw.entries)
              entry.key.toString(): entry.value.toString(),
          }
        : const <String, String>{};
    pages.add(
      MangaPage(
        index: raw['index'] is num
            ? (raw['index'] as num).toInt()
            : pages.length,
        imageUrl: imageUrl,
        headers: headers,
      ),
    );
  }
  return pages.isEmpty ? null : List<MangaPage>.unmodifiable(pages);
}

// Only the transferred bytes cross to the worker; UTF-8 conversion and
// JSON parsing both stay off the reader isolate for large entries.
Future<List<MangaPage>?> _decodeLargeCachedPageBytes(
  TransferableTypedData bytes,
) => runLocalFileIo(
  () => _decodeCachedPages(utf8.decode(bytes.materialize().asUint8List())),
);

// The path is the same hashed cache filename as the normal read, not a
// provider URL or a retained parsed result. The worker opens it afresh.
Future<({int byteCount, int stagingBytes, List<MangaPage>? pages})>
_readLargeCachedPageFile(String path) => runLocalFileIo(() {
  final file = File(path).openSync();
  try {
    // The JSON/UTF-8 decoders consume chunks synchronously, retaining their
    // partial token/codepoint state between calls. Keep one raw input
    // staging buffer rather than a full encoded file and decoded string.
    final buffer = Uint8List(64 * 1024);
    final decoded = _CacheJsonSink();
    final decoder = utf8.decoder.startChunkedConversion(
      json.decoder.startChunkedConversion(decoded),
    );
    var byteCount = 0;
    while (true) {
      final count = file.readIntoSync(buffer);
      if (count == 0) break;
      byteCount += count;
      decoder.addSlice(buffer, 0, count, false);
    }
    // Strict decoder close rejects incomplete UTF-8 and malformed JSON.
    decoder.close();
    return (
      byteCount: byteCount,
      stagingBytes: buffer.lengthInBytes,
      pages: _decodeCachedPageObject(decoded.value),
    );
  } finally {
    file.closeSync();
  }
});

final class _CacheJsonSink implements Sink<dynamic> {
  Object? value;

  @override
  void add(dynamic data) => value = data;

  @override
  void close() {}
}
