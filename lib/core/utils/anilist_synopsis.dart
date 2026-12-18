import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import '../account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;
import '../domain/entity/multimedia_item.dart';

typedef AniListSynopsisLookup = ({
  int? aniListId,
  int? malId,
  int? releaseYear,
  String? format,
});

final _decimalId = RegExp(r'^\d{1,10}$');

int? _graphQlId(Object? raw) {
  if (raw is int) return raw > 0 && raw <= 2147483647 ? raw : null;
  final text = raw is String ? raw.trim() : '';
  return _decimalId.hasMatch(text) ? _graphQlId(int.tryParse(text)) : null;
}

/// Use only explicit IDs on the resolved catalogue record. Artwork lookups can
/// use a name, but a different season's synopsis must never be shown.
AniListSynopsisLookup? aniListSynopsisLookup(MultimediaItem item) {
  if (item.contentType != MultimediaContentType.anime &&
      item.contentType != MultimediaContentType.series &&
      item.contentType != MultimediaContentType.movie) {
    return null;
  }
  if (item.provider?.trim() != animeWitcherNativeProviderId) return null;
  final ids = item.nativeCatalogueIds;
  if (ids == null || ids.hasAmbiguousIds) return null;
  final aniListId = _graphQlId(ids.aniListId);
  final malId = _graphQlId(ids.malId);
  if (aniListId == null && malId == null) return null;

  final format = switch (item.catalogType?.trim().toUpperCase()) {
    'MOVIE' || 'فيلم' || 'فيلم (MOVIE)' => 'MOVIE',
    'TV' || 'مسلسل' || 'مسلسل (TV)' => 'TV',
    'TV_SHORT' => 'TV_SHORT',
    'OVA' || 'اوفا' || 'أوفا' || 'أوفا (OVA)' => 'OVA',
    'ONA' || 'اونا' || 'أونا' || 'أونا (ONA)' => 'ONA',
    'SPECIAL' || 'خاصة' || 'حلقة خاصة (SPECIAL)' => 'SPECIAL',
    'TV_SPECIAL' || 'حلقة تلفزيونية خاصة' => 'TV_SPECIAL',
    'MUSIC' => 'MUSIC',
    _ => null,
  };
  return (
    aniListId: aniListId,
    malId: malId,
    releaseYear: item.year,
    format: format,
  );
}

String? anilistSynopsisFromGraphQl(
  Object? payload,
  AniListSynopsisLookup lookup,
) {
  if (payload is! Map) return null;
  final errors = payload['errors'];
  if (errors != null && (errors is! List || errors.isNotEmpty)) return null;
  final data = payload['data'];
  final media = data is Map ? data['Media'] : null;
  if (media is! Map || media['type'] != 'ANIME') return null;
  final aniListId = _graphQlId(media['id']);
  if (aniListId == null ||
      (lookup.aniListId != null && lookup.aniListId != aniListId) ||
      (lookup.malId != null && lookup.malId != _graphQlId(media['idMal']))) {
    return null;
  }

  final startDate = media['startDate'];
  final year =
      (startDate is Map ? startDate['year'] : null) ?? media['seasonYear'];
  if (lookup.releaseYear case final int expected when expected > 0) {
    if (year is int && year > 0 && year != expected) return null;
  }

  final format = media['format'];
  final expectedFormat = lookup.format;
  if (expectedFormat != null &&
      format is String &&
      format != expectedFormat &&
      !(expectedFormat == 'TV' && format == 'TV_SHORT')) {
    return null;
  }

  final description = media['description'];
  return description is String ? _plainEnglishSynopsis(description) : null;
}

final _nonLineSpace = RegExp(r'[^\S\n]+');
final _blankLines = RegExp(r'\n{3,}');
final _unparsedMarkup = RegExp(r'<\s*/?\s*[a-z][^<>]*>', caseSensitive: false);
final _embeddedUrl = RegExp(r'https?://[^\s<>]+', caseSensitive: false);
final _letters = RegExp(r'\p{L}', unicode: true);
final _latinLetters = RegExp(r'\p{Script=Latin}', unicode: true);

const _ignored = {
  'audio',
  'button',
  'canvas',
  'embed',
  'iframe',
  'img',
  'input',
  'math',
  'noscript',
  'object',
  'picture',
  'script',
  'style',
  'svg',
  'template',
  'video',
};
const _paragraphs = {'blockquote', 'div', 'li', 'p'};

String? _plainEnglishSynopsis(String source) {
  if (source.isEmpty || source.length > 16384) return null;
  final output = StringBuffer();

  void append(dom.Node node, int depth) {
    if (depth > 64) return;
    if (node is dom.Text) {
      output.write(node.data);
      return;
    }
    if (node is! dom.Element) return;
    final tag = node.localName;
    if (_ignored.contains(tag)) return;
    if (tag == 'br') {
      output.writeln();
      return;
    }
    final paragraph = _paragraphs.contains(tag);
    if (paragraph) output.write('\n\n');
    for (final child in node.nodes) {
      append(child, depth + 1);
    }
    if (paragraph) output.write('\n\n');
  }

  for (final node in html.parseFragment(source).nodes) {
    append(node, 0);
  }
  final cleaned = output
      .toString()
      .replaceAll(_embeddedUrl, '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n')
      .map((line) => line.replaceAll(_nonLineSpace, ' ').trim())
      .join('\n')
      .replaceAll(_blankLines, '\n\n')
      .trim();
  if (cleaned.isEmpty || _unparsedMarkup.hasMatch(cleaned)) return null;

  const placeholders = {
    'n a',
    'none',
    'null',
    'tba',
    'tbd',
    'not available',
    'no synopsis',
    'no synopsis available',
    'no description',
    'no description available',
    'no synopsis has been added',
  };
  final normalized = cleaned
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z]+'), ' ')
      .trim();
  if (placeholders.contains(normalized)) return null;

  // AniList has no synopsis-language field. Exclude clearly different-script
  // responses without requiring a dictionary, minimum length, or word count.
  final latin = _latinLetters.allMatches(cleaned).length;
  return latin > 0 && latin * 2 >= _letters.allMatches(cleaned).length
      ? cleaned
      : null;
}
