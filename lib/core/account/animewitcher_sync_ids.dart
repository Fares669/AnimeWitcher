import 'dart:convert';

import '../domain/entity/multimedia_item.dart';
import '../utils/safe_uri.dart';
import 'animewitcher_comment_models.dart';

class AnimeWitcherSyncIds {
  const AnimeWitcherSyncIds._();

  static String? _canonicalRawAnimeId(String rawUrl) {
    const prefix = 'https://animewitcher.com/watch/';
    if (rawUrl.length <= prefix.length ||
        rawUrl.length > 250 ||
        !rawUrl.startsWith(prefix)) {
      return null;
    }
    for (var i = prefix.length; i < rawUrl.length; i++) {
      final code = rawUrl.codeUnitAt(i);
      if (!((code >= 48 && code <= 57) ||
          (code >= 65 && code <= 90) ||
          (code >= 97 && code <= 122) ||
          code == 45 ||
          code == 95)) {
        return null;
      }
    }
    return rawUrl.substring(prefix.length);
  }

  static String? animeIdFromUrl(String rawUrl) {
    // On the exact short canonical route these unescaped ASCII characters
    // already are the decoded, trimmed second path segment. Preserve the
    // full original parser for every other URL and legacy/error case.
    final canonicalId = _canonicalRawAnimeId(rawUrl);
    if (canonicalId != null) return canonicalId;
    final uri = safeTryParseUri(rawUrl);
    if (uri == null) return null;
    final host = uri.host.toLowerCase();
    if (host != 'animewitcher.com' && host != 'www.animewitcher.com') {
      return null;
    }
    final segments = uri.pathSegments;
    if (segments.length < 2 || segments.first.toLowerCase() != 'watch') {
      return null;
    }
    // Uri.pathSegments already returns the decoded segment. Decoding again
    // would corrupt a literal sequence such as `%20` into a space.
    final animeId = segments[1].trim();
    return animeId.isEmpty ? null : animeId;
  }

  /// A strictly native catalogue title that can be previewed or edited
  /// directly. Do not turn a third-party URL, feed entry, or nested episode
  /// reference into a native anime document.
  static String? nativePreviewAnimeId(MultimediaItem item) {
    if (!isAnimeWitcherCommentItem(item) ||
        const {'Local', 'Remote'}.contains(item.provider?.trim()) ||
        !const {
          MultimediaContentType.anime,
          MultimediaContentType.series,
          MultimediaContentType.movie,
        }.contains(item.contentType)) {
      return null;
    }
    final uri = Uri.tryParse(item.url);
    if (uri == null ||
        !const {'https', 'http'}.contains(uri.scheme) ||
        !const {'animewitcher.com', 'www.animewitcher.com'}.contains(uri.host) ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    try {
      final parts = uri.pathSegments;
      if (parts.length != 2 || parts.first != 'watch') return null;
      final rawId = parts.last;
      final id = rawId.trim();
      if (id.isEmpty ||
          id == '.' ||
          id == '..' ||
          RegExp(r'[/\\\x00-\x1f\x7f]').hasMatch(rawId)) {
        return null;
      }
      return id;
    } on FormatException {
      return null;
    }
  }

  /// Exact native manga catalog identity. An alternate provider, chapter link,
  /// or conflicting library metadata cannot authorize reads or mutations.
  static String? nativePreviewMangaId(MultimediaItem item) {
    final provider = item.provider?.trim();
    if (item.contentType != MultimediaContentType.manga ||
        (provider != animeWitcherNativeProviderId &&
            provider != 'AnimeWitcher')) {
      return null;
    }
    final uri = Uri.tryParse(item.url);
    if (uri == null ||
        !const {'https', 'http'}.contains(uri.scheme) ||
        !const {'animewitcher.com', 'www.animewitcher.com'}.contains(uri.host) ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        uri.hasQuery ||
        uri.hasFragment) {
      return null;
    }
    try {
      final parts = uri.pathSegments;
      if (parts.length != 2 || parts.first != 'manga') return null;
      final id = parts.last;
      if (id.isEmpty ||
          id != id.trim() ||
          id == '.' ||
          id == '..' ||
          // Each UTF-16 code unit contributes at most three UTF-8 bytes
          // (a surrogate pair contributes four across both units).
          (id.length > 500 && utf8.encode(id).length > 1500) ||
          RegExp(r'[/\\\x00-\x1f\x7f]').hasMatch(id)) {
        return null;
      }
      final syncedId = item.syncData?['mangaId']?.trim();
      if (syncedId != null && syncedId.isNotEmpty && syncedId != id) {
        return null;
      }
      return id;
    } on FormatException {
      return null;
    }
  }

  static String? episodeIdFromUrl(String rawUrl) {
    final value = rawUrl.trim();
    final separator = value.indexOf('|');
    if (separator < 0) return null;
    // Everything after the first delimiter is the ID, including any
    // subsequent literal delimiters. No split/tail lists are needed.
    final encoded = value.substring(separator + 1).trim();
    if (encoded.isEmpty) return null;
    try {
      final decoded = safeDecodeUriComponent(encoded).trim();
      return decoded.isEmpty ? null : decoded;
    } catch (_) {
      return encoded;
    }
  }

  static String mainUrl(String animeId) =>
      'https://animewitcher.com/watch/${safeEncodeUriComponent(animeId)}';

  static String episodeUrl(String animeId, String episodeId) =>
      '${safeEncodeUriComponent(animeId)}|${safeEncodeUriComponent(episodeId)}';
}
