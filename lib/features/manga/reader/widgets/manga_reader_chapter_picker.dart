import 'package:flutter/material.dart';

import '../../../../core/domain/entity/manga.dart';
import '../../../../core/utils/digit_normalization.dart';
import '../../../../l10n/generated/app_localizations.dart';

/// Start at the current chapter, even when individual rows wrap to different
/// heights. Building two lazy slivers at the seam does not measure, allocate
/// or scroll through all preceding chapters just to find the current one.
class MangaReaderChapterPicker extends StatelessWidget {
  const MangaReaderChapterPicker({
    super.key,
    required this.chapters,
    required this.currentIndex,
  });
  final List<MangaChapter> chapters;
  final int currentIndex;

  static const _tail = ValueKey('reader-current-chapter-sliver');
  static final _numberedTitle = RegExp(
    r'^((?:الفصل|فصل|chapter|ch\.)\s*[:#]?\s*)?'
    r'([+-]?\p{Nd}+(?:[.,٫]\p{Nd}+)?)'
    r'(?![\p{L}\p{Nd}]|[.,٫]\p{Nd})',
    caseSensitive: false,
    unicode: true,
  );

  static String? _spokenName(
    String title,
    double? number, {
    required bool english,
  }) {
    if (number == null || !number.isFinite) return null;
    final trimmed = title.trim();
    final match = _numberedTitle.firstMatch(trimmed);
    // A volume, year or part in a title is not the chapter identifier.
    // Avoid repeating the number only for an explicit matching chapter
    // prefix or a title that consists entirely of that number.
    if (match != null && (match[1] != null || match.end == trimmed.length)) {
      final written = normalizeLocalizedDigits(match[2]!)
          .replaceAll(',', '.')
          .replaceAll('٫', '.');
      if (double.tryParse(written) == number) return null;
    }
    final label = number == number.truncateToDouble() ? number.toInt() : number;
    return english ? 'Chapter $label, $title' : 'الفصل $label، $title';
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final route = ModalRoute.of(context);
    final l10n = AppLocalizations.of(context);
    final selectedBackground = colors.primary.withValues(alpha: 0.13);

    Widget row(int i) {
      final chapter = chapters[i];
      final title = chapter.displayName;
      final selected = i == currentIndex;
      return ListTile(
        selected: selected,
        autofocus: selected,
        selectedColor: colors.onSurface,
        selectedTileColor: selectedBackground,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(12)),
        ),
        trailing: selected ? const Icon(Icons.menu_book_rounded) : null,
        title: Text(
          title,
          semanticsLabel: _spokenName(
            title,
            chapter.number,
            english: l10n?.localeName == 'en',
          ),
        ),
        onTap: () {
          // A second activation during dismissal must not pop the reader
          // below this sheet (or another route placed above it).
          if (context.mounted && route?.isCurrent == true) {
            Navigator.pop(context, chapter);
          }
        },
      );
    }

    final heading = Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 8),
        child: Text(
          l10n?.chapters ?? 'الفصول',
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ),
    );
    if (chapters.length <= 3) {
      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              heading,
              for (var i = 0; i < chapters.length; i++) row(i),
            ],
          ),
        ),
      );
    }
    // At the last chapter, pin the seam *after* that row at the bottom. A
    // partially filled forward sliver would leave a blank section below it.
    final atEnd = currentIndex == chapters.length - 1;
    final pivot = atEnd
        ? chapters.length
        : currentIndex.clamp(0, chapters.length - 1);
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          heading,
          Flexible(
            child: CustomScrollView(
              center: _tail,
              anchor: atEnd
                  ? 1
                  : pivot == 0
                  ? 0
                  : 0.3,
              semanticChildCount: chapters.length,
              slivers: [
                if (pivot > 0)
                  SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (_, i) => row(pivot - i - 1),
                      childCount: pivot,
                      semanticIndexCallback: (_, i) => pivot - i - 1,
                    ),
                  ),
                SliverList(
                  key: _tail,
                  delegate: SliverChildBuilderDelegate(
                    (_, i) => row(pivot + i),
                    childCount: chapters.length - pivot,
                    semanticIndexOffset: pivot,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
