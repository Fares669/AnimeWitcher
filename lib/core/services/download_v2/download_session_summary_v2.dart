import 'package:flutter/widgets.dart';

import 'download_v2_models.dart';

/// Session-level presentation summary: the batch position and ONE total
/// throughput for all active downloads combined. Per-download speed is never
/// displayed anywhere; this total is what the downloads-tab strip renders.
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

/// Latest session summary published by the active download transport.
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
/// Implementations may mirror transport state into UI/artwork storage, but must
/// never enqueue, retry, promote, pause, resume, or cancel the transfer.
abstract interface class DownloadPresentationObserverV2 {
  Future<void> observe(
    LogicalDownloadRecordV2 record,
    DownloadTransportSnapshot snapshot,
  );

  Future<void> dispose();
}
