import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/network/poster_cache.dart';
import '../../../../core/network/queued_poster_image_provider.dart';
import '../../../../core/services/artwork_fallback_service.dart';
import '../../../../core/utils/artwork_quality.dart';
import '../../../../core/utils/layout_constants.dart';

bool _hasLogoIdentity(AnimeHeroArtworkRequest request) =>
    request.imdbId != null ||
    request.malId != null ||
    request.aniListId != null;

/// Owns the logo work for a mounted cinematic slide. Keep the existing banner
/// independent and the localized caption visible until a logo actually paints.
class HomeHeroCinematicTitle extends ConsumerWidget {
  const HomeHeroCinematicTitle({
    super.key,
    required this.item,
    required this.title,
    required this.height,
    required this.logoHeight,
    required this.maxLogoWidth,
    required this.alignment,
    required this.fallback,
  });

  final MultimediaItem item;
  final String title;
  final double height;
  final double logoHeight;
  final double maxLogoWidth;
  final AlignmentGeometry alignment;
  final Widget fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final request = animeHeroArtworkRequest(item);
    // The existing featured request carries the catalogue IDs alongside its
    // banner. Never do a separate title/detail request just for its logo.
    final logo = _hasLogoIdentity(request)
        ? ref.watch(animeHeroArtworkProvider(request)).asData?.value.logoUrl
        : null;
    final caption = KeyedSubtree(
      key: const ValueKey('home-hero-clear-logo-fallback'),
      child: fallback,
    );
    return Semantics(
      container: true,
      header: true,
      label: title,
      excludeSemantics: true,
      child: SizedBox(
        width: double.infinity,
        height: height,
        child: Align(
          alignment: alignment,
          child: logo == null
              ? caption
              : _LogoImage(
                  key: ValueKey(logo),
                  logo: logo,
                  height: logoHeight,
                  maxWidth: maxLogoWidth,
                  alignment: alignment,
                  fallback: caption,
                ),
        ),
      ),
    );
  }
}

class _LogoImage extends StatelessWidget {
  const _LogoImage({
    required super.key,
    required this.logo,
    required this.height,
    required this.maxWidth,
    required this.alignment,
    required this.fallback,
  });

  final String logo;
  final double height;
  final double maxWidth;
  final AlignmentGeometry alignment;
  final Widget fallback;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = math.min(maxWidth, constraints.maxWidth);
      return ArtworkDecode(
        paintedWidth: width,
        sizeHighQualityToDisplay: !kIsWeb,
        builder: (_, decodeWidth) => Image(
          image: ResizeImage.resizeIfNeeded(
            decodeWidth,
            null,
            !kIsWeb &&
                    defaultTargetPlatform != TargetPlatform.windows &&
                    decodeWidth != null
                ? QueuedPosterImageProvider.quietPosterDisk(logo)
                : CachedNetworkImageProvider(
                    logo,
                    cacheManager: posterCacheManager,
                  ),
          ),
          width: width,
          height: height,
          alignment: alignment,
          fit: BoxFit.contain,
          excludeFromSemantics: true,
          frameBuilder: (_, child, frame, _) => frame == null
              ? fallback
              : Padding(
                  key: const ValueKey('home-hero-clear-logo'),
                  padding: const EdgeInsets.only(
                    bottom: LayoutConstants.spacingXs,
                  ),
                  child: child,
                ),
          errorBuilder: (_, _, _) => fallback,
        ),
      );
    },
  );
}
