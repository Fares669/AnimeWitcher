import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../../../core/account/animewitcher_account_models.dart';

const _maxBytes = 20 * 1024 * 1024;
const _tooLarge = AnimeWitcherAccountException(
  'image-too-large',
  'Choose an image smaller than 20 MB.',
);

/// Read the encoded selection for the profile cropper, preserving its limit.
Future<Uint8List> readAnimeWitcherAccountImage(PlatformFile selection) async {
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
    await for (final bytes in selection.readAsByteStream()) {
      if (bytes.length > _maxBytes - buffer.length) throw _tooLarge;
      buffer.add(bytes);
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
