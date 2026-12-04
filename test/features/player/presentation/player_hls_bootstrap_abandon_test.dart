import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/item_provider_resolution.dart';
import 'package:animewitcher/core/services/local_proxy_service.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/features/player/presentation/player_controller_base.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:media_kit/media_kit.dart' as mk;

const _old = 'https://fixture.invalid/retired/master.m3u8';
const _newHls = 'https://fixture.invalid/current/master.m3u8';
const _newMp4 = 'https://fixture.invalid/current/main.mp4';
const _noCookie = 'https://fixture.invalid/public/master.m3u8';
const _failure = 'https://fixture.invalid/fallback/master.m3u8';
const _cookie = 'fixture_cookie=synthetic';
const _prefix = '#EXTM3U\n';
const _mediaPlaylist = '''
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Arabic",LANGUAGE="ar",DEFAULT=YES,AUTOSELECT=YES,URI="arabic.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Japanese",LANGUAGE="ja",DEFAULT=NO,AUTOSELECT=YES,URI="japanese.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=200000,AUDIO="aud"
video.m3u8
''';
final _obsoleteTail = '# ${'x' * 12288}\n$_mediaPlaylist';

StreamResult _source(String url, {bool cookie = false}) => StreamResult(
  url: url,
  source: url,
  headers: cookie ? const {'Cookie': _cookie} : null,
);

final class _HeldBody {
  _HeldBody(this.request) {
    body = StreamController<List<int>>(
      onListen: () {
        listening = true;
        scheduleMicrotask(() {
          _send(_prefix);
          entered.complete();
        });
      },
      onCancel: () {
        listening = false;
        subscriptionEnds++;
      },
    );
    if (request case http.Abortable(:final abortTrigger?)) {
      unawaited(
        abortTrigger.then((_) {
          if (finished) return;
          abortSignals++;
          body.addError(http.RequestAbortedException(request.url));
          finished = true;
          unawaited(body.close());
        }),
      );
    }
  }

  final http.BaseRequest request;
  final entered = Completer<void>();
  late final StreamController<List<int>> body;
  bool listening = false;
  bool finished = false;
  bool retired = false;
  int subscriptionEnds = 0;
  int abortSignals = 0;
  int bytesAfterRetirement = 0;
  int bytesOfferedAfterRetirement = 0;

  http.StreamedResponse response() => http.StreamedResponse(
    body.stream.transform(
      StreamTransformer<List<int>, List<int>>.fromHandlers(
        handleData: (bytes, sink) {
          if (retired) bytesAfterRetirement += bytes.length;
          sink.add(bytes);
        },
      ),
    ),
    200,
    headers: {'content-type': 'application/vnd.apple.mpegurl; charset=utf-8'},
  );

  void _send(String data) {
    if (!finished) body.add(Uint8List.fromList(utf8.encode(data)));
  }

  void release(String suffix) {
    if (retired) bytesOfferedAfterRetirement += utf8.encode(suffix).length;
    if (finished) return;
    _send(suffix);
    finished = true;
    unawaited(body.close());
  }
}

final class _Probe {
  final held = <_HeldBody>[];
  final requests = <http.BaseRequest>[];
  final clients = <_Client>[];
  final unexpected = <String>[];
  final accepted = <String, Completer<_HeldBody>>{};

  Future<_HeldBody> waitFor(String url) async {
    final entry = accepted.putIfAbsent(url, Completer<_HeldBody>.new);
    final request = await entry.future.timeout(const Duration(seconds: 4));
    await request.entered.future.timeout(const Duration(seconds: 4));
    return request;
  }

  http.Client create() {
    final client = _Client(this);
    clients.add(client);
    return client;
  }

  void cleanup() {
    for (final entry in held) {
      entry.release(_mediaPlaylist);
    }
    for (final client in clients) {
      client.close();
    }
  }
}

final class _Client extends http.BaseClient {
  _Client(this.probe);
  final _Probe probe;
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    probe.requests.add(request);
    final url = request.url.toString();
    if (request.method == 'GET' && (url == _old || url == _newHls)) {
      final reply = _HeldBody(request);
      probe.held.add(reply);
      final entered = probe.accepted.putIfAbsent(url, Completer<_HeldBody>.new);
      if (entered.isCompleted) {
        probe.unexpected.add('duplicate $url');
      } else {
        entered.complete(reply);
      }
      return reply.response();
    }
    if (request.method == 'GET' && url == _failure) {
      return http.StreamedResponse(
        Stream.value(utf8.encode('fixture outage')),
        503,
      );
    }
    // A hard fake: no HTTP request can escape through this adapter.
    probe.unexpected.add('${request.method} $url');
    return http.StreamedResponse(const Stream.empty(), 500);
  }

  @override
  void close() {
    closed = true;
  }
}

final class _Player extends Fake implements mk.Player {
  final positions = StreamController<Duration>.broadcast(sync: true);
  final durations = StreamController<Duration>.broadcast(sync: true);
  final buffering = StreamController<bool>.broadcast(sync: true);
  final completion = StreamController<bool>.broadcast(sync: true);
  final opened = <String>[];
  final seeks = <Duration>[];
  int plays = 0;
  int pauses = 0;
  mk.PlayerState snapshot = const mk.PlayerState(
    duration: Duration(minutes: 2),
  );

  @override
  mk.PlayerState get state => snapshot;
  @override
  mk.PlatformPlayer? get platform => null;
  @override
  mk.PlayerStream get stream => _Streams(
    positions.stream,
    durations.stream,
    buffering.stream,
    completion.stream,
  );
  @override
  Future<void> open(mk.Playable playable, {bool play = true}) async {
    opened.add((playable as mk.Media).uri);
    snapshot = snapshot.copyWith(
      position: Duration.zero,
      playing: play,
      buffering: false,
    );
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    advance(position);
  }

  @override
  Future<void> play() async {
    plays++;
    snapshot = snapshot.copyWith(playing: true);
  }

  @override
  Future<void> pause() async {
    pauses++;
    snapshot = snapshot.copyWith(playing: false);
  }

  void advance(Duration position) {
    snapshot = snapshot.copyWith(position: position);
    positions.add(position);
  }

  void buffer(bool value) {
    snapshot = snapshot.copyWith(buffering: value);
    buffering.add(value);
  }

  @override
  Future<void> setSubtitleTrack(mk.SubtitleTrack track) async {}

  Future<void> close() async {
    await positions.close();
    await durations.close();
    await buffering.close();
    await completion.close();
  }
}

final class _Streams extends Fake implements mk.PlayerStream {
  _Streams(this.position, this.duration, this.buffering, this.completed);
  @override
  final Stream<Duration> position;
  @override
  final Stream<Duration> duration;
  @override
  final Stream<bool> buffering;
  @override
  final Stream<bool> completed;
  @override
  Stream<bool> get playing => const Stream.empty();
  @override
  Stream<double> get rate => const Stream.empty();
  @override
  Stream<String> get error => const Stream.empty();
  @override
  Stream<mk.PlayerLog> get log => const Stream.empty();
  @override
  Stream<mk.Track> get track => const Stream.empty();
}

final class _Settings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
}

final class _Preferences extends Fake implements SettingsRepository {
  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      key == 'player_skip_segments' ? false as T : defaultValue;
}

final class _History extends Fake implements HistoryRepository {
  @override
  int getPosition(String url) => 0;

  @override
  List<HistoryItem> getContinueWatching() => const [];

  @override
  Future<void> saveContinueWatchingProgress(
    MultimediaItem item,
    int position,
    int duration, {
    String? lastStreamUrl,
    String? lastEpisodeUrl,
    int? season,
    int? episode,
    String? episodeTitle,
    String? episodeServerName,
    String? episodeServerNumber,
    String? episodePosterUrl,
  }) async {}
}

const _channel = MethodChannel('dev.fluttercommunity.plus/connectivity');
const _status = MethodChannel('dev.fluttercommunity.plus/connectivity_status');

final class _Route {
  _Route() {
    scope = ProviderContainer(
      overrides: [
        settingsRepositoryProvider.overrideWithValue(_Preferences()),
        historyRepositoryProvider.overrideWithValue(_History()),
        playerSettingsProvider.overrideWith(_Settings.new),
        itemSourceProvider('Local').overrideWithValue(null),
      ],
    );
    controller = scope.read(playerControllerProvider.notifier);
  }

  final _Probe probe = _Probe();
  final players = <_Player>[];
  late final ProviderContainer scope;
  late final PlayerController controller;
  _Player? current;

  _Player newPlayer() {
    final player = _Player();
    players.add(player);
    return player;
  }

  Future<void> start(_Player player, StreamResult source) async {
    current = player;
    await scope.read(playerSettingsProvider.future);
    final item = MultimediaItem.fromJson({
      'title': 'Fixture ordinary playback',
      'url': 'https://fixture.invalid/catalog/episode',
      'posterUrl': '',
      'provider': 'Local',
      'type': 'movie',
    });
    expect(item.contentType, MultimediaContentType.movie);
    await controller.init(
      player: player,
      item: item,
      videoUrl: source.url,
      selectedSource: source,
    );
  }

  Future<void> cleanup() async {
    controller.disposeController(player: current);
    probe.cleanup();
    await Future<void>.delayed(Duration.zero);
    scope.dispose();
    for (final player in players) {
      await player.close();
    }
  }
}

Future<void> _turn() => Future<void>.delayed(Duration.zero);

Future<void> _confirmPlaying(
  _Route route,
  _Player player,
  String source,
) async {
  player.advance(const Duration(seconds: 3));
  await _turn();
  expect(route.controller.hasConfirmedPlaybackFrame, isTrue);
  expect(route.controller.currentState.currentStream?.url, source);
  expect(route.controller.currentState.uiPhase.kind, PlaybackUiPhaseKind.idle);
}

Future<String> _downloadLocalPlaylist(String playerUrl) async {
  final uri = Uri.parse(playerUrl);
  // Only the app's already-bound local generated-playlist endpoint. Its child
  // URLs are inspected as data and never fetched.
  expect(uri.host, '127.0.0.1');
  expect(uri.port, LocalProxyService.instance.port);
  expect(uri.path, endsWith('.m3u8'));
  expect(uri.path, isNot('/proxy'));
  expect(uri.query, isEmpty);
  final io = HttpClient();
  try {
    final request = await io.getUrl(uri);
    final result = await request.close();
    expect(result.statusCode, 200);
    return await utf8.decoder.bind(result).join();
  } finally {
    io.close(force: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method != 'check') return null;
      return <String>['wifi'];
    });
    messenger.setMockMethodCallHandler(_status, (call) async => null);
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    await LocalProxyService.instance.startServer();
    expect(LocalProxyService.instance.port, greaterThan(0));
    addTearDown(LocalProxyService.instance.shutdown);
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, null);
    messenger.setMockMethodCallHandler(_status, null);
  });

  test('obsolete master stops after real manual switch to MP4', () async {
    final route = _Route();
    addTearDown(route.cleanup);
    final player = route.newPlayer();
    await http.runWithClient(() async {
      var initialDone = false;
      final initial = route.start(player, _source(_old, cookie: true)).then((
        _,
      ) {
        initialDone = true;
      });
      final first = await route.probe.waitFor(_old);
      expect(first.request.headers['cookie'], _cookie);
      final initialSession = route.controller.currentState.sourceSessionId;
      expect(player.opened, isEmpty);
      expect(route.controller.hasConfirmedPlaybackFrame, isFalse);
      first.retired = true;
      final switched = await route.controller.switchToSource(_source(_newMp4));
      expect(switched, isTrue);
      expect(
        route.controller.currentState.sourceSessionId,
        isNot(initialSession),
      );
      expect(player.opened, [_newMp4]);
      await _confirmPlaying(route, player, _newMp4);

      await initial.timeout(const Duration(seconds: 4));
      expect(initialDone, isTrue);
      expect(first.listening, isFalse);
      expect(first.abortSignals, 1);
      expect(first.subscriptionEnds, 1);
      first.release(_obsoleteTail);
      await _turn();
      expect(first.bytesAfterRetirement, 0);
      expect(
        first.bytesOfferedAfterRetirement,
        utf8.encode(_obsoleteTail).length,
      );
      expect(player.opened, [_newMp4]);
      expect(route.controller.currentState.currentStream?.url, _newMp4);
      expect(route.probe.unexpected, isEmpty);
      expect(route.probe.requests.map((r) => r.url.toString()), [_old]);
      print(
        'HLS_CANDIDATE_SWITCH obsoleteBytes=${first.bytesAfterRetirement} '
        'offered=${first.bytesOfferedAfterRetirement} oldPendingAfterSwitch=0 '
        'newOpens=1 staleOpens=0',
      );
    }, route.probe.create);
  });

  test('closed-route master stops without interrupting an independent reopen', () async {
    final route = _Route();
    addTearDown(route.cleanup);
    final oldPlayer = route.newPlayer();
    final newPlayer = route.newPlayer();
    await http.runWithClient(() async {
      var oldDone = false;
      final old = route.start(oldPlayer, _source(_old, cookie: true)).then((_) {
        oldDone = true;
      });
      final previous = await route.probe.waitFor(_old);
      final oldSession = route.controller.currentState.sourceSessionId;
      previous.retired = true;
      route.controller.disposeController(player: oldPlayer);
      final reopened = route.start(newPlayer, _source(_newHls, cookie: true));
      final current = await route.probe.waitFor(_newHls);
      expect(route.controller.currentState.sourceSessionId, isNot(oldSession));
      expect(newPlayer.opened, isEmpty);
      expect(route.probe.clients, hasLength(2));
      expect(current.listening, isTrue);
      expect(current.request.headers['cookie'], _cookie);

      // A late second teardown from the old player cannot abort the new GET.
      route.controller.disposeController(player: oldPlayer);
      await old.timeout(const Duration(seconds: 4));
      expect(oldDone, isTrue);
      expect(previous.listening, isFalse);
      expect(previous.abortSignals, 1);
      expect(previous.subscriptionEnds, 1);
      previous.release(_obsoleteTail);
      await _turn();
      expect(previous.bytesAfterRetirement, 0);
      expect(
        previous.bytesOfferedAfterRetirement,
        utf8.encode(_obsoleteTail).length,
      );
      expect(oldPlayer.opened, isEmpty);
      expect(route.probe.clients.map((c) => c.closed), [true, false]);
      expect(current.listening, isTrue);
      expect(current.subscriptionEnds, 0);
      expect(current.abortSignals, 0);

      current.release(_mediaPlaylist);
      await reopened.timeout(const Duration(seconds: 4));
      expect(newPlayer.opened, hasLength(1));
      final playlist = await _downloadLocalPlaylist(newPlayer.opened.single);
      final children = <String>[
        for (final match in RegExp(
          r'http://127\.0\.0\.1:[^"\n ]+',
        ).allMatches(playlist))
          Uri.parse(match.group(0)!).queryParameters['url']!,
      ];
      expect(children, [
        'https://fixture.invalid/current/arabic.m3u8',
        'https://fixture.invalid/current/japanese.m3u8',
        'https://fixture.invalid/current/video.m3u8',
      ]);
      expect(playlist, contains('NAME="Arabic",LANGUAGE="ar",DEFAULT=YES'));
      expect(playlist, contains('NAME="Japanese",LANGUAGE="ja",DEFAULT=NO'));
      await _confirmPlaying(route, newPlayer, _newHls);
      expect(route.probe.unexpected, isEmpty);
      expect(route.probe.requests.map((r) => r.url.toString()), [
        _old,
        _newHls,
      ]);
      print(
        'HLS_CANDIDATE_CLOSE obsoleteBytes=${previous.bytesAfterRetirement} '
        'offered=${previous.bytesOfferedAfterRetirement} oldPendingAfterClose=0 '
        'liveRequestSurvived=1 currentChildren=3 staleOpens=0',
      );
    }, route.probe.create);
  });

  test('current 503 stays on the established full-proxy fallback', () async {
    final route = _Route();
    addTearDown(route.cleanup);
    final player = route.newPlayer();
    await http.runWithClient(() async {
      await route.start(player, _source(_failure, cookie: true));
      final proxy = Uri.parse(player.opened.single);
      expect(proxy.host, '127.0.0.1');
      expect(proxy.port, LocalProxyService.instance.port);
      expect(proxy.path, '/proxy');
      expect(proxy.queryParameters['url'], _failure);
      expect(route.probe.requests.map((r) => r.url.toString()), [_failure]);
      expect(route.probe.unexpected, isEmpty);
      await _confirmPlaying(route, player, _failure);
    }, route.probe.create);
  });

  test(
    'real IOClient aborts before headers and preserves current redirect',
    () async {
      final route = _Route();
      addTearDown(route.cleanup);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final origin = 'http://127.0.0.1:${server.port}';
      const oldPath = '/held/master.m3u8';
      const entryPath = '/entry/master.m3u8';
      const destinationPath = '/redirected/master.m3u8';
      final heldBeforeHeaders = Completer<void>();
      final paths = <String>[];
      final cookies = <String?>[];
      final extraHeaders = <String?>[];
      server.listen((request) {
        final path = request.uri.path;
        paths.add(path);
        cookies.add(request.headers.value('cookie'));
        extraHeaders.add(request.headers.value('x-hls-fixture'));
        if (path == oldPath) {
          // Never send headers. The real old init must unwind before teardown.
          heldBeforeHeaders.complete();
          return;
        }
        final response = request.response;
        if (path == entryPath) {
          response.statusCode = HttpStatus.found;
          response.headers.set(HttpHeaders.locationHeader, destinationPath);
        } else if (path == destinationPath) {
          response.headers.contentType = ContentType(
            'application',
            'vnd.apple.mpegurl',
            charset: 'utf-8',
          );
          response.write(_prefix + _mediaPlaylist);
        } else {
          response.statusCode = HttpStatus.notFound;
        }
        unawaited(response.close().then<void>((_) {}));
      });

      StreamResult source(String path) => StreamResult(
        url: origin + path,
        source: origin + path,
        headers: const {'Cookie': _cookie, 'X-Hls-Fixture': 'request-parity'},
      );
      final player = route.newPlayer();
      await http.runWithClient(() async {
        final old = route.start(player, source(oldPath));
        await heldBeforeHeaders.future.timeout(const Duration(seconds: 4));
        expect(player.opened, isEmpty);
        expect(
          await route.controller.switchToSource(source(entryPath)),
          isTrue,
        );
        await old.timeout(const Duration(seconds: 4));
        expect(paths, [oldPath, entryPath, destinationPath]);
        expect(cookies, [_cookie, _cookie, _cookie]);
        expect(extraHeaders, List.filled(3, 'request-parity'));

        final playlist = await _downloadLocalPlaylist(player.opened.single);
        final children = <String>[
          for (final match in RegExp(
            r'http://127\.0\.0\.1:[^"\n ]+',
          ).allMatches(playlist))
            Uri.parse(match.group(0)!).queryParameters['url']!,
        ];
        // Existing behavior uses the original URL as the rendition base.
        expect(children, [
          '$origin/entry/arabic.m3u8',
          '$origin/entry/japanese.m3u8',
          '$origin/entry/video.m3u8',
        ]);
        await _confirmPlaying(route, player, origin + entryPath);
        print('HLS_REAL_IO retiredBeforeHeaders=1 redirectHops=1 childUrls=3');
      }, () => IOClient(HttpClient()..findProxy = (_) => 'DIRECT'));
    },
  );

  test('ordinary no-cookie HLS opens without bootstrap GET', () async {
    final route = _Route();
    addTearDown(route.cleanup);
    final player = route.newPlayer();
    await http.runWithClient(() async {
      await route.start(player, _source(_noCookie));
      expect(player.opened, [_noCookie]);
      expect(route.probe.requests, isEmpty);
      await _confirmPlaying(route, player, _noCookie);
    }, route.probe.create);
  });
}
