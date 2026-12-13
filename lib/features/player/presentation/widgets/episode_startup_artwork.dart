import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../../core/utils/artwork_quality.dart';

class EpisodeStartupArtwork extends StatelessWidget {
  const EpisodeStartupArtwork({
    super.key,
    required this.still,
    required this.fallback,
  });

  final String? still;
  final String? fallback;

  @override
  Widget build(BuildContext context) {
    final background = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
    );
    return ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) => ArtworkDecode(
          paintedWidth: constraints.maxWidth,
          sizeHighQualityToDisplay: true,
          builder: (context, decodeWidth) {
            Widget artwork(String url, Widget placeholder) =>
                CachedNetworkImage(
                  imageUrl: url,
                  fit: BoxFit.cover,
                  width: double.infinity,
                  height: double.infinity,
                  memCacheWidth: decodeWidth,
                  fadeInDuration: Duration.zero,
                  fadeOutDuration: Duration.zero,
                  placeholder: (_, _) => placeholder,
                  errorWidget: (_, _, _) => placeholder,
                );

            final banner = fallback != null && fallback != still
                ? artwork(fallback!, background)
                : background;
            return still == null ? banner : artwork(still!, banner);
          },
        ),
      ),
    );
  }
}
