import 'package:html_unescape/html_unescape.dart';

import '../../domain/entity/manga.dart';
import '../../domain/entity/multimedia_item.dart';

final _htmlUnescape = HtmlUnescape();

String _text(Object? value, {bool preserveWhitespace = false}) {
  if (value is Map) {
    final map = _map(value);
    for (final key in const <String>['ar', 'arabic', 'en', 'english', 'value']) {
      final nested = map[key];
      final text = nested?.toString() ?? '';
      if (text.trim().isNotEmpty) {
        return preserveWhitespace ? text : text.trim();
      }
    }
    return '';
  }
  final text = value?.toString() ?? '';
  return preserveWhitespace ? text : text.trim();
}

Map<String, Object?> _map(Object? value) {
  if (value is! Map) return const <String, Object?>{};
  return <String, Object?>{
    for (final entry in value.entries) entry.key.toString(): entry.value,
  };
}

List<Object?> _list(Object? value) =>
    value is List ? List<Object?>.from(value) : const <Object?>[];

String _stripHtml(Object? value) {
  final text = _htmlUnescape.convert(_text(value));
  // Check only after decoding entities: they can introduce markup.
  if (!text.contains('<')) return text.trim();
  return text.replaceAll(RegExp(r'<[^>]+>'), '').trim();
}

String _firstText(
  Map<String, Object?> source,
  Iterable<String> keys, {
  bool preserveWhitespace = false,
  Map<String, Object?>? fallback,
}) {
  for (final key in keys) {
    // A present null/blank source alias masks the same key in details, just
    // as the old spread overlay did.
    final raw = fallback != null && !source.containsKey(key)
        ? fallback[key]
        : source[key];
    final value = _text(raw, preserveWhitespace: preserveWhitespace);
    if (value.trim().isNotEmpty) return value;
  }
  return '';
}

String _posterUrl(Map<String, Object?> source) {
  final poster = source['poster'];
  if (poster is Map) {
    final map = _map(poster);
    final nested = _firstText(map, const <String>[
      'large',
      'medium',
      'small',
      'url',
      'uri',
    ]);
    if (nested.isNotEmpty) return nested;
  }
  return _firstText(source, const <String>[
    'image',
    'poster_uri',
    'posterUrl',
    'poster_url',
    'cover_uri',
    'coverUrl',
  ]);
}

int? _year(Map<String, Object?> source, Map<String, Object?> details) {
  final candidates = <Object?>[
    details['year'],
    details['release_year'],
    source['year'],
  ];
  for (final value in candidates) {
    final parsed = int.tryParse(_text(value));
    if (parsed != null && parsed > 0) return parsed;
  }
  return null;
}

ShowStatus _status(Map<String, Object?> source, Map<String, Object?> details) {
  // Preserve the special detailsState overlay, including an explicitly
  // null/blank source key suppressing its nested default.
  final detailsState = source.containsKey('detailsState')
      ? source['detailsState']
      : details['state'] ?? details['status'];
  final preferred = _text(detailsState);
  final value = (preferred.isNotEmpty
          ? preferred
          : _firstText(source, const <String>['statictes', 'status', 'state']))
      .toLowerCase();

  if (value.contains('مكتمل') ||
      value.contains('منتهي') ||
      value.contains('complete') ||
      value.contains('finished')) {
    return ShowStatus.completed;
  }
  if (value.contains('قادم') ||
      value.contains('لم يبدأ') ||
      value.contains('upcoming')) {
    return ShowStatus.upcoming;
  }
  return ShowStatus.ongoing;
}

List<String>? _tags(Map<String, Object?> source) {
  final raw = _list(source['tags']);
  final tags = <String>[];
  for (final value in raw) {
    final tag = _text(value);
    if (tag.isNotEmpty && !tags.contains(tag)) tags.add(tag);
  }
  return tags.isEmpty ? null : tags;
}

String _stableMangaId(Map<String, Object?> source) {
  return _firstText(source, const <String>[
    'objectID',
    'manga_id',
    'mangaId',
    'id',
    'path',
  ]);
}

String? _optional(String value) => value.isEmpty ? null : value;

/// Additional fields from the 1.5.0 manga document. Don't attach the list of
/// alternate titles to every poster in a search result or shelf.
Map<String, String> _mangaReferenceFields(
  Map<String, Object?> source,
  Map<String, Object?> details,
  String title,
) {
  final fields = <String, String>{};
  for (final entry in const {
    'mal_rank': 'awMalRank',
    'aniList_mean': 'awAniListScore',
    'aniList_num_scoring_users': 'awAniListScoringUsers',
    'aniList_rank': 'awAniListRank',
  }.entries) {
    final value = details[entry.key];
    if (value is num || value is String) {
      final text = value.toString().trim();
      if (text.isNotEmpty) fields[entry.value] = text;
    }
  }
  final otherNames = source['other_names'];
  if (otherNames is List<Object?>) {
    // Preserve punctuation (including commas in a title) and server order.
    // One normalized title per line also survives syncData serialization.
    final whitespace = RegExp(r'\s+');
    final seen = {title.replaceAll(whitespace, ' ').trim().toLowerCase()};
    final names = otherNames
        .whereType<String>()
        .map((name) => name.replaceAll(whitespace, ' ').trim())
        .where((name) => name.isNotEmpty && seen.add(name.toLowerCase()))
        .join('\n');
    if (names.isNotEmpty) fields['awOtherNames'] = names;
  }
  return fields;
}

/// Maps the live AnimeWitcher Manga Algolia/Firestore shape.
///
/// Manga remains a [MultimediaItem] at the catalog boundary so existing
/// poster grids can be reused, but chapters are deliberately not represented
/// as [Episode] values.
MultimediaItem mapAnimeWitcherMangaHit(
  Map<String, Object?> source, {
  bool includeReferenceDetails = false,
}) {
  final id = _stableMangaId(source);
  final details = _map(source['details']);
  // The original spread maps had normal string-key equality, even if a
  // caller supplied a custom Map. Normalize once for all overlay reads.
  final overlaySource = _map(source);
  final title = _firstText(
    source,
    const <String>['name', 'manga_name', 'title'],
  ).replaceFirst(RegExp(r'^!\s*'), '');
  final type = _firstText(source, const <String>['type', 'manga_type']);
  final englishTitle = _firstText(
    overlaySource,
    const <String>[
      'english_title',
      'englishTitle',
      'name_english',
      'manga_name_english',
    ],
    fallback: details,
  );
  final mangalekPageUrl = _firstText(source, const <String>[
    'mangalek_page_url',
    'mangalekPageUrl',
  ]);
  final malId = _firstText(source, const <String>['mal_id', 'malId']);
  final anilistId = _firstText(source, const <String>[
    'aniList_id',
    'anilist_id',
    'anilistId',
  ]);
  final rating = _map(source['rating']);
  final year = _year(source, details);
  final state = _firstText(
    overlaySource,
    const <String>['state', 'status', 'statictes'],
    fallback: details,
  );
  final malScore = _firstText(
    details,
    const <String>['mal_mean', 'mal_score'],
  );
  final malScoringUsers = _firstText(
    details,
    const <String>['mal_num_scoring_users', 'mal_scoring_users'],
  );
  final awScore = _firstText(
    rating,
    const <String>['rate', 'score', 'average'],
  );
  final awScoreCount = _firstText(
    rating,
    const <String>['num', 'count', 'votes', 'num_scoring_users'],
  );

  return MultimediaItem(
    title: title,
    url: 'https://animewitcher.com/manga/' + Uri.encodeComponent(id),
    posterUrl: _posterUrl(source),
    description: _optional(
      _stripHtml(source['story'] ?? source['story_ar'] ?? details['story']),
    ),
    contentType: MultimediaContentType.manga,
    provider: 'com.fares669.animewitcher.native',
    year: year,
    status: _status(overlaySource, details),
    tags: _tags(source),
    catalogType: _optional(type),
    syncData: <String, String>{
      if (id.isNotEmpty) 'mangaId': id,
      if (mangalekPageUrl.isNotEmpty) 'mangalekPageUrl': mangalekPageUrl,
      if (malId.isNotEmpty) 'malId': malId,
      if (anilistId.isNotEmpty) 'anilistId': anilistId,
      if (englishTitle.isNotEmpty) 'englishTitle': englishTitle,
      if (type.isNotEmpty) 'awType': type,
      if (year != null) 'awYear': year.toString(),
      if (state.isNotEmpty) 'awState': state,
      if (awScore.isNotEmpty) 'awScore': awScore,
      if (awScoreCount.isNotEmpty) 'awScoreCount': awScoreCount,
      if (malScore.isNotEmpty) 'awMalScore': malScore,
      if (malScoringUsers.isNotEmpty)
        'awMalScoringUsers': malScoringUsers,
      if (includeReferenceDetails)
        ..._mangaReferenceFields(source, details, title),
    },
  );
}

DateTime? _mangaDateTime(Object? raw) {
  if (raw is DateTime) return raw;
  if (raw is num) {
    var value = raw.toInt();
    if (value > 0 && value < 100000000000) value *= 1000;
    return value <= 0 ? null : DateTime.fromMillisecondsSinceEpoch(value);
  }
  final value = _text(raw);
  return value.isEmpty ? null : DateTime.tryParse(value);
}

/// Maps AnimeWitcher's direct `manga_recent` row without opening the Manga
/// details document or scraping its chapter source.
MangaLatestChapter? mapAnimeWitcherRecentMangaHit(
  Map<String, Object?> source,
) {
  final mangaId = _firstText(source, const <String>[
    'manga_id',
    'mangaId',
  ]);
  final chapterId = _firstText(source, const <String>[
    'chapter_id',
    'chapterId',
  ]);
  final chapterName = _firstText(
    source,
    const <String>['chapter_name', 'chapterName'],
    preserveWhitespace: true,
  );
  if (mangaId.isEmpty || chapterId.isEmpty || chapterName.isEmpty) return null;

  final manga = mapAnimeWitcherMangaHit(<String, Object?>{
    ...source,
    'objectID': mangaId,
  });
  if (manga.title.isEmpty) return null;

  final date = source['date'] ?? source['published_at'] ?? source['publishedAt'];
  final seconds = date is Map ? date['_seconds'] : null;
  final timestamp = date is Map
      ? (seconds is String ? int.tryParse(seconds) : seconds)
      : date;
  return MangaLatestChapter(
    manga: manga,
    chapter: MangaChapter(
      id: chapterId,
      mangaId: mangaId,
      url: '',
      name: chapterName,
      number: _chapterNumber(chapterName, chapterId),
      publishedAt: _mangaDateTime(timestamp),
    ),
  );
}

String _attribute(String tag, String name) {
  final pattern = RegExp(
    RegExp.escape(name) + r"""\s*=\s*["']([^"']*)["']""",
    caseSensitive: false,
    dotAll: true,
  );
  return pattern.firstMatch(tag)?.group(1)?.trim() ?? '';
}

double? _chapterNumber(String label, String url) {
  final labelMatch = RegExp(r'\d+(?:[.,]\d+)?').firstMatch(label);
  final raw = labelMatch?.group(0)?.replaceAll(',', '.');
  final fromLabel = raw == null ? null : double.tryParse(raw);
  if (fromLabel != null) return fromLabel;

  final urlMatch = RegExp(
    r'(?:chapter|ch)[-_]?(\d+(?:[-_.]\d+)?)',
    caseSensitive: false,
  ).firstMatch(url);
  final fromUrl = urlMatch?.group(1)?.replaceAll(RegExp(r'[-_]'), '.');
  return fromUrl == null ? null : double.tryParse(fromUrl);
}

DateTime? _publishedAt(String block) {
  final dateBlock = RegExp(
    r"""class\s*=\s*["'][^"']*chapter-release-date[^"']*["'][^>]*>(.*?)<""",
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(block);
  final raw = _stripHtml(dateBlock?.group(1));
  if (raw.isEmpty) return null;
  return DateTime.tryParse(raw);
}

String _chapterId(String url, String name) {
  final uri = Uri.tryParse(url);
  if (uri != null) {
    // Uri already supplies an eagerly decoded path-segment list. Find the
    // last nonempty segment without staging a second filtered list.
    final segments = uri.pathSegments;
    for (var index = segments.length - 1; index >= 0; index--) {
      final segment = segments[index];
      if (segment.isNotEmpty) return segment;
    }
  }
  return Uri.encodeComponent(name);
}

/// Parses MangaLek/Mangalik chapter rows referenced by AnimeWitcher.
///
/// The parser intentionally keys off `wp-manga-chapter` instead of every
/// anchor so unrelated navigation links never become chapters.
List<MangaChapter> parseMangaLekChapters({
  required String html,
  required String mangaId,
  required String documentUrl,
}) {
  final base = Uri.tryParse(documentUrl);
  if (base == null) return const <MangaChapter>[];

  final rows = RegExp(
    r"""<li\b[^>]*class\s*=\s*["'][^"']*wp-manga-chapter[^"']*["'][^>]*>(.*?)</li>""",
    caseSensitive: false,
    dotAll: true,
  ).allMatches(html);

  final chapters = <MangaChapter>[];
  final seen = <String>{};
  for (final row in rows) {
    final block = row.group(1) ?? '';
    final anchor = RegExp(
      r'<a\b([^>]*)>(.*?)</a>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(block);
    if (anchor == null) continue;

    final href = _attribute(anchor.group(1) ?? '', 'href');
    if (href.isEmpty) continue;
    final url = base.resolve(href).toString();
    if (!seen.add(url)) continue;

    final name = _stripHtml(anchor.group(2));
    if (name.isEmpty) continue;
    chapters.add(
      MangaChapter(
        id: _chapterId(url, name),
        mangaId: mangaId,
        url: url,
        name: name,
        number: _chapterNumber(name, url),
        publishedAt: _publishedAt(block),
      ),
    );
  }
  return chapters;
}

double? _archiveChapterNumber(String label, String url, String slug) {
  // The last Arabic chapter match wins. Consume the same ordered matcher
  // fully, but retain only that final match.
  RegExpMatch? lastArabic;
  for (final match in RegExp(
    r'الفصل\s*(\d+(?:[.,]\d+)?)',
    caseSensitive: false,
  ).allMatches(label)) {
    lastArabic = match;
  }
  if (lastArabic != null) {
    return double.tryParse(lastArabic.group(1)!.replaceAll(',', '.'));
  }

  final translated = RegExp(
    r'(\d+(?:[.,]\d+)?)\s*(?:مترجم|translated)?\s*$',
    caseSensitive: false,
  ).firstMatch(label.trim());
  if (translated != null) {
    return double.tryParse(translated.group(1)!.replaceAll(',', '.'));
  }

  final uri = Uri.tryParse(url);
  final segment = uri == null || uri.pathSegments.isEmpty
      ? ''
      : uri.pathSegments.last.toLowerCase();
  final normalizedSlug = slug.toLowerCase();
  final prefix = normalizedSlug + '-';
  final tail = segment.startsWith(prefix)
      ? segment.substring(prefix.length)
      : segment;
  final fromUrl = RegExp(r'(\d+(?:[._-]\d+)?)').firstMatch(tail);
  final raw = (fromUrl?.group(1) ?? '').replaceAll(RegExp(r'[._-]'), '.');
  return raw.isEmpty ? null : double.tryParse(raw);
}

String _archiveSlug(Uri uri) {
  final segments = uri.pathSegments
      .where((segment) => segment.trim().isNotEmpty)
      .toList();
  if (segments.isEmpty) return '';
  for (var index = segments.length - 1; index >= 0; index--) {
    final segment = segments[index].trim();
    if (segment.isEmpty ||
        segment == 'manga' ||
        segment == 'tag' ||
        segment == 'category' ||
        segment == 'page' ||
        RegExp(r'^\d+$').hasMatch(segment)) {
      continue;
    }
    return segment.toLowerCase();
  }
  return '';
}

/// Parses the current MangaLek WordPress archive shape.
///
/// AnimeWitcher can still contain historical MangaLek pointers, while the
/// current public site exposes each series through tag/category archives whose
/// chapter posts live at the site root. Restricting links to the series slug
/// keeps navigation, related posts and pagination out of the chapter list.
/// By default, return this archive page in descending chapter order. The
/// native multi-page loader can retain encounter order before its final sort.
List<MangaChapter> parseMangaLekArchiveChapters({
  required String html,
  required String mangaId,
  required String documentUrl,
  bool sortDescending = true,
}) {
  final base = Uri.tryParse(documentUrl);
  if (base == null) return const <MangaChapter>[];
  final slug = _archiveSlug(base);
  if (slug.isEmpty) return const <MangaChapter>[];

  final expectedPrefix = '/' + slug + '-';
  final chapters = <MangaChapter>[];
  final seenNumbers = <String>{};
  final anchors = RegExp(
    r'<a\b([^>]*)>(.*?)</a>',
    caseSensitive: false,
    dotAll: true,
  ).allMatches(html);

  for (final anchor in anchors) {
    final href = _attribute(anchor.group(1) ?? '', 'href');
    if (href.isEmpty) continue;
    final target = base.resolve(_htmlUnescape.convert(href));
    if (target.host.isNotEmpty && target.host != base.host) continue;
    if (!target.path.toLowerCase().startsWith(expectedPrefix)) continue;

    final label = _stripHtml(anchor.group(2));
    if (label.isEmpty) continue;
    final number = _archiveChapterNumber(label, target.toString(), slug);
    if (number == null) continue;

    final numberKey = number.toString();
    if (!seenNumbers.add(numberKey)) continue;
    chapters.add(
      MangaChapter(
        id: _chapterId(target.toString(), label),
        mangaId: mangaId,
        url: target.toString(),
        name: label,
        number: number,
      ),
    );
  }

  if (sortDescending) {
    chapters.sort((a, b) => (b.number ?? -1).compareTo(a.number ?? -1));
  }
  return chapters;
}

String? parseMangaLekArchiveNextPage({
  required String html,
  required String documentUrl,
}) {
  final base = Uri.tryParse(documentUrl);
  if (base == null) return null;

  for (final anchor in RegExp(
    r'<a\b([^>]*)>(.*?)</a>',
    caseSensitive: false,
    dotAll: true,
  ).allMatches(html)) {
    final attrs = anchor.group(1) ?? '';
    // A matching class substring or rel token necessarily contains this
    // literal after lowercasing. Keep every positive on the original parser
    // (including legacy attribute suffixes and non-decoded attribute values).
    if (!attrs.toLowerCase().contains('next')) continue;
    final cssClass = _attribute(attrs, 'class').toLowerCase();
    final rel = _attribute(attrs, 'rel').toLowerCase();
    final isNext =
        rel.split(RegExp(r'\s+')).contains('next') ||
        (cssClass.contains('next') && cssClass.contains('page-numbers'));
    if (!isNext) continue;

    final href = _attribute(attrs, 'href');
    if (href.isEmpty) continue;
    final target = base.resolve(_htmlUnescape.convert(href));
    if (target.host.isNotEmpty && target.host != base.host) continue;
    return target.toString();
  }
  return null;
}

/// Parses reader page images from both the legacy Madara page-break shape and
/// the current MangaLek WordPress article shape.
///
/// Page-specific headers stay attached to each page because many image CDNs
/// validate the chapter referer.
List<MangaPage> parseMangaLekPages({
  required String html,
  required String chapterUrl,
}) {
  final base = Uri.tryParse(chapterUrl);
  if (base == null) return const <MangaPage>[];

  final pages = <MangaPage>[];
  final seen = <String>{};

  void addImage(String attrs) {
    // These fixed attribute probes read only a String. The first nonempty
    // alias wins even when later filtering rejects that URL.
    var rawUrl = _attribute(attrs, 'data-src');
    if (rawUrl.isEmpty) rawUrl = _attribute(attrs, 'data-lazy-src');
    if (rawUrl.isEmpty) rawUrl = _attribute(attrs, 'src');
    if (rawUrl.isEmpty || rawUrl.startsWith('data:')) return;

    final imageUrl = base.resolve(
      _htmlUnescape.convert(rawUrl.trim()),
    ).toString();
    final lower = imageUrl.toLowerCase();
    if (lower.endsWith('.svg') ||
        lower.contains('/avatar') ||
        lower.contains('gravatar') ||
        lower.contains('/logo') ||
        lower.contains('emoji')) {
      return;
    }
    if (!seen.add(imageUrl)) return;

    pages.add(
      MangaPage(
        index: pages.length,
        imageUrl: imageUrl,
        headers: <String, String>{'Referer': chapterUrl},
      ),
    );
  }

  final blocks = RegExp(
    r"""<div\b[^>]*class\s*=\s*["'][^"']*page-break[^"']*["'][^>]*>(.*?)</div>""",
    caseSensitive: false,
    dotAll: true,
  ).allMatches(html);

  for (final block in blocks) {
    final image = RegExp(
      r'<img\b([^>]*)>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(block.group(1) ?? '');
    if (image != null) addImage(image.group(1) ?? '');
  }
  if (pages.isNotEmpty) return pages;

  final contentStart = RegExp(
    r"""<(?:div|main|section)\b[^>]*class\s*=\s*["'][^"']*(?:entry-content|post-content|td-post-content)[^"']*["'][^>]*>""",
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(html);
  if (contentStart == null) return pages;

  final articleEnd = html.indexOf('</article>', contentStart.end);
  final footerStart = html.indexOf('<footer', contentStart.end);
  var end = html.length;
  if (articleEnd >= 0 && articleEnd < end) end = articleEnd;
  if (footerStart >= 0 && footerStart < end) end = footerStart;
  final content = html.substring(contentStart.end, end);

  for (final image in RegExp(
    r'<img\b([^>]*)>',
    caseSensitive: false,
    dotAll: true,
  ).allMatches(content)) {
    addImage(image.group(1) ?? '');
  }

  return pages;
}
