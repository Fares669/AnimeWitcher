import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'gopeed_models.dart';
import 'libgopeed_bindings.dart';

typedef _InvokeResultNative =
    Void Function(Uint64 requestID, Int32 success, Pointer<Char> payload);
typedef _TaskEventNative = Void Function(Pointer<Char> payload);

/// Desktop `libgopeed` transport running C FFI calls inside a dedicated Dart
/// [Isolate] with `NativeCallable.listener` callbacks for `InvokeAsync` and
/// `SubscribeTaskEvents`.
final class LibgopeedWorker implements GopeedTransport {
  LibgopeedWorker({this.libraryPath});

  /// Explicit shared-library path override (primarily for tests).
  final String? libraryPath;

  ReceivePort? _receivePort;
  ReceivePort? _errorPort;
  Isolate? _isolate;
  Completer<SendPort>? _sendPort;
  Future<void>? _spawnFuture;
  Future<void>? _stopFuture;
  final Map<int, Completer<Object?>> _pending = <int, Completer<Object?>>{};
  final StreamController<GopeedTaskEvent> _taskEvents =
      StreamController<GopeedTaskEvent>.broadcast();
  int _nextRequestId = 1;
  bool _stopping = false;
  bool _stopped = false;
  bool _started = false;

  @override
  Stream<GopeedTaskEvent> get taskEvents => _taskEvents.stream;

  Future<SendPort> _ensureIsolate() async {
    final existing = _sendPort;
    if (existing != null) return existing.future;

    final receivePort = ReceivePort();
    final errorPort = ReceivePort();
    final sendPortCompleter = Completer<SendPort>();
    _receivePort = receivePort;
    _errorPort = errorPort;
    _sendPort = sendPortCompleter;

    receivePort.listen(_handleWorkerMessage);
    errorPort.listen(_handleWorkerError);

    final resolvedPath = resolveLibgopeedLibraryPath(overridePath: libraryPath);
    final spawn = Isolate.spawn(
      _workerMain,
      <Object>[receivePort.sendPort, resolvedPath],
      onError: errorPort.sendPort,
    ).then((isolate) {
      _isolate = isolate;
    });
    _spawnFuture = spawn;
    await spawn;
    return sendPortCompleter.future;
  }

  @override
  Future<int> start(GopeedStartConfig config) async {
    final port = await _request<int>('start', <Object?>[
      jsonEncode(config.toJson()),
    ]);
    _started = true;
    return port;
  }

  @override
  Future<void> stop() => _stopFuture ??= _stop();

  Future<void> _stop() async {
    _stopping = true;
    final sendPortCompleter = _sendPort;
    if (sendPortCompleter != null) {
      try {
        if (_spawnFuture != null) {
          await _spawnFuture;
        }
        if (sendPortCompleter.isCompleted) {
          final sendPort = await sendPortCompleter.future;
          await _sendWithPort<Object?>(
            sendPort,
            'stop',
            <Object?>[_started],
            allowWhileStopping: true,
          );
        }
      } catch (_) {
        // Worker failed to spawn or already exited; proceed with cleanup.
      }
    }
    _stopped = true;
    _started = false;
    final stoppingError = StateError(
      'libgopeed worker stopped before the request completed',
    );
    for (final completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(stoppingError);
      }
    }
    _pending.clear();
    _receivePort?.close();
    _errorPort?.close();
    _receivePort = null;
    _errorPort = null;
    _isolate = null;
    if (!_taskEvents.isClosed) {
      await _taskEvents.close();
    }
  }

  @override
  Future<String> invoke(
    String method,
    String path, {
    String query = '',
    String body = '',
  }) {
    return _request<String>('invoke', <Object?>[method, path, query, body]);
  }

  @override
  Future<void> subscribeTaskEvents(Set<GopeedTaskEventType> events) async {
    await _request<Object?>('subscribeTaskEvents', <Object?>[events.mask]);
  }

  Future<GopeedApiServerOperationResult> _apiServer(String operation) async {
    final payload = await _request<String>('apiServer', <Object?>[operation]);
    return GopeedApiServerOperationResult.fromJson(
      jsonDecode(payload) as Map<String, dynamic>,
    );
  }

  @override
  Future<GopeedApiServerOperationResult> getApiServerState() =>
      _apiServer('get');

  @override
  Future<GopeedApiServerOperationResult> startApiServer() =>
      _apiServer('start');

  @override
  Future<GopeedApiServerOperationResult> stopApiServer() => _apiServer('stop');

  @override
  Future<GopeedApiServerOperationResult> restartApiServer() =>
      _apiServer('restart');

  Future<T> _request<T>(
    String type,
    List<Object?> arguments, {
    bool allowWhileStopping = false,
  }) async {
    if (_stopped || (_stopping && !allowWhileStopping)) {
      throw StateError('libgopeed worker is stopping');
    }
    final sendPort = await _ensureIsolate();
    return _sendWithPort<T>(
      sendPort,
      type,
      arguments,
      allowWhileStopping: allowWhileStopping,
    );
  }

  Future<T> _sendWithPort<T>(
    SendPort sendPort,
    String type,
    List<Object?> arguments, {
    bool allowWhileStopping = false,
  }) async {
    if (_stopped || (_stopping && !allowWhileStopping)) {
      throw StateError('libgopeed worker is stopping');
    }
    final requestID = _nextRequestId++;
    final completer = Completer<Object?>();
    _pending[requestID] = completer;
    sendPort.send(<Object?>[type, requestID, ...arguments]);
    return (await completer.future) as T;
  }

  void _handleWorkerMessage(dynamic message) {
    if (message is SendPort) {
      final sendPort = _sendPort;
      if (sendPort != null && !sendPort.isCompleted) {
        sendPort.complete(message);
      }
      return;
    }
    final response = message as List<dynamic>;
    switch (response[0] as String) {
      case 'response':
        final requestID = response[1] as int;
        final completer = _pending.remove(requestID);
        if (completer == null || completer.isCompleted) return;
        if (response[2] as bool) {
          completer.complete(response[3]);
        } else {
          completer.completeError(StateError(response[3] as String));
        }
      case 'taskEvent':
        if (_taskEvents.isClosed) return;
        final payload = response[1];
        final event = payload is GopeedTaskEvent
            ? payload
            : GopeedTaskEvent.tryFromJson(
                (payload as Map<Object?, Object?>).cast<String, dynamic>(),
              );
        if (event != null) {
          _taskEvents.add(event);
        }
    }
  }

  void _handleWorkerError(dynamic message) {
    final parts = message is List<dynamic> ? message : <dynamic>[message];
    final error = StateError(parts.map((part) => part.toString()).join('\n'));
    final sendPort = _sendPort;
    if (sendPort != null && !sendPort.isCompleted) {
      sendPort.completeError(error);
    }
    for (final completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(error);
      }
    }
    _pending.clear();
    if (!_taskEvents.isClosed) {
      _taskEvents.addError(error);
    }
  }

  static void _workerMain(List<Object> args) {
    final mainSendPort = args[0] as SendPort;
    final libraryPath = args[1] as String;
    final requests = ReceivePort();
    final bindings = LibgopeedBindings(DynamicLibrary.open(libraryPath));

    late final NativeCallable<_InvokeResultNative> invokeResultCallback;
    late final NativeCallable<_TaskEventNative> taskEventCallback;

    invokeResultCallback = NativeCallable<_InvokeResultNative>.listener((
      int requestID,
      int success,
      Pointer<Char> payload,
    ) {
      if (payload == nullptr) {
        mainSendPort.send(<Object?>[
          'response',
          requestID,
          false,
          'Gopeed InvokeAsync returned a null response',
        ]);
        return;
      }
      try {
        final result = payload.cast<Utf8>().toDartString();
        mainSendPort.send(<Object?>[
          'response',
          requestID,
          success != 0,
          result,
        ]);
      } catch (error) {
        mainSendPort.send(<Object?>[
          'response',
          requestID,
          false,
          error.toString(),
        ]);
      } finally {
        bindings.freeCString(payload);
      }
    });

    taskEventCallback = NativeCallable<_TaskEventNative>.listener((
      Pointer<Char> payload,
    ) {
      if (payload == nullptr) return;
      try {
        final decoded = jsonDecode(payload.cast<Utf8>().toDartString());
        if (decoded is Map) {
          final fields = decoded.cast<String, dynamic>();
          // Isolate.spawn shares the code with the receiving isolate. Send
          // the fixed scalar event instead of copying the whole JSON map
          // and projecting it again on the UI isolate.
          final GopeedTaskEvent? event;
          try {
            event = GopeedTaskEvent.tryFromJson(fields);
          } catch (_) {
            // Retain the original receiver-side exception behavior for a
            // malformed map, without penalizing valid progress events.
            mainSendPort.send(<Object?>['taskEvent', fields]);
            return;
          }
          if (event != null) {
            mainSendPort.send(<Object?>['taskEvent', event]);
          }
        }
      } catch (_) {
        // Ignore malformed event payloads rather than crashing the isolate.
      } finally {
        bindings.freeCString(payload);
      }
    });

    mainSendPort.send(requests.sendPort);
    requests.listen((dynamic message) {
      final request = message as List<dynamic>;
      final type = request[0] as String;
      final requestID = request[1] as int;
      if (type == 'invoke') {
        try {
          _invokeAsync(
            bindings,
            invokeResultCallback.nativeFunction.address,
            requestID,
            request[2] as String,
            request[3] as String,
            request[4] as String,
            request[5] as String,
          );
        } catch (error) {
          mainSendPort.send(<Object?>[
            'response',
            requestID,
            false,
            error.toString(),
          ]);
        }
        return;
      }

      try {
        final response = switch (type) {
          'start' => _startNative(bindings, request[2] as String),
          'stop' => _stopNative(bindings, wasStarted: request[2] as bool),
          'apiServer' => _apiServerNative(bindings, request[2] as String),
          'subscribeTaskEvents' => _subscribeTaskEventsNative(
            bindings,
            taskEventCallback.nativeFunction.address,
            request[2] as int,
          ),
          _ => throw StateError('Unknown libgopeed worker request: $type'),
        };
        mainSendPort.send(<Object?>['response', requestID, true, response]);
        if (type == 'stop') {
          invokeResultCallback.close();
          taskEventCallback.close();
          requests.close();
        }
      } catch (error) {
        mainSendPort.send(<Object?>[
          'response',
          requestID,
          false,
          error.toString(),
        ]);
      }
    });
  }

  static int _startNative(LibgopeedBindings bindings, String config) {
    final configPtr = config.toNativeUtf8();
    try {
      final result = bindings.start(configPtr.cast());
      if (result.r1 != nullptr) {
        try {
          throw StateError(result.r1.cast<Utf8>().toDartString());
        } finally {
          bindings.freeCString(result.r1);
        }
      }
      return result.r0;
    } finally {
      malloc.free(configPtr);
    }
  }

  static Object? _stopNative(
    LibgopeedBindings bindings, {
    required bool wasStarted,
  }) {
    if (wasStarted) {
      bindings.subscribeTaskEvents(0, 0);
      bindings.stop();
    }
    return null;
  }

  static Object? _subscribeTaskEventsNative(
    LibgopeedBindings bindings,
    int callback,
    int mask,
  ) {
    bindings.subscribeTaskEvents(mask, mask == 0 ? 0 : callback);
    return null;
  }

  static String _apiServerNative(LibgopeedBindings bindings, String operation) {
    final resultPtr = switch (operation) {
      'get' => bindings.getApiServerState(),
      'start' => bindings.startApiServer(),
      'stop' => bindings.stopApiServer(),
      'restart' => bindings.restartApiServer(),
      _ => throw StateError('Unknown API server operation: $operation'),
    };
    if (resultPtr == nullptr) {
      throw StateError('Gopeed API server operation returned a null response');
    }
    try {
      return resultPtr.cast<Utf8>().toDartString();
    } finally {
      bindings.freeCString(resultPtr);
    }
  }

  static void _invokeAsync(
    LibgopeedBindings bindings,
    int callback,
    int requestID,
    String method,
    String path,
    String query,
    String body,
  ) {
    final methodPtr = method.toNativeUtf8();
    final pathPtr = path.toNativeUtf8();
    final queryPtr = query.toNativeUtf8();
    final bodyPtr = body.toNativeUtf8();
    try {
      bindings.invokeAsync(
        methodPtr.cast(),
        pathPtr.cast(),
        queryPtr.cast(),
        bodyPtr.cast(),
        requestID,
        callback,
      );
    } finally {
      malloc.free(methodPtr);
      malloc.free(pathPtr);
      malloc.free(queryPtr);
      malloc.free(bodyPtr);
    }
  }

  /// Exposed only for diagnostics; never used to force-kill mid-CGo call.
  Isolate? get isolate => _isolate;
}
