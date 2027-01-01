import 'dart:async';

/// Label key stored in Gopeed's `req.labels` to map a Gopeed task back to its
/// AnimeWitcher V2 task identity (`aw_v2_...`) across process restarts.
const String kGopeedAwTaskIdLabel = 'aw_task_id';

/// Optional label storing a clean human-facing download title without the
/// internal `-<12hex>` filename collision suffix.
const String kGopeedAwDisplayNameLabel = 'aw_display_name';

/// Optional labels grouping manga chapter page tasks under one single
/// iOS 26+ `BGContinuedProcessingTask` Live Activity card.
const String kGopeedAwGroupIdLabel = 'aw_group_id';
const String kGopeedAwGroupNameLabel = 'aw_group_name';
const String kGopeedAwGroupTotalLabel = 'aw_group_total';

final RegExp _logicalHashSuffixPattern = RegExp(
  r'-[0-9a-fA-F]{12}(?=\.[^./\\]+$|$)',
);

/// Removes the internal 12-hex collision marker inserted by
/// `_filenameForLogicalDownloadV2` while leaving normal names untouched.
String stripLogicalDownloadHashSuffix(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return trimmed;
  final stripped = trimmed.replaceFirst(_logicalHashSuffixPattern, '');
  return stripped.isEmpty ? trimmed : stripped;
}

/// Response codes returned in Gopeed's `{code, msg, data}` JSON envelope.
abstract final class GopeedRespCode {
  static const int ok = 0;
  static const int error = 1000;
  static const int unauthorized = 1001;
  static const int invalidParam = 1002;
  static const int taskNotFound = 2001;
}

/// Exception raised when a Gopeed API envelope returns a non-zero [code].
final class GopeedApiException implements Exception {
  const GopeedApiException({required this.code, required this.message});

  final int code;
  final String message;

  bool get isTaskNotFound => code == GopeedRespCode.taskNotFound;

  @override
  String toString() => 'GopeedApiException(code: $code, message: $message)';
}

/// Wire statuses defined in Gopeed's `pkg/base/constants.go`.
enum GopeedTaskStatus {
  ready('ready'),
  running('running'),
  pause('pause'),
  wait('wait'),
  error('error'),
  done('done');

  const GopeedTaskStatus(this.wireName);

  final String wireName;

  bool get isTerminal => this == done || this == error;

  bool get isActive => this == ready || this == running || this == wait;

  static GopeedTaskStatus fromWireName(String value) {
    return values.firstWhere(
      (status) => status.wireName == value,
      orElse: () => throw FormatException('Unknown Gopeed task status: $value'),
    );
  }

  static GopeedTaskStatus? tryFromWireName(String? value) {
    if (value == null) return null;
    for (final status in values) {
      if (status.wireName == value) return status;
    }
    return null;
  }
}

/// Task event bitmasks and wire names matching Gopeed's `pkg/api/events.go`.
enum GopeedTaskEventType {
  done(1, 'task.done'),
  error(2, 'task.error'),
  start(4, 'task.start'),
  progress(8, 'task.progress'),
  pause(16, 'task.pause'),
  delete(32, 'task.delete');

  const GopeedTaskEventType(this.mask, this.wireName);

  final int mask;
  final String wireName;

  static const Set<GopeedTaskEventType> all = <GopeedTaskEventType>{
    done,
    error,
    start,
    progress,
    pause,
    delete,
  };

  static GopeedTaskEventType? tryFromWireName(String? value) {
    if (value == null) return null;
    for (final type in values) {
      if (type.wireName == value) return type;
    }
    return null;
  }

  static GopeedTaskEventType fromWireName(String value) {
    final parsed = tryFromWireName(value);
    if (parsed == null) {
      throw FormatException('Unknown Gopeed task event type: $value');
    }
    return parsed;
  }
}

extension GopeedTaskEventTypeSet on Set<GopeedTaskEventType> {
  int get mask => fold(0, (value, type) => value | type.mask);
}

/// Event emitted by `libgopeed`'s `SubscribeTaskEvents` callback.
final class GopeedTaskEvent {
  const GopeedTaskEvent({
    required this.type,
    required this.taskId,
    this.name = '',
    this.displayName,
    this.groupId,
    this.groupName,
    this.groupTotal,
    this.error,
  });

  final GopeedTaskEventType type;
  final String taskId;
  final String name;
  final String? displayName;
  final String? groupId;
  final String? groupName;
  final int? groupTotal;
  final String? error;

  static GopeedTaskEvent? tryFromJson(Map<String, dynamic> json) {
    final type = GopeedTaskEventType.tryFromWireName(json['type'] as String?);
    final taskId = json['taskId'] as String?;
    if (type == null || taskId == null || taskId.isEmpty) return null;
    final rawError = json['error'] as String?;
    final rawDisplayName = json['displayName'] as String?;
    final rawGroupId = json['groupId'] as String?;
    final rawGroupName = json['groupName'] as String?;
    final rawGroupTotal = json['groupTotal'];
    return GopeedTaskEvent(
      type: type,
      taskId: taskId,
      name: json['name'] as String? ?? '',
      displayName: (rawDisplayName == null || rawDisplayName.isEmpty)
          ? null
          : rawDisplayName,
      groupId: (rawGroupId == null || rawGroupId.isEmpty) ? null : rawGroupId,
      groupName: (rawGroupName == null || rawGroupName.isEmpty)
          ? null
          : rawGroupName,
      groupTotal: rawGroupTotal is num && rawGroupTotal.toInt() > 0
          ? rawGroupTotal.toInt()
          : null,
      error: (rawError == null || rawError.isEmpty) ? null : rawError,
    );
  }

  factory GopeedTaskEvent.fromJson(Map<String, dynamic> json) {
    final event = tryFromJson(json);
    if (event == null) {
      throw FormatException('Invalid Gopeed task event payload: $json');
    }
    return event;
  }
}

/// Startup configuration JSON accepted by `libgopeed`'s `Start(cfg)`.
final class GopeedStartConfig {
  const GopeedStartConfig({
    this.network = 'tcp',
    this.address = '127.0.0.1:0',
    this.apiEnable = false,
    this.mcpEnable = false,
    this.storage = 'bolt',
    this.storageDir = '',
    this.tempDir,
    this.refreshInterval = 350,
    this.apiToken = '',
  });

  final String network;
  final String address;
  final bool apiEnable;
  final bool mcpEnable;
  final String storage;
  final String storageDir;
  final String? tempDir;
  final int refreshInterval;
  final String apiToken;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'network': network,
    'address': address,
    'apiEnable': apiEnable,
    'mcpEnable': mcpEnable,
    'storage': storage,
    'storageDir': storageDir,
    if (tempDir != null) 'tempDir': tempDir,
    'refreshInterval': refreshInterval,
    'apiToken': apiToken,
  };

  factory GopeedStartConfig.fromJson(Map<String, dynamic> json) {
    return GopeedStartConfig(
      network: json['network'] as String? ?? 'tcp',
      address: json['address'] as String? ?? '127.0.0.1:0',
      apiEnable: json['apiEnable'] as bool? ?? false,
      mcpEnable: json['mcpEnable'] as bool? ?? false,
      storage: json['storage'] as String? ?? 'bolt',
      storageDir: json['storageDir'] as String? ?? '',
      tempDir: json['tempDir'] as String?,
      refreshInterval: _asInt(json['refreshInterval']) ?? 350,
      apiToken: json['apiToken'] as String? ?? '',
    );
  }
}

final class GopeedApiServerState {
  const GopeedApiServerState({
    required this.enabled,
    required this.mcpEnabled,
    required this.running,
    required this.network,
    required this.address,
    required this.runningPort,
    required this.pendingApply,
    required this.lastError,
  });

  final bool enabled;
  final bool mcpEnabled;
  final bool running;
  final String network;
  final String address;
  final int runningPort;
  final bool pendingApply;
  final String lastError;

  factory GopeedApiServerState.fromJson(Map<String, dynamic> json) {
    return GopeedApiServerState(
      enabled: json['enabled'] as bool? ?? false,
      mcpEnabled: json['mcpEnabled'] as bool? ?? false,
      running: json['running'] as bool? ?? false,
      network: json['network'] as String? ?? '',
      address: json['address'] as String? ?? '',
      runningPort: _asInt(json['runningPort']) ?? 0,
      pendingApply: json['pendingApply'] as bool? ?? false,
      lastError: json['lastError'] as String? ?? '',
    );
  }
}

final class GopeedApiServerOperationResult {
  const GopeedApiServerOperationResult({this.state, this.error = ''});

  final GopeedApiServerState? state;
  final String error;

  factory GopeedApiServerOperationResult.fromJson(Map<String, dynamic> json) {
    final rawState = json['state'];
    return GopeedApiServerOperationResult(
      state: rawState is Map<String, dynamic>
          ? GopeedApiServerState.fromJson(rawState)
          : rawState is Map
          ? GopeedApiServerState.fromJson(rawState.cast<String, dynamic>())
          : null,
      error: json['error'] as String? ?? '',
    );
  }
}

final class GopeedTaskError {
  const GopeedTaskError({required this.code, required this.detail});

  final String code;
  final String detail;

  factory GopeedTaskError.fromJson(Map<String, dynamic> json) {
    return GopeedTaskError(
      code: json['code'] as String? ?? '',
      detail: json['detail'] as String? ?? '',
    );
  }
}

final class GopeedTaskProgress {
  const GopeedTaskProgress({
    this.used = 0,
    this.speed = 0,
    this.downloaded = 0,
    this.uploadSpeed = 0,
    this.uploaded = 0,
  });

  final int used;
  final int speed;
  final int downloaded;
  final int uploadSpeed;
  final int uploaded;

  factory GopeedTaskProgress.fromJson(Map<String, dynamic> json) {
    return GopeedTaskProgress(
      used: _asInt(json['used']) ?? 0,
      speed: _asInt(json['speed']) ?? 0,
      downloaded: _asInt(json['downloaded']) ?? 0,
      uploadSpeed: _asInt(json['uploadSpeed']) ?? 0,
      uploaded: _asInt(json['uploaded']) ?? 0,
    );
  }
}

final class GopeedTask {
  const GopeedTask({
    required this.id,
    required this.protocol,
    required this.name,
    required this.status,
    this.error,
    this.progress = const GopeedTaskProgress(),
    this.url = '',
    this.headers = const <String, String>{},
    this.labels = const <String, String>{},
    this.savePath = '',
    this.fileName = '',
    this.totalSize = 0,
    this.connections = 1,
  });

  final String id;
  final String protocol;
  final String name;
  final GopeedTaskStatus status;
  final GopeedTaskError? error;
  final GopeedTaskProgress progress;
  final String url;
  final Map<String, String> headers;
  final Map<String, String> labels;
  final String savePath;
  final String fileName;
  final int totalSize;
  final int connections;

  String? get awTaskId {
    final value = labels[kGopeedAwTaskIdLabel]?.trim();
    return (value == null || value.isEmpty) ? null : value;
  }

  factory GopeedTask.fromJson(Map<String, dynamic> json) => _decode(json)!;

  /// Validate the complete row, but only materialize an exact matching
  /// AnimeWitcher task. After the first match, remaining rows must still be
  /// decoded in order so malformed inventory responses fail as before.
  static GopeedTask? fromJsonForAwId(
    Map<String, dynamic> json,
    String awTaskId, {
    required bool keepMatch,
  }) => _decode(json, onlyAwTaskId: awTaskId, keepMatch: keepMatch);

  static GopeedTask? _decode(
    Map<String, dynamic> json, {
    String? onlyAwTaskId,
    bool keepMatch = true,
  }) {
    final meta = _asMap(json['meta']);
    final req = _asMap(meta?['req']);
    final reqExtra = _asMap(req?['extra']);
    final opts = _asMap(meta?['opts']);
    final optsExtra = _asMap(opts?['extra']);
    final res = _asMap(meta?['res']);
    final rawError = _asMap(json['error']);
    final rawProgress = _asMap(json['progress']);

    final rawHeaders = _asMap(reqExtra?['header']);
    final headers = <String, String>{
      if (rawHeaders != null)
        for (final entry in rawHeaders.entries)
          if (entry.value != null) entry.key: entry.value.toString(),
    };

    final rawLabels = _asMap(req?['labels']);
    final labels = <String, String>{
      if (rawLabels != null)
        for (final entry in rawLabels.entries)
          if (entry.value != null) entry.key: entry.value.toString(),
    };

    final connections = _asInt(optsExtra?['connections']) ?? 1;

    // The matching fields come from our own typed string map, not another
    // read of the raw payload. Discarded rows still perform every original
    // field access/conversion, including fields after the immutable maps.
    final matchId = onlyAwTaskId == null || !keepMatch
        ? null
        : labels[kGopeedAwTaskIdLabel]?.trim();
    final materialize = onlyAwTaskId == null ||
        (matchId != null && matchId.isNotEmpty && matchId == onlyAwTaskId);
    final id = json['id'] as String? ?? '';
    final protocol = json['protocol'] as String? ?? '';
    final name = json['name'] as String? ?? opts?['name'] as String? ?? '';
    final status = GopeedTaskStatus.tryFromWireName(json['status'] as String?) ??
        GopeedTaskStatus.ready;
    final error = rawError == null ? null : GopeedTaskError.fromJson(rawError);
    final progress = rawProgress == null
        ? const GopeedTaskProgress()
        : GopeedTaskProgress.fromJson(rawProgress);
    final url = req?['url'] as String? ?? req?['rawUrl'] as String? ?? '';
    final frozenHeaders =
        materialize ? Map<String, String>.unmodifiable(headers) : null;
    final frozenLabels =
        materialize ? Map<String, String>.unmodifiable(labels) : null;
    final savePath = opts?['path'] as String? ?? '';
    final fileName = opts?['name'] as String? ?? '';
    final totalSize = _asInt(res?['size']) ?? _asInt(opts?['size']) ?? 0;
    final configuredConnections = connections > 0 ? connections : 1;
    if (!materialize) return null;
    return GopeedTask(
      id: id,
      protocol: protocol,
      name: name,
      status: status,
      error: error,
      progress: progress,
      url: url,
      headers: frozenHeaders!,
      labels: frozenLabels!,
      savePath: savePath,
      fileName: fileName,
      totalSize: totalSize,
      connections: configuredConnections,
    );
  }
}

final class GopeedFileRuntimeStatus {
  const GopeedFileRuntimeStatus({
    required this.index,
    required this.size,
    required this.downloaded,
  });

  final int index;
  final int size;
  final int downloaded;

  factory GopeedFileRuntimeStatus.fromJson(Map<String, dynamic> json) =>
      _decode(json, materialize: true)!;

  static GopeedFileRuntimeStatus? _decode(
    Map<String, dynamic> json, {
    required bool materialize,
  }) {
    // Aggregate-only consumers still validate the same fields in the same
    // order, including any numeric conversion failure.
    final index = _asInt(json['index']) ?? 0;
    final size = _asInt(json['size']) ?? 0;
    final downloaded = _asInt(json['downloaded']) ?? 0;
    if (!materialize) return null;
    return GopeedFileRuntimeStatus(
      index: index,
      size: size,
      downloaded: downloaded,
    );
  }
}

/// Lightweight status payload from `GET /api/v1/tasks/{id}/status`.
final class GopeedTaskRuntimeStatus {
  const GopeedTaskRuntimeStatus({
    required this.status,
    this.used = 0,
    this.speed = 0,
    this.downloaded = 0,
    this.total = 0,
    this.uploadSpeed = 0,
    this.uploaded = 0,
    this.extractStatus = '',
    this.extractProgress = 0,
    this.files = const <GopeedFileRuntimeStatus>[],
  });

  final GopeedTaskStatus status;
  final int used;
  final int speed;
  final int downloaded;
  final int total;
  final int uploadSpeed;
  final int uploaded;
  final String extractStatus;
  final int extractProgress;
  final List<GopeedFileRuntimeStatus> files;

  /// Decode the full status by default. Aggregate consumers may opt out of
  /// retaining the file rows, without skipping their wire validation.
  factory GopeedTaskRuntimeStatus.fromJson(
    Map<String, dynamic> json, {
    bool includeFiles = true,
  }) {
    final rawFiles = json['files'];
    final files = includeFiles
        ? <GopeedFileRuntimeStatus>[
            if (rawFiles is List)
              for (final item in rawFiles)
                if (item is Map)
                  GopeedFileRuntimeStatus.fromJson(
                    item.cast<String, dynamic>(),
                  ),
          ]
        : const <GopeedFileRuntimeStatus>[];
    if (!includeFiles && rawFiles is List) {
      for (final item in rawFiles) {
        if (item is Map) {
          GopeedFileRuntimeStatus._decode(
            item.cast<String, dynamic>(),
            materialize: false,
          );
        }
      }
    }
    return GopeedTaskRuntimeStatus(
      status:
          GopeedTaskStatus.tryFromWireName(json['status'] as String?) ??
          GopeedTaskStatus.ready,
      used: _asInt(json['used']) ?? 0,
      speed: _asInt(json['speed']) ?? 0,
      downloaded: _asInt(json['downloaded']) ?? 0,
      total: _asInt(json['total']) ?? 0,
      uploadSpeed: _asInt(json['uploadSpeed']) ?? 0,
      uploaded: _asInt(json['uploaded']) ?? 0,
      extractStatus: json['extractStatus'] as String? ?? '',
      extractProgress: _asInt(json['extractProgress']) ?? 0,
      files: includeFiles
          ? List<GopeedFileRuntimeStatus>.unmodifiable(files)
          : files,
    );
  }
}

final class GopeedCreateTaskBatchItem {
  const GopeedCreateTaskBatchItem({
    required this.url,
    this.path,
    this.name,
    this.headers,
    this.labels,
    this.connections = 1,
    this.skipAutoCategorize = true,
    this.size,
  });

  final String url;
  final String? path;
  final String? name;
  final Map<String, String>? headers;
  final Map<String, String>? labels;
  final int connections;
  final bool skipAutoCategorize;
  final int? size;

  Map<String, dynamic> toJson() {
    final reqExtra = <String, dynamic>{
      if (headers != null && headers!.isNotEmpty) 'header': headers,
    };
    final req = <String, dynamic>{
      'url': url,
      if (reqExtra.isNotEmpty) 'extra': reqExtra,
      if (labels != null && labels!.isNotEmpty) 'labels': labels,
    };
    final opts = <String, dynamic>{
      if (path != null && path!.isNotEmpty) 'path': path,
      if (name != null && name!.isNotEmpty) 'name': name,
      if (skipAutoCategorize) 'skipAutoCategorize': true,
      if (size != null && size! > 0) 'size': size,
      'extra': <String, dynamic>{'connections': connections < 1 ? 1 : connections},
    };
    return <String, dynamic>{'req': req, 'opts': opts};
  }
}

final class GopeedCreateTaskBatchResult {
  const GopeedCreateTaskBatchResult({
    required this.taskIds,
    this.parentId = '',
  });

  final List<String> taskIds;
  final String parentId;

  factory GopeedCreateTaskBatchResult.fromJson(Map<String, dynamic> json) {
    final rawIds = json['taskIds'];
    final taskIds = <String>[
      if (rawIds is List)
        for (final id in rawIds)
          if (id is String && id.isNotEmpty) id,
    ];
    return GopeedCreateTaskBatchResult(
      taskIds: List<String>.unmodifiable(taskIds),
      parentId: json['parentId'] as String? ?? '',
    );
  }
}

/// Transport abstraction implemented by desktop FFI (`LibgopeedWorker`),
/// mobile platform channels (`LibgopeedChannel`), and unit test mocks.
abstract interface class GopeedTransport {
  Future<int> start(GopeedStartConfig config);

  Future<void> stop();

  Future<String> invoke(
    String method,
    String path, {
    String query = '',
    String body = '',
  });

  Stream<GopeedTaskEvent> get taskEvents;

  Future<void> subscribeTaskEvents(Set<GopeedTaskEventType> events);

  Future<GopeedApiServerOperationResult> getApiServerState();

  Future<GopeedApiServerOperationResult> startApiServer();

  Future<GopeedApiServerOperationResult> stopApiServer();

  Future<GopeedApiServerOperationResult> restartApiServer();
}

const Set<int> kGopeedSourceExpiredHttpCodes = <int>{401, 403, 404, 410};

final _httpErrorCodePattern = RegExp(r'^http_(\d{3})$', caseSensitive: false);
final _detailStatusCodePattern = RegExp(
  r'(?:\bcode\s*[:=]\s*|\bhttp[_\s]+|\bstatus(?:\s+code)?\s*[:=]?\s*)(401|403|404|410)\b',
  caseSensitive: false,
);

/// Extracts an expired-source HTTP status (401, 403, 404, 410) from Gopeed's
/// `TaskError.code` (e.g. `http_403`) or detail text (e.g.
/// `http request fail, code:403`).
int? extractGopeedSourceExpiredStatus({String? code, String? detail}) {
  final normalizedCode = code?.trim();
  if (normalizedCode != null && normalizedCode.isNotEmpty) {
    final match = _httpErrorCodePattern.firstMatch(normalizedCode);
    if (match != null) {
      final parsed = int.tryParse(match.group(1)!);
      if (parsed != null && kGopeedSourceExpiredHttpCodes.contains(parsed)) {
        return parsed;
      }
    }
  }
  final normalizedDetail = detail?.trim();
  if (normalizedDetail != null && normalizedDetail.isNotEmpty) {
    final match = _detailStatusCodePattern.firstMatch(normalizedDetail);
    if (match != null) {
      return int.tryParse(match.group(1)!);
    }
  }
  return null;
}

/// Returns true when a Gopeed failure represents an expired or unavailable
/// remote source URL (HTTP 401, 403, 404, or 410).
bool isGopeedSourceExpiredFailure({String? code, String? detail}) {
  return extractGopeedSourceExpiredStatus(code: code, detail: detail) != null;
}

Map<String, dynamic>? _asMap(Object? raw) {
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) return raw.cast<String, dynamic>();
  return null;
}

int? _asInt(Object? raw) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  return null;
}
