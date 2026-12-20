import 'package:flutter/widgets.dart';

import '../domain/entity/multimedia_item.dart';
import 'localized_text.dart';

final _latinTitleLetter = RegExp(r'[A-Za-z]');
const _emptyTitles = {
  '',
  '-',
  '—',
  '?',
  'n/a',
  'null',
  'none',
  'undefined',
  'unknown',
};

/// Alternate English titles supplied by the catalogue or details response.
/// Never use this for IDs, opening a route, or query matching.
String? catalogEnglishTitle(MultimediaItem item) {
  final fields = item.syncData;
  if (fields == null) return null;
  for (final key in const ['awEnglishTitle', 'englishTitle']) {
    final value = fields[key]?.trim();
    if (value == null || _emptyTitles.contains(value.toLowerCase())) continue;
    if (_latinTitleLetter.hasMatch(value) || num.tryParse(value) != null) {
      return value;
    }
  }
  return null;
}

String catalogDisplayTitle(BuildContext context, MultimediaItem item) =>
    appUsesEnglish(context)
    ? catalogEnglishTitle(item) ?? item.title
    : item.title;
