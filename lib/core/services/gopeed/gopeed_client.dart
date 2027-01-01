import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../../platform/platform_capabilities.dart';
import 'gopeed_models.dart';
import 'libgopeed_channel.dart';
import 'libgopeed_worker.dart';

/// Typed Dart client over a [GopeedTransport] (`LibgopeedWorker` on desktop,
/// `LibgopeedChannel` on Android/iOS, or mocks in tests).
final class GopeedClient {
  GopeedClient({
    required this._transport,
    this.subscribeOnStart = true,
    this.eventTypes = GopeedTaskEventType.all,
  }) {
    _eventSub = _transport.taskEvents.listen(
      (event) {
        if (!_events.isClosed) {
          _events.add(event);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!_events.isClosed) {
          _events.addError(error, stackTrace);
        }
      },
    );
  }

  /// Creates a platform-appropriate client for the current runtime.
  ///
  /// Throws [UnsupportedError] on Web/Tizen where `libgopeed` is unavailable.
  factory GopeedClient.forCurrentPlatform({
    PlatformCapabilities? capabilities,
    String? libraryPath,
  }) {
    final caps = capabilities ?? PlatformCapabilities.current;
    if (!caps.supportsBackgroundDownloads) {
      throw UnsupportedError(
        'Gopeed is unavailable on ${caps.isWeb ? 'web' : caps.operatingSystem}',
      );
    }
    if (caps.isDesktopOS) {
      return GopeedClient(transport: LibgopeedWorker(libraryPath: libraryPath));
    }
    final os = caps.operatingSystem.toLowerCase();
    if (os == 'android' || os == 'ios') {
      return GopeedClient(transport: LibgopeedChannel());
    }
    throw UnsupportedError('Gopeed is unavailable on $os');
  }

  final GopeedTransport _transport;
  final bool subscribeOnStart;
  final Set<GopeedTaskEventType> eventTypes;

  final StreamController<GopeedTaskEvent> _events =
      StreamController<GopeedTaskEvent>.broadcast();
  StreamSubscription<GopeedTaskEvent>? _eventSub;
  bool _started = false;
  bool _disposed = false;

  bool get isStarted => _started;

  Stream<GopeedTaskEvent> get events => _events.stream;

  /// Starts `libgopeed` with the given [config].
  Future<int> start(GopeedStartConfig config) async {
    if (_disposed) {
      throw StateError('GopeedClient has been disposed');
    }
    if (config.storage == 'bolt' && config.storageDir.isNotEmpty) {
      await Directory(config.storageDir).create(recursive: true);
    }
    final port = await _transport.start(config);
    _started = true;
    if (subscribeOnStart && eventTypes.isNotEmpty) {
      await _transport.subscribeTaskEvents(eventTypes);
    }
    return port;
  }

  /// Starts `libgopeed` with AnimeWitcher's embedded defaults (`apiEnable: false`,
  /// `mcpEnable: false`, `storage: 'bolt'`, `refreshInterval: 350`).
  Future<int> startWithDefaults({
    required String storageDir,
    String? tempDir,
    String storage = 'bolt',
    int refreshInterval = 350,
  }) {
    return start(
      GopeedStartConfig(
        apiEnable: false,
        mcpEnable: false,
        storage: storage,
        storageDir: storageDir,
        tempDir: tempDir,
        refreshInterval: refreshInterval,
      ),
    );
  }

  /// Stops `libgopeed` cleanly. Idempotent when already stopped.
  Future<void> stop() async {
    if (!_started) return;
    _started = false;
    await _transport.stop();
  }

  Future<void> subscribeTaskEvents(Set<GopeedTaskEventType> events) {
    return _transport.subscribeTaskEvents(events);
  }

  Future<GopeedApiServerOperationResult> getApiServerState() =>
      _transport.getApiServerState();

  /// Creates a direct HTTP download task (`POST /api/v1/tasks`).
  Future<String> createTask({
    required String url,
    required String path,
    String? name,
    Map<String, String>? headers,
    Map<String, String>? labels,
    int connections = 1,
    bool skipAutoCategorize = true,
    int? size,
    bool skipVerifyCert = false,
  }) async {
    final reqExtra = <String, dynamic>{
      if (headers != null && headers.isNotEmpty) 'header': headers,
    };
    final req = <String, dynamic>{
      'url': url,
      if (reqExtra.isNotEmpty) 'extra': reqExtra,
      if (labels != null && labels.isNotEmpty) 'labels': labels,
      if (skipVerifyCert) 'skipVerifyCert': true,
    };
    final opts = <String, dynamic>{
      'path': path,
      if (name != null && name.isNotEmpty) 'name': name,
      'skipAutoCategorize': skipAutoCategorize,
      if (size != null && size > 0) 'size': size,
      'extra': <String, dynamic>{'connections': math.max(1, connections)},
    };
    final data = await _invokeData(
      'POST',
      '/api/v1/tasks',
      body: jsonEncode(<String, dynamic>{'req': req, 'opts': opts}),
    );
    if (data is! String || data.isEmpty) {
      throw FormatException('Unexpected createTask response data: $data');
    }
    return data;
  }

  /// Creates multiple tasks in a single batch call (`POST /api/v1/tasks/batch`).
  Future<GopeedCreateTaskBatchResult> createTaskBatch({
    required List<GopeedCreateTaskBatchItem> items,
    String? path,
    bool skipAutoCategorize = true,
    bool group = false,
    String? groupName,
  }) async {
    final payload = <String, dynamic>{
      'reqs': items.map((item) => item.toJson()).toList(growable: false),
      'opts': <String, dynamic>{
        if (path != null && path.isNotEmpty) 'path': path,
        'skipAutoCategorize': skipAutoCategorize,
      },
      'group': group,
      if (groupName != null && groupName.isNotEmpty) 'groupName': groupName,
    };
    final data = await _invokeData(
      'POST',
      '/api/v1/tasks/batch',
      body: jsonEncode(payload),
    );
    if (data is! Map) {
      throw FormatException('Unexpected createTaskBatch response data: $data');
    }
    return GopeedCreateTaskBatchResult.fromJson(data.cast<String, dynamic>());
  }

  /// Patches an existing task's request URL/headers/labels or size estimate
  /// (`PATCH /api/v1/tasks/{id}`), preserving downloaded byte ranges.
  Future<void> patchTask(
    String id, {
    String? url,
    Map<String, String>? headers,
    Map<String, String>? labels,
    int? size,
  }) async {
    final reqExtra = <String, dynamic>{
      if (headers != null && headers.isNotEmpty) 'header': headers,
    };
    final req = <String, dynamic>{
      if (url != null && url.isNotEmpty) 'url': url,
      if (reqExtra.isNotEmpty) 'extra': reqExtra,
      if (labels != null && labels.isNotEmpty) 'labels': labels,
    };
    final opts = <String, dynamic>{if (size != null && size > 0) 'size': size};
    final body = <String, dynamic>{
      if (req.isNotEmpty) 'req': req,
      if (opts.isNotEmpty) 'opts': opts,
    };
    await _invokeData(
      'PATCH',
      '/api/v1/tasks/${_encodeId(id)}',
      body: jsonEncode(body),
    );
  }

  Future<void> pauseTask(String id) async {
    await _invokeData('PUT', '/api/v1/tasks/${_encodeId(id)}/pause');
  }

  Future<void> continueTask(String id) async {
    await _invokeData('PUT', '/api/v1/tasks/${_encodeId(id)}/continue');
  }

  /// Deletes a task (`DELETE /api/v1/tasks/{id}?force=...`).
  ///
  /// When [ignoreNotFound] is `true`, [GopeedRespCode.taskNotFound] succeeds
  /// as an idempotent no-op.
  Future<void> deleteTask(
    String id, {
    bool force = true,
    bool ignoreNotFound = true,
  }) async {
    try {
      await _invokeData(
        'DELETE',
        '/api/v1/tasks/${_encodeId(id)}',
        query: 'force=${force ? 'true' : 'false'}',
      );
    } on GopeedApiException catch (error) {
      if (ignoreNotFound && error.isTaskNotFound) return;
      rethrow;
    }
  }

  Future<void> pauseAll() async {
    await _invokeData('PUT', '/api/v1/tasks/pause');
  }

  Future<void> continueAll() async {
    await _invokeData('PUT', '/api/v1/tasks/continue');
  }

  Future<GopeedTask?> getTask(String id) async {
    try {
      final data = await _invokeData('GET', '/api/v1/tasks/${_encodeId(id)}');
      if (data == null) return null;
      if (data is! Map) {
        throw FormatException('Unexpected getTask response data: $data');
      }
      return GopeedTask.fromJson(data.cast<String, dynamic>());
    } on GopeedApiException catch (error) {
      if (error.isTaskNotFound) return null;
      rethrow;
    }
  }

  /// By default, returns every file as well as the aggregate status. Pass
  /// [includeFiles] false when only the aggregate is consumed; the same
  /// native response and all its file fields are still validated.
  Future<GopeedTaskRuntimeStatus?> getTaskStatus(
    String id, {
    bool includeFiles = true,
  }) async {
    try {
      final data = await _invokeData(
        'GET',
        '/api/v1/tasks/${_encodeId(id)}/status',
      );
      if (data == null) return null;
      if (data is! Map) {
        throw FormatException('Unexpected getTaskStatus response data: $data');
      }
      return GopeedTaskRuntimeStatus.fromJson(
        data.cast<String, dynamic>(),
        includeFiles: includeFiles,
      );
    } on GopeedApiException catch (error) {
      if (error.isTaskNotFound) return null;
      rethrow;
    }
  }

  Future<List<GopeedTask>> listTasks({
    List<String>? ids,
    List<GopeedTaskStatus>? statuses,
    List<GopeedTaskStatus>? notStatuses,
  }) async {
    final params = <String, dynamic>{
      if (ids != null && ids.isNotEmpty) 'id': ids,
      if (statuses != null && statuses.isNotEmpty)
        'status': statuses.map((s) => s.wireName).toList(growable: false),
      if (notStatuses != null && notStatuses.isNotEmpty)
        'notStatus': notStatuses.map((s) => s.wireName).toList(growable: false),
    };
    final query = params.isEmpty ? '' : Uri(queryParameters: params).query;
    final data = await _invokeData('GET', '/api/v1/tasks', query: query);
    if (data == null) return const <GopeedTask>[];
    if (data is! List) {
      throw FormatException('Unexpected listTasks response data: $data');
    }
    return <GopeedTask>[
      for (final item in data)
        if (item is Map) GopeedTask.fromJson(item.cast<String, dynamic>()),
    ];
  }

  /// Finds the first exact AnimeWitcher owner in the native inventory.
  /// No native query or cached owner is assumed: every row is still decoded
  /// and validated, just without producing unused GopeedTask instances.
  Future<GopeedTask?> findTaskByAwId(String taskId) async {
    final data = await _invokeData('GET', '/api/v1/tasks');
    if (data == null) return null;
    if (data is! List) {
      throw FormatException('Unexpected listTasks response data: $data');
    }
    GopeedTask? selected;
    for (final item in data) {
      if (item is! Map) continue;
      final match = GopeedTask.fromJsonForAwId(
        item.cast<String, dynamic>(),
        taskId,
        keepMatch: selected == null,
      );
      selected ??= match;
    }
    return selected;
  }

  Future<Map<String, dynamic>> getConfig() async {
    final data = await _invokeData('GET', '/api/v1/config');
    if (data == null) return const <String, dynamic>{};
    if (data is! Map) {
      throw FormatException('Unexpected getConfig response data: $data');
    }
    return data.cast<String, dynamic>();
  }

  Future<void> putConfig(Map<String, dynamic> config) async {
    await _invokeData('PUT', '/api/v1/config', body: jsonEncode(config));
  }

  Future<Object?> _invokeData(
    String method,
    String path, {
    String query = '',
    String body = '',
  }) async {
    final raw = await _transport.invoke(method, path, query: query, body: body);
    if (raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw FormatException('Unexpected Gopeed response envelope: $raw');
    }
    final code = (decoded['code'] as num?)?.toInt() ?? GopeedRespCode.error;
    final msg = decoded['msg'] as String? ?? '';
    if (code != GopeedRespCode.ok) {
      throw GopeedApiException(code: code, message: msg);
    }
    return decoded['data'];
  }

  static String _encodeId(String id) => Uri.encodeComponent(id);

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    try {
      await stop();
    } finally {
      await _eventSub?.cancel();
      _eventSub = null;
      final transport = _transport;
      if (transport is LibgopeedChannel) {
        await transport.dispose();
      }
      if (!_events.isClosed) {
        await _events.close();
      }
    }
  }
}
