import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../../../core/account/animewitcher_account_models.dart';
import '../../../core/platform/platform_capabilities.dart';

const _maxBytes = 20 * 1024 * 1024;
const _tooLarge = AnimeWitcherAccountException(
  'image-too-large',
  'Choose an image smaller than 20 MB.',
);

const _selectionClosed = AnimeWitcherAccountException(
  'image-selection-closed',
  'The image selection is no longer open.',
);

/// Stops a provider's active byte stream after its profile editor is closed.
final class AccountImageReadCancellation {
  bool _cancelled = false;
  Future<void> Function()? _stop;

  void cancel() {
    _cancelled = true;
    final stop = _stop;
    _stop = null;
    if (stop != null)
      unawaited(Future<void>.sync(stop).catchError((Object _) {}));
  }

  void _check() {
    if (_cancelled) throw _selectionClosed;
  }
}

/// Read the encoded selection for the profile cropper, preserving its limit.
Future<Uint8List> readAnimeWitcherAccountImage(
  PlatformFile selection, {
  AccountImageReadCancellation? cancellation,
}) async {
  if (!PlatformCapabilities.current.supportsFilePicker) {
    throw const AnimeWitcherAccountException(
      'file-picker-unsupported',
      'File picking is not supported on this platform.',
    );
  }
  cancellation?._check();
  // Native pickers normally already know the size; reject before reading
  // an oversized file. Keep the actual byte check for unreliable metadata.
  final knownLength = selection.lengthSync();
  if (knownLength != null && knownLength > _maxBytes) throw _tooLarge;
  final Uint8List raw;
  if (knownLength == null ||
      knownLength <= 0 ||
      selection.uri.scheme == 'content') {
    // A provider can return an unknown or outdated length. Stop at the cap
    // without materializing its full stream, even if metadata was positive.
    final buffer = BytesBuilder(copy: false);
    final chunks = StreamIterator(selection.readAsByteStream());
    cancellation?._stop = chunks.cancel;
    var drained = false;
    try {
      while (await chunks.moveNext()) {
        cancellation?._check();
        final bytes = chunks.current;
        if (bytes.length > _maxBytes - buffer.length) throw _tooLarge;
        buffer.add(bytes);
      }
      drained = true;
      cancellation?._check();
    } finally {
      cancellation?._stop = null;
      if (!drained) await chunks.cancel();
    }
    raw = buffer.takeBytes();
  } else {
    raw = await selection.readAsBytes();
  }
  if (raw.isEmpty) {
    throw const AnimeWitcherAccountException(
      'invalid-image',
      'The selected image could not be read.',
    );
  }
  if (raw.length > _maxBytes) throw _tooLarge;
  return raw;
}
