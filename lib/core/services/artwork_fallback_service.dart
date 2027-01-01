import 'dart:async';
import 'dart:collection';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../network/dio_client_provider.dart';
import '../storage/storage_service.dart';

export 'anime_hero_artwork.dart';

part 'artwork_fallback_service.g.dart';

typedef _MangaArt = ({String? cover, String? banner});

/// A service generation needs only one provider keep-alive link while any
/// artwork result is in flight, even if a large fallback batch is pending.
final class _ArtworkLease {
  _ArtworkLease(this._retain);

  final void Function() Function()? _retain;
  int _pending = 0;
  void Function()? _release;

  void start() {
    if (_pending == 0) _release = _retain?.call();
    _pending++;
  }

  void finish() {
    if (--_pending != 0) return;
    final release = _release;
    _release = null;
    release?.call();
  }

  void dispose() {
    // Riverpod already discarded links when it disposed this generation.
    _release = null;
    _pending = 0;
  }
}

/// An entry remains joinable after a batch leaves the queue.
final class _ArtworkFlights<K, V> {
  _ArtworkFlights(this.lease);

  final _ArtworkLease lease;
  // A generation may use only anime, banners, titles, or manga. Disposing
  // the other kinds must not instantiate a map for work that never existed.
  Map<K, Completer<V>>? _active;

  Future<V>? pending(K key) => _active?[key]?.future;

  Completer<V> start(K key) {
    lease.start();
    final completer = Completer<V>();
    (_active ??= <K, Completer<V>>{})[key] = completer;
    return completer;
  }

  void complete(K key, V value) {
    final request = _active?.remove(key);
    if (request == null) return;
    request.complete(value);
    lease.finish();
  }

  void dispose(V empty) {
    final active = _active;
    if (active == null) return;
    for (final request in active.values) {
      request.complete(empty);
    }
    active.clear();
  }
}

/// Finds a poster for an anime whose catalog artwork cannot be loaded.
///
/// Most catalog artwork lives on MyAnimeList's CDN, which some networks block
/// outright. AniList holds a cover for nearly every title, serves it from a
/// host those networks leave alone, and answers for a whole screen of cards in
/// one request — so it is asked first, by MyAnimeList id where the catalog
/// carries one and by title where it does not. AniZip and Kitsu cover the few
/// titles AniList does not know.
class ArtworkFallbackService {
  final Dio _dio;
  final StorageService _storage;

  ArtworkFallbackService(Dio dio, StorageService storage)
    : this._owned(dio, storage, null);

  ArtworkFallbackService._owned(
    this._dio,
    this._storage,
    void Function() Function()? retainLookup,
  ) : _lease = _ArtworkLease(retainLookup) {
    _restore();
  }

  final _ArtworkLease _lease;

  /// A screen paints its cards over several frames, so lookups are collected
  /// briefly and sent together rather than one request per card. AniList
  /// allows 50 ids per query, which is more than a screen ever shows.
  static const Duration _batchWindow = Duration(milliseconds: 32);
  static const int _idsPerQuery = 50;
  static const int _titlesPerQuery = 10;

  static const String _titleKeyPrefix = 't:';

  // ---------------------------------------------------------------- caching

  /// Resolved posters, including misses, so a title without artwork is not
  /// looked up again for every card. An empty string marks a known miss.
  static const int _cacheMax = 600;
  static final _cache = LinkedHashMap<int, String>();
  // An empty string represents a resolved title with no poster. That keeps
  // a warmed title lookup to one normalized key and one map read.
  static final _titleCache = LinkedHashMap<String, String>();

  static bool _restored = false;

  /// Brings last run's answers back into memory, so a restart paints known
  /// posters on the first frame rather than querying again.
  void _restore() {
    if (_restored) return;
    _restored = true;
    final Map<String, String> stored;
    try {
      stored = _storage.getFallbackPosters();
    } catch (_) {
      // Storage not opened yet: start empty rather than fail every lookup.
      return;
    }
    for (final entry in stored.entries) {
      if (entry.value.isEmpty) continue;
      if (entry.key.startsWith(_titleKeyPrefix)) {
        _titleCache[entry.key.substring(_titleKeyPrefix.length)] = entry.value;
        continue;
      }
      final malId = int.tryParse(entry.key);
      if (malId != null) _cache[malId] = entry.value;
    }
  }

  Timer? _persistTimer;
  bool _dirty = false;

  /// The whole map is re-encoded on every write, so writing must stay rare:
  /// a long scroll produces a batch every few hundred milliseconds, and
  /// persisting each one would re-encode a growing map over and over on the
  /// UI isolate. Nothing here is worth a dropped frame — the cache is an
  /// optimisation, and losing the last few seconds of it costs one lookup.
  static const Duration _persistDebounce = Duration(seconds: 5);

  void _schedulePersist() {
    if (!_dirty || _persistTimer != null) return;
    _persistTimer = Timer(_persistDebounce, () {
      _persistTimer = null;
      _dirty = false;
      final hits = <String, String>{};
      for (final entry in _cache.entries) {
        final url = entry.value;
        if (url.isNotEmpty) hits['${entry.key}'] = url;
      }
      for (final entry in _titleCache.entries) {
        final url = entry.value;
        if (url.isNotEmpty) hits['$_titleKeyPrefix${entry.key}'] = url;
      }
      unawaited(_storage.setFallbackPosters(hits));
    });
  }

  /// Only a real answer is worth a write; a batch that resolved nothing new
  /// leaves the stored copy exactly as it was.
  void _markDirty(String? url) {
    if (url != null && url.isNotEmpty) _dirty = true;
  }

  static void _remember(int malId, String? url) {
    _cache.remove(malId);
    _cache[malId] = url ?? '';
    while (_cache.length > _cacheMax) {
      _cache.remove(_cache.keys.first);
    }
  }

  static void _rememberTitle(String key, String? url) {
    _titleCache.remove(key);
    _titleCache[key] = url ?? '';
    while (_titleCache.length > _cacheMax) {
      _titleCache.remove(_titleCache.keys.first);
    }
  }

  static String _titleKey(String title) => title.trim().toLowerCase();

  /// Banners found for an id, kept apart from the posters.
  ///
  /// A banner is a different picture with a different shape, and an entry
  /// that has one may still want a poster looked up, or the other way round.
  /// Static like the others, so the answers outlive one screen.
  static final _bannerCache = <int, String>{};

  static void _rememberBanner(int malId, String? url) {
    _bannerCache.remove(malId);
    _bannerCache[malId] = url ?? '';
    while (_bannerCache.length > _cacheMax) {
      _bannerCache.remove(_bannerCache.keys.first);
    }
  }

  // First-frame consumers bypass posterFor/bannerFor. Touch positive
  // hits here as well so scrolling through unrelated results cannot evict
  // repeatedly displayed artwork; leave negative entries to age normally.
  static String? _readHot<K>(Map<K, String> cache, K key) {
    final value = cache[key];
    if (value != null && value.isNotEmpty) {
      cache.remove(key);
      cache[key] = value;
    }
    return value;
  }

  String? cached(int malId) => _cachedUrl(_readHot(_cache, malId));

  String? cachedBanner(int malId) => _cachedUrl(_readHot(_bannerCache, malId));

  static String? _cachedUrl(String? value) => value == '' ? null : value;

  /// A single cache read: null is unresolved, an empty string is a known miss.
  String? cachedAnimeResolution(int malId, {required bool preferBanner}) =>
      _readHot(preferBanner ? _bannerCache : _cache, malId);

  bool hasResolvedBanner(int malId) => _bannerCache.containsKey(malId);

  bool hasResolved(int malId) => _cache.containsKey(malId);

  /// Null means unresolved and an empty string means a known miss.
  String? cachedTitleResolution(String title) =>
      _readHot(_titleCache, _titleKey(title));

  String? cachedForTitle(String title) {
    final cached = cachedTitleResolution(title);
    return cached == '' ? null : cached;
  }

  bool hasResolvedTitle(String title) =>
      _titleCache.containsKey(_titleKey(title));

  // --------------------------------------------------------------- batching

  final _pendingIds = <int>{};
  late final _idFlights = _ArtworkFlights<int, String?>(_lease);
  bool _disposed = false;
  late final _bannerFlights = _ArtworkFlights<int, String?>(_lease);
  late final _titleFlights = _ArtworkFlights<String, String?>(_lease);
  late final _mangaFlights = _ArtworkFlights<Object, _MangaArt>(_lease);
  final _pendingBanners = <int>{};
  final _pendingTitleText = <String, String>{};
  Timer? _flushTimer;

  Future<String?> posterFor(int malId) {
    if (malId <= 0 || _disposed) return Future<String?>.value();
    final cached = _cache.remove(malId);
    if (cached != null) {
      _cache[malId] = cached; // LRU touch
      return Future<String?>.value(_cachedUrl(cached));
    }
    final pending = _idFlights.pending(malId);
    if (pending != null) return pending;

    final completer = _idFlights.start(malId);
    _pendingIds.add(malId);
    _scheduleFlush();
    return completer.future;
  }

  void _dispose() {
    _disposed = true;
    _pendingIds.clear();
    _pendingBanners.clear();
    _pendingTitleText.clear();
    _pendingMangaQuery.clear();
    _aniZipInFlight?.clear();
    _kitsuInFlight?.clear();
    _flushTimer?.cancel();
    _flushTimer = null;
    _mangaFlushTimer?.cancel();
    _mangaFlushTimer = null;
    _lease.dispose();
    _idFlights.dispose(null);
    _bannerFlights.dispose(null);
    _titleFlights.dispose(null);
    _mangaFlights.dispose((cover: null, banner: null));
  }

  /// The wide artwork for [malId], the way Harbor resolves one: whatever
  /// AniList carries, then AniZip's own mapping — which reaches TheTVDB's
  /// backgrounds and Kitsu's cover — and nothing if none of them has it.
  ///
  /// Rides the same batch the posters do, so a screen of cards asking for
  /// both costs one request rather than two.
  Future<String?> bannerFor(int malId) {
    if (malId <= 0 || _disposed) return Future<String?>.value();
    final cached = _bannerCache.remove(malId);
    if (cached != null) {
      _bannerCache[malId] = cached; // LRU touch
      return Future<String?>.value(_cachedUrl(cached));
    }
    final pending = _bannerFlights.pending(malId);
    if (pending != null) return pending;

    final completer = _bannerFlights.start(malId);
    _pendingBanners.add(malId);
    _scheduleFlush();
    return completer.future;
  }

  /// For catalog entries with no id at all. Matching on a title is less
  /// certain than on an id, which is why it is only reached when there is no
  /// id to use.
  Future<String?> posterForTitle(String title) {
    final key = _titleKey(title);
    if (key.isEmpty || _disposed) return Future<String?>.value();
    final cached = _readHot(_titleCache, key);
    if (cached != null)
      return Future<String?>.value(cached.isEmpty ? null : cached);
    final pending = _titleFlights.pending(key);
    if (pending != null) return pending;

    final completer = _titleFlights.start(key);
    _pendingTitleText[key] = title.trim();
    _scheduleFlush();
    return completer.future;
  }

  /// The window opens on the first request and is not extended by later ones:
  /// a grid being scrolled asks continuously, and restarting the timer each
  /// time would hold every card back for as long as the scrolling lasted.
  void _scheduleFlush() {
    _flushTimer ??= Timer(_batchWindow, _flush);
  }

  void _flush() {
    _flushTimer = null;

    if (_pendingIds.isNotEmpty || _pendingBanners.isNotEmpty) {
      // One query answers both: the ids waiting for a poster and the ids
      // waiting for a banner go out together, since AniList returns each
      // media's cover and banner in the same record.
      _flushArtworkIds();
    }

    if (_pendingTitleText.isNotEmpty) {
      final keys = _pendingTitleText.keys.take(_titlesPerQuery).toList();
      // Stable parallel indices are already used for GraphQL aliases. Use
      // the same indices for titles instead of rebuilding a lookup map.
      final texts = <String>[
        for (final key in keys) _pendingTitleText.remove(key) ?? key,
      ];
      unawaited(_runTitleBatch(keys, texts));
    }

    // More than one query's worth arrived at once; the rest go out next tick.
    if (_pendingIds.isNotEmpty ||
        _pendingBanners.isNotEmpty ||
        _pendingTitleText.isNotEmpty) {
      _scheduleFlush();
    }
  }

  static const _coverDemand = 1;
  static const _bannerDemand = 2;

  void _flushArtworkIds() {
    final coversOnly = _pendingBanners.isEmpty;
    final bannersOnly = _pendingIds.isEmpty;
    final selected = bannersOnly ? _pendingBanners : _pendingIds;
    final ids = selected.take(_idsPerQuery).toList();
    if (coversOnly || bannersOnly) {
      // Every row requests the same field. Keep no separate demand list or
      // set alive while the network answers.
      selected.removeAll(ids);
      unawaited(_runIdBatch(ids, coversOnly ? _coverDemand : _bannerDemand));
      return;
    }

    if (ids.length < _idsPerQuery) {
      for (final id in _pendingBanners) {
        if (_pendingIds.contains(id)) continue;
        ids.add(id);
        if (ids.length == _idsPerQuery) break;
      }
    }

    // Freeze each row's request at its existing ID index, not in two sets.
    final rowDemand = Uint8List(ids.length);
    var demand = 0;
    for (var i = 0; i < ids.length; i++) {
      final id = ids[i];
      final kind =
          (_pendingIds.remove(id) ? _coverDemand : 0) |
          (_pendingBanners.remove(id) ? _bannerDemand : 0);
      rowDemand[i] = kind;
      demand |= kind;
    }
    unawaited(_runIdBatch(ids, demand, rowDemand));
  }

  Future<void> _runIdBatch(
    List<int> ids,
    int demand, [
    Uint8List? rowDemand,
  ]) async {
    Map<int, String> found;
    var banners = <int, String>{};
    // Whether AniList actually answered. A batch that never reached it has
    // learned nothing about these ids — see [_runIdBatch]'s use below.
    var answered = true;
    try {
      final result = await _aniListByMalIds(
        ids,
        needCovers: (demand & _coverDemand) != 0,
        needBanners: (demand & _bannerDemand) != 0,
      );
      found = result.covers;
      banners = result.banners;
    } catch (e) {
      if (kDebugMode) debugPrint('[Artwork] AniList id batch failed: $e');
      found = <int, String>{};
      answered = false;
    }

    if (_disposed) return;

    // Send ready artwork immediately. A different card's fallback must not
    // delay an AniList hit, nor should a missing banner hold back its cover.
    for (var i = 0; i < ids.length; i++) {
      final id = ids[i];
      final kind = rowDemand == null ? demand : rowDemand[i];
      final needsCover = (kind & _coverDemand) != 0;
      final cover = needsCover ? found[id] : null;
      if (cover != null) _completeIdPoster(id, cover, answered: true);
      final needsBanner = (kind & _bannerDemand) != 0;
      final banner = needsBanner ? banners[id] : null;
      if (banner != null) _completeIdBanner(id, banner, answered: true);

      final missingCover = needsCover && cover == null;
      final missingBanner = needsBanner && banner == null;
      if (missingCover || missingBanner) {
        // Fall back once per ID so its two assets can share the source,
        // but do not make results wait for fallback work on other IDs.
        unawaited(
          _completeIdFallback(
            id,
            needCover: missingCover,
            needBanner: missingBanner,
            answered: answered,
          ),
        );
      }
    }
    _schedulePersist();
  }

  Future<void> _completeIdFallback(
    int id, {
    required bool needCover,
    required bool needBanner,
    required bool answered,
  }) async {
    ({String? cover, String? banner}) art;
    var bannerDelivered = false;
    try {
      art = await _aniZipArtwork(
        id,
        needCover: needCover,
        needBanner: needBanner,
        onBannerReady: needCover && needBanner
            ? (banner) {
                if (_disposed) return;
                _completeIdBanner(id, banner, answered: answered);
                bannerDelivered = true;
              }
            : null,
      );
    } catch (e) {
      if (kDebugMode) debugPrint('[Artwork] Unexpected fallback failure: $e');
      art = (cover: null, banner: null);
    }
    if (_disposed) return;
    if (needCover) {
      _completeIdPoster(id, art.cover, answered: answered);
      _schedulePersist();
    }
    if (needBanner && !bannerDelivered) {
      _completeIdBanner(id, art.banner, answered: answered);
    }
  }

  void _completeIdPoster(int id, String? url, {required bool answered}) {
    // A transport failure is not a "no artwork" answer.
    if (url != null || answered) {
      _remember(id, url);
      _markDirty(url);
    }
    _idFlights.complete(id, url);
  }

  void _completeIdBanner(int id, String? url, {required bool answered}) {
    if (url != null || answered) {
      // The persisted map stores posters only; banners stay in memory.
      _rememberBanner(id, url);
    }
    _bannerFlights.complete(id, url);
  }

  Future<void> _runTitleBatch(List<String> keys, List<String> texts) async {
    Map<String, String> found;
    var answered = true;
    try {
      found = await _aniListByTitles(keys, texts);
    } catch (e) {
      if (kDebugMode) debugPrint('[Artwork] AniList title batch failed: $e');
      found = <String, String>{};
      answered = false;
    }
    if (_disposed) return;
    if (kDebugMode) {
      debugPrint(
        '[Artwork] titles: ${keys.length} asked, ${found.length} found',
      );
    }
    for (final key in keys) {
      final url = found[key];
      // As above: only an answer teaches us anything about a title.
      if (url != null || answered) {
        _rememberTitle(key, url);
        _markDirty(url);
      }
      _titleFlights.complete(key, url);
    }
    _schedulePersist();
  }

  // ------------------------------------------------------------------ manga

  /// Manga artwork, looked up as MANGA: MyAnimeList numbers manga and anime
  /// separately, so the anime lookups above would answer a manga's id with
  /// some unrelated anime, or with nothing. One answer carries both the cover
  /// and the banner, keyed by its numeric ID or normalized title.
  static final _mangaCache = LinkedHashMap<Object, _MangaArt>();
  final _pendingMangaQuery = <Object, Object>{};
  Timer? _mangaFlushTimer;

  // ID and title keys are disjoint by type without a prefixed string.
  static Object _mangaKey(int? malId, String title) =>
      malId != null && malId > 0 ? malId : _titleKey(title);

  /// Whether this manga's artwork has been asked for already, and what came
  /// back, so a card can paint it on its first frame.
  ({String? cover, String? banner})? cachedManga(int? malId, String title) =>
      _mangaCache[_mangaKey(malId, title)];

  bool hasResolvedManga(int? malId, String title) =>
      _mangaCache.containsKey(_mangaKey(malId, title));

  /// The cover and banner AniList keeps for a manga: by its MyAnimeList id
  /// where the catalog carries one, else by its title. Batched like the
  /// anime lookups, so a row of cards costs one request.
  Future<({String? cover, String? banner})> mangaArtwork({
    int? malId,
    String title = '',
  }) {
    final key = _mangaKey(malId, title);
    if (key == '' || _disposed) {
      return Future.value((cover: null, banner: null));
    }
    final cached = _mangaCache[key];
    if (cached != null) return Future.value(cached);
    final pending = _mangaFlights.pending(key);
    if (pending != null) return pending;

    final completer = _mangaFlights.start(key);
    // The original spelling matters only for searches. The numeric key is
    // already the complete GraphQL variable for an ID lookup.
    _pendingMangaQuery[key] = key is int ? key : title.trim();
    _mangaFlushTimer ??= Timer(_batchWindow, _flushManga);
    return completer.future;
  }

  void _flushManga() {
    _mangaFlushTimer = null;
    final numeric = _pendingMangaQuery.length > _titlesPerQuery
        ? _pendingMangaQuery.keys.take(_idsPerQuery)
            .takeWhile((key) => key is int).cast<int>().toList()
        : const <int>[];
    if (numeric.length > _titlesPerQuery) {
      // A leading ID-only run has exact identity and needs just one Page;
      // never reorder a later ID ahead of a queued title search.
      for (final id in numeric) {
        _pendingMangaQuery.remove(id);
      }
      unawaited(_runMangaIdBatch(numeric));
    } else {
      final keys = _pendingMangaQuery.keys.take(_titlesPerQuery).toList();
      // Aliases and completion keys share stable indices.
      final queries = <Object>[
        for (final key in keys) _pendingMangaQuery.remove(key)!,
      ];
      unawaited(_runMangaBatch(keys, queries));
    }
    if (_pendingMangaQuery.isNotEmpty) {
      _mangaFlushTimer = Timer(_batchWindow, _flushManga);
    }
  }

  // At most ten ID-only and ten title-only documents. Mixed alias layouts
  // are less predictable and can keep the existing transient construction.
  static final _uniformMangaDocuments = <int, String>{};

  static String _mangaDocument(List<Object> queries) {
    final params = <String>[];
    final fields = <String>[];
    for (var i = 0; i < queries.length; i++) {
      final byId = queries[i] is int;
      params.add(byId ? '\$m$i: Int' : '\$m$i: String');
      fields.add(
        'm$i: Page(perPage: 1) { media('
        '${byId ? 'idMal' : 'search'}: \$m$i, type: MANGA) { '
        'bannerImage coverImage { extraLarge large medium } } }',
      );
    }
    return 'query (${params.join(', ')}) { ${fields.join(' ')} }';
  }

  Future<void> _runMangaBatch(List<Object> keys, List<Object> queries) async {
    final variables = <String, dynamic>{};
    var byId = 0;
    for (var i = 0; i < queries.length; i++) {
      final query = queries[i];
      if (query is int) byId++;
      variables['m$i'] = query;
    }
    final count = queries.length;
    final shape = byId == 0 ? -count : (byId == count ? count : null);
    final document = shape == null
        ? _mangaDocument(queries)
        : (_uniformMangaDocuments[shape] ??= _mangaDocument(queries));

    Map<String, dynamic>? data;
    var answered = true;
    try {
      final response = await _post(<String, dynamic>{
        'query': document,
        'variables': variables,
      });
      final raw = response?['data'];
      data = raw is Map<String, dynamic> ? raw : null;
    } catch (e) {
      if (kDebugMode) debugPrint('[Artwork] AniList manga batch failed: $e');
      answered = false;
    }

    if (_disposed) return;
    for (var i = 0; i < keys.length; i++) {
      final page = data?['m$i'];
      final media = page is Map ? page['media'] : null;
      final first = media is List && media.isNotEmpty ? media.first : null;
      _completeManga(keys[i], _mangaArtFromRow(first as Object?), answered: answered);
    }
  }

  static const _MangaArt _emptyMangaArt = (cover: null, banner: null);

  _MangaArt _mangaArtFromRow(Object? row) {
    final banner = row is Map ? '${row['bannerImage'] ?? ''}'.trim() : '';
    return (
      cover: row is Map ? _coverUrl(row['coverImage']) : null,
      banner: banner.isEmpty || banner == 'null' ? null : banner,
    );
  }

  void _completeManga(Object key, _MangaArt art, {required bool answered}) {
    // Transport failures never teach us a known miss.
    if (answered) {
      _mangaCache.remove(key);
      _mangaCache[key] = art;
      while (_mangaCache.length > _cacheMax) {
        _mangaCache.remove(_mangaCache.keys.first);
      }
    }
    _mangaFlights.complete(key, art);
  }

  Future<void> _runMangaAliasFallback(List<int> ids) async {
    for (var start = 0; start < ids.length && !_disposed;
        start += _titlesPerQuery) {
      final batch = ids.skip(start).take(_titlesPerQuery).toList();
      await _runMangaBatch(batch, batch);
    }
  }

  void _unansweredMangaIds(List<int> ids) {
    if (_disposed) return;
    for (final id in ids) {
      _completeManga(id, _emptyMangaArt, answered: false);
    }
  }

  Future<void> _runMangaIdBatch(List<int> ids) async {
    Map<String, dynamic>? response;
    try {
      response = await _post(<String, dynamic>{
        'query': 'query (\$ids: [Int]) { Page(perPage: $_idsPerQuery) { '
            'pageInfo { hasNextPage } '
            'media(idMal_in: \$ids, type: MANGA) { idMal bannerImage '
            'coverImage { extraLarge large medium } } } }',
        'variables': <String, dynamic>{'ids': ids},
      });
    } catch (e) {
      if (kDebugMode) debugPrint('[Artwork] AniList manga ID batch failed: $e');
      _unansweredMangaIds(ids);
      return;
    }
    if (_disposed) return;
    final data = response?['data'];
    final page = data is Map ? data['Page'] : null;
    final media = page is Map ? page['media'] : null;
    final errors = response?['errors'];
    if (media is! List ||
        (errors != null && (errors is! List || errors.isNotEmpty))) {
      // Authorization/rate limits/server/GraphQL errors are not misses and
      // must not amplify into a burst of alias requests.
      _unansweredMangaIds(ids);
      return;
    }
    final pageInfo = page is Map ? page['pageInfo'] : null;
    var complete = pageInfo is Map && pageInfo['hasNextPage'] == false;
    final wanted = ids.toSet();
    final matches = <int, _MangaArt>{};
    final ambiguous = <int>{};
    for (final row in media) {
      final id = row is Map ? row['idMal'] : null;
      if (id is! int || !wanted.contains(id)) {
        complete = false;
        continue;
      }
      if (matches.containsKey(id)) {
        ambiguous.add(id);
      } else {
        matches[id] = _mangaArtFromRow(row as Object?);
      }
    }
    final retries = <int>[];
    for (final id in ids) {
      if (ambiguous.contains(id) || (!complete && !matches.containsKey(id))) {
        retries.add(id);
      } else {
        _completeManga(id, matches[id] ?? _emptyMangaArt, answered: true);
      }
    }
    // Only a legitimate partial/ambiguous Page may need exact old aliases.
    // They already have the established <=10 lookup bounds and semantics.
    if (retries.isNotEmpty) await _runMangaAliasFallback(retries);
  }

  // ---------------------------------------------------------------- AniList

  /// Unknown ids are simply absent from the page, so one bad id cannot cost
  /// the rest of the screen its artwork.
  Future<({Map<int, String> covers, Map<int, String> banners})>
  _aniListByMalIds(
    List<int> ids, {
    required bool needCovers,
    required bool needBanners,
  }) async {
    final query =
        'query (\$ids: [Int]) { Page(perPage: $_idsPerQuery) { '
        'media(idMal_in: \$ids, type: ANIME) { idMal'
        '${needBanners ? ' bannerImage' : ''}'
        '${needCovers ? ' coverImage { extraLarge large medium }' : ''}'
        ' } } }';

    final response = await _post(<String, dynamic>{
      'query': query,
      'variables': <String, dynamic>{'ids': ids},
    });
    final media = ((response?['data'] as Map?)?['Page'] as Map?)?['media'];
    // The response can carry both kinds, but a cover-only rail has no
    // reason to materialize a second map for unused backgrounds (and vice
    // versa). Mixed batches still read both fields in the same pass.
    final covers = needCovers ? <int, String>{} : const <int, String>{};
    final banners = needBanners ? <int, String>{} : const <int, String>{};
    if (media is! List) return (covers: covers, banners: banners);
    for (final raw in media) {
      if (raw is! Map) continue;
      final idMal = raw['idMal'];
      if (idMal is! num) continue;
      final id = idMal.toInt();
      if (needCovers) {
        final url = _coverUrl(raw['coverImage']);
        if (url != null) covers[id] = url;
      }
      if (needBanners) {
        final banner = '${raw['bannerImage'] ?? ''}'.trim();
        if (banner.isNotEmpty && banner != 'null') banners[id] = banner;
      }
    }
    return (covers: covers, banners: banners);
  }

  // Every title alias uses the same fields. Cache at most one document for
  // each batch length; titles themselves always live in fresh variables.
  static final _titleDocuments = List<String?>.filled(
    _titlesPerQuery + 1,
    null,
  );

  static String _titleDocument(int count) {
    final params = <String>[];
    final fields = <String>[];
    for (var i = 0; i < count; i++) {
      params.add('\$t$i: String');
      fields.add(
        't$i: Page(perPage: 1) { media(search: \$t$i, type: ANIME) { '
        'coverImage { extraLarge large medium } } }',
      );
    }
    return 'query (${params.join(', ')}) { ${fields.join(' ')} }';
  }

  /// Searches are aliased into one document. `Page` is used rather than a bare
  /// `Media` because a search that matches nothing then yields an empty list
  /// instead of a 404, which would discard every other result in the batch.
  Future<Map<String, String>> _aniListByTitles(
    List<String> keys,
    List<String> texts,
  ) async {
    final count = keys.length;
    final response = await _post(<String, dynamic>{
      'query': _titleDocuments[count] ??= _titleDocument(count),
      'variables': <String, dynamic>{
        for (var i = 0; i < count; i++) 't$i': texts[i],
      },
    });
    final data = response?['data'];
    final out = <String, String>{};
    if (data is! Map) return out;
    for (var i = 0; i < keys.length; i++) {
      final media = (data['t$i'] as Map?)?['media'];
      if (media is! List || media.isEmpty) continue;
      final url = _coverUrl((media.first as Map?)?['coverImage']);
      if (url != null) out[keys[i]] = url;
    }
    return out;
  }

  Future<Map<String, dynamic>?> _post(Map<String, dynamic> body) async {
    final response = await _dio.post<Map<String, dynamic>>(
      'https://graphql.anilist.co',
      data: body,
      options: Options(contentType: Headers.jsonContentType),
    );
    return response.data;
  }

  String? _coverUrl(Object? cover) {
    if (cover is! Map) return null;
    for (final size in const <String>['extraLarge', 'large', 'medium']) {
      final url = '${cover[size] ?? ''}'.trim();
      if (url.isNotEmpty) return url;
    }
    return null;
  }

  // ------------------------------------------------------- AniZip and Kitsu

  Future<({String? cover, String? banner})> _aniZipArtwork(
    int malId, {
    required bool needCover,
    required bool needBanner,
    required void Function(String)? onBannerReady,
  }) async {
    final data = await _aniZipMappings(malId);
    if (data == null || _disposed) return (cover: null, banner: null);

    // AniZip's TVDB backgrounds lead for banners; Kitsu leads for posters
    // since TVDB sometimes refuses poster requests.
    final images = data['images'];
    // A wide-only direct hit never needs to examine Kitsu's mappings.
    final directWide = needBanner && !needCover
        ? _pickWideAniZipImage(images)
        : null;
    if (directWide != null) return (cover: null, banner: directWide);
    final mappings = data['mappings'];
    final kitsuId = mappings is Map ? mappings['kitsu_id'] : null;
    final kitsu = kitsuId is num ? kitsuId.toInt() : null;
    // Without a usable Kitsu ID, both answers come from the same AniZip
    // rows. Classify them together instead of walking the rows twice.
    if (needCover && needBanner && (kitsu == null || kitsu <= 0)) {
      return _pickAniZipPosterAndWide(images);
    }
    final banner = needBanner && needCover
        ? _pickWideAniZipImage(images)
        : null;
    final needKitsuCover = needBanner && banner == null;
    Map<Object?, Object?>? attributes;
    if (kitsu != null && kitsu > 0 && (needCover || needKitsuCover)) {
      // The known backdrop will not change while Kitsu answers the poster.
      if (banner != null) onBannerReady?.call(banner);
      attributes = await _kitsuAttributes(kitsu);
    }
    return (
      cover: needCover
          ? _kitsuImage(attributes?['posterImage'], const [
                  'large',
                  'original',
                  'medium',
                ]) ??
                _imageOfType(images, const ['poster'])
          : null,
      banner:
          banner ??
          (needKitsuCover
              ? _kitsuImage(attributes?['coverImage'], const [
                  'original',
                  'large',
                  'small',
                ])
              : null),
    );
  }

  Map<int, Future<Map<String, dynamic>?>>? _aniZipInFlight;

  Future<Map<String, dynamic>?> _aniZipMappings(int malId) {
    final active = _aniZipInFlight ??= {};
    // Separate poster/backdrop batches can overlap for the same title.
    // Share only the pending source metadata, not the projected answer.
    return active.putIfAbsent(
      malId,
      () => _fetchAniZipMappings(malId).whenComplete(() {
        active.remove(malId);
      }),
    );
  }

  Future<Map<String, dynamic>?> _fetchAniZipMappings(int malId) async {
    try {
      final mapping = await _dio.get<Map<String, dynamic>>(
        'https://api.ani.zip/mappings',
        queryParameters: <String, dynamic>{'mal_id': malId},
      );
      return mapping.data;
    } catch (e) {
      if (kDebugMode) debugPrint('[Artwork] AniZip lookup failed: $e');
      return null;
    }
  }

  /// Fanart wins over background, which wins over banner. Keep the first
  /// value at each priority and continue just far enough for higher ones.
  String? _pickWideAniZipImage(Object? images) {
    if (images is! List) return null;
    String? background;
    String? banner;
    for (final raw in images) {
      if (raw is! Map) continue;
      switch ('${raw['coverType']}'.toLowerCase()) {
        case 'fanart':
          final url = '${raw['url']}'.trim();
          if (url.isNotEmpty) return url;
        case 'background' when background == null:
          final url = '${raw['url']}'.trim();
          if (url.isNotEmpty) background = url;
        case 'banner' when background == null && banner == null:
          final url = '${raw['url']}'.trim();
          if (url.isNotEmpty) banner = url;
      }
    }
    return background ?? banner;
  }

  ({String? cover, String? banner}) _pickAniZipPosterAndWide(Object? images) {
    if (images is! List) return (cover: null, banner: null);
    String? poster;
    String? fanart;
    String? background;
    String? banner;
    for (final raw in images) {
      if (raw is! Map) continue;
      switch ('${raw['coverType']}'.toLowerCase()) {
        case 'poster' when poster == null:
          final url = '${raw['url']}'.trim();
          if (url.isNotEmpty) poster = url;
        case 'fanart' when fanart == null:
          final url = '${raw['url']}'.trim();
          if (url.isNotEmpty) fanart = url;
        case 'background' when fanart == null && background == null:
          final url = '${raw['url']}'.trim();
          if (url.isNotEmpty) background = url;
        case 'banner'
            when fanart == null && background == null && banner == null:
          final url = '${raw['url']}'.trim();
          if (url.isNotEmpty) banner = url;
      }
      if (poster != null && fanart != null) break;
    }
    return (cover: poster, banner: fanart ?? background ?? banner);
  }

  /// The first image whose `coverType` is one of [types], in that order.
  String? _imageOfType(Object? images, List<String> types) {
    if (images is! List) return null;
    for (final type in types) {
      for (final raw in images) {
        if (raw is! Map) continue;
        if ('${raw['coverType']}'.toLowerCase() != type) continue;
        final url = '${raw['url']}'.trim();
        if (url.isNotEmpty) return url;
      }
    }
    return null;
  }

  Map<int, Future<Map<Object?, Object?>?>>? _kitsuInFlight;

  Future<Map<Object?, Object?>?> _kitsuAttributes(int kitsuId) {
    final active = _kitsuInFlight ??= {};
    // Separate MAL rows can map to the same Kitsu title. Join only active
    // work; a failed fetch is not a lasting metadata answer.
    return active.putIfAbsent(
      kitsuId,
      () => _fetchKitsuAttributes(kitsuId).whenComplete(() {
        active.remove(kitsuId);
      }),
    );
  }

  Future<Map<Object?, Object?>?> _fetchKitsuAttributes(int kitsuId) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        'https://kitsu.app/api/edge/anime/$kitsuId',
        // Both fields let concurrent aliases keep sharing this request.
        queryParameters: const <String, dynamic>{
          'fields[anime]': 'posterImage,coverImage',
        },
        options: Options(
          headers: <String, String>{'Accept': 'application/vnd.api+json'},
        ),
      );
      final data = response.data?['data'];
      final attributes = data is Map ? data['attributes'] : null;
      return attributes is Map ? attributes : null;
    } catch (e) {
      if (kDebugMode) debugPrint('[Artwork] Kitsu lookup failed: $e');
      return null;
    }
  }

  String? _kitsuImage(Object? image, List<String> sizes) {
    if (image is! Map) return null;
    for (final size in sizes) {
      final url = '${image[size] ?? ''}'.trim();
      if (url.isNotEmpty) return url;
    }
    return null;
  }
}

@riverpod
ArtworkFallbackService artworkFallbackService(Ref ref) {
  final service = ArtworkFallbackService._owned(
    ref.watch(dioClientProvider),
    ref.watch(storageServiceProvider),
    // Cards use ref.read; hold the service only while this lookup is joinable.
    () => ref.keepAlive().close,
  );
  ref.onDispose(service._dispose);
  return service;
}
