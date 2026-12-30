import 'dart:async';
import 'dart:isolate';

import 'package:collection/collection.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../services/download_v2/download_v2_models.dart';
import 'application_support.dart';
import 'download_persistence_io.dart';

/// Exclusive owner of the download Hive boxes.
///
/// Synchronous disk calls run only in this worker, so stalled I/O cannot starve
/// persistence and no filesystem work blocks Flutter's UI isolate. Existing
/// Hive formats remain unchanged.
final class DownloadPersistenceWorker {
  DownloadPersistenceWorker._(this.directory, this.documentsDirectory);

  factory DownloadPersistenceWorker.forDirectory(
    String directory, {
    String? documentsDirectory,
  }) {
    final key = p.normalize(p.absolute(directory));
    final documents = documentsDirectory == null
        ? null
        : p.normalize(p.absolute(documentsDirectory));
    final existing = _workers[key];
    if (existing != null) {
      if (documents != null && documents != existing.documentsDirectory) {
        if (existing._connection != null) {
          throw StateError(
            'Download persistence directories changed after startup',
          );
        }
        existing.documentsDirectory = documents;
      }
      return existing;
    }
    return _workers[key] = DownloadPersistenceWorker._(key, documents);
  }

  static final _workers = <String, DownloadPersistenceWorker>{};

  static Future<DownloadPersistenceWorker> application() async {
    final support = await localApplicationSupport();
    final documents = await getApplicationDocumentsDirectory();
    return DownloadPersistenceWorker.forDirectory(
      support.path,
      documentsDirectory: documents.path,
    );
  }

  final String directory;
  String? documentsDirectory;
  final _pending = <int, Completer<dynamic>>{};
  int _nextId = 0;
  Future<SendPort>? _connection;
  ReceivePort? _responses;
  Isolate? _isolate;
  bool _closed = false;
  Future<void>? _closing;

  Future<SendPort> _start() async {
    final ready = Completer<SendPort>();
    final responses = ReceivePort();
    _responses = responses;
    void fail(Object error, StackTrace stack) {
      if (!ready.isCompleted) ready.completeError(error, stack);
      for (final reply in _pending.values) {
        reply.completeError(error, stack);
      }
      _pending.clear();
    }

    responses.listen((dynamic message) {
      if (message is SendPort) {
        ready.complete(message);
      } else if (message is List && message.length == 4) {
        final reply = _pending.remove(message[0]);
        if (message[2] == null) {
          reply?.complete(message[1]);
        } else {
          reply?.completeError(
            message[2] as Object,
            StackTrace.fromString(message[3] as String),
          );
        }
      } else if (!_closed) {
        fail(
          StateError('Download persistence worker stopped: $message'),
          StackTrace.current,
        );
        _closed = true;
        _workers.remove(directory);
        responses.close();
      }
    });
    try {
      _isolate = await Isolate.spawn(
        _downloadPersistenceMain,
        <Object?>[responses.sendPort, directory, documentsDirectory],
        onError: responses.sendPort,
        onExit: responses.sendPort,
      );
    } catch (error, stack) {
      fail(error, stack);
      responses.close();
    }
    return ready.future;
  }

  Future<dynamic> run(String operation, List<Object?> arguments) {
    if (_closing != null || _closed) {
      return Future.error(StateError('Download persistence worker is closed'));
    }
    return _request(operation, arguments);
  }

  Future<dynamic> _request(String operation, List<Object?> arguments) {
    final id = _nextId++;
    final reply = Completer<dynamic>();
    _pending[id] = reply;
    () async {
      try {
        final port = await (_connection ??= _start());
        if (_closed) throw StateError('Download persistence worker is closed');
        port.send(<Object?>[id, operation, arguments]);
      } catch (error, stack) {
        _pending.remove(id)?.completeError(error, stack);
      }
    }();
    return reply.future;
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    if (_closed) return;
    if (_connection != null) await _request('close', const []);
    _closed = true;
    _workers.remove(directory);
    _responses?.close();
    _isolate?.kill(priority: Isolate.immediate);
  }
}

void _downloadPersistenceMain(List<Object?> configuration) {
  final responses = configuration[0] as SendPort;
  final directory = configuration[1] as String;
  final requests = ReceivePort();
  runDownloadPersistenceIo(() async {
    Hive.init(directory);
    responses.send(requests.sendPort);
    // A single awaited dispatch owns Hive boxes so no later mutation can
    // overtake an earlier write/delete/close.
    await for (final dynamic message in requests) {
      final request = message as List;
      final id = request[0] as int;
      final operation = request[1] as String;
      try {
        final result = await _dispatch(
          operation,
          (request[2] as List).cast<Object?>(),
        );
        responses.send(<Object?>[id, result, null, null]);
        if (operation == 'close') {
          requests.close();
          break;
        }
      } catch (error, stack) {
        responses.send(<Object?>[id, null, error, stack.toString()]);
      }
    }
  });
}

List<LogicalDownloadRecordV2> _decodeLogicalRecords(
  Box<dynamic> box, {
  bool capacityOnly = false,
}) {
  final records = <LogicalDownloadRecordV2>[];
  for (final raw in box.values) {
    final record = capacityOnly
        ? LogicalDownloadRecordV2.fromJsonForCapacitySnapshot(raw)
        : LogicalDownloadRecordV2.fromJson(raw);
    if (record != null) records.add(record);
  }
  return records;
}

Future<dynamic> _dispatch(String operation, List<Object?> args) async {
  if (operation == 'close') return Hive.close();
  if (operation == 'hive.deleteBox') {
    return Hive.deleteBoxFromDisk(args[0] as String);
  }
  if (operation == 'hive.safeOpen') {
    await _safeOpenHiveBox(args[0] as String);
    return null;
  }
  if (operation.startsWith('hive.')) {
    final box = await _openHiveBox(args[0] as String);
    switch (operation) {
      case 'hive.open':
        return null;
      case 'hive.get':
        return box.get(args[1]);
      case 'hive.logicalRecord':
        // Point reads use the same decoder as snapshots. Only the detached
        // record crosses the isolate, not the raw persisted map to parse on
        // the UI isolate. Missing rows and decode errors remain distinct.
        return LogicalDownloadRecordV2.fromJson(box.get(args[1]));
      case 'hive.all':
        return box.toMap();
      case 'hive.metadataRows':
        // Keep the legacy download metadata projection on its owning isolate.
        // Preserve the existing Hive map order and transfer only accepted
        // typed rows, without a second conversion on the caller's isolate.
        final projectedRows = <String, Map<String, dynamic>>{};
        for (final entry in box.toMap().entries) {
          final rowKey = entry.key;
          final rawRow = entry.value;
          if (rowKey is! String || rawRow is! Map) continue;
          projectedRows[rowKey] = Map<String, dynamic>.from(rawRow);
        }
        return projectedRows;
      case 'hive.logicalRecords':
        // Decode the fresh snapshot on the isolate that owns the box. Only
        // the typed records cross the port: the box keys and raw Hive maps
        // are not needed on the caller's isolate.
        return _decodeLogicalRecords(box);
      case 'hive.capacityRecords':
        // Still validate every entry in box order, including archived rows:
        // absence/corruption and legacy completion rules must match all().
        // Omit completed models before allocating or transferring them.
        return _decodeLogicalRecords(box, capacityOnly: true);
      case 'hive.batchTitleVideos':
        // Avoid allocating/copying unrelated inventory on the launcher
        // isolate. Small boxes keep the original read path. Even for a large
        // box, decode every row in the same order so malformed unrelated
        // metadata fails exactly like the unfiltered read.
        if (box.length < 32) {
          return (records: _decodeLogicalRecords(box), titleFiltered: false);
        }
        final title = (args[1] as String).trim();
        final records = <LogicalDownloadRecordV2>[];
        for (final raw in box.values) {
          final record = LogicalDownloadRecordV2.fromJson(raw);
          // The decoder already trims the persisted media ID.
          if (record != null &&
              record.mediaKind == DownloadMediaKind.videoEpisode &&
              record.mediaId == title) {
            records.add(record);
          }
        }
        return (records: records, titleFiltered: true);
      case 'hive.admissionRecords':
        // Preserve the logical decoder's validation (including legacy fields
        // and errors), but do not allocate models that cannot enter the queue.
        final waiting = <LogicalDownloadRecordV2>[];
        for (final raw in box.values) {
          final record = LogicalDownloadRecordV2
              .fromJsonForAdmissionSnapshot(raw);
          if (record != null) waiting.add(record);
        }
        return waiting;
      case 'hive.put':
        return box.put(args[1], args[2]);
      case 'hive.delete':
        return box.delete(args[1]);
      case 'hive.deleteIfUnchanged':
        if (!const DeepCollectionEquality().equals(box.get(args[1]), args[2])) {
          return false;
        }
        await box.delete(args[1]);
        return true;
      case 'hive.patch':
        final current = box.get(args[1]);
        if (current == null) return null;
        return box.put(
          args[1],
          Map<String, dynamic>.from(current as Map)
            ..addAll(Map<String, dynamic>.from(args[2] as Map)),
        );
      case 'hive.compact':
        return box.compact();
      case 'hive.flush':
        return box.flush();
      default:
        throw StateError('Unsupported Hive operation: $operation');
    }
  }
  throw StateError('Unsupported download persistence operation: $operation');
}

Future<Box<dynamic>> _openHiveBox(String name) async {
  // The serialized worker owns every open/close, so an already-open box
  // needs no coalesced open futures. Keep the paired cold path for Hive errors.
  if (Hive.isBoxOpen(name)) return Hive.box<dynamic>(name);
  final opening = Hive.openBox<dynamic>(name);
  // Hive 2 also errors an internal coalescing future on a failed open. Observe
  // that future through a second coalesced call so it cannot kill the worker;
  // callers still receive the original opening failure below.
  Hive.openBox<dynamic>(name).ignore();
  try {
    return await opening;
  } catch (_) {
    // Hive also starts close without awaiting it. Our synchronous worker IO
    // settles in microtasks; let it release the old lock before any retry.
    await Future<void>.delayed(Duration.zero);
    rethrow;
  }
}

Future<Box<dynamic>> _safeOpenHiveBox(String name) async {
  try {
    return await _openHiveBox(name);
  } catch (_) {
    // Preserve StorageService's existing metadata salvage/reset behavior.
    // Ordinary logical-record opens never use this destructive fallback.
    final salvaged = <dynamic, dynamic>{};
    try {
      final recovery = await _openHiveBox(name);
      salvaged.addAll(recovery.toMap());
      await recovery.close();
    } catch (_) {
      // Hive's default crash recovery could not read this metadata box.
    }
    try {
      await Hive.deleteBoxFromDisk(name);
    } catch (_) {
      // The final open below still reports a persistent filesystem failure.
    }
    final fresh = await _openHiveBox(name);
    if (salvaged.isNotEmpty) await fresh.putAll(salvaged);
    return fresh;
  }
}
