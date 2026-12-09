import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

class AppUtils {
  // Registered by main() before first runApp call.
  static void Function()? _restartImpl;

  static void setRestartFunction(void Function() fn) {
    _restartImpl = fn;
  }

  /// Two-phase restart:
  /// Phase 1 — replace the widget tree with an empty widget so Flutter
  ///            disposes the old ProviderScope, GoRouter GlobalKey, and all
  ///            stream subscriptions in the current frame.
  /// Phase 2 — after one addPostFrameCallback (disposal frame complete),
  ///            call the registered rebuild function to mount a fresh tree.
  static Future<void> restartApp(BuildContext? context) async {
    final fn = _restartImpl;
    if (fn == null) {
      if (kDebugMode) {
        debugPrint("AppUtils.restartApp: no restart function registered");
      }
      return;
    }

    // Phase 1: clear the entire widget tree.
    runApp(const SizedBox.shrink());

    // Phase 2: wait for the disposal frame to complete, then rebuild.
    final completer = Completer<void>();
    WidgetsBinding.instance.addPostFrameCallback((_) => completer.complete());
    await completer.future;

    fn();
  }

  static bool isLocalFile(String path) {
    if (path.startsWith('/') || path.startsWith('file:')) return true;
    if (path.length < 3 || path.codeUnitAt(1) != 0x3a) return false;

    // Windows drive letters are ASCII and must be followed by a separator.
    final drive = path.codeUnitAt(0) | 0x20;
    if (drive < 0x61 || drive > 0x7a) return false;
    final separator = path.codeUnitAt(2);
    return separator == 0x2f || separator == 0x5c;
  }

  /// Prefer an already-local request URL so downloaded playback can open
  /// without a second disk lookup (or any network source discovery).
  static String resolvePlayableUrl({
    required String requestedUrl,
    String? downloadedPath,
  }) {
    if (isLocalFile(requestedUrl)) return normalizeUrl(requestedUrl);
    final downloaded = downloadedPath?.trim() ?? '';
    if (downloaded.isNotEmpty) return normalizeUrl(downloaded);
    return normalizeUrl(requestedUrl);
  }

  static String normalizeUrl(String url) {
    if (url.isEmpty) return url;
    if (Platform.isAndroid) return url;

    if (isLocalFile(url) && !url.startsWith('file:')) {
      if (url.startsWith('/')) {
        return 'file://$url';
      }
      // Windows absolute path like C:\
      // Standardize on forward slashes for valid file:/// URIs
      final standardizedPath = url.replaceAll('\\', '/');
      return 'file:///$standardizedPath';
    }
    return url;
  }
}
