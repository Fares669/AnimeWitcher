import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

typedef _ExclusiveRename = bool Function(String sourcePath, String targetPath);

typedef _RenameAt2Native = ffi.Int32 Function(
  ffi.Int32,
  ffi.Pointer<Utf8>,
  ffi.Int32,
  ffi.Pointer<Utf8>,
  ffi.Uint32,
);
typedef _RenameAt2Dart = int Function(
  int,
  ffi.Pointer<Utf8>,
  int,
  ffi.Pointer<Utf8>,
  int,
);

typedef _RenameXNative = ffi.Int32 Function(
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Uint32,
);
typedef _RenameXDart = int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, int);

typedef _MoveFileExWNative = ffi.Int32 Function(
  ffi.Pointer<Utf16>,
  ffi.Pointer<Utf16>,
  ffi.Uint32,
);
typedef _MoveFileExWDart = int Function(
  ffi.Pointer<Utf16>,
  ffi.Pointer<Utf16>,
  int,
);

const _atFdcwd = -100;
const _renameNoReplace = 1;
const _renameExclusive = 0x00000004;
const _moveFileWriteThrough = 0x00000008;
final _ExclusiveRename? _exclusiveRename = _resolveExclusiveRename();

/// Whether the operating system exposes a native no-replace move.
///
/// A filesystem can still refuse the operation. For a new desktop transfer,
/// prove support on the actual destination directory before choosing this lane.
bool get supportsExclusiveDesktopDownloadPublicationV2 =>
    _exclusiveRename != null;

/// Promotes an already closed, verified local file without clobbering a target.
///
/// Never substitutes Dart's overwrite-capable rename, copy, or unlink/link.
/// With a successful move the source name is gone; if the process dies after
/// the move the existing ready-to-publish checkpoint can verify its target.
/// Source and target must be on the same volume. This does not promise that
/// the containing directory's metadata survives a sudden device power loss.
Future<bool> promoteCompletedDesktopDownloadFileV2(
  File source,
  File target,
  int expectedBytes,
) {
  final sourcePath = p.normalize(source.path);
  final targetPath = p.normalize(target.path);
  if (!supportsExclusiveDesktopDownloadPublicationV2 ||
      expectedBytes <= 0 ||
      !p.isAbsolute(sourcePath) ||
      !p.isAbsolute(targetPath) ||
      p.equals(sourcePath, targetPath) ||
      sourcePath.contains('\u0000') ||
      targetPath.contains('\u0000')) {
    return Future<bool>.value(false);
  }
  return Isolate.run(() {
    try {
      final rename = _exclusiveRename;
      if (rename == null ||
          FileSystemEntity.typeSync(sourcePath, followLinks: false) !=
              FileSystemEntityType.file ||
          File(sourcePath).lengthSync() != expectedBytes ||
          FileSystemEntity.typeSync(targetPath, followLinks: false) !=
              FileSystemEntityType.notFound ||
          !rename(sourcePath, targetPath)) {
        return false;
      }
      return FileSystemEntity.typeSync(sourcePath, followLinks: false) ==
              FileSystemEntityType.notFound &&
          FileSystemEntity.typeSync(targetPath, followLinks: false) ==
              FileSystemEntityType.file &&
          File(targetPath).lengthSync() == expectedBytes;
    } on FileSystemException {
      return false;
    }
  });
}

/// Exercises the exact publication primitive in a private disposable directory
/// on the real volume. Unsupported filesystems retain the existing transport.
Future<bool> probeDesktopDownloadPublicationV2(Directory destination) async {
  Directory? root;
  try {
    if (!supportsExclusiveDesktopDownloadPublicationV2 ||
        await FileSystemEntity.type(destination.path, followLinks: false) !=
            FileSystemEntityType.directory) {
      return false;
    }
    root = await destination.absolute.createTemp('.aw-publish-');
    final source = File(p.join(root.path, 'source'));
    final target = File(p.join(root.path, 'target'));
    await source.writeAsBytes(const [1], flush: true);
    await target.writeAsBytes(const [2], flush: true);
    // Test the native operation rather than the public wrapper's early guard.
    final sourcePath = source.path;
    final targetPath = target.path;
    if (await Isolate.run(
          () => _exclusiveRename?.call(sourcePath, targetPath) ?? false,
        ) ||
        (await target.readAsBytes()).single != 2 ||
        (await source.readAsBytes()).single != 1) {
      return false;
    }
    await target.delete();
    return await promoteCompletedDesktopDownloadFileV2(source, target, 1) &&
        (await target.readAsBytes()).single == 1;
  } on FileSystemException {
    return false;
  } finally {
    try {
      await root?.delete(recursive: true);
    } on FileSystemException {
      // The isolated probe has no production data or source credentials.
    }
  }
}

_ExclusiveRename? _resolveExclusiveRename() {
  try {
    if (Platform.isLinux) {
      final rename = ffi.DynamicLibrary.process()
          .lookupFunction<_RenameAt2Native, _RenameAt2Dart>('renameat2');
      return (source, target) => using((arena) {
        final from = source.toNativeUtf8(allocator: arena);
        final to = target.toNativeUtf8(allocator: arena);
        return rename(_atFdcwd, from, _atFdcwd, to, _renameNoReplace) == 0;
      });
    }
    if (Platform.isMacOS) {
      final rename = ffi.DynamicLibrary.process()
          .lookupFunction<_RenameXNative, _RenameXDart>('renamex_np');
      return (source, target) => using((arena) {
        final from = source.toNativeUtf8(allocator: arena);
        final to = target.toNativeUtf8(allocator: arena);
        return rename(from, to, _renameExclusive) == 0;
      });
    }
    if (Platform.isWindows) {
      final move = ffi.DynamicLibrary.open('kernel32.dll')
          .lookupFunction<_MoveFileExWNative, _MoveFileExWDart>('MoveFileExW');
      return (source, target) {
        final from = _windowsExtendedPath(source);
        final to = _windowsExtendedPath(target);
        if (from == null || to == null) return false;
        return using((arena) {
          // No MOVEFILE_REPLACE_EXISTING or MOVEFILE_COPY_ALLOWED.
          return move(
                from.toNativeUtf16(allocator: arena),
                to.toNativeUtf16(allocator: arena),
                _moveFileWriteThrough,
              ) !=
              0;
        });
      };
    }
  } on ArgumentError {
    return null;
  } on UnsupportedError {
    return null;
  }
  return null;
}

String? _windowsExtendedPath(String path) {
  if (path.startsWith(r'\\.\') || path.startsWith(r'\\?\')) return null;
  if (path.startsWith(r'\\')) return r'\\?\UNC\' + path.substring(2);
  if (!RegExp(r'^[A-Za-z]:\\').hasMatch(path)) return null;
  return r'\\?\' + path;
}
