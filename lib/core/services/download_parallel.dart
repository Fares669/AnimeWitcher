/// Available manual connection counts. Fresh work respects the configured
/// connection ceiling independently of range geometry.
const String kDownloadPartsSettingKey = 'download_parallel_parts';

/// Legacy persisted Auto value; not a selectable preference anymore.
const int kDownloadPartsAuto = 0;
const int kDownloadPartsDefault = 4;
const int kDownloadPartsMin = 1;
const int kDownloadPartsMax = 32;
const int kDownloadGlobalConnectionBudget = 32;

/// Preserve the selected width. Download Manager V2 applies its own
/// package/platform safety policy at the gateway boundary instead of mutating
/// the user's stored preference.
int effectiveDownloadPartsForPlatform({
  required int selectedParts,
  required bool isIOS,
}) {
  return selectedParts.clamp(kDownloadPartsMin, kDownloadPartsMax).toInt();
}

/// Parses the total length from an exact 0-0 Content-Range probe.
///
/// HTTP field values are case-insensitive for the unit token and commonly
/// contain optional whitespace. Wildcard totals are intentionally rejected
/// because they cannot safely size immutable multipart ranges.
int? parseRangeProbeTotalBytesV2(String? contentRange) {
  final value = contentRange?.trim();
  if (value == null || value.isEmpty) return null;
  final match = RegExp(
    r'^bytes\s+0\s*-\s*0\s*/\s*(\d+)\s*',
    caseSensitive: false,
  ).firstMatch(value);
  if (match == null || match.end != value.length) return null;
  final total = int.tryParse(match[1]!);
  return total != null && total > 0 ? total : null;
}

/// Gopeed lets an idle connection steal half of a slow connection's remaining
/// range. Legacy immutable checkpoint range constants are retained for compatibility.
/// Connection count stays capped at [kDownloadPartsMax].
/// Legacy checkpoint layouts remain readable; never repartition one on restore.
///
/// Keep the queued recovery map deliberately bounded. The old 1 MiB / 512-unit
/// policy created hundreds of short-lived DownloadTasks for a single episode,
/// amplifying manifest serialization, package database traffic and platform
/// channel callbacks enough to contend with Flutter's UI isolate. Four MiB
/// checkpoints still bound worst-case re-fetch after a process loss while a
/// 128-unit ceiling keeps coordinator cost proportional to a small work queue.
const int kDownloadWorkUnitsMax = 128;

/// Existing V2 manifests created before the performance fix may contain up to
/// 512 immutable ranges. New transfers never create that many, but restore must
/// continue accepting them so an upgrade cannot discard already-downloaded
/// checkpoint files.
const int kDownloadLegacyWorkUnitsMax = 512;
const int kDownloadCheckpointTargetBytes = 4 * 1024 * 1024;
const int kDownloadTailBalanceMinUnitBytes = 512 * 1024;

const List<int> kDownloadPartChoices = <int>[1, 2, 4, 8, 16, 32];

/// Largest immutable iOS range whose original URLSession callback can capture
/// a historical digest synchronously under the existing native proof budget.
/// Match DownloadNativeAssemblyCoordinator.transportDigestLimit. Do not raise
/// this limit until large-range historical proof is independently validated.
const int kDownloadIOSHistoricalRangeProofBytes = 8 * 1024 * 1024;

/// Frozen identity of the concrete native writer whose paused row may resume.
/// Origin generation stays fixed even if an unstarted sibling waits over
/// multiple user pauses; the coordinator binds it to its permitted successor.
typedef NativePausedRangeSourceV2 = ({int origin, String digest});

enum DownloadFreshRangeLayout {
  /// Retain the old bounded checkpoint plan for isolated legacy callers.
  checkpointed,

  /// One immutable part per configured connection within the synchronous
  /// source-proof bound. Wider slots require distinct positive proof first.
  connectionWidthWithinIOSProof,

  /// One immutable part per configured connection, including greater than the
  /// native historical digest limit. For a transport without that restriction,
  /// or an iOS enrollment acknowledged by the private snapshot writer.
  connectionWidth,
}

/// Legacy constant retained for callers; retry ownership lives in the engine.
const int kDownloadPartRetries = 0;

/// Gopeed expands 1, 2, 4, 8... and waits for the current batch's HTTP
/// responses before opening the next batch. This helper only describes those
/// batch sizes; [PersistentParallelDownload] owns the response-gated control.
List<int> downloadConnectionRampBatches(int parts) {
  var remaining = parts.clamp(0, kDownloadPartsMax).toInt();
  if (remaining == 0) return const <int>[];
  final batches = <int>[];
  var next = 1;
  while (remaining > 0) {
    final count = next < remaining ? next : remaining;
    batches.add(count);
    remaining -= count;
    next *= 2;
  }
  return batches;
}

/// Migrate the former Auto value and malformed values to a stable manual
/// default. Older non-power-of-two preferences round down, never increasing
/// their network width merely because the choices changed. Persisted *tasks*
/// keep their immutable original width/layout; this is only for preferences.
int normalizeDownloadPartPreference(Object? raw) {
  final int? value;
  if (raw is num) {
    if (!raw.isFinite ||
        raw < kDownloadPartsMin ||
        raw > kDownloadPartsMax ||
        raw != raw.roundToDouble()) {
      return kDownloadPartsDefault;
    }
    value = raw.toInt();
  } else {
    value = raw is String ? int.tryParse(raw.trim()) : null;
  }
  if (value == null || value < kDownloadPartsMin || value > kDownloadPartsMax) {
    return kDownloadPartsDefault;
  }
  return kDownloadPartChoices.lastWhere((width) => width <= value!);
}

int mangaChapterPageConnectionsFromPreference(int preference) =>
    normalizeDownloadPartPreference(preference);

/// Keep the manual width whenever the origin has proven byte-range support
/// and exposed a trustworthy size. Never attempt a multipart transfer when
/// either prerequisite is missing.
int selectAdaptiveDownloadParts({
  required int preference,
  required int totalBytes,
  required bool supportsRanges,
}) {
  if (!supportsRanges || totalBytes <= 0) return 1;
  return normalizeDownloadPartPreference(preference);
}

/// iOS V2 proves Range support itself before creating any immutable children,
/// so it still receives the chosen width when preliminary metadata is weak.
/// Non-iOS keeps the existing conservative preflight.
int selectV2DownloadParts({
  required int preference,
  required int totalBytes,
  required bool metadataSupportsRanges,
  required bool isIOS,
}) {
  if (isIOS) return normalizeDownloadPartPreference(preference);
  return selectAdaptiveDownloadParts(
    preference: preference,
    totalBytes: totalBytes,
    supportsRanges: metadataSupportsRanges,
  );
}

/// Select fresh immutable geometry once, before creating the manifest.
/// Restore never calls this selector and never repartitions existing children.
/// Integer division avoids computing ceil through a floating-point value.
int selectFreshDownloadWorkUnitCount({
  required int connections,
  required int totalBytes,
  required DownloadFreshRangeLayout layout,
}) {
  final width = connections.clamp(kDownloadPartsMin, kDownloadPartsMax).toInt();
  if (totalBytes <= 0) return width;
  final exact = totalBytes < width ? totalBytes : width;
  if (layout == DownloadFreshRangeLayout.connectionWidth ||
      (layout == DownloadFreshRangeLayout.connectionWidthWithinIOSProof &&
          (totalBytes ~/ exact + (totalBytes % exact == 0 ? 0 : 1)) <=
              kDownloadIOSHistoricalRangeProofBytes)) {
    return exact;
  }
  if (layout == DownloadFreshRangeLayout.connectionWidthWithinIOSProof) {
    // An ordinary whole-file fallback is a different transport, not a
    // single-child range plan. Its caller must choose it before any manifest.
    throw StateError('Large iOS range plan has not been qualified');
  }
  return selectDownloadWorkUnitCount(
    connections: connections,
    totalBytes: totalBytes,
  );
}

/// Historical bounded checkpoint geometry for explicit legacy callers.
///
/// This never raises the active connection ceiling. It only creates spare work
/// for a connection that finishes early. Extra units are used only when they
/// remain at least 512 KiB, matching Gopeed's minimum useful stolen range. For
/// tiny files we preserve the requested connection split instead of creating
/// even smaller extra ranges.
int selectDownloadWorkUnitCount({
  required int connections,
  required int totalBytes,
}) {
  final active = connections
      .clamp(kDownloadPartsMin, kDownloadPartsMax)
      .toInt();
  if (totalBytes <= 0) return active;
  if (totalBytes < active) return totalBytes;

  final tailTarget = (active * 2).clamp(active, kDownloadWorkUnitsMax).toInt();
  final checkpointTarget =
      ((totalBytes + kDownloadCheckpointTargetBytes - 1) ~/
              kDownloadCheckpointTargetBytes)
          .clamp(active, kDownloadWorkUnitsMax)
          .toInt();
  final desired = tailTarget > checkpointTarget ? tailTarget : checkpointTarget;

  // Never create sub-512 KiB work solely for checkpointing. Very small files
  // may still have smaller ranges when the user explicitly requests more
  // simultaneous connections than this size bound can provide.
  final sizeBound = totalBytes ~/ kDownloadTailBalanceMinUnitBytes;
  if (sizeBound < active) return active;
  return sizeBound < desired ? sizeBound : desired;
}

const String kLogicalDownloadGroup = 'downloads';
