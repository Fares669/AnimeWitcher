import 'dart:io';

import 'package:flutter/foundation.dart';

/// Describes platform-level runtime capabilities without scattering raw
/// `Platform.is*` checks across features.
///
/// On `flutter-tizen`, `Platform.operatingSystem` is `'tizen'` while
/// `Platform.isLinux` / `Platform.isAndroid` / etc. are `false` and
/// `defaultTargetPlatform` may still report `TargetPlatform.linux`.
@immutable
class PlatformCapabilities {
  const PlatformCapabilities.forEnvironment({
    required this.isWeb,
    required this.operatingSystem,
    this.isTv = false,
  });

  final bool isWeb;
  final String operatingSystem;
  final bool isTv;

  String get _os => operatingSystem.trim().toLowerCase();

  /// Override returned by [current] in tests.
  @visibleForTesting
  static PlatformCapabilities? debugOverride;

  // The process OS and kIsWeb do not change. Reuse the immutable value
  // across layout, card, and gesture capability checks.
  static final PlatformCapabilities _runtime = _resolveCurrent();

  /// Active capabilities for the current runtime environment (or
  /// [debugOverride] when set in tests).
  static PlatformCapabilities get current => debugOverride ?? _runtime;

  static PlatformCapabilities _resolveCurrent() {
    return PlatformCapabilities.forEnvironment(
      isWeb: kIsWeb,
      operatingSystem: kIsWeb ? '' : Platform.operatingSystem,
    );
  }

  /// Whether the app is running on Samsung Tizen (`flutter-tizen`).
  bool get isTizen => !isWeb && _os == 'tizen';

  /// Whether the app is running on a desktop OS (Windows, macOS, or Linux).
  ///
  /// Always `false` on Tizen and Web even if `defaultTargetPlatform` reports
  /// `TargetPlatform.linux`.
  bool get isDesktopOS =>
      !isWeb &&
      !isTizen &&
      (_os == 'windows' || _os == 'macos' || _os == 'linux');

  /// Whether the platform must always run in TV UX mode regardless of
  /// `MediaQuery` navigation mode or plugin detection.
  bool get forcesTvMode => isTizen;

  /// Whether `media_kit` playback is available on this platform.
  bool get supportsMediaKit => !isWeb && !isTizen;

  /// Whether `video_view` playback is available on this platform.
  ///
  /// Matches the existing player behavior on non-Tizen platforms (Linux uses
  /// `media_kit` instead of `video_view`).
  bool get supportsVideoView =>
      !isWeb &&
      !isTizen &&
      (_os == 'android' ||
          _os == 'ios' ||
          _os == 'macos' ||
          _os == 'windows');

  /// Whether the Tizen native AVPlay video player backend should be used.
  bool get supportsTizenVideoPlayer => isTizen;

  /// Whether embedded WebView flows (auth screens, cookie manager, CF solver)
  /// are enabled on this platform.
  ///
  /// Disabled on Tizen by default. `webview_flutter_tizen` can opt in once
  /// validated on real TV hardware; keep the WebView cookie manager and
  /// Cloudflare solver disabled on Tizen until then.
  bool get supportsWebView =>
      !isWeb &&
      !isTizen &&
      (_os == 'android' || _os == 'ios' || _os == 'macos');

  /// Whether background download orchestration is available.
  bool get supportsBackgroundDownloads => !isWeb && !isTizen;

  /// Whether launching external video players is supported.
  bool get supportsExternalPlayers => !isWeb && !isTizen;

  /// Whether in-app APK download and installation updates are supported.
  ///
  /// True only on Android; iOS and desktop open release URLs externally, and
  /// Tizen/Web disable in-app updates.
  bool get supportsInAppUpdates => !isWeb && !isTizen && _os == 'android';

  /// Whether system screen brightness adjustment is supported.
  bool get supportsDeviceBrightness =>
      !isWeb && !isTizen && (_os == 'android' || _os == 'ios');

  /// Whether device hardware volume integration is supported.
  bool get supportsDeviceVolume => !isWeb && !isTizen;

  /// Whether `window_manager` desktop window controls are available.
  bool get supportsWindowManager => isDesktopOS;

  /// Whether `file_picker` is supported.
  bool get supportsFilePicker => !isTizen;

  /// Whether `share_plus` native sharing is supported.
  bool get supportsShare => !isTizen;

  /// Whether `permission_handler` runtime permissions are supported.
  bool get supportsPermissions => !isTizen;

  /// Whether `open_file` native file opening is supported.
  bool get supportsOpenFile => !isTizen;

  /// Whether Anime4K shader upscaling is supported.
  bool get supportsAnime4k => !isWeb && !isTizen;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PlatformCapabilities &&
        other.isWeb == isWeb &&
        other._os == _os &&
        other.isTv == isTv;
  }

  @override
  int get hashCode => Object.hash(isWeb, _os, isTv);

  @override
  String toString() =>
      'PlatformCapabilities(isWeb: $isWeb, operatingSystem: $_os, isTv: $isTv)';
}

/// Convenience getter for [PlatformCapabilities.current].
PlatformCapabilities get platformCapabilities => PlatformCapabilities.current;
