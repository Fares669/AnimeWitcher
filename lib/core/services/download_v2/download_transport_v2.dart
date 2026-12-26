import 'download_v2_models.dart';

/// Engine-neutral description of one V2 parent transfer.
///
/// [parallelChunks] is the requested connection ceiling. Transport-private
/// connection state never enters the V2 logical store.
final class DownloadTaskSpecV2 {
  const DownloadTaskSpecV2({
    required this.taskId,
    required this.url,
    required this.destinationPath,
    required this.headers,
    required this.allowPause,
    required this.retries,
    required this.parallelChunks,
    this.expectedBytes,
  }) : assert(taskId != ''),
       assert(url != ''),
       assert(destinationPath != ''),
       assert(retries >= 0),
       assert(parallelChunks > 0);

  final String taskId;
  final String url;
  final String destinationPath;
  final Map<String, String> headers;
  final bool allowPause;
  final int retries;
  final int parallelChunks;
  final int? expectedBytes;
}

abstract interface class BackgroundDownloaderGateway {
  Future<void> initialize();

  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec);

  Future<DownloadTransportHandle?> attach(String taskId);

  Future<List<DownloadTransportHandle>> rehydrate();

  Future<void> removeTracking(String taskId);
}

abstract interface class DownloadTransportHandle {
  String get taskId;

  DownloadTransportSnapshot get current;

  Stream<DownloadTransportSnapshot> get snapshots;

  Future<bool> pause();

  Future<bool> resume();

  Future<bool> cancel();
}

typedef DownloadTransportLiveMetricsV2 = ({
  DownloadTransportStatus status,
  Duration timeRemaining,
});

extension DownloadTransportLiveMetrics on DownloadTransportHandle {
  /// Only read status/ETA when aggregating attached page workers.
  DownloadTransportLiveMetricsV2 get liveMetrics {
    final snapshot = current;
    return (status: snapshot.status, timeRemaining: snapshot.timeRemaining);
  }
}

/// The coordinator accepted a pause, but its recovery checkpoint could not be
/// validated/persisted. Keep the user's paused intent even though no safely
/// settled paused snapshot was published; resume must retry the checkpoint.
final class DownloadPauseCheckpointException implements Exception {
  const DownloadPauseCheckpointException(this.cause);
  final Object cause;
  @override
  String toString() => 'Download pause checkpoint could not be saved: $cause';
}

/// A final failure is not proof that the transport discarded its partial file.
abstract interface class RetainedCheckpointRetryTransportV2 {
  /// Rechecks the exact saved request, all unfinished ranges and old ownership.
  /// Never creates a replacement transfer or uses progress as byte authority.
  Future<bool> canRetryRetainedCheckpoint();
}

/// A settled transport owner can report verified checkpoint bytes separately
/// from throttled UI progress. This never grants resume/completion authority.
abstract interface class SettledCheckpointProgressTransportV2 {
  Future<DownloadTransportSnapshot?> verifySettledCheckpointProgress({
    int? expectedBytes,
  });
}

/// Genuine transport status sequence. Polling current snapshots or receiving
/// progress/hold callbacks must not masquerade as another attempt settling with
/// the old failed status.
abstract interface class RetainedRetryStatusClockV2 {
  int get exactStatusRevision;
}

/// Explicit Delete/Restart may retire a stopped transport checkpoint even when
/// its aggregate resume state was consumed before a failure.
abstract interface class SettledPackageCheckpointCleanupV2 {
  /// Returns true only for a physically settled transport-owned checkpoint.
  Future<bool> deleteSettledPackageCheckpoint(
    String taskId, {
    bool retained = false,
  });
}

/// Optional in-place source renewal for transports with durable range ownership.
/// A false result preserves the old checkpoint; callers must not fall back to
/// cancellation/restart because the new source could be a different resource.
abstract interface class SourceRenewingDownloadTransportHandleV2 {
  /// Interrupt current verification before a stop command waits in its FIFO.
  void interruptSourceRenewal();

  Future<bool> replaceSource({
    required String url,
    required Map<String, String> headers,
    int? expectedBytes,
  });
}

/// Transport terminal-status signal for one ordinary task.
abstract interface class CompletingDownloadTransportHandleV2 {
  Future<void> get completion;
}

extension DownloadTransportSettlementV2 on DownloadTransportHandle {
  bool get isSettled => _transportSnapshotSettledV2(current);

  /// Observe before canceling; cancel the iterator when finished.
  Stream<void> settlement({bool requireNewSnapshot = false}) {
    if (!requireNewSnapshot) {
      if (this case CompletingDownloadTransportHandleV2(:final completion)) {
        return completion.asStream();
      }
    }
    return snapshots.where(_transportSnapshotSettledV2).map<void>((_) {});
  }
}

bool _transportSnapshotSettledV2(DownloadTransportSnapshot snapshot) =>
    (snapshot.isFinal || snapshot.status == DownloadTransportStatus.missing) &&
    (snapshot.activeConnections ?? 0) == 0;

/// Marker for a handle whose pause/resume settlement is complete at the handle
/// boundary.
abstract interface class SelfSettlingParallelDownloadTransportHandleV2 {}

/// Resume fences the original pause and its pending checkpoint even when an
/// uncertain acknowledgement still exposes a running snapshot.
abstract interface class PauseFencedDownloadTransportHandleV2 {}

/// Returns the requested connection count unchanged (clamping happens at the
/// settings/gateway boundary).
int effectivePackageParallelChunksV2(
  int requestedChunks, {
  bool? isIOS,
  String? sourceName,
}) {
  assert(requestedChunks > 0);
  return requestedChunks;
}
