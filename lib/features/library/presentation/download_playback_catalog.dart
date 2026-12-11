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

String _mediaIdentity(MultimediaItem item) =>
    downloadTmdbIdentity(item) ??
    ((item.imdbId?.trim().isNotEmpty ?? false)
        ? item.imdbId!.trim()
        : item.url.trim());

bool _isCompletedVideo(DownloadItem row) =>
    row.mediaKind == DownloadMediaKind.videoEpisode &&
    row.status == TaskStatus.complete;

/// Find the visible download that matches the already-verified resume target.
DownloadItem? savedDownloadForResume(
  MultimediaItem item,
  String trackingUrl,
  Iterable<DownloadItem> downloads,
) {
  final media = _mediaIdentity(item);
  final url = item.url.trim();
  return downloads.firstWhereOrNull(
    (row) =>
        _isCompletedVideo(row) &&
        _isMovie(row.item) == _isMovie(item) &&
        sameDownloadProvider(row.item, item) &&
        ((media.isNotEmpty && _mediaIdentity(row.item) == media) ||
            (url.isNotEmpty && row.item.url.trim() == url)) &&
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
  final media = _mediaIdentity(item);
  final episodes = <String, Episode>{
    for (final episode in item.episodes ?? const <Episode>[])
      if (episode.url.trim().isNotEmpty) episode.url.trim(): episode,
  };
  for (final download in downloads) {
    final episode = download.episode;
    if (_isCompletedVideo(download) &&
        _isMovie(download.item) == _isMovie(item) &&
        media.isNotEmpty &&
        _mediaIdentity(download.item) == media &&
        sameDownloadProvider(download.item, item) &&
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
