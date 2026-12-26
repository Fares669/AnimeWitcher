import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:background_downloader/background_downloader.dart';
import 'package:background_downloader/src/desktop/desktop_downloader.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart'
    show mapEquals, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/scheduler.dart' show AppLifecycleState, SchedulerBinding;
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../download_concurrency.dart';
import '../download_continued_processing_service.dart';
import '../download_http_validator.dart';
import '../download_parallel.dart';
import '../download_source_verification.dart';
import '../persistent_parallel_download.dart';
import '../../network/http_defaults.dart';
import '../../utils/local_file_io.dart';
import '../../utils/download_resume.dart';
import 'download_file_planner_v2.dart';
import 'download_persistent_storage_v2.dart';
import 'download_v2_diagnostics.dart';
import 'download_v2_models.dart';
import 'download_v2_identity.dart';
import 'manga_chapter_manifest_v2.dart';
import 'manga_chapter_transport_v2.dart';

/// Package-neutral description of one V2 parent transfer.
///
/// [parallelChunks] is the requested connection ceiling. On iOS the production
/// gateway may satisfy widths greater than one with durable immutable byte
/// ranges. That transport-private range state never enters the V2 logical store.
final class DownloadTaskSpecV2 {
  const DownloadTaskSpecV2({
    required this.taskId,
    required this.url,
    required this.destinationPath,
    required this.headers,
    required this.allowPause,
    required this.retries,
    required this.parallelChunks,
    this.expectedBytes,
  }) : assert(taskId != ''),
       assert(url != ''),
       assert(destinationPath != ''),
       assert(retries >= 0),
       assert(parallelChunks > 0);

  final String taskId;
  final String url;
  final String destinationPath;
  final Map<String, String> headers;
  final bool allowPause;
  final int retries;
  final int parallelChunks;
  final int? expectedBytes;
}

abstract interface class BackgroundDownloaderGateway {
  Future<void> initialize();

  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec);

  Future<DownloadTransportHandle?> attach(String taskId);

  Future<List<DownloadTransportHandle>> rehydrate();

  Future<void> removeTracking(String taskId);
}

abstract interface class DownloadTransportHandle {
  String get taskId;

  DownloadTransportSnapshot get current;

  Stream<DownloadTransportSnapshot> get snapshots;

  Future<bool> pause();

  Future<bool> resume();

  Future<bool> cancel();
}

typedef DownloadTransportLiveMetricsV2 = ({
  DownloadTransportStatus status,
  Duration timeRemaining,
});

abstract interface class _LiveMetricDownloadHandle {
  DownloadTransportLiveMetricsV2 get liveMetrics;
}

extension DownloadTransportLiveMetrics on DownloadTransportHandle {
  /// Only read status/ETA when aggregating attached page workers. Custom
  /// transports still get the same one live snapshot read as before.
  DownloadTransportLiveMetricsV2 get liveMetrics {
    final handle = this;
    if (handle is _LiveMetricDownloadHandle) {
      return (handle as _LiveMetricDownloadHandle).liveMetrics;
    }
    final snapshot = current;
    return (status: snapshot.status, timeRemaining: snapshot.timeRemaining);
  }
}

/// The coordinator accepted a pause, but its recovery checkpoint could not be
/// validated/persisted. Keep the user's paused intent even though no safely
/// settled paused snapshot was published; resume must retry the checkpoint.
final class DownloadPauseCheckpointException implements Exception {
  const DownloadPauseCheckpointException(this.cause);
  final Object cause;
  @override
  String toString() => 'Download pause checkpoint could not be saved: $cause';
}

/// A final failure is not proof that the package discarded its partial file.
abstract interface class RetainedCheckpointRetryTransportV2 {
  /// Rechecks the exact saved request, all unfinished ranges and old ownership.
  /// Never creates a replacement transfer or uses progress as byte authority.
  Future<bool> canRetryRetainedCheckpoint();
}

/// A settled package owner can report verified checkpoint bytes separately
/// from throttled UI progress. This never grants resume/completion authority.
abstract interface class SettledCheckpointProgressTransportV2 {
  Future<DownloadTransportSnapshot?> verifySettledCheckpointProgress({int? expectedBytes});
}

/// Genuine package TaskStatusUpdate sequence. Polling current snapshots or
/// receiving progress/hold callbacks must not masquerade as another attempt
/// settling with the old failed status.
abstract interface class RetainedRetryStatusClockV2 {
  int get exactStatusRevision;
}

/// Explicit Delete/Restart may retire a stopped desktop package checkpoint
/// even when its aggregate ResumeData was consumed before a failure.
abstract interface class SettledPackageCheckpointCleanupV2 {
  /// Returns true only for a package-owned, physically settled desktop task.
  /// Other platforms use their existing native cancellation path.
  Future<bool> deleteSettledPackageCheckpoint(
    String taskId, {
    bool retained = false,
  });
}

/// Optional in-place source renewal for transports with durable range ownership.
/// A false result preserves the old checkpoint; callers must not fall back to
/// cancellation/restart because the new source could be a different resource.
abstract interface class SourceRenewingDownloadTransportHandleV2 {
  /// Interrupt current verification before a stop command waits in its FIFO.
  void interruptSourceRenewal();

  Future<bool> replaceSource({
    required String url,
    required Map<String, String> headers,
    int? expectedBytes,
  });
}

/// Package terminal-status signal for one ordinary task. Parallel parents keep
/// their snapshot/child-ownership settlement path.
abstract interface class CompletingDownloadTransportHandleV2 {
  Future<void> get completion;
}

extension DownloadTransportSettlementV2 on DownloadTransportHandle {
  bool get isSettled => _transportSnapshotSettledV2(current);

  /// Observe before canceling; cancel the iterator when finished.
  Stream<void> settlement({bool requireNewSnapshot = false}) {
    if (!requireNewSnapshot) {
      if (this case CompletingDownloadTransportHandleV2(:final completion)) {
        return completion.asStream();
      }
    }
    return snapshots.where(_transportSnapshotSettledV2).map<void>((_) {});
  }
}

bool _transportSnapshotSettledV2(DownloadTransportSnapshot snapshot) =>
    (snapshot.isFinal || snapshot.status == DownloadTransportStatus.missing) &&
    (snapshot.activeConnections ?? 0) == 0;

/// Marker for a handle whose pause/resume settlement is complete at the handle
/// boundary. This covers both durable ranged
/// parents and ordinary single package DownloadTasks. Package-managed
/// ParallelDownloadTask parents deliberately do not implement it because they
/// need the child pause/readiness barrier.
abstract interface class SelfSettlingParallelDownloadTransportHandleV2 {}

/// Resume fences the original native pause and its pending checkpoint even
/// when an uncertain acknowledgement still exposes a running snapshot.
abstract interface class PauseFencedDownloadTransportHandleV2 {}

/// V2 transport adapter over background_downloader 9.6.
///
/// background_downloader remains the network/native execution authority. For
/// iOS downloads with proven byte-range support this adapter reuses the shared
/// durable immutable-range coordinator for splitting/checkpoint/assembly only;
/// every child range is still a package DownloadTask/URLSession transfer. This
/// also covers a user-selected width of one, because iOS cannot guarantee that
/// cancelByProducingResumeData returns resumable data for one giant DownloadTask.
/// The V2 logical store never persists child task IDs, byte ranges, or offsets.
const String kDownloadV2PackageGroup = 'downloads_v2';
const String kDownloadV2SilentPackageGroup = 'downloads_v2_silent';
const String kDownloadV2DurableParallelGroup = 'downloads_v2_ranges';
const _nativeControlAckTimeoutV2 = Duration(seconds: 5);

({String? parentId, Object? generation}) _nativeRangeIdentity(
  Object? metadata,
) {
  if (metadata is! Map) return (parentId: null, generation: null);
  final value = metadata['parentTaskId'];
  final parent = value is String ? value.trim() : '';
  return (
    parentId: parent.isEmpty ? null : parent,
    generation: metadata['attemptGeneration'],
  );
}

({String? parentId, Object? generation})? _nativeRangeRetryIdentity(Task task) {
  try {
    return _nativeRangeIdentity(jsonDecode(task.metaData));
  } catch (_) {
    // Preserve the legacy read order for non-JSON whitespace: a trimmed
    // valid app parent reaches the strict raw decoder and still fails closed.
    if (downloadInternalParentTaskId(task)?.startsWith('aw_v2_') == true) {
      rethrow;
    }
    return null;
  }
}

/// Match a positive attestation against the exact wide receipt request.
bool nativeWideTransportAttestationMatchesV2(
  Map<String, Object> request,
  Map<Object?, Object?> reply,
) {
  final range = request['range'];
  if (range is! Map ||
      range['attestWideTransportReceipt'] != true ||
      range['requireSnapshotReceipt'] != true ||
      range['requireCommittedReceipt'] != null ||
      range['sourceDigest'] != null ||
      reply['wideTransportReceiptVersion'] is! int ||
      reply['wideTransportReceiptVersion'] != 1 ||
      reply['snapshotReceiptVerified'] != true ||
      reply['committedReceiptVerified'] != null ||
      reply['snapshotPending'] != null ||
      reply['conflict'] != null ||
      reply['deferred'] != null) return false;
  final attempt = range['attemptGeneration'];
  final from = range['from'], to = range['to'], total = request['total'];
  final retained = reply['retainedPrefix'];
  final expected = range['expectedRetainedPrefix'];
  return request['id'] is String && reply['id'] == request['id'] &&
      request['parentTaskId'] is String && reply['parentTaskId'] == request['parentTaskId'] &&
      range['taskId'] is String && reply['taskId'] == range['taskId'] &&
      attempt is int && attempt > 0 && reply['attemptGeneration'] is int &&
      reply['attemptGeneration'] == attempt &&
      from is int && from >= 0 && to is int && to >= from && total is int && to < total &&
      reply['from'] is int && reply['from'] == from &&
      reply['to'] is int && reply['to'] == to &&
      reply['total'] is int && reply['total'] == total &&
      retained is int && retained >= 0 && retained < to - from + 1 &&
      (expected == null || (expected is int && expected > 0 && retained == expected));
}

/// Strict bounded-work reply from the negotiated snapshot-only channel.
/// Neither progress nor an uncertain response authorizes a fallback writer.
NativeAssemblySnapshotPending nativeSnapshotPendingReplyV2(
  Map<String, Object> request,
  Map<Object?, Object?> reply,
) {
  final range = request['range'];
  if (range is! Map ||
      range['requireSnapshotReceipt'] != true ||
      range['requireCommittedReceipt'] != null ||
      reply['snapshotPending'] != true ||
      reply['id'] != request['id'] ||
      reply['taskId'] != range['taskId'] ||
      range['taskId'] is! String ||
      reply['attemptGeneration'] != range['attemptGeneration'] ||
      range['attemptGeneration'] is! int ||
      (range['attemptGeneration'] as int) <= 0 ||
      reply['from'] != range['from'] ||
      reply['to'] != range['to'] ||
      reply['digest'] != null ||
      reply['snapshotReceiptVerified'] != null ||
      reply['committedReceiptVerified'] != null ||
      reply['conflict'] != null ||
      reply['deferred'] != null ||
      range['from'] is! int ||
      range['to'] is! int ||
      reply['stagedBytes'] is! int ||
      reply['hashedBytes'] is! int) {
    throw const NativeAssemblyRangeConflict();
  }
  final from = range['from'] as int, to = range['to'] as int;
  final size = to - from + 1;
  final staged = reply['stagedBytes'] as int, hashed = reply['hashedBytes'] as int;
  if (from < 0 || size <= 0 || staged < 0 || staged > size ||
      hashed < 0 || hashed > size || (hashed > 0 && staged != size)) {
    throw const NativeAssemblyRangeConflict();
  }
  return NativeAssemblySnapshotPending(staged, hashed);
}

/// The supported iOS hook captures headers synchronously before the package's
/// failed callback, whose wire format omits them. Resolve inside coordinator
/// serialization, before any retry or generation change.
Future<TaskStatusUpdate> resolveNativeRangeFailureV2(
  TaskStatusUpdate update, {
  bool forceAvailableForTesting = false,
}) async {
  if ((!forceAvailableForTesting && !Platform.isIOS) ||
      update.status != TaskStatus.failed ||
      update.task.group != kPersistentDownloadChunkGroup) {
    return update;
  }
  final task = update.task;
  final identity = _nativeRangeRetryIdentity(task);
  final parent = identity?.parentId;
  if (parent == null || !parent.startsWith('aw_v2_')) return update;
  final generation = identity?.generation;
  if (generation is! int ||
      generation <= 0 ||
      !RegExp('^${RegExp.escape(parent)}\\.part\\.[0-9]+\$')
          .hasMatch(task.taskId)) {
    throw StateError('Invalid retry metadata identity');
  }
  final row =
      await const MethodChannel(
            'com.animewitcher.app/download_continued_processing',
          )
          .invokeMapMethod<String, dynamic>('retryMetadataForRange', {
            'taskId': task.taskId,
            'parentTaskId': parent,
            'attemptGeneration': generation,
          })
          .timeout(_nativeControlAckTimeoutV2);
  if (row == null) return update;
  final status = row['httpStatus'];
  final retryAfter = row['retryAfter'];
  final responseDate = row['responseDate'];
  if (row['taskId'] != task.taskId ||
      row['parentTaskId'] != parent ||
      row['attemptGeneration'] != generation ||
      status is! int ||
      status < 100 ||
      status > 599 ||
      (retryAfter != null && retryAfter is! String) ||
      (responseDate != null && responseDate is! String)) {
    throw StateError('Native retry metadata identity or response is invalid');
  }
  final headers = <String, String>{...?update.responseHeaders};
  if (retryAfter is String) {
    headers.removeWhere((name, _) => name.toLowerCase() == 'retry-after');
    headers['retry-after'] = retryAfter;
  }
  if (responseDate is String) {
    headers.removeWhere((name, _) => name.toLowerCase() == 'date');
    headers['date'] = responseDate;
  }
  return update.copyWith(responseHeaders: headers, responseStatusCode: status);
}

/// Withdraws a previously exported native offer before Dart starts this range.
/// The native queue serializes this with its own claim/commit transaction. A
/// lost or malformed response must never authorize a second URLSession writer.
Future<bool> claimNativeRangeForDartV2(
  DownloadTask task, {
  required int observedAtMillis,
  bool forceAvailableForTesting = false,
}) async {
  if (!forceAvailableForTesting && !Platform.isIOS) return true;
  final (:parentId, :generation) = _nativeRangeIdentity(
    jsonDecode(task.metaData),
  );
  if (task.group != kPersistentDownloadChunkGroup ||
      parentId == null ||
      !parentId.startsWith('aw_v2_') ||
      generation is! int ||
      generation <= 0 ||
      !task.taskId.startsWith('$parentId.part.')) {
    throw StateError('Invalid native range claim identity');
  }
  try {
    final granted =
        await const MethodChannel(
              'com.animewitcher.app/download_continued_processing',
            )
            .invokeMethod<bool>('claimRangeForDart', <String, Object>{
              'taskId': task.taskId,
              'parentTaskId': parentId,
              'attemptGeneration': generation,
              'nativeOwnerAbsent': true,
              'observedAtMillis': observedAtMillis,
            })
            .timeout(_nativeControlAckTimeoutV2);
    if (granted == null) {
      throw StateError('Native range claim not acknowledged');
    }
    return granted;
  } on MissingPluginException {
    // Older builds cannot refill ranges natively, so they cannot own an offer.
    return true;
  }
}

/// The shared native range allocator distinguishes a definitely full queue
/// from an already-owned child. Only the latter can be adopted as a start.
enum NativeRangeCapacityDecision { granted, nativeOwned, capacityDeferred, unavailable }

enum NativeRangeCapacityRelease { neverSubmitted, settled }

/// One token per actual candidate package execution. This contains identity
/// only on the control bridge; the tagged package task retains its original
/// request and attempt metadata for the concrete native delegate.
final class NativeRangeCapacityLeaseV2 {
  NativeRangeCapacityLeaseV2(this.task, {required this.claimId}) {
    final metadata = jsonDecode(task.metaData);
    final (:parentId, :generation) = _nativeRangeIdentity(metadata);
    if (metadata is! Map<String, dynamic> ||
        task.group != kPersistentDownloadChunkGroup ||
        parentId == null || !parentId.startsWith('aw_v2_') ||
        generation is! int || generation <= 0 ||
        !task.taskId.startsWith('$parentId.part.') ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(claimId)) {
      throw StateError('Invalid native capacity reservation');
    }
    identity = Map<String,Object>.unmodifiable({
      'taskId': task.taskId,
      'parentTaskId': parentId,
      'attemptGeneration': generation,
      'claimId': claimId,
    });
    taggedTask = task.copyWith(metaData: jsonEncode({
      ...metadata, 'awCapacityClaimId': claimId,
    }));
  }

  static String newClaimId() {
    final random = Random.secure();
    return List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  static const _channel = MethodChannel(
    'com.animewitcher.app/download_continued_processing',
  );

  final DownloadTask task;
  final String claimId;
  late final Map<String, Object> identity;
  late final DownloadTask taggedTask;

  Future<NativeRangeCapacityDecision> claim({
    required int observedAtMillis,
    required Set<String> liveRangeTaskIds,
    required int parentCapacity,
    required int globalCapacity,
  }) async {
    final ownerAbsent = !liveRangeTaskIds.contains(task.taskId);
    final reply = await _channel.invokeMethod<String>(
      'claimRangeForDartCapacity', <String,Object>{
        ...identity,
        'nativeOwnerAbsent': ownerAbsent,
        'observedAtMillis': observedAtMillis,
        'liveRangeTaskIds': liveRangeTaskIds.toList(),
        'parentCapacity': parentCapacity,
        'globalCapacity': globalCapacity,
      },
    ).timeout(_nativeControlAckTimeoutV2);
    // An ID-only live observation permits a native exact-owner check, not
    // a new Dart writer, even if a malformed bridge reply says otherwise.
    if (!ownerAbsent && reply == 'granted') {
      throw StateError('Capacity cannot be granted while a range is observed');
    }
    return switch (reply) {
      'granted' => NativeRangeCapacityDecision.granted,
      'nativeOwned' => NativeRangeCapacityDecision.nativeOwned,
      'capacityDeferred' => NativeRangeCapacityDecision.capacityDeferred,
      'unavailable' => NativeRangeCapacityDecision.unavailable,
      _ => throw StateError('Native capacity reservation not acknowledged'),
    };
  }

  Future<bool> markSubmitted() async =>
      await _channel.invokeMethod<bool>('markDartRangeSubmitted', identity)
          .timeout(_nativeControlAckTimeoutV2) == true;

  Future<bool> release(NativeRangeCapacityRelease reason, {
    required int observedAtMillis,
  }) async => await _channel.invokeMethod<bool>(
    'releaseDartRangeCapacity', <String,Object>{
      ...identity, 'reason': reason.name, 'observedAtMillis': observedAtMillis,
      'nativeOwnerAbsent': true,
    },
  ).timeout(_nativeControlAckTimeoutV2) == true;

  static Future<Set<String>> reconcile({
    required int observedAtMillis,
    required Set<String> liveRangeTaskIds,
    required Set<String> protectedClaimIds,
    Set<String> settledClaimIds = const {},
  }) async {
    final reply = await _channel.invokeMethod<List<Object?>>(
      'reconcileDartRangeCapacity', <String,Object>{
        'observedAtMillis': observedAtMillis,
        'liveRangeTaskIds': liveRangeTaskIds.toList(),
        'protectedClaimIds': protectedClaimIds.toList(),
        'settledClaimIds': settledClaimIds.toList(),
      },
    ).timeout(_nativeControlAckTimeoutV2);
    if (reply == null || reply.any((id) => id is! String)) {
      throw StateError('Native capacity reconciliation not acknowledged');
    }
    return reply.cast<String>().toSet();
  }
}

// A package resume can return false even after dispatching and requesting
// cancellation. A replacement needs a distinct native reservation, not a
// second package command sharing the original concrete execution's token.
final class _NativeCapacityResumeRejected implements Exception {
  const _NativeCapacityResumeRejected();
}

final class _NativeRangeCapacityStart {
  _NativeRangeCapacityStart(this.lease);
  final NativeRangeCapacityLeaseV2 lease;
  DownloadTask? submittedTemplate;
  DownloadTask? submittedConcrete;
  bool dispatching = true;
  bool marked = false;
  bool invoked = false;
  bool possiblyOwned = false;
  bool startAcknowledged = false;
  bool terminalObserved = false;
}

Future<void> withdrawNativeRangeParentV2(
  String parentTaskId, {
  bool forceAvailableForTesting = false,
}) async {
  if (!forceAvailableForTesting && !Platform.isIOS) return;
  DownloadContinuedProcessingService.invalidateNativeQueueCheckpoint();
  try {
    final withdrawn =
        await const MethodChannel(
              'com.animewitcher.app/download_continued_processing',
            )
            .invokeMethod<bool>('withdrawRangeParent', {
              'parentTaskId': parentTaskId,
            })
            .timeout(_nativeControlAckTimeoutV2);
    if (withdrawn != true) {
      throw StateError('Native range withdrawal not acknowledged');
    }
  } on MissingPluginException {
    // A pre-refill binary cannot start an exported range autonomously.
  }
}

({DownloadLogicalId logicalId, int generation, int? pageIndex})?
_mangaParentIdentity(String taskId) {
  final parent = parseDownloadTaskIdentityV2(taskId);
  return parent != null &&
          parent.pageIndex == null &&
          parent.logicalId.value.startsWith('manga_')
      ? parent
      : null;
}

/// Exact generated Manga pages, including the older notification group.
List<String> mangaChildTaskIdsForParentV2(
  Iterable<TaskRecord> records,
  String parentTaskId,
) {
  final parent = _mangaParentIdentity(parentTaskId);
  if (parent == null) return [];
  final prefix = '${parentTaskId}_p';
  final ids = <String>[];
  for (final record in records) {
    final group = record.task.group;
    if (group != kDownloadV2SilentPackageGroup &&
        group != kDownloadV2PackageGroup) {
      continue;
    }
    final id = record.taskId;
    if (id.startsWith(prefix) &&
        _hasPositiveMangaPageSuffix(id, prefix.length)) {
      ids.add(id);
    }
  }
  return ids..sort();
}

// The complete logical ID and generation were verified in the parent and
// matched as an exact prefix. Only the decimal page token remains to check.
bool _hasPositiveMangaPageSuffix(String id, int start) {
  if (id.length - start < 4) return false;
  for (var index = start; index < id.length; index++) {
    final digit = id.codeUnitAt(index) - 0x30;
    if (digit < 0 || digit > 9) return false;
  }
  return (int.tryParse(id.substring(start)) ?? 0) > 0;
}

Future<void> configurePackageNotificationsV2(
  FileDownloader downloader,
  DownloadNotificationPrefs prefs, {
  bool english = false,
  bool? isIos,
}) async {
  if (prefs.noneEnabled) return;
  final ios = isIos ?? Platform.isIOS;
  const title = '{displayName}';
  final parked = english ? 'Download paused' : kDownloadParkedNotificationBody;
  downloader.configureNotificationForGroup(
    kDownloadV2PackageGroup,
    running: downloadNotificationIfEnabled(
      enabled: prefs.running,
      title: title,
      body: ios
          ? (english ? 'Downloading…' : kDownloadRunningNotificationBodyIos)
          : kDownloadRunningNotificationBodyAndroid,
    ),
    complete: downloadNotificationIfEnabled(
      enabled: prefs.complete,
      title: title,
      body: english ? 'Download complete' : kDownloadCompleteNotificationBody,
    ),
    error: downloadNotificationIfEnabled(
      enabled: prefs.error,
      title: title,
      body: parked,
    ),
    paused: downloadNotificationIfEnabled(
      enabled: prefs.paused,
      title: title,
      body: parked,
    ),
    canceled: downloadNotificationIfEnabled(
      enabled: prefs.canceled,
      title: title,
      body: english ? 'Download canceled' : kDownloadCanceledNotificationBody,
    ),
    progressBar: !ios && prefs.running,
  );
}

Set<String> activeDurablePartTaskIdsV2({
  required Iterable<Task> packageTasks,
  required Iterable<Task> pausedTasks,
}) => _durablePartInventory(
  packageTasks: packageTasks,
  pausedTasks: pausedTasks,
).activeIds;

({Set<String> activeIds, int pausedDurableCount}) _durablePartInventory({
  required Iterable<Task> packageTasks,
  required Iterable<Task> pausedTasks,
}) {
  final pausedOccurrences = <String, int>{};
  for (final task in pausedTasks) {
    pausedOccurrences.update(
      task.taskId,
      (count) => count + 1,
      ifAbsent: () => 1,
    );
  }
  final active = <String>{};
  var pausedDurableCount = 0;
  for (final task in packageTasks) {
    if (task.group != kPersistentDownloadChunkGroup) continue;
    final paused = pausedOccurrences[task.taskId];
    if (paused != null) {
      // The diagnostic count includes live duplicates of known paused IDs.
      pausedDurableCount++;
      if (paused > 0) {
        // allTasks concatenates stored paused rows and independently live native tasks.
        pausedOccurrences[task.taskId] = paused - 1;
        continue;
      }
    }
    active.add(task.taskId);
  }
  return (activeIds: active, pausedDurableCount: pausedDurableCount);
}

final class PackageBackgroundDownloaderGateway
    implements BackgroundDownloaderGateway, MangaChapterGatewayV2,
        SettledPackageCheckpointCleanupV2 {
  PackageBackgroundDownloaderGateway({
    FileDownloader? downloader,
    Future<NativeRangeCheckpointResumeResult> Function(DownloadTask, DownloadTask, String)?
        resumeNativeRangeCheckpoint,
    Future<void> Function(String taskId)? retireDurableResumeCheckpoint,
    Future<void> Function(String taskId)? discardDurableResumeCheckpoint,
    DownloadNotificationPrefs Function()? notificationPreferences,
    bool Function()? englishNotifications,
    Future<void> Function()? initializePackage,
    bool Function()? isIOS,
    bool forceNativeRangeCapacityForTesting = false,
    Future<DownloadRangeCapabilityV2> Function(DownloadTaskSpecV2 spec)?
    rangeCapabilityProbe,
    DownloadDiagnosticsV2? diagnostics,
  }) : _downloader = downloader ?? configuredFileDownloaderV2(),
       _resumeNativeRangeCheckpoint = resumeNativeRangeCheckpoint,
       _retireDurableResumeCheckpoint =
           retireDurableResumeCheckpoint ??
           (downloader == null ? retireConfiguredResumeCheckpointV2 : null),
       _discardDurableResumeCheckpoint =
           discardDurableResumeCheckpoint ??
           (downloader == null ? discardConfiguredResumeCheckpointV2 : null),
       _notificationPreferences =
           notificationPreferences ?? (() => const DownloadNotificationPrefs()),
       _englishNotifications = englishNotifications ?? (() => false),
       _initializePackage = initializePackage,
       _isIOS = isIOS ?? (() => Platform.isIOS),
       _nativeRangeCapacityEnabled = Platform.isIOS || forceNativeRangeCapacityForTesting,
       _rangeCapabilityProbe = rangeCapabilityProbe,
       _diagnostics = diagnostics ?? const NoopDownloadDiagnosticsV2();

  final FileDownloader _downloader;
  final Future<NativeRangeCheckpointResumeResult> Function(DownloadTask, DownloadTask, String)?
      _resumeNativeRangeCheckpoint;
  final Future<void> Function(String taskId)? _retireDurableResumeCheckpoint;
  final Future<void> Function(String taskId)? _discardDurableResumeCheckpoint;
  final _deletingDurableParents = <String>{};
  final DownloadNotificationPrefs Function() _notificationPreferences;
  final bool Function() _englishNotifications;
  final Future<void> Function()? _initializePackage;
  final bool Function() _isIOS;
  final bool _nativeRangeCapacityEnabled;
  final _capacityStarts = <String, _NativeRangeCapacityStart>{};
  // A rejected resume must not keep retrying the same native checkpoint
  // while its exact admission is being reconciled. Retain its stale-token
  // fence until the AW attempt changes or its parent settles, even after a
  // successful replacement. This is not a durable authority.
  final _capacityResumeRejectedAttempts =
      <String, ({int attemptGeneration, String claimId})>{};
  Future<void>? _capacityReconciliation;
  final Future<DownloadRangeCapabilityV2> Function(DownloadTaskSpecV2 spec)?
  _rangeCapabilityProbe;
  final DownloadDiagnosticsV2 _diagnostics;
  String? _lastOwnershipSignature;
  final Map<String, _PackageDownloadTransportHandle> _handles =
      <String, _PackageDownloadTransportHandle>{};
  final _pendingIOSStarts =
      <String, (DownloadTaskSpecV2, Future<DownloadTransportHandle>)>{};
  final Map<String, _DurableParallelDownloadTransportHandle> _durableHandles =
      <String, _DurableParallelDownloadTransportHandle>{};
  final _mangaHandles = <String, MangaChapterTransportHandleV2>{};
  PersistentParallelDownload? _durableParallel;
  final Map<String, Future<bool>> _pendingDurableStarts = {};
  final Map<String, Future<bool>> _pendingDurablePauses = {};
  final Map<String, DownloadTask> _pendingDurablePauseCheckpoints = {};
  final Map<String, DownloadTask> _rejectedDurablePauses = {};
  final Map<String, Completer<void>> _durableSourceVerifications = {};
  StreamSubscription<TaskUpdate>? _durableUpdatesSubscription;
  // Native callbacks can arrive during configure/start, before manifests have
  // registered their children. Keep their original HTTP and attempt evidence;
  // the package database stores neither response headers nor response status.
  final List<TaskStatusUpdate> _durableStartupStatuses = [];
  static const _maxDurableStartupStatuses = 4096;
  bool _bufferDurableStartupStatuses = false;
  bool _startupStatusOverflowReported = false;

  Future<void>? _initialization;

  @override
  Future<void> initialize() {
    final existing = _initialization;
    if (existing != null) return existing;

    final attempt = _initializePackage?.call() ?? _initializeOnce();
    _initialization = attempt;
    unawaited(
      attempt.catchError((Object _, StackTrace __) {
        if (identical(_initialization, attempt)) {
          _initialization = null;
        }
      }),
    );
    return attempt;
  }

  Future<void> _initializeOnce() async {
    _bufferDurableStartupStatuses = true;
    final coordinator = _ensureDurableParallelCoordinator();
    await _downloader.configure(
      globalConfig: const <(String, dynamic)>[(Config.holdingQueue, false)],
      iOSConfig: const <(String, dynamic)>[
        (Config.excludeFromCloudBackup, Config.always),
      ],
    );
    await configurePackageNotificationsV2(
      _downloader,
      _notificationPreferences(),
      english: _englishNotifications(),
    );
    // Subscribe before even configure(): live URLSession callbacks need not
    // wait for start(). A listener alone cannot consume them until restoration.
    await _downloader.start(autoCleanDatabase: false);
    if (_isIOS()) await _discoverDurableCheckpointRecordsV2();
    // A native storage upgrade may also have delivered its synthetic error to
    // an already rehydrated Transfer. Discard only that transient failed
    // projection when the exact, separately archived paused record survived.
    // Normal package lost-task recovery and real failure delivery are intact.
    // ignore: invalid_use_of_visible_for_testing_member
    final storage = _downloader.database.storage;
    final nativeStorage =
        storage is DownloadPersistentStorageV2 && storage.usesNativeCheckpoints
        ? storage
        : null;
    final archivedPaused = <String, TaskRecord>{};
    for (final record in await _downloader.database.allRecords()) {
      if (nativeStorage != null && record.status == TaskStatus.paused) {
        archivedPaused[record.taskId] = record;
        final transfer = _downloader.transfers.forId(record.taskId);
        if (transfer != null &&
            DownloadPersistentStorageV2.isNativeStorageUpgradeFailure(
              transfer.status,
              transfer.exception,
            ) &&
            await nativeStorage.isQuarantinedPausedRecord(
              record,
              transfer.task,
            ) &&
            identical(_downloader.transfers.forId(record.taskId), transfer) &&
            DownloadPersistentStorageV2.isNativeStorageUpgradeFailure(
              transfer.status,
              transfer.exception,
            )) {
          _downloader.transfers.remove(record.taskId);
        }
      }
      if (record.task is ParallelDownloadTask &&
          record.task.group == kDownloadV2DurableParallelGroup) {
        await coordinator.restore(record.task as ParallelDownloadTask);
      }
    }
    // Enqueue retained statuses in arrival order before enabling live delivery.
    // Unknown parents/old attempts still go through the coordinator's fences.
    // On an initialization failure the bounded buffer survives the retry.
    // Statuses may append while a legacy record is checked asynchronously.
    var startupIndex = 0;
    while (startupIndex < _durableStartupStatuses.length) {
      final update = _durableStartupStatuses[startupIndex++];
      final archived = archivedPaused[update.task.taskId];
      if (nativeStorage != null &&
          archived != null &&
          DownloadPersistentStorageV2.isNativeStorageUpgradeFailure(
            update.status,
            update.exception,
          ) &&
          await nativeStorage.isQuarantinedPausedRecord(
            archived,
            update.task,
          )) {
        continue;
      }
      coordinator.handleUpdate(update);
    }
    _durableStartupStatuses.clear();
    _bufferDurableStartupStatuses = false;
    // Inactive sessions do not start source probes or range assembly. Allow
    // normal local adoption to reach the initial snapshot, but a full-body
    // fallback/native settlement must not block access to local downloads.
    await coordinator.flushPendingUpdates().timeout(
      const Duration(milliseconds: 250),
      onTimeout: () {},
    );
    if (_diagnostics.isTransportRecordingEnabled) {
      await _recordStartupInventory();
    }
  }

  void _acceptDurableUpdate(TaskUpdate update) {
    if (update.task.group != kPersistentDownloadChunkGroup) return;
    if (_nativeRangeCapacityEnabled && update is TaskStatusUpdate &&
        (update.status == TaskStatus.complete || update.status == TaskStatus.failed ||
         update.status == TaskStatus.notFound || update.status == TaskStatus.canceled ||
         update.status == TaskStatus.paused)) {
      final start = _capacityStarts[update.task.taskId];
      if (start != null) {
        try {
          final metadata = jsonDecode(update.task.metaData);
          if (metadata is Map<String, dynamic> &&
              metadata['awCapacityClaimId'] == start.lease.claimId &&
              metadata['attemptGeneration'] == start.lease.identity['attemptGeneration']) {
            start.terminalObserved = true;
            // Native still requires its own exact concrete terminal/absence
            // proof. Batch housekeeping instead of a daemon query per range.
            _maybeCleanNativeCapacity();
          }
        } on FormatException {
          // Missing/malformed proof cannot retire a matching token.
        }
      }
    }
    if (!_bufferDurableStartupStatuses) {
      _durableParallel?.handleUpdate(update);
      return;
    }
    // Startup progress is transient; restore obtains current writer ownership.
    // Retain only ordered status evidence and bound it even if startup fails.
    if (update is! TaskStatusUpdate) return;
    if (_durableStartupStatuses.length < _maxDurableStartupStatuses) {
      _durableStartupStatuses.add(update);
    } else if (!_startupStatusOverflowReported) {
      _startupStatusOverflowReported = true;
      _diagnostics.recordTransport('startup.statusBufferFull', {
        'count': _maxDurableStartupStatuses,
      });
      // Overflow loses an optimization, never verification authority: orphaned
      // exact-size files continue through the existing source verifier.
    }
  }

  /// Generation-fenced zero-byte Range candidates that iOS may start on the
  /// package's already-running background URLSession after Flutter is suspended.
  ///
  /// Creating this checkpoint is not transport ownership. Callers must release
  /// the transient Dart-side offers after the native snapshot is acknowledged so
  /// the foreground scheduler can continue normally. Native promotion rechecks
  /// the real URLSession before creating a child and Dart adopts it only when its
  /// attemptGeneration still matches.
  List<Map<String, Object>> nativeBackgroundPlansV2() {
    if (!_isIOS()) return const <Map<String, Object>>[];
    final coordinator = _durableParallel;
    if (coordinator == null) return const <Map<String, Object>>[];

    return <Map<String, Object>>[
      for (final plan in coordinator.nativeBackgroundPlans())
        <String, Object>{
          'parentTaskId': plan.parentTaskId,
          'maxConcurrent': plan.maxConcurrent,
          'parentCapacity': plan.parentCapacity,
          'globalCapacity': plan.globalCapacity,
          'waiters': <Map<String, Object>>[
            for (final candidate in plan.candidates)
              _nativeBackgroundWaiterPayloadV2(candidate),
          ],
        },
    ];
  }

  /// Native plan export reserves candidates transiently so Dart cannot race the
  /// handoff while the MethodChannel snapshot is in flight. Once persistence is
  /// acknowledged (or fails), foreground Dart may schedule them again. The
  /// native queue independently filters children that already exist in URLSession.
  void releaseNativeBackgroundOffersV2() {
    _durableParallel?.releaseNativeBackgroundOffers();
  }

  bool _sawApplicationBackground = false;

  /// Called only by the iOS app's hidden/paused callback. An app-switcher
  /// peek (inactive) or a generic inventory read must not extend retry.
  void noteApplicationBackgroundV2() => _sawApplicationBackground = true;

  /// Resumes deferred foreground assembly and refreshes background-paused
  /// watchdogs when returning to the app. Does not clear
  /// [_sawApplicationBackground] so [reconcileNativeBackgroundTransfersV2]
  /// still observes the foreground transition.
  void resumeForegroundAssemblyV2() => _durableParallel?.resumeForegroundAssembly();

  Future<void> reconcileNativeBackgroundTransfersV2() async {
    final returningFromBackground = _sawApplicationBackground;
    _sawApplicationBackground = false;
    final coordinator = _durableParallel;
    if (coordinator == null) return;
    await coordinator.reconcile(
      _durablePartOwnershipIds,
      foregroundTransition: returningFromBackground,
    );
    if (returningFromBackground) coordinator.resumeForegroundAssembly();
    coordinator.releaseNativeBackgroundOffers();
  }

  /// Exact-generation observations may adopt a range started by native refill.
  /// Package/native callbacks still have to prove the final file on disk.
  void observeNativeChunkUpdateV2({
    required String parentTaskId,
    required String chunkTaskId,
    double? progress,
    int? statusOrdinal,
    int? writtenBytes,
    int? expectedBytes,
    int? attemptGeneration,
    double? speedBytesPerSecond,
    required bool completed,
  }) {
    final coordinator = _durableParallel;
    if (coordinator == null || attemptGeneration == null) return;
    unawaited(
      coordinator
          .handleNativeChunkUpdate(
            parentTaskId: parentTaskId,
            chunkTaskId: chunkTaskId,
            progress: progress,
            writtenBytes: writtenBytes,
            expectedBytes: expectedBytes,
            attemptGeneration: attemptGeneration,
            speedBytesPerSecond: speedBytesPerSecond,
            // The UI bridge uses `completed` for all inactive speed samples,
            // including failures and pauses. Only package success closes a range.
            completed: completed && statusOrdinal == TaskStatus.complete.index,
          )
          .catchError((Object error, StackTrace _) {
            _diagnostics.recordTransport('background.observationRejected', {
              'taskId': parentTaskId,
              'childTaskId': chunkTaskId,
              'attemptGeneration': attemptGeneration,
              'errorType': error.runtimeType.toString(),
            });
          }),
    );
  }

  @override
  Future<DownloadTransportHandle> startMangaChapter(
    MangaChapterTransportSpecV2 spec,
  ) async {
    await initialize();
    await configurePackageNotificationsV2(
      _downloader,
      _notificationPreferences(),
      english: _englishNotifications(),
    );
    final transport = MangaChapterTransportV2(
      startPage: _startMangaPageTaskV2,
      startAllPagesImmediately: _isIOS(),
    );
    final handle = await transport.start(spec);
    final previous = _mangaHandles[spec.taskId];
    _mangaHandles[spec.taskId] = handle;
    await previous?.dispose();
    return handle;
  }

  @override
  Future<MangaChapterTransportHandleV2?> attachMangaChapterOwnershipV2(
    String parentTaskId, {
    required int configuredConnections,
  }) async {
    await initialize();
    final cached = _mangaHandles[parentTaskId];
    if (cached != null) return cached;
    final records = await _mangaChildCandidates(parentTaskId);
    final children = <DownloadTransportHandle>[];
    for (final id in mangaChildTaskIdsForParentV2(records, parentTaskId)) {
      final handle = await attach(id);
      if (handle != null) children.add(handle);
    }
    if (children.isEmpty) return null;
    final handle = _RecoveredMangaChapterHandleV2(
      parentTaskId,
      children,
      configuredConnections,
    );
    _mangaHandles[parentTaskId] = handle;
    return handle;
  }

  Future<DownloadTransportHandle> _startMangaPageTaskV2(
    MangaChapterPageTaskV2 page,
  ) async {
    await initialize();

    // Preserve exact current children, including the legacy notification group.
    final existing = await attach(page.taskId);
    final reusable = await reusableMangaPageHandleV2(
      existing: existing,
      destinationPath: page.destinationPath,
      expectedDigest: page.expectedDigest,
      removeTracking: () => removeTracking(page.taskId),
    );
    if (reusable != null) return reusable;

    final prefs = _notificationPreferences();
    final task = await packageMangaPageTaskForV2(
      page,
      userInitiated: prefs.running,
      showRunningNotification: prefs.running,
    );
    final transfer = await _downloader.transfers.start(task);
    return _handleFor(transfer);
  }

  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async {
    if (!_isIOS()) return _startEpisode(spec);
    final pending = _pendingIOSStarts[spec.taskId];
    if (pending != null) {
      final old = pending.$1;
      if (old.url != spec.url || old.destinationPath != spec.destinationPath ||
          old.allowPause != spec.allowPause || old.retries != spec.retries ||
          old.parallelChunks != spec.parallelChunks || old.expectedBytes != spec.expectedBytes ||
          !mapEquals(old.headers, spec.headers)) {
        throw StateError('Another request already owns this task identity');
      }
      return pending.$2;
    }
    final attempt = _startEpisode(spec);
    _pendingIOSStarts[spec.taskId] = (spec, attempt);
    try {
      return await attempt;
    } finally {
      _pendingIOSStarts.remove(spec.taskId);
    }
  }

  Future<DownloadTransportHandle> _startEpisode(DownloadTaskSpecV2 spec) async {
    await initialize();
    final prefs = _notificationPreferences();
    await configurePackageNotificationsV2(
      _downloader,
      prefs,
      english: _englishNotifications(),
    );

    if (_isIOS()) {
      final parent = await packageTaskForV2(
        spec,
        userInitiated: prefs.running,
        group: kDownloadV2DurableParallelGroup,
        isIOS: true,
      );
      if (parent is ParallelDownloadTask) {
        final existing = _durableHandles[parent.taskId];
        if (existing != null) return existing;
        final coordinator = _ensureDurableParallelCoordinator();
        final retained = await coordinator.retainedTotalBeforeFreshProbe(parent);
        if (retained != null) {
          return _durableHandleFor(
            parent, retained, initialStatus: DownloadTransportStatus.queued,
            restoreOnly: false,
          );
        }
        // The immutable saved layout and live/paused package owners always
        // take precedence over current URL, settings and volume capability.
        await _requireUnownedFreshDestination(parent);
        String? freshValidator;
        final capability = await (_rangeCapabilityProbe?.call(spec) ??
            _probeRangeCapabilityV2(spec, verifyOneByte: true,
              onValidator: (value) => freshValidator = value));
        final expected = spec.expectedBytes;
        final mismatch = expected != null && expected > 0 &&
            capability.totalBytes != expected;
        try {
          return await _durableHandleFor(
            parent, capability.totalBytes, freshValidator: freshValidator,
            freshWholeFileReason: !capability.supportsRanges || capability.totalBytes <= 0
                ? 'noExactRangeProbe' : mismatch ? 'rangeSizeMismatch' : null,
            initialStatus: DownloadTransportStatus.queued, restoreOnly: false,
          );
        } on FreshWholeFileRequiredV2 catch (fallback) {
          // Ownership may have changed during the source/volume probe. Recheck
          // immediately before admission, never turn ambiguous resume into fresh.
          await _requireUnownedFreshDestination(parent);
          _diagnostics.recordTransport('range.wholeFileFallback', {
            'taskId': parent.taskId, 'reason': fallback.reason,
          });
        }
      }

      // A native whole-file request never splices unverified range bodies.
      spec = _copyPackageGeometryV2(spec, chunks: 1);
    } else if (spec.parallelChunks > 1) {
      spec = await prepareFreshPackageRangeSpecV2(spec);
    }

    final task = await packageTaskForV2(
      spec,
      userInitiated: prefs.running,
      group: prefs.noneEnabled
          ? kDownloadV2SilentPackageGroup
          : kDownloadV2PackageGroup,
    );
    if (Platform.isLinux && task is ParallelDownloadTask) {
      final identity = parseDownloadTaskIdentityV2(task.taskId);
      if (identity != null && identity.pageIndex == null) {
        try {
          await prepareLinuxPackageVideoParentDirectoryV2(
            destinationPath: spec.destinationPath,
            logicalId: identity.logicalId,
            packageFilePath: () => task.filePath(),
          );
        } on Exception {
          // Preparation is best-effort. Leave filesystem failure and retry
          // classification to the same package transfer as before.
        }
      }
    }
    final transfer = await _downloader.transfers.start(task);
    return _handleFor(transfer);
  }

  Future<void> _requireUnownedFreshDestination(DownloadTask parent) async {
    final id = parent.taskId;
    bool belongs(String key) => key == id || key.startsWith('$id.part.');
    // ignore: invalid_use_of_visible_for_testing_member
    final storage = _downloader.database.storage;
    final childRecord = storage is DownloadPersistentStorageV2
        ? await storage.hasDurableChildRecord(id)
        : (await _downloader.database.allRecords(group: kPersistentDownloadChunkGroup))
            .any((record) => belongs(record.taskId));
    if (childRecord || await _downloader.database.recordForId(id) != null ||
        _handles.containsKey(id) || _durableHandles.containsKey(id) ||
        _downloader.transfers.forId(id) != null ||
        _pendingDurableStarts.keys.any(belongs) ||
        _pendingDurablePauses.keys.any(belongs) ||
        _capacityStarts.keys.any(belongs) ||
        (await _downloader.allTasks(allGroups: true)
            .timeout(_nativeControlAckTimeoutV2)).any((task) => belongs(task.taskId)) ||
        await FileSystemEntity.type(await parent.filePath(), followLinks: false) !=
            FileSystemEntityType.notFound) {
      throw StateError('A previous transfer may still own this destination');
    }
  }

  @override
  Future<DownloadTransportHandle?> attach(String taskId) async {
    await initialize();

    final manga = _mangaHandles[taskId];
    if (manga != null) return manga;

    final durable = _durableHandles[taskId];
    if (durable != null) return durable;

    final tracked = _downloader.transfers.forId(taskId);
    if (tracked != null && !_isDurableInternalTask(tracked.task)) {
      final existing = _handles[taskId];
      if (existing != null && identical(existing.transfer, tracked)) {
        return existing;
      }
      // A tracked package Transfer can have been created from persistence
      // before this gateway attaches. Read the exact private row, not its
      // cached expected size alone, and avoid adopting a replaced handle.
      if (!_canReportColdPause(tracked)) return _handleFor(tracked);
      TaskRecord? reportedRecord;
      try {
        reportedRecord = await _downloader.database.recordForId(taskId);
      } catch (_) {
        // Optional presentation does not make attachment fail.
      }
      if (identical(_downloader.transfers.forId(taskId), tracked)) {
        return _handleFor(tracked, reportedRecord: reportedRecord);
      }
    }

    var record = await _downloader.database.recordForId(taskId);
    if (record == null &&
        _isIOS() &&
        !(parseDownloadTaskIdentityV2(taskId)?.logicalId.value
                .startsWith('manga_') ??
            false)) {
      await _discoverDurableCheckpointRecordsV2(exactTaskId: taskId);
      record = await _downloader.database.recordForId(taskId);
    }
    if (record != null &&
        record.task is ParallelDownloadTask &&
        record.task.group == kDownloadV2DurableParallelGroup) {
      final parent = record.task as ParallelDownloadTask;
      return _durableHandleFor(
        parent,
        record.expectedFileSize,
        initialStatus: _snapshotStatusFromRecord(record),
        restoreOnly: true,
      );
    }

    // Rehydrate package persistence first, then select only by the exact
    // current task ID. Never attach by URL/filename heuristics.
    final rehydrated = await _downloader.transfers.rehydrateFromDatabase();
    for (final transfer in rehydrated) {
      if (transfer.taskId == taskId && !_isDurableInternalTask(transfer.task)) {
        return _handleFor(transfer, reportedRecord: record);
      }
    }
    return null;
  }

  @override
  Future<List<DownloadTransportHandle>> rehydrate() async {
    await initialize();
    final result = <DownloadTransportHandle>[];
    for (final handle in _mangaHandles.values) {
      await handle.dispose();
    }
    _mangaHandles.clear();
    if (_isIOS()) await _discoverDurableCheckpointRecordsV2();

    final records = await _downloader.database.allRecords();
    final recordsById = {for (final record in records) record.taskId: record};
    for (final record in records) {
      if (record.task is ParallelDownloadTask &&
          record.task.group == kDownloadV2DurableParallelGroup) {
        result.add(
          await _durableHandleFor(
            record.task as ParallelDownloadTask,
            record.expectedFileSize,
            initialStatus: _snapshotStatusFromRecord(record),
            restoreOnly: true,
          ),
        );
      }
    }

    final transfers = await _downloader.transfers.rehydrateFromDatabase();
    for (final transfer in transfers) {
      if (_isDurableInternalTask(transfer.task)) continue;
      result.add(_handleFor(transfer, reportedRecord: recordsById[transfer.taskId]));
    }
    return List<DownloadTransportHandle>.unmodifiable(result);
  }

  Future<void> _discoverDurableCheckpointRecordsV2({
    String? exactTaskId,
  }) async {
    final roots = <Directory>[await _privateParallelCheckpointRootV2()];
    final documents = await getApplicationDocumentsDirectory();
    final legacyRoot = Directory(p.join(documents.path, 'Downloads'));
    final legacyType = await localPathType(legacyRoot.path);
    if (legacyType != FileSystemEntityType.notFound &&
        legacyType != FileSystemEntityType.directory) {
      throw FileSystemException(
        'Legacy checkpoint inventory root is not an owned directory',
        legacyRoot.path,
      );
    }
    roots.add(legacyRoot);
    await restoreMissingParallelManifestTaskRecords(
      roots,
      group: kDownloadV2DurableParallelGroup,
      recordForId: _downloader.database.recordForId,
      saveRecord: _downloader.database.updateRecord,
      manifestFileResolver: privateParallelManifestFileV2,
      exactParentTaskId: exactTaskId,
    );
  }

  Future<void> _recordStartupInventory() async {
    final records = await _downloader.database.allRecords();
    final packageTasks = await _downloader.allTasks(allGroups: true);
    // ignore: invalid_use_of_visible_for_testing_member
    final storage = _downloader.database.storage;
    // ignore: invalid_use_of_visible_for_testing_member
    final pausedTasks = await storage.retrieveAllPausedTasks();
    final int resumeDataCount;
    if (storage is DownloadPersistentStorageV2) {
      resumeDataCount = await storage.countResumeDataForTasks(
        pausedTasks.map((task) => task.taskId),
      );
    } else {
      var count = 0;
      for (final task in pausedTasks) {
        // ignore: invalid_use_of_visible_for_testing_member
        if (await storage.retrieveResumeData(task.taskId) != null) count++;
      }
      resumeDataCount = count;
    }
    final activeDurable = activeDurablePartTaskIdsV2(
      packageTasks: packageTasks,
      pausedTasks: pausedTasks,
    );
    _diagnostics.recordTransport('startup.inventory', <String, Object?>{
      'recordCount': records.length,
      'nativeTaskCount': activeDurable.length,
      'count': packageTasks.length,
      'pausedTaskCount': pausedTasks.length,
      'resumeDataCount': resumeDataCount,
      'manifestPartCount': records
          .where((record) => record.task.group == kPersistentDownloadChunkGroup)
          .length,
      'activeConnections': activeDurable.length,
    });
  }

  @override
  Future<bool> deleteSettledPackageCheckpoint(
    String taskId, {
    bool retained = false,
  }) async {
    final desktop = {
      TargetPlatform.linux,
      TargetPlatform.macOS,
      TargetPlatform.windows,
    }.contains(defaultTargetPlatform);
    final android = defaultTargetPlatform == TargetPlatform.android && retained;
    if ((!desktop && !android) ||
        _isIOS() ||
        _downloader.runtimeType != FileDownloader)
      return false;
    final identity = parseDownloadTaskIdentityV2(taskId);
    if (identity == null || identity.pageIndex != null) return false;
    final record = await _downloader.database.recordForId(taskId);
    // ignore: invalid_use_of_visible_for_testing_member
    final storage = _downloader.database.storage;
    final checkpoint = await storage.retrieveResumeData(taskId);
    final owner = record?.task ?? checkpoint?.task;
    if (owner != null &&
        (owner is! DownloadTask ||
            owner.taskId != taskId ||
            _isDurableInternalTask(owner)))
      return false;

    if (android) {
      // Android TaskStore is the only authority that can cancel a failed
      // resumable owner and retire its authenticated child/temp paths.
      // Do not remove an opaque native resume token directly.
      if (storage is! DownloadPersistentStorageV2 ||
          !storage.usesNativeCheckpoints)
        return false;
      final knownIds = owner is ParallelDownloadTask && checkpoint != null
          ? _parallelChildTaskIds(checkpoint.data, nativeCheckpoints: false) ??
                <String>[]
          : <String>[];
      if (!await _downloader.cancelTaskWithId(taskId)) {
        throw StateError('Native checkpoint cleanup was refused');
      }
      if (await storage.retrieveResumeData(taskId) != null ||
          await storage.retrievePausedTask(taskId) != null ||
          (await _downloader.allTasks(allGroups: true))
              .any((t) => t.taskId == taskId)) {
        throw StateError('Native checkpoint cleanup did not settle');
      }
      for (final childId in knownIds) {
        if (await storage.retrieveResumeData(childId) != null) {
          throw StateError('Native child checkpoint was not retired');
        }
      }
      return true;
    }

    if (owner is! DownloadTask) {
      // A missing aggregate ResumeData is recoverable with an exact parent
      // task record. If both parent authorities vanished, never guess paths.
      final orphan = (await storage.retrieveAllResumeData()).any((receipt) {
        if (receipt.task.group != FileDownloader.chunkGroup) return false;
        try {
          return (jsonDecode(receipt.task.metaData) as Map)['parentTaskId'] ==
              taskId;
        } catch (_) {
          return false;
        }
      });
      if (orphan) throw StateError('Retained parent ownership is unavailable');
      return false;
    }
    await DesktopDownloader().deleteSettledDownloadCheckpoints(owner);
    return true;
  }

  @override
  Future<void> removeTracking(String taskId) async {
    await initialize();
    await _ensureDurableTrackingSettled(taskId);
    await _cleanupMangaChildTracking(taskId);
    await _mangaHandles.remove(taskId)?.dispose();
    final durable = _durableHandles.remove(taskId);
    if (durable != null) {
      durable.dispose();
    }
    await _cleanupDurableChildTracking(taskId);
    _downloader.transfers.remove(taskId);
    _handles.remove(taskId)?.dispose();
    await _downloader.database.deleteRecordWithId(taskId);
  }

  Future<void> _ensureDurableTrackingSettled(String parentTaskId) async {
    final parent = await _downloader.database.recordForId(parentTaskId);
    var durable =
        _durableHandles.containsKey(parentTaskId) ||
        parent?.task.group == kDownloadV2DurableParallelGroup ||
        _pendingDurableStarts.keys.any(
          (id) => id.startsWith('$parentTaskId.part.'),
        );
    if (!durable) {
      // Only ownership presence matters here. Cleanup still reads a fresh
      // full list after the native writer fence has been established.
      // ignore: invalid_use_of_visible_for_testing_member
      final storage = _downloader.database.storage;
      durable = storage is DownloadPersistentStorageV2
          ? await storage.hasDurableChildRecord(parentTaskId)
          : (await _downloader.database.allRecords(
              group: kPersistentDownloadChunkGroup,
            )).any(
              (record) => isDurableChildRecordForParentV2(record, parentTaskId),
            );
    }
    // Already-cleaned ordinary tracking must stay locally idempotent; its
    // logical completed artifact remains independently verified by the manager.
    if (!durable) return;
    final owners = await _durablePartOwnershipIds();
    if ((_durableParallel?.isActive(parentTaskId) ?? false) ||
        owners.any((id) => id.startsWith('$parentTaskId.part.'))) {
      throw StateError('Native range ownership has not settled: $parentTaskId');
    }
  }

  Future<List<TaskRecord>> _mangaChildCandidates(String parentTaskId) {
    // ignore: invalid_use_of_visible_for_testing_member
    final storage = _downloader.database.storage;
    return storage is DownloadPersistentStorageV2
        ? storage.retrieveMangaChildCandidates(parentTaskId)
        : _downloader.database.allRecords();
  }

  Future<void> _cleanupMangaChildTracking(String parentTaskId) async {
    // The selector accepts only exact generated Manga parents, never video
    // parents or page task IDs; there cannot be work for any other identity.
    if (_mangaParentIdentity(parentTaskId) == null) return;
    final records = await _mangaChildCandidates(parentTaskId);
    final ids = mangaChildTaskIdsForParentV2(records, parentTaskId);
    if (ids.isEmpty) return;
    // Inspect every selected record, including legacy duplicate rows, but
    // track liveness only for this chapter's IDs in the transient sets.
    final childIds = ids.toSet();
    // ignore: invalid_use_of_visible_for_testing_member
    final pausedTasks = await _downloader.database.storage
        .retrieveAllPausedTasks();
    final pausedIds = {
      for (final task in pausedTasks)
        if (childIds.contains(task.taskId)) task.taskId,
    };
    final nativeTasks = await _downloader.allTasks(allGroups: true);
    final nativeIds = {
      for (final task in nativeTasks)
        if (childIds.contains(task.taskId) && !pausedIds.contains(task.taskId))
          task.taskId,
    };
    for (final record in records.where((r) => childIds.contains(r.taskId))) {
      final transfer = _downloader.transfers.forId(record.taskId);
      final status = transfer?.status ?? record.status;
      if (nativeIds.contains(record.taskId) || status.isNotFinalState) {
        throw StateError(
          'Manga page ownership has not settled: ${record.taskId}',
        );
      }
    }
    for (final id in ids) {
      _handles.remove(id)?.dispose();
      _downloader.transfers.remove(id);
    }
    await _deleteChildTrackingRecords(ids);
  }

  Future<void> _cleanupDurableChildTracking(String parentTaskId) async {
    await _waitForDurablePauseCheckpoints(
      _durablePauseIdsForParent(parentTaskId),
    );
    _rejectedDurablePauses.removeWhere(
      (id, _) => id.startsWith('$parentTaskId.part.'),
    );
    _capacityResumeRejectedAttempts.removeWhere(
      (id, _) => id.startsWith('$parentTaskId.part.'),
    );
    if (_isIOS()) {
      try {
        await const MethodChannel(
              'com.animewitcher.app/download_continued_processing',
            )
            .invokeMethod<void>('forgetRangeRetryMetadata', {
              'parentTaskId': parentTaskId,
            })
            .timeout(_nativeControlAckTimeoutV2);
      } catch (_) {
        // Exact generation fences make retained metadata harmless.
      }
    }
    // Fetch fresh IDs only after the native writer and pause-checkpoint
    // fences. The worker validates the same records without transferring
    // their headers, URLs, and other fields to the coordinator.
    // ignore: invalid_use_of_visible_for_testing_member
    final storage = _downloader.database.storage;
    final childIds = storage is DownloadPersistentStorageV2
        ? await storage.retrieveDurableChildTaskIds(parentTaskId)
        : durableChildTaskIdsForParentV2(
            await _downloader.database.allRecords(
              group: kPersistentDownloadChunkGroup,
            ),
            parentTaskId,
          );
    if (childIds.isEmpty) return;

    for (final taskId in childIds) {
      _downloader.transfers.remove(taskId);
    }
    await _deleteChildTrackingRecords(childIds);
  }

  Future<void> _deleteChildTrackingRecords(List<String> childIds) async {
    for (final id in childIds) {
      _capacityResumeRejectedAttempts.remove(id);
    }
    // FileDownloader exposes task record removal but not resume/paused cleanup.
    // ignore: invalid_use_of_visible_for_testing_member
    final storage = _downloader.database.storage;
    await Future.wait<void>([
      _downloader.database.deleteRecordsWithIds(childIds),
      if (storage is DownloadPersistentStorageV2)
        storage.removeSettledChildCheckpoints(childIds)
      else ...[
        ...childIds.map(storage.removeResumeData),
        ...childIds.map(storage.removePausedTask),
      ],
    ]);
  }

  Future<Set<String>> _activeDurablePartTaskIds() async {
    final packageTasks = await _downloader
        .allTasks(allGroups: true)
        .timeout(_nativeControlAckTimeoutV2);
    // background_downloader includes stored paused tasks in allTasks().
    // Keep that package detail inside this adapter: paused children must not
    // reserve a native-writer slot after an app relaunch.
    // ignore: invalid_use_of_visible_for_testing_member
    final pausedTasks = await _downloader.database.storage
        .retrieveAllPausedTasks()
        .timeout(_nativeControlAckTimeoutV2);
    final (activeIds: active, :pausedDurableCount) = _durablePartInventory(
      packageTasks: packageTasks,
      pausedTasks: pausedTasks,
    );
    final signature =
        '${packageTasks.length}:${pausedTasks.length}:${active.length}:$pausedDurableCount';
    if (_lastOwnershipSignature != signature) {
      _lastOwnershipSignature = signature;
      _diagnostics.recordTransport('ownership.snapshot', <String, Object?>{
        'nativeTaskCount': active.length,
        'pausedTaskCount': pausedTasks.length,
        'activeConnections': active.length,
        'packageTaskCount': packageTasks.length,
        'count': pausedDurableCount,
        'reason': pausedDurableCount > 0 ? 'pausedExcluded' : 'nativeOwners',
      });
    }
    return active;
  }

  Future<Set<String>> _durablePartOwnershipIds() async {
    // The inventory is freshly allocated for this call. Preserve insertion
    // order while filling its reservations with the latest acknowledgement state.
    final owners = await _activeDurablePartTaskIds();
    return owners
      ..addAll(_pendingDurableStarts.keys)
      ..addAll(_pendingDurablePauses.keys)
      ..addAll(_capacityStarts.entries.where((entry) =>
          _capacityCommandPending(entry.value)).map((entry) => entry.key));
  }

  Future<bool> _awaitDurableStart(
    DownloadTask task,
    Future<bool> acknowledgement, {
    void Function(bool)? onAcknowledged,
  }) async {
    _pendingDurableStarts[task.taskId] = acknowledgement;
    void release() {
      if (identical(_pendingDurableStarts[task.taskId], acknowledgement)) {
        unawaited(_pendingDurableStarts.remove(task.taskId));
        final start = _capacityStarts[task.taskId];
        if (start != null && start.terminalObserved) _maybeCleanNativeCapacity();
      }
    }

    unawaited(
      acknowledgement.then<void>(
        (_) => release(),
        onError: (Object _, StackTrace _) => release(),
      ),
    );
    try {
      final accepted = await acknowledgement.timeout(_nativeControlAckTimeoutV2);
      onAcknowledged?.call(accepted);
      return accepted;
    } on TimeoutException {
      // Native may commit after a lost ACK. Retain the writer reservation;
      // neither retry nor delete may treat this attempt as an absent worker.
      _diagnostics.recordTransport('recovery.anomaly', {
        'taskId': downloadInternalParentTaskId(task),
        'childTaskId': task.taskId,
        'anomaly': 'nativeStartAckUnknown',
      });
      return true;
    }
  }

  Future<void> _settlePendingDurableStarts(List<String> ids) async {
    final pending = {for (final id in ids) id: ?_pendingDurableStarts[id]};
    if (pending.isEmpty) return;
    final live = await _activeDurablePartTaskIds();
    final uncommitted = <Future<bool>>[];
    for (final entry in pending.entries) {
      // Every tracked start began after a raw absence check and native claim.
      // A running occurrence, unlike a persisted paused row, proves commit.
      if (live.contains(entry.key)) {
        if (identical(_pendingDurableStarts[entry.key], entry.value)) {
          unawaited(_pendingDurableStarts.remove(entry.key));
        }
        continue;
      }
      // A completed failed call has no pending commit; cancellation below
      // still settles any existing worker. Wait all ACKs in one time budget.
      uncommitted.add(entry.value.catchError((Object _) => false));
    }
    await Future.wait(uncommitted).timeout(_nativeControlAckTimeoutV2);
  }

  bool _isDurableInternalTask(Task task) =>
      task.group == kDownloadV2DurableParallelGroup ||
      task.group == kPersistentDownloadChunkGroup;

  DownloadTransportStatus _snapshotStatusFromRecord(TaskRecord record) {
    final status = transportStatusFromPackage(
      record.status,
      TransferHoldReason.none,
    );
    return status == DownloadTransportStatus.missing
        ? DownloadTransportStatus.paused
        : status;
  }

  Future<void> _waitForDurablePauseCheckpoints(Set<String> ids) async {
    // Each fresh native start checks only its own child. Don't traverse
    // unrelated owners, and keep the original ordered scan for parent waits.
    final onlyId = ids.length == 1 ? ids.single : null;
    if (onlyId != null &&
        !_pendingDurablePauses.containsKey(onlyId) &&
        !_pendingDurablePauseCheckpoints.containsKey(onlyId)) {
      return;
    }
    final deadline = DateTime.now().add(_nativeControlAckTimeoutV2);
    while (true) {
      final acknowledgements = onlyId == null
          ? _pendingDurablePauses.entries
                .where((entry) => ids.contains(entry.key))
                .map((entry) => entry.value)
                .toList()
          : [
              if (_pendingDurablePauses[onlyId] case final acknowledgement?)
                acknowledgement,
            ];
      final pending = onlyId == null
          ? _pendingDurablePauseCheckpoints.entries
                .where((entry) => ids.contains(entry.key))
                .toList(growable: false)
          : [
              if (_pendingDurablePauseCheckpoints[onlyId] case final task?)
                MapEntry(onlyId, task),
            ];
      if (pending.isEmpty && acknowledgements.isEmpty) return;
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw TimeoutException(
          'Native range resume checkpoint is still being saved',
        );
      }
      if (acknowledgements.isNotEmpty) {
        await Future.wait(acknowledgements).timeout(remaining);
        continue;
      }
      // ignore: invalid_use_of_visible_for_testing_member
      final storage = _downloader.database.storage;
      await Future.wait(
        pending.map((entry) async {
          final task = entry.value;
          final matching = storage is DownloadPersistentStorageV2
              ? await storage.matchesNativePauseCheckpoint(
                  entry.key,
                  task.metaData,
                  expectedTask: task,
                )
              : await _matchesNativePauseCheckpoint(
                  storage,
                  entry.key,
                  task.metaData,
                );
          if (matching &&
              identical(_pendingDurablePauseCheckpoints[entry.key], task)) {
            _pendingDurablePauseCheckpoints.remove(entry.key);
            _rejectedDurablePauses.remove(entry.key);
          }
        }),
      ).timeout(remaining);
      final stillPending = onlyId == null
          ? _pendingDurablePauseCheckpoints.keys.any(ids.contains)
          : _pendingDurablePauseCheckpoints.containsKey(onlyId);
      if (!stillPending) return;
      if (!DateTime.now().isBefore(deadline)) {
        throw TimeoutException(
          'Native range resume checkpoint is still being saved',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  /// Package pause is ID-based, but the paused row identifies the concrete
  /// request sent to the daemon, not an untagged task from the manifest.
  Future<DownloadTask> _concreteDurablePauseTask(DownloadTask expected) async {
    if (!_nativeRangeCapacityEnabled) return expected;
    final known = _capacityStarts[expected.taskId];
    if (known != null && known.invoked) {
      final expectedDigest = DownloadPersistentStorageV2.pauseRequestDigest(expected);
      if (DownloadPersistentStorageV2.pauseRequestDigest(known.submittedTemplate ?? known.lease.task) ==
              expectedDigest ||
          DownloadPersistentStorageV2.pauseRequestDigest(known.lease.task) == expectedDigest) {
        return known.submittedConcrete ?? known.lease.taggedTask;
      }
      throw StateError('Native pause does not identify the current writer');
    }
    // After relaunch the in-memory claim is gone. Require exactly one
    // package request with the same request, destination, and generation.
    final owners = (await _downloader.allTasks(allGroups: true)
        .timeout(_nativeControlAckTimeoutV2))
        .where((t) => t.taskId == expected.taskId).toList(growable: false);
    if (owners.length != 1 || owners.single is! DownloadTask) {
      throw StateError('Native pause owner is ambiguous');
    }
    final owner = owners.single as DownloadTask;
    final identity = DownloadPersistentStorageV2.pauseRequestDigest(expected);
    if (DownloadPersistentStorageV2.pauseRequestDigest(owner) == identity) return owner;
    final ownerMeta = jsonDecode(owner.metaData);
    final expectedMeta = jsonDecode(expected.metaData);
    if (ownerMeta is! Map<String, dynamic> || expectedMeta is! Map<String, dynamic>) {
      throw StateError('Invalid native range pause metadata');
    }
    final tag = ownerMeta.remove('awCapacityClaimId');
    if ((tag != null && (tag is! String || !RegExp(r'^[a-f0-9]{32}$').hasMatch(tag))) ||
        !mapEquals(ownerMeta, expectedMeta) ||
        DownloadPersistentStorageV2.pauseRequestDigest(owner.copyWith(metaData: expected.metaData)) != identity) {
      throw StateError('Native pause request does not match the persisted range');
    }
    return owner;
  }

  Future<bool> _matchesNativePauseCheckpoint(
    PersistentStorage storage,
    String taskId,
    String metadata,
  ) async {
    final resumeData = await storage.retrieveResumeData(taskId);
    final paused = await storage.retrievePausedTask(taskId);
    return resumeData?.task.taskId == taskId &&
        paused?.taskId == taskId &&
        resumeData?.task.metaData == metadata &&
        paused?.metaData == metadata;
  }

  Set<String> _durablePauseIdsForParent(String parentTaskId) {
    final prefix = '$parentTaskId.part.';
    return {
      for (final id in _pendingDurablePauses.keys)
        if (id.startsWith(prefix)) id,
      for (final id in _pendingDurablePauseCheckpoints.keys)
        if (id.startsWith(prefix)) id,
    };
  }

  Future<void> _afterDurablePause(String parentTaskId) async {
    await _waitForDurablePauseCheckpoints(
      _durablePauseIdsForParent(parentTaskId),
    );
    if (_rejectedDurablePauses.isEmpty) return;
    final parentPrefix = '$parentTaskId.part.';
    final rejected = [
      for (final entry in _rejectedDurablePauses.entries)
        if (entry.key.startsWith(parentPrefix)) entry,
    ];
    if (rejected.isEmpty) return;
    // iOS cancelByProducingResumeData may stop the writer but return no blob.
    // That is a recoverable pause, not a failed user command. Never infer this
    // from the negative ACK alone: require fresh, successful native inventory.
    final live = await _durablePartOwnershipIds();
    if (live.any((id) => id.startsWith(parentPrefix))) {
      throw StateError('Native range writer has not stopped');
    }
    final durableBytes = <String, int>{};
    for (final entry in rejected) {
      final bounds = _diagnosticRangeBoundsV2(entry.value);
      if (bounds == null) throw StateError('Missing stopped range bounds');
      final file = await findPartialDownloadFile(
        destinationPath: await entry.value.filePath(),
      );
      var bytes = 0;
      if (file != null) {
        if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file) {
          throw FileSystemException(
            'Unsafe stopped range checkpoint',
            file.path,
          );
        }
        bytes = await file.length();
        if (bytes < 0 || bytes > bounds.$2 - bounds.$1 + 1) {
          throw FileSystemException('Invalid stopped range length', file.path);
        }
      }
      durableBytes[entry.key] = bytes;
    }
    await _ensureDurableParallelCoordinator().reconcileStoppedPartProgress(
      parentTaskId,
      durableBytes,
    );
    for (final entry in rejected) {
      if (identical(_rejectedDurablePauses[entry.key], entry.value)) {
        _rejectedDurablePauses.remove(entry.key);
      }
      _diagnostics.recordTransport('recovery.decision', {
        'taskId': parentTaskId,
        'childTaskId': entry.key,
        'reason': 'pausedWithoutNativeCheckpoint',
        'durableBytes': durableBytes[entry.key],
        'result': true,
      });
    }
  }

  Future<({bool matches, String? validator})> _verifyDurableBytes(
    DownloadTask task, File file, int bytes, int size, {void Function(String)? capture}
  ) async {
    final cancellation = Completer<void>();
    _durableSourceVerifications[task.taskId] = cancellation;
    try {
      return await verifySavedRangeSourceV2(task, file, bytes, size,
          cancelled: cancellation.future, onVerifiedRemoteDigest: capture);
    } finally {
      if (identical(_durableSourceVerifications[task.taskId], cancellation)) {
        _durableSourceVerifications.remove(task.taskId);
      }
    }
  }

  PersistentParallelDownload _ensureDurableParallelCoordinator() {
    final existing = _durableParallel;
    if (existing != null) return existing;

    final coordinator = PersistentParallelDownload(
      freshRangeLayout: _isIOS()
          ? DownloadFreshRangeLayout.connectionWidthWithinIOSProof
          : DownloadFreshRangeLayout.connectionWidth,
      // Only a real background transition may extend the ownership retry.
      // Foreground conflicts, ordinary negative replies and ENOSPC still park.
      nativeAssemblyBackgrounded: _isIOS() ? () => switch (SchedulerBinding.instance.lifecycleState) {
        AppLifecycleState.hidden || AppLifecycleState.paused => true,
        _ => false,
      } : null,
      progressiveSettledRangeAssembly: _isIOS(),
      reclaimSettledRangeFiles: _isIOS(),
      // Dart owns assembly for all new iOS downloads (foreground and active
      // background). Keep commit/seal/claim/retire wired only so pre-upgrade
      // manifests with an existing nativeAssemblyId can finish safely.
      beginIncrementalNativeAssembly: null,
      beginLargeRangeSnapshotAssembly: null,
      commitNativeAssemblyRange: _isIOS() ? _commitNativeAssemblyRange : null,
      sealIncrementalNativeAssembly: _isIOS() ? _sealIncrementalNativeAssembly : null,
      beginNativeAssembly: null,
      claimNativeAssembly: _isIOS() ? _claimNativeAssembly : null,
      retireNativeAssembly: _isIOS() ? _retireNativeAssembly : null,
      startPart: _startDurablePart,
      acceptNativeTaskUpdate: _nativeRangeCapacityEnabled
          ? _acceptNativeCapacityCallback
          : null,
      pausePart: (task) async {
        var acknowledgement = _pendingDurablePauses[task.taskId];
        if (acknowledgement == null) {
          if (!_pendingDurableStarts.containsKey(task.taskId) &&
              !(await _activeDurablePartTaskIds()).contains(task.taskId)) {
            return;
          }
          _rejectedDurablePauses.remove(task.taskId);
          final concrete = await _concreteDurablePauseTask(task);
          final pause = _downloader.pause(concrete);
          acknowledgement = pause;
          _pendingDurablePauses[task.taskId] = pause;
          // Keep the original ACK live after timeout: it can still stop its
          // native writer and deliver a checkpoint after the caller returns.
          unawaited(
            pause.then<void>(
              (accepted) {
                if (!identical(_pendingDurablePauses[task.taskId], pause))
                  return;
                if (accepted) {
                  _pendingDurablePauseCheckpoints[task.taskId] = concrete;
                  _durableParallel?.rememberNativePauseRequest(
                    task, DownloadPersistentStorageV2.pauseRequestDigest(concrete),
                  );
                } else {
                  _rejectedDurablePauses[task.taskId] = task;
                }
                _pendingDurablePauses.remove(task.taskId);
              },
              onError: (Object _, StackTrace _) {
                if (!identical(_pendingDurablePauses[task.taskId], pause))
                  return;
                _rejectedDurablePauses[task.taskId] = task;
                _pendingDurablePauses.remove(task.taskId);
              },
            ),
          );
        }
        if (!await acknowledgement.timeout(_nativeControlAckTimeoutV2)) {
          throw StateError(
            'Native range did not preserve its resume checkpoint',
          );
        }
      },
      cancelParts: (ids) async {
        final deleting =
            ids.isNotEmpty &&
            ids.every(
              (id) => _deletingDurableParents.any(
                (parent) => id.startsWith('$parent.part.'),
              ),
            );
        final discard = deleting ? _discardDurableResumeCheckpoint : null;
        if (discard == null) {
          await _waitForDurablePauseCheckpoints(ids.toSet());
        } else {
          // A final delete needs stopped writers, not a resumable checkpoint.
          // Still await pause ACKs: a late pause must not race cancellation.
          await Future.wait([
            for (final id in ids)
              if (_pendingDurablePauses[id] != null) _pendingDurablePauses[id]!,
          ]).timeout(_nativeControlAckTimeoutV2);
        }
        await _settlePendingDurableStarts(ids);
        if (!await _downloader
            .cancelTasksWithIds(ids)
            .timeout(_nativeControlAckTimeoutV2)) {
          throw StateError('Native ranges rejected cancellation');
        }
        final deadline = DateTime.now().add(const Duration(seconds: 10));
        while (true) {
          final remaining = deadline.difference(DateTime.now());
          if (remaining <= Duration.zero) {
            throw TimeoutException(
              'Native ranges did not settle after cancellation',
            );
          }
          Set<String> live;
          try {
            live = await _activeDurablePartTaskIds().timeout(remaining);
          } catch (_) {
            throw TimeoutException(
              'Native range ownership could not be established',
            );
          }
          if (!live.any(ids.contains)) {
            if (_nativeRangeCapacityEnabled) {
              // Native still proves exact settled reservations independently;
              // don't delay a confirmed cancel or deletion on an ACK.
              unawaited(_reconcileNativeCapacity().catchError((Object _) {}));
            }
            if (discard != null) {
              for (final id in ids) {
                await discard(id);
                _pendingDurablePauseCheckpoints.remove(id);
                _rejectedDurablePauses.remove(id);
                _capacityResumeRejectedAttempts.remove(id);
              }
            }
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      },
      saveRecord: _saveDurableRecord,
      recordForId: _downloader.database.recordForId,
      failureMetadataResolver: _isIOS()
          ? (update) => resolveNativeRangeFailureV2(
              update,
              forceAvailableForTesting: true,
            )
          : null,
      livePartIds: _durablePartOwnershipIds,
      availableStorageBytes: availableDownloadStorageBytesV2,
      verifyPartSource: (task, file, bytes, size) =>
          _verifyDurableBytes(task, file, bytes, size),
      verifyPartSourceDigest: (task, file, bytes, size, capture) =>
          _verifyDurableBytes(task, file, bytes, size, capture: capture),
      cancelPartSourceVerification: (taskId) {
        final cancellation = _durableSourceVerifications.remove(taskId);
        if (cancellation != null && !cancellation.isCompleted) {
          cancellation.complete();
        }
      },
      manifestFileResolver: privateParallelManifestFileV2,
      promoteFile: promoteCompletedDownloadFileV2,
      onUpdate: (update) {
        _durableHandles[update.task.taskId]?.accept(update);
        if (update is TaskStatusUpdate &&
            update.status == TaskStatus.complete) {
          unawaited(
            _cleanupDurableChildTracking(update.task.taskId)
                .catchError((Object _, StackTrace __) {}),
          );
        }
      },
      onPartProgress: (_, _, _) {},
      onSourceRefreshNeeded: (parentTaskId) {
        _durableHandles[parentTaskId]?.sourceExpired();
      },
      diagnosticEvent: _diagnostics.recordTransport,
      shouldRecordChildDiagnostics: () =>
          _diagnostics.isTransportRecordingEnabled,
    );
    _durableParallel = coordinator;
    _durableUpdatesSubscription ??= _downloader.updates.listen(
      _acceptDurableUpdate,
    );
    return coordinator;
  }

  static const _assemblyChannel = MethodChannel(
    'com.animewitcher.app/download_continued_processing',
  );

  static Future<bool> _beginLargeRangeSnapshotAssembly(Map<String, Object> request) async {
    try {
      final reply = await _assemblyChannel.invokeMethod<Object?>(
        'beginLargeRangeSnapshotAssemblyV1', request,
      ).timeout(_nativeControlAckTimeoutV2);
      if (reply == null || reply == false) return false;
      if (reply is Map && reply['id'] == request['id'] &&
          reply['largeRangeSnapshotsVersion'] is int &&
          reply['largeRangeSnapshotsVersion'] == 1 && reply['ready'] == true) {
        return true;
      }
    } on MissingPluginException {
      return false;
    } on Exception {
      // Ambiguous enrollment, including ACK loss. Never tag a child for this
      // ID; retire this exact potential enrollment after its queued request.
    }
    unawaited(_retireNativeAssembly({...request, 'discardUnadoptedClaim': true})
        .catchError((Object _) {}));
    throw StateError('Unknown large snapshot enrollment');
  }

  static Future<bool> _beginIncrementalNativeAssembly(Map<String, Object> request) =>
      _beginAssembly('beginIncrementalNativeAssembly', request);

  static Future<bool> _beginNativeAssembly(Map<String, Object> request) =>
      _beginAssembly('beginNativeAssembly', request);

  static Future<bool> _beginAssembly(String method, Map<String, Object> request) async {
    try {
      return await _assemblyChannel
              .invokeMethod<bool>(method, request)
              .timeout(_nativeControlAckTimeoutV2) ==
          true;
    } on TimeoutException {
      // The begin may have landed. No child is tagged unless we saw its ACK;
      // retire the same unique native recipient after that queued request.
      unawaited(
        _retireNativeAssembly({...request, 'discardUnadoptedClaim': true})
            .catchError((Object _) {}),
      );
      return false;
    }
  }

  static Future<String?> _commitNativeAssemblyRange(Map<String, Object> request) async {
    final range = request['range'];
    final historicalOnly = range is Map && range['requireCommittedReceipt'] == true;
    final snapshotOnly = range is Map && range['requireSnapshotReceipt'] == true;
    final attestWide = range is Map && range['attestWideTransportReceipt'] == true;
    if ((historicalOnly && snapshotOnly) ||
        (attestWide && !snapshotOnly)) throw const NativeAssemblyRangeConflict();
    // An older native host must not interpret re-attestation as permission to
    // create or write a new slot from source bytes observed after the change.
    final method = attestWide ? 'attestWideNativeAssemblyRangeV1'
        : snapshotOnly ? 'commitHistoricalNativeAssemblyRange'
        : historicalOnly ? 'verifyCommittedNativeAssemblyRange' : 'commitNativeAssemblyRange';
    final reply = await _assemblyChannel
        .invokeMethod<Object?>(method, request)
        .timeout(_nativeControlAckTimeoutV2);
    if (reply is! Map || reply['id'] != request['id']) return null;
    if (reply['conflict'] == true) throw const NativeAssemblyRangeConflict();
    if (reply['snapshotPending'] == true) {
      throw nativeSnapshotPendingReplyV2(request, Map<Object?, Object?>.from(reply));
    }
    if (reply['deferred'] == true) throw TimeoutException('Native range work budget expired');
    if (historicalOnly && reply['committedReceiptVerified'] != true) return null;
    if (snapshotOnly && reply['snapshotReceiptVerified'] != true) return null;
    if (attestWide && !nativeWideTransportAttestationMatchesV2(
        request, Map<Object?, Object?>.from(reply))) return null;
    final digest = reply['digest'];
    return digest is String && digest.length == 64 &&
        RegExp(r'^[a-f0-9]{64}$').hasMatch(digest) ? digest : null;
  }

  static Future<bool> _sealIncrementalNativeAssembly(Map<String, Object> request) async {
    final reply = await _assemblyChannel.invokeMethod<Object?>('sealIncrementalNativeAssembly', request)
        .timeout(_nativeControlAckTimeoutV2);
    if (reply is Map && reply['id'] == request['id'] && reply['deferred'] == true) {
      throw TimeoutException('Native writer handoff work budget expired');
    }
    return reply == true;
  }

  static Future<List<String>?> _claimNativeAssembly(
    Map<String, Object> request,
  ) async {
    final result = await _assemblyChannel
        .invokeMethod<Object?>('claimNativeAssembly', request)
        .timeout(_nativeControlAckTimeoutV2);
    if (result is! Map || result['id'] != request['id']) return null;
    final digests = result['digests'];
    if (digests is! List || digests.any((d) => d is! String)) return null;
    return List<String>.from(digests);
  }

  static Future<void> _retireNativeAssembly(Map<String, Object> request) =>
      _assemblyChannel
          .invokeMethod<void>('retireNativeAssembly', request)
          .timeout(_nativeControlAckTimeoutV2);

  bool _capacityCommandPending(_NativeRangeCapacityStart start) =>
      start.dispatching ||
      _pendingDurableStarts.containsKey(start.lease.task.taskId) ||
      _pendingDurablePauses.containsKey(start.lease.task.taskId);

  void _forgetCapacityStart(_NativeRangeCapacityStart start) {
    final id = start.lease.task.taskId;
    if (identical(_capacityStarts[id], start)) _capacityStarts.remove(id);
  }

  void _maybeCleanNativeCapacity() {
    if (_capacityStarts.length < 16 ||
        !_capacityStarts.values.any((start) =>
            start.terminalObserved && !_capacityCommandPending(start))) return;
    unawaited(_reconcileNativeCapacity().catchError((Object _) {}));
  }

  Future<void> _reconcileNativeCapacity() {
    if (!_nativeRangeCapacityEnabled) return Future<void>.value();
    final pending = _capacityReconciliation;
    if (pending != null) return pending;
    final operation = Future<void>.sync(() async {
      final observed = DateTime.now().millisecondsSinceEpoch;
      final live = await _activeDurablePartTaskIds();
      final released = await NativeRangeCapacityLeaseV2.reconcile(
        observedAtMillis: observed,
        liveRangeTaskIds: live,
        protectedClaimIds: {
          for (final start in _capacityStarts.values)
            if (_capacityCommandPending(start)) start.lease.claimId,
        },
        // The lack of an in-process protected token is not itself proof.
        // Supply exact tokens whose command and any underlying ACK ended.
        settledClaimIds: {
          for (final start in _capacityStarts.values)
            if (!_capacityCommandPending(start)) start.lease.claimId,
        },
      );
      for (final start in _capacityStarts.values.toList()) {
        if (released.contains(start.lease.claimId) && !_capacityCommandPending(start)) {
          _forgetCapacityStart(start);
        }
      }
    });
    _capacityReconciliation = operation;
    void finished() {
      if (identical(_capacityReconciliation, operation)) _capacityReconciliation = null;
    }
    unawaited(operation.then((_) => finished(),
        onError: (Object _, StackTrace __) => finished()));
    return operation;
  }

  Future<bool> _releaseNativeCapacity(_NativeRangeCapacityStart start) async {
    if (!_nativeRangeCapacityEnabled || _capacityCommandPending(start)) return false;
    try {
      final reason = start.invoked
          ? NativeRangeCapacityRelease.settled
          : NativeRangeCapacityRelease.neverSubmitted;
      final observed = DateTime.now().millisecondsSinceEpoch;
      if (start.invoked &&
          (await _activeDurablePartTaskIds()).contains(start.lease.task.taskId)) {
        return false;
      }
      if (_capacityCommandPending(start)) return false;
      if (!await start.lease.release(reason, observedAtMillis: observed)) return false;
      _forgetCapacityStart(start);
      return true;
    } on Exception {
      return false; // A missing ACK must retain the native reservation.
    }
  }

  bool _acceptNativeCapacityCallback(Task task) {
    // The package may have queued a callback before a false resume reply.
    // Read authority at the coordinator's serialized processing boundary,
    // including after a successful distinct-token replacement is live.
    try {
      final metadata = jsonDecode(task.metaData);
      if (metadata is! Map<String, dynamic>) return true;
      final token = metadata['awCapacityClaimId'];
      if (token is! String) return true; // native/legacy callbacks keep existing rules
      final generation = metadata['attemptGeneration'];
      final rejected = _capacityResumeRejectedAttempts[task.taskId];
      if (rejected?.attemptGeneration == generation && rejected?.claimId == token) {
        return false;
      }
      final current = _capacityStarts[task.taskId];
      if (current != null && current.invoked &&
          current.lease.identity['attemptGeneration'] == generation &&
          current.lease.claimId != token) {
        return false;
      }
    } on FormatException {
      // Prior AW generation and transport provenance validation remains in
      // the coordinator; no untagged callback becomes a capacity grant.
    }
    return true;
  }

  Future<bool> _startDurablePart(
    DownloadTask task,
    double progress,
    int size,
  ) async {
    if (!_nativeRangeCapacityEnabled) {
      return _startDurablePartAdmission(task, progress, size, allowResume: true);
    }
    final generation = _nativeRangeRetryIdentity(task)?.generation;
    final rejected = _capacityResumeRejectedAttempts[task.taskId];
    final allowResume = rejected == null || rejected.attemptGeneration != generation;
    if (allowResume) _capacityResumeRejectedAttempts.remove(task.taskId);
    try {
      return await _startDurablePartAdmission(
        task, progress, size, allowResume: allowResume,
      );
    } on _NativeCapacityResumeRejected {
      // The first admission's finally has fenced/reconciled its exact token.
      // A new admission either establishes absence (including native daemon
      // and SQLite proof) and obtains a new token, or defers this AW attempt.
      // It must never invoke another resume or reuse the rejected token.
      return _startDurablePartAdmission(
        task, progress, size, allowResume: false,
      );
    }
  }

  Future<bool> _startDurablePartAdmission(
    DownloadTask task,
    double progress,
    int size, {
    required bool allowResume,
  }) async {
    final range = _diagnosticRangeBoundsV2(task);
    var observed = DateTime.now().millisecondsSinceEpoch;
    var live = await _activeDurablePartTaskIds();
    bool pendingCommand() => _pendingDurableStarts.containsKey(task.taskId);
    // Legacy non-iOS adoption is unchanged. An iOS ID-only inventory can
    // refer to a different attempt or compacted package task. The shared
    // allocator must attest a concrete native owner before reporting success.
    if (!_nativeRangeCapacityEnabled &&
        (live.contains(task.taskId) || pendingCommand())) {
      _diagnostics.recordTransport('recovery.decision', <String, Object?>{
        'taskId': downloadInternalParentTaskId(task),
        'childTaskId': task.taskId,
        'reason': 'nativeOwnerPresent',
        'nativeLive': true,
        'rangeStart': range?.$1,
        'rangeEnd': range?.$2,
      });
      return true;
    }

    await _waitForDurablePauseCheckpoints({task.taskId});
    if (!_nativeRangeCapacityEnabled) {
      return _startDurablePartWithCapacity(
        task, progress, size, null, allowResume: allowResume,
      );
    }

    if (pendingCommand()) throw const NativeRangeCapacityDeferred();
    final coordinator = _ensureDurableParallelCoordinator();
    if (coordinator.nativeRangeCapacityForPart(task.taskId) == null) return false;
    // Recover a previous exact-token no-submit or reconcile a possible
    // submission first. A lost control ACK is never a fresh admission.
    final previous = _capacityStarts[task.taskId];
    if (previous != null) {
      if (_capacityCommandPending(previous)) {
        throw const NativeRangeCapacityDeferred();
      }
      if (!previous.invoked || !previous.possiblyOwned) {
        await _releaseNativeCapacity(previous);
      } else {
        try { await _reconcileNativeCapacity(); } on Exception {
          throw const NativeRangeCapacityDeferred();
        }
      }
      if (_capacityStarts.containsKey(task.taskId)) {
        throw const NativeRangeCapacityDeferred();
      }
      observed = DateTime.now().millisecondsSinceEpoch;
      live = await _activeDurablePartTaskIds();
      if (pendingCommand()) throw const NativeRangeCapacityDeferred();
    }

    final start = _NativeRangeCapacityStart(NativeRangeCapacityLeaseV2(
      task, claimId: NativeRangeCapacityLeaseV2.newClaimId(),
    ));
    _capacityStarts[task.taskId] = start;
    var definitivelyDenied = false;
    try {
      Future<NativeRangeCapacityDecision> claim() async {
        final policy = coordinator.nativeRangeCapacityForPart(task.taskId);
        if (policy == null) return NativeRangeCapacityDecision.capacityDeferred;
        return start.lease.claim(
          observedAtMillis: observed,
          liveRangeTaskIds: live,
          parentCapacity: policy.parentCapacity,
          globalCapacity: policy.globalCapacity,
        );
      }

      var reply = await claim();
      if (reply == NativeRangeCapacityDecision.capacityDeferred) {
        // One fresh, fail-closed reconciliation when a real native cap is
        // full. This is not a network retry or permission to enqueue.
        definitivelyDenied = true;
        if (coordinator.nativeRangeCapacityForPart(task.taskId) == null) return false;
        try {
          await _reconcileNativeCapacity();
          observed = DateTime.now().millisecondsSinceEpoch;
          live = await _activeDurablePartTaskIds();
        } on Exception {
          throw const NativeRangeCapacityDeferred();
        }
        if (pendingCommand()) throw const NativeRangeCapacityDeferred();
        definitivelyDenied = false;
        reply = await claim();
      }
      switch (reply) {
        case NativeRangeCapacityDecision.nativeOwned:
          definitivelyDenied = true;
          _diagnostics.recordTransport('recovery.decision', <String, Object?>{
            'taskId': downloadInternalParentTaskId(task),
            'childTaskId': task.taskId,
            'reason': 'nativeClaimCommitted',
            'nativeLive': true,
            'rangeStart': range?.$1,
            'rangeEnd': range?.$2,
          });
          return true;
        case NativeRangeCapacityDecision.capacityDeferred:
          definitivelyDenied = true;
          throw const NativeRangeCapacityDeferred();
        case NativeRangeCapacityDecision.unavailable:
          // An ambiguous live ID is neither an owner attestation nor a failed
          // network attempt. Retain its writer fence and wait for settlement.
          if (live.contains(task.taskId)) {
            definitivelyDenied = true;
            throw const NativeRangeCapacityDeferred();
          }
          // Unknown authority is not a native owner and not a grant.
          throw StateError('Native range capacity authority unavailable');
        case NativeRangeCapacityDecision.granted:
          return await _startDurablePartWithCapacity(
            task, progress, size, start, allowResume: allowResume,
          );
      }
    } finally {
      start.dispatching = false;
      if (definitivelyDenied) {
        _forgetCapacityStart(start); // This exact token never received a grant.
      } else if (!start.possiblyOwned) {
        // Includes claim/mark ACK loss and manual pause before invocation.
        // Native's exact-token release is idempotent; a failed release retains
        // capacity until a later positive reconciliation.
        await _releaseNativeCapacity(start);
      } else if (start.terminalObserved) {
        _maybeCleanNativeCapacity();
      }
    }
  }

  Future<bool> _startDurablePartWithCapacity(
    DownloadTask task, double progress, int size, _NativeRangeCapacityStart? start, {
    required bool allowResume,
  }) async {
    final range = _diagnosticRangeBoundsV2(task);
    ({DownloadTask previous, String opaqueDigest})? guarded;
    bool retiredOldSource = false;
    Future<bool> submit(bool resume) async {
      if (start == null) {
        return _awaitDurableStart(task,
            resume ? _downloader.resume(task) : _downloader.enqueue(task));
      }
      if (!_ensureDurableParallelCoordinator().canStartPart(task.taskId)) return false;
      if (!start.marked) {
        try {
          if (!await start.lease.markSubmitted()) throw const NativeRangeCapacityDeferred();
          start.marked = true;
        } on Exception {
          // No package command is authorized by an ambiguous mark ACK.
          throw const NativeRangeCapacityDeferred();
        }
      }
      if (!_ensureDurableParallelCoordinator().canStartPart(task.taskId)) return false;
      // From this point even a throwing/lost package result is potentially
      // submitted. The same token is serialized into the concrete task.
      var tagged = start.lease.taggedTask;
      var template = task;
      if (!resume && retiredOldSource) {
        // The obsolete native checkpoint has already been retired. This NEW
        // writer is bound to the verified replacement URL/attempt, not to the
        // old source fence. Keep the manifest fenced until positive native ACK;
        // a missing ACK still cannot admit any other writer.
        DownloadTask asFresh(DownloadTask value) {
          final meta = jsonDecode(value.metaData) as Map<String, dynamic>;
          meta['sourceValidationRequired'] = false;
          return value.copyWith(metaData: jsonEncode(meta));
        }
        tagged = asFresh(tagged);
        template = asFresh(template);
      }
      start.submittedTemplate = template;
      start.submittedConcrete = tagged;
      final wireTask = tagged;
      start.invoked = true;
      start.startAcknowledged = false;
      try {
        final proof = guarded;
        Future<bool> guardedDispatch() async {
          final fallback = _resumeNativeRangeCheckpoint;
          final result = fallback == null
              ? await _downloader.resumeWithNativeRangeCheckpoint(wireTask, proof!.previous,
                  checkpointDigest: proof.opaqueDigest)
              : await fallback(wireTask, proof!.previous, proof.opaqueDigest);
          switch (result) {
            case NativeRangeCheckpointResumeResult.started:
              return true;
            case NativeRangeCheckpointResumeResult.checkpointChanged:
            case NativeRangeCheckpointResumeResult.dispatchRejected:
              // Native's CAS attests NO new writer was dispatched. Never
              // convert this into a by-ID resume or fresh zero-offset enqueue.
              throw const NativeRangeCapacityDeferred();
            case NativeRangeCheckpointResumeResult.unavailable:
              throw StateError('Native checkpoint dispatch ownership unknown');
          }
        }
        final accepted = await _awaitDurableStart(tagged,
            resume && proof != null ? guardedDispatch()
                : resume ? _downloader.resume(tagged) : _downloader.enqueue(tagged),
            onAcknowledged: (confirmed) => start.startAcknowledged = confirmed);
        if (accepted) start.possiblyOwned = true;
        return accepted;
      } on NativeRangeCapacityDeferred {
        rethrow;
      } catch (error) {
        start.possiblyOwned = true;
        _diagnostics.recordTransport('recovery.anomaly', {
          'taskId': downloadInternalParentTaskId(task), 'childTaskId': task.taskId,
          'anomaly': 'nativeStartAckUnknown', 'errorType': error.runtimeType.toString(),
        });
        // Don't fall back from an uncertain resume into a second enqueue.
        // Existing pending-start reconciliation adopts/recovers this exact
        // claimed attempt only when its ownership is established.
        return true;
      }
    }
    // Read package-owned pause/resume state only for diagnostics. Keep the
    // package as the sole authority that consumes resumeData, and keep the
    // original ordering and deadline for each of the two diagnostic reads.
    // ignore: invalid_use_of_visible_for_testing_member
    final storage = _downloader.database.storage;
    final nativeCheckpointStorage =
        storage is DownloadPersistentStorageV2 && storage.usesNativeCheckpoints
        ? storage
        : null;
    final predecessor = _ensureDurableParallelCoordinator().nativePausePredecessorFor(task);
    if (predecessor != null && nativeCheckpointStorage != null && start != null) {
      guarded = await nativeCheckpointStorage.matchedPausedRangeCheckpoint(task, predecessor)
          .timeout(_nativeControlAckTimeoutV2);
    }
    final resumeDataPresent = nativeCheckpointStorage != null
        ? predecessor != null && start != null ? guarded != null
            : await nativeCheckpointStorage.matchesNativeResumeCheckpoint(task,
                pausedPredecessorDigest: predecessor?.digest, pausedOriginAttempt: predecessor?.origin)
                .timeout(_nativeControlAckTimeoutV2)
        : storage is DownloadPersistentStorageV2
        ? await storage
              .hasResumeData(task.taskId)
              .timeout(_nativeControlAckTimeoutV2)
        : await storage
                  .retrieveResumeData(task.taskId)
                  .timeout(_nativeControlAckTimeoutV2) !=
              null;
    final packagePaused = storage is DownloadPersistentStorageV2
        ? await storage
              .hasPausedTask(task.taskId)
              .timeout(_nativeControlAckTimeoutV2)
        : await storage
                  .retrievePausedTask(task.taskId)
                  .timeout(_nativeControlAckTimeoutV2) !=
              null;
    final (:parentTaskId, :sourceValidationRequired) =
        downloadInternalStartMetadata(task);

    try {
      final canResume =
          allowResume &&
          !sourceValidationRequired &&
          (nativeCheckpointStorage == null || resumeDataPresent) &&
          (guarded != null || await _downloader
              .taskCanResume(task)
              .timeout(_nativeControlAckTimeoutV2));
      if (!_ensureDurableParallelCoordinator().canStartPart(task.taskId))
        return false;
      if (canResume &&
          await submit(true)) {
        _diagnostics.recordTransport('recovery.decision', <String, Object?>{
          'taskId': parentTaskId,
          'childTaskId': task.taskId,
          'reason': resumeDataPresent ? 'resumeData' : 'nativeResume',
          'resumeDataPresent': resumeDataPresent,
          'packagePaused': packagePaused,
          'rangeStart': range?.$1,
          'rangeEnd': range?.$2,
          'result': true,
        });
        return true;
      }
      if (canResume && start != null && start.invoked) {
        _capacityResumeRejectedAttempts[task.taskId] = (
          attemptGeneration: start.lease.identity['attemptGeneration'] as int,
          claimId: start.lease.claimId,
        );
        throw const _NativeCapacityResumeRejected();
      }
    } on _NativeCapacityResumeRejected {
      rethrow;
    } on NativeRangeCapacityDeferred {
      rethrow;
    } catch (error) {
      _diagnostics.recordTransport('recovery.anomaly', <String, Object?>{
        'taskId': parentTaskId,
        'childTaskId': task.taskId,
        'anomaly': 'resumeRejected',
        'resumeDataPresent': resumeDataPresent,
        'packagePaused': packagePaused,
        'errorType': error.runtimeType.toString(),
        'rangeStart': range?.$1,
        'rangeEnd': range?.$2,
      });
      // Resume data is an optimization for one immutable range, never durable
      // authority for the logical episode.
    }

    final durableBytes = await _preserveDurablePartPrefix(task, size);
    if (sourceValidationRequired) {
      // Fresh enqueue does not retire package resumeData. Remove the old source
      // checkpoint before admitting a replacement that may later be resumed.
      final retireCheckpoint = _retireDurableResumeCheckpoint;
      if (retireCheckpoint == null) {
        throw StateError(
          'Injected downloader requires its checkpoint retirement callback',
        );
      }
      await retireCheckpoint(task.taskId).timeout(_nativeControlAckTimeoutV2);
      retiredOldSource = true;
    }

    if (progress > 0) {
      _diagnostics.recordTransport('recovery.anomaly', <String, Object?>{
        'taskId': parentTaskId,
        'childTaskId': task.taskId,
        'anomaly': resumeDataPresent ? 'resumeFailed' : 'resumeDataMissing',
        'resumeDataPresent': resumeDataPresent,
        'packagePaused': packagePaused,
        'liveBytes': (size * progress).round(),
        'rangeStart': range?.$1,
        'rangeEnd': range?.$2,
      });
      _ensureDurableParallelCoordinator().resetUndurablePartProgress(
        task.taskId,
        durableBytes: durableBytes,
      );
      await _downloader.database.updateRecord(
        TaskRecord(
          task,
          TaskStatus.paused,
          size > 0 ? durableBytes / size : 0,
          size,
        ),
      );
    }

    if (!_ensureDurableParallelCoordinator().canStartPart(task.taskId))
      return false;
    final enqueued = await submit(false);
    if (enqueued &&
        sourceValidationRequired &&
        (start == null || start.startAcknowledged) &&
        !_pendingDurableStarts.containsKey(task.taskId)) {
      // A timed-out ACK retains the fence and writer reservation. Only a
      // confirmed fresh request may authorize subsequent package resumeData.
      await _ensureDurableParallelCoordinator().markPartSourceValidated(
        task.taskId,
      );
    }
    _diagnostics.recordTransport('recovery.decision', <String, Object?>{
      'taskId': parentTaskId,
      'childTaskId': task.taskId,
      'reason': sourceValidationRequired
          ? 'sourceValidatedRestart'
          : (progress > 0 ? 'rangeRestart' : 'freshEnqueue'),
      'resumeDataPresent': resumeDataPresent,
      'packagePaused': packagePaused,
      'rangeStart': range?.$1,
      'rangeEnd': range?.$2,
      'result': enqueued,
    });
    return enqueued;
  }

  Future<int> _preserveDurablePartPrefix(DownloadTask task, int size) async {
    final destinationPath = await task.filePath();
    final saved = await findPartialDownloadFile(
      destinationPath: destinationPath,
    );
    if (saved == null) return 0;
    final bytes = await saved.length();
    if (bytes <= 0 ||
        bytes >= size ||
        await FileSystemEntity.type(saved.path, followLinks: false) !=
            FileSystemEntityType.file) {
      throw FileSystemException('Unsafe range replacement prefix', saved.path);
    }
    // iOS 9.6.4 removes the destination before its final move. A recognized
    // sibling survives failed publication and is recovered by the coordinator.
    final backup = File('$destinationPath.download');
    final type = await FileSystemEntity.type(backup.path, followLinks: false);
    if (type != FileSystemEntityType.file &&
        type != FileSystemEntityType.notFound) {
      throw FileSystemException('Unsafe range replacement backup', backup.path);
    }
    if (saved.path != backup.path) await saved.copy(backup.path);
    if (await backup.length() != bytes) {
      throw FileSystemException(
        'Incomplete range replacement backup',
        backup.path,
      );
    }
    final writer = await backup.open(mode: FileMode.writeOnlyAppend);
    try {
      await writer.flush();
    } finally {
      await writer.close();
    }
    return bytes;
  }

  Future<void> _saveDurableRecord(TaskRecord record) async {
    if (record.task.group == kDownloadV2DurableParallelGroup) {
      // Keep the custom parent out of background_downloader's killed-task
      // rescheduler. The V2 logical record decides whether this exact manifest
      // resumes after recreation; child URLSession tasks remain package-owned.
      final safeStatus = switch (record.status) {
        TaskStatus.complete => TaskStatus.complete,
        TaskStatus.canceled => TaskStatus.canceled,
        _ => TaskStatus.paused,
      };
      await _downloader.database.updateRecord(
        TaskRecord(
          record.task,
          safeStatus,
          record.progress,
          record.expectedFileSize,
        ),
      );
      return;
    }
    await _downloader.database.updateRecord(record);
  }

  Future<_DurableParallelDownloadTransportHandle> _durableHandleFor(
    ParallelDownloadTask parent,
    int totalBytes, {
    required DownloadTransportStatus initialStatus,
    required bool restoreOnly,
    String? freshValidator,
    String? freshWholeFileReason,
  }) async {
    final existing = _durableHandles[parent.taskId];
    if (existing != null) return existing;

    final coordinator = _ensureDurableParallelCoordinator();
    final restored = await coordinator.restore(parent);
    int? restoredSample;
    if (restored && restoreOnly && initialStatus == DownloadTransportStatus.paused) {
      // ignore: invalid_use_of_visible_for_testing_member
      final storage = _downloader.database.storage;
      if (storage is DownloadPersistentStorageV2 && storage.usesNativeCheckpoints) {
        try {
          restoredSample = await coordinator.restoredTransferSample(
            parent.taskId, storage.retainedPausedRangeIds,
          ).timeout(_nativeControlAckTimeoutV2);
        } on Exception {
          // Native inventory is unavailable; present only proven file bytes.
        }
      }
    }
    final handle = _DurableParallelDownloadTransportHandle(
      parent: parent,
      totalBytes: totalBytes,
      coordinator: coordinator,
      restoredSample: restoredSample,
      afterPause: () => _afterDurablePause(parent.taskId),
      cancelParent: () async {
        _deletingDurableParents.add(parent.taskId);
        try {
          await coordinator.cancel(
            parent,
            beforeCancel: () => withdrawNativeRangeParentV2(parent.taskId),
          );
        } finally {
          _deletingDurableParents.remove(parent.taskId);
        }
      },
      beforeResume: () => _waitForDurablePauseCheckpoints(
        _durablePauseIdsForParent(parent.taskId),
      ),
      initialStatus:
          restored || initialStatus == DownloadTransportStatus.complete
          ? initialStatus
          : (restoreOnly
                ? DownloadTransportStatus.missing
                : DownloadTransportStatus.queued),
    );
    _durableHandles[parent.taskId] = handle;

    if (!restoreOnly) {
      try {
        final started = await coordinator.start(parent, totalBytes,
            freshValidator: freshValidator, freshWholeFileReason: freshWholeFileReason);
        if (!started) handle.fail('Unable to start durable parallel transfer');
      } on FreshWholeFileRequiredV2 {
        if (identical(_durableHandles[parent.taskId], handle)) {
          _durableHandles.remove(parent.taskId);
        }
        handle.dispose();
        rethrow;
      } catch (_) {
        // The native bridge may have already accepted work. Keep a failed
        // handle fenced to this identity rather than authorizing a second writer.
        handle.fail('Unable to establish exclusive download ownership');
        rethrow;
      }
    }
    return handle;
  }

  bool _canReportColdPause(Transfer transfer) {
    final task = transfer.task;
    // Only this app's real private package parent records. A child, bare
    // in-memory Transfer, or synthetic downloader is not a persisted owner.
    if (transfer.status != TaskStatus.paused ||
        task is! DownloadTask || task.group != kDownloadV2PackageGroup ||
        _downloader.runtimeType != FileDownloader ||
        // ignore: invalid_use_of_visible_for_testing_member
        _downloader.database.storage is! DownloadPersistentStorageV2) return false;
    final identity = parseDownloadTaskIdentityV2(task.taskId);
    return identity != null && identity.pageIndex == null &&
        identity.logicalId.value.startsWith('dl_');
  }

  DownloadReportedPausedMetricsV2? _reportedColdPause(
    Transfer transfer, TaskRecord? record,
  ) {
    if (record == null || !_canReportColdPause(transfer) ||
        record.taskId != transfer.taskId ||
        record.status != TaskStatus.paused ||
        record.expectedFileSize <= 0 ||
        record.expectedFileSize != transfer.expectedFileSize ||
        !record.progress.isFinite || record.progress < 0 || record.progress >= 1 ||
        record.progress != transfer.progress) return null;
    final task = transfer.task;
    final saved = _downloader.withoutNamespacedGroup(record.task);
    if (saved.runtimeType != task.runtimeType ||
        DownloadPersistentStorageV2.pauseRequestDigest(saved) !=
            DownloadPersistentStorageV2.pauseRequestDigest(task)) return null;
    if (task is ParallelDownloadTask && saved is ParallelDownloadTask &&
        (task.chunks != saved.chunks || task.urls.length != saved.urls.length ||
         !task.urls.asMap().entries.every((entry) =>
            entry.value == saved.urls[entry.key]))) return null;
    final transferred = (record.expectedFileSize * record.progress).round();
    if (transferred < 0 || transferred > record.expectedFileSize) return null;
    return (transferredBytes: transferred, totalBytes: record.expectedFileSize,
        progress: record.progress);
  }

  _PackageDownloadTransportHandle _handleFor(
    Transfer transfer, {
    TaskRecord? reportedRecord,
  }) {
    final existing = _handles[transfer.taskId];
    if (existing != null && identical(existing.transfer, transfer)) {
      return existing;
    }
    existing?.dispose();
    final reported = _reportedColdPause(transfer, reportedRecord);
    final handle = transfer.task is ParallelDownloadTask
        ? _PackageDownloadTransportHandle(
            transfer,
            _downloader,
            isIOS: _isIOS(),
            reportedPausedMetrics: reported,
          )
        : _SelfSettlingPackageDownloadTransportHandle(
            transfer,
            _downloader,
            isIOS: _isIOS(),
            reportedPausedMetrics: reported,
          );
    _handles[transfer.taskId] = handle;
    return handle;
  }
}

Future<Directory> _privateParallelCheckpointRootV2() async {
  final support = await getApplicationSupportDirectory();
  if (!p.isAbsolute(support.path)) {
    throw FileSystemException(
      'Private ApplicationSupport path is not absolute',
      support.path,
    );
  }
  final root = Directory(p.join(support.path, 'download_v2', 'ranges'));
  for (final path in [
    support.path,
    p.join(support.path, 'download_v2'),
    root.path,
  ]) {
    final type = await localPathType(path);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.directory) {
      throw FileSystemException(
        'Private checkpoint ancestor is not an owned directory',
        path,
      );
    }
  }
  return root;
}

/// Credential-bearing range state is never placed beside Files-visible media.
Future<File> privateParallelManifestFileV2(DownloadTask task) async {
  final root = await _privateParallelCheckpointRootV2();
  final directory = Directory(
    p.join(root.path, sha256.convert(utf8.encode(task.taskId)).toString()),
  );
  final type = await localPathType(directory.path);
  if (type != FileSystemEntityType.notFound &&
      type != FileSystemEntityType.directory) {
    throw FileSystemException(
      'Private checkpoint owner is not an owned directory',
      directory.path,
    );
  }
  final manifest = File(p.join(directory.path, 'manifest.json'));
  for (final path in [manifest.path, '${manifest.path}.tmp']) {
    final type = await localPathType(path);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.file) {
      throw FileSystemException(
        'Private checkpoint leaf is not a regular file',
        path,
      );
    }
  }
  return manifest;
}

/// The native bridge is the publication authority; unsupported hosts fail closed.
Future<bool> promoteCompletedDownloadFileV2(
  File source,
  File target,
  int expectedBytes,
) async {
  if (!p.isAbsolute(source.path) ||
      !p.isAbsolute(target.path) ||
      expectedBytes < 0) {
    throw ArgumentError(
      'Exclusive publication needs absolute paths and a nonnegative size',
    );
  }
  try {
    final promoted =
        await const MethodChannel(
          'com.animewitcher.app/download_continued_processing',
        ).invokeMethod<bool>('promoteCompletedFile', <String, Object>{
          'sourcePath': source.path,
          'targetPath': target.path,
          'expectedBytes': expectedBytes,
        });
    if (promoted != true) {
      throw DownloadPublicationNotAcknowledged(target.path);
    }
    return true;
  } on MissingPluginException {
    throw FileSystemException(
      'Native exclusive publication is unavailable',
      target.path,
      const OSError('Operation not supported', 95),
    );
  } on PlatformException catch (error) {
    final details = error.details;
    final errno = details is Map && details['errno'] is num
        ? (details['errno'] as num).toInt()
        : null;
    throw FileSystemException(
      error.message ?? error.code,
      target.path,
      errno == null ? null : OSError(error.code, errno),
    );
  }
}

bool _equalPrefixChunk(Uint8List local, List<int> chunk, int offset) {
  var index = 0;
  // The HTTP and file paths already yield bytes. Compare wide views without
  // copying, leaving short tails and non-typed lists to the original loop.
  if (chunk is Uint8List && local.length >= 8) {
    final localOffset = local.offsetInBytes;
    final chunkOffset = chunk.offsetInBytes + offset;
    if ((localOffset | chunkOffset) & 7 == 0 &&
        offset >= 0 &&
        offset <= chunk.length - local.length) {
      final wordCount = local.length ~/ 8;
      final a = Uint64List.view(local.buffer, localOffset, wordCount);
      final b = Uint64List.view(chunk.buffer, chunkOffset, wordCount);
      for (var word = 0; word < wordCount; word++) {
        if (a[word] != b[word]) return false;
      }
      index = wordCount * 8;
    } else {
      final a = ByteData.sublistView(local);
      final b = ByteData.sublistView(chunk, offset, offset + local.length);
      for (; index + 8 <= local.length; index += 8) {
        if (a.getUint64(index, Endian.host) !=
            b.getUint64(index, Endian.host)) {
          return false;
        }
      }
    }
  }
  for (; index < local.length; index++) {
    if (local[index] != chunk[offset + index]) return false;
  }
  return true;
}

/// Verifies saved range bytes against the current authorized identity response.
/// False requires contradictory source evidence; an unavailable probe throws.
/// [verificationTimeout] bounds inactivity, including connection/headers. Only
/// bytes compared successfully with the saved file renew it. The independent
/// ten-minute cap permits a 6 MiB range at roughly 10 KiB/s while bounding a
/// trickling response even when it continually makes small valid progress.
Future<({bool matches, String? validator})> verifySavedRangeSourceV2(
  DownloadTask task,
  File file,
  int bytes,
  int resourceSize, {
  Future<void>? cancelled,
  // Only requested for a wide range after its original private native writer
  // has sealed. Never derive recovery authority from hashing a public file.
  void Function(String)? onVerifiedRemoteDigest,
  Duration verificationTimeout = const Duration(seconds: 20),
  Duration verificationDeadline = const Duration(minutes: 10),
}) async {
  const rejected = (matches: false, validator: null);
  const invalidResponse = DownloadSourceVerificationException(
    reason: DownloadSourceVerificationFailure.invalidResponse,
  );
  const localFileFailure = DownloadSourceVerificationException(
    reason: DownloadSourceVerificationFailure.localFile,
  );
  final range = _diagnosticRangeBoundsV2(task);
  if (range == null ||
      bytes <= 0 ||
      resourceSize <= 0 ||
      range.$2 >= resourceSize ||
      bytes > range.$2 - range.$1 + 1) {
    throw localFileFailure;
  }
  final digests = onVerifiedRemoteDigest == null ? null : _RemoteDigestResult();
  if (digests != null && bytes != range.$2 - range.$1 + 1) throw invalidResponse;
  final hash = digests == null ? null : sha256.startChunkedConversion(digests);
  final client = HttpClient()..autoUncompress = false;
  var closed = false;
  var verifiedBytes = 0;
  var phase = DownloadSourceVerificationPhase.connecting;
  DownloadSourceVerificationException? interruption;
  void interrupt(
    DownloadSourceVerificationFailure reason, {
    DownloadSourceVerificationTimeout? timeoutKind,
  }) {
    if (closed || interruption != null) return;
    interruption = DownloadSourceVerificationException(
      reason: reason,
      verifiedBytes: verifiedBytes,
      phase: phase,
      timeoutKind: timeoutKind,
    );
    // Force-close wakes pending connection, header, and body reads with errors.
    client.close(force: true);
  }

  void checkInterrupted() {
    final failure = interruption;
    if (failure != null) throw failure;
  }

  Timer? inactivity;
  void renewInactivity() {
    inactivity?.cancel();
    inactivity = Timer(
      verificationTimeout,
      () => interrupt(
        DownloadSourceVerificationFailure.timeout,
        timeoutKind: DownloadSourceVerificationTimeout.inactivity,
      ),
    );
  }

  renewInactivity();
  final deadline = Timer(
    verificationDeadline,
    () => interrupt(
      DownloadSourceVerificationFailure.timeout,
      timeoutKind: DownloadSourceVerificationTimeout.deadline,
    ),
  );
  unawaited(
    cancelled?.then<void>(
      (_) => interrupt(DownloadSourceVerificationFailure.cancelled),
      onError: (Object _, StackTrace _) =>
          interrupt(DownloadSourceVerificationFailure.cancelled),
    ),
  );
  RandomAccessFile? saved;
  try {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() < bytes) {
      checkInterrupted();
      throw localFileFailure;
    }
    checkInterrupted();
    saved = await file.open();
    checkInterrupted();
    final request = await client.getUrl(Uri.parse(task.url));
    checkInterrupted();
    var hasUserAgent = false;
    for (final header in task.headers.entries) {
      final name = header.key.toLowerCase();
      if (name == HttpHeaders.userAgentHeader) hasUserAgent = true;
      if (name != HttpHeaders.rangeHeader &&
          name != HttpHeaders.acceptEncodingHeader) {
        request.headers.set(header.key, header.value);
      }
    }
    if (!hasUserAgent) {
      request.headers.set(HttpHeaders.userAgentHeader, kDefaultBrowserUserAgent);
    }
    final from = range.$1;
    final to = from + bytes - 1;
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=$from-$to');
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    phase = DownloadSourceVerificationPhase.responseHeaders;
    final response = await request.close();
    checkInterrupted();
    if (response.statusCode != HttpStatus.partialContent &&
        response.statusCode != HttpStatus.ok) {
      throw DownloadSourceVerificationException(
        reason: DownloadSourceVerificationFailure.http,
        httpStatus: response.statusCode,
      );
    }
    final encoding = response.headers.value(HttpHeaders.contentEncodingHeader);
    if (encoding != null && encoding.toLowerCase().trim() != 'identity') {
      throw invalidResponse;
    }
    if (response.contentLength >= 0 && response.contentLength != bytes) {
      throw invalidResponse;
    }
    if (response.statusCode == HttpStatus.partialContent) {
      final match =
          RegExp(
            r'^bytes\s+(\d+)\s*-\s*(\d+)\s*/\s*(\d+)$',
            caseSensitive: false,
          ).firstMatch(
            response.headers.value(HttpHeaders.contentRangeHeader)?.trim() ??
                '',
          );
      if (match == null) throw invalidResponse;
      final actualFrom = int.tryParse(match[1]!);
      final actualTo = int.tryParse(match[2]!);
      final actualSize = int.tryParse(match[3]!);
      if (actualFrom == null || actualTo == null || actualSize == null) {
        throw invalidResponse;
      }
      if (actualFrom != from || actualTo != to || actualSize != resourceSize) {
        return rejected;
      }
    } else if (from != 0 ||
        to != resourceSize - 1 ||
        bytes != resourceSize ||
        response.headers.value(HttpHeaders.contentRangeHeader) != null) {
      throw invalidResponse;
    }
    if (digests != null && (response.statusCode != HttpStatus.partialContent ||
        downloadIfRangeValidator({'etag': response.headers[HttpHeaders.etagHeader]?.join(', ') ?? ''}) == null)) {
      throw invalidResponse;
    }
    final validator = _rangeResponseValidator(response.headers);
    for (final header in task.headers.entries) {
      if (header.key.toLowerCase() != 'if-range') continue;
      if (validator == null) throw invalidResponse;
      if (header.value != validator) return rejected;
    }
    phase = DownloadSourceVerificationPhase.body;
    var received = 0;
    await for (final chunk in response) {
      checkInterrupted();
      if (received + chunk.length > bytes) throw invalidResponse;
      for (var offset = 0; offset < chunk.length;) {
        final end = offset + 65536 < chunk.length
            ? offset + 65536
            : chunk.length;
        final local = await saved.read(end - offset);
        checkInterrupted();
        if (local.length != end - offset) throw localFileFailure;
        if (!_equalPrefixChunk(local, chunk, offset)) return rejected;
        verifiedBytes += local.length;
        renewInactivity();
        offset = end;
      }
      hash?.add(chunk); // The exact bytes received, after comparing the whole block.
      received += chunk.length;
    }
    checkInterrupted();
    if (received != bytes) throw invalidResponse;
    if (digests != null) {
      hash!.close();
      onVerifiedRemoteDigest!(digests.value.toString());
    }
    return (matches: true, validator: validator);
  } catch (error) {
    checkInterrupted();
    if (error is DownloadSourceVerificationException) rethrow;
    if (error is FileSystemException) throw localFileFailure;
    if (error is TimeoutException) {
      throw const DownloadSourceVerificationException(
        reason: DownloadSourceVerificationFailure.timeout,
      );
    }
    if (error is SocketException ||
        error is HttpException ||
        error is TlsException) {
      throw DownloadSourceVerificationException(
        reason: DownloadSourceVerificationFailure.network,
        verifiedBytes: verifiedBytes,
        phase: phase,
      );
    }
    rethrow;
  } finally {
    closed = true;
    inactivity?.cancel();
    deadline.cancel();
    client.close(force: true);
    try {
      await saved?.close();
    } on FileSystemException {
      if (interruption == null) throw localFileFailure;
    }
  }
}

final class _RemoteDigestResult implements Sink<Digest> {
  late Digest value;
  @override void add(Digest digest) => value = digest;
  @override void close() {}
}

String? _rangeResponseValidator(HttpHeaders headers) {
  // HttpClient already normalizes names. Join all values for the same
  // relevant name so combined/weak ETags retain the strict validator policy.
  final validatorHeaders = <String, String>{};
  for (final name in const [
    HttpHeaders.etagHeader,
    HttpHeaders.lastModifiedHeader,
    HttpHeaders.dateHeader,
  ]) {
    final values = headers[name];
    if (values != null) validatorHeaders[name] = values.join(', ');
  }
  return downloadIfRangeValidator(validatorHeaders);
}

/// The durable iOS assembler needs room for the final file while retaining its
/// resumable parts. Query the destination volume through the existing bridge.
Future<int?> availableDownloadStorageBytesV2(String path) async {
  try {
    return await const MethodChannel(
          'com.animewitcher.app/download_continued_processing',
        )
        .invokeMethod<int>('availableDiskBytes', <String, Object>{'path': path})
        .timeout(_nativeControlAckTimeoutV2);
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  } on TimeoutException {
    return null;
  }
}

/// Returns the requested parent width. On iOS the gateway routes widths greater
/// than one through AnimeWitcher's durable immutable-range coordinator instead
/// of background_downloader's ParallelDownloadTask resume implementation.
int effectivePackageParallelChunksV2(
  int requestedChunks, {
  bool? isIOS,
  String? sourceName,
}) {
  assert(requestedChunks > 0);
  return requestedChunks;
}

Future<DownloadTransportHandle?> reusableMangaPageHandleV2({
  required DownloadTransportHandle? existing,
  required String destinationPath,
  required Future<void> Function() removeTracking,
  String? expectedDigest,
}) async {
  if (existing == null) return null;

  final status = existing.current.status;
  if (status == DownloadTransportStatus.complete) {
    final file = File(destinationPath);
    if (await isMangaPageImageV2(file) &&
        (expectedDigest == null ||
            await MangaChapterManifestV2.pageDigest(file) == expectedDigest)) {
      return existing;
    }
    await removeTracking();
    return null;
  }

  if (status == DownloadTransportStatus.paused) {
    final resumed = await existing.resume();
    if (resumed) return existing;

    // Cancel acceptance does not release the exact native writer's ownership.
    final settlement = StreamIterator(existing.settlement());
    final settled = settlement.moveNext()..ignore();
    try {
      if (!await existing.cancel()) {
        throw StateError(
          'Could not stop unresumable manga page ${existing.taskId}',
        );
      }
      if (!existing.isSettled) {
        try {
          if (!await settled.timeout(const Duration(seconds: 10))) {
            throw StateError(
              'Manga page ${existing.taskId} closed before settling',
            );
          }
        } on TimeoutException {
          throw StateError(
            'Manga page ${existing.taskId} did not settle after cancel',
          );
        }
      }
    } finally {
      await settlement.cancel();
    }
    await removeTracking();
    return null;
  }

  if (status == DownloadTransportStatus.failed ||
      status == DownloadTransportStatus.canceled ||
      status == DownloadTransportStatus.missing) {
    await removeTracking();
    return null;
  }
  return existing;
}

final _mangaPageNotificationSuffix = RegExp(r'_p\d{4,}$');

/// Maps one manga page to an ordinary package-owned download task.
Future<DownloadTask> packageMangaPageTaskForV2(
  MangaChapterPageTaskV2 page, {
  required bool userInitiated,
  bool showRunningNotification = true,
}) {
  return packageTaskForV2(
    DownloadTaskSpecV2(
      taskId: page.taskId,
      url: page.url,
      destinationPath: page.destinationPath,
      headers: page.headers,
      allowPause: true,
      retries: page.retries,
      parallelChunks: 1,
    ),
    userInitiated: userInitiated,
    group: kDownloadV2SilentPackageGroup,
    notificationConfig: showRunningNotification
        ? TaskNotificationConfig(
            running: const TaskNotification(
              'Downloading manga chapter',
              'Pages are downloading',
            ),
            groupNotificationId:
                'manga_${page.taskId.replaceFirst(_mangaPageNotificationSuffix, '')}',
          )
        : null,
    // Manga page children are implementation details, never user notifications.
    isIOS: false,
  );
}

Future<DownloadTask> packageTaskForV2(
  DownloadTaskSpecV2 spec, {
  bool userInitiated = true,
  String group = kDownloadV2PackageGroup,
  bool? isIOS,
  TaskNotificationConfig? notificationConfig,
}) async {
  final (baseDirectory, directory, filename) = await _destinationFor(
    spec.destinationPath,
  );
  final transferHints = <TransferHint>{
    TransferHint.largeFile,
    if (userInitiated) TransferHint.userInitiated,
  };
  final parallelChunks = effectivePackageParallelChunksV2(
    spec.parallelChunks,
    isIOS: isIOS,
  );

  if (parallelChunks > 1 || isIOS == true) {
    return ParallelDownloadTask(
      taskId: spec.taskId,
      url: spec.url,
      filename: filename,
      headers: spec.headers,
      chunks: parallelChunks,
      directory: directory,
      baseDirectory: baseDirectory,
      group: group,
      displayName: filename,
      transferHints: transferHints,
      updates: Updates.statusAndProgress,
      retries: spec.retries,
      allowPause: spec.allowPause,
      notificationConfig: notificationConfig,
    );
  }

  return DownloadTask(
    taskId: spec.taskId,
    url: spec.url,
    filename: filename,
    headers: spec.headers,
    directory: directory,
    baseDirectory: baseDirectory,
    group: group,
    displayName: filename,
    transferHints: transferHints,
    updates: Updates.statusAndProgress,
    retries: spec.retries,
    allowPause: spec.allowPause,
    notificationConfig: notificationConfig,
  );
}

Future<(BaseDirectory, String, String)> _destinationFor(String path) async {
  if (p.isAbsolute(path)) {
    return Task.split(filePath: path);
  }

  // Relative V2 destinations are app-document relative, which stays stable
  // across mobile app-container relocations. Absolute stable destinations are
  // delegated to Task.split so the package chooses the best BaseDirectory.
  final directory = p.dirname(path);
  return (
    BaseDirectory.applicationDocuments,
    directory == '.' ? '' : directory,
    p.basename(path),
  );
}

/// Waits until background_downloader has durably stored the parent and every
/// child resume payload for one paused ParallelDownloadTask.
///
/// background_downloader 9.6.2 publishes paused callbacks before its async
/// PersistentStorage writes are necessarily visible. Calling its parallel
/// resume path during that window can make one child return false, which causes
/// the package to cancel the parent. This probe only reads package-owned state;
/// AnimeWitcher never copies or mutates resume/range data.
Future<bool> waitForPackageParallelResumeDataV2({
  required DownloadTask task,
  required Future<ResumeData?> Function(String taskId) retrieveResumeData,
  Future<int> Function(Iterable<String> taskIds)? countChildResumeData,
  bool nativeCheckpoints = false,
  int maxAttempts = 100,
  Duration pollInterval = const Duration(milliseconds: 50),
  Future<void> Function(Duration duration)? delay,
}) async {
  if (task is! ParallelDownloadTask) return true;
  if (maxAttempts <= 0) return false;

  final wait = delay ?? ((duration) => Future<void>.delayed(duration));
  for (var attempt = 0; attempt < maxAttempts; attempt++) {
    final parentResumeData = await retrieveResumeData(task.taskId);
    if (parentResumeData != null &&
        parentResumeData.task.taskId == task.taskId) {
      final childTaskIds = _parallelChildTaskIds(
        parentResumeData.data,
        nativeCheckpoints: nativeCheckpoints,
      );
      if (childTaskIds != null &&
          (childTaskIds.isNotEmpty || nativeCheckpoints)) {
        // Native parallel parents no longer own a resume blob for completed
        // children. Unfinished children must have real resume data; otherwise
        // the package's lower-level Resume can start a missing part from zero.
        final allReady = countChildResumeData == null
            ? (await Future.wait(childTaskIds.map(retrieveResumeData))).indexed
                  .every((entry) {
                    final (index, resumeData) = entry;
                    return resumeData != null &&
                        (!nativeCheckpoints ||
                            (resumeData.task.taskId == childTaskIds[index] &&
                                resumeData.data.isNotEmpty));
                  })
            : await countChildResumeData(childTaskIds) == childTaskIds.length;
        if (allReady) return true;
      }
    }

    if (attempt + 1 < maxAttempts) {
      await wait(pollInterval);
    }
  }
  return false;
}

List<String>? _parallelChildTaskIds(
  String resumeData, {
  required bool nativeCheckpoints,
}) {
  try {
    final decoded = jsonDecode(resumeData);
    if (decoded is! List || decoded.isEmpty) return null;

    final ids = <String>{};
    final seen = <String>{};
    for (final entry in decoded) {
      final task = entry is Map ? entry['task'] : null;
      final taskId = task is Map ? task['taskId'] : null;
      if (taskId is! String || taskId.isEmpty || !seen.add(taskId)) {
        if (nativeCheckpoints) return null;
        continue;
      }
      if (nativeCheckpoints && entry is Map) {
        final status = entry['status'];
        if (status is! int ||
            status < 0 ||
            status >= TaskStatus.values.length) {
          return null;
        }
        if (status == TaskStatus.complete.index) continue;
      }
      ids.add(taskId);
    }
    return ids.toList(growable: false);
  } catch (_) {
    return null;
  }
}

typedef DownloadRangeCapabilityV2 = ({int totalBytes, bool supportsRanges});

DownloadTaskSpecV2 _copyPackageGeometryV2(DownloadTaskSpecV2 spec, {
  required int chunks, Map<String, String>? headers, int? expectedBytes,
}) => DownloadTaskSpecV2(
  taskId: spec.taskId, url: spec.url, destinationPath: spec.destinationPath,
  headers: headers ?? spec.headers, allowPause: spec.allowPause, retries: spec.retries,
  parallelChunks: chunks, expectedBytes: expectedBytes ?? spec.expectedBytes,
);

/// Fresh desktop/Android package parents need one representation and exact
/// range support *before* dispatch. This never runs on reattachment/resume.
/// With no positive proof use an ordinary whole-file transfer, not a partial
/// layout that will destructively restart when the origin ignores Range.
Future<DownloadTaskSpecV2> prepareFreshPackageRangeSpecV2(
  DownloadTaskSpecV2 spec, {
  bool? requireStrongETag,
}) async {
  if (spec.parallelChunks <= 1) return spec;
  DownloadTaskSpecV2 whole() => _copyPackageGeometryV2(spec, chunks: 1);
  final keys = spec.headers.keys.map((key) => key.toLowerCase()).toList();
  // Do not change a caller's requested representation or cross an existing
  // conditional policy. In particular never replace an existing If-Match.
  if (keys.toSet().length != keys.length || keys.any((key) =>
      key == 'range' || key.startsWith('if-') || key == 'content-range')) return whole();
  String? entityTag;
  final cap = await _probeRangeCapabilityV2(spec, verifyOneByte: true, onValidator: (v) {
    final checked = downloadIfRangeValidator({'etag': v});
    if (checked != null) entityTag = checked.trim();
  });
  // Android's ParallelDownloadTaskRunner and chunk resume proofs strictly
  // require a strong ETag; fall back to a whole-file task there instead of
  // failing inside native chunk creation.
  final needsStrongETag = requireStrongETag ?? Platform.isAndroid;
  if (!cap.supportsRanges || cap.totalBytes <= 0 ||
      (needsStrongETag && entityTag == null) ||
      (spec.expectedBytes != null && spec.expectedBytes! > 0 && spec.expectedBytes != cap.totalBytes)) {
    return whole();
  }
  final headers = Map<String, String>.from(spec.headers)
    ..removeWhere((name, _) => name.toLowerCase() == 'accept-encoding')
    ..['Accept-Encoding'] = 'identity';
  // Only strong ETags are valid for RFC 9110 If-Match. Servers that prove
  // exact 206 byte ranges with a weak/missing ETag or Last-Modified still use
  // the selected connection count without attaching an invalid If-Match header.
  if (entityTag != null) headers['If-Match'] = entityTag!;
  return _copyPackageGeometryV2(spec, chunks: spec.parallelChunks,
      headers: headers, expectedBytes: cap.totalBytes);
}

Future<DownloadRangeCapabilityV2> _probeRangeCapabilityV2(
  DownloadTaskSpecV2 spec, {required void Function(String) onValidator, bool verifyOneByte = false}
) async {
  final client = HttpClient()..autoUncompress = false;
  try {
    final request = await client
        .getUrl(Uri.parse(spec.url))
        .timeout(const Duration(seconds: 10));
    var hasUserAgent = false;
    for (final entry in spec.headers.entries) {
      if (entry.key.toLowerCase() == HttpHeaders.userAgentHeader) {
        hasUserAgent = true;
      }
      request.headers.set(entry.key, entry.value);
    }
    if (!hasUserAgent) {
      request.headers.set(HttpHeaders.userAgentHeader, kDefaultBrowserUserAgent);
    }
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    final response = await request.close().timeout(const Duration(seconds: 10));
    final contentRange = response.headers.value(HttpHeaders.contentRangeHeader);
    final total = parseRangeProbeTotalBytesV2(contentRange);
    // Capture identity from this same exact 0-0 response before any child
    // launches. Adding If-Range only after the first sibling finishes changes
    // the remaining live requests' identities across pause/cold restore.
    final exactHeaders = response.statusCode == HttpStatus.partialContent && total != null &&
        (response.contentLength == 1 || response.contentLength == -1) &&
        (response.headers.value(HttpHeaders.contentEncodingHeader) ?? 'identity').toLowerCase() == 'identity';
    var exactResponse = exactHeaders;
    if (verifyOneByte && exactHeaders) {
      var bytes = 0;
      // Do not drain an arbitrarily long/chunked response pretending to be 0-0.
      await for (final chunk in response.timeout(const Duration(seconds: 10))) {
        bytes += chunk.length;
        if (bytes > 1) break;
      }
      exactResponse = bytes == 1;
      if (exactResponse) {
        final validator = _rangeResponseValidator(response.headers);
        if (validator != null) onValidator(validator);
      }
    } else {
      if (exactHeaders) {
        final validator = _rangeResponseValidator(response.headers);
        if (validator != null) onValidator(validator);
      }
      final subscription = response.listen((_) {});
      await subscription.cancel();
    }
    return (
      totalBytes: total ?? spec.expectedBytes ?? -1,
      supportsRanges: exactResponse,
    );
  } catch (_) {
    return (totalBytes: spec.expectedBytes ?? -1, supportsRanges: false);
  } finally {
    client.close(force: true);
  }
}

Map<String, Object> _nativeBackgroundWaiterPayloadV2(
  NativeParallelBackgroundCandidate candidate,
) {
  final task = candidate.task;
  final range = _diagnosticRangeBoundsV2(task);
  final payload = nativeWaiterFields(task, false)..['progress'] = 0.0;
  if (range != null) payload['expectedBytes'] = range.$2 - range.$1 + 1;
  return payload
    ..['generation'] = candidate.generation
    ..['claimId'] = candidate.claimId
    ..['claimLeaseMillis'] = candidate.claimLease.inMilliseconds;
}

(int, int)? _diagnosticRangeBoundsV2(DownloadTask task) {
  String? value;
  for (final entry in task.headers.entries) {
    if (entry.key.toLowerCase() == 'range') {
      value = entry.value;
      break;
    }
  }
  return parseOwnedDownloadRangeHeaderV2(value);
}

DownloadTransportStatus durableParallelProgressStatusV2({
  required double progress,
  required bool parentActive,
}) {
  if (progress >= 1 && !parentActive) return DownloadTransportStatus.complete;
  return parentActive
      ? DownloadTransportStatus.running
      : DownloadTransportStatus.paused;
}

DownloadTransportSnapshot durableParallelInitialSnapshotV2({
  required String taskId,
  required DownloadTransportStatus initialStatus,
  required int totalBytes,
  required double? restoredProgress,
  required int? durableBytes,
  int? configuredConnections,
  int? activeConnections,
}) {
  final knownTotal = totalBytes > 0 ? totalBytes : null;
  final complete = initialStatus == DownloadTransportStatus.complete;
  final progress = complete
      ? 1.0
      : (restoredProgress ?? 0).clamp(0.0, 1.0).toDouble();
  return DownloadTransportSnapshot(
    taskId: taskId,
    status: initialStatus,
    progress: progress,
    transferredBytes: complete ? knownTotal : durableBytes,
    totalBytes: knownTotal,
    configuredConnections: configuredConnections,
    activeConnections: activeConnections,
  );
}

DownloadTransportSnapshot durableParallelLiveSnapshotV2({
  required String taskId,
  required double liveProgress,
  required int totalBytes,
  required int? durableBytes,
  required bool parentActive,
  required int configuredConnections,
  required int activeConnections,
  required double networkSpeedMBps,
  required Duration timeRemaining,
}) {
  final progress = liveProgress.clamp(0.0, 1.0).toDouble();
  final knownTotal = totalBytes > 0 ? totalBytes : null;
  final liveBytes = knownTotal == null ? null : (knownTotal * progress).round();
  var transferredBytes = liveBytes;
  if (durableBytes != null &&
      (transferredBytes == null || durableBytes > transferredBytes)) {
    transferredBytes = durableBytes;
  }
  return DownloadTransportSnapshot(
    taskId: taskId,
    status: durableParallelProgressStatusV2(
      progress: progress,
      parentActive: parentActive,
    ),
    progress: progress,
    transferredBytes: transferredBytes,
    totalBytes: knownTotal,
    configuredConnections: configuredConnections,
    activeConnections: activeConnections,
    networkSpeedMBps: networkSpeedMBps,
    timeRemaining: timeRemaining,
  );
}

final class _DurableParallelDownloadTransportHandle
    implements
        DownloadTransportHandle,
        SelfSettlingParallelDownloadTransportHandleV2,
        PauseFencedDownloadTransportHandleV2,
        SourceRenewingDownloadTransportHandleV2 {
  _DurableParallelDownloadTransportHandle({
    required this.parent,
    required this.totalBytes,
    required this.coordinator,
    required int? restoredSample,
    required this.afterPause,
    required this.beforeResume,
    required this.cancelParent,
    required DownloadTransportStatus initialStatus,
  }) : _current = durableParallelInitialSnapshotV2(
         taskId: parent.taskId,
         initialStatus: initialStatus,
         totalBytes: totalBytes,
         restoredProgress: restoredSample != null && totalBytes > 0
             ? restoredSample / totalBytes : coordinator.durableProgressFor(parent.taskId),
         durableBytes: restoredSample ?? coordinator.durableBytesFor(parent.taskId),
         configuredConnections: parent.chunks,
         activeConnections:
             coordinator.activeConnectionCountFor(parent.taskId) ?? 0,
       );

  ParallelDownloadTask parent;
  final int totalBytes;
  final PersistentParallelDownload coordinator;
  final Future<void> Function() afterPause;
  final Future<void> Function() beforeResume;
  final Future<void> Function() cancelParent;
  final StreamController<DownloadTransportSnapshot> _snapshots =
      StreamController<DownloadTransportSnapshot>.broadcast(sync: true);
  DownloadTransportSnapshot _current;
  Future<bool>? _pauseInFlight;
  bool _pauseNeedsRepair = false;
  bool _disposed = false;

  @override
  String get taskId => parent.taskId;

  @override
  DownloadTransportSnapshot get current => _current;

  @override
  Stream<DownloadTransportSnapshot> get snapshots => _snapshots.stream;

  @override
  Future<bool> pause() {
    final existing = _pauseInFlight;
    if (existing != null) return existing;
    final pause = _pauseAndWaitForCheckpoint();
    _pauseInFlight = pause;
    void clear() {
      if (identical(_pauseInFlight, pause)) _pauseInFlight = null;
    }

    unawaited(
      pause.then<void>(
        (_) => clear(),
        onError: (Object _, StackTrace _) => clear(),
      ),
    );
    return pause;
  }

  Future<bool> _pauseAndWaitForCheckpoint() async {
    final bool accepted;
    try {
      accepted = await coordinator.pause(
        parent,
        beforePause: () => withdrawNativeRangeParentV2(taskId),
      );
    } catch (error) {
      // Disk/record persistence can fail after the coordinator stopped its
      // writers but before it returned. Keep pause intent and retry repair;
      // never publish a settled snapshot or silently resume on relaunch.
      if (!coordinator.isActive(taskId) &&
          coordinator.activeConnectionCountFor(taskId) == 0) {
        _pauseNeedsRepair = true;
        if (error is! TimeoutException) {
          throw DownloadPauseCheckpointException(error);
        }
      }
      rethrow;
    }
    if (accepted) {
      _pauseNeedsRepair = true;
      try {
        await afterPause();
      } on TimeoutException {
        rethrow;
      } catch (error) {
        throw DownloadPauseCheckpointException(error);
      }
      _pauseNeedsRepair = false;
      if (_current.status != DownloadTransportStatus.complete &&
          _current.status != DownloadTransportStatus.canceled) {
        accept(TaskStatusUpdate(parent, TaskStatus.paused), settledPause: true);
      }
    }
    return accepted;
  }

  @override
  void interruptSourceRenewal() =>
      coordinator.interruptSourceReplacement(taskId);

  @override
  Future<bool> replaceSource({
    required String url,
    required Map<String, String> headers,
    int? expectedBytes,
  }) async {
    if (_disposed ||
        url.isEmpty ||
        (expectedBytes != null &&
            expectedBytes > 0 &&
            expectedBytes != totalBytes)) {
      return false;
    }
    // Withdraw background offers and settle writers/checkpoints before checking
    // byte identity. Renewal never starts a worker or deletes the old ranges.
    if (!await pause()) return false;
    final renewed = await coordinator.replaceSource(
      parent,
      url: url,
      headers: headers,
    );
    if (renewed == null) return false;
    parent = renewed;
    accept(TaskStatusUpdate(parent, TaskStatus.paused));
    return true;
  }

  @override
  Future<bool> resume() async {
    final pendingPause = _pauseInFlight;
    if (pendingPause != null) await pendingPause;
    if (_pauseNeedsRepair && !await pause()) return false;
    await beforeResume();
    return coordinator.start(parent, totalBytes);
  }

  @override
  Future<bool> cancel() async {
    await cancelParent();
    if (_current.status != DownloadTransportStatus.canceled) {
      _emit(
        DownloadTransportSnapshot(
          taskId: taskId,
          status: DownloadTransportStatus.canceled,
          progress: _current.progress,
          transferredBytes: _current.transferredBytes,
          totalBytes: _current.totalBytes,
          configuredConnections: parent.chunks,
          activeConnections: coordinator.activeConnectionCountFor(taskId) ?? 0,
        ),
      );
    }
    return true;
  }

  void accept(TaskUpdate update, {bool settledPause = false}) {
    if (_disposed || update.task.taskId != taskId) return;
    // Coordinator pause stops admission first. Its early status is not proof
    // that OS checkpoint writes and lost-progress reconciliation have settled.
    if (!settledPause &&
        _pauseInFlight != null &&
        update is TaskStatusUpdate &&
        update.status == TaskStatus.paused) {
      return;
    }
    if (update is TaskProgressUpdate) {
      final total = update.expectedFileSize > 0
          ? update.expectedFileSize
          : totalBytes;
      _emit(
        durableParallelLiveSnapshotV2(
          taskId: taskId,
          liveProgress: update.progress,
          totalBytes: total,
          durableBytes: coordinator.durableBytesFor(taskId),
          parentActive: coordinator.isActive(taskId),
          configuredConnections: parent.chunks,
          activeConnections: coordinator.activeConnectionCountFor(taskId) ?? 0,
          networkSpeedMBps: update.networkSpeed,
          timeRemaining: update.timeRemaining,
        ),
      );
      return;
    }
    if (update is TaskStatusUpdate) {
      final status = transportStatusFromPackage(
        update.status,
        TransferHoldReason.none,
      );
      final durableBytes = coordinator.durableBytesFor(taskId);
      final currentBytes = _current.transferredBytes;
      // A settled pause may have lost OS-private in-flight bytes. Publish the
      // reconciled aggregate, not a high-water mark from the running snapshot.
      final pausedProgress = status == DownloadTransportStatus.paused
          ? coordinator.progressFor(taskId)
          : null;
      final transferredBytes = status == DownloadTransportStatus.complete
          ? _current.totalBytes
          : pausedProgress != null && _current.totalBytes != null
          ? (pausedProgress * _current.totalBytes!).round()
          : durableBytes == null
          ? currentBytes
          : currentBytes == null || durableBytes > currentBytes
          ? durableBytes
          : currentBytes;
      final total = _current.totalBytes;
      final progress = total != null && total > 0 && transferredBytes != null
          ? (transferredBytes / total).clamp(0.0, 1.0).toDouble()
          : _current.progress;
      _emit(
        DownloadTransportSnapshot(
          taskId: taskId,
          status: status,
          progress: progress,
          transferredBytes: transferredBytes,
          totalBytes: _current.totalBytes,
          configuredConnections: parent.chunks,
          activeConnections: coordinator.activeConnectionCountFor(taskId) ?? 0,
          failureCategory: _failureCategory(update.status, update.exception),
          failureMessage: update.exception?.toString(),
        ),
      );
    }
  }

  void sourceExpired() {
    _emit(
      DownloadTransportSnapshot(
        taskId: taskId,
        status: DownloadTransportStatus.failed,
        progress: _current.progress,
        transferredBytes:
            coordinator.durableBytesFor(taskId) ?? _current.transferredBytes,
        totalBytes: _current.totalBytes,
        configuredConnections: parent.chunks,
        activeConnections: coordinator.activeConnectionCountFor(taskId) ?? 0,
        failureCategory: DownloadFailureCategory.sourceExpired,
        failureMessage: 'Download source expired',
      ),
    );
  }

  void fail(String message) {
    _emit(
      DownloadTransportSnapshot(
        taskId: taskId,
        status: DownloadTransportStatus.failed,
        progress: _current.progress,
        transferredBytes: _current.transferredBytes,
        totalBytes: _current.totalBytes,
        configuredConnections: parent.chunks,
        activeConnections: coordinator.activeConnectionCountFor(taskId) ?? 0,
        failureCategory: DownloadFailureCategory.transport,
        failureMessage: message,
      ),
    );
  }

  void _emit(DownloadTransportSnapshot snapshot) {
    if (_disposed || _snapshots.isClosed) return;
    _current = snapshot;
    _snapshots.add(snapshot);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_snapshots.close());
  }
}

final class _RecoveredMangaChapterHandleV2
    implements MangaChapterTransportHandleV2 {
  _RecoveredMangaChapterHandleV2(
    this.taskId,
    this.children,
    this.configuredConnections,
  ) {
    for (final child in children) {
      _subscriptions.add(child.snapshots.listen((_) => _publish()));
    }
  }

  @override
  final String taskId;
  final List<DownloadTransportHandle> children;
  final int configuredConnections;
  final _controller = StreamController<DownloadTransportSnapshot>.broadcast();
  final _subscriptions = <StreamSubscription<DownloadTransportSnapshot>>[];
  bool _cancelRequested = false;
  bool _disposed = false;

  @override
  bool get recoveryOnly => true;
  @override
  Stream<DownloadTransportSnapshot> get snapshots => _controller.stream;
  @override
  DownloadTransportSnapshot get current {
    var hasLive = false;
    var hasUnpaused = false;
    var activeConnections = 0;
    for (final child in children) {
      final snapshot = child.current;
      if (snapshot.isFinal ||
          snapshot.status == DownloadTransportStatus.missing) {
        continue;
      }
      hasLive = true;
      if (snapshot.status == DownloadTransportStatus.paused) continue;
      hasUnpaused = true;
      if (snapshot.status == DownloadTransportStatus.running)
        activeConnections++;
    }
    final status = hasUnpaused
        ? DownloadTransportStatus.running
        : hasLive
        ? DownloadTransportStatus.paused
        : _cancelRequested
        ? DownloadTransportStatus.canceled
        : DownloadTransportStatus.missing;
    return DownloadTransportSnapshot(
      taskId: taskId,
      status: status,
      progress: 0,
      configuredConnections: configuredConnections,
      activeConnections: activeConnections,
    );
  }

  void _publish() {
    if (!_disposed) _controller.add(current);
  }

  bool _canControlChild(
    DownloadTransportHandle child, {
    required bool pausing,
  }) {
    if (child is _PackageDownloadTransportHandle &&
        child.transfer.exception == null) {
      final transfer = child.transfer;
      final progress = transfer.progress;
      // Regular package samples need only the current native status. Keep the
      // full read for non-package handles and unusual/invalid samples.
      if (progress == null || (progress >= 0 && progress <= 1)) {
        final status = transfer.status;
        final projected = _packageProjectedStatus(
          status,
          transfer.holdReason,
          progress ?? (status == TaskStatus.complete ? 1.0 : 0.0),
        );
        return switch (projected) {
          DownloadTransportStatus.complete ||
          DownloadTransportStatus.failed ||
          DownloadTransportStatus.canceled ||
          DownloadTransportStatus.missing => false,
          DownloadTransportStatus.paused => !pausing,
          _ => true,
        };
      }
    }
    return !child.current.isFinal &&
        child.current.status != DownloadTransportStatus.missing &&
        (!pausing || child.current.status != DownloadTransportStatus.paused);
  }

  @override
  Future<bool> pause() async {
    if (_disposed) return false;
    final results = await Future.wait<bool>([
      for (final child in children)
        if (_canControlChild(child, pausing: true)) child.pause(),
    ]);
    _publish();
    return results.every((accepted) => accepted);
  }

  @override
  Future<bool> resume() async => false;

  @override
  Future<bool> cancel() async {
    if (_disposed) return false;
    final results = await Future.wait<bool>([
      for (final child in children)
        if (_canControlChild(child, pausing: false)) child.cancel(),
    ]);
    final accepted = results.every((result) => result);
    if (accepted) _cancelRequested = true;
    _publish();
    return accepted;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    await _controller.close();
  }
}

class _PackageDownloadTransportHandle
    implements DownloadTransportHandle, _LiveMetricDownloadHandle,
        RetainedCheckpointRetryTransportV2, RetainedRetryStatusClockV2,
        SettledCheckpointProgressTransportV2 {
  _PackageDownloadTransportHandle(
    this.transfer,
    this._downloader, {
    required this.isIOS,
    DownloadReportedPausedMetricsV2? reportedPausedMetrics,
  }) : _reportedPausedMetrics = reportedPausedMetrics,
       _reportedTask = reportedPausedMetrics == null ? null : transfer.task {
    _updatesSubscription = transfer.updates.listen(_onUpdate);
    _holdReasonListener = _emitCurrent;
    transfer.holdReasonNotifier.addListener(_holdReasonListener);
  }

  final Transfer transfer;
  final FileDownloader _downloader;
  final bool isIOS;
  final StreamController<DownloadTransportSnapshot> _snapshots =
      StreamController<DownloadTransportSnapshot>.broadcast(sync: true);

  late final StreamSubscription<TaskUpdate> _updatesSubscription;
  late final void Function() _holdReasonListener;
  int _statusRevision = 0;

  @override
  int get exactStatusRevision => _statusRevision;

  int? _totalBytes;
  // The checkpoint ceiling is also used by Retry; it does not become an
  // ordinary live-byte projection if the physical proof is later revoked.
  bool _hasObservedTotal = false;
  int? _verifiedCheckpointBytes;
  DownloadReportedPausedMetricsV2? _reportedPausedMetrics;
  final Task? _reportedTask;
  bool _disposed = false;

  @override
  String get taskId => transfer.taskId;

  @override
  DownloadTransportSnapshot get current => _snapshot();

  @override
  DownloadTransportLiveMetricsV2 get liveMetrics {
    final status = transfer.status;
    final progress =
        transfer.progress ?? (status == TaskStatus.complete ? 1.0 : 0.0);
    return (
      status: _packageProjectedStatus(status, transfer.holdReason, progress),
      timeRemaining: isIOS && transfer.task is ParallelDownloadTask
          ? Duration.zero
          : transfer.timeRemainingNotifier.value,
    );
  }

  @override
  Stream<DownloadTransportSnapshot> get snapshots => _snapshots.stream;

  @override
  Future<bool> pause() => transfer.pause();

  @override
  Future<DownloadTransportSnapshot?> verifySettledCheckpointProgress({int? expectedBytes}) async {
    final desktop = {TargetPlatform.linux, TargetPlatform.macOS, TargetPlatform.windows}
        .contains(defaultTargetPlatform);
    final task = transfer.task;
    if (!desktop || isIOS || _downloader.runtimeType != FileDownloader ||
        task is! DownloadTask || !{TaskStatus.paused, TaskStatus.failed}.contains(transfer.status)) {
      return null;
    }
    // Attempting a real physical proof retires the last reported estimate.
    // Missing/conflicting proof must not revive that estimate.
    _reportedPausedMetrics = null;
    // This exact task's persisted receipt is the byte authority. No whole
    // database scans and no raw files discovered by name.
    _verifiedCheckpointBytes = null;
    final initialStatus = transfer.status;
    final revision = exactStatusRevision;
    // A persisted package size can supply the ceiling for this exact
    // desktop checkpoint verification, but cannot by itself supply byte
    // credit. Publish it only after the owned prefixes below are verified.
    final total = (_totalBytes ?? 0) > 0
        ? _totalBytes!
        : expectedBytes ?? transfer.expectedFileSize;
    if (total == null || total <= 0 ||
        (expectedBytes != null && expectedBytes > 0 && expectedBytes != total)) return null;
    // ignore: invalid_use_of_visible_for_testing_member
    final storage = _downloader.database.storage;
    bool sameRequest(Task a, Task b) =>
        DownloadPersistentStorageV2.pauseRequestDigest(a) ==
        DownloadPersistentStorageV2.pauseRequestDigest(b) &&
        (!(a is ParallelDownloadTask && b is ParallelDownloadTask) ||
            (a.chunks == b.chunks && a.urls.length == b.urls.length &&
              a.urls.asMap().entries.every((entry) => b.urls[entry.key] == entry.value)));
    Future<ResumeData?> receipt(Task expected) async {
      final saved = await storage.retrieveResumeData(expected.taskId);
      return saved != null && sameRequest(saved.task,expected) ? saved : null;
    }
    bool verifiedValidator(String? value) {
      if (value == null) return false;
      if (RegExp(r'^"[^"\r\n]*"$').hasMatch(value)) return true;
      try { return HttpDate.format(HttpDate.parse(value)) == value; }
      catch (_) { return false; }
    }
    Set<String>? canonicalRoots;
    Future<Set<String>> verifiedTempRoots() async {
      final cached = canonicalRoots;
      if (cached != null) return cached;
      final roots = <String>{};
      final candidates = <String>{
        await Task.baseDirectoryPath(BaseDirectory.temporary),
        if (DesktopDownloader.tempFilePath != null) DesktopDownloader.tempFilePath!,
        if (Platform.isLinux) p.join((await getApplicationSupportDirectory()).path,'tmp'),
      };
      for (final candidate in candidates) {
        final root=Directory(candidate);
        if (await root.exists()) roots.add(await root.resolveSymbolicLinks());
      }
      return canonicalRoots = roots;
    }
    Future<bool> exactPrefix(ResumeData saved, DownloadTask expected, int ceiling) async {
      final length = saved.requiredStartByte;
      if (length < 0 || length > ceiling) return false;
      if (length == 0 && saved.data.isEmpty) return true;
      if (!p.isAbsolute(saved.data) ||
          (length > 0 && !verifiedValidator(saved.eTag))) return false;
      final pins = expected.headers.entries.where((header) =>
          {'if-match','if-range'}.contains(header.key.toLowerCase()));
      if (length > 0 && pins.any((entry) => entry.value != saved.eTag)) return false;
      final file = File(saved.data);
      final name = p.basename(file.path);
      if (!RegExp(r'^\.?com\.bbflight\.background_downloader\.[a-f0-9]{32}$').hasMatch(name))
        return false;
      final directory = await file.parent.resolveSymbolicLinks();
      final roots=await verifiedTempRoots();
      var owned=roots.any((root)=>p.equals(root,directory));
      if (!owned && name.startsWith('.')) {
        final fallback=Directory(p.dirname(await expected.filePath()));
        owned=await fallback.exists() && p.equals(await fallback.resolveSymbolicLinks(),directory);
      }
      return owned &&
          await FileSystemEntity.type(file.path,followLinks:false)==FileSystemEntityType.file &&
          await file.length()==length;
    }
    try {
      if (!await DesktopDownloader().waitForSettledCheckpointOwner(task)) return null;
      final parent = await receipt(task);
      if (parent == null) return null;
      int bytes = 0;
      if (task is! ParallelDownloadTask) {
        if (!await exactPrefix(parent,task,total)) return null;
        bytes = parent.requiredStartByte;
      } else {
        if (parent.data.isEmpty) return null;
        final Object? layout = jsonDecode(parent.data);
        if (layout is! List || layout.isEmpty) return null;
        final ranges = <(int,int)>[];
        final ids = <String>{};
        for (final raw in layout) {
          if (raw is! Map) return null;
          final Object? from=raw['fromByte'], to=raw['toByte'], status=raw['status'], childJson=raw['task'];
          if (from is! int || to is! int || from<0 || to<from || to>=total ||
              status is! int || status<0 || status>=TaskStatus.values.length || childJson is! Map) return null;
          final child=Task.createFromJson(Map<String,dynamic>.from(childJson));
          if (child is! DownloadTask || child.group!=FileDownloader.chunkGroup ||
              child.baseDirectory!=BaseDirectory.temporary || child.directory.isNotEmpty ||
              !RegExp(r'^chunk_[a-f0-9]{32}$').hasMatch(child.filename) ||
              !task.urls.contains(child.url) || !ids.add(child.taskId) ||
              _diagnosticRangeBoundsV2(child)!=(from,to)) return null;
          final Object? metadata=jsonDecode(child.metaData);
          if (metadata is! Map || metadata['parentTaskId']!=task.taskId ||
              metadata['from']!=from || metadata['to']!=to ||
              (metadata['resourceSize']!=null && metadata['resourceSize']!=total)) return null;
          ranges.add((from,to));
          final length=to-from+1;
          if (status == TaskStatus.complete.index) {
            final file=File(await child.filePath());
            if (await FileSystemEntity.type(file.path,followLinks:false)!=FileSystemEntityType.file ||
                await file.length()!=length) return null;
            bytes+=length;
          } else {
            final saved=await receipt(child);
            if (saved==null || !await exactPrefix(saved,child,length)) return null;
            bytes+=saved.requiredStartByte;
          }
        }
        ranges.sort((a,b)=>a.$1.compareTo(b.$1));
        var offset=0;
        for (final (from,to) in ranges) {
          if (from!=offset) return null;
          offset=to+1;
        }
        if (offset!=total) return null;
      }
      if (!await DesktopDownloader().waitForSettledCheckpointOwner(task) ||
          transfer.status!=initialStatus || exactStatusRevision!=revision ||
          !sameRequest(transfer.task,task)) return null;
      _totalBytes=total;
      _verifiedCheckpointBytes=bytes;
      return current;
    } catch (_) {
      return null; // Unknown/corrupt receipts never add display credit.
    }
  }

  @override
  Future<bool> canRetryRetainedCheckpoint() async {
    final task = transfer.task;
    if (task is! DownloadTask || (isIOS && task is ParallelDownloadTask) ||
        !{TaskStatus.failed, TaskStatus.paused}.contains(transfer.status)) return false;
    _reportedPausedMetrics = null;

    // ignore: invalid_use_of_visible_for_testing_member
    final storage = _downloader.database.storage;
    final native = storage is DownloadPersistentStorageV2 && storage.usesNativeCheckpoints;
    final nativeRows = await _downloader.allTasks(allGroups: true);
    final paused = {for (final row in await storage.retrieveAllPausedTasks()) row.taskId: row};
    bool sameRequest(Task a, Task b) =>
        DownloadPersistentStorageV2.pauseRequestDigest(a) ==
        DownloadPersistentStorageV2.pauseRequestDigest(b) &&
        (!(a is ParallelDownloadTask && b is ParallelDownloadTask) ||
            (a.chunks == b.chunks && a.urls.length == b.urls.length &&
             a.urls.asMap().entries.every((entry) => b.urls[entry.key] == entry.value)));

    bool noWriter(Task owner) {
      final rows = nativeRows.where((row) => row.taskId == owner.taskId).toList();
      return rows.isEmpty || (rows.length == 1 && paused[owner.taskId] != null &&
          sameRequest(rows.single, owner) && sameRequest(paused[owner.taskId]!, owner));
    }

    Future<ResumeData?> checkpoint(Task expected) async {
      if (!noWriter(expected)) return null;
      final saved = await storage.retrieveResumeData(expected.taskId);
      if (saved == null || !sameRequest(saved.task, expected)) return null;
      return saved;
    }

    Future<bool> hasVisibleBytes(ResumeData saved, {required int ceiling}) async {
      if (saved.data.isEmpty || saved.requiredStartByte <= 0 ||
          saved.requiredStartByte > ceiling) return false;
      final file = File(saved.tempFilepath);
      return await FileSystemEntity.type(file.path, followLinks: false) ==
          FileSystemEntityType.file && await file.length() == saved.requiredStartByte;
    }

    try {
      final saved = await checkpoint(task);
      if (saved == null || saved.data.isEmpty) return false;
      if (task is! ParallelDownloadTask) {
        if (native && isIOS) {
          // NSURLSession owns the opaque checkpoint; retain exact native
          // request identity and let the OS confirm the usable byte offset.
          return await storage.matchesNativeResumeCheckpoint(task);
        }
        return await hasVisibleBytes(saved, ceiling: _totalBytes ?? 0x7fffffffffffffff);
      }

      final layout = jsonDecode(saved.data);
      if (layout is! List || layout.isEmpty) return false;
      final ids = <String>{};
      final ranges = <(int, int)>[];
      var hasBytes = false;
      for (final raw in layout) {
        if (raw is! Map) return false;
        final from = raw['fromByte'], to = raw['toByte'], status = raw['status'];
        final taskJson = raw['task'];
        if (from is! int || to is! int || from < 0 || to < from ||
            status is! int || status >= TaskStatus.values.length || status < 0 ||
            taskJson is! Map) return false;
        final child = Task.createFromJson(Map<String,dynamic>.from(taskJson));
        if (child is! DownloadTask || child.group != FileDownloader.chunkGroup ||
            !ids.add(child.taskId) ||
            (jsonDecode(child.metaData) as Map)['parentTaskId'] != task.taskId ||
            _diagnosticRangeBoundsV2(child) != (from,to) || !noWriter(child)) return false;
        ranges.add((from,to));
        if (status == TaskStatus.complete.index) {
          final file = File(await child.filePath());
          if (await FileSystemEntity.type(file.path, followLinks: false) != FileSystemEntityType.file ||
              await file.length() != to-from+1) return false;
          hasBytes = true;
        } else {
          final receipt = await checkpoint(child);
          if (receipt == null) return false;
          if (receipt.requiredStartByte == 0 && (raw['progress'] as num? ?? 0) == 0) {
            if (receipt.data.isEmpty) continue;
            final emptyFile = File(receipt.tempFilepath);
            if (await FileSystemEntity.type(emptyFile.path, followLinks: false) == FileSystemEntityType.file &&
                await emptyFile.length() == 0) continue;
            return false;
          }
          if (!await hasVisibleBytes(receipt, ceiling: to-from+1)) return false;
          hasBytes = true;
        }
      }
      ranges.sort((a,b) => a.$1.compareTo(b.$1));
      var start = 0;
      for (final (from,to) in ranges) {
        if (from != start) return false;
        start = to+1;
      }
      return hasBytes && (_totalBytes == null || start == _totalBytes);
    } on Exception {
      return false;
    } on TypeError {
      return false;
    }
  }

  @override
  Future<bool> resume() async {
    _reportedPausedMetrics = null;
    final task = transfer.task;
    if (task is! DownloadTask) return false;

    // Transfer.resume() can enqueue from byte zero. Explicit V2 Resume
    // instead uses the lower-level native path with an exact owner checkpoint.
    // ignore: invalid_use_of_visible_for_testing_member
    final storage = _downloader.database.storage;
    final nativeCheckpointStorage =
        storage is DownloadPersistentStorageV2 && storage.usesNativeCheckpoints
        ? storage
        : null;
    if (nativeCheckpointStorage != null &&
        !await nativeCheckpointStorage.matchesNativeResumeCheckpoint(task)) {
      if (await nativeCheckpointStorage.hasQuarantinedPauseCheckpoint(task)) {
        // Keep the 9.6.8 checkpoint and task record, including for manga pages.
        // Returning false there would trigger a cancel-and-requeue fallback.
        throw StateError(
          'The earlier download checkpoint was kept paused; '
          'the updated downloader cannot verify it for Resume',
        );
      }
      return false;
    }
    if ((isIOS || nativeCheckpointStorage != null) &&
        task is ParallelDownloadTask) {
      final ready = await waitForPackageParallelResumeDataV2(
        task: task,
        retrieveResumeData: storage.retrieveResumeData,
        countChildResumeData: storage is DownloadPersistentStorageV2
            ? storage.countResumeDataForTasks
            : null,
        nativeCheckpoints: nativeCheckpointStorage != null,
      );
      if (!ready) return false;
    }
    if (_downloader.runtimeType == FileDownloader) {
      // Register a cold failed Transfer before accepting any exact native
      // resume. Transfer.resume() is deliberately not used: it can enqueue
      // a new zero-byte task when the saved checkpoint is refused.
      return _downloader.transfers.resumeExact(transfer);
    }
    return _downloader.resume(task);
  }

  @override
  Future<bool> cancel() {
    _reportedPausedMetrics = null;
    return transfer.cancel();
  }

  void _onUpdate(TaskUpdate update) {
    _reportedPausedMetrics = null;
    if (update is TaskStatusUpdate) {
      _statusRevision++;
      if (update.status==TaskStatus.canceled || update.status==TaskStatus.complete) {
        _verifiedCheckpointBytes=null;
      }
    }
    if (update is TaskProgressUpdate) {
      if (update.expectedFileSize > 0) {
        if (_totalBytes != null && _totalBytes != update.expectedFileSize) _verifiedCheckpointBytes=null;
        _totalBytes = update.expectedFileSize;
        _hasObservedTotal = true;
      }
    }
    _emitCurrent();
  }

  void _emitCurrent() {
    // Preserve expected-byte updates in _onUpdate even when nobody watches.
    // The current getter still reads live package notifiers on demand.
    if (_disposed || _snapshots.isClosed || !_snapshots.hasListener) return;
    _snapshots.add(_snapshot());
  }

  DownloadTransportSnapshot _snapshot() => packageTransportSnapshotForV2(
    transfer,
    totalBytes: _hasObservedTotal ||
            (_verifiedCheckpointBytes != null &&
                transfer.status != TaskStatus.complete &&
                transfer.status != TaskStatus.canceled)
        ? _totalBytes
        : null,
    isIOS: isIOS,
    verifiedCheckpointBytes: _verifiedCheckpointBytes,
    reportedPausedMetrics: identical(transfer.task, _reportedTask)
        ? _reportedPausedMetrics : null,
  );

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    transfer.holdReasonNotifier.removeListener(_holdReasonListener);
    unawaited(_updatesSubscription.cancel());
    unawaited(_snapshots.close());
  }
}

final class _SelfSettlingPackageDownloadTransportHandle
    extends _PackageDownloadTransportHandle
    implements
        SelfSettlingParallelDownloadTransportHandleV2,
        CompletingDownloadTransportHandleV2 {
  _SelfSettlingPackageDownloadTransportHandle(
    Transfer transfer,
    FileDownloader downloader, {
    required bool isIOS,
    DownloadReportedPausedMetricsV2? reportedPausedMetrics,
  }) : super(transfer, downloader, isIOS: isIOS,
       reportedPausedMetrics: reportedPausedMetrics);

  @override
  Future<void> get completion => transfer.result.then<void>((_) {});
}

/// Projects one package Transfer into V2 without maintaining a second metric
/// cache. The Transfer notifiers are updated before its progress stream emits,
/// so reading them here preserves the package's current speed/ETA on iOS and
/// package-managed parallel parents.
DownloadTransportSnapshot packageTransportSnapshotForV2(
  Transfer transfer, {
  int? totalBytes,
  bool? isIOS,
  int? verifiedCheckpointBytes,
  DownloadReportedPausedMetricsV2? reportedPausedMetrics,
}) {
  final rawProgress =
      transfer.progress ?? (transfer.status == TaskStatus.complete ? 1.0 : 0.0);
  // A Transfer can cache an expected size and an aggregate percentage
  // before this gateway owns the update stream. Neither is an exact retained
  // byte measurement. Use the explicitly observed total (or the total from a
  // successful settled checkpoint verification), not an inferred byte count
  // from a cold/re-attached package snapshot.
  final exception = transfer.exception;
  final packageStatus = transfer.status;
  final rawBytes = totalBytes == null ? null : (totalBytes * rawProgress).round();
  final verified = totalBytes != null && totalBytes > 0 &&
      verifiedCheckpointBytes != null && verifiedCheckpointBytes >= 0 &&
      verifiedCheckpointBytes <= totalBytes &&
      packageStatus != TaskStatus.complete && packageStatus != TaskStatus.canceled
      ? verifiedCheckpointBytes : null;
  final transferredBytes = verified == null ? rawBytes :
      {TaskStatus.paused,TaskStatus.failed}.contains(packageStatus) ? verified :
      (rawBytes == null || rawBytes < verified ? verified : rawBytes);
  final progress = verified != null && transferredBytes != null && totalBytes != null
      ? transferredBytes/totalBytes : rawProgress;
  final projectedStatus = _packageProjectedStatus(
    packageStatus,
    transfer.holdReason,
    rawProgress,
  );

  final parallelParent = transfer.task is ParallelDownloadTask;
  final configuredConnections = parallelParent
      ? (transfer.task as ParallelDownloadTask).chunks
      : 1;
  final activeConnections = parallelParent
      ? null
      : (projectedStatus == DownloadTransportStatus.running ? 1 : 0);

  return DownloadTransportSnapshot(
    taskId: transfer.taskId,
    status: projectedStatus,
    progress: progress,
    transferredBytes: transferredBytes,
    totalBytes: totalBytes,
    reportedPausedMetrics: projectedStatus == DownloadTransportStatus.paused &&
            totalBytes == null && transferredBytes == null &&
            reportedPausedMetrics != null &&
            reportedPausedMetrics.progress == rawProgress &&
            reportedPausedMetrics.totalBytes == transfer.expectedFileSize
        ? reportedPausedMetrics : null,
    // background_downloader derives ParallelDownloadTask parent speed from
    // aggregate child-progress jumps. Those callbacks can arrive in bursts and
    // report impossible transient rates (for example 200+ MB/s) followed by 0.
    // iOS uses read-only native child throughput for parallel presentation.
    networkSpeedMBps: parallelParent && (isIOS ?? Platform.isIOS)
        ? -1
        : transfer.networkSpeed,
    timeRemaining: parallelParent && (isIOS ?? Platform.isIOS)
        ? Duration.zero
        : transfer.timeRemainingNotifier.value,
    configuredConnections: configuredConnections,
    activeConnections: activeConnections,
    failureCategory: _failureCategory(transfer.status, exception, progress: progress),
    failureMessage: exception?.toString(),
  );
}

DownloadTransportStatus _packageProjectedStatus(
  TaskStatus packageStatus,
  TransferHoldReason holdReason,
  double progress,
) {
  // On iOS, background_downloader 9.6.2 can keep a ParallelDownloadTask
  // parent enqueued while multiple child chunks are already transferring.
  // A real parent progress update is authoritative evidence that transport is
  // active. Promote presentation only; user-paused state is still fenced by
  // DownloadManagerV2 and raw package pause/resume semantics stay untouched.
  if (packageStatus == TaskStatus.enqueued &&
      progress > 0 &&
      progress < 1 &&
      holdReason == TransferHoldReason.none) {
    return DownloadTransportStatus.running;
  }
  return transportStatusFromPackage(packageStatus, holdReason);
}

/// Normalizes package status into the package-neutral V2 state model.
///
/// Kept public so the adapter contract can be regression-tested directly;
/// application code should consume [DownloadTransportSnapshot] instead.
DownloadTransportStatus transportStatusFromPackage(
  TaskStatus status,
  TransferHoldReason holdReason,
) {
  if (holdReason != TransferHoldReason.none && status.isNotFinalState) {
    return DownloadTransportStatus.held;
  }

  return switch (status) {
    TaskStatus.enqueued => DownloadTransportStatus.queued,
    TaskStatus.running => DownloadTransportStatus.running,
    TaskStatus.complete => DownloadTransportStatus.complete,
    TaskStatus.notFound => DownloadTransportStatus.failed,
    TaskStatus.failed => DownloadTransportStatus.failed,
    TaskStatus.canceled => DownloadTransportStatus.canceled,
    TaskStatus.waitingToRetry => DownloadTransportStatus.held,
    TaskStatus.paused => DownloadTransportStatus.paused,
  };
}

DownloadFailureCategory? _failureCategory(
  TaskStatus status,
  TaskException? exception, {
  double? progress,
}) {
  if (status == TaskStatus.notFound)
    return DownloadFailureCategory.sourceExpired;
  if (status != TaskStatus.failed) {
    return null;
  }

  return switch (exception) {
    TaskHttpException(httpResponseCode: 401 || 403) =>
      DownloadFailureCategory.sourceExpired,
    TaskFileSystemException() => DownloadFailureCategory.filesystem,
    // Android's existing bridge does not serialize a separate native
    // retained-checkpoint subtype. Its narrowly scoped marker is advisory,
    // never the authority to use a saved native row; verify it on Retry.
    TaskResumeException(:final description)
      when (progress ?? 0) > 0 ||
          description.startsWith('Android range checkpoint: ') ||
          description.startsWith('Desktop range checkpoint: ') =>
        DownloadFailureCategory.retainedCheckpoint,
    TaskConnectionException() ||
    TaskResumeException() ||
    TaskUrlException() ||
    TaskHttpException() => DownloadFailureCategory.transport,
    TaskException() => DownloadFailureCategory.unknown,
    null => DownloadFailureCategory.transport,
  };
}
