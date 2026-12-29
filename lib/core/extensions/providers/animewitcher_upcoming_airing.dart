part of 'animewitcher_native_provider.dart';

typedef _UpcomingAiringEntry = ({
  NextAiring? airing,
  bool ecchi,
  DateTime expiresAt,
});

/// This is catalogue timing only, not a library-membership cache. It is
/// reusable across sessions without retaining a private list or user ID.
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

  final _entries = <String, _UpcomingAiringEntry>{};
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
    return id != null && utf8.encode(id).length <= 1500 ? id : null;
  }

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
      final airing = entry?.airing;
      if (airing == null ||
          airingInstantFromUnixTime(airing.unixTime)?.isAfter(now) != true ||
          (provider.hidesEcchiInDiscovery &&
              (entry!.ecchi ||
                  provider._containsEcchiTag(item.tags ?? const [])))) {
        continue;
      }
      result.add(item.copyWith(status: ShowStatus.ongoing, nextAiring: airing));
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
        return id == null || _entries[id]?.expiresAt.isAfter(now) == true;
      });

  Future<void> refresh(
    AnimeWitcherNativeProvider provider,
    Iterable<MultimediaItem> watching,
    DateTime Function() now,
    bool Function()? isDemanded,
  ) async {
    final ids = <String>{for (final item in watching) if (_id(item) case final id?) id};
    final requested = ids.toList(growable: false);
    for (var start = 0; start < requested.length; start += _batchSize) {
      if (isDemanded?.call() == false) return;
      final eligible = <String>[];
      final joined = <Future<void>>{};
      final at = now();
      for (final id in requested.skip(start).take(_batchSize)) {
        if (_entries[id]?.expiresAt.isAfter(at) == true ||
            _retryAfter[id]?.isAfter(at) == true) {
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
    try {
      final response = await provider._dio.post<dynamic>(
        provider._firestoreBatchGetUrl(),
        data: {
          'documents': names.keys.toList(growable: false),
          'mask': {'fieldPaths': _mask},
        },
        options: provider._jsonOptions(timeout: const Duration(seconds: 8)),
      );
      final at = now();
      for (final raw in provider._list(response.data)) {
        final row = provider._readHitMap(raw);
        final found = provider._readHitMap(row['found']);
        final id = names[provider._text(found['name'] ?? row['missing'])];
        if (id == null || !resolved.add(id)) continue;
        final fields = provider._firestoreFields(found['fields']);
        final status = provider._statusFromHit(fields);
        final airing = status == ShowStatus.ongoing
            ? provider._broadcastAiringFromHit(
                fields,
                provider._readHitMap(fields['details']),
              )
            : null;
        final future = airingInstantFromUnixTime(airing?.unixTime ?? 0)
                ?.isAfter(at) ==
            true;
        _entries.remove(id);
        _entries[id] = (
          airing: future ? airing : null,
          ecchi: provider._containsEcchiTag(provider._stringList(fields['tags'])),
          expiresAt: at.add(future ? _ttl : _absentTtl),
        );
        _retryAfter.remove(id);
      }
    } catch (_) {
      // Preserve still-future cached dates on offline or partial failure.
      // Do not mark an unreturned document as conclusively unscheduled.
    }
    final at = now();
    final retryAt = at.add(_retryDelay);
    for (final id in ids) {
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
