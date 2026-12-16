import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path/path.dart' as p;

import '../../network/poster_cache.dart';
import '../../storage/application_support.dart';
import '../../utils/download_artwork_http.dart';
import '../../utils/image_fallbacks.dart';
import '../../utils/local_file_io.dart';
import 'download_continued_processing_v2.dart';
import 'download_v2_models.dart';
import 'download_v2_identity.dart';
import 'manga_chapter_manifest_v2.dart';

enum DownloadArtworkKindV2 { episode, poster }

/// One private copy per logical download avoids a shared-poster deletion race.
/// This storage has no image-cache TTL and never owns the downloaded video.
final class DownloadArtworkStoreV2 {
  DownloadArtworkStoreV2({
    Future<Directory> Function()? supportDirectory,
    Future<File?> Function(String)? cachedFileForUrl,
    Future<List<int>?> Function(Uri)? fetchBytes,
    Future<void> Function(File temporary, String targetPath)? publishFile,
  }) : _supportDirectory = supportDirectory ?? localApplicationSupport,
       _cachedFileForUrl = cachedFileForUrl ?? _cachedFile,
       _fetchBytes = fetchBytes,
       _publishFile =
           publishFile ??
           ((file, path) async {
             await runLocalFileIo(() => file.renameSync(path));
           });

  static const int _maxBytes = 10 * 1024 * 1024;
  static const Duration _fetchTimeout = Duration(seconds: 20);
  final Future<Directory> Function() _supportDirectory;
  final Future<File?> Function(String) _cachedFileForUrl;
  final Future<List<int>?> Function(Uri)? _fetchBytes;
  final Future<void> Function(File, String) _publishFile;
  final Map<String, int> _deletionEpochs = <String, int>{};
  final Map<String, _ArtworkWriteV2> _writes = <String, _ArtworkWriteV2>{};
  final Map<String, Future<void>> _publications = <String, Future<void>>{};
  final Map<String, Future<void>> _deletions = <String, Future<void>>{};
  int _activeFetches = 0;
  final Queue<Completer<void>> _fetchWaiters = Queue<Completer<void>>();

  int _epochFor(String logicalId) => _deletionEpochs[logicalId] ?? 0;

  static Directory? _childDirectory(
    Directory parent,
    String leaf, {
    required bool create,
  }) {
    final directory = Directory(p.join(parent.path, leaf));
    var type = FileSystemEntity.typeSync(directory.path, followLinks: false);
    if (type == FileSystemEntityType.notFound && create) {
      directory.createSync();
      type = FileSystemEntity.typeSync(directory.path, followLinks: false);
    }
    if (type != FileSystemEntityType.directory ||
        !p.equals(directory.resolveSymbolicLinksSync(), directory.path)) {
      return null;
    }
    return directory;
  }

  static Directory? _ownedDirectorySync(
    Directory directory,
    String logicalId, {
    required bool create,
  }) {
    directory.createSync(recursive: true);
    final support = Directory(directory.resolveSymbolicLinksSync());
    final root = _childDirectory(
      support,
      'download_artwork_v2',
      create: create,
    );
    if (root == null) return null;
    return _childDirectory(
      root,
      sha256.convert(utf8.encode(logicalId)).toString(),
      create: create,
    );
  }

  Future<Directory?> _ownedDirectory(
    String logicalId, {
    bool create = false,
  }) async {
    if (kIsWeb || logicalId.trim().isEmpty) return null;
    final directory = await _supportDirectory().timeout(_fetchTimeout);
    return runLocalFileIo(
      () => _ownedDirectorySync(directory, logicalId, create: create),
    );
  }

  Future<File?> legacyFileFor(String taskId) async {
    if (kIsWeb || taskId.trim().isEmpty) return null;
    try {
      final supportDirectory = await _supportDirectory().timeout(_fetchTimeout);
      return await runLocalFileIo(() {
        supportDirectory.createSync(recursive: true);
        final support = supportDirectory.resolveSymbolicLinksSync();
        final directory = Directory(p.join(support, 'download_episode_artwork'));
        final type = FileSystemEntity.typeSync(
          directory.path,
          followLinks: false,
        );
        if (type != FileSystemEntityType.notFound &&
            (type != FileSystemEntityType.directory ||
                !p.equals(
                  directory.resolveSymbolicLinksSync(),
                  directory.path,
                ))) {
          return null;
        }
        final key = sha1.convert(taskId.codeUnits).toString();
        return File(p.join(directory.path, '$key.img'));
      });
    } catch (_) {
      return null;
    }
  }

  Future<bool> _validImage(File file) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file)
      return false;
    final length = await file.length();
    return length > 0 && length <= _maxBytes && await isMangaPageImageV2(file);
  }

  Future<File?> existingLegacy(String taskId) async {
    try {
      final file = await legacyFileFor(taskId);
      if (file == null) return null;
      return await runLocalFileIo(() => _verifiedImageSync(file));
    } catch (_) {
      return null;
    }
  }

  Future<File?> existing(String logicalId, DownloadArtworkKindV2 kind) async {
    try {
      // Do not validate bytes while an obsolete publication is settling.
      await _waitForPublication(logicalId);
      if (kIsWeb || logicalId.trim().isEmpty) return null;
      final support = await _supportDirectory().timeout(_fetchTimeout);
      return await runLocalFileIo(
        () => _existingSync(support, logicalId, kind),
      );
    } catch (_) {
      return null;
    }
  }

  /// Read the first owned image for an archive group with one path-provider
  /// call and one I/O job. Pending publications use the existing serialized
  /// per-task path, preserving first-match ownership and ordering.
  Future<File?> firstExisting(
    Iterable<String> logicalIds,
    DownloadArtworkKindV2 kind,
  ) async {
    if (kIsWeb) return null;
    final ids = {
      for (final id in logicalIds)
        if (id.trim().isNotEmpty) id,
    };
    if (ids.isEmpty) return null;

    Future<File?> individually() async {
      for (final id in ids) {
        final file = await existing(id, kind);
        if (file != null) return file;
      }
      return null;
    }

    if (ids.any(_publications.containsKey)) return individually();
    try {
      final support = await _supportDirectory().timeout(_fetchTimeout);
      if (ids.any(_publications.containsKey)) return individually();
      return await runLocalFileIo(() {
        for (final id in ids) {
          try {
            final file = _existingSync(support, id, kind);
            if (file != null) return file;
          } catch (_) {
            // A malformed or unavailable owner cannot mask the next one.
          }
        }
        return null;
      });
    } catch (_) {
      return null;
    }
  }

  static File? _existingSync(
    Directory support,
    String logicalId,
    DownloadArtworkKindV2 kind,
  ) {
    final directory = _ownedDirectorySync(support, logicalId, create: false);
    if (directory == null) return null;
    return _verifiedImageSync(File(p.join(directory.path, '${kind.name}.img')));
  }

  static File? _verifiedImageSync(File file) {
    if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    final length = file.lengthSync();
    if (length <= 0 || length > _maxBytes) return null;
    final input = file.openSync();
    try {
      return isMangaPageImageHeaderV2(input.readSync(64)) ? file : null;
    } finally {
      input.closeSync();
    }
  }

  Future<File?> ensure({
    required String logicalId,
    required DownloadArtworkKindV2 kind,
    String? url,
    Iterable<String?> fallbackUrls = const [],
    String? legacyTaskId,
  }) => _ensure(
    logicalId: logicalId,
    kind: kind,
    url: url,
    fallbackUrls: fallbackUrls,
    legacyTaskId: legacyTaskId,
    epoch: _epochFor(logicalId),
    alive: () => true,
  );

  Future<File?> _ensure({
    required String logicalId,
    required DownloadArtworkKindV2 kind,
    required int epoch,
    required bool Function() alive,
    String? url,
    Iterable<String?> fallbackUrls = const [],
    String? legacyTaskId,
  }) async {
    bool allowed() => alive() && _epochFor(logicalId) == epoch;
    if (kIsWeb || logicalId.trim().isEmpty || !allowed()) return null;
    await _deletions[logicalId];
    if (!allowed()) return null;
    final saved = await existing(logicalId, kind);
    if (!allowed()) return null;
    if (saved != null) return saved;
    final key = '$logicalId:${kind.name}';
    // Snapshot the incoming iterable before waiting, as before. Successful
    // shared writes never need to parse or deduplicate their alternative URLs.
    final requestedUrls = [url, ...fallbackUrls];
    Set<String> normalizedCandidates() => {
      for (final value in requestedUrls)
        if (AppImageFallbacks.optional(value) case final String normalized)
          normalized,
    };
    final pending = _writes[key];
    if (pending != null && pending.allowed()) {
      final result = await pending.future;
      if (!allowed()) return null;
      if (result != null ||
          normalizedCandidates().every(pending.candidates.contains)) {
        return result;
      }
      if (identical(_writes[key], pending)) _writes.remove(key);
      return _ensure(
        logicalId: logicalId,
        kind: kind,
        epoch: epoch,
        alive: alive,
        url: url,
        fallbackUrls: fallbackUrls,
        legacyTaskId: legacyTaskId,
      );
    }
    final candidates = normalizedCandidates();
    final operation = _persist(
      logicalId,
      kind,
      candidates,
      legacyTaskId,
      allowed,
    );
    final write = _ArtworkWriteV2(operation, allowed, candidates);
    _writes[key] = write;
    try {
      return await operation;
    } finally {
      if (identical(_writes[key], write)) _writes.remove(key);
    }
  }

  Future<File?> _persist(
    String logicalId,
    DownloadArtworkKindV2 kind,
    Set<String> candidates,
    String? legacyTaskId,
    bool Function() allowed,
  ) async {
    Directory? staging;
    Future<File?> stageAndPublish(Future<bool> Function(File) stage) async {
      if (!allowed()) return null;
      final directory = await _ownedDirectory(logicalId, create: true);
      if (!allowed() || directory == null) return null;
      if (staging == null) {
        if (!allowed() || await _ownedDirectory(logicalId) == null) return null;
        staging = await directory.createTemp('.artwork-');
      }
      if (!allowed() || !await _ownedStaging(logicalId, staging!)) return null;
      final temporary = File(p.join(staging!.path, 'pending.img'));
      if (!await stage(temporary) ||
          !allowed() ||
          !await _validImage(temporary)) {
        return null;
      }
      return _publish(
        logicalId,
        temporary,
        File(p.join(directory.path, '${kind.name}.img')),
        allowed,
      );
    }

    Future<File?> publishBytes(List<int>? bytes) async {
      if (bytes == null || bytes.isEmpty || bytes.length > _maxBytes) {
        return null;
      }
      return stageAndPublish((temporary) async {
        await temporary.writeAsBytes(bytes, flush: true);
        return true;
      });
    }

    Future<File?> publishLocal(File file) =>
        stageAndPublish((temporary) => _stageLocalCopy(file, temporary, allowed));

    try {
      if (kind == DownloadArtworkKindV2.episode && legacyTaskId != null) {
        final legacy = await existingLegacy(legacyTaskId);
        if (legacy != null) {
          final saved = await publishLocal(legacy);
          if (saved != null) return saved;
        }
      }
      // Exhaust known disk copies before any request to a router without Internet.
      for (final remote in candidates) {
        if (!allowed()) return null;
        try {
          final cached = await _cachedFileForUrl(remote)
              .timeout(const Duration(seconds: 2));
          if (cached != null && await _validImage(cached)) {
            final saved = await publishLocal(cached);
            if (saved != null) return saved;
          }
        } catch (_) {
          // Try the next already-cached candidate.
        }
      }
      for (final remote in candidates) {
        if (!allowed()) return null;
        final uri = Uri.tryParse(remote);
        if (uri == null ||
            (uri.scheme != 'https' && uri.scheme != 'http') ||
            uri.host.isEmpty)
          continue;
        try {
          final fetch = _fetchBytes;
          final saved = fetch == null
              ? await stageAndPublish((temporary) async {
                  return await _fetchLimited(
                        () => downloadArtworkResponseToStage(
                          uri,
                          temporary,
                          maxBytes: _maxBytes,
                          timeout: _fetchTimeout,
                          allowed: allowed,
                          acceptsHeader: isMangaPageImageHeaderV2,
                        ),
                        allowed,
                      ) ??
                      false;
                })
              : await publishBytes(
                  await _fetchLimited(
                    () => fetch(uri).timeout(_fetchTimeout),
                    allowed,
                  ),
                );
          if (saved != null) return saved;
        } catch (_) {
          // Missing or invalid artwork must not prevent the next fallback.
        }
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      if (staging != null) {
        try {
          if (await _ownedStaging(logicalId, staging!))
            await staging!.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  Future<bool> _ownedStaging(String logicalId, Directory staging) async {
    if (kIsWeb || logicalId.trim().isEmpty) return false;
    final support = await _supportDirectory().timeout(_fetchTimeout);
    return runLocalFileIo(() {
      // Validate the parent and staging directories in the same worker job.
      // Keep every no-follow and canonical-path ownership check before use.
      final parent = _ownedDirectorySync(support, logicalId, create: false);
      return parent != null &&
          p.equals(parent.path, staging.parent.path) &&
          FileSystemEntity.typeSync(staging.path, followLinks: false) ==
              FileSystemEntityType.directory &&
          p.equals(staging.resolveSymbolicLinksSync(), staging.path);
    });
  }

  Future<void> _waitForPublication(String logicalId) =>
      _publications[logicalId] ?? Future<void>.value();

  Future<File?> _publish(
    String logicalId,
    File temporary,
    File target,
    bool Function() allowed,
  ) {
    final previous = _waitForPublication(logicalId);
    final operation = previous.then<File?>((_) async {
      final directory = await _ownedDirectory(logicalId);
      if (!allowed() ||
          directory == null ||
          !p.equals(directory.path, target.parent.path) ||
          !await _ownedStaging(logicalId, temporary.parent))
        return null;
      final type = await localPathType(target.path);
      // Check after the last awaited stat, immediately before issuing rename.
      if (!allowed() ||
          (type != FileSystemEntityType.notFound &&
              type != FileSystemEntityType.file))
        return null;
      await _publishFile(temporary, target.path);
      if (allowed()) return target;
      // Keep the publication lock while removing our obsolete just-published
      // bytes. A replacement or deletion cannot race this cleanup.
      final checked = await _ownedDirectory(logicalId);
      if (checked != null &&
          p.equals(checked.path, target.parent.path) &&
          await localPathType(target.path) ==
              FileSystemEntityType.file) {
        await localDelete(target);
      }
      return null;
    });
    final barrier = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _publications[logicalId] = barrier;
    return operation.whenComplete(() {
      if (identical(_publications[logicalId], barrier))
        _publications.remove(logicalId);
    });
  }

  Future<void> delete(String logicalId, {String? legacyTaskId}) {
    // Fence queued jobs before any path lookup or filesystem await.
    _deletionEpochs[logicalId] = _epochFor(logicalId) + 1;
    final previous = _deletions[logicalId] ?? Future<void>.value();
    final operation = previous.then((_) async {
      try {
        // Fetches never hold this barrier; only an already-issued publication.
        await _waitForPublication(logicalId);
        final directory = await _ownedDirectory(logicalId);
        if (directory != null) {
          await localDelete(directory, recursive: true);
        }
        if (legacyTaskId != null) {
          final legacy = await legacyFileFor(legacyTaskId);
          if (legacy != null &&
              await localPathType(legacy.path) ==
                  FileSystemEntityType.file) {
            await localDelete(legacy);
          }
        }
      } catch (_) {}
    });
    _deletions[logicalId] = operation;
    return operation.whenComplete(() {
      if (identical(_deletions[logicalId], operation))
        _deletions.remove(logicalId);
    });
  }

  Future<T?> _fetchLimited<T>(
    Future<T?> Function() fetch,
    bool Function() allowed,
  ) async {
    if (_activeFetches >= 2) {
      final ready = Completer<void>();
      _fetchWaiters.add(ready);
      await ready.future;
    } else {
      _activeFetches++;
    }
    try {
      if (!allowed()) return null;
      return await fetch();
    } finally {
      if (_fetchWaiters.isNotEmpty) {
        // Transfer this permit directly to the oldest waiter.
        _fetchWaiters.removeFirst().complete();
      } else {
        _activeFetches--;
      }
    }
  }

  static Future<File?> _cachedFile(String url) async {
    for (final cache in [DefaultCacheManager(), posterCacheManager]) {
      try {
        final file =
            (await cache
                    .getFileFromCache(url)
                    .timeout(const Duration(seconds: 1)))
                ?.file;
        if (file != null && await matchesDownloadArtworkCacheFile(file, _maxBytes)) {
          return file;
        }
      } catch (_) {}
    }
    return null;
  }

  static Future<bool> _stageLocalCopy(
    File source,
    File target,
    bool Function() allowed,
  ) async {
    final output = await target.open(mode: FileMode.writeOnly);
    var length = 0;
    try {
      // Staging is set up after the earlier image check. Refuse a source
      // that ceased to be a regular file while those checks were pending.
      if (!allowed() ||
          await FileSystemEntity.type(source.path, followLinks: false) !=
              FileSystemEntityType.file) {
        return false;
      }
      // Await each write before requesting more input: do not accumulate a
      // full image or concatenate its chunks on the calling isolate.
      await for (final chunk in source.openRead()) {
        if (!allowed() || chunk.length > _maxBytes - length) return false;
        await output.writeFrom(chunk);
        length += chunk.length;
      }
      if (length == 0 || !allowed()) return false;
      await output.flush();
      return true;
    } finally {
      await output.close();
    }
  }


}

final downloadArtworkStoreV2 = DownloadArtworkStoreV2();

/// Check a shared Flutter-cache candidate. Like the former exists/length
/// reads, this follows a cached alias; the later staging copy still refuses
/// symlinks before publishing anything to the owned download artwork store.
Future<bool> matchesDownloadArtworkCacheFile(File file, int maximumBytes) async {
  final stat = await file.stat();
  return stat.type == FileSystemEntityType.file &&
      stat.size <= maximumBytes &&
      await isMangaPageImageV2(file);
}

Future<void> deleteDownloadArtworkV2(
  String logicalId, {
  String? legacyTaskId,
}) => downloadArtworkStoreV2.delete(logicalId, legacyTaskId: legacyTaskId);

/// Legacy artwork is never assigned from a title, URL alias, or record-supplied
/// variant. Its saved metadata must independently identify this exact record.
bool downloadArtworkMetadataMatchesRecordV2(
  Map<String, dynamic> metadata,
  LogicalDownloadRecordV2 record,
) {
  final declared = metadata['logicalId'];
  if (declared != null) {
    return declared is String && declared.trim() == record.logicalId.value;
  }
  if (record.mediaKind != DownloadMediaKind.videoEpisode) return false;
  final rawItem = metadata['item'];
  final variant = metadata['variantKey'];
  final unit = metadata['trackingUrl'];
  if (rawItem is! Map ||
      variant is! String ||
      variant.trim().isEmpty ||
      unit is! String ||
      unit.trim().isEmpty)
    return false;
  final tmdb = rawItem['tmdbId'];
  final imdb = rawItem['imdbId'];
  final url = rawItem['url'];
  final media = tmdb != null
      ? tmdb.toString().trim()
      : imdb is String && imdb.trim().isNotEmpty
      ? imdb.trim()
      : url is String
      ? url.trim()
      : '';
  if (media.isEmpty ||
      media != record.mediaId ||
      unit.trim() != record.unitKey ||
      variant.trim() != record.variantKey)
    return false;
  return logicalDownloadIdFor(
        animeId: media,
        episodeKey: unit,
        variantKey: variant,
      ) ==
      record.logicalId;
}

final class DownloadArtworkSourceV2 {
  const DownloadArtworkSourceV2({
    this.episodeUrl,
    this.posterUrl,
    this.bannerUrl,
    this.legacyTaskId,
  });
  final String? episodeUrl;
  final String? bannerUrl;
  final String? posterUrl;
  final String? legacyTaskId;
}

/// Current permission for one observer-owned archive offer.
enum DownloadProjectedArtworkAccessV2 { allowed, removalPending, stale }

typedef _ArtworkObservationKey = (
  String logicalId,
  int generation,
  int epoch,
  bool complete,
);

/// Capture is independent of screen lifetime and never delays a video slot.
/// Metadata is read once on first active and once on completed/recovered state.
final class DownloadArtworkObserverV2
    implements DownloadPresentationObserverV2 {
  DownloadArtworkObserverV2({
    required Future<DownloadArtworkSourceV2?> Function(LogicalDownloadRecordV2)
    sourceFor,
    DownloadArtworkStoreV2? store,
    DateTime Function()? now,
  }) : _sourceFor = sourceFor,
       _store = store ?? downloadArtworkStoreV2,
       _now = now ?? DateTime.now,
       _parallelJobs = 2;

  /// Backfill while native transport initializes without flooding local I/O.
  /// One image at a time leaves room for direct artwork reads and fetches.
  DownloadArtworkObserverV2.forArchiveProjection()
    : _sourceFor = null,
      _store = downloadArtworkStoreV2,
      _now = DateTime.now,
      _parallelJobs = 1;

  final Future<DownloadArtworkSourceV2?> Function(LogicalDownloadRecordV2)?
  _sourceFor;
  final int _parallelJobs;
  final DownloadArtworkStoreV2 _store;
  final _seen = <_ArtworkObservationKey>{};
  final _projectedTasks = <String, _ProjectedArtworkOfferV2>{};
  final DateTime Function() _now;
  final _retryAfter = <_ArtworkObservationKey, DateTime>{};
  final Queue<_ArtworkJobV2> _queue = Queue<_ArtworkJobV2>();
  int _active = 0;
  final Set<_ArtworkJobV2> _activeJobs = <_ArtworkJobV2>{};
  bool _disposed = false;

  @override
  Future<void> observe(
    LogicalDownloadRecordV2 record,
    DownloadTransportSnapshot snapshot,
  ) {
    if (_disposed ||
        record.mediaKind != DownloadMediaKind.videoEpisode ||
        snapshot.taskId != record.taskId)
      return Future<void>.value();
    final complete = record.completedAtMillis != null;
    if (!complete &&
        snapshot.status != DownloadTransportStatus.queued &&
        snapshot.status != DownloadTransportStatus.running &&
        snapshot.status != DownloadTransportStatus.held)
      return Future<void>.value();
    return _offer(record, complete);
  }

  _ArtworkObservationKey _keyFor(
    LogicalDownloadRecordV2 record,
    bool complete,
  ) => (
    record.logicalId.value,
    record.generation,
    _store._epochFor(record.logicalId.value),
    complete,
  );

  bool hasProjected(
    LogicalDownloadRecordV2 record, {
    required String? posterUrl,
    required String? bannerUrl,
    required String? episodeUrl,
  }) {
    final old = _projectedTasks[record.taskId];
    return old != null &&
        old.key.$1 == record.logicalId.value &&
        old.key.$2 == record.generation &&
        old.key.$3 == _store._epochFor(record.logicalId.value) &&
        old.source.posterUrl == posterUrl &&
        old.source.bannerUrl == bannerUrl &&
        old.source.episodeUrl == episodeUrl;
  }

  void observeProjected(
    LogicalDownloadRecordV2 record,
    DownloadArtworkSourceV2 source, {
    required DownloadProjectedArtworkAccessV2 Function() access,
  }) {
    if (_disposed ||
        record.mediaKind != DownloadMediaKind.videoEpisode ||
        record.completedAtMillis == null) {
      return;
    }
    unawaited(_offer(record, true, source: source, projectedAccess: access));
  }

  Future<void> _offer(
    LogicalDownloadRecordV2 record,
    bool complete, {
    DownloadArtworkSourceV2? source,
    DownloadProjectedArtworkAccessV2 Function()? projectedAccess,
  }) {
    final key = _keyFor(record, complete);
    _ProjectedArtworkOfferV2? projection;
    if (source != null) {
      if (hasProjected(
        record,
        posterUrl: source.posterUrl,
        bannerUrl: source.bannerUrl,
        episodeUrl: source.episodeUrl,
      )) {
        return Future<void>.value();
      }
      projection = _ProjectedArtworkOfferV2(key, source);
      _projectedTasks[record.taskId] = projection;
    } else {
      final retryAt = _retryAfter[key];
      if (retryAt != null && _now().isBefore(retryAt)) {
        return Future<void>.value();
      }
      if (!_seen.add(key)) return Future<void>.value();
      _retryAfter.remove(key);
    }
    final job = _ArtworkJobV2(
      record,
      key.$3,
      key,
      projection,
      projectedAccess,
    );
    _queue.add(job);
    _drain();
    return job.finished.future;
  }

  void _drain() {
    while (!_disposed && _active < _parallelJobs && _queue.isNotEmpty) {
      final job = _queue.removeFirst();
      _active++;
      _activeJobs.add(job);
      unawaited(
        _capture(job).whenComplete(() {
          _active--;
          _activeJobs.remove(job);
          job.finished.complete();
          _drain();
        }),
      );
    }
  }

  Future<void> _capture(_ArtworkJobV2 job) async {
    final projection = job.projection;
    bool alive() {
      if (_disposed ||
          _store._epochFor(job.record.logicalId.value) != job.epoch) {
        return false;
      }
      if (projection != null) {
        final taskId = job.record.taskId;
        if (!identical(_projectedTasks[taskId], projection)) return false;
        final access = job.projectedAccess!.call();
        if (access == DownloadProjectedArtworkAccessV2.removalPending &&
            identical(_projectedTasks[taskId], projection)) {
          // A refused removal can restore this same generation and epoch.
          // Let its durable reload re-offer it, without reviving this job.
          _projectedTasks.remove(taskId);
        }
        return access == DownloadProjectedArtworkAccessV2.allowed;
      }
      return true;
    }

    var retained = false;
    final fromProjection = projection != null;
    try {
      if (!alive()) return;
      final source =
          projection?.source ??
          await _sourceFor
              ?.call(job.record)
              .timeout(const Duration(seconds: 20));
      if (!alive() || source == null) return;
      retained = true;
      final kinds = fromProjection
          ? const [DownloadArtworkKindV2.poster, DownloadArtworkKindV2.episode]
          : DownloadArtworkKindV2.values;
      for (final kind in kinds) {
        if (!alive()) return;
        final isEpisode = kind == DownloadArtworkKindV2.episode;
        final saved = await _store._ensure(
          logicalId: job.record.logicalId.value,
          kind: kind,
          epoch: job.epoch,
          alive: alive,
          url: isEpisode ? source.episodeUrl : source.posterUrl,
          fallbackUrls: isEpisode
              ? [source.bannerUrl, source.posterUrl]
              : const [],
          legacyTaskId: source.legacyTaskId,
        );
        if (saved == null &&
            ((isEpisode &&
                    (AppImageFallbacks.optional(source.episodeUrl) != null ||
                        AppImageFallbacks.optional(source.bannerUrl) !=
                            null)) ||
                AppImageFallbacks.optional(source.posterUrl) != null)) {
          retained = false;
        }
      }
    } catch (_) {
      retained = false;
      // Artwork cannot fail a transfer or leak async errors.
    } finally {
      if (!fromProjection && !retained && alive()) {
        _seen.remove(job.key);
        _retryAfter[job.key] = _now().add(const Duration(seconds: 30));
      }
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    // The final in-flight lookup can outlive this observer. It cannot consume
    // or repopulate these indexes after disposal.
    _seen.clear();
    _projectedTasks.clear();
    _retryAfter.clear();
    while (_queue.isNotEmpty) {
      _queue.removeFirst().finished.complete();
    }
    await Future.wait(
      _activeJobs
          .map((job) => _store._waitForPublication(job.record.logicalId.value))
          .toList(growable: false),
    );
  }
}

final class _ArtworkWriteV2 {
  const _ArtworkWriteV2(this.future, this.allowed, this.candidates);
  final Set<String> candidates;
  final Future<File?> future;
  final bool Function() allowed;
}

final class _ProjectedArtworkOfferV2 {
  _ProjectedArtworkOfferV2(this.key, this.source);

  final _ArtworkObservationKey key;
  final DownloadArtworkSourceV2 source;
}

final class _ArtworkJobV2 {
  _ArtworkJobV2(
    this.record,
    this.epoch,
    this.key,
    this.projection,
    this.projectedAccess,
  );
  final _ArtworkObservationKey key;
  final LogicalDownloadRecordV2 record;
  final int epoch;
  final _ProjectedArtworkOfferV2? projection;
  final DownloadProjectedArtworkAccessV2 Function()? projectedAccess;
  final Completer<void> finished = Completer<void>();
}
