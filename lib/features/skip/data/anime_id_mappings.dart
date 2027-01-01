/// Cross-service ids for an anime, from ani.zip's mapping table.
///
/// The catalog gives us a title. AniSkip wants a MyAnimeList id, and IntroDB
/// — a second, separate database of intro and credits timings — wants a TMDB
/// or IMDb id, which no anime source hands out. ani.zip keeps all of them
/// against each other, so one lookup off the MyAnimeList id opens the door to
/// a database that was otherwise unreachable for anime.
library;

import 'dart:collection';

import 'package:dio/dio.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/network/dio_client_provider.dart';
import '../../../core/services/animap_service.dart';
import '../../../core/storage/storage_service.dart';
import 'skip_id_persistence.dart';

part 'anime_id_mappings.g.dart';

class AnimeIds {
  const AnimeIds({
    this.imdbId,
    this.tmdbId,
    this.tvdbId,
    this.aniListId,
    this.tmdbType,
  });

  final String? imdbId;
  final int? tmdbId;
  final int? tvdbId;
  final int? aniListId;
  /// Known only for a typed catalogue result, never inferred from ani.zip.
  final AniMapMediaType? tmdbType;

  bool get isEmpty =>
      imdbId == null && tmdbId == null && tvdbId == null && aniListId == null;

  /// Reads ani.zip's `mappings` block.
  static AnimeIds? parse(Object? body) {
    final root = body is Map ? body : null;
    final mappings = root?['mappings'];
    if (mappings is! Map) return null;

    final imdb = '${mappings['imdb_id'] ?? ''}'.trim();
    final ids = AnimeIds(
      imdbId: imdb.startsWith('tt') ? imdb : null,
      tmdbId: _int(mappings['themoviedb_id']),
      tvdbId: _int(mappings['thetvdb_id']),
      aniListId: _int(mappings['anilist_id']),
    );
    return ids.isEmpty ? null : ids;
  }

  static int? _int(Object? raw) {
    final value = raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}');
    return (value != null && value > 0) ? value : null;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    if (imdbId != null) 'imdb': imdbId,
    if (tmdbId != null) 'tmdb': tmdbId,
    if (tvdbId != null) 'tvdb': tvdbId,
    if (aniListId != null) 'anilist': aniListId,
    if (tmdbType != null) 'tmdbType': tmdbType!.name,
  };

  static AnimeIds? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final ids = AnimeIds(
      imdbId: raw['imdb']?.toString(),
      tmdbId: _int(raw['tmdb']),
      tvdbId: _int(raw['tvdb']),
      aniListId: _int(raw['anilist']),
      tmdbType: switch (raw['tmdbType']) {
        'tv' => AniMapMediaType.tv,
        'movie' => AniMapMediaType.movie,
        _ => null,
      },
    );
    return ids.isEmpty ? null : ids;
  }

  @override
  String toString() =>
      'AnimeIds(imdb: $imdbId, tmdb: $tmdbId, tvdb: $tvdbId, '
      'anilist: $aniListId)';
}

class AnimeIdMappings {
  AnimeIdMappings(this._dio, [this._storage, this._aniMap]);

  final Dio _dio;
  final StorageService? _storage;
  final AniMapService? _aniMap;

  static const String _endpoint = 'https://api.ani.zip/mappings';
  static const String _storageKey = 'anime_id_mappings_json';
  static const int _memoryMax = 200;
  static const int _diskMax = 400;

  static final LinkedHashMap<int, AnimeIds?> _cache =
      LinkedHashMap<int, AnimeIds?>();

  /// Only an unambiguous typed target is authoritative locally. For a
  /// playback query, require the known movie/TV kind and no shared TMDB work
  /// across MAL rows: that ID alone could not prove the season coordinates.
  AnimeIds? _fromAniMap(AniMapMatch? match, {bool? isMovie, int? aniListId}) {
    if (match == null) return null;
    final target = match.tmdb.length == 1 ? match.tmdb.single : null;
    final validTarget = target != null && (isMovie == null ||
        (!target.sharedAcrossMal &&
         target.type == (isMovie ? AniMapMediaType.movie : AniMapMediaType.tv)));
    final selected = validTarget ? target : null;
    final ids = AnimeIds(
      tmdbId: selected?.id,
      tmdbType: selected?.type,
      tvdbId: match.tvdbIds.length == 1 ? match.tvdbIds.single : null,
      aniListId: aniListId ??
          (match.aniListIds.length == 1 ? match.aniListIds.single : null),
    );
    return ids.isEmpty ? null : ids;
  }

  /// The other services' IDs for a known MAL work. The public local catalogue
  /// is checked before network/LRU fallback, but never added to the legacy
  /// cache: a new snapshot can correct a mapping on the next launch.
  Future<AnimeIds?> byMalId(
    int malId, {
    int? aniListId,
    bool? isMovie,
  }) async {
    if (malId <= 0) return null;
    final service = _aniMap;
    final match = service == null
        ? null
        : await service.lookup(malId: malId, aniListId: aniListId);
    final local = _fromAniMap(match, isMovie: isMovie, aniListId: aniListId);
    if (local?.tmdbId != null) return local;
    // TVDB-only or ambiguous TMDB rows must not disable the existing IMDb/
    // TMDB fallback. Keep the previous resolver and its own caches intact.
    return await _legacyByMalId(malId) ?? local;
  }

  /// Direct AniList lookup uses only a unique local identity. If the export
  /// cannot prove it, retain ani.zip's public external-ID lookup.
  Future<AnimeIds?> byAniListId(int aniListId, {bool? isMovie}) async {
    if (aniListId <= 0) return null;
    final service = _aniMap;
    final match = service == null
        ? null
        : await service.lookup(aniListId: aniListId);
    final local = _fromAniMap(match, isMovie: isMovie, aniListId: aniListId);
    if (local?.tmdbId != null) return local;
    if (match != null) return await _legacyByMalId(match.malId) ?? local;
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        _endpoint,
        queryParameters: <String, dynamic>{'anilist_id': aniListId},
      );
      return AnimeIds.parse(response.data);
    } catch (_) {
      return null;
    }
  }

  Future<AnimeIds?> _legacyByMalId(int malId) async {
    if (malId <= 0) return null;
    if (_cache.containsKey(malId)) {
      final hit = _cache.remove(malId);
      _cache[malId] = hit;
      return hit;
    }

    final stored = _readStored(malId);
    if (stored != null) {
      _remember(malId, stored);
      return stored;
    }

    try {
      final response = await _dio.get<Map<String, dynamic>>(
        _endpoint,
        queryParameters: <String, dynamic>{'mal_id': malId},
      );
      final ids = AnimeIds.parse(response.data);
      _remember(malId, ids);
      if (ids != null) await _store(malId, ids);
      return ids;
    } catch (_) {
      // A failed lookup is not remembered: ani.zip being unreachable says
      // nothing about whether these ids exist.
      return null;
    }
  }

  void _remember(int malId, AnimeIds? ids) {
    _cache.remove(malId);
    _cache[malId] = ids;
    while (_cache.length > _memoryMax) {
      _cache.remove(_cache.keys.first);
    }
  }

  AnimeIds? _readStored(int malId) =>
      readSkipId(_storage, _storageKey, '$malId', AnimeIds.fromJson);

  Future<void> _store(int malId, AnimeIds ids) =>
      saveSkipId(_storage, _storageKey, '$malId', _diskMax, ids.toJson);
}

@riverpod
AnimeIdMappings animeIdMappings(Ref ref) {
  return AnimeIdMappings(
    ref.watch(dioClientProvider),
    ref.watch(storageServiceProvider),
    ref.watch(aniMapServiceProvider),
  );
}
