import 'dart:io';

import 'package:path/path.dart' as p;

/// Only explicit cache files and app-owned directories, never the OS temp root.
/// In particular Windows exposes a shared temp directory containing other apps.
class ScopedCacheFiles {
  ScopedCacheFiles({
    required this.trackedFiles,
    required this.trackedDirectories,
    required this.ownedDirectories,
  });

  final List<File> trackedFiles;
  final List<Directory> trackedDirectories;
  final List<Directory> ownedDirectories;

  Future<List<File>> _files() async {
    final files = <String, File>{};
    for (final directory in [...trackedDirectories, ...ownedDirectories]) {
      if (await FileSystemEntity.type(directory.path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw FileSystemException(
          'Refusing symbolic-link cache directory',
          directory.path,
        );
      }
    }
    final canonicalParents = <String, String>{};
    for (final directory in trackedDirectories) {
      final absolutePath = directory.absolute.path;
      try {
        canonicalParents[absolutePath] = await directory.resolveSymbolicLinks();
      } on FileSystemException {
        canonicalParents[absolutePath] = absolutePath;
      }
    }
    for (final file in trackedFiles) {
      final expectedParent = canonicalParents[file.parent.absolute.path];
      if (expectedParent == null) {
        throw FileSystemException(
          'Cache file is outside its managed directory',
          file.path,
        );
      }
      if (await FileSystemEntity.type(file.path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw FileSystemException(
          'Refusing symbolic-link cache file',
          file.path,
        );
      }
      if (await FileSystemEntity.type(file.path, followLinks: false) ==
          FileSystemEntityType.file) {
        try {
          final resolved = await file.resolveSymbolicLinks();
          final expected = p.join(expectedParent, p.basename(file.path));
          if (resolved != expected) {
            throw FileSystemException(
              'Cache file resolves outside its managed path',
              file.path,
            );
          }
          files[file.absolute.path] = file;
        } on PathNotFoundException {
          // Normal expiry may remove a file after the type check.
        }
      }
    }
    for (final directory in ownedDirectories) {
      if (await FileSystemEntity.type(directory.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        continue;
      }
      await for (final entity in directory.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File) files[entity.absolute.path] = entity;
      }
    }
    return files.values.toList();
  }

  Future<int> bytes() async {
    final files = await _files();
    var total = 0;
    const batchSize = 8;
    for (var start = 0; start < files.length; start += batchSize) {
      final end = (start + batchSize).clamp(0, files.length);
      final batch = await Future.wait([
        for (var index = start; index < end; index++) _measure(files[index]),
      ]);
      // Surface the first error in directory encounter order even if reads
      // complete out of order. Cache expiry continues to contribute zero.
      for (final (length, error, stackTrace) in batch) {
        if (error != null) Error.throwWithStackTrace(error, stackTrace!);
        total += length;
      }
    }
    return total;
  }

  Future<(int, Object?, StackTrace?)> _measure(File file) async {
    try {
      return (await file.length(), null, null);
    } on PathNotFoundException {
      return (0, null, null);
    } catch (error, stackTrace) {
      return (0, error, stackTrace);
    }
  }

  Future<void> clear() async {
    Object? failure;
    for (final file in await _files()) {
      try {
        await file.delete();
      } on PathNotFoundException {
        // Already removed by cache expiry or another clear.
      } on FileSystemException catch (error) {
        failure ??= error;
      }
    }
    // Keep directories and all links intact. Report partial failure, not success.
    if (failure != null) throw failure;
  }
}
