import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/dio_client_provider.dart';
import '../network/stale_connection_retry.dart';
import 'animap_service.dart';

typedef AnimeLogoSeasonIds = ({
  int? tmdbTvId,
  int? tvdbSeriesId,
  String? imdbId,
});

typedef AnimeLogoSeasonRequest = ({
  int? malId,
  int? aniListId,
  String? declaredImdb,
});

const AnimeLogoSeasonIds _empty = (
  tmdbTvId: null,
  tvdbSeriesId: null,
  imdbId: null,
);

final animeLogoSeasonFallbackProvider = Provider<AnimeLogoSeasonFallback>((
  ref,
) {
  final service = AnimeLogoSeasonFallback(
    maps: ref.watch(aniMapServiceProvider),
    dio: ref.watch(dioClientProvider),
  );
  ref.onDispose(service.dispose);
  return service;
});

String _normalizedTitle(String title) =>
    title.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

final _seasonSuffix = RegExp(
  r'(?:\s*[:–—-]\s*|\s+)(?:(?:season|part|cour)\s*(?:\d+|[ivxlcdm]+)|'
  r'\d+(?:st|nd|rd|th)\s*(?:season|part|cour)|'
  r'(?:second|third|fourth|fifth|sixth|final)\s+season|'
  r's\d+|\d{1,2}|ii|iii|iv|v|vi|vii|viii|ix|x|(?:الموسم|الجزء)\s*\S+)$',
  caseSensitive: false,
);
final _arcSuffix = RegExp(
  r'\s*[:：–—]\s*[^:：]+(?:\barc|[-\s]hen|編)(?:\s*\(tv\))?$',
  caseSensitive: false,
);
final _excludedEdition = RegExp(
  r'\b(?:recap|compilation|summary|omnibus|side[ -]story|spin[ -]?off|movie|special|'
  r'soushuu[ -]?hen|soushuu[ -]?ban)\b|総集編|劇場版|特別編',
  caseSensitive: false,
);
final _formatSuffix = RegExp(r'\s*\(tv\)$', caseSensitive: false);
final _nativeSeasonSuffix = RegExp(r'\s*第\s*\d+\s*[期部]$');

String _titleStem(String title) {
  var stem = _normalizedTitle(title).replaceFirst(_formatSuffix, '');
  while (true) {
    final shorter = stem
        .replaceFirst(_seasonSuffix, '')
        .replaceFirst(_arcSuffix, '')
        .replaceFirst(_nativeSeasonSuffix, '')
        .trim();
    if (shorter.isEmpty || shorter == stem) return stem;
    stem = shorter;
  }
}

/// Only a direct, unique TV/ONA PREQUEL carrying a matching series title
/// can provide artwork IDs. The graph is authoritative for exact identity;
/// the per-language stem is corroboration against separately named sequels,
/// remakes and spin-offs, not a name-to-ID lookup.
final class AnimeLogoSeasonFallback {
  AnimeLogoSeasonFallback({required AniMapService maps, required Dio dio})
    : _maps = maps,
      _dio = dio {
    _removeCatalogueListener = maps.listenToCatalogueChanges(() {
      _epoch++;
      _cache.clear();
      for (final token in _tokens) {
        token.cancel('logo catalogue replaced');
      }
      _pending.clear();
    });
  }

  static const _endpoint = 'https://graphql.anilist.co';
  static const _maxReads = 6;
  static const _maxEntries = 128;
  static const _maxActive = 4;
  static const _totalBudget = Duration(seconds: 5);

  final AniMapService _maps;
  final Dio _dio;
  late final void Function() _removeCatalogueListener;
  final _cache =
      <AnimeLogoSeasonRequest, ({AnimeLogoSeasonIds? ids, DateTime until})>{};
  final _pending = <AnimeLogoSeasonRequest, Future<AnimeLogoSeasonIds?>>{};
  final _tokens = <CancelToken>{};
  var _epoch = 0;
  var _disposed = false;
  DateTime? _blockedUntil;

  void dispose() {
    _disposed = true;
    _removeCatalogueListener();
    for (final token in _tokens) {
      token.cancel();
    }
    _cache.clear();
  }

  Future<AnimeLogoSeasonIds?> resolve(AnimeLogoSeasonRequest request) {
    if (_disposed ||
        kIsWeb ||
        !_maps.hasLocalCatalogue ||
        (request.malId == null && request.aniListId == null)) {
      return Future.value(null);
    }
    final cached = _cache.remove(request);
    if (cached != null && DateTime.now().isBefore(cached.until)) {
      _cache[request] = cached;
      return Future.value(cached.ids);
    }
    final pending = _pending[request];
    if (pending != null) return pending;
    if (_pending.length >= _maxActive ||
        (_blockedUntil != null && DateTime.now().isBefore(_blockedUntil!))) {
      return Future.value(null);
    }
    final epoch = _epoch;
    late final Future<AnimeLogoSeasonIds?> future;
    future = (() async {
      final token = CancelToken();
      _tokens.add(token);
      try {
        final ids = await _resolve(request, token).timeout(_totalBudget);
        if (!_disposed &&
            _maps.hasLocalCatalogue &&
            epoch == _epoch &&
            !token.isCancelled) {
          _cache[request] = (
            ids: ids,
            until: DateTime.now().add(
              ids == null
                  ? const Duration(minutes: 10)
                  : const Duration(hours: 6),
            ),
          );
          while (_cache.length > _maxEntries) {
            _cache.remove(_cache.keys.first);
          }
        }
        return token.isCancelled ||
                _disposed ||
                !_maps.hasLocalCatalogue ||
                epoch != _epoch
            ? null
            : ids;
      } on DioException catch (error) {
        if (error.response?.statusCode == 429) {
          final values = error.response?.headers['retry-after'];
          final seconds = values == null || values.isEmpty
              ? null
              : int.tryParse(values.first);
          _blockedUntil = DateTime.now().add(
            Duration(seconds: (seconds ?? 30).clamp(1, 300).toInt()),
          );
        }
        token.cancel('logo graph ended');
        return null;
      } catch (_) {
        // An unavailable or malformed graph is not authoritative absence.
        // Timeouts also cancel a held request and stop further traversal.
        token.cancel('logo graph ended');
        return null;
      } finally {
        _tokens.remove(token);
        if (identical(_pending[request], future)) _pending.remove(request);
      }
    })();
    _pending[request] = future;
    return future;
  }

  Future<AnimeLogoSeasonIds?> _resolve(
    AnimeLogoSeasonRequest request,
    CancelToken token,
  ) async {
    // Reject contradictions before touching the network. A MAL row whose
    // AniList alias is wholly missing is distinct from a conflicting alias.
    final oldRow = await _exactRow(request.malId, request.aniListId);
    // Without the local catalogue an ancestor cannot provide mapped art.
    // Conversely, an absent individual row should still be allowed to
    // follow its exact graph identity when the rest of the index is ready.
    if (!_maps.hasLocalCatalogue) return null;
    if (oldRow != null) {
      await _seriesMapping(oldRow); // reject ambiguous/movie identities
    }
    if (token.isCancelled) return null;
    var current = await _node(request.malId, request.aniListId, token);
    if (current == null) return null;
    final origin = current.media;
    final originalRow = await _exactRow(origin.mal, origin.ani);
    var ids = await _seriesMapping(originalRow);
    if (request.declaredImdb != null) {
      // Do not overrule an explicit IMDb declaration on the current work.
      if (ids.imdbId != null && ids.imdbId != request.declaredImdb) return null;
      ids = (
        tmdbTvId: ids.tmdbTvId,
        tvdbSeriesId: ids.tvdbSeriesId,
        imdbId: request.declaredImdb,
      );
    }
    final visited = {origin.ani};
    for (var reads = 1; reads < _maxReads && !token.isCancelled; reads++) {
      if (ids.tmdbTvId != null &&
          ids.tvdbSeriesId != null &&
          ids.imdbId != null)
        break;
      final active = current;
      if (active == null) break;
      final eligible = <int, _SeasonMedia>{};
      for (final previous in active.previous) {
        if (previous.kind != origin.kind ||
            !_sameSeries(previous, origin) ||
            !_sameSeries(previous, active.media))
          continue;
        final duplicate = eligible[previous.ani];
        if (duplicate != null && duplicate.mal != previous.mal) return null;
        eligible[previous.ani] = previous;
      }
      // A direct PREQUEL can contain both movie and TV cuts. Only one
      // qualifying series cut is admissible; competing branches are not.
      if (eligible.length != 1) break;
      final previous = eligible.values.single;
      if (!visited.add(previous.ani)) break;
      final row = await _exactRow(previous.mal, previous.ani);
      final inherited = await _seriesMapping(row);
      final merged = _merge(ids, inherited);
      if (merged == null) break; // a separately mapped series, never cross it
      ids = merged;
      if (ids.tmdbTvId != null &&
          ids.tvdbSeriesId != null &&
          ids.imdbId != null)
        break;
      if (reads + 1 == _maxReads || token.isCancelled) break;
      current = await _node(previous.mal, previous.ani, token);
      if (current == null ||
          current.media.kind != origin.kind ||
          !_sameSeries(current.media, origin))
        break;
    }
    return ids == _empty ? null : ids;
  }

  Future<AniMapMatch?> _exactRow(int? mal, int? ani) async {
    final byMal = mal == null ? null : await _maps.lookup(malId: mal);
    final byAni = ani == null ? null : await _maps.lookup(aniListId: ani);
    if ((byMal != null &&
            ani != null &&
            byMal.aniListIds.isNotEmpty &&
            !byMal.aniListIds.contains(ani)) ||
        (byAni != null && mal != null && byAni.malId != mal) ||
        (byMal != null && byAni != null && byMal.malId != byAni.malId)) {
      throw const FormatException('Contradictory logo catalogue identity');
    }
    return byMal ?? byAni;
  }

  Future<AnimeLogoSeasonIds> _seriesMapping(AniMapMatch? row) async {
    if (row == null) return _empty;
    final tmdb = row.tmdb;
    if (tmdb.length > 1 ||
        tmdb.any((target) => target.type != AniMapMediaType.tv) ||
        row.tvdbIds.length > 1) {
      throw const FormatException('Ambiguous or non-series logo identity');
    }
    final imdb = await _maps.resolveLogoImdbId(malId: row.malId);
    if (row.hasImdbAliases && imdb == null) {
      throw const FormatException('Ambiguous logo IMDb identity');
    }
    return (
      tmdbTvId: tmdb.isEmpty ? null : tmdb.single.id,
      // Graph format has confirmed series kind; a TVDB number alone
      // would not be enough to choose its endpoint outside this resolver.
      tvdbSeriesId: row.tvdbIds.isEmpty ? null : row.tvdbIds.single,
      imdbId: imdb,
    );
  }

  Future<_SeasonNode?> _node(int? mal, int? ani, CancelToken token) async {
    if (token.isCancelled) return null;
    const query = r'''
query LogoSeasonPrequel($id: Int, $mal: Int) {
  Media(id: $id, idMal: $mal, type: ANIME) {
    id
    idMal
    type
    format
    title { romaji english native }
    relations {
      edges {
        relationType
        node { id idMal type format title { romaji english native } }
      }
    }
  }
}
''';
    final response = await _dio.post<Object?>(
      _endpoint,
      data: {
        'query': query,
        'variables': <String, int>{'id': ?ani, 'mal': ?mal},
      },
      options: Options(
        contentType: Headers.jsonContentType,
        followRedirects: false,
        receiveTimeout: _totalBudget,
        extra: const {kStaleConnectionRetriedExtra: true},
      ),
      cancelToken: token,
    );
    final body = response.data;
    if (body is! Map || body['errors'] != null || body['data'] is! Map) {
      throw const FormatException('Invalid logo relationship response');
    }
    final raw = (body['data'] as Map)['Media'];
    final media = _SeasonMedia.parse(raw);
    if (media == null ||
        (mal != null && media.mal != mal) ||
        (ani != null && media.ani != ani))
      return null;
    final relations = (raw as Map)['relations'];
    final edges = relations is Map ? relations['edges'] : null;
    if (edges is! List || edges.length > 128) return null;
    return _SeasonNode(media, [
      for (final edge in edges)
        if (edge is Map && edge['relationType'] == 'PREQUEL')
          if (_SeasonMedia.parse(edge['node']) case final previous?) previous,
    ]);
  }
}

AnimeLogoSeasonIds? _merge(AnimeLogoSeasonIds a, AnimeLogoSeasonIds b) {
  bool agrees(Object? left, Object? right) =>
      left == null || right == null || left == right;
  if (!agrees(a.tmdbTvId, b.tmdbTvId) ||
      !agrees(a.tvdbSeriesId, b.tvdbSeriesId) ||
      !agrees(a.imdbId, b.imdbId))
    return null;
  return (
    tmdbTvId: a.tmdbTvId ?? b.tmdbTvId,
    tvdbSeriesId: a.tvdbSeriesId ?? b.tvdbSeriesId,
    imdbId: a.imdbId ?? b.imdbId,
  );
}

final class _SeasonNode {
  const _SeasonNode(this.media, this.previous);
  final _SeasonMedia media;
  final List<_SeasonMedia> previous;
}

final class _SeasonMedia {
  const _SeasonMedia(this.ani, this.mal, this.kind, this.titles);
  final int ani;
  final int? mal;
  final String kind;
  final Map<String, String> titles;

  static _SeasonMedia? parse(Object? raw) {
    if (raw is! Map || raw['type'] != 'ANIME') return null;
    final format = raw['format'];
    final kind = switch (format) {
      'TV' || 'TV_SHORT' => 'tv',
      'ONA' => 'ona',
      _ => null,
    };
    final ani = raw['id'];
    final mal = raw['idMal'];
    final title = raw['title'];
    bool validId(Object? id) => id is int && id > 0 && id <= 0x7fffffff;
    if (kind == null ||
        !validId(ani) ||
        (mal != null && !validId(mal)) ||
        title is! Map)
      return null;
    final titles = <String, String>{
      for (final key in ['romaji', 'english', 'native'])
        if (title[key] case final String text
            when text.trim().isNotEmpty && text.length <= 300)
          key: text,
    };
    if (titles.isEmpty || titles.values.any(_excludedEdition.hasMatch))
      return null;
    return _SeasonMedia(ani as int, mal as int?, kind, titles);
  }
}

bool _sameSeries(_SeasonMedia a, _SeasonMedia b) {
  for (final entry in a.titles.entries) {
    final other = b.titles[entry.key];
    if (other == null) continue;
    final stem = _titleStem(entry.value);
    if (stem.length >= 2 && stem == _titleStem(other)) return true;
  }
  return false;
}
