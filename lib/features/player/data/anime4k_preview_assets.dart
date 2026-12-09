import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'anime4k_download.dart';

const _asset = 'assets/anime4k-preview/Anime4K_v4.0.zip';
const _sha = '139cd282086457c5adc79caf7b75b8b825091d71c9b54958c18745fea62d7ed7';

Future<String>? _installing;

/// Comparisons are usable offline, even if Anime4K hasn't been configured
/// for playback. Never install to (or publish) a playback shader path.
Future<String> resolveBundledAnime4kPreviewDirectory() async {
  final installing = _installing;
  if (installing != null) {
    final path = await installing;
    if (await Directory(path).exists()) return path;
    if (identical(_installing, installing)) _installing = null;
  }

  final pending = _installing ??= _install();
  try {
    return await pending;
  } catch (_) {
    if (identical(_installing, pending)) _installing = null;
    rethrow;
  }
}

Future<String> _install() async {
  final cache = await getTemporaryDirectory();
  final target = p.join(cache.path, 'aw_anime4k_preview_$anime4kReleaseTag');
  final data = await rootBundle.load(_asset);
  final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  return Isolate.run(() async {
    if (sha256.convert(bytes).toString() != _sha) {
      throw const FormatException('Bundled Anime4K preview archive changed.');
    }
    final result = await Anime4kDownloader.installVerifiedArchive(
      bytes,
      target: Directory(target),
    );
    return result.directory;
  });
}
