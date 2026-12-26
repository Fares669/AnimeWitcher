import 'package:flutter/services.dart';

import '../../platform/platform_capabilities.dart';

/// Dart bridge to iOS's `com.animewitcher.app/continued_processing` channel
/// backed by `GopeedContinuedProcessingManager.swift` (`BGContinuedProcessingTask`
/// on iOS 26+). Safe no-op returning defaults off iOS and on Tizen/Web.
final class GopeedContinuedProcessing {
  GopeedContinuedProcessing({
    MethodChannel? channel,
    this._capabilities,
  }) : _channel = channel ?? defaultChannel;

  static const String channelName =
      'com.animewitcher.app/continued_processing';
  static const MethodChannel defaultChannel = MethodChannel(channelName);

  final MethodChannel _channel;
  final PlatformCapabilities? _capabilities;

  bool get _isSupportedPlatform {
    final caps = _capabilities ?? PlatformCapabilities.current;
    return !caps.isWeb &&
        !caps.isTizen &&
        caps.operatingSystem.toLowerCase() == 'ios';
  }

  Future<bool> isSupported() async {
    if (!_isSupportedPlatform) return false;
    try {
      return await _channel.invokeMethod<bool>('isSupported') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> setEnabled(bool enabled) async {
    if (!_isSupportedPlatform) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'setEnabled',
            <String, Object?>{'enabled': enabled},
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<int?> availableDiskBytes(String path) async {
    if (!_isSupportedPlatform) return null;
    try {
      final result = await _channel.invokeMethod<num>(
        'availableDiskBytes',
        <String, Object?>{'path': path},
      );
      return result?.toInt();
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}
