import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/platform/platform_capabilities.dart';
import 'package:animewitcher/core/services/download_v2/download_transport_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_transport_v2.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_manifest_v2.dart';
import 'package:animewitcher/core/services/gopeed/gopeed_android_foreground_service.dart';
import 'package:animewitcher/core/services/gopeed/gopeed_client.dart';
import 'package:animewitcher/core/services/gopeed/gopeed_download_gateway.dart';
import 'package:animewitcher/core/services/gopeed/gopeed_models.dart';
import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:hive_flutter/hive_flutter.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/manga_image_fixtures.dart';

final class _SupportPaths extends PathProviderPlatform {
  _SupportPaths(this.path);
  String path;
  Object? failure;
  int calls = 0;

  @override
  Future<String?> getApplicationSupportPath() async {
    calls++;
    final error = failure;
    if (error != null) throw error;
    return path;
  }
}

final class _FakeTaskRecord {
  _FakeTaskRecord({
    required this.id,
    required this.url,
    required this.savePath,
    required this.fileName,
    required this.headers,
    required this.labels,
    required this.connections,
    required this.total,
    this.status = GopeedTaskStatus.running,
    this.downloaded = 0,
  });

  final String id;
  String url;
  String savePath;
  String fileName;
  Map<String, String> headers;
  Map<String, String> labels;
  int connections;
  int total;
  GopeedTaskStatus status;
  int downloaded;
  int speed = 0;
  String? errorCode;
  String? errorDetail;

  Map<String, dynamic> toTaskJson() => <String, dynamic>{
    'id': id,
    'protocol': 'http',
    'name': fileName,
    'status': status.wireName,
    if (errorCode != null || errorDetail != null)
      'error': <String, dynamic>{
        'code': errorCode ?? '',
        'detail': errorDetail ?? '',
      },
    'progress': <String, dynamic>{
      'downloaded': downloaded,
      'speed': speed,
    },
    'meta': <String, dynamic>{
      'req': <String, dynamic>{
        'url': url,
        'extra': <String, dynamic>{'header': headers},
        'labels': labels,
      },
      'opts': <String, dynamic>{
        'path': savePath,
        'name': fileName,
        'extra': <String, dynamic>{'connections': connections},
      },
      'res': <String, dynamic>{'size': total},
    },
  };

  Map<String, dynamic> toStatusJson() => <String, dynamic>{
    'status': status.wireName,
    'downloaded': downloaded,
    'total': total,
    'speed': speed,
    'files': <Map<String, dynamic>>[
      <String, dynamic>{'index': 0, 'size': total, 'downloaded': downloaded},
    ],
  };
}

const _earlyEventWindow = bool.fromEnvironment(
  'AW_EARLY_EVENT_WINDOW',
  defaultValue: true,
);

const _summaryScanPruned = bool.fromEnvironment(
  'AW_GOPEED_SUMMARY_SCAN_PRUNE',
  defaultValue: true,
);

const _summaryActiveCacheEnabled = bool.fromEnvironment(
  'AW_GOPEED_ACTIVE_SUMMARY_CACHE',
  defaultValue: true,
);

final class _CreateReplyGate {
  final entered = Completer<String>();
  final release = Completer<void>();
}

final class _FakeGopeedTransport implements GopeedTransport {
  final Map<String, _FakeTaskRecord> tasks = <String, _FakeTaskRecord>{};
  final StreamController<GopeedTaskEvent> _events =
      StreamController<GopeedTaskEvent>.broadcast();
  final List<String> deleteQueries = <String>[];
  final startConfigs = <GopeedStartConfig>[];
  final List<Map<String, dynamic>> createPayloads = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> patchPayloads = <Map<String, dynamic>>[];
  bool emitEarlyStartBeforeCreateReturns = false;
  int _nextId = 1;
  bool started = false;
  int stopCalls = 0;
  int statusPolls = 0;
  List<(String, String, String, String)>? requestTrace;
  String? nextRawStatusReply;
  String? nextRawListReply;
  Completer<void>? nextStatusGate;
  final createReplyGates = <_CreateReplyGate>[];

  void emit(GopeedTaskEvent event) => _events.add(event);

  @override
  Future<int> start(GopeedStartConfig config) async {
    startConfigs.add(config);
    started = true;
    return 0;
  }

  @override
  Future<void> stop() async {
    started = false;
    stopCalls++;
  }

  @override
  Stream<GopeedTaskEvent> get taskEvents => _events.stream;

  @override
  Future<void> subscribeTaskEvents(Set<GopeedTaskEventType> events) async {}

  @override
  Future<String> invoke(
    String method,
    String path, {
    String query = '',
    String body = '',
  }) async {
    requestTrace?.add((method, path, query, body));
    Map<String, dynamic> ok(Object? data) => <String, dynamic>{
      'code': 0,
      'msg': '',
      'data': data,
    };
    Map<String, dynamic> notFound() => <String, dynamic>{
      'code': GopeedRespCode.taskNotFound,
      'msg': 'task not found',
      'data': null,
    };

    if (method == 'PUT' && path == '/api/v1/config') {
      return jsonEncode(ok(null));
    }
    if (method == 'POST' && path == '/api/v1/tasks') {
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      createPayloads.add(decoded);
      final req = decoded['req'] as Map<String, dynamic>;
      final opts = decoded['opts'] as Map<String, dynamic>;
      final reqExtra = (req['extra'] as Map?)?.cast<String, dynamic>();
      final optsExtra = (opts['extra'] as Map?)?.cast<String, dynamic>();
      final id = 'gp_${_nextId++}';
      tasks[id] = _FakeTaskRecord(
        id: id,
        url: req['url'] as String,
        savePath: opts['path'] as String? ?? '',
        fileName: opts['name'] as String? ?? '',
        headers:
            ((reqExtra?['header'] as Map?) ?? const <String, dynamic>{})
                .map((k, v) => MapEntry(k.toString(), v.toString())),
        labels:
            ((req['labels'] as Map?) ?? const <String, dynamic>{})
                .map((k, v) => MapEntry(k.toString(), v.toString())),
        connections: (optsExtra?['connections'] as num?)?.toInt() ?? 1,
        total: (opts['size'] as num?)?.toInt() ?? 0,
      );
      if (emitEarlyStartBeforeCreateReturns) {
        emit(GopeedTaskEvent(type: GopeedTaskEventType.start, taskId: id));
      }
      if (createReplyGates.isNotEmpty) {
        final gate = createReplyGates.removeAt(0);
        gate.entered.complete(id);
        await gate.release.future;
      }
      return jsonEncode(ok(id));
    }
    if (method == 'GET' && path == '/api/v1/tasks') {
      final override = nextRawListReply;
      nextRawListReply = null;
      if (override != null) return override;
      return jsonEncode(
        ok(tasks.values.map((t) => t.toTaskJson()).toList(growable: false)),
      );
    }
    final statusMatch = RegExp(r'^/api/v1/tasks/([^/]+)/status$').firstMatch(path);
    if (method == 'GET' && statusMatch != null) {
      statusPolls++;
      final task = tasks[Uri.decodeComponent(statusMatch.group(1)!)];
      final override = nextRawStatusReply;
      nextRawStatusReply = null;
      final response = override ?? jsonEncode(
        task == null ? notFound() : ok(task.toStatusJson()),
      );
      final gate = nextStatusGate;
      nextStatusGate = null;
      if (gate != null) await gate.future;
      return response;
    }
    final pauseMatch = RegExp(r'^/api/v1/tasks/([^/]+)/pause$').firstMatch(path);
    if (method == 'PUT' && pauseMatch != null) {
      final task = tasks[Uri.decodeComponent(pauseMatch.group(1)!)];
      if (task == null) return jsonEncode(notFound());
      task.status = GopeedTaskStatus.pause;
      task.speed = 0;
      return jsonEncode(ok(null));
    }
    final contMatch =
        RegExp(r'^/api/v1/tasks/([^/]+)/continue$').firstMatch(path);
    if (method == 'PUT' && contMatch != null) {
      final task = tasks[Uri.decodeComponent(contMatch.group(1)!)];
      if (task == null) return jsonEncode(notFound());
      task.status = GopeedTaskStatus.running;
      return jsonEncode(ok(null));
    }
    final taskMatch = RegExp(r'^/api/v1/tasks/([^/]+)$').firstMatch(path);
    if (taskMatch != null) {
      final id = Uri.decodeComponent(taskMatch.group(1)!);
      final task = tasks[id];
      if (method == 'GET') {
        return jsonEncode(task == null ? notFound() : ok(task.toTaskJson()));
      }
      if (method == 'PATCH') {
        if (task == null) return jsonEncode(notFound());
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        patchPayloads.add(decoded);
        final req = decoded['req'] as Map<String, dynamic>?;
        if (req != null) {
          if (req['url'] is String) task.url = req['url'] as String;
          final extra = (req['extra'] as Map?)?.cast<String, dynamic>();
          final header = (extra?['header'] as Map?)?.cast<String, dynamic>();
          if (header != null) {
            for (final entry in header.entries) {
              task.headers[entry.key] = entry.value.toString();
            }
          }
        }
        final opts = decoded['opts'] as Map<String, dynamic>?;
        if (opts != null && opts['size'] is int) {
          task.total = opts['size'] as int;
        }
        return jsonEncode(ok(null));
      }
      if (method == 'DELETE') {
        deleteQueries.add(query);
        if (task == null) return jsonEncode(notFound());
        tasks.remove(id);
        return jsonEncode(ok(null));
      }
    }
    return jsonEncode(<String, dynamic>{
      'code': GopeedRespCode.error,
      'msg': 'unhandled $method $path',
      'data': null,
    });
  }

  @override
  Future<GopeedApiServerOperationResult> getApiServerState() async =>
      const GopeedApiServerOperationResult();

  @override
  Future<GopeedApiServerOperationResult> startApiServer() async =>
      const GopeedApiServerOperationResult();

  @override
  Future<GopeedApiServerOperationResult> stopApiServer() async =>
      const GopeedApiServerOperationResult();

  @override
  Future<GopeedApiServerOperationResult> restartApiServer() async =>
      const GopeedApiServerOperationResult();

  Future<void> close() => _events.close();
}

// Only the platform boundary is mocked: the actual serialized service,
// gateway callbacks, status parser, and throttles run in the test zone.
final class _C58ForegroundAdapter implements ForegroundTaskAdapter {
  _C58ForegroundAdapter(this.stamp);

  final int Function() stamp;
  final trace = <Object?>[];
  final operations = <String>[];
  int checks = 0;
  int clocks = 0;
  bool running = false;
  String? text;
  Object? nextCheckError;
  Object? nextClockError;
  Object? nextStartIssue;
  Object? nextUpdateIssue;
  Completer<void>? updateEntered;
  Completer<void>? releaseUpdate;

  void mark(String event, [Object? detail]) {
    trace.add([stamp(), event, detail]);
  }

  @override
  void init({
    required AndroidNotificationOptions androidNotificationOptions,
    required IOSNotificationOptions iosNotificationOptions,
    required ForegroundTaskOptions foregroundTaskOptions,
  }) {
    expect(androidNotificationOptions.channelId, 'animewitcher_downloads');
    expect(foregroundTaskOptions.autoRunOnBoot, isTrue);
    expect(foregroundTaskOptions.allowWakeLock, isTrue);
    expect(foregroundTaskOptions.allowWifiLock, isTrue);
    mark('init', androidNotificationOptions.channelId);
  }

  @override
  Future<bool> isRunningService() async {
    checks++;
    final error = nextCheckError;
    nextCheckError = null;
    mark('check', running);
    if (error != null) throw error;
    return running;
  }

  Future<ServiceRequestResult> _publish(
    String kind,
    String title,
    String notificationText,
    Object? issue,
  ) async {
    operations.add(kind);
    mark(kind, [title, notificationText]);
    expect(title, 'AnimeWitcher');
    if (kind == 'update' && releaseUpdate != null) {
      final release = releaseUpdate!;
      releaseUpdate = null;
      updateEntered!.complete();
      await release.future;
    }
    if (issue is ServiceRequestFailure) {
      mark('failure', kind);
      return issue;
    }
    if (issue != null) {
      mark('throw', kind);
      throw issue;
    }
    running = true;
    text = notificationText;
    mark('ack', kind);
    return const ServiceRequestSuccess();
  }

  @override
  Future<ServiceRequestResult> startService({
    required int serviceId,
    required List<ForegroundServiceTypes> serviceTypes,
    required String notificationTitle,
    required String notificationText,
  }) {
    expect(serviceId, 9001);
    expect(serviceTypes, [ForegroundServiceTypes.dataSync]);
    final issue = nextStartIssue;
    nextStartIssue = null;
    return _publish('start', notificationTitle, notificationText, issue);
  }

  @override
  Future<ServiceRequestResult> updateService({
    required String notificationTitle,
    required String notificationText,
  }) {
    final issue = nextUpdateIssue;
    nextUpdateIssue = null;
    return _publish('update', notificationTitle, notificationText, issue);
  }

  @override
  Future<ServiceRequestResult> stopService() async {
    operations.add('stop');
    mark('stop');
    running = false;
    text = null;
    mark('ack', 'stop');
    return const ServiceRequestSuccess();
  }
}

void _c58ForegroundPhase(String name, _C58ForegroundAdapter adapter) {
  // ignore: avoid_print
  print('C58_FOREGROUND_PHASE $name ${adapter.checks} ${adapter.clocks}');
}

// Rehydrate an existing fake native task without filesystem or plugin work so
// status requests, event delivery, and timer callbacks use the same fake time.
final class _PollFixture {
  _PollFixture(this.time) {
    task = _FakeTaskRecord(
      id: 'gp_poll',
      url: 'https://cdn.example/poll.mp4',
      savePath: 'fixtures',
      fileName: 'poll.mp4',
      headers: const {},
      labels: const {kGopeedAwTaskIdLabel: 'aw_poll'},
      connections: 2,
      total: 2048,
    );
    transport.tasks[task.id] = task;
    client = GopeedClient(transport: transport);
    gateway = GopeedDownloadGateway(
      client: client,
      autoStartEngine: false,
      statusPollThrottle: throttle,
      capabilities: const PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: 'linux',
      ),
    );
    unawaited(
      gateway.rehydrate().then<void>((handles) {
        handle = handles.single;
      }),
    );
    time.flushMicrotasks();
    expect(handle.current.status, DownloadTransportStatus.running);
    expect(transport.statusPolls, 1);
  }

  static const throttle = Duration(milliseconds: 50);

  final FakeAsync time;
  final transport = _FakeGopeedTransport();
  late final _FakeTaskRecord task;
  late final GopeedClient client;
  late final GopeedDownloadGateway gateway;
  late final DownloadTransportHandle handle;

  void emit(GopeedTaskEventType type) {
    transport.emit(GopeedTaskEvent(type: type, taskId: task.id));
    time.flushMicrotasks();
  }

  Completer<void> hold(GopeedTaskEventType type) {
    final gate = Completer<void>();
    transport.nextStatusGate = gate;
    emit(type);
    return gate;
  }

  Future<void> dispose() async {
    // Run teardown in the ordinary test zone. Broadcast subscription cancel
    // can return the SDK's shared root-zone Future, which flushing only
    // FakeAsync microtasks cannot reliably drain.
    const timeout = Duration(seconds: 2);
    await gateway.dispose().timeout(timeout);
    await client.dispose().timeout(timeout);
    await transport.close().timeout(timeout);
    time.flushMicrotasks();
    expect(transport._events.isClosed, isTrue);
    expect(transport._events.hasListener, isFalse);
    expect(time.nonPeriodicTimerCount, 0);
  }
}

// Real gateway, client, event stream and status polling. Only native transport
// and wall clock are controlled, so summary and request timing are observable.
final class _C71ActiveSummaryFixture {
  _C71ActiveSummaryFixture(this.path) {
    client = GopeedClient(transport: transport);
    gateway = GopeedDownloadGateway(
      client: client,
      autoStartEngine: false,
      statusPollThrottle: const Duration(milliseconds: 50),
      capabilities: const PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: 'linux',
      ),
      onActiveTaskCountChanged: (count, speed) {
        summaries.add((now.difference(origin).inMilliseconds, count, speed));
        final hook = onSummary;
        onSummary = null;
        hook?.call();
      },
    );
    transport.requestTrace = requests;
  }

  static final origin = DateTime.utc(2026, 1, 1);
  static const timeout = Duration(seconds: 5);
  static const total = 1024 * 1024;

  final String path;
  final transport = _FakeGopeedTransport();
  late final GopeedClient client;
  late final GopeedDownloadGateway gateway;
  DateTime now = origin;
  int clockReads = 0;
  int? clockHookAt;
  void Function()? onClock;
  void Function()? onSummary;
  final summaries = <(int, int, double)>[];
  final requests = <(String, String, String, String)>[];
  final wire = <Object?>[];

  Clock get testClock => Clock(() {
    clockReads++;
    if (clockReads == clockHookAt) {
      final hook = onClock;
      clockHookAt = null;
      onClock = null;
      hook?.call();
    }
    return now;
  });

  void at(int milliseconds) {
    now = origin.add(Duration(milliseconds: milliseconds));
  }

  _FakeTaskRecord task(
    String name,
    GopeedTaskStatus status, {
    int speed = 0,
    String? logicalId,
  }) {
    final result = _FakeTaskRecord(
      id: 'gp_$name',
      url: 'https://fixture.invalid/$name.mp4',
      savePath: path,
      fileName: '$name.mp4',
      headers: <String, String>{},
      labels: {kGopeedAwTaskIdLabel: logicalId ?? 'aw_$name'},
      connections: 2,
      total: total,
      status: status,
      downloaded: status == GopeedTaskStatus.done ? total : 1,
    )..speed = speed;
    transport.tasks[result.id] = result;
    return result;
  }

  void archives(int count) {
    for (var i = 0; i < count; i++) {
      task('archive_$i', GopeedTaskStatus.done);
    }
  }

  List<Object?> snapshot(DownloadTransportSnapshot value) => [
    value.taskId,
    value.status.name,
    value.transferredBytes,
    value.totalBytes,
    value.progress,
    value.networkSpeedMBps,
    value.timeRemaining.inMicroseconds,
    value.configuredConnections,
    value.activeConnections,
    value.completedPages,
    value.totalPages,
    value.failureCategory?.name,
    value.failureMessage,
  ];

  Future<List<DownloadTransportHandle>> recover() async {
    final handles = await gateway.rehydrate().timeout(timeout);
    wire.add([for (final handle in handles) snapshot(handle.current)]);
    return handles;
  }

  Future<void> progress(
    _FakeTaskRecord task,
    DownloadTransportHandle handle,
    int downloaded,
    int speed,
  ) async {
    final delivered = handle.snapshots.firstWhere(
      (value) => value.transferredBytes == downloaded,
    );
    task
      ..downloaded = downloaded
      ..speed = speed;
    transport.emit(GopeedTaskEvent(
      type: GopeedTaskEventType.progress,
      taskId: task.id,
    ));
    final value = await delivered.timeout(timeout);
    expect(value.status, DownloadTransportStatus.running);
    expect(value.totalBytes, total);
    expect(value.networkSpeedMBps, speed / (1024 * 1024));
    expect(value.progress, downloaded / total);
    expect(value.activeConnections, 2);
    wire.add(snapshot(value));
  }

  void phase(String name, int before, int stockVisits, int cacheVisits) {
    final visits = gateway.debugActiveSummaryHandleVisits - before;
    expect(visits, _summaryActiveCacheEnabled ? cacheVisits : stockVisits,
        reason: name);
    // ignore: avoid_print
    print('C71_ACTIVE_PHASE $name $visits');
  }

  void finishWire(String name) {
    wire.add([for (final value in summaries) [value.$1, value.$2, value.$3]]);
    wire.add([for (final call in requests) [call.$1, call.$2, call.$3, call.$4]]);
    wire.add(clockReads);
    wire.add(transport.statusPolls);
    // ignore: avoid_print
    print('C71_ACTIVE_WIRE $name ${sha256.convert(utf8.encode(jsonEncode(wire)))}');
  }

  Future<void> dispose() async {
    await gateway.dispose().timeout(timeout);
    await client.dispose().timeout(timeout);
    await transport.close().timeout(timeout);
    expect(transport._events.isClosed, isTrue);
    expect(transport._events.hasListener, isFalse);
  }
}

void _c57StatusPhase(String name, int polls) {
  // ignore: avoid_print
  print('C57_GOPEED_STATUS_PHASE $name $polls');
}


Future<GopeedTask?> _c74Find(GopeedClient client, String taskId) =>
    client.findTaskByAwId(taskId);

GopeedTask? _c74SelectRow(
  Map<String, dynamic> row,
  String taskId, {
  required bool keepMatch,
}) => GopeedTask.fromJsonForAwId(row, taskId, keepMatch: keepMatch);

Map<String, dynamic> _c74Row(String id, Object? label) => <String, dynamic>{
  'id': id,
  'name': id,
  'protocol': 'http',
  'status': 'done',
  // Raw JSON rows are intentionally heterogeneous. The malformed controls
  // must reach the actual response decoder, not fail at fixture map writes.
  'meta': <String, dynamic>{
    'req': <String, dynamic>{
      'labels': <String, dynamic>{kGopeedAwTaskIdLabel: label},
    },
    'opts': <String, dynamic>{'size': 70},
  },
};

String _c74Envelope(Object? data) =>
    jsonEncode({'code': 0, 'msg': '', 'data': data});

List<Object?> _c74TaskWire(GopeedTask task) => [
  task.id, task.protocol, task.name, task.status.wireName,
  task.error?.code, task.error?.detail,
  task.progress.used, task.progress.speed, task.progress.downloaded,
  task.progress.uploadSpeed, task.progress.uploaded,
  task.url, task.headers.entries.map((e) => [e.key, e.value]).toList(),
  task.labels.entries.map((e) => [e.key, e.value]).toList(),
  task.awTaskId, task.savePath, task.fileName, task.totalSize, task.connections,
];

List<Object?> _c74SnapshotWire(DownloadTransportSnapshot s) => [
  s.taskId, s.status.name, s.progress, s.completedPages, s.totalPages,
  s.transferredBytes, s.totalBytes, s.configuredConnections,
  s.activeConnections, s.networkSpeedMBps, s.timeRemaining.inMicroseconds,
  s.failureCategory?.name, s.failureMessage,
];

void _c74Wire(String phase, Object? wire) =>
    // ignore: avoid_print
    print('C74_WIRE $phase ${sha256.convert(utf8.encode(jsonEncode(wire)))}');

final class _C74ReadMap extends MapBase<String, dynamic> {
  _C74ReadMap(this.name, this.backing, this.trace);
  final String name;
  final Map<String, dynamic> backing;
  final List<String> trace;

  @override
  dynamic operator [](Object? key) {
    trace.add('$name/$key');
    return backing[key];
  }

  @override
  Iterable<String> get keys => backing.keys;
  @override
  void operator []=(String key, dynamic value) => backing[key] = value;
  @override
  void clear() => backing.clear();
  @override
  dynamic remove(Object? key) => backing.remove(key);
}

final class _C74StringValue {
  _C74StringValue(this.trace, this.value, {this.onString});
  final List<String> trace;
  final String value;
  final void Function()? onString;

  @override
  String toString() {
    trace.add('string/$value');
    onString?.call();
    return value;
  }
}

Map<String, dynamic> _c74CustomRow(
  List<String> trace, {
  bool failProgress = false,
  bool failPath = false,
}) {
  final raw = <String, dynamic>{'id': 'custom', 'status': 'done'};
  _C74ReadMap observed(String name, Map<String, dynamic> fields) =>
      _C74ReadMap(name, fields, trace);
  final headers = observed('headers', {
    'X-Trace': _C74StringValue(trace, 'header', onString: () {
      raw['name'] = 'edited by header';
    }),
    'X-Null': null,
  });
  final labels = observed('labels', {
    kGopeedAwTaskIdLabel: _C74StringValue(trace, ' custom-owner '),
    'extra': 9,
  });
  raw['meta'] = observed('meta', {
    'req': observed('req', {
      'extra': observed('reqExtra', {'header': headers}),
      'labels': labels,
      'rawUrl': 'https://fixture.test/custom',
    }),
    'opts': observed('opts', {
      'extra': observed('optsExtra', {'connections': 0}),
      'path': failPath ? 3 : '/custom',
      'name': 'custom.png',
      'size': 77,
    }),
    'res': observed('res', {}),
  });
  raw['error'] = observed('error', {'code': 'x', 'detail': 'detail'});
  raw['progress'] = observed('progress', {
    'used': 3,
    'speed': failProgress ? double.infinity : 4,
    'downloaded': 5,
    'uploadSpeed': 6,
    'uploaded': 7,
  });
  return observed('row', raw);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  late _FakeGopeedTransport transport;
  late GopeedClient client;
  late List<(int, double)> activeEvents;
  late GopeedDownloadGateway gateway;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('gopeed_gateway_test_');
    transport = _FakeGopeedTransport();
    client = GopeedClient(transport: transport);
    activeEvents = <(int, double)>[];
    gateway = GopeedDownloadGateway(
      client: client,
      storageDirProvider: () async => p.join(tempDir.path, 'store'),
      statusPollThrottle: const Duration(milliseconds: 50),
      onActiveTaskCountChanged: (count, speed) =>
          activeEvents.add((count, speed)),
      capabilities: const PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: 'linux',
      ),
    );
  });

  tearDown(() async {
    await gateway.dispose();
    await client.dispose();
    await transport.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('app Gopeed launch reuses the initialized support path, not a fresh lookup', () async {
    final previousPaths = PathProviderPlatform.instance;
    final paths = _SupportPaths(p.join(tempDir.path, 'fallback'));
    PathProviderPlatform.instance = paths;
    Future<String> launch(Future<String> Function()? resolver, {Object? recoverFrom}) async {
      final localTransport = _FakeGopeedTransport();
      final localClient = GopeedClient(transport: localTransport);
      final localGateway = GopeedDownloadGateway(
        client: localClient,
        storageDirProvider: resolver,
        capabilities: const PlatformCapabilities.forEnvironment(
          isWeb: false, operatingSystem: 'linux',
        ),
      );
      try {
        if (recoverFrom != null) {
          await expectLater(localGateway.initialize(), throwsA(same(recoverFrom)));
          expect(localTransport.startConfigs, isEmpty);
          paths.failure = null;
        }
        await localGateway.initialize();
        await localGateway.initialize();
        final config = localTransport.startConfigs.single;
        expect(config.storage, 'bolt');
        expect(await Directory(config.storageDir).exists(), isTrue);
        return config.storageDir;
      } finally {
        await localGateway.dispose();
        await localClient.dispose();
        await localTransport.close();
      }
    }
    try {
      final initialFailure = StateError('fixture support lookup failed');
      paths.failure = initialFailure;
      expect(await launch(appGopeedStorageDirectory, recoverFrom: initialFailure),
        p.join(paths.path, 'gopeed'));
      expect(paths.calls, 2);

      final firstRoot = p.join(tempDir.path, 'app-one');
      paths.path = firstRoot;
      await Directory(firstRoot).create(recursive: true);
      var before = paths.calls;
      await StorageService().init();
      expect(paths.calls, before + 1);
      final firstGopeed = p.join(firstRoot, 'gopeed');
      // Directory creation errors still reach the client.
      final blocked = File(firstGopeed);
      await blocked.writeAsString('not a directory');
      await expectLater(launch(appGopeedStorageDirectory), throwsA(isA<FileSystemException>()));
      expect(paths.calls, before + 1);
      await blocked.delete();
      expect(await launch(appGopeedStorageDirectory), firstGopeed);
      expect(paths.calls, before + 1, reason: 'Actual app startup + engine needs one support lookup');
      expect(await launch(null), firstGopeed);
      expect(paths.calls, before + 2);
      // ignore: avoid_print
      print('GOPEED_APP_PATH_LOOKUPS baseline=2 candidate=1');
      final standaloneFailure = StateError('fixture standalone lookup failed');
      paths.failure = standaloneFailure;
      await expectLater(launch(null), throwsA(same(standaloneFailure)));
      expect(paths.calls, before + 3);
      expect(await launch(appGopeedStorageDirectory), firstGopeed);
      expect(paths.calls, before + 3);
      var customReads = 0;
      final custom = p.join(tempDir.path, 'custom-store');
      expect(await launch(() async {
        customReads++;
        return custom;
      }), custom);
      expect(customReads, 1);
      expect(paths.calls, before + 3);
      paths.failure = null;
      // Real storage reinitialization refreshes the application's container.
      await Hive.close();
      final nextRoot = p.join(tempDir.path, 'app-two');
      paths.path = nextRoot;
      await Directory(nextRoot).create(recursive: true);
      before = paths.calls;
      await StorageService().init();
      expect(await launch(appGopeedStorageDirectory), p.join(nextRoot, 'gopeed'));
      expect(paths.calls, before + 1);
      paths.path = p.join(tempDir.path, 'standalone-now');
      expect(await launch(null), p.join(paths.path, 'gopeed'));
      expect(paths.calls, before + 2);
      expect(await launch(appGopeedStorageDirectory), p.join(nextRoot, 'gopeed'));
      expect(paths.calls, before + 2);
    } finally {
      try {
        await Hive.close();
      } finally {
        PathProviderPlatform.instance = previousPaths;
      }
    }
  }, timeout: const Timeout(Duration(seconds: 45)));

  test('start, progress polling, active count callback, and completion work end-to-end', () async {
    final dest = p.join(tempDir.path, 'videos', 'ep1.mp4');
    // Stale file should be removed before fresh createTask to prevent AutoRename.
    await File(dest).create(recursive: true);
    await File(dest).writeAsString('stale');

    final handle = await gateway.start(
      DownloadTaskSpecV2(
        taskId: 'aw_v2_dl_00000000000000000000000000000001_g1',
        url: 'https://cdn.example/ep1.mp4',
        destinationPath: dest,
        headers: const <String, String>{'Referer': 'https://site.example/'},
        allowPause: true,
        retries: 2,
        parallelChunks: 4,
        expectedBytes: 2048,
      ),
    );

    expect(await File(dest).exists(), isFalse);
    expect(handle, isA<SelfSettlingParallelDownloadTransportHandleV2>());
    expect(handle, isA<PauseFencedDownloadTransportHandleV2>());
    expect(handle, isA<CompletingDownloadTransportHandleV2>());
    expect(handle, isA<SourceRenewingDownloadTransportHandleV2>());

    final created = transport.createPayloads.single;
    expect(created['opts']['path'], p.dirname(dest));
    expect(created['opts']['name'], 'ep1.mp4');
    expect(created['opts']['skipAutoCategorize'], isTrue);
    expect(created['opts']['extra']['connections'], 4);
    expect(
      created['req']['labels'][kGopeedAwTaskIdLabel],
      'aw_v2_dl_00000000000000000000000000000001_g1',
    );

    final snapshots = <DownloadTransportSnapshot>[];
    final sub = handle.snapshots.listen(snapshots.add);
    addTearDown(sub.cancel);

    final task = transport.tasks['gp_1']!;
    transport.emit(const GopeedTaskEvent(type: GopeedTaskEventType.start, taskId: 'gp_1'));
    task
      ..downloaded = 1024
      ..speed = 512;
    transport.emit(const GopeedTaskEvent(type: GopeedTaskEventType.progress, taskId: 'gp_1'));
    transport.emit(const GopeedTaskEvent(type: GopeedTaskEventType.progress, taskId: 'gp_1'));
    await Future<void>.delayed(const Duration(milliseconds: 90));

    expect(handle.current.status, DownloadTransportStatus.running);
    expect(handle.current.transferredBytes, 1024);
    expect(handle.current.totalBytes, 2048);
    expect(handle.current.progress, closeTo(0.5, 0.001));
    expect(handle.current.networkSpeedMBps, closeTo(512 / (1024 * 1024), 1e-6));
    expect(handle.current.timeRemaining, const Duration(seconds: 2));
    expect(handle.current.activeConnections, 4);

    task
      ..status = GopeedTaskStatus.done
      ..downloaded = 2048
      ..speed = 0;
    transport.emit(const GopeedTaskEvent(type: GopeedTaskEventType.done, taskId: 'gp_1'));
    await (handle as CompletingDownloadTransportHandleV2).completion.timeout(
      const Duration(seconds: 2),
    );

    expect(handle.current.status, DownloadTransportStatus.complete);
    expect(handle.current.progress, 1.0);
    expect(handle.current.activeConnections, 0);
    expect(activeEvents.first.$1, 1);
    expect(activeEvents.last.$1, 0);

    // Terminal cleanup keeps completed files on disk (`force=false`).
    await gateway.removeTracking(handle.taskId);
    expect(transport.deleteQueries, <String>['force=false']);
  });

  test('early task.start event arriving before createTask returns is replayed', () async {
    transport.emitEarlyStartBeforeCreateReturns = true;
    final handle = await gateway.start(
      DownloadTaskSpecV2(
        taskId: 'aw_v2_dl_00000000000000000000000000000002_g1',
        url: 'https://cdn.example/early.mp4',
        destinationPath: p.join(tempDir.path, 'early.mp4'),
        headers: const <String, String>{},
        allowPause: true,
        retries: 1,
        parallelChunks: 2,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(handle.current.status, DownloadTransportStatus.running);
  });

  const earlyTimeout = Duration(seconds: 3);

  Future<({
    _CreateReplyGate gate,
    String nativeId,
    Future<DownloadTransportHandle> result,
  })> beginHeldCreate(String name) async {
    final gate = _CreateReplyGate();
    transport.createReplyGates.add(gate);
    final result = gateway.start(
      DownloadTaskSpecV2(
        taskId: name,
        url: 'https://cdn.example/early.mp4',
        destinationPath: p.join(tempDir.path, '$name.mp4'),
        expectedBytes: 2048,
        headers: const <String, String>{},
        allowPause: true,
        retries: 1,
        parallelChunks: 2,
      ),
    );
    // Preserve the original future for assertions, but keep a fixture error
    // from becoming unhandled before the native-entered barrier completes.
    unawaited(result.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
    addTearDown(() async {
      if (!gate.entered.isCompleted) {
        transport.createReplyGates.remove(gate);
      } else if (!gate.release.isCompleted) {
        gate.release.completeError(StateError('fixture aborted'));
      }
      try {
        await result.timeout(earlyTimeout);
      } catch (_) {}
    });
    return (
      gate: gate,
      nativeId: await gate.entered.future.timeout(earlyTimeout),
      result: result,
    );
  }

  void emitEarly(String id, GopeedTaskEventType type) {
    transport.emit(GopeedTaskEvent(type: type, taskId: id));
  }

  Future<void> drainEarlyEvents() => Future<void>.delayed(Duration.zero);

  test(
    'unmapped native progress outside create windows is never retained',
    () async {
      final recoveredTask = _FakeTaskRecord(
        id: 'gp_recovered',
        url: 'https://cdn.example/recovered.mp4',
        savePath: tempDir.path,
        fileName: 'recovered.mp4',
        headers: const {},
        labels: const {kGopeedAwTaskIdLabel: 'aw_recovered'},
        connections: 2,
        total: 2048,
        downloaded: 800,
        status: GopeedTaskStatus.pause,
      );
      transport.tasks[recoveredTask.id] = recoveredTask;
      await gateway.initialize().timeout(earlyTimeout);
      for (var index = 0; index < 1200; index++) {
        emitEarly(recoveredTask.id, GopeedTaskEventType.progress);
      }
      await drainEarlyEvents();
      final idleCount = gateway.debugPendingEarlyEventCount;
      expect(idleCount, _earlyEventWindow ? 0 : 1200);

      // Recovering a persisted ID never used the pending-create buffer.
      final handles = await gateway.rehydrate().timeout(earlyTimeout);
      final handle = handles.single;
      expect(handle.current.status, DownloadTransportStatus.paused);
      expect(handle.current.transferredBytes, 800);
      expect(
        await gateway.attach('aw_recovered').timeout(earlyTimeout),
        same(handle),
      );
      expect(gateway.debugPendingEarlyEventCount, idleCount);

      recoveredTask
        ..status = GopeedTaskStatus.running
        ..downloaded = 1000;
      final running = handle.snapshots.firstWhere(
        (snapshot) => snapshot.status == DownloadTransportStatus.running,
      );
      emitEarly(recoveredTask.id, GopeedTaskEventType.start);
      await running.timeout(earlyTimeout);
      recoveredTask
        ..status = GopeedTaskStatus.done
        ..downloaded = 2048;
      emitEarly(recoveredTask.id, GopeedTaskEventType.done);
      await (handle as CompletingDownloadTransportHandleV2).completion.timeout(
        earlyTimeout,
      );
      expect(handle.current.status, DownloadTransportStatus.complete);
      expect(handle.current.transferredBytes, 2048);

      await gateway.removeTracking(handle.taskId).timeout(earlyTimeout);
      for (var index = 0; index < 300; index++) {
        emitEarly(recoveredTask.id, GopeedTaskEventType.progress);
      }
      await drainEarlyEvents();
      final lateCount = gateway.debugPendingEarlyEventCount;
      expect(lateCount, _earlyEventWindow ? 0 : 1500);
      // ignore: avoid_print
      print('GOPEED_EARLY_RETENTION idle1200=$idleCount removed300=$lateCount');
      await gateway.dispose().timeout(earlyTimeout);
      expect(gateway.debugPendingEarlyEventCount, 0);
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test(
    'overlapping creates retain FIFO early events through mapping and replay',
    () async {
      final first = await beginHeldCreate('aw_first');
      final second = await beginHeldCreate('aw_second');
      // Keep the existing cap of 64 unknown task IDs, even during creates.
      for (var index = 0; index < 65; index++) {
        emitEarly('foreign_$index', GopeedTaskEventType.progress);
      }
      await drainEarlyEvents();
      expect(gateway.debugPendingEarlyEventCount, 64);

      transport.tasks[first.nativeId]!
        ..status = GopeedTaskStatus.done
        ..downloaded = 2048;
      transport.tasks[second.nativeId]!
        ..status = GopeedTaskStatus.pause
        ..downloaded = 600;
      emitEarly(first.nativeId, GopeedTaskEventType.start);
      emitEarly(first.nativeId, GopeedTaskEventType.done);
      emitEarly(second.nativeId, GopeedTaskEventType.start);
      emitEarly(second.nativeId, GopeedTaskEventType.pause);
      await drainEarlyEvents();
      expect(gateway.debugPendingEarlyEventCount, 66);

      // Finish in reverse order. Both early start and pause must replay;
      // the first task's terminal event must survive the second's response.
      second.gate.release.complete();
      final secondHandle = await second.result.timeout(earlyTimeout);
      expect(secondHandle.current.status, DownloadTransportStatus.paused);
      expect(activeEvents.take(2).map((entry) => entry.$1), [1, 0]);
      expect(gateway.debugPendingEarlyEventCount, 64);

      // Mapped events continue through the ordinary path while another
      // create is held. This start isn't added to the pending buffer.
      transport.tasks[second.nativeId]!
        ..status = GopeedTaskStatus.running
        ..downloaded = 900;
      final running = secondHandle.snapshots.firstWhere(
        (snapshot) => snapshot.status == DownloadTransportStatus.running,
      );
      emitEarly(second.nativeId, GopeedTaskEventType.start);
      await running.timeout(earlyTimeout);
      expect(gateway.debugPendingEarlyEventCount, 64);

      final beforeFirst = activeEvents.length;
      first.gate.release.complete();
      final firstHandle = await first.result.timeout(earlyTimeout);
      await (firstHandle as CompletingDownloadTransportHandleV2)
          .completion
          .timeout(earlyTimeout);
      expect(firstHandle.current.status, DownloadTransportStatus.complete);
      expect(firstHandle.current.transferredBytes, 2048);
      expect(firstHandle.current.progress, 1);
      expect(secondHandle.current.status, DownloadTransportStatus.running);
      expect(
        activeEvents.skip(beforeFirst).map((entry) => entry.$1),
        contains(2),
      );
      expect(activeEvents.last.$1, 1);
      expect(
        await gateway.attach('aw_first').timeout(earlyTimeout),
        same(firstHandle),
      );
      final retained = gateway.debugPendingEarlyEventCount;
      expect(retained, _earlyEventWindow ? 0 : 62);
      // ignore: avoid_print
      print('GOPEED_EARLY_OVERLAP cap=64 pending=66 lastReply=$retained');
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test(
    'failed creates retain other concurrent events but release settled windows',
    () async {
      final failed = await beginHeldCreate('aw_failed');
      final survivor = await beginHeldCreate('aw_survivor');
      emitEarly(failed.nativeId, GopeedTaskEventType.start);
      emitEarly(survivor.nativeId, GopeedTaskEventType.start);
      await drainEarlyEvents();
      expect(gateway.debugPendingEarlyEventCount, 2);

      final error = StateError('native create response failed');
      final rejection = expectLater(failed.result, throwsA(same(error)));
      failed.gate.release.completeError(error);
      await rejection.timeout(earlyTimeout);
      // Another response is pending: do not clear potential replay events.
      expect(gateway.debugPendingEarlyEventCount, 2);
      emitEarly(failed.nativeId, GopeedTaskEventType.progress);
      await drainEarlyEvents();
      expect(gateway.debugPendingEarlyEventCount, 3);
      survivor.gate.release.complete();
      final survivingHandle = await survivor.result.timeout(earlyTimeout);
      expect(survivingHandle.current.status, DownloadTransportStatus.running);
      expect(gateway.debugPendingEarlyEventCount, _earlyEventWindow ? 0 : 2);

      // A final failed create may also leave unknown events. Free them
      // immediately; future fresh IDs must not inherit these events.
      final lastFailure = await beginHeldCreate('aw_last_failure');
      emitEarly(lastFailure.nativeId, GopeedTaskEventType.start);
      await drainEarlyEvents();
      expect(gateway.debugPendingEarlyEventCount, _earlyEventWindow ? 1 : 3);
      final lastRejection = expectLater(
        lastFailure.result,
        throwsA(same(error)),
      );
      lastFailure.gate.release.completeError(error);
      await lastRejection.timeout(earlyTimeout);
      expect(gateway.debugPendingEarlyEventCount, _earlyEventWindow ? 0 : 3);

      // Disposal while a response is outstanding clears the buffer, and a
      // subsequent failed response / native event must not resurrect it.
      final disposing = await beginHeldCreate('aw_disposing');
      emitEarly(disposing.nativeId, GopeedTaskEventType.start);
      await drainEarlyEvents();
      expect(gateway.debugPendingEarlyEventCount, _earlyEventWindow ? 1 : 4);
      await gateway.dispose().timeout(earlyTimeout);
      expect(gateway.debugPendingEarlyEventCount, 0);
      emitEarly(disposing.nativeId, GopeedTaskEventType.progress);
      final disposedRejection = expectLater(
        disposing.result,
        throwsA(same(error)),
      );
      disposing.gate.release.completeError(error);
      await disposedRejection.timeout(earlyTimeout);
      await drainEarlyEvents();
      expect(gateway.debugPendingEarlyEventCount, 0);
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test(
    'C57 actual Gopeed aggregate status preserves the native progress wire',
    () async {
      const deadline = Duration(seconds: 5);
      const total = 1024 * 1024;
      const nativeId = 'gp_aggregate_fixture';
      const logicalId = 'aw_v2_dl_00000000000000000000000000000018_g1';
      const malformed = '{"code":0,"msg":"","data":{"status":42,'
          '"downloaded":123,"total":1048576,"speed":2048,'
          '"files":[{"index":0,"size":1048576,"downloaded":123}]}}';
      final origin = DateTime.utc(2026, 1, 1);
      var now = origin;
      await withClock(Clock(() => now), () async {
        final requests = <(String, String, String, String)>[];
        final summaries = <(int, int, double)>[];
        final localTransport = _FakeGopeedTransport()..requestTrace = requests;
        final localClient = GopeedClient(transport: localTransport);
        final localGateway = GopeedDownloadGateway(
          client: localClient,
          autoStartEngine: false,
          capabilities: const PlatformCapabilities.forEnvironment(
            isWeb: false,
            operatingSystem: 'linux',
          ),
          onActiveTaskCountChanged: (count, speed) => summaries.add(
            (now.difference(origin).inMilliseconds, count, speed),
          ),
        );
        final task = _FakeTaskRecord(
          id: nativeId,
          url: 'https://fixture.invalid/original.mp4',
          savePath: tempDir.path,
          fileName: 'original.mp4',
          headers: <String, String>{},
          labels: const {kGopeedAwTaskIdLabel: logicalId},
          connections: 2,
          total: total,
          downloaded: 1,
        )..speed = 1024;
        localTransport.tasks[nativeId] = task;

        List<Object?> snapshot(DownloadTransportSnapshot value) {
          expect(value.reportedPausedMetrics, isNull);
          return [
            value.taskId,
            value.status.name,
            value.progress,
            value.transferredBytes,
            value.totalBytes,
            value.completedPages,
            value.totalPages,
            value.networkSpeedMBps,
            value.timeRemaining.inMicroseconds,
            value.configuredConnections,
            value.activeConnections,
            value.failureCategory?.name,
            value.failureMessage,
          ];
        }

        final emitted = <DownloadTransportSnapshot>[];
        final wire = <Object?>[];
        StreamSubscription<DownloadTransportSnapshot>? subscription;
        void emit(GopeedTaskEventType type, {String? error}) =>
            localTransport.emit(GopeedTaskEvent(
              type: type,
              taskId: nativeId,
              error: error,
            ));
        void advance() {
          now = now.add(const Duration(milliseconds: 350));
        }

        try {
          // Real gateway rehydrate reads the native status of the active
          // persisted task. No actual downloads/network/foreign files.
          final recovered = await localGateway.rehydrate().timeout(deadline);
          expect(recovered, hasLength(1));
          final handle = recovered.single;
          expect(handle.taskId, logicalId);
          expect(handle.current.status, DownloadTransportStatus.running);
          expect(handle.current.transferredBytes, 1);
          expect(handle.current.totalBytes, total);
          expect(handle.current.activeConnections, 2);
          subscription = handle.snapshots.listen(emitted.add);
          wire.add(snapshot(handle.current));
          expect(localTransport.statusPolls, 1);
          _c57StatusPhase('recovered', localTransport.statusPolls);

          // Native refresh cadence (350ms) and original gateway throttle
          // (300ms); await every real emitted progress snapshot before the
          // next callback. No direct invocation of the status parser.
          for (var i = 1; i <= 240; i++) {
            advance();
            final downloaded = i * 1024;
            final speed = (i + 4) * 1024;
            final updated = handle.snapshots.firstWhere(
              (value) => value.transferredBytes == downloaded,
            );
            task
              ..downloaded = downloaded
              ..speed = speed;
            emit(GopeedTaskEventType.progress);
            final next = await updated.timeout(deadline);
            expect(next.status, DownloadTransportStatus.running);
            expect(next.totalBytes, total);
            expect(next.progress, downloaded / total);
            expect(next.networkSpeedMBps, speed / (1024 * 1024));
            expect(next.activeConnections, 2);
          }
          await Future<void>.delayed(Duration.zero);
          expect(emitted, hasLength(240));
          expect(localTransport.statusPolls, 241);
          _c57StatusPhase('progress', localTransport.statusPolls);

          // Old parser builds/validates the file rows before the malformed
          // top-level status cast. Preserve the rejected native read, not
          // an updated snapshot or an extra retry.
          final previous = handle.current;
          advance();
          localTransport.nextRawStatusReply = malformed;
          emit(GopeedTaskEventType.progress);
          await Future<void>.delayed(Duration.zero);
          expect(handle.current, same(previous));
          expect(emitted, hasLength(240));
          expect(localTransport.statusPolls, 242);
          _c57StatusPhase('malformed', localTransport.statusPolls);

          // Real failure/renewal/pause/continue flow preserves bytes and
          // status ownership; stale progress after PATCH cannot poll.
          advance();
          final failed = handle.snapshots.firstWhere(
            (value) => value.status == DownloadTransportStatus.failed,
          );
          task
            ..status = GopeedTaskStatus.error
            ..errorCode = 'http_403'
            ..errorDetail = 'http request fail, code:403';
          emit(GopeedTaskEventType.error, error: task.errorDetail);
          final error = await failed.timeout(deadline);
          expect(error.failureCategory, DownloadFailureCategory.sourceExpired);
          expect(error.transferredBytes, 240 * 1024);
          await (handle as CompletingDownloadTransportHandleV2)
              .completion.timeout(deadline);
          final renewable = handle as SourceRenewingDownloadTransportHandleV2;
          final paused = handle.snapshots.firstWhere(
            (value) => value.status == DownloadTransportStatus.paused,
          );
          expect(await renewable.replaceSource(
            url: 'https://fixture.invalid/renewed.mp4',
            headers: const {'X-Fixture': 'fresh'},
            expectedBytes: total,
          ).timeout(deadline), isTrue);
          expect((await paused.timeout(deadline)).transferredBytes, 240 * 1024);
          expect(localTransport.patchPayloads, hasLength(1));
          expect(task.url, 'https://fixture.invalid/renewed.mp4');
          expect(task.headers, {'X-Fixture': 'fresh'});
          advance();
          emit(GopeedTaskEventType.progress);
          await Future<void>.delayed(Duration.zero);
          expect(handle.current.status, DownloadTransportStatus.paused);
          expect(localTransport.statusPolls, 242);

          final resumed = handle.snapshots.firstWhere(
            (value) => value.status == DownloadTransportStatus.running &&
                value.transferredBytes == 241 * 1024,
          );
          task
            ..downloaded = 241 * 1024
            ..speed = 64 * 1024
            ..errorCode = null
            ..errorDetail = null;
          expect(await handle.resume().timeout(deadline), isTrue);
          final resumedValue = await resumed.timeout(deadline);
          expect(resumedValue.totalBytes, total);
          expect(resumedValue.activeConnections, 2);
          expect(localTransport.statusPolls, 243);
          _c57StatusPhase('renewed', localTransport.statusPolls);

          advance();
          final completed = handle.snapshots.firstWhere(
            (value) => value.status == DownloadTransportStatus.complete,
          );
          task
            ..status = GopeedTaskStatus.done
            ..downloaded = total
            ..speed = 0;
          emit(GopeedTaskEventType.done);
          final terminal = await completed.timeout(deadline);
          expect(terminal.progress, 1);
          expect(terminal.transferredBytes, total);
          expect(terminal.totalBytes, total);
          expect(terminal.activeConnections, 0);
          await (handle as CompletingDownloadTransportHandleV2)
              .completion.timeout(deadline);
          expect(localTransport.statusPolls, 244);
          expect(summaries.last.$2, 0);
          _c57StatusPhase('completed', localTransport.statusPolls);

          // Same public full API still gives independent, immutable file
          // rows and retains its original malformed/error contract.
          final a = (await localClient.getTaskStatus(nativeId).timeout(deadline))!;
          final b = (await localClient.getTaskStatus(nativeId).timeout(deadline))!;
          expect(a.status, GopeedTaskStatus.done);
          for (final status in [a, b]) {
            final file = status.files.single;
            expect((file.index, file.size, file.downloaded), (0, total, total));
            expect(status.downloaded, total);
            expect(status.total, total);
            expect(() => status.files.clear(), throwsUnsupportedError);
            wire.add([status.status.wireName, status.downloaded, status.total,
              file.index, file.size, file.downloaded]);
          }
          expect(identical(a.files, b.files), isFalse);
          expect(identical(a.files.single, b.files.single), isFalse);
          expect(localTransport.statusPolls, 246);
          _c57StatusPhase('public', localTransport.statusPolls);

          localTransport.nextRawStatusReply = malformed;
          await expectLater(
            localClient.getTaskStatus(nativeId).timeout(deadline),
            throwsA(isA<TypeError>()),
          );
          expect(await localClient.getTaskStatus('missing').timeout(deadline), isNull);
          expect(localTransport.statusPolls, 248);
          _c57StatusPhase('public-error', localTransport.statusPolls);
          wire.add(snapshot(handle.current));
          wire.add(localTransport.patchPayloads);
          await Future<void>.delayed(Duration.zero);
          expect(emitted, hasLength(245));
          wire.add([for (final value in emitted) snapshot(value)]);
          final statusRequests = requests.where((call) => call.$2.endsWith('/status')).toList();
          expect(statusRequests, hasLength(248));
          expect(statusRequests.every((call) =>
              call.$1 == 'GET' && call.$3.isEmpty && call.$4.isEmpty), isTrue);
        } finally {
          await subscription?.cancel();
          await localGateway.dispose().timeout(deadline);
          await localClient.dispose().timeout(deadline);
          await localTransport.close().timeout(deadline);
        }
        // Include the exact native request wire, all aggregate snapshots,
        // actual lifecycle/summary order, and final disposal notification.
        wire.add([for (final call in requests) [call.$1, call.$2, call.$3, call.$4]]);
        wire.add([for (final summary in summaries) [summary.$1, summary.$2, summary.$3]]);
        expect(summaries.last, (now.difference(origin).inMilliseconds, 0, 0.0));
        expect(localTransport.statusPolls, 248);
        expect(localTransport._events.isClosed, isTrue);
        // ignore: avoid_print
        print('C57_GOPEED_STATUS_WIRE ${localTransport.statusPolls} ${emitted.length} '
            '${requests.length} ${summaries.length} '
            '${sha256.convert(utf8.encode(jsonEncode(wire)))}');
      });
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test(
    'C58 actual Gopeed foreground formatting preserves the native adapter wire',
    () async {
      const deadline = Duration(seconds: 5);
      const total = 1024 * 1024;
      const nativeId = 'gp_foreground_fixture';
      const logicalId = 'aw_v2_dl_00000000000000000000000000000018_g1';
      final origin = DateTime.utc(2026, 1, 1);
      var now = origin;
      int stamp() => now.difference(origin).inMilliseconds;
      final wire = <Object?>[];

      GopeedAndroidForegroundService serviceFor(_C58ForegroundAdapter adapter) {
        return GopeedAndroidForegroundService(
          adapter: adapter,
          capabilities: const PlatformCapabilities.forEnvironment(
            isWeb: false,
            operatingSystem: 'android',
          ),
          readAndroidSdkInt: () async {
            adapter.mark('sdk');
            return 34;
          },
          now: () {
            adapter.clocks++;
            adapter.mark('clock');
            final error = adapter.nextClockError;
            adapter.nextClockError = null;
            if (error != null) throw error;
            return now;
          },
        );
      }

      await withClock(Clock(() => now), () async {
        final adapter = _C58ForegroundAdapter(stamp);
        final service = serviceFor(adapter);
        final requests = <(String, String, String, String)>[];
        final summaries = <Object?>[];
        final snapshots = <Object?>[];
        final localTransport = _FakeGopeedTransport()..requestTrace = requests;
        final localClient = GopeedClient(transport: localTransport);
        var showSpeed = false;
        var lastCount = 0;
        var lastSpeed = 0.0;
        var pending = Future<void>.value();
        final localGateway = GopeedDownloadGateway(
          client: localClient,
          autoStartEngine: false,
          capabilities: const PlatformCapabilities.forEnvironment(
            isWeb: false,
            operatingSystem: 'android',
          ),
          onActiveTaskCountChanged: (count, speed) {
            // Same normalization and notification preference projection as
            // applyActiveCount in the production download gateway provider.
            lastCount = count < 0 ? 0 : count;
            lastSpeed = speed > 0 ? speed : 0;
            summaries.add([stamp(), lastCount, lastSpeed]);
            pending = service.update(
              activeCount: lastCount,
              bytesPerSec: showSpeed ? lastSpeed : 0,
            );
          },
        );
        final task = _FakeTaskRecord(
          id: nativeId,
          url: 'https://fixture.invalid/foreground.mp4',
          savePath: tempDir.path,
          fileName: 'foreground.mp4',
          headers: const {},
          labels: const {kGopeedAwTaskIdLabel: logicalId},
          connections: 2,
          total: total,
          downloaded: 1,
        )..speed = 1024;
        localTransport.tasks[nativeId] = task;

        List<Object?> snapshot(DownloadTransportSnapshot value) => [
          stamp(),
          value.taskId,
          value.status.name,
          value.progress,
          value.transferredBytes,
          value.totalBytes,
          value.completedPages,
          value.totalPages,
          value.networkSpeedMBps,
          value.timeRemaining.inMicroseconds,
          value.configuredConnections,
          value.activeConnections,
          value.failureCategory?.name,
          value.failureMessage,
        ];

        StreamSubscription<DownloadTransportSnapshot>? subscription;
        try {
          final recovered = await localGateway.rehydrate().timeout(deadline);
          final handle = recovered.single;
          expect(handle.taskId, logicalId);
          expect(handle.current.status, DownloadTransportStatus.running);
          expect(handle.current.transferredBytes, 1);
          await pending.timeout(deadline);
          snapshots.add(snapshot(handle.current));
          subscription = handle.snapshots.listen((value) {
            snapshots.add(snapshot(value));
          });
          expect(adapter.operations, ['start']);
          expect(adapter.text, 'Downloading 1 download');
          _c58ForegroundPhase('initial', adapter);

          Future<void> progress(int index) async {
            now = now.add(const Duration(milliseconds: 350));
            final downloaded = index * 1024;
            final speed = (index + 4) * 1024;
            final updated = handle.snapshots.firstWhere(
              (value) => value.transferredBytes == downloaded,
            );
            task
              ..downloaded = downloaded
              ..speed = speed;
            localTransport.emit(const GopeedTaskEvent(
              type: GopeedTaskEventType.progress,
              taskId: nativeId,
            ));
            final next = await updated.timeout(deadline);
            expect(next.status, DownloadTransportStatus.running);
            expect(next.totalBytes, total);
            expect(next.progress, downloaded / total);
            expect(next.networkSpeedMBps, speed / total);
            expect(next.activeConnections, 2);
            await pending.timeout(deadline);
          }

          // Genuine progress polling, 240 of 480 native events deliver a
          // shared summary at the unchanged 500ms summary throttle.
          for (var i = 1; i <= 480; i++) {
            await progress(i);
          }
          expect(snapshots, hasLength(481));
          expect(summaries, hasLength(241));
          expect(localTransport.statusPolls, 481);
          expect(adapter.checks, 241);
          expect(adapter.clocks, 241);
          expect(adapter.operations, ['start']);
          expect(adapter.text, 'Downloading 1 download');
          _c58ForegroundPhase('hidden', adapter);

          // Preference update immediately submits the last accepted summary
          // just like prefsApplier; changing-speed progress then exercises
          // the 750ms foreground notification throttle at 700ms summaries.
          showSpeed = true;
          await service.update(
            activeCount: lastCount,
            bytesPerSec: lastSpeed,
          ).timeout(deadline);
          expect(adapter.text, 'Downloading 1 download • 484 KB/s');
          for (var i = 481; i <= 720; i++) {
            await progress(i);
          }
          expect(snapshots, hasLength(721));
          expect(summaries, hasLength(361));
          expect(localTransport.statusPolls, 721);
          expect(adapter.checks, 362);
          expect(adapter.clocks, 362);
          expect(adapter.operations, [
            'start',
            for (var i = 0; i < 61; i++) 'update',
          ]);
          expect(adapter.text, 'Downloading 1 download • 724 KB/s');
          _c58ForegroundPhase('changing', adapter);

          now = now.add(const Duration(milliseconds: 350));
          final completed = handle.snapshots.firstWhere(
            (value) => value.status == DownloadTransportStatus.complete,
          );
          task
            ..status = GopeedTaskStatus.done
            ..downloaded = total
            ..speed = 0;
          localTransport.emit(const GopeedTaskEvent(
            type: GopeedTaskEventType.done,
            taskId: nativeId,
          ));
          final terminal = await completed.timeout(deadline);
          expect(terminal.progress, 1);
          expect(terminal.transferredBytes, total);
          expect(terminal.activeConnections, 0);
          await (handle as CompletingDownloadTransportHandleV2)
              .completion.timeout(deadline);
          await pending.timeout(deadline);
          expect(adapter.operations.last, 'stop');
          expect(adapter.running, isFalse);
          expect(adapter.text, isNull);
          expect(snapshots, hasLength(722));
          expect(summaries, hasLength(362));
          expect(localTransport.statusPolls, 722);
          _c58ForegroundPhase('terminal', adapter);
        } finally {
          await subscription?.cancel();
          await localGateway.dispose().timeout(deadline);
          await pending.timeout(deadline);
          await localClient.dispose().timeout(deadline);
          await localTransport.close().timeout(deadline);
        }
        expect(adapter.checks, 364);
        expect(adapter.clocks, 362);
        expect(adapter.operations, hasLength(63));
        expect(summaries, hasLength(363));
        expect(summaries.last, [stamp(), 0, 0.0]);
        expect(requests, hasLength(723));
        expect(localTransport._events.isClosed, isTrue);
        _c58ForegroundPhase('disposed', adapter);
        wire.add([
          snapshots,
          summaries,
          adapter.trace,
          [for (final call in requests) [call.$1, call.$2, call.$3, call.$4]],
        ]);
      });

      // Exact boundary/acknowledgement controls independent of the regular
      // gateway cadence. All actual native operations and clock samples
      // (including attempts that fail) remain in the paired wire.
      now = origin;
      final control = _C58ForegroundAdapter(stamp);
      final service = serviceFor(control);
      final controlInputs = <Object?>[];
      Future<void> step(
        String name,
        int advance,
        int count,
        double speed,
        String? operation,
        String? displayed, {
        int clockReads = 1,
      }) async {
        now = now.add(Duration(milliseconds: advance));
        final checks = control.checks;
        final clocks = control.clocks;
        final calls = control.operations.length;
        controlInputs.add([name, stamp(), count, speed.toString()]);
        await service.update(activeCount: count, bytesPerSec: speed)
            .timeout(deadline);
        expect(control.checks, checks + 1, reason: name);
        expect(control.clocks, clocks + clockReads, reason: name);
        expect(control.operations.skip(calls),
            operation == null ? const <String>[] : [operation], reason: name);
        expect(control.text, displayed, reason: name);
        _c58ForegroundPhase(name, control);
      }

      const hidden = 'Downloading 1 download';
      const twoKB = 'Downloading 1 download • 2 KB/s';
      const threeKB = 'Downloading 1 download • 3 KB/s';
      const twoDownloads = 'Downloading 2 downloads • 3 KB/s';
      const nan = 'Downloading 1 download • NaN B/s';
      const infinite = 'Downloading 1 download • Infinity MB/s';

      await step('start', 0, 1, -1, 'start', hidden);
      await step('throttle', 749, 1, 4096, null, hidden);
      await step('hidden-zero', 1, 1, 0, null, hidden);
      await step('hidden-negative-zero', 0, 1, -0.0, null, hidden);
      await step('hidden-infinite-negative', 0, 1, double.negativeInfinity,
          null, hidden);
      await step('first-speed', 0, 1, 2048, 'update', twoKB);
      await step('backward-clock', -1000, 1, 3072, null, twoKB);
      await step('clock-reaches-throttle', 1750, 1, 2050, null, twoKB);
      await step('exact-ack-speed', 0, 1, 2048, null, twoKB);
      await step('rounded-not-ack-speed', 0, 1, 2050, null, twoKB);
      await step('different-speed', 0, 1, 3072, 'update', threeKB);
      await step('count-bypasses-throttle', 0, 2, 3072, 'update', twoDownloads);

      // Native stopped externally: restart even with identical input.
      control.running = false;
      await step('external-restart', 0, 2, 3072, 'start', twoDownloads);
      await step('count-one', 0, 1, 3072, 'update', threeKB);

      // Failed acknowledgement must not poison either deduplication key.
      control.nextUpdateIssue = ServiceRequestFailure(error: StateError('fixture'));
      await step('failed-update', 750, 1, 2048, 'update', threeKB);
      await step('failed-throttled', 749, 1, 2048, null, threeKB);
      await step('failed-old-ack', 1, 1, 3072, 'update', threeKB);
      await step('failed-retry', 750, 1, 2048, 'update', twoKB);
      control.nextCheckError = MissingPluginException('fixture');
      await step('missing-check', 750, 1, 2048, null, twoKB, clockReads: 0);
      await step('missing-retry', 0, 1, 2048, 'update', twoKB);
      control.nextUpdateIssue = PlatformException(code: 'fixture');
      await step('platform-update', 750, 1, 3072, 'update', twoKB);
      await step('platform-old-ack', 0, 1, 2048, 'update', twoKB);
      await step('platform-retry', 750, 1, 3072, 'update', threeKB);

      // NaN is never raw-equal; text equality still rejects repeats. Signed
      // zero and all negative speeds share the hidden text; +infinity has
      // its ordinary distinct suffix, not a finite-speed shortcut.
      await step('nan', 750, 1, double.nan, 'update', nan);
      await step('nan-repeat', 750, 1, double.nan, null, nan);
      await step('positive-infinity', 0, 1, double.infinity, 'update', infinite);
      await step('infinity-repeat', 750, 1, double.infinity, null, infinite);
      const huge = 1e30;
      await step('finite-huge', 0, 1, huge, 'update',
          'Downloading 1 download • ${(huge / (1024 * 1024)).toStringAsFixed(1)} MB/s');
      await step('idle', 0, -5, 2048, 'stop', null, clockReads: 0);

      control.nextStartIssue = ServiceRequestFailure(error: StateError('fixture'));
      await step('failed-start', 0, 1, 2048, 'start', null);
      // The native service now reports running independently of the failed
      // start request. Retry the missing publication at the ordinary age.
      control.running = true;
      await step('failed-start-throttled', 749, 1, 2048, null, null);
      await step('failed-start-retry', 1, 1, 2048, 'update', twoKB);

      // Unexpected errors still propagate and the serialization chain must
      // remain reusable. Read the clock even for exact acknowledged input.
      now = now.add(const Duration(milliseconds: 750));
      final unexpectedClock = StateError('fixture clock');
      control.nextClockError = unexpectedClock;
      final beforeClockError = control.operations.length;
      await expectLater(
        service.update(activeCount: 1, bytesPerSec: 2048).timeout(deadline),
        throwsA(same(unexpectedClock)),
      );
      expect(control.operations, hasLength(beforeClockError));
      _c58ForegroundPhase('clock-error', control);
      await step('clock-error-retry', 0, 1, 2048, null, twoKB);

      final unexpectedNative = StateError('fixture native update');
      control.nextUpdateIssue = unexpectedNative;
      await expectLater(
        service.update(activeCount: 1, bytesPerSec: 3072).timeout(deadline),
        throwsA(same(unexpectedNative)),
      );
      expect(control.operations, hasLength(beforeClockError + 1));
      expect(control.text, twoKB);
      _c58ForegroundPhase('native-error', control);
      await step('native-error-old-ack', 0, 1, 2048, null, twoKB);

      final entered = Completer<void>();
      final release = Completer<void>();
      control.updateEntered = entered;
      control.releaseUpdate = release;
      now = now.add(const Duration(milliseconds: 750));
      final before = control.operations.length;
      final checks = control.checks;
      final first = service.update(activeCount: 1, bytesPerSec: 3072);
      try {
        await entered.future.timeout(deadline);
        final second = service.update(activeCount: 2, bytesPerSec: 3072);
        final third = service.update(activeCount: 2, bytesPerSec: 3072);
        await Future<void>.delayed(Duration.zero);
        expect(control.checks, checks + 1);
        expect(control.operations.skip(before), ['update']);
        expect(control.text, twoKB);
        now = now.add(const Duration(milliseconds: 750));
        release.complete();
        await Future.wait([first, second, third]).timeout(deadline);
      } finally {
        if (!release.isCompleted) release.complete();
        await first.timeout(deadline);
      }
      expect(control.checks, checks + 3);
      expect(control.operations.skip(before), ['update', 'update']);
      expect(control.text, twoDownloads);
      _c58ForegroundPhase('serialized', control);
      await step('final-stop', 0, 0, 0, 'stop', null, clockReads: 0);
      expect(control.running, isFalse);
      wire.add([controlInputs, control.trace]);
      // ignore: avoid_print
      print('C58_FOREGROUND_WIRE '
          '${sha256.convert(utf8.encode(jsonEncode(wire)))}');
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test(
    'steady progress throttles platform summaries but not snapshots or lifecycle',
    () async {
      var now = DateTime.utc(2026, 1, 1);
      await withClock(Clock(() => now), () async {
        const gopeedTaskId = 'gp_1';
        final handle = await gateway.start(
          DownloadTaskSpecV2(
            taskId: 'aw_v2_dl_00000000000000000000000000000001_g1',
            url: 'https://cdn.example/ep.mp4',
            destinationPath: p.join(tempDir.path, 'ep.mp4'),
            headers: const <String, String>{},
            allowPause: true,
            retries: 1,
            parallelChunks: 2,
            expectedBytes: 2048,
          ),
        );
        final task = transport.tasks[gopeedTaskId]!;
        final started = handle.snapshots.firstWhere(
          (snapshot) => snapshot.status == DownloadTransportStatus.running,
        );
        transport.emit(
          const GopeedTaskEvent(
            type: GopeedTaskEventType.start,
            taskId: gopeedTaskId,
          ),
        );
        await started.timeout(const Duration(seconds: 2));
        expect(activeEvents.last, (1, 0.0));
        final summaryCountAtStart = activeEvents.length;

        Future<void> progress(int downloaded, int speed) async {
          final updated = handle.snapshots.firstWhere(
            (snapshot) => snapshot.transferredBytes == downloaded,
          );
          task
            ..downloaded = downloaded
            ..speed = speed;
          transport.emit(
            const GopeedTaskEvent(
              type: GopeedTaskEventType.progress,
              taskId: gopeedTaskId,
            ),
          );
          final snapshot = await updated.timeout(const Duration(seconds: 2));
          expect(snapshot.networkSpeedMBps, speed / (1024 * 1024));
        }

        await progress(256, 512);
        now = now.add(const Duration(milliseconds: 499));
        await progress(512, 768);
        expect(activeEvents, hasLength(summaryCountAtStart));

        now = now.add(const Duration(milliseconds: 1));
        await progress(1024, 1024);
        expect(activeEvents, hasLength(summaryCountAtStart + 1));
        expect(activeEvents.last, (1, 1024.0));

        // Start/stop native background work immediately, even though the
        // summary clock has not advanced beyond the latest speed sample.
        expect(await handle.pause(), isTrue);
        expect(activeEvents.last, (0, 0.0));
        expect(await handle.resume(), isTrue);
        expect(activeEvents.last, (1, 0.0));
        task
          ..status = GopeedTaskStatus.done
          ..downloaded = 2048
          ..speed = 0;
        transport.emit(
          const GopeedTaskEvent(
            type: GopeedTaskEventType.done,
            taskId: gopeedTaskId,
          ),
        );
        await (handle as CompletingDownloadTransportHandleV2).completion.timeout(
          const Duration(seconds: 2),
        );
        expect(activeEvents.last, (0, 0.0));
        expect(handle.current.status, DownloadTransportStatus.complete);
      });
    },
  );

  test(
    'steady native progress avoids discarded historical summary scans',
    () async {
      const timeout = Duration(seconds: 3);
      final origin = DateTime.utc(2026, 1, 1);
      var now = origin;
      final summaries = <(int, int, double)>[];
      final localGateway = GopeedDownloadGateway(
        client: client,
        autoStartEngine: false,
        statusPollThrottle: const Duration(milliseconds: 50),
        capabilities: const PlatformCapabilities.forEnvironment(
          isWeb: false,
          operatingSystem: 'linux',
        ),
        onActiveTaskCountChanged: (count, speed) => summaries.add(
          (now.difference(origin).inMilliseconds, count, speed),
        ),
      );
      addTearDown(localGateway.dispose);

      _FakeTaskRecord nativeTask(
        String id,
        GopeedTaskStatus status, {
        int downloaded = 0,
      }) {
        final task = _FakeTaskRecord(
          id: 'gp_$id',
          url: 'https://cdn.example/$id.mp4',
          savePath: tempDir.path,
          fileName: '$id.mp4',
          headers: const {},
          labels: {kGopeedAwTaskIdLabel: 'aw_$id'},
          connections: 2,
          total: 8192,
          status: status,
          downloaded: downloaded,
        );
        transport.tasks[task.id] = task;
        return task;
      }

      await withClock(Clock(() => now), () async {
        // The actual gateway keeps recovered, completed native handles in
        // its summary inventory. Measure a large archive and two active
        // transfers, without abstracting away the native event path.
        const archived = 120;
        const initialHandles = archived + 2;
        for (var i = 0; i < archived; i++) {
          nativeTask('archive_$i', GopeedTaskStatus.done, downloaded: 8192);
        }
        final a = nativeTask('a', GopeedTaskStatus.running);
        final b = nativeTask('b', GopeedTaskStatus.running);
        final recovered = await localGateway.rehydrate().timeout(timeout);
        final first = recovered.firstWhere((handle) => handle.taskId == 'aw_a');
        final second = recovered.firstWhere((handle) => handle.taskId == 'aw_b');
        expect(recovered, hasLength(initialHandles));
        expect(localGateway.debugActiveSummaryHandleVisits, initialHandles);
        expect(summaries, [(0, 2, 0.0)]);

        final delivered = <(String, int, double)>[];
        Future<void> progress(
          _FakeTaskRecord task,
          DownloadTransportHandle handle,
          int downloaded,
          int speed,
        ) async {
          final received = handle.snapshots.firstWhere(
            (snapshot) => snapshot.transferredBytes == downloaded,
          );
          task
            ..downloaded = downloaded
            ..speed = speed;
          transport.emit(
            GopeedTaskEvent(type: GopeedTaskEventType.progress, taskId: task.id),
          );
          final snapshot = await received.timeout(timeout);
          expect(snapshot.status, DownloadTransportStatus.running);
          expect(snapshot.networkSpeedMBps, speed / (1024 * 1024));
          delivered.add((
            snapshot.taskId,
            snapshot.transferredBytes!,
            snapshot.networkSpeedMBps * 1024 * 1024,
          ));
        }

        final beforeBurst = localGateway.debugActiveSummaryHandleVisits;
        for (var i = 0; i < 20; i++) {
          // Alternate two tasks within the 50ms status poll cadence. The
          // 20th sample sits just before the existing summary boundary.
          now = origin.add(Duration(milliseconds: i == 19 ? 499 : i * 25));
          await progress(
            i.isEven ? a : b,
            i.isEven ? first : second,
            (i + 1) * 64,
            i.isEven ? 1024 : 2048,
          );
        }
        expect(delivered, [
          for (var i = 0; i < 20; i++)
            (
              i.isEven ? 'aw_a' : 'aw_b',
              (i + 1) * 64,
              i.isEven ? 1024.0 : 2048.0,
            ),
        ]);
        final discardedVisits =
            localGateway.debugActiveSummaryHandleVisits - beforeBurst;
        expect(
          discardedVisits,
          _summaryScanPruned ? 0 : initialHandles * 20,
        );
        expect(summaries, [(0, 2, 0.0)]);

        // The exact existing 500ms boundary publishes the current sum.
        now = origin.add(const Duration(milliseconds: 500));
        var before = localGateway.debugActiveSummaryHandleVisits;
        await progress(a, first, 1600, 4096);
        expect(
          localGateway.debugActiveSummaryHandleVisits - before,
          _summaryScanPruned && _summaryActiveCacheEnabled ? 2 : initialHandles,
        );
        expect(summaries.last, (500, 2, 6144.0));

        // Attach does not itself publish a summary. A newly attached queued
        // native task changes the count even inside the throttle, so the
        // following otherwise-steady sample must still take a full scan.
        nativeTask('new_queued', GopeedTaskStatus.wait);
        final attached = await localGateway
            .attach('aw_new_queued')
            .timeout(timeout);
        expect(attached!.current.status, DownloadTransportStatus.queued);
        expect(summaries, hasLength(2));
        now = origin.add(const Duration(milliseconds: 550));
        before = localGateway.debugActiveSummaryHandleVisits;
        await progress(a, first, 1800, 1024);
        expect(
          localGateway.debugActiveSummaryHandleVisits - before,
          initialHandles + 1,
        );
        expect(summaries.last, (550, 3, 3072.0));
        before = localGateway.debugActiveSummaryHandleVisits;
        await localGateway.removeTracking('aw_new_queued').timeout(timeout);
        expect(
          localGateway.debugActiveSummaryHandleVisits - before,
          initialHandles,
        );
        expect(summaries.last, (550, 2, 3072.0));

        // A dirty membership may not actually alter the active count.
        // Consume that dirty observation without inventing a notification
        // or changing the timestamp of the last *published* summary.
        nativeTask('new_archive', GopeedTaskStatus.done, downloaded: 8192);
        final archivedHandle = await localGateway
            .attach('aw_new_archive')
            .timeout(timeout);
        expect(archivedHandle!.current.status, DownloadTransportStatus.complete);
        now = origin.add(const Duration(milliseconds: 600));
        before = localGateway.debugActiveSummaryHandleVisits;
        await progress(a, first, 2000, 2048);
        expect(
          localGateway.debugActiveSummaryHandleVisits - before,
          initialHandles + 1,
        );
        expect(summaries, hasLength(4));
        now = origin.add(const Duration(milliseconds: 650));
        before = localGateway.debugActiveSummaryHandleVisits;
        await progress(a, first, 2200, 3072);
        expect(
          localGateway.debugActiveSummaryHandleVisits - before,
          _summaryScanPruned ? 0 : initialHandles + 1,
        );
        expect(summaries, hasLength(4));

        // Dirty scans that did not publish must not move the throttle.
        // The next eligible instant is 550+500, not 600+500.
        now = origin.add(const Duration(milliseconds: 1049));
        await progress(b, second, 2400, 2048);
        expect(summaries, hasLength(4));
        now = origin.add(const Duration(milliseconds: 1050));
        before = localGateway.debugActiveSummaryHandleVisits;
        await progress(a, first, 2600, 4096);
        expect(
          localGateway.debugActiveSummaryHandleVisits - before,
          _summaryScanPruned && _summaryActiveCacheEnabled ? 2 : initialHandles + 1,
        );
        expect(summaries.last, (1050, 2, 6144.0));

        expect(await first.pause().timeout(timeout), isTrue);
        expect(summaries.last, (1050, 1, 2048.0));
        expect(await first.resume().timeout(timeout), isTrue);
        // Let the forced post-resume poll settle before the next event.
        await Future<void>.delayed(Duration.zero);
        expect(summaries.last, (1050, 2, 2048.0));

        // The native engine can requeue a task between a pause event and
        // its forced status read. Queued isn't a forced summary status,
        // but it does contribute to the active count. Do not suppress it.
        a.status = GopeedTaskStatus.wait;
        final requeued = first.snapshots.firstWhere(
          (snapshot) => snapshot.status == DownloadTransportStatus.queued,
        );
        transport.emit(
          GopeedTaskEvent(type: GopeedTaskEventType.pause, taskId: a.id),
        );
        await requeued.timeout(timeout);
        expect(summaries.last, (1050, 2, 2048.0));

        for (final (task, handle) in [(a, first), (b, second)]) {
          task
            ..status = GopeedTaskStatus.done
            ..downloaded = 8192
            ..speed = 0;
          transport.emit(
            GopeedTaskEvent(type: GopeedTaskEventType.done, taskId: task.id),
          );
          await (handle as CompletingDownloadTransportHandleV2)
              .completion
              .timeout(timeout);
          expect(handle.current.status, DownloadTransportStatus.complete);
        }
        expect(summaries, [
          (0, 2, 0.0),
          (500, 2, 6144.0),
          (550, 3, 3072.0),
          (550, 2, 3072.0),
          (1050, 2, 6144.0),
          (1050, 1, 2048.0),
          (1050, 2, 2048.0),
          (1050, 1, 2048.0),
          (1050, 2, 2048.0),
          (1050, 1, 2048.0),
          (1050, 0, 0.0),
        ]);

        before = localGateway.debugActiveSummaryHandleVisits;
        transport.emit(
          GopeedTaskEvent(type: GopeedTaskEventType.progress, taskId: a.id),
        );
        await Future<void>.delayed(Duration.zero);
        expect(localGateway.debugActiveSummaryHandleVisits, before);
        expect(summaries, hasLength(11));
        await localGateway.dispose().timeout(timeout);
        // Disposal's explicit forced zero summary stays observable too.
        expect(summaries, hasLength(12));
        expect(summaries.last, (1050, 0, 0.0));
        // ignore: avoid_print
        print(
          'GOPEED_SUMMARY_VISITS archives=$archived progress=20 '
          'discardedVisits=$discardedVisits trace=$summaries',
        );
      });
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test('C71 actual Gopeed active minority summaries preserve the ordered wire', () async {
    const timeout = _C71ActiveSummaryFixture.timeout;
    final fixture = _C71ActiveSummaryFixture(tempDir.path);
    final gateway = fixture.gateway;
    await withClock(fixture.testClock, () async {
      try {
        fixture.archives(120);
        final a = fixture.task('a', GopeedTaskStatus.running);
        final b = fixture.task('b', GopeedTaskStatus.running);
        final handles = await fixture.recover();
        final first = handles[120];
        final second = handles[121];
        expect(handles, hasLength(122));
        expect([first.taskId, second.taskId], ['aw_a', 'aw_b']);
        expect(fixture.summaries, [(0, 2, 0.0)]);
        expect(fixture.transport.statusPolls, 2);
        fixture.phase('initial', 0, 122, 122);

        // Real 350ms native progress cadence, 240 accepted summaries from
        // 480 polls. The other 240 samples retain the previous C20 throttle.
        var before = gateway.debugActiveSummaryHandleVisits;
        final clocks = fixture.clockReads;
        final polls = fixture.transport.statusPolls;
        final expected = <(int, int, double)>[(0, 2, 0.0)];
        for (var i = 1; i <= 480; i++) {
          fixture.at(i * 350);
          await fixture.progress(
            i.isOdd ? a : b,
            i.isOdd ? first : second,
            i * 1024,
            (i + 1) * 1024,
          );
          if (i.isEven) {
            expected.add((i * 350, 2, (i * 2 + 1) * 1024.0));
          }
          expect(fixture.summaries.last, expected.last);
          expect(fixture.summaries.length, expected.length);
        }
        expect(fixture.summaries, expected);
        expect(fixture.clockReads - clocks, 1200);
        expect(fixture.transport.statusPolls - polls, 480);
        fixture.phase('steady', before, 122 * 240, 2 * 240);

        // Backward wall time still goes through the original summary gate.
        // Task A's last poll was 350ms earlier, so this is a genuine poll.
        fixture.at(167900);
        before = gateway.debugActiveSummaryHandleVisits;
        await fixture.progress(a, first, 500000, 17);
        expect(fixture.summaries, expected);
        fixture.phase('backward', before, 0, 0);

        // Even a clean forced observation must scan the full original map.
        before = gateway.debugActiveSummaryHandleVisits;
        final same = await fixture.recover();
        expect(same, orderedEquals(handles));
        expected.add((167900, 2, (481 * 1024 + 17).toDouble()));
        expect(fixture.summaries, expected);
        fixture.phase('forced', before, 122, 122);

        // A dirty attach invalidates immediately, even before a summary.
        fixture.task('new_archive', GopeedTaskStatus.done);
        before = gateway.debugActiveSummaryHandleVisits;
        final attached = await gateway.attach('aw_new_archive').timeout(timeout);
        expect(attached!.current.status, DownloadTransportStatus.complete);
        expect(fixture.summaries, expected);
        fixture.phase('attach', before, 0, 0);
        fixture.at(168000);
        before = gateway.debugActiveSummaryHandleVisits;
        await fixture.progress(a, first, 501000, 2048);
        expect(fixture.summaries, expected);
        fixture.phase('dirty-no-publish', before, 123, 123);

        // Neither the dirty scan nor an ordinary skipped sample moves the
        // timestamp from the force at 167900.
        fixture.at(168399);
        before = gateway.debugActiveSummaryHandleVisits;
        await fixture.progress(b, second, 502000, 4096);
        expect(fixture.summaries, expected);
        fixture.phase('before-boundary', before, 0, 0);
        fixture.at(168400);
        before = gateway.debugActiveSummaryHandleVisits;
        await fixture.progress(a, first, 503000, 8192);
        expected.add((168400, 2, 12288.0));
        expect(fixture.summaries, expected);
        fixture.phase('boundary', before, 123, 2);

        // The actual callback may start a new asynchronous gateway command.
        // Its removal publishes the original forced summary after the
        // current event and retires all cached references to the old map.
        Future<void>? removing;
        fixture.onSummary = () {
          removing = gateway.removeTracking('aw_new_archive');
        };
        fixture.at(168900);
        before = gateway.debugActiveSummaryHandleVisits;
        await fixture.progress(b, second, 504000, 16384);
        expect(removing, isNotNull);
        await removing!.timeout(timeout);
        expected.addAll([(168900, 2, 24576.0), (168900, 2, 24576.0)]);
        expect(fixture.summaries, expected);
        fixture.phase('callback-remove', before, 123 + 122, 2 + 122);

        before = gateway.debugActiveSummaryHandleVisits;
        final lastPolls = fixture.transport.statusPolls;
        fixture.transport.emit(const GopeedTaskEvent(
          type: GopeedTaskEventType.progress,
          taskId: 'gp_new_archive',
        ));
        await Future<void>.delayed(Duration.zero);
        expect(fixture.transport.statusPolls, lastPolls);
        expect(fixture.summaries, expected);
        fixture.phase('retired-event', before, 0, 0);
      } finally {
        final before = gateway.debugActiveSummaryHandleVisits;
        await fixture.dispose();
        fixture.phase('disposed', before, 0, 0);
      }
      expect(fixture.summaries.last, (168900, 0, 0.0));
      expect(fixture.transport.deleteQueries, hasLength(1));
      expect(fixture.transport.statusPolls, 487);
      fixture.finishWire('minority');
    });

    // Real replacement reorders the map entry. Preserve double summation
    // order, not just mathematical equality of the integer byte rates.
    final edge = _C71ActiveSummaryFixture(tempDir.path);
    await withClock(edge.testClock, () async {
      try {
        edge.archives(61);
        const big = 1 << 53;
        final a = edge.task('a', GopeedTaskStatus.running, speed: big);
        final b = edge.task('b', GopeedTaskStatus.running, speed: 1);
        edge.task('c', GopeedTaskStatus.running, speed: 1);
        final initial = await edge.recover();
        final old = initial[61] as CompletingDownloadTransportHandleV2;
        expect(edge.summaries, [(0, 3, big.toDouble())]);
        edge.phase('order-initial', 0, 64, 64);
        edge.at(500);
        var before = edge.gateway.debugActiveSummaryHandleVisits;
        await edge.progress(b, initial[62], 2, 1);
        expect(edge.summaries.last, (500, 3, big.toDouble()));
        edge.phase('order-before', before, 64, 3);

        edge.transport.tasks.remove(a.id);
        edge.task('a_replacement', GopeedTaskStatus.running,
            speed: big, logicalId: 'aw_a');
        before = edge.gateway.debugActiveSummaryHandleVisits;
        final next = await edge.recover();
        await old.completion.timeout(timeout);
        expect(next.last.taskId, 'aw_a');
        expect(identical(next.last, initial[61]), isFalse);
        expect(edge.summaries.last, (500, 3, (big + 2).toDouble()));
        edge.phase('order-replaced', before, 64, 64);
        edge.at(1000);
        before = edge.gateway.debugActiveSummaryHandleVisits;
        await edge.progress(b, next[61], 3, 1);
        expect(edge.summaries.last, (1000, 3, (big + 2).toDouble()));
        edge.phase('order-after', before, 64, 3);

        before = edge.gateway.debugActiveSummaryHandleVisits;
        edge.transport.emit(const GopeedTaskEvent(
          type: GopeedTaskEventType.progress, taskId: 'gp_a',
        ));
        await Future<void>.delayed(Duration.zero);
        edge.phase('order-retired', before, 0, 0);
      } finally {
        final before = edge.gateway.debugActiveSummaryHandleVisits;
        await edge.dispose();
        edge.phase('order-disposed', before, 0, 0);
      }
      expect(edge.summaries.last, (1000, 0, 0.0));
      edge.finishWire('order');
    });

    // Small inventory, exact half, just over half, and densely active sets
    // keep the previous full-scan semantics when no minority cache applies.
    for (final (name, total, active) in [
      ('small', 63, 1),
      ('half', 64, 32),
      ('over-half', 64, 33),
      ('dense', 64, 64),
    ]) {
      final control = _C71ActiveSummaryFixture(tempDir.path);
      await withClock(control.testClock, () async {
        try {
          control.archives(total - active);
          final task = control.task('a', GopeedTaskStatus.running);
          for (var i = 1; i < active; i++) {
            control.task('active_$i', GopeedTaskStatus.wait);
          }
          final handles = await control.recover();
          expect(handles, hasLength(total));
          expect(control.summaries, [(0, active, 0.0)]);
          control.phase('$name-initial', 0, total, total);
          control.at(500);
          final before = control.gateway.debugActiveSummaryHandleVisits;
          await control.progress(task, handles[total - active], 2, 1024);
          expect(control.summaries.last, (500, active, 1024.0));
          control.phase('$name-steady', before, total,
              name == 'half' ? active : total);
        } finally {
          final before = control.gateway.debugActiveSummaryHandleVisits;
          await control.dispose();
          control.phase('$name-disposed', before, 0, 0);
        }
        control.finishWire(name);
      });
    }

    // A custom Clock can reenter shutdown synchronously on either summary
    // clock read. Cache choice occurs after the first read; invalidation
    // on the second must not be overwritten by the enclosing observation.
    for (final (name, hookOffset) in [('clock-gate', 2), ('clock-publish', 3)]) {
      final reentrant = _C71ActiveSummaryFixture(tempDir.path);
      await withClock(reentrant.testClock, () async {
        try {
          reentrant.archives(63);
          final task = reentrant.task('a', GopeedTaskStatus.running);
          final handles = await reentrant.recover();
          reentrant.phase('$name-initial', 0, 64, 64);
          Future<void>? closing;
          reentrant.clockHookAt = reentrant.clockReads + hookOffset;
          reentrant.onClock = () {
            closing = reentrant.gateway.dispose();
          };
          reentrant.at(500);
          final before = reentrant.gateway.debugActiveSummaryHandleVisits;
          await reentrant.progress(task, handles.last, 2, 1024);
          expect(closing, isNotNull);
          await closing!.timeout(timeout);
          expect(reentrant.summaries, [(0, 1, 0.0), (500, 1, 1024.0), (500, 0, 0.0)]);
          reentrant.phase('$name-reentered', before, 64,
              hookOffset == 2 ? 64 : 1);
          expect(reentrant.clockHookAt, isNull);
        } finally {
          await reentrant.dispose();
        }
        reentrant.finishWire(name);
      });
    }
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('slow native status merges trailing progress without waiting timers', () async {
    final fixture = fakeAsync((time) {
      final fixture = _PollFixture(time);
      fixture.task.downloaded = 256;
      final gate = fixture.hold(GopeedTaskEventType.progress);
      expect(fixture.transport.statusPolls, 2);

      // The native call is still pending during five throttle windows.
      for (var i = 1; i <= 5; i++) {
        fixture.task.downloaded = 256 + i * 128;
        fixture.emit(GopeedTaskEventType.progress);
        expect(time.nonPeriodicTimerCount, 0);
        time.elapse(_PollFixture.throttle);
        expect(fixture.transport.statusPolls, 2);
        expect(time.nonPeriodicTimerCount, 0);
      }

      gate.complete();
      time.flushMicrotasks();
      expect(fixture.transport.statusPolls, 3);
      expect(fixture.handle.current.transferredBytes, 896);
      expect(time.nonPeriodicTimerCount, 0);
      time.elapse(_PollFixture.throttle * 2);
      expect(fixture.transport.statusPolls, 3);
      return fixture;
    });
    await fixture.dispose();
  });

  test('quick native status preserves throttle and a forced read absorbs its timer', () async {
    final fixture = fakeAsync((time) {
      final fixture = _PollFixture(time);
      final gate = fixture.hold(GopeedTaskEventType.progress);
      fixture.emit(GopeedTaskEventType.progress);
      time.elapse(const Duration(milliseconds: 20));
      gate.complete();
      time.flushMicrotasks();
      expect(fixture.transport.statusPolls, 2);
      expect(time.nonPeriodicTimerCount, 1);

      time.elapse(const Duration(milliseconds: 29));
      expect(fixture.transport.statusPolls, 2);
      time.elapse(const Duration(milliseconds: 1));
      expect(fixture.transport.statusPolls, 3);
      expect(time.nonPeriodicTimerCount, 0);

      fixture.emit(GopeedTaskEventType.progress);
      expect(time.nonPeriodicTimerCount, 1);
      fixture.emit(GopeedTaskEventType.start);
      expect(fixture.transport.statusPolls, 4);
      expect(time.nonPeriodicTimerCount, 0);
      time.elapse(_PollFixture.throttle);
      expect(fixture.transport.statusPolls, 4);
      return fixture;
    });
    await fixture.dispose();
  });

  test('forced lifecycle status survives a pending read but completion clears it', () async {
    final fixture = fakeAsync((time) {
      final fixture = _PollFixture(time);
      final first = fixture.hold(GopeedTaskEventType.progress);
      fixture.emit(GopeedTaskEventType.progress);
      time.elapse(const Duration(milliseconds: 10));
      fixture.task.status = GopeedTaskStatus.pause;
      fixture.emit(GopeedTaskEventType.pause);
      expect(fixture.handle.current.status, DownloadTransportStatus.paused);
      expect(fixture.transport.statusPolls, 2);

      // The forced pause poll is not held until the ordinary throttle expires.
      first.complete();
      time.flushMicrotasks();
      expect(fixture.transport.statusPolls, 3);
      expect(fixture.handle.current.status, DownloadTransportStatus.paused);
      expect(time.nonPeriodicTimerCount, 0);

      fixture.task.status = GopeedTaskStatus.running;
      final second = fixture.hold(GopeedTaskEventType.start);
      fixture.emit(GopeedTaskEventType.progress);
      fixture.emit(GopeedTaskEventType.start);
      expect(fixture.transport.statusPolls, 4);
      fixture.task
        ..status = GopeedTaskStatus.done
        ..downloaded = 2048;
      var completed = false;
      unawaited(
        (fixture.handle as CompletingDownloadTransportHandleV2)
            .completion
            .then<void>((_) {
              completed = true;
            }),
      );
      fixture.emit(GopeedTaskEventType.done);
      expect(completed, isTrue);
      expect(fixture.handle.current.status, DownloadTransportStatus.complete);
      expect(fixture.handle.current.transferredBytes, 2048);
      // Completion retains its independent authoritative native status query.
      expect(fixture.transport.statusPolls, 5);

      second.complete();
      time.flushMicrotasks();
      time.elapse(_PollFixture.throttle * 2);
      expect(fixture.transport.statusPolls, 5);
      expect(fixture.handle.current.status, DownloadTransportStatus.complete);
      expect(time.nonPeriodicTimerCount, 0);
      return fixture;
    });
    await fixture.dispose();
  });

  test('source replacement drops old forced demand until explicit resume', () async {
    final fixture = fakeAsync((time) {
      final fixture = _PollFixture(time);
      final oldStatus = fixture.hold(GopeedTaskEventType.progress);
      fixture.emit(GopeedTaskEventType.start);
      expect(fixture.transport.statusPolls, 2);

      var replaced = false;
      unawaited(
        (fixture.handle as SourceRenewingDownloadTransportHandleV2)
            .replaceSource(
              url: 'https://cdn.example/renewed.mp4',
              headers: const {},
            )
            .then<void>((value) {
              replaced = value;
            }),
      );
      time.flushMicrotasks();
      expect(replaced, isTrue);
      expect(fixture.handle.current.status, DownloadTransportStatus.paused);
      fixture.emit(GopeedTaskEventType.progress);
      oldStatus.complete();
      time.flushMicrotasks();
      time.elapse(_PollFixture.throttle * 2);
      expect(fixture.transport.statusPolls, 2);
      expect(fixture.handle.current.status, DownloadTransportStatus.paused);
      expect(time.nonPeriodicTimerCount, 0);

      var resumed = false;
      unawaited(
        fixture.handle.resume().then<void>((value) {
          resumed = value;
        }),
      );
      time.flushMicrotasks();
      expect(resumed, isTrue);
      expect(fixture.transport.statusPolls, 3);
      expect(fixture.handle.current.status, DownloadTransportStatus.running);
      return fixture;
    });
    await fixture.dispose();
  });

  test('failed status drains newer demand and pause/dispose clear pending work', () async {
    late final Completer<void> beforeDispose;
    final fixture = fakeAsync((time) {
      final fixture = _PollFixture(time);
      final failed = fixture.hold(GopeedTaskEventType.progress);
      fixture.task.downloaded = 512;
      fixture.emit(GopeedTaskEventType.progress);
      time.elapse(_PollFixture.throttle);
      failed.completeError(StateError('native status failed'));
      time.flushMicrotasks();
      expect(fixture.transport.statusPolls, 3);
      expect(fixture.handle.current.transferredBytes, 512);

      time.elapse(_PollFixture.throttle);
      final beforePause = fixture.hold(GopeedTaskEventType.progress);
      fixture.emit(GopeedTaskEventType.progress);
      var paused = false;
      unawaited(
        fixture.handle.pause().then<void>((value) {
          paused = value;
        }),
      );
      time.flushMicrotasks();
      expect(paused, isTrue);
      expect(fixture.handle.current.status, DownloadTransportStatus.paused);
      beforePause.complete();
      time.flushMicrotasks();
      time.elapse(_PollFixture.throttle);
      expect(fixture.transport.statusPolls, 4);
      expect(fixture.handle.current.status, DownloadTransportStatus.paused);

      fixture.task.status = GopeedTaskStatus.running;
      beforeDispose = fixture.hold(GopeedTaskEventType.start);
      fixture.emit(GopeedTaskEventType.progress);
      fixture.emit(GopeedTaskEventType.start);
      expect(fixture.transport.statusPolls, 5);
      return fixture;
    });

    // Complete the held native reply only after the actual awaited disposal,
    // then use the same fake clock to prove no stale trailing demand survives.
    await fixture.dispose();
    fixture.time.run((time) {
      beforeDispose.complete();
      time.flushMicrotasks();
      time.elapse(_PollFixture.throttle * 2);
      expect(fixture.transport.statusPolls, 5);
      expect(time.nonPeriodicTimerCount, 0);
    });
  });

  test('pause, resume, and cancel (force=true) control Gopeed tasks cleanly', () async {
    final handle = await gateway.start(
      DownloadTaskSpecV2(
        taskId: 'aw_v2_dl_00000000000000000000000000000003_g1',
        url: 'https://cdn.example/ep3.mp4',
        destinationPath: p.join(tempDir.path, 'ep3.mp4'),
        headers: const <String, String>{},
        allowPause: true,
        retries: 1,
        parallelChunks: 2,
      ),
    );

    expect(await handle.pause(), isTrue);
    expect(handle.current.status, DownloadTransportStatus.paused);
    expect(handle.current.activeConnections, 0);

    expect(await handle.resume(), isTrue);
    expect(handle.current.status, DownloadTransportStatus.running);

    expect(await handle.cancel(), isTrue);
    expect(handle.current.status, DownloadTransportStatus.canceled);
    expect(transport.deleteQueries, <String>['force=true']);
    expect(await gateway.attach(handle.taskId), isNull);
  });

  test('403 failure maps to sourceExpired and replaceSource patches then resumes in place', () async {
    final handle = await gateway.start(
      DownloadTaskSpecV2(
        taskId: 'aw_v2_dl_00000000000000000000000000000004_g1',
        url: 'https://cdn.example/expired.mp4',
        destinationPath: p.join(tempDir.path, 'ep4.mp4'),
        headers: const <String, String>{'Cookie': 'old=1'},
        allowPause: true,
        retries: 1,
        parallelChunks: 4,
        expectedBytes: 4096,
      ),
    );

    final task = transport.tasks['gp_1']!;
    task
      ..status = GopeedTaskStatus.error
      ..downloaded = 1024
      ..errorCode = 'http_403'
      ..errorDetail = 'http request fail, code:403';
    transport.emit(
      const GopeedTaskEvent(
        type: GopeedTaskEventType.error,
        taskId: 'gp_1',
        error: 'http request fail, code:403',
      ),
    );
    await (handle as CompletingDownloadTransportHandleV2).completion;

    expect(handle.current.status, DownloadTransportStatus.failed);
    expect(handle.current.failureCategory, DownloadFailureCategory.sourceExpired);

    final renewable = handle as SourceRenewingDownloadTransportHandleV2;
    final renewed = await renewable.replaceSource(
      url: 'https://cdn.example/fresh.mp4',
      headers: const <String, String>{'Cookie': 'new=2'},
      expectedBytes: 4096,
    );
    expect(renewed, isTrue);
    expect(transport.patchPayloads.single['req']['url'], 'https://cdn.example/fresh.mp4');
    expect(
      transport.patchPayloads.single['req']['extra']['header'],
      <String, String>{'Cookie': 'new=2'},
    );
    // Transitions to paused so DownloadManagerV2 calls resume() in place.
    // Simulate Gopeed emitting task.progress right after PATCH while task.status
    // is still `error`: it must NOT re-emit the stale 403 failure.
    transport.emit(
      const GopeedTaskEvent(type: GopeedTaskEventType.progress, taskId: 'gp_1'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(handle.current.status, DownloadTransportStatus.paused);
    expect(await handle.resume(), isTrue);
    expect(handle.current.status, DownloadTransportStatus.running);
  });

  test('rehydrate recovers tasks mapped via req.labels after restart', () async {
    transport.tasks['gp_persisted'] = _FakeTaskRecord(
      id: 'gp_persisted',
      url: 'https://cdn.example/ep5.mp4',
      savePath: tempDir.path,
      fileName: 'ep5.mp4',
      headers: const <String, String>{},
      labels: const <String, String>{
        kGopeedAwTaskIdLabel: 'aw_v2_dl_00000000000000000000000000000005_g1',
      },
      connections: 3,
      total: 1000,
      downloaded: 250,
      status: GopeedTaskStatus.pause,
    );

    final recovered = await gateway.rehydrate();
    expect(recovered, hasLength(1));
    expect(
      recovered.single.taskId,
      'aw_v2_dl_00000000000000000000000000000005_g1',
    );
    expect(recovered.single.current.status, DownloadTransportStatus.paused);
    expect(recovered.single.current.transferredBytes, 250);
    expect(recovered.single.current.configuredConnections, 3);
    expect(
      await gateway.attach('aw_v2_dl_00000000000000000000000000000005_g1'),
      same(recovered.single),
    );
  });


  test('C74 actual 16 page chapter starts decode complete archive without unused tasks', () async {
    const deadline = Duration(seconds: 8);
    const pageCount = 16;
    const chapterId = 'aw_v2_manga_00000000000000000000000000000074_g1';
    final chapterDir = p.join(tempDir.path, 'manga', 'c74-series', 'chapter');
    final localGateway = GopeedDownloadGateway(
      client: client,
      autoStartEngine: false,
      capabilities: const PlatformCapabilities.forEnvironment(
        isWeb: false, operatingSystem: 'linux',
      ),
    );
    for (var i = 0; i < 600; i++) {
      final id = 'gp_archive_$i';
      final task = _FakeTaskRecord(
        id: id, url: 'https://fixture.test/archive/$i',
        savePath: '/archive', fileName: '$i.png',
        headers: {'Referer': 'https://fixture.test/', 'User-Agent': 'archive'},
        labels: {
          kGopeedAwTaskIdLabel: 'archive-$i',
          kGopeedAwDisplayNameLabel: 'Archive $i',
        },
        connections: 1, total: tinyMangaPng.length,
        downloaded: tinyMangaPng.length,
        status: i % 10 == 0 ? GopeedTaskStatus.error : GopeedTaskStatus.done,
      );
      if (i % 10 == 0) {
        task.errorCode = 'fixture';
        task.errorDetail = 'archived error';
      }
      transport.tasks[id] = task;
    }
    final gates = List.generate(pageCount, (_) => _CreateReplyGate());
    transport.createReplyGates.addAll(gates);
    final requests = <(String, String, String, String)>[];
    transport.requestTrace = requests;
    final emitted = <DownloadTransportSnapshot>[];
    StreamSubscription<DownloadTransportSnapshot>? subscription;
    MangaChapterTransportHandleV2? chapterHandle;
    final digest = sha256.convert(tinyMangaPng).toString();
    try {
      // C74_CHAPTER_BEGIN
      final chapter = await localGateway.startMangaChapter(
        MangaChapterTransportSpecV2(
          taskId: chapterId, mangaId: 'fixture-manga', chapterId: 'chapter',
          destinationDirectory: chapterDir,
          pages: [
            for (var i = 0; i < pageCount; i++)
              MangaPage(index: i, imageUrl: 'https://fixture.test/page/$i.png',
                headers: const {
                  'Referer': 'https://fixture.test/',
                  'User-Agent': 'chapter',
                }),
          ],
          retries: 1, maxConcurrentPages: 1,
        ),
      ).timeout(deadline) as MangaChapterTransportHandleV2;
      chapterHandle = chapter;
      subscription = chapter.snapshots.listen(emitted.add);
      expect(chapter.recoveryOnly, isFalse);
      expect(chapter.current.status, DownloadTransportStatus.queued);
      for (var i = 0; i < pageCount; i++) {
        final gpId = await gates[i].entered.future.timeout(deadline);
        expect(gpId, 'gp_${i + 1}');
        expect(transport.tasks.length, 601 + i);
        final fileName = '${(i + 1).toString().padLeft(4, '0')}.png';
        final awId = '${chapterId}_p${(i + 1).toString().padLeft(4, '0')}';
        final native = transport.tasks[gpId]!;
        expect(native.url, 'https://fixture.test/page/$i.png');
        expect(native.savePath, chapterDir);
        expect(native.fileName, fileName);
        expect(native.connections, 1);
        expect(native.headers, {
          'Referer': 'https://fixture.test/',
          'User-Agent': 'chapter',
        });
        expect(native.labels, {
          kGopeedAwTaskIdLabel: awId,
          kGopeedAwDisplayNameLabel: fileName,
          kGopeedAwGroupIdLabel: chapterId,
          kGopeedAwGroupNameLabel: 'c74-series • chapter',
          kGopeedAwGroupTotalLabel: '$pageCount',
        });
        // The held create response ensures the actual page subscription is
        // established before sending its simulated native terminal callback.
        final attached = chapter.snapshots.firstWhere((s) =>
          s.status == DownloadTransportStatus.running && s.completedPages == i
        ).timeout(deadline);
        gates[i].release.complete();
        final running = await attached;
        expect(running.completedPages, i);
        expect(running.progress, i / pageCount);
        expect(running.transferredBytes, i * tinyMangaPng.length);
        expect(running.configuredConnections, 1);
        expect(running.activeConnections, 0);
        final child = (await localGateway.attach(awId))!;
        expect(child.current.status, DownloadTransportStatus.queued);
        final path = File(p.join(native.savePath, native.fileName));
        await path.writeAsBytes(tinyMangaPng, flush: true);
        native.status = GopeedTaskStatus.done;
        native.downloaded = native.total = tinyMangaPng.length;
        final checkpointed = chapter.snapshots.firstWhere(
          (s) => s.completedPages == i + 1,
        ).timeout(deadline);
        transport.emit(GopeedTaskEvent(type: GopeedTaskEventType.done, taskId: gpId));
        final completed = await checkpointed;
        expect(completed.status, i == pageCount - 1
            ? DownloadTransportStatus.complete : DownloadTransportStatus.running);
        expect(completed.progress, (i + 1) / pageCount);
        expect(completed.transferredBytes, (i + 1) * tinyMangaPng.length);
        expect(completed.configuredConnections, 1);
        expect(completed.activeConnections, 0);
        expect(child.current.status, DownloadTransportStatus.complete);
        expect(child.current.transferredBytes, tinyMangaPng.length);
        final manifest = (await MangaChapterManifestV2.readFrom(Directory(chapterDir)))!;
        expect(manifest.completedIndexes, {for (var k = 0; k <= i; k++) k});
        expect(manifest.pageDigests, {for (var k = 0; k <= i; k++) k: digest});
        expect(manifest.isComplete, i == pageCount - 1);
        expect(await path.readAsBytes(), tinyMangaPng);
      }
      await Future<void>.delayed(Duration.zero);
      expect(emitted, hasLength(pageCount * 2));
      expect(transport.statusPolls, pageCount);
      expect(transport.createPayloads, hasLength(pageCount));
      expect(transport.createReplyGates, isEmpty);
      expect(requests.map((r) => [r.$1, r.$2, r.$3]), [
        for (var i = 1; i <= pageCount; i++) ...[
          ['GET', '/api/v1/tasks', ''],
          ['POST', '/api/v1/tasks', ''],
          ['GET', '/api/v1/tasks/gp_$i/status', ''],
        ],
      ]);
      for (var i = 0; i < 600; i++) {
        expect(transport.tasks['gp_archive_$i']!.status,
            i % 10 == 0 ? GopeedTaskStatus.error : GopeedTaskStatus.done);
      }
      final manifest = (await MangaChapterManifestV2.readFrom(Directory(chapterDir)))!;
      expect(manifest.mangaId, 'fixture-manga');
      expect(manifest.chapterId, 'chapter');
      expect(manifest.pageCount, pageCount);
      expect(manifest.isComplete, isTrue);
      expect(chapter.current.status, DownloadTransportStatus.complete);
      // C74_CHAPTER_END
      _c74Wire('chapter', [
        requests.map((r) => [r.$1, r.$2, r.$3,
          r.$4.replaceAll(tempDir.path, '<tmp>')]).toList(),
        emitted.map(_c74SnapshotWire).toList(),
        manifest.toJson(), transport.tasks.length,
      ]);
    } finally {
      for (final gate in gates) {
        if (!gate.release.isCompleted) gate.release.complete();
      }
      await subscription?.cancel();
      await chapterHandle?.dispose().timeout(deadline);
      await localGateway.dispose().timeout(deadline);
    }
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('C74 targeted inventory preserves first owner, raw DTO and late errors', () async {
    final trace = <(String, String, String, String)>[];
    transport.requestTrace = trace;
    final wire = <Object?>[];
    final rich = <String, dynamic>{
      'id': 'first', 'protocol': 'http', 'status': 'future-status',
      'error': {'code': '429', 'detail': 'first detail'},
      'progress': {
        'used': 3.9, 'speed': 7, 'downloaded': 12.8,
        'uploadSpeed': -3, 'uploaded': 4,
      },
      'meta': {
        'req': {
          'rawUrl': 'https://fixture.test/fallback',
          'extra': {'header': {'a': 42, 'b': null, 'c': ['x', 3], 'd': {'nested': true}}},
          'labels': {kGopeedAwTaskIdLabel: '  target  ', 'zero': 5, 'ignored': null},
        },
        'opts': {'path': '/virtual', 'name': 'fallback.png', 'size': 99.9,
          'extra': {'connections': -4}},
        'res': {'size': 'not numeric'},
      },
    };
    final rows = <Object?>[
      42,
      {'id': 'none', 'meta': false, 'error': false, 'progress': []},
      _c74Row('blank', ' \n '),
      _c74Row('numeric', 41),
      rich,
      _c74Row('duplicate', 'target'),
      {'id': 'after', 'meta': {'req': {'labels': [1], 'extra': {'header': false}}}},
      null,
    ];
    Future<GopeedTask?> find(String? raw, String id) async {
      transport.nextRawListReply = raw;
      return _c74Find(client, id);
    }
    GopeedTask richTask;
    // C74_TARGETED_BEGIN
    richTask = (await find(_c74Envelope(rows), 'target'))!;
    expect(_c74TaskWire(richTask), [
      'first', 'http', 'fallback.png', 'ready', '429', 'first detail',
      3, 7, 12, -3, 4, 'https://fixture.test/fallback',
      [['a', '42'], ['c', '[x, 3]'], ['d', '{nested: true}']],
      [[kGopeedAwTaskIdLabel, '  target  '], ['zero', '5']],
      'target', '/virtual', 'fallback.png', 99, 1,
    ]);
    expect(() => richTask.headers['new'] = 'x', throwsUnsupportedError);
    expect(() => richTask.labels.clear(), throwsUnsupportedError);
    wire.add(_c74TaskWire(richTask));
    final absent = await find(_c74Envelope(rows), 'absent');
    expect(absent, isNull);
    final empty = await find(_c74Envelope(rows), '');
    expect(empty, isNull);
    final numeric = (await find(_c74Envelope(rows), '41'))!;
    expect(numeric.id, 'numeric');
    expect(numeric.awTaskId, '41');
    wire.add([absent, empty, _c74TaskWire(numeric)]);
    // C74_TARGETED_END

    // C74_PUBLIC_BEGIN
    transport.nextRawListReply = _c74Envelope(rows);
    final all = await client.listTasks();
    expect(all.map((t) => t.id), ['none', 'blank', 'numeric', 'first', 'duplicate', 'after']);
    expect(_c74TaskWire(all[3]), _c74TaskWire(richTask));
    expect(all[0].progress.downloaded, 0);
    expect(all[1].awTaskId, isNull);
    expect(all[5].headers, isEmpty);
    expect(all[5].labels, isEmpty);
    wire.add(all.map(_c74TaskWire).toList());
    // C74_PUBLIC_END

    Future<void> rejected(Map<String, dynamic> late) async {
      try {
        await find(_c74Envelope([_c74Row('matched', 'target'), late]), 'target');
        fail('Malformed late row must not return the earlier match');
      } catch (error) {
        expect(error, isA<TypeError>());
        wire.add([error.runtimeType.toString(), error.toString()]);
      }
    }

    // C74_LATE_BEFORE_BEGIN
    await rejected(_c74Row('bad', 'unrelated')..['id'] = 3);
    await rejected(_c74Row('bad', 'target')..['status'] = 3);
    await rejected(_c74Row('bad', 'unrelated')..['error'] = {'code': 'x', 'detail': 3});
    final badUrl = _c74Row('bad', 'target');
    badUrl['meta']['req']['url'] = false;
    await rejected(badUrl);
    // C74_LATE_BEFORE_END

    // C74_LATE_AFTER_BEGIN
    final badPath = _c74Row('bad', 'target');
    badPath['meta']['opts']['path'] = 3;
    await rejected(badPath);
    final badFile = _c74Row('bad', 'unrelated');
    badFile['meta']['opts']['name'] = false;
    await rejected(badFile);
    // C74_LATE_AFTER_END

    // C74_ENVELOPES_BEGIN
    expect(await find('', 'target'), isNull);
    expect(await find(_c74Envelope(null), 'target'), isNull);
    expect(await find(_c74Envelope([]), 'target'), isNull);
    expect(await find(_c74Envelope([false, 3, null, 'x']), 'target'), isNull);
    for (final raw in [
      _c74Envelope({'id': 'not a list'}),
      'not json',
      '[]',
      jsonEncode({'code': GopeedRespCode.unauthorized, 'msg': 'fixture denied'}),
    ]) {
      try {
        await find(raw, 'target');
        fail('Unexpected accepted list envelope');
      } catch (error) {
        if (raw.contains('fixture denied')) {
          expect(error, isA<GopeedApiException>());
          final denied = error as GopeedApiException;
          expect(denied.code, GopeedRespCode.unauthorized);
          expect(denied.message, 'fixture denied');
        } else {
          expect(error, isA<FormatException>());
        }
        wire.add([error.runtimeType.toString(), error.toString()]);
      }
    }
    // C74_ENVELOPES_END
    expect(trace, hasLength(19));
    expect(trace.every((r) => r == ('GET', '/api/v1/tasks', '', '')), isTrue);
    _c74Wire('targeted', [wire, trace.length]);
  });

  test('C74 custom raw getter order is preserved, including discarded failures', () {
    final wire = <Object?>[];
    final fullReads = <String>[];
    final selectedReads = <String>[];
    final missedReads = <String>[];
    final previousReads = <String>[];

    // C74_CUSTOM_BEGIN
    final full = GopeedTask.fromJson(_c74CustomRow(fullReads));
    final selected = _c74SelectRow(
        _c74CustomRow(selectedReads), 'custom-owner', keepMatch: true)!;
    expect(_c74SelectRow(_c74CustomRow(missedReads), 'other', keepMatch: true), isNull);
    expect(_c74SelectRow(
        _c74CustomRow(previousReads), 'custom-owner', keepMatch: false), isNull);
    expect(_c74TaskWire(full), _c74TaskWire(selected));
    expect(full.name, 'edited by header');
    expect(full.awTaskId, 'custom-owner');
    expect(full.url, 'https://fixture.test/custom');
    expect(full.headers, {'X-Trace': 'header'});
    expect(full.labels, {kGopeedAwTaskIdLabel: ' custom-owner ', 'extra': '9'});
    expect(full.totalSize, 77);
    expect(full.connections, 1);
    expect(fullReads, selectedReads);
    expect(fullReads, missedReads);
    expect(fullReads, previousReads);
    expect(fullReads, containsAllInOrder([
      'row/meta', 'meta/req', 'req/extra', 'meta/opts',
      'opts/extra', 'meta/res', 'row/error', 'row/progress',
      'reqExtra/header', 'string/header', 'req/labels',
      'string/ custom-owner ', 'optsExtra/connections',
      'row/id', 'row/protocol', 'row/name', 'row/status',
      'error/code', 'error/detail', 'progress/used', 'progress/speed',
      'progress/downloaded', 'progress/uploadSpeed', 'progress/uploaded',
      'req/url', 'req/rawUrl', 'opts/path', 'opts/name', 'res/size', 'opts/size',
    ]));
    wire.add([_c74TaskWire(full), fullReads, selectedReads, missedReads, previousReads]);
    // C74_CUSTOM_END

    // C74_CUSTOM_ERRORS_BEGIN
    for (final failProgress in [true, false]) {
      final oldReads = <String>[];
      final discardReads = <String>[];
      Object? oldError;
      Object? discardedError;
      try {
        GopeedTask.fromJson(_c74CustomRow(oldReads,
          failProgress: failProgress, failPath: true));
      } catch (error) {
        oldError = error;
      }
      try {
        _c74SelectRow(_c74CustomRow(discardReads,
          failProgress: failProgress, failPath: true), 'prior',
          keepMatch: false);
      } catch (error) {
        discardedError = error;
      }
      expect(oldError, isNotNull);
      expect(discardedError, isNotNull);
      expect(discardedError.runtimeType, oldError.runtimeType);
      expect(discardedError.toString(), oldError.toString());
      expect(oldReads, discardReads);
      expect(oldReads.contains('opts/path'), !failProgress);
      wire.add([oldError.toString(), discardedError.toString(), oldReads, discardReads]);
    }
    // C74_CUSTOM_ERRORS_END
    _c74Wire('custom', wire);
  });

  test('C74 unmapped attach rejects malformed late rows before owner registration', () async {
    final localGateway = GopeedDownloadGateway(
      client: client, autoStartEngine: false,
      capabilities: const PlatformCapabilities.forEnvironment(
        isWeb: false, operatingSystem: 'linux',
      ),
    );
    const owner = 'aw_v2_dl_00000000000000000000000000000074_g1';
    final trace = <(String, String, String, String)>[];
    transport.requestTrace = trace;
    Map<String, dynamic> completed(String id, int size) {
      final row = _c74Row(id, owner);
      row['meta']['opts']['size'] = size;
      row['progress'] = {'downloaded': size};
      return row;
    }
    try {
      // C74_OWNER_BEGIN
      final malformed = _c74Row('bad', owner);
      malformed['meta']['opts']['path'] = 3;
      transport.nextRawListReply = _c74Envelope([completed('obsolete', 10), malformed]);
      await expectLater(localGateway.attach(owner), throwsA(isA<TypeError>()));
      transport.nextRawListReply = _c74Envelope([completed('current', 70), completed('duplicate', 90)]);
      final handle = (await localGateway.attach(owner))!;
      final state = handle.current;
      expect(state.status, DownloadTransportStatus.complete);
      expect(state.taskId, owner);
      expect(state.transferredBytes, 70);
      expect(state.totalBytes, 70);
      expect(await localGateway.attach(owner), same(handle));
      expect(trace, [
        ('GET', '/api/v1/tasks', '', ''),
        ('GET', '/api/v1/tasks', '', ''),
      ]);
      // C74_OWNER_END
      _c74Wire('owner', [_c74SnapshotWire(state), trace.length]);
    } finally {
      await localGateway.dispose();
    }
  });

  test('startMangaChapter creates single-connection page tasks with headers and attaches ownership', () async {
    final chapterDir = p.join(tempDir.path, 'manga', 'ch1');
    final chapterHandle = await gateway.startMangaChapter(
      MangaChapterTransportSpecV2(
        taskId: 'aw_v2_manga_00000000000000000000000000000001_g1',
        mangaId: 'm1',
        chapterId: 'ch1',
        destinationDirectory: chapterDir,
        pages: const <MangaPage>[
          MangaPage(
            index: 0,
            imageUrl: 'https://img.example/01.jpg',
            headers: <String, String>{'Referer': 'https://manga.example/'},
          ),
        ],
        retries: 1,
        maxConcurrentPages: 2,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(transport.createPayloads, hasLength(1));
    final pagePayload = transport.createPayloads.single;
    expect(pagePayload['opts']['extra']['connections'], 1);
    expect(
      pagePayload['req']['extra']['header']['Referer'],
      'https://manga.example/',
    );
    expect(
      pagePayload['req']['labels'][kGopeedAwTaskIdLabel],
      'aw_v2_manga_00000000000000000000000000000001_g1_p0001',
    );
    expect(
      pagePayload['req']['labels'][kGopeedAwGroupIdLabel],
      'aw_v2_manga_00000000000000000000000000000001_g1',
    );
    expect(pagePayload['req']['labels'][kGopeedAwGroupNameLabel], 'ch1');
    expect(pagePayload['req']['labels'][kGopeedAwGroupTotalLabel], '1');
    await (chapterHandle as MangaChapterTransportHandleV2).dispose();

    // Fresh gateway attaches existing manga child tasks.
    final gateway2 = GopeedDownloadGateway(
      client: client,
      storageDirProvider: () async => p.join(tempDir.path, 'store'),
      autoStartEngine: false,
      capabilities: const PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: 'linux',
      ),
    );
    addTearDown(gateway2.dispose);
    final recovered = await gateway2.attachMangaChapterOwnershipV2(
      'aw_v2_manga_00000000000000000000000000000001_g1',
      configuredConnections: 2,
    );
    expect(recovered, isNotNull);
    expect(recovered!.recoveryOnly, isTrue);
    expect(recovered.current.totalPages, 1);
  });

  test('episode displayName strips 12-hex collision suffix while keeping disk filename unique', () async {
    final dest = p.join(
      tempDir.path,
      'Shuiro no Kamen 012 1080p-658bb3abcdef.mp4',
    );
    await gateway.start(
      DownloadTaskSpecV2(
        taskId: 'aw_v2_dl_658bb3abcdef00000000000000000001_g1',
        url: 'https://cdn.example/ep12.mp4',
        destinationPath: dest,
        headers: const <String, String>{},
        allowPause: true,
        retries: 1,
        parallelChunks: 4,
      ),
    );
    final created = transport.createPayloads.single;
    expect(
      created['opts']['name'],
      'Shuiro no Kamen 012 1080p-658bb3abcdef.mp4',
    );
    expect(
      created['req']['labels'][kGopeedAwDisplayNameLabel],
      'Shuiro no Kamen 012 1080p.mp4',
    );
    expect(
      stripLogicalDownloadHashSuffix('Episode 2026-1080.mp4'),
      'Episode 2026-1080.mp4',
    );
    expect(
      stripLogicalDownloadHashSuffix('Shuiro no Kamen 012 1080p-658bb3abcdef'),
      'Shuiro no Kamen 012 1080p',
    );
  });

  test('iOS manga chapter respects maxConcurrentPages and sends group labels', () async {
    final iosGateway = GopeedDownloadGateway(
      client: client,
      storageDirProvider: () async => p.join(tempDir.path, 'store'),
      autoStartEngine: false,
      capabilities: const PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: 'ios',
      ),
    );
    addTearDown(iosGateway.dispose);
    final chapterDir = p.join(tempDir.path, 'manga', 'My Manga', 'Chapter 12');
    await Directory(chapterDir).create(recursive: true);

    final pages = List<MangaPage>.generate(
      5,
      (i) => MangaPage(
        index: i,
        imageUrl: 'https://img.example/0${i + 1}.jpg',
        headers: const <String, String>{},
      ),
    );
    final handle = await iosGateway.startMangaChapter(
      MangaChapterTransportSpecV2(
        taskId: 'aw_v2_manga_00000000000000000000000000000002_g1',
        mangaId: 'm2',
        chapterId: 'ch12',
        destinationDirectory: chapterDir,
        pages: pages,
        retries: 1,
        maxConcurrentPages: 2,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // Must NOT dump all 5 pages into Gopeed at once on iOS.
    expect(transport.createPayloads, hasLength(2));
    for (final payload in transport.createPayloads) {
      expect(
        payload['req']['labels'][kGopeedAwGroupIdLabel],
        'aw_v2_manga_00000000000000000000000000000002_g1',
      );
      expect(
        payload['req']['labels'][kGopeedAwGroupNameLabel],
        'My Manga • Chapter 12',
      );
      expect(payload['req']['labels'][kGopeedAwGroupTotalLabel], '5');
    }
    await (handle as MangaChapterTransportHandleV2).dispose();
  });

  test('Tizen and Web never throw on any gateway method', () async {
    for (final caps in const <PlatformCapabilities>[
      PlatformCapabilities.forEnvironment(isWeb: false, operatingSystem: 'tizen'),
      PlatformCapabilities.forEnvironment(isWeb: true, operatingSystem: ''),
    ]) {
      final noop = GopeedDownloadGateway(client: client, capabilities: caps);
      await noop.initialize();
      expect(await noop.rehydrate(), isEmpty);
      expect(await noop.attach('aw_x'), isNull);
      await noop.removeTracking('aw_x');
      final handle = await noop.start(
        DownloadTaskSpecV2(
          taskId: 'aw_v2_dl_00000000000000000000000000000009_g1',
          url: 'https://cdn.example/x.mp4',
          destinationPath: p.join(tempDir.path, 'x.mp4'),
          headers: const <String, String>{},
          allowPause: true,
          retries: 0,
          parallelChunks: 1,
        ),
      );
      expect(handle.current.status, DownloadTransportStatus.failed);
      expect(await handle.pause(), isFalse);
      expect(await handle.resume(), isFalse);
      expect(await handle.cancel(), isTrue);
      await noop.dispose();
    }
    expect(transport.started, isFalse);
  });
}
