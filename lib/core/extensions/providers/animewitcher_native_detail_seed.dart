part of 'animewitcher_native_provider.dart';

typedef _DetailSeedEntry = ({
  Map<String, dynamic>? fields,
  DateTime expires,
});

/// Public metadata for the anime's first viewport. The provider owns this
/// independently of its authoritative details/cache/inflight requests.
/// A field mask is not a full title document and cannot satisfy trailers,
/// relationships, playback, airing, or account reads.
class _NativeDetailsSeedCache {
  static const _maxBatch = 30;
  static const _maxEntries = 240;
  static const _ttl = Duration(minutes: 5);
  static const _missingTtl = Duration(seconds: 30);

  // These are the fields the existing native details header mapper actually
  // consumes. Never fetch the full details/rating map or runtime payloads.
  static const fieldPaths = <String>[
    'name',
    'english_title',
    'story',
    'description',
    'details.story',
    'details.description',
    'details.english_title',
    'poster.original',
    'poster.full',
    'poster.extraLarge',
    'poster.extra_large',
    'poster.extralarge',
    'poster.xlarge',
    'poster.large',
    'poster.medium',
    'poster_uri',
    'cover_uri',
    'poster_url_aniList',
    'posterUrlAniList',
    'type',
    'details.type',
    'state',
    'status',
    'details.state',
    'details.status',
    'year',
    'details.year',
    'details.season',
    'details.season_name',
    'details.seasonName',
    'details.eps_num',
    'details.episodes',
    'details.source',
    'source',
    'details.duration',
    'duration',
    'details.age',
    'details.age_rating',
    'details.content_rating',
    'tags',
    'details.mal_mean',
    'details.mal_score',
    'mal_id',
    'malId',
    'malID',
    'details.mal_id',
    'details.malId',
    'details.malID',
    'rating.rate',
    // Actual IMDb fallback when MAL is absent, not a speculative score.
    'imdb_id',
    'imdbId',
    'imdbID',
    'details.imdb_id',
    'details.imdbId',
    'details.imdbID',
    'imdb_rate',
    'imdbRate',
    'imdb_score',
    'imdbScore',
    'details.imdb_rate',
    'details.imdbRate',
    'details.imdb_score',
    'details.imdbScore',
  ];

  final _entries = <String, _DetailSeedEntry>{};
  final _reads = <String, Future<void>>{};
  // At most two masked metadata batches active on one native provider, even
  // when several rails ask at the same time. Full details IO remains separate.
  final _lanes = <Future<void>>[Future.value(), Future.value()];
  int _nextLane = 0;

  String? _id(
    AnimeWitcherNativeProvider provider,
    MultimediaItem item,
  ) {
    final native = item.provider?.trim() ?? '';
    if (native != provider.packageName && native != 'AnimeWitcher') return null;
    if (item.contentType != MultimediaContentType.anime &&
        item.contentType != MultimediaContentType.series &&
        item.contentType != MultimediaContentType.movie) {
      return null;
    }
    final uri = safeTryParseUri(item.url);
    final id = AnimeWitcherSyncIds.animeIdFromUrl(item.url);
    if (uri == null ||
        !const {'http', 'https'}.contains(uri.scheme) ||
        uri.userInfo.isNotEmpty ||
        uri.pathSegments.length != 2 ||
        id == null ||
        id == '.' ||
        id == '..' ||
        RegExp(r'[/\\\x00-\x1f\x7f]').hasMatch(id) ||
        // At most three UTF-8 bytes per UTF-16 unit, including replacement
        // characters for unpaired surrogates. Longer IDs keep the exact bound.
        (id.length > 500 && utf8.encode(id).length > 1500)) {
      return null;
    }
    if (provider.hidesEcchiInDiscovery &&
        provider._containsEcchiTag(item.tags ?? const [])) {
      return null;
    }
    return id;
  }

  _DetailSeedEntry? _cached(String id) {
    final entry = _entries.remove(id);
    if (entry == null || !entry.expires.isAfter(DateTime.now())) return null;
    // Keep recently visible cards warm, not every title ever scrolled past.
    _entries[id] = entry;
    return entry;
  }

  void _remember(String id, Map<String, dynamic>? fields) {
    _entries.remove(id);
    _entries[id] = (
      fields: fields,
      expires: DateTime.now().add(fields == null ? _missingTtl : _ttl),
    );
    while (_entries.length > _maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  void invalidate(String id) {
    _entries.remove(id);
    _reads.remove(id);
  }

  static bool _hasText(String? value) => value?.trim().isNotEmpty == true;

  // A card already carrying every piece of first-view metadata should not
  // spend a second request fetching it again. Unknown values stay unknown;
  // only explicit score keys (including a genuine 0) establish coverage.
  static bool _completeItem(MultimediaItem item) {
    final sync = item.syncData ?? const <String, String>{};
    return item.title.trim().isNotEmpty &&
        item.posterUrl.trim().isNotEmpty &&
        _hasText(item.bannerUrl) &&
        _hasText(item.description) &&
        (_hasText(item.catalogType) || _hasText(sync['awType'])) &&
        _hasText(sync['awState']) &&
        (item.year != null || _hasText(sync['awYear'])) &&
        (_hasText(sync['awSeason']) || _hasText(sync['awSeasonName'])) &&
        _hasText(sync['awEpisodes']) &&
        _hasText(sync['awSource']) &&
        (item.duration != null || _hasText(sync['awDuration'])) &&
        (_hasText(item.contentRating) || _hasText(sync['awAge'])) &&
        item.tags != null &&
        sync.containsKey('awScore') &&
        (sync.containsKey('awMalScore') || sync.containsKey('awImdbScore')) &&
        // A visible external score also needs its real source ID.
        ((double.tryParse(sync['awMalScore'] ?? '') ?? 0) <= 0 ||
            _hasText(sync['malId'] ?? sync['mal_id'] ?? sync['awMalId']) ||
            _hasText(sync['awImdbId'] ?? item.imdbId)) &&
        ((double.tryParse(sync['awImdbScore'] ?? '') ?? 0) <= 0 ||
            _hasText(sync['awImdbId'] ?? item.imdbId));
  }

  // Preserve only the requested hierarchy (including legacy field names).
  // Even if a test adapter or server returns additional data, it cannot enter
  // the seed cache. Native cards may originally come from full Algolia hits.
  // The mask's shape is constant. Do not split every path again for each
  // of the many cards returned by one metadata batch.
  static final _projectedPaths = fieldPaths.map((path) {
    final split = path.split('.');
    return (
      path: path,
      parent: split.length == 1 ? null : split.first,
      child: split.length == 1 ? null : split.last,
    );
  }).toList(growable: false);

  int _debugLegacyParentDecodes = 0;

  Map<String, dynamic> _projectFields(
    AnimeWitcherNativeProvider provider,
    Map<String, dynamic> source,
  ) {
    final fields = <String, dynamic>{};
    // Only immutable string parents are shared during this projection.
    // Preserve each original map read/normalization and legacy string decode.
    Map<String, ({String raw, Map<String, dynamic> fields})>? legacyParents;
    bool scalar(dynamic value) =>
        value == null || value is String || value is num || value is bool;
    for (final descriptor in _projectedPaths) {
      final path = descriptor.path;
      final parentName = descriptor.parent;
      if (parentName == null) {
        if (!source.containsKey(path)) continue;
        final value = source[path];
        if (path == 'tags' && value is List) {
          fields[path] = List<String>.unmodifiable(value.whereType<String>());
        } else if (scalar(value)) {
          fields[path] = value;
        }
        continue;
      }
      final raw = source[parentName];
      // A non-map, non-string parent cannot supply a nested child. Do not
      // allocate the same empty normalization for each masked field.
      if (raw is! Map && raw is! String) continue;
      final Map<String, dynamic> parent;
      if (raw is String) {
        final previous = legacyParents?[parentName];
        if (previous != null && previous.raw == raw) {
          parent = previous.fields;
        } else {
          assert(() {
            _debugLegacyParentDecodes++;
            return true;
          }());
          parent = provider._readHitMap(raw);
          (legacyParents ??= {})[parentName] = (raw: raw, fields: parent);
        }
      } else {
        parent = provider._readHitMap(raw);
      }
      final child = descriptor.child!;
      if (!parent.containsKey(child)) continue;
      final value = parent[child];
      if (!scalar(value)) continue;
      final output = fields.putIfAbsent(
        parentName,
        () => <String, dynamic>{},
      ) as Map<String, dynamic>;
      output[child] = value;
    }
    return fields;
  }

  // An authoritative full memory hit is faster and more complete than any
  // one masked request. Project its header without writing a partial result
  // back into either the raw-document or full-detail cache.
  Map<String, dynamic>? _fullSource(
    AnimeWitcherNativeProvider provider,
    String id,
  ) {
    final now = DateTime.now();
    final details = provider._detailSourceCache[id];
    if (details != null &&
        provider._detailSourceExpiresAt[id]?.isAfter(now) == true) {
      return details;
    }
    final document = provider._animeDocumentCache[id];
    if (document != null &&
        provider._animeDocumentExpiresAt[id]?.isAfter(now) == true) {
      return document;
    }
    return null;
  }

  bool _acceptFields(
    AnimeWitcherNativeProvider provider,
    Map<String, dynamic> fields,
  ) =>
      fields.isNotEmpty &&
      !(provider.hidesEcchiInDiscovery &&
          provider._containsEcchiTag(provider._stringList(fields['tags'])));

  MultimediaItem? _merge(
    AnimeWitcherNativeProvider provider,
    MultimediaItem item,
    String id,
    Map<String, dynamic> fields,
  ) {
    if (!_acceptFields(provider, fields)) return null;
    final details = provider._map(fields['details']);
    final type = provider._catalogTypeFromHit(fields, details);
    final state = provider._text(
      details['state'] ??
          details['status'] ??
          fields['state'] ??
          fields['status'],
    );
    final mapped = provider._itemFromDetailsSource(
      item.url,
      _AnimeRoute(animeId: id, hit: const {}),
      fields,
    );
    // Reuse the established details parser for scores, story cleanup and age,
    // then preserve every non-header field from the actual card. A missing
    // masked status/type must not turn into "ongoing" or "anime" by default.
    // Real wide cover is preferred; do not overwrite an existing banner with
    // a poster merely because the provider's full details has that fallback.
    final title = provider._firstText(fields, const ['name', 'english_title']);
    final banner = provider._bannerFromHit(fields);
    final posterFields = provider._readHitMap(fields['poster']);
    final hasRealPoster = provider._text(fields['poster_uri']).isNotEmpty ||
        provider._aniListPosterFromHit(fields).isNotEmpty ||
        ['medium', ...AnimeWitcherNativeProvider._largePosterKeys].any(
          (key) => provider._text(posterFields[key]).isNotEmpty,
        );
    final canUsePoster = hasRealPoster || item.posterUrl.isEmpty;
    final sync = <String, String>{
      ...?item.syncData,
      ...?mapped.syncData,
      if (type != null && type.isNotEmpty) 'awType': type,
    };
    return item.copyWith(
      title: title.isEmpty ? null : title,
      description: mapped.description,
      posterUrl: canUsePoster && mapped.posterUrl.isNotEmpty
          ? mapped.posterUrl
          : null,
      fullPosterUrl: canUsePoster && _hasText(mapped.fullPosterUrl)
          ? mapped.fullPosterUrl
          : null,
      bannerUrl: banner.isEmpty ? null : banner,
      contentType: type == null
          ? null
          : provider._isMovieType(type)
              ? MultimediaContentType.movie
              : MultimediaContentType.anime,
      catalogType: type,
      status: state.isEmpty ? null : mapped.status,
      year: mapped.year,
      score: mapped.score,
      duration: mapped.duration,
      tags: fields['tags'] is List ? mapped.tags : null,
      contentRating: mapped.contentRating,
      imdbId: mapped.imdbId,
      syncData: sync.isEmpty ? null : Map.unmodifiable(sync),
    );
  }

  void rememberCatalogHit(
    AnimeWitcherNativeProvider provider,
    MultimediaItem item,
    Map<String, dynamic> source,
  ) {
    // Most card lists have no story or age information. Cheap rejection
    // avoids projecting large source maps for every card.
    final details = provider._readHitMap(source['details']);
    // Age is required for a complete seed. Reject an incomplete row before
    // converting its potentially long story a second time.
    if (provider._text(
          details['age'] ?? details['age_rating'] ?? details['content_rating'],
        ).isEmpty ||
        provider._text(
          source['story'] ??
              source['description'] ??
              details['story'] ??
              details['description'],
        ).isEmpty) {
      return;
    }
    final id = _id(provider, item);
    if (id == null || _cached(id) != null) return;
    final fields = _projectFields(provider, source);
    final merged = _merge(provider, item, id, fields);
    if (merged != null && _completeItem(merged)) _remember(id, fields);
  }

  bool _readyFields(
    AnimeWitcherNativeProvider provider,
    MultimediaItem item,
    String id,
    Map<String, dynamic> fields,
  ) {
    // Projected parents are ordinary owned maps. Numeric HTML character
    // references can have special parser behavior and nonfinite durations
    // may throw during conversion. Preserve the original full path for
    // those inputs, including the order of the live preference reads.
    final rawDetails = fields['details'];
    final details = rawDetails is Map<String, dynamic>
        ? rawDetails
        : const <String, dynamic>{};
    final story = fields['story'] ??
        fields['description'] ??
        details['story'] ??
        details['description'];
    final nestedDuration = details['duration'];
    final duration = fields['duration'];
    if ((story is String && story.contains('&#')) ||
        (nestedDuration is num && !nestedDuration.isFinite) ||
        (duration is num && !duration.isFinite)) {
      return _merge(provider, item, id, fields) != null;
    }
    if (!_acceptFields(provider, fields)) return false;
    // The full mapper samples this live artwork preference once. Preserve
    // that read (and storage errors), without constructing its discarded
    // artwork/model; injected storage callbacks still see the same sample.
    provider._settings.isHighQualityPostersEnabled();
    return true;
  }

  /// Same authoritative-before-mask order, LRU touch, negative entry and
  /// card eligibility as lookup. A ready viewport never consumes the model.
  bool isReady(
    AnimeWitcherNativeProvider provider,
    MultimediaItem item,
  ) {
    final id = _id(provider, item);
    if (id == null) return false;
    final full = _fullSource(provider, id);
    if (full != null) {
      return _readyFields(provider, item, id, _projectFields(provider, full));
    }
    final entry = _cached(id);
    if (entry != null) {
      final fields = entry.fields;
      return fields != null && _readyFields(provider, item, id, fields);
    }
    return _completeItem(item);
  }

  MultimediaItem? lookup(
    AnimeWitcherNativeProvider provider,
    MultimediaItem item,
  ) {
    final id = _id(provider, item);
    if (id == null) return null;
    final full = _fullSource(provider, id);
    if (full != null) {
      return _merge(provider, item, id, _projectFields(provider, full));
    }
    final entry = _cached(id);
    if (entry != null) {
      final fields = entry.fields;
      return fields == null ? null : _merge(provider, item, id, fields);
    }
    return _completeItem(item) ? item : null;
  }

  Future<MultimediaItem?>? pending(
    AnimeWitcherNativeProvider provider,
    MultimediaItem item,
  ) {
    final id = _id(provider, item);
    final read = id == null ? null : _reads[id];
    return read?.then((_) => lookup(provider, item));
  }

  Future<void> prefetch(
    AnimeWitcherNativeProvider provider,
    Iterable<MultimediaItem> items,
  ) async {
    final ids = <String>{};
    final waiting = <Future<void>>{};
    for (final item in items) {
      final id = _id(provider, item);
      if (id == null) continue;
      final active = _reads[id];
      if (active != null) {
        waiting.add(active);
        continue;
      }
      if (_cached(id) != null ||
          _fullSource(provider, id) != null ||
          _completeItem(item)) {
        continue;
      }
      // A title already being opened should not trigger a redundant masked
      // lookup while the full public detail source is already on its way.
      final detail = provider._detailSourceRequests[id];
      final document = provider._animeDocumentRequests[id];
      final full = detail ?? document;
      if (full != null) {
        waiting.add(full.then<void>((_) {}, onError: (Object _) {}));
        continue;
      }
      ids.add(id);
    }
    final ordered = ids.toList(growable: false);
    for (var offset = 0; offset < ordered.length; offset += _maxBatch) {
      final chunk = ordered.sublist(
        offset,
        (offset + _maxBatch).clamp(0, ordered.length).toInt(),
      );
      final lane = _nextLane++ % _lanes.length;
      final batch = _lanes[lane].then(
        (_) => _fetch(provider, chunk),
      );
      _lanes[lane] = batch.then<void>((_) {}, onError: (Object _) {});
      for (final id in chunk) {
        late final Future<void> running;
        // Best effort: a failed prefetch must not block a detail route, cache
        // a false absence, or surface a background error to the caller.
        running = batch.then<void>((rows) {
          if (identical(_reads[id], running)) {
            final fields = rows[id];
            if (fields == null || fields.isNotEmpty) _remember(id, fields);
          }
        }, onError: (Object _) {}).whenComplete(() {
          if (identical(_reads[id], running)) _reads.remove(id);
        });
        _reads[id] = running;
        waiting.add(running);
      }
    }
    await Future.wait(waiting);
  }

  Future<Map<String, Map<String, dynamic>?>> _fetch(
    AnimeWitcherNativeProvider provider,
    List<String> ids,
  ) async {
    final expected = {
      for (final id in ids)
        provider._firestoreDocumentName('anime_list/$id'): id,
    };
    final response = await provider._dio.post<dynamic>(
      provider._firestoreBatchGetUrl(),
      data: {
        'documents': expected.keys.toList(growable: false),
        'mask': {'fieldPaths': fieldPaths},
      },
      options: provider._firestoreStreamOptions(
        timeout: AnimeWitcherNativeProvider._serverTimeout,
      ),
    );
    final status = response.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      throw StateError('AnimeWitcher preview metadata request failed.');
    }
    final fieldsById = provider._firestoreBatchFields(response.data, expected);
    // Firestore can reorder rows. Every requested canonical ID still needs
    // an explicit found/missing result; do not turn a truncated stream into
    // a cache entry that suppresses later retries.
    if (fieldsById.length != expected.length) {
      throw const FormatException('Incomplete preview metadata batch');
    }
    return {
      for (final entry in fieldsById.entries)
        entry.key: entry.value == null
            ? null
            : _projectFields(provider, entry.value!),
    };
  }
}
