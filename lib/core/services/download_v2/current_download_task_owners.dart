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

/// Reverse ownership for repeatedly looked-up opaque legacy package ids.
/// A null entry means the persisted alias has multiple owners, not that it
/// is absent. Modern task IDs are checked by their embedded identity alone.
final class LegacyDownloadTaskOwners {
  final _owners = <String, DownloadLogicalId?>{};

  bool canControl(DownloadLogicalId logicalId, String taskId) {
    final owner = _owners[taskId];
    return owner == logicalId || (owner == null && !_owners.containsKey(taskId));
  }

  void add(DownloadLogicalId logicalId, String taskId) {
    if (parseDownloadTaskIdentityV2(taskId) != null) return;
    if (_owners.containsKey(taskId)) {
      if (_owners[taskId] != logicalId) _owners[taskId] = null;
    } else {
      _owners[taskId] = logicalId;
    }
  }

  /// The canonical record table already reflects this removal/replacement.
  /// Only a formerly ambiguous alias needs to inspect that table again.
  void remove(
    String taskId,
    Iterable<(DownloadLogicalId, String)> Function() remainingRecords,
  ) {
    if (_owners.remove(taskId) != null) return;
    for (final (id, otherId) in remainingRecords()) {
      if (otherId != taskId) continue;
      add(id, taskId);
      if (_owners[taskId] == null) break;
    }
  }

  bool contains(String taskId) => _owners.containsKey(taskId);
}
