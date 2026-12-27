import '../../../core/services/download_v2/download_task_status.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/services/download_v2/download_v2_models.dart';
import '../../../core/utils/episode_order.dart';
import '../../player/presentation/episode_navigation.dart';
import 'downloads_provider.dart';

bool _isMovie(MultimediaItem item) =>
    item.contentType == MultimediaContentType.movie;

String? downloadTmdbIdentity(MultimediaItem item) {
  final id = item.tmdbId;
  return id == null ? null : 'tmdb:${_isMovie(item) ? 'movie' : 'series'}:$id';
}

enum _WorkMatch { different, weakUrl, explicitId }

bool _sameVideoScope(MultimediaItem a, MultimediaItem b) =>
    _isMovie(a) == _isMovie(b) && sameDownloadProvider(a, b);

_WorkMatch _savedCatalogMatch(MultimediaItem a, MultimediaItem b) {
  if (!_sameVideoScope(a, b)) return _WorkMatch.different;
  final aTmdb = a.tmdbId;
  final bTmdb = b.tmdbId;
  if (aTmdb != null && bTmdb != null) {
    return aTmdb == bTmdb ? _WorkMatch.explicitId : _WorkMatch.different;
  }
  final aImdb = a.imdbId?.trim() ?? '';
  final bImdb = b.imdbId?.trim() ?? '';
  if (aImdb.isNotEmpty && bImdb.isNotEmpty) {
    return aImdb == bImdb ? _WorkMatch.explicitId : _WorkMatch.different;
  }
  final url = a.url.trim();
  return url.isNotEmpty && url == b.url.trim()
      ? _WorkMatch.weakUrl
      : _WorkMatch.different;
}

bool _isReusedSavedWorkUrl(MultimediaItem item, Iterable<DownloadItem> rows) {
  final url = item.url.trim();
  if (url.isEmpty) return false;
  var tmdb = item.tmdbId;
  var imdb = item.imdbId?.trim() ?? '';
  for (final row in rows) {
    final other = row.item;
    if (!_isCompletedVideo(row) ||
        other.url.trim() != url ||
        !_sameVideoScope(item, other)) {
      continue;
    }
    final nextTmdb = other.tmdbId;
    final nextImdb = other.imdbId?.trim() ?? '';
    if (tmdb != null && nextTmdb != null) {
      if (tmdb != nextTmdb) return true;
    } else if (imdb.isNotEmpty && nextImdb.isNotEmpty && imdb != nextImdb) {
      return true;
    }
    tmdb ??= nextTmdb;
    if (imdb.isEmpty) imdb = nextImdb;
  }
  return false;
}

bool _isCompletedVideo(DownloadItem row) =>
    row.mediaKind == DownloadMediaKind.videoEpisode &&
    row.status == TaskStatus.complete;

/// Find the visible download that matches the already-verified resume target.
DownloadItem? savedDownloadForResume(
  MultimediaItem item,
  String trackingUrl,
  Iterable<DownloadItem> downloads, {
  bool Function(Episode)? matchesEpisode,
}) {
  DownloadItem? weak;
  for (final row in downloads) {
    final episode = row.episode;
    if (!_isCompletedVideo(row) ||
        (row.trackingUrl.trim() != trackingUrl &&
            episode?.url.trim() != trackingUrl) ||
        (matchesEpisode != null &&
            (episode == null || !matchesEpisode(episode)))) {
      continue;
    }
    final match = _savedCatalogMatch(row.item, item);
    if (match == _WorkMatch.explicitId) return row;
    if (match == _WorkMatch.weakUrl) weak ??= row;
  }
  // Prefer existing playback metadata to inventing a winner for a recycled URL.
  return weak != null && !_isReusedSavedWorkUrl(item, downloads) ? weak : null;
}

/// Match a legacy file key only when the visible archive identifies the exact
/// episode and its metadata was bound to that logical record.
DownloadItem? savedEpisodeAliasForPlayback(
  MultimediaItem item,
  Episode episode,
  List<DownloadItem> downloads,
) {
  final canonical = episode.url.trim();
  if (canonical.isEmpty || episode.isResumeHint) return null;
  DownloadItem? selected;
  bool? reusedUrl;
  for (final row in downloads) {
    final tracked = row.trackingUrl.trim();
    final saved = row.episode;
    if (!_isCompletedVideo(row) ||
        !row.artworkMetadataVerified ||
        row.logicalId?.trim().isNotEmpty != true ||
        tracked.isEmpty ||
        tracked == canonical ||
        saved?.isResumeHint != false ||
        !samePlaybackEpisode(saved, episode)) {
      continue;
    }
    final match = _savedCatalogMatch(row.item, item);
    if (match == _WorkMatch.different ||
        (match == _WorkMatch.weakUrl &&
            (reusedUrl ??= _isReusedSavedWorkUrl(item, downloads)))) {
      continue;
    }
    if (selected != null &&
        (selected.logicalId != row.logicalId ||
            selected.id != row.id ||
            selected.trackingUrl.trim() != tracked)) {
      return null;
    }
    selected = row;
  }
  return selected;
}

/// Shared episode list for launching a downloaded video from either screen.
MultimediaItem savedDownloadPlaybackItem(
  MultimediaItem item,
  Iterable<DownloadItem> downloads, {
  Episode? current,
}) {
  final episodes = <String, Episode>{
    for (final episode in item.episodes ?? const <Episode>[])
      if (episode.url.trim().isNotEmpty) episode.url.trim(): episode,
  };
  bool? reusedUrl;
  for (final download in downloads) {
    final episode = download.episode;
    if (!_isCompletedVideo(download) || episode == null) continue;
    final episodeUrl = episode.url.trim();
    if (episodeUrl.isEmpty) continue;
    final match = _savedCatalogMatch(download.item, item);
    if (match == _WorkMatch.explicitId ||
        (match == _WorkMatch.weakUrl &&
            !(reusedUrl ??= _isReusedSavedWorkUrl(item, downloads)))) {
      episodes[episodeUrl] = episode;
    }
  }
  if (current != null && current.url.trim().isNotEmpty) {
    episodes[current.url.trim()] = current;
  }
  return episodes.isEmpty
      ? item
      : item.copyWith(
          episodes: episodeItemsInDisplayOrder(
            episodes.values.toList(),
            episodeOf: (episode) => episode,
            ascending: true,
          ),
        );
}
