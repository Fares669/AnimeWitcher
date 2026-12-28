import 'package:dio/dio.dart';

/// Recognizes only the new masked native Details seed request. Existing
/// search tests must continue treating every other unexpected API as a failure.
List<String>? nativeDetailsSeedDocuments(RequestOptions request) {
  if (request.uri.host != 'firestore.googleapis.com' ||
      !request.uri.path.endsWith('/documents:batchGet') ||
      request.method != 'POST') {
    return null;
  }
  final payload = request.data;
  if (payload is! Map) return null;
  final mask = payload['mask'];
  if (mask is! Map || mask['fieldPaths'] is! List) return null;
  final rawFields = mask['fieldPaths'] as List;
  if (rawFields.any((value) => value is! String)) return null;
  final fields = List<String>.from(rawFields);
  if (!fields.toSet().containsAll([
    'name', 'poster', 'cover_uri', 'story', 'details.story',
  ]) || fields.any(const {
    'details', 'rating', 'characters', 'episodes', 'images', 'trailers',
    'relations',
  }.contains)) {
    return null;
  }
  final rawDocuments = payload['documents'];
  if (rawDocuments is! List || rawDocuments.any((value) => value is! String)) {
    return null;
  }
  final documents = List<String>.from(rawDocuments);
  if (documents.isEmpty ||
      documents.length > 30 ||
      documents.toSet().length != documents.length ||
      documents.any(
        (document) => !RegExp(
          r'^projects/[^/]+/databases/\(default\)/documents/anime_list/[^/]+$',
        ).hasMatch(document),
      )) {
    return null;
  }
  return documents;
}

List<Map<String, String>> missingNativeDetailsSeeds(List<String> documents) => [
  for (final document in documents) {'missing': document},
];
