import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/utils/image_fallbacks.dart';
import '../../../../core/utils/localized_text.dart';

/// The artwork hatch for both details layouts. Keep requesting the largest
/// image on demand; if that image fails, retain a usable catalogue preview.
Future<void> showDetailsArtworkViewer(
  BuildContext context,
  MultimediaItem item, {
  bool fade = true,
}) async {
  if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) return;
  final preview = AppImageFallbacks.poster(item.posterUrl);
  final full = AppImageFallbacks.poster(item.posterViewerUrl) ?? preview;
  if (full == null) return;

  Widget page(BuildContext dialogContext) => _FullscreenDetailsArtwork(
    primary: full,
    preview: preview == full ? null : preview,
    title: item.title,
  );

  if (fade) {
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black,
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (dialogContext, _, _) => page(dialogContext),
      transitionBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    );
  } else {
    await showDialog<void>(
      context: context,
      barrierColor: Colors.black,
      builder: page,
    );
  }
}

class _FullscreenDetailsArtwork extends StatelessWidget {
  const _FullscreenDetailsArtwork({
    required this.primary,
    required this.preview,
    required this.title,
  });

  final String primary;
  final String? preview;
  final String title;

  static const _loading = Center(child: CircularProgressIndicator());

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    void close() {
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    }

    Widget error() => Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.broken_image_outlined,
              color: Colors.white70,
              size: 40,
            ),
            const SizedBox(height: 8),
            Text(
              appText(
                context,
                english: 'Image unavailable',
                arabic: 'تعذر تحميل الصورة',
              ),
              style: const TextStyle(color: Colors.white),
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );

    Widget alternate({required bool primaryPending}) {
      final thumbnail = preview;
      if (thumbnail == null) return primaryPending ? _loading : error();
      return CachedNetworkImage(
        imageUrl: thumbnail,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        placeholder: (_, _) => _loading,
        errorWidget: (_, _, _) => primaryPending ? _loading : error(),
      );
    }

    return Material(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: close,
            child: Semantics(
              image: true,
              label: title.trim().isEmpty ? null : title,
              child: InteractiveViewer(
                minScale: 1,
                maxScale: 4,
                child: SizedBox(
                  width: size.width,
                  height: size.height,
                  child: CachedNetworkImage(
                    imageUrl: primary,
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.high,
                    placeholder: (_, _) => alternate(primaryPending: true),
                    errorWidget: (_, _, _) => alternate(primaryPending: false),
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Align(
              alignment: AlignmentDirectional.topEnd,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: IconButton(
                  tooltip: appText(
                    context,
                    english: 'Close image',
                    arabic: 'إغلاق الصورة',
                  ),
                  onPressed: close,
                  style: IconButton.styleFrom(
                    minimumSize: const Size.square(48),
                    backgroundColor: Colors.black54,
                    foregroundColor: Colors.white,
                  ),
                  icon: const Icon(Icons.close_rounded),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
