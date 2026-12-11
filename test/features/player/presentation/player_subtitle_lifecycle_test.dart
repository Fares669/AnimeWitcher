import 'dart:async';
import 'dart:collection';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/features/player/presentation/player_controller_base.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:media_kit/media_kit.dart' as media;
import 'package:video_view/video_view.dart' as vv;

part 'player_rate_lifecycle_cases.dart';

class _ReadCountSubtitle extends SubtitleFile {
  _ReadCountSubtitle(String url) : super(url: url, label: 'Arabic', lang: 'ar');
  int urlReads = 0;

  @override
  String get url {
    urlReads++;
    return super.url;
  }
}

class _CountedSubtitle extends SubtitleFile {
  _CountedSubtitle(String url, String label, String? language)
    : super(url: url, label: label, lang: language);

  int urlReads = 0;

  @override
  String get url {
    urlReads++;
    return super.url;
  }
}

class _Player extends Fake implements media.Player {
  final tracks = StreamController<media.Track>.broadcast(sync: true);
  late final trackEvents = _CountedStream(tracks.stream);
  final positions = StreamController<Duration>.broadcast(sync: true);
  final selections = <media.SubtitleTrack>[];
  final audioSelections = <media.AudioTrack>[];
  final errors = StreamController<String>.broadcast(sync: true);
  final rates = StreamController<double>.broadcast(sync: true);
  final rateWrites = <double>[];
  final gainWrites = <double>[];
  final opens = <String>[];
  media.PlayerState value = const media.PlayerState(
    tracks: media.Tracks(subtitle: [media.SubtitleTrack('1', 'Arabic', 'ar')]),
  );
  bool disposed = false;
  int stateReads = 0;
  Completer<void>? pendingSelection;

  @override
  media.PlayerState get state {
    stateReads++;
    return value;
  }
  @override
  media.PlatformPlayer? get platform => null;
  @override
  media.PlayerStream get stream =>
      _Streams(trackEvents, positions.stream, errors.stream, rates.stream);
  @override
  Future<void> open(media.Playable playable, {bool play = true}) async {
    opens.add((playable as media.Media).uri);
  }

  @override
  Future<void> setAudioTrack(media.AudioTrack track) async {
    audioSelections.add(track);
  }

  @override
  Future<void> setSubtitleTrack(media.SubtitleTrack track) async {
    selections.add(track);
    if (disposed) throw AssertionError('[Player] has been disposed');
    await pendingSelection?.future;
    value = value.copyWith(track: value.track.copyWith(subtitle: track));
  }

  @override
  Future<void> setRate(double rate) async {
    rateWrites.add(rate);
    value = value.copyWith(rate: rate);
    rates.add(rate);
  }

  @override
  Future<void> setVolume(double volume) async {
    gainWrites.add(volume);
    value = value.copyWith(volume: volume);
  }

  void confirmPlayback() {
    value = value.copyWith(position: const Duration(seconds: 1));
    positions.add(value.position);
  }

  Future<void> close() async {
    await tracks.close();
    await positions.close();
    await errors.close();
    await rates.close();
  }
}

class _Streams extends Fake implements media.PlayerStream {
  _Streams(this.track, this.position, this.error, this.rate);
  @override
  final Stream<media.Track> track;
  @override
  final Stream<Duration> position;
  @override
  Stream<Duration> get duration => const Stream.empty();
  @override
  Stream<bool> get playing => const Stream.empty();
  @override
  Stream<bool> get completed => const Stream.empty();
  @override
  Stream<bool> get buffering => const Stream.empty();
  @override
  final Stream<double> rate;
  @override
  final Stream<String> error;
  @override
  Stream<media.PlayerLog> get log => const Stream.empty();
}

class _CountedStream<T> extends Stream<T> {
  _CountedStream(this._stream);

  final Stream<T> _stream;
  int listens = 0;

  @override
  bool get isBroadcast => _stream.isBroadcast;

  @override
  StreamSubscription<T> listen(
    void Function(T)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    listens++;
    return _stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }
}

class _CountedAudio extends ListBase<media.AudioTrack> {
  _CountedAudio(this._tracks);

  final List<media.AudioTrack> _tracks;
  int reads = 0;

  @override
  int get length => _tracks.length;
  @override
  set length(int _) => throw UnsupportedError('Read-only test tracks');
  @override
  media.AudioTrack operator [](int index) {
    reads++;
    return _tracks[index];
  }

  @override
  void operator []=(int index, media.AudioTrack value) =>
      throw UnsupportedError('Read-only test tracks');
}

class _Settings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
}

class _History extends Fake implements HistoryRepository {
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProviderContainer container;
  late PlayerController controller;
  final players = <_Player>[];

  setUp(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
      (_) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => '/nonexistent/player-subtitle-tests',
    );
    container = ProviderContainer(
      overrides: [
        playerControllerProvider.overrideWith(_RateController.new),
        playerSettingsProvider.overrideWith(_RateSettings.new),
        historyRepositoryProvider.overrideWithValue(_History()),
      ],
    );
    controller = container.read(playerControllerProvider.notifier);
  });
  tearDown(() async {
    container.dispose();
    for (final player in players) {
      await player.close();
    }
    players.clear();
  });

  group('rate ownership', () {
    _registerRateCases(() => container, () => controller, players);
  });

  Future<_Player> start({
    String name = 'original',
    List<SubtitleFile>? subtitles,
  }) async {
    final player = _Player();
    players.add(player);
    await controller.init(
      player: player,
      item: MultimediaItem(
        title: 'Saved movie',
        url: name,
        posterUrl: '',
        contentType: MultimediaContentType.movie,
        provider: 'Remote',
      ),
      videoUrl: 'https://video.test/$name.mp4',
      selectedSource: StreamResult(
        url: 'https://video.test/$name.mp4',
        source: 'Selected',
        subtitles: subtitles,
      ),
    );
    player.confirmPlayback();
    return player;
  }

  testWidgets('device volume skips unchanged media engine unity gain', (
    tester,
  ) async {
    final player = await start();
    final messenger = tester.binding.defaultBinaryMessenger;
    final volumeWrites = <double>[];
    messenger.setMockMethodCallHandler(FlutterVolumeController.methodChannel, (
      call,
    ) async {
      expect(call.method, 'setVolume');
      volumeWrites.add(call.arguments['volume'] as double);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(
      FlutterVolumeController.methodChannel,
      null,
    ));
    try {
      final positions = [for (var i = 1; i <= 20; i++) i / 20];
      for (final position in positions) {
        expect(await controller.setVolumeLevel(position), position);
      }
      expect(volumeWrites, positions);
      debugPrint('PLAYBACK0864_GAIN_WRITES ${player.gainWrites.length}');
      expect(player.gainWrites, isEmpty);
      player.value = player.value.copyWith(volume: 45.0);
      expect(await controller.setVolumeLevel(0.7), 0.7);
      expect(player.gainWrites, [100.0]);
      expect(player.state.volume, 100.0);
      expect(volumeWrites.last, 0.7);
    } finally {
      controller.disposeController(player: player);
    }
  });

  testWidgets('playback speed publishes each real change once', (tester) async {
    final player = await start();
    final published = <double>[];
    final subscription = container.listen(
      playerControllerProvider,
      (_, next) => published.add(next.playbackSpeed),
    );
    final requests = [for (var i = 0; i < 10; i++) i.isEven ? 2.0 : 1.0];
    for (final rate in requests) {
      await controller.setPlaybackSpeed(rate);
    }
    debugPrint('PLAYBACK0836_STATE_PUBLICATIONS ${published.length}');
    expect(player.rateWrites, requests);
    expect(published, requests);

    // Independent backend updates still reach the controller and UI.
    player.rates.add(1.5);
    expect(published.last, 1.5);
    expect(container.read(playerControllerProvider).playbackSpeed, 1.5);
    subscription.close();
    controller.disposeController(player: player);
    await tester.pump();
  });


  testWidgets('reopening a source reuses unchanged ordered subtitle inventory', (
    tester,
  ) async {
    const url = 'https://video.test/original.mp4';
    final rows = [
      for (var i = 0; i < 24; i++)
        _CountedSubtitle('https://caption.test/${i % 12}.vtt', 'Caption $i', i.isEven ? 'ar' : null),
    ];
    final player = await start(subtitles: rows);
    final first = container.read(playerControllerProvider).externalSubtitles;
    Future<void> reopen() async {
      player.value = player.value.copyWith(position: Duration.zero);
      expect(
        await controller.switchToSource(
          StreamResult(url: url, source: 'Selected', subtitles: rows),
        ),
        isTrue,
      );
    }

    try {
      expect(first, orderedEquals(rows.take(12)));
      for (var i = 0; i < 8; i++) {
        await reopen();
        expect(container.read(playerControllerProvider).externalSubtitles, orderedEquals(rows.take(12)));
      }
      final reads = rows.fold(0, (total, subtitle) => total + subtitle.urlReads);
      debugPrintSynchronously('PLAYBACK0900_SUBTITLE_URL_READS $reads');
      final oldFirst = first.first;
      final replaced = _CountedSubtitle('https://caption.test/0.vtt', 'Revised label', 'en');
      rows[0] = replaced;
      await reopen();
      expect(container.read(playerControllerProvider).externalSubtitles.first, same(replaced));
      expect(first.first, same(oldFirst));
      rows.setAll(0, rows.reversed.toList());
      await reopen();
      expect(container.read(playerControllerProvider).externalSubtitles, orderedEquals(rows.take(12)));
      final extra = _CountedSubtitle('https://caption.test/extra.srt', 'Extra', null);
      rows.add(extra);
      await reopen();
      expect(container.read(playerControllerProvider).externalSubtitles.last, same(extra));
      rows.clear();
      await reopen();
      expect(container.read(playerControllerProvider).externalSubtitles, isEmpty);
      expect(reads, 48);
    } finally {
      controller.disposeController(player: player);
    }
  });

  testWidgets('repeat source switches retain the single subtitle publication', (
    tester,
  ) async {
    const url = 'https://video.test/original.mp4';
    final subtitle = SubtitleFile(
      url: 'https://caption.test/only.vtt',
      label: 'Arabic',
      lang: 'ar',
    );
    final rows = [subtitle];
    final player = await start(subtitles: rows);
    Future<void> reopen(List<SubtitleFile> input) async {
      player.value = player.value.copyWith(position: Duration.zero);
      expect(
        await controller.switchToSource(
          StreamResult(url: url, source: 'Selected', subtitles: input),
        ),
        isTrue,
      );
    }

    ProviderSubscription<List<SubtitleFile>>? watch;
    try {
      // Ordinary startup retains the same one-shot cost. Warm via the actual
      // source switch path before counting like-for-like reopen publications.
      expect(container.read(playerControllerProvider).externalSubtitles, [
        subtitle,
      ]);
      await reopen(rows);
      final previous = container
          .read(playerControllerProvider)
          .externalSubtitles;
      final opens = player.opens.length;
      var updates = 0;
      watch = container.listen(
        playerControllerProvider.select((value) => value.externalSubtitles),
        (_, _) => updates++,
      );
      for (var i = 0; i < 24; i++) {
        await reopen(i.isEven ? rows : [subtitle]);
        expect(container.read(playerControllerProvider).externalSubtitles, [
          subtitle,
        ]);
      }
      expect(player.opens.length, opens + 24);
      debugPrintSynchronously(
        'PLAYBACK_RESUME04_SINGLE_SUBTITLE_PUBLICATIONS $updates',
      );
      const stock = bool.fromEnvironment('PLAYBACK_RESUME04_BASELINE');
      expect(updates, stock ? 24 : 0);
      watch.close();
      watch = null;

      // Replace the same URL with a new label/language, resize the original
      // caller-owned list in both directions, and finally empty it.
      final revised = SubtitleFile(
        url: subtitle.url,
        label: 'Revised',
        lang: 'en',
      );
      rows[0] = revised;
      await reopen(rows);
      expect(
        container.read(playerControllerProvider).externalSubtitles.single,
        same(revised),
      );
      expect(previous.single, same(subtitle));
      final extra = SubtitleFile(
        url: 'https://caption.test/extra.srt',
        label: 'Extra',
      );
      rows.add(extra);
      await reopen(rows);
      expect(container.read(playerControllerProvider).externalSubtitles, [
        revised,
        extra,
      ]);
      rows.removeLast();
      await reopen(rows);
      expect(container.read(playerControllerProvider).externalSubtitles, [
        revised,
      ]);
      rows.clear();
      await reopen(rows);
      expect(
        container.read(playerControllerProvider).externalSubtitles,
        isEmpty,
      );
      expect(previous.single, same(subtitle));
    } finally {
      watch?.close();
      controller.disposeController(player: player);
    }
  });

  testWidgets('audio failover keeps rendition order and source', (
    tester,
  ) async {
    const auto = media.AudioTrack('auto', null, null);
    const off = media.AudioTrack('no', 'Default off', null);
    const laterOff = media.AudioTrack('no', 'Duplicate off', null);
    const first = media.AudioTrack('1', 'First', 'ja');
    const duplicate = media.AudioTrack('1', 'Duplicate', 'en');
    const second = media.AudioTrack('2', 'Second', 'en');
    const third = media.AudioTrack('3', 'Third', 'ar');
    final player = await start();
    const original = 'https://video.test/original.mp4';
    const replacement = 'https://video.test/replacement.mp4';

    _CountedAudio install(List<media.AudioTrack> audio) {
      final counted = _CountedAudio(audio);
      player.value = player.value.copyWith(
        tracks: media.Tracks(audio: counted),
      );
      return counted;
    }

    Future<void> switchSource(String url) async {
      // Do not carry the fake position forward into the seek-back path.
      player.value = player.value.copyWith(position: Duration.zero);
      expect(
        await controller.switchToSource(
          StreamResult(url: url, source: 'Mirror'),
        ),
        isTrue,
      );
    }

    final firstInventory = install([
      auto,
      off,
      first,
      duplicate,
      second,
      third,
    ]);
    player.errors.add('FFmpeg: ERROR DECODING AUDIO');
    expect(player.audioSelections.single, same(second));
    expect(player.opens, [original]);
    expect(player.value.position, const Duration(seconds: 1));
    // An immediate repeat is debounced, without examining the inventory again.
    final firstReads = firstInventory.reads;
    player.errors.add('FFmpeg: ERROR DECODING AUDIO');
    expect(firstInventory.reads, firstReads);
    expect(player.audioSelections, hasLength(1));

    await switchSource(replacement);
    final exhausted = install([auto, first, duplicate, off, laterOff]);
    player.errors.add('FFmpeg: ERROR DECODING AUDIO');
    expect(player.audioSelections.last, same(off));
    expect(player.opens, [original, replacement]);

    await switchSource(original);
    final recorded = install([auto, off, first, second, third]);
    // A track was actually selected and mpv then reports Off before the error.
    player.tracks.add(media.Track(audio: first));
    player.tracks.add(media.Track(audio: off));
    player.errors.add('FFmpeg: ERROR DECODING AUDIO');
    expect(player.audioSelections.last, same(second));
    expect(player.opens, [original, replacement, original]);

    final reads = [firstReads, exhausted.reads, recorded.reads];
    expect(player.audioSelections.map((track) => track.id), ['2', 'no', '2']);
    debugPrint('C25_AUDIO_TRACKS reads=$reads selections=2/no/2');
    const stock = bool.fromEnvironment('C25_STOCK');
    expect(reads, stock ? [8, 11, 4] : [5, 5, 4]);
  });

  testWidgets('auto subtitles reuse the route track subscription', (
    tester,
  ) async {
    final player = await start();
    final initialListens = player.trackEvents.listens;
    player.value = player.value.copyWith(position: Duration.zero);
    final sameRoute = await controller.switchToSource(
      const StreamResult(url: 'https://video.test/other.mp4', source: 'Mirror'),
    );
    expect(sameRoute, isTrue);
    debugPrint(
      'PLAYBACK0855_TRACK_LISTENS $initialListens/${player.trackEvents.listens}',
    );
    expect((initialListens, player.trackEvents.listens), (1, 1));
    player.tracks.add(player.state.track);
    await tester.pump();
    expect(player.selections.map((track) => track.id), ['1']);
    controller.disposeController(player: player);
    expect(player.tracks.hasListener, isFalse);
  });

  testWidgets('subtitle fallback still selects for the active source', (
    tester,
  ) async {
    final player = await start();
    await tester.pump(const Duration(seconds: 2));
    expect(player.selections.map((track) => track.id), ['1']);
  });

  for (final fromTrack in [false, true]) {
    testWidgets(
      'auto embedded subtitle uses one track snapshot from ${fromTrack ? 'track' : 'timer'}',
      (tester) async {
        final player = await start();
        const first = media.SubtitleTrack('2', 'Arabic', 'ar');
        const next = media.SubtitleTrack('3', 'English', 'en');
        player.value = player.value.copyWith(
          tracks: const media.Tracks(subtitle: [first, next]),
        );
        player.stateReads = 0;
        if (fromTrack) {
          player.tracks.add(player.value.track);
          await tester.pump();
        } else {
          await tester.pump(const Duration(seconds: 2));
        }
        expect(player.selections, hasLength(1));
        expect(player.selections.single, same(first));
        final reads = player.stateReads;
        debugPrint('PLAYBACK0935_EMBEDDED_SNAPSHOT track=$fromTrack reads=$reads');
        expect(reads, const bool.fromEnvironment('AW0935_STOCK') ? 3 : 1);
        await tester.pump(const Duration(seconds: 2));
        expect(player.selections, hasLength(1));
      },
    );
  }

  testWidgets('auto embedded subtitle keeps legacy prefixed identifiers', (
    tester,
  ) async {
    final player = await start();
    const aliased = media.SubtitleTrack('embedded:2', 'Fixture alias', 'ar');
    const resolved = media.SubtitleTrack('2', 'Actual track', 'ar');
    player.value = player.value.copyWith(
      tracks: const media.Tracks(subtitle: [aliased, resolved]),
    );
    await tester.pump(const Duration(seconds: 2));
    expect(player.selections, hasLength(1));
    expect(player.selections.single, same(resolved));
  });

  testWidgets(
    'route exit cancels delayed subtitle selection and its listener',
    (tester) async {
      final player = await start();
      controller.disposeController(player: player);
      player.disposed = true;
      expect(player.tracks.hasListener, isFalse);
      await tester.pump(const Duration(seconds: 3));
      expect(player.selections, isEmpty);
    },
  );

  testWidgets('provider disposal cancels delayed subtitle selection', (
    tester,
  ) async {
    final player = await start();
    container.dispose();
    player.disposed = true;
    expect(player.tracks.hasListener, isFalse);
    await tester.pump(const Duration(seconds: 3));
    expect(player.selections, isEmpty);
  });

  testWidgets('old route timeout cannot select on a replacement player', (
    tester,
  ) async {
    final old = await start();
    await tester.pump(const Duration(seconds: 1));
    controller.disposeController(player: old);
    old.disposed = true;
    final replacement = await start(name: 'replacement');
    await tester.pump(const Duration(seconds: 1));
    expect(replacement.selections, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(replacement.selections.map((track) => track.id), ['1']);
    expect(old.selections, isEmpty);
  });

  testWidgets('source replacement cancels the previous subtitle timeout', (
    tester,
  ) async {
    final player = await start();
    await tester.pump(const Duration(seconds: 1));
    player.value = player.value.copyWith(position: Duration.zero);
    expect(
      await controller.switchToSource(
        const StreamResult(
          url: 'https://video.test/replacement.mp4',
          source: 'Replacement',
        ),
      ),
      isTrue,
    );
    await tester.pump(const Duration(seconds: 1));
    expect(player.selections, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(player.selections.map((track) => track.id), ['1']);
  });

  testWidgets(
    'track readiness cancels the fallback while selection is pending',
    (tester) async {
      final player = await start();
      final pending = Completer<void>();
      player.pendingSelection = pending;
      player.tracks.add(player.state.track);
      await tester.pump();
      expect(player.selections, hasLength(1));
      await tester.pump(const Duration(seconds: 3));
      expect(player.selections, hasLength(1));
      pending.complete();
      await tester.pump();
    },
  );

  testWidgets('selection failure after route exit is handled as stale work', (
    tester,
  ) async {
    final player = await start();
    final pending = Completer<void>();
    player.pendingSelection = pending;
    player.tracks.add(player.state.track);
    await tester.pump();
    controller.disposeController(player: player);
    pending.completeError(AssertionError('[Player] has been disposed'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(player.selections, hasLength(1));
  });

  testWidgets(
    'active subtitle selection failures are safely handled',
    (tester) async {
      final player = await start();
      final pending = Completer<void>();
      player.pendingSelection = pending;
      player.tracks.add(player.state.track);
      await tester.pump();
      pending.completeError(
        StateError('active subtitle failure'),
        StackTrace.fromString(
          '#0 NativePlayer.setSubtitleTrack '
          '(package:media_kit/src/player/native/player/real.dart:1090:7)',
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(player.selections, hasLength(1));

    },
  );

  testWidgets('default external subtitle uses its resolved track directly', (
    tester,
  ) async {
    const url = 'https://video.test/subtitle.vtt?key=synthetic';
    final subtitle = _ReadCountSubtitle(url);
    final player = await start(subtitles: [subtitle]);
    try {
      subtitle.urlReads = 0;
      player.tracks.add(player.state.track);
      await tester.pump();
      final selected = player.selections.single;
      expect((selected.id, selected.title, selected.language), (url, 'Arabic', 'ar'));
      debugPrint('PLAYBACK0871_SUBTITLE_URL_READS ${subtitle.urlReads}');
      expect(subtitle.urlReads, 1);
    } finally {
      controller.disposeController(player: player);
    }
  });

  testWidgets('external subtitles still take precedence over embedded ones', (
    tester,
  ) async {
    final player = await start(
      subtitles: [
        SubtitleFile(
          url: 'https://video.test/subtitle.vtt',
          label: 'Arabic',
          lang: 'ar',
        ),
      ],
    );
    await tester.pump(const Duration(seconds: 2));
    expect(player.selections.single.id, 'https://video.test/subtitle.vtt');
    expect(player.selections.single.uri, isTrue);
  });

  testWidgets('an existing subtitle choice is preserved', (tester) async {
    final player = await start();
    player.value = player.value.copyWith(
      track: player.value.track.copyWith(
        subtitle: const media.SubtitleTrack('user-selected', 'English', 'en'),
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    expect(player.selections, isEmpty);
  });
}
