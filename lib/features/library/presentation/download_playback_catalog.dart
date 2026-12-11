import 'package:background_downloader/background_downloader.dart';
import 'package:collection/collection.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/services/download_v2/download_v2_models.dart';
import '../../../core/utils/episode_order.dart';
import 'downloads_provider.dart';

bool _isMovie(MultimediaItem item) =>
    item.contentType == MultimediaContentType.movie;

String? downloadTmdbIdentity(MultimediaItem item) {
  final id = item.tmdbId;
  return id == null ? null : 'tmdb:${_isMovie(item) ? 'movie' : 'series'}:$id';
}

bool _sameSavedCatalogWork(MultimediaItem a, MultimediaItem b) {
  if (_isMovie(a) != _isMovie(b) || !sameDownloadProvider(a, b)) {
    return false;
  }
  final aTmdb = a.tmdbId;
  final bTmdb = b.tmdbId;
  if (aTmdb != null && bTmdb != null) return aTmdb == bTmdb;
  final aImdb = a.imdbId?.trim() ?? '';
  final bImdb = b.imdbId?.trim() ?? '';
  if (aImdb.isNotEmpty && bImdb.isNotEmpty) return aImdb == bImdb;

  // Older saves can have been written before identifiers were enriched.
  // Reuse an exact provider-scoped URL only when comparable IDs do not clash.
  final url = a.url.trim();
  return url.isNotEmpty && url == b.url.trim();
}

bool _isCompletedVideo(DownloadItem row) =>
    row.mediaKind == DownloadMediaKind.videoEpisode &&
    row.status == TaskStatus.complete;

/// Find the visible download that matches the already-verified resume target.
DownloadItem? savedDownloadForResume(
  MultimediaItem item,
  String trackingUrl,
  Iterable<DownloadItem> downloads,
) {
  return downloads.firstWhereOrNull(
    (row) =>
        _isCompletedVideo(row) &&
        _sameSavedCatalogWork(row.item, item) &&
        (row.trackingUrl.trim() == trackingUrl ||
            row.episode?.url.trim() == trackingUrl),
  );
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
  for (final download in downloads) {
    final episode = download.episode;
    if (_isCompletedVideo(download) &&
        _sameSavedCatalogWork(download.item, item) &&
        episode != null &&
        episode.url.trim().isNotEmpty) {
      episodes[episode.url.trim()] = episode;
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
