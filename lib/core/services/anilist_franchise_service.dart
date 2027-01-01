import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/entity/multimedia_item.dart';
import '../network/dio_client_provider.dart';
import '../network/stale_connection_retry.dart';
import '../utils/anilist_synopsis.dart';
import '../utils/franchise_works.dart';

final aniListFranchiseServiceProvider = Provider<AniListFranchiseService>((
  ref,
) {
  return AniListFranchiseService(ref.watch(dioClientProvider));
});

class AniListFranchiseNode {
  const AniListFranchiseNode({required this.item, required this.related});

  final MultimediaItem item;
  final List<MultimediaItem> related;
}

class AniListFranchiseService {
  AniListFranchiseService(this._dio);

  static const String _endpoint = 'https://graphql.anilist.co';
  static const int _cacheMax = 300;
  static final Map<int, AniListFranchiseNode?> _cache =
      <int, AniListFranchiseNode?>{};

  final Dio _dio;
  final _pendingFranchiseReads = <int, Future<AniListFranchiseNode?>>{};

  /// On-demand Details text. Never put this in the franchise/cover caches or
  /// request descriptions during bulk metadata or relationship lookups.
  Future<String?> fetchEnglishSynopsis(
    AniListSynopsisLookup lookup, {
    required CancelToken cancelToken,
  }) async {
    if (lookup.aniListId == null && lookup.malId == null) return null;
    const query = r'''
query AnimeSynopsis($id: Int, $malId: Int) {
  Media(id: $id, idMal: $malId, type: ANIME) {
    id
    idMal
    type
    format
    startDate { year }
    seasonYear
    description(asHtml: true)
  }
}
''';
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        _endpoint,
        data: <String, dynamic>{
          'query': query,
          'variables': <String, int>{
            'id': ?lookup.aniListId,
            'malId': ?lookup.malId,
          },
        },
        options: Options(
          contentType: Headers.jsonContentType,
          followRedirects: false,
          receiveTimeout: const Duration(seconds: 5),
          // Optional copy should quietly fall back after one attempt.
          extra: const {kStaleConnectionRetriedExtra: true},
        ),
        cancelToken: cancelToken,
      );
      return anilistSynopsisFromGraphQl(response.data, lookup);
    } on DioException {
      return null;
    }
  }

  Future<AniListFranchiseNode?> fetchByMalId(int malId) async {
    if (malId <= 0) return null;
    if (_cache.containsKey(malId)) {
      final cached = _cache.remove(malId);
      _cache[malId] = cached;
      return cached;
    }

    // Details' confirmed-franchise fallback and SeasonsBar traverse the same
    // public graph. Join only this transport's pending lookup; successful
    // completed nodes still use the existing bounded LRU, and failures do not.
    final pending = _pendingFranchiseReads[malId];
    if (pending != null) return pending;
    final request = _fetchByMalId(malId);
    _pendingFranchiseReads[malId] = request;
    try {
      return await request;
    } finally {
      if (identical(_pendingFranchiseReads[malId], request)) {
        _pendingFranchiseReads.remove(malId);
      }
    }
  }

  Future<AniListFranchiseNode?> _fetchByMalId(int malId) async {
    const query = r'''
query ($malId: Int) {
  Media(idMal: $malId, type: ANIME) {
    id
    idMal
    format
    title { romaji english native }
    synonyms
    startDate { year month day }
    coverImage { extraLarge large medium }
    relations {
      edges {
        relationType
        node {
          id
          idMal
          format
          title { romaji english native }
          synonyms
          startDate { year month day }
          coverImage { extraLarge large medium }
        }
      }
    }
  }
}
''';

    final response = await _dio.post<Map<String, dynamic>>(
      _endpoint,
      data: <String, dynamic>{
        'query': query,
        'variables': <String, dynamic>{'malId': malId},
      },
      options: Options(contentType: Headers.jsonContentType),
    );
    final media = (response.data?['data'] as Map?)?['Media'];
    if (media is! Map) return null;

    final node = aniListFranchiseNodeFromJson(Map<String, dynamic>.from(media));
    if (node == null) return null;

    _cache[malId] = node;
    while (_cache.length > _cacheMax) {
      _cache.remove(_cache.keys.first);
    }
    return node;
  }
}

extension ConfirmedAniListFranchise on AniListFranchiseService {
  /// A bounded fallback for titles without a native franchise_id. Only
  /// explicit story relationships qualify, never recommendations, shared
  /// characters, remakes or adaptations of a common source.
  Future<Map<int, MultimediaItem>> fetchConfirmedFranchise(
    int malId, {
    required bool Function() isCurrent,
  }) async {
    const confirmed = {
      'PREQUEL',
      'SEQUEL',
      'PARENT',
      'PARENT_STORY',
      'FULL_STORY',
      'SIDE_STORY',
      'SPIN_OFF',
    };
    final root = await fetchByMalId(malId);
    if (!isCurrent() || root?.item.artworkLookupMalId != malId) return {};
    final works = <int, MultimediaItem>{malId: root!.item};
    final pending = <int>[];
    void add(Iterable<MultimediaItem> related) {
      for (final item in related) {
        final id = item.artworkLookupMalId;
        if (id == null ||
            !confirmed.contains(item.relationType) ||
            works.containsKey(id)) {
          continue;
        }
        works[id] = item;
        // An explicitly linked side story is still a work in the list, but
        // walking all the side stories can consume the main chain's budget.
        if (item.relationType != 'SIDE_STORY') pending.add(id);
      }
    }

    add(root.related);
    for (var i = 0; i < pending.length && i < 12 && isCurrent(); i++) {
      try {
        final node = await fetchByMalId(pending[i]);
        if (node?.item.artworkLookupMalId == pending[i]) add(node!.related);
      } catch (_) {
        // The already-confirmed direct work is still safe to show.
      }
    }
    return isCurrent() ? works : {};
  }
}

AniListFranchiseNode? aniListFranchiseNodeFromJson(Map<String, dynamic> media) {
  final item = _aniListItem(media);
  if (item == null) return null;

  final related = <MultimediaItem>[];
  final relations = media['relations'];
  final edges = relations is Map ? relations['edges'] : null;
  if (edges is List) {
    for (final rawEdge in edges) {
      if (rawEdge is! Map) continue;
      final rawNode = rawEdge['node'];
      if (rawNode is! Map) continue;
      final relationType = '${rawEdge['relationType'] ?? ''}'
          .trim()
          .toUpperCase();
      final relatedItem = _aniListItem(
        Map<String, dynamic>.from(rawNode),
        relationType: relationType,
      );
      if (relatedItem != null) related.add(relatedItem);
    }
  }

  return AniListFranchiseNode(item: item, related: related);
}

MultimediaItem? _aniListItem(Map<String, dynamic> raw, {String? relationType}) {
  final malId = (raw['idMal'] as num?)?.toInt();
  if (malId == null || malId <= 0) return null;
  final aniListId = (raw['id'] as num?)?.toInt();
  final title = _bestAniListTitle(raw);
  final format = '${raw['format'] ?? ''}'.trim().toUpperCase();
  final startDate = raw['startDate'];
  final year = startDate is Map ? (startDate['year'] as num?)?.toInt() : null;
  final month = startDate is Map ? (startDate['month'] as num?)?.toInt() : null;
  final day = startDate is Map ? (startDate['day'] as num?)?.toInt() : null;
  final date = year == null || month == null || day == null
      ? null
      : '$year-${'$month'.padLeft(2, '0')}-${'$day'.padLeft(2, '0')}';
  final cover = raw['coverImage'];

  String poster = '';
  if (cover is Map) {
    for (final key in const <String>['extraLarge', 'large', 'medium']) {
      final value = '${cover[key] ?? ''}'.trim();
      if (value.isNotEmpty && value != 'null') {
        poster = value;
        break;
      }
    }
  }

  return MultimediaItem(
    title: title,
    url: 'anilist-mal:$malId',
    posterUrl: poster,
    contentType: format == 'MOVIE'
        ? MultimediaContentType.movie
        : MultimediaContentType.anime,
    year: year,
    catalogType: _catalogTypeForAniListFormat(format),
    relationType: relationType,
    source: 'AniList',
    syncData: <String, String>{
      'malId': '$malId',
      'mal_id': '$malId',
      if (aniListId != null) 'anilistId': '$aniListId',
      if (aniListId != null) 'anilist_id': '$aniListId',
      'anilistFormat': format,
      if (date != null && franchiseAirDate(date) != null)
        franchiseStartDateKey: date,
    },
  );
}

String _bestAniListTitle(Map<String, dynamic> raw) {
  final title = raw['title'];
  final candidates = <String>[];
  if (title is Map) {
    for (final key in const <String>['english', 'romaji', 'native']) {
      final value = '${title[key] ?? ''}'.trim();
      if (value.isNotEmpty && value != 'null') candidates.add(value);
    }
  }
  final synonyms = raw['synonyms'];
  if (synonyms is List) {
    for (final value in synonyms) {
      final text = '$value'.trim();
      if (text.isNotEmpty && text != 'null') candidates.add(text);
    }
  }
  if (candidates.isEmpty) return 'Anime';

  final marker = RegExp(
    r'(?:\bseason\s*\d+|\d+(?:st|nd|rd|th)\s+season|\bpart\s*\d+|\bcour\s*\d+)',
    caseSensitive: false,
  );
  for (final candidate in candidates) {
    if (marker.hasMatch(candidate)) return candidate;
  }
  return candidates.first;
}

String _catalogTypeForAniListFormat(String format) => switch (format) {
  'TV' || 'TV_SHORT' => 'مسلسل',
  'MOVIE' => 'فيلم',
  'OVA' => 'اوفا',
  'ONA' => 'اونا',
  'SPECIAL' => 'خاصة',
  _ => 'مسلسل',
};
