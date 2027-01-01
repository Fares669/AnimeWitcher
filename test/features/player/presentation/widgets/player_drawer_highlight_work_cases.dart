part of 'player_episode_drawer_focus_test.dart';

const _highlightStock = bool.fromEnvironment('C47_DRAWER_HIGHLIGHT_STOCK');
const _highlightFont = 'DrawerHighlightWorkReadex';

class _HighlightRows extends ListBase<DownloadItem> {
  _HighlightRows(Iterable<DownloadItem> items)
    : _items = List<DownloadItem>.unmodifiable(items);

  final List<DownloadItem> _items;
  int reads = 0;

  @override
  int get length => _items.length;

  @override
  set length(int _) => throw UnsupportedError('immutable snapshot');

  @override
  DownloadItem operator [](int index) {
    reads++;
    return _items[index];
  }

  @override
  void operator []=(int index, DownloadItem value) =>
      throw UnsupportedError('immutable snapshot');
}

class _HighlightDownloads extends DownloadsNotifier {
  _HighlightDownloads(this.initial);
  final List<DownloadItem> initial;

  @override
  Future<List<DownloadItem>> build() async => initial;

  void replace(List<DownloadItem> next) => state = AsyncData(next);
}

class _HighlightProgress extends Notifier<Map<String, DownloadProgressData>> {
  @override
  Map<String, DownloadProgressData> build() => const {};

  void replace(Map<String, DownloadProgressData> next) => state = next;
}

final _drawerHighlightProgress =
    NotifierProvider<_HighlightProgress, Map<String, DownloadProgressData>>(
      _HighlightProgress.new,
    );

class _HighlightHistory extends Fake implements HistoryRepository {
  final timelines = <String, ({int position, int duration})>{};

  @override
  ({int position, int duration}) getEpisodeTimeline(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => timelines[url] ?? (position: 0, duration: 100);
}

class _HighlightMarks extends Fake implements EpisodeWatchRepository {
  final watched = <String>{};

  @override
  bool isWatched(String mainUrl, Episode episode) =>
      watched.contains(episode.url);

  @override
  bool isWatchedFor(MultimediaItem item, Episode episode) =>
      watched.contains(episode.url);
}

class _HighlightLauncher extends DownloadLauncher {
  _HighlightLauncher(super.ref);
  final launches = <(MultimediaItem, String?, Episode?)>[];

  @override
  Future<void> launch(
    BuildContext context,
    MultimediaItem item, {
    String? episodeUrl,
    Episode? episode,
  }) async {
    launches.add((item, episodeUrl, episode));
  }
}

class _VirtualHighlightEpisode extends Episode {
  _VirtualHighlightEpisode()
    : super(name: 'Before hover', url: 'local:virtual-row', episode: 2, season: 1);

  String liveName = 'Before hover';

  @override
  String get name => liveName;
}

class _VirtualHighlightParent extends MultimediaItem {
  _VirtualHighlightParent(List<Episode> rows)
    : super(
        title: 'Virtual parent',
        url: 'local:virtual-parent',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
        episodes: rows,
      );

  String liveProvider = 'original-provider';

  @override
  String get provider => liveProvider;
}

Finder _highlightRow(Episode episode) => find.ancestor(
  of: find.text(episode.name),
  matching: find.byWidgetPredicate(
    (w) => w.runtimeType.toString() == '_EpisodeRow',
  ),
);

Finder _highlightInside(Episode episode, Finder child) =>
    find.descendant(of: _highlightRow(episode), matching: child);

Finder _highlightThumbnail(Episode episode) => _highlightInside(
  episode,
  find.byWidgetPredicate(
    (w) => w.runtimeType.toString() == '_EpisodeThumbnail',
  ),
);

Finder _highlightAction(Episode episode) =>
    _highlightInside(episode, find.byType(EpisodeActionChip));

Finder _highlightDecoration(Episode episode) =>
    _highlightInside(episode, find.byType(AnimatedContainer));

FocusNode _highlightFocus(WidgetTester t, Episode episode) => Focus.maybeOf(
  t.element(find.text(episode.name)),
  createDependency: false,
)!;

BoxDecoration _highlightTarget(WidgetTester t, Episode episode) =>
    t.widget<AnimatedContainer>(_highlightDecoration(episode)).decoration!
        as BoxDecoration;

DownloadItem _highlightDownload(
  MultimediaItem item,
  Episode episode,
  String id, {
  TaskStatus status = TaskStatus.complete,
  double fraction = 1,
}) => DownloadItem(
  task: DownloadTaskPresentation(
    taskId: id,
    url: 'https://fixture.invalid/$id.mp4',
  ),
  item: item,
  episode: episode,
  trackingUrl: episode.url,
  logicalId: id,
  status: status,
  progress: fraction,
  timestamp: 1,
);

Future<String> _highlightPixels(WidgetTester t, _Fixture f) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(f.paint));
  return (await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return sha256.convert(bytes.buffer.asUint8List(
        bytes.offsetInBytes,
        bytes.lengthInBytes,
      )).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

class _HighlightTrace {
  _HighlightTrace(this.t, this.f, this.snapshot)
    : rows = [
        for (final ep in f.episodes) t.element(_highlightRow(ep)),
      ],
      thumbs = [
        for (final ep in f.episodes) t.element(_highlightThumbnail(ep)),
      ],
      origins = [
        for (final ep in f.episodes) t.renderObject(_highlightRow(ep)),
      ],
      nodes = [
        for (final ep in f.episodes) _highlightFocus(t, ep),
      ];

  final WidgetTester t;
  final _Fixture f;
  final _HighlightRows snapshot;
  final List<Element> rows;
  final List<Element> thumbs;
  final List<RenderObject> origins;
  final List<FocusNode> nodes;
  final frames = <String>[];
  final geometry = <String>[];
  int rowBuilds = 0;
  int thumbBuilds = 0;
  int reads = 0;

  Future<void> capture() async {
    // Focus is a navigation highlight, not selection of a new episode.
    for (var i = 0; i < f.episodes.length; i++) {
      final semantics = t.widget<Semantics>(_highlightInside(
        f.episodes[i],
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.selected != null,
        ),
      ));
      expect(semantics.properties.selected, i == 0);
      expect(semantics.properties.button, isTrue);
    }
    final scroll = t.state<ScrollableState>(
      find.descendant(
        of: find.byType(PlayerEpisodesPanel),
        matching: find.byType(Scrollable),
      ),
    );
    geometry.add([
      scroll.position.pixels.toStringAsFixed(4),
      nodes.indexWhere((node) => node.hasPrimaryFocus),
      for (final ep in f.episodes) ...[
        t.getRect(_highlightRow(ep)),
        t.getRect(find.text(ep.name)),
        t.getRect(_highlightAction(ep)),
      ],
    ].join(':'));
    frames.add(await _highlightPixels(t, f));
  }

  Future<void> step({
    required List<int> changed,
    required Future<void> Function() event,
    required bool settle,
  }) async {
    final rowWork = <Element>[];
    final thumbWork = <Element>[];
    final titleConfigs = [
      for (final ep in f.episodes) t.widget<Text>(find.text(ep.name)),
    ];
    final beforeReads = snapshot.reads;
    final before = debugOnRebuildDirtyWidget;
    try {
      debugOnRebuildDirtyWidget = (element, once) {
        before?.call(element, once);
        if (rows.contains(element)) rowWork.add(element);
        if (thumbs.contains(element)) thumbWork.add(element);
      };
      await event();
      await t.pump();
      await capture();
      await t.pump(const Duration(milliseconds: 65));
      await capture();
      if (settle) {
        await t.pumpAndSettle();
        await capture();
      }
    } finally {
      debugOnRebuildDirtyWidget = before;
    }
    final count = snapshot.reads - beforeReads;
    rowBuilds += rowWork.length;
    thumbBuilds += thumbWork.length;
    reads += count;
    expect(rowWork, unorderedEquals(
      _highlightStock ? changed.map((i) => rows[i]) : const <Element>[],
    ));
    expect(thumbWork, unorderedEquals(
      _highlightStock ? changed.map((i) => thumbs[i]) : const <Element>[],
    ));
    expect(count, _highlightStock ? changed.length * snapshot.length : 0);
    for (var i = 0; i < f.episodes.length; i++) {
      final ep = f.episodes[i];
      expect(t.element(_highlightRow(ep)), same(rows[i]));
      expect(t.element(_highlightThumbnail(ep)), same(thumbs[i]));
      expect(t.renderObject(_highlightRow(ep)), same(origins[i]));
      expect(_highlightFocus(t, ep), same(nodes[i]));
      if (!_highlightStock || !changed.contains(i)) {
        expect(t.widget<Text>(find.text(ep.name)), same(titleConfigs[i]));
      }
    }
  }
}

void _registerDrawerHighlightWork() {
  setUpAll(() async {
    final readex = FontLoader(_highlightFont);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      readex.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await readex.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  for (final tv in [true, false]) {
    testWidgets('six mounted actual rows, tv=$tv', (t) async {
      final language = tv ? 'ar' : 'en';
      final platform = tv ? TargetPlatform.android : TargetPlatform.windows;
      final previousPlatform = debugDefaultTargetPlatformOverride;
      final previousStrategy = FocusManager.instance.highlightStrategy;
      debugDefaultTargetPlatformOverride = platform;
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = previousPlatform;
        FocusManager.instance.highlightStrategy = previousStrategy;
        t.platformDispatcher.clearAccessibilityFeaturesTestValue();
      });
      final episodes = [
        for (var i = 0; i < 6; i++)
          Episode(
            name: tv ? 'رحلة القمر ${i + 1}' : 'Moonlight ${i + 1}',
            url: 'local:drawer-highlight-${i + 1}',
            season: 1,
            episode: i + 1,
            isFiller: i == 3,
          ),
      ];
      final otherEpisode = Episode(name: 'Unrelated', url: 'local:other-episode');
      final other = _item([otherEpisode]).copyWith(url: 'local:other-show');
      final inventory = [
        for (var i = 0; i < 128; i++)
          _highlightDownload(other, otherEpisode, 'unrelated-$i'),
      ];
      final snapshot = _HighlightRows(inventory);
      final downloads = _HighlightDownloads(snapshot);
      final history = _HighlightHistory();
      final marks = _HighlightMarks();
      late _HighlightLauncher launcher;
      final f = _Fixture(t, episodes, activeUrl: episodes.first.url, isTv: tv);
      await f.mount(
        size: const Size(1280, 900),
        locale: Locale(language),
        theme: ThemeData(
          brightness: Brightness.dark,
          platform: platform,
          fontFamily: _highlightFont,
          scaffoldBackgroundColor: const Color(0xff172334),
          colorScheme: ColorScheme.fromSeed(
            seedColor: Colors.teal,
            brightness: Brightness.dark,
          ),
        ),
        downloadRows: downloads,
        downloadLauncher: (ref) => launcher = _HighlightLauncher(ref),
        history: history,
        marks: marks,
        highlightProgress: true,
        directional: tv,
      );
      await t.pumpAndSettle();
      expect(f.opened, isTrue);
      expect(f.focusInDrawer, isTrue);
      expect(snapshot.reads, greaterThanOrEqualTo(episodes.length * snapshot.length));
      expect(find.byType(EpisodeActionChip).hitTestable(), findsNWidgets(6));
      for (final ep in episodes) {
        expect(find.text(ep.name).hitTestable(), findsOneWidget);
        expect(Directionality.of(t.element(find.text(ep.name))), TextDirection.rtl);
      }
      final trace = _HighlightTrace(t, f, snapshot);
      expect(trace.nodes.first.hasPrimaryFocus, isTrue);
      await trace.capture();
      var focused = 0;
      if (tv) {
        // Move the live D-pad along real, visible rows, not fake focus state.
        for (final delta in [1, 1, -1, -1, 1, 1, -1, -1]) {
          final previous = focused;
          focused += delta;
          await trace.step(
            changed: [previous, focused],
            settle: true,
            event: () async {
              await t.sendKeyEvent(delta > 0
                  ? LogicalKeyboardKey.arrowDown
                  : LogicalKeyboardKey.arrowUp);
            },
          );
          expect(trace.nodes[focused].hasPrimaryFocus, isTrue);
          expect(trace.nodes[previous].hasPrimaryFocus, isFalse);
          final edge = _highlightTarget(t, episodes[focused]).border! as Border;
          expect(edge.top.color, Theme.of(t.element(_highlightRow(episodes[focused]))).colorScheme.primary);
          expect(f.focusInDrawer, isTrue);
        }
      }

      // Mouse enters/exits the same live card, including actual reversals
      // before the 160ms decoration tween reaches either endpoint.
      final mouse = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
      const outside = Offset(40, 420);
      await mouse.addPointer(location: outside);
      var pointerAdded = true;
      addTearDown(() async {
        if (pointerAdded) await mouse.removePointer();
      });
      await t.pumpAndSettle();
      final initialRects = [for (final ep in episodes) t.getRect(_highlightRow(ep))];
      for (final (i, enter, settle) in [
        (1, true, false), (1, false, false), (1, true, true), (1, false, true),
        (4, true, false), (4, false, false), (4, true, true), (4, false, true),
      ]) {
        await trace.step(
          changed: [i],
          settle: settle,
          event: () => mouse.moveTo(
            enter ? t.getCenter(find.text(episodes[i].name)) : outside,
          ),
        );
        expect(_highlightTarget(t, episodes[i]).color,
            enter ? Colors.white.withValues(alpha: 0.08) : Colors.transparent);
        expect(trace.nodes[focused].hasPrimaryFocus, isTrue);
        expect([for (final ep in episodes) t.getRect(_highlightRow(ep))], initialRects);
      }
      final workEdges = tv ? 24 : 8;
      expect(trace.rowBuilds, _highlightStock ? workEdges : 0);
      expect(trace.thumbBuilds, _highlightStock ? workEdges : 0);
      expect(trace.reads, _highlightStock ? workEdges * snapshot.length : 0);
      expect(trace.frames.toSet().length, greaterThan(5));
      expect(f.controller.started, isEmpty);
      debugPrint(
        'C47_DRAWER_WORK_INITIAL tv=$tv rows=${trace.rowBuilds} '
        'thumbs=${trace.thumbBuilds} reads=${trace.reads}',
      );

      // A real provider publication must still update the current active
      // task and history while the mouse remains over this exact row.
      await mouse.moveTo(t.getCenter(find.text(episodes[2].name)));
      await t.pumpAndSettle();
      final active = _highlightDownload(
        f.item.value.show, episodes[2], 'active-row',
        status: TaskStatus.running, fraction: 0.25,
      );
      downloads.replace([...inventory, active]);
      final progress = f.container.read(_drawerHighlightProgress.notifier);
      progress.replace({
        'active-row': DownloadProgressData(
          taskId: active.id, progress: 0.25, status: TaskStatus.running,
        ),
      });
      await t.pumpAndSettle();
      expect(_highlightInside(episodes[2], find.text('25%')), findsOneWidget);
      progress.replace({
        'active-row': DownloadProgressData(
          taskId: active.id, progress: 0.75, status: TaskStatus.running,
        ),
      });
      marks.watched.add(episodes[1].url);
      history.timelines[episodes[3].url] = (position: 40, duration: 100);
      f.container.read(episodeWatchRevisionProvider.notifier).bump();
      f.container.read(accountDataRevisionProvider.notifier).bump();
      await t.pumpAndSettle();
      expect(_highlightInside(episodes[2], find.text('75%')), findsOneWidget);
      final l10n = AppLocalizations.of(t.element(_highlightRow(episodes[1])))!;
      expect(_highlightInside(episodes[1], find.text(l10n.watched.toUpperCase())), findsOneWidget);
      expect(t.widget<LinearProgressIndicator>(_highlightInside(
        episodes[3], find.byType(LinearProgressIndicator),
      )).value, 0.4);
      await trace.capture();
      final completed = _highlightDownload(f.item.value.show, episodes[2], 'active-row');
      downloads.replace([...inventory, completed]);
      await t.pumpAndSettle();
      expect(_highlightInside(episodes[2], find.byIcon(Icons.delete_outline_rounded)), findsOneWidget);
      downloads.replace(inventory);
      progress.replace(const {});
      await t.pumpAndSettle();
      expect(_highlightInside(episodes[2], find.byIcon(Icons.save_alt_rounded)), findsOneWidget);
      await mouse.moveTo(outside);
      await mouse.removePointer();
      pointerAdded = false;
      await t.pumpAndSettle();

      // Live reduced-motion preference and a smaller viewport still use
      // the same row/focus/route, but do not animate the highlight.
      final wideRow = t.getSize(_highlightRow(episodes[2])).width;
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      t.view.physicalSize = const Size(390, 900);
      await t.pumpAndSettle();
      expect(t.getSize(_highlightRow(episodes[2])).width, lessThan(wideRow));
      expect(t.widget<AnimatedContainer>(_highlightDecoration(episodes[2])).duration, Duration.zero);
      expect(_highlightAction(episodes[2]).hitTestable(), findsOneWidget);
      expect(_highlightFocus(t, episodes[2]), same(trace.nodes[2]));
      await trace.capture();
      final downloadAction = _highlightAction(episodes[2]);
      if (tv) {
        await t.tap(downloadAction.hitTestable());
      } else {
        // The nested action has its own native focus target and activation;
        // Enter must not also choose the episode on the ancestor Focus.
        final icon = _highlightInside(episodes[2], find.byIcon(Icons.save_alt_rounded));
        final actionNode = Focus.maybeOf(t.element(icon), createDependency: false)!;
        expect(actionNode, isNot(same(trace.nodes[2])));
        actionNode.requestFocus();
        await t.pumpAndSettle();
        expect(actionNode.hasPrimaryFocus, isTrue);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
      }
      await t.pumpAndSettle();
      expect(launcher.launches.single, (f.item.value.show, episodes[2].url, episodes[2]));
      expect(f.opened, isTrue);
      expect(f.files.probes, 0);
      expect(f.controller.started, isEmpty);
      trace.nodes[2].requestFocus();
      await t.pumpAndSettle();
      expect(trace.nodes[2].hasPrimaryFocus, isTrue);
      await trace.capture();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(f.opened, isFalse);
      expect(f.files.requests.keys.single, same(episodes[2]));
      f.files.requests[episodes[2]]!.complete(File('/fixture/highlight-3.mp4'));
      await t.pumpAndSettle();
      expect(f.controller.started.single.$1, same(episodes[2]));
      expect(f.controller.started.single.$2?.url, endsWith('highlight-3.mp4'));
      expect(f.transportTaps, 0);
      expect(f.notifications.errors, isEmpty);
      expect(t.takeException(), isNull);
      trace.frames.add(await _highlightPixels(t, f));
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      debugPrint('C47_DRAWER_HIGHLIGHT tv=$tv rows=${trace.rowBuilds} thumbs=${trace.thumbBuilds} reads=${trace.reads} geometry=${sha256.convert(utf8.encode(trace.geometry.join('|')))} frames=${trace.frames.join(',')}');
    });
  }

  testWidgets('virtual episode still refreshes its original live getters', (t) async {
    final ep = _VirtualHighlightEpisode();
    final f = _Fixture(t, [
      Episode(name: 'First ordinary title', url: 'local:first', episode: 1, season: 1),
      ep,
    ], activeUrl: 'local:first', isTv: false);
    await f.mount(
      size: const Size(760, 500),
      locale: const Locale('en'),
      theme: ThemeData.dark(),
    );
    final oldTitle = find.text(ep.name);
    expect(oldTitle.hitTestable(), findsOneWidget);
    final row = t.element(_highlightRow(ep));
    final point = t.getCenter(oldTitle);
    final mouse = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(40, 420));
    await t.pumpAndSettle();
    var builds = 0;
    final before = debugOnRebuildDirtyWidget;
    try {
      debugOnRebuildDirtyWidget = (element, once) {
        before?.call(element, once);
        if (identical(element, row)) builds++;
      };
      ep.liveName = 'Updated hover title';
      await mouse.moveTo(point);
      await t.pumpAndSettle();
    } finally {
      debugOnRebuildDirtyWidget = before;
      await mouse.removePointer();
    }
    await t.pumpAndSettle();
    expect(builds, 1);
    expect(find.text('Before hover'), findsNothing);
    expect(find.text(ep.name).hitTestable(), findsOneWidget);
    expect(t.element(_highlightRow(ep)), same(row));
    expect(t.takeException(), isNull);
  });

  testWidgets('virtual parent still refreshes the exact download identity on hover', (t) async {
    final episodes = [
      Episode(name: 'First ordinary title', url: 'local:parent-first', episode: 1, season: 1),
      Episode(name: 'Second ordinary title', url: 'local:parent-second', episode: 2, season: 1),
    ];
    final parent = _VirtualHighlightParent(episodes);
    final next = MultimediaItem(
      title: parent.title,
      url: parent.url,
      posterUrl: '',
      provider: 'next-provider',
    );
    final f = _Fixture(t, episodes, activeUrl: episodes.first.url, isTv: false);
    f.item.value = (show: parent, revision: 1);
    final snapshot = _HighlightRows([
      _highlightDownload(next, episodes[1], 'same-url-other-provider'),
    ]);
    await f.mount(
      size: const Size(760, 500),
      locale: const Locale('en'),
      theme: ThemeData.dark(),
      downloadRows: _HighlightDownloads(snapshot),
    );
    expect(_highlightInside(episodes[1], find.byIcon(Icons.save_alt_rounded)), findsOneWidget);
    final row = t.element(_highlightRow(episodes[1]));
    final mouse = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(40, 420));
    await t.pumpAndSettle();
    final beforeReads = snapshot.reads;
    var builds = 0;
    final before = debugOnRebuildDirtyWidget;
    try {
      debugOnRebuildDirtyWidget = (element, once) {
        before?.call(element, once);
        if (identical(element, row)) builds++;
      };
      parent.liveProvider = 'next-provider';
      await mouse.moveTo(t.getCenter(find.text(episodes[1].name)));
      await t.pumpAndSettle();
    } finally {
      debugOnRebuildDirtyWidget = before;
      await mouse.removePointer();
    }
    await t.pumpAndSettle();
    expect(builds, 1);
    expect(snapshot.reads - beforeReads, greaterThan(0));
    expect(_highlightInside(episodes[1], find.byIcon(Icons.delete_outline_rounded)), findsOneWidget);
    expect(t.element(_highlightRow(episodes[1])), same(row));
    expect(t.takeException(), isNull);
  });
}
