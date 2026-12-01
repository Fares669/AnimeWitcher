import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

// Only one long chapter uses the isolated filesystem pass at a time. Other
// chapters keep the ordinary per-file asynchronous path.
bool _mangaLengthWorkerBusy = false;

/// Read live lengths after the selected pages have been validated. Keep the
/// same file order, recheck every path rather than caching the digest read's
/// length, and propagate the first filesystem error to the caller.
Future<int> sumVerifiedMangaPageLengthsV2(Iterable<File> pages) async {
  const batchSize = 64;
  if (pages.length < 16 ||
      _mangaLengthWorkerBusy ||
      IOOverrides.current != null) {
    var bytes = 0;
    for (final page in pages) {
      bytes += await page.length();
    }
    return bytes;
  }

  _mangaLengthWorkerBusy = true;
  try {
    var bytes = 0;
    final paths = <String>[];
    for (final page in pages) {
      paths.add(page.path);
      if (paths.length == batchSize) {
        bytes += await _measureMangaLengthBatch(paths);
        paths.clear();
      }
    }
    if (paths.isNotEmpty) bytes += await _measureMangaLengthBatch(paths);
    return bytes;
  } finally {
    _mangaLengthWorkerBusy = false;
  }
}

Future<int> _measureMangaLengthBatch(List<String> paths) async {
  try {
    return await Isolate.run(() {
      var bytes = 0;
      for (final path in paths) {
        bytes += File(path).lengthSync();
      }
      return bytes;
    });
  } on IsolateSpawnException {
    var bytes = 0;
    for (final path in paths) {
      bytes += await File(path).length();
    }
    return bytes;
  }
}

/// Supported image signature only; decoding remains the reader's job.
Future<bool> isMangaPageImageV2(File file) async {
  RandomAccessFile? input;
  try {
    input = await file.open();
    final header = await input.read(64);
    return isMangaPageImageHeaderV2(header);
  } on FileSystemException {
    return false;
  } finally {
    await input?.close();
  }
}

/// Inspect and hash a completed page from one open file. A missing or empty
/// path has zero bytes; a readable non-image has bytes but no digest.
Future<({int bytes, String? digest})> inspectCompletedMangaPageV2(
  File file, {
  bool offloadLarge = false,
}) async {
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file || stat.size <= 0) {
    return (bytes: 0, digest: null);
  }

  if (offloadLarge &&
      stat.size >= 4 * 1024 * 1024 &&
      !_largePageCheckInFlight) {
    _largePageCheckInFlight = true;
    try {
      final path = file.path;
      final size = stat.size;
      return await Isolate.run(() => _inspectLargeMangaPage(path, size));
    } on IsolateSpawnException {
      // A worker startup failure is not grounds to reject downloaded bytes.
    } finally {
      _largePageCheckInFlight = false;
    }
  }

  RandomAccessFile? input;
  try {
    final List<int> header;
    try {
      input = await file.open();
      header = await input.read(64);
    } on FileSystemException {
      return (bytes: stat.size, digest: null);
    }
    if (!isMangaPageImageHeaderV2(header)) {
      return (bytes: stat.size, digest: null);
    }
    final inspection = await _readPageDigest(input, header);
    if (inspection.bytes != stat.size) {
      throw FileSystemException(
        'Manga page changed during validation',
        file.path,
      );
    }
    return (bytes: inspection.bytes, digest: inspection.digest.toString());
  } finally {
    await input?.close();
  }
}

// One large page at a time; small pages and concurrent chapters retain the
// existing asynchronous path rather than allocating additional worker heaps.
var _largePageCheckInFlight = false;

({int bytes, String? digest}) _inspectLargeMangaPage(String path, int size) {
  RandomAccessFile? input;
  try {
    final List<int> header;
    try {
      input = File(path).openSync();
      header = input.readSync(64);
    } on FileSystemException {
      return (bytes: size, digest: null);
    }
    if (!isMangaPageImageHeaderV2(header)) {
      return (bytes: size, digest: null);
    }
    final result = _PageDigestSink();
    final hash = sha256.startChunkedConversion(result)..add(header);
    final buffer = Uint8List(64 * 1024);
    var bytes = header.length;
    while (true) {
      final count = input.readIntoSync(buffer);
      if (count == 0) break;
      bytes += count;
      hash.addSlice(buffer, 0, count, false);
    }
    hash.close();
    if (bytes != size) {
      throw FileSystemException('Manga page changed during validation', path);
    }
    return (bytes: bytes, digest: result.result.toString());
  } finally {
    input?.closeSync();
  }
}

Future<({int bytes, Digest digest})> _readPageDigest(
  RandomAccessFile input,
  List<int> header,
) async {
  final result = _PageDigestSink();
  final hash = sha256.startChunkedConversion(result)..add(header);
  var bytes = header.length;
  while (true) {
    final block = await input.read(64 * 1024);
    if (block.isEmpty) break;
    bytes += block.length;
    hash.add(block);
  }
  hash.close();
  return (bytes: bytes, digest: result.result);
}

/// Verify the stored lowercase hexadecimal digest without allocating a new
/// hexadecimal string for every existing page.
bool _matchesStoredPageDigest(Digest computed, String expected) {
  final bytes = computed.bytes;
  if (expected.length != bytes.length * 2) return false;
  const hex = '0123456789abcdef';
  for (var index = 0; index < bytes.length; index++) {
    final byte = bytes[index];
    if (expected.codeUnitAt(index * 2) != hex.codeUnitAt(byte >> 4) ||
        expected.codeUnitAt(index * 2 + 1) != hex.codeUnitAt(byte & 15)) {
      return false;
    }
  }
  return true;
}

/// Tests a bounded header without decoding or reopening the image.
bool isMangaPageImageHeaderV2(List<int> header) {
  bool matches(int offset, List<int> bytes) {
    if (offset + bytes.length > header.length) return false;
    for (var index = 0; index < bytes.length; index++) {
      if (header[offset + index] != bytes[index]) return false;
    }
    return true;
  }

  if (header.isEmpty) return false;
  final matchesCommonImage = switch (header.first) {
    0xff => matches(0, const <int>[0xff, 0xd8, 0xff]),
    0x89 => matches(
      0,
      const <int>[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
    ),
    71 =>
      matches(0, const <int>[71, 73, 70, 56, 55, 97]) ||
          matches(0, const <int>[71, 73, 70, 56, 57, 97]),
    82 =>
      matches(0, const <int>[82, 73, 70, 70]) &&
          matches(8, const <int>[87, 69, 66, 80]),
    _ => false,
  };
  if (matchesCommonImage) return true;
  if (header.length < 16 || !matches(4, const <int>[102, 116, 121, 112])) {
    return false;
  }

  var boxSize =
      (header[0] << 24) | (header[1] << 16) | (header[2] << 8) | header[3];
  var majorOffset = 8;
  if (boxSize == 1) {
    if (header.length < 24) return false;
    boxSize = 0;
    for (var index = 8; index < 16; index++) {
      boxSize = (boxSize << 8) | header[index];
    }
    if (boxSize < 24) return false;
    majorOffset = 16;
  }
  final headerEnd = boxSize == 0 || boxSize > header.length
      ? header.length
      : boxSize;
  if (headerEnd < majorOffset + 8) return false;
  bool avifBrand(int offset) =>
      matches(offset, const <int>[97, 118, 105, 102]) ||
      matches(offset, const <int>[97, 118, 105, 115]);
  if (avifBrand(majorOffset)) return true;
  for (var offset = majorOffset + 8; offset + 4 <= headerEnd; offset += 4) {
    if (avifBrand(offset)) return true;
  }
  return false;
}

bool _isManifestSha256(String value) {
  if (value.length != 64) return false;
  for (var index = 0; index < 64; index++) {
    final code = value.codeUnitAt(index);
    // Each interval has a nonnegative mask only for members. At least one
    // interval must contain this unit: ASCII '0'–'9' or lowercase 'a'–'f'.
    final digits = (code - 48) | (57 - code);
    final lowerHex = (code - 97) | (102 - code);
    // Test the sign bit explicitly, including on Dart's web bitwise backend.
    if ((digits & lowerHex & 0x80000000) != 0) return false;
  }
  return true;
}

final class _PageDigestSink implements Sink<Digest> {
  late Digest result;

  @override
  void add(Digest digest) => result = digest;

  @override
  void close() {}
}

// Consecutive page publications serialize the same numeric keys repeatedly.
final _manifestPageKeyCache = List<String?>.filled(256, null);

Map<String, String> _manifestDigestsToJson(Map<int, String> pageDigests) {
  final encoded = <String, String>{};
  pageDigests.forEach((index, digest) {
    final key = index >= 0 && index < _manifestPageKeyCache.length
        ? (_manifestPageKeyCache[index] ??= index.toString())
        : index.toString();
    encoded[key] = digest;
  });
  return encoded;
}

// Single-connection chapters and resumed canonical manifests usually record
// a sorted prefix. Keep canonical output for out-of-order page arrivals.
List<int> _completedIndexesToJson(Set<int> completedIndexes) {
  final indexes = completedIndexes.toList();
  for (var index = 1; index < indexes.length; index++) {
    if (indexes[index - 1] > indexes[index]) {
      indexes.sort();
      break;
    }
  }
  return indexes;
}

/// Durable chapter-level checkpoint. Page URLs stay outside this file because
/// they are transport metadata and may rotate between launches.
final class MangaChapterManifestV2 {
  const MangaChapterManifestV2({
    required this.version,
    required this.mangaId,
    required this.chapterId,
    required this.pageCount,
    required this.completedIndexes,
    required this.isComplete,
    this.pageDigests = const <int, String>{},
  });

  static const int currentVersion = 1;
  static const String fileName = 'manifest.json';

  final int version;
  final String mangaId;
  final String chapterId;
  final int pageCount;
  final Set<int> completedIndexes;
  final bool isComplete;
  final Map<int, String> pageDigests;

  static Future<String> pageDigest(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  Future<bool> isPageValid(int index, File file) async {
    try {
      final expected = pageDigests[index];
      // Legacy checkpoints have no hash; retain existing offline chapters.
      if (expected == null) {
        final stat = await file.stat();
        return stat.type == FileSystemEntityType.file && stat.size > 0;
      }
      final before = await file.stat();
      if (before.type != FileSystemEntityType.file || before.size <= 0) {
        return false;
      }
      // Check the signature and hash the original bytes on the same handle.
      // Opening the path again can pair a header with a different file and
      // needlessly rereads the bytes already inspected.
      final input = await file.open();
      try {
        final header = await input.read(64);
        if (!isMangaPageImageHeaderV2(header)) return false;
        final computed = (await _readPageDigest(input, header)).digest;
        if (!_matchesStoredPageDigest(computed, expected)) return false;
      } finally {
        await input.close();
      }
      // A handle can outlive its path. Recheck the path for deletion or
      // metadata changes while the file was being verified.
      final after = await file.stat();
      return after.type == before.type &&
          after.size == before.size &&
          after.modified == before.modified &&
          after.changed == before.changed;
    } on FileSystemException {
      return false;
    }
  }

  MangaChapterManifestV2 copyWith({
    Set<int>? completedIndexes,
    bool? isComplete,
    Map<int, String>? pageDigests,
  }) {
    return MangaChapterManifestV2(
      version: version,
      mangaId: mangaId,
      chapterId: chapterId,
      pageCount: pageCount,
      completedIndexes: completedIndexes ?? this.completedIndexes,
      isComplete: isComplete ?? this.isComplete,
      pageDigests: pageDigests ?? this.pageDigests,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'version': version,
    'mangaId': mangaId,
    'chapterId': chapterId,
    'pageCount': pageCount,
    'completedIndexes': _completedIndexesToJson(completedIndexes),
    'isComplete': isComplete,
    if (pageDigests.isNotEmpty)
      'pageDigests': _manifestDigestsToJson(pageDigests),
  };

  static MangaChapterManifestV2? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, Object?>.from(raw);
    final version = map['version'];
    final mangaId = map['mangaId'];
    final chapterId = map['chapterId'];
    final pageCount = map['pageCount'];
    final rawCompleted = map['completedIndexes'];
    if (version is! int ||
        version != currentVersion ||
        mangaId is! String ||
        mangaId.trim().isEmpty ||
        chapterId is! String ||
        chapterId.trim().isEmpty ||
        pageCount is! int ||
        pageCount < 0 ||
        rawCompleted is! List) {
      return null;
    }

    final completed = <int>{};
    for (final value in rawCompleted) {
      if (value is int && value >= 0 && value < pageCount) completed.add(value);
    }

    final pageDigests = <int, String>{};
    final rawDigests = map['pageDigests'];
    if (rawDigests != null && rawDigests is! Map) return null;
    if (rawDigests is Map) {
      for (final entry in rawDigests.entries) {
        final index = int.tryParse(entry.key.toString());
        if (index == null || index < 0 || index >= pageCount) continue;
        final value = entry.value;
        pageDigests[index] = value is String && _isManifestSha256(value)
            ? value
            : 'invalid';
      }
    }

    return MangaChapterManifestV2(
      version: version,
      mangaId: mangaId,
      chapterId: chapterId,
      pageCount: pageCount,
      completedIndexes: completed,
      isComplete: map['isComplete'] == true && completed.length == pageCount,
      pageDigests: pageDigests,
    );
  }

  static Future<MangaChapterManifestV2?> readFrom(Directory directory) async {
    final file = File(p.join(directory.path, fileName));
    if (!await file.exists()) return null;
    try {
      return fromJson(jsonDecode(await file.readAsString()));
    } catch (_) {
      return null;
    }
  }

  Future<void> writeTo(Directory directory) async {
    await directory.create(recursive: true);
    final file = File(p.join(directory.path, fileName));
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(jsonEncode(toJson()), flush: true);
    // Same-directory rename replaces the checkpoint atomically. Retain the
    // previous file if the OS cannot publish the new one.
    await temp.rename(file.path);
  }
}
