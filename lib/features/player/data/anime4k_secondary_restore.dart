import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'verified_video_asset.dart';

/// Anime4K recommends its secondary presets at 2× and above. Do not run
/// the second Restore if either actual output axis is smaller, or if the
/// first Upscale did not grow MAIN. NATIVE is the pre-upscale sample grid.
///
/// `1 - (a < b)` is inclusive using operators supported by both mpv and
/// the native Metal shader planner, which has no native >= or NOT.
const anime4kSecondaryRestoreWhen =
    '1 OUTPUT.w NATIVE.w 2 * < - '
    '1 OUTPUT.h NATIVE.h 2 * < - * '
    'MAIN.w NATIVE.w > * MAIN.h NATIVE.h > *';

// Exact official v4.0.1 ZIP files that can occur as the second Restore
// (late-stage tier S, M or L). Never rewrite third-party shader code.
const _releaseSha256 = {
  'Anime4K_Restore_CNN_S.glsl':
      '97c24dc370ab300c108bfaa09db7f175aeff343674842c299cf3940a3d330427',
  'Anime4K_Restore_CNN_M.glsl':
      '67ea3ed26539e8de3b7d307688535d2ff17e8d147e11dda0247da7770dbecf41',
  'Anime4K_Restore_CNN_L.glsl':
      'd6efe215e6ee8af1ec560478a91afc1df83fac4ba43b2c806ee61ca2267ed674',
  'Anime4K_Restore_CNN_Soft_S.glsl':
      '9f6867f2ef42786729522d86fe24147cb4ea145418e3974df70496acf52dc392',
  'Anime4K_Restore_CNN_Soft_M.glsl':
      'a78a2c76898e08e09e442a9628c64208c26e8e15789649b8755223f009794c02',
  'Anime4K_Restore_CNN_Soft_L.glsl':
      '8f2a5c73b526c6e4c67bce0366f7dcd7410bfa4a31e718240d86f53660788e63',
};

String? guardAnime4kSecondaryRestore(String name, List<int> bytes) {
  final expected = _releaseSha256[name];
  if (expected == null || sha256.convert(bytes).toString() != expected) {
    return null;
  }

  var first = true;
  return utf8.decode(bytes).replaceAllMapped(
    RegExp(r'^//!HOOK MAIN\r?$', multiLine: true),
    (match) {
      final bind = first ? '\n//!BIND NATIVE' : '';
      first = false;
      // Register NATIVE once on the one-input head. Legacy mpv preserves the
      // texture for every subsequent dimension expression. Do not append a
      // sampler to the middle/final passes (some already bind eight inputs).
      return '${match[0]!.trimRight()}$bind\n'
          '//!WHEN $anime4kSecondaryRestoreWhen';
    },
  );
}

typedef GuardedAnime4kRestore = ({String path, String digest});

// Bounded by the six pinned names. Resize/ABR should not rehash the same
// source or spawn an isolate for a shader that has already been published.
final _published = <String, Future<GuardedAnime4kRestore?>>{};

Future<GuardedAnime4kRestore?> materializeAnime4kSecondaryRestore({
  required String sourcePath,
  required String name,
  required String sourceDigest,
  Directory? cacheRoot,
}) async {
  if (_releaseSha256[name] != sourceDigest) return null;
  if (cacheRoot != null) return _publish(name, sourcePath, cacheRoot);
  Future<GuardedAnime4kRestore?> publish() async {
    try {
      return await _publish(
        name,
        sourcePath,
        await getApplicationSupportDirectory(),
      );
    } on Exception {
      return null;
    }
  }

  final result = _published.putIfAbsent(name, publish);
  final guarded = await result;
  if (guarded == null && identical(_published[name], result)) {
    _published.remove(name);
  }
  return guarded;
}

Future<GuardedAnime4kRestore?> _publish(
  String name,
  String sourcePath,
  Directory cache,
) async {
  try {
    return await Isolate.run(() {
      final derived = guardAnime4kSecondaryRestore(
        name,
        File(sourcePath).readAsBytesSync(),
      );
      if (derived == null) return null;
      final data = utf8.encode(derived);
      final digest = sha256.convert(data).toString();
      final path = publishVerifiedVideoAsset(
        p.join(
          cache.path,
          'shader-cache',
          'aw-secondary-restore',
          digest,
          name,
        ),
        data,
        digest,
      );
      return (path: path, digest: digest);
    });
  } on Exception {
    // A changed/missing source or inaccessible cache must not take playback
    // down. Keep the original user-selected chain rather than remove Restore.
    return null;
  }
}
