import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../../platform/android_sdk_info.dart';
import '../../platform/platform_capabilities.dart';

/// Abstraction over `FlutterForegroundTask` static calls for unit testing.
abstract interface class ForegroundTaskAdapter {
  void init({
    required AndroidNotificationOptions androidNotificationOptions,
    required IOSNotificationOptions iosNotificationOptions,
    required ForegroundTaskOptions foregroundTaskOptions,
  });

  Future<bool> isRunningService();

  Future<ServiceRequestResult> startService({
    required int serviceId,
    required List<ForegroundServiceTypes> serviceTypes,
    required String notificationTitle,
    required String notificationText,
  });

  Future<ServiceRequestResult> updateService({
    required String notificationTitle,
    required String notificationText,
  });

  Future<ServiceRequestResult> stopService();
}

final class _DefaultForegroundTaskAdapter implements ForegroundTaskAdapter {
  const _DefaultForegroundTaskAdapter();

  @override
  void init({
    required AndroidNotificationOptions androidNotificationOptions,
    required IOSNotificationOptions iosNotificationOptions,
    required ForegroundTaskOptions foregroundTaskOptions,
  }) {
    FlutterForegroundTask.init(
      androidNotificationOptions: androidNotificationOptions,
      iosNotificationOptions: iosNotificationOptions,
      foregroundTaskOptions: foregroundTaskOptions,
    );
  }

  @override
  Future<bool> isRunningService() => FlutterForegroundTask.isRunningService;

  @override
  Future<ServiceRequestResult> startService({
    required int serviceId,
    required List<ForegroundServiceTypes> serviceTypes,
    required String notificationTitle,
    required String notificationText,
  }) {
    return FlutterForegroundTask.startService(
      serviceId: serviceId,
      serviceTypes: serviceTypes,
      notificationTitle: notificationTitle,
      notificationText: notificationText,
    );
  }

  @override
  Future<ServiceRequestResult> updateService({
    required String notificationTitle,
    required String notificationText,
  }) {
    return FlutterForegroundTask.updateService(
      notificationTitle: notificationTitle,
      notificationText: notificationText,
    );
  }

  @override
  Future<ServiceRequestResult> stopService() =>
      FlutterForegroundTask.stopService();
}

/// Manages the Android `dataSync` foreground service keeping `libgopeed` alive
/// while downloads are active. Safe no-op off Android (including Tizen/Web).
final class GopeedAndroidForegroundService {
  GopeedAndroidForegroundService({
    ForegroundTaskAdapter? adapter,
    PlatformCapabilities? capabilities,
    Future<int> Function()? readAndroidSdkInt,
    DateTime Function()? now,
    this.notificationTitle = 'AnimeWitcher',
    this.updateThrottle = const Duration(milliseconds: 750),
  }) : _adapter = adapter ?? const _DefaultForegroundTaskAdapter(),
       _capabilities = capabilities, // ignore: prefer_initializing_formals
       _readAndroidSdkInt = readAndroidSdkInt ?? _defaultReadAndroidSdkInt,
       _now = now ?? DateTime.now;

  static const String channelId = 'animewitcher_downloads';
  static const String channelName = 'Downloads';
  static const String channelDescription = 'Active episode and manga downloads';
  static const int serviceId = 9001;

  final ForegroundTaskAdapter _adapter;
  final PlatformCapabilities? _capabilities;
  final Future<int> Function() _readAndroidSdkInt;
  final DateTime Function() _now;
  final String notificationTitle;
  final Duration updateThrottle;

  bool _initialized = false;
  int _lastActiveCount = 0;
  DateTime? _lastUpdateAt;
  String? _lastNotificationText;
  double? _lastNotificationBytesPerSec;
  Future<void> _serial = Future<void>.value();

  bool get _isAndroid {
    final caps = _capabilities ?? PlatformCapabilities.current;
    return !caps.isWeb &&
        !caps.isTizen &&
        caps.operatingSystem.toLowerCase() == 'android';
  }

  static Future<int> _defaultReadAndroidSdkInt() async {
    try {
      return await readAndroidSdkInt();
    } catch (_) {
      // Fail closed to API 35 semantics so autoRunOnBoot stays disabled when
      // SDK version cannot be verified.
      return 35;
    }
  }

  /// Initializes notification channel and foreground-task options once.
  Future<void> initialize() {
    if (!_isAndroid) return Future<void>.value();
    return _enqueue(() async {
      await _ensureInitialized();
    });
  }

  Future<void> _ensureInitialized() async {
    if (_initialized) return;
    final sdkInt = await _readAndroidSdkInt();
    _adapter.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: channelId,
        channelName: channelName,
        channelDescription: channelDescription,
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        enableVibration: false,
        playSound: false,
        showWhen: false,
        showBadge: false,
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: sdkInt < 35,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: true,
        allowWifiLock: true,
        allowAutoRestart: false,
      ),
    );
    _initialized = true;
  }

  /// Starts the service when [activeCount] > 0, updates its notification text
  /// while active, and stops it once downloads return to zero.
  Future<void> update({required int activeCount, double bytesPerSec = 0}) {
    if (!_isAndroid) return Future<void>.value();
    return _enqueue(() async {
      try {
        final normalizedCount = activeCount < 0 ? 0 : activeCount;
        final running = await _adapter.isRunningService();

        if (normalizedCount == 0) {
          _lastActiveCount = 0;
          _lastUpdateAt = null;
          _lastNotificationText = null;
          _lastNotificationBytesPerSec = null;
          if (running) {
            await _adapter.stopService();
          }
          return;
        }

        await _ensureInitialized();
        if (!running) {
          final text = formatNotificationText(
            normalizedCount,
            bytesPerSec: bytesPerSec,
          );
          final now = _now();
          final result = await _adapter.startService(
            serviceId: serviceId,
            serviceTypes: const <ForegroundServiceTypes>[
              ForegroundServiceTypes.dataSync,
            ],
            notificationTitle: notificationTitle,
            notificationText: text,
          );
          _lastActiveCount = normalizedCount;
          _lastUpdateAt = now;
          _lastNotificationText = result is ServiceRequestSuccess ? text : null;
          _lastNotificationBytesPerSec =
              result is ServiceRequestSuccess ? bytesPerSec : null;
          return;
        }

        final now = _now();
        final countChanged = normalizedCount != _lastActiveCount;
        final throttleElapsed =
            _lastUpdateAt == null ||
            now.difference(_lastUpdateAt!) >= updateThrottle;
        if (!countChanged && !throttleElapsed) {
          return;
        }
        // Progress events can carry identical displayed text (for example
        // with speed hidden or rounded to the same value). Avoid republishing
        // it, but keep the native running-service check on every event so a
        // stopped service is still restarted, even with unchanged text.
        // A successfully published count and raw speed imply the same text.
        // All nonpositive speeds omit the speed suffix. For changed raw
        // speeds still use the original formatted-text equality (rounding).
        final lastSpeed = _lastNotificationBytesPerSec;
        if (!countChanged &&
            _lastNotificationText != null &&
            lastSpeed != null &&
            (bytesPerSec == lastSpeed ||
                (bytesPerSec <= 0 && lastSpeed <= 0))) {
          return;
        }
        final text = formatNotificationText(
          normalizedCount,
          bytesPerSec: bytesPerSec,
        );
        if (text == _lastNotificationText) return;
        final result = await _adapter.updateService(
          notificationTitle: notificationTitle,
          notificationText: text,
        );
        _lastActiveCount = normalizedCount;
        _lastUpdateAt = now;
        _lastNotificationText = result is ServiceRequestSuccess ? text : null;
        _lastNotificationBytesPerSec =
            result is ServiceRequestSuccess ? bytesPerSec : null;
      } on MissingPluginException {
        _lastNotificationText = null;
        _lastNotificationBytesPerSec = null;
        // Ignore in headless/test hosts without Android plugin registration.
      } on PlatformException {
        _lastNotificationText = null;
        _lastNotificationBytesPerSec = null;
        // Never allow foreground-service quirks to break download execution.
      }
    });
  }

  Future<void> stop() => update(activeCount: 0);

  Future<void> _enqueue(Future<void> Function() action) {
    final next = _serial.then((_) => action(), onError: (_) => action());
    _serial = next.catchError((Object _, StackTrace _) {});
    return next;
  }

  static String formatNotificationText(
    int activeCount, {
    double bytesPerSec = 0,
  }) {
    final noun = activeCount == 1 ? 'download' : 'downloads';
    if (bytesPerSec <= 0) {
      return 'Downloading $activeCount $noun';
    }
    return 'Downloading $activeCount $noun • ${_formatSpeed(bytesPerSec)}';
  }

  static String _formatSpeed(double bytesPerSec) {
    const kib = 1024.0;
    const mib = 1024.0 * 1024.0;
    if (bytesPerSec >= mib) {
      return '${(bytesPerSec / mib).toStringAsFixed(1)} MB/s';
    }
    if (bytesPerSec >= kib) {
      return '${(bytesPerSec / kib).toStringAsFixed(0)} KB/s';
    }
    return '${bytesPerSec.toStringAsFixed(0)} B/s';
  }
}
