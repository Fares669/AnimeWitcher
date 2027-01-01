import 'package:dio/dio.dart';

import '../domain/entity/multimedia_item.dart';

/// Best-effort AniZip enrichment for episode artwork and franchise season
/// labels. Playback episodes keep AnimeWitcher's local season identity; the
/// TVDB season fields below are consumed only by the seasons bar.
class AniZipMapping {
  const AniZipMapping({
    required this.seasonNumber,
    this.episodeNumber,
    this.absoluteEpisodeNumber,
    this.tvdbShowId,
    this.tvdbEpisodeId,
    this.tvdbMappingId,
  });

  final int seasonNumber;
  final int? episodeNumber;
  final int? absoluteEpisodeNumber;
  final int? tvdbShowId;
  final int? tvdbEpisodeId;
  final int? tvdbMappingId;
}

class AniZipService {
  static const int _seasonCacheMax = 300;
  static final Map<int, Future<AniZipMapping?>> _seasonCache =
      <int, Future<AniZipMapping?>>{};
  static final Map<String, Future<_AniZipPayload?>> _sharedMappingsCache =
      <String, Future<_AniZipPayload?>>{};

  // The seasons bar and episode enrichment can request the same AniList
  // mapping together. Share only the pending response, not the raw JSON.
  static final _sharedAniListRequests =
      <String, Future<Map<String, dynamic>?>>{};
  late final _localAniListRequests = <String, Future<Map<String, dynamic>?>>{};

  final Dio _dio;
  final bool _useSharedCache;
  final Map<String, Future<_AniZipPayload?>> _localMappingsCache =
      <String, Future<_AniZipPayload?>>{};

  AniZipService({Dio? dio})
    : _useSharedCache = dio == null,
      _dio =
          dio ??
          Dio(
            BaseOptions(
              baseUrl: 'https://api.ani.zip',
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 8),
            ),
          );

  Future<AniZipMapping?> fetchSeasonMapping(int aniListId) {
    if (aniListId <= 0) return Future<AniZipMapping?>.value();
    final cached = _seasonCache.remove(aniListId);
    if (cached != null) {
      _seasonCache[aniListId] = cached;
      return cached;
    }

    final pending = _fetchSeasonMapping(aniListId);
    _seasonCache[aniListId] = pending;
    while (_seasonCache.length > _seasonCacheMax) {
      _seasonCache.remove(_seasonCache.keys.first);
    }
    return pending;
  }

  Future<AniZipMapping?> _fetchSeasonMapping(int aniListId) async {
    try {
      final data = await _requestAniListMappings(aniListId);
      if (data == null) return null;
      return aniZipMappingFromJson(data);
    } on DioException {
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<List<Episode>?> enrichEpisodes(
    MultimediaItem item,
    List<Episode> sourceEpisodes,
  ) async {
    if (sourceEpisodes.isEmpty) return null;

    final ids = _candidateIds(item.syncData);
    if (ids.isEmpty) return _normalizeToSeasonOne(sourceEpisodes);

    _AniZipPayload? payload;
    for (final id in ids) {
      final result = await _fetchMappings(id.type, id.value);
      if (result != null && !result.isEmpty) {
        payload = result;
        break;
      }
    }

    if (payload == null || payload.isEmpty) {
      return _normalizeToSeasonOne(sourceEpisodes);
    }

    return _updateEpisodes(sourceEpisodes, (source) {
      final image = payload!.imageForEpisode(source.episode)?.trim();
      final nextPoster = image != null && image.isNotEmpty
          ? image
          : source.posterUrl;

      if (source.season == 1 && nextPoster == source.posterUrl) {
        return source;
      }
      // AniZip may only refresh artwork / season. Never rewrite AnimeWitcher
      // identity fields such as serverName, isFinal, or the creative title.
      return source.copyWith(season: 1, posterUrl: nextPoster);
    });
  }

  List<Episode> _normalizeToSeasonOne(List<Episode> episodes) =>
      _updateEpisodes(
        episodes,
        (source) => source.season == 1 ? source : source.copyWith(season: 1),
      );

  List<Episode> _updateEpisodes(
    List<Episode> episodes,
    Episode Function(Episode) update,
  ) {
    List<Episode>? changed;
    for (var index = 0; index < episodes.length; index++) {
      final source = episodes[index];
      final next = update(source);
      if (!identical(next, source)) {
        // Preserve the original list when metadata is already current.
        changed ??= List<Episode>.of(episodes, growable: false);
        changed[index] = next;
      }
    }
    return changed ?? episodes;
  }

  Future<_AniZipPayload?> _fetchMappings(String type, String value) {
    final cache = _useSharedCache ? _sharedMappingsCache : _localMappingsCache;
    final cacheKey = '$type:$value';
    final cached = cache.remove(cacheKey);
    if (cached != null) {
      cache[cacheKey] = cached;
      return cached;
    }

    final pending = _fetchMappingsUncached(type, value).then((payload) {
      if (payload == null) {
        cache.remove(cacheKey);
      }
      return payload;
    });
    cache[cacheKey] = pending;
    while (cache.length > _seasonCacheMax) {
      cache.remove(cache.keys.first);
    }
    return pending;
  }

  Future<_AniZipPayload?> _fetchMappingsUncached(
    String type,
    String value,
  ) async {
    try {
      final data = type == 'anilist_id'
          ? await _requestAniListMappings(value)
          : await _requestMappings(type, value);
      if (data == null) return null;

      final rawEpisodes = data['episodes'];
      // A present artless row must still win its identity's lookup. Store a
      // non-null empty string for absent artwork, not an absent map value.
      final byKey = <int, String>{};
      final byEpisode = <int, String>{};
      final byAbsolute = <int, String>{};

      void addEpisode(Map<Object?, Object?> raw, {int? mapKey}) {
        final map = _episodeJson(raw);
        // Keep all original conversions (including malformed-row errors) in
        // their original order, even for a row whose aliases are shadowed.
        final episodeNumber = (map['episodeNumber'] as num?)?.toInt() ?? 0;
        final absolute = (map['absoluteEpisodeNumber'] as num?)?.toInt() ?? 0;
        final image = map['image']?.toString() ?? '';
        final keyNum = mapKey ?? int.tryParse('${map['episode'] ?? ''}'.trim());

        // Direct keys win, then episode numbers, then absolute numbers. An
        // alias shadowed by a higher rank can never be returned, regardless
        // of which source row arrived first.
        if (keyNum != null && keyNum > 0) {
          byKey.putIfAbsent(keyNum, () => image);
          if (byEpisode.isNotEmpty) byEpisode.remove(keyNum);
          if (byAbsolute.isNotEmpty) byAbsolute.remove(keyNum);
        }
        if (episodeNumber > 0 &&
            episodeNumber != keyNum &&
            !byKey.containsKey(episodeNumber)) {
          byEpisode.putIfAbsent(episodeNumber, () => image);
          if (byAbsolute.isNotEmpty) byAbsolute.remove(episodeNumber);
        }
        if (absolute > 0 &&
            absolute != keyNum &&
            absolute != episodeNumber &&
            !byKey.containsKey(absolute) &&
            !byEpisode.containsKey(absolute)) {
          byAbsolute.putIfAbsent(absolute, () => image);
        }
      }

      if (rawEpisodes is Map) {
        for (final entry in rawEpisodes.entries) {
          final raw = entry.value;
          if (raw is! Map) continue;
          addEpisode(raw, mapKey: int.tryParse('${entry.key}'.trim()));
        }
      } else if (rawEpisodes is List) {
        for (final value in rawEpisodes) {
          if (value is! Map) continue;
          addEpisode(value);
        }
      }

      return _AniZipPayload(
        byKey: byKey,
        byEpisode: byEpisode,
        byAbsolute: byAbsolute,
      );
    } on DioException {
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> _requestAniListMappings(Object id) {
    final active = _useSharedCache
        ? _sharedAniListRequests
        : _localAniListRequests;
    final key = id.toString();
    return active.putIfAbsent(
      key,
      () => _requestMappings('anilist_id', id).whenComplete(() {
        active.remove(key);
      }),
    );
  }

  Future<Map<String, dynamic>?> _requestMappings(String type, Object id) async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/mappings',
      queryParameters: <String, dynamic>{type: id},
    );
    return response.statusCode == 200 ? response.data : null;
  }

  List<_AniZipId> _candidateIds(Map<String, dynamic>? syncData) {
    if (syncData == null) return const [];
    final result = <_AniZipId>[];
    final anilist = syncData['anilist_id'] ?? syncData['anilistId'];
    final mal = syncData['mal_id'] ?? syncData['malId'];
    final anidb = syncData['anidb_id'] ?? syncData['anidbId'];
    if (anilist != null && anilist.toString().isNotEmpty) {
      result.add(_AniZipId('anilist_id', anilist.toString()));
    }
    if (mal != null && mal.toString().isNotEmpty) {
      result.add(_AniZipId('mal_id', mal.toString()));
    }
    if (anidb != null && anidb.toString().isNotEmpty) {
      result.add(_AniZipId('anidb_id', anidb.toString()));
    }
    return result;
  }
}

// Incoming JSON already has string keys; only normalize differently
// typed maps at the parsing boundary.
Map<String, dynamic> _episodeJson(Map<Object?, Object?> raw) =>
    raw is Map<String, dynamic> ? raw : Map<String, dynamic>.from(raw);

AniZipMapping? aniZipMappingFromJson(Map<String, dynamic> data) {
  final episodes = data['episodes'];
  if (episodes is Map) {
    final (compatible, selected) = _lowestSeasonEpisode(episodes);
    if (compatible) {
      final mappingId = _tvdbMappingId(data);
      return selected == null ? null : _readSeasonEpisode(selected, mappingId);
    }
  }

  final candidates = <Map<String, dynamic>>[];

  if (episodes is Map) {
    final ordered =
        episodes.entries
            .map(
              (entry) =>
                  (key: int.tryParse('${entry.key}'), value: entry.value),
            )
            .where(
              (entry) =>
                  entry.key != null && entry.key! > 0 && entry.value is Map,
            )
            .toList()
          ..sort((a, b) => a.key!.compareTo(b.key!));
    for (final entry in ordered) {
      candidates.add(_episodeJson(entry.value as Map));
    }
  } else if (episodes is List) {
    for (final value in episodes) {
      if (value is Map) {
        candidates.add(_episodeJson(value));
      }
    }
  }

  final mappingId = _tvdbMappingId(data);
  for (final episode in candidates) {
    final mapping = _readSeasonEpisode(episode, mappingId);
    if (mapping != null) return mapping;
  }
  return null;
}

// A map payload only needs the earliest eligible episode, not every episode
// sorted. Preserve legacy ordering/errors for non-JSON maps, ambiguous keys,
// and malformed seasonal metadata instead of guessing at their precedence.
(bool, Map<String, dynamic>?) _lowestSeasonEpisode(
  Map<Object?, Object?> episodes,
) {
  int? selectedKey;
  Map<String, dynamic>? selected;
  for (final entry in episodes.entries) {
    final key = int.tryParse('${entry.key}');
    final value = entry.value;
    if (key == null || key <= 0 || value is! Map) continue;
    if (value is! Map<String, dynamic>) return (false, null);
    if (selectedKey != null && key > selectedKey) continue;

    final season = value['seasonNumber'];
    if (season == null) continue;
    if (season is! num || !season.isFinite) return (false, null);
    if (season < 1) continue;
    if (key == selectedKey) return (false, null);
    selectedKey = key;
    selected = value;
  }
  return (true, selected);
}

int? _tvdbMappingId(Map<String, dynamic> data) {
  final mappings = data['mappings'];
  return mappings is Map ? (mappings['thetvdb_id'] as num?)?.toInt() : null;
}

AniZipMapping? _readSeasonEpisode(
  Map<String, dynamic> episode,
  int? mappingId,
) {
  final number = (episode['seasonNumber'] as num?)?.toInt();
  if (number == null || number <= 0) return null;
  return AniZipMapping(
    seasonNumber: number,
    episodeNumber: (episode['episodeNumber'] as num?)?.toInt(),
    absoluteEpisodeNumber: (episode['absoluteEpisodeNumber'] as num?)?.toInt(),
    tvdbShowId: (episode['tvdbShowId'] as num?)?.toInt(),
    tvdbEpisodeId: (episode['tvdbId'] as num?)?.toInt(),
    tvdbMappingId: mappingId,
  );
}

class _AniZipPayload {
  final Map<int, String> byKey;
  final Map<int, String> byEpisode;
  final Map<int, String> byAbsolute;

  const _AniZipPayload({
    required this.byKey,
    required this.byEpisode,
    required this.byAbsolute,
  });

  bool get isEmpty => byKey.isEmpty && byEpisode.isEmpty && byAbsolute.isEmpty;

  String? imageForEpisode(int number) {
    if (number <= 0) return null;
    final direct = byKey[number];
    if (direct != null) return direct;
    return byEpisode[number] ?? byAbsolute[number];
  }
}

class _AniZipId {
  final String type;
  final String value;
  const _AniZipId(this.type, this.value);
}
