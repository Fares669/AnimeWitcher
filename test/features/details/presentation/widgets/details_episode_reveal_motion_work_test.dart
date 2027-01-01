import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_layout_widgets.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_browse.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_card.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/list_row_reveal.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride, debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/memory_storage_service.dart';

const _frame = ValueKey('details-reveal-motion-work-frame');
const _start = Offset(0, -0.045);
const _alternate = Offset(0, -0.08);

class _Store extends MemoryStorageService {
  @override
  List<Map<String, dynamic>> getWatchHistory() => [];
  @override
  int getPosition(String url) => 0;
  @override
  int getEpisodePosition(
    String epUrl, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;
  @override
  int getEpisodeDuration(
    String epUrl, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => [];
}

class _History extends WatchHistory {
  @override
  List<HistoryItem> build() => [];
}

class _Files extends DownloadedFiles {
  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
}

class _Details extends DetailsController {
  _Details(this.item);
  final MultimediaItem item;
  final played = <Episode>[];

  @override
  DetailsState build(String itemUrl) => DetailsState(
    details: AsyncData(item),
    episodes: AsyncData(item.episodes!),
    item: item,
    seasonMap: {1: item.episodes!},
  );

  @override
  Future<void> handlePlayPress(
    BuildContext context,
    MultimediaItem details, {
    Episode? specificEpisode,
    String? overrideUrl,
  }) async {
    expect(details, same(item));
    expect(overrideUrl, isNull);
    played.add(specificEpisode!);
  }
}

class _Progress extends AnimationController {
  _Progress(TickerProvider vsync)
    : super(vsync: vsync, duration: const Duration(milliseconds: 240));

  var adds = 0;
  var removes = 0;
  final _listeners = <VoidCallback>[];
  int get live => _listeners.length;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    adds++;
    _listeners.add(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (_listeners.remove(listener)) removes++;
  }
}

// Like a driven animation, all listeners belong to its real controller.
// Its explicit value change below deliberately emits no tick: the existing
// row-config update must still resample position in this edge case.
class _Sample extends Animation<double> with AnimationWithParentMixin<double> {
  _Sample(this.parent);

  @override
  final Animation<double> parent;
  double? explicitValue;

  @override
  double get value => explicitValue ?? parent.value;
}

typedef _Spec = ({
  Animation<double>? animation,
  Offset begin,
  bool movie,
  bool pending,
  int revision,
});

List<double> _rect(Rect rect) => [
  rect.left,
  rect.top,
  rect.width,
  rect.height,
];

Future<String> _pixels(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_frame),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1).timeout(
      const Duration(seconds: 5),
    );
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256
          .convert(
            bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
          )
          .toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final readex = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      readex.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await readex.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets('lazy Details episodes keep one reveal pose per row and real hit targets', (
    tester,
  ) async {
    final oldPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = oldPlatform;
      tester.view.reset();
    });

    final episodes = List<Episode>.unmodifiable([
      for (var i = 1; i <= 150; i++)
        Episode(
          name: i == 75 ? 'هدف خاص' : 'أحداث الحلقة $i',
          serverName: 'الحلقة $i',
          url: 'ep://reveal/$i',
          season: 1,
          episode: i,
        ),
    ]);
    final item = MultimediaItem(
      title: 'مختبر عرض الحلقات',
      url: 'https://fixtures.invalid/reveal-series',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
      episodes: episodes,
    );
    final details = _Details(item);
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(_Store()),
        downloadsProvider.overrideWith(_Downloads.new),
        watchHistoryProvider.overrideWith(_History.new),
        downloadedFilesProvider.overrideWith(_Files.new),
        detailsControllerProvider(item.url).overrideWith(() => details),
      ],
    );
    addTearDown(container.dispose);
    final a = _Progress(tester)..value = .25;
    final b = _Progress(tester)..value = .65;
    final sampleA = _Sample(a);
    addTearDown(a.dispose);
    addTearDown(b.dispose);
    final scroll = ScrollController();
    final browse = EpisodeBrowseState();
    final query = ValueNotifier('لايوجدشيءمطلقا');
    final spec = ValueNotifier<_Spec>((
      animation: sampleA,
      begin: _start,
      movie: true,
      pending: false,
      revision: 0,
    ));
    addTearDown(scroll.dispose);
    addTearDown(browse.dispose);
    addTearDown(query.dispose);
    addTearDown(spec.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createDarkTheme(null),
          home: Scaffold(
            body: RepaintBoundary(
              key: _frame,
              child: ValueListenableBuilder<_Spec>(
                valueListenable: spec,
                builder: (_, current, _) => CustomScrollView(
                  controller: scroll,
                  slivers: [
                    SliverDetailsEpisodeList(
                      parentItem: item,
                      itemUrl: item.url,
                      isMovie: current.movie,
                      transition: current.animation,
                      transitionOffset: current.begin,
                      browseState: browse,
                      search: query,
                      showRangeMenu: false,
                      bodyPlaceholder: current.pending
                          ? const SliverToBoxAdapter(
                              child: SizedBox(height: 500),
                            )
                          : null,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );

    Future<void> frames([int count = 3]) async {
      for (var i = 0; i < count; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    Future<void> configure(
      Animation<double>? animation,
      Offset begin, {
      bool movie = false,
      bool pending = false,
    }) async {
      spec.value = (
        animation: animation,
        begin: begin,
        movie: movie,
        pending: pending,
        revision: spec.value.revision + 1,
      );
      await frames();
    }

    final rows = find.byType(EpisodeCard);
    Finder row(int number) => find.byKey(ValueKey('ep://reveal/$number'));
    Finder reveal(int number) => find.ancestor(
      of: row(number),
      matching: find.byType(ListRowReveal),
    );
    List<int> visible() => tester
        .widgetList<EpisodeCard>(rows.hitTestable())
        .map((card) => card.episode.episode)
        .toList(growable: false);
    final seen = <int>{};
    void rememberMounted() {
      seen.addAll(
        tester.widgetList<EpisodeCard>(rows).map((card) => card.episode.episode),
      );
    }
    final trace = <Map<String, Object?>>[];

    Future<void> capture(String phase) async {
      final ids = visible();
      expect(ids, isNotEmpty);
      final geometry = <Object>[];
      final animation = spec.value.animation;
      for (final id in ids) {
        final box = tester.getRect(row(id));
        if (animation == null) {
          expect(reveal(id), findsNothing);
          geometry.add([id, ..._rect(box)]);
          continue;
        }
        final projection = tester.widget<ListRowReveal>(reveal(id));
        final fade = projection.child! as FadeTransition;
        expect(fade.opacity, same(animation));
        final offset = tester
            .renderObject<RenderListRowSlide>(reveal(id))
            .translation;
        final expected = Tween<Offset>(
          begin: spec.value.begin,
          end: Offset.zero,
        ).evaluate(animation);
        expect(offset, expected);
        geometry.add([id, ..._rect(box), offset.dx, offset.dy]);
      }
      trace.add({
        'phase': phase,
        'value': animation?.value,
        'geometry': geometry,
        'pixels': scroll.position.pixels,
        'max': scroll.position.maxScrollExtent,
        'parentListeners': [a.live, b.live],
        'played': [for (final ep in details.played) ep.episode],
        'frame': await _pixels(tester),
      });
    }

    // The actual movie, pending and empty-query states contain no row
    // projections; the controls still keep their previous reveal.
    await frames();
    expect(rows, findsNothing);
    await configure(sampleA, _start, pending: true);
    expect(rows, findsNothing);
    await configure(sampleA, _start);
    expect(rows, findsNothing);
    debugPrintSynchronously('C50_REVEAL_PHASE empty');

    query.value = '';
    await frames();
    expect(row(1), findsOneWidget);
    rememberMounted();
    await capture('quarter');

    unawaited(a.forward());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(a.value, inExclusiveRange(.25, 1));
    await capture('forward');
    final beforeReverse = a.value;
    unawaited(a.reverse());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(a.value, lessThan(beforeReverse));
    expect(a.value, greaterThan(0));
    await capture('reverse');
    unawaited(a.forward());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(a.value, 1);
    await capture('complete');

    // The ordinary list stays expanded after that reveal reaches 100%.
    // Use its real ScrollPosition and bounded increments; never call an
    // itemBuilder by hand or prebuild the inventory for the measurement.
    for (var i = 0; i < 160; i++) {
      final position = scroll.position;
      final next = math.min(
        position.pixels + position.viewportDimension * .55,
        position.maxScrollExtent,
      );
      if (next <= position.pixels) break;
      position.jumpTo(next);
      await frames(2);
      rememberMounted();
    }
    expect(seen.length, greaterThanOrEqualTo(125));
    expect(row(150).hitTestable(), findsOneWidget);
    await capture('tail');
    debugPrintSynchronously('C50_REVEAL_PHASE scroll');

    scroll.jumpTo(0);
    await frames();
    expect(row(1), findsOneWidget);
    await capture('return');

    // Existing row configs are still explicit resampling points even when
    // the same animation parent does not deliver a tick between updates.
    final id = visible().first;
    final slide = tester.renderObject<RenderListRowSlide>(reveal(id));
    final previous = slide.translation;
    final oldAdds = a.adds;
    final oldRemoves = a.removes;
    sampleA.explicitValue = .37;
    await configure(sampleA, _start);
    expect(tester.renderObject<RenderListRowSlide>(reveal(id)), same(slide));
    expect(slide.translation, isNot(previous));
    await capture('configuration-resample');
    debugPrintSynchronously(
      'C50_REVEAL_RECONFIGURE ${a.adds - oldAdds} ${a.removes - oldRemoves}',
    );
    sampleA.explicitValue = null;
    a.value = .9;
    await frames(1);

    // The actual search creates a new lazy delegate without replacing its
    // owning animation. The old row projection and all current listeners
    // still follow that same controller.
    query.value = 'هدف خاص';
    await frames();
    expect(rows, findsOneWidget);
    expect(row(75), findsOneWidget);
    await capture('filtered');
    query.value = '';
    await frames();
    scroll.jumpTo(0);
    await frames();
    await capture('filter-restored');
    debugPrintSynchronously('C50_REVEAL_PHASE stable-owner');

    // A different offset on the same controller changes the exact
    // interpolation. Replacing the controller retires its old listeners.
    await configure(sampleA, _alternate);
    await capture('new-offset');
    await configure(b, _alternate);
    expect(a.live, 0);
    await capture('replacement');
    b.value = .85;
    await frames();
    await capture('replacement-progress');
    final target = visible().first;
    await tester.tap(row(target).hitTestable());
    await frames();
    await tester.pump(const Duration(milliseconds: 400));
    expect(details.played, [episodes[target - 1]]);
    await capture('hit');

    await configure(null, _alternate);
    expect(find.byType(ListRowReveal), findsNothing);
    expect(a.live, 0);
    expect(b.live, 0);
    await capture('null-animation');
    await configure(b, _start);
    await capture('attached-again');
    expect(b.live, greaterThan(0));
    await tester.pumpWidget(const SizedBox.shrink());
    await frames();
    expect(a.live, 0);
    expect(b.live, 0);
    expect(a.adds, a.removes);
    expect(b.adds, b.removes);
    expect(tester.takeException(), isNull);

    debugPrintSynchronously(
      'C50_REVEAL_LISTENERS ${a.adds} ${a.removes} ${b.adds} ${b.removes}',
    );
    debugPrintSynchronously('C50_REVEAL_TRACE ${jsonEncode(trace)}');
    debugPrintSynchronously('C50_REVEAL_PHASE disposed');
  });
}
