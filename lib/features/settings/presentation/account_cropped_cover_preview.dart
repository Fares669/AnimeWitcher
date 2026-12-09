import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';

/// Displays the cropper's fixed 1400×800 cover without decoding the upload at
/// full size for a smaller panel. The uploaded byte array remains unmodified.
final class AccountCroppedCoverPreview extends StatefulWidget {
  const AccountCroppedCoverPreview(this.bytes, {super.key});

  final Uint8List bytes;

  @override
  State<AccountCroppedCoverPreview> createState() =>
      _AccountCroppedCoverPreviewState();
}

final class _AccountCroppedCoverPreviewState
    extends State<AccountCroppedCoverPreview> {
  ImageProvider<Object>? _preview;

  static const _fullWidth = 1400;
  static const _aspect = _fullWidth / 800;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final fullAspectWidth =
          math.max(constraints.maxWidth, constraints.maxHeight * _aspect) *
          (MediaQuery.maybeDevicePixelRatioOf(context) ?? 1);
      final cacheWidth =
          !kIsWeb &&
              fullAspectWidth.isFinite &&
              fullAspectWidth > 0 &&
              fullAspectWidth < _fullWidth
          ? math.min(64 * (fullAspectWidth / 64).ceil(), _fullWidth)
          : _fullWidth;
      final next = ResizeImage.resizeIfNeeded(
        cacheWidth < _fullWidth ? cacheWidth : null,
        null,
        MemoryImage(widget.bytes),
      );
      final previous = _preview;
      if (previous != next) {
        _preview = next;
        // These are private, unsubmitted editor bytes. Superseded covers and
        // old display widths do not need to live in the global image cache.
        if (previous != null) unawaited(previous.evict());
      }
      return Image(
        image: _preview!,
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
      );
    },
  );

  @override
  void dispose() {
    final preview = _preview;
    if (preview != null) unawaited(preview.evict());
    super.dispose();
  }
}
