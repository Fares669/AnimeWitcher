part of 'animewitcher_native_provider.dart';

/// Public first-viewport data only. Keep the masked projections out of the
/// full manga Details cache: chapters and reference details load as before.
class _MangaPreviewSeeds {
  static const _batchSize = 12;
  static const _capacity = 120;
  static const _ttl = Duration(minutes: 2);
  static const _batchTimeout = Duration(seconds: 4);
  static const _mask = <String>[
    'name', 'manga_name', 'title',
    'english_title', 'englishTitle', 'name_english', 'manga_name_english',
    'details.english_title', 'details.englishTitle',
    'details.name_english', 'details.manga_name_english',
    'story', 'story_ar', 'details.story', 'tags',
    'poster.large', 'poster.medium', 'poster.small', 'poster.url', 'poster.uri',
    'image', 'poster_uri', 'posterUrl', 'poster_url', 'cover_uri', 'coverUrl',
    'mal_id', 'malId', 'aniList_id', 'anilist_id', 'anilistId',
  ];

  final _entries = <String, (DateTime, MultimediaItem)>{};
  final _pending = <String, Future<void>>{};
  DateTime? _backoffUntil;

  bool _hasSummary(MultimediaItem item) =>
      item.description?.trim().isNotEmpty == true &&
      item.tags?.isNotEmpty == true &&
      item.posterUrl.trim().isNotEmpty;

  int _debugProjections = 0;

  MultimediaItem _project(MultimediaItem base, MultimediaItem source) {
    assert(() {
      _debugProjections++;
      return true;
    }());
    return base.copyWith(
        title: source.title.trim().isEmpty ? base.title : source.title,
        description: source.description?.trim().isNotEmpty == true
            ? source.description
            : base.description,
        tags: source.tags?.isNotEmpty == true ? source.tags : base.tags,
        posterUrl: source.posterUrl.trim().isEmpty
            ? base.posterUrl
            : source.posterUrl,
        bannerUrl: source.bannerUrl ?? base.bannerUrl,
        syncData: {
          ...?base.syncData,
          for (final key in ['mangaId', 'malId', 'anilistId', 'englishTitle'])
            if (source.syncData?[key] case final value?) key: value,
        },
      );
  }

  MultimediaItem? _cachedSource(
    AnimeWitcherNativeProvider provider,
    String id,
  ) {
    final now = DateTime.now();
    final known = provider._mangaDetailsCache[id];
    if (known != null &&
        provider._mangaDetailsExpiresAt[id]?.isAfter(now) == true) {
      return known;
    }
    final entry = _entries[id];
    if (entry != null) {
      if (entry.$1.isAfter(now)) return entry.$2;
      _entries.remove(id);
    }
    return null;
  }

  bool _isReady(
    AnimeWitcherNativeProvider provider,
    MultimediaItem item,
    String id,
  ) => _cachedSource(provider, id) != null || _hasSummary(item);

  bool isReady(AnimeWitcherNativeProvider provider, MultimediaItem item) {
    final id = AnimeWitcherSyncIds.nativePreviewMangaId(item);
    return id != null && _isReady(provider, item, id);
  }

  MultimediaItem? cached(
    AnimeWitcherNativeProvider provider,
    MultimediaItem item,
  ) {
    final id = AnimeWitcherSyncIds.nativePreviewMangaId(item);
    if (id == null) return null;
    final source = _cachedSource(provider, id);
    if (source != null) return _project(item, source);
    return _hasSummary(item) ? item : null;
  }

  Future<MultimediaItem?> load(
    AnimeWitcherNativeProvider provider,
    MultimediaItem item,
  ) async {
    final id = AnimeWitcherSyncIds.nativePreviewMangaId(item);
    if (id == null) return null;
    final ready = cached(provider, item);
    if (ready != null) return ready;
    final warming = _pending[id];
    if (warming != null) {
      // A speculative batch is only an optimization. If it is slow or did
      // not answer for this exact ID, the canonical Details read still works.
      try {
        await warming.timeout(const Duration(milliseconds: 650));
      } on TimeoutException {
        // Serve this opened card without waiting on the other visible titles.
      }
      final warmed = cached(provider, item);
      if (warmed != null) return warmed;
    }
    try {
      return _project(item, await provider.getMangaDetails(item.url));
    } catch (_) {
      // Retain the source card when public details are offline/unavailable.
      return null;
    }
  }

  Future<void> prefetch(
    AnimeWitcherNativeProvider provider,
    Iterable<MultimediaItem> items,
  ) async {
    final budget = _batchSize - _pending.length;
    if (budget <= 0 || _backoffUntil?.isAfter(DateTime.now()) == true) return;
    final ids = <String>{};
    for (final item in items) {
      final id = AnimeWitcherSyncIds.nativePreviewMangaId(item);
      if (id == null ||
          _pending.containsKey(id) ||
          provider._mangaDetailsRequests.containsKey(id) ||
          _isReady(provider, item, id)) {
        continue;
      }
      ids.add(id);
      if (ids.length >= budget) break;
    }
    if (ids.isEmpty) return;
    late final Future<void> request;
    request = _readBatch(provider, ids).whenComplete(() {
      for (final id in ids) {
        if (identical(_pending[id], request)) _pending.remove(id);
      }
    });
    for (final id in ids) {
      _pending[id] = request;
    }
    await request;
  }

  Future<void> _readBatch(
    AnimeWitcherNativeProvider provider,
    Set<String> ids,
  ) async {
    final names = {
      for (final id in ids) provider._firestoreDocumentName('manga_list/$id'): id,
    };
    void backoff() =>
        _backoffUntil = DateTime.now().add(const Duration(minutes: 5));
    try {
      final response = await provider._dio.post<dynamic>(
        provider._firestoreBatchGetUrl(),
        data: {
          'documents': names.keys.toList(growable: false),
          'mask': {'fieldPaths': _mask},
        },
        options: provider._jsonOptions(timeout: _batchTimeout)
          ..responseType = ResponseType.plain,
      );
      final status = response.statusCode;
      if (status != null && (status < 200 || status >= 300)) {
        if (status == 401 || status == 403 || status == 429) backoff();
        return;
      }
      final completed = <String, MultimediaItem>{};
      for (final raw in _rows(response.data)) {
        final row = provider._readHitMap(raw);
        if (row.containsKey('error')) {
          backoff();
          return;
        }
        final found = provider._readHitMap(row['found']);
        final id = names[found['name']];
        if (id == null || completed.containsKey(id) || found['fields'] is! Map) {
          continue;
        }
        completed[id] = mapAnimeWitcherMangaHit({
          ...provider._firestoreFields(found['fields']),
          'objectID': id,
        });
      }
      final expires = DateTime.now().add(_ttl);
      for (final entry in completed.entries) {
        _entries.remove(entry.key);
        if (_entries.length >= _capacity) _entries.remove(_entries.keys.first);
        _entries[entry.key] = (expires, entry.value);
      }
    } on DioException catch (error) {
      if (const {401, 403, 429}.contains(error.response?.statusCode)) backoff();
    } catch (_) {
      // An absent or broken response cannot become a negative cache entry.
    }
  }

  /// Firestore returns both JSON arrays and newline-delimited objects.
  Iterable<dynamic> _rows(dynamic data) sync* {
    if (data is List) {
      yield* data;
    } else if (data is Map) {
      yield data;
    } else if (data is String && data.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(data);
        if (decoded is List) {
          yield* decoded;
        } else if (decoded is Map) {
          yield decoded;
        }
      } on FormatException {
        for (final line in const LineSplitter().convert(data)) {
          try {
            final row = jsonDecode(line);
            if (row is Map) yield row;
          } on FormatException {
            // Keep earlier complete rows from an interrupted stream.
          }
        }
      }
    }
  }
}
