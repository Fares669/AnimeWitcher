import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('download launcher preserves non-transport preflight without V1', () {
    final launcher = File(
      'lib/features/details/presentation/download_launcher.dart',
    ).readAsStringSync();
    final helper = File(
      'lib/features/details/presentation/download_start_preflight_v2.dart',
    ).readAsStringSync();
    final appDelegate = File('ios/Runner/AppDelegate.swift').readAsStringSync();

    expect(launcher, contains('cacheSkipSegmentsForDownloadV2('));
    expect(
      launcher,
      contains('requestNotifications: !notificationPrefs.noneEnabled'),
    );
    expect(helper, contains('bool requestNotifications = true'));
    expect(helper, contains('if (requestNotifications &&'));
    expect(helper, contains('Permission.ignoreBatteryOptimizations'));
    expect(helper, isNot(contains('Permission.manageExternalStorage')));
    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    expect(
      manifest,
      isNot(contains('android.permission.MANAGE_EXTERNAL_STORAGE')),
    );
    expect(helper, contains('Permission.storage.request()'));
    expect(helper, contains('final sdkInt = await readAndroidSdkInt();'));
    expect(helper, contains('if (sdkInt <= 28)'));
    expect(helper, isNot(contains('DeviceInfoPlugin')));
    expect(helper, contains('await Permission.ignoreBatteryOptimizations.status'));
    expect(helper, contains('await Permission.storage.status'));
    final deviceProfile = File('lib/core/providers/device_info_provider.dart').readAsStringSync();
    expect(deviceProfile, contains('rememberAndroidSdkInt(androidInfo.version.sdkInt)'));
    final foreground = File('lib/core/services/gopeed/gopeed_android_foreground_service.dart').readAsStringSync();
    expect(foreground, contains('return await readAndroidSdkInt();'));
    expect(foreground, contains('return 35;'));
    expect(foreground, contains('autoRunOnBoot: sdkInt < 35'));

    expect(helper, contains('Permission.notification.status'));
    expect(helper, contains('Permission.notification.request()'));
    expect(helper, isNot(contains('background_downloader')));
    expect(
      appDelegate,
      isNot(
        contains('UNUserNotificationCenter.current().requestAuthorization'),
      ),
      reason: 'notification permission belongs to the first real download, not app launch',
    );
    expect(helper, contains('skipSegmentCacheProvider'));
    expect(helper, contains('aniSkipServiceProvider'));
    expect(helper, isNot(contains('download_service.dart')));
    expect(helper, isNot(contains('downloadServiceProvider')));
  });
}
