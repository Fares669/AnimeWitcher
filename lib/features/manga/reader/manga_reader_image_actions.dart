// Adapted from Mangayomi's image-actions path (Apache-2.0).
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/domain/entity/manga.dart';
import '../../../core/network/dio_client_provider.dart';
import '../../../core/platform/platform_capabilities.dart';
import 'manga_image_signatures.dart';

final mangaReaderImageActionsProvider = Provider<MangaReaderImageActions>(
  (ref) => MangaReaderImageActions(ref.watch(dioClientProvider)),
);

class MangaReaderImageActions {
  MangaReaderImageActions(this.dio);

  final Dio dio;

  Future<Uint8List> bytesFor(MangaPage page) =>
      loadMangaReaderPageBytes(page, dio);

  Future<File> savePage({
    required MangaPage page,
    required String mangaTitle,
    required String chapterName,
  }) async {
    String name(String extension) => mangaReaderImageFileName(
      mangaTitle: mangaTitle,
      chapterName: chapterName,
      pageIndex: page.index,
      extension: extension,
    );
    final local = runtimeType == MangaReaderImageActions
        ? await _saveLargeLocalPage(page, name, _pageSaveDirectory)
        : null;
    if (local != null) return local;
    final bytes = await bytesFor(page);
    return saveMangaReaderPageImage(
      bytes: bytes,
      fileName: name(mangaReaderImageExtension(bytes)),
    );
  }

  Future<void> sharePage({
    required MangaPage page,
    required String mangaTitle,
    required String chapterName,
    Rect? sharePositionOrigin,
  }) async {
    if (!PlatformCapabilities.current.supportsShare) return;
    if (Platform.isLinux && runtimeType == MangaReaderImageActions) {
      final saved = await _saveLargeLocalPage(
        page,
        (extension) => mangaReaderImageFileName(
          mangaTitle: mangaTitle,
          chapterName: chapterName,
          pageIndex: page.index,
          extension: extension,
        ),
        _pageSaveDirectory,
      );
      if (saved != null) {
        await Clipboard.setData(ClipboardData(text: saved.path));
        return;
      }
    }
    final bytes = await bytesFor(page);
    final extension = mangaReaderImageExtension(bytes);
    await shareMangaReaderPageImage(
      bytes: bytes,
      fileName: mangaReaderImageFileName(
        mangaTitle: mangaTitle,
        chapterName: chapterName,
        pageIndex: page.index,
        extension: extension,
      ),
      sharePositionOrigin: sharePositionOrigin,
    );
  }

  Future<File> saveCover({
    required MangaPage page,
    required String mangaTitle,
    String? mangaIdentity,
  }) async {
    final identity = mangaIdentity?.trim() ?? '';
    // A display title is neither unique nor a safe filename. Include the
    // selected artwork's identity so changing pages also refreshes consumers
    // that key the displayed cover by its local URI.
    final key = identity.isEmpty
        ? null
        : sha256
              .convert(
                utf8.encode(jsonEncode([identity, page.imageUrl, page.index])),
              )
              .toString()
              .substring(0, 24);
    String name(String extension) => key == null
        ? mangaReaderImageFileName(
            mangaTitle: mangaTitle,
            chapterName: 'cover',
            pageIndex: 0,
            extension: extension,
          )
        : 'reader-cover-$key$extension';
    Future<Directory> covers() async => Directory(
      p.join((await getApplicationDocumentsDirectory()).path, 'MangaCovers'),
    );
    final local = runtimeType == MangaReaderImageActions
        ? await _saveLargeLocalPage(page, name, covers)
        : null;
    if (local != null) return local;
    final bytes = await bytesFor(page);
    return saveMangaReaderPageImage(
      bytes: bytes,
      fileName: name(mangaReaderImageExtension(bytes)),
      directory: await covers(),
    );
  }
}

Future<Uint8List> loadMangaReaderPageBytes(MangaPage page, Dio dio) async {
  final uri = Uri.tryParse(page.imageUrl);
  if (uri != null && uri.scheme == 'file') {
    return File.fromUri(uri).readAsBytes();
  }

  final response = await dio.get<List<int>>(
    page.imageUrl,
    options: Options(responseType: ResponseType.bytes, headers: page.headers),
  );
  final data = response.data;
  if (data == null || data.isEmpty) {
    throw StateError('Reader page returned no image bytes.');
  }
  return Uint8List.fromList(data);
}

String mangaReaderImageExtension(Uint8List bytes) {
  if (bytes.length >= 4 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4e &&
      bytes[3] == 0x47) {
    return '.png';
  }
  if (hasJpegSignature(bytes)) return '.jpg';
  if (hasWebPSignature(bytes)) return '.webp';
  if (hasGifSignature(bytes)) return '.gif';
  if (hasAvifSignature(bytes)) return '.avif';
  return '.jpg';
}

String mangaReaderImageMimeType(String extension) => switch (extension) {
  '.png' => 'image/png',
  '.webp' => 'image/webp',
  '.gif' => 'image/gif',
  '.avif' => 'image/avif',
  _ => 'image/jpeg',
};

String mangaReaderImageFileName({
  required String mangaTitle,
  required String chapterName,
  required int pageIndex,
  required String extension,
}) {
  final normalized = '$mangaTitle $chapterName - $pageIndex'.replaceAll(
    RegExp(r'\s+'),
    ' ',
  );
  final stem = normalized.replaceAll(RegExp(r'[^a-zA-Z0-9 .()\-]'), '_');
  if (normalized.codeUnits.every((unit) => unit <= 0x7f)) {
    return '$stem$extension';
  }
  // The ASCII-safe stem can erase entire titles. Give a lossy non-ASCII
  // name its own stable path without replacing an earlier legacy export.
  final identity = sha256
      .convert(utf8.encode(jsonEncode([mangaTitle, chapterName, pageIndex])))
      .toString()
      .substring(0, 16);
  final boundedStem = stem.length <= 220 ? stem : stem.substring(0, 220);
  return '$boundedStem-$identity$extension';
}

const _largeOfflineExport = 256 * 1024;
const _offlineExportChunk = 64 * 1024;

Future<Directory> _pageSaveDirectory() async => Directory(
  p.join(
    (await getApplicationDocumentsDirectory()).path,
    'Pictures',
    'AnimeWitcher',
  ),
);

Future<File?> _saveLargeLocalPage(
  MangaPage page,
  String Function(String extension) fileName,
  Future<Directory> Function() getDirectory,
) async {
  Directory? pending;
  try {
    final staged = await _withLargeLocalImage(page, (
      input,
      signature,
      extension,
    ) async {
      final directory = await getDirectory();
      await directory.create(recursive: true);
      final target = File(
        p.join(directory.path, p.basename(fileName(extension))),
      );
      // Snapshot the single opened source before touching the destination.
      // In particular, re-saving the same path or an alias must not truncate
      // the file before it has been copied.
      final scratch = pending = await directory.createTemp('.reader-image-');
      final snapshot = File(p.join(scratch.path, 'image.partial'));
      await _writeReaderImageSnapshot(
        input,
        signature,
        snapshot,
        Uint8List(_offlineExportChunk),
      );
      return (snapshot: snapshot, target: target);
    });
    if (staged == null) return null;
    // The source is closed before opening the destination. The two paths
    // can alias the same file, and Windows may enforce sharing restrictions.
    final (snapshot: snapshot, target: target) = staged;
    if (await FileSystemEntity.type(target.path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return await snapshot.rename(target.path);
    }
    // Preserve File.writeAsBytes behavior for an existing file or link:
    // write through it rather than replacing its inode/link.
    final saved = await snapshot.open();
    try {
      final destination = await target.open(mode: FileMode.write);
      try {
        await _copyReaderImage(
          saved,
          destination,
          Uint8List(_offlineExportChunk),
        );
        await destination.flush();
      } finally {
        await destination.close();
      }
    } finally {
      await saved.close();
    }
    return target;
  } finally {
    await _discardReaderImageStaging(pending);
  }
}

Future<T?> _withLargeLocalImage<T>(
  MangaPage page,
  Future<T> Function(
    RandomAccessFile input,
    Uint8List signature,
    String extension,
  )
  action,
) async {
  final uri = Uri.tryParse(page.imageUrl);
  if (uri == null || uri.scheme != 'file') return null;
  final input = await File.fromUri(uri).open();
  try {
    if (await input.length() < _largeOfflineExport) return null;
    final signature = await input.read(12);
    return await action(input, signature, mangaReaderImageExtension(signature));
  } finally {
    await input.close();
  }
}

Future<void> _writeReaderImageSnapshot(
  RandomAccessFile input,
  Uint8List signature,
  File snapshot,
  Uint8List buffer,
) async {
  final output = await snapshot.open(mode: FileMode.write);
  try {
    await output.writeFrom(signature);
    await _copyReaderImage(input, output, buffer);
    await output.flush();
  } finally {
    await output.close();
  }
}

Future<void> _discardReaderImageStaging(Directory? pending) async {
  if (pending == null) return;
  try {
    await pending.delete(recursive: true);
  } catch (_) {
    // A best-effort staging cleanup cannot invalidate a completed export.
  }
}

Future<void> _copyReaderImage(
  RandomAccessFile source,
  RandomAccessFile destination,
  Uint8List buffer,
) async {
  while (true) {
    final size = await source.readInto(buffer);
    if (size == 0) return;
    await destination.writeFrom(buffer, 0, size);
  }
}

Future<File> saveMangaReaderPageImage({
  required Uint8List bytes,
  required String fileName,
  Directory? directory,
}) async {
  final targetDirectory = directory ?? await _pageSaveDirectory();
  if (!await targetDirectory.exists()) {
    await targetDirectory.create(recursive: true);
  }
  final file = File(p.join(targetDirectory.path, p.basename(fileName)));
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

Future<void> shareMangaReaderPageImage({
  required Uint8List bytes,
  required String fileName,
  Rect? sharePositionOrigin,
}) async {
  if (!PlatformCapabilities.current.supportsShare) return;
  final extension = p.extension(fileName).toLowerCase();
  if (Platform.isLinux) {
    final file = await saveMangaReaderPageImage(
      bytes: bytes,
      fileName: fileName,
    );
    await Clipboard.setData(ClipboardData(text: file.path));
    return;
  }

  await SharePlus.instance.share(
    ShareParams(
      files: <XFile>[
        XFile.fromData(
          bytes,
          name: fileName,
          mimeType: mangaReaderImageMimeType(extension),
        ),
      ],
      sharePositionOrigin: sharePositionOrigin,
    ),
  );
}
