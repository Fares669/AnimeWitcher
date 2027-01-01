import 'dart:async';

import 'package:animewitcher/core/platform/android_sdk_info.dart';
import 'package:animewitcher/core/platform/platform_capabilities.dart';
import 'package:animewitcher/core/services/gopeed/gopeed_android_foreground_service.dart';
import 'package:device_info_plus/device_info_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:device_info_plus_platform_interface/device_info_plus_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:device_info_plus_platform_interface/method_channel/method_channel_device_info.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_test/flutter_test.dart';

// Actual AndroidDeviceInfo wire shape from the pinned device_info_plus
// 13.3.0 model. All values are synthetic fixture values, not device data.
Map<String, dynamic> _androidReply(int sdk) => {
  'version': <String, dynamic>{
    'baseOS': 'fixture-os', 'codename': 'REL', 'incremental': 'fixture-build',
    'previewSdkInt': 0, 'release': 'fixture-release', 'sdkInt': sdk,
    'securityPatch': '2026-01-01',
  },
  for (final field in <String>[
    'board', 'bootloader', 'brand', 'device', 'display', 'fingerprint',
    'hardware', 'host', 'id', 'manufacturer', 'model', 'product', 'name', 'tags', 'type',
  ]) field: 'fixture-$field',
  'supported32BitAbis': <String>[],
  'supported64BitAbis': <String>['arm64-v8a'],
  'supportedAbis': <String>['arm64-v8a'],
  'time': 0,
  'isPhysicalDevice': true,
  'freeDiskSize': 4096,
  'totalDiskSize': 8192,
  'systemFeatures': <String>['android.software.leanback'],
  'isLowRamDevice': false,
  'physicalRamSize': 2048,
  'availableRamSize': 1024,
};

final class _ForegroundProbe extends Fake implements ForegroundTaskAdapter {
  ForegroundTaskOptions? options;
  @override
  void init({
    required AndroidNotificationOptions androidNotificationOptions,
    required IOSNotificationOptions iosNotificationOptions,
    required ForegroundTaskOptions foregroundTaskOptions,
  }) {
    options = foregroundTaskOptions;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dev.fluttercommunity.plus/device_info');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late DeviceInfoPlatform previousPlatform;
  setUp(() {
    previousPlatform = DeviceInfoPlatform.instance;
    DeviceInfoPlatform.instance = MethodChannelDeviceInfo();
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    DeviceInfoPlatform.instance = previousPlatform;
  });
  Future<int> freshSdk() async => (await DeviceInfoPlugin().androidInfo).version.sdkInt;
  const android = PlatformCapabilities.forEnvironment(isWeb: false, operatingSystem: 'android');

  test('real plugin boundary, startup seed, foreground and public SDK reader parity', () async {
    var requests = 0;
    Object reply = 28;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'getDeviceInfo');
      requests++;
      final current = reply;
      if (current is PlatformException) throw current;
      return _androidReply(current as int);
    });
    const downloads = 100;
    expect(await freshSdk(), 28);
    expect(await freshSdk(), 28);
    for (var i = 0; i < downloads; i++) {
      expect(await freshSdk(), 28);
    }
    expect(requests, downloads + 2);
    final oldCalls = requests;

    var before = requests;
    reply = PlatformException(code: 'fixture-unavailable');
    await expectLater(readAndroidSdkInt(), throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'fixture-unavailable')));
    expect(requests, before + 1);
    final failedForeground = _ForegroundProbe();
    await GopeedAndroidForegroundService(adapter: failedForeground, capabilities: android).initialize();
    expect(failedForeground.options?.autoRunOnBoot, isFalse);
    expect(requests, before + 2);
    reply = 0;
    expect(await readAndroidSdkInt(), 0);
    reply = -1;
    expect(await readAndroidSdkInt(), -1);
    expect(requests, before + 4);

    reply = 28;
    before = requests;
    final profile = await DeviceInfoPlugin().androidInfo;
    expect(profile.systemFeatures, contains('android.software.leanback'));
    rememberAndroidSdkInt(profile.version.sdkInt);
    final foreground = _ForegroundProbe();
    await GopeedAndroidForegroundService(adapter: foreground, capabilities: android).initialize();
    expect(foreground.options?.autoRunOnBoot, isTrue);
    for (var i = 0; i < downloads; i++) {
      expect(await readAndroidSdkInt(), 28);
    }
    expect(requests, before + 1, reason: 'One actual profile channel query, 100 public reader calls plus default foreground');
    rememberAndroidSdkInt(0);
    rememberAndroidSdkInt(-1);
    expect(await readAndroidSdkInt(), 28);
    expect(requests, before + 1);
    debugPrintSynchronously('ANDROID_SDK_REQUESTS old=$oldCalls new=${requests-before} public_reads=$downloads');
  });

  test('standalone scalar cache resolves the real plugin only once after success', () async {
    var requests = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'getDeviceInfo');
      requests++;
      return _androidReply(35);
    });
    final cache = AndroidSdkIntCache(load: freshSdk);
    for (var i = 0; i < 100; i++) {
      expect(await cache.read(), 35);
    }
    expect(requests, 1);
  });

  test('simultaneous cold plugin calls keep their own error/result', () async {
    final firstReply = Completer<Object>();
    final secondReply = Completer<Object>();
    final bothEntered = Completer<void>();
    var requests = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'getDeviceInfo');
      final index = ++requests;
      if (index == 2) bothEntered.complete();
      return index == 1 ? firstReply.future : secondReply.future;
    });
    final cache = AndroidSdkIntCache(load: freshSdk);
    final first = cache.read();
    final second = cache.read();
    final failure = expectLater(first, throwsA(isA<PlatformException>()));
    await bothEntered.future.timeout(const Duration(seconds: 5));
    expect(requests, 2);
    secondReply.complete(_androidReply(34));
    expect(await second, 34);
    firstReply.completeError(PlatformException(code: 'first-failed'));
    await failure;
    expect(await cache.read(), 34);
    expect(requests, 2, reason: 'Successful later call is retained, failed first call still failed');
  });
}
