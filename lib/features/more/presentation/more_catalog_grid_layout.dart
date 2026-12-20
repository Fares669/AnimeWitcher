import 'package:flutter/widgets.dart';

import '../../../shared/widgets/multimedia_card.dart';

/// Matches portrait cover geometry across the ranking and broadcast tabs.
({EdgeInsets padding, SliverGridDelegate delegate}) moreCatalogGridLayout(
  BuildContext context,
) {
  final side = MultimediaCardLayout.catalogGridHorizontalPadding(context);
  return (
    padding: EdgeInsets.fromLTRB(side, 16, side, 110),
    delegate: MultimediaCardLayout.portraitCatalogGridDelegate(
      context,
      horizontalPadding: side,
    ),
  );
}
