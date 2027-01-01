import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../platform/platform_capabilities.dart';
import '../../storage/application_support.dart';
import '../download_v2/download_transport_v2.dart';
import '../download_v2/download_v2_models.dart';
import '../download_v2/manga_chapter_manifest_v2.dart';
import '../download_v2/manga_chapter_transport_v2.dart';
import 'gopeed_client.dart';
import 'gopeed_models.dart';

/// The app's startup already resolved this container before building its
/// download provider. Reuse that session path; standalone gateways retain
/// their ordinary fresh path-provider lookup and custom resolver.
Future<String> appGopeedStorageDirectory() async {
  final support = await localApplicationSupport();
  return p.join(support.path, 'gopeed');
}

typedef ActiveTaskCountCallback = void Function(int count, double bytesPerSec);

/// [BackgroundDownloaderGateway] and [MangaChapterGatewayV2] backed by
/// embedded `libgopeed` via [GopeedClient].
///
/// Each video episode maps 1:1 to a single Gopeed HTTP `WriteAt` task (no part
/// files or assembly coordinator needed), storing the AnimeWitcher V2 task ID
/// in `req.labels['aw_task_id']` for lossless recovery on [rehydrate].
final class GopeedDownloadGateway
    implements BackgroundDownloaderGateway, MangaChapterGatewayV2 {
  GopeedDownloadGateway({
    required this.client,
    Future<String> Function()? storageDirProvider,
    Future<String> Function(String path)? destinationPathResolver,
    this.onActiveTaskCountChanged,
    this.statusPollThrottle = const Duration(milliseconds: 300),
    this.maxRunning = 32,
    this.refreshInterval = 350,
    this.storage = 'bolt',
    this.autoStartEngine = true,
    this.ownsClient = false,
    this._capabilities,
  }) : _storageDirProvider = storageDirProvider ?? _defaultStorageDirProvider,
       _destinationPathResolver =
           destinationPathResolver ?? _defaultDestinationPathResolver;

  final GopeedClient client;
  final Future<String> Function() _storageDirProvider;
  final Future<String> Function(String path) _destinationPathResolver;
  final ActiveTaskCountCallback? onActiveTaskCountChanged;
  final Duration statusPollThrottle;
  final int maxRunning;
  final int refreshInterval;
  final String storage;
  final bool autoStartEngine;
  final bool ownsClient;
  final PlatformCapabilities? _capabilities;

  final Map<String, String> _awToGopeed = <String, String>{};
  final Map<String, String> _gopeedToAw = <String, String>{};
  final Map<String, _GopeedDownloadTransportHandle> _handles =
      <String, _GopeedDownloadTransportHandle>{};
  final Map<String, MangaChapterTransportHandleV2> _mangaHandles =
      <String, MangaChapterTransportHandleV2>{};
  final Map<String, List<GopeedTaskEvent>> _pendingEarlyEvents =
      <String, List<GopeedTaskEvent>>{};
  static const int _maxPendingEarlyEventTasks = 64;
  int _pendingTaskCreates = 0;

  @visibleForTesting
  int get debugPendingEarlyEventCount => _pendingEarlyEvents.values.fold(
    0,
    (count, events) => count + events.length,
  );

  StreamSubscription<GopeedTaskEvent>? _eventSub;
  Future<void>? _initialization;
  int _lastActiveCount = -1;
  double _lastBytesPerSec = -1;
  DateTime? _lastActiveNotifyAt;
  bool _activeSummaryMembershipDirty = true;
  List<_GopeedDownloadTransportHandle>? _activeSummaryHandles;
  int _debugActiveSummaryHandleVisits = 0;

  @visibleForTesting
  int get debugActiveSummaryHandleVisits => _debugActiveSummaryHandleVisits;

  bool _disposed = false;

  bool get _isSupportedPlatform {
    final caps = _capabilities ?? PlatformCapabilities.current;
    return caps.supportsBackgroundDownloads;
  }

  static Future<String> _defaultStorageDirProvider() async {
    final supportDir = await getApplicationSupportDirectory();
    return p.join(supportDir.path, 'gopeed');
  }

  static Future<String> _defaultDestinationPathResolver(String rawPath) async {
    if (p.isAbsolute(rawPath)) return rawPath;
    final documents = await getApplicationDocumentsDirectory();
    return p.join(documents.path, rawPath);
  }

  @override
  Future<void> initialize() {
    if (_disposed || !_isSupportedPlatform) return Future<void>.value();
    final existing = _initialization;
    if (existing != null) return existing;
    final attempt = _initializeOnce();
    _initialization = attempt;
    unawaited(
      attempt.catchError((Object _, StackTrace _) {
        if (identical(_initialization, attempt)) {
          _initialization = null;
        }
      }),
    );
    return attempt;
  }

  Future<void> _initializeOnce() async {
    _eventSub ??= client.events.listen(_handleTaskEvent);
    if (autoStartEngine && !client.isStarted) {
      final storageDir = storage == 'bolt' ? await _storageDirProvider() : '';
      await client.startWithDefaults(
        storageDir: storageDir,
        storage: storage,
        refreshInterval: refreshInterval,
      );
    }
    if (client.isStarted && maxRunning > 0) {
      try {
        await client.putConfig(<String, dynamic>{'maxRunning': maxRunning});
      } catch (_) {
        // Keep engine usable even if custom mock/config omits maxRunning.
      }
    }
  }

  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) =>
      _startTask(spec);

  Future<DownloadTransportHandle> _startTask(
    DownloadTaskSpecV2 spec, {
    Map<String, String>? extraLabels,
  }) async {
    if (!_isSupportedPlatform) {
      return _UnsupportedDownloadTransportHandle(spec.taskId);
    }
    await initialize();

    // Remove any obsolete task mapped to the same AW task identity first.
    final oldGopeedId = _awToGopeed[spec.taskId];
    if (oldGopeedId != null) {
      _unregisterTask(spec.taskId, oldGopeedId);
      await client.deleteTask(oldGopeedId, force: true);
    }

    final absDestination = await _destinationPathResolver(spec.destinationPath);
    final dir = p.dirname(absDestination);
    final fileName = p.basename(absDestination);
    await Directory(dir).create(recursive: true);

    // Gopeed's prepareTask calls UniqueName() and auto-renames on collision
    // (e.g. `episode (1).mp4`). Delete stale files on fresh starts so the task
    // writes directly to the exact requested destination path.
    final existingFile = File(absDestination);
    if (await existingFile.exists()) {
      await existingFile.delete();
    }

    final configuredConnections = math.max(1, spec.parallelChunks);
    final displayName = stripLogicalDownloadHashSuffix(fileName);
    final labels = <String, String>{
      kGopeedAwTaskIdLabel: spec.taskId,
      if (displayName.isNotEmpty) kGopeedAwDisplayNameLabel: displayName,
      ...?extraLabels,
    };
    // The native engine assigns a fresh ID and can publish start/done
    // before its create response gets back to Dart. Only during that
    // window can an unmapped ID belong to a handle we will register.
    _pendingTaskCreates++;
    try {
      final gopeedTaskId = await client.createTask(
        url: spec.url,
        path: dir,
        name: fileName,
        headers: spec.headers,
        labels: labels,
        connections: configuredConnections,
        skipAutoCategorize: true,
        size: spec.expectedBytes,
      );

      final handle = _registerHandle(
        awTaskId: spec.taskId,
        gopeedTaskId: gopeedTaskId,
        configuredConnections: configuredConnections,
        initialSnapshot: DownloadTransportSnapshot(
          taskId: spec.taskId,
          status: DownloadTransportStatus.queued,
          progress: 0,
          totalBytes: spec.expectedBytes,
          configuredConnections: configuredConnections,
          activeConnections: 0,
        ),
      );

      _replayEarlyEvents(gopeedTaskId, handle);
      _notifyActiveTaskCount(force: true);
      return handle;
    } finally {
      _pendingTaskCreates--;
      // Overlapping creates may finish out of order. Keep their early
      // events until each can replay its own ID. Unresolved events cannot
      // belong to a later create (fresh IDs) or be replayed by rehydrate.
      if (_pendingTaskCreates == 0) _pendingEarlyEvents.clear();
    }
  }

  @override
  Future<DownloadTransportHandle?> attach(String taskId) async {
    if (!_isSupportedPlatform) return null;
    await initialize();

    final cached = _handles[taskId];
    if (cached != null) return cached;

    final mappedGopeedId = _awToGopeed[taskId];
    if (mappedGopeedId != null) {
      final task = await client.getTask(mappedGopeedId);
      if (task != null) {
        return _recoverHandleFromTask(task);
      }
      _unregisterTask(taskId, mappedGopeedId);
      return null;
    }

    final tasks = await client.listTasks();
    for (final task in tasks) {
      final awId = task.awTaskId;
      if (awId == null) continue;
      if (awId == taskId) {
        return _recoverHandleFromTask(task);
      }
    }
    return null;
  }

  @override
  Future<List<DownloadTransportHandle>> rehydrate() async {
    if (!_isSupportedPlatform) return const <DownloadTransportHandle>[];
    await initialize();

    final tasks = await client.listTasks();
    final recovered = <DownloadTransportHandle>[];
    for (final task in tasks) {
      final awId = task.awTaskId;
      if (awId == null) continue;
      final handle = await _recoverHandleFromTask(task);
      recovered.add(handle);
    }
    _notifyActiveTaskCount(force: true);
    return recovered;
  }

  @override
  Future<void> removeTracking(String taskId) async {
    if (!_isSupportedPlatform) return;
    await initialize();

    final gopeedId = _awToGopeed[taskId];
    if (gopeedId != null) {
      _unregisterTask(taskId, gopeedId);
      // Keep finished files on disk; explicit cancel() passes force: true.
      await client.deleteTask(gopeedId, force: false);
    } else {
      final tasks = await client.listTasks();
      for (final task in tasks) {
        if (task.awTaskId == taskId) {
          await client.deleteTask(task.id, force: false);
        }
      }
    }
    _notifyActiveTaskCount(force: true);
  }

  @override
  Future<DownloadTransportHandle> startMangaChapter(
    MangaChapterTransportSpecV2 spec,
  ) async {
    if (!_isSupportedPlatform) {
      return _UnsupportedDownloadTransportHandle(spec.taskId);
    }
    await initialize();

    final groupName = _deriveMangaGroupName(spec.destinationDirectory);
    final groupTotal = spec.pages.length;
    final transport = MangaChapterTransportV2(
      startPage: (page) => _startMangaPageTask(
        page,
        groupId: spec.taskId,
        groupName: groupName,
        groupTotal: groupTotal,
      ),
      // Gopeed runs in-process under a single BGContinuedProcessingTask card
      // per chapter on iOS 26+. Keep Dart slot concurrency instead of dumping
      // every page into Gopeed at once (which was only needed for URLSession).
      startAllPagesImmediately: false,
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
    if (!_isSupportedPlatform) return null;
    await initialize();

    final cached = _mangaHandles[parentTaskId];
    if (cached != null) return cached;

    final tasks = await client.listTasks();
    final prefix = '${parentTaskId}_p';
    final children = <DownloadTransportHandle>[];
    final matched = tasks
        .where((task) {
          final awId = task.awTaskId;
          return awId != null &&
              awId.startsWith(prefix) &&
              _hasPositivePageSuffix(awId, prefix.length);
        })
        .toList(growable: false)
      ..sort((a, b) => (a.awTaskId ?? '').compareTo(b.awTaskId ?? ''));

    for (final task in matched) {
      children.add(await _recoverHandleFromTask(task));
    }
    if (children.isEmpty) return null;

    final handle = _RecoveredGopeedMangaChapterHandle(
      parentTaskId: parentTaskId,
      children: children,
      configuredConnections: math.max(1, configuredConnections),
    );
    _mangaHandles[parentTaskId] = handle;
    return handle;
  }

  Future<DownloadTransportHandle> _startMangaPageTask(
    MangaChapterPageTaskV2 page, {
    required String groupId,
    required String groupName,
    required int groupTotal,
  }) async {
    final existing = await attach(page.taskId);
    if (existing != null) {
      final status = existing.current.status;
      if (status == DownloadTransportStatus.complete) {
        final file = File(page.destinationPath);
        final valid =
            await isMangaPageImageV2(file) &&
            (page.expectedDigest == null ||
                await MangaChapterManifestV2.pageDigest(file) ==
                    page.expectedDigest);
        if (valid) return existing;
        await removeTracking(page.taskId);
      } else if (status == DownloadTransportStatus.paused) {
        final resumed = await existing.resume();
        if (resumed) return existing;
        await existing.cancel();
        await removeTracking(page.taskId);
      } else if (status == DownloadTransportStatus.failed ||
          status == DownloadTransportStatus.canceled ||
          status == DownloadTransportStatus.missing) {
        await removeTracking(page.taskId);
      } else {
        return existing;
      }
    }

    return _startTask(
      DownloadTaskSpecV2(
        taskId: page.taskId,
        url: page.url,
        destinationPath: page.destinationPath,
        headers: page.headers,
        allowPause: true,
        retries: page.retries,
        parallelChunks: 1,
      ),
      extraLabels: <String, String>{
        kGopeedAwGroupIdLabel: groupId,
        kGopeedAwGroupNameLabel: groupName,
        if (groupTotal > 0) kGopeedAwGroupTotalLabel: '$groupTotal',
      },
    );
  }

  static String _deriveMangaGroupName(String destinationDirectory) {
    final normalized = p.normalize(destinationDirectory);
    final chapter = stripLogicalDownloadHashSuffix(p.basename(normalized));
    final parent = p.basename(p.dirname(normalized)).trim();
    if (parent.isNotEmpty &&
        parent != '.' &&
        parent != '/' &&
        parent.toLowerCase() != 'manga' &&
        chapter.isNotEmpty &&
        chapter != '.' &&
        chapter != '/') {
      return '$parent • $chapter';
    }
    if (chapter.isNotEmpty && chapter != '.' && chapter != '/') {
      return chapter;
    }
    return 'Chapter';
  }

  Future<_GopeedDownloadTransportHandle> _recoverHandleFromTask(
    GopeedTask task,
  ) async {
    final awTaskId = task.awTaskId!;
    final existing = _handles[awTaskId];
    if (existing != null && existing.gopeedTaskId == task.id) {
      return existing;
    }

    GopeedTaskRuntimeStatus? runtimeStatus;
    if (!task.status.isTerminal) {
      try {
        runtimeStatus = await client.getTaskStatus(
          task.id,
          includeFiles: false,
        );
      } catch (_) {
        runtimeStatus = null;
      }
    }

    final snapshot = _snapshotFromTask(
      awTaskId: awTaskId,
      task: task,
      runtimeStatus: runtimeStatus,
    );
    return _registerHandle(
      awTaskId: awTaskId,
      gopeedTaskId: task.id,
      configuredConnections: math.max(1, task.connections),
      initialSnapshot: snapshot,
    );
  }

  _GopeedDownloadTransportHandle _registerHandle({
    required String awTaskId,
    required String gopeedTaskId,
    required int configuredConnections,
    required DownloadTransportSnapshot initialSnapshot,
  }) {
    final previous = _handles.remove(awTaskId);
    if (previous != null && previous.gopeedTaskId != gopeedTaskId) {
      _gopeedToAw.remove(previous.gopeedTaskId);
      unawaited(previous.dispose());
    }

    final handle = _GopeedDownloadTransportHandle(
      gateway: this,
      taskId: awTaskId,
      gopeedTaskId: gopeedTaskId,
      configuredConnections: configuredConnections,
      initialSnapshot: initialSnapshot,
      statusPollThrottle: statusPollThrottle,
    );
    _awToGopeed[awTaskId] = gopeedTaskId;
    _gopeedToAw[gopeedTaskId] = awTaskId;
    _handles[awTaskId] = handle;
    _invalidateActiveSummaryMembership();
    return handle;
  }

  void _unregisterTask(String awTaskId, String gopeedTaskId) {
    _awToGopeed.remove(awTaskId);
    _gopeedToAw.remove(gopeedTaskId);
    final handle = _handles.remove(awTaskId);
    if (handle != null) {
      _invalidateActiveSummaryMembership();
      handle.disposeTimers();
    }
  }

  void _handleTaskEvent(GopeedTaskEvent event) {
    final awTaskId = _gopeedToAw[event.taskId];
    if (awTaskId == null) {
      // Unknown IDs outside an actual create window have no consumer.
      // In particular, don't keep progress for an untracked native task
      // or late events from removed tasks for the entire gateway lifetime.
      if (_pendingTaskCreates == 0 || _disposed) return;
      // Buffer events arriving before createTask's response returns the ID.
      if (_pendingEarlyEvents.length >= _maxPendingEarlyEventTasks &&
          !_pendingEarlyEvents.containsKey(event.taskId)) {
        _pendingEarlyEvents.remove(_pendingEarlyEvents.keys.first);
      }
      _pendingEarlyEvents
          .putIfAbsent(event.taskId, () => <GopeedTaskEvent>[])
          .add(event);
      return;
    }
    final handle = _handles[awTaskId];
    if (handle == null) return;
    handle.onGopeedEvent(event);
  }

  void _replayEarlyEvents(
    String gopeedTaskId,
    _GopeedDownloadTransportHandle handle,
  ) {
    final buffered = _pendingEarlyEvents.remove(gopeedTaskId);
    if (buffered == null || buffered.isEmpty) return;
    for (final event in buffered) {
      handle.onGopeedEvent(event);
    }
  }

  void _invalidateActiveSummaryMembership() {
    _activeSummaryMembershipDirty = true;
    _activeSummaryHandles = null;
  }

  void _notifyActiveTaskCount({bool force = false}) {
    final callback = onActiveTaskCountChanged;
    if (callback == null) return;

    // A steady sample cannot change the active count if neither the handle
    // set nor the statuses that contribute to it have changed. Inside the
    // existing summary throttle there is no consumer for an updated speed.
    // In particular, don't scan every archived page on each native progress
    // callback just to discard the summary. Dirty or forced transitions
    // still sample the whole set, even inside the throttle.
    final last = _lastActiveNotifyAt;
    if (!force &&
        !_activeSummaryMembershipDirty &&
        last != null &&
        clock.now().difference(last) < const Duration(milliseconds: 500)) {
      return;
    }

    // Keep only a small active minority of an archive-rich inventory.
    // Rebuild in the original map order on a dirty scan, preserving both
    // membership and floating-point summation order. Forced observations
    // still scan the whole map; a clean accepted sample needs only the
    // current snapshots of the same running/queued handles.
    final rebuild = _activeSummaryMembershipDirty;
    final maxCachedHandles = _handles.length ~/ 2;
    var collected = rebuild && !_disposed && _handles.length >= 64
        ? <_GopeedDownloadTransportHandle>[]
        : null;
    final Iterable<_GopeedDownloadTransportHandle> handles = !force && !rebuild
        ? _activeSummaryHandles ?? _handles.values
        : _handles.values;
    var activeCount = 0;
    var totalBytesPerSec = 0.0;
    for (final handle in handles) {
      assert(() {
        _debugActiveSummaryHandleVisits++;
        return true;
      }());
      final snapshot = handle.current;
      if (_countsAsActiveSummary(snapshot.status)) {
        activeCount++;
        if (collected != null) {
          if (activeCount <= maxCachedHandles) {
            collected.add(handle);
          } else {
            // Dense active sets don't benefit from a second inventory.
            collected = null;
          }
        }
        if (snapshot.status == DownloadTransportStatus.running &&
            snapshot.networkSpeedMBps > 0) {
          totalBytesPerSec += snapshot.networkSpeedMBps * 1024 * 1024;
        }
      }
    }

    if (rebuild) _activeSummaryHandles = collected;
    _activeSummaryMembershipDirty = false;
    final now = clock.now();
    final countChanged = activeCount != _lastActiveCount;
    final throttleElapsed =
        _lastActiveNotifyAt == null ||
        now.difference(_lastActiveNotifyAt!) >= const Duration(milliseconds: 500);
    if (!force && !countChanged && !throttleElapsed) return;
    if (!force &&
        !countChanged &&
        activeCount == 0 &&
        _lastBytesPerSec == 0.0) {
      return;
    }

    _lastActiveCount = activeCount;
    _lastBytesPerSec = totalBytesPerSec;
    _lastActiveNotifyAt = now;
    callback(activeCount, totalBytesPerSec);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _activeSummaryHandles = null;
    await _eventSub?.cancel();
    _eventSub = null;
    for (final handle in _handles.values) {
      await handle.dispose();
    }
    _handles.clear();
    _invalidateActiveSummaryMembership();
    _awToGopeed.clear();
    _gopeedToAw.clear();
    _pendingEarlyEvents.clear();
    for (final handle in _mangaHandles.values) {
      await handle.dispose();
    }
    _mangaHandles.clear();
    onActiveTaskCountChanged?.call(0, 0);
    if (ownsClient) {
      await client.dispose();
    }
  }

  static bool _hasPositivePageSuffix(String id, int start) {
    if (id.length - start < 4) return false;
    for (var index = start; index < id.length; index++) {
      final digit = id.codeUnitAt(index) - 0x30;
      if (digit < 0 || digit > 9) return false;
    }
    return (int.tryParse(id.substring(start)) ?? 0) > 0;
  }

  static DownloadTransportSnapshot _snapshotFromTask({
    required String awTaskId,
    required GopeedTask task,
    GopeedTaskRuntimeStatus? runtimeStatus,
  }) {
    final effectiveStatus = runtimeStatus?.status ?? task.status;
    final downloaded = runtimeStatus?.downloaded ?? task.progress.downloaded;
    final total =
        (runtimeStatus != null && runtimeStatus.total > 0)
            ? runtimeStatus.total
            : task.totalSize;
    final speedBytes = runtimeStatus?.speed ?? task.progress.speed;
    final configuredConnections = math.max(1, task.connections);

    final mappedStatus = _mapStatus(effectiveStatus);
    final progress = _computeProgress(
      status: mappedStatus,
      downloaded: downloaded,
      total: total,
    );
    final failureCategory = mappedStatus == DownloadTransportStatus.failed
        ? (isGopeedSourceExpiredFailure(
                code: task.error?.code,
                detail: task.error?.detail,
              )
              ? DownloadFailureCategory.sourceExpired
              : DownloadFailureCategory.transport)
        : null;
    final failureMessage = mappedStatus == DownloadTransportStatus.failed
        ? (task.error?.detail.isNotEmpty == true
              ? task.error!.detail
              : task.error?.code)
        : null;

    return DownloadTransportSnapshot(
      taskId: awTaskId,
      status: mappedStatus,
      progress: progress,
      transferredBytes: downloaded > 0 || mappedStatus == DownloadTransportStatus.complete
          ? downloaded
          : null,
      totalBytes: total > 0 ? total : null,
      networkSpeedMBps: speedBytes > 0 ? speedBytes / (1024 * 1024) : -1,
      timeRemaining: _computeEta(
        speedBytes: speedBytes,
        downloaded: downloaded,
        total: total,
      ),
      configuredConnections: configuredConnections,
      activeConnections:
          mappedStatus == DownloadTransportStatus.running
              ? configuredConnections
              : 0,
      failureCategory: failureCategory,
      failureMessage: failureMessage,
    );
  }
}

bool _countsAsActiveSummary(DownloadTransportStatus status) =>
    status == DownloadTransportStatus.running ||
    status == DownloadTransportStatus.queued;

DownloadTransportStatus _mapStatus(GopeedTaskStatus status) => switch (status) {
  GopeedTaskStatus.ready || GopeedTaskStatus.wait =>
    DownloadTransportStatus.queued,
  GopeedTaskStatus.running => DownloadTransportStatus.running,
  GopeedTaskStatus.pause => DownloadTransportStatus.paused,
  GopeedTaskStatus.done => DownloadTransportStatus.complete,
  GopeedTaskStatus.error => DownloadTransportStatus.failed,
};

double _computeProgress({
  required DownloadTransportStatus status,
  required int downloaded,
  required int total,
}) {
  if (status == DownloadTransportStatus.complete) return 1.0;
  if (total <= 0 || downloaded <= 0) return 0.0;
  return (downloaded / total).clamp(0.0, 1.0).toDouble();
}

Duration _computeEta({
  required int speedBytes,
  required int downloaded,
  required int total,
}) {
  if (speedBytes <= 0 || total <= downloaded) return Duration.zero;
  final seconds = ((total - downloaded) / speedBytes).ceil();
  return Duration(seconds: seconds < 0 ? 0 : seconds);
}

final class _GopeedDownloadTransportHandle
    implements
        DownloadTransportHandle,
        SelfSettlingParallelDownloadTransportHandleV2,
        PauseFencedDownloadTransportHandleV2,
        CompletingDownloadTransportHandleV2,
        SourceRenewingDownloadTransportHandleV2 {
  _GopeedDownloadTransportHandle({
    required this._gateway,
    required this.taskId,
    required this.gopeedTaskId,
    required this.configuredConnections,
    required DownloadTransportSnapshot initialSnapshot,
    required this.statusPollThrottle,
  }) : _current = initialSnapshot {
    if (initialSnapshot.isFinal) {
      _completionCompleter.complete();
    }
  }

  final GopeedDownloadGateway _gateway;
  @override
  final String taskId;
  final String gopeedTaskId;
  final int configuredConnections;
  final Duration statusPollThrottle;

  final StreamController<DownloadTransportSnapshot> _controller =
      StreamController<DownloadTransportSnapshot>.broadcast();
  Completer<void> _completionCompleter = Completer<void>();
  DownloadTransportSnapshot _current;

  bool _disposed = false;
  bool _canceling = false;
  bool _renewalInterrupted = false;
  bool _awaitingContinueAfterPatch = false;
  bool _pollInFlight = false;
  // Null means no trailing demand; true preserves a forced lifecycle poll.
  bool? _pendingPollForce;
  int _eventGeneration = 0;
  DateTime? _lastPollAt;
  Timer? _trailingPollTimer;

  @override
  DownloadTransportSnapshot get current => _current;

  @override
  Stream<DownloadTransportSnapshot> get snapshots => _controller.stream;

  @override
  Future<void> get completion => _completionCompleter.future;

  void _emit(DownloadTransportSnapshot next) {
    if (_disposed) return;
    final enteredRunning =
        _current.status != DownloadTransportStatus.running &&
        next.status == DownloadTransportStatus.running;
    if (_countsAsActiveSummary(_current.status) !=
        _countsAsActiveSummary(next.status)) {
      _gateway._invalidateActiveSummaryMembership();
    }
    _current = next;
    if (next.isFinal && !_completionCompleter.isCompleted) {
      _completionCompleter.complete();
    }
    if (!_controller.isClosed) {
      _controller.add(next);
    }
    _gateway._notifyActiveTaskCount(
      // A transition can start/stop native background work, but steady
      // progress only needs to refresh the shared notification and tray
      // summary at the gateway's throttled cadence. Task listeners above
      // still receive every snapshot.
      force:
          next.isFinal ||
          next.status == DownloadTransportStatus.paused ||
          enteredRunning,
    );
  }

  void _resetCompletionIfSettled() {
    if (_completionCompleter.isCompleted) {
      _completionCompleter = Completer<void>();
    }
  }

  void onGopeedEvent(GopeedTaskEvent event) {
    if (_disposed || _canceling) return;
    switch (event.type) {
      case GopeedTaskEventType.start:
        _eventGeneration++;
        _awaitingContinueAfterPatch = false;
        _resetCompletionIfSettled();
        _emit(
          DownloadTransportSnapshot(
            taskId: taskId,
            status: DownloadTransportStatus.running,
            progress: _current.progress,
            transferredBytes: _current.transferredBytes,
            totalBytes: _current.totalBytes,
            networkSpeedMBps: _current.networkSpeedMBps,
            timeRemaining: _current.timeRemaining,
            configuredConnections: configuredConnections,
            activeConnections: configuredConnections,
          ),
        );
        _scheduleStatusPoll(force: true);
      case GopeedTaskEventType.progress:
        // Gopeed emits `task.progress` after `PATCH` while status is still
        // `error`; ignore progress notifications while paused, awaiting
        // continue after a source renewal, or already terminal.
        if (_awaitingContinueAfterPatch ||
            _current.status == DownloadTransportStatus.paused ||
            _current.isFinal) {
          return;
        }
        _scheduleStatusPoll();
      case GopeedTaskEventType.pause:
        _eventGeneration++;
        _awaitingContinueAfterPatch = false;
        disposeTimers();
        _emit(
          DownloadTransportSnapshot(
            taskId: taskId,
            status: DownloadTransportStatus.paused,
            progress: _current.progress,
            transferredBytes: _current.transferredBytes,
            totalBytes: _current.totalBytes,
            configuredConnections: configuredConnections,
            activeConnections: 0,
          ),
        );
        _scheduleStatusPoll(force: true);
      case GopeedTaskEventType.done:
        final generation = ++_eventGeneration;
        _awaitingContinueAfterPatch = false;
        disposeTimers();
        unawaited(_handleDoneEvent(generation));
      case GopeedTaskEventType.error:
        final generation = ++_eventGeneration;
        _awaitingContinueAfterPatch = false;
        disposeTimers();
        unawaited(_handleErrorEvent(event.error, generation: generation));
      case GopeedTaskEventType.delete:
        _eventGeneration++;
        _awaitingContinueAfterPatch = false;
        disposeTimers();
        _gateway._unregisterTask(taskId, gopeedTaskId);
        _emit(
          DownloadTransportSnapshot(
            taskId: taskId,
            status: DownloadTransportStatus.canceled,
            progress: _current.progress,
            transferredBytes: _current.transferredBytes,
            totalBytes: _current.totalBytes,
            configuredConnections: configuredConnections,
            activeConnections: 0,
          ),
        );
    }
  }

  Future<void> _handleDoneEvent(int generation) async {
    int? downloaded = _current.transferredBytes;
    int? total = _current.totalBytes;
    try {
      final status = await _gateway.client.getTaskStatus(
        gopeedTaskId,
        includeFiles: false,
      );
      if (status != null) {
        if (status.total > 0) total = status.total;
        if (status.downloaded > 0) {
          downloaded = status.downloaded;
        } else if (total != null && total > 0) {
          downloaded = total;
        }
      }
    } catch (_) {
      // Complete event is authoritative even if status lookup fails after race.
    }
    if (_disposed || _canceling || generation != _eventGeneration) return;
    _emit(
      DownloadTransportSnapshot(
        taskId: taskId,
        status: DownloadTransportStatus.complete,
        progress: 1.0,
        transferredBytes: downloaded ?? total,
        totalBytes: total ?? downloaded,
        configuredConnections: configuredConnections,
        activeConnections: 0,
      ),
    );
  }

  Future<void> _handleErrorEvent(
    String? eventError, {
    required int generation,
  }) async {
    String? code;
    String? detail = eventError;
    if (detail == null || detail.isEmpty) {
      try {
        final task = await _gateway.client.getTask(gopeedTaskId);
        code = task?.error?.code;
        detail = task?.error?.detail;
      } catch (_) {
        // Fall through with unknown transport error.
      }
    } else if (!isGopeedSourceExpiredFailure(detail: detail)) {
      try {
        final task = await _gateway.client.getTask(gopeedTaskId);
        code = task?.error?.code;
        if ((task?.error?.detail ?? '').isNotEmpty) {
          detail = task!.error!.detail;
        }
      } catch (_) {
        // Keep original event error text.
      }
    }
    if (_disposed || _canceling || generation != _eventGeneration) return;
    final category = isGopeedSourceExpiredFailure(code: code, detail: detail)
        ? DownloadFailureCategory.sourceExpired
        : DownloadFailureCategory.transport;
    final message = (detail != null && detail.isNotEmpty)
        ? detail
        : (code != null && code.isNotEmpty ? code : 'Download failed');
    _emit(
      DownloadTransportSnapshot(
        taskId: taskId,
        status: DownloadTransportStatus.failed,
        progress: _current.progress,
        transferredBytes: _current.transferredBytes,
        totalBytes: _current.totalBytes,
        configuredConnections: configuredConnections,
        activeConnections: 0,
        failureCategory: category,
        failureMessage: message,
      ),
    );
  }

  void _scheduleStatusPoll({bool force = false}) {
    if (_disposed || _canceling) return;
    if (_pollInFlight) {
      // A native status read can take longer than the throttle. Merge the
      // demand until it completes instead of repeatedly arming timers that
      // cannot issue another read while it is in flight.
      _pendingPollForce = force || (_pendingPollForce ?? false);
      return;
    }
    final now = clock.now();
    if (!force && _lastPollAt != null) {
      final elapsed = now.difference(_lastPollAt!);
      if (elapsed < statusPollThrottle) {
        _trailingPollTimer ??= Timer(statusPollThrottle - elapsed, () {
          _trailingPollTimer = null;
          _scheduleStatusPoll(force: true);
        });
        return;
      }
    }
    // This fresh read also satisfies a poll already waiting for its throttle.
    _trailingPollTimer?.cancel();
    _trailingPollTimer = null;
    _pollInFlight = true;
    _lastPollAt = now;
    unawaited(_pollStatus(_eventGeneration));
  }

  Future<void> _pollStatus(int generation) async {
    try {
      final runtime = await _gateway.client.getTaskStatus(
        gopeedTaskId,
        includeFiles: false,
      );
      if (_disposed ||
          _canceling ||
          generation != _eventGeneration ||
          runtime == null) {
        return;
      }
      // Don't overwrite terminal states already emitted from events/commands,
      // and never surface the pre-PATCH error while waiting for continue().
      if (_awaitingContinueAfterPatch &&
          runtime.status == GopeedTaskStatus.error) {
        return;
      }
      if (_current.isFinal && !runtime.status.isActive) return;

      final mapped = _mapStatus(runtime.status);
      final total = runtime.total > 0 ? runtime.total : (_current.totalBytes ?? 0);
      final downloaded = runtime.downloaded;
      if (mapped == DownloadTransportStatus.failed) {
        await _handleErrorEvent(null, generation: generation);
        return;
      }
      _emit(
        DownloadTransportSnapshot(
          taskId: taskId,
          status: mapped,
          progress: _computeProgress(
            status: mapped,
            downloaded: downloaded,
            total: total,
          ),
          transferredBytes:
              downloaded > 0 || mapped == DownloadTransportStatus.complete
                  ? downloaded
                  : _current.transferredBytes,
          totalBytes: total > 0 ? total : _current.totalBytes,
          networkSpeedMBps:
              runtime.speed > 0 ? runtime.speed / (1024 * 1024) : -1,
          timeRemaining: _computeEta(
            speedBytes: runtime.speed,
            downloaded: downloaded,
            total: total,
          ),
          configuredConnections: configuredConnections,
          activeConnections:
              mapped == DownloadTransportStatus.running
                  ? configuredConnections
                  : 0,
        ),
      );
    } catch (_) {
      // Transient status polling errors must never kill the download handle.
    } finally {
      _pollInFlight = false;
      final pendingForce = _pendingPollForce;
      _pendingPollForce = null;
      if (pendingForce != null) _scheduleStatusPoll(force: pendingForce);
    }
  }

  @override
  Future<bool> pause() async {
    if (_disposed || _canceling || _current.isFinal) return false;
    _eventGeneration++;
    _renewalInterrupted = true;
    _awaitingContinueAfterPatch = false;
    disposeTimers();
    try {
      await _gateway.client.pauseTask(gopeedTaskId);
      _emit(
        DownloadTransportSnapshot(
          taskId: taskId,
          status: DownloadTransportStatus.paused,
          progress: _current.progress,
          transferredBytes: _current.transferredBytes,
          totalBytes: _current.totalBytes,
          configuredConnections: configuredConnections,
          activeConnections: 0,
        ),
      );
      return true;
    } on GopeedApiException catch (error) {
      if (error.isTaskNotFound) return false;
      rethrow;
    }
  }

  @override
  Future<bool> resume() async {
    if (_disposed || _canceling) return false;
    if (_current.status == DownloadTransportStatus.complete ||
        _current.status == DownloadTransportStatus.canceled) {
      return false;
    }
    _eventGeneration++;
    _renewalInterrupted = false;
    disposeTimers();
    try {
      await _gateway.client.continueTask(gopeedTaskId);
      _awaitingContinueAfterPatch = false;
      _resetCompletionIfSettled();
      _emit(
        DownloadTransportSnapshot(
          taskId: taskId,
          status: DownloadTransportStatus.running,
          progress: _current.progress,
          transferredBytes: _current.transferredBytes,
          totalBytes: _current.totalBytes,
          configuredConnections: configuredConnections,
          activeConnections: configuredConnections,
        ),
      );
      _scheduleStatusPoll(force: true);
      return true;
    } on GopeedApiException catch (error) {
      if (error.isTaskNotFound) return false;
      rethrow;
    }
  }

  @override
  Future<bool> cancel() async {
    if (_disposed) return false;
    if (_canceling) return true;
    _eventGeneration++;
    _canceling = true;
    _renewalInterrupted = true;
    _awaitingContinueAfterPatch = false;
    disposeTimers();
    try {
      await _gateway.client.deleteTask(gopeedTaskId, force: true);
      _gateway._unregisterTask(taskId, gopeedTaskId);
      _emit(
        DownloadTransportSnapshot(
          taskId: taskId,
          status: DownloadTransportStatus.canceled,
          progress: _current.progress,
          transferredBytes: _current.transferredBytes,
          totalBytes: _current.totalBytes,
          configuredConnections: configuredConnections,
          activeConnections: 0,
        ),
      );
      return true;
    } catch (_) {
      _canceling = false;
      rethrow;
    }
  }

  @override
  void interruptSourceRenewal() {
    _renewalInterrupted = true;
  }

  @override
  Future<bool> replaceSource({
    required String url,
    required Map<String, String> headers,
    int? expectedBytes,
  }) async {
    if (_disposed || _canceling) return false;
    _eventGeneration++;
    _renewalInterrupted = false;
    _awaitingContinueAfterPatch = true;
    disposeTimers();
    try {
      await _gateway.client.patchTask(
        gopeedTaskId,
        url: url,
        headers: headers,
        size: expectedBytes,
      );
      if (_disposed || _canceling || _renewalInterrupted) {
        _awaitingContinueAfterPatch = false;
        return false;
      }
      // Transition out of `failed` into `paused` so DownloadManagerV2 calls
      // `resume()` (`PUT /api/v1/tasks/{id}/continue`) in place and preserves
      // all already-downloaded byte ranges.
      _resetCompletionIfSettled();
      _emit(
        DownloadTransportSnapshot(
          taskId: taskId,
          status: DownloadTransportStatus.paused,
          progress: _current.progress,
          transferredBytes: _current.transferredBytes,
          totalBytes: expectedBytes ?? _current.totalBytes,
          configuredConnections: configuredConnections,
          activeConnections: 0,
        ),
      );
      return true;
    } on GopeedApiException catch (error) {
      _awaitingContinueAfterPatch = false;
      if (error.isTaskNotFound) return false;
      return false;
    }
  }

  void disposeTimers() {
    _trailingPollTimer?.cancel();
    _trailingPollTimer = null;
    _pendingPollForce = null;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    disposeTimers();
    if (!_completionCompleter.isCompleted) {
      _completionCompleter.complete();
    }
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

final class _RecoveredGopeedMangaChapterHandle
    implements MangaChapterTransportHandleV2 {
  _RecoveredGopeedMangaChapterHandle({
    required this.parentTaskId,
    required this.children,
    required this.configuredConnections,
  }) {
    for (final child in children) {
      _subscriptions.add(child.snapshots.listen((_) => _emitAggregate()));
    }
    _current = _aggregate();
  }

  final String parentTaskId;
  final List<DownloadTransportHandle> children;
  final int configuredConnections;
  final StreamController<DownloadTransportSnapshot> _controller =
      StreamController<DownloadTransportSnapshot>.broadcast();
  final List<StreamSubscription<DownloadTransportSnapshot>> _subscriptions =
      <StreamSubscription<DownloadTransportSnapshot>>[];
  late DownloadTransportSnapshot _current;

  @override
  bool get recoveryOnly => true;

  @override
  String get taskId => parentTaskId;

  @override
  DownloadTransportSnapshot get current => _current;

  @override
  Stream<DownloadTransportSnapshot> get snapshots => _controller.stream;

  void _emitAggregate() {
    _current = _aggregate();
    if (!_controller.isClosed) {
      _controller.add(_current);
    }
  }

  DownloadTransportSnapshot _aggregate() {
    var completed = 0;
    var active = 0;
    var paused = 0;
    var failed = 0;
    var canceled = 0;
    var speedMBpsSum = 0.0;
    var maxEta = Duration.zero;
    String? failureMessage;
    DownloadFailureCategory? failureCategory;

    for (final child in children) {
      final snap = child.current;
      switch (snap.status) {
        case DownloadTransportStatus.complete:
          completed++;
        case DownloadTransportStatus.running ||
            DownloadTransportStatus.queued ||
            DownloadTransportStatus.held:
          active++;
          if (snap.status == DownloadTransportStatus.running &&
              snap.networkSpeedMBps > 0) {
            speedMBpsSum += snap.networkSpeedMBps;
          }
          if (snap.timeRemaining > maxEta) {
            maxEta = snap.timeRemaining;
          }
        case DownloadTransportStatus.paused:
          paused++;
        case DownloadTransportStatus.failed:
          failed++;
          failureMessage ??= snap.failureMessage;
          failureCategory ??= snap.failureCategory;
        case DownloadTransportStatus.canceled:
          canceled++;
        case DownloadTransportStatus.missing:
          break;
      }
    }

    final status = completed == children.length
        ? DownloadTransportStatus.complete
        : active > 0
        ? DownloadTransportStatus.running
        : failed > 0
        ? DownloadTransportStatus.failed
        : paused > 0
        ? DownloadTransportStatus.paused
        : canceled > 0
        ? DownloadTransportStatus.canceled
        : DownloadTransportStatus.missing;

    return DownloadTransportSnapshot(
      taskId: parentTaskId,
      status: status,
      progress: children.isEmpty ? 0 : completed / children.length,
      completedPages: completed,
      totalPages: children.length,
      networkSpeedMBps: active == 0 ? 0 : (speedMBpsSum > 0 ? speedMBpsSum : -1),
      timeRemaining: active == 0 ? Duration.zero : maxEta,
      configuredConnections: configuredConnections,
      activeConnections: active,
      failureCategory: failureCategory,
      failureMessage: failureMessage,
    );
  }

  @override
  Future<bool> pause() async {
    var ok = true;
    for (final child in children) {
      if (!child.current.isFinal) {
        ok = await child.pause() && ok;
      }
    }
    _emitAggregate();
    return ok;
  }

  @override
  Future<bool> resume() async {
    var ok = true;
    for (final child in children) {
      if (child.current.status == DownloadTransportStatus.paused) {
        ok = await child.resume() && ok;
      }
    }
    _emitAggregate();
    return ok;
  }

  @override
  Future<bool> cancel() async {
    var ok = true;
    for (final child in children) {
      if (!child.current.isFinal) {
        ok = await child.cancel() && ok;
      }
    }
    _emitAggregate();
    return ok;
  }

  @override
  Future<void> dispose() async {
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

final class _UnsupportedDownloadTransportHandle
    implements DownloadTransportHandle {
  _UnsupportedDownloadTransportHandle(this.taskId)
    : _current = DownloadTransportSnapshot(
        taskId: taskId,
        status: DownloadTransportStatus.failed,
        progress: 0,
        activeConnections: 0,
        failureCategory: DownloadFailureCategory.transport,
        failureMessage: 'Background downloads are unsupported on this platform',
      );

  @override
  final String taskId;
  final DownloadTransportSnapshot _current;

  @override
  DownloadTransportSnapshot get current => _current;

  @override
  Stream<DownloadTransportSnapshot> get snapshots =>
      Stream<DownloadTransportSnapshot>.value(_current);

  @override
  Future<bool> pause() async => false;

  @override
  Future<bool> resume() async => false;

  @override
  Future<bool> cancel() async => true;
}
