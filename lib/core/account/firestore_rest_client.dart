import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';

import 'animewitcher_account_config.dart';
import 'animewitcher_account_models.dart';

class FirestoreReference {
  const FirestoreReference(this.path);

  final String path;
}

class FirestoreDocument {
  const FirestoreDocument({
    required this.id,
    required this.path,
    required this.fields,
  });

  final String id;
  final String path;
  final Map<String, dynamic> fields;
}

class FirestoreValueCodec {
  const FirestoreValueCodec._();

  static final _ordinaryValueMapType = <String, dynamic>{}.runtimeType;

  static Map<String, dynamic> encode(dynamic value) {
    if (value == null) return <String, dynamic>{'nullValue': null};
    if (value is FirestoreReference) {
      return <String, dynamic>{
        'referenceValue':
            'projects/${AnimeWitcherAccountConfig.projectId}'
            '/databases/(default)/documents/${value.path}',
      };
    }
    if (value is DateTime) {
      return <String, dynamic>{
        'timestampValue': value.toUtc().toIso8601String(),
      };
    }
    if (value is bool) return <String, dynamic>{'booleanValue': value};
    if (value is int) {
      return <String, dynamic>{'integerValue': value.toString()};
    }
    if (value is double) return <String, dynamic>{'doubleValue': value};
    if (value is num) {
      return <String, dynamic>{'doubleValue': value.toDouble()};
    }
    if (value is Iterable) {
      return <String, dynamic>{
        'arrayValue': <String, dynamic>{
          'values': value.map(encode).toList(growable: false),
        },
      };
    }
    if (value is Map) {
      final fields = <String, dynamic>{};
      value.forEach((dynamic key, dynamic nested) {
        fields[key.toString()] = encode(nested);
      });
      return <String, dynamic>{
        'mapValue': <String, dynamic>{'fields': fields},
      };
    }
    return <String, dynamic>{'stringValue': value.toString()};
  }

  static dynamic decode(dynamic raw) {
    if (raw is! Map) return null;
    // Ordinary JSON envelopes are read-only inputs. Keep strict copying
    // for custom maps and differently typed keys, with the original errors.
    final value =
        raw is Map<String, dynamic> &&
            raw.runtimeType == _ordinaryValueMapType
        ? raw
        : Map<String, dynamic>.from(raw);
    if (value.containsKey('nullValue')) return null;
    if (value.containsKey('stringValue'))
      return value['stringValue'] as String?;
    if (value.containsKey('booleanValue')) return value['booleanValue'] == true;
    if (value.containsKey('integerValue')) {
      return int.tryParse(value['integerValue'].toString()) ?? 0;
    }
    if (value.containsKey('doubleValue')) {
      final number = value['doubleValue'];
      return number is num
          ? number.toDouble()
          : double.tryParse(number.toString());
    }
    if (value.containsKey('timestampValue')) {
      return DateTime.tryParse(value['timestampValue'].toString());
    }
    if (value.containsKey('referenceValue')) {
      final reference = value['referenceValue'].toString();
      const prefix =
          'projects/${AnimeWitcherAccountConfig.projectId}/databases/(default)/documents/';
      // Keep foreign resource identity so consumers cannot read a local alias.
      return reference.startsWith(prefix)
          ? reference.substring(prefix.length)
          : reference;
    }
    if (value.containsKey('arrayValue')) {
      final array = _map(value['arrayValue']);
      final values = array['values'];
      if (values is! List) return <dynamic>[];
      return values.map(decode).toList(growable: false);
    }
    if (value.containsKey('mapValue')) {
      return decodeFields(_map(_map(value['mapValue'])['fields']));
    }
    return null;
  }

  static Map<String, dynamic> encodeFields(Map<String, dynamic> fields) {
    return fields.map<String, dynamic>(
      (key, value) => MapEntry(key, encode(value)),
    );
  }

  static Map<String, dynamic> decodeFields(Map<String, dynamic> fields) {
    return fields.map<String, dynamic>(
      (key, value) => MapEntry(key, decode(value)),
    );
  }
}

class FirestoreRestClient {
  FirestoreRestClient({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 25),
              sendTimeout: const Duration(seconds: 25),
              headers: const <String, String>{'Accept': 'application/json'},
            ),
          );

  final Dio _dio;
  final Map<String, int> _catalogDurationCache = <String, int>{};

  String get _databaseBase =>
      'https://firestore.googleapis.com/v1/projects/'
      '${AnimeWitcherAccountConfig.projectId}/databases/(default)';

  String get _documentsBase => '$_databaseBase/documents';

  String _documentResource(String path) =>
      'projects/${AnimeWitcherAccountConfig.projectId}'
      '/databases/(default)/documents/$path';

  Future<FirestoreDocument?> getDocument(String path, String idToken) =>
      _getDocument(path, idToken);

  /// Get only the fields used by the original visitor profile screen. Never
  /// request the full users document (email, auth UID, push IDs or settings).
  Future<FirestoreDocument?> getPublicProfileDocument(
    String path,
    String? idToken,
  ) => _getDocument(
    path,
    idToken,
    fieldMask: const [
      'user_name',
      'pic_uri',
      'cover_uri',
      'bio',
      'country',
      'birth_date',
      'registration_date',
      'statistics.episodes_views',
      'statistics.movies_views',
      'statistics.total_time',
      'statistics.comments',
      'statistics.reviews',
      'settings.show_fav_to_users',
      'settings.show_comments_to_users',
      'settings.show_reviews_to_users',
    ],
    accepts: (raw) => _map(raw)['name'] == _documentResource(path),
  );

  /// The foreground notification badge only needs one nested profile field.
  Future<FirestoreDocument?> getNotificationCountDocument(
    String profilePath,
    String idToken,
  ) => _getDocument(
    profilePath,
    idToken,
    fieldMask: const ['statistics.not_seen_notif'],
  );

  /// The originating thread only needs the confirmed parent reply count.
  Future<FirestoreDocument?> getCommentReplyCountDocument(
    String parentPath,
    String idToken,
  ) => _getDocument(
    parentPath,
    idToken,
    fieldMask: const ['replies', 'comments', 'published'],
    accepts: (raw) {
      final fields = _map(_map(raw)['fields']);
      final value = _map(
        fields.containsKey('replies') ? fields['replies'] : fields['comments'],
      );
      // The generic decoder defaults an invalid integer to zero. A count
      // refresh must instead leave the current badge untouched.
      return !value.containsKey('integerValue') ||
          int.tryParse(value['integerValue'].toString()) != null;
    },
  );

  Future<FirestoreDocument?> _getDocument(
    String path,
    String? idToken, {
    List<String>? fieldMask,
    bool Function(Object?)? accepts,
  }) async {
    try {
      final response = await _dio.get<dynamic>(
        '$_documentsBase/${_encodedPath(path)}',
        queryParameters: fieldMask == null
            ? null
            : <String, dynamic>{'mask.fieldPaths': fieldMask},
        options: idToken == null ? _publicOptions() : _options(idToken),
      );
      if (accepts?.call(response.data) == false) return null;
      final document = _decodeDocument(response.data);
      return document == null || idToken == null
          ? document
          : await _hydrateContinueWatchingDocument(document, idToken);
    } on DioException catch (error) {
      if (error.response?.statusCode == 404) return null;
      throw _firestoreException(error);
    }
  }

  static const List<String> _catalogPosterMaskFields = <String>[
    'poster',
    'poster_uri',
    'poster_url_aniList',
    'posterUrlAniList',
  ];

  static const List<String> _animeLibraryMaskFields = <String>[
    'name',
    'english_title',
    'poster',
    'poster_uri',
    'cover_uri',
    'poster_url_aniList',
    'posterUrlAniList',
    'type',
    'year',
    'details.type',
    'details.year',
    'details.mal_mean',
    'details.mal_score',
    'animewitcher_item',
  ];

  static const List<String> _mangaLibraryMaskFields = <String>[
    'name',
    'manga_name',
    'title',
    'english_title',
    'englishTitle',
    'name_english',
    'manga_name_english',
    'image',
    'poster',
    'poster_uri',
    'cover_uri',
    'poster_url_aniList',
    'posterUrlAniList',
    'type',
    'manga_type',
    'year',
    'state',
    'status',
    'statictes',
    'mal_id',
    'malId',
    'aniList_id',
    'anilist_id',
    'anilistId',
    'mangalek_page_url',
    'mangalekPageUrl',
    'rating',
    'details.year',
    'details.type',
    'details.state',
    'details.status',
    'details.mal_mean',
    'details.mal_score',
    'animewitcher_item',
  ];

  /// Fetch only catalog poster metadata for the visible library page.
  /// Firestore batchGet returns newline-delimited JSON (or a JSON list in
  /// mocked responses); never download full documents one by one for artwork.
  Future<Map<String, Map<String, dynamic>>> fetchCatalogPosterFields(
    List<String> animeIds,
    String idToken,
  ) => _batchGetMaskedFields(
    collection: 'anime_list',
    ids: animeIds,
    fieldPaths: _catalogPosterMaskFields,
    idToken: idToken,
  );

  /// Fetch lightweight card fields for legacy un-migrated library items in a
  /// single masked Firestore `:batchGet` instead of per-item full `getDocument`
  /// calls.
  Future<Map<String, Map<String, dynamic>>> fetchCatalogLibraryFields(
    List<String> ids,
    String idToken, {
    required bool manga,
  }) => _batchGetMaskedFields(
    collection: manga ? 'manga_list' : 'anime_list',
    ids: ids,
    fieldPaths: manga ? _mangaLibraryMaskFields : _animeLibraryMaskFields,
    idToken: idToken,
  );

  Future<Map<String, Map<String, dynamic>>> _batchGetMaskedFields({
    required String collection,
    required List<String> ids,
    required List<String> fieldPaths,
    required String idToken,
  }) async {
    if (ids.isEmpty) return const <String, Map<String, dynamic>>{};
    final uniqueIds = ids.toSet();
    final found = <String, Map<String, dynamic>>{};
    final idList = uniqueIds.toList(growable: false);
    for (var start = 0; start < idList.length; start += 100) {
      final chunk = idList.sublist(
        start,
        start + 100 > idList.length ? idList.length : start + 100,
      );
      try {
        final response = await _dio.post<dynamic>(
          '$_documentsBase:batchGet',
          data: {
            'documents': [
              for (final id in chunk) _documentResource('$collection/$id'),
            ],
            'mask': {'fieldPaths': fieldPaths},
          },
          options: _options(idToken)..responseType = ResponseType.plain,
        );
        final data = response.data;
        final List<dynamic> rows;
        if (data is List) {
          rows = data;
        } else if (data is String) {
          final trimmed = data.trim();
          rows = trimmed.startsWith('[')
              ? List<dynamic>.from(jsonDecode(trimmed) as List)
              : [
                  for (final line in const LineSplitter().convert(trimmed))
                    if (line.trim().isNotEmpty) jsonDecode(line),
                ];
        } else {
          rows = [data];
        }
        for (final row in rows) {
          final document = _decodeDocument(_map(row)['found']);
          if (document != null &&
              document.path == '$collection/${document.id}' &&
              uniqueIds.contains(document.id)) {
            found[document.id] = document.fields;
          }
        }
      } on DioException catch (error) {
        throw _firestoreException(error);
      }
    }
    return found;
  }

  /// Reads the public title and the two account documents in one HTTP call.
  /// Null means Firestore explicitly reported a document as missing.
  Future<Map<String, Map<String, dynamic>?>> batchGetAnimePage(
    List<String> paths,
    String token, {
    CancelToken? cancelToken,
  }) => _batchGetExactDocuments(paths, token, cancelToken: cancelToken);

  /// Read only the distribution and the signed-in user's vote. No listing
  /// of voters and no full episode metadata on the player startup path.
  Future<Map<String, Map<String, dynamic>?>> batchGetEpisodeRating(
    String episodePath,
    String votePath,
    String token, {
    CancelToken? cancelToken,
  }) => _batchGetExactDocuments(
    [episodePath, votePath],
    token,
    fieldMask: const ['rate'],
    cancelToken: cancelToken,
  );

  /// Read only category metadata for the exact canonical user_anime documents
  /// needed by Home; favorites, titles, and other private fields stay out.
  Future<Map<String, Map<String, dynamic>?>> batchGetAnimeLibraryCategories(
    List<String> paths,
    String token, {
    CancelToken? cancelToken,
  }) => _batchGetExactDocuments(
    paths,
    token,
    cancelToken: cancelToken,
    fieldMask: const ['type'],
  );

  /// Read only the selected catalog artwork/name fields, not the private
  /// denormalized data in a visitor's favorite documents.
  Future<Map<String, Map<String, dynamic>?>> batchGetPublicProfileCatalog(
    List<String> paths,
    String? idToken,
  ) => _batchGetExactDocuments(
    paths,
    idToken,
    fieldMask: const [
      'name',
      'english_title',
      'poster',
      'poster_uri',
      'cover_uri',
      'type',
      'tags',
      'year',
      'details.type',
      'details.year',
    ],
  );

  /// Load public content only after the account service verifies that each
  /// exact row from the candidate page is already published. Confirm
  /// publication again in the resulting projection before returning it.
  Future<Map<String, Map<String, dynamic>?>> batchGetPublicProfileActivity(
    List<String> paths,
    String? idToken,
  ) => _batchGetExactDocuments(
    paths,
    idToken,
    fieldMask: const [
      'published',
      'user_id',
      'date',
      'comment',
      'review_text',
      'likes',
      'replies',
      'comments',
      'spoiler',
      'replies_closed',
      'anime_id',
      'manga_id',
      'manga_name',
      'episode_id',
      'episode_name',
      'character_id',
      'character_name',
      'new_id',
    ],
  );

  Future<Map<String, Map<String, dynamic>?>> _batchGetExactDocuments(
    List<String> paths,
    String? token, {
    CancelToken? cancelToken,
    List<String> fieldMask = const [],
  }) async {
    final expected = {for (final path in paths) _documentResource(path): path};
    try {
      final response = await _dio.post<dynamic>(
        '$_documentsBase:batchGet',
        data: {
          'documents': expected.keys.toList(growable: false),
          if (fieldMask.isNotEmpty) 'mask': {'fieldPaths': fieldMask},
        },
        cancelToken: cancelToken,
        options: (token == null ? _publicOptions() : _options(token))
          ..responseType = ResponseType.plain,
      );
      final data = response.data;
      final trimmed = data is String ? data.trim() : '';
      final rows = switch (data) {
        List<dynamic> values => values,
        String _ when trimmed.startsWith('[') => jsonDecode(trimmed) as List,
        String _ => [
          for (final line in const LineSplitter().convert(trimmed))
            if (line.trim().isNotEmpty) jsonDecode(line),
        ],
        _ => [data],
      };
      final result = <String, Map<String, dynamic>?>{};
      for (final raw in rows) {
        final row = _map(raw);
        final found = _map(row['found']);
        final resource = found['name'] ?? row['missing'];
        final path = expected[resource];
        if (path == null || result.containsKey(path)) {
          throw const FormatException('Unexpected anime page document');
        }
        if (found.isNotEmpty &&
            (fieldMask.isEmpty || found.containsKey('fields')) &&
            found['fields'] is! Map) {
          throw const FormatException('Invalid anime page document');
        }
        result[path] = found.isEmpty ? null : _map(found['fields']);
      }
      if (result.length != expected.length) {
        throw const FormatException('Incomplete anime page response');
      }
      return result;
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  /// Reads the existence of comment like markers in one authenticated request.
  /// Require an explicit found or missing result for every requested path.
  Future<Set<String>> batchGetCommentLikePaths(
    Set<String> paths,
    String token,
  ) async {
    final remaining = {for (final path in paths) _documentResource(path): path};
    try {
      final response = await _dio.post<dynamic>(
        '$_documentsBase:batchGet',
        data: {'documents': remaining.keys.toList(growable: false)},
        options: _options(token)..responseType = ResponseType.plain,
      );
      final data = response.data;
      final trimmed = data is String ? data.trim() : '';
      final rows = switch (data) {
        List<dynamic> values => values,
        String _ when trimmed.startsWith('[') => jsonDecode(trimmed) as List,
        String _ => [
          for (final line in const LineSplitter().convert(trimmed))
            if (line.trim().isNotEmpty) jsonDecode(line),
        ],
        _ => [data],
      };
      final foundPaths = <String>{};
      for (final raw in rows) {
        final row = _map(raw);
        final found = row['found'];
        final Object? name;
        if (found is Map && !row.containsKey('missing')) {
          // A valid empty Firestore document can omit `fields`.
          name = found['name'];
        } else if (!row.containsKey('found')) {
          name = row['missing'];
        } else {
          throw const FormatException('Invalid comment like result');
        }
        final path = remaining.remove(name);
        if (path == null) {
          throw const FormatException('Unexpected comment like result');
        }
        if (found is Map) foundPaths.add(path);
      }
      if (remaining.isNotEmpty) {
        throw const FormatException('Incomplete comment likes response');
      }
      return foundPaths;
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  Future<List<FirestoreDocument>> listDocuments(
    String collectionPath,
    String idToken, {
    int pageSize = 100,
  }) async {
    final output = <FirestoreDocument>[];
    String? pageToken;
    do {
      try {
        final response = await _dio.get<dynamic>(
          '$_documentsBase/${_encodedPath(collectionPath)}',
          queryParameters: <String, dynamic>{
            'pageSize': pageSize,
            if (pageToken != null) 'pageToken': pageToken,
          },
          options: _options(idToken),
        );
        final payload = _map(response.data);
        final documents = payload['documents'];
        if (documents is List) {
          for (final raw in documents) {
            final document = _decodeDocument(raw);
            if (document != null) {
              output.add(
                await _hydrateContinueWatchingDocument(document, idToken),
              );
            }
          }
        }
        pageToken = _optionalString(payload['nextPageToken']);
      } on DioException catch (error) {
        if (error.response?.statusCode == 404) return output;
        throw _firestoreException(error);
      }
    } while (pageToken != null);
    return output;
  }

  /// Fetches documents in the same order as AnimeWitcher: newest first by `date`.
  /// Pagination stays server-side so the app never sorts/reverses the result.
  Future<List<FirestoreDocument>> queryOrderedDocuments(
    String collectionPath,
    String idToken, {
    String orderField = 'date',
    bool descending = true,
    int pageSize = 100,
  }) async {
    final normalized = collectionPath.replaceFirst(RegExp(r'/+$'), '');
    final segments = normalized
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.isEmpty) return const <FirestoreDocument>[];
    final collectionId = segments.removeLast();
    final parentPath = segments.join('/');
    final endpoint = parentPath.isEmpty
        ? '$_documentsBase:runQuery'
        : '$_documentsBase/${_encodedPath(parentPath)}:runQuery';
    final output = <FirestoreDocument>[];
    FirestoreDocument? lastDocument;
    final batchSize = pageSize.clamp(1, 100);

    while (true) {
      final structuredQuery = <String, dynamic>{
        'from': <Map<String, dynamic>>[
          <String, dynamic>{'collectionId': collectionId},
        ],
        'orderBy': <Map<String, dynamic>>[
          <String, dynamic>{
            'field': <String, dynamic>{'fieldPath': orderField},
            'direction': descending ? 'DESCENDING' : 'ASCENDING',
          },
          <String, dynamic>{
            'field': <String, dynamic>{'fieldPath': '__name__'},
            'direction': descending ? 'DESCENDING' : 'ASCENDING',
          },
        ],
        if (lastDocument != null)
          'startAt': <String, dynamic>{
            'values': <Map<String, dynamic>>[
              FirestoreValueCodec.encode(lastDocument.fields[orderField]),
              FirestoreValueCodec.encode(FirestoreReference(lastDocument.path)),
            ],
            'before': false,
          },
        'limit': batchSize,
      };

      try {
        final response = await _dio.post<dynamic>(
          endpoint,
          data: <String, dynamic>{'structuredQuery': structuredQuery},
          options: _options(idToken),
        );
        final page = _decodeRunQueryDocuments(response.data);
        if (page.isEmpty) break;
        output.addAll(page);
        if (page.length < batchSize) break;
        final next = page.last;
        if (lastDocument?.path == next.path) break;
        lastDocument = next;
      } on DioException catch (error) {
        throw _firestoreException(error);
      }
    }
    return output;
  }

  /// One page of an ordered collection, matching Android `orderBy + startAfter`.
  Future<List<FirestoreDocument>> queryOrderedDocumentsPage(
    String collectionPath,
    String idToken, {
    String orderField = 'date',
    bool descending = true,
    FirestoreDocument? startAfter,
    int limit = 12,
    CancelToken? cancelToken,
  }) async {
    final normalized = collectionPath.replaceFirst(RegExp(r'/+$'), '');
    final segments = normalized
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.isEmpty) return const <FirestoreDocument>[];
    final collectionId = segments.removeLast();
    final parentPath = segments.join('/');
    final endpoint = parentPath.isEmpty
        ? '$_documentsBase:runQuery'
        : '$_documentsBase/${_encodedPath(parentPath)}:runQuery';
    final structuredQuery = <String, dynamic>{
      'from': <Map<String, dynamic>>[
        <String, dynamic>{'collectionId': collectionId},
      ],
      'orderBy': <Map<String, dynamic>>[
        <String, dynamic>{
          'field': <String, dynamic>{'fieldPath': orderField},
          'direction': descending ? 'DESCENDING' : 'ASCENDING',
        },
        <String, dynamic>{
          'field': <String, dynamic>{'fieldPath': '__name__'},
          'direction': descending ? 'DESCENDING' : 'ASCENDING',
        },
      ],
      if (startAfter != null)
        'startAt': <String, dynamic>{
          'values': <Map<String, dynamic>>[
            FirestoreValueCodec.encode(startAfter.fields[orderField]),
            FirestoreValueCodec.encode(FirestoreReference(startAfter.path)),
          ],
          'before': false,
        },
      'limit': limit.clamp(1, 100),
    };
    try {
      final response = await _dio.post<dynamic>(
        endpoint,
        data: <String, dynamic>{'structuredQuery': structuredQuery},
        options: _options(idToken),
        cancelToken: cancelToken,
      );
      return _decodeRunQueryDocuments(response.data);
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  /// A bounded shelf query. Unlike queryOrderedDocuments this never drains
  /// subsequent pages. The same query is used for the aggregation total.
  Future<List<FirestoreDocument>> queryLibraryDocumentsPage(
    String collectionPath,
    String idToken, {
    String? type,
    FirestoreDocument? startAfter,
    int limit = 30,
  }) async {
    final (endpoint, query) = _libraryQuery(collectionPath, type);
    if (startAfter != null && !startAfter.path.startsWith('$collectionPath/')) {
      throw ArgumentError('Cursor belongs to another collection');
    }
    query['limit'] = limit.clamp(1, 100);
    if (startAfter != null) {
      query['startAt'] = <String, dynamic>{
        'values': [
          FirestoreValueCodec.encode(startAfter.fields['date']),
          FirestoreValueCodec.encode(FirestoreReference(startAfter.path)),
        ],
        'before': false,
      };
    }
    try {
      final response = await _dio.post<dynamic>(
        '$endpoint:runQuery',
        data: {'structuredQuery': query},
        options: _options(idToken),
      );
      return _decodeRunQueryDocuments(response.data);
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  /// One masked visitor favorites page. Owner/read APIs that need library
  /// metadata retain their existing, independent paths.
  Future<List<FirestoreDocument>> queryPublicProfileFavorites(
    String collectionPath,
    String? idToken, {
    FirestoreDocument? startAfter,
    required int limit,
  }) async {
    final (endpoint, query) = _libraryQuery(collectionPath, null);
    query['select'] = {
      'fields': [
        {'fieldPath': 'anime_doc_id'},
        {'fieldPath': 'date'},
      ],
    };
    query['limit'] = limit.clamp(1, 100);
    if (startAfter != null) {
      query['startAt'] = _profileCursor(startAfter, 'date');
    }
    try {
      final response = await _dio.post<dynamic>(
        '$endpoint:runQuery',
        data: {'structuredQuery': query},
        options: idToken == null ? _publicOptions() : _options(idToken),
      );
      return _decodeRunQueryDocuments(response.data);
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  Future<int> countLibraryDocuments(
    String collectionPath,
    String idToken, {
    String? type,
  }) async {
    final (endpoint, query) = _libraryQuery(collectionPath, type);
    try {
      final response = await _dio.post<dynamic>(
        '$endpoint:runAggregationQuery',
        data: {
          'structuredAggregationQuery': {
            'structuredQuery': query,
            'aggregations': [
              {'alias': 'total', 'count': <String, dynamic>{}},
            ],
          },
        },
        options: _options(idToken),
      );
      final rows = response.data;
      if (rows is List) {
        for (final row in rows) {
          final fields = _map(_map(_map(row)['result'])['aggregateFields']);
          final total = FirestoreValueCodec.decode(fields['total']);
          if (total is int && total >= 0) return total;
        }
      }
      throw const FormatException('Missing library aggregation total');
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  Future<FirestoreDocument?> findLibraryDocument(
    String collectionPath,
    String id,
    String token, {
    required bool favorite,
    bool manga = false,
    bool canonicalKnownMissing = false,
  }) async {
    final canonical = canonicalKnownMissing
        ? null
        : await getDocument('$collectionPath/$id', token);
    if (canonical != null) return canonical;
    final (endpoint, query) = _libraryQuery(collectionPath, null);
    // Point lookups must include old entries without a date. Ordering by date
    // silently excludes those entries and can also require a composite index.
    query.remove('orderBy');
    final media = manga ? 'manga' : 'anime';
    final path = '${media}_list/$id';
    final value = FirestoreValueCodec.encode([
      FirestoreReference(path),
      path,
      id,
      _documentResource(path),
    ]);
    for (final field in [
      if (favorite) '${media}_doc_id',
      // Android APK fav_anime documents store anime_doc_id only, never doc_ref.
      if (!favorite || manga) 'doc_ref',
      if (manga && !favorite) 'manga_doc_id',
      if (manga) 'manga_id',
    ]) {
      query['where'] = {
        'fieldFilter': {
          'field': {'fieldPath': field},
          'op': 'IN',
          'value': value,
        },
      };
      query['limit'] = 1;
      try {
        final response = await _dio.post<dynamic>(
          '$endpoint:runQuery',
          data: {'structuredQuery': query},
          options: _options(token),
        );
        final rows = response.data;
        if (rows is! List) {
          throw const FormatException('Invalid library lookup response');
        }
        final doc = _decodeRunQueryDocuments(rows).firstOrNull;
        if (doc != null) return doc;
        if (rows.any((row) => row is! Map || row.containsKey('document'))) {
          throw const FormatException('Invalid library lookup document');
        }
      } on DioException catch (error) {
        throw _firestoreException(error);
      }
    }
    return null;
  }

  (String, Map<String, dynamic>) _libraryQuery(
    String collectionPath,
    String? type,
  ) {
    final segments = collectionPath.split('/');
    if (segments.isEmpty || segments.any((part) => part.isEmpty)) {
      throw ArgumentError('Invalid collection path');
    }
    final collection = segments.removeLast();
    final parent = segments.join('/');
    final endpoint = parent.isEmpty
        ? _documentsBase
        : '$_documentsBase/${_encodedPath(parent)}';
    return (
      endpoint,
      <String, dynamic>{
        'from': [
          {'collectionId': collection},
        ],
        if (type != null)
          'where': {
            'fieldFilter': {
              'field': {'fieldPath': 'type'},
              'op': 'EQUAL',
              'value': FirestoreValueCodec.encode(type),
            },
          },
        'orderBy': [
          {
            'field': {'fieldPath': 'date'},
            'direction': 'DESCENDING',
          },
          {
            'field': {'fieldPath': '__name__'},
            'direction': 'DESCENDING',
          },
        ],
      },
    );
  }

  Future<List<FirestoreDocument>> queryByStringField({
    required String collectionId,
    required String field,
    required String value,
    required String idToken,
    int limit = 20,
  }) async {
    try {
      final response = await _dio.post<dynamic>(
        '$_documentsBase:runQuery',
        data: <String, dynamic>{
          'structuredQuery': <String, dynamic>{
            'from': <Map<String, dynamic>>[
              <String, dynamic>{'collectionId': collectionId},
            ],
            'where': <String, dynamic>{
              'fieldFilter': <String, dynamic>{
                'field': <String, dynamic>{'fieldPath': field},
                'op': 'EQUAL',
                'value': FirestoreValueCodec.encode(value),
              },
            },
            'limit': limit,
          },
        },
        options: _options(idToken),
      );
      final values = response.data;
      if (values is! List) return const <FirestoreDocument>[];
      final output = <FirestoreDocument>[];
      for (final raw in values) {
        final result = _map(raw);
        final document = _decodeDocument(result['document']);
        if (document != null) output.add(document);
      }
      return output;
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  /// Mirrors Firestore's `whereIn` query used by AnimeWitcher's Related tab.
  ///
  /// AnimeWitcher stores `anime_list.mal_id` as a string even though the
  /// relation objects contain numeric IDs. Keep the values encoded as strings
  /// and cap the batch at the same ten items shown by the official app.
  Future<List<FirestoreDocument>> queryByStringValues({
    required String collectionId,
    required String field,
    required Iterable<String> values,
  }) async {
    final normalizedValues = values
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet()
        .take(10)
        .toList(growable: false);
    if (normalizedValues.isEmpty) {
      return const <FirestoreDocument>[];
    }

    try {
      final response = await _dio.post<dynamic>(
        '$_documentsBase:runQuery',
        data: <String, dynamic>{
          'structuredQuery': <String, dynamic>{
            'from': <Map<String, dynamic>>[
              <String, dynamic>{'collectionId': collectionId},
            ],
            'where': <String, dynamic>{
              'fieldFilter': <String, dynamic>{
                'field': <String, dynamic>{'fieldPath': field},
                'op': 'IN',
                'value': FirestoreValueCodec.encode(normalizedValues),
              },
            },
          },
        },
        options: _publicOptions(),
      );
      return _decodeRunQueryDocuments(response.data);
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  Future<List<FirestoreDocument>> queryPublishedComments(
    String collectionPath, {
    String orderField = 'date',
    bool descending = true,
    FirestoreDocument? startAfter,
    int limit = 20,
  }) {
    return _querySocialDocuments(
      collectionPath: collectionPath,
      orderField: orderField,
      descending: descending,
      publishedOnly: true,
      startAfter: startAfter,
      limit: limit,
    );
  }

  Future<List<FirestoreDocument>> queryReplies(
    String collectionPath, {
    String orderField = 'date',
    bool descending = true,
    FirestoreDocument? startAfter,
    int limit = 20,
  }) {
    return _querySocialDocuments(
      collectionPath: collectionPath,
      orderField: orderField,
      descending: descending,
      publishedOnly: false,
      startAfter: startAfter,
      limit: limit,
    );
  }

  Future<List<FirestoreDocument>> _querySocialDocuments({
    required String collectionPath,
    required String orderField,
    required bool descending,
    required bool publishedOnly,
    required FirestoreDocument? startAfter,
    required int limit,
  }) async {
    final normalized = collectionPath.replaceFirst(RegExp(r'/+$'), '');
    final segments = normalized
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.isEmpty) return const <FirestoreDocument>[];
    final collectionId = segments.removeLast();
    final parentPath = segments.join('/');
    final endpoint = parentPath.isEmpty
        ? '$_documentsBase:runQuery'
        : '$_documentsBase/${_encodedPath(parentPath)}:runQuery';
    final structuredQuery = <String, dynamic>{
      'from': <Map<String, dynamic>>[
        <String, dynamic>{'collectionId': collectionId},
      ],
      if (publishedOnly)
        'where': <String, dynamic>{
          'fieldFilter': <String, dynamic>{
            'field': <String, dynamic>{'fieldPath': 'published'},
            'op': 'EQUAL',
            'value': FirestoreValueCodec.encode(true),
          },
        },
      'orderBy': <Map<String, dynamic>>[
        <String, dynamic>{
          'field': <String, dynamic>{'fieldPath': orderField},
          'direction': descending ? 'DESCENDING' : 'ASCENDING',
        },
        <String, dynamic>{
          'field': <String, dynamic>{'fieldPath': '__name__'},
          'direction': descending ? 'DESCENDING' : 'ASCENDING',
        },
      ],
      if (startAfter != null)
        'startAt': <String, dynamic>{
          'values': <Map<String, dynamic>>[
            FirestoreValueCodec.encode(startAfter.fields[orderField]),
            FirestoreValueCodec.encode(FirestoreReference(startAfter.path)),
          ],
          // StructuredQuery.Cursor.before=false means start after this
          // position, matching Query.startAfter(DocumentSnapshot).
          'before': false,
        },
      'limit': limit.clamp(1, 100),
    };
    try {
      final response = await _dio.post<dynamic>(
        endpoint,
        data: <String, dynamic>{'structuredQuery': structuredQuery},
        options: _publicOptions(),
      );
      return _decodeRunQueryDocuments(response.data);
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  Future<List<FirestoreDocument>> queryCommentsByUserInCollection({
    required String collectionPath,
    required String userId,
    required String idToken,
    int limit = 20,
  }) async {
    final normalized = collectionPath.replaceFirst(RegExp(r'/+$'), '');
    final segments = normalized
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.isEmpty) return const <FirestoreDocument>[];
    final collectionId = segments.removeLast();
    final parentPath = segments.join('/');
    final endpoint = parentPath.isEmpty
        ? '$_documentsBase:runQuery'
        : '$_documentsBase/${_encodedPath(parentPath)}:runQuery';
    try {
      final response = await _dio.post<dynamic>(
        endpoint,
        data: <String, dynamic>{
          'structuredQuery': <String, dynamic>{
            'from': <Map<String, dynamic>>[
              <String, dynamic>{'collectionId': collectionId},
            ],
            'where': <String, dynamic>{
              'fieldFilter': <String, dynamic>{
                'field': <String, dynamic>{'fieldPath': 'user_id'},
                'op': 'EQUAL',
                'value': FirestoreValueCodec.encode(userId),
              },
            },
            'limit': limit.clamp(1, 100),
          },
        },
        options: _options(idToken),
      );
      return _decodeRunQueryDocuments(response.data);
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  /// Mirrors AnimeWitcher's collectionGroup("comments") account query.
  /// Unlike public comment lists, this intentionally does not filter by the
  /// `published` field so the author can also see comments under review.
  Future<List<FirestoreDocument>> queryUserComments({
    required String userId,
    required String idToken,
    String orderField = 'date',
    bool descending = true,
    FirestoreDocument? startAfter,
    int limit = 20,
  }) {
    return queryUserCollectionGroup(
      collectionId: 'comments',
      userId: userId,
      idToken: idToken,
      orderField: orderField,
      descending: descending,
      startAfter: startAfter,
      limit: limit,
    );
  }

  /// APK `UserReviewsActivity`: collectionGroup("reviews") where user_id.
  Future<List<FirestoreDocument>> queryUserReviews({
    required String userId,
    required String idToken,
    String orderField = 'date',
    bool descending = true,
    FirestoreDocument? startAfter,
    int limit = 20,
  }) {
    return queryUserCollectionGroup(
      collectionId: 'reviews',
      userId: userId,
      idToken: idToken,
      orderField: orderField,
      descending: descending,
      startAfter: startAfter,
      limit: limit,
    );
  }

  Future<List<FirestoreDocument>> queryUserCollectionGroup({
    required String collectionId,
    required String userId,
    required String idToken,
    String orderField = 'date',
    bool descending = true,
    FirestoreDocument? startAfter,
    int limit = 20,
  }) => _queryUserCollectionGroup(
    collectionId: collectionId,
    userId: userId,
    idToken: idToken,
    orderField: orderField,
    descending: descending,
    startAfter: startAfter,
    limit: limit,
  );

  // Reuse the exact collection-group index the original profile uses. The
  // first query never retrieves pending comment or review text.
  Future<List<FirestoreDocument>> queryPublicProfileActivityCandidates({
    required String collectionId,
    required String userId,
    required String? idToken,
    String orderField = 'date',
    bool descending = true,
    FirestoreDocument? startAfter,
    required int limit,
  }) {
    // Only the three sort choices implemented by the original app. The
    // sort boundary stays in the metadata projection, not the post body.
    if (orderField != 'date' && !(orderField == 'likes' && descending)) {
      throw ArgumentError.value(orderField, 'orderField');
    }
    return _queryUserCollectionGroup(
      collectionId: collectionId,
      userId: userId,
      idToken: idToken,
      orderField: orderField,
      descending: descending,
      fieldPaths: ['published', 'user_id', orderField],
      startAfter: startAfter,
      limit: limit,
    );
  }

  Map<String, dynamic> _profileCursor(
    FirestoreDocument cursor,
    String orderField,
  ) => <String, dynamic>{
    'values': <Map<String, dynamic>>[
      FirestoreValueCodec.encode(cursor.fields[orderField]),
      FirestoreValueCodec.encode(FirestoreReference(cursor.path)),
    ],
    'before': false,
  };

  Future<List<FirestoreDocument>> _queryUserCollectionGroup({
    required String collectionId,
    required String userId,
    required String? idToken,
    required String orderField,
    required bool descending,
    List<String> fieldPaths = const [],
    FirestoreDocument? startAfter,
    required int limit,
  }) async {
    final direction = descending ? 'DESCENDING' : 'ASCENDING';
    final structuredQuery = <String, dynamic>{
      if (fieldPaths.isNotEmpty)
        'select': <String, dynamic>{
          'fields': [
            for (final field in fieldPaths) {'fieldPath': field},
          ],
        },
      'from': <Map<String, dynamic>>[
        <String, dynamic>{'collectionId': collectionId, 'allDescendants': true},
      ],
      'where': <String, dynamic>{
        'fieldFilter': <String, dynamic>{
          'field': <String, dynamic>{'fieldPath': 'user_id'},
          'op': 'EQUAL',
          'value': FirestoreValueCodec.encode(userId),
        },
      },
      'orderBy': <Map<String, dynamic>>[
        <String, dynamic>{
          'field': <String, dynamic>{'fieldPath': orderField},
          'direction': direction,
        },
        <String, dynamic>{
          'field': <String, dynamic>{'fieldPath': '__name__'},
          'direction': direction,
        },
      ],
      if (startAfter != null) 'startAt': _profileCursor(startAfter, orderField),
      'limit': limit.clamp(1, 100),
    };
    try {
      final response = await _dio.post<dynamic>(
        '$_documentsBase:runQuery',
        data: <String, dynamic>{'structuredQuery': structuredQuery},
        options: idToken == null ? _publicOptions() : _options(idToken),
      );
      return _decodeRunQueryDocuments(response.data);
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  Future<FirestoreDocument?> latestCommentByUser({
    required String userId,
    required String idToken,
  }) async {
    try {
      final response = await _dio.post<dynamic>(
        '$_documentsBase:runQuery',
        data: <String, dynamic>{
          'structuredQuery': <String, dynamic>{
            'from': <Map<String, dynamic>>[
              <String, dynamic>{
                'collectionId': 'comments',
                'allDescendants': true,
              },
            ],
            'where': <String, dynamic>{
              'fieldFilter': <String, dynamic>{
                'field': <String, dynamic>{'fieldPath': 'user_id'},
                'op': 'EQUAL',
                'value': FirestoreValueCodec.encode(userId),
              },
            },
            'orderBy': <Map<String, dynamic>>[
              <String, dynamic>{
                'field': <String, dynamic>{'fieldPath': 'date'},
                'direction': 'DESCENDING',
              },
            ],
            'limit': 1,
          },
        },
        options: _options(idToken),
      );
      final documents = _decodeRunQueryDocuments(response.data);
      return documents.isEmpty ? null : documents.first;
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  Future<FirestoreDocument?> latestReplyByUser({
    required String userId,
    required String idToken,
  }) async {
    try {
      final response = await _dio.post<dynamic>(
        '$_documentsBase:runQuery',
        data: <String, dynamic>{
          'structuredQuery': <String, dynamic>{
            'from': <Map<String, dynamic>>[
              <String, dynamic>{
                'collectionId': 'replies',
                'allDescendants': true,
              },
            ],
            'where': <String, dynamic>{
              'fieldFilter': <String, dynamic>{
                'field': <String, dynamic>{'fieldPath': 'user_id'},
                'op': 'EQUAL',
                'value': FirestoreValueCodec.encode(userId),
              },
            },
            'orderBy': <Map<String, dynamic>>[
              <String, dynamic>{
                'field': <String, dynamic>{'fieldPath': 'date'},
                'direction': 'DESCENDING',
              },
            ],
            'limit': 1,
          },
        },
        options: _options(idToken),
      );
      final documents = _decodeRunQueryDocuments(response.data);
      return documents.isEmpty ? null : documents.first;
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  Future<FirestoreDocument> createDocument(
    String collectionPath,
    Map<String, dynamic> fields,
    String idToken,
  ) {
    final normalized = collectionPath.replaceFirst(RegExp(r'/+$'), '');
    final documentId = randomFirestoreDocumentId();
    return setDocument(
      '$normalized/$documentId',
      fields,
      idToken,
      merge: false,
    );
  }

  Future<FirestoreDocument> setDocument(
    String path,
    Map<String, dynamic> fields,
    String idToken, {
    bool merge = true,
  }) async {
    try {
      final response = await _dio.patch<dynamic>(
        '$_documentsBase/${_encodedPath(path)}',
        queryParameters: merge
            ? <String, dynamic>{
                'updateMask.fieldPaths': fields.keys.toList(growable: false),
              }
            : null,
        data: <String, dynamic>{
          'fields': FirestoreValueCodec.encodeFields(fields),
        },
        options: _options(idToken),
      );
      final document = _decodeDocument(response.data);
      if (document == null) {
        throw const AnimeWitcherAccountException(
          'invalid-firestore-response',
          'The sync server returned an invalid document.',
        );
      }
      return document;
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  /// Updates selected fields and can delete others in the same Firestore PATCH.
  /// A field present in updateMask but omitted from the document is deleted,
  /// which is the REST equivalent of FieldValue.delete().
  Future<void> patchDocument(
    String path,
    Map<String, dynamic> fields,
    String idToken, {
    Set<String> deleteFields = const <String>{},
    bool requireExisting = false,
  }) async {
    final overlap = fields.keys.toSet().intersection(deleteFields);
    if (overlap.isNotEmpty) {
      throw ArgumentError.value(
        overlap,
        'deleteFields',
        'A field cannot be updated and deleted in the same request.',
      );
    }
    final fieldPaths = <String>{...fields.keys, ...deleteFields}.toList()
      ..sort();
    if (fieldPaths.isEmpty) return;
    try {
      await _dio.patch<dynamic>(
        '$_documentsBase/${_encodedPath(path)}',
        queryParameters: <String, dynamic>{
          'updateMask.fieldPaths': fieldPaths,
          if (requireExisting) 'currentDocument.exists': true,
        },
        data: <String, dynamic>{
          'fields': FirestoreValueCodec.encodeFields(
            _nestedFieldsForPaths(fields),
          ),
        },
        options: _options(idToken),
      );
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  /// Firestore REST expects a nested field map even when updateMask uses a
  /// dotted path. Encoding `settings.hide_ecchi_anime` as a literal field
  /// name would update the wrong key (or fail validation).
  Map<String, dynamic> _nestedFieldsForPaths(Map<String, dynamic> fields) {
    final nested = <String, dynamic>{};
    for (final entry in fields.entries) {
      final parts = entry.key
          .split('.')
          .map((part) => part.trim())
          .where((part) => part.isNotEmpty)
          .toList(growable: false);
      if (parts.isEmpty) {
        throw ArgumentError.value(entry.key, 'fields', 'Field path is empty.');
      }
      Map<String, dynamic> cursor = nested;
      for (var index = 0; index < parts.length - 1; index++) {
        final part = parts[index];
        final child = cursor.putIfAbsent(part, () => <String, dynamic>{});
        if (child is! Map<String, dynamic>) {
          throw ArgumentError.value(
            entry.key,
            'fields',
            'Field path conflicts with an existing value.',
          );
        }
        cursor = child;
      }
      final leaf = parts.last;
      if (cursor.containsKey(leaf) && parts.length > 1) {
        throw ArgumentError.value(
          entry.key,
          'fields',
          'A field path cannot be written more than once.',
        );
      }
      cursor[leaf] = entry.value;
    }
    return nested;
  }

  /// Writes ordinary fields and lets Firestore assign authoritative server
  /// timestamps in the same atomic commit. AnimeWitcher relies on
  /// FieldValue.serverTimestamp() for ordering lists and resolving progress
  /// conflicts, so client clock values must not be used for those fields.
  Future<void> setDocumentWithServerTimestamps(
    String path,
    Map<String, dynamic> fields,
    String idToken, {
    required Set<String> serverTimestampFields,
    bool merge = true,
  }) async {
    if (serverTimestampFields.isEmpty) {
      await setDocument(path, fields, idToken, merge: merge);
      return;
    }

    final ordinaryFields = Map<String, dynamic>.from(fields)
      ..removeWhere((key, _) => serverTimestampFields.contains(key));
    if (ordinaryFields.isEmpty && merge) {
      throw ArgumentError.value(
        fields,
        'fields',
        'Transform-only writes must replace the target document.',
      );
    }

    final write = <String, dynamic>{
      'update': <String, dynamic>{
        'name': _documentResource(path),
        'fields': FirestoreValueCodec.encodeFields(ordinaryFields),
      },
      if (merge)
        'updateMask': <String, dynamic>{
          'fieldPaths': ordinaryFields.keys.toList(growable: false),
        },
      'updateTransforms': serverTimestampFields
          .map<Map<String, dynamic>>(
            (field) => <String, dynamic>{
              'fieldPath': field,
              'setToServerValue': 'REQUEST_TIME',
            },
          )
          .toList(growable: false),
    };
    try {
      await _dio.post<dynamic>(
        '$_databaseBase/documents:commit',
        data: <String, dynamic>{
          'writes': <Map<String, dynamic>>[write],
        },
        options: _options(idToken),
      );
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  Future<FirestoreDocument> addDocument(
    String collectionPath,
    Map<String, dynamic> fields,
    String idToken,
  ) async {
    try {
      final response = await _dio.post<dynamic>(
        '$_documentsBase/${_encodedPath(collectionPath)}',
        data: <String, dynamic>{
          'fields': FirestoreValueCodec.encodeFields(fields),
        },
        options: _options(idToken),
      );
      final document = _decodeDocument(response.data);
      if (document == null) {
        throw const AnimeWitcherAccountException(
          'invalid-firestore-response',
          'The sync server returned an invalid document.',
        );
      }
      return document;
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  /// Creates a document with the same atomic server-timestamp behavior as
  /// Firebase's FieldValue.serverTimestamp(). Firestore SDKs generate random
  /// document IDs on the client, so doing that here still matches add().
  Future<FirestoreDocument> createDocumentWithServerTimestamps(
    String collectionPath,
    Map<String, dynamic> fields,
    String idToken, {
    required Set<String> serverTimestampFields,
    String? documentId,
  }) async {
    final id = documentId ?? randomFirestoreDocumentId();
    final path = '${collectionPath.replaceFirst(RegExp(r'/+$'), '')}/$id';
    await setDocumentWithServerTimestamps(
      path,
      fields,
      idToken,
      serverTimestampFields: serverTimestampFields,
      merge: false,
    );
    final document = await getDocument(path, idToken);
    if (document == null) {
      throw const AnimeWitcherAccountException(
        'invalid-firestore-response',
        'The sync server did not return the created document.',
      );
    }
    return document;
  }

  /// Applies Firestore's atomic arrayUnion/arrayRemove equivalent while also
  /// ensuring the watched-document metadata exists. This matches the official
  /// AnimeWitcher client and prevents two devices updating different episodes
  /// at the same time from overwriting each other's arrays.
  Future<void> transformArrayField(
    String path, {
    required String idToken,
    required String field,
    required dynamic value,
    required bool append,
    Map<String, dynamic> baseFields = const <String, dynamic>{},
  }) {
    return transformArrayFieldValues(
      path,
      idToken: idToken,
      field: field,
      values: <dynamic>[value],
      append: append,
      baseFields: baseFields,
    );
  }

  Future<void> transformArrayFieldValues(
    String path, {
    required String idToken,
    required String field,
    required Iterable<dynamic> values,
    required bool append,
    Map<String, dynamic> baseFields = const <String, dynamic>{},
  }) async {
    final encodedValues = values
        .map(FirestoreValueCodec.encode)
        .toList(growable: false);
    if (encodedValues.isEmpty) return;

    final transform = <String, dynamic>{
      'fieldPath': field,
      if (append)
        'appendMissingElements': <String, dynamic>{'values': encodedValues}
      else
        'removeAllFromArray': <String, dynamic>{'values': encodedValues},
    };
    final Map<String, dynamic> write;
    if (baseFields.isEmpty) {
      // A transform-only write is the REST equivalent of
      // DocumentReference.update(field, FieldValue.arrayUnion/arrayRemove).
      // It changes only the requested array field and leaves every other
      // Firestore field untouched.
      write = <String, dynamic>{
        'transform': <String, dynamic>{
          'document': _documentResource(path),
          'fieldTransforms': <Map<String, dynamic>>[transform],
        },
      };
    } else {
      write = <String, dynamic>{
        'update': <String, dynamic>{
          'name': _documentResource(path),
          'fields': FirestoreValueCodec.encodeFields(baseFields),
        },
        'updateMask': <String, dynamic>{
          'fieldPaths': baseFields.keys.toList(growable: false),
        },
        'updateTransforms': <Map<String, dynamic>>[transform],
      };
    }
    try {
      await _dio.post<dynamic>(
        '$_databaseBase/documents:commit',
        data: <String, dynamic>{
          'writes': <Map<String, dynamic>>[write],
        },
        options: _options(idToken),
      );
    } on DioException catch (error) {
      throw _firestoreException(error);
    }
  }

  Future<void> deleteDocument(String path, String idToken) async {
    try {
      await _dio.delete<dynamic>(
        '$_documentsBase/${_encodedPath(path)}',
        options: _options(idToken),
      );
    } on DioException catch (error) {
      if (error.response?.statusCode == 404) return;
      throw _firestoreException(error);
    }
  }

  Options _publicOptions() {
    if (!AnimeWitcherAccountConfig.firestoreConfigured) {
      throw const AnimeWitcherAccountException(
        'not-configured',
        'AnimeWitcher Firestore is not configured.',
      );
    }
    return Options(
      contentType: Headers.jsonContentType,
      listFormat: ListFormat.multi,
    );
  }

  Options _options(String idToken) {
    // Firestore REST authenticates with the Firebase ID token, not the API key.
    if (!AnimeWitcherAccountConfig.firestoreConfigured) {
      throw const AnimeWitcherAccountException(
        'not-configured',
        'AnimeWitcher account services are not configured.',
      );
    }
    return Options(
      contentType: Headers.jsonContentType,
      headers: <String, String>{'Authorization': 'Bearer $idToken'},
      listFormat: ListFormat.multi,
    );
  }

  Future<FirestoreDocument> _hydrateContinueWatchingDocument(
    FirestoreDocument document,
    String idToken,
  ) async {
    final path = document.path;
    const usersPrefix = 'users/';
    if (!path.startsWith(usersPrefix)) return document;
    final userEnd = path.indexOf('/', usersPrefix.length);
    // Equivalent to the original first/third segment and length checks,
    // including empty user/document segments. Most documents are not resume
    // rows; don't split their entire path just to reject that projection.
    if (userEnd < 0 ||
        !path.startsWith('continue_watching/', userEnd + 1)) {
      return document;
    }

    final fields = Map<String, dynamic>.from(document.fields);
    var position = _intValue(fields['position']);
    var duration = _intValue(fields['duration']);
    final progress = _intValue(fields['progress']).clamp(0, 100);
    final userId = path.substring(usersPrefix.length, userEnd);
    final animeId = _optionalString(fields['anime_id']) ?? document.id;
    final episodeId = _optionalString(fields['episode_id']);

    var stopTime = 0;
    if (episodeId != null) {
      final stopDocument = await getDocument(
        'users/$userId/episodes_watched/$animeId/stop_times/$episodeId',
        idToken,
      );
      stopTime = _intValue(stopDocument?.fields['stop_time']);
      if (position <= 0 && stopTime > 0) position = stopTime;
    }

    if (duration <= 0 && position > 0 && progress > 0) {
      final watchedForEstimate = stopTime > 0 ? stopTime + 2000 : position;
      if (progress >= 100) {
        duration = watchedForEstimate;
      } else {
        final minimumDuration = (watchedForEstimate * 100) / (progress + 1);
        final maximumDuration = (watchedForEstimate * 100) / progress;
        duration = ((minimumDuration + maximumDuration) / 2).round();
      }
    }

    if (duration <= 0) {
      duration = await _catalogDurationMillis(animeId, episodeId, idToken);
    }

    if (position <= 0 && duration > 0 && progress > 0) {
      final estimatedProgress = progress >= 100 ? 100.0 : progress + 0.5;
      position = ((duration * estimatedProgress) / 100)
          .round()
          .clamp(0, duration)
          .toInt();
    }

    if (position == _intValue(fields['position']) &&
        duration == _intValue(fields['duration'])) {
      return document;
    }
    fields['position'] = position;
    fields['duration'] = duration;
    return FirestoreDocument(
      id: document.id,
      path: document.path,
      fields: fields,
    );
  }

  Future<int> _catalogDurationMillis(
    String animeId,
    String? episodeId,
    String idToken,
  ) async {
    final cacheKey = '$animeId|${episodeId ?? ''}';
    final cached = _catalogDurationCache[cacheKey];
    if (cached != null) return cached;

    int minutes = 0;
    if (episodeId != null) {
      final episode = await getDocument(
        'anime_list/$animeId/episodes/$episodeId',
        idToken,
      );
      minutes = _durationMinutes(episode?.fields['duration']);
    }
    if (minutes <= 0) {
      final anime = await getDocument('anime_list/$animeId', idToken);
      minutes = _durationMinutes(anime?.fields['duration']);
    }

    final milliseconds = minutes > 0
        ? Duration(minutes: minutes).inMilliseconds
        : 0;
    _catalogDurationCache[cacheKey] = milliseconds;
    return milliseconds;
  }

  int _durationMinutes(dynamic raw) {
    if (raw is num) return raw.round();
    final match = RegExp(r'\d+(?:[.,]\d+)?').firstMatch(raw?.toString() ?? '');
    if (match == null) return 0;
    return double.tryParse(match.group(0)!.replaceAll(',', '.'))?.round() ?? 0;
  }

  List<FirestoreDocument> _decodeRunQueryDocuments(dynamic raw) {
    if (raw is! List) return const <FirestoreDocument>[];
    final output = <FirestoreDocument>[];
    for (final entry in raw) {
      final result = _map(entry);
      final document = _decodeDocument(result['document']);
      if (document != null) output.add(document);
    }
    return output;
  }

  FirestoreDocument? _decodeDocument(dynamic raw) {
    final source = _map(raw);
    final name = _optionalString(source['name']);
    if (name == null) return null;
    const marker = '/documents/';
    final markerIndex = name.indexOf(marker);
    final path = markerIndex < 0
        ? name
        : name.substring(markerIndex + marker.length);
    final lastSlash = path.lastIndexOf('/');
    return FirestoreDocument(
      id: lastSlash < 0 ? path : path.substring(lastSlash + 1),
      path: path,
      fields: FirestoreValueCodec.decodeFields(_map(source['fields'])),
    );
  }
}

String _encodedPath(String path) => path
    .split('/')
    .where((segment) => segment.isNotEmpty)
    .map(Uri.encodeComponent)
    .join('/');

/// A client-generated Firestore document ID, including for writes that also
/// store their own ID as a field in the document.
String randomFirestoreDocumentId() {
  const alphabet =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
  final random = Random.secure();
  return List<String>.generate(
    20,
    (_) => alphabet[random.nextInt(alphabet.length)],
    growable: false,
  ).join();
}

Map<String, dynamic> _map(dynamic raw) {
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) return Map<String, dynamic>.from(raw);
  return <String, dynamic>{};
}

String? _optionalString(dynamic raw) {
  final value = raw?.toString().trim() ?? '';
  return value.isEmpty ? null : value;
}

int _intValue(dynamic raw) {
  if (raw is num) return raw.toInt();
  return int.tryParse(raw?.toString() ?? '') ?? 0;
}

AnimeWitcherAccountException _firestoreException(DioException error) {
  final response = _map(error.response?.data);
  final nested = _map(response['error']);
  final status = (nested['status'] ?? '').toString().toUpperCase();
  final message = (nested['message'] ?? error.message ?? '').toString();
  if (error.response?.statusCode == 401 || status == 'UNAUTHENTICATED') {
    return const AnimeWitcherAccountException(
      'invalid-session',
      'The account session has expired. Please sign in again.',
    );
  }
  if (error.response?.statusCode == 403 || status == 'PERMISSION_DENIED') {
    return const AnimeWitcherAccountException(
      'permission-denied',
      'The AnimeWitcher server rejected this sync operation.',
    );
  }
  return AnimeWitcherAccountException(
    'sync-failed',
    message.isEmpty ? 'Could not synchronize account data.' : message,
  );
}
