import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/main.dart';
import 'package:animewitcher/shared/widgets/loading_indicator.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'support/memory_storage_service.dart';

const _mal = 'https://cdn.myanimelist.net/images/poster.jpg';
const _aniList = 'https://s4.anilist.co/poster.jpg';
const _step = Duration(milliseconds: 50);

class _Storage extends MemoryStorageService {
  _Storage({
    this.delay = Duration.zero,
    this.initDelay = Duration.zero,
    this.probedAt,
    this.unreachable = false,
    this.failWrite = false,
  });

  final Duration delay;
  final Duration initDelay;
  DateTime? probedAt;
  bool unreachable;
  final bool failWrite;
  int writesStarted = 0;
  int writesFinished = 0;

  @override
  Future<void> init() async {
    if (initDelay != Duration.zero) await Future<void>.delayed(initDelay);
  }

  @override
  DateTime? malArtworkProbedAt() => probedAt;

  @override
  bool isMalArtworkUnreachable() => unreachable;

  @override
  Future<void> setMalArtworkUnreachable(bool value) async {
    writesStarted++;
    if (delay != Duration.zero) await Future<void>.delayed(delay);
    if (failWrite) throw const FileSystemException('test write failed');
    unreachable = value;
    probedAt = DateTime.now();
    writesFinished++;
  }
}

class _WindowStartupStorage extends _Storage {
  _WindowStartupStorage() : super(probedAt: DateTime.now());

  @override
  bool isAlwaysOnTop() => true;
}

class _CountedArtworkStorage extends _Storage {
  _CountedArtworkStorage() : super(probedAt: DateTime.now());

  int dateReads = 0;
  int reachabilityReads = 0;

  @override
  DateTime? malArtworkProbedAt() {
    dateReads++;
    return super.malArtworkProbedAt();
  }

  @override
  bool isMalArtworkUnreachable() {
    reachabilityReads++;
    return super.isMalArtworkUnreachable();
  }
}

class _Probe {
  _Probe({
    this.dns = Duration.zero,
    this.open = Duration.zero,
    this.headers = Duration.zero,
    this.sinkhole = false,
    this.failHeaders = false,
    this.stalledBody = false,
  });

  final Duration dns;
  final Duration open;
  final Duration headers;
  final bool sinkhole;
  final bool failHeaders;
  final bool stalledBody;
  int lookupCalls = 0;
  int clients = 0;
  int requests = 0;
  int headerWaits = 0;
  int forcedCloses = 0;
  int drains = 0;

  Future<bool?> call({required Duration timeout}) => probeArtworkHost(
    timeout: timeout,
    lookup: (host) async {
      expect(host, 'cdn.myanimelist.net');
      lookupCalls++;
      if (dns != Duration.zero) await Future<void>.delayed(dns);
      return [InternetAddress(sinkhole ? '0.0.0.0' : '192.0.2.1')];
    },
    createClient: () {
      clients++;
      return _Client(this);
    },
  );
}

class _Client implements HttpClient {
  _Client(this.probe);
  final _Probe probe;

  @override
  set connectionTimeout(Duration? value) {}

  @override
  Future<HttpClientRequest> headUrl(Uri url) async {
    expect(url.host, 'cdn.myanimelist.net');
    probe.requests++;
    if (probe.open != Duration.zero) await Future<void>.delayed(probe.open);
    return _Request(probe);
  }

  @override
  void close({bool force = false}) {
    if (force) probe.forcedCloses++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Request implements HttpClientRequest {
  _Request(this.probe);
  final _Probe probe;

  @override
  Future<HttpClientResponse> close() async {
    probe.headerWaits++;
    if (probe.headers != Duration.zero) {
      await Future<void>.delayed(probe.headers);
    }
    if (probe.failHeaders) throw const SocketException('test host unreachable');
    return _Response(probe);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.probe);
  final _Probe probe;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    probe.drains++;
    final body = probe.stalledBody
        ? Stream<List<int>>.fromFuture(Completer<List<int>>().future)
        : const Stream<List<int>>.empty();
    return body.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _app(_Storage storage, _Probe probe, {Widget? application}) =>
    AppRoot.test(
      storage,
      probe.call,
      // The production AppRoot controls when this subtree mounts. Suppress
      // unrelated device/plugins/Dio work and resolve the first candidate the
      // same way as the catalog's artwork picker.
      application ??
          Builder(
            builder: (_) => Directionality(
              textDirection: TextDirection.ltr,
              child: Text(preferReachableArtwork(const [_mal, _aniList]).first),
            ),
          ),
    );

Future<int> _firstArtwork(WidgetTester tester, [String? url]) async {
  for (var elapsed = 0; elapsed <= 5000; elapsed += _step.inMilliseconds) {
    if (url == null
        ? find.text(_mal).evaluate().isNotEmpty ||
              find.text(_aniList).evaluate().isNotEmpty
        : find.text(url).evaluate().isNotEmpty) {
      return elapsed;
    }
    await tester.pump(_step);
  }
  fail('First artwork candidate was not visible within 5 seconds.');
}

void main() {
  testWidgets('optional AniMap check starts after first ready frame and is not a startup dependency', (
    tester,
  ) async {
    final storage = _Storage(
      initDelay: const Duration(milliseconds: 120),
      probedAt: DateTime.now(),
    );
    final gate = Completer<void>();
    final probe = _Probe();
    var starts = 0;
    var readyWhenStarted = false;
    const key = ValueKey('animap-startup');
    Widget app() => AppRoot.test(
      storage,
      probe.call,
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Text('AniMap ready'),
      ),
      key: key,
      setupDisplay: () async {},
      setupAlwaysOnTop: (_) async {},
      warmHeaderBackdrop: () async {},
      launchAniMap: () {
        starts++;
        // Assert outside the best-effort callback (startup catches optional
        // metadata errors by design).
        readyWhenStarted = find.text('AniMap ready').evaluate().length == 1;
        return gate.future;
      },
    );
    addTearDown(() { if (!gate.isCompleted) gate.complete(); });

    await tester.pumpWidget(app());
    expect(starts, 0);
    expect(find.text('AniMap ready'), findsNothing);
    await tester.pump(const Duration(milliseconds: 120));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.text('AniMap ready'), findsOneWidget);
    expect(starts, 1);
    expect(readyWhenStarted, isTrue);
    expect(gate.isCompleted, isFalse);
    await tester.pumpWidget(app());
    await tester.pump(const Duration(milliseconds: 300));
    expect(starts, 1);
    gate.complete();
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a pending header shader cannot delay the app shell', (
    tester,
  ) async {
    final backdropProgram = Completer<void>();
    final probe = _Probe();
    var warmups = 0;
    await tester.pumpWidget(
      AppRoot.test(
        _Storage(
          initDelay: const Duration(milliseconds: 100),
          probedAt: DateTime.now(),
        ),
        probe.call,
        const Text('Shell ready', textDirection: TextDirection.ltr),
        warmHeaderBackdrop: () {
          warmups++;
          return backdropProgram.future;
        },
      ),
    );
    expect(warmups, 1);
    expect(find.text('Shell ready'), findsNothing);

    // The shell still waits on its required storage, but not on the shader
    // warmup that is deliberately held open after storage becomes ready.
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(find.text('Shell ready'), findsOneWidget);
    expect(backdropProgram.isCompleted, isFalse);
    expect(probe.lookupCalls, 0);

    // An unavailable optional shader must not replace a working shell with
    // the launch error page or emit an unhandled asynchronous error.
    backdropProgram.completeError(StateError('test shader unavailable'));
    await tester.pump();
    expect(find.text('Shell ready'), findsOneWidget);
    expect(warmups, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('optional desktop window mode does not delay app startup', (
    tester,
  ) async {
    final applied = <bool>[];
    final windowMode = Completer<void>();
    await tester.pumpWidget(
      AppRoot.test(
        _WindowStartupStorage(),
        ({required timeout}) async => false,
        const Text('Desktop app ready', textDirection: TextDirection.ltr),
        setupAlwaysOnTop: (value) {
          applied.add(value);
          return windowMode.future;
        },
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    final ready = find.text('Desktop app ready').evaluate().isNotEmpty;
    debugPrint(
      'NAV0714 desktop_app_visible_at_100ms=$ready window_mode_requests=${applied.length}',
    );
    expect(applied, [true]);
    expect(ready, isTrue);
    windowMode.complete();
    await tester.pump();
    expect(find.text('Desktop app ready'), findsOneWidget);
    expect(applied, [true]);
  });

  testWidgets('an unavailable optional desktop mode still shows the app', (
    tester,
  ) async {
    await tester.pumpWidget(
      AppRoot.test(
        _WindowStartupStorage(),
        ({required timeout}) async => false,
        const Text('Desktop app unaffected', textDirection: TextDirection.ltr),
        setupAlwaysOnTop: (_) async =>
            throw StateError('window hint unavailable'),
      ),
    );
    await tester.pump();
    expect(find.text('Desktop app unaffected'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('warm startup reads the stored artwork decision only once', (
    tester,
  ) async {
    final storage = _CountedArtworkStorage();
    var probes = 0;
    await tester.pumpWidget(
      AppRoot.test(
        storage,
        ({required timeout}) async {
          probes++;
          return false;
        },
        const Text('Ready from warm startup', textDirection: TextDirection.ltr),
      ),
    );
    await tester.pump();
    expect(find.text('Ready from warm startup'), findsOneWidget);
    expect(probes, 0);
    debugPrint(
      'NAV0708 timestamp_reads=${storage.dateReads} '
      'reachability_reads=${storage.reachabilityReads} probes=$probes',
    );
    expect(storage.dateReads, 1);
    expect(storage.reachabilityReads, 1);
  });

  testWidgets('optional display configuration cannot hold the first UI', (
    tester,
  ) async {
    final display = Completer<void>();
    final clock = tester.binding.clock;
    final start = clock.now();
    var displayRequests = 0;
    await tester.pumpWidget(
      AppRoot.test(
        _Storage(
          initDelay: const Duration(milliseconds: 100),
          probedAt: DateTime.now(),
        ),
        _Probe().call,
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('Ready app'),
        ),
        setupDisplay: () {
          displayRequests++;
          return display.future;
        },
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    final early = find.text('Ready app').evaluate().isNotEmpty;
    final earlyMs = clock.now().difference(start).inMilliseconds;
    expect(displayRequests, 1);
    expect(display.isCompleted, isFalse);

    await tester.pump(const Duration(milliseconds: 650));
    display.complete();
    await tester.pump();
    final afterMs = clock.now().difference(start).inMilliseconds;
    expect(find.text('Ready app'), findsOneWidget);
    debugPrint(
      'NAV0678 display_resolved_ms=$afterMs '
      'first_app_frame_ms=${early ? earlyMs : afterMs}',
    );
    expect(early, isTrue);
  });

  testWidgets('a rejected optional display request leaves startup usable', (
    tester,
  ) async {
    final display = Completer<void>();
    await tester.pumpWidget(
      AppRoot.test(
        _Storage(probedAt: DateTime.now()),
        _Probe().call,
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('Ready app'),
        ),
        setupDisplay: () => display.future,
      ),
    );
    await tester.pump();
    expect(find.text('Ready app'), findsOneWidget);
    display.completeError(StateError('display channel fixture'));
    await tester.pump();
    expect(find.text('Ready app'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  tearDown(() {
    seedMalArtworkReachability(false);
    applyArtworkFallbackEnabled(false);
  });

  testWidgets('all first-run probe stages share one 1.5 s shell budget', (
    tester,
  ) async {
    final storage = _Storage(delay: const Duration(milliseconds: 1200));
    final probe = _Probe(
      dns: const Duration(milliseconds: 800),
      open: const Duration(milliseconds: 800),
      headers: const Duration(milliseconds: 800),
    );
    await tester.pumpWidget(_app(storage, probe));
    expect(find.byType(AppLoadingIndicator), findsOneWidget);

    final elapsed = await _firstArtwork(tester);
    // A/B audit: simulated elapsed startup time, not device or wall time.
    printOnFailure('Controlled first artwork candidate at ${elapsed}ms');
    expect(elapsed, 1500);
    expect(find.text(_aniList), findsOneWidget);
    expect(probe.forcedCloses, 1);
    expect(storage.writesStarted, 0);
    expect(malArtworkUnreachable.value, isTrue);
    await tester.pump(const Duration(seconds: 3));
    expect(probe.headerWaits, 0, reason: 'late connect must not send HEAD');
    expect(probe.drains, 0);
    expect(storage.probedAt, isNull);
  });

  testWidgets('first artwork does not wait for HEAD drain or a slow write', (
    tester,
  ) async {
    final storage = _Storage(delay: const Duration(milliseconds: 1200));
    final probe = _Probe(
      dns: _step,
      open: _step,
      headers: _step,
      stalledBody: true,
    );
    await tester.pumpWidget(_app(storage, probe));

    expect(await _firstArtwork(tester, _mal), 150);
    expect(probe.forcedCloses, 1);
    expect(probe.headerWaits, 1);
    expect(probe.drains, 0);
    expect(storage.writesStarted, 1);
    expect(storage.writesFinished, 0);
    await tester.pump(const Duration(milliseconds: 1200));
    expect(storage.writesFinished, 1);
    expect(storage.probedAt, isNotNull);
    expect(storage.unreachable, isFalse);
  });

  testWidgets('a sinkhole seeds AniList before the first shell paint', (
    tester,
  ) async {
    final storage = _Storage(
      delay: const Duration(milliseconds: 1200),
      failWrite: true,
    );
    final probe = _Probe(dns: _step, sinkhole: true);
    await tester.pumpWidget(_app(storage, probe));

    expect(await _firstArtwork(tester, _aniList), 50);
    expect(probe.lookupCalls, 1);
    expect(probe.clients, 0);
    expect(storage.writesStarted, 1);
    // A storage error cannot undo this session's result or break startup.
    await tester.pump(const Duration(milliseconds: 1200));
    expect(tester.takeException(), isNull);
    expect(find.text(_aniList), findsOneWidget);
    expect(malArtworkUnreachable.value, isTrue);
  });

  testWidgets('a slow DNS answer never opens a client after timeout', (
    tester,
  ) async {
    // A previous split write may have set reachability without a timestamp.
    final storage = _Storage(unreachable: true);
    final probe = _Probe(dns: const Duration(seconds: 2));
    await tester.pumpWidget(_app(storage, probe));

    expect(await _firstArtwork(tester, _aniList), 1500);
    await tester.pump(const Duration(milliseconds: 500));
    expect(probe.lookupCalls, 1);
    expect(probe.clients, 0);
    expect(storage.writesStarted, 0);
    expect(malArtworkUnreachable.value, isTrue);
  });

  testWidgets('a late negative header result cannot update or persist', (
    tester,
  ) async {
    final storage = _Storage();
    final probe = _Probe(
      dns: _step,
      open: _step,
      headers: const Duration(seconds: 2),
      failHeaders: true,
    );
    await tester.pumpWidget(_app(storage, probe));
    expect(await _firstArtwork(tester, _aniList), 1500);
    expect(probe.headerWaits, 1);
    expect(probe.forcedCloses, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(storage.writesStarted, 0);
    expect(malArtworkUnreachable.value, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'blackholed HEAD gives the native Home rail a temporary alternate',
    (tester) async {
      final storage = _Storage();
      final probe = _Probe(open: const Duration(seconds: 4));
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final provider = AnimeWitcherNativeProvider(
        dio,
        SettingsRepository(storage),
      );
      const title = 'Art startup fixture';
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            final path = request.uri.path;
            final data = switch (path) {
              String() when path.endsWith('/Settings/constants') => {
                'fields': {
                  'search_settings': {
                    'mapValue': {
                      'fields': {
                        'app_id_v3': {'stringValue': 'ARTFIXTURE'},
                        'api_key': {'stringValue': 'fixture-key'},
                        'is_search_active': {'booleanValue': true},
                      },
                    },
                  },
                },
              },
              String() when path.endsWith('/Settings/home_sections2') => {
                'fields': {
                  'sections': {
                    'arrayValue': {
                      'values': [
                        {
                          'mapValue': {
                            'fields': {
                              'title': {'stringValue': title},
                              'type': {'stringValue': 'list'},
                              'index_name': {'stringValue': 'series'},
                              'hits_per_page': {'integerValue': '10'},
                            },
                          },
                        },
                      ],
                    },
                  },
                },
              },
              '/1/indexes/series/query' => {
                'hits': [
                  {
                    'objectID': 'startup-art-fixture',
                    'name': 'Startup poster',
                    'poster': {'large': _mal, 'medium': _mal},
                    'poster_url_aniList': _aniList,
                  },
                ],
                'nbPages': 1,
              },
              _ => throw StateError('Unexpected catalogue path: $path'),
            };
            handler.resolve(
              Response<Object?>(
                requestOptions: request,
                statusCode: 200,
                data: data,
              ),
            );
          },
        ),
      );
      await tester.pumpWidget(
        _app(
          storage,
          probe,
          application: Directionality(
            textDirection: TextDirection.ltr,
            child: Builder(
              builder: (_) => FutureBuilder(
                future: provider.getHome(),
                builder: (_, snapshot) => Text(
                  snapshot.data?[title]?.single.posterUrl ??
                      (snapshot.error?.toString() ?? 'loading catalog'),
                ),
              ),
            ),
          ),
        ),
      );
      await _firstArtwork(tester, _aniList);
      expect(probe.forcedCloses, 1);
      expect(storage.probedAt, isNull);
      expect(storage.writesStarted, 0);
      expect(artworkFallbackEnabled.value, isFalse);
      expect(find.text(_mal), findsNothing);

      // A restart before the old request completes reseeds from the storage
      // default. The new, immediately reachable probe restores the MAL choice.
      await tester.pumpWidget(const SizedBox.shrink());
      final reachable = _Probe();
      await tester.pumpWidget(_app(storage, reachable));
      await _firstArtwork(tester, _mal);
      expect(storage.writesFinished, 1);
      expect(storage.unreachable, isFalse);
      await tester.pump(const Duration(seconds: 4));
      expect(probe.headerWaits, 0);
      expect(storage.writesStarted, 1);
      expect(malArtworkUnreachable.value, isFalse);
    },
  );

  testWidgets('cached reachable results survive an inconclusive refresh', (
    tester,
  ) async {
    final storage = _Storage(
      probedAt: DateTime.now().subtract(const Duration(hours: 7)),
    );
    final probe = _Probe(headers: const Duration(seconds: 4));
    await tester.pumpWidget(_app(storage, probe));
    await tester.pump();
    expect(find.text(_mal), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(probe.forcedCloses, 1);
    expect(storage.writesStarted, 0);
    expect(malArtworkUnreachable.value, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(storage.writesStarted, 0);
  });

  testWidgets('a known block seeds launch while background refresh runs', (
    tester,
  ) async {
    final storage = _Storage(probedAt: DateTime.now(), unreachable: true);
    final probe = _Probe(headers: const Duration(milliseconds: 500));
    await tester.pumpWidget(_app(storage, probe));
    // One frame allows the asynchronous storage initialization. There is no
    // advance of the probe's fake clock before the first shell paint.
    await tester.pump();
    expect(find.text(_aniList), findsOneWidget);
    expect(probe.lookupCalls, 1);
    expect(probe.headerWaits, 1);
    expect(storage.writesStarted, 0);
    await tester.pump(const Duration(milliseconds: 500));
    expect(probe.forcedCloses, 1);
    expect(storage.writesFinished, 1);
    expect(storage.unreachable, isFalse);
  });

  testWidgets('a recent known reachable result makes no network probe', (
    tester,
  ) async {
    final storage = _Storage(probedAt: DateTime.now());
    final probe = _Probe();
    await tester.pumpWidget(_app(storage, probe));
    await tester.pump();
    expect(find.text(_mal), findsOneWidget);
    expect(probe.lookupCalls, 0);
    expect(storage.writesStarted, 0);
  });

  testWidgets('a disposed startup may not seed or write after a late answer', (
    tester,
  ) async {
    final oldStorage = _Storage();
    final oldProbe = _Probe(
      headers: const Duration(milliseconds: 500),
      failHeaders: true,
    );
    await tester.pumpWidget(_app(oldStorage, oldProbe));
    await tester.pump(_step);
    expect(oldProbe.headerWaits, 1);
    await tester.pumpWidget(const SizedBox.shrink());

    final newStorage = _Storage(probedAt: DateTime.now());
    final newProbe = _Probe();
    await tester.pumpWidget(_app(newStorage, newProbe));
    await tester.pump();
    expect(find.text(_mal), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
    expect(oldProbe.forcedCloses, 1);
    expect(oldStorage.writesStarted, 0);
    expect(newStorage.writesStarted, 0);
    expect(malArtworkUnreachable.value, isFalse);
  });

  testWidgets('disposed storage initialization cannot replace a new seed', (
    tester,
  ) async {
    final storage = _Storage(
      initDelay: const Duration(milliseconds: 500),
      unreachable: true,
    );
    final probe = _Probe();
    await tester.pumpWidget(_app(storage, probe));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(_app(_Storage(probedAt: DateTime.now()), _Probe()));
    await tester.pump();
    expect(find.text(_mal), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
    expect(probe.lookupCalls, 0);
    expect(storage.writesStarted, 0);
    expect(malArtworkUnreachable.value, isFalse);
  });

  test(
    'reachability and its timestamp become visible together in Hive',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'aw-artwork-reachability-',
      );
      Hive.init(dir.path);
      addTearDown(() async {
        await Hive.close();
        await dir.delete(recursive: true);
      });
      const name = 'artwork_reachability';
      final box = await Hive.openBox<dynamic>(name);
      final storage = StorageService()..debugBindSettingsBox(box);
      expect(storage.malArtworkProbedAt(), isNull);
      final first = storage.setMalArtworkUnreachable(true);
      expect(storage.isMalArtworkUnreachable(), isTrue);
      expect(storage.malArtworkProbedAt(), isNotNull);
      final newest = storage.setMalArtworkUnreachable(false);
      await Future.wait([first, newest]);
      await box.close();
      final reopened = StorageService()
        ..debugBindSettingsBox(await Hive.openBox<dynamic>(name));
      expect(reopened.isMalArtworkUnreachable(), isFalse);
      expect(reopened.malArtworkProbedAt(), isNotNull);
    },
  );
}
