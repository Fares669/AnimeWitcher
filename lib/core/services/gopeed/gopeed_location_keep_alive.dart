import 'package:flutter/services.dart';

import '../../platform/platform_capabilities.dart';

/// Dart bridge to iOS's `com.animewitcher.app/location_keep_alive` channel
/// backed by `LocationKeepAliveManager.swift` (adapted from GopeedLab/gopeed).
/// Safe no-op off iOS and on Tizen/Web.
final class GopeedLocationKeepAlive {
  GopeedLocationKeepAlive({
    MethodChannel? channel,
    this._capabilities,
  }) : _channel = channel ?? defaultChannel;

  static const String channelName = 'com.animewitcher.app/location_keep_alive';
  static const MethodChannel defaultChannel = MethodChannel(channelName);

  final MethodChannel _channel;
  final PlatformCapabilities? _capabilities;

  bool get _isSupportedPlatform {
    final caps = _capabilities ?? PlatformCapabilities.current;
    return !caps.isWeb &&
        !caps.isTizen &&
        caps.operatingSystem.toLowerCase() == 'ios';
  }

  Future<bool> requestPermission() async {
    if (!_isSupportedPlatform) return false;
    try {
      return await _channel.invokeMethod<bool>('requestPermission') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> start() async {
    if (!_isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('start');
    } on MissingPluginException {
      // Ignored when host doesn't expose the channel (e.g. unit tests).
    } on PlatformException {
      // Keep downloads running even if CoreLocation refuses to start.
    }
  }

  Future<void> stop() async {
    if (!_isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      // Ignored when host doesn't expose the channel.
    } on PlatformException {
      // Best-effort cleanup.
    }
  }
}
