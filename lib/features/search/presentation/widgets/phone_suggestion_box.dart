import 'package:flutter/material.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/fallback_poster_image.dart';
import '../../../../shared/widgets/poster_plate.dart';
import '../search_text_direction.dart';

/// On a phone, the box under the search field while it is typed in: the
/// first few results as compact rows, and a last row that runs the full
/// search, as Enter does. The search page stays in view below it.
class PhoneSuggestionBox extends StatefulWidget {
  const PhoneSuggestionBox({
    super.key,
    required this.query,
    required this.items,
    this.animation = const <MultimediaItem>[],
    this.manga = const <MultimediaItem>[],
    this.firstItemFocusNode,
    this.failure,
    required this.loading,
    required this.onOpen,
    required this.onSeeAll,
  });

  final String query;

  /// Use a new result snapshot when the contents change.
  final Iterable<MultimediaItem> items;
  final List<MultimediaItem> animation;
  final List<MultimediaItem> manga;
  final bool loading;
  final FocusNode? firstItemFocusNode;
  final Widget? failure;
  final ValueChanged<MultimediaItem> onOpen;
  final VoidCallback onSeeAll;

  @override
  State<PhoneSuggestionBox> createState() => _PhoneSuggestionBoxState();
}

class _PhoneSuggestionBoxState extends State<PhoneSuggestionBox> {
  static const int _shown = 6;
  late List<Widget> _rows = _buildRows();

  @override
  void didUpdateWidget(PhoneSuggestionBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.items, widget.items) ||
        !identical(oldWidget.animation, widget.animation) ||
        !identical(oldWidget.manga, widget.manga) ||
        oldWidget.firstItemFocusNode != widget.firstItemFocusNode) {
      _rows = _buildRows();
    }
  }

  List<Widget> _buildRows() {
    final rows = <Widget>[];
    for (final group in [widget.items, widget.animation, widget.manga]) {
      for (final item in group.take(_shown - rows.length)) {
        rows.add(
          _PhoneSuggestionRow(
            item: item,
            onOpen: _open,
            focusNode: rows.isEmpty ? widget.firstItemFocusNode : null,
          ),
        );
      }
      if (rows.length == _shown) break;
    }
    return rows;
  }

  void _open(MultimediaItem item) => widget.onOpen(item);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      key: const ValueKey<String>('phone-suggestion-box'),
      color: colors.surfaceContainerHigh,
      elevation: 12,
      shadowColor: Colors.black,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final content = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_rows.isEmpty && widget.failure != null)
                widget.failure!
              else if (_rows.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 22),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      widget.loading
                          ? appText(
                              context,
                              english: 'Searching…',
                              arabic: 'جارٍ البحث…',
                            )
                          : appText(
                              context,
                              english: 'No results found',
                              arabic: 'لم يتم العثور على نتائج',
                            ),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colors.onSurfaceVariant),
                    ),
                  ),
                )
              else
                ..._rows,
            ],
          );
          const footerInset = 16.0;
          final scaler = MediaQuery.textScalerOf(context);
          // Under extreme insets there may not be room even for a fixed footer.
          // Let the entire panel scroll instead of clipping the focused field.
          final compact = constraints.maxHeight < 60 + scaler.scale(18) * 2;
          final footerFont = DefaultTextStyle.of(context).style.fontSize ?? 14;
          final iconWidth = IconTheme.of(context).size ?? 24;
          final labelWidth = constraints.maxWidth - 2 * footerInset - iconWidth;
          // Keep the command readable before its redundant query echo. The
          // search box still displays that query, and semantics names it.
          final wrapAction = labelWidth < 12 * scaler.scale(footerFont);
          final fullLabel = appText(
            context,
            english: 'All results for "${widget.query}"',
            arabic: 'عرض كل النتائج لـ "${widget.query}"',
          );
          final seeAll = InkWell(
            key: const ValueKey<String>('phone-suggestion-see-all'),
            focusNode: _rows.isEmpty && widget.failure == null
                ? widget.firstItemFocusNode
                : null,
            onTap: widget.onSeeAll,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: footerInset,
                  vertical: compact && wrapAction ? 5 : 13,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        wrapAction
                            ? appText(
                                context,
                                english: 'All results',
                                arabic: 'عرض كل النتائج',
                              )
                            : fullLabel,
                        semanticsLabel: wrapAction ? fullLabel : null,
                        maxLines: wrapAction ? null : 1,
                        overflow: wrapAction
                            ? TextOverflow.clip
                            : TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    const Icon(Icons.chevron_right_rounded),
                  ],
                ),
              ),
            ),
          );
          final progress = SizedBox(
            height: 2,
            child: widget.loading
                ? const LinearProgressIndicator(minHeight: 2)
                : null,
          );
          final divider = Divider(
            height: 1,
            color: colors.outlineVariant.withValues(alpha: 0.4),
          );
          if (compact) {
            return SingleChildScrollView(
              primary: false,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [progress, content, divider, seeAll],
              ),
            );
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              progress,
              Flexible(
                child: SingleChildScrollView(
                  primary: false,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.manual,
                  child: content,
                ),
              ),
              divider,
              seeAll,
            ],
          );
        },
      ),
    );
  }
}

class _PhoneSuggestionRow extends StatelessWidget {
  const _PhoneSuggestionRow({
    required this.item,
    required this.onOpen,
    this.focusNode,
  });

  final MultimediaItem item;
  final ValueChanged<MultimediaItem> onOpen;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    const titleSize = 14.5;
    final titleScale =
        MediaQuery.textScalerOf(context).scale(titleSize) / titleSize;
    // At large type, a single line can hide the only word or sequel number
    // that distinguishes two suggestions. Keep normal rows compact, and
    // bound long titles so they don't crowd out the surrounding preview.
    final titleLines = titleScale >= 2.4 ? 3 : (titleScale >= 1.6 ? 2 : 1);
    final kind = switch (item.contentType) {
      MultimediaContentType.movie => appText(
        context,
        english: 'Movie',
        arabic: 'فيلم',
      ),
      MultimediaContentType.manga => appText(
        context,
        english: 'Manga',
        arabic: 'مانجا',
      ),
      _ => appText(context, english: 'Series', arabic: 'مسلسل'),
    };
    final year = item.year;
    return InkWell(
      key: ValueKey<String>('phone-suggestion-${item.url}'),
      focusNode: focusNode,
      onTap: () => onOpen(item),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: 36,
                height: 52,
                child: FallbackPosterImage(
                  imageUrl: item.posterUrl,
                  malId: item.artworkLookupMalId,
                  title: item.artworkLookupTitle,
                  memCacheWidth: 108,
                  placeholder: (_) => PosterPlate(seed: item.title),
                  errorWidget: (_) => PosterPlate(seed: item.title),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    textDirection: searchTextDirection(
                      item.title,
                      fallback: Directionality.of(context),
                    ),
                    maxLines: titleLines,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: titleSize,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    year != null && year > 0 ? '$kind  •  $year' : kind,
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
