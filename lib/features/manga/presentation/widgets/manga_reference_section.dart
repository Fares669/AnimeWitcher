import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/utils/digit_normalization.dart';

typedef _Rating = ({double? score, int? votes, int? rank});

_Rating _rating(Map<String, String> data, String prefix, double maxScore) {
  String? value(String suffix) {
    final raw = data['$prefix$suffix'];
    return raw == null ? null : normalizeLocalizedDigits(raw.trim());
  }

  final score = double.tryParse(value('Score') ?? '');
  final votes = int.tryParse(value('ScoringUsers') ?? '', radix: 10);
  final rank = int.tryParse(value('Rank') ?? '', radix: 10);
  return (
    score: score != null && score > 0 && score <= maxScore ? score : null,
    votes: votes != null && votes >= 0 ? votes : null,
    rank: rank != null && rank > 0 ? rank : null,
  );
}

bool _hasRating(_Rating rating) =>
    rating.score != null || (rating.votes ?? 0) > 0 || rating.rank != null;

RoundedRectangleBorder _panelShape(ColorScheme colors) =>
    RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.38)),
    );

/// Reference stats and names are part of the same manga details response.
/// Reading this section never opens a second connection.
class MangaReferenceSection extends StatelessWidget {
  const MangaReferenceSection({super.key, required this.item, this.openLink});

  final MultimediaItem item;
  final Future<bool> Function(Uri)? openLink;

  Future<void> _openMal(BuildContext context, int id) async {
    final url = Uri.https('myanimelist.net', '/manga/$id');
    try {
      if (await (openLink?.call(url) ??
          launchUrl(url, mode: LaunchMode.externalApplication))) {
        return;
      }
    } on Exception {
      // Some devices don't have a browser that can handle the link.
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('تعذّر فتح MyAnimeList')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = item.syncData;
    if (data == null) return const SizedBox.shrink();
    final mal = _rating(data, 'awMal', 10);
    final aniList = _rating(data, 'awAniList', 100);
    final id = int.tryParse((data['malId'] ?? '').trim(), radix: 10);
    final malId = id != null && id > 0 ? id : null;
    final names = data['awOtherNames']?.trim() ?? '';
    final cards = [
      if (malId != null || _hasRating(mal))
        _RatingCard(
          key: const ValueKey('manga-rating-mal'),
          source: 'MyAnimeList',
          rating: mal,
          onTap: malId != null ? () => _openMal(context, malId) : null,
        ),
      if (_hasRating(aniList))
        _RatingCard(
          key: const ValueKey('manga-rating-anilist'),
          source: 'AniList',
          rating: aniList,
        ),
    ];
    if (cards.isEmpty && names.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (cards.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: LayoutBuilder(
              builder: (context, constraints) {
                const gap = 10.0;
                final minWidth =
                    156 * MediaQuery.textScalerOf(context).scale(14) / 14;
                final pair =
                    cards.length == 2 &&
                    (constraints.maxWidth - gap) / 2 >= minWidth;
                final width = pair
                    ? (constraints.maxWidth - gap) / 2
                    : constraints.maxWidth;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final card in cards)
                      SizedBox(width: width, child: card),
                  ],
                );
              },
            ),
          ),
        if (names.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Material(
              key: ValueKey(item.url),
              color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
              shape: _panelShape(colors),
              clipBehavior: Clip.antiAlias,
              child: ExpansionTile(
                key: const ValueKey('manga-other-names'),
                title: Text('أسماء أخرى', style: theme.textTheme.titleSmall),
                shape: const Border(),
                collapsedShape: const Border(),
                expandedAlignment: AlignmentDirectional.centerStart,
                childrenPadding: const EdgeInsetsDirectional.fromSTEB(
                  16,
                  0,
                  16,
                  14,
                ),
                children: [
                  // Names remain one entry per line, even when the titles
                  // themselves contain commas or Arabic punctuation.
                  SelectableText(
                    names,
                    // ExpansionTile stores a bool in the surrounding page
                    // bucket. The selectable text has its own scroll offset.
                    key: PageStorageKey<String>('manga-alternate-names:${item.url}'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      height: 1.65,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _RatingCard extends StatelessWidget {
  const _RatingCard({
    super.key,
    required this.source,
    required this.rating,
    this.onTap,
  });

  final String source;
  final _Rating rating;
  final VoidCallback? onTap;
  static final _scoreFormat = NumberFormat('0.##', 'en');
  static final _integerFormat = NumberFormat.decimalPattern('en');

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final content = Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  source,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: colors.onSurface,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (onTap != null)
                Icon(
                  Icons.open_in_new_rounded,
                  size: 16,
                  color: colors.primary,
                ),
            ],
          ),
          if (rating.score case final score?) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(Icons.star_rounded, size: 20, color: colors.primary),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    _scoreFormat.format(score),
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (rating.votes case final votes?)
            Text(
              'عدد المصوّتين: ${_integerFormat.format(votes)}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          if (rating.rank case final rank?)
            Text(
              'الترتيب: #${_integerFormat.format(rank)}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
    return Material(
      color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
      shape: _panelShape(colors),
      clipBehavior: Clip.antiAlias,
      child: onTap == null
          ? content
          : Semantics(
              link: true,
              child: Tooltip(
                message: 'فتح صفحة المانغا في MyAnimeList',
                child: InkWell(onTap: onTap, child: content),
              ),
            ),
    );
  }
}
