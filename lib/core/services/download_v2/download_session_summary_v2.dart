import 'dart:collection';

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
  final _received = ListQueue<({int timeMillis, int bytes})>();
  int _receivedBytes = 0;
  bool _receivedOrdered = true;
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
    final delta = bytes - previous;
    if (_receivedOrdered &&
        _received.isNotEmpty &&
        now < _received.last.timeMillis) {
      _receivedOrdered = false;
    }
    _received.addLast((timeMillis: now, bytes: delta));
    _receivedBytes += delta;
  }

  double sample({DateTime? at}) {
    final now = (at ?? DateTime.now()).millisecondsSinceEpoch;
    final cutoff = now - _windowMillis;
    if (_receivedOrdered) {
      // Usually the window is ordered: inspect only the expired prefix and
      // its first surviving sample; keep the running sum of accepted bytes.
      while (_received.isNotEmpty) {
        final sample = _received.first;
        if (sample.timeMillis > cutoff) break;
        _received.removeFirst();
        _receivedBytes -= sample.bytes;
      }
    } else {
      // A wall-clock correction (or an explicit out-of-order timestamp) can
      // put an expired sample behind a newer one. Check every sample exactly
      // as before, preserving survivor order; resume prefix eviction once
      // the retained samples are ordered again.
      int? previous;
      var ordered = true;
      final count = _received.length;
      for (var index = 0; index < count; index++) {
        final sample = _received.removeFirst();
        if (sample.timeMillis <= cutoff) {
          _receivedBytes -= sample.bytes;
          continue;
        }
        final previousTime = previous;
        if (previousTime != null && sample.timeMillis < previousTime) {
          ordered = false;
        }
        previous = sample.timeMillis;
        _received.addLast(sample);
      }
      _receivedOrdered = ordered;
    }
    final bytes = _receivedBytes;
    final started = _startedMillis;
    if (started == null || bytes == 0) return 0;
    final duration = (now - started).clamp(1000, _windowMillis);
    return bytes * 1000.0 / duration;
  }

  void clear() {
    _highestBytesByTask.clear();
    _received.clear();
    _receivedBytes = 0;
    _receivedOrdered = true;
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
