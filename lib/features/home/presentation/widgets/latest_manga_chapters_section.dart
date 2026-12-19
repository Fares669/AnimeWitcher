import 'package:flutter/material.dart';
import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:animewitcher/core/utils/catalog_title.dart';

import '../../../../core/domain/entity/manga.dart';
import '../../../../core/utils/image_fallbacks.dart';
import '../../../../core/utils/relative_time.dart';
import '../../../../shared/widgets/multimedia_card.dart';
import 'home_poster_rail_layout.dart';
import 'home_section_header.dart';
import 'home_shelf_rail.dart';

/// Keep the relative month/year captions on older entries and use the same
/// Arabic grammar as the anime catalogue for recent releases.
String mangaChapterReleaseTime(
  DateTime? publishedAt, {
  bool english = false,
  DateTime? now,
}) {
  if (publishedAt == null) return '';
  final reference = now ?? DateTime.now();
  final elapsed = reference.difference(publishedAt);
  if (english) {
    if (elapsed.inMinutes < 1) return 'Just now';
    final (amount, unit) = elapsed.inHours < 1
        ? (elapsed.inMinutes, 'minute')
        : elapsed.inDays < 1
        ? (elapsed.inHours, 'hour')
        : elapsed.inDays < 30
        ? (elapsed.inDays, 'day')
        : elapsed.inDays < 360
        ? (elapsed.inDays ~/ 30, 'month')
        : (elapsed.inDays ~/ 360, 'year');
    return '$amount $unit${amount == 1 ? '' : 's'} ago';
  }
  if (elapsed.inMinutes < 1) return 'منذ لحظات';
  if (elapsed.inDays < 30) {
    return formatArabicRelativeTime(publishedAt, now: reference);
  }

  final months = elapsed.inDays ~/ 30;
  if (months < 12) {
    return switch (months) {
      1 => 'منذ شهر',
      2 => 'منذ شهرين',
      <= 10 => 'منذ $months أشهر',
      _ => 'منذ $months شهر',
    };
  }
  final years = months ~/ 12;
  return switch (years) {
    1 => 'منذ سنة',
    2 => 'منذ سنتين',
    <= 10 => 'منذ $years سنوات',
    _ => 'منذ $years سنة',
  };
}

final _numberedBadge = RegExp(r'\p{Nd}', unicode: true);
final _genericArabicChapter = RegExp(
  r'^(?:ال)?فصل\s+(\p{Nd}+(?:[.,٫]\p{Nd}+)?)$',
  unicode: true,
);

String _chapterBadge(BuildContext context, MangaChapter chapter) {
  final number = chapter.number;
  final name = chapter.name.trim();
  if (number == null || !number.isFinite || number < 0) {
    return name.isEmpty
        ? appText(context, english: 'Chapter', arabic: 'الفصل')
        : chapter.name;
  }
  if (_numberedBadge.hasMatch(name)) {
    if (appUsesEnglish(context) && _genericArabicChapter.hasMatch(name)) {
      final shown = number == number.truncateToDouble()
          ? '${number.toInt()}'
          : '$number';
      return 'Chapter $shown';
    }
    return chapter.name;
  }
  final shown = number == number.truncateToDouble()
      ? '${number.toInt()}'
      : '$number';
  final label = appText(
    context,
    english: 'Chapter $shown',
    arabic: 'الفصل $shown',
  );
  return name.isEmpty || name == 'الفصل' ? label : '$label · $name';
}

/// A new chapter's card: the manga's poster with the chapter on it and how
/// long ago it came out under the title. The rail and the full page share it.
class LatestMangaChapterCard extends StatelessWidget {
  const LatestMangaChapterCard({
    super.key,
    required this.entry,
    required this.heroTag,
    required this.onTap,
  });

  final MangaLatestChapter entry;
  final String heroTag;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final manga = entry.manga;
    return MultimediaCard(
      imageUrl: AppImageFallbacks.poster(manga.posterUrl),
      title: catalogDisplayTitle(context, manga),
      episodeBadge: _chapterBadge(context, entry.chapter),
      subtitle: mangaChapterReleaseTime(
        entry.chapter.publishedAt,
        english: appUsesEnglish(context),
      ),
      heroTag: heroTag,
      lookupTitle: manga.artworkLookupTitle,
      malId: manga.artworkLookupMalId,
      manga: true,
      onTap: onTap,
    );
  }
}

class LatestMangaChaptersSection extends StatelessWidget {
  const LatestMangaChaptersSection({
    super.key,
    required this.title,
    required this.items,
    required this.onTap,
    this.onViewAll,
  });

  final String title;
  final List<MangaLatestChapter> items;
  final ValueChanged<MangaLatestChapter> onTap;

  /// Opens every new chapter; the header shows "عرض الكل" when given.
  final VoidCallback? onViewAll;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();

    final (:cardWidth, :listHeight, :spacing, :horizontalPadding) =
        homePosterRailLayout(context, isPortrait: true);
    final cardTextDirection = Directionality.of(context);

    // Keep the entire shelf aligned with the surrounding episode and catalogue
    // shelves, while letting each card read in the app's selected language.
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HomeSectionHeader(
            title: title,
            action: onViewAll == null
                ? null
                : HomeViewAllButton(onTap: onViewAll!, section: title),
          ),
          SizedBox(
            height: listHeight,
            child: HomeShelfRail<MangaLatestChapter>(
              items: items,
              identity: (entry) => (
                entry.manga.provider,
                entry.manga.url,
                entry.chapter.id,
                entry.chapter.url,
              ),
              stride: cardWidth + spacing,
              gap: spacing,
              clipBehavior: Clip.none,
              inset: horizontalPadding,
              itemBuilder: (_, index) {
                final entry = items[index];
                return Padding(
                  key: ValueKey('latest-manga-rail-$index'),
                  padding: EdgeInsetsDirectional.only(end: spacing),
                  child: Directionality(
                    textDirection: cardTextDirection,
                    child: LatestMangaChapterCard(
                      key: ValueKey((
                        entry.manga.provider,
                        entry.manga.url,
                        entry.chapter.id,
                        entry.chapter.url,
                      )),
                      entry: entry,
                      heroTag:
                          'latest_manga_${entry.manga.url}_${entry.chapter.id}_$index',
                      onTap: () => onTap(entry),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
