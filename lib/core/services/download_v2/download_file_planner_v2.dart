import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../domain/entity/manga.dart';
import '../../domain/entity/multimedia_item.dart';
import '../../utils/episode_label.dart';
import '../download_parallel.dart';
import 'download_v2_identity.dart';
import 'manga_chapter_manifest_v2.dart';

final class DownloadSourceMetadataV2 {
  const DownloadSourceMetadataV2({
    required this.size,
    required this.mimeType,
    required this.supportsRanges,
    this.filename,
  });

  final int? size;
  final String? mimeType;
  final bool supportsRanges;

  /// Safe server-supplied leaf, kept exactly as provided after HTTP decoding.
  final String? filename;

  String get sizeString {
    if (size == null) return 'Unknown size';
    final mb = size! / (1024 * 1024);
    if (mb > 1024) return '${(mb / 1024).toStringAsFixed(2)} GB';
    return '${mb.toStringAsFixed(2)} MB';
  }
}

Future<DownloadSourceMetadataV2?> probeDownloadSourceV2(
  Dio dio,
  String url, {
  Map<String, String>? headers,
}) => _probeDownloadSourceV2(dio, url, headers: headers);

/// A confirmation owns exactly one metadata attempt, not the shared client
/// or the eventual download. Retiring it prevents any later probe phase.
final class DownloadSourceProbeAttemptV2 {
  DownloadSourceProbeAttemptV2(
    Dio dio,
    String url, {
    Map<String, String>? headers,
    bool Function()? canContinue,
  }) : _abort = _DownloadProbeAbortV2(canContinue) {
    result = Future.any([
      _probeDownloadSourceV2(dio, url, headers: headers, abort: _abort),
      _abort.canceled.future,
    ]).timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        cancel();
        return null;
      },
    );
  }

  final _DownloadProbeAbortV2 _abort;
  late final Future<DownloadSourceMetadataV2?> result;

  void cancel() => _abort.cancel();
}

final class _DownloadProbeAbortV2 {
  _DownloadProbeAbortV2(this._canContinue);

  final bool Function()? _canContinue;
  final canceled = Completer<DownloadSourceMetadataV2?>();
  CancelToken? _phase;

  bool get isCanceled => canceled.isCompleted;

  bool canContinue() {
    if (isCanceled) return false;
    if (_canContinue?.call() == false) {
      cancel();
      return false;
    }
    return true;
  }

  void begin(CancelToken token) => _phase = token;

  void end(CancelToken token) {
    if (identical(_phase, token)) _phase = null;
  }

  void cancel() {
    if (isCanceled) return;
    final token = _phase;
    _phase = null;
    canceled.complete(null);
    token?.cancel();
  }
}

Future<DownloadSourceMetadataV2?> _probeDownloadSourceV2(
  Dio dio,
  String url, {
  Map<String, String>? headers,
  _DownloadProbeAbortV2? abort,
}) async {
  try {
    if (abort?.canContinue() == false) return null;
    int? size;
    String? mimeType;
    String? filename;
    var finalUri = Uri.tryParse(url);
    var supportsRanges = false;

    const headDeadline = Duration(seconds: 10);
    final headProbe = CancelToken();
    abort?.begin(headProbe);
    try {
      final response = await dio
          .head<dynamic>(
            url,
            cancelToken: headProbe,
            options: Options(
              headers: {...?headers, 'Accept-Encoding': 'identity'},
              followRedirects: true,
            ),
          )
          .timeout(
            headDeadline,
            onTimeout: () {
              // Stop only this HEAD and leave the range fallback available.
              headProbe.cancel();
              throw TimeoutException('Future not completed', headDeadline);
            },
          );
      size = int.tryParse(response.headers.value('content-length') ?? '');
      mimeType = response.headers.value('content-type');
      filename = _dispositionFilenameV2(
        response.headers['content-disposition']?.firstOrNull,
      );
      finalUri = response.realUri;
      supportsRanges =
          response.headers
              .value('accept-ranges')
              ?.toLowerCase()
              .contains('bytes') ==
          true;
    } catch (_) {
      // A HEAD deadline still permits the original range fallback.
    } finally {
      abort?.end(headProbe);
    }
    if (abort?.canContinue() == false) return null;

    final rangeProbe = CancelToken();
    abort?.begin(rangeProbe);
    try {
      final response = await dio
          .get<dynamic>(
            url,
            cancelToken: rangeProbe,
            options: Options(
              headers: {
                ...?headers,
                'Range': 'bytes=0-0',
                'Accept-Encoding': 'identity',
              },
              followRedirects: true,
              responseType: ResponseType.stream,
              validateStatus: (status) =>
                  status != null && (status == 200 || status == 206),
            ),
          )
          .timeout(const Duration(seconds: 10));
      final contentRange = response.headers.value('content-range');
      if (response.statusCode == 206 && contentRange != null) {
        final total = parseRangeProbeTotalBytesV2(contentRange);
        supportsRanges = total != null;
        if (total != null) size = total;
      } else {
        supportsRanges = false;
        final contentLength = int.tryParse(
          response.headers.value('content-length') ?? '',
        );
        if (contentLength != null && contentLength > 1) size ??= contentLength;
      }
      mimeType ??= response.headers.value('content-type');
      filename =
          _dispositionFilenameV2(
            response.headers['content-disposition']?.firstOrNull,
          ) ??
          filename;
      finalUri = response.realUri;
      final body = response.data;
      if (body is ResponseBody) {
        final subscription = body.stream.listen(null);
        await subscription.cancel();
      }
    } catch (_) {
      // A server can ignore Range, so this is still only a metadata probe.
    } finally {
      // The public body stream can stop without stopping its HTTP response.
      // Release only this probe's underlying response, including when its
      // headers fail validation or never arrive. Never cancel the shared Dio.
      rangeProbe.cancel();
      abort?.end(rangeProbe);
    }
    if (abort?.canContinue() == false) return null;

    if (filename == null) {
      try {
        filename = _safeServerFilenameV2(finalUri?.pathSegments.lastOrNull);
      } on FormatException {
        // A non-UTF8 URL leaf cannot become a filename, but size stays useful.
      }
    }
    return DownloadSourceMetadataV2(
      size: size,
      mimeType: mimeType,
      supportsRanges: supportsRanges,
      filename: filename,
    );
  } catch (_) {
    return null;
  }
}

String? _dispositionFilenameV2(String? disposition) {
  if (disposition == null) return null;
  try {
    final parameters = HeaderValue.parse(
      disposition,
      preserveBackslash: true,
    ).parameters;
    final extended = parameters['filename*'];
    if (extended != null) {
      final match = RegExp(r"^([^']*)'[^']*'(.*)$").firstMatch(extended);
      final encoding = switch (match?.group(1)?.toLowerCase()) {
        'utf-8' => utf8,
        'iso-8859-1' => latin1,
        _ => null,
      };
      if (match != null && encoding != null) {
        try {
          final filename = _safeServerFilenameV2(
            Uri.decodeQueryComponent(
              match.group(2)!.replaceAll('+', '%2B'),
              encoding: encoding,
            ),
          );
          if (filename != null) return filename;
        } catch (_) {
          // A malformed extended value can still have a valid plain filename.
        }
      }
    }
    return _safeServerFilenameV2(parameters['filename']);
  } on HttpException {
    return null;
  }
}

String? _safeServerFilenameV2(String? value) {
  if (value == null ||
      value.isEmpty ||
      value == '.' ||
      value == '..' ||
      RegExp(r'[\\/:*?"<>|\x00-\x1f\x7f-\x9f]').hasMatch(value) ||
      RegExp(r'[. ]$').hasMatch(value) ||
      RegExp(
        r'^(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)',
        caseSensitive: false,
      ).hasMatch(value))
    return null;
  // Existing staging paths append ".assembling" to this leaf (11 bytes).
  return _fitsRoundTripUtf8Leaf(value, 244) ? value : null;
}

// Match strict UTF-8 round-trip validation without encoding into a temporary
// byte buffer and decoding a second String. The decoder strips a leading BOM.
bool _fitsRoundTripUtf8Leaf(String value, int maxBytes) {
  final length = value.length;
  if (length > maxBytes || (length > 0 && value.codeUnitAt(0) == 0xfeff)) {
    return false;
  }
  var bytes = length;
  for (var index = 0; index < length; index++) {
    final unit = value.codeUnitAt(index);
    if (unit <= 0x7f) continue;
    if (unit <= 0x7ff) {
      bytes++;
    } else if (unit < 0xd800 || unit > 0xdfff) {
      bytes += 2;
    } else {
      // Only a well-formed pair is preserved by UTF-8 encoding.
      if (unit > 0xdbff || ++index == length) return false;
      final low = value.codeUnitAt(index);
      if (low < 0xdc00 || low > 0xdfff) return false;
      bytes += 2; // The two UTF-16 code units were already counted.
    }
    if (bytes > maxBytes) return false;
  }
  return true;
}

String _downloadFolderName(String value, {required String fallback}) {
  final sanitized = sanitizeDownloadFileName(value);
  return sanitized.isEmpty ? fallback : sanitized;
}

String _mangaChapterLabelV2(MangaChapter chapter) {
  final number = chapter.number;
  if (number == null) return chapter.name;
  final value = number == number.truncateToDouble()
      ? number.toInt().toString()
      : number.toString();
  return 'الفصل $value';
}

String _legacyDownloadFolderNameV2(String value, {required String fallback}) {
  final stem = normalizeDownloadText(value)
      .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return stem.isEmpty ? fallback : stem;
}

bool _safeLegacyDownloadLeafV2(String value) {
  if (value.isEmpty ||
      value == '.' ||
      value == '..' ||
      value.contains('/') ||
      value.contains('\\') ||
      RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch(value) ||
      p.windows.basename(value) != value) {
    return false;
  }
  return _fitsRoundTripUtf8Leaf(value, 255);
}

/// Keep the preferred location when it permits actual writes. Scoped Android
/// storage can expose a public directory while refusing new files within it.
Future<String> firstWritableDownloadDirectoryV2(
  Iterable<Directory> directories,
) async {
  for (final directory in directories) {
    Directory? probe;
    try {
      await directory.create(recursive: true);
      probe = await directory.createTemp('.aw-write-');
      await File(p.join(probe.path, 'probe')).writeAsBytes([0], flush: true);
      return directory.path;
    } on FileSystemException {
      // Try the next app-specific location without changing existing downloads.
    } finally {
      if (probe != null) {
        try {
          await probe.delete(recursive: true);
        } catch (_) {}
      }
    }
  }
  throw const FileSystemException(
    'No writable download directory is available',
  );
}

String _pathBelowDownloadDirectoryV2(String directory, List<String> segments) {
  final result = p.joinAll(<String>[directory, ...segments]);
  if (!p.isWithin(p.normalize(directory), p.normalize(result))) {
    throw ArgumentError.value(
      segments,
      'segments',
      'Path escapes media directory',
    );
  }
  return result;
}

// The preferred Android location may be writable without ever asking the
// native path provider for either app-specific fallback. Resolve these in
// order on demand; manga's legacy checkpoint search still collects them all.
Iterable<FutureOr<String?> Function()> _androidMediaRootResolversV2(
  String mediaType,
) sync* {
  yield () => p.join('/storage/emulated/0/Download', mediaType);
  yield () async {
    try {
      final external = await getExternalStorageDirectory();
      return external == null ? null : p.join(external.path, mediaType);
    } catch (_) {
      return null;
    }
  };
  yield () async {
    try {
      final documents = await getApplicationDocumentsDirectory();
      return p.join(documents.path, 'Downloads', mediaType);
    } catch (_) {
      return null;
    }
  };
}

Future<List<String>> _downloadMediaRootsV2(String mediaType) async {
  if (Platform.isIOS) return <String>[p.join('Downloads', mediaType)];
  if (Platform.isAndroid) {
    final roots = <String>[];
    for (final resolve in _androidMediaRootResolversV2(mediaType)) {
      final root = await resolve();
      if (root != null) roots.add(root);
    }
    return roots;
  }
  final downloads = await getDownloadsDirectory();
  final root =
      downloads?.path ??
      p.join((await getApplicationDocumentsDirectory()).path, 'Downloads');
  return <String>[p.join(root, mediaType)];
}

Future<String> _downloadMediaDirectoryV2(
  String mediaType,
  List<String> segments,
) async {
  if (Platform.isAndroid) {
    for (final resolve in _androidMediaRootResolversV2(mediaType)) {
      final root = await resolve();
      if (root == null) continue;
      final directory = Directory(_pathBelowDownloadDirectoryV2(root, segments));
      try {
        return await firstWritableDownloadDirectoryV2([directory]);
      } on FileSystemException {
        // Keep the existing write test and fallback policy: a directory
        // that cannot accept real writes is not a usable destination.
      }
    }
    throw const FileSystemException(
      'No writable download directory is available',
    );
  }
  final roots = await _downloadMediaRootsV2(mediaType);
  return _pathBelowDownloadDirectoryV2(roots.first, segments);
}

/// Produces the final Anime path expected by V2. iOS keeps an
/// app-documents-relative path so it survives sandbox container relocation;
/// Android keeps public Downloads when writable and otherwise uses app-specific
/// storage; desktop uses its Downloads directory.
Future<String> downloadDestinationPathV2(
  MultimediaItem item, {
  Episode? episode,
  required String filename,
  String? providerId,
  DownloadLogicalId? logicalId,
  Iterable<String> occupiedPaths = const <String>[],
  bool checkDiskCollisions = true,
}) async {
  if (filename.isEmpty ||
      filename == '.' ||
      filename == '..' ||
      filename.contains('/') ||
      filename.contains('\\') ||
      p.isAbsolute(filename) ||
      p.windows.basename(filename) != filename ||
      utf8.encode(filename).length > 255) {
    throw ArgumentError.value(
      filename,
      'filename',
      'Expected one filename leaf',
    );
  }
  final title = _downloadFolderName(item.title, fallback: 'Unknown');
  final scope = downloadProviderScopeV2(providerId);
  final directory = await _downloadMediaDirectoryV2('anime', <String>[
    if (scope != null) ...['.providers', scope],
    title,
  ]);
  final caseInsensitive =
      Platform.isWindows || Platform.isMacOS || Platform.isIOS;
  String? documentsRoot;
  Future<String> resolveKey(String rawPath) async {
    var resolved = rawPath;
    if (!p.isAbsolute(resolved) && Platform.isIOS) {
      final root = documentsRoot ??=
          (await getApplicationDocumentsDirectory()).path;
      resolved = p.join(root, resolved);
    }
    final normalized = p.normalize(resolved);
    return caseInsensitive ? normalized.toLowerCase() : normalized;
  }

  final occupiedKeys = <String>{};
  for (final occupied in occupiedPaths) {
    final trimmed = occupied.trim();
    if (trimmed.isEmpty) continue;
    occupiedKeys.add(await resolveKey(trimmed));
  }

  // Match Gopeed's UniqueName behavior: keep the exact server/planned filename
  // without any hash suffix, appending " (1)", " (2)", ... only on collision.
  for (var attempt = 0; ; attempt++) {
    final suffix = attempt == 0 ? '' : ' ($attempt)';
    final candidateName = _fitFilenameWithCollisionSuffixV2(
      filename,
      suffix,
      maxBytes: 255,
    );
    final candidatePath = _pathBelowDownloadDirectoryV2(directory, <String>[
      candidateName,
    ]);
    final candidateKey = await resolveKey(candidatePath);
    if (occupiedKeys.contains(candidateKey)) {
      continue;
    }
    if (checkDiskCollisions) {
      String absoluteCandidate = candidatePath;
      if (!p.isAbsolute(absoluteCandidate) && Platform.isIOS) {
        final root = documentsRoot ??=
            (await getApplicationDocumentsDirectory()).path;
        absoluteCandidate = p.join(root, absoluteCandidate);
      }
      final existingType = await FileSystemEntity.type(
        absoluteCandidate,
        followLinks: false,
      );
      if (existingType != FileSystemEntityType.notFound) {
        continue;
      }
    }
    return candidatePath;
  }
}

/// Ensures the parent directory exists for a planned Linux video path.
/// Do not broaden this to stored custom paths.
Future<void> prepareLinuxPackageVideoParentDirectoryV2({
  required String destinationPath,
  required DownloadLogicalId logicalId,
  required Future<String> Function() packageFilePath,
}) async {
  if (!Platform.isLinux ||
      !p.isAbsolute(destinationPath) ||
      p.normalize(destinationPath) != destinationPath ||
      !RegExp(r'^dl_[0-9a-f]{32}$').hasMatch(logicalId.value)) {
    return;
  }

  final filename = p.basename(destinationPath);
  if (_safeServerFilenameV2(filename) == null) {
    return;
  }
  final plannedRoot = p.normalize((await _downloadMediaRootsV2('anime')).single);
  if (!p.isAbsolute(plannedRoot) ||
      !p.isWithin(plannedRoot, destinationPath)) {
    return;
  }
  final relative = p.split(p.relative(destinationPath, from: plannedRoot));
  // Native: anime/<title>/<file>. Scoped: anime/.providers/<hash>/<title>/<file>.
  final scoped = relative.length == 4 &&
      relative[0] == '.providers' &&
      RegExp(r'^[0-9a-f]{64}$').hasMatch(relative[1]);
  if ((!scoped && relative.length != 2) ||
      _safeServerFilenameV2(relative[relative.length - 2]) == null) {
    return;
  }
  if (await File(destinationPath).parent.exists() ||
      await packageFilePath() != destinationPath) {
    return;
  }

  // Downloads is an OS-selected location. Only create the validated suffix
  // below its existing directory, refusing observable links or files there.
  var parent = Directory(p.dirname(plannedRoot));
  if (!await parent.exists()) return;
  final directories = [
    p.basename(plannedRoot),
    ...relative.take(relative.length - 1),
  ];
  for (final name in directories) {
    parent = Directory(p.join(parent.path, name));
    final type = await FileSystemEntity.type(parent.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      await parent.create();
    } else if (type != FileSystemEntityType.directory) {
      return;
    }
  }
}

String _fitFilenameWithCollisionSuffixV2(
  String filename,
  String suffix, {
  required int maxBytes,
}) {
  if (suffix.isEmpty) {
    return filename;
  }
  final extension = p.extension(filename);
  final stem = filename.substring(0, filename.length - extension.length);
  final reservedBytes = utf8.encode('$suffix$extension').length;
  final maxStemBytes = maxBytes - reservedBytes;
  if (maxStemBytes <= 0) {
    throw ArgumentError.value(
      filename,
      'filename',
      'Filename limit too small for duplicate suffix',
    );
  }
  final boundedStem = _utf8Prefix(stem, maxStemBytes);
  final safeStem = boundedStem.isEmpty ? 'video' : boundedStem;
  return '$safeStem$suffix$extension';
}

String _utf8Prefix(String value, int maxBytes) {
  if (maxBytes <= 0) return '';
  final iterator = RuneIterator(value);
  var used = 0;
  var end = 0;
  while (iterator.moveNext()) {
    final rune = iterator.current;
    final bytes = rune < 0x80
        ? 1
        : rune < 0x800
        ? 2
        : rune < 0x10000
        ? 3
        : 4;
    if (used + bytes > maxBytes) break;
    // A lone surrogate is a single code unit here. The old byte count
    // charged three UTF-8 bytes for its replacement but returned it verbatim.
    used += bytes;
    end = iterator.rawIndex + iterator.currentSize;
  }
  return value.substring(0, end);
}

/// Produces a readable chapter directory:
/// Downloads/manga/<manga title>/<chapter label>.
Future<String> mangaChapterDestinationDirectoryV2(
  MultimediaItem manga,
  MangaChapter chapter,
) async {
  final title = _downloadFolderName(manga.title, fallback: 'Manga');
  final chapterLabel = _mangaChapterLabelV2(chapter);
  final chapterFolder = _downloadFolderName(chapterLabel, fallback: 'فصل');
  final mangaId = manga.syncData?['mangaId']?.trim().isNotEmpty == true
      ? manga.syncData!['mangaId']!.trim()
      : chapter.mangaId.trim();

  final identity = logicalDownloadIdForMangaChapter(
    mangaId: mangaId,
    chapterId: chapter.id,
  );
  final suffix = identity.value.substring(
    'manga_'.length,
    'manga_'.length + 12,
  );
  final oldTitle = _legacyDownloadFolderNameV2(manga.title, fallback: 'Manga');
  final oldChapter = _legacyDownloadFolderNameV2(chapterLabel, fallback: 'فصل');
  // Legacy UTF-16 truncation may have an on-disk replacement character.
  final oldBoundedChapter = utf8.decode(
    utf8.encode(
      oldChapter.length > 90 ? oldChapter.substring(0, 90) : oldChapter,
    ),
  );
  final candidates = <List<String>>[
    <String>[oldTitle, oldChapter],
    <String>[oldTitle, '$oldBoundedChapter-$suffix'],
    <String>[title, '$chapterFolder-$suffix'],
    <String>[title, chapterFolder],
  ];
  final roots = await _downloadMediaRootsV2('manga');
  String? documentsRoot;
  Future<String> checkedAbsolutePath(String path) async {
    if (p.isAbsolute(path)) return path;
    // Relative iOS paths all belong to one app sandbox. Resolve that sandbox
    // once per placement, never persist the absolute location across launches.
    final root = documentsRoot ??=
        (await getApplicationDocumentsDirectory()).path;
    return p.join(root, path);
  }

  // Existing chapter checkpoints retain their paths; new chapters have no ID suffix.
  for (final root in roots) {
    for (final segments in candidates) {
      if (!segments.every(_safeLegacyDownloadLeafV2)) {
        continue;
      }
      final path = _pathBelowDownloadDirectoryV2(root, segments);
      try {
        final absoluteRoot = await checkedAbsolutePath(root);
        final absolutePath = await checkedAbsolutePath(path);
        if (!await _mangaChapterPathIsUnlinkedV2(absoluteRoot, absolutePath)) {
          continue;
        }
        final manifest = await MangaChapterManifestV2.readFrom(
          Directory(absolutePath),
        );
        if (manifest != null &&
            manifest.mangaId == mangaId &&
            manifest.chapterId == chapter.id.trim()) {
          return path;
        }
      } on FileSystemException {
        // An inaccessible legacy candidate is not a usable checkpoint.
      }
    }
  }

  for (final root in roots) {
    final path = _pathBelowDownloadDirectoryV2(root, <String>[
      title,
      chapterFolder,
    ]);
    try {
      final absoluteRoot = await checkedAbsolutePath(root);
      final absolutePath = await checkedAbsolutePath(path);
      if (!await _mangaChapterPathIsUnlinkedV2(absoluteRoot, absolutePath)) {
        throw StateError('Chapter destination is not a regular directory');
      }
      final directory = Directory(absolutePath);
      if (await directory.exists() &&
          !await directory.list(followLinks: false).isEmpty) {
        throw StateError('Chapter destination is already occupied');
      }
      if (!Platform.isAndroid) {
        return path;
      }
      return await firstWritableDownloadDirectoryV2([directory]);
    } on FileSystemException {
      if (!Platform.isAndroid) {
        rethrow;
      }
      // Public Android Downloads may be read-only; try app-specific storage.
    }
  }
  throw const FileSystemException(
    'No writable download directory is available',
  );
}

Future<bool> _mangaChapterPathIsUnlinkedV2(
  String absoluteRoot,
  String absolutePath,
) async {
  var current = absoluteRoot;
  for (final segment in <String>[
    '',
    ...p.split(p.relative(absolutePath, from: absoluteRoot)),
  ]) {
    if (segment.isNotEmpty && segment != '.') {
      current = p.join(current, segment);
    }
    final type = await FileSystemEntity.type(current, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.directory) {
      return false;
    }
  }
  return await FileSystemEntity.type(
        p.join(absolutePath, MangaChapterManifestV2.fileName),
        followLinks: false,
      ) !=
      FileSystemEntityType.link;
}

Future<String> absoluteDownloadDestinationPathV2(String destinationPath) async {
  if (p.isAbsolute(destinationPath)) return destinationPath;
  final documents = await getApplicationDocumentsDirectory();
  return p.join(documents.path, destinationPath);
}
