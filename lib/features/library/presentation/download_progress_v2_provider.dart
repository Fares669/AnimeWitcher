import 'dart:collection';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/download_v2/download_v2_identity.dart';
import '../../../core/services/download_v2/download_v2_models.dart'
    show DownloadTransportSnapshot;
import '../../../core/services/download_v2/download_v2_provider.dart';
import '../../../core/utils/download_progress_data.dart' show DownloadProgressData;
import 'downloads_provider.dart';

final downloadProgressProvider = Provider<Map<String, DownloadProgressData>>((
  ref,
) {
  final downloadsAsync = ref.watch(downloadsProvider);
  final downloads = downloadsAsync.hasValue
      ? downloadsAsync.value ?? const <DownloadItem>[]
      : const <DownloadItem>[];
  // The projection already validates each ID below. Start the manager only
  // on the first valid row, without a separate pass over legacy downloads.
  late final manager = ref.read(downloadManagerV2Provider);
  final result = <String, DownloadProgressData>{};
  final trackingOwners = <String, String?>{};

  for (final item in downloads) {
    final logicalId = item.logicalId?.trim();
    if (logicalId == null || logicalId.isEmpty) continue;
    final observed = manager.snapshotFor(DownloadLogicalId(logicalId));
    final snapshot = observed?.taskId == item.id ? observed : null;
    result[logicalId] = item.progressViewFor(snapshot);

    // Temporary read-only compatibility for callers that have not yet moved
    // from tracking URL to logical identity. Never create an alias when two
    // logical variants share the same tracking URL; that would reintroduce the
    // collision this provider is intended to eliminate.
    final trackingAlias = item.trackingUrl.trim();
    if (trackingAlias.isNotEmpty) {
      if (!trackingOwners.containsKey(trackingAlias)) {
        trackingOwners[trackingAlias] = logicalId;
      } else if (trackingOwners[trackingAlias] != logicalId) {
        trackingOwners[trackingAlias] = null;
      }
    }
  }

  for (final entry in trackingOwners.entries) {
    final owner = entry.value;
    // A compatibility alias can never replace a primary ID. In particular,
    // later aliases still need to resolve against the original progress.
    if (owner == null || result.containsKey(entry.key)) continue;
    final data = result[owner];
    if (data != null) result[entry.key] = data;
  }

  // This freshly owned map is complete and never mutated after publication.
  // The native VM's unmodifiable factory would copy it before wrapping it
  // in the same read-only view. Keep the web factory's representation.
  return kIsWeb
      ? Map<String, DownloadProgressData>.unmodifiable(result)
      : UnmodifiableMapView<String, DownloadProgressData>(result);
});

/// V2 deliberately keeps package child transfers opaque. The existing progress
/// widget renders aggregate parent progress, so this compatibility projection
/// remains empty rather than exposing package-managed chunk identity.
final downloadChunkProgressProvider = Provider<Map<String, Map<String, double>>>(
  (_) => const <String, Map<String, double>>{},
);

/// Reads the latest in-memory transport snapshot for an active download row
/// without forcing [downloadsProvider] to rebuild on speed/ETA-only changes.
/// Returns `null` if [downloadManagerV2Provider] has not been initialized.
final downloadLiveSnapshotLookupProvider =
    Provider<
      DownloadTransportSnapshot? Function(String logicalId, String taskId)
    >(
      (ref) => (logicalId, taskId) {
        final trimmed = logicalId.trim();
        if (trimmed.isEmpty || !ref.read(downloadManagerV2Provider.exists)) {
          return null;
        }
        final observed = ref
            .read(downloadManagerV2Provider)
            .snapshotFor(DownloadLogicalId(trimmed));
        return observed?.taskId == taskId ? observed : null;
      },
    );
