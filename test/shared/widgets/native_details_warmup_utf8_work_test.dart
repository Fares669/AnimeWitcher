import 'dart:collection';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:animewitcher/shared/widgets/native_details_warmup.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _frame = ValueKey('c63-warmup-frame');
const _grid = ValueKey('c63-warmup-grid');
const _detail = ValueKey('c63-warmup-opened-detail');
const _native = animeWitcherNativeProviderId;

String _repeat(String text, int count) => List<String>.filled(count, text).join();

String _url(String id) =>
    'https://animewitcher.com/watch/${Uri.encodeComponent(id)}';

MultimediaItem _item(
  String id, {
  String? rawUrl,
  String? provider = _native,
  MultimediaContentType type = MultimediaContentType.anime,
  Map<String, String>? syncData,
}) => MultimediaItem(
  title: 'Fixture title',
  url: rawUrl ?? _url(id),
  posterUrl: '',
  contentType: type,
  provider: provider,
  syncData: syncData,
);

// Both validation readings must remain observable for a custom item, even
// when the first successful URL differs from the second one.
class _ChangingAnime extends MultimediaItem {
  _ChangingAnime(this.urls) : super(
    title: 'Virtual anime', url: urls.first, posterUrl: '',
    provider: _native, contentType: MultimediaContentType.anime,
  );
  final List<String> urls;
  final reads = <String>[];
  var _urlIndex = 0;

  @override
  MultimediaContentType get contentType {
    reads.add('type');
    return super.contentType;
  }

  @override
  String? get provider {
    reads.add('provider');
    return super.provider;
  }

  @override
  String get url {
    reads.add('url');
    return urls[_urlIndex++];
  }
}

// A manga's backing map can be stateful. The anime byte-bound optimization
// must never cache or skip any of its existing identity checks.
class _ChangingMangaMap extends MapBase<String, String> {
  final Map<String, String> _data = {'mangaId': 'fixture-manga'};
  int reads = 0;

  @override
  String? operator [](Object? key) {
    if (key == 'mangaId') {
      return ++reads == 1 ? _data[key] : 'wrong-manga';
    }
    return _data[key];
  }

  @override
  void operator []=(String key, String value) => _data[key] = value;

  @override
  void clear() => _data.clear();

  @override
  Iterable<String> get keys => _data.keys;

  @override
  String? remove(Object? key) => _data.remove(key);
}

Object? _outcome(MultimediaItem item) {
  try {
    final id = nativeDetailsWarmupId(item);
    // Code units preserve even a malformed Unicode outcome precisely.
    return {'value': id?.codeUnits};
  } catch (error) {
    return {'error': error.runtimeType.toString()};
  }
}

List<double> _rect(Rect rect) => [
  rect.left, rect.top, rect.width, rect.height,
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
      return sha256.convert(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      ).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loader = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await loader.load();
    await (FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  test('C63 actual native warmup Unicode byte boundary and virtual reads', () async {
    final wire = <Object?>[];
    final short = <(String, MultimediaItem, String?)>[
      ('ascii', _item('short-anime'), 'short-anime'),
      ('movie', _item('film', type: MultimediaContentType.movie), 'film'),
      ('series', _item('series', type: MultimediaContentType.series), 'series'),
      ('legacy provider', _item('legacy', provider: 'AnimeWitcher'), 'legacy'),
      ('arabic', _item('عنوان الأنمي'), 'عنوان الأنمي'),
      ('ascii500', _item(_repeat('a', 500)), _repeat('a', 500)),
      ('cjk500', _item(_repeat('界', 500)), _repeat('界', 500)),
      ('hebrew500', _item(_repeat('א', 500)), _repeat('א', 500)),
      ('emoji250', _item(_repeat('😀', 250)), _repeat('😀', 250)),
      ('trim', _item('', rawUrl: 'https://animewitcher.com/watch/%20trim%20'), 'trim'),
      ('legacy url', _item('', rawUrl: 'http://www.animewitcher.com/WATCH/older?x=1#part'), 'older'),
      ('repaired percent', _item('', rawUrl: 'https://animewitcher.com/watch/bad%zz'), 'bad%zz'),
      ('slash', _item('a/b'), null),
      ('backslash', _item(r'a\b'), null),
      ('control', _item('a\u0000b'), null),
      ('delete', _item('a\u007fb'), null),
      ('dot', _item('.'), null),
      ('dotdot', _item('..'), null),
      ('no provider', _item('foreign', provider: null), null),
      ('outer provider', _item('foreign', provider: 'Other'), null),
      ('foreign host', _item('', rawUrl: 'https://fixture.invalid/watch/foreign'), null),
      ('nested url', _item('', rawUrl: 'https://animewitcher.com/watch/one/two'), null),
      ('userinfo', _item('', rawUrl: 'https://name@animewitcher.com/watch/one'), null),
      ('wrong type', _item('other', type: MultimediaContentType.other), null),
    ];
    // C63_SHORT_WORK_BEGIN
    for (final (name, item, expected) in short) {
      final result = nativeDetailsWarmupId(item);
      expect(result, expected, reason: name);
      wire.add([name, result?.codeUnits]);
    }
    // C63_SHORT_WORK_END

    final long = <(String, String, bool)>[
      ('ascii1500', _repeat('a', 1500), true),
      ('ascii1501', _repeat('a', 1501), false),
      ('cjk501', _repeat('界', 501), false),
      ('mixed1500', '${_repeat('界', 499)}abc', true),
      ('mixed1501', '${_repeat('界', 499)}abcd', false),
      ('latin750', _repeat('é', 750), true),
      ('latin751', _repeat('é', 751), false),
      ('emoji375', _repeat('😀', 375), true),
      ('emoji376', _repeat('😀', 376), false),
      ('ascii501', _repeat('a', 501), true),
    ];
    // C63_LONG_WORK_BEGIN
    for (final (name, id, accepted) in long) {
      final result = nativeDetailsWarmupId(_item(id));
      expect(result, accepted ? id : null, reason: name);
      wire.add([name, id.length, result?.codeUnits]);
    }
    // C63_LONG_WORK_END

    // Pinned Utf8Encoder replaces an unpaired UTF-16 surrogate rather than
    // throwing. Exercise the literal and percent-invalid URI paths without
    // guessing Uri's treatment of an invalid input; the pair must preserve
    // the exact value/code units or exception type.
    final unpaired = String.fromCharCodes([0xd800, 0x61, 0xdc00]);
    expect(utf8.encode(unpaired), [
      0xef, 0xbf, 0xbd, 0x61, 0xef, 0xbf, 0xbd,
    ]);
    for (final raw in [
      'https://animewitcher.com/watch/$unpaired',
      'https://animewitcher.com/watch/%ED%A0%80',
      'https://animewitcher.com/watch/%FF',
      'https://animewitcher.com/watch/%E2%82',
    ]) {
      wire.add(['malformed', raw.codeUnits, _outcome(_item('', rawUrl: raw))]);
    }

    final virtual = _ChangingAnime([_url('first'), _url('second')]);
    expect(nativeDetailsWarmupId(virtual), 'second');
    const oneCheck = ['type', 'provider', 'type', 'url', 'url'];
    expect(virtual.reads, oneCheck);
    wire.add(['virtual', virtual.reads]);

    final batches = <List<String>>[];
    final coordinator = NativeDetailsWarmupCoordinator(
      now: () => DateTime.utc(2026, 1),
      prefetch: (items) async =>
          batches.add([for (final item in items) item.title]),
    );
    addTearDown(coordinator.dispose);
    final retired = _ChangingAnime([
      _url('first-valid'), _url('first-accepted'),
      _url('second-valid'), 'https://fixture.invalid/watch/refused',
    ]);
    coordinator.offer(retired, isCurrent: () => true);
    expect(retired.reads, [...oneCheck, ...oneCheck]);
    final mangaMap = _ChangingMangaMap();
    final changingManga = _item(
      '',
      rawUrl: 'https://animewitcher.com/manga/fixture-manga',
      type: MultimediaContentType.manga,
      syncData: mangaMap,
    );
    coordinator.offer(changingManga, isCurrent: () => true);
    expect(mangaMap.reads, 2);
    await Future<void>.delayed(Duration.zero);
    expect(batches, isEmpty);

    final accepted = _ChangingAnime([
      _url('a-valid'), _url('a-accepted'),
      _url('b-valid'), _url('b-accepted'),
    ]);
    coordinator.offer(accepted, isCurrent: () => true);
    expect(accepted.reads, [...oneCheck, ...oneCheck]);
    final normalManga = _item(
      '',
      rawUrl: 'https://animewitcher.com/manga/fixture-manga',
      type: MultimediaContentType.manga,
      syncData: {'mangaId': 'fixture-manga'},
    );
    expect(nativeDetailsWarmupId(normalManga), 'manga:fixture-manga');
    coordinator.offer(normalManga, isCurrent: () => true);
    await Future<void>.delayed(Duration.zero);
    expect(batches, [['Virtual anime', 'Fixture title']]);
    wire.add([
      'custom-admission',
      retired.reads, mangaMap.reads, accepted.reads, batches,
    ]);
    debugPrintSynchronously(
      'C63_WARMUP_BOUNDARY_WIRE ${wire.length} '
      '${sha256.convert(utf8.encode(jsonEncode(wire)))}',
    );
  });

  testWidgets('C63 actual painted native poster grid preserves offers and routes', (
    tester,
  ) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    final previousFallback = artworkFallbackEnabled.value;
    final previousUnreachable = malArtworkUnreachable.value;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    artworkFallbackEnabled.value = false;
    malArtworkUnreachable.value = false;
    tester.view.physicalSize = const Size(390, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.reset();
      debugDefaultTargetPlatformOverride = previousPlatform;
      artworkFallbackEnabled.value = previousFallback;
      malArtworkUnreachable.value = previousUnreachable;
    });
    const pageSize = 9;
    const pages = 40;
    const stride = 780.0;
    const count = pageSize * (pages + 1);
    final rows = [
      for (var i = 0; i < count; i++)
        MultimediaItem(
          title: 'عنوان ${i + 1}',
          url: _url('anime-c63-${i.toString().padLeft(10, '0')}'),
          posterUrl: '',
          contentType: MultimediaContentType.anime,
          provider: _native,
          year: 2026,
        ),
    ];
    final indexes = {for (var i = 0; i < rows.length; i++) rows[i].url: i};
    final batches = <List<int>>[];
    final coordinator = NativeDetailsWarmupCoordinator(
      // Keep the real 30-second cooldown, with a fixed test-clock sample.
      now: () => DateTime.utc(2026, 1),
      prefetch: (items) async =>
          batches.add([for (final item in items) indexes[item.url]!]),
    );
    final container = ProviderContainer(overrides: [
      nativeDetailsWarmupCoordinatorProvider.overrideWithValue(coordinator),
    ]);
    container.read(nativeDetailsWarmupCoordinatorProvider);
    final scroll = ScrollController();
    addTearDown(() {
      scroll.dispose();
      container.dispose();
      coordinator.dispose();
    });
    final open = <int>[];
    Finder card(int i) => find.byKey(ValueKey('c63-grid-card-$i'));
    List<int> warmed() => batches.expand((batch) => batch).toList();
    Future<void> frames() async {
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump();
      await tester.pump();
    }

    // C63_GRID_WORK_BEGIN
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createDarkTheme(null).copyWith(
            platform: TargetPlatform.android,
          ),
          builder: (context, child) => RepaintBoundary(
            key: _frame,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
          ),
          home: Scaffold(
            body: GridView.builder(
              key: _grid,
              controller: scroll,
              padding: EdgeInsets.zero,
              cacheExtent: 520,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisExtent: 260,
              ),
              itemCount: count,
              itemBuilder: (context, i) => MultimediaCard.fromItem(
                key: ValueKey('c63-grid-card-$i'),
                item: rows[i],
                heroTag: 'c63-grid-item-$i',
                showImageLoadingShimmer: false,
                onTap: () {
                  open.add(i);
                  Navigator.of(context).push<void>(MaterialPageRoute<void>(
                    builder: (_) => Scaffold(
                      body: Center(child: Text(rows[i].title, key: _detail)),
                    ),
                  ));
                },
              ),
            ),
          ),
        ),
      ),
    );
    await frames();
    expect(scroll.position.maxScrollExtent, pages * stride);
    // Default finders visit only the sliver's onstage paint extent. Verify
    // that a real additional cache-extent cell exists but is not onstage,
    // hit-testable, or warmed before it enters the viewport.
    expect(find.byType(MultimediaCard), findsNWidgets(pageSize));
    expect(
      find.byType(MultimediaCard, skipOffstage: false).evaluate().length,
      greaterThan(pageSize),
    );
    final cached = find.byKey(
      const ValueKey('c63-grid-card-9'),
      skipOffstage: false,
    );
    expect(cached, findsOneWidget);
    expect(card(pageSize), findsNothing);
    expect(cached.hitTestable(), findsNothing);
    expect(
      tester.getRect(cached).top,
      greaterThanOrEqualTo(tester.getRect(find.byKey(_grid)).bottom),
    );
    expect(warmed(), isNot(contains(pageSize)));
    final wire = <Object?>[];
    var captures = 0;
    Future<void> capture(String name, Object geometry) async {
      wire.add([name, geometry, await _pixels(tester)]);
      captures++;
    }
    for (var page = 0; page < pages; page++) {
      if (page > 0) {
        scroll.jumpTo(page * stride);
        await frames();
      }
      final first = page * pageSize;
      final expected = [
        for (var i = first; i < first + pageSize; i++) i,
      ];
      final geometry = <Object?>[];
      for (final i in expected) {
        expect(card(i).hitTestable(), findsOneWidget, reason: 'page $page card $i');
        final real = tester.widget<MultimediaCard>(card(i));
        expect(real.title, rows[i].title);
        expect(real.heroTag, 'c63-grid-item-$i');
        geometry.add([i, _rect(tester.getRect(card(i)))]);
      }
      // Warm only the actual painted cells, never extra cache-extent rows.
      final accepted = warmed();
      expect(accepted, hasLength((page + 1) * pageSize), reason: 'page $page');
      expect(accepted.toSet(), {for (var i = 0; i <= expected.last; i++) i});
      expect(batches.every((batch) => batch.isNotEmpty && batch.length <= 30), isTrue);
      wire.add([page, scroll.offset, geometry, accepted.length]);
      if (page % 10 == 0 || page == pages - 1) {
        await capture('page-$page', geometry);
      }
    }
    // C63_GRID_WORK_END
    final measuredBatches = batches.length;
    expect(warmed(), hasLength(pageSize * pages));
    expect(warmed(), isNot(contains(count - 1)));

    // The real card tap opens a route. The last nine unvisited cards are
    // reached while that route covers the retained grid: no hidden warmup.
    scroll.jumpTo(0);
    await frames();
    expect(batches, hasLength(measuredBatches));
    await tester.tap(card(0).hitTestable());
    await tester.pumpAndSettle();
    expect(open, [0]);
    expect(find.byKey(_detail).hitTestable(), findsOneWidget);
    await capture('opened', open.toList());
    expect(scroll.hasClients, isTrue);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await frames();
    expect(batches, hasLength(measuredBatches));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    for (var i = 0; i < 8 && warmed().length < count; i++) {
      await frames();
    }
    expect(find.byKey(_detail), findsNothing);
    expect(warmed(), hasLength(count));
    expect(warmed().toSet(), {for (var i = 0; i < count; i++) i});
    expect(card(count - 1).hitTestable(), findsOneWidget);
    await capture('revealed', _rect(tester.getRect(card(count - 1))));
    wire.add([
      open, measuredBatches, batches, scroll.offset,
    ]);
    expect(captures, 7);
    expect(tester.takeException(), isNull);
    debugPrintSynchronously(
      'C63_WARMUP_GRID_WIRE ${warmed().length} $captures '
      '${sha256.convert(utf8.encode(jsonEncode(wire)))}',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }, timeout: const Timeout(Duration(minutes: 3)));
}
