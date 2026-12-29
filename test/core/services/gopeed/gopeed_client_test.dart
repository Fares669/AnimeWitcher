import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/platform/platform_capabilities.dart';
import 'package:animewitcher/core/services/gopeed/gopeed_android_foreground_service.dart';
import 'package:animewitcher/core/services/gopeed/gopeed_client.dart';
import 'package:animewitcher/core/services/gopeed/gopeed_continued_processing.dart';
import 'package:animewitcher/core/services/gopeed/gopeed_location_keep_alive.dart';
import 'package:animewitcher/core/services/gopeed/gopeed_models.dart';
import 'package:animewitcher/core/services/gopeed/libgopeed_bindings.dart';
import 'package:animewitcher/core/services/gopeed/libgopeed_channel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _RecordedInvoke = ({
  String method,
  String path,
  String query,
  String body,
});

final class _MockGopeedTransport implements GopeedTransport {
  GopeedStartConfig? lastStartConfig;
  Set<GopeedTaskEventType>? lastSubscribedEvents;
  int stopCalls = 0;
  final List<_RecordedInvoke> invokes = <_RecordedInvoke>[];
  final StreamController<GopeedTaskEvent> _events =
      StreamController<GopeedTaskEvent>.broadcast();

  String Function(String method, String path, String query, String body)?
  handler;

  void emitEvent(GopeedTaskEvent event) => _events.add(event);

  @override
  Future<int> start(GopeedStartConfig config) async {
    lastStartConfig = config;
    return 0;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  @override
  Future<String> invoke(
    String method,
    String path, {
    String query = '',
    String body = '',
  }) async {
    invokes.add((method: method, path: path, query: query, body: body));
    return handler?.call(method, path, query, body) ??
        jsonEncode(<String, dynamic>{'code': 0, 'msg': '', 'data': null});
  }

  @override
  Stream<GopeedTaskEvent> get taskEvents => _events.stream;

  @override
  Future<void> subscribeTaskEvents(Set<GopeedTaskEventType> events) async {
    lastSubscribedEvents = events;
  }

  @override
  Future<GopeedApiServerOperationResult> getApiServerState() async =>
      const GopeedApiServerOperationResult(
        state: GopeedApiServerState(
          enabled: false,
          mcpEnabled: false,
          running: false,
          network: '',
          address: '',
          runningPort: 0,
          pendingApply: false,
          lastError: '',
        ),
      );

  @override
  Future<GopeedApiServerOperationResult> startApiServer() =>
      getApiServerState();

  @override
  Future<GopeedApiServerOperationResult> stopApiServer() => getApiServerState();

  @override
  Future<GopeedApiServerOperationResult> restartApiServer() =>
      getApiServerState();

  Future<void> close() => _events.close();
}

final class _FakeForegroundTaskAdapter implements ForegroundTaskAdapter {
  AndroidNotificationOptions? androidOptions;
  ForegroundTaskOptions? taskOptions;
  bool running = false;
  bool failNextUpdate = false;
  int runningChecks = 0;
  int startCount = 0;
  int updateCount = 0;
  int stopCount = 0;
  String? lastTitle;
  String? lastText;
  List<ForegroundServiceTypes>? lastServiceTypes;

  @override
  void init({
    required AndroidNotificationOptions androidNotificationOptions,
    required IOSNotificationOptions iosNotificationOptions,
    required ForegroundTaskOptions foregroundTaskOptions,
  }) {
    androidOptions = androidNotificationOptions;
    taskOptions = foregroundTaskOptions;
  }

  @override
  Future<bool> isRunningService() async {
    runningChecks++;
    return running;
  }

  @override
  Future<ServiceRequestResult> startService({
    required int serviceId,
    required List<ForegroundServiceTypes> serviceTypes,
    required String notificationTitle,
    required String notificationText,
  }) async {
    running = true;
    startCount++;
    lastServiceTypes = serviceTypes;
    lastTitle = notificationTitle;
    lastText = notificationText;
    return const ServiceRequestSuccess();
  }

  @override
  Future<ServiceRequestResult> updateService({
    required String notificationTitle,
    required String notificationText,
  }) async {
    updateCount++;
    if (failNextUpdate) {
      failNextUpdate = false;
      return ServiceRequestFailure(error: StateError('notification update failed'));
    }
    lastTitle = notificationTitle;
    lastText = notificationText;
    return const ServiceRequestSuccess();
  }

  @override
  Future<ServiceRequestResult> stopService() async {
    running = false;
    stopCount++;
    return const ServiceRequestSuccess();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('GopeedClient', () {
    late _MockGopeedTransport transport;
    late GopeedClient client;
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('gopeed_client_test_');
      transport = _MockGopeedTransport();
      client = GopeedClient(transport: transport);
    });

    tearDown(() async {
      await client.dispose();
      await transport.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('startWithDefaults disables API/MCP, uses bolt storage, and subscribes to all events', () async {
      final port = await client.startWithDefaults(storageDir: tempDir.path);
      expect(port, 0);
      expect(client.isStarted, isTrue);

      final cfg = transport.lastStartConfig!;
      expect(cfg.apiEnable, isFalse);
      expect(cfg.mcpEnable, isFalse);
      expect(cfg.storage, 'bolt');
      expect(cfg.storageDir, tempDir.path);
      expect(cfg.refreshInterval, 350);
      expect(transport.lastSubscribedEvents, GopeedTaskEventType.all);
      expect(GopeedTaskEventType.all.mask, 1 | 2 | 4 | 8 | 16 | 32);

      await client.stop();
      expect(client.isStarted, isFalse);
      expect(transport.stopCalls, 1);
      // Idempotent second stop
      await client.stop();
      expect(transport.stopCalls, 1);
    });

    test('createTask sends headers, labels, skipAutoCategorize, and clamped connections', () async {
      transport.handler = (method, path, query, body) {
        return jsonEncode(<String, dynamic>{
          'code': 0,
          'msg': '',
          'data': 'gp_task_1',
        });
      };

      final id = await client.createTask(
        url: 'https://cdn.example/ep1.mp4',
        path: '/downloads',
        name: 'ep1.mp4',
        headers: const <String, String>{
          'Referer': 'https://site.example/',
          'Cookie': 'sid=abc',
        },
        labels: const <String, String>{kGopeedAwTaskIdLabel: 'aw_v2_dl_1'},
        connections: 0,
        size: 4096,
      );

      expect(id, 'gp_task_1');
      final call = transport.invokes.single;
      expect(call.method, 'POST');
      expect(call.path, '/api/v1/tasks');
      final body = jsonDecode(call.body) as Map<String, dynamic>;
      expect(body['req']['url'], 'https://cdn.example/ep1.mp4');
      expect(body['req']['extra']['header'], <String, String>{
        'Referer': 'https://site.example/',
        'Cookie': 'sid=abc',
      });
      expect(body['req']['labels'], <String, String>{
        kGopeedAwTaskIdLabel: 'aw_v2_dl_1',
      });
      expect(body['opts']['path'], '/downloads');
      expect(body['opts']['name'], 'ep1.mp4');
      expect(body['opts']['skipAutoCategorize'], isTrue);
      expect(body['opts']['size'], 4096);
      expect(body['opts']['extra']['connections'], 1);
    });

    test('createTaskBatch, patchTask, pause/continue/delete, listTasks, and config map cleanly', () async {
      transport.handler = (method, path, query, body) {
        if (method == 'POST' && path == '/api/v1/tasks/batch') {
          return jsonEncode(<String, dynamic>{
            'code': 0,
            'msg': '',
            'data': <String, dynamic>{
              'taskIds': <String>['t1', 't2'],
              'parentId': 'grp_1',
            },
          });
        }
        if (method == 'GET' && path == '/api/v1/tasks/t1') {
          return jsonEncode(<String, dynamic>{
            'code': 0,
            'msg': '',
            'data': <String, dynamic>{
              'id': 't1',
              'protocol': 'http',
              'name': 'ep1.mp4',
              'status': 'running',
              'error': <String, dynamic>{
                'code': 'http_403',
                'detail': 'http request fail, code:403',
              },
              'progress': <String, dynamic>{
                'downloaded': 512,
                'speed': 1024,
              },
              'meta': <String, dynamic>{
                'req': <String, dynamic>{
                  'url': 'https://cdn.example/ep1.mp4',
                  'labels': <String, dynamic>{kGopeedAwTaskIdLabel: 'aw_1'},
                },
                'opts': <String, dynamic>{
                  'path': '/dl',
                  'name': 'ep1.mp4',
                  'extra': <String, dynamic>{'connections': 4},
                },
                'res': <String, dynamic>{'size': 2048},
              },
            },
          });
        }
        if (method == 'GET' && path == '/api/v1/tasks/t1/status') {
          return jsonEncode(<String, dynamic>{
            'code': 0,
            'msg': '',
            'data': <String, dynamic>{
              'status': 'running',
              'downloaded': 1024,
              'total': 2048,
              'speed': 512,
              'files': <Map<String, dynamic>>[
                <String, dynamic>{'index': 0, 'size': 2048, 'downloaded': 1024},
              ],
            },
          });
        }
        if (method == 'GET' && path == '/api/v1/tasks') {
          return jsonEncode(<String, dynamic>{
            'code': 0,
            'msg': '',
            'data': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 't1',
                'protocol': 'http',
                'name': 'ep1.mp4',
                'status': 'pause',
              },
            ],
          });
        }
        if (method == 'GET' && path == '/api/v1/config') {
          return jsonEncode(<String, dynamic>{
            'code': 0,
            'msg': '',
            'data': <String, dynamic>{'maxRunning': 5},
          });
        }
        return jsonEncode(<String, dynamic>{
          'code': 0,
          'msg': '',
          'data': null,
        });
      };

      final batch = await client.createTaskBatch(
        items: const <GopeedCreateTaskBatchItem>[
          GopeedCreateTaskBatchItem(url: 'https://cdn.example/1.jpg'),
          GopeedCreateTaskBatchItem(url: 'https://cdn.example/2.jpg'),
        ],
        path: '/manga',
      );
      expect(batch.taskIds, <String>['t1', 't2']);
      expect(batch.parentId, 'grp_1');

      await client.patchTask(
        't1',
        url: 'https://cdn.example/ep1-fresh.mp4',
        headers: const <String, String>{'Authorization': 'Bearer fresh'},
        size: 4096,
      );
      final patchCall = transport.invokes.last;
      expect(patchCall.method, 'PATCH');
      expect(patchCall.path, '/api/v1/tasks/t1');

      await client.pauseTask('t1');
      await client.continueTask('t1');
      await client.pauseAll();
      await client.continueAll();
      await client.deleteTask('t1', force: true);
      expect(transport.invokes.last.method, 'DELETE');
      expect(transport.invokes.last.query, 'force=true');

      final task = await client.getTask('t1');
      expect(task?.awTaskId, 'aw_1');
      expect(task?.connections, 4);
      expect(task?.totalSize, 2048);
      expect(task?.error?.code, 'http_403');

      final status = await client.getTaskStatus('t1');
      expect(status?.downloaded, 1024);
      expect(status?.total, 2048);
      expect(status?.files.single.downloaded, 1024);

      final listed = await client.listTasks(
        statuses: const <GopeedTaskStatus>[GopeedTaskStatus.pause],
      );
      expect(listed.single.id, 't1');
      expect(transport.invokes.last.query, 'status=pause');

      final config = await client.getConfig();
      expect(config['maxRunning'], 5);
      await client.putConfig(<String, dynamic>{'maxRunning': 16});
    });

    test('envelope errors raise GopeedApiException and taskNotFound maps cleanly', () async {
      transport.handler = (method, path, query, body) {
        if (path == '/api/v1/tasks/missing' ||
            path == '/api/v1/tasks/missing/status') {
          return jsonEncode(<String, dynamic>{
            'code': GopeedRespCode.taskNotFound,
            'msg': 'task not found',
            'data': null,
          });
        }
        return jsonEncode(<String, dynamic>{
          'code': GopeedRespCode.error,
          'msg': 'disk full',
          'data': null,
        });
      };

      expect(await client.getTask('missing'), isNull);
      expect(await client.getTaskStatus('missing'), isNull);
      await client.deleteTask('missing'); // idempotent

      await expectLater(
        () => client.pauseTask('broken'),
        throwsA(
          isA<GopeedApiException>()
              .having((e) => e.code, 'code', GopeedRespCode.error)
              .having((e) => e.message, 'message', 'disk full'),
        ),
      );
    });

    test('source-expired HTTP status classification avoids false positives', () {
      expect(isGopeedSourceExpiredFailure(code: 'http_401'), isTrue);
      expect(isGopeedSourceExpiredFailure(code: 'http_403'), isTrue);
      expect(isGopeedSourceExpiredFailure(code: 'http_404'), isTrue);
      expect(isGopeedSourceExpiredFailure(code: 'http_410'), isTrue);
      expect(
        isGopeedSourceExpiredFailure(detail: 'http request fail, code:403'),
        isTrue,
      );
      expect(
        isGopeedSourceExpiredFailure(detail: 'unexpected status code 410'),
        isTrue,
      );
      expect(isGopeedSourceExpiredFailure(code: 'http_500'), isFalse);
      expect(
        isGopeedSourceExpiredFailure(detail: 'short read after 403 bytes'),
        isFalse,
      );
      expect(
        isGopeedSourceExpiredFailure(detail: 'connection timeout after 404ms'),
        isFalse,
      );
    });

    test('task events stream forwards valid events and ignores unknown types', () async {
      final received = <GopeedTaskEvent>[];
      final sub = client.events.listen(received.add);
      addTearDown(sub.cancel);

      transport.emitEvent(
        const GopeedTaskEvent(
          type: GopeedTaskEventType.progress,
          taskId: 'gp_1',
          name: 'ep1.mp4',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(received.single.type, GopeedTaskEventType.progress);
      expect(
        GopeedTaskEvent.tryFromJson(<String, dynamic>{
          'type': 'task.future_unknown',
          'taskId': 'gp_1',
        }),
        isNull,
      );
    });
  });

  group('LibgopeedChannel', () {
    const channel = MethodChannel(LibgopeedChannel.channelName);
    final calls = <MethodCall>[];
    late LibgopeedChannel bridge;

    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return switch (call.method) {
              'start' => 0,
              'invoke' => '{"code":0,"msg":"","data":"ok"}',
              'getApiServerState' ||
              'startApiServer' ||
              'stopApiServer' ||
              'restartApiServer' =>
                '{"state":{"enabled":false,"mcpEnabled":false,"running":false,"network":"","address":"","runningPort":0,"pendingApply":false,"lastError":""},"error":""}',
              _ => null,
            };
          });
      bridge = LibgopeedChannel(channel: channel);
    });

    tearDown(() async {
      await bridge.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('matches native MethodChannel contract and decodes reverse taskEvent', () async {
      final events = <GopeedTaskEvent>[];
      final sub = bridge.taskEvents.listen(events.add);
      addTearDown(sub.cancel);

      expect(await bridge.start(const GopeedStartConfig()), 0);
      await bridge.subscribeTaskEvents(GopeedTaskEventType.all);
      expect(
        await bridge.invoke('GET', '/api/v1/tasks', query: 'status=running'),
        '{"code":0,"msg":"","data":"ok"}',
      );
      expect((await bridge.getApiServerState()).state?.running, isFalse);
      await bridge.startApiServer();
      await bridge.stopApiServer();
      await bridge.restartApiServer();
      await bridge.stop();

      expect(calls.map((c) => c.method).toList(), <String>[
        'start',
        'subscribeTaskEvents',
        'invoke',
        'getApiServerState',
        'startApiServer',
        'stopApiServer',
        'restartApiServer',
        'stop',
      ]);
      expect(
        (calls[1].arguments as Map<Object?, Object?>)['mask'],
        GopeedTaskEventType.all.mask,
      );
      final invokeArgs = calls[2].arguments as Map<Object?, Object?>;
      expect(invokeArgs['requestID'], isA<int>());
      expect(invokeArgs['method'], 'GET');
      expect(invokeArgs['path'], '/api/v1/tasks');
      expect(invokeArgs['query'], 'status=running');
      expect(invokeArgs['body'], '');

      // Simulate native reverse call: taskEvent with JSON String payload.
      final encoded = const StandardMethodCodec().encodeMethodCall(
        const MethodCall(
          'taskEvent',
          '{"type":"task.error","taskId":"gp_9","name":"ep9.mp4","error":"http request fail, code:403"}',
        ),
      );
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            LibgopeedChannel.channelName,
            encoded,
            (_) {},
          );
      await Future<void>.delayed(Duration.zero);
      expect(events.single.type, GopeedTaskEventType.error);
      expect(events.single.taskId, 'gp_9');
      expect(events.single.error, 'http request fail, code:403');
    });
  });

  group('Platform background controllers & bindings', () {
    test('GopeedContinuedProcessing is safe no-op off iOS and calls channel on iOS', () async {
      const channel = MethodChannel(GopeedContinuedProcessing.channelName);
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return switch (call.method) {
              'isSupported' => true,
              'setEnabled' => true,
              'availableDiskBytes' => 123456789,
              _ => null,
            };
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final linuxBridge = GopeedContinuedProcessing(
        channel: channel,
        capabilities: const PlatformCapabilities.forEnvironment(
          isWeb: false,
          operatingSystem: 'linux',
        ),
      );
      expect(await linuxBridge.isSupported(), isFalse);
      expect(await linuxBridge.setEnabled(true), isFalse);
      expect(await linuxBridge.availableDiskBytes('/tmp'), isNull);
      expect(calls, isEmpty);

      final iosBridge = GopeedContinuedProcessing(
        channel: channel,
        capabilities: const PlatformCapabilities.forEnvironment(
          isWeb: false,
          operatingSystem: 'ios',
        ),
      );
      expect(await iosBridge.isSupported(), isTrue);
      expect(await iosBridge.setEnabled(true), isTrue);
      expect(await iosBridge.availableDiskBytes('/var/mobile'), 123456789);
      expect(calls.map((c) => c.method).toList(), <String>[
        'isSupported',
        'setEnabled',
        'availableDiskBytes',
      ]);
    });

    test('GopeedLocationKeepAlive is safe no-op off iOS and calls channel on iOS', () async {
      const channel = MethodChannel(GopeedLocationKeepAlive.channelName);
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return switch (call.method) {
              'requestPermission' => true,
              _ => null,
            };
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final linuxBridge = GopeedLocationKeepAlive(
        channel: channel,
        capabilities: const PlatformCapabilities.forEnvironment(
          isWeb: false,
          operatingSystem: 'linux',
        ),
      );
      expect(await linuxBridge.requestPermission(), isFalse);
      await linuxBridge.start();
      await linuxBridge.stop();
      expect(calls, isEmpty);

      final iosBridge = GopeedLocationKeepAlive(
        channel: channel,
        capabilities: const PlatformCapabilities.forEnvironment(
          isWeb: false,
          operatingSystem: 'ios',
        ),
      );
      expect(await iosBridge.requestPermission(), isTrue);
      await iosBridge.start();
      await iosBridge.stop();
      expect(calls.map((c) => c.method).toList(), <String>[
        'requestPermission',
        'start',
        'stop',
      ]);
    });

    test('GopeedAndroidForegroundService respects sdkInt<35, throttles updates, and stops when idle', () async {
      var now = DateTime.utc(2026, 12, 26, 8);
      final adapter = _FakeForegroundTaskAdapter();

      final service34 = GopeedAndroidForegroundService(
        adapter: adapter,
        capabilities: const PlatformCapabilities.forEnvironment(
          isWeb: false,
          operatingSystem: 'android',
        ),
        readAndroidSdkInt: () async => 34,
        now: () => now,
      );
      await service34.update(activeCount: 2, bytesPerSec: 2 * 1024 * 1024);
      expect(adapter.startCount, 1);
      expect(adapter.androidOptions?.channelId, 'animewitcher_downloads');
      expect(
        adapter.androidOptions?.channelImportance,
        NotificationChannelImportance.LOW,
      );
      expect(adapter.androidOptions?.priority, NotificationPriority.LOW);
      expect(adapter.taskOptions?.allowWakeLock, isTrue);
      expect(adapter.taskOptions?.allowWifiLock, isTrue);
      expect(adapter.taskOptions?.autoRunOnBoot, isTrue);
      expect(adapter.lastServiceTypes, <ForegroundServiceTypes>[
        ForegroundServiceTypes.dataSync,
      ]);
      expect(adapter.lastText, 'Downloading 2 downloads • 2.0 MB/s');

      // Same count inside throttle window skips redundant update.
      now = now.add(const Duration(milliseconds: 200));
      await service34.update(activeCount: 2, bytesPerSec: 3 * 1024 * 1024);
      expect(adapter.updateCount, 0);

      // Count change bypasses throttle.
      await service34.update(activeCount: 1, bytesPerSec: 1024 * 512);
      expect(adapter.updateCount, 1);
      expect(adapter.lastText, 'Downloading 1 download • 512 KB/s');

      await service34.stop();
      expect(adapter.stopCount, 1);
      expect(adapter.running, isFalse);

      // API 35+ disables autoRunOnBoot.
      final adapter35 = _FakeForegroundTaskAdapter();
      final service35 = GopeedAndroidForegroundService(
        adapter: adapter35,
        capabilities: const PlatformCapabilities.forEnvironment(
          isWeb: false,
          operatingSystem: 'android',
        ),
        readAndroidSdkInt: () async => 35,
      );
      await service35.initialize();
      expect(adapter35.taskOptions?.autoRunOnBoot, isFalse);

      // Tizen is a no-op.
      final tizenAdapter = _FakeForegroundTaskAdapter();
      final tizenService = GopeedAndroidForegroundService(
        adapter: tizenAdapter,
        capabilities: const PlatformCapabilities.forEnvironment(
          isWeb: false,
          operatingSystem: 'tizen',
        ),
      );
      await tizenService.update(activeCount: 3);
      expect(tizenAdapter.startCount, 0);
    });

    test('foreground service skips identical displayed notification text', () async {
      var now = DateTime.utc(2026, 12, 29);
      final adapter = _FakeForegroundTaskAdapter();
      final service = GopeedAndroidForegroundService(
        adapter: adapter,
        capabilities: const PlatformCapabilities.forEnvironment(
          isWeb: false,
          operatingSystem: 'android',
        ),
        readAndroidSdkInt: () async => 34,
        now: () => now,
      );

      // Hidden speed: identical text, well beyond the old time throttle.
      await service.update(activeCount: 2);
      for (var i = 0; i < 10; i++) {
        now = now.add(const Duration(seconds: 1));
        await service.update(activeCount: 2);
      }
      expect(adapter.updateCount, 0);
      expect(adapter.runningChecks, 11);
      expect(adapter.lastText, 'Downloading 2 downloads');

      // Displayed speed changes once, then rounded speed remains identical.
      await service.update(activeCount: 2, bytesPerSec: 2048);
      expect(adapter.updateCount, 1);
      expect(adapter.lastText, 'Downloading 2 downloads • 2 KB/s');
      now = now.add(const Duration(seconds: 1));
      await service.update(activeCount: 2, bytesPerSec: 2050);
      expect(adapter.updateCount, 1);

      // A new speed updates once the old throttle expires. A count change
      // immediately after that still bypasses the throttle.
      await service.update(activeCount: 2, bytesPerSec: 4096);
      expect(adapter.updateCount, 2);
      await service.update(activeCount: 1, bytesPerSec: 4096);
      expect(adapter.updateCount, 3);
      expect(adapter.lastText, 'Downloading 1 download • 4 KB/s');

      // Even identical text must not obscure loss of the native service.
      adapter.running = false;
      await service.update(activeCount: 1, bytesPerSec: 4096);
      expect(adapter.startCount, 2);
      expect(adapter.running, isTrue);

      await service.stop();
      expect(adapter.stopCount, 1);
      expect(adapter.running, isFalse);
      await service.update(activeCount: 1, bytesPerSec: 4096);
      expect(adapter.startCount, 3);
      expect(adapter.running, isTrue);
    });

    test('unsuccessful foreground notification updates remain retryable', () async {
      var now = DateTime.utc(2026, 12, 29);
      final adapter = _FakeForegroundTaskAdapter();
      final service = GopeedAndroidForegroundService(
        adapter: adapter,
        capabilities: const PlatformCapabilities.forEnvironment(
          isWeb: false,
          operatingSystem: 'android',
        ),
        readAndroidSdkInt: () async => 34,
        now: () => now,
      );

      await service.update(activeCount: 1);
      now = now.add(const Duration(seconds: 1));
      adapter.failNextUpdate = true;
      await service.update(activeCount: 1, bytesPerSec: 2048);
      expect(adapter.updateCount, 1);
      expect(adapter.lastText, 'Downloading 1 download');

      // The failed text was not published; retry it on the next eligible
      // sample (rather than assuming it is already on screen).
      now = now.add(const Duration(seconds: 1));
      await service.update(activeCount: 1, bytesPerSec: 2048);
      expect(adapter.updateCount, 2);
      expect(adapter.lastText, 'Downloading 1 download • 2 KB/s');

      now = now.add(const Duration(seconds: 1));
      await service.update(activeCount: 1, bytesPerSec: 2050);
      expect(adapter.updateCount, 2);
    });

    test('resolveLibgopeedLibraryPath honors override and platform fallbacks', () {
      expect(
        resolveLibgopeedLibraryPath(overridePath: '/custom/libgopeed.so'),
        '/custom/libgopeed.so',
      );
      expect(
        resolveLibgopeedLibraryPath(
          operatingSystem: 'linux',
          executablePath: '/nonexistent/app',
        ),
        'libgopeed.so',
      );
      expect(
        resolveLibgopeedLibraryPath(
          operatingSystem: 'macos',
          executablePath: '/nonexistent/App.app/Contents/MacOS/App',
        ),
        'libgopeed.dylib',
      );
      expect(
        resolveLibgopeedLibraryPath(
          operatingSystem: 'windows',
          executablePath: r'C:\nonexistent\app.exe',
        ),
        'libgopeed.dll',
      );
    });
  });
}
