import 'dart:io';
import 'dart:convert';
import 'dart:async';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/account/account_providers.dart';
import '../../../core/services/download_v2/download_file_planner_v2.dart';
import '../../../core/services/download_v2/download_integrity_verifier_v2.dart';
import '../../../core/services/download_v2/download_v2_identity.dart';
import '../../../core/services/download_v2/download_v2_models.dart';
import '../../../core/services/download_v2/download_v2_provider.dart';
import '../../library/presentation/download_playback_catalog.dart';
import '../../library/presentation/downloads_provider.dart';

part 'downloaded_file_provider.g.dart';

String downloadedFileKey(MultimediaItem item, {Episode? episode}) {
  final url = episode?.url ?? item.url;
  final scope = downloadProviderScopeV2(item.provider);
  return downloadedFileKeyInScope(url, providerScope: scope);
}

String downloadedFileKeyInScope(String url, {required String? providerScope}) =>
    providerScope == null ? url : jsonEncode([providerScope, url]);

/// A checked file selected for this episode, not a provider fallback. The
/// controller must still find a valid local file when it commits the switch.
final class SavedEpisodePlaybackSource extends StreamResult {
  const SavedEpisodePlaybackSource(String url)
    : super(url: url, source: 'محلي');
}

/// Tracks completed files from V2 logical records only.
@Riverpod(keepAlive: true)
class DownloadedFiles extends _$DownloadedFiles {
  var _pendingChecks = <String, _FileCheck>{};
  final _latestChecks = <String, _FileCheck>{};
  int _generation = 0;

  @override
  Map<String, File?> build() {
    ref.watch(accountDataRevisionProvider);
    _generation++;
    ref.onDispose(() => _generation++);
    return const <String, File?>{};
  }

  Future<File?> resolveFile(
    MultimediaItem item, {
    Episode? episode,
    String? logicalId,
  }) {
    return _resolveFileForKey(
      episode?.url ?? item.url,
      logicalId: logicalId,
      providerId: item.provider,
      implicitWork: logicalId == null ? item : null,
    );
  }

  Future<File?> resolveFileForTrackingUrl(
    String trackingUrl, {
    required MultimediaItem item,
    Episode? episode,
  }) {
    final key = trackingUrl.trim();
    return _resolveFileForKey(
      key.isNotEmpty ? key : (episode?.url ?? item.url),
      providerId: item.provider,
      implicitWork: item,
    );
  }

  /// Resolve an in-player choice using its original episode identity. Older
  /// saved files may have a different durable unit key in the archive.
  Future<File?> resolveEpisodeFileForPlayback(
    MultimediaItem item, {
    Episode? episode,
  }) async {
    final owner = ref;
    final canonical = await resolveFile(item, episode: episode);
    if (canonical != null ||
        episode == null ||
        !owner.mounted ||
        !owner.read(downloadsProvider.exists)) {
      return canonical;
    }

    // The archive that launched the player already has this sidecar
    // projection. Do not start the download manager or wait for hydration.
    final snapshot = owner.read(downloadsProvider);
    final downloads = snapshot.asData?.value;
    if (downloads == null || snapshot.isLoading || snapshot.hasError) {
      return null;
    }
    final row = savedEpisodeAliasForPlayback(item, episode, downloads);
    if (row == null) return null;

    final id = DownloadLogicalId(row.logicalId!.trim());
    final record = await owner.read(logicalDownloadStoreV2Provider).get(id);
    if (record == null ||
        !owner.mounted ||
        record.taskId != row.id ||
        record.intent == DownloadUserIntent.canceled ||
        !_matchesPlaybackWork(record.mediaId, item) ||
        !_matchesPlaybackWork(record.mediaId, row.item) ||
        !owner.read(downloadManagerV2Provider.exists) ||
        !owner
            .read(downloadManagerV2Provider)
            .canAccessSourceDescriptor(record.sourceDescriptor)) {
      return null;
    }
    final file = await _resolveFileForKey(
      row.trackingUrl,
      logicalId: id.value,
      providerId: item.provider,
      sharedRecords: [record],
    );
    return owner.mounted ? file : null;
  }

  Future<File?> _resolveFileForKey(
    String key, {
    String? logicalId,
    String? providerId,
    MultimediaItem? implicitWork,
    List<LogicalDownloadRecordV2>? sharedRecords,
    DownloadCardIntegritySessionV2 Function(DownloadIntegrityVerifierV2)?
    sharedIntegrity,
    Future<String> Function(String) resolveDestination =
        absoluteDownloadDestinationPathV2,
  }) async {
    final selected = logicalId?.trim();
    if (selected != null && selected.isEmpty) return null;
    final unitKey = key.trim();
    // Completed playback depends only on durable local metadata and bytes,
    // never on transport startup or remote download recovery.
    final store = ref.read(logicalDownloadStoreV2Provider);
    final verifier = ref.read(downloadIntegrityVerifierV2Provider);
    final records = sharedRecords ?? await store.all();

    late final requestedScope = downloadProviderScopeV2(providerId);
    String? lastProvider;
    String? lastScope;
    var haveScope = false;
    bool sameProvider(String? other) {
      // Identical raw IDs are necessarily equivalent, no digest needed.
      if (other == providerId) return true;
      if (!haveScope || lastProvider != other) {
        haveScope = true;
        lastProvider = other;
        lastScope = downloadProviderScopeV2(other);
      }
      return lastScope == requestedScope;
    }

    final matching = records
        .where(
          (record) =>
              record.mediaKind == DownloadMediaKind.videoEpisode &&
              record.completedAtMillis != null &&
              record.unitKey.trim() == unitKey &&
              (selected == null || record.logicalId.value == selected) &&
              sameProvider(record.sourceDescriptor['providerId']?.toString()),
        )
        .toList(growable: false);
    if (matching.isEmpty) return null;

    Future<File?> verifiedFile(LogicalDownloadRecordV2 record) async {
      // completedAtMillis is a logical claim, not sufficient byte evidence.
      // Re-check the final artifact through the same V2 integrity authority
      // before returning it to playback.
      final path = await resolveDestination(record.destinationPath);
      final file = File(path);
      final result = await (
        sharedIntegrity?.call(verifier).verify(
              file,
              expectedBytes: record.expectedBytes,
            ) ??
        verifier.verify(file, expectedBytes: record.expectedBytes)
      );
      return result.isValid ? file : null;
    }

    Future<File?> firstVerified(List<LogicalDownloadRecordV2> eligible) async {
      if (eligible.isEmpty) return null;
      final newest = _uniqueNewestFileIndex(eligible);
      if (newest != null) {
        final file = await verifiedFile(eligible[newest]);
        if (file != null || eligible.length == 1) return file;
      }
      // A tie or invalid newest file falls back to the exact previous order.
      // In the latter case the unique newest record occupies index zero.
      eligible.sort((a, b) => b.updatedAtMillis.compareTo(a.updatedAtMillis));
      for (
        var index = newest == null ? 0 : 1;
        index < eligible.length;
        index++
      ) {
        final file = await verifiedFile(eligible[index]);
        if (file != null) return file;
      }
      return null;
    }

    if (implicitWork == null) return firstVerified(matching);
    for (final eligible in _resumeWorkGroups(matching, implicitWork)) {
      final file = await firstVerified(eligible);
      if (file != null) return file;
    }
    return null;
  }

  Future<void> checkFile(MultimediaItem item, {Episode? episode}) {
    final key = downloadedFileKey(item, episode: episode);
    final previous = _pendingChecks[key];
    if (previous != null && previous.generation == _generation) {
      return previous.done.future;
    }
    previous?.done.complete();
    final check = _FileCheck(item, episode, _generation);
    _pendingChecks[key] = check;
    _latestChecks[key] = check;
    if (_pendingChecks.length == 1) {
      scheduleMicrotask(() => unawaited(_flushChecks()));
    }
    // Keep queued card metadata bounded, even for a caller mounting many rows.
    if (_pendingChecks.length >= 128) unawaited(_flushChecks());
    return check.done.future;
  }

  Future<void> _flushChecks() async {
    if (_pendingChecks.isEmpty) return;
    // Transfer the owned map before awaiting the store; new checks go to
    // their own batch. No queued entries need to be copied.
    final batch = _pendingChecks;
    _pendingChecks = <String, _FileCheck>{};
    final resolved = <String, File?>{};
    DownloadCardIntegritySessionV2? integritySession;
    try {
      if (!ref.mounted) return;
      // Share only this batch's read. The next batch sees completions, imports
      // and deletions immediately; playback resolution always reads afresh.
      final records = await ref.read(logicalDownloadStoreV2Provider).all();
      final indexedRecords = _indexBatchCandidates(records, batch.values);
      // A batch with no matching completed rows never allocates a pool.
      // Resolve the same verifier the individual card would have used.
      DownloadCardIntegritySessionV2 batchIntegrity(
        DownloadIntegrityVerifierV2 verifier,
      ) => integritySession ??= verifier.cardBatchSession();
      // Relative iOS artifacts all use this app container. Resolve it lazily
      // only when a matching record needs it, once per successful card batch.
      // Playback and the next batch still use a fresh directory and file check.
      final resolveDestination = batch.length == 1
          ? absoluteDownloadDestinationPathV2
          : _CardBatchDestinationResolver().resolve;
      await Future.wait(
        batch.entries.map((entry) async {
          final check = entry.value;
          try {
            final key = check.episode?.url ?? check.item.url;
            final file = await _resolveFileForKey(
              key,
              providerId: check.item.provider,
              resolveDestination: resolveDestination,
              sharedIntegrity: batch.length > 1 ? batchIntegrity : null,
              sharedRecords: indexedRecords == null
                  ? records
                  : indexedRecords[key.trim()] ?? const [],
            );
            resolved[entry.key] = file;
          } catch (error, stack) {
            check.done.completeError(error, stack);
          }
        }),
      );
      if (!ref.mounted) return;
      final changed = resolved.entries.where((entry) {
        final check = batch[entry.key]!;
        return identical(_latestChecks[entry.key], check) &&
            check.generation == _generation &&
            state[entry.key]?.path != entry.value?.path;
      });
      if (changed.isNotEmpty) state = {...state, ...Map.fromEntries(changed)};
    } catch (error, stack) {
      for (final check in batch.values) {
        if (!check.done.isCompleted) check.done.completeError(error, stack);
      }
    } finally {
      integritySession?.close();
      for (final entry in batch.entries) {
        final check = entry.value;
        if (identical(_latestChecks[entry.key], check)) {
          _latestChecks.remove(entry.key);
        }
        if (!check.done.isCompleted) check.done.complete();
      }
    }
  }

  void removeFile(String key) {
    _generation++;
    if (state[key] != null) state = {...state, key: null};
  }
}

bool _matchesPlaybackWork(String mediaId, MultimediaItem item) {
  final key = mediaId.trim();
  return key.isNotEmpty &&
      (key == item.tmdbId?.toString() ||
          key == item.imdbId?.trim() ||
          key == item.url.trim());
}

Iterable<List<LogicalDownloadRecordV2>> _resumeWorkGroups(
  List<LogicalDownloadRecordV2> matches,
  MultimediaItem item,
) sync* {
  final tmdb = item.tmdbId?.toString();
  final imdb = item.imdbId?.trim() ?? '';
  final workUrl = item.url.trim();
  final exact = <LogicalDownloadRecordV2>[];
  final secondary = <LogicalDownloadRecordV2>[];
  final legacy = <LogicalDownloadRecordV2>[];
  final otherWorkIds = <String>{};
  for (final row in matches) {
    final key = row.mediaId.trim();
    if (key == tmdb) {
      exact.add(row);
    } else if (imdb.isNotEmpty && key == imdb) {
      secondary.add(row);
    } else if (workUrl.isNotEmpty && key == workUrl) {
      legacy.add(row);
    } else {
      otherWorkIds.add(key);
    }
  }
  // A reused tracking key in the same source does not identify a work by
  // itself. Check bytes only within compatible records, strongest first.
  if (exact.isNotEmpty) yield exact;
  if (secondary.isNotEmpty) yield secondary;
  final hasExplicitId = tmdb != null || imdb.isNotEmpty;
  if (legacy.isNotEmpty &&
      (hasExplicitId ? otherWorkIds.isEmpty : otherWorkIds.length <= 1)) {
    yield legacy;
  }
  if (!hasExplicitId && legacy.isEmpty && otherWorkIds.length == 1) {
    // Older history can lack a newer model ID. A single coherent saved work
    // is still usable even if it has several quality variants.
    yield matches;
  }
}

int? _uniqueNewestFileIndex(List<LogicalDownloadRecordV2> matching) {
  var newest = 0;
  var timestamp = matching.first.updatedAtMillis;
  var tied = false;
  for (var i = 1; i < matching.length; i++) {
    final current = matching[i].updatedAtMillis;
    if (current > timestamp) {
      newest = i;
      timestamp = current;
      tied = false;
    } else if (current == timestamp) {
      tied = true;
    }
  }
  return tied ? null : newest;
}

// The snapshot and index exist only for this flush. Provider coercion and
// variant choice remain in the original resolver, after selecting a unit.
Map<String, List<LogicalDownloadRecordV2>>? _indexBatchCandidates(
  List<LogicalDownloadRecordV2> records,
  Iterable<_FileCheck> checks,
) {
  if (checks.length < 2 || records.length < 2) return null;

  final requested = {
    for (final check in checks) (check.episode?.url ?? check.item.url).trim(),
  };
  final buckets = <String, List<LogicalDownloadRecordV2>>{};
  for (final record in records) {
    if (record.mediaKind != DownloadMediaKind.videoEpisode ||
        record.completedAtMillis == null) {
      continue;
    }
    final unit = record.unitKey.trim();
    if (requested.contains(unit)) (buckets[unit] ??= []).add(record);
  }
  // Private to this flush; resolvers only read these buckets and materialize
  // a separate list when choosing a variant.
  return buckets;
}

// Shared only across one card batch, not cached across app-container changes
// or used as evidence that any file exists. Keep the same path resolution
// and per-artifact integrity checks as an independent lookup.
class _CardBatchDestinationResolver {
  Future<Directory>? _documents;

  Future<String> resolve(String path) async {
    if (p.isAbsolute(path)) return path;
    final pending = _documents;
    if (pending != null) {
      final Directory directory;
      try {
        directory = await pending;
      } catch (_) {
        // An unsuccessful shared attempt belongs to its initiating card.
        // Other cards retain their own independent attempts, just as before.
        return absoluteDownloadDestinationPathV2(path);
      }
      return p.join(directory.path, path);
    }

    final lookup = getApplicationDocumentsDirectory();
    _documents = lookup;
    final Directory directory;
    try {
      directory = await lookup;
    } catch (_) {
      if (identical(_documents, lookup)) _documents = null;
      rethrow;
    }
    return p.join(directory.path, path);
  }
}

class _FileCheck {
  _FileCheck(this.item, this.episode, this.generation);

  final MultimediaItem item;
  final Episode? episode;
  final int generation;
  final done = Completer<void>();
}
