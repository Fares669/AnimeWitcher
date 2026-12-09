import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

/// Required parameters to decode an image region
final class DecodeParams {
  final String filePath;
  final int left;
  final int top;
  final int right;
  final int bottom;
  final int sampleSize;
  final bool cropBorders;

  DecodeParams({
    required this.filePath,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.sampleSize,
    this.cropBorders = false,
  });

  int get pixelWidth => (right - left) ~/ sampleSize;
  int get pixelHeight => (bottom - top) ~/ sampleSize;
  int get pixelBytes => pixelWidth * pixelHeight * 4;
}

/// Owns the native output pixels and their admission budget. Consumers must
/// dispose unused pixels, or hand the result to [consumeImage].
class DecodeResult {
  DecodeResult({this.error, this.width = 0, this.height = 0})
    : _pixelWidth = 0,
      _pixelHeight = 0;

  DecodeResult._pixels(
    this._pointerAddress,
    this._releaseBudget,
    this._pixelWidth,
    this._pixelHeight, {
    required this.width,
    required this.height,
  }) : error = null;

  int? _pointerAddress;
  final int _pixelWidth;
  final int _pixelHeight;
  VoidCallback? _releaseBudget;
  bool _converting = false;
  int? get pointerAddress => _pointerAddress;
  final int width;
  final int height;
  final String? error;

  void _freeNativePixels() {
    final address = _pointerAddress;
    _pointerAddress = null;
    if (address != null) calloc.free(Pointer<Uint8>.fromAddress(address));
  }

  void _finish() {
    _freeNativePixels();
    final releaseBudget = _releaseBudget;
    _releaseBudget = null;
    releaseBudget?.call();
  }

  /// Dispose unused pixels. Once conversion begins, it owns all disposal.
  void dispose() {
    if (!_converting) _finish();
  }

  /// Transfers the pixels into an engine image. Free the isolate's buffer
  /// as soon as the engine has copied it, but hold its budget through upload.
  Future<ui.Image> consumeImage() async {
    final width = _pixelWidth;
    final height = _pixelHeight;
    final address = _pointerAddress;
    if (_converting || address == null) {
      throw StateError('Tile pixels are no longer available');
    }
    _converting = true;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(
        Pointer<Uint8>.fromAddress(address).asTypedList(width * height * 4),
      );
      _freeNativePixels();
      descriptor = ui.ImageDescriptor.raw(
        buffer,
        width: width,
        height: height,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      codec = await descriptor.instantiateCodec();
      return (await codec.getNextFrame()).image;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
      _finish();
    }
  }
}

/// FFI interop interface with the native C++ library.
/// Manages loading the dynamic library and asynchronous execution
/// of decoding tasks in background Isolates.
class FfiImageDecoder {
  FfiImageDecoder()
    : _tileBudget = _defaultTileBudget,
      _nativeCacheBudget = _defaultNativeCacheBudget;

  @visibleForTesting
  FfiImageDecoder.withTileBudget(
    this._tileBudget, {
    int nativeCacheBudget = _defaultNativeCacheBudget,
  }) : _nativeCacheBudget = nativeCacheBudget,
       assert(_tileBudget > 0),
       assert(nativeCacheBudget > 0);

  static DynamicLibrary? _dylib;

  bool _isRunning = false;
  Future<void>? _startFuture;
  Isolate? _cIsolate;
  _NativeReplyInbox? _replyInbox;
  SendPort? _sendPort;

  final List<_DecodeJob> _queue = [];
  _DecodeJob? _lastQueuedDimensions;
  // Keep ordinary pages pipelined, but a 4096×4096 tile alone can occupy
  // 64 MiB. Bound the total staging pixels even after the isolate replies.
  static const int _maxConcurrent = 3;
  static const int _defaultTileBudget = 48 * 1024 * 1024;
  static const int _defaultNativeCacheBudget = 64 * 1024 * 1024;
  final int _tileBudget;
  final int _nativeCacheBudget;
  int _activeJobs = 0;
  int _reservedTileBytes = 0;
  int _workerGeneration = 0;

  @visibleForTesting
  int get debugReservedTileBytes => _reservedTileBytes;

  @visibleForTesting
  int get debugQueuedDimensions =>
      _queue.where((job) => job.action == 'getDimensions').length;
  int _renderers = 0;
  bool _trimWhenIdle = false;
  bool _nativeCacheMayBeDirty = false;

  /// Retain decoded native contexts while an image view is mounted.
  /// Contexts can contain a full RGBA image even though Flutter draws tiles.
  VoidCallback retainRenderer() {
    _renderers++;
    _trimWhenIdle = false;
    var released = false;
    return () {
      if (released) return;
      released = true;
      _renderers--;
      if (_renderers != 0) return;
      _trimWhenIdle = true;
      // Let widgets replacing each other in the same frame retain the cache.
      scheduleMicrotask(_trimIdleNativeCache);
    };
  }

  void _trimIdleNativeCache() {
    final port = _sendPort;
    if (port == null ||
        !_trimWhenIdle ||
        !_nativeCacheMayBeDirty ||
        _renderers != 0 ||
        _activeJobs != 0 ||
        _queue.isNotEmpty) {
      return;
    }
    _nativeCacheMayBeDirty = false;
    port.send('clearCache');
  }

  @visibleForTesting
  Future<int> debugNativeCacheEntryCount() async {
    final port = _sendPort;
    if (port == null) return 0;
    final response = ReceivePort();
    try {
      port.send(response.sendPort);
      return await response.first as int;
    } finally {
      response.close();
    }
  }

  @visibleForTesting
  Future<int> debugNativeCacheRetainedBufferBytes() async {
    final port = _sendPort;
    if (port == null) return 0;
    final response = ReceivePort();
    try {
      port.send(('retainedBufferBytes', response.sendPort));
      return await response.first as int;
    } finally {
      response.close();
    }
  }

  void cancel(Object token) {
    _queue.removeWhere((job) {
      if (job.action == 'getDimensions') {
        final remove = job.cancelDimensionReaders(token);
        if (remove && identical(_lastQueuedDimensions, job)) {
          _lastQueuedDimensions = null;
        }
        return remove;
      }
      if (job.cancelToken != token) return false;
      if (!job.completer.isCompleted) {
        job.completer.complete(DecodeResult(error: 'Cancelled'));
      }
      return true;
    });
  }

  /// Cancel many retired tiles in one pass. Regions do not own any of
  /// the shared per-reader dimension completers.
  void cancelRegionJobs(Set<Object> tokens) {
    if (tokens.isEmpty) return;
    _queue.removeWhere((job) {
      if (job.action == 'getDimensions' || !tokens.contains(job.cancelToken)) {
        return false;
      }
      if (!job.completer.isCompleted) {
        job.completer.complete(DecodeResult(error: 'Cancelled'));
      }
      return true;
    });
  }

  Future<void> start() {
    if (_isRunning) return Future.value();
    final pending = _startFuture;
    if (pending != null) return pending;
    final start = _doStart();
    _startFuture = start;
    unawaited(
      start.whenComplete(() {
        if (identical(_startFuture, start)) _startFuture = null;
      }),
    );
    return start;
  }

  Future<void> _doStart() async {
    final generation = _workerGeneration;
    try {
      final inbox = _NativeReplyInbox();
      _replyInbox = inbox;
      final worker = await Isolate.spawn(_cIsolateEntryPoint, (
        inbox.sendPort,
        _nativeCacheBudget,
      ));
      if (!identical(_replyInbox, inbox)) {
        worker.kill(priority: Isolate.immediate);
        inbox.close();
        return;
      }
      _cIsolate = worker;
      final port = await inbox.ready;
      if (!identical(_replyInbox, inbox)) return;
      if (port == null)
        throw StateError('Native decoder inbox closed at startup');
      _sendPort = port;
      _isRunning = true;
    } catch (e, stackTrace) {
      if (kDebugMode) {
        print('Error starting FFI isolate: $e');
        print(stackTrace);
      }
      if (generation == _workerGeneration) await stop();
    }
  }

  static DynamicLibrary get dylib {
    if (_dylib == null) {
      if (Platform.isAndroid) {
        _dylib = DynamicLibrary.open("libsubsampling_scale_image_view.so");
      } else if (Platform.isIOS || Platform.isMacOS) {
        try {
          _dylib = DynamicLibrary.open(
            "subsampling_scale_image_view.framework/subsampling_scale_image_view",
          );
        } catch (_) {
          _dylib = DynamicLibrary.process();
        }
      } else if (Platform.isWindows) {
        final exeDir = File(Platform.resolvedExecutable).parent.path;
        final candidates = [
          "$exeDir\\subsampling_scale_image_view.dll",
          "subsampling_scale_image_view.dll",
          "libsubsampling_scale_image_view.dll",
          "$exeDir\\libsubsampling_scale_image_view.dll",
          "${Directory.current.path}\\build\\native_assets\\windows\\subsampling_scale_image_view.dll",
          "$exeDir\\..\\..\\..\\native_assets\\windows\\subsampling_scale_image_view.dll",
        ];
        for (final path in candidates) {
          try {
            _dylib = DynamicLibrary.open(path);
            if (_dylib != null) break;
          } catch (_) {}
        }
        _dylib ??= DynamicLibrary.process();
      } else if (Platform.isLinux) {
        final exeDir = File(Platform.resolvedExecutable).parent.path;
        final candidates = [
          "$exeDir/lib/libsubsampling_scale_image_view.so",
          "$exeDir/libsubsampling_scale_image_view.so",
          "libsubsampling_scale_image_view.so",
          "${Directory.current.path}/build/native_assets/linux/libsubsampling_scale_image_view.so",
        ];
        for (final path in candidates) {
          try {
            _dylib = DynamicLibrary.open(path);
            if (_dylib != null) break;
          } catch (_) {}
        }
        _dylib ??= DynamicLibrary.process();
      } else {
        _dylib = DynamicLibrary.process();
      }
    }
    return _dylib!;
  }

  static final Pointer<Opaque> Function(
    Pointer<Utf8>,
    bool,
    Pointer<Int32>,
    Pointer<Int32>,
  )
  _initDecoder = dylib
      .lookupFunction<
        Pointer<Opaque> Function(
          Pointer<Utf8>,
          Bool,
          Pointer<Int32>,
          Pointer<Int32>,
        ),
        Pointer<Opaque> Function(
          Pointer<Utf8>,
          bool,
          Pointer<Int32>,
          Pointer<Int32>,
        )
      >('init_decoder');

  static final bool Function(
    Pointer<Opaque>,
    int,
    int,
    int,
    int,
    int,
    Pointer<Uint8>,
  )
  _decodeRegion = dylib
      .lookupFunction<
        Bool Function(
          Pointer<Opaque>,
          Int32,
          Int32,
          Int32,
          Int32,
          Int32,
          Pointer<Uint8>,
        ),
        bool Function(Pointer<Opaque>, int, int, int, int, int, Pointer<Uint8>)
      >('decode_region');

  static final void Function(Pointer<Opaque>) _freeDecoder = dylib
      .lookupFunction<
        Void Function(Pointer<Opaque>),
        void Function(Pointer<Opaque>)
      >('free_decoder');

  static final _retainedBufferBytes = _tryRetainedBufferBytes();

  // An older native library may be installed alongside a newer app.
  static int Function(Pointer<Opaque>)? _tryRetainedBufferBytes() {
    try {
      return dylib.lookupFunction<
        Size Function(Pointer<Opaque>),
        int Function(Pointer<Opaque>)
      >('decoder_retained_buffer_bytes');
    } on ArgumentError {
      return null;
    }
  }

  /// Decodes a specific region of the image asynchronously in a background Isolate.
  /// This prevents blocking the main UI thread during disk reads and decoding.
  static Future<void> _cIsolateEntryPoint((SendPort, int) options) async {
    final (mainSendPort, retainedBudget) = options;
    final receivePort = ReceivePort();
    mainSendPort.send(receivePort.sendPort);

    // LRU Cache using LinkedHashMap for O(1) access, insertion, and ordering.
    // Keys are inserted in access order; to evict, remove first entry.
    final Map<String, Pointer<Opaque>> cachedContexts = {};
    final Map<String, List<int>> cachedDimensions = {};
    // lruOrder tracks insertion order; LinkedHashMap isn't directly available in isolate
    // so we use a plain Map (Dart Maps maintain insertion order since Dart 2) as O(1) ordered set.
    final Map<String, bool> lruOrder = {};
    const int maxCacheSize = 5;

    final residentSizes = <String, int>{};
    final measuredAfterTile = <String>{};
    var residentBytes = 0;

    void evictOldest() {
      final oldestKey = lruOrder.keys.first;
      lruOrder.remove(oldestKey);
      final oldestCtx = cachedContexts.remove(oldestKey);
      cachedDimensions.remove(oldestKey);
      residentBytes -= residentSizes.remove(oldestKey) ?? 0;
      measuredAfterTile.remove(oldestKey);
      if (oldestCtx != null && oldestCtx.address != 0) _freeDecoder(oldestCtx);
    }

    void updateResidentSize(String key, Pointer<Opaque> context) {
      final size = _retainedBufferBytes?.call(context) ?? 0;
      residentBytes += size - (residentSizes[key] ?? 0);
      residentSizes[key] = size;
      // The current context is newest. One image above budget may remain
      // alone, so adjacent tile requests do not repeatedly decode that page.
      while (residentBytes > retainedBudget && cachedContexts.length > 1) {
        evictOldest();
      }
    }

    void clearCache() {
      for (final ctx in cachedContexts.values) {
        if (ctx.address != 0) {
          _freeDecoder(ctx);
        }
      }
      cachedContexts.clear();
      lruOrder.clear();
      cachedDimensions.clear();
      residentSizes.clear();
      measuredAfterTile.clear();
      residentBytes = 0;
    }

    receivePort.listen((message) async {
      if (message is _DecodeRequest) {
        void reply(_DecodeReply value) =>
            mainSendPort.send((message.replyId, value));
        final params = message.params;

        final key = "${params.filePath}_${params.cropBorders}";
        Pointer<Opaque> ctx = cachedContexts[key] ?? Pointer.fromAddress(0);
        int imgWidth = 0;
        int imgHeight = 0;

        if (ctx.address == 0) {
          // LRU Eviction: O(1) — remove first (oldest) entry from ordered map
          if (cachedContexts.length >= maxCacheSize) {
            evictOldest();
          }

          final Pointer<Utf8> pathPtr = params.filePath.toNativeUtf8();
          final Pointer<Int32> wPtr = calloc<Int32>();
          final Pointer<Int32> hPtr = calloc<Int32>();
          try {
            final Pointer<Opaque> newCtx = _initDecoder(
              pathPtr,
              params.cropBorders,
              wPtr,
              hPtr,
            );
            if (newCtx.address == 0) {
              reply(
                _DecodeReply(
                  error:
                      "Failed to initialize decoder for file: ${params.filePath}",
                ),
              );
              return;
            }
            ctx = newCtx;
            cachedContexts[key] = ctx;
            lruOrder[key] = true; // O(1) insertion at end
            imgWidth = wPtr.value;
            imgHeight = hPtr.value;
            cachedDimensions[key] = [imgWidth, imgHeight];
            updateResidentSize(key, ctx);
          } catch (e) {
            reply(_DecodeReply(error: "Error initializing FFI decoder: $e"));
            return;
          } finally {
            calloc.free(pathPtr);
            calloc.free(wPtr);
            calloc.free(hPtr);
          }
        } else {
          // Update LRU order: O(1) — remove and re-insert at end
          lruOrder.remove(key);
          lruOrder[key] = true;
          final dims = cachedDimensions[key]!;
          imgWidth = dims[0];
          imgHeight = dims[1];
        }

        if (message.dimensions) {
          reply(_DecodeReply(width: imgWidth, height: imgHeight));
          return;
        }

        // Calculates required size for destination pixel buffer (RGBA)
        final int rectWidth = params.right - params.left;
        final int rectHeight = params.bottom - params.top;
        final int destWidth = rectWidth ~/ params.sampleSize;
        final int destHeight = rectHeight ~/ params.sampleSize;
        final int bufferSize = destWidth * destHeight * 4;

        final Pointer<Uint8> rgbaBuffer = calloc<Uint8>(bufferSize);

        try {
          final bool success = _decodeRegion(
            ctx,
            params.left,
            params.top,
            params.right,
            params.bottom,
            params.sampleSize,
            rgbaBuffer,
          );

          // Android can replace its compressed metadata buffer with
          // pixels on the first tile. Update once its pixel path is ready.
          if (!measuredAfterTile.contains(key)) {
            updateResidentSize(key, ctx);
            if (success) measuredAfterTile.add(key);
          }

          if (!success) {
            calloc.free(rgbaBuffer);
            reply(const _DecodeReply(error: "Region decoding failed."));
            return;
          }

          reply(
            _DecodeReply(
              pointerAddress: rgbaBuffer.address,
              width: imgWidth,
              height: imgHeight,
            ),
          );
        } catch (e) {
          calloc.free(rgbaBuffer);
          reply(_DecodeReply(error: "FFI error: $e"));
        }
      } else if (message == 'clearCache' || message == 'dispose') {
        clearCache();
        if (message == 'dispose') {
          // Acknowledge on the same inbox, after all preceding job
          // replies, so their caller-owned pixels can be released.
          mainSendPort.send(const _NativeWorkerStopped());
          receivePort.close();
        }
      } else if (message case ('retainedBufferBytes', final SendPort reply)) {
        reply.send(residentBytes);
      } else if (message is SendPort) {
        message.send(cachedContexts.length);
      }
    });
  }

  Future<DecodeResult?> decodeRegionAsync(
    DecodeParams params, {
    Object? cancelToken,
  }) async {
    if (params.sampleSize <= 0 ||
        params.pixelWidth <= 0 ||
        params.pixelHeight <= 0) {
      return DecodeResult(error: 'Invalid tile size');
    }
    await start();
    if (_sendPort == null) {
      if (kDebugMode) {
        print('FfiImageDecoder isolate is not running');
      }
      return null;
    }

    final completer = Completer<DecodeResult?>();
    final job = _DecodeJob(
      params: params,
      completer: completer,
      cancelToken: cancelToken,
    );

    _lastQueuedDimensions = null;
    _queue.add(job);
    _processNext();

    return completer.future;
  }

  Future<List<int>?> getImageDimensionsAsync(
    String filePath, {
    bool cropBorders = false,
    Object? cancelToken,
  }) async {
    await start();
    if (_sendPort == null) {
      if (kDebugMode) {
        print('FfiImageDecoder isolate is not running');
      }
      return null;
    }

    final completer = Completer<List<int>?>();
    // Don't join an in-flight job: only a waiting request could still be
    // cancelled or otherwise expects queued-request semantics.
    final previous = _lastQueuedDimensions;
    if (previous != null &&
        previous.action == 'getDimensions' &&
        previous.params.filePath == filePath &&
        previous.params.cropBorders == cropBorders) {
      previous.addDimensionReader(cancelToken, completer);
      return completer.future;
    }
    final job = _DecodeJob(
      params: DecodeParams(
        filePath: filePath,
        left: 0,
        top: 0,
        right: 0,
        bottom: 0,
        sampleSize: 1,
        cropBorders: cropBorders,
      ),
      completer: completer,
      cancelToken: cancelToken,
      action: 'getDimensions',
    );

    _lastQueuedDimensions = job;
    _queue.add(job);
    _processNext();

    return completer.future;
  }

  void _processNext() {
    // Sort once before dispatching, not per iteration.
    // Priority: getDimensions first, then high sampleSize (base layer), LIFO within.
    if (_queue.length > 1) {
      _queue.sort((a, b) => b.priority.compareTo(a.priority));
    }

    while (_activeJobs < _maxConcurrent && _queue.isNotEmpty) {
      var next = _queue.length - 1;
      bool fits(int bytes) =>
          bytes == 0 ||
          _reservedTileBytes == 0 ||
          bytes <= _tileBudget - _reservedTileBytes;
      if (!fits(_queue[next].pixelBytes)) {
        // A single oversized tile may run alone. While waiting for its
        // budget, dimension-only requests can still reserve page layout.
        next = _queue.lastIndexWhere((job) => job.action == 'getDimensions');
        if (next < 0) break;
      }
      final job = _queue.removeAt(next);
      if (identical(_lastQueuedDimensions, job)) _lastQueuedDimensions = null;
      final bytes = job.pixelBytes;
      final generation = _workerGeneration;
      _reservedTileBytes += bytes;
      _activeJobs++;
      _nativeCacheMayBeDirty = true;

      final id = _replyInbox!.register((response) {
        final current = generation == _workerGeneration;
        if (current) _activeJobs--;
        var transferred = false;
        if (response is _DecodeReply && response.error == null) {
          if (job.action == 'getDimensions') {
            job.completeDimensionReaders(
              current ? [response.width, response.height] : null,
            );
          } else {
            final pointerAddress = response.pointerAddress;
            if (current && pointerAddress != null) {
              transferred = true;
              job.completer.complete(
                DecodeResult._pixels(
                  pointerAddress,
                  () {
                    if (generation != _workerGeneration) return;
                    _reservedTileBytes -= bytes;
                    _processNext();
                  },
                  job.params.pixelWidth,
                  job.params.pixelHeight,
                  width: response.width,
                  height: response.height,
                ),
              );
            } else {
              if (pointerAddress != null) {
                calloc.free(Pointer<Uint8>.fromAddress(pointerAddress));
              }
              job.completer.complete(null);
            }
          }
        } else if (response is _DecodeReply) {
          if (kDebugMode && current) {
            debugPrint('Image job failed: ${response.error}');
          }
          if (job.action == 'getDimensions') {
            job.completeDimensionReaders(null);
          } else if (!current) {
            job.completer.complete(null);
          } else {
            job.completer.complete(DecodeResult(error: response.error));
          }
        } else if (job.action == 'getDimensions') {
          job.completeDimensionReaders(null);
        } else {
          job.completer.complete(null);
        }

        if (!current) return;
        if (!transferred) _reservedTileBytes -= bytes;
        _processNext();
      });

      _sendPort!.send(
        _DecodeRequest(
          job.params,
          id,
          dimensions: job.action == 'getDimensions',
        ),
      );
    }
    _trimIdleNativeCache();
  }

  bool getImageDimensions(
    String filePath,
    List<int> outSize, {
    bool cropBorders = false,
  }) {
    final Pointer<Utf8> pathPtr = filePath.toNativeUtf8();
    final Pointer<Int32> wPtr = calloc<Int32>();
    final Pointer<Int32> hPtr = calloc<Int32>();

    try {
      final Pointer<Opaque> ctx = _initDecoder(
        pathPtr,
        cropBorders,
        wPtr,
        hPtr,
      );
      if (ctx.address == 0) return false;

      outSize[0] = wPtr.value;
      outSize[1] = hPtr.value;
      _freeDecoder(ctx);
      return true;
    } catch (_) {
      return false;
    } finally {
      calloc.free(pathPtr);
      calloc.free(wPtr);
      calloc.free(hPtr);
    }
  }

  Future<void> stop() async {
    final oldInbox = _replyInbox;
    final oldWorker = _cIsolate;
    final oldPort = _sendPort;
    _startFuture = null;
    _sendPort = null;
    _cIsolate = null;
    _replyInbox = null;
    _isRunning = false;
    _workerGeneration++;
    _activeJobs = 0;
    _reservedTileBytes = 0;
    _nativeCacheMayBeDirty = false;

    for (final job in _queue) {
      if (job.action == 'getDimensions') {
        job.completeDimensionReaders(null);
      } else if (!job.completer.isCompleted) {
        job.completer.complete(DecodeResult(error: 'Cancelled'));
      }
    }
    _queue.clear();
    _lastQueuedDimensions = null;

    if (oldInbox == null) return;
    if (oldPort != null) {
      try {
        oldPort.send('dispose');
        await oldInbox.closed.timeout(const Duration(seconds: 3));
        return;
      } catch (_) {
        // A stalled native worker must not block shutdown indefinitely.
      }
    }
    oldWorker?.kill(priority: Isolate.immediate);
    oldInbox.close();
  }
}

final class _DecodeRequest {
  const _DecodeRequest(this.params, this.replyId, {required this.dimensions});

  final DecodeParams params;
  final int replyId;
  final bool dimensions;
}

final class _NativeWorkerStopped {
  const _NativeWorkerStopped();
}

final class _NativeReplyInbox {
  _NativeReplyInbox() {
    _port.listen((message) {
      if (message is SendPort) {
        _ready.complete(message);
      } else if (message case (final int id, final _DecodeReply reply)) {
        final complete = _receivers.remove(id);
        if (complete != null) {
          complete(reply);
        } else if (reply.pointerAddress case final int address) {
          calloc.free(Pointer<Uint8>.fromAddress(address));
        }
      } else if (message is _NativeWorkerStopped) {
        close();
      }
    });
  }

  final _port = ReceivePort();
  final _ready = Completer<SendPort?>();
  final _closed = Completer<void>();
  final _receivers = <int, void Function(_DecodeReply?)>{};
  var _nextId = 0;

  SendPort get sendPort => _port.sendPort;
  Future<SendPort?> get ready => _ready.future;
  Future<void> get closed => _closed.future;

  int register(void Function(_DecodeReply?) complete) {
    final id = _nextId++;
    _receivers[id] = complete;
    return id;
  }

  void close() {
    if (_closed.isCompleted) return;
    _port.close();
    if (!_ready.isCompleted) _ready.complete(null);
    for (final complete in _receivers.values) {
      complete(null);
    }
    _receivers.clear();
    _closed.complete();
  }
}

// Only these same-code isolates consume the reply. A typed payload
// avoids building and probing a string-keyed map for every decoded tile.
final class _DecodeReply {
  const _DecodeReply({
    this.width = 0,
    this.height = 0,
    this.pointerAddress,
    this.error,
  });

  final int width;
  final int height;
  final int? pointerAddress;
  final String? error;
}

class _DecodeJob {
  final DecodeParams params;
  final Completer<dynamic> completer;
  final Object? cancelToken;
  final String? action;
  final int priority;
  List<({Object? token, Completer<List<int>?> result})>? _moreDimensionReaders;

  void addDimensionReader(Object? token, Completer<List<int>?> result) {
    (_moreDimensionReaders ??= []).add((token: token, result: result));
  }

  /// Cancelling a queued reader must not cancel anyone else's dimensions.
  bool cancelDimensionReaders(Object token) {
    if (cancelToken == token && !completer.isCompleted) {
      completer.complete(null);
    }
    final others = _moreDimensionReaders;
    others?.removeWhere((reader) {
      if (reader.token != token) return false;
      reader.result.complete(null);
      return true;
    });
    return completer.isCompleted && (others == null || others.isEmpty);
  }

  void completeDimensionReaders(List<int>? size) {
    if (!completer.isCompleted) completer.complete(size);
    final others = _moreDimensionReaders;
    if (others == null) return;
    _moreDimensionReaders = null;
    // The old requests returned independently mutable dimension lists.
    for (final reader in others) {
      reader.result.complete(size == null ? null : List<int>.of(size));
    }
  }

  late final int pixelBytes = action == 'getDimensions' ? 0 : params.pixelBytes;

  _DecodeJob({
    required this.params,
    required this.completer,
    this.cancelToken,
    this.action,
  }) : priority = action == 'getDimensions' ? 1000 : params.sampleSize;
}

final ffiImageDecoder = FfiImageDecoder();
