import '../services/download_v2/download_task_status.dart';

/// A native negative/non-finite fraction has no honest percentage yet.
double? visibleDownloadFraction(double raw) =>
    raw.isFinite && raw >= 0 ? raw.clamp(0.0, 1.0).toDouble() : null;

/// An explicit unknown paused-video fraction means the current owner has no
/// displayable byte credit. Other row types retain their prior fallback.
double? visibleDownloadFractionFromProjection(
  double? projected,
  double fallback, {
  bool fallbackOnUnknown = false,
}) {
  final fraction = visibleDownloadFraction(projected ?? fallback);
  return fallbackOnUnknown
      ? fraction ?? visibleDownloadFraction(fallback)
      : fraction;
}

/// Package-neutral presentation values projected from the V2 parent transfer.
///
/// Includes per-download throughput and remaining-time telemetry so active
/// download cards can display them on a throttled cadence.
class DownloadProgressData {
  const DownloadProgressData({
    required this.taskId,
    required this.progress,
    required this.status,
    this.totalSize = -1,
    this.transferredBytes,
    this.completedPages,
    this.totalPages,
    this.networkSpeedMBps = -1,
    this.timeRemaining = Duration.zero,
  });

  final String taskId;
  final double progress;
  final int totalSize;
  final int? transferredBytes;
  final int? completedPages;
  final int? totalPages;
  final double networkSpeedMBps;
  final Duration timeRemaining;
  final TaskStatus status;
}
