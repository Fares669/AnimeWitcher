import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:flutter/material.dart';

import '../../../../core/extensions/base_provider.dart';
import '../../../../core/navigation/app_layout_style.dart';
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
  late Set<String> _statuses;
  late Set<String> _types;
  late Set<String> _ageRatings;
  late Set<String> _countries;
  late Set<String> _years;
  late Set<String> _seasons;
  late Set<String> _genres;
  late Set<String> _studios;
  late Set<String> _sources;
  late Set<String> _versions;
  late Set<String> _tags;
  String? _category;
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

  String _t(String english, String arabic) => arabic;

  bool _seasonRequiresYear(ProviderSearchFilterOptions options) =>
      options.years.isNotEmpty &&
      _seasons.any(options.seasons.contains) &&
      !_years.any(options.years.contains);

  @override
  void initState() {
    super.initState();
    _statuses = {...widget.initialValue.statuses};
    _types = {...widget.initialValue.types};
    _ageRatings = {...widget.initialValue.ageRatings};
    _countries = {...widget.initialValue.countries};
    _years = {...widget.initialValue.years};
    _seasons = {...widget.initialValue.seasons};
    _genres = {...widget.initialValue.genres};
    _studios = {...widget.initialValue.studios};
    _sources = {...widget.initialValue.sources};
    _versions = {...widget.initialValue.versions};
    _tags = {...widget.initialValue.tags};
    _category = widget.category;
    if (_category != null) {
      _optionsByCategory[_category!] = Future.value(widget.options);
    }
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

  void _toggleCountry(String value) {
    setState(() {
      if (_countries.contains(value)) {
        _countries.clear();
      } else {
        _countries
          ..clear()
          ..add(value);
      }
    });
  }

  void _toggleSeason(String value) {
    setState(() {
      if (_seasons.contains(value)) {
        _seasons.clear();
      } else {
        _seasons
          ..clear()
          ..add(value);
      }
    });
  }

  void _clearAll() {
    setState(() {
      _statuses.clear();
      _types.clear();
      _ageRatings.clear();
      _countries.clear();
      _years.clear();
      _seasons.clear();
      _genres.clear();
      _studios.clear();
      _sources.clear();
      _versions.clear();
      _tags.clear();
    });
  }

  /// The filters of the category on screen, once they have loaded.
  ProviderSearchFilterOptions? _shownOptions;

  /// What is chosen, kept to what the category on screen offers: choices
  /// carried over from another category (an anime type, say, on manga)
  /// would otherwise filter out everything while showing nowhere.
  ProviderSearchFilters get _value {
    final options = _shownOptions;
    Set<String> keep(Set<String> chosen, List<String>? offered) =>
        offered == null ? {...chosen} : chosen.where(offered.contains).toSet();
    return ProviderSearchFilters(
      statuses: keep(_statuses, options?.statuses),
      types: keep(_types, options?.types),
      ageRatings: keep(_ageRatings, options?.ageRatings),
      countries: keep(_countries, options?.countries),
      years: keep(_years, options?.years),
      seasons: keep(_seasons, options?.seasons),
      genres: keep(_genres, options?.genres),
      tags: keep(_tags, options?.tags),
      studios: keep(_studios, options?.studios),
      sources: keep(_sources, options?.sources),
      versions: keep(_versions, options?.versions),
      sort: widget.initialValue.sort,
    );
  }

  // Painting the controls only needs a count. Keep the independent sets
  // in _value for Apply, not for every dialog build.
  int _selectedCount(Set<String>? shownTags) {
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

    return countOffered(_statuses, options?.statuses) +
        countOffered(_types, options?.types) +
        countOffered(_ageRatings, options?.ageRatings) +
        countOffered(_countries, options?.countries) +
        countOffered(_years, options?.years) +
        countOffered(_seasons, options?.seasons) +
        countOffered(_genres, options?.genres) +
        countOffered(_tags, shownTags ?? options?.tags) +
        countOffered(_studios, options?.studios) +
        countOffered(_sources, options?.sources) +
        countOffered(_versions, options?.versions);
  }

  /// Back on the left, the title between, reset on the right — in either
  /// reading direction.
  Widget _header(BuildContext context, int count) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final compactHeader =
        MediaQuery.sizeOf(context).width < 600 &&
        MediaQuery.textScalerOf(context).scale(16) > 21;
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

  /// The small groups two to a row where there is room, then year and
  /// genres the full width: their lists are long.
  Widget _cards(
    BuildContext context,
    ProviderSearchFilterOptions options,
    Set<String> shownTags,
  ) {
    final allYears = _expanded('year');
    final allTags = _expanded('tags');
    final small = <Widget>[
      if (options.statuses.isNotEmpty)
        _FilterCard(
          key: const ValueKey<String>('filterCard-status'),
          title: _t('Status', 'الحالة'),
          child: _ChipWrap(
            values: options.statuses,
            selected: _statuses,
            onToggle: (value) =>
                _toggle(_statuses, value, single: options.singleSelection),
          ),
        ),
      if (options.types.isNotEmpty)
        _FilterCard(
          key: const ValueKey<String>('filterCard-type'),
          title: _t('Type', 'النوع'),
          child: _ChipWrap(
            values: options.types,
            selected: _types,
            onToggle: (value) =>
                _toggle(_types, value, single: options.singleSelection),
          ),
        ),
      if (options.seasons.isNotEmpty)
        _FilterCard(
          key: const ValueKey<String>('filterCard-season'),
          title: _t('Season', 'الموسم'),
          note: _seasonRequiresYear(options)
              ? _t('Choose a year with the season', 'اختر سنة مع الموسم')
              : null,
          child: _ChipWrap(
            values: options.seasons,
            selected: _seasons,
            onToggle: _toggleSeason,
          ),
        ),
      if (options.countries.isNotEmpty)
        _FilterCard(
          key: const ValueKey<String>('filterCard-country'),
          title: _t('Country of origin', 'بلد المنشأ'),
          child: _ChipWrap(
            values: options.countries,
            selected: _countries,
            onToggle: _toggleCountry,
          ),
        ),
      if (options.ageRatings.isNotEmpty)
        _FilterCard(
          key: const ValueKey<String>('filterCard-age'),
          title: _t('Age rating', 'التصنيف العمري'),
          child: _ChipWrap(
            values: options.ageRatings,
            selected: _ageRatings,
            onToggle: (value) => _toggle(_ageRatings, value),
          ),
        ),
    ];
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
          for (final year in _years)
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
                  child: IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: small[i]),
                        const SizedBox(width: 8),
                        Expanded(
                          child: i + 1 < small.length
                              ? small[i + 1]
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ),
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
                        selected: _years,
                        columns: yearsPerRow,
                        onToggle: (value) => _toggle(
                          _years,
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
            for (final (key, title, values, selected) in [
              ('studio', 'الاستوديو', options.studios, _studios),
              ('source', 'المصدر', options.sources, _sources),
              ('version', 'النسخة', options.versions, _versions),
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
                  selected: _genres,
                  onToggle: (value) => _toggle(_genres, value),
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
                      selected: _tags,
                      onToggle: (value) => _toggle(_tags, value),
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
    bool single = false,
    String? moreLabel,
  }) {
    final expanded = _expanded(cardKey);
    final shown = _projectChipValues(
      values,
      selected,
      previewCount: previewCount,
      expanded: expanded,
    ).toList(growable: false);
    return _FilterCard(
      key: ValueKey<String>('filterCard-$cardKey'),
      title: title,
      multiple: !single,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _expandableChoices(
            child: _ChipWrap(
              values: shown,
              selected: selected,
              onToggle: (value) => _toggle(selected, value, single: single),
            ),
          ),
          if (values.length > previewCount)
            Align(
              alignment: AlignmentDirectional.centerStart,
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
                      ? _t('Show less', 'عرض أقل')
                      : (moreLabel ?? _t('Show more', 'عرض المزيد')),
                ),
              ),
            ),
        ],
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

    final body = Material(
      color: colors.surface,
      child: FutureBuilder<ProviderSearchFilterOptions>(
        // Picking a category loads its filters once; the cards wait for
        // them rather than showing the last category's.
        key: ValueKey<String?>(_category),
        future: _category == null ? null : _optionsOf(_category!),
        initialData: _category == widget.category ? widget.options : null,
        builder: (context, snapshot) {
          // A dialog without categories already has its options. Do not
          // resubscribe to an immediately completed Future after each chip.
          final options = _category == null ? widget.options : snapshot.data;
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
                  _tags,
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
                                const Text(
                                  'تعذر تحميل الفلاتر',
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 8),
                                FilledButton.tonalIcon(
                                  key: const ValueKey<String>('filterRetry'),
                                  onPressed: () => setState(() {
                                    _optionsByCategory.remove(_category);
                                  }),
                                  icon: const Icon(Icons.refresh_rounded),
                                  label: const Text('إعادة المحاولة'),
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
  return showModalBottomSheet<ProviderSearchFilters>(
    context: context,
    isScrollControlled: true,
    useRootNavigator: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.5),
    constraints: const BoxConstraints(),
    builder: (context) => SizedBox(height: height, child: builder(context)),
  );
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
  });

  final String title;
  final Widget child;
  final bool multiple;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
      ),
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
                    'متعدد',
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

/// Choices as pills that wrap onto as many lines as they need.
class _ChipWrap extends StatefulWidget {
  const _ChipWrap({
    required this.values,
    required this.selected,
    required this.onToggle,
    this.columns,
  });

  final List<String> values;
  final Set<String> selected;
  final ValueChanged<String> onToggle;

  /// Equal-width rows of this many instead of wrapping by length.
  final int? columns;

  @override
  State<_ChipWrap> createState() => _ChipWrapState();
}

class _ChipWrapState extends State<_ChipWrap> {
  static const double _gap = 6;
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
  })?
  _previous;

  @override
  Widget build(BuildContext context) {
    final values = widget.values;
    final selected = widget.selected;
    final perRow = widget.columns;
    final colors = Theme.of(context).colorScheme;
    final cache = values.length >= _cacheThreshold;
    final previous = _previous;
    final reusable =
        cache &&
        previous != null &&
        perRow == previous.columns &&
        colors == previous.colors &&
        listEquals(values, previous.values);
    if (reusable && setEquals(selected, previous.selected)) {
      return previous.layout;
    }

    final compact = (perRow ?? 0) >= 10;
    final insets = compact
        ? const EdgeInsets.symmetric(horizontal: 4, vertical: 6)
        : const EdgeInsets.symmetric(horizontal: 11, vertical: 6);
    // Reused pills and newly changed pills must share the same appearance
    // objects for a stable palette. Small groups keep the lazy build path.
    late final inactiveLabel = reusable
        ? previous.inactiveLabel
        : TextStyle(
            fontSize: 12.5,
            color: colors.onSurface,
            fontWeight: FontWeight.w500,
          );
    late final activeLabel = reusable
        ? previous.activeLabel
        : TextStyle(
            fontSize: 12.5,
            color: colors.primary,
            fontWeight: FontWeight.w700,
          );
    late final activeFill = reusable
        ? previous.activeFill
        : colors.primary.withValues(alpha: 0.18);
    late final activeShape = reusable
        ? previous.activeShape
        : StadiumBorder(
            side: BorderSide(color: colors.primary.withValues(alpha: 0.6)),
          );

    Widget chip(String value, bool on) {
      final label = Text(
        value,
        // Studios and other names can share a long prefix. Keep the
        // distinguishing suffix visible even without hover or long press.
        maxLines: perRow == null ? null : 1,
        textAlign: TextAlign.center,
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
    );
    return layout;
  }

  Widget _wrap(List<Widget> pills) =>
      Wrap(spacing: _gap, runSpacing: _gap, children: pills);

  Widget _rows(int count, int perRow, Widget Function(int) pillAt) {
    return Column(
      children: [
        for (var i = 0; i < count; i += perRow)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : _gap),
            child: Row(
              children: [
                for (var j = i; j < i + perRow; j++) ...[
                  if (j > i) const SizedBox(width: _gap),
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
