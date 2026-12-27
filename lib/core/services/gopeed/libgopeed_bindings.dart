import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:path/path.dart' as p;

/// Return value struct matching `struct Start_return` in `libgopeed.h`.
final class StartReturn extends ffi.Struct {
  @ffi.LongLong()
  external int r0;

  external ffi.Pointer<ffi.Char> r1;
}

/// C FFI bindings matching `github.com/GopeedLab/gopeed/bind/desktop`'s
/// `libgopeed.h` 1:1.
final class LibgopeedBindings {
  LibgopeedBindings(ffi.DynamicLibrary dynamicLibrary)
    : _lookup = dynamicLibrary.lookup;

  LibgopeedBindings.fromLookup(
    ffi.Pointer<T> Function<T extends ffi.NativeType>(String symbolName) lookup,
  ) : _lookup = lookup;

  final ffi.Pointer<T> Function<T extends ffi.NativeType>(String symbolName)
  _lookup;

  StartReturn start(ffi.Pointer<ffi.Char> cfg) => _start(cfg);

  late final _startPtr =
      _lookup<ffi.NativeFunction<StartReturn Function(ffi.Pointer<ffi.Char>)>>(
        'Start',
      );
  late final _start = _startPtr
      .asFunction<StartReturn Function(ffi.Pointer<ffi.Char>)>();

  void stop() => _stop();

  late final _stopPtr = _lookup<ffi.NativeFunction<ffi.Void Function()>>(
    'Stop',
  );
  late final _stop = _stopPtr.asFunction<void Function()>();

  ffi.Pointer<ffi.Char> getApiServerState() => _getApiServerState();

  late final _getApiServerStatePtr =
      _lookup<ffi.NativeFunction<ffi.Pointer<ffi.Char> Function()>>(
        'GetAPIServerState',
      );
  late final _getApiServerState = _getApiServerStatePtr
      .asFunction<ffi.Pointer<ffi.Char> Function()>();

  ffi.Pointer<ffi.Char> startApiServer() => _startApiServer();

  late final _startApiServerPtr =
      _lookup<ffi.NativeFunction<ffi.Pointer<ffi.Char> Function()>>(
        'StartAPIServer',
      );
  late final _startApiServer = _startApiServerPtr
      .asFunction<ffi.Pointer<ffi.Char> Function()>();

  ffi.Pointer<ffi.Char> stopApiServer() => _stopApiServer();

  late final _stopApiServerPtr =
      _lookup<ffi.NativeFunction<ffi.Pointer<ffi.Char> Function()>>(
        'StopAPIServer',
      );
  late final _stopApiServer = _stopApiServerPtr
      .asFunction<ffi.Pointer<ffi.Char> Function()>();

  ffi.Pointer<ffi.Char> restartApiServer() => _restartApiServer();

  late final _restartApiServerPtr =
      _lookup<ffi.NativeFunction<ffi.Pointer<ffi.Char> Function()>>(
        'RestartAPIServer',
      );
  late final _restartApiServer = _restartApiServerPtr
      .asFunction<ffi.Pointer<ffi.Char> Function()>();

  void invokeAsync(
    ffi.Pointer<ffi.Char> method,
    ffi.Pointer<ffi.Char> path,
    ffi.Pointer<ffi.Char> query,
    ffi.Pointer<ffi.Char> body,
    int requestID,
    int callback,
  ) => _invokeAsync(method, path, query, body, requestID, callback);

  late final _invokeAsyncPtr =
      _lookup<
        ffi.NativeFunction<
          ffi.Void Function(
            ffi.Pointer<ffi.Char>,
            ffi.Pointer<ffi.Char>,
            ffi.Pointer<ffi.Char>,
            ffi.Pointer<ffi.Char>,
            ffi.UnsignedLongLong,
            ffi.UintPtr,
          )
        >
      >('InvokeAsync');
  late final _invokeAsync = _invokeAsyncPtr
      .asFunction<
        void Function(
          ffi.Pointer<ffi.Char>,
          ffi.Pointer<ffi.Char>,
          ffi.Pointer<ffi.Char>,
          ffi.Pointer<ffi.Char>,
          int,
          int,
        )
      >();

  void subscribeTaskEvents(int mask, int callback) =>
      _subscribeTaskEvents(mask, callback);

  late final _subscribeTaskEventsPtr =
      _lookup<
        ffi.NativeFunction<ffi.Void Function(ffi.UnsignedLongLong, ffi.UintPtr)>
      >('SubscribeTaskEvents');
  late final _subscribeTaskEvents = _subscribeTaskEventsPtr
      .asFunction<void Function(int, int)>();

  void freeCString(ffi.Pointer<ffi.Char> value) => _freeCString(value);

  late final _freeCStringPtr =
      _lookup<ffi.NativeFunction<ffi.Void Function(ffi.Pointer<ffi.Char>)>>(
        'FreeCString',
      );
  late final _freeCString = _freeCStringPtr
      .asFunction<void Function(ffi.Pointer<ffi.Char>)>();
}

/// Resolves the desktop `libgopeed` shared library path across Windows, macOS,
/// and Linux, preferring an explicit [overridePath] when provided.
String resolveLibgopeedLibraryPath({
  String? overridePath,
  String? operatingSystem,
  String? executablePath,
}) {
  final explicit = overridePath?.trim();
  if (explicit != null && explicit.isNotEmpty) {
    return explicit;
  }
  final os = (operatingSystem ?? Platform.operatingSystem).toLowerCase();
  final exeDir = p.dirname(executablePath ?? Platform.resolvedExecutable);

  final (List<String> candidates, String fallback) = switch (os) {
    'windows' => (<String>[p.join(exeDir, 'libgopeed.dll')], 'libgopeed.dll'),
    'macos' => (
      <String>[
        p.normalize(p.join(exeDir, '..', 'Frameworks', 'libgopeed.dylib')),
        p.join(exeDir, 'libgopeed.dylib'),
      ],
      'libgopeed.dylib',
    ),
    'linux' => (
      <String>[
        p.join(exeDir, 'lib', 'libgopeed.so'),
        p.join(exeDir, 'libgopeed.so'),
      ],
      'libgopeed.so',
    ),
    _ => throw UnsupportedError('Desktop libgopeed FFI is unavailable on $os'),
  };

  for (final candidate in candidates) {
    if (File(candidate).existsSync()) {
      return candidate;
    }
  }
  return fallback;
}
