import 'dart:io' as io;
import 'dart:typed_data';

import 'package:file/file.dart' as fs;
import 'package:file/local.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart' as cache;
import 'package:path_provider/path_provider.dart';

import 'local_file_io.dart';

// FileImage, CachedNetworkImage and CacheStore all issue ordinary async
// filesystem reads. Those use the same service pool as DNS. Keep that cheap
// path when responsive; retry only a delayed read on a local worker. Never
// race a write, an eviction, or a remote request against a second operation.
const _readBudget = Duration(milliseconds: 120);
const _disk = LocalFileSystem();

/// Install before the first image request, preserving both indexes, cache keys,
/// expiry, download queues and non-IO (web or test) backends.
void enableLocalArtworkReads(cache.CacheManager manager) {
  final files = manager.store.fileSystem;
  if (files is cache.IOFileSystem) {
    manager.store.fileSystem = _ArtworkCacheFiles(
      files,
      manager.config.cacheKey,
    );
  }
}

final class _ArtworkCacheFiles implements cache.FileSystem {
  _ArtworkCacheFiles(this.source, this.key);

  final cache.IOFileSystem source;
  final String key;

  @override
  Future<fs.File> createFile(String name) async {
    // IOFileSystem checks the directory even on a memory-index hit.
    final file = await source
        .createFile(name)
        .timeout(
          _readBudget,
          onTimeout: () async {
            final base = await getTemporaryDirectory();
            final dir = _disk.directory(base.path).childDirectory(key);
            await _ensureCacheDirectory(dir.path);
            return dir.childFile(name);
          },
        );
    return _CachedArtworkFile(file);
  }
}

Future<void> _ensureCacheDirectory(String path) =>
    runLocalFileIo(() => io.Directory(path).createSync(recursive: true));

final class _CachedArtworkFile
    extends fs.ForwardingFileSystemEntity<fs.File, io.File>
    with fs.ForwardingFile {
  _CachedArtworkFile(this.delegate);

  @override
  final io.File delegate;

  @override
  fs.FileSystem get fileSystem => _disk;

  @override
  fs.File wrapFile(io.File delegate) => _CachedArtworkFile(delegate);

  @override
  fs.Directory wrapDirectory(io.Directory delegate) =>
      _disk.directory(delegate);

  @override
  fs.Link wrapLink(io.Link delegate) => _disk.link(delegate);

  @override
  Future<bool> exists() => delegate.exists().timeout(
    _readBudget,
    onTimeout: () => runLocalFileIo(io.File(path).existsSync),
  );

  @override
  Future<int> length() => delegate.length().timeout(
    _readBudget,
    onTimeout: () => runLocalFileIo(io.File(path).lengthSync),
  );

  @override
  Future<Uint8List> readAsBytes() => delegate.readAsBytes().timeout(
    _readBudget,
    onTimeout: () => runLocalFileIo(io.File(path).readAsBytesSync),
  );
}
