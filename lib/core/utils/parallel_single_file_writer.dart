import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// A half-open, byte-addressed interval in one resource.
typedef ParallelSingleFileExtent = ({int offset, int length});

/// The sole app-side writer of a private parallel download staging file.
///
/// The transport must already have validated response identity and exact
/// Content-Range before passing a body here. Native download tasks must never
/// target [file]: import only their verified, settled outputs. One coordinator
/// in one isolate owns the private path across open/close and publishes it
/// only after finish. The in-isolate lease catches accidental double opens.
final class ParallelSingleFileWriter {
  ParallelSingleFileWriter._(
    this.file,
    this.totalBytes,
    this._leaseKey,
    this._output,
    List<ParallelSingleFileExtent> committed,
  ) {
    for (final extent in committed) {
      _record(extent);
    }
  }

  static const int _blockBytes = 256 * 1024;
  static final _leases = <String>{};

  final File file;
  final int totalBytes;
  final String _leaseKey;
  final RandomAccessFile _output;
  final _committed = <ParallelSingleFileExtent>[];
  final _active = <int, _RangeWrite>{};
  Future<void> _pending = Future<void>.value();
  Future<void>? _closing;
  bool _fenced = false;
  bool _checkpointUncertain = false;
  int _committedBytes = 0;

  int get committedBytes => _committedBytes;

  /// File length alone is not evidence that sparse holes have been filled.
  bool get isComplete => _committedBytes == totalBytes;

  /// The parent directory must exist and be private to the coordinator.
  ///
  /// On resume [committedRanges] must come from the exact resource/generation
  /// checkpoint, never from file size. Uncredited bytes can be overwritten.
  /// A missing or truncated staging file is rejected rather than fabricated.
  static Future<ParallelSingleFileWriter> open({
    required File file,
    required int totalBytes,
    required bool resume,
    Iterable<ParallelSingleFileExtent> committedRanges =
        const <ParallelSingleFileExtent>[],
  }) async {
    if (totalBytes <= 0) {
      throw ArgumentError.value(totalBytes, 'totalBytes', 'Must be positive');
    }
    final committed = committedRanges.toList()
      ..sort((a, b) => a.offset.compareTo(b.offset));
    if (!resume && committed.isNotEmpty) {
      throw ArgumentError('A fresh staging file cannot have committed bytes');
    }
    var highWater = 0;
    for (final extent in committed) {
      _validateExtent(extent, totalBytes);
      if (extent.offset < highWater) {
        throw ArgumentError('Overlapping checkpoint extents');
      }
      highWater = extent.offset + extent.length;
    }

    final absolute = file.absolute;
    final name = absolute.uri.pathSegments.last;
    if (name.isEmpty || name == '.' || name == '..') {
      throw ArgumentError.value(file.path, 'file', 'Expected a file path');
    }
    final parent = Directory(await absolute.parent.resolveSymbolicLinks());
    final outputFile = File.fromUri(
      parent.uri.resolveUri(Uri(pathSegments: <String>[name])),
    );
    final path = outputFile.path;
    final leaseKey = Platform.isWindows || Platform.isMacOS || Platform.isIOS
        ? path.toLowerCase()
        : path;
    if (!_leases.add(leaseKey)) {
      throw StateError('The staging file already has a writer');
    }

    RandomAccessFile? handle;
    try {
      if (!resume) {
        await outputFile.create(exclusive: true);
      }
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
        throw FileSystemException('Expected a regular staging file', path);
      }
      // Dart's append mode is nontruncating and seekable. It starts at EOF;
      // each block below sets its own explicit file position before writing.
      handle = await outputFile.open(mode: FileMode.append);
      final size = await handle.length();
      if (size < highWater || size > totalBytes) {
        throw FileSystemException(
          'Staging size disagrees with checkpoint',
          path,
        );
      }
      return ParallelSingleFileWriter._(
        outputFile,
        totalBytes,
        leaseKey,
        handle,
        committed,
      );
    } catch (error, stack) {
      // A failed close leaves this process's writer ownership uncertain. Do
      // not release the lease if the descriptor might still be open.
      try {
        await handle?.close();
        _leases.remove(leaseKey);
      } catch (_) {}
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// Ingests a package-owned path after the native writer has closed it.
  /// The source is not modified or deleted. Delete it only after this future
  /// succeeds, so a failed copy/checkpoint can replay the settled range.
  Future<void> copySettledPart({
    required File part,
    required int offset,
    required int length,
    required Future<void> Function() commit,
    bool Function()? canWrite,
  }) => writeRange(
    offset: offset,
    length: length,
    source: _readSettledPart(part, length),
    commit: commit,
    canWrite: canWrite,
  );

  /// Streams one exact, independently owned extent.
  ///
  /// Sources are backpressured per chunk, and seek + write are serialized
  /// across sources; no complete range is buffered here. [commit] runs after
  /// the entire span is present and the output has been flushed. It persists
  /// this exact extent in the caller's checkpoint, without reentering the
  /// writer. If it throws, close and reopen using durable checkpoint evidence
  /// before attempting more writes. [canWrite] fences later I/O and new
  /// commits, but cannot undo a checkpoint transaction already in progress.
  Future<void> writeRange({
    required int offset,
    required int length,
    required Stream<List<int>> source,
    required Future<void> Function() commit,
    bool Function()? canWrite,
  }) async {
    _checkCanWrite(canWrite);
    final extent = (offset: offset, length: length);
    _validateExtent(extent, totalBytes);
    if (_committed.any((other) => _overlaps(extent, other)) ||
        _active.values.any((other) => _overlaps(extent, other.extent))) {
      throw StateError('Range overlaps an active or committed extent');
    }
    final write = _RangeWrite(extent);
    _active[offset] = write;
    try {
      final iterator = StreamIterator<List<int>>(source);
      write.iterator = iterator;
      var written = 0;
      while (true) {
        _checkCanWrite(canWrite);
        if (!await iterator.moveNext()) break;
        final chunk = iterator.current;
        if (chunk.length > length - written) {
          throw FormatException('Range body exceeds $length bytes');
        }
        for (var start = 0; start < chunk.length;) {
          final end = math.min(start + _blockBytes, chunk.length);
          final position = offset + written;
          await _serialize(() async {
            _checkCanWrite(canWrite);
            await _output.setPosition(position);
            _checkCanWrite(canWrite);
            await _output.writeFrom(chunk, start, end);
          });
          written += end - start;
          start = end;
        }
      }
      _checkCanWrite(canWrite);
      if (written != length) {
        throw FormatException('Range body is $written bytes, expected $length');
      }
      await _serialize(() async {
        _checkCanWrite(canWrite);
        await _output.flush();
        _checkCanWrite(canWrite);
        try {
          await commit();
        } catch (_) {
          // A storage error can occur after an atomic checkpoint has taken
          // effect. Only on-disk recovery may settle which extents won.
          _checkpointUncertain = true;
          rethrow;
        }
        _record(extent);
      });
    } finally {
      _active.remove(offset);
      await write.cancelSource();
    }
  }

  /// Closes complete staging for the caller's exclusive publication step.
  ///
  /// This operation never renames or overwrites the user's destination.
  Future<File> finish() async {
    _checkCanWrite(null);
    if (!isComplete || _active.isNotEmpty) {
      throw StateError('Cannot publish a staging file with uncommitted ranges');
    }
    await _beginClose(verifyComplete: true);
    return file;
  }

  /// Fences new I/O, cancels remaining inputs, and drains in-flight file I/O.
  /// It never deletes staging or clears the caller's checkpoint.
  Future<void> close() => _beginClose(verifyComplete: false);

  Future<void> _beginClose({required bool verifyComplete}) {
    final closing = _closing;
    if (closing != null) return closing;
    // Fence synchronously; a producer's cancellation callback can reenter.
    _fenced = true;
    final completion = Completer<void>();
    _closing = completion.future;
    completion.complete(_dispose(verifyComplete: verifyComplete));
    return completion.future;
  }

  Future<void> _dispose({required bool verifyComplete}) async {
    try {
      for (final write in _active.values.toList(growable: false)) {
        // A producer's asynchronous cancellation must not hold the file
        // descriptor hostage. All later queued I/O observes the close fence.
        unawaited(write.cancelSource());
      }
      await _pending;
      if (verifyComplete) {
        if (await _output.length() != totalBytes ||
            await FileSystemEntity.type(file.path, followLinks: false) !=
                FileSystemEntityType.file) {
          throw FileSystemException(
            'Completed staging size changed',
            file.path,
          );
        }
        await _output.flush();
      }
    } finally {
      await _output.close();
      _leases.remove(_leaseKey);
    }
  }

  Stream<List<int>> _readSettledPart(File part, int length) async* {
    if (await FileSystemEntity.type(part.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await FileSystemEntity.identical(part.path, file.path)) {
      throw FileSystemException('Expected a distinct settled part', part.path);
    }
    final input = await part.open();
    try {
      if (await input.length() != length) {
        throw FormatException('Settled part is not $length bytes');
      }
      final bytes = Uint8List(math.min(length, _blockBytes));
      var remaining = length;
      while (remaining > 0) {
        final count = await input.readInto(
          bytes,
          0,
          math.min(bytes.length, remaining),
        );
        if (count == 0) {
          throw const FormatException('Settled part was truncated during copy');
        }
        remaining -= count;
        yield Uint8List.sublistView(bytes, 0, count);
      }
      if (await input.length() != length) {
        throw const FormatException('Settled part changed size during copy');
      }
    } finally {
      await input.close();
    }
  }

  void _checkCanWrite(bool Function()? canWrite) {
    if (_fenced || _checkpointUncertain || canWrite?.call() == false) {
      throw StateError('Staging writer no longer owns this write');
    }
  }

  Future<void> _serialize(Future<void> Function() action) {
    final next = _pending.then((_) => action());
    _pending = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  static void _validateExtent(ParallelSingleFileExtent extent, int size) {
    if (extent.offset < 0 ||
        extent.offset >= size ||
        extent.length <= 0 ||
        extent.length > size - extent.offset) {
      throw ArgumentError.value(extent, 'extent', 'Outside the staging file');
    }
  }

  static bool _overlaps(
    ParallelSingleFileExtent first,
    ParallelSingleFileExtent second,
  ) =>
      first.offset < second.offset + second.length &&
      second.offset < first.offset + first.length;

  void _record(ParallelSingleFileExtent extent) {
    _committedBytes += extent.length;
    var start = extent.offset;
    var end = start + extent.length;
    final index = _committed.indexWhere(
      (other) => other.offset + other.length >= start,
    );
    if (index < 0) {
      _committed.add(extent);
      return;
    }
    var next = index;
    while (next < _committed.length && _committed[next].offset <= end) {
      final adjacent = _committed[next++];
      start = math.min(start, adjacent.offset);
      end = math.max(end, adjacent.offset + adjacent.length);
    }
    _committed.replaceRange(index, next, <ParallelSingleFileExtent>[
      (offset: start, length: end - start),
    ]);
  }
}

final class _RangeWrite {
  _RangeWrite(this.extent);

  final ParallelSingleFileExtent extent;
  StreamIterator<List<int>>? iterator;

  Future<void> cancelSource() async {
    final source = iterator;
    iterator = null;
    // Do not mask the real write or source failure during file cleanup.
    try {
      await source?.cancel();
    } catch (_) {}
  }
}
