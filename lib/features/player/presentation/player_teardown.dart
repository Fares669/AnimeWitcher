import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Route;
import 'package:media_kit/media_kit.dart';

/// Normally the window already needs no transition when the player leaves.
/// Preserve the presentation settle only if we actually leave fullscreen.
Future<void> restoreDesktopPlayerWindow({
  required Future<bool> Function() isFullScreen,
  required Future<void> Function() leaveFullScreen,
  required bool Function() ownsWindow,
}) async {
  try {
    if (!ownsWindow() || !await isFullScreen() || !ownsWindow()) return;
    await leaveFullScreen();
    await Future<void>.delayed(const Duration(seconds: 1));
  } catch (error) {
    if (kDebugMode) debugPrint('PlayerScreen._handleBack: $error');
  }
}

/// Don't pop a newly covering route after an asynchronous player exit.
bool dismissPlayerExitRoute(
  Route<dynamic>? route, {
  required VoidCallback popCurrent,
}) {
  if (route?.isCurrent != true) return false;
  popCurrent();
  return true;
}

/// A presented frame implies an initialized native handle. Silence this
/// player without taking media_kit's global lock or clearing its texture.
/// Player.dispose() performs the final stop once the page is offscreen.
Future<void> pausePlayerForReturn(Player? player) async {
  if (player == null) return;
  try {
    final native = player.platform;
    if (native is NativePlayer) {
      await native.setProperty('mute', 'yes', waitForInitialization: false);
      await native.setProperty('pause', 'yes', waitForInitialization: false);
    } else {
      await player.pause().timeout(const Duration(seconds: 2));
    }
  } catch (error) {
    if (kDebugMode) debugPrint('Player pause before return: $error');
    await stopPlayerBeforeExit(player);
  }
}

Future<void> stopPlayerBeforeExit(Player? player) async {
  if (player == null) return;
  Future<void> stop() async {
    final native = player.platform;
    if (native is NativePlayer) {
      await native.waitForPlayerInitialization;
      // Cancel a dead load without waiting behind media_kit's shared lock.
      await native.setProperty('mute', 'yes', waitForInitialization: false);
      await native.command(['stop'], waitForInitialization: false);
      await native.waitForVideoControllerInitializationIfAttached;
    }
    await player.stop();
  }

  try {
    await stop().timeout(const Duration(seconds: 2));
  } on TimeoutException {
    if (kDebugMode) debugPrint('Player stop before exit timed out');
  } catch (error) {
    if (kDebugMode) debugPrint('Player stop before exit: $error');
  }
}

Future<void> disposePlayerAfterExit(Player? player) async {
  if (player == null) return;
  try {
    final native = player.platform;
    if (native is NativePlayer) {
      // Waiting inside dispose's global lock would block every later player.
      await native.waitForPlayerInitialization;
      await native.waitForVideoControllerInitializationIfAttached;
    }
    await player.dispose();
  } catch (error) {
    if (kDebugMode) debugPrint('Player dispose after exit: $error');
  }
}
