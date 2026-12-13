import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../../core/utils/artwork_quality.dart';

/// The same final width used for the native display target. The outer player
/// changes size every animation tick; that must not request intermediate
/// decode sizes or keep rebuilding the startup image.
class EpisodeArtworkViewport extends InheritedWidget {
  const EpisodeArtworkViewport({
    required this.width,
    required super.child,
    super.key,
  });

  final double width;

  @override
  bool updateShouldNotify(EpisodeArtworkViewport oldWidget) =>
      width != oldWidget.width;
}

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
    if (still == null && fallback == null) return background;
    final viewport = context
        .dependOnInheritedWidgetOfExactType<EpisodeArtworkViewport>();
    Widget buildArtwork(double width) => ArtworkDecode(
      paintedWidth: width,
      sizeHighQualityToDisplay: true,
      builder: (context, decodeWidth) {
        Widget artwork(String url, Widget placeholder) => CachedNetworkImage(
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
    );
    return ExcludeSemantics(
      child: viewport != null
          ? buildArtwork(viewport.width)
          : LayoutBuilder(
              builder: (_, bounds) => buildArtwork(bounds.maxWidth),
            ),
    );
  }
}
