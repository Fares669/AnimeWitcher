import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../domain/entity/manga.dart';
import '../../utils/manga_image_request_headers.dart';
import '../download_parallel.dart';
import 'download_session_summary_v2.dart';
import 'download_transport_v2.dart';
import 'download_v2_models.dart';
import 'manga_chapter_manifest_v2.dart';

final class MangaChapterTransportSpecV2 {
  const MangaChapterTransportSpecV2({
    required this.taskId,
    required this.mangaId,
    required this.chapterId,
    required this.destinationDirectory,
    required this.pages,
    required this.retries,
    this.maxConcurrentPages = 4,
  }) : assert(taskId != ''),
       assert(mangaId != ''),
       assert(chapterId != ''),
       assert(destinationDirectory != ''),
       assert(retries >= 0),
       assert(maxConcurrentPages > 0);

  final String taskId;
  final String mangaId;
  final String chapterId;
  final String destinationDirectory;
  final List<MangaPage> pages;
  final int retries;
  final int maxConcurrentPages;
}

final class MangaChapterPageTaskV2 {
  const MangaChapterPageTaskV2({
    required this.taskId,
    required this.pageIndex,
    required this.url,
    required this.headers,
    required this.destinationPath,
    required this.retries,
    this.expectedDigest,
  });

  final String taskId;
  final int pageIndex;
  final String url;
  final Map<String, String> headers;
  final String destinationPath;
  final int retries;
  final String? expectedDigest;
}

abstract interface class MangaChapterPageResolverV2 {
  Future<List<MangaPage>> resolve(Map<String, Object?> descriptor);
}

abstract interface class MangaChapterTransportHandleV2 implements DownloadTransportHandle {
  bool get recoveryOnly;
  Future<void> dispose();
}

abstract interface class MangaChapterGatewayV2 {
  Future<MangaChapterTransportHandleV2?> attachMangaChapterOwnershipV2(
    String parentTaskId, {required int configuredConnections}
  );

  Future<DownloadTransportHandle> startMangaChapter(
    MangaChapterTransportSpecV2 spec,
  );
}

typedef MangaChapterPageStarterV2 =
    Future<DownloadTransportHandle> Function(MangaChapterPageTaskV2 task);

typedef MangaChapterDirectoryResolverV2 =
    Future<Directory> Function(String path);

Future<Directory> resolveMangaChapterDirectoryV2(String rawPath) async {
  if (p.isAbsolute(rawPath)) return Directory(rawPath);
  final documents = await getApplicationDocumentsDirectory();
  return Directory(p.join(documents.path, rawPath));
}

final class MangaChapterTransportV2 {
  MangaChapterTransportV2({
    required this.startPage,
    MangaChapterDirectoryResolverV2? resolveDirectory,
    this.startAllPagesImmediately = false,
  }) : resolveDirectory =
           resolveDirectory ?? resolveMangaChapterDirectoryV2;

  final MangaChapterPageStarterV2 startPage;
  final MangaChapterDirectoryResolverV2 resolveDirectory;

  /// iOS: hand every page to the background URLSession up front. A page task
  /// only exists for the system once it has been started, so gating starts
  /// behind Dart completions stalls the chapter as soon as the app is
  /// suspended. The OS caps per-host concurrency itself; the Dart slot limit
  /// still applies on platforms whose transfers need the app alive.
  final bool startAllPagesImmediately;

  Future<MangaChapterTransportHandleV2> start(
    MangaChapterTransportSpecV2 spec,
  ) async {
    final directory = await resolveDirectory(spec.destinationDirectory);
    // V2 owns media/title/chapter; OS aliases above the media root are allowed.
    for (final component in [
      directory.parent.parent,
      directory.parent,
      directory,
    ]) {
      final type = await FileSystemEntity.type(
        component.path,
        followLinks: false,
      );
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.directory) {
        throw StateError('Chapter destination is not a regular directory');
      }
    }
    if (await FileSystemEntity.type(
          p.join(directory.path, MangaChapterManifestV2.fileName),
          followLinks: false,
        ) ==
        FileSystemEntityType.link) {
      throw StateError('Chapter manifest is not a regular file');
    }
    await directory.create(recursive: true);

    var manifest = await MangaChapterManifestV2.readFrom(directory);
    // Planning can precede transport start; never replace content arriving later.
    if ((manifest != null &&
            (manifest.mangaId != spec.mangaId ||
                manifest.chapterId != spec.chapterId)) ||
        (manifest == null &&
            !await directory.list(followLinks: false).isEmpty)) {
      throw StateError('Chapter destination is already occupied');
    }
    if (manifest == null || manifest.pageCount != spec.pages.length) {
      manifest = MangaChapterManifestV2(
        version: MangaChapterManifestV2.currentVersion,
        mangaId: spec.mangaId,
        chapterId: spec.chapterId,
        pageCount: spec.pages.length,
        completedIndexes: const <int>{},
        isComplete: spec.pages.isEmpty,
      );
      await manifest.writeTo(directory);
      // A new manifest has no verified pages. Do not persist the same empty
      // checkpoint twice before handing the first page to the transport.
      // Keep the old result if the caller changed the page list mid-write.
      if (manifest.isComplete != spec.pages.isEmpty) {
        manifest = manifest.copyWith(isComplete: spec.pages.isEmpty);
        await manifest.writeTo(directory);
      }
    } else {
      final verified = <int>{};
      for (final index in manifest.completedIndexes) {
        if (index < 0 || index >= spec.pages.length) {
          continue;
        }
        final file = File(
          p.join(directory.path, _pageFileName(index, spec.pages[index])),
        );
        if (await manifest.isPageValid(index, file)) verified.add(index);
      }
      manifest = manifest.copyWith(
        completedIndexes: verified,
        isComplete: verified.length == spec.pages.length,
      );
      await manifest.writeTo(directory);
    }

    final handle = _MangaChapterTransportHandle(
      spec: spec,
      directory: directory,
      manifest: manifest,
      startPage: startPage,
      startAllPagesImmediately: startAllPagesImmediately,
    );
    unawaited(handle.start());
    return handle;
  }


}

String _pageFileName(int index, MangaPage page) {
  final uri = Uri.tryParse(page.imageUrl);
  final ext = uri == null ? '' : p.extension(uri.path).toLowerCase();
  const allowed = <String>{
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.gif',
    '.avif',
  };
  final safeExt = allowed.contains(ext) ? ext : '.img';
  return '${(index + 1).toString().padLeft(4, '0')}$safeExt';
}

final class _MangaChapterTransportHandle implements MangaChapterTransportHandleV2 {
  _MangaChapterTransportHandle({
    required this.spec,
    required this.directory,
    required MangaChapterManifestV2 manifest,
    required this.startPage,
    this.startAllPagesImmediately = false,
  }) : _manifest = manifest,
       _current = DownloadTransportSnapshot(
         taskId: spec.taskId,
         status: manifest.isComplete
             ? DownloadTransportStatus.complete
             : DownloadTransportStatus.queued,
         progress: 0,
         completedPages: manifest.completedIndexes.length,
         totalPages: manifest.pageCount,
         configuredConnections: _boundedPageConnections(spec.maxConcurrentPages),
         activeConnections: 0,
       );

  final MangaChapterTransportSpecV2 spec;
  final Directory directory;
  final bool startAllPagesImmediately;
  final MangaChapterPageStarterV2 startPage;
  final StreamController<DownloadTransportSnapshot> _controller =
      StreamController<DownloadTransportSnapshot>.broadcast();
  final Map<int, DownloadTransportHandle> _pageHandles =
      <int, DownloadTransportHandle>{};
  final Map<int, StreamSubscription<DownloadTransportSnapshot>>
  _pageSubscriptions = <int, StreamSubscription<DownloadTransportSnapshot>>{};
  final Set<int> _startingIndexes = <int>{};
  final Map<int, Future<void>> _startingPages = <int, Future<void>>{};
  // One cumulative byte counter for the chapter, not per-image speed samples.
  // Allocate dense counters in blocks only as pages actually transfer. A
  // giant/mutated page list cannot force an unbounded block directory; any
  // index past the captured bound keeps the original sparse representation.
  late final int _pageByteCount = math.min(spec.pages.length, 65536);
  late final _pageByteBlocks =
      List<Int64List?>.filled((_pageByteCount + 63) >> 6, null);
  late final _sparsePageBytes = <int, int>{};
  int _receivedBytes = 0;
  final _throughputMeter = DownloadSessionThroughputV2();

  MangaChapterManifestV2 _manifest;
  DownloadTransportSnapshot _current;
  Future<void> _pageCompletionTail = Future<void>.value();
  Future<void>? _manifestPublication;
  Future<void>? _disposal;
  bool _disposed = false;
  bool _paused = false;
  bool _failing = false;
  bool _canceled = false;
  bool _canceling = false;
  bool _scheduling = false;
  int _generation = 0;
  // Completed and attached prefixes need no fresh scan when a slot opens.
  int _nextUnscheduledPage = 0;
  int? _lastProgressEmitAtMicros;
  Timer? _progressEmitTimer;
  bool _progressNeedsChildScan = false;

  int get _pageConnectionLimit =>
      _boundedPageConnections(spec.maxConcurrentPages);

  @override
  bool get recoveryOnly => false;

  @override
  String get taskId => spec.taskId;

  @override
  DownloadTransportSnapshot get current => _current;

  @override
  Stream<DownloadTransportSnapshot> get snapshots => _controller.stream;

  Future<void> start() async {
    _throughputMeter.observe(taskId, _receivedBytes);
    if (_manifest.isComplete) {
      _emit(_current);
      return;
    }
    _scheduleAvailablePages();
  }

  void _scheduleAvailablePages() {
    if (_disposed ||
        _scheduling ||
        _paused ||
        _canceled ||
        _canceling ||
        _current.isFinal) {
      return;
    }
    _scheduling = true;
    _fillAvailableSlots();
  }

  void _fillAvailableSlots() {
    // Handing every page to the background session at once keeps transfers
    // daemon-resident, but only when the configured connection limit does
    // not bind: with a limit below the page count, start-all silently
    // ignored the user's per-manga limit on iOS (dozens of pages of one
    // chapter transferring simultaneously at a limit of 1, device logs
    // 2026-10-30). The plugin's native holding queue cannot enforce the
    // limit instead — its per-group cap also binds the plugin-internal
    // 'chunk' group and would throttle episode downloads. So a binding
    // limit runs the slot loop; advancement then rides background-event
    // wakes like every other Dart-advanced queue in this stack.
    final startLimit =
        startAllPagesImmediately && _pageConnectionLimit >= spec.pages.length
        ? spec.pages.length
        : _pageConnectionLimit;
    try {
      while (!_disposed &&
          !_paused &&
          !_canceled &&
          !_canceling &&
          !_current.isFinal &&
          _pageHandles.length + _startingIndexes.length < startLimit) {
        final index = _firstMissingIndex();
        if (index == null) break;

        _startingIndexes.add(index);
        final start = _startPage(index, _generation);
        _startingPages[index] = start;
        unawaited(start);
      }
    } catch (error) {
      if (!_current.isFinal) {
        unawaited(
          _fail(
            category: DownloadFailureCategory.filesystem,
            message: error.toString(),
          ),
        );
      }
    } finally {
      _scheduling = false;
    }
  }

  int? _firstMissingIndex() {
    while (_nextUnscheduledPage < spec.pages.length) {
      final index = _nextUnscheduledPage++;
      if (_manifest.completedIndexes.contains(index) ||
          _pageHandles.containsKey(index) ||
          _startingIndexes.contains(index)) {
        continue;
      }
      return index;
    }
    return null;
  }

  void _rewindUnscheduledPage(int index) {
    if (index < _nextUnscheduledPage) _nextUnscheduledPage = index;
  }

  Future<void> _startPage(int index, int generation) async {
    try {
      final page = spec.pages[index];
      final imageUrl = page.imageUrl;
      final destinationPath = p.join(directory.path, _pageFileName(index, page));
      final pageTask = MangaChapterPageTaskV2(
        taskId: '${taskId}_p${(index + 1).toString().padLeft(4, '0')}',
        pageIndex: index,
        url: imageUrl,
        headers: mangaImageRequestHeaders(page.headers),
        destinationPath: destinationPath,
        retries: spec.retries,
        expectedDigest: _manifest.pageDigests[index],
      );
      final handle = await startPage(pageTask);
      _startingIndexes.remove(index);
      _startingPages.remove(index);
      if (_disposed) return;
      if (_canceled || generation != _generation || _current.isFinal) {
        await handle.cancel();
        return;
      }

      _pageHandles[index] = handle;
      void dispatch(DownloadTransportSnapshot snapshot) =>
          _dispatchPageSnapshot(
            index, generation, snapshot,
            expectedImageUrl: imageUrl, destinationPath: destinationPath,
          );
      _pageSubscriptions[index] = handle.snapshots.listen(dispatch);
      _emitAggregate(
        _failing
            ? DownloadTransportStatus.held
            : _paused &&
                  handle.current.status == DownloadTransportStatus.paused
                ? DownloadTransportStatus.paused
                : DownloadTransportStatus.running,
      );
      final currentPage = handle.current;
      _recordPageBytes(index, currentPage);
      if (currentPage.isFinal ||
          currentPage.status == DownloadTransportStatus.missing) {
        unawaited(
          Future<void>.delayed(
            Duration.zero,
            () => dispatch(currentPage),
          ),
        );
      }
    } catch (error) {
      _startingIndexes.remove(index);
      _startingPages.remove(index);
      _rewindUnscheduledPage(index);
      if (!_canceled && generation == _generation && !_current.isFinal) {
        await _fail(
          category: DownloadFailureCategory.transport,
          message: error.toString(),
        );
      }
    }
  }

  void _dispatchPageSnapshot(
    int index,
    int generation,
    DownloadTransportSnapshot snapshot, {
    String? expectedImageUrl,
    String? destinationPath,
  }) {
    if (_disposed || _canceled || generation != _generation) return;
    _recordPageBytes(index, snapshot);
    if (snapshot.status != DownloadTransportStatus.running) {
      // A completing page may remain attached while its file is verified and
      // checkpointed. Allow another page's progress to report that slot loss.
      _progressNeedsChildScan = true;
    }
    if (snapshot.status != DownloadTransportStatus.complete) {
      unawaited(_onPageSnapshot(index, generation, snapshot));
      return;
    }

    final previous = _pageCompletionTail;
    final next = previous
        .catchError((Object _, StackTrace __) {})
        .then<void>(
          (_) => _onPageSnapshot(
            index, generation, snapshot,
            expectedImageUrl: expectedImageUrl, destinationPath: destinationPath,
          ),
        );
    _pageCompletionTail = next.catchError((Object error, StackTrace _) {
      if (_disposed || _canceled || generation != _generation || _current.isFinal) return;
      unawaited(
        _fail(
          category: DownloadFailureCategory.filesystem,
          message: error.toString(),
        ),
      );
    });
  }

  Future<void> _onPageSnapshot(
    int index,
    int generation,
    DownloadTransportSnapshot snapshot, {
    String? expectedImageUrl,
    String? destinationPath,
  }) async {
    if (_disposed ||
        _canceled ||
        _canceling ||
        _failing ||
        generation != _generation ||
        _current.isFinal) {
      return;
    }

    if (snapshot.status == DownloadTransportStatus.complete) {
      // Package streams can repeat a terminal callback. Once durably
      // checkpointed, a duplicate must not rewrite the manifest.
      if (_manifest.completedIndexes.contains(index)) return;

      final currentPage = spec.pages[index];
      final plannedPath = destinationPath != null &&
              currentPage.imageUrl == expectedImageUrl
          ? destinationPath
          : p.join(directory.path, _pageFileName(index, currentPage));
      final file = File(plannedPath);
      final page = await inspectCompletedMangaPageV2(file, offloadLarge: true);
      if (_disposed || _canceled || _failing || generation != _generation || _current.isFinal) return;
      if (page.bytes == 0) {
        await _fail(
          category: DownloadFailureCategory.integrity,
          message: 'Manga page file is missing or empty',
        );
        return;
      }
      final digest = page.digest;
      if (digest == null) {
        await _fail(
          category: DownloadFailureCategory.sourceExpired,
          message: 'Manga page source returned an unsupported image body',
        );
        return;
      }
      _recordPageByteCount(index, page.bytes);

      final completed = Set<int>.from(_manifest.completedIndexes)..add(index);
      final digests = Map<int, String>.from(_manifest.pageDigests)..[index] = digest;
      final nextManifest = _manifest.copyWith(
        completedIndexes: completed,
        pageDigests: digests,
        isComplete: completed.length == spec.pages.length,
      );
      final publication = nextManifest.writeTo(directory);
      _manifestPublication = publication;
      await publication;
      _manifest = nextManifest;
      if (_disposed || _canceled || generation != _generation || _current.isFinal) return;
      await _pageSubscriptions.remove(index)?.cancel();
      _pageHandles.remove(index);

      if (_manifest.isComplete) {
        _emitAggregate(DownloadTransportStatus.complete, progress: 1);
      } else {
        _emitAggregate(
          _paused
              ? DownloadTransportStatus.paused
              : DownloadTransportStatus.running,
        );
        _scheduleAvailablePages();
      }
      return;
    }

    if (snapshot.status == DownloadTransportStatus.missing) {
      await _fail(
        category: DownloadFailureCategory.sourceExpired,
        message: 'Manga page source returned HTTP 404',
      );
      return;
    }

    if (snapshot.status == DownloadTransportStatus.failed) {
      await _fail(
        category: snapshot.failureCategory ?? DownloadFailureCategory.transport,
        message: snapshot.failureMessage,
      );
      return;
    }

    if (snapshot.status == DownloadTransportStatus.canceled) {
      await _pageSubscriptions.remove(index)?.cancel();
      _pageHandles.remove(index);
      _rewindUnscheduledPage(index);
      _emitAggregate(
        _paused && _allPagesPaused()
            ? DownloadTransportStatus.paused
            : DownloadTransportStatus.running,
      );
      _scheduleAvailablePages();
      return;
    }

    _emitProgressAggregate();
  }

  Future<void> _fail({
    required DownloadFailureCategory category,
    required String? message,
  }) async {
    if (_current.isFinal || _failing) return;
    _failing = true;
    _paused = true;
    final progress = _aggregate(DownloadTransportStatus.held).progress;
    // Do not publish a terminal parent while a sibling still owns a page file.
    _emitAggregate(DownloadTransportStatus.held, progress: progress);
    try {
      await Future.wait(_startingPages.values.toList(growable: false));
      await Future.wait(
        _pageHandles.values.map(_cancelPageAndWaitForSettlement),
      );
      if (_current.isFinal) return;
      await _releasePageHandles();
      _emit(
        DownloadTransportSnapshot(
          taskId: taskId,
          status: DownloadTransportStatus.failed,
          progress: progress,
          completedPages: _manifest.completedIndexes.length,
          totalPages: spec.pages.length,
          configuredConnections: _pageConnectionLimit,
          activeConnections: 0,
          failureCategory: category,
          failureMessage: message,
        ),
      );
    } finally {
      _failing = false;
    }
  }

  void _recordPageBytes(int index, DownloadTransportSnapshot snapshot) {
    final bytes = snapshot.transferredBytes ??
        (snapshot.totalBytes != null && snapshot.totalBytes! > 0
            ? (snapshot.totalBytes! * snapshot.progress).round()
            : 0);
    _recordPageByteCount(index, bytes);
  }

  void _recordPageByteCount(int index, int bytes) {
    if (bytes <= 0) return;
    if (index >= 0 && index < _pageByteCount) {
      final blockIndex = index >> 6;
      final block = _pageByteBlocks[blockIndex] ??=
          Int64List(math.min(64, _pageByteCount - (blockIndex << 6)));
      final offset = index & 63;
      final previous = block[offset];
      if (bytes <= previous) return;
      block[offset] = bytes;
      _receivedBytes += bytes - previous;
      _throughputMeter.observe(taskId, _receivedBytes);
    } else {
      final previous = _sparsePageBytes[index] ?? 0;
      if (bytes <= previous) return;
      _sparsePageBytes[index] = bytes;
      _receivedBytes += bytes - previous;
      _throughputMeter.observe(taskId, _receivedBytes);
    }
  }

  DownloadTransportSnapshot _aggregate(
    DownloadTransportStatus status, {
    double? progress,
  }) {
    _progressNeedsChildScan = false;
    final pageCount = spec.pages.length;
    final completedCount = _manifest.completedIndexes.length;
    var activeConnections = _startingIndexes.length;
    Duration? timeRemaining;

    for (final handle in _pageHandles.values) {
      final page = handle.liveMetrics;
      if (page.status == DownloadTransportStatus.running) activeConnections++;
      if (page.timeRemaining > (timeRemaining ?? Duration.zero)) {
        timeRemaining = page.timeRemaining;
      }
    }

    final isRunning =
        status == DownloadTransportStatus.running && activeConnections > 0;
    final measuredBytesPerSec = isRunning ? _throughputMeter.sample() : 0.0;
    if (!isRunning) {
      _throughputMeter.clear();
      _throughputMeter.observe(taskId, _receivedBytes);
    }
    final speedMBps = activeConnections == 0
        ? 0.0
        : (measuredBytesPerSec > 0 ? measuredBytesPerSec / 1000000.0 : -1.0);
    var eta = timeRemaining ?? Duration.zero;
    if (isRunning &&
        eta <= Duration.zero &&
        measuredBytesPerSec > 0 &&
        completedCount > 0 &&
        pageCount > completedCount &&
        _receivedBytes > 0) {
      final avgBytesPerPage = _receivedBytes / completedCount;
      final remainingBytes = avgBytesPerPage * (pageCount - completedCount);
      final seconds = (remainingBytes / measuredBytesPerSec).ceil();
      if (seconds > 0) eta = Duration(seconds: seconds);
    }

    return DownloadTransportSnapshot(
      taskId: taskId,
      status: status,
      progress: progress ?? 0,
      completedPages: completedCount,
      totalPages: pageCount,
      transferredBytes: _receivedBytes,
      networkSpeedMBps: speedMBps,
      timeRemaining: eta,
      configuredConnections: _pageConnectionLimit,
      activeConnections: activeConnections,
    );
  }

  void _emitAggregate(
    DownloadTransportStatus status, {
    double? progress,
  }) {
    if (status == DownloadTransportStatus.running ||
        status == DownloadTransportStatus.paused) {
      _lastProgressEmitAtMicros = DateTime.now().microsecondsSinceEpoch;
      // An immediate emission supersedes any coalesced trailing update.
      _progressEmitTimer?.cancel();
      _progressEmitTimer = null;
    }
    _emit(_aggregate(status, progress: progress));
  }

  /// How far apart republished chapter speeds land. Episode downloads
  /// surface a new speed about once a second (the median gap between
  /// episode snapshots in device logs is ~1.1 s); manga chapters match
  /// that cadence instead of crawling with every page callback.
  static const int _progressCoalesceMicros = Duration.microsecondsPerSecond;

  /// Publish material transitions immediately and keep one trailing sample
  /// for byte/ETA changes. When all attached children were already running,
  /// another running sample cannot change the parent’s connection count.
  /// Avoid reading every child (the package adapter allocates a snapshot on
  /// each current read) only in that settled, unpaused steady state.
  void _emitProgressAggregate() {
    final now = DateTime.now().microsecondsSinceEpoch;
    final last = _lastProgressEmitAtMicros;
    // Keep existing wall-clock cadence; only create a Duration for a new timer.
    final elapsed = last == null ? null : now - last;
    final windowElapsed = elapsed == null || elapsed >= _progressCoalesceMicros;
    final stableRunningSample =
        !_progressNeedsChildScan &&
        !_paused &&
        _startingIndexes.isEmpty &&
        _current.status == DownloadTransportStatus.running &&
        _current.activeConnections == _pageHandles.length &&
        _current.completedPages == _manifest.completedIndexes.length;

    if (windowElapsed || !stableRunningSample) {
      final next = _aggregate(_progressAggregateStatus());
      if (windowElapsed || _isMaterialProgressChange(next)) {
        _progressEmitTimer?.cancel();
        _progressEmitTimer = null;
        _lastProgressEmitAtMicros = now;
        _emit(next);
        return;
      }
    }

    _progressEmitTimer ??= Timer(
      Duration(microseconds: _progressCoalesceMicros - elapsed),
      () {
        _progressEmitTimer = null;
        if (_disposed || _current.isFinal) return;
        _emitAggregate(_progressAggregateStatus());
      },
    );
  }

  DownloadTransportStatus _progressAggregateStatus() =>
      _paused && _allPagesPaused()
          ? DownloadTransportStatus.paused
          : DownloadTransportStatus.running;

  bool _isMaterialProgressChange(DownloadTransportSnapshot next) {
    final current = _current;
    if (next.status != current.status ||
        next.completedPages != current.completedPages ||
        next.activeConnections != current.activeConnections ||
        next.progress != current.progress) {
      return true;
    }
    // Image-specific throughput changes never refresh the parent. The
    // session-wide byte sampler publishes one stable speed each second.
    return false;
  }

  static int _boundedPageConnections(int value) =>
      value.clamp(kDownloadPartsMin, kDownloadPartsMax).toInt();

  bool _allPagesPaused() =>
      _startingIndexes.isEmpty &&
      _pageHandles.values.every((handle) {
        final page = handle.current;
        return page.isFinal || page.status == DownloadTransportStatus.paused;
      });

  Future<void> _cancelPageAndWaitForSettlement(
    DownloadTransportHandle handle,
  ) async {
    if (handle.isSettled) return;

    final settlement = StreamIterator(handle.settlement());
    final done = settlement.moveNext()..ignore();
    try {
      try {
        await handle.cancel();
      } catch (_) {
        // Rejection is not proof that the page writer has stopped.
      }
      if (!handle.isSettled && !await done) {
        throw StateError('Manga page ${handle.taskId} closed before settling');
      }
    } finally {
      await settlement.cancel();
    }
  }

  Future<void> _releasePageHandles() async {
    final subscriptions =
        List<StreamSubscription<DownloadTransportSnapshot>>.from(
          _pageSubscriptions.values,
        );
    _pageSubscriptions.clear();
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
    _pageHandles.clear();
  }

  void _emit(DownloadTransportSnapshot snapshot) {
    _current = snapshot;
    if (!_controller.isClosed) _controller.add(snapshot);
  }

  @override
  Future<bool> pause() async {
    if (_disposed || _current.isFinal || _failing || _canceling) return false;
    _paused = true;
    await Future.wait(_startingPages.values.toList(growable: false));
    if (_current.isFinal) return false;

    final handlesToPause = <DownloadTransportHandle>[];
    for (final handle in _pageHandles.values) {
      final page = handle.current;
      if (!page.isFinal && page.status != DownloadTransportStatus.paused) {
        handlesToPause.add(handle);
      }
    }
    final results = await Future.wait<bool>(
      handlesToPause.map((handle) => handle.pause()),
    );
    if (_current.isFinal) return false;
    if (results.any((accepted) => !accepted)) {
      final handlesToResume = <DownloadTransportHandle>[
        for (var index = 0; index < results.length; index++)
          if (results[index]) handlesToPause[index],
      ];
      final resumeResults = await Future.wait<bool>(
        handlesToResume.map((handle) => handle.resume()),
      );
      final rolledBack = resumeResults.every((accepted) => accepted);
      _paused = !rolledBack;
      if (rolledBack) {
        _emitAggregate(DownloadTransportStatus.running);
        _scheduleAvailablePages();
      } else {
        _emitAggregate(
          _allPagesPaused()
              ? DownloadTransportStatus.paused
              : DownloadTransportStatus.running,
        );
      }
      return false;
    }
    if (_allPagesPaused()) _emitAggregate(DownloadTransportStatus.paused);
    return true;
  }

  @override
  Future<bool> resume() async {
    if (_disposed || _canceled || _canceling || _failing || _current.isFinal) return false;
    _paused = false;
    final handles = _pageHandles.values
        .where((handle) =>
            handle.current.status == DownloadTransportStatus.paused)
        .toList(growable: false);
    final results = await Future.wait(
      handles.map((handle) async => handle.resume()),
    );
    if (results.any((accepted) => !accepted)) {
      _paused = true;
      return false;
    }

    if (handles.isEmpty) _emitAggregate(DownloadTransportStatus.running);
    _scheduleAvailablePages();
    return true;
  }

  Future<bool> _cancelPageWithSettlement(DownloadTransportHandle handle) async {
    if (handle.isSettled) return true;

    final settlement = StreamIterator(handle.settlement());
    final stopped = settlement.moveNext()..ignore();
    try {
      bool accepted;
      try {
        accepted = await handle.cancel();
      } catch (_) {
        return false;
      }
      if (!accepted) return false;
      if (handle.isSettled) return true;
      try {
        return await stopped.timeout(const Duration(seconds: 10));
      } on TimeoutException {
        return false;
      }
    } finally {
      await settlement.cancel();
    }
  }

  @override
  Future<bool> cancel() async {
    if (_disposed || _failing) return false;
    if (_canceled) return true;
    if (_current.isFinal) return false;
    if (_canceling) return false;
    _canceling = true;
    await Future.wait(_startingPages.values.toList(growable: false));
    if (_current.isFinal) {
      _canceling = false;
      return false;
    }

    final entries = _pageHandles.entries.toList(growable: false);
    final results = await Future.wait<bool>(
      entries.map((entry) => _cancelPageWithSettlement(entry.value)),
    );
    if (results.any((accepted) => !accepted)) {
      _canceling = false;
      for (final entry in _pageHandles.entries.toList(growable: false)) {
        final current = entry.value.current;
        if (current.isFinal ||
            current.status == DownloadTransportStatus.missing) {
          _dispatchPageSnapshot(entry.key, _generation, current);
        }
      }
      if (!_current.isFinal && !_paused) {
        _emitAggregate(DownloadTransportStatus.running);
        _scheduleAvailablePages();
      }
      return false;
    }

    final progress = _aggregate(DownloadTransportStatus.canceled).progress;
    _canceled = true;
    _generation++;
    _canceling = false;
    await _releasePageHandles();
    _emitAggregate(DownloadTransportStatus.canceled, progress: progress);
    return true;
  }

  @override
  Future<void> dispose() => _disposal ??= _dispose();

  Future<void> _dispose() async {
    _disposed = true;
    _paused = true;
    _progressEmitTimer?.cancel();
    _progressEmitTimer = null;
    await _releasePageHandles();
    // Only an already-issued checkpoint can overwrite a replacement's state.
    await _manifestPublication?.catchError((Object _, StackTrace __) {});
    await _controller.close();
  }

}
