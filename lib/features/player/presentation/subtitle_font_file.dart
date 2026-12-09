import 'dart:io';
import 'dart:typed_data';

/// Read a custom font without probing the file separately on the success path.
/// Preserve the distinction between an absent file and a file that cannot be
/// read. Callers handle IO errors and whether to show the chosen typeface.
Future<Uint8List?> readSubtitleFontFile(String path) async {
  final file = File(path);
  try {
    return await file.readAsBytes();
  } on FileSystemException {
    if (!await file.exists()) return null;
    rethrow;
  }
}
