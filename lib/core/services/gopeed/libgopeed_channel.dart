import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'gopeed_models.dart';

/// Mobile (Android/iOS) transport speaking the native MethodChannel contract
/// exposed by `MainActivity.kt` and `AppDelegate.swift`.
final class LibgopeedChannel implements GopeedTransport {
  LibgopeedChannel({MethodChannel? channel})
    : _channel = channel ?? defaultChannel {
    _channel.setMethodCallHandler(_handleMethodCall);
  }

  static const String channelName = 'com.animewitcher.app/libgopeed';
  static const MethodChannel defaultChannel = MethodChannel(channelName);

  final MethodChannel _channel;
  final StreamController<GopeedTaskEvent> _taskEvents =
      StreamController<GopeedTaskEvent>.broadcast();
  int _nextRequestId = 1;

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    if (call.method != 'taskEvent') return null;
    final raw = call.arguments;
    if (raw is! String || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final event = GopeedTaskEvent.tryFromJson(
          decoded.cast<String, dynamic>(),
        );
        if (event != null && !_taskEvents.isClosed) {
          _taskEvents.add(event);
        }
      }
    } catch (_) {
      // Ignore malformed native event payloads so the bridge stays healthy.
    }
    return null;
  }

  @override
  Future<int> start(GopeedStartConfig config) async {
    final port = await _channel.invokeMethod<num>('start', <String, Object?>{
      'cfg': jsonEncode(config.toJson()),
    });
    return port?.toInt() ?? 0;
  }

  @override
  Future<void> stop() async {
    await _channel.invokeMethod<void>('stop');
  }

  Future<GopeedApiServerOperationResult> _apiServerOperation(
    String method,
  ) async {
    final payload = await _channel.invokeMethod<String>(method) ?? '{}';
    return GopeedApiServerOperationResult.fromJson(
      jsonDecode(payload) as Map<String, dynamic>,
    );
  }

  @override
  Future<GopeedApiServerOperationResult> getApiServerState() =>
      _apiServerOperation('getApiServerState');

  @override
  Future<GopeedApiServerOperationResult> startApiServer() =>
      _apiServerOperation('startApiServer');

  @override
  Future<GopeedApiServerOperationResult> stopApiServer() =>
      _apiServerOperation('stopApiServer');

  @override
  Future<GopeedApiServerOperationResult> restartApiServer() =>
      _apiServerOperation('restartApiServer');

  @override
  Future<String> invoke(
    String method,
    String path, {
    String query = '',
    String body = '',
  }) async {
    final requestID = _nextRequestId++;
    final result = await _channel.invokeMethod<String>(
      'invoke',
      <String, Object?>{
        'requestID': requestID,
        'method': method,
        'path': path,
        'query': query,
        'body': body,
      },
    );
    return result ?? '';
  }

  @override
  Stream<GopeedTaskEvent> get taskEvents => _taskEvents.stream;

  @override
  Future<void> subscribeTaskEvents(Set<GopeedTaskEventType> events) {
    return _channel.invokeMethod<void>(
      'subscribeTaskEvents',
      <String, Object?>{'mask': events.mask},
    );
  }

  Future<void> dispose() async {
    _channel.setMethodCallHandler(null);
    if (!_taskEvents.isClosed) {
      await _taskEvents.close();
    }
  }
}
