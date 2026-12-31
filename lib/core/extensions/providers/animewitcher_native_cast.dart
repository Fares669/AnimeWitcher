part of 'animewitcher_native_provider.dart';

/// A native cast page is independent of the list's displayed likes ordering:
/// the continuation is the last relation document read from Firestore.
class AnimeWitcherCastPage {
  const AnimeWitcherCastPage({required this.items, this.cursor});

  final List<Actor> items;
  final AnimeWitcherCastCursor? cursor;
  bool get hasMore => cursor != null;
}

/// An opaque position bound to one provider, anime and selection of roles.
class AnimeWitcherCastCursor {
  const AnimeWitcherCastCursor._(
    this._cache,
    this._animeId,
    this._role,
    this._next,
  );

  final _AnimeWitcherCastCache _cache;
  final String _animeId;
  final String? _role;
  final Map<String, String> _next;
}

typedef _CastRefKey = ({
  String animeId,
  String role,
  int? limit,
  String? after,
});

typedef _CastCached<T> = ({T value, DateTime expires});

class _AnimeWitcherCastCache {
  static const _pageSize = 24;
  static const _batchSize = 24;
  static const _referenceTtl = Duration(minutes: 5);
  static const _summaryTtl = Duration(minutes: 10);
  static const _missingTtl = Duration(minutes: 1);
  static const _maxRefPages = 256;
  static const _maxSummaries = 1024;
  static const _roles = ['Main', 'Supporting'];

  // Only the bounded public summaries and relation positions are retained.
  // In particular, no biographies, voice actors, credentials or account
  // favorite markers are cached here.
  final _refs = <_CastRefKey, _CastCached<List<String>>>{};
  final _refReads = <_CastRefKey, Future<List<String>>>{};
  final _summaries = <String, _CastCached<_CastSummary?>>{};
  final _summaryReads = <String, Future<_CastSummary?>>{};

  static bool _validId(String value) =>
      value.isNotEmpty &&
      value != '.' &&
      value != '..' &&
      !RegExp(r'[/\\\x00-\x1f\x7f]').hasMatch(value) &&
      utf8.encode(value).length <= 1500;

  static String? _normalizeRole(String? value) => switch (
    value?.trim().toLowerCase()
  ) {
    null || '' => null,
    'main' => 'Main',
    'supporting' => 'Supporting',
    _ => value!.trim(),
  };

  static List<String> _roleList(String? role) =>
      role == null ? _roles : [role];

  static _CastCached<V>? _cached<K, V>(
    Map<K, _CastCached<V>> cache,
    K key,
  ) {
    final stored = cache[key];
    if (stored == null) return null;
    cache.remove(key);
    if (!stored.expires.isAfter(DateTime.now())) return null;
    cache[key] = stored;
    return stored;
  }

  static void _remember<K, V>(
    Map<K, _CastCached<V>> cache,
    K key,
    V value,
    Duration ttl,
    int maxEntries,
  ) {
    cache.remove(key);
    cache[key] = (value: value, expires: DateTime.now().add(ttl));
    while (cache.length > maxEntries) {
      cache.remove(cache.keys.first);
    }
  }

  Future<List<String>> _readRefs(
    AnimeWitcherNativeProvider provider,
    _CastRefKey key, {
    required bool forceRefresh,
  }) {
    final existing = _refReads[key];
    if (existing != null) return existing;
    if (!forceRefresh) {
      final cached = _cached(_refs, key);
      if (cached != null) return Future.value(cached.value);
    }
    late final Future<List<String>> running;
    running = _fetchRefs(provider, key).then((items) {
      _remember(_refs, key, items, _referenceTtl, _maxRefPages);
      return items;
    }).whenComplete(() {
      if (identical(_refReads[key], running)) _refReads.remove(key);
    });
    _refReads[key] = running;
    return running;
  }

  Future<List<String>> _fetchRefs(
    AnimeWitcherNativeProvider provider,
    _CastRefKey key,
  ) async {
    final collection = 'anime_list/${key.animeId}/characters';
    final response = await provider._dio.post<dynamic>(
      provider._firestoreRunQueryUrl('anime_list/${key.animeId}'),
      data: {
        'structuredQuery': {
          'from': [
            {'collectionId': 'characters'},
          ],
          // Only relation identity is needed. Request the small role field
          // and keep the existing server-side exact role filter.
          'select': {
            'fields': [
              {'fieldPath': 'role'},
            ],
          },
          'where': {
            'fieldFilter': {
              'field': {'fieldPath': 'role'},
              'op': 'EQUAL',
              'value': {'stringValue': key.role},
            },
          },
          'orderBy': [
            {
              'field': {'fieldPath': '__name__'},
              'direction': 'ASCENDING',
            },
          ],
          if (key.after case final after?)
            'startAt': {
              'values': [
                {
                  'referenceValue': provider._firestoreDocumentName(
                    '$collection/$after',
                  ),
                },
              ],
              'before': false,
            },
          if (key.limit case final limit?) 'limit': limit,
        },
      },
      options: provider._firestoreStreamOptions(),
    );
    final status = response.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      throw StateError('AnimeWitcher character reference query failed.');
    }
    final ids = <String>{};
    final prefix = '${provider._firestoreDocumentName(collection)}/';
    for (final row in provider._firestoreStreamRows(response.data)) {
      if (provider._isFirestoreErrorRow(row)) {
        throw StateError('AnimeWitcher character reference query failed.');
      }
      final document = provider._readHitMap(row['document']);
      if (document.isEmpty) {
        // Firestore returns metadata-only readTime rows for an empty result.
        if (row.containsKey('readTime') || row.containsKey('skippedResults')) {
          continue;
        }
        throw const FormatException('Invalid AnimeWitcher cast relation row');
      }
      final name = document['name'];
      if (name is! String || !name.startsWith(prefix)) {
        throw const FormatException('Unexpected AnimeWitcher cast relation');
      }
      final id = name.substring(prefix.length);
      if (!_validId(id)) {
        throw const FormatException('Invalid AnimeWitcher character ID');
      }
      if (id != key.after) ids.add(id);
    }
    // The query orders by document name. Preserve its boundary even when
    // character hydration later finds a missing canonical document.
    return List.unmodifiable(ids);
  }

  static _CastSummary? _parseSummary(
    AnimeWitcherNativeProvider provider,
    Map<String, dynamic> fields,
  ) {
    final data = provider._map(fields['data']);
    final name = provider._text(data['name'] ?? fields['name']);
    if (name.isEmpty) return null;
    final images = provider._map(data['images'] ?? fields['images']);
    final jpg = provider._map(images['jpg']);
    final webp = provider._map(images['webp']);
    final image = provider._text(
      jpg['image_url'] ??
          jpg['large_image_url'] ??
          webp['image_url'] ??
          webp['large_image_url'] ??
          fields['image'],
    );
    return _CastSummary(
      name,
      image.isEmpty || isAnimeWitcherMalPlaceholderImage(image) ? null : image,
      provider._positiveInt(fields['likes']),
    );
  }

  /// Retain the existing public GET compatibility path for an unsupported
  /// method, not for permission, network, or invalid request errors.
  static bool _batchUnavailable(
    AnimeWitcherNativeProvider provider,
    Response<dynamic>? response,
  ) {
    if (!const {405, 501}.contains(response?.statusCode)) return false;
    final data = response?.data;
    if (data == null || data == '') return true;
    try {
      return !provider._firestoreStreamRows(data).any((row) {
        final error = provider._readHitMap(row['error']);
        final code = int.tryParse('${error['code'] ?? row['code']}');
        final label = error['status'] ?? row['status'] ?? row['error'];
        return const {401, 403, 7, 16}.contains(code) ||
            label == 'PERMISSION_DENIED' ||
            label == 'UNAUTHENTICATED';
      });
    } on FormatException {
      return false;
    }
  }

  Future<Map<String, _CastSummary?>> _fetchSummaries(
    AnimeWitcherNativeProvider provider,
    List<String> ids,
  ) async {
    final expected = {
      for (final id in ids)
        provider._firestoreDocumentName('characters_list/$id'): id,
    };
    Response<dynamic> response;
    try {
      response = await provider._dio.post<dynamic>(
        provider._firestoreBatchGetUrl(),
        data: {
          'documents': expected.keys.toList(growable: false),
          // The grid does not need each character's full data.anime/voices/
          // about objects. Keep the profile document read independent.
          'mask': {
            'fieldPaths': [
              'data.name',
              'data.images',
              'name',
              'images',
              'image',
              'likes',
            ],
          },
        },
        options: provider._firestoreStreamOptions(),
      );
    } on DioException catch (error) {
      if (_batchUnavailable(provider, error.response)) {
        return _fallbackSummaries(provider, ids);
      }
      rethrow;
    }
    final status = response.statusCode ?? 0;
    if (_batchUnavailable(provider, response)) {
      return _fallbackSummaries(provider, ids);
    }
    if (status < 200 || status >= 300) {
      throw StateError('AnimeWitcher character batch failed.');
    }
    final fieldsById = provider._firestoreBatchFields(response.data, expected);
    // A missing row must be explicit. Incomplete/invalid server responses
    // must never become negative cache entries.
    if (fieldsById.length != expected.length) {
      throw const FormatException('Incomplete AnimeWitcher character batch');
    }
    return {
      for (final entry in fieldsById.entries)
        entry.key: entry.value == null
            ? null
            : _parseSummary(provider, entry.value!),
    };
  }

  Future<Map<String, _CastSummary?>> _fallbackSummaries(
    AnimeWitcherNativeProvider provider,
    List<String> ids,
  ) async {
    final rows = await BoundedBatchScheduler.mapOrdered<
      String,
      _CastSummary?
    >(ids, maxConcurrent: 4, mapper: (id) => _fetchSummary(provider, id));
    return {for (var index = 0; index < ids.length; index++) ids[index]: rows[index]};
  }

  Future<_CastSummary?> _fetchSummary(
    AnimeWitcherNativeProvider provider,
    String id,
  ) async {
    final path = 'characters_list/$id';
    Response<dynamic> response;
    try {
      response = await provider._dio.get<dynamic>(
        provider._firestoreUrl(path),
        options: provider._jsonOptions(),
      );
    } on DioException catch (error) {
      if (error.response?.statusCode == 404) return null;
      rethrow;
    }
    final status = response.statusCode ?? 0;
    if (status == 404) return null;
    if (status < 200 || status >= 300) {
      throw StateError('AnimeWitcher character document read failed.');
    }
    final document = provider._map(response.data);
    if (document['name'] != provider._firestoreDocumentName(path) ||
        (document.containsKey('fields') && document['fields'] is! Map)) {
      throw const FormatException('Unexpected AnimeWitcher character document');
    }
    return _parseSummary(provider, provider._firestoreFields(document['fields']));
  }

  Future<Map<String, _CastSummary?>> _hydrate(
    AnimeWitcherNativeProvider provider,
    Map<String, List<String>> grouped, {
    required bool forceRefresh,
  }) async {
    // Each role is already a unique, immutable reference snapshot from
    // _fetchRefs. Only combining roles can introduce duplicate IDs.
    final Iterable<String> ids = grouped.length == 1
        ? grouped.values.single
        : grouped.values.expand((ids) => ids).toSet();
    final hydrated = <String, _CastSummary?>{};
    final reads = <String, Future<_CastSummary?>>{};
    final missing = <String>[];
    for (final id in ids) {
      final running = _summaryReads[id];
      if (running != null) {
        // Preserve the existing result-map order while awaiting this read.
        hydrated[id] = null;
        reads[id] = running;
        continue;
      }
      final cached = forceRefresh ? null : _cached(_summaries, id);
      if (cached != null) {
        hydrated[id] = cached.value;
      } else {
        missing.add(id);
      }
    }
    if (missing.isNotEmpty) {
      final chunks = <List<String>>[
        for (var index = 0; index < missing.length; index += _batchSize)
          missing.sublist(
            index,
            (index + _batchSize).clamp(0, missing.length).toInt(),
          ),
      ];
      // Legacy full-list callers cannot stampede the HTTP pool either.
      // Register shared per-ID futures immediately, before awaiting IO.
      final batch = BoundedBatchScheduler.mapOrdered<
        List<String>,
        Map<String, _CastSummary?>
      >(chunks, maxConcurrent: 2, mapper: (chunk) => _fetchSummaries(provider, chunk))
          .then((parts) => {for (final part in parts) ...part});
      for (final id in missing) {
        late final Future<_CastSummary?> running;
        running = batch.then((rows) {
          final result = rows[id];
          _remember(
            _summaries,
            id,
            result,
            result == null ? _missingTtl : _summaryTtl,
            _maxSummaries,
          );
          return result;
        }).whenComplete(() {
          if (identical(_summaryReads[id], running)) _summaryReads.remove(id);
        });
        _summaryReads[id] = running;
        reads[id] = running;
      }
    }
    // Completed cache entries cannot fail. Only genuinely pending reads need
    // joining, including the empty wait's asynchronous completion boundary.
    final values = await Future.wait(reads.values);
    for (final (index, id) in reads.keys.indexed) {
      hydrated[id] = values[index];
    }
    return hydrated;
  }

  static List<Actor> _project(
    Map<String, List<String>> grouped,
    Map<String, _CastSummary?> summaries,
  ) {
    final actors = <Actor>[];
    for (final entry in grouped.entries) {
      final role = entry.key.toUpperCase() == 'BACKGROUND'
          ? 'شخصية ثانوية'
          : animeWitcherCharacterRoleLabel(entry.key);
      final group = <Actor>[
        // _fetchRefs has already deduplicated this immutable role list.
        for (final id in entry.value)
          if (summaries[id] case final summary?)
            Actor(
              id: id,
              name: summary.name,
              image: summary.image,
              likes: summary.likes,
              role: role,
            ),
      ]..sort((a, b) {
        final byLikes = b.likes.compareTo(a.likes);
        return byLikes == 0
            ? (a.id ?? '').compareTo(b.id ?? '')
            : byLikes;
      });
      actors.addAll(group);
    }
    return List.unmodifiable(actors);
  }

  Future<List<Actor>> readCast(
    AnimeWitcherNativeProvider provider,
    String animeId, {
    String? role,
    required int? limit,
  }) async {
    final id = animeId.trim();
    if (!_validId(id) || (limit != null && limit <= 0)) return const [];
    final roles = _roleList(_normalizeRole(role));
    final values = await Future.wait([
      for (final nativeRole in roles)
        _readRefs(
          provider,
          (animeId: id, role: nativeRole, limit: limit, after: null),
          forceRefresh: false,
        ),
    ]);
    final groups = {
      for (final (index, nativeRole) in roles.indexed) nativeRole: values[index],
    };
    final hydrated = await _hydrate(
      provider,
      groups,
      forceRefresh: false,
    );
    return _project(groups, hydrated);
  }

  Future<AnimeWitcherCastPage> readPage(
    AnimeWitcherNativeProvider provider,
    String animeId, {
    required String? role,
    required AnimeWitcherCastCursor? cursor,
    required bool forceRefresh,
  }) async {
    final id = animeId.trim();
    final normalized = _normalizeRole(role);
    if (!_validId(id)) return const AnimeWitcherCastPage(items: []);
    if (cursor != null &&
        (!identical(cursor._cache, this) ||
            cursor._animeId != id ||
            cursor._role != normalized)) {
      throw ArgumentError('Character cursor belongs to another cast.');
    }
    final roles = cursor?._next.keys.toList() ?? _roleList(normalized);
    final pages = await Future.wait([
      for (final nativeRole in roles)
        _readRefs(
          provider,
          (
            animeId: id,
            role: nativeRole,
            limit: _pageSize,
            after: cursor?._next[nativeRole],
          ),
          forceRefresh: forceRefresh,
        ),
    ]);
    final groups = <String, List<String>>{};
    final next = <String, String>{};
    for (final (index, nativeRole) in roles.indexed) {
      final page = pages[index];
      groups[nativeRole] = page;
      if (page.length == _pageSize &&
          page.last != cursor?._next[nativeRole]) {
        next[nativeRole] = page.last;
      }
    }
    final hydrated = await _hydrate(
      provider,
      groups,
      forceRefresh: forceRefresh,
    );
    return AnimeWitcherCastPage(
      items: _project(groups, hydrated),
      cursor: next.isEmpty
          ? null
          : AnimeWitcherCastCursor._(
              this,
              id,
              normalized,
              Map.unmodifiable(next),
            ),
    );
  }

  List<Actor> cachedPreview(
    String animeId, {
    String? role,
  }) {
    final id = animeId.trim();
    if (!_validId(id)) return const [];
    final groups = <String, List<String>>{};
    final hydrated = <String, _CastSummary?>{};
    for (final nativeRole in _roleList(_normalizeRole(role))) {
      final cached = _cached(
        _refs,
        (
          animeId: id,
          role: nativeRole,
          limit: animeWitcherAnimeCastStripFetchLimit,
          after: null,
        ),
      );
      if (cached == null) continue;
      groups[nativeRole] = cached.value;
      for (final characterId in cached.value) {
        final summary = _cached(_summaries, characterId);
        if (summary != null) hydrated[characterId] = summary.value;
      }
    }
    return _project(groups, hydrated);
  }
}

class _CastSummary {
  const _CastSummary(this.name, this.image, this.likes);
  final String name;
  final String? image;
  final int likes;
}
