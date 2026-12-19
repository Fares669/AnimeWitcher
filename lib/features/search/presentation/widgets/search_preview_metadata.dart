import 'package:flutter/widgets.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/utils/localized_text.dart';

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
