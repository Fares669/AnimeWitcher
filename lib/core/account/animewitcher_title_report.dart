import 'dart:convert';

import 'package:flutter/widgets.dart' show StringCharacters;

import '../domain/entity/multimedia_item.dart';
import '../utils/safe_uri.dart';
import 'animewitcher_comment_models.dart';

/// Only a native catalog page can be the parent of a title problem report.
class AnimeWitcherTitleReportTarget {
  const AnimeWitcherTitleReportTarget._(this.catalogId, this.isManga);

  final String catalogId;
  final bool isManga;

  String get collection =>
      '${isManga ? 'manga_list' : 'anime_list'}/$catalogId/reports';
  String get catalogIdField => isManga ? 'manga_id' : 'anime_id';

  static AnimeWitcherTitleReportTarget? fromItem(MultimediaItem item) {
    if (!isAnimeWitcherAccountItem(item)) return null;
    final uri = safeTryParseUri(item.url);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        (uri.host != 'animewitcher.com' &&
            uri.host != 'www.animewitcher.com')) {
      return null;
    }
    final isManga = item.contentType == MultimediaContentType.manga;
    try {
      final parts = uri.pathSegments;
      if (!(parts.length == 2 || (parts.length == 3 && parts.last.isEmpty)) ||
          parts.first != (isManga ? 'manga' : 'watch')) {
        return null;
      }
      final id = parts[1].trim();
      if (id.isEmpty ||
          id.contains('/') ||
          id == '.' ||
          id == '..' ||
          (id.length >= 4 && id.startsWith('__') && id.endsWith('__')) ||
          (id.length > 500 && utf8.encode(id).length > 1500)) {
        return null;
      }
      return AnimeWitcherTitleReportTarget._(id, isManga);
    } on FormatException {
      return null;
    } on ArgumentError {
      // A URI with invalid encoded UTF-8 has no usable document ID.
      return null;
    }
  }
}

const animeWitcherReportProblemLimit = 2000;

String? animeWitcherReportProblemError(String raw) {
  final problem = raw.trim();
  if (problem.isEmpty) return 'اكتب وصفًا للمشكلة قبل الإرسال.';
  if (problem.characters.length > animeWitcherReportProblemLimit) {
    return 'اختصر الوصف إلى $animeWitcherReportProblemLimit حرف أو أقل.';
  }
  return null;
}
