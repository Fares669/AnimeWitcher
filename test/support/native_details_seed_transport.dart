import 'dart:convert';

import 'package:dio/dio.dart';

// The public first-viewport contract, not an accept-all Firestore fixture.
// Each nested poster size is individually authorized; whole poster/details/
// rating maps, episodes, characters and images are not accepted.
const _seedFields = <String>{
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
};

/// Recognizes only the masked native Details seed request. Existing search
/// fixtures must still treat other unexpected network activity as a failure.
List<String>? nativeDetailsSeedDocuments(RequestOptions request) {
  final endpoint = request.uri.pathSegments;
  if (request.uri.host != 'firestore.googleapis.com' ||
      request.method != 'POST' ||
      endpoint.length != 6 ||
      endpoint[0] != 'v1' ||
      endpoint[1] != 'projects' ||
      endpoint[2].isEmpty ||
      endpoint[3] != 'databases' ||
      endpoint[4] != '(default)' ||
      endpoint[5] != 'documents:batchGet') {
    return null;
  }

  final payload = request.data;
  if (payload is! Map) return null;
  final mask = payload['mask'];
  if (mask is! Map || mask['fieldPaths'] is! List) return null;
  final rawFields = mask['fieldPaths'] as List;
  if (rawFields.any((value) => value is! String)) return null;
  final fields = Set<String>.from(rawFields);
  if (fields.length != rawFields.length ||
      !fields.containsAll(['name', 'cover_uri', 'story', 'details.story']) ||
      !fields.any((field) => field == 'poster_uri' || field.startsWith('poster.')) ||
      !_seedFields.containsAll(fields)) {
    return null;
  }

  final rawDocuments = payload['documents'];
  if (rawDocuments is! List || rawDocuments.any((value) => value is! String)) {
    return null;
  }
  final documents = List<String>.from(rawDocuments);
  final prefix = 'projects/${endpoint[2]}/databases/(default)/documents/anime_list/';
  bool isNativeDocument(String document) {
    if (!document.startsWith(prefix)) return false;
    // Firestore resource names may contain spaces, Arabic or a literal percent
    // sign. Never decode a resource ID again or limit it to ASCII.
    final id = document.substring(prefix.length);
    return id.isNotEmpty &&
        id != '.' &&
        id != '..' &&
        !RegExp(r'[/\\\x00-\x1f\x7f]').hasMatch(id) &&
        utf8.encode(id).length <= 1500;
  }

  if (documents.isEmpty ||
      documents.length > 30 ||
      documents.toSet().length != documents.length ||
      documents.any((document) => !isNativeDocument(document))) {
    return null;
  }
  return documents;
}

/// A successful positive metadata cache entry keeps this independent I/O
/// from retrying while a search handoff or cancellation is being measured.
/// No fake artwork URL or card identity is introduced.
List<Map<String, dynamic>> foundNativeDetailsSeeds(List<String> documents) => [
  for (final document in documents)
    {
      'found': {
        'name': document,
        'fields': {
          'story': {'stringValue': 'Fixture first-viewport synopsis.'},
        },
      },
    },
];
