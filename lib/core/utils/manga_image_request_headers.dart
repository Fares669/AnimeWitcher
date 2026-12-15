import 'dart:convert';

import 'package:crypto/crypto.dart';

const String mangaImageUserAgent =
    'Mozilla/5.0 (Linux; Android 13; Mobile) '
    'AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/131.0.0.0 Mobile Safari/537.36';

Map<String, String> mangaImageRequestHeaders(Map<String, String> source) {
  final hasUserAgent = source.keys.any(
    (key) => key.toLowerCase() == 'user-agent',
  );
  if (hasUserAgent) return Map<String, String>.of(source);
  return <String, String>{...source, 'User-Agent': mangaImageUserAgent};
}

/// A shared image address can serve different artwork when request headers
/// change. Keep prefetch and visible decode on the same opaque variant key,
/// never putting credential/header text in a cache filename or lookup key.
String? mangaImageCacheKey(String url, Map<String, String> headers) {
  if (headers.isEmpty) return null;
  final names = headers.keys.toList()..sort();
  final identity = jsonEncode([
    url,
    for (final name in names) [name, headers[name]!],
  ]);
  return 'manga-image:${sha256.convert(utf8.encode(identity))}';
}
