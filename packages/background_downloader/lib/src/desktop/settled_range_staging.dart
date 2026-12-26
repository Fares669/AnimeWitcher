import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

/// Optional scratch only. Nothing here owns a network task or its resume data.
typedef SettledRange = ({String path, int offset, int length});
typedef _Stamp = ({int length, DateTime changed, DateTime modified});

enum StagingResult { published, useOriginals, targetExists, stopped }

final class SettledRangeStaging {
  SettledRangeStaging({
    required this.target,
    required this.owner,
    required this.totalBytes,
    this.availableBytes = availableDesktopVolumeBytes,
    this.renameExclusive = desktopRenameExclusive,
  });

  final Future<String> Function() target;
  final String owner;
  final int totalBytes;
  final int? Function(String directory) availableBytes;
  final bool Function(String source, String target) renameExclusive;

  Future<void> _tail = Future<void>.value();
  final _sources = <SettledRange, _Stamp>{};
  final _pending = <SettledRange>{};
  Directory? _directory;
  File? _stage;
  File? _ownerFile;
  RandomAccessFile? _output;
  bool _stopped = false;
  bool _failed = false;
  int _copied = 0;

  void offer(SettledRange range, {required int outstandingBytes}) {
    if (_failed ||
        _stopped ||
        _sources.containsKey(range) ||
        !_pending.add(range))
      return;
    _tail = _tail.then((_) async {
      try {
        if (!_failed && !_stopped) {
          if (!await _headroom(outstandingBytes) || !await _copy(range)) {
            _failed = true;
            await _removeOwnedStage();
          }
        }
      } catch (_) {
        _failed = true;
        await _removeOwnedStage();
      } finally {
        _pending.remove(range);
      }
    });
  }

  /// Stop at a bounded byte boundary before the parent can finish/exit.
  Future<void> stop() async {
    _stopped = true;
    await _tail;
    await _removeOwnedStage();
  }

  Future<bool> _headroom(int outstanding) async {
    final path = await target();
    final free = availableBytes(p.dirname(path));
    return free != null &&
        free >= totalBytes - _copied + outstanding + 8 * 1024 * 1024;
  }

  Future<bool> _open() async {
    if (_output != null) return true;
    final path = await target();
    final dir = Directory('$path.bd-staging');
    await dir.parent.create(recursive: true);
    final marker = File(p.join(dir.path, 'owner'));
    final stage = File(p.join(dir.path, 'payload'));
    final type = await FileSystemEntity.type(dir.path, followLinks: false);
    if (type != FileSystemEntityType.notFound) {
      // Safe replay of a scratch directory left by this exact package task.
      // Never recursively sweep a destination or remove its original ranges.
      if (type != FileSystemEntityType.directory ||
          await FileSystemEntity.type(marker.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await marker.length() > 4096 ||
          await marker.readAsString() != owner ||
          await FileSystemEntity.type(stage.path, followLinks: false) ==
              FileSystemEntityType.link)
        return false;
      _directory = dir;
      _ownerFile = marker;
      if (await FileSystemEntity.type(stage.path, followLinks: false) ==
          FileSystemEntityType.file)
        _stage = stage;
      await _removeOwnedStage();
    }
    if (_stopped || owner.isEmpty || owner.length > 1024) return false;
    // Directory.create is not exclusive; the owner leaf is the claim. An
    // empty unclaimed directory after a crash is not a trusted staging root.
    if (await FileSystemEntity.type(dir.path, followLinks: false) !=
        FileSystemEntityType.notFound)
      return false;
    await dir.create();
    await marker.create(exclusive: true);
    _directory = dir;
    _ownerFile = marker;
    await marker.writeAsString(owner, flush: true);
    await stage.create(exclusive: true);
    _stage = stage;
    _output = await stage.open(mode: FileMode.writeOnly);
    return !_stopped;
  }

  Future<bool> _copy(SettledRange range) async {
    if (_stopped ||
        range.offset < 0 ||
        range.length <= 0 ||
        range.offset > totalBytes - range.length ||
        _sources.keys.any(
          (r) =>
              r.offset < range.offset + range.length &&
              range.offset < r.offset + r.length,
        ) ||
        !await _open())
      return false;
    final file = File(range.path);
    final before = await _stamp(file);
    if (before == null || before.length != range.length) return false;
    final input = await file.open();
    try {
      final output = _output!;
      await output.setPosition(range.offset);
      var left = range.length;
      while (!_stopped) {
        final bytes = await input.read(math.min(256 * 1024, left + 1));
        if (bytes.isEmpty) break;
        if (bytes.length > left || _stopped) return false;
        await output.writeFrom(bytes);
        left -= bytes.length;
      }
      if (_stopped || left != 0 || before != await _stamp(file)) return false;
      _sources[range] = before;
      _copied += range.length;
      return true;
    } finally {
      await input.close();
    }
  }

  Future<StagingResult> finish(List<SettledRange> ordered) async {
    await _tail;
    try {
      if (_stopped) return StagingResult.stopped;
      if (_failed || _copied == 0 || !await _headroom(0)) {
        return StagingResult.useOriginals;
      }
      var position = 0;
      for (final range in ordered) {
        if (_stopped) return StagingResult.stopped;
        if (range.offset != position ||
            (!_sources.containsKey(range) && !await _copy(range))) {
          return StagingResult.useOriginals;
        }
        position += range.length;
      }
      if (position != totalBytes || _copied != totalBytes) {
        return StagingResult.useOriginals;
      }
      for (final source in _sources.entries) {
        if (await _stamp(File(source.key.path)) != source.value) {
          return StagingResult.useOriginals;
        }
      }
      final closed = _output!;
      _output = null;
      try {
        await closed.flush();
      } finally {
        await closed.close();
      }
      final stage = _stage!;
      if ((await _stamp(stage))?.length != totalBytes) {
        return StagingResult.useOriginals;
      }
      final path = await target();
      if (_stopped) return StagingResult.stopped;
      if (renameExclusive(stage.path, path)) {
        return StagingResult.published;
      }
      return FileSystemEntity.typeSync(path, followLinks: false) !=
              FileSystemEntityType.notFound
          ? StagingResult.targetExists
          : StagingResult.useOriginals;
    } catch (_) {
      return StagingResult.useOriginals;
    } finally {
      await _removeOwnedStage();
    }
  }

  Future<void> _removeOwnedStage() async {
    final output = _output;
    final stage = _stage;
    final ownerFile = _ownerFile;
    final directory = _directory;
    _output = null;
    _stage = null;
    _ownerFile = null;
    _directory = null;
    try {
      await output?.close();
    } on FileSystemException {
      /* closed */
    }
    for (final f in [stage, ownerFile]) {
      try {
        if (f != null &&
            await FileSystemEntity.type(f.path, followLinks: false) ==
                FileSystemEntityType.file)
          await f.delete();
      } on FileSystemException {
        /* leave original parts untouched */
      }
    }
    try {
      await directory?.delete();
    } on FileSystemException {
      /* not ours */
    }
  }
}

Future<_Stamp?> _stamp(File source) async {
  if (await FileSystemEntity.type(source.path, followLinks: false) !=
      FileSystemEntityType.file)
    return null;
  final s = await source.stat();
  if (s.type != FileSystemEntityType.file) return null;
  return (length: s.size, modified: s.modified, changed: s.changed);
}

typedef _Stat = ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Void>);
typedef _DiskWindows = ffi.Int32 Function(
  ffi.Pointer<Utf16>,
  ffi.Pointer<ffi.Uint64>,
  ffi.Pointer<ffi.Uint64>,
  ffi.Pointer<ffi.Uint64>,
);

/// ABI prefixes from sys/statvfs.h (64-bit Linux) and sys/mount.h (Darwin).
final class _LinuxStatVfs extends ffi.Struct {
  @ffi.UnsignedLong()
  external int blockSize;
  @ffi.UnsignedLong()
  external int fragmentSize;
  @ffi.UnsignedLong()
  external int blocks;
  @ffi.UnsignedLong()
  external int blocksFree;
  @ffi.UnsignedLong()
  external int blocksAvailable;
}

final class _MacStatFs extends ffi.Struct {
  @ffi.Uint32()
  external int blockSize;
  @ffi.Int32()
  external int ioSize;
  @ffi.Uint64()
  external int blocks;
  @ffi.Uint64()
  external int blocksFree;
  @ffi.Uint64()
  external int blocksAvailable;
}

int? availableDesktopVolumeBytes(String dir) {
  try {
    var probe = Directory(dir);
    while (!probe.existsSync()) {
      if (probe.path == probe.parent.path) return null;
      probe = probe.parent;
    }
    if (Platform.isWindows) {
      const library = 'kernel32.dll';
      final disk = ffi.DynamicLibrary.open(library)
          .lookupFunction<
            _DiskWindows,
            int Function(
              ffi.Pointer<Utf16>,
              ffi.Pointer<ffi.Uint64>,
              ffi.Pointer<ffi.Uint64>,
              ffi.Pointer<ffi.Uint64>,
            )
          >('GetDiskFreeSpaceExW');
      return using((arena) {
        final path = _windowsPath(probe.absolute.path);
        if (path == null) return null;
        final out = arena<ffi.Uint64>();
        return disk(
                      path.toNativeUtf16(allocator: arena),
                      out,
                      ffi.nullptr,
                      ffi.nullptr,
                    ) !=
                    0 &&
                out.value >= 0
            ? out.value
            : null;
      });
    }
    if (Platform.isMacOS || Platform.isLinux) {
      if (Platform.isLinux && ffi.sizeOf<ffi.IntPtr>() != 8) return null;
      final stat = ffi.DynamicLibrary.process()
          .lookupFunction<
            _Stat,
            int Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Void>)
          >(
            Platform.isMacOS
                ? (ffi.Abi.current() == ffi.Abi.macosX64
                      ? r'statfs$INODE64'
                      : 'statfs')
                : 'statvfs',
          );
      return using((arena) {
        // The native API writes the entire struct, not just the ABI prefix.
        // Darwin's names inline mount paths; 8 KiB comfortably covers both.
        final buffer = arena<ffi.Uint64>(1024);
        if (stat(
              probe.absolute.path.toNativeUtf8(allocator: arena),
              buffer.cast(),
            ) !=
            0) {
          return null;
        }
        final int blockSize, available;
        if (Platform.isMacOS) {
          final info = buffer.cast<_MacStatFs>().ref;
          blockSize = info.blockSize;
          available = info.blocksAvailable;
        } else {
          final info = buffer.cast<_LinuxStatVfs>().ref;
          blockSize = info.fragmentSize;
          available = info.blocksAvailable;
        }
        if (blockSize <= 0 ||
            available < 0 ||
            available > 0x7fffffffffffffff ~/ blockSize) {
          return null;
        }
        return blockSize * available;
      });
    }
  } on ArgumentError {
    return null;
  } on UnsupportedError {
    return null;
  } on FileSystemException {
    return null;
  }
  return null;
}

bool desktopRenameExclusive(String source, String target) {
  try {
    if (!p.isAbsolute(source) ||
        !p.isAbsolute(target) ||
        source.contains('\u0000') ||
        target.contains('\u0000'))
      return false;
    if (Platform.isLinux) {
      final rename = ffi.DynamicLibrary.process()
          .lookupFunction<
            ffi.Int32 Function(
              ffi.Int32,
              ffi.Pointer<Utf8>,
              ffi.Int32,
              ffi.Pointer<Utf8>,
              ffi.Uint32,
            ),
            int Function(int, ffi.Pointer<Utf8>, int, ffi.Pointer<Utf8>, int)
          >('renameat2');
      return using(
        (arena) =>
            rename(
              -100,
              source.toNativeUtf8(allocator: arena),
              -100,
              target.toNativeUtf8(allocator: arena),
              1,
            ) ==
            0,
      );
    }
    if (Platform.isMacOS) {
      final rename = ffi.DynamicLibrary.process()
          .lookupFunction<
            ffi.Int32 Function(
              ffi.Pointer<Utf8>,
              ffi.Pointer<Utf8>,
              ffi.Uint32,
            ),
            int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, int)
          >('renamex_np');
      return using(
        (arena) =>
            rename(
              source.toNativeUtf8(allocator: arena),
              target.toNativeUtf8(allocator: arena),
              4,
            ) ==
            0,
      );
    }
    if (Platform.isWindows) {
      final from = _windowsPath(source);
      final to = _windowsPath(target);
      if (from == null || to == null) return false;
      final move = ffi.DynamicLibrary.open('kernel32.dll')
          .lookupFunction<
            ffi.Int32 Function(
              ffi.Pointer<Utf16>,
              ffi.Pointer<Utf16>,
              ffi.Uint32,
            ),
            int Function(ffi.Pointer<Utf16>, ffi.Pointer<Utf16>, int)
          >('MoveFileExW');
      return using(
        (arena) =>
            move(
              from.toNativeUtf16(allocator: arena),
              to.toNativeUtf16(allocator: arena),
              8,
            ) !=
            0,
      );
    }
  } on ArgumentError {
    return false;
  } on UnsupportedError {
    return false;
  }
  return false;
}

String? _windowsPath(String path) {
  if (path.startsWith(r'\\.\') || path.startsWith(r'\\?\')) return null;
  final normalized = p.windows.normalize(path);
  if (normalized.startsWith(r'\\'))
    return r'\\?\UNC\' + normalized.substring(2);
  if (!RegExp(r'^[A-Za-z]:\\').hasMatch(normalized)) return null;
  return r'\\?\' + normalized;
}
