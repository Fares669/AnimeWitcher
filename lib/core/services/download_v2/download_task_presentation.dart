/// Minimal immutable presentation model for a download row.
///
/// Replaces transport-specific task objects outside `download_v2/`.
final class DownloadTaskPresentation {
  const DownloadTaskPresentation({
    required this.taskId,
    required this.url,
    this.filename = '',
    this.directory = '',
    this.metaData = '',
    this.chunks = 1,
  });

  final String taskId;
  final String url;
  final String filename;
  final String directory;
  final String metaData;
  final int chunks;
}
