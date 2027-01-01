import 'package:animewitcher/core/platform/platform_capabilities.dart';
import 'package:animewitcher/core/utils/responsive_breakpoints.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() {
    PlatformCapabilities.debugOverride = null;
    debugDefaultTargetPlatformOverride = null;
  });

  group('PlatformCapabilities.forEnvironment', () {
    test('Tizen disables unsupported plugins and forces TV mode', () {
      const caps = PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: 'tizen',
      );

      expect(caps.isTizen, isTrue);
      expect(caps.isDesktopOS, isFalse);
      expect(caps.forcesTvMode, isTrue);
      expect(caps.supportsMediaKit, isFalse);
      expect(caps.supportsVideoView, isFalse);
      expect(caps.supportsTizenVideoPlayer, isTrue);
      expect(caps.supportsWebView, isFalse);
      expect(caps.supportsBackgroundDownloads, isFalse);
      expect(caps.supportsExternalPlayers, isFalse);
      expect(caps.supportsInAppUpdates, isFalse);
      expect(caps.supportsDeviceBrightness, isFalse);
      expect(caps.supportsDeviceVolume, isFalse);
      expect(caps.supportsWindowManager, isFalse);
      expect(caps.supportsFilePicker, isFalse);
      expect(caps.supportsShare, isFalse);
      expect(caps.supportsPermissions, isFalse);
      expect(caps.supportsOpenFile, isFalse);
      expect(caps.supportsAnime4k, isFalse);
    });

    test('normalizes operatingSystem casing and whitespace', () {
      const mixed = PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: '  Tizen ',
      );
      const lower = PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: 'tizen',
      );

      expect(mixed.isTizen, isTrue);
      expect(mixed, equals(lower));
      expect(mixed.hashCode, equals(lower.hashCode));
      expect(mixed.toString(), contains('operatingSystem: tizen'));
    });

    test('runtime capabilities share identity and overrides remain live', () {
      final runtime = PlatformCapabilities.current;
      for (var i = 0; i < 100; i++) {
        expect(PlatformCapabilities.current, same(runtime));
        expect(platformCapabilities, same(runtime));
      }

      const tizen = PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: 'tizen',
      );
      const web = PlatformCapabilities.forEnvironment(
        isWeb: true,
        operatingSystem: 'linux',
      );
      PlatformCapabilities.debugOverride = tizen;
      expect(PlatformCapabilities.current, same(tizen));
      expect(platformCapabilities.isTizen, isTrue);

      PlatformCapabilities.debugOverride = web;
      expect(PlatformCapabilities.current, same(web));
      expect(platformCapabilities.isTizen, isFalse);

      PlatformCapabilities.debugOverride = null;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(PlatformCapabilities.current, same(runtime));
      expect(platformCapabilities, same(runtime));
    });

    test('Android phone enables mobile, media, webview, and update support', () {
      const caps = PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: 'android',
      );

      expect(caps.isTizen, isFalse);
      expect(caps.isTv, isFalse);
      expect(caps.isDesktopOS, isFalse);
      expect(caps.forcesTvMode, isFalse);
      expect(caps.supportsMediaKit, isTrue);
      expect(caps.supportsVideoView, isTrue);
      expect(caps.supportsTizenVideoPlayer, isFalse);
      expect(caps.supportsWebView, isTrue);
      expect(caps.supportsBackgroundDownloads, isTrue);
      expect(caps.supportsExternalPlayers, isTrue);
      expect(caps.supportsInAppUpdates, isTrue);
      expect(caps.supportsDeviceBrightness, isTrue);
      expect(caps.supportsDeviceVolume, isTrue);
      expect(caps.supportsWindowManager, isFalse);
      expect(caps.supportsFilePicker, isTrue);
      expect(caps.supportsShare, isTrue);
      expect(caps.supportsPermissions, isTrue);
      expect(caps.supportsOpenFile, isTrue);
      expect(caps.supportsAnime4k, isTrue);
    });

    test('Android TV preserves Android capabilities with isTv set', () {
      const caps = PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: 'android',
        isTv: true,
      );

      expect(caps.isTizen, isFalse);
      expect(caps.isTv, isTrue);
      expect(caps.isDesktopOS, isFalse);
      expect(caps.forcesTvMode, isFalse);
      expect(caps.supportsMediaKit, isTrue);
      expect(caps.supportsVideoView, isTrue);
      expect(caps.supportsTizenVideoPlayer, isFalse);
      expect(caps.supportsWebView, isTrue);
      expect(caps.supportsBackgroundDownloads, isTrue);
      expect(caps.supportsExternalPlayers, isTrue);
      expect(caps.supportsInAppUpdates, isTrue);
      expect(caps.supportsDeviceBrightness, isTrue);
      expect(caps.supportsDeviceVolume, isTrue);
      expect(caps.supportsWindowManager, isFalse);
      expect(caps.supportsFilePicker, isTrue);
      expect(caps.supportsShare, isTrue);
      expect(caps.supportsPermissions, isTrue);
      expect(caps.supportsOpenFile, isTrue);
      expect(caps.supportsAnime4k, isTrue);
    });

    test('iOS enables mobile capabilities and disables in-app APK updates', () {
      const caps = PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: 'ios',
      );

      expect(caps.isTizen, isFalse);
      expect(caps.isDesktopOS, isFalse);
      expect(caps.forcesTvMode, isFalse);
      expect(caps.supportsMediaKit, isTrue);
      expect(caps.supportsVideoView, isTrue);
      expect(caps.supportsTizenVideoPlayer, isFalse);
      expect(caps.supportsWebView, isTrue);
      expect(caps.supportsBackgroundDownloads, isTrue);
      expect(caps.supportsExternalPlayers, isTrue);
      expect(caps.supportsInAppUpdates, isFalse);
      expect(caps.supportsDeviceBrightness, isTrue);
      expect(caps.supportsDeviceVolume, isTrue);
      expect(caps.supportsWindowManager, isFalse);
      expect(caps.supportsFilePicker, isTrue);
      expect(caps.supportsShare, isTrue);
      expect(caps.supportsPermissions, isTrue);
      expect(caps.supportsOpenFile, isTrue);
      expect(caps.supportsAnime4k, isTrue);
    });

    test('macOS enables desktop and WebView without brightness/APK updates', () {
      const caps = PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: 'macos',
      );

      expect(caps.isTizen, isFalse);
      expect(caps.isDesktopOS, isTrue);
      expect(caps.forcesTvMode, isFalse);
      expect(caps.supportsMediaKit, isTrue);
      expect(caps.supportsVideoView, isTrue);
      expect(caps.supportsTizenVideoPlayer, isFalse);
      expect(caps.supportsWebView, isTrue);
      expect(caps.supportsBackgroundDownloads, isTrue);
      expect(caps.supportsExternalPlayers, isTrue);
      expect(caps.supportsInAppUpdates, isFalse);
      expect(caps.supportsDeviceBrightness, isFalse);
      expect(caps.supportsDeviceVolume, isTrue);
      expect(caps.supportsWindowManager, isTrue);
      expect(caps.supportsFilePicker, isTrue);
      expect(caps.supportsShare, isTrue);
      expect(caps.supportsPermissions, isTrue);
      expect(caps.supportsOpenFile, isTrue);
      expect(caps.supportsAnime4k, isTrue);
    });

    test('Windows enables desktop and video_view without WebView/brightness', () {
      const caps = PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: 'windows',
      );

      expect(caps.isTizen, isFalse);
      expect(caps.isDesktopOS, isTrue);
      expect(caps.forcesTvMode, isFalse);
      expect(caps.supportsMediaKit, isTrue);
      expect(caps.supportsVideoView, isTrue);
      expect(caps.supportsTizenVideoPlayer, isFalse);
      expect(caps.supportsWebView, isFalse);
      expect(caps.supportsBackgroundDownloads, isTrue);
      expect(caps.supportsExternalPlayers, isTrue);
      expect(caps.supportsInAppUpdates, isFalse);
      expect(caps.supportsDeviceBrightness, isFalse);
      expect(caps.supportsDeviceVolume, isTrue);
      expect(caps.supportsWindowManager, isTrue);
      expect(caps.supportsFilePicker, isTrue);
      expect(caps.supportsShare, isTrue);
      expect(caps.supportsPermissions, isTrue);
      expect(caps.supportsOpenFile, isTrue);
      expect(caps.supportsAnime4k, isTrue);
    });

    test('Linux enables desktop without video_view/WebView/brightness', () {
      const caps = PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: 'linux',
      );

      expect(caps.isTizen, isFalse);
      expect(caps.isDesktopOS, isTrue);
      expect(caps.forcesTvMode, isFalse);
      expect(caps.supportsMediaKit, isTrue);
      expect(caps.supportsVideoView, isFalse);
      expect(caps.supportsTizenVideoPlayer, isFalse);
      expect(caps.supportsWebView, isFalse);
      expect(caps.supportsBackgroundDownloads, isTrue);
      expect(caps.supportsExternalPlayers, isTrue);
      expect(caps.supportsInAppUpdates, isFalse);
      expect(caps.supportsDeviceBrightness, isFalse);
      expect(caps.supportsDeviceVolume, isTrue);
      expect(caps.supportsWindowManager, isTrue);
      expect(caps.supportsFilePicker, isTrue);
      expect(caps.supportsShare, isTrue);
      expect(caps.supportsPermissions, isTrue);
      expect(caps.supportsOpenFile, isTrue);
      expect(caps.supportsAnime4k, isTrue);
    });

    test('Web takes precedence even if operatingSystem is tizen or linux', () {
      for (final os in <String>['', 'linux', 'tizen']) {
        final caps = PlatformCapabilities.forEnvironment(
          isWeb: true,
          operatingSystem: os,
        );

        expect(caps.isTizen, isFalse);
        expect(caps.isDesktopOS, isFalse);
        expect(caps.forcesTvMode, isFalse);
        expect(caps.supportsMediaKit, isFalse);
        expect(caps.supportsVideoView, isFalse);
        expect(caps.supportsTizenVideoPlayer, isFalse);
        expect(caps.supportsWebView, isFalse);
        expect(caps.supportsBackgroundDownloads, isFalse);
        expect(caps.supportsExternalPlayers, isFalse);
        expect(caps.supportsInAppUpdates, isFalse);
        expect(caps.supportsDeviceBrightness, isFalse);
        expect(caps.supportsDeviceVolume, isFalse);
        expect(caps.supportsWindowManager, isFalse);
        expect(caps.supportsFilePicker, isTrue);
        expect(caps.supportsShare, isTrue);
        expect(caps.supportsPermissions, isTrue);
        expect(caps.supportsOpenFile, isTrue);
        expect(caps.supportsAnime4k, isFalse);
      }
    });

    test('unknown OS reports neither Tizen nor desktop nor video_view', () {
      const caps = PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: 'fuchsia',
      );

      expect(caps.isTizen, isFalse);
      expect(caps.isDesktopOS, isFalse);
      expect(caps.forcesTvMode, isFalse);
      expect(caps.supportsMediaKit, isTrue);
      expect(caps.supportsVideoView, isFalse);
      expect(caps.supportsTizenVideoPlayer, isFalse);
      expect(caps.supportsWebView, isFalse);
      expect(caps.supportsWindowManager, isFalse);
      expect(caps.supportsInAppUpdates, isFalse);
      expect(caps.supportsDeviceBrightness, isFalse);
      expect(caps.supportsDeviceVolume, isTrue);
    });

    test('platformCapabilities reflects debugOverride', () {
      const tizen = PlatformCapabilities.forEnvironment(
        isWeb: false,
        operatingSystem: 'tizen',
      );
      PlatformCapabilities.debugOverride = tizen;

      expect(PlatformCapabilities.current, equals(tizen));
      expect(platformCapabilities, equals(tizen));
    });
  });

  group('ResponsiveBreakpoints on Tizen', () {
    test('isDesktopPlatform returns false on Tizen even when target is Linux', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      PlatformCapabilities.debugOverride =
          const PlatformCapabilities.forEnvironment(
            isWeb: false,
            operatingSystem: 'linux',
          );
      expect(ResponsiveBreakpoints.isDesktopPlatform(), isTrue);

      PlatformCapabilities.debugOverride =
          const PlatformCapabilities.forEnvironment(
            isWeb: false,
            operatingSystem: 'tizen',
          );
      expect(ResponsiveBreakpoints.isDesktopPlatform(), isFalse);
    });

    testWidgets('ResponsiveContext.isTv returns true on Tizen', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      PlatformCapabilities.debugOverride =
          const PlatformCapabilities.forEnvironment(
            isWeb: false,
            operatingSystem: 'tizen',
          );

      late bool isTv;
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(1920, 1080),
                navigationMode: NavigationMode.traditional,
                padding: EdgeInsets.only(top: 24),
              ),
              child: Builder(
                builder: (context) {
                  isTv = context.isTv;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }

      expect(isTv, isTrue);
    });
  });
}
