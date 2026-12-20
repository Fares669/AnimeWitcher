import 'package:flutter/widgets.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/utils/catalog_title.dart';
import '../../../../core/utils/localized_text.dart';
import '../search_text_direction.dart';

/// Builds a preview title using the localized catalog title and its script direction.
Text buildSearchPreviewTitle(
  BuildContext context,
  MultimediaItem item, {
  required int maxLines,
  required TextStyle? style,
}) {
  final title = catalogDisplayTitle(context, item);
  return Text(
    title,
    textDirection: searchTextDirection(
      title,
      fallback: Directionality.of(context),
    ),
    maxLines: maxLines,
    overflow: TextOverflow.ellipsis,
    style: style,
  );
}

/// The localized media type and optional release year in a Search preview.
String searchPreviewMetadataLabel(BuildContext context, MultimediaItem item) {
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
  return year != null && year > 0 ? '$kind  •  $year' : kind;
}
