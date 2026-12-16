import 'package:flutter/material.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/utils/digit_normalization.dart';
import '../../../core/utils/localized_text.dart';
import 'widgets/details_ratings_row.dart';
import 'widgets/premium_details_widgets.dart';

const String kAdultContentWarningTitle = 'محتوى للبالغين';
const String kAdultContentWarningText =
    'قد يتضمن هذا العمل عنفًا شديدًا أو مشاهد دموية أو محتوى جنسيًا أو ألفاظًا نابية.';

/// APK `details.age` value that shows the warning.
const String kAdultContentWarningAge = '+17';

/// APK Arabic genre token that shows the warning.
const String kAdultContentWarningGenre = 'ايتشي';

const Key kAdultContentWarningKey = Key('ecchi-warning');

/// True when the official APK would show `snippet_ecchi_warning`.
///
/// Conditions are OR, not AND:
/// 1. [tags] contains the Arabic genre `ايتشي` (joined tag strings are split)
/// 2. `details.age` equals `+17` ([MultimediaItem.contentRating] / `awAge`)
///
/// The hide-ecchi account setting is intentionally ignored: the APK only uses
/// it to omit titles from lists, never to hide this banner.
bool shouldShowAdultContentWarning(MultimediaItem item) {
  return _ageIsPlus17(item) ||
      containsArabicEcchiGenre(item.tags ?? const <String>[]);
}

bool containsArabicEcchiGenre(Iterable<String> tags) {
  for (final tag in tags) {
    for (final part in tag.split(RegExp(r'[,،|/]+'))) {
      if (_normalizeArabicGenre(part) == kAdultContentWarningGenre) {
        return true;
      }
    }
  }
  return false;
}

bool _ageIsPlus17(MultimediaItem item) {
  for (final raw in <String?>[item.syncData?['awAge'], item.contentRating]) {
    if (raw == null) continue;
    final age = normalizeLocalizedDigits(raw)
        .replaceAll(_directionalMarks, '')
        .trim();
    if (age == kAdultContentWarningAge) return true;
  }
  return false;
}

final _directionalMarks = RegExp(
  r'[\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]',
);

String _normalizeArabicGenre(String value) {
  return value
      .trim()
      .replaceAll(RegExp(r'[\u0640\u064B-\u065F\u0670]'), '')
      .replaceAll('إ', 'ا')
      .replaceAll('أ', 'ا')
      .replaceAll('آ', 'ا')
      .replaceAll('ى', 'ي')
      .replaceAll(RegExp(r'[\s_-]+'), '');
}

/// A subtle warning surface, with a clear title separate from the details.
class AdultContentWarningBanner extends StatelessWidget {
  const AdultContentWarningBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ink = colors.error;
    final fill = Color.alphaBlend(
      ink.withValues(alpha: colors.brightness == Brightness.dark ? .13 : .08),
      colors.surface,
    );
    final title = appText(
      context,
      english: 'Mature content',
      arabic: kAdultContentWarningTitle,
    );
    final body = appText(
      context,
      english: 'This title may contain graphic violence, gore, sexual content, or strong language.',
      arabic: kAdultContentWarningText,
    );
    return Card(
      key: kAdultContentWarningKey,
      color: fill,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ExcludeSemantics(
                  child: Icon(
                    Icons.warning_amber_rounded,
                    color: ink,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: ink,
                        height: 1.4,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              body,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurface,
                height: 1.55,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Countdown, adult warning, ratings row, then the story card.
///
/// Pass [showCountdown] false on desktop, where the countdown already lives
/// in the hero. The warning and ratings still sit immediately above
/// [storyCard].
class DetailsCountdownAndStory extends StatelessWidget {
  const DetailsCountdownAndStory({
    super.key,
    required this.item,
    required this.storyCard,
    this.showCountdown = true,
    this.showRatings = true,
    this.showRatingsSummary = true,
  });

  final MultimediaItem item;
  final Widget storyCard;
  final bool showCountdown;
  final bool showRatings;
  final bool showRatingsSummary;

  @override
  Widget build(BuildContext context) {
    final showNext = showCountdown && item.nextAiring != null;
    final showWarning = shouldShowAdultContentWarning(item);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showNext) ...[
          NextAiringWidget(nextAiring: item.nextAiring!),
          const SizedBox(height: 8),
        ],
        if (showWarning) ...[
          const AdultContentWarningBanner(),
          const SizedBox(height: 8),
        ],
        if (showRatings) ...[
          DetailsRatingsRow(item: item, showSummary: showRatingsSummary),
          const SizedBox(height: 8),
        ],
        storyCard,
      ],
    );
  }
}
