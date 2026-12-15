import 'package:flutter/widgets.dart';

final _firstLetter = RegExp(r'\p{Letter}|[\u061c\u200e\u200f]', unicode: true);
final _rtlLetter = RegExp(
  r'\p{Script=Arabic}|\p{Script=Hebrew}|\p{Script=Syriac}|'
  r'\p{Script=Thaana}|\p{Script=Nko}|\p{Script=Adlam}|'
  r'\p{Script=Mandaic}|\p{Script=Samaritan}|[\u061c\u200f]',
  unicode: true,
);

/// Chooses the direction of a catalog title or query from its first letter
/// (or an explicit direction mark). Numbers, punctuation and combining marks
/// are neutral, including their Arabic forms.
TextDirection catalogTextDirection(
  String text, {
  required TextDirection fallback,
}) {
  final first = _firstLetter.firstMatch(text)?.group(0);
  if (first == null) return fallback;
  return _rtlLetter.hasMatch(first) ? TextDirection.rtl : TextDirection.ltr;
}
