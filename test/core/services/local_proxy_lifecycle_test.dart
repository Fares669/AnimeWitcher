import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/services/local_proxy_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _Server extends Fake implements HttpServer {
  _Server(this.port, {this.closeGate});

  @override
  final int port;
  final Completer<void>? closeGate;
  final closeStarted = Completer<void>();
  int listenCount = 0;
  int closeCount = 0;
  bool? forcedClose;

  @override
  StreamSubscription<HttpRequest> listen(
    void Function(HttpRequest)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    listenCount++;
    return const Stream<HttpRequest>.empty().listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  Future<HttpServer> close({bool force = false}) async {
    closeCount++;
    forcedClose = force;
    if (!closeStarted.isCompleted) closeStarted.complete();
    final gate = closeGate;
    if (gate != null) await gate.future;
    return this;
  }
}

void main() {
  test('concurrent starts share a single bind and listener', () async {
    final server = _Server(12345);
    final bind = Completer<HttpServer>();
    var bindCount = 0;
    final proxy = LocalProxyService.forTesting(
      (_) async => <InternetAddress>[],
      bindServer: () {
        bindCount++;
        return bind.future;
      },
    );

    final starts = List.generate(6, (_) => proxy.startServer());
    expect(bindCount, 1);
    expect(proxy.port, 0);

    bind.complete(server);
    await Future.wait(starts);
    expect(proxy.port, server.port);
    expect(server.listenCount, 1);
    await proxy.startServer();
    expect(bindCount, 1);

    await proxy.shutdown();
    expect(proxy.port, 0);
    expect(server.closeCount, 1);
    expect(server.forcedClose, isTrue);
  });

  test('shutdown closes pending bind before any subsequent start', () async {
    final bind = Completer<HttpServer>();
    final closeGate = Completer<void>();
    final abandoned = _Server(12345, closeGate: closeGate);
    final newServer = _Server(12346);
    var bindCount = 0;
    final proxy = LocalProxyService.forTesting(
      (_) async => <InternetAddress>[],
      bindServer: () {
        bindCount++;
        if (bindCount == 1) return bind.future;
        expect(abandoned.closeCount, 1);
        return Future<HttpServer>.value(newServer);
      },
    );

    final start = proxy.startServer();
    final stop = proxy.shutdown();
    final secondStop = proxy.shutdown();
    final restart = proxy.startServer();
    expect(bindCount, 1);

    bind.complete(abandoned);
    await abandoned.closeStarted.future;
    expect(abandoned.listenCount, 0);
    expect(proxy.port, 0);
    expect(bindCount, 1);

    closeGate.complete();
    await Future.wait([start, stop, secondStop, restart]);
    expect(abandoned.closeCount, 1);
    expect(abandoned.forcedClose, isTrue);
    expect(bindCount, 2);
    expect(newServer.listenCount, 1);
    expect(proxy.port, newServer.port);

    await proxy.shutdown();
    expect(newServer.closeCount, 1);
    expect(proxy.port, 0);
  });

  test('a later shutdown cancels a restart queued behind a close', () async {
    final bind = Completer<HttpServer>();
    final server = _Server(12345);
    var bindCount = 0;
    final proxy = LocalProxyService.forTesting(
      (_) async => <InternetAddress>[],
      bindServer: () {
        bindCount++;
        return bind.future;
      },
    );

    final start = proxy.startServer();
    final stop = proxy.shutdown();
    final restart = proxy.startServer();
    final finalStop = proxy.shutdown();
    bind.complete(server);
    await Future.wait([start, stop, restart, finalStop]);

    expect(bindCount, 1);
    expect(server.listenCount, 0);
    expect(server.closeCount, 1);
    expect(proxy.port, 0);
  });

  test('failed bind releases pending start and allows retry', () async {
    var bindCount = 0;
    final server = _Server(12345);
    final proxy = LocalProxyService.forTesting(
      (_) async => <InternetAddress>[],
      bindServer: () {
        bindCount++;
        if (bindCount == 1) {
          return Future<HttpServer>.error(StateError('bind failed'));
        }
        return Future<HttpServer>.value(server);
      },
    );

    await proxy.startServer();
    expect(proxy.port, 0);
    await proxy.startServer();
    expect(bindCount, 2);
    expect(proxy.port, server.port);
    expect(server.listenCount, 1);
    await proxy.shutdown();
    expect(server.closeCount, 1);
    expect(proxy.port, 0);
  });
}
