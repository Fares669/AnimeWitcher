part of 'animewitcher_native_provider.dart';

/// Catalogue timing scoped to the active Watching account. Disk persistence
/// lives beside that account's bounded membership snapshot, never in the
/// general public catalogue cache.
class _UpcomingAiringCache {
  static const _batchSize = 30;
  static const _maxEntries = 600;
  static const _ttl = Duration(minutes: 20);
  static const _absentTtl = Duration(minutes: 10);
  static const _retryDelay = Duration(minutes: 1);

  static final _mask = List<String>.unmodifiable([
    ...AnimeWitcherNativeProvider._nextEpisodeTimeFields,
    for (final field in AnimeWitcherNativeProvider._nextEpisodeTimeFields)
      'details.$field',
    'state',
    'status',
    'details.state',
    'details.status',
    'tags',
  ]);

  final _entries = <String, NativeUpcomingAiringRecord>{};
  final _reads = <String, Future<void>>{};
  final _retryAfter = <String, DateTime>{};

  String? _id(MultimediaItem item) {
    if (item.provider != 'com.fares669.animewitcher.native' &&
        item.provider != 'AnimeWitcher') {
      return null;
    }
    if (item.contentType != MultimediaContentType.anime &&
        item.contentType != MultimediaContentType.series) {
      return null;
    }
    final id = AnimeWitcherSyncIds.nativePreviewAnimeId(item);
    // A UTF-16 code unit contributes at most three UTF-8 bytes. Longer IDs
    // still need the exact byte-length check.
    return id != null && (id.length <= 500 || utf8.encode(id).length <= 1500)
        ? id
        : null;
  }

  void restore(Map<String, NativeUpcomingAiringRecord> saved) {
    for (final MapEntry(key: id, value: value) in saved.entries) {
      final previous = _entries[id];
      // Once the active source has observed this ID, its response is
      // authoritative over the restored record (even if the device clock
      // moved backwards). Never resurrect a saved date after a denial.
      if (previous == null) {
        _entries.remove(id);
        _entries[id] = value;
      }
    }
    while (_entries.length > _maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  Map<String, NativeUpcomingAiringRecord> snapshot(
    Iterable<MultimediaItem> watching,
  ) => {
    for (final item in watching)
      if (_id(item) case final id?)
        if (_entries[id] case final value?) id: value,
  };

  List<MultimediaItem> project(
    AnimeWitcherNativeProvider provider,
    Iterable<MultimediaItem> watching,
    DateTime now,
  ) {
    final seen = <String>{};
    final result = <MultimediaItem>[];
    for (final item in watching) {
      final id = _id(item);
      if (id == null || !seen.add(id)) continue;
      final entry = _entries[id];
      final unix = entry?.unixTime;
      if (entry == null || unix == null || entry.denied ||
          airingInstantFromUnixTime(unix)?.isAfter(now) != true ||
          (provider.hidesEcchiInDiscovery &&
              (entry.ecchi ||
                  provider._containsEcchiTag(item.tags ?? const [])))) {
        continue;
      }
      result.add(item.copyWith(
        status: ShowStatus.ongoing,
        nextAiring: NextAiring(episode: 0, unixTime: unix),
      ));
    }
    result.sort((left, right) {
      final order = left.nextAiring!.unixTime.compareTo(right.nextAiring!.unixTime);
      return order != 0 ? order : left.url.compareTo(right.url);
    });
    return List.unmodifiable(result);
  }

  bool isComplete(Iterable<MultimediaItem> watching, DateTime now) =>
      watching.every((item) {
        final id = _id(item);
        final entry = _entries[id];
        return id == null || (entry != null && !entry.denied &&
            nativeUpcomingAiringIsFresh(entry, now));
      });

  Future<void> refresh(
    AnimeWitcherNativeProvider provider,
    Iterable<MultimediaItem> watching,
    DateTime Function() now,
    bool Function()? isDemanded,
    bool retry,
    VoidCallback? onBatchUpdated,
  ) async {
    final ids = <String>{for (final item in watching) if (_id(item) case final id?) id};
    final requested = ids.toList(growable: false);
    for (var start = 0; start < requested.length; start += _batchSize) {
      if (isDemanded?.call() == false) return;
      final eligible = <String>[];
      final joined = <Future<void>>{};
      final at = now();
      for (final id in requested.skip(start).take(_batchSize)) {
        final entry = _entries[id];
        if ((entry != null && nativeUpcomingAiringIsFresh(entry, at) &&
                (!entry.denied || !retry)) ||
            (!retry && _retryAfter[id]?.isAfter(at) == true)) {
          continue;
        }
        if (_reads[id] case final pending?) {
          joined.add(pending);
        } else {
          eligible.add(id);
        }
      }
      if (eligible.isNotEmpty) {
        late final Future<void> read;
        read = _readBatch(provider, eligible, now).whenComplete(() {
          for (final id in eligible) {
            if (identical(_reads[id], read)) _reads.remove(id);
          }
        });
        for (final id in eligible) {
          _reads[id] = read;
        }
        joined.add(read);
      }
      await Future.wait(joined);
      if (joined.isNotEmpty) onBatchUpdated?.call();
    }
  }

  // The production Firestore REST API can stream newline-delimited JSON.
  // Asking Dio to decode the entire body as JSON drops all rows on that wire
  // format. Accept both representations and preserve valid rows on a partial
  // stream, without treating an omitted/invalid row as an explicit miss.
  static Iterable<dynamic> _rows(dynamic data) sync* {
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
        return;
      } on FormatException {
        for (final line in const LineSplitter().convert(data)) {
          if (line.trim().isEmpty) continue;
          try {
            final row = jsonDecode(line);
            if (row is Map) yield row;
          } on FormatException {
            // A truncated final line must not erase the preceding rows.
          }
        }
      }
    }
  }

  Future<void> _readBatch(
    AnimeWitcherNativeProvider provider,
    List<String> ids,
    DateTime Function() now,
  ) async {
    final names = {
      for (final id in ids) provider._firestoreDocumentName('anime_list/$id'): id,
    };
    final resolved = <String>{};
    final noDeadline = <String>{};

    void remember(String id, Map<String, dynamic>? fields, {
      bool preserveEcchi = false,
    }) {
      final at = now();
      final status = fields == null ? null : provider._statusFromHit(fields);
      final airing = fields != null && status == ShowStatus.ongoing
          ? provider._broadcastAiringFromHit(
              fields,
              provider._readHitMap(fields['details']),
            )
          : null;
      final future = airingInstantFromUnixTime(airing?.unixTime ?? 0)
              ?.isAfter(at) ==
          true;
      final previous = _entries.remove(id);
      _entries[id] = (
        unixTime: future ? airing!.unixTime : null,
        denied: false,
        ecchi: (preserveEcchi && previous?.ecchi == true) ||
            provider._containsEcchiTag(
          provider._stringList(fields?['tags']),
        ),
        observedAtMs: at.millisecondsSinceEpoch,
        expiresAtMs: at.add(future ? _ttl : _absentTtl).millisecondsSinceEpoch,
      );
      resolved.add(id);
      _retryAfter.remove(id);
      if (status == ShowStatus.ongoing && airing == null) {
        noDeadline.add(id);
      } else {
        noDeadline.remove(id);
      }
    }

    bool denied(int? status) => status == 401 || status == 403;
    var blocked = false;
    final deniedIds = <String>{};

    void block(Iterable<String> scope) {
      blocked = true;
      deniedIds.addAll(scope);
    }

    // Streams can convey a terminal or per-document permission error even
    // with HTTP 200. Never treat such an error as a missing document and try
    // another public query. An unscoped denial covers this request's IDs;
    // a verified scoped denial leaves independently returned rows intact.
    bool inspectDenial(Map<String, dynamic> row, Set<String> scope) {
      final error = provider._readHitMap(row['error']);
      final code = int.tryParse(provider._text(error['code'] ?? row['code']));
      final status = provider._text(
        error['status'] ?? row['status'] ?? row['error'],
      ).toUpperCase();
      if (!denied(code) &&
          code != 7 &&
          code != 16 &&
          status != 'PERMISSION_DENIED' &&
          status != 'UNAUTHENTICATED') {
        return false;
      }
      final resource = provider._text(
        error['resourceName'] ?? row['resourceName'] ??
            error['name'] ?? row['name'],
      );
      final scopedId = names[resource];
      block(scopedId != null && scope.contains(scopedId) ? [scopedId] : scope);
      return true;
    }

    void inspectErrorResponse(
      Response<dynamic>? response,
      Set<String> scope,
    ) {
      if (denied(response?.statusCode)) {
        block(scope);
      } else {
        for (final raw in _rows(response?.data)) {
          inspectDenial(provider._readHitMap(raw), scope);
        }
      }
    }

    final batchScope = ids.toSet();
    bool ok(Response<dynamic> response) =>
        response.statusCode == null ||
        (response.statusCode! >= 200 && response.statusCode! < 300);

    try {
      final response = await provider._dio.post<dynamic>(
        provider._firestoreBatchGetUrl(),
        data: {
          'documents': names.keys.toList(growable: false),
          'mask': {'fieldPaths': _mask},
        },
        options: provider._jsonOptions(timeout: const Duration(seconds: 8))
          ..responseType = ResponseType.plain,
      );
      if (ok(response)) {
        for (final raw in _rows(response.data)) {
          final row = provider._readHitMap(raw);
          if (inspectDenial(row, batchScope)) continue;
          final found = provider._readHitMap(row['found']);
          final id = names[provider._text(found['name'] ?? row['missing'])];
          if (id == null || resolved.contains(id) || deniedIds.contains(id)) {
            continue;
          }
          if (found.isNotEmpty) {
            final rawFields = found['fields'];
            if (rawFields != null && rawFields is! Map) continue;
            remember(id, provider._firestoreFields(rawFields));
          } else if (row['missing'] != null) {
            remember(id, null);
          }
        }
      } else {
        inspectErrorResponse(response, batchScope);
      }
    } on DioException catch (error) {
      inspectErrorResponse(error.response, batchScope);
    } catch (_) {
      // Preserve still-future cached dates on offline or partial failure.
    }

    // Some deployments reject batchGet but allow the same public anime_list
    // query the original broadcast schedule uses. Query ONLY unresolved
    // document names, with the identical mask, not a whole day or week.
    final unresolved = names.keys
        .where((name) => !resolved.contains(names[name]))
        .toList(growable: false);
    if (!blocked && unresolved.isNotEmpty) {
      final queryScope = {for (final name in unresolved) names[name]!};
      try {
        final response = await provider._dio.post<dynamic>(
          provider._firestoreRunQueryUrl(),
          data: {
            'structuredQuery': {
              'select': {
                'fields': [for (final path in _mask) {'fieldPath': path}],
              },
              'from': [{'collectionId': 'anime_list'}],
              'where': {
                'fieldFilter': {
                  'field': {'fieldPath': '__name__'},
                  'op': 'IN',
                  'value': {
                    'arrayValue': {
                      'values': [
                        for (final name in unresolved) {'referenceValue': name},
                      ],
                    },
                  },
                },
              },
              'limit': unresolved.length,
            },
          },
          options: provider._jsonOptions(timeout: const Duration(seconds: 8))
            ..responseType = ResponseType.plain,
        );
        if (ok(response)) {
          for (final raw in _rows(response.data)) {
            final row = provider._readHitMap(raw);
            if (inspectDenial(row, queryScope)) continue;
            final document = provider._readHitMap(row['document']);
            final id = names[provider._text(document['name'])];
            if (id == null || !queryScope.contains(id) ||
                resolved.contains(id) || deniedIds.contains(id)) {
              continue;
            }
            final fields = document['fields'];
            if (fields != null && fields is! Map) continue;
            remember(id, provider._firestoreFields(fields));
          }
        } else {
          inspectErrorResponse(response, queryScope);
        }
      } on DioException catch (error) {
        inspectErrorResponse(error.response, queryScope);
      } catch (_) {
        // An interrupted query is not proof of a missing date.
      }
    }

    // The original broadcast grid searches the series index first. If the
    // catalog index has a deadline absent from a document projection, recover
    // it via the same configured schedule source, filtered to these exact IDs.
    // Do not bootstrap another configuration request purely for an empty shelf.
    final indexed = ids.where((id) =>
        !resolved.contains(id) || noDeadline.contains(id)).toSet();
    if (!blocked && indexed.isNotEmpty && provider._algoliaApiKey.isNotEmpty) {
      try {
        final payload = await provider._algoliaQuery(
          'series',
          hitsPerPage: indexed.length,
          maxHitsPerPage: _batchSize,
          filters: provider._filterGroup('objectID', indexed, 'OR'),
          attributes: ['objectID', ..._mask],
          throwOnFailure: true,
          highlight: false,
        );
        for (final raw in provider._list(payload['hits'])) {
          final hit = provider._readHitMap(raw);
          final id = provider._text(hit['objectID']);
          if (!indexed.contains(id)) continue;
          remember(id, hit, preserveEcchi: true);
        }
      } catch (_) {
        // Keep any confirmed Firestore projections.
      }
    }
    final at = now();
    final retryAt = at.add(_retryDelay);
    for (final id in ids) {
      if (deniedIds.contains(id)) {
        _entries.remove(id);
        _entries[id] = (
          unixTime: null,
          ecchi: false,
          denied: true,
          observedAtMs: at.millisecondsSinceEpoch,
          expiresAtMs: retryAt.millisecondsSinceEpoch,
        );
        resolved.remove(id);
      }
      if (!resolved.contains(id)) _retryAfter[id] = retryAt;
    }
    while (_entries.length > _maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    _retryAfter.removeWhere((_, until) => !until.isAfter(at));
    while (_retryAfter.length > _maxEntries) {
      _retryAfter.remove(_retryAfter.keys.first);
    }
  }
}
