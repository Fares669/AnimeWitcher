import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';

const _bufferBytes = 256 * 1024;
final _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

/// The caller owns a private, unique path in an app-owned directory and
/// serializes all operations for this store, including deletion. This helper
/// never adopts a pre-existing store or deletes any source range.
Future<void> createOwnedRangeStore(File store) {
  final path = store.path;
  return Isolate.run(() {
    final file = File(path);
    _requireDirectory(file.parent);
    file.createSync(exclusive: true);
  });
}

/// Ask the OS to persist this directory's entries after creating a store or
/// atomically replacing its journal. This is intentionally false if the OS
/// or volume cannot supply a directory durability fence. It is not a promise
/// beyond the filesystem/OS (e.g. broken storage sacrificing acknowledged IO).
Future<bool> syncSettledRangeDirectory(Directory directory) {
  // POSIX O_RDONLY is zero. O_DIRECTORY/O_NOFOLLOW vary by platform/ABI.
  final int? flags = switch (Abi.current()) {
    Abi.iosArm64 || Abi.iosX64 || Abi.macosArm64 || Abi.macosX64 => 0x100100,
    Abi.linuxArm || Abi.linuxArm64 => 0xc000,
    Abi.linuxX64 ||
    Abi.linuxIA32 ||
    Abi.linuxRiscv64 ||
    Abi.linuxRiscv32 => 0x30000,
    _ => null,
  };
  if (flags == null) {
    return Future<bool>.value(false);
  }
  final path = directory.path;
  return Isolate.run(() {
    try {
      _requireDirectory(Directory(path));
      final process = DynamicLibrary.process();
      final open = process
          .lookupFunction<
            Int32 Function(Pointer<Utf8>, Int32),
            int Function(Pointer<Utf8>, int)
          >('open');
      final fsync = process
          .lookupFunction<Int32 Function(Int32), int Function(int)>('fsync');
      final close = process
          .lookupFunction<Int32 Function(Int32), int Function(int)>('close');
      return using((arena) {
        final fd = open(path.toNativeUtf8(allocator: arena), flags);
        if (fd < 0) return false;
        late final bool synced;
        late final bool closed;
        try {
          synced = fsync(fd) == 0;
        } finally {
          closed = close(fd) == 0;
        }
        return synced && closed;
      });
    } on Exception {
      return false;
    } on ArgumentError {
      return false;
    }
  });
}

/// Copy one settled source to its final offset, flush, and independently read
/// back exactly those bytes. It is not safe to delete the source until the
/// caller durably records the returned digest and verifies journal ownership.
/// Extents must be validated and non-overlapping in the caller's manifest.
Future<String> packSettledRange({
  required File store,
  required File source,
  required int offset,
  required int length,
  required int totalBytes,
}) {
  if (offset < 0 || length <= 0 || offset > totalBytes - length) {
    throw ArgumentError('Settled range exceeds the declared file size');
  }
  final storePath = store.path;
  final sourcePath = source.path;
  return Isolate.run(
    () => _pack(storePath, sourcePath, offset, length, totalBytes),
  );
}

/// Check a previously journaled range. Sparse holes and unrelated bytes are
/// never credited on size alone, even if the whole store length looks right.
Future<bool> verifySettledRange({
  required File store,
  required int offset,
  required int length,
  required String digest,
}) {
  // Subtraction after checking length prevents overflowing offset + length.
  if (offset < 0 || length <= 0 || !_sha256Hex.hasMatch(digest)) {
    return Future<bool>.value(false);
  }
  final path = store.path;
  return Isolate.run(() {
    try {
      return _readDigest(File(path), offset, length) == digest;
    } on FileSystemException {
      return false;
    }
  });
}

/// Prove that both the packed extent and the numbered source contain the
/// journaled bytes. They are read independently, compared byte for byte, and
/// the packed bytes are hashed once. The caller still owns durability, native
/// ownership, generation, and deletion fences.
Future<bool> verifySettledDuplicate({
  required File store,
  required File source,
  required int offset,
  required int length,
  required String digest,
}) async =>
    await _verifySettledDuplicateReceipt(
      store: store, source: source, offset: offset, length: length,
      digest: digest, classifyStageChanges: false,
    ) == SettledDuplicateVerification.verified;

/// A matching extent in a changing stage is *not* a receipt. It can justify
/// obtaining a fresh, independent native ownership proof, never reclamation.
enum SettledDuplicateVerification { verified, stageChanged, invalid }

Future<SettledDuplicateVerification> verifySettledDuplicateReceipt({
  required File store,
  required File source,
  required int offset,
  required int length,
  required String digest,
}) => _verifySettledDuplicateReceipt(
  store: store, source: source, offset: offset, length: length, digest: digest,
  classifyStageChanges: true,
);

Future<SettledDuplicateVerification> _verifySettledDuplicateReceipt({
  required File store,
  required File source,
  required int offset,
  required int length,
  required String digest,
  required bool classifyStageChanges,
}) {
  const invalid = SettledDuplicateVerification.invalid;
  if (offset < 0 || length <= 0 || !_sha256Hex.hasMatch(digest)) {
    return Future<SettledDuplicateVerification>.value(invalid);
  }
  final storePath = store.path;
  final sourcePath = source.path;
  return Isolate.run(() {
    final packed = File(storePath);
    final original = File(sourcePath);
    try {
      final packedStamp = _fileStamp(packed);
      final originalStamp = _fileStamp(original);
      if (originalStamp.size != length ||
          offset > packedStamp.size ||
          length > packedStamp.size - offset ||
          FileSystemEntity.identicalSync(storePath, sourcePath)) {
        return invalid;
      }
      final packedInput = packed.openSync();
      try {
        final originalInput = original.openSync();
        try {
          final openedSize = packedInput.lengthSync();
          if ((!classifyStageChanges && openedSize != packedStamp.size) ||
              openedSize < packedStamp.size ||
              originalInput.lengthSync() != length) {
            return invalid;
          }
          packedInput.setPositionSync(offset);
          if (_equalExtentDigest(packedInput, originalInput, length) != digest ||
              _fileStamp(original) != originalStamp) {
            return invalid;
          }
          final packedAfter = _fileStamp(packed);
          if (packedAfter == packedStamp && openedSize == packedStamp.size) {
            return SettledDuplicateVerification.verified;
          }
          // A writer appending a different completed range can grow or update
          // this file. Only identical requested bytes and an unchanged original
          // are eligible for a retry, and never when the file shrank.
          if (classifyStageChanges &&
              packedAfter.size >= openedSize &&
              !FileSystemEntity.identicalSync(storePath, sourcePath)) {
            return SettledDuplicateVerification.stageChanged;
          }
          return invalid;
        } finally {
          originalInput.closeSync();
        }
      } finally {
        packedInput.closeSync();
      }
    } on FileSystemException {
      return invalid;
    }
  });
}

/// Batch recovery validation from one file handle and worker. Results follow
/// the input order. If the file itself changed during the scan, no result is
/// authoritative. The caller must fence concurrent writes/ownership changes.
Future<List<bool>> verifySettledRanges({
  required File store,
  required List<({int offset, int length, String digest})> ranges,
}) {
  final path = store.path;
  final requests = List<({int offset, int length, String digest})>.of(ranges);
  return Isolate.run(() {
    final results = List<bool>.filled(requests.length, false);
    if (requests.isEmpty) return results;
    try {
      final file = File(path);
      final stamp = _fileStamp(file);
      final input = file.openSync();
      // Reuse scratch within this worker, not across simultaneous readers.
      Uint8List? scratch;
      var position = 0;
      try {
        for (var index = 0; index < requests.length; index++) {
          final range = requests[index];
          if (range.offset < 0 ||
              range.length <= 0 ||
              range.offset > stamp.size ||
              range.length > stamp.size - range.offset ||
              !_sha256Hex.hasMatch(range.digest)) {
            continue;
          }
          if (position != range.offset) input.setPositionSync(range.offset);
          final capacity = _scratchCapacity(range.length);
          final buffer = scratch;
          if (buffer == null || buffer.length < capacity) {
            scratch = Uint8List(capacity);
          }
          results[index] =
              _copyDigest(input, range.length, scratch: scratch) ==
              range.digest;
          position = range.offset + range.length;
        }
        if (_fileStamp(file) == stamp) return results;
      } finally {
        input.closeSync();
      }
    } on FileSystemException {
      // Missing, unreadable or concurrently modified stores prove no extents.
    }
    return List<bool>.filled(requests.length, false);
  });
}

/// Validate the complete, ordered range ledger and compute the final digest
/// in the same read. Returning a stamp lets the publisher reject a mutation
/// between verification and the durable ready-to-publish checkpoint.
Future<({String digest, int size, int changed, int modified})?>
validatedSettledFileDigest({
  required File store,
  required List<({int offset, int length, String digest})> ranges,
  required int totalBytes,
}) {
  final path = store.path;
  final requests = List<({int offset, int length, String digest})>.of(ranges);
  return Isolate.run(() {
    if (totalBytes <= 0 || requests.isEmpty) return null;
    var position = 0;
    for (final range in requests) {
      if (range.offset != position ||
          range.length <= 0 ||
          range.length > totalBytes - position ||
          !_sha256Hex.hasMatch(range.digest)) {
        return null;
      }
      position += range.length;
    }
    if (position != totalBytes) return null;
    try {
      final file = File(path);
      final stamp = _fileStamp(file);
      if (stamp.size != totalBytes) return null;
      final fullSink = _DigestSink();
      final fullHash = sha256.startChunkedConversion(fullSink);
      final input = file.openSync();
      final buffer = Uint8List(_bufferBytes);
      try {
        for (final range in requests) {
          if (_copyDigest(
                input,
                range.length,
                scratch: buffer,
                onBytes: fullHash.add,
              ) !=
              range.digest) {
            return null;
          }
        }
      } finally {
        input.closeSync();
        fullHash.close();
      }
      if (_fileStamp(file) != stamp) return null;
      return (
        digest: fullSink.value.toString(),
        size: stamp.size,
        changed: stamp.changed.microsecondsSinceEpoch,
        modified: stamp.modified.microsecondsSinceEpoch,
      );
    } on FileSystemException {
      return null;
    }
  });
}

/// Recover a packed slice into a caller-owned scratch path needing a whole
/// source file. Rejects any pre-existing destination (including a link).
/// Callers must use disposable unique paths, not a live native task's output.
Future<void> materializeSettledRange({
  required File store,
  required File destination,
  required int offset,
  required int length,
  required String digest,
}) {
  if (offset < 0 || length <= 0 || !_sha256Hex.hasMatch(digest)) {
    throw ArgumentError('Invalid settled range');
  }
  final storePath = store.path;
  final destinationPath = destination.path;
  return Isolate.run(
    () => _materialize(storePath, destinationPath, offset, length, digest),
  );
}

String _pack(
  String storePath,
  String sourcePath,
  int offset,
  int length,
  int totalBytes,
) {
  final store = File(storePath);
  final source = File(sourcePath);
  final sourceStamp = _fileStamp(source);
  final storeStamp = _fileStamp(store);
  if (sourceStamp.size != length ||
      storeStamp.size > totalBytes ||
      FileSystemEntity.identicalSync(storePath, sourcePath)) {
    throw FileSystemException('Unsafe or changed settled range', sourcePath);
  }
  final input = source.openSync();
  late final Uint8List scratch;
  late final String sourceDigest;
  try {
    if (input.lengthSync() != length) {
      throw FileSystemException('Settled range changed size', sourcePath);
    }
    scratch = Uint8List(_scratchCapacity(length));
    // Dart's FileMode.append opens without truncation and starts positioned at
    // EOF, but supports setPosition (unlike writing with POSIX O_APPEND).
    final output = store.openSync(mode: FileMode.append);
    try {
      if (output.lengthSync() != storeStamp.size ||
          _fileStamp(store) != storeStamp) {
        throw FileSystemException(
          'Settled range store changed before writing',
          storePath,
        );
      }
      output.setPositionSync(offset);
      sourceDigest = _copyDigest(
        input,
        length,
        output: output,
        scratch: scratch,
      );
      output.flushSync();
    } finally {
      output.closeSync();
    }
  } finally {
    input.closeSync();
  }
  if (_fileStamp(source) != sourceStamp ||
      _readDigest(store, offset, length, scratch: scratch) != sourceDigest ||
      _fileStamp(source) != sourceStamp) {
    throw FileSystemException('Settled range failed verification', sourcePath);
  }
  return sourceDigest;
}

void _materialize(
  String storePath,
  String destinationPath,
  int offset,
  int length,
  String digest,
) {
  final store = File(storePath);
  final destination = File(destinationPath);
  final original = _fileStamp(store);
  if (offset > original.size || length > original.size - offset) {
    throw FileSystemException('Settled range is missing', storePath);
  }
  _requireDirectory(destination.parent);
  destination.createSync(exclusive: true);
  var done = false;
  try {
    final scratch = Uint8List(_scratchCapacity(length));
    final input = store.openSync();
    try {
      input.setPositionSync(offset);
      final output = destination.openSync(mode: FileMode.writeOnlyAppend);
      try {
        if (_copyDigest(input, length, output: output, scratch: scratch) !=
                digest ||
            _fileStamp(store) != original) {
          throw FileSystemException(
            'Settled range failed verification',
            storePath,
          );
        }
        output.flushSync();
      } finally {
        output.closeSync();
      }
    } finally {
      input.closeSync();
    }
    if (_readDigest(destination, 0, length, scratch: scratch) != digest) {
      throw FileSystemException(
        'Recovered range failed verification',
        destinationPath,
      );
    }
    done = true;
  } finally {
    if (!done) {
      try {
        if (FileSystemEntity.typeSync(destinationPath, followLinks: false) ==
            FileSystemEntityType.file) {
          destination.deleteSync();
        }
      } on FileSystemException {
        // Preserve the verification error. This disposable path is unusable.
      }
    }
  }
}

String _readDigest(File file, int offset, int length, {Uint8List? scratch}) {
  final stamp = _fileStamp(file);
  if (offset > stamp.size || length > stamp.size - offset) {
    throw FileSystemException('Settled range is missing', file.path);
  }
  final input = file.openSync();
  try {
    input.setPositionSync(offset);
    final digest = _copyDigest(input, length, scratch: scratch);
    if (_fileStamp(file) != stamp) {
      throw FileSystemException(
        'Settled range changed while reading',
        file.path,
      );
    }
    return digest;
  } finally {
    input.closeSync();
  }
}

int _scratchCapacity(int length) =>
    length < _bufferBytes ? length : _bufferBytes;

String? _equalExtentDigest(
  RandomAccessFile packed,
  RandomAccessFile original,
  int length,
) {
  // Two read buffers share the same total byte budget as one ordinary hash.
  const maxBytes = _bufferBytes ~/ 2;
  final capacity = length < maxBytes ? length : maxBytes;
  final packedBytes = Uint8List(capacity);
  final originalBytes = Uint8List(capacity);
  final packedWords = packedBytes.buffer.asUint64List(0, capacity ~/ 8);
  final originalWords = originalBytes.buffer.asUint64List(0, capacity ~/ 8);
  final sink = _DigestSink();
  final hash = sha256.startChunkedConversion(sink);
  var remaining = length;
  while (remaining > 0) {
    final count = remaining < capacity ? remaining : capacity;
    if (!_fill(packed, packedBytes, count) ||
        !_fill(original, originalBytes, count)) {
      return null;
    }
    final words = count ~/ 8;
    for (var index = 0; index < words; ++index) {
      if (packedWords[index] != originalWords[index]) return null;
    }
    for (var index = words * 8; index < count; ++index) {
      if (packedBytes[index] != originalBytes[index]) return null;
    }
    hash.add(
      count == capacity
          ? packedBytes
          : Uint8List.sublistView(packedBytes, 0, count),
    );
    remaining -= count;
  }
  hash.close();
  return sink.value.toString();
}

bool _fill(RandomAccessFile input, Uint8List bytes, int count) {
  var actual = 0;
  while (actual < count) {
    final read = input.readIntoSync(bytes, actual, count);
    if (read == 0) return false;
    actual += read;
  }
  return true;
}

String _copyDigest(
  RandomAccessFile input,
  int length, {
  RandomAccessFile? output,
  Uint8List? scratch,
  void Function(List<int>)? onBytes,
}) {
  final buffer = scratch ?? Uint8List(_scratchCapacity(length));
  final sink = _DigestSink();
  final hash = sha256.startChunkedConversion(sink);
  var left = length;
  while (left > 0) {
    final read = input.readIntoSync(
      buffer,
      0,
      left < buffer.length ? left : buffer.length,
    );
    if (read == 0) {
      throw FileSystemException('Settled range ended early', input.path);
    }
    final bytes = read == buffer.length
        ? buffer
        : Uint8List.sublistView(buffer, 0, read);
    hash.add(bytes);
    onBytes?.call(bytes);
    output?.writeFromSync(buffer, 0, read);
    left -= read;
  }
  hash.close();
  return sink.value.toString();
}

({int size, DateTime changed, DateTime modified}) _fileStamp(File file) {
  _requireDirectory(file.parent);
  if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
      FileSystemEntityType.file) {
    throw FileSystemException(
      'Unsafe or missing settled range path',
      file.path,
    );
  }
  final stat = file.statSync();
  if (stat.type != FileSystemEntityType.file) {
    throw FileSystemException(
      'Unsafe or missing settled range path',
      file.path,
    );
  }
  return (size: stat.size, changed: stat.changed, modified: stat.modified);
}

void _requireDirectory(Directory directory) {
  if (FileSystemEntity.typeSync(directory.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw FileSystemException('Unsafe settled range directory', directory.path);
  }
}

final class _DigestSink implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest value) => this.value = value;

  @override
  void close() {}
}
