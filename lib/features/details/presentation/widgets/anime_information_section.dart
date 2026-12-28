import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:animewitcher/core/utils/catalog_vocabulary.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/extensions/base_provider.dart';
import '../../../../core/extensions/item_provider_resolution.dart';
import '../../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../../core/utils/digit_normalization.dart';
import '../../../../shared/widgets/details_information_grid.dart';
import '../../../../shared/widgets/shimmer_placeholder.dart';
import '../../../home/presentation/view_all_screen.dart';

final _isoDate = RegExp(r'^\d{4}-\d{2}-\d{2}$');

/// Trims empty, unknown, and "?" placeholders out of details metadata.
String? cleanAnimeInfoValue(dynamic raw) {
  if (raw == null) return null;
  final value = raw.toString().trim();
  if (value.isEmpty) return null;
  final lower = value.toLowerCase();
  if (lower == 'null' ||
      lower == 'n/a' ||
      lower == 'none' ||
      lower == 'unknown' ||
      value == '—' ||
      value == '?' ||
      value == '؟') {
    return null;
  }
  return value;
}

/// True when [value] is the app/provider name rather than a real source.
bool isPlaceholderAnimeSource(String value) {
  final compact = value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  return compact == 'animewitcher' || compact == 'animewitchernative';
}

/// Real manga/light-novel source only — never the app name.
String? displayableAnimeSource({String? syncSource, String? itemSource}) {
  for (final raw in <String?>[syncSource, itemSource]) {
    final cleaned = cleanAnimeInfoValue(raw);
    if (cleaned == null || isPlaceholderAnimeSource(cleaned)) continue;
    return cleaned;
  }
  return null;
}

/// Splits the provider's studio value while preserving order and removing
/// duplicates. AnimeWitcher details may contain one studio or a comma/pipe
/// separated list.
List<String> normalizedAnimeStudios(String? raw) {
  final cleaned = cleanAnimeInfoValue(raw);
  if (cleaned == null) return const <String>[];

  final seen = <String>{};
  final studios = <String>[];
  for (final candidate in cleaned.split(RegExp(r'[,،|]'))) {
    final studio = cleanAnimeInfoValue(candidate);
    if (studio == null) continue;
    if (seen.add(studio.toLowerCase())) studios.add(studio);
  }
  return studios;
}

class AnimeInformationSection extends StatelessWidget {
  final MultimediaItem item;
  final bool isLoading;

  /// Optional override used by focused widget tests and embedders. The normal
  /// details screen uses AnimeWitcher's native studio browser automatically.
  final ValueChanged<String>? onStudioTap;

  const AnimeInformationSection({
    super.key,
    required this.item,
    this.isLoading = false,
    this.onStudioTap,
  });

  String? _read(Map<String, String> data, List<String> keys) {
    for (final key in keys) {
      final value = cleanAnimeInfoValue(data[key]);
      if (value != null) return value;
    }
    return null;
  }

  String? _durationLabel(BuildContext context, Map<String, String> data) {
    final raw = cleanAnimeInfoValue(data['awDuration']);
    int? minutes;
    if (raw != null) {
      final match = RegExp(r'[−-]?[0-9]+')
          .firstMatch(normalizeLocalizedDigits(raw));
      minutes = match == null ? null : int.tryParse(match.group(0)!);
    }
    if (minutes == null || minutes <= 0) minutes = item.duration;
    if (minutes == null || minutes <= 0) return null;

    final formatted = MaterialLocalizations.of(context).formatDecimal(minutes);
    return appText(
      context,
      english: "$formatted ${minutes == 1 ? 'minute' : 'minutes'}",
      arabic: '$minutes دقيقة',
    );
  }

  void _openStudioResults(BuildContext context, String studio) {
    final override = onStudioTap;
    if (override != null) {
      override(studio);
      return;
    }

    final provider = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(itemSourceProvider(item.provider));
    final nativeProvider = provider is AnimeWitcherNativeProvider
        ? provider
        : null;
    if (provider == null || (nativeProvider == null && !provider.hasSearch)) {
      return;
    }

    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ViewAllScreen(
          title: studio,
          initialMediaList: const <MultimediaItem>[],
          category: ViewAllCategory.providerContent,
          forcePortrait: true,
          loadPage: (offset) => nativeProvider != null
              ? nativeProvider.getStudioPage(
                  studio,
                  offset: offset,
                  limit: nativeProvider.viewAllPageSize,
                )
              : provider.searchPage(
                  '',
                  ProviderSearchFilters(studios: <String>{studio}),
                  offset: offset,
                  limit: provider.viewAllPageSize,
                ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final english = appUsesEnglish(context);
    final data = item.syncData ?? const <String, String>{};
    final colors = Theme.of(context).colorScheme;

    _AnimeInfoEntry? entry(
      String field,
      String ar,
      String en,
      dynamic value, {
      bool showFullValue = false,
      bool reserveWhileLoading = true,
    }) {
      final cleaned = cleanAnimeInfoValue(value);
      if (cleaned == null && !(isLoading && reserveWhileLoading)) return null;
      return _AnimeInfoEntry(
        field: field,
        label: appText(context, english: en, arabic: ar),
        value: cleaned,
        showFullValue: showFullValue,
      );
    }

    final source = displayableAnimeSource(
      syncSource: _read(data, const ['awSource']),
      itemSource: item.source,
    );
    String? showDate(String? raw) {
      // Ignore dates that are unavailable, incomplete, or provider prose.
      if (!english || raw == null || !_isoDate.hasMatch(raw)) return raw;
      final date = DateTime.tryParse(raw);
      if (date == null || date.toIso8601String().substring(0, 10) != raw)
        return raw;
      return MaterialLocalizations.of(context).formatCompactDate(date);
    }

    final startDate = showDate(_read(data, const ['awStartDate']));
    final endDate = showDate(_read(data, const ['awEndDate']));
    final country = _read(data, const ['awCountry']);
    final studios = normalizedAnimeStudios(_read(data, const ['awStudio']));

    final entries = <_AnimeInfoEntry?>[
      entry(
        'source',
        'المصدر',
        'Source',
        source == null || !english
            ? source
            : catalogEnglishLabel('sources', source),
      ),
      entry(
        'country',
        'البلد',
        'Country',
        country == null || !english
            ? country
            : catalogEnglishLabel('countries', country),
        reserveWhileLoading: false,
      ),
      entry(
        'duration',
        'مدة الحلقة',
        'Episode duration',
        _durationLabel(context, data),
      ),
      if (isLoading || startDate != null || endDate != null) ...[
        _AnimeInfoEntry(
          field: 'start',
          label: appText(context, english: 'Aired from', arabic: 'بداية العرض'),
          value: startDate ?? (isLoading ? null : '?'),
        ),
        _AnimeInfoEntry(
          field: 'end',
          label: appText(context, english: 'Aired until', arabic: 'نهاية العرض'),
          value: endDate ?? (isLoading ? null : '?'),
        ),
      ],
      if (studios.isNotEmpty)
        _AnimeInfoEntry(
          field: 'studio',
          label: appText(context, english: 'Studio', arabic: 'الاستديو'),
          value: studios.join(', '),
          actionValues: studios,
          onValueTap: (studio) => _openStudioResults(context, studio),
        )
      else if (isLoading)
        _AnimeInfoEntry(
          field: 'studio',
          label: appText(context, english: 'Studio', arabic: 'الاستديو'),
          value: null,
        ),
      entry(
        'english-title',
        'العنوان الإنجليزي',
        'English title',
        _read(data, const ['awEnglishTitle']),
        showFullValue: true,
      ),
    ].whereType<_AnimeInfoEntry>().toList(growable: false);

    if (entries.isEmpty) return const SizedBox.shrink();

    return buildDetailsInformationGrid(
      surface: colors.surfaceContainerHighest,
      outline: colors.outlineVariant,
      entries: entries,
      buildCell: (entry) => _AnimeInfoValue(entry: entry),
    );
  }
}

class _AnimeInfoEntry {
  final String field;
  final String label;
  final String? value;
  final bool showFullValue;
  final List<String> actionValues;
  final ValueChanged<String>? onValueTap;

  const _AnimeInfoEntry({
    required this.field,
    required this.label,
    required this.value,
    this.showFullValue = false,
    this.actionValues = const <String>[],
    this.onValueTap,
  });
}

class _AnimeInfoValue extends StatelessWidget {
  final _AnimeInfoEntry entry;

  const _AnimeInfoValue({required this.entry});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final textTheme = theme.textTheme;
    final hasActions =
        entry.actionValues.isNotEmpty && entry.onValueTap != null;

    return buildDetailsInformationCell(
      theme: theme,
      label: entry.label,
      value: entry.value == null
          ? _AnimeInfoValueSkeleton(field: entry.field)
          : hasActions
          ? Wrap(
              spacing: 7,
              runSpacing: 7,
              children: [
                for (final value in entry.actionValues)
                  Material(
                    color: colors.primary,
                    borderRadius: BorderRadius.circular(999),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => entry.onValueTap!(value),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        child: Text(
                          value,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.labelMedium?.copyWith(
                            color: colors.onPrimary,
                            fontWeight: FontWeight.w600,
                            height: 1,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            )
          : buildDetailsInformationValue(
              theme: theme,
              value: entry.value!,
              wrapValue: entry.showFullValue,
            ),
    );
  }
}

/// Keep each unresolved value in its original metadata cell. The surrounding
/// card, localized label, wrap layout and known values do not shimmer.
class _AnimeInfoValueSkeleton extends StatelessWidget {
  const _AnimeInfoValueSkeleton({required this.field});

  final String field;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textSize = theme.textTheme.bodyMedium?.fontSize ?? 14;
    final lineHeight = MediaQuery.textScalerOf(context).scale(textSize) * 1.25;
    final isStudio = field == 'studio';
    final isTitle = field == 'english-title';
    final width = switch (field) {
      'source' => 64.0,
      'duration' => 80.0,
      'start' || 'end' => 94.0,
      'studio' => 88.0,
      _ => 144.0,
    };

    Widget bar(double width) => SizedBox(
      height: isStudio ? lineHeight + 7 : lineHeight,
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: ShimmerPlaceholder.rectangular(
          width: width,
          height: isStudio ? lineHeight + 4 : lineHeight * 0.68,
          borderRadius: isStudio ? 999 : 4,
        ),
      ),
    );

    return Semantics(
      key: ValueKey('anime-info-loading-$field'),
      label: appText(context, english: 'Loading', arabic: 'جارٍ التحميل'),
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          bar(width),
          if (isTitle) bar(102),
        ],
      ),
    );
  }
}
