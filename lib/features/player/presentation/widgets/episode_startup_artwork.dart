import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;
import 'package:octo_image/octo_image.dart';

import '../../../../core/network/queued_poster_image_provider.dart';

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
        Widget artwork(String url, Widget placeholder) => OctoImage(
          image: !kIsWeb &&
                  defaultTargetPlatform != TargetPlatform.windows &&
                  decodeWidth != null
              ? QueuedPosterImageProvider.defaultCacheDisk(url)
              : CachedNetworkImageProvider(url),
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          memCacheWidth: decodeWidth,
          fadeInDuration: Duration.zero,
          fadeOutDuration: Duration.zero,
          placeholderBuilder: (_) => placeholder,
          errorBuilder: (_, _, _) => placeholder,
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
