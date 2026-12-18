import 'package:flutter/material.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/utils/catalog_title.dart';
import '../../../../core/utils/catalog_vocabulary.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/details_information_grid.dart';

class MangaInformationSection extends StatelessWidget {
  const MangaInformationSection({super.key, required this.item});

  final MultimediaItem item;

  String? _clean(Object? raw) {
    final value = raw?.toString().trim() ?? '';
    if (value.isEmpty) return null;
    final normalized = value.toLowerCase();
    if (normalized == 'null' ||
        normalized == 'n/a' ||
        normalized == 'none' ||
        normalized == 'unknown' ||
        value == '?' ||
        value == '؟') {
      return null;
    }
    return value;
  }

  String? _statusLabel(BuildContext context) {
    final raw = _clean(item.syncData?['awState']);
    if (raw != null) {
      return appUsesEnglish(context)
          ? catalogEnglishLabel('statuses', raw)
          : raw;
    }
    return switch (item.status) {
      ShowStatus.ongoing => appText(
        context,
        english: 'Ongoing',
        arabic: 'مستمر',
      ),
      ShowStatus.completed => appText(
        context,
        english: 'Completed',
        arabic: 'مكتمل',
      ),
      ShowStatus.upcoming => appText(
        context,
        english: 'Upcoming',
        arabic: 'قادم',
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final sync = item.syncData ?? const <String, String>{};
    final entries = <({String label, String value, bool wrapValue})>[];

    void add(String ar, String en, Object? raw, {bool wrapValue = false}) {
      final value = _clean(raw);
      if (value == null) return;
      entries.add((
        label: appText(context, english: en, arabic: ar),
        value: value,
        wrapValue: wrapValue,
      ));
    }

    final type = _clean(item.catalogType ?? sync['awType']);
    final english = appUsesEnglish(context);
    add(
      'النوع',
      'Type',
      english && type != null ? catalogEnglishLabel('types', type) : type,
    );
    add('السنة', 'Year', item.year ?? sync['awYear']);
    add('الحالة', 'Status', _statusLabel(context));
    add(
      'العنوان الإنجليزي',
      'English title',
      english
          ? catalogEnglishTitle(item)
          : _clean(sync['englishTitle']) ?? sync['awEnglishTitle'],
      wrapValue: true,
    );

    if (entries.isEmpty) return const SizedBox.shrink();

    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return buildDetailsInformationGrid(
      surface: colors.surfaceContainerHighest,
      outline: colors.outlineVariant,
      entries: entries,
      buildCell: (entry) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            entry.label,
            style: textTheme.titleSmall?.copyWith(
              color: colors.onSurface,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            entry.value,
            maxLines: entry.wrapValue ? null : 2,
            overflow: entry.wrapValue
                ? TextOverflow.visible
                : TextOverflow.ellipsis,
            style: textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
              height: 1.25,
            ),
          ),
        ],
      ),
    );
  }
}
