import 'download_v2_identity.dart';

/// Current writer identity by logical record. Native telemetry repeats a few
/// parents in bursts; cache their first ordered match without mirroring the
/// complete durable inventory.
final class CurrentDownloadTaskOwners {
  static const _cachedOwnerLimit = 4;
  final _taskIds = <DownloadLogicalId, String>{};
  final _nativeOwners = <String, DownloadLogicalId>{};

  String? operator [](DownloadLogicalId logicalId) => _taskIds[logicalId];

  void operator []=(DownloadLogicalId logicalId, String taskId) {
    final previous = _taskIds[logicalId];
    if (previous == taskId) return;
    if (previous != null) _nativeOwners.remove(previous);
    _nativeOwners.remove(taskId);
    _taskIds[logicalId] = taskId;
  }

  String? remove(DownloadLogicalId logicalId) {
    final previous = _taskIds.remove(logicalId);
    if (previous != null) _nativeOwners.remove(previous);
    return previous;
  }

  DownloadLogicalId? ownerOf(String taskId) {
    final cached = _nativeOwners[taskId];
    if (cached != null) return cached;
    for (final entry in _taskIds.entries) {
      if (entry.value != taskId) continue;
      if (_nativeOwners.length >= _cachedOwnerLimit) {
        _nativeOwners.remove(_nativeOwners.keys.first);
      }
      return _nativeOwners[taskId] = entry.key;
    }
    return null;
  }
}
