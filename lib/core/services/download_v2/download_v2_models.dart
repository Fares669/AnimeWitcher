import 'download_v2_identity.dart';

const int kLogicalDownloadSchemaVersionV2 = 2;

enum DownloadMediaKind { videoEpisode, mangaChapter }

enum DownloadUserIntent { active, paused, canceled, failed }

enum DownloadFailureCategory {
  sourceExpired,
  transport,
  filesystem,
  integrity,
  unknown,
  /// Resume was refused while progress may still be recoverable. Retry must
  /// preserve this exact generation and independently verify its checkpoint.
  retainedCheckpoint,
}

enum DownloadTransportStatus {
  queued,
  running,
  paused,
  held,
  complete,
  failed,
  canceled,
  missing,
}

/// Last persisted package percentage expressed as a display-only byte hint.
/// This is not a verified local prefix, resume receipt, or completion witness.
typedef DownloadReportedPausedMetricsV2 = ({
  int transferredBytes,
  int totalBytes,
  double progress,
});

/// Package-neutral view of one parent transfer.
///
/// No package-managed chunk identity is exposed here. Throughput and ETA are
/// ephemeral presentation metrics copied from the package's parent progress
/// update; they are never persisted as transport state.
final class DownloadTransportSnapshot {
  const DownloadTransportSnapshot({
    required this.taskId,
    required this.status,
    required double progress,
    this.transferredBytes,
    this.totalBytes,
    this.reportedPausedMetrics,
    this.completedPages,
    this.totalPages,
    this.networkSpeedMBps = -1,
    this.timeRemaining = Duration.zero,
    this.configuredConnections,
    this.activeConnections,
    this.failureCategory,
    this.failureMessage,
  }) : _progress = progress,
       assert(progress >= 0 && progress <= 1),
       assert(configuredConnections == null || configuredConnections > 0),
       assert(activeConnections == null || activeConnections >= 0);

  final String taskId;
  final DownloadTransportStatus status;
  final double _progress;

  /// Manga progress counts durable, validated pages, never partial image bytes.
  double get progress {
    if (completedPages == null) return _progress;
    if (totalPages == 0 && status == DownloadTransportStatus.complete) return 1;
    if (totalPages == null || totalPages! <= 0) return 0;
    return (completedPages! / totalPages!)
        .clamp(0.0, status == DownloadTransportStatus.complete ? 1.0 : .999)
        .toDouble();
  }

  final int? completedPages;
  final int? totalPages;
  final int? transferredBytes;
  final int? totalBytes;

  /// Optional last-reported paused display, never consumed as transport
  /// byte authority. Cleared on a new update or rejected physical proof.
  final DownloadReportedPausedMetricsV2? reportedPausedMetrics;
  final double networkSpeedMBps;
  final Duration timeRemaining;

  /// Requested connection ceiling for this parent transfer when known.
  final int? configuredConnections;

  /// Currently owned native/range writers for this parent when observable.
  final int? activeConnections;
  final DownloadFailureCategory? failureCategory;
  final String? failureMessage;

  bool get isFinal => switch (status) {
    DownloadTransportStatus.complete ||
    DownloadTransportStatus.failed ||
    DownloadTransportStatus.canceled => true,
    _ => false,
  };
}

/// Durable application-owned metadata for a logical download.
///
/// Transport resume data, ranges, child chunks, package retry counters, and
/// writer ownership are intentionally absent. The download engine owns
/// those details. The three policy fields below are application preferences,
/// not transport resume state; persisting them prevents process recreation from
/// silently changing a 5-part request back to a single transfer.
final class LogicalDownloadRecordV2 {
  const LogicalDownloadRecordV2({
    required this.schemaVersion,
    required this.logicalId,
    this.mediaKind = DownloadMediaKind.videoEpisode,
    required this.mediaId,
    required this.unitKey,
    required this.variantKey,
    required this.generation,
    required this.taskId,
    required this.intent,
    required this.destinationPath,
    required this.sourceDescriptor,
    required this.updatedAtMillis,
    this.expectedBytes,
    this.completedAtMillis,
    this.failureCategory,
    this.failureMessage,
    this.allowPause = true,
    this.retries = 2,
    this.parallelChunks = 1,
    this.awaitingAdmission = false,
    this.enqueuedAtMillis = 0,
  }) : assert(mediaId != ''),
       assert(unitKey != ''),
       assert(retries >= 0),
       assert(parallelChunks > 0);

  final int schemaVersion;
  final DownloadLogicalId logicalId;
  final DownloadMediaKind mediaKind;
  final String mediaId;
  final String unitKey;
  final String variantKey;
  final int generation;
  final String taskId;
  final DownloadUserIntent intent;
  final String destinationPath;
  final Map<String, Object?> sourceDescriptor;
  final int? expectedBytes;
  final int? completedAtMillis;
  final DownloadFailureCategory? failureCategory;
  final String? failureMessage;
  final bool allowPause;
  final int retries;
  final int parallelChunks;

  /// App-owned logical admission state. Package child/chunk state is never
  /// persisted here.
  final bool awaitingAdmission;
  final int updatedAtMillis;

  /// When this download generation entered the queue. Assigned once by the
  /// manager when the record is created and preserved by every later write,
  /// so admission order stays FIFO no matter how often the record is
  /// rewritten (pause, resume, restart reconciliation). Zero for records
  /// created before this field existed; [queueOrderMillis] falls back to
  /// [updatedAtMillis] for those.
  final int enqueuedAtMillis;

  /// Whether recovery must retain this generation rather than starting fresh.
  bool get retainsCheckpointOnRetry =>
      mediaKind == DownloadMediaKind.videoEpisode &&
      failureCategory == DownloadFailureCategory.retainedCheckpoint;

  /// Stable admission (queue) order key.
  int get queueOrderMillis =>
      enqueuedAtMillis > 0 ? enqueuedAtMillis : updatedAtMillis;

  LogicalDownloadRecordV2 copyWith({
    int? schemaVersion,
    DownloadLogicalId? logicalId,
    DownloadMediaKind? mediaKind,
    String? mediaId,
    String? unitKey,
    String? variantKey,
    int? generation,
    String? taskId,
    DownloadUserIntent? intent,
    String? destinationPath,
    Map<String, Object?>? sourceDescriptor,
    int? expectedBytes,
    int? completedAtMillis,
    bool clearCompletedAtMillis = false,
    DownloadFailureCategory? failureCategory,
    String? failureMessage,
    bool clearFailure = false,
    bool? allowPause,
    int? retries,
    int? parallelChunks,
    bool? awaitingAdmission,
    int? updatedAtMillis,
  }) {
    return LogicalDownloadRecordV2(
      schemaVersion: schemaVersion ?? this.schemaVersion,
      logicalId: logicalId ?? this.logicalId,
      mediaKind: mediaKind ?? this.mediaKind,
      mediaId: mediaId ?? this.mediaId,
      unitKey: unitKey ?? this.unitKey,
      variantKey: variantKey ?? this.variantKey,
      generation: generation ?? this.generation,
      taskId: taskId ?? this.taskId,
      intent: intent ?? this.intent,
      destinationPath: destinationPath ?? this.destinationPath,
      sourceDescriptor: sourceDescriptor ?? this.sourceDescriptor,
      expectedBytes: expectedBytes ?? this.expectedBytes,
      completedAtMillis: clearCompletedAtMillis
          ? null
          : completedAtMillis ?? this.completedAtMillis,
      failureCategory: clearFailure
          ? null
          : failureCategory ?? this.failureCategory,
      failureMessage: clearFailure
          ? null
          : failureMessage ?? this.failureMessage,
      allowPause: allowPause ?? this.allowPause,
      retries: retries ?? this.retries,
      parallelChunks: parallelChunks ?? this.parallelChunks,
      awaitingAdmission: awaitingAdmission ?? this.awaitingAdmission,
      updatedAtMillis: updatedAtMillis ?? this.updatedAtMillis,
      enqueuedAtMillis: enqueuedAtMillis,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': schemaVersion,
    'logicalId': logicalId.value,
    'mediaKind': mediaKind.name,
    'mediaId': mediaId,
    'unitKey': unitKey,
    'variantKey': variantKey,
    'generation': generation,
    'taskId': taskId,
    'intent': intent.name,
    'destinationPath': destinationPath,
    'sourceDescriptor': Map<String, Object?>.from(sourceDescriptor),
    if (expectedBytes != null) 'expectedBytes': expectedBytes,
    if (completedAtMillis != null) 'completedAtMillis': completedAtMillis,
    if (failureCategory != null) 'failureCategory': failureCategory!.name,
    if (failureMessage != null) 'failureMessage': failureMessage,
    'allowPause': allowPause,
    'retries': retries,
    'parallelChunks': parallelChunks,
    'awaitingAdmission': awaitingAdmission,
    'updatedAtMillis': updatedAtMillis,
    if (enqueuedAtMillis > 0) 'enqueuedAtMillis': enqueuedAtMillis,
  };

  static LogicalDownloadRecordV2? fromJson(Object? raw) => _decode(raw);

  static LogicalDownloadRecordV2? fromJsonForCapacitySnapshot(Object? raw) =>
      _decode(raw, omitCompleted: true);

  static LogicalDownloadRecordV2? fromJsonForAdmissionSnapshot(Object? raw) =>
      _decode(raw, admissionOnly: true);

  static LogicalDownloadRecordV2? fromJsonForBatchTitleVideos(
    Object? raw,
    String title,
  ) => _decode(raw, videoTitle: title);

  static LogicalDownloadRecordV2? _decode(
    Object? raw, {
    bool omitCompleted = false,
    bool admissionOnly = false,
    String? videoTitle,
  }) {
    if (raw is! Map) return null;
    final map = Map<String, Object?>.from(raw);

    final storedSchemaVersion = _asInt(map['schemaVersion']);
    final logicalId = _asString(map['logicalId']);
    final mediaKind =
        _enumByName(DownloadMediaKind.values, map['mediaKind']) ??
        DownloadMediaKind.videoEpisode;
    final mediaId = _asString(map['mediaId']) ?? _asString(map['animeId']);
    final unitKey = _asString(map['unitKey']) ?? _asString(map['episodeKey']);
    final variantKey = _asString(map['variantKey']);
    final generation = _asInt(map['generation']);
    final taskId = _asString(map['taskId']);
    final intent = _enumByName(DownloadUserIntent.values, map['intent']);
    final destinationPath = _asString(map['destinationPath']);
    final updatedAtMillis = _asInt(map['updatedAtMillis']);
    final rawSource = map['sourceDescriptor'];
    final retries = _asInt(map['retries']) ?? 2;
    final parallelChunks = _asInt(map['parallelChunks']) ?? 1;

    if (storedSchemaVersion == null ||
        storedSchemaVersion < 1 ||
        storedSchemaVersion > kLogicalDownloadSchemaVersionV2 ||
        logicalId == null ||
        mediaId == null ||
        unitKey == null ||
        variantKey == null ||
        generation == null ||
        generation <= 0 ||
        taskId == null ||
        intent == null ||
        destinationPath == null ||
        updatedAtMillis == null ||
        retries < 0 ||
        parallelChunks <= 0 ||
        rawSource is! Map) {
      return null;
    }

    // Keep the original full source-map conversion before excluding a row.
    // Malformed keys must still fail a snapshot even on a discarded record.
    final sourceDescriptor = Map<String, Object?>.from(rawSource);
    final completedAtMillis = _asInt(map['completedAtMillis']);
    final awaitingAdmission = map['awaitingAdmission'] is bool
        ? map['awaitingAdmission']! as bool
        : false;
    if ((omitCompleted && completedAtMillis != null) ||
        (admissionOnly &&
            (intent != DownloadUserIntent.active || !awaitingAdmission)) ||
        (videoTitle != null &&
            (mediaKind != DownloadMediaKind.videoEpisode ||
                mediaId != videoTitle))) {
      // Required fields have all been validated, including constructor
      // invariants. No record or logical ID needs allocating just to discard.
      return null;
    }

    return LogicalDownloadRecordV2(
      schemaVersion: kLogicalDownloadSchemaVersionV2,
      logicalId: DownloadLogicalId(logicalId),
      mediaKind: mediaKind,
      mediaId: mediaId,
      unitKey: unitKey,
      variantKey: variantKey,
      generation: generation,
      taskId: taskId,
      intent: intent,
      destinationPath: destinationPath,
      sourceDescriptor: sourceDescriptor,
      expectedBytes: _asInt(map['expectedBytes']),
      completedAtMillis: completedAtMillis,
      failureCategory: _enumByName(
        DownloadFailureCategory.values,
        map['failureCategory'],
      ),
      failureMessage: _asString(map['failureMessage']),
      allowPause: map['allowPause'] is bool ? map['allowPause']! as bool : true,
      retries: retries,
      parallelChunks: parallelChunks,
      awaitingAdmission: awaitingAdmission,
      updatedAtMillis: updatedAtMillis,
      enqueuedAtMillis: _asInt(map['enqueuedAtMillis']) ?? 0,
    );
  }
}

String? _asString(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

int? _asInt(Object? value) => value is int ? value : null;

T? _enumByName<T extends Enum>(Iterable<T> values, Object? raw) {
  if (raw is! String) return null;
  for (final value in values) {
    if (value.name == raw) return value;
  }
  return null;
}
