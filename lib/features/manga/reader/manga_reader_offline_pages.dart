import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/domain/entity/manga.dart';
import '../../../core/services/download_v2/manga_chapter_manifest_v2.dart';

/// Resolve an offline chapter completely before exposing any of its pages.
Future<List<MangaPage>> validateOfflineMangaReaderPages(
  Directory directory,
  MangaChapterManifestV2 manifest, {
  bool Function()? shouldAbort,
}) async {
  if (!manifest.isComplete ||
      manifest.pageCount <= 0 ||
      shouldAbort?.call() == true) {
    return const <MangaPage>[];
  }

  // Keep directory order within each prefix, including alternate extensions.
  // Looking up exact prefixes avoids rescanning all filenames for every page,
  // without retaining paths or integrity decisions across opens.
  final filesByPrefix = <String, Object>{};
  await for (final entity in directory.list(followLinks: false)) {
    if (shouldAbort?.call() == true) return const <MangaPage>[];
    if (entity is! File) continue;
    final name = p.basename(entity.path);
    if (name == MangaChapterManifestV2.fileName || name.endsWith('.tmp')) {
      continue;
    }
    final separator = name.indexOf('.');
    if (separator < 4) continue;
    final prefix = name.substring(0, separator);
    final existing = filesByPrefix[prefix];
    if (existing == null) {
      filesByPrefix[prefix] = entity;
    } else if (existing is File) {
      filesByPrefix[prefix] = <File>[existing, entity];
    } else {
      (existing as List<File>).add(entity);
    }
  }

  Future<File?> validatePage(int index) async {
    final prefix = (index + 1).toString().padLeft(4, '0');
    final candidates = filesByPrefix[prefix];
    if (candidates is File) {
      return await _OfflineValidationGate.check(
            manifest,
            index,
            candidates,
            shouldAbort: shouldAbort,
          )
          ? candidates
          : null;
    }
    // Duplicate extensions still run serially in exact directory order.
    if (candidates is List<File>) {
      for (final file in candidates) {
        if (shouldAbort?.call() == true) return null;
        if (await _OfflineValidationGate.check(
          manifest,
          index,
          file,
          shouldAbort: shouldAbort,
        )) {
          return file;
        }
      }
    }
    return null;
  }

  final pages = <MangaPage>[];
  for (
    var start = 0;
    start < manifest.pageCount;
    start += _OfflineValidationGate.capacity
  ) {
    if (shouldAbort?.call() == true) return const <MangaPage>[];
    final end = (start + _OfflineValidationGate.capacity).clamp(
      0,
      manifest.pageCount,
    );
    final checked = await Future.wait([
      for (var index = start; index < end; index++) validatePage(index),
    ]);
    if (shouldAbort?.call() == true) return const <MangaPage>[];
    for (var index = start; index < end; index++) {
      final file = checked[index - start];
      if (file == null) return const <MangaPage>[];
      pages.add(MangaPage(index: index, imageUrl: file.uri.toString()));
    }
  }
  return pages;
}

// The manifest reads bounded 64 KiB pieces. Use a single shared permit
// pool so preloading adjacent chapters cannot multiply the number of open
// validation handles or in-flight chunks.
abstract final class _OfflineValidationGate {
  static const capacity = 4;
  static int _used = 0;
  static final _waiters = Queue<Completer<void>>();

  static Future<bool> check(
    MangaChapterManifestV2 manifest,
    int index,
    File file, {
    bool Function()? shouldAbort,
  }) async {
    if (shouldAbort?.call() == true) return false;
    if (_used < capacity) {
      _used++;
    } else {
      final next = Completer<void>();
      _waiters.add(next);
      await next.future;
    }
    try {
      // A queued reader may have closed before it got its slot. Hand the
      // permit to the next waiter without opening or reading an obsolete page.
      if (shouldAbort?.call() == true) return false;
      return await manifest.isPageValid(index, file);
    } finally {
      if (_waiters.isEmpty) {
        _used--;
      } else {
        _waiters.removeFirst().complete();
      }
    }
  }
}
