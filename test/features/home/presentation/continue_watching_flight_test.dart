import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart'
    show accountDataRevisionProvider;
import 'package:animewitcher/core/account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/home/presentation/widgets/continue_watching_card.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/player/presentation/widgets/episode_watch_page.dart';
import 'package:animewitcher/features/search/data/mal_rankings.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:animewitcher/shared/widgets/paged_rail.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as package_file;
import 'package:file/local.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart'
    show SynchronousFuture, defaultTargetPlatform, listEquals, debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart'
    show OffsetLayer, RenderOpacity, RenderParagraph, RenderRepaintBoundary, RenderTransform;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:go_router/go_router.dart';
import 'package:image/image.dart' as fixture_image;
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/haptic_probe.dart';
import '../../../support/memory_storage_service.dart';

part 'continue_watching_preview_native_copy_cases.dart';

class _Local extends MemoryStorageService {
  @override
  List<Map<String, dynamic>> getWatchHistory() => const [];

  @override
  int getEpisodePosition(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;

  @override
  int getEpisodeDuration(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;
}

class _Settings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
}

class _Catalogue extends HomeData {
  @override
  HomeState build() => const HomeSuccess({});
}

class _Resume extends ContinueWatchingNotifier {
  _Resume(this.rows);
  final List<HistoryItem> rows;
  final removedUrls = <String>[];
  Completer<void>? removal;

  @override
  List<HistoryItem> build() => rows;

  void publish(List<HistoryItem> rows) => state = rows;

  @override
  Future<void> removeForItem(MultimediaItem item) async {
    removedUrls.add(item.url);
    await removal?.future;
    state = state.where((row) => row.item.url != item.url).toList();
  }
}

class _Files extends DownloadedFiles {
  @override
  Map<String, File?> build() => const {};

  @override
  Future<File?> resolveFileForTrackingUrl(
    String trackingUrl, {
    required MultimediaItem item,
    Episode? episode,
  }) async => File('/tmp/fixture.mp4');

  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => [];
}

class _History extends WatchHistory {
  @override
  List<HistoryItem> build() => [];

  @override
  Future<void> recordOpened(
    MultimediaItem item, {
    String? lastEpisodeUrl,
    int? season,
    int? episode,
    String? episodeTitle,
    String? episodeServerName,
    String? episodeServerNumber,
    String? episodePosterUrl,
  }) async {}
}

// Keep the real page, typed route, launcher and rail, but never start a renderer.
class _Video extends PlayerRoute {
  const _Video({required super.$extra});

  @override
  Widget build(BuildContext context, GoRouterState state) => EpisodeWatchPage(
    item: $extra.item,
    current: $extra.episode,
    episodes: $extra.item.episodes!,
    expanded: false,
    onPlay: (_) {},
    player: const ColoredBox(
      color: Color(0xff14629c),
      child: Center(child: Icon(Icons.play_arrow, size: 56)),
    ),
  );
}

class _Details extends DetailsRoute {
  const _Details({required super.$extra});

  @override
  Widget build(BuildContext context, GoRouterState state) => Scaffold(
    key: const ValueKey('fixture-resume-details'),
    appBar: AppBar(),
    body: Center(child: Text($extra!.item.title)),
  );
}

HistoryItem _entry(
  String title, {
  int episode = 9,
  int? season = 1,
  int position = 20,
  String? url,
  String? tracking,
  String poster = '',
  String provider = animeWitcherNativeProviderId,
}) => HistoryItem(
  item: MultimediaItem(
    title: title,
    url: url ?? 'https://animewitcher.com/watch/$title',
    posterUrl: poster,
    provider: provider,
    contentType: MultimediaContentType.anime,
  ),
  position: position,
  duration: 100,
  timestamp: position,
  episode: episode,
  season: season,
  lastEpisodeUrl: tracking ?? '$title|$episode',
  episodeServerName: 'الحلقة $episode',
);

const _screen = ValueKey('home-flight');
const _phone = Size(428, 926);
const _title = 'القناع';
final _neighbor = _entry('الجسر', episode: 7);
final _target = _entry(_title);
final _updated = _entry(_title, position: 72);

class _Journey {
  _Journey([List<HistoryItem>? initial])
    : feed = _Resume(initial ?? [_neighbor, _target]);
  final _Resume feed;
  late ScrollController scroll;

  Future<void> open(WidgetTester t) async {
    final visible = t.getRect(_face(_title)).intersect(Offset.zero & _phone);
    await t.tapAt(visible.center);
    await t.idle();
    await t.pump();
    await t.pump();
    expect(
      t.widget<EpisodeWatchPage>(find.byType(EpisodeWatchPage)).current!.url,
      _target.lastEpisodeUrl,
    );
  }

  Future<void> mount(
    WidgetTester t, {
    bool reduced = false,
    TargetPlatform platform = TargetPlatform.iOS,
    Locale locale = const Locale('ar'),
    Size viewport = _phone,
    double dpr = 1,
    DeviceProfile device = const DeviceProfile(),
  }) async {
    t.view.physicalSize = viewport * dpr;
    t.view.devicePixelRatio = dpr;
    addTearDown(t.view.reset);
    await t.runAsync(loadArabicSurfaceFonts);
    final storage = _Local();
    final source = AnimeWitcherNativeProvider(
      Dio(),
      SettingsRepository(storage),
    );
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', pageBuilder: const HomeRoute().buildPage),
        GoRoute(path: '/details', pageBuilder: (context, state) =>
          _Details($extra: state.extra as DetailsRouteExtra)
              .buildPage(context, state),
        ),
        GoRoute(
          path: '/player',
          pageBuilder: (context, state) =>
              _Video($extra: state.extra! as PlayerRouteExtra)
                  .buildPage(context, state),
        ),
      ],
    );
    addTearDown(router.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          homeDataProvider.overrideWith(_Catalogue.new),
          activeProviderProvider.overrideWithValue(source),
          extensionManagerProvider.overrideWithValue([source]),
          homeMalRankingPageProvider.overrideWith(
            (_, _) async => const ProviderMediaPage(
              items: [],
              nextOffset: 0,
              hasMore: false,
            ),
          ),
          deviceProfileProvider.overrideWith(
            (_) async => device,
          ),
          downloadsProvider.overrideWith(_Downloads.new),
          downloadedFilesProvider.overrideWith(_Files.new),
          watchHistoryProvider.overrideWith(_History.new),
          continueWatchingProvider.overrideWith(() => feed),
          playerSettingsProvider.overrideWith(_Settings.new),
        ],
        child: RepaintBoundary(
          key: _screen,
          child: MaterialApp.router(
            debugShowCheckedModeBanner: false,
            routerConfig: router,
            theme: AppTheme.createPaletteTheme(AppTheme.amberPalette)
                .copyWith(platform: platform),
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: reduced,
                viewPadding: const EdgeInsets.only(top: 47),
              ),
              child: child!,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    scroll = t.widget<PagedRail>(find.byType(PagedRail)).controller!;
  }
}

Finder _face(String title) => find.descendant(
  of: find.byWidgetPredicate(
    (w) => w is ContinueWatchingCard && w.historyItem.item.title == title,
    skipOffstage: false,
  ),
  matching: find.byType(CardFlightSource, skipOffstage: false),
  skipOffstage: false,
);

Rect? _clip(WidgetTester t) {
  final frame = find.byKey(const ValueKey('card-flight-clip'));
  if (frame.evaluate().isEmpty) return null;
  return t
      .widget<ClipRRect>(frame)
      .clipper
      ?.getClip(t.getSize(frame))
      .outerRect;
}

void _expectCenteredReturn(WidgetTester t) {
  final clip = _clip(t)!;
  expect((clip.center - _phone.center(Offset.zero)).distance, lessThan(.001));
  expect(clip.width, inExclusiveRange(0, _phone.width));
  expect(find.byKey(const ValueKey('card-flight-lift')), findsNothing);
}

Future<List<int>> _pixels(WidgetTester t, Rect slot) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_screen));
  final layer = boundary.debugLayer! as OffsetLayer;
  return (await t.runAsync(() async {
    final image = await layer.toImage(slot);
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return bytes.buffer.asUint32List(
        bytes.offsetInBytes,
        bytes.lengthInBytes ~/ 4,
      );
    } finally {
      image.dispose();
    }
  }))!;
}

// Inspect the layer actually presented, not the source's opacity: disposal can
// restore the render object after painting a blank frame. The first pump must
// cross 400 ms, not land exactly on it and give the route an extra build.
Future<void> _expectLanding(WidgetTester t, Rect slot, {int step = 10}) async {
  expect(_clip(t), isNotNull);
  await t.pump(Duration(milliseconds: step));
  expect(_clip(t), isNull);
  final landed = await _pixels(t, slot);
  await t.pump(Duration(milliseconds: step));
  final next = await _pixels(t, slot);
  expect(
    next.any((pixel) => pixel != next.first),
    isTrue,
    reason: 'The card should not be a flat background',
  );
  expect(
    listEquals(landed, next),
    isTrue,
    reason: 'Blank or stale card on the first frame without the player',
  );
}

enum _Reorder {
  opening,
  covered,
  sameFrame,
  returning,
  repeated,
  quickBack,
  partiallyVisible,
  enriched,
}

enum _SlotChange {
  lateScroll,
  afterRelease,
  offscreen,
  offscreenAfterHandoff,
  rotate,
}

void main() {
  continueWatchingPreviewNativeCopyCases();
  final preview = find.byKey(const ValueKey('continue-watching-preview'));
  final artwork = find.byKey(const ValueKey('continue-preview-episode-art'));
  final menu = find.byKey(const ValueKey('continue-preview-actions'));
  const arabicLabels = ['فتح الحلقة', 'عرض التفاصيل', 'حذف من أكمل المشاهدة'];
  const englishLabels = ['Open episode', 'View details', 'Remove from Continue watching'];
  Finder option(String title) => find.descendant(
    of: preview, matching: find.text(title),
  );
  // The second RTL rail card is intentionally partially visible. Its
  // geometric center can be outside the viewport even before opening the
  // preview. Test its real painted/hittable part, not the offscreen center.
  void expectReturnedCard(WidgetTester t, String title) {
    final face = _face(title);
    expect(face, findsOneWidget);
    expect(t.renderObject<RenderOpacity>(face).opacity, 1);
    final bounds = t.getRect(face);
    final visible = bounds.intersect(Offset.zero & _phone);
    expect(visible.isEmpty, isFalse);
    final at = Alignment(
      (visible.center.dx - bounds.center.dx) / (bounds.width / 2),
      (visible.center.dy - bounds.center.dy) / (bounds.height / 2),
    );
    expect(face.hitTestable(at: at), findsOneWidget);
  }
  Future<void> holdResume(
    WidgetTester t,
    String title, {
    List<String> labels = arabicLabels,
  }) async {
    final slot = t.getRect(_face(title)).intersect(Offset.zero & _phone);
    await t.longPressAt(slot.center);
    await t.pumpAndSettle();
    expect(preview, findsOneWidget);
    for (final label in labels) {
      expect(option(label).hitTestable(), findsOneWidget);
    }
  }

  void expectCompactMenu(WidgetTester t, List<String> labels, {required bool rtl}) {
    final face = t.getRect(artwork);
    final actions = t.getRect(menu);
    expect(actions.width, lessThan(face.width - 16));
    expect(actions.top, closeTo(face.bottom + 10, .1));
    expect(actions.bottom, lessThan(_phone.height));
    expect(rtl ? actions.right : actions.left,
        closeTo(rtl ? face.right : face.left, .1));
    expect(face.width, closeTo(_phone.width - 36, .1));
    var longest = 0.0;
    for (final label in labels) {
      final paragraph = t.renderObject<RenderParagraph>(
        find.descendant(of: option(label), matching: find.byType(RichText)),
      );
      final painter = TextPainter(
        text: paragraph.text,
        textDirection: paragraph.textDirection,
        textScaler: paragraph.textScaler,
        textAlign: paragraph.textAlign,
      )..layout(maxWidth: paragraph.size.width);
      try {
        expect(paragraph.didExceedMaxLines, isFalse);
        expect(painter.computeLineMetrics(), hasLength(1));
        expect(paragraph.size.height + 1, greaterThanOrEqualTo(painter.height));
        if (painter.maxIntrinsicWidth > longest) longest = painter.maxIntrinsicWidth;
      } finally {
        painter.dispose();
      }
    }
    // The remaining width is the icon, its gap and two useful paddings,
    // not unused space spanning the whole landscape card.
    expect(actions.width - longest, inInclusiveRange(60.0, 72.0));
  }

  for (final (locale, labels) in [
    (const Locale('ar'), arabicLabels),
    (const Locale('en'), englishLabels),
  ]) {
    testWidgets('Continue Watching menu fits full localized labels and aligns to the leading card edge ($locale)', (t) async {
      await _Journey().mount(t, locale: locale);
      await holdResume(t, _title, labels: labels);
      final rtl = locale.languageCode == 'ar';
      expectCompactMenu(t, labels, rtl: rtl);
      final rect = t.getRect(menu);
      // The unoccupied width beside the compact menu is a dismiss target.
      await t.tapAt(Offset(rtl ? rect.left - 10 : rect.right + 10, rect.center.dy));
      await t.pumpAndSettle();
      expect(preview, findsNothing);
      expectReturnedCard(t, _title);
      expect(t.takeException(), isNull);
    });
  }

  for (final (label, destination) in [
    ('فتح الحلقة', find.byType(EpisodeWatchPage)),
    ('عرض التفاصيل', find.byKey(const ValueKey('fixture-resume-details'))),
  ]) {
    testWidgets('Continue Watching preview expands directly to $label and flies back to its shelf slot', (t) async {
      final journey = _Journey();
      await journey.mount(t);
      await holdResume(t, _title);
      final width = t.getSize(artwork).width;
      expect(width, greaterThan(t.getSize(_face(_title)).width));
      await t.tap(option(label));
      await t.idle();
      await t.pump();
      await t.pump(const Duration(milliseconds: 35));
      expect(destination, findsOneWidget);
      expect(CardFlight.isFlightRoute(ModalRoute.of(t.element(destination))), isTrue);
      expect(_clip(t)?.width, greaterThanOrEqualTo(width - 1));
      await t.pumpAndSettle();
      expect(preview, findsNothing);
      GoRouter.of(t.element(destination)).pop();
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(_clip(t), isNotNull);
      expect(preview, findsNothing);
      await t.pumpAndSettle();
      expectReturnedCard(t, _title);
      // Exercise the gesture itself again, rather than only checking whether
      // the returning widget exists. This catches retained route locks.
      await holdResume(t, _title);
      await t.tapAt(const Offset(2, 2));
      await t.pumpAndSettle();
      expect(preview, findsNothing);
      expectReturnedCard(t, _title);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('Continue Watching hold gives one impact; outside dismissal restores its card', (t) async {
    final haptics = recordHapticVibrations();
    await _Journey().mount(t);
    await holdResume(t, _title);
    expect(haptics, [nativeLongPressImpact]);
    final bottom = t.getBottomLeft(preview).dy;
    await t.tapAt(Offset(10, (bottom + _phone.height) / 2));
    await t.pumpAndSettle();
    expect(preview, findsNothing);
    expectReturnedCard(t, _title);
    expect(haptics, [nativeLongPressImpact]);
    await holdResume(t, _title);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(preview, findsNothing);
    expectReturnedCard(t, _title);
    expect(haptics, [nativeLongPressImpact, nativeLongPressImpact]);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets('Continue Watching removal holds the face until save, then shrinks it without returning to a deleted card', (t) async {
    final journey = _Journey();
    final gate = journey.feed.removal = Completer<void>();
    await journey.mount(t);
    await holdResume(t, _title);
    final remove = option('حذف من أكمل المشاهدة');
    await t.tap(remove);
    await t.pump();
    expect(journey.feed.removedUrls, [_target.item.url]);
    final removal = find.byKey(const ValueKey('continue-preview-removal'));
    expect(t.widget<AnimatedScale>(removal).scale, 1);
    gate.complete();
    await t.pump();
    expect(t.widget<AnimatedScale>(removal).scale, lessThan(1));
    expect(preview, findsOneWidget);
    await t.pumpAndSettle();
    expect(preview, findsNothing);
    expect(_face(_title), findsNothing);
    expect(_face(_neighbor.item.title).hitTestable(), findsOneWidget);
  });

  testWidgets('capture actual Arabic Continue Watching long-press preview', (t) async {
    const source = 'https://fixture.invalid/continue-preview-episode.jpg';
    t.view.physicalSize = _phone;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    addTearDown(() {
      imageCache.clear();
      imageCache.clearLiveImages();
    });
    await t.runAsync(() async {
      final codec = await ui.instantiateImageCodec(
        await File('assets/images/anime4k_sample.jpg').readAsBytes(),
      );
      final frame = await codec.getNextFrame();
      codec.dispose();
      final provider = CachedNetworkImageProvider(source);
      for (final decodeWidth in <int?>{
        null,
        for (final width in [280.0, _phone.width - 36])
          for (final highQuality in [false, true])
            artworkDisplayDecodeWidth(
              paintedWidth: width, devicePixelRatio: 1,
              highQuality: highQuality, sizeHighQualityToDisplay: true,
            ),
      }) {
        final key = await ResizeImage.resizeIfNeeded(decodeWidth, null, provider)
            .obtainKey(ImageConfiguration.empty);
        imageCache.putIfAbsent(key, () => OneFrameImageStreamCompleter(
          SynchronousFuture(ImageInfo(image: frame.image.clone())),
        ));
      }
      frame.image.dispose();
    });
    await _Journey([
      _entry(_title, poster: source),
      _entry('الجسر', episode: 7, poster: source),
    ]).mount(t);
    await holdResume(t, _title);
    expectCompactMenu(t, arabicLabels, rtl: true);
    final loaded = find.descendant(of: artwork, matching: find.byWidgetPredicate(
      (widget) => widget is RawImage && widget.image != null,
    ));
    expect(loaded, findsWidgets);
    final output = Platform.environment['AW_INSTANT_CAPTURE_DIR'];
    if (output == null) return;
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_screen));
    await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      try {
        final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await Directory(output).create(recursive: true);
        await File('$output/continue-watching-preview-ar.png')
            .writeAsBytes(png.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  });

  // The feed can move the tapped episode beyond the live sliver before a
  // covered Home page pauses its provider. Reconciliation then takes place in
  // the first frame of Back, not necessarily before Navigator starts popping.
  for (final interrupted in [false, true]) {
    testWidgets('Home resume: remounted slot on Back, removed=$interrupted', (
      t,
    ) async {
      final other = List.generate(22, (i) => _entry('قصة $i'));
      final j = _Journey([_neighbor, _target, ...other]);
      await j.mount(t);
      final selected = _face(_title);
      final original = t.renderObject<RenderOpacity>(selected);
      await j.open(t);
      await t.pump(const Duration(milliseconds: 60));
      j.feed.publish([_neighbor, ...other, if (!interrupted) _target]);
      await t.pump();
      await t.pumpAndSettle();
      expect(original.attached, isFalse);
      expect(selected, findsNothing);

      j.feed.publish([_updated, _neighbor, ...other]);
      await t.binding.handlePopRoute();
      await t.pump();
      await t.pump(const Duration(milliseconds: 8));
      final live = t.renderObject<RenderOpacity>(selected);
      expect(live, isNot(same(original)));
      expect(live.opacity, interrupted ? 1 : 0);
      if (interrupted) {
        _expectCenteredReturn(t);
      } else {
        expect(_clip(t), isNotNull);
      }
      await t.pump(const Duration(milliseconds: 388));
      if (interrupted) {
        _expectCenteredReturn(t);
      } else {
        final slot = t.getRect(selected);
        expect((_clip(t)!.center - slot.center).distance, lessThan(0.2));
        await _expectLanding(t, slot);
      }
      await t.pumpAndSettle();
      expect(live.opacity, 1);
      expect(find.byType(EpisodeWatchPage), findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  for (final missingAtTap in [true, false]) {
    testWidgets('an evicted episode needs a tracking URL on both sides, '
        'missingAtTap=$missingAtTap', (t) async {
      final untracked = _entry(_title, tracking: '  ');
      final other = List.generate(22, (i) => _entry('قصة $i'));
      final j = _Journey([
        _neighbor,
        missingAtTap ? untracked : _target,
        ...other,
      ]);
      await j.mount(t);
      final selected = _face(_title);
      final source = t.element(selected);
      final old = t.renderObject<RenderOpacity>(selected);
      // Isolate the real shelf's source binding from the network chooser
      // that resolves playback when this bookmark has no tracking URL.
      CardFlight.run(source, () {
        Navigator.of(source)
            .push(CardFlight.route<void>(builder: (_) => const Scaffold()));
      });
      await t.pumpAndSettle();
      j.scroll.jumpTo(j.scroll.position.maxScrollExtent);
      await t.pumpAndSettle();
      expect(old.attached, isFalse);
      j.feed.publish([
        missingAtTap ? _updated : untracked,
        _neighbor,
        ...other,
      ]);
      j.scroll.jumpTo(0);
      await t.pumpAndSettle();
      await t.binding.handlePopRoute();
      await t.pump();
      await t.pump(const Duration(milliseconds: 36));
      _expectCenteredReturn(t);
      expect(t.renderObject<RenderOpacity>(selected).opacity, 1);
      await t.pumpAndSettle();
    });
  }

  for (final progressOnly in [false, true]) {
    testWidgets(
      'Home resume: covered scroll eviction, progressOnly=$progressOnly',
      (t) async {
        final j = _Journey([
          _neighbor,
          _target,
          for (var i = 0; i < 22; i++) _entry('قصة $i'),
        ]);
        await j.mount(t);
        final scope = ProviderScope.containerOf(
          t.element(find.byType(PagedRail)),
          listen: false,
        );
        final selected = _face(_title);
        final original = t.renderObject<RenderOpacity>(selected);
        await j.open(t);
        await t.pumpAndSettle();
        j.scroll.jumpTo(j.scroll.position.maxScrollExtent);
        await t.pumpAndSettle();
        expect(original.attached, isFalse);
        scope
            .read(accountDataRevisionProvider.notifier)
            .bump(progressOnly: progressOnly);
        j.scroll.jumpTo(0);
        await t.pumpAndSettle();
        final live = t.renderObject<RenderOpacity>(selected);
        expect(live, isNot(same(original)));
        await t.binding.handlePopRoute();
        await t.pump();
        await t.pump(const Duration(milliseconds: 24));
        if (progressOnly) {
          expect(_clip(t), isNotNull);
        } else {
          _expectCenteredReturn(t);
        }
        expect(live.opacity, progressOnly ? 0 : 1);
        await t.pumpAndSettle();
        expect(live.opacity, 1);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  for (final (name, initial, canRecover) in [
    ('missing season', _entry(_title, season: null), true),
    ('special season', _entry(_title, season: 0), false),
    (
      'special episode',
      _entry(_title, episode: 0, tracking: _target.lastEpisodeUrl),
      false,
    ),
  ]) {
    testWidgets('Home resume: shared tracking URL, $name', (t) async {
      final other = List.generate(22, (i) => _entry('قصة $i'));
      final j = _Journey([_neighbor, initial, ...other]);
      await j.mount(t);
      final selected = _face(_title);
      final original = t.renderObject<RenderOpacity>(selected);
      await j.open(t);
      await t.pump(const Duration(milliseconds: 60));
      j.feed.publish([_neighbor, ...other, initial]);
      await t.pump();
      await t.pumpAndSettle();
      expect(original.attached, isFalse);
      j.feed.publish([_updated, _neighbor, ...other]);
      await t.binding.handlePopRoute();
      await t.pump();
      await t.pump(const Duration(milliseconds: 16));
      final live = t.renderObject<RenderOpacity>(selected);
      expect(live.opacity, canRecover ? 0 : 1);
      if (canRecover) {
        expect(_clip(t), isNotNull);
      } else {
        _expectCenteredReturn(t);
      }
      await t.pumpAndSettle();
      expect(live.opacity, 1);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  for (final progressOnly in [false, true]) {
    testWidgets(
      'Home resume: revision after canceled rebind, progressOnly=$progressOnly',
      (t) async {
        final j = _Journey([
          _neighbor,
          _target,
          for (var i = 0; i < 22; i++) _entry('قصة $i'),
        ]);
        await j.mount(t);
        final scope = ProviderScope.containerOf(
          t.element(find.byType(PagedRail)),
          listen: false,
        );
        final selected = _face(_title);
        final original = t.renderObject<RenderOpacity>(selected);
        await j.open(t);
        await t.pumpAndSettle();
        j.scroll.jumpTo(j.scroll.position.maxScrollExtent);
        await t.pumpAndSettle();
        expect(original.attached, isFalse);
        j.scroll.jumpTo(0);
        await t.pumpAndSettle();
        final live = t.renderObject<RenderOpacity>(selected);
        final finger = await t.startGesture(const Offset(1, 370));
        for (var i = 1; i <= 6; i++) {
          await finger.moveBy(
            const Offset(7, 0),
            timeStamp: Duration(milliseconds: i * 20),
          );
          await t.pump(const Duration(milliseconds: 20));
        }
        expect(live.opacity, 0);
        expect(_clip(t), isNotNull);
        await finger.cancel(timeStamp: const Duration(milliseconds: 121));
        await t.pumpAndSettle();
        expect(live.opacity, 1);
        scope
            .read(accountDataRevisionProvider.notifier)
            .bump(progressOnly: progressOnly);
        await t.binding.handlePopRoute();
        await t.pump();
        await t.pump(const Duration(milliseconds: 24));
        expect(live.opacity, progressOnly ? 0 : 1);
        if (progressOnly) {
          expect(_clip(t), isNotNull);
        } else {
          _expectCenteredReturn(t);
        }
        await t.pumpAndSettle();
        expect(live.opacity, 1);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets('Home resume: do not pick up a slot halfway through Back', (
    t,
  ) async {
    final j = _Journey([
      _neighbor,
      _target,
      for (var i = 0; i < 22; i++) _entry('قصة $i'),
    ]);
    await j.mount(t);
    final selected = _face(_title);
    await j.open(t);
    await t.pumpAndSettle();
    j.scroll.jumpTo(j.scroll.position.maxScrollExtent);
    await t.pumpAndSettle();
    expect(selected, findsNothing);
    await t.binding.handlePopRoute();
    await t.pump();
    await t.pump(const Duration(milliseconds: 40));
    _expectCenteredReturn(t);
    j.scroll.jumpTo(0);
    for (var i = 0; i < 10; ++i) {
      await t.pump(const Duration(milliseconds: 16));
      _expectCenteredReturn(t);
      expect(t.renderObject<RenderOpacity>(selected).opacity, 1);
    }
    await t.pumpAndSettle();
    expect(find.byType(EpisodeWatchPage), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  for (final move in _SlotChange.values) {
    testWidgets('Home resume: track the same RTL slot during Back ($move)', (
      t,
    ) async {
      final j = _Journey([
        _neighbor,
        _target,
        for (var i = 0; i < 6; i++) _entry('عمل $i'),
      ]);
      await j.mount(t);
      final source = _face(_title);
      final node = t.renderObject<RenderOpacity>(source);
      final peer = t.renderObject<RenderOpacity>(_face(_neighbor.item.title));
      final start = t.getRect(source).intersect(Offset.zero & _phone);
      await j.open(t);
      await t.pumpAndSettle();

      if (move == _SlotChange.afterRelease) {
        final finger = await t.startGesture(const Offset(1, 370));
        for (var i = 1; i <= 6; i++) {
          await finger.moveBy(
            const Offset(45, 0),
            timeStamp: Duration(milliseconds: 20 * i),
          );
          await t.pump(const Duration(milliseconds: 20));
        }
        await finger.up(timeStamp: const Duration(milliseconds: 121));
      } else {
        await t.binding.handlePopRoute();
      }
      await t.pump();

      // No feed mutation, reorder or new element. Even a partially clipped
      // episode can move while its face is borrowed, after the finger is up.
      final lift = find.byKey(const ValueKey('card-flight-lift'));
      Rect? last;
      for (var frame = 1; frame <= 49; frame++) {
        switch (move) {
          case _SlotChange.lateScroll:
            if (frame == 30) {
              expect(lift, findsOneWidget);
              j.scroll.jumpTo(76);
            }
          case _SlotChange.afterRelease:
            if (frame == 3) j.scroll.jumpTo(76);
          case _SlotChange.offscreen:
            if (frame == 5) j.scroll.jumpTo(720);
          case _SlotChange.offscreenAfterHandoff:
            if (frame == 16) {
              expect(lift, findsOneWidget);
              j.scroll.jumpTo(720);
              // Let the sliver publish its new bounds without spending
              // any of the remaining animation time.
              await t.pump();
            }
          case _SlotChange.rotate:
            if (frame == 8) t.view.physicalSize = const Size(844, 428);
        }
        await t.pump(const Duration(milliseconds: 8));
        final clip = _clip(t);
        if (clip == null) break;
        if (last != null) {
          expect((clip.center.dx - last.center.dx).abs(), lessThan(38));
        }
        last = clip;
        expect(peer.opacity, 1);
        if ((move == _SlotChange.offscreen && frame >= 5) ||
            (move == _SlotChange.offscreenAfterHandoff && frame >= 16)) {
          expect(lift, findsNothing);
        }
      }

      final target = t
          .getRect(source)
          .intersect(Offset.zero & t.view.physicalSize);
      expect(target, isNot(start));
      if (move == _SlotChange.offscreen ||
          move == _SlotChange.offscreenAfterHandoff) {
        expect(target.isEmpty, isTrue);
        expect(
          (last!.center - _phone.center(Offset.zero)).distance,
          lessThan(1),
          reason: 'the invisible 392ms tail should be within a logical pixel',
        );
        final page = t.renderObject<RenderTransform>(
          find.byKey(const ValueKey('card-flight-page')),
        );
        expect((page.child! as RenderOpacity).opacity, 0);
      } else {
        expect(last!.center.dx, closeTo(target.center.dx, 3));
        expect(last.width, closeTo(target.width, 4));
        if (move != _SlotChange.afterRelease) await _expectLanding(t, target);
      }
      await t.pumpAndSettle();
      expect(t.renderObject(source), same(node));
      expect(node.opacity, 1);
      expect(peer.opacity, 1);
      expect(find.byType(EpisodeWatchPage), findsNothing);
    });
  }

  testWidgets('Home resume: late progress appears on the returning card', (
    t,
  ) async {
    final j = _Journey();
    await j.mount(t);
    Finder progress(String title) => find.descendant(
      of: _face(title),
      matching: find.byType(LinearProgressIndicator),
    );
    final middle = Rect.fromCenter(
      center: t.getCenter(progress(_neighbor.item.title)),
      width: 8,
      height: 2,
    );
    final old = await _pixels(t, middle);
    await j.open(t);
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pump();
    await t.pump(const Duration(milliseconds: 332));
    final lift = find.byKey(const ValueKey('card-flight-lift'));
    expect(lift, findsOneWidget);

    // Updating while the face is already retained must refresh its pixels,
    // not just the hidden indicator's value. The bar crosses its midpoint.
    j.feed.publish([_updated, _neighbor]);
    await t.pump(const Duration(milliseconds: 13));
    await t.pump(const Duration(milliseconds: 49));
    expect(lift, findsOneWidget);
    final bar = progress(_title);
    expect(t.widget<LinearProgressIndicator>(bar).value, .72);
    expect(t.getCenter(bar), middle.center);
    final approaching = await _pixels(t, middle);
    await t.pump(const Duration(milliseconds: 11));
    expect(lift, findsNothing);
    final landed = await _pixels(t, middle);
    expect(listEquals(old, landed), isFalse);
    expect(
      listEquals(approaching, landed),
      isTrue,
      reason: 'The lifted card still shows the previous progress',
    );
    await t.pumpAndSettle();
  });

  testWidgets(
    'Home resume: interrupted lifts release before reopening the same card',
    (t) async {
      final j = _Journey([_target, _neighbor]);
      await j.mount(t, platform: defaultTargetPlatform);
      final source = _face(_title);
      final node = t.renderObject<RenderOpacity>(source);
      final slot = t.getRect(source);
      final lift = find.byKey(const ValueKey('card-flight-lift'));
      final page = find.byType(EpisodeWatchPage, skipOffstage: false);

      // Reverse during the first handoff, reopen and finish, then interrupt
      // again. No pumpAndSettle between visits: old lifts must be gone when
      // the same source is borrowed by the next route.
      for (final finishOpening in [false, true, false]) {
        await j.open(t);
        final player = t.element(page);
        await t.pump(const Duration(milliseconds: 12));
        final layer = t.renderObject<RenderBox>(lift).debugLayer!;
        await t.pump(const Duration(milliseconds: 4));
        expect(t.renderObject<RenderBox>(lift).debugLayer, same(layer));
        expect(node.opacity, 0);
        if (finishOpening) {
          await t.pump(const Duration(milliseconds: 76));
          expect(layer.attached, isFalse);
          await t.pump(const Duration(milliseconds: 366));
          expect(t.element(page), same(player));
          expect(_clip(t), isNull);
        }

        await t.binding.handlePopRoute();
        await t.pump();
        // Back now preserves the incoming spring’s velocity and gives the
        // retarget its ordinary bounded return phase. Cross the dismissal
        // on the next irregular frame in either case.
        await t.pump(Duration(milliseconds: finishOpening ? 394 : 342));
        expect(t.element(page), same(player));
        final returning = t.renderObject<RenderBox>(lift).debugLayer!;
        if (!finishOpening) expect(returning, same(layer));
        await _expectLanding(t, slot, step: 13);
        expect(returning.attached, isFalse);
        expect(page, findsNothing);
        expect(lift, findsNothing);
        expect(t.renderObject(source), same(node));
        expect(node.opacity, 1);
      }
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  for (final mode in _Reorder.values) {
    testWidgets('Home resume: RTL return follows the episode ($mode)', (
      t,
    ) async {
      final cloud = mode == _Reorder.enriched;
      final j = _Journey([
        _neighbor,
        if (cloud)
          _entry(
            _title,
            season: null,
            url: 'https://www.animewitcher.com/watch/$_title?from=home',
          )
        else
          _target,
      ]);
      await j.mount(t);
      final offset = mode == _Reorder.partiallyVisible ? 170.0 : 0.0;
      if (offset > 0) {
        j.scroll.jumpTo(offset);
        await t.pumpAndSettle();
      }
      final source = _face(_title);
      final other = _face(_neighbor.item.title);
      final node = t.renderObject<RenderOpacity>(source);
      final peer = t.renderObject<RenderOpacity>(other);
      final screen = Offset.zero & _phone;
      final left = t.getRect(source).intersect(screen);
      final right = t.getRect(other).intersect(screen);
      expect(left.center.dx, lessThan(right.center.dx));
      if (mode == _Reorder.covered) {
        await captureArabicSurface(t, _screen, 'home-start');
      }
      await j.open(t);
      expect(_clip(t), left);
      await t.pump(const Duration(milliseconds: 64));
      expect(node.opacity, 0);
      expect(peer.opacity, 1);

      void promote() => j.feed.publish([_updated, _neighbor]);
      if (mode == _Reorder.opening || mode == _Reorder.quickBack) {
        promote();
        await t.pump(const Duration(milliseconds: 16));
      }
      final quick = mode == _Reorder.quickBack;
      if (!quick) await t.pumpAndSettle();
      if (mode == _Reorder.sameFrame ||
          mode == _Reorder.covered ||
          mode == _Reorder.partiallyVisible ||
          cloud) {
        promote();
        if (mode != _Reorder.sameFrame) {
          await t.pump(const Duration(milliseconds: 32));
        }
      }
      await t.binding.handlePopRoute();
      await t.pump();
      final samples = <Rect>[];
      for (var frame = 1; frame <= 49; frame++) {
        await t.pump(const Duration(milliseconds: 8));
        final clip = _clip(t);
        if (clip == null) break;
        samples.add(clip);
        if (frame == 8 &&
            (mode == _Reorder.returning || mode == _Reorder.repeated)) {
          promote();
        }
        if (mode == _Reorder.repeated) {
          if (frame == 12) j.feed.publish([_neighbor, _target]);
          if (frame == 16) promote();
        }
        if (mode == _Reorder.covered && frame == 25) {
          await captureArabicSurface(t, _screen, 'home-return');
        }
        if (frame == 25) {
          expect(node.opacity, 0);
          expect(peer.opacity, 1);
          expect(
            find.byKey(const ValueKey('card-flight-lift')),
            findsOneWidget,
          );
        }
      }
      expect(samples.length, greaterThan(3));
      final maxStep = [
        for (var i = 1; i < samples.length; i++)
          (samples[i].center.dx - samples[i - 1].center.dx).abs(),
      ].reduce((a, b) => a > b ? a : b);
      debugPrint(
        '$mode start=$left end=${samples.last} expected=$right maxStep=$maxStep',
      );
      expect(maxStep, lessThan(quick ? 60 : 38));
      expect(samples.last.center.dx, closeTo(right.center.dx, 3));
      expect(samples.last.width, closeTo(right.width, 4));
      if (mode == _Reorder.covered || mode == _Reorder.partiallyVisible) {
        await _expectLanding(t, right); // 392 → 402 → 412 ms
      }
      await t.pumpAndSettle();
      expect(t.getRect(source).intersect(screen), right);
      expect(t.renderObject(source), same(node));
      expect(t.renderObject(other), same(peer));
      expect(node.opacity, 1);
      expect(peer.opacity, 1);
      expect(j.scroll.offset, offset);
      final row = t.widget<ContinueWatchingCard>(
        find.byType(ContinueWatchingCard).first,
      );
      expect(row.historyItem.progress, .72);
      if (mode == _Reorder.covered) {
        await captureArabicSurface(t, _screen, 'home-settled');
      }
    });
  }

  for (final (reason, replacement) in <(String, List<HistoryItem>)>[
    ('finished episode removed', [_neighbor]),
    (
      'different episode URL',
      [_entry(_title, tracking: 'different|9'), _neighbor],
    ),
    (
      'different work',
      [_entry(_title, url: 'https://animewitcher.com/watch/else'), _neighbor],
    ),
    ('different episode', [_entry(_title, episode: 10), _neighbor]),
    (
      'reused tracking URL',
      [
        _entry(_title, episode: 10, tracking: _target.lastEpisodeUrl),
        _neighbor,
      ],
    ),
    ('different season', [_entry(_title, season: 2), _neighbor]),
    ('different provider', [_entry(_title, provider: 'another'), _neighbor]),
    ('ambiguous duplicates', [_target, _updated, _neighbor]),
    (
      'offscreen',
      [_neighbor, for (var i = 0; i < 8; i++) _entry('عمل $i'), _updated],
    ),
  ]) {
    testWidgets('Home resume: no stale landing after $reason', (t) async {
      final j = _Journey();
      await j.mount(t);
      final node = t.renderObject<RenderOpacity>(_face(_title));
      final peer = t.renderObject<RenderOpacity>(_face(_neighbor.item.title));
      await j.open(t);
      await t.pumpAndSettle();
      final episodePage = t.element(find.byType(EpisodeWatchPage));
      j.feed.publish(replacement);
      await t.binding.handlePopRoute();
      await t.pump();
      for (var i = 0; i < 12; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      _expectCenteredReturn(t);
      expect(t.element(find.byType(EpisodeWatchPage)), same(episodePage));
      expect(node.attached, isFalse);
      expect(peer.opacity, 1);
      expect(find.byKey(const ValueKey('card-flight-lift')), findsNothing);
      await t.pumpAndSettle();
      expect(j.scroll.offset, 0);
      expect(find.byType(EpisodeWatchPage), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  for (final swapAt in [3, 8]) {
    testWidgets(
      'Home resume: losing the episode mid-return never borrows its successor (frame $swapAt)',
      (t) async {
        final j = _Journey();
        await j.mount(t);
        await j.open(t);
        await t.pumpAndSettle();
        j.feed.publish([_updated, _neighbor]);
        await t.binding.handlePopRoute();
        await t.pump();
        for (var i = 0; i < swapAt; i++) {
          await t.pump(const Duration(milliseconds: 16));
        }
        final before = _clip(t)!;
        final oldNode = t.renderObject<RenderOpacity>(_face(_title));
        final lift = find.byKey(const ValueKey('card-flight-lift'));
        expect(lift, swapAt == 8 ? findsOneWidget : findsNothing);
        j.feed.publish([_entry(_title, episode: 10), _neighbor]);
        if (swapAt == 8) {
          await t.pump();
          final newNode = t.renderObject<RenderOpacity>(_face(_title));
          expect(newNode, isNot(same(oldNode)));
          expect(newNode.opacity, 1);
          expect(oldNode.attached, isFalse);
        }
        for (var i = 0; i < 24 - swapAt; i++) {
          await t.pump(const Duration(milliseconds: 16));
          final clip = _clip(t)!;
          expect(clip.width, lessThanOrEqualTo(before.width));
          expect(clip.height, lessThanOrEqualTo(before.height));
          expect(t.renderObject<RenderOpacity>(_face(_title)).opacity, 1);
          expect(find.byKey(const ValueKey('card-flight-lift')), findsNothing);
        }
        final page = t.renderObject<RenderTransform>(
          find.byKey(const ValueKey('card-flight-page')),
        );
        expect((page.child! as RenderOpacity).opacity, 0);
        await _expectLanding(
          t,
          t.getRect(_face(_title)),
          step: 17,
        ); // 384 → 401 → 418 ms
        await t.pumpAndSettle();
        expect(find.text('الحلقة 10'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'Home resume: a distant promotion keeps the existing scrolled viewport',
    (t) async {
      final others = [for (var i = 0; i < 16; i++) _entry('عمل $i')];
      final j = _Journey([...others.take(10), _target, ...others.skip(10)]);
      await j.mount(t);
      final stride = t.widget<PagedRail>(find.byType(PagedRail)).itemExtent;
      j.scroll.jumpTo(stride * 10);
      await t.pumpAndSettle();
      await j.open(t);
      await t.pumpAndSettle();
      j.feed.publish([_updated, ...others]);
      await t.binding.handlePopRoute();
      await t.pump();
      for (var i = 0; i < 12; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      _expectCenteredReturn(t);
      await t.pumpAndSettle();
      expect(j.scroll.offset, stride * 10);
      expect(_face(_title), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Home resume: Reduce Motion still refreshes and restores the card',
    (t) async {
      final j = _Journey();
      await j.mount(t, reduced: true);
      final node = t.renderObject<RenderOpacity>(_face(_title));
      await j.open(t);
      expect(_clip(t), isNull);
      j.feed.publish([_updated, _neighbor]);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(t.renderObject(_face(_title)), same(node));
      expect(node.opacity, 1);
      expect(t.getRect(_face(_title)).center.dx, greaterThan(_phone.width / 2));
      expect(find.byType(EpisodeWatchPage), findsNothing);
    },
  );
}
