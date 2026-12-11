import 'package:flutter/material.dart';

import '../../../../core/domain/entity/manga.dart';
import '../../../../core/utils/image_fallbacks.dart';
import '../../../../core/utils/relative_time.dart';
import '../../../../shared/widgets/multimedia_card.dart';
import '../../../../shared/widgets/paged_rail.dart';
import 'home_poster_rail_layout.dart';
import 'home_section_header.dart';

/// Keep the relative month/year captions on older entries and use the same
/// Arabic grammar as the anime catalogue for recent releases.
String mangaChapterReleaseTime(DateTime? publishedAt) {
  if (publishedAt == null) return '';
  final now = DateTime.now();
  final elapsed = now.difference(publishedAt);
  if (elapsed.inMinutes < 1) return 'منذ لحظات';
  if (elapsed.inDays < 30) {
    return formatArabicRelativeTime(publishedAt, now: now);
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

String _chapterBadge(MangaChapter chapter) {
  final number = chapter.number;
  final name = chapter.name.trim();
  if (number == null || !number.isFinite || number < 0) {
    return name.isEmpty ? 'الفصل' : chapter.name;
  }
  if (_numberedBadge.hasMatch(name)) return chapter.name;
  final label = number == number.truncateToDouble()
      ? 'الفصل ${number.toInt()}'
      : 'الفصل $number';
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
      title: manga.title,
      episodeBadge: _chapterBadge(entry.chapter),
      subtitle: mangaChapterReleaseTime(entry.chapter.publishedAt),
      heroTag: heroTag,
      lookupTitle: manga.artworkLookupTitle,
      malId: manga.artworkLookupMalId,
      manga: true,
      onTap: onTap,
    );
  }
}

class LatestMangaChaptersSection extends StatefulWidget {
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
  State<LatestMangaChaptersSection> createState() =>
      _LatestMangaChaptersSectionState();
}

class _LatestMangaChaptersSectionState
    extends State<LatestMangaChaptersSection> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();

    final (:cardWidth, :listHeight, :spacing, :horizontalPadding) =
        homePosterRailLayout(context, isPortrait: true);

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HomeSectionHeader(
            title: widget.title,
            action: widget.onViewAll == null
                ? null
                : HomeViewAllButton(
                    onTap: widget.onViewAll!,
                    section: widget.title,
                  ),
          ),
          SizedBox(
            height: listHeight,
            child: PagedRail(
              controller: _scrollController,
              itemExtent: cardWidth + spacing,
              clipBehavior: Clip.none,
              padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
              itemCount: widget.items.length,
              itemBuilder: (context, index) {
                final entry = widget.items[index];
                return Padding(
                  key: ValueKey('latest-manga-rail-$index'),
                  padding: EdgeInsetsDirectional.only(end: spacing),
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
                    onTap: () => widget.onTap(entry),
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
