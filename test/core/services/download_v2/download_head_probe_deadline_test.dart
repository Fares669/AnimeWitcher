import 'dart:async';
import 'dart:typed_data';

import 'package:animewitcher/core/network/stale_connection_retry.dart';
import 'package:animewitcher/core/services/download_v2/download_file_planner_v2.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

const _probeUrl = 'http://local-fixture.test/episode';
const _otherUrl = 'http://local-fixture.test/other';
const _cookie = 'fixture_session=local-only';
const _authorization = 'Fixture local-only';
const _deadline = Duration(seconds: 10);

void _require(bool condition, String reason) {
  if (!condition) throw StateError(reason);
}

enum HeadShape { pending, staleRetry, success, rejected, malformed, earlyError }

final class _ProbeAdapter implements HttpClientAdapter {
  _ProbeAdapter(this.time, this.shape, {this.holdRange = false});

  final _ProbeClock time;
  final HeadShape shape;
  final bool holdRange;
  final rangeStarted = Completer<void>();
  final rangeAborts = <Duration>[];
  final probeCalls = <({RequestOptions request, Duration time})>[];
  final headAborts = <Duration>[];
  final other = Completer<ResponseBody>();
  bool otherAborted = false;
  final otherStarted = Completer<void>();
  final headStarted = List.generate(2, (_) => Completer<void>());
  bool closed = false;
  int headCalls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.path == '/other') {
      otherStarted.complete();
      unawaited(cancelFuture?.then<void>((_) => otherAborted = true));
      return other.future;
    }
    probeCalls.add((request: options, time: time.elapsed));
    if (options.method == 'GET') {
      if (holdRange && options.uri.path != '/alternate') {
        final response = Completer<ResponseBody>();
        rangeStarted.complete();
        unawaited(cancelFuture?.then<void>((_) {
          if (response.isCompleted) return;
          rangeAborts.add(time.elapsed);
          response.completeError(DioException.requestCancelled(
            requestOptions: options,
            reason: 'retired range in fixture',
          ));
        }));
        return response.future;
      }
      return ResponseBody.fromBytes(
        const [7],
        206,
        headers: const {
          'content-length': ['1'],
          'content-range': ['bytes 0-0/300'],
          'content-type': ['video/webm'],
          'content-disposition': ['attachment; filename=from-range.mkv'],
        },
      );
    }
    if (options.uri.path == '/alternate') {
      return ResponseBody.fromBytes(const [], 200, headers: const {
        'content-length': ['300'],
        'accept-ranges': ['bytes'],
      });
    }
    headStarted[headCalls++].complete();
    if (shape == HeadShape.pending || shape == HeadShape.staleRetry) {
      final reply = Completer<ResponseBody>();
      if (shape == HeadShape.staleRetry && headCalls == 1) {
        Timer(const Duration(seconds: 9), () {
          if (reply.isCompleted) return;
          reply.completeError(
            DioException.connectionError(
              requestOptions: options,
              reason: 'fixture',
            ),
          );
        });
      }
      unawaited(
        cancelFuture?.then<void>((_) {
          if (reply.isCompleted) return;
          headAborts.add(time.elapsed);
          reply.completeError(
            DioException.requestCancelled(
              requestOptions: options,
              reason: 'retired probe in fixture',
            ),
          );
        }),
      );
      return reply.future;
    }
    if (shape == HeadShape.earlyError) {
      await Future<void>.delayed(const Duration(seconds: 1));
      throw TimeoutException('Synthetic early adapter failure');
    }
    return ResponseBody.fromBytes(
      const [],
      shape == HeadShape.rejected ? 405 : 200,
      headers: {
        'content-length': shape == HeadShape.malformed
            ? ['200', '201']
            : ['200'],
        'content-type': ['video/mp4'],
        'content-disposition': ['attachment; filename=from-head.mp4'],
        'accept-ranges': ['bytes'],
      },
    );
  }

  @override
  void close({bool force = false}) => closed = true;
}

/// Keep actual Dio event/stream processing, but let the test drive positive
/// timers explicitly. Some already-completed Dart stream futures belong to
/// the root zone and cannot be drained by a fully synchronous fake event loop.
final class _ProbeClock {
  var elapsed = Duration.zero;
  final _timers = <_ProbeTimer>[];

  T run<T>(T Function() work) => runZoned(
    work,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, delay, callback) {
        if (delay <= Duration.zero) {
          return parent.createTimer(zone, delay, callback);
        }
        final timer = _ProbeTimer(elapsed + delay, zone, callback);
        _timers.add(timer);
        return timer;
      },
    ),
  );

  bool hasDeadline(Duration due) =>
      _timers.any((timer) => timer.isActive && timer.due == due);

  void advanceTo(Duration target) {
    _require(target >= elapsed, 'Fixture clock cannot move backwards');
    final ready =
        _timers.where((timer) => timer.isActive && timer.due <= target).toList()
          ..sort((a, b) => a.due.compareTo(b.due));
    for (final timer in ready) {
      elapsed = timer.due;
      timer.fire();
    }
    elapsed = target;
  }
}

final class _ProbeTimer implements Timer {
  _ProbeTimer(this.due, this.zone, this.callback);
  final Duration due;
  final Zone zone;
  final void Function() callback;
  @override
  bool isActive = true;
  @override
  int tick = 0;
  @override
  void cancel() => isActive = false;

  void fire() {
    if (!isActive) return;
    isActive = false;
    tick = 1;
    zone.runGuarded(callback);
  }
}

/// The exact scoped planner and Dio interceptors run with manually advanced
/// deadlines. Only the peer adapter is controlled; no wall-clock bound is used.
Future<void> exerciseHead(HeadShape shape) async {
  final clock = _ProbeClock();
  final adapter = _ProbeAdapter(clock, shape);
  final dio = createAnimeWitcherDio(httpClientAdapter: adapter);
  try {
    final otherToken = CancelToken();
    var otherDone = false;
    final companion = dio
        .get<String>(
          _otherUrl,
          cancelToken: otherToken,
          options: Options(responseType: ResponseType.plain),
        )
        .whenComplete(() => otherDone = true);
    // Observe asynchronous errors even before we get to awaiting this stream.
    unawaited(companion.then<void>((_) {}, onError: (Object _) {}));
    await adapter.otherStarted.future;

    var returned = false;
    final probe = clock
        .run(
          () => probeDownloadSourceV2(
            dio,
            _probeUrl,
            headers: const {'Cookie': _cookie, 'Authorization': _authorization},
          ),
        )
        .whenComplete(() => returned = true);
    unawaited(probe.then<void>((_) {}, onError: (Object _) {}));
    await adapter.headStarted.first.future;

    final expires = shape == HeadShape.pending || shape == HeadShape.staleRetry;
    if (expires) {
      _require(
        clock.hasDeadline(_deadline) && adapter.headCalls == 1,
        'Original HEAD did not enter with the expected deadline',
      );
      if (shape == HeadShape.staleRetry) {
        clock.advanceTo(const Duration(seconds: 9));
        await adapter.headStarted[1].future;
      }
      clock.advanceTo(const Duration(milliseconds: 9999));
      _require(
        !returned && adapter.headAborts.isEmpty,
        'HEAD ended before its deadline',
      );
      _require(
        adapter.probeCalls.every((call) => call.request.method == 'HEAD'),
        'Premature GET fallback',
      );
      clock.advanceTo(_deadline);
    } else if (shape == HeadShape.earlyError) {
      clock.advanceTo(const Duration(seconds: 1));
    }
    final metadata = await probe;
    _require(
      !otherDone && !adapter.otherAborted && !adapter.closed,
      'Another same-client request was affected',
    );
    final methods = adapter.probeCalls
        .map((call) => call.request.method)
        .join(',');
    _require(
      methods == (shape == HeadShape.staleRetry ? 'HEAD,HEAD,GET' : 'HEAD,GET'),
      'HEAD retry/GET fallback count changed: $methods',
    );
    if (shape == HeadShape.staleRetry) {
      final firstHead = adapter.probeCalls[0];
      final retryHead = adapter.probeCalls[1];
      _require(
        firstHead.time == Duration.zero &&
            retryHead.time == const Duration(seconds: 9),
        'The stale HEAD retry was not already pending at the deadline',
      );
      _require(
        identical(firstHead.request.cancelToken, retryHead.request.cancelToken),
        'The stale retry did not retain the original HEAD token',
      );
    }
    final last = adapter.probeCalls.last;
    final expectedTime = expires
        ? _deadline
        : shape == HeadShape.earlyError
        ? const Duration(seconds: 1)
        : Duration.zero;
    _require(last.time == expectedTime, 'GET fallback ran at ${last.time}');
    for (final (request: request, time: _) in adapter.probeCalls) {
      _require(
        request.headers['Cookie'] == _cookie &&
            request.headers['Authorization'] == _authorization,
        'Probe headers changed',
      );
      _require(
        request.headers['Accept-Encoding'] == 'identity' &&
            request.followRedirects,
        'Probe encoding or redirect policy changed',
      );
      _require(
        request.headers['Range'] ==
            (request.method == 'GET' ? 'bytes=0-0' : null),
        'Probe range changed',
      );
    }
    _require(
      metadata?.size == 300 &&
          metadata?.supportsRanges == true &&
          metadata?.filename == 'from-range.mkv',
      'Expected exact metadata from the fallback',
    );
    _require(
      metadata?.mimeType ==
          (shape == HeadShape.success ? 'video/mp4' : 'video/webm'),
      'HEAD/GET MIME precedence changed',
    );

    adapter.other.complete(ResponseBody.fromString('unrelated response', 200));
    _require(
      (await companion).data == 'unrelated response' && !otherToken.isCancelled,
      'Concurrent response failed',
    );
    if (expires) {
      _require(
        adapter.headAborts.length == 1 &&
            adapter.headAborts.single == _deadline,
        'Connected HEAD was still active after its deadline',
      );
      _require(
        !identical(
          last.request.cancelToken,
          adapter.probeCalls.first.request.cancelToken,
        ),
        'HEAD cancellation must not be shared with GET',
      );
    } else {
      _require(
        adapter.headAborts.isEmpty &&
            adapter.probeCalls.first.request.cancelToken?.isCancelled != true,
        'An ordinary HEAD was canceled',
      );
    }
  } finally {
    dio.close(force: true);
  }
}

enum AttemptEnd { cancelHead, cancelRange, outerDeadline, retiredRoute, innerFallback }

Future<void> exerciseProbeAttempt(AttemptEnd end) async {
  final clock = _ProbeClock();
  final holdRange = end == AttemptEnd.cancelRange ||
      end == AttemptEnd.outerDeadline;
  final adapter = _ProbeAdapter(clock, HeadShape.pending, holdRange: holdRange);
  final dio = createAnimeWitcherDio(httpClientAdapter: adapter);
  try {
    final companionToken = CancelToken();
    var companionDone = false;
    final companion = dio.get<String>(
      _otherUrl,
      cancelToken: companionToken,
      options: Options(responseType: ResponseType.plain),
    ).whenComplete(() => companionDone = true);
    unawaited(companion.then<void>((_) {}, onError: (Object _) {}));
    await adapter.otherStarted.future;

    var routeIsActive = true;
    final attempt = clock.run(() => DownloadSourceProbeAttemptV2(
      dio,
      _probeUrl,
      headers: const {'Cookie': _cookie, 'Authorization': _authorization},
      canContinue: () => routeIsActive,
    ));
    var returned = false;
    final outcome = attempt.result.whenComplete(() => returned = true);
    await adapter.headStarted.first.future;

    final cancelAt = switch (end) {
      AttemptEnd.cancelHead => const Duration(seconds: 1),
      AttemptEnd.cancelRange => const Duration(seconds: 11),
      AttemptEnd.outerDeadline => const Duration(seconds: 15),
      AttemptEnd.retiredRoute || AttemptEnd.innerFallback => _deadline,
    };
    if (end == AttemptEnd.retiredRoute) {
      // Simulate removeRoute before its async popped callback gets to run.
      routeIsActive = false;
    }
    if (end != AttemptEnd.cancelHead) {
      clock.advanceTo(_deadline);
      if (holdRange) {
        await adapter.rangeStarted.future;
        _require(adapter.headAborts.single == _deadline, 'HEAD still open at GET');
      }
    }
    if (end == AttemptEnd.outerDeadline) {
      clock.advanceTo(const Duration(milliseconds: 14999));
      _require(!returned && adapter.rangeAborts.isEmpty, 'Canceled too early');
      clock.advanceTo(cancelAt);
    } else if (end != AttemptEnd.innerFallback && end != AttemptEnd.retiredRoute) {
      clock.advanceTo(cancelAt);
      attempt.cancel();
      attempt.cancel();
    }

    final meta = await outcome;
    final methods = adapter.probeCalls.map((x) => x.request.method).join(',');
    if (end == AttemptEnd.innerFallback) {
      _require(meta?.size == 300 && meta?.filename == 'from-range.mkv' &&
          meta?.mimeType == 'video/webm' && meta?.supportsRanges == true,
          'Ordinary fallback changed metadata');
    } else {
      _require(meta == null, 'Abandoned attempt yielded partial HEAD metadata');
    }
    // Adapter cancel notifications and any incorrectly scheduled next phase
    // can finish in the real zone before checking the exact request count.
    await Future<void>.delayed(Duration.zero);
    if (end == AttemptEnd.cancelHead || end == AttemptEnd.retiredRoute) {
      _require(adapter.headAborts.single == cancelAt &&
          adapter.probeCalls.length == 1 && methods == 'HEAD',
          'Cancel allowed a fallback or retained HEAD');
    } else {
      _require(methods == 'HEAD,GET', 'Unexpected fallback units: $methods');
      if (holdRange) {
        _require(adapter.rangeAborts.single == cancelAt, 'Range did not close');
      }
    }
    _require(
      !companionDone && !adapter.otherAborted &&
          !companionToken.isCancelled && !adapter.closed,
      'Other same-client response was canceled',
    );
    final alternate = await DownloadSourceProbeAttemptV2(
      dio, 'http://local-fixture.test/alternate',
      headers: const {'Cookie': _cookie, 'Authorization': _authorization},
    ).result;
    _require(alternate?.size == 300 && alternate?.supportsRanges == true,
        'Fresh independently selected candidate cannot complete');
    adapter.other.complete(ResponseBody.fromString('unrelated response', 200));
    _require((await companion).data == 'unrelated response',
        'Same-client response did not retain its bytes');
  } finally {
    dio.close(force: true);
  }
}

void main() {
  for (final end in AttemptEnd.values) {
    test('confirmation probe ${end.name} retires only its active phase',
        () => exerciseProbeAttempt(end));
  }
  for (final shape in HeadShape.values) {
    test(
      'HEAD ${shape.name} preserves exact fallback and active peer',
      () => exerciseHead(shape),
    );
  }
}
