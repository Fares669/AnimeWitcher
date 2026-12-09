import 'package:flutter/widgets.dart';

import 'package:animewitcher/core/utils/localized_text.dart';

import '../data/adaptive_line_source.dart';

String adaptiveLineTitle(BuildContext context) => appText(
  context,
  english: 'Adaptive line darkening',
  arabic: 'تدكين الخطوط التكيفي',
);

extension AdaptiveLineLabel on AdaptiveLines {
  String label(BuildContext context) => switch (this) {
    AdaptiveLines.off => appText(context, english: 'Off', arabic: 'بدون'),
    AdaptiveLines.light => appText(context, english: 'Light', arabic: 'خفيف'),
    AdaptiveLines.medium => appText(
      context,
      english: 'Medium',
      arabic: 'متوسط',
    ),
    AdaptiveLines.strong => appText(context, english: 'Strong', arabic: 'قوي'),
    AdaptiveLines.veryStrong => appText(
      context,
      english: 'Very strong',
      arabic: 'قوي جدًا',
    ),
  };
}
