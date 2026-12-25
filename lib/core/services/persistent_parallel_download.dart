import 'download_diagnostic_log.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' show Random, max;

import 'package:background_downloader/background_downloader.dart';
import 'package:path/path.dart' as p;

import 'download_connection_governor.dart';
import 'download_http_validator.dart';
import 'download_parallel.dart';
import 'download_retry_policy.dart';
import 'download_source_verification.dart';
import 'download_telemetry.dart';
import 'settled_range_store.dart';
import '../utils/download_file_digest.dart';
import '../utils/download_resume.dart';
import '../utils/local_file_io.dart';
import '../utils/parallel_assembly_writer.dart';

/// Child connections can report progress independently and in bursts. The
/// logical episode, Flutter UI and iOS continued-processing task all publish
/// one aggregate sample per second so they show the same bytes/speed/ETA.
const Duration kParallelProgressCoalesceDelay = Duration(seconds: 1);

/// Progress manifests are durable recovery checkpoints, not a telemetry bus.
/// Persist changes to recoverable disk bytes at a low cadence; exact
/// pause/cancel boundaries and the final all-parts-complete boundary still
/// persist synchronously. Individual child completions are already durable in
/// their part file + TaskRecord and are coalesced here so 5-16 workers cannot
/// create a serialized fsync backlog that starves the parent progress stream.
const Duration kParallelProgressPersistInterval = Duration(seconds: 2);

/// Keep a small reserve beyond the remaining staging allocation so assembly
/// does not consume the filesystem down to its last metadata blocks.
const int kParallelAssemblyStorageReserveBytes = 8 * 1024 * 1024;

// File.openRead uses 64 KiB blocks. Larger bounded reads cut asynchronous
// file operations during assembly without buffering a complete range.
const int _parallelAssemblyReadBytes = 256 * 1024;

// Small assemblies do not justify starting a separate copy worker.
const int _parallelAssemblyWorkerThresholdBytes = 16 * 1024 * 1024;

enum ParallelAssemblyFailureReason { insufficientStorage }

/// The bridge did not acknowledge the exclusive move. This is not permission
/// to overwrite an incumbent; inspect the owned ready marker first.
class DownloadPublicationNotAcknowledged extends FileSystemException {
  const DownloadPublicationNotAcknowledged(String path)
    : super('Native exclusive publication was not committed', path);
}

/// A proven fresh plan cannot use its negotiated range layout. This signal
/// alone does not authorize a second writer: the package gateway must also
/// verify that no previous task or checkpoint exists before starting a whole file.
final class FreshWholeFileRequiredV2 implements Exception {
  const FreshWholeFileRequiredV2(this.reason);
  final String reason;
}

/// A numbered file or its byte geometry contradicts an existing, qualified
/// native receipt. It is not a cache miss: size alone cannot restore credit.
class NativeAssemblyRangeConflict implements Exception {
  const NativeAssemblyRangeConflict();
}

/// A versioned native reply for a still-owned historical snapshot. This is
/// diagnostic work progress only, not downloaded/settled bytes or permission
/// to hand off the stage.
class NativeAssemblySnapshotPending implements Exception {
  const NativeAssemblySnapshotPending(this.stagedBytes, this.hashedBytes);
  final int stagedBytes, hashedBytes;
}
final class _SnapshotControlPending implements Exception {
  const _SnapshotControlPending();
}

// A missed callback/deadline is not positive evidence of conflicting bytes.
final class _IncrementalDeadline {
  const _IncrementalDeadline(this.digest, this.crossedBackground);
  final String? digest;
  final bool crossedBackground;
}

// Both exact byte copies matched but the shared stage was changing. This is
// only permission to retry the read-only proof, never a receipt or a digest
// that can authorize a Dart writer handoff.
final class _HistoricalStageChanging implements Exception {
  const _HistoricalStageChanging();
}

// No stable source hash was obtained. Unlike a historical stage retry this
// does not even carry evidence of matching bytes; retry the strict read-only
// proof without authorizing a writer, seal, or new transport attempt.
final class _HistoricalSourceChanging implements Exception {
  const _HistoricalSourceChanging();
}

class ParallelAssemblyFailure {
  const ParallelAssemblyFailure({
    required this.parentTaskId,
    required this.reason,
  });

  final String parentTaskId;
  final ParallelAssemblyFailureReason reason;
}

/// Durable multipart manifest schema. Version 1 was the older payload that
/// contained only `parts`. Version 2 added logical generation/expected byte
/// identity. Version 3 also pins the first strong ETag (or Last-Modified)
/// observed from a validated child response, so later/relaunched ranges
/// cannot silently assemble bytes from a different resource generation.
/// Version 4 also persists whether a child must bypass old native resumeData
/// after its parent source URL was refreshed. Version 5 adds exact per-part
/// durable byte counters. Version 6 also persists the complete logical parent
/// task descriptor so a manifest can participate in startup inventory even if
/// executor/JobStore projections were lost. Version 7 adds a hashed private
/// ready-to-publish checkpoint for exclusive final-file crash recovery.
/// Floating-point progress remains
/// presentation/history only and is never recovery byte authority.
// V8 adds a random, episode-owned settled backing store and per-slot digests.
// V9 prevents older coordinators from writing an actively native-owned store
// or ignoring the digest of a not-yet-packed fallback extent.
// V10 is reserved for authenticated wide-snapshot ownership or its sealed
// origin-proof handoff. V9 readers must leave these slots in place, not
// publish a same-length numbered file while ignoring the stronger proof.
// V11 fences durable wide receipt quarantine before any completion credit.
// A V10 reader cannot reinterpret pending source bytes by length or retry the
// quarantined writer after the numbered file disappears.
const int _wideNativeReceiptFenceSchema = 11;
const int kParallelManifestSchemaVersion = _wideNativeReceiptFenceSchema;
const int _wideNativeManifestSchema = 10;
// This durable nonpositive quarantine marker is never sent to native. Older
// V11 readers already reject a nonpositive retained-prefix constraint.
const int _contradictoryWideNativePrefix = -1;
const int _nativeManifestSchema = 9;
const int _settledManifestSchema = 8;

bool _compatibleAssemblyHeader(Map<String, dynamic> snapshot, int schema) {
  final id = snapshot['nativeAssemblyId'];
  final cleanup = snapshot['incrementalCleanupId'];
  bool valid(Object? token) => token is String && token.length == 32 &&
      _settledDiscoveryStoreId.hasMatch(token);
  if (cleanup != null && !valid(cleanup)) return false;
  final active = snapshot['nativeIncrementalAssembly'] == true;
  final wide = snapshot['nativeLargeSnapshotAssembly'] == true;
  final sealedWide = snapshot['requireWideOriginProof'] == true;
  if (wide && (!active || sealedWide) ||
      sealedWide && (active || !valid(cleanup) || id != null)) {
    return false;
  }
  if ((schema >= _wideNativeManifestSchema) != (wide || sealedWide)) {
    return false;
  }
  if (active) {
    return schema >= _nativeManifestSchema && valid(id) && cleanup == null &&
        (snapshot['settledStoreId'] == null || snapshot['settledStoreId'] == id) &&
        snapshot['readyToPublish'] == null;
  }
  return schema < _nativeManifestSchema || (valid(cleanup) && id == null);
}

// For wider manifests, encode directly into UTF-8 chunks instead of creating
// an entire JSON String and then a second byte representation for the file.
final _wideParallelCheckpointEncoder = JsonUtf8Encoder(null, null, 8 * 1024);

typedef ParallelManifestFileResolver = Future<File> Function(DownloadTask task);

class ParallelManifestRecoveryEvidence {
  const ParallelManifestRecoveryEvidence({
    required this.manifestFile,
    required this.schemaVersion,
    required this.generation,
    required this.parentTaskId,
    required this.parentTask,
    required this.childTasks,
    required this.expectedBytes,
    required this.durableBytes,
    required this.checkpointSequence,
  });

  final File manifestFile;
  final int schemaVersion;
  final int generation;
  final String parentTaskId;
  final ParallelDownloadTask? parentTask;
  final List<DownloadTask> childTasks;
  final int expectedBytes;
  final int durableBytes;
  final int checkpointSequence;
}

class _DiscoveredParallelManifestCandidate {
  const _DiscoveredParallelManifestCandidate({
    required this.evidence,
    required this.modifiedMillis,
    required this.isTemp,
    required this.packedRanges,
    required this.packedStore,
  });

  final ParallelManifestRecoveryEvidence evidence;
  final int modifiedMillis;
  final bool isTemp;
  final List<({int offset, int length, String digest})> packedRanges;
  final File? packedStore;
  bool get requiresPackedVerification =>
      packedStore != null && packedRanges.isNotEmpty;

  Future<ParallelManifestRecoveryEvidence> verifiedEvidence() async {
    final store = packedStore;
    if (store == null || packedRanges.isEmpty) return evidence;
    var durableBytes = evidence.durableBytes;
    try {
      final valid = await verifySettledRanges(store: store, ranges: packedRanges);
      for (var index = 0; index < valid.length; index++) {
        if (valid[index]) durableBytes += packedRanges[index].length;
      }
    } on FileSystemException {
      // A missing/torn range is not byte authority. Keep its parent visible
      // so restore can reconcile it, without crediting bytes from JSON alone.
      return evidence;
    }

    return ParallelManifestRecoveryEvidence(
      manifestFile: evidence.manifestFile,
      schemaVersion: evidence.schemaVersion,
      generation: evidence.generation,
      parentTaskId: evidence.parentTaskId,
      parentTask: evidence.parentTask,
      childTasks: evidence.childTasks,
      expectedBytes: evidence.expectedBytes,
      durableBytes: durableBytes,
      checkpointSequence: evidence.checkpointSequence,
    );
  }
}

final _settledDiscoveryStoreId = RegExp(r'^[0-9a-f]{32}$');
final _settledDiscoveryDigest = RegExp(r'^[0-9a-f]{64}$');

/// Enumerates durable multipart checkpoints below explicitly trusted roots.
///
/// Discovery never infers logical identity from a filename. Schema-v6
/// manifests can carry a verified parent task descriptor; older manifests
/// remain visible as unresolved evidence so startup can avoid silently
/// discarding their children without fabricating a parent.
Future<List<ParallelManifestRecoveryEvidence>>
discoverParallelManifestRecoveryEvidence(
  Iterable<Directory> roots, {
  ParallelManifestFileResolver? manifestFileResolver,
  String? exactParentTaskId,
}) async {
  final candidates = await _discoverParallelManifestCandidates(
    roots,
    manifestFileResolver: manifestFileResolver,
    exactParentTaskId: exactParentTaskId,
  );
  final result = <ParallelManifestRecoveryEvidence>[
    for (final candidate in candidates) await candidate.verifiedEvidence(),
  ];
  result.sort(_compareParallelRecoveryEvidence);
  return result;
}

int _compareParallelRecoveryEvidence(
  ParallelManifestRecoveryEvidence a,
  ParallelManifestRecoveryEvidence b,
) {
  final byId = a.parentTaskId.compareTo(b.parentTaskId);
  if (byId != 0) return byId;
  return a.manifestFile.path.compareTo(b.manifestFile.path);
}

/// Rebuild missing package projections after recovery metadata is validated.
/// An existing package row needs no speculative byte verification here: the
/// coordinator still verifies independently when restoring a writable session.
Future<void> restoreMissingParallelManifestTaskRecords(
  Iterable<Directory> roots, {
  required String group,
  required Future<TaskRecord?> Function(String) recordForId,
  required Future<void> Function(TaskRecord) saveRecord,
  ParallelManifestFileResolver? manifestFileResolver,
  String? exactParentTaskId,
}) async {
  final candidates = await _discoverParallelManifestCandidates(
    roots,
    manifestFileResolver: manifestFileResolver,
    exactParentTaskId: exactParentTaskId,
  );
  candidates.sort(
    (a, b) => _compareParallelRecoveryEvidence(a.evidence, b.evidence),
  );
  for (final candidate in candidates) {
    final parent = candidate.evidence.parentTask;
    if (parent == null ||
        parent.group != group ||
        (exactParentTaskId != null && parent.taskId != exactParentTaskId)) {
      continue;
    }
    final needsProof = candidate.requiresPackedVerification;
    if (needsProof && await recordForId(parent.taskId) != null) continue;
    final checkpoint = needsProof
        ? await candidate.verifiedEvidence()
        : candidate.evidence;
    // A package callback can install a row while the file worker is running.
    // The verified bytes can only back a missing projection.
    if (await recordForId(parent.taskId) != null) continue;
    await saveRecord(
      TaskRecord(
        parent,
        TaskStatus.paused,
        checkpoint.durableBytes / checkpoint.expectedBytes,
        checkpoint.expectedBytes,
      ),
    );
  }
}

Future<List<_DiscoveredParallelManifestCandidate>>
_discoverParallelManifestCandidates(
  Iterable<Directory> roots, {
  ParallelManifestFileResolver? manifestFileResolver,
  String? exactParentTaskId,
}) async {
  final grouped = <String, List<_DiscoveredParallelManifestCandidate>>{};

  for (final root in roots) {
    try {
      final files = await _manifestFilesForDiscovery(root.path, exactParentTaskId);
      for (final entity in files) {
        final isTemp = entity.path.endsWith('.tmp');
        final canonicalPath = p.normalize(
          isTemp
              ? entity.path.substring(0, entity.path.length - 4)
              : entity.path,
        );

        try {
          // The directory listing is a hint, not permission to follow a leaf
          // replaced by a link while this isolate was processing another row.
          final snapshot = await _readParallelManifest(entity, exactParentTaskId);
          if (snapshot == null) continue;
          final schemaVersion =
              (snapshot['schemaVersion'] as num?)?.toInt() ?? 1;
          if (schemaVersion < 1 ||
              schemaVersion > kParallelManifestSchemaVersion ||
              !_compatibleAssemblyHeader(snapshot, schemaVersion)) {
            continue;
          }
          final generation = (snapshot['generation'] as num?)?.toInt() ?? 0;
          if (generation < 0) continue;
          final parentTaskId =
              snapshot['parentTaskId']?.toString().trim() ?? '';
          if (parentTaskId.isEmpty) continue;
          final checkpointSequence =
              (snapshot['checkpointSequence'] as num?)?.toInt() ?? 0;
          if (checkpointSequence < 0) continue;
          final rawParts = snapshot['parts'];
          if (rawParts is! List ||
              rawParts.isEmpty ||
              rawParts.length > kDownloadLegacyWorkUnitsMax)
            continue;

          ParallelDownloadTask? parentTask;
          final rawParent = snapshot['parentTask'];
          if (schemaVersion >= 6) {
            if (rawParent is! Map) continue;
            final restored = Task.createFromJson(
              Map<String, dynamic>.from(rawParent),
            );
            if (restored is! ParallelDownloadTask ||
                restored.taskId != parentTaskId)
              continue;
            final legacyManifest = p.normalize(
              '${await restored.filePath()}.parts/manifest.json',
            );
            final privateManifest = manifestFileResolver == null
                ? null
                : p.normalize((await manifestFileResolver(restored)).path);
            if (canonicalPath != legacyManifest &&
                canonicalPath != privateManifest)
              continue;
            parentTask = restored;
          }
          final ownedPartsDirectory = parentTask == null
              ? p.normalize(p.dirname(canonicalPath))
              : p.normalize('${await parentTask.filePath()}.parts');
          final storeId = snapshot['settledStoreId'];
          final packedStore =
              schemaVersion >= 8 &&
                  storeId is String &&
                  storeId.length == 32 &&
                  _settledDiscoveryStoreId.hasMatch(storeId)
              ? File(p.join(ownedPartsDirectory, '.settled-$storeId.stage'))
              : null;
          final childTasks = <DownloadTask>[];
          final packedRanges = <({int offset, int length, String digest})>[];
          final childIds = <String>{};
          final childPaths = <String>{};
          var layoutValid = true;
          var nextByte = 0;
          var calculatedBytes = 0;
          var durableBytes = 0;
          for (final rawPart in rawParts) {
            if (rawPart is! Map) {
              layoutValid = false;
              break;
            }
            final part = Map<String, dynamic>.from(rawPart);
            final from = (part['from'] as num?)?.toInt();
            final to = (part['to'] as num?)?.toInt();
            final rawTask = part['task'];
            if (from == null ||
                to == null ||
                from != nextByte ||
                to < from ||
                rawTask is! Map) {
              layoutValid = false;
              break;
            }
            final restored = Task.createFromJson(
              Map<String, dynamic>.from(rawTask),
            );
            if (restored is! DownloadTask ||
                !restored.taskId.startsWith('$parentTaskId.part.')) {
              layoutValid = false;
              break;
            }
            final childPath = p.normalize(await restored.filePath());
            if (!p.equals(p.dirname(childPath), ownedPartsDirectory) ||
                !childIds.add(restored.taskId) ||
                !childPaths.add(childPath) ||
                (packedStore != null && p.equals(childPath, packedStore.path))) {
              layoutValid = false;
              break;
            }
            final size = to - from + 1;
            final savedDurable = (part['durableBytes'] as num?)?.toInt();
            final complete = part['complete'] == true;
            if (part['pendingWideNativeReceipt'] != null &&
                (schemaVersion < _wideNativeReceiptFenceSchema || snapshot['nativeLargeSnapshotAssembly'] != true ||
                    complete || size <= kDownloadIOSHistoricalRangeProofBytes)) {
              layoutValid = false;
              break;
            }
            if (savedDurable != null &&
                (savedDurable < 0 || savedDurable > size)) {
              layoutValid = false;
              break;
            }
            if (schemaVersion >= 8 && part.containsKey('settledDigest')) {
              final digest = part['settledDigest'];
              if (packedStore != null &&
                  complete &&
                  digest is String &&
                  digest.length == 64 &&
                  _settledDiscoveryDigest.hasMatch(digest)) {
                packedRanges.add((offset: from, length: size, digest: digest));
              }
            } else {
              final unprovedWide = snapshot['nativeLargeSnapshotAssembly'] == true &&
                  size > kDownloadIOSHistoricalRangeProofBytes &&
                  (complete || savedDurable == size);
              if (!unprovedWide) durableBytes += complete ? size : (savedDurable ?? 0);
            }
            childTasks.add(restored);
            calculatedBytes += size;
            nextByte = to + 1;
          }
          if (!layoutValid || childTasks.isEmpty || calculatedBytes <= 0) {
            continue;
          }

          final declaredBytes =
              (snapshot['totalBytes'] as num?)?.toInt() ??
              (snapshot['expectedBytes'] as num?)?.toInt() ??
              -1;
          if (declaredBytes > 0 && declaredBytes != calculatedBytes) {
            continue;
          }
          final expectedBytes = declaredBytes > 0
              ? declaredBytes
              : calculatedBytes;

          final stat = await localStat(entity);
          final evidence = ParallelManifestRecoveryEvidence(
            manifestFile: File(canonicalPath),
            schemaVersion: schemaVersion,
            generation: generation,
            parentTaskId: parentTaskId,
            parentTask: parentTask,
            childTasks: List<DownloadTask>.unmodifiable(childTasks),
            expectedBytes: expectedBytes,
            durableBytes: durableBytes.clamp(0, expectedBytes),
            checkpointSequence: checkpointSequence,
          );
          grouped
              .putIfAbsent(
                parentTask == null ? canonicalPath : 'parent:$parentTaskId',
                () => <_DiscoveredParallelManifestCandidate>[],
              )
              .add(
                _DiscoveredParallelManifestCandidate(
                  evidence: evidence,
                  modifiedMillis: stat.modified.millisecondsSinceEpoch,
                  isTemp: isTemp,
                  packedRanges: packedRanges,
                  packedStore: packedStore,
                ),
              );
        } catch (_) {
          // Torn/corrupt checkpoints never become recovery authority.
        }
      }
    } catch (_) {
      // One inaccessible trusted root must not block other roots.
    }
  }

  final result = <_DiscoveredParallelManifestCandidate>[];
  for (final candidates in grouped.values) {
    candidates.sort((a, b) {
      final bySequence = b.evidence.checkpointSequence.compareTo(
        a.evidence.checkpointSequence,
      );
      if (bySequence != 0) return bySequence;
      final byModified = b.modifiedMillis.compareTo(a.modifiedMillis);
      if (byModified != 0) return byModified;
      if (a.isTemp == b.isTemp) return 0;
      return a.isTemp ? -1 : 1;
    });
    result.add(candidates.first);
  }
  // The full inventory verifies candidates in discovery order as before.
  return result;
}

// A cold attach often has one missing package row among many episodes. Keep
// unrelated directory entries, file I/O and JSON decoding on one short-lived
// worker instead of starting one isolate per unrelated checkpoint. For small
// directories there is nothing to amortize: return the candidates directly.
// This is only a prefilter. A matching candidate is reopened, and its identity,
// exact paths, generation and byte ownership are checked as usual.
Future<List<File>> _manifestFilesForDiscovery(String root, String? taskId) =>
    runLocalFileIo(() {
      if (FileSystemEntity.typeSync(root, followLinks: false) !=
          FileSystemEntityType.directory) return <File>[];
      List<FileSystemEntity> entries;
      try {
        entries = Directory(root).listSync(recursive: true, followLinks: false);
      } on FileSystemException catch (error) {
        // Another episode can remove its now-empty .parts directory between
        // directory reads. Retry a vanished child once, still without following
        // links, rather than losing all other live checkpoints in this root.
        final code = error.osError?.errorCode;
        if ((code != 2 && code != 3) ||
            FileSystemEntity.typeSync(root, followLinks: false) !=
                FileSystemEntityType.directory) rethrow;
        entries = Directory(root).listSync(recursive: true, followLinks: false);
      }
      final files = entries
          .whereType<File>()
          .where((entry) {
            final name = p.basename(entry.path);
            return name == 'manifest.json' || name == 'manifest.json.tmp';
          })
          .toList();
      if (taskId == null || files.length < 8) return files;
      return files.where((file) {
        try {
          return _regularParallelManifest(file, taskId) != null;
        } catch (_) {
          // One torn, unreadable or malformed neighbor must not hide a match.
          return false;
        }
      }).toList();
    });

// A point lookup still examines the checkpoint header under every trusted
// root; neither the path nor the parent id alone grants recovery authority.
// Keep unrelated descriptor maps on the file worker, and run every existing
// ownership, child extent and sequence check on the matching manifest(s).
Future<Map<String, dynamic>?> _readParallelManifest(File file, String? taskId) =>
    runLocalFileIo(() => _regularParallelManifest(file, taskId));

Map<String, dynamic>? _regularParallelManifest(File file, String? taskId) {
  if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
      FileSystemEntityType.file) return null;
  final decoded = jsonDecode(file.readAsStringSync());
  if (decoded is! Map<String, dynamic>) return null;
  if (taskId != null && decoded['parentTaskId']?.toString().trim() != taskId) {
    return null;
  }
  return decoded;
}

/// Validate response metadata from a native multipart child. A full HTTP
/// 200 is safe only when this child already represents the entire resource;
/// multi-part ignored-Range responses are handled by the full-body fallback.
/// For HTTP 206 the final byte and total resource size must match the
/// immutable manifest Range. The response start may be inside the Range
/// because URLSession resumeData can restart from an already durable prefix.
bool downloadPartResponseMatchesRequestedRange({
  required int from,
  required int to,
  required int resourceSize,
  required int? statusCode,
  required Map<String, String>? responseHeaders,
}) {
  // Older platform/plugin updates did not always expose final response
  // metadata. Preserve compatibility there; current background_downloader
  // supplies response headers/status for successful final states.
  if (statusCode == null && responseHeaders == null) return true;
  if (statusCode == 200) return from == 0 && to == resourceSize - 1;
  if (statusCode != 206 || responseHeaders == null) return false;

  String? contentRange;
  for (final entry in responseHeaders.entries) {
    if (entry.key.toLowerCase() == 'content-range') {
      contentRange = entry.value.trim().toLowerCase();
      break;
    }
  }
  final match = RegExp(r'^bytes\s+(\d+)\s*-\s*(\d+)\s*/\s*(\d+|\*)$')
      .firstMatch(contentRange ?? '');
  if (match == null) return false;
  final responseStart = int.parse(match[1]!);
  final responseEnd = int.parse(match[2]!);
  final totalStr = match[3]!;
  final responseSize = totalStr == '*' ? resourceSize : int.tryParse(totalStr);
  return responseStart >= from &&
      responseStart <= to &&
      responseEnd == to &&
      responseSize == resourceSize;
}

/// background_downloader deliberately keeps a child just below 1.0 until its
/// final status callback is delivered. This is a completion sentinel, not a
/// byte-accurate 99.9% sample. It may drive recovery, but it must never be
/// credited to the logical episode until exact bytes or a normal progress
/// sample prove what is actually durable.
const double kParallelNativeCompletionSentinel = 0.999;

/// A native URLSession child can remain listed as live even after it has stopped
/// delivering bytes. Near the tail this used to reserve the final connection
/// forever because reconcile trusted native ownership unconditionally. Give a
/// genuinely finishing worker enough time, then settle/recover that one range.
const Duration kParallelTailStallDelay = Duration(seconds: 20);

/// Persist host throughput samples at a low cadence so the next episode can
/// reuse a proven connection ceiling without writing Hive on every callback.
const Duration kParallelHostProfileSampleInterval = Duration(seconds: 5);

/// iOS URLSession can keep writing/finalizing a child Range while its Dart
/// progress/status callbacks are delayed or lost. Poll only visible final part
/// paths as a fallback so durable bytes can wake the logical parent, advance
/// slow-start and update the UI without restarting any Range.
const Duration kParallelDiskProgressPollInterval = Duration(seconds: 1);

/// Deadline for an accepted multipart enqueue to prove native ownership.
/// Expiry never guesses that ownership ended: the coordinator first queries
/// runtime liveness and visible durable bytes, and keeps the lease while
/// ownership is unknown.
const Duration kParallelPendingStartLeaseDelay = Duration(seconds: 5);

const Duration kNativeMultipartClaimOfferLease = Duration(minutes: 15);

/// Native admission definitively declined this request before granting ownership
/// or starting transport. An ambiguous/lost response must not use this signal.
final class NativeRangeCapacityDeferred implements Exception {
  const NativeRangeCapacityDeferred();
}

class NativeParallelBackgroundCandidate {
  const NativeParallelBackgroundCandidate({
    required this.task,
    required this.generation,
    required this.claimId,
    required this.claimLease,
  });

  final DownloadTask task;
  final int generation;
  final String claimId;
  final Duration claimLease;
}

class NativeParallelBackgroundPlan {
  const NativeParallelBackgroundPlan({
    required this.parentTaskId,
    required this.maxConcurrent,
    required this.parentCapacity,
    required this.globalCapacity,
    required this.candidates,
  });

  final String parentTaskId;
  final int maxConcurrent;
  final int parentCapacity;
  final int globalCapacity;
  final List<NativeParallelBackgroundCandidate> candidates;
}

/// Native DownloadTasks transfer the parts; this coordinator persists their
/// identity before starting them. A process restart must not create new parts
/// or ask the plugin to resume an already completed part.
///
/// Fresh sessions use Gopeed-style slow start: 1, 2, 4, 8... connections. A
/// batch is not expanded until every child in that batch has actually reached
/// running/progress (or completed). If a batch hits rate limiting, server
/// overload, or a retryable connection failure, growth is stopped and the
/// episode falls back to the last healthy connection level instead of forcing
/// the requested 16 connections.
class PersistentParallelDownload {
  PersistentParallelDownload({
    this.diagnosticLog,
    this.diagnosticEvent,
    this.shouldRecordChildDiagnostics,
    required this.startPart,
    required this.pausePart,
    required this.cancelParts,
    required this.saveRecord,
    required this.recordForId,
    required this.onUpdate,
    required this.onPartProgress,
    this.livePartIds,
    this.shouldRecoverFailedStart,
    this.acceptNativeTaskUpdate,
    this.failureMetadataResolver,
    this.onSourceRefreshNeeded,
    this.verifyPartSource,
    this.verifyPartSourceDigest,
    this.cancelPartSourceVerification,
    this.shouldDrainPartOnPause,
    this.onPausedDrainSettled,
    this.recoveryDelay = const Duration(seconds: 1),
    this.sourceVerificationRetryDelay = const Duration(seconds: 2),
    this.tailStallDelay = kParallelTailStallDelay,
    this.diskProgressPollInterval = kParallelDiskProgressPollInterval,
    this.pendingStartLeaseDelay = kParallelPendingStartLeaseDelay,
    this.maxActiveConnections = kDownloadGlobalConnectionBudget,
    this.freshRangeLayout = DownloadFreshRangeLayout.checkpointed,
    this.onHostPressure,
    this.onHostSample,
    this.availableStorageBytes,
    this.onAssemblyFailure,
    this.progressiveSettledRangeAssembly = false,
    this.reclaimSettledRangeFiles = false,
    this.nativeAssemblyBackgrounded,
    this.beginIncrementalNativeAssembly,
    this.beginLargeRangeSnapshotAssembly,
    this.commitNativeAssemblyRange,
    this.sealIncrementalNativeAssembly,
    this.beginNativeAssembly,
    this.claimNativeAssembly,
    this.retireNativeAssembly,
    this.manifestFileResolver,
    this.promoteFile,
    this.assemblyStorageReserveBytes = kParallelAssemblyStorageReserveBytes,
  });

  final DownloadDiagnosticLog? diagnosticLog;
  final void Function(String event, Map<String, Object?> fields)?
  diagnosticEvent;
  /// Dynamic switch for expensive child status diagnostics only.
  /// A directly supplied legacy diagnostic log always receives events.
  final bool Function()? shouldRecordChildDiagnostics;
  final Future<bool> Function(DownloadTask task, double progress, int size)
  startPart;
  final Future<void> Function(DownloadTask task) pausePart;
  final Future<void> Function(List<String> ids) cancelParts;
  final Future<void> Function(TaskRecord record) saveRecord;
  final Future<TaskRecord?> Function(String id) recordForId;
  final void Function(TaskUpdate update) onUpdate;
  final void Function(String parent, String child, double progress)
  onPartProgress;
  final int maxActiveConnections;
  final DownloadFreshRangeLayout freshRangeLayout;
  final Future<Set<String>> Function()? livePartIds;
  final bool Function(String childTaskId)? shouldRecoverFailedStart;
  /// Optional native concrete execution fence. Evaluate inside the owning
  /// session's FIFO, after any earlier control ACK changed its token.
  final bool Function(Task task)? acceptNativeTaskUpdate;
  final Future<TaskStatusUpdate> Function(TaskStatusUpdate update)?
  failureMetadataResolver;
  final void Function(String parentTaskId)? onSourceRefreshNeeded;
  final Future<({bool matches, String? validator})> Function(
    DownloadTask task,
    File file,
    int bytes,
    int resourceSize,
  )?
  verifyPartSource;
  final Future<({bool matches, String? validator})> Function(
    DownloadTask task, File file, int bytes, int totalBytes, void Function(String) onDigest,
  )? verifyPartSourceDigest;
  final void Function(String childTaskId)? cancelPartSourceVerification;

  /// Whether this launched child must avoid transport pause and finish its
  /// current immutable Range into a durable file instead. Used on iOS where
  /// URLSession cancelByProducingResumeData can cancel a task and still return
  /// no resume data. The policy is consulted only when pause() explicitly asks
  /// to preserve live parts.
  final bool Function(DownloadTask task)? shouldDrainPartOnPause;
  final void Function(String parentTaskId)? onPausedDrainSettled;
  final Duration recoveryDelay;
  final Duration sourceVerificationRetryDelay;
  final Duration tailStallDelay;
  final Duration diskProgressPollInterval;
  final Duration pendingStartLeaseDelay;
  final void Function(String url, int fallbackCeiling)? onHostPressure;
  final void Function(String url, int activeConnections, double bytesPerSecond)?
  onHostSample;

  /// Returns free bytes on the volume containing [path]. Null means the host
  /// could not answer, in which case allocation errors remain the safety net.
  final Future<int?> Function(String path)? availableStorageBytes;
  final void Function(ParallelAssemblyFailure failure)? onAssemblyFailure;
  // The iOS gateway owns this choice; other package transports are untouched.
  final bool progressiveSettledRangeAssembly;
  final bool reclaimSettledRangeFiles;
  final bool Function()? nativeAssemblyBackgrounded;
  final Future<bool> Function(Map<String, Object> request)? beginIncrementalNativeAssembly;
  /// Positively enroll this exact ID/volume in the versioned historical COW
  /// protocol BEFORE selecting large immutable ranges. Never used on restore.
  final Future<bool> Function(Map<String, Object> request)? beginLargeRangeSnapshotAssembly;
  final Future<String?> Function(Map<String, Object> request)? commitNativeAssemblyRange;
  final Future<bool> Function(Map<String, Object> request)? sealIncrementalNativeAssembly;
  final Future<bool> Function(Map<String, Object> request)? beginNativeAssembly;
  /// iOS only. Native never mutates our journal, original ranges or final
  /// target. A claim transfers a sealed, private copy without replacing any
  /// entry. A missing/partial copy is an ordinary cache miss, not success.
  final Future<List<String>?> Function(Map<String, Object> request)?
      claimNativeAssembly;
  final Future<void> Function(Map<String, Object> request)? retireNativeAssembly;

  final int assemblyStorageReserveBytes;
  final ParallelManifestFileResolver? manifestFileResolver;
  final Future<bool> Function(File source, File target, int expectedBytes)?
  promoteFile;
  final Set<String> _unresolvedCheckpointIds = <String>{};

  final Map<String, _ParallelSession> _sessions = {};
  final Map<String, _ParallelSession> _children = {};
  final Set<String> _activeConnectionIds = {};
  final Map<_PartSourceVerification, _ParallelSession>
  _verificationConnections = {};
  Completer<void> _connectionsChanged = Completer<void>();
  final Map<String, ({int generation, DateTime expiresAt, String claimId})>
  _nativeClaimOffers = {};
  int _nativeForegroundEpoch = 0;
  bool _nativeOffersBlockedPump = false;
  final _admissionsInFlight = <String>{};
  int _nativeCapacityRevision = 0;
  Timer? _nativeCapacityTimer;
  int _nativeCapacityRetrySeconds = 1;
  final DownloadConnectionGovernor _connectionGovernor =
      DownloadConnectionGovernor();
  final DownloadTelemetryEstimator _speedTelemetry =
      DownloadTelemetryEstimator();
  Future<void>? _pumpFuture;
  bool _disposed = false;

  bool isActive(String id) => !_disposed && (_sessions[id]?.active ?? false);

  bool canStartPart(String childTaskId) {
    final session = _children[childTaskId];
    return !_disposed && session != null && session.active &&
        !session.pauseRequested && !session.deleted &&
        session.partsByTaskId[childTaskId]?.pendingWideNativeReceipt == null;
  }

  /// Foreground admission can grow to the adaptive ceiling; background refill
  /// may only replace already-proven width. Neither can exceed the global cap.
  ({int parentCapacity, int globalCapacity})? nativeRangeCapacityForPart(
    String childTaskId,
  ) {
    final session = _children[childTaskId];
    final part = session?.partsByTaskId[childTaskId];
    if (session == null || part == null || !canStartPart(childTaskId) ||
        !_admissionsInFlight.contains(childTaskId) ||
        !_ownsActiveConnection(part) || part.attemptGeneration <= 0) {
      return null;
    }
    return (
      parentCapacity: session.connectionCeiling.clamp(1, _connectionBudget),
      globalCapacity: _connectionBudget,
    );
  }

  bool hasLiveConnections(String id) {
    final session = _sessions[id];
    return session != null && _activeConnectionsForSession(session) > 0;
  }

  /// Number of native writers currently reserved/owned by one parent session.
  /// This is transient telemetry only and is never persisted as resume state.
  int? activeConnectionCountFor(String id) {
    final session = _sessions[id];
    return session == null ? null : _activeConnectionsForSession(session);
  }

  void _recordDiagnostic(
    String event, [
    Map<String, Object?> fields = const {},
  ]) {
    diagnosticLog?.record(event, fields);
    diagnosticEvent?.call(event, fields);
  }

  bool get _recordsChildDiagnostics =>
      diagnosticLog != null ||
      (diagnosticEvent != null && (shouldRecordChildDiagnostics?.call() ?? true));

  void _recordSessionAnomaly(
    _ParallelSession session,
    String anomaly,
    Map<String, Object?> fields,
  ) {
    if (!session.activeDiagnosticAnomalies.add(anomaly)) return;
    _recordDiagnostic('parallel.anomaly', <String, Object?>{
      'taskId': session.task.taskId,
      'anomaly': anomaly,
      ...fields,
    });
  }

  void _clearSessionAnomaly(_ParallelSession session, String anomaly) {
    session.activeDiagnosticAnomalies.remove(anomaly);
  }

  /// Byte-credible live aggregate for presentation/telemetry.
  /// This may include bytes still owned by a native temporary file.
  double? progressFor(String id) => _sessions[id]?.progress;

  /// Recoverable aggregate proven by completed/visible immutable Range bytes.
  /// V2 uses this value across pause/relaunch boundaries so native temp bytes
  /// can never appear as resumable progress.
  double? durableProgressFor(String id) => _sessions[id]?.durableProgress;

  /// Exact recoverable bytes proven by the current multipart manifest/disk.
  int? durableBytesFor(String id) => _sessions[id]?.creditedBytes;

  /// Rehydrate the last actual transfer sample for a paused child only after
  /// validating its exact package-owned checkpoint. This display value is
  /// never disk credit, source authority, or a requested network offset.
  Future<int?> restoredTransferSample(String parentId,
      Future<Set<String>> Function(Map<DownloadTask, NativePausedRangeSourceV2>) verify) async {
    final session = _sessions[parentId];
    if (session == null) return null;
    final receipts = <DownloadTask, NativePausedRangeSourceV2>{};
    final samples = <String, int>{};
    for (final part in session.parts) {
      if (part.complete || part.launched) continue;
      final digest = nativePausePredecessorFor(part.task);
      final sample = (part.credibleProgress * part.size).round() - part.durableBytes;
      if (digest == null || sample <= 0) continue;
      receipts[part.task] = digest;
      samples[part.task.taskId] = sample;
    }
    if (receipts.isEmpty) return null;
    final ids = await verify(receipts);
    if (_disposed || !identical(_sessions[parentId], session) || session.deleted) return null;
    var total = session.creditedBytes;
    for (final entry in receipts.entries) {
      if (ids.contains(entry.key.taskId) &&
          nativePausePredecessorFor(entry.key) == entry.value) {
        total += samples[entry.key.taskId]!;
      }
    }
    return total.clamp(0, session.size);
  }

  /// Fresh, generation-fenced Range children that iOS may start directly on
  /// the already-running background URLSession while Dart is suspended. The
  /// native cap is the session's *currently proven* active width, never the
  /// configured ceiling, so moving to background cannot bypass slow-start or
  /// the host governor. Only zero-byte children are exported: URLSession resume
  /// blobs and source-refresh validation remain owned by Dart.
  List<NativeParallelBackgroundPlan> nativeBackgroundPlans() {
    if (_disposed) return const <NativeParallelBackgroundPlan>[];
    final plans = <NativeParallelBackgroundPlan>[];
    final now = DateTime.now();
    for (final session in _sessions.values) {
      if (!session.active || session.pauseRequested || session.deleted) {
        continue;
      }
      // An ambiguous start-control ACK still reserves capacity locally. It
      // is not a proven running worker and cannot authorize wider OS refill.
      final provenWidth = _activeConnectionsForSession(
        session, provenForNativeRefill: true,
      );
      if (provenWidth <= 0) continue;
      final candidates = <NativeParallelBackgroundCandidate>[];
      for (final part in session.parts) {
        if (part.complete ||
            part.launched ||
            part.recoveryTimer != null ||
            part.pendingRetryMetadataGeneration != null ||
            part.pendingWideNativeReceipt != null ||
            part.retryCheckpointPending ||
            _recoveryDeadlinePending(part) ||
            part.attemptGeneration <= 0 ||
            part.sourceValidationRequired ||
            part.sourceVerification != null ||
            part.progress > 0 ||
            part.credibleProgress > 0) {
          continue;
        }
        final existing = _nativeClaimOffers[part.task.taskId];
        final offer =
            existing != null &&
                existing.generation == part.attemptGeneration &&
                existing.expiresAt.isAfter(now)
            ? existing
            : (
                generation: part.attemptGeneration,
                expiresAt: now.add(kNativeMultipartClaimOfferLease),
                claimId:
                    '${session.task.taskId}:${part.task.taskId}:g${part.attemptGeneration}:o${now.microsecondsSinceEpoch}',
              );
        _nativeClaimOffers[part.task.taskId] = offer;
        candidates.add(
          NativeParallelBackgroundCandidate(
            task: part.task,
            generation: offer.generation,
            claimId: offer.claimId,
            claimLease: kNativeMultipartClaimOfferLease,
          ),
        );
      }
      if (candidates.isEmpty) continue;
      plans.add(
        NativeParallelBackgroundPlan(
          parentTaskId: session.task.taskId,
          maxConcurrent: provenWidth.clamp(
            1, session.connectionCeiling.clamp(1, _connectionBudget),
          ),
          parentCapacity: session.connectionCeiling.clamp(1, _connectionBudget),
          globalCapacity: _connectionBudget,
          candidates: candidates,
        ),
      );
    }
    return plans;
  }

  /// Returns unclaimed native background offers to Dart after a foreground
  /// reconciliation pass has already adopted any URLSession children that
  /// actually started. Live children remain fenced by [part.launched].
  void releaseNativeBackgroundOffers() {
    if (_disposed) return;
    final blockedPump = _nativeOffersBlockedPump;
    _nativeOffersBlockedPump = false;
    if (_nativeClaimOffers.isEmpty) return;
    _nativeClaimOffers.clear();
    if (blockedPump) _schedulePumpAll();
  }

  /// Repair a child whose native resume checkpoint claimed progress but no
  /// resumable/native/on-disk bytes survived. The immutable Range itself is
  /// retained; only the unprovable prefix is discarded so recovery can fetch
  /// that one Range again instead of retrying a phantom checkpoint forever.
  ///
  /// This is intentionally synchronous because it is called by [startPart]
  /// while the owning session is already serialized in [_pumpSession].
  bool resetUndurablePartProgress(String childTaskId, {int durableBytes = 0}) {
    if (_disposed) return false;
    final session = _children[childTaskId];
    if (session == null || session.deleted) return false;
    _DownloadPart? part;
    for (final candidate in session.parts) {
      if (candidate.task.taskId == childTaskId) {
        part = candidate;
        break;
      }
    }
    if (part == null || part.complete) return false;
    if (durableBytes < 0 || durableBytes > part.size) return false;
    if (part.pendingWideNativeReceipt != null) return true;
    if (durableBytes == part.size && session.hasWideNativeReceipt(part)) {
      // A stopped URLSession inventory plus file size is not wide provenance.
      _rememberWideNativeReceipt(session, part);
      return true;
    }

    final repaired = part.size > 0
        ? (durableBytes / part.size).clamp(0.0, 1.0).toDouble()
        : 0.0;
    _cancelTailStallWatch(part);
    part.progress = repaired;
    part.credibleProgress = repaired;
    session.setDurableBytes(part, durableBytes);
    part.speed = 0;
    part.recoveryAttempts = 0;
    part.tailRecoveryAttempted = false;
    part.tailWatchProgress = -1;
    part.lastNativeBridgeBytes = durableBytes;
    part.lastNativeBridgeAt = null;
    _recordDiagnostic('parallel.diskManifestMismatch', {
      'taskId': session.task.taskId,
      'childTaskId': childTaskId,
      'durableBytes': durableBytes,
      'reason': 'undurableProgressReset',
    });
    onPartProgress(session.task.taskId, childTaskId, repaired);
    if (session.active) _scheduleAggregateProgress(session);
    return true;
  }

  /// Reconcile a settled pause when the OS stopped a range without resume data.
  /// Only disk-proven bytes survive that boundary; do not carry native progress
  /// into the next resume/relaunch. The caller must first prove no native writer
  /// remains, and the serialized session must still be paused.
  Future<void> reconcileStoppedPartProgress(
    String parentTaskId,
    Map<String, int> durableBytesByChild,
  ) async {
    final session = _sessions[parentTaskId];
    if (_disposed || session == null || session.deleted || session.completed) return;
    await session.serialize(() async {
      if (session.deleted || session.completed) return;
      if (session.active || !session.pauseRequested ||
          session.parts.any((part) => part.launched)) {
        throw StateError('Cannot reconcile a range while its writer may be active');
      }
      for (final entry in durableBytesByChild.entries) {
        if (!session.partsByTaskId.containsKey(entry.key)) {
          throw StateError('Stopped range belongs to another parent');
        }
        if (!resetUndurablePartProgress(entry.key, durableBytes: entry.value) &&
            session.partsByTaskId[entry.key]?.complete != true) {
          throw StateError('Invalid settled range checkpoint');
        }
      }
      await _persist(session);
      await _status(session, TaskStatus.paused);
    });
  }

  /// Called inside the session's serialized pause, only after the native
  /// package acknowledged the concrete writer. The receipt is persisted with
  /// the pause's next attempt; it is NOT a byte count or a writer reservation.
  void rememberNativePauseRequest(DownloadTask task, String digest) {
    final part = _children[task.taskId]?.partsByTaskId[task.taskId];
    if (part == null || !part.launched || part.complete ||
        part.sourceValidationRequired || part.attemptGeneration <= 0 ||
        part.attemptGeneration != _taskAttemptGeneration(task)) return;
    part.nativePauseSource = (attempt: part.attemptGeneration + 1,
        origin: part.attemptGeneration, digest: digest);
  }

  NativePausedRangeSourceV2? nativePausePredecessorFor(DownloadTask task) {
    final part = _children[task.taskId]?.partsByTaskId[task.taskId];
    final source = part?.nativePauseSource;
    if (part == null || source == null || part.complete ||
        part.sourceValidationRequired || part.attemptGeneration != source.attempt ||
        part.attemptGeneration != _taskAttemptGeneration(task)) return null;
    return (origin: source.origin, digest: source.digest);
  }

  /// Clear the one-shot source-refresh fence after a confirmed fresh native
  /// enqueue has retired the old source's resumeData. Like progress repair,
  /// this is called by [startPart] while its session is already serialized.
  Future<bool> markPartSourceValidated(String childTaskId) async {
    if (_disposed) return false;
    final session = _children[childTaskId];
    if (session == null || session.deleted) return false;
    final match = session.partsByTaskId[childTaskId];
    if (match == null || !match.launched) return false;
    if (!match.sourceValidationRequired) return true;
    match.sourceValidationRequired = false;
    _refreshPartAttemptMetadata(session, match);
    try {
      await _persist(session);
      return true;
    } catch (_) {
      // Native already owns this attempt. Do not report a failed start and
      // release its writer reservation if the checkpoint cannot be committed.
      match.sourceValidationRequired = true;
      _refreshPartAttemptMetadata(session, match);
      return false;
    }
  }

  /// Abort source-identity probes without waiting behind the session FIFO.
  /// Used by user stop controls; never cancels a native download writer.
  void interruptSourceReplacement(String parentTaskId) {
    final session = _sessions[parentTaskId];
    if (session == null) return;
    session.sourceReplacementEpoch++;
    if (!session.sourceReplacementActive) return;
    for (final part in session.parts) {
      try {
        cancelPartSourceVerification?.call(part.task.taskId);
      } catch (_) {
        // The epoch still prevents publication if transport cancellation fails.
      }
    }
  }

  /// Replace only the remote source of a paused/restored multipart job.
  /// Every range identity, byte boundary, credible progress value and local
  /// part file is retained. This is used when a signed CDN URL expires.
  Future<ParallelDownloadTask?> replaceSource(
    ParallelDownloadTask task, {
    required String url,
    required Map<String, String> headers,
  }) async {
    if (_disposed || !await restore(task)) return null;
    final session = _sessions[task.taskId]!;
    _speedTelemetry.seed(
      task.taskId,
      transferredBytes: session.creditedBytes,
      expectedBytes: session.size,
    );
    final replacementEpoch = session.sourceReplacementEpoch;
    return session.serialize(() async {
      if (_disposed || session.deleted || session.active ||
          session.sourceReplacementEpoch != replacementEpoch) return null;
      session.sourceReplacementActive = true;
      try {
        if (session.nativeIncremental && !await _sealIncrementalStore(session)) return null;
        await _discardProgressiveAssembly(session);
        // Before retaining any visible byte from the previous signed source,
        // prove that the refreshed URL serves the same resource. Validators are
        // checked when available; otherwise every visible part prefix is compared
        // byte-for-byte. Hidden native resumeData cannot be proven here and is
        // therefore fenced so the gateway re-fetches only that immutable Range.
        var refreshedValidator = session.resourceValidatorQualified
            ? session.resourceValidator : null;
        final verifier = verifyPartSource;
        for (final part in session.parts) {
          if (session.sourceReplacementEpoch != replacementEpoch) return null;
          File? localFile;
          var localBytes = 0;
          try {
            final saved = await canonicalizePartialDownloadFile(
              destinationPath: await part.task.filePath(),
            );
            if (saved != null) {
              localFile = saved.file;
              localBytes = saved.bytes;
            } else {
              final candidate = File(await part.task.filePath());
              if (await candidate.exists()) {
                localFile = candidate;
                localBytes = await candidate.length();
              }
            }
          } catch (_) {}

          if (session.sourceReplacementEpoch != replacementEpoch) return null;
          final packed = part.settledDigest;
          if (packed != null) {
            // Never install a verification copy at a native task's destination.
            // Source checks expect a zero-based file; expose only this slice
            // in a unique scratch directory, then discard it even on rejection.
            localBytes = part.size;
          }
          if (part.complete && localBytes != part.size) return null;
          if ((localFile == null && packed == null) || localBytes <= 0) continue;
          if (verifier == null) return null;

          final probeHeaders = Map<String, String>.from(headers)
            ..removeWhere(
              (key, _) =>
                  key.toLowerCase() == 'range' || key.toLowerCase() == 'if-range',
            );
          probeHeaders['Range'] = 'bytes=${part.from}-${part.to}';
          probeHeaders['Accept-Encoding'] = 'identity';
          final probeTask = part.task.copyWith(url: url, headers: probeHeaders);
          final ({bool matches, String? validator}) probe;
          Directory? scratch;
          try {
            if (packed != null) {
              final store = await _settledStore(session);
              if (store == null) return null;
              scratch = await Directory.systemTemp.createTemp('aw-range-check-');
              localFile = File(p.join(scratch.path, 'body'));
              await materializeSettledRange(store: store, destination: localFile,
                  offset: part.from, length: part.size, digest: packed);
            }
            probe = await verifier(probeTask, localFile!, localBytes, session.size);
          } on Exception {
            return null;
          } finally {
            if (scratch != null) {
              try { await scratch.delete(recursive: true); } on FileSystemException { }
            }
          }
          if (session.sourceReplacementEpoch != replacementEpoch || !probe.matches) return null;
          final observed = probe.validator;
          if (observed != null) {
            if (refreshedValidator != null && refreshedValidator != observed) {
              return null;
            }
            refreshedValidator = observed;
          }
        }

        if (session.sourceReplacementEpoch != replacementEpoch) return null;
        final updated = task.copyWith(
          url: url,
          headers: Map<String, String>.from(headers),
        );
        await _retireNativeStage(session);
        if (session.sourceReplacementEpoch != replacementEpoch) return null;
        session.nativeAssemblyId = null;
        session.task = updated;
        session.sourceRefreshPending = false;
        session.resourceValidator = refreshedValidator;
        session.resourceValidatorQualified = true;
        for (final part in session.parts) {
          final childHeaders = Map<String, String>.from(headers)
            ..removeWhere(
              (key, _) =>
                  key.toLowerCase() == 'range' || key.toLowerCase() == 'if-range',
            );
          childHeaders['Range'] = 'bytes=${part.from}-${part.to}';
          childHeaders['Accept-Encoding'] = 'identity';
          final validator = session.resourceValidator;
          if (validator != null) childHeaders['If-Range'] = validator;

          // Native resumeData can embed the old signed URL. Fence every unfinished
          // child: a crash can leave visible/opaque bytes before progress reaches
          // the manifest. The gateway must use a fresh immutable-range request.
          part.sourceValidationRequired = !part.complete;
          part.task = part.task.copyWith(
            url: url,
            headers: childHeaders,
            retries: kDownloadPartRetries,
          );
          _refreshPartAttemptMetadata(session, part);
        }
        await _persist(session);
        final record = await recordForId(task.taskId);
        await saveRecord(
          TaskRecord(
            session.task,
            record?.status ?? TaskStatus.paused,
            session.progress,
            session.size,
          ),
        );
        return session.task;
      } finally {
        session.sourceReplacementActive = false;
      }
    });
  }

  /// Includes native tasks that were handed to the OS but are still waiting
  /// for a socket. Counting them is deliberate: the manager never queues more
  /// than the global connection budget into URLSession/background_downloader.
  int get activeConnectionCount => _activeConnectionIds.length;

  void seedHostCeilings(Map<String, int> ceilings) =>
      _connectionGovernor.seedHostCeilings(ceilings);

  int get _connectionBudget =>
      maxActiveConnections.clamp(1, kDownloadGlobalConnectionBudget).toInt();

  int get _occupiedConnectionCount =>
      _activeConnectionIds.length + _verificationConnections.length;

  int _occupiedConnectionsForSession(_ParallelSession session) {
    var count = _activeConnectionsForSession(session);
    for (final owner in _verificationConnections.values) {
      if (identical(owner, session)) count++;
    }
    return count;
  }

  void _releaseVerificationConnection(_PartSourceVerification pending) {
    if (_verificationConnections.remove(pending) == null) return;
    _notifyConnectionChange();
    _schedulePumpAll();
  }

  void _releaseActiveConnection(String taskId, {bool signalNativeCapacity = true}) {
    if (!_activeConnectionIds.remove(taskId)) return;
    _notifyConnectionChange();
    if (signalNativeCapacity) {
      _nativeCapacityRevision++;
      _nativeCapacityRetrySeconds = 1;
      if (_nativeCapacityTimer != null) {
        _nativeCapacityTimer!.cancel();
        _nativeCapacityTimer = null;
        _schedulePumpAll();
      }
    }
  }

  void _deferNativeCapacity(_ParallelSession session, int claimRevision) {
    // A terminal callback for a different writer can precede this denial
    // returning across the bridge. Don't miss that release or manufacture one
    // from rolling back our own never-owned reservation.
    session.nativeCapacityBlockedAt = claimRevision;
    if (claimRevision != _nativeCapacityRevision) {
      _schedulePumpAll();
      return;
    }
    if (_nativeCapacityTimer != null) return;
    // A native-only writer can settle without a Dart callback. One coalesced
    // admission recheck for the entire coordinator, only while Dart runs.
    // This is neither a background wake request nor a transport retry.
    _nativeCapacityTimer = Timer(Duration(seconds: _nativeCapacityRetrySeconds), () {
      _nativeCapacityTimer = null;
      if (_disposed) return;
      final wasBlockedAt = _nativeCapacityRevision++;
      // Even an in-flight manual stop must not retain an expired hold if its
      // withdrawal fails and the active session is subsequently restored.
      if (!_sessions.values.any((s) => s.active && !s.pauseRequested &&
          !s.deleted && s.nativeCapacityBlockedAt == wasBlockedAt)) {
        return;
      }
      _nativeCapacityRetrySeconds = (_nativeCapacityRetrySeconds * 2).clamp(1, 30);
      _schedulePumpAll();
    });
  }

  void _notifyConnectionChange() {
    final previous = _connectionsChanged;
    _connectionsChanged = Completer<void>();
    previous.complete();
  }

  Future<Directory> _partsDirectory(DownloadTask task) async =>
      Directory('${await task.filePath()}.parts');

  Future<File> _legacyManifest(DownloadTask task) async =>
      File(p.join((await _partsDirectory(task)).path, 'manifest.json'));

  Future<File> _manifest(DownloadTask task) async =>
      manifestFileResolver == null
      ? await _legacyManifest(task)
      : await manifestFileResolver!(task);

  Future<List<File>> _orderedManifestCandidates(
    File manifest,
    File temp,
    String taskId, {
    File? legacy,
  }) async {
    final ranked = <_ManifestRestoreCandidate>[];
    final files = <File>[manifest, temp];
    if (legacy != null && !p.equals(legacy.path, manifest.path)) {
      files.addAll(<File>[legacy, File('${legacy.path}.tmp')]);
    }
    for (final file in files) {
      try {
        if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file)
          continue;
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is! Map) continue;
        final snapshot = Map<String, dynamic>.from(decoded);
        final parentTaskId = snapshot['parentTaskId']?.toString().trim();
        if (parentTaskId != null &&
            parentTaskId.isNotEmpty &&
            parentTaskId != taskId) {
          continue;
        }
        final sequence = (snapshot['checkpointSequence'] as num?)?.toInt() ?? 0;
        if (sequence < 0) continue;
        final stat = await file.stat();
        ranked.add(
          _ManifestRestoreCandidate(
            file: file,
            sequence: sequence,
            modifiedMillis: stat.modified.millisecondsSinceEpoch,
            isTemp: file.path.endsWith('.tmp'),
          ),
        );
      } catch (_) {
        // A torn candidate is ignored; the other durable snapshot can win.
      }
    }
    ranked.sort((a, b) {
      final bySequence = b.sequence.compareTo(a.sequence);
      if (bySequence != 0) return bySequence;
      final byModified = b.modifiedMillis.compareTo(a.modifiedMillis);
      if (byModified != 0) return byModified;
      if (a.isTemp == b.isTemp) return 0;
      return a.isTemp ? -1 : 1;
    });
    return ranked.map((candidate) => candidate.file).toList(growable: false);
  }

  bool _validRestoredLayout(List<_DownloadPart> parts, int declaredTotalBytes) {
    if (parts.isEmpty) return false;
    var nextByte = 0;
    var total = 0;
    for (final part in parts) {
      if (part.from != nextByte || part.to < part.from) return false;
      total += part.size;
      nextByte = part.to + 1;
    }
    if (total <= 0) return false;
    return declaredTotalBytes <= 0 || declaredTotalBytes == total;
  }

  Future<bool> _validRestoredOwnership(
    ParallelDownloadTask task,
    List<_DownloadPart> parts,
  ) async {
    final directory = p.normalize((await _partsDirectory(task)).path);
    final directoryType = await FileSystemEntity.type(
      directory,
      followLinks: false,
    );
    if (directoryType != FileSystemEntityType.notFound &&
        directoryType != FileSystemEntityType.directory)
      return false;
    final ids = <String>{};
    final paths = <String>{};
    for (final part in parts) {
      final path = p.normalize(await part.task.filePath());
      if (await FileSystemEntity.type(path, followLinks: false) ==
          FileSystemEntityType.link)
        return false;
      if (!part.task.taskId.startsWith('${task.taskId}.part.') ||
          !p.equals(p.dirname(path), directory) ||
          !ids.add(part.task.taskId) ||
          !paths.add(path))
        return false;
    }
    return true;
  }

  Future<void> _deleteLegacyCheckpoint(_ParallelSession session) async {
    final legacy = await _legacyManifest(session.task);
    if (p.equals(legacy.path, session.manifest.path)) return;
    for (final file in <File>[legacy, File('${legacy.path}.tmp')]) {
      try {
        if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file) continue;
        final snapshot = jsonDecode(await file.readAsString());
        if (snapshot is! Map || snapshot['parentTaskId'] != session.task.taskId)
          continue;
        final rawParent = snapshot['parentTask'];
        if (rawParent is Map) {
          final parent = Task.createFromJson(Map<String, dynamic>.from(rawParent));
          if (parent is! ParallelDownloadTask ||
              parent.taskId != session.task.taskId ||
              !p.equals(await parent.filePath(), await session.task.filePath()))
            continue;
        } else if ((snapshot['schemaVersion'] as num? ?? 1) >= 6) {
          continue;
        }
        final rawParts = snapshot['parts'];
        if (rawParts is! List || rawParts.length > kDownloadLegacyWorkUnitsMax)
          continue;
        final parts = rawParts.map((raw) => _DownloadPart.fromJson(
          Map<String, dynamic>.from(raw as Map),
        )).toList(growable: false);
        if (!_validRestoredLayout(parts, session.size) ||
            !await _validRestoredOwnership(session.task, parts)) continue;
        await file.delete();
      } catch (_) {
        // Unreadable or foreign legacy evidence is never ours to remove.
      }
    }
  }

  int? _taskAttemptGeneration(Task task) =>
      _attemptGenerationFromMetadata(task.metaData);

  String _partAttemptMetadata(_ParallelSession session, _DownloadPart part) {
    final metadata = <String, dynamic>{};
    try {
      final raw = part.task.metaData.trim();
      if (raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          metadata.addAll(Map<String, dynamic>.from(decoded));
        }
      }
    } catch (_) {}
    metadata['parentTaskId'] = session.task.taskId;
    metadata['attemptGeneration'] = part.attemptGeneration;
    metadata['sourceValidationRequired'] = part.sourceValidationRequired;
    metadata.remove('nativeAssemblyId');
    metadata.remove('nativeAssemblyTotal');
    if (session.nativeAssemblyId case final id?) {
      metadata['nativeAssemblyId'] = id;
      metadata['nativeAssemblyTotal'] = session.size;
    }
    return jsonEncode(metadata);
  }

  void _refreshPartAttemptMetadata(
    _ParallelSession session,
    _DownloadPart part,
  ) {
    part.task = part.task.copyWith(
      metaData: _partAttemptMetadata(session, part),
    );
  }

  bool _preparePartAttempt(_ParallelSession session, _DownloadPart part) {
    final previousGeneration = part.attemptGeneration;
    if (part.attemptGeneration <= 0) part.attemptGeneration = 1;
    final metadata = _partAttemptMetadata(session, part);
    final metadataChanged = part.task.metaData != metadata;
    if (metadataChanged) {
      part.task = part.task.copyWith(metaData: metadata);
    }
    return previousGeneration != part.attemptGeneration || metadataChanged;
  }

  /// Resumes deferred foreground assembly and refreshes watchdogs when the user
  /// returns to the app. Background transfers keep running independently while
  /// disk settlement and final publication happen strictly in the foreground.
  void resumeForegroundAssembly() {
    if (_disposed || nativeAssemblyBackgrounded?.call() == true) return;
    _nativeForegroundEpoch++;
    for (final session in List<_ParallelSession>.of(_sessions.values)) {
      if (session.deleted || !session.active || session.pauseRequested) {
        continue;
      }
      for (final part in session.parts) {
        if (part.complete || !part.launched) continue;
        if (part.tailStallTimer != null) {
          _cancelTailStallWatch(part);
          _armTailStallWatch(session, part);
        }
        if (part.pendingStartLeaseTimer != null) {
          if (session.currentBatchPendingIds.contains(part.task.taskId)) {
            _armPendingStartLease(session, part);
          } else {
            _armRestoredOwnershipLease(session, part);
          }
        }
      }
      if (session.readyToPublish != null) {
        _scheduleCoordinatorRecovery(session);
      } else if (session.parts.every((part) => part.complete)) {
        final generation = session.generation;
        unawaited(
          session.serialize(() async {
            if (!_canSettle(session) ||
                session.generation != generation ||
                !session.parts.every((part) => part.complete)) {
              return;
            }
            await _assemble(session);
          }),
        );
      } else {
        if (session.nativeDeadlineTimer != null && _canSettle(session)) {
          session.clearDeferredDeadline();
        }
        _queueProgressiveAssembly(session);
      }
    }
  }

  void _advancePausedPartAttempt(
    _ParallelSession session,
    _DownloadPart part, {
    required bool preservePauseSource,
    bool preserveRetryMetadata = true,
  }) {
    final previousPause = part.nativePauseSource;
    if (preservePauseSource &&
        part.pendingWideNativeReceipt == null &&
        !part.launched &&
        !part.sourceValidationRequired &&
        previousPause != null &&
        previousPause.attempt == part.attemptGeneration) {
      part.nativePauseSource = (
        attempt: part.attemptGeneration + 1,
        origin: previousPause.origin,
        digest: previousPause.digest,
      );
    }
    _invalidatePartAttempt(
      session,
      part,
      preserveRetryMetadata: preserveRetryMetadata,
    );
  }

  void _invalidatePartAttempt(
    _ParallelSession session,
    _DownloadPart part, {
    bool preserveRetryMetadata = true,
  }) {
    // A closed wide candidate must keep the old native receipt token even
    // across a user pause/Resume. No later attempt can own these bytes.
    if (part.pendingWideNativeReceipt != null) return;
    // Pause fences callbacks immediately, but a lost failure may still carry a
    // server wait. Keep its lookup token until that metadata is resolved.
    if (preserveRetryMetadata && failureMetadataResolver != null && !part.complete &&
        part.retryNotBefore == null && part.attemptGeneration > 0) {
      part.pendingRetryMetadataGeneration ??= part.attemptGeneration;
    }
    _cancelSourceVerification(part);
    part.startControlRecoveryPending = false;
    part.lastProgressAdvanceAt = null;
    part.attemptGeneration = part.attemptGeneration <= 0
        ? 1
        : part.attemptGeneration + 1;
    _refreshPartAttemptMetadata(session, part);
  }

  /// Captures a barrier behind the current session queues, without draining
  /// later updates, timers or background work. Callers should bound the wait
  /// when an existing operation could still be awaiting native settlement.
  Future<void> flushPendingUpdates() async {
    await Future.wait<void>([
      for (final session in List<_ParallelSession>.of(_sessions.values))
        session.serialize(() async {}),
    ]);
  }

  Future<void> dispose() async {
    if (_disposed) {
      final pump = _pumpFuture;
      if (pump != null) await pump;
      await Future.wait<void>(_sessions.values.map((session) => session.idle));
      return;
    }
    _disposed = true;
    _nativeCapacityTimer?.cancel();
    _nativeCapacityTimer = null;
    _speedTelemetry.clear();
    for (final session in _sessions.values) {
      session.cancelAggregateProgress();
      session.cancelProgressPersist();
      session.cancelDiskProgressPoll();
      session.cancelCoordinatorRecovery();
      session.cancelPartRetries();
      for (final part in session.parts) {
        _cancelSourceVerification(part);
      }
    }
    final pump = _pumpFuture;
    if (pump != null) await pump;
    await Future.wait<void>(_sessions.values.map((session) => session.idle));
    await Future.wait<void>(_sessions.values.map(_discardProgressiveAssembly));
    await Future.wait<void>(_sessions.values.map(_waitForSettledCopy));
    await Future.wait<void>(_sessions.values.map((session) => session.idle));
  }

  Future<bool> restore(ParallelDownloadTask task) async {
    if (_disposed) return false;
    if (_sessions.containsKey(task.taskId)) return true;
    final manifest = await _manifest(task);
    final temp = File('${manifest.path}.tmp');
    final legacy = await _legacyManifest(task);
    for (final file in <File>[
      manifest,
      temp,
      legacy,
      File('${legacy.path}.tmp'),
    ]) {
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.notFound)
        _unresolvedCheckpointIds.add(task.taskId);
    }
    final candidates = await _orderedManifestCandidates(
      manifest,
      temp,
      task.taskId,
      legacy: legacy,
    );

    for (final candidate in candidates) {
      try {
        if (!await candidate.exists()) continue;
        final raw = await candidate.readAsString();
        final json = jsonDecode(raw) as Map<String, dynamic>;
        final schemaVersion = (json['schemaVersion'] as num?)?.toInt() ?? 1;
        if (schemaVersion < 1 ||
            schemaVersion > kParallelManifestSchemaVersion ||
            !_compatibleAssemblyHeader(json, schemaVersion)) {
          continue;
        }
        final parentTaskId = json['parentTaskId']?.toString().trim();
        if (parentTaskId != null &&
            parentTaskId.isNotEmpty &&
            parentTaskId != task.taskId) {
          continue;
        }
        if (schemaVersion >= 6) {
          final rawParent = json['parentTask'];
          if (rawParent is! Map) continue;
          final restoredParent = Task.createFromJson(
            Map<String, dynamic>.from(rawParent),
          );
          if (restoredParent is! ParallelDownloadTask ||
              restoredParent.taskId != task.taskId ||
              !p.equals(await restoredParent.filePath(), await task.filePath()))
            continue;
        }
        final savedGeneration = (json['generation'] as num?)?.toInt() ?? 0;
        final checkpointSequence =
            (json['checkpointSequence'] as num?)?.toInt() ?? 0;
        final declaredTotalBytes =
            (json['totalBytes'] as num?)?.toInt() ??
            (json['expectedBytes'] as num?)?.toInt() ??
            -1;
        if (savedGeneration < 0 || checkpointSequence < 0) continue;
        final partJson = json['parts'];
        if (partJson is! List || partJson.isEmpty) continue;
        final parts = partJson
            .map(
              (part) => _DownloadPart.fromJson(
                Map<String, dynamic>.from(part as Map),
              ),
            )
            .toList(growable: false);
        if (parts.length > kDownloadLegacyWorkUnitsMax ||
            parts.any((part) => part.from < 0 || part.to < part.from) ||
            !_validRestoredLayout(parts, declaredTotalBytes) ||
            !await _validRestoredOwnership(task, parts)) {
          continue;
        }
        var contiguous = parts.first.from == 0;
        for (var index = 1; index < parts.length && contiguous; index++) {
          contiguous = parts[index].from == parts[index - 1].to + 1;
        }
        if (!contiguous) continue;
        final calculatedBytes = parts.fold<int>(
          0,
          (sum, part) => sum + part.size,
        );
        final savedExpectedBytes =
            (json['expectedBytes'] as num?)?.toInt() ?? -1;
        if (savedExpectedBytes > 0 && savedExpectedBytes != calculatedBytes) {
          continue;
        }
        final savedValidator = json['resourceValidator'] is String
            ? (json['resourceValidator'] as String).trim()
            : '';
        final session =
            _ParallelSession(
                task,
                manifest,
                parts,
                generation: savedGeneration,
                resourceValidator: savedValidator.isEmpty
                    ? null
                    : savedValidator,
                resourceValidatorQualified: savedValidator.isEmpty ||
                    json['resourceValidatorQualified'] == true ||
                    downloadIfRangeValidator({'etag': savedValidator}) != null,
              )
              ..checkpointSequence = checkpointSequence
              ..requireWideOriginProof = json['requireWideOriginProof'] == true
              ..sourceRefreshPending = json['sourceRefreshPending'] == true
              ..fullBodyCancellationPending =
                  json['fullBodyCancellationPending'] == true;
        final storeId = json['settledStoreId'];
        if (storeId != null &&
            (schemaVersion < 8 || storeId is! String || !_validStoreId(storeId))) continue;
        session.settledStoreId = storeId as String?;
        final cleanupId = json['incrementalCleanupId'];
        if (cleanupId != null && (cleanupId is! String || !_validStoreId(cleanupId))) continue;
        session.incrementalCleanupId = cleanupId as String?;
        final nativeId = json['nativeAssemblyId'];
        session.nativeIncremental = json['nativeIncrementalAssembly'] == true;
        if (session.nativeIncremental && (cleanupId != null || nativeId is! String || !_validStoreId(nativeId) ||
            (storeId != null && storeId != nativeId) || json['readyToPublish'] != null)) continue;
        if ((session.nativeIncremental || claimNativeAssembly != null) &&
            nativeId is String && _validStoreId(nativeId)) {
          session.nativeAssemblyId = nativeId;
          if (session.nativeIncremental && json['nativeLargeSnapshotAssembly'] == true) {
            session.largeSnapshotAssemblyId = nativeId;
          }
        }
        if (parts.any((part) => part.settledDigest != null) && storeId == null) continue;
        for (final part in parts) {
          if (part.pendingWideNativeReceipt != null &&
              (schemaVersion < _wideNativeReceiptFenceSchema || !session.hasWideNativeReceipt(part))) {
            throw const FormatException('Wide receipt without native writer');
          }
          if (session.hasWideNativeReceipt(part) && part.settledDigest == null &&
              (part.complete || part.durableBytes == part.size)) {
            // Older wide manifests could checkpoint length-based completion
            // before native proof. Keep the original attempt & bytes, not the
            // old logical credit. Never turn it into a new transport attempt.
            part.complete = false;
            part.nativeFallbackDigest = null;
            part.progress = part.credibleProgress = 0;
            session.setDurableBytes(part, 0);
            _rememberWideNativeReceipt(session, part);
          }
        }
        if (session.requireWideOriginProof && parts.any((p) => session.needsWideOriginProof(p) &&
            p.complete && p.settledDigest == null && p.nativeFallbackDigest == null)) {
          // A torn proof manifest may not turn a length-only file into a
          // completed verified range. Keep all inputs; retry independent proof.
          for (final p in parts.where(session.needsWideOriginProof)) {
            if (p.complete && p.settledDigest == null && p.nativeFallbackDigest == null) {
              p.complete = false;
              p.progress = p.credibleProgress = 0;
              session.setDurableBytes(p, 0);
            }
          }
        }
        final rawReady = json['readyToPublish'];
        if (rawReady != null) {
          session.readyToPublish = await _readReadyPromotion(
            session,
            rawReady as Object,
          );
          if (session.readyToPublish == null) continue;
          session.publicationOwnershipKnown = false;
          // Cleanup may remove a remaining backing store only after its content
          // was proven. A missing store may already be the published target.
          if (session.settledStoreId != null) await _reconcileSettledParts(session);
        }
        // An exclusive publication may already have moved the store. Its ready
        // marker + full-file digest take precedence over individual source slots.
        if (session.readyToPublish == null &&
            !await _reconcileSettledParts(session)) return false;
        _register(session);
        try {
          // Restore actual writer ownership before adjusting unsubmitted plans.
          // Changing a live request header breaks the native pause identity.
          await _restoreNativeOwnership(session);
          _applyPinnedValidatorToPendingParts(session);
        } on Exception {
          // A valid sealed checkpoint remains recoverable if the iOS owner
          // inventory is momentarily unavailable. Restore the descriptor, not
          // ownership; start() will hold this slot and retry the inventory.
          if (session.readyToPublish == null || !session.allRangesSettled ||
              livePartIds == null) rethrow;
          session.publicationOwnershipKnown = false;
        }

        if (!p.equals(candidate.path, manifest.path)) {
          try {
            if (p.equals(candidate.path, temp.path)) {
              await candidate.rename(manifest.path);
            } else {
              await _persist(session);
            }
            await _deleteLegacyCheckpoint(session);
          } catch (_) {
            // Keep this registered descriptor/owner set and every old checkpoint;
            // failure must never fall through to creating a replacement session.
            session.checkpointMigrationFailed = true;
            _recordDiagnostic('parallel.checkpointMigrationFailed', {
              'taskId': task.taskId,
            });
            return true;
          }
        }
        _unresolvedCheckpointIds.remove(task.taskId);

        // Manifests written before credibleProgress existed may contain 0.999
        // for an unfinished child. That value is background_downloader's tail
        // sentinel, not proof that ~one whole Range exists. Keep it as the raw
        // recovery hint, but rebuild the credited amount from visible bytes
        // when native no longer owns the child. Never copy/read a native temp
        // file that is still being written by URLSession.
        var repaired = false;
        for (final part in session.parts) {
          if (!part.needsCredibleProgressRepair) continue;
          repaired = true;
          if (!part.launched) {
            try {
              final partial = await findPartialDownloadFile(
                destinationPath: await part.task.filePath(),
              );
              final bytes = partial == null ? 0 : await partial.length();
              if (bytes == part.size && part.size > 0) {
                await _adoptOrVerifyExactSizePart(
                  session,
                  part,
                  settleNativeOwner: false,
                );
              } else if (bytes > 0 && bytes < part.size) {
                part.credibleProgress = bytes / part.size;
                session.setDurableBytes(part, bytes);
              }
            } catch (_) {}
          }
          part.needsCredibleProgressRepair = false;

          final childRecord = await recordForId(part.task.taskId);
          if (childRecord != null &&
              !part.complete &&
              childRecord.progress >= kParallelNativeCompletionSentinel) {
            await saveRecord(
              TaskRecord(
                part.task,
                childRecord.status,
                part.credibleProgress,
                part.size,
              ),
            );
          } else if (part.complete) {
            await saveRecord(
              TaskRecord(part.task, TaskStatus.complete, 1, part.size),
            );
          }
        }

        if (repaired) {
          await _persist(session);
          final parentRecord = await recordForId(task.taskId);
          if (parentRecord != null &&
              parentRecord.status != TaskStatus.complete) {
            await saveRecord(
              TaskRecord(
                task,
                parentRecord.status,
                session.progress,
                session.size,
              ),
            );
          }
        }
        return true;
      } catch (_) {
        // Try the .tmp checkpoint when the primary manifest was torn/corrupt.
      }
    }
    return false;
  }

  void _register(_ParallelSession session) {
    _sessions[session.task.taskId] = session;
    for (final part in session.parts) {
      _children[part.task.taskId] = session;
    }
  }

  Future<void> _restoreNativeOwnership(_ParallelSession session) async {
    final lookup = livePartIds;
    if (lookup == null) return;
    final live = await lookup();
    session.publicationOwnershipKnown = true;
    for (final part in session.parts) {
      part.launched = !part.complete &&
          (live.contains(part.task.taskId) || part.startControlRecoveryPending);
      if (part.launched) {
        _activeConnectionIds.add(part.task.taskId);
      } else {
        _releaseActiveConnection(part.task.taskId);
      }
    }
  }

  /// Imports older plugin checkpoints without cancelling/deleting their files.
  /// Completed parts keep their filenames; the remaining native resume blobs
  /// stay associated with the same child taskIds.
  Future<void> importLegacy(
    ParallelDownloadTask task,
    String resumeData,
  ) async {
    if (_disposed) return;
    if (await restore(task)) return;
    final chunks = jsonDecode(resumeData) as List;
    if (chunks.isEmpty) throw const FormatException('Empty chunk checkpoint');
    final parts = chunks.map((raw) {
      final chunk = Map<String, dynamic>.from(raw as Map);
      final child = Task.createFromJson(
        Map<String, dynamic>.from(chunk['task'] as Map),
      ) as DownloadTask;
      final from = (chunk['fromByte'] as num).toInt();
      final to = (chunk['toByte'] as num).toInt();
      if (from < 0 || to < from) {
        throw const FormatException('Invalid chunk byte range');
      }
      return _DownloadPart(
        child.copyWith(
          group: kPersistentDownloadChunkGroup,
          retries: kDownloadPartRetries,
        ),
        from,
        to,
        progress: (chunk['progress'] as num? ?? 0).toDouble(),
        complete: chunk['status'] == TaskStatus.complete.index,
      );
    }).toList();
    if (parts.length > kDownloadLegacyWorkUnitsMax ||
        !_validRestoredLayout(parts, -1)) {
      throw const FormatException('Invalid chunk checkpoint layout');
    }
    final session = _ParallelSession(task, await _manifest(task), parts);
    await _persist(session);
    _register(session);
  }

  /// Read the on-disk owner before any fresh-origin or native enrollment request.
  /// An unreadable checkpoint returns zero: only the existing coordinator may
  /// report its failure. A null result is a clean, never-started destination.
  Future<int?> retainedTotalBeforeFreshProbe(ParallelDownloadTask task) async {
    if (await restore(task)) return _sessions[task.taskId]!.size;
    if (_unresolvedCheckpointIds.contains(task.taskId)) return 0;
    final directory = await _partsDirectory(task);
    final type = await FileSystemEntity.type(directory.path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        (type != FileSystemEntityType.directory ||
         !await directory.list(followLinks: false).isEmpty)) {
      throw StateError('Unclaimed range files prevent a fresh transfer');
    }
    return null;
  }

  Future<bool> start(ParallelDownloadTask task, int totalBytes, {
    String? freshValidator,
    String? freshWholeFileReason,
  }) async {
    if (_disposed) return false;
    final alreadyRegistered = _sessions.containsKey(task.taskId);
    final restored = await restore(task);
    if (!restored) {
      if (_unresolvedCheckpointIds.contains(task.taskId)) return false;
      final partsType = await FileSystemEntity.type(
        (await _partsDirectory(task)).path,
        followLinks: false,
      );
      if (partsType != FileSystemEntityType.notFound &&
          partsType != FileSystemEntityType.directory)
        return false;
      // Restore/import above always wins. Only a never-started parent is
      // eligible to select a different transport, never a failed resume.
      Future<Never> whole(String reason) async {
        final dir = await _partsDirectory(task);
        if (await FileSystemEntity.type(dir.path, followLinks: false) ==
                FileSystemEntityType.directory &&
            !await dir.list(followLinks: false).isEmpty) {
          throw StateError('Unclaimed range files prevent a fresh transfer');
        }
        throw FreshWholeFileRequiredV2(reason);
      }
      if (freshWholeFileReason != null) return await whole(freshWholeFileReason);
      if (totalBytes <= 0) return false;
      final requestedConnections = task.chunks
          .clamp(kDownloadPartsMin, kDownloadPartsMax)
          .toInt();
      final incremental = beginIncrementalNativeAssembly != null &&
          commitNativeAssemblyRange != null && sealIncrementalNativeAssembly != null;
      final tryLarge = beginLargeRangeSnapshotAssembly;
      String? enrolledLargeId;
      final isWideRange =
          freshRangeLayout == DownloadFreshRangeLayout.connectionWidthWithinIOSProof &&
          totalBytes > requestedConnections * kDownloadIOSHistoricalRangeProofBytes;
      final hasStrongETag = freshValidator != null &&
          downloadIfRangeValidator({'etag': freshValidator}) != null;
      // Wide APFS receipts bind the exact original strong validator and the
      // host's private same-volume snapshot capability. If either is absent,
      // skip snapshot enrollment and run a normal max-width (<= 32) range plan
      // instead of collapsing a range-capable download down to 1 connection.
      if (isWideRange && hasStrongETag &&
          tryLarge != null && reclaimSettledRangeFiles && incremental &&
          retireNativeAssembly != null) {
        final id = _randomStoreId();
        final directory = (await _partsDirectory(task)).path;
        bool available;
        try {
          available = await tryLarge({'id': id, 'parentTaskId': task.taskId,
            'directory': directory, 'total': totalBytes});
        } catch (_) {
          // ACK loss, unknown owner, or incompatible reply is not an affirmative
          // capability rejection. Do not admit either a range or a whole writer.
          return false;
        }
        if (available) enrolledLargeId = id;
      }
      final count = selectFreshDownloadWorkUnitCount(
        connections: requestedConnections,
        totalBytes: totalBytes,
        layout: isWideRange || enrolledLargeId != null
            ? DownloadFreshRangeLayout.connectionWidth
            : freshRangeLayout,
      );
      final parts = <_DownloadPart>[];
      for (var index = 0; index < count; index++) {
        final from = totalBytes * index ~/ count;
        final to = totalBytes * (index + 1) ~/ count - 1;
        final headers = Map<String, String>.from(task.headers)
          ..removeWhere((key, _) => key.toLowerCase() == 'range');
        headers['Range'] = 'bytes=$from-$to';
        headers['Accept-Encoding'] = 'identity';
        parts.add(
          _DownloadPart(
            DownloadTask(
              taskId: '${task.taskId}.part.$index',
              url: task.url,
              filename: '$index.part',
              directory: p.join(task.directory, '${task.filename}.parts'),
              baseDirectory: task.baseDirectory,
              headers: headers,
              updates: Updates.statusAndProgress,
              retries: kDownloadPartRetries,
              allowPause: true,
              group: kPersistentDownloadChunkGroup,
              metaData: jsonEncode({'parentTaskId': task.taskId}),
            ),
            from,
            to,
          ),
        );
      }
      final session = _ParallelSession(task, await _manifest(task), parts);
      if (freshValidator != null) {
        session.resourceValidator = freshValidator;
        _applyPinnedValidatorToPendingParts(session);
      }
      final begin = incremental ? beginIncrementalNativeAssembly : beginNativeAssembly;
      if (enrolledLargeId != null) {
        session.nativeAssemblyId = enrolledLargeId;
        session.largeSnapshotAssemblyId = enrolledLargeId;
        session.nativeStageEnrolled = true;
        session.nativeIncremental = true;
      } else if (!isWideRange && count > 1 && reclaimSettledRangeFiles && begin != null &&
          (incremental || claimNativeAssembly != null) && retireNativeAssembly != null) {
        final id = _randomStoreId();
        final dir = (await _partsDirectory(task)).path;
        try {
          if (await begin({'id': id, 'parentTaskId': task.taskId,
              'directory': dir, 'total': totalBytes})) {
            session.nativeAssemblyId = id;
            session.nativeStageEnrolled = true;
            session.nativeIncremental = incremental;
          }
        } on Exception {
          // Old host, unsupported directory, or unknown storage capacity:
          // keep ordinary proactive Dart reclamation for this episode.
        }
      }
      await _persist(session);
      _register(session);
    }

    final session = _sessions[task.taskId]!;
    return session.serialize(() async {
      if (_disposed) return false;
      if (session.checkpointMigrationFailed) {
        try {
          await _persist(session);
          await _deleteLegacyCheckpoint(session);
          session.checkpointMigrationFailed = false;
        } catch (_) {
          return false;
        }
      }
      if (session.readyToPublish != null) {
        session.active = true;
        // An explicitly resumed sealed job has no unfinished transfer to hold.
        // Leave its user-stop fence available during the local recovery.
        session.pauseRequested = !session.allRangesSettled;
        final ready = session.readyToPublish;
        final generation = session.generation;
        final epoch = session.sourceReplacementEpoch;
        bool acceptedOwnerWait() =>
            identical(session.readyToPublish, ready) &&
            livePartIds != null &&
            session.waitingForSettledOwners &&
            session.coordinatorRecoveryTimer != null &&
            _liveSettledFinalization(session, generation, epoch);
        try {
          await _restoreNativeOwnership(session);
        } catch (_) {
          session.publicationOwnershipKnown = false;
          session.waitingForSettledOwners = session.allRangesSettled;
          _scheduleCoordinatorRecovery(session);
          return acceptedOwnerWait();
        }
        return await _recoverReadyPublication(session) || acceptedOwnerWait();
      }
      if (session.active && !session.pauseRequested) return true;
      if (alreadyRegistered && !await _reconcileSettledParts(session)) {
        await _status(session, TaskStatus.paused);
        return false;
      }
      if (!session.resourceValidatorQualified &&
          !await _revalidateLegacyResourceIdentity(session)) {
        await _status(session, TaskStatus.paused);
        return false;
      }
      if (session.fullBodyCancellationPending) {
        session.active = true;
        session.pauseRequested = true;
        await _restoreNativeOwnership(session);
        await _settlePendingFullBodyCancellation(session);
        return false;
      }
      if (session.sourceRefreshPending) {
        session.active = true;
        session.pauseRequested = true;
        await _restoreNativeOwnership(session);
        if (await _pause(session)) {
          session.sourceRefreshPending = false;
          onSourceRefreshNeeded?.call(session.task.taskId);
        } else {
          session.pauseRequested = true;
          _scheduleCoordinatorRecovery(session);
        }
        return true;
      }
      if (session.active && session.pauseRequested) {
        await _restoreNativeOwnership(session);
        for (final part in session.parts) {
          if (!part.complete && !part.launched) {
            _advancePausedPartAttempt(
              session,
              part,
              preservePauseSource: true,
            );
          }
        }
      }
      session.cancelAggregateProgress();
      session.generation++;
      session.pauseRequested = false;
      session.clearRetryMetadataPreflight();
      session.active = true;
      session.resetRamp();
      try {
        // Future native background refills must carry the same attempt token as
        // the Dart-owned session. Preparing metadata does not launch anything
        // and does not increase the slow-start width.
        for (final part in session.parts) {
          if (!part.complete) _preparePartAttempt(session, part);
        }
        // Persist the logical generation before any child is handed to native IO.
        await _persist(session);
        await _status(session, TaskStatus.enqueued);

        // Crash window: assembly may already have atomically renamed the final
        // file before the parent complete record/cleanup was persisted. Adopt
        // that exact-size target instead of assembling or downloading again.
        if (restored && await _adoptCompletedTarget(session)) return true;
        if (!session.active) return false;

        await _restoreNativeOwnership(session);
        for (final part in session.parts) {
          part.speed = 0;
          if (part.settledDigest != null) {
            if (part.launched) {
              await _pause(session);
              return false;
            }
            final store = await _settledStore(session);
            if (store != null) {
              try {
                await _retireSettledDuplicate(session, part,
                    File(await part.task.filePath()), store);
              } on Exception { /* Keeping a duplicate is always safe. */ }
            }
            continue;
          }

          // iOS can leave a completed range reported as live/running if the
          // final native callback is lost. Exact on-disk bytes are stronger
          // evidence than that stale status. Settle the worker first, verify the
          // bytes again, then adopt the range without downloading it twice.
          if (part.launched) {
            if (await _adoptOrVerifyExactSizePart(
              session,
              part,
              settleNativeOwner: true,
            )) {
              continue;
            }
            _armRestoredOwnershipLease(session, part);
            _armTailStallWatch(session, part);
            continue;
          }

          _armPartRecoveryDeadline(session, part);
          if (_recoveryDeadlinePending(part)) continue;

          final saved = await canonicalizePartialDownloadFile(
            destinationPath: await part.task.filePath(),
          );
          final file = saved?.file ?? File(await part.task.filePath());
          if (await file.exists() && await file.length() == part.size) {
            if (await _adoptOrVerifyExactSizePart(
              session,
              part,
              settleNativeOwner: false,
            )) {
              continue;
            }
            // Exact size is not resource identity. Preserve unverified bytes
            // until response evidence or a successful source probe is available.
            await _pause(session);
            return false;
          }
          if (saved != null && saved.bytes > 0 && saved.bytes < part.size) {
            final diskProgress = saved.bytes / part.size;
            if (diskProgress > part.credibleProgress) {
              part.credibleProgress = diskProgress;
              session.setDurableBytes(part, saved.bytes);
            }
          }
          if (part.complete) {
            await _pause(session);
            return false;
          }
        }

        final pending = session.parts.where((part) => !part.complete).length;
        if (pending == 0) {
          await _assemble(session);
          return true;
        }

        final configured = task.chunks
            .clamp(kDownloadPartsMin, kDownloadPartsMax)
            .toInt();
        final requested = pending < configured ? pending : configured;
        session.connectionCeiling = _connectionGovernor.connectionCeilingFor(
          session.task.url,
          requested: requested,
        );
        final slowStartTarget = pending < session.connectionCeiling
            ? pending
            : session.connectionCeiling;
        session.rampBatches = downloadConnectionRampBatches(slowStartTarget);

        if (!await _pumpSession(session)) {
          throw StateError('Could not start initial download connection');
        }
        _scheduleDiskProgressPoll(session);
        await _persist(session);
        if (reclaimSettledRangeFiles) _queueProgressiveAssembly(session);
        _schedulePumpAll();
        return true;
      } catch (_) {
        if (session.active && _activeConnectionsForSession(session) > 0) {
          _scheduleDiskProgressPoll(session);
          _scheduleCoordinatorRecovery(session);
          try {
            await _status(session, TaskStatus.running);
          } catch (_) {}
          return true;
        }
        await _pause(session);
        return false;
      }
    });
  }

  bool _ownsActiveConnection(_DownloadPart part) =>
      part.launched &&
      !part.complete &&
      _activeConnectionIds.contains(part.task.taskId);

  int _activeConnectionsForSession(
    _ParallelSession session, {
    bool provenForNativeRefill = false,
  }) {
    // A verification reservation can exist while no native writer exists.
    // The global writer set is still the authoritative membership test.
    if (_activeConnectionIds.isEmpty) return 0;
    var count = 0;
    for (final part in session.parts) {
      if (_ownsActiveConnection(part) &&
          (!provenForNativeRefill || (!part.startControlRecoveryPending &&
              !_admissionsInFlight.contains(part.task.taskId)))) {
        count++;
      }
    }
    return count;
  }

  bool _hasActiveNativeClaimOffer(_DownloadPart part) {
    final offer = _nativeClaimOffers[part.task.taskId];
    if (offer == null) return false;
    if (offer.generation != part.attemptGeneration ||
        !offer.expiresAt.isAfter(DateTime.now())) {
      _nativeClaimOffers.remove(part.task.taskId);
      return false;
    }
    _nativeOffersBlockedPump = true;
    return true;
  }

  Iterable<_DownloadPart> _launchableParts(_ParallelSession session) =>
      session.parts.where(
        (part) =>
            !part.complete &&
            !part.launched &&
            part.pendingWideNativeReceipt == null &&
            part.sourceVerification == null &&
            part.recoveryTimer == null &&
            !part.retryCheckpointPending &&
            !_recoveryDeadlinePending(part) &&
            !_hasActiveNativeClaimOffer(part),
      );

  int _launchablePartCount(_ParallelSession session) =>
      _launchableParts(session).length;

  void _cancelPendingStartLease(_DownloadPart part) {
    part.pendingStartLeaseTimer?.cancel();
    part.pendingStartLeaseTimer = null;
  }

  void _rollbackPendingStartReservation(
    _ParallelSession session,
    _DownloadPart part, {
    bool signalNativeCapacity = true,
  }) {
    _cancelPendingStartLease(part);
    part.startControlRecoveryPending = false;
    if (session.currentBatchPendingIds.remove(part.task.taskId)) {
      session.currentBatchRemaining++;
    }
    _releaseActiveConnection(part.task.taskId, signalNativeCapacity: signalNativeCapacity);
    part.launched = false;
    part.speed = 0;
  }

  Future<int> _durablePartBytes(_DownloadPart part) async {
    try {
      final saved = await canonicalizePartialDownloadFile(
        destinationPath: await part.task.filePath(),
      );
      if (saved != null) return saved.bytes;
      final file = File(await part.task.filePath());
      if (await file.exists()) return await file.length();
    } catch (_) {}
    return 0;
  }

  void _armRestoredOwnershipLease(
    _ParallelSession session,
    _DownloadPart part,
  ) {
    if (_disposed ||
        !session.active ||
        session.pauseRequested ||
        session.deleted ||
        part.complete ||
        !part.launched) {
      _cancelPendingStartLease(part);
      return;
    }

    _cancelPendingStartLease(part);
    final parentGeneration = session.generation;
    final attemptGeneration = part.attemptGeneration;
    part.pendingStartLeaseTimer = Timer(pendingStartLeaseDelay, () {
      part.pendingStartLeaseTimer = null;
      unawaited(
        session.serialize(() async {
          if (_disposed ||
              !session.active ||
              session.pauseRequested ||
              session.deleted ||
              session.generation != parentGeneration ||
              part.complete ||
              !part.launched ||
              part.attemptGeneration != attemptGeneration) {
            return;
          }
          if (nativeAssemblyBackgrounded?.call() == true) {
            _armRestoredOwnershipLease(session, part);
            return;
          }

          final lookup = livePartIds;
          if (lookup == null) {
            _armRestoredOwnershipLease(session, part);
            return;
          }

          Set<String> live;
          try {
            live = await lookup();
          } catch (_) {
            // Query failure is unknown ownership. Never create a second writer.
            _armRestoredOwnershipLease(session, part);
            return;
          }
          if (live.contains(part.task.taskId)) {
            // The OS still claims this exact worker. Keep its slot fenced, but
            // re-check later because a relaunch can lose its terminal callback.
            _armRestoredOwnershipLease(session, part);
            return;
          }

          _recordDiagnostic('parallel.restoredOwnerReleased', {
            'taskId': session.task.taskId,
            'childTaskId': part.task.taskId,
            'attemptGeneration': attemptGeneration,
          });
          final recovering = await _schedulePartRecovery(session, part);
          await _persist(session);
          if (recovering && session.active) await _status(session, TaskStatus.running);
          _schedulePumpAll();
        }),
      );
    });
  }

  void _armPendingStartLease(_ParallelSession session, _DownloadPart part) {
    if (_disposed ||
        !session.active ||
        session.pauseRequested ||
        session.deleted ||
        part.complete ||
        !part.launched ||
        !session.currentBatchPendingIds.contains(part.task.taskId)) {
      _cancelPendingStartLease(part);
      return;
    }

    _cancelPendingStartLease(part);
    final parentGeneration = session.generation;
    final attemptGeneration = part.attemptGeneration;
    part.pendingStartLeaseTimer = Timer(pendingStartLeaseDelay, () {
      part.pendingStartLeaseTimer = null;
      unawaited(
        session.serialize(() async {
          if (_disposed ||
              !session.active ||
              session.pauseRequested ||
              session.deleted ||
              session.generation != parentGeneration ||
              part.complete ||
              !part.launched ||
              part.attemptGeneration != attemptGeneration ||
              !session.currentBatchPendingIds.contains(part.task.taskId)) {
            return;
          }
          if (nativeAssemblyBackgrounded?.call() == true) {
            _armPendingStartLease(session, part);
            return;
          }

          final lookup = livePartIds;
          if (lookup == null) {
            _armPendingStartLease(session, part);
            return;
          }

          Set<String> live;
          try {
            live = await lookup();
          } catch (_) {
            // Failed liveness means ownership is unknown, never absent.
            _armPendingStartLease(session, part);
            return;
          }
          if (live.contains(part.task.taskId)) {
            _markConnectionReady(session, part);
            _armTailStallWatch(session, part);
            await _persist(session);
            return;
          }

          final durableBytes = await _durablePartBytes(part);
          if (durableBytes == part.size &&
              part.size > 0 &&
              await _adoptOrVerifyExactSizePart(
                session,
                part,
                settleNativeOwner: false,
              )) {
            await _afterAdoptedPart(session);
            return;
          }

          // Close the liveness-vs-disk-read race before releasing the slot.
          try {
            live = await lookup();
          } catch (_) {
            _armPendingStartLease(session, part);
            return;
          }
          if (live.contains(part.task.taskId)) {
            _markConnectionReady(session, part);
            _armTailStallWatch(session, part);
            await _persist(session);
            return;
          }

          TaskStatusUpdate? resolvedStartFailure;
          if (part.startControlRecoveryPending) {
            final pendingAttempt = part.pendingRetryMetadataGeneration ?? attemptGeneration;
            resolvedStartFailure = await _resolvePartFailure(
              session, part, TaskStatusUpdate(part.task, TaskStatus.failed),
              deferBackgroundStartRecovery: true,
            );
            if (resolvedStartFailure == null) {
              // Only the deferred path still holds this pending reservation.
              if (part.startControlRecoveryPending) {
                _armPendingStartLease(session, part);
              }
              return;
            }
            // Until the exact absence check is repeated, keep the historical
            // retry token (including on user pause, inventory failure or an
            // already-committed native worker). A read is not a launch permit.
            part.pendingRetryMetadataGeneration = pendingAttempt;
            if (_disposed || !session.active ||
                session.deleted || session.generation != parentGeneration ||
                part.complete || part.attemptGeneration != attemptGeneration) {
              return;
            }
            try {
              live = await lookup();
            } catch (_) {
              _armPendingStartLease(session, part);
              return;
            }
            if (live.contains(part.task.taskId)) {
              _markConnectionReady(session, part);
              _armTailStallWatch(session, part);
              await _persist(session);
              return;
            }
            // A completed numbered source may have arrived while the metadata
            // ACK was outstanding. Adopt it through the existing proof path.
            final latestBytes = await _durablePartBytes(part);
            if (latestBytes == part.size && part.size > 0 &&
                await _adoptOrVerifyExactSizePart(
                  session, part, settleNativeOwner: false,
                )) {
              await _afterAdoptedPart(session);
              return;
            }
            try {
              live = await lookup();
            } catch (_) {
              _armPendingStartLease(session, part);
              return;
            }
            if (live.contains(part.task.taskId)) {
              _markConnectionReady(session, part);
              _armTailStallWatch(session, part);
              await _persist(session);
              return;
            }
            if (_disposed || !session.active ||
                session.deleted || session.generation != parentGeneration ||
                part.complete || part.attemptGeneration != attemptGeneration) {
              return;
            }
            // An already-exported native offer can still commit between
            // inventories; keep its exact epoch until that offer is resolved.
            if (_hasActiveNativeClaimOffer(part)) {
              _armPendingStartLease(session, part);
              return;
            }
            // The existing metadataResolved recovery path also persists a
            // server deadline if a user Pause arrived during the lookup.
            // It cannot launch a worker while that explicit intent is set.
            part.pendingRetryMetadataGeneration = null;
          }

          _recordDiagnostic('parallel.pendingStartLeaseExpired', {
            'taskId': session.task.taskId,
            'childTaskId': part.task.taskId,
            'attemptGeneration': attemptGeneration,
            'durableBytes': durableBytes,
          });
          _rollbackPendingStartReservation(session, part);
          final recovering = await _schedulePartRecovery(
            session, part, failure: resolvedStartFailure,
            metadataResolved: resolvedStartFailure != null,
          );
          await _persist(session);
          if (recovering && session.active) await _status(session, TaskStatus.running);
          _schedulePumpAll();
        }),
      );
    });
  }

  Future<bool> _pumpSession(_ParallelSession session) async {
    if (_disposed ||
        !session.active ||
        session.pauseRequested ||
        session.retryMetadataPreflightDeferred ||
        session.nativeCapacityBlockedAt == _nativeCapacityRevision ||
        session.deleted) {
      return true;
    }

    if (await _parkExhaustedSourceVerifications(session)) return true;

    for (final part in session.parts) {
      _armPartRecoveryDeadline(session, part);
      if (part.startControlRecoveryPending && part.pendingStartLeaseTimer == null) {
        _armPendingStartLease(session, part);
      }
    }

    while (!_disposed &&
        session.active &&
        !session.pauseRequested &&
        !session.deleted) {
      if (session.currentBatchRemaining == 0) {
        if (session.currentBatchPendingIds.isNotEmpty) return true;
        if (session.rampBatchIndex < session.rampBatches.length) {
          session.currentBatchRemaining =
              session.rampBatches[session.rampBatchIndex++];
        } else {
          // Slow start reached its safe ceiling. Keep the pipeline full by
          // replacing completed or backing-off ranges one-for-one, never
          // exceeding that cap.
          session.slowStartComplete = true;
          final sessionAvailable =
              session.connectionCeiling -
              _occupiedConnectionsForSession(session);
          if (sessionAvailable <= 0) return true;
          final remaining = _launchablePartCount(session);
          if (remaining <= 0) return true;
          session.currentBatchRemaining = remaining < sessionAvailable
              ? remaining
              : sessionAvailable;
        }
      }

      final globalAvailable = _connectionBudget - _occupiedConnectionCount;
      final sessionAvailable =
          session.connectionCeiling - _occupiedConnectionsForSession(session);
      final available = globalAvailable < sessionAvailable
          ? globalAvailable
          : sessionAvailable;
      if (available <= 0) return true;

      final launchCount = session.currentBatchRemaining < available
          ? session.currentBatchRemaining
          : available;
      final parts = _launchableParts(session)
          .take(launchCount)
          .toList(growable: false);

      // Every unlaunched range may currently be inside its recovery backoff.
      // Preserve the batch count and sleep until one timer makes work eligible;
      // otherwise a tight microtask pump can spin at 0 B/s.
      if (parts.isEmpty) return true;

      for (final part in parts) {
        if (_disposed || session.pauseRequested || !session.active) return true;
        // Rollback/recovery can clear an in-flight verification marker. Its
        // saved bytes still forbid a new writer until their identity is proven.
        if (await _durablePartBytes(part) == part.size) {
          if (await _adoptOrVerifyExactSizePart(
            session,
            part,
            settleNativeOwner: false,
          )) {
            continue;
          }
          await _pause(session);
          return false;
        }
        final record = await recordForId(part.task.taskId);
        final progress = record?.progress ?? 0;
        if (progress > part.progress && progress <= 1) {
          part.progress = progress;
        }
        // A child DB checkpoint at 0.999 is the same native sentinel as the
        // callback. Preserve it as a resume/recovery hint, but never turn it
        // into credited bytes. Ordinary (< 0.999) checkpoints remain useful.
        if (progress > part.credibleProgress &&
            progress < kParallelNativeCompletionSentinel) {
          part.credibleProgress = progress;
        }

        if (failureMetadataResolver != null && part.attemptGeneration > 0 &&
            part.retryNotBefore == null) {
          // A background offer may have been minted while reading disk/DB.
          // Leave that exact native claim alone. Otherwise fence new offers
          // synchronously for this attempt before the read-only lookup awaits.
          if (_hasActiveNativeClaimOffer(part)) continue;
          part.pendingRetryMetadataGeneration ??= part.attemptGeneration;
          final request = TaskStatusUpdate(part.task, TaskStatus.failed);
          final failure = await _resolvePartFailure(
            session, part, request, deferBackgroundPreflight: true,
          );
          if (failure == null) return session.retryMetadataPreflightDeferred;
          if (!identical(failure, request)) {
            final recovering = await _schedulePartRecovery(
              session, part, failure: failure, metadataResolved: true,
            );
            await _persist(session);
            if (!recovering) return false;
            continue;
          }
        }

        // Give every native enqueue a durable attempt token. Retried/resumed
        // workers keep the same taskId/Range but never the same generation.
        final attemptCheckpointChanged = _preparePartAttempt(session, part);
        if (attemptCheckpointChanged || part.retryCheckpointPending) {
          await _persist(session);
        }

        // Parallel session pumps can consume capacity while this pump awaits
        // record/manifest IO. Revalidate immediately before the synchronous
        // reservation so stale availability can never overbook the global or
        // per-session connection budget.
        if (_disposed || !session.active || session.pauseRequested || session.deleted) {
          return true;
        }
        if (_occupiedConnectionCount >= _connectionBudget ||
            _occupiedConnectionsForSession(session) >=
                session.connectionCeiling) {
          return true;
        }

        // Reserve before enqueueing to close the enqueue->running race. This
        // also keeps 5 episodes x 16 parts from becoming 80 native requests.
        part.launched = true;
        _activeConnectionIds.add(part.task.taskId);
        session.currentBatchPendingIds.add(part.task.taskId);
        session.currentBatchRemaining--;

        void rollbackUnownedReservation() =>
            _rollbackPendingStartReservation(session, part);

        bool started;
        final startForegroundEpoch = _nativeForegroundEpoch;
        final startedInBackground = nativeAssemblyBackgrounded?.call() == true;
        final claimRevision = _nativeCapacityRevision;
        _admissionsInFlight.add(part.task.taskId);
        try {
          started = await startPart(part.task, part.progress, part.size);
        } on NativeRangeCapacityDeferred {
          // The session FIFO still owns this exact start; it did not consume a
          // transport attempt. Preserve generation, bytes, and retry history.
          _rollbackPendingStartReservation(session, part, signalNativeCapacity: false);
          if (!_disposed && session.active && !session.pauseRequested && !session.deleted) {
            _deferNativeCapacity(session, claimRevision);
          }
          return true;
        } catch (error) {
          // A background control-channel timeout is not proof of failed
          // enqueue or absent native ownership. Keep the exact writer slot
          // until inventory and the previous attempt's retry metadata agree.
          if (error is TimeoutException && failureMetadataResolver != null &&
              livePartIds != null && !_disposed && session.active &&
              !session.pauseRequested && !session.deleted &&
              (startedInBackground || startForegroundEpoch != _nativeForegroundEpoch ||
                  nativeAssemblyBackgrounded?.call() == true)) {
            part.startControlRecoveryPending = true;
            part.pendingRetryMetadataGeneration ??= part.attemptGeneration;
            part.retryCheckpointPending = true;
            _recordDiagnostic('parallel.startControlRecoveryDeferred', {
              'taskId': session.task.taskId,
              'childTaskId': part.task.taskId,
              'attemptGeneration': part.attemptGeneration,
            });
            try {
              await _persist(session);
            } catch (_) {
              await _parkPartFailure(session, part,
                  TaskStatusUpdate(part.task, TaskStatus.failed),
                  metadataResolved: false);
              return true;
            }
            _armPendingStartLease(session, part);
            return true;
          }
          // The task was never handed to native IO. This is a local enqueue
          // failure, not evidence that the origin cannot sustain the current
          // connection level. Restoring/capping slow-start here can pin the
          // session at its already-active connection count and silently prevent
          // this Range from ever being retried.
          rollbackUnownedReservation();
          final recovering = await _schedulePartRecovery(session, part);
          await _persist(session);
          try {
            if (recovering) await _status(session, TaskStatus.running);
          } catch (_) {}
          return true;
        } finally {
          _admissionsInFlight.remove(part.task.taskId);
        }
        if (!started) {
          // A false enqueue result has no native owner. Retry it only when the
          // transport did not already classify the attempt as terminal. Range
          // refresh/reconcile/disk failures belong to the logical parent; an
          // unconditional child retry here used to relaunch the same expired
          // signed URL forever.
          rollbackUnownedReservation();
          if (part.pendingWideNativeReceipt != null) {
            await _persist(session);
            _scheduleSettledRange(session);
            return true;
          }
          final shouldRecover =
              shouldRecoverFailedStart?.call(part.task.taskId) ?? true;
          if (!shouldRecover) {
            _recordDiagnostic('parallel.childStartParked', {
              'taskId': part.task.taskId,
              'parentTaskId': session.task.taskId,
            });
            await _pause(session);
            return true;
          }
          final recovering = await _schedulePartRecovery(session, part);
          await _persist(session);
          if (recovering) await _status(session, TaskStatus.running);
          return true;
        }

        _armTailStallWatch(session, part);

        // On process recovery a child may already be owned by native IO, so a
        // fresh running callback is not guaranteed.
        if (record != null &&
            (record.status == TaskStatus.running ||
                record.status == TaskStatus.waitingToRetry)) {
          _markConnectionReady(session, part);
        } else {
          _armPendingStartLease(session, part);
        }
      }

      if (session.currentBatchRemaining > 0) return true;
      if (session.currentBatchPendingIds.isNotEmpty) return true;
    }
    return true;
  }

  void _markConnectionReady(_ParallelSession session, _DownloadPart part) {
    part.startControlRecoveryPending = false;
    _cancelPendingStartLease(part);
    if (!session.currentBatchPendingIds.remove(part.task.taskId)) return;
    if (session.currentBatchRemaining == 0 &&
        session.currentBatchPendingIds.isEmpty) {
      if (!session.slowStartComplete) {
        final active = _activeConnectionsForSession(session);
        if (active > session.lastHealthyConnections) {
          session.lastHealthyConnections = active;
        }
        if (session.rampBatchIndex >= session.rampBatches.length) {
          session.slowStartComplete = true;
        }
      }
      _schedulePumpAll();
    }
  }

  void _cancelTailStallWatch(_DownloadPart part) {
    part.tailStallTimer?.cancel();
    part.tailStallTimer = null;
  }

  void _releaseConnection(_DownloadPart part) {
    part.startControlRecoveryPending = false;
    part.lastProgressAdvanceAt = null;
    part.recoveryTimer?.cancel();
    part.recoveryTimer = null;
    _cancelPendingStartLease(part);
    _cancelTailStallWatch(part);
    _releaseActiveConnection(part.task.taskId);
    part.launched = false;
    part.speed = 0;
    _schedulePumpAll();
    final session = _children[part.task.taskId];
    if (session != null && _activeConnectionsForSession(session) == 0 &&
        (session.sourceRefreshPending || session.fullBodyCancellationPending)) {
      unawaited(
        session
            .serialize(() async {
              if (session.fullBodyCancellationPending) {
                await _settlePendingFullBodyCancellation(session);
              } else {
                await _completePendingSourceRefresh(session);
              }
            })
            .catchError((Object _, StackTrace __) {}),
      );
    }
  }

  Future<void> _settlePendingFullBodyCancellation(
    _ParallelSession session,
  ) async {
    if (_disposed ||
        session.deleted ||
        !session.fullBodyCancellationPending ||
        _activeConnectionsForSession(session) != 0)
      return;
    // Retain the full body and checkpoint until exclusive publication can retry.
    // A held fallback must not keep publishing running truth with no owners.
    await _pause(session);
  }

  Future<void> _completePendingSourceRefresh(_ParallelSession session) async {
    if (_disposed || session.deleted || !session.sourceRefreshPending ||
        _activeConnectionsForSession(session) != 0) return;
    if (!await _pause(session)) return;
    session.sourceRefreshPending = false;
    onSourceRefreshNeeded?.call(session.task.taskId);
  }

  void _armTailStallWatch(_ParallelSession session, _DownloadPart part) {
    if (_disposed ||
        !session.active ||
        session.pauseRequested ||
        session.deleted ||
        part.complete ||
        !part.launched ||
        part.progress < kParallelNativeCompletionSentinel ||
        part.progress >= 1) {
      _cancelTailStallWatch(part);
      return;
    }

    final observedProgress = part.credibleProgress;
    if (part.tailStallTimer != null &&
        observedProgress <= part.tailWatchProgress) {
      return;
    }

    _cancelTailStallWatch(part);
    part.tailWatchProgress = observedProgress;
    final generation = session.generation;
    part.tailStallTimer = Timer(tailStallDelay, () {
      part.tailStallTimer = null;
      unawaited(
        session.serialize(() async {
          if (_disposed ||
              !session.active ||
              session.pauseRequested ||
              session.deleted ||
              session.generation != generation ||
              part.complete ||
              !part.launched) {
            return;
          }
          if (nativeAssemblyBackgrounded?.call() == true) {
            _armTailStallWatch(session, part);
            return;
          }
          if (part.credibleProgress > observedProgress) {
            _armTailStallWatch(session, part);
            return;
          }
          await _recoverTailStall(session, part);
        }),
      );
    });
  }

  void _notifyPausedDrainSettled(_ParallelSession session) {
    if (session.active || _activeConnectionsForSession(session) > 0) return;
    _recordDiagnostic('parallel.pauseDrainSettled', {
      'taskId': session.task.taskId,
    });
    onPausedDrainSettled?.call(session.task.taskId);
  }

  Future<void> _afterAdoptedPart(_ParallelSession session) async {
    final allComplete = session.parts.every((child) => child.complete);

    // Exact child completion is already durable in both the part file and the
    // package TaskRecord. While a parent is actively transferring, coalesce
    // manifest updates instead of fsyncing the full checkpoint once per Range.
    // Restore revalidates exact part files before launching anything, so a
    // process loss inside this short window cannot re-download completed data.
    if (allComplete || !session.active) {
      try {
        await _persist(session);
      } on FileSystemException catch (error) {
        if (!_isInsufficientStorageError(error)) rethrow;
        final target = File(await session.task.filePath());
        await _handleAssemblyStorageFailure(
          session,
          File('${target.path}.assembling'),
          error: error,
        );
        return;
      }
    } else {
      _scheduleProgressPersist(session);
    }

    if (allComplete) {
      await _assemble(session);
    } else {
      _queueProgressiveAssembly(session);
      _scheduleAggregateProgress(session);
      // Most adoption paths release a connection (which already schedules a
      // pump), but stalled-tail recycling can clear native ownership directly.
      // Keep this completion-boundary wake-up so that rare path cannot strand
      // queued tail work. This is not a steady-progress callback.
      _schedulePumpAll();
      _notifyPausedDrainSettled(session);
    }
  }

  /// A tail child that is still marked live but has made no forward progress
  /// must not own the final slot forever. First settle/pause the same child and
  /// preserve its native resume data. If that exact worker returns but remains
  /// stuck, recycle only that immutable Range; all completed sibling ranges are
  /// left untouched.
  Future<void> _recoverTailStall(
    _ParallelSession session,
    _DownloadPart part,
  ) async {
    if (_disposed || !session.active || session.pauseRequested ||
        session.deleted || part.complete) {
      return;
    }
    if (nativeAssemblyBackgrounded?.call() == true) {
      _armTailStallWatch(session, part);
      return;
    }

    if (await _adoptOrVerifyExactSizePart(
      session,
      part,
      settleNativeOwner: part.launched,
    )) {
      await _afterAdoptedPart(session);
      return;
    }

    if (session.pauseRequested) return;
    if (!part.tailRecoveryAttempted) {
      part.tailRecoveryAttempted = true;
      try {
        await pausePart(part.task);
      } catch (_) {
        // Do not free/reuse the Range while the previous native writer may
        // still own it. Keep the same child live and retry settlement later.
        part.tailRecoveryAttempted = false;
        _armTailStallWatch(session, part);
        return;
      }

      if (!await _pausedNativeOwnerSettled(part)) {
        _armTailStallWatch(session, part);
        return;
      }
      if (await _adoptOrVerifyExactSizePart(
        session,
        part,
        settleNativeOwner: false,
      )) {
        await _afterAdoptedPart(session);
        return;
      }
      final file = File(await part.task.filePath());
      if (await file.exists() && await file.length() == part.size) {
        await _pause(session);
        return;
      }

      _stabilizeSessionForRecovery(session);
      final recovering = await _schedulePartRecovery(session, part);
      await _persist(session);
      if (recovering) await _status(session, TaskStatus.running);
      return;
    }

    await _recycleStalledTailRange(session, part);
  }

  Future<void> _recycleStalledTailRange(
    _ParallelSession session,
    _DownloadPart part,
  ) async {
    final destinationPath = await part.task.filePath();
    final candidate = await findPartialDownloadFile(
      destinationPath: destinationPath,
    );
    final partial = candidate == null
        ? null
        : (file: candidate, bytes: await candidate.length());
    var savedBytes = partial?.bytes ?? 0;
    final priorBackup = File('$destinationPath.aw-tail-recovery');
    File? backup;
    if (await priorBackup.exists()) {
      final bytes = await priorBackup.length();
      if (bytes > 0 && bytes <= part.size) backup = priorBackup;
    }

    // cancelTasksWithIds may remove URLSession's child file. Preserve a visible
    // prefix outside the plugin's temp names, then restore it under the same
    // child path so DownloadRangeTransfer can append only the missing suffix.
    if (savedBytes > 0 && savedBytes < part.size && partial != null) {
      try {
        if (backup == null || await backup.length() < savedBytes) {
          await partial.file.copy(priorBackup.path);
          backup = priorBackup;
        }
      } catch (_) {
        // An earlier failed-cancel snapshot remains recovery evidence.
      }
    } else if (savedBytes > part.size) {
      // An oversized child is not a safe prefix of its immutable Range.
      savedBytes = 0;
    }

    if (session.pauseRequested) return;
    try {
      await cancelParts(<String>[part.task.taskId]);
    } catch (_) {
      // Unknown cancellation outcome means ownership is still unsettled.
      // Preserve the active lease and never expose this Range to a new writer.
      _armTailStallWatch(session, part);
      return;
    }

    _cancelTailStallWatch(part);
    _releaseActiveConnection(part.task.taskId);
    part.launched = false;
    part.speed = 0;
    session.currentBatchPendingIds.remove(part.task.taskId);

    if (backup != null) {
      try {
        if (await backup.exists()) {
          final destination = File(destinationPath);
          await destination.parent.create(recursive: true);
          await backup.copy(destination.path);
          await backup.delete();
        }
      } catch (_) {}
    }

    final restored = await canonicalizePartialDownloadFile(
      destinationPath: destinationPath,
    );
    savedBytes = restored?.bytes ?? 0;
    if (savedBytes == part.size && part.size > 0) {
      if (await _adoptOrVerifyExactSizePart(
        session,
        part,
        settleNativeOwner: false,
      )) {
        await _afterAdoptedPart(session);
      } else {
        await _pause(session);
      }
      return;
    }
    if (savedBytes < 0 || savedBytes > part.size) savedBytes = 0;

    // If native resume data/temp bytes are genuinely inaccessible, zero means
    // re-fetch only this one immutable Range. Never restart the parent episode
    // or any of its already-completed siblings.
    part.progress = part.size > 0 ? savedBytes / part.size : 0;
    part.credibleProgress = part.progress;
    session.setDurableBytes(part, savedBytes);
    part.recoveryAttempts = 0;
    await saveRecord(
      TaskRecord(part.task, TaskStatus.paused, part.progress, part.size),
    );
    onPartProgress(
      session.task.taskId,
      part.task.taskId,
      part.credibleProgress,
    );
    await _persist(session);
    _stabilizeSessionForRecovery(session);
    final recovering = await _schedulePartRecovery(session, part);
    await _persist(session);
    if (recovering) await _status(session, TaskStatus.running);
  }

  /// Adopt a range whose complete callback was lost after every requested byte
  /// already reached the destination file. If native still owns the task, ask
  /// it to pause/finalize first; then verify the exact byte count again before
  /// changing durable state. Never infer completion from 99% alone.
  Future<bool> _pausedNativeOwnerSettled(_DownloadPart part) async {
    final lookup = livePartIds;
    if (lookup == null) return true;
    try {
      return !(await lookup()).contains(part.task.taskId);
    } catch (_) {
      return false;
    }
  }

  void _cancelSourceVerification(_DownloadPart part) {
    final pending = part.sourceVerification;
    if (pending == null) return;
    part.sourceVerification = null;
    pending.cancelled.complete();
    try {
      cancelPartSourceVerification?.call(part.task.taskId);
    } catch (_) {
      // Cancellation cannot prevent the logical fence/control from settling.
    }
  }

  void _queueSourceVerification(
    _ParallelSession session,
    _DownloadPart part,
    File file, {
    Duration grace = kParallelProgressCoalesceDelay,
  }) {
    final verifier = verifyPartSource;
    if (verifier == null ||
        part.sourceVerification != null ||
        !session.active ||
        session.pauseRequested ||
        session.deleted) {
      return;
    }
    final pending = _PartSourceVerification();
    final generation = session.generation;
    final attempt = part.attemptGeneration;
    final task = part.task;
    part.sourceVerification = pending;
    _nativeClaimOffers.remove(task.taskId);
    _markConnectionReady(session, part);
    _releaseConnection(part);
    _recordDiagnostic('parallel.sourceVerificationQueued', {
      'taskId': session.task.taskId,
      'childTaskId': task.taskId,
      'attemptGeneration': attempt,
    });

    bool current() =>
        !_disposed &&
        !session.deleted &&
        session.active &&
        !session.pauseRequested &&
        !part.complete &&
        session.generation == generation &&
        part.attemptGeneration == attempt &&
        part.task.url == task.url &&
        identical(part.sourceVerification, pending);

    Future<void> run() async {
      var delay = grace;
      // Probes and backoff never hold the control/callback queue. A failed
      // attempt releases its connection before waiting, so other saved ranges
      // and healthy native siblings can make progress instead of being paused.
      for (var probeAttempt = 1; probeAttempt <= 3; probeAttempt++) {
        await Future.any<void>([
          Future<void>.delayed(delay),
          pending.cancelled.future,
        ]);
        if (!current()) return;
        while (_verificationConnections.length >= 2 ||
            _occupiedConnectionCount >= _connectionBudget ||
            _occupiedConnectionsForSession(session) >=
                session.connectionCeiling) {
          await Future.any<void>([
            _connectionsChanged.future,
            pending.cancelled.future,
          ]);
          if (!current()) return;
        }
        _verificationConnections[pending] = session;
        final watch = Stopwatch()..start();
        FileStat? before;
        String? trustedRemoteDigest;
        Object? failure;
        const rejected = (matches: false, validator: null);
        final verification = Future.sync(() async {
          try {
            before = await file.stat();
            if (!current()) return rejected;
            await session.serialize(() async {
              if (current() && !session.parentRunningReported) {
                await _status(session, TaskStatus.running);
              }
            });
            if (!current()) return rejected;
            _recordDiagnostic('parallel.sourceVerificationStarted', {
              'taskId': session.task.taskId,
              'childTaskId': task.taskId,
              'attemptGeneration': attempt,
              'retryAttempt': probeAttempt,
            });
            // A sibling may have pinned identity while this range backed off.
            // Reuse the latest qualified If-Range header on the retry.
            if (session.needsWideOriginProof(part)) {
              final verifyAndDigest = verifyPartSourceDigest;
              if (verifyAndDigest == null) {
                throw const DownloadSourceVerificationException(reason: DownloadSourceVerificationFailure.invalidResponse);
              }
              return await verifyAndDigest(part.task, file, part.size, session.size,
                  (digest) => trustedRemoteDigest = digest);
            }
            return await verifier(part.task, file, part.size, session.size);
          } catch (error) {
            failure = error;
            return rejected;
          } finally {
            // Cancellation fences the result immediately, but the resource
            // stays reserved until its actual IO has settled.
            _releaseVerificationConnection(pending);
          }
        });
        final evidence = await Future.any<({bool matches, String? validator})>([
          verification,
          pending.cancelled.future.then((_) => rejected),
        ]);
        if (!current()) return;
        var retry = false;
        await session.serialize(() async {
          if (!current()) return;
          // Concurrent probes can start before either pins a validator. A
          // missing validator after a sibling pins one is unavailable evidence,
          // not a contradictory identity that warrants canceling healthy IO.
          final error = failure ??
              (evidence.matches && session.resourceValidator != null &&
                      evidence.validator == null
                  ? const DownloadSourceVerificationException(
                      reason: DownloadSourceVerificationFailure.invalidResponse,
                    )
                  : null);
          if (error != null) {
            final reason = switch (error) {
              DownloadSourceVerificationException() => error.reason.name,
              TimeoutException() => 'timeout',
              SocketException() || HttpException() => 'network',
              FileSystemException() => 'localFile',
              _ => 'unknown',
            };
            final retryable = switch (error) {
              DownloadSourceVerificationException() => error.retryable,
              TimeoutException() ||
              SocketException() ||
              HttpException() => true,
              _ => false,
            };
            _recordDiagnostic('parallel.sourceVerificationSettled', {
              'taskId': session.task.taskId,
              'childTaskId': task.taskId,
              'attemptGeneration': attempt,
              'retryAttempt': probeAttempt,
              'durationMs': watch.elapsedMilliseconds,
              'result': false,
              'reason': reason,
              'retryable': retryable,
              if (error is DownloadSourceVerificationException &&
                  error.httpStatus != null)
                'httpStatus': error.httpStatus,
              if (error is DownloadSourceVerificationException) ...{
                if (error.verifiedBytes != null)
                  'verifiedBytes': error.verifiedBytes,
                if (error.phase != null)
                  'verificationPhase': error.phase!.name,
                if (error.timeoutKind != null)
                  'timeoutKind': error.timeoutKind!.name,
              },
            });
            if (error is DownloadSourceVerificationException &&
                error.reason == DownloadSourceVerificationFailure.http &&
                isDownloadUrlRefreshStatus(error.httpStatus, include404: true)) {
              // A lost completion callback can leave an exact saved range that
              // needs this probe after its signed URL has expired. Renew through
              // the same ownership-fenced path as a native HTTP failure; merely
              // exhausting the probe traps every Resume on the expired source.
              await _parkPartFailure(
                session,
                part,
                TaskStatusUpdate(part.task, TaskStatus.failed).copyWith(
                  responseStatusCode: error.httpStatus,
                ),
              );
              return;
            }
            retry = retryable && probeAttempt < 3;
            if (retry) {
              delay = sourceVerificationRetryDelay * (1 << (probeAttempt - 1));
              _recordDiagnostic('parallel.sourceVerificationRetryScheduled', {
                'taskId': session.task.taskId,
                'childTaskId': task.taskId,
                'reason': reason,
                'retryAttempt': probeAttempt + 1,
                'delayMs': delay.inMilliseconds,
              });
            } else {
              // Unknown evidence never authorizes adoption or replacement.
              // Keep its launch fence until other useful work finishes, then
              // checkpoint a retryable pause without canceling healthy ranges.
              pending.exhausted = true;
              _recordDiagnostic('parallel.sourceVerificationExhausted', {
                'taskId': session.task.taskId,
                'childTaskId': task.taskId,
                'reason': reason,
                'retryAttempt': probeAttempt,
              });
              await _parkExhaustedSourceVerifications(session);
            }
            return;
          }

          final after = await file.stat();
          if (!current()) return;
          final pinned = session.resourceValidator;
          final fileUnchanged =
              before?.type == FileSystemEntityType.file &&
              before?.size == part.size &&
              after.type == before?.type &&
              after.size == before?.size &&
              after.modified == before?.modified &&
              after.changed == before?.changed;
          final valid =
              evidence.matches &&
              (!session.needsWideOriginProof(part) ||
                  (trustedRemoteDigest != null && _settledDiscoveryDigest.hasMatch(trustedRemoteDigest!) &&
                   evidence.validator != null && downloadIfRangeValidator({'etag': evidence.validator!}) != null)) &&
              fileUnchanged &&
              (pinned == null || evidence.validator == pinned);
          _recordDiagnostic('parallel.sourceVerificationSettled', {
            'taskId': session.task.taskId,
            'childTaskId': task.taskId,
            'attemptGeneration': attempt,
            'retryAttempt': probeAttempt,
            'durationMs': watch.elapsedMilliseconds,
            'result': valid,
            'reason': valid
                ? 'verified'
                : !fileUnchanged
                ? 'localFileChanged'
                : 'sourceMismatch',
            'retryable': false,
          });
          if (!valid) {
            // A changed file or positively mismatched source must fail closed.
            pending.needsPause = true;
            if (!await _pause(session)) _scheduleCoordinatorRecovery(session);
            return;
          }
          if (pinned == null && evidence.validator != null) {
            session.resourceValidator = evidence.validator;
            _applyPinnedValidatorToPendingParts(session);
          }
          final owners = livePartIds == null
              ? <String>{}
              : await livePartIds!();
          if (!current()) return;
          if (await _adoptOrVerifyExactSizePart(
            session,
            part,
            settleNativeOwner: owners.contains(task.taskId),
            verifiedSource: true,
            verifiedFileState: before,
            verifiedRemoteDigest: trustedRemoteDigest,
            canCommit: current,
          )) {
            await _afterAdoptedPart(session);
          } else {
            if (!current()) return;
            pending.needsPause = true;
            if (!await _pause(session)) _scheduleCoordinatorRecovery(session);
          }
        });
        if (!retry) return;
      }
    }

    unawaited(
      run().catchError((Object error, StackTrace _) async {
        _releaseVerificationConnection(pending);
        await session.serialize(() async {
          if (!current()) return;
          _recordDiagnostic('parallel.sourceVerificationSettled', {
            'taskId': session.task.taskId,
            'childTaskId': task.taskId,
            'attemptGeneration': attempt,
            'result': false,
            'reason': error is FileSystemException ? 'localFile' : 'unknown',
            'retryable': false,
          });
          pending.needsPause = true;
          if (!await _pause(session)) _scheduleCoordinatorRecovery(session);
        });
      }),
    );
  }

  Future<bool> _parkExhaustedSourceVerifications(
    _ParallelSession session,
  ) async {
    if (!session.active ||
        session.pauseRequested ||
        session.deleted ||
        !session.parts.any(
          (part) => part.sourceVerification?.exhausted ?? false,
        ) ||
        session.parts.any(
          (part) =>
              !part.complete && !(part.sourceVerification?.exhausted ?? false),
        )) {
      return false;
    }
    // No useful sibling transfer or probe remains. Preserve the exact files
    // and expose a settled pause so Resume can attempt verification again.
    if (!await _pause(session, preserveLiveParts: true)) {
      _scheduleCoordinatorRecovery(session);
    }
    return true;
  }

  /// True also means an exact-size file is fenced for asynchronous source
  /// verification. Callers must not retry, discard or adopt that range early.
  Future<bool> _adoptOrVerifyExactSizePart(
    _ParallelSession session,
    _DownloadPart part, {
    required bool settleNativeOwner,
    bool verifiedSource = false,
    FileStat? verifiedFileState,
    String? verifiedRemoteDigest,
    bool Function()? canCommit,
  }) async {
    if (session.deleted) return false;
    if (part.pendingWideNativeReceipt != null) {
      _scheduleSettledRange(session);
      return true;
    }
    if (part.sourceVerification != null && !verifiedSource) return true;
    final path = await part.task.filePath();
    final saved = part.launched
        ? null
        : await canonicalizePartialDownloadFile(destinationPath: path);
    final file = saved?.file ?? File(path);
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() != part.size) {
      return false;
    }
    final requiresWideReceipt = !part.complete && session.hasWideNativeReceipt(part);
    // Persisted complete legacy checkpoints retain their completion authority.
    if (!part.complete && !requiresWideReceipt && verifyPartSource == null) return false;

    if (settleNativeOwner) {
      try {
        await pausePart(part.task);
      } catch (_) {
        return false;
      }
      if (!await _pausedNativeOwnerSettled(part)) return false;
    }

    if (!await file.exists() || await file.length() != part.size) return false;
    if (requiresWideReceipt) {
      // No alternate temp name or downloaded source probe grants native wide
      // provenance. Even if this came from disk reconciliation rather than a
      // callback, the original private COW receipt must match its exact owner.
      await _queueWideNativeReceipt(session, part);
      return true;
    }
    if (!part.complete && !verifiedSource) {
      if (!session.active || session.pauseRequested) return false;
      _queueSourceVerification(session, part, file);
      return part.sourceVerification != null;
    }
    if (!await file.exists() || await file.length() != part.size) return false;

    if (verifiedFileState != null) {
      final committed = await file.stat();
      if (committed.type != FileSystemEntityType.file ||
          committed.size != verifiedFileState.size ||
          committed.modified != verifiedFileState.modified ||
          committed.changed != verifiedFileState.changed)
        return false;
    }

    if (canCommit != null && !canCommit()) return false;
    if (session.needsWideOriginProof(part) && part.settledDigest == null && !part.complete) {
      // Only the exact generation's successful remote probe can cross this
      // boundary. Later assembly validates the stage against this same digest.
      if (!verifiedSource || verifiedRemoteDigest == null ||
          !_settledDiscoveryDigest.hasMatch(verifiedRemoteDigest)) return false;
      part.nativeFallbackDigest = verifiedRemoteDigest;
    }
    if (session.nativeIncremental && verifiedFileState != null) {
      part.incrementalSourceStamp = verifiedFileState;
    }
    _markConnectionReady(session, part);
    _releaseConnection(part);
    _cancelSourceVerification(part);
    // Crediting an existing file is not newly received native traffic. Start a
    // fresh speed window so this local adoption cannot inflate throughput/ETA.
    if (verifiedSource) _speedTelemetry.resetSpeed(session.task.taskId);
    part.complete = true;
    part.progress = 1;
    part.credibleProgress = 1;
    session.setDurableBytes(part, part.size);
    await saveRecord(TaskRecord(part.task, TaskStatus.complete, 1, part.size));
    if (reclaimSettledRangeFiles) _queueProgressiveAssembly(session);
    onPartProgress(session.task.taskId, part.task.taskId, 1);
    return true;
  }

  void _capSessionAt(_ParallelSession session, int ceiling) {
    final safe = ceiling
        .clamp(kDownloadPartsMin, kDownloadGlobalConnectionBudget)
        .toInt();
    if (safe >= session.connectionCeiling) return;
    session.connectionCeiling = safe;
    session.slowStartComplete = true;
    session.rampBatches = const <int>[];
    session.rampBatchIndex = 0;
    // Do not clear pending IDs: already-launched native children must prove
    // they recovered before the scheduler considers opening replacements.
    session.currentBatchRemaining = 0;
  }

  /// Any automatic child recovery freezes slow-start at the last proven
  /// healthy level. This prevents one interrupted batch from immediately
  /// expanding again while still allowing spare tail work to replace the
  /// backing-off connection at that safe ceiling.
  void _stabilizeSessionForRecovery(_ParallelSession session) {
    final active = _activeConnectionsForSession(session);
    final safe = session.lastHealthyConnections > 0
        ? session.lastHealthyConnections
        : (active > 0 ? active : kDownloadPartsMin);
    _capSessionAt(session, safe);
  }

  void _applyConnectionPressure(
    _ParallelSession session,
    TaskStatusUpdate update,
  ) {
    final pressure = downloadConnectionPressureFor(update);
    if (pressure == DownloadConnectionPressure.none) return;

    final active = _activeConnectionsForSession(session).clamp(1, 1 << 30);
    final growthInFlight =
        session.currentBatchPendingIds.isNotEmpty ||
        session.currentBatchRemaining > 0;
    var fallback = growthInFlight && session.lastHealthyConnections > 0
        ? session.lastHealthyConnections
        : (active <= 1 ? 1 : (active + 1) ~/ 2);
    if (fallback > session.connectionCeiling) {
      fallback = session.connectionCeiling;
    }

    if (pressure == DownloadConnectionPressure.host) {
      final learned = _connectionGovernor.learnHostCeiling(
        session.task.url,
        fallback,
      );
      onHostPressure?.call(session.task.url, learned);
      for (final sibling in _sessions.values) {
        if (!sibling.active || sibling.deleted) continue;
        if (_connectionGovernor.sameOrigin(
          sibling.task.url,
          session.task.url,
        )) {
          _capSessionAt(sibling, learned);
        }
      }
    } else {
      final learned = _connectionGovernor.learnTransferCeiling(
        session.task.url,
        fallback,
      );
      _capSessionAt(session, learned);
    }
  }

  void _scheduleDiskProgressPoll(_ParallelSession session) {
    if (_disposed || !session.active || session.deleted) return;
    if (session.diskProgressTimer != null) return;

    if (session.lastDiskObservedBytes < 0) {
      session.lastDiskObservedBytes = session.creditedBytes;
      session.lastDiskObservedAt = DateTime.now();
    }
    session.diskProgressTimer = Timer(diskProgressPollInterval, () {
      session.diskProgressTimer = null;
      if (_disposed) return;
      unawaited(
        session.serialize(() async {
          if (_disposed || !session.active || session.deleted) return;
          try {
            await _pollDiskProgress(session);
          } catch (_) {
            // This is only a fallback for missing native callbacks. A transient
            // file move/read race must never pause a healthy parent download.
          } finally {
            if (!_disposed && session.active && !session.deleted) {
              _scheduleDiskProgressPoll(session);
            }
          }
        }),
      );
    });
  }

  Future<void> _pollDiskProgress(_ParallelSession session) async {
    var changed = false;
    final now = DateTime.now();

    for (final part in session.parts) {
      // Only a native-owned child can change while the parent is active.
      // Unlaunched ranges are immutable on disk and are reconciled explicitly
      // during start/restore, so probing them every second only multiplies file
      // system calls by the total queued work-unit count.
      if (part.complete || !part.launched) continue;
      final lastAdvance = part.lastProgressAdvanceAt;
      // Disk probes are a per-child fallback. Repeated identical callbacks do
      // not postpone recovery, and a completion sentinel always gets checked.
      if (part.progress < kParallelNativeCompletionSentinel &&
          lastAdvance != null &&
          !now.isBefore(lastAdvance) &&
          now.difference(lastAdvance) < const Duration(seconds: 2)) {
        continue;
      }
      try {
        final file = File(await part.task.filePath());
        final int bytes;
        if (part.durableBytes > 0) {
          // A previously confirmed range normally still exists. One metadata
          // query supplies both the live type and length.
          final stat = await file.stat();
          if (stat.type != FileSystemEntityType.file) continue;
          bytes = stat.size;
        } else {
          // Missing is normal before the first durable sample. Keep that
          // common path on the cheaper existence-only check.
          if (!await file.exists()) continue;
          bytes = await file.length();
        }
        if (bytes <= 0 || bytes > part.size) continue;

        if (bytes == part.size &&
            await _adoptOrVerifyExactSizePart(
              session,
              part,
              settleNativeOwner: part.launched,
            )) {
          changed = true;
          continue;
        }

        if (bytes == part.size) continue;
        final diskProgress = (bytes / part.size).clamp(0.0, 1.0).toDouble();
        if (diskProgress <= part.credibleProgress) continue;

        part.credibleProgress = diskProgress;
        session.setDurableBytes(part, bytes);
        if (part.progress >= kParallelNativeCompletionSentinel ||
            diskProgress > part.progress) {
          part.progress = diskProgress;
        }
        part.recoveryAttempts = 0;
        part.tailRecoveryAttempted = false;
        if (part.launched) _markConnectionReady(session, part);
        onPartProgress(
          session.task.taskId,
          part.task.taskId,
          part.credibleProgress,
        );
        changed = true;
      } on FileSystemException {
        // URLSession may atomically move a child while it is sampled.
      }
    }

    final creditedBytes = session.creditedBytes;
    final previousBytes = session.lastDiskObservedBytes;
    final previousAt = session.lastDiskObservedAt;
    if (previousBytes >= 0 && previousAt != null) {
      final elapsedMicros = now.difference(previousAt).inMicroseconds;
      final deltaBytes = creditedBytes - previousBytes;
      if (elapsedMicros > 0 && deltaBytes > 0) {
        session.diskObservedSpeed =
            deltaBytes *
            Duration.microsecondsPerSecond /
            elapsedMicros /
            1000 /
            1000;
      } else if (deltaBytes <= 0) {
        session.diskObservedSpeed = 0;
      }
    }
    session.lastDiskObservedBytes = creditedBytes;
    session.lastDiskObservedAt = now;

    if (!changed) return;
    _scheduleProgressPersist(session);
    if (session.parts.every((part) => part.complete)) {
      await _assemble(session);
      return;
    }
    if (!session.parentRunningReported) {
      await _status(session, TaskStatus.running);
    }
    _scheduleAggregateProgress(session);
    _schedulePumpAll();
  }

  void _scheduleProgressPersist(_ParallelSession session) {
    if (_disposed || !session.active || session.deleted) return;
    session.progressPersistDirty = true;
    if (session.progressPersistTimer != null) return;

    session.progressPersistTimer = Timer(kParallelProgressPersistInterval, () {
      session.progressPersistTimer = null;
      if (_disposed) return;
      unawaited(
        session.serialize(() async {
          if (_disposed ||
              !session.active ||
              session.deleted ||
              !session.progressPersistDirty) {
            return;
          }
          session.progressPersistDirty = false;
          await _persist(session);
        }),
      );
    });
  }

  Future<void> _writeParentRecord(_ParallelSession session, TaskRecord record) {
    late final Future<void> operation;
    operation = session.parentRecordWrite.then((_) => saveRecord(record));
    session.parentRecordWrite = operation.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        _recordDiagnostic('parallel.parentRecordPersistFailed', {
          'taskId': session.task.taskId,
          'errorType': error.runtimeType.toString(),
        });
      },
    );
    return operation;
  }

  void _scheduleAggregateProgress(_ParallelSession session) {
    if (_disposed || !session.active || session.deleted) return;
    session.aggregateProgressDirty = true;
    if (session.aggregateProgressTimer != null) return;

    // Presentation must not wait behind manifest fsync/recovery bookkeeping.
    // Snapshot on the one-second clock and publish immediately; parent DB
    // writes use their own ordered chain so a stale running write can never
    // overwrite a later pause/complete record.
    session.aggregateProgressTimer = Timer(kParallelProgressCoalesceDelay, () {
      session.aggregateProgressTimer = null;
      if (_disposed ||
          !session.active ||
          session.deleted ||
          !session.aggregateProgressDirty) {
        return;
      }
      session.aggregateProgressDirty = false;
      _emitAggregateProgress(session);
    });
  }

  void _emitAggregateProgress(_ParallelSession session) {
    if (_disposed || !session.active || session.deleted) return;
    final task = session.task;
    final expectedBytes = session.size;
    // Live byte evidence can lead durable part files. Keep the raw weighted
    // progress and rounded/clamped transfer evidence distinct, but compute
    // both along with child speed in the same ordered scan.
    var weightedProgress = 0.0;
    var observedBytes = 0;
    var childSpeedBytesPerSecond = 0.0;
    for (final part in session.parts) {
      final size = part.size;
      final credible = part.credibleProgress;
      weightedProgress += size * credible;
      observedBytes += (size * credible.clamp(0.0, 1.0).toDouble())
          .round()
          .clamp(0, size)
          .toInt();
      if (!part.launched || part.complete || part.speed <= 0) continue;
      childSpeedBytesPerSecond += part.speed * 1000 * 1000;
    }
    final progress = expectedBytes <= 0
        ? 0.0
        : weightedProgress / expectedBytes;
    final timestamp = DateTime.now();
    // Only an unambiguous, fresh native byte bridge can be the fallback once
    // there are observed bytes. Stop at a second match without a temporary
    // list: its presence already rules out that fallback.
    var fallbackSpeedBytesPerSecond = childSpeedBytesPerSecond;
    if (observedBytes > 0) {
      fallbackSpeedBytesPerSecond = 0.0;
      var hasFreshBridge = false;
      for (final part in session.parts) {
        final at = part.lastNativeBridgeAt;
        if (at == null ||
            timestamp.difference(at) >= const Duration(seconds: 2) ||
            !(part.speed > 0)) {
          continue;
        }
        if (hasFreshBridge) {
          fallbackSpeedBytesPerSecond = 0.0;
          break;
        }
        hasFreshBridge = true;
        fallbackSpeedBytesPerSecond = part.speed * 1000 * 1000;
      }
    }
    final telemetry = _speedTelemetry.observe(
      taskId: task.taskId,
      transferredBytes: observedBytes,
      expectedBytes: expectedBytes,
      fallbackSpeedBytesPerSecond: fallbackSpeedBytesPerSecond,
    );
    final speed = telemetry.speedBytesPerSecond > 0
        ? telemetry.speedBytesPerSecond / 1000 / 1000
        : 0.0;
    final timeRemaining = telemetry.timeRemaining;

    if (speed > 0) {
      final now = DateTime.now();
      final previousSample = session.lastHostProfileSampleAt;
      if (previousSample == null ||
          now.difference(previousSample) >=
              kParallelHostProfileSampleInterval) {
        session.lastHostProfileSampleAt = now;
        onHostSample?.call(
          task.url,
          _activeConnectionsForSession(session).clamp(1, 1 << 30),
          speed * 1000 * 1000,
        );
      }
    }

    DateTime? latestNativeAt;
    var nativeWrittenBytes = 0;
    var activeConnections = 0;
    var durableBytes = 0;
    var hasNativeByteEvidence = false;
    // This diagnostic snapshot still happens after the host sample callback.
    for (final part in session.parts) {
      if (_ownsActiveConnection(part)) activeConnections++;
      durableBytes += part.durableBytes;
      final at = part.lastNativeBridgeAt;
      if (at != null &&
          (latestNativeAt == null || at.isAfter(latestNativeAt))) {
        latestNativeAt = at;
      }
      if (at != null && part.lastNativeBridgeBytes >= 0) {
        hasNativeByteEvidence = true;
        nativeWrittenBytes += part.lastNativeBridgeBytes
            .clamp(0, part.size)
            .toInt();
      }
    }
    int? ageMs(DateTime? at) => at == null
        ? null
        : timestamp.difference(at).inMilliseconds.clamp(0, 1 << 30).toInt();
    final liveBytes = observedBytes;

    if (liveBytes > session.lastDiagnosticLiveBytes) {
      session.lastDiagnosticAdvanceAt = timestamp;
    }
    final lastNativeAgeMs = ageMs(latestNativeAt);
    final stalledForMs = ageMs(session.lastDiagnosticAdvanceAt);

    final lastHeartbeat = session.lastDiagnosticHeartbeatAt;
    if (lastHeartbeat == null ||
        timestamp.difference(lastHeartbeat) >= const Duration(seconds: 5)) {
      session.lastDiagnosticHeartbeatAt = timestamp;
      _recordDiagnostic('parallel.heartbeat', {
        'taskId': task.taskId,
        'liveBytes': liveBytes,
        'durableBytes': durableBytes,
        'diskBytes': session.lastDiskObservedBytes >= 0
            ? session.lastDiskObservedBytes
            : durableBytes,
        if (hasNativeByteEvidence) 'nativeWrittenBytes': nativeWrittenBytes,
        'totalBytes': expectedBytes,
        'checkpointSequence': session.checkpointSequence,
        'configuredConnections': task.chunks,
        'activeConnections': activeConnections,
        'lastByteAgeMs': stalledForMs,
        'lastNativeCallbackAgeMs': lastNativeAgeMs,
        'lastCheckpointAgeMs': ageMs(session.lastCheckpointAt),
        'lastStatusAgeMs': ageMs(session.lastStatusAt),
        'parentActive': session.active,
        'pauseRequested': session.pauseRequested,
        'speedMBps': speed,
        'diskObservedSpeedMBps': session.diskObservedSpeed,
      });
    }

    final progressRegressed =
        session.lastDiagnosticLiveBytes >= 0 &&
        liveBytes < session.lastDiagnosticLiveBytes;
    if (progressRegressed) {
      _recordSessionAnomaly(session, 'progressRegression', {
        'liveBytes': liveBytes,
        'durableBytes': durableBytes,
      });
    } else {
      _clearSessionAnomaly(session, 'progressRegression');
    }

    final durableRegressed =
        session.lastDiagnosticDurableBytes >= 0 &&
        durableBytes < session.lastDiagnosticDurableBytes;
    if (durableRegressed) {
      _recordSessionAnomaly(session, 'durableBytesRegression', {
        'liveBytes': liveBytes,
        'durableBytes': durableBytes,
      });
    } else {
      _clearSessionAnomaly(session, 'durableBytesRegression');
    }

    if (activeConnections > task.chunks) {
      _recordSessionAnomaly(session, 'activeConnectionMismatch', {
        'configuredConnections': task.chunks,
        'activeConnections': activeConnections,
      });
    } else {
      _clearSessionAnomaly(session, 'activeConnectionMismatch');
    }

    if (activeConnections > 0 &&
        stalledForMs != null &&
        stalledForMs >= 10000) {
      _recordSessionAnomaly(session, 'progressStalled', {
        'liveBytes': liveBytes,
        'durableBytes': durableBytes,
        'lastByteAgeMs': stalledForMs,
        'activeConnections': activeConnections,
      });
    } else {
      _clearSessionAnomaly(session, 'progressStalled');
    }

    if (activeConnections > 0 &&
        lastNativeAgeMs != null &&
        lastNativeAgeMs >= 5000) {
      _recordSessionAnomaly(session, 'callbackGap', {
        'lastNativeCallbackAgeMs': lastNativeAgeMs,
        'activeConnections': activeConnections,
      });
    } else {
      _clearSessionAnomaly(session, 'callbackGap');
    }

    if (activeConnections > 0 &&
        speed <= 0 &&
        lastNativeAgeMs != null &&
        lastNativeAgeMs >= 3000) {
      _recordSessionAnomaly(session, 'speedZeroWhileActive', {
        'lastNativeCallbackAgeMs': lastNativeAgeMs,
        'activeConnections': activeConnections,
      });
    } else {
      _clearSessionAnomaly(session, 'speedZeroWhileActive');
    }

    session.lastDiagnosticLiveBytes = liveBytes;
    session.lastDiagnosticDurableBytes = durableBytes;

    onUpdate(
      TaskProgressUpdate(task, progress, expectedBytes, speed, timeRemaining),
    );
    unawaited(
      _writeParentRecord(
        session,
        TaskRecord(task, TaskStatus.running, progress, expectedBytes),
      ).catchError((Object _, StackTrace __) {}),
    );
  }

  void _scheduleCoordinatorRecovery(_ParallelSession session) {
    if (_disposed || !session.active || session.deleted) return;
    if (session.coordinatorRecoveryTimer != null) return;
    final generation = session.generation;
    session.coordinatorRecoveryTimer = Timer(recoveryDelay, () {
      session.coordinatorRecoveryTimer = null;
      if (_disposed) return;
      unawaited(
        session.serialize(() async {
          if (_disposed ||
              !session.active ||
              session.deleted ||
              session.generation != generation) {
            return;
          }
          try {
            await _restoreNativeOwnership(session);
          } catch (_) {
            _scheduleCoordinatorRecovery(session);
            return;
          }
          if (session.parts.any((part) => part.retryCheckpointPending)) {
            try {
              await _persist(session);
            } catch (_) {
              _scheduleCoordinatorRecovery(session);
              return;
            }
            if (session.parts.any((part) => part.pendingWideNativeReceipt != null)) {
              _scheduleSettledRange(session);
            }
          }
          if (session.pauseRequested && session.parts.any(
            (part) => part.pendingRetryMetadataGeneration != null,
          )) {
            if (!await _pause(session)) {
              session.pauseRequested = true;
              _scheduleCoordinatorRecovery(session);
            }
            return;
          }
          if (session.parts.any(
            (part) => part.sourceVerification?.needsPause ?? false,
          )) {
            if (!await _pause(session)) _scheduleCoordinatorRecovery(session);
            return;
          }
          if (session.readyToPublish != null) {
            await _recoverReadyPublication(session);
            if (session.active) _scheduleCoordinatorRecovery(session);
            return;
          }
          // A rejected user stop may have fenced a pending final-copy timer
          // (or in-flight copy). No network range remains to wake this parent.
          final deferredFinalCopy = session.finalSettleRetry != null &&
              session.parts.every((part) => part.complete && !part.launched);
          if ((session.waitingForSettledOwners || deferredFinalCopy ||
                  session.allRangesSettled) &&
              _canSettle(session)) {
            await _assemble(session);
            return;
          }
          if (session.fullBodyCancellationPending) {
            await _settlePendingFullBodyCancellation(session);
            if (!session.active) return;
            _scheduleCoordinatorRecovery(session);
          }
          if (session.sourceRefreshPending) {
            await _completePendingSourceRefresh(session);
            if (!session.active) return;
            _scheduleCoordinatorRecovery(session);
          }
          _scheduleDiskProgressPoll(session);
          try {
            if (!session.parentRunningReported) {
              await _status(session, TaskStatus.running);
            }
          } catch (_) {}
          try {
            await _pumpSession(session);
          } catch (_) {}
          try {
            await _persist(session);
          } catch (_) {}
          _schedulePumpAll();
        }),
      );
    });
  }

  void _schedulePumpAll() {
    if (_disposed || _pumpFuture != null) return;

    late final Future<void> pump;
    pump =
        Future<void>.microtask(() async {
              final sessions = List<_ParallelSession>.from(_sessions.values);
              await Future.wait<void>(
                sessions
                    .where((session) => session.active && !session.deleted)
                    .map(
                      (session) => session.serialize(() async {
                        if (_disposed || !session.active || session.deleted) {
                          return;
                        }
                        try {
                          if (!await _pumpSession(session)) {
                            _scheduleCoordinatorRecovery(session);
                          }
                        } catch (_) {
                          // One slow/failing session must not head-of-line block
                          // unrelated sessions. Per-session serialization still
                          // preserves ordering inside each logical download.
                          _scheduleCoordinatorRecovery(session);
                        }
                      }),
                    ),
              );
            })
            .catchError((Object _, StackTrace _) {
              // Session-level failures park their parent. An unexpected lifecycle race
              // must not become an unhandled asynchronous exception.
            })
            .whenComplete(() {
              if (identical(_pumpFuture, pump)) _pumpFuture = null;
              if (!_disposed &&
                  _occupiedConnectionCount < _connectionBudget &&
                  _sessions.values.any(_hasImmediatelyPumpableWork)) {
                _schedulePumpAll();
              }
            });
    _pumpFuture = pump;
  }

  bool _hasImmediatelyPumpableWork(_ParallelSession session) {
    if (_disposed ||
        !session.active ||
        session.pauseRequested ||
        session.retryMetadataPreflightDeferred ||
        session.nativeCapacityBlockedAt == _nativeCapacityRevision ||
        session.deleted)
      return false;
    if (_occupiedConnectionsForSession(session) >= session.connectionCeiling) {
      return false;
    }
    final launchable = _launchablePartCount(session);
    if (launchable <= 0) return false;
    if (session.currentBatchRemaining > 0) return true;
    if (session.currentBatchPendingIds.isNotEmpty) return false;
    if (session.rampBatchIndex < session.rampBatches.length) return true;
    return launchable > 0;
  }

  /// iOS writes DownloadTask bodies into URLSession-owned temporary files, so
  /// the final `.part` path can remain invisible until didFinishDownloadingTo.
  /// The native delegate bridge reports the bytes here while they are still in
  /// that temp file. This is byte evidence, not a guessed percentage: it wakes
  /// the logical parent, advances slow-start and keeps speed/progress live even
  /// when background_downloader's Dart callbacks are delayed or lost.
  Future<void> handleNativeChunkUpdate({
    required String parentTaskId,
    required String chunkTaskId,
    double? progress,
    int? writtenBytes,
    int? expectedBytes,
    int? attemptGeneration,
    double? speedBytesPerSecond,
    bool completed = false,
  }) async {
    if (_disposed) return;
    final session = _sessions[parentTaskId] ?? _children[chunkTaskId];
    if (session == null || session.deleted) return;

    await session.serialize(() async {
      if (_disposed ||
          session.deleted ||
          !identical(_sessions[session.task.taskId], session)) {
        return;
      }

      final part = session.partsByTaskId[chunkTaskId];
      if (part == null || part.complete || part.sourceVerification != null ||
          part.pendingWideNativeReceipt != null) return;
      // Native background refill tasks are created from a pre-fenced child
      // definition while Dart can be asleep. Adopt that ownership only when
      // Swift echoed the exact current attempt token. A late callback from an
      // older URLSession task can therefore never resurrect the Range.
      if (!part.launched) {
        final canAdoptNativeOwner =
            session.active &&
            !session.pauseRequested &&
            !part.sourceValidationRequired &&
            attemptGeneration != null &&
            attemptGeneration == part.attemptGeneration;
        if (!canAdoptNativeOwner) return;
        part.launched = true;
        _activeConnectionIds.add(part.task.taskId);
        _markConnectionReady(session, part);
      } else if (attemptGeneration != null &&
          part.attemptGeneration > 0 &&
          attemptGeneration != part.attemptGeneration) {
        return;
      }

      // The immutable Range in the manifest is the authority. Never trust a
      // server-reported expected length enough to credit bytes outside it.
      int? observedBytes;
      double? credible;
      if (writtenBytes != null &&
          writtenBytes >= 0 &&
          writtenBytes <= part.size) {
        observedBytes = writtenBytes;
        credible = part.size > 0 ? writtenBytes / part.size : 0;
      } else if (progress != null && progress >= 0 && progress <= 1) {
        credible = progress;
      }

      // didFinishDownloadingTo is hooked after the plugin moves the temp body
      // to our final child path. Wide completion also needs that inode's
      // authenticated native transport receipt.
      if (completed && session.hasWideNativeReceipt(part)) {
        await _queueWideNativeReceipt(session, part);
        return;
      }
      if (completed) {
        final file = File(await part.task.filePath());
        if (await file.exists() &&
            await file.length() == part.size &&
            await _adoptOrVerifyExactSizePart(
              session,
              part,
              settleNativeOwner: false,
            )) {
          await _afterAdoptedPart(session);
          return;
        }
      }

      if (credible == null) return;
      credible = credible.clamp(0.0, 1.0).toDouble();

      final previousCredible = part.credibleProgress;
      final now = DateTime.now();
      if (credible > previousCredible) {
        part.lastProgressAdvanceAt = now;
        if (speedBytesPerSecond != null && speedBytesPerSecond > 0) {
          part.speed = speedBytesPerSecond / 1000 / 1000;
        } else if (observedBytes != null &&
            part.lastNativeBridgeBytes >= 0 &&
            part.lastNativeBridgeAt != null) {
          final elapsedMicros = now
              .difference(part.lastNativeBridgeAt!)
              .inMicroseconds;
          final deltaBytes = observedBytes - part.lastNativeBridgeBytes;
          if (elapsedMicros > 0 && deltaBytes > 0) {
            part.speed =
                deltaBytes *
                Duration.microsecondsPerSecond /
                elapsedMicros /
                1000 /
                1000;
          }
        }

        part.credibleProgress = credible;
        if (part.progress >= kParallelNativeCompletionSentinel ||
            credible > part.progress) {
          part.progress = credible;
        }
        part.recoveryAttempts = 0;
        part.tailRecoveryAttempted = false;
      } else if (speedBytesPerSecond != null && speedBytesPerSecond > 0) {
        part.speed = speedBytesPerSecond / 1000 / 1000;
      }

      if (observedBytes != null) {
        part.lastNativeBridgeBytes = observedBytes;
        part.lastNativeBridgeAt = now;
      }

      if (session.active) {
        part.launched = true;
        _activeConnectionIds.add(part.task.taskId);
        _markConnectionReady(session, part);
      }

      if (credible > previousCredible || completed) {
        onPartProgress(
          session.task.taskId,
          part.task.taskId,
          part.credibleProgress,
        );
      }

      if (!session.active) return;
      if (!session.parentRunningReported) {
        await _status(session, TaskStatus.running);
      }
      _scheduleAggregateProgress(session);
    });
  }

  bool handleUpdate(TaskUpdate update) {
    if (update.task.group != kPersistentDownloadChunkGroup) return false;
    if (_disposed) return true;
    final session = _children[update.task.taskId];
    if (session == null) return true;
    final generation = session.generation;

    unawaited(
      session.serialize(() async {
        try {
          if (_disposed ||
              session.deleted ||
              !identical(_sessions[session.task.taskId], session))
            return;
          final part = session.partsByTaskId[update.task.taskId];
          if (part == null || acceptNativeTaskUpdate?.call(update.task) == false) {
            return;
          }
          final callbackAttempt = part.attemptFromCallback(update.task.metaData);
          if (callbackAttempt != null &&
              part.attemptGeneration > 0 &&
              callbackAttempt != part.attemptGeneration) {
            if (_recordsChildDiagnostics) {
              _recordDiagnostic('parallel.staleChildCallback', {
                'taskId': session.task.taskId,
                'childTaskId': part.task.taskId,
                'callbackAttempt': callbackAttempt,
                'currentAttempt': part.attemptGeneration,
              });
            }
            return;
          }
          if (update is TaskStatusUpdate && _recordsChildDiagnostics) {
            _recordDiagnostic('parallel.childState', {
              'taskId': session.task.taskId,
              'childTaskId': part.task.taskId,
              'status': update.status.name,
              'rangeStart': part.from,
              'rangeEnd': part.to,
              'attemptGeneration': part.attemptGeneration,
              'durableBytes': part.durableBytes,
              if (part.lastNativeBridgeBytes >= 0)
                'nativeWrittenBytes': part.lastNativeBridgeBytes,
              'progress': part.credibleProgress,
              'launched': part.launched,
              'nativeLive': part.launched,
              'slotReserved': _activeConnectionIds.contains(part.task.taskId),
              'completed': part.complete,
              'configuredConnections': session.task.chunks,
              'activeConnections': _activeConnectionsForSession(session),
            });
          }
          // Completion is durable; a late running/progress/retry callback must
          // never reserve its connection again or park the remaining parts.
          if (part.complete) return;
          if (part.pendingWideNativeReceipt case final pending?) {
            if (update is TaskStatusUpdate && update.status == TaskStatus.complete &&
                callbackAttempt == part.attemptGeneration) {
              final suffix = _observedWideSuffix(session, part, update);
              if (suffix != null && suffix != pending.retainedPrefix &&
                  pending.retainedPrefix != _contradictoryWideNativePrefix) {
                // A completed-file scan or the early native observer may
                // have opened a scope before the package's HTTP metadata.
                // Merge only exact-attempt suffixes; never ignore the
                // later constraint in favor of an older in-flight receipt.
                await _queueWideNativeReceipt(session, part,
                    expectedRetainedPrefix: suffix);
              } else {
                _markConnectionReady(session, part);
                _releaseConnection(part);
                _scheduleSettledRange(session);
              }
            }
            return;
          }
          // The saved file has already fenced this native writer. Late status
          // or progress must not resurrect its slot while recovery verifies it.
          if (part.sourceVerification != null &&
              !(update is TaskStatusUpdate &&
                  update.status == TaskStatus.complete))
            return;
          if (!part.launched &&
              !(update is TaskStatusUpdate &&
                  update.status == TaskStatus.complete)) {
            final canAdoptNativeOwner =
                session.active &&
                !session.pauseRequested &&
                !part.sourceValidationRequired &&
                callbackAttempt != null &&
                callbackAttempt == part.attemptGeneration;
            if (!canAdoptNativeOwner) return;
            part.launched = true;
            _activeConnectionIds.add(part.task.taskId);
            _markConnectionReady(session, part);
          }
          if (generation != session.generation &&
              !(update is TaskStatusUpdate &&
                  update.status == TaskStatus.complete))
            return;

          if (update is TaskProgressUpdate &&
              update.progress >= 0 &&
              update.progress <= 1) {
            // On iOS the URLSession bridge carries exact byte counts from the
            // temp file. background_downloader emits a second progress callback
            // for the same child. Ignore that duplicate while the byte bridge
            // is healthy; if the bridge goes quiet, plugin progress becomes the
            // fallback automatically.
            final nativeBridgeFresh =
                part.lastNativeBridgeAt != null &&
                DateTime.now().difference(part.lastNativeBridgeAt!) <
                    const Duration(seconds: 2);
            if (nativeBridgeFresh) return;

            if (session.active) {
              part.launched = true;
              _activeConnectionIds.add(part.task.taskId);
              _markConnectionReady(session, part);
            }
            final incoming = update.progress;
            final previousCredibleProgress = part.credibleProgress;

            if (incoming >= kParallelNativeCompletionSentinel) {
              // 0.999 (and a progress-only 1.0) is a native completion
              // sentinel. Keep it for exact-size adoption/watchdog recovery,
              // but do not count it as downloaded bytes.
              if (incoming > part.progress) part.progress = incoming;
            } else if (incoming > part.credibleProgress) {
              // A normal sample is byte-credible. If this connection is
              // recovering from a previously observed 0.999 sentinel, allow
              // the raw marker to move back below 0.999 so the tail watchdog
              // is canceled by genuine forward progress.
              part.credibleProgress = incoming;
              if (part.progress >= kParallelNativeCompletionSentinel ||
                  incoming > part.progress) {
                part.progress = incoming;
              }
            }

            if (part.credibleProgress > previousCredibleProgress) {
              part.lastProgressAdvanceAt = DateTime.now();
              // A recovered connection that actually writes bytes is healthy
              // again. Future interruptions start from the short backoff and
              // the tail watchdog gets a fresh grace period.
              part.recoveryAttempts = 0;
              part.tailRecoveryAttempted = false;
            }
            part.speed = update.networkSpeed > 0 ? update.networkSpeed : 0;

            // URLSession occasionally writes the complete range and reports
            // 0.999, then never delivers TaskStatus.complete. Only take over
            // when the exact requested byte count is already on disk; pausing
            // the child here settles native ownership before assembly deletes
            // the .part files.
            if (session.active &&
                incoming >= kParallelNativeCompletionSentinel &&
                await _adoptOrVerifyExactSizePart(
                  session,
                  part,
                  settleNativeOwner: part.launched,
                )) {
              await _afterAdoptedPart(session);
              return;
            }

            _armTailStallWatch(session, part);
            onPartProgress(
              session.task.taskId,
              part.task.taskId,
              part.credibleProgress,
            );
            if (session.active) {
              _scheduleAggregateProgress(session);
            }
            return;
          }

          if (update is! TaskStatusUpdate) return;

          if (session.active && update.status == TaskStatus.waitingToRetry) {
            // Only legacy/native workers created before the unified retry
            // policy should reach here. Keep their real native ownership
            // reserved, but never turn this internal state into a paused parent
            // notification. Newly created/restored child definitions use zero
            // native retries and recover through the scheduler below.
            part.launched = true;
            part.speed = 0;
            _activeConnectionIds.add(part.task.taskId);
            _applyConnectionPressure(session, update);
            _armTailStallWatch(session, part);
            await _persist(session);
            await _status(session, TaskStatus.running);
            return;
          }

          if (update.status == TaskStatus.complete) {
            if (session.hasWideNativeReceipt(part)) {
              await _queueWideNativeReceipt(session, part,
                  expectedRetainedPrefix: _observedWideSuffix(session, part, update));
              return;
            }
            final file = File(await part.task.filePath());
            final exists = await file.exists();
            final length = exists ? await file.length() : -1;

            // Some origins advertise/probe as range-capable, then answer the
            // real ranged child with a full HTTP 200. background_downloader
            // writes that full body to the child file. Gopeed keeps its resolve
            // response as a sequential fallback in this exact situation. Do
            // the equivalent here: if the child already contains the complete
            // episode, promote those bytes directly instead of throwing them
            // away and downloading the file again with one connection.
            if (exists &&
                length == session.size &&
                length != part.size &&
                await _adoptIgnoredRangeFullBody(session, part, update)) {
              return;
            }

            if (!exists || length != part.size) {
              // A completed callback with the wrong durable byte count is a
              // data-integrity boundary, not a coordinator race. Keep the
              // bytes for diagnosis/resume and park the parent deterministically.
              await _pause(session);
              return;
            }
            final acceptedStamp = session.nativeIncremental ? await file.stat() : null;
            if (!await _validateCompletedNativeRange(session, part, update)) {
              return;
            }
            _markConnectionReady(session, part);
            _releaseConnection(part);
            _cancelSourceVerification(part);
            part.incrementalSourceStamp = acceptedStamp;
            part.complete = true;
            part.progress = 1;
            part.credibleProgress = 1;
            session.setDurableBytes(part, part.size);
            await saveRecord(
              TaskRecord(part.task, TaskStatus.complete, 1, part.size),
            );
            onPartProgress(session.task.taskId, part.task.taskId, 1);

            final allComplete = session.parts.every((child) => child.complete);
            if (session.active && !allComplete) {
              // The child file + TaskRecord already make this Range durable.
              // Fold intermediate completion into the normal checkpoint timer
              // instead of fsyncing the full manifest once per child.
              _scheduleProgressPersist(session);
              _queueProgressiveAssembly(session);
            } else {
              try {
                await _persist(session);
              } on FileSystemException catch (error) {
                if (!_isInsufficientStorageError(error)) rethrow;
                final target = File(await session.task.filePath());
                await _handleAssemblyStorageFailure(
                  session,
                  File('${target.path}.assembling'),
                  error: error,
                );
                return;
              }
            }

            _notifyPausedDrainSettled(session);
            if (session.active && allComplete) {
              await _assemble(session);
            } else if (session.active) {
              _scheduleAggregateProgress(session);
            }
            return;
          }

          if (session.active && update.status == TaskStatus.running) {
            part.launched = true;
            _activeConnectionIds.add(part.task.taskId);
            _markConnectionReady(session, part);
            _armTailStallWatch(session, part);
            if (!session.parentRunningReported) {
              await _status(session, TaskStatus.running);
            }
            return;
          }

          if (!session.active &&
              (update.status == TaskStatus.failed ||
                  update.status == TaskStatus.notFound ||
                  update.status == TaskStatus.canceled ||
                  update.status == TaskStatus.paused)) {
            _markConnectionReady(session, part);
            _releaseConnection(part);
            _advancePausedPartAttempt(
              session,
              part,
              preservePauseSource: update.status == TaskStatus.paused,
            );
            await _persist(session);
            _notifyPausedDrainSettled(session);
            return;
          }

          if (session.active &&
              (update.status == TaskStatus.failed ||
                  update.status == TaskStatus.notFound ||
                  update.status == TaskStatus.canceled ||
                  update.status == TaskStatus.paused)) {
            if (session.fullBodyCancellationPending) {
              _markConnectionReady(session, part);
              _releaseConnection(part);
              _invalidatePartAttempt(session, part);
              await _persist(session);
              await _settlePendingFullBodyCancellation(session);
              return;
            }

            if (session.sourceRefreshPending) {
              _markConnectionReady(session, part);
              _releaseConnection(part);
              _invalidatePartAttempt(session, part);
              await _persist(session);
              return;
            }

            final recovering = await _schedulePartRecovery(
              session, part, failure: update, stabilizeConnections: true,
            );
            await _persist(session);
            if (recovering) await _status(session, TaskStatus.running);
          }
        } catch (_) {
          if (!_disposed && session.active && !session.deleted) {
            _scheduleCoordinatorRecovery(session);
          }
        }
      }),
    );
    return true;
  }

  Future<bool> pause(
    ParallelDownloadTask task, {
    bool preserveLiveParts = false,
    Future<void> Function()? beforePause,
  }) async {
    if (_disposed) return false;
    if (!await restore(task)) return false;
    final session = _sessions[task.taskId]!;
    // This flag is deliberately set before waiting for session.serialize(). A
    // slow-start pump may already be queued ahead of _pause; it must observe
    // the user's pause intent synchronously and stop before another enqueue.
    final previousPauseRequested = session.pauseRequested;
    interruptSourceReplacement(task.taskId);
    session.pauseRequested = true;
    for (final part in session.parts) {
      _cancelSourceVerification(part);
    }
    try {
      await beforePause?.call();
    } catch (_) {
      session.pauseRequested = previousPauseRequested;
      _schedulePumpAll();
      if ((session.finalSettleRetry != null && _canSettle(session)) ||
          (session.allRangesSettled && session.active && !session.pauseRequested)) {
        _scheduleCoordinatorRecovery(session);
      }
      rethrow;
    }
    return session.serialize(
      () async {
        // Publication may have completed while this pause waited for the
        // session queue. Its terminal record and removed checkpoint must win.
        if (!identical(_sessions[task.taskId], session)) return true;
        return _pause(session, preserveLiveParts: preserveLiveParts);
      },
    );
  }

  Future<TaskStatusUpdate?> _resolvePartFailure(
    _ParallelSession session,
    _DownloadPart part,
    TaskStatusUpdate update, {
    bool deferBackgroundPreflight = false,
    bool deferBackgroundStartRecovery = false,
  }) async {
    final resolver = failureMetadataResolver;
    if (resolver == null) return update;
    final foregroundEpoch = _nativeForegroundEpoch;
    final startedInBackground =
        (deferBackgroundPreflight || deferBackgroundStartRecovery) &&
        nativeAssemblyBackgrounded?.call() == true;
    try {
      var request = update.status == TaskStatus.failed
          ? update : update.copyWith(status: TaskStatus.failed);
      final pendingGeneration = part.pendingRetryMetadataGeneration;
      if (pendingGeneration != null) {
        final metadata = Map<String, dynamic>.from(jsonDecode(part.task.metaData) as Map)
          ..['attemptGeneration'] = pendingGeneration;
        request = request.copyWith(task: part.task.copyWith(metaData: jsonEncode(metadata)));
      }
      final resolved = await resolver(request);
      if (resolved.task.taskId != request.task.taskId ||
          _taskAttemptGeneration(resolved.task) != _taskAttemptGeneration(request.task)) {
        throw StateError('Retry metadata belongs to another attempt');
      }
      part.pendingRetryMetadataGeneration = null;
      return identical(resolved, request) ? update : resolved.copyWith(task: update.task);
    } catch (error) {
      part.pendingRetryMetadataGeneration ??= _taskAttemptGeneration(update.task);
      // This is a read-only preflight before a Dart enqueue, not a new
      // native failure. A background-delayed ACK does not authorize either
      // an early launch of this child or pausing unrelated native siblings.
      // Keep the exact old lookup token and hold Dart admission until the
      // standard recovery delay or real foreground reconciliation.
      final deferPreflight = deferBackgroundPreflight && !part.launched;
      final deferStartRecovery = deferBackgroundStartRecovery &&
          part.startControlRecoveryPending && part.launched &&
          session.currentBatchPendingIds.contains(part.task.taskId);
      if ((deferPreflight || deferStartRecovery) && error is TimeoutException &&
          !_disposed && session.active && !session.pauseRequested &&
          !session.deleted &&
          (startedInBackground || foregroundEpoch != _nativeForegroundEpoch ||
              nativeAssemblyBackgrounded?.call() == true)) {
        if (deferPreflight) session.retryMetadataPreflightDeferred = true;
        part.retryCheckpointPending = true;
        _recordDiagnostic(deferStartRecovery
            ? 'parallel.retryMetadataStartRecoveryDeferred'
            : 'parallel.retryMetadataPreflightDeferred', {
          'taskId': session.task.taskId,
          'childTaskId': part.task.taskId,
          'attemptGeneration': part.attemptGeneration,
        });
        try {
          await _persist(session);
        } catch (_) {
          // A real checkpoint failure is not a delayed platform reply. Fall
          // back to the existing fail-closed pause/ownership path, never an
          // indefinite metadata retry when durable state cannot be saved.
          session.clearRetryMetadataPreflight();
          await _parkPartFailure(session, part, update, metadataResolved: false);
          return null;
        }
        if (deferPreflight) _scheduleRetryMetadataPreflight(session);
        return null;
      }
      _recordDiagnostic('parallel.retryMetadataUnavailable', {
        'taskId': session.task.taskId,
        'childTaskId': part.task.taskId,
        'attemptGeneration': part.attemptGeneration,
      });
      await _parkPartFailure(session, part, update, metadataResolved: false);
      return null;
    }
  }

  // One read-only lookup retry per session, using the existing recovery
  // delay. Unlike generic owner reconciliation, it must not reclassify
  // healthy native siblings just because the metadata channel was delayed.
  void _scheduleRetryMetadataPreflight(_ParallelSession session) {
    if (_disposed || !session.active || session.pauseRequested ||
        session.deleted || session.retryMetadataPreflightTimer != null) return;
    final generation = session.generation;
    late final Timer timer;
    timer = Timer(recoveryDelay, () {
      unawaited(session.serialize(() async {
        if (!identical(session.retryMetadataPreflightTimer, timer)) return;
        session.retryMetadataPreflightTimer = null;
        if (_disposed || !session.active || session.pauseRequested ||
            session.deleted || session.generation != generation) return;
        // The deferred token was durably saved before arming this timer.
        // Unrelated checkpoint recovery retains its existing separate gate.
        session.clearRetryMetadataPreflight();
        _schedulePumpAll();
      }));
    });
    session.retryMetadataPreflightTimer = timer;
  }

  Future<void> _parkPartFailure(
    _ParallelSession session,
    _DownloadPart part,
    TaskStatusUpdate update, {
    bool metadataResolved = true,
  }) async {
    // Permanent client-side HTTP errors are not helped by hammering
    // the same signed URL forever. 401/403 specifically mean the logical
    // owner may be able to mint a fresh signed source; schedule that
    // outside this session serialization, then park all current workers.
    final exception = update.exception;
    final statusCode =
        update.responseStatusCode ??
        (exception is TaskHttpException
            ? exception.httpResponseCode
            : null);
    final refresh = update.status == TaskStatus.notFound ||
        isDownloadUrlRefreshStatus(statusCode, include404: true);
    session.sourceRefreshPending = refresh;
    session.pauseRequested = true;
    _markConnectionReady(session, part);
    _releaseConnection(part);
    if (await _pause(session, retryMetadataResolvedPart: metadataResolved ? part : null)) {
      if (refresh) {
        session.sourceRefreshPending = false;
        onSourceRefreshNeeded?.call(session.task.taskId);
      }
    } else if (!metadataResolved) {
      // Inventory may also be unavailable. Preserve the hold; the existing
      // bounded coordinator recovery can finish parking when ownership returns.
      session.pauseRequested = true;
      _scheduleCoordinatorRecovery(session);
    } else if (refresh) {
      // A renewal must not create another generation while siblings
      // still own this source's ranges. Terminal callbacks/reconcile
      // release this hold only after the last native owner settles.
      session.pauseRequested = true;
      _scheduleCoordinatorRecovery(session);
    }
  }

  DownloadRetryDecision _partFailureDecision(
    TaskStatusUpdate update,
    int retryIndex,
  ) {
    final exception = update.exception;
    final statusCode = update.responseStatusCode ??
        (exception is TaskHttpException ? exception.httpResponseCode : null);
    if (exception is TaskFileSystemException &&
        _isInsufficientStorageError(FileSystemException(exception.description))) {
      return planDownloadFailure(noSpaceLeft: true);
    }
    // Native interruption and unknown transport errors retain automatic
    // recovery. HTTP failures share the same policy as every other caller.
    if (update.status == TaskStatus.paused ||
        update.status == TaskStatus.canceled ||
        (update.status == TaskStatus.failed && statusCode == null)) {
      return DownloadRetryDecision(
        DownloadFailureAction.retry,
        delay: downloadRetryDelay(retryIndex: retryIndex, baseDelay: recoveryDelay),
      );
    }
    String? retryAfter;
    String? responseDate;
    for (final entry in update.responseHeaders?.entries ??
        const <MapEntry<String, String>>[]) {
      if (entry.key.toLowerCase() == 'retry-after') retryAfter = entry.value;
      if (entry.key.toLowerCase() == 'date') responseDate = entry.value;
    }
    return planDownloadFailure(
      statusCode: statusCode,
      retryIndex: retryIndex,
      retryAfter: retryAfter,
      responseDate: responseDate,
      baseDelay: recoveryDelay,
    );
  }

  bool _recoveryDeadlinePending(_DownloadPart part) =>
      part.retryNotBefore?.isAfter(DateTime.now()) ?? false;

  void _armPartRecoveryDeadline(_ParallelSession session, _DownloadPart part) {
    if (part.recoveryTimer != null || part.retryNotBefore == null ||
        part.complete || part.launched || _disposed || !session.active ||
        session.pauseRequested || session.deleted) return;
    final remaining = part.retryNotBefore!.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      part.retryNotBefore = null;
      return;
    }
    final generation = session.generation;
    // Long server waits are rechecked in bounded slices, never shortened.
    final slice = remaining > const Duration(days: 1)
        ? const Duration(days: 1) : remaining;
    part.recoveryTimer = Timer(slice, () {
      part.recoveryTimer = null;
      unawaited(session.serialize(() async {
        if (_disposed || !session.active || session.pauseRequested ||
            session.deleted || session.generation != generation || part.complete)
          return;
        _armPartRecoveryDeadline(session, part);
        _schedulePumpAll();
      }));
    });
  }

  Future<bool> _schedulePartRecovery(
    _ParallelSession session,
    _DownloadPart part, {
    TaskStatusUpdate? failure,
    bool metadataResolved = false,
    bool stabilizeConnections = false,
  }) async {
    if (part.recoveryTimer != null || part.sourceVerification != null ||
        part.pendingWideNativeReceipt != null) return true;
    if (!session.active || (session.pauseRequested && !metadataResolved) || session.deleted || _disposed || part.complete) {
      return false;
    }
    if (!part.launched && session.hasWideNativeReceipt(part) &&
        await assemblyPartMatchesLength(File(await part.task.filePath()), part.size)) {
      // A late native move during enqueue/recovery must not retire the
      // attempted generation before its receipt has been read.
      await _queueWideNativeReceipt(session, part);
      return true;
    }
    final original = failure ?? TaskStatusUpdate(part.task, TaskStatus.failed);
    final update = metadataResolved ? original : await _resolvePartFailure(session, part, original);
    // A concurrent Pause may set pauseRequested while lookup is in flight.
    // Still save the observed server deadline before the queued pause fences it.
    if (update == null || _disposed || !session.active || session.deleted) return false;
    final exception = update.exception;
    final statusCode =
        update.responseStatusCode ??
        (exception is TaskHttpException ? exception.httpResponseCode : null);
    // Some CDNs report their connection limit as 403. Only try a narrower
    // width when other ranges are demonstrably receiving this same source.
    // A repeat refusal without new bytes still takes the signed-URL refresh
    // path; this must never become an unbounded authentication retry loop.
    var receiving = 0;
    if (statusCode == 403 && part.recoveryAttempts == 0) {
      for (final sibling in session.parts) {
        if (!identical(sibling, part) &&
            sibling.launched &&
            !sibling.complete &&
            sibling.credibleProgress > 0) {
          receiving++;
        }
      }
    }
    final connectionRefusal =
        receiving > 0 && _activeConnectionsForSession(session) > receiving;
    if (connectionRefusal) {
      final learned = _connectionGovernor.learnTransferCeiling(
        session.task.url,
        receiving,
      );
      _capSessionAt(session, learned);
      _recordDiagnostic('parallel.connectionRefusalBackoff', {
        'taskId': session.task.taskId,
        'childTaskId': part.task.taskId,
        'connectionCeiling': session.connectionCeiling,
        'statusCode': statusCode,
      });
    } else if (stabilizeConnections) {
      _stabilizeSessionForRecovery(session);
    }
    final decision = connectionRefusal
        ? DownloadRetryDecision(
            DownloadFailureAction.retry,
            delay: downloadRetryDelay(
              retryIndex: part.recoveryAttempts,
              baseDelay: recoveryDelay,
            ),
          )
        : _partFailureDecision(update, part.recoveryAttempts);
    if (!decision.shouldRetry) {
      await _parkPartFailure(session, part, update);
      return false;
    }
    if (update.status == TaskStatus.failed) _applyConnectionPressure(session, update);
    _cancelPendingStartLease(part);
    _cancelTailStallWatch(part);
    final retryDelay = decision.delay;
    part.recoveryAttempts++;
    final now = DateTime.now().millisecondsSinceEpoch;
    // Saturate beyond DateTime's range; such a wait remains effectively parked.
    final deadline = (now + retryDelay.inMilliseconds).clamp(0, 8640000000000000);
    part.retryNotBefore = DateTime.fromMillisecondsSinceEpoch(deadline);
    part.retryCheckpointPending = true;
    part.speed = 0;
    _invalidatePartAttempt(session, part);

    // Backoff releases only this range's slot. Relaunch still passes through
    // the same per-session ceiling, global governor, and ownership checks.
    part.launched = false;
    _releaseActiveConnection(part.task.taskId);
    session.currentBatchPendingIds.remove(part.task.taskId);
    _armPartRecoveryDeadline(session, part);
    _schedulePumpAll();
    return !session.pauseRequested;
  }

  /// Reconcile after returning to the app, when the OS may have completed or
  /// removed workers without delivering their final callback to Dart.
  Future<void> reconcile(
    Future<Set<String>> Function() liveTaskIds, {
    bool foregroundTransition = false,
  }) async {
    // Stamp the real resume callback synchronously: it may be behind an
    // outstanding native ACK on the session's serialized queue.
    if (foregroundTransition) _nativeForegroundEpoch++;
    for (final session in List<_ParallelSession>.from(_sessions.values)) {
      await session.serialize(() async {
        if (_disposed || !session.active || session.deleted) return;
        if (foregroundTransition && !session.pauseRequested &&
            !session.parts.any((part) => part.retryCheckpointPending)) {
          // Let a genuine resume retry promptly, but retain the bounded
          // timer as a fallback if this inventory reconciliation throws.
          session.retryMetadataPreflightDeferred = false;
        }
        if (session.nativeDeadlineTimer != null && nativeAssemblyBackgrounded?.call() != true &&
            _canSettle(session)) {
          session.clearDeferredDeadline();
          _scheduleSettledRange(session);
        }
        final live = await liveTaskIds();
        if (foregroundTransition) session.nativeCapacityBlockedAt = null;
        var recovering = false;
        for (final part in session.parts) {
          if (part.complete || part.recoveryTimer != null) {
            continue;
          }

          final nativeOwnsPart = live.contains(part.task.taskId);
          if (part.pendingWideNativeReceipt != null) {
            // A restored package terminal row can look live until the native
            // inventory catches up. A confirmed absence releases that hold;
            // the only next operation is on the same private receipt.
            if (!nativeOwnsPart && part.launched) {
              _markConnectionReady(session, part);
              _releaseConnection(part);
            }
            _scheduleSettledRange(session);
            continue;
          }
          final wasLaunched = part.launched;
          // Native may have started an exported immutable range while Flutter
          // was suspended, before any callback could adopt it in Dart.
          if (!part.launched && nativeOwnsPart) {
            part.launched = true;
            _activeConnectionIds.add(part.task.taskId);
          }
          if (await _adoptOrVerifyExactSizePart(
            session,
            part,
            settleNativeOwner: nativeOwnsPart,
          )) {
            continue;
          }

          // A genuinely live worker normally continues untouched. A live child
          // parked at the completion sentinel is different: arm the watchdog so
          // stale URLSession ownership cannot reserve the final slot forever.
          if (nativeOwnsPart) {
            _markConnectionReady(session, part);
            _armTailStallWatch(session, part);
            continue;
          }

          // An unlaunched range with no native/file evidence is ordinary queued
          // work. It must not be classified as a lost native worker or retried.
          if (!wasLaunched) continue;

          if (part.startControlRecoveryPending) {
            // Retain the exact ambiguous start epoch and let its bounded lease
            // reconcile both inventory and retry metadata before any launch.
            _armPendingStartLease(session, part);
            continue;
          }

          if (session.currentBatchPendingIds.contains(part.task.taskId)) {
            _rollbackPendingStartReservation(session, part);
          }

          // URLSession can temporarily drop a worker during hand-off without
          // delivering its final callback to Dart. Recover that one child;
          // never pause healthy siblings just because ownership vanished.
          _stabilizeSessionForRecovery(session);
          recovering = await _schedulePartRecovery(session, part) || recovering;
          if (!session.active || session.pauseRequested) break;
        }
        if (session.fullBodyCancellationPending) {
          await _settlePendingFullBodyCancellation(session);
        } else if (session.sourceRefreshPending) {
          await _completePendingSourceRefresh(session);
        } else if (session.parts.every((part) => part.complete)) {
          await _assemble(session);
        } else {
          if (recovering && session.active && !session.pauseRequested) {
            await _status(session, TaskStatus.running);
          }
          await _persist(session);
          _schedulePumpAll();
        }
      });
    }
  }

  Future<bool> _pause(
    _ParallelSession session, {
    bool preserveLiveParts = false,
    _DownloadPart? retryMetadataResolvedPart,
  }) async {
    // A successful publication/terminal record is irreversible here, even if
    // deleting an obsolete child or checkpoint failed afterward.
    if (session.completed) return true;
    unawaited(_discardProgressiveAssembly(session));
    // Exported native ranges may have started while Dart was suspended. Adopt
    // their actual ownership before selecting pause/drain candidates.
    final lookupNativeOwners = livePartIds;
    if (lookupNativeOwners != null) {
      try {
        final owners = await lookupNativeOwners();
        for (final part in session.parts) {
          if (!part.complete && owners.contains(part.task.taskId)) {
            part.launched = true;
            _activeConnectionIds.add(part.task.taskId);
          }
        }
      } catch (_) {
        _recordDiagnostic('parallel.pauseOwnershipUnknown', {
          'taskId': session.task.taskId,
        });
        // Failed inventory is not a committed pause. Keep transport truth and
        // make the rejected action retryable, rather than leaving an active
        // row permanently fenced behind pauseRequested after withdrawal.
        session.pauseRequested = false;
        await _status(session, TaskStatus.running);
        if ((session.finalSettleRetry != null && _canSettle(session)) ||
          (session.allRangesSettled && session.active && !session.pauseRequested)) {
          _scheduleCoordinatorRecovery(session);
        }
        return false;
      }
    }
    session.active = false;
    for (final part in session.parts) {
      _cancelSourceVerification(part);
    }
    session.generation++;
    _speedTelemetry.resetSpeed(session.task.taskId);
    session.cancelAggregateProgress();
    session.cancelProgressPersist();
    session.cancelDiskProgressPoll();
    session.cancelCoordinatorRecovery();
    session.resetRamp();

    final unfinished = session.parts
        .where((part) => !part.complete)
        .toList(growable: false);
    final drainIds = <String>{};
    final pauseCandidates = <_DownloadPart>[];
    for (final part in unfinished) {
      if (!part.launched) continue;
      final drain =
          preserveLiveParts &&
          (shouldDrainPartOnPause?.call(part.task) ?? false);
      if (drain) {
        drainIds.add(part.task.taskId);
      } else {
        pauseCandidates.add(part);
      }
    }

    if (drainIds.isNotEmpty) {
      _recordDiagnostic('parallel.pauseDrain', {
        'taskId': session.task.taskId,
        'count': drainIds.length,
      });
    }

    var pauseFailed = false;
    var pauseAcknowledgementUnknown = false;
    await Future.wait(
      pauseCandidates.map((part) async {
        try {
          await pausePart(part.task);
        } catch (error) {
          pauseFailed = true;
          pauseAcknowledgementUnknown |= error is TimeoutException;
        }
      }),
    );

    Set<String> live = <String>{};
    var liveLookupSucceeded = livePartIds == null;
    final lookupLive = livePartIds;
    if (lookupLive != null) {
      try {
        live = await lookupLive();
        liveLookupSucceeded = true;
      } catch (_) {
        pauseFailed = true;
      }
    }

    // Retry only transport-pause candidates that are still demonstrably live.
    // Never retry the drain set: on iOS the retry itself is the destructive
    // cancelByProducingResumeData operation we are avoiding.
    var stillUnexpected = pauseCandidates
        .where((part) => live.contains(part.task.taskId))
        .toList(growable: false);
    if (stillUnexpected.isNotEmpty) {
      await Future.wait(
        stillUnexpected.map((part) async {
          try {
            await pausePart(part.task);
          } catch (error) {
            pauseFailed = true;
            pauseAcknowledgementUnknown |= error is TimeoutException;
          }
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 150));
      if (lookupLive != null) {
        try {
          live = await lookupLive();
          liveLookupSucceeded = true;
        } catch (_) {
          pauseFailed = true;
          liveLookupSucceeded = false;
        }
      }
      stillUnexpected = pauseCandidates
          .where((part) => live.contains(part.task.taskId))
          .toList(growable: false);
    }

    final ownershipUnknown =
        !liveLookupSucceeded || (lookupLive == null && pauseFailed);
    final unresolved = ownershipUnknown ? pauseCandidates : stillUnexpected;
    if (unresolved.isNotEmpty) {
      final stillIds = unresolved.map((part) => part.task.taskId).toSet()
        ..addAll(drainIds);
      // A late ACK can still stop this writer. Keep new work fenced until an
      // explicit control retry resolves that operation and its checkpoint.
      session.pauseRequested = pauseAcknowledgementUnknown;
      session.active = true;
      for (final part in unfinished) {
        final owns = stillIds.contains(part.task.taskId);
        part.launched = owns;
        part.speed = 0;
        if (owns) {
          _activeConnectionIds.add(part.task.taskId);
        } else {
          _advancePausedPartAttempt(
            session,
            part,
            preservePauseSource:
                liveLookupSucceeded &&
                lookupLive != null &&
                !live.contains(part.task.taskId),
            preserveRetryMetadata: !identical(part, retryMetadataResolvedPart),
          );
          _releaseActiveConnection(part.task.taskId);
        }
      }
      _scheduleDiskProgressPoll(session);
      _scheduleCoordinatorRecovery(session);
      for (final part in unresolved) {
        _armTailStallWatch(session, part);
      }
      await _persist(session);
      await _status(session, TaskStatus.running);
      if (pauseAcknowledgementUnknown) {
        throw TimeoutException('Native pause acknowledgement is unresolved');
      }
      return false;
    }

    var retainedDrainCount = 0;
    for (final part in unfinished) {
      final requestedDrain = drainIds.contains(part.task.taskId);
      // If native liveness could not be queried, retaining a launched drain is
      // safer than invoking a destructive pause or freeing its slot early. A
      // later native completion/failure or explicit resume reconciles it.
      final ownsDrain =
          requestedDrain &&
          (!liveLookupSucceeded ||
              lookupLive == null ||
              live.contains(part.task.taskId));
      if (ownsDrain) {
        retainedDrainCount++;
        part.launched = true;
        part.speed = 0;
        _activeConnectionIds.add(part.task.taskId);
        continue;
      }

      // A drain candidate that disappeared between enqueue and the liveness
      // snapshot may already have moved its complete file. Adopt exact bytes
      // before fencing the old attempt.
      if (requestedDrain &&
          await _adoptOrVerifyExactSizePart(
            session,
            part,
            settleNativeOwner: false,
          )) {
        continue;
      }

      // An immediate re-pause may arrive before this sibling receives a
      // capacity grant. Advance the callback generation as usual, but don't
      // destroy its already-acknowledged native checkpoint: no writer was
      // launched, fresh ownership is empty, and the complete concrete old
      // row/blob must still match at the next actual resume.
      if (liveLookupSucceeded && !live.contains(part.task.taskId) &&
          session.hasWideNativeReceipt(part) && part.pendingWideNativeReceipt == null &&
          part.attemptGeneration > 0) {
        // The user may pause in the window between move and terminal callback.
        // A numbered candidate in that window retains the original attempt;
        // it is not credited or turned into an opaque checkpoint for a retry.
        final file = File(await part.task.filePath());
        if (await assemblyPartMatchesLength(file, part.size)) {
          _rememberWideNativeReceipt(session, part);
        }
      }
      _advancePausedPartAttempt(
        session,
        part,
        preservePauseSource:
            liveLookupSucceeded &&
            lookupLive != null &&
            !live.contains(part.task.taskId),
        preserveRetryMetadata: !identical(part, retryMetadataResolvedPart),
      );
      part.launched = false;
      part.speed = 0;
      _releaseActiveConnection(part.task.taskId);
    }

    await _persist(session);
    await _status(session, TaskStatus.paused);
    _recordDiagnostic('parallel.pauseCommitted', {
      'taskId': session.task.taskId,
      'draining': retainedDrainCount,
    });
    _schedulePumpAll();
    if (retainedDrainCount == 0) _notifyPausedDrainSettled(session);
    return true;
  }

  Future<void> cancel(
    ParallelDownloadTask task, {
    Future<void> Function()? beforeCancel,
  }) async {
    if (_disposed) return;
    if (!await restore(task)) return;
    final session = _sessions[task.taskId]!;
    final wasActive = session.active;
    final wasPauseRequested = session.pauseRequested;
    interruptSourceReplacement(task.taskId);
    // Fence admission immediately, but retain callbacks, bytes and writer leases
    // until the gateway proves accepted cancellation and native settlement.
    session.pauseRequested = true;
    for (final part in session.parts) {
      _cancelSourceVerification(part);
    }
    session.cancelAggregateProgress();
    session.cancelProgressPersist();
    session.cancelDiskProgressPoll();
    session.cancelCoordinatorRecovery();
    await session.serialize(() async {
      try {
        await beforeCancel?.call();
        await cancelParts(
          session.parts.map((part) => part.task.taskId).toList(),
        );
        if (session.nativeIncremental && !await _sealIncrementalStore(session, stopOnly: true)) {
          throw TimeoutException('Native range writer release is unconfirmed');
        }
      } catch (error) {
        session.active = wasActive;
        session.pauseRequested = error is TimeoutException || wasPauseRequested;
        if (session.active) {
          _scheduleDiskProgressPoll(session);
          _scheduleCoordinatorRecovery(session);
          for (final part in session.parts) {
            if (part.launched) _armTailStallWatch(session, part);
          }
        }
        rethrow;
      }
      session.deleted = true;
      session.active = false;
      await _discardProgressiveAssembly(session);
      _speedTelemetry.remove(task.taskId);
      session.resetRamp();
      for (final part in session.parts) {
        _releaseActiveConnection(part.task.taskId);
        part.launched = false;
      }
      await _clearOwnedPromotion(session, removeReservation: true);
      for (final part in session.parts) {
        _children.remove(part.task.taskId);
        final file = File(await part.task.filePath());
        if (await file.exists()) await file.delete();
      }
      await _cleanupCheckpointDirectories(session, confirmedCancel: true);
      final staging = File('${await task.filePath()}.assembling');
      if (await staging.exists()) await staging.delete();
      _sessions.remove(task.taskId);
    });
    _schedulePumpAll();
  }

  Future<void> _cleanupCheckpointDirectories(_ParallelSession session, {bool confirmedCancel = false}) async {
    await _waitForSettledCopy(session);
    await _retireNativeStage(session);
    final store = await _settledStore(session);
    final cleanupId = session.incrementalCleanupId ??
        (confirmedCancel && session.nativeIncremental ? session.nativeAssemblyId : null);
    // The native ledger, not the historical path, proves which inode belongs
    // to the session. A same-named foreign replacement is never ours to unlink.
    if (session.settledOwned && (cleanupId == null || cleanupId != session.settledStoreId) && store != null &&
        await FileSystemEntity.type(store.path, followLinks: false) == FileSystemEntityType.file) {
      try {
        await store.delete();
      } on PathNotFoundException {
        // Already removed concurrently.
      }
    }
    if (cleanupId != null) {
      await _retireNativeStage(session, retiredId: cleanupId, confirmedCancel: confirmedCancel, confirmedCompletion: !confirmedCancel);
    }
    for (final file in <File>[
      session.manifest,
      File('${session.manifest.path}.tmp'),
    ]) {
      if (await FileSystemEntity.type(file.path, followLinks: false) ==
          FileSystemEntityType.file) {
        try {
          await file.delete();
        } on PathNotFoundException {
          // Already removed concurrently.
        }
      }
    }
    final bytes = await _partsDirectory(session.task);
    final directories = <Directory>[session.manifest.parent];
    if (!p.equals(bytes.path, session.manifest.parent.path))
      directories.add(bytes);
    for (final directory in directories) {
      try {
        if (await FileSystemEntity.type(directory.path, followLinks: false) ==
            FileSystemEntityType.directory)
          await directory.delete();
      } on FileSystemException {
        // A foreign/unknown artifact never makes its directory ours to sweep.
      }
    }
  }

  Future<void> _status(_ParallelSession session, TaskStatus status) async {
    session.lastStatusAt = DateTime.now();
    final previousStatus = session.lastDiagnosticStatus;
    final reason = status == TaskStatus.complete
        ? 'allPartsComplete'
        : status == TaskStatus.paused && session.pauseRequested
        ? 'pauseRequested'
        : status == TaskStatus.running
        ? 'coordinatorActive'
        : 'coordinator';
    _recordDiagnostic('parallel.status', {
      'taskId': session.task.taskId,
      'status': status.name,
      if (previousStatus != null) 'previousStatus': previousStatus,
      'reason': reason,
      'progress': session.progress,
    });
    session.lastDiagnosticStatus = status.name;
    if (status == TaskStatus.running) {
      session.parentRunningReported = true;
    } else if (status == TaskStatus.enqueued || status == TaskStatus.paused) {
      session.parentRunningReported = false;
    }
    final record = TaskRecord(
      session.task,
      status,
      session.progress,
      session.size,
    );
    if (status == TaskStatus.running) {
      // Running is liveness/presentation telemetry. Queue persistence on the
      // ordered parent-record chain without blocking later child progress.
      onUpdate(TaskStatusUpdate(session.task, status));
      unawaited(
        _writeParentRecord(
          session,
          record,
        ).catchError((Object _, StackTrace __) {}),
      );
      return;
    }
    await _writeParentRecord(session, record);
    onUpdate(TaskStatusUpdate(session.task, status));
  }

  Future<void> _persist(_ParallelSession session) async {
    if (session.deleted) return;
    // Recheck the trusted resolver and no-follow leaves on every credential write.
    if (!p.equals((await _manifest(session.task)).path, session.manifest.path)) {
      throw FileSystemException('Checkpoint location changed', session.manifest.path);
    }
    final temp = File('${session.manifest.path}.tmp');
    for (final file in <File>[session.manifest, temp]) {
      final type = await FileSystemEntity.type(file.path, followLinks: false);
      if (type != FileSystemEntityType.notFound && type != FileSystemEntityType.file) {
        throw FileSystemException('Unsafe checkpoint leaf', file.path);
      }
    }
    final parentType = await FileSystemEntity.type(session.manifest.parent.path, followLinks: false);
    if (parentType != FileSystemEntityType.notFound && parentType != FileSystemEntityType.directory) {
      throw FileSystemException('Unsafe checkpoint directory', session.manifest.parent.path);
    }
    await session.manifest.parent.create(recursive: true);
    session.checkpointSequence++;
    final checkpoint = {
      'schemaVersion': session.nativeLargeSnapshotAssembly || session.requireWideOriginProof
          ? kParallelManifestSchemaVersion
          : session.nativeIncremental || (session.incrementalCleanupId != null &&
              session.parts.any((p) => p.nativeFallbackDigest != null && p.settledDigest == null))
              ? _nativeManifestSchema : session.settledStoreId != null ? _settledManifestSchema : 7,
      if (session.settledStoreId != null) 'settledStoreId': session.settledStoreId,
      if (session.nativeAssemblyId != null) 'nativeAssemblyId': session.nativeAssemblyId,
      if (session.nativeIncremental) 'nativeIncrementalAssembly': true,
      if (session.nativeLargeSnapshotAssembly) 'nativeLargeSnapshotAssembly': true,
      if (session.requireWideOriginProof) 'requireWideOriginProof': true,
      if (session.incrementalCleanupId != null) 'incrementalCleanupId': session.incrementalCleanupId,
      'parentTaskId': session.task.taskId,
      'parentTask': session.task.toJson(),
      'generation': session.generation,
      'checkpointSequence': session.checkpointSequence,
      'expectedBytes': session.size,
      'totalBytes': session.size,
      'resourceValidator': session.resourceValidator,
      'resourceValidatorQualified': session.resourceValidatorQualified,
      'sourceRefreshPending': session.sourceRefreshPending,
      'fullBodyCancellationPending': session.fullBodyCancellationPending,
      if (session.readyToPublish != null)
        'readyToPublish': session.readyToPublish!.toJson(session),
      'parts': session.parts.map((part) => part.toJson()).toList(),
    };
    if (session.parts.length >= 16) {
      await temp.writeAsBytes(
        _wideParallelCheckpointEncoder.convert(checkpoint),
        flush: true,
      );
    } else {
      await temp.writeAsString(jsonEncode(checkpoint), flush: true);
    }
    await temp.rename(session.manifest.path);
    for (final part in session.parts) {
      part.retryCheckpointPending = false;
    }
    session.lastCheckpointAt = DateTime.now();
    final durableBytes = session.creditedBytes;
    if (durableBytes != session.lastDiagnosticCheckpointBytes) {
      session.lastDiagnosticCheckpointBytes = durableBytes;
      _recordDiagnostic('parallel.checkpoint', {
        'taskId': session.task.taskId,
        'checkpointSequence': session.checkpointSequence,
        'durableBytes': durableBytes,
        'totalBytes': session.size,
        'manifestPartCount': session.parts.length,
      });
    }
  }

  Future<String?> _promotionSourcePath(
    _ParallelSession session,
    File target,
  ) async {
    final marker = File('${target.path}.promoting');
    try {
      if (await FileSystemEntity.type(marker.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      final payload = jsonDecode(await marker.readAsString());
      if (payload is! Map ||
          payload['parentTaskId'] != session.task.taskId ||
          payload['expectedBytes'] != session.size ||
          payload['sourcePath'] is! String) {
        return null;
      }
      final sourcePath = payload['sourcePath'] as String;
      final store = await _settledStore(session);
      if (store != null && p.equals(sourcePath, store.path)) return sourcePath;
      if (p.equals(sourcePath, '${target.path}.assembling')) return sourcePath;
      for (final part in session.parts) {
        if (p.equals(sourcePath, await part.task.filePath())) return sourcePath;
      }
    } catch (_) {
      // A torn or foreign marker never grants ownership of a destination.
    }
    return null;
  }

  Future<void> _clearOwnedPromotion(
    _ParallelSession session, {
    bool removeReservation = false,
  }) async {
    final target = File(await session.task.filePath());
    if (await _promotionSourcePath(session, target) == null) return;
    try {
      await File('${target.path}.promoting').delete();
    } catch (_) {
      // Keep a locked reservation's marker so later cleanup can prove ownership.
    }
  }

  /// Legacy marker-free commits are verified against all saved Range bytes,
  /// not just the output size. This runs only during crash recovery.
  Future<bool> _matchesCompletedRangeBytes(
    _ParallelSession session,
    File target,
  ) async {
    if (session.parts.any((part) => !part.complete || part.launched)) {
      return false;
    }
    if (session.size >= _parallelAssemblyWorkerThresholdBytes) {
      try {
        final ranges = <({String path, int bytes})>[
          for (final part in session.parts)
            (path: await part.task.filePath(), bytes: part.size),
        ];
        final matches = await tryAssemblyWorkerMatchesRanges(
          target.path,
          ranges,
          session.size,
        );
        if (matches != null) return matches;
      } on IsolateSpawnException {
        // A constrained runtime may still verify via the original async path.
      } on FileSystemException {
        return false;
      }
    }
    RandomAccessFile? reader;
    try {
      reader = await target.open(mode: FileMode.read);
      for (final part in session.parts) {
        final file = File(await part.task.filePath());
        if (await FileSystemEntity.type(file.path, followLinks: false) !=
                FileSystemEntityType.file ||
            await file.length() != part.size) {
          return false;
        }
        await for (final chunk in file.openRead()) {
          final candidate = await reader.read(chunk.length);
          if (candidate.length != chunk.length) return false;
          for (var i = 0; i < chunk.length; i++) {
            if (chunk[i] != candidate[i]) return false;
          }
        }
      }
      return await reader.position() == session.size;
    } on FileSystemException {
      return false;
    } finally {
      try {
        await reader?.close();
      } catch (_) {}
    }
  }

  Future<bool> _adoptCompletedTarget(_ParallelSession session) async {
    if (session.readyToPublish != null)
      return _recoverReadyPublication(session);
    final target = File(await session.task.filePath());
    if (await FileSystemEntity.type(target.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return false;
    }
    final length = await target.length();
    final markerType = await FileSystemEntity.type(
      '${target.path}.promoting',
      followLinks: false,
    );
    final sourcePath = await _promotionSourcePath(session, target);
    if (length == session.size) {
      if (markerType != FileSystemEntityType.notFound &&
          (sourcePath == null ||
              await FileSystemEntity.type(sourcePath, followLinks: false) !=
                  FileSystemEntityType.notFound)) {
        // A retained source proves rename did not commit. This nonempty target
        // belongs to another writer, even if its length happens to match.
        // Unknown markers likewise cannot authorize deletion of durable ranges.
        await _pause(session);
        return false;
      }
      if (!await _matchesFallbackDigests(session, target) || (markerType == FileSystemEntityType.notFound &&
          !await _matchesCompletedRangeBytes(session, target))) {
        // Foreign same-size outputs have no ownership proof. Keep the durable
        // range files and park instead of accepting or overwriting the target.
        await _pause(session);
        return false;
      }
      // A valid marker with no source identifies a committed atomic rename.
      // Older marker-free files must match their completed Range files.
      if (session.nativeIncremental && !await _sealIncrementalStore(session)) {
        await _parkPublication(session);
        return false;
      }
      await _finishCompleteSession(session);
      return true;
    }
    // Legacy markers have no inode token. Even an empty matching target may
    // be foreign, so retain it and every recovery source for a manual choice.
    if (length == 0) await _pause(session);
    return false;
  }

  bool _requestedByteRange(_DownloadPart part) => part.task.headers.entries.any(
    (entry) =>
        entry.key.toLowerCase() == 'range' &&
        entry.value.toLowerCase().startsWith('bytes='),
  );

  Future<bool> _revalidateLegacyResourceIdentity(_ParallelSession session) async {
    // Old manifests did not record the evidence qualifying a date/opaque tag.
    // Reprove every visible prefix before authorizing any new range or append.
    try {
      await _restoreNativeOwnership(session);
      if (session.parts.any((part) => part.launched)) return false;
      String? validator;
      for (final part in session.parts) {
        final saved = await canonicalizePartialDownloadFile(
          destinationPath: await part.task.filePath(),
        );
        final file = saved?.file ?? File(await part.task.filePath());
        final bytes = await file.exists() ? await file.length() : 0;
        if (bytes <= 0) {
          if (part.complete) return false;
          // Opaque native resume data has no provable identity. The existing
          // source-validation path can re-fetch only this unfinished range.
          continue;
        }
        if (bytes > part.size || (part.complete && bytes != part.size)) {
          return false;
        }
        final verifier = verifyPartSource;
        if (verifier == null) return false;
        final headers = Map<String, String>.from(part.task.headers)
          ..removeWhere((key, _) => key.toLowerCase() == 'if-range');
        final evidence = await verifier(
          part.task.copyWith(headers: headers), file, bytes, session.size,
        );
        if (!evidence.matches ||
            (validator != null && evidence.validator != validator)) {
          return false;
        }
        validator ??= evidence.validator;
      }
      session.resourceValidator = validator;
      session.resourceValidatorQualified = true;
      for (final part in session.parts) {
        // Counters can lag files after a crash, and opaque native resume data
        // cannot prove its identity. Fence all unfinished ranges conservatively.
        part.sourceValidationRequired = !part.complete;
      }
      _applyPinnedValidatorToPendingParts(session);
      await _persist(session);
      return true;
    } catch (_) {
      return false;
    }
  }

  void _applyPinnedValidatorToPendingParts(_ParallelSession session) {
    if (!session.resourceValidatorQualified) return;
    final validator = session.resourceValidator;
    for (final part in session.parts) {
      // Only change an unclaimed future request. Existing native writers and
      // authentic paused prefixes must retain their exact original headers.
      if (part.complete || part.launched || part.nativePauseSource != null ||
          _activeConnectionIds.contains(part.task.taskId) || _hasActiveNativeClaimOffer(part)) continue;
      final headers = Map<String, String>.from(part.task.headers)
        ..removeWhere((key, _) => key.toLowerCase() == 'if-range');
      if (validator != null && validator.isNotEmpty) {
        headers['If-Range'] = validator;
      }
      part.task = part.task.copyWith(headers: headers);
    }
  }

  Future<void> _invalidateCompletedRange(
    _ParallelSession session,
    _DownloadPart part, {
    required String reason,
  }) async {
    _recordDiagnostic('parallel.rangeRejected', {
      'taskId': session.task.taskId,
      'childTaskId': part.task.taskId,
      'reason': reason,
    });
    _cancelTailStallWatch(part);
    part.recoveryTimer?.cancel();
    part.recoveryTimer = null;
    session.currentBatchPendingIds.remove(part.task.taskId);
    _releaseActiveConnection(part.task.taskId);
    part.launched = false;
    part.complete = false;
    part.progress = 0;
    part.credibleProgress = 0;
    session.setDurableBytes(part, 0);
    part.speed = 0;
    part.recoveryAttempts = 0;
    part.tailRecoveryAttempted = false;
    part.tailWatchProgress = -1;
    part.lastNativeBridgeBytes = 0;
    part.lastNativeBridgeAt = null;
    part.sourceValidationRequired = false;
    final file = File(await part.task.filePath());
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
    await saveRecord(TaskRecord(part.task, TaskStatus.paused, 0, part.size));
    onPartProgress(session.task.taskId, part.task.taskId, 0);
    await _persist(session);
  }

  // The app-observed suffix adds a constraint; it is never its own proof.
  // The receipt was captured directly from the native URLSession delegate.
  int? _observedWideSuffix(_ParallelSession session, _DownloadPart part,
      TaskStatusUpdate update) {
    if (update.responseStatusCode != 206 || update.responseHeaders == null) return null;
    final values = update.responseHeaders!.entries
        .where((h) => h.key.toLowerCase() == 'content-range')
        .map((h) => h.value.trim().toLowerCase()).toList();
    if (values.length != 1) return null;
    final match = RegExp(r'^bytes\s+(\d+)\s*-\s*(\d+)\s*/\s*(\d+)$')
        .firstMatch(values.single);
    if (match == null) return null;
    final start = int.tryParse(match[1]!);
    if (start == null || start <= part.from || start > part.to ||
        int.tryParse(match[2]!) != part.to || int.tryParse(match[3]!) != session.size) {
      return null;
    }
    return start - part.from;
  }

  void _rememberWideNativeReceipt(_ParallelSession session, _DownloadPart part,
      {int? expectedRetainedPrefix}) {
    if (part.attemptGeneration <= 0) {
      throw const FormatException('Wide native receipt has no owning attempt');
    }
    final previous = part.pendingWideNativeReceipt;
    if (previous == null) {
      part.pendingWideNativeReceipt =
          (attempt: part.attemptGeneration, retainedPrefix: expectedRetainedPrefix);
    } else {
      if (previous.attempt != part.attemptGeneration) {
        throw const FormatException('Wide native receipt changed owner');
      }
      if (expectedRetainedPrefix != null &&
          expectedRetainedPrefix != previous.retainedPrefix &&
          previous.retainedPrefix != _contradictoryWideNativePrefix) {
        final retained = previous.retainedPrefix == null
            ? expectedRetainedPrefix : _contradictoryWideNativePrefix;
        part.pendingWideNativeReceipt =
            (attempt: previous.attempt, retainedPrefix: retained);
        // Do not dispatch a stronger constraint before its checkpoint. The
        // old read may finish meanwhile but cannot grant credit or defeat it.
        part.retryCheckpointPending = true;
        session.snapshotWorkRetries.remove(part);
        session.deadlineSlots.remove(part);
        session.deferredNativeSlots.remove(part);
        _recordDiagnostic('assembly.wideReceiptScopeChanged', {
          'taskId': session.task.taskId, 'offset': part.from,
          'attemptGeneration': previous.attempt,
          'conflicting': retained == _contradictoryWideNativePrefix,
        });
      }
    }
    if (part.durableBytes == part.size) session.setDurableBytes(part, 0);
    // Do not publish a synthetic 100% during native proof. A sane prior
    // live sample (or paused checkpoint) remains presentation evidence.
    if (part.credibleProgress >= 1) {
      part.credibleProgress = part.durableBytes / part.size;
    }
  }

  Future<void> _queueWideNativeReceipt(_ParallelSession session, _DownloadPart part,
      {int? expectedRetainedPrefix}) async {
    _rememberWideNativeReceipt(session, part,
        expectedRetainedPrefix: expectedRetainedPrefix);
    _markConnectionReady(session, part);
    _releaseConnection(part);
    _cancelSourceVerification(part);
    await _persist(session);
    _recordDiagnostic('assembly.wideReceiptQuarantined', {
      'taskId': session.task.taskId,
      'offset': part.from,
      'attemptGeneration': part.attemptGeneration,
    });
    _scheduleSettledRange(session);
    _notifyPausedDrainSettled(session);
  }

  Future<bool> _validateCompletedNativeRange(
    _ParallelSession session,
    _DownloadPart part,
    TaskStatusUpdate update,
  ) async {
    final pinned = session.resourceValidator;
    final observedValidator = downloadIfRangeValidator(update.responseHeaders);
    final requestedPin = part.task.headers.entries.where((h) => h.key.toLowerCase() == 'if-range');
    final initiallyUnpinned = pinned != null && !requestedPin.any((h) => h.value == pinned);
    if ((update.responseStatusCode == null && update.responseHeaders == null) ||
        session.needsWideOriginProof(part) || (initiallyUnpinned && observedValidator == null)) {
      _queueSourceVerification(
        session,
        part,
        File(await part.task.filePath()),
        grace: Duration.zero,
      );
      if (part.sourceVerification == null) {
        _markConnectionReady(session, part);
        _releaseConnection(part);
        if (session.active) {
          await _pause(session);
        } else {
          await _persist(session);
          _notifyPausedDrainSettled(session);
        }
      }
      return false;
    }
    if (!downloadPartResponseMatchesRequestedRange(
      from: part.from,
      to: part.to,
      resourceSize: session.size,
      statusCode: update.responseStatusCode,
      responseHeaders: update.responseHeaders,
    )) {
      await _invalidateCompletedRange(
        session,
        part,
        reason: 'contentRangeMismatch',
      );
      await _pause(session);
      return false;
    }

    if (observedValidator == null) return true;
    if (pinned == null) {
      session.resourceValidator = observedValidator;
      _applyPinnedValidatorToPendingParts(session);
      return true;
    }
    if (pinned == observedValidator) return true;

    await _invalidateCompletedRange(
      session,
      part,
      reason: 'resourceValidatorChanged',
    );
    await _pause(session);
    return false;
  }

  Future<bool> _adoptIgnoredRangeFullBody(
    _ParallelSession session,
    _DownloadPart sourcePart,
    TaskStatusUpdate update,
  ) async {
    if (session.requireWideOriginProof || session.nativeLargeSnapshotAssembly) return false;
    if (update.responseStatusCode != 200 || !_requestedByteRange(sourcePart)) {
      return false;
    }

    final source = File(await sourcePart.task.filePath());
    if (!await source.exists() || await source.length() != session.size) {
      return false;
    }
    final target = File(await session.task.filePath());
    session.pauseRequested = true;
    unawaited(_discardProgressiveAssembly(session));
    _markConnectionReady(session, sourcePart);
    _releaseConnection(sourcePart);
    if (session.nativeIncremental && !await _sealIncrementalStore(session)) {
      await _pause(session);
      return true;
    }
    if (!await _prepareReadyPublication(session, source)) return true;
    if (await FileSystemEntity.type(target.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      await _pause(session);
      return true;
    }

    final siblings = session.parts
        .where((part) => part.task.taskId != sourcePart.task.taskId)
        .map((part) => part.task.taskId)
        .toList(growable: false);
    if (siblings.isNotEmpty) {
      try {
        await cancelParts(siblings);
      } catch (_) {
        // Consume this completion without ordinary range rejection deleting
        // the valid full body. Unresolved siblings retain their writer leases.
        session.fullBodyCancellationPending = true;
        _scheduleCoordinatorRecovery(session);
        await _persist(session);
        if (_activeConnectionsForSession(session) > 0) {
          await _status(session, TaskStatus.running);
        } else {
          await _pause(session);
        }
        return true;
      }
    }

    session.fullBodyCancellationPending = false;
    session.active = false;
    for (final part in session.parts) {
      _cancelSourceVerification(part);
    }
    session.cancelAggregateProgress();
    session.resetRamp();
    for (final part in session.parts) {
      _releaseActiveConnection(part.task.taskId);
      part.launched = false;
      part.speed = 0;
    }
    if (!await _promoteCompletedFile(session, source, target)) return true;

    sourcePart.complete = true;
    sourcePart.progress = 1;
    sourcePart.credibleProgress = 1;
    await _finishCompleteSession(session);
    return true;
  }

  Future<void> _finishCompleteSession(_ParallelSession session) async {
    session.active = false;
    await _discardProgressiveAssembly(session);
    for (final part in session.parts) {
      _cancelSourceVerification(part);
    }
    session.cancelAggregateProgress();
    session.cancelProgressPersist();
    session.cancelDiskProgressPoll();
    session.cancelCoordinatorRecovery();
    _speedTelemetry.remove(session.task.taskId);
    session.resetRamp();
    for (final part in session.parts) {
      _releaseActiveConnection(part.task.taskId);
    }
    onUpdate(
      TaskProgressUpdate(session.task, 1, session.size, 0, Duration.zero),
    );
    await _status(session, TaskStatus.complete);
    session.completed = true;
    await _clearOwnedPromotion(session);

    for (final part in session.parts) {
      _children.remove(part.task.taskId);
      final file = File(await part.task.filePath());
      if (await file.exists()) {
        try {
          await file.delete();
        } on PathNotFoundException {
          // Already removed concurrently.
        }
      }
    }
    await _cleanupCheckpointDirectories(session);
    _sessions.remove(session.task.taskId);
    _schedulePumpAll();
  }

  bool _isInsufficientStorageError(FileSystemException error) {
    final code = error.osError?.errorCode;
    if (code == 28 || code == 69 || code == 112 || code == 122) return true;
    final message = '${error.message} ${error.osError?.message ?? ''}'
        .toLowerCase();
    return message.contains('no space left') ||
        message.contains('disk full') ||
        message.contains('not enough space') || message.contains('insufficient space') ||
        message.contains('quota exceeded');
  }

  Future<bool> _hasAssemblyHeadroom(
    _ParallelSession session,
    File target, {
    required int remainingBytes,
  }) async {
    final probe = availableStorageBytes;
    if (probe == null) return true;
    try {
      final free = await probe(target.parent.path);
      if (free == null || free < 0) return true;
      final reserve = assemblyStorageReserveBytes < 0
          ? 0
          : assemblyStorageReserveBytes;
      final enough = free >= remainingBytes + reserve;
      if (!enough) {
        _recordDiagnostic('assembly.insufficientStorage', {
          'taskId': session.task.taskId,
          'freeBytes': free,
          'totalBytes': session.size,
          'durableBytes': session.creditedBytes,
          'reason': 'preflight',
        });
      }
      return enough;
    } catch (_) {
      return true;
    }
  }

  Future<void> _parkForStorageFailure(_ParallelSession session) async {
    session.active = false;
    for (final part in session.parts) {
      _cancelSourceVerification(part);
    }
    session.generation++;
    session.pauseRequested = false;
    _speedTelemetry.resetSpeed(session.task.taskId);
    session.cancelAggregateProgress();
    session.cancelProgressPersist();
    session.cancelDiskProgressPoll();
    session.cancelCoordinatorRecovery();
    session.resetRamp();
    for (final part in session.parts) {
      _cancelPendingStartLease(part);
      _cancelTailStallWatch(part);
      part.recoveryTimer?.cancel();
      part.recoveryTimer = null;
      part.launched = false;
      part.speed = 0;
      _releaseActiveConnection(part.task.taskId);
    }
    try {
      await _status(session, TaskStatus.paused);
    } catch (_) {}
    _schedulePumpAll();
  }

  Future<void> _handleAssemblyStorageFailure(
    _ParallelSession session,
    File staging, {
    FileSystemException? error,
  }) async {
    _recordDiagnostic('assembly.insufficientStorage', {
      'taskId': session.task.taskId,
      'total': session.size,
      if (error?.osError?.errorCode != null)
        'osError': error!.osError!.errorCode,
    });
    await _discardProgressiveAssembly(session);
    try {
      if (await staging.exists()) await staging.delete();
    } catch (_) {}
    onAssemblyFailure?.call(
      ParallelAssemblyFailure(
        parentTaskId: session.task.taskId,
        reason: ParallelAssemblyFailureReason.insufficientStorage,
      ),
    );
    await _parkForStorageFailure(session);
  }

  Future<String> _fileDigest(File file) => downloadFileDigest(file);

  Future<bool> _ownedPublicationSource(
    _ParallelSession session,
    String path,
  ) async {
    final normalized = p.normalize(path);
    if (!p.isAbsolute(path)) return false;
    final target = await session.task.filePath();
    final store = await _settledStore(session);
    if (store != null && p.equals(normalized, store.path)) return true;
    if (p.equals(normalized, '$target.assembling')) return true;
    for (final part in session.parts) {
      if (p.equals(normalized, await part.task.filePath())) return true;
    }
    return false;
  }

  Future<_ReadyPromotion?> _readReadyPromotion(
    _ParallelSession session,
    Object raw,
  ) async {
    if (raw is! Map ||
        raw['parentTaskId'] != session.task.taskId ||
        raw['generation'] != session.generation ||
        raw['expectedBytes'] != session.size ||
        raw['sourcePath'] is! String ||
        raw['sha256'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(raw['sha256'] as String))
      return null;
    final sourcePath = raw['sourcePath'] as String;
    if (!await _ownedPublicationSource(session, sourcePath)) return null;
    return _ReadyPromotion(sourcePath, raw['sha256'] as String);
  }

  Future<void> _parkPublication(
    _ParallelSession session, [
    Object? error,
  ]) async {
    if (error is FileSystemException && _isInsufficientStorageError(error)) {
      onAssemblyFailure?.call(
        ParallelAssemblyFailure(
          parentTaskId: session.task.taskId,
          reason: ParallelAssemblyFailureReason.insufficientStorage,
        ),
      );
    }
    if (_activeConnectionsForSession(session) > 0) {
      try {
        await _pause(session);
      } catch (_) {}
    } else {
      await _parkForStorageFailure(session);
    }
  }

  // A full settled range ledger, not the presented 100%, is required. An
  // unknown error is only retried for an explicitly ambiguous native reply;
  // collisions, ENOSPC, EXDEV, unsupported volumes and corrupt input still park.
  bool _isTransientFinalIO(Object? error) {
    if (error == null ||
        error is DownloadPublicationNotAcknowledged ||
        error is TimeoutException)
      return true;
    if (error is! FileSystemException || _isInsufficientStorageError(error)) {
      return false;
    }
    final errno = error.osError?.errorCode;
    return errno == 4 || errno == 11 || errno == 16 || errno == 35;
  }

  bool _liveSettledFinalization(
    _ParallelSession session,
    int generation,
    int epoch,
  ) =>
      !_disposed &&
      !session.deleted &&
      session.active &&
      !session.completed &&
      !session.pauseRequested &&
      !session.sourceReplacementActive &&
      session.generation == generation &&
      session.sourceReplacementEpoch == epoch &&
      identical(_sessions[session.task.taskId], session) &&
      session.allRangesSettled;

  // A manifest rename may have committed even if its acknowledgement failed.
  // Never switch stores or reclaim an original. Re-checkpoint the identical
  // evidence once, while still in the same serialized finalization operation.
  Future<bool> _persistFinalEvidence(_ParallelSession session) async {
    final generation = session.generation;
    final epoch = session.sourceReplacementEpoch;
    try {
      await _persist(session);
    } on FileSystemException catch (error) {
      if (!_isTransientFinalIO(error) ||
          !_liveSettledFinalization(session, generation, epoch)) {
        rethrow;
      }
      _recordDiagnostic('assembly.finalCheckpointRetry', {
        'taskId': session.task.taskId,
        'phase': session.readyToPublish == null ? 'adopt' : 'ready',
        'errno': error.osError?.errorCode,
      });
      // Give a queued user stop the chance to fence the retry first.
      await Future<void>.delayed(Duration.zero);
      if (!_liveSettledFinalization(session, generation, epoch)) return false;
      await _persist(session);
    }
    return true;
  }

  Future<bool> _prepareReadyPublication(
    _ParallelSession session,
    File source, {
    ({String digest, int size, int changed, int modified})? sealedStore,
  }) async {
    try {
      if (!await _ownedPublicationSource(session, source.path) ||
          await FileSystemEntity.type(source.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await source.length() != session.size) {
        await _parkPublication(session);
        return false;
      }
      final existing = session.readyToPublish;
      if (existing != null && !p.equals(existing.sourcePath, source.path)) {
        await _parkPublication(session);
        return false;
      }
      final writer = await source.open(mode: FileMode.writeOnlyAppend);
      try {
        await writer.flush();
      } finally {
        await writer.close();
      }
      if (sealedStore != null) {
        final stat = await source.stat();
        if (stat.type != FileSystemEntityType.file ||
            stat.size != sealedStore.size ||
            stat.changed.microsecondsSinceEpoch != sealedStore.changed ||
            stat.modified.microsecondsSinceEpoch != sealedStore.modified) {
          await _parkPublication(session);
          return false;
        }
      }
      final digest = sealedStore?.digest ?? await _fileDigest(source);
      if (existing != null && existing.sha256Digest != digest) {
        await _parkPublication(session);
        return false;
      }
      session.readyToPublish = _ReadyPromotion(source.path, digest);
      return await _persistFinalEvidence(session);
    } catch (error) {
      await _parkPublication(session, error);
      return false;
    }
  }

  // Confine the extra full read to failed/ambiguous publication. Refuse a
  // link or a changed path/size/stamp across the potentially long digest.
  Future<bool> _matchesReadyBytes(
    File file,
    int size,
    _ReadyPromotion ready,
  ) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file)
      return false;
    final before = await file.stat();
    if (before.type != FileSystemEntityType.file ||
        before.size != size ||
        await _fileDigest(file) != ready.sha256Digest)
      return false;
    final after = await file.stat();
    return after.type == FileSystemEntityType.file &&
        after.size == size &&
        before.changed == after.changed &&
        before.modified == after.modified &&
        await FileSystemEntity.type(file.path, followLinks: false) ==
            FileSystemEntityType.file;
  }

  Future<bool> _recoverReadyPublication(_ParallelSession session) async {
    final ready = session.readyToPublish;
    if (ready == null) return false;
    if (!session.publicationOwnershipKnown) {
      _scheduleCoordinatorRecovery(session);
      return false;
    }
    final generation = session.generation;
    final epoch = session.sourceReplacementEpoch;
    final settled = session.allRangesSettled;
    bool current() =>
        !settled || _liveSettledFinalization(session, generation, epoch);
    if (settled &&
        (!current() || !await _settledOwnersClear(session) || !current())) {
      return false;
    }
    final source = File(ready.sourcePath);
    final target = File(await session.task.filePath());
    final sourceType = await FileSystemEntity.type(
      source.path,
      followLinks: false,
    );
    final targetType = await FileSystemEntity.type(
      target.path,
      followLinks: false,
    );
    if (targetType != FileSystemEntityType.notFound) {
      if (sourceType == FileSystemEntityType.notFound &&
          targetType == FileSystemEntityType.file &&
          await _matchesReadyBytes(target, session.size, ready) &&
          _activeConnectionsForSession(session) == 0) {
        if (!current() || (settled && !await _settledOwnersClear(session)) ||
            !current()) return false;
        await _finishCompleteSession(session);
        return true;
      }
      await _parkPublication(session);
      return false;
    }
    if (sourceType != FileSystemEntityType.file ||
        await source.length() != session.size ||
        await _fileDigest(source) != ready.sha256Digest) {
      await _parkPublication(session);
      return false;
    }
    // The retained source was closed before the ready checkpoint. A conflicting
    // live source owner cannot be discarded or re-paused to force publication.
    final sourceOwners = <_DownloadPart>[];
    for (final part in session.parts) {
      if (part.launched && p.equals(await part.task.filePath(), source.path)) {
        sourceOwners.add(part);
      }
    }
    if (sourceOwners.isNotEmpty) {
      _scheduleCoordinatorRecovery(session);
      return false;
    }
    final siblings = <String>[];
    for (final part in session.parts) {
      if (!part.complete &&
          !p.equals(await part.task.filePath(), source.path)) {
        siblings.add(part.task.taskId);
      }
    }
    try {
      if (siblings.isNotEmpty) await cancelParts(siblings);
    } catch (_) {
      session.fullBodyCancellationPending = true;
      session.pauseRequested = true;
      _scheduleCoordinatorRecovery(session);
      await _persist(session);
      return false;
    }
    for (final part in session.parts) {
      _releaseActiveConnection(part.task.taskId);
      part.launched = false;
    }
    session.fullBodyCancellationPending = false;
    if (!current() || !await _promoteCompletedFile(session, source, target,
        observePauseFence: settled)) return false;
    await _finishCompleteSession(session);
    return true;
  }

  Future<bool> _promoteCompletedFile(
    _ParallelSession session,
    File source,
    File target, {
    bool observePauseFence = false,
    ({String digest, int size, int changed, int modified})? sealedStore,
  }) async {
    final generation = session.generation;
    final epoch = session.sourceReplacementEpoch;
    bool stopped() =>
        session.deleted ||
        _disposed ||
        (observePauseFence &&
            (session.pauseRequested ||
                session.generation != generation ||
                session.sourceReplacementEpoch != epoch));
    if (stopped()) return false;
    if (!await _prepareReadyPublication(
      session,
      source,
      sealedStore: sealedStore,
    ))
      return false;
    if (await FileSystemEntity.type(target.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      await _parkPublication(session);
      return false;
    }
    if (stopped()) return false;
    final publisher = promoteFile;
    if (publisher == null) {
      await _parkPublication(session);
      return false;
    }
    final ready = session.readyToPublish!;
    bool current() =>
        _liveSettledFinalization(session, generation, epoch) &&
        identical(session.readyToPublish, ready) &&
        ready.sourcePath == source.path;

    final budgeted = current();
    if (budgeted) {
      final scope = (generation, ready.sourcePath, ready.sha256Digest);
      if (session.finalDispatchScope != scope) {
        session.finalDispatchScope = scope;
        session.finalDispatchCount = 0;
      }
      // A late owner may have suspended an earlier lost-ACK reconciliation.
      // Its timer can re-enter publication in the very same generation.
      if (session.finalDispatchCount >= 2) {
        await _parkPublication(session);
        return false;
      }
    }
    Future<bool> promoted() async {
      if (budgeted) session.finalDispatchCount++;
      return await publisher(source, target, session.size) &&
          await FileSystemEntity.type(source.path, followLinks: false) ==
              FileSystemEntityType.notFound &&
          await FileSystemEntity.type(target.path, followLinks: false) ==
              FileSystemEntityType.file &&
          await target.length() == session.size;
    }

    Object? failure;
    try {
      if (await promoted()) return !stopped();
    } catch (error) {
      failure = error;
    }
    if (stopped()) return false;
    if (!current()) {
      await _parkPublication(session, failure);
      return false;
    }
    // A native negative/late ACK does not prove whether the exclusive rename
    // occurred. Reconcile from its durable, generation-owned marker. Only a
    // positively retryable failure allows another rename, at most once.
    Future<bool> committed() async =>
        await FileSystemEntity.type(source.path, followLinks: false) ==
            FileSystemEntityType.notFound &&
        await FileSystemEntity.type(target.path, followLinks: false) ==
            FileSystemEntityType.file &&
        await _matchesReadyBytes(target, session.size, ready) &&
        current() &&
        await _settledOwnersClear(session) &&
        current();

    try {
      await Future<void>.delayed(Duration.zero);
      if (!current() || !await _settledOwnersClear(session) || !current()) {
        return false;
      }
      if (await committed()) {
        _recordDiagnostic('assembly.finalPublicationConfirmed', {
          'taskId': session.task.taskId,
        });
        return true;
      }
      if (!current() || session.waitingForSettledOwners) return false;
      if (session.finalDispatchCount < 2 &&
          _isTransientFinalIO(failure) &&
          await FileSystemEntity.type(source.path, followLinks: false) ==
              FileSystemEntityType.file &&
          await FileSystemEntity.type(target.path, followLinks: false) ==
              FileSystemEntityType.notFound &&
          await _matchesReadyBytes(source, session.size, ready) &&
          current()) {
        if (!await _settledOwnersClear(session) || !current()) return false;
        _recordDiagnostic('assembly.finalPublicationRetry', {
          'taskId': session.task.taskId,
          if (failure is FileSystemException)
            'errno': failure.osError?.errorCode,
        });
        failure = null;
        try {
          if (await promoted()) return current();
        } catch (error) {
          failure = error;
        }
        // The second reply can itself be lost. Recognize an already-committed
        // move by exact bytes only, without ever issuing a third rename.
        if (current() &&
            await _settledOwnersClear(session) &&
            current() &&
            await committed())
          return true;
        if (session.waitingForSettledOwners) return false;
      }
    } catch (error) {
      failure = error;
    }
    if (current()) await _parkPublication(session, failure);
    return false;
  }

  // Check the actual assembled extent (not just the earlier numbered input)
  // if native handed a slot back to Dart with a constrained source digest.
  Future<bool> _matchesFallbackDigests(_ParallelSession session, File file) async {
    for (final part in session.parts) {
      final expected = part.nativeFallbackDigest ??
          (session.needsWideOriginProof(part) ? part.settledDigest : null);
      if (session.needsWideOriginProof(part) && expected == null) return false;
      if (expected != null && !await verifySettledRange(
          store: file, offset: part.from, length: part.size, digest: expected)) return false;
    }
    return true;
  }

  Future<bool> _assemblyPreflight(_ParallelSession session) async {
    if (session.parts.length >= 8) {
      final ranges = <AssemblyRangeLength>[];
      try {
        for (final part in session.parts) {
          final path = await part.task.filePath();
          if (!part.complete || part.launched) return false;
          ranges.add((path: path, bytes: part.size));
        }
        return await assemblyWorkerMatchesLengths(ranges);
      } catch (_) {
        // Preserve the per-range failure/path ordering if a worker or path
        // cannot be resolved. This remains a read-only preflight.
      }
    }
    for (final part in session.parts) {
      final file = File(await part.task.filePath());
      if (!part.complete ||
          part.launched ||
          !await assemblyPartMatchesLength(file, part.size)) {
        return false;
      }
    }
    return true;
  }

  // The byte store is never discovered by scanning a display directory. Its
  // random token is bound to this exact private parent manifest and the
  // existing validated, non-overlapping child layout.
  static bool _validStoreId(String id) =>
      id.length == 32 && RegExp(r'^[0-9a-f]{32}$').hasMatch(id);

  static String _randomStoreId() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  Future<void> _retireNativeStage(_ParallelSession session, {String? retiredId, bool confirmedCancel = false, bool confirmedCompletion = false}) async {
    final id = retiredId ?? session.nativeAssemblyId;
    final retire = retireNativeAssembly;
    if (id == null || retire == null) return;
    try {
      await retire({
        'id': id,
        'parentTaskId': session.task.taskId,
        'directory': (await _partsDirectory(session.task)).path,
        'discardUnadoptedClaim': session.settledStoreId != id,
        if (confirmedCancel) 'deleteOnConfirmedCancel': true,
        if (confirmedCompletion) 'deleteOnConfirmedCompletion': true,
      });
    } on Exception {
      // Private cache only; never let a missing bridge prevent replacing
      // an expired source or cancelling a real download.
    }
  }

  // Until this positive, persisted handoff, Swift is the sole physical writer
  // of .settled-$id.stage. A timeout is not permission to write or publish.
  Future<bool> _sealIncrementalStore(_ParallelSession session, {
    _DownloadPart? part, String? expected, bool stopOnly = false, bool deferDeadline = false,
  }) async {
    if (!session.nativeIncremental) return true;
    final id = session.nativeAssemblyId;
    final seal = sealIncrementalNativeAssembly;
    if (id == null || seal == null) return false;
    final sentAtForegroundEpoch = _nativeForegroundEpoch;
    final startedInBackground = nativeAssemblyBackgrounded?.call() == true;
    try {
      final dir = (await _partsDirectory(session.task)).path;
      final protectedHandoff = session.nativeLargeSnapshotAssembly;
      if (!stopOnly && protectedHandoff) {
        for (final p in session.parts) {
          if (p.pendingWideNativeReceipt != null) return false;
          if (!p.complete && session.hasWideNativeReceipt(p) &&
              await assemblyPartMatchesLength(File(await p.task.filePath()), p.size)) {
            return false;
          }
        }
      }
      if (!stopOnly && protectedHandoff &&
          session.parts.any((p) => p.complete && p.size > kDownloadIOSHistoricalRangeProofBytes &&
              p.settledDigest == null && p.nativeFallbackDigest == null &&
              !(identical(p, part) && expected != null))) {
        // A handoff may transfer only slots whose exact bytes are already bound.
        return false;
      }
      if (!await seal({'id': id, 'parentTaskId': session.task.taskId,
          'directory': dir, 'total': session.size,
          if (stopOnly) 'stopOnly': true,
          if (!stopOnly) 'adopted': [
            // Only a durably journaled receipt can attest a sibling. A bool
            // seal may not discard an independently staged but unadopted slot.
            for (final held in session.parts)
              if (held.settledDigest != null && held.complete && !held.launched)
                <String,Object>{'taskId': held.task.taskId, 'attemptGeneration': held.attemptGeneration,
                  'from': held.from, 'to': held.to, 'digest': held.settledDigest!},
          ],
          if (part != null && expected != null) 'range': <String,Object>{
            'taskId': part.task.taskId, 'attemptGeneration': part.attemptGeneration,
            'from': part.from, 'to': part.to, 'sourceDigest': expected,
          },
      })) return false;
      // Cancel's stop-only receipt proves quiescence, never store ownership.
      // Keep the durable native writer fence if killed before cleanup. Only
      // the identity-checking terminal native retire may delete its own inode.
      if (stopOnly) return true;
      // Remember the sealed provenance through publication/cancel so native
      // can retire its own ledger (and only its own inode) after finalization.
      session.incrementalCleanupId = id;
      final previousStoreId = session.settledStoreId;
      final previousStoreOwned = session.settledOwned;
      if (part != null && expected != null && previousStoreId == null &&
          await FileSystemEntity.type(p.join(dir, '.settled-$id.stage'), followLinks: false) == FileSystemEntityType.file) {
        session.settledStoreId = id;
        session.settledOwned = true;
      }
      final previousDigest = part?.nativeFallbackDigest;
      if (part != null) part.nativeFallbackDigest = expected;
      final previousWidePolicy = session.requireWideOriginProof;
      session.requireWideOriginProof |= protectedHandoff;
      session.nativeIncremental = false;
      session.nativeAssemblyId = null;
      try {
        await _persist(session);
      } catch (_) {
        // Even a lost manifest ACK can only replay the same idempotent seal.
        session.requireWideOriginProof = previousWidePolicy;
        session.nativeIncremental = true;
        session.nativeAssemblyId = id;
        session.incrementalCleanupId = null;
        session.settledStoreId = previousStoreId;
        session.settledOwned = previousStoreOwned;
        if (part != null) part.nativeFallbackDigest = previousDigest;
        rethrow;
      }
      session.clearDeferredDeadline();
      return true;
    } on TimeoutException {
      if (deferDeadline) {
        _deferNativeDeadline(session, part,
            startedInBackground || sentAtForegroundEpoch != _nativeForegroundEpoch);
      }
      return false;
    } on Exception {
      return false;
    }
  }

  // The native writer may still own every byte. Keep all evidence, let
  // unrelated network slots run, and retry this same plan without a transfer.
  // One bounded-backoff timer per job; iOS need not keep Dart awake. A real
  // foreground reconciliation drains it immediately, without a Resume tap.
  bool _deferNativeDeadline(
    _ParallelSession session,
    _DownloadPart? part,
    bool crossedBackground, {
    bool historicalStageChanging = false,
    bool historicalSourceChanging = false,
    bool snapshotControlPending = false,
    NativeAssemblySnapshotPending? snapshotProgress,
  }) {
    if (!session.nativeIncremental || !_canSettle(session)) return false;
    final snapshotRetry = snapshotControlPending || snapshotProgress != null;
    var advanced = false;
    if (snapshotRetry) {
      if (part == null || !session.nativeLargeSnapshotAssembly ||
          part.size <= kDownloadIOSHistoricalRangeProofBytes) return false;
      final previous = session.snapshotWorkRetries[part];
      final sameAttempt = previous?.attempt == part.attemptGeneration;
      final oldStaged = sameAttempt ? previous!.staged : 0;
      final oldHashed = sameAttempt ? previous!.hashed : 0;
      final staged = snapshotProgress?.stagedBytes ?? 0;
      final hashed = snapshotProgress?.hashedBytes ?? 0;
      if (staged < 0 || staged > part.size || hashed < 0 ||
          hashed > part.size || (hashed > 0 && staged != part.size)) return false;
      advanced = staged > oldStaged || hashed > oldHashed;
      final stalls = advanced ? 0 : (sameAttempt ? previous!.stalls : 0) + 1;
      if (stalls > 6) return false;
      session.snapshotWorkRetries[part] = (
        attempt: part.attemptGeneration,
        staged: max(staged, oldStaged),
        hashed: max(hashed, oldHashed),
        stalls: stalls,
      );
      _recordDiagnostic('assembly.snapshotProgressDeferred', {
        'taskId': session.task.taskId, 'offset': part.from,
        'stagedBytes': staged, 'hashedBytes': hashed, 'stalls': stalls,
      });
    } else if (historicalStageChanging || historicalSourceChanging) {
      if (part == null) return false;
      final attempts = session.historicalStageRetries[part] ?? 0;
      if (attempts >= 3) return false;
      session.historicalStageRetries[part] = attempts + 1;
      _recordDiagnostic(historicalSourceChanging
          ? 'assembly.historicalSourceDeferred'
          : 'assembly.historicalStageDeferred', {
        'taskId': session.task.taskId, 'offset': part.from,
        'attempt': attempts + 1,
      });
    } else if (!crossedBackground && nativeAssemblyBackgrounded?.call() != true) {
      return false;
    }
    if (part != null) {
      session.deadlineSlots.add(part);
      session.deferredNativeSlots.add(part);
    }
    if (session.nativeDeadlineTimer != null) return true;
    final generation = session.generation, epoch = session.sourceReplacementEpoch;
    if (advanced) session.nativeDeadlineBackoff = 0;
    final exponent = session.nativeDeadlineBackoff.clamp(0, 5);
    session.nativeDeadlineBackoff = (exponent + 1).clamp(0, 5);
    // Each fast continuation follows verified new bounded native work, never
    // a zero-progress spin; a stalled/absent ACK gets normal bounded backoff.
    final delay = advanced ? const Duration(milliseconds: 30)
        : Duration(seconds: 1 << exponent);
    if (!snapshotRetry && !historicalStageChanging && !historicalSourceChanging) {
      _recordDiagnostic('assembly.nativeDeadlineDeferred', {
        'taskId': session.task.taskId, 'delayMs': delay.inMilliseconds,
        if (part != null) 'offset': part.from,
      });
    }
    late final Timer timer;
    timer = Timer(delay, () {
      unawaited(session.serialize(() async {
        if (!identical(session.nativeDeadlineTimer, timer)) return;
        session.clearDeferredDeadline(resetBackoff: false);
        if (!_canSettle(session) ||
            generation != session.generation ||
            epoch != session.sourceReplacementEpoch ||
            !session.nativeIncremental) {
          return;
        }
        if (session.parts.every((part) => part.complete)) {
          await _assemble(session);
        } else {
          _scheduleSettledRange(session);
        }
      }));
    });
    session.nativeDeadlineTimer = timer;
    return true;
  }

  // While siblings are transferring, keep the full numbered sources and never
  // stall network admission on a seal. At finalization a bounded local retry
  // is enough to recover a missing ACK; true uncertainty must not publish.
  Future<void> _waitForIncrementalSeal(_ParallelSession session) async {
    if (!_canSettle(session)) return;
    if (session.incrementalSealTimer != null || session.nativeDeadlineTimer != null) return;
    final finalizing = session.parts.every((part) => part.complete);
    final scope = (session.generation, finalizing);
    if (finalizing && session.incrementalSealTried == scope) {
      await _parkPublication(session);
      return;
    }
    if (session.incrementalSealTried == scope) return;
    session.incrementalSealTried = scope;
    final generation = session.generation;
    final epoch = session.sourceReplacementEpoch;
    session.incrementalSealTimer = Timer(recoveryDelay, () {
      session.incrementalSealTimer = null;
      unawaited(session.serialize(() async {
        if (!_canSettle(session) || generation != session.generation ||
            epoch != session.sourceReplacementEpoch) return;
        session.deferredNativeSlots.clear();
        if (!session.settledInsufficientStorage) session.settledSuppressed = null;
        if (session.parts.every((part) => part.complete)) {
          await _assemble(session);
        } else {
          _scheduleSettledRange(session);
        }
      }));
    });
  }

  Future<String> _copyIncrementalSlot(_ParallelSession session, _DownloadPart part,
      File source, File store, String id,
      ({int attempt, int? retainedPrefix})? pendingReceipt) async {
    final commit = commitNativeAssemblyRange;
    if (commit == null || part.attemptGeneration <= 0 ||
        part.sourceValidationRequired || part.sourceVerification != null) {
      throw const FileSystemException('Native range receipt unavailable');
    }
    final generation = session.generation, epoch = session.sourceReplacementEpoch;
    final attempt = part.attemptGeneration;
    final childTaskId = part.task.taskId;
    if (pendingReceipt?.retainedPrefix == _contradictoryWideNativePrefix) {
      // Conflicting transport observations are local quarantine, not a
      // request for either of the competing offsets or a late byte hash.
      throw const NativeAssemblyRangeConflict();
    }
    bool current() => _canSettle(session) && session.nativeIncremental &&
        session.nativeAssemblyId == id && session.generation == generation &&
        session.sourceReplacementEpoch == epoch && part.attemptGeneration == attempt &&
        part.task.taskId == childTaskId && !part.launched &&
        (part.complete || (pendingReceipt != null && pendingReceipt.attempt == attempt &&
            part.pendingWideNativeReceipt == pendingReceipt)) &&
        !part.sourceValidationRequired && part.sourceVerification == null;
    // A prior accepted response is not authority for a replaced numbered file.
    var before = await source.stat();
    final snapshotOnly = session.hasWideNativeReceipt(part);
    if (pendingReceipt != null && (!snapshotOnly || !current() ||
        await FileSystemEntity.type(source.path, followLinks: false) != FileSystemEntityType.file ||
        before.type != FileSystemEntityType.file || before.size != part.size)) {
      throw const NativeAssemblyRangeConflict();
    }
    final known = part.incrementalSourceStamp;
    if (known != null && (before.type != FileSystemEntityType.file ||
        before.size != known.size || before.modified != known.modified)) {
      throw const NativeAssemblyRangeConflict();
    }
    // A ctime-only change is ambiguous, not evidence that the bytes are safe.
    // Only native's pre-existing transport-qualified, committed slot can vouch
    // for this inode, attempt, and both byte copies. A fresh Dart hash on its
    // own cannot authorize enrollment, sealing or a fallback writer.
    var requireCommitted = !snapshotOnly && (part.historicalSourceProofAttempt == attempt ||
        (known != null && before.changed != known.changed));
    if (requireCommitted) part.historicalSourceProofAttempt = attempt;
    String? sourceDigest;
    // The separately negotiated private historical snapshot verifies full
    // bytes natively in bounded checkpoints. Rehashing a giant numbered
    // source before every pending ACK would be quadratic I/O.
    if (known != null && !snapshotOnly) {
      for (var sample = 0; sample < 2; sample++) {
        if (!current()) throw const NativeAssemblyRangeConflict();
        _recordDiagnostic('assembly.nativeSourceHashBegin', {
          'taskId': session.task.taskId, 'offset': part.from,
          'attemptGeneration': attempt, 'sample': sample,
          'requireCommitted': requireCommitted,
        });
        final digest = await _fileDigest(source);
        final after = await source.stat();
        if (!current() || after.type != before.type ||
            after.size != before.size || after.modified != before.modified) {
          throw const NativeAssemblyRangeConflict();
        }
        if (after.changed == before.changed) {
          sourceDigest = digest;
          break;
        }
        // The completed worker's ctime changed while Dart was hashing. Its
        // digest is not qualified. Discard it and sample a fresh stable stamp;
        // only an already-committed native receipt can authorize these bytes.
        requireCommitted = true;
        part.historicalSourceProofAttempt = attempt;
        before = after;
        if (sample != 0) throw const _HistoricalSourceChanging();
        _recordDiagnostic('assembly.historicalSourceHashRetry', {
          'taskId': session.task.taskId, 'offset': part.from,
          'attemptGeneration': attempt,
        });
      }
    }
    if (requireCommitted && sourceDigest == null) {
      throw const NativeAssemblyRangeConflict();
    }
    Future<bool> sourceUnchanged() async {
      final after = await source.stat();
      final sameOrigin = after.type == before.type && after.size == before.size &&
          after.modified == before.modified;
      if (snapshotOnly && sameOrigin && after.changed != before.changed) {
        // Native must re-attest the exact private receipt again; this does not
        // authorize any newly observed bytes or a fallback writer.
        throw const _HistoricalSourceChanging();
      }
      return sameOrigin && after.changed == before.changed;
    }

    Future<String> readReceipt() async {
      if (!current()) throw const NativeAssemblyRangeConflict();
      String? proof;
      final sentAtForegroundEpoch = _nativeForegroundEpoch;
      final startedInBackground = nativeAssemblyBackgrounded?.call() == true;
      try {
        proof = await commit({
          'id': id, 'parentTaskId': session.task.taskId,
          'directory': store.parent.path, 'total': session.size,
          'range': <String,Object>{'taskId': childTaskId,
            'attemptGeneration': attempt, 'from': part.from, 'to': part.to,
            if (requireCommitted) 'requireCommittedReceipt': true,
            if (snapshotOnly) 'requireSnapshotReceipt': true,
            if (pendingReceipt != null) 'attestWideTransportReceipt': true,
            if (pendingReceipt?.retainedPrefix case final retained?)
              'expectedRetainedPrefix': retained,
            if (sourceDigest != null) 'sourceDigest': sourceDigest},
        });
      } on NativeAssemblyRangeConflict {
        rethrow;
      } on NativeAssemblySnapshotPending {
        if (!snapshotOnly || !current()) throw const NativeAssemblyRangeConflict();
        rethrow;
      } on TimeoutException {
        if (snapshotOnly) throw const _SnapshotControlPending();
        throw _IncrementalDeadline(requireCommitted ? null : sourceDigest,
            startedInBackground || sentAtForegroundEpoch != _nativeForegroundEpoch);
      } on Exception {
        // A lost ACK is recoverable if this Dart generation actually qualified
        // the numbered file; otherwise a new source check is required.
      }
      if (proof == null || !_settledDiscoveryDigest.hasMatch(proof) || proof.length != 64) {
        if (snapshotOnly || requireCommitted || sourceDigest == null) throw const NativeAssemblyRangeConflict();
        throw _IncrementalCacheMiss(sourceDigest);
      }
      if (sourceDigest != null && proof != sourceDigest) throw const NativeAssemblyRangeConflict();
      return proof;
    }

    final proof = await readReceipt();
    if (!requireCommitted && !snapshotOnly) {
      if (!await verifySettledDuplicate(store: store, source: source,
          offset: part.from, length: part.size, digest: proof)) {
        // A sibling can grow the file during the comparison. Retry this precise
        // proof against a frozen store instead of trusting or discarding bytes.
        throw _IncrementalProofChanged(proof);
      }
      return proof;
    }

    // Native's historical proof is still read-only. If a disjoint sibling
    // writes the stage while Dart independently compares both exact byte
    // copies, this is not evidence of corruption OR settled ownership.
    // Re-attest the SAME native receipt; an actual mismatch never retries.
    for (var comparison = 0; comparison < 2; comparison++) {
      if (!current() || !await sourceUnchanged() || !current()) {
        throw const NativeAssemblyRangeConflict();
      }
      final verification = await verifySettledDuplicateReceipt(
        store: store, source: source, offset: part.from, length: part.size, digest: proof,
      );
      if (!current() || !await sourceUnchanged() || !current()) {
        throw const NativeAssemblyRangeConflict();
      }
      switch (verification) {
        case SettledDuplicateVerification.verified:
          return proof;
        case SettledDuplicateVerification.invalid:
          throw const NativeAssemblyRangeConflict();
        case SettledDuplicateVerification.stageChanged:
          if (comparison != 0) throw const _HistoricalStageChanging();
          _recordDiagnostic('assembly.historicalReceiptRecheck', {
            'taskId': session.task.taskId, 'offset': part.from,
            'attemptGeneration': attempt,
          });
          if (!current()) throw const NativeAssemblyRangeConflict();
          try {
            if (await readReceipt() != proof) throw const NativeAssemblyRangeConflict();
          } on _IncrementalDeadline {
            // A timed-out read-only recheck of previously matching bytes
            // still confers no authority. Defer, bounded, without a seal.
            throw const _HistoricalStageChanging();
          }
      }
    }
    throw const NativeAssemblyRangeConflict();
  }

  void _startIncrementalSlot(_ParallelSession session, _DownloadPart part,
      File source, File store, String id, int generation, int epoch) {
    final scope = part.pendingWideNativeReceipt;
    final copy = _copyIncrementalSlot(session, part, source, store, id, scope);
    session.settling = true;
    session.settledCopy = copy;
    unawaited(_finishSettledCopy(session, part, store, source, copy,
        generation, epoch, nativeId: id, wideReceiptScope: scope));
  }

  /// Legacy v1 enrollment keeps a single native stage across foreground and
  /// background. Nothing in that disposable stage authorizes completion by
  /// itself. Partial-cache failure must never stall normal publication.
  Future<bool> _tryNativeStage(_ParallelSession session) async {
    final id = session.nativeAssemblyId;
    final claim = claimNativeAssembly;
    if (id == null ||
        claim == null ||
        session.settledStoreId != null ||
        session.nativeStageRejected ||
        session.parts.any((p) => p.settledDigest != null)) {
      return false;
    }
    final generation = session.generation;
    final epoch = session.sourceReplacementEpoch;
    bool current() =>
        _canSettle(session) &&
        session.generation == generation &&
        session.sourceReplacementEpoch == epoch &&
        session.nativeAssemblyId == id;
    final directory = await _partsDirectory(session.task);
    if (!session.nativeStageEnrolled) {
      final begin = beginNativeAssembly;
      if (begin == null ||
          !await begin({
            'id': id,
            'parentTaskId': session.task.taskId,
            'directory': directory.path,
            'total': session.size,
          })) {
        return false;
      }
      session.nativeStageEnrolled = true;
    }
    final allComplete = session.parts.every(
      (part) => part.complete && !part.launched,
    );
    if (!allComplete) {
      // Upgrading while an old whole-plan session is active must not retain
      // numbered files until the last sibling. This v1 stage has never been
      // adopted. The caller retires its disposable nonce and packs into a new,
      // separate Dart store; a late v1 callback cannot write that random inode.
      if (beginIncrementalNativeAssembly != null && commitNativeAssemblyRange != null &&
          sealIncrementalNativeAssembly != null) return false;
      final free = await availableStorageBytes?.call(directory.path);
      // Conservative high-water bound: remaining source bytes plus remaining
      // stage bytes. Unknown capacity falls back to the old reclaiming path.
      final remaining = session.parts
          .where((part) => !part.complete)
          .fold<int>(0, (sum, p) => sum + p.size);
      return free != null && free >= 2 * remaining + assemblyStorageReserveBytes;
    }
    if (session.parts.any(
      (part) =>
          part.attemptGeneration <= 0 ||
          part.sourceValidationRequired ||
          part.sourceVerification != null,
    )) {
      return false;
    }
    final ranges = [
      for (final part in session.parts)
        <String, Object>{
          'taskId': part.task.taskId,
          'attemptGeneration': part.attemptGeneration,
          'from': part.from,
          'to': part.to,
        },
    ];
    if (!current()) return true;
    List<String>? digests;
    try {
      digests = await claim({
        'id': id,
        'parentTaskId': session.task.taskId,
        'directory': directory.path,
        'total': session.size,
        'ranges': ranges,
      });
    } on Exception {
      return false;
    }
    if (!current()) return true;
    if (digests == null ||
        digests.length != ranges.length ||
        digests.any(
          (d) => d.length != 64 || !RegExp(r'^[a-f0-9]{64}$').hasMatch(d),
        )) {
      return false;
    }
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return false;
    }
    final store = File(p.join(directory.path, '.settled-$id.stage'));
    if (!await assemblyPartMatchesLength(store, session.size)) return false;
    for (var i = 0; i < session.parts.length; i++) {
      final part = session.parts[i];
      if (!current()) return true;
      if (!await verifySettledDuplicate(
        store: store,
        source: File(await part.task.filePath()),
        offset: part.from,
        length: part.size,
        digest: digests[i],
      )) {
        session.nativeStageRejected = true;
        return false;
      }
    }
    if (!current()) return true;
    session.settledStoreId = id;
    session.settledOwned = true;
    for (var i = 0; i < session.parts.length; i++) {
      session.parts[i].settledDigest = digests[i];
    }
    try {
      if (!await _persistFinalEvidence(session)) return true;
    } on FileSystemException catch (error) {
      // An ambiguous manifest rename must never lead to a switch to another
      // stage or deletion of originals. Re-persist the identical evidence on
      // the normal ready-to-publish path; restart can recover either copy.
      await _parkPublication(session, error);
      return true;
    }
    _recordDiagnostic('assembly.nativeStageAdopted', {
      'parentTaskId': session.task.taskId,
      'bytes': session.size,
    });
    if (current()) await _assemble(session);
    return true;
  }

  Future<File?> _settledStore(_ParallelSession session) async {
    final id = session.settledStoreId;
    if (id == null || !_validStoreId(id)) return null;
    final directory = await _partsDirectory(session.task);
    final type = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    // A committed exclusive rename can outlive its now-empty source directory.
    // Permit that exact absent path for ready-marker comparison, never a link.
    if (type != FileSystemEntityType.directory &&
        type != FileSystemEntityType.notFound)
      return null;
    return File(p.join(directory.path, '.settled-$id.stage'));
  }

  Future<bool> _reconcileSettledParts(_ParallelSession session) async {
    final parts = session.parts
        .where((part) => part.settledDigest != null)
        .toList();
    if (parts.isEmpty) return true;
    session.settledOwned = false;
    final store = await _settledStore(session);
    final extents = [
      for (final part in parts)
        (offset: part.from, length: part.size, digest: part.settledDigest!),
    ];
    var verified = store == null
        ? List<bool>.filled(parts.length, false)
        : await verifySettledRanges(store: store, ranges: extents);
    // A native sibling can legitimately grow/change the shared file during
    // the isolated batch scan. Re-read once before calling a consumed slot
    // missing; genuinely damaged bytes still fail closed.
    if (store != null && session.nativeIncremental && verified.contains(false)) {
      verified = await verifySettledRanges(store: store, ranges: extents);
    }
    var lost = 0;
    for (var index = 0; index < parts.length; index++) {
      final part = parts[index];
      if (verified[index]) {
        session.settledOwned = true;
        continue;
      }
      // Possibly killed between journal rename and source unlink. The original
      // is an alternate only if its *bytes* match that already qualified slot.
      final source = File(await part.task.filePath());
      if (!await assemblyPartMatchesLength(source, part.size) ||
          !await verifySettledRange(
            store: source,
            offset: 0,
            length: part.size,
            digest: part.settledDigest!,
          )) {
        lost += part.size;
      } else {
        part.settledDigest = null;
      }
    }
    session.unverifiedSettledBytes = lost;
    return lost == 0;
  }

  bool _canSettle(_ParallelSession session) =>
      !_disposed &&
      !session.deleted &&
      session.active &&
      !session.pauseRequested &&
      session.readyToPublish == null &&
      !session.sourceReplacementActive;

  Future<File> _ensureSettledStore(_ParallelSession session) async {
    if (session.nativeIncremental) throw StateError('Native still owns the range writer');
    final existing = await _settledStore(session);
    if (session.settledOwned &&
        existing != null &&
        await FileSystemEntity.type(existing.path, followLinks: false) ==
            FileSystemEntityType.file)
      return existing;
    if (session.parts.any((part) => part.settledDigest != null)) {
      throw const FileSystemException('Journaled byte store is unavailable');
    }
    final directory = await _partsDirectory(session.task);
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FileSystemException('Settled range directory is unavailable');
    }
    final id = _randomStoreId();
    final store = File(p.join(directory.path, '.settled-$id.stage'));
    // Checkpoint the owner before creating the unique file. Existing slots are
    // still independently recoverable, even if creation fails or we're killed.
    session.settledOwned = false;
    session.settledAncestorsSynced = false;
    session.settledStoreId = id;
    await _persist(session);
    await createOwnedRangeStore(store);
    session.settledOwned = true;
    return store;
  }

  bool _eligibleSettledSlot(_ParallelSession session, _DownloadPart part) =>
      (part.complete ||
          (session.hasWideNativeReceipt(part) && part.pendingWideNativeReceipt != null &&
              !part.retryCheckpointPending)) &&
      !part.launched && part.settledDigest == null &&
      (!session.nativeIncremental || !session.deferredNativeSlots.contains(part));

  void _scheduleSettledRange(_ParallelSession session) {
    if (!_canSettle(session) ||
        session.settling ||
        session.settledPending ||
        session.settledSuppressed == session.generation ||
        !session.parts.any(
          (p) => _eligibleSettledSlot(session, p),
        ))
      return;
    session.settledPending = true;
    final generation = session.generation;
    final epoch = session.sourceReplacementEpoch;
    // Open/commit state is serialized like native callbacks. The bounded copy,
    // hash, and fsync run outside the queue so the next connection can start.
    unawaited(
      session.serialize(() async {
        session.settledPending = false;
        if (!_canSettle(session) ||
            session.settling ||
            generation != session.generation ||
            epoch != session.sourceReplacementEpoch)
          return;
        final candidate = session.parts.where(
          (part) => _eligibleSettledSlot(session, part),
        );
        if (candidate.isEmpty) return;
        final part = candidate.first;
        if (session.nativeIncremental) {
          final id = session.nativeAssemblyId!;
          final source = File(await part.task.filePath());
          final store = File(p.join((await _partsDirectory(session.task)).path, '.settled-$id.stage'));
          if (!_canSettle(session) || generation != session.generation ||
              epoch != session.sourceReplacementEpoch) return;
          _startIncrementalSlot(session, part, source, store, id, generation, epoch);
          return;
        }
        if (session.nativeAssemblyId != null && session.settledStoreId == null) {
          try {
            if (await _tryNativeStage(session)) return;
          } on Exception catch (error) {
            if (session.settledStoreId != null) {
              // The native copy crossed the ownership boundary. An ambiguous
              // journal/publication error can never turn it back into cache.
              if (_canSettle(session)) await _parkPublication(session, error);
              return;
            }
            // Unreadable private stage, missing plugin or unavailable storage.
            // All numbered sources belong to the unchanged fallback coordinator.
          }
          if (!_canSettle(session) || generation != session.generation ||
              epoch != session.sourceReplacementEpoch) {
            return;
          }
          await _retireNativeStage(session);
          session.nativeAssemblyId = null;
        }
        if (!_canSettle(session) || generation != session.generation ||
            epoch != session.sourceReplacementEpoch) {
          return;
        }
        session.settling = true;
        session.settledInsufficientStorage = false;
        try {
          final source = File(await part.task.filePath());
          final available = await availableStorageBytes?.call(
            source.parent.path,
          );
          if (available == null ||
              available <
                  part.size +
                      (assemblyStorageReserveBytes > 0
                          ? assemblyStorageReserveBytes
                          : 0)) {
            // An unavailable reading is not proof of a full disk.
            session.settledInsufficientStorage = available != null && available >= 0;
            throw const FileSystemException('Settled range headroom unavailable');
          }
          final store = await _ensureSettledStore(session);
          if (!_canSettle(session) ||
              generation != session.generation ||
              epoch != session.sourceReplacementEpoch) {
            session.settling = false;
            return;
          }
          final copy = packSettledRange(
            store: store,
            source: source,
            offset: part.from,
            length: part.size,
            totalBytes: session.size,
          );
          session.settledCopy = copy;
          unawaited(
            _finishSettledCopy(
              session,
              part,
              store,
              source,
              copy,
              generation,
              epoch,
            ),
          );
        } catch (error) {
          session.settling = false;
          if (error is FileSystemException && _isInsufficientStorageError(error)) {
            session.settledInsufficientStorage = true;
          }
          session.settledSuppressed = generation;
          _recordDiagnostic('assembly.settledCopyDeferred', {
            'taskId': session.task.taskId,
          });
          if (_canSettle(session) &&
              session.parts.every((part) => part.complete)) {
            await _assemble(session);
          }
        }
      }),
    );
  }

  Future<bool> _syncSettledAncestors(
    _ParallelSession session,
    File store,
  ) async {
    if (session.settledAncestorsSynced) return true;
    // The production private journal is in Library/Application Support/
    // download_v2/ranges/<owner>. Its owner, ranges and media/episode
    // directories may themselves have been created during this download.
    final ranges = session.manifest.parent.parent;
    final downloads = ranges.parent;
    final support = downloads.parent;
    final library = support.parent;
    if (p.basename(ranges.path) == 'ranges' &&
        p.basename(downloads.path) == 'download_v2' &&
        p.basename(support.path) == 'Application Support' &&
        p.basename(library.path) == 'Library') {
      final container = await library.parent.resolveSymbolicLinks();
      final paths = <String>{};
      for (final leaf in [store.parent, session.manifest.parent]) {
        var path = await leaf.resolveSymbolicLinks();
        if (!p.isWithin(container, path)) return false;
        while (!p.equals(path, container)) {
          path = p.dirname(path);
          paths.add(path);
        }
      }
      for (final path in paths) {
        if (!await syncSettledRangeDirectory(Directory(path))) return false;
      }
    } else {
      final parents = {
        store.parent.parent.path,
        session.manifest.parent.parent.path,
      };
      for (final path in parents) {
        if (!await syncSettledRangeDirectory(Directory(path))) return false;
      }
    }
    session.settledAncestorsSynced = true;
    return true;
  }

  // Native inventory can still list a completed child for a short time and
  // a committed sibling may grow the same sparse stage during verification.
  // Debounce these duplicate checks; never ask the network or block siblings.
  void _scheduleIncrementalReclaim(_ParallelSession session, _DownloadPart part) {
    if (!session.nativeIncremental || !_canSettle(session) ||
        (session.reclaimAttempts[part] ?? 0) >= 3) return;
    session.pendingReclaims.add(part);
    if (session.reclaimTimer != null) return;
    final generation = session.generation;
    final epoch = session.sourceReplacementEpoch;
    final delay = recoveryDelay < const Duration(milliseconds: 25)
        ? const Duration(milliseconds: 25) : recoveryDelay;
    session.reclaimTimer = Timer(delay, () {
      session.reclaimTimer = null;
      unawaited(session.serialize(() async {
        if (!_canSettle(session) || generation != session.generation ||
            epoch != session.sourceReplacementEpoch || !session.nativeIncremental) return;
        final store = await _settledStore(session);
        if (store == null) return;
        final pending = session.pendingReclaims.toList();
        session.pendingReclaims.clear();
        for (final held in pending) {
          if (!_canSettle(session)) break;
          session.reclaimAttempts[held] = (session.reclaimAttempts[held] ?? 0) + 1;
          final source = File(await held.task.filePath());
          try {
            await _retireSettledDuplicate(session, held, source, store);
            if (!await source.exists()) continue;
          } on Exception { /* A durable duplicate may safely remain. */ }
          _scheduleIncrementalReclaim(session, held);
        }
      }));
    });
  }

  Future<void> _retireSettledDuplicate(
    _ParallelSession session,
    _DownloadPart part,
    File source,
    File store,
  ) async {
    final digest = part.settledDigest;
    final generation = session.generation;
    final epoch = session.sourceReplacementEpoch;
    bool canReclaim() =>
        _canSettle(session) &&
        generation == session.generation &&
        epoch == session.sourceReplacementEpoch &&
        part.settledDigest == digest &&
        part.complete &&
        !part.launched &&
        !_hasActiveNativeClaimOffer(part);
    if (digest == null ||
        !canReclaim() ||
        !await assemblyPartMatchesLength(source, part.size))
      return;
    // Preserve the original if either entry cannot be made durable, or native
    // ownership can't be resolved. A digest record is not an unlink permit.
    if (!await _syncSettledAncestors(session, store) ||
        !await syncSettledRangeDirectory(store.parent) ||
        !await syncSettledRangeDirectory(session.manifest.parent))
      return;
    final lookup = livePartIds;
    if (lookup == null || (await lookup()).contains(part.task.taskId)) return;
    final ownedStore = await _settledStore(session);
    if (ownedStore == null ||
        !p.equals(ownedStore.path, store.path) ||
        !canReclaim() ||
        !await verifySettledDuplicate(
          store: ownedStore,
          source: source,
          offset: part.from,
          length: part.size,
          digest: digest,
        ) ||
        !canReclaim() ||
        (session.nativeIncremental && ((await lookup()).contains(part.task.taskId) || !canReclaim())))
      return;
    await source.delete();
    _recordDiagnostic('assembly.rangeReclaimed', {
      'taskId': session.task.taskId,
      'offset': part.from,
      'bytes': part.size,
    });
  }

  Future<void> _finishSettledCopy(
    _ParallelSession session,
    _DownloadPart part,
    File store,
    File source,
    Future<String> copy,
    int generation,
    int epoch, {
    String? nativeId,
    ({int attempt, int? retainedPrefix})? wideReceiptScope,
  }) async {
    Object? copyError;
    String? digest;
    var storageFailure = false;
    try {
      digest = await copy;
    } catch (error) {
      copyError = error;
      // The unchanged numbered source remains available to verify.
      storageFailure = error is FileSystemException && _isInsufficientStorageError(error);
    }
    final proof = digest;
    await session.serialize(() async {
      session.settling = false;
      session.settledCopy = null;
      if (!_canSettle(session)) return;
      if (session.generation != generation ||
          session.sourceReplacementEpoch != epoch) {
        _scheduleSettledRange(session);
        return;
      }
      if (nativeId != null && !session.nativeIncremental) return;
      if (nativeId != null && part.pendingWideNativeReceipt != wideReceiptScope) {
        // The callback FIFO can strengthen the scope even after byte
        // comparison finished but before this continuation commits. Ignore
        // BOTH positive and negative replies of the old scope; re-read the
        // same native private receipt with the newly persisted constraint.
        _scheduleSettledRange(session);
        return;
      }
      if ((nativeId != null && proof == null) || (nativeId == null && proof != null &&
          ((session.needsWideOriginProof(part) && part.nativeFallbackDigest == null) ||
           (part.nativeFallbackDigest != null && part.nativeFallbackDigest != proof)))) {
        final changed = nativeId == null ? const NativeAssemblyRangeConflict() : copyError;
        bool current() => _canSettle(session) && session.generation == generation &&
            session.sourceReplacementEpoch == epoch;
        if (changed is NativeAssemblySnapshotPending &&
            _deferNativeDeadline(session, part, false, snapshotProgress: changed)) {
          _scheduleSettledRange(session);
          return;
        }
        if ((changed is _SnapshotControlPending ||
            (session.nativeLargeSnapshotAssembly &&
             part.size > kDownloadIOSHistoricalRangeProofBytes &&
             (changed is _HistoricalSourceChanging || changed is _HistoricalStageChanging))) &&
            _deferNativeDeadline(session, part, false, snapshotControlPending: true)) {
          _scheduleSettledRange(session);
          return;
        }
        if (changed is _IncrementalDeadline &&
            _deferNativeDeadline(session, part, changed.crossedBackground)) {
          _scheduleSettledRange(session); // only other eligible slots
          return;
        }
        if (changed is _HistoricalSourceChanging && !(session.nativeLargeSnapshotAssembly && part.size > kDownloadIOSHistoricalRangeProofBytes) &&
            _deferNativeDeadline(session, part, false, historicalSourceChanging: true)) {
          _scheduleSettledRange(session);
          return;
        }
        if (changed is _HistoricalStageChanging && !(session.nativeLargeSnapshotAssembly && part.size > kDownloadIOSHistoricalRangeProofBytes) &&
            _deferNativeDeadline(session, part, false, historicalStageChanging: true)) {
          _scheduleSettledRange(session);
          return;
        }
        final expected = switch (changed) {
          _IncrementalDeadline() => changed.digest,
          _IncrementalCacheMiss() => changed.digest,
          _IncrementalProofChanged() => changed.digest,
          _ => null,
        };
        if (expected != null) {
          // A lost conflict reply is NOT a cache miss. An affirmative seal must
          // independently bind the same attempt, source identity and digest.
          if (!await _sealIncrementalStore(session, part: part, expected: expected, deferDeadline: true)) {
            if (current()) {
              session.deferredNativeSlots.add(part);
              if (session.parts.any((p) => _eligibleSettledSlot(session, p))) {
                _scheduleSettledRange(session);
              } else {
                await _waitForIncrementalSeal(session);
              }
            }
            return;
          }
          if (current()) _scheduleSettledRange(session);
          return;
        }
        if (part.pendingWideNativeReceipt != null) {
          // Historical evidence is absent, conflicting or stalled. Quarantine
          // the same attempt unchanged, never seal, probe, re-fetch or unlink.
          if (current() && !await _pause(session, preserveLiveParts: true)) {
            _scheduleCoordinatorRecovery(session);
          }
          return;
        }
        // No independently bound fallback evidence: revoke this attempt. A
        // later explicit Resume must verify the source, not infer from length.
        if (!current()) return;
        part.complete = false;
        part.progress = 0;
        part.credibleProgress = 0;
        part.incrementalSourceStamp = null;
        part.nativeFallbackDigest = null;
        session.setDurableBytes(part, 0);
        _invalidatePartAttempt(session, part);
        await saveRecord(TaskRecord(part.task, TaskStatus.paused, 0, part.size));
        await _persist(session);
        // Once this attempt's local credit is revoked, a later manual Resume
        // must independently verify the numbered source. Do not retain a
        // native ledger that will only reject the newer qualified attempt.
        if (current() && session.nativeIncremental) {
          await _sealIncrementalStore(session);
        }
        if (current()) await _pause(session);
        return;
      }
      if (proof == null) {
        session.settledInsufficientStorage = storageFailure;
        session.settledSuppressed = generation;
      } else if ((part.complete || part.pendingWideNativeReceipt != null) &&
          !part.launched &&
          part.settledDigest == null) {
        final pendingReceipt = part.pendingWideNativeReceipt;
        if (pendingReceipt != null &&
            (nativeId == null || pendingReceipt.attempt != part.attemptGeneration ||
                !session.hasWideNativeReceipt(part))) return;
        final oldProgress = part.progress, oldCredible = part.credibleProgress;
        final oldBytes = part.durableBytes;
        if (pendingReceipt != null) {
          // Only a native historical digest AND our independent byte comparison
          // can commit the pending child's record and durable manifest credit.
          part.pendingWideNativeReceipt = null;
          part.complete = true;
          part.progress = part.credibleProgress = 1;
          session.setDurableBytes(part, part.size);
        }
        if (nativeId != null) {
          session.settledStoreId = nativeId;
          session.settledOwned = true;
        }
        part.settledDigest = proof;
        try {
          await _persist(session);
          _recordDiagnostic('assembly.rangeCommitted', {
            'taskId': session.task.taskId,
            'offset': part.from,
            'bytes': part.size,
          });
        } catch (error) {
          // A failed (possibly ambiguous) rename MUST leave the original intact.
          session.settledInsufficientStorage =
              error is FileSystemException && _isInsufficientStorageError(error);
          part.settledDigest = null;
          if (pendingReceipt != null) {
            part.pendingWideNativeReceipt = pendingReceipt;
            part.complete = false;
            part.progress = oldProgress;
            part.credibleProgress = oldCredible;
            session.setDurableBytes(part, oldBytes);
            if (!_deferNativeDeadline(session, part, false, snapshotControlPending: true) &&
                !await _pause(session, preserveLiveParts: true)) {
              _scheduleCoordinatorRecovery(session);
            }
            return;
          }
          // Even when the manifest ACK fails, the known slot proof must
          // constrain the bytes if the final fallback reads numbered sources.
          if (nativeId != null) part.nativeFallbackDigest = proof;
          session.settledSuppressed = generation;
        }
        if (part.settledDigest != null) {
          if (pendingReceipt != null) {
            try {
              await saveRecord(TaskRecord(part.task, TaskStatus.complete, 1, part.size));
            } catch (_) {
              // The manifest is already committed; a package DB failure cannot
              // demote it to an unqualified writer or repeat the transfer.
              _recordDiagnostic('assembly.wideReceiptRecordUnavailable', {
                'taskId': session.task.taskId, 'offset': part.from,
              });
            }
            onPartProgress(session.task.taskId, part.task.taskId, 1);
            _scheduleAggregateProgress(session);
          }
          if (nativeId != null) {
            session.historicalStageRetries.remove(part);
            session.snapshotWorkRetries.remove(part);
            // One healthy sibling is an opportunity to recheck ordinary
            // handoff misses, not a reason to hammer an expired range on every
            // completion. Its own capped timer (or foreground) wakes it.
            session.deferredNativeSlots.retainAll(session.deadlineSlots);
            if (session.nativeDeadlineTimer == null) {
              session.nativeDeadlineBackoff = 0;
            }
          }
          try {
            await _retireSettledDuplicate(session, part, source, store);
          } on Exception {
            // Recoverable duplicate; final publication can clean it up.
          }
          if (nativeId != null && await source.exists()) {
            _scheduleIncrementalReclaim(session, part);
          }
        }
      }
      if (session.parts.every((part) => part.complete)) {
        await _assemble(session);
      } else {
        _scheduleSettledRange(session);
      }
    });
  }

  Future<void> _waitForSettledCopy(_ParallelSession session) async {
    try {
      await session.settledCopy;
    } catch (_) {
      // Any uncommitted copy always retains its numbered source.
    }
  }

  Future<bool> _settledOwnersClear(_ParallelSession session) async {
    final lookup = livePartIds;
    if (lookup == null) {
      await _parkPublication(session);
      return false;
    }
    try {
      final owners = await lookup();
      if (!session.parts.any((p) => owners.contains(p.task.taskId) ||
          _hasActiveNativeClaimOffer(p))) {
        session.waitingForSettledOwners = false;
        return true;
      }
    } on Exception {
      // Unknown is never an ownership release or permission to delete.
    }
    session.waitingForSettledOwners = true;
    _scheduleCoordinatorRecovery(session);
    return false;
  }

  Future<void> _publishSettled(_ParallelSession session, File target) async {
    final store = await _settledStore(session);
    if (store == null ||
        !await assemblyPartMatchesLength(store, session.size)) {
      await _parkPublication(session);
      return;
    }
    if (!_canSettle(session)) return;
    // A native claim can outlive its final callback. Retrying ownership must
    // not re-hash an entire episode every time the recovery timer wakes.
    if (session.waitingForSettledOwners && !await _settledOwnersClear(session)) return;
    final sealed = await validatedSettledFileDigest(
      store: store,
      ranges: [
        for (final part in session.parts)
          (offset: part.from, length: part.size, digest: part.settledDigest!),
      ],
      totalBytes: session.size,
    );
    if (sealed == null || session.parts.any((p) => p.launched)) {
      // If the user removed/replaced a backing file, do not report the lost
      // slots as recoverable. A remaining exact original may still be adopted.
      await _reconcileSettledParts(session);
      await _parkPublication(session);
      return;
    }
    if (!_canSettle(session)) return;
    if (!await _settledOwnersClear(session)) return;
    if (!_canSettle(session)) return;
    await _announceAssembly(session);
    if (await _promoteCompletedFile(
      session,
      store,
      target,
      observePauseFence: true,
      sealedStore: sealed,
    )) {
      await _finishCompleteSession(session);
      _recordDiagnostic('assembly.complete', {
        'taskId': session.task.taskId,
        'totalBytes': session.size,
        'count': session.parts.length,
        'settledBytes': session.size,
      });
    }
  }

  bool _progressiveAllowed(
    _ParallelSession session,
    _ProgressiveAssembly state,
  ) =>
      !_disposed &&
      !session.deleted &&
      session.active &&
      !session.pauseRequested &&
      session.generation == state.generation &&
      session.sourceReplacementEpoch == state.sourceEpoch &&
      session.readyToPublish == null &&
      !state.stopped;

  void _queueProgressiveAssembly(_ParallelSession session) {
    if (reclaimSettledRangeFiles || session.settledStoreId != null) {
      _scheduleSettledRange(session);
      return;
    }
    // Network ownership and queue admission never wait for this optional work.
    // Small episodes and jobs with no truly active sibling use the old path.
    if (!progressiveSettledRangeAssembly ||
        availableStorageBytes == null ||
        _disposed ||
        session.deleted ||
        session.pauseRequested ||
        !session.active ||
        session.readyToPublish != null ||
        session.parts.length < 2 ||
        session.progressiveSuppressedGeneration == session.generation ||
        !session.parts.any((part) => part.launched && !part.complete))
      return;
    final state = session.progressiveAssembly ??= _ProgressiveAssembly(
      session.generation,
      session.sourceReplacementEpoch,
    );
    if (!_progressiveAllowed(session, state) ||
        state.sealing ||
        state.inFlight != null)
      return;
    state.inFlight = _stageWhileDownloading(session, state).whenComplete(() {
      state.inFlight = null;
    });
  }

  Future<bool> _progressiveHeadroom(
    _ParallelSession session,
    _ProgressiveAssembly state,
    File stage,
  ) async {
    // Unlike the final assembler, this runs alongside still-growing native
    // files. Reserve their complete remaining extents conservatively instead
    // of assuming progress callbacks describe bytes already on this volume.
    final inFlightBytes = session.parts.fold<int>(
      0,
      (total, part) => total + (part.complete ? 0 : part.size),
    );
    final available = await availableStorageBytes!(stage.parent.path);
    final reserve = assemblyStorageReserveBytes > 0
        ? assemblyStorageReserveBytes
        : 0;
    return available != null &&
        available >= session.size - state.copiedBytes + inFlightBytes + reserve;
  }

  Future<void> _stageWhileDownloading(
    _ParallelSession session,
    _ProgressiveAssembly state,
  ) async {
    try {
      final stage = File('${await session.task.filePath()}.assembling');
      while (_progressiveAllowed(session, state) &&
          !state.sealing &&
          session.parts.any((part) => part.launched && !part.complete)) {
        _DownloadPart? next;
        for (final part in session.parts) {
          if (part.complete &&
              !part.launched &&
              !state.sources.containsKey(part)) {
            next = part;
            break;
          }
        }
        if (next == null) return;
        if (!await _progressiveHeadroom(session, state, stage)) {
          state.failed = true;
          return;
        }
        if (!_progressiveAllowed(session, state) || state.sealing) return;
        if (state.writer == null) {
          // Existing staging (e.g. after a process restart) is NOT adopted as
          // an early cache. Exclusive create cannot overwrite such a path.
          state.writer = await ParallelAssemblyWriter.tryOpen(
            stage.path,
            session.size,
            _parallelAssemblyReadBytes,
            progressive: true,
          );
          if (state.writer == null) {
            state.failed = true;
            return;
          }
          state.stage = stage;
        }
        if (!_progressiveAllowed(session, state) || state.sealing) return;
        if (!await _copyProgressivePart(session, state, next)) {
          state.failed = true;
          return;
        }
      }
    } catch (_) {
      state.failed = true;
    } finally {
      if (state.failed) {
        session.progressiveSuppressedGeneration = state.generation;
        await _closeProgressiveCache(state);
      }
    }
  }

  Future<bool> _copyProgressivePart(
    _ParallelSession session,
    _ProgressiveAssembly state,
    _DownloadPart part,
  ) async {
    if (!_progressiveAllowed(session, state) ||
        !part.complete ||
        part.launched) {
      return false;
    }
    final path = await part.task.filePath();
    if (!_progressiveAllowed(session, state) ||
        !part.complete ||
        part.launched) {
      return false;
    }
    final stamp = await state.writer!.copyAt(path, part.from, part.size);
    if (stamp == null ||
        !_progressiveAllowed(session, state) ||
        !part.complete ||
        part.launched)
      return false;
    state.sources[part] = (path: path, stamp: stamp);
    state.copiedBytes += part.size;
    return true;
  }

  Future<void> _closeProgressiveCache(_ProgressiveAssembly state) async {
    final writer = state.writer;
    state.writer = null;
    try {
      await writer?.close();
    } catch (_) {}
    final stage = state.stage;
    state.stage = null;
    if (stage == null) return;
    try {
      if (await FileSystemEntity.type(stage.path, followLinks: false) ==
          FileSystemEntityType.file)
        await stage.delete();
    } on FileSystemException {
      // Old assembly or cancel can retry cleanup. Never delete originals.
    }
  }

  Future<void> _discardProgressiveAssembly(_ParallelSession session) {
    final state = session.progressiveAssembly;
    if (state == null) return Future<void>.value();
    state.stopped = true;
    state.writer?.abortProgressiveCopy();
    return state.discarding ??= () async {
      await state.inFlight;
      await _closeProgressiveCache(state);
      if (identical(session.progressiveAssembly, state)) {
        session.progressiveAssembly = null;
      }
    }();
  }

  Future<int?> _sealProgressiveAssembly(
    _ParallelSession session,
    File staging,
  ) async {
    final state = session.progressiveAssembly;
    if (state == null) return null;
    state.sealing = true;
    await state.inFlight;
    var adopted = false;
    try {
      if (state.failed ||
          state.stage?.path != staging.path ||
          state.copiedBytes == 0 ||
          !_progressiveAllowed(session, state) ||
          state.writer == null ||
          !await _progressiveHeadroom(session, state, staging))
        return null;
      final overlapBytes = state.copiedBytes;
      var position = 0;
      final sourceStamps = <String, AssemblySourceStamp>{};
      for (final part in session.parts) {
        if (!part.complete || part.launched || part.from != position)
          return null;
        final existing = state.sources[part];
        if (existing == null &&
            !await _copyProgressivePart(session, state, part)) {
          return null;
        }
        final source = state.sources[part]!;
        if (!p.equals(source.path, await part.task.filePath()) ||
            sourceStamps.containsKey(source.path))
          return null;
        sourceStamps[source.path] = source.stamp;
        position += part.size;
      }
      if (position != session.size ||
          state.copiedBytes != session.size ||
          !await state.writer!.sourcesUnchanged(sourceStamps) ||
          !_progressiveAllowed(session, state))
        return null;
      final writer = state.writer!;
      state.writer = null;
      // The unchanged publication path reopens and flushes this live file
      // before independently hashing it and writing the durable marker.
      await writer.close();
      if (!_progressiveAllowed(session, state) ||
          !await assemblyPartMatchesLength(staging, session.size))
        return null;
      adopted = true;
      return overlapBytes;
    } catch (_) {
      // The cache never replaces its input files; rebuild on any ambiguity.
      return null;
    } finally {
      if (adopted) {
        session.progressiveAssembly = null;
      } else {
        await _discardProgressiveAssembly(session);
      }
    }
  }

  Future<void> _announceAssembly(_ParallelSession session) async {
    // All received bytes are durable, but publication is still active work.
    // Clear the prior network estimate rather than freezing the UI just below
    // 100% with a one-second ETA while the local file is assembled and hashed.
    session.cancelAggregateProgress();
    _speedTelemetry.resetSpeed(session.task.taskId);
    if (!session.parentRunningReported) {
      await _status(session, TaskStatus.running);
    }
    onUpdate(
      TaskProgressUpdate(session.task, 1, session.size, 0, Duration.zero),
    );
  }

  // A failed opportunistic copy is suppressed while the network is busy.
  // Once every range has arrived, retry the first uncommitted slot locally,
  // once per (generation, source epoch, offset). Reuse the normal copy,
  // checkpoint, owner and publication gates; never enqueue another transfer.
  bool _retryFinalSettledRange(_ParallelSession session) {
    if (session.settledSuppressed != session.generation ||
        session.parts.any((part) => !part.complete || part.launched)) {
      return false;
    }
    final missing = session.parts.firstWhere((part) => part.settledDigest == null);
    final key = (session.generation, session.sourceReplacementEpoch, missing.from);
    if (session.finalSettleRetry == key) {
      return session.finalSettleTimer != null;
    }
    session.finalSettleTimer?.cancel();
    session.finalSettleRetry = key;
    _recordDiagnostic('assembly.finalRangeRetry', {
      'taskId': session.task.taskId,
      'offset': missing.from,
    });
    // Keep the timer in place until its serialized turn (duplicate native
    // callbacks may already be queued). Pause/cancel/dispose cancel the timer.
    late final Timer timer;
    timer = Timer(recoveryDelay, () {
      unawaited(session.serialize(() async {
        if (!identical(session.finalSettleTimer, timer)) return;
        session.finalSettleTimer = null;
        if (!_canSettle(session) ||
            session.generation != key.$1 ||
            session.sourceReplacementEpoch != key.$2) return;
        session.settledSuppressed = null;
        _scheduleSettledRange(session);
      }));
    });
    session.finalSettleTimer = timer;
    return true;
  }

  Future<void> _assemble(_ParallelSession session) async {
    if (session.readyToPublish != null) {
      await _recoverReadyPublication(session);
      return;
    }
    final assemblyWatch = Stopwatch()..start();
    _recordDiagnostic('assembly.begin', {
      'taskId': session.task.taskId,
      'totalBytes': session.size,
      'count': session.parts.length,
    });
    final target = File(await session.task.filePath());
    if (await FileSystemEntity.type(target.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      if (await _adoptCompletedTarget(session)) return;
      await _pause(session);
      return;
    }

    if (reclaimSettledRangeFiles || session.settledStoreId != null) {
      if (session.settling || session.settledPending) return;
      if (session.parts.every((part) => part.settledDigest != null)) {
        if (session.nativeDeadlineTimer != null) return;
        if (session.nativeIncremental && !await _sealIncrementalStore(session, deferDeadline: true)) {
          await _waitForIncrementalSeal(session);
          return;
        }
        if (!_canSettle(session)) return;
        await _publishSettled(session, target);
        return;
      }
      if (session.settledSuppressed != session.generation && _canSettle(session)) {
        if (session.nativeIncremental && !session.parts.any((p) => _eligibleSettledSlot(session, p))) {
          await _waitForIncrementalSeal(session);
        } else {
          _scheduleSettledRange(session);
        }
        return;
      }
      if (session.nativeDeadlineTimer != null) return;
      if (session.nativeIncremental && !await _sealIncrementalStore(session, deferDeadline: true)) {
        await _waitForIncrementalSeal(session);
        return;
      }
      // A mixed checkpoint cannot use the numbered-only assembly fallback.
      // Don't turn a single earlier copy/probe error into a user pause at 100%.
      if (session.parts.any((part) => part.settledDigest != null)) {
        if (!_canSettle(session) || _retryFinalSettledRange(session)) return;
        _recordDiagnostic('assembly.finalRangeBlocked', {
          'taskId': session.task.taskId,
          'reason': session.settledInsufficientStorage ? 'insufficientStorage' : 'unverifiedRange',
        });
        if (session.settledInsufficientStorage) {
          onAssemblyFailure?.call(ParallelAssemblyFailure(
            parentTaskId: session.task.taskId,
            reason: ParallelAssemblyFailureReason.insufficientStorage,
          ));
        }
        await _parkForStorageFailure(session);
        return;
      }
    }
    final staging = File('${target.path}.assembling');
    final overlapBytes = await _sealProgressiveAssembly(session, staging);
    if (overlapBytes != null) {
      if (!_disposed && !session.deleted && !session.pauseRequested) {
        if (!await _matchesFallbackDigests(session, staging)) {
          await _pause(session);
          return;
        }
        await _announceAssembly(session);
        if (!await _promoteCompletedFile(
          session, staging, target, observePauseFence: true,
        )) {
          // A ready marker makes staging authoritative for recovery. Without
          // one, a stopped session can release its private scratch outright.
          if ((session.pauseRequested || session.deleted || _disposed) &&
              session.readyToPublish == null) {
            try {
              if (await FileSystemEntity.type(staging.path, followLinks: false) ==
                  FileSystemEntityType.file) await staging.delete();
            } on FileSystemException {
              // Restart and cancel can still clean a disposable stage.
            }
          }
          return;
        }
        await _finishCompleteSession(session);
        _recordDiagnostic('assembly.complete', {
          'taskId': session.task.taskId,
          'totalBytes': session.size,
          'count': session.parts.length,
          'durationMs': assemblyWatch.elapsedMilliseconds,
          'overlapBytes': overlapBytes,
        });
      }
      return;
    }
    try {
      // Verify every durable source and settled writer before discarding stale
      // staging. Keep the ranges as the recovery authority throughout assembly.
      if (!await _assemblyPreflight(session)) {
        await _pause(session);
        return;
      }
      final stagingType = await FileSystemEntity.type(
        staging.path,
        followLinks: false,
      );
      if (stagingType != FileSystemEntityType.notFound) {
        if (stagingType != FileSystemEntityType.file) {
          await _pause(session);
          return;
        }
        // Release the previous allocation before measuring replacement room.
        // File length alone does not prove allocated space or valid content.
        await staging.delete();
      }
    } on FileSystemException {
      await _pause(session);
      return;
    }
    if (!await _hasAssemblyHeadroom(
      session,
      target,
      remainingBytes: session.size,
    )) {
      // If the very first slot's opportunistic pack missed its probe, no
      // settled digest exists yet. The eager fallback needs an entire *extra*
      // episode; one range can still fit and be reclaimed progressively.
      if (reclaimSettledRangeFiles && !session.settledInsufficientStorage &&
          _canSettle(session) && _retryFinalSettledRange(session)) return;
      await _handleAssemblyStorageFailure(session, staging);
      return;
    }

    await _announceAssembly(session);

    RandomAccessFile? output;
    ParallelAssemblyWriter? writer;
    Future<void> closeStaging() async {
      final worker = writer;
      final file = output;
      writer = null;
      output = null;
      if (worker != null) {
        await worker.close();
      } else {
        await file?.close();
      }
    }
    try {
      if (session.size >= _parallelAssemblyWorkerThresholdBytes) {
        try {
          writer = await ParallelAssemblyWriter.tryOpen(
            staging.path,
            session.size,
            _parallelAssemblyReadBytes,
          );
        } on IsolateSpawnException {
          // Before the worker opens staging, keep the original async path if
          // the VM cannot start another isolate.
        }
      }
      if (writer == null) {
        final file = await staging.open(mode: FileMode.write);
        output = file;
        await file.truncate(session.size);
        await file.setPosition(0);
      }
      var assembledBytes = 0;
      for (final part in session.parts) {
        final file = File(await part.task.filePath());
        if (!await assemblyPartMatchesLength(file, part.size)) {
          await _pause(session);
          return;
        }
        if (!await _hasAssemblyHeadroom(session, target, remainingBytes: 0)) {
          await closeStaging();
          await _handleAssemblyStorageFailure(session, staging);
          return;
        }
        final worker = writer;
        if (worker != null) {
          final copied = await worker.copy(file.path, part.size);
          if (session.deleted) return;
          if (!copied) {
            await _pause(session);
            return;
          }
          assembledBytes += part.size;
          continue;
        }
        var remainingPartBytes = part.size;
        final input = await file.open();
        try {
          while (true) {
            // The async Dart read allocates its requested capacity. Once a
            // range is nearly exhausted, one extra byte is enough to detect
            // growth; don't reserve another full block just to prove EOF.
            final bytes = await input.read(
              assemblyReadLimit(
                _parallelAssemblyReadBytes,
                remainingPartBytes,
                session.size - assembledBytes,
              ),
            );
            if (session.deleted) return;
            if (bytes.isEmpty) break;
            if (bytes.length > remainingPartBytes ||
                assembledBytes + bytes.length > session.size) {
              await _pause(session);
              return;
            }
            await output!.writeFrom(bytes);
            remainingPartBytes -= bytes.length;
            assembledBytes += bytes.length;
          }
        } finally {
          await input.close();
        }
        if (remainingPartBytes != 0) {
          await _pause(session);
          return;
        }
      }
      if (assembledBytes != session.size) {
        await _pause(session);
        return;
      }
      final worker = writer;
      if (worker != null) {
        writer = null;
        await worker.flushAndClose();
      } else {
        await output!.flush();
      }
    } on FileSystemException catch (error) {
      if (!_isInsufficientStorageError(error)) {
        await _pause(session);
        return;
      }
      try {
        await closeStaging();
      } catch (_) {}
      await _handleAssemblyStorageFailure(session, staging, error: error);
      return;
    } finally {
      try {
        await closeStaging();
      } catch (_) {}
    }
    if (session.deleted) return;
    if (!await assemblyPartMatchesLength(staging, session.size) ||
        !await _matchesFallbackDigests(session, staging)) {
      await _pause(session);
      return;
    }
    if (!await _promoteCompletedFile(session, staging, target)) return;
    await _finishCompleteSession(session);
    _recordDiagnostic('assembly.complete', {
      'taskId': session.task.taskId,
      'totalBytes': session.size,
      'count': session.parts.length,
      'durationMs': assemblyWatch.elapsedMilliseconds,
    });
  }
}

class _IncrementalCacheMiss implements Exception {
  const _IncrementalCacheMiss(this.digest);
  final String digest;
}

class _IncrementalProofChanged implements Exception {
  const _IncrementalProofChanged(this.digest);
  final String digest;
}

class _PartSourceVerification {
  final Completer<void> cancelled = Completer<void>();
  bool needsPause = false;
  bool exhausted = false;
}

final class _ProgressiveAssembly {
  _ProgressiveAssembly(this.generation, this.sourceEpoch);

  final int generation;
  final int sourceEpoch;
  final sources = <_DownloadPart, ({String path, AssemblySourceStamp stamp})>{};
  ParallelAssemblyWriter? writer;
  File? stage;
  Future<void>? inFlight;
  Future<void>? discarding;
  int copiedBytes = 0;
  bool sealing = false;
  bool stopped = false;
  bool failed = false;
}

class _ParallelSession {
  _ParallelSession(
    this.task,
    this.manifest,
    this.parts, {
    this.generation = 0,
    this.resourceValidator,
    this.resourceValidatorQualified = true,
  }) : partsByTaskId = <String, _DownloadPart>{
         for (final part in parts) part.task.taskId: part,
       },
       _creditedBytes = parts.fold<int>(0, (sum, part) => sum + part.durableBytes);

  ParallelDownloadTask task;
  final File manifest;
  final List<_DownloadPart> parts;
  final Map<String, _DownloadPart> partsByTaskId;
  bool active = false;
  bool completed = false;
  bool get allRangesSettled {
    final id = settledStoreId;
    if (id == null || parts.any((part) => !part.complete || part.launched))
      return false;
    // A cold restore of an already committed rename may have revalidated
    // numbered originals and cleared per-slot digests. _readReadyPromotion
    // previously validated the absolute source against the private owner.
    final ready = readyToPublish;
    return (ready != null &&
            p.basename(ready.sourcePath) == '.settled-$id.stage') ||
        parts.every((part) => part.settledDigest != null);
  }

  // Synchronous intent fence: true from the instant pause() is requested until
  // an explicit start/resume begins a new generation.
  bool pauseRequested = false;
  bool deleted = false;
  bool sourceRefreshPending = false;
  // Transient Dart admission hold; the exact per-part lookup generation is
  // persisted separately and native ownership is never revoked by this flag.
  bool retryMetadataPreflightDeferred = false;
  Timer? retryMetadataPreflightTimer;
  void clearRetryMetadataPreflight() {
    retryMetadataPreflightTimer?.cancel();
    retryMetadataPreflightTimer = null;
    retryMetadataPreflightDeferred = false;
  }
  bool fullBodyCancellationPending = false;
  bool checkpointMigrationFailed = false;
  _ReadyPromotion? readyToPublish;
  bool publicationOwnershipKnown = true;
  _ProgressiveAssembly? progressiveAssembly;
  int? progressiveSuppressedGeneration;
  String? settledStoreId;
  String? nativeAssemblyId;
  String? largeSnapshotAssemblyId;
  // The old private writer was sealed. In this retained wide layout never
  // replace its provenance with a hash first taken from an app-visible path.
  bool requireWideOriginProof = false;
  bool needsWideOriginProof(_DownloadPart part) =>
      requireWideOriginProof && part.size > kDownloadIOSHistoricalRangeProofBytes;
  bool get nativeLargeSnapshotAssembly => nativeIncremental && nativeAssemblyId != null &&
      nativeAssemblyId == largeSnapshotAssemblyId;
  bool hasWideNativeReceipt(_DownloadPart part) => nativeLargeSnapshotAssembly &&
      part.size > kDownloadIOSHistoricalRangeProofBytes;
  bool nativeStageRejected = false;
  bool nativeStageEnrolled = false;
  bool nativeIncremental = false;
  String? incrementalCleanupId;
  (int, bool)? incrementalSealTried;
  Timer? incrementalSealTimer;
  Timer? nativeDeadlineTimer;
  int nativeDeadlineBackoff = 0;
  final deadlineSlots = <_DownloadPart>{};
  Timer? reclaimTimer;
  final deferredNativeSlots = <_DownloadPart>{};
  final pendingReclaims = <_DownloadPart>{};
  final reclaimAttempts = <_DownloadPart,int>{};
  final historicalStageRetries = <_DownloadPart,int>{};
  final snapshotWorkRetries = <_DownloadPart, ({int attempt, int staged, int hashed, int stalls})>{};
  bool settledOwned = false;
  bool waitingForSettledOwners = false;
  bool settledAncestorsSynced = false;
  int unverifiedSettledBytes = 0;
  bool settledPending = false;
  bool settling = false;
  int? settledSuppressed;
  (int, String, String)? finalDispatchScope;
  int finalDispatchCount = 0;
  bool settledInsufficientStorage = false;
  (int, int, int)? finalSettleRetry;
  Timer? finalSettleTimer;
  Future<String>? settledCopy;
  int generation;
  int checkpointSequence = 0;
  String? resourceValidator;
  bool resourceValidatorQualified;
  // Transient scheduling only, never a transport owner or persisted byte claim.
  int? nativeCapacityBlockedAt;
  int connectionCeiling = kDownloadPartsMin;
  int lastHealthyConnections = 0;
  bool slowStartComplete = false;
  List<int> rampBatches = const <int>[];
  int rampBatchIndex = 0;
  int currentBatchRemaining = 0;
  final Set<String> currentBatchPendingIds = {};
  Timer? aggregateProgressTimer;
  bool aggregateProgressDirty = false;
  Timer? progressPersistTimer;
  bool progressPersistDirty = false;
  Timer? diskProgressTimer;
  Timer? coordinatorRecoveryTimer;
  int lastDiskObservedBytes = -1;
  DateTime? lastDiskObservedAt;
  double diskObservedSpeed = 0;
  DateTime? lastCheckpointAt;
  DateTime? lastStatusAt;
  String? lastDiagnosticStatus;
  DateTime? lastDiagnosticAdvanceAt;
  DateTime? lastDiagnosticHeartbeatAt;
  int lastDiagnosticLiveBytes = -1;
  int lastDiagnosticDurableBytes = -1;
  int lastDiagnosticCheckpointBytes = -1;
  final Set<String> activeDiagnosticAnomalies = <String>{};
  bool parentRunningReported = false;
  DateTime? lastHostProfileSampleAt;
  Future<void> _pending = Future<void>.value();
  Future<void> parentRecordWrite = Future<void>.value();
  int sourceReplacementEpoch = 0;
  bool sourceReplacementActive = false;

  // Ranges are fixed for the life of this session, including across source
  // replacement and child retries. Only their task handles/state can mutate.
  late final int size = parts.fold(0, (sum, part) => sum + part.size);
  int _creditedBytes;
  int get creditedBytes => _creditedBytes - unverifiedSettledBytes;

  void setDurableBytes(_DownloadPart part, int bytes) {
    _creditedBytes += bytes - part._durableBytes;
    part._durableBytes = bytes;
  }
  double get progress => size <= 0
      ? 0
      : (parts.fold<double>(
              0,
              (sum, part) => sum + part.size * part.credibleProgress,
            ) - unverifiedSettledBytes) / size;
  double get durableProgress => size <= 0 ? 0 : creditedBytes / size;
  Future<void> get idle async {
    await _pending;
    await parentRecordWrite;
  }

  void cancelAggregateProgress() {
    aggregateProgressTimer?.cancel();
    aggregateProgressTimer = null;
    aggregateProgressDirty = false;
  }

  void cancelProgressPersist() {
    progressPersistTimer?.cancel();
    progressPersistTimer = null;
    progressPersistDirty = false;
  }

  void cancelDiskProgressPoll() {
    diskProgressTimer?.cancel();
    diskProgressTimer = null;
    lastDiskObservedBytes = -1;
    lastDiskObservedAt = null;
    diskObservedSpeed = 0;
  }

  void clearDeferredDeadline({bool resetBackoff = true}) {
    nativeDeadlineTimer?.cancel();
    nativeDeadlineTimer = null;
    deferredNativeSlots.removeAll(deadlineSlots);
    deadlineSlots.clear();
    if (resetBackoff) nativeDeadlineBackoff = 0;
  }

  void cancelCoordinatorRecovery() {
    clearDeferredDeadline();
    reclaimTimer?.cancel();
    reclaimTimer = null;
    pendingReclaims.clear();
    deferredNativeSlots.clear();
    reclaimAttempts.clear();
    historicalStageRetries.clear();
    snapshotWorkRetries.clear();
    incrementalSealTimer?.cancel();
    incrementalSealTimer = null;
    coordinatorRecoveryTimer?.cancel();
    coordinatorRecoveryTimer = null;
    clearRetryMetadataPreflight();
    finalSettleTimer?.cancel();
    finalSettleTimer = null;
  }

  void resetRamp() {
    nativeCapacityBlockedAt = null;
    cancelPartRetries();
    activeDiagnosticAnomalies.clear();
    lastDiagnosticAdvanceAt = DateTime.now();
    lastDiagnosticHeartbeatAt = null;
    connectionCeiling = kDownloadPartsMin;
    lastHealthyConnections = 0;
    slowStartComplete = false;
    rampBatches = const <int>[];
    rampBatchIndex = 0;
    currentBatchRemaining = 0;
    currentBatchPendingIds.clear();
  }

  void cancelPartRetries() {
    for (final part in parts) {
      part.recoveryTimer?.cancel();
      part.recoveryTimer = null;
      part.pendingStartLeaseTimer?.cancel();
      part.pendingStartLeaseTimer = null;
      part.startControlRecoveryPending = false;
      part.tailStallTimer?.cancel();
      part.tailStallTimer = null;
    }
  }

  Future<T> serialize<T>(Future<T> Function() action) {
    final next = _pending.then((_) => action());
    _pending = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }
}

DownloadTask _canonicalMultipartPartTask(DownloadTask task, int from, int to) {
  final headers = Map<String, String>.from(task.headers)
    ..removeWhere((key, _) {
      final normalized = key.toLowerCase();
      return normalized == 'range' || normalized == 'accept-encoding';
    });
  headers['Range'] = 'bytes=$from-$to';
  headers['Accept-Encoding'] = 'identity';
  return task.copyWith(headers: headers);
}

int? _attemptGenerationFromMetadata(String metadata) {
  try {
    final raw = metadata.trim();
    if (raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    return (decoded['attemptGeneration'] as num?)?.toInt();
  } catch (_) {
    return null;
  }
}

class _DownloadPart {
  _DownloadPart(
    DownloadTask task,
    this.from,
    this.to, {
    this.progress = 0,
    this.complete = false,
    this.attemptGeneration = 0,
    this.sourceValidationRequired = false,
    this.settledDigest,
    double? credibleProgress,
    int? durableBytes,
    this.needsCredibleProgressRepair = false,
    this.nativeFallbackDigest,
    this.nativePauseSource,
    this.pendingWideNativeReceipt,
    this.recoveryAttempts = 0,
    this.retryNotBefore,
    this.pendingRetryMetadataGeneration,
  }) : task = _canonicalMultipartPartTask(task, from, to),
       _durableBytes = complete
           ? to - from + 1
           : (durableBytes ?? 0).clamp(0, to - from + 1).toInt(),
       credibleProgress = complete
           ? 1
           : (credibleProgress ??
                     (progress >= kParallelNativeCompletionSentinel
                         ? 0
                         : progress))
                 .clamp(0.0, 1.0)
                 .toDouble();

  DownloadTask task;
  final int from;
  final int to;

  ({String metadata, int? attempt})? _attemptMetadata;

  int? attemptFromCallback(String metadata) {
    // Late or unfamiliar callbacks still go through the full parser without
    // evicting or poisoning the one-entry cache for the current transport.
    final currentMetadata = task.metaData;
    if (metadata != currentMetadata) {
      return _attemptGenerationFromMetadata(metadata);
    }
    final cached = _attemptMetadata;
    if (cached != null && cached.metadata == currentMetadata) {
      return cached.attempt;
    }
    final attempt = _attemptGenerationFromMetadata(currentMetadata);
    _attemptMetadata = (metadata: currentMetadata, attempt: attempt);
    return attempt;
  }

  /// Raw native/resume marker. This may legitimately be 0.999 while the
  /// complete callback is pending, so it is not used for parent byte totals.
  double progress;

  /// Presentation/history progress. It can be informed by native callbacks but
  /// is never persisted as byte authority.
  double credibleProgress;

  /// Exact recoverable bytes proven by a visible part file or completion.
  int _durableBytes;
  int get durableBytes => _durableBytes;

  bool complete;
  String? settledDigest;
  int attemptGeneration;
  bool sourceValidationRequired;
  bool launched = false;
  double speed = 0;
  int recoveryAttempts;
  DateTime? retryNotBefore;
  int? pendingRetryMetadataGeneration;
  bool retryCheckpointPending = false;
  Timer? recoveryTimer;
  _PartSourceVerification? sourceVerification;
  Timer? pendingStartLeaseTimer;
  bool startControlRecoveryPending = false;
  Timer? tailStallTimer;
  double tailWatchProgress = -1;
  bool tailRecoveryAttempted = false;
  bool needsCredibleProgressRepair;
  FileStat? incrementalSourceStamp;
  // An observed source drift permanent-fences the current attempt to the
  // historical read-only proof, even across nonmonotonic/coarse FileStat times.
  int? historicalSourceProofAttempt;
  String? nativeFallbackDigest;
  ({int attempt, int origin, String digest})? nativePauseSource;
  // Persistent quarantine only: not a receipt, offset or resume permit.
  ({int attempt, int? retainedPrefix})? pendingWideNativeReceipt;
  int lastNativeBridgeBytes = -1;
  DateTime? lastNativeBridgeAt;
  DateTime? lastProgressAdvanceAt;

  int get size => to - from + 1;

  factory _DownloadPart.fromJson(Map<String, dynamic> json) {
    final restored = Task.createFromJson(
      Map<String, dynamic>.from(json['task'] as Map),
    ) as DownloadTask;
    final complete = json['complete'] as bool;
    final digest = json['settledDigest'];
    if (digest != null &&
        (!complete || digest is! String || digest.length != 64 ||
         !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest))) {
      throw const FormatException('Invalid settled range proof');
    }
    final fallbackDigest = json['nativeFallbackDigest'];
    if (fallbackDigest != null && (fallbackDigest is! String || fallbackDigest.length != 64 ||
        !_settledDiscoveryDigest.hasMatch(fallbackDigest) ||
        (digest != null && digest != fallbackDigest))) {
      throw const FormatException('Invalid native fallback proof');
    }
    final rawProgress = (json['progress'] as num).toDouble();
    final savedCredible = json['credibleProgress'];
    final hasSavedCredible = savedCredible is num;
    final savedDurableBytes = json['durableBytes'];
    final hasSavedDurableBytes = savedDurableBytes is num;
    final legacyTailSentinel =
        !complete &&
        (!hasSavedCredible || !hasSavedDurableBytes) &&
        rawProgress >= kParallelNativeCompletionSentinel;
    final pauseSource = json['nativePauseSource'];
    final pauseDigest = pauseSource is Map ? pauseSource['digest'] : null;
    final pauseAttempt = pauseSource is Map ? pauseSource['attempt'] : null;
    final pauseOrigin = pauseSource is Map
        ? pauseSource['origin'] ?? (pauseAttempt is int ? pauseAttempt - 1 : null)
        : null;
    // A malformed optional receipt supplies no bytes. Do not discard other
    // valid completed ranges just because this checkpoint cannot resume.
    final usablePauseReceipt = pauseDigest is String && pauseDigest.length == 64 &&
        _settledDiscoveryDigest.hasMatch(pauseDigest) && pauseAttempt is int &&
        pauseOrigin is int && pauseOrigin > 0 && pauseAttempt > pauseOrigin;
    final pendingGeneration = json['pendingRetryMetadataGeneration'];
    final attemptGeneration = (json['attemptGeneration'] as num?)?.toInt() ?? 0;
    final pendingWide = json['pendingWideNativeReceipt'];
    ({int attempt, int? retainedPrefix})? wide;
    if (pendingWide != null) {
      final size = (json['to'] as int) - (json['from'] as int) + 1;
      final rawAttempt = pendingWide is Map ? pendingWide['attempt'] : null;
      final retained = pendingWide is Map ? pendingWide['retainedPrefix'] : null;
      if (pendingWide is! Map || complete || rawAttempt is! int || rawAttempt <= 0 ||
          rawAttempt != attemptGeneration ||
          (retained != null && (retained is! int ||
              (retained != _contradictoryWideNativePrefix &&
                  (retained <= 0 || retained >= size))))) {
        throw const FormatException('Invalid pending native wide receipt');
      }
      wide = (attempt: rawAttempt, retainedPrefix: retained as int?);
    }
    if (pendingGeneration != null &&
        (pendingGeneration is! int || pendingGeneration <= 0 || pendingGeneration > attemptGeneration)) {
      throw const FormatException('Invalid pending retry metadata generation');
    }
    return _DownloadPart(
      restored.copyWith(retries: kDownloadPartRetries),
      json['from'] as int,
      json['to'] as int,
      progress: complete ? 1 : rawProgress,
      complete: complete,
      settledDigest: digest as String?,
      attemptGeneration: (json['attemptGeneration'] as num?)?.toInt() ?? 0,
      sourceValidationRequired: json['sourceValidationRequired'] == true,
      pendingRetryMetadataGeneration: pendingGeneration as int?,
      recoveryAttempts: ((json['recoveryAttempts'] as num?)?.toInt() ?? 0)
          .clamp(0, 1000000),
      retryNotBefore: json['retryNotBefore'] is int
          ? DateTime.fromMillisecondsSinceEpoch(json['retryNotBefore'] as int)
          : null,
      credibleProgress: complete
          ? 1
          : (hasSavedCredible ? savedCredible.toDouble() : null),
      durableBytes: complete
          ? (json['to'] as int) - (json['from'] as int) + 1
          : (hasSavedDurableBytes ? savedDurableBytes.toInt() : 0),
      nativeFallbackDigest: fallbackDigest as String?,
      pendingWideNativeReceipt: wide,
      nativePauseSource: usablePauseReceipt
          ? (attempt: pauseAttempt, origin: pauseOrigin, digest: pauseDigest)
          : null,
      needsCredibleProgressRepair:
          legacyTailSentinel || (!complete && !hasSavedDurableBytes),
    );
  }

  Map<String, dynamic> toJson() => {
    'task': task.toJson(),
    'from': from,
    'to': to,
    'progress': progress,
    'credibleProgress': credibleProgress,
    'durableBytes': durableBytes,
    'complete': complete,
    if (settledDigest != null) 'settledDigest': settledDigest,
    'attemptGeneration': attemptGeneration,
    'sourceValidationRequired': sourceValidationRequired,
    if (pendingWideNativeReceipt case final pending?) 'pendingWideNativeReceipt': {
      'attempt': pending.attempt,
      if (pending.retainedPrefix != null) 'retainedPrefix': pending.retainedPrefix,
    },
    if (nativeFallbackDigest != null) 'nativeFallbackDigest': nativeFallbackDigest,
    if (nativePauseSource case final source?) 'nativePauseSource': {
      'attempt': source.attempt, 'origin': source.origin, 'digest': source.digest,
    },
    'recoveryAttempts': recoveryAttempts,
    if (pendingRetryMetadataGeneration != null)
      'pendingRetryMetadataGeneration': pendingRetryMetadataGeneration,
    if (retryNotBefore != null)
      'retryNotBefore': retryNotBefore!.millisecondsSinceEpoch,
  };
}

class _ReadyPromotion {
  const _ReadyPromotion(this.sourcePath, this.sha256Digest);
  final String sourcePath;
  final String sha256Digest;

  Map<String, Object> toJson(_ParallelSession session) => <String, Object>{
    'parentTaskId': session.task.taskId,
    'generation': session.generation,
    'sourcePath': sourcePath,
    'expectedBytes': session.size,
    'sha256': sha256Digest,
  };
}

class _ManifestRestoreCandidate {
  const _ManifestRestoreCandidate({
    required this.file,
    required this.sequence,
    required this.modifiedMillis,
    required this.isTemp,
  });

  final File file;
  final int sequence;
  final int modifiedMillis;
  final bool isTemp;
}
