import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:path/path.dart' as p;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/domain/entity/manga.dart';
import '../../../core/account/account_providers.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/services/download_concurrency.dart';
import '../../../core/services/download_v2/download_artwork_store_v2.dart';
import '../../../core/services/download_v2/download_manager_v2.dart';
import '../../../core/services/download_v2/download_task_presentation.dart';
import '../../../core/services/download_v2/download_task_status.dart';
import '../../../core/services/download_v2/download_v2_identity.dart';
import '../../../core/services/download_v2/download_v2_models.dart';
import '../../../core/services/download_v2/download_v2_provider.dart';
import '../../../core/storage/storage_service.dart';
import '../../../core/utils/download_progress_data.dart';

part 'downloads_provider.g.dart';

class DownloadItem {
  final DownloadTaskPresentation task;
  final TaskStatus status;
  final double progress;
  final MultimediaItem item;
  final Episode? episode;
  final MangaChapter? chapter;
  final DownloadMediaKind mediaKind;
  final String? logicalId;
  final bool artworkMetadataVerified;
  final int timestamp;
  final String trackingUrl;
  final String destinationPath;
  final int parallelChunks;
  final int activeConnections;
  final int? transferredBytes;
  final int? totalBytes;
  final int? completedPages;
  final int? totalPages;

  ({DownloadTransportSnapshot? snapshot, DownloadProgressData data})?
  _progressView;

  /// Memoize only the current projection of this display row. Releasing a row
  /// releases its view, and a replaced snapshot still rebuilds exact values.
  DownloadProgressData progressViewFor(DownloadTransportSnapshot? snapshot) {
    final cached = _progressView;
    if (cached != null && identical(cached.snapshot, snapshot)) {
      return cached.data;
    }
    final snapshotFraction = snapshot?.progress;
    final rawProgress = snapshotFraction?.isFinite == true
        ? snapshotFraction!
        : progress;
    // Transport may not yet have a finite sample. Dart's clamp would turn
    // NaN into 100%; keep the last valid fraction or a stable unknown value.
    final fraction = rawProgress.isFinite && rawProgress >= 0
        ? rawProgress.clamp(0.0, 1.0).toDouble()
        : -1.0;
    final reportedTotal = status == TaskStatus.paused
        ? _reportedPauseTotal(snapshot, id, totalBytes, fraction)
        : null;
    final pausedVideo =
        mediaKind == DownloadMediaKind.videoEpisode &&
        status == TaskStatus.paused;
    final matchingSnapshot = snapshot?.taskId == id ? snapshot : null;
    final data = DownloadProgressData(
      taskId: id,
      progress: pausedVideo
          ? _pausedVideoFraction(
              snapshot: snapshot,
              taskId: id,
              rowFraction: fraction,
              rowBytes: transferredBytes,
              knownTotal: totalBytes,
              reportedTotal: reportedTotal,
            )
          : fraction,
      totalSize: (pausedVideo ? matchingSnapshot : snapshot)?.totalBytes ??
          reportedTotal ??
          totalBytes ??
          -1,
      transferredBytes:
          (pausedVideo ? matchingSnapshot : snapshot)?.transferredBytes ??
          transferredBytes,
      completedPages: mediaKind == DownloadMediaKind.mangaChapter
          ? (snapshot?.completedPages ?? completedPages ?? 0)
          : null,
      totalPages: snapshot?.totalPages ?? totalPages,
      networkSpeedMBps: snapshot?.networkSpeedMBps ?? -1,
      timeRemaining: snapshot?.timeRemaining ?? Duration.zero,
      status: status,
    );
    _progressView = (snapshot: snapshot, data: data);
    return data;
  }

  DownloadItem({
    required this.task,
    required this.status,
    required this.progress,
    required this.item,
    this.episode,
    this.chapter,
    this.mediaKind = DownloadMediaKind.videoEpisode,
    this.logicalId,
    this.artworkMetadataVerified = false,
    required this.timestamp,
    String? trackingUrl,
    String? destinationPath,
    int? parallelChunks,
    this.activeConnections = 0,
    this.transferredBytes,
    this.totalBytes,
    this.completedPages,
    this.totalPages,
  }) : trackingUrl = trackingUrl ?? task.metaData,
       destinationPath = destinationPath ?? '',
       parallelChunks = parallelChunks ?? task.chunks;

  String get id => task.taskId;
}

// A paused package report is display-only, and only for this exact owner.
int? _reportedPauseTotal(
  DownloadTransportSnapshot? snapshot,
  String taskId,
  int? knownTotal,
  double fraction,
) {
  final reported = snapshot?.reportedPausedMetrics;
  return reported != null &&
          snapshot?.taskId == taskId &&
          snapshot?.status == DownloadTransportStatus.paused &&
          snapshot?.transferredBytes == null &&
          snapshot?.totalBytes == null &&
          reported.totalBytes > 0 &&
          fraction.isFinite &&
          fraction >= 0 &&
          fraction < 1 &&
          snapshot?.progress == reported.progress &&
          fraction == reported.progress &&
          reported.transferredBytes == (reported.totalBytes * fraction).round() &&
          (knownTotal == null || knownTotal == reported.totalBytes)
      ? reported.totalBytes
      : null;
}

double _pausedVideoFraction({
  required DownloadTransportSnapshot? snapshot,
  required String taskId,
  required double rowFraction,
  required int? rowBytes,
  required int? knownTotal,
  required int? reportedTotal,
}) {
  final matching = snapshot?.taskId == taskId ? snapshot : null;
  final measuredBytes = snapshot == null ? rowBytes : matching?.transferredBytes;
  // A known logical denominator is safe if measured bytes actually exist.
  final measuredTotal = matching?.totalBytes ?? knownTotal;
  if (measuredBytes != null &&
      measuredTotal != null &&
      measuredTotal > 0 &&
      measuredBytes >= 0 &&
      measuredBytes <= measuredTotal) {
    return measuredBytes / measuredTotal;
  }
  // No current sample: preserve the frozen historical/legacy row. A current
  // sample supersedes it: rejected proof must not revive its old byte count.
  return snapshot == null || reportedTotal != null ? rowFraction : -1.0;
}

bool sameDownloadProvider(MultimediaItem a, MultimediaItem b) =>
    a.provider == b.provider ||
    downloadProviderScopeV2(a.provider) == downloadProviderScopeV2(b.provider);

bool downloadsPointAtSameTarget(DownloadItem a, DownloadItem b) {
  if (identical(a, b) || a.id == b.id) return true;
  if (a.mediaKind == DownloadMediaKind.videoEpisode &&
      b.mediaKind == DownloadMediaKind.videoEpisode &&
      !sameDownloadProvider(a.item, b.item)) {
    return false;
  }
  final logicalA = a.logicalId?.trim();
  final logicalB = b.logicalId?.trim();
  if (logicalA != null &&
      logicalA.isNotEmpty &&
      logicalB != null &&
      logicalB.isNotEmpty) {
    return logicalA == logicalB;
  }

  // Defensive fallback for malformed/incomplete presentation rows.
  final trackA = a.trackingUrl.trim();
  final trackB = b.trackingUrl.trim();
  if (trackA.isNotEmpty && trackA == trackB) return true;
  final chapterA = a.chapter?.url.trim() ?? '';
  final chapterB = b.chapter?.url.trim() ?? '';
  if (chapterA.isNotEmpty && chapterA == chapterB) return true;
  final episodeA = a.episode?.url.trim() ?? '';
  final episodeB = b.episode?.url.trim() ?? '';
  if (episodeA.isNotEmpty && episodeA == episodeB) return true;
  if (trackA.isNotEmpty && trackA == episodeB) return true;
  if (trackB.isNotEmpty && trackB == episodeA) return true;
  final fileA = a.destinationPath.trim();
  final fileB = b.destinationPath.trim();
  return fileA.isNotEmpty && fileA == fileB;
}

DownloadItem? completedMangaChapterDownload(
  List<DownloadItem> downloads,
  MangaChapter chapter, {
  bool preferExactIdentity = false,
}) {
  late final query = _MangaChapterDownloadQuery(chapter);
  DownloadItem? urlMatch;
  for (final item in downloads) {
    if (item.status != TaskStatus.complete ||
        item.mediaKind != DownloadMediaKind.mangaChapter) {
      continue;
    }
    if (query.matchesIdentity(item)) return item;
    if (urlMatch != null || !query.matchesUrl(item)) continue;
    if (!preferExactIdentity) return item;
    // A reused URL must not hide a later exact chapter when opening local
    // pages. This is only a path hint; the reader still verifies the manifest.
    urlMatch = item;
  }
  return urlMatch;
}

bool mangaChapterDownloadAlreadyPresent(
  List<DownloadItem> downloads,
  MangaChapter chapter,
) {
  late final query = _MangaChapterDownloadQuery(chapter);
  for (final item in downloads) {
    if (item.mediaKind != DownloadMediaKind.mangaChapter) continue;
    switch (item.status) {
      case TaskStatus.running:
      case TaskStatus.enqueued:
      case TaskStatus.waitingToRetry:
      case TaskStatus.paused:
      case TaskStatus.complete:
        if (query.matches(item)) return true;
      case TaskStatus.failed:
      case TaskStatus.notFound:
      case TaskStatus.canceled:
        break;
    }
  }
  return false;
}

final class _MangaChapterDownloadQuery {
  _MangaChapterDownloadQuery(MangaChapter chapter)
    : mangaId = chapter.mangaId.trim(),
      chapterId = chapter.id.trim(),
      chapterUrl = chapter.url.trim();

  final String mangaId;
  final String chapterId;
  final String chapterUrl;

  // SHA-256 describes the requested chapter, not each candidate row.
  late final logicalId = mangaId.isNotEmpty && chapterId.isNotEmpty
      ? logicalDownloadIdForMangaChapter(
          mangaId: mangaId,
          chapterId: chapterId,
        ).value
      : null;

  bool matches(DownloadItem item) => matchesIdentity(item) || matchesUrl(item);

  bool matchesIdentity(DownloadItem item) {
    final id = logicalId;
    if (id != null && item.logicalId?.trim() == id) return true;
    final downloadedChapter = item.chapter;
    return downloadedChapter != null &&
        downloadedChapter.mangaId.trim() == mangaId &&
        downloadedChapter.id.trim() == chapterId;
  }

  bool matchesUrl(DownloadItem item) =>
      chapterUrl.isNotEmpty &&
      (item.trackingUrl.trim() == chapterUrl ||
          item.chapter?.url.trim() == chapterUrl);
}

DownloadItem? completedEpisodeDownload(
  List<DownloadItem> downloads,
  MultimediaItem parentItem,
  Episode episode,
) {
  final episodeUrl = episode.url.trim();
  if (episodeUrl.isEmpty) return null;
  final parentUrl = parentItem.url.trim();
  for (final item in downloads) {
    if (item.status != TaskStatus.complete ||
        item.mediaKind != DownloadMediaKind.videoEpisode ||
        (parentUrl.isNotEmpty && item.item.url.trim() != parentUrl)) {
      continue;
    }
    if ((item.trackingUrl.trim() == episodeUrl ||
            item.episode?.url.trim() == episodeUrl) &&
        sameDownloadProvider(item.item, parentItem)) {
      return item;
    }
  }
  return null;
}

int _statusRank(TaskStatus status) {
  switch (status) {
    case TaskStatus.running:
      return 0;
    case TaskStatus.enqueued:
      return 1;
    case TaskStatus.waitingToRetry:
      return 2;
    case TaskStatus.paused:
      return 3;
    case TaskStatus.complete:
      return 4;
    case TaskStatus.failed:
      return 5;
    default:
      return 6;
  }
}

int _keepScore(DownloadItem a, DownloadItem b) {
  final rank = _statusRank(a.status).compareTo(_statusRank(b.status));
  if (rank != 0) return rank;
  return b.timestamp.compareTo(a.timestamp);
}

List<List<DownloadItem>> groupDownloadsByEpisodeOrFile(
  List<DownloadItem> items,
) {
  if (items.isEmpty) return const [];
  // Once every row has a logical ID, the legacy graph never looks at
  // file/URL aliases. Insertion order is the first row of each bucket,
  // exactly the same order the graph reports for those groups.
  bool knownLogical(DownloadItem item) =>
      item.logicalId?.trim().isNotEmpty == true;
  if (knownLogical(items.first) &&
      knownLogical(items.last) &&
      items.every(knownLogical)) {
    final logicalGroups = <String, List<DownloadItem>>{};
    for (final item in items) {
      logicalGroups.putIfAbsent(item.logicalId!.trim(), () => []).add(item);
    }
    return logicalGroups.values.toList();
  }

  final parent = List<int>.generate(items.length, (i) => i);

  int find(int i) {
    var current = i;
    while (parent[current] != current) {
      parent[current] = parent[parent[current]];
      current = parent[current];
    }
    return current;
  }

  void union(int a, int b) {
    final rootA = find(a);
    final rootB = find(b);
    if (rootA != rootB) parent[rootA] = rootB;
  }

  final byLogicalId = <String, int>{};
  final byTracking = <({String? scope, String value}), int>{};
  final byFile = <({String? scope, String value}), int>{};
  // Legacy aliases may use the same provider across thousands of rows.
  // Compute each scope hash at most once in this projection.
  final providerScopes = <String?, String?>{};
  String? previousProvider;
  String? previousScope;
  String? scopeFor(String? provider) {
    // The usual single-provider list needs no additional map lookups.
    if (provider == previousProvider) return previousScope;
    final scope = providerScopes.putIfAbsent(
      provider,
      () => downloadProviderScopeV2(provider),
    );
    previousProvider = provider;
    return previousScope = scope;
  }

  void unionKey<K extends Object>(Map<K, int> map, K? key, int i) {
    if (key == null) return;
    final previous = map[key];
    if (previous != null) {
      union(i, previous);
    } else {
      map[key] = i;
    }
  }

  for (var i = 0; i < items.length; i++) {
    final logicalId = items[i].logicalId?.trim();
    if (logicalId != null && logicalId.isNotEmpty) {
      unionKey(byLogicalId, logicalId, i);
      continue;
    }
    ({String? scope, String value})? scoped(String value) {
      if (value.isEmpty) return null;
      final scope = items[i].mediaKind == DownloadMediaKind.videoEpisode
          ? scopeFor(items[i].item.provider)
          : null;
      return (scope: scope, value: value);
    }

    unionKey(byTracking, scoped(items[i].trackingUrl.trim()), i);
    unionKey(byTracking, scoped(items[i].episode?.url.trim() ?? ''), i);
    unionKey(byFile, scoped(items[i].destinationPath.trim()), i);
  }

  final groups = <int, List<DownloadItem>>{};
  for (var i = 0; i < items.length; i++) {
    groups.putIfAbsent(find(i), () => []).add(items[i]);
  }
  return groups.values.toList();
}

class CollapsedDownloads {
  const CollapsedDownloads({
    required this.visible,
    required this.extraCompleteRecords,
  });

  final List<DownloadItem> visible;
  final List<DownloadItem> extraCompleteRecords;
}

CollapsedDownloads collapseDuplicateDownloads(List<DownloadItem> items) {
  if (items.length <= 1) {
    return CollapsedDownloads(visible: items, extraCompleteRecords: const []);
  }

  final visible = <DownloadItem>[];
  final extraComplete = <DownloadItem>[];
  final keptIds = <String>{};

  for (final group in groupDownloadsByEpisodeOrFile(items)) {
    if (group.length == 1) {
      visible.add(group.first);
      keptIds.add(group.first.id);
      continue;
    }
    final ranked = List<DownloadItem>.from(group)..sort(_keepScore);
    final kept = ranked.first;
    visible.add(kept);
    keptIds.add(kept.id);
    for (final extra in ranked.skip(1)) {
      if (extra.status == TaskStatus.complete) extraComplete.add(extra);
    }
  }

  // All groups were singletons and Task IDs are unique, so the
  // first-occurrence-index sort cannot change the already-input order.
  if (visible.length == items.length && keptIds.length == items.length) {
    return CollapsedDownloads(
      visible: visible,
      extraCompleteRecords: extraComplete,
    );
  }

  final originalIndex = <String, int>{};
  for (var i = 0; i < items.length; i++) {
    originalIndex.putIfAbsent(items[i].id, () => i);
  }
  visible.sort(
    (a, b) => (originalIndex[a.id] ?? 0).compareTo(originalIndex[b.id] ?? 0),
  );
  return CollapsedDownloads(
    visible: visible,
    extraCompleteRecords: extraComplete
        .where((item) => !keptIds.contains(item.id))
        .toList(),
  );
}

int? _storedTimestamp(Map<String, dynamic> metadata) {
  final timestamp = metadata['timestamp'];
  return timestamp is int ? timestamp : null;
}

bool _sameDownloadRowSnapshot(
  DownloadTransportSnapshot previous,
  DownloadTransportSnapshot next,
) =>
    previous.taskId == next.taskId &&
    previous.status == next.status &&
    previous.progress == next.progress &&
    previous.transferredBytes == next.transferredBytes &&
    previous.totalBytes == next.totalBytes &&
    previous.reportedPausedMetrics == next.reportedPausedMetrics &&
    previous.completedPages == next.completedPages &&
    previous.totalPages == next.totalPages &&
    previous.configuredConnections == next.configuredConnections &&
    previous.activeConnections == next.activeConnections &&
    previous.failureCategory == next.failureCategory &&
    previous.failureMessage == next.failureMessage;

// A presentation tick changes transport values, not the stored media JSON.
final class _DownloadProjectionMetadata {
  // Only isolate decoding of a single cached JSON row. A failed storage read,
  // a manager error or a projection bug must not look like an empty library.
  static _DownloadProjectionMetadata? tryParse(Map<String, dynamic> metadata) {
    try {
      return _DownloadProjectionMetadata(metadata);
    } on TypeError {
      return null; // Wrong scalar types or non-string keys in a nested map.
    } on RangeError {
      return null; // A publication date outside the supported range.
    } on UnsupportedError {
      return null; // A non-finite date cannot be converted to milliseconds.
    } on FormatException {
      return null;
    }
  }

  _DownloadProjectionMetadata(Map<String, dynamic> metadata)
    : item = MultimediaItem.fromJson(
        Map<String, dynamic>.from(metadata['item'] as Map),
      ),
      episode = metadata['episode'] is Map
          ? Episode.fromJson(
              Map<String, dynamic>.from(metadata['episode'] as Map),
            )
          : null,
      chapter = MangaChapter.fromJson(
        metadata['taskSnapshot'] is Map
            ? Map<String, dynamic>.from(
                metadata['taskSnapshot'] as Map,
              )['chapter']
            : null,
      );

  final MultimediaItem item;
  final Episode? episode;
  final MangaChapter? chapter;

  LogicalDownloadRecordV2? _lastRecord;
  DownloadTransportSnapshot? _lastSnapshot;
  DownloadItem? _lastRow;

  DownloadItem project(
    Map<String, dynamic> metadata,
    LogicalDownloadRecordV2 record,
    DownloadTransportSnapshot? snapshot,
  ) {
    // Each accepted event changes one transport snapshot, not the full
    // download library. Keep only the latest row in the existing metadata
    // cache, which is cleared on a durable metadata refresh.
    final previous = identical(record, _lastRecord) ? _lastRow : null;
    if (previous != null && identical(snapshot, _lastSnapshot)) {
      return previous;
    }
    final before = _lastSnapshot;
    if (previous != null &&
        before != null &&
        snapshot != null &&
        _sameDownloadRowSnapshot(before, snapshot)) {
      // Speed and ETA remain on the manager snapshot; its native/session
      // telemetry does not depend on rebuilding this row.
      _lastSnapshot = snapshot;
      return previous;
    }
    final trackingUrl =
        previous?.trackingUrl ??
        _trackingUrlFor(metadata, item, episode, chapter);
    final status = _taskStatusFor(record, snapshot);
    final rawProgress = _progressFor(record, snapshot);
    final knownTotal = snapshot?.totalBytes ?? record.expectedBytes;
    // Store an unknown fraction on the actual projected row when its current
    // paused proof rejects. Losing the progress-provider sample later cannot
    // resurrect the old package percentage via the row fallback.
    final rowProgress =
        status == TaskStatus.paused &&
            record.mediaKind == DownloadMediaKind.videoEpisode &&
            snapshot?.taskId == record.taskId
        ? _pausedVideoFraction(
            snapshot: snapshot,
            taskId: record.taskId,
            rowFraction: rawProgress,
            rowBytes: null,
            knownTotal: knownTotal,
            reportedTotal: _reportedPauseTotal(
              snapshot,
              record.taskId,
              knownTotal,
              rawProgress,
            ),
          )
        : rawProgress;
    final row = DownloadItem(
      // This is a display-only task, not the transport's mutable writer.
      task:
          previous?.task ??
          _presentationTaskFor(record, trackingUrl: trackingUrl),
      status: status,
      progress: rowProgress,
      item: item,
      episode: episode,
      chapter: chapter,
      mediaKind: record.mediaKind,
      logicalId: record.logicalId.value,
      artworkMetadataVerified:
          previous?.artworkMetadataVerified ??
          downloadArtworkMetadataMatchesRecordV2(metadata, record),
      timestamp:
          previous?.timestamp ??
          _storedTimestamp(metadata) ??
          record.updatedAtMillis,
      trackingUrl: trackingUrl,
      destinationPath: record.destinationPath,
      parallelChunks: record.parallelChunks,
      activeConnections: snapshot?.activeConnections ?? 0,
      transferredBytes: snapshot?.transferredBytes,
      totalBytes: knownTotal,
      completedPages: snapshot?.completedPages,
      totalPages: snapshot?.totalPages,
    );
    _lastRecord = record;
    _lastSnapshot = snapshot;
    return _lastRow = row;
  }
}

// Keep a permutation of the previous order only when every row has a logical
// identity and deduplication kept every row. In that case equal ordering keys
// imply the published ordering is unchanged even if transport values change.
final class _DownloadProjectionOrder {
  _DownloadProjectionOrder(List<DownloadItem> input, this._orderedRows)
    : indices = Uint32List(input.length) {
    final indexByRow = Map<DownloadItem, int>.identity();
    for (var i = 0; i < input.length; i++) {
      indexByRow[input[i]] = i;
    }
    for (var i = 0; i < _orderedRows.length; i++) {
      indices[i] = indexByRow[_orderedRows[i]]!;
    }
  }

  List<DownloadItem> _orderedRows;
  final Uint32List indices;

  List<DownloadItem>? reorder(List<DownloadItem> current) {
    if (current.length != indices.length ||
        indices.length != _orderedRows.length) {
      return null;
    }
    var unchanged = true;
    for (var i = 0; i < current.length; i++) {
      final before = _orderedRows[i];
      final after = current[indices[i]];
      if (identical(before, after)) continue;
      unchanged = false;
      if (before.logicalId != after.logicalId ||
          before.id != after.id ||
          before.status != after.status ||
          before.timestamp != after.timestamp) {
        return null;
      }
    }
    if (unchanged) return _orderedRows;
    return _orderedRows = List<DownloadItem>.generate(
      current.length,
      (i) => current[indices[i]],
    );
  }
}

typedef _DownloadMetadataEntry = MapEntry<String, Map<String, dynamic>>;

/// Groups only the captured metadata belonging to this removal batch.
final class _DownloadRemovalMetadata {
  _DownloadRemovalMetadata(this._snapshot, this._logicalIds);

  final Map<String, Map<String, dynamic>> _snapshot;
  final Set<String> _logicalIds;
  Map<String, List<_DownloadMetadataEntry>>? _byLogicalId;

  String? _logicalIdOf(_DownloadMetadataEntry entry) =>
      (entry.value['logicalId'] as String?)?.trim();

  Iterable<_DownloadMetadataEntry> entriesFor(String logicalId) {
    if (_logicalIds.length <= 1) {
      // A single deletion needs only one scan; avoid building an index.
      return _snapshot.entries.where(
        (entry) => _logicalIdOf(entry) == logicalId,
      );
    }
    final index = _byLogicalId ??= _buildIndex();
    return index[logicalId] ?? const <_DownloadMetadataEntry>[];
  }

  Map<String, List<_DownloadMetadataEntry>> _buildIndex() {
    final index = <String, List<_DownloadMetadataEntry>>{};
    for (final entry in _snapshot.entries) {
      final logical = _logicalIdOf(entry);
      if (logical != null && _logicalIds.contains(logical)) {
        index.putIfAbsent(logical, () => []).add(entry);
      }
    }
    return index;
  }
}

typedef _DownloadRemovalKey = (String, String?, int);

_DownloadRemovalKey _removalKey(DownloadItem row) =>
    (row.id, row.logicalId, row.timestamp);

/// Keep the original 30s phase without waking when there is no durable work.
/// A new pending row halfway through the interval still gets the original
/// next due time, not another full interval from the row event.
final class _DurableRefreshCadence {
  _DurableRefreshCadence(this.interval, this.reload)
    : _elapsed =
          (identical(clock, const Clock()) ? Stopwatch() : clock.stopwatch())
            ..start();

  final Duration interval;
  final Future<void> Function() reload;
  final Stopwatch _elapsed;
  Timer? _timer;
  int _pendingHint = -1;
  bool _disposed = false;

  static bool _isPending(LogicalDownloadRecordV2 record) =>
      record.completedAtMillis == null &&
      record.intent != DownloadUserIntent.canceled;

  void accept(List<LogicalDownloadRecordV2> records) {
    if (_disposed) return;
    final hint = _pendingHint;
    if (hint >= 0 && hint < records.length && _isPending(records[hint])) {
      return;
    }
    // Manager publications order the latest record updates last. Looking
    // there first and rechecking the hint bounds active snapshot scan work.
    for (var i = records.length - 1; i >= 0; i--) {
      if (_isPending(records[i])) {
        _pendingHint = i;
        if (_timer == null) _arm();
        return;
      }
    }
    _pendingHint = -1;
    _timer?.cancel();
    _timer = null;
  }

  void _arm() {
    final period = interval.inMilliseconds;
    final elapsedInPeriod = _elapsed.elapsedMilliseconds.remainder(period);
    _timer = Timer(Duration(milliseconds: period - elapsedInPeriod), () {
      _timer = null;
      if (_disposed || _pendingHint < 0) return;
      // Arm before the async read. A slow/failed read must not shift the
      // next due time; the notifier already single-flights durable reads.
      _arm();
      unawaited(reload());
    });
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _elapsed.stop();
  }
}

/// Connection-count reconciliation is only useful while a published row can
/// change. An empty kept-alive projection has nothing for the safety check to
/// update, even if the manager has native telemetry. Preserve the original
/// two-second phase when a row next becomes visible.
final class _ConnectionRefreshCadence {
  _ConnectionRefreshCadence(this.tick)
    : _elapsed =
          (identical(clock, const Clock()) ? Stopwatch() : clock.stopwatch())
            ..start();

  static const _interval = Duration(seconds: 2);
  final void Function() tick;
  final Stopwatch _elapsed;
  Timer? _timer;
  bool _disposed = false;

  void accept(List<DownloadItem>? visible) {
    if (_disposed) return;
    if (visible == null || visible.isEmpty) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    if (_timer != null) return;
    final period = _interval.inMicroseconds;
    final remainder = _elapsed.elapsedMicroseconds.remainder(period);
    if (remainder == 0) {
      _startPeriodic();
      return;
    }
    // One first-boundary timer after parking, then the same periodic cadence
    // as before. Never allocate a separate timer on each active tick.
    late final Timer first;
    first = Timer(Duration(microseconds: period - remainder), () {
      if (_disposed || !identical(_timer, first)) return;
      _startPeriodic();
      tick();
    });
    _timer = first;
  }

  void _startPeriodic() {
    _timer = Timer.periodic(_interval, (timer) {
      if (!_disposed && identical(_timer, timer)) tick();
    });
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _elapsed.stop();
  }
}

@Riverpod(keepAlive: true)
class DownloadsNotifier extends _$DownloadsNotifier {
  static const Duration _durableRefreshInterval = Duration(seconds: 30);

  final _pendingRemovalBatches = <Object, Set<_DownloadRemovalKey>>{};

  bool _isRemovalPending(DownloadItem item) {
    if (_pendingRemovalBatches.isEmpty) return false;
    final key = _removalKey(item);
    // Keep distinct batches, so settling one cannot reveal a row still owned
    // by a different removal. A newer incarnation with the same task ID must
    // remain visible.
    return _pendingRemovalBatches.values.any((batch) => batch.contains(key));
  }

  DownloadArtworkObserverV2? _archiveArtwork;
  List<LogicalDownloadRecordV2>? _archiveIndexedRecords;
  Map<DownloadLogicalId, LogicalDownloadRecordV2> _archiveRecordIndex =
      const {};
  List<LogicalDownloadRecordV2> _records = const <LogicalDownloadRecordV2>[];
  Map<String, Map<String, dynamic>> _metadataByTaskId =
      const <String, Map<String, dynamic>>{};
  Map<String, Map<String, dynamic>>? _metadataByLogicalId;
  // A null entry remembers an unreadable row until the next durable refresh;
  // do not attempt the same failing decode on every progress notification.
  final _parsedMetadata =
      Map<Map<String, dynamic>, _DownloadProjectionMetadata?>.identity();
  StreamSubscription<List<LogicalDownloadRecordV2>>? _recordsSubscription;
  StreamSubscription<void>? _presentationSubscription;
  _DurableRefreshCadence? _durableCadence;
  Future<void>? _durableReloadInFlight;
  _DownloadProjectionOrder? _projectionOrder;
  List<DownloadItem>? _lastConnectionProjection;
  List<DownloadItem> _lastMeasuredConnectionRows = const [];

  @override
  Future<List<DownloadItem>> build() async {
    ref.watch(accountDataRevisionProvider);
    final buildRef = ref;
    final manager = ref.read(downloadManagerV2Provider);
    final store = ref.read(logicalDownloadStoreV2Provider);
    final storage = ref.read(storageServiceProvider);
    // Completed rows are local. Transport recovery may wait for the network.
    final initialRecords = await store.all();
    final initialMetadata = await storage.getAllDownloadMetadata();
    if (!buildRef.mounted) return const <DownloadItem>[];
    _replaceRecordSnapshot(initialRecords);
    _replaceMetadataSnapshot(initialMetadata);
    final archiveArtwork = DownloadArtworkObserverV2.forArchiveProjection();
    _archiveArtwork = archiveArtwork;
    late final _DurableRefreshCadence durableCadence;

    var recordsSubscriptionDisposed = false;
    var metadataReloadInFlight = false;
    var metadataReloadRequested = false;
    Future<void> reloadMetadata() async {
      metadataReloadInFlight = true;
      try {
        do {
          metadataReloadRequested = false;
          final metadata = await storage.getAllDownloadMetadata();
          if (recordsSubscriptionDisposed || !ref.mounted) return;
          _replaceMetadataSnapshot(metadata);
          _refreshPresentationState();
        } while (metadataReloadRequested &&
            !recordsSubscriptionDisposed &&
            ref.mounted);
      } finally {
        metadataReloadInFlight = false;
        // A failed read must not strand a newer durable change. Preserve the
        // existing error handling and still start its fresh read.
        if (metadataReloadRequested &&
            !recordsSubscriptionDisposed &&
            ref.mounted) {
          unawaited(reloadMetadata());
        }
      }
    }

    _recordsSubscription = manager.records.listen(
      (records) {
        if (recordsSubscriptionDisposed || !ref.mounted) return;
        _replaceRecordSnapshot(records);
        durableCadence.accept(records);
        // Serializing full storage reads bounds work for overlapping durable
        // events without delaying the first read or losing later metadata.
        if (metadataReloadInFlight) {
          metadataReloadRequested = true;
        } else {
          unawaited(reloadMetadata());
        }
      },
      onError: (Object error, StackTrace stack) {
        if (!ref.mounted) return;
        _forgetConnectionProjection();
        state = AsyncError<List<DownloadItem>>(error, stack);
      },
    );

    // Use the same accepted measurement as the native progress observer,
    // without adding a polling delay or reading durable storage per sample.
    _presentationSubscription = manager.presentationChanges.listen((_) {
      if (ref.mounted) _refreshPresentationState();
    });
    // Refresh live connection counts from memory, without polling disk or
    // changing the frequency of progress and speed measurements.
    final connectionCadence = _ConnectionRefreshCadence(() {
      if (!buildRef.mounted) return;
      final visible = state.value;
      if (visible == null) return;
      if (_connectionCountsChanged(manager, visible)) {
        _refreshPresentationState();
      }
    });
    // Observe the actual published AsyncValue, including async build results,
    // optimistic removal/restoration and errors. A new build owns a new
    // listener and cadence; old publications cannot arm its predecessor.
    final stopConnectionWatch = listenSelf((_, next) {
      if (buildRef.mounted) connectionCadence.accept(next.value);
    });
    ref.onDispose(() {
      stopConnectionWatch();
      connectionCadence.dispose();
    });
    // Keep slow durable reconciliation for pending rows, including failed or
    // paused non-canceled rows, without periodically walking idle history.
    durableCadence = _DurableRefreshCadence(
      _durableRefreshInterval,
      _reloadDurableState,
    );
    _durableCadence = durableCadence;
    durableCadence.accept(_records);

    ref.onDispose(() {
      recordsSubscriptionDisposed = true;
      unawaited(archiveArtwork.dispose());
      if (identical(_archiveArtwork, archiveArtwork)) {
        _archiveArtwork = null;
        _archiveIndexedRecords = null;
        _archiveRecordIndex = const {};
      }
      unawaited(_recordsSubscription?.cancel());
      unawaited(_presentationSubscription?.cancel());
      durableCadence.dispose();
      if (identical(_durableCadence, durableCadence)) {
        _durableCadence = null;
        _durableReloadInFlight = null;
      }
      _projectionOrder = null;
      _forgetConnectionProjection();
    });

    return _projectList();
  }

  void _forgetConnectionProjection() {
    _lastConnectionProjection = null;
    _lastMeasuredConnectionRows = const [];
  }

  bool _connectionCountsChanged(
    DownloadManagerV2 manager,
    List<DownloadItem> visible,
  ) {
    bool changed(DownloadItem row) {
      final logicalId = row.logicalId;
      return logicalId != null &&
          manager.activeConnectionsFor(
                DownloadLogicalId(logicalId),
                expectedTaskId: row.id,
              ) !=
              row.activeConnections;
    }

    if (!identical(visible, _lastConnectionProjection)) {
      return visible.any(changed);
    }
    final previous = _lastMeasuredConnectionRows;
    if (previous.any(changed)) return true;
    if (!manager.hasMeasuredConnections) return false;

    // Already displayed measurements were checked above. A newly measured
    // writer can affect the list only if its exact task is visible.
    for (final task in manager.measuredConnectionTasks) {
      final key = task.logicalId.value;
      if (previous.any(
        (row) => row.logicalId == key && row.id == task.taskId,
      )) {
        continue;
      }
      if (manager.activeConnectionsFor(
                task.logicalId,
                expectedTaskId: task.taskId,
              ) !=
              0 &&
          visible.any((row) => row.logicalId == key && row.id == task.taskId)) {
        return true;
      }
    }
    return false;
  }

  void _replaceMetadataSnapshot(Map<String, Map<String, dynamic>> metadata) {
    _metadataByTaskId = metadata;
    _metadataByLogicalId = null;
    _parsedMetadata.clear();
    _projectionOrder = null;
  }

  void _replaceRecordSnapshot(List<LogicalDownloadRecordV2> records) {
    if (identical(_records, records)) return;
    _records = records;
    // Drop the previous archive snapshot even if no artwork is queued now.
    _archiveIndexedRecords = null;
    _archiveRecordIndex = const {};
  }

  void _refreshPresentationState() {
    final projected = _projectList();
    final previous = state;
    if (previous is AsyncData<List<DownloadItem>> &&
        identical(previous.value, projected)) {
      return;
    }
    state = AsyncData(projected);
  }

  Future<void> _reloadDurableState() {
    final existing = _durableReloadInFlight;
    if (existing != null) return existing;

    final reloadRef = ref;
    final cadence = _durableCadence;
    final recordsAtStart = _records;
    final store = ref.read(logicalDownloadStoreV2Provider);
    final storage = ref.read(storageServiceProvider);
    final task = () async {
      final records = await store.all();
      final metadata = await storage.getAllDownloadMetadata();
      // A newer manager publication has already selected the timer state for
      // this generation. A slow durable result must not reverse that choice.
      if (!reloadRef.mounted || !identical(_records, recordsAtStart)) return;
      _replaceRecordSnapshot(records);
      cadence?.accept(records);
      _replaceMetadataSnapshot(metadata);
      _refreshPresentationState();
    }();
    _durableReloadInFlight = task;
    return task.whenComplete(() {
      if (identical(_durableReloadInFlight, task)) {
        _durableReloadInFlight = null;
      }
    });
  }

  Map<String, Map<String, dynamic>> _indexMetadataByLogicalId() {
    final metadataByLogicalId = <String, Map<String, dynamic>>{};

    for (final metadata in _metadataByTaskId.values) {
      final declared = metadata['logicalId'];
      if (declared is! String) continue;
      final logicalId = declared.trim();
      if (logicalId.isEmpty) continue;
      final previous = metadataByLogicalId[logicalId];
      final previousTimestamp = previous == null
          ? null
          : _storedTimestamp(previous);
      final timestamp = _storedTimestamp(metadata);
      // Missing is not epoch zero. A valid date always outranks an undated
      // legacy alias, and equal dates keep the existing last-entry tie break.
      if (previousTimestamp == null ||
          (timestamp != null && timestamp >= previousTimestamp)) {
        metadataByLogicalId[logicalId] = metadata;
      }
    }
    return metadataByLogicalId;
  }

  DownloadProjectedArtworkAccessV2 _archiveArtworkAccess(
    DownloadArtworkObserverV2 archive,
    DownloadManagerV2 manager,
    DownloadItem row,
    LogicalDownloadRecordV2 expected,
    Map<String, dynamic> offeredMetadata,
  ) {
    if (!identical(_archiveArtwork, archive)) {
      return DownloadProjectedArtworkAccessV2.stale;
    }
    if (_isRemovalPending(row)) {
      return DownloadProjectedArtworkAccessV2.removalPending;
    }
    final records = _records;
    if (!identical(_archiveIndexedRecords, records)) {
      _archiveIndexedRecords = records;
      _archiveRecordIndex = {
        for (final record in records) record.logicalId: record,
      };
    }
    final current = _archiveRecordIndex[expected.logicalId];
    if (current == null ||
        current.taskId != expected.taskId ||
        current.generation != expected.generation ||
        current.completedAtMillis == null ||
        current.intent == DownloadUserIntent.canceled ||
        !manager.canAccessSourceDescriptor(current.sourceDescriptor)) {
      return DownloadProjectedArtworkAccessV2.stale;
    }
    final logical = current.logicalId.value;
    final metadata =
        _metadataByTaskId[logical] ??
        (_metadataByLogicalId ??= _indexMetadataByLogicalId())[logical] ??
        _metadataByTaskId[current.taskId];
    if (identical(metadata, offeredMetadata)) {
      return DownloadProjectedArtworkAccessV2.allowed;
    }
    if (metadata == null ||
        !downloadArtworkMetadataMatchesRecordV2(metadata, current)) {
      return DownloadProjectedArtworkAccessV2.stale;
    }
    Object? field(Map<String, dynamic> map, String group, String field) {
      final values = map[group];
      return values is Map ? values[field] : null;
    }

    return field(metadata, 'item', 'posterUrl') ==
                field(offeredMetadata, 'item', 'posterUrl') &&
            field(metadata, 'item', 'bannerUrl') ==
                field(offeredMetadata, 'item', 'bannerUrl') &&
            field(metadata, 'episode', 'posterUrl') ==
                field(offeredMetadata, 'episode', 'posterUrl')
        ? DownloadProjectedArtworkAccessV2.allowed
        : DownloadProjectedArtworkAccessV2.stale;
  }

  List<DownloadItem> _projectList() {
    final manager = ref.read(downloadManagerV2Provider);
    final metadataByTaskId = _metadataByTaskId;
    final metadataByLogicalId = _metadataByLogicalId ??=
        _indexMetadataByLogicalId();

    final items = <DownloadItem>[];
    final archiveArtwork = _archiveArtwork;
    List<DownloadItem>? measuredRows;
    List<
      ({
        DownloadItem row,
        LogicalDownloadRecordV2 record,
        Map<String, dynamic> metadata,
      })
    >?
    newArtwork;
    for (final record in _records) {
      if (!manager.canAccessSourceDescriptor(record.sourceDescriptor)) continue;
      final observed = manager.snapshotFor(record.logicalId);
      final snapshot = observed?.taskId == record.taskId ? observed : null;
      // A timed-out cancellation still owns its exact native writer. Keep its
      // controls reachable until terminal native state proves it has stopped.
      if (record.intent == DownloadUserIntent.canceled &&
          !_hasVisibleDownloadWriter(snapshot) &&
          !_isDownloadCleanupPending(record)) {
        continue;
      }
      final metadata =
          metadataByTaskId[record.logicalId.value] ??
          metadataByLogicalId[record.logicalId.value] ??
          metadataByTaskId[record.taskId];
      if (metadata == null || metadata['item'] is! Map) continue;

      // A legacy key may have no owner field. An explicit conflicting owner
      // must never be displayed under this writer or replaced by an old alias.
      final owner = metadata['logicalId'];
      if (owner != null &&
          (owner is! String || owner.trim() != record.logicalId.value)) {
        continue;
      }
      var parsed = _parsedMetadata[metadata];
      if (parsed == null) {
        if (_parsedMetadata.containsKey(metadata)) continue;
        parsed = _parsedMetadata[metadata] =
            _DownloadProjectionMetadata.tryParse(metadata);
        if (parsed == null) continue;
      }
      final projected = parsed.project(metadata, record, snapshot);
      if (_isRemovalPending(projected)) continue;
      items.add(projected);
      if (projected.activeConnections != 0) {
        (measuredRows ??= <DownloadItem>[]).add(projected);
      }
      if (archiveArtwork != null &&
          projected.status == TaskStatus.complete &&
          projected.mediaKind == DownloadMediaKind.videoEpisode &&
          projected.artworkMetadataVerified &&
          !archiveArtwork.hasProjected(
            record,
            posterUrl: projected.item.posterUrl,
            bannerUrl: projected.item.bannerUrl,
            episodeUrl: projected.episode?.posterUrl,
          )) {
        (newArtwork ??= []).add((
          row: projected,
          record: record,
          metadata: metadata,
        ));
      }
    }

    final additions = newArtwork;
    if (archiveArtwork != null && additions != null) {
      // Start with the newest archived rows. Direct artwork lookups in the
      // visible widgets do not enter this background queue.
      additions.sort((a, b) => b.row.timestamp.compareTo(a.row.timestamp));
      for (final entry in additions) {
        final row = entry.row;
        archiveArtwork.observeProjected(
          entry.record,
          DownloadArtworkSourceV2(
            episodeUrl: row.episode?.posterUrl,
            posterUrl: row.item.posterUrl,
            bannerUrl: row.item.bannerUrl,
            legacyTaskId: row.id,
          ),
          access: () => _archiveArtworkAccess(
            archiveArtwork,
            manager,
            row,
            entry.record,
            entry.metadata,
          ),
        );
      }
    }

    List<DownloadItem> rememberConnections(List<DownloadItem> projected) {
      _lastConnectionProjection = projected;
      final measured = measuredRows;
      _lastMeasuredConnectionRows = measured == null
          ? const []
          : projected.length == items.length
          ? measured
          : measured
                .where((row) => projected.any((shown) => identical(shown, row)))
                .toList(growable: false);
      return projected;
    }

    final reordered = _projectionOrder?.reorder(items);
    if (reordered != null) return rememberConnections(reordered);

    // Visibility, status, or timestamps changed, or this includes legacy
    // identities. Recompute the exact previous ordering/deduplication rules.
    if (items.length <= 1) {
      _projectionOrder = null;
      return rememberConnections(items);
    }
    final cacheable = items.every(
      (row) => row.logicalId?.trim().isNotEmpty == true,
    );
    final sorted = cacheable ? List<DownloadItem>.of(items) : items;
    sorted.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    // These are private, concrete projection rows. When both identities are
    // distinct, collapse's logical groups would all be singletons in this
    // exact sorted order. Keep its full fallback for either kind of collision
    // or a legacy row; task-ID collisions can also change the order.
    var unique = false;
    if (cacheable) {
      final logicalIds = <String>{};
      final taskIds = <String>{};
      unique = sorted.every(
        (row) => logicalIds.add(row.logicalId!.trim()) && taskIds.add(row.id),
      );
    }
    final ordered = _orderDownloads(
      unique ? sorted : collapseDuplicateDownloads(sorted).visible,
    );
    _projectionOrder = cacheable && ordered.length == items.length
        ? _DownloadProjectionOrder(items, ordered)
        : null;
    return rememberConnections(ordered);
  }

  List<DownloadItem> _orderDownloads(List<DownloadItem> items) {
    final active = <DownloadItem>[];
    final completed = <DownloadItem>[];
    for (final item in items) {
      if (isActiveDownloadStatus(item.status)) {
        active.add(item);
      } else {
        completed.add(item);
      }
    }
    active.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    completed.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return <DownloadItem>[...active, ...completed];
  }

  Future<void> removeDownload(DownloadItem item) async {
    if (!await removeDownloads(<DownloadItem>[item])) {
      throw StateError('Unable to delete download while it is in use');
    }
  }

  /// A retained row can suggest one directory while the archive refreshes.
  /// Require the same completed durable owner before offering the hint. The
  /// caller must still check its manifest and stop using it on a newer snapshot.
  Future<({String directory, WeakReference<Object> refreshOwner})?>
  mangaReaderDirectoryDuringRefresh(MangaChapter chapter) async {
    final archive = state;
    final owner = ref;
    if (!archive.isLoading || !archive.hasValue || archive.hasError)
      return null;
    final mangaId = chapter.mangaId.trim();
    final chapterId = chapter.id.trim();
    if (mangaId.isEmpty || chapterId.isEmpty) return null;
    final logicalId = logicalDownloadIdForMangaChapter(
      mangaId: mangaId,
      chapterId: chapterId,
    );
    final row = archive.value
        ?.where(
          (item) =>
              item.logicalId == logicalId.value &&
              item.mediaKind == DownloadMediaKind.mangaChapter &&
              item.status == TaskStatus.complete,
        )
        .firstOrNull;
    final directory = row?.destinationPath.trim() ?? '';
    if (row == null || directory.isEmpty || _isRemovalPending(row)) return null;

    try {
      final record = await owner
          .read(logicalDownloadStoreV2Provider)
          .get(logicalId);
      if (!owner.mounted ||
          !identical(archive, state) ||
          _isRemovalPending(row) ||
          record == null ||
          record.logicalId != logicalId ||
          record.mediaKind != DownloadMediaKind.mangaChapter ||
          record.mediaId.trim() != mangaId ||
          record.unitKey.trim() != chapterId ||
          record.taskId != row.id ||
          record.completedAtMillis == null ||
          record.intent == DownloadUserIntent.canceled ||
          record.destinationPath.trim() != directory ||
          !owner.read(downloadManagerV2Provider.exists) ||
          !owner
              .read(downloadManagerV2Provider)
              .canAccessSourceDescriptor(record.sourceDescriptor)) {
        return null;
      }
      return (
        directory: directory,
        refreshOwner: WeakReference<Object>(archive),
      );
    } catch (_) {
      // The regular archive lookup still owns missing or unreadable records.
      return null;
    }
  }

  Future<bool> removeDownloads(List<DownloadItem> items) async {
    if (items.isEmpty) {
      return true;
    }
    final current = List<DownloadItem>.from(state.value ?? items);
    final toRemove = _selectRemovalCandidates(items, current);
    if (toRemove == null) return false;

    final operation = Object();
    _pendingRemovalBatches[operation] = toRemove.values
        .map(_removalKey)
        .toSet();
    _forgetConnectionProjection();
    state = AsyncData(
      current.where((item) => !_isRemovalPending(item)).toList(),
    );
    try {
      final manager = ref.read(downloadManagerV2Provider);
      final storage = ref.read(storageServiceProvider);
      final droppedIds = <String>{};
      final orderedItems = toRemove.values.toList()
        ..sort(
          (a, b) => (a.logicalId?.trim().isNotEmpty == true ? 0 : 1).compareTo(
            b.logicalId?.trim().isNotEmpty == true ? 0 : 1,
          ),
        );
      // Snapshot metadata once, then register every logical stop before awaiting
      // any deletion. A freed slot must never promote another batch member.
      final metadata = _DownloadRemovalMetadata(
        await storage.getAllDownloadMetadata(),
        {
          for (final item in orderedItems)
            if (item.logicalId?.trim() case final String id when id.isNotEmpty)
              id,
        },
      );
      await Future.wait(
        orderedItems.map((item) async {
          final logical = item.logicalId?.trim();
          if (logical != null && logical.isNotEmpty) {
            final currentRecord = await ref
                .read(logicalDownloadStoreV2Provider)
                .get(DownloadLogicalId(logical));
            if (currentRecord == null ||
                !manager.canAccessSourceDescriptor(
                  currentRecord.sourceDescriptor,
                )) {
              return;
            }
            if (currentRecord.taskId != item.id) {
              droppedIds.add(item.id);
              return;
            }
            // Capture the deleted incarnation before releasing the manager queue.
            // A re-download can already have replaced this logical-key metadata
            // when delete returns, including a newly reused generation-one task.
            await manager.delete(
              DownloadLogicalId(logical),
              expectedTaskId: item.id,
            );
            for (final entry in metadata.entriesFor(logical)) {
              await storage.removeDownloadMetadataIfUnchanged(
                entry.key,
                entry.value,
              );
            }
          } else {
            final path = item.destinationPath.trim();
            if (path.isNotEmpty) {
              try {
                final file = File(path);
                if (!await manager.deleteLegacyDownloadedVideo(file)) {
                  return;
                }
              } catch (_) {
                return;
              }
            }
            await storage.removeDownloadMetadata(item.id);
          }
          droppedIds.add(item.id);
        }),
      );

      if (state.value != null) {
        _forgetConnectionProjection();
        state = AsyncData(
          state.value!.where((item) => !droppedIds.contains(item.id)).toList(),
        );
      }
      // The persisted records, not taskId tombstones, own visibility. New
      // downloads may legitimately reuse the deleted task's generation-one ID.
      return droppedIds.length == toRemove.length;
    } finally {
      _pendingRemovalBatches.remove(operation);
      if (ref.mounted) await _reloadDurableState();
    }
  }

  Future<void> pauseDownload(String taskId) async {
    final item = state.value?.where((item) => item.id == taskId).firstOrNull;
    final logical = item?.logicalId?.trim();
    if (logical == null || logical.isEmpty) return;
    final record = await ref
        .read(logicalDownloadStoreV2Provider)
        .get(DownloadLogicalId(logical));
    if (record == null || record.taskId != taskId) {
      await _reloadDurableState();
      return;
    }
    await ref
        .read(downloadManagerV2Provider)
        .pause(DownloadLogicalId(logical), expectedTaskId: taskId);
    await _reloadDurableState();
  }

  Future<void> retryDownload(String taskId) async {
    final item = state.value?.where((item) => item.id == taskId).firstOrNull;
    final logical = item?.logicalId?.trim();
    if (logical == null || logical.isEmpty) return;
    final record = await ref
        .read(logicalDownloadStoreV2Provider)
        .get(DownloadLogicalId(logical));
    if (record == null || record.taskId != taskId) {
      await _reloadDurableState();
      return;
    }
    if (record.intent == DownloadUserIntent.canceled) {
      if (record.taskId == taskId && _isDownloadCleanupPending(record)) {
        await removeDownload(item!);
      }
      return;
    }
    await ref
        .read(downloadManagerV2Provider)
        .retry(DownloadLogicalId(logical), expectedTaskId: taskId);
    await _reloadDurableState();
  }

  Future<void> resumeDownload(String taskId) async {
    final item = state.value?.where((item) => item.id == taskId).firstOrNull;
    final logical = item?.logicalId?.trim();
    if (logical == null || logical.isEmpty) return;
    final record = await ref
        .read(logicalDownloadStoreV2Provider)
        .get(DownloadLogicalId(logical));
    if (record == null || record.taskId != taskId) {
      await _reloadDurableState();
      return;
    }
    await ref
        .read(downloadManagerV2Provider)
        .resume(DownloadLogicalId(logical), expectedTaskId: taskId);
    await _reloadDurableState();
  }
}

Map<String, DownloadItem>? _selectRemovalCandidates(
  List<DownloadItem> items,
  List<DownloadItem> current,
) {
  // In a unique V2 projection, passing the existing task/logical identity
  // gate leaves exactly one possible match. Small or legacy selections use
  // the existing scan so fallback aliases still preserve snapshot order.
  if (items.length >= 16) {
    final currentByTaskId = <String, DownloadItem>{};
    final seenLogicalIds = <String>{};
    var unique = true;
    for (final item in current) {
      final logicalId = item.logicalId?.trim();
      if (logicalId == null ||
          logicalId.isEmpty ||
          !seenLogicalIds.add(logicalId) ||
          currentByTaskId.containsKey(item.id)) {
        unique = false;
        break;
      }
      currentByTaskId[item.id] = item;
    }
    if (unique) {
      final result = <String, DownloadItem>{};
      for (final requested in items) {
        final visible = currentByTaskId[requested.id];
        if (visible == null || visible.logicalId != requested.logicalId) {
          return null;
        }
        result[requested.id] = visible;
      }
      return result;
    }
  }

  if (items.any(
    (requested) => !current.any(
      (visible) =>
          visible.id == requested.id &&
          visible.logicalId == requested.logicalId,
    ),
  )) {
    return null;
  }
  final toRemove = <String, DownloadItem>{};

  for (final requested in items) {
    toRemove[requested.id] = requested;
    for (final candidate in current) {
      if (downloadsPointAtSameTarget(requested, candidate)) {
        toRemove[candidate.id] = candidate;
      }
    }
  }

  return toRemove;
}

String _trackingUrlFor(
  Map<String, dynamic> metadata,
  MultimediaItem item,
  Episode? episode,
  MangaChapter? chapter,
) {
  final raw = metadata['trackingUrl'];
  if (raw is String) {
    final stored = raw.trim();
    if (stored.isNotEmpty) return stored;
  }
  final chapterUrl = chapter?.url.trim();
  if (chapterUrl != null && chapterUrl.isNotEmpty) return chapterUrl;
  final episodeUrl = episode?.url.trim();
  if (episodeUrl != null && episodeUrl.isNotEmpty) return episodeUrl;
  return item.url.trim();
}

TaskStatus _taskStatusFor(
  LogicalDownloadRecordV2 record,
  DownloadTransportSnapshot? snapshot,
) {
  if (record.completedAtMillis != null) return TaskStatus.complete;
  final currentSnapshot = snapshot?.taskId == record.taskId ? snapshot : null;
  if (record.intent == DownloadUserIntent.canceled) {
    if (!_hasVisibleDownloadWriter(currentSnapshot)) {
      return _isDownloadCleanupPending(record)
          ? TaskStatus.failed
          : TaskStatus.canceled;
    }
    return switch (currentSnapshot?.status) {
      DownloadTransportStatus.queued => TaskStatus.enqueued,
      DownloadTransportStatus.held => TaskStatus.waitingToRetry,
      _ => TaskStatus.running,
    };
  }
  if (record.intent == DownloadUserIntent.failed) return TaskStatus.failed;
  if (record.intent == DownloadUserIntent.paused &&
      (currentSnapshot == null ||
          currentSnapshot.status == DownloadTransportStatus.paused ||
          currentSnapshot.status == DownloadTransportStatus.missing)) {
    return TaskStatus.paused;
  }

  return switch (currentSnapshot?.status) {
    DownloadTransportStatus.queued => TaskStatus.enqueued,
    DownloadTransportStatus.running => TaskStatus.running,
    DownloadTransportStatus.held => TaskStatus.waitingToRetry,
    DownloadTransportStatus.paused => TaskStatus.paused,
    DownloadTransportStatus.failed => TaskStatus.failed,
    DownloadTransportStatus.missing => TaskStatus.failed,
    DownloadTransportStatus.canceled => TaskStatus.canceled,
    // Package completion is not a logical completion until the V2 integrity
    // gate persists completedAtMillis.
    DownloadTransportStatus.complete => TaskStatus.running,
    null => TaskStatus.enqueued,
  };
}

bool _isDownloadCleanupPending(LogicalDownloadRecordV2 record) =>
    record.intent == DownloadUserIntent.canceled &&
    record.failureCategory == DownloadFailureCategory.filesystem;

bool _hasVisibleDownloadWriter(DownloadTransportSnapshot? snapshot) =>
    snapshot != null &&
    (snapshot.status == DownloadTransportStatus.queued ||
        snapshot.status == DownloadTransportStatus.running ||
        snapshot.status == DownloadTransportStatus.held ||
        (snapshot.activeConnections ?? 0) > 0);

double _progressFor(
  LogicalDownloadRecordV2 record,
  DownloadTransportSnapshot? snapshot,
) {
  if (record.completedAtMillis != null) return 1;
  final progress = snapshot?.taskId == record.taskId
      ? snapshot?.progress ?? 0
      : 0;
  return progress.clamp(0.0, 1.0).toDouble();
}

DownloadTaskPresentation _presentationTaskFor(
  LogicalDownloadRecordV2 record, {
  required String trackingUrl,
}) {
  return _presentationTask(
    taskId: record.taskId,
    destinationPath: record.destinationPath,
    trackingUrl: trackingUrl,
    parallelChunks: record.parallelChunks,
  );
}

DownloadTaskPresentation _presentationTask({
  required String taskId,
  required String destinationPath,
  required String trackingUrl,
  required int parallelChunks,
}) {
  final directory = p.dirname(destinationPath) == '.'
      ? ''
      : p.dirname(destinationPath);
  final filename = p.basename(destinationPath);
  final url = trackingUrl.isNotEmpty
      ? trackingUrl
      : 'https://animewitcher.invalid/$taskId';

  return DownloadTaskPresentation(
    taskId: taskId,
    url: url,
    filename: filename,
    directory: directory,
    metaData: trackingUrl,
    chunks: parallelChunks > 1 ? parallelChunks : 1,
  );
}
