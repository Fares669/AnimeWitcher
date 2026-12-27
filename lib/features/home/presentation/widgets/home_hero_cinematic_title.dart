import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/network/poster_cache.dart';
import '../../../../core/services/artwork_fallback_service.dart';
import '../../../../core/utils/artwork_quality.dart';
import '../../../../core/utils/layout_constants.dart';

AnimeHeroArtworkRequest? homeHeroCinematicArtworkRequest(MultimediaItem item) =>
    supportsCinematicAnimeArtwork(item) ? animeHeroArtworkRequest(item) : null;

/// Keeps the caption readable while a title logo is being found or decoded.
/// Only the mounted slide captions request artwork, not the whole carousel.
class HomeHeroCinematicTitle extends ConsumerWidget {
  const HomeHeroCinematicTitle({
    super.key,
    required this.artwork,
    required this.title,
    required this.height,
    required this.logoHeight,
    required this.maxLogoWidth,
    required this.alignment,
    required this.fallback,
  });

  final AnimeHeroArtworkRequest artwork;
  final String title;
  final double height;
  final double logoHeight;
  final double maxLogoWidth;
  final AlignmentGeometry alignment;
  final Widget fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    var logo = artwork.logoUrl;
    if (logo == null && (artwork.aniListId != null || artwork.malId != null)) {
      logo = ref.watch(animeHeroArtworkProvider(artwork)).asData?.value.logoUrl;
    }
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

  static const _imageKey = ValueKey('home-hero-clear-logo');
  static const _gap = EdgeInsets.only(bottom: LayoutConstants.spacingXs);

  @override
  Widget build(BuildContext context) {
    Widget painted(Widget child) =>
        Padding(key: _imageKey, padding: _gap, child: child);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = math.min(maxWidth, constraints.maxWidth);
        final isSvg = Uri.parse(logo).path.toLowerCase().endsWith('.svg');
        if (isSvg) {
          return SvgPicture.network(
            logo,
            width: width,
            height: height,
            alignment: alignment,
            fit: BoxFit.contain,
            excludeFromSemantics: true,
            placeholderBuilder: (_) => fallback,
            errorBuilder: (_, _, _) => fallback,
            imageBuilder: (_, child) => painted(child),
          );
        }
        return ArtworkDecode(
          paintedWidth: width,
          sizeHighQualityToDisplay: true,
          builder: (_, decodeWidth) => Image(
            image: ResizeImage.resizeIfNeeded(
              decodeWidth,
              null,
              CachedNetworkImageProvider(logo, cacheManager: posterCacheManager),
            ),
            width: width,
            height: height,
            fit: BoxFit.contain,
            alignment: alignment,
            excludeFromSemantics: true,
            frameBuilder: (_, child, frame, _) =>
                frame == null ? fallback : painted(child),
            errorBuilder: (_, _, _) => fallback,
          ),
        );
      },
    );
  }
}
