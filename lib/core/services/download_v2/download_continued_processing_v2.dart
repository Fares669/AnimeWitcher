import 'dart:async';

import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../download_continued_processing_service.dart';
import 'download_v2_models.dart';
import 'download_v2_diagnostics.dart';

/// Session-level presentation summary: the batch position and ONE total
/// throughput for all active downloads combined. Per-download speed is never
/// displayed anywhere; this total is what the downloads-tab strip and the
/// iOS continued-processing task both show.
final class DownloadSessionSummaryV2 {
  const DownloadSessionSummaryV2({
    required this.currentIndex,
    required this.batchTotal,
    required this.totalSpeedBytesPerSecond,
  });

  const DownloadSessionSummaryV2.inactive()
    : currentIndex = 0,
      batchTotal = 0,
      totalSpeedBytesPerSecond = 0;

  final int currentIndex;
  final int batchTotal;
  final double totalSpeedBytesPerSecond;

  bool get isActive => batchTotal > 0;

  @override
  bool operator ==(Object other) =>
      other is DownloadSessionSummaryV2 &&
      other.currentIndex == currentIndex &&
      other.batchTotal == batchTotal &&
      other.totalSpeedBytesPerSecond == totalSpeedBytesPerSecond;

  @override
  int get hashCode =>
      Object.hash(currentIndex, batchTotal, totalSpeedBytesPerSecond);
}

/// Latest session summary published by the continued-processing observer.
/// Presentation-only: the downloads tab renders it as the session strip.
final downloadSessionSummaryNotifier =
    ValueNotifier<DownloadSessionSummaryV2>(
      const DownloadSessionSummaryV2.inactive(),
    );


/// Session-wide received-byte rate for manga, not a sum of image transfer rates.
/// Handles duplicate progress, completed pages, and overlapping chapters.
final class DownloadSessionThroughputV2 {
  final Map<String, int> _highestBytesByTask = <String, int>{};
  final List<({int timeMillis, int bytes})> _received = [];
  int? _startedMillis;
  static const int _windowMillis = 3000;

  void observe(String taskId, int bytes, {DateTime? at}) {
    if (taskId.isEmpty || bytes < 0) return;
    final now = (at ?? DateTime.now()).millisecondsSinceEpoch;
    _startedMillis ??= now;
    final previous = _highestBytesByTask[taskId];
    if (previous == null) {
      // Recovered downloads can enter the observer with old transferred bytes.
      // Their first checkpoint is a baseline, not new network traffic.
      _highestBytesByTask[taskId] = bytes;
      return;
    }
    if (bytes <= previous) return;
    _highestBytesByTask[taskId] = bytes;
    _received.add((timeMillis: now, bytes: bytes - previous));
  }

  double sample({DateTime? at}) {
    final now = (at ?? DateTime.now()).millisecondsSinceEpoch;
    _received.removeWhere((sample) => sample.timeMillis <= now - _windowMillis);
    final bytes = _received.fold<int>(0, (sum, sample) => sum + sample.bytes);
    final started = _startedMillis;
    if (started == null || bytes == 0) return 0;
    final duration = (now - started).clamp(1000, _windowMillis);
    return bytes * 1000.0 / duration;
  }

  void clear() {
    _highestBytesByTask.clear();
    _received.clear();
    _startedMillis = null;
  }
}

/// Presentation-only observer for V2 transport snapshots.
///
/// Implementations may mirror package state into platform UI, but must never
/// enqueue, retry, promote, pause, resume, or cancel the package-owned transfer.
abstract interface class DownloadPresentationObserverV2 {
  Future<void> observe(
    LogicalDownloadRecordV2 record,
    DownloadTransportSnapshot snapshot,
  );

  Future<void> dispose();
}

/// Transient observation-only barrier for package-managed parallel pauses.
///
/// background_downloader can publish the parent paused state before every non-complete child
/// has finished persisting its own resume data. V2 never stores child ranges or
/// resume bytes; it only waits for the package's child status callbacks.
final class NativeParallelPauseReadinessV2 {
  final Map<String, Set<String>> _settledChildrenByParent =
      <String, Set<String>>{};
  final Map<String, List<_ParallelPauseWaiterV2>> _waitersByParent =
      <String, List<_ParallelPauseWaiterV2>>{};

  void observe({
    required String parentTaskId,
    required String childTaskId,
    int? statusOrdinal,
  }) {
    if (!parentTaskId.startsWith('aw_v2_') ||
        childTaskId.isEmpty ||
        statusOrdinal == null ||
        statusOrdinal < 0 ||
        statusOrdinal >= TaskStatus.values.length) {
      return;
    }

    final status = TaskStatus.values[statusOrdinal];
    final settledChildren = _settledChildrenByParent.putIfAbsent(
      parentTaskId,
      () => <String>{},
    );
    if (status == TaskStatus.paused || status == TaskStatus.complete) {
      // A child that completed before the user's pause is already settled and
      // will never emit paused. Count it while every non-complete child stops.
      settledChildren.add(childTaskId);
    } else {
      settledChildren.remove(childTaskId);
      if (settledChildren.isEmpty) {
        _settledChildrenByParent.remove(parentTaskId);
      }
    }
    _completeReadyWaiters(parentTaskId);
  }

  Future<bool> waitUntilReady({
    required String taskId,
    required int expectedChildren,
    Duration timeout = const Duration(seconds: 5),
  }) {
    if (!taskId.startsWith('aw_v2_') || expectedChildren <= 1) {
      return Future<bool>.value(true);
    }
    if ((_settledChildrenByParent[taskId]?.length ?? 0) >= expectedChildren) {
      return Future<bool>.value(true);
    }

    final waiter = _ParallelPauseWaiterV2(expectedChildren);
    final waiters = _waitersByParent.putIfAbsent(
      taskId,
      () => <_ParallelPauseWaiterV2>[],
    );
    waiters.add(waiter);
    waiter.timer = Timer(timeout, () {
      final current = _waitersByParent[taskId];
      current?.remove(waiter);
      if (current?.isEmpty ?? false) {
        _waitersByParent.remove(taskId);
      }
      if (!waiter.completer.isCompleted) {
        waiter.completer.complete(false);
      }
    });
    return waiter.completer.future.then((ready) {
      waiter.timer?.cancel();
      return ready;
    });
  }

  void _completeReadyWaiters(String parentTaskId) {
    final settledCount = _settledChildrenByParent[parentTaskId]?.length ?? 0;
    final waiters = _waitersByParent[parentTaskId];
    if (waiters == null || waiters.isEmpty) return;

    final ready = waiters
        .where((waiter) => settledCount >= waiter.expectedChildren)
        .toList(growable: false);
    for (final waiter in ready) {
      waiters.remove(waiter);
      waiter.timer?.cancel();
      if (!waiter.completer.isCompleted) {
        waiter.completer.complete(true);
      }
    }
    if (waiters.isEmpty) {
      _waitersByParent.remove(parentTaskId);
    }
  }
}

final class _ParallelPauseWaiterV2 {
  _ParallelPauseWaiterV2(this.expectedChildren);

  final int expectedChildren;
  final Completer<bool> completer = Completer<bool>();
  Timer? timer;
}

/// Aggregates read-only iOS child throughput for one V2 parallel parent.
///
/// Missing/zero samples do not erase the last stable child speed. Final child
/// status removes that child from the aggregate.
final class NativeParallelSpeedAccumulatorV2 {
  final Map<String, Map<String, double>> _childrenByParent =
      <String, Map<String, double>>{};

  double? update({
    required String parentTaskId,
    required String childTaskId,
    double? speedBytesPerSecond,
    required bool completed,
  }) {
    if (!parentTaskId.startsWith('aw_v2_') || childTaskId.isEmpty) return null;

    final children = _childrenByParent.putIfAbsent(
      parentTaskId,
      () => <String, double>{},
    );
    if (completed) {
      children.remove(childTaskId);
    } else if (speedBytesPerSecond != null &&
        speedBytesPerSecond.isFinite) {
      if (speedBytesPerSecond > 0) {
        children[childTaskId] = speedBytesPerSecond;
      } else if (speedBytesPerSecond == 0) {
        // Native emits an explicit zero only after this child has produced no
        // bytes for the stale window. Missing/null samples are different and
        // intentionally keep the previous stable value.
        children.remove(childTaskId);
      }
    }

    if (children.isEmpty) {
      _childrenByParent.remove(parentTaskId);
      // Completing the last immutable Range is a handoff to the next Range,
      // not evidence that the logical parent network speed became zero.
      return !completed && speedBytesPerSecond == 0 ? 0 : null;
    }
    return children.values.fold<double>(0, (sum, speed) => sum + speed);
  }
}

DownloadContinuedProcessingService _newV2ContinuedProcessingService(
  void Function({
    required String taskId,
    required double bytesPerSecond,
  })? onNativeNetworkSpeed,
  NativeParallelPauseReadinessV2? pauseReadiness,
  SystemDownloadChunkUpdate? onNativeChunkUpdate,
  bool forceAvailableForTesting,
) {
  final speeds = NativeParallelSpeedAccumulatorV2();
  return DownloadContinuedProcessingService(
    // Test-only observer construction passes this through to the real bridge.
    // ignore: invalid_use_of_visible_for_testing_member
    forceAvailableForTesting: forceAvailableForTesting,
    // V2 system UI is observation-only. A native overlay callback must not
    // become a second cancel/transport control path.
    onSystemCancel: (_) async {},
    onChunkUpdate:
        ({
          required parentTaskId,
          required chunkTaskId,
          progress,
          statusOrdinal,
          writtenBytes,
          expectedBytes,
          attemptGeneration,
          speedBytesPerSecond,
          required completed,
        }) {
          onNativeChunkUpdate?.call(
            parentTaskId: parentTaskId,
            chunkTaskId: chunkTaskId,
            progress: progress,
            statusOrdinal: statusOrdinal,
            writtenBytes: writtenBytes,
            expectedBytes: expectedBytes,
            attemptGeneration: attemptGeneration,
            speedBytesPerSecond: speedBytesPerSecond,
            completed: completed,
          );
          pauseReadiness?.observe(
            parentTaskId: parentTaskId,
            childTaskId: chunkTaskId,
            statusOrdinal: statusOrdinal,
          );
          final aggregate = speeds.update(
            parentTaskId: parentTaskId,
            childTaskId: chunkTaskId,
            speedBytesPerSecond: speedBytesPerSecond,
            completed: completed,
          );
          if (aggregate == null) return;
          onNativeNetworkSpeed?.call(
            taskId: parentTaskId,
            bytesPerSecond: aggregate,
          );
        },
  );
}

/// Bridges V2 progress into iOS 26 Continued Processing and checkpoints the
/// coordinator's generation-fenced zero-byte Range candidates for native refill.
///
/// background_downloader remains the URLSession writer. This observer never
/// invents ranges or durable bytes: it only snapshots candidates already
/// prepared by [PersistentParallelDownload] so Apple's background session can
/// refill completed slots while Flutter is suspended.
final class IosDownloadContinuedProcessingObserverV2
    implements DownloadPresentationObserverV2 {
  IosDownloadContinuedProcessingObserverV2({
    DownloadContinuedProcessingService? service,
    void Function({
      required String taskId,
      required double bytesPerSecond,
    })? onNativeNetworkSpeed,
    NativeParallelPauseReadinessV2? pauseReadiness,
    SystemDownloadChunkUpdate? onNativeChunkUpdate,
    List<Map<String, Object>> Function()? nativeBackgroundPlans,
    void Function()? releaseNativeBackgroundOffers,
    Future<void> Function()? reconcileNativeBackgroundTransfers,
    DownloadDiagnosticsV2? diagnostics,
    bool forceAvailableForTesting = false,
  }) : _service =
           service ??
           _newV2ContinuedProcessingService(
             onNativeNetworkSpeed,
             pauseReadiness,
             onNativeChunkUpdate,
             forceAvailableForTesting,
           ),
       _nativeBackgroundPlans = nativeBackgroundPlans,
       _releaseNativeBackgroundOffers = releaseNativeBackgroundOffers,
       _reconcileNativeBackgroundTransfers = reconcileNativeBackgroundTransfers,
       _diagnostics = diagnostics ?? const NoopDownloadDiagnosticsV2() {
    // A BGContinuedProcessing lease can expire while URLSession keeps writing.
    // Do not let the old Dart _sessionActive flag suppress the new system task.
    _service.onSessionLost ??= _recoverLostSystemSession;
    _lifecycleListener = AppLifecycleListener(
      onResume: _refreshSystemSessionOnForeground,
      onStateChange: (state) {
        _diagnostics.recordTransport('background.lifecycle', {
          'status': state.name,
          'count': _outstanding.length,
          'result': _sessionActive,
        });
      },
    );
  }

  final DownloadContinuedProcessingService _service;
  final DownloadDiagnosticsV2 _diagnostics;
  late final AppLifecycleListener _lifecycleListener;

  void _recoverLostSystemSession() {
    if (_disposed || !_sessionActive) return;
    _sessionActive = false;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    // `inactive` is still a foreground state (Control Center, app-switcher
    // peek, call UI): a fresh submission is accepted there, and deferring
    // it to the next full resume left downloads without a lease after a
    // session ended mid-transition (device logs, 2026-10-29). Only real
    // background states (hidden/paused/detached) defer.
    _deferSystemRequestUntilForeground =
        lifecycle != null &&
        lifecycle != AppLifecycleState.resumed &&
        lifecycle != AppLifecycleState.inactive;
    _diagnostics.recordTransport('background.leaseLost', {
      'status': lifecycle?.name ?? 'unknown',
      'count': _outstanding.length,
      'result': !_deferSystemRequestUntilForeground,
    });
    if (_deferSystemRequestUntilForeground) return;
    final active = _outstanding.values.where(_isPackageOwnedActive).firstOrNull;
    if (active != null) {
      unawaited(observe(active.record, active.snapshot));
    }
  }

  void _refreshSystemSessionOnForeground() {
    if (_disposed) return;
    _deferSystemRequestUntilForeground = false;
    unawaited(_reconcileForegroundThenRefresh());
  }

  Future<void> _reconcileForegroundThenRefresh() async {
    try {
      await _reconcileNativeBackgroundTransfers?.call();
    } catch (error) {
      _diagnostics.recordTransport('background.reconcileRejected', {
        'errorType': error.runtimeType.toString(),
      });
    }
    if (_disposed) return;
    _nativeQueueSignature = null;
    final active = _outstanding.values.where(_isPackageOwnedActive).firstOrNull;
    if (active != null) {
      unawaited(observe(active.record, active.snapshot));
    }
  }

  final List<Map<String, Object>> Function()? _nativeBackgroundPlans;
  final void Function()? _releaseNativeBackgroundOffers;
  final Future<void> Function()? _reconcileNativeBackgroundTransfers;
  final Map<String, _ContinuedEntryV2> _outstanding =
      <String, _ContinuedEntryV2>{};
  final Set<String> _sessionMembers = <String>{};
  final Set<String> _completedMembers = <String>{};
  final DownloadSessionThroughputV2 _mangaBandwidth = DownloadSessionThroughputV2();
  Timer? _mangaSpeedTimer;
  double _lastMangaSpeedBytesPerSecond = 0;

  Future<void> _tail = Future<void>.value();
  final Map<String, _PendingContinuedEntryV2> _pendingObservations = {};
  bool _drainingObservations = false;
  bool _sessionActive = false;
  bool _deferSystemRequestUntilForeground = false;
  bool _disposed = false;
  String? _nativeQueueSignature;
  ({List<String> ids, String signature}) _activeNativeIds =
      (ids: const [], signature: '');
  String? _lastEpisodeDisplayPath;
  String? _lastEpisodeDisplayName;

  @override
  Future<void> observe(
    LogicalDownloadRecordV2 record,
    DownloadTransportSnapshot snapshot,
  ) {
    if (_disposed) return Future<void>.value();
    final result = Completer<void>();
    final key = record.logicalId.value;
    final pending = _pendingObservations[key];
    // One newest sample per logical item, so a slow native ACK cannot make
    // deletion wait for a timeout for every obsolete progress observation.
    final entry = _ContinuedEntryV2(record, snapshot);
    if (pending == null) {
      _pendingObservations[key] = _PendingContinuedEntryV2(entry, [result]);
    } else {
      // The pending list is private and is removed before a drain awaits
      // platform work. Keep arrival order without recopying its backlog.
      pending.entry = entry;
      pending.waiters.add(result);
    }
    if (!_drainingObservations) {
      _drainingObservations = true;
      _tail = Future<void>.microtask(_drainObservations);
    }
    return result.future;
  }

  Future<void> _drainObservations() async {
    try {
      while (_pendingObservations.isNotEmpty) {
        final key = _pendingObservations.keys.first;
        final pending = _pendingObservations.remove(key)!;
        try {
          await _observeNow(pending.entry);
          for (final waiter in pending.waiters) { waiter.complete(); }
        } catch (error, stack) {
          for (final waiter in pending.waiters) { waiter.completeError(error, stack); }
        }
      }
    } finally {
      _drainingObservations = false;
    }
  }

  Future<void> _observeNow(_ContinuedEntryV2 entry) async {
    final record = entry.record;
    final snapshot = entry.snapshot;
    if (record.taskId != snapshot.taskId) return;
    final terminal = switch (snapshot.status) {
      DownloadTransportStatus.complete ||
      DownloadTransportStatus.failed ||
      DownloadTransportStatus.paused ||
      DownloadTransportStatus.canceled ||
      DownloadTransportStatus.missing => true,
      _ => false,
    };
    // Drain accepted terminal events on shutdown only while this lease still
    // owns the overlay. New events are rejected synchronously by observe().
    if (_disposed && (!terminal || !_service.ownsCurrentHandler)) return;
    final logicalId = record.logicalId.value;
    if (record.mediaKind == DownloadMediaKind.mangaChapter &&
        snapshot.transferredBytes != null) {
      _mangaBandwidth.observe(snapshot.taskId, snapshot.transferredBytes!);
    }

    switch (snapshot.status) {
      case DownloadTransportStatus.queued:
      case DownloadTransportStatus.running:
      case DownloadTransportStatus.held:
        _sessionMembers.add(logicalId);
        _outstanding[logicalId] = entry;
      case DownloadTransportStatus.complete:
        // Startup replays durable completed records through presentation
        // observers. A terminal record that was never active in this observer's
        // current session must not inflate the iOS "N of N" batch count.
        if (!_sessionMembers.contains(logicalId)) return;
        _completedMembers.add(logicalId);
        _outstanding.remove(logicalId);
      case DownloadTransportStatus.paused:
      case DownloadTransportStatus.failed:
      case DownloadTransportStatus.canceled:
      case DownloadTransportStatus.missing:
        _outstanding.remove(logicalId);
    }

    final presentableActive = <_ContinuedEntryV2>[];
    var hasActiveManga = false;
    var episodeSpeed = 0.0;
    for (final active in _outstanding.values) {
      if (!_isPackageOwnedActive(active)) continue;
      presentableActive.add(active);
      if (active.record.mediaKind == DownloadMediaKind.mangaChapter) {
        hasActiveManga = true;
      } else {
        episodeSpeed += _speedBytesPerSecond(active.snapshot);
      }
    }
    // One total for the whole session: the strip and the iOS task show the
    // bandwidth all active downloads are pulling together, never a
    // per-download speed.
    if (hasActiveManga) {
      _mangaSpeedTimer ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => _sampleMangaBandwidth(),
      );
    } else {
      _mangaSpeedTimer?.cancel();
      _mangaSpeedTimer = null;
      _lastMangaSpeedBytesPerSecond = 0;
    }
    final totalSpeedBytesPerSecond =
        (hasActiveManga ? _lastMangaSpeedBytesPerSecond : 0.0) + episodeSpeed;

    if (snapshot.status == DownloadTransportStatus.complete &&
        (_sessionActive || _sessionMembers.contains(logicalId))) {
      // Update the native snapshot to an unequivocal final value before asking
      // the completion guard to close the session.
      await _service.update(
        immediate: true,
        taskId: snapshot.taskId,
        displayName: _displayName(record),
        progress: 1,
        completedPages: record.mediaKind == DownloadMediaKind.mangaChapter ? snapshot.completedPages ?? 0 : null,
        totalPages: record.mediaKind == DownloadMediaKind.mangaChapter ? snapshot.totalPages ?? -1 : null,
        totalBytes: snapshot.totalBytes ?? record.expectedBytes ?? -1,
        transferredBytes:
            snapshot.transferredBytes ??
            snapshot.totalBytes ??
            record.expectedBytes ??
            0,
        completedCount: (_completedMembers.length - 1).clamp(
          0,
          _sessionMembers.length,
        ),
        batchTotal: _sessionMembers.isEmpty ? 1 : _sessionMembers.length,
        speedBytesPerSecond: totalSpeedBytesPerSecond,
        currentIndex: _sessionMembers.isEmpty
            ? 1
            : _completedMembers.length.clamp(1, _sessionMembers.length),
      );
    }

    if (presentableActive.isNotEmpty) {
      final current = _isPackageOwnedActive(entry)
          ? entry
          : presentableActive.first;
      final currentSnapshot = current.snapshot;
      final currentRecord = current.record;
      final batchTotal = _sessionMembers.isEmpty ? 1 : _sessionMembers.length;
      final completedCount = _completedMembers.length.clamp(0, batchTotal);
      final currentIndex = (completedCount + 1).clamp(1, batchTotal);
      final totalBytes =
          currentSnapshot.totalBytes ?? currentRecord.expectedBytes ?? -1;
      final transferredBytes =
          currentSnapshot.transferredBytes ??
          (currentRecord.mediaKind != DownloadMediaKind.mangaChapter && totalBytes > 0
              ? (totalBytes * currentSnapshot.progress).round()
              : 0);

      _publishSessionSummary(
        DownloadSessionSummaryV2(
          currentIndex: currentIndex,
          batchTotal: batchTotal,
          totalSpeedBytesPerSecond: totalSpeedBytesPerSecond,
        ),
      );

      final checkpoint = _checkpointNativeQueue(
        activeEntries: presentableActive,
        current: current,
        batchTotal: batchTotal,
        completedCount: completedCount,
        currentIndex: currentIndex,
        totalSpeedBytesPerSecond: totalSpeedBytesPerSecond,
      );

      if (!_sessionActive) {
        // URLSession remains independent after lease expiration. New continued
        // processing requests require foreground user intent; retry on resume.
        final lifecycle = WidgetsBinding.instance.lifecycleState;
        if (_deferSystemRequestUntilForeground ||
            (lifecycle != AppLifecycleState.resumed &&
                lifecycle != AppLifecycleState.inactive)) {
          await checkpoint;
          return;
        }
        // Presentation does not own native transfer admission. A queued
        // snapshot ACK may take seconds (including an idempotent retry), so
        // do not spend the user's foreground submission window awaiting it.
        // Both operations still settle before the next observer transaction;
        // native snapshot ordering, offer fences, and terminal cleanup stay
        // on this same serialized lane.
        await Future.wait<void>([
          checkpoint,
          () async {
            _sessionActive = await _service.start(
              taskId: currentSnapshot.taskId,
              displayName: _displayName(currentRecord),
              progress: currentSnapshot.progress,
              completedPages:
                  currentRecord.mediaKind == DownloadMediaKind.mangaChapter
                  ? currentSnapshot.completedPages ?? 0
                  : null,
              totalPages:
                  currentRecord.mediaKind == DownloadMediaKind.mangaChapter
                  ? currentSnapshot.totalPages ?? -1
                  : null,
              totalBytes: totalBytes,
              transferredBytes: transferredBytes,
              completedCount: completedCount,
              batchTotal: batchTotal,
              speedBytesPerSecond: totalSpeedBytesPerSecond,
              currentIndex: currentIndex,
            );
          }(),
        ]);
      } else {
        await checkpoint;
        await _service.update(
          immediate: true,
          taskId: currentSnapshot.taskId,
          displayName: _displayName(currentRecord),
          progress: currentSnapshot.progress,
          completedPages: currentRecord.mediaKind == DownloadMediaKind.mangaChapter ? currentSnapshot.completedPages ?? 0 : null,
          totalPages: currentRecord.mediaKind == DownloadMediaKind.mangaChapter ? currentSnapshot.totalPages ?? -1 : null,
          totalBytes: totalBytes,
          transferredBytes: transferredBytes,
          completedCount: completedCount,
          batchTotal: batchTotal,
          speedBytesPerSecond: totalSpeedBytesPerSecond,
          currentIndex: currentIndex,
        );
      }
      return;
    }

    // A lost start ACK does not prove the OS never attached its task.
    if (_outstanding.isNotEmpty ||
        (!_sessionActive && _sessionMembers.isEmpty)) return;

    await _checkpointNativeQueue(
      activeEntries: const <_ContinuedEntryV2>[],
      current: entry,
      batchTotal: _sessionMembers.isEmpty ? 1 : _sessionMembers.length,
      completedCount: _completedMembers.length.clamp(
        0,
        _sessionMembers.isEmpty ? 1 : _sessionMembers.length,
      ),
      currentIndex: _sessionMembers.isEmpty
          ? 1
          : _completedMembers.length.clamp(1, _sessionMembers.length),
      totalSpeedBytesPerSecond: totalSpeedBytesPerSecond,
      paused: snapshot.status == DownloadTransportStatus.paused,
    );

    final allCompleted =
        _sessionMembers.isNotEmpty &&
        _sessionMembers.every(_completedMembers.contains);
    if (allCompleted) {
      await _service.finish(
        taskId: snapshot.taskId,
        success: true,
        status: 'completed',
        endSession: true,
      );
    } else {
      await _service.stop(taskId: snapshot.taskId, endSession: true);
    }
    _resetSession();
  }

  Future<void> _checkpointNativeQueue({
    required List<_ContinuedEntryV2> activeEntries,
    required _ContinuedEntryV2 current,
    required int batchTotal,
    required int completedCount,
    required int currentIndex,
    required double totalSpeedBytesPerSecond,
    bool paused = false,
  }) async {
    final planProvider = _nativeBackgroundPlans;
    if (planProvider == null) return;

    List<Map<String, Object>> plans = const <Map<String, Object>>[];
    try {
      if (activeEntries.isNotEmpty) {
        plans = planProvider();
      }

      final (:ids, signature: activeIdSignature) =
          _activeNativeQueueIds(activeEntries);
      final signature = activeEntries.isEmpty
          ? 'clear:${current.snapshot.taskId}:${paused ? 'paused' : 'idle'}'
          : 'active:${_nativePlanSignature(plans)}:$activeIdSignature:control${DownloadContinuedProcessingService.nativeQueueControlGeneration}';
      final pageSignature = current.record.mediaKind == DownloadMediaKind.mangaChapter
          ? '$signature:${current.snapshot.taskId}:${current.snapshot.completedPages}:${current.snapshot.totalPages}'
          : signature;
      if (pageSignature == _nativeQueueSignature) return;

      var maxConcurrent = 1;
      for (final active in activeEntries) {
        final configured = active.snapshot.configuredConnections;
        final live = active.snapshot.activeConnections;
        final candidate = configured ?? live ?? 1;
        if (candidate > maxConcurrent) maxConcurrent = candidate;
      }

      final snapshot = current.snapshot;
      final record = current.record;
      final totalBytes = snapshot.totalBytes ?? record.expectedBytes ?? -1;
      final transferredBytes =
          snapshot.transferredBytes ??
          (record.mediaKind != DownloadMediaKind.mangaChapter && totalBytes > 0 ? (totalBytes * snapshot.progress).round() : 0);
      // A caller-supplied service may keep or edit its payload. The memo's
      // list stays owned here, and only actual publishes need a copy.
      final activeTaskIds = List<String>.of(ids);
      final accepted = await _service.persistNativeQueue(
        maxConcurrent: maxConcurrent,
        waiters: const <Map<String, Object>>[],
        transferringTaskIds: activeTaskIds,
        pausedTaskIds: paused ? <String>[snapshot.taskId] : const <String>[],
        sessionTaskIds: activeTaskIds,
        sessionCompletedCount: completedCount,
        sessionBatchTotal: batchTotal,
        sessionCurrentTaskId: snapshot.taskId,
        sessionDisplayName: _displayName(record),
        sessionProgress: snapshot.progress,
        sessionTotalBytes: totalBytes,
        sessionTransferredBytes: transferredBytes,
        sessionCompletedPages: record.mediaKind == DownloadMediaKind.mangaChapter ? snapshot.completedPages ?? 0 : null,
        sessionTotalPages: record.mediaKind == DownloadMediaKind.mangaChapter ? snapshot.totalPages ?? -1 : null,
        sessionSpeedBytesPerSecond: totalSpeedBytesPerSecond,
        sessionCurrentIndex: currentIndex,
        multipartPlans: plans,
      );

      _diagnostics.recordTransportLazy('background.checkpoint', () => {
        'taskId': snapshot.taskId,
        'count': plans.length,
        'manifestPartCount': plans.fold<int>(0, (count, plan) {
          final waiters = plan['waiters'];
          return count + (waiters is List ? waiters.length : 0);
        }),
        'result': accepted != null,
        'nativeLive': _service.nativePromotionAvailable,
        'configuredConnections': maxConcurrent,
      });

      // A durable ACK with an unavailable native hook is not proof that iOS can
      // refill. Leave the signature unset so the next foreground sample retries
      // capability negotiation. Clearing a previously accepted plan is safe
      // regardless of current hook availability.
      if (accepted != null &&
          (activeEntries.isEmpty || _service.nativePromotionAvailable)) {
        _nativeQueueSignature = pageSignature;
      }
    } finally {
      // Exporting a plan temporarily fences those children in Dart. Once the
      // native snapshot has been attempted, release that fence so foreground
      // slow-start continues. Swift rechecks URLSession task IDs before any
      // background promotion, preventing duplicate writers.
      _releaseNativeBackgroundOffers?.call();
    }
  }

  ({List<String> ids, String signature}) _activeNativeQueueIds(
    List<_ContinuedEntryV2> entries,
  ) {
    final cached = _activeNativeIds;
    if (cached.ids.length == entries.length) {
      var index = 0;
      while (index < entries.length &&
          cached.ids[index] == entries[index].snapshot.taskId) {
        index++;
      }
      if (index == entries.length) return cached;
    }
    final ids = <String>[for (final entry in entries) entry.snapshot.taskId];
    return _activeNativeIds = (ids: ids, signature: ids.join(','));
  }

  String _nativePlanSignature(List<Map<String, Object>> plans) {
    if (plans.isEmpty) return '';
    if (plans.length == 1) return _singleNativePlanSignature(plans.single);
    final parents = [for (final plan in plans) _singleNativePlanSignature(plan)];
    parents.sort();
    return parents.join('|');
  }

  String _singleNativePlanSignature(Map<String, Object> plan) {
    final parentId = plan['parentTaskId']?.toString() ?? '';
    final maxConcurrent = plan['maxConcurrent']?.toString() ?? '';
    final parentCapacity = plan['parentCapacity']?.toString() ?? '';
    final globalCapacity = plan['globalCapacity']?.toString() ?? '';
    String? firstChild;
    List<String>? children;
    final rawWaiters = plan['waiters'];
    if (rawWaiters is List) {
      for (final raw in rawWaiters) {
        if (raw is! Map) continue;
        final taskId = raw['taskId']?.toString() ?? '';
        final generation = raw['generation']?.toString() ?? '';
        if (taskId.isEmpty) continue;
        final child = '$taskId:g$generation';
        if (firstChild == null) {
          firstChild = child;
        } else {
          (children ??= [firstChild]).add(child);
        }
      }
    }
    children?.sort();
    final childSignature = children?.join(',') ?? firstChild ?? '';
    return '$parentId:w$maxConcurrent:p$parentCapacity:g$globalCapacity:$childSignature';
  }

  bool _isPackageOwnedActive(_ContinuedEntryV2 entry) {
    if (entry.record.awaitingAdmission) return false;
    return switch (entry.snapshot.status) {
      DownloadTransportStatus.queued ||
      DownloadTransportStatus.running ||
      DownloadTransportStatus.held => true,
      _ => false,
    };
  }

  String _displayName(LogicalDownloadRecordV2 record) {
    if (record.mediaKind == DownloadMediaKind.mangaChapter) {
      final chapterName = record.sourceDescriptor['chapterName']?.toString() ?? '';
      if (chapterName.trim().isNotEmpty) return chapterName;
      final number = double.tryParse(
        record.sourceDescriptor['chapterNumber']?.toString() ?? '',
      );
      if (number != null && number.isFinite) {
        final label = number == number.truncateToDouble()
            ? number.toInt().toString()
            : number.toString();
        return 'الفصل $label';
      }
      // Old records may have no chapter metadata; directory dots are not extensions.
      final name = p.basename(record.destinationPath).trim();
      final id = record.logicalId.value;
      final suffix = id.startsWith('manga_') && id.length >= 18
          ? '-${id.substring(6, 18)}'
          : '';
      return name.isEmpty
          ? 'Download'
          : suffix.isNotEmpty && name.endsWith(suffix)
          ? name.substring(0, name.length - suffix.length)
          : name;
    }
    final destination = record.destinationPath;
    if (_lastEpisodeDisplayPath == destination) return _lastEpisodeDisplayName!;
    final name = p.basenameWithoutExtension(destination).trim();
    _lastEpisodeDisplayPath = destination;
    return _lastEpisodeDisplayName = name.isEmpty ? 'Download' : name;
  }

  void _sampleMangaBandwidth() {
    if (_disposed) return;
    _ContinuedEntryV2? current;
    var hasActiveManga = false;
    var episodeSpeed = 0.0;
    for (final entry in _outstanding.values) {
      if (!_isPackageOwnedActive(entry)) continue;
      current ??= entry;
      if (entry.record.mediaKind == DownloadMediaKind.mangaChapter) {
        hasActiveManga = true;
      } else {
        episodeSpeed += _speedBytesPerSecond(entry.snapshot);
      }
    }
    if (!hasActiveManga) return;
    _lastMangaSpeedBytesPerSecond = _mangaBandwidth.sample();
    final totalSpeed = _lastMangaSpeedBytesPerSecond + episodeSpeed;

    final summary = downloadSessionSummaryNotifier.value;
    if (summary.isActive) {
      _publishSessionSummary(DownloadSessionSummaryV2(
        currentIndex: summary.currentIndex,
        batchTotal: summary.batchTotal,
        totalSpeedBytesPerSecond: totalSpeed,
      ));
    }

    // The system task gets exactly the same one-second session measurement.
    if (_sessionActive && current != null) {
      final snapshot = current.snapshot;
      final totalBytes = snapshot.totalBytes ??
          current.record.expectedBytes ?? -1;
      unawaited(_service.update(
        immediate: true,
        taskId: snapshot.taskId,
        displayName: _displayName(current.record),
        progress: snapshot.progress,
        completedPages: current.record.mediaKind == DownloadMediaKind.mangaChapter
            ? snapshot.completedPages ?? 0 : null,
        totalPages: current.record.mediaKind == DownloadMediaKind.mangaChapter
            ? snapshot.totalPages ?? -1 : null,
        totalBytes: totalBytes,
        transferredBytes: snapshot.transferredBytes ?? 0,
        completedCount: _completedMembers.length,
        batchTotal: _sessionMembers.isEmpty ? 1 : _sessionMembers.length,
        currentIndex: summary.currentIndex,
        speedBytesPerSecond: totalSpeed,
      ).catchError((Object _, StackTrace __) {}));
    }
  }

  double _speedBytesPerSecond(DownloadTransportSnapshot snapshot) =>
      snapshot.networkSpeedMBps > 0 ? snapshot.networkSpeedMBps * 1000000 : 0;

  void _publishSessionSummary(DownloadSessionSummaryV2 summary) {
    if (downloadSessionSummaryNotifier.value == summary) return;
    downloadSessionSummaryNotifier.value = summary;
  }

  void _resetSession() {
    _mangaSpeedTimer?.cancel();
    _mangaSpeedTimer = null;
    _mangaBandwidth.clear();
    _lastMangaSpeedBytesPerSecond = 0;
    _publishSessionSummary(const DownloadSessionSummaryV2.inactive());
    _deferSystemRequestUntilForeground = false;
    _sessionActive = false;
    _nativeQueueSignature = null;
    _activeNativeIds = (ids: const [], signature: '');
    _lastEpisodeDisplayPath = null;
    _lastEpisodeDisplayName = null;
    _sessionMembers.clear();
    _completedMembers.clear();
    _outstanding.clear();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _lifecycleListener.dispose();
    await _tail.catchError((Object _) {});
    await _service.dispose();
    _resetSession();
  }
}

final class _ContinuedEntryV2 {
  const _ContinuedEntryV2(this.record, this.snapshot);

  final LogicalDownloadRecordV2 record;
  final DownloadTransportSnapshot snapshot;
}

final class _PendingContinuedEntryV2 {
  _PendingContinuedEntryV2(this.entry, this.waiters);

  _ContinuedEntryV2 entry;
  final List<Completer<void>> waiters;
}
