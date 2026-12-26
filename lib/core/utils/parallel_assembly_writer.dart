import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

/// Each assembly boundary rechecks the live part with one filesystem request.
Future<bool> assemblyPartMatchesLength(File file, int expectedBytes) async {
  final stat = await file.stat();
  return stat.type == FileSystemEntityType.file && stat.size == expectedBytes;
}

/// Keep the same bounded block on ordinary reads. At a range boundary,
/// request at most one excess byte so a mutated source still fails closed.
int assemblyReadLimit(int blockBytes, int rangeRemaining, int totalRemaining) {
  final remaining = rangeRemaining < totalRemaining
      ? rangeRemaining
      : totalRemaining;
  return remaining >= blockBytes ? blockBytes : remaining + 1;
}

typedef AssemblyRangeLength = ({String path, int bytes});

/// Read-only preflight for several already owned ranges. The assembly loop
/// still independently rechecks each path immediately before granting writes.
Future<bool> assemblyWorkerMatchesLengths(List<AssemblyRangeLength> ranges) =>
    Isolate.run(() {
      for (final range in ranges) {
        final stat = File(range.path).statSync();
        if (stat.type != FileSystemEntityType.file ||
            stat.size != range.bytes) {
          return false;
        }
      }
      return true;
    });

bool _assemblyComparisonLeased = false;

/// Compare a legacy marker-free target with every exact settled source range.
/// The caller has already checked source writer ownership. This read-only job
/// retains two bounded buffers and does not send any media bytes to the UI.
/// An already busy worker budget returns null for the existing async fallback.
Future<bool?> tryAssemblyWorkerMatchesRanges(
  String target,
  List<({String path, int bytes})> ranges,
  int totalBytes,
) async {
  if (_assemblyComparisonLeased) return null;
  _assemblyComparisonLeased = true;
  try {
    return await Isolate.run(() => _assemblyRangesMatch(target, ranges, totalBytes));
  } finally {
    _assemblyComparisonLeased = false;
  }
}

bool _assemblyRangesMatch(
  String target,
  List<({String path, int bytes})> ranges,
  int totalBytes,
) {
  RandomAccessFile? output;
  try {
    if (FileSystemEntity.typeSync(target, followLinks: false) !=
        FileSystemEntityType.file) {
      return false;
    }
    output = File(target).openSync();
    final sourceBytes = Uint8List(64 * 1024);
    final targetBytes = Uint8List(sourceBytes.length);
    final sourceWords = sourceBytes.buffer.asUint64List();
    final targetWords = targetBytes.buffer.asUint64List();
    for (final range in ranges) {
      final source = File(range.path);
      if (FileSystemEntity.typeSync(range.path, followLinks: false) !=
              FileSystemEntityType.file ||
          source.lengthSync() != range.bytes) {
        return false;
      }
      final input = source.openSync();
      try {
        while (true) {
          final count = input.readIntoSync(sourceBytes);
          if (count == 0) break;
          if (output.readIntoSync(targetBytes, 0, count) != count) return false;
          // Equality is independent of host byte order. Compare the full
          // machine words first, then include every trailing byte.
          final words = count ~/ 8;
          var word = 0;
          if (words >= 4096) {
            // Preserve the quick first mismatch and leave short tails on the
            // single-word path. Group the remaining full words four at a time.
            if (sourceWords[0] != targetWords[0]) return false;
            for (word = 1; word <= words - 4; word += 4) {
              final diff =
                  (sourceWords[word] ^ targetWords[word]) |
                  (sourceWords[word + 1] ^ targetWords[word + 1]) |
                  (sourceWords[word + 2] ^ targetWords[word + 2]) |
                  (sourceWords[word + 3] ^ targetWords[word + 3]);
              if (diff != 0) return false;
            }
          }
          for (; word < words; word++) {
            if (sourceWords[word] != targetWords[word]) return false;
          }
          for (var index = words * 8; index < count; index++) {
            if (sourceBytes[index] != targetBytes[index]) return false;
          }
        }
      } finally {
        input.closeSync();
      }
    }
    return output.positionSync() == totalBytes;
  } on FileSystemException {
    return false;
  } finally {
    try {
      output?.closeSync();
    } catch (_) {}
  }
}

typedef AssemblySourceStamp = ({int bytes, DateTime modified, DateTime changed});

/// A live, no-follow snapshot. This is only for invalidating disposable
/// early copies, never recovery or content/range authority.
AssemblySourceStamp? _assemblySourceStamp(String path) {
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.file) {
    return null;
  }
  final stat = File(path).statSync();
  return stat.type == FileSystemEntityType.file
      ? (bytes: stat.size, modified: stat.modified, changed: stat.changed)
      : null;
}

/// A staging writer used only while one serialized download owns assembly.
/// The coordinator still grants each range separately after checking headroom.
/// Only range paths and results, never file contents, cross to the caller.
final class ParallelAssemblyWriter {
  ParallelAssemblyWriter._(
    this._isolate,
    this._inbox,
    this._replies,
    this._commands,
    this._progressive,
    this._abort,
  );

  // A second active assembly retains its existing streaming path rather
  // than creating another worker isolate on resource-constrained devices.
  static bool _leased = false;
  // Do not starve the established final-copy isolate for a different episode
  // while a speculative copy session is waiting on network I/O.
  static bool _progressiveLeased = false;

  final Isolate _isolate;
  final ReceivePort _inbox;
  final StreamIterator<dynamic> _replies;
  final SendPort _commands;
  final bool _progressive;
  final SendPort? _abort;

  bool _stopped = false;

  static Future<ParallelAssemblyWriter?> tryOpen(
    String path,
    int size,
    int bufferBytes, {
    bool progressive = false,
  }) async {
    if (progressive ? _progressiveLeased : _leased) return null;
    if (progressive) {
      _progressiveLeased = true;
    } else {
      _leased = true;
    }
    final inbox = ReceivePort();
    final replies = StreamIterator<dynamic>(inbox);
    Isolate? isolate;
    try {
      isolate = await Isolate.spawn(
        _assemblyWriterMain,
        (inbox.sendPort, path, size, bufferBytes, progressive),
        onError: inbox.sendPort,
        onExit: inbox.sendPort,
        debugName: 'parallel-assembly-writer',
      );
      final (commands, abort) = await _receive(replies) as (SendPort, SendPort?);
      return ParallelAssemblyWriter._(
        isolate, inbox, replies, commands, progressive, abort,
      );
    } catch (error) {
      try {
        isolate?.kill(priority: Isolate.immediate);
        inbox.close();
        await replies.cancel();
      } finally {
        if (progressive) {
          _progressiveLeased = false;
        } else {
          _leased = false;
        }
      }
      if (error is _WriterStopped) {
        throw const FileSystemException('Assembly writer failed to start');
      }
      rethrow;
    }
  }

  static Future<Object?> _receive(StreamIterator<dynamic> replies) async {
    if (!await replies.moveNext()) {
      throw const _WriterStopped();
    }
    final reply = replies.current;
    if (reply is (Object?, FileSystemException, StackTrace)) {
      Error.throwWithStackTrace(reply.$2, reply.$3);
    }
    if (reply case (final Object? value, null, null)) return value;
    // Isolate errors (a list of strings) or an early exit (null) must neither
    // hang a serialized parent nor be taken as a successful range write.
    // Wait for the exit notification so cleanup cannot race its output fd.
    if (reply is List) await replies.moveNext();
    throw const _WriterStopped();
  }

  Future<Object?> _request(Object command) async {
    _commands.send(command);
    try {
      return await _receive(_replies);
    } on _WriterStopped {
      _stopped = true;
      throw const FileSystemException('Assembly writer stopped before reply');
    }
  }

  Future<bool> copy(String path, int bytes) async =>
      await _request((path, bytes)) as bool;

  /// Copy only a completed range. The worker caps both reads and offsets;
  /// the coordinator grants distinct extents and retains every original.
  Future<AssemblySourceStamp?> copyAt(String path, int offset, int bytes) async =>
      await _request((path, offset, bytes)) as AssemblySourceStamp?;

  /// Nonblocking signal; the worker checks between bounded I/O batches.
  void abortProgressiveCopy() => _abort?.send(null);

  /// Check all copied original paths in one worker dispatch.
  Future<bool> sourcesUnchanged(Map<String, AssemblySourceStamp> sources) async =>
      await _request(sources) as bool;

  Future<void> flush() async {
    await _request(true);
  }

  Future<void> close() => _close();

  /// Flush settled assembly bytes and release the worker in one request.
  Future<void> flushAndClose() => _close(flush: true);

  Future<void> _close({bool flush = false}) async {
    try {
      if (!_stopped) await _request(flush ? #flushAndClose : false);
    } finally {
      try {
        _inbox.close();
        await _replies.cancel();
      } finally {
        _isolate.kill(priority: Isolate.immediate);
        if (_progressive) {
          _progressiveLeased = false;
        } else {
          _leased = false;
        }
      }
    }
  }
}

class _WriterStopped implements Exception {
  const _WriterStopped();
}

Future<void> _assemblyWriterMain(
  (SendPort replies, String path, int size, int bufferBytes, bool progressive) startup,
) async {
  final (replies, path, size, bufferBytes, progressive) = startup;
  final commands = ReceivePort();
  final abort = progressive ? ReceivePort() : null;
  var abortRequested = false;
  abort?.listen((_) => abortRequested = true);
  RandomAccessFile? output;
  var createdStage = false;
  try {
    try {
      final stage = File(path);
      if (progressive) {
        stage.createSync(exclusive: true);
        createdStage = true;
      }
      output = stage.openSync(mode: FileMode.write);
      if (!progressive) {
        output.truncateSync(size);
        output.setPositionSync(0);
      }
    } on FileSystemException catch (error, stack) {
      try {
        output?.closeSync();
      } finally {
        output = null;
        if (createdStage) {
          try {
            if (FileSystemEntity.typeSync(path, followLinks: false) ==
                FileSystemEntityType.file) File(path).deleteSync();
          } on FileSystemException {
            // Final assembly can recover a leftover disposable stage.
          }
        }
        replies.send((null, error, stack));
      }
      return;
    }
    final extents = <int, int>{};
    final buffer = Uint8List(bufferBytes);
    var remainingAssemblyBytes = size;
    replies.send(((commands.sendPort, abort?.sendPort), null, null));
    await for (final command in commands) {
      try {
        if (command == #flushAndClose) {
          try {
            output!.flushSync();
          } finally {
            // The coordinator already treated a close after flush as cleanup.
            // Retain a flush error even if closing that handle also fails.
            try {
              output?.closeSync();
            } catch (_) {}
            output = null;
          }
          replies.send((null, null, null));
          break;
        }
        if (command == false) {
          output!.closeSync();
          output = null;
          replies.send((null, null, null));
          break;
        }
        if (command == true) {
          output!.flushSync();
          replies.send((null, null, null));
          continue;
        }
        if (command is Map<String, AssemblySourceStamp>) {
          replies.send((
            command.entries.every((e) => _assemblySourceStamp(e.key) == e.value),
            null, null,
          ));
          continue;
        }
        if (command case (final String source, final int offset, final int bytes)) {
          if (!progressive || offset < 0 || bytes <= 0 || offset > size - bytes ||
              source == path || extents.entries.any(
                (e) => offset < e.value && e.key < offset + bytes,
              )) {
            replies.send((null, null, null));
            continue;
          }
          final before = _assemblySourceStamp(source);
          if (before == null || before.bytes != bytes) {
            replies.send((null, null, null));
            continue;
          }
          final input = File(source).openSync();
          var remaining = bytes;
          var bytesSinceYield = 0;
          var grew = false;
          try {
            output!.setPositionSync(offset);
            while (!abortRequested) {
              final copied = input.readIntoSync(
                buffer, 0, assemblyReadLimit(buffer.length, remaining, remaining),
              );
              if (copied == 0) break;
              if (copied > remaining) {
                grew = true;
                break;
              }
              output.writeFromSync(buffer, 0, copied);
              remaining -= copied;
              bytesSinceYield += copied;
              if (bytesSinceYield >= 4 * 1024 * 1024) {
                bytesSinceYield = 0;
                await Future<void>.delayed(Duration.zero);
              }
            }
          } finally {
            input.closeSync();
          }
          final after = _assemblySourceStamp(source);
          final settled = !abortRequested && !grew && remaining == 0 && before == after;
          if (settled) extents[offset] = offset + bytes;
          replies.send((settled ? before : null, null, null));
          continue;
        }
        final (sourcePath, bytes) = command as (String, int);
        if (progressive) {
          replies.send((false, null, null));
          continue;
        }
        final input = File(sourcePath).openSync();
        var remainingPartBytes = bytes;
        var oversized = false;
        try {
          while (true) {
            final length = input.readIntoSync(buffer);
            if (length == 0) break;
            if (length > remainingPartBytes ||
                length > remainingAssemblyBytes) {
              oversized = true;
              break;
            }
            output!.writeFromSync(buffer, 0, length);
            remainingPartBytes -= length;
            remainingAssemblyBytes -= length;
          }
        } finally {
          input.closeSync();
        }
        replies.send((remainingPartBytes == 0 && !oversized, null, null));
      } on FileSystemException catch (error, stack) {
        replies.send((null, error, stack));
      }
    }
  } finally {
    commands.close();
    abort?.close();
    output?.closeSync();
  }
}
