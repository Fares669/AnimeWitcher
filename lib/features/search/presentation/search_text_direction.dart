import 'package:flutter/widgets.dart';

/// Chooses the search field direction from the first strong script character.
///
/// Arabic input is rendered right-to-left and English/Latin input left-to-right.
/// Neutral characters (spaces, punctuation, numbers, emoji) do not force a
/// direction, so an empty/neutral query keeps the surrounding UI direction.
TextDirection searchTextDirection(
  String text, {
  required TextDirection fallback,
}) {
  // All strong ranges below are in the BMP. Surrogates are neutral, so
  // supplementary characters can be skipped without building a rune iterator.
  for (var index = 0; index < text.length; index++) {
    final unit = text.codeUnitAt(index);
    if (_isArabicRune(unit)) return TextDirection.rtl;
    if (_isLatinRune(unit)) return TextDirection.ltr;
  }
  return fallback;
}

bool _isArabicRune(int rune) {
  return (rune >= 0x0600 && rune <= 0x06FF) ||
      (rune >= 0x0750 && rune <= 0x077F) ||
      (rune >= 0x0870 && rune <= 0x089F) ||
      (rune >= 0x08A0 && rune <= 0x08FF) ||
      (rune >= 0xFB50 && rune <= 0xFDFF) ||
      (rune >= 0xFE70 && rune <= 0xFEFF);
}

bool _isLatinRune(int rune) {
  return (rune >= 0x0041 && rune <= 0x005A) ||
      (rune >= 0x0061 && rune <= 0x007A);
}
