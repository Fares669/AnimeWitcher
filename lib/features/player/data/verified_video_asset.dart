import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Same filesystem, unique staging directory, atomic rename. Never serve a
/// partial or corrupted shader/model, including from concurrently opening players.
String publishVerifiedVideoAsset(String path, List<int> bytes, String digest) {
  final file = File(path);
  final dir = file.parent;
  dir.createSync(recursive: true);
  bool valid() =>
      file.existsSync() &&
      file.lengthSync() == bytes.length &&
      sha256.convert(file.readAsBytesSync()).toString() == digest;
  if (valid()) return path;
  final stage = dir.createTempSync('.staging-');
  try {
    try {
      final tmp = File(p.join(stage.path, 'asset'));
      tmp.writeAsBytesSync(bytes, flush: true);
      tmp.renameSync(path);
    } on FileSystemException {
      if (!valid()) rethrow;
    }
  } finally {
    stage.deleteSync(recursive: true);
  }
  return path;
}
