import 'dart:io';

/// Opens only a regular, nonempty local file, without reading its contents.
Future<File> validatePickedLocalVideo(Uri uri) async {
  if (uri.scheme != 'file' ||
      uri.host.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw const FormatException('Expected an on-device video file');
  }
  final file = File.fromUri(uri);
  if (!file.isAbsolute ||
      await FileSystemEntity.type(file.path) != FileSystemEntityType.file) {
    throw const FileSystemException('Video file is not accessible');
  }
  final input = await file.open();
  try {
    if (await input.length() == 0) {
      throw const FileSystemException('Video file is empty');
    }
  } finally {
    await input.close();
  }
  return file;
}

final _pickId = RegExp(
  r'^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$',
  caseSensitive: false,
);

/// Remove just this picker-owned copy, never the chosen source or other picks.
/// Pinned Android/iOS picker plugins place each copy under a UUID directory.
Future<void> removePickedLocalVideoCopy(File file, Directory pickerRoot) async {
  try {
    final parent = file.parent;
    final pickDirectory = parent.uri.pathSegments;
    if (pickDirectory.length < 2 ||
        !_pickId.hasMatch(pickDirectory[pickDirectory.length - 2]) ||
        await FileSystemEntity.type(pickerRoot.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        await FileSystemEntity.type(parent.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        await parent.parent.resolveSymbolicLinks() !=
            await pickerRoot.resolveSymbolicLinks() ||
        await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file) {
      return;
    }
    await file.delete();
    // Never delete an unexpected sibling.
    await parent.delete();
  } on FileSystemException {
    // Cleanup is best effort; the OS retains ownership of its cache.
  }
}
