import '../../../../core/services/download_v2/download_task_status.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/services/download_v2/download_v2_identity.dart';
import '../../../../core/services/download_v2/download_v2_models.dart';
import '../../../library/presentation/downloads_provider.dart';

typedef EpisodeDownloadScope = (String? providerScope, String seriesUrl);

typedef EpisodeDownloadSource = ({String? provider, String url});

EpisodeDownloadScope _normalizeScope(EpisodeDownloadSource source) =>
    (downloadProviderScopeV2(source.provider), source.url.trim());

EpisodeDownloadScope episodeDownloadScope(MultimediaItem item) =>
    _normalizeScope((provider: item.provider, url: item.url));

/// The visible cards and their filter use the same normalized source scope.
/// Normalize once per open show, not once per card or rebuild.
final episodeDownloadScopeProvider = Provider.autoDispose
    .family<EpisodeDownloadScope, EpisodeDownloadSource>(
      (_, source) => _normalizeScope(source),
    );

/// Only the open Details route needs this projection. Traverse the
/// authorized Downloads snapshot once per show, not twice per episode card.
final episodeDownloadsForDetailsProvider = NotifierProvider.autoDispose
    .family<
      _EpisodeDownloadIndexController,
      EpisodeDownloadIndex,
      EpisodeDownloadScope
    >(_EpisodeDownloadIndexController.new);

class _EpisodeDownloadIndexController extends Notifier<EpisodeDownloadIndex> {
  _EpisodeDownloadIndexController(this._scope);

  final EpisodeDownloadScope _scope;
  // Unlike a local variable inside the provider builder, the notifier's
  // instance survives changes to the watched published Downloads snapshot.
  var _previous = _EpisodeDownloadProjection.empty;

  @override
  EpisodeDownloadIndex build() {
    final downloads =
        ref.watch(downloadsProvider).value ?? const <DownloadItem>[];
    _previous = _previous.project(downloads, _scope);
    return _previous.index;
  }
}

class _EpisodeDownloadProjection {
  _EpisodeDownloadProjection(this.completed, this.active)
    : index = EpisodeDownloadIndex._(
        completed.aliases,
        active.aliases,
        completed,
      );

  static final empty = _EpisodeDownloadProjection(
    _EpisodeDownloadRows.empty,
    _EpisodeDownloadRows.empty,
  );

  final _EpisodeDownloadRows completed;
  final _EpisodeDownloadRows active;
  final EpisodeDownloadIndex index;

  _EpisodeDownloadProjection project(
    List<DownloadItem> downloads,
    EpisodeDownloadScope scope,
  ) {
    final completedRows = _EpisodeDownloadRowsBuilder(completed);
    final activeRows = _EpisodeDownloadRowsBuilder(active);
    for (final (item, isComplete) in _episodeDownloadRows(downloads, scope)) {
      (isComplete ? completedRows : activeRows).add(item);
    }
    final nextCompleted = completedRows.finish(isComplete: true);
    final nextActive = activeRows.finish(isComplete: false);
    return identical(nextCompleted, completed) && identical(nextActive, active)
        ? this
        : _EpisodeDownloadProjection(nextCompleted, nextActive);
  }
}

class _EpisodeDownloadRows {
  _EpisodeDownloadRows(this.items, this.aliases);

  static final empty = _EpisodeDownloadRows(const [], const {});

  final List<DownloadItem> items;
  final Map<String, DownloadItem> aliases;

  late final membership = EpisodeDownloadMembership._(aliases.keys.toSet());
}

// Compare ordered identities in one pass. A progress-only update on an active
// row neither reallocates completed rows nor reindexes their aliases.
class _EpisodeDownloadRowsBuilder {
  _EpisodeDownloadRowsBuilder(this.previous);

  final _EpisodeDownloadRows previous;
  List<DownloadItem>? _replacement;
  int _count = 0;

  void add(DownloadItem item) {
    final replacement = _replacement;
    final items = previous.items;
    if (replacement != null) {
      replacement.add(item);
    } else if (_count >= items.length || !identical(items[_count], item)) {
      _replacement = [...items.take(_count), item];
    }
    _count++;
  }

  _EpisodeDownloadRows finish({required bool isComplete}) {
    final replacement = _replacement;
    if (replacement == null && _count == previous.items.length) return previous;
    if (_count == 0) return _EpisodeDownloadRows.empty;
    final items = replacement ?? previous.items.sublist(0, _count);
    final aliases = <String, DownloadItem>{};
    for (final item in items) {
      _addAliases(aliases, item, isComplete);
    }
    return _EpisodeDownloadRows(items, aliases);
  }
}

Iterable<(DownloadItem, bool)> _episodeDownloadRows(
  List<DownloadItem> downloads,
  EpisodeDownloadScope scope,
) sync* {
  final (providerScope, seriesUrl) = scope;
  final scopes = <String?, String?>{};
  for (final item in downloads) {
    final completed = item.status == TaskStatus.complete;
    if (completed && item.mediaKind != DownloadMediaKind.videoEpisode) {
      continue;
    }
    if (item.status == TaskStatus.canceled ||
        ((!completed || seriesUrl.isNotEmpty) &&
            item.item.url.trim() != seriesUrl)) {
      continue;
    }
    final provider = item.item.provider;
    if (scopes.putIfAbsent(provider, () => downloadProviderScopeV2(provider)) ==
        providerScope) {
      yield (item, completed);
    }
  }
}

void _addAliases(
  Map<String, DownloadItem> output,
  DownloadItem item,
  bool completed,
) {
  final tracking = item.trackingUrl.trim();
  final episode = item.episode?.url.trim() ?? '';
  // The old matchers selected the first row in Downloads order and
  // checked both URL aliases. A completed row needs a nonempty URL.
  if (!completed || tracking.isNotEmpty) {
    output.putIfAbsent(tracking, () => item);
  }
  if (episode != tracking && (!completed || episode.isNotEmpty)) {
    output.putIfAbsent(episode, () => item);
  }
}

class EpisodeDownloadIndex {
  factory EpisodeDownloadIndex(
    List<DownloadItem> downloads,
    EpisodeDownloadScope scope,
  ) {
    final completed = <String, DownloadItem>{};
    final active = <String, DownloadItem>{};
    for (final (item, isComplete) in _episodeDownloadRows(downloads, scope)) {
      _addAliases(isComplete ? completed : active, item, isComplete);
    }
    return EpisodeDownloadIndex._(completed, active);
  }

  EpisodeDownloadIndex._(this._completed, this._active, [this._completedRows]);
  final Map<String, DownloadItem> _completed;
  final Map<String, DownloadItem> _active;
  final _EpisodeDownloadRows? _completedRows;

  ({DownloadItem? completed, DownloadItem? active}) forEpisode(String url) =>
      (completed: _completed[url], active: _active[url]);

  late final EpisodeDownloadMembership completedEpisodes =
      _completedRows?.membership ??
      EpisodeDownloadMembership._(_completed.keys.toSet());
}

/// A filter only depends on membership, not progress, task incarnations,
/// or other row metadata. Keep only immutable URL keys, not an old map of download objects.
class EpisodeDownloadMembership {
  EpisodeDownloadMembership._(this._completed);

  final Set<String> _completed;

  bool contains(String url) => _completed.contains(url);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is EpisodeDownloadMembership &&
          _completed.length == other._completed.length &&
          _completed.every(other._completed.contains));

  @override
  int get hashCode => Object.hashAllUnordered(_completed);
}
