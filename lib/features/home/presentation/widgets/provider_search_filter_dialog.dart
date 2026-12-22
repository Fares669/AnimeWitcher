import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:flutter/material.dart';

import '../../../../core/services/notification_service.dart';
import '../../../../core/widgets/m3_feedback_pill.dart';

import 'package:animewitcher/features/search/presentation/search_filter_display_label.dart';

import '../../../../core/extensions/base_provider.dart';
import '../../../../core/navigation/app_layout_style.dart';
import '../../../../core/utils/catalog_text_direction.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/app_back_button.dart';

/// One of the main categories the sheet can switch between, such as anime
/// or manga, shown in its header.
class ProviderSearchFilterCategory {
  final String value;
  final String label;
  final IconData icon;

  /// Said where the tabs would be when this category has nothing to
  /// filter by; null says just that.
  final String? noFiltersNote;

  const ProviderSearchFilterCategory({
    required this.value,
    required this.label,
    required this.icon,
    this.noFiltersNote,
  });
}

class ProviderSearchFilterDialog extends StatefulWidget {
  final ProviderSearchFilterOptions options;
  final ProviderSearchFilters initialValue;

  /// The main categories, picked in the header. Without them the sheet
  /// filters the one list it was opened for.
  final List<ProviderSearchFilterCategory> categories;

  /// Which of [categories] [options] belongs to.
  final String? category;

  /// The filters a category offers, loaded when it is picked. A category
  /// with none shows a note instead of the tabs.
  final Future<ProviderSearchFilterOptions> Function(String category)?
  optionsFor;

  /// Told the chosen category when Apply is pressed.
  final ValueChanged<String>? onCategoryApplied;

  const ProviderSearchFilterDialog({
    super.key,
    required this.options,
    required this.initialValue,
    this.categories = const <ProviderSearchFilterCategory>[],
    this.category,
    this.optionsFor,
    this.onCategoryApplied,
    this.asSheet = false,
  });

  /// Shown by [showProviderSearchFilterSheet]: the whole screen, risen from
  /// the bottom, with a handle to drag it back down.
  final bool asSheet;

  @override
  State<ProviderSearchFilterDialog> createState() =>
      _ProviderSearchFilterDialogState();
}

class _ProviderSearchFilterDialogState
    extends State<ProviderSearchFilterDialog> {
  String? _category;
  late final ProviderSearchFilters _initialDraft;
  final _drafts = <String?, ProviderSearchFilters>{};

  // Compatible committed choices still seed every category. Mutations of
  // these private sets, however, belong only to the category being edited.
  ProviderSearchFilters get _draft =>
      _drafts.putIfAbsent(_category, () => _copyDraft(_initialDraft));

  static ProviderSearchFilters _copyDraft(ProviderSearchFilters source) =>
      source.copyWith(
        statuses: {...source.statuses},
        types: {...source.types},
        ageRatings: {...source.ageRatings},
        countries: {...source.countries},
        years: {...source.years},
        seasons: {...source.seasons},
        genres: {...source.genres},
        tags: {...source.tags},
        studios: {...source.studios},
        sources: {...source.sources},
        versions: {...source.versions},
      );

  final _expandedGroups = <(String?, String)>{};
  bool _expanded(String group) => _expandedGroups.contains((_category, group));
  void _toggleGroup(String group) {
    final id = (_category, group);
    setState(() {
      if (!_expandedGroups.remove(id)) _expandedGroups.add(id);
    });
  }

  final Map<String, Future<ProviderSearchFilterOptions>> _optionsByCategory =
      {};

  String _t(String english, String arabic) =>
      appText(context, english: english, arabic: arabic);

  bool _seasonRequiresYear(ProviderSearchFilterOptions options) {
    final draft = _draft;
    return options.years.isNotEmpty &&
        draft.seasons.any(options.seasons.contains) &&
        !draft.years.any(options.years.contains);
  }

  @override
  void initState() {
    super.initState();
    _initialDraft = _copyDraft(widget.initialValue);
    _category = widget.category;
  }

  Future<ProviderSearchFilterOptions> _optionsOf(String category) =>
      _optionsByCategory.putIfAbsent(
        category,
        () => Future<ProviderSearchFilterOptions>.sync(
          () =>
              widget.optionsFor?.call(category) ??
              const ProviderSearchFilterOptions(),
        ),
      );

  void _pickCategory(String category) {
    if (category == _category) return;
    setState(() {
      _category = category;
      // The old Apply callback can still be hit until the next frame.
      _shownOptions = null;
    });
  }

  void _apply() {
    final options = _shownOptions;
    if (options == null ||
        _seasonRequiresYear(options) ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final category = _category;
    if (category != null) widget.onCategoryApplied?.call(category);
    Navigator.of(context).pop(_value);
  }

  void _toggle(Set<String> target, String value, {bool single = false}) {
    setState(() {
      if (target.remove(value)) return;
      if (single) target.clear();
      target.add(value);
    });
  }

  void _clearAll() {
    if (_shownOptions == null) return;
    setState(() {
      _drafts[_category] = _copyDraft(const ProviderSearchFilters());
    });
  }

  /// The filters of the category on screen, once they have loaded.
  ProviderSearchFilterOptions? _shownOptions;

  /// Publish only this draft's choices that its category actually offers.
  /// A committed anime type, for example, must not filter a manga result.
  ProviderSearchFilters get _value {
    final draft = _draft;
    final options = _shownOptions;
    Set<String> keep(Set<String> chosen, List<String>? offered) =>
        offered == null ? {...chosen} : chosen.where(offered.contains).toSet();
    return ProviderSearchFilters(
      statuses: keep(draft.statuses, options?.statuses),
      types: keep(draft.types, options?.types),
      ageRatings: keep(draft.ageRatings, options?.ageRatings),
      countries: keep(draft.countries, options?.countries),
      years: keep(draft.years, options?.years),
      seasons: keep(draft.seasons, options?.seasons),
      genres: keep(draft.genres, options?.genres),
      tags: keep(draft.tags, options?.tags),
      studios: keep(draft.studios, options?.studios),
      sources: keep(draft.sources, options?.sources),
      versions: keep(draft.versions, options?.versions),
      sort: _initialDraft.sort,
    );
  }

  // Painting the controls only needs a count. Keep the independent sets
  // in _value for Apply, not for every dialog build.
  int _selectedCount(Set<String>? shownTags) {
    final draft = _draft;
    final options = _shownOptions;
    int countOffered(Set<String> chosen, Iterable<String>? offered) {
      if (offered == null) return chosen.length;
      if (offered.isEmpty) return 0;
      var count = 0;
      for (final value in chosen) {
        if (offered.contains(value)) count++;
      }
      return count;
    }

    return countOffered(draft.statuses, options?.statuses) +
        countOffered(draft.types, options?.types) +
        countOffered(draft.ageRatings, options?.ageRatings) +
        countOffered(draft.countries, options?.countries) +
        countOffered(draft.years, options?.years) +
        countOffered(draft.seasons, options?.seasons) +
        countOffered(draft.genres, options?.genres) +
        countOffered(draft.tags, shownTags ?? options?.tags) +
        countOffered(draft.studios, options?.studios) +
        countOffered(draft.sources, options?.sources) +
        countOffered(draft.versions, options?.versions);
  }

  /// Back on the left, the title between, reset on the right — in either
  /// reading direction.
  Widget _header(BuildContext context, int count) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    // The modal is width-constrained even on tablets and desktops. Let a
    // large title wrap and keep the Reset action clear of its text.
    final compactHeader = MediaQuery.textScalerOf(context).scale(16) > 21;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Padding(
        padding: EdgeInsets.fromLTRB(4, widget.asSheet ? 14 : 4, 6, 2),
        // The title sits in the middle of the sheet, whatever the widths of
        // the buttons either side of it.
        child: Stack(
          alignment: Alignment.center,
          children: [
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compactHeader ? 52 : 100,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: Text(
                      _t('Search filters', 'فلاتر البحث'),
                      maxLines: compactHeader ? null : 1,
                      textAlign: TextAlign.center,
                      overflow: compactHeader
                          ? TextOverflow.visible
                          : TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  // Apply already displays the count. At large type, give the
                  // whole centre slot to the title instead of duplicating it.
                  if (count > 0 && !compactHeader) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(50),
                      ),
                      child: Text(
                        '$count',
                        style: TextStyle(
                          color: colors.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Row(
              children: [
                AppBackButton(
                  key: const ValueKey<String>('filterBack'),
                  tooltip: _t('Back', 'رجوع'),
                  onPressed: () => Navigator.of(context).pop(),
                ),
                const Spacer(),
                if (compactHeader)
                  IconButton(
                    key: const ValueKey<String>('filterReset'),
                    tooltip: _t('Reset', 'إعادة الضبط'),
                    onPressed: count == 0 ? null : _clearAll,
                    icon: const Icon(Icons.restart_alt_rounded),
                  )
                else
                  TextButton(
                    key: const ValueKey<String>('filterReset'),
                    onPressed: count == 0 ? null : _clearAll,
                    style: TextButton.styleFrom(
                      foregroundColor: colors.error,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    child: Text(
                      _t('Reset', 'إعادة الضبط'),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// The main categories as one row of pills sharing the width, all in view
  /// at once; on a narrow phone the icons go so the names keep their room.
  Widget _categoryStrip(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final count = widget.categories.length;
    return Padding(
      key: const ValueKey<String>('filterCategoryStrip'),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context).scale(12.5) / 12.5;
          final each = (constraints.maxWidth - 4 * (count - 1)) / count;
          Widget pill(int i, {required bool icon}) => _CategoryPill(
            key: ValueKey<String>(
              'filterCategory-${widget.categories[i].value}',
            ),
            category: widget.categories[i],
            selected: widget.categories[i].value == _category,
            accent: colors.primary,
            showIcon: icon,
            onTap: () => _pickCategory(widget.categories[i].value),
          );
          // At large type, squeezing every label into one row would undo
          // the user's text scaling. Only wrap when height is available.
          if (scale > 1.3 && each < 72 * scale) {
            if (MediaQuery.sizeOf(context).height < 500) {
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  spacing: 4,
                  children: [
                    for (var i = 0; i < count; i++) pill(i, icon: false),
                  ],
                ),
              );
            }
            final columns = (constraints.maxWidth / (72 * scale)).floor().clamp(
              1,
              count,
            );
            final w = (constraints.maxWidth - 4 * (columns - 1)) / columns;
            return Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                for (var i = 0; i < count; i++)
                  SizedBox(width: w, child: pill(i, icon: false)),
              ],
            );
          }
          return Row(
            spacing: 4,
            children: [
              for (var i = 0; i < count; i++)
                Expanded(child: pill(i, icon: each >= 78)),
            ],
          );
        },
      ),
    );
  }

  /// A category with nothing to filter says so where the cards would be.
  Widget _noFiltersNote(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    String? note;
    for (final category in widget.categories) {
      if (category.value == _category) note = category.noFiltersNote;
    }
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.filter_alt_off_outlined,
              size: 40,
              color: colors.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text(
              note ??
                  _t('This section has no filters', 'لا توجد فلاتر لهذا القسم'),
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  Widget _expandableChoices({Key? key, required Widget child}) {
    // A zero-duration AnimatedSize can notify while still performing layout.
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return AnimatedSize(
      key: key,
      duration: const Duration(milliseconds: 240),
      reverseDuration: const Duration(milliseconds: 190),
      curve: Curves.easeOutCubic,
      alignment: AlignmentDirectional.topStart,
      clipBehavior: Clip.hardEdge,
      child: child,
    );
  }

  List<Widget> _summaryCards(
    ProviderSearchFilterOptions options,
    ProviderSearchFilters draft, {
    required bool paintSurface,
  }) => <Widget>[
    if (options.statuses.isNotEmpty)
      _FilterCard(
        paintSurface: paintSurface,
        key: const ValueKey<String>('filterCard-status'),
        title: _t('Status', 'الحالة'),
        child: _ChipWrap(
          values: options.statuses,
          group: 'statuses',
          selected: draft.statuses,
          onToggle: (value) =>
              _toggle(draft.statuses, value, single: options.singleSelection),
        ),
      ),
    if (options.types.isNotEmpty)
      _FilterCard(
        paintSurface: paintSurface,
        key: const ValueKey<String>('filterCard-type'),
        title: _t('Type', 'النوع'),
        child: _ChipWrap(
          values: options.types,
          group: 'types',
          selected: draft.types,
          onToggle: (value) =>
              _toggle(draft.types, value, single: options.singleSelection),
        ),
      ),
    if (options.seasons.isNotEmpty)
      _FilterCard(
        paintSurface: paintSurface,
        key: const ValueKey<String>('filterCard-season'),
        title: _t('Season', 'الموسم'),
        note: _seasonRequiresYear(options)
            ? _t('Choose a year with the season', 'اختر سنة مع الموسم')
            : null,
        child: _ChipWrap(
          values: options.seasons,
          group: 'seasons',
          selected: draft.seasons,
          onToggle: (value) => _toggle(draft.seasons, value, single: true),
        ),
      ),
    if (options.countries.isNotEmpty)
      _FilterCard(
        paintSurface: paintSurface,
        key: const ValueKey<String>('filterCard-country'),
        title: _t('Country of origin', 'بلد المنشأ'),
        child: _ChipWrap(
          values: options.countries,
          group: 'countries',
          selected: draft.countries,
          onToggle: (value) => _toggle(draft.countries, value, single: true),
        ),
      ),
    if (options.ageRatings.isNotEmpty)
      _FilterCard(
        paintSurface: paintSurface,
        key: const ValueKey<String>('filterCard-age'),
        title: _t('Age rating', 'التصنيف العمري'),
        child: _ChipWrap(
          values: options.ageRatings,
          group: 'ageRatings',
          selected: draft.ageRatings,
          onToggle: (value) => _toggle(draft.ageRatings, value),
        ),
      ),
  ];

  /// The small groups two to a row where there is room, then year and
  /// genres the full width: their lists are long.
  Widget _cards(
    BuildContext context,
    ProviderSearchFilterOptions options,
    Set<String> shownTags,
  ) {
    final draft = _draft;
    final allYears = _expanded('year');
    final allTags = _expanded('tags');
    final viewport = MediaQuery.sizeOf(context);
    final nominalYearColumns =
        appLayoutsAvailable(context) || viewport.width > viewport.height
        ? 10
        : 5;
    final tagValues = shownTags.toList(growable: false);

    return LayoutBuilder(
      builder: (context, constraints) {
        // The list's own padding comes off the width first.
        final width = constraints.maxWidth - 24;
        final textScaler = MediaQuery.textScalerOf(context);
        final largeType = textScaler.scale(12.5) > 16.25;
        final twoColumns = width >= (largeType ? 520 : 330);
        final small = _summaryCards(options, draft, paintSurface: !twoColumns);
        // Preserve the five/ten-column layout at normal sizes. Reserve enough
        // width for four digits, both chip insets and the 6dp inter-cell gap.
        final minimumYearWidth = textScaler.scale(12.5) * 2.8 + 28;
        final yearsPerRow = largeType
            ? ((width - 24 + 6) / minimumYearWidth).floor().clamp(
                1,
                nominalYearColumns,
              )
            : nominalYearColumns;
        final years = allYears
            ? options.years
            : options.years.take(yearsPerRow).toList(growable: false);
        // Years picked beyond the first few stay in view.
        final shownYears = <String>[
          ...years,
          for (final year in draft.years)
            if (!years.contains(year) && options.years.contains(year)) year,
        ];
        return ListView(
          key: const ValueKey<String>('filterCards'),
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
          children: [
            // Two to a row, each pair as tall as its taller card, so no
            // gap opens under the shorter one.
            if (twoColumns)
              for (var i = 0; i < small.length; i += 2)
                Padding(
                  padding: EdgeInsets.only(
                    bottom: i + 2 < small.length ? 8 : 0,
                  ),
                  child: _FilterCardPair(
                    first: small[i],
                    second: i + 1 < small.length ? small[i + 1] : null,
                  ),
                )
            else
              for (final card in small)
                Padding(padding: const EdgeInsets.only(bottom: 8), child: card),
            if (options.years.isNotEmpty) ...[
              const SizedBox(height: 8),
              _FilterCard(
                key: const ValueKey<String>('filterCard-year'),
                title: _t('Release year', 'سنة الإصدار'),
                multiple: !options.singleSelection,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Start with one row; expansion keeps the same column count.
                    _expandableChoices(
                      key: const ValueKey<String>(
                        'filter-year-size-transition',
                      ),
                      child: _ChipWrap(
                        values: shownYears,
                        selected: draft.years,
                        columns: yearsPerRow,
                        onToggle: (value) => _toggle(
                          draft.years,
                          value,
                          single: options.singleSelection,
                        ),
                      ),
                    ),
                    if (options.years.length > yearsPerRow)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            minimumSize: const Size(0, 34),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: () => _toggleGroup('year'),
                          child: Text(
                            allYears
                                ? _t('Show less', 'عرض أقل')
                                : _t('Show more', 'عرض المزيد'),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            if (options.studios.isNotEmpty) ...[
              const SizedBox(height: 8),
              _buildExpandableChipCard(
                cardKey: 'studio',
                title: appText(
                  context,
                  english: 'Studios',
                  arabic: 'الاستوديوهات',
                ),
                values: options.studios,
                selected: draft.studios,
                inferLabelDirection: true,
                previewCount: 5,
                oneRowPreview: true,
                single: true,
                moreLabel: appText(
                  context,
                  english: 'Show more',
                  arabic: 'عرض المزيد',
                ),
                lessLabel: appText(
                  context,
                  english: 'Show less',
                  arabic: 'عرض أقل',
                ),
              ),
            ],
            for (final (key, title, values, selected) in [
              (
                'source',
                _t('Source', 'المصدر'),
                options.sources,
                draft.sources,
              ),
              (
                'version',
                _t('Version', 'النسخة'),
                options.versions,
                draft.versions,
              ),
            ])
              if (values.isNotEmpty) ...[
                const SizedBox(height: 8),
                _buildExpandableChipCard(
                  cardKey: key,
                  title: title,
                  values: values,
                  selected: selected,
                  previewCount: 8,
                  single: true,
                  moreLabel: _t('Show all', 'عرض الكل'),
                ),
              ],
            if (options.genres.isNotEmpty) ...[
              const SizedBox(height: 8),
              _FilterCard(
                key: const ValueKey<String>('filterCard-genres'),
                title: _t('Genres', 'التصنيفات'),
                multiple: true,
                child: _ChipWrap(
                  values: options.genres,
                  group: 'genres',
                  selected: draft.genres,
                  onToggle: (value) => _toggle(draft.genres, value),
                ),
              ),
            ],
            if (options.tags.isNotEmpty) ...[
              const SizedBox(height: 8),
              _FilterCard(
                key: const ValueKey<String>('filterCard-tags'),
                title: _t('Tags', 'الوسوم'),
                multiple: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _ChipWrap(
                      values: tagValues,
                      group: 'tags',
                      selected: draft.tags,
                      onToggle: (value) => _toggle(draft.tags, value),
                    ),
                    if (options.tags.length > 24)
                      TextButton(
                        key: const ValueKey<String>('filter-tags-more'),
                        onPressed: () => _toggleGroup('tags'),
                        child: Text(
                          allTags
                              ? _t('Show less', 'عرض أقل')
                              : _t('Show more', 'عرض المزيد'),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  static Set<String> _projectChipValues(
    List<String> values,
    Set<String> selected, {
    required int previewCount,
    required bool expanded,
  }) {
    final shown = <String>{...(expanded ? values : values.take(previewCount))};
    // Expanded groups already contain every offered option. Only a
    // selected value outside the collapsed preview needs a full lookup.
    if (!expanded) {
      for (final value in selected) {
        if (!shown.contains(value) && values.contains(value)) shown.add(value);
      }
    }
    return shown;
  }

  Widget _buildExpandableChipCard({
    required String cardKey,
    required String title,
    required List<String> values,
    required Set<String> selected,
    required int previewCount,
    bool oneRowPreview = false,
    bool single = false,
    bool inferLabelDirection = false,
    String? moreLabel,
    String? lessLabel,
  }) {
    final expanded = _expanded(cardKey);
    Widget choices(List<String> shown, {required bool canExpand}) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _expandableChoices(
          child: _ChipWrap(
            values: shown,
            group: switch (cardKey) {
              'source' => 'sources',
              'version' => 'versions',
              _ => cardKey,
            },
            selected: selected,
            inferLabelDirection: inferLabelDirection,
            onToggle: (value) => _toggle(selected, value, single: single),
          ),
        ),
        if (canExpand)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Semantics(
              expanded: expanded,
              child: TextButton(
                key: ValueKey<String>('filter-$cardKey-more'),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: const Size(0, 34),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => _toggleGroup(cardKey),
                child: Text(
                  expanded
                      ? (lessLabel ?? _t('Show less', 'عرض أقل'))
                      : (moreLabel ?? _t('Show more', 'عرض المزيد')),
                ),
              ),
            ),
          ),
      ],
    );

    return _FilterCard(
      key: ValueKey<String>('filterCard-$cardKey'),
      title: title,
      multiple: !single,
      child: oneRowPreview
          ? LayoutBuilder(
              builder: (context, constraints) {
                if (expanded && values.length > previewCount) {
                  return choices(values, canExpand: true);
                }
                final preview = _singleRowChipValues(
                  context,
                  values,
                  selected,
                  width: constraints.maxWidth,
                  limit: previewCount,
                  inferLabelDirection: inferLabelDirection,
                );
                return choices(
                  expanded ? values : preview,
                  canExpand: preview.length < values.length,
                );
              },
            )
          : choices(
              _projectChipValues(
                values,
                selected,
                previewCount: previewCount,
                expanded: expanded,
              ).toList(growable: false),
              canExpand: values.length > previewCount,
            ),
    );
  }

  /// The big Apply bar along the bottom.
  Widget _applyBar(BuildContext context, int count, {required bool enabled}) {
    final colors = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: double.infinity,
            minHeight: 50,
          ),
          child: FilledButton(
            key: const ValueKey<String>('filterApply'),
            onPressed: enabled ? _apply : null,
            style: FilledButton.styleFrom(
              backgroundColor: colors.primary,
              foregroundColor: colors.onPrimary,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            child: Text(
              count > 0
                  ? '${_t('Apply', 'تطبيق')} ($count)'
                  : _t('Apply', 'تطبيق'),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final viewport = MediaQuery.sizeOf(context);
    // A phone gets the whole screen; anything larger a tall window.
    final phone = viewport.shortestSide < 600;
    final category = _category;
    // The opening category already arrived before the route was shown. A
    // completed Future here would rebuild the same cards again on completion.
    final hasInitialOptions = category == null || category == widget.category;

    final body = Material(
      color: colors.surface,
      child: FutureBuilder<ProviderSearchFilterOptions>(
        // Picking a category loads its filters once; the cards wait for
        // them rather than showing the last category's.
        key: ValueKey<String?>(category),
        future: hasInitialOptions ? null : _optionsOf(category),
        builder: (context, snapshot) {
          final options = hasInitialOptions ? widget.options : snapshot.data;
          _shownOptions = options;
          // A projection already contains every valid selected tag, even
          // when those tags are beyond the collapsed preview. Count from
          // that same set rather than searching the complete list again.
          final shownTags = options == null
              ? null
              : options.tags.isEmpty
              ? const <String>{}
              : _projectChipValues(
                  options.tags,
                  _draft.tags,
                  previewCount: 24,
                  expanded: _expanded('tags'),
                );
          final count = options == null ? 0 : _selectedCount(shownTags);
          final loading =
              options == null &&
              snapshot.connectionState != ConnectionState.done;
          final hasFilters = options != null && !options.isEmpty;
          return SafeArea(
            bottom: false,
            child: Column(
              children: [
                _header(context, count),
                if (widget.categories.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: _categoryStrip(context),
                  ),
                Expanded(
                  child: loading
                      ? const Center(child: CircularProgressIndicator())
                      : snapshot.hasError
                      ? Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Semantics(
                                  liveRegion: true,
                                  child: M3FeedbackPill(
                                    message: _t(
                                      'Could not load filters',
                                      'تعذر تحميل الفلاتر',
                                    ),
                                    type: ToastType.error,
                                    blurBackdrop: false,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                FilledButton.tonalIcon(
                                  key: const ValueKey<String>('filterRetry'),
                                  onPressed: () => setState(() {
                                    _optionsByCategory.remove(_category);
                                  }),
                                  icon: const Icon(Icons.refresh_rounded),
                                  label: Text(_t('Retry', 'إعادة المحاولة')),
                                ),
                              ],
                            ),
                          ),
                        )
                      : hasFilters
                      ? _cards(context, options, shownTags!)
                      : _noFiltersNote(context),
                ),
                _applyBar(
                  context,
                  count,
                  enabled: options != null && !_seasonRequiresYear(options),
                ),
              ],
            ),
          );
        },
      ),
    );

    if (widget.asSheet) {
      return ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        child: Stack(
          children: [
            body,
            // The handle, over the space above the header.
            PositionedDirectional(
              top: MediaQuery.paddingOf(context).top + 4,
              start: 0,
              end: 0,
              child: Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colors.onSurfaceVariant.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }
    if (phone) return Dialog.fullscreen(child: body);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 720,
          maxHeight: (viewport.height * 0.86).clamp(320.0, 900.0),
        ),
        child: body,
      ),
    );
  }
}

/// Opens the filters as a phone's sheet: up from the bottom to fill the
/// screen, dragged or swiped back down to close, as the library's filters.
/// [builder] gives the [ProviderSearchFilterDialog], with `asSheet` set.
Future<ProviderSearchFilters?> showProviderSearchFilterSheet({
  required BuildContext context,
  required WidgetBuilder builder,
}) {
  final media = MediaQuery.of(context);
  final height = media.size.height - media.padding.top;
  // Drag start/end rebuilds BottomSheet, and each movement shifts its paint.
  // Keep the content stable through both; Builder still tracks route theme
  // and locale changes in its own context.
  final surface = SizedBox(
    height: height,
    child: RepaintBoundary(child: Builder(builder: builder)),
  );
  return showModalBottomSheet<ProviderSearchFilters>(
    context: context,
    isScrollControlled: true,
    useRootNavigator: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.5),
    constraints: const BoxConstraints(),
    builder: (_) => surface,
  );
}

BoxDecoration _filterCardSurface(ColorScheme colors) => BoxDecoration(
  color: colors.surfaceContainerHigh,
  borderRadius: BorderRadius.circular(16),
);

/// Keep paired surfaces the same height without measuring the chips twice.
class _FilterCardPair extends StatelessWidget {
  const _FilterCardPair({required this.first, required this.second});

  final Widget first;
  final Widget? second;

  @override
  Widget build(BuildContext context) {
    final surface = _filterCardSurface(Theme.of(context).colorScheme);
    return Stack(
      children: [
        Positioned.fill(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: DecoratedBox(decoration: surface)),
              const SizedBox(width: 8),
              Expanded(
                child: second == null
                    ? const SizedBox.shrink()
                    : DecoratedBox(decoration: surface),
              ),
            ],
          ),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: first),
            const SizedBox(width: 8),
            Expanded(child: second ?? const SizedBox.shrink()),
          ],
        ),
      ],
    );
  }
}

/// One group of choices on its own card, a title above, "multiple" beside
/// it where several can be picked.
class _FilterCard extends StatelessWidget {
  const _FilterCard({
    super.key,
    required this.title,
    required this.child,
    this.multiple = false,
    this.note,
    this.paintSurface = true,
  });

  final String title;
  final Widget child;
  final bool multiple;
  final String? note;
  final bool paintSurface;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: paintSurface ? _filterCardSurface(colors) : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (multiple) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(50),
                  ),
                  child: Text(
                    appText(context, english: 'Multiple', arabic: 'متعدد'),
                    style: TextStyle(
                      fontSize: 11,
                      color: colors.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          child,
          if (note != null) ...[
            const SizedBox(height: 8),
            Text(
              note!,
              style: TextStyle(
                fontSize: 12,
                color: colors.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

const _chipGap = 6.0;
const _chipPadding = EdgeInsets.symmetric(horizontal: 11, vertical: 6);
const _chipLabel = TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500);
const _activeChipLabel = TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700);

/// Fit whole pills at their displayed text size. Measure only the short
/// initial slice and a possible selected name, never the full studio list.
List<String> _singleRowChipValues(
  BuildContext context,
  List<String> values,
  Set<String> selected, {
  required double width,
  required int limit,
  required bool inferLabelDirection,
}) {
  final direction = Directionality.of(context);
  final painter = TextPainter(
    textScaler: MediaQuery.textScalerOf(context),
    locale: Localizations.maybeLocaleOf(context),
    maxLines: 1,
  );
  // Material supplies bodyMedium to each pill's Text. Mirror that font and
  // the platform's text spacing overrides when deciding which pills fit.
  final base = Theme.of(context).textTheme.bodyMedium!.copyWith(
    letterSpacing: MediaQuery.maybeLetterSpacingOverrideOf(context),
    wordSpacing: MediaQuery.maybeWordSpacingOverrideOf(context),
  );
  final active = base.merge(_activeChipLabel);
  final forceBold = MediaQuery.boldTextOf(context);
  final inactive = forceBold ? active : base.merge(_chipLabel);

  double labelWidth(String value, TextStyle style) {
    painter.text = TextSpan(text: value, style: style);
    painter.layout();
    return painter.didExceedMaxLines ? double.infinity : painter.width;
  }

  double chipWidth(String value) {
    painter.textDirection = inferLabelDirection
        ? catalogTextDirection(value, fallback: direction)
        : direction;
    final emphasized = labelWidth(value, active);
    // Keep room for both weights so selecting a visible pill does not
    // cause it, or one of its neighbors, to disappear.
    final normal = forceBold ? emphasized : labelWidth(value, inactive);
    return (emphasized > normal ? emphasized : normal) +
        _chipPadding.horizontal;
  }

  try {
    String? pinned;
    var used = 0.0;
    for (final chosen in selected) {
      if (!values.contains(chosen)) continue;
      final size = chipWidth(chosen);
      if (size <= width) {
        pinned = chosen;
        used = size;
      }
      break;
    }

    final preview = <String>[];
    var count = pinned == null ? 0 : 1;
    for (final value in values.take(limit)) {
      if (value == pinned) {
        preview.add(value);
      } else if (count < limit) {
        final next = used + (count == 0 ? 0.0 : _chipGap) + chipWidth(value);
        if (next <= width) {
          preview.add(value);
          used = next;
          count++;
        }
      }
    }
    if (pinned != null && !preview.contains(pinned)) preview.add(pinned);
    return preview;
  } finally {
    painter.dispose();
  }
}

/// Choices as pills that wrap onto as many lines as they need.
class _ChipWrap extends StatefulWidget {
  const _ChipWrap({
    required this.values,
    required this.selected,
    required this.onToggle,
    this.columns,
    this.group = '',
    this.inferLabelDirection = false,
  });

  final List<String> values;
  final Set<String> selected;
  final ValueChanged<String> onToggle;
  final bool inferLabelDirection;
  final String group;

  /// Equal-width rows of this many instead of wrapping by length.
  final int? columns;

  @override
  State<_ChipWrap> createState() => _ChipWrapState();
}

class _ChipWrapState extends State<_ChipWrap> {
  // Collapsed groups are small. Only retain a rendered snapshot for long
  // groups, such as a 282-option expanded Studio picker.
  static const int _cacheThreshold = 40;
  ({
    List<String> values,
    Set<String> selected,
    List<Widget> pills,
    Widget layout,
    TextStyle inactiveLabel,
    TextStyle activeLabel,
    Color activeFill,
    StadiumBorder activeShape,
    ColorScheme colors,
    int? columns,
    TextDirection? labelFallback,
    bool english,
    String group,
  })?
  _previous;

  @override
  Widget build(BuildContext context) {
    final values = widget.values;
    final selected = widget.selected;
    final perRow = widget.columns;
    // Keep RTL chip ordering while a Latin studio name retains its punctuation.
    final labelFallback = widget.inferLabelDirection
        ? Directionality.of(context)
        : null;
    final colors = Theme.of(context).colorScheme;
    final cache = values.length >= _cacheThreshold;
    final previous = _previous;
    final english = appUsesEnglish(context);
    final group = widget.group;
    final reusable =
        cache &&
        previous != null &&
        perRow == previous.columns &&
        labelFallback == previous.labelFallback &&
        english == previous.english &&
        group == previous.group &&
        colors == previous.colors &&
        listEquals(values, previous.values);
    if (reusable && setEquals(selected, previous.selected)) {
      return previous.layout;
    }

    final compact = (perRow ?? 0) >= 10;
    final insets = compact
        ? const EdgeInsets.symmetric(horizontal: 4, vertical: 6)
        : _chipPadding;
    // Reused pills and newly changed pills must share the same appearance
    // objects for a stable palette. Small groups keep the lazy build path.
    late final inactiveLabel = reusable
        ? previous.inactiveLabel
        : _chipLabel.copyWith(color: colors.onSurface);
    late final activeLabel = reusable
        ? previous.activeLabel
        : _activeChipLabel.copyWith(color: colors.primary);
    late final activeFill = reusable
        ? previous.activeFill
        : colors.primary.withValues(alpha: 0.18);
    late final activeShape = reusable
        ? previous.activeShape
        : StadiumBorder(
            side: BorderSide(color: colors.primary.withValues(alpha: 0.6)),
          );

    Widget chip(String value, bool on) {
      final display = searchFilterDisplayLabel(context, group, value);
      final label = Text(
        display,
        // Studios and other names can share a long prefix. Keep the
        // distinguishing suffix visible even without hover or long press.
        maxLines: perRow == null ? null : 1,
        textAlign: TextAlign.center,
        textDirection: labelFallback == null
            ? null
            : catalogTextDirection(display, fallback: labelFallback),
        overflow: perRow == null ? TextOverflow.visible : TextOverflow.ellipsis,
        style: on ? activeLabel : inactiveLabel,
      );

      return Material(
        key: ValueKey<String>('filterChip-$value'),
        color: on ? activeFill : colors.surfaceContainerHighest,
        shape: on
            ? activeShape
            : const StadiumBorder(side: BorderSide(color: Colors.transparent)),
        child: MergeSemantics(
          child: Semantics(
            selected: on,
            button: true,
            child: InkWell(
              customBorder: const StadiumBorder(),
              // Reused pills still invoke the latest owner callback.
              onTap: () => widget.onToggle(value),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: insets,
                  child: Align(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: compact
                        ? FittedBox(fit: BoxFit.scaleDown, child: label)
                        : label,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (!cache) {
      _previous = null;
      Widget pillAt(int index) {
        final value = values[index];
        return chip(value, selected.contains(value));
      }

      return perRow == null
          ? _wrap([
              for (var index = 0; index < values.length; index++) pillAt(index),
            ])
          : _rows(values.length, perRow, pillAt);
    }

    final pills = List<Widget>.generate(values.length, (index) {
      final value = values[index];
      final on = selected.contains(value);
      if (reusable && previous.selected.contains(value) == on) {
        return previous.pills[index];
      }
      return chip(value, on);
    }, growable: false);
    final layout = perRow == null
        ? _wrap(pills)
        : _rows(pills.length, perRow, (index) => pills[index]);
    // The dialog mutates the chosen sets in place. Keep a snapshot instead
    // of comparing the next selection to the same live set.
    _previous = (
      values: reusable
          ? previous.values
          : List<String>.of(values, growable: false),
      selected: Set<String>.of(selected),
      pills: pills,
      layout: layout,
      inactiveLabel: inactiveLabel,
      activeLabel: activeLabel,
      activeFill: activeFill,
      activeShape: activeShape,
      colors: colors,
      columns: perRow,
      labelFallback: labelFallback,
      english: english,
      group: group,
    );
    return layout;
  }

  Widget _wrap(List<Widget> pills) =>
      Wrap(spacing: _chipGap, runSpacing: _chipGap, children: pills);

  Widget _rows(int count, int perRow, Widget Function(int) pillAt) {
    return Column(
      children: [
        for (var i = 0; i < count; i += perRow)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : _chipGap),
            child: Row(
              children: [
                for (var j = i; j < i + perRow; j++) ...[
                  if (j > i) const SizedBox(width: _chipGap),
                  Expanded(
                    child: j < count ? pillAt(j) : const SizedBox.shrink(),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

class _CategoryPill extends StatelessWidget {
  final ProviderSearchFilterCategory category;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;
  final bool showIcon;

  const _CategoryPill({
    super.key,
    required this.category,
    required this.selected,
    required this.accent,
    required this.onTap,
    this.showIcon = true,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final foreground = selected ? accent : colors.onSurfaceVariant;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected
            ? accent.withValues(alpha: 0.16)
            : colors.onSurface.withValues(alpha: 0.05),
        shape: StadiumBorder(
          side: BorderSide(
            color: selected
                ? accent.withValues(alpha: 0.55)
                : colors.onSurfaceVariant.withValues(alpha: 0.14),
          ),
        ),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
            // A long name shrinks to fit rather than pushing the row wider.
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (showIcon) ...[
                    Icon(category.icon, size: 15, color: foreground),
                    const SizedBox(width: 5),
                  ],
                  Text(
                    category.label,
                    maxLines: 1,
                    style: TextStyle(
                      color: foreground,
                      fontSize: 12.5,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
