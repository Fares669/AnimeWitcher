import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import 'http_defaults.dart';

const String kStaleConnectionRetriedExtra = 'staleConnectionRetried';

/// Socket / connection failures left over after the radio comes back.
///
/// Dart's [HttpClient] keeps idle sockets. After airplane mode or a Wi-Fi
/// drop those sockets look alive until the next write, so Retry fails
/// immediately and the catalog stays on the offline screen.
bool isStaleNetworkError(DioException error) {
  switch (error.type) {
    case DioExceptionType.cancel:
      return false;
    case DioExceptionType.connectionError:
    case DioExceptionType.connectionTimeout:
      return true;
    case DioExceptionType.unknown:
      final inner = error.error;
      return inner is SocketException || inner is HttpException;
    default:
      return false;
  }
}

/// [HttpClient] adapter that keeps active requests alive during automatic
/// recovery, but still supports an explicit reconnect of the whole pool.
class ResettableIoHttpClientAdapter implements HttpClientAdapter {
  ResettableIoHttpClientAdapter() {
    _inner = _createInner();
  }

  static const _normalIdleTimeout = Duration(seconds: 10);
  late IOHttpClientAdapter _inner;
  HttpClient? _client;
  final _requestGeneration = Expando<int>();
  int _generation = 0;
  Future<void>? _idleSweep;

  IOHttpClientAdapter _createInner() {
    return IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.idleTimeout = _normalIdleTimeout;
        // Keep Dart range-recovery on the same 16-connection ceiling as the
        // native slow-start manager. This is a ceiling, not an eager fan-out.
        client.maxConnectionsPerHost = 16;
        _client = client;
        return client;
      },
    );
  }

  void reset() {
    close(force: true);
    _inner = _createInner();
  }

  Future<void>? _refreshIdleAfterTransient(RequestOptions options) {
    final pending = _idleSweep;
    if (pending != null) return pending;
    final failedGeneration = _requestGeneration[options];
    if (failedGeneration != null && failedGeneration != _generation) {
      // A late error on an in-flight request shouldn't disrupt the sockets
      // now serving its siblings' successful retries.
      return null;
    }
    final client = _client;
    if (client == null) return null;

    _generation++;
    // The SDK re-arms existing idle sockets when idleTimeout is assigned.
    // Let their zero-delay timers run before admitting fresh requests. The
    // same pool and connection ceiling keep connecting and active requests
    // untouched; no separate generation of sockets needs to be retained.
    client.idleTimeout = Duration.zero;
    late final Future<void> sweep;
    sweep = Future<void>.delayed(Duration.zero, () {
      // An explicit reset/close might have invalidated this sweep meanwhile.
      if (!identical(_idleSweep, sweep)) return;
      _idleSweep = null;
      client.idleTimeout = _normalIdleTimeout;
    });
    return _idleSweep = sweep;
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    if (_idleSweep != null) {
      return _fetchAfterSweep(options, requestStream, cancelFuture);
    }
    return _fetchCurrent(options, requestStream, cancelFuture);
  }

  Future<ResponseBody> _fetchAfterSweep(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    for (var sweep = _idleSweep; sweep != null; sweep = _idleSweep) {
      await sweep;
    }
    final cancellation = options.cancelToken?.cancelError;
    if (cancellation != null) throw cancellation;
    return _fetchCurrent(options, requestStream, cancelFuture);
  }

  Future<ResponseBody> _fetchCurrent(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    _requestGeneration[options] = _generation;
    return _inner.fetch(options, requestStream, cancelFuture);
  }

  @override
  void close({bool force = false}) {
    _generation++;
    _idleSweep = null;
    _client = null;
    _inner.close(force: force);
  }
}

void resetStaleHttpClient(Dio dio) {
  final adapter = dio.httpClientAdapter;
  if (adapter is ResettableIoHttpClientAdapter) {
    adapter.reset();
  }
}

/// Retries a request once after releasing idle sockets from the stale pool.
class StaleConnectionRetryInterceptor extends Interceptor {
  StaleConnectionRetryInterceptor(this._dio);

  final Dio _dio;

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    if (err.requestOptions.extra[kStaleConnectionRetriedExtra] == true ||
        !isStaleNetworkError(err)) {
      handler.next(err);
      return;
    }
    err.requestOptions.extra[kStaleConnectionRetriedExtra] = true;
    try {
      final adapter = _dio.httpClientAdapter;
      if (adapter is ResettableIoHttpClientAdapter) {
        final sweep = adapter._refreshIdleAfterTransient(err.requestOptions);
        if (sweep != null) await sweep;
      }
      final response = await _dio.fetch<dynamic>(err.requestOptions);
      handler.resolve(response);
    } on DioException catch (retryError) {
      handler.next(retryError);
    }
  }
}

Dio createAnimeWitcherDio({
  Duration connectTimeout = const Duration(seconds: 15),
  Duration receiveTimeout = const Duration(seconds: 15),
  HttpClientAdapter? httpClientAdapter,
}) {
  final dio = Dio(
    BaseOptions(
      connectTimeout: connectTimeout,
      receiveTimeout: receiveTimeout,
      headers: const {'User-Agent': kDefaultBrowserUserAgent},
    ),
  );
  dio.httpClientAdapter = httpClientAdapter ?? ResettableIoHttpClientAdapter();
  dio.interceptors.add(StaleConnectionRetryInterceptor(dio));
  return dio;
}
