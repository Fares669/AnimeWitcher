import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import '../utils/artwork_host_fallback.dart';
import '../utils/local_artwork_file.dart';
import 'poster_retry_evictions.dart';
import 'poster_warm_queue.dart';

/// Where posters are kept on disk.
///
/// The default cache keeps 200 pictures, fewer than a few rows of home and a
/// search; scrolling back found them gone and downloaded them again. Posters
/// are small (MyAnimeList's are about 30 KB) and rarely change, so this keeps
/// thousands, for two months.
final CacheManager posterCacheManager = _PosterCacheManager(
  Config(
    'animewitcher_posters',
    stalePeriod: const Duration(days: 60),
    maxNrOfCacheObjects: 4000,
  ),
);

/// Both the Home thumbnails and the dedicated poster cache must stay usable
/// while the device is losing its network connection.
void configureOfflineArtworkReads() {
  enableLocalArtworkReads(DefaultCacheManager());
  enableLocalArtworkReads(posterCacheManager);
}

final _posterWarmQueue = PosterWarmQueue(
  fetch: (url) async {
    await posterCacheManager.getSingleFile(url);
  },
  // A blocked host can hold a download slot until its request times out.
  isBlocked: (url) => malArtworkUnreachable.value && isMalArtworkUrl(url),
);

final class _PosterCacheManager extends CacheManager {
  _PosterCacheManager(super.config);

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) {
    return observePosterRawRead(
      super.getFileStream(
        url,
        key: key,
        headers: headers,
        withProgress: withProgress,
      ),
      queue: _posterWarmQueue,
      url: url,
      key: key,
      headers: headers,
    );
  }
}

/// Respect the exact URL, default key and header scope of the warm queue.
/// Custom requests retain their original stream and caching semantics.
@visibleForTesting
Stream<FileResponse> observePosterRawRead(
  Stream<FileResponse> source, {
  required PosterWarmQueue queue,
  required String url,
  String? key,
  Map<String, String>? headers,
}) {
  if ((key != null && key != url) ||
      (headers?.isNotEmpty ?? false) ||
      !url.startsWith('http') ||
      url != url.trim()) {
    return source;
  }
  return source.map((response) {
    if (response is FileInfo && response.validTill.isAfter(DateTime.now())) {
      queue.noteRawFileAvailable(url);
    }
    return response;
  });
}

/// Constrains speculative reads only; direct image loads own their requests.
void configurePosterWarmMemoryClass({required bool lowRamAndroid}) =>
    _posterWarmQueue.configureMemoryClass(lowRamAndroid: lowRamAndroid);

/// Warms posters across rows without filling the shared download queue.
/// Recent URLs are not attempted again; cards handle retries.
void warmPosters(Iterable<String> urls, {int limit = 24}) =>
    _posterWarmQueue.enqueue(urls, limit: limit);

final _posterRetryEvictions = PosterRetryEvictions(
  (url) =>
      CachedNetworkImage.evictFromCache(url, cacheManager: posterCacheManager),
);

/// Shares work only while a retry's eviction is active.
Future<bool> evictPosterForRetry(String url) => _posterRetryEvictions.run(url);
