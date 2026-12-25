import 'package:background_downloader/background_downloader.dart';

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
/// Deliberately carries no speed or remaining-time values: per-download
/// throughput is never displayed. The one speed the app shows is the session
/// total published by the continued-processing observer.
class DownloadProgressData {
  const DownloadProgressData({
    required this.taskId,
    required this.progress,
    required this.status,
    this.totalSize = -1,
    this.completedPages,
    this.totalPages,
  });

  final String taskId;
  final double progress;
  final int totalSize;
  final int? completedPages;
  final int? totalPages;
  final TaskStatus status;
}
