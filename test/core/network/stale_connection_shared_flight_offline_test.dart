import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/network/stale_connection_retry.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

const _protected = bool.fromEnvironment('AW_STALE_RETRY_PROTECTED');
const _bytesPerBody = 72 * 1024;
const _prefix = 16 * 1024;
const _barrier = Duration(seconds: 5);
final _body = Uint8List.fromList(
  List<int>.generate(_bytesPerBody, (index) => (index * 13 + 251) & 255),
);

void _complete(Completer<void> barrier) {
  if (!barrier.isCompleted) barrier.complete();
}

Options _options([ResponseType type = ResponseType.bytes]) =>
    Options(responseType: type);

typedef _Outcome = ({List<int> bytes, Object? error});
typedef _Serve = Future<void> Function(
  _Loopback origin,
  HttpRequest request,
  int attempt,
);

Future<_Outcome> _readBytes(Future<Response<List<int>>> request) async {
  try {
    return (bytes: (await request).data!, error: null);
  } catch (error) {
    return (bytes: const <int>[], error: error);
  }
}

Future<_Outcome> _readStream(
  Future<Response<ResponseBody>> request,
  Completer<void> observedPrefix,
) async {
  final bytes = BytesBuilder(copy: false);
  try {
    final body = (await request).data!;
    await for (final chunk in body.stream) {
      bytes.add(chunk);
      if (bytes.length >= _prefix) _complete(observedPrefix);
    }
    return (bytes: bytes.takeBytes(), error: null);
  } catch (error) {
    return (bytes: bytes.takeBytes(), error: error);
  }
}

final class _PeerSocket {
  _PeerSocket(this.socket);
  final Socket socket;
  final remotelyClosed = Completer<void>();
  late final StreamSubscription<List<int>> subscription;
  bool serverInitiated = false;
}

/// Actual standard Dart HTTP service, never reaches beyond localhost. Socket
/// observation is only for the test's own detached connections, so it does not
/// count HTTP client adapter calls/mocks or assume any generation internals.
final class _Loopback {
  _Loopback._(this.server);
  final HttpServer server;
  final calls = <String, int>{};
  final clientPorts = <String, List<int>>{};
  final accepted = <String, _PeerSocket>{};
  final offeredBytes = <String, int>{};
  final unexpected = <Object>[];
  final postedBodies = <String, List<List<int>>>{};
  late final StreamSubscription<HttpRequest> _requests;
  bool _closed = false;

  static Future<_Loopback> start(_Serve serve) async {
    final origin = _Loopback._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    origin._requests = origin.server.listen((req) {
      final path = req.uri.path;
      final attempt = origin.calls.update(
        path,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
      (origin.clientPorts[path] ??= []).add(req.connectionInfo!.remotePort);
      unawaited(() async {
        try {
          final data = await req.fold<List<int>>(
            [],
            (bytes, next) => bytes..addAll(next),
          );
          if (req.method == 'POST') {
            (origin.postedBodies[path] ??= []).add(data);
          }
          await serve(origin, req, attempt);
        } on SocketException catch (error) {
          if (!origin._closed &&
              !origin.accepted.values.any(
                (socket) => socket.remotelyClosed.isCompleted,
              )) {
            origin.unexpected.add(error);
          }
        } on HttpException catch (error) {
          if (!origin._closed &&
              !origin.accepted.values.any(
                (socket) => socket.remotelyClosed.isCompleted,
              )) {
            origin.unexpected.add(error);
          }
        } catch (error) {
          if (!origin._closed) origin.unexpected.add(error);
        }
      }());
    });
    return origin;
  }

  String uri(String path) => Uri(
    scheme: 'http',
    host: InternetAddress.loopbackIPv4.address,
    port: server.port,
    path: path,
  ).toString();

  Future<_PeerSocket> detach(
    HttpRequest req,
    String label, {
    bool writeHeaders = false,
  }) async {
    if (writeHeaders) {
      req.response.contentLength = _bytesPerBody;
      req.response.headers.set(HttpHeaders.connectionHeader, 'close');
    }
    final socket = _PeerSocket(
      await req.response.detachSocket(writeHeaders: writeHeaders),
    );
    accepted[label] = socket;
    void observe() {
      if (!socket.serverInitiated) _complete(socket.remotelyClosed);
    }

    socket.subscription = socket.socket.listen(
      (_) {},
      onDone: observe,
      onError: (Object error, StackTrace stack) => observe(),
    );
    unawaited(socket.socket.done.then<void>((_) {}, onError: (Object _) {}));
    return socket;
  }

  Future<void> send(_PeerSocket peer, String label, List<int> bytes) async {
    if (peer.remotelyClosed.isCompleted || _closed) return;
    try {
      peer.socket.add(bytes);
      await peer.socket.flush();
      if (!_closed) {
        offeredBytes.update(
          label,
          (total) => total + bytes.length,
          ifAbsent: () => bytes.length,
        );
      }
    } on SocketException {
      _complete(peer.remotelyClosed);
    }
  }

  Future<void> normal(HttpRequest req, List<int> bytes) async {
    req.response.contentLength = bytes.length;
    req.response.add(bytes);
    await req.response.close();
    if (!_closed) {
      offeredBytes.update(
        req.uri.path,
        (total) => total + bytes.length,
        ifAbsent: () => bytes.length,
      );
    }
  }

  void end(_PeerSocket peer) {
    peer.serverInitiated = true;
    peer.socket.destroy();
  }

  Future<void> dispose() async {
    _closed = true;
    await _requests.cancel();
    for (final peer in accepted.values) {
      end(peer);
      await peer.subscription.cancel();
    }
    await server.close(force: true);
  }
}

/// Observes only timers scheduled directly by our automatic refresh, not
/// normal Dio receive timers, test barriers, or retained HTTP responses.
final class _SweepTrace {
  int sweeps = 0;
  int idleSockets = 0;

  Future<void> run(Future<void> Function() body) => runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, delay, callback) {
        if (delay == Duration.zero) {
          final trace = StackTrace.current.toString();
          if (trace.contains('_refreshIdleAfterTransient')) {
            if (trace.contains('_HttpClientConnection.startTimer')) {
              idleSockets++;
            } else {
              sweeps++;
            }
          }
        }
        return parent.createTimer(zone, delay, callback);
      },
    ),
  );
}

Future<void> _until(bool Function() condition) async {
  final watch = Stopwatch()..start();
  while (!condition() && watch.elapsed < _barrier) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(condition(), isTrue);
}

void main() {
  test('one real transient disconnect must not restart distinct healthy flights', () async {
    final bufferedPrefix = Completer<void>();
    final streamedPrefix = Completer<void>();
    final beforeHeaders = Completer<void>();
    final releaseHealthy = Completer<void>();
    final recoveredTrigger = Completer<void>();
    final origin = await _Loopback.start((origin, req, attempt) async {
      final path = req.uri.path;
      if (path == '/transient') {
        if (attempt == 1) {
          origin.end(await origin.detach(req, 'transient-drop'));
        } else {
          await origin.normal(req, [77]);
        }
        return;
      }
      if (path == '/before-headers' && attempt == 1) {
        _complete(beforeHeaders);
        await releaseHealthy.future;
        await origin.normal(req, _body);
        return;
      }
      if ((path == '/buffered' || path == '/streamed') && attempt == 1) {
        final peer = await origin.detach(req, path, writeHeaders: true);
        await origin.send(peer, path, Uint8List.sublistView(_body, 0, _prefix));
        await releaseHealthy.future;
        if (peer.remotelyClosed.isCompleted) return;
        try {
          await origin.send(peer, path, Uint8List.sublistView(_body, _prefix));
          peer.serverInitiated = true;
          await peer.socket.close();
        } on SocketException {
          _complete(peer.remotelyClosed);
        }
        return;
      }
      await origin.normal(req, _body);
    });
    final dio = createAnimeWitcherDio(
      receiveTimeout: const Duration(seconds: 8),
    );
    // The trigger completes with its normal once-only retry before observing
    // collateral errors. This diagnostic barrier does not change any socket,
    // cutoff or data and is identical for both builds.
    dio.interceptors.insert(
      0,
      InterceptorsWrapper(
        onError: (error, handler) async {
          if (error.requestOptions.uri.path != '/transient') {
            await recoveredTrigger.future;
          }
          handler.next(error);
        },
      ),
    );
    try {
      final buffered = _readBytes(
        dio.get<List<int>>(
          origin.uri('/buffered'),
          options: _options(),
          onReceiveProgress: (done, _) {
            if (done >= _prefix) _complete(bufferedPrefix);
          },
        ),
      );
      final streamed = _readStream(
        dio.get<ResponseBody>(
          origin.uri('/streamed'),
          options: _options(ResponseType.stream),
        ),
        streamedPrefix,
      );
      final preHeader = _readBytes(
        dio.get<List<int>>(origin.uri('/before-headers'), options: _options()),
      );
      await Future.wait([
        bufferedPrefix.future,
        streamedPrefix.future,
        beforeHeaders.future,
      ]).timeout(_barrier);
      final trigger = await dio
          .get<List<int>>(origin.uri('/transient'), options: _options())
          .timeout(_barrier);
      expect(trigger.data, [77]);
      expect(
        trigger.requestOptions.extra[kStaleConnectionRetriedExtra],
        isTrue,
      );
      if (!_protected) {
        await Future.wait([
          origin.accepted['/buffered']!.remotelyClosed.future,
          origin.accepted['/streamed']!.remotelyClosed.future,
        ]).timeout(_barrier);
      }
      _complete(recoveredTrigger);
      _complete(releaseHealthy);
      final [
        bufferedResult,
        streamedResult,
        preHeaderResult,
      ] = await Future.wait([buffered, streamed, preHeader])
          .timeout(_barrier);
      expect(origin.calls['/transient'], 2);
      final earlyBodyCloses = ['/buffered', '/streamed']
          .where((path) => origin.accepted[path]!.remotelyClosed.isCompleted)
          .length;
      final healthyResults = [bufferedResult, streamedResult, preHeaderResult];
      final healthyStarts = [
        '/buffered',
        '/streamed',
        '/before-headers',
      ].map((path) => origin.calls[path] ?? 0).toList();
      final bodyHashes = healthyResults
          .map((it) => sha256.convert(it.bytes).toString())
          .toList();
      final normalHash = sha256.convert(_body).toString();
      final bodyOffered = [
        '/buffered',
        '/streamed',
        '/before-headers',
      ].map((path) => origin.offeredBytes[path] ?? 0).toList();
      print(
        'STALE_SHARED_FLIGHT overlap closes=$earlyBodyCloses starts=$healthyStarts '
        'delivered=${healthyResults.map((it) => it.bytes.length).toList()} '
        'offered=$bodyOffered errors=${healthyResults.map((it) => it.error?.runtimeType.toString() ?? "-").toList()} '
        'ports=${origin.clientPorts.values.expand((ports) => ports).toSet().length}',
      );
      if (_protected) {
        expect(earlyBodyCloses, 0);
        expect(healthyStarts, [1, 1, 1]);
        expect(healthyResults.map((it) => it.error), everyElement(isNull));
        expect(bodyHashes, [normalHash, normalHash, normalHash]);
        expect(bodyOffered, everyElement(_bytesPerBody));
      } else {
        expect(earlyBodyCloses, 2);
        expect(
          streamedResult.bytes.length,
          inInclusiveRange(_prefix, _bytesPerBody - 1),
        );
        expect(streamedResult.error, isNotNull);
        expect(healthyStarts[1], 1); // a stream isn't replayed mid-body
        expect(healthyStarts[0] > 1 || bufferedResult.error != null, isTrue);
      }
      expect(origin.unexpected, isEmpty);
    } finally {
      _complete(recoveredTrigger);
      _complete(releaseHealthy);
      dio.close(force: true);
      await origin.dispose();
    }
  });

  test('late failure from the retired generation cannot kill first retry', () {
    final sweeps = _SweepTrace();
    return sweeps.run(() async {
      final originalA = Completer<void>();
      final originalB = Completer<void>();
      final failA = Completer<void>();
      final failB = Completer<void>();
      final lateB = Completer<void>();
      final allowLateB = Completer<void>();
      final observeRetryA = Completer<void>();
      final releaseRetryA = Completer<void>();
      final origin = await _Loopback.start((origin, req, attempt) async {
        final path = req.uri.path;
        if (attempt == 1) {
          final isA = path == '/a';
          final peer = await origin.detach(req, path);
          _complete(isA ? originalA : originalB);
          await (isA ? failA.future : failB.future);
          if (!peer.remotelyClosed.isCompleted) origin.end(peer);
          return;
        }
        if (path == '/a') {
          final peer = await origin.detach(req, 'retry-a', writeHeaders: true);
          await origin.send(
            peer,
            path,
            Uint8List.sublistView(_body, 0, _prefix),
          );
          await releaseRetryA.future;
          if (!peer.remotelyClosed.isCompleted) {
            await origin.send(
              peer,
              path,
              Uint8List.sublistView(_body, _prefix),
            );
            peer.serverInitiated = true;
            await peer.socket.close();
          }
        } else {
          await origin.normal(req, [41]);
        }
      });
      final dio = createAnimeWitcherDio(
        receiveTimeout: const Duration(seconds: 8),
      );
      RequestOptions? lateOptions;
      dio.interceptors.insert(
        0,
        InterceptorsWrapper(
          onError: (error, handler) async {
            if (error.requestOptions.uri.path == '/b' &&
                error.requestOptions.extra[kStaleConnectionRetriedExtra] !=
                    true) {
              lateOptions = error.requestOptions;
              _complete(lateB);
              await allowLateB.future;
            }
            handler.next(error);
          },
        ),
      );
      try {
        final a = _readBytes(
          dio.get<List<int>>(
            origin.uri('/a'),
            options: _options(),
            onReceiveProgress: (done, _) {
              if (done >= _prefix) _complete(observeRetryA);
            },
          ),
        );
        final b = dio.get<List<int>>(origin.uri('/b'), options: _options());
        await Future.wait([originalA.future, originalB.future])
            .timeout(_barrier);
        _complete(failA);
        await observeRetryA.future.timeout(_barrier);
        _complete(failB);
        await lateB.future.timeout(_barrier);
        _complete(allowLateB);
        final recoveredB = await b.timeout(_barrier);
        expect(recoveredB.data, [41]);
        expect(recoveredB.requestOptions, same(lateOptions));
        expect(lateOptions!.extra[kStaleConnectionRetriedExtra], isTrue);
        if (!_protected) {
          await origin.accepted['retry-a']!.remotelyClosed.future.timeout(
            _barrier,
          );
        }
        _complete(releaseRetryA);
        final recoveredA = await a.timeout(_barrier);
        expect(origin.calls, {'/a': 2, '/b': 2});
        final firstRetryDropped =
            origin.accepted['retry-a']!.remotelyClosed.isCompleted;
        print(
          'STALE_SHARED_FLIGHT generations calls=${origin.calls} '
          'retryClosed=${firstRetryDropped ? 1 : 0} delivered=${recoveredA.bytes.length} '
          'ports=${origin.clientPorts.values.expand((ports) => ports).toSet().length}',
        );
        if (_protected) {
          expect(firstRetryDropped, isFalse);
          expect(recoveredA.error, isNull);
          expect(sha256.convert(recoveredA.bytes), sha256.convert(_body));
        } else {
          expect(firstRetryDropped, isTrue);
          expect(recoveredA.error, isA<DioException>());
        }
        expect(sweeps.sweeps, _protected ? 1 : 0);
        print('STALE_SHARED_GUARD overlapSweeps=${sweeps.sweeps}');
        expect(origin.unexpected, isEmpty);
      } finally {
        _complete(failA);
        _complete(failB);
        _complete(allowLateB);
        _complete(releaseRetryA);
        dio.close(force: true);
        await origin.dispose();
      }
    });
  });

  test('automatic retry clears old idle sockets without losing quiet reuse', () {
    final sweeps = _SweepTrace();
    return sweeps.run(() async {
      final warmPair = Completer<void>();
      final healthy = await _Loopback.start((origin, req, _) async {
        if (req.uri.path.startsWith('/warm')) {
          final left = origin.calls['/warm-a'] ?? 0;
          final right = origin.calls['/warm-b'] ?? 0;
          if (left + right == 2) _complete(warmPair);
          await warmPair.future;
        }
        await origin.normal(req, [11]);
      });
      final broken = await _Loopback.start((origin, req, attempt) async {
        if (attempt == 1) {
          origin.end(await origin.detach(req, req.uri.path));
        } else {
          await origin.normal(req, [29]);
        }
      });
      final dio = createAnimeWitcherDio(
        receiveTimeout: const Duration(seconds: 8),
      );
      try {
        Future<Response<List<int>>> healthyGet(String path) => dio
            .get<List<int>>(healthy.uri(path), options: _options())
            .timeout(_barrier);
        await Future.wait([healthyGet('/warm-a'), healthyGet('/warm-b')]);
        final before = healthy.clientPorts.values
            .expand((ports) => ports)
            .toSet();
        expect(before, hasLength(2));
        await _until(() => healthy.server.connectionsInfo().idle == 2);
        expect((await healthyGet('/before')).data, [11]);
        expect(before, contains(healthy.clientPorts['/before']!.single));
        final newPorts = <int>[];
        for (var i = 0; i < 3; i++) {
          final trigger = await dio
              .get<List<int>>(broken.uri('/flap-$i'), options: _options())
              .timeout(_barrier);
          expect(trigger.data, [29]);
          expect(
            trigger.requestOptions.extra[kStaleConnectionRetriedExtra],
            isTrue,
          );
          expect(broken.calls['/flap-$i'], 2);
          // Both existing idle connections on the OTHER origin must actually
          // close. This isn't inferred from a new connection winning a race.
          await _until(() => healthy.server.connectionsInfo().total == 0);
          expect((await healthyGet('/after-$i')).data, [11]);
          final after = healthy.clientPorts['/after-$i']!.single;
          final previous = {...before, ...newPorts};
          expect(previous, isNot(contains(after)));
          newPorts.add(after);
          await _until(() => healthy.server.connectionsInfo().idle == 1);
          expect((await healthyGet('/quiet-$i')).data, [11]);
          expect(healthy.clientPorts['/quiet-$i'], [after]);
        }
        expect(healthy.calls.values, everyElement(1));
        expect(healthy.unexpected, isEmpty);
        expect(broken.unexpected, isEmpty);
        expect(sweeps.sweeps, _protected ? 3 : 0);
        expect(sweeps.idleSockets, _protected ? greaterThanOrEqualTo(4) : 0);
        print(
          'STALE_SHARED_GUARD idleWarm=2 independentRetire=3 quietReuse=4 '
          'repeats=3 sweeps=${sweeps.sweeps} idleTimers=${sweeps.idleSockets}',
        );
      } finally {
        _complete(warmPair);
        dio.close(force: true);
        await healthy.dispose();
        await broken.dispose();
      }
    });
  });

  test('explicit reset and force-close still close active streams', () async {
    final origin = await _Loopback.start((origin, req, _) async {
      final path = req.uri.path;
      if (path == '/manual' || path == '/force') {
        final peer = await origin.detach(req, path, writeHeaders: true);
        await origin.send(peer, path, Uint8List.sublistView(_body, 0, _prefix));
        return; // Hold the real socket open until the caller closes its client.
      }
      await origin.normal(req, [51]);
    });
    final dio = createAnimeWitcherDio(
      receiveTimeout: const Duration(seconds: 8),
    );
    try {
      Future<_Outcome> leave(String path, void Function() close) async {
        final observed = Completer<void>();
        final result = _readStream(
          dio.get<ResponseBody>(
            origin.uri(path),
            options: _options(ResponseType.stream),
          ),
          observed,
        );
        await observed.future.timeout(_barrier);
        close();
        await origin.accepted[path]!.remotelyClosed.future.timeout(_barrier);
        return result.timeout(_barrier);
      }

      final manual = await leave('/manual', () => resetStaleHttpClient(dio));
      expect(manual.bytes, Uint8List.sublistView(_body, 0, _prefix));
      expect(manual.error, isNotNull);
      final resumed = await dio
          .get<List<int>>(origin.uri('/after-reset'), options: _options())
          .timeout(_barrier);
      expect(resumed.data, [51]);
      expect(
        resumed.requestOptions.extra[kStaleConnectionRetriedExtra],
        isNot(true),
      );
      final forced = await leave('/force', () => dio.close(force: true));
      expect(forced.bytes, Uint8List.sublistView(_body, 0, _prefix));
      expect(forced.error, isNotNull);
      expect(origin.calls, {'/manual': 1, '/after-reset': 1, '/force': 1});
      expect(origin.unexpected, isEmpty);
      print(
        'STALE_SHARED_GUARD manualBodies=1 forceBodies=1 replayedStreams=0',
      );
    } finally {
      dio.close(force: true);
      await origin.dispose();
    }
  });

  test(
    'once-only retries, cancellation and request body semantics stay the same',
    () {
      final sweeps = _SweepTrace();
      return sweeps.run(() async {
        final cancelSeen = Completer<void>();
        final origin = await _Loopback.start((origin, req, attempt) async {
          final path = req.uri.path;
          if (path == '/cancel') {
            await origin.detach(req, path);
            _complete(cancelSeen);
            return;
          }
          if (path == '/never' ||
              ((path == '/post' || path == '/one-shot') && attempt == 1)) {
            origin.end(await origin.detach(req, '$path-$attempt'));
            return;
          }
          await origin.normal(req, [61]);
        });
        final dio = createAnimeWitcherDio(
          receiveTimeout: const Duration(seconds: 8),
        );
        try {
          final posted = Uint8List.fromList([194, 15, 15]);
          final replayed = await dio
              .post<List<int>>(
                origin.uri('/post'),
                data: posted,
                options: _options(),
              )
              .timeout(_barrier);
          expect(replayed.data, [61]);
          expect(
            replayed.requestOptions.extra[kStaleConnectionRetriedExtra],
            isTrue,
          );
          expect(origin.postedBodies['/post'], [posted, posted]);

          final upload = await dio
              .post<List<int>>(
                origin.uri('/upload'),
                data: Stream<List<int>>.fromIterable([
                  [6],
                  [7, 8],
                ]),
                options: _options(),
              )
              .timeout(_barrier);
          expect(upload.data, [61]);
          expect(
            upload.requestOptions.extra[kStaleConnectionRetriedExtra],
            isNot(true),
          );
          expect(origin.postedBodies['/upload'], [
            [6, 7, 8],
          ]);
          expect(origin.calls['/upload'], 1);

          final oneShot = StreamController<List<int>>();
          final oneShotResult = _readBytes(
            dio.post<List<int>>(
              origin.uri('/one-shot'),
              data: oneShot.stream,
              options: _options(),
            ),
          );
          oneShot.add([91, 28]);
          await oneShot.close();
          expect(
            (await oneShotResult.timeout(_barrier)).error,
            isA<DioException>(),
          );
          expect(origin.postedBodies['/one-shot']!.first, [91, 28]);
          expect(
            origin.postedBodies['/one-shot']!.where((body) => body.isNotEmpty),
            hasLength(1),
          );

          final token = CancelToken();
          final canceled = _readBytes(
            dio.get<List<int>>(
              origin.uri('/cancel'),
              options: _options(),
              cancelToken: token,
            ),
          );
          await cancelSeen.future.timeout(_barrier);
          token.cancel('offline fixture canceled while awaiting headers');
          final cancellation = await canceled.timeout(_barrier);
          expect(
            cancellation.error,
            isA<DioException>()
                .having(
                  (error) => error.type,
                  'cancel',
                  DioExceptionType.cancel,
                )
                .having(
                  (error) =>
                      error.requestOptions.extra[kStaleConnectionRetriedExtra],
                  'retry',
                  isNot(true),
                ),
          );
          expect(origin.calls['/cancel'], 1);

          await expectLater(
            dio
                .get<List<int>>(origin.uri('/never'), options: _options())
                .timeout(_barrier),
            throwsA(
              isA<DioException>().having(
                (error) =>
                    error.requestOptions.extra[kStaleConnectionRetriedExtra],
                'retry',
                isTrue,
              ),
            ),
          );
          expect(origin.calls['/never'], 2);
          expect(origin.unexpected, isEmpty);
          expect(sweeps.sweeps, _protected ? 3 : 0);
          print(
            'STALE_SHARED_GUARD bytesPost=2 upload=1 oneShotBody=1 '
            'cancel=1 failure=2 sweeps=${sweeps.sweeps}',
          );
        } finally {
          dio.close(force: true);
          await origin.dispose();
        }
      });
    },
  );
}
