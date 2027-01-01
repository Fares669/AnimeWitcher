import 'dart:async';

import 'package:flutter/material.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;
import 'package:animewitcher/core/utils/digit_normalization.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:animewitcher/features/search/presentation/search_filter_display_label.dart';

import '../details_ratings.dart';
import 'countdown_unit_visibility.dart';
import 'details_ratings_row.dart';
import 'details_text_skeleton.dart';

String _detailsText(
  BuildContext context, {
  required String english,
  required String arabic,
}) => appText(context, english: english, arabic: arabic);

class MetadataBar extends ConsumerWidget {
  final MultimediaItem item;
  final bool isLoading;
  final bool provisional;
  final bool centered;
  final bool cinematic;
  final MultimediaItem? fallbackItem;
  const MetadataBar({
    super.key,
    required this.item,
    this.isLoading = false,
    this.provisional = false,
    this.centered = false,
    this.cinematic = false,
    this.fallbackItem,
  });

  String? _clean(dynamic raw) {
    if (raw == null) return null;
    final value = raw.toString().trim();
    if (value.isEmpty || value.toLowerCase() == 'null') return null;
    return value;
  }

  String _statusLabel(
    BuildContext context,
    Map<String, String> data, {
    bool includeSchedule = true,
  }) {
    final raw = _clean(data['awState']);
    late final String label;
    if (raw != null) {
      label = raw;
    } else {
      switch (item.status) {
        case ShowStatus.completed:
          label = 'مكتمل';
          break;
        case ShowStatus.upcoming:
          label = kNotYetAiredArabicState;
          break;
        case ShowStatus.ongoing:
          label = 'مستمر';
          break;
      }
    }

    final normalized = (raw ?? '').toLowerCase();
    final isOngoing =
        normalized == 'مستمر' ||
        normalized == 'ongoing' ||
        normalized == 'airing' ||
        (raw == null && item.status == ShowStatus.ongoing);
    final showTime = _clean(data['awShowTime']);
    final display = searchFilterDisplayLabel(context, 'statuses', label);
    if (includeSchedule && isOngoing && showTime != null) {
      if (appUsesEnglish(context)) return '$display ($showTime)';
      // AnimeWitcher constructs this as "(show_time) state". The Arabic
      // bidirectional renderer displays it as "state (show_time)".
      return '($showTime) $label';
    }
    return display;
  }

  String? _seasonLabel(BuildContext context, Map<String, String> data) {
    String? season;
    for (final candidate in <String?>[
      _clean(data['awSeason']),
      _clean(data['awSeasonName']),
    ]) {
      if (candidate == null) continue;

      final normalized = normalizeLocalizedDigits(candidate.toLowerCase());
      if (normalized == 'undefined' ||
          normalized == 'undefined عام 0' ||
          normalized == 'undefined year 0' ||
          normalized == 'عام 0') {
        continue;
      }
      season = candidate;
      break;
    }

    var year = _clean(data['awYear']) ?? item.year?.toString();
    if (year != null) {
      final normalizedYear = normalizeLocalizedDigits(year);
      final match = RegExp(r'(?:19|20)[0-9]{2}').firstMatch(normalizedYear);
      if (match != null) {
        year = match.group(0);
      } else if (normalizedYear == '0') {
        year = null;
      }
    }

    final startDate = _clean(data['awStartDate']);
    if (season == null) return year ?? startDate;

    season = season.replaceAll('عام ', '').trim();
    final embeddedYear = RegExp(r'(?:19|20)[0-9]{2}')
        .firstMatch(normalizeLocalizedDigits(season))
        ?.group(0);
    final displayYear = year ?? embeddedYear;

    final lower = season.toLowerCase();

    if (lower.contains('winter')) season = 'شتاء';
    if (lower.contains('spring')) season = 'ربيع';
    if (lower.contains('summer')) season = 'صيف';
    if (lower.contains('fall') || lower.contains('autumn')) season = 'خريف';

    if (appUsesEnglish(context)) {
      final token = season.replaceAll(RegExp(r'(?:19|20)[0-9]{2}'), '').trim();
      final translated = searchFilterDisplayLabel(context, 'seasons', token);
      if (translated != token) season = translated;
    }
    if (displayYear != null && !season.contains(displayYear)) {
      return '$season $displayYear';
    }
    return season;
  }

  String _typeLabel(BuildContext context, Map<String, String> data) {
    final raw = _clean(data['awType']) ?? _clean(item.catalogType);
    if (raw != null) return searchFilterDisplayLabel(context, 'types', raw);

    if (item.contentType == MultimediaContentType.manga) {
      return _clean(item.catalogType) ??
          appText(context, english: 'Manga', arabic: 'مانغا');
    }
    if (item.contentType == MultimediaContentType.movie) {
      return appText(context, english: 'Movie', arabic: 'فيلم');
    }
    return appText(context, english: 'Series', arabic: 'مسلسل');
  }

  int? _episodeCount(Map<String, String> data) {
    final raw = _clean(data['awEpisodes']);
    if (raw == null) return null;
    final normalized = normalizeLocalizedDigits(raw);
    final match = RegExp(r'[0-9]+').firstMatch(normalized);
    final count = match == null ? null : int.tryParse(match.group(0)!);
    if (count == null || count <= 0) return null;
    return count;
  }

  String? _cinematicYear(Map<String, String> data) {
    for (final raw in [
      item.year?.toString(),
      data['awYear'],
      data['awStartDate'],
      data['awSeason'],
      data['awSeasonName'],
      fallbackItem?.year?.toString(),
      fallbackItem?.syncData?['awYear'],
    ]) {
      final normalized = normalizeLocalizedDigits(raw?.trim() ?? '');
      final year = RegExp(r'(?:19|20|21)[0-9]{2}').stringMatch(normalized);
      if (year != null) return year;
    }
    return null;
  }

  /// Show one authoritative rating in the cinematic line. A supplied MAL
  /// mean is already a real score even if a provider omitted the MAL id;
  /// an untagged item score remains untagged. Never synthesize a value.
  ({String value, String? source, String semantics})? _cinematicRating(
    BuildContext context,
    MultimediaItem sourceItem,
    Map<String, String> data,
  ) {
    final ratings = AnimeDetailsRatings.fromItem(sourceItem);
    double? tenPoint(double? value) =>
        value != null && value.isFinite && value > 0 && value <= 10
        ? value
        : null;
    if (tenPoint(ratings.malMean) case final score?) {
      return (
        value: formatRatingScore(score),
        source: 'MAL',
        semantics: 'MyAnimeList',
      );
    }
    if (tenPoint(ratings.imdbScore) case final score?) {
      return (
        value: formatRatingScore(score),
        source: 'IMDb',
        semantics: 'IMDb',
      );
    }
    final aniList = double.tryParse(
      normalizeLocalizedDigits(data['awAniListScore']?.trim() ?? ''),
    );
    if (aniList != null && aniList.isFinite && aniList > 0 && aniList <= 100) {
      return (
        value: '${formatRatingScore(aniList)}%',
        source: 'AniList',
        semantics: 'AniList',
      );
    }
    final score = tenPoint(ratings.witcherScore) ?? tenPoint(sourceItem.score);
    if (score == null) return null;
    return (
      value: formatRatingScore(score),
      source: null,
      semantics: appText(context, english: 'Rating', arabic: 'التقييم'),
    );
  }

  Widget _cinematicLine(
    BuildContext context,
    Map<String, String> data,
    String? ageRating,
    TextStyle? metadataStyle,
    TextStyle? separatorStyle, {
    required bool includeStatus,
    required bool includeType,
  }) {
    final style = metadataStyle ??
        const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.2);
    final year = _cinematicYear(data);
    final rawType = _clean(data['awType']) ?? _clean(item.catalogType);
    final type = rawType == null
        ? _typeLabel(context, data)
        : searchFilterDisplayLabel(context, 'types', rawType);
    final status = _statusLabel(context, data, includeSchedule: false);
    final card = fallbackItem;
    final rating =
        _cinematicRating(context, item, data) ??
        (card == null
            ? null
            : _cinematicRating(
                context,
                card,
                card.syncData ?? const <String, String>{},
              ));
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    const spacing = 5.0;
    final separator = Text('•', style: separatorStyle);

    Widget label(String id, String value) => Text(
      value,
      key: ValueKey('cinematic-anime-meta-$id'),
      maxLines: 1,
      softWrap: false,
      style: style,
    );

    double measure(String value, TextStyle paintStyle) {
      final painter = TextPainter(
        text: TextSpan(text: value, style: paintStyle),
        textDirection: direction,
        textScaler: scaler,
        locale: locale,
        maxLines: 1,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final tokenWidths = <double>[
          if (year != null) measure(year, style),
          if (includeType) measure(type, style),
          if (includeStatus) measure(status, style),
          if (rating != null)
            measure(rating.value, style) +
                (rating.source == null
                    ? scaler.scale((style.fontSize ?? 14) + 2)
                    : measure(rating.source!, style)) +
                4,
        ];
        final gapWidth = spacing * 2 + measure('•', separatorStyle ?? style);
        final contentWidth =
            tokenWidths.fold<double>(0, (sum, width) => sum + width) +
            (tokenWidths.length - 1).clamp(0, tokenWidths.length) * gapWidth;
        final available = constraints.maxWidth;
        final includeAge = ageRating != null &&
            contentWidth + gapWidth + measure(ageRating, style) <= available;
        final tokens = <Widget>[
          if (year != null) label('year', year),
          if (includeType) label('type', type),
          if (includeStatus) label('status', status),
          if (rating != null)
            Semantics(
              key: const ValueKey('cinematic-anime-rating'),
              label: '${rating.semantics}: ${rating.value}',
              excludeSemantics: true,
              child: Tooltip(
                message: '${rating.semantics}: ${rating.value}',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  textDirection: TextDirection.ltr,
                  children: [
                    if (rating.source case final source?)
                      Text(source, maxLines: 1, style: style)
                    else
                      Icon(
                        Icons.star_rounded,
                        size: scaler.scale((style.fontSize ?? 14) + 2),
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    const SizedBox(width: 4),
                    Text(rating.value, maxLines: 1, style: style),
                  ],
                ),
              ),
            ),
          if (includeAge && ageRating != null) label('age', ageRating),
        ];
        if (tokens.isEmpty) {
          return isLoading
              ? const DetailsTextSkeleton(
                  key: ValueKey('cinematic-anime-metadata-loading'),
                  maxWidth: 140,
                  widthFactors: [1],
                  fontSize: 14,
                )
              : const SizedBox.shrink();
        }
        final line = Row(
          key: const ValueKey('cinematic-anime-metadata'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            for (var i = 0; i < tokens.length; i++) ...[
              if (i != 0)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: spacing),
                  child: separator,
                ),
              tokens[i],
            ],
          ],
        );
        // Keep the required values on a single row. Modest size reduction
        // is fine at normal text scale; very narrow windows or accessibility
        // sizes retain readable full labels in a horizontal scrolling row.
        if (contentWidth > available &&
            (scaler.scale(14) > 18 || available < contentWidth * 0.85)) {
          return Center(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: line,
            ),
          );
        }
        return Center(child: FittedBox(fit: BoxFit.scaleDown, child: line));
      },
    );
  }

  Widget _buildMetadataRow(List<Widget> entries, TextStyle? separatorStyle) {
    return Wrap(
      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
      spacing: 8,
      runSpacing: 7,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (var index = 0; index < entries.length; index++)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (index > 0) ...[
                Text('•', style: separatorStyle),
                const SizedBox(width: 8),
              ],
              Flexible(child: entries[index]),
            ],
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = item.syncData ?? const <String, String>{};
    final ageRating = _clean(data['awAge']) ?? _clean(item.contentRating);
    final season = _seasonLabel(context, data);
    final episodeCount = _episodeCount(data);

    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(
      color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.76),
      fontWeight: FontWeight.w700,
      height: 1.2,
    );
    final separatorStyle = style?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant
          .withValues(alpha: 0.55),
      fontWeight: FontWeight.w600,
    );

    // MultimediaItem's default status and content type are not evidence
    // about a cold or sparse card. Keep known values, never show a guessed
    // "ongoing" or "movie" while the authoritative details are pending.
    final unconfirmed = provisional || isLoading;
    final native = item.provider == animeWitcherNativeProviderId ||
        item.provider == 'AnimeWitcher' ||
        ((item.provider?.trim().isEmpty ?? true) &&
            item.url.contains('animewitcher.com/'));
    final statusEntry = !unconfirmed ||
            _clean(data['awState']) != null ||
            item.status != ShowStatus.ongoing
        ? Text(_statusLabel(context, data), style: style)
        : null;
    final seasonEntry = season == null ? null : Text(season, style: style);
    final typeEntry = !unconfirmed ||
            _clean(data['awType']) != null ||
            _clean(item.catalogType) != null ||
            (!native &&
                item.title != item.url &&
                item.contentType != MultimediaContentType.movie &&
                item.contentType != MultimediaContentType.other)
        ? Text(_typeLabel(context, data), style: style)
        : null;
    if (cinematic) {
      return _cinematicLine(
        context,
        data,
        ageRating,
        style,
        separatorStyle,
        includeStatus: statusEntry != null,
        includeType: typeEntry != null,
      );
    }
    final ageEntry = ageRating == null ? null : Text(ageRating, style: style);
    final episodeEntry = episodeCount == null
        ? null
        : appUsesEnglish(context)
        ? Text(
            "${MaterialLocalizations.of(context).formatDecimal(episodeCount)} "
            "${episodeCount == 1 ? 'episode' : 'episodes'}",
            style: style,
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            textDirection: TextDirection.rtl,
            children: [
              Text('$episodeCount', style: style),
              const SizedBox(width: 4),
              Text('حلقة', style: style),
            ],
          );

    final firstRow = <Widget>[
      if (seasonEntry != null) seasonEntry,
      if (statusEntry != null) statusEntry,
    ];
    final secondRow = <Widget>[
      ...[
        if (ageEntry != null) ageEntry,
        if (episodeEntry != null) episodeEntry,
        if (typeEntry != null) typeEntry,
      ],
    ];

    final ratings = AnimeDetailsRatings.fromItem(item);
    Widget loadingLine(String key, double width) => DetailsTextSkeleton(
      key: ValueKey(key),
      maxWidth: width,
      widthFactors: const [1],
      fontSize: style?.fontSize ?? 14,
      lineHeight: 1.2,
    );

    // Keep known values in their real rows. Each unresolved row uses a thin
    // line at the same text rhythm instead of equal-sized rectangular tiles.
    return Column(
      crossAxisAlignment: centered
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        if (firstRow.isNotEmpty)
          _buildMetadataRow(firstRow, separatorStyle)
        else if (isLoading)
          loadingLine('details-metadata-loading', 82),
        if (secondRow.isNotEmpty || isLoading) ...[
          const SizedBox(height: 2),
          if (secondRow.isNotEmpty)
            _buildMetadataRow(secondRow, separatorStyle)
          else
            loadingLine('details-metadata-type-loading', 67),
        ],
        if (ratings.hasSummary || isLoading) ...[
          const SizedBox(height: 2),
          if (ratings.hasSummary)
            DetailsRatingsSummary(ratings: ratings, centered: centered)
          else
            loadingLine('details-metadata-rating-loading', 49),
        ],
      ],
    );
  }
}

class NextAiringWidget extends StatefulWidget {
  final NextAiring nextAiring;

  const NextAiringWidget({super.key, required this.nextAiring});

  @override
  State<NextAiringWidget> createState() => _NextAiringWidgetState();
}

enum _CountdownUnit {
  days('يوم', 'Days', ValueKey('countdown-days')),
  hours('ساعة', 'Hours', ValueKey('countdown-hours')),
  minutes('دقيقة', 'Minutes', ValueKey('countdown-minutes')),
  seconds('ثانية', 'Seconds', ValueKey('countdown-seconds'));

  const _CountdownUnit(this.label, this.englishLabel, this.key);

  final String label;
  final String englishLabel;
  final Key key;

  int valueIn(Duration remaining) => switch (this) {
    days => remaining.inDays,
    hours => remaining.inHours.remainder(24),
    minutes => remaining.inMinutes.remainder(60),
    seconds => remaining.inSeconds.remainder(60),
  };
}

class _NextAiringWidgetState extends State<NextAiringWidget> {
  Timer? _timer;
  final _values = [
    for (final _ in _CountdownUnit.values) ValueNotifier<int>(0),
  ];
  late int _visibleCount;

  @override
  void initState() {
    super.initState();
    _startCountdown();
  }

  @override
  void didUpdateWidget(covariant NextAiringWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nextAiring.unixTime != widget.nextAiring.unixTime) {
      _startCountdown();
    }
  }

  Duration _calculateRemaining(DateTime airingDate) {
    final difference = airingDate.difference(DateTime.now().toUtc());
    return difference.isNegative ? Duration.zero : difference;
  }

  int _updateUnitValues(Duration remaining) {
    final count = CountdownUnitVisibility.visibleCountFor(remaining);
    final units = _CountdownUnit.values;
    for (var index = units.length - count; index < units.length; index++) {
      _values[index].value = units[index].valueIn(remaining);
    }
    return count;
  }

  void _startCountdown() {
    _timer?.cancel();
    final airingDate = DateTime.fromMillisecondsSinceEpoch(
      widget.nextAiring.unixTime * 1000,
      isUtc: true,
    );
    _visibleCount = _updateUnitValues(_calculateRemaining(airingDate));
    if (_visibleCount == 0) return;

    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;

      // Most ticks change only the seconds text, not the heading, labels or
      // card layout. Rebuild the row only when a leading unit disappears.
      final count = _updateUnitValues(_calculateRemaining(airingDate));
      if (count != _visibleCount) setState(() => _visibleCount = count);
      if (count == 0) _timer?.cancel();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final value in _values) {
      value.dispose();
    }
    super.dispose();
  }

  Widget _buildCountdownCard(BuildContext context, int index) {
    final unit = _CountdownUnit.values[index];
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final valueStyle = theme.textTheme.headlineSmall?.copyWith(
      fontWeight: FontWeight.w800,
      height: 1,
    );
    return Container(
      key: unit.key,
      constraints: const BoxConstraints(minHeight: 72),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colors.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          ValueListenableBuilder<int>(
            valueListenable: _values[index],
            builder: (context, value, child) => Text(
              value.toString(),
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.center,
              maxLines: 1,
              style: valueStyle,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            appText(context, english: unit.englishLabel, arabic: unit.label),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium?.copyWith(
              color: colors.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCountdownRow(BuildContext context) {
    final cards = [
      for (
        var index = _CountdownUnit.values.length - _visibleCount;
        index < _CountdownUnit.values.length;
        index++
      )
        _buildCountdownCard(context, index),
    ];

    return Directionality(
      textDirection: TextDirection.ltr,
      child: LayoutBuilder(
        builder: (context, constraints) {
          const gap = 8.0;
          const maxSlots = 4;
          final slotWidth =
              (constraints.maxWidth - gap * (maxSlots - 1)) / maxSlots;

          return Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < cards.length; i++) ...[
                if (i > 0) const SizedBox(width: gap),
                SizedBox(width: slotWidth, child: cards[i]),
              ],
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.nextAiring.unixTime <= 0) {
      return const SizedBox.shrink();
    }

    final heading = appText(
      context,
      english: 'Next episode in',
      arabic: 'الحلقة القادمة بعد',
    );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Directionality(
            textDirection: Directionality.of(context),
            child: Text(
              heading,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
          ),
          const SizedBox(height: 10),
          if (_visibleCount == 0)
            Text(
              _detailsText(
                context,
                english: 'Airing now',
                arabic: 'تُعرض الآن',
              ),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.bold,
              ),
            )
          else
            _buildCountdownRow(context),
        ],
      ),
    );
  }
}
